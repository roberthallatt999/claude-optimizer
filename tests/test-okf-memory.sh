#!/usr/bin/env bash
# test-okf-memory.sh — --okf-memory bundle, okf-check.sh conformance checks, and the
# detect-and-register codegraph integration (using fake codegraph/claude binaries).
#
# Usage: tests/test-okf-memory.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup-project.sh"
CHECKER="$SCRIPT_DIR/projects/common/okf/okf-check.sh"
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

concept() {  # concept <file> <type-line-or-empty> [extra frontmatter...]
  local file="$1" type_line="$2"
  shift 2
  mkdir -p "$(dirname "$file")"
  { echo "---"; [[ -n "$type_line" ]] && echo "$type_line"; printf '%s\n' "$@"; echo "---"; echo; echo "Body."; } > "$file"
}
check_output() { bash "$CHECKER" "$1" 2>&1; }

# ============================================================================
echo -e "\n${CYAN}=== okf-check.sh ===${NC}\n"
# ============================================================================

b=$(tmp_dir)
printf -- '---\nokf_version: "0.2"\n---\n\n# Index\n\n- [Auth](/decisions/auth.md) — auth choice\n' > "$b/index.md"
printf '# Log\n\n## 2026-09-13\n\n- Initial.\n' > "$b/log.md"
concept "$b/decisions/auth.md" "type: Decision" "title: Auth"
assert_true "conformant bundle passes" bash "$CHECKER" "$b"

concept "$b/decisions/no-type.md" ""
assert_false "concept without type fails" bash "$CHECKER" "$b"
rm "$b/decisions/no-type.md"

printf 'No frontmatter here\n' > "$b/architecture.md"
assert_true "missing frontmatter reported" grep -q "missing YAML frontmatter" <<< "$(check_output "$b")"
rm "$b/architecture.md"

printf '# Log\n\n## September 13\n' > "$b/log.md"
assert_false "non-ISO log heading fails" bash "$CHECKER" "$b"
printf '# Log\n\n## 2026-09-13\n' > "$b/log.md"

concept "$b/issues/old.md" "type: Known Issue" "stale_after: 2020-01-01T00:00:00Z"
out=$(check_output "$b"); status=$?
assert_eq "stale concept is a warning, not an error" "0" "$status"
assert_true "stale concept reported" grep -q "stale since 2020-01-01" <<< "$out"

printf -- '- [Missing](/decisions/missing.md)\n' >> "$b/index.md"
assert_true "broken link reported" grep -q "broken link → /decisions/missing.md" <<< "$(check_output "$b")"

fake_token="gh""p_$(printf 'a%.0s' $(seq 1 36))"
concept "$b/integrations/github.md" "type: Integration" "title: GitHub"
echo "token: $fake_token" >> "$b/integrations/github.md"
assert_true "credential-looking text reported" grep -q "looks like a real credential" <<< "$(check_output "$b")"

mkdir -p "$b/decisions" && printf -- '---\ntype: x\n---\n' > "$b/decisions/index.md"
assert_true "frontmatter on nested index.md warned" grep -q "only the bundle-root index.md" <<< "$(check_output "$b")"

# ============================================================================
echo -e "\n${CYAN}=== --okf-memory deploy & refresh ===${NC}\n"
# ============================================================================

make_nuxt() {
  local d; d=$(tmp_dir)
  touch "$d/nuxt.config.ts"
  echo '{"name":"t","dependencies":{"nuxt":"3.11.0"}}' > "$d/package.json"
  printf 'node_modules\n' > "$d/.gitignore"
  echo "$d"
}
run() { local d="$1"; shift; "$SETUP_SCRIPT" --project="$d" --skip-vscode --no-superpowers "$@" >/dev/null 2>&1; }

