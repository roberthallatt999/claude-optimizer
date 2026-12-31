#!/usr/bin/env bash
# test-secret-scanning.sh — Content scanning in safety-guard.sh.
#
# Path rules only block what we can name. These tests cover the other half: a file
# whose name looks harmless but whose CONTENT carries a credential — a server log with
# a stack trace, a docker-compose.yml, a seeder, a Postman collection.
#
# Usage: tests/test-secret-scanning.sh
# Exit code: 0 = all pass, 1 = one or more failures

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$SCRIPT_DIR/projects/common/hooks/safety-guard.sh"
PASS=0
FAIL=0

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

command -v jq >/dev/null 2>&1 || { echo "jq is required to run these tests"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

rep() { printf "%${2}s" | tr ' ' "$1"; }

# Credentials the guard must never echo back in its reason string. Built from split
# literals and runs of a repeated character so the fixtures keep the SHAPE of a real key
# without ever being one — GitHub push protection rejects this repository otherwise, and
# it is right to: a literal AKIA... in a committed file is indistinguishable from a leak.
LIVE_AWS_KEY="AK""IA$(rep Q 16)"
LIVE_ANTHROPIC="sk-""ant-api03-$(rep z 30)"

# decision <tool> <json-tool-input> → deny | ask | allow
decision() {
  local out
  out=$(printf '{"tool_name":"%s","tool_input":%s}' "$1" "$2" \
    | (cd "$WORK" && CLAUDE_PROJECT_DIR="$WORK" bash "$GUARD" 2>/dev/null))
  [[ -z "$out" ]] && { echo "allow"; return; }
  jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<< "$out" 2>/dev/null || echo "allow"
}

reason() {
  local out
  out=$(printf '{"tool_name":"%s","tool_input":%s}' "$1" "$2" \
    | (cd "$WORK" && CLAUDE_PROJECT_DIR="$WORK" bash "$GUARD" 2>/dev/null))
  jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<< "$out" 2>/dev/null
}

read_of()  { printf '{"file_path":"%s"}' "$1"; }
bash_of()  { jq -n --arg c "$1" '{command:$c}'; }
write_of() { jq -n --arg p "$1" --arg c "$2" '{file_path:$p, content:$c}'; }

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
  if "$@" >/dev/null 2>&1; then
    echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  else
    echo -e "${RED}FAIL${NC} $name"; FAIL=$((FAIL + 1))
  fi
}

assert_false() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo -e "${RED}FAIL${NC} $name"; FAIL=$((FAIL + 1))
  else
    echo -e "${GREEN}PASS${NC} $name"; PASS=$((PASS + 1))
  fi
}

# ============================================================================
echo -e "\n${CYAN}=== Server logs: readable when clean, blocked when dirty ===${NC}\n"
# ============================================================================

mkdir -p "$WORK/storage/logs" "$WORK/wp-content"

cat > "$WORK/storage/logs/clean.log" <<'EOF'
[2026-09-18 09:14:02] production.INFO: Cache warmed in 412ms
[2026-09-18 09:14:07] production.ERROR: View [home.index] not found
  at /var/www/app/Http/Controllers/PageController.php:88
EOF

cat > "$WORK/storage/logs/laravel.log" <<EOF
[2026-09-18 09:14:02] production.INFO: Booting
[2026-09-18 09:14:09] production.ERROR: SQLSTATE[HY000] [1045] Access denied
  connection: mysql://forge:Tr0ub4dor-b1ll@10.0.0.14:3306/forge_production
  at /var/www/app/Providers/AppServiceProvider.php:41
EOF

cat > "$WORK/wp-content/debug.log" <<EOF
[18-Sep-2026 09:20:11 UTC] PHP Notice: undefined index 'foo'
[18-Sep-2026 09:20:12 UTC] Stripe call failed, key=${LIVE_ANTHROPIC}
EOF

assert_eq "clean log is readable" "allow" "$(decision Read "$(read_of storage/logs/clean.log)")"
assert_eq "log with a DB connection string is denied" "deny" "$(decision Read "$(read_of storage/logs/laravel.log)")"
assert_eq "log with an API token is denied" "deny" "$(decision Read "$(read_of wp-content/debug.log)")"

r=$(reason Read "$(read_of storage/logs/laravel.log)")
assert_true "denial names the offending line number" grep -qE 'line' <<< "$r"
assert_false "denial never echoes the password" grep -qF 'Tr0ub4dor-b1ll' <<< "$r"
r=$(reason Read "$(read_of wp-content/debug.log)")
assert_false "denial never echoes the API token" grep -qF "$LIVE_ANTHROPIC" <<< "$r"

# ============================================================================
echo -e "\n${CYAN}=== Bash reads of the same files ===${NC}\n"
# ============================================================================

assert_eq "cat of a clean log is allowed" "allow" \
  "$(decision Bash "$(bash_of 'cat storage/logs/clean.log')")"
assert_eq "cat of a dirty log is denied" "deny" \
  "$(decision Bash "$(bash_of 'cat storage/logs/laravel.log')")"
assert_eq "tail of a dirty log is denied" "deny" \
  "$(decision Bash "$(bash_of 'tail -100 storage/logs/laravel.log')")"
assert_eq "grep over a dirty log is denied" "deny" \
  "$(decision Bash "$(bash_of 'grep -i error storage/logs/laravel.log')")"
