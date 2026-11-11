# LocalFlow

Personal, local dictation for this Mac. Source: `~/Projects/LocalFlow`. Installed app: `/Applications/LocalFlow.app`.

## Talk into the field you are using

1. Click an editable text field in your destination app.
2. **Hold Fn / Globe**, wait for the notch indicator to say **Mic on**, and speak.
3. **Release Fn** to finish and insert there.

For hands-free recording, tap Fn quickly (under 0.3 seconds), then tap again to finish. **Escape** cancels. **Control–Shift–D** remains a toggle fallback. Fn combinations such as Fn–arrow pass through; turning a held Fn into a combination cancels a recording started by that hold. A Fn press while already recording finishes it, including if that press is subsequently used in a combination.

LocalFlow prepares one unused speech engine while idle, then uses it once for the next recording. The microphone remains off during preparation. The next engine is prepared after a recording finishes; sleep, locking, and vocabulary changes discard idle preparation. Immediate starts after launch or wake may still need to wait for preparation.

Dictation does not bring LocalFlow's window forward. The compact notch indicator cannot become key/main or take mouse input. It hides when idle and shows actual microphone use plus starting/finishing/result feedback. Confirmed delivery is brief; uncertain delivery and errors stay longer and remain visible in the window. Explicitly opening LocalFlow shows a dark native-glass window with the logo, tactile Fn key, readable transcript inset, lime Copy action, and three scrollable tabs: Dictation, Vocabulary, and Setup. The idle empty state offers guidance; real delivery results and errors remain visible. Setup shows the installed version. The menu bar also provides **Copy last transcript**. The last insertion result remains visible when you reopen LocalFlow, even after setup status refreshes.

**Test microphone…** deliberately records into LocalFlow for testing. It never inserts into another app. The last nonempty transcript remains available in memory for recovery. A new live transcript replaces it; there is no saved transcript history.

## Setup

Open **Setup** in LocalFlow:

- **Local speech model:** uses Apple's on-device `DictationTranscriber`. The English model was already present on this Mac and the real speech test passed. Download is an explicit button with confirmation, never automatic.
- **Microphone:** allow LocalFlow in macOS when requested by the setup button.
- **Insert into your apps:** enable LocalFlow in Privacy & Security → Accessibility. This permits destination inspection, insertion, and the Fn listener. A changed ad-hoc signature can require removing the older entry, adding `/Applications/LocalFlow.app` again, and reopening.
- **Fn / Globe:** if macOS still opens emoji or Apple Dictation, use Keyboard Settings and choose **Do Nothing** for the standalone Globe-key action. LocalFlow does not alter system preferences. Some external keyboards do not expose Fn to macOS; use the fallback shortcut.

Click **Refresh setup** after granting access. Missing permissions and unsupported destinations are reported before the microphone starts; automatic dictation no longer silently becomes a preview. Physical Fn operation and live editor insertion still require a check after permissions are enabled.

## Personal vocabulary

The **Vocabulary** tab starts with **70 canonical terms** researched from your second brain and projects: personal/sports names, project names, and distinctive technical terms. Edit one phrase per line, then **Save vocabulary**. Changes apply to the next recording. Emptying and saving the list removes vocabulary hints.

**Import from notes** performs an explicit, bounded local scan of selected title/name locations under `~/REDACTED` and `~/Projects`. It merges candidates into the editor, preserving your current terms; review and save to activate. It reads Markdown names and selected first titles, skips hidden/generated/dependency/archive/credential paths and symlinks, and does not collect note prose or infer replacement rules from aliases. It is intentionally a focused vocabulary scan, not an index of every file on the Mac. The current scanner finds 66 candidates; the initial curated set contains additional verified terms.

Up to **100 short phrases** are supported. Over-limit or invalid input produces an error instead of silently dropping terms. The local editable file is `~/Library/Application Support/LocalFlow/vocabulary.txt`, stored with owner-only permissions. Personal terms are not embedded in the application sources.

