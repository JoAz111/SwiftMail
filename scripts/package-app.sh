#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-release}"
APP_NAME="${APP_NAME:-SwiftMail}"
APP_PATH="$ROOT/.build/${APP_NAME}.app"
case "$CONFIGURATION" in
  debug) XCODE_CONFIGURATION="Debug" ;;
  release) XCODE_CONFIGURATION="Release" ;;
  *)
    echo "CONFIGURATION must be debug or release" >&2
    exit 64
    ;;
esac
ICON_NAME="AppIcon"
ICON_SOURCE="$ROOT/Packaging/$ICON_NAME.icon"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
BUILD_VERSION="${BUILD_VERSION:-}"
# A personal build can reuse its own Google OAuth registration. Read the ID
# as data, never as shell commands. Preview builds also work without one.
GOOGLE_CLIENT_ID="${SWIFTMAIL_CLIENT_ID:-${SWIFTMAIL_DEV_CLIENT_ID:-}}"
if [[ "${SWIFTMAIL_BUILD_WINDOW_SAMPLE:-}" == 1 ]]; then
  [[ "$APP_NAME" = SwiftMail-Measure && -z "$SIGN_IDENTITY" ]] || exit 64
  GOOGLE_CLIENT_ID=""
elif [[ "$CONFIGURATION" == release ]]; then
  # Public builds must never inherit an OAuth project from this machine.
  GOOGLE_CLIENT_ID=""
elif [[ -z "$GOOGLE_CLIENT_ID" && -f "$ROOT/.google-client-id" ]]; then
  GOOGLE_CLIENT_ID="$(cat "$ROOT/.google-client-id")"
fi
if [[ -n "$GOOGLE_CLIENT_ID" && ! "$GOOGLE_CLIENT_ID" =~ ^[A-Za-z0-9-]+\.apps\.googleusercontent\.com$ ]]; then
  echo "Expected a Google OAuth client ID ending in .apps.googleusercontent.com" >&2
  exit 64
fi
SWIFT_BUILD_SYSTEM="${SWIFT_BUILD_SYSTEM:-swift}"
SWIFT_TOOLCHAIN_ARGS=()
SWIFT_SCRATCH_PATH="${SWIFT_SCRATCH_PATH:-}"
SWIFT_SCRATCH_ARGS=()
if [[ "${SWIFTMAIL_DISTRIBUTION:-}" == 1 ]]; then
  [[ "$CONFIGURATION" == release && "$SWIFT_BUILD_SYSTEM" == swift && "${SWIFTMAIL_BUILD_WINDOW_SAMPLE:-}" != 1 ]] || exit 64
  SWIFT_SCRATCH_ARGS+=(--traits SwiftMailUpdates)
fi
RESOURCE_BUNDLE_ALLOWLIST="$ROOT/scripts/release/production-resource-bundles.txt"

if [[ -n "$SWIFT_SCRATCH_PATH" ]]; then
  if [[ "$SWIFT_BUILD_SYSTEM" != "swift" ]]; then
    echo "SWIFT_SCRATCH_PATH is supported only by the Swift build system" >&2
    exit 64
  fi
  SWIFT_SCRATCH_ARGS+=(--scratch-path "$SWIFT_SCRATCH_PATH")
fi

# Xcode 27 ships Metal as a separately downloaded toolchain. SwiftPM invokes
# the compiler directly, so select the installed component automatically when
# the caller has not already chosen a toolchain.
if [[ -z "${TOOLCHAINS:-}" ]]; then
  METAL_COMPONENT_JSON="$(xcodebuild -showComponent MetalToolchain -json 2>/dev/null || true)"
  if [[ -n "$METAL_COMPONENT_JSON" ]]; then
    METAL_TOOLCHAIN_ID="$(printf '%s' "$METAL_COMPONENT_JSON" \
      | plutil -extract toolchainIdentifier raw -o - - 2>/dev/null || true)"
    METAL_TOOLCHAIN_ROOT="$(printf '%s' "$METAL_COMPONENT_JSON" \
      | plutil -extract toolchainSearchPath raw -o - - 2>/dev/null || true)"
    if [[ -d "$METAL_TOOLCHAIN_ROOT/Metal.xctoolchain" ]]; then
      SWIFT_TOOLCHAIN_ARGS+=(--toolchain "$METAL_TOOLCHAIN_ROOT/Metal.xctoolchain")
    elif [[ -n "$METAL_TOOLCHAIN_ID" ]]; then
      # Older SwiftPM releases accept the identifier through xcrun but do not
      # expose a toolchain path argument.
      export TOOLCHAINS="$METAL_TOOLCHAIN_ID"
    fi
  fi
fi

case "$SWIFT_BUILD_SYSTEM" in
  xcode) BUILD_DIR="$ROOT/.build/apple/Products/$XCODE_CONFIGURATION" ;;
  swift) BUILD_DIR="" ;;
  *)
    echo "SWIFT_BUILD_SYSTEM must be xcode or swift" >&2
    exit 64
    ;;
esac

cd "$ROOT"
# The current SwiftPM backend emits the app-aware resource accessor and honors
# the standalone Metal toolchain. The deprecated Xcode backend remains an
# explicit compatibility option for older release machines.
case "$SWIFT_BUILD_SYSTEM" in
  xcode)
    swift build ${SWIFT_TOOLCHAIN_ARGS[@]+"${SWIFT_TOOLCHAIN_ARGS[@]}"} --build-system xcode \
      -c "$CONFIGURATION" --arch arm64 --product SwiftMail
    ;;
  swift)
    swift build ${SWIFT_TOOLCHAIN_ARGS[@]+"${SWIFT_TOOLCHAIN_ARGS[@]}"} \
      ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
      -c "$CONFIGURATION" --arch arm64 --product SwiftMail
    BUILD_DIR="$(swift build ${SWIFT_TOOLCHAIN_ARGS[@]+"${SWIFT_TOOLCHAIN_ARGS[@]}"} \
      ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
      -c "$CONFIGURATION" --arch arm64 --product SwiftMail --show-bin-path)"
    ;;
