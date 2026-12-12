#!/usr/bin/env bash
# Build the signed Thozha.app launcher (embeds the project's Python runtime).
#   THOZHA_APP_BUNDLE   output bundle (default: <project>/Thozha.app)
#   THOZHA_PROJECT_PATH project recorded in Info.plist (default: this checkout)
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${THOZHA_APP_BUNDLE:-$PROJECT_DIR/Thozha.app}"
PROJECT_PATH="${THOZHA_PROJECT_PATH:-$PROJECT_DIR}"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"
SIGNING_IDENTITY="${THOZHA_CODESIGN_IDENTITY:-Thozha 3.0 Local Code Signing}"
LOGIN_KEYCHAIN="${THOZHA_LOGIN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
VERSION="$(cd "$PROJECT_DIR" && git describe --tags --always 2>/dev/null || echo dev)"

PY="$PROJECT_DIR/.venv/bin/python"
[[ -x "$PY" ]] || { echo "Missing $PY — create the venv first."; exit 2; }
PY_INC="$("$PY" -c 'import sysconfig;print(sysconfig.get_paths()["include"])')"
PY_LIBDIR="$("$PY" -c 'import sysconfig;print(sysconfig.get_config_var("LIBDIR"))')"
PY_VER="$("$PY" -c 'import sys;print(f"{sys.version_info[0]}.{sys.version_info[1]}")')"
PY_FRAMEWORK_LIB="$("$PY" -c 'import sysconfig,os;print(os.path.join(sysconfig.get_config_var("PYTHONFRAMEWORKPREFIX"),sysconfig.get_config_var("PYTHONFRAMEWORK")+".framework","Versions",sysconfig.get_config_var("VERSION"),"Python"))')"

[[ -f "$PY_FRAMEWORK_LIB" ]] || PY_FRAMEWORK_LIB="$PY_LIBDIR/libpython$PY_VER.dylib"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RES"
xcrun --sdk macosx clang -fobjc-arc -O2 -I"$PY_INC" "$PROJECT_DIR/macos/launcher.m" \
  -framework Foundation "$PY_FRAMEWORK_LIB" -o "$MACOS/Thozha"

[[ -f "$PROJECT_DIR/macos/Thozha.icns" ]] || "$PY" "$PROJECT_DIR/tools/make_icon.py" "$PROJECT_DIR/macos/Thozha.icns"
cp "$PROJECT_DIR/macos/Thozha.icns" "$RES/Thozha.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Thozha</string>
  <key>CFBundleIdentifier</key><string>com.vijay.thozha3</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Thozha</string>
  <key>CFBundleDisplayName</key><string>Thozha</string>
  <key>CFBundleIconFile</key><string>Thozha</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>5.0</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Thozha — maintained by Vijay Raghavan P. Includes third-party code (non-commercial licence, see LICENSE).</string>
  <key>ThozhaProjectPath</key><string>${PROJECT_PATH}</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Thozha uses the microphone for voice conversation while the assistant is open.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Thozha captures a screen image when you ask it to look at your screen.</string>
  <key>NSCameraUsageDescription</key>
  <string>Thozha uses the camera only when you ask it to look through it.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Thozha controls apps such as your browser when you ask it to.</string>
</dict>
</plist>
PLIST
chmod 0755 "$MACOS/Thozha"

IDENTITY_HASH="$(security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null \
  | awk -v name="$SIGNING_IDENTITY" 'index($0, "\"" name "\"") { print $2; exit }')"
if [[ -z "$IDENTITY_HASH" ]]; then
  echo "Stable signing identity '$SIGNING_IDENTITY' missing. Run ./tools/setup_macos_signing_identity.sh"
  exit 3
fi
codesign --force --deep --sign "$IDENTITY_HASH" --identifier com.vijay.thozha3 "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
REQ="$(codesign -d -r- "$APP_BUNDLE" 2>&1)"
[[ "$REQ" == *'identifier "com.vijay.thozha3"'* && "$REQ" != *'designated => cdhash'* ]] || {
  echo "Signed bundle lacks the stable Thozha designated requirement."; exit 4; }
echo "Built signed Thozha.app ($VERSION): $APP_BUNDLE"
