#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AgentLiveWallpaper"
APP_BUNDLE="${ROOT_DIR}/release/${APP_NAME}.app"

cd "${ROOT_DIR}"
echo "==> Building ${APP_NAME} (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources/packs"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

if [ -d "${ROOT_DIR}/packs/office_2k_v1" ]; then
  cp -R "${ROOT_DIR}/packs/office_2k_v1" "${APP_BUNDLE}/Contents/Resources/packs/"
  for req in \
    "masks/window_glass_mask.png" \
    "skies/sky_dawn.jpg" \
    "skies/sky_day.jpg" \
    "skies/sky_sunset.jpg" \
    "skies/sky_night.jpg" \
    "lighting/lights_on_add.png" \
    "lighting/lights_off_mul.png" \
    "masks/character_lighting_mask.png" \
    "masks/character_rim_mask.png"; do
    if [ ! -f "${APP_BUNDLE}/Contents/Resources/packs/office_2k_v1/${req}" ]; then
      echo "ERROR: Missing required layered asset: ${req}" >&2
      exit 1
    fi
  done
  echo "==> Verified bundled clips/, skies/ (4x 2K), masks/window_glass_mask.png, and lighting/ (ray-traced ON/OFF)"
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
echo "==> Launching ${APP_NAME}..."
open "${APP_BUNDLE}"
