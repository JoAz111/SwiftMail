#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

set -euo pipefail

SCRIPT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RELEASE_LIB="$SCRIPT_ROOT/release-lib.sh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_contains() {
  local file="$1"
  local expected="$2"
  grep -F -- "$expected" "$file" >/dev/null || fail "missing '$expected' in $file"
}

assert_not_contains() {
  local file="$1"
  local unexpected="$2"
  if grep -F -- "$unexpected" "$file" >/dev/null; then
    fail "unexpected '$unexpected' in $file"
  fi
}

assert_before() {
  local file="$1"
  local first="$2"
  local second="$3"
  local first_line second_line
  first_line="$(grep -nF -- "$first" "$file" | head -n 1 | cut -d: -f1)"
  second_line="$(grep -nF -- "$second" "$file" | head -n 1 | cut -d: -f1)"
  [[ -n "$first_line" && -n "$second_line" && "$first_line" -lt "$second_line" ]] \
    || fail "expected '$first' before '$second'"
}

assert_line_ends() {
  local file="$1"
  local line_number="$2"
  local suffix="$3"
  local line
  line="$(sed -n "${line_number}p" "$file")"
  [[ "$line" == *"$suffix" ]] || fail "line $line_number does not end with '$suffix': $line"
}

[[ -f "$RELEASE_LIB" ]] || fail "release-lib.sh does not exist"

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

BIN="$ROOT/bin"
LOG="$ROOT/commands.log"
APP="$ROOT/SwiftMail.app"
OUTPUT="$ROOT/output"
WORK="$ROOT/work"
mkdir -p \
  "$BIN" \
  "$OUTPUT" \
  "$WORK" \
  "$APP/Contents/MacOS"
cp "$SCRIPT_ROOT/../../Packaging/Info.plist" "$APP/Contents/Info.plist"
printf '#!/usr/bin/env bash\nset -euo pipefail\nprintf "release-launch-probe %%s\\n" "$*" >> "$SWIFTMAIL_RELEASE_TEST_LOG"\n' \
  >"$APP/Contents/MacOS/SwiftMail"
chmod +x "$APP/Contents/MacOS/SwiftMail"

make_fake() {
  local name="$1"
  local body="$2"
  apply_path="$BIN/$name"
  printf '#!/usr/bin/env bash\nset -euo pipefail\nprintf "%%s\\n" "%s $*" >> "$SWIFTMAIL_RELEASE_TEST_LOG"\n%s\n' \
    "$name" "$body" >"$apply_path"
  chmod +x "$apply_path"
}

