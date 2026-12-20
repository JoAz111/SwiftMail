#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the package ui test app part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: package-ui-test-app.sh TARGET_APP BUNDLE_IDENTIFIER" >&2
  exit 64
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_APP="$1"
BUNDLE_IDENTIFIER="$2"
SOURCE_NAME="ZenMailNativeUITestProduct"
SOURCE_APP="$ROOT/.build/$SOURCE_NAME.app"

ZENMAIL_ENABLE_ONBOARDING_HARNESS=1 \
  CONFIGURATION=debug \
  APP_NAME="$SOURCE_NAME" \
  "$ROOT/scripts/package-app.sh"

rm -rf "$TARGET_APP"
/usr/bin/ditto "$SOURCE_APP" "$TARGET_APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_IDENTIFIER" \
  "$TARGET_APP/Contents/Info.plist"

# SwiftPM's executable carries an ad-hoc signature which packaging and the
# bundle-identifier rewrite invalidate. Xcode launches the copied application
# through Launch Services, so restore a valid local signature after every
# mutation even when the project itself has code signing disabled.
/usr/bin/codesign --force --deep --sign - --timestamp=none "$TARGET_APP"
/usr/bin/codesign --verify --deep --strict "$TARGET_APP"