p=$(make_nuxt)
run "$p" --force --okf-memory
for f in index.md log.md handoff.md; do assert_true "seeded .okf/$f" test -f "$p/.okf/$f"; done
assert_true "seeded bundle is conformant" bash "$CHECKER" "$p/.okf"
assert_true "index declares okf_version" grep -q '^okf_version: "0.2"' "$p/.okf/index.md"
assert_false "no {{placeholders}} left in seed files" grep -rq '{{' "$p/.okf"
assert_false "MEMORY.md not created in OKF mode" test -f "$p/MEMORY.md"
assert_eq "OKF memory block present once" "1" "$(grep -c '<!-- BEGIN OKF MEMORY PROTOCOL' "$p/CLAUDE.md")"
assert_eq "MEMORY.md protocol block absent" "0" "$(grep -c '<!-- BEGIN MEMORY PROTOCOL' "$p/CLAUDE.md")"
assert_true "scoped okf-memory rule deployed" grep -q '".okf/\*\*"' "$p/.claude/rules/okf-memory.md"
# Shipped rules used to send new notes to MEMORY.md even in OKF mode (Minto's prompt audit).
assert_false "no shipped rule tells Claude to write to MEMORY.md" \
  grep -lE 'in `?MEMORY\.md`?\.|add it to MEMORY|Formats for `MEMORY' "$p"/.claude/rules/token-optimization.md \
  "$p"/.claude/rules/sensitive-files.md "$p"/.claude/rules/memory-management.md "$p"/.claude/rules/engineering-practices.md
assert_true "token rule points at .okf/index.md" grep -qF '`.okf/index.md`' "$p/.claude/rules/token-optimization.md"
assert_true "memory rule says MEMORY.md is read-only history" grep -q 'read-only history' "$p/.claude/rules/memory-management.md"
assert_false "no section markers left in rules" grep -rqE '\{\{[#/]' "$p/.claude/rules"
assert_true "checker deployed and executable" test -x "$p/.claude/scripts/okf-check.sh"
assert_true ".okf/ gitignored" grep -qxF ".okf/" "$p/.gitignore"
assert_eq "checker allowed without prompt" "true" \
  "$(jq '.permissions.allow | index("Bash(bash .claude/scripts/okf-check.sh)") != null' "$p/.claude/settings.local.json")"

echo "- KEEP-LOG-ENTRY" >> "$p/.okf/log.md"
echo "KEEP-HANDOFF" >> "$p/.okf/handoff.md"
concept "$p/.okf/decisions/db.md" "type: Decision" "title: DB"
run "$p" --refresh
assert_true "refresh without the flag keeps OKF mode (sticky)" grep -q '<!-- BEGIN OKF MEMORY PROTOCOL' "$p/CLAUDE.md"
assert_true "log.md history never overwritten" grep -q KEEP-LOG-ENTRY "$p/.okf/log.md"
assert_true "handoff.md never overwritten" grep -q KEEP-HANDOFF "$p/.okf/handoff.md"
assert_true "agent-written concept untouched" test -f "$p/.okf/decisions/db.md"
assert_false "still no MEMORY.md after refresh" test -f "$p/MEMORY.md"

p=$(make_nuxt)
run "$p" --force
echo "| 2026-01-01 | KEEP-LEGACY-MEMORY | x |" >> "$p/MEMORY.md"
memory_sha=$(shasum -a 256 "$p/MEMORY.md" | cut -d' ' -f1)
run "$p" --refresh --okf-memory
assert_eq "adopting OKF leaves MEMORY.md byte-identical" "$memory_sha" "$(shasum -a 256 "$p/MEMORY.md" | cut -d' ' -f1)"
assert_eq "MEMORY.md protocol block swapped for the OKF block" "0|1" \
  "$(grep -c '<!-- BEGIN MEMORY PROTOCOL' "$p/CLAUDE.md")|$(grep -c '<!-- BEGIN OKF MEMORY PROTOCOL' "$p/CLAUDE.md")"

p=$(make_nuxt)
run "$p" --dry-run --okf-memory
assert_false "--dry-run creates no bundle" test -d "$p/.okf"

# ============================================================================
echo -e "\n${CYAN}=== codegraph: detect & register only ===${NC}\n"
# ============================================================================

bin=$(tmp_dir)
export FAKE_CLAUDE_LOG="$bin/claude.log" FAKE_CLAUDE_STATE="$bin/registered"
printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/codegraph"
cat > "$bin/claude" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_CLAUDE_LOG"
case "$1 $2" in
  "mcp get") [[ -f "$FAKE_CLAUDE_STATE" ]]; exit $? ;;
  "mcp add") touch "$FAKE_CLAUDE_STATE" ;;
esac
exit 0
SH
chmod +x "$bin/codegraph" "$bin/claude"
add_count() { if [[ -f "$FAKE_CLAUDE_LOG" ]]; then grep -c '^mcp add' "$FAKE_CLAUDE_LOG"; else echo 0; fi; }

p=$(make_nuxt)
PATH="$bin:$PATH" run "$p" --force
assert_eq "no index → nothing registered" "0" "$(add_count)"
assert_eq "no index → no Code Index block" "0" "$(grep -c '<!-- BEGIN CODE INDEX' "$p/CLAUDE.md")"

