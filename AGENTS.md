# Agent rules

These apply to every agent, local or cloud. Keep this file under 40 lines; it is rules, not notes.

## Where things go
- Plans, specs, handoffs, ideation, reviews and other working notes go in `.work/` (git-ignored). This overrides any skill's default, including `docs/superpowers/`. Never put them in `docs/` or the repo root.
- `docs/` holds only `ARCHITECTURE.md`, `CHANGELOG.md` (dated, append-only history of progress and decisions) and `adr/` where it exists. Update them when work lands; add nothing else to `docs/` unless asked.
- Never commit agent state or rule files other than this one: `CLAUDE.md`, `.claude/`, `.codex/`, `.serena/`, `.impeccable/`, `.superpowers/`, `.agents/`.

## Privacy
- Never commit personal information: real names, emails, phone numbers, account or league IDs, friends' names, transcripts, health data, or absolute home-folder paths. Use placeholders and synthetic fixtures.
- Never commit secrets. Read them from the environment; keep `.env*` out of git.
- Commit as a GitHub noreply address, never a personal email.
- Commits are privacy-checked (secrets, personal denylist, docs paths). If a check fails, fix the content; never bypass it.

## This project
- Native macOS dictation app (Swift/AppKit, Apple silicon, macOS 26+). Build: `bash build.sh` (writes `dist/LocalFlow.app`; `LOCALFLOW_NO_PARAKEET=1` skips the one FluidAudio dependency). Tests: `bash test.sh` plus the other `test-*.sh` listed in `.github/workflows/ci.yml`; run the ones for the area you changed.
- Preserve: audio and transcripts stay on device; never paste into a stale or changed field; never synthesize Return or Send; cleanup only deletes or reorders the speaker's words.
- Never tune on `wispr-holdout` or `h*` recordings (final evaluation set). `bench/` holds numbers and synthetic data only; real audio and transcripts live in git-ignored `local-data/`.
- `bench/results/<date>/` is numbers only: no transcript text, clip IDs or paths.
- Overview in `README.md`, user manual in `docs/usage.md`, design in `docs/ARCHITECTURE.md`.
