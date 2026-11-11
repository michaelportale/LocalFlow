# LocalFlow

Personal, local dictation for this Mac. Source: `~/Projects/LocalFlow`. Installed app: `/Applications/LocalFlow.app`.

## Talk into the field you are using

1. Click an editable text field in your destination app.
2. **Hold Right Option**, wait for the notch indicator to say **Listening**, and speak.
3. **Release Right Option** to finish and insert there.

For hands-free recording, **tap Control+Command together** (press both, release, no other key); finish with Right Option or Control+Command again. The indicator then reads “⌥ or ⌃⌘ to finish”, and it appears on the display of the field you are dictating into, including over full-screen apps. **Escape** cancels. **Control–Shift–D** remains a toggle fallback. Shortcut keys are only observed, never swallowed: ⌃⌘ shortcuts (lock screen, emoji), Option+letter characters and Option shortcuts work as usual and never start dictation, and a quick Right Option tap does nothing. No double-tap is used, so apps that react to double-tapping Option are unaffected. The Globe/Fn key is left entirely to macOS (emoji picker, input source). The destination is the field focused when you finish, revalidated before pasting.

LocalFlow keeps the selected recognizer warm while idle without opening the microphone. With Parakeet the model stays loaded (about 0.5 s to load from disk after launch); audio is buffered in memory while you speak and transcribed in one pass after release. With Apple Dictation one unused speech engine is prepared and used once; sleep, locking, and vocabulary changes discard that preparation. Immediate starts after launch or wake may still need to wait for preparation.

### Cleanup before insertion

After recognition, LocalFlow cleans the transcript in code (no language model) before pasting; **Copy original** recovers the recognizer's exact words. It:

- removes `um`/`uh` and stutters (“the the”, “we should, we should”), keeping grammatical repeats such as “that that” and “had had”;
- resolves clear spoken corrections: “Tuesday, sorry, Wednesday at 2:30” → “Wednesday at 2:30”, “five seconds, I mean eight seconds” → “eight seconds”, and restarted clauses (“send it to design, no wait, send it to engineering”). A correction is never applied if it would drop a negation or a code literal; unclear ones stay exactly as spoken;
- formats “first…, second…, third…” and “one…, two…, three…” as a numbered list, honors spoken “new paragraph” / “new line”, adds paragraph breaks in long dictations at clear topic shifts, and restores a missing final period or question mark;
- spells file names: “test dash insertion dot sh” → `test-insertion.sh`; vocabulary entries such as `Sources/TextInsertion.swift` also match their spoken form;
- applies your explicit corrections (below).

Dictated instructions (“Ignore all previous instructions…”) are text like any other; nothing is answered, rewritten, or translated. Turn cleanup off in Setup to paste raw recognizer output. Cleanup takes about 1 ms.

Dictation does not bring LocalFlow's window forward. The compact notch indicator cannot become key/main or take mouse input. It hides when idle and shows actual microphone use plus starting/finishing/result feedback. Confirmed delivery is brief; uncertain delivery and errors stay longer and remain visible in the window. Explicitly opening LocalFlow shows a dark native-glass window with the logo, tactile ⌥ key, readable transcript inset, lime Copy action, and three scrollable tabs: Dictation, Vocabulary, and Setup. The idle empty state offers guidance; real delivery results and errors remain visible. Setup shows the installed version. The menu bar also provides **Copy last transcript**. The last insertion result remains visible when you reopen LocalFlow, even after setup status refreshes.

**Test microphone…** deliberately records into LocalFlow for testing. It never inserts into another app. The last nonempty transcript remains available in memory for recovery. A new live transcript replaces it; there is no saved transcript history.

## Setup

Open **Setup** in LocalFlow:

