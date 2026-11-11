#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
cat Sources/Session.swift Sources/IndicatorState.swift Sources/AudioConversion.swift Tests/main.swift > .build/CoreChecks.swift
xcrun swift -module-cache-path .build/module-cache .build/CoreChecks.swift
