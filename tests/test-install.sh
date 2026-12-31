#!/usr/bin/env bash
# test-install.sh — install.sh on a new computer: first run, a second run, no terminal, no jq.
# Everything happens in a throwaway HOME.
#
# Usage: tests/test-install.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0
FAIL=0
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

check() { # <name> <command…>: passes when the command succeeds
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  else echo -e "${RED}FAIL${NC} $name"; FAIL=$((FAIL + 1)); fi
}
has() { grep -qF -- "$2" <<< "$1"; }
lacks() { ! grep -qF -- "$2" <<< "$1"; }

# install <home> [PATH] — no terminal, as in a script or a container build.
install() {
  mkdir -p "$1"; touch "$1/.zshrc"
  env -u AI_CONFIG_REPO -u AI_CONFIG_CLAUDE_DIR HOME="$1" SHELL=/bin/zsh PATH="${2:-$PATH}" \
    /bin/bash "$SCRIPT_DIR/install.sh" </dev/null 2>&1
}

h="$work/first"
out=$(install "$h"); rc=$?
check "first run succeeds" test "$rc" -eq 0
check "the three commands are added" test "$(grep -c '^alias ai-config' "$h/.zshrc")" -eq 3
check "every session is guarded" test -L "$h/.claude/hooks/safety-guard.sh"
check "the closing text uses the README's command" has "$out" "ai-config --project=."
check "and doesn't suggest installing everything" lacks "$out" "--with-all"

out=$(install "$h"); rc=$?
check "a second run succeeds without a terminal" test "$rc" -eq 0
check "it finishes the rest of the setup" has "$out" "Installation Complete"
check "aliases aren't added twice" test "$(grep -c '^alias ai-config' "$h/.zshrc")" -eq 3

# Another checkout's aliases: without a terminal to ask on, they stay as they are.
h="$work/other"; mkdir -p "$h"
{ echo 'export AI_CONFIG_REPO="/elsewhere"'; echo "alias ai-config=/elsewhere/setup-project.sh"; } > "$h/.zshrc"
out=$(install "$h"); rc=$?
check "aliases to another copy: succeeds" test "$rc" -eq 0
check "aliases to another copy: left alone" grep -q '"/elsewhere"' "$h/.zshrc"
check "aliases to another copy: says so" has "$out" "left as they are"

# No jq: a PATH holding only the tools the installer uses.
bin="$work/bin"; mkdir -p "$bin"
for tool in bash basename dirname readlink chmod grep sed cat cp mkdir ln uname date mv rm ls awk; do
  ln -s "$(command -v "$tool")" "$bin/$tool"
done
out=$(install "$work/nojq" "$bin"); rc=$?
check "no jq: still installs the commands" test "$rc" -eq 0
check "no jq: names what's missing" has "$out" "One tool is missing: jq"
check "no jq: says how to finish" has "$out" "run this installer again"

echo ""
echo "  PASS: $PASS"
echo "  FAIL: $FAIL"
[[ $FAIL -eq 0 ]]