assert_eq "ls of a dirty log is allowed (no content read)" "allow" \
  "$(decision Bash "$(bash_of 'ls -la storage/logs/laravel.log')")"

# ============================================================================
echo -e "\n${CYAN}=== Files that hide credentials but are not named like secrets ===${NC}\n"
# ============================================================================

cat > "$WORK/docker-compose.yml" <<'EOF'
services:
  db:
    image: mariadb:11
    environment:
      MYSQL_ROOT_PASSWORD: x9Kq2LmZpR4tVwYb
EOF

cat > "$WORK/UserSeeder.php" <<EOF
<?php
// Imports the ops account
\$token = '${LIVE_AWS_KEY}';
EOF

cat > "$WORK/postman_collection.json" <<EOF
{"auth":{"bearer":[{"key":"token","value":"${LIVE_ANTHROPIC}"}]}}
EOF

cat > "$WORK/runbook.md" <<'EOF'
# Restoring production
Connect with: postgres://deploy:9fJ2-kPq7Wm@db.internal:5432/app
EOF

assert_eq "docker-compose with a real root password is denied" "deny" \
  "$(decision Read "$(read_of docker-compose.yml)")"
assert_eq "seeder with an AWS key is denied" "deny" "$(decision Read "$(read_of UserSeeder.php)")"
assert_eq "postman collection with a bearer token is denied" "deny" \
  "$(decision Read "$(read_of postman_collection.json)")"
assert_eq "runbook with a connection string is denied" "deny" "$(decision Read "$(read_of runbook.md)")"

# ============================================================================
echo -e "\n${CYAN}=== Placeholders stay readable (or the guard is unusable) ===${NC}\n"
# ============================================================================

cat > "$WORK/.env.example" <<'EOF'
DB_PASSWORD=your_password_here
API_KEY=<your-api-key>
STRIPE_SECRET=sk_live_xxxxxxxxxxxxxxxxx
DATABASE_URL=mysql://user:password@localhost:3306/app
EOF

cat > "$WORK/config.sample.yml" <<'EOF'
database:
  password: ${DB_PASSWORD}
  token: CHANGEME
EOF

cat > "$WORK/app.ts" <<'EOF'
const key = process.env.API_KEY;
export const db = { password: process.env.DB_PASSWORD };
EOF

cat > "$WORK/README.md" <<'EOF'
Set DATABASE_URL=postgres://user:pass@host:5432/db in your .env
EOF

assert_eq ".env.example placeholders are readable" "allow" "$(decision Read "$(read_of .env.example)")"
assert_eq "sample config with \${VAR} is readable" "allow" "$(decision Read "$(read_of config.sample.yml)")"
assert_eq "source reading from process.env is readable" "allow" "$(decision Read "$(read_of app.ts)")"
assert_eq "README with a documented placeholder URL is readable" "allow" "$(decision Read "$(read_of README.md)")"

# AWS publishes AKIAIOSFODNN7EXAMPLE in its own docs. Blocking every page that quotes it
# would train people to ignore the guard, so a line saying "example" is forgiven.
printf 'aws_access_key_id = AKIAIOSFODNN7EXAMPLE\n' > "$WORK/aws-docs.md"
assert_eq "AWS's documented example key is forgiven" "allow" "$(decision Read "$(read_of aws-docs.md)")"

# ============================================================================
echo -e "\n${CYAN}=== Scan limits: fail closed, skip binaries ===${NC}\n"
# ============================================================================

printf 'ordinary source line\n%.0s' $(seq 1 50) > "$WORK/big.txt"
out=$(printf '{"tool_name":"Read","tool_input":{"file_path":"big.txt"}}' \
  | (cd "$WORK" && CLAUDE_PROJECT_DIR="$WORK" AI_CONFIG_SCAN_MAX_BYTES=64 bash "$GUARD" 2>/dev/null))
assert_true "a file too large to scan is denied, not waved through" \
  grep -q '"permissionDecision":"deny"' <<< "$out"
assert_true "the too-large denial explains itself" grep -qi "large" <<< "$out"

head -c 4096 /dev/urandom > "$WORK/image.bin"
assert_eq "binary files are not scanned or blocked" "allow" "$(decision Read "$(read_of image.bin)")"

assert_eq "a missing file is not blocked by the scanner" "allow" "$(decision Read "$(read_of does-not-exist.log)")"

# ============================================================================
echo -e "\n${CYAN}=== Writes: memory and knowledge files are denied, not merely asked ===${NC}\n"
# ============================================================================

assert_eq "credential written to MEMORY.md is denied" "deny" \
  "$(decision Write "$(write_of MEMORY.md "DB password is Tr0ub4dor-b1ll for mysql://forge:Tr0ub4dor-b1ll@10.0.0.14/db")")"
assert_eq "credential written to .okf/ is denied" "deny" \
  "$(decision Write "$(write_of .okf/concepts/db.md "token: $LIVE_ANTHROPIC")")"
assert_eq "credential written to ordinary source still asks" "ask" \
  "$(decision Write "$(write_of src/config.ts "const k = '$LIVE_AWS_KEY'")")"
assert_eq "placeholder written to MEMORY.md is allowed" "allow" \
  "$(decision Write "$(write_of MEMORY.md "Set DB_PASSWORD=<your-password> in .env")")"

