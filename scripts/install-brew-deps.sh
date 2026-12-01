#!/bin/zsh
set -euo pipefail

ARCH_NAME="${1:-$(uname -m)}"
# Last homebrew/core commit before Homebrew stopped publishing new Intel
# macOS bottles. Those bottles are still on the CDN and pour on Sequoia.
INTEL_CORE_REF="${INTEL_CORE_REF:-a266bdb1c14eb67d7d91ec78d3d458467faf377a}"

export HOMEBREW_NO_AUTO_UPDATE=1

if [[ "$ARCH_NAME" == "x86_64" ]]; then
  export HOMEBREW_NO_INSTALL_FROM_API=1

  core_dir="$(brew --repository)/Library/Taps/homebrew/homebrew-core"
  mkdir -p "$(dirname "$core_dir")"
  if [[ ! -d "$core_dir/.git" ]]; then
    git clone --filter=blob:none --no-checkout https://github.com/Homebrew/homebrew-core.git "$core_dir"
  fi
  git -C "$core_dir" fetch --depth 1 origin "$INTEL_CORE_REF"
  git -C "$core_dir" checkout --force "$INTEL_CORE_REF"
  echo "Pinned homebrew/core to $INTEL_CORE_REF for Intel bottles"

  brew install python@3.14 pygobject3 gtk+3 gtk-mac-integration \
    libtorrent-rasterbar adwaita-icon-theme gettext dylibbundler
else
  brew install python@3.15 pygobject3 gtk+3 gtk-mac-integration \
    libtorrent-rasterbar adwaita-icon-theme gettext dylibbundler
fi

echo "$(brew --prefix)/bin" >> "$GITHUB_PATH"
