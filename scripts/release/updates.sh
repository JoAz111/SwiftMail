#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

# Both tools and framework come from the same checksum-verified SwiftPM artifact.
sparkle_artifact() {
  local matches=("$1"/artifacts/*/Sparkle/bin/generate_keys)
  [[ ${#matches[@]} == 1 && -x "${matches[0]}" ]] || {
    echo "Expected one resolved Sparkle artifact." >&2
    return 66
  }
  printf '%s\n' "${matches[0]%/bin/generate_keys}"
}

embed_updater() {
  local app="$1" artifact="$2"
  local plist="$app/Contents/Info.plist"
  local public_key="${SWIFTMAIL_UPDATE_PUBLIC_KEY:-}"
  if [[ -z "$public_key" ]]; then
    public_key="$("$artifact/bin/generate_keys" --account app.swiftmail.mac -p)"
  fi
  if [[ ! "$public_key" =~ ^[a-zA-Z0-9+/]{43}=$ ]]; then
    echo "Missing or invalid SwiftMail update public key." >&2
    return 65
  fi
  ditto --arch arm64 --norsrc --noextattr --noacl \
    "$artifact/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" \
    "$app/Contents/Frameworks/Sparkle.framework"
  printf '\n\nSparkle\n\n' >> "$app/Contents/Resources/LICENSE"
  cat "$artifact/LICENSE" >> "$app/Contents/Resources/LICENSE"

  plutil -insert SUFeedURL -string "https://github.com/JoAz111/SwiftMail/releases/latest/download/appcast.xml" "$plist"
  plutil -insert SUPublicEDKey -string "$public_key" "$plist"
  plutil -insert SURequireSignedFeed -bool YES "$plist"
  plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
  plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist"
  plutil -insert SUAllowsPackageUpdates -bool NO "$plist"
  plutil -insert SUEnableInstallerLauncherService -bool YES "$plist"
  plutil -insert SUEnableAutomaticChecks -bool YES "$plist"
  plutil -insert SUAllowsAutomaticUpdates -bool NO "$plist"
}

# Stage exactly one finished archive. Previous versions and private notes in
# the release directory must never become part of a public feed.
make_update_feed() {
  local bin="$1" archive="$2" version="$3" staging="$4"
  shift 4
  local feed="$staging/appcast.xml" name="${archive##*/}"
  local base="https://github.com/JoAz111/SwiftMail/releases/download/v$version/"
  mkdir "$staging"
  cp "$archive" "$staging/$name"
  "$bin/generate_appcast" "$@" --maximum-deltas 0 --download-url-prefix "$base" "$staging"
  "$bin/sign_update" "$@" --verify "$feed"
  grep -Fq "<sparkle:bundleIdentifier>app.swiftmail.mac</sparkle:bundleIdentifier>" "$feed"
  grep -Fq "url=\"$base$name\"" "$feed"
  local signature
  signature="$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")"
  [[ -n "$signature" ]]
  "$bin/sign_update" "$@" --verify "$archive" "$signature"
}