mkdir -p "$p/.codegraph"
PATH="$bin:$PATH" run "$p" --refresh
PATH="$bin:$PATH" run "$p" --refresh
assert_eq "existing index → registered exactly once" "1" "$(add_count)"
assert_true "registered at local scope with serve --mcp" grep -qx 'mcp add --scope local codegraph -- codegraph serve --mcp' "$FAKE_CLAUDE_LOG"
assert_eq "Code Index block present once" "1" "$(grep -c '<!-- BEGIN CODE INDEX' "$p/CLAUDE.md")"
assert_true ".codegraph/ gitignored" grep -qxF ".codegraph/" "$p/.gitignore"

rm -f "$FAKE_CLAUDE_LOG" "$FAKE_CLAUDE_STATE"
c=$(tmp_dir)
touch "$c/craft"; echo '{"require":{"craftcms/cms":"^5.0"}}' > "$c/composer.json"; mkdir -p "$c/.codegraph"
PATH="$bin:$PATH" run "$c" --force
assert_eq "PHP CMS stack (craftcms) never registered" "0" "$(add_count)"

# ============================================================================
echo -e "\n${CYAN}=== MEMORY.md → OKF migration (automatic with --okf-memory) ===${NC}\n"
# ============================================================================

make_memory_project() {
  local d
  d=$(tmp_dir)
  touch "$d/nuxt.config.ts"
  echo '{"name":"m","dependencies":{"nuxt":"3.11.0"}}' > "$d/package.json"
  cat > "$d/MEMORY.md" <<'MEM'
# m - Project Memory

## Project Identity

### Overview
A members site for a regional club.

### Repository
git@example.com:club/site.git

## Architecture

### Tech Stack
Nuxt 3 with a Craft GraphQL backend.

### Directory Map
- `pages/` — routes

## Design System

### Design Tokens
Brand green is #2E7D32.

## Third-Party Integrations

### Environment Variables
CRAFT_API_URL, STRIPE_KEY

## Decision Log

### DEC-001: Use Craft GraphQL rather than REST
Typed schema, one round trip.

### DEC-002: No front-end build step
The theme ships plain CSS.

## Active Context

### Current Focus
Rebuilding the members area.

## Session Handoff

### Next Steps
Finish the login flow.

## Empty Section

_None recorded._

## Memory Maintenance

Boilerplate that should never be migrated.
MEM
  echo "$d"
}

m=$(make_memory_project)
# MEMORY.md is history, never rewritten — baseline taken before the first migration.
before_sha=$(shasum "$m/MEMORY.md" | cut -d' ' -f1)
run "$m" --okf-memory --force

assert_true "migration: architecture concept created" test -f "$m/.okf/concepts/architecture.md"
assert_true "migration: design system concept created" test -f "$m/.okf/concepts/design-system.md"
assert_true "migration: integrations concept created" test -f "$m/.okf/concepts/integrations.md"
assert_true "migration: project identity concept created" test -f "$m/.okf/concepts/project-identity.md"
assert_true "migration: decision split per DEC entry (DEC-001)" test -f "$m/.okf/decisions/dec-001.md"
assert_true "migration: decision split per DEC entry (DEC-002)" test -f "$m/.okf/decisions/dec-002.md"

assert_eq "migration: architecture carries its type" "architecture" \
  "$(sed -nE 's/^type:[[:space:]]*//p' "$m/.okf/concepts/architecture.md" | head -1)"
assert_eq "migration: decisions carry their type" "decision" \
  "$(sed -nE 's/^type:[[:space:]]*//p' "$m/.okf/decisions/dec-001.md" | head -1)"
assert_true "migration: frontmatter records the source" \
  grep -qE '^source:[[:space:]]*MEMORY\.md' "$m/.okf/concepts/architecture.md"

assert_true "migration: body content carried over" \
  grep -qF "Craft GraphQL backend" "$m/.okf/concepts/architecture.md"
assert_true "migration: decision body carried over" \
  grep -qF "one round trip" "$m/.okf/decisions/dec-001.md"

assert_true "migration: session sections went to handoff.md" \
  grep -qF "Rebuilding the members area" "$m/.okf/handoff.md"
assert_true "migration: next steps went to handoff.md" \
  grep -qF "Finish the login flow" "$m/.okf/handoff.md"

