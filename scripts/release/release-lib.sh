#!/usr/bin/env bash
# SPDX-License-Identifier: MIT


# Shared release primitives. This file intentionally has no top-level side
# effects so the exact signing/notarization choreography can be exercised with
# fake command-line tools before CI is given production credentials.

require_release_value() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Missing required release value: $name" >&2
    return 64
  fi
}

codesign_release_item() {
  local item="$1"
  shift
  if [[ -n "${CODE_SIGN_KEYCHAIN:-}" ]]; then
    # Local development identities are intentionally not timestamped. Their
    # stable certificate-backed designated requirement is what lets macOS
    # recognize rebuilt apps as the same Keychain client.
    codesign --force --timestamp=none \
      --keychain "$CODE_SIGN_KEYCHAIN" "$@" \
      --sign "$DEVELOPER_ID_APP" "$item"
  else
    codesign --force --options runtime --timestamp "$@" \
      --sign "$DEVELOPER_ID_APP" "$item"
  fi
}

prepare_restricted_entitlements() {
  local app_path="$1"
  local entitlements_path="$2"
  local profile_path="$3"
  local output_path="$4"
  local decoded_profile
  local bundle_id
  local profile_platform
  local profile_team
  local profile_entitlement_team
  local profile_application_identifier
  local profile_communication
  local provisions_all_devices
  local expiration
  local expiration_epoch
  local now_epoch

  [[ -s "$profile_path" ]] \
    || { echo "Developer ID provisioning profile is empty or missing: $profile_path" >&2; return 66; }

  decoded_profile="$(mktemp)"
  if ! security cms -D -i "$profile_path" -o "$decoded_profile"; then
    rm -f "$decoded_profile"
    echo "Developer ID provisioning profile is not signed by Apple" >&2
    return 65
  fi

  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
    "$app_path/Contents/Info.plist")"
  profile_platform="$(/usr/libexec/PlistBuddy -c 'Print :Platform:0' \
    "$decoded_profile" 2>/dev/null || true)"
  profile_team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' \
    "$decoded_profile" 2>/dev/null || true)"
  profile_entitlement_team="$(/usr/libexec/PlistBuddy \
    -c 'Print :Entitlements:com.apple.developer.team-identifier' \
    "$decoded_profile" 2>/dev/null || true)"
  profile_application_identifier="$(/usr/libexec/PlistBuddy \
    -c 'Print :Entitlements:com.apple.application-identifier' \
    "$decoded_profile" 2>/dev/null || true)"
  profile_communication="$(/usr/libexec/PlistBuddy \
    -c 'Print :Entitlements:com.apple.developer.usernotifications.communication' \
    "$decoded_profile" 2>/dev/null || true)"
  provisions_all_devices="$(/usr/libexec/PlistBuddy -c 'Print :ProvisionsAllDevices' \
    "$decoded_profile" 2>/dev/null || true)"
  expiration="$(plutil -extract ExpirationDate raw -o - "$decoded_profile" 2>/dev/null || true)"

  if [[ "$profile_platform" != "OSX" && "$profile_platform" != "macOS" ]]; then
    rm -f "$decoded_profile"
    echo "Provisioning profile is not a macOS profile" >&2
    return 65
  fi
  if [[ -z "$profile_team" || "$profile_entitlement_team" != "$profile_team" ]]; then
    rm -f "$decoded_profile"
    echo "Provisioning profile has an invalid team identifier" >&2
    return 65
  fi
  if [[ "$profile_application_identifier" != *".$bundle_id" ]]; then
    rm -f "$decoded_profile"
    echo "Provisioning profile does not authorize bundle ID $bundle_id" >&2
    return 65
  fi
  if [[ "$profile_communication" != "true" ]]; then
    rm -f "$decoded_profile"
    echo "Provisioning profile does not authorize Communication Notifications" >&2
    return 65
  fi
  if [[ "$provisions_all_devices" != "true" ]]; then
    rm -f "$decoded_profile"
    echo "Provisioning profile is not a Developer ID distribution profile" >&2
    return 65
  fi
  expiration_epoch="$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' \
    "$expiration" '+%s' 2>/dev/null || true)"
  now_epoch="$(date -u '+%s')"
  if [[ -z "$expiration_epoch" || "$expiration_epoch" -le "$now_epoch" ]]; then
    rm -f "$decoded_profile"
    echo "Developer ID provisioning profile is expired or has an invalid expiration date" >&2
    return 65
  fi

  cp "$entitlements_path" "$output_path"
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.application-identifier' \
    "$output_path" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.developer.team-identifier' \
    "$output_path" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy \
    -c "Add :com.apple.application-identifier string $profile_application_identifier" \
    "$output_path"
  /usr/libexec/PlistBuddy \
    -c "Add :com.apple.developer.team-identifier string $profile_team" \
    "$output_path"
  cp "$profile_path" "$app_path/Contents/embedded.provisionprofile"
  rm -f "$decoded_profile"
}

