# Using LocalFlow

The full manual: shortcuts, cleanup rules, setup, vocabulary, privacy, and build details. The overview and measured results are in the [README](../README.md).

## Talk into the field you are using

1. Click an editable text field in your destination app.
2. **Hold Right Option**, wait for the notch indicator to say **Listening**, and speak.
3. **Release Right Option** to finish and insert there.

For hands-free recording, press **Right Option + Command** together (either order) and let go with no other key; tap Right Option to finish. The indicator then reads “tap ⌥ to finish”, and it appears on the display of the field you are dictating into, including over full-screen apps. **Escape** cancels. **Control–Shift–D** remains a toggle fallback. Shortcut keys are only observed, never swallowed: Option+letter characters and ⌥⌘ shortcuts (⌥⌘Esc, ⌥⌘D) work as usual and discard the provisional recording, and a quick Right Option tap does nothing. No double-tap is used, so apps that react to double-tapping Option are unaffected. The Globe/Fn key is left entirely to macOS (emoji picker, input source). The destination is the field focused when you finish, revalidated before pasting.

LocalFlow keeps the selected recognizer warm while idle without opening the microphone. With Parakeet the model stays loaded; audio is buffered in memory while you speak and transcribed in one pass after release. With Apple Dictation one unused speech engine is prepared and used once; sleep, locking, and vocabulary changes discard that preparation. Immediate starts after launch or wake may still need to wait for preparation.

### Cleanup before insertion

After recognition, LocalFlow cleans the transcript in code (no language model) before pasting; **Copy original** recovers the recognizer's exact words. It:

- removes `um`/`uh` and stutters (“the the”, “we should, we should”), keeping repeats that can be meant, such as “that that”, “turn it on on Monday”, “if I can help you, you should” and “one two one two”;
- resolves clear spoken corrections: “Tuesday, sorry, Wednesday at 2:30” → “Wednesday at 2:30”, “five seconds, I mean eight seconds” → “eight seconds”, and restarted clauses (“send it to design, no wait, send it to engineering”). A correction is never applied if it would drop a negation or a code literal; unclear ones stay exactly as spoken, including a cue followed by a new clause (“Monday, sorry, Tuesday works”);
- formats “first…, second…, third…” and “one…, two…, three…” as a numbered list, honors spoken “new paragraph” / “new line”, adds paragraph breaks in long dictations at clear topic shifts, and restores a missing final period or question mark;
- spells file names: “test dash insertion dot sh” → `test-insertion.sh`; vocabulary entries such as `Sources/TextInsertion.swift` also match their spoken form;
- applies your explicit corrections (below).

Dictated instructions (“Ignore all previous instructions…”) are text like any other; nothing is answered, rewritten, or translated. Turn cleanup off in Setup to paste raw recognizer output. Its measured time is in the [benchmark results](../bench/results/).

Dictation does not bring LocalFlow's window forward. The compact notch indicator cannot become key/main or take mouse input. It hides when idle and shows actual microphone use plus starting/finishing/result feedback. Confirmed delivery is brief; uncertain delivery and errors stay longer and remain visible in the window. Explicitly opening LocalFlow shows a dark native-glass window with the logo, tactile ⌥ key, readable transcript inset, lime Copy action, and three scrollable tabs: Dictation, Vocabulary, and Setup. The idle empty state offers guidance; real delivery results and errors remain visible. Setup shows the installed version. The menu bar also provides **Copy last transcript**. The last insertion result remains visible when you reopen LocalFlow, even after setup status refreshes.

**Test microphone…** deliberately records into LocalFlow for testing. It never inserts into another app. The last nonempty transcript remains available in memory for recovery. A new live transcript replaces it; there is no saved transcript history.

## Setup

Open **Setup** in LocalFlow:

