#!/bin/bash
# Opt-in native check: briefly puts a disposable window into full screen (a Space transition on the
# main display), shows the recording indicator from an accessory process, and verifies it is on screen.
# No microphone, no Accessibility, no other app is touched.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  Tests/FullScreenFixture.swift -o .build/fullscreen-fixture
cat Sources/Session.swift Sources/IndicatorState.swift Sources/MicrophoneIndicator.swift Tests/IndicatorFullScreen.swift > .build/IndicatorFullScreen.swift
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path .build/module-cache \
  .build/IndicatorFullScreen.swift -o .build/indicator-fullscreen
.build/fullscreen-fixture 9 &
fixture=$!
trap 'kill $fixture 2>/dev/null || true' EXIT
sleep 3.5
status=0
.build/indicator-fullscreen || status=$?
wait $fixture 2>/dev/null || true
exit $status
