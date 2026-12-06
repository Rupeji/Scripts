#!/usr/bin/env bash

# =====================================================================
# COCINADOR DE ISO PERSONALIZADA (Bazzite + KineticWE)
# =====================================================================

# Resolver ruta real del script (funciona con espacios, symlinks, pendrives, etc.)
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
    DIR="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
RUTA_DESTINO="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"

if [ -z "$RUTA_DESTINO" ] || [ "$RUTA_DESTINO" = "/" ]; then
    RUTA_DESTINO="$HOME"
fi

# Detectar método de elevación de privilegios (root, sudo o doas)
if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
elif command -v sudo &>/dev/null; then
    SUDO="sudo"
elif command -v doas &>/dev/null; then
    SUDO="doas"
else
    echo "Error: Se necesitan privilegios de administrador (root, sudo o doas)."
    exit 1
fi

TARGET_USER="${SUDO_USER:-$USER}"
TARGET_GROUP="$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")"

TEMP_IMAGE="localhost/bazzite-kinetic-iso-prep:latest"
BIB_IMAGE="quay.io/centos-bootc/bootc-image-builder:latest"

# Variables de sesión / temporales
WORK_DIR=""
VARIANTE_NOMBRE=""
IMAGE_URI=""
ISO_FILENAME=""

VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
ROJO='\033[0;31m'
NEGRITA='\033[1m'
NC='\033[0m'

limpiar_temporales_sesion() {
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        $SUDO rm -rf "$WORK_DIR" &>/dev/null || true
    fi
    if command -v podman &>/dev/null; then
        $SUDO podman rmi -f "$TEMP_IMAGE" &>/dev/null || true
    fi
    WORK_DIR=""
}

trap limpiar_temporales_sesion EXIT INT TERM

pausar() {
    echo -e "\n${AMARILLO}Presiona [Intro] para continuar...${NC}"
    read -r
}

obtener_fs_tipo() {
    local ruta="$1"
    local fs=""
    fs=$(df -PT "$ruta" 2>/dev/null | awk 'NR==2 {print $2}')
    if [ -z "$fs" ] && command -v findmnt &>/dev/null; then
        fs=$(findmnt -n -o FSTYPE --target "$ruta" 2>/dev/null)
    fi
    if [ -z "$fs" ] && command -v stat &>/dev/null; then
        fs=$(stat -f -c '%T' "$ruta" 2>/dev/null)
    fi
    echo "$fs"
}

obtener_espacio_libre_gb() {
    local ruta="$1"
    local kb
    kb=$(df -Pk "$ruta" 2>/dev/null | awk 'NR==2 {print $4}')
    if [ -n "$kb" ] && [ "$kb" -gt 0 ] 2>/dev/null; then
        echo $((kb / 1024 / 1024))
    else
        echo "0"
    fi
}

es_fs_posix() {
    case "$1" in
        ext2|ext3|ext4|btrfs|xfs|f2fs|zfs|jfs|reiserfs|tmpfs|overlay)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

seleccionar_workdir() {
    local candidatos=("/var/tmp")
    local mejor_base=""
    local mejor_espacio=0

    # Añadir $HOME/.cache si existe y es POSIX (útil si /var/tmp tiene poco espacio y /home es otra partición)
    if [ -n "$HOME" ] && [ -d "$HOME" ]; then
        mkdir -p "$HOME/.cache" 2>/dev/null || true
        if [ -d "$HOME/.cache" ]; then
            candidatos+=("$HOME/.cache")
        fi
    fi

    # Añadir $RUTA_DESTINO solo si está en un sistema de archivos nativo POSIX
    local fs_dest
    fs_dest=$(obtener_fs_tipo "$RUTA_DESTINO")
    if es_fs_posix "$fs_dest"; then
        candidatos+=("$RUTA_DESTINO")
    fi

    for base in "${candidatos[@]}"; do
        local fs_base
        fs_base=$(obtener_fs_tipo "$base")
        if es_fs_posix "$fs_base" && [ "$fs_base" != "tmpfs" ]; then
            local libre
            libre=$(obtener_espacio_libre_gb "$base")
            if [ "$libre" -gt "$mejor_espacio" ]; then
                mejor_espacio="$libre"
                mejor_base="$base"
            fi
        fi
    done

    # Fallback a /var/tmp si no se encontró otro
    if [ -z "$mejor_base" ]; then
        mejor_base="/var/tmp"
    fi

    WORK_DIR="${mejor_base}/.cocinaisos-build-$$"
    $SUDO mkdir -p "$WORK_DIR/ctx"
}

