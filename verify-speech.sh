#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -parse-as-library -target arm64-apple-macos26.0 \
  -module-cache-path .build/module-cache \
  Sources/Session.swift Sources/Shortcut.swift Sources/AudioConversion.swift Sources/Vocabulary.swift Sources/SpeechPreparation.swift Sources/Microphone.swift Sources/Dictation.swift Sources/Corrections.swift Sources/Cleanup.swift Sources/Finishing.swift Sources/Parakeet.swift Tests/SpeechSmoke.swift \
  -framework AVFoundation -framework Speech -framework Carbon -o .build/speech-smoke
/usr/bin/say -o .build/localflow-speech-check.aiff \
  'Local Flow keeps my voice on this Mac. This is a short transcription test.'
.build/speech-smoke .build/localflow-speech-check.aiff
