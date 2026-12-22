#!/usr/bin/env bash
# Stop: run the CI test scripts that compile a Swift file this branch changes, four at a time, and
# lint changed shell scripts. The full app build stays in build.sh and CI. Exit 2 sends Claude back.
set -u

command -v jq >/dev/null 2>&1 || { echo "stop checks skipped: install jq (brew install jq)" >&2; exit 0; }
[ "$(jq -r '.stop_hook_active // false' 2>/dev/null)" = "true" ] && exit 0

cd "${CLAUDE_PROJECT_DIR:-$(dirname "$0")/../..}" || exit 0

# Diffing against HEAD alone would skip a change committed before Stop.
if ! base=$(git merge-base HEAD origin/main 2>/dev/null); then
  base=HEAD
  echo "stop checks: no origin/main merge base, checking uncommitted changes only" >&2
fi
# Changed files that still exist, committed or not, whose path matches the pattern.
changed() {
  { git diff --name-only "$base"; git ls-files --others --exclude-standard; } 2>/dev/null |
    grep -E "$1" | sort -u | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done
}
fail() { { echo "Stop check failed: $1. Last 40 lines:"; printf '%s\n' "$2" | tail -n 40; } >&2; exit 2; }

# Each test script names the sources it compiles, so a changed file name finds its tests.
names=$(changed '^((Sources|Tests)/.*\.swift|test[^/]*\.sh)$' | sed 's#.*/##; s/\./\\./g' | paste -sd '|' -)
if [ -n "$names" ] && command -v xcrun >/dev/null 2>&1; then
  tests=""
  # The CI list: test-indicator-fullscreen.sh and verify-speech.sh take over the screen or need the model.
  for t in test.sh test-shortcut.sh test-vocabulary.sh test-insertion.sh test-preparation.sh \
    test-cleanup.sh test-archive.sh test-finishing.sh test-ui.sh test-indicator.sh; do
    if printf '%s\n' "$t" | grep -qxE "$names" || grep -qE "(^|[^A-Za-z])($names)" "$t"; then tests="$tests$t"$'\n'; fi
  done
  logs=$(mktemp -d)
  trap 'rm -rf "$logs"' EXIT
  # shellcheck disable=SC2016 # $1 and $2 belong to the inner shell
  printf '%s' "$tests" | xargs -P 4 -I{} bash -c 'bash "$1" >"$2/$1.log" 2>&1 || echo "$1" >>"$2/failed"' _ {} "$logs"
  if [ -f "$logs/failed" ]; then
    first=$(head -n 1 "$logs/failed")
    fail "$(paste -sd ' ' "$logs/failed") (showing $first)" "$(cat "$logs/$first.log")"
  fi
fi
while IFS= read -r f; do
  [ -n "$f" ] || continue
  out=$(bash -n "$f" 2>&1) || fail "bash -n $f" "$out"
  if command -v shellcheck >/dev/null 2>&1; then
    out=$(shellcheck "$f" 2>&1) || fail "shellcheck $f" "$out"
  fi
done <<<"$(changed '\.sh$')"
exit 0
