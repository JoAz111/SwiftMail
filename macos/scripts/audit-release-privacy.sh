#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the audit release privacy part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="${1:-}"
if [[ -z "$APP_PATH" || ! -d "$APP_PATH/Contents" ]]; then
  echo "usage: $0 /path/to/SwiftMail.app" >&2
  exit 64
fi

RESOURCE_BUNDLE_ALLOWLIST="$ROOT/scripts/production-resource-bundles.txt"
if [[ ! -s "$RESOURCE_BUNDLE_ALLOWLIST" ]]; then
  echo "release privacy audit cannot find production resource allowlist" >&2
  exit 66
fi

STRINGS_BIN="${STRINGS_BIN:-/usr/bin/strings}"
FORBIDDEN_PATTERN='(/Users/|/home/[^/[:space:]]+|ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----|sk_(live|test)_[A-Za-z0-9_-]{16,}|whsec_[A-Za-z0-9_-]{16,}|polar_(oat|pat)_[A-Za-z0-9_-]{12,}|ya29\.[A-Za-z0-9._-]{16,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})'
# Build hosts can add private identifiers without committing them.
FORBIDDEN_IDENTIFIER_PATTERN='[0-9]{6,}-[[:alnum:]-]{8,}\.apps\.googleusercontent\.com|com\.googleusercontent\.apps\.[0-9]{6,}-[[:alnum:]-]{8,}'
if [[ -n "${ZENMAIL_PRIVATE_IDENTIFIERS:-}" ]]; then
  FORBIDDEN_IDENTIFIER_PATTERN+="|${ZENMAIL_PRIVATE_IDENTIFIERS}"
fi
found=0
if plutil -extract CFBundleURLTypes xml1 -o - "$APP_PATH/Contents/Info.plist" | grep -F 'com.googleusercontent.apps.' >/dev/null; then
  echo "Release contains a developer OAuth registration" >&2
  exit 1
fi

is_expected_top_level_resource() {
  local candidate="$1"
  local bundle_name
  case "$candidate" in
    Assets.car|ZM_ICON.icns|LICENSE) return 0 ;;
  esac
  while IFS= read -r bundle_name || [[ -n "$bundle_name" ]]; do
    [[ -z "$bundle_name" || "$bundle_name" == \#* ]] && continue
    [[ "$candidate" == "$bundle_name" ]] && return 0
  done < "$RESOURCE_BUNDLE_ALLOWLIST"
  return 1
}

while IFS= read -r -d '' resource; do
  resource_name="$(basename "$resource")"
  if ! is_expected_top_level_resource "$resource_name"; then
    echo "release privacy audit rejected unexpected top-level resource: $resource_name" >&2
    found=1
  fi
done < <(find "$APP_PATH/Contents/Resources" -mindepth 1 -maxdepth 1 -print0)

while IFS= read -r -d '' resource; do
  relative_path="${resource#"$APP_PATH/Contents/Resources/"}"
  normalized_path="$(printf '%s' "$relative_path" | tr '[:upper:]' '[:lower:]')"
  case "$normalized_path" in
    *tests*.bundle|*tests*.bundle/*|fixtures|*/fixtures|*/fixtures/*|*.map|preview*|*/preview*|mock*|*/mock*)
      echo "release privacy audit rejected test or preview resource: $relative_path" >&2
      found=1
      ;;
  esac
done < <(find "$APP_PATH/Contents/Resources" -print0)

while IFS= read -r -d '' file; do
  if "$STRINGS_BIN" -a "$file" 2>/dev/null \
      | LC_ALL=C /usr/bin/grep -E "$FORBIDDEN_PATTERN" >/dev/null; then
    echo "release privacy audit rejected: $file" >&2
    found=1
  elif "$STRINGS_BIN" -a "$file" 2>/dev/null \
      | LC_ALL=C /usr/bin/grep -Ei "$FORBIDDEN_IDENTIFIER_PATTERN" >/dev/null; then
    echo "release privacy audit rejected: $file" >&2
    found=1
  fi
done < <(find "$APP_PATH/Contents" -type f -print0)

if (( found != 0 )); then
  echo "release bundle contains a private identifier, build path, preview sentinel, or credential-shaped value" >&2
  exit 65
fi

echo "Release privacy audit passed"
