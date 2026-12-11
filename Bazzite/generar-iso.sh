#!/usr/bin/env bash
set -euo pipefail

# Ruta de tu repositorio local (por defecto el directorio donde esté este script)
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TITANOBOA_DIR="${HOME}/.cache/titanoboa"
OUTPUT_DIR="${REPO_DIR}/output"

echo "=================================================="
echo "   GENERADOR LOCAL DE ISOs - BAZZITE KINETICWE"
echo "=================================================="

# 1. Sincronizar repositorio con GitHub si estamos dentro de un repo git
if [ -d "${REPO_DIR}/.git" ]; then
    echo "==> Sincronizando repositorio con GitHub..."
    git -C "${REPO_DIR}" fetch origin
    LOCAL_HASH=$(git -C "${REPO_DIR}" rev-parse HEAD)
    REMOTE_HASH=$(git -C "${REPO_DIR}" rev-parse @{u} 2>/dev/null || echo "")

    if [ -n "$REMOTE_HASH" ] && [ "$LOCAL_HASH" != "$REMOTE_HASH" ]; then
        echo "    Se detectaron cambios nuevos en GitHub. Actualizando..."
        git -C "${REPO_DIR}" pull --ff-only
    else
        echo "    El repositorio local ya está al día."
    fi
fi

# 2. Menú interactivo con las 5 variantes
echo ""
echo "Elige la variante que quieres generar:"
echo "  1) bazzite-kinetic              (AMD / Intel Desktop & Laptops)"
echo "  2) bazzite-kinetic-nvidia       (NVIDIA Viejas / Legacy)"
echo "  3) bazzite-kinetic-nvidia-open  (NVIDIA Nuevas / Open)"
echo "  4) bazzite-kinetic-deck         (Deck AMD / Intel Handhelds)"
echo "  5) bazzite-kinetic-deck-nvidia  (Deck NVIDIA Handhelds)"
echo "  0) Salir"
echo ""
read -rp "Opción [1-5]: " OPCION

case "${OPCION}" in
    1) EDITION="bazzite-kinetic" ;;
    2) EDITION="bazzite-kinetic-nvidia" ;;
    3) EDITION="bazzite-kinetic-nvidia-open" ;;
    4) EDITION="bazzite-kinetic-deck" ;;
    5) EDITION="bazzite-kinetic-deck-nvidia" ;;
    0) exit 0 ;;
    *) echo "Opción no válida." >&2; exit 1 ;;
esac

IMAGE_URI="ghcr.io/rupeji/${EDITION}:latest"
echo ""
echo "==> Variante seleccionada: ${EDITION}"
echo "==> Imagen origen:         ${IMAGE_URI}"

# 3. Descargar última imagen de GHCR y preparar payload OCI
mkdir -p "${REPO_DIR}/installer/oci_payload" "${OUTPUT_DIR}"
rm -f "${REPO_DIR}/installer/oci_payload/image.tar"

echo "==> Descargando última imagen desde GHCR (solo descarga capas nuevas)..."
sudo podman pull "${IMAGE_URI}"

echo "==> Exportando payload OCI..."
sudo podman save --format oci-archive \
    -o "${REPO_DIR}/installer/oci_payload/image.tar" \
    "${IMAGE_URI}"

# 4. Construir imagen Live de instalador
echo "==> Construyendo imagen Live de instalador..."
sudo podman build \
    --build-arg IMAGE_URI="${IMAGE_URI}" \
    --build-arg EDITION="${EDITION}" \
    --build-arg INSTALL_MODE="offline" \
    -t "localhost/${EDITION}-iso-prep:latest" \
    -f "${REPO_DIR}/installer/Containerfile" \
    "${REPO_DIR}/installer"

rm -rf "${REPO_DIR}/installer/oci_payload"

# 5. Clonar o actualizar Titanoboa y generar la ISO
if [ ! -d "${TITANOBOA_DIR}/.git" ]; then
    echo "==> Clonando Titanoboa en ${TITANOBOA_DIR}..."
    mkdir -p "$(dirname "${TITANOBOA_DIR}")"
    git clone --depth 1 https://github.com/ublue-os/titanoboa.git "${TITANOBOA_DIR}"
else
    echo "==> Actualizando Titanoboa..."
    git -C "${TITANOBOA_DIR}" pull --ff-only || true
fi

echo "==> Generando ISO final con Titanoboa..."
cd "${TITANOBOA_DIR}"
sudo TITANOBOA_CTR_IMAGE="localhost/${EDITION}-iso-prep:latest" \
     TITANOBOA_OUTPUT_DIR="${OUTPUT_DIR}" \
     ./main.sh

GENERATED_ISO=$(find "${OUTPUT_DIR}" -maxdepth 2 -name "*.iso" ! -name "${EDITION}.iso" | head -n 1)
if [ -n "$GENERATED_ISO" ]; then
    sudo mv -f "$GENERATED_ISO" "${OUTPUT_DIR}/${EDITION}.iso"
fi
sudo chown -R "${USER}:${USER}" "${OUTPUT_DIR}"
(cd "${OUTPUT_DIR}" && sha256sum "${EDITION}.iso" | tee "${EDITION}.iso-CHECKSUM")

echo ""
echo "✅ ¡ISO lista en: ${OUTPUT_DIR}/${EDITION}.iso!"


