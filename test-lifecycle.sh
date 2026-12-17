#!/usr/bin/env bash
# test-lifecycle.sh — superpowers skill layout + migration, placeholder rendering, version stamp,
# hook matcher updates, --shared-policy, --uninstall, and @import health checks.
#
# Usage: ./test-lifecycle.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup-project.sh"
POLICY_FILE="$SCRIPT_DIR/projects/common/security.settings.local.json"
PASS=0
FAIL=0

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

command -v jq >/dev/null 2>&1 || { echo "jq is required to run these tests"; exit 1; }
export AI_CONFIG_USER_SETTINGS="/nonexistent/settings.json"

TMPS=()
tmp_dir() { local d; d="$(mktemp -d)"; TMPS+=("$d"); echo "$d"; }
cleanup_all() { local d; for d in "${TMPS[@]:-}"; do [[ -n "$d" && -d "$d" ]] && rm -rf "$d"; done; }
trap cleanup_all EXIT

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  else echo -e "${RED}FAIL${NC} $name → expected '$expected', got '$actual'"; FAIL=$((FAIL + 1)); fi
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
contains() { grep -qF -- "$2" <<< "$1"; }

run() { local d="$1"; shift; "$SETUP_SCRIPT" --project="$d" --skip-vscode "$@" 2>&1; }
make_nuxt() { local d; d=$(tmp_dir); touch "$d/nuxt.config.ts"; echo '{"dependencies":{"nuxt":"3"}}' > "$d/package.json"; echo "$d"; }
make_ee() {
  local d; d=$(tmp_dir)
  mkdir -p "$d/system/ee" "$d/system/user/templates/site.group"
  echo '{"devDependencies":{"tailwindcss":"3"}}' > "$d/package.json"
  echo '{embed="site/_x"}' > "$d/system/user/templates/site.group/index.html"
  echo "$d"
}
tree_sha() { (cd "$1" && find . -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1); }

# ============================================================================
echo -e "\n${CYAN}=== Superpowers skills layout ===${NC}\n"
# ============================================================================

p=$(make_nuxt)
run "$p" --force --superpowers-minimal --superpowers-bootstrap --skip-superpowers-update >/dev/null
S="$p/.claude/settings.local.json"
assert_true "skill deployed one level deep" test -f "$p/.claude/skills/using-superpowers/SKILL.md"
assert_false "no nested .claude/skills/superpowers/" test -e "$p/.claude/skills/superpowers"
cmd=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$S")
assert_true "SessionStart registration sets CLAUDE_PLUGIN_ROOT" contains "$cmd" 'CLAUDE_PLUGIN_ROOT='
out=$(cd "$p" && CLAUDE_PROJECT_DIR="$p" bash -c "$cmd" 2>&1)
assert_true "registered hook emits hookSpecificOutput.additionalContext" contains "$out" '"additionalContext"'
assert_false "registered hook no longer errors reading the skill" contains "$out" 'Error reading'
assert_true "hook injects the real skill content" contains "$out" 'using-superpowers'
assert_eq "--doctor passes" "0" "$("$SETUP_SCRIPT" --project="$p" --doctor >/dev/null 2>&1; echo $?)"

p=$(make_nuxt)
run "$p" --force --no-superpowers >/dev/null
mkdir -p "$p/.claude/skills/superpowers/brainstorming" "$p/.claude/hooks"
echo "KEEP-SKILL-EDIT" > "$p/.claude/skills/superpowers/brainstorming/SKILL.md"
printf '.claude/skills/superpowers/brainstorming/SKILL.md\tdeadbeef\n' >> "$p/.claude/ai-config/manifest.tsv"
jq '.hooks.SessionStart = [{"hooks":[{"type":"command","command":".claude/hooks/session-start"}]}]' "$p/.claude/settings.local.json" > "$p/s.json" && mv "$p/s.json" "$p/.claude/settings.local.json"
run "$p" --refresh --superpowers-minimal --superpowers-bootstrap --skip-superpowers-update >/dev/null
assert_true "legacy nested skill moved up a level" test -f "$p/.claude/skills/brainstorming/SKILL.md"
assert_true "moved skill keeps its edits" grep -q KEEP-SKILL-EDIT "$p/.claude/skills/brainstorming/SKILL.md"
assert_false "nested folder removed after the move" test -e "$p/.claude/skills/superpowers"
assert_true "manifest path follows the move" grep -q '^\.claude/skills/brainstorming/SKILL\.md' "$p/.claude/ai-config/manifest.tsv"
assert_eq "legacy SessionStart registration updated, not duplicated" "1|true" \
  "$(jq -r '[.hooks.SessionStart[].hooks[]] | "\(length)|\(.[0].command | test("CLAUDE_PLUGIN_ROOT"))"' "$p/.claude/settings.local.json")"

