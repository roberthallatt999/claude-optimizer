#!/usr/bin/env bash
#
# install-statusline.sh
# Show prompt-cache hit rate, context size and session cost at the bottom of every Claude Code
# session on this machine.
#
# Claude Code caches the prompt prefix on its own, so the only thing to set up is seeing whether
# it works: a miss shows as a slow, expensive turn, and nothing in the default UI says why. This
# registers scripts/statusline.sh (in this repo, so a git pull updates it) as the user-level
# statusLine in ~/.claude/settings.json. It never replaces a status line you already have: if
# one is configured and it isn't ours, nothing changes and the script says so. --force replaces
# it (the old value is in the backup).
#
# ~/.claude/settings.json is backed up to ~/.claude/backups/ before any change.
#
# Usage:
#   scripts/install-statusline.sh            # install or repoint (idempotent)
#   scripts/install-statusline.sh --force    # replace a status line that isn't ours
#   scripts/install-statusline.sh --check    # report; exit 1 if not installed
#   scripts/install-statusline.sh --remove   # remove our statusLine (another one is left alone)
#
# AI_CONFIG_CLAUDE_DIR overrides ~/.claude (tests).

# Messages name ~/.claude literally, for the reader; nothing here relies on tilde expansion.
# shellcheck disable=SC2088
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLAUDE_DIR="${AI_CONFIG_CLAUDE_DIR:-$HOME/.claude}"
SETTINGS="$CLAUDE_DIR/settings.json"
SCRIPT="$ROOT/scripts/statusline.sh"

GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; NC=$'\033[0m'
ok()   { echo -e "  ${GREEN}✓${NC} $*"; }
note() { echo -e "  ${YELLOW}○${NC} $*"; }

command -v jq >/dev/null 2>&1 || { echo "install-statusline: jq is required" >&2; exit 1; }

current_command() {
  [[ -f "$SETTINGS" ]] || return 0
  jq -r '.statusLine.command // empty' "$SETTINGS" 2>/dev/null
}

# Ours: any statusline.sh under a claude-optimizer checkout (the repo may have moved).
is_ours() { [[ "$1" == *"/scripts/statusline.sh" ]]; }

backup_settings() {
  mkdir -p "$CLAUDE_DIR/backups"
  [[ -f "$SETTINGS" ]] && cp -p "$SETTINGS" "$CLAUDE_DIR/backups/settings-$(date +%Y%m%d-%H%M%S).json"
  return 0
}

write_settings() {   # <new json>
  local current="{}"
  [[ -f "$SETTINGS" ]] && current="$(cat "$SETTINGS")"
  if [[ "$(jq -S -c . <<< "$current")" == "$(jq -S -c . <<< "$1")" ]]; then return 1; fi
  backup_settings
  mkdir -p "$CLAUDE_DIR"
  printf '%s\n' "$1" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
}

install() {   # [force]
  local base="{}" cur updated
  [[ -x "$SCRIPT" ]] || chmod +x "$SCRIPT"
  if [[ -f "$SETTINGS" ]]; then
    base="$(cat "$SETTINGS")"
    jq empty <<< "$base" 2>/dev/null || { echo "install-statusline: $SETTINGS is not valid JSON; nothing changed" >&2; exit 1; }
  fi
  cur="$(current_command)"
  if [[ -n "$cur" ]] && ! is_ours "$cur" && [[ "${1:-}" != force ]]; then
    note "A status line is already configured (${cur}); left alone. Re-run with --force to replace it."
    return 0
  fi
  if [[ "$cur" == "$SCRIPT" ]]; then
    ok "Status line already points at this repo's statusline.sh"
    return 0
  fi
  updated="$(jq --arg c "$SCRIPT" '.statusLine = {type: "command", command: $c}' <<< "$base")"
  if write_settings "$updated"; then
    if [[ -n "$cur" ]]; then
      ok "Status line now runs $SCRIPT (previous command kept in ~/.claude/backups/)"
    else
      ok "Status line installed: cache hit rate, context size and cost appear at the bottom of each session"
    fi
  fi
}

check() {
  local cur
  cur="$(current_command)"
  if [[ "$cur" == "$SCRIPT" ]]; then ok "Status line runs this repo's statusline.sh"; return 0; fi
  if [[ -n "$cur" ]] && is_ours "$cur"; then note "Status line points at another checkout: $cur (re-run to repoint)"; return 1; fi
  if [[ -n "$cur" ]]; then note "A different status line is configured: $cur"; return 1; fi
  note "No status line configured"
  return 1
}

remove() {
  local cur updated
  cur="$(current_command)"
  if [[ -z "$cur" ]]; then note "No status line configured"; return 0; fi
  if ! is_ours "$cur"; then note "The configured status line isn't ours ($cur); left alone"; return 0; fi
  updated="$(jq 'del(.statusLine)' "$SETTINGS")"
  write_settings "$updated" && ok "Status line removed (backup in ~/.claude/backups/)"
  return 0
}

case "${1:-}" in
  "")       install ;;
  --force)  install force ;;
  --check)  check ;;
  --remove) remove ;;
  *) sed -n '/^# Usage:/,/^# AI_CONFIG/p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
