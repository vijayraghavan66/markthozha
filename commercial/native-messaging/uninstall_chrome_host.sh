#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MANIFEST_NAME="com.vijayraghavan.thozha.json"
TEMPLATE="$ROOT/com.vijayraghavan.thozha.json.template"

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "Usage: uninstall_chrome_host.sh <32-character Chrome extension ID> <absolute native-host executable> [native-host directory]" >&2
  exit 2
fi
EXTENSION_ID="$1"
HOST_PATH="$2"
DEST_DIR="${3:-$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts}"
MANIFEST="$DEST_DIR/$MANIFEST_NAME"

if [[ ! "$EXTENSION_ID" =~ ^[a-p]{32}$ ]]; then
  echo "Invalid Chrome extension ID; expected exactly 32 characters a-p." >&2
  exit 2
fi
case "$HOST_PATH" in /*) ;; *) echo "Native-host path must be absolute." >&2; exit 2 ;; esac
case "$DEST_DIR" in /*) ;; *) echo "Native-host directory must be absolute." >&2; exit 2 ;; esac
if [ -L "$DEST_DIR" ]; then
  echo "Refusing a symlink as the native-host directory." >&2
  exit 1
fi
if [[ ! "$HOST_PATH" =~ ^/[A-Za-z0-9_./\ -]+$ || ! "$DEST_DIR" =~ ^/[A-Za-z0-9_./\ -]+$ ]]; then
  echo "Host and destination paths may contain only letters, digits, spaces, dot, underscore, slash and hyphen." >&2
  exit 2
fi
if [ ! -f "$MANIFEST" ] || [ -L "$MANIFEST" ]; then
  echo "Expected regular Thozha host manifest not found: $MANIFEST" >&2
  exit 1
fi

EXPECTED="$(mktemp "${TMPDIR:-/tmp}/thozha-host-manifest.XXXXXX")"
trap 'rm -f "$EXPECTED"' EXIT HUP INT TERM
sed -e "s|__ABSOLUTE_PATH_TO_THOZHA_NATIVE_HOST__|$HOST_PATH|g" \
    -e "s|__EXTENSION_ID__|$EXTENSION_ID|g" "$TEMPLATE" > "$EXPECTED"
if ! cmp -s "$EXPECTED" "$MANIFEST"; then
  echo "Manifest does not exactly match this extension ID and host path; refusing removal." >&2
  exit 1
fi
rm "$MANIFEST"
echo "Removed Thozha host manifest: $MANIFEST"
