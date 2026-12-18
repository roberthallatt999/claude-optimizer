# push-env fleet Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One tested `push-env.sh` template, an installer that puts it in any CPS SSH site with its settings pre-filled or kept, and an onboarding skill, so every site's secrets come from Infisical the same way.

**Architecture:** The template script holds all logic; each site's copy differs only between `# >>> site config` / `# <<< site config`. `push-env-install.sh` copies the template into `<repo>/.admin-scripts/`, keeping an existing block (and converting the pre-1.0 markers) or pre-filling a new one by stack. `test-push-env.sh` runs both against stub `infisical`, `ssh` and `gh` commands. The `infisical-onboard` skill is the per-site runbook.

**Tech Stack:** bash (3.2-compatible: macOS `/bin/bash` runs the script), awk, sed, git; shellcheck in CI (`.github/workflows/tests.yml`); kit test style from `test-ee-migrate-install.sh`.

**Spec:** `docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`

**Branch:** `feature/push-env-fleet` in claude-config-repo (already holds the spec commit).

---

## Working rules for this plan

- **The safety hook blocks command text**, not file contents. A shell command that contains `.env`
  (the dot-env name), `.git` (as a path), `.dump`, `secrets.yaml` or `system/user/config` is refused.
  Writing those strings inside files is fine. Run the tests as `bash test-push-env.sh`; never `cat`
  a fixture env file from the shell. Commit messages must not contain the dot-env name: use
  `git commit -F <file>` if a message needs it.
- Every test value contains `MARKER`. The suite fails if any script output contains `MARKER`.
- No `sed -i` (differs between macOS and Linux CI): write to a temp file and `mv`.
- End every commit message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## File map

| File | Create/modify | Responsibility |
|---|---|---|
| `projects/common/templates/push-env/push-env.sh` | create | the script (all logic, site config block) |
| `push-env-install.sh` | create | install/update the script in site repos |
| `test-push-env.sh` | create | tests for both, with stubs |
| `.github/workflows/tests.yml` | modify (shellcheck list) | lint the three new scripts |
| `global-skills/infisical-onboard/SKILL.md` | create | per-site runbook |
| `global-skills/infisical-onboard/okf-integration.md` | create | template for a site's `.okf/integrations/infisical.md` |
| `docs/runbooks/infisical-rollout.md` | create | rollout tracker |
| `docs/README.md` | modify (runbooks table) | link the tracker |

---

## Chunk 1: The template script

### Task 1: Test harness and stubs

**Files:**
- Create: `test-push-env.sh`

- [ ] **Step 1: Write the harness, stubs and fixtures**

