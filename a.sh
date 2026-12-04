#!/usr/bin/env bash
set -euo pipefail

# Limpiamos los restos de la Opción 2
rm -f /etc/pam.d/greetd /usr/local/bin/kineticos-autologin-greeter /usr/local/bin/kineticos-return-gamemode /etc/systemd/system/kineticos-return-gamemode.service

DECK_USER=$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd)
DECK_UID=$(id -u "$DECK_USER")

# 1. Servicio dedicado de Gamescope en tty3 (100% nativo DRM/KMS)
cat << UNIT_EOF > /etc/systemd/system/kineticos-gamescope-vt3.service
[Unit]
Description=Steam Gaming Mode Nativo en TTY3
After=systemd-user-sessions.service

[Service]
Type=simple
User=${DECK_USER}
PAMName=login
TTYPath=/dev/tty3
TTYReset=yes
TTYVHangup=yes
StandardInput=tty
StandardOutput=journal
StandardError=journal
Environment=XDG_RUNTIME_DIR=/run/user/${DECK_UID}
Environment=XDG_SESSION_TYPE=wayland
Environment=XDG_CURRENT_DESKTOP=gamescope
Environment=DESKTOP_SESSION=gamescope-session-steam
ExecStartPre=-/usr/bin/chvt 3
ExecStart=/bin/sh -c 'systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY; exec /usr/bin/gamescope-session-plus steam'
ExecStopPost=-/usr/bin/chvt 2

[Install]
WantedBy=multi-user.target
UNIT_EOF

# 2. Helper ejecutable sin argumentos para el .desktop
cat << 'SH_EOF' > /usr/local/bin/ir-a-gamemode
#!/usr/bin/env bash
exec /usr/bin/systemctl start kineticos-gamescope-vt3.service
SH_EOF
chmod 755 /usr/local/bin/ir-a-gamemode

# 3. Regla Polkit para lanzarlo sin contraseña
cat << 'POLKIT_EOF' > /etc/polkit-1/rules.d/50-kineticos-gamemode.rules
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        action.lookup("unit") == "kineticos-gamescope-vt3.service" &&
        subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
POLKIT_EOF

systemctl daemon-reload
echo "✅ Opción 1 (TTY3) lista."
