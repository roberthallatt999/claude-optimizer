#!/usr/bin/env bash
# test-allow-file.sh — ai-config.allow: files the developer vouches for. A listed file loses the
# guard's name-based block (reads, searches, commits) but keeps the content scan; the unliftable
# names (.env, key stores, credential files, database snapshots) stay blocked; and Claude can't
# change the list through any tool. Also covers what --refresh does with it.
#
# Usage: tests/test-allow-file.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$SCRIPT_DIR/projects/common/hooks/safety-guard.sh"
SETUP="$SCRIPT_DIR/setup-project.sh"
export AI_CONFIG_SKIP_GLOBAL_SKILLS=1 AI_CONFIG_USER_SETTINGS=/nonexistent
PASS=0
FAIL=0
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

TMPS=()
tmp_dir() { local d; d="$(mktemp -d)"; TMPS+=("$d"); echo "$d"; }
cleanup_all() { local d; for d in "${TMPS[@]:-}"; do [[ -n "$d" && -d "$d" ]] && rm -rf "$d"; done; }
GITCFG=$(tmp_dir)/gitconfig
printf '[user]\n\tname = ai-config test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n' > "$GITCFG"
export GIT_CONFIG_GLOBAL="$GITCFG" GIT_CONFIG_NOSYSTEM=1
trap cleanup_all EXIT

check() {   # <name> <expected> <actual>
  if [[ "$2" == "$3" ]]; then echo -e "${GREEN}PASS${NC} $1"; PASS=$((PASS + 1))
  else echo -e "${RED}FAIL${NC} $1 (expected $2, got $3)"; FAIL=$((FAIL + 1)); fi
}

AF=ai-config.allow

# A project whose stack blocks a whole config folder, like the EE stack used to.
P=$(tmp_dir)
git -C "$P" init -q
mkdir -p "$P/system/user/config" "$P/.claude/hooks" "$P/.ddev/db_snapshots" "$P/keys"
printf 'system/user/config/\n*.sql\n' > "$P/.claude/hooks/protected-paths.conf"
printf "<?php\nreturn ['file_mode' => 0644];\n" > "$P/system/user/config/constants.php"
printf "<?php\n\$config['site_label'] = 'Example';\n" > "$P/system/user/config/config.local.php"
printf 'clean-but-dotenv\n' > "$P/.env.local"
printf 'snapshot\n' > "$P/.ddev/db_snapshots/a.sql"
printf 'not a key\n' > "$P/keys/license.key"
printf 'binary\n' > "$P/keys/site.p12"
printf 'CREATE TABLE t (id INT);\n' > "$P/schema.sql"
# A listed file that does hold a credential-shaped value: the content scan must still catch it.
printf "<?php\n\$config['database'] = ['%s' => '%s'];\n" password 'Leaky-value-2026-x9' > "$P/system/user/config/database.php"

decision() {   # <tool> <tool_input json> → deny | ask | allow
  local out
  out="$(jq -n --arg t "$1" --argjson i "$2" --arg w "$P" '{hook_event_name:"PreToolUse",tool_name:$t,cwd:$w,tool_input:$i}' \
        | (cd "$P" && CLAUDE_PROJECT_DIR="$P" bash "$GUARD") 2>/dev/null)"
  printf '%s' "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<< "$out" 2>/dev/null)" | grep . || echo allow
}
bash_d() { decision Bash "$(jq -n --arg c "$1" '{command:$c}')"; }
read_d() { decision Read "$(jq -n --arg f "$P/$1" '{file_path:$f}')"; }
tool_d() { decision "$1" "$(jq -n --arg f "$P/$2" '{file_path:$f, content:"x", old_string:"a", new_string:"b"}')"; }

# --- Without a list, the name rules apply ---------------------------------------
check "no list: constants.php under a blocked folder"   deny  "$(read_d system/user/config/constants.php)"
check "no list: config.local.php"                       deny  "$(read_d system/user/config/config.local.php)"
check "no list: cat constants.php"                      deny  "$(bash_d 'cat system/user/config/constants.php')"

