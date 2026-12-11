#!/usr/bin/env bash
# Install / update Thozha.app in ~/Applications (Finder, Spotlight, Dock).
#   ./tools/install_thozha_app.sh            build + install (+ restart if running)
#   ./tools/install_thozha_app.sh --no-open  do not launch afterwards
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="${THOZHA_INSTALL_DIR:-$HOME/Applications}"
DEST="$DEST_DIR/Thozha.app"
mkdir -p "$DEST_DIR"

was_running=0
if pgrep -f "Thozha.app/Contents/MacOS/Thozha|Thozha 4.0.app/Contents/MacOS/Thozha4|Thozha-3.0/main.py" >/dev/null; then
  was_running=1
  osascript -e 'tell application id "com.vijay.thozha3" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    pgrep -f "Thozha.app/Contents/MacOS/Thozha|Thozha-3.0/main.py" >/dev/null || break; sleep 0.5
  done
  pkill -f "Thozha.app/Contents/MacOS/Thozha|Thozha 4.0.app/Contents/MacOS/Thozha4|Thozha-3.0/main.py" 2>/dev/null || true
fi

STAGE="$(mktemp -d)/Thozha.app"
THOZHA_APP_BUNDLE="$STAGE" THOZHA_PROJECT_PATH="$PROJECT_DIR" "$PROJECT_DIR/tools/build_macos_app.sh"
rm -rf "$DEST"
ditto "$STAGE" "$DEST"
codesign --verify --deep --strict "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" || true
# The old in-repo bundle shares the bundle id; unregister it so Spotlight/Dock resolve to the installed app.
for old in "$PROJECT_DIR/Thozha 4.0.app" "$PROJECT_DIR/Thozha.app"; do
  [[ -d "$old" ]] && /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$old" 2>/dev/null || true
done
mdimport "$DEST" 2>/dev/null || true
echo "Installed: $DEST"
if [[ "${1:-}" != "--no-open" ]]; then open "$DEST"; fi