# ============================================================================
echo -e "\n${CYAN}=== Every credential class is reachable through the anchor regex ===${NC}\n"
# ============================================================================
# secret_scan only runs the precise regexes over lines the cheap anchor pass returned.
# A pattern with no matching anchor is dead code, so each class gets a case here.

# Tokens are split across two literals ("AK" "IA") for the same reason test-safety-guard.sh
# does it: so this repository's own files never contain a credential-shaped string.
T_PEM="-----BEGIN RSA PRIVATE KEY-----"
T_AWS="AK""IA$(rep Q 16)"
T_STS="AS""IA$(rep Q 16)"
T_ANT="sk-""ant-api03-$(rep z 30)"
T_OAI="sk-""proj-$(rep z 30)"
T_STRIPE="sk_""live_$(rep 7 24)"
T_STRIPE_RK="rk_""live_$(rep 7 24)"
T_GHP="gh""p_$(rep A 36)"
T_GHPAT="github_""pat_$(rep A 44)"
T_GLPAT="gl""pat-$(rep A 24)"
T_SLACK="xo""xb-$(rep 7 16)"
T_GOOGLE="AI""za$(rep B 35)"
T_SENDGRID="S""G.$(rep A 20).$(rep B 20)"
T_NPM="np""m_$(rep A 36)"
T_MONGO="mongodb""+srv"   # in pieces: GitHub reports the whole address as a leaked credential
T_DO="dop_""v1_$(rep a 64)"
T_JWT="ey""J$(rep a 12).ey""J$(rep b 12).$(rep c 16)"

CLASSES="private key|$T_PEM
AWS access key|$T_AWS
AWS STS key|$T_STS
Anthropic key|$T_ANT
OpenAI project key|$T_OAI
Stripe live key|$T_STRIPE
Stripe restricted key|$T_STRIPE_RK
GitHub token|$T_GHP
GitHub fine-grained PAT|$T_GHPAT
GitLab PAT|$T_GLPAT
Slack token|$T_SLACK
Google API key|$T_GOOGLE
SendGrid key|$T_SENDGRID
npm token|$T_NPM
DigitalOcean token|$T_DO
JWT|$T_JWT
MySQL DSN|mysql://svc:R7kQm2Wp@10.0.0.9:3306/app
Postgres DSN|postgres://svc:R7kQm2Wp@10.0.0.9:5432/app
MongoDB SRV DSN|${T_MONGO}://svc:R7kQm2Wp@cluster.mongodb.net/app
Redis DSN|redis://svc:R7kQm2Wp@10.0.0.9:6379
AMQP DSN|amqp://svc:R7kQm2Wp@10.0.0.9:5672
Basic-auth URL|https://svc:R7kQm2Wp@internal.corp.net/hook
DB_PASSWORD assignment|DB_PASSWORD=R7kQm2WpZx4v
AWS secret assignment|aws_secret_access_key=$(rep A 20)$(rep b 20)
client_secret assignment|client_secret=R7kQm2WpZx4vB8n
api_key assignment|api_key=R7kQm2WpZx4vB8n
"

while IFS='|' read -r label payload; do
  [[ -n "$label" && -n "$payload" ]] || continue
  printf 'line one\n%s\nline three\n' "$payload" > "$WORK/class-probe.txt"
  assert_eq "caught: $label" "deny" "$(decision Read "$(read_of class-probe.txt)")"
done <<< "$CLASSES"
rm -f "$WORK/class-probe.txt"

# ============================================================================
echo -e "\n${CYAN}=== Paths after cd, and snake_case placeholders ===${NC}\n"
# ============================================================================

# `cd sub; cat x` reads sub/x. Resolving x against the session directory scanned the
# wrong file: a false alarm when ./x held a placeholder, a miss when only sub/x existed.
mkdir -p "$WORK/cdsub"
printf 'deploy key %s\n' "$LIVE_AWS_KEY" > "$WORK/cdsub/notes.txt"
assert_eq "cd sub; cat file scans the file inside sub" "deny" \
  "$(decision Bash "$(bash_of 'cd cdsub; cat notes.txt')")"
assert_eq "cd sub && cat file scans the file inside sub" "deny" \
  "$(decision Bash "$(bash_of 'cd cdsub && cat notes.txt')")"
printf 'just notes\n' > "$WORK/cdsub/clean.txt"
assert_eq "cd sub; cat a clean file is allowed" "allow" \
  "$(decision Bash "$(bash_of 'cd cdsub; cat clean.txt')")"
rm -rf "$WORK/cdsub"

# A setup README documenting env vars by name, as many sites' do.
printf '# Setup\n\n   DB_NAME=database_name\n   DB_USER=database_user\n   DB_PASSWORD=database_password\n' \
  > "$WORK/SETUP.md"
assert_eq "DB_PASSWORD=database_password is a placeholder" "allow" "$(decision Read "$(read_of SETUP.md)")"
printf 'DB_PASSWORD=Xq7rT2vLp9wZ\n' > "$WORK/SETUP.md"
assert_eq "a real-looking DB_PASSWORD is still caught" "deny" "$(decision Read "$(read_of SETUP.md)")"
rm -f "$WORK/SETUP.md"

# ============================================================================
echo -e "\n${CYAN}=== ddev export-db may name a protected dump as its new file ===${NC}\n"
# ============================================================================