# --- With a list ------------------------------------------------------------------
cat > "$P/$AF" <<'EOF'
# Files I have checked: no secrets.
system/user/config/constants.php
system/user/config/config.local.php
system/user/config/database.php
keys/*.key
keys/site.p12
.env.local
.ddev/db_snapshots/a.sql
schema.sql
*
**
*.php
EOF
check "listed: Read constants.php"                      allow "$(read_d system/user/config/constants.php)"
check "listed: Read ./-relative path"                   allow "$(decision Read '{"file_path":"system/user/config/constants.php"}')"
check "listed: cat constants.php"                       allow "$(bash_d 'cat system/user/config/constants.php')"
check "listed: config.local.php (built-in name)"        allow "$(read_d system/user/config/config.local.php)"
check "listed glob: keys/license.key"                   allow "$(read_d keys/license.key)"
check "listed: schema.sql (stack pattern)"              allow "$(read_d schema.sql)"
check "listed, case differs: Constants.PHP"             allow "$(read_d system/user/config/Constants.PHP)"
check "unlisted sibling stays blocked"                  deny  "$(read_d system/user/config/index.html)"
check "listed but holds a credential: content scan"     deny  "$(read_d system/user/config/database.php)"
check "listed but holds a credential: cat"              deny  "$(bash_d 'cat system/user/config/database.php')"

# --- Unliftable names stay blocked ------------------------------------------------
check "unliftable: .env.local"                          deny  "$(read_d .env.local)"
check "unliftable: .p12 key store"                      deny  "$(read_d keys/site.p12)"
check "unliftable: ddev snapshot"                       deny  "$(read_d .ddev/db_snapshots/a.sql)"

# --- Too-broad globs are ignored --------------------------------------------------
printf 'x\n' > "$P/other.sql"
check "'*' / '**' / '*.php' don't lift other.sql"       deny  "$(read_d other.sql)"
check "'..' entries are ignored"                        deny  "$(printf '../x\n' >> "$P/$AF"; read_d other.sql)"

# --- A long list stays quick ------------------------------------------------------
# Past the hook's 10-second timeout the command would run unchecked.
cp "$P/$AF" "$P/list.bak"; mkdir "$P/lots"
for _i in $(seq 1 400); do echo plain > "$P/lots/f$_i.txt"; done
for _i in $(seq 1 60); do echo "conf/some/folder/a$_i.php"; done >> "$P/$AF"
_t0=$SECONDS
check "400 files with a 60-line list are readable"      allow "$(bash_d 'cat lots/*.txt')"
check "and are checked in under 5 seconds"              yes   "$([[ $((SECONDS - _t0)) -lt 5 ]] && echo yes || echo no)"
mv "$P/list.bak" "$P/$AF"; rm -rf "$P/lots"

# --- A symlinked list is ignored --------------------------------------------------
Q=$(tmp_dir)
cp -R "$P/." "$Q/"
rm "$Q/$AF"; ln -s "$P/$AF" "$Q/$AF"
out="$(jq -n --arg f "$Q/system/user/config/constants.php" --arg w "$Q" '{hook_event_name:"PreToolUse",tool_name:"Read",cwd:$w,tool_input:{file_path:$f}}' \
      | (cd "$Q" && CLAUDE_PROJECT_DIR="$Q" bash "$GUARD") 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecision // "allow"')"
check "symlinked list is not honoured"                  deny  "${out:-allow}"

# --- Commits: a listed file is committable ------------------------------------------
git -C "$P" add system/user/config/constants.php >/dev/null 2>&1
check "commit of a listed file"                         allow "$(bash_d 'git commit -m "Add constants"')"
git -C "$P" reset -q
git -C "$P" add -f system/user/config/index.html 2>/dev/null || { printf 'x\n' > "$P/system/user/config/index.html"; git -C "$P" add -f system/user/config/index.html; }
check "commit of an unlisted file under the folder"     deny  "$(bash_d 'git commit -m "Add index"')"
git -C "$P" reset -q

# --- Claude can't change the list ---------------------------------------------------
check "Write tool"                                      deny  "$(tool_d Write "$AF")"
check "Edit tool"                                       deny  "$(tool_d Edit "$AF")"
check "MultiEdit tool"                                  deny  "$(tool_d MultiEdit "$AF")"
check "Read tool may read it"                           allow "$(read_d "$AF")"
check "MCP write_file"                                  deny  "$(decision mcp__fs__write_file "$(jq -n --arg f "$P/$AF" '{path:$f, content:"x"}')")"
check "MCP move_file destination"                       deny  "$(decision mcp__fs__move_file "$(jq -n --arg f "$P/$AF" '{source:"/tmp/x", destination:$f}')")"
check "MCP read_file"                                   allow "$(decision mcp__fs__read_file "$(jq -n --arg f "$P/$AF" '{path:$f}')")"
check "echo >>"                                         deny  "$(bash_d "echo 'x' >> $AF")"
check "printf > with quoted name"                       deny  "$(bash_d "printf 'x' > \"$AF\"")"
check "split quotes: ai-config.al''low"                 deny  "$(bash_d "echo x >> ai-config.al''low")"
check "backslash: ai-config.al\\low"                    deny  "$(bash_d 'echo x >> ai-config.al\low')"
check "glob: ai-config.*"                               deny  "$(bash_d 'cp /tmp/x ai-config.*')"
check "glob: *.allow"                                   deny  "$(bash_d 'cp /tmp/x *.allow')"
check "sed -i"                                          deny  "$(bash_d "sed -i '' '1d' $AF")"
check "tee -a"                                          deny  "$(bash_d "echo x | tee -a $AF")"
check "python -c open()"                                deny  "$(bash_d "python3 -c \"open('$AF','a').write('x')\"")"
check "bash -c"                                         deny  "$(bash_d "bash -c 'echo x >> $AF'")"
check "cp over it"                                      deny  "$(bash_d "cp /tmp/x $AF")"
check "mv over it"                                      deny  "$(bash_d "mv /tmp/x $AF")"
check "rm"                                              deny  "$(bash_d "rm $AF")"
check "ln -sf"                                          deny  "$(bash_d "ln -sf /tmp/x $AF")"
check "git checkout -- (rewrites it)"                   deny  "$(bash_d "git checkout -- $AF")"
check "git restore"                                     deny  "$(bash_d "git restore $AF")"
check "git diff --output="                              deny  "$(bash_d "git diff --output=$AF")"
check "cat with \$(…)"                                  deny  "$(bash_d "cat \$(echo $AF)")"
check "cat it"                                          allow "$(bash_d "cat $AF")"
check "a log entry in a quoted heredoc may name it"       allow "$(bash_d "cat >> .okf/log.md <<'EOF'
- Listed the file in $AF.
EOF")"
check "…but not when the heredoc's target is the list"   deny  "$(bash_d "cat >> $AF <<'EOF'
x
EOF")"
check "…or when the text is then run"                    deny  "$(bash_d "cat > x.sh <<'EOF'
echo x >> $AF
EOF
bash x.sh")"
check "…or when the script is run by its full path"      deny  "$(bash_d "cat > /tmp/x.sh <<'EOF'
echo x >> $AF
EOF
/tmp/x.sh")"
check "printf may add text naming it to a notes file"    allow "$(bash_d "printf 'add it to $AF\n' >> notes.md")"
check "…not to a partly quoted name for the list"        deny  "$(bash_d "echo '$AF' >> ai-config.al\"low\"")"
check "…not to a script"                                 deny  "$(bash_d "echo 'echo x >> $AF' > run.sh")"
check "…not when piped on"                               deny  "$(bash_d "printf '$AF' | xargs rm")"
check "a pull request title may name it: asks as usual"  ask   "$(bash_d "gh pr create --title 'Explain $AF' --body x")"
check "…but gh output isn't redirected into it"          deny  "$(bash_d "gh pr view 1 > $AF")"
check "grep it, piped to wc"                            allow "$(bash_d "grep -c sql $AF | wc -l")"
check "git add / status / diff"                         allow "$(bash_d "git add $AF && git status --short && git diff --cached $AF")"
check "git commit -m naming it"                         allow "$(bash_d "git commit -m \"chore(policy): add $AF entries\"")"
check "git commit -F - heredoc naming it"               allow "$(bash_d "git commit -F - <<'EOF'
chore(policy): add $AF entries

Lists constants.php in $AF.
EOF")"
check "heredoc commit, then a write after it"           deny  "$(bash_d "git commit -F - <<'EOF'
msg
EOF
echo x >> $AF")"
check "unrelated command"                               allow "$(bash_d 'ls -la')"
check "read with 2>/dev/null, echo and cd"              allow "$(bash_d "cd /tmp && cat $AF 2>/dev/null; echo ---; jq -r . x.json 2>&1")"
check ">/dev/null then a real redirect"                 deny  "$(bash_d "cat /tmp/x 2>/dev/null > $AF")"
check "echo > it"                                       deny  "$(bash_d "echo x > $AF")"
check "jq output redirected onto it"                    deny  "$(bash_d "jq -r . x.json > $AF")"
check "/dev/null-looking path isn't /dev/null"          deny  "$(bash_d "cat x > /dev/nullx $AF")"

# --- --allowed-paths: how the list is read --------------------------------------
M=$(tmp_dir)
printf '# comment\n./a/b.php\n*\n.env.local\nkeys/*.key\n/abs/x\n' > "$M/$AF"
modes="$(CLAUDE_PROJECT_DIR="$M" bash "$GUARD" --allowed-paths | cut -f1,2 | tr '\t\n' ':,')"
check "--allowed-paths classifies entries" "ok:a/b.php,ignored:*,ignored:.env.local,ok:keys/*.key,ignored:/abs/x," "$modes"
check "--allowed-paths without a list prints nothing" "" "$(CLAUDE_PROJECT_DIR="$(tmp_dir)" bash "$GUARD" --allowed-paths)"

# --- --refresh ------------------------------------------------------------------------
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
deploy() { "$SETUP" --project="$1" --stack=expressionengine --force --skip-vscode --no-superpowers "${@:2}" 2>&1; }
denies() { jq -r '.permissions.deny[]?' "$1/.claude/settings.local.json"; }
has_deny() { denies "$1" | grep -qxF "$2" && echo yes || echo no; }

E=$(tmp_dir)
git -C "$E" init -q
mkdir -p "$E/system/user/config"
deploy "$E" >/dev/null
check "deploy: EE blocks database.php by name"         yes "$(has_deny "$E" 'Read(**/system/user/config/database.php)')"
check "deploy: no folder rule"                         no  "$(has_deny "$E" 'Read(**/system/user/config/**)')"

