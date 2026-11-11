#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
cat Sources/Session.swift Sources/IndicatorState.swift Sources/MicrophoneIndicator.swift Tests/IndicatorSmoke.swift > .build/IndicatorChecks.swift
xcrun swift -module-cache-path .build/module-cache .build/IndicatorChecks.swift
