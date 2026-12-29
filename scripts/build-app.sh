#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AgentLiveWallpaper"
APP_BUNDLE="${APP_OUTPUT_DIR:-${ROOT_DIR}/release}/${APP_NAME}.app"

case "${1:-}" in
  --no-launch|"") ;;
  *) echo "Usage: $0 [--no-launch]" >&2; exit 2 ;;
esac

cd "${ROOT_DIR}"
export CLANG_MODULE_CACHE_PATH="${ROOT_DIR}/.build/local-module-cache"
build=(swift build -c release --disable-sandbox -debug-info-format none)
echo "==> Building ${APP_NAME} (release)..."
"${build[@]}"

BIN_PATH="$("${build[@]}" --show-bin-path)/${APP_NAME}"

echo "==> Packaging ${APP_BUNDLE}..."
if [[ -n "${APP_OUTPUT_DIR:-}" && -e "$APP_BUNDLE" ]]; then
  echo "Refusing to replace an existing custom output: $APP_BUNDLE" >&2
  exit 1
fi
if [[ -z "${APP_OUTPUT_DIR:-}" ]]; then rm -rf "${APP_BUNDLE}"; fi
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources/packs"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp -R "${ROOT_DIR}/packs/office_2k_v1" "${APP_BUNDLE}/Contents/Resources/packs/"
for req in \
  "layered/desk_idle_loop.mov" \
  "layered/desk_stretch.mov" \
  "layered/desk_typing_focused.mov" \
  "layered/desk_thinking_crossed.mov" \
  "layered/desk_done_cheer.mov" \
  "layered/audio/typing_loop.m4a" \
  "layered/audio/cheer_clap.m4a" \
  "masks/window_glass_mask_classic.png" \
  "layered/room_clean_2k.jpg" \
  "layered/window_glass_mask_layered.png" \
  "layered/layered_lights_on_add.png" \
  "layered/layered_lights_off_mul.png" \
  "clips/idle.mp4" \
  "masks/window_glass_mask.png" \
  "skies/sky_dawn.jpg" \
  "skies/sky_day.jpg" \
  "skies/sky_sunset.jpg" \
  "skies/sky_night.jpg" \
  "lighting/lights_on_add.png" \
  "lighting/lights_off_mul.png" \
  "masks/character_lighting_mask.png" \
  "masks/character_rim_mask.png"; do
  if [ ! -s "${APP_BUNDLE}/Contents/Resources/packs/office_2k_v1/${req}" ]; then
    echo "ERROR: Missing required layered asset: ${req}" >&2
    exit 1
  fi
done
echo "==> Verified five native movies, two action sounds, office skies, masks and lighting"

pet_dir="${APP_BUNDLE}/Contents/Resources/packs/desktop_pet_v1"
mkdir -p "$pet_dir"
for clip in idle thinking working speaking celebrating crouch walk_cycle pet_x_like \
  pet_{dock_sit,wall_lean,working_read,working_notes,browse_x}_{enter,loop,exit}; do
  movie="$ROOT_DIR/packs/desktop_pet_v1/$clip.mov"
  [[ -s "$movie" ]] || { echo "Missing $movie" >&2; exit 1; }
  cp "$movie" "$pet_dir/"
done
if [[ -s "$ROOT_DIR/packs/desktop_pet_v1/pet.json" ]]; then
  cp "$ROOT_DIR/packs/desktop_pet_v1/pet.json" "$pet_dir/pet.json"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>AgentLiveWallpaper</string>
    <key>CFBundleIdentifier</key>
    <string>com.grokbot.AgentLiveWallpaper</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AgentLiveWallpaper</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Built successfully: ${APP_BUNDLE}"
if [[ "${1:-}" == --no-launch ]]; then exit 0; fi
echo "==> Launching ${APP_NAME}..."
open "${APP_BUNDLE}"
