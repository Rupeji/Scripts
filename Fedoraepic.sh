#!/bin/bash
set -euo pipefail

# Colores para la interfaz en la terminal
VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
NC='\033[0m'

# Validar privilegios de administrador (SUDO)
if [ "$EUID" -ne 0 ]; then
  echo -e "${AMARILLO}Por favor, ejecuta este script usando 'sudo':${NC}"
  echo "sudo $0"
  exit 1
fi

# ============================================================
# DETECCIÓN DINÁMICA DEL USUARIO DESTINO
# ============================================================
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    TARGET_USER="$SUDO_USER"
else
    TARGET_USER=$(awk -F: '$3 >= 1000 && $3 < 65534 {print $1; exit}' /etc/passwd)
fi

if [ -z "${TARGET_USER:-}" ] || ! id "$TARGET_USER" &>/dev/null; then
    echo -e "${AMARILLO}No se pudo detectar un usuario estándar (UID >= 1000). Crea un usuario antes de ejecutar el script.${NC}"
    exit 1
fi

USER_GROUP=$(id -gn "$TARGET_USER")
USER_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)

if [ -z "$USER_HOME" ] || [ ! -d "$USER_HOME" ]; then
    echo -e "${AMARILLO}No se encontró el directorio HOME para el usuario '$TARGET_USER'. Saliendo.${NC}"
    exit 1
fi

clear
echo -e "${AZUL}=====================================================${NC}"
echo -e "    LOADOUT PERSONALIZADO: FEDORA + GAMING + DOTFILES  "
echo -e "${AZUL}=====================================================${NC}"
echo -e "Usuario detectado: ${VERDE}$TARGET_USER${NC} ($USER_HOME)"

# ============================================================
# MENÚ DE PERFIL DE HARDWARE
# ============================================================
echo -e "\n${AMARILLO}Selecciona el perfil de hardware:${NC}"
echo "  1) NVIDIA (RTX 3070 Ti) + AMD Ryzen 5900X  [tu equipo actual]"
echo "  2) Todo AMD (GPU Radeon + CPU Ryzen)"
read -p "-> Opción [1/2]: " hw_profile

case "$hw_profile" in
    1)
        INSTALAR_NVIDIA=true
        PERFIL_CPU="amd"
        PAQUETES_GRAFICOS="akmod-nvidia xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-libs.i686 libva-nvidia-driver libva-utils vulkan-loader vulkan-loader.i686"
        echo -e "${VERDE}Perfil seleccionado: NVIDIA + Ryzen 5900X${NC}"
        ;;
    2)
        INSTALAR_NVIDIA=false
        PERFIL_CPU="amd"
        PAQUETES_GRAFICOS="mesa-vulkan-drivers mesa-vulkan-drivers.i686 mesa-dri-drivers mesa-dri-drivers.i686 vulkan-loader vulkan-loader.i686 vulkan-tools"
        echo -e "${VERDE}Perfil seleccionado: Todo AMD${NC}"
        ;;
    *)
        echo -e "${AMARILLO}Opción no válida. Saliendo.${NC}"
        exit 1
        ;;
esac

# --- PROCESAMIENTO E INSTALACIÓN ---
echo -e "\n${AZUL}=====================================================${NC}"
echo -e "              INICIANDO INSTALACIÓN                  "
echo -e "${AZUL}=====================================================${NC}"

# Paso 1: Actualización profunda y plugins base para Minimal
echo -e "\n${VERDE}[1/10] Limpiando caché, asegurando plugins DNF y actualizando el sistema...${NC}"
dnf clean metadata
dnf install -y dnf5-plugins
dnf upgrade --refresh -y

# Paso 2: Configuración de Repositorios
echo -e "\n${VERDE}[2/10] Configurando repositorios adicionales...${NC}"
dnf install -y flatpak
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

echo -e "${AZUL}Habilitando RPM Fusion...${NC}"
dnf install -y "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
               "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm"