seleccionar_variante() {
    while true; do
        clear
        echo -e "${AZUL}╔═══════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${AZUL}║${NC}   🎯 ${NEGRITA}SELECCIONA LA VARIANTE DE BAZZITE KINETICWE A COCINAR${NC}    ${AZUL}║${NC}"
        echo -e "${AZUL}╠═══════════════════════════════════════════════════════════════╣${NC}"
        echo -e "${AZUL}║${NC}  🖥️  ${VERDE}SOBREMESA Y PORTÁTILES (Desktop & Laptops)${NC}               ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}1)${NC} Bazzite Kineticwe       (AMD / Intel)                   ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}2)${NC} Bazzite Kineticwe       (NVIDIA Viejas)                 ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}3)${NC} Bazzite Kineticwe       (NVIDIA Nuevas)                 ${AZUL}║${NC}"
        echo -e "${AZUL}╠───────────────────────────────────────────────────────────────╣${NC}"
        echo -e "${AZUL}║${NC}  🎮  ${AMARILLO}CONSOLAS PORTÁTILES (Handhelds)${NC}                          ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${AMARILLO}4)${NC} Bazzite Kineticwe Deck  (AMD / Intel)                   ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${AMARILLO}5)${NC} Bazzite Kineticwe Deck  (NVIDIA)                        ${AZUL}║${NC}"
        echo -e "${AZUL}╠═══════════════════════════════════════════════════════════════╣${NC}"
        echo -e "${AZUL}║${NC}    ${ROJO}0)${NC} Salir                                                   ${AZUL}║${NC}"
        echo -e "${AZUL}╚═══════════════════════════════════════════════════════════════╝${NC}"
        echo ""

        read -rp " 👉 Elige una build [0-5]: " op_var

        case $op_var in
            1)
                VARIANTE_NOMBRE="Bazzite Kineticwe (AMD/Intel Desktop & Laptops)"
                IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic:latest"
                ISO_FILENAME="bazzite-kinetic.iso"
                return 0
                ;;
            2)
                VARIANTE_NOMBRE="Bazzite Kineticwe (NVIDIA Viejas Desktop & Laptops)"
                IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic-nvidia:latest"
                ISO_FILENAME="bazzite-kinetic-nvidia.iso"
                return 0
                ;;
            3)
                VARIANTE_NOMBRE="Bazzite Kineticwe (NVIDIA Nuevas Desktop & Laptops)"
                IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic-nvidia-open:latest"
                ISO_FILENAME="bazzite-kinetic-nvidia-open.iso"
                return 0
                ;;
            4)
                VARIANTE_NOMBRE="Bazzite Kineticwe Deck (AMD/Intel Handhelds)"
                IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic-deck:latest"
                ISO_FILENAME="bazzite-kinetic-deck.iso"
                return 0
                ;;
            5)
                VARIANTE_NOMBRE="Bazzite Kineticwe Deck (NVIDIA Handhelds)"
                IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic-deck-nvidia:latest"
                ISO_FILENAME="bazzite-kinetic-deck-nvidia.iso"
                return 0
                ;;
            0)
                echo -e "\n${VERDE}Saliendo... ¡Hasta luego!${NC}"
                exit 0
                ;;
            *)
                echo -e "\n${ROJO}Opción incorrecta.${NC}"
                sleep 1.2
                ;;
        esac
    done
}

configurar_entorno_podman() {
    if command -v systemctl &>/dev/null; then
        $SUDO systemctl enable --now podman.socket &>/dev/null || true
    fi

    # Algunas distros mínimas (Arch/Gentoo/Alpine) pueden no traer policy.json creado
    if [ ! -f /etc/containers/policy.json ]; then
        echo -e "${AMARILLO}[!] Creando /etc/containers/policy.json por defecto...${NC}"
        $SUDO mkdir -p /etc/containers
        printf '{\n  "default": [\n    {\n      "type": "insecureAcceptAnything"\n    }\n  ]\n}\n' | $SUDO tee /etc/containers/policy.json >/dev/null
    fi

    # Asegurar módulos de kernel necesarios para bootc-image-builder en cualquier distro
    if command -v modprobe &>/dev/null; then
        $SUDO modprobe loop &>/dev/null || true
        $SUDO modprobe dm_mod &>/dev/null || true
    fi
}