mkdir -p "$WORK/.claude/hooks" "$WORK/backups"
printf '[deny]\n*.sql.gz\n*.sql\n' > "$WORK/.claude/hooks/protected-paths.conf"
assert_eq "export-db --file=backups/x.sql.gz is allowed" "allow" \
  "$(decision Bash "$(bash_of 'ddev export-db --database=cpsca_6 --file=backups/x.sql.gz')")"
assert_eq "export-db --gzip -f backups/x.sql.gz is allowed" "allow" \
  "$(decision Bash "$(bash_of 'ddev export-db --gzip -f backups/x.sql.gz')")"
assert_eq "export-db then zcat of the dump is denied" "deny" \
  "$(decision Bash "$(bash_of 'ddev export-db --file=backups/x.sql.gz && zcat backups/x.sql.gz')")"
assert_eq "export-db then cat of the dump is denied" "deny" \
  "$(decision Bash "$(bash_of 'ddev export-db --file=backups/x.sql.gz; cat backups/x.sql.gz')")"
assert_eq "cat of a dump is still denied" "deny" "$(decision Bash "$(bash_of 'cat backups/x.sql.gz')")"
assert_eq "Read of a dump is still denied" "deny" "$(decision Read "$(read_of backups/x.sql.gz)")"
rm -rf "$WORK/.claude" "$WORK/backups"

# ============================================================================
echo -e "\n${CYAN}=== Every file in a command is scanned ===${NC}\n"
# ============================================================================

mkdir -p "$WORK/many"
MANY=""
for _i in $(seq 1 60); do
  echo "the token count is $_i" > "$WORK/many/f$_i.txt"
  MANY="$MANY many/f$_i.txt"
done
FIVE="many/f1.txt many/f2.txt many/f3.txt many/f4.txt many/f5.txt"
SAME="$(printf 'many/f1.txt %.0s' $(seq 1 60))"

assert_eq "a secret in the sixth file is denied" "deny" "$(decision Bash "$(bash_of "cat $FIVE storage/logs/laravel.log")")"
assert_eq "six clean files are readable" "allow" "$(decision Bash "$(bash_of "cat $FIVE many/f6.txt")")"
assert_eq "too many files to check is denied" "deny" "$(decision Bash "$(bash_of "cat $MANY")")"
assert_eq "one file named many times counts once" "allow" "$(decision Bash "$(bash_of "cat $SAME")")"
assert_eq "files too large in total are denied" "deny" \
  "$(AI_CONFIG_SCAN_MAX_BYTES=8 decision Bash "$(bash_of "cat $FIVE many/f6.txt many/f7.txt")")"

# A limit that isn't a plain number must not switch the guard off.
for _v in 20M 0 abc 08 99999999999999999999; do
  assert_eq "size limit '$_v' still denies a dirty file" "deny" \
    "$(AI_CONFIG_SCAN_MAX_BYTES="$_v" decision Read "$(read_of storage/logs/laravel.log)")"
done

# The shell expands these, so the guard has to look at the files they reach.
mkdir -p "$WORK/home" "$WORK/deep/a/b" "$WORK/with space" "$WORK/clean"
for _d in home deep/a/b "with space"; do cp "$WORK/storage/logs/laravel.log" "$WORK/$_d/app.log"; done
for _i in $(seq 1 120); do echo "const n = $_i" > "$WORK/clean/f$_i.js"; done
for _c in 'cat storage/logs/*.log' 'cat storage/logs/larave?.log' 'cat storage/logs/[l]aravel.log' \
          'cat storage/logs/{clean,laravel}.log' 'cat storage/{logs,x}/lar{a,b}vel.log' \
          'cd storage/logs && cat *.log' 'cat "storage/logs/"*.log' "bash -c 'cat storage/logs/*.log'" \
          'cat deep/**/*.log' 'cat "with space/app.log"' 'cat with\ space/app.log' \
          'for f in storage/logs/*.log; do cat "$f"; done' \
          'if true; then cat storage/logs/laravel.log; fi'; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'cat ~/app.log' 'cat ~/*.log' 'cat $HOME/app.log' 'cat "${HOME}/app.log"'; do
  assert_eq "denied: $_c" "deny" "$(HOME="$WORK/home" decision Bash "$(bash_of "$_c")")"
done
for _c in 'cat storage/logs/cl*.log' 'grep -n const clean/*.js' "grep 'a.*b' clean/f1.js" 'cat nothing/*.log'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done
# Quoted text and heredoc bodies aren't expanded by the shell: a * there is prose or code.
cp "$WORK/storage/logs/laravel.log" "$WORK/dirty.log"
for _c in 'git commit -m "read * and **/ globs; cat them"' "python3 -c 'print(2 * 3)'" 'echo "* item" | cat' \
          $'git commit -q -F - <<\'EOF\'\nfix: don\'t read ** or *\n\n- cat * now works\nEOF' \
          $'git commit -m "$(cat <<\'EOF\'\nfix: don\'t read ** or *\nEOF\n)"' \
          $'python3 - <<\'EOF\'\nprint(2 * 3)\nEOF'; do
  assert_eq "allowed: ${_c%%$'\n'*}" "allow" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'echo "*"; cat *' $'bash <<\'EOF\'\ncat *.log\nEOF' $'cat <<\'EOF\'\nhi\nEOF\ncat *.log' \
          $'echo "<<EOF"\ncat *.log\nEOF' 'zsh -c "cat *.log"' 'echo "$(cat *.log)"' \
          $'cat <<<EOF\ncat *.log\nEOF' $'true # <<EOF\ncat *.log\nEOF' \
          $'cat <<EOF\n$(cat *.log)\nEOF' $'cat <<EOF\n`cat *.log`\nEOF' \
          $'cat /dev/null; bash<<\'EOF\'\ncat *.log\nEOF' 'env bash -c "cat *.log"' \
          $'cat <<A\n$(true)\nx <<B\nA\ncat *.log\nB' $'cat <<EOF-1\nhi\nEOF-1\ncat *.log\nEOF'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
