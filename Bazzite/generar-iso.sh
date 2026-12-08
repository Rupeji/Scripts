#!/usr/bin/env bash
set -uo pipefail

# =====================================================================
# GENERADOR DE ISOs LOCAL - BAZZITE KINETICWE (Sincronizado con GitHub)
# =====================================================================

SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
    DIR="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
RUTA_DESTINO="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"
[ -z "$RUTA_DESTINO" ] || [ "$RUTA_DESTINO" = "/" ] && RUTA_DESTINO="$HOME"

# Elevación de privilegios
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

TITANOBOA_URL="https://github.com/ublue-os/titanoboa.git"
TITANOBOA_DIR="/var/tmp/titanoboa-cache"
REPO_GITHUB_URL="https://github.com/Rupeji/bazzite-kinetic.git"
TMP_CTX=""
CURRENT_PREP_TAG=""
INSTALL_MODE="online" # "online" (~5.3 GB, descarga en instalación) o "offline" (~11 GB, todo incluido)

# Localizar carpeta del repositorio (la actual o subcarpeta bazzite-kinetic)
if [ -d "${RUTA_DESTINO}/.git" ]; then
    REPO_DIR="${RUTA_DESTINO}"
else
    REPO_DIR="${RUTA_DESTINO}/bazzite-kinetic"
fi

# Variantes disponibles: "id|descripción|imagen_ghcr"
VARIANTES=(
    "bazzite-kinetic|AMD / Intel (Desktop & Laptops)|ghcr.io/rupeji/bazzite-kinetic:latest"
    "bazzite-kinetic-nvidia|NVIDIA Legacy (Desktop & Laptops)|ghcr.io/rupeji/bazzite-kinetic-nvidia:latest"
    "bazzite-kinetic-nvidia-open|NVIDIA Open (Desktop & Laptops)|ghcr.io/rupeji/bazzite-kinetic-nvidia-open:latest"
    "bazzite-kinetic-deck|Deck AMD / Intel (Handhelds)|ghcr.io/rupeji/bazzite-kinetic-deck:latest"
    "bazzite-kinetic-deck-nvidia|Deck NVIDIA (Handhelds)|ghcr.io/rupeji/bazzite-kinetic-deck-nvidia:latest"
)

VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
ROJO='\033[0;31m'
CYAN='\033[0;36m'
NEGRITA='\033[1m'
NC='\033[0m'

run_as_user() {
    if [ "$(id -u)" -eq 0 ] && [ "$TARGET_USER" != "root" ]; then
        su - "$TARGET_USER" -c "$1"
    else
        bash -c "$1"
    fi
}

limpiar_sesion() {
    if [ -n "$TMP_CTX" ] && [ -d "$TMP_CTX" ]; then
        $SUDO rm -rf "$TMP_CTX" &>/dev/null || true
    fi
    if [ -n "$CURRENT_PREP_TAG" ] && command -v podman &>/dev/null; then
        $SUDO podman rmi -f "$CURRENT_PREP_TAG" &>/dev/null || true
        $SUDO podman image prune -f &>/dev/null || true
    fi
    TMP_CTX=""
    CURRENT_PREP_TAG=""
}

trap limpiar_sesion EXIT INT TERM

pausar() {
    echo ""
    read -rp "Pulsa [Intro] para continuar..."
}

obtener_fs_tipo() {
    df -PT "$1" 2>/dev/null | awk 'NR==2 {print $2}'
}

obtener_espacio_libre_gb() {
    local kb
    kb=$(df -Pk "$1" 2>/dev/null | awk 'NR==2 {print $4}')
    if [[ "$kb" =~ ^[0-9]+$ ]]; then
        echo $((kb / 1024 / 1024))
    else
        echo ""
    fi
}

