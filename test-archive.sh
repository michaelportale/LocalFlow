#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  Sources/Vocabulary.swift Sources/Corrections.swift Sources/Cleanup.swift Sources/DictationArchive.swift Sources/EditLearning.swift Sources/TextInsertion.swift Sources/Session.swift \
  Tests/ArchiveChecks.swift -framework AppKit -framework ApplicationServices -o .build/archive-checks
.build/archive-checks