# Names the shell reads differently from the raw text, and other ways a wildcard gets run.
mkdir -p "$WORK/linked"; ln -s ../storage/logs/laravel.log "$WORK/linked/l.log"
echo "ACCOUNT=someone" > "$WORK/.env"
for _c in 'grep forge "with space/app.log"' 'grep forge "storage/logs/"*.log' 'cat .en*' 'cat .e"n"v' \
          $'# don\'t stop\ncat *.log' $'# don\'t\ncat *.log\n# won\'t' \
          'cat x\ #y *.log' $'cat x\\\n#y *.log' $'cat stor\\\nage/logs/*.log' 'cat linked/**/*.log' \
          $'source /dev/stdin <<\'EOF\'\ncat *.log\nEOF' $'. /dev/stdin <<\'EOF\'\ncat *.log\nEOF'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
assert_eq "allowed: a wildcard next to an env template" "allow" "$(decision Bash "$(bash_of 'cat storage/logs/cl*.log .env.example')")"
rm -rf "$WORK/linked" "$WORK/.env"

# A wildcard that takes too long to resolve is denied: the hook's timeout would let it through.
mkdir -p "$WORK/slowbin"
printf '#!/bin/sh\nexec sleep 8\n' > "$WORK/slowbin/find"; chmod +x "$WORK/slowbin/find"
_t0=$SECONDS
assert_eq "a wildcard too slow to resolve is denied" "deny" \
  "$(PATH="$WORK/slowbin:$PATH" decision Bash "$(bash_of 'cat storage/**/*.zzz storage/**/*.yyy storage/**/*.xxx')")"
assert_true "and well inside the hook's timeout" test $((SECONDS - _t0)) -lt 7
rm -rf "$WORK/slowbin"
rm -f "$WORK/dirty.log"
rm -rf "$WORK/many" "${WORK:?}/home" "$WORK/deep" "$WORK/with space" "$WORK/clean"

# ============================================================================
echo -e "\n${CYAN}=== Words are read the way the shell reads them ===${NC}\n"
# ============================================================================

mkdir -p "$WORK/sub/deep"
_ext="$(mktemp -d)"; ln -s "$_ext" "$WORK/extlink"; ln -s "$_ext" "$WORK/sub/deep/extlink"
cp "$WORK/storage/logs/laravel.log" "$WORK/dirty.log"
cp "$WORK/storage/logs/laravel.log" "$_ext/ext.txt"
echo "ACCOUNT=someone" > "$WORK/.env"; echo "hello" > "$WORK/notes.txt"

# A # inside ${…} or $'…' isn't a comment, and $'…' has its own escapes.
for _c in 'echo ${x:- # }; cat *.log' 'echo ${x# }; cat *.log' 'echo "${x:-"a # b"}"; cat *.log' \
          'cat ${x:-*.log}' "echo \$'a\\' # b'; cat *.log" "echo \$'\\''; cat *.log #'" \
          "cat \$'\\x64irty.log'" "cat \$'\\144irty.log'" 'cat $"dirty".log' \
          "echo \$\$'\\'; cat *.log #'" 'echo $${x:-; cat *.log # }' \
          $'echo $\'\\\'\' \' <<X\n\'; cat *.log\nX'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'echo ${x} # read *.log' "cut -d \$'\\t' -f1 notes.txt" "cat notes.txt # don't cat *.log" \
          "IFS=\$'\\n' read -r a < notes.txt" 'echo "${x:-*.log}"; cat notes.txt' 'cat "${HOME}x" notes.txt'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# The search pattern is not a file, but the same name spelled another way later on is one.
for _c in 'grep -v .env .e"n"v' 'grep -v .env .e\nv' 'grep -v .env .en*' 'grep -v .env .en{v,w}' \
          "grep -v .env \$'.\\x65nv'" 'grep -v x --exclude=.env .e"n"v' "bash -c 'grep -v .env .e\"n\"v'"; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'grep -v .env notes.txt' "grep -v '.env' notes.txt" 'grep -v ".env" note*.txt' \
          'grep -rn --exclude=.env hello notes.txt'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# Commands that run a string expand the wildcards inside it.
