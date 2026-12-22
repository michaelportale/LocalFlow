# Agent rules

These apply to every agent, local or cloud. Keep this file under 40 lines; it is rules, not notes.

## Where things go
- `.work/` = scrap: brainstorms, session notes, drafts. Git-ignored; it lives and dies with the session. This overrides any skill's default, including `docs/superpowers/`.
- `docs/` = real docs: `ARCHITECTURE.md`, `CHANGELOG.md` (dated, append-only history of progress and decisions), `docs/adr/`. Update them when work lands.
- `docs/plans/` = committed plans and handoffs meant for the next session or another agent. Dated filenames (`YYYY-MM-DD-topic.md`). Delete or move to `docs/adr/` once done.
- Commit shared agent files (`CLAUDE.md`, the repo-root `.claude/`). Never commit personal or machine files: `CLAUDE.local.md`, `.claude/settings.local.json`, `.claude/worktrees/`, `.claude/launch.json`, or other tools' run state (`.superpowers/`, caches). Shared tool config is committed: `.codex/config.toml`, `.serena/project.yml`, and Impeccable's `config.json`, `design.json` and `surfaces/`.

## Privacy
- Never commit personal information: real names, emails, phone numbers, account or league IDs, friends' names, transcripts, health data, or absolute home-folder paths. Use placeholders and synthetic fixtures.
- Never commit secrets. Read them from the environment; keep `.env*` out of git.
- Commit as a GitHub noreply address, never a personal email.
- Commits are privacy-checked (secrets, personal denylist, docs paths). If a check fails, fix the content; never bypass it.

## This project
- Native macOS dictation app (Swift/AppKit, Apple silicon, macOS 26+). Build: `bash build.sh` (writes `dist/LocalFlow.app`; `LOCALFLOW_NO_PARAKEET=1` skips the one FluidAudio dependency). Tests: `bash test.sh` plus the other `test-*.sh` listed in `.github/workflows/ci.yml`; run the ones for the area you changed. No formatter or linter for Swift.
- Preserve: audio and transcripts stay on device; never paste into a stale or changed field; never synthesize Return or Send; cleanup only deletes or reorders the speaker's words.
- Never tune on `wispr-holdout` or `h*` recordings (final evaluation set). `bench/` holds numbers and synthetic data only; real audio and transcripts live in git-ignored `local-data/`.
- `bench/results/<date>/` is numbers only: no transcript text, clip IDs or paths.
