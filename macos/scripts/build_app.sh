#!/bin/bash
# Builds a release binary and packages it as dist/EmojiPicker.app (ad-hoc signed).
# UNIVERSAL=1 builds one binary for both Apple Silicon and Intel Macs (needs Xcode, not just the toolchain).
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="EmojiPicker"
BUNDLE_ID="com.emojipicker.app"
VERSION="${VERSION:-1.0}"
RESOURCE_BUNDLE="EmojiPicker_EmojiPickerCore.bundle"

APP="dist/${APP_NAME}.app"
CONTENTS="${APP}/Contents"

echo "==> Cleaning ${APP}"
rm -rf "${APP}"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

echo "==> Building release binary"
swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

if [[ ! -x "${BIN_DIR}/${APP_NAME}" ]]; then
    echo "error: release binary not found at ${BIN_DIR}/${APP_NAME}" >&2
    exit 1
fi

echo "==> Assembling ${APP}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "${BIN_DIR}/${APP_NAME}" "${CONTENTS}/MacOS/${APP_NAME}"

# SwiftPM resource bundle (what Bundle.module reads) plus a loose copy of the catalog
# so the app can find it even if the bundle layout changes.
if [[ ! -d "${BIN_DIR}/${RESOURCE_BUNDLE}" ]]; then
    echo "error: resource bundle not found at ${BIN_DIR}/${RESOURCE_BUNDLE}" >&2
    exit 1
fi
cp -R "${BIN_DIR}/${RESOURCE_BUNDLE}" "${CONTENTS}/Resources/"
cp "Sources/EmojiPickerCore/Resources/emojis.json" "${CONTENTS}/Resources/emojis.json"

cat > "${CONTENTS}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Prefer a stable Keychain signing identity so macOS Accessibility (TCC) grants
# survive rebuilds instead of breaking on every ad-hoc cdhash change.
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F\" '/Apple Development|Developer ID Application/ { print $2; exit }')"
fi
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "==> Signing with '${SIGN_IDENTITY}'"
    codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" "${APP}"
else
    echo "==> Signing (ad-hoc fallback; no Apple Development identity found)"
    codesign --force --deep --sign - "${APP}"
fi
codesign --verify --deep --strict "${APP}"

if [[ ! -x "${CONTENTS}/MacOS/${APP_NAME}" ]]; then
    echo "error: ${CONTENTS}/MacOS/${APP_NAME} is missing or not executable" >&2
    exit 1
fi

echo "==> Built and signed ${APP}"
