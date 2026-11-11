#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=dist/LocalFlow.app
mkdir -p .build/module-cache "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ "${LOCALFLOW_NO_PARAKEET:-}" == 1 ]]; then
  # Apple-only build with system frameworks and no downloaded dependency.
  xcrun swiftc -swift-version 5 -O -target arm64-apple-macos26.0 \
    -module-cache-path .build/module-cache \
    Sources/*.swift -o "$app/Contents/MacOS/LocalFlow" \
    -framework AppKit -framework AVFoundation -framework Speech -framework Carbon -framework ApplicationServices
else
  xcrun swift build -c release --product LocalFlow --scratch-path .build/spm
  bin=$(xcrun swift build -c release --product LocalFlow --scratch-path .build/spm --show-bin-path)
  cp "$bin/LocalFlow" "$app/Contents/MacOS/LocalFlow"
  rm -rf "$app/Contents/Resources/"*.bundle
  for bundle in "$bin"/*.bundle; do [[ -e "$bundle" ]] && cp -R "$bundle" "$app/Contents/Resources/"; done
fi
cp Info.plist "$app/Contents/Info.plist"
cp Resources/LocalFlow.icns Resources/LocalFlow.png "$app/Contents/Resources/"
# macOS ties Accessibility and Microphone grants to the code signature. An ad-hoc signature changes on every
# build, so each rebuild silently invalidates the grant. A stable certificate keeps it across rebuilds.
# Override with LOCALFLOW_SIGN_IDENTITY (use "-" for ad-hoc).
identity=${LOCALFLOW_SIGN_IDENTITY:-$(/usr/bin/security find-identity -v -p codesigning | awk -F'"' '/Apple Development:/ {print $2; exit}')}
/usr/bin/codesign --force --sign "${identity:--}" --identifier local.michael.LocalFlow "$app"
printf 'Signed with: %s\n' "${identity:-ad-hoc (grants reset on every rebuild)}"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
printf 'Built %s/%s\n' "$PWD" "$app"
