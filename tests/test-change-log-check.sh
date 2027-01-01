#!/usr/bin/env bash
#
# Tests for change-log-check.sh. Each case runs in its own throwaway git repo.
# Usage: tests/test-change-log-check.sh

set -uo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/projects/common/hooks/change-log-check.sh"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failures=0
passes=0
count=0

new_repo() {
  count=$((count + 1))
  repo="$root/repo $count"          # the space is deliberate
  mkdir -p "$repo/.okf"
  cd "$repo" || exit 1
  git init -q .
  git config user.email test@example.com
  git config user.name Test
  git config commit.gpgsign false   # throwaway repos; the developer's signing key may be unavailable
  printf '# Log\n\n## 2026-01-01\n\n- First entry.\n' > .okf/log.md
  echo one > app.js
  printf 'ignored.txt\n' > .gitignore
  git add -A && git commit -qm start
}

run() {   # run <mode> [stop_hook_active]
  output=$(printf '{"stop_hook_active":%s}' "${2:-false}" | CLAUDE_PROJECT_DIR="$repo" bash "$script" "$1" 2>&1)
  status=$?
}

check() {   # check <description> <expected exit> [text expected in output; "" = no output]
  local ok=1
  [[ $status -eq $2 ]] || ok=0
  if [[ $# -ge 3 ]]; then
    if [[ -z "$3" ]]; then [[ -z "$output" ]] || ok=0; else [[ "$output" == *"$3"* ]] || ok=0; fi
  fi
  if [[ $ok -eq 1 ]]; then echo "PASS  $1"; passes=$((passes + 1)); else echo "FAIL  $1 (exit $status) $output"; failures=$((failures + 1)); fi
}

new_repo; run session-start;                        check "first run records a baseline quietly" 0 ""
run stop;                                           check "no changes: Claude may stop" 0 ""
echo two > app.js; run stop;                        check "unlogged edit is sent back" 2 "app.js"
run stop true;                                      check "second stop is let through with a warning" 0 "systemMessage"
run stop;                                           check "next turn asks again" 2 "app.js"
git commit -qam change; run stop;                   check "committing does not hide an unlogged edit" 2 "app.js"
run session-start;                                  check "a new session is told about it" 0 "app.js"
echo '- Changed app.js.' >> .okf/log.md; run stop;  check "a log entry clears it" 0 ""
git add -A; git commit -qm log; run stop;           check "committing logged work is not a change" 0 ""
echo three > app.js; run stop;                      check "an old entry does not cover a later edit" 2 "app.js"

new_repo; run session-start
echo x > "new file.txt"; run stop;                  check "new untracked file counts" 2 "new file.txt"
new_repo; run session-start
rm app.js; run stop;                                check "deleted file counts" 2 "app.js"
new_repo; run session-start
echo x > ignored.txt; run stop;                     check "ignored file does not count" 0 ""
new_repo; run session-start
echo two > app.js; printf '\n## 2026-01-02\n' >> .okf/log.md
run stop;                                           check "an empty heading is not an entry" 2 "app.js"
new_repo; run session-start
echo text > .okf/note.md; run stop;                 check "memory-only edits need no entry" 0 ""
new_repo; echo .okf/ >> .gitignore; git rm -rq --cached .okf; git commit -qam ignore; run session-start
echo two > app.js; run stop;                        check "works when .okf is gitignored: blocks" 2 "app.js"
echo '- Changed app.js.' >> .okf/log.md; run stop;  check "works when .okf is gitignored: clears" 0 ""
new_repo; run session-start
echo two > app.js; echo staged > other.js; git add other.js
before=$(git status --porcelain; git count-objects); run stop
after=$(git status --porcelain; git count-objects)
[[ "$before" == "$after" ]] || status=99;           check "staging area and object store untouched" 2 "other.js"
# A same-size edit within one second of staging: git can only spot it from the index timestamp.
new_repo; run session-start; git config core.trustctime false
echo two > app.js; touch -t 202601010000.00 app.js; git add app.js
echo six > app.js; touch -t 202601010000.00 app.js "$(git rev-parse --git-path index)"
echo '- Changed app.js.' >> .okf/log.md; run stop
grep -q "$(git hash-object app.js)" "$(git rev-parse --git-path change-log-check/files)" || status=99
                                                    check "same-second edit is hashed correctly" 0 ""
new_repo; rm .okf/log.md; run stop;                 check "project without a log is skipped" 0 ""
repo="$root/plain"; mkdir -p "$repo/.okf"; echo '# Log' > "$repo/.okf/log.md"
run stop;                                           check "folder outside git is skipped" 0 ""

echo
echo "change-log-check: $passes passed, $failures failed"
[[ $failures -eq 0 ]]
