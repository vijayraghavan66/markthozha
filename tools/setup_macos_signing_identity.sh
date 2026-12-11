#!/usr/bin/env bash
set -euo pipefail

# Create one self-signed *leaf* code-signing identity in the user's login
# Keychain. This does not create a CA/root or alter TCC.
IDENTITY_NAME="${THOZHA_CODESIGN_IDENTITY:-Thozha 3.0 Local Code Signing}"
LOGIN_KEYCHAIN="${THOZHA_LOGIN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This identity setup is macOS-only." >&2
  exit 1
fi
if [[ ! -f "$LOGIN_KEYCHAIN" ]]; then
  echo "Login Keychain not found: $LOGIN_KEYCHAIN" >&2
  exit 1
fi

existing="$(security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null \
  | awk -v name="$IDENTITY_NAME" 'index($0, "\"" name "\"") { print $2; exit }')"
if [[ -n "$existing" ]]; then
  echo "Thozha signing identity already exists in the login Keychain ($existing)."
  exit 0
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/thozha-signing.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
umask 077

openssl req -new -newkey rsa:3072 -x509 -sha256 -days 3650 -nodes \
  -subj "/CN=${IDENTITY_NAME}/O=Personal Thozha Application/" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=codeSigning" \
  -keyout "$tmp/key.pem" -out "$tmp/certificate.pem" >/dev/null 2>&1

# The random transfer password exists only in this process and is never
# printed, stored in the repository, or entered into shell history.
transfer_password="$(openssl rand -hex 32)"
openssl pkcs12 -export -legacy -name "$IDENTITY_NAME" -inkey "$tmp/key.pem" \
  -in "$tmp/certificate.pem" -out "$tmp/identity.p12" \
  -passout "pass:$transfer_password" >/dev/null 2>&1
rm -f "$tmp/key.pem"

security import "$tmp/identity.p12" -k "$LOGIN_KEYCHAIN" \
  -P "$transfer_password" -T /usr/bin/codesign >/dev/null
unset transfer_password

# Trust only this CA:FALSE leaf for Apple's code-signing policy, and
# only in the user's login Keychain. Never write to the System keychain or
# install a CA/root certificate.
security add-trusted-cert -p codeSign -k "$LOGIN_KEYCHAIN" "$tmp/certificate.pem" >/dev/null
rm -f "$tmp/certificate.pem"

identity_hash="$(security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null \
  | awk -v name="$IDENTITY_NAME" 'index($0, "\"" name "\"") { print $2; exit }')"
if [[ -z "$identity_hash" ]]; then
  echo "The identity was imported but macOS did not recognize it as a code-signing identity." >&2
  exit 2
fi
echo "Created the dedicated Thozha code-signing identity in the login Keychain ($identity_hash)."
echo "It is a CA:FALSE leaf certificate, trusted for code signing only in the login Keychain. No TCC or system-wide trust settings were changed."
