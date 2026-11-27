#!/bin/zsh
set -euo pipefail

APP="${1:-$(cd "$(dirname "$0")" && pwd)/Deluge.app}"

if [[ ! -d "$APP" ]]; then
  echo "Usage: $0 /path/to/Deluge.app" >&2
  exit 1
fi

zsh "$(cd "$(dirname "$0")/.." && pwd)/sign-app.sh" "$APP"
echo "Re-signed $APP"