for _c in "trap 'cat *.log' EXIT" "watch 'cat *.log'" "watch -n 5 'cat *.log'" "su me -c 'cat *.log'" \
          "sudo -u me watch 'cat *.log'" "b\"as\"h -c 'cat *.log'" "b\\ash -c 'cat *.log'" \
          "script -c 'cat *.log' /dev/null" "parallel 'cat *.log' ::: a" "flock x -c 'cat *.log'" \
          "/usr/bin/watch 'cat *.log'" "ddev exec 'cat *.log'" "true; trap 'cat *.log' EXIT" 'c"a"t *.log'; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'git commit -m "watch cat *.log and trap it"' "git commit -m 'script to cat *.log'" \
          "watch 'cat notes.txt'"; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# ** reaches files in a linked folder: bash reads it as one *, and a link can be named after it.
for _c in 'cat **/ext.txt' 'cat **/extlink/*.txt' 'cat sub/**/extlink/ext.txt' 'cat ***/ext.txt'; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
assert_eq "allowed: ** over clean files" "allow" "$(decision Bash "$(bash_of 'cat **/note*.txt')")"

# A long command has to be checked inside the hook's 10-second timeout, or it runs unchecked.
_t0=$SECONDS
assert_eq "a file named after 2,500 other words is denied" "deny" \
  "$(decision Bash "$(bash_of "echo $(printf 'word%s ' $(seq 1 2500)); cat dirty.log")")"
assert_true "and within a few seconds" test $((SECONDS - _t0)) -lt 6
_t0=$SECONDS
assert_eq "a 10 KB script full of quotes is allowed" "allow" \
  "$(decision Bash "$(bash_of "python3 - <<'X'"$'\n'"$(for _i in $(seq 1 300); do echo "d[\"k$_i\"] = 'v' + \"it\\'s\" + ''"; done)"$'\nX')")"
assert_true "and within a few seconds" test $((SECONDS - _t0)) -lt 6

# Spellings the word splitter used to misread.
mkdir -p "$_ext/a/b"; cp "$WORK/dirty.log" "$_ext/a/b/far.txt"
for _c in "echo \$'\\c\\''; cat *.log #'" "cat \$'.\\x{65}nv'" 'cat ${?:+*.log}' 'cat ${$:+*.log}' 'cat ${-:+*.log}' \
          'x=a; cat ${x/a/*.log}' 'x=a; cat ${x//a/*.log}' 'x=; cat ${x/#/*.log}' \
          "echo x( # it's ;cat *.log"$'\n)' '((echo a #; cat *.log' 'cat **/extlink/**/far.txt' 'cat sub/**/extlink/**/b/*.txt'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'x=notes.txt; cat ${x%.txt}.txt' 'cat ${x/a/b} notes.txt'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# A heredoc body is data, but only when the << really starts one.
for _c in $'echo $\'a\'; cat <<X\n"\nX\ncat *.log #"' $'echo "\n <<X "\ncat *.log\nX' $'echo $((1<<X))\ncat *.log\nX' \
          $'echo "\'" \'\n<<X \'\ncat *.log\nX' $'echo # <<X\ncat *.log\nX' $'echo <<X `echo \ncat *.log\nX\n`' \
          $'cat <<X\n$(cat *.log)\nX' $'((echo a) | (cat <<X))\n"\nX\ncat *.log #"' $'((echo a) ; cat <<X\n"\nX\n)\ncat *.log #"' \
          $'cat <<"a\\\\b"\n"\na\\b\ncat *.log\na\\\\b\n: "' $'cat <<X\n"\\\nX\nX\ncat *.log #"' $'cat <<X\nhi \\\nX\n"\nX\ncat *.log #"'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in $'cat > out.txt <<\'X\'\ndon\'t read *.log\nX' $'echo "don\'t" && cat <<X\nhi *.log\nX' \
          $'git commit -m "$(cat <<\'X\'\nit\'s a *.log "fix\nX\n)"' $'cat <<-\'X\' | wc -l\n\t*.log\n\tX' \
          $'echo $\'ok\\n\'; cat > out.txt <<\'X\'\nread *.log\nX'; do
  assert_eq "allowed: ${_c//$'\n'/ / }" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# The command's own name can be hidden, given by its path or put after a wrapper.
for _c in "\$'cat' dirty.log" "\$'\\x63at' dirty.log" '$"cat" dirty.log' '=cat dirty.log' '/bin/c?t dirty.log' '{cat,dirty.log}' \
          'c=cat; $c dirty.log' 'ca$@t dirty.log' 'ca${x}t dirty.log' '`echo cat` dirty.log' '/bin/cat dirty.log' \
          'cat<dirty.log' 'env -i cat dirty.log' 'timeout 5 cat dirty.log' 'sudo -u me cat dirty.log' \
          'c"a"t .env' 'c\at .env | wc' '/bin/cat .env' "\$'cat' \$'.\\x65nv'"; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done