# ============================================================================
echo -e "\n${CYAN}=== Placeholders in copied stack files ===${NC}\n"
# ============================================================================

ee=$(make_ee)
run "$ee" --force --no-superpowers >/dev/null
assert_eq "no raw {{PLACEHOLDERS}} in deployed agents/rules/commands/skills" "" \
  "$(grep -rlE '\{\{[A-Z][A-Z0-9_]*\}\}' "$ee/.claude/agents" "$ee/.claude/rules" "$ee/.claude/commands" "$ee/.claude/skills" "$ee/CLAUDE.md" 2>/dev/null)"
# A copied stack file that uses {{PROJECT_NAME}} (an EE command; the EE agents no longer use one).
agent_src="$SCRIPT_DIR/projects/expressionengine/commands/project-analyze.md"
agent_dest="$ee/.claude/commands/$(basename "$agent_src")"
assert_true "{{PROJECT_NAME}} rendered with the project name" grep -qF "$(basename "$ee")" "$agent_dest"
brand_src=$(grep -rlF '{{BRAND_GREEN}}' "$SCRIPT_DIR/projects/expressionengine/rules" 2>/dev/null | head -n 1)
if [[ -n "$brand_src" && -f "$ee/.claude/rules/$(basename "$brand_src")" ]]; then
  assert_true "unknown brand color becomes readable text" grep -qF "(brand green: not set)" "$ee/.claude/rules/$(basename "$brand_src")"
  assert_false "brand color is not faked as #000000" grep -qF "#000000" "$ee/.claude/rules/$(basename "$brand_src")"
fi

cp "$agent_src" "$agent_dest"
grep -v "^\.claude/commands/$(basename "$agent_src")	" "$ee/.claude/ai-config/manifest.tsv" > "$ee/m.tsv"; mv "$ee/m.tsv" "$ee/.claude/ai-config/manifest.tsv"
run "$ee" --force --no-superpowers >/dev/null
assert_false "legacy raw copy (unedited) is re-rendered on redeploy" grep -qF '{{PROJECT_NAME}}' "$agent_dest"
echo "KEEP-AGENT" >> "$agent_dest"
printf '.claude/commands/%s\tdeadbeef\n' "$(basename "$agent_src")" >> "$ee/.claude/ai-config/manifest.tsv"
run "$ee" --force --no-superpowers >/dev/null
assert_true "edited rendered file kept on redeploy" grep -q KEEP-AGENT "$agent_dest"

# ============================================================================
echo -e "\n${CYAN}=== Version stamp, hook matcher ===${NC}\n"
# ============================================================================

p=$(make_nuxt)
run "$p" --force --no-superpowers >/dev/null
V="$p/.claude/ai-config/version"
assert_true "version stamp records the commit" grep -qE '^commit=[0-9a-f]+' "$V"
assert_eq "version stamp records stack and mode" "nuxt|deploy" "$(sed -n 's/^stack=//p' "$V")|$(sed -n 's/^mode=//p' "$V")"
jq '(.hooks.PreToolUse[] | select(.hooks[0].command | test("safety-guard"))).matcher = "Bash|Read"' "$p/.claude/settings.local.json" > "$p/s.json" && mv "$p/s.json" "$p/.claude/settings.local.json"
run "$p" --refresh --no-superpowers >/dev/null
assert_eq "refresh records mode=refresh" "refresh" "$(sed -n 's/^mode=//p' "$V")"
assert_eq "managed safety hook matcher follows the policy" "$(jq -r '.hooks.PreToolUse[0].matcher' "$POLICY_FILE")" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.hooks[0].command | test("safety-guard"))][0].matcher' "$p/.claude/settings.local.json")"
assert_eq "matcher update doesn't duplicate the hook" "1" "$(jq '.hooks.PreToolUse | length' "$p/.claude/settings.local.json")"

# ============================================================================
echo -e "\n${CYAN}=== --shared-policy ===${NC}\n"
# ============================================================================

