#!/usr/bin/env bash
set -uo pipefail

# =====================================================================
# GENERADOR DE ISOs LOCAL (100% OFFLINE) - BAZZITE KINETICWE
# =====================================================================

SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
    DIR="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
RUTA_DESTINO="$(cd -P "$(dirname "$SOURCE")" &>/dev/null && pwd)"
[ -z "$RUTA_DESTINO" ] || [ "$RUTA_DESTINO" = "/" ] && RUTA_DESTINO="$HOME"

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

if [ -d "${RUTA_DESTINO}/.git" ]; then
    REPO_DIR="${RUTA_DESTINO}"
else
    REPO_DIR="${RUTA_DESTINO}/bazzite-kinetic"
fi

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
    if [ "$(id -un)" = "$TARGET_USER" ]; then
        bash -c "$1"
    elif command -v sudo &>/dev/null; then
        sudo -u "$TARGET_USER" bash -c "$1"
    else
        su - "$TARGET_USER" -c "$1"
    fi
}

pausar() {
    echo ""
    read -rp "Pulsa [ENTER] para volver al menú..." _
}

limpiar_sesion() {
    if [ -n "$TMP_CTX" ] && [ -d "$TMP_CTX" ]; then
        $SUDO rm -rf "$TMP_CTX" &>/dev/null || true
    fi
    TMP_CTX=""
    if [ -n "$CURRENT_PREP_TAG" ] && command -v podman &>/dev/null; then
        $SUDO podman rmi -f "$CURRENT_PREP_TAG" &>/dev/null || true
    fi
    CURRENT_PREP_TAG=""
}
trap limpiar_sesion EXIT INT TERM

obtener_fs_tipo() {
    df -T "$1" 2>/dev/null | awk 'NR==2 {print $2}'
}

