#!/bin/bash
# Apply the app's deterministic cleanup to every recognizer run: runs/<backend>.jsonl -> runs/<backend>.cleaned.jsonl
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache local-data/bench/runs
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  Sources/Vocabulary.swift Sources/Corrections.swift Sources/Cleanup.swift bench/cleanup/main.swift -o .build/cleanup-replay
for backend in "${@:-apple parakeet}"; do
  for name in $backend; do
    in=local-data/bench/runs/$name.jsonl
    [[ -s $in ]] || { echo "skip $name: $in missing"; continue; }
    .build/cleanup-replay "$in" "local-data/bench/runs/$name.cleaned.jsonl"
  done
done
