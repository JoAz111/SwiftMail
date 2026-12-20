#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the release artifact part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=release-lib.sh
source "$ROOT/scripts/release-lib.sh"

VERSION="${1:-}"
OUTPUT_DIR="${2:-$ROOT/.build/releases}"
BUILD_VERSION="${BUILD_VERSION:-$VERSION}"

if [[ -z "$VERSION" ]]; then
  echo "Usage: $0 VERSION [OUTPUT_DIR]" >&2
  exit 64
fi

if [[ ! "$VERSION" =~ ^[0-9]+([.][0-9]+){0,2}$ ]]; then
  echo "VERSION must contain one to three dot-separated integers" >&2
  exit 64
fi
if [[ ! "$BUILD_VERSION" =~ ^[0-9]+([.][0-9]+){0,2}$ ]]; then
  echo "BUILD_VERSION must contain one to three dot-separated integers" >&2
  exit 64
fi

verify_release_bundle_version() {
  local app_path="$1"
  local plist="$app_path/Contents/Info.plist"
  local embedded_marketing embedded_build
  embedded_marketing="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
  embedded_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
  if [[ "$embedded_marketing" != "$VERSION" || "$embedded_build" != "$BUILD_VERSION" ]]; then
    echo "Packaged version mismatch: expected $VERSION ($BUILD_VERSION), got $embedded_marketing ($embedded_build)" >&2
    exit 65
  fi
}

require_release_value DEVELOPER_ID_APP
require_release_value DEVELOPER_ID_PROVISIONING_PROFILE
if [[ -z "${NOTARYTOOL_PROFILE:-}" ]]; then
  require_release_value APPLE_API_KEY_PATH
  require_release_value APPLE_API_KEY_ID
  require_release_value APPLE_API_ISSUER_ID
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

SWIFT_SCRATCH_PATH="$WORK_DIR/swift-build" \
  CONFIGURATION=release SIGN_IDENTITY= MARKETING_VERSION="$VERSION" BUILD_VERSION="$BUILD_VERSION" \
  "$ROOT/scripts/package-app.sh"
APP_PATH="$ROOT/.build/SwiftMail.app"

verify_release_bundle_version "$APP_PATH"
sign_app_bundle "$APP_PATH" "$ROOT/ZenMailNative.entitlements"
notarize_and_staple_app "$APP_PATH" "$WORK_DIR"
verify_release_app_launch "$APP_PATH"
DMG_PATH="$(create_release_dmg "$APP_PATH" "$VERSION" "$OUTPUT_DIR" "$WORK_DIR")"
notarize_staple_and_verify_dmg "$DMG_PATH"
verify_release_dmg_app_launch "$DMG_PATH" "$WORK_DIR"

printf '%s\n' "$DMG_PATH"
