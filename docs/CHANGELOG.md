# Changelog

Newest first. Dates are commit dates on `main`, except the design-history entry.

## 2026-12-28 - Paste keeps dictated text private and waits for slow apps
- Why: every dictation could sync to other Apple devices and be stored by clipboard managers. The old clipboard also came back after one second, so a busy app could paste that instead of the dictation.
- Dictated text now stays on this Mac's clipboard and is marked temporary. **Copy text** still makes an ordinary copy.
- The text is handed over only when something reads it. Unread text stays up to three seconds, and a paste nothing read now says so instead of "Paste sent". A read alone never counts as an insertion.
- Command-X, C, V and A now work in LocalFlow's own editors, which had no Edit menu behind them.

## 2026-12-28 - Cleanup stops changing what was said
- Why: cleanup matched words without looking at the clause around them. "I'm not free Monday, sorry, Tuesday works" pasted as "I'm not free Tuesday works", and 53 of 93 ordinary test sentences came back changed.
- A spoken correction now applies only when the words after the cue are a replacement value or a restated phrase. Repeated words are removed only where the words around them show a stutter, and number sequences never are.
- Decimals, `.env`-style names and abbreviations such as "p.m." are no longer split. Statements such as "When I get home I will call you" no longer gain a question mark.
- Added `Tests/ordinary-sentences.txt`, sentences that must come back unchanged. The cost: some real corrections and stutters now stay as spoken.
- The published benchmark predates this change (`cleanup-v3`).

## 2026-12-22 - Stop hook warnings
- Why: a live test showed two silent gaps. After blocking once, the Stop hook skipped its checks on the next stop, and a missing tool or environment skipped them with no visible message.
- The next stop now runs the checks again. It never blocks twice in a row, so it cannot loop, but the user sees a warning if a check still fails or was skipped.

## 2026-12-22 - Codex follows the Claude rules
- Why: Codex had none of this repository's own deny rules or end-of-turn checks.
- Codex now follows the same rules as Claude: `.codex/config.toml` runs `.claude/hooks/codex-guard.py`, which applies the deny list in `.claude/settings.json`, and the same Stop checks.
- Replaced em dashes in prose, comments and headings.

## 2026-12-21 - Shared Claude settings and Stop hook
- Why: without a `CLAUDE.md`, Claude Code never loaded `AGENTS.md`, and nothing stopped a turn from ending with failing tests.
- Added `CLAUDE.md`, `.claude/settings.json` and a Stop hook that runs only the tests a changed Swift file affects.
- `.gitignore` covers scrap, personal agent files and local databases itself instead of relying on a global ignore file.

## 2026-12-01 - Prepare for public release
- Fixed the README CI badge URL to match the repository name.
- Added NOTICE.md (FluidAudio, Parakeet model, Wispr Flow trademark note) and linked it from the README license section.
- Added a README demo placeholder and a one-paragraph statement of why the project matters.
- Removed the `design/` mockups (some showed a stale Fn shortcut) and the docs links to them and to two pages that do not exist.

## 2026-11-28 - Public release preparation
- Added measured results, a README, CI, an MIT license and a scripted real-voice benchmark.
- Published benchmark results contain numbers only; audio, transcripts and clip IDs stay in git-ignored `local-data/`.

## 2026-11-19 - Benchmark results and LLM-repair decision
- Recorded the first published benchmark run (Apple Dictation, Parakeet, Parakeet with name boosting) on 31 held-out real dictations and 49 synthetic clips.
- Evaluated on-device language-model repair of ambiguous spoken corrections (Apple's model, Qwen3 0.6B): too many wrong edits and too slow, so rules-only cleanup stays.
- The repair-model benchmark reads paths from `$HOME` instead of a fixed location.

## 2026-11-11 - Daily-driver feature branch (PR #1)
- Added the Parakeet v2 recognizer, vocabulary name repair, guarded name boosting, and replay benchmark harnesses with a held-out set that is gated behind an explicit flag.
- Added an opt-in dictation archive and learning from the user's fixes (suggestions, applied only after review). Reviews tightened consent, path handling, multiword numbers and negation restarts; dotted numbers are no longer rewritten as times.
- Shortcut moved from Fn/Globe to Right Option (Globe is left to macOS); hands-free is Right Option + Command; the indicator shows on the display of the dictation target.
- Builds are signed with a stable identity so Accessibility permission survives rebuilds; session events are logged; back-to-back dictations are separated by one space; final punctuation is restored after other edits; Apple-only builds are supported.

## 2026-11-10 - Cleanup and replay benchmark
- Added deterministic transcript cleanup (fillers, stutters, spoken corrections, lists, file names), explicit user corrections, and the first replay benchmark.
- Initial LocalFlow baseline committed.

## 2026-11-06 - Design history (pre-commit work, folded from removed working docs)
- Initial build: a local menu-bar dictation app with a global shortcut, safe focused-app insertion and clipboard recovery. Stale-callback and partial-transcript protections were the main review focus.
- Seamless dictation: dictate into the field in use without opening the window. The destination is captured before the microphone opens and revalidated before pasting; direct Accessibility text writes were rejected because they can falsely report success; Return and Send are never simulated.
- Added a personal vocabulary (editable, owner-only file, bounded notes import) passed to the Apple recognizer as contextual strings; no fuzzy transcript substitution.
- Moved model preparation ahead of the recording gesture with one pre-warmed analyzer used once.
- UI: a quieter compact window (Dictation, Vocabulary, Setup tabs), a non-activating notch indicator that reports real microphone state, then a dark native-glass look with a tactile key cue and a restrained lime accent. Static mockups were design references only.
