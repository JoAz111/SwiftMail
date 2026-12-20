#!/bin/bash
# Use the parser bundled with Xcode. The app has no SwiftSyntax dependency.
set -euo pipefail
cd "$(dirname "$0")/.."
host="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host"
xcrun swift -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" scripts/SourceLimits.swift
