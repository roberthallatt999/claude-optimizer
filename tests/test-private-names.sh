#!/usr/bin/env bash
# test-private-names.sh — this repo is public, so no tracked file may name an employer, a client
# or one of their sites or servers. The names themselves can't be listed here: they live in
# ~/.config/ai-config/private-names (one extended regular expression per line, # for comments).
# Without that file, as in CI, only the generic check runs.
#
# Usage: tests/test-private-names.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAMES="${AI_CONFIG_PRIVATE_NAMES:-$HOME/.config/ai-config/private-names}"
PASS=0
FAIL=0
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

# report <name> <matching file:line list>: passes when the list is empty.
report() {
  if [[ -z "$2" ]]; then echo -e "${GREEN}PASS${NC} $1"; PASS=$((PASS + 1))
  else echo -e "${RED}FAIL${NC} $1"; sed 's/^/    /' <<< "$2" | head -20; FAIL=$((FAIL + 1)); fi
}

cd "$SCRIPT_DIR" || exit 1

# Someone's home folder in a doc or script is a leftover. Example users (x, you, me…) are fine.
hits=$(git grep -nIoE '/(Users|home)/[a-z][a-z0-9_-]+' -- . ':!superpowers' \
  | grep -vE '/(Users|home)/(x|me|you|yourname|user|username|name|dev|jane|sam|node|vscode|runner|someone|other|linuxbrew|alice|bob|u|proj)$')
report "no real home folders in tracked files" "$hits"

if [[ -f "$NAMES" ]]; then
  patterns=$(mktemp)
  trap 'rm -f "$patterns"' EXIT
  grep -vE '^[[:space:]]*(#|$)' "$NAMES" > "$patterns"
  report "no private names in tracked files" \
    "$(git grep -nIiE -f "$patterns" -- . ':!superpowers' | cut -d: -f1,2)"
  report "no private names in file names" "$(git ls-files | grep -iE -f "$patterns")"
else
  echo "  (no $NAMES: private names not checked)"
fi

echo ""
echo "  PASS: $PASS"
echo "  FAIL: $FAIL"
[[ $FAIL -eq 0 ]]
