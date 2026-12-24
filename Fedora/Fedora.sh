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
    TARGET_USER=$(awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)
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

# ============================================================
# AUTODETECCIÓN DE HARDWARE (CPU, GPU(s) Y TIPO DE EQUIPO)
# ============================================================
PERFIL_CPU="desconocido"
CPU_MODELO="Desconocido"
PERFIL_GPU="generica"
ES_PORTATIL=false
ES_HANDHELD=false
INSTALAR_NVIDIA=false
NVIDIA_OPEN=true
MODO_DECK=false
PAQUETES_GRAFICOS=""

# 1. Procesador
CPU_VENDOR=$(awk -F: '/^vendor_id/{gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || true)
CPU_MODELO=$(awk -F: '/^model name/{gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || true)
[ -z "$CPU_MODELO" ] && CPU_MODELO="Procesador no identificado"

case "$CPU_VENDOR" in
    AuthenticAMD) PERFIL_CPU="amd" ;;
    GenuineIntel) PERFIL_CPU="intel" ;;
    *)            PERFIL_CPU="desconocido" ;;
esac

# 2. Gráfica(s) PCI (sin depender de lspci)
TIENE_NVIDIA=false
TIENE_AMD_GPU=false
TIENE_INTEL_GPU=false

for dev in /sys/bus/pci/devices/*; do
    [ -r "$dev/class" ] && [ -r "$dev/vendor" ] || continue
    PCI_CLASS=$(cat "$dev/class" 2>/dev/null || true)
    case "$PCI_CLASS" in
        0x0300*|0x0302*|0x0380*)
            PCI_VENDOR=$(cat "$dev/vendor" 2>/dev/null || true)
            case "$PCI_VENDOR" in
                0x10de) TIENE_NVIDIA=true ;;
                0x1002) TIENE_AMD_GPU=true ;;
                0x8086) TIENE_INTEL_GPU=true ;;
            esac
            ;;
    esac
done

if [ "$TIENE_NVIDIA" = true ] && [ "$TIENE_INTEL_GPU" = true ]; then
    PERFIL_GPU="intel-nvidia"
elif [ "$TIENE_NVIDIA" = true ] && [ "$TIENE_AMD_GPU" = true ]; then
    PERFIL_GPU="amd-nvidia"
elif [ "$TIENE_NVIDIA" = true ]; then
    PERFIL_GPU="nvidia"
elif [ "$TIENE_AMD_GPU" = true ]; then
    PERFIL_GPU="amd"
elif [ "$TIENE_INTEL_GPU" = true ]; then
    PERFIL_GPU="intel"
else
    PERFIL_GPU="generica"
fi

# 3. Tipo de equipo (Portátil vs Sobremesa)
for bat in /sys/class/power_supply/BAT*; do
    if [ -d "$bat" ]; then
        ES_PORTATIL=true
        break
    fi
done

if [ "$ES_PORTATIL" = false ] && [ -r /sys/class/dmi/id/chassis_type ]; then
    CHASSIS_TYPE=$(cat /sys/class/dmi/id/chassis_type 2>/dev/null || true)
    case "$CHASSIS_TYPE" in
        8|9|10|14|31|32) ES_PORTATIL=true ;;
    esac
fi

describir_gpu() {
    case "$1" in
        nvidia)       echo "Solo NVIDIA" ;;
        amd)          echo "Solo AMD Radeon" ;;
        intel)        echo "Solo Intel" ;;
        intel-nvidia) echo "Híbrida (Intel + NVIDIA)" ;;
        amd-nvidia)   echo "Híbrida (AMD + NVIDIA)" ;;
        generica)     echo "Genérica / Máquina Virtual (Mesa)" ;;
    esac
}

actualizar_estado_nvidia() {
    case "$PERFIL_GPU" in
        nvidia|intel-nvidia|amd-nvidia) INSTALAR_NVIDIA=true ;;
        *)                              INSTALAR_NVIDIA=false ;;
    esac
}

configurar_paquetes_graficos() {
    local NVIDIA_PKG="akmod-nvidia"
    [ "$NVIDIA_OPEN" = true ] && NVIDIA_PKG="akmod-nvidia-open"

    case "$PERFIL_GPU" in
        nvidia)
            INSTALAR_NVIDIA=true
            PAQUETES_GRAFICOS="${NVIDIA_PKG} xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-libs.i686 libva-nvidia-driver libva-utils vulkan-loader vulkan-loader.i686"
            ;;
        amd)
            INSTALAR_NVIDIA=false
            PAQUETES_GRAFICOS="mesa-vulkan-drivers mesa-vulkan-drivers.i686 mesa-dri-drivers mesa-dri-drivers.i686 vulkan-loader vulkan-loader.i686 vulkan-tools libva-utils"
            ;;
        intel)
            INSTALAR_NVIDIA=false
            PAQUETES_GRAFICOS="mesa-vulkan-drivers mesa-vulkan-drivers.i686 mesa-dri-drivers mesa-dri-drivers.i686 intel-media-driver vulkan-loader vulkan-loader.i686 vulkan-tools libva-utils"
            ;;
        intel-nvidia)
            INSTALAR_NVIDIA=true
            PAQUETES_GRAFICOS="${NVIDIA_PKG} xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-libs.i686 libva-nvidia-driver libva-utils mesa-dri-drivers mesa-dri-drivers.i686 mesa-vulkan-drivers mesa-vulkan-drivers.i686 intel-media-driver vulkan-loader vulkan-loader.i686 switcheroo-control"
            ;;
        amd-nvidia)
            INSTALAR_NVIDIA=true
            PAQUETES_GRAFICOS="${NVIDIA_PKG} xorg-x11-drv-nvidia-cuda xorg-x11-drv-nvidia-libs.i686 libva-nvidia-driver libva-utils mesa-dri-drivers mesa-dri-drivers.i686 mesa-vulkan-drivers mesa-vulkan-drivers.i686 vulkan-loader vulkan-loader.i686 switcheroo-control"
            ;;
        generica)
            INSTALAR_NVIDIA=false
            PAQUETES_GRAFICOS="mesa-vulkan-drivers mesa-vulkan-drivers.i686 mesa-dri-drivers spice-vdagent mesa-dri-drivers.i686 vulkan-loader vulkan-loader.i686 vulkan-tools"
            ;;
    esac
}

menu_manual() {
    echo -e "\n${AMARILLO}--- Configuración manual de hardware ---${NC}"

    echo -e "\n${AMARILLO}1) Selecciona el procesador:${NC}"
    echo "  1) AMD"
    echo "  2) Intel"
    read -r -p "-> Procesador [1/2]: " op_cpu
    case "$op_cpu" in
        1) PERFIL_CPU="amd" ;;
        2) PERFIL_CPU="intel" ;;
        *)
            echo -e "${AMARILLO}Opción de procesador no válida. Saliendo.${NC}"
            exit 1
            ;;
    esac

    echo -e "\n${AMARILLO}2) Selecciona la configuración gráfica:${NC}"
    echo "  1) Solo NVIDIA"
    echo "  2) Solo AMD Radeon"
    echo "  3) Solo Intel (integrada / Arc)"
    echo "  4) Híbrida: Intel + NVIDIA"
    echo "  5) Híbrida: AMD + NVIDIA"
    echo "  6) Genérica / Máquina Virtual (Mesa)"
    read -r -p "-> Gráfica [1-6]: " op_gpu
    case "$op_gpu" in
        1) PERFIL_GPU="nvidia" ;;
        2) PERFIL_GPU="amd" ;;
        3) PERFIL_GPU="intel" ;;
        4) PERFIL_GPU="intel-nvidia" ;;
        5) PERFIL_GPU="amd-nvidia" ;;
        6) PERFIL_GPU="generica" ;;
        *)
            echo -e "${AMARILLO}Opción gráfica no válida. Saliendo.${NC}"
            exit 1
            ;;
    esac

    echo -e "\n${AMARILLO}3) Selecciona el tipo de equipo:${NC}"
    echo "  1) Sobremesa / HTPC"
    echo "  2) Portátil (genérico)"
    echo "  3) Consola / Handheld (PC portátil gaming)"
    read -r -p "-> Tipo de equipo [1-3]: " op_tipo
    case "$op_tipo" in
        1) ES_PORTATIL=false; ES_HANDHELD=false ;;
        2) ES_PORTATIL=true;  ES_HANDHELD=false ;;
        3) ES_PORTATIL=true;  ES_HANDHELD=true ;;
        *)
            echo -e "${AMARILLO}Opción de equipo no válida. Saliendo.${NC}"
            exit 1
            ;;
    esac
}
clear
echo -e "${AZUL}=====================================================${NC}"
echo -e "    LOADOUT PERSONALIZADO: FEDORA + GAMING + DOTFILES  "
echo -e "${AZUL}=====================================================${NC}"
echo -e "Usuario detectado: ${VERDE}$TARGET_USER${NC} ($USER_HOME)"

# ============================================================
# MENÚ PRINCIPAL: AUTODETECCIÓN O SELECCIÓN MANUAL SEPARADA
# ============================================================
TIPO_EQUIPO_TEXTO="Sobremesa"
[ "$ES_PORTATIL" = true ] && TIPO_EQUIPO_TEXTO="Portátil"

echo -e "\n${AZUL}Hardware detectado automáticamente:${NC}"
echo -e "  • Procesador : ${VERDE}${CPU_MODELO}${NC} [${PERFIL_CPU}]"
echo -e "  • Gráfica    : ${VERDE}$(describir_gpu "$PERFIL_GPU")${NC}"
echo -e "  • Equipo     : ${VERDE}${TIPO_EQUIPO_TEXTO}${NC}"

if [ "$PERFIL_CPU" = "desconocido" ]; then
    echo -e "\n${AMARILLO}No se pudo identificar automáticamente la marca del procesador.${NC}"
    menu_manual
else
    echo -e "\n${AMARILLO}¿Qué deseas hacer?${NC}"
    echo "  1) Usar esta configuración detectada (Recomendado)"
    echo "  2) Configurar manualmente (Procesador / Gráfica / Tipo de equipo)"
    read -r -p "-> Opción [1/2] (Enter = 1): " op_modo
    op_modo="${op_modo:-1}"
    case "$op_modo" in
        1) ;;
        2) menu_manual ;;
        *)
            echo -e "${AMARILLO}Opción no válida. Saliendo.${NC}"
            exit 1
            ;;
    esac
fi

actualizar_estado_nvidia

# ============================================================
# SELECCIÓN DE EDICIÓN: ESCRITORIO VS STEAMDECK (MODO JUEGO)
# ============================================================
DEFAULT_EDICION="1"
[ "$ES_HANDHELD" = true ] && DEFAULT_EDICION="2"

echo -e "\n${AMARILLO}Selecciona el modo de arranque / edición (estilo Bazzite):${NC}"
echo "  1) Escritorio KineticWE (equivalente a bazzite-kinetic / -nvidia)"
echo "     Arranca en Noctalia Greeter hacia el escritorio KineticWE."
echo "  2) SteamDeck / Consola HTPC (equivalente a bazzite-kinetic-deck / -deck-nvidia)"
echo "     Arranca directo en Modo Juego (SteamOS / Gamescope) y permite"
echo "     pasar a KineticWE sin contraseña y volver al Modo Juego desde el dock."
read -r -p "-> Edición [1/2] (Enter = ${DEFAULT_EDICION}): " op_edicion
op_edicion="${op_edicion:-$DEFAULT_EDICION}"

case "$op_edicion" in
    1) MODO_DECK=false ;;
    2)
        MODO_DECK=true
        if [ "$PERFIL_GPU" = "generica" ]; then
            echo -e "\n${AMARILLO}Aviso: Has elegido Modo SteamDeck con gráfica genérica/VM.${NC}"
            echo "Gamescope en modo embebido DRM suele fallar en máquinas virtuales sin GPU passthrough."
            read -r -p "¿Continuar igualmente con Modo SteamDeck? [s/N]: " resp_vm
            case "${resp_vm,,}" in
                s|si|sí|y|yes) ;;
                *) MODO_DECK=false ;;
            esac
        fi
        ;;
    *)
        echo -e "${AMARILLO}Opción de edición no válida. Saliendo.${NC}"
        exit 1
        ;;
esac

# ============================================================
# SELECCIÓN DE DRIVER NVIDIA (OPEN VS LEGACY) SI APLICA
# ============================================================
if [ "$INSTALAR_NVIDIA" = true ]; then
    echo -e "\n${AMARILLO}Selecciona el módulo de kernel NVIDIA:${NC}"
    echo "  1) NVIDIA Open (akmod-nvidia-open) — Recomendado (GTX 16xx / RTX 20xx-50xx y Modo SteamDeck)"
    echo "  2) NVIDIA Legacy / Propietario (akmod-nvidia) — Para GPUs GTX 10xx / 9xx o anteriores"
    read -r -p "-> Driver NVIDIA [1/2] (Enter = 1): " op_nv
    op_nv="${op_nv:-1}"
    case "$op_nv" in
        1) NVIDIA_OPEN=true ;;
        2) NVIDIA_OPEN=false ;;
        *)
            echo -e "${AMARILLO}Opción de driver NVIDIA no válida. Saliendo.${NC}"
            exit 1
            ;;
    esac
fi

configurar_paquetes_graficos

# ============================================================
# OPCIÓN ADICIONAL: IMPRESORAS Y ESCÁNERES
# ============================================================
echo -e "\n${AMARILLO}¿Deseas instalar soporte completo para impresoras y escáneres?${NC}"
read -r -p "-> Instalar impresoras y escáneres [s/N]: " resp_impresoras
case "${resp_impresoras,,}" in
    s|si|sí|y|yes)
        INSTALAR_IMPRESORAS=true
        ;;
    *)
        INSTALAR_IMPRESORAS=false
        ;;
esac

TIPO_EQUIPO_TEXTO="Sobremesa"
[ "$ES_PORTATIL" = true ] && TIPO_EQUIPO_TEXTO="Portátil"
[ "$ES_HANDHELD" = true ] && TIPO_EQUIPO_TEXTO="Consola / Handheld"
IMPRESORAS_TEXTO="No"
[ "$INSTALAR_IMPRESORAS" = true ] && IMPRESORAS_TEXTO="Sí"

if [ "$MODO_DECK" = true ]; then
    if [ "$INSTALAR_NVIDIA" = true ]; then
        EDICION_TEXTO="SteamDeck / HTPC NVIDIA (equivalente a bazzite-kinetic-deck-nvidia)"
    else
        EDICION_TEXTO="SteamDeck / HTPC AMD-Intel (equivalente a bazzite-kinetic-deck)"
    fi
else
    if [ "$INSTALAR_NVIDIA" = true ]; then
        if [ "$NVIDIA_OPEN" = true ]; then
            EDICION_TEXTO="Escritorio KineticWE NVIDIA Open (equivalente a bazzite-kinetic-nvidia-open)"
        else
            EDICION_TEXTO="Escritorio KineticWE NVIDIA Legacy (equivalente a bazzite-kinetic-nvidia)"
        fi
    else
        EDICION_TEXTO="Escritorio KineticWE AMD-Intel (equivalente a bazzite-kinetic)"
    fi
fi

echo -e "\n${AZUL}Resumen de instalación seleccionado:${NC}"
echo -e "  • Edición / Modo      : ${VERDE}${EDICION_TEXTO}${NC}"
echo -e "  • Procesador          : ${VERDE}${PERFIL_CPU^^}${NC}"
echo -e "  • Gráfica             : ${VERDE}$(describir_gpu "$PERFIL_GPU")${NC}"
if [ "$INSTALAR_NVIDIA" = true ]; then
    NV_MOD_TEXTO="Propietario (akmod-nvidia)"
    [ "$NVIDIA_OPEN" = true ] && NV_MOD_TEXTO="Open Kernel (akmod-nvidia-open)"
    echo -e "  • Driver NVIDIA       : ${VERDE}${NV_MOD_TEXTO}${NC}"
fi
echo -e "  • Tipo de equipo      : ${VERDE}${TIPO_EQUIPO_TEXTO}${NC}"
echo -e "  • Impresoras/Escáner  : ${VERDE}${IMPRESORAS_TEXTO}${NC}"

# --- PROCESAMIENTO E INSTALACIÓN ---
echo -e "\n${AZUL}=====================================================${NC}"
echo -e "              INICIANDO INSTALACIÓN                  "
echo -e "${AZUL}=====================================================${NC}"

# Paso 1: Actualización profunda y plugins base para Minimal
echo -e "\n${VERDE}[1/10] Limpiando caché, asegurando plugins DNF y actualizando el sistema...${NC}"
dnf clean metadata
dnf install -y dnf5-plugins
dnf upgrade --refresh -y --exclude="kernel,kernel-core,kernel-modules,kernel-modules-core,kernel-modules-extra,kernel-cachyos*"

# Paso 2: Configuración de Repositorios (idempotente para múltiples ejecuciones)
echo -e "\n${VERDE}[2/10] Configurando repositorios adicionales...${NC}"
dnf install -y flatpak
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

echo -e "${AZUL}Verificando RPM Fusion...${NC}"
RPMFUSION_PKGS=()
rpm -q rpmfusion-free-release &>/dev/null || RPMFUSION_PKGS+=("https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm")
rpm -q rpmfusion-nonfree-release &>/dev/null || RPMFUSION_PKGS+=("https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm")
if [ ${#RPMFUSION_PKGS[@]} -gt 0 ]; then
    dnf install -y "${RPMFUSION_PKGS[@]}"
fi

if [ "$INSTALAR_NVIDIA" = true ] && [ "$NVIDIA_OPEN" = true ]; then
    if ! rpm -q rpmfusion-nonfree-release-tainted &>/dev/null; then
        echo -e "${AZUL}Habilitando RPM Fusion Nonfree Tainted (akmod-nvidia-open)...${NC}"
        dnf install -y rpmfusion-nonfree-release-tainted
    fi
fi

if [ "$MODO_DECK" = true ]; then
    echo -e "${AZUL}Verificando repositorio Terra y Terra Extras (gamescope-session / terra-gamescope)...${NC}"
    if ! rpm -q terra-release &>/dev/null; then
        dnf5 install -y --nogpgcheck \
            --repofrompath "terra-bootstrap,https://repos.fyralabs.com/terra$(rpm -E %fedora)" \
            terra-release terra-gpg-keys
    fi
    if ! rpm -q terra-release-extras &>/dev/null; then
        dnf5 install -y terra-release-extras || true
    fi
fi

habilitar_copr() {
    local repo="$1"
    local repo_id="copr:copr.fedorainfracloud.org:${repo/\//:}"
    if ! dnf5 repolist --all 2>/dev/null | grep -q "^${repo_id}[[:space:]]"; then
        echo " -> Habilitando COPR ${repo}..."
        dnf5 copr enable "$repo" -y
    else
        echo " -> COPR ${repo} ya estaba configurado."
    fi
}

habilitar_copr "theblackdon/kwee"
habilitar_copr "bieszczaders/kernel-cachyos"
habilitar_copr "bieszczaders/kernel-cachyos-addons"
habilitar_copr "lemmy/favorites"

dnf makecache --refresh
# Paso 3: Aplicaciones base + pila mínima de escritorio Wayland y soporte Wi-Fi
echo -e "\n${VERDE}[3/10] Instalando entorno KineticWE, Wi-Fi, audio, portales y herramientas...${NC}"
dnf5 clean all
dnf5 makecache --refresh

dnf5 install -y \
    kineticwe kineticwe-greeter \
    qt5ct qt6ct socat \
    NetworkManager NetworkManager-wifi NetworkManager-tui wpa_supplicant iw wireless-regdb \
    bluez pciutils usbutils haruna \
    firefox fastfetch kitty fish loupe gnome-text-editor mediawriter 7zip git tar curl \
    xdg-user-dirs cava policycoreutils-python-utils

# Instalar luciole-git omitiendo el chequeo GPG si su firma en COPR falla en fc45
dnf5 install -y --nogpgcheck luciole-git

rpm -q alacritty &>/dev/null && dnf remove alacritty -y || true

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
        [ -f "$DIR_DOTFILES_ORIGEN/mimeapps.list" ] && cp "$DIR_DOTFILES_ORIGEN/mimeapps.list" /etc/skel/.config/mimeapps.list
        [ -f "$DIR_DOTFILES_ORIGEN/kdeglobals" ] && cp "$DIR_DOTFILES_ORIGEN/kdeglobals" /etc/skel/.config/kdeglobals
    
        for dir in kineticwe niri noctalia-kwe luciole gtk-3.0 gtk-4.0 qt5ct qt6ct xdg-desktop-portal; do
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

    echo " -> Inyectando JetBrainsMono Nerd Font y NotoColorEmoji..."
    mkdir -p /usr/share/fonts/jetbrains-mono-nerd /usr/share/fonts/NotoColorEmoji
    [ -f "$DIR_RECURSOS/JetBrainsMonoNerdFont-Regular.ttf" ] && cp "$DIR_RECURSOS/JetBrainsMonoNerdFont-Regular.ttf" /usr/share/fonts/jetbrains-mono-nerd/
    [ -f "$DIR_RECURSOS/JetBrainsMonoNerdFont-Bold.ttf" ] && cp "$DIR_RECURSOS/JetBrainsMonoNerdFont-Bold.ttf" /usr/share/fonts/jetbrains-mono-nerd/
    [ -f "$DIR_RECURSOS/NotoColorEmoji.ttf" ] && cp "$DIR_RECURSOS/NotoColorEmoji.ttf" /usr/share/fonts/NotoColorEmoji/
    chmod 644 /usr/share/fonts/jetbrains-mono-nerd/*.ttf /usr/share/fonts/NotoColorEmoji/*.ttf 2>/dev/null || true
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
echo -e "\n${VERDE}[5/10] Instalando Kernel de CachyOS, firmwares inalámbricos y optimizaciones...${NC}"
if rpm -q zram-generator-defaults &>/dev/null; then
    dnf swap zram-generator-defaults cachyos-settings -y
else
    dnf install -y cachyos-settings
fi
dnf install -y --exclude=scx-tools kernel-cachyos scx-scheds ananicy-cpp cachyos-ananicy-rules
setsebool -P domain_kernel_load_modules on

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

echo " -> Aplicando parámetros de memoria, red BBR, discos NVMe y shaders..."
cat << 'EOF' > /etc/sysctl.d/99-gaming-kinetic.conf
vm.max_map_count = 2147483642
vm.swappiness = 100
kernel.nmi_watchdog = 0
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.netdev_max_backlog = 16384
net.ipv4.tcp_fastopen = 3
EOF

mkdir -p /etc/udev/rules.d
cat << 'EOF' > /etc/udev/rules.d/60-ioschedulers.rules
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none"
ACTION=="add|change", KERNEL=="sd[a-z]*|mmcblk[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline"
ACTION=="add|change", KERNEL=="sd[a-z]*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="bfq"
EOF

mkdir -p /etc/environment.d
cat << 'EOF' > /etc/environment.d/90-gaming-shaders.conf
MESA_SHADER_CACHE_MAX_SIZE=12G
__GL_SHADER_DISK_CACHE=1
__GL_SHADER_DISK_CACHE_SIZE=10737418240
__GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
EOF

# En portátil no desactivamos powersave de Wi-Fi para ahorrar batería
if [ "$ES_PORTATIL" = false ]; then
    mkdir -p /etc/NetworkManager/conf.d
    cat << 'EOF' > /etc/NetworkManager/conf.d/99-wifi-powersave.conf
[connection]
wifi.powersave = 2
EOF
else
    rm -f /etc/NetworkManager/conf.d/99-wifi-powersave.conf
fi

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
systemctl disable iscsi-onboot.service iscsi-starter.service 2>/dev/null || true
systemctl enable NetworkManager.service bluetooth.service 2>/dev/null || true
rfkill unblock wifi 2>/dev/null || true

if ! grep -q "^exclude=kernel " /etc/dnf/dnf.conf; then
    echo "exclude=kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra kernel-devel" >> /etc/dnf/dnf.conf
fi

# Firmwares completos Wi-Fi / Bluetooth y de sistema (común a todos los perfiles)
echo " -> Instalando firmwares Wi-Fi, Bluetooth y de sistema..."
dnf5 install -y --skip-unavailable \
    linux-firmware \
    iwlwifi-mvm-firmware iwlwifi-dvm-firmware iwlwifi-mld-firmware iwlbluetooth-firmware \
    atheros-firmware mt7xxx-firmware realtek-firmware brcmfmac-firmware \
    libertas-firmware nxpwireless-firmware

# Configuración específica de CPU y perfil energético (genérico para sobremesa/portátil)
dnf install -y tuned tuned-ppd
if [ "$PERFIL_CPU" = "intel" ]; then
    echo " -> Instalando thermald para procesador Intel..."
    dnf install -y thermald
    systemctl enable --now thermald || true
fi

systemctl enable --now tuned tuned-ppd
if [ "$ES_PORTATIL" = true ]; then
    echo " -> Aplicando perfil energético balanced (portátil/handheld)..."
    tuned-adm profile balanced || true
else
    echo " -> Aplicando perfil energético latency-performance (sobremesa/HTPC)..."
    tuned-adm profile latency-performance || true
fi
# Paso 6: Aplicaciones de Gaming, Drivers Gráficos y (opcional) Impresoras/Escáneres
echo -e "\n${VERDE}[6/10] Instalando aplicaciones de juegos...${NC}"
if [ "$MODO_DECK" = true ]; then
    dnf5 install -y terra-release-extras || true
    GAMESCOPE_PKG="gamescope"
    if dnf5 -q repoquery --available terra-gamescope 2>/dev/null | grep -q .; then
        GAMESCOPE_PKG="terra-gamescope"
    fi
    dnf5 install -y --allowerasing \
        discord protonplus steam mangohud gamemode python3-gobject \
        xorg-x11-server-Xwayland \
        "$GAMESCOPE_PKG" gamescope-session gamescope-session-steam game-devices-udev

    if systemctl cat cardwired.service &>/dev/null; then
        echo " -> Habilitando servicio cardwired para Steam Gaming Mode..."
        systemctl enable cardwired.service || true
    fi
else
    dnf5 install -y discord protonplus steam mangohud gamescope gamemode python3-gobject
fi

if rpm -q ffmpeg-free &>/dev/null; then
    dnf swap ffmpeg-free ffmpeg --allowerasing -y
else
    dnf install ffmpeg --allowerasing -y
fi
dnf install @multimedia --setopt="install_weak_deps=False" --exclude=PackageKit-gstreamer-plugin -y

cat << 'EOF' > /usr/bin/game-perf
#!/usr/bin/env python3
import os
import shutil
import signal
import struct
import subprocess
import sys


def hold_power_profile():
    try:
        from gi.repository import Gio, GLib

        bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        for name, path in (
            ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles"),
            ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles"),
        ):
            try:
                res = bus.call_sync(
                    name,
                    path,
                    name,
                    "HoldProfile",
                    GLib.Variant("(sss)", ("performance", "Gaming via game-perf", "game-perf")),
                    GLib.VariantType("(u)"),
                    Gio.DBusCallFlags.NONE,
                    2000,
                    None,
                )
                cookie = res.unpack()[0]
                return bus, name, path, cookie
            except Exception:
                continue
    except Exception:
        pass
    return None


def release_power_profile(hold):
    if not hold:
        return
    bus, name, path, cookie = hold
    try:
        from gi.repository import Gio, GLib

        bus.call_sync(
            name,
            path,
            name,
            "ReleaseProfile",
            GLib.Variant("(u)", (cookie,)),
            None,
            Gio.DBusCallFlags.NONE,
            2000,
            None,
        )
    except Exception:
        pass


def open_dma_latency():
    try:
        fd = os.open("/dev/cpu_dma_latency", os.O_WRONLY)
        os.write(fd, struct.pack("i", 0))
        return fd
    except OSError:
        return None


def main():
    if len(sys.argv) < 2:
        print("Uso: game-perf <comando> [args...]", file=sys.stderr)
        sys.exit(1)

    cmd = sys.argv[1:]
    if shutil.which("gamemoderun"):
        cmd = ["gamemoderun", *cmd]

    hold = hold_power_profile()
    dma_fd = open_dma_latency()
    proc = None

    def handle_signal(signum, _frame):
        if proc and proc.poll() is None:
            proc.send_signal(signum)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGHUP, handle_signal)

    try:
        proc = subprocess.Popen(cmd)
        sys.exit(proc.wait())
    finally:
        if dma_fd is not None:
            try:
                os.close(dma_fd)
            except OSError:
                pass
        release_power_profile(hold)


if __name__ == "__main__":
    main()
EOF
chmod 755 /usr/bin/game-perf

echo " -> Instalando drivers gráficos ($(describir_gpu "$PERFIL_GPU"))..."
dnf install -y $PAQUETES_GRAFICOS

if rpm -q switcheroo-control &>/dev/null; then
    systemctl enable switcheroo-control.service || true
fi

if [ "$INSTALAR_IMPRESORAS" = true ]; then
    echo " -> Instalando soporte completo para impresoras y escáneres (CUPS + SANE + drivers)..."
    dnf5 install -y --skip-unavailable \
        cups cups-filters cups-browsed ipp-usb avahi nss-mdns \
        system-config-printer bluez-cups cups-pdf \
        gutenprint gutenprint-cups \
        hplip hplip-gui \
        epson-inkjet-printer-escpr epson-inkjet-printer-escpr2 \
        printer-driver-brlaser splix \
        foomatic foomatic-db foomatic-db-ppds ghostscript-cups poppler-utils \
        sane-backends sane-backends-drivers-scanners sane-airscan simple-scan

    systemctl enable --now cups.service avahi-daemon.service 2>/dev/null || true

    usermod -aG lp "$TARGET_USER" 2>/dev/null || true
    getent group lpadmin >/dev/null && usermod -aG lpadmin "$TARGET_USER" 2>/dev/null || true
    getent group scanner >/dev/null && usermod -aG scanner "$TARGET_USER" 2>/dev/null || true

    if command -v firewall-cmd &>/dev/null; then
        if systemctl is-active --quiet firewalld; then
            firewall-cmd --permanent --add-service=mdns --add-service=ipp --add-service=ipp-client 2>/dev/null || true
            firewall-cmd --reload 2>/dev/null || true
        elif command -v firewall-offline-cmd &>/dev/null; then
            firewall-offline-cmd --add-service=mdns --add-service=ipp --add-service=ipp-client 2>/dev/null || true
        fi
    fi
fi
# Paso 7: Activos estéticos, rutas por usuario y Greeter gráfico
echo -e "\n${VERDE}[7/10] Descargando activos estéticos (IconsWalls) y configurando rutas...${NC}"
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

mkdir -p /etc/xdg
cat << 'EOF' > /etc/xdg/mimeapps.list
[Default Applications]
inode/directory=dev.noctalia.luciole.desktop
EOF
chmod 644 /etc/xdg/mimeapps.list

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
    "$HOME/.config/noctalia-kwe/templates.toml" \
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
Before=graphical-session-pre.target kineticwe-shell.service noctalia-kwe.service

[Service]
Type=oneshot
ExecStart=/usr/libexec/kinetic-user-init
RemainAfterExit=yes

[Install]
WantedBy=default.target
EOF

ln -sf /usr/lib/systemd/user/kinetic-user-init.service \
       /etc/systemd/user/default.target.wants/kinetic-user-init.service

for cfg in \
    "$USER_HOME/.config/noctalia-kwe/noctalia-config.toml" \
    "$USER_HOME/.config/noctalia-kwe/templates.toml" \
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
rm -f "$USER_HOME/.local/state/kinetic-user-init.done"
chown -R "$TARGET_USER:$USER_GROUP" "$USER_HOME/.config"
# Paso 8: Greeter / Modo SteamDeck, Drivers NVIDIA, Flatpak e Initramfs
echo -e "\n${VERDE}[8/10] Configurando entorno gráfico, drivers, Bambu Studio e initramfs...${NC}"

mkdir -p /usr/share/kineticos
cat << 'EOF' > /usr/share/kineticos/greeter.toml
[appearance]
scheme = "Noctalia"
EOF

cat << 'EOF' > /usr/lib/tmpfiles.d/kinetic-greeter.conf
d /var/lib/greetd 0755 greetd greetd -
d /var/lib/greetd/.config 0755 greetd greetd -
d /var/lib/greetd/.config/systemd 0755 greetd greetd -
d /var/lib/greetd/.config/systemd/user 0755 greetd greetd -
L+ /var/lib/greetd/.config/systemd/user/xdg-desktop-portal.service - - - - /dev/null
d /var/lib/noctalia-greeter 0750 greetd greetd -
C /var/lib/noctalia-greeter/greeter.toml 0644 greetd greetd - /usr/share/kineticos/greeter.toml
Z /var/lib/noctalia-greeter - - -
EOF

systemd-tmpfiles --create /usr/lib/tmpfiles.d/kinetic-greeter.conf

mkdir -p /etc/greetd

if [ "$MODO_DECK" = true ]; then
    echo " -> Configurando arranque en Steam Gaming Mode y cambio a KineticWE..."

    # Permitir a TARGET_USER y al grupo wheel abrir sesión vía greetd IPC sin contraseña
    PAM_GREETD=""
    if [ -f /etc/pam.d/greetd ]; then
        PAM_GREETD="/etc/pam.d/greetd"
    elif [ -f /usr/lib/pam.d/greetd ]; then
        cp /usr/lib/pam.d/greetd /etc/pam.d/greetd
        PAM_GREETD="/etc/pam.d/greetd"
    fi

    if [ -n "$PAM_GREETD" ] && ! grep -q "pam_succeed_if.so" "$PAM_GREETD"; then
        sed -i "1i auth       sufficient   pam_succeed_if.so quiet user = ${TARGET_USER}" "$PAM_GREETD"
        sed -i "2i auth       sufficient   pam_succeed_if.so quiet user ingroup wheel" "$PAM_GREETD"
    fi

    mkdir -p /etc/kineticos
    cat << EOF > /etc/kineticos/deck-session.env
DECK_USER="${TARGET_USER}"
SESSION_ARG="steam"
EOF

cat << 'EOF' > /usr/libexec/kineticos-autologin-greeter
#!/usr/bin/env python3
import json
import os
import pwd
import socket
import struct
import sys

DECK_USER = ""
if os.path.exists("/etc/kineticos/deck-session.env"):
    with open("/etc/kineticos/deck-session.env", "r") as f:
        for line in f:
            if line.startswith("DECK_USER="):
                DECK_USER = line.split("=", 1)[1].strip().strip('"').strip("'")
                break

if not DECK_USER:
    for entry in sorted(pwd.getpwall(), key=lambda u: u.pw_uid):
        if 1000 <= entry.pw_uid < 60000 and not entry.pw_shell.endswith(("nologin", "false")):
            DECK_USER = entry.pw_name
            break

if not DECK_USER:
    sys.stderr.write("kineticos-autologin-greeter: no se encontró ningún usuario humano (UID 1000-59999).\n")
    sys.exit(1)

def send(sock, msg):
    payload = json.dumps(msg).encode("utf-8")
    sock.sendall(struct.pack("=I", len(payload)) + payload)
    raw_len = sock.recv(4)
    if not raw_len:
        return {}
    length = struct.unpack("=I", raw_len)[0]
    return json.loads(sock.recv(length).decode("utf-8"))

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.environ["GREETD_SOCK"])
res = send(s, {"type": "create_session", "username": DECK_USER})
while res.get("type") == "auth_message":
    res = send(s, {"type": "post_auth_message_response"})
if res.get("type") == "error":
    sys.stderr.write(f"greetd create_session error: {res}\n")
    sys.exit(1)
res = send(s, {"type": "start_session", "cmd": ["/usr/libexec/kineticos-session-launcher"], "env": []})
s.close()
if res.get("type") == "error":
    sys.stderr.write(f"greetd start_session error: {res}\n")
    sys.exit(1)
EOF
    chmod 755 /usr/libexec/kineticos-autologin-greeter

    DESKTOP_EXEC="/usr/bin/start-kineticwe"
    if [ -f /usr/share/wayland-sessions/KineticWE.desktop ]; then
        EXEC_LINE=$(grep -m1 '^Exec=' /usr/share/wayland-sessions/KineticWE.desktop | cut -d= -f2- || true)
        [ -n "$EXEC_LINE" ] && DESKTOP_EXEC="$EXEC_LINE"
    fi

    cat << EOF > /usr/libexec/kineticos-session-launcher
#!/usr/bin/env bash
set -euo pipefail

SESSION_ARG="steam"
if [ -f /etc/kineticos/deck-session.env ]; then
    # shellcheck source=/dev/null
    source /etc/kineticos/deck-session.env
fi

# 1. Limpiar restos y variables de sesión gráfica anterior antes de arrancar Gamescope
systemctl --user stop xdg-desktop-portal-kwe.service kineticwe-shell.service gamescope-session-plus@steam.service gamescope-session-plus@ogui-steam.service 2>/dev/null || true
systemctl --user reset-failed xdg-desktop-portal-kwe.service kineticwe-shell.service gamescope-session-plus@steam.service gamescope-session-plus@ogui-steam.service 2>/dev/null || true
systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY 2>/dev/null || true

# 2. Arranca Steam Gaming Mode; al pulsar "Cambiar al escritorio" este comando termina limpiamente
/usr/bin/gamescope-session-plus "\${SESSION_ARG}" || true

# 3. Limpiar variables antes de abrir KineticWE y esperar a que gamescope cierre
systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    pgrep -x gamescope >/dev/null || break
    sleep 0.1
done

# 4. Entra directo al escritorio KineticWE sin pasar por login ni greeter
exec ${DESKTOP_EXEC}
EOF
    chmod 755 /usr/libexec/kineticos-session-launcher

    cat << 'EOF' > /etc/greetd/config.toml
[terminal]
vt = 2

[default_session]
command = "/usr/libexec/kineticos-autologin-greeter"
user = "greetd"
EOF

    cat << 'EOF' > /etc/systemd/system/kineticos-enter-gamemode.service
[Unit]
Description=Cambiar a Steam Gaming Mode (sesión única en greetd)

[Service]
Type=oneshot
ExecStart=/usr/bin/systemctl stop greetd.service
ExecStart=/bin/sleep 0.5
ExecStart=/usr/bin/systemctl start greetd.service
EOF

    cat << 'EOF' > /usr/libexec/ir-a-gamemode
#!/usr/bin/env bash
exec /usr/bin/sudo -n /usr/bin/systemctl start --no-block kineticos-enter-gamemode.service
EOF
    chmod 755 /usr/libexec/ir-a-gamemode

    mkdir -p /etc/sudoers.d
    cat << EOF > /etc/sudoers.d/kineticos-gamemode
%wheel ALL=(root) NOPASSWD: /usr/bin/systemctl start --no-block kineticos-enter-gamemode.service
${TARGET_USER} ALL=(root) NOPASSWD: /usr/bin/systemctl start --no-block kineticos-enter-gamemode.service
EOF
    chmod 440 /etc/sudoers.d/kineticos-gamemode

    mkdir -p /etc/polkit-1/rules.d
    cat << 'EOF' > /etc/polkit-1/rules.d/50-kineticos-gamemode.rules
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        action.lookup("unit") == "kineticos-enter-gamemode.service" &&
        subject.isInGroup("wheel") &&
        subject.local) {
        return polkit.Result.YES;
    }
});
EOF

    cat << 'EOF' > /usr/share/applications/volver-a-gamemode.desktop
[Desktop Entry]
Name=Volver al Modo Juego
Name[en]=Return to Gaming Mode
Comment=Entrar en Steam Gaming Mode nativo sin reiniciar
Comment[en]=Enter native Steam Gaming Mode without rebooting
Exec=/usr/libexec/ir-a-gamemode
Icon=input-gaming
Terminal=false
Type=Application
Categories=Game;System;
EOF

    for cfg_noctalia in \
        "/etc/skel/.config/noctalia-kwe/noctalia-config.toml" \
        "$USER_HOME/.config/noctalia-kwe/noctalia-config.toml"; do
        if [ -f "$cfg_noctalia" ] && grep -q '"dev.kineticwe.Settings"' "$cfg_noctalia" && ! grep -q '"volver-a-gamemode"' "$cfg_noctalia"; then
            sed -i 's/"dev.kineticwe.Settings"/"dev.kineticwe.Settings",\n    "volver-a-gamemode"/' "$cfg_noctalia"
            python3 -c "import tomllib, sys; tomllib.load(open(sys.argv[1], 'rb'))" "$cfg_noctalia" || true
        fi
    done
    chown -R "$TARGET_USER:$USER_GROUP" "$USER_HOME/.config/noctalia-kwe"

    restorecon -Rv /usr/libexec/kineticos-* /usr/libexec/ir-a-gamemode /etc/kineticos 2>/dev/null || true
else
    cat << 'EOF' > /etc/greetd/config.toml
[terminal]
vt = 2

[default_session]
command = "/usr/bin/noctalia-greeter-session -- --session KineticWE"
user = "greetd"
EOF
fi
semanage fcontext -a -t xdm_var_lib_t '/var/lib/noctalia-greeter(/.*)?' 2>/dev/null || \
semanage fcontext -m -t xdm_var_lib_t '/var/lib/noctalia-greeter(/.*)?' 2>/dev/null || true
restorecon -Rv /var/lib/noctalia-greeter 2>/dev/null || true

systemctl disable sddm.service gdm.service plasmalogin.service 2>/dev/null || true
systemctl set-default graphical.target
systemctl enable greetd.service

if [ "$INSTALAR_NVIDIA" = true ]; then
    echo " -> Aplicando perfil NVIDIA Wayland para KineticWE y Noctalia..."
    mkdir -p /etc/nvidia/nvidia-application-profiles-rc.d
    cat << 'EOF' > /etc/nvidia/nvidia-application-profiles-rc.d/50-limit-free-buffer-pool-in-wayland-compositors.json
{
    "rules": [
        {
            "pattern": {
                "feature": "procname",
                "matches": "kinetic-we"
            },
            "profile": "KineticWE Compositor Profile"
        },
        {
            "pattern": {
                "feature": "procname",
                "matches": "noctalia-kwe"
            },
            "profile": "Limit Free Buffer Pool On Wayland Compositors"
        }
    ],
    "profiles": [
        {
            "name": "KineticWE Compositor Profile",
            "settings": [
                {
                    "key": "GLVidHeapReuseRatio",
                    "value": 0
                },
                {
                    "key": "HWSTATE_PER_CTX",
                    "value": 2
                }
            ]
        },
        {
            "name": "Limit Free Buffer Pool On Wayland Compositors",
            "settings": [
                {
                    "key": "GLVidHeapReuseRatio",
                    "value": 0
                }
            ]
        }
    ]
}
EOF
    chmod 644 /etc/nvidia/nvidia-application-profiles-rc.d/50-limit-free-buffer-pool-in-wayland-compositors.json

    echo " -> Compilando módulo del kernel NVIDIA (puede tardar un par de minutos)..."
    KERNEL_CACHY=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core | sort -V | tail -n 1)
    akmods --force --kernels "$KERNEL_CACHY" || true
else
    echo " -> Sin GPU NVIDIA: no se instalan drivers propietarios."
fi

echo " -> Instalando Bambu Studio y sincronizando Flatpak..."
flatpak install -y flathub com.bambulab.BambuStudio
flatpak update -y

echo " -> Regenerando initramfs en modo hostonly para CachyOS..."
KERNEL_CACHY=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core | sort -V | tail -n 1)
dracut --force --hostonly --kver "$KERNEL_CACHY"

echo " -> Reduciendo GRUB_TIMEOUT a 2 segundos..."
if grep -q '^GRUB_TIMEOUT=' /etc/default/grub; then
    sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=2/' /etc/default/grub
else
    echo 'GRUB_TIMEOUT=2' >> /etc/default/grub
fi
grub2-mkconfig -o /boot/grub2/grub.cfg

KERNEL_ARGS="plymouth.enable=0 split_lock_detect=off"
if [ "$INSTALAR_NVIDIA" = true ]; then
    KERNEL_ARGS="$KERNEL_ARGS nvidia-drm.modeset=1 nvidia-drm.fbdev=1"
fi
if [ "$MODO_DECK" = true ]; then
    KERNEL_ARGS="$KERNEL_ARGS rcutree.enable_rcu_lazy=1"
fi
grubby --update-kernel=ALL --remove-args="$KERNEL_ARGS" 2>/dev/null || true
grubby --update-kernel=ALL --args="$KERNEL_ARGS" || true

# Paso 9: Automatización y Red de Seguridad
echo -e "\n${VERDE}[9/10] Configurando automatizaciones de mantenimiento...${NC}"

if [ "$(stat -f -c %T /)" = "btrfs" ]; then
    echo " -> Configurando Snapper para snapshots de BTRFS..."
    dnf install -y snapper python3-dnf-plugin-snapper
    snapper -c root create-config / 2>/dev/null || true
    systemctl enable --now snapper-timeline.timer
    systemctl enable --now snapper-cleanup.timer
else
    echo " -> Raíz no es BTRFS (es $(stat -f -c %T /)). Omitiendo Snapper..."
fi

echo " -> Creando script de mantenimiento en /usr/local/sbin/mantenimiento..."
mkdir -p /usr/local/sbin /usr/local/bin

cat << 'EOF' > /usr/local/sbin/mantenimiento
#!/bin/bash

if [ "$EUID" -ne 0 ]; then
    echo -e "\e[31m[ERROR]\e[0m Este script requiere permisos de administrador."
    echo -e "Por favor, ejecútalo usando: \e[1msudo mantenimiento\e[0m"
    exit 1
fi

set -e

source /etc/os-release

echo "=== Iniciando mantenimiento del sistema ($NAME) ==="

if [[ "$ID" == "fedora" ]]; then
    echo "-> 1. Actualizando paquetes generales (excluyendo kernel)..."
    dnf upgrade --refresh -y --exclude="kernel-cachyos*"

    echo "-> 2. Actualizando Flatpaks..."
    flatpak update -y

    echo "-> 3. Limpiando kernels antiguos y paquetes huérfanos..."
    OLD_KERNELS=$(dnf repoquery --installonly --latest-limit=-2 -q)
    [ -n "$OLD_KERNELS" ] && dnf remove -y $OLD_KERNELS || true
    dnf autoremove -y

    set +e
    dnf check-update "kernel-cachyos*" >/dev/null 2>&1
    KERNEL_UPDATE=$?
    set -e

    if [ "$KERNEL_UPDATE" -eq 100 ]; then
        echo -e "\n\e[1;33m========================================================\e[0m"
        echo -e "\e[1;33m [!] ¡EH! Tienes un nuevo kernel de CachyOS disponible.\e[0m"
        echo -e "\e[1;33m========================================================\e[0m"
        read -rp "¿Quieres instalarlo y compilar NVIDIA ahora? [s/N]: " RESPUESTA

        if [[ "$RESPUESTA" =~ ^[sS]$ ]]; then
            echo -e "\n-> Instalando paquetes del kernel CachyOS..."
            dnf upgrade -y --setopt=tsflags=noscripts "kernel-cachyos*"

            NEW_KVER=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-cachyos-core | sort -V | tail -n 1)

            echo "-> Compilando módulo NVIDIA para $NEW_KVER..."
            akmods --force --kernels "$NEW_KVER"

            echo "-> Generando imagen de arranque y actualizando GRUB..."
            kernel-install add "$NEW_KVER" "/lib/modules/$NEW_KVER/vmlinuz"

            echo -e "\n\e[1;32m[OK] Kernel $NEW_KVER y driver NVIDIA listos. Reinicia cuando quieras.\e[0m\n"
        else
            echo -e "\n\e[36m[INFO]\e[0m Instalación del kernel pospuesta. Te volverá a avisar la próxima vez.\n"
        fi
    fi

    dnf clean all
fi

echo "=== Mantenimiento completado con éxito ==="
EOF

chmod +x /usr/local/sbin/mantenimiento
[ /usr/local/sbin/mantenimiento -ef /usr/local/bin/mantenimiento ] || ln -sf /usr/local/sbin/mantenimiento /usr/local/bin/mantenimiento

# Paso 10: Diagnóstico
echo -e "\n${VERDE}[10/10] Diagnóstico de arranque...${NC}"
systemd-analyze || true
echo -e "\n${AZUL}Servicios más lentos (top 10):${NC}"
systemd-analyze blame | head -n 10 || true

echo -e "\n${AZUL}=====================================================${NC}"
echo -e "            PROCESO DE CARGA TERMINADO               "
echo -e "${AZUL}=====================================================${NC}"
echo -e "Edición aplicada: ${VERDE}${EDICION_TEXTO}${NC}"
echo -e "${VERDE}Todo listo. Reinicia el equipo con: sudo reboot${NC}"