dnf copr enable theblackdon/kwee -y
dnf copr enable bieszczaders/kernel-cachyos -y
dnf copr enable bieszczaders/kernel-cachyos-addons -y
#dnf install --nogpgcheck --repofrompath 'terra,https://repos.fyralabs.com/terra$releasever' terra-release terra-gpg-keys -y
dnf copr enable lemmy/favorites -y
dnf makecache --refresh

# Paso 3: Aplicaciones base + pila mínima de escritorio Wayland (para Fedora Minimal)
echo -e "\n${VERDE}[3/10] Instalando entorno KineticWE, audio, portales y herramientas...${NC}"
dnf5 install -y \
    kineticwe kineticwe-greeter greetd \
    qt5ct qt6ct \
    firefox fastfetch kitty fish loupe gnome-text-editor mediawriter luciole-git 7zip git tar curl \
    pipewire pipewire-alsa pipewire-pulseaudio wireplumber \
    polkit xorg-x11-server-Xwayland xdg-desktop-portal xdg-desktop-portal-gtk xdg-user-dirs \
    gvfs gvfs-smb udisks2 bluez NetworkManager-wifi \
    google-noto-sans-fonts google-noto-emoji-fonts policycoreutils-python-utils

# Fuentes opcionales (no fallan si cambia el nombre del paquete en futuras versiones)
dnf5 install -y --skip-unavailable adwaita-sans-fonts dejavu-sans-fonts || true

dnf remove alacritty -y || true

# Generar carpetas XDG estándar del usuario ahora (Imágenes / Pictures según idioma)
runuser -u "$TARGET_USER" -- xdg-user-dirs-update 2>/dev/null || true
USER_PICTURES=$(runuser -u "$TARGET_USER" -- xdg-user-dir PICTURES 2>/dev/null || true)
if [ -z "$USER_PICTURES" ] || [ "$USER_PICTURES" = "$USER_HOME" ]; then
    if [ -d "$USER_HOME/Imágenes" ]; then
        USER_PICTURES="$USER_HOME/Imágenes"
    else
        USER_PICTURES="$USER_HOME/Pictures"
    fi
fi

# Paso 4: Dotfiles y recursos
echo -e "\n${VERDE}[4/10] Descargando dotfiles y recursos...${NC}"
DIR_TMP_KINETIC="/tmp/git_bazzite_kinetic_setup"
rm -rf "$DIR_TMP_KINETIC"

URL_KINETIC="https://github.com/Rupeji/Fedora"

if git clone --depth 1 "$URL_KINETIC" "$DIR_TMP_KINETIC"; then
    DIR_SOURCE_BUILD="$DIR_TMP_KINETIC/build_files"
    DIR_RECURSOS="$DIR_SOURCE_BUILD/recursos"
    DIR_DOTFILES_ORIGEN="$DIR_SOURCE_BUILD/dotfiles"

    if [ -f "$DIR_RECURSOS/starship" ]; then
        echo " -> Inyectando Starship Prompt..."
        cp "$DIR_RECURSOS/starship" /usr/bin/starship
        chmod 755 /usr/bin/starship
    fi

    if [ -f "$DIR_RECURSOS/gslapper.rpm" ]; then
        echo " -> Instalando gslapper.rpm..."
        dnf5 -y install "$DIR_RECURSOS/gslapper.rpm"
    fi

    if [ -d "$DIR_DOTFILES_ORIGEN" ]; then
        echo " -> Desplegando dotfiles en /etc/skel y $USER_HOME..."
        mkdir -p /etc/skel/.config/{kitty,fish,kineticwe,niri,noctalia-kwe,luciole,gtk-3.0,gtk-4.0,qt5ct,qt6ct,xdg-desktop-portal}

        [ -d "$DIR_DOTFILES_ORIGEN/kitty" ] && cp -r "$DIR_DOTFILES_ORIGEN/kitty"/. /etc/skel/.config/kitty/ 2>/dev/null || true
        [ -f "$DIR_DOTFILES_ORIGEN/fish/config.fish" ] && cp "$DIR_DOTFILES_ORIGEN/fish/config.fish" /etc/skel/.config/fish/config.fish
        [ -f "$DIR_DOTFILES_ORIGEN/starship/starship.toml" ] && cp "$DIR_DOTFILES_ORIGEN/starship/starship.toml" /etc/skel/.config/starship.toml

        for dir in kineticwe niri noctalia-kwe luciole gtk-3.0 gtk-4.0 qt5ct qt6ct; do
            if [ -d "$DIR_DOTFILES_ORIGEN/$dir" ]; then
                cp -r "$DIR_DOTFILES_ORIGEN/$dir"/. "/etc/skel/.config/$dir/" 2>/dev/null || true
            fi
        done

        cat << 'EOF' > /etc/skel/.config/xdg-desktop-portal/kineticwe-portals.conf
