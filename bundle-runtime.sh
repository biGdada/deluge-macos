#!/bin/zsh
set -euo pipefail

APP="${1:?Usage: bundle-runtime.sh /path/to/Deluge.app}"
BREW_PREFIX="${BREW_PREFIX:-/opt/homebrew}"
PY_DIR="${PY_DIR:-python3.15}"
PY_VERSION="${PY_VERSION:-${PY_DIR#python}}"

CONTENTS="$APP/Contents"
RESOURCES="$CONTENTS/Resources"
FRAMEWORKS="$CONTENTS/Frameworks"
PY_SITE="$RESOURCES/venv/lib/$PY_DIR/site-packages"
BREW_SITE="$BREW_PREFIX/lib/$PY_DIR/site-packages"

# Versioned dylibs often live only inside the formula directory, not in
# /opt/homebrew/lib. Index them once by filename for the resolvers below.
typeset -A BREW_DYLIBS
while IFS= read -r lib; do
  base="${lib:t}"
  [[ -n "${BREW_DYLIBS[$base]-}" ]] || BREW_DYLIBS[$base]="$lib"
done < <(find -L "$BREW_PREFIX/Cellar" -type f -name '*.dylib' -print 2>/dev/null)

typeset -a macho_files
macho_files=()

brew_library_source() {
  local name="$1" source
  source="${BREW_DYLIBS[$name]-}"
  [[ -n "$source" || ! -e "$BREW_PREFIX/lib/$name" ]] || source="$BREW_PREFIX/lib/$name"
  printf '%s' "$source"
}

# GI typelibs load their shared libraries by name at runtime, so dylibbundler
# cannot discover them from the Python extensions. Copy every library named by
# a bundled typelib, including absolute Homebrew paths embedded in old ones.
copy_typelib_libraries() {
  local typelib lib base source
  for typelib in "$RESOURCES/girepository-1.0"/*.typelib; do
    [[ -e "$typelib" ]] || continue
    while IFS= read -r lib; do
      [[ "$lib" == *.dylib ]] || continue
      base="${lib:t}"
      [[ -e "$FRAMEWORKS/$base" ]] && continue
      if [[ "$lib" == /* && -e "$lib" ]]; then
        source="$lib"
      else
        source="$(brew_library_source "$base")"
      fi
      if [[ -z "$source" || ! -e "$source" ]]; then
        echo "Cannot resolve typelib library: $lib (from ${typelib:t})" >&2
        return 1
      fi
      cp -L "$source" "$FRAMEWORKS/$base"
      chmod u+w "$FRAMEWORKS/$base" 2>/dev/null || true
    done < <(strings "$typelib" | grep -E '(^|/)[A-Za-z0-9_.+-]+\.dylib$' || true)
  done
}

refresh_macho_files() {
  local file
  macho_files=("$CONTENTS/MacOS/Deluge")
  while IFS= read -r file; do
    [[ "$(file -b "$file")" == *Mach-O* ]] && macho_files+=("$file")
  done < <(find "$FRAMEWORKS" "$RESOURCES/gdk-pixbuf-loaders" "$PY_SITE" -type f -print)
}

copy_absolute_deps() {
  local file dep base dest
  for file in "${macho_files[@]}"; do
    while IFS= read -r dep; do
      [[ "$dep" == "$BREW_PREFIX"/* && "$dep" != *Python.framework* ]] || continue
      base="${dep:t}"
      dest="$FRAMEWORKS/$base"
      if [[ ! -e "$dest" ]]; then
        cp -L "$dep" "$dest"
        chmod u+w "$dest" 2>/dev/null || true
      fi
      install_name_tool -change "$dep" "@executable_path/../Frameworks/$base" "$file"
    done < <(otool -L "$file" 2>/dev/null | awk 'NR > 1 {print $1}')
  done
}

resolve_bundled_deps() {
  local file dep base rel dest source
  for file in "${macho_files[@]}"; do
    while IFS= read -r dep; do
      [[ "$dep" == @executable_path/../Frameworks/* ]] || continue
      rel="${dep#@executable_path/../Frameworks/}"
      dest="$FRAMEWORKS/$rel"
      [[ -e "$dest" ]] && continue
      # Framework paths such as Python.framework/Versions/3.15/Python are already
      # bundled; only flat dylib references need resolving from Homebrew.
      [[ "$rel" == */* ]] && {
        echo "Cannot resolve bundled dependency: $dep (from ${file#$APP/})" >&2
        return 1
      }
      base="$rel"
      source="$(brew_library_source "$base")"
      if [[ -n "$source" && -e "$source" ]]; then
        cp -L "$source" "$dest"
        chmod u+w "$dest" 2>/dev/null || true
      else
        echo "Cannot resolve bundled dependency: $dep (from ${file#$APP/})" >&2
        return 1
      fi
    done < <(otool -L "$file" 2>/dev/null | awk 'NR > 1 {print $1}')
  done
}

