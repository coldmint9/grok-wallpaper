#!/usr/bin/env bash
set -euo pipefail

# Pre-bake 60fps or 120fps motion-interpolated clips for a wallpaper pack.
# Usage: ./scripts/bake-fps.sh 60 [packs/office_2k_v1]

TARGET_FPS="${1:-60}"
PACK_DIR="${2:-$(cd "$(dirname "$0")/.." && pwd)/packs/office_2k_v1}"
SRC_DIR="${PACK_DIR}/clips"
OUT_DIR="${PACK_DIR}/clips_${TARGET_FPS}fps"

if [ ! -d "${SRC_DIR}" ]; then
  echo "Source clips dir not found: ${SRC_DIR}" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
echo "==> Pre-baking ${TARGET_FPS}fps clips into ${OUT_DIR}..."

for f in "${SRC_DIR}"/*.mp4; do
  name="$(basename "$f")"
  echo "  -> ${name} @ ${TARGET_FPS}fps"
  ffmpeg -y -hide_banner -loglevel error -i "$f"     -vf "minterpolate=fps=${TARGET_FPS}:mi_mode=mci:mc_mode=aobmc:me_mode=bidir:vsbmc=1"     -c:v libx264 -profile:v high -pix_fmt yuv420p -crf 18 -preset medium     -movflags +faststart -an     "${OUT_DIR}/${name}"
done

echo "==> Done! Select ${TARGET_FPS} fps in the AgentLiveWallpaper menu bar."
