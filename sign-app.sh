#!/bin/zsh
set -euo pipefail

APP="${1:?Usage: sign-app.sh /path/to/Deluge.app}"
CONTENTS="$APP/Contents"

if [[ ! -d "$CONTENTS/MacOS" ]]; then
  echo "Deluge.app not found at $APP" >&2
  exit 1
fi

# Bytecode must not be written into a sealed bundle, and loose Mach-O files
# changed by install_name_tool need their own signatures. codesign --deep only
# signs nested bundles, so sign every Mach-O file explicitly first. Clear
# FinderInfo and other xattrs before signing; codesign rejects them on Mach-O.
# Make every entry owner-writable first: bundled Python/typelib files are often
# mode 444, which prevents users from clearing quarantine with xattr -dr.

# codesign --strict can fail on symlinks whose targets are outside the sealed
# bundle or missing. Keep valid in-bundle aliases such as
# Python.framework/Versions/Current, materialize links that point at a real
# file outside the app, and drop anything broken. realpath canonicalizes /var
# to /private/var, so canonicalize the app root too before comparing paths.
app_real="$(realpath "$APP")"
while IFS= read -r -d '' link; do
  target="$(realpath "$link" 2>/dev/null || true)"
  if [[ -n "$target" && "$target" == "$app_real/"* && -e "$target" ]]; then
    continue
  fi
  if [[ -n "$target" && -f "$target" ]]; then
    rm -f "$link"
    cp -L "$target" "$link"
  else
    rm -f "$link"
  fi
done < <(find "$APP" -type l -print0)

find "$APP" -exec chmod u+w {} + 2>/dev/null || true
find "$APP" -exec xattr -c {} + 2>/dev/null || true
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
find "$APP" -type d -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
find "$APP" -type f -name '*.pyc' -delete 2>/dev/null || true

typeset -a machos
machos=()
while IFS= read -r -d '' file; do
  if file -b "$file" | grep -q 'Mach-O'; then
    machos+=("$file")
  fi
done < <(find "$APP" -type f -print0)

sign_file() {
  local file="$1"
  chmod u+w "$file" 2>/dev/null || true
  if ! codesign --force --sign - "$file" >/dev/null; then
    echo "Failed to sign $file" >&2
    return 1
  fi
}

# Signing the main executable makes codesign inspect the whole bundle, so every
# loose dylib and extension must already be signed when it is reached.
for file in "${machos[@]}"; do
  [[ "$file" == "$CONTENTS/MacOS/Deluge" ]] && continue
  sign_file "$file"
done
for file in "${machos[@]}"; do
  [[ "$file" == "$CONTENTS/MacOS/Deluge" ]] && sign_file "$file"
done

codesign --force --deep --sign - "$APP" >/dev/null
codesign --verify --deep --strict "$APP"

echo "Signed $APP"
