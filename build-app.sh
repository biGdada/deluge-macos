#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="${SRC_DIR:-$ROOT/deluge-src}"
APP="${1:-$ROOT/dist/Deluge.app}"
CONTENTS="$APP/Contents"
RESOURCES="$CONTENTS/Resources"
VENV="$RESOURCES/venv"
BREW_PREFIX="${BREW_PREFIX:-$(brew --prefix)}"
MACOSX_MIN="${MACOSX_MIN:-15.0}"
export MACOSX_DEPLOYMENT_TARGET="$MACOSX_MIN"

if [[ ! -d "$SRC_DIR/deluge" ]]; then
  echo "Deluge source not found at $SRC_DIR" >&2
  exit 1
fi

if ! python3 -c 'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk' 2>/dev/null; then
  echo "PyGObject/GTK3 is not importable from python3. Install the Homebrew dependencies first." >&2
  exit 1
fi

echo "Building $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$RESOURCES/runtime"

cp "$ROOT/runtime/gtkosx_application.py" "$RESOURCES/runtime/"
cp "$SRC_DIR/packaging/osx/deluge.icns" "$SRC_DIR/packaging/osx/torrent.icns" "$RESOURCES/"
cp "$SRC_DIR/LICENSE" "$RESOURCES/DELUGE-LICENSE.txt"
rsync -a \
  --exclude '.git' \
  --exclude '.pytest_cache' \
  --exclude '__pycache__' \
  --exclude '_pytest_temp' \
  --exclude 'build' \
  --exclude '*.pyc' \
  "$SRC_DIR/" "$RESOURCES/source/"

python3 -m venv --system-site-packages "$VENV"
"$VENV/bin/pip" install --upgrade "$SRC_DIR"

# Codesign rejects symlinks inside app bundles, so use the real Homebrew
# Python directly and point it at the venv's site-packages via PYTHONPATH.
PYTHON_BIN="$(python3 -c 'import sys; print(sys.executable)')"
PY_DIR="$("$VENV/bin/python" -c 'import sys; print(f"python{sys.version_info.major}.{sys.version_info.minor}")')"
PY_VERSION="${PY_DIR#python}"
PY_SITE="$VENV/lib/$PY_DIR/site-packages"

# Build and install the bundled plugin eggs. Deluge excludes these from the
# main wheel, and the GTK plugin manager only discovers egg metadata.
echo "Building Deluge plugin eggs"
for setup in "$SRC_DIR"/deluge/plugins/*/setup.py; do
  plugin_dir="$(dirname "$setup")"
  (cd "$plugin_dir" && PYTHONPATH="$PY_SITE" "$PYTHON_BIN" setup.py bdist_egg -d .. >/dev/null 2>&1)
done
mkdir -p "$PY_SITE/deluge/plugins" "$RESOURCES/plugins" "$RESOURCES/source/deluge/plugins"
cp "$SRC_DIR"/deluge/plugins/*.egg "$PY_SITE/deluge/plugins/"
cp "$SRC_DIR"/deluge/plugins/*.egg "$RESOURCES/plugins/"
cp "$SRC_DIR"/deluge/plugins/*.egg "$RESOURCES/source/deluge/plugins/"

grep -rlF "$VENV/bin/python3.15" "$VENV/bin" 2>/dev/null | while read -r script; do
  sed -i '' "s|$VENV/bin/python3.15|$PYTHON_BIN|g" "$script"
done
rm -f "$VENV/bin/python" "$VENV/bin/python3" "$VENV/bin/python3.15"

VERSION="$("$PYTHON_BIN" -c "import sys; sys.path.insert(0, '$PY_SITE'); from importlib.metadata import version; print(version('Deluge'))")"
YEAR="$(date +%Y)"
PYTHON_INCLUDE="$("$PYTHON_BIN" -c 'import sysconfig; print(sysconfig.get_paths()["include"])')"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>English</string>
    <key>CFBundleDisplayName</key>
    <string>Deluge</string>
    <key>CFBundleExecutable</key>
    <string>Deluge</string>
    <key>CFBundleGetInfoString</key>
    <string>$VERSION - current Deluge codebase</string>
    <key>CFBundleIconFile</key>
    <string>deluge.icns</string>
    <key>CFBundleIdentifier</key>
    <string>org.deluge.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Deluge</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleSignature</key>
    <string>DL##</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MACOSX_MIN</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright 2008-$YEAR Deluge Team. GPL-3.0-or-later.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>torrent</string>
            </array>
            <key>CFBundleTypeIconFile</key>
            <string>torrent.icns</string>
            <key>CFBundleTypeName</key>
            <string>BitTorrent Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.bittorrent.torrent</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>Magnet URI</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>magnet</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Build a native launcher that embeds Python. Executing Homebrew's Python.app
# helper made macOS show a "Python" application menu and attribute local
# network access to Python instead of Deluge.app.
clang -O2 ${=APP_ARCH_FLAGS:-} \
  -mmacosx-version-min=$MACOSX_MIN \
  -DPY_DIR="\"$PY_DIR\"" \
  -DPY_VERSION="\"$PY_VERSION\"" \
  -DBREW_PREFIX="\"$BREW_PREFIX\"" \
  -I"$PYTHON_INCLUDE" \
  -F"$BREW_PREFIX/Frameworks" \
  -framework Python \
  -Wl,-rpath,"$BREW_PREFIX/Frameworks" \
  -Wl,-rpath,"$BREW_PREFIX/lib" \
  -o "$CONTENTS/MacOS/Deluge" \
  "$ROOT/runtime/deluge_launcher.c"
chmod +x "$CONTENTS/MacOS/Deluge"

if [[ "${BUNDLE_RUNTIME:-1}" != "0" ]]; then
  BREW_PREFIX="$BREW_PREFIX" PY_DIR="$PY_DIR" PY_VERSION="$PY_VERSION" \
    zsh "$ROOT/bundle-runtime.sh" "$APP"
fi

# Bundled Homebrew binaries may have been compiled with a newer minimum OS.
# Lower their load commands to the app's deployment target before signing.
python3 "$ROOT/patch-minos.py" "$APP" "$MACOSX_MIN"

# Sign in a scratch directory. macOS 26 can add FinderInfo to bundles stored
# under Documents after signing, which invalidates the signature. The sign
# helper also signs loose Mach-O files rewritten by the runtime bundler.
SIGN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/deluge-sign.XXXXXX")"
trap 'rm -rf "$SIGN_DIR"' EXIT
SIGN_APP="$SIGN_DIR/Deluge.app"
cp -R "$APP" "$SIGN_APP"
zsh "$ROOT/sign-app.sh" "$SIGN_APP" >/dev/null
rm -rf "$APP"
cp -R "$SIGN_APP" "$APP"
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --verify --deep --strict "$APP" >/dev/null

echo "Built $APP (Deluge $VERSION)"
