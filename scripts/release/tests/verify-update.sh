#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

# Exercise a real arm64 build and the signed update path without a signing
# account, a network publish step or a persistent key.
set -euo pipefail
cd "$(dirname "$0")/../../.."
source scripts/release/updates.sh
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$PWD/.build/SwiftMail.app"
binary="$app/Contents/MacOS/SwiftMail"
key="$work/temporary.key"
public="$(swift -e '
  import CryptoKit
  import Foundation
  let key = Curve25519.Signing.PrivateKey()
  try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
  print(key.publicKey.rawRepresentation.base64EncodedString())
' "$key")"

test "${#public}" -eq 44
CONFIGURATION=release SWIFTMAIL_DISTRIBUTION=1 SWIFTMAIL_UPDATE_PUBLIC_KEY="$public" \
  bash scripts/package-app.sh
test "$(lipo -archs "$binary")" = arm64
otool -L "$binary" | grep -Fq '@rpath/Sparkle.framework/'
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
"$binary" --verify-release-launch

artifact="$(sparkle_artifact "${SWIFT_SCRATCH_PATH:-$PWD/.build}")"
bin="$artifact/bin"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
archive="$work/SwiftMail-$version.zip"
ditto -c -k --keepParent --norsrc --noextattr --noacl "$app" "$archive"
make_update_feed "$bin" "$archive" "$version" "$work/feed" --ed-key-file "$key"
sed 's/app.swiftmail.mac/app.swiftmail.invalid/' "$work/feed/appcast.xml" > "$work/changed.xml"
if "$bin/sign_update" --ed-key-file "$key" --verify "$work/changed.xml" >/dev/null 2>&1; then
  echo "A modified update feed passed verification." >&2
  exit 1
fi
echo "Verified launch, signed feed, signed archive and rejection of a modified feed."
