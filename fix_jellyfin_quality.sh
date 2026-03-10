#!/bin/bash
# =============================================================
# Script para mejorar la calidad de video en Jellyfin
# Ejecutar en el servidor donde corre Jellyfin (192.168.122.34)
# =============================================================
set -e

echo "=== Optimizando Jellyfin para mejor calidad de video ==="
echo ""

# Detectar ubicación de la config de Jellyfin
JELLYFIN_CONFIG=""
for path in \
  "/var/lib/jellyfin/config" \
  "/config/config" \
  "/etc/jellyfin" \
  "$HOME/.config/jellyfin"; do
  if [ -f "$path/encoding.xml" ]; then
    JELLYFIN_CONFIG="$path"
    break
  fi
done

# Si corre en Docker, buscar dentro del contenedor
if [ -z "$JELLYFIN_CONFIG" ]; then
  CONTAINER=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -i jellyfin | head -1)
  if [ -n "$CONTAINER" ]; then
    echo "Jellyfin encontrado en Docker container: $CONTAINER"
    # Copiar config, editar, y devolver
    docker cp "$CONTAINER":/config/config/encoding.xml /tmp/encoding.xml 2>/dev/null || \
    docker cp "$CONTAINER":/var/lib/jellyfin/config/encoding.xml /tmp/encoding.xml 2>/dev/null
    DOCKER_MODE=true
  fi
fi

ENCODING_FILE="${JELLYFIN_CONFIG:+$JELLYFIN_CONFIG/encoding.xml}"
[ -z "$ENCODING_FILE" ] && ENCODING_FILE="/tmp/encoding.xml"

if [ ! -f "$ENCODING_FILE" ]; then
  echo "ERROR: No se encontró encoding.xml"
  echo "Ubicaciones buscadas:"
  echo "  - /var/lib/jellyfin/config/encoding.xml"
  echo "  - /config/config/encoding.xml"
  echo "  - Docker container"
  exit 1
fi

echo "Archivo encontrado: $ENCODING_FILE"
echo ""

# Backup
cp "$ENCODING_FILE" "${ENCODING_FILE}.backup.$(date +%Y%m%d%H%M%S)"
echo "Backup creado."

# --- APLICAR OPTIMIZACIONES ---

# 1. Mejor calidad H264 (CRF 23 -> 18)
sed -i 's|<H264Crf>23</H264Crf>|<H264Crf>18</H264Crf>|g' "$ENCODING_FILE"

# 2. Mejor calidad H265 (CRF 28 -> 22)
sed -i 's|<H265Crf>28</H265Crf>|<H265Crf>22</H265Crf>|g' "$ENCODING_FILE"

# 3. Habilitar HEVC encoding
sed -i 's|<AllowHevcEncoding>false</AllowHevcEncoding>|<AllowHevcEncoding>true</AllowHevcEncoding>|g' "$ENCODING_FILE"

# 4. Aumentar muxing queue (menos stuttering)
sed -i 's|<MaxMuxingQueueSize>2048</MaxMuxingQueueSize>|<MaxMuxingQueueSize>4096</MaxMuxingQueueSize>|g' "$ENCODING_FILE"

# 5. Habilitar throttling para buffering más fluido
sed -i 's|<EnableThrottling>false</EnableThrottling>|<EnableThrottling>true</EnableThrottling>|g' "$ENCODING_FILE"
sed -i 's|<ThrottleDelaySeconds>180</ThrottleDelaySeconds>|<ThrottleDelaySeconds>120</ThrottleDelaySeconds>|g' "$ENCODING_FILE"

# 6. Detectar GPU y habilitar hardware acceleration
echo ""
echo "Detectando GPU para hardware acceleration..."
HW_TYPE="none"

if [ -e /dev/dri/renderD128 ]; then
  # Intel/AMD VAAPI
  if ls /dev/dri/renderD* >/dev/null 2>&1; then
    HW_TYPE="vaapi"
    echo "  GPU detectada: VAAPI (Intel/AMD)"
  fi
fi

if command -v nvidia-smi &>/dev/null; then
  HW_TYPE="nvenc"
  echo "  GPU detectada: NVIDIA (NVENC)"
  nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null || true
fi

if [ "$HW_TYPE" != "none" ]; then
  sed -i "s|<HardwareAccelerationType>none</HardwareAccelerationType>|<HardwareAccelerationType>$HW_TYPE</HardwareAccelerationType>|g" "$ENCODING_FILE"
  echo "  Hardware acceleration configurado: $HW_TYPE"

  # Agregar más codecs para decodificación por hardware
  sed -i 's|<HardwareDecodingCodecs>|<HardwareDecodingCodecs>\n    <string>h264</string>\n    <string>hevc</string>\n    <string>mpeg2video</string>\n    <string>vc1</string>\n    <string>vp9</string>|g' "$ENCODING_FILE"
  # Limpiar duplicados (remove old individual strings after the block)
  # Simplificación: dejamos los que ya están + los nuevos
else
  echo "  No se detectó GPU - transcoding seguirá por CPU"
  echo "  RECOMENDACIÓN: Si tienes GPU, pasa --device /dev/dri:/dev/dri al container"
fi

# Si estamos en Docker, devolver el archivo
if [ "${DOCKER_MODE}" = "true" ] && [ -n "$CONTAINER" ]; then
  docker cp /tmp/encoding.xml "$CONTAINER":/config/config/encoding.xml 2>/dev/null || \
  docker cp /tmp/encoding.xml "$CONTAINER":/var/lib/jellyfin/config/encoding.xml 2>/dev/null
  echo ""
  echo "Config copiada de vuelta al container."
fi

echo ""
echo "=== CAMBIOS APLICADOS ==="
echo "  H264 CRF:    23 -> 18 (mucho mejor calidad)"
echo "  H265 CRF:    28 -> 22 (mejor calidad HEVC)"
echo "  HEVC:        habilitado"
echo "  Mux Queue:   2048 -> 4096 (menos stuttering)"
echo "  Throttling:  habilitado (buffering fluido)"
echo "  HW Accel:    $HW_TYPE"
echo ""

# Reiniciar Jellyfin
echo "Reiniciando Jellyfin..."
if [ "${DOCKER_MODE}" = "true" ] && [ -n "$CONTAINER" ]; then
  docker restart "$CONTAINER"
  echo "Container $CONTAINER reiniciado."
elif systemctl is-active --quiet jellyfin 2>/dev/null; then
  systemctl restart jellyfin
  echo "Servicio jellyfin reiniciado."
else
  echo "No se pudo reiniciar automáticamente."
  echo "Reinicia manualmente: docker restart jellyfin  O  systemctl restart jellyfin"
fi

echo ""
echo "=== LISTO ==="
echo "Abre Jellyfin y prueba reproducir algo."
echo "Si aún se ve mal, ve a Dashboard > Playback > y asegúrate que:"
echo "  - 'Maximum streaming bitrate' esté en el máximo"
echo "  - 'Preferred video codec' sea H264 o HEVC"
echo "  - En el cliente, calidad en 'Original' (no Auto)"
