#!/usr/bin/env bash

# =====================================================================
# COCINADOR DE ISO PERSONALIZADA (Bazzite + KineticWE)
# =====================================================================

SCRIPT_DIR=$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")
RUTA_DESTINO=$(cd "$SCRIPT_DIR" &>/dev/null && pwd)

if [ -z "$RUTA_DESTINO" ] || [ "$RUTA_DESTINO" = "/" ]; then
    RUTA_DESTINO="$HOME"
fi

IMAGE_URI="ghcr.io/rupeji/bazzite-kinetic:latest"
BIB_IMAGE="quay.io/centos-bootc/bootc-image-builder:latest"
DIR_SALIDA="$RUTA_DESTINO/CustomBazzite"
CONFIG_TOML="/tmp/bazzite-kinetic-builder-config.toml"
REPOS_JSON="/tmp/bazzite-45.json"

VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
ROJO='\033[0;31m'
NC='\033[0m'

pausar() {
    echo -e "\n${AMARILLO}Presiona [Intro] para continuar...${NC}"
    read -r
}

verificar_podman() {
    if command -v podman &> /dev/null; then
        sudo systemctl enable --now podman.socket &>/dev/null || true
        echo -e "${VERDE}[✓] El motor Podman ya está instalado y activo.${NC}"
        return 0
    fi

    echo -e "${AMARILLO}[!] 'podman' no está instalado. Intentando instalarlo automáticamente...${NC}"

    if command -v rpm-ostree &> /dev/null; then
        echo -e "${ROJO}[X] Estás en un sistema atómico (rpm-ostree) sin Podman.${NC}"
        echo -e "${AMARILLO}    Ejecuta 'rpm-ostree install podman' y reinicia el equipo antes de volver a usar este script.${NC}"
        return 1
    elif command -v dnf5 &> /dev/null; then
        sudo dnf5 install -y podman
    elif command -v dnf &> /dev/null; then
        sudo dnf install -y podman
    elif command -v apt-get &> /dev/null; then
        sudo apt-get update && sudo apt-get install -y podman
    elif command -v pacman &> /dev/null; then
        sudo pacman -Sy --noconfirm podman
    elif command -v zypper &> /dev/null; then
        sudo zypper install -y podman
    else
        echo -e "${ROJO}[X] No se reconoció el gestor de paquetes. Instala 'podman' manualmente.${NC}"
        return 1
    fi

    if command -v podman &> /dev/null; then
        sudo systemctl enable --now podman.socket &>/dev/null || true
        echo -e "${VERDE}[✓] Podman instalado y activado correctamente.${NC}"
        return 0
    else
        echo -e "${ROJO}[X] Falló la instalación de 'podman'.${NC}"
        return 1
    fi
}

limpiar_todo() {
    echo -e "\n${ROJO}[-] Eliminando directorios y archivos temporales...${NC}"
    sudo rm -rf "$DIR_SALIDA" "$CONFIG_TOML" "$REPOS_JSON"
    if command -v podman &> /dev/null; then
        echo -e "${ROJO}[-] Ejecutando purga agresiva del motor Podman...${NC}"
        sudo podman system prune --all --volumes --force
    fi
    echo -e "${VERDE}[✓] Limpieza absoluta completada.${NC}"
    pausar
}

descargar_base() {
    echo -e "\n${AMARILLO}[+] Sincronizando $IMAGE_URI desde GitHub Packages...${NC}"
    verificar_podman || { pausar; return; }

    if sudo podman pull "$IMAGE_URI"; then
        echo -e "${VERDE}[✓] Imagen base descargada con éxito:${NC}"
        sudo podman images "$IMAGE_URI"
    else
        echo -e "${ROJO}[X] Error crítico de conexión al descargar la imagen.${NC}"
    fi
    pausar
}

