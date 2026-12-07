#!/bin/bash
set -euo pipefail

APP_NAME="PliwLoader"
BUNDLE_ID="com.local.pliw-loader"
VERSION="1.0.1"
BUILD_NUMBER="2"
SIGN_IDENTITY="PliwDeveloper"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BIN_DIR="${RESOURCES_DIR}/bin"
CACHE_BIN_DIR="${ROOT_DIR}/build_cache/bin"

echo "==> Building ${APP_NAME} v${VERSION} (Release)..."
cd "${ROOT_DIR}"
swift build -c release

BINARY_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [ ! -f "${BINARY_PATH}" ]; then
  echo "Error: Built binary not found at ${BINARY_PATH}"
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${BIN_DIR}" "${CACHE_BIN_DIR}"
cp "${BINARY_PATH}" "${MACOS_DIR}/${APP_NAME}"

# Copy AppIcon.icns if present
if [ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]; then
  cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Bundle yt-dlp into Contents/Resources/bin/
if [ -x "${CACHE_BIN_DIR}/yt-dlp" ]; then
  cp "${CACHE_BIN_DIR}/yt-dlp" "${BIN_DIR}/yt-dlp"
elif command -v yt-dlp >/dev/null 2>&1; then
  cp "$(command -v yt-dlp)" "${BIN_DIR}/yt-dlp"
else
  echo "==> Downloading official yt-dlp_macos into build_cache/bin/..."
  curl -fL "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos" -o "${CACHE_BIN_DIR}/yt-dlp"
  chmod 755 "${CACHE_BIN_DIR}/yt-dlp"
  cp "${CACHE_BIN_DIR}/yt-dlp" "${BIN_DIR}/yt-dlp"
fi
chmod 755 "${BIN_DIR}/yt-dlp"

# Bundle ffmpeg into Contents/Resources/bin/
if [ -x "${CACHE_BIN_DIR}/ffmpeg" ]; then
  cp "${CACHE_BIN_DIR}/ffmpeg" "${BIN_DIR}/ffmpeg"
elif command -v ffmpeg >/dev/null 2>&1; then
  cp "$(command -v ffmpeg)" "${BIN_DIR}/ffmpeg"
else
  echo "Warning: ffmpeg not found in build_cache/bin/ or PATH. Place a static macOS ffmpeg binary in ${CACHE_BIN_DIR}/ffmpeg to bundle it."
fi
[ -f "${BIN_DIR}/ffmpeg" ] && chmod 755 "${BIN_DIR}/ffmpeg"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleDisplayName</key>
  <string>Pliw Loader</string>
  <key>CFBundleName</key>
  <string>Pliw Loader</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
EOF

echo "==> Code signing ${APP_BUNDLE}..."
if security find-identity -v -p codesigning 2>/dev/null | grep -q "${SIGN_IDENTITY}"; then
  codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
  echo "==> Signed with persistent identity: ${SIGN_IDENTITY}"
else
  codesign --force --deep --sign - "${APP_BUNDLE}"
  echo "==> Signed ad-hoc (PliwDeveloper identity not found in keychain)"
fi

echo "==> Done: ${APP_BUNDLE}"
