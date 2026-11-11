#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache \
  Sources/Session.swift Sources/TextInsertion.swift Tests/InsertionSmoke.swift \
  -framework AppKit -framework ApplicationServices -o .build/InsertionSmoke
.build/InsertionSmoke "$@"