bundle_pass() {
  local file
  local -a pass_args
  for file in "${macho_files[@]}"; do
    pass_args+=(-x "$file")
  done
  dylibbundler \
    -ns -of -cd \
    -d "$FRAMEWORKS" \
    -p "@executable_path/../Frameworks/" \
    -i /usr/lib \
    -i /System \
    -i "$BREW_PREFIX/Frameworks" \
    -s "$BREW_PREFIX/lib" \
    "${pass_args[@]}"
  refresh_macho_files
  copy_absolute_deps
  resolve_bundled_deps
  # resolve_bundled_deps can copy a raw Homebrew dylib after the first rewrite.
  # Rewrite again so a late copy does not carry absolute build-machine paths.
  refresh_macho_files
  copy_absolute_deps
}

echo "Bundling runtime into $APP"

rm -rf "$FRAMEWORKS"
mkdir -p "$FRAMEWORKS" \
  "$RESOURCES/share" \
  "$RESOURCES/glib-2.0" \
  "$RESOURCES/gdk-pixbuf-loaders"
chmod -R u+w "$PY_SITE" 2>/dev/null || true

# Only the active Python version is needed. Homebrew's framework directory can
# contain several versions through symlinks; copying it wholesale wastes ~1 GB.
mkdir -p "$FRAMEWORKS/Python.framework/Versions"
cp -RL "$BREW_PREFIX/Frameworks/Python.framework/Versions/$PY_VERSION" \
  "$FRAMEWORKS/Python.framework/Versions/"
ln -sfn "$PY_VERSION" "$FRAMEWORKS/Python.framework/Versions/Current"

# Python packages that came from Homebrew rather than pip.
for item in gi cairo; do
  rm -rf "$PY_SITE/$item"
  cp -RL "$BREW_SITE/$item" "$PY_SITE/"
done
for item in "$BREW_SITE"/libtorrent*.so "$BREW_SITE"/libtorrent*.egg-info \
            "$BREW_SITE"/pycairo*.dist-info; do
  if [[ -e "$item" ]]; then
    rm -rf "$PY_SITE/${item:t}"
    cp -RL "$item" "$PY_SITE/"
  fi
done

# GObject introspection typelibs and their dylibs. PyGObject 2 loads the
# libgirepository-2.0 dylib from Homebrew's glib formula, which dylibbundler
# does not discover from the Python extension alone.
rm -rf "$RESOURCES/girepository-1.0"
cp -RL "$BREW_PREFIX/lib/girepository-1.0" "$RESOURCES/"
for item in "$BREW_PREFIX"/lib/libgirepository*.dylib; do
  [[ -e "$item" ]] && cp -L "$item" "$FRAMEWORKS/"
done
copy_typelib_libraries

# gtk-mac-integration's GIR embeds a Cellar path. Rebuild its typelib with a
# bare library name so it loads from Contents/Frameworks on another Mac.
GIR="$BREW_PREFIX/share/gir-1.0/GtkosxApplication-1.0.gir"
if [[ -e "$GIR" ]]; then
  TMP_GIR_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gtkosx-gir.XXXXXX")"
  TMP_GIR="$TMP_GIR_DIR/GtkosxApplication-1.0.gir"
  sed 's|shared-library="[^"]*"|shared-library="libgtkmacintegration-gtk3.4.dylib"|' \
    "$GIR" > "$TMP_GIR"
  "$BREW_PREFIX/bin/g-ir-compiler" \
    --output="$RESOURCES/girepository-1.0/GtkosxApplication-1.0.typelib" \
    "$TMP_GIR"
  rm -rf "$TMP_GIR_DIR"
fi

# GSettings schemas.
rm -rf "$RESOURCES/glib-2.0/schemas"
cp -RL "$BREW_PREFIX/share/glib-2.0/schemas" "$RESOURCES/glib-2.0/"
"$BREW_PREFIX/bin/glib-compile-schemas" "$RESOURCES/glib-2.0/schemas"

# Icons and other XDG data.
rm -rf "$RESOURCES/share/icons"
cp -RL "$BREW_PREFIX/share/icons" "$RESOURCES/share/"

# GDK pixbuf loaders and a cache pointing at the bundled copies.
cp -RL "$BREW_PREFIX/lib/gdk-pixbuf-2.0/2.10.0/loaders/." \
  "$RESOURCES/gdk-pixbuf-loaders/"
