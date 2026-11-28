# LocalFlow agent instructions

Read [README.md](README.md) for the overview and measured results, [docs/usage.md](docs/usage.md) for setup, dictation behavior, and the full test matrix, and [bench/README.md](bench/README.md) for the benchmark. Record machine-specific verification evidence in the local, ignored `docs/verification.md`.

## Project map

LocalFlow is a native macOS dictation utility written in Swift and AppKit. It targets Apple silicon and macOS 26 or later. `build.sh` builds with SwiftPM and one pinned dependency, FluidAudio 0.18.2, for the Parakeet recognizer (`LOCALFLOW_NO_PARAKEET=1` builds the Apple-only app with system frameworks). The test scripts compile individual sources with `swiftc`; `Parakeet.swift` compiles to a stub without FluidAudio.

| Area | Source |
| --- | --- |
| Session orchestration and settings | [App.swift](Sources/App.swift), [Session.swift](Sources/Session.swift) |
| Capture, recognition, and analyzer preparation | [Dictation.swift](Sources/Dictation.swift), [AudioConversion.swift](Sources/AudioConversion.swift), [SpeechPreparation.swift](Sources/SpeechPreparation.swift), [Parakeet.swift](Sources/Parakeet.swift) |
| Transcript cleanup between recognition and paste | [Cleanup.swift](Sources/Cleanup.swift), [Finishing.swift](Sources/Finishing.swift) |
| Shortcut and recording indicator | [Shortcut.swift](Sources/Shortcut.swift), [MicrophoneIndicator.swift](Sources/MicrophoneIndicator.swift) |
| Destination checks and paste delivery | [TextInsertion.swift](Sources/TextInsertion.swift) |
| Personal vocabulary, corrections, name boosting guard | [Vocabulary.swift](Sources/Vocabulary.swift), [Corrections.swift](Sources/Corrections.swift) |
| Opt-in evaluation archive and learning from fixes | [DictationArchive.swift](Sources/DictationArchive.swift), [EditLearning.swift](Sources/EditLearning.swift) |
| Replay benchmark | [bench/](bench) — see [bench/README.md](bench/README.md) |

## Behavior to preserve

- Keep audio and transcripts on device. Capture audio only after an explicit recording action. Require explicit consent for speech model downloads and persistent recording storage.
- Keep shortcut dictation from stealing focus. Revalidate the captured destination before pasting, respect protected fields, and preserve clipboard ownership. Cancellation and stale results must never paste. Never synthesize Return or Send.
- Keep transcripts recoverable when delivery fails. Distinguish confirmed insertion from an attempted paste.
- Cleanup only deletes or rearranges the speaker's words, except explicit user corrections and vocabulary spellings. It runs while the session is finishing, so Escape cancels it; the raw transcript stays available through Copy original. Ambiguous corrections stay as spoken.
- Keeping dictations, re-reading a field after paste, and model downloads are opt-in with confirmation. Kept dictations are deleted once a round consumes them (`bench/round.py close`), after 30 days, or oldest-first above 500 MB.
- Evaluate recognition and formatting changes with representative real speech and release-to-insertion timing. Never tune on `wispr-holdout` or `h*` recordings; they are the final evaluation set. Check that edits preserve instructions, negation, names, numbers, and code. The synthetic speech smoke test establishes basic operation.

## Build and verify

Run from the project root. Select checks based on the behavior changed.

| Check | Command |
| --- | --- |
| Core state, audio conversion, and presentation | `bash test.sh` |
| Shortcut | `bash test-shortcut.sh` |
| Vocabulary | `bash test-vocabulary.sh` |
| Insertion logic | `bash test-insertion.sh` |
| Speech preparation | `bash test-preparation.sh` |
| Cleanup, corrections, boost guard | `bash test-cleanup.sh` |
| Evaluation archive retention and edit learning | `bash test-archive.sh` |
| Finishing stage: deadline, cancellation, stale results | `bash test-finishing.sh` |
| Native window rendering with stubs | `bash test-ui.sh` |
| Indicator over a full-screen app (opt-in; briefly switches a Space) | `bash test-indicator-fullscreen.sh` |
| Recognizer + cleanup on audio files, no microphone | `dist/LocalFlow.app/Contents/MacOS/LocalFlow --replay file.wav [--print-text]` |
| Four-configuration benchmark | see bench/README.md |
| Compile and sign the local bundle | `bash build.sh` |

- See docs/usage.md for native window, microphone, and speech model checks. State which live behaviors you actually exercised, especially the physical Right Option shortcut and insertion into another app.
- `build.sh` writes `dist/LocalFlow.app`. The installed app is `/Applications/LocalFlow.app`. Treat installation and relaunch as separate actions. Check permissions in the installed app if its signature changes.
- Keep build outputs, backups, machine-specific logs, and personal dictation data out of Git. The one exception is `bench/results/<date>/`, written by `bench/publish-results.py`: numbers only, with no transcript text, clip IDs, or paths. `bench/results/<date>-real-voice/` also holds transcripts, because its sentences are scripted and public. Preserve existing work and take a scoped backup before risky installed-app replacements.