make_fake codesign '
while (( $# > 1 )); do
  if [[ "$1" == "--entitlements" ]]; then
    cp "$2" "$SWIFTMAIL_RELEASE_TEST_ENTITLEMENTS"
    break
  fi
  shift
done'
apply_path="$BIN/security"
printf '#!/usr/bin/env bash\nset -euo pipefail\noutput=""\nwhile (( "$#" )); do\n  if [[ "$1" == "-o" ]]; then output="$2"; shift 2; else shift; fi\ndone\ncp "$SWIFTMAIL_RELEASE_TEST_PROFILE_PLIST" "$output"\n' >"$apply_path"
chmod +x "$apply_path"
make_fake ditto '
if [[ "${1:-}" == "-c" ]]; then
  touch "${@: -1}"
else
  cp -R "$1" "$2"
fi'
make_fake diskutil '
if [[ "$1" == "image" && "$2" == "create" && "$3" == "from" ]]; then
  touch "${@: -1}"
elif [[ "$1" == "image" && "$2" == "attach" ]]; then
  mount_point="$SWIFTMAIL_RELEASE_TEST_MOUNT"
  for (( index = 1; index <= $#; index++ )); do
    if [[ "${!index}" == "--mountPoint" ]]; then
      next_index=$((index + 1))
      mount_point="${!next_index}"
      mkdir -p "$mount_point"
      cp -R "$SWIFTMAIL_RELEASE_TEST_APP" "$mount_point/SwiftMail.app"
      break
    fi
  done
  mkdir -p "$mount_point"
  printf "/dev/disk99\tApple_APFS\t%s\n" "$mount_point"
elif [[ "$1" == "eject" ]]; then
  :
else
  exit 65
fi'
make_fake xcrun '
if [[ "${1:-}" == "swift" ]]; then
  touch "${@: -1}"
fi'
make_fake osascript ':'
make_fake spctl ':'

export PATH="$BIN:$PATH"
export SWIFTMAIL_RELEASE_TEST_LOG="$LOG"
export SWIFTMAIL_RELEASE_TEST_ENTITLEMENTS="$WORK/signed-entitlements.plist"
export SWIFTMAIL_RELEASE_TEST_MOUNT="$WORK/dmg-mount"
export SWIFTMAIL_RELEASE_TEST_APP="$APP"
export DEVELOPER_ID_APP="Developer ID Application: Test"
export DEVELOPER_ID_PROVISIONING_PROFILE="$ROOT/SwiftMail.provisionprofile"
export SWIFTMAIL_RELEASE_TEST_PROFILE_PLIST="$SCRIPT_ROOT/tests/fixtures/DeveloperIDProfile.plist"
export APPLE_API_KEY_PATH="$ROOT/AuthKey_TEST.p8"
export APPLE_API_KEY_ID="TESTKEY123"
export APPLE_API_ISSUER_ID="00000000-0000-0000-0000-000000000000"
touch "$APPLE_API_KEY_PATH"
printf 'fake signed profile\n' >"$DEVELOPER_ID_PROVISIONING_PROFILE"

# shellcheck source=/dev/null
source "$RELEASE_LIB"

sign_app_bundle "$APP" "$SCRIPT_ROOT/../../Packaging/SwiftMail.entitlements"
notarize_and_staple_app "$APP" "$WORK"
verify_release_app_launch "$APP"
DMG="$(create_release_dmg "$APP" "9.8.7" "$OUTPUT" "$WORK")"
notarize_staple_and_verify_dmg "$DMG"
verify_release_dmg_app_launch "$DMG" "$WORK"
NOTARYTOOL_PROFILE="swiftmail-notary" submit_for_notarization "$DMG"

[[ "$DMG" == "$OUTPUT/SwiftMail-9.8.7.dmg" ]] || fail "unexpected DMG path: $DMG"
[[ -f "$DMG" ]] || fail "DMG was not created"
[[ -L "$WORK/dmg-staging/Applications" ]] || fail "Applications alias was not staged"
[[ "$(readlink "$WORK/dmg-staging/Applications")" == "/Applications" ]] \
  || fail "Applications alias has the wrong destination"
[[ ! -e "$WORK/dmg-staging/.background.tiff" ]] \
  || fail "DMG artwork should not be staged"

assert_line_ends "$LOG" 1 "$APP"
assert_contains "$LOG" "codesign --verify --deep --strict --verbose=2 $APP"
assert_contains "$LOG" "release-launch-probe --verify-release-launch"
assert_before "$LOG" "notarytool submit" "stapler staple $APP"
assert_before "$LOG" "stapler staple $APP" "release-launch-probe --verify-release-launch"
assert_before "$LOG" "stapler staple $APP" "diskutil image create from --format UDSB"
assert_before "$LOG" "diskutil image create from --format UDSB" "diskutil image attach"
assert_before "$LOG" "diskutil image attach" "osascript"
assert_before "$LOG" "osascript" "diskutil eject"
assert_before "$LOG" "diskutil eject" "diskutil image create from --format UDZO"
assert_before "$LOG" "diskutil image create from --format UDZO" "notarytool submit $DMG"
assert_before "$LOG" "--sign $DEVELOPER_ID_APP $DMG" "notarytool submit $DMG"
assert_before "$LOG" "notarytool submit $DMG" "stapler staple $DMG"
assert_before "$LOG" "stapler staple $DMG" "spctl -a -t open"
assert_contains "$LOG" "codesign --force --options runtime --timestamp"
assert_contains "$LOG" "--timestamp --entitlements "
assert_contains "$SWIFTMAIL_RELEASE_TEST_ENTITLEMENTS" "<string>ABCDE12345.app.swiftmail.mac</string>"
cmp "$DEVELOPER_ID_PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile" \
  || fail "the app is missing its matching profile"
assert_contains "$LOG" "ditto -c -k --keepParent"
assert_not_contains "$LOG" "xcrun swift"
assert_contains "$LOG" "diskutil image create from --format UDSB --volumeName SwiftMail 9.8.7"
assert_contains "$LOG" "diskutil image attach"
assert_contains "$LOG" "configure-dmg-window.applescript"
assert_contains "$LOG" "configure-dmg-window.applescript SwiftMail 9.8.7"
assert_contains "$LOG" "diskutil eject /dev/disk99"
assert_contains "$LOG" "diskutil image create from --format UDZO"
assert_contains "$LOG" "--sign $DEVELOPER_ID_APP $DMG"
assert_contains "$LOG" "notarytool submit"
assert_contains "$LOG" "--key $APPLE_API_KEY_PATH --key-id $APPLE_API_KEY_ID --issuer $APPLE_API_ISSUER_ID"
assert_contains "$LOG" "--keychain-profile swiftmail-notary"
assert_contains "$LOG" "--wait"
assert_contains "$LOG" "spctl -a -t open --context context:primary-signature"
assert_not_contains "$LOG" "codesign --force --options runtime --timestamp --deep"

echo "PASS: release packaging contract"