verificar_podman() {
    if command -v podman &> /dev/null; then
        configurar_entorno_podman
        echo -e "${VERDE}[✓] El motor Podman ya está instalado y listo.${NC}"
        return 0
    fi

    echo -e "${AMARILLO}[!] 'podman' no está instalado. Intentando instalarlo automáticamente...${NC}"

    if command -v rpm-ostree &> /dev/null; then
        echo -e "${ROJO}[X] Estás en un sistema atómico (rpm-ostree) sin Podman.${NC}"
        echo -e "${AMARILLO}    Ejecuta 'rpm-ostree install podman' y reinicia el equipo antes de volver a usar este script.${NC}"
        return 1
    elif command -v transactional-update &> /dev/null; then
        echo -e "${ROJO}[X] Estás en un sistema atómico (openSUSE MicroOS/Aeon) sin Podman.${NC}"
        echo -e "${AMARILLO}    Ejecuta '${SUDO} transactional-update pkg install podman' y reinicia el equipo.${NC}"
        return 1
    elif [ -f /etc/NIXOS ]; then
        echo -e "${ROJO}[X] Estás en NixOS sin Podman.${NC}"
        echo -e "${AMARILLO}    Activa 'virtualisation.podman.enable = true;' en configuration.nix o usa 'nix-shell -p podman'.${NC}"
        return 1
    elif command -v dnf5 &> /dev/null; then
        $SUDO dnf5 install -y podman
    elif command -v dnf &> /dev/null; then
        $SUDO dnf install -y podman
    elif command -v apt-get &> /dev/null; then
        $SUDO apt-get update && $SUDO apt-get install -y podman
    elif command -v pacman &> /dev/null; then
        $SUDO pacman -Sy --noconfirm podman
    elif command -v zypper &> /dev/null; then
        $SUDO zypper --non-interactive install podman
    elif command -v xbps-install &> /dev/null; then
        $SUDO xbps-install -Sy podman
    elif command -v apk &> /dev/null; then
        $SUDO apk add --no-cache podman
    elif command -v eopkg &> /dev/null; then
        $SUDO eopkg install -y podman
    elif command -v emerge &> /dev/null; then
        $SUDO emerge --ask=n app-containers/podman
    else
        echo -e "${ROJO}[X] No se reconoció el gestor de paquetes de tu distribución. Instala 'podman' manualmente.${NC}"
        return 1
    fi

    if command -v podman &> /dev/null; then
        configurar_entorno_podman
        echo -e "${VERDE}[✓] Podman instalado y activado correctamente.${NC}"
        return 0
    else
        echo -e "${ROJO}[X] Falló la instalación de 'podman'.${NC}"
        return 1
    fi
}

limpiar_todo() {
    echo -e "\n${ROJO}[-] Eliminando directorios temporales y cachés de construcción...${NC}"
    limpiar_temporales_sesion
    $SUDO rm -rf /var/tmp/.cocinaisos-build-* "$HOME/.cache/.cocinaisos-build-"* "$RUTA_DESTINO/CustomBazzite" /tmp/bazzite-kinetic-builder-config.toml 2>/dev/null || true

    if command -v podman &> /dev/null; then
        $SUDO podman rmi -f "$TEMP_IMAGE" &>/dev/null || true
        echo -e "${ROJO}[-] Ejecutando purga agresiva del motor Podman...${NC}"
        $SUDO podman system prune --all --volumes --force
    fi
    echo -e "${VERDE}[✓] Limpieza absoluta completada (las ISOs ya generadas en $RUTA_DESTINO se conservan).${NC}"
    pausar
}

descargar_base() {
    echo -e "\n${AMARILLO}[+] Sincronizando $IMAGE_URI desde GitHub Packages...${NC}"
    verificar_podman || { pausar; return; }

    if $SUDO podman pull "$IMAGE_URI"; then
        echo -e "${VERDE}[✓] Imagen base descargada con éxito:${NC}"
        $SUDO podman images "$IMAGE_URI"
    else
        echo -e "${ROJO}[X] Error crítico de conexión al descargar la imagen.${NC}"
    fi
    pausar
}

