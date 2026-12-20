#!/bin/bash
# SPDX-License-Identifier: MIT
# Build only. Never register, launch or activate the app, or record the desktop.
set -euo pipefail
cd "$(dirname "$0")/../.."
unset SWIFTMAIL_ENABLE_GOLDENS SWIFTMAIL_BUILD_WINDOW_SAMPLE SWIFTMAIL_ENABLE_ONBOARDING_HARNESS
unset SWIFTMAIL_CLIENT_ID SWIFTMAIL_DEV_CLIENT_ID SIGN_IDENTITY SIGN_KEYCHAIN
mkdir -p .build
run="$(mktemp -d "$PWD/.build/window-run.XXXXXX")"
bash scripts/offscreen-goldens.sh --window-seed | tee "$run/seed.log"
seed="$(tail -1 "$run/seed.log")"
[[ "$seed" == "$PWD/.build/offscreen."* && -s "$seed/window.sqlite" ]]

export SWIFTMAIL_BUILD_WINDOW_SAMPLE=1 CONFIGURATION=release SWIFT_BUILD_SYSTEM=swift
export APP_NAME=SwiftMail-Measure
bash scripts/package-app.sh
app="$PWD/.build/$APP_NAME.app"
info="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.swiftmail.mac.measure "$info"
plutil -replace CFBundleName -string 'SwiftMail Measure' "$info"
plutil -replace CFBundleDisplayName -string 'SwiftMail Measure' "$info"
plutil -insert SwiftMailSampleSeed -string "$(uuidgen)" "$info"
plutil -remove CFBundleURLTypes "$info"
plutil -remove NSUserActivityTypes "$info"
data="$app/Contents/Resources/WindowSeed"
mkdir "$data"
# The fixture producer has exited. Copy only its database and WAL. SQLite
# creates the shared-memory file in the isolated writable container.
cp "$seed/window.sqlite" "$data/"
if [[ -s "$seed/window.sqlite-wal" ]]; then cp "$seed/window.sqlite-wal" "$data/"; fi
plutil -create xml1 "$run/measure.entitlements"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.app-sandbox bool true' "$run/measure.entitlements"
codesign --force --sign - --entitlements "$run/measure.entitlements" --timestamp=none "$app"
codesign --verify --strict --deep "$app"
plutil -lint "$info"
kit="$run/SwiftMail-Window-Run"
mkdir "$kit"
cp docs/engineering/mac-window-run.md "$kit/README.md"
cp scripts/measure/window-footprint.sh scripts/measure/window-results.py "$kit/"
python3 "$kit/window-results.py" --prepare "$kit/frames.csv"
ditto --norsrc --noextattr --noacl "$app" "$kit/$APP_NAME.app"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$kit" "$run/SwiftMail-Window-Run.zip"
ditto -x -k "$run/SwiftMail-Window-Run.zip" "$run/verify"
codesign --verify --deep --strict "$run/verify/SwiftMail-Window-Run/$APP_NAME.app"
echo "Prepared and verified without launching"
echo "$run/SwiftMail-Window-Run.zip"
