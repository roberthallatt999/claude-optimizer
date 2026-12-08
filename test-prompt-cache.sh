#!/usr/bin/env bash
# test-prompt-cache.sh — the prompt-cache defaults: promptCacheTtl is set once and never
# overrides a choice, --cache-ttl / cache-ttl = … win over the default, the version gate holds,
# --doctor names the settings that defeat the cache, and the status line script and its
# installer behave.
#
# Usage: ./test-prompt-cache.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup-project.sh"
STATUSLINE="$SCRIPT_DIR/scripts/statusline.sh"
INSTALLER="$SCRIPT_DIR/scripts/install-statusline.sh"
PASS=0
FAIL=0

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

command -v jq >/dev/null 2>&1 || { echo "jq is required to run these tests"; exit 1; }
export AI_CONFIG_USER_SETTINGS="/nonexistent/settings.json"
export AI_CONFIG_SKIP_GLOBAL_SKILLS=1
unset DISABLE_PROMPT_CACHING FORCE_PROMPT_CACHING_5M ENABLE_TOOL_SEARCH AI_CONFIG_CLAUDE_VERSION 2>/dev/null || true

TEMP_DIRS=()
make_next_project() {
  local dir
  dir="$(mktemp -d)"
  touch "$dir/next.config.js"
  echo '{"name":"test","dependencies":{"next":"14.0.0","react":"18.0.0"}}' > "$dir/package.json"
  printf 'node_modules\n.env\n' > "$dir/.gitignore"
  git -C "$dir" init -q
  TEMP_DIRS+=("$dir")
  echo "$dir"
}
cleanup_all() { local d; for d in "${TEMP_DIRS[@]:-}"; do [[ -n "$d" && -d "$d" ]] && rm -rf "$d"; done; }
trap cleanup_all EXIT

run() {
  local project_dir="$1"
  shift
  "$SETUP_SCRIPT" --project="$project_dir" --skip-vscode --skip-superpowers-update --no-superpowers "$@" >/dev/null 2>&1
}
doctor() { "$SETUP_SCRIPT" --project="$1" --doctor 2>&1; }
ttl_of() { jq -r '.promptCacheTtl // "unset"' "$1/.claude/settings.local.json"; }
set_json() { local f="$1" prog="$2" tmp; tmp="$(mktemp)"; jq "$prog" "$f" > "$tmp" && mv "$tmp" "$f"; }
contains() { [[ "$1" == *"$2"* ]]; }

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  else
    echo -e "${RED}FAIL${NC} $name → expected '$expected', got '$actual'"; FAIL=$((FAIL + 1))
  fi
}
assert_true() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  else echo -e "${RED}FAIL${NC} $name"; FAIL=$((FAIL + 1)); fi
}
assert_false() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo -e "${RED}FAIL${NC} $name"; FAIL=$((FAIL + 1))
  else echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1)); fi
}

# ============================================================================
echo -e "\n${CYAN}=== promptCacheTtl: 1h by default, a choice is kept ===${NC}\n"
# ============================================================================

p=$(make_next_project)
run "$p" --force
assert_eq "fresh deploy sets promptCacheTtl=1h" "1h" "$(ttl_of "$p")"
out=$(doctor "$p")
assert_true "--doctor reports the 1h TTL" contains "$out" "Prompt cache TTL: 1h"
assert_true "--doctor reports CLAUDE.md's always-loaded size" contains "$out" "CLAUDE.md loads"
assert_true "--doctor points at the status line installer when none is configured" contains "$out" "install-statusline.sh"

set_json "$p/.claude/settings.local.json" '.promptCacheTtl = "5m"'
run "$p" --refresh
assert_eq "refresh keeps a 5m the developer chose" "5m" "$(ttl_of "$p")"
out=$(doctor "$p")
assert_true "--doctor reports a chosen 5m as ok" contains "$out" "Prompt cache TTL: 5m"

run "$p" --refresh --cache-ttl=1h
assert_eq "--cache-ttl=1h overrides the stored value" "1h" "$(ttl_of "$p")"
run "$p" --refresh --cache-ttl=5m
assert_eq "--cache-ttl=5m overrides too" "5m" "$(ttl_of "$p")"
"$SETUP_SCRIPT" --project="$p" --save-policy --cache-ttl=5m >/dev/null 2>&1
assert_true "--save-policy records an explicit cache-ttl" grep -q '^cache-ttl = 5m' "$p/ai-config.conf"
rm -f "$p/ai-config.conf"