hornear_iso() {
    echo -e "\n${AZUL}[+] Comprobando destino y entorno de compilación...${NC}"
    verificar_podman || { pausar; return; }

    local fs_tipo
    fs_tipo=$(obtener_fs_tipo "$RUTA_DESTINO")
    if [ "$fs_tipo" = "vfat" ] || [ "$fs_tipo" = "msdos" ]; then
        echo -e "${ROJO}[X] La unidad '$RUTA_DESTINO' está formateada en FAT32 ($fs_tipo).${NC}"
        echo -e "${AMARILLO}    La ISO supera los 4 GB. Formatea el pendrive en exFAT, ext4, NTFS o Btrfs, o mueve este script a tu disco.${NC}"
        pausar
        return
    fi

    seleccionar_workdir
    local CONFIG_TOML="$WORK_DIR/config.toml"

    local libre_dest libre_work
    libre_dest=$(obtener_espacio_libre_gb "$RUTA_DESTINO")
    libre_work=$(obtener_espacio_libre_gb "$WORK_DIR")

    if [ "$libre_dest" -gt 0 ] && [ "$libre_dest" -lt 8 ]; then
        echo -e "${AMARILLO}[!] Aviso: Quedan ~${libre_dest} GB libres en '$RUTA_DESTINO'. Una ISO suele ocupar entre 5 y 7 GB.${NC}"
        read -rp "¿Deseas continuar de todos modos? [s/N]: " resp_esp
        [[ ! "$resp_esp" =~ ^[sSyY]$ ]] && { limpiar_temporales_sesion; return; }
    fi

    if [ "$libre_work" -gt 0 ] && [ "$libre_work" -lt 10 ]; then
        echo -e "${AMARILLO}[!] Aviso: Quedan ~${libre_work} GB libres en el directorio temporal '$WORK_DIR'.${NC}"
        read -rp "¿Deseas continuar de todos modos? [s/N]: " resp_esp_w
        [[ ! "$resp_esp_w" =~ ^[sSyY]$ ]] && { limpiar_temporales_sesion; return; }
    fi

    # Detectar ruta real del storage rootful de Podman (por si cambia entre distros)
    local PODMAN_STORAGE
    PODMAN_STORAGE=$($SUDO podman info --format '{{.Store.GraphRoot}}' 2>/dev/null)
    if [ -z "$PODMAN_STORAGE" ]; then
        PODMAN_STORAGE="/var/lib/containers/storage"
    fi
    $SUDO mkdir -p "$PODMAN_STORAGE"

    # Asegurar que la imagen base esté descargada en almacenamiento root de Podman
    if ! $SUDO podman image exists "$IMAGE_URI"; then
        echo -e "${AMARILLO}[+] Descargando imagen base $IMAGE_URI...${NC}"
        $SUDO podman pull "$IMAGE_URI" || { echo -e "${ROJO}[X] Error al descargar la imagen.${NC}"; limpiar_temporales_sesion; pausar; return; }
    fi

    # Parche temporal de os-release (ID=bazzite -> ID=fedora) usando contexto vacío
    echo -e "${AZUL}[+] Preparando capa temporal compatible con bootc-image-builder...${NC}"
    if ! printf 'FROM %s\nRUN sed -i "s/^ID=bazzite/ID=fedora/" /usr/lib/os-release\n' "$IMAGE_URI" | $SUDO podman build -t "$TEMP_IMAGE" -f - "$WORK_DIR/ctx"; then
        echo -e "${ROJO}[X] Error al preparar la imagen temporal para la ISO.${NC}"
        limpiar_temporales_sesion
        pausar
        return
    fi

    echo -e "${AZUL}[+] Generando configuración temporal de Anaconda + bootc switch (${IMAGE_URI})...${NC}"
    $SUDO tee "$CONFIG_TOML" >/dev/null << EOF
[customizations.installer.kickstart]
contents = """
graphical
%post
bootc switch --mutate-in-place --transport registry ${IMAGE_URI}
%end
"""

[customizations.installer.modules]
enable = [
  "org.fedoraproject.Anaconda.Modules.Storage",
  "org.fedoraproject.Anaconda.Modules.Runtime",
  "org.fedoraproject.Anaconda.Modules.Network",
  "org.fedoraproject.Anaconda.Modules.Security",
  "org.fedoraproject.Anaconda.Modules.Services",
  "org.fedoraproject.Anaconda.Modules.Users",
  "org.fedoraproject.Anaconda.Modules.Timezone"
]
disable = [
  "org.fedoraproject.Anaconda.Modules.Subscription"
]
EOF

    # Opciones adaptativas entre distros (SELinux / TTY)
    local SELINUX_OPTS=()
    if [ -d /sys/fs/selinux ] && [ "$(cat /sys/fs/selinux/enforce 2>/dev/null)" = "1" ]; then
        SELINUX_OPTS=(--security-opt label=type:unconfined_t)
    fi

    local TTY_OPTS=(-i)
    if [ -t 0 ] && [ -t 1 ]; then
        TTY_OPTS=(-it)
    fi

    echo -e "${AZUL}[+] Lanzando bootc-image-builder sobre ${IMAGE_URI}...${NC}"
    echo -e "${AMARILLO}    (Trabajando en temporal: $WORK_DIR)${NC}"

    if $SUDO podman run \
      --rm "${TTY_OPTS[@]}" \
      --privileged \
      --pull=always \
      --net=host \
      "${SELINUX_OPTS[@]}" \
      -v "$PODMAN_STORAGE":/var/lib/containers/storage \
      -v "$CONFIG_TOML":/config.toml:ro \
      -v "$WORK_DIR":/output \
      "$BIB_IMAGE" \
      --config /config.toml \
      --type iso \
      --rootfs btrfs \
      "$TEMP_IMAGE"; then

        if [ -f "$WORK_DIR/bootiso/install.iso" ]; then
            echo -e "\n${AZUL}[+] Moviendo ISO final a $RUTA_DESTINO/$ISO_FILENAME...${NC}"
            echo -e "${AMARILLO}    (Si estás en un pendrive, espera a que termine de volcarse por completo)${NC}"

            if $SUDO mv -f "$WORK_DIR/bootiso/install.iso" "$RUTA_DESTINO/$ISO_FILENAME"; then
                sync
                $SUDO chown "$TARGET_USER:$TARGET_GROUP" "$RUTA_DESTINO/$ISO_FILENAME" >/dev/null 2>&1 || true

                echo -e "${AZUL}[+] Limpiando archivos y capas temporales de construcción...${NC}"
                limpiar_temporales_sesion
                $SUDO podman image prune -f &>/dev/null || true

                echo -e "\n${VERDE}[✓] ¡ISO $ISO_FILENAME horneada con éxito!${NC}"
                echo -e "Tu carpeta está limpia: solo contiene el script y tu instalador en:"
                echo -e "  ${VERDE}$RUTA_DESTINO/$ISO_FILENAME${NC}"

                echo ""
                read -rp "¿Deseas borrar también las imágenes descargadas de Podman para liberar ~10-15 GB de caché? [s/N]: " limpiar_img
                if [[ "$limpiar_img" =~ ^[sSyY]$ ]]; then
                    $SUDO podman rmi -f "$IMAGE_URI" "$BIB_IMAGE" &>/dev/null || true
                    $SUDO podman system prune --all --volumes --force &>/dev/null || true
                    echo -e "${VERDE}[✓] Caché de Podman eliminada.${NC}"
                fi
            else
                echo -e "${ROJO}[X] Error al mover la ISO a '$RUTA_DESTINO/$ISO_FILENAME'.${NC}"
                echo -e "${AMARILLO}    La ISO compilada sigue en '$WORK_DIR/bootiso/install.iso' antes de limpiar.${NC}"
                read -rp "Presiona [Intro] cuando hayas copiado o revisado el archivo para proceder a limpiar el temporal..."
                limpiar_temporales_sesion
            fi
        else
            echo -e "\n${ROJO}[X] No se encontró 'bootiso/install.iso' tras finalizar.${NC}"
            limpiar_temporales_sesion
        fi
    else
        limpiar_temporales_sesion
        $SUDO podman image prune -f &>/dev/null || true
        echo -e "\n${ROJO}[X] La compilación de la ISO ha fallado.${NC}"
    fi
    pausar
}

