#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/module-cache
python3 - <<'PY'
from pathlib import Path
sources = ['Session.swift', 'IndicatorState.swift', 'MicrophoneIndicator.swift', 'Shortcut.swift', 'TextInsertion.swift', 'Vocabulary.swift', 'Corrections.swift', 'Cleanup.swift', 'Finishing.swift', 'Parakeet.swift', 'AudioConversion.swift', 'DictationArchive.swift', 'EditLearning.swift']
text = '\n'.join((Path('Sources')/name).read_text() for name in sources)
text += '\n' + Path('Sources/App.swift').read_text().split('@main\nenum LocalFlowMain')[0]
text += '\n' + Path('Tests/UIRegression.swift').read_text()
Path('.build/UIChecks.swift').write_text(text)
PY
xcrun swift -module-cache-path .build/module-cache .build/UIChecks.swift