verificar_dependencias() {
    local faltan=()
    local cmds=(podman git xorriso mksquashfs)

    for cmd in "${cmds[@]}"; do
        if ! command -v "$cmd" &>/dev/null; then
            faltan+=("$cmd")
        fi
    done

    # Asegurar propagación rshared en /var/lib/containers para Titanoboa (--mount type=image)
    if [ -d /var/lib/containers ]; then
        $SUDO mount --make-rshared /var/lib/containers 2>/dev/null || true
    fi

    if [ ${#faltan[@]} -eq 0 ]; then
        if command -v systemctl &>/dev/null; then
            $SUDO systemctl enable --now podman.socket &>/dev/null || true
        fi
        return 0
    fi

    echo -e "${AMARILLO}[!] Faltan herramientas necesarias en el host: ${faltan[*]}${NC}"
    if [ -f /run/ostree-booted ]; then
        echo -e "${ROJO}[X] Estás en un sistema inmutable (Bazzite/Silverblue). Estas herramientas deberían venir de serie.${NC}"
        return 1
    fi

    read -rp "¿Intentar instalarlas automáticamente? [S/n]: " resp
    [[ "$resp" =~ ^[nN]$ ]] && return 1

    if command -v dnf5 &>/dev/null; then
        $SUDO dnf5 install -y podman git xorriso squashfs-tools
    elif command -v dnf &>/dev/null; then
        $SUDO dnf install -y podman git xorriso squashfs-tools
    elif command -v apt-get &>/dev/null; then
        $SUDO apt-get update && $SUDO apt-get install -y podman git xorriso squashfs-tools
    elif command -v pacman &>/dev/null; then
        $SUDO pacman -Sy --noconfirm podman git libisoburn squashfs-tools
    elif command -v zypper &>/dev/null; then
        $SUDO zypper --non-interactive install podman git xorriso squashfs
    else
        echo -e "${ROJO}[X] Gestor de paquetes no soportado. Instala manualmente: podman, git, xorriso y squashfs-tools.${NC}"
        return 1
    fi
}

sincronizar_repo_github() {
    if ! command -v git &>/dev/null; then
        echo -e "${ROJO}[X] 'git' no está instalado.${NC}"
        return 1
    fi

    local script_name
    script_name="$(basename "$SOURCE")"

    if [ -d "${REPO_DIR}/.git" ]; then
        echo -e "\n${AZUL}[+] Sincronizando '${REPO_DIR}' con GitHub (${REPO_GITHUB_URL})...${NC}"
        local rama
        rama=$(run_as_user "git -C '${REPO_DIR}' rev-parse --abbrev-ref HEAD" 2>/dev/null || echo "main")
        run_as_user "git -C '${REPO_DIR}' fetch origin '${rama}' && git -C '${REPO_DIR}' reset --hard 'origin/${rama}' && git -C '${REPO_DIR}' clean -fd -e '${script_name}' -e 'construir-local.sh' -e '*.iso' -e '*.iso-CHECKSUM'" || return 1
        echo -e "${VERDE}[✓] Repo sincronizado al commit $(run_as_user "git -C '${REPO_DIR}' rev-parse --short HEAD"):${NC}"
        echo -e "${CYAN}    $(run_as_user "git -C '${REPO_DIR}' log -1 --pretty=%s")${NC}"
    else
        echo -e "\n${AZUL}[+] Clonando '${REPO_GITHUB_URL}' en '${REPO_DIR}'...${NC}"
        run_as_user "git clone '${REPO_GITHUB_URL}' '${REPO_DIR}'" || return 1
        echo -e "${VERDE}[✓] Repositorio clonado correctamente en '${REPO_DIR}'.${NC}"
    fi

    if [ ! -f "${REPO_DIR}/installer/Containerfile" ] || [ ! -f "${REPO_DIR}/installer/prep_live.sh" ]; then
        echo -e "${ROJO}[X] Faltan 'installer/Containerfile' o 'installer/prep_live.sh' en '${REPO_DIR}'.${NC}"
        return 1
    fi
}

preparar_titanoboa() {
    echo -e "\n${AZUL}[+] Preparando Titanoboa en ${TITANOBOA_DIR}...${NC}"
    if [ ! -f "$TITANOBOA_DIR/main.sh" ]; then
        $SUDO rm -rf "$TITANOBOA_DIR"
        $SUDO git clone --depth 1 "$TITANOBOA_URL" "$TITANOBOA_DIR" || return 1
    else
        $SUDO git -C "$TITANOBOA_DIR" fetch --depth 1 origin main || return 1
        $SUDO git -C "$TITANOBOA_DIR" reset --hard origin/main || return 1
    fi
    $SUDO chmod +x "$TITANOBOA_DIR/main.sh" "$TITANOBOA_DIR/build_iso.sh" 2>/dev/null || true
}
generar_iso() {
    local EDITION="$1"
    local DESC="$2"
    local IMAGE_URI="$3"
    local ISO_PREP_TAG="localhost/${EDITION}-iso-prep:latest"
    local DESTINO_ISO="${RUTA_DESTINO}/${EDITION}.iso"
    local TITANOBOA_OUT="${TITANOBOA_DIR}/output"

    echo -e "\n${CYAN}====================================================${NC}"
    echo -e "${CYAN} Variante :${NC} ${EDITION} (${DESC})"
    echo -e "${CYAN} Modo     :${NC} ${INSTALL_MODE^^}"
    echo -e "${CYAN} Origen   :${NC} ${IMAGE_URI}"
    echo -e "${CYAN} Destino  :${NC} ${DESTINO_ISO}"
    echo -e "${CYAN}====================================================${NC}"

    verificar_dependencias || return 1
    sincronizar_repo_github || return 1

    local fs_dest
    fs_dest=$(obtener_fs_tipo "$RUTA_DESTINO")
    if [ "$fs_dest" = "vfat" ] || [ "$fs_dest" = "msdos" ]; then
        echo -e "${ROJO}[X] '${RUTA_DESTINO}' está en FAT32 ($fs_dest). La ISO supera los 4 GB.${NC}"
        return 1
    fi

    local dir_containers="/var/lib/containers"
    [ ! -d "$dir_containers" ] && dir_containers="/var"

    local req_tmp=25
    local req_ctr=20
    if [ "$INSTALL_MODE" = "offline" ]; then
        req_tmp=45
        req_ctr=35
    fi

    local libre_dest libre_tmp libre_containers
    libre_dest=$(obtener_espacio_libre_gb "$RUTA_DESTINO")
    libre_tmp=$(obtener_espacio_libre_gb "/var/tmp")
    libre_containers=$(obtener_espacio_libre_gb "$dir_containers")

    if [ -n "$libre_dest" ] && [ "$libre_dest" -lt 15 ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_dest} GB libres en '${RUTA_DESTINO}' (se recomiendan >= 15 GB).${NC}"
        read -rp "¿Continuar de todos modos? [s/N]: " r1
        [[ ! "$r1" =~ ^[sSyY]$ ]] && return 1
    fi

    if [ -n "$libre_tmp" ] && [ "$libre_tmp" -lt "$req_tmp" ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_tmp} GB libres en '/var/tmp' (se recomiendan >= ${req_tmp} GB).${NC}"
        read -rp "¿Continuar de todos modos? [s/N]: " r2
        [[ ! "$r2" =~ ^[sSyY]$ ]] && return 1
    fi

    if [ -n "$libre_containers" ] && [ "$libre_containers" -lt "$req_ctr" ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_containers} GB libres en '${dir_containers}' (se recomiendan >= ${req_ctr} GB).${NC}"
        read -rp "¿Continuar de todos modos? [s/N]: " r3
        [[ ! "$r3" =~ ^[sSyY]$ ]] && return 1
    fi

    echo -e "\n${AZUL}[+] Descargando imagen actualizada ${IMAGE_URI}...${NC}"
    if ! $SUDO podman pull "$IMAGE_URI"; then
        echo -e "${ROJO}[X] Error al descargar ${IMAGE_URI}.${NC}"
        return 1
    fi

    echo -e "\n${AZUL}[+] Preparando contexto de compilación en /var/tmp...${NC}"
    TMP_CTX=$(mktemp -d /var/tmp/kinetic-iso-ctx.XXXXXX)
    CURRENT_PREP_TAG="$ISO_PREP_TAG"

    cp -a "${REPO_DIR}/installer/." "${TMP_CTX}/"
    chmod +x "${TMP_CTX}/prep_live.sh"
    rm -rf "${TMP_CTX}/oci_payload"
    mkdir -p "${TMP_CTX}/oci_payload"

    if [ "$INSTALL_MODE" = "offline" ]; then
        echo -e "\n${AZUL}[+] Exportando imagen OCI local para instalación 100% offline...${NC}"
        if ! $SUDO podman save --format oci-dir -o "${TMP_CTX}/oci_payload" "${IMAGE_URI}"; then
            echo -e "${ROJO}[X] Error exportando ${IMAGE_URI} a formato OCI local.${NC}"
            limpiar_sesion
            return 1
        fi
    fi

    echo -e "\n${AZUL}[+] Construyendo capa Live + Instalador desde '${REPO_DIR}/installer/Containerfile'...${NC}"
    if ! $SUDO podman build \
        --build-arg IMAGE_URI="${IMAGE_URI}" \
        --build-arg EDITION="${EDITION}" \
        --build-arg INSTALL_MODE="${INSTALL_MODE}" \
        -t "${ISO_PREP_TAG}" \
        -f "${TMP_CTX}/Containerfile" \
        "${TMP_CTX}"; then
        echo -e "${ROJO}[X] Error preparando la imagen temporal para Titanoboa.${NC}"
        limpiar_sesion
        return 1
    fi

    $SUDO rm -rf "${TMP_CTX}/oci_payload" &>/dev/null || true
    $SUDO podman rmi -f "${IMAGE_URI}" &>/dev/null || true

    preparar_titanoboa || { limpiar_sesion; return 1; }

    echo -e "\n${AZUL}[+] Construyendo ISO con Titanoboa (puede tardar varios minutos)...${NC}"
    $SUDO rm -rf "$TITANOBOA_OUT"
    $SUDO mkdir -p "$TITANOBOA_OUT"
    (
        cd "$TITANOBOA_DIR" || exit 1
        $SUDO env \
            TITANOBOA_CTR_IMAGE="${ISO_PREP_TAG}" \
            TITANOBOA_OUTPUT_DIR="${TITANOBOA_OUT}" \
            ./main.sh
    ) || {
        echo -e "${ROJO}[X] Falló la compilación en Titanoboa.${NC}"
        limpiar_sesion
        return 1
    }

    local GENERATED_ISO
    GENERATED_ISO=$(find "$TITANOBOA_OUT" -maxdepth 2 -name "*.iso" 2>/dev/null | head -n 1)
    if [ -z "$GENERATED_ISO" ]; then
        echo -e "${ROJO}[X] No se encontró ningún archivo .iso en ${TITANOBOA_OUT}.${NC}"
        limpiar_sesion
        return 1
    fi

    echo -e "\n${AZUL}[+] Moviendo ISO final y generando SHA256SUM en ${RUTA_DESTINO}...${NC}"
    if $SUDO mv -f "$GENERATED_ISO" "$DESTINO_ISO"; then
        sync
        $SUDO chown "$TARGET_USER:$TARGET_GROUP" "$DESTINO_ISO" 2>/dev/null || true
        (cd "$RUTA_DESTINO" && sha256sum "${EDITION}.iso" > "${EDITION}.iso-CHECKSUM")
        $SUDO chown "$TARGET_USER:$TARGET_GROUP" "${DESTINO_ISO}-CHECKSUM" 2>/dev/null || true
        $SUDO rm -rf "$TITANOBOA_OUT" &>/dev/null || true
        limpiar_sesion
        echo -e "\n${VERDE}[✓] ¡ISO (${INSTALL_MODE^^}) generada con éxito!: ${DESTINO_ISO}${NC}"
        echo -e "${AMARILLO}    Requisitos: arranque UEFI (OVMF en VM) y USB grabado en modo DD.${NC}"
        return 0
    else
        echo -e "${ROJO}[X] Error al mover la ISO final a '${DESTINO_ISO}'.${NC}"
        limpiar_sesion
        return 1
    fi
}
generar_todas() {
    echo -e "\n${AMARILLO}[!] Se generarán las ${#VARIANTES[@]} variantes (${INSTALL_MODE^^}) secuencialmente en: ${RUTA_DESTINO}${NC}"
    read -rp "¿Deseas continuar? [s/N]: " resp
    [[ ! "$resp" =~ ^[sSyY]$ ]] && return 0

    local fallidas=()
    for entrada in "${VARIANTES[@]}"; do
        IFS='|' read -r edition desc image <<< "$entrada"
        if ! generar_iso "$edition" "$desc" "$image"; then
            fallidas+=("$edition")
        fi
        if command -v podman &>/dev/null; then
            $SUDO podman rmi -f "$image" &>/dev/null || true
            $SUDO podman image prune -f &>/dev/null || true
        fi
    done

    echo -e "\n${CYAN}====================================================${NC}"
    if [ ${#fallidas[@]} -eq 0 ]; then
        echo -e "${VERDE}[✓] Todas las ISOs se generaron correctamente en ${RUTA_DESTINO}.${NC}"
    else
        echo -e "${ROJO}[!] Fallaron las siguientes variantes: ${fallidas[*]}${NC}"
    fi
    echo -e "${CYAN}====================================================${NC}"
}

limpieza_total() {
    echo -e "\n${ROJO}[-] Iniciando limpieza PROFUNDA de temporales, Titanoboa y Podman...${NC}"
    echo -e "${AMARILLO}    (Las ISOs ya creadas en '${RUTA_DESTINO}' NO se borrarán)${NC}"
    read -rp "¿Confirmar limpieza completa? [s/N]: " resp
    [[ ! "$resp" =~ ^[sSyY]$ ]] && return 0

    limpiar_sesion
    $SUDO rm -rf \
        "$TITANOBOA_DIR" \
        /var/tmp/kinetic-iso-ctx.* \
        /var/tmp/.cocinaisos-build-* \
        /var/tmp/osbuild-* \
        /var/tmp/buildah* \
        /var/tmp/podman* \
        /var/cache/osbuild 2>/dev/null || true

    if command -v podman &>/dev/null; then
        echo -e "${AZUL}[+] Eliminando todos los contenedores e imágenes de root...${NC}"
        $SUDO podman rm -af &>/dev/null || true
        $SUDO podman rmi -af &>/dev/null || true
        $SUDO podman system prune --all --volumes --force &>/dev/null || true

        echo -e "${AZUL}[+] Eliminando contenedores e imágenes del usuario ($TARGET_USER)...${NC}"
        run_as_user "podman rm -af &>/dev/null || true"
        run_as_user "podman rmi -af &>/dev/null || true"
        run_as_user "podman system prune --all --volumes --force &>/dev/null || true"
    fi

    echo -e "${VERDE}[✓] Limpieza profunda completada. Almacén de Podman a 0.${NC}"
}

while true; do
    clear
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   🛠️  ${NEGRITA}GENERADOR DE ISOs LOCAL - BAZZITE KINETICWE${NC}"
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   Destino ISOs : ${CYAN}${RUTA_DESTINO}${NC}"
    echo -e "   Carpeta Repo : ${CYAN}${REPO_DIR}${NC}"
    echo -e "   Modo actual  : ${AMARILLO}${INSTALL_MODE^^}${NC} $([ "$INSTALL_MODE" = "online" ] && echo "(~5.3 GB, descarga en instalación)" || echo "(~11 GB, 100% offline)")"
    if [ -d "${REPO_DIR}/.git" ]; then
        ULTIMO_COMMIT=$(git -C "$REPO_DIR" log -1 --pretty='%h - %s' 2>/dev/null || echo "Desconocido")
        echo -e "   Último Commit: ${CYAN}${ULTIMO_COMMIT}${NC}"
    fi
    echo -e "${AZUL}-----------------------------------------------------------------${NC}"

    idx=1
    for entrada in "${VARIANTES[@]}"; do
        IFS='|' read -r edition desc _ <<< "$entrada"
        printf " ${VERDE}%d)${NC} %-29s %s\n" "$idx" "$edition" "($desc)"
        ((idx++))
    done

    echo -e "${AZUL}-----------------------------------------------------------------${NC}"
    echo -e " ${AMARILLO}6)${NC} Generar TODAS las ISOs (${INSTALL_MODE^^}) secuencialmente"
    echo -e " ${CYAN}7)${NC} Cambiar modo de instalación (Online <-> Offline)"
    echo -e " ${CYAN}8)${NC} Sincronizar carpeta local con GitHub ahora"
    echo -e " ${ROJO}9)${NC} Limpieza total (temporales, caché Titanoboa e imágenes Podman)"
    echo -e " 0) Salir"
    echo -e "${AZUL}=================================================================${NC}"

    read -rp "Selecciona una opción [0-9]: " opcion

    case "$opcion" in
        1|2|3|4|5)
            IFS='|' read -r edition desc image <<< "${VARIANTES[$((opcion - 1))]}"
            generar_iso "$edition" "$desc" "$image"
            pausar
            ;;
        6)
            generar_todas
            pausar
            ;;
        7)
            if [ "$INSTALL_MODE" = "online" ]; then
                INSTALL_MODE="offline"
            else
                INSTALL_MODE="online"
            fi
            ;;
        8)
            sincronizar_repo_github
            pausar
            ;;
        9)
            limpieza_total
            pausar
            ;;
        0)
            echo -e "\n${VERDE}Saliendo... ¡Hasta luego!${NC}"
            exit 0
            ;;
        *)
            echo -e "\n${ROJO}Opción no válida.${NC}"
            sleep 1
            ;;
    esac
done

