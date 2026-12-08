#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELEASE_REPO="${RELEASE_REPO:-jn04dev/proxlock}"
BINARY_PATH="${1:-}"
NOTES="${2:-ProxLock macOS release}"

if [[ -z "${BINARY_PATH}" || ! -f "${BINARY_PATH}" ]]; then
    echo "Usage: $0 <path-to-arm64-release-ProxLock-binary> [release-notes]" >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/Resources/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${ROOT_DIR}/Resources/Info.plist")"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "${ROOT_DIR}/Resources/Info.plist")"

echo "Building, signing, and packaging ProxLock v${VERSION} (build ${BUILD})..."
"${ROOT_DIR}/Scripts/build_app.sh" "${BINARY_PATH}"

STAMP="$(date +%Y%m%d-%H%M%S)"
RELEASE_DIR="${ROOT_DIR}/dist/release-${VERSION}-${STAMP}"
mkdir -p "${RELEASE_DIR}"

ZIP_NAME="ProxLock-v${VERSION}-arm64.zip"
ZIP_PATH="${RELEASE_DIR}/${ZIP_NAME}"
MANIFEST_PATH="${RELEASE_DIR}/proxlock-latest.json"

ditto -c -k --sequesterRsrc --keepParent "${ROOT_DIR}/dist/ProxLock.app" "${ZIP_PATH}"

SHA256="$(shasum -a 256 "${ZIP_PATH}" | awk '{print $1}')"
SIZE_BYTES="$(stat -f '%z' "${ZIP_PATH}")"
TAG="proxlock-v${VERSION}"
DOWNLOAD_URL="https://github.com/${RELEASE_REPO}/releases/download/${TAG}/${ZIP_NAME}"

python3 - "${MANIFEST_PATH}" "${VERSION}" "${BUILD}" "${MIN_MACOS}" "${SHA256}" "${SIZE_BYTES}" "${DOWNLOAD_URL}" "${NOTES}" <<'PY'
import json
import sys

out_path, version, build, min_macos, sha256, size_bytes, download_url, notes = sys.argv[1:]
manifest = {
    "version": version,
    "build": int(build),
    "minMacOS": min_macos,
    "arch": "arm64",
    "sha256": sha256,
    "sizeBytes": int(size_bytes),
    "downloadUrl": download_url,
    "notes": notes,
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, indent=2)
    fh.write("\n")
PY

echo "Generated manifest:"
cat "${MANIFEST_PATH}"

# Publish or update versioned tag proxlock-vX.Y.Z
if gh release view "${TAG}" -R "${RELEASE_REPO}" >/dev/null 2>&1; then
    gh release upload "${TAG}" "${ZIP_PATH}" "${MANIFEST_PATH}" --clobber -R "${RELEASE_REPO}"
    gh release edit "${TAG}" --title "ProxLock v${VERSION}" --notes "${NOTES}" -R "${RELEASE_REPO}"
else
    gh release create "${TAG}" "${ZIP_PATH}" "${MANIFEST_PATH}" \
        --title "ProxLock v${VERSION}" \
        --notes "${NOTES}" \
        -R "${RELEASE_REPO}"
fi

# Publish or update rolling proxlock-latest tag
if gh release view "proxlock-latest" -R "${RELEASE_REPO}" >/dev/null 2>&1; then
    gh release upload "proxlock-latest" "${MANIFEST_PATH}" "${ZIP_PATH}" --clobber -R "${RELEASE_REPO}"
    gh release edit "proxlock-latest" --title "ProxLock Latest (v${VERSION})" --notes "${NOTES}" -R "${RELEASE_REPO}"
else
    gh release create "proxlock-latest" "${MANIFEST_PATH}" "${ZIP_PATH}" \
        --title "ProxLock Latest (v${VERSION})" \
        --notes "${NOTES}" \
        -R "${RELEASE_REPO}"
fi

echo "Published ${TAG} and proxlock-latest to ${RELEASE_REPO}"