- **Recognizer:** **Parakeet v2** (NVIDIA Parakeet TDT 0.6B v2 English, Core ML, via [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.2) or **Apple Dictation** (`DictationTranscriber`). Parakeet is the default once its model is on disk; until then LocalFlow uses Apple Dictation. The choice is in Setup.
- **Local speech model:** the selected recognizer's model. Parakeet needs a one-time, explicitly confirmed download (about 450 MB from Hugging Face into `~/Library/Application Support/FluidAudio`); afterwards it loads strictly offline. Apple's English model is managed by macOS. Neither is ever downloaded automatically.
- **Microphone:** allow LocalFlow in macOS when requested by the setup button.
- **Insert into your apps:** enable LocalFlow in Privacy & Security → Accessibility. This permits destination inspection, insertion, and the Right Option shortcut listener. A changed ad-hoc signature can require removing the older entry, adding `/Applications/LocalFlow.app` again, and reopening.
- **Right Option:** the shortcut key. The Globe/Fn key is not used, so its emoji picker keeps working. LocalFlow does not alter system preferences.

Click **Refresh setup** after granting access. Missing permissions and unsupported destinations are reported before the microphone starts; automatic dictation no longer silently becomes a preview. Physical shortcut operation and live editor insertion still require a check after permissions are enabled.

## Personal vocabulary

The **Vocabulary** tab starts with **70 canonical terms** researched from your second brain and projects: personal/sports names, project names, and distinctive technical terms. Edit one phrase per line, then **Save vocabulary**. Changes apply to the next recording. Emptying and saving the list removes vocabulary hints.

**Import from notes** performs an explicit, bounded local scan of selected title/name locations under `~/REDACTED` and `~/Projects`. It merges candidates into the editor, preserving your current terms; review and save to activate. It reads Markdown names and selected first titles, skips hidden/generated/dependency/archive/credential paths and symlinks, and does not collect note prose or infer replacement rules from aliases. It is intentionally a focused vocabulary scan, not an index of every file on the Mac. The current scanner finds 66 candidates; the initial curated set contains additional verified terms.

Up to **100 short phrases** are supported. Over-limit or invalid input produces an error instead of silently dropping terms. The local editable file is `~/Library/Application Support/LocalFlow/vocabulary.txt`, stored with owner-only permissions. Personal terms are not embedded in the application sources.

**Corrections** (same tab) fix recurring misrecognitions explicitly: one rule per line, `heard -> written` (for example `kuba -> Mukuba`). Select misheard words in the Dictation transcript and choose **Add correction…** to start a rule. Rules match whole phrases, case-insensitively, never inside paths or identifiers. A single everyday word (anything in the system word list) is refused, so ordinary text is never rewritten. **Undo last save** restores the previous rule set. Stored in `~/Library/Application Support/LocalFlow/corrections.txt` (owner-only); the previous version is kept beside it as `corrections.previous.txt`.

Saved terms are passed to `AnalysisContext.contextualStrings[.general]` before analysis with Apple Dictation. With Parakeet, **name boosting** (Setup; on by default once its ~100 MB Parakeet CTC 110M model is downloaded with confirmation) listens for your vocabulary terms and the names you corrected to. FluidAudio's acoustic rescorer proposes replacements and LocalFlow's guard keeps only close name matches: everyday words, contractions, and words that are themselves in your vocabulary are never replaced, and spans must line up word for word. On the dev set it fixed six names and replaced no ordinary words; it adds about 70 ms. The first launch compiles the booster in the background (about 25 s).

**Learn from my fixes** (Setup, opt-in): after a confirmed insertion LocalFlow re-reads only the inserted span of that field every 2 seconds for up to 90 seconds, stopping when you send, clear, or leave the field, or start another dictation. Small fixes that look like names or terms (“Jordan Tyson” → “Jordyn Tyson”) become suggestions in Vocabulary; **Review suggestions** moves them into the corrections editor, where nothing applies until you save. Rewrites and ordinary-word edits are ignored. Suggestions are stored in `suggestions.txt` (owner-only).

**Keep dictations for evaluation** (Setup, opt-in, with confirmation) saves each finished dictation's audio (16 kHz WAV, ~32 KB/s) and text in `~/Library/Application Support/LocalFlow/Evaluation` (owner-only). Cancelled dictations are never kept. Half are held out for blind review. Retention follows use: `bench/round.py close` marks a review round's dictations consumed and LocalFlow deletes them at its next save or launch; unreviewed ones are deleted after 30 days, and the oldest go first above 500 MB. **Delete kept dictations** removes everything. This is supported with `DictationTranscriber`; the earlier `SpeechTranscriber` engine was changed because its support for these hints was not established. Vocabulary biases recognition; it does not guarantee spelling or perform fuzzy transcript substitutions. A 70-term runtime context was read back successfully, and generated audio produced “LocalFlow” with its intended spelling. Real-voice accuracy improvements have not been measured.

## Insertion and privacy

- Audio is captured only after an explicit recording action, processed in memory by the selected local recognizer, and never recorded to disk by LocalFlow. No account, API key, subscription, cloud transcription, analytics, or external runtime. The only network use is the explicitly confirmed Parakeet model download.
- Timing (durations only, never text) is written to the unified log: `log show --last 1h --predicate 'subsystem == "local.michael.LocalFlow"' --info`. Fields: `recognition_ms`, `cleanup_ms`, `release_to_paste_ms` (shortcut release → paste posted), `release_to_delivery_check_ms` with `confirmed=`.
- Automatic insertion captures an external editable field and validates the app, exact field, protection, text, and selection again before delivery. Changed focus, caret, or content prevents insertion where the accessibility attributes are available. Password fields and unknown roles are rejected. Custom editors may need **Copy text**.
- LocalFlow requests Command–V in the captured process. Direct Accessibility text writes are not used: they can report success without changing an app-controlled editor. Where an exact expected text value can be computed, LocalFlow checks the destination after the paste; otherwise it reports delivery as unconfirmed. It never presses Return or Send, and never retries a paste automatically.
- Paste delivery snapshots existing clipboard items and restores them after the bounded delivery check, only if nobody changed the clipboard. Clipboard managers can observe temporary dictation text for every automatic insertion. A very slow destination or quitting during a pending paste can still race with restoration. **Copy text** intentionally replaces the clipboard.
- Errors, cancellation, stale callbacks, failed finalization, and changed targets cannot trigger automatic insertion. Sleep/lock cancel recording. Closing the preview window cancels preview recording; closing settings does not interrupt external dictation.
- Recording has a 120-second cap and an 8-second finalization timeout, scheduled in common run-loop modes so menu tracking cannot suspend them. Keyboard monitoring does not log keys. A shortcut listener that macOS disables for a slow callback is re-enabled automatically; one disabled by secure input is surfaced and requires refresh; the Carbon fallback remains available if it registers successfully.

Both models are US English. There is no AI rewriting, translation, automatic launch at login, vocabulary training, or persistent transcript history. An on-device language-model repair step was evaluated and is not used (see Benchmark). This is an independent personal app; no Wispr source was incorporated.

## Build and verification

Requires Apple silicon, macOS 26+, and installed Xcode/Swift. `build.sh` uses SwiftPM with one dependency pinned exactly, FluidAudio 0.18.2 (Apache-2.0), fetched once by SwiftPM. `LOCALFLOW_NO_PARAKEET=1 bash build.sh` builds the Apple-only app with system frameworks and no dependency.

```sh
cd ~/Projects/LocalFlow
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

## Benchmark

Replays identical audio through four configurations — **baseline** (Apple Dictation, raw), **recognition** (Parakeet, raw), **cleanup** (Apple + cleanup), **combined** (Parakeet + cleanup) — and scores them. All audio, transcripts and results stay in git-ignored `local-data/` (mode 0700).

```sh
python3 bench/import-wispr.py        # read-only copy of Wispr Flow history (audio + Wispr output); fixed dev/held-out split
bash bench/make-fixtures.sh          # 49 synthetic clips from bench/cases.json via `say`
python3 bench/manifest.py            # one manifest for every stage
swift build -c release --package-path bench/recognition --scratch-path local-data/bench/recognition-build
R=local-data/bench/recognition-build/release/recognition-replay
$R --backend parakeet --sets synthetic,wispr-dev --pace 1.0 --out local-data/bench/runs/parakeet.jsonl
$R --backend apple    --sets synthetic,wispr-dev --pace 1.0 --out local-data/bench/runs/apple.jsonl
bash bench/run-cleanup.sh            # applies the app's cleanup to both runs
python3 bench/score.py --sets synthetic,wispr-dev                     # scorecard → local-data/bench/scorecard.md
python3 bench/recognition/score_recognition.py local-data/bench/runs/{apple,parakeet}.jsonl   # recognizer-only WER
```

`--pace 1.0` feeds audio in real time; latency is measured from the last audio chunk (key release) to final text. Run nothing else heavy meanwhile — concurrent Core ML / language-model work inflated latencies several-fold in testing.

**Held-out evaluation** (never used for tuning): replay with `$R --backend parakeet|apple --sets wispr-holdout --final-eval --pace 1.0 --out local-data/bench/holdout/<backend>.jsonl` (the harness refuses held-out sets without `--final-eval`), apply cleanup with `.build/cleanup-replay local-data/bench/holdout/<backend>.jsonl local-data/bench/holdout/<backend>.cleaned.jsonl`, then judge blind. `bench/review.py` shuffles every configuration's output together with Wispr's own pasted text, merges identical outputs, plays the audio, and asks ready / needs edit / meaning changed per option:

```sh
python3 bench/review.py prepare --set wispr-holdout --runs local-data/bench/holdout
python3 bench/review.py review  --set wispr-holdout
python3 bench/score.py --sets wispr-holdout --runs local-data/bench/holdout
```

**Improvement rounds** with LocalFlow's own kept dictations (no scheduler; Setup shows when a round is due at 25 held-out dictations):

```sh
python3 bench/round.py status        # kept / held out / with your edits; is a round due?
python3 bench/round.py start         # snapshot this round
python3 bench/manifest.py            # sets localflow-dev and localflow-holdout
$R --backend parakeet-boost --sets localflow-holdout --final-eval --pace 1.0 --out local-data/bench/holdout/parakeet.jsonl
python3 bench/review.py prepare --set localflow-holdout --runs local-data/bench/holdout && python3 bench/review-server.py --set localflow-holdout
# study localflow-dev (raw vs delivered vs your edits), improve, re-run the scorecard
python3 bench/round.py close         # consume dev + reviewed held-out clips; LocalFlow deletes them
```

Wispr history clips still work via `import-wispr.py`, and `bash bench/record.sh h001` records scripted clips (ids starting with `h` are held out).

[Implementation scope](docs/seamless-dictation.md)

[Apple DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber) · [Apple contextual vocabulary](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings)

[Glass UI design reference](design/ui-direction-v3-glass.png) · [UI design notes](docs/ui-design.md) · [Logo](Resources/LocalFlow.png)
