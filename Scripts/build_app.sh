#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/Resources/Info.plist")"
APP_NAME="ProxLock"
BINARY_PATH="${1:-}"
STAMP="$(date +%Y%m%d-%H%M%S)"
STAGING_ROOT="${ROOT_DIR}/dist/run-${STAMP}"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
DMG_STAGING="${STAGING_ROOT}/dmg-staging"
DMG_OUT="${DMG_OUT:-${ROOT_DIR}/dist/${APP_NAME}-v${VERSION}.dmg}"

if [[ -z "${BINARY_PATH}" || ! -f "${BINARY_PATH}" ]]; then
    echo "Usage: $0 <path-to-arm64-release-ProxLock-binary>" >&2
    exit 1
fi

# Verify arm64-only native binary
FILE_OUT="$(file "${BINARY_PATH}")"
echo "Binary check: ${FILE_OUT}"
if [[ "${FILE_OUT}" != *"arm64"* ]]; then
    echo "ERROR: Binary is not arm64!" >&2
    exit 1
fi

mkdir -p "${STAGING_ROOT}/${APP_NAME}.app/Contents/MacOS" "${STAGING_ROOT}/${APP_NAME}.app/Contents/Resources" "${DMG_STAGING}"

cp "${BINARY_PATH}" "${STAGING_ROOT}/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"
chmod 755 "${STAGING_ROOT}/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"
cp "${ROOT_DIR}/Resources/Info.plist" "${STAGING_ROOT}/${APP_NAME}.app/Contents/Info.plist"
cp "${ROOT_DIR}/Resources/AppIcon.icns" "${STAGING_ROOT}/${APP_NAME}.app/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "${STAGING_ROOT}/${APP_NAME}.app/Contents/PkgInfo"

# Strip any extended attributes before signing
xattr -cr "${STAGING_ROOT}/${APP_NAME}.app"

# Sign with Apple Development identity if available (preserves Keychain/TCC ACL stability across rebuilds),
# otherwise fall back cleanly to ad-hoc signing with stable bundle identifier.
SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}')"
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "Signing bundle with identity: ${SIGN_IDENTITY}"
    codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" --identifier "com.jn04dev.proxlock" "${STAGING_ROOT}/${APP_NAME}.app"
else
    echo "Signing bundle with hardened-runtime ad-hoc signature"
    codesign --force --deep --options runtime --sign - --identifier "com.jn04dev.proxlock" "${STAGING_ROOT}/${APP_NAME}.app"
fi

echo "Verifying code signature and hardened runtime flag..."
codesign --verify --deep --strict --verbose=2 "${STAGING_ROOT}/${APP_NAME}.app"
CODESIGN_INFO="$(codesign -dv --verbose=4 "${STAGING_ROOT}/${APP_NAME}.app" 2>&1)"
echo "${CODESIGN_INFO}"
if ! printf '%s\n' "${CODESIGN_INFO}" | grep -Eq 'CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime'; then
    echo "ERROR: Hardened runtime flag missing from CodeDirectory flags!" >&2
    exit 1
fi

# Publish latest verified .app to dist/ProxLock.app
if [[ -d "${APP_BUNDLE}" ]]; then
    rm -rf "${APP_BUNDLE}"
fi
cp -R "${STAGING_ROOT}/${APP_NAME}.app" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

# Prepare clean DMG staging directory (no __MACOSX, no stray metadata)
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGING}/Applications"
xattr -cr "${DMG_STAGING}/${APP_NAME}.app"

hdiutil create \
    -volname "${APP_NAME} v${VERSION}" \
    -srcfolder "${DMG_STAGING}" \
    -ov \
    -format UDZO \
    "${DMG_OUT}"

echo "Built DMG: ${DMG_OUT}"
ls -lh "${DMG_OUT}"