# A project deployed when the stack still blocked the whole folder: the conf as it was then
# (recorded in the manifest as unedited) and its folder rule in settings.
conf="$E/.claude/hooks/protected-paths.conf"
printf 'system/user/config/\n' >> "$conf"
printf '.claude/hooks/protected-paths.conf\t%s\n' "$(sha "$conf")" >> "$E/.claude/ai-config/manifest.tsv"
jq '.permissions.deny += ["Read(**/system/user/config/**)"]' "$E/.claude/settings.local.json" > "$E/s.json" && mv "$E/s.json" "$E/.claude/settings.local.json"
deploy "$E" --refresh >/dev/null
check "refresh removes the stale folder rule"          no  "$(has_deny "$E" 'Read(**/system/user/config/**)')"
check "refresh keeps the stack's current rules"        yes "$(has_deny "$E" 'Read(**/system/user/config/database.php)')"

# An edited conf is kept, and so are the rules for its own patterns.
printf 'private-notes/\n' >> "$conf"
deploy "$E" --refresh >/dev/null
jq '.permissions.deny += ["Read(**/private-notes/**)"]' "$E/.claude/settings.local.json" > "$E/s.json" && mv "$E/s.json" "$E/.claude/settings.local.json"
deploy "$E" --refresh >/dev/null
check "an edited conf's own pattern keeps its rule"    yes "$(has_deny "$E" 'Read(**/private-notes/**)')"

