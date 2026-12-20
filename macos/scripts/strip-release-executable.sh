#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# This file implements the release executable stripping part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

set -euo pipefail

# Usage: strip-release-executable.sh <executable> <dsym-output-path>
#
# Captures debug symbols into a dSYM first (crash symbolication needs it),
# then removes local symbols from the shipped executable. Local symbols are
# about half the release binary and nothing at runtime reads them. Run
# before code signing: stripping changes the bytes a signature covers.
EXECUTABLE="${1:?executable path required}"
DSYM_PATH="${2:?dSYM output path required}"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Executable does not exist: $EXECUTABLE" >&2
  exit 65
fi

rm -rf "$DSYM_PATH"
xcrun dsymutil "$EXECUTABLE" -o "$DSYM_PATH"
xcrun strip -x "$EXECUTABLE"

binary_uuid="$(xcrun dwarfdump -u "$EXECUTABLE" | awk '{print $2}')"
dsym_uuid="$(xcrun dwarfdump -u "$DSYM_PATH" | awk '{print $2}')"
if [[ -z "$binary_uuid" || "$binary_uuid" != "$dsym_uuid" ]]; then
  echo "dSYM UUID ($dsym_uuid) does not match executable ($binary_uuid)" >&2
  exit 66
fi