[preferred]
default=gtk
EOF
        cp /etc/skel/.config/xdg-desktop-portal/kineticwe-portals.conf /etc/skel/.config/xdg-desktop-portal/portals.conf

        find /etc/skel/.config -type d -exec chmod 755 {} +
        find /etc/skel/.config -type f -exec chmod 644 {} +

        mkdir -p "$USER_HOME/.config"
        cp -r /etc/skel/.config/. "$USER_HOME/.config/"
        chown -R "$TARGET_USER:$USER_GROUP" "$USER_HOME/.config"
    fi

    if [ -d "$DIR_DOTFILES_ORIGEN/color-schemes" ]; then
        echo " -> Desplegando esquemas de color..."
        mkdir -p /etc/skel/.local/share/color-schemes
        cp -r "$DIR_DOTFILES_ORIGEN/color-schemes"/. /etc/skel/.local/share/color-schemes/ 2>/dev/null || true
        find /etc/skel/.local -type d -exec chmod 755 {} +
        find /etc/skel/.local -type f -exec chmod 644 {} +

        mkdir -p "$USER_HOME/.local/share/color-schemes"
        cp -r /etc/skel/.local/share/color-schemes/. "$USER_HOME/.local/share/color-schemes/"
        chown -R "$TARGET_USER:$USER_GROUP" "$USER_HOME/.local"
    fi

    echo " -> Inyectando JetBrainsMono Nerd Font..."
    mkdir -p /usr/share/fonts/jetbrains-mono-nerd
    [ -f "$DIR_RECURSOS/JetBrainsMonoNerdFont-Regular.ttf" ] && cp "$DIR_RECURSOS/JetBrainsMonoNerdFont-Regular.ttf" /usr/share/fonts/jetbrains-mono-nerd/
    [ -f "$DIR_RECURSOS/JetBrainsMonoNerdFont-Bold.ttf" ] && cp "$DIR_RECURSOS/JetBrainsMonoNerdFont-Bold.ttf" /usr/share/fonts/jetbrains-mono-nerd/
    chmod 644 /usr/share/fonts/jetbrains-mono-nerd/*.ttf 2>/dev/null || true
    fc-cache -f -v >/dev/null

    if [ -f "$DIR_RECURSOS/Tela-icon-theme.tar.gz" ]; then
        echo " -> Instalando Iconos Tela..."
        mkdir -p /usr/share/icons
        rm -rf /tmp/Tela-icon-theme
        tar -xzf "$DIR_RECURSOS/Tela-icon-theme.tar.gz" -C /tmp/
        if [ -f /tmp/Tela-icon-theme/install.sh ]; then
            chmod +x /tmp/Tela-icon-theme/install.sh
            /tmp/Tela-icon-theme/install.sh -d "/usr/share/icons" >/dev/null
        fi
        rm -rf /tmp/Tela-icon-theme
    fi

    mkdir -p /usr/share/icons/
    if [ -f "$DIR_RECURSOS/Bibata-Modern-Classic.tar.xz" ]; then
        tar -xf "$DIR_RECURSOS/Bibata-Modern-Classic.tar.xz" -C /usr/share/icons/
    fi
    if [ -f "$DIR_RECURSOS/Bibata-Modern-Ice.tar.xz" ]; then
        tar -xf "$DIR_RECURSOS/Bibata-Modern-Ice.tar.xz" -C /usr/share/icons/
    fi
    chmod -R 755 /usr/share/icons/Bibata-Modern-* 2>/dev/null || true

else
    echo "Error crítico: No se pudo clonar el repositorio de dotfiles."
    exit 1
fi
rm -rf "$DIR_TMP_KINETIC"

# Paso 5: Kernel CachyOS y optimizaciones
echo -e "\n${VERDE}[5/10] Instalando Kernel de CachyOS y optimizaciones...${NC}"
# [FIX] Resolver conflicto de ZRAM si zram-generator-defaults viene instalado en el minimal
if rpm -q zram-generator-defaults &>/dev/null; then
    dnf swap zram-generator-defaults cachyos-settings -y
else
    dnf install -y cachyos-settings
fi
dnf install -y kernel-cachyos
dnf install -y scx-scheds scx-tools
dnf install -y ananicy-cpp cachyos-ananicy-rules

if [ "$INSTALAR_NVIDIA" = true ]; then
    dnf install -y kernel-cachyos-devel-matched kernel-devel
else
    dnf install -y kernel-cachyos-devel
fi

echo " -> Configurando scx_lavd en modo Gaming..."
mkdir -p /etc/scx_loader
cat << 'EOF' > /etc/scx_loader/config.toml
default_sched = "scx_lavd"
default_mode = "Gaming"
EOF

systemctl enable scx_loader.service
systemctl enable ananicy-cpp.service

echo " -> Configurando ZRAM (zstd a 16GB)..."
cat << 'EOF' > /etc/systemd/zram-generator.conf
[zram0]
zram-size = min(ram, 16384)
compression-algorithm = zstd
EOF

echo " -> Aplicando parámetros de memoria gaming..."
cat << 'EOF' > /etc/sysctl.d/99-gaming-kinetic.conf
vm.max_map_count = 2147483642
vm.swappiness = 100
kernel.nmi_watchdog = 0
EOF

echo " -> Configurando THP en modo madvise..."
cat << 'EOF' > /etc/systemd/system/thp-tweaks.service
[Unit]
Description=Transparent Hugepage tweaks (madvise mode)
DefaultDependencies=no
After=sysinit.target local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo madvise > /sys/kernel/mm/transparent_hugepage/enabled'
ExecStart=/bin/sh -c 'echo defer+madvise > /sys/kernel/mm/transparent_hugepage/defrag'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable thp-tweaks.service
sysctl --system >/dev/null

systemctl disable NetworkManager-wait-online.service 2>/dev/null || true
# Deshabilitar iSCSI (se mantiene avahi activo para Bambu Studio en red local)
echo " -> Deshabilitando servicios innecesarios (iSCSI)..."
systemctl disable iscsi-onboot.service iscsi-starter.service 2>/dev/null || true

# Habilitar red, Bluetooth y audio de usuario en Minimal
systemctl enable NetworkManager.service bluetooth.service 2>/dev/null || true

if ! grep -q "^exclude=kernel " /etc/dnf/dnf.conf; then
    echo "exclude=kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra kernel-devel" >> /etc/dnf/dnf.conf
fi

if [ "$PERFIL_CPU" = "amd" ]; then
    echo " -> Instalando microcódigo AMD y tuned..."
    dnf install -y linux-firmware tuned tuned-ppd
    systemctl enable --now tuned tuned-ppd
    tuned-adm profile latency-performance || true
fi

# Paso 6: Aplicaciones de Gaming
echo -e "\n${VERDE}[6/10] Instalando aplicaciones de juegos...${NC}"
dnf install -y discord protonplus steam mangohud gamescope
dnf swap ffmpeg-free ffmpeg --allowerasing -y
dnf install @multimedia --setopt="install_weak_deps=False" --exclude=PackageKit-gstreamer-plugin -y

echo " -> Instalando drivers gráficos del perfil seleccionado..."
dnf install -y $PAQUETES_GRAFICOS

# Paso 7: Activos estéticos, rutas por usuario y Greeter gráfico
echo -e "\n${VERDE}[7/10] Descargando activos estéticos (IconsWalls) y configurando Greeter...${NC}"
DIR_TMP_WALLS="/tmp/git_iconswalls_backup"
rm -rf "$DIR_TMP_WALLS"

URL_ASSETS="https://github.com/Rupeji/IconsWalls"

if git clone --depth 1 "$URL_ASSETS" "$DIR_TMP_WALLS"; then
    mkdir -p /etc/skel/Pictures /etc/skel/.config/noctalia/activos
    mkdir -p "$USER_PICTURES" "$USER_HOME/.config/noctalia/activos"

    if [ -d "$DIR_TMP_WALLS/Wallpapers" ]; then
        cp -r "$DIR_TMP_WALLS/Wallpapers" /etc/skel/Pictures/
        cp -r "$DIR_TMP_WALLS/Wallpapers" "$USER_PICTURES/"
    fi

    if [ -d "$DIR_TMP_WALLS/Iconos" ]; then
        cp -r "$DIR_TMP_WALLS/Iconos" /etc/skel/Pictures/
        cp -r "$DIR_TMP_WALLS/Iconos" "$USER_PICTURES/"
        cp "$DIR_TMP_WALLS/Iconos/Bazzite_Logo.png" /etc/skel/.config/noctalia/activos/ 2>/dev/null || true
        cp "$DIR_TMP_WALLS/Iconos/Bazzite_Logo.png" "$USER_HOME/.config/noctalia/activos/" 2>/dev/null || true
    fi

    find /etc/skel/Pictures /etc/skel/.config/noctalia -type d -exec chmod 755 {} +
    find /etc/skel/Pictures /etc/skel/.config/noctalia -type f -exec chmod 644 {} +

    chown -R "$TARGET_USER:$USER_GROUP" "$USER_PICTURES" "$USER_HOME/.config/noctalia"
    echo "¡Assets aplicados correctamente en /etc/skel y $USER_PICTURES!"
else
    echo "Error crítico: No se pudo clonar el repositorio de assets."
    exit 1
fi
rm -rf "$DIR_TMP_KINETIC" "$DIR_TMP_WALLS"

# Asociar carpetas (inode/directory) a Luciole por defecto en todo el sistema
mkdir -p /etc/xdg
cat << 'EOF' > /etc/xdg/mimeapps.list
[Default Applications]
inode/directory=dev.noctalia.luciole.desktop
EOF
chmod 644 /etc/xdg/mimeapps.list

# Adaptar rutas de dotfiles (/home/inhumano -> usuario actual y futuros usuarios)
echo " -> Configurando adaptación automática de rutas por usuario..."

cat << 'EOF' > /usr/libexec/kinetic-user-init
#!/usr/bin/env bash
set -euo pipefail

MARKER="$HOME/.local/state/kinetic-user-init.done"
[ -f "$MARKER" ] && exit 0

PICTURES_DIR=""
if command -v xdg-user-dir &>/dev/null; then
    PICTURES_DIR=$(xdg-user-dir PICTURES 2>/dev/null || true)
fi
if [ -z "$PICTURES_DIR" ] || [ "$PICTURES_DIR" = "$HOME" ]; then
    if [ -d "$HOME/Imágenes/Wallpapers" ]; then
        PICTURES_DIR="$HOME/Imágenes"
    else
        PICTURES_DIR="$HOME/Pictures"
    fi
fi

for cfg in \
    "$HOME/.config/noctalia-kwe/noctalia-config.toml" \
    "$HOME/.config/noctalia/noctalia-config.toml" \
    "$HOME/.config/qt5ct/qt5ct.conf" \
    "$HOME/.config/qt6ct/qt6ct.conf"; do
    if [ -f "$cfg" ]; then
        sed -i "s|/home/inhumano|$HOME|g" "$cfg"
        if [ -d "$PICTURES_DIR/Wallpapers" ]; then
            sed -i "s|$HOME/Pictures/Wallpapers|$PICTURES_DIR/Wallpapers|g" "$cfg"
            sed -i "s|$HOME/Imágenes/Wallpapers|$PICTURES_DIR/Wallpapers|g" "$cfg"
        fi
        if [ -d "$PICTURES_DIR/Iconos" ]; then
            sed -i "s|$HOME/Pictures/Iconos|$PICTURES_DIR/Iconos|g" "$cfg"
            sed -i "s|$HOME/Imágenes/Iconos|$PICTURES_DIR/Iconos|g" "$cfg"
        fi
    fi
done

mkdir -p "$(dirname "$MARKER")"
touch "$MARKER"
EOF
chmod 755 /usr/libexec/kinetic-user-init

mkdir -p /usr/lib/systemd/user /etc/systemd/user/default.target.wants
cat << 'EOF' > /usr/lib/systemd/user/kinetic-user-init.service
[Unit]
Description=Adaptar rutas de dotfiles de Kinetic al usuario actual
ConditionPathExists=!%h/.local/state/kinetic-user-init.done
Before=graphical-session-pre.target

[Service]
Type=oneshot
ExecStart=/usr/libexec/kinetic-user-init
RemainAfterExit=yes

[Install]
WantedBy=default.target
EOF

ln -sf /usr/lib/systemd/user/kinetic-user-init.service \
       /etc/systemd/user/default.target.wants/kinetic-user-init.service

# Aplicar también de inmediato para el usuario actual
for cfg in \
    "$USER_HOME/.config/noctalia-kwe/noctalia-config.toml" \
    "$USER_HOME/.config/noctalia/noctalia-config.toml" \
    "$USER_HOME/.config/qt5ct/qt5ct.conf" \
    "$USER_HOME/.config/qt6ct/qt6ct.conf"; do
    if [ -f "$cfg" ]; then
        sed -i "s|/home/inhumano|$USER_HOME|g" "$cfg"
        if [ -d "$USER_PICTURES/Wallpapers" ]; then
            sed -i "s|$USER_HOME/Pictures/Wallpapers|$USER_PICTURES/Wallpapers|g" "$cfg"
            sed -i "s|$USER_HOME/Imágenes/Wallpapers|$USER_PICTURES/Wallpapers|g" "$cfg"
        fi
        if [ -d "$USER_PICTURES/Iconos" ]; then
            sed -i "s|$USER_HOME/Pictures/Iconos|$USER_PICTURES/Iconos|g" "$cfg"
            sed -i "s|$USER_HOME/Imágenes/Iconos|$USER_PICTURES/Iconos|g" "$cfg"
        fi
    fi
done

# ==============================================================================
# PASO 8: GREETD, DRIVERS NVIDIA, FLATPAK E INITRAMFS (CORREGIDO SELINUX)
# ==============================================================================
echo -e "\n${VERDE}[8/10] Configurando greetd, drivers, Bambu Studio e initramfs...${NC}"

# 1. Usar /var/lib/greetd como HOME nativo de 'greeter' (evita Permission denied os error 13)
mkdir -p /var/lib/greetd /var/lib/noctalia-greeter
if ! id -u greeter >/dev/null 2>&1; then
    useradd -r -s /usr/bin/nologin -d /var/lib/greetd greeter
else
    usermod -d /var/lib/greetd greeter
fi
chown -R greeter:greeter /var/lib/greetd /var/lib/noctalia-greeter
chmod 0750 /var/lib/greetd /var/lib/noctalia-greeter

# 2. Localizar dinámicamente el binario de sesión
SESSION_BIN="/usr/bin/noctalia-greeter-session"
[ ! -x "$SESSION_BIN" ] && [ -x "/usr/local/bin/noctalia-greeter-session" ] && SESSION_BIN="/usr/local/bin/noctalia-greeter-session"

# 3. Escribir /etc/greetd/config.toml (adaptado automáticamente si es VM o hardware real)
mkdir -p /etc/greetd
[ -f /etc/greetd/config.toml ] && cp -a /etc/greetd/config.toml /etc/greetd/config.toml.bak

GREETER_CMD="${SESSION_BIN}"
if command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --quiet; then
    echo " -> Entorno virtual detectado: activando modo compatible wlroots (WLR_DRM_NO_ATOMIC=1)..."
    GREETER_CMD="/usr/bin/env WLR_DRM_NO_ATOMIC=1 WLR_RENDERER=pixman WLR_NO_HARDWARE_CURSORS=1 ${SESSION_BIN}"
fi

cat <<EOF > /etc/greetd/config.toml
[terminal]
vt = 1

[default_session]
command = "${GREETER_CMD}"
user = "greeter"
EOF

# 4. Ejecutar configurador oficial y re-asegurar directorio HOME /var/lib/greetd
if [ -x /usr/share/noctalia-greeter/setup_greeter_system.sh ]; then
    GREETER_USER="greeter" /usr/share/noctalia-greeter/setup_greeter_system.sh || true
elif command -v noctalia-greeter-apply-appearance >/dev/null 2>&1; then
    GREETER_USER="greeter" noctalia-greeter-apply-appearance --setup-system || true
fi
usermod -d /var/lib/greetd greeter
chown -R greeter:greeter /var/lib/greetd /var/lib/noctalia-greeter
chmod 0750 /var/lib/greetd /var/lib/noctalia-greeter

# 5. Habilitar sincronización sin contraseña para el usuario real detectado
if [ -n "$TARGET_USER" ] && [ "$TARGET_USER" != "root" ] && command -v noctalia-greeter >/dev/null 2>&1; then
    noctalia-greeter passwordless-sync enable "$TARGET_USER" || true
fi

# 6. Etiquetas SELinux (vital en Fedora para que greetd acceda a /var/lib/greetd y /var/lib/noctalia-greeter)
if command -v semanage >/dev/null 2>&1; then
    semanage fcontext -a -t xdm_var_lib_t "/var/lib/noctalia-greeter(/.*)?" 2>/dev/null || \
    semanage fcontext -m -t xdm_var_lib_t "/var/lib/noctalia-greeter(/.*)?" 2>/dev/null || true
fi
if command -v restorecon >/dev/null 2>&1; then
    restorecon -Rv /etc/greetd /var/lib/greetd /var/lib/noctalia-greeter /usr/bin/noctalia-greeter* /usr/local/bin/noctalia-greeter* 2>/dev/null || true
fi

systemctl set-default graphical.target
systemctl enable greetd.service

# 7. Compilar módulo NVIDIA (solo perfil 1)
if [ "$INSTALAR_NVIDIA" = true ]; then
    echo " -> Compilando módulo NVIDIA para CachyOS..."
    KERNEL_CACHY=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core | sort -V | tail -n 1)
    akmods --force --kernels "$KERNEL_CACHY"
else
    echo " -> Perfil AMD / VM: no se instalan drivers propietarios."
fi

# 8. Bambu Studio y sincronización Flatpak
echo " -> Instalando Bambu Studio y sincronizando Flatpak..."
flatpak install -y flathub com.bambulab.BambuStudio
flatpak update -y

# 9. Regenerar initramfs para CachyOS y ajustar GRUB
echo " -> Regenerando initramfs en modo hostonly para CachyOS..."
KERNEL_CACHY=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core | sort -V | tail -n 1)
dracut --force --hostonly --kver "$KERNEL_CACHY"

echo " -> Reduciendo GRUB_TIMEOUT a 2 segundos..."
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=2/' /etc/default/grub
grub2-mkconfig -o /boot/grub2/grub.cfg


# ============================================================
# NUEVOS PASOS DE AUTOMATIZACIÓN Y MANTENIMIENTO
# ============================================================

# Paso 9: Automatización y Red de Seguridad
echo -e "\n${VERDE}[9/10] Configurando automatizaciones de mantenimiento...${NC}"

# Snapper para snapshots automáticos (solo si la raíz está formateada en BTRFS)
if [ "$(stat -f -c %T /)" = "btrfs" ]; then
    echo " -> Configurando Snapper para snapshots de BTRFS..."
    dnf install -y snapper python3-dnf-plugin-snapper
    snapper -c root create-config / 2>/dev/null || true
    systemctl enable --now snapper-timeline.timer
    systemctl enable --now snapper-cleanup.timer
else
    echo " -> Raíz no es BTRFS (es $(stat -f -c %T /)). Omitiendo Snapper..."
fi

# Script de mantenimiento manual y automático
echo " -> Creando script de mantenimiento en /usr/local/sbin/mantenimiento..."
mkdir -p /usr/local/sbin /usr/local/bin

cat << 'EOF' > /usr/local/sbin/mantenimiento
#!/bin/bash

# Comprobar si se ejecuta como root (sudo)
if [ "$EUID" -ne 0 ]; then
    echo -e "\e[31m[ERROR]\e[0m Este script requiere permisos de administrador."
    echo -e "Por favor, ejecútalo usando: \e[1msudo mantenimiento\e[0m"
    exit 1
fi

set -e

echo "=== Iniciando mantenimiento del sistema ==="

echo "-> 1. Actualizando paquetes generales de Fedora..."
dnf upgrade --refresh -y --exclude="kernel-cachyos*"

echo "-> 2. Comprobando actualizaciones del kernel CachyOS..."
# Instala el nuevo kernel sin ejecutar el scriptlet posttrans que bloquea dnf
dnf upgrade -y "kernel-cachyos*" --setopt=tsflags=noscripts

echo "-> 3. Actualizando Flatpaks..."
flatpak update -y

if command -v akmods &>/dev/null; then
    echo "-> 4. Verificando y compilando módulos de NVIDIA..."
    KERNEL_CACHY=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core 2>/dev/null | sort -V | tail -n 1)
    
    if [ -n "$KERNEL_CACHY" ]; then
        if ! rpm -qa | grep -q "kmod-nvidia-${KERNEL_CACHY}"; then
            echo "   [!] Compilando driver NVIDIA para $KERNEL_CACHY (mostrando progreso)..."
            akmods --verbose --kernels "$KERNEL_CACHY"
            
            echo "   [!] Regenerando imagen de arranque (initramfs)..."
            dracut --force --hostonly --kver "$KERNEL_CACHY"
        else
            echo "   [OK] El módulo de NVIDIA ya está instalado para $KERNEL_CACHY."
        fi
    fi
fi

echo "-> 5. Limpiando kernels antiguos..."
dnf remove --oldinstallonly --setopt installonly_limit=2 kernel-cachyos kernel-cachyos-core kernel-cachyos-modules -y 2>/dev/null || true
dnf autoremove -y

echo "-> 6. Limpiando caché..."
dnf clean all

echo "=== Mantenimiento completado con éxito ==="
EOF

chmod +x /usr/local/sbin/mantenimiento
[ /usr/local/sbin/mantenimiento -ef /usr/local/bin/mantenimiento ] || ln -sf /usr/local/sbin/mantenimiento /usr/local/bin/mantenimiento

# Temporizador mensual automático (systemd timer)
echo " -> Programando ejecución mensual automática..."
cat << 'EOF' > /etc/systemd/system/mantenimiento-mensual.service
[Unit]
Description=Mantenimiento mensual del sistema (DNF, Flatpak, CachyOS y NVIDIA)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/mantenimiento
EOF

cat << 'EOF' > /etc/systemd/system/mantenimiento-mensual.timer
[Unit]
Description=Ejecutar mantenimiento del sistema una vez al mes

[Timer]
OnCalendar=monthly
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now mantenimiento-mensual.timer

# Paso 10: Diagnóstico
echo -e "\n${VERDE}[10/10] Diagnóstico de arranque...${NC}"
systemd-analyze || true
echo -e "\n${AZUL}Servicios más lentos (top 10):${NC}"
systemd-analyze blame | head -n 10 || true

# --- CIERRE ---
echo -e "\n${AZUL}=====================================================${NC}"
echo -e "            PROCESO DE CARGA TERMINADO               "
echo -e "${AZUL}=====================================================${NC}"
echo -e "${VERDE}Todo listo. Reinicia el equipo con: sudo reboot${NC}"
