# LocalFlow agent instructions

Read [README.md](README.md) for setup, dictation behavior, and the full test matrix. Record machine-specific verification evidence in the local, ignored `docs/verification.md`.

## Project map

LocalFlow is a native macOS dictation utility written in Swift and AppKit. It targets Apple silicon and macOS 26 or later. The shell scripts build with Xcode and system frameworks.

| Area | Source |
| --- | --- |
| Session orchestration and settings | [App.swift](Sources/App.swift), [Session.swift](Sources/Session.swift) |
| Capture, recognition, and analyzer preparation | [Dictation.swift](Sources/Dictation.swift), [AudioConversion.swift](Sources/AudioConversion.swift), [SpeechPreparation.swift](Sources/SpeechPreparation.swift) |
| Shortcut and recording indicator | [Shortcut.swift](Sources/Shortcut.swift), [MicrophoneIndicator.swift](Sources/MicrophoneIndicator.swift) |
| Destination checks and paste delivery | [TextInsertion.swift](Sources/TextInsertion.swift) |
| Personal vocabulary | [Vocabulary.swift](Sources/Vocabulary.swift) |

## Behavior to preserve

- Keep audio and transcripts on device. Capture audio only after an explicit recording action. Require explicit consent for speech model downloads and persistent recording storage.
- Keep shortcut dictation from stealing focus. Revalidate the captured destination before pasting, respect protected fields, and preserve clipboard ownership. Cancellation and stale results must never paste. Never synthesize Return or Send.
- Keep transcripts recoverable when delivery fails. Distinguish confirmed insertion from an attempted paste.
- Evaluate recognition and formatting changes with representative real speech and release-to-insertion timing. Check that edits preserve instructions, negation, names, numbers, and code. The synthetic speech smoke test establishes basic operation.

## Build and verify

Run from the project root. Select checks based on the behavior changed.

| Check | Command |
| --- | --- |
| Core state, audio conversion, and presentation | `bash test.sh` |
| Shortcut | `bash test-shortcut.sh` |
| Vocabulary | `bash test-vocabulary.sh` |
| Insertion logic | `bash test-insertion.sh` |
| Speech preparation | `bash test-preparation.sh` |
| Compile and sign the local bundle | `bash build.sh` |

- See the README for native window, microphone, and speech model checks. State which live behaviors you actually exercised, especially physical Fn and insertion into another app.
- `build.sh` writes `dist/LocalFlow.app`. The installed app is `/Applications/LocalFlow.app`. Treat installation and relaunch as separate actions. Check permissions in the installed app if its signature changes.
- Keep build outputs, backups, machine-specific logs, and personal dictation data out of Git. Preserve existing work and take a scoped backup before risky installed-app replacements.
