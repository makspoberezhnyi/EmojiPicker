#!/bin/bash
# Builds dist/EmojiPicker-<version>.dmg: EmojiPicker.app plus an Applications shortcut to drag it onto.
# Builds a universal app (Apple Silicon + Intel) by default; pass UNIVERSAL=0 for this Mac's architecture only.
# Usage: macos/scripts/make_dmg.sh        VERSION=1.2 macos/scripts/make_dmg.sh
set -euo pipefail

cd "$(dirname "$0")/.."

export VERSION="${VERSION:-1.0}"
export UNIVERSAL="${UNIVERSAL:-1}"

scripts/build_app.sh

DMG="dist/EmojiPicker-${VERSION}.dmg"
STAGING="$(mktemp -d)"
trap 'rm -rf "${STAGING}"' EXIT

echo "==> Staging disk image"
cp -R "dist/EmojiPicker.app" "${STAGING}/"
ln -s /Applications "${STAGING}/Applications"

echo "==> Creating ${DMG}"
rm -f "${DMG}"
hdiutil create -volname "EmojiPicker" -srcfolder "${STAGING}" -fs HFS+ -format UDZO -ov "${DMG}" >/dev/null
hdiutil verify "${DMG}" >/dev/null

echo "==> Built ${DMG} ($(du -h "${DMG}" | cut -f1))"
