#!/usr/bin/env bash
#
# change-log-check.sh — makes sure project changes get an entry in .okf/log.md.
#
# Usage (Claude Code hooks; the hook's JSON arrives on stdin):
#   change-log-check.sh session-start   SessionStart: tell Claude about changes nobody logged
#   change-log-check.sh stop            Stop: send Claude back once if changes have no log entry
#
# It keeps a list of file hashes from the last time the log was up to date, in the git
# directory: per clone, never committed. Comparing content instead of `git status` means a
# commit is not a change, and edits made outside Claude are noticed too.
#
# Does nothing outside a git repo or in a project without .okf/log.md. Needs only bash 3.2 and git.

set -uo pipefail

LOG_FILE=".okf/log.md"
MAX_FILES_LISTED=20

mode="${1:-}"
hook_input=$(cat)

cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
[[ -f "$LOG_FILE" ]] || exit 0
git_dir=$(git rev-parse --absolute-git-dir 2>/dev/null) || exit 0
state_dir="$git_dir/change-log-check"
work_dir=$(mktemp -d) || exit 0
trap 'rm -rf "$work_dir"' EXIT

# A broken check must be visible but must never trap the session.
give_up() {
  echo '{"systemMessage":"change-log-check could not run, so log entries were not checked this time."}'
  exit 0
}

# Hash every tracked and untracked file that git does not ignore, except the memory itself.
# Works on a copy of the index and a temporary object store, so the repo is left untouched.
take_snapshot() {
  local objects index
  objects=$(cd "$(git rev-parse --git-path objects)" && pwd) || return 1
  index=$(git rev-parse --git-path index)
  mkdir -p "$work_dir/objects" || return 1
  # -p matters: git uses the index timestamp to spot same-size edits made within one second.
  if [[ -f "$index" ]]; then cp -p "$index" "$work_dir/index" || return 1; fi
  (
    export GIT_INDEX_FILE="$work_dir/index" GIT_OBJECT_DIRECTORY="$work_dir/objects"
    export GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects"
    git add -A . 2>/dev/null && git ls-files -s -- . ':(exclude).okf' ':(exclude)MEMORY*.md'
  ) > "$1"
}

save_state() {
  mkdir -p "$state_dir" && cp "$work_dir/files" "$state_dir/files" && cp "$LOG_FILE" "$state_dir/log.md"
}

changed_files() {
  diff "$state_dir/files" "$work_dir/files" | sed -n 's/^[<>] [^	]*	//p' | LC_ALL=C sort -u
}

# A new bullet is what counts: reformatting the log or adding an empty heading does not.
log_has_new_entry() {
  grep -E '^[-*] +[^ ]' "$LOG_FILE" | grep -qvxF -f "$state_dir/log.md"
}

list_changes() {
  local total
  total=$(wc -l < "$work_dir/changed" | tr -d ' ')
  head -n "$MAX_FILES_LISTED" "$work_dir/changed" | sed 's/^/  /'
  if (( total > MAX_FILES_LISTED )); then echo "  … and $((total - MAX_FILES_LISTED)) more"; fi
}

take_snapshot "$work_dir/files" || give_up

# First run in this clone: there is nothing to compare with yet.
if [[ ! -f "$state_dir/files" || ! -f "$state_dir/log.md" ]]; then
  save_state || give_up
  exit 0
fi

changed_files > "$work_dir/changed"
if [[ ! -s "$work_dir/changed" ]] || log_has_new_entry; then
  save_state || give_up
  exit 0
fi

case "$mode" in
  session-start)
    echo "These files changed since the last entry in $LOG_FILE, possibly outside Claude:"
    list_changes
    echo "When you next work on this project, check the diff and git log and add an entry for them."
    ;;
  stop)
    # Already sent back once this turn. Let Claude stop, tell the developer, and keep the old
    # state so the next turn asks again.
    if grep -qE '"stop_hook_active"[[:space:]]*:[[:space:]]*true' <<< "$hook_input"; then
      echo '{"systemMessage":"Changes in this project still have no entry in .okf/log.md. Claude will be asked again next turn."}'
      exit 0
    fi
    {
      echo "These files changed but $LOG_FILE has no new entry:"
      list_changes
      echo
      echo "Before finishing, add a bullet under today's '## YYYY-MM-DD' heading in $LOG_FILE saying what"
      echo "changed, why, and the main files. Group related files in one bullet. Include changes you did"
      echo "not make, and say so. If a future session needs to know a decision, convention or known issue,"
      echo "also add or update its concept file and link it from .okf/index.md. Never record secret values."
    } >&2
    exit 2
    ;;
esac
exit 0