p=$(make_nuxt)
git -C "$p" init -q
printf 'node_modules\n.claude/\n' > "$p/.gitignore"
run "$p" --force --no-superpowers --shared-policy >/dev/null
SH="$p/.claude/settings.json"
assert_true "shared settings.json carries the safety hook" jq -e '[.hooks.PreToolUse[].hooks[].command | select(test("safety-guard"))] | length == 1' "$SH"
assert_eq "shared settings.json carries every deny rule" "0" \
  "$(jq -n --slurpfile s "$SH" --slurpfile p "$POLICY_FILE" '[($p[0].permissions.deny // [])[] | select(. as $r | (($s[0].permissions.deny // []) | index([$r])) == null)] | length')"
assert_false "'.claude/' directory rule replaced" grep -qxF '.claude/' "$p/.gitignore"
assert_false ".claude/settings.json can be committed" git -C "$p" check-ignore -q .claude/settings.json
assert_false ".claude/hooks/safety-guard.sh can be committed" git -C "$p" check-ignore -q .claude/hooks/safety-guard.sh
assert_true ".claude/settings.local.json stays ignored" git -C "$p" check-ignore -q .claude/settings.local.json
assert_true ".claude/ai-config/ stays ignored" git -C "$p" check-ignore -q .claude/ai-config/manifest.tsv
assert_true "previous .gitignore backed up" test -n "$(find "$p/.claude/ai-config/backups" -name .gitignore 2>/dev/null)"
run "$p" --refresh --no-superpowers >/dev/null
assert_false "refresh without the flag stays shared (no .claude/ re-added)" grep -qxF '.claude/' "$p/.gitignore"
out=$("$SETUP_SCRIPT" --project="$p" --doctor 2>&1); status=$?
assert_eq "--doctor passes in shared mode" "0" "$status"
assert_true "--doctor reports the shared policy" contains "$out" "Shared safety policy present"

# ============================================================================
echo -e "\n${CYAN}=== tracked agent config stays tracked ===${NC}\n"
# ============================================================================

# A project that commits CLAUDE.md, .okf/ and .claude/ subfolders (the CPS policy). A refresh
# must not append ignore lines that hide those files from the next `git add`.
p=$(make_nuxt)
git -C "$p" init -q
run "$p" --force --no-superpowers --okf-memory >/dev/null
printf 'node_modules\n.claude/*\n!.claude/rules/\n.claude/settings.local.json\n.claude/ai-config/\nMEMORY.md\n' > "$p/.gitignore"
git -C "$p" add .gitignore CLAUDE.md .claude/rules .okf >/dev/null 2>&1
git -C "$p" -c user.email=t@t -c user.name=t commit -qm tracked >/dev/null 2>&1
run "$p" --refresh --no-superpowers --okf-memory >/dev/null
assert_false "tracked CLAUDE.md is not re-ignored" grep -qxF 'CLAUDE.md' "$p/.gitignore"
assert_false "'.claude/' not added over a '.claude/*' policy" grep -qxF '.claude/' "$p/.gitignore"
assert_false "tracked .okf/ is not re-ignored" grep -qxF '.okf/' "$p/.gitignore"
assert_false "CLAUDE.md is still committable" git -C "$p" check-ignore -q CLAUDE.md
assert_true "untracked local state stays ignored" git -C "$p" check-ignore -q .claude/ai-config/manifest.tsv

# Shared mode commits .claude/settings.json and the hook; their '.claude/*' and '.claude/hooks/*'
# companions must still be added, or every other file under .claude/ becomes committable.
p=$(make_nuxt)
git -C "$p" init -q
echo 'node_modules' > "$p/.gitignore"
run "$p" --force --no-superpowers --shared-policy >/dev/null
git -C "$p" add -f .gitignore .claude/settings.json .claude/hooks/safety-guard.sh >/dev/null 2>&1
git -C "$p" -c user.email=t@t -c user.name=t commit -qm shared >/dev/null 2>&1
echo 'node_modules' > "$p/.gitignore"
run "$p" --refresh --no-superpowers --shared-policy >/dev/null
assert_true "'.claude/*' still added when shared files are tracked" grep -qxF '.claude/*' "$p/.gitignore"
assert_true "'.claude/hooks/*' still added when the hook is tracked" grep -qxF '.claude/hooks/*' "$p/.gitignore"
assert_true "unshared .claude/ files stay ignored" git -C "$p" check-ignore -q .claude/rules/x.md

