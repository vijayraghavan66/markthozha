#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
if [ "$#" -ne 3 ]; then
  echo "Usage: install_dia_host.sh <32-character extension ID> <absolute native-host executable> <verified Dia native-host directory>" >&2
  echo "Dia's macOS host directory is not documented by Thozha; never guess it or use Chrome's directory by default." >&2
  exit 2
fi
DEST_DIR="$3"
case "$DEST_DIR" in /*) ;; *) echo "Dia host directory must be an explicit absolute path." >&2; exit 2 ;; esac
"$ROOT/install_chrome_host.sh" "$1" "$2" "$DEST_DIR"
echo "Dia host manifest installed at the explicitly supplied directory. Dia runtime compatibility is not established by registration alone."