sed \
  -e "s|$BREW_PREFIX/Cellar/gdk-pixbuf/[^/]*/lib/gdk-pixbuf-2.0/2.10.0/loaders|@executable_path/../Resources/gdk-pixbuf-loaders|g" \
  -e "s|$BREW_PREFIX/lib/gdk-pixbuf-2.0/2.10.0/loaders|@executable_path/../Resources/gdk-pixbuf-loaders|g" \
  "$BREW_PREFIX/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache" \
  > "$RESOURCES/gdk-pixbuf-loaders.cache"

# dylibbundler rewrites dependencies into Contents/Frameworks. Repeat the pass
# so libraries copied in one round have their own dependencies fixed in the
# next one. The main executable, Python extensions, pixbuf loaders, typelib
# libraries and all copied dylibs are included in every pass.
refresh_macho_files
bundle_pass
bundle_pass
bundle_pass

new_python="@executable_path/../Frameworks/Python.framework/Versions/$PY_VERSION/Python"

# dylibbundler adds an LC_RPATH on every pass. The main executable gets one
# per pass, and dyld aborts when it sees duplicate rpaths, so keep only one.
for file in "${macho_files[@]}"; do
  while IFS= read -r rpath; do
    [[ -n "$rpath" ]] || continue
    count="$(otool -l "$file" 2>/dev/null | awk -v rp="$rpath" '
      /LC_RPATH/ { getline; getline; if ($2 == rp) count++ }
      END { print count + 0 }
    ')"
    while (( count > 1 )); do
      install_name_tool -delete_rpath "$rpath" "$file"
      (( count-- ))
    done
  done < <(otool -l "$file" 2>/dev/null | awk '/LC_RPATH/{getline; getline; print $2}' | sort -u)
done

# Make every Python framework reference and ID point at the bundled copy.
for file in "${macho_files[@]}"; do
  python_id="$(otool -D "$file" 2>/dev/null | tail -1)"
  if [[ "$python_id" == *Python.framework/Versions/* ]]; then
    install_name_tool -id "$new_python" "$file"
  fi
  while IFS= read -r old_python; do
    install_name_tool -change "$old_python" "$new_python" "$file"
  done < <(otool -L "$file" 2>/dev/null | awk '/Python\.framework\/Versions\// {print $1}')
done

# Copied dylibs keep their Homebrew install names. Those are harmless at load
# time but still make the bundle depend on build-machine paths, so rewrite them
# along with @rpath references that can be satisfied from Contents/Frameworks.
for file in "${macho_files[@]}"; do
  ident="$(otool -D "$file" 2>/dev/null | tail -1)"
  if [[ "$ident" == "$BREW_PREFIX"/* || "$ident" == /opt/homebrew/* ]]; then
    install_name_tool -id "@executable_path/../Frameworks/${ident:t}" "$file"
  fi
  while IFS= read -r dep; do
    [[ "$dep" == @rpath/* ]] || continue
    base="${dep:t}"
    [[ -e "$FRAMEWORKS/$base" ]] || continue
    install_name_tool -change "$dep" "@executable_path/../Frameworks/$base" "$file"
  done < <(otool -L "$file" 2>/dev/null | awk 'NR > 1 {print $1}')
done

# Fail if any absolute build-machine path remains in a Mach-O load command.
absolute=0
for file in "${macho_files[@]}"; do
  while IFS= read -r dep; do
    [[ "$dep" == "$BREW_PREFIX"/* || "$dep" == /opt/homebrew/* ]] || continue
    echo "Absolute dependency remains: $dep (from ${file#$APP/})" >&2
    absolute=1
  done < <(otool -L "$file" 2>/dev/null | awk 'NR > 1 {print $1}')
  ident="$(otool -D "$file" 2>/dev/null | tail -1)"
  if [[ "$ident" == "$BREW_PREFIX"/* || "$ident" == /opt/homebrew/* ]]; then
    echo "Absolute install name remains: $ident (from ${file#$APP/})" >&2
    absolute=1
  fi
done
if (( absolute != 0 )); then
  exit 1
fi

# Fail the build if any bundled Mach-O still points at a missing file. This is
# what caused the first self-contained app to die while importing PyGObject.
missing=0
for file in "${macho_files[@]}"; do
  while IFS= read -r dep; do
    [[ "$dep" == @executable_path/* ]] || continue
    dep_path="${dep/@executable_path/$CONTENTS/MacOS}"
    if [[ ! -e "$dep_path" ]]; then
      echo "Missing bundled dependency: $dep (from ${file#$APP/})" >&2
      missing=1
    fi
  done < <(otool -L "$file" 2>/dev/null | awk 'NR > 1 {print $1}')
done
if (( missing != 0 )); then
  exit 1
fi

echo "Runtime bundled"
