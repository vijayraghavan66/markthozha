#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
if [ "$#" -ne 3 ]; then
  echo "Usage: uninstall_dia_host.sh <32-character extension ID> <absolute native-host executable> <verified Dia native-host directory>" >&2
  exit 2
fi
DEST_DIR="$3"
case "$DEST_DIR" in /*) ;; *) echo "Dia host directory must be an explicit absolute path." >&2; exit 2 ;; esac
"$ROOT/uninstall_chrome_host.sh" "$1" "$2" "$DEST_DIR"