```bash
#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are read inside the check strings, which check() evals
# Tests for projects/common/templates/push-env/push-env.sh and push-env-install.sh.
# Stub infisical, ssh and gh sit first on PATH, so nothing reaches Infisical, a server or GitHub.
# Every stub value contains MARKER; the last check fails if any script output does.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$HERE/projects/common/templates/push-env/push-env.sh"
INSTALL="$HERE/push-env-install.sh"
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass + 1)); }
ko() { echo "FAIL: $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
stubs="$work/stubs"
mkdir -p "$stubs"
export STUB_STATE="$work/state"
all_output=""

# Stub Infisical CLI. Secrets live in $STUB_STATE/infisical/<env><path, / as _>.env as NAME='value'.
# `secrets set` prints a table with values, like the real CLI, so the script must hide it.
cat > "$stubs/infisical" <<'EOT'
#!/usr/bin/env bash
env="" path="/" file="" w0="" w1="" w2=""
for arg in "$@"; do
  case "$arg" in
    --env=*) env="${arg#--env=}" ;;
    --path=*) path="${arg#--path=}" ;;
    --file=*) file="${arg#--file=}" ;;
    --*) ;;
    *) if [ -z "$w0" ]; then w0="$arg"; elif [ -z "$w1" ]; then w1="$arg"; else w2="$arg"; fi ;;
  esac
done
store="$STUB_STATE/infisical/${env}$(printf '%s' "$path" | tr '/' '_').env"
unquote() {
  local v="$1"
  case "$v" in \'*\') v="${v#\'}"; v="${v%\'}" ;; \"*\") v="${v#\"}"; v="${v%\"}" ;; esac
  printf '%s' "$v"
}
case "$w0 $w1" in
  "export "*) [ -f "$store" ] && sort "$store"; exit 0 ;;
  "secrets set")
    if [ -n "${STUB_INFISICAL_SET_FAILS:-}" ]; then echo "error near MARKER_cli_error" >&2; exit 1; fi
    echo "SECRET NAME | SECRET VALUE"
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in [A-Za-z_]*=*) ;; *) continue ;; esac
      name="${line%%=*}"; value="$(unquote "${line#*=}")"
      [ "$name" = "${STUB_INFISICAL_MANGLE:-}" ] && value="${value}-mangled"
      { grep -v "^$name=" "$store" 2>/dev/null || true; } > "$store.tmp"; mv "$store.tmp" "$store"
      printf "%s='%s'\n" "$name" "$value" >> "$store"
      echo "$name | $value"
    done < "$file"
    exit 0 ;;
  "secrets get")
    line="$(grep "^$w2=" "$store" 2>/dev/null | head -1)"
    [ -n "$line" ] || exit 1
    unquote "${line#*=}"; echo; exit 0 ;;
esac
echo "stub infisical: unhandled: $*" >&2
exit 64
EOT

# Stub ssh: drop options and the host, run the remote command here (stdin passes through).
cat > "$stubs/ssh" <<'EOT'
#!/usr/bin/env bash
while [ "${1#-}" != "$1" ]; do [ "$1" = -o ] && shift; shift; done
shift
exec bash -c "$*"
EOT

# Stub gh: each secret is a file $STUB_STATE/gh/<NAME>.
cat > "$stubs/gh" <<'EOT'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "auth status") exit 0 ;;
  "secret list") ls "$STUB_STATE/gh" 2>/dev/null; exit 0 ;;
  "secret set") cat > "$STUB_STATE/gh/$3"; exit 0 ;;
esac
echo "stub gh: unhandled: $*" >&2
exit 64
EOT
chmod +x "$stubs"/*

file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

site="$work/site"
server="$work/server"
script="$site/.admin-scripts/push-env.sh"

# configure <NAME> <value>: set one site config setting in the site's copy of the script.
configure() {
  NAME="$1" VALUE="$2" awk 'index($0, ENVIRON["NAME"] "=\"") == 1 {
    $0 = ENVIRON["NAME"] "=\"" ENVIRON["VALUE"] "\"" } { print }' "$script" > "$script.tmp"
  mv "$script.tmp" "$script"
  chmod 700 "$script"
}

# new_site: a fresh site repo with the template configured, an empty stub Infisical and GitHub.
new_site() {
  rm -rf "$site" "$server" "$STUB_STATE"
  mkdir -p "$site/.admin-scripts" "$server/prod/shared" "$server/staging/shared" \
    "$STUB_STATE/infisical" "$STUB_STATE/gh"
  git init -q "$site"
  git -C "$site" remote add origin https://github.com/example/site.git
  printf 'version: 1\nsecrets-management:\n    project-id: test-project\n' > "$site/.infisical.yaml"
  cp "$TEMPLATE" "$script"
  configure SITE_NAME "Test Site"
  configure SSH_HOST stub-host
  configure LOCAL_ENV_FILE local.env
  configure STAGING_ENV_FILE ""
  configure PROD_ENV_FILE "$server/prod/shared/site.env"
  configure GITHUB_SECRET_NAMES "SERVER_HOST SSH_PRIVATE_KEY"
}

# seed <env> <path> <NAME=value>...: put secrets in the stub Infisical.
seed() {
  local env="$1" path="$2" store kv
  shift 2
  store="$STUB_STATE/infisical/${env}$(printf '%s' "$path" | tr '/' '_').env"
  for kv in "$@"; do printf "%s='%s'\n" "${kv%%=*}" "${kv#*=}" >> "$store"; done
}

answer() { printf '%s\n' "$1" > "$work/answer"; }

# run <args>: the site's script with the stubs; output in $out, exit status in $rc.
run() {
  out="$(cd "$site" && PATH="$stubs:$PATH" PUSH_ENV_TTY="$work/answer" .admin-scripts/push-env.sh "$@" 2>&1)"
  rc=$?
  all_output="$all_output$out"
}

# ---- Script: settings ----
new_site
configure SITE_NAME TODO
run
check "TODO setting refuses to run" '[[ $rc -ne 0 && "$out" == *"SITE_NAME is still TODO"* ]]'

# ---- Last check: no value ever printed ----
check "no output contains a value" '[[ "$all_output" != *MARKER* ]]'

echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash test-push-env.sh`
Expected: `FAIL: TODO setting refuses to run` (the template doesn't exist yet), then `1 passed, 1 failed`.

- [ ] **Step 3: Commit**

```bash
git add test-push-env.sh
git commit -m "test(push-env): harness with stub infisical, ssh and gh

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 2: Template script (check, write, github)

**Files:**
- Create: `projects/common/templates/push-env/push-env.sh`
- Modify: `test-push-env.sh` (add cases before the `# ---- Last check` line)

- [ ] **Step 1: Add the failing tests**

Insert before `# ---- Last check: no value ever printed ----`:

```bash
new_site
awk '!/^INFISICAL_FOLDER=/' "$script" > "$script.tmp" && mv "$script.tmp" "$script" && chmod 700 "$script"
run
check "missing setting refuses to run" '[[ $rc -ne 0 && "$out" == *"INFISICAL_FOLDER is missing"* ]]'

# ---- Script: local writes ----
new_site
seed dev / "DB_PASS=MARKER_dev_pass" "DB_HOST=localhost" 'ODD=MARKER$a#b"c'
run local
check "local write creates the file" '[[ $rc -eq 0 && -f "$site/local.env" ]]'
check "local write sets mode 600" '[[ "$(file_mode "$site/local.env")" == 600 ]]'
check "value with \$ # and quotes arrives unchanged" 'grep -qF "ODD='"'"'MARKER\$a#b\"c'"'"'" "$site/local.env"'
run local
check "matching file is left alone" '[[ $rc -eq 0 && "$out" == *"Up to date"* ]]'
seed dev / "NEW_NAME=MARKER_new"
run local
run local
seed dev / "SECOND=MARKER_second"
run local
check "one backup kept" '[[ $(ls "$site"/local.env.bak-* | wc -l) -eq 1 ]]'

# ---- Script: refusals ----
new_site
run prod
check "empty export refuses" '[[ $rc -ne 0 && "$out" == *"has no variables"* ]]'
printf 'A=MARKER_a\nB=MARKER_b\n' > "$server/prod/shared/site.env"
cp "$server/prod/shared/site.env" "$work/before"
seed prod / "A=MARKER_a"
answer prod
run prod
check "export lacking a current name refuses" '[[ $rc -ne 0 && "$out" == *"Only on the file"*B* ]]'
check "refused write leaves the file" 'cmp -s "$work/before" "$server/prod/shared/site.env"'
printf '<?php\nreturn [];\n' > "$server/prod/shared/site.env"
run prod
check "PHP file refuses" '[[ $rc -ne 0 && "$out" == *"PHP"* ]]'
printf 'export A=MARKER_a\n' > "$server/prod/shared/site.env"
run prod
check "export NAME= lines refuse" '[[ $rc -ne 0 && "$out" == *"export NAME="* ]]'

# ---- Script: server writes and targets ----
new_site
seed prod / "A=MARKER_a"
answer no
run prod
check "declined prod write changes nothing" '[[ $rc -ne 0 && ! -f "$server/prod/shared/site.env" ]]'
answer prod
run prod
check "prod write after typing prod" '[[ $rc -eq 0 && -f "$server/prod/shared/site.env" ]]'
check "prod file mode 600" '[[ "$(file_mode "$server/prod/shared/site.env")" == 600 ]]'
chmod 644 "$server/prod/shared/site.env"
run
check "check reports a wrong mode" '[[ "$out" == *"Mode is 644, expected 600"* ]]'
check "check skips empty staging" '[[ "$out" == *"prod ("* && "$out" != *"staging ("* ]]'
run staging
check "empty staging refused by name" '[[ $rc -ne 0 && "$out" == *"has no staging target"* ]]'
configure STAGING_ENV_FILE "$server/staging/shared/site.env"
seed staging / "S=MARKER_s"
answer y
run staging
check "staging write when set" '[[ $rc -eq 0 && -f "$server/staging/shared/site.env" ]]'
run
check "check includes staging when set" '[[ "$out" == *"staging ("* ]]'
configure PROD_ENV_FILE ""
run prod
check "empty prod refused by name" '[[ $rc -ne 0 && "$out" == *"has no prod target"* ]]'

# ---- Script: GitHub ----
new_site
run
check "check lists names missing in Infisical" '[[ "$out" == *"Missing in Infisical:"*SERVER_HOST* ]]'
seed prod /github-actions "SERVER_HOST=MARKER_host" "SSH_PRIVATE_KEY=MARKER_key"
answer y
run github
check "github sets both secrets" '[[ $rc -eq 0 && "$out" == *"Done: 2 secrets set"* ]]'
check "github value arrives" '[[ "$(cat "$STUB_STATE/gh/SERVER_HOST")" == MARKER_host ]]'
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash test-push-env.sh`
Expected: every new case FAILs (no template yet).

- [ ] **Step 3: Create the template script**

`projects/common/templates/push-env/push-env.sh`:

```bash
#!/bin/bash
#
# push-env.sh: this site's env files and GitHub deploy secrets, from Infisical.
#
#   ./push-env.sh                  check every target and GitHub against Infisical (changes nothing)
#   ./push-env.sh local            write the local env file from Infisical
#   ./push-env.sh staging          write the staging server's file (asks first)
#   ./push-env.sh prod             write the production server's file (asks first)
#   ./push-env.sh github           set the deploy workflows' GitHub secrets (asks first)
#   ./push-env.sh import <target>  one time: load local, staging or prod's existing file into Infisical
#
# Run it on the Mac, logged in to Infisical. It shows variable names, never values.
#
# Safety: a write refuses an empty export, an export that lacks a name the current file has, and a
# file that isn't plain NAME=value lines. The replaced file is kept as <file>.bak-<timestamp>
# (newest only); both get ENV_FILE_MODE. An import refuses any name Infisical already has, so it
# never overwrites a value edited there, and verifies the result.
#
# Installed and updated by claude-config-repo/push-env-install.sh, which keeps the site config
# block. Edit only that block. The Infisical project ID comes from the repo's .infisical.yaml.

# shellcheck disable=SC2034  # read by push-env-install.sh
PUSH_ENV_VERSION="1.0.0"

# >>> site config
SITE_NAME="TODO"
SSH_HOST="TODO"              # ssh alias for this site's servers
LOCAL_ENV_FILE="TODO"        # relative to the repo root: .env.php (EE) or .env
STAGING_ENV_FILE=""          # absolute path on the server; empty = no staging target
PROD_ENV_FILE="TODO"         # absolute path on the server; empty = none (deploy writes it from GitHub)
ENV_FILE_MODE="600"          # set on the file and its backup; 600 needs PHP to run as the file's owner
INFISICAL_FOLDER="/"         # folder holding the site's secrets in each environment
INFISICAL_ENV_LOCAL="dev"
INFISICAL_ENV_STAGING="staging"
INFISICAL_ENV_PROD="prod"
GITHUB_SECRET_NAMES=""       # space-separated names the deploy workflows read; empty = no github step
INFISICAL_GITHUB_ENV="prod"
INFISICAL_GITHUB_FOLDER="/github-actions"
# <<< site config

set -euo pipefail
export LC_ALL=C   # one sort order everywhere, so names compare reliably

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ANSWER_SOURCE="${PUSH_ENV_TTY:-/dev/tty}"   # where confirmations are read; tests use a file
SETTING_NAMES="SITE_NAME SSH_HOST LOCAL_ENV_FILE STAGING_ENV_FILE PROD_ENV_FILE ENV_FILE_MODE
  INFISICAL_FOLDER INFISICAL_ENV_LOCAL INFISICAL_ENV_STAGING INFISICAL_ENV_PROD
  GITHUB_SECRET_NAMES INFISICAL_GITHUB_ENV INFISICAL_GITHUB_FOLDER"

# --- Functions that also run on the server (sent there with declare -f) ---

variable_names() {
  { grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$1" || true; } | cut -d= -f1 | LC_ALL=C sort -u
}

# One line per variable: its name and a checksum of its value, so changes can be named without
# moving a value off its machine. Surrounding quotes and a trailing CR are ignored: Infisical
# quotes every value, hand-written files often don't.
line_checksums() {
  local line value
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      [A-Za-z_]*=*)
        value="${line#*=}"
        value="${value%$'\r'}"
        case "$value" in
          \'*\') value="${value#\'}"; value="${value%\'}" ;;
          \"*\") value="${value#\"}"; value="${value%\"}" ;;
        esac
        printf '%s %s\n' "${line%%=*}" "$(printf '%s' "$value" | cksum | cut -d' ' -f1)"
        ;;
    esac
  done < "$1" | LC_ALL=C sort
}

# Why a file isn't plain NAME=value lines, or nothing when it is.
format_problem() {
  if head -n 1 "$1" | grep -q '^<?php'; then
    echo "it is PHP, not NAME=value lines"
  elif grep -qE '^[[:space:]]*export[[:space:]]+[A-Za-z_]' "$1"; then
    echo "it has 'export NAME=' lines"
  elif ! grep -qE '^[A-Za-z_][A-Za-z0-9_]*=' "$1"; then
    echo "it has no NAME=value lines"
  fi
  return 0
}

file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# A marker line (@NO_FOLDER, @NO_FILE, @EMPTY_FILE, @BAD_FORMAT <why>), or @MODE <mode> followed
# by the file's checksums.
describe_current() {
  local problem
  if [ ! -d "$(dirname "$1")" ]; then
    echo "@NO_FOLDER"
  elif [ ! -f "$1" ]; then
    echo "@NO_FILE"
  elif [ ! -s "$1" ]; then
    echo "@EMPTY_FILE"
  else
    problem="$(format_problem "$1")"
    if [ -n "$problem" ]; then
      echo "@BAD_FORMAT $problem"
      return 0
    fi
    echo "@MODE $(file_mode "$1")"
    line_checksums "$1"
  fi
}

# Replaces <target> with <incoming>, both ending up with <mode>. A subshell keeps its exit and trap local.
install_env_file() (
  set -euo pipefail
  local target="$1" incoming="$2" mode="$3"
  local staged="${target}.staged" backups_to_keep=1

  # These files hold secrets: never leave them behind, whatever happens.
  trap 'rm -f "$incoming" "$staged"' EXIT

  if [ ! -s "$incoming" ]; then
    echo "REFUSED: the Infisical export is empty. ${target} is unchanged."
    exit 1
  fi

  if [ -f "$target" ]; then
    local missing
    missing=$(comm -23 <(variable_names "$target") <(variable_names "$incoming"))
    if [ -n "$missing" ]; then
      echo "REFUSED: Infisical lacks names that ${target} has:"
      echo "$missing"
      exit 1
    fi
    if cmp -s "$target" "$incoming"; then
      chmod "$mode" "$target"
      echo "Already matches Infisical; nothing changed (mode set to $mode)."
      exit 0
    fi
    local backup
    backup="${target}.bak-$(date +%Y%m%d%H%M%S)"
    cp -p "$target" "$backup"
    chmod "$mode" "$backup"
    # Copy, then replace the contents, so the file keeps its owner.
    cp -p "$target" "$staged"
    cat "$incoming" > "$staged"
  else
    cp "$incoming" "$staged"
  fi
  chmod "$mode" "$staged"

  # Same folder, so the rename is atomic: a request never sees a half-written file.
  mv -f "$staged" "$target"

  # Backup names end in a timestamp, so the glob lists them oldest first.
  shopt -s nullglob
  local backups=("${target}".bak-*)
  local excess=$((${#backups[@]} - backups_to_keep))
  if [ "$excess" -gt 0 ]; then
    rm -f "${backups[@]:0:excess}"
  fi

  echo "Updated ${target} ($(variable_names "$target" | wc -l | tr -d ' ') variables)."
)

# --- Mac-side helpers ---

on_server() {
  # shellcheck disable=SC2087  # expands here on purpose: it sends these function definitions
  ssh "$SSH_HOST" "bash -s" <<EOF
export LC_ALL=C
$(declare -f variable_names line_checksums format_problem file_mode describe_current install_env_file)
$(printf '%q ' "$@")
EOF
}

check_settings() {
  local name
  for name in $SETTING_NAMES; do
    if ! declare -p "$name" >/dev/null 2>&1; then
      echo "ERROR: $name is missing from the site config block of $0." >&2
      echo "  Re-run push-env-install.sh, or add it from the template." >&2
      exit 1
    fi
    if [ "${!name}" = TODO ]; then
      echo "ERROR: $name is still TODO in the site config block of $0." >&2
      exit 1
    fi
  done
}

project_id() {
  local id
  id=$(sed -nE 's/^[[:space:]]*(project-id|projectId|workspaceId):[[:space:]]*"?([^"[:space:]]+)"?.*/\2/p' \
    "$REPO_ROOT/.infisical.yaml" 2>/dev/null | head -1)
  if [ -z "$id" ]; then
    echo "ERROR: no project ID in $REPO_ROOT/.infisical.yaml. Run 'infisical init' in the repo." >&2
    exit 1
  fi
  echo "$id"
}

# Sets ENV_SLUG and TARGET_FILE for local, staging or prod; refuses a target with no file.
choose_target() {
  local setting
  case "$1" in
    local)   ENV_SLUG="$INFISICAL_ENV_LOCAL";   setting="$LOCAL_ENV_FILE" ;;
    staging) ENV_SLUG="$INFISICAL_ENV_STAGING"; setting="$STAGING_ENV_FILE" ;;
    prod)    ENV_SLUG="$INFISICAL_ENV_PROD";    setting="$PROD_ENV_FILE" ;;
    *)
      echo "Unknown target '$1'. Use: local, staging, prod, github or import <target>" \
        "(or nothing, to check them all)." >&2
      exit 1
      ;;
  esac
  if [ -z "$setting" ]; then
    echo "$SITE_NAME has no $1 target (its file setting is empty)." >&2
    exit 1
  fi
  TARGET_FILE="$setting"
  [ "$1" = local ] && TARGET_FILE="$REPO_ROOT/$setting"
  return 0
}

configured_targets() {
  local targets=""
  [ -n "$LOCAL_ENV_FILE" ] && targets="local"
  [ -n "$STAGING_ENV_FILE" ] && targets="$targets staging"
  [ -n "$PROD_ENV_FILE" ] && targets="$targets prod"
  echo "$targets"
}

describe_target() {
  if [ "$1" = local ]; then
    describe_current "$TARGET_FILE"
  else
    on_server describe_current "$TARGET_FILE"
  fi
}

export_from_infisical() {
  # --expand=false: values containing $ must arrive unchanged. Read stdout rather than using
  # --output-file, which treats a name without an extension as something other than a file.
  if ! infisical export --projectId="$PROJECT_ID" --env="$ENV_SLUG" --path="$INFISICAL_FOLDER" \
      --expand=false --format=dotenv --silent > "$1" 2>"$WORK_DIR/export-errors"; then
    echo "ERROR: Infisical export of '$ENV_SLUG' failed:" >&2
    sed 's/^/  /' "$WORK_DIR/export-errors" >&2
    echo "  Logged out? Run: infisical login" >&2
    return 1
  fi
}

report_mode() {
  if [ -n "$1" ] && [ "$1" != "$ENV_FILE_MODE" ]; then
    echo "  Mode is $1, expected $ENV_FILE_MODE: chmod $ENV_FILE_MODE $TARGET_FILE (see the onboarding runbook)."
  fi
  return 0
}

# Prints what writing the export would change, by name. Returns 0 when there's nothing to do,
# 1 when there are changes, 2 when the write would be refused or can't happen.
compare() {
  local target="$1" export_file="$2" described="$WORK_DIR/described"
  local current_sums="$WORK_DIR/current" new_sums="$WORK_DIR/new" first
  if ! describe_target "$target" > "$described" || [ ! -s "$described" ]; then
    echo "  ERROR: couldn't read $TARGET_FILE (is $SSH_HOST reachable?)."
    return 2
  fi
  line_checksums "$export_file" > "$new_sums"

  if [ ! -s "$new_sums" ]; then
    echo "  Infisical '$ENV_SLUG' ${INFISICAL_FOLDER} has no variables. Nothing will be written."
    return 2
  fi
  first="$(head -1 "$described")"
  case "$first" in
    @NO_FOLDER)
      echo "  The folder $(dirname "$TARGET_FILE") doesn't exist. Check the site config block."
      return 2 ;;
    @NO_FILE|@EMPTY_FILE)
      echo "  No variables at $TARGET_FILE yet. Writing adds $(wc -l < "$new_sums" | tr -d ' ')."
      return 1 ;;
    @BAD_FORMAT*)
      echo "  REFUSED: $TARGET_FILE can't be used: ${first#@BAD_FORMAT }."
      return 2 ;;
  esac
  report_mode "$(sed -n 's/^@MODE //p' "$described")"
  { grep -v '^@' "$described" || true; } > "$current_sums"

  local changed added removed
  changed=$(join "$current_sums" "$new_sums" | awk '$2 != $3 {print $1}' | xargs)
  added=$(join -v2 "$current_sums" "$new_sums" | cut -d' ' -f1 | xargs)
  removed=$(join -v1 "$current_sums" "$new_sums" | cut -d' ' -f1 | xargs)

  if [ -z "$changed$added$removed" ]; then
    echo "  Up to date."
    return 0
  fi
  [ -n "$changed" ] && echo "  Changed: $changed"
  [ -n "$added" ] && echo "  New:     $added"
  if [ -n "$removed" ]; then
    echo "  Only on the file, not in Infisical: $removed"
    echo "  Add them to Infisical '$ENV_SLUG' (or delete them from the file), then run this again."
    return 2
  fi
  return 1
}

# confirm <target> <question start>: production needs "prod" typed; anything else needs y.
confirm() {
  local answer=""
  if [ "$1" = prod ]; then
    read -r -p "  $2 PRODUCTION? Type prod to confirm: " answer < "$ANSWER_SOURCE" || true
    [ "$answer" = prod ]
  else
    read -r -p "  $2 $1? [y/N] " answer < "$ANSWER_SOURCE" || true
    [ "$answer" = y ] || [ "$answer" = Y ]
  fi
}

push() {
  local target="$1" export_file="$WORK_DIR/export" status=0
  choose_target "$target"
  echo "$SITE_NAME: $target ($TARGET_FILE) from Infisical '$ENV_SLUG'"
  export_from_infisical "$export_file"
  compare "$target" "$export_file" || status=$?
  [ "$status" -eq 0 ] && return 0
  [ "$status" -eq 2 ] && exit 1

  if [ "$target" = local ]; then
    install_env_file "$TARGET_FILE" "$export_file" "$ENV_FILE_MODE"
    return
  fi
  if ! confirm "$target" "Write these changes to"; then
    echo "  Cancelled. Nothing changed."
    exit 1
  fi
  local incoming="${TARGET_FILE}.incoming"
  # Values travel on stdin, never on a command line the server's process list would show.
  ssh "$SSH_HOST" "umask 077 && cat > $(printf '%q' "$incoming")" < "$export_file"
  on_server install_env_file "$TARGET_FILE" "$incoming" "$ENV_FILE_MODE"
}

check_all() {
  local target status
  for target in $(configured_targets); do
    choose_target "$target"
    echo "$target ($TARGET_FILE), Infisical '$ENV_SLUG':"
    status=0
    export_from_infisical "$WORK_DIR/export" && compare "$target" "$WORK_DIR/export" || status=$?
    if [ "$status" -eq 1 ]; then echo "  To update: ./push-env.sh $target"; fi
    rm -f "$WORK_DIR/export"
  done
  if [ -n "${GITHUB_SECRET_NAMES// /}" ]; then
    check_github || true
  fi
  return 0
}

# --- GitHub Actions secrets ---

github_repo() {
  git -C "$REPO_ROOT" config --get remote.origin.url | sed -E 's#.*github\.com[:/]##; s#\.git$##'
}

require_gh() {
  if ! command -v gh >/dev/null; then
    echo "ERROR: the GitHub CLI isn't installed (brew install gh)." >&2
    exit 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    echo "ERROR: not logged in to GitHub. Run: gh auth login" >&2
    exit 1
  fi
}

# Writes one value from Infisical to a file. An empty file means the name is missing or empty.
github_value_to_file() {
  infisical secrets get "$1" --projectId="$PROJECT_ID" --env="$INFISICAL_GITHUB_ENV" \
    --path="$INFISICAL_GITHUB_FOLDER" --plain --expand=false --silent > "$2" 2>/dev/null || true
}

# Names (from GITHUB_SECRET_NAMES) that are missing or empty in Infisical.
github_names_missing_in_infisical() {
  local name
  for name in $GITHUB_SECRET_NAMES; do
    github_value_to_file "$name" "$WORK_DIR/value"
    [ -n "$(tr -d '[:space:]' < "$WORK_DIR/value")" ] || printf '%s ' "$name"
    rm -f "$WORK_DIR/value"
  done
}

check_github() {
  require_gh
  local repo missing in_github not_in_github extra name
  repo="$(github_repo)"
  echo "github ($repo Actions secrets), Infisical '$INFISICAL_GITHUB_ENV' $INFISICAL_GITHUB_FOLDER:"
  missing="$(github_names_missing_in_infisical)"
  in_github="$(gh secret list --repo "$repo" --json name -q '.[].name' | LC_ALL=C sort)"
  not_in_github=""
  for name in $GITHUB_SECRET_NAMES; do
    printf '%s\n' "$in_github" | grep -qx "$name" || not_in_github="$not_in_github $name"
  done
  # shellcheck disable=SC2086  # the names list is split on purpose
  extra="$(printf '%s\n' "$in_github" | grep -vxF -f <(printf '%s\n' $GITHUB_SECRET_NAMES) | xargs || true)"

  [ -n "$missing" ] && echo "  Missing in Infisical: $missing"
  [ -n "$not_in_github" ] && echo "  Not yet in GitHub:   $not_in_github"
  [ -n "$extra" ] && echo "  In GitHub but not managed here (left alone): $extra"
  if [ -z "$missing$not_in_github" ]; then
    # shellcheck disable=SC2086  # the names list is split on purpose
    echo "  All $(echo $GITHUB_SECRET_NAMES | wc -w | tr -d ' ') names are in both. GitHub never shows values, so run"
    echo "  ./push-env.sh github after changing one in Infisical."
  fi
  [ -z "$missing" ]
}

push_github() {
  require_gh
  local repo name count=0
  repo="$(github_repo)"
  if ! check_github; then
    echo "  Add the missing names to Infisical first. Nothing was changed."
    exit 1
  fi
  if ! confirm "GitHub ($repo)" "Set these secrets in"; then
    echo "  Cancelled. Nothing changed."
    exit 1
  fi
  for name in $GITHUB_SECRET_NAMES; do
    github_value_to_file "$name" "$WORK_DIR/value"
    # Checked again: a value must never be replaced with an empty one.
    if [ -z "$(tr -d '[:space:]' < "$WORK_DIR/value")" ]; then
      echo "  ERROR: couldn't read $name from Infisical. Stopped after $count of them." >&2
      exit 1
    fi
    gh secret set "$name" --repo "$repo" < "$WORK_DIR/value" >/dev/null
    rm -f "$WORK_DIR/value"
    count=$((count + 1))
    echo "  Set $name"
  done
  echo "  Done: $count secrets set. The next deploy uses them."
}

# --- Main ---

if ! command -v infisical >/dev/null; then
  echo "ERROR: the Infisical CLI isn't installed (brew install infisical/get-cli/infisical)." >&2
  exit 1
fi

check_settings
PROJECT_ID="$(project_id)"
WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

case "${1:-}" in
  "") check_all ;;
  github) push_github ;;
  *) push "$1" ;;
esac
```

Make it executable: `chmod 755 projects/common/templates/push-env/push-env.sh`

- [ ] **Step 4: Run the tests**

Run: `bash test-push-env.sh`
Expected: all PASS, last line `N passed, 0 failed`. Then `/bin/bash test-push-env.sh` (bash 3.2) gives the same.

- [ ] **Step 5: Lint**

Run: `shellcheck -S warning projects/common/templates/push-env/push-env.sh test-push-env.sh`
Expected: no output.

- [ ] **Step 6: Commit**

```bash
git add projects/common/templates/push-env/push-env.sh test-push-env.sh
git commit -m "feat(push-env): template script with settings check, format check and mode report

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 3: Import mode

**Files:**
- Modify: `projects/common/templates/push-env/push-env.sh` (add `import_target`, `verify_import`; main case)
- Modify: `test-push-env.sh` (add cases before `# ---- Last check`)

- [ ] **Step 1: Add the failing tests**

```bash
# ---- Script: import ----
new_site
printf 'A=MARKER_a\nB=MARKER_b\n' > "$site/local.env"
answer n
run import local
check "declined import writes nothing" '[[ $rc -ne 0 && ! -f "$STUB_STATE/infisical/dev_.env" ]]'
answer y
run import local
check "import local loads and verifies" '[[ $rc -eq 0 && "$out" == *"Imported and verified: 2"* ]]'
check "CLI table never shown" '[[ "$out" != *"SECRET VALUE"* ]]'
cp "$STUB_STATE/infisical/dev_.env" "$work/store-before"
run import local
check "import refuses a name Infisical has" '[[ $rc -ne 0 && "$out" == *"already has: A B"* ]]'
check "refused import writes nothing" 'cmp -s "$work/store-before" "$STUB_STATE/infisical/dev_.env"'

new_site
printf 'P=MARKER_p\n' > "$server/prod/shared/site.env"
answer prod
run import prod
check "import prod reads the server file" '[[ $rc -eq 0 && "$out" == *"Imported and verified: 1"* ]]'

new_site
printf 'A=MARKER_a\nB=MARKER_b\n' > "$site/local.env"
answer y
export STUB_INFISICAL_MANGLE=B
run import local
unset STUB_INFISICAL_MANGLE
check "verify names a changed value" '[[ $rc -ne 0 && "$out" == *"value differs in Infisical: B"* ]]'

new_site
printf 'A=MARKER_a\n' > "$site/local.env"
export STUB_INFISICAL_SET_FAILS=1
run import local
unset STUB_INFISICAL_SET_FAILS
check "CLI failure reported without its output" '[[ $rc -ne 0 && "$out" == *"Infisical refused the import"* ]]'

new_site
printf '<?php\n' > "$site/local.env"
run import local
check "import refuses a PHP file" '[[ $rc -ne 0 && "$out" == *"PHP"* ]]'
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash test-push-env.sh`
Expected: the import cases FAIL (`Unknown target 'import'`).

- [ ] **Step 3: Implement**

Insert before `# --- GitHub Actions secrets ---`:

```bash
# --- Import (one time, per environment) ---

import_target() {
  local target="$1" source_file="$WORK_DIR/import.env" existing="$WORK_DIR/existing.env"
  local problem clash names
  if [ -z "$target" ]; then
    echo "Usage: ./push-env.sh import local|staging|prod" >&2
    exit 1
  fi
  choose_target "$target"
  echo "$SITE_NAME: import $target ($TARGET_FILE) into Infisical '$ENV_SLUG' ${INFISICAL_FOLDER}"
  if [ "$target" = local ]; then
    if [ ! -f "$TARGET_FILE" ]; then
      echo "  REFUSED: $TARGET_FILE doesn't exist."
      exit 1
    fi
    cp "$TARGET_FILE" "$source_file"
  elif ! ssh "$SSH_HOST" "cat $(printf '%q' "$TARGET_FILE")" > "$source_file"; then
    echo "  REFUSED: couldn't read $TARGET_FILE on $SSH_HOST."
    exit 1
  fi
  chmod 600 "$source_file"

  problem="$(format_problem "$source_file")"
  if [ -n "$problem" ]; then
    echo "  REFUSED: $TARGET_FILE can't be imported: $problem."
    exit 1
  fi
  export_from_infisical "$existing"
  clash="$(comm -12 <(variable_names "$source_file") <(variable_names "$existing") | xargs)"
  if [ -n "$clash" ]; then
    echo "  REFUSED: Infisical '$ENV_SLUG' already has: $clash"
    echo "  Nothing was imported. To import again, delete those names in Infisical first."
    exit 1
  fi
  names="$(variable_names "$source_file" | xargs)"
  echo "  $(echo "$names" | wc -w | tr -d ' ') variables: $names"
  if ! confirm "$target" "Import these names from"; then
    echo "  Cancelled. Nothing was imported."
    exit 1
  fi
  # The CLI prints a table that includes values, so none of its output is shown.
  if ! infisical secrets set --file="$source_file" --projectId="$PROJECT_ID" --env="$ENV_SLUG" \
      --path="$INFISICAL_FOLDER" --silent >/dev/null 2>&1; then
    echo "  ERROR: Infisical refused the import. Check the '$ENV_SLUG' environment in the UI." >&2
    exit 1
  fi
  verify_import "$source_file"
}

# The import is done only when every name is in Infisical with the same value.
verify_import() {
  local source_file="$1" fresh="$WORK_DIR/fresh.env" missing differing
  export_from_infisical "$fresh"
  missing="$(comm -23 <(variable_names "$source_file") <(variable_names "$fresh") | xargs)"
  differing="$(join <(line_checksums "$source_file") <(line_checksums "$fresh") | awk '$2 != $3 {print $1}' | xargs)"
  if [ -n "$missing$differing" ]; then
    [ -n "$missing" ] && echo "  NOT VERIFIED: missing in Infisical after the import: $missing"
    [ -n "$differing" ] && echo "  NOT VERIFIED: value differs in Infisical: $differing" \
      "(fix it in the UI, then run ./push-env.sh)"
    exit 1
  fi
  echo "  Imported and verified: $(variable_names "$source_file" | wc -l | tr -d ' ') variables match."
}
```

In the main `case`, add the import line:

```bash
case "${1:-}" in
  "") check_all ;;
  github) push_github ;;
  import) import_target "${2:-}" ;;
  *) push "$1" ;;
esac
```

- [ ] **Step 4: Run the tests and lint**

Run: `bash test-push-env.sh && /bin/bash test-push-env.sh`
Expected: `N passed, 0 failed` twice.
Run: `shellcheck -S warning projects/common/templates/push-env/push-env.sh test-push-env.sh`
Expected: no output.

- [ ] **Step 5: Commit**

```bash
git add projects/common/templates/push-env/push-env.sh test-push-env.sh
git commit -m "feat(push-env): one-time import into Infisical, refusing existing names and verifying

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

## Chunk 2: The installer

### Task 4: Installer tests

**Files:**
- Modify: `test-push-env.sh` (add cases before `# ---- Last check`)

- [ ] **Step 1: Add the failing tests**

```bash
# ---- Installer ----
# make_repo <dir>: an empty git repo with the folders the fixtures write into.
make_repo() {
  rm -rf "$1"
  mkdir -p "$1/.admin-scripts" "$1/.github/deploy-scripts" "$1/.github/workflows"
  git init -q "$1"
}
setting_in() { sed -nE "s/^$2=\"([^\"]*)\".*/\1/p" "$1/.admin-scripts/push-env.sh" | head -1; }

# EE without staging (cfk-like): upgrade.sh lists a staging path, which must be ignored.
ee="$work/ee"
make_repo "$ee"
mkdir -p "$ee/system/ee"
printf 'SSH_HOST="websvr-ee"\nPROD_PATH="/srv/ee/httpdocs/current"\nHAS_STAGING="no"\nSTAGING_PATH=""\n' \
  > "$ee/.admin-scripts/ee-migrate.sh"
printf 'SSH_HOST="websvr-ee"\nSTAGING_PATH="/srv/stg.ee/httpdocs/current"\n' > "$ee/.admin-scripts/upgrade.sh"
# shellcheck disable=SC2016  # literal deploy-script text
printf 'ln -s "${BASE_PATH}/shared/.env.php" .env.php\n' > "$ee/.github/deploy-scripts/ee-production.sh"
# shellcheck disable=SC2016
printf 'h: ${{ secrets.SERVER_HOST }}\np: ${{ secrets.PROD_DB_PASS }}\ns: ${{ secrets.STAGE_DB_PASS }}\nt: ${{ secrets.GITHUB_TOKEN }}\n' \
  > "$ee/.github/workflows/deploy-ee-production.yml"
"$INSTALL" "$ee" > "$work/install-out" 2>&1
rc=$?
check "EE install succeeds" '[[ $rc -eq 0 && -x "$ee/.admin-scripts/push-env.sh" ]]'
check "EE local file" '[[ "$(setting_in "$ee" LOCAL_ENV_FILE)" == .env.php ]]'
check "EE prod file in shared/" '[[ "$(setting_in "$ee" PROD_ENV_FILE)" == /srv/ee/httpdocs/shared/.env.php ]]'
check "EE staging ignored without a staging deploy" '[[ -z "$(setting_in "$ee" STAGING_ENV_FILE)" ]]'
check "EE ssh host" '[[ "$(setting_in "$ee" SSH_HOST)" == websvr-ee ]]'
check "EE github names: no STAGE_, no GITHUB_TOKEN" '[[ "$(setting_in "$ee" GITHUB_SECRET_NAMES)" == "PROD_DB_PASS SERVER_HOST" ]]'
check "site name left TODO and reported" '[[ "$(setting_in "$ee" SITE_NAME)" == TODO ]] && grep -q "TODO: SITE_NAME" "$work/install-out"'
check "gitignore line added" '[[ $(grep -c "^\.admin-scripts/push-env\.sh$" "$ee/.gitignore") -eq 1 ]]'

# Update keeps the block; gitignore line not added twice.
awk '{ if (index($0, "SITE_NAME=\"") == 1) print "SITE_NAME=\"Kept Site\""; else print }' \
  "$ee/.admin-scripts/push-env.sh" > "$work/tmp" && mv "$work/tmp" "$ee/.admin-scripts/push-env.sh"
"$INSTALL" "$ee" > "$work/install-out" 2>&1
check "update keeps the site block" '[[ "$(setting_in "$ee" SITE_NAME)" == "Kept Site" ]]'
check "update reports the version" 'grep -q "updated 1.0.0 (was 1.0.0)" "$work/install-out"'
check "gitignore line still once" '[[ $(grep -c "^\.admin-scripts/push-env\.sh$" "$ee/.gitignore") -eq 1 ]]'

# Craft with staging, no shared link: base-deploy's <base>/.env; settings from sync.sh.
craft="$work/craft"
make_repo "$craft"
touch "$craft/craft"
printf 'SSH_HOST="websvr-c"\nPROD_REMOTE_PATH="/srv/c/httpdocs/current"\nDEV_REMOTE_PATH="/srv/stg.c/httpdocs/current"\n' \
  > "$craft/.admin-scripts/sync.sh"
# shellcheck disable=SC2016
printf 's: ${{ secrets.STAGE_DB_PASS }}\n' > "$craft/.github/workflows/deploy-c-staging.yml"
"$INSTALL" "$craft" >/dev/null 2>&1
check "Craft local file" '[[ "$(setting_in "$craft" LOCAL_ENV_FILE)" == .env ]]'
check "Craft prod file at base" '[[ "$(setting_in "$craft" PROD_ENV_FILE)" == /srv/c/httpdocs/.env ]]'
check "Craft staging file at base" '[[ "$(setting_in "$craft" STAGING_ENV_FILE)" == /srv/stg.c/httpdocs/.env ]]'
check "staging site keeps STAGE_ names" '[[ "$(setting_in "$craft" GITHUB_SECRET_NAMES)" == STAGE_DB_PASS ]]'

# Laravel linking ${SHARED_DIR}/.env (statements-studio style).
lar="$work/laravel"
make_repo "$lar"
touch "$lar/artisan"
printf 'SSH_HOST="websvr-l"\nPROD_REMOTE_PATH="/srv/l/current"\n' > "$lar/.admin-scripts/sync.sh"
# shellcheck disable=SC2016
printf 'ln -sfn "${SHARED_DIR}/.env" "${RELEASE_DIR}/.env"\n' > "$lar/.github/deploy-scripts/l-production.sh"
"$INSTALL" "$lar" >/dev/null 2>&1
check "Laravel prod file in shared/" '[[ "$(setting_in "$lar" PROD_ENV_FILE)" == /srv/l/shared/.env ]]'

# Coilpack: matches EE and Laravel, must be detected first.
coil="$work/coil"
make_repo "$coil"
mkdir -p "$coil/ee/system/ee"
touch "$coil/artisan"
printf 'SSH_HOST="websvr-d"\nPROD_PATH="/srv/d/httpdocs/current"\nHAS_STAGING="no"\n' > "$coil/.admin-scripts/ee-migrate.sh"
"$INSTALL" "$coil" >/dev/null 2>&1
check "Coilpack local file" '[[ "$(setting_in "$coil" LOCAL_ENV_FILE)" == .env ]]'
check "Coilpack prod file at base" '[[ "$(setting_in "$coil" PROD_ENV_FILE)" == /srv/d/httpdocs/.env ]]'

# No admin scripts: base path unknown.
bare="$work/bare"
make_repo "$bare"
touch "$bare/artisan"
"$INSTALL" "$bare" > "$work/install-out" 2>&1
rc=$?
check "unknown base path left TODO" '[[ $rc -eq 0 && "$(setting_in "$bare" PROD_ENV_FILE)" == TODO ]]'

# Pre-1.0 copy (cps/cfk) with the old markers is converted, its values kept.
old="$work/old"
make_repo "$old"
printf '#!/bin/bash\n# ---- Site settings ----\nSITE_NAME="Old Site"\nSSH_HOST="websvr-o"\n# ---- End of site settings ----\necho old logic\n' \
  > "$old/.admin-scripts/push-env.sh"
"$INSTALL" "$old" > "$work/install-out" 2>&1
check "old markers converted" 'grep -q "^# >>> site config" "$old/.admin-scripts/push-env.sh" && ! grep -q "Site settings" "$old/.admin-scripts/push-env.sh"'
check "old values kept" '[[ "$(setting_in "$old" SITE_NAME)" == "Old Site" ]]'
check "old logic replaced" '! grep -q "echo old logic" "$old/.admin-scripts/push-env.sh"'
check "pre-1.0 reported" 'grep -q "was pre-1.0" "$work/install-out"'

# A copy with no recognisable block is refused and left alone.
nob="$work/nob"
make_repo "$nob"
echo "no markers here" > "$nob/.admin-scripts/push-env.sh"
"$INSTALL" "$nob" >/dev/null 2>&1
rc=$?
check "no-block copy exits 2" '[[ $rc -eq 2 ]]'
check "no-block copy unchanged" '[[ "$(cat "$nob/.admin-scripts/push-env.sh")" == "no markers here" ]]'

# A repo that already ignores .admin-scripts gets no extra line.
ign="$work/ign"
make_repo "$ign"
touch "$ign/craft"
printf '/.admin-scripts\n' > "$ign/.gitignore"
"$INSTALL" "$ign" >/dev/null 2>&1
check "ignored folder needs no line" '! grep -q "push-env" "$ign/.gitignore"'
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash test-push-env.sh`
Expected: installer cases FAIL (`push-env-install.sh` doesn't exist).

- [ ] **Step 3: Commit**

```bash
git add test-push-env.sh
git commit -m "test(push-env): installer cases for EE, Craft, Laravel, Coilpack and updates

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 5: Installer

**Files:**
- Create: `push-env-install.sh`

- [ ] **Step 1: Create it**

```bash
#!/usr/bin/env bash
# push-env-install.sh <repo>... — install or update .admin-scripts/push-env.sh (env files and GitHub
# deploy secrets from Infisical) in each site repo.
#
# Update: keeps the site config block of the existing copy (converting the pre-1.0
# "---- Site settings ----" markers once) and replaces the rest with the template.
# New install: pre-fills the block by stack from the repo's admin scripts, deploy scripts and
# workflows; anything it can't settle is TODO, and the script refuses to run until it's filled.
# Never commits, never contacts Infisical or a server, never reads an env file.
# Exit 0 when every repo was installed or updated, 2 when any was refused.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="${PUSH_ENV_TEMPLATE:-$SCRIPT_DIR/projects/common/templates/push-env/push-env.sh}"
BLOCK_START='# >>> site config'
BLOCK_END='# <<< site config'
OLD_START='# ---- Site settings ----'
OLD_END='# ---- End of site settings ----'

# setting_from <file> <NAME>: the quoted value of NAME="..." in a shell script, or nothing.
setting_from() {
  [ -f "$1" ] || return 0
  sed -nE "s/^$2=\"([^\"]*)\".*/\1/p" "$1" | head -1
}

# first_setting <repo> <NAME>...: the first non-empty value, trying each name in the admin scripts.
first_setting() {
  local repo="$1" name file value
  shift
  for name in "$@"; do
    for file in ee-migrate.sh upgrade.sh sync.sh; do
      value="$(setting_from "$repo/.admin-scripts/$file" "$name")"
      if [ -n "$value" ]; then echo "$value"; return 0; fi
    done
  done
}

detect_stack() {
  if [ -d "$1/ee/system/ee" ] && [ -f "$1/artisan" ]; then echo coilpack
  elif [ -d "$1/system/ee" ]; then echo ee
  elif [ -f "$1/craft" ]; then echo craft
  elif [ -f "$1/artisan" ]; then echo laravel
  else echo unknown
  fi
}

# Staging only when the site really deploys there (upgrade.sh lists paths for sites that don't).
has_staging() {
  [ "$(setting_from "$1/.admin-scripts/ee-migrate.sh" HAS_STAGING)" = yes ] && return 0
  ls "$1"/.github/workflows/deploy-*stag*.yml >/dev/null 2>&1
}

# links_shared <repo> <file name>: a deploy script links shared/<name> into each release.
links_shared() {
  local escaped
  escaped="$(printf '%s' "$2" | sed 's/\./\\./g')"
  grep -qsE "(shared/|SHARED_DIR\\}/)${escaped}([\"' ]|$)" "$1"/.github/deploy-scripts/*.sh
}

# server_file <repo> <release path> <file name>: where the server's env file lives.
server_file() {
  local base
  if [ -z "$2" ]; then echo TODO; return 0; fi
  base="${2%/current}"
  if links_shared "$1" "$3"; then echo "$base/shared/$3"; else echo "$base/$3"; fi
}

# github_names <repo> <has staging: yes|no>: secret names the workflows read.
github_names() {
  local names
  names="$(grep -ho 'secrets\.[A-Z_][A-Z0-9_]*' "$1"/.github/workflows/*.yml 2>/dev/null \
    | sed 's/^secrets\.//' | LC_ALL=C sort -u | { grep -vx GITHUB_TOKEN || true; })"
  if [ "$2" = no ]; then names="$(printf '%s\n' "$names" | { grep -v '^STAGE_' || true; })"; fi
  printf '%s\n' "$names" | xargs
}

# fill_block <NAME=value>...: the template's site config block with those settings filled in.
fill_block() {
  local block assignment
  block="$(sed -n "/^$BLOCK_START/,/^$BLOCK_END/p" "$TEMPLATE")"
  for assignment in "$@"; do
    block="$(printf '%s\n' "$block" | NAME="${assignment%%=*}" VALUE="${assignment#*=}" awk '
      index($0, ENVIRON["NAME"] "=\"") == 1 { sub(/"[^"]*"/, "\"" ENVIRON["VALUE"] "\"") } { print }')"
  done
  printf '%s\n' "$block"
}

# new_block <repo>: a pre-filled block for a repo with no copy yet.
new_block() {
  local repo="$1" stack local_file host release staging="no" staging_file="" prod_file
  stack="$(detect_stack "$repo")"
  case "$stack" in
    ee) local_file=".env.php" ;;
    craft|laravel|coilpack) local_file=".env" ;;
    *) local_file="TODO" ;;
  esac
  host="$(first_setting "$repo" SSH_HOST)"
  release="$(first_setting "$repo" PROD_PATH PRODUCTION_PATH PROD_REMOTE_PATH)"
  has_staging "$repo" && staging="yes"
  if [ "$local_file" = TODO ]; then
    prod_file="TODO"
    [ "$staging" = yes ] && staging_file="TODO"
  else
    prod_file="$(server_file "$repo" "$release" "$local_file")"
    if [ "$staging" = yes ]; then
      staging_file="$(server_file "$repo" "$(first_setting "$repo" STAGING_PATH DEV_REMOTE_PATH)" "$local_file")"
    fi
  fi
  fill_block "SSH_HOST=${host:-TODO}" "LOCAL_ENV_FILE=$local_file" "PROD_ENV_FILE=$prod_file" \
    "STAGING_ENV_FILE=$staging_file" "GITHUB_SECRET_NAMES=$(github_names "$repo" "$staging")"
}

# existing_block <file>: the copy's block in the current markers, or nothing if it has none.
existing_block() {
  if grep -q "^$BLOCK_START" "$1"; then
    sed -n "/^$BLOCK_START/,/^$BLOCK_END/p" "$1"
  elif grep -q "^$OLD_START" "$1"; then
    echo "$BLOCK_START"
    sed -n "/^$OLD_START/,/^$OLD_END/p" "$1" | sed '1d;$d'
    echo "$BLOCK_END"
  fi
}

ensure_ignored() {
  git -C "$1" check-ignore -q .admin-scripts/push-env.sh && return 0
  printf '\n# Infisical push script (site settings, local only)\n.admin-scripts/push-env.sh\n' >> "$1/.gitignore"
}

install_one() {
  local repo="$1" dest="$1/.admin-scripts/push-env.sh" block_file action old_version="none" new_version
  if ! git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "== ${repo##*/}: not a git repo, skipped"
    return 2
  fi
  new_version="$(setting_from "$TEMPLATE" PUSH_ENV_VERSION)"
  block_file="$(mktemp)"
  if [ -f "$dest" ]; then
    old_version="$(setting_from "$dest" PUSH_ENV_VERSION)"
    old_version="${old_version:-pre-1.0}"
    existing_block "$dest" > "$block_file"
    if [ ! -s "$block_file" ]; then
      echo "== ${repo##*/}: $dest has no site config block; not overwritten"
      rm -f "$block_file"
      return 2
    fi
    action="updated"
  else
    new_block "$repo" > "$block_file"
    action="installed"
  fi
  mkdir -p "$repo/.admin-scripts"
  sed -e "/^$BLOCK_START/r $block_file" -e "/^$BLOCK_START/,/^$BLOCK_END/d" "$TEMPLATE" > "$dest.new" \
    && mv "$dest.new" "$dest"
  chmod 700 "$dest"
  ensure_ignored "$repo"

  echo "== ${repo##*/}: $action $new_version (was $old_version)"
  grep -E '^[A-Z_]+="' "$block_file" | sed 's/^/   /'
  grep -E '^[A-Z_]+="TODO"' "$block_file" | sed -E 's/^([A-Z_]+)=.*/   TODO: \1/'
  rm -f "$block_file"
  return 0
}

[ $# -gt 0 ] || { echo "usage: push-env-install.sh <repo>..." >&2; exit 2; }
[ -f "$TEMPLATE" ] || { echo "template not found: $TEMPLATE" >&2; exit 2; }
status=0
for repo in "$@"; do
  install_one "$repo" || status=2
done
exit "$status"
```

Make it executable: `chmod 755 push-env-install.sh`

Note: the report lines print hosts, paths and names only: the block holds no values.

- [ ] **Step 2: Run the tests**

Run: `bash test-push-env.sh && /bin/bash test-push-env.sh`
Expected: `N passed, 0 failed` twice.

- [ ] **Step 3: Lint**

Run: `shellcheck -S warning push-env-install.sh test-push-env.sh projects/common/templates/push-env/push-env.sh`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add push-env-install.sh
git commit -m "feat(push-env): installer keeps site settings or pre-fills them by stack

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 6: CI lint list

**Files:**
- Modify: `.github/workflows/tests.yml` (shellcheck file list, after `test-ee-migrate-install.sh`)

- [ ] **Step 1: Add the three files**

```yaml
          test-ee-migrate-install.sh
          push-env-install.sh
          test-push-env.sh
          projects/common/templates/push-env/push-env.sh
```

- [ ] **Step 2: Run the whole suite**

Run: `./run-tests.sh push-env ee-migrate-install`
Expected: both suites report `0 failed`.

- [ ] **Step 3: Commit**

```bash
git add .github/workflows/tests.yml
git commit -m "ci: shellcheck the push-env template, installer and tests

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

## Chunk 3: Skill, tracker and the first two sites

### Task 7: The onboarding skill and note template

**Files:**
- Create: `global-skills/infisical-onboard/SKILL.md`
- Create: `global-skills/infisical-onboard/okf-integration.md`

- [ ] **Step 1: Write SKILL.md**

```markdown
---
name: infisical-onboard
description: >-
  Move a CPS site's secrets into the Mac's Infisical and manage them with
  .admin-scripts/push-env.sh: preflight, install the script, import the local, staging and
  production env files, put the GitHub deploy secrets in Infisical, ship, tighten the server
  file's mode. Use when Robert asks to move a site or app to Infisical, onboard a repo to
  push-env, "set up push-env", or update push-env across sites. SSH-deployed sites only
  (ExpressionEngine, Coilpack, Craft, Laravel).
---

# Onboard a site to Infisical with push-env.sh

Spec: claude-config-repo `docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.
Tracker: claude-config-repo `docs/runbooks/infisical-rollout.md` — update the site's row after
every step, so the work can stop and resume.

## Rules

- Infisical commands and `push-env.sh` run on the Mac, **by Robert**. Hand him the command.
- Names only, never values. Never open an env file, `secrets.yaml` or the server's env file.
- Every production step (import prod, github, chmod) is a command handed over, never run.
- The safety hook blocks command text: no `.env` in a command, `git commit -F <file>` for
  messages that need it, no `for` loops in ssh commands, `git rev-parse` instead of a `.git` path.
- Pushing `main` deploys. Ship only with Robert's yes, through `cps-ship.sh`.

## Steps

| # | Who | Step |
|---|---|---|
| 0 | Claude | Preflight (below). Stop and report if the env file isn't dotenv or isn't where the stack profile expects. |
| 1 | Claude | `bash <kit>/push-env-install.sh <repo>`; settle every `TODO` with Robert (edit the gitignored copy). |
| 2 | Robert | Create or confirm the Infisical project (`website-<repo>` / `app-<repo>`), then `infisical init` in the repo. Claude commits `.infisical.yaml` (project ID only). |
| 3 | Robert | `.admin-scripts/push-env.sh import local`, `import staging` (if set), `import prod`. Each prints "Imported and verified". A "value differs" name is fixed in the UI. |
| 4 | Robert | Type the GitHub secret names into `prod` → `/github-actions` from the old `secrets.yaml`. `.admin-scripts/push-env.sh` must show every target "Up to date" and "All N names are in both". |
| 5 | Robert | `.admin-scripts/push-env.sh github` |
| 6 | Claude | Branch from the site's integration branch: README "Secrets" section, `.okf/integrations/infisical.md` from `okf-integration.md`, `.okf/index.md` link, `.okf/log.md` line, `git rm` the old uploader (`.github/deploy-scripts/manage-secrets.sh`), workflow missing-secret message → "Add them to Infisical (<project>, prod, folder /github-actions), then run .admin-scripts/push-env.sh github on the Mac". Run `okf-check.sh`. Ship with Robert's yes; the deploy tests the GitHub secrets (`gh run watch`). |
| 7 | Robert | For each server file the check reports with a wrong mode: `ssh <host> 'chmod 600 <file>'`, then load the site at once; rollback `chmod 644`. |
| 8 | Robert | Delete the old `secrets.yaml` once the deploy succeeded. |

## Preflight (step 0)

1. Stack: `ee/system/ee` + `artisan` = Coilpack; `system/ee` = EE; `craft` = Craft; `artisan` = Laravel.
2. Where the server file comes from: `git grep -n -E 'shared/|SHARED_DIR|ln -s' -- .github/deploy-scripts`
   (a `shared/<file>` link wins; otherwise base-deploy.yml links `<base>/.env`). Confirm with a
   names-only listing: `ssh <host> 'ls -la <base> <base>/shared'`.
3. Staging: `ee-migrate.sh` `HAS_STAGING`, or a `deploy-*stag*.yml` workflow. Not `upgrade.sh`.
4. GitHub: `gh secret list --json name -q '.[].name'`; the old uploader under `.github/deploy-scripts/`.
5. Stack checks: Laravel — does any deploy run `config:cache`? (then a pushed `.env` needs a
   re-cache); `APP_KEY` (Laravel) and `CRAFT_SECURITY_KEY` (Craft) must import unchanged — the
   import's verify proves it.

## Updating every site

`bash <kit>/push-env-install.sh <repo>...` keeps each site block. Then Robert runs
`.admin-scripts/push-env.sh` in each; every target should still be "Up to date".
```

- [ ] **Step 2: Write okf-integration.md**

```markdown
---
type: Integration
title: Infisical secrets and push-env.sh
description: Where the site's env values and GitHub deploy secrets live (the Mac's Infisical) and how they reach local, the servers and GitHub (.admin-scripts/push-env.sh, never the deploy).
tags: [secrets, deploy, infisical]
status: stable
generated: { by: claude-code/<model>, at: <ISO 8601> }
stale_after: <ISO 8601, six months on>
sources:
  - id: script
    resource: .admin-scripts/push-env.sh
  - id: yaml
    resource: .infisical.yaml
---

# What it does

Infisical holds the values the site reads from `<LOCAL_ENV_FILE>`. It runs on the developer's Mac
(`http://localhost:8088`), so GitHub Actions can't reach it and the deploy doesn't use it. Project
`<project name>`; its ID is in `.infisical.yaml`.[^yaml] Environments: `dev` (local)<, `staging`>,
`prod`. GitHub deploy secrets are in `prod` → `/github-actions`.

The server file `<PROD_ENV_FILE>`< and `<STAGING_ENV_FILE>`> is written from the Mac with
`.admin-scripts/push-env.sh` (gitignored; installed by claude-config-repo `push-env-install.sh`):[^script]

- `./push-env.sh` compares every target and GitHub with Infisical by name, and reports file modes;
- `./push-env.sh local|staging|prod` writes one (servers ask first; production needs `prod` typed);
- `./push-env.sh github` sets the deploy secrets.

# Rules for Claude

- Infisical commands and `push-env.sh` run on the Mac, by the developer.
- Report names only, never values.
- A server push is a remote config change: hand the command to the developer.

[^script]: `.admin-scripts/push-env.sh`
[^yaml]: `.infisical.yaml`
```

- [ ] **Step 3: Check it links**

Run: `bash scripts/link-global-skills.sh --dry-run`
Expected: a line naming `infisical-onboard` as a link it would create.

- [ ] **Step 4: Commit**

```bash
git add global-skills/infisical-onboard
git commit -m "feat(skills): infisical-onboard runbook and site note template

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 8: Rollout tracker and docs index

**Files:**
- Create: `docs/runbooks/infisical-rollout.md`
- Modify: `docs/README.md` ("Step by step" table, after the Monthly safety check row)

- [ ] **Step 1: Write the tracker**

```markdown
# Infisical rollout

Which CPS sites get their secrets from Infisical through `.admin-scripts/push-env.sh`. The
`infisical-onboard` skill updates a row after each step (0–8, as in the skill). Spec:
`docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.

| Repo | Stack | Staging | push-env | Last step done | Notes |
|---|---|---|---|---|---|
| cps | EE | yes | pre-1.0 | 8 | moved 2026-12-17; update with the installer |
| cfk | EE | no | pre-1.0 | 7 | moved 2026-12-18; `secrets.yaml` not yet deleted |
| cpsp | EE | yes | – | – | |
| cyntc | EE | yes | – | – | |
| diabetes | Coilpack | no | – | – | |
| intranet-backend | Coilpack | no | – | – | |
| healthy-screen-use | Craft | check | – | – | |
| healthygenerations | Craft | check | – | – | |
| statements-studio | Laravel | check | – | – | links `shared/.env` |
| membercentre, docs, intranet-frontend, expenses | check | check | – | – | env source to confirm in preflight |
```

- [ ] **Step 2: Link it from docs/README.md**

Add after the `[Monthly safety check](runbooks/safety-checkup.md)` row:

```markdown
| [Infisical rollout](runbooks/infisical-rollout.md) | Which sites get their secrets from Infisical, and how far each has got |
```

- [ ] **Step 3: Commit**

```bash
git add docs/runbooks/infisical-rollout.md docs/README.md
git commit -m "docs(runbooks): Infisical rollout tracker

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 9: Update cps and cfk to the template

The site copies are gitignored, so nothing is committed in those repos.

- [ ] **Step 1: Install over the pre-1.0 copies**

Run: `bash push-env-install.sh ../cps ../cfk`
Expected: `== cps: updated 1.0.0 (was pre-1.0)` and `== cfk: updated 1.0.0 (was pre-1.0)`, each with
its settings (cps: staging set; cfk: `STAGING_ENV_FILE=""`) and no `TODO` lines.

- [ ] **Step 2: Robert checks both against Infisical**

Hand over, to run on the Mac:

```sh
cd ~/Web/code/github.com/canadian-paediatric-society/cps && .admin-scripts/push-env.sh
cd ~/Web/code/github.com/canadian-paediatric-society/cfk && .admin-scripts/push-env.sh
```

Expected: every target "Up to date", GitHub "All N names are in both". Mode lines may appear for
local files (the local copy may be 644); servers should show none (cfk prod is 600).

- [ ] **Step 3: Update the tracker**

Set cps and cfk `push-env` to `1.0.0` in `docs/runbooks/infisical-rollout.md`; commit:

```bash
git add docs/runbooks/infisical-rollout.md
git commit -m "docs(runbooks): cps and cfk on push-env 1.0.0

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

- [ ] **Step 4: Finish the branch**

Run the full suite: `./run-tests.sh` (expect every suite `0 failed`), then merge
`feature/push-env-fleet` into `main` locally. Pushing the kit needs Robert's yes (main already
carries the unpushed `a515617`).
