#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
macos_dir=${script_dir:h}
workspace_dir=${macos_dir:h}
developer_dir=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
evaluation_dir=$(mktemp -d /tmp/zenmail-smart-classification-eval.XXXXXX)

DEVELOPER_DIR=${developer_dir} xcrun swiftc \
  -O \
  -parse-as-library \
  -target arm64-apple-macosx26.0 \
  -module-cache-path "${evaluation_dir}/module-cache" \
  "${macos_dir}/Sources/ZenMailNative/Services/Intelligence/MailIntelligenceService.swift" \
  "${macos_dir}/Sources/ZenMailNative/Services/Intelligence/FoundationModelsMailIntelligence.swift" \
  "${macos_dir}/Tools/SmartClassificationEval/main.swift" \
  -o "${evaluation_dir}/smart-classification-eval"

cd "${workspace_dir}"
exec "${evaluation_dir}/smart-classification-eval"
