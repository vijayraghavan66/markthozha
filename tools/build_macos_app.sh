#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${THOZHA_APP_BUNDLE:-$PROJECT_DIR/Thozha 3.0.app}"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"

mkdir -p "$MACOS"
xcrun --sdk macosx clang -fobjc-arc "$PROJECT_DIR/macos/launcher.m" -framework Foundation \
  -o "$MACOS/Thozha3"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Thozha3</string>
  <key>CFBundleIdentifier</key><string>com.vijay.thozha3</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Thozha 3.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>3.0</string>
  <key>CFBundleVersion</key><string>3.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Thozha uses the microphone for voice conversation while the assistant is open.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Thozha captures a screen image only after you confirm sharing it with an AI service.</string>
</dict>
</plist>
PLIST

chmod 0755 "$MACOS/Thozha3"
chmod 0644 "$CONTENTS/Info.plist"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
echo "Built signed Thozha 3.0 launcher: $APP_BUNDLE"
