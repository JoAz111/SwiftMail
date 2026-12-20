#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the build and run part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

MODE="${1:-run}"
APP_NAME="ZenMailNative"
BUNDLE_ID="app.zenmail.native"
DEVELOPMENT_SIGN_IDENTITY="${ZENMAIL_DEVELOPMENT_SIGN_IDENTITY:-ZenMail Local Development}"
DEVELOPMENT_SIGN_KEYCHAIN="${ZENMAIL_DEVELOPMENT_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/macos/.build/SwiftMail.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode-beta.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
fi

# Verification must leave a live mailbox, its signer and desktop focus alone.
case "$MODE" in
  --verify|verify)
    exec /bin/bash "$ROOT_DIR/macos/scripts/offscreen-goldens.sh"
    ;;
  run|--debug|debug|--logs|logs|--telemetry|telemetry) ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac

if ! xcrun metal --version >/dev/null 2>&1; then
  METAL_TOOLCHAIN_INFO="$(find "$HOME/Library/Developer/DVTDownloads/MetalToolchain/mounts" \
    -path '*/Metal.xctoolchain/ToolchainInfo.plist' -print -quit 2>/dev/null || true)"
  if [[ -n "$METAL_TOOLCHAIN_INFO" ]]; then
    export TOOLCHAINS="$(/usr/libexec/PlistBuddy -c 'Print :Identifier' "$METAL_TOOLCHAIN_INFO")"
  fi
fi

if ! security find-certificate -c "$DEVELOPMENT_SIGN_IDENTITY" \
  "$DEVELOPMENT_SIGN_KEYCHAIN" >/dev/null 2>&1; then
  echo "Missing stable SwiftMail development signing identity." >&2
  echo "Run: $ROOT_DIR/macos/scripts/setup-local-signing.sh" >&2
  exit 78
fi

pkill -x "$APP_NAME" >/dev/null 2>&1 || true

CONFIGURATION=debug \
  SWIFT_BUILD_SYSTEM=swift \
  SIGN_IDENTITY="$DEVELOPMENT_SIGN_IDENTITY" \
  SIGN_KEYCHAIN="$DEVELOPMENT_SIGN_KEYCHAIN" \
  "$ROOT_DIR/macos/scripts/package-app.sh"

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
esac