assert_false "migration: boilerplate section skipped" test -f "$m/.okf/concepts/memory-maintenance.md"
assert_false "migration: placeholder-only section skipped" test -f "$m/.okf/concepts/empty-section.md"

assert_true "migration: index links the architecture concept" \
  grep -qF "(/concepts/architecture.md)" "$m/.okf/index.md"
assert_true "migration: index links decisions under Decisions" \
  awk '/^## Decisions/{f=1;next} /^## /{f=0} f && /dec-001\.md/{found=1} END{exit !found}' "$m/.okf/index.md"
assert_true "migration: index links integrations under Integrations" \
  awk '/^## Integrations/{f=1;next} /^## /{f=0} f && /integrations\.md/{found=1} END{exit !found}' "$m/.okf/index.md"

assert_true "migration: recorded in log.md" grep -qF "MEMORY.md" "$m/.okf/log.md"
assert_true "migration: bundle is still conformant" bash "$CHECKER" "$m/.okf"
assert_eq "migration: no conformance errors" "0" \
  "$(check_output "$m/.okf" | sed -nE 's/.*, ([0-9]+) error\(s\).*/\1/p' | head -1)"


# Idempotence: a second run must not duplicate, and must not clobber an edit.
printf '\nHand-edited note.\n' >> "$m/.okf/concepts/architecture.md"
edited_sha=$(shasum "$m/.okf/concepts/architecture.md" | cut -d' ' -f1)
links_before=$(grep -c "(/concepts/\|(/decisions/" "$m/.okf/index.md")
run "$m" --okf-memory --force
assert_eq "migration: MEMORY.md never modified" "$before_sha" "$(shasum "$m/MEMORY.md" | cut -d' ' -f1)"
assert_eq "migration: an edited concept is not clobbered" "$edited_sha" \
  "$(shasum "$m/.okf/concepts/architecture.md" | cut -d' ' -f1)"
