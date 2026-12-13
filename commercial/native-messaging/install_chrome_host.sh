#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MANIFEST_NAME="com.vijayraghavan.thozha.json"
TEMPLATE="$ROOT/com.vijayraghavan.thozha.json.template"

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "Usage: install_chrome_host.sh <32-character Chrome extension ID> <absolute native-host executable> [native-host directory]" >&2
  exit 2
fi
EXTENSION_ID="$1"
HOST_PATH="$2"
DEST_DIR="${3:-$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts}"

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
if [ ! -f "$HOST_PATH" ] || [ ! -x "$HOST_PATH" ]; then
  echo "Native host must be an existing executable file: $HOST_PATH" >&2
  exit 1
fi
if [ -L "$HOST_PATH" ]; then
  echo "Refusing a symlink as the native host executable." >&2
  exit 1
fi
if [ -e "$DEST_DIR/$MANIFEST_NAME" ]; then
  echo "Refusing to overwrite existing host manifest: $DEST_DIR/$MANIFEST_NAME" >&2
  exit 1
fi

NEW_DIR=0
if [ ! -d "$DEST_DIR" ]; then
  mkdir -p "$DEST_DIR"
  NEW_DIR=1
fi
if [ "$NEW_DIR" -eq 1 ]; then chmod 700 "$DEST_DIR"; fi
TEMP="$(mktemp "$DEST_DIR/.${MANIFEST_NAME}.XXXXXX")"
trap 'rm -f "$TEMP"' EXIT HUP INT TERM
sed -e "s|__ABSOLUTE_PATH_TO_THOZHA_NATIVE_HOST__|$HOST_PATH|g" \
    -e "s|__EXTENSION_ID__|$EXTENSION_ID|g" "$TEMPLATE" > "$TEMP"
if grep -Eq '__ABSOLUTE_PATH_TO_THOZHA_NATIVE_HOST__|__EXTENSION_ID__' "$TEMP"; then
  echo "Native-host template substitution failed." >&2
  exit 1
fi
chmod 600 "$TEMP"
if ! ln "$TEMP" "$DEST_DIR/$MANIFEST_NAME"; then
  echo "Manifest appeared during installation; refusing to overwrite it." >&2
  exit 1
fi
rm "$TEMP"
trap - EXIT HUP INT TERM
echo "Installed user-scoped Chrome native-host manifest: $DEST_DIR/$MANIFEST_NAME"
