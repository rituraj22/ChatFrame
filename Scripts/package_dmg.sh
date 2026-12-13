#!/usr/bin/env bash
set -euo pipefail

APP_PATH="${1:-dist/ChatFrame.app}"
OUT_DMG="${2:-dist/ChatFrame-macOS-arm64.dmg}"
VOL_NAME="${3:-ChatFrame}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: app bundle not found at $APP_PATH" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/chatframe-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

ditto "$APP_PATH" "$STAGE_DIR/$(basename "$APP_PATH")"
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$(dirname "$OUT_DMG")"
rm -f "$OUT_DMG"

hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$OUT_DMG"

hdiutil verify "$OUT_DMG"
echo "Packaged: $OUT_DMG"
