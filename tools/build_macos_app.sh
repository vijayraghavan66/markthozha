#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${THOZHA_APP_BUNDLE:-$PROJECT_DIR/Thozha 4.0.app}"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
SIGNING_IDENTITY="${THOZHA_CODESIGN_IDENTITY:-Thozha 3.0 Local Code Signing}"
LOGIN_KEYCHAIN="${THOZHA_LOGIN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

mkdir -p "$MACOS"
xcrun --sdk macosx clang -fobjc-arc "$PROJECT_DIR/macos/launcher.m" -framework Foundation \
  -o "$MACOS/Thozha4"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Thozha4</string>
  <key>CFBundleIdentifier</key><string>com.vijay.thozha3</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Thozha 4.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>4.0</string>
  <key>CFBundleVersion</key><string>4.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Thozha uses the microphone for voice conversation while the assistant is open.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Thozha captures a screen image only after you confirm sharing it with an AI service.</string>
</dict>
</plist>
PLIST

chmod 0755 "$MACOS/Thozha4"
chmod 0644 "$CONTENTS/Info.plist"

IDENTITY_HASH="$(security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null \
  | awk -v name="$SIGNING_IDENTITY" 'index($0, "\"" name "\"") { print $2; exit }')"
if [[ -z "$IDENTITY_HASH" ]]; then
  if [[ "${THOZHA_ALLOW_ADHOC_SIGNING:-0}" == "1" ]]; then
    echo "⚠️  Building with an ad-hoc signature; macOS privacy grants may not survive a rebuild."
    codesign --force --deep --sign - --identifier com.vijay.thozha3 "$APP_BUNDLE"
  else
    echo "A stable Thozha code-signing identity is missing from $LOGIN_KEYCHAIN."
    echo "Create it with: ./tools/setup_macos_signing_identity.sh"
    echo "Ad-hoc signing is available only with THOZHA_ALLOW_ADHOC_SIGNING=1."
    exit 3
  fi
else
  codesign --force --deep --sign "$IDENTITY_HASH" --identifier com.vijay.thozha3 "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"
REQUIREMENTS="$(codesign -d -r- "$APP_BUNDLE" 2>&1)"
if [[ -z "$IDENTITY_HASH" ]]; then
  [[ "$REQUIREMENTS" == *'identifier "com.vijay.thozha3"'* ]] || {
    echo "The ad-hoc bundle identifier is not correct."
    exit 4
  }
else
  [[ "$REQUIREMENTS" == *'identifier "com.vijay.thozha3"'* && "$REQUIREMENTS" != *'designated => cdhash'* ]] || {
    echo "The signed bundle does not have a stable Thozha designated requirement."
    exit 4
  }
fi
echo "Built signed Thozha 4.0 launcher: $APP_BUNDLE"
