#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache dist/LocalFlow.app/Contents/MacOS dist/LocalFlow.app/Contents/Resources
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos26.0 \
  -module-cache-path .build/module-cache \
  Sources/*.swift -o dist/LocalFlow.app/Contents/MacOS/LocalFlow \
  -framework AppKit -framework AVFoundation -framework Speech -framework Carbon -framework ApplicationServices
cp Info.plist dist/LocalFlow.app/Contents/Info.plist
cp Resources/LocalFlow.icns Resources/LocalFlow.png dist/LocalFlow.app/Contents/Resources/
/usr/bin/codesign --force --sign - --identifier local.michael.LocalFlow dist/LocalFlow.app
/usr/bin/codesign --verify --strict dist/LocalFlow.app
/usr/bin/plutil -lint dist/LocalFlow.app/Contents/Info.plist
printf 'Built %s/dist/LocalFlow.app\n' "$PWD"
