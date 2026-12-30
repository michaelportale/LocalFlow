#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 \
  -module-cache-path .build/module-cache \
  Sources/Session.swift Sources/Shortcut.swift Sources/AudioConversion.swift Sources/Vocabulary.swift \
  Sources/Microphone.swift Sources/Dictation.swift Sources/SpeechPreparation.swift Sources/Corrections.swift Sources/Cleanup.swift Sources/Finishing.swift Sources/Parakeet.swift Tests/PreparationChecks.swift \
  -framework AVFoundation -framework Speech -framework Carbon -framework ApplicationServices \
  -o .build/preparation-checks
.build/preparation-checks