esac
EXECUTABLE="$BUILD_DIR/SwiftMail"
if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Built executable does not exist: $EXECUTABLE" >&2
  exit 65
fi

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources" \
  "$APP_PATH/Contents/Frameworks"
cp "$ROOT/Packaging/Info.plist" "$APP_PATH/Contents/Info.plist"
if [[ -n "$GOOGLE_CLIENT_ID" ]]; then
  callback_scheme="com.googleusercontent.apps.${GOOGLE_CLIENT_ID%.apps.googleusercontent.com}"
  plutil -insert CFBundleURLTypes.1 -xml "<dict><key>CFBundleURLName</key><string>app.swiftmail.mac.oauth</string><key>CFBundleURLSchemes</key><array><string>$callback_scheme</string></array></dict>" "$APP_PATH/Contents/Info.plist"
else
  echo "No bundled Google client ID. Enter each ID at sign-in or in Settings." >&2
fi
if [[ -n "$MARKETING_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING_VERSION" \
    "$APP_PATH/Contents/Info.plist"
fi
if [[ -n "$BUILD_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_VERSION" \
    "$APP_PATH/Contents/Info.plist"
fi
cp "$EXECUTABLE" "$APP_PATH/Contents/MacOS/SwiftMail"
# Release binaries ship without local symbols (over half the unstripped
# size); the matching dSYM stays beside the app for crash symbolication.
if [[ "$CONFIGURATION" == "release" ]]; then
  DSYM_PATH="$ROOT/.build/${APP_NAME}.app.dSYM"
  "$ROOT/scripts/release/strip-release-executable.sh" "$APP_PATH/Contents/MacOS/SwiftMail" "$DSYM_PATH"
fi

if [[ ! -s "$RESOURCE_BUNDLE_ALLOWLIST" ]]; then
  echo "Production resource bundle allowlist is missing or empty: $RESOURCE_BUNDLE_ALLOWLIST" >&2
  exit 66
fi
while IFS= read -r bundle_name || [[ -n "$bundle_name" ]]; do
  [[ -z "$bundle_name" || "$bundle_name" == \#* ]] && continue
  if [[ "$bundle_name" != *.bundle || "$bundle_name" == *"/"* ]]; then
    echo "Invalid production resource bundle name: $bundle_name" >&2
    exit 65
  fi
  source_bundle="$BUILD_DIR/$bundle_name"
  if [[ ! -d "$source_bundle" ]]; then
    echo "Required production resource bundle is missing: $source_bundle" >&2
    exit 66
  fi
  cp -R "$source_bundle" "$APP_PATH/Contents/Resources/"
done < "$RESOURCE_BUNDLE_ALLOWLIST"
# Compile the Icon Composer source into the adaptive Assets.car used by macOS
# 26 appearances and the ICNS fallback generated by Xcode for older icon
# consumers. Both outputs must come from the same reviewed source.
ICON_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/SwiftMailIcon.XXXXXX")"
ICON_PARTIAL_PLIST="$ICON_WORK_DIR/partial-info.plist"
xcrun actool \
  --compile "$APP_PATH/Contents/Resources" \
  --platform macosx \
  --minimum-deployment-target 26.0 \
  --app-icon "$ICON_NAME" \
  --output-partial-info-plist "$ICON_PARTIAL_PLIST" \
  "$ICON_SOURCE"
for icon_key in CFBundleIconFile CFBundleIconName; do
  icon_value="$(plutil -extract "$icon_key" raw -o - "$ICON_PARTIAL_PLIST")"
  /usr/libexec/PlistBuddy -c "Set :$icon_key $icon_value" \
    "$APP_PATH/Contents/Info.plist"
done
rm -rf "$ICON_WORK_DIR"
cp "$ROOT/LICENSE" "$APP_PATH/Contents/Resources/LICENSE"
if [[ "${SWIFTMAIL_DISTRIBUTION:-}" == 1 ]]; then
  source "$ROOT/scripts/release/updates.sh"
  artifact="$(sparkle_artifact "${SWIFT_SCRATCH_PATH:-$ROOT/.build}")"
  embed_updater "$APP_PATH" "$artifact"
fi
find "$APP_PATH/Contents/Resources" -type f ! -perm -111 -exec chmod 0644 {} +
if [[ "$CONFIGURATION" == "release" ]]; then
  "$ROOT/scripts/release/audit-release-privacy.sh" "$APP_PATH"
fi

if [[ -n "$SIGN_IDENTITY" ]]; then
  if [[ -n "$SIGN_KEYCHAIN" && ! -f "$SIGN_KEYCHAIN" ]]; then
    echo "Signing keychain does not exist: $SIGN_KEYCHAIN" >&2
    exit 66
  fi
  DEVELOPER_ID_APP="$SIGN_IDENTITY"
  CODE_SIGN_KEYCHAIN="$SIGN_KEYCHAIN"
  export DEVELOPER_ID_APP
  export CODE_SIGN_KEYCHAIN
  # shellcheck source=release-lib.sh
  source "$ROOT/scripts/release/release-lib.sh"
  if [[ -n "$SIGN_KEYCHAIN" ]]; then
    sign_app_bundle_for_local_development "$APP_PATH"
  else
    sign_app_bundle "$APP_PATH" "$ROOT/Packaging/SwiftMail.entitlements"
  fi
fi

echo "$APP_PATH"
