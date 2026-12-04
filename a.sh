#!/usr/bin/env bash
set -euo pipefail

# 1. Regla PAM para permitir autologin temporal de un solo uso
awk 'NR==1{print; print "auth       sufficient   pam_exec.so quiet /usr/bin/test -f /var/lib/noctalia-greeter/gamemode-autologin"; next}1' /usr/lib/pam.d/greetd > /etc/pam.d/greetd

# 2. Mini-greeter de autologin en Python
cat << 'PY_EOF' > /usr/local/bin/kineticos-autologin-greeter
#!/usr/bin/env python3
import json, os, socket, struct, subprocess

def send_msg(sock, payload):
    data = json.dumps(payload).encode("utf-8")
    sock.sendall(struct.pack("=I", len(data)) + data)

def recv_msg(sock):
    raw_len = sock.recv(4)
    if not raw_len:
        return {}
    msg_len = struct.unpack("=I", raw_len)[0]
    return json.loads(sock.recv(msg_len).decode("utf-8"))

user = subprocess.check_output(
    ["awk", "-F:", "$3 >= 1000 && $3 < 60000 {print $1; exit}", "/etc/passwd"],
    text=True
).strip()

sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(os.environ["GREETD_SOCK"])
send_msg(sock, {"type": "create_session", "username": user})
resp = recv_msg(sock)
while resp.get("type") == "auth_message":
    send_msg(sock, {"type": "post_auth_message_response", "response": ""})
    resp = recv_msg(sock)

cmd = ["sh", "-c", "systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY; exec /usr/bin/gamescope-session-plus steam"]
env = [
    "XDG_SESSION_TYPE=wayland",
    "XDG_CURRENT_DESKTOP=gamescope",
    "DESKTOP_SESSION=gamescope-session-steam",
]
send_msg(sock, {"type": "start_session", "cmd": cmd, "env": env})
recv_msg(sock)
sock.close()

if os.path.exists("/var/lib/noctalia-greeter/gamemode-autologin"):
    os.unlink("/var/lib/noctalia-greeter/gamemode-autologin")
PY_EOF
chmod 755 /usr/local/bin/kineticos-autologin-greeter

# 3. Script que cambia a Modo Juego y restaura Noctalia Greeter para cuando salgas de Steam
cat << 'SH_EOF' > /usr/local/bin/kineticos-return-gamemode
#!/usr/bin/env bash
set -euo pipefail

touch /var/lib/noctalia-greeter/gamemode-autologin
cat << 'GREETD_EOF' > /etc/greetd/config.toml
[terminal]
vt = 2

[default_session]
command = "/usr/local/bin/kineticos-autologin-greeter"
user = "greetd"
GREETD_EOF

systemctl restart greetd.service
sleep 4

cat << 'GREETD_EOF' > /etc/greetd/config.toml
[terminal]
vt = 2

[default_session]
command = "/usr/bin/noctalia-greeter-session -- --session KineticWE"
user = "greetd"
GREETD_EOF
SH_EOF
chmod 755 /usr/local/bin/kineticos-return-gamemode

# 4. Servicio systemd y regla Polkit sin contraseña
cat << 'UNIT_EOF' > /etc/systemd/system/kineticos-return-gamemode.service
[Unit]
Description=Volver a Steam Gaming Mode desde KineticWE

[Service]
Type=oneshot
ExecStart=/usr/local/bin/kineticos-return-gamemode
UNIT_EOF

cat << 'POLKIT_EOF' > /etc/polkit-1/rules.d/50-kineticos-gamemode.rules
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        (action.lookup("unit") == "greetd.service" || action.lookup("unit") == "kineticos-return-gamemode.service") &&
        subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
POLKIT_EOF

systemctl daemon-reload
echo "✅ Instalación completada."
