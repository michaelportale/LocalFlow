# LocalFlow

[![CI](https://github.com/michaelportale/LocalFlow/actions/workflows/ci.yml/badge.svg)](https://github.com/michaelportale/LocalFlow/actions/workflows/ci.yml)

Hold a key, talk, and the text lands in the field you are typing in. A macOS dictation app where the audio and the transcript never leave the Mac.

Why it matters: cloud dictation sends your voice and text to a server. LocalFlow does the recognition and cleanup on-device and publishes measured latency and accuracy, including what it does not yet do well.

## Demo

<!-- demo GIF: record 20-30s of dictating into a text field -->

| | Result | n |
| --- | --- | --- |
| Key release to final text, default pipeline | 172 ms median on dictations of 15 s or less; 1.5 s on longer ones | 16 and 15 of my real dictations |
| Word error rate, recognizer only, scripted clips | 8.2% with the default, 24.1% with Apple Dictation | 49 clips, synthetic voices |
| Accuracy on a real voice | not measured yet | |

**Works today:** push-to-talk and hands-free dictation into other apps, two on-device recognizers, rule-based cleanup, and a personal vocabulary. I use it daily on one Mac (Apple silicon, macOS 26).
**Doesn't yet:** US English only, build from source only, slow on long dictations, and it has only run on my machine and in CI.

## Problem

I dictate a lot of messages and notes. I wanted three things at once:

- **Private.** No audio or text sent to a server, no account, no subscription.
- **Trustworthy about where text goes.** It must never paste into the wrong field, and never press Return or Send for me.
- **Less fixing afterwards.** Spoken text is full of "um", restarts ("Tuesday, sorry, Wednesday") and names the recognizer gets wrong.

## How it works

```text
hold Right Option   ->  check an editable text field has focus, then open the microphone
                        (audio stays in memory; nothing is saved unless you opt in)
release             ->  the field focused now is the destination
                    ->  recognizer, on device
                          Parakeet TDT 0.6B v2 (Core ML), or Apple's DictationTranscriber
                    ->  name boosting (optional)
                          a second small model proposes names from your vocabulary;
                          a guard keeps only close name matches, never everyday words
                    ->  cleanup, in plain code (no language model)
                          fillers, stutters, spoken corrections, numbered lists,
                          file names, your own correction rules
                    ->  re-check that field (still focused, same text and caret)
                    ->  paste, then restore the clipboard
```

The choices that matter:

- **Nothing leaves the Mac.** The only downloads are speech models, each after you confirm it. Audio is not written to disk unless you turn on the opt-in setting that keeps dictations for benchmarking.
- **Cleanup is deterministic.** It can only delete or reorder your words, apart from correction rules and vocabulary spellings you wrote yourself. It refuses a correction that would drop a negation or a code literal, and "Copy original" always recovers the recognizer's exact words.
- **Insertion is guarded.** The destination is the field focused when you release the key, so you can move to another field while speaking. It is re-checked just before pasting: if the focus, text or caret changed after release, nothing is pasted. Password fields are refused, and a cancel, an error or a late result never pastes.
- **A language model was tried and left out.** See the next section.

The full manual (shortcuts, every cleanup rule, vocabulary, privacy details) is in [docs/usage.md](docs/usage.md).

## Decision: no language-model repair

Rules can resolve "Tuesday, sorry, Wednesday". They leave ambiguous corrections as spoken. I tested whether a small on-device language model could handle those: 108 test sentences (65 from my own dictation history, 43 synthetic), with the app's own validator accepting or rejecting every proposed edit.

| Model | Correct repairs | Wrong repairs (of those, harmless) | Missed | Median time per sentence |
| --- | --- | --- | --- | --- |
| Apple's on-device model, prompt 1 | 0 | 4 (2) | 26 | 6.3 s |
| Apple's on-device model, prompt 2 | 1 | 15 (9) | 22 | 4.4 s |
| Apple's on-device model, prompt 3 | 5 | 30 (22) | 17 | 9.1 s |
| Qwen3 0.6B, 4-bit, via MLX | 1 | 1 (0) | 25 | 0.27 s |

The configuration that fixed the most got 5 right and 30 wrong of 108, at 9 seconds a sentence. Most of the wrong ones only deleted filler ("harmless" in the table), but 8 changed more than that, against 5 fixes. A dictation tool that quietly edits what you said loses your trust faster than one that leaves a "sorry" in, so nothing model-written ships. A few calls errored in each row (4 to 10 of 108). Three more Apple configurations errored on every call, so they have no result.

## Benchmarks

Measured on 19 November 2026 on a MacBook Pro (M1 Pro, 16 GB, macOS 26.5.1). These numbers come from [bench/results/2026-11-19](bench/results/2026-11-19/README.md), which lists conditions and model versions. The benchmark replays recorded audio in real time through a harness that mirrors the app's recognizer calls and uses its cleanup code.

**Speed on real dictation.** 31 of my own dictations (30.5 minutes), held out from tuning with one exception, described under Limits. Time is from key release to final text; the paste itself is not included.

| Recognizer | 15 s or less (n=16): median / 95th percentile | Over 15 s (n=15): median / 95th percentile | Slowest | Errors |
| --- | --- | --- | --- | --- |
| Parakeet + name boosting (the default) | 172 ms / 352 ms | 1,530 ms / 4,946 ms | 5,981 ms | 0 of 31 |
| Parakeet | 102 ms / 180 ms | 498 ms / 2,152 ms | 2,802 ms | 0 of 31 |
| Apple Dictation | 84 ms / 292 ms | 478 ms / 829 ms | 1,661 ms | 0 of 31 |

Apple is faster. Name boosting is the main cost: a median of 64 ms on short dictations and 914 ms on long ones, and it changed 5 of 3,156 words. Whether those 5 were fixes was not checked. Cleanup takes 0.6 ms at the median and 12.5 ms at most in the default pipeline.

**Accuracy on scripted clips.** 49 sentences read by macOS's built-in voices (4.3 minutes), covering names, code, numbers, spoken corrections and lists. They were used during development, so treat this as a regression test, not real-world accuracy.

| Recognizer | Error rate vs words spoken | Error rate vs text I want pasted, raw | Same, after cleanup | Scored correct after cleanup |
| --- | --- | --- | --- | --- |
| Parakeet + name boosting | 8.2% | 15.2% | 6.6% | 31 of 49 |
| Parakeet | 8.8% | 15.8% | 7.0% | 31 of 49 |
| Apple Dictation | 24.1% | 28.3% | 26.1% | 8 of 49 |

"Scored correct" means no word errors after ignoring case, most punctuation and number spelling, with every required literal present and the expected list or paragraph structure. It is not a character-for-character match. "Apple Dictation" everywhere here is Apple's `DictationTranscriber` API, called directly and given the same vocabulary hints, not the system Dictation feature.

The real recordings come from my own local Wispr Flow history: [bench/import-wispr.py](bench/import-wispr.py) copies it, read-only, so I can benchmark against dictation I had already done. The recordings and transcripts are not in this repo. Reproduction steps are in [bench/README.md](bench/README.md).

## Limits

- **Accuracy on a real voice is unmeasured.** The only accuracy numbers are from synthetic clips.
- **One speaker, one Mac, one day.** The speed numbers are my voice on my hardware, with the machine in light use rather than idle.
- **The held-out clips are not perfectly untouched.** An earlier review of their output turned up two cleanup bugs, a doubled final mark and a cut-off sentence made to look finished. I fixed both, then re-ran. The harness has since refused to run that set without an explicit flag.
- **Long dictations with name boosting are slow:** 1.5 s at the median over 15 seconds of speech, up to 6 s.
- **Pasting uses the clipboard.** A clipboard manager can see the text briefly, and editors that hide their contents from Accessibility may need the Copy button.
- **US English only, build from source only.** No notarized download, no auto-update, no launch at login.
- **The notes import is shaped around my own folder layout.**

## Running it

Needs an Apple silicon Mac, macOS 26 or later, and Xcode's command line tools.

```sh
bash build.sh                 # builds and signs dist/LocalFlow.app; does not install or launch it
open dist/LocalFlow.app
```

In the app's Setup tab, grant Microphone and Accessibility access, and (optionally) confirm the Parakeet download; until then it uses Apple Dictation. Then click into any text field, hold Right Option, speak, and release. `LOCALFLOW_NO_PARAKEET=1 bash build.sh` builds a version with no third-party dependency.

To try the pipeline without a microphone: `dist/LocalFlow.app/Contents/MacOS/LocalFlow --replay some.wav --print-text`.

Reproducing the benchmark is described in [bench/README.md](bench/README.md).

## Tests

[CI](.github/workflows/ci.yml) builds the app and runs these on every pull request and on `main`. None of them opens the microphone, a speech model or the network:

```sh
for t in test.sh test-shortcut.sh test-vocabulary.sh test-insertion.sh test-preparation.sh \
         test-cleanup.sh test-archive.sh test-finishing.sh test-ui.sh test-indicator.sh; do bash "$t"; done
```

Local only, not in CI:

- `verify-speech.sh` needs Apple's speech model.
- `test-indicator-fullscreen.sh` takes over a display.
- `test-insertion.sh --native` needs Accessibility permission and a real window.
- Everything under `bench/` that transcribes audio needs the models.
- The physical key and pasting into a third-party app are checked by hand.

## License

MIT. See [LICENSE](LICENSE). Third-party components and their licenses are listed in [NOTICE.md](NOTICE.md).
