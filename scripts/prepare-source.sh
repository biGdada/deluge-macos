#!/bin/zsh
set -euo pipefail

SRC_DIR="${1:?Usage: prepare-source.sh SRC_DIR UPSTREAM_TAG}"
UPSTREAM_TAG="${2:?Usage: prepare-source.sh SRC_DIR UPSTREAM_TAG}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATCH="$ROOT/patches/libtorrent-2.1-compat.patch"

echo "Preparing Deluge source for upstream tag $UPSTREAM_TAG"
rm -rf "$SRC_DIR"
git clone --depth 1 --branch "$UPSTREAM_TAG" \
  https://github.com/deluge-torrent/deluge.git "$SRC_DIR"

if grep -q 'def filter_supported_session_settings' "$SRC_DIR/deluge/core/core.py"; then
  echo "Upstream source already includes the libtorrent 2.1 compatibility fix"
  exit 0
fi

if [[ ! -f "$PATCH" ]]; then
  echo "Compatibility patch not found at $PATCH" >&2
  exit 1
fi

cd "$SRC_DIR"
git apply "$PATCH" || git apply --3way "$PATCH"
echo "Applied libtorrent 2.1 compatibility patch"