- **Recognizer:** **Parakeet v2** (NVIDIA Parakeet TDT 0.6B v2 English, Core ML, via [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.2) or **Apple Dictation** (`DictationTranscriber`). Parakeet is the default once its model is on disk; until then LocalFlow uses Apple Dictation. The choice is in Setup.
- **Local speech model:** the selected recognizer's model. Parakeet needs a one-time, explicitly confirmed download (443 MB from Hugging Face into `~/Library/Application Support/FluidAudio`); afterwards it loads strictly offline. Apple's English model is managed by macOS. Neither is ever downloaded automatically.
- **Microphone:** allow LocalFlow in macOS when requested by the setup button.
- **Insert into your apps:** enable LocalFlow in Privacy & Security → Accessibility. This permits destination inspection, insertion, and the Right Option shortcut listener. A changed ad-hoc signature can require removing the older entry, adding `/Applications/LocalFlow.app` again, and reopening.
- **Right Option:** the shortcut key. The Globe/Fn key is not used, so its emoji picker keeps working. LocalFlow does not alter system preferences.

Click **Refresh setup** after granting access. Missing permissions and unsupported destinations are reported before the microphone starts; automatic dictation no longer silently becomes a preview. Physical shortcut operation and live editor insertion still require a check after permissions are enabled.

## Personal vocabulary

The **Vocabulary** tab holds the names and terms you want recognized: people, projects, distinctive technical words. Edit one phrase per line, then **Save vocabulary**. Changes apply to the next recording. Emptying and saving the list removes vocabulary hints.

**Import from notes** performs an explicit, bounded local scan of selected title/name locations under a notes folder in your home directory and `~/Projects`. The notes folder is `~/Notes` unless you set one with `defaults write local.michael.LocalFlow notesFolder "<folder name>"`, and the scan expects my layout (`Projects`, `Areas` and `Resources` folders inside it). It merges candidates into the editor, preserving your current terms; review and save to activate. It reads Markdown names and selected first titles, skips hidden/generated/dependency/archive/credential paths and symlinks, and does not collect note prose or infer replacement rules from aliases. It is intentionally a focused vocabulary scan, not an index of every file on the Mac.

Up to **100 short phrases** are supported. Over-limit or invalid input produces an error instead of silently dropping terms. The local editable file is `~/Library/Application Support/LocalFlow/vocabulary.txt`, stored with owner-only permissions. Personal terms are not embedded in the application sources.

**Corrections** (same tab) fix recurring misrecognitions explicitly: one rule per line, `heard -> written` (for example `kuba -> Mukuba`). Select misheard words in the Dictation transcript and choose **Add correction…** to start a rule. Rules match whole phrases, case-insensitively, never inside paths or identifiers. A single everyday word (anything in the system word list) is refused, so ordinary text is never rewritten. **Undo last save** restores the previous rule set. Stored in `~/Library/Application Support/LocalFlow/corrections.txt` (owner-only); the previous version is kept beside it as `corrections.previous.txt`.

Saved terms are passed to `AnalysisContext.contextualStrings[.general]` before analysis with Apple Dictation. With Parakeet, **name boosting** (Setup; on by default once its 98 MB Parakeet CTC 110M model is downloaded with confirmation) listens for your vocabulary terms and the names you corrected to. FluidAudio's acoustic rescorer proposes replacements and LocalFlow's guard keeps only close name matches: everyday words, contractions, and words that are themselves in your vocabulary are never replaced, and spans must line up word for word. Its measured latency cost and how often it changes a transcript are in the [benchmark results](../bench/results/); whether those changes are fixes has not been scored. The first launch compiles the booster in the background.

**Learn from my fixes** (Setup, opt-in): after a confirmed insertion LocalFlow re-reads only the inserted span of that field every second for up to 90 seconds, stopping when you send, clear, or leave the field, or start another dictation. Small fixes that look like names or terms (“Jordan Tyson” → “Jordyn Tyson”) become suggestions in Vocabulary; **Review suggestions** moves them into the corrections editor, where nothing applies until you save. Rewrites and ordinary-word edits are ignored. Suggestions are stored in `suggestions.txt` (owner-only).

**Keep dictations for evaluation** (Setup, opt-in, with confirmation) saves each finished dictation's audio (16 kHz WAV, ~32 KB/s) and text in `~/Library/Application Support/LocalFlow/Evaluation` (owner-only). Cancelled dictations are never kept. Half are held out for blind review. Retention follows use: `bench/round.py close` marks a review round's dictations consumed and LocalFlow deletes them at its next save or launch; unreviewed ones are deleted after 30 days, and the oldest go first above 500 MB. **Delete kept dictations** removes everything. This is supported with `DictationTranscriber`; the earlier `SpeechTranscriber` engine was changed because its support for these hints was not established. Vocabulary biases recognition; it does not guarantee spelling or perform fuzzy transcript substitutions. Real-voice accuracy improvements have not been measured.

## When a recording does not finish

If recognition fails or times out, or the Mac sleeps or locks while you speak, LocalFlow keeps that recording and says **Recording kept**. Choose **Retry** in the window, or **Retry last recording** in the menu, to transcribe it again with the recognizer selected in Setup. The words appear in the window for **Copy text**; Retry never pastes, because the original field may have changed.

- One recording is kept, in memory only. It stays until a retry has read it, another recording fails, or you quit LocalFlow. It is never saved to the evaluation folder.
- Canceling a recording yourself discards its audio. Recordings under half a second are not kept.
- If the microphone changes while you speak (for example, headphones disconnect), LocalFlow finishes with what it heard so far, inserts it as usual and shows **Recording ended early**. It does not continue on the new microphone.

## Insertion and privacy

- Audio is captured only after an explicit recording action, processed in memory by the selected local recognizer, and never recorded to disk by LocalFlow. No account, API key, subscription, cloud transcription, analytics, or external runtime. The only network use is the explicitly confirmed Parakeet model download.
- Timing (durations only, never text) is written to the unified log: `log show --last 1h --predicate 'subsystem == "local.michael.LocalFlow"' --info`. Fields: `recognition_ms`, `cleanup_ms`, `release_to_paste_ms` (shortcut release → paste posted), `release_to_delivery_check_ms` with `confirmed=`.
- Automatic insertion captures an external editable field and validates the app, exact field, protection, text, and selection again before delivery. Changed focus, caret, or content prevents insertion where the accessibility attributes are available. Password fields and unknown roles are rejected. Custom editors may need **Copy text**.
- LocalFlow requests Command–V in the captured process. Direct Accessibility text writes are not used: they can report success without changing an app-controlled editor. Where an exact expected text value can be computed, LocalFlow checks the destination after the paste; otherwise it reports delivery as unconfirmed. It never presses Return or Send, and never retries a paste automatically.
- Paste delivery snapshots existing clipboard items and restores them after the bounded delivery check, only if nobody changed the clipboard. Clipboard managers can observe temporary dictation text for every automatic insertion. A very slow destination or quitting during a pending paste can still race with restoration. **Copy text** intentionally replaces the clipboard.
- Errors, cancellation, stale callbacks, failed finalization, and changed targets cannot trigger automatic insertion. Sleep, screen lock and a lost shortcut stop the microphone, insert nothing and keep the recording. Closing the preview window cancels preview recording; closing settings does not interrupt external dictation.
- Recording has a 120-second cap and an 8-second finalization timeout, scheduled in common run-loop modes so menu tracking cannot suspend them. Keyboard monitoring does not log keys. A shortcut listener that macOS disables for a slow callback is re-enabled automatically; one disabled by secure input is surfaced and requires refresh; the Carbon fallback remains available if it registers successfully.

Both models are US English. There is no AI rewriting, translation, automatic launch at login, vocabulary training, or persistent transcript history. An on-device language-model repair step was evaluated and is not used (see the [benchmark results](../bench/results/)).

## Build and verification

Requires Apple silicon, macOS 26+, and installed Xcode/Swift. `build.sh` uses SwiftPM with one dependency pinned exactly, FluidAudio 0.18.2 (Apache-2.0), fetched once by SwiftPM. `LOCALFLOW_NO_PARAKEET=1 bash build.sh` builds the Apple-only app with system frameworks and no dependency.

```sh
bash test.sh
bash test-shortcut.sh
bash test-vocabulary.sh
bash test-insertion.sh
bash test-preparation.sh
bash test-cleanup.sh
bash test-finishing.sh
bash test-ui.sh
bash test-indicator.sh
bash test-indicator-fullscreen.sh   # opt-in: briefly puts a disposable window in full screen
bash verify-speech.sh
bash build.sh
dist/LocalFlow.app/Contents/MacOS/LocalFlow --replay some.wav --print-text   # shipped Parakeet + cleanup path, no microphone
```

`build.sh` produces and ad-hoc signs `dist/LocalFlow.app`; it does not install or launch. The native UI tests use a model/microphone stub and render all three tabs. Insertion tests run without windows by default. `bash test-insertion.sh --native` explicitly opts into a disposable AppKit fixture and private pasteboard; it changes test-window focus and requires Accessibility. The native fixture is not run when computer interaction is disallowed. The preparation tests exercise idle caching, cancellation, ownership, and vocabulary changes without microphone capture. The speech test compares cold setup with an idle-prewarmed handoff, then transcribes a synthesized audio file through the prepared engine without microphone capture or downloads.

The app supports `--diagnostics`, `--smoke-test`, and `--reopen-test`. Shell diagnostics can inherit a different macOS permission context from the actual GUI app; use the GUI Setup statuses for your installed app.

Build outputs and backups stay in `.build` and `dist`. Machine-specific verification and vocabulary research logs, when present, stay local under `docs/`.

[Apple DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber) · [Apple contextual vocabulary](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)

[Logo](../Resources/LocalFlow.png)