set_json "$p/.claude/settings.local.json" '.promptCacheTtl = "2h"'
out=$(doctor "$p")
assert_true "--doctor warns about a value Claude Code ignores" contains "$out" "accepts only 5m or 1h"

rc=0; "$SETUP_SCRIPT" --project="$p" --cache-ttl=30m --dry-run >/dev/null 2>&1 || rc=$?
assert_eq "--cache-ttl rejects values other than 5m, 1h, off" "1" "$rc"

# ============================================================================
echo -e "\n${CYAN}=== cache-ttl = off and the Claude Code version gate ===${NC}\n"
# ============================================================================

p=$(make_next_project)
printf '[options]\ncache-ttl = off\n' > "$p/ai-config.conf"
run "$p" --force
assert_eq "cache-ttl = off leaves promptCacheTtl unset" "unset" "$(ttl_of "$p")"
out=$(doctor "$p")
assert_true "--doctor explains the off choice without warning" contains "$out" "cache-ttl = off"
assert_false "no missing-TTL warning when off" contains "$out" "promptCacheTtl not set — on an API key"
run "$p" --refresh --cache-ttl=1h
assert_eq "an explicit flag beats cache-ttl = off in the policy file" "1h" "$(ttl_of "$p")"
rm -f "$p/ai-config.conf"

p=$(make_next_project)
AI_CONFIG_CLAUDE_VERSION=2.1.200 run "$p" --force
assert_eq "an older Claude Code gets no promptCacheTtl" "unset" "$(ttl_of "$p")"
out=$(AI_CONFIG_CLAUDE_VERSION=2.1.200 doctor "$p")
assert_true "--doctor says the key needs a newer Claude Code" contains "$out" "needs Claude Code 2.1.242"
AI_CONFIG_CLAUDE_VERSION=2.1.242 run "$p" --refresh
assert_eq "the minimum version is enough" "1h" "$(ttl_of "$p")"
set_json "$p/.claude/settings.local.json" 'del(.promptCacheTtl)'
AI_CONFIG_CLAUDE_VERSION=2.2.0 run "$p" --refresh
assert_eq "a later minor version passes the gate" "1h" "$(ttl_of "$p")"
set_json "$p/.claude/settings.local.json" 'del(.promptCacheTtl)'
AI_CONFIG_CLAUDE_VERSION=3.0.0 run "$p" --refresh
assert_eq "a later major version passes the gate" "1h" "$(ttl_of "$p")"
set_json "$p/.claude/settings.local.json" 'del(.promptCacheTtl)'
out=$(AI_CONFIG_CLAUDE_VERSION=2.1.300 doctor "$p")
assert_true "--doctor warns when the TTL is missing on a current Claude Code" contains "$out" "promptCacheTtl not set — on an API key"

# ============================================================================
echo -e "\n${CYAN}=== --doctor names the settings that defeat the cache ===${NC}\n"
# ============================================================================

p=$(make_next_project)
run "$p" --force
out=$(doctor "$p")
assert_false "clean project: no cache warnings" contains "$out" "uncached"

set_json "$p/.claude/settings.local.json" '.env.DISABLE_PROMPT_CACHING = "1"'
out=$(doctor "$p")
assert_true "DISABLE_PROMPT_CACHING in project env is warned about" contains "$out" "DISABLE_PROMPT_CACHING is set in .claude/settings.local.json"
set_json "$p/.claude/settings.local.json" 'del(.env.DISABLE_PROMPT_CACHING) | .env.DISABLE_PROMPT_CACHING_OPUS = "0"'
out=$(doctor "$p")
assert_false "a variable set to 0 is not a disable" contains "$out" "DISABLE_PROMPT_CACHING_OPUS is set"
set_json "$p/.claude/settings.local.json" 'del(.env)'

out=$(DISABLE_PROMPT_CACHING=1 doctor "$p")
assert_true "DISABLE_PROMPT_CACHING in the shell is warned about" contains "$out" "DISABLE_PROMPT_CACHING is set in the shell environment"
out=$(FORCE_PROMPT_CACHING_5M=1 doctor "$p")
assert_true "FORCE_PROMPT_CACHING_5M is warned about" contains "$out" "FORCE_PROMPT_CACHING_5M is set"

