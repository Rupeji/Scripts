#!/bin/bash
set -euo pipefail

VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
ROJO='\033[0;31m'
NC='\033[0m'

# Obtener ruta real de la raíz del repositorio
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
REPO_ROOT="$(dirname "$SCRIPT_PATH")"

# Relanzar automáticamente con sudo si no se ejecuta como root
if [ "$EUID" -ne 0 ]; then
    if ! command -v sudo &>/dev/null; then
        echo -e "${ROJO}[ERROR]${NC} Este script requiere permisos de administrador y 'sudo' no está instalado."
        echo "Ejecútalo como root: bash $0"
        exit 1
    fi
    echo -e "${AMARILLO}Se necesitan privilegios de administrador. Solicitando sudo...${NC}"
    exec sudo bash "$SCRIPT_PATH" "$@"
fi

# Comprobar /etc/os-release
if [ ! -r /etc/os-release ]; then
    echo -e "${ROJO}[ERROR]${NC} No se pudo leer /etc/os-release para detectar la distribución."
    exit 1
fi

# shellcheck source=/dev/null
source /etc/os-release

DISTRO_ID="${ID:-desconocido}"
DISTRO_LIKE="${ID_LIKE:-}"
DISTRO_NAME="${PRETTY_NAME:-$DISTRO_ID}"

TARGET_SCRIPT=""
DISTRO_DETECTADA=""

if [[ "$DISTRO_ID" == "arch" ]] || [[ " $DISTRO_LIKE " == *" arch "* ]]; then
    DISTRO_DETECTADA="Arch Linux"
    TARGET_SCRIPT="$REPO_ROOT/Arch/Arch.sh"
elif [[ "$DISTRO_ID" == "fedora" ]] || [[ " $DISTRO_LIKE " == *" fedora "* ]]; then
    DISTRO_DETECTADA="Fedora"
    TARGET_SCRIPT="$REPO_ROOT/Fedora/Fedora.sh"
else
    echo -e "${ROJO}[ERROR]${NC} Distribución no soportada: ${DISTRO_NAME} (ID=${DISTRO_ID})."
    echo "Este lanzador solo soporta Arch Linux y Fedora."
    exit 1
fi

clear
echo -e "${AZUL}=====================================================${NC}"
echo -e "        LANZADOR AUTOMÁTICO DE LOADOUT KINETIC       "
echo -e "${AZUL}=====================================================${NC}"
echo -e "Sistema detectado : ${VERDE}${DISTRO_NAME}${NC} (${DISTRO_DETECTADA})"
echo -e "Script a ejecutar : ${VERDE}${TARGET_SCRIPT}${NC}"

# Verificar que el script destino existe
if [ ! -f "$TARGET_SCRIPT" ]; then
    echo -e "\n${ROJO}[ERROR]${NC} No se encontró el archivo esperado:"
    echo "  $TARGET_SCRIPT"
    echo -e "${AMARILLO}Asegúrate de haber renombrado tus scripts a Arch/Arch.sh y Fedora/Fedora.sh.${NC}"
    exit 1
fi

# Asegurar permisos de ejecución y formato Unix (LF)
chmod +x "$SCRIPT_PATH"
if grep -q $'\r' "$TARGET_SCRIPT" 2>/dev/null; then
    echo -e "${AMARILLO} -> Corrigiendo saltos de línea CRLF en $(basename "$TARGET_SCRIPT")...${NC}"
    sed -i 's/\r$//' "$TARGET_SCRIPT"
fi
chmod +x "$TARGET_SCRIPT"

# Comprobación rápida de conectividad / DNS antes de iniciar
if command -v getent &>/dev/null && ! getent hosts github.com >/dev/null 2>&1; then
    echo -e "\n${AMARILLO}[AVISO] No parece haber resolución DNS / conexión a internet en este momento.${NC}"
    echo "El instalador necesita internet para descargar repositorios, paquetes y dotfiles."
    read -r -p "¿Continuar de todos modos? [s/N]: " continuar_sin_red
    case "${continuar_sin_red,,}" in
        s|si|sí|y|yes) ;;
        *)
            echo "Cancelado. Conéctate a la red (ej. con nmtui o nmcli) y vuelve a ejecutarlo."
            exit 1
            ;;
    esac
fi

echo -e "\n${VERDE}Iniciando $(basename "$TARGET_SCRIPT")...${NC}\n"
sleep 1

exec "$TARGET_SCRIPT" "$@"