# A name built from variables: their values stand in the command, or in the environment.
for _c in 'a=dirty; cat $a.log' 'a=dirty; cat "${a}.log"' "S=$WORK; cat \$S/dirty.log" "S=$WORK T=\$S; cat \"\$T/dirty.log\"" \
          'a=clean; a=dirty; cat $a.log' 'for f in dirty x; do cat $f.log; done' 'a=dir; a+=ty; cat $a.log' \
          'a=dirtyx; cat ${a%x}.log' "for f in $(seq -s ' ' 1 40) dirty; do cat \$f.log; done" \
          "for a in $(seq -s ' ' 1 30); do for b in $(seq -s ' ' 1 30); do for c in x y z; do cat \$a\$b\$c.log; done; done; done" \
          'export a=dirty; cat ./$a.log' 'cat $PWD/dirty.log' "cd /; cd $WORK; cat \$PWD/dirty.log" 'a="x dirty.log"; cat $a' \
          'a=x; read a < notes.txt; cat ${a}ty.log' 'TMPDIR=dirty; TMPDIR=$TMPDIR.log; cat $TMPDIR' \
          'a=dir; for i in t y; do a=$a$i; done; cat $a.log' '(TERM=x); cat $TERM.log' 'a=x; read < notes.txt a; cat ${a}ty.log' \
          'PWD=dirty; cat $PWD.log' 'a=x; read -t 5 a < notes.txt; cat ${a}ty.log' 'a=x; read -u 3 a; cat ${a}ty.log' \
          'a=x; read -p "x: " a; cat ${a}ty.log' 'a=dirty; b=$a c=$b d=$c e=$d f=$e g=$f h=$g; cat $h.log' \
          'a=$a/dirty; a=dirty; cat $a.log' "a=$(printf 'q%.0s' $(seq 1 1200)); a=dirty; cat \$a.log"; do
  assert_eq "denied: $_c" "deny" "$(TERM=dirty decision Bash "$(bash_of "$_c")")"
done
for _c in 'a=notes; cat $a.txt' 'a=no; a=${a}tes; cat $a.txt' 'read -r x y < notes.txt; cat notes.txt' "S=$WORK; cat \$S/notes.txt" 'for f in notes; do cat "$f"; done' 'x=1; echo $x$y' 'export PATH="/x:$PATH"; cat notes.txt' 'while read -r l; do echo "$l"; done < notes.txt' \
          'a=dirty; ls $a.log'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# A value that multiplies itself is refused while it is small, not when time or memory runs out.
_c="a=$(printf '$a%.0s' $(seq 1 200)); "
_t0=$SECONDS
assert_eq "denied: a variable that multiplies itself" "deny" "$(decision Bash "$(bash_of "a=dirty; $_c$_c$_c$_c${_c}cat \$a.log")")"
assert_true "and within a few seconds" test $((SECONDS - _t0)) -lt 6

# Less common tools print a file just as well.
for _c in fold rev pr column 'paste -s' expand fmt 'iconv -f utf8' 'join x' 'comm x' shuf 'mawk 1' split 'look t' 'dd if=x <' \
          'tr a b <' 'mapfile x <' gcat ggrep\ x 'busybox cat' zstdcat textutil\ -stdout 'git diff --no-index /dev/null'; do
  assert_eq "denied: $_c dirty.log" "deny" "$(decision Bash "$(bash_of "$_c dirty.log")")"
done
for _c in 'ls -l dirty.log' 'wc -l dirty.log' 'rm dirty.log' 'mv dirty.log old.log' 'git add dirty.log' 'test -f dirty.log' \
          'ls -la .env' 'chmod 600 .env' 'git commit -m "print, join and split *.log"' 'npm install' '[ -f dirty.log ] && ls' 'wp db query "SELECT COUNT(*) FROM t"'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done

# A program that runs a command, or lists files, from its own code.
for _c in "awk 'BEGIN{system(\"cat *.log\")}'" "python3 -c 'import os; os.system(\"cat *.log\")'" \
          "python3 -c 'import glob; print(open(glob.glob(\"*.log\")[0]).read())'" "perl -e 'print <*.log>; print \`cat *.log\`'" \
          "ruby -e 'puts \`cat *.log\`'" "node -e 'require(\"child_process\").execSync(\"cat *.log\")'" \
          "php -r 'echo shell_exec(\"cat *.log\");'" $'python3 - <<\'X\'\nimport os; os.system("cat *.log")\nX'; do
  assert_eq "denied: ${_c//$'\n'/ / }" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
# A lone * is left out there when it is multiplication, not when something reads it.
for _c in "python3 -c 'import os; os.system(\"cat *\")'" "python3 -c 'import glob; print(open(glob.glob(\"*\")[0]).read())'" \
          "perl -e 'system(\"head -5 *\")'" "python3 -c 'import os; os.system(\"fold *\")'" \
          "python3 -c 'import os; os.system(\"diff x *\")'"; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
# A big program given by its path is run, not read; a script by such a name can hold anything.
mkdir -p "$WORK/bin"; printf '\0' | dd of="$WORK/bin/node" bs=1 seek=120000000 2>/dev/null; chmod +x "$WORK/bin/node"
cp "$WORK/dirty.log" "$WORK/bin/python"; chmod +x "$WORK/bin/python"
assert_eq "denied: a script in bin/ that holds a credential" "deny" "$(decision Bash "$(bash_of "cat $WORK/bin/python")")"
for _c in "perl -pi -e 's/a/**fixed** (\`x1\` on \`main\`)/' notes.txt" "$WORK/bin/node notes.txt" \
          "python3 -c 'import os; print(os.getcwd(), 3 * 4)'""awk '{print \$1 * 2}' notes.txt" "sed 's/.*log//' notes.txt"; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done
rm -rf "$_ext" "$WORK/extlink" "$WORK/sub" "${WORK:?}/bin" "$WORK/dirty.log" "$WORK/.env" "$WORK/notes.txt"

# ============================================================================
echo -e "\n${CYAN}=== The reply is valid JSON whatever the file is called ===${NC}\n"
# ============================================================================

