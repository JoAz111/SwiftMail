#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the setup local signing part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

IDENTITY_NAME="${ZENMAIL_DEVELOPMENT_SIGN_IDENTITY:-ZenMail Local Development}"
LOGIN_KEYCHAIN="${ZENMAIL_DEVELOPMENT_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
SIGNING_WORK_DIR="$(mktemp -d /private/tmp/zenmail-local-signing.XXXXXX)"
trap 'rm -rf "$SIGNING_WORK_DIR"' EXIT

if [[ ! -f "$LOGIN_KEYCHAIN" ]]; then
  echo "Login keychain does not exist: $LOGIN_KEYCHAIN" >&2
  exit 66
fi

verify_identity() {
  cp /usr/bin/true "$SIGNING_WORK_DIR/signing-probe"
  codesign --force --timestamp=none \
    --keychain "$LOGIN_KEYCHAIN" \
    --sign "$IDENTITY_NAME" \
    --identifier app.zenmail.native.signing-probe \
    "$SIGNING_WORK_DIR/signing-probe" >/dev/null
}

if security find-certificate -c "$IDENTITY_NAME" "$LOGIN_KEYCHAIN" >/dev/null 2>&1; then
  if verify_identity; then
    echo "$IDENTITY_NAME is already installed and usable."
    exit 0
  fi
  echo "A certificate named '$IDENTITY_NAME' exists but its private key is unavailable." >&2
  echo "Remove that certificate in Keychain Access, then run this script again." >&2
  exit 65
fi

IMPORT_PASSWORD="$(/usr/bin/openssl rand -hex 32)"
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes \
  -keyout "$SIGNING_WORK_DIR/key.pem" \
  -out "$SIGNING_WORK_DIR/cert.pem" \
  -subj "/CN=$IDENTITY_NAME/O=ZenMail Local Development" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
/usr/bin/openssl pkcs12 -export \
  -out "$SIGNING_WORK_DIR/identity.p12" \
  -inkey "$SIGNING_WORK_DIR/key.pem" \
  -in "$SIGNING_WORK_DIR/cert.pem" \
  -name "$IDENTITY_NAME" \
  -passout "pass:$IMPORT_PASSWORD"

# Restrict private-key use to Apple's code-signing tool. This is a local-only
# development identity; it is not a Developer ID certificate and is never used
# by the production notarization pipeline.
security import "$SIGNING_WORK_DIR/identity.p12" \
  -k "$LOGIN_KEYCHAIN" \
  -P "$IMPORT_PASSWORD" \
  -T /usr/bin/codesign

verify_identity
echo "Installed $IDENTITY_NAME for stable local ZenMail builds."
