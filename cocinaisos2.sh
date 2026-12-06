#!/usr/bin/env bash

# =====================================================================
# COCINADOR DE ISO PERSONALIZADA (Bazzite + KineticWE)
# =====================================================================

SCRIPT_DIR=$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")
RUTA_DESTINO=$(cd "$SCRIPT_DIR" &>/dev/null && pwd)

if [ -z "$RUTA_DESTINO" ] || [ "$RUTA_DESTINO" = "/" ]; then
    RUTA_DESTINO="$HOME"
fi

TEMP_IMAGE="localhost/bazzite-kinetic-iso-prep:latest"
BIB_IMAGE="quay.io/centos-bootc/bootc-image-builder:latest"
DIR_SALIDA="$RUTA_DESTINO/CustomBazzite"
CONFIG_TOML="/tmp/bazzite-kinetic-builder-config.toml"

# Variables activas (se rellenan al elegir variante)
VARIANTE_NOMBRE=""
IMAGE_URI=""
ISO_FILENAME=""

VERDE='\033[0;32m'
AZUL='\033[0;34m'
AMARILLO='\033[1;33m'
ROJO='\033[0;31m'
NC='\033[0m'

pausar() {
    echo -e "\n${AMARILLO}Presiona [Intro] para continuar...${NC}"
    read -r
}

seleccionar_variante() {
    while true; do
        clear
        echo -e "${AZUL}╔═══════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${AZUL}║${NC}   🎯 ${NEGRITA}SELECCIONA LA VARIANTE DE BAZZITE KINETICWE A COCINAR${NC}    ${AZUL}║${NC}"
        echo -e "${AZUL}╠═══════════════════════════════════════════════════════════════╣${NC}"
        echo -e "${AZUL}║${NC}  🖥️  ${VERDE}SOBREMESA Y PORTÁTILES (Desktop & Laptops)${NC}               ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}1)${NC} Bazzite Kineticwe       (AMD / Intel)                   ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}2)${NC} Bazzite Kineticwe       (NVIDIA Viejas)                ${AZUL}║${NC}"
        echo -e "${AZUL}║${NC}    ${VERDE}3)${NC} Bazzite Kineticwe       (NVIDIA Nuevas)                ${AZUL}║${NC}"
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
    sudo rm -rf "$DIR_SALIDA" "$CONFIG_TOML"
    if command -v podman &> /dev/null; then
        sudo podman rmi -f "$TEMP_IMAGE" &>/dev/null || true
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

    local fs_tipo
    fs_tipo=$(df -PT "$RUTA_DESTINO" | awk 'NR==2 {print $2}')
    if [ "$fs_tipo" = "vfat" ]; then
        echo -e "${ROJO}[X] La unidad '$RUTA_DESTINO' está formateada en FAT32 (vfat).${NC}"
        echo -e "${AMARILLO}    La ISO supera los 4 GB. Formatea el pendrive en exFAT, ext4 o Btrfs, o mueve este script a tu disco.${NC}"
        pausar
        return
    fi

    mkdir -p "$DIR_SALIDA"
    # Limpiar posibles restos de una compilación previa sin borrar ISOs ya horneadas de otras variantes
    sudo rm -rf "$DIR_SALIDA/bootiso/install.iso" "$DIR_SALIDA/manifest-iso.json"

    # Asegurar que la imagen base esté descargada en almacenamiento root de Podman
    if ! sudo podman image exists "$IMAGE_URI"; then
        echo -e "${AMARILLO}[+] Descargando imagen base $IMAGE_URI...${NC}"
        sudo podman pull "$IMAGE_URI" || { echo -e "${ROJO}[X] Error al descargar la imagen.${NC}"; pausar; return; }
    fi

    # Parche temporal de os-release (ID=bazzite -> ID=fedora) para que bootc-image-builder use los repos de fedora
    echo -e "${AZUL}[+] Preparando capa temporal compatible con bootc-image-builder...${NC}"
    if ! printf 'FROM %s\nRUN sed -i "s/^ID=bazzite/ID=fedora/" /usr/lib/os-release\n' "$IMAGE_URI" | sudo podman build -t "$TEMP_IMAGE" -; then
        echo -e "${ROJO}[X] Error al preparar la imagen temporal para la ISO.${NC}"
        pausar
        return
    fi

    echo -e "${AZUL}[+] Generando configuración de Anaconda + bootc switch (${IMAGE_URI})...${NC}"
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
      --pull=always \
      --net=host \
      -v /var/lib/containers/storage:/var/lib/containers/storage \
      -v "$CONFIG_TOML":/config.toml:ro \
      -v "$DIR_SALIDA":/output \
      "$BIB_IMAGE" \
      --config /config.toml \
      --type iso \
      --rootfs btrfs \
      "$TEMP_IMAGE"; then

        if [ -f "$DIR_SALIDA/bootiso/install.iso" ]; then
            sudo mv -f "$DIR_SALIDA/bootiso/install.iso" "$DIR_SALIDA/bootiso/$ISO_FILENAME"
        fi
        sudo chown -R "$USER:$USER" "$DIR_SALIDA" >/dev/null 2>&1 || true
        sudo podman rmi -f "$TEMP_IMAGE" &>/dev/null || true
        rm -f "$CONFIG_TOML"

        echo -e "\n${VERDE}[✓] ¡ISO $ISO_FILENAME horneada con éxito!${NC}"
        echo -e "Tu instalador definitivo te espera en: ${VERDE}$DIR_SALIDA/bootiso/$ISO_FILENAME${NC}"
    else
        sudo podman rmi -f "$TEMP_IMAGE" &>/dev/null || true
        rm -f "$CONFIG_TOML"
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
    echo -e "   ISO final: $DIR_SALIDA/bootiso/$ISO_FILENAME"
    echo -e "${AZUL}=================================================================${NC}"
    echo -e " 1) ${ROJO}[LIMPIAR TODO]${NC} Purgar carpetas, imágenes huérfanas y cachés"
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
