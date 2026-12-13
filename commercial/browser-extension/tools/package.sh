#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$#" -ne 1 ]; then
  echo "Usage: package.sh /absolute/path/to/new-extension.zip" >&2
  exit 2
fi
DEST="$1"
case "$DEST" in /*) ;; *) echo "Destination must be an absolute path" >&2; exit 2 ;; esac
if [ -e "$DEST" ]; then echo "Refusing to overwrite: $DEST" >&2; exit 1; fi
cd "$ROOT"
npm test
npm run validate
for file in src/service-worker.js src/content.js popup/popup.js; do node --check "$file"; done
mkdir -p "$(dirname "$DEST")"
zip -X -r "$DEST" manifest.json src popup README.md >/dev/null
shasum -a 256 "$DEST"
