#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  Sources/Vocabulary.swift Sources/Corrections.swift Sources/Cleanup.swift Tests/CleanupChecks.swift -o .build/cleanup-checks
.build/cleanup-checks