# ============================================================================
echo -e "\n${CYAN}=== --uninstall ===${NC}\n"
# ============================================================================

p=$(make_nuxt)
run "$p" --force --no-superpowers --okf-memory >/dev/null
echo "KEEP-RULE" >> "$p/.claude/rules/token-optimization.md"
jq '.permissions.allow += ["Bash(team-tool:*)"] | .permissions.deny += ["Read(**/team-secret.txt)"]
  | .hooks.PostToolUse = [{"matcher":"Edit","hooks":[{"type":"command","command":"npx prettier --write"}]}]' \
  "$p/.claude/settings.local.json" > "$p/s.json" && mv "$p/s.json" "$p/.claude/settings.local.json"
snapshot=$(tree_sha "$p")
run "$p" --uninstall --dry-run >/dev/null
assert_eq "--uninstall --dry-run changes nothing" "$snapshot" "$(tree_sha "$p")"

run "$p" --uninstall >/dev/null; status=$?
S="$p/.claude/settings.local.json"
assert_eq "--uninstall exits 0" "0" "$status"
assert_false "unedited shipped rule removed" test -f "$p/.claude/rules/deployment-safety.md"
assert_false "safety hook script removed" test -f "$p/.claude/hooks/safety-guard.sh"
assert_true "edited rule kept" grep -q KEEP-RULE "$p/.claude/rules/token-optimization.md"
assert_false "unedited generated CLAUDE.md removed" test -f "$p/CLAUDE.md"
assert_true "OKF bundle kept" test -f "$p/.okf/index.md"
assert_eq "only the project's own deny rule remains" '["Read(**/team-secret.txt)"]' "$(jq -c '.permissions.deny' "$S")"
assert_eq "policy ask rules removed" "0" "$(jq '(.permissions.ask // []) | length' "$S")"
assert_true "project allow rule kept" jq -e '.permissions.allow | index("Bash(team-tool:*)") != null' "$S"
assert_eq "policy ssh allow rule withdrawn" "false" "$(jq '(.permissions.allow // []) | index("Bash(ssh:*)") != null' "$S")"
assert_eq "safety hook registration removed, project hook kept" "null|npx prettier --write" \
  "$(jq -r '"\(.hooks.PreToolUse)|\(.hooks.PostToolUse[0].hooks[0].command)"' "$S")"
assert_true "removed files are in the backup" test -n "$(find "$p/.claude/ai-config/backups" -path '*/.claude/rules/deployment-safety.md' 2>/dev/null)"
assert_true "removed CLAUDE.md is in the backup" test -n "$(find "$p/.claude/ai-config/backups" -name CLAUDE.md 2>/dev/null)"
assert_eq "version stamp records the uninstall" "uninstall" "$(sed -n 's/^mode=//p' "$p/.claude/ai-config/version")"

p=$(make_nuxt)
run "$p" --force --no-superpowers >/dev/null
printf '# Team header KEEP-TOP\n' | cat - "$p/CLAUDE.md" > "$p/c.md" && mv "$p/c.md" "$p/CLAUDE.md"
run "$p" --uninstall >/dev/null
assert_true "edited CLAUDE.md kept" grep -q KEEP-TOP "$p/CLAUDE.md"
assert_eq "edited CLAUDE.md loses every managed block" "0" "$(grep -c '<!-- BEGIN ' "$p/CLAUDE.md")"
assert_true "MEMORY.md kept" test -f "$p/MEMORY.md"

# ============================================================================
echo -e "\n${CYAN}=== @import health check, context7 ===${NC}\n"
# ============================================================================

ee=$(make_ee)
run "$ee" --force --no-superpowers >/dev/null
home=$(tmp_dir)
out=$(HOME="$home" "$SETUP_SCRIPT" --project="$ee" --doctor 2>&1)
assert_true "missing ~/.claude/stacks import reported" contains "$out" "imports ~/.claude/stacks/expressionengine.md, which doesn't exist on this machine"
mkdir -p "$home/.claude/stacks"
cp "$SCRIPT_DIR/stacks/expressionengine.md" "$home/.claude/stacks/"
out=$(HOME="$home" "$SETUP_SCRIPT" --project="$ee" --doctor 2>&1)
assert_false "present, current stack import not reported" contains "$out" "stacks/expressionengine.md"
echo "stale" >> "$home/.claude/stacks/expressionengine.md"
out=$(HOME="$home" "$SETUP_SCRIPT" --project="$ee" --doctor 2>&1)
assert_true "stale stack import reported" contains "$out" "is out of date with claude-optimizer/stacks"