home="$(mktemp -d)"; TEMP_DIRS+=("$home")
mkdir -p "$home/.claude"
echo '{"env":{"DISABLE_PROMPT_CACHING_SONNET":"true"},"model":"opusplan"}' > "$home/.claude/settings.json"
out=$(AI_CONFIG_USER_SETTINGS="$home/.claude/settings.json" doctor "$p")
assert_true "a disable in user settings is found" contains "$out" "DISABLE_PROMPT_CACHING_SONNET is set in"
assert_true "opusplan in user settings is warned about" contains "$out" "model is 'opusplan'"

set_json "$p/.claude/settings.local.json" '.model = "opusplan"'
out=$(doctor "$p")
assert_true "opusplan in project settings is warned about" contains "$out" "model is 'opusplan' in .claude/settings.local.json"
set_json "$p/.claude/settings.local.json" 'del(.model) | .env.ENABLE_TOOL_SEARCH = "false"'
out=$(doctor "$p")
assert_true "ENABLE_TOOL_SEARCH=false is warned about" contains "$out" "ENABLE_TOOL_SEARCH=false"
set_json "$p/.claude/settings.local.json" '.env.ENABLE_TOOL_SEARCH = "auto:20"'
out=$(doctor "$p")
assert_false "ENABLE_TOOL_SEARCH=auto is information, not a warning" contains "$out" "⚠  ENABLE_TOOL_SEARCH"
assert_true "ENABLE_TOOL_SEARCH=auto is reported" contains "$out" "ENABLE_TOOL_SEARCH=auto:20"
set_json "$p/.claude/settings.local.json" 'del(.env)'

echo '{"mcpServers":{"big":{"command":"x","alwaysLoad":true},"small":{"command":"y"}}}' > "$p/.mcp.json"
out=$(doctor "$p")
assert_true "alwaysLoad servers are reported" contains "$out" "alwaysLoad in .mcp.json (big)"
rm -f "$p/.mcp.json"

mkdir -p "$p/.claude/skills/pinned" "$p/.claude/commands/nested"
printf -- '---\nname: pinned\nmodel: haiku\n---\nbody\n' > "$p/.claude/skills/pinned/SKILL.md"
printf -- '---\nmodel: opus\ncontext: fork\n---\nbody\n' > "$p/.claude/commands/forked.md"
printf -- '---\nmodel: inherit\n---\nbody\n' > "$p/.claude/commands/inherit.md"
printf -- '---\ndescription: plain\n---\nmodel: not frontmatter\n' > "$p/.claude/commands/nested/plain.md"
out=$(doctor "$p")
assert_true "a skill pinning a model is warned about" contains "$out" ".claude/skills/pinned/SKILL.md (haiku)"
assert_false "a forked command is fine" contains "$out" "forked.md"
assert_false "model: inherit is fine" contains "$out" "inherit.md"
assert_false "model: in the body is not frontmatter" contains "$out" "plain.md"
rm -rf "$p/.claude/skills/pinned" "$p/.claude/commands"

# Shipped skills and agents must not trigger the warning themselves.
p=$(make_next_project)
run "$p" --force --with-superpowers
out=$(doctor "$p")
assert_false "shipped skills pin no model" contains "$out" "frontmatter pins a model"

# ============================================================================
echo -e "\n${CYAN}=== statusline.sh ===${NC}\n"
# ============================================================================