obtener_espacio_libre_gb() {
    df -BG "$1" 2>/dev/null | awk 'NR==2 {gsub(/G/,"",$4); print $4}'
}
verificar_dependencias() {
    local faltan=()
    for cmd in podman git xorriso mksquashfs; do
        command -v "$cmd" &>/dev/null || faltan+=("$cmd")
    done

    if [ -d /var/lib/containers ]; then
        $SUDO mount --make-rshared /var/lib/containers 2>/dev/null || true
    fi

    if [ ${#faltan[@]} -eq 0 ]; then
        command -v systemctl &>/dev/null && $SUDO systemctl enable --now podman.socket &>/dev/null || true
        return 0
    fi

    echo -e "${AMARILLO}[!] Faltan herramientas necesarias: ${faltan[*]}${NC}"
    if [ -f /run/ostree-booted ]; then
        echo -e "${ROJO}[X] Sistema inmutable detectado. Instala las herramientas faltantes con rpm-ostree o toolbox.${NC}"
        return 1
    fi

    read -rp "¿Instalarlas automáticamente? [S/n]: " resp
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
        echo -e "${ROJO}[X] Gestor de paquetes no soportado.${NC}"
        return 1
    fi
}

sincronizar_repo_github() {
    local script_name
    script_name="$(basename "$SOURCE")"

    if [ -d "${REPO_DIR}/.git" ]; then
        echo -e "\n${AZUL}[+] Sincronizando '${REPO_DIR}' con GitHub (${REPO_GITHUB_URL})...${NC}"
        local rama
        rama=$(run_as_user "git -C '${REPO_DIR}' rev-parse --abbrev-ref HEAD" 2>/dev/null || echo "main")
        run_as_user "git -C '${REPO_DIR}' remote set-url origin '${REPO_GITHUB_URL}' && git -C '${REPO_DIR}' fetch origin '${rama}' && git -C '${REPO_DIR}' reset --hard 'origin/${rama}' && git -C '${REPO_DIR}' clean -fd -e '${script_name}' -e '*.iso' -e '*.iso-CHECKSUM'" || return 1
        echo -e "${VERDE}[✓] Repo actualizado al commit $(run_as_user "git -C '${REPO_DIR}' rev-parse --short HEAD"):${NC}"
        echo -e "${CYAN}    $(run_as_user "git -C '${REPO_DIR}' log -1 --pretty=%s")${NC}"
    else
        echo -e "\n${AZUL}[+] Clonando '${REPO_GITHUB_URL}' en '${REPO_DIR}'...${NC}"
        run_as_user "git clone '${REPO_GITHUB_URL}' '${REPO_DIR}'" || return 1
        echo -e "${VERDE}[✓] Repositorio clonado en '${REPO_DIR}'.${NC}"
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
    echo -e "${CYAN} Modo     :${NC} OFFLINE (100% autocontenida)"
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

    local libre_dest libre_tmp libre_containers
    libre_dest=$(obtener_espacio_libre_gb "$RUTA_DESTINO")
    libre_tmp=$(obtener_espacio_libre_gb "/var/tmp")
    libre_containers=$(obtener_espacio_libre_gb "$dir_containers")

    if [ -n "$libre_dest" ] && [ "$libre_dest" -lt 15 ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_dest} GB libres en '${RUTA_DESTINO}' (se recomiendan >= 15 GB).${NC}"
        read -rp "¿Continuar? [s/N]: " r1
        [[ ! "$r1" =~ ^[sSyY]$ ]] && return 1
    fi

    if [ -n "$libre_tmp" ] && [ "$libre_tmp" -lt 40 ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_tmp} GB libres en '/var/tmp' (se recomiendan >= 40 GB).${NC}"
        read -rp "¿Continuar? [s/N]: " r2
        [[ ! "$r2" =~ ^[sSyY]$ ]] && return 1
    fi

    if [ -n "$libre_containers" ] && [ "$libre_containers" -lt 35 ]; then
        echo -e "${AMARILLO}[!] Aviso: quedan ~${libre_containers} GB libres en '${dir_containers}' (se recomiendan >= 35 GB).${NC}"
        read -rp "¿Continuar? [s/N]: " r3
        [[ ! "$r3" =~ ^[sSyY]$ ]] && return 1
    fi

    echo -e "\n${AZUL}[+] Descargando imagen actualizada ${IMAGE_URI}...${NC}"
    if ! $SUDO podman pull "$IMAGE_URI"; then
        echo -e "${ROJO}[X] Error al descargar ${IMAGE_URI}.${NC}"
        return 1
    fi

    echo -e "\n${AZUL}[+] Preparando contexto y exportando payload OCI (oci-archive) en /var/tmp...${NC}"
    TMP_CTX=$(mktemp -d /var/tmp/kinetic-iso-ctx.XXXXXX)
    CURRENT_PREP_TAG="$ISO_PREP_TAG"

    cp -a "${REPO_DIR}/installer/." "${TMP_CTX}/"
    chmod +x "${TMP_CTX}/prep_live.sh"
    rm -rf "${TMP_CTX}/oci_payload"
    mkdir -p "${TMP_CTX}/oci_payload"

    local SQUASHED_TAG="localhost/${EDITION}-squashed:latest"
    if ! printf 'FROM %s\n' "${IMAGE_URI}" | $SUDO podman build --squash-all -t "${IMAGE_URI}" -; then
        echo -e "${ROJO}[X] Error preparando capa única de ${IMAGE_URI}.${NC}"
        limpiar_sesion
        return 1
    fi

    if ! $SUDO podman save --format oci-archive -o "${TMP_CTX}/oci_payload/image.tar" "${IMAGE_URI}"; then
        echo -e "${ROJO}[X] Error exportando ${IMAGE_URI} a image.tar.${NC}"
        limpiar_sesion
        return 1
    fi
    $SUDO podman rmi -f "${SQUASHED_TAG}" &>/dev/null || true

    echo -e "\n${AZUL}[+] Construyendo capa Live + Instalador desde '${REPO_DIR}/installer/Containerfile'...${NC}"
    if ! $SUDO podman build \
        --build-arg IMAGE_URI="${IMAGE_URI}" \
        --build-arg EDITION="${EDITION}" \
        --build-arg INSTALL_MODE="offline" \
        -t "${ISO_PREP_TAG}" \
        -f "${TMP_CTX}/Containerfile" \
        "${TMP_CTX}"; then
        echo -e "${ROJO}[X] Error preparando la imagen temporal para Titanoboa.${NC}"
        limpiar_sesion
        return 1
    fi

    $SUDO rm -rf "${TMP_CTX}/oci_payload" &>/dev/null || true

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
        echo -e "\n${VERDE}[✓] ¡ISO OFFLINE generada con éxito!: ${DESTINO_ISO}${NC}"
        return 0
    else
        echo -e "${ROJO}[X] Error al mover la ISO final a '${DESTINO_ISO}'.${NC}"
        limpiar_sesion
        return 1
    fi
}
generar_todas() {
    echo -e "\n${AMARILLO}[!] Se generarán las ${#VARIANTES[@]} variantes (OFFLINE) secuencialmente en: ${RUTA_DESTINO}${NC}"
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
    $SUDO rm -rf "$TITANOBOA_DIR" /var/tmp/kinetic-iso-ctx.* /var/tmp/osbuild-* /var/tmp/buildah* /var/tmp/podman* 2>/dev/null || true

    if command -v podman &>/dev/null; then
        $SUDO podman rm -af &>/dev/null || true
        $SUDO podman rmi -af &>/dev/null || true
        $SUDO podman system prune --all --volumes --force &>/dev/null || true
        run_as_user "podman rm -af &>/dev/null || true; podman rmi -af &>/dev/null || true; podman system prune --all --volumes --force &>/dev/null || true"
    fi

    echo -e "${VERDE}[✓] Limpieza profunda completada.${NC}"
}

while true; do
    clear
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   🛠️  ${NEGRITA}GENERADOR DE ISOs LOCAL (OFFLINE) - BAZZITE KINETICWE${NC}"
    echo -e "${AZUL}=================================================================${NC}"
    echo -e "   Destino ISOs : ${CYAN}${RUTA_DESTINO}${NC}"
    echo -e "   Carpeta Repo : ${CYAN}${REPO_DIR}${NC}"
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
    echo -e " ${AMARILLO}6)${NC} Generar TODAS las ISOs secuencialmente"
    echo -e " ${CYAN}7)${NC} Sincronizar carpeta local con GitHub ahora"
    echo -e " ${ROJO}8)${NC} Limpieza total (temporales, caché Titanoboa e imágenes Podman)"
    echo -e " 0) Salir"
    echo -e "${AZUL}=================================================================${NC}"

    read -rp "Selecciona una opción [0-8]: " opcion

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
            sincronizar_repo_github
            pausar
            ;;
        8)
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
