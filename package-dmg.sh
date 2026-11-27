#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="${1:-$ROOT/dist/Deluge.app}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
DMG="${DMG:-$OUT_DIR/Deluge-macOS-arm64.dmg}"

if [[ ! -d "$APP/Contents/MacOS" ]]; then
  echo "Deluge.app not found at $APP" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/deluge-dmg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/pkg"
mkdir -p "$STAGE"

# Package from a fresh staging copy. Signing and sealing must happen outside
# Documents because macOS 26 adds FinderInfo there and breaks the signature.
cp -R "$APP" "$STAGE/Deluge.app"
zsh "$ROOT/sign-app.sh" "$STAGE/Deluge.app" >/dev/null

rm -f "$DMG"
hdiutil create -volname Deluge -srcfolder "$STAGE" -ov -format UDZO -fs APFS "$DMG" >/dev/null

echo "Created $DMG"
shasum -a 256 "$DMG"