Saved terms are passed to `AnalysisContext.contextualStrings[.general]` before analysis. This is supported with `DictationTranscriber`; the earlier `SpeechTranscriber` engine was changed because its support for these hints was not established. Vocabulary biases recognition; it does not guarantee spelling or perform fuzzy transcript substitutions. A 70-term runtime context was read back successfully, and generated audio produced “LocalFlow” with its intended spelling. Real-voice accuracy improvements have not been measured.

## Insertion and privacy

- Audio is captured only after an explicit recording action, processed in memory by Apple's local speech engine, and never recorded to disk by LocalFlow. No account, API key, subscription, cloud transcription, analytics, or external runtime.
- Automatic insertion captures an external editable field and validates the app, exact field, protection, text, and selection again before delivery. Changed focus, caret, or content prevents insertion where the accessibility attributes are available. Password fields and unknown roles are rejected. Custom editors may need **Copy text**.
- LocalFlow requests Command–V in the captured process. Direct Accessibility text writes are not used: they can report success without changing an app-controlled editor. Where an exact expected text value can be computed, LocalFlow checks the destination after the paste; otherwise it reports delivery as unconfirmed. It never presses Return or Send, and never retries a paste automatically.
- Paste delivery snapshots existing clipboard items and restores them after the bounded delivery check, only if nobody changed the clipboard. Clipboard managers can observe temporary dictation text for every automatic insertion. A very slow destination or quitting during a pending paste can still race with restoration. **Copy text** intentionally replaces the clipboard.
- Errors, cancellation, stale callbacks, failed finalization, and changed targets cannot trigger automatic insertion. Sleep/lock cancel recording. Closing the preview window cancels preview recording; closing settings does not interrupt external dictation.
- Recording has a 120-second cap and an 8-second finalization timeout, scheduled in common run-loop modes so menu tracking cannot suspend them. Keyboard monitoring does not log keys. An unavailable/disabled Fn event tap is surfaced and requires refresh/reopen; the Carbon fallback remains available if it registers successfully.

The model is US English. There is no AI rewriting, translation, automatic launch at login, vocabulary training, or persistent transcript history. This is an independent personal app; no Wispr source was incorporated.

## Build and verification

Requires Apple silicon, macOS 26+, and installed Xcode/Swift. No downloaded dependencies.

```sh
cd ~/Projects/LocalFlow
bash test.sh
bash test-shortcut.sh
bash test-vocabulary.sh
bash test-insertion.sh
bash test-preparation.sh
bash test-ui.sh
bash test-indicator.sh
bash verify-speech.sh
bash build.sh
```

`build.sh` produces and ad-hoc signs `dist/LocalFlow.app`; it does not install or launch. The native UI tests use a model/microphone stub and render all three tabs. Insertion tests run without windows by default. `bash test-insertion.sh --native` explicitly opts into a disposable AppKit fixture and private pasteboard; it changes test-window focus and requires Accessibility. The native fixture is not run when computer interaction is disallowed. The preparation tests exercise idle caching, cancellation, ownership, and vocabulary changes without microphone capture. The speech test compares cold setup with an idle-prewarmed handoff, then transcribes a synthesized audio file through the prepared engine without microphone capture or downloads.

The app supports `--diagnostics`, `--smoke-test`, and `--reopen-test`. Shell diagnostics can inherit a different macOS permission context from the actual GUI app; use the GUI Setup statuses for your installed app.

Build outputs and backups stay in `.build` and `dist`. Machine-specific verification and vocabulary research logs, when present, stay local under `docs/`.

[Implementation scope](docs/seamless-dictation.md)

[Apple DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber) · [Apple contextual vocabulary](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)

[Glass UI design reference](design/ui-direction-v3-glass.png) · [UI design notes](docs/ui-design.md) · [Logo](Resources/LocalFlow.png)
