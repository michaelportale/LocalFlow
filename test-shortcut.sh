#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 \
  -module-cache-path .build/module-cache \
  Sources/Shortcut.swift Tests/ShortcutChecks.swift -o .build/shortcut-checks \
  -framework Carbon -framework ApplicationServices
.build/shortcut-checks
