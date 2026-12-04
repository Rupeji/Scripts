sudo tee /usr/local/bin/kineticos-return-gamemode << 'EOF' > /dev/null
#!/usr/bin/env bash
set -euo pipefail
DECK_USER="${SUDO_USER:-$(awk -F: '$3 >= 1000 && $3 < 60000 {print $1; exit}' /etc/passwd)}"

cat << GREETD_EOF > /etc/greetd/config.toml
[terminal]
vt = 2

[default_session]
command = "/usr/bin/gamescope-session-plus steam"
user = "${DECK_USER}"
GREETD_EOF

systemctl restart greetd.service
EOF
sudo chmod 755 /usr/local/bin/kineticos-return-gamemode
