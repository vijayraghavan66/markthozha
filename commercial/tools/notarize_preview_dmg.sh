#!/bin/bash
# Prepare and notarize a Developer ID signed Preview DMG. Never disables Gatekeeper.
set -euo pipefail
if [ "$#" -ne 2 ]; then
  echo "Usage: notarize_preview_dmg.sh /path/to/Thozha\ Preview.app /path/to/Thozha-Preview.dmg" >&2
  exit 2
fi
APP="$1"
DMG="$2"
IDENTITY="${THOZHA_SIGN_IDENTITY:-}"
PROFILE="${THOZHA_NOTARY_PROFILE:-}"
TOOLS="$(cd "$(dirname "$0")" && pwd)"
case "$IDENTITY" in
  "Developer ID Application:"*) ;;
  *) echo "Refusing notarization: THOZHA_SIGN_IDENTITY must name a Developer ID Application identity." >&2; exit 1 ;;
esac
if [ -z "$PROFILE" ]; then
  echo "Refusing notarization: set THOZHA_NOTARY_PROFILE to an existing notarytool Keychain profile name." >&2
  exit 1
fi
if [ ! -d "$APP" ] || [ -L "$APP" ] || [ ! -f "$DMG" ] || [ -L "$DMG" ]; then
  echo "Refusing notarization: app and DMG must be existing regular artifacts, not symlinks." >&2
  exit 1
fi
DETAIL="$(/usr/bin/codesign -dv --verbose=2 "$APP" 2>&1 || true)"
TEAM="$(printf '%s\n' "$DETAIL" | sed -n 's/^TeamIdentifier=//p' | head -1)"
AUTHORITY="$(printf '%s\n' "$DETAIL" | sed -n 's/^Authority=//p' | head -1)"
if [ -z "$TEAM" ] || [ "$TEAM" = "not set" ] || [ "$TEAM" = "unknown" ] ||
   [[ "$AUTHORITY" != Developer\ ID\ Application:* ]] || [ "$AUTHORITY" != "$IDENTITY" ]; then
  echo "Refusing notarization: the app is not signed by a verified Developer ID Application identity." >&2
  exit 1
fi
/usr/bin/codesign --verify --deep --strict "$APP"
APP_AUDIT="$(python3 "$TOOLS/audit_preview_bundle.py" "$APP")"
if ! python3 -c 'import json,sys; r=json.loads(sys.stdin.read()); sys.exit(0 if not r.get("failures") and r.get("checks", {}).get("team_identifier") not in ("not set", "unknown") else 1)' <<< "$APP_AUDIT"; then
  echo "Refusing notarization: the app bundle audit did not pass with a signing Team ID." >&2
  exit 1
fi
BASE="${DMG%.dmg}"
OUT="${BASE}-notarized.dmg"
if [ -e "$OUT" ]; then echo "Refusing to overwrite existing artifact: $OUT" >&2; exit 1; fi
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/thozha-notary-mount.XXXXXX")"
MOUNTED=0
RESULT=""
cleanup() {
  if [ "$MOUNTED" -eq 1 ]; then hdiutil detach "$MOUNT"; fi
  if [ -n "$RESULT" ]; then rm -f "$RESULT"; fi
  rmdir "$MOUNT" 2>/dev/null || true
}
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$DMG"
MOUNTED=1
PACKAGED_APP="$MOUNT/$(basename "$APP")"
PACKAGED_AUDIT="$(python3 "$TOOLS/audit_preview_bundle.py" "$PACKAGED_APP")"
if ! python3 -c 'import json,sys; r=json.loads(sys.stdin.read()); sys.exit(0 if not r.get("failures") else 1)' <<< "$PACKAGED_AUDIT"; then
  echo "Refusing notarization: the mounted DMG bundle failed audit." >&2
  exit 1
fi
APP_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["main_sha256"])' <<< "$APP_AUDIT")"
DMG_APP_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["main_sha256"])' <<< "$PACKAGED_AUDIT")"
APP_POINTER_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["pointer_sha256"])' <<< "$APP_AUDIT")"
DMG_POINTER_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["pointer_sha256"])' <<< "$PACKAGED_AUDIT")"
APP_BUILD="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["checkpoint"])' <<< "$APP_AUDIT")"
DMG_BUILD="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["checks"]["checkpoint"])' <<< "$PACKAGED_AUDIT")"
if [ "$APP_HASH" != "$DMG_APP_HASH" ] || [ "$APP_POINTER_HASH" != "$DMG_POINTER_HASH" ] || [ "$APP_BUILD" != "$DMG_BUILD" ]; then
  echo "Refusing notarization: the app argument does not match the app inside the DMG." >&2
  exit 1
fi
hdiutil detach "$MOUNT"
MOUNTED=0
cp "$DMG" "$OUT"
RESULT="$(mktemp "${TMPDIR:-/tmp}/thozha-notary-result.XXXXXX.json")"
if ! xcrun notarytool submit "$OUT" --keychain-profile "$PROFILE" --wait --output-format json > "$RESULT"; then
  echo "Notarization submission failed; original DMG was preserved." >&2
  exit 1
fi
STATUS="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status", ""))' "$RESULT")"
if [ "$STATUS" != "Accepted" ]; then
  echo "Notarization did not return Accepted (status: ${STATUS:-missing}); DMG was not stapled." >&2
  exit 1
fi
xcrun stapler staple "$OUT"
xcrun stapler validate "$OUT"
spctl --assess --type open --context context:primary-signature --verbose=4 "$OUT"
shasum -a 256 "$OUT"
printf 'Notarized artifact: %s\nTeam ID: %s\n' "$OUT" "$TEAM"