full='{"model":{"display_name":"Opus"},"workspace":{"current_dir":"/x/my-site","git_worktree":"main"},"context_window":{"used_percentage":63.4},"prompt_cache":{"hit_ratio":0.912,"warm":true,"ttl":"1h","last_miss_cause":{"causes":["tools_changed"]}},"effort":{"level":"high"},"cost":{"total_cost_usd":0.5512}}'
line=$(printf '%s' "$full" | NO_COLOR=1 "$STATUSLINE")
assert_eq "full payload renders every field" "Opus · my-site · main | ctx 63% | cache 91% warm 1h miss: tools changed | high | \$0.55" "$line"
line=$(printf '%s' '{"model":{"id":"claude-sonnet-5-5"},"cwd":"/x/other","context_window":{"used_percentage":null},"cost":{"total_cost_usd":0}}' | NO_COLOR=1 "$STATUSLINE")
assert_eq "missing fields are skipped, not shifted" "claude-sonnet-5-5 · other | \$0.00" "$line"
line=$(printf '%s' '{"prompt_cache":{"hit_ratio":0.5,"warm":false,"ttl":"5m"}}' | NO_COLOR=1 "$STATUSLINE")
assert_eq "a cold cache says so" "Claude | cache 50% cold 5m" "$line"
line=$(printf '%s' '{"prompt_cache":{"hit_ratio":0,"warm":true}}' | NO_COLOR=1 "$STATUSLINE")
assert_eq "a zero hit ratio prints as 0%" "Claude | cache 0% warm" "$line"
line=$(printf 'not json' | NO_COLOR=1 "$STATUSLINE"; echo "rc=$?")
assert_eq "bad input still prints a line and exits 0" "Claude
rc=0" "$line"
line=$(printf '%s' '{"context_window":{"used_percentage":90}}' | "$STATUSLINE")
assert_true "high context is coloured red" contains "$line" $'\033[31mctx 90%'

# ============================================================================
echo -e "\n${CYAN}=== install-statusline.sh ===${NC}\n"
# ============================================================================

cd_dir="$(mktemp -d)"; TEMP_DIRS+=("$cd_dir")
export AI_CONFIG_CLAUDE_DIR="$cd_dir"
rc=0; "$INSTALLER" --check >/dev/null 2>&1 || rc=$?
assert_eq "--check fails before install" "1" "$rc"
"$INSTALLER" >/dev/null 2>&1
assert_eq "install registers this repo's statusline.sh" "$STATUSLINE" "$(jq -r '.statusLine.command' "$cd_dir/settings.json")"
assert_eq "statusLine type is command" "command" "$(jq -r '.statusLine.type' "$cd_dir/settings.json")"
assert_true "--check passes after install" "$INSTALLER" --check
"$INSTALLER" >/dev/null 2>&1
assert_eq "a second install writes no new backup" "0" "$(find "$cd_dir/backups" -name 'settings-*.json' 2>/dev/null | wc -l | tr -d ' ')"
"$INSTALLER" --remove >/dev/null 2>&1
assert_eq "--remove drops the statusLine" "null" "$(jq -r '.statusLine' "$cd_dir/settings.json")"
assert_eq "--remove backs the file up first" "1" "$(find "$cd_dir/backups" -name 'settings-*.json' | wc -l | tr -d ' ')"

echo '{"statusLine":{"type":"command","command":"~/.claude/mine.sh"},"model":"opus"}' > "$cd_dir/settings.json"
"$INSTALLER" >/dev/null 2>&1
# shellcheck disable=SC2088
assert_eq "someone else's status line is left alone" "~/.claude/mine.sh" "$(jq -r '.statusLine.command' "$cd_dir/settings.json")"
"$INSTALLER" --remove >/dev/null 2>&1
# shellcheck disable=SC2088
assert_eq "--remove leaves someone else's status line alone" "~/.claude/mine.sh" "$(jq -r '.statusLine.command' "$cd_dir/settings.json")"
"$INSTALLER" --force >/dev/null 2>&1
assert_eq "--force replaces it" "$STATUSLINE" "$(jq -r '.statusLine.command' "$cd_dir/settings.json")"
assert_eq "other settings survive" "opus" "$(jq -r '.model' "$cd_dir/settings.json")"

echo '{"statusLine":{"type":"command","command":"/old/checkout/scripts/statusline.sh"}}' > "$cd_dir/settings.json"
"$INSTALLER" >/dev/null 2>&1
assert_eq "a moved checkout is repointed without --force" "$STATUSLINE" "$(jq -r '.statusLine.command' "$cd_dir/settings.json")"

echo 'not json' > "$cd_dir/settings.json"
rc=0; "$INSTALLER" >/dev/null 2>&1 || rc=$?
assert_eq "invalid settings.json stops the installer" "1" "$rc"
assert_eq "invalid settings.json is not overwritten" "not json" "$(cat "$cd_dir/settings.json")"
unset AI_CONFIG_CLAUDE_DIR

# ============================================================================
echo ""
if [[ $FAIL -eq 0 ]]; then
  echo -e "${GREEN}✓ All $PASS tests passed${NC}"
else
  echo -e "${RED}✗ $FAIL of $((PASS + FAIL)) tests failed${NC}"
  exit 1
fi
