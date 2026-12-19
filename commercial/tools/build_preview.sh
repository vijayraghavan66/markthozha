#!/bin/bash
# Builds the Beta 3 app bundle. The visible app name is Thozha; the executable
# and bundle identifier retain their Preview-compatible internal names.
# Isolation: bundle id com.vijayraghavan.thozha.preview, data in
# ~/Library/Application Support/Thozha Preview, Keychain service <bundle id>.credentials.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="$HERE/app"
OUT="$HERE/build"
DEST="${THOZHA_PREVIEW_DEST:-$HOME/Applications}"
IDENTITY="${THOZHA_SIGN_IDENTITY:-Thozha 3.0 Local Code Signing}"
VERSION="0.1.0"
BUILD="$(git -C "$HERE" rev-parse --short HEAD)"
SANDBOX_KEYS="${THOZHA_LICENSE_KEYS:-$HOME/.thozha-vendor/sandbox}"
SIGN_TIMESTAMP=(--timestamp=none)
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then SIGN_TIMESTAMP=(--timestamp); fi
# The current bundle and verification paths only support sandbox licensing.
# Refuse to mislabel a sandbox-key build as a commercial release.
if [ "${THOZHA_EDITION:-preview}" = "commercial" ]; then
  echo "Commercial builds are blocked until production licensing and signing are configured." >&2
  exit 1
fi
BUILD_ONLY=0
MAKE_DMG=0
for arg in "$@"; do
  case "$arg" in
    --build-only) BUILD_ONLY=1 ;;
    --dmg) MAKE_DMG=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done
# The embedded checkpoint must not imply the built tracked sources match HEAD.
if [ -n "$(git -C "$HERE" status --porcelain --untracked-files=no)" ]; then
  BUILD="$BUILD-dirty"
fi
if [ "$BUILD_ONLY" = 1 ]; then
  # Never replace a previous bundle or create persistent vendor keys in this mode.
  if [ ! -f "$SANDBOX_KEYS/sandbox.pub" ]; then
    echo "Build-only requires an existing sandbox public key: $SANDBOX_KEYS/sandbox.pub" >&2
    exit 1
  fi
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/thozha-preview-build.XXXXXX")"
fi
APP="$OUT/Thozha.app"
ICON="$(cd "$HERE/.." && pwd)/macos/Thozha.icns"
if [ ! -f "$ICON" ] || [ -L "$ICON" ]; then
  echo "Official Thozha Dock icon is missing or unsafe: $ICON" >&2
  exit 1
fi

if [ "$BUILD_ONLY" = 1 ]; then
  python3 "$HERE/tools/provenance_check.py" --no-write
else
  python3 "$HERE/tools/provenance_check.py"
fi
# Cross-platform shared core (Rust) is statically linked into the app.
bash "$HERE/tools/build_core.sh"
(cd "$APP_SRC" && swift build -c release --arch arm64)
BIN="$APP_SRC/.build/arm64-apple-macosx/release"

rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ThozhaPreview" "$APP/Contents/MacOS/Thozha Preview"
strip -S "$APP/Contents/MacOS/Thozha Preview"
cp "$ICON" "$APP/Contents/Resources/Thozha.icns"
# The pointer package compiles symlinked ThozhaCore sources; SwiftPM caches the
# file list, so adding/removing core files leaves a stale build. Fingerprint the
# resolved source set and drop only the pointer cache when it changes.
POINTER_FP="$(cd "$HERE/pointer" && find -L Sources -name '*.swift' | LC_ALL=C sort | shasum -a 256 | cut -d' ' -f1)"
if [[ "$(cat "$HERE/pointer/.build/.source-fingerprint" 2>/dev/null)" != "$POINTER_FP" ]]; then
  rm -rf "$HERE/pointer/.build"
fi
(cd "$HERE/pointer" && swift build -c release --arch arm64)
echo "$POINTER_FP" > "$HERE/pointer/.build/.source-fingerprint"
mkdir -p "$APP/Contents/Helpers"
cp "$HERE/pointer/.build/arm64-apple-macosx/release/ThozhaPointer" "$APP/Contents/Helpers/ThozhaPointer"
strip -S "$APP/Contents/Helpers/ThozhaPointer"
codesign --force --options runtime "${SIGN_TIMESTAMP[@]}" -s "$IDENTITY" "$APP/Contents/Helpers/ThozhaPointer"
if [ ! -f "$SANDBOX_KEYS/sandbox.pub" ]; then "$BIN/thozha-license" keygen "$SANDBOX_KEYS" >/dev/null; fi
cp "$SANDBOX_KEYS/sandbox.pub" "$APP/Contents/Resources/license.pub"   # public key only
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.vijayraghavan.thozha.preview</string>
  <key>CFBundleName</key><string>Thozha</string>
  <key>CFBundleDisplayName</key><string>Thozha</string>
  <key>CFBundleExecutable</key><string>Thozha Preview</string>
  <key>CFBundleIconFile</key><string>Thozha</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© Vijay Raghavan P. Preview build — not for sale.</string>
  <key>NSMicrophoneUsageDescription</key><string>Thozha listens only while voice is on, to talk with you.</string>
  <key>NSAppleEventsUsageDescription</key><string>Thozha controls apps such as your browser only when you ask it to.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Thozha transcribes meetings on this Mac only, after you confirm everyone has been told.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Thozha reads your calendar to name meetings and list attendees. It never changes your events.</string>
  <key>ThozhaEdition</key><string>${THOZHA_EDITION:-preview}</string>
</dict></plist>
PLIST
ENT="$OUT/preview.entitlements"
cat > "$ENT" <<ENTS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.device.audio-input</key><true/>
  <key>com.apple.security.automation.apple-events</key><true/>
</dict></plist>
ENTS
codesign --force --options runtime "${SIGN_TIMESTAMP[@]}" --entitlements "$ENT" -s "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
# Development credential files must never be packaged (bundle or DMG).
if find "$APP" -iname '*credentials*.json' | grep -q .; then
  echo "Refusing to package: development credential file found in bundle." >&2; exit 1
fi

if [ "$MAKE_DMG" = 1 ]; then
  command -v dmgbuild >/dev/null || { echo "Install pinned DMG tooling: python3 -m pip install -r $HERE/tools/dmg-requirements.txt" >&2; exit 1; }
  DMG="$OUT/Thozha-Beta3-$BUILD.dmg"
  THOZHA_DMG_APP_PATH="$APP" THOZHA_DMG_BACKGROUND="$HERE/installer/background.png" \
    dmgbuild -s "$HERE/tools/dmgbuild_settings.py" "THOZHA BETA 3" "$DMG"
  hdiutil verify "$DMG"
  shasum -a 256 "$DMG" > "$DMG.sha256"
  echo "DMG: $DMG"
fi
if [ "$BUILD_ONLY" = 1 ]; then
  echo "Built without installing: $APP ($VERSION/$BUILD)"
  exit 0
fi
mkdir -p "$DEST"; rm -rf "$DEST/Thozha Preview.app"; cp -R "$APP" "$DEST/Thozha Preview.app"
echo "Installed: $DEST/Thozha Preview.app ($VERSION/$BUILD; Finder name Thozha)"