# Claude Code ignores a reply it can't parse, which would turn a deny into an allow. jq
# accepts raw control characters in a string and JSON.parse doesn't, so parse strictly.
strict_decision() {
  printf '{"tool_name":"%s","tool_input":%s}' "$1" "$2" \
    | (cd "$WORK" && CLAUDE_PROJECT_DIR="$WORK" bash "$GUARD" 2>/dev/null) \
    | python3 -c '
import json, sys
try:
    print(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))["hookSpecificOutput"]["permissionDecision"])
except ValueError:
    print("unparseable")'
}
for _n in 1 8 9 10 12 13 27 31 127; do
  _name="$(printf "x\\$(printf '%03o' "$_n")y")"
  cp "$WORK/storage/logs/laravel.log" "$WORK/$_name.log"
  _in="$(jq -n --arg p "$_name.log" '{file_path:$p}')"
  assert_eq "control character $_n in a file name still denies" "deny" "$(strict_decision Read "$_in")"
  rm -f "${WORK:?}/$_name.log"
done

# ============================================================================
echo -e "\n${CYAN}=== A file with too many candidate lines is denied, not half checked ===${NC}\n"
# ============================================================================

{ for _i in $(seq 1 2100); do echo "token row $_i"; done; echo "key $LIVE_AWS_KEY"; } > "$WORK/long.txt"
assert_eq "a key after 2,000 candidate lines is denied (Read)" "deny" "$(decision Read "$(read_of long.txt)")"
assert_eq "a key after 2,000 candidate lines is denied (cat)" "deny" "$(decision Bash "$(bash_of 'cat long.txt')")"
assert_true "the reason says the file wasn't fully checked" grep -q "2000" <<< "$(reason Read "$(read_of long.txt)")"
for _i in $(seq 1 1990); do echo "token row $_i"; done > "$WORK/long.txt"
assert_eq "a clean file under the limit is readable" "allow" "$(decision Read "$(read_of long.txt)")"
# A lockfile has a URL on thousands of lines; only a URL with a login in it is a candidate.
for _i in $(seq 1 2500); do echo "  \"resolved\": \"https://registry.npmjs.org/a/-/a-$_i.tgz\","; done > "$WORK/long.txt"
assert_eq "a long lockfile is still readable" "allow" "$(decision Read "$(read_of long.txt)")"
rm -f "$WORK/long.txt"
# Its own patterns must not look like a credential, or the hook couldn't be read or committed.
cp "$GUARD" "$WORK/guard-copy.sh"
assert_eq "the guard's own source is readable" "allow" "$(decision Read "$(read_of guard-copy.sh)")"
rm -f "$WORK/guard-copy.sh"

# ============================================================================
echo -e "\n${CYAN}=== Names that are excluded or only written about aren't reads ===${NC}\n"
# ============================================================================

mkdir -p "$WORK/.claude/hooks"; printf '.git/\n' > "$WORK/.claude/hooks/protected-paths.conf"
for _c in 'find . -name x -not -path "./.git/*"' "find . -type f ! -path './.git/*' -name x" \
          'find . -name x -not -path ./.git/\* | head -5' 'find . \! -path "./.git/*"  -not  -path "*/.git/*"'; do
  assert_eq "allowed: $_c" "allow" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'find . -path "./.git/*" | xargs cat' 'find . -not -path "./.git/*"; cat ./.git/*' \
          'find . ! -not -path "./.git/*" | xargs cat' 'find . -name x; cat -not -path "./.git/*"'; do
  assert_eq "denied: $_c" "deny" "$(decision Bash "$(bash_of "$_c")")"
done
for _c in 'find . ! \( -not -path "./.git/*" \) -exec cat {} +' \
          'find . -not -path "./.git/*" -o -path "./.git/*" -exec cat {} +'; do
  assert_eq "still asks: $_c" "ask" "$(decision Bash "$(bash_of "$_c")")"
done
rm -rf "$WORK/.claude"

# The .env exists and holds a credential: naming it in an ignore file still doesn't read it.
echo "AWS_KEY=$LIVE_AWS_KEY" > "$WORK/.env"; echo "node_modules" > "$WORK/.gitignore"
assert_eq "adding an existing .env to .gitignore" "allow" "$(decision Bash "$(bash_of 'grep -qxF .env .gitignore || echo .env >> .gitignore')")"
assert_eq "reading it beside .gitignore" "deny" "$(decision Bash "$(bash_of 'cat .env .gitignore')")"
rm -f "$WORK/.env" "$WORK/.gitignore"

# ============================================================================
echo -e "\n${CYAN}=== Ordinary work is unaffected ===${NC}\n"
# ============================================================================

cat > "$WORK/Nav.vue" <<'EOF'
<template><nav><slot /></nav></template>
<script setup lang="ts">defineProps<{ items: string[] }>()</script>
EOF
mkdir -p "$WORK/src"
cat > "$WORK/src/index.ts" <<'EOF'
export function add(a: number, b: number) { return a + b }
EOF

assert_eq "a Vue component is readable" "allow" "$(decision Read "$(read_of Nav.vue)")"
assert_eq "a TS module is readable" "allow" "$(decision Read "$(read_of src/index.ts)")"
assert_eq "grep across the tree is allowed" "allow" "$(decision Bash "$(bash_of 'grep -rn add src/')")"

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