hornear_iso() {
    echo -e "\n${AZUL}[+] Preparando entorno y carpetas en $DIR_SALIDA...${NC}"
    verificar_podman || { pausar; return; }

    # Avisar si el sistema de archivos destino es FAT32 (límite de 4 GiB)
    local fs_tipo
    fs_tipo=$(df -PT "$RUTA_DESTINO" | awk 'NR==2 {print $2}')
    if [ "$fs_tipo" = "vfat" ]; then
        echo -e "${ROJO}[X] La unidad '$RUTA_DESTINO' está formateada en FAT32 (vfat).${NC}"
        echo -e "${AMARILLO}    La ISO supera los 4 GB. Formatea el pendrive en exFAT, ext4 o Btrfs, o mueve este script a tu disco.${NC}"
        pausar
        return
    fi

    mkdir -p "$DIR_SALIDA"

    echo -e "${AZUL}[+] Sincronizando constructor bootc-image-builder...${NC}"
    sudo podman pull "$BIB_IMAGE"

    echo -e "${AZUL}[+] Mapeando repositorios de Fedora 45 para compatibilidad con Bazzite-45...${NC}"
    if ! sudo podman run --rm --entrypoint cat "$BIB_IMAGE" /usr/share/bootc-image-builder/repos/fedora-45.json > "$REPOS_JSON"; then
        echo -e "${ROJO}[X] No se pudo extraer la definición de repositorios fedora-45.json del builder.${NC}"
        rm -f "$REPOS_JSON"
        pausar
        return
    fi

    echo -e "${AZUL}[+] Generando configuración de Anaconda + bootc switch...${NC}"
    cat << EOF > "$CONFIG_TOML"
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

    echo -e "${AZUL}[+] Lanzando bootc-image-builder sobre ${IMAGE_URI}...${NC}"
    if sudo podman run \
      --rm -it \
      --privileged \
      --pull=never \
      --net=host \
      --security-opt label=type:unconfined_t \
      -v /var/lib/containers/storage:/var/lib/containers/storage \
      -v "$CONFIG_TOML":/config.toml:ro \
      -v "$REPOS_JSON":/usr/share/bootc-image-builder/repos/bazzite-45.json:ro \
      -v "$DIR_SALIDA":/output \
      "$BIB_IMAGE" \
      --config /config.toml \
      --type iso \
      --rootfs btrfs \
      --use-librepo=True \
      "$IMAGE_URI"; then

        if [ -f "$DIR_SALIDA/bootiso/install.iso" ]; then
            sudo mv "$DIR_SALIDA/bootiso/install.iso" "$DIR_SALIDA/bootiso/CustomBazzite.iso"
        fi
        sudo chown -R "$USER:$USER" "$DIR_SALIDA" >/dev/null 2>&1 || true
        rm -f "$CONFIG_TOML" "$REPOS_JSON"

        echo -e "\n${VERDE}[✓] ¡ISO CustomBazzite.iso horneada con éxito!${NC}"
        echo -e "Tu instalador definitivo te espera en: ${VERDE}$DIR_SALIDA/bootiso/CustomBazzite.iso${NC}"
    else
        rm -f "$CONFIG_TOML" "$REPOS_JSON"
        echo -e "\n${ROJO}[X] La compilación de la ISO ha fallado.${NC}"
    fi
    pausar
}

while true; do
    clear
    echo -e "${AZUL}=======================================================${NC}"
    echo -e "   🛠️  COCINADOR DE ISO DESDE GITHUB (CUSTOM BAZZITE)${NC}"
    echo -e "   Ruta Destino: $DIR_SALIDA"
    echo -e "${AZUL}=======================================================${NC}"
    echo -e " 1) ${ROJO}[LIMPIAR TODO]${NC} Purgar carpetas, imágenes huérfanas y cachés"
    echo -e " 2) ${AMARILLO}[DESCARGAR BASE]${NC} Bajar última versión limpia desde GitHub"
    echo -e " 3) ${VERDE}[HORNEAR ISO]${NC} Construir CustomBazzite.iso"
    echo -e " 4) Salir"
    echo -e "${AZUL}=======================================================${NC}"

    read -rp "Selecciona una opción [1-4]: " opcion_sub

    case $opcion_sub in
        1) limpiar_todo ;;
        2) descargar_base ;;
        3) hornear_iso ;;
        4)
            echo -e "\n${VERDE}Saliendo... ¡Hasta luego!${NC}"
            exit 0
            ;;
        *)
            echo -e "\n${ROJO}Opción incorrecta.${NC}"
            sleep 1.2
            ;;
    esac
done