# EE migration tooling drift
ee=$(make_ee)
run "$ee" --force --no-superpowers >/dev/null
mkdir -p "$ee/system/user/addons/cps_tools" "$ee/.admin-scripts"
echo "<?php return ['version' => '0.0.1'];" > "$ee/system/user/addons/cps_tools/addon.setup.php"
printf '#!/usr/bin/env bash\nEE_MIGRATE_VERSION="0.0.1"\n' > "$ee/.admin-scripts/ee-migrate.sh"
out=$("$SETUP_SCRIPT" --project="$ee" --doctor 2>&1)
assert_true "stale cps_tools reported" contains "$out" "cps_tools 0.0.1 is older than the template"
assert_true "stale runner reported" contains "$out" "ee-migrate.sh 0.0.1 is older than the template"
cp "$SCRIPT_DIR/projects/expressionengine/templates/cps_tools/addon.setup.php" "$ee/system/user/addons/cps_tools/addon.setup.php"
cp "$SCRIPT_DIR/projects/expressionengine/templates/ee-migrate/ee-migrate.sh" "$ee/.admin-scripts/ee-migrate.sh"
out=$("$SETUP_SCRIPT" --project="$ee" --doctor 2>&1)
assert_false "current cps_tools not reported" contains "$out" "older than the template"
assert_false "ee-migrate skill not deployed before the tooling was installed" test -f "$ee/.claude/skills/ee-migrate/SKILL.md"
run "$ee" --force --no-superpowers >/dev/null
assert_true "ee-migrate skill deployed once the tooling is installed" test -f "$ee/.claude/skills/ee-migrate/SKILL.md"

# EE-based stacks without their own skills/ dir still get the shared ee-migrate tooling
for st in coilpack ee-nextjs; do
  cp_dir=$(make_ee)
  run "$cp_dir" --force --no-superpowers --stack="$st" >/dev/null
  assert_false "$st deploy without the tooling: no ee-migrate skill" test -f "$cp_dir/.claude/skills/ee-migrate/SKILL.md"
  mkdir -p "$cp_dir/system/user/addons/cps_tools"
  cp "$SCRIPT_DIR/projects/expressionengine/templates/cps_tools/addon.setup.php" "$cp_dir/system/user/addons/cps_tools/"
  run "$cp_dir" --force --no-superpowers --stack="$st" >/dev/null
  assert_true "$st deploy with the tooling gets the ee-migrate skill" test -f "$cp_dir/.claude/skills/ee-migrate/SKILL.md"
  assert_true "$st deploy gets the ee-migration-author agent" test -f "$cp_dir/.claude/agents/ee-migration-author.md"
  assert_true "$st deploy gets the runner allow rule" \
    jq -e '.permissions.allow | index("Bash(.admin-scripts/ee-migrate.sh:*)")' "$cp_dir/.claude/settings.local.json"
done

# ee-upgrade follows the site's own .admin-scripts/upgrade.sh: deployed where it exists, added by
# --refresh to a project deployed before it existed, and left out once removed on purpose.
eu=$(make_ee)
run "$eu" --force --no-superpowers >/dev/null
assert_false "no upgrade.sh: no ee-upgrade skill" test -f "$eu/.claude/skills/ee-upgrade/SKILL.md"
mkdir -p "$eu/.admin-scripts" && printf '#!/bin/bash\n' > "$eu/.admin-scripts/upgrade.sh"
run "$eu" --refresh --no-superpowers >/dev/null
assert_true "--refresh adds ee-upgrade once upgrade.sh exists" test -f "$eu/.claude/skills/ee-upgrade/SKILL.md"
assert_true "--refresh records it in the manifest" grep -q "^.claude/skills/ee-upgrade/SKILL.md	" "$eu/.claude/ai-config/manifest.tsv"
rm -rf "$eu/.claude/skills/ee-upgrade"
run "$eu" --refresh --no-superpowers >/dev/null
assert_false "--refresh doesn't bring back an ee-upgrade removed on purpose" test -f "$eu/.claude/skills/ee-upgrade/SKILL.md"
assert_true "the EE stack allows the plain relay jobs" \
  jq -e '.permissions.allow | (index("Bash(ddev upgrade prod)") and index("Bash(ddev sync prod)"))' "$eu/.claude/settings.local.json"