sign_app_bundle() {
  local app_path="$1"
  local entitlements_path="$2"
  local signing_entitlements="$entitlements_path"
  local generated_entitlements=""

  if [[ "$(/usr/libexec/PlistBuddy \
    -c 'Print :com.apple.developer.usernotifications.communication' \
    "$entitlements_path" 2>/dev/null || true)" == "true" ]]; then
    require_release_value DEVELOPER_ID_PROVISIONING_PROFILE
    generated_entitlements="$(mktemp)"
    if ! prepare_restricted_entitlements \
      "$app_path" \
      "$entitlements_path" \
      "$DEVELOPER_ID_PROVISIONING_PROFILE" \
      "$generated_entitlements"; then
      rm -f "$generated_entitlements"
      return 65
    fi
    signing_entitlements="$generated_entitlements"
  fi

  local framework="$app_path/Contents/Frameworks/Sparkle.framework"
  if [[ -d "$framework" ]]; then
    local version="$framework/Versions/B"
    codesign_release_item "$version/XPCServices/Installer.xpc" || return
    codesign_release_item "$version/XPCServices/Downloader.xpc" --preserve-metadata=entitlements || return
    codesign_release_item "$version/Autoupdate" || return
    codesign_release_item "$version/Updater.app" || return
    codesign_release_item "$framework" || return
  fi

  local signing_status=0
  codesign_release_item "$app_path" --entitlements "$signing_entitlements" \
    || signing_status=$?
  [[ -z "$generated_entitlements" ]] || rm -f "$generated_entitlements"
  (( signing_status == 0 )) || return "$signing_status"
  codesign --verify --deep --strict --verbose=2 "$app_path"
}

# Local manual-test builds intentionally match `swift run`: they retain the
# existing non-containerized Application Support cache. Production still uses
# `sign_app_bundle` above with App Sandbox entitlements.
sign_app_bundle_for_local_development() {
  local app_path="$1"

  codesign_release_item "$app_path"
}

submit_for_notarization() {
  local artifact="$1"
  if [[ -n "${NOTARYTOOL_PROFILE:-}" ]]; then
    xcrun notarytool submit "$artifact" \
      --keychain-profile "$NOTARYTOOL_PROFILE" \
      --wait
  else
    xcrun notarytool submit "$artifact" \
      --key "$APPLE_API_KEY_PATH" \
      --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER_ID" \
      --wait
  fi
}

notarize_and_staple_app() {
  local app_path="$1"
  local work_dir="$2"
  local archive="$work_dir/$(basename "$app_path").zip"

  ditto -c -k --keepParent "$app_path" "$archive"
  submit_for_notarization "$archive"
  xcrun stapler staple "$app_path"
  codesign --verify --deep --strict --verbose=2 "$app_path"
}

verify_release_app_launch() {
  local app_path="$1"
  local executable_name
  executable_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' \
    "$app_path/Contents/Info.plist")"
  "$app_path/Contents/MacOS/$executable_name" --verify-release-launch
}

verify_release_dmg_app_launch() {
  local dmg_path="$1"
  local work_dir="$2"
  local mount_point="$work_dir/launch-probe"
  local attach_output
  local device
  local launch_status=0

  mkdir -p "$mount_point"
  attach_output="$(diskutil image attach "$dmg_path" \
    --mountOptions nobrowse --readOnly --mountPoint "$mount_point")"
  device="$(printf '%s\n' "$attach_output" \
    | awk -F '\t' '$3 ~ /^\// { found = $1 } END { print found }')"
  [[ "$device" == /dev/disk* ]] \
    || { echo "Could not identify attached release DMG device" >&2; return 74; }

  verify_release_app_launch "$mount_point/SwiftMail.app" || launch_status=$?
  if ! diskutil eject "$device" >/dev/null; then
    return 74
  fi
  (( launch_status == 0 )) || return "$launch_status"
}

create_release_dmg() {
  local app_path="$1"
  local version="$2"
  local output_dir="$3"
  local work_dir="$4"
  local scripts_dir
  scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  local staging="$work_dir/dmg-staging"
  local layout_script="$scripts_dir/configure-dmg-window.applescript"
  local layout_volume_name="SwiftMail $version"
  local writable_dmg="$work_dir/SwiftMail-layout.sparsebundle"
  local dmg_path="$output_dir/SwiftMail-$version.dmg"

  [[ -f "$layout_script" ]] || { echo "Missing DMG Finder layout script" >&2; return 66; }
  [[ ! -e "$staging" ]] || { echo "DMG staging directory already exists: $staging" >&2; return 73; }
  [[ ! -e "$dmg_path" ]] || { echo "Release DMG already exists: $dmg_path" >&2; return 73; }

  mkdir -p "$staging" "$output_dir"
  ditto "$app_path" "$staging/SwiftMail.app"
  ln -s /Applications "$staging/Applications"

  diskutil image create from \
    --format UDSB \
    --volumeName "$layout_volume_name" \
    "$staging" \
    "$writable_dmg" >/dev/null

  local attach_output device mount_point
  attach_output="$(diskutil image attach "$writable_dmg")"
  device="$(printf '%s\n' "$attach_output" | awk -F '\t' '$3 ~ /^\// { found = $1 } END { print found }')"
  mount_point="$(printf '%s\n' "$attach_output" | awk -F '\t' '$3 ~ /^\// { found = $3 } END { print found }')"
  [[ "$device" == /dev/disk* ]] || { echo "Could not identify attached DMG device" >&2; return 74; }
  [[ -d "$mount_point" ]] || { echo "Could not identify attached DMG mount point" >&2; return 74; }

  local layout_status=0
  osascript "$layout_script" "$layout_volume_name" >/dev/null || layout_status=$?
  sync
  if ! diskutil eject "$device" >/dev/null; then
    return 74
  fi
  (( layout_status == 0 )) || return "$layout_status"

  diskutil image create from \
    --format UDZO \
    "$writable_dmg" \
    "$dmg_path" >/dev/null
  printf '%s\n' "$dmg_path"
}

notarize_staple_and_verify_dmg() {
  local dmg_path="$1"
  codesign_release_item "$dmg_path"
  submit_for_notarization "$dmg_path"
  xcrun stapler staple "$dmg_path"
  spctl -a -t open --context context:primary-signature -v "$dmg_path"
}
