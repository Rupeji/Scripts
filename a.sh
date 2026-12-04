#!/usr/bin/env bash
set -euo pipefail

# Limpiar restos de pruebas anteriores
rm -f /etc/pam.d/greetd /usr/local/bin/kineticos-autologin-greeter /usr/local/bin/kineticos-return-gamemode /etc/systemd/system/kineticos-return-gamemode.service

DECK_USER=$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd)
DECK_UID=$(id -u "$DECK_USER")

# 1. Servicio dedicado de Gamescope en tty3 (100% nativo DRM/KMS)
cat << EOF > /etc/systemd/system/kineticos-gamescope-vt3.service
[Unit]
Description=Steam Gaming Mode Nativo en TTY3
After=systemd-user-sessions.service
Conflicts=getty@tty3.service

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
ExecStopPost=-/bin/sh -c 'sleep 0.5; /usr/bin/chvt 2'

[Install]
WantedBy=multi-user.target
EOF

# 2. Helper que arranca Gamescope en tty3 y cierra la sesión de escritorio en tty2 para liberar RAM
cat << 'EOF' > /usr/local/bin/ir-a-gamemode
#!/usr/bin/env bash
/usr/bin/systemctl start kineticos-gamescope-vt3.service &
sleep 0.5
if [ -n "${XDG_SESSION_ID:-}" ]; then
    loginctl terminate-session "$XDG_SESSION_ID"
fi
EOF
chmod 755 /usr/local/bin/ir-a-gamemode

# 3. Regla Polkit para lanzarlo sin contraseña
cat << 'EOF' > /etc/polkit-1/rules.d/50-kineticos-gamemode.rules
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        action.lookup("unit") == "kineticos-gamescope-vt3.service" &&
        subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF

# 4. Actualizar el lanzador local para que apunte a /usr/local/bin/ir-a-gamemode (sin argumentos)
mkdir -p /home/"${DECK_USER}"/.local/share/applications
cat << 'EOF' > /home/"${DECK_USER}"/.local/share/applications/volver-a-gamemode.desktop
[Desktop Entry]
Name=Volver al Modo Juego
Name[en]=Return to Gaming Mode
Comment=Cerrar escritorio y entrar en Steam Gaming Mode nativo
Comment[en]=Exit desktop and enter native Steam Gaming Mode
Exec=/usr/local/bin/ir-a-gamemode
Icon=steam
Terminal=false
Type=Application
Categories=Game;System;
EOF
chown -R "${DECK_USER}:${DECK_USER}" /home/"${DECK_USER}"/.local/share/applications

systemctl daemon-reload
echo "✅ Opción 1 actualizada. Prueba ahora desde el menú o con /usr/local/bin/ir-a-gamemode"
