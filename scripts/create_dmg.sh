#!/bin/bash
set -euo pipefail

APP_NAME="PliwLoader"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/${APP_NAME}.app"
DMG_NAME="${APP_NAME}-Installer.dmg"
ZIP_NAME="${APP_NAME}.zip"
PORTAL_DIR="${ROOT_DIR}/../public/public/pliw-loader"

"${ROOT_DIR}/scripts/build_app.sh"

echo "==> Installing to /Applications/${APP_NAME}.app..."
rm -rf "/Applications/${APP_NAME}.app"
cp -R "${APP_BUNDLE}" "/Applications/${APP_NAME}.app"

echo "==> Creating ${ZIP_NAME}..."
rm -f "${ROOT_DIR}/${ZIP_NAME}"
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ROOT_DIR}/${ZIP_NAME}"

echo "==> Creating ${DMG_NAME}..."
STAGING_DIR="$(mktemp -d)"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/"
ln -s /Applications "${STAGING_DIR}/Applications"
rm -f "${ROOT_DIR}/${DMG_NAME}"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING_DIR}" -ov -format UDZO "${ROOT_DIR}/${DMG_NAME}"
rm -rf "${STAGING_DIR}"

if [ -d "${ROOT_DIR}/../public" ]; then
  echo "==> Syncing installers to ${PORTAL_DIR}..."
  mkdir -p "${PORTAL_DIR}"
  cp "${ROOT_DIR}/${DMG_NAME}" "${PORTAL_DIR}/${DMG_NAME}"
  cp "${ROOT_DIR}/${ZIP_NAME}" "${PORTAL_DIR}/${ZIP_NAME}"
  ls -lh "${PORTAL_DIR}/${DMG_NAME}" "${PORTAL_DIR}/${ZIP_NAME}"
fi

echo "==> Packaging complete."