# Pedir la variante al arrancar
seleccionar_variante

while true; do
    clear
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   🛠️  COCINADOR DE ISO DESDE GITHUB (BAZZITE KINETICWE)"
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   Variante : ${VERDE}$VARIANTE_NOMBRE${NC}"
    echo -e "   Imagen   : ${AMARILLO}$IMAGE_URI${NC}"
    echo -e "   ISO final: $RUTA_DESTINO/$ISO_FILENAME"
    echo -e "${AZUL}=================================================================${NC}"
    echo -e " 1) ${ROJO}[LIMPIAR TODO]${NC} Purgar temporales, imágenes huérfanas y cachés"
    echo -e " 2) ${AMARILLO}[DESCARGAR BASE]${NC} Bajar última versión limpia desde GitHub"
    echo -e " 3) ${VERDE}[HORNEAR ISO]${NC} Construir $ISO_FILENAME"
    echo -e " 4) ${AZUL}[CAMBIAR VARIANTE]${NC} Elegir otra build de Bazzite KineticWE"
    echo -e " 5) Salir"
    echo -e "${AZUL}=================================================================${NC}"

    read -rp "Selecciona una opción [1-5]: " opcion_sub

    case $opcion_sub in
        1) limpiar_todo ;;
        2) descargar_base ;;
        3) hornear_iso ;;
        4) seleccionar_variante ;;
        5)
            echo -e "\n${VERDE}Saliendo... ¡Hasta luego!${NC}"
            exit 0
            ;;
        *)
            echo -e "\n${ROJO}Opción incorrecta.${NC}"
            sleep 1.2
            ;;
    esac
done
