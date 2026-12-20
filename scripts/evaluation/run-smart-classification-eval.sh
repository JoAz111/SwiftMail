#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
workspace_dir=${script_dir:h:h}
developer_dir=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
evaluation_dir=$(mktemp -d /tmp/swiftmail-smart-classification-eval.XXXXXX)

DEVELOPER_DIR=${developer_dir} xcrun swiftc \
  -O \
  -parse-as-library \
  -target arm64-apple-macosx26.0 \
  -module-cache-path "${evaluation_dir}/module-cache" \
  "${workspace_dir}/Sources/SwiftMail/Engine/Intelligence/MailIntelligenceService.swift" \
  "${workspace_dir}/Sources/SwiftMail/Engine/Intelligence/FoundationModelsMailIntelligence.swift" \
  "${workspace_dir}/scripts/evaluation/main.swift" \
  -o "${evaluation_dir}/smart-classification-eval"

cd "${workspace_dir}"
exec "${evaluation_dir}/smart-classification-eval"