cp_dir=$(make_ee)
mkdir -p "$cp_dir/.admin-scripts" && printf '#!/bin/bash\n' > "$cp_dir/.admin-scripts/upgrade.sh"
run "$cp_dir" --force --no-superpowers --stack=coilpack >/dev/null
assert_true "coilpack deploy with upgrade.sh gets the ee-upgrade skill" test -f "$cp_dir/.claude/skills/ee-upgrade/SKILL.md"

assert_eq "no stack template enables the undefined context7 server" "" \
  "$(grep -l '"context7"' "$SCRIPT_DIR"/projects/*/settings.local.json 2>/dev/null)"

# ============================================================================
echo -e "\n${CYAN}=== --doctor: settings and advice it must get right ===${NC}\n"
# ============================================================================

# enableAllProjectMcpServers=true means any .mcp.json in the project auto-starts its
# servers with no approval. The refresh path warns; --doctor used to stay silent, so a
# health check could report "0 warnings" on a project that was wide open.
p=$(make_nuxt)
run "$p" --force --no-superpowers >/dev/null
jq '.enableAllProjectMcpServers = true' "$p/.claude/settings.local.json" > "$p/s.json" && mv "$p/s.json" "$p/.claude/settings.local.json"
out=$("$SETUP_SCRIPT" --project="$p" --doctor 2>&1)
assert_true "--doctor warns when enableAllProjectMcpServers is true" contains "$out" "enableAllProjectMcpServers"
assert_eq "--doctor still exits 0 for a warning" "0" "$("$SETUP_SCRIPT" --project="$p" --doctor >/dev/null 2>&1; echo $?)"

jq '.enableAllProjectMcpServers = false' "$p/.claude/settings.local.json" > "$p/s.json" && mv "$p/s.json" "$p/.claude/settings.local.json"
out=$("$SETUP_SCRIPT" --project="$p" --doctor 2>&1)
assert_false "--doctor silent when enableAllProjectMcpServers is false" contains "$out" "enableAllProjectMcpServers"

# Stale nested superpowers skills. When the plugin is enabled globally, deploy_superpowers
# is skipped by design, so --refresh provably cannot clear this: the advice must say so.
home=$(tmp_dir)
mkdir -p "$home/.claude"
echo '{"enabledPlugins":{"superpowers@claude-plugins-official":true}}' > "$home/.claude/settings.json"

p=$(make_nuxt)
run "$p" --force --no-superpowers >/dev/null
mkdir -p "$p/.claude/skills/superpowers/brainstorming"
echo "stale" > "$p/.claude/skills/superpowers/brainstorming/SKILL.md"
out=$(AI_CONFIG_USER_SETTINGS="$home/.claude/settings.json" "$SETUP_SCRIPT" --project="$p" --doctor 2>&1)
assert_true "plugin global: doctor flags the stale nested skills" contains "$out" ".claude/skills/superpowers/"
assert_true "plugin global: doctor says to delete them" contains "$out" "delete"
assert_false "plugin global: doctor does not send you back to --refresh" contains "$out" "run --refresh (with a --superpowers-"

# Without the global plugin, --refresh really does migrate them, so that advice stands.
empty_home=$(tmp_dir)
mkdir -p "$empty_home/.claude"
echo '{}' > "$empty_home/.claude/settings.json"
out=$(AI_CONFIG_USER_SETTINGS="$empty_home/.claude/settings.json" "$SETUP_SCRIPT" --project="$p" --doctor 2>&1)
assert_true "plugin not global: doctor still points at --refresh" contains "$out" "--refresh"

# ============================================================================
echo ""
echo -e "${CYAN}================================${NC}"
echo -e "  ${GREEN}PASS${NC}: $PASS"
echo -e "  FAIL: $FAIL"
echo -e "${CYAN}================================${NC}"
if [[ $FAIL -gt 0 ]]; then
  echo -e "${RED}✗ $FAIL test(s) failed${NC}"
  exit 1
fi
echo -e "${GREEN}✓ All $PASS tests passed${NC}"