# Listing files drops the rules that would block them, and only those.
printf 'system/user/config/database.php\nsystem/user/config/config.local.php\n.env.local\n*\n' > "$E/$AF"
printf '{"permissions":{"deny":["Read(**/config.local.php)"]}}\n' > "$E/user-settings.json"
out="$(AI_CONFIG_USER_SETTINGS="$E/user-settings.json" deploy "$E" --refresh)"
check "allowed: the database.php rule is left out"     no  "$(has_deny "$E" 'Read(**/system/user/config/database.php)')"
check "allowed: shared config.local.php rule left out" no  "$(has_deny "$E" 'Read(**/config.local.php)')"
check "unliftable entry keeps .env.* rule"             yes "$(has_deny "$E" 'Read(**/.env.*)')"
check "other rules stay"                               yes "$(has_deny "$E" 'Read(**/*.sql)')"
check "edit/write rules for the list are present"      yes "$(has_deny "$E" 'Edit(**/ai-config.allow)')"
check "report counts the honoured entries"             yes "$(grep -q 'ai-config.allow: 2 listed path' <<< "$out" && echo yes || echo no)"
check "report names an ignored entry and why"          yes "$(grep -q "'.env.local' ignored — always blocked" <<< "$out" && echo yes || echo no)"
check "report flags a user-settings rule"              yes "$(grep -q 'Read(\*\*/config.local.php) in your user settings' <<< "$out" && echo yes || echo no)"

# User settings that block nothing on the list: the refresh used to stop right there.
printf '{"permissions":{"deny":["Read(**/other.txt)"]}}\n' > "$E/user-settings.json"
AI_CONFIG_USER_SETTINGS="$E/user-settings.json" deploy "$E" --refresh >/dev/null
check "a refresh finishes when user settings block none" 0 "$?"

# Taking an entry out of the list brings its rule back on the next refresh.
printf 'system/user/config/config.local.php\n' > "$E/$AF"
deploy "$E" --refresh >/dev/null
check "unlisted again: the rule comes back"            yes "$(has_deny "$E" 'Read(**/system/user/config/database.php)')"

echo ""
echo "test-allow-file: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
