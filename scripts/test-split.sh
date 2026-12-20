#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

set -euo pipefail

# Swift Testing/AppAuth teardown currently faults when every AppAuth-owning
# suite shares one process. Every test still runs: the stable majority executes
# together and the five ownership boundaries execute in isolated processes.
# Keep this one script as the local and CI source of truth until L3.5 can remove
# the partition after five consecutive monolithic passes.
COMMON_ARGS=(--disable-sandbox --skip-update --no-parallel)
if [[ -n "${SWIFTMAIL_TEST_SANITIZER:-}" ]]; then
  case "$SWIFTMAIL_TEST_SANITIZER" in
    address|thread|undefined) ;;
    *) echo "unsupported test sanitizer: $SWIFTMAIL_TEST_SANITIZER" >&2; exit 2 ;;
  esac
  COMMON_ARGS+=(--sanitize "$SWIFTMAIL_TEST_SANITIZER")
fi
ISOLATED_SUITES=(
  NativeGmailServiceEngineTests
  NativeOAuthClientTests
  NativeOAuthEngineTests
  OAuthTokenStoreTests
  OAuthFlowTests
)
SKIP_PATTERN="$(IFS='|'; printf '%s' "${ISOLATED_SUITES[*]}")"

swift test "${COMMON_ARGS[@]}" --skip "$SKIP_PATTERN"
for suite in "${ISOLATED_SUITES[@]}"; do
  swift test "${COMMON_ARGS[@]}" --filter "$suite"
done
