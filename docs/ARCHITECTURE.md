# Architecture

LocalFlow is a native macOS dictation utility (Swift, AppKit, Apple silicon, macOS 26+). Hold a key, speak, and the cleaned text is pasted into the field you are typing in. Audio and transcripts never leave the Mac: no account, no cloud transcription, no analytics. The only network use is a speech-model download the user confirms.

## Pipeline

```text
shortcut press   -> capture the focused editable field (Accessibility), then open the microphone
shortcut release -> recognizer (on device) -> optional name boosting -> cleanup -> re-validate field -> paste -> restore clipboard
```

Audio is buffered in memory only. Nothing is written to disk unless the user opts in to keeping dictations for evaluation.

## Components (`Sources/`)

| Area | Files |
| --- | --- |
| App shell, settings window, menu bar, setup status | `App.swift` |
| Session state machine (one owner per dictation; stale callbacks are ignored) | `Session.swift` |
| Shortcut gestures: hold Right Option, Right Option + Command hands-free, Escape cancels, Control-Shift-D fallback | `Shortcut.swift` |
| Capture and recognition | `Dictation.swift`, `Microphone.swift`, `AudioConversion.swift`, `Parakeet.swift` (FluidAudio; compiles to a stub without it), `SpeechPreparation.swift` (pre-warmed Apple `DictationTranscriber`) |
| Transcript cleanup, deadline and cancellation | `Cleanup.swift`, `Finishing.swift` |
| Vocabulary, explicit corrections, name-boost guard | `Vocabulary.swift`, `Corrections.swift` |
| Destination validation and paste delivery | `TextInsertion.swift` |
| Recording indicator (non-activating notch panel) | `MicrophoneIndicator.swift`, `IndicatorState.swift` |
| Opt-in evaluation archive and learning from fixes | `DictationArchive.swift`, `EditLearning.swift` |

`Tests/` holds the checks that the `test-*.sh` scripts compile individually with `swiftc`. `bench/` is the replay benchmark (see `bench/README.md`).

## Recognizers

- **Parakeet TDT 0.6B v2** (Core ML via FluidAudio, pinned exactly): default once its model is on disk. Audio is buffered and transcribed in one pass after release.
- **Apple Dictation** (`DictationTranscriber`): fallback. One unused analyzer is prepared while idle and used once; sleep, lock and vocabulary changes discard it. Finished analyzers are never reused.
- **Name boosting** (optional, on by default with Parakeet): a small second model proposes names from the user's vocabulary; a guard keeps only close name matches, never everyday words.

Both are US English. Neither model is downloaded without explicit confirmation.

## Cleanup

Deterministic code, no language model. It removes fillers and stutters, resolves clear spoken corrections ("Tuesday, sorry, Wednesday"), formats spoken lists, honors "new paragraph", spells file names, and applies the user's explicit corrections. It may only delete or reorder the speaker's words, apart from explicit corrections and vocabulary spellings. A correction that would drop a negation or code literal is refused, and ambiguous ones stay as spoken, including a cue that opens a new clause. `Tests/ordinary-sentences.txt` lists sentences that must come back unchanged; add to it whenever cleanup damages one. It runs while the session is finishing, so Escape cancels it. "Copy original" recovers the raw recognizer text. A language-model repair step was evaluated and rejected (see README).

## Insertion safety

- The destination is the editable field focused at capture, revalidated at release and again before pasting (app, element, protection, selection, content). A change means no paste.
- Delivery is one targeted Command-V with the clipboard preserved and restored if unchanged. Direct Accessibility text writes are not used because they can report false success. Delivery is "confirmed" only when readback matches; otherwise it is reported as unconfirmed.
- Never presses Return or Send, never retries a paste, rejects password and unknown field roles. Cancellation, errors, sleep/lock and stale results cannot insert. The last transcript stays recoverable in memory.
- A recording that ends without a transcript stays in memory (one, 16 kHz) until a retry has read it or a newer one fails. A retry shows its text and never pastes. A deliberate cancel discards the audio. `DictationEnvironment` lets `test-recording.sh` drive this with a scripted microphone and recognizer.
- A microphone change finishes the recording early instead of failing it. `AVAudioEngine` stops itself first and must not be released inside its notification handler.
- Limits: 120 s recording cap, 8 s finalization timeout and 60 s for a retry, scheduled in common run-loop modes.

## Privacy constraints

Keeping dictations, re-reading a field after paste (learning from fixes), and model downloads are opt-in with confirmation. Kept dictations are deleted when a review round consumes them, after 30 days, or oldest-first above 500 MB. Timing (durations only) goes to the unified log. User data lives in `~/Library/Application Support/LocalFlow` with owner-only permissions.

## Build, test, run

- `bash build.sh` builds with SwiftPM and signs `dist/LocalFlow.app` with a stable identity so permissions survive rebuilds; it neither installs nor launches. `LOCALFLOW_NO_PARAKEET=1` builds the Apple-only app.
- CI (`.github/workflows/ci.yml`) builds and runs the `test-*.sh` scripts that need no microphone, model or network. Local-only: `verify-speech.sh`, `test-indicator-fullscreen.sh`, `test-insertion.sh --native`.
- `dist/LocalFlow.app/Contents/MacOS/LocalFlow --replay file.wav --print-text` runs recognizer plus cleanup without a microphone.
- User manual: `docs/usage.md`. Benchmark: `bench/README.md`.

## Agent tooling
- `CLAUDE.md` imports `AGENTS.md`, so Claude Code and other agents read the same rules.
- `.claude/settings.json` (shared) allows the build, test and normal git commands and denies force-pushes, force-adds, and reads of env files and local dictation data. Personal overrides go in the git-ignored `.claude/settings.local.json`.
- `Stop` runs `.claude/hooks/stop-checks.sh`: the CI test scripts that compile a Swift file the branch changed, plus `bash -n` and shellcheck on changed scripts. A failure goes back to Claude once. If it still fails on the next stop, or a check was skipped, the user sees a warning. The full app build is left to `build.sh` and CI.
