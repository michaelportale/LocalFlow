#!/bin/bash
# Builds the repair-model bench into local-data/bench/llm-edits/ (git-ignored).
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=local-data/bench/llm-edits
mkdir -p "$OUT" .build/module-cache
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  Sources/Vocabulary.swift Sources/Corrections.swift Sources/Cleanup.swift \
  bench/llm-edits/RepairModel.swift bench/llm-edits/main.swift -o "$OUT/repair-bench"
echo "$OUT/repair-bench"