assert_eq "migration: index links not duplicated" "$links_before" \
  "$(grep -c "(/concepts/\|(/decisions/" "$m/.okf/index.md")"
assert_eq "migration: handoff not duplicated" "1" \
  "$(grep -c "Rebuilding the members area" "$m/.okf/handoff.md")"

# A project with no MEMORY.md must be unaffected.
n=$(tmp_dir)
touch "$n/nuxt.config.ts"; echo '{"name":"n","dependencies":{"nuxt":"3.11.0"}}' > "$n/package.json"
run "$n" --okf-memory --force
assert_true "no MEMORY.md: bundle still created" test -f "$n/.okf/index.md"
assert_false "no MEMORY.md: no concepts invented" test -d "$n/.okf/concepts"
assert_true "no MEMORY.md: bundle conformant" bash "$CHECKER" "$n/.okf"

# Without --okf-memory nothing is migrated.
q=$(make_memory_project)
run "$q" --force
assert_false "without --okf-memory: no bundle" test -d "$q/.okf"
assert_true "without --okf-memory: MEMORY.md still in use" test -f "$q/MEMORY.md"

# Never follow a symlink planted in a cloned repo: writes would land outside the project.
outside=$(tmp_dir)
s=$(make_memory_project)
mkdir -p "$s/.okf"
ln -s "$outside" "$s/.okf/concepts"
run "$s" --okf-memory --force
assert_eq "symlinked concepts dir: nothing written outside the project" "" "$(ls -A "$outside")"

s=$(make_memory_project)
mkdir -p "$s/.okf/concepts"
ln -s "$outside/planted.md" "$s/.okf/concepts/architecture.md"
run "$s" --okf-memory --force
assert_false "dangling symlinked concept: its target is never created" test -e "$outside/planted.md"
# A link out of the project stops the whole run (every path ai-config writes is checked first),
# rather than skipping one file and carrying on: a planted link is a sign of tampering.
assert_false "dangling symlinked concept: the run stops before writing anything" test -f "$s/.okf/concepts/design-system.md"

secret_dir=$(tmp_dir)
printf '## Architecture\n\nOUTSIDE-SECRET\n' > "$secret_dir/notes.md"
s=$(make_memory_project)
rm "$s/MEMORY.md"
ln -s "$secret_dir/notes.md" "$s/MEMORY.md"
run "$s" --okf-memory --force
assert_false "symlinked MEMORY.md: outside content never copied in" grep -rqF "OUTSIDE-SECRET" "$s/.okf"

# ============================================================================
echo -e "\n${CYAN}=== Log-entry check (change-log-check.sh) ===${NC}\n"
# ============================================================================

clc_project() {  # a git project with one file
  local p; p=$(tmp_dir)
  git -C "$p" init -q; git -C "$p" config user.email t@example.com; git -C "$p" config user.name t; git -C "$p" config commit.gpgsign false
  echo '{"dependencies":{"next":"15"}}' > "$p/package.json"; touch "$p/next.config.js"; echo one > "$p/app.js"
  echo "$p"
}
deploy() { local p="$1"; shift; "$SETUP_SCRIPT" --project="$p" --no-superpowers --skip-vscode "$@" < /dev/null 2>&1; }
clc_count() { jq '[.hooks[]?[]?.hooks[]?.command | select(test("change-log-check"))] | length' "$1" 2>/dev/null || echo 0; }
stop_status() {  # run the command the settings register, as Claude Code would
  local c; c=$(jq -r '.hooks.Stop[].hooks[].command | select(test("change-log-check"))' "$1/.claude/settings.local.json")
  printf '{"stop_hook_active":false}' | (cd "$1" && CLAUDE_PROJECT_DIR="$1" bash -c "$c") >/dev/null 2>&1; echo $?
}

p=$(clc_project); deploy "$p" --okf-memory --force >/dev/null
assert_true "the hook is deployed and executable" test -x "$p/.claude/hooks/change-log-check.sh"
assert_eq "SessionStart and Stop are registered once each" 2 "$(clc_count "$p/.claude/settings.local.json")"
assert_true "the guard's own hook is still there" jq -e '.hooks.PreToolUse[].hooks[].command | select(test("safety-guard"))' "$p/.claude/settings.local.json"
assert_true "CLAUDE.md says a hook checks" grep -q "Stop hook checks" "$p/CLAUDE.md"
assert_eq "first stop records the baseline" 0 "$(stop_status "$p")"
echo two > "$p/app.js"
assert_eq "an unlogged edit is sent back" 2 "$(stop_status "$p")"
echo '- Changed app.js.' >> "$p/.okf/log.md"
assert_eq "and accepted once logged" 0 "$(stop_status "$p")"

jq '.hooks.Stop += [{"hooks":[{"type":"command","command":"echo mine"}]}]' "$p/.claude/settings.local.json" > "$p/s" && mv "$p/s" "$p/.claude/settings.local.json"
deploy "$p" --refresh >/dev/null
assert_eq "--refresh doesn't register it twice" 2 "$(clc_count "$p/.claude/settings.local.json")"
assert_true "--refresh keeps the project's other hooks" grep -q 'echo mine' "$p/.claude/settings.local.json"

# A copy installed by hand under .claude/scripts/ moves to the standard place.
mv "$p/.claude/hooks/change-log-check.sh" "$p/.claude/scripts/"; echo '#' > "$p/.claude/scripts/test-change-log-check.sh"
jq '{hooks:{Stop:[{hooks:[{type:"command",command:"bash \"$CLAUDE_PROJECT_DIR\"/.claude/scripts/change-log-check.sh stop"},{type:"command",command:"echo shared"}]}]}}' -n > "$p/.claude/settings.json"
deploy "$p" --refresh >/dev/null
assert_eq "the old registration is removed" 0 "$(clc_count "$p/.claude/settings.json")"
assert_true "other shared hooks stay" grep -q 'echo shared' "$p/.claude/settings.json"
assert_false "the old script and its test are gone" ls "$p/.claude/scripts/change-log-check.sh" "$p/.claude/scripts/test-change-log-check.sh"
assert_true "they were backed up" bash -c 'ls "$1"/.claude/ai-config/backups/*/.claude/scripts/change-log-check.sh' _ "$p"
assert_true "the standard copy is there" test -x "$p/.claude/hooks/change-log-check.sh"

# Registered by the team in the committed settings: not registered again in the personal ones.
jq -n 'def h($m): [{hooks:[{type:"command",command:("bash \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/change-log-check.sh " + $m)}]}]; {hooks:{Stop:h("stop"),SessionStart:h("session-start")}}' > "$p/.claude/settings.json"
jq '.hooks |= (del(.SessionStart) | .Stop |= map(select(any(.hooks[]; .command | test("change-log-check")) | not)))' "$p/.claude/settings.local.json" > "$p/s" && mv "$p/s" "$p/.claude/settings.local.json"
deploy "$p" --refresh >/dev/null
assert_eq "a shared registration isn't repeated locally" 0 "$(clc_count "$p/.claude/settings.local.json")"
rm "$p/.claude/settings.json"; deploy "$p" --refresh >/dev/null

"$SETUP_SCRIPT" --save-policy --project="$p" < /dev/null >/dev/null 2>&1
assert_false "--save-policy doesn't mention it while it's on" grep -q '^change-log-check' "$p/ai-config.conf"
sed 's/^\[options\]$/[options]\nchange-log-check = false/' "$p/ai-config.conf" > "$p/c" && mv "$p/c" "$p/ai-config.conf"
out=$(deploy "$p" --refresh)
assert_false "change-log-check = false is a known option" grep -q "unknown key 'change-log-check'" <<< "$out"
assert_eq "…and unregisters it" 0 "$(clc_count "$p/.claude/settings.local.json")"
assert_true "…keeping other hooks" grep -q 'echo mine' "$p/.claude/settings.local.json"
assert_false "…and CLAUDE.md no longer mentions the hook" grep -q "Stop hook checks" "$p/CLAUDE.md"
"$SETUP_SCRIPT" --save-policy --project="$p" < /dev/null >/dev/null 2>&1
assert_true "--save-policy keeps the opt-out" grep -q '^change-log-check = false' "$p/ai-config.conf"

p=$(clc_project); deploy "$p" --okf-memory --force >/dev/null
"$SETUP_SCRIPT" --uninstall --project="$p" --force < /dev/null >/dev/null 2>&1
assert_eq "--uninstall unregisters it" 0 "$(clc_count "$p/.claude/settings.local.json")"
p=$(clc_project); deploy "$p" --force >/dev/null
assert_eq "not registered without --okf-memory" 0 "$(clc_count "$p/.claude/settings.local.json")"

# ============================================================================
echo -e "\n${CYAN}=== Moving from MEMORY.md ===${NC}\n"
# ============================================================================

p=$(clc_project)
cat > "$p/MEMORY.md" <<'EOF'
# Memory

## Architecture

| Layer | Technology | Notes |
|---|---|---|
| Web | Next.js | app router |

The site is a Next.js app behind a CDN. It has two workers.

## Known Issues

- **Slow build** on the first run

## Integrations

| Service | Use |
|---|---|
| Mail | receipts |
EOF
deploy "$p" --okf-memory --force > "$p/out.txt"
assert_true "a table is skipped for the first sentence" grep -qF '(/concepts/architecture.md) — The site is a Next.js app behind a CDN.' "$p/.okf/index.md"
assert_true "a list gives its first item, without markup" grep -qF '(/concepts/known-issues.md) — Slow build on the first run' "$p/.okf/index.md"
assert_true "only a table: no description" grep -qE '\(/concepts/integrations\.md\)$' "$p/.okf/index.md"
assert_true "the handoff asks for the notes to be checked" grep -q "Compare the notes migrated from MEMORY.md with the code" "$p/.okf/handoff.md"
assert_eq "okf-memory.md lists .okf/** once" 1 "$(grep -c '"\.okf/\*\*"' "$p/.claude/rules/okf-memory.md")"

# The handoff is rewritten every session; the old one in MEMORY.md must not come back.
printf '\n## Session Handoff\n\nOld unfinished work.\n' >> "$p/MEMORY.md"
cp "$p/.okf/handoff.md" "$p/h.md"; printf -- '---\ntype: Session Handoff\ntitle: Session Handoff\n---\n\n# Last Session\n\nNew work.\n' > "$p/.okf/handoff.md"
deploy "$p" --refresh >/dev/null
assert_false "a rewritten handoff doesn't get the old one back" grep -q 'Old unfinished work' "$p/.okf/handoff.md"
cp "$p/h.md" "$p/.okf/handoff.md"; deploy "$p" --refresh >/dev/null
assert_true "an untouched handoff does get it" grep -q 'Old unfinished work' "$p/.okf/handoff.md"

printf '\n## Memory\n\nLog every change in `MEMORY.md`.\n' >> "$p/CLAUDE.md"
out=$(deploy "$p" --refresh)
line=$(grep -n 'Log every change in' "$p/CLAUDE.md" | cut -d: -f1)
assert_true "an older MEMORY.md instruction is pointed out by line" grep -q "CLAUDE.md line $line" <<< "$out"
assert_eq "and the notes task isn't added twice" 1 "$(grep -c 'Compare the notes migrated' "$p/.okf/handoff.md")"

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
