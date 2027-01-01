#!/usr/bin/env bash
#
# safety-guard.sh — Claude Code PreToolUse hook (deployed by ai-config)
#
# Enforces the Operational Safety Guardrails from CLAUDE.md at the harness level,
# so they hold even when an allow rule would auto-approve a command:
#   - Secrets     → deny reading .env / keys / credentials (Bash and file tools);
#                   ask before writing credential-shaped strings into files or commands
#   - Publishing  → ask before git push, PR/release changes, package publishing
#   - Production  → ask before deploys, remote shells, cloud/infra CLIs, DB drops;
#                   deny remote commands that change a production target declared in
#                   ai-config.conf [remote]; let read-only remote checks through
#   - Destructive → deny catastrophic deletes; ask before irreversible git/DB ops
#   - Harness     → ask before edits to .claude/settings*.json or .claude/hooks/
#   - MCP         → ask before MCP tools that push, deploy, send, buy, delete or
#                   write (incl. SQL writes); read-only and browser tools pass
#
# Contract: reads the PreToolUse JSON payload on stdin. Prints a
# hookSpecificOutput JSON with permissionDecision "deny" or "ask", or prints
# nothing to defer to the normal permission rules. Always exits 0 so a guard
# bug can never wedge a session (the settings deny-list remains the backstop).
#
# Source of truth: claude-optimizer/projects/common/hooks/safety-guard.sh
# Tests:           claude-optimizer/tests/test-safety-guard.sh

set -uo pipefail

# --pre-commit: run as a git pre-commit hook (no JSON on stdin); see staged_leaks below.
# --allowed-paths: print how ai-config.allow in $CLAUDE_PROJECT_DIR is read, one line per entry:
#   ok<TAB>entry  |  ignored<TAB>entry<TAB>reason   (used by setup-project.sh on every run)
# --checks <pid>: the checks themselves, started by the hook run with that pid; see "Overall
#   time limit" below.
GUARD_MODE=hook
GUARD_PARENT=""
if [[ "${1:-}" == --pre-commit ]]; then
  GUARD_MODE="pre-commit"
  input=""
elif [[ "${1:-}" == --allowed-paths ]]; then
  GUARD_MODE="allowed-paths"
  input=""
else
  [[ "${1:-}" == --checks ]] && GUARD_PARENT="${2:-0}"
  input="$(cat)"
fi

# Two copies can be registered: the global one (~/.claude/hooks, put in ~/.claude/settings.json
# by scripts/install-global-guard.sh) and a project's own. The global copy ALWAYS evaluates:
# project files (a cloned repo's settings and hook) must never be able to switch it off. To
# avoid checking a call twice, the PROJECT copy stands aside instead, and only when the
# user-owned settings register the global guard and the global copy is byte-identical to this
# one, so the same checks run anyway. Otherwise both run.
# Only for a real Claude Code call (it always sends session_id): --doctor's live test and the
# test suites run a project copy directly, and must see it decide.
if [[ "${AI_CONFIG_GUARD_SCOPE:-}" != global && "$GUARD_MODE" == hook && -z "$GUARD_PARENT" && "$input" == *'"session_id"'* ]] \
   && cmp -s "$HOME/.claude/hooks/safety-guard.sh" "${BASH_SOURCE[0]}" \
   && command -v jq >/dev/null 2>&1 \
   && jq -e '[.hooks.PreToolUse[]? | select((.matcher // "") as $m | $m == "" or $m == "*" or ($m | test("Bash") and test("Read") and test("mcp")))
              | .hooks[]?.command | strings | test("^AI_CONFIG_GUARD_SCOPE=global ")] | any' \
        "$HOME/.claude/settings.json" >/dev/null 2>&1; then
  exit 0
fi

# $1 is a dotted path; a `name[]` segment iterates an array (one value per line).
json_field() {
  if command -v jq >/dev/null 2>&1; then
    # The "?"s keep one odd element (a string among objects) from ending the whole list.
    local expr="${1//\[\]/[]?}"
    [[ "$expr" == *'?' ]] || expr="$expr?"
    printf '%s' "$input" | jq -r "$expr // empty" 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$input" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
vals = [d]
for k in sys.argv[1].lstrip(".").split("."):
    each = k.endswith("[]")
    k = k[:-2] if each else k
    vals = [v.get(k) for v in vals if isinstance(v, dict)]
    if each:
        vals = [x for v in vals if isinstance(v, list) for x in v]
sys.stdout.write("\n".join(v for v in vals if isinstance(v, str)))
' "$1" 2>/dev/null
  fi
}

# json_strings — every text value in the tool input, decoded, one after another; then each
# short one again as "key": "value", so a password argument is still recognised by its name.
json_strings() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$input" | jq -r '.tool_input | (.. | strings),
      (.. | objects | to_entries[] | select(.value | type == "string") | "\"\(.key)\": \"\(.value)\"")' 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    printf '%s' "$input" | python3 -c '
import json, sys
values, pairs = [], []
def walk(node):
    if isinstance(node, str):
        values.append(node)
    elif isinstance(node, list):
        for item in node:
            walk(item)
    elif isinstance(node, dict):
        for key, item in node.items():
            if isinstance(item, str):
                pairs.append("\"%s\": \"%s\"" % (key, item))
            walk(item)
try:
    walk(json.load(sys.stdin).get("tool_input"))
except Exception:
    pass
sys.stdout.buffer.write("\n".join(values + pairs + [""]).encode("utf-8", "replace"))
' 2>/dev/null
  fi
}

# mcp_paths [field…] — every file an MCP call names, one per line. A URI is also given without
# its scheme, query and %-escapes, so file:///p/%2Eenv?x counts as /p/.env.
mcp_paths() {
  local key v
  for key in .tool_input.path .tool_input.file_path .tool_input.filename .tool_input.filePath .tool_input.uri \
             '.tool_input.paths[]' '.tool_input.files[]' '.tool_input.files[].path' "$@"; do
    while IFS= read -r v || [[ -n "$v" ]]; do
      [[ -n "$v" ]] || continue
      printf '%s\n' "$v"
      [[ "$v" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]] || continue
      v="${v#*://}"; v="${v%%[?#]*}"; v="${v//\\/\\\\}"
      printf '%b\n' "${v//%/\\x}"
    done < <(json_field "$key")
  done
}

# Every deny ends with the hand-off: the developer runs the step, outside the chat.
HANDOFF=" If this step is still needed, don't route around the block with another command or tool: give the developer the exact command to run in their own terminal (a separate window; a ! command in this chat sends its output back here), or the numbered steps in the service's web dashboard, and ask only for a non-secret result (done, an exit status, a count). Never ask them to paste a secret into the chat."

decide() {
  local reason="$2"
  [[ "$1" == deny && "$reason" != *"own terminal"* ]] && reason="$reason$HANDOFF"
  # Claude Code ignores a reply that isn't valid JSON, so a control character (a file name can
  # hold one) would turn a deny into an allow.
  reason="$(printf '%s' "$reason" | LC_ALL=C tr '\000-\037\177' ' ')"
  reason="${reason//\\/\\\\}"
  reason="${reason//\"/\\\"}"
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' "$1" "$reason"
  exit 0
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# --- Overall time limit -------------------------------------------------------
# Claude Code lets the call run when a hook passes its timeout (10 seconds, see
# security.settings.local.json). So the checks run in a second copy of this script, and this
# one denies if they haven't finished in 8, whichever of them is slow. A fixed limit on
# purpose: a project's settings can set environment variables.
GUARD_TIME_LIMIT=8

# stop_checks — kill everything this process started, all at once: bash holds a TERM back until
# its current command ends. Bash and ps only, since the tool that hangs may be any other.
stop_checks() {
  local list pid parent found=" $$ " before="" kids=()
  list="$(ps -A -o pid=,ppid= 2>/dev/null)"
  while [[ "$found" != "$before" ]]; do
    before="$found"
    while read -r pid parent; do
      [[ "$found" == *" $parent "* && "$found" != *" $pid "* ]] || continue
      found+="$pid "; kids+=("$pid")
    done <<< "$list"
  done
  [[ ${#kids[@]} -eq 0 ]] || kill -9 "${kids[@]}" 2>/dev/null
  # The commit check's copy of what would be staged (stage_preview).
  rm -rf "${TMPDIR:-/tmp}/ai-config-guard.$$".*
}

if [[ "$GUARD_MODE" == hook && -z "$GUARD_PARENT" ]]; then
  # The end mark is a character decide never prints. Without it, time ran out. stderr is
  # dropped because a leftover process holding it open would keep Claude Code waiting.
  if IFS= read -r -t "$GUARD_TIME_LIMIT" -d $'\001' _reply \
       < <(exec 2>/dev/null; printf '%s' "$input" | "$BASH" "${BASH_SOURCE[0]}" --checks "$$"; printf '\002%s\001' "$?"); then
    # The checks always exit 0. Anything else means they broke off, so nothing is known.
    if [[ "${_reply##*$'\002'}" != 0 ]]; then
      decide ask "The safety guard's checks stopped before they finished (status ${_reply##*$'\002'}), so this call was not checked. Read it yourself before approving, and run ai-config --doctor."
    fi
    printf '%s' "${_reply%$'\002'*}"
    exit 0
  fi
  exec 2>/dev/null   # bash reports the processes it kills
  # Not decide: it runs tr, which could be what hangs.
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' \
    "Blocked by ai-config safety guard: this call could not be checked in time (${GUARD_TIME_LIMIT} seconds), so it was not allowed. If it is long, split it into smaller calls, or write long text with the Write tool: each is then checked. If it is short, the computer may be busy: try once more.$HANDOFF"
  stop_checks
  exit 0
fi

# --- Deployed protected paths -----------------------------------------------
# ai-config writes the [deny] tier of projects/common/protected-paths.conf plus the
# detected stack's own file to .claude/hooks/protected-paths.conf. Absent (a legacy
# deployment, or the hook run standalone) → only the hardcoded list below applies.
PROTECTED_PATTERNS=()
for _conf in "${BASH_SOURCE[0]%/*}/protected-paths.conf" "${CLAUDE_PROJECT_DIR:-}/.claude/hooks/protected-paths.conf"; do
  [[ "$_conf" == /* || "$_conf" == */* ]] && [[ -f "$_conf" ]] || continue
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _line="${_line%$'\r'}"
    case "$_line" in ''|'#'*|'['*) continue ;; esac
    PROTECTED_PATTERNS+=("$(lower "$_line")")
  done < "$_conf"
  # The global copy also takes the project's list (a CMS stack's *.sql, say): patterns only
  # ever add protection, so reading a project's file here can't weaken anything.
  [[ "${AI_CONFIG_GUARD_SCOPE:-}" == global ]] || break
done

# --- Test fixtures the project vouches for ------------------------------------
# A test suite for credential handling needs realistic fake credentials. ai-config.conf:
#   [scan]
#   allow = test-*.sh, tests/fixtures/**
# Content scanning (reads, searches, commits) skips those project-relative globs. Path
# rules still apply, so .env or a key file can't be allowed. Editing ai-config.conf asks.
# policy_glob_ok <glob> — true when a project-relative glob is narrow enough to vouch for.
# The literal part before the first wildcard must be a whole folder ("tests/fixtures/…") or a
# file-name prefix of 4+ characters ending in - _ or . ("test-*.sh"); a glob-free path always
# passes. "*", "**", "*.php" or "t*" would reach far beyond what anyone checked: refused.
policy_glob_ok() {
  local g="$1" lit s seg_ok=1 segs
  [[ -n "$g" && "$g" != /* && "$g" != *..* ]] || return 1
  lit="${g%%[*?[]*}"
  # Every folder segment needs a letter or digit: "./**" or ".../**" must not pass as a folder.
  # (An empty literal is no prefix at all, and an empty array under set -u kills bash 3.2.)
  [[ -n "${lit%/}" ]] || return 1
  IFS=/ read -ra segs <<< "${lit%/}"
  for s in "${segs[@]}"; do [[ "$s" =~ [A-Za-z0-9] ]] || seg_ok=0; done
  [[ $seg_ok == 1 ]] || return 1
  [[ "$lit" == "$g" || "$lit" =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*/$ \
     || "$lit" =~ ^([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.]{3,}[-_.]$ ]]
}

SCAN_ALLOW=()
if [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$CLAUDE_PROJECT_DIR/ai-config.conf" ]]; then
  _sec=""
  while IFS= read -r _l || [[ -n "$_l" ]]; do
    _l="${_l%$'\r'}"; _l="${_l%%#*}"
    _l="${_l#"${_l%%[![:space:]]*}"}"; _l="${_l%"${_l##*[![:space:]]}"}"
    [[ "$_l" == '['* ]] && { _sec="$_l"; continue; }
    [[ "$_sec" == "[scan]" && "$_l" == allow*=* ]] || continue
    IFS=, read -ra _parts <<< "${_l#*=}"
    for _g in "${_parts[@]}"; do
      _g="${_g#"${_g%%[![:space:]]*}"}"; _g="${_g%"${_g##*[![:space:]]}"}"
      # The literal part before the first wildcard must be a whole folder ("tests/fixtures/…")
      # or a file-name prefix of 4+ characters ending in - _ or . ("test-*.sh"). "*", "**",
      # "*.php" or "t*" would switch the scan off far beyond a fixture folder: ignored.
      policy_glob_ok "$_g" && SCAN_ALLOW+=("$_g")
    done
  done < "$CLAUDE_PROJECT_DIR/ai-config.conf"
fi

# --- Files the developer vouches for (ai-config.allow) ------------------------
# One project-relative path or glob per line, # for comments. A listed file is treated like
# any ordinary file: the name rules below no longer block it, the content scan still does.
# Only the developer edits this file: every Claude write to it is denied (file tools, MCP,
# Bash), and the dev container mounts it read-only. Read on every call, so a saved change
# applies at once. UNLIFTABLE below stays blocked whatever is listed.
ALLOW_FILE="ai-config.allow"
PATH_ALLOW=()
if [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$CLAUDE_PROJECT_DIR/$ALLOW_FILE" && ! -L "$CLAUDE_PROJECT_DIR/$ALLOW_FILE" ]]; then
  while IFS= read -r _l || [[ -n "$_l" ]]; do
    _l="${_l%$'\r'}"; _l="${_l%%#*}"
    _l="${_l#"${_l%%[![:space:]]*}"}"; _l="${_l%"${_l##*[![:space:]]}"}"
    _l="${_l#./}"
    [[ -n "$_l" ]] || continue
    policy_glob_ok "$_l" && PATH_ALLOW+=("$(lower "$_l")")
  done < "$CLAUDE_PROJECT_DIR/$ALLOW_FILE"
fi

# glob_to_re <glob> — sets GLOB_RE to a path-aware regex: "**" crosses "/", "*" and "?" don't.
# A variable, not output: a subshell per list entry and file ran past the hook's timeout.
glob_to_re() {
  local g="$1" out="" c i=0
  while [[ $i -lt ${#g} ]]; do
    c="${g:$i:1}"
    if [[ "$c" == "*" && "${g:$((i + 1)):1}" == "*" ]]; then
      out+=".*"; i=$((i + 2))
      [[ "${g:$i:1}" == "/" ]] && { out+="/?"; i=$((i + 1)); }
      continue
    fi
    case "$c" in
      "*") out+="[^/]*" ;;
      "?") out+="[^/]" ;;
      '.'|'+'|'^'|'$'|'('|')'|'{'|'}'|'|'|'\'|'['|']') out+="\\$c" ;;
      *) out+="$c" ;;
    esac
    i=$((i + 1))
  done
  GLOB_RE="^$out\$"
}

# scan_allowed <path> — true when [scan] allow covers it (path relative to the project).
scan_allowed() {
  local rel="$1" g
  [[ ${#SCAN_ALLOW[@]} -gt 0 ]] || return 1
  rel="${rel#"${CLAUDE_PROJECT_DIR:-}"/}"
  # Normalise before matching: no "./" or "//" segments, and a ".." anywhere is refused.
  while [[ "$rel" == ./* ]]; do rel="${rel#./}"; done
  while [[ "$rel" == *//* ]]; do rel="${rel//\/\//\/}"; done
  while [[ "$rel" == */./* ]]; do rel="${rel//\/.\//\/}"; done
  [[ "$rel" == /* || "/$rel/" == */../* ]] && return 1
  for g in "${SCAN_ALLOW[@]}"; do
    glob_to_re "$g"
    [[ "$rel" =~ $GLOB_RE ]] && return 0
  done
  return 1
}

# path_allowed <lowercased path> — true when ai-config.allow lists it (relative to the project).
PATH_ALLOW_RE=() ALLOW_ROOT=""   # worked out on first use, then kept
path_allowed() {
  local rel="$1" g
  [[ ${#PATH_ALLOW[@]} -gt 0 ]] || return 1
  if [[ ${#PATH_ALLOW_RE[@]} -eq 0 ]]; then
    ALLOW_ROOT="$(lower "${CLAUDE_PROJECT_DIR:-}")"
    for g in "${PATH_ALLOW[@]}"; do glob_to_re "$g"; PATH_ALLOW_RE+=("$GLOB_RE"); done
  fi
  [[ -n "$ALLOW_ROOT" ]] && rel="${rel#"$ALLOW_ROOT"/}"
  while [[ "$rel" == ./* ]]; do rel="${rel#./}"; done
  while [[ "$rel" == *//* ]]; do rel="${rel//\/\//\/}"; done
  while [[ "$rel" == */./* ]]; do rel="${rel//\/.\//\/}"; done
  [[ "$rel" == /* || "/$rel/" == */../* ]] && return 1
  for g in "${PATH_ALLOW_RE[@]}"; do
    [[ "$rel" =~ $g ]] && return 0
  done
  return 1
}

# matches_protected <lowercased path> — true when a deployed [deny] pattern matches.
# Pattern syntax mirrors projects/common/protected-paths.conf:
#   foo/      that directory and everything under it, at any depth
#   /foo/bar  anchored to the project root
#   foo/bar   that path fragment, at any depth
#   *.sql     matched against the basename
# SC2254: $pat must glob here — these are patterns, not literals.
# shellcheck disable=SC2254
matches_protected() {
  local p="${1#./}" base="${1##*/}" pat
  for pat in ${PROTECTED_PATTERNS[@]+"${PROTECTED_PATTERNS[@]}"}; do
    case "$pat" in
      */)
        pat="${pat%/}"; pat="${pat#/}"
        case "$p" in $pat|$pat/*|*/$pat|*/$pat/*) return 0 ;; esac
        ;;
      /*)
        pat="${pat#/}"
        case "$p" in $pat) return 0 ;; esac
        ;;
      */*)
        case "$p" in $pat|*/$pat) return 0 ;; esac
        ;;
      *)
        case "$base" in $pat) return 0 ;; esac
        ;;
    esac
  done
  return 1
}

# $1 must already be lowercase.
is_secret_path() {
  local p="$1" base="${1##*/}"
  case "$base" in
    *.example|*.sample|*.template|*.dist|*.defaults|*.tpl) return 1 ;;
    process.env|*meta.env) return 1 ;;   # JS identifiers, not files
  esac
  is_unliftable_path "$p" && return 0
  # Everything below is a name that usually holds a secret, not one that always does: the
  # developer may vouch for a file in ai-config.allow, and the content scan still checks it.
  path_allowed "$p" && return 1
  case "$base" in
    # Not .crt/.cer/.csr: certificates and requests are public. A PEM private key in a .key,
    # .pem or .priv file is still caught when it's read (BEGIN … PRIVATE KEY).
    *.pem|*.key|*.priv) return 0 ;;
    wp-config.php|wp-config-local.php|wp-salt.php|config.local.php|database.yml|database.yaml) return 0 ;;
  esac
  case "$p" in
    user/config/config.php|*/user/config/config.php) return 0 ;;
  esac
  matches_protected "$p"
}

# is_unliftable_path <lowercased path> — blocked even when ai-config.allow lists it. Each is a
# secret by definition, binary the content scan can't see into, or a database dump (personal
# data no scan finds).
is_unliftable_path() {
  local p="$1" base="${1##*/}"
  case "$base" in
    .env*|*.env) return 0 ;;
    id_rsa|id_rsa.pub|id_dsa|id_ecdsa|id_ed25519|id_ed25519.pub) return 0 ;;
    # .der stays: binary DER private keys use it, and the text scan can't see inside them.
    *.p12|*.pfx|*.jks|*.keystore|*.der) return 0 ;;
    *.secret|*.secrets|*.token|*.password) return 0 ;;
    credentials.json|*-credentials.json|*service-account*.json|application_default_credentials.json) return 0 ;;
    secrets.json|secrets.yml|secrets.yaml|vault.yml|vault.yaml|auth.json) return 0 ;;
    .git-credentials|.netrc|.npmrc|.yarnrc|.pypirc|.pgpass|.my.cnf|.htpasswd) return 0 ;;
    .mysql*.cnf|.my*.cnf|mysql*-prod*.cnf|mysql*-stag*.cnf) return 0 ;;   # e.g. ~/.mysql-site-prod.cnf
  esac
  case "$p" in
    .ssh/*|*/.ssh/*|.aws/*|*/.aws/credentials|*/.aws/config|.azure/*|*/.azure/*) return 0 ;;
    .doppler/*|*/.doppler/*|.doppler|*/.doppler) return 0 ;;   # the CLI's offline copy of fetched secrets
    *.ddev/db_snapshots/*|*.ddev/import-db/*) return 0 ;;
  esac
  return 1
}

# is_allow_file <lowercased path> — ai-config.allow, which only the developer may change.
is_allow_file() { [[ "${1##*/}" == "$ALLOW_FILE" ]]; }
ALLOW_REASON="Blocked by ai-config safety guard: ai-config.allow is the developer's own list of files Claude may treat as ordinary, and only the developer edits it. Tell them the exact line to add (a project-relative path) and why the file holds no secrets; they add it in their editor, and it applies as soon as they save."

if [[ "$GUARD_MODE" == allowed-paths ]]; then
  _af="${CLAUDE_PROJECT_DIR:-}/$ALLOW_FILE"
  [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$_af" ]] || exit 0
  if [[ -L "$_af" ]]; then printf 'ignored\t%s\t%s\n' "$ALLOW_FILE" "it is a symlink; only a real file is read"; exit 0; fi
  while IFS= read -r _l || [[ -n "$_l" ]]; do
    _l="${_l%$'\r'}"; _l="${_l%%#*}"
    _l="${_l#"${_l%%[![:space:]]*}"}"; _l="${_l%"${_l##*[![:space:]]}"}"
    _l="${_l#./}"
    [[ -n "$_l" ]] || continue
    if ! policy_glob_ok "$_l"; then
      printf 'ignored\t%s\t%s\n' "$_l" "too broad, absolute or uses .. (a glob needs a folder, or a name of 4+ characters, before its first wildcard)"
    elif is_unliftable_path "$(lower "$_l")"; then
      printf 'ignored\t%s\t%s\n' "$_l" "always blocked (.env files, key stores, credential files, database snapshots)"
    else
      printf 'ok\t%s\n' "$_l"
    fi
  done < "$_af"
  exit 0
fi

# EE's <system folder>/user/config/config.php (system/, or renamed: plbmin/, lcmin/…) is a
# secret path but tracked (see git_stage_only).
_ee_sys="system"
for _ee_front in admin.php index.php; do
  [[ -n "${CLAUDE_PROJECT_DIR:-}" && -f "$CLAUDE_PROJECT_DIR/$_ee_front" ]] || continue
  _d=$(sed -n "s/^[[:space:]]*\$system_path[[:space:]]*=[[:space:]]*['\"]\.\/\([A-Za-z0-9_-]*\)\/\{0,1\}['\"].*/\1/p" "$CLAUDE_PROJECT_DIR/$_ee_front" | head -1)
  [[ -n "$_d" ]] && { _ee_sys="$_d"; break; }
done
_ee_sys_lc="$(printf '%s' "$_ee_sys" | tr '[:upper:]' '[:lower:]')"
# Only system/ or the folder this site's admin.php/index.php names: not any user/config/config.php.
TRACKED_CONFIG_RE="(^|/)(system|${_ee_sys_lc})/user/config/config\\.php\$"

SECRET_REASON="may contain secrets (Safety Guardrail #1: never read secrets). Ask the developer for the specific non-secret value you need, or use the .env.example template."
PUBLISH="Safety Guardrail #2: publishing needs the developer's explicit approval for this specific action."
PROD="Safety Guardrail #3: this may change a production or remote environment; confirm the target and get explicit approval."
DESTRUCTIVE="This is irreversible; confirm it is intended."

# High-confidence credential shapes — keep in sync with projects/common/okf/okf-check.sh.
# Vendor token shapes. Case-sensitive: the casing IS part of the signal.
SECRET_CONTENT_RE='-----BEGIN [A-Z ]*PRIVATE KEY-----|(AKIA|ASIA)[0-9A-Z]{16}|sk-(ant|proj)-[A-Za-z0-9_-]{20,}|sk_live_[0-9A-Za-z]{16,}|rk_live_[0-9A-Za-z]{16,}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,}|glpat-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}|npm_[A-Za-z0-9]{36}|dop_v1_[a-f0-9]{64}|dp\.(st|sa|pt|ct|scim|audit)(\.[a-z0-9_-]{2,35})?\.[A-Za-z0-9]{40,44}|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{8,}'

# Database and service credentials, matched case-insensitively: a connection URI with an
# inline password, a secret-ish key assigned a concrete value, or the same key quoted in a
# PHP array or JSON object ('password' => 'value', "api_key": "value"). This is what catches a
# server log whose stack trace prints the DSN.
SECRET_ASSIGN_RE='(mysql|mariadb|postgres|postgresql|mongodb\+srv|mongodb|redis|rediss|amqp|amqps|mssql|sqlserver|ftp|https?)://[^:/@[:space:]"]+:[^@[:space:]"]{3,}@|(db_password|db_pass|db_pwd|mysql_pwd|mysql_password|mysql_root_password|postgres_password|pgpassword|database_password|redis_password|mail_password|smtp_password|aws_secret_access_key|secret_access_key|api_key|api_secret|apikey|secret_key|access_token|auth_token|bearer_token|client_secret|encryption_key|app_key)[[:space:]]*[=:][[:space:]]*"?[^[:space:]",;&]{8,}|['"'"'"](password|passwd|pwd|db_password|secret|client_secret|api_?key|auth_?key|private_key|access_token|token)['"'"'"][[:space:]]*(=>|:)[[:space:]]*['"'"'"]([^'"'"'"[:space:]|:,]{6,}[0-9][^'"'"'"[:space:]|:,]*|[^'"'"'"[:space:]|:,]*[0-9][^'"'"'"[:space:]|:,]{6,})['"'"'"]'

# Lines the guard forgives. Without these the guard blocks .env.example, docs and any
# code that reads a value from the environment — and a guard nobody can live with gets
# switched off, which is worse than a narrower one that stays on.
# Deliberately NOT here: "xxxx", "todo", "fixme". A real vendor token can contain a run of
# x's (sk-ant-api03-xxxx…) and a line can say TODO next to a live key; template files are
# already skipped by extension in secret_scan, so those markers bought nothing and cost a hole.
# The last alternative is a value made only of snake_case words ending in a credential word
# (a setup README setting DB_PASSWORD to database_password); a value with a digit is never one.
SECRET_PLACEHOLDER_RE='example|sample|placeholder|dummy|changeme|change[-_]me|your[-_]|redacted|replace_|\*\*\*|\.\.\.|<[A-Za-z][A-Za-z0-9_ .-]*>|\$\{|%[A-Za-z_]+%|process\.env|import\.meta\.env|deno\.env|getenv|os\.environ|env\(|:(pass|password|passwd|pwd|secret|user|username|admin|root|test|demo|foo|bar)@|test[-_]?(key|token|secret|password)|fake[-_]?(key|token|secret)|[=:][[:space:]]*"?([a-z]+_)+(password|passwd|pwd|secret|token|key)"?[[:space:],;]*$'

# Largest file the guard will scan. Past this it denies rather than waving the file
# through unchecked — an unscanned file is an unknown file.
SCAN_MAX_BYTES="${AI_CONFIG_SCAN_MAX_BYTES:-20971520}"
# Anything but a plain number (20M, abc) would break the comparisons below and let files through.
[[ "$SCAN_MAX_BYTES" =~ ^[1-9][0-9]{0,11}$ ]] || SCAN_MAX_BYTES=20971520

# What one command may read: files named (wildcards expanded), files holding a word that needs
# the full scan (about 25ms each), and bytes in total. Past any of them it is denied, never
# partly checked. They keep the hook inside its 10-second timeout.
SCAN_MAX_NAMED=2000
SCAN_MAX_FILES=50
SCAN_MAX_TOTAL_BYTES=$((SCAN_MAX_BYTES * 5))

SCAN_TAIL="Reading it would put the credential into the transcript. Redact the file, or quote only the lines you need after checking them yourself."
SCAN_BIG_TAIL="Read a bounded, checked excerpt instead (for a log: the specific timestamp range you need)."

# Cheap first-pass alternation, matched against a lowercased line. Every pattern in
# SECRET_CONTENT_RE and SECRET_ASSIGN_RE must be reachable through one of these branches,
# or it becomes dead code — test-secret-scanning.sh has a case per class to catch that.
# One compiled regex, not a loop of index() calls: on BSD awk the loop costs 929ms on a
# 4MB log where this costs 126ms, which is awk's floor for reading the file at all.
SECRET_ANCHORS_RE='akia|asia|sk-ant-|sk-proj-|sk_live_|rk_live_|gh[pousr]_|github_pat_|glpat-|xox|aiza|sg\.|npm_|dop_v1_|dp.st.|dp.sa.|dp.pt.|dp.ct.|dp.scim.|dp.audit.|eyj|-----begin|mysql://|mariadb://|postgres|mongodb|rediss?://|amqp|mssql://|sqlserver://|ftp://|password|passwd|_pwd|secret|token|api_?key|app_key|access_key|encryption_key|auth_?key|private_key'
# Only a web address with a login in it can match, and lockfiles hold thousands without one. On
# its own line, or this file's source would itself look like such an address.
SECRET_ANCHORS_RE+='|https?://[^:/@"]+:[^@"]+@'

# secret_scan <path> — echo a finding; 0 = credential found, 1 = clean/not applicable,
# 2 = could not be scanned. Fail closed: callers deny on both 0 and 2.
#
# Two stages, because this runs on every read.
#
# Stage 1 is awk doing literal index() checks against the anchor list. It emits the
# ORIGINAL line with its real line number, so stage 2 still sees real casing. awk is used
# rather than grep because BSD grep (every macOS box, and the macOS CI runner) takes
# ~3.3s on `-F -i` with this many patterns against a 4MB log; awk does the same work in
# ~30ms. Do not "simplify" this back to grep -Fi.
#
# Stage 2 runs the precise regexes over only those candidate lines.
secret_scan() {
  local f="$1" base size head_bytes text_bytes scan_target candidates lines capped=""
  [[ -f "$f" && -r "$f" ]] || return 1
  scan_allowed "$f" && return 1
  base="$(lower "${f##*/}")"
  case "$base" in
    # Templates exist to show the shape of a secret; that is not a leak.
    *.example|*.sample|*.template|*.dist|*.defaults|*.tpl) return 1 ;;
    *.example.*|*.sample.*|*.template.*|*.dist.*) return 1 ;;
  esac
  size=$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')
  [[ "$size" =~ ^[0-9]+$ ]] || return 2
  if [[ "$size" -gt "$SCAN_MAX_BYTES" ]]; then
    printf 'is too large to scan for credentials (%s bytes)' "$size"
    return 2
  fi

  # Binary check, standing in for grep -I: a NUL in the first 4KB means not text.
  head_bytes=$(LC_ALL=C head -c 4096 -- "$f" 2>/dev/null | wc -c | tr -d '[:space:]')
  text_bytes=$(LC_ALL=C head -c 4096 -- "$f" 2>/dev/null | LC_ALL=C tr -d '\000' | wc -c | tr -d '[:space:]')
  [[ "$head_bytes" == "$text_bytes" ]] || return 1

  # The pattern reaches awk through the environment rather than -v, which avoids every
  # quoting question about a regex on a command line. awk has no "--", so a path that
  # could begin with "-" is prefixed with "./".
  case "$f" in /*|./*) scan_target="$f" ;; *) scan_target="./$f" ;; esac
  candidates="$(SECRET_ANCHORS_RE="$SECRET_ANCHORS_RE" LC_ALL=C awk '
    BEGIN { re = ENVIRON["SECRET_ANCHORS_RE"] }
    {
      if (tolower($0) !~ re) next
      if (++hits > 2000) { print "capped"; exit }
      print FNR ":" $0
    }' "$scan_target" 2>/dev/null)"
  [[ -n "$candidates" ]] || return 1
  if [[ "$candidates" == *$'\n'capped ]]; then capped=1; candidates="${candidates%$'\n'capped}"; fi

  # Stage 2, over candidate lines only. Each already carries its "NN:" prefix.
  lines=$( { LC_ALL=C grep -E -e "$SECRET_CONTENT_RE" <<< "$candidates" 2>/dev/null
             LC_ALL=C grep -iE -e "$SECRET_ASSIGN_RE" <<< "$candidates" 2>/dev/null
           } | LC_ALL=C grep -viE -e "$SECRET_PLACEHOLDER_RE" \
             | cut -d: -f1 | sort -n -u | head -5 | paste -sd, - )
  if [[ -z "$lines" && -n "$capped" ]]; then
    printf 'has more than 2000 lines that could hold a credential, too many to check'
    return 2
  fi
  [[ -n "$lines" ]] || return 1
  printf 'credential-shaped content (line %s)' "$lines"
  return 0
}

# shell_words — the words of the command on stdin, one per line, quotes and backslashes removed
# the way the shell does, so "my dir/app.log" stays one word. Each is prefixed with G when it
# holds an unquoted wildcard or brace, which the shell expands, else with L; in lowercase (g, l)
# when the command spells it differently (.e"n"v), so checks on the raw text can't have seen it.
# The word in ${x:-word} and both in ${x/old/new} are given as words of their own. Comments are skipped. A last line
# "Uopen" means the quoting couldn't be followed to the end, so the words can't be trusted.
shell_words() {
  LC_ALL=C awk '
    function flush(   k) {
      if (w != "") { k = g ? "G" : "L"; if (index(r, w) == 0) k = tolower(k); print k w }
      w = ""; r = ""; g = 0
    }
    # One escape inside $\047…\047, starting at the backslash at i; returns its last position. What
    # it stands for is added as is when printable, else as a wildcard, which matches at least it.
    function escape(i,   e, base, max, v, d, k) {
      e = substr($0, i + 1, 1); base = 0
      if (e ~ /[0-7]/) { base = 8; max = 3; k = i + 1 }
      else if (e == "x") { base = 16; max = 2; k = i + 2 }
      else if (e == "u") { base = 16; max = 4; k = i + 2 }
      else if (e == "U") { base = 16; max = 8; k = i + 2 }
      if (e == "x" && substr($0, k, 1) == "{") {   # \x{65}
        k++; while (substr($0, k, 1) ~ /[0-9A-Fa-f]/) k++
        w = w "*"; g = 1
        return substr($0, k, 1) == "}" ? k : k - 1
      }
      if (!base) {
        if (e ~ /[abeEfnrtv]/) { w = w "?"; g = 1; return i + 1 }
        if (e == "c") {
          w = w "*"; g = 1
          if (substr($0, i + 2, 1) !~ /[\\\047]/) return i + 2
          lost = 1; return i + 1   # bash and zsh end $\047\c\\\047\047 at different quotes
        }
        w = w e
        return i + 1
      }
      for (v = 0; max > 0; max--) {
        d = index("0123456789abcdef", tolower(substr($0, k, 1))) - 1
        if (substr($0, k, 1) == "" || d < 0 || d >= base) break
        v = v * base + d; k++
      }
      if (v >= 32 && v < 127) w = w sprintf("%c", v)
      else { w = w (v < 32 ? "?" : "*"); g = 1 }
      return k - 1
    }
    {
      n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1); was = i
        if (q == "$") { if (c == "\\") i = escape(i); else if (c == "\047") q = ""; else w = w c }
        else if (q == "\047") { if (c == q) q = ""; else w = w c }
        else if (c == "\\") {
          if (i == n) joined = 1
          else { i++; w = w (q == "\"" && substr($0, i, 1) !~ /["\\$`]/ ? "\\" : "") substr($0, i, 1) }
        }
        else if (c == "$" && substr($0, i + 1, 1) == "$") { w = w "$$"; i++ }   # the process id
        else if (c == "$" && substr($0, i + 1, 1) == "{") {
          open++; ends[open] = 0; i++
          if (match(substr($0, i + 1), /^[!#]?([A-Za-z0-9_]+|[-@*#?$!])(\[[^]]*\])?:?[-+=?]/)) {
            flush(); ends[open] = 1; i += RLENGTH; was = i + 1
          } else if (match(substr($0, i + 1), /^[!#]?([A-Za-z0-9_]+|[-@*#?$!])(\[[^]]*\])?\/[\/#%]?/)) {
            flush(); ends[open] = 2; i += RLENGTH; was = i + 1   # ${x/old/new}: two words
          } else w = w "${"
        }
        else if (c == "/" && open && ends[open] == 2) { flush(); ends[open] = 1; was = i + 1 }
        else if (c == "}" && open) { if (ends[open--]) { flush(); was = i + 1 } else w = w c }
        else if (q == "\"") { if (c == q) q = ""; else w = w c }
        else if (c == "$" && substr($0, i + 1, 1) == "\047") { q = "$"; i++ }
        else if (c == "$" && substr($0, i + 1, 1) == "\"") { q = "\""; i++ }
        else if (c == "\047" || c == "\"") { q = c; if (open) nested = 1 }
        # A comment starts only where a word would: not after "\ " or a joined line, or in ${…}.
        else if (c == "#" && !open && w == "" && !(i == 1 && cont) && (i == 1 || substr($0, i - 1, 1) ~ /[ \t;&|()]/)) {
          # Quotes inside ${…} are followed only roughly; zsh has no comments in *(…) or an open ((.
          if (nested || qual || arith) lost = 1
          break
        }
        else if (c ~ /[ \t;&|()<>`]/) {
          if (c == "(") qual = (i > 1 && substr($0, i - 1, 1) !~ /[ \t;&|(<>=$]/); else if (c == ")") qual = 0
          if (c == "(" && substr($0, i - 1, 1) == "(") arith = 1; else if (c == ")" && substr($0, i - 1, 1) == ")") arith = 0
          flush(); was = i + 1
        }
        else { if (c ~ /[*?{[]/) g = 1; w = w c }
        r = r substr($0, was, i - was + 1)
      }
      cont = joined; joined = 0
      if (!cont) flush()   # a line ending in a backslash carries on in the next
    }
    END { flush(); if (q != "" || open || lost) print "Uopen" }'
}

# fill_variables — of the words shell_words printed (stdin), those holding a $variable, with its
# value filled in: every value the command gives it, else the environment's. One it can't know
# (one read from input, ${x%y}) becomes *, when enough of the name is left to search by. Prints
# "Umany" when there are too many combinations to list.
fill_variables() {
  LC_ALL=C awk '
    function fill(w, round, unsure,   ref, name, pre, post, n, i, v, part, k) {
      if (many) return
      if (++steps > 2000 || round > 12) { many = 1; print "Umany"; return }
      if ( !match(w, /\$([A-Za-z_][A-Za-z0-9_]*|\{[^}]*\})/)) {
        v = w; gsub(/[^A-Za-z0-9]/, "", v)
        if (w !~ /\$/ && (!unsure || (length(v) >= 3 && w !~ /[ \t]/))) print "g" w
        return
      }
      pre = substr(w, 1, RSTART - 1); ref = substr(w, RSTART + 1, RLENGTH - 1); post = substr(w, RSTART + RLENGTH)
      name = ref; gsub(/[{}]/, "", name)
      # The caller tries a relative path under every folder the command changes to.
      if (name == "PWD") {
        fill(pre "." post, round + 1, unsure)
        if (!count[name] && !(name in partly)) return
      }
      for (i = 1; i <= count[name]; i++) {
        v = value[name, i]
        fill(pre v post, round + 1, unsure)
        if (v ~ /[ \t]/) {   # unquoted, it is split into words
          n = split(v, part, /[ \t]+/)
          for (k = 1; k <= n; k++) if (part[k] != "") fill(pre part[k] post, round + 1, unsure)
        }
      }
      if (name in ENVIRON) fill(pre ENVIRON[name] post, round + 1, unsure)
      if (name in partly || !(count[name] || name in ENVIRON)) fill(pre "*" post, round + 1, 1)
    }
    # own(v, name, base): v with $name, its own earlier value, replaced by base.
    function own(v, name, base,   out, len) {
      out = ""
      while (match(v, "[$]([{]" name "[}]|" name "([^A-Za-z0-9_]|$))")) {
        len = length(name) + (substr(v, RSTART + 1, 1) == "{" ? 3 : 1)
        out = out substr(v, 1, RSTART - 1) base
        v = substr(v, RSTART + len)
        # a=$a$a, over and over, doubles each time: give up while it is still small.
        if (length(out) > 8192) { huge = 1; return "" }
      }
      return out v
    }
    function add(name, v) { if (count[name] < 32) value[name, ++count[name]] = v; else partly[name] = 1 }
    {
      w = substr($0, 2)
      # read x, printf -v x … give a value that isn\047t in the command.
      # Options and redirections can stand between them, and the words don\047t show where the
      # command ends, so the next few names all count.
      if (target && w ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { partly[w] = 1; target-- }
      if (w ~ /^(read|mapfile|readarray|getopts)$/) target = 9
      if (w == "-v") target = 1
      # for x in a b; do: a and b are its values.
      if (loop == 3) { if (w == "do") loop = 0; else if (count[var] < 32) value[var, ++count[var]] = w; else partly[var] = 1 }
      if (loop == 2) { if (w == "in") loop = 3; else { partly[var] = 1; loop = 0 } }
      if (loop == 1) { var = w; loop = 2 }
      if (loop == 0 && (w == "for" || w == "select")) loop = 1
      if (match(w, /^[A-Za-z_][A-Za-z0-9_]*\+?=/)) {
        name = substr(w, 1, RLENGTH - 1)
        if (sub(/\+$/, "", name)) partly[name] = 1
        else {
          v = substr(w, RLENGTH + 1)
          # PATH=$PATH:x: its earlier values here, else the environment\047s.
          if (own(v, name, "") == v) add(name, v)
          else {
            seen = count[name]
            for (k = 1; k <= seen; k++) add(name, own(v, name, value[name, k]))
            # A loop, a function or a subshell can run it again, or before the others.
            if (name in ENVIRON) add(name, own(v, name, ENVIRON[name]))
            if (own(v, name, "*") != "*") add(name, own(v, name, "*"))
          }
        }
      }
      else if (w ~ /\$[A-Za-z_{]/) word[++words] = w
    }
    END {
      if (huge) { print "Umany"; exit }
      for (j = 1; j <= words; j++) fill(word[j], 0, 0)
    }' || echo Umany   # awk failed: nothing it printed can be relied on
}

# drop_heredocs — the command on stdin without its heredoc bodies, whose wildcards the shell
# never expands. It follows quotes, $(…), `…`, ${…} and $((…)) to tell a heredoc from a << in a
# string, a comment or arithmetic. An unquoted heredoc that runs $(…) or backticks keeps its
# body. When a heredoc can't be placed for certain, everything is kept and the status is 3.
drop_heredocs() {
  LC_ALL=C awk '
    # ctx[sp]: C code, P (…) or $(…), B backticks, V ${…}, W ${…} in double quotes,
    # R ((…)), D double quotes, S single quotes, A $\047…\047
    function push(t) { ctx[++sp] = t }
    function code(t) { return t == "C" || t == "P" || t == "B" }
    # heredoc(s, i): reads the << at i; returns the position of its last character.
    function heredoc(s, i,   c, d, q) {
      i += 2; q = 0; d = ""
      dash[np + 1] = 0
      if (substr(s, i, 1) == "-") { dash[np + 1] = 1; i++ }
      while (substr(s, i, 1) ~ /[ \t]/) i++
      for (; (c = substr(s, i, 1)) != ""; i++) {
        if (c == "\047" || c == "\"") {
          q = 1
          for (i++; substr(s, i, 1) != c; i++) { if (i > length(s)) { lost = 1; return i }; d = d substr(s, i, 1) }
        }
        else if (c == "\\") { q = 1; i++; d = d substr(s, i, 1) }
        else if (c ~ /[ \t;&|<>()]/) break
        else { if (c == "$" || c == "`") lost = 1; d = d c }
      }
      # Shells differ on escapes in a quoted end word, so only plain ones are followed.
      if (d !~ /^[A-Za-z0-9_.-]+$/) lost = 1
      np++; tag[np] = d; quoted[np] = q; at[np] = sp; seen++
      return i - 1
    }
    { line[NR] = $0 }
    END {
      sp = 0; push("C")
      for (ln = 1; ln <= NR; ln++) {
        s = line[ln]; n = length(s); out[++no] = s
        for (i = 1; i <= n; i++) {
          c = substr(s, i, 1); two = substr(s, i, 2); t = ctx[sp]
          if (t == "S") { if (c == "\047") sp--; continue }
          if (c == "\\") { if (t == "A" && substr(s, i + 1, 2) ~ /^c[\\\047]/) odd = 1; i++; continue }
          if (t == "A") { if (c == "\047") sp--; continue }
          if (c == "`") {
            if (t == "B") sp--
            else { for (k = sp; k > 0; k--) if (ctx[k] == "B") lost = 1; push("B") }
            continue
          }
          if (c == "\"") { if (t == "D") sp--; else push("D"); continue }
          if (two == "$(") { if (substr(s, i, 3) == "$((") { push("R"); depth[sp] = 2; i += 2 } else { push("P"); i++ }; continue }
          if (two == "$[") { odd = 1; continue }
          if (two == "${") { push(t == "D" || t == "W" ? "W" : "V"); i++; continue }
          if (t == "D") continue
          if (c == "}" && (t == "V" || t == "W")) { sp--; continue }
          if (t == "W") continue
          if (two == "$\047") { push("A"); i++; continue }
          if (c == "\047") { push("S"); continue }
          if (t == "V") continue
          if (t == "R") {
            # Two subshells, ((a) | (b)), look like arithmetic up to here.
            if (two == "<<") lost = 1
            if (c == "(") depth[sp]++
            else if (c == ")") {
              if (depth[sp] == 2 && substr(s, i + 1, 1) != ")") lost = 1
              if (--depth[sp] == 0) sp--
            }
            continue
          }
          if (two == "((") { push("R"); depth[sp] = 2; i++; continue }
          if (c == "(") { push("P"); if (i > 1 && substr(s, i - 1, 1) !~ /[ \t;&|(<>=]/) qual = 1; continue }
          if (c == ")") { qual = 0; if (t == "P") sp--; continue }
          if (c == "#" && !(i == 1 && joined) && (i == 1 || substr(s, i - 1, 1) ~ /[ \t;&|()]/)) {
            if (t == "B") lost = 1
            if (qual) odd = 1   # zsh: no comment inside *(…)
            break
          }
          if (two == "<<") { if (substr(s, i, 3) == "<<<") i += 2; else i = heredoc(s, i) }
        }
        joined = (i > n + 1)   # the line ended in a backslash
        if (!np) continue
        if (!code(ctx[sp]) || joined) { lost = 1; break }
        for (k = 1; k <= np; k++) if (at[k] != sp) lost = 1   # its line opens or closes something
        if (lost) break
        for (k = 1; k <= np && !lost; k++) {
          live = 0
          for (j = ln + 1; j <= NR; j++) {
            b = line[j]
            if (dash[k]) sub(/^\t+/, "", b)
            if (b == tag[k]) break
            if (!quoted[k] && b ~ /\$[({[]|`/) live = 1
            if (!quoted[k] && b ~ /\\$/) lost = 1   # joined with the next line, which may be the end word
          }
          if (j > NR) { lost = 1; break }
          if (live) for (m = ln + 1; m < j; m++) out[++no] = line[m]
          ln = j
        }
        np = 0
        if (lost) break
      }
      all = ""
      for (j = 1; j <= NR; j++) all = all line[j] "\n"
      # A ")" in a case pattern, or $[…], would end a $(…) early here.
      if (seen && (sp != 1 || odd || (all ~ /(^|[^A-Za-z0-9_])case[ \t]/ && all ~ /\(/))) lost = 1
      if (all !~ /<</) lost = 0   # no heredoc, so nothing to be unsure about
      if (lost) { printf "%s", all; exit 3 }
      for (j = 1; j <= no; j++) print out[j]
    }'
}

# expand_braces <word> — {a,b} as the shell expands it. A {1..9} range becomes *, which
# matches at least as much. Gives up (status 1) past 256 words.
expand_braces() {
  local todo=("$1") w alt pre post list made=0
  local range='^(.*)\{[A-Za-z0-9-]+\.\.[A-Za-z0-9.-]+\}(.*)$' group='^(.*)\{([^{}]*,[^{}]*)\}(.*)$'
  while [[ ${#todo[@]} -gt 0 ]]; do
    w="${todo[${#todo[@]}-1]}"
    unset "todo[${#todo[@]}-1]"
    if [[ "$w" =~ $range ]]; then
      todo+=("${BASH_REMATCH[1]}*${BASH_REMATCH[2]}")
    elif [[ "$w" =~ $group ]]; then
      pre="${BASH_REMATCH[1]}" list="${BASH_REMATCH[2]}," post="${BASH_REMATCH[3]}"
      while [[ -n "$list" ]]; do
        alt="${list%%,*}" list="${list#*,}"
        todo+=("$pre$alt$post")
      done
    else
      printf '%s\n' "$w"
    fi
    made=$((made + 1))
    [[ $made -le 256 && ${#todo[@]} -le 256 ]] || return 1
  done
}

# expand_glob <word> — the paths a wildcard reaches. zsh follows ** into subfolders and bash
# reads it as one *, which also goes through a linked folder, so both readings are listed.
# Prints "//pid N" for each search it runs, so the caller can stop it, and "//end" once every
# path is out.
expand_glob() {
  local w="$1" base pat rest depth follow=-P
  _glob_step compgen -G "$w"
  if [[ "$w" == *'**'* ]]; then
    base="${w%%[*?[]*}"
    case "$base" in */*) base="${base%/*}/" ;; *) base="./"; w="./$w" ;; esac
    pat="${w//\*\*\//*}"
    [[ "$w" != *'***'* ]] || follow=-L   # zsh: *** also follows links
    _glob_step find "$follow" "$base" \( -type f -o -type l \) -path "$pat"
    # A link named after the ** (**/link/*.txt) is followed only as deep as the pattern goes:
    # following every link takes too long in a node_modules full of them. With another ** after
    # it there is no such depth, and the caller's time limit applies.
    rest="${w#*\*\*/}" depth=99
    [[ "$rest" == *'**'* ]] || { depth="${rest//[^\/]/}"; depth="${#depth}"; }
    [[ "$rest" != */* || "$follow" == -L ]] || _glob_step _glob_links "$base" "$pat" "$depth"
  fi
  printf '//end\n'
}
_glob_step() {
  "$@" 2>/dev/null &
  printf '//pid %s\n' "$!"
  wait "$!"
}
_glob_links() {
  local d
  find "$1" -type l 2>/dev/null | while IFS= read -r d; do
    [[ -d "$d" ]] && find -H "$d" -maxdepth "$3" \( -type f -o -type l \) -path "$2" 2>/dev/null
  done
}

# content_secret_hits — count credential-shaped lines in text on stdin.
content_secret_hits() {
  local text
  text="$(cat)"
  { LC_ALL=C grep -E -e "$SECRET_CONTENT_RE" <<< "$text" 2>/dev/null
    LC_ALL=C grep -iE -e "$SECRET_ASSIGN_RE" <<< "$text" 2>/dev/null
  } | LC_ALL=C grep -vcE -e "$SECRET_PLACEHOLDER_RE"
}

# secret_value_hits — the same count, with the placeholder test on the matched value only, so
# the word "example" elsewhere on the line or in the text doesn't excuse a real credential.
secret_value_hits() {
  local text
  text="$(cat)"
  { LC_ALL=C grep -oE -e "$SECRET_CONTENT_RE" <<< "$text" 2>/dev/null
    LC_ALL=C grep -oiE -e "$SECRET_ASSIGN_RE" <<< "$text" 2>/dev/null
  } | LC_ALL=C grep -vcE -e "$SECRET_PLACEHOLDER_RE"
}

# --- Recursive searches -----------------------------------------------------
# A path rule blocks `grep x .env`, but `grep -r DB_PASSWORD .` opens .env without naming
# it. These find the secret files a search would open and check whether the search pattern
# actually matches a line in one: only then is it denied, so everyday searches never prompt.

# secret_files_under <dir|file> — secret files a recursive search would open (max 50).
secret_files_under() {
  local root="$1" f rel
  if [[ -f "$root" ]]; then
    is_secret_path "$(lower "$root")" && printf '%s\n' "$root"
    return 0
  fi
  [[ -d "$root" ]] || return 0
  find "$root" -maxdepth 8 \( -type d \( -name node_modules -o -name vendor -o -name .git \
      -o -name dist -o -name build -o -name .next -o -name .nuxt -o -name .cache -o -name .npm \
      -o -name Library -o -name .Trash -o -name bower_components -o -name .venv -o -name __pycache__ \) -prune \) \
    -o -type f \( -name '.env*' -o -name '*.env' -o -name '*.pem' -o -name '*.key' -o -name 'id_[rde]*' \
      -o -name '*.p12' -o -name '*.pfx' -o -name '*credentials*' -o -name 'secrets.*' -o -name 'auth.json' \
      -o -name 'wp-config*.php' -o -name 'wp-salt.php' -o -name '.npmrc' -o -name '.netrc' -o -name '.pgpass' \
      -o -name '.my*.cnf' -o -name '.mysql*.cnf' -o -name '*.sql' -o -name 'database.y*ml' -o -name 'config.php' \
      -o -name '*.secret*' -o -name '*.token' -o -name '.git-credentials' -o -name '.htpasswd' -o -name 'vault.y*ml' \) \
    -print 2>/dev/null | while IFS= read -r f; do
      rel="${f#"$root"/}"
      is_secret_path "$(lower "$rel")" && printf '%s\n' "$f"
    done | head -51
  # Filtered first, capped after: decoy names can't push a real secret past the cap. A 51st
  # secret file means "too many to check" — search_leak fails closed on it.
  return 0
}

# glob_hit <basename> <glob> — the glob as rg/grep apply it to a file name; {a,b} expanded.
# shellcheck disable=SC2254
glob_hit() {
  local base="$1" g="${2#!}" pre alts post alt
  g="${g##*/}"
  if [[ "$g" =~ ^([^{]*)\{([^}]*)\}(.*)$ ]]; then
    pre="${BASH_REMATCH[1]}" alts="${BASH_REMATCH[2]}" post="${BASH_REMATCH[3]}"
    local IFS=,
    for alt in $alts; do
      case "$base" in $pre$alt$post) return 0 ;; esac
    done
    return 1
  fi
  case "$base" in $g) return 0 ;; esac
  return 1
}

# search_leak <patterns> <fixed> <icase> <includes> <excludes> <hidden> <noignore> <root>...
# Lists are \x1f-separated. Prints the first secret file whose lines the search would return.
# An empty pattern list (e.g. grep -f) counts as matching when the file holds a credential.
# SEARCH_ENGINE=rg (ripgrep, the Grep tool, ag, ack) tests the pattern with rg itself, so a
# regex dialect difference (\d, \w, lookarounds) can't make a match look like a miss. Without
# rg, a pattern with a backslash counts as matching (fail closed).
search_leak() {
  local pats="$1" fixed="$2" icase="$3" incs="$4" excs="$5" hidden="$6" noignore="$7" root f base g ok rc
  shift 7
  local -a gargs=() rargs=(-q --no-config -uuu)
  local npats=0 engine="${SEARCH_ENGINE:-grep}"
  if [[ "$fixed" == 1 ]]; then gargs+=(-F); rargs+=(-F); else gargs+=(-E); fi
  [[ "$icase" == 1 ]] && { gargs+=(-i); rargs+=(-i); }
  while IFS= read -r -d $'\x1f' g; do
    [[ -n "$g" ]] && { gargs+=(-e "$g"); rargs+=(-e "$g"); npats=$((npats + 1)); }
  done <<< "$pats"$'\x1f'
  if [[ "$engine" == rg ]] && ! command -v rg >/dev/null 2>&1; then
    [[ "$pats" == *\\* ]] && npats=0   # rg syntax grep may read differently: fail closed below
    engine="grep"
  fi
  local nfiles rel_dir comp
  for root in "$@"; do
    nfiles=0
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      nfiles=$((nfiles + 1))
      if [[ $nfiles -gt 50 ]]; then printf '%s' "${root}/ (more than 50 secret files)"; return 0; fi
      base="${f##*/}"
      if [[ "$hidden" == 0 && "$base" == .* ]]; then continue; fi
      if [[ "$noignore" == 0 ]] && git -C "$(dirname "$f")" check-ignore -q "$f" 2>/dev/null; then continue; fi
      if [[ -n "$incs" ]]; then
        ok=0
        while IFS= read -r -d $'\x1f' g; do glob_hit "$base" "$g" && ok=1; done <<< "$incs"$'\x1f'
        [[ $ok == 1 ]] || continue
      fi
      ok=1
      # Excludes match the file name, or a folder BELOW the search root (as grep's
      # --exclude-dir and rg's globs do), never a folder above it in the absolute path.
      rel_dir="${f#"$root"/}"; rel_dir="${rel_dir%/*}"; [[ "$rel_dir" == "${f#"$root"/}" ]] && rel_dir=""
      while IFS= read -r -d $'\x1f' g; do
        [[ -n "$g" ]] || continue
        glob_hit "$base" "$g" && ok=0
      done <<< "$excs"$'\x1f'
      # Folder excludes (--exclude-dir, rg's negated globs) match folders below the root only.
      while IFS= read -r -d $'\x1f' g; do
        [[ -n "$g" && -n "$rel_dir" && "${g%/}" != */* ]] || continue
        local IFS=/
        for comp in $rel_dir; do glob_hit "$comp" "${g%/}" && ok=0; done
        unset IFS
      done <<< "${EXCLUDE_DIRS:-}"$'\x1f'
      [[ $ok == 1 ]] || continue
      if [[ $npats -gt 0 && "$engine" == rg ]]; then
        LC_ALL=C rg "${rargs[@]}" -- "$f" >/dev/null 2>&1; rc=$?
      elif [[ $npats -gt 0 ]]; then
        LC_ALL=C grep -q "${gargs[@]}" -- "$f" 2>/dev/null; rc=$?
      else
        rc=2
      fi
      if [[ $rc == 0 ]]; then printf '%s' "$f"; return 0; fi
      if [[ $rc == 2 ]]; then
        secret_scan "$f" >/dev/null; case $? in 0|2) printf '%s' "$f"; return 0 ;; esac
      fi
    done < <(secret_files_under "$root")
  done
  return 1
}

SEARCH_TAIL="Search a narrower path, or exclude secret files (grep -r --exclude='.env*' …, rg -g '!.env*' …)."

# --- Commits ------------------------------------------------------------------
# staged_leaks <dir> <all> — what a commit would put into the repository's history: a staged
# secret file, or an added line with a credential. With all=1 (git commit -a) unstaged
# changes to tracked files count too. Prints "file<TAB>path" or "content<TAB>path:line", or
# "gitleaks<TAB>path (rule)" for a finding only gitleaks makes, or "big<TAB>" when the diff is
# too large to check. Never prints the value.
staged_leaks() {
  local dir="$1" all="$2" names f lf hit out big=""
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || return 1
  names="$(git -C "$dir" diff --cached --name-only --diff-filter=ACMR 2>/dev/null
           [[ "$all" == 1 ]] && git -C "$dir" diff --name-only --diff-filter=ACMR 2>/dev/null)"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    lf="$(lower "$f")"
    [[ "$lf" =~ $TRACKED_CONFIG_RE ]] && continue
    if is_secret_path "$lf"; then printf 'file\t%s' "$f"; return 0; fi
  done <<< "$names"
  hit="$( { git -C "$dir" diff --cached -U0 --no-color --no-ext-diff --diff-filter=ACMR 2>/dev/null
            [[ "$all" == 1 ]] && git -C "$dir" diff -U0 --no-color --no-ext-diff --diff-filter=ACMR 2>/dev/null
          } | SECRET_ANCHORS_RE="$SECRET_ANCHORS_RE" TRACKED_RE="$TRACKED_CONFIG_RE" LC_ALL=C awk '
      BEGIN { re = ENVIRON["SECRET_ANCHORS_RE"]; tracked_re = ENVIRON["TRACKED_RE"] }
      { bytes += length($0) + 1; if (bytes > 8000000) { print "too big"; exit } }
      # Templates and the tracked EE config are skipped here, in one pass: a shell loop per
      # added line costs a process per line and takes minutes on a large first commit.
      /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); lf = tolower(f)
                    skip = (lf ~ /\.(example|sample|template|dist|defaults|tpl)(\.[^\/]*)?$/ || lf ~ tracked_re)
                    next }
      /^@@/ { split($3, a, ","); n = substr(a[1], 2) - 1; next }
      /^\+/ { n++; if (!skip && tolower($0) ~ re) print f ":" n ":" substr($0, 2) }')"
  [[ "$hit" == "too big" || "$hit" == *$'\n'"too big" ]] && big=1
  # Both patterns over the same added lines (a here-string each: one stdin can't feed two greps).
  hit="$( { LC_ALL=C grep -E -e "$SECRET_CONTENT_RE" <<< "$hit"; LC_ALL=C grep -iE -e "$SECRET_ASSIGN_RE" <<< "$hit"; } 2>/dev/null \
    | head -501)"
  # More candidate lines than can be checked one by one: fail closed rather than truncate.
  if [[ $(grep -c . <<< "$hit") -gt 500 ]]; then
    printf 'content\t%s' "the staged changes (more than 500 credential-shaped lines; commit in smaller parts)"
    return 0
  fi
  # A hit in a [scan] allow fixture isn't waved through at commit time, where the content
  # reaches git history: it asks. Any other hit denies. The placeholder test looks at the
  # line's CONTENT only: a path like examples/ or sample.txt must not excuse a real secret.
  local _h _line _fixture=""
  while IFS= read -r _line; do
    [[ -n "$_line" ]] || continue
    LC_ALL=C grep -qiE -e "$SECRET_PLACEHOLDER_RE" <<< "${_line#*:*:}" && continue
    _h="$(cut -d: -f1,2 <<< "$_line")"
    if scan_allowed "${_h%%:*}"; then [[ -n "$_fixture" ]] || _fixture="$_h"
    else printf 'content\t%s' "$_h"; return 0; fi
  done <<< "$hit"
  if [[ -n "$big" ]]; then printf 'big\t'; return 0; fi
  if [[ -n "$_fixture" ]]; then printf 'fixture\t%s' "$_fixture"; return 0; fi
  if command -v gitleaks >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    out="$(cd "$dir" && { gitleaks git --staged --pre-commit --no-banner --redact --exit-code 0 -f json -r - . 2>/dev/null
                          [[ "$all" == 1 ]] && gitleaks git --pre-commit --no-banner --redact --exit-code 0 -f json -r - . 2>/dev/null; } \
           | jq -rs 'add // [] | .[0] // empty | "\(.File):\(.StartLine) (\(.RuleID))"' 2>/dev/null)"
    if [[ -n "$out" ]]; then printf 'gitleaks\t%s' "$out"; return 0; fi
  fi
  return 1
}

# commit_verdict <dir> <all> — deny for our own patterns, ask for gitleaks-only findings.
commit_verdict() {
  local r kind what
  r="$(staged_leaks "$1" "$2")" || return 0
  kind="${r%%$'\t'*}" what="${r#*$'\t'}"
  case "$kind" in
    file) COMMIT_DECISION=deny
          COMMIT_REASON="Blocked by ai-config safety guard: the commit would add '${what}', a secret file, to the repository's history (and to GitHub on the next push). Unstage it with: git rm --cached '${what}' (the file stays on disk), and make sure .gitignore covers it." ;;
    content) COMMIT_DECISION=deny
          COMMIT_REASON="Blocked by ai-config safety guard: the commit adds credential-shaped content at ${what}. Move the value to the untracked .env and read it from the environment, then re-stage. Once a secret is in git history (and pushed), it has to be rotated." ;;
    big) COMMIT_DECISION=deny
          COMMIT_REASON="Blocked by ai-config safety guard: the commit's changes are over 8 MB, too much to check for credentials. Commit in smaller parts: each is then checked." ;;
    fixture) COMMIT_DECISION=ask
          COMMIT_REASON="The commit adds credential-shaped content at ${what}, in a file ai-config.conf [scan] lists as a test fixture. Confirm it is a fake value before committing." ;;
    gitleaks) COMMIT_DECISION=ask
          COMMIT_REASON="gitleaks flags a possible secret in the staged changes at ${what}. Check that line before committing; approve only if it is a false positive (mark it with a gitleaks:allow comment to silence it)." ;;
  esac
  return 0
}

# stage_preview <dir> <add records> — stage what the records name (guard_awk commit) into a
# throwaway index and object folder, with git itself, so the commit check sees exactly what the
# command is about to add. The repository isn't touched. Sets PREVIEW to that folder and
# PREVIEW_OBJS to the repository's own objects; returns 1
# when that takes over about 4 seconds: a hook that times out lets the command run.
stage_preview() {
  local dir="$1" top idx pid i
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
  idx="$(git -C "$dir" rev-parse --git-path index)"; [[ "$idx" == /* ]] || idx="$dir/$idx"
  PREVIEW_OBJS="$(git -C "$dir" rev-parse --git-path objects)"; [[ "$PREVIEW_OBJS" == /* ]] || PREVIEW_OBJS="$dir/$PREVIEW_OBJS"
  PREVIEW_OBJS="$(cd "$PREVIEW_OBJS" 2>/dev/null && pwd)" || return 1
  # Named after the hook run, which removes it if time runs out (stop_checks).
  PREVIEW="$(mktemp -d "${TMPDIR:-/tmp}/ai-config-guard.${GUARD_PARENT:-$$}.XXXXXX")" || return 1
  mkdir "$PREVIEW/objects" || return 1
  if [[ -f "$idx" ]]; then cp "$idx" "$PREVIEW/index" || return 1; fi
  (
    child=""
    trap '[[ -n "$child" ]] && kill "$child" 2>/dev/null; exit 1' TERM
    export GIT_INDEX_FILE="$PREVIEW/index" GIT_OBJECT_DIRECTORY="$PREVIEW/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$PREVIEW_OBJS"
    stage() { git -c core.fsmonitor=false -c core.splitIndex=false -C "$@" & child=$!; wait "$child"; }
    while IFS=$'\037' read -r -a rec; do
      [[ "${rec[0]:-}" == add && "$(git -C "${rec[1]}" rev-parse --show-toplevel)" == "$top" ]] || continue
      read -r -a flags <<< "${rec[2]:-}"
      paths=("${rec[@]:3}")
      stage "${rec[1]}" add ${flags[@]+"${flags[@]}"} -- ${paths[@]+"${paths[@]}"} && continue
      # One path git refuses (missing, ignored) must not hide the others.
      for p in ${paths[@]+"${paths[@]}"}; do stage "${rec[1]}" add ${flags[@]+"${flags[@]}"} -- "$p"; done
    done <<< "$2"
  ) >/dev/null 2>&1 &
  pid=$!
  for ((i = 0; i < 80; i++)); do
    kill -0 "$pid" 2>/dev/null || { wait "$pid" 2>/dev/null; return 0; }
    sleep 0.05
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 1
}

# commit_check <dir> <all> <add records> — commit_verdict, with anything the same command stages.
commit_check() {
  local slow=""
  PREVIEW=""
  if [[ -z "$3" ]]; then commit_verdict "$1" "$2"; return 0; fi
  stage_preview "$1" "$3" || slow=1
  if [[ -n "$slow" ]]; then
    COMMIT_DECISION=deny
    COMMIT_REASON="Blocked by ai-config safety guard: this command stages and commits at once, and what it would add couldn't be checked for credentials in time. Stage the files in a separate call, then commit."
  elif [[ -n "$PREVIEW" ]]; then
    export GIT_INDEX_FILE="$PREVIEW/index" GIT_OBJECT_DIRECTORY="$PREVIEW/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$PREVIEW_OBJS"
    commit_verdict "$1" "$2"
    unset GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    [[ -z "$COMMIT_DECISION" ]] || COMMIT_REASON+=" This command stages and commits at once, so nothing was staged yet: leave that file out, or stage in a separate call and check it before committing."
  fi
  [[ -z "$PREVIEW" ]] || rm -rf "$PREVIEW"
}

if [[ "$GUARD_MODE" == pre-commit ]]; then
  COMMIT_DECISION=""
  commit_verdict "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" 0
  if [[ "$COMMIT_DECISION" == deny ]]; then
    printf 'ai-config pre-commit: %s\n' "$COMMIT_REASON" >&2
    exit 1
  elif [[ "$COMMIT_DECISION" == ask ]]; then
    printf 'ai-config pre-commit: %s\nCommit again with --no-verify only if you have checked it.\n' "$COMMIT_REASON" >&2
    exit 1
  fi
  exit 0
fi

# Without jq or python3 nothing can be read and every call defers. The shared policy allows
# ssh because this hook inspects it, so an ssh command must not pass unread.
if ! command -v jq >/dev/null 2>&1 && ! command -v python3 >/dev/null 2>&1; then
  case "$input" in
    *'"Bash"'*ssh*) decide ask "The ai-config safety guard cannot inspect this remote command: neither jq nor python3 is on PATH. ${PROD:-Confirm the target before approving.}" ;;
  esac
fi

tool="$(json_field .tool_name)"

# ---------------------------------------------------------------------------
# MCP tools: mcp__<server>__<tool>  (plugins: mcp__plugin_<plugin>_<server>__<tool>)
# ---------------------------------------------------------------------------
# The tool part is split into words (snake_case, kebab-case, camelCase) and
# matched against action verbs. A read-led name (get_pull_request,
# list_agent_run_projects) asks only for a MCP_STRONG verb or a joined action
# (get_or_create, list_and_delete): pull/run/release/purchase are nouns there.
MCP_ASK='push|merge|pull|fork|commit|release|publish|unpublish|deploy|promote|rollback|redeploy|delete|remove|drop|truncate|destroy|trash|purge|erase|send|post|reply|comment|share|invite|schedule|submit|buy|purchase|pay|execute|run|invoke|trigger|write|create|update|edit|modify|upload|insert|upsert|put|patch|replace|overwrite|save|move|rename|set|add|enable|disable|pause|unpause|cancel|close|reopen|archive|restore|reset|restart|revoke|grant|approve|assign|transfer|install|uninstall|provision|rotate|change|import|sync|apply'
MCP_STRONG='delete|remove|drop|truncate|destroy|trash|purge|erase|create|write|upload|insert|upsert|overwrite|rename'
MCP_READ='get|list|search|read|fetch|find|describe|inspect|check|resolve|view|show|count|lookup|retrieve|discover|download|query|whoami|help|status'
# Lowercased SQL. `replace` only as REPLACE INTO, so SELECT replace(col, …) passes.
SQL_WRITE='(^|[^a-z0-9_])(insert|update|delete|drop|alter|truncate|create|grant|revoke|merge|replace[[:space:]]+into)([^a-z0-9_]|$)'
# A free-text `query` field (e.g. context7 query-docs) counts as SQL only if it reads like a statement.
SQL_SHAPE='^[[:space:]]*\(?[[:space:]]*(select|with|insert|update|delete|drop|alter|truncate|create|grant|revoke|replace|merge|pragma|explain|begin)([[:space:]].*)?[^a-z0-9_](from|into|table|set|values|where|index|view|database|schema|returning)([^a-z0-9_]|$)'

case "$tool" in
  mcp__*)
    mcp_rest="${tool#mcp__}"
    mcp_name="${mcp_rest##*__}"
    while [[ "$mcp_name" =~ [[:lower:][:digit:]][[:upper:]] ]]; do   # createCollection → create_Collection
      hump="${BASH_REMATCH[0]}"
      mcp_name="${mcp_name/$hump/${hump:0:1}_${hump:1}}"
    done
    mcp_lower="$(lower "${mcp_rest%__*}__${mcp_name}")"
    mcp_server="${mcp_lower%__*}"
    case "$mcp_server" in
      *playwright*|*chrome*|*devtools*|*browser*) exit 0 ;;   # local browser automation
    esac
    mcp_words="${mcp_lower##*__}"
    mcp_words=" ${mcp_words//[_-]/ } "

    read_led=""
    lead_re='^ +([^ ]+) +([^ ]*)'
    if [[ "$mcp_words" =~ $lead_re ]]; then
      w1="${BASH_REMATCH[1]}"
      w2="${BASH_REMATCH[2]}"
      # Allow one vendor-prefix word that repeats the server name (slack_read_channel).
      if [[ "$w1" =~ ^($MCP_READ)$ ]] || [[ "$mcp_server" == *"$w1"* && "$w2" =~ ^($MCP_READ)$ ]]; then
        read_led=1
      fi
    fi
    if [[ -n "$read_led" ]]; then
      ask_re=" ($MCP_STRONG) | (and|or) ($MCP_ASK) "
    else
      ask_re=" ($MCP_ASK) "
    fi
    # Only a read-led tool may touch ai-config.allow (a filesystem server's write_file, an edit,
    # a move or a GitHub push of it would change the developer's own list).
    if [[ -z "$read_led" ]]; then
      while IFS= read -r val; do
        is_allow_file "$(lower "$val")" && decide deny "$ALLOW_REASON"
      done < <(mcp_paths .tool_input.destination .tool_input.source)
    fi
    if [[ "$mcp_words" =~ $ask_re ]]; then
      verb="${BASH_REMATCH[1]}${BASH_REMATCH[3]:-}"
      case "$verb" in
        push|merge|pull|fork|commit|release|publish|unpublish) why="$PUBLISH" ;;
        delete|remove|drop|truncate|destroy|trash|purge|erase) why="$DESTRUCTIVE $PROD" ;;
        *) why="$PROD" ;;
      esac
      # Content sent out (a file pushed to GitHub, a message, a Worker script) is checked
      # for credentials first: a secret in it is not a judgement call.
      if [[ "$(json_strings | secret_value_hits)" != 0 ]]; then
        decide deny "Blocked by ai-config safety guard: the content MCP tool ${tool} would send contains credential-shaped text (private key, API token or password). Remove it and reference an environment variable or the service's secret store instead."
      fi
      decide ask "MCP tool ${tool} performs an outward or destructive action (${verb}) — ${why}"
    fi
    # A read-led tool naming a secret file (get_file_contents path=.env) returns its contents.
    while IFS= read -r val; do
      if is_secret_path "$(lower "$val")"; then
        decide deny "Blocked by ai-config safety guard: MCP tool ${tool} would return '${val##*/}', which $SECRET_REASON"
      fi
    done < <(mcp_paths)

    sql_re=' (query|execute|sql) '
    if [[ "$mcp_words" =~ $sql_re ]]; then
      sql="$(json_field .tool_input.sql)"
      if [[ -n "$sql" ]]; then
        sql="$(lower "$sql")"
      else
        sql="$(lower "$(json_field .tool_input.query)")"
        [[ "$sql" =~ $SQL_SHAPE ]] || exit 0
      fi
      if [[ "$sql" =~ $SQL_WRITE ]]; then
        decide ask "MCP tool ${tool} runs SQL that writes data or changes the schema — ${PROD}"
      fi
    fi
    exit 0
    ;;
esac

# ---------------------------------------------------------------------------
# File tools
# ---------------------------------------------------------------------------
case "$tool" in
  Read|Edit|MultiEdit|Write|NotebookEdit|Grep)
    target=""
    for key in .tool_input.file_path .tool_input.notebook_path .tool_input.path .tool_input.glob; do
      val="$(json_field "$key")"
      [[ -n "$val" ]] || continue
      [[ -n "$target" ]] || target="$val"
      lval="$(lower "$val")"
      if [[ "$tool" != "Read" && "$tool" != "Grep" ]] && is_allow_file "$lval"; then
        decide deny "$ALLOW_REASON"
      fi
      if is_secret_path "$lval"; then
        decide deny "Blocked by ai-config safety guard: '${val##*/}' $SECRET_REASON"
      fi
      if [[ "$tool" != "Read" && "$tool" != "Grep" ]]; then
        case "$lval" in
          .claude/settings*.json|*/.claude/settings*.json|.claude/hooks/*|*/.claude/hooks/*)
            decide ask "This modifies Claude Code safety configuration (${val}). Confirm the change is intended." ;;
          ai-config.conf|*/ai-config.conf)
            decide ask "This modifies ai-config.conf, the project's committed policy — including the production targets under [remote] that the safety guard blocks. Confirm the change is intended." ;;
        esac
      fi
    done

    # A path rule can only block what we can name. Reading is the leak, so check the
    # content itself before it reaches the transcript — this is what catches a server
    # log, a docker-compose.yml or a seeder nobody knew held a credential.
    # Grep over a directory (or the whole project) opens every file under it.
    if [[ "$tool" == "Grep" ]]; then
      g_root="$(json_field .tool_input.path)"
      g_cwd="$(json_field .cwd)"; g_cwd="${g_cwd:-${CLAUDE_PROJECT_DIR:-$PWD}}"
      [[ -n "$g_root" ]] || g_root="$g_cwd"
      [[ "$g_root" == /* ]] || g_root="$g_cwd/$g_root"
      if [[ -d "$g_root" ]]; then
        g_inc="$(json_field .tool_input.glob)"
        g_type="$(json_field .tool_input.type)"
        # A type is ripgrep's own glob set (rg --type-list). Unknown, or no rg to ask: no
        # include filter, so every secret file under the root is still checked.
        if [[ -n "$g_type" && -z "$g_inc" ]] && command -v rg >/dev/null 2>&1; then
          g_inc="$(rg --no-config --type-list 2>/dev/null | awk -F': ' -v t="$g_type" '$1 == t { gsub(/, /, "\037", $2); print $2; exit }')"
        fi
        g_ci=0; [[ "$(json_field '.tool_input["-i"]')" == true ]] && g_ci=1
        if g_hit="$(SEARCH_ENGINE=rg search_leak "$(json_field .tool_input.pattern)" 0 "$g_ci" "$g_inc" "" 1 1 "$g_root")"; then
          decide deny "Blocked by ai-config safety guard: this search would return lines from '${g_hit#"$g_root"/}', which $SECRET_REASON $SEARCH_TAIL"
        fi
      fi
    fi
    if [[ "$tool" == "Read" || "$tool" == "Grep" ]] && [[ -n "$target" ]]; then
      scan_msg="$(secret_scan "$target")"
      case $? in
        0) decide deny "Blocked by ai-config safety guard: '${target##*/}' contains ${scan_msg}. $SCAN_TAIL" ;;
        2) decide deny "Blocked by ai-config safety guard: '${target##*/}' ${scan_msg}. $SCAN_BIG_TAIL" ;;
      esac
    fi

    # --- Credential-shaped strings in the text being written -----------------
    case "$tool" in
      Write) content_key=.tool_input.content ;;
      Edit) content_key=.tool_input.new_string ;;
      MultiEdit) content_key='.tool_input.edits[].new_string' ;;
      NotebookEdit) content_key=.tool_input.new_source ;;
      *) exit 0 ;;
    esac
    # grep -c reads all input, so json_field can never die of SIGPIPE mid-write.
    hits="$(json_field "$content_key" | content_secret_hits)"
    if [[ "${hits:-0}" != 0 ]]; then
      # Project memory and the OKF bundle reload into context every session, so a
      # credential recorded there leaks repeatedly and silently. No prompt for those.
      case "$(lower "$target")" in
        memory.md|*/memory.md|memory-archive.md|*/memory-archive.md|.okf/*|*/.okf/*)
          decide deny "Blocked by ai-config safety guard: this would record a credential in '${target##*/}', which reloads into context every session. Record the variable NAME only, never its value." ;;
      esac
      decide ask "The text being written to '${target##*/}' looks like a real credential (private key, API token, or database password). Safety Guardrail #1: never write secrets into code — read the value from an environment variable (e.g. process.env.NAME, getenv('NAME')) kept in the untracked .env. Approve only if this is a placeholder or test fixture."
    fi
    exit 0
    ;;
  Bash) ;;
  *) exit 0 ;;
esac

# ---------------------------------------------------------------------------
# Bash
# ---------------------------------------------------------------------------
cmd="$(json_field .tool_input.command)"
[[ -n "$cmd" ]] || exit 0

# --- One shell parser for every check that needs one -------------------------
# guard_awk <mode>, the command on stdin:
#   remote    what the command would run on a server (the [remote] rules below)
#   ignore    the command without names it only writes to, or searches for in, an ignore file
#   commit    what the command stages and commits
#   readonly  1 when every part of the command is known only to read
# Works in macOS awk, gawk and mawk.
read -r -d '' GUARD_AWK <<'AWK'
function lc(s) { return tolower(s) }
function bname(p,   n, P) { n = split(p, P, "/"); return n ? P[n] : p }
function joinw(W, a, b,   s, k) { s = ""; for (k = a; k <= b; k++) s = s (k > a ? " " : "") W[k]; return s }
function clip(s) { gsub(/[\t\n\r"\\\001\037]/, " ", s); gsub(/  +/, " ", s); return length(s) > 80 ? substr(s, 1, 77) "..." : s }
function res(c, W, i, m,   e) { e = i + 3; if (e > m) e = m; CD = clip(joinw(W, i, e)); return c }
function res_d(c, d) { CD = clip(d); return c }
function isin(w, list) { return index(" " list " ", " " w " ") > 0 }

# ---- tokenizer: words (quotes removed), control operators, redirections, heredoc bodies
function emit(T, K, n, w, x) {
  n++; T[n] = w; K[n] = x ? "x" : "w"
  if (EXPECT_DELIM) { HDN++; HDI[HDN] = EXPECT_DELIM; HDD[HDN] = w; HDS[HDN] = EXPECT_STRIP; BQ[EXPECT_DELIM] = WQ; EXPECT_DELIM = 0 }
  WQ = 0
  return n
}
function subst_end(s, i, len,   j, d, c) {
  if (substr(s, i, 1) == "`") { j = index(substr(s, i + 1), "`"); return j ? i + j : len }
  d = 0
  for (j = i + 1; j <= len; j++) { c = substr(s, j, 1); if (c == "(") d++; else if (c == ")") { d--; if (d == 0) return j } }
  return len
}
function subst_inner(s, i, e) { return substr(s, i, 1) == "`" ? substr(s, i + 1, e - i - 1) : substr(s, i + 2, e - i - 2) }
function tokenize(s, T, K, B,    n, i, len, c, c2, c3, w, inw, x, j, e, k, line, test, body, op) {
  n = 0; len = length(s); w = ""; inw = 0; x = 0; HDN = 0; EXPECT_DELIM = 0; WQ = 0; split("", BQ)
  i = 1
  while (i <= len) {
    c = substr(s, i, 1)
    # $'…': escapes this doesn't decode become \001, which no check accepts as readable.
    if (c == "$" && substr(s, i + 1, 1) == Q1) {
      inw = 1; WQ = 1
      for (i += 2; i <= len && (c = substr(s, i, 1)) != Q1; i++) {
        if (c != "\\") { w = w c; continue }
        c2 = substr(s, ++i, 1)
        if (c2 == "n") w = w "\n"
        else if (c2 == "t") w = w "\t"
        else w = w ((c2 == Q1 || c2 == "\"" || c2 == "\\") ? c2 : "\001")
      }
      i++; continue
    }
    if (c == Q1) {
      WQ = 1
      j = index(substr(s, i + 1), Q1)
      if (j == 0) { w = w substr(s, i + 1); inw = 1; break }
      w = w substr(s, i + 1, j - 1); i += j + 1; inw = 1; continue
    }
    if (c == "\"") {
      inw = 1; WQ = 1; i++
      while (i <= len) {
        c = substr(s, i, 1)
        if (c == "\\") {
          c2 = substr(s, i + 1, 1)
          if (c2 == "\n") { i += 2; continue }
          if (index("\"\\$`", c2)) { w = w c2; i += 2; continue }
          w = w c; i++; continue
        }
        if (c == "\"") { i++; break }
        if (c == "`" || (c == "$" && substr(s, i + 1, 1) == "(")) {
          e = subst_end(s, i, len); SUBS[++NSUBS] = subst_inner(s, i, e)
          w = w substr(s, i, e - i + 1); x = 1; i = e + 1; continue
        }
        w = w c; i++
      }
      continue
    }
    if (c == "\\") { c2 = substr(s, i + 1, 1); if (c2 != "\n") { w = w c2; inw = 1; WQ = 1 }; i += 2; continue }
    if (c == "`" || (c == "$" && substr(s, i + 1, 1) == "(")) {
      e = subst_end(s, i, len); SUBS[++NSUBS] = subst_inner(s, i, e)
      w = w substr(s, i, e - i + 1); x = 1; inw = 1; i = e + 1; continue
    }
    if (c == "$" && substr(s, i + 1, 1) == "{") {
      j = index(substr(s, i), "}"); if (j == 0) j = len - i + 1
      w = w substr(s, i, j); inw = 1; i += j; continue
    }
    if (c == "#" && !inw) { j = index(substr(s, i), "\n"); if (j == 0) break; i += j - 1; continue }
    if (c == " " || c == "\t") { if (inw) { n = emit(T, K, n, w, x); w = ""; inw = 0; x = 0 }; i++; continue }
    if (index("\n;&|()<>", c)) {
      if (inw && (c == "<" || c == ">") && w ~ /^[0-9]+$/ && !x) { w = ""; inw = 0 }
      if (inw) { n = emit(T, K, n, w, x); w = ""; inw = 0; x = 0 }
      c2 = substr(s, i + 1, 1); c3 = substr(s, i + 2, 1)
      if (c == "\n") {
        n++; T[n] = ";"; K[n] = "o"; i++
        for (k = 1; k <= HDN; k++) {
          body = ""
          while (i <= len) {
            j = index(substr(s, i), "\n")
            line = j ? substr(s, i, j - 1) : substr(s, i)
            i = j ? i + j : len + 1
            test = line; if (HDS[k]) sub(/^\t+/, "", test)
            if (test == HDD[k]) break
            body = body line "\n"
          }
          B[HDI[k]] = body
        }
        HDN = 0
        continue
      }
      if (c == "<") {
        if (c2 == "<" && c3 == "<") op = "<<<"
        else if (c2 == "<" && c3 == "-") op = "<<-"
        else if (c2 == "<") op = "<<"
        else if (c2 == ">") op = "<>"
        else if (c2 == "&") op = "<&"
        else op = "<"
        n++; T[n] = op; K[n] = "r"; B[n] = ""; i += length(op)
        if (op == "<<" || op == "<<-") { EXPECT_DELIM = n; EXPECT_STRIP = (op == "<<-") }
        continue
      }
      if (c == ">") {
        if (c2 == ">") op = ">>"; else if (c2 == "&") op = ">&"; else if (c2 == "|") op = ">|"; else op = ">"
        n++; T[n] = op; K[n] = "r"; i += length(op); continue
      }
      if (c == "&" && c2 == ">") { op = (c3 == ">") ? "&>>" : "&>"; n++; T[n] = op; K[n] = "r"; i += length(op); continue }
      if (c == "&") op = (c2 == "&") ? "&&" : "&"
      else if (c == "|") { op = (c2 == "|") ? "||" : "|"; if (c2 == "&") i++ }
      else op = c
      n++; T[n] = op; K[n] = "o"; i += length(op)
      continue
    }
    w = w c; inw = 1; i++
  }
  if (inw) n = emit(T, K, n, w, x)
  return n
}

# ---- variables: VAR=value earlier in the command, so `$W option update` is still seen
function repl(s, a, b,   p, out) { out = ""; while ((p = index(s, a)) > 0) { out = out substr(s, 1, p - 1) b; s = substr(s, p + length(a)) }; return out s }
function repl_var(s, a, b,   p, out, nx) {
  out = ""
  while ((p = index(s, a)) > 0) {
    nx = substr(s, p + length(a), 1)
    if (nx ~ /[A-Za-z0-9_]/) { out = out substr(s, 1, p + length(a) - 1); s = substr(s, p + length(a)); continue }
    out = out substr(s, 1, p - 1) b; s = substr(s, p + length(a))
  }
  return out s
}
function expand(w,   k) {
  if (index(w, "$") == 0) return w
  for (k in VARS) { w = repl(w, "${" k "}", VARS[k]); w = repl_var(w, "$" k, VARS[k]) }
  return w
}
function seg_expand(W, WK, m,   N, NK, nm, i, j, k, v, P, np) {
  split("", N); split("", NK); nm = 0
  for (i = 1; i <= m; i++) {
    v = W[i]
    if (v ~ /^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?$/) {
      k = v; gsub(/[${}]/, "", k)
      if (k in VARS) { np = split(VARS[k], P, /[ \t]+/); for (j = 1; j <= np; j++) if (P[j] != "") { N[++nm] = P[j]; NK[nm] = "w" }; continue }
    }
    N[++nm] = expand(v); NK[nm] = WK[i]
  }
  i = (nm > 0 && isin(N[1], "export local readonly declare typeset")) ? 2 : 1
  for (; i <= nm; i++) {
    if (N[i] !~ /^[A-Za-z_][A-Za-z0-9_]*=/) break
    k = index(N[i], "="); VARS[substr(N[i], 1, k - 1)] = substr(N[i], k + 1)
  }
  for (i = 1; i <= nm; i++) { W[i] = N[i]; WK[i] = NK[i] }
  for (i = nm + 1; i <= m; i++) { delete W[i]; delete WK[i] }
  return env_split(W, WK, nm)
}

# ---- walk: split into simple commands; "local" finds remote invocations, "remote" classifies
function walk(s, level, sinp, skind, depth,    T, K, B, n, t, W, WK, m, prev, hb, hk, out, cls, worst, wd, s0, s1, k, op, opi, tg) {
  if (depth > 6) return res_d("opaque", "nested too deeply to inspect")
  if (level == "remote" && index(s, "\001")) return res_d("opaque", "a quoted escape the guard cannot read")
  split("", T); split("", K); split("", B); split("", W); split("", WK)
  s0 = NSUBS; n = tokenize(s, T, K, B); s1 = NSUBS
  worst = "safe"; wd = ""; prev = ""; m = 0; hb = ""; hk = ""; out = 0
  for (t = 1; t <= n + 1; t++) {
    if (t <= n && K[t] == "r") {
      op = T[t]; opi = t; tg = ""
      if (t < n && K[t + 1] != "o" && K[t + 1] != "r") { tg = T[t + 1]; t++ }
      if (op == "<<" || op == "<<-") { hb = B[opi]; hk = "heredoc" }
      else if (op == "<<<") { hb = tg; hk = "herestring" }
      else if (op == "<" || op == "<>") hk = "file"
      else if (op == ">&" || op == "<&") { if (tg !~ /^[0-9-]*$/ && tg != "/dev/null") out = 1 }
      else if (tg != "/dev/null") out = 1
      continue
    }
    if (t <= n && K[t] != "o") { m++; W[m] = T[t]; WK[m] = K[t]; continue }
    if (m > 0) {
      if (hk == "" && prev != "|" && skind != "") { hb = sinp; hk = skind }
      m = seg_expand(W, WK, m)
      if (level == "remote" && ENV_ODD) return res_d("opaque", "an env -S string the guard cannot read")
      if (m > 0) {
        if (level == "local") local_seg(W, WK, m, hb, hk, depth)
        else { cls = remote_seg(W, WK, m, prev, hb, hk, out, depth); if (RANK[cls] > RANK[worst]) { worst = cls; wd = CD } }
      }
    }
    if (t <= n) prev = T[t]
    m = 0; hb = ""; hk = ""; out = 0; split("", W); split("", WK)
  }
  if (level == "local") for (k = s0 + 1; k <= s1; k++) walk(SUBS[k], "local", "", "", depth + 1)
  CD = wd
  return worst
}

# Wrappers that run the next word as the command. Sets WRAP_SHELL for sudo -i / -s, and
# WRAP_SPLIT to the word holding env's -S option (env_split has replaced it by then).
function skip_wrappers(W, m, i,   b) {
  while (i <= m) {
    if (W[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
    b = lc(bname(W[i]))
    if (b == "sudo" || b == "doas") {
      i++
      while (i <= m && W[i] ~ /^-/) { if (W[i] ~ /^-[a-zA-Z]*[is]$/ && W[i] !~ /^--/) WRAP_SHELL = 1; if (W[i] ~ /^-[ugChpDrtU]$/) i++; i++ }
      continue
    }
    if (b == "env") {
      i++
      while (i <= m && (W[i] ~ /^-/ || W[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/)) {
        if (W[i] ~ /^-[i0v]*S/ || W[i] ~ /^--s/) { WRAP_SPLIT = i; return m + 1 }
        if (W[i] ~ /^-[i0v]*[uCPa]$/ || W[i] ~ /^--[cua][a-z0-9-]*$/) i++   # these take a value
        i++
      }
      continue
    }
    if (b == "command" && W[i + 1] ~ /^-[vV]$/) return m + 1
    if (isin(b, "nohup time command exec builtin nice ionice stdbuf chronic")) { i++; while (i <= m && W[i] ~ /^-/) { if (W[i] == "-n" || W[i] == "-c") i++; i++ }; continue }
    if (b == "timeout") { i++; while (i <= m && W[i] ~ /^-/) { if (W[i] ~ /^-[sk]$/) i++; i++ }; i++; continue }
    if (b == "xargs") { WRAP_XARGS = 1; i++; while (i <= m && W[i] ~ /^-/) { if (W[i] ~ /^-[InLPEsd]$/) i++; i++ }; continue }
    break
  }
  return i
}
# env -S 'cmd args' splits its string into words of its own: put them in its place, so every
# check sees the command that runs. ENV_ODD: an escape, variable or comment in the string, which
# is read as well as it can be but never counted as only reading.
function env_words(s, N, nm,   i, len, c, q, w, inw) {
  len = length(s); q = ""; w = ""; inw = 0
  for (i = 1; i <= len; i++) {
    c = substr(s, i, 1)
    if (c == "$" || c == "\001") ENV_ODD = 1
    if (c == "\\") {
      ENV_ODD = 1; c = substr(s, ++i, 1)
      if (c == "c" && q == "") break
      if (q == "" && index("_fnrtv", c)) { if (inw) N[++nm] = w; w = ""; inw = 0; continue }
      w = w (c == "_" ? " " : c); inw = 1; continue
    }
    if (q != "") { if (c == q) q = ""; else w = w c; continue }
    if (c == Q1 || c == "\"") { q = c; inw = 1; continue }
    if (c ~ /[ \t\n]/) { if (inw) N[++nm] = w; w = ""; inw = 0; continue }
    if (c == "#" && !inw) { ENV_ODD = 1; break }
    w = w c; inw = 1
  }
  if (inw) N[++nm] = w
  return nm
}
function env_split(W, WK, m,   N, r, i, j, a, v, nm, keep, sh, xa) {
  for (i = 1; i <= m; i++) if (lc(bname(W[i])) == "env") break
  if (i > m) return m
  sh = WRAP_SHELL; xa = WRAP_XARGS
  for (r = 0; r < 6; r++) {
    WRAP_SPLIT = 0; skip_wrappers(W, m, kw_skip(W, m))
    if (!WRAP_SPLIT) break
    if (r == 5) { ENV_ODD = 1; break }
    split("", N); nm = 0; j = WRAP_SPLIT; a = W[j]
    for (i = 1; i < j; i++) N[++nm] = W[i]
    if (a ~ /^--/) v = (i = index(a, "=")) ? substr(a, i + 1) : ((j < m) ? W[++j] : "")
    else {
      i = index(a, "S"); v = substr(a, i + 1)
      if (i > 2) N[++nm] = substr(a, 1, i - 1)
      if (v == "" && j < m) v = W[++j]
    }
    nm = env_words(v, N, nm)
    for (i = j + 1; i <= m; i++) N[++nm] = W[i]
    keep = "w"; for (i = 1; i <= m; i++) if (WK[i] == "x") keep = "x"
    for (i = 1; i <= nm; i++) { W[i] = N[i]; WK[i] = (keep == "x" && N[i] ~ /[$`]/) ? "x" : "w" }
    for (i = nm + 1; i <= m; i++) { delete W[i]; delete WK[i] }
    m = nm
  }
  WRAP_SHELL = sh; WRAP_XARGS = xa
  return m
}
function shell_string(W, i, m, anywhere,   j, a) {
  SHS_FOUND = 0; SHS_SCRIPT = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a ~ /^-[A-Za-z]*c[A-Za-z]*$/) { SHS_FOUND = 1; return (j < m) ? W[j + 1] : "" }
    if (a !~ /^-/ && !anywhere) { SHS_SCRIPT = 1; return "" }
  }
  return ""
}
function db_host(W, i, m,   j, a, u) {
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a == "-h" || a == "--host" || a == "--hostname") return lc(W[j + 1])
    if (a ~ /^--host(name)?=/) return lc(substr(a, index(a, "=") + 1))
    if (a ~ /^-h./ && a !~ /^-help/) return lc(substr(a, 3))
    if (a ~ /^[a-z+]+:\/\/[^\/]*@/) { u = a; sub(/^[a-z+]+:\/\/[^\/]*@/, "", u); sub(/[:\/?].*$/, "", u); return lc(u) }
    if (a ~ /^(mongodb(\+srv)?|redis|rediss|postgres(ql)?|mysql|mariadb):\/\//) { u = a; sub(/^[a-z+]+:\/\//, "", u); sub(/[:\/?].*$/, "", u); return lc(u) }
  }
  return ""
}
function is_local_host(h) { return h == "" || isin(h, "localhost 127.0.0.1 ::1 db 0.0.0.0 host.docker.internal") || h ~ /\.ddev\.site$/ || h ~ /^\// }

# ---- flat list of simple commands, for the checks that judge a command segment by segment.
# Segment g: words SW[g,1..SC[g]] (kinds SX), redirections SRO/SRT[g,1..SRN[g]], heredoc body
# SB (SHK its kind, SQ quoted), operators before and after it SPREV/SNEXT. SSH[g] marks a shell
# or eval whose own command string follows as segments. Substitutions come last.
function kw_skip(W, m,   i) { i = 1; while (i <= m && isin(W[i], "do then else elif if while until ! {")) i++; return i }
function collect(s, depth,   T, K, B, Q, W, WK, n, t, m, op, opi, tg, prev, k, s0, s1, g, i, c, str, b) {
  if (depth > 6) { SEG_DEEP = 1; return }
  split("", T); split("", K); split("", B); split("", Q); split("", W); split("", WK)
  s0 = NSUBS; n = tokenize(s, T, K, B); s1 = NSUBS
  for (k in BQ) Q[k] = BQ[k]
  prev = ""; m = 0; g = ++SEG_N; SRN[g] = 0
  for (t = 1; t <= n + 1; t++) {
    if (t <= n && K[t] == "r") {
      op = T[t]; opi = t; tg = ""
      if (t < n && K[t + 1] != "o" && K[t + 1] != "r") { tg = T[t + 1]; t++ }
      k = ++SRN[g]; SRO[g, k] = op; SRT[g, k] = expand(tg)
      if (op == "<<" || op == "<<-") { SB[g] = B[opi]; SHK[g] = "heredoc"; SQ[g] = Q[opi] }
      else if (op == "<<<") { SB[g] = tg; SHK[g] = "herestring" }
      else if (op == "<" || op == "<>") SHK[g] = "file"
      continue
    }
    if (t <= n && K[t] != "o") { m++; W[m] = T[t]; WK[m] = K[t]; continue }
    if (m > 0) m = seg_expand(W, WK, m)
    SC[g] = m; SPREV[g] = prev; SNEXT[g] = (t <= n) ? T[t] : ""
    for (k = 1; k <= m; k++) { SW[g, k] = W[k]; SX[g, k] = WK[k] }
    # The shell runs $(…) and backticks in an unquoted heredoc body.
    if (SHK[g] == "heredoc" && !SQ[g] && SB[g] ~ /\$\(|`/) { b = SB[g]; gsub(/"/, "", b); collect("echo \"" b "\"", depth + 1) }
    if (m > 0) {
      WRAP_SHELL = 0; i = skip_wrappers(W, m, kw_skip(W, m)); c = (i <= m) ? lc(bname(W[i])) : ""
      if (isin(c, "bash sh zsh dash ksh su")) {
        str = shell_string(W, i, m, c == "su")
        if (SHS_FOUND) { SSH[g] = str; collect(str, depth + 1) }
        else if (!SHS_SCRIPT && (SHK[g] == "heredoc" || SHK[g] == "herestring")) { SSH[g] = SB[g]; collect(SB[g], depth + 1) }
      } else if (c == "eval") { SSH[g] = joinw(W, i + 1, m); collect(SSH[g], depth + 1) }
    }
    if (t <= n) { prev = T[t]; k = g; g = ++SEG_N; SRN[g] = 0; SBEF[g] = k }   # k: the one before it
    m = 0; split("", W); split("", WK)
  }
  for (k = s0 + 1; k <= s1; k++) collect(SUBS[k], depth + 1)
}
function load_seg(g, W, WK,   k) { split("", W); split("", WK); for (k = 1; k <= SC[g]; k++) { W[k] = SW[g, k]; WK[k] = SX[g, k] }; return SC[g] }

# ---- what a sed or awk program does. Anything not recognised counts as writing.
function bracket_end(p, i, len,   k, e) { # p[i] is "[": index of its closing "]", or 0
  k = i + 1
  if (substr(p, k, 1) == "^") k++
  if (substr(p, k, 1) == "]") k++
  while (k <= len) {
    e = substr(p, k, 1)
    if (e == "]") return k
    if (e == "[" && index(":.=", substr(p, k + 1, 1))) { e = index(substr(p, k + 2), "]"); if (!e) return 0; k += e + 2; continue }
    k++
  }
  return 0
}
function sed_skip(p, i, d, len, regex,   c) { # index after the next unescaped delimiter, or 0
  for (; i <= len; i++) {
    c = substr(p, i, 1)
    if (c == "\\") { i++; continue }
    if (c == d) return i + 1
    if (regex && c == "[") { i = bracket_end(p, i, len); if (!i) return 0 }
  }
  return 0
}
function sed_script(p,   i, len, c, d) {
  i = 1; len = length(p)
  while (i <= len) {
    c = substr(p, i, 1)
    if (index(" \t\n;{}", c)) { i++; continue }
    while (c ~ /[0-9$\/\\]/) {   # addresses
      if (c == "/" || c == "\\") {
        d = "/"; if (c == "\\") d = substr(p, ++i, 1)
        i = sed_skip(p, i + 1, d, len, 1); if (!i) { SED_W = 1; return }
        while (substr(p, i, 1) ~ /[IM]/) i++
      } else if (c == "$") i++
      else while (substr(p, i, 1) ~ /[0-9]/) i++
      while (substr(p, i, 1) ~ /[ \t,~+]/) i++
      c = substr(p, i, 1)
    }
    while (substr(p, i, 1) ~ /[ \t!]/) i++
    c = substr(p, i, 1)
    if (c == "" || index("\n;{}", c)) continue
    i++
    if (c == "#") { while (i <= len && substr(p, i, 1) != "\n") i++; continue }
    if (c == "s" || c == "y") {
      d = substr(p, i, 1)
      i = sed_skip(p, i + 1, d, len, c == "s"); if (i) i = sed_skip(p, i, d, len, 0)
      if (!i) { SED_W = 1; return }
      if (c == "s") while (substr(p, i, 1) ~ /[gpiImM0-9 \t]/) i++
      while (substr(p, i, 1) ~ /[ \t]/) i++
      if (i <= len && !index("\n;}#", substr(p, i, 1))) { SED_W = 1; return }
      continue
    }
    if (index("=pdDgGhHnNPxzF", c)) continue
    if (index("lqQ", c)) { while (substr(p, i, 1) ~ /[ \t0-9]/) i++; continue }
    if (index(":btT", c)) { while (i <= len && !index("\n;", substr(p, i, 1))) i++; continue }
    if (index("aic", c)) { while (i <= len && substr(p, i, 1) != "\n") { if (substr(p, i, 1) == "\\") i++; i++ }; continue }
    if (c == "r" || c == "R") { SED_R = 1; while (i <= len && substr(p, i, 1) != "\n") i++; continue }
    SED_W = 1; return   # w, W, e, or something new
  }
}
function sed_parse(W, i, m,   j, k, a, ch, v, script, have, first, nop, endo) {
  SED_W = 0; SED_R = 0; SED_F = 0; SED_S = ""; have = 0; nop = 0; script = ""; endo = 0
  # Editing in place counts wherever it stands, even where it looks like another option's value.
  for (j = i + 1; j <= m; j++) if (W[j] ~ /^-[nrEuszl0-9]*[iI]/ || W[j] ~ /^--i/) { SED_W = 1; return }
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (!endo && a == "--") { endo = 1; continue }
    if (!endo && a ~ /^--/) {
      if (a ~ /^--(quiet|silent|regexp-extended|null-data|zero-terminated|separate|unbuffered|posix|sandbox|line-length=[0-9]+|version|help)$/) continue
      if (a ~ /^--expression(=|$)/) { v = (a ~ /=/) ? substr(a, 14) : W[++j]; script = script (have ? "\n" : "") v; have = 1; continue }
      SED_W = 1; return
    }
    if (!endo && a ~ /^-./) {
      for (k = 2; k <= length(a); k++) {
        ch = substr(a, k, 1)
        if (index("nrEusz", ch)) continue
        if (ch == "l") {   # GNU: a line length follows; BSD: a flag on its own
          v = (k < length(a)) ? substr(a, k + 1) : W[j + 1]
          if (k == length(a) && v ~ /^[0-9]+$/) { j++; break }
          # Anything else has to mean the same read either way: only plain flags do.
          if (v !~ ((k < length(a)) ? "^[0-9]*[nrEusz]*$" : "^-[nrEusz]+$")) { SED_W = 1; return }
          while (substr(a, k + 1, 1) ~ /[0-9]/) k++
          continue
        }
        if (ch != "e") { SED_W = 1; return }   # -f, unknown
        v = (k < length(a)) ? substr(a, k + 1) : W[++j]
        script = script (have ? "\n" : "") v; have = 1
        break
      }
      continue
    }
    if (++nop == 1) first = a
  }
  if (!have) { script = first; nop-- }
  SED_F = nop > 0; SED_S = script
  sed_script(script)
}
function awk_prog(p,   i, len, c, e, prev, word, r) {
  len = length(p); prev = ""; r = ""; word = ""
  for (i = 1; i <= len; i++) {
    c = substr(p, i, 1)
    if (c == "\"") {
      for (i++; i <= len && (c = substr(p, i, 1)) != "\""; i++) if (c == "\\") i++
      if (i > len) { AWK_W = 1; return }
      r = r "\"\""; prev = "\""; word = ""; continue
    }
    if (c == "#") { while (i < len && substr(p, i + 1, 1) != "\n") i++; continue }
    if (c == "/") {
      if (prev != "" && index("+-*%^", prev)) { AWK_W = 1; return }   # x++ / 2, or a regex?
      if (prev == "" || index("(,~!&|{};\n=<>?:", prev) || isin(word, "print printf return in case exit getline")) {
        for (i++; i <= len && (c = substr(p, i, 1)) != "/"; i++) {
          if (c == "\n") { AWK_W = 1; return }
          if (c == "\\") i++
          else if (c == "[") {   # awks disagree on a "/" inside brackets
            e = bracket_end(p, i, len)
            if (!e || index(substr(p, i, e - i), "/")) { AWK_W = 1; return }
            i = e
          }
        }
        if (i > len) { AWK_W = 1; return }
        r = r " 0 "; prev = "0"; word = ""; continue
      }
    }
    r = r c
    if (c ~ /[A-Za-z0-9_]/) word = (prev ~ /[A-Za-z0-9_]/ && !(substr(p, i - 1, 1) ~ /[ \t]/)) ? word c : c
    else if (c != " " && c != "\t") word = ""
    if (c != " " && c != "\t") prev = c
  }
  gsub(/\\\n/, " ", r); gsub(/(&&|\|\||,)[ \t\n]*/, " , ", r)
  if (r ~ /[|@]/ || r ~ /print[^;}\n]*>/) AWK_W = 1
  if (r ~ /(^|[^A-Za-z0-9_])(system|getline|ARGV|ARGC)([^A-Za-z0-9_]|$)/) AWK_W = 1
  if (r ~ /(^|[^A-Za-z0-9_])(ENVIRON|PROCINFO|SYMTAB)([^A-Za-z0-9_]|$)/) AWK_F = 1
}
function awk_parse(W, i, m,   j, a, have) {
  AWK_W = 0; AWK_F = 0; have = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a == "--") { j++; break }
    if (a !~ /^-./) break
    if (a == "-F" || a == "-v") { j++; continue }
    if (a ~ /^-[Fv]/ || a ~ /^--(field-separator|assign)=/ || a ~ /^--(version|posix|re-interval|csv)$/) continue
    AWK_W = 1; return   # -f program file, -i inplace, -l library, …
  }
  if (j > m) return
  awk_prog(W[j])
  for (j++; j <= m; j++) if (W[j] != "-" && W[j] !~ /^[A-Za-z_][A-Za-z0-9_]*=/) AWK_F = 1
}

# ---- commands that print what they read
# Short options that take a value, so `head -n 5` isn't taken for reading a file named 5.
function val_opts(c) {
  if (c ~ /grep$/) return "efmABCdD"
  if (isin(c, "rg ag ack")) return "efgtTmABCMjErdG"
  if (c == "head" || c == "tail") return "ncs"
  if (c == "cut") return "dfbc"
  if (c == "sort") return "ktTSo"
  if (c == "uniq") return "fsw"
  if (c == "column") return "scoNHRTEW"
  if (c == "fold") return "w"
  if (c == "fmt") return "wpg"
  if (c == "paste") return "d"
  if (c == "nl") return "bdfhilnsvw"
  if (c == "od") return "AjNtSw"
  if (c == "xxd") return "lcgso"
  if (c == "base64") return "wbio"
  if (c == "hexdump") return "nefs"
  if (c == "strings") return "nt"
  if (c == "jq") return "L"
  return ""
}
# reads_files — true when the command names files of its own, so its output isn't just what came
# down the pipe. Sets NOPND, the operands seen. An option it can't place counts as an operand.
function reads_files(c, W, i, m,   j, k, a, ch, v, pat, search, endo) {
  NOPND = 0
  if (c == "sed") { sed_parse(W, i, m); return SED_R || SED_F }
  if (c ~ /awk$/) { awk_parse(W, i, m); return AWK_F }
  if (c == "tr") return 0
  if (isin(c, "ps who w last lastlog pgrep top htop lsof netstat ss dmesg journalctl history join comm diff cmp")) return 1
  v = val_opts(c); search = isin(c, "grep egrep fgrep zgrep rg ag ack"); pat = search || c == "jq" || c == "yq"; endo = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (c == "jq" && a ~ /\$ENV|(^|[^A-Za-z0-9_.])env([^A-Za-z0-9_]|$)/) return 1
    if (!endo && a == "--") { endo = 1; continue }
    if (a == "-") continue
    if (!endo && a ~ /^--/) {
      if (search && a ~ /^--regexp/) { pat = 0; if (a !~ /=/) j++ }
      else if (a ~ /^--(file|recursive|dereference|directories|rawfile|slurpfile|from-file)/) return 1
      else if (a ~ /^--arg(json)?$/) j += 2
      continue
    }
    if (!endo && a ~ /^-./) {
      for (k = 2; k <= length(a); k++) {
        ch = substr(a, k, 1)
        if (search && ch == "e") pat = 0
        if ((search || c == "jq") && ch == "f") return 1
        if (c ~ /grep$/ && index("rRd", ch)) return 1
        if (index(v, ch)) { if (k == length(a)) j++; break }
      }
      continue
    }
    NOPND++
  }
  return NOPND > (pat ? 1 : 0)
}
# less_logs — less -o / -O / --log-file copies its input to a file (macOS's more is less).
function less_logs(W, i, m,   j, k, a, ch) {
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a == "--") return 0
    if (lc(a) ~ /^--log/) return 1
    if (a !~ /^-[^-]/) continue
    for (k = 2; k <= length(a); k++) {
      ch = substr(a, k, 1)
      if (ch == "o" || ch == "O") return 1
      if (index("kpPtTD", ch)) { ch = index(substr(a, k), "$"); if (!ch) break; k += ch - 1 }   # its text, up to a "$"
    }
  }
  return 0
}
function tree_writes(W, i, m,   j) {
  for (j = i + 1; j <= m; j++) if (W[j] ~ /^-[a-zA-Z0-9]*o/ || W[j] ~ /^--ou/) return 1
  return 0
}
# content_writes — true when a command that normally only prints would write or run something.
function content_writes(c, W, i, m,   j) {
  if (c == "less" || c == "more") return less_logs(W, i, m)
  if (c == "sed") { sed_parse(W, i, m); return SED_W }
  if (c ~ /awk$/) { awk_parse(W, i, m); return AWK_W }
  for (j = i + 1; j <= m; j++) {
    if (c == "sort" && (W[j] ~ /^-[a-zA-Z]*o/ || W[j] ~ /^--(o|compress)/)) return 1
    if (c == "yq" && (W[j] ~ /^-[a-zA-Z]*i/ || W[j] ~ /^--inplace/)) return 1
    if (c == "base64" && W[j] ~ /^(-o|--output)/) return 1
    if (isin(c, "rg ag ack") && W[j] ~ /^--(pre|pager)(=|$)/) return 1
  }
  if (c == "uniq" || c == "xxd") { reads_files(c, W, i, m); return NOPND >= 2 }   # the second is the output
  return 0
}

# ---- git: the subcommand after the global options, and options that run or write something
function git_subcommand(W, i, m,   j, a) { # sets GIT_RISK; returns the index of the subcommand
  GIT_RISK = 0; j = i + 1
  while (j <= m && W[j] ~ /^-/) {
    a = W[j]
    if (a ~ /^-c/ || a ~ /^--(config-env|exec-path)/) GIT_RISK = 1
    if (isin(a, "-C -c --config-env --git-dir --work-tree --namespace")) j++
    j++
  }
  return j
}
# git accepts any unambiguous start of a long option, so these match shortened forms too.
function git_risky_args(W, j, m,   s, k, a) {
  s = lc(W[j])
  for (k = j + 1; k <= m; k++) {
    a = W[k]
    if (a == "--") return 0
    if (a ~ /^--ou/ || a ~ /^--ext(-.*)?$/ || a ~ /^--(up|upl.*)$/ || a ~ /^--upload/) return 1
    if (s == "grep" && (a ~ /^-[a-zA-Z]*O/ || a ~ /^--op/)) return 1
    if (s == "fetch" && a ~ /^[a-z]+::/) return 1   # ext::<command>
  }
  return 0
}

# ---- mode "ignore": the command without the names it only writes to, or looks for in, an
# ignore file. One line per remaining segment, after the sed scripts that edit an ignore file and
# the words that may name a file another command opens.
function is_ignore_file(p) { return bname(p) ~ /^\.(git|docker|prettier|eslint|npm|stylelint)?ignore$/ || bname(p) == ".gitattributes" }
function out_to_ignore(g,   k, op, ok) { # 1: writes only to ignore files; 0: writes nowhere; -1: elsewhere
  ok = 0
  for (k = 1; k <= SRN[g]; k++) {
    op = SRO[g, k]
    if (op ~ /^</ || SRT[g, k] == "/dev/null" || (op == ">&" && SRT[g, k] ~ /^[0-9-]+$/)) continue
    if (!is_ignore_file(SRT[g, k])) return -1
    ok = 1
  }
  return ok
}
function tee_to_ignore(g,   W, WK, m, i, j, n) {
  m = load_seg(g, W, WK); i = skip_wrappers(W, m, 1); n = 0
  if (i > m || W[i] != "tee" || out_to_ignore(g) < 0) return 0
  for (j = i + 1; j <= m; j++) { if (W[j] ~ /^-/) continue; if (!is_ignore_file(W[j])) return 0; n++ }
  return n > 0
}
# names_an_ignore — segment g reads or writes an ignore file, or takes the output of one that does.
function names_an_ignore(g,   k) {
  for (k = 1; k <= SC[g]; k++) if (is_ignore_file(SW[g, k]) || (SW[g, k] ~ /[$`]/ && SW[g, k] ~ /ignore/)) return 1
  for (k = 1; k <= SRN[g]; k++) if (is_ignore_file(SRT[g, k])) return 1
  return (g in SSH) && SSH[g] ~ /ignore/
}
# text_only — a command that treats what is piped in as text, never as the names of files to open.
function text_only(c, W, i, m,   j) {
  if (isin(c, "sort wc")) for (j = i + 1; j <= m; j++) if (W[j] ~ /^--fil/) return 0   # --files0-from, shortened too
  if (isin(c, "wc tee pbcopy echo printf true false : test [ exit return")) return 1
  if (c == "git") return W[i + 1] == "check-ignore"
  return isin(c, CONTENT_CMD) && !content_writes(c, W, i, m)
}
# piped_into — the segment whose input pipe reaches segment h, directly or through the group,
# subshell or loop around it. 0: none.
function piped_into(h,   p) {
  if (SPREV[h] == "|") return h
  for (p = h; p; p = SBEF[p]) {
    if (SPREV[p] == "(" && SPREV[SBEF[p]] == "|") return SBEF[p]
    if (SPREV[p] == "|" && isin(SW[p, 1], "{ while until for if case")) return p
  }
  return 0
}
# names_ignore_at — word w holds the name of an ignore file: alone, in an option, or inside code.
function names_ignore_at(w) { return w ~ /(^|[^A-Za-z0-9_-])\.((git|docker|prettier|eslint|npm|stylelint)?ignore|gitattributes)([^A-Za-z0-9_.-]|$)/ }
# sed_edits_only — every script given to sed only deletes, prints or replaces lines.
function sed_edits_only(W, i, m,   j, k, n) {
  n = 0; k = 0
  for (j = i + 1; j <= m; j++) {
    if (W[j] ~ /^(-[a-zA-Z]*f|--fi)/) return 0
    if (W[j] ~ /^-[nirE]*e$/ || W[j] == "--expression") { n++; if (W[++j] !~ SED_EDIT) return 0; continue }
    if (W[j] ~ /^(-[a-zA-Z]*e.|--e)/) return 0
    if (W[j] ~ /^-/ || W[j] == "") continue
    if (!k) k = j
  }
  return n ? 1 : (k && W[k] ~ SED_EDIT)
}
# copy_is_used — segment h copies an ignore file under another name that a later command mentions.
function copy_is_used(W, i, m, h,   j, k, g, to) {
  to = ""; for (j = i + 1; j <= m; j++) if (W[j] !~ /^-/) to = W[j]
  if (is_ignore_file(to) || bname(to) == "" || bname(to) == ".") return 0
  to = bname(to)
  for (g = 1; g <= SEG_N; g++) if (g != h) {
    for (k = 1; k <= SC[g]; k++) if (index(SW[g, k], to)) return 1
    for (k = 1; k <= SRN[g]; k++) if (index(SRT[g, k], to)) return 1
    if (index(SB[g] "", to)) return 1
  }
  return 0
}
# takes_exclude_file — a command whose --exclude-from, --ignore-path… only leaves files out.
function takes_exclude_file(c, W, i, m,   j) {
  if (!isin(c, "npx bunx pnpm yarn npm")) return isin(c, "rsync tar gtar zip du diff rg fd prettier eslint stylelint")
  for (j = i + 1; j <= m; j++) if (W[j] !~ /^-/ && !isin(W[j], "exec dlx")) return isin(W[j], "prettier eslint stylelint")
  return 0
}
# ignore_file_use — what a command may do with the names in an ignore file it is given.
# 0: nothing, 1: it opens or runs them, 2: this can't tell. Only known-safe uses are 0.
function ignore_file_use(c, W, i, m, h,   j, k, safe) {
  if (is_ignore_file(W[i])) return 1
  if (text_only(c, W, i, m)) return 0
  for (k = 1; k <= SRN[h]; k++) if (SRO[h, k] ~ /^<>?$/ && is_ignore_file(SRT[h, k])) return 1
  if (isin(c, "sh bash zsh dash ksh csh tcsh fish ash mksh source .")) { for (j = i + 1; j <= m; j++) if (is_ignore_file(W[j])) return 1; return 0 }
  for (j = i + 1; j <= m; j++) {
    k = W[j]; sub(/^(--fil[a-z0-9-]*=|-[a-zA-Z]*T)/, "", k)
    if (k != W[j] && is_ignore_file((k == "" ? W[j + 1] : k) "")) return 1
    if (W[j] ~ /^--?fil[a-z0-9-]*$/ && W[j] != "--filter" && is_ignore_file(W[j + 1] "")) return 1
  }
  if (c == "git") {
    GIT_RISK = 0; k = git_subcommand(W, i, m)
    if (GIT_RISK || git_risky_args(W, k, m) || isin(lc(W[k]), "submodule bisect rebase filter-branch difftool mergetool")) return 2
    for (j = i + 1; j <= m; j++) if (W[j] ~ /^--pathspec-fr/) return 2
    return 0
  }
  # These copy, move, list, format or publish the file itself, or only write to it.
  safe = isin(c, NEUTRAL " [[ for case cp mv rm ln touch chmod chown ls stat file du mkdir basename dirname realpath readlink md5 md5sum shasum sha256sum dos2unix truncate sort uniq gh code vi vim nvim nano open")
  if (isin(c, "cp mv ln") && copy_is_used(W, i, m, h)) return 2
  if (isin(c, "vi vim nvim")) {   # any option may name a script, and so may what it reads as keys
    if (SB[h] != "" || piped_into(h)) return 2
    for (j = i + 1; j <= m; j++) if (W[j] ~ /^[-+]/ && !isin(W[j], "-R -n --")) safe = 0
  }
  if (c == "find") { safe = 1; for (j = i + 1; j <= m; j++) if (W[j] ~ /^-(files0|exec|ok)/) safe = 0 }
  if (c == "sed") safe = sed_edits_only(W, i, m)
  if (safe) return 0
  for (j = i + 1; j <= m; j++) {
    if (!names_ignore_at(W[j])) continue
    if (takes_exclude_file(c, W, i, m) && (W[j] ~ /^--(exclude|exclude-from|ignore-file|ignore-path|filter)=/ || W[j - 1] ~ /^--(exclude|exclude-from|ignore-file|ignore-path|filter)$/)) continue
    return 2
  }
  return names_ignore_at(SB[h] "") ? 2 : 0   # "": gawk 5.3 aborts when an unset element is passed on
}
# feeds_names — the pipe reaching segment p may carry a name out of an ignore file.
function feeds_names(p) {
  while (SPREV[p] == "|") {
    p = SBEF[p]
    if (!SC[p] || isin(SW[p, 1], "} done fi esac") || names_an_ignore(p)) return 1
  }
  return 0
}
# name_is_used — whether a name written to or found in an ignore file may be opened by another
# command: piped into xargs, a loop or a shell, put on a command line by $(…), or read from the
# file. 0: no, 1: yes, 2: this can't tell.
function name_is_used(   h, p, k, m, i, j, c, W, WK, xa, subs, takes, maybe) {
  maybe = 0; subs = 0; for (k = 1; k <= NSUBS; k++) if (SUBS[k] ~ /ignore/) subs = 1
  for (h = 1; h <= SEG_N; h++) {
    m = load_seg(h, W, WK); if (!m) continue
    xa = WRAP_XARGS; WRAP_XARGS = 0
    i = skip_wrappers(W, m, kw_skip(W, m)); takes = WRAP_XARGS; WRAP_XARGS = xa
    c = (i <= m) ? lc(bname(W[i])) : ""
    if (isin(c, "read mapfile readarray parallel")) takes = 1
    if (subs && c != "" && !isin(c, "[ [[ test echo printf exit return cd export local declare readonly git"))
      for (j = i + 1; j <= m; j++) if (W[j] ~ /[$`]/) return 1
    k = (c != "") ? ignore_file_use(c, W, i, m, h) : 0
    if (k == 1) return 1
    if (k) maybe = 2
    p = piped_into(h)
    # $(…) in a command that is piped into reads the same input: … | cat $(cat)
    if (p && !maybe) for (j = 1; j <= m; j++) {
      k = W[j]; gsub(/\$\(\([^()$`]*\)\)/, "", k)
      gsub(/\$\((tput|date|pwd|whoami|hostname|nproc|uname|git rev-parse)[^$`;|&<()\n]*\)/, "", k)   # these read no input
      if (k ~ /[$<]\(|`/ && feeds_names(p)) { maybe = 2; break }
    }
    if (!takes && (c == "" || !p || p != h && isin(c, NEUTRAL) || text_only(c, W, i, m))) continue
    if (!p) return 1   # its input comes from somewhere this can't follow
    if (feeds_names(p)) return 1
  }
  return maybe
}
function quote_word(w) { gsub(/["\n]/, " ", w); return (w == "" || w ~ /[ \t;&|()<>]/) ? "\"" w "\"" : w }
function ignore_mode(   g, W, WK, DROP, m, i, j, k, c, out, line, scripts, nf, bad, endo, pats, body, used, names) {
  out = ""; scripts = ""; names = ""; used = name_is_used()
  for (g = 1; g <= SEG_N; g++) {
    m = load_seg(g, W, WK); split("", DROP); i = kw_skip(W, m); c = W[i]; body = SB[g]
    if (used && isin(c, "echo printf cat tee grep egrep fgrep rg sed")) names = names " " joinw(W, i + 1, m) " " body
    if (used == 1) {   # nothing is exempt, a name given as a search pattern included
    } else if (c == "echo" || c == "printf") {
      k = out_to_ignore(g)
      if (k == 1 || (k == 0 && SNEXT[g] == "|" && tee_to_ignore(g + 1))) for (j = i + 1; j <= m; j++) DROP[j] = 1
    } else if ((c == "cat" && i == m && out_to_ignore(g) == 1) || tee_to_ignore(g)) {
      # A body that runs something is also a segment of its own (see collect).
      if (SHK[g] == "heredoc") body = ""
    } else if (isin(c, "grep egrep fgrep rg")) {
      nf = 0; bad = 0; endo = 0; pats = 0; k = 0
      for (j = i + 1; j <= m && !bad; j++) {
        if (!endo && W[j] == "--") endo = 1
        else if (!endo && W[j] ~ /^-[a-zA-Z]*e$/ && W[j] !~ /[fABCmdD]/) { DROP[++j] = 1; pats = 1 }
        else if (!endo && (W[j] ~ /^-[rnilvwcoqshxzuEFGP]+$/ || W[j] ~ /^--(quiet|silent|line-number|ignore-case|fixed-strings|extended-regexp|line-regexp|word-regexp|count|invert-match|no-messages)$/)) continue
        else if (!endo && W[j] ~ /^-./) bad = 1
        else if (!k) k = j
        else { nf++; if (!is_ignore_file(W[j])) bad = 1 }
      }
      if (pats && k) { nf++; if (!is_ignore_file(W[k])) bad = 1 }
      else if (k) DROP[k] = 1
      # Without a file it filters what is piped in; the segment before it is judged itself.
      if (bad || (nf == 0 && SPREV[g] != "|")) split("", DROP)
    } else if (c == "sed") {
      # Deleting or replacing a line of an ignore file: the script names the secret, no more.
      nf = 0; k = 0; bad = 0
      for (j = i + 1; j <= m; j++) {
        if (W[j] ~ /^-[inrE]+$/ || W[j] == "") continue
        if (!k) k = j; else { nf++; if (!is_ignore_file(W[j])) bad = 1 }
      }
      if (k && nf && !bad && W[k] ~ /^(\/[^\/]*\/[dp]|s\/[^\/]*\/[^\/]*\/g?)$/) { DROP[k] = 1; scripts = scripts " " W[k] }
    }
    line = ""
    for (j = 1; j <= m; j++) if (!(j in DROP) && !(g in SSH && index(SSH[g], W[j]))) line = line " " quote_word(W[j])
    # An input file is read whatever the command is, so it is listed as a read of its own.
    for (k = 1; k <= SRN[g]; k++) {
      if (SRO[g, k] == "<" || SRO[g, k] == "<>") out = out "cat " quote_word(SRT[g, k]) "\n"
      else line = line " " SRO[g, k] " " quote_word(SRT[g, k])
    }
    if (body != "" && !(g in SSH)) line = line " " quote_word(body)
    if (SNEXT[g] == "|") line = line " |"
    out = out substr(line, 2) "\n"
  }
  if (used == 2) scripts = scripts " " names   # still exempt, but asked about
  gsub(/[\n\037]/, " ", scripts); gsub(/\037/, " ", names)
  printf "%s\037%s\037%s", scripts, names, out
}

# ---- mode "commit": what the command stages, and each commit with the paths it takes itself
#   add <dir> <flags> <path>…     commit <dir> <all>
function join_path(d, p) {
  if (p ~ /^~(\/|$)/) p = ENVIRON["HOME"] substr(p, 2)
  return (p ~ /^\//) ? p : d "/" p
}
function unknown_word(w, k) { return k == "x" || w ~ /[$`{\n]/ || index(w, "\001") || index(w, "\037") }
function commit_mode(   g, W, WK, m, i, j, k, c, s, a, ch, d, gd, unk, sp, STK, SU, flags, paths, whole, all, dry, endo) {
  d = ENVIRON["GW_CWD"]; sp = 0; unk = 0
  for (g = 1; g <= SEG_N; g++) {
    m = load_seg(g, W, WK); WRAP_XARGS = 0
    i = skip_wrappers(W, m, kw_skip(W, m)); c = (i <= m && !(g in SSH)) ? bname(W[i]) : ""
    if (c == "cd" || c == "pushd") {
      if (i < m && !unknown_word(W[i + 1], WK[i + 1]) && W[i + 1] !~ /^-/) d = join_path(d, W[i + 1])
      else unk = 1   # a folder this can't work out: look at everything instead
    } else if (c == "git") {
      gd = d; whole = 0
      s = git_subcommand(W, i, m)
      for (j = i + 1; j < s; j++) if (W[j] == "-C") { if (unknown_word(W[j + 1], WK[j + 1])) whole = 1; else gd = join_path(gd, W[j + 1]) }
      paths = ""; flags = ""; all = 0; dry = 0; endo = 0
      if (W[s] == "add" || W[s] == "stage" || W[s] == "commit") {
        for (j = s + 1; j <= m; j++) {
          a = W[j]
          if (!endo && a == "--") { endo = 1; continue }
          if (!endo && a ~ /^--/) {
            if (a ~ /^--pathspec-from-file/) { whole = 1; if (a !~ /=/) j++ }
            else if (W[s] == "commit") {
              if (a == "--all" || a ~ /^--(patch|interactive)$/) all = 1
              if (a ~ /^--(message|file|author|date|template|reuse-message|reedit-message|fixup|squash|cleanup|trailer)$/) j++
            }
            else if (a == "--all" || a == "--no-ignore-removal") flags = flags " -A"
            else if (a ~ /^--(update|patch|interactive|edit)$/) flags = flags " -u"
            else if (a == "--force") flags = flags " -f"
            else if (a == "--dry-run") dry = 1
            continue
          }
          if (!endo && a ~ /^-./) {
            for (k = 2; k <= length(a); k++) {
              ch = substr(a, k, 1)
              if (W[s] == "commit") {
                if (ch == "a" || ch == "p") all = 1
                if (index("mFCct", ch)) { if (k == length(a)) j++; break }
                if (index("Su", ch)) break
              }
              else if (ch == "A") flags = flags " -A"
              else if (index("upie", ch)) flags = flags " -u"
              else if (ch == "f") flags = flags " -f"
              else if (ch == "n") dry = 1
            }
            continue
          }
          if (unknown_word(a, WK[j])) whole = 1
          else paths = paths "\037" ((a ~ /^~\//) ? join_path(gd, a) : a)
        }
        if ((unk || WRAP_XARGS) && (W[s] != "commit" || paths != "")) whole = 1
        if (W[s] == "commit") {
          if (paths != "" || whole) printf "add\037%s\037%s\037%s\n", gd, whole ? "-A" : "", whole ? ":/" : substr(paths, 2)
          printf "commit\037%s\037%d\n", gd, all
        } else if (!dry && whole) printf "add\037%s\037-A%s\037:/\n", gd, (flags ~ /-f/) ? " -f" : ""
        else if (!dry && (paths != "" || flags ~ /-[Au]/)) printf "add\037%s\037%s\037%s\n", gd, substr(flags, 2), substr(paths, 2)
      }
      else if (W[s] == "update-index") printf "add\037%s\037-A\037:/\n", gd
    }
    if (SNEXT[g] == "(") { STK[++sp] = d; SU[sp] = unk }
    else if (SNEXT[g] == ")" && sp > 0) { d = STK[sp]; unk = SU[sp]; sp-- }
  }
}

# ---- mode "readonly": prints 1 when every segment is a command known only to read
function readonly_seg(g,   W, WK, m, i, j, c, op, s) {
  for (j = 1; j <= SRN[g]; j++) {
    op = SRO[g, j]
    if (op ~ /^</ || SRT[g, j] == "/dev/null" || (op == ">&" && SRT[g, j] ~ /^[0-9-]+$/)) continue
    return 0
  }
  if (g in SSH) return 1   # the command it is given follows as segments
  m = load_seg(g, W, WK); i = skip_wrappers(W, m, kw_skip(W, m))
  if (i > m) return 1
  c = lc(bname(W[i]))
  if (c == "tree") return !tree_writes(W, i, m)
  if (isin(c, SAFE_CMD) || isin(c, READONLY_CMD) || c == "[" || c == "[[") return 1
  if (isin(c, CONTENT_CMD) || c == "bat") return !content_writes(c, W, i, m)
  if (c == "find") { for (j = i + 1; j <= m; j++) if (W[j] ~ FIND_WRITES) return 0; return 1 }
  if (isin(c, "bash sh zsh")) return W[i + 1] == "-n"
  if (c == "gh") return isin(W[i + 1], "pr issue")   # changes GitHub, not files; asked about below
  if (c == "git") {
    s = git_subcommand(W, i, m)
    return !GIT_RISK && isin(W[s], "status log show diff rev-parse ls-files ls-tree rev-list blame cat-file grep check-ignore describe shortlog add commit") && !git_risky_args(W, s, m)
  }
  return 0
}
function readonly_mode(   g) {
  for (g = 1; g <= SEG_N; g++) if (!readonly_seg(g)) { print 0; return }
  print ((SEG_DEEP || ENV_ODD) ? 0 : 1)
}

# ---- local level: find remote invocations
function local_seg(W, WK, m, hb, hk, depth,    i, c, j, str, h, u) {
  WRAP_SHELL = 0
  i = skip_wrappers(W, m, 1)
  if (i > m) return
  c = lc(bname(W[i]))
  if (c == "ssh") { ssh_inv(W, m, i, hb, hk, depth); return }
  if (c == "scp" || c == "rsync") { copy_inv(W, m, i, c); return }
  if (c == "wp") {
    for (j = i + 1; j <= m; j++) if (W[j] ~ /^@./ || W[j] ~ /^--ssh=/) { invocation("wp-cli", joinw(W, i, m), classify_wp(W, i + 1, m, hb, hk, i)); return }
    return
  }
  if (isin(c, "mysql mariadb psql mongosh mongo redis-cli")) {
    h = db_host(W, i, m)
    if (!is_local_host(h)) invocation(c, joinw(W, i, m), classify_dbcli(W, i, m, "", hb, hk))
    return
  }
  if (isin(c, "bash sh zsh dash ksh su")) {
    str = shell_string(W, i, m, c == "su")
    if (SHS_FOUND) walk(str, "local", "", "", depth + 1)
    else if (!SHS_SCRIPT && (hk == "heredoc" || hk == "herestring")) walk(hb, "local", "", "", depth + 1)
    return
  }
  if (c == "eval") { walk(joinw(W, i + 1, m), "local", "", "", depth + 1); return }
  # Any other tool handed a remote database URI (Prisma, Drizzle, Knex, a script, …).
  for (j = 1; j <= m; j++) {
    u = W[j]; sub(/^[A-Za-z_][A-Za-z0-9_]*=/, "", u)
    if (u ~ /^(mongodb(\+srv)?|redis|rediss|postgres(ql)?|mysql|mariadb|mssql|sqlserver):\/\//) {
      split("", DBW); DBW[1] = "x"; DBW[2] = u; h = db_host(DBW, 1, 2)
      if (!is_local_host(h)) { invocation("database", joinw(W, 1, m), res_d("opaque", "runs " joinw(W, i, i + 2) " against a remote database")); return }
    }
  }
}
# Options that can't run anything or point ssh at another machine or config file.
function ssh_opt_ok(v,   k) {
  k = lc(v); sub(/^[ \t]+/, "", k)
  if (k ~ /[\n`$]/ || index(k, "\001")) return 0
  if (k ~ /^userknownhostsfile[ \t]*[= \t][ \t]*\/dev\/null$/) return 1
  if (!match(k, /^[a-z]+/)) return 0
  return isin(substr(k, 1, RLENGTH), "batchmode connecttimeout connectionattempts stricthostkeychecking serveraliveinterval serveralivecountmax port user identityfile identitiesonly loglevel requesttty compression addressfamily passwordauthentication pubkeyauthentication kbdinteractiveauthentication preferredauthentications numberofpasswordprompts controlmaster controlpath controlpersist")
}
function ssh_inv(W, m, i, hb, hk, depth,    j, a, p, ch, host, rt, cls, tunnel, v, bad, extra) {
  NSSH++
  j = i + 1; tunnel = 0; bad = ""; extra = ""
  while (j <= m) {
    a = W[j]
    if (a == "--") { j++; break }
    if (a !~ /^-./) break
    for (p = 2; p <= length(a); p++) {
      ch = substr(a, p, 1)
      if (index("LRDWNw", ch)) tunnel = 1
      if (index("FEIO", ch)) bad = "-" ch   # another config file, a log file, a library, a control command
      if (index("BbcDEeFIiJLlmOoPpQRSWw", ch)) {
        v = (p < length(a)) ? substr(a, p + 1) : W[++j]
        if (ch == "o" && !ssh_opt_ok(v)) bad = "-o " v
        if (index("oJl", ch)) extra = extra " " v
        break
      }
    }
    j++
  }
  host = (j <= m) ? W[j] : ""
  if (host == "") { CD = ""; invocation("ssh", "", "safe"); return }
  rt = (j < m) ? joinw(W, j + 1, m) : ""
  if (bad != "") cls = res_d("opaque", "ssh option " bad)
  else if (tunnel) cls = res_d("opaque", "ssh tunnel / port forward to " host)
  else if (rt == "" && (hk == "heredoc" || hk == "herestring")) cls = walk(hb, "remote", "", "", depth + 1)
  else if (rt == "") cls = res_d("opaque", (hk == "file" ? "ssh " host " < script file" : "interactive ssh session on " host))
  else cls = walk(rt, "remote", hb, hk, depth + 1)
  invocation("ssh", host extra " " expand(rt) " " hb, cls)
}
function is_remote_spec(a) { return a ~ /^[^\/]*:/ && a !~ /^[a-z]+:\/\// }
function copy_inv(W, m, i, c,    j, a, no, O, k, remote) {
  no = 0; split("", O)
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a ~ /^-/) {
      if (c == "scp" && a ~ /^-[cDFiJloPSX]$/) j++
      if (c == "rsync" && (a ~ /^-[eBfTM]$/ || a ~ /^--(exclude|include|rsh|filter|files-from|exclude-from|include-from|temp-dir|partial-dir|backup-dir|log-file|password-file|chmod|chown|rsync-path)$/)) j++
      continue
    }
    O[++no] = a
  }
  if (no == 0) return
  remote = 0
  for (k = 1; k <= no; k++) if (is_remote_spec(O[k])) remote = 1
  if (!remote) return
  if (is_remote_spec(O[no])) invocation(c, joinw(W, i, m), res_d("write", c " upload to " O[no]))
  else invocation(c, joinw(W, i, m), res_d("content", c " download from " O[1]))
}
function invocation(what, text, cls,    t, k, p, mk, prod, stg, pm, sm, tgt, d) {
  t = lc(text); prod = 0; stg = 0; pm = ""; sm = ""
  for (k = 1; k <= NM; k++) {
    mk = MV[k]
    while ((p = index(t, mk)) > 0) {
      if (MC[k] == "production") { prod = 1; if (pm == "") pm = mk } else { stg = 1; if (sm == "") sm = mk }
      t = substr(t, 1, p - 1) "\001" substr(t, p + length(mk))
    }
  }
  tgt = prod ? "production" : (stg ? "staging" : "unknown")
  if (cls == "safe") d = "none"
  else if (tgt == "production" && (cls == "write" || cls == "opaque")) d = "deny"
  else d = "ask"
  if (DRANK[d] > DRANK[BEST]) { BEST = d; B_WHAT = what; B_TGT = tgt; B_MK = prod ? pm : sm; B_CLS = cls; B_DET = CD }
}

# ---- remote level: classify one simple command
function remote_seg(W, WK, m, prev, hb, hk, out, depth,    i, j, c, c1) {
  WRAP_SHELL = 0; WRAP_XARGS = 0
  c1 = lc(bname(W[1]))
  if (c1 == "printenv" || (c1 == "env" && skip_wrappers(W, m, 1) > m)) return res("content", W, 1, m)
  if ((isin(c1, "export declare typeset") && (m == 1 || W[2] ~ /^-[a-z]*[px]/)) || (c1 == "set" && m == 1)) return res("content", W, 1, m)
  i = skip_wrappers(W, m, 1)
  if (i > m) return WRAP_SHELL ? shell_seg(W, m, i, hb, hk, depth, 1) : res_d("safe", "")
  for (j = i; j <= m; j++) if (WK[j] == "x") return res_d("write", "command substitution in: " joinw(W, i, m))
  if (out) return res_d("write", "output redirect: " joinw(W, i, m))
  c = lc(bname(W[i]))
  if (isin(c, NEUTRAL) || c == "[" || c == "[[") return res_d("safe", "")
  if (isin(c, "bash sh zsh dash ksh su")) return shell_seg(W, m, i, hb, hk, depth, 0)
  if (c == "eval") return walk(joinw(W, i + 1, m), "remote", "", "", depth + 1)
  if (isin(c, SAFE_CMD)) return res("safe", W, i, m)
  if (c == "find") {
    for (j = i + 1; j <= m; j++) if (W[j] ~ FIND_WRITES) return res("write", W, i, m)
    return res("safe", W, i, m)
  }
  if (isin(c, CONTENT_CMD)) {
    if (content_writes(c, W, i, m)) return res("write", W, i, m)
    # Filtering what came down the pipe, already judged, is safe; files of its own are not.
    return res((prev == "|" && hk != "file" && !WRAP_XARGS && !reads_files(c, W, i, m)) ? "safe" : "content", W, i, m)
  }
  if (c == "git") return classify_git(W, i, m)
  if (c == "wp" || c ~ /^wp-cli(\.phar)?$/) return classify_wp(W, i + 1, m, hb, hk, i)
  if (c ~ /^php[0-9.]*(-cli)?$/) return classify_php(W, i, m, hb, hk)
  if (c == "artisan") return classify_first(W, i + 1, m, i, ARTISAN_SAFE, ARTISAN_CONTENT)
  if (c == "craft") return classify_first(W, i + 1, m, i, CRAFT_SAFE, "")
  if (c == "eecli.php") return classify_first(W, i + 1, m, i, EE_SAFE, "")
  if (c == "drush") return classify_first(W, i + 1, m, i, DRUSH_SAFE, DRUSH_CONTENT)
  if (c == "composer" || c == "composer.phar") return classify_composer(W, i, m)
  if (isin(c, "npm pnpm yarn bun")) {
    for (j = i + 1; j <= m; j++) if (W[j] == "fix" || W[j] == "--fix") return res("write", W, i, m)
    return classify_first(W, i + 1, m, i, NPM_SAFE, "")
  }
  if (isin(c, "node deno python python3 ruby perl java go rustc cargo nginx apache2 httpd mysql_config")) {
    for (j = i + 1; j <= m; j++) if (!isin(W[j], "-v -V --version version -t -T")) return res("write", W, i, m)
    return res("safe", W, i, m)
  }
  if (c == "systemctl") return classify_first(W, i + 1, m, i, "status is-active is-enabled is-failed list-units list-timers list-unit-files show cat", "")
  if (c == "service") return res((W[i + 2] == "status" || W[i + 1] == "--status-all") ? "safe" : "write", W, i, m)
  if (isin(c, "docker podman docker-compose")) return classify_docker(W, i, m, c)
  if (c == "curl" || c == "wget") return classify_http(W, i, m, c)
  if (isin(c, "mysql mariadb psql mongosh mongo redis-cli")) return classify_dbcli(W, i, m, prev, hb, hk)
  if (isin(c, "mysqldump mariadb-dump pg_dump pg_dumpall mongodump mongoexport")) return res("content", W, i, m)
  if (c == "crontab") { for (j = i + 1; j <= m; j++) if (W[j] == "-l") return res("content", W, i, m); return res("write", W, i, m) }
  if (c == "sanity" || c == "strapi") return classify_first(W, i + 1, m, i, JSCMS_SAFE, "")
  return res("write", W, i, m)
}
function shell_seg(W, m, i, hb, hk, depth, wrapped,   str) {
  if (!wrapped) {
    str = shell_string(W, i, m, lc(bname(W[i])) == "su")
    if (SHS_FOUND) return walk(str, "remote", hb, hk, depth + 1)
    if (SHS_SCRIPT) return res_d("opaque", "runs a script file the guard cannot inspect: " joinw(W, i, m))
  }
  if (hk == "heredoc" || hk == "herestring") return walk(hb, "remote", "", "", depth + 1)
  return res_d("opaque", "shell reading commands from " (hk == "file" ? "a file" : "an interactive session"))
}
# First positional argument (after options) looked up in a safe list, then a content list.
# -v, -h and the like don't settle it: `artisan -v migrate` is verbose, not a version check.
function classify_first(W, j, m, ci, safe, content,   a) {
  for (; j <= m; j++) {
    a = W[j]
    if (a ~ /^-/) continue
    a = lc(a)
    if (a == "help" || isin(a, safe)) return res("safe", W, ci, m)
    if (content != "" && isin(a, content)) return res("content", W, ci, m)
    return res("write", W, ci, m)
  }
  return res("safe", W, ci, m)
}
function classify_git(W, i, m,   j, s, a, b, k) {
  j = git_subcommand(W, i, m)
  if (GIT_RISK || (j <= m && git_risky_args(W, j, m))) return res("write", W, i, m)
  if (j > m) return res("safe", W, i, m)
  s = lc(W[j])
  # Output that holds file contents. A diff or show that only lists files or counts doesn't.
  a = 0; b = 0
  for (k = j + 1; k <= m && W[k] != "--"; k++) {
    if (W[k] ~ /^(-p|-u|-c|-m|--cc|--dd|--pat.*|-U.*|--unified.*|-L.*|--binary|--word-diff.*|--color-words.*|--remerge-diff|--diff-merges.*)$/) a = 1
    if (W[k] ~ /^--(stat|shortstat|numstat|dirstat|summary|name-only|name-status|quiet)(=.*)?$/) b = 1
  }
  if (isin(s, "cat-file blame grep")) return res("content", W, i, m)
  if (s == "diff" || s == "show") return res((b && !a) ? "safe" : "content", W, i, m)
  if (a && isin(s, "log whatchanged stash reflog")) return res("content", W, i, m)
  if (isin(s, "status log rev-parse describe ls-files ls-tree shortlog rev-list merge-base fetch whatchanged count-objects version help")) return res("safe", W, i, m)
  if (s == "branch") {
    for (k = j + 1; k <= m; k++) {
      a = W[k]
      if (isin(a, "-d -D -m -M -c -C -f -u --delete --move --copy --force --set-upstream-to --unset-upstream --edit-description")) return res("write", W, i, m)
      if (isin(a, "--contains --no-contains --merged --no-merged --points-at --sort --format")) { k++; continue }
      if (a !~ /^-/) return res("write", W, i, m)
    }
    return res("safe", W, i, m)
  }
  if (s == "tag") {
    if (j == m) return res("safe", W, i, m)
    for (k = j + 1; k <= m; k++) if (isin(W[k], "-d -a -s -f -m -F -u --delete --annotate --sign --force")) return res("write", W, i, m)
    for (k = j + 1; k <= m; k++) if (isin(W[k], "-l --list")) return res("safe", W, i, m)
    return res("write", W, i, m)
  }
  if (s == "stash" || s == "worktree") return res(isin(lc(W[j + 1]), "list show") ? "safe" : "write", W, i, m)
  if (s == "reflog") { for (k = j + 1; k <= m; k++) if (isin(W[k], "expire delete")) return res("write", W, i, m); return res("safe", W, i, m) }
  if (s == "remote") { if (j == m) return res("safe", W, i, m); return res(isin(W[j + 1], "-v --verbose show get-url") ? "content" : "write", W, i, m) }
  if (s == "config") { for (k = j + 1; k <= m; k++) if (W[k] ~ /^--(get|get-all|get-regexp|get-urlmatch|list|show-origin)$/ || W[k] == "-l") return res("content", W, i, m); return res("write", W, i, m) }
  return res("write", W, i, m)
}
function classify_wp(W, j, m, hb, hk, ci,   k, a, np, P, k2, k3, sql) {
  # P[1..3] start as "" — gawk 5.2 double-frees an unset element passed to a function.
  np = 0; split("", P); P[1] = ""; P[2] = ""; P[3] = ""; sql = ""
  for (k = j; k <= m; k++) {
    a = W[k]
    if (a ~ /^--(require|exec)/) return res("write", W, ci, m)
    if (a ~ /^-/ || a ~ /^@/ || np >= 3) continue
    np++; P[np] = lc(a)
    if (np == 3) sql = a
  }
  if (np == 0 || P[1] == "help") return res("safe", W, ci, m)
  if (P[1] == "db" && P[2] == "query") {
    if (sql != "") return classify_sql(sql, W, ci, m)
    if (hk == "heredoc" || hk == "herestring") return classify_sql(hb, W, ci, m)
    return res_d("opaque", "wp db query reading SQL from " (hk == "file" ? "a file" : "stdin"))
  }
  if (isin(P[1], "eval eval-file shell")) return res("write", W, ci, m)
  if (isin(P[1], WP_WRITE) || isin(P[2], WP_WRITE) || isin(P[3], WP_WRITE)) return res("write", W, ci, m)
  k2 = P[1] " " P[2]; k3 = k2 " " P[3]
  if (index(WP_SAFE, "|" k3 "|") || index(WP_SAFE, "|" k2 "|")) return res("safe", W, ci, m)
  if (index(WP_CONTENT, "|" k3 "|") || index(WP_CONTENT, "|" k2 "|") || P[1] == "wc") return res("content", W, ci, m)
  return res("write", W, ci, m)
}
function classify_php(W, i, m, hb, hk,   j, a, b) {
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (isin(a, "-l --syntax-check")) return res("safe", W, i, m)
    if (isin(a, "-v --version -m --modules --ini")) { if (j == m) return res("safe", W, i, m); continue }
    if (a == "-i" || a == "--info") return res("content", W, i, m)
    if (a ~ /^-(r|a|B|R|E|F|S|t)/ || a ~ /^--(run|interactive|server)/) return res("write", W, i, m)
    if (a ~ /^-[dcz]$/) { j++; continue }
    if (a == "-f") { j++; break }
    if (a ~ /^-/) continue
    break
  }
  if (j > m) return res("write", W, i, m)
  b = lc(bname(W[j]))
  if (b ~ /^wp(-cli(\.phar)?)?$/) return classify_wp(W, j + 1, m, hb, hk, i)
  if (b == "artisan") return classify_first(W, j + 1, m, i, ARTISAN_SAFE, ARTISAN_CONTENT)
  if (b == "craft") return classify_first(W, j + 1, m, i, CRAFT_SAFE, "")
  if (b == "eecli.php") return classify_first(W, j + 1, m, i, EE_SAFE, "")
  if (b == "composer" || b == "composer.phar") return classify_composer(W, j, m)
  return res("write", W, i, m)
}
function classify_composer(W, i, m,   j, a, np) {
  np = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a ~ /^-/) continue
    a = lc(a)
    if (isin(a, "show info outdated validate diagnose licenses why depends why-not prohibits audit check-platform-reqs status fund search suggests list help")) return res("safe", W, i, m)
    if (a == "config") return res("content", W, i, m)
    return res("write", W, i, m)
  }
  return res("safe", W, i, m)
}
function classify_docker(W, i, m, c,   j, a, s) {
  s = ""
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a ~ /^-/) continue
    a = lc(a)
    if (s == "" && a == "compose" && c != "docker-compose") { s = "compose"; continue }
    if (isin(a, "ps images version info top port ls stats")) return res("safe", W, i, m)
    if (isin(a, "logs inspect config")) return res("content", W, i, m)
    return res("write", W, i, m)
  }
  return res("safe", W, i, m)
}
function classify_http(W, i, m, c,   j, k, a, ch, v, body, out, vals) {
  # Short options run together (-sXDELETE), so they are read letter by letter; these take a value.
  vals = (c == "curl") ? "AbcCdDeEFHKmoPQrtTuUwxXyYz" : "aABDeiIlOoPQRtTUwX"
  body = 1; out = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (a !~ /^-./) continue
    if (a ~ /^--/) {
      if (a ~ /^--(data|form|upload-file|json|post-data|post-file|body-data|body-file|method|config|quote|prequote|postquote|cookie-jar|dump-header|trace|stderr|libcurl|etag-save|remote-name|output-dir|execute|input-file|append-output|save-cookies)/) return res("write", W, i, m)
      if (a == "--request") { if (!isin(lc(W[++j]), "get head")) return res("write", W, i, m) }
      else if (a == "--head" || a == "--spider") body = 0
      else if (a ~ /^--output(-document|-file)?(=|$)/) {
        v = (a ~ /=/) ? substr(a, index(a, "=") + 1) : W[++j]
        if (v == "/dev/null") { if (a !~ /^--output-file/) body = 0 }
        else if (v == "-") out = 1
        else return res("write", W, i, m)
      }
      continue
    }
    for (k = 2; k <= length(a); k++) {
      ch = substr(a, k, 1)
      if (c == "wget" && ch == "n") { k++; continue }   # -nv, -nc, -nd, …
      if (index("dFT", ch) || (c == "curl" && index("OKQ", ch)) || (c == "wget" && index("ei", ch))) return res("write", W, i, m)
      if (ch == "I" && c == "curl") body = 0
      if (!index(vals, ch)) continue
      v = (k < length(a)) ? substr(a, k + 1) : W[++j]
      if (ch == "X" && !isin(lc(v), "get head")) return res("write", W, i, m)
      if (index(c == "curl" ? "ocD" : "Ooa", ch)) {
        if (v == "/dev/null") { if (ch == (c == "curl" ? "o" : "O")) body = 0 }
        else if (v == "-") { if (ch == "O") out = 1 }
        else return res("write", W, i, m)
      }
      break
    }
  }
  if (c == "wget" && body) return res(out ? "content" : "write", W, i, m)
  return res(body ? "content" : "safe", W, i, m)
}
function classify_dbcli(W, i, m, prev, hb, hk,   c, j, a, q, found) {
  c = lc(bname(W[i])); q = ""; found = 0
  for (j = i + 1; j <= m; j++) {
    a = W[j]
    if (c == "psql") {
      if (a == "-c" || a == "--command") { q = q ";" W[j + 1]; found = 1; j++; continue }
      if (a ~ /^--command=/) { q = q ";" substr(a, 11); found = 1; continue }
      if (a == "-f" || a ~ /^--file/) return res_d("opaque", "psql running a SQL file")
    } else if (c == "mongosh" || c == "mongo") {
      if (a == "--eval") { return classify_mongo(W[j + 1], W, i, m) }
      if (a ~ /\.js$/) return res_d("opaque", c " running a script file")
    } else if (c == "redis-cli") {
      if (a ~ /^-[hpanu]$/ || a ~ /^--(user|pass|tls|cacert)$/) { j++; continue }
      if (a ~ /^-/ || a ~ /^redis/) continue
      a = lc(a)
      if (isin(a, "ping info dbsize ttl pttl type exists strlen llen scard zcard hlen memory latency slowlog client time lastsave role config")) return res(a == "config" ? "content" : "safe", W, i, m)
      if (isin(a, "get mget hget hgetall hmget lrange smembers zrange keys scan hscan sscan zscan getrange monitor")) return res("content", W, i, m)
      return res("write", W, i, m)
    } else {
      if (a == "-e" || a == "--execute") { q = q ";" W[j + 1]; found = 1; j++; continue }
      if (a ~ /^--execute=/) { q = q ";" substr(a, 11); found = 1; continue }
      if (a ~ /^-e./) { q = q ";" substr(a, 3); found = 1; continue }
    }
  }
  if (found) return classify_sql(q, W, i, m)
  if (c == "mongosh" || c == "mongo") {
    if (hk == "heredoc" || hk == "herestring") return classify_mongo(hb, W, i, m)
    return res_d("opaque", "interactive " c " session")
  }
  if (c == "redis-cli") return res_d("opaque", "interactive redis-cli session")
  if (hk == "heredoc" || hk == "herestring") return classify_sql(hb, W, i, m)
  if (hk == "file" || prev == "|") return res_d("opaque", c " reading SQL from a file or pipe")
  return res_d("opaque", "interactive " c " session")
}
function classify_sql(sql, W, i, m,   t, n, S, k, st, all) {
  t = lc(sql)
  gsub(Q1 "[^" Q1 "]*" Q1, "''", t); gsub(/"[^"]*"/, "\"\"", t)
  gsub(/\/\*[^*]*\*+([^\/*][^*]*\*+)*\//, " ", t); gsub(/--[^\n]*/, " ", t); gsub(/[\n\t\r]/, " ", t)
  if (t ~ SQL_WRITE) return res_d("write", "SQL: " sql)
  n = split(t, S, ";"); all = 1
  for (k = 1; k <= n; k++) {
    st = S[k]; sub(/^ +/, "", st); sub(/ +$/, "", st)
    if (st == "") continue
    if (st !~ SQL_SAFE) all = 0
  }
  return res_d(all ? "safe" : "content", "SQL: " sql)
}
function classify_mongo(js, W, i, m,   t) {
  t = lc(js)
  if (t ~ /(insert|update|delete|remove|replace|drop|create|rename|bulkwrite|findandmodify|findoneand|save|shutdown|grant|revoke|runcommand|eval|adminc)/) return res_d("write", "mongo: " js)
  if (t ~ /^[ ;]*((db\.)?[a-z0-9_.]*(count|countdocuments|estimateddocumentcount|stats|getcollectionnames|listcollections|version|serverstatus|hostinfo)\(\)?[^;]*[ ;]*)+$/ || t ~ /^[ ;]*show (dbs|collections|databases)[ ;]*$/) return res_d("safe", "mongo: " js)
  return res_d("content", "mongo: " js)
}

{ S = S (NR > 1 ? "\n" : "") $0 }
END {
  Q1 = sprintf("%c", 39)
  RANK["safe"] = 0; RANK["content"] = 1; RANK["write"] = 2; RANK["opaque"] = 3
  DRANK["none"] = 0; DRANK["ask"] = 1; DRANK["deny"] = 2
  SED_EDIT = "^(/[^/]*/[dp]|s/[^/]*/[^/]*/g?)$"
  NEUTRAL = "cd pushd popd true false exit : sleep echo printf test umask wait shopt set export unset alias local readonly return"
  SAFE_CMD = "ls ll pwd whoami id groups hostname uptime date df du free uname which type whereis stat file wc readlink realpath basename dirname nproc lscpu lsb_release md5sum sha1sum sha224sum sha256sum sha384sum sha512sum shasum b2sum cksum tty locale getconf"
  CONTENT_CMD = "cat head tail less more grep egrep fgrep zgrep zcat bzcat xzcat rg ag ack awk gawk mawk sed cut sort uniq strings xxd od hexdump tac nl jq yq diff cmp base64 column fold fmt tr paste join comm journalctl dmesg last lastlog who w ps pgrep top htop lsof netstat ss history"
  READONLY_CMD = "cd pushd popd pwd true false exit : sleep echo printf test wait return for select case esac in done fi } break continue type shellcheck md5"
  FIND_WRITES = "^-(delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)$"
  WP_WRITE = "add update delete set create remove patch reset flush activate deactivate install uninstall toggle run import export generate regenerate clean optimize repair replace search-replace migrate push pull rename edit save enable disable dismiss destroy spam unspam trash untrash approve unapprove recount assign revoke grant upgrade update-db convert empty duplicate move scaffold truncate prune reset-password"
  WP_SAFE = "|core version|core is-installed|core verify-checksums|core check-update|plugin list|plugin status|plugin is-active|plugin is-installed|plugin path|plugin get|plugin verify-checksums|plugin search|theme list|theme status|theme is-active|theme is-installed|theme path|theme get|theme search|cli version|cli info|cli check-update|cli alias list|cli has-command|cron event list|cron schedule list|cron test|site list|rewrite list|language core list|language core is-installed|language plugin list|language plugin is-installed|language theme list|role list|role exists|cap list|sidebar list|widget list|menu list|menu location list|post-type list|post-type get|taxonomy list|taxonomy get|maintenance-mode status|maintenance-mode is-active|db size|db tables|db check|db prefix|db columns|cache type|package list|package path|super-admin list|config path|config has|config is-true|"
  WP_CONTENT = "|option get|option list|option pluck|config get|config list|user list|user get|user meta|user session list|user list-caps|post list|post get|post meta|post term list|term list|term get|term meta|comment list|comment get|comment meta|transient get|transient list|db search|site option|network meta|menu item list|cache get|user application-password list|"
  ARTISAN_SAFE = "list about help env route:list migrate:status schedule:list event:list"
  ARTISAN_CONTENT = "config:show model:show"
  CRAFT_SAFE = "help migrate/history project-config/diff queue/info plugin/list update/info"
  EE_SAFE = "list help"
  DRUSH_SAFE = "status st core:status version updatedb:status updbst pm:list pml watchdog:list"
  DRUSH_CONTENT = "config:get cget sql:query sqlq php:eval ev state:get"
  NPM_SAFE = "ls list ll outdated view info why explain doctor audit version"
  JSCMS_SAFE = "versions version help debug projects dataset documents"
  SQL_WRITE = "(^|[^a-z0-9_])(insert|update|delete|drop|alter|truncate|create|grant|revoke|merge|replace[ ]+into|rename|call|load|handler|lock|flush|kill|optimize|repair|purge|reset|shutdown|install|uninstall|prepare|execute|do|set[ ]+(global|persist|password|session)|into[ ]+(outfile|dumpfile)|copy)([^a-z0-9_]|$)"
  SQL_SAFE = "^(show|describe|desc|explain|use|select[ ]+(count[ ]*\\(|database[ ]*\\([ ]*\\)|version[ ]*\\([ ]*\\)|@@|now[ ]*\\(|current_user|user[ ]*\\(|connection_id|1$|1[ ]))"
  NM = 0
  nr = split(ENVIRON["RG_MARKERS"], R, "\n")
  for (k = 1; k <= nr; k++) { if (R[k] == "") continue; p = index(R[k], "\t"); NM++; MC[NM] = substr(R[k], 1, p - 1); MV[NM] = substr(R[k], p + 1) }
  for (a = 1; a <= NM; a++) for (b = a + 1; b <= NM; b++) if (length(MV[b]) > length(MV[a])) { t = MV[a]; MV[a] = MV[b]; MV[b] = t; t = MC[a]; MC[a] = MC[b]; MC[b] = t }
  BEST = "none"; NSSH = 0; NSUBS = 0; ENV_ODD = 0
  gsub(/\r/, "", S)
  mode = ENVIRON["GW_MODE"]
  if (mode != "remote") {
    SEG_N = 0; SEG_DEEP = 0; WRAP_XARGS = 0
    VARS["HOME"] = ENVIRON["HOME"]; VARS["PWD"] = ENVIRON["GW_CWD"]
    if (ENVIRON["CLAUDE_PROJECT_DIR"] != "") VARS["CLAUDE_PROJECT_DIR"] = ENVIRON["CLAUDE_PROJECT_DIR"]
    collect(S, 0)
    if (mode == "ignore") ignore_mode(); else if (mode == "commit") commit_mode(); else readonly_mode()
    exit
  }
  walk(S, "local", "", "", 0)
  printf "%s\037%s\037%s\037%s\037%s\037%s\037%d\n", BEST, B_WHAT, B_TGT, B_MK, B_CLS, clip(B_DET), NSSH
}
AWK
# A failure (awk missing, or crashing) must reach the caller: with no answer nothing is cleared, so
# callers exit 3 and the developer is asked.
guard_awk() { GW_MODE="$1" LC_ALL=C awk "$GUARD_AWK" 2>/dev/null; }

# strip_data_heredocs — drop the bodies of quoted heredocs (<<'EOF', <<"EOF") that cat or tee
# writes to a file. The shell doesn't expand a quoted heredoc and cat/tee don't run it, so its
# words are file contents, not paths or commands: `cat > x.conf <<'EOF'` holding
# "Bash(gh auth token:*)" is a config line, not a token print. Kept: unquoted heredocs ($(…)
# runs), heredocs piped on (cat <<'EOF' | bash), and any fed to an interpreter (python3 - <<'EOF'
# can open files). The credential-shape check below still reads the full command.
strip_data_heredocs() {
  awk '
    BEGIN { q = sprintf("%c", 39) }
    skip != "" {
      t = $0
      if (dash) sub(/^\t+/, "", t)
      if (t == skip) skip = ""
      next
    }
    {
      print
      if (match($0, "<<-?[ \t]*[" q "\"][A-Za-z_][A-Za-z0-9_]*[" q "\"]")) {
        pre = substr($0, 1, RSTART - 1)
        tag = substr($0, RSTART, RLENGTH)
        post = substr($0, RSTART + RLENGTH)
        # The segment that owns the << must start with cat or tee; the quotes before the tag must
        # balance; nothing after it may pipe on or feed a process substitution.
        nq = gsub(q, q, pre); nd = gsub("\"", "\"", pre)
        if (pre ~ /(^|[;&|])[ \t]*(cat|tee)[ \t][^;&|]*$/ && nq % 2 == 0 && nd % 2 == 0 \
            && post !~ /[|]|[<>]\(/) {
          dash = (tag ~ /^<<-/)
          gsub("^<<-?[ \t]*[" q "\"]|[" q "\"]$", "", tag)
          skip = tag
        }
      }
    }'
}
cmd_scan="$(printf '%s\n' "$cmd" | strip_data_heredocs)"
[[ -n "$cmd_scan" ]] || cmd_scan="$cmd"
# Fail closed: a command that also runs something (cat > run.sh <<'EOF' … EOF; bash run.sh)
# may execute what the heredoc wrote, so then nothing is stripped.
_runs_re='(^|[;&|(`[:space:]])(bash|sh|zsh|dash|ksh|fish|source|\.|eval|exec|python[0-9.]*|node|deno|bun|perl|ruby|php|osascript|make|npm|npx|pnpm|yarn|composer)([[:space:]]|$)|(^|[;&|(`])[[:space:]]*\.{1,2}/'
# tr, here and below: bash 3.2 needs tens of seconds to replace text in a long command.
_scan_flat="$(lower "$cmd_scan" | tr '\n' ';')"
if [[ "$cmd_scan" != "$cmd" ]] && [[ "$_scan_flat" =~ $_runs_re ]]; then
  cmd_scan="$cmd"
fi
lc="$(lower "$cmd_scan" | tr '\n' ';')"

m() { [[ "$lc" =~ $1 ]]; }

# --- ai-config.allow: the developer's own list --------------------------------
# A command that names it (quotes and backslashes dropped, so ai-config.al''low counts, and a
# glob such as ai-config.* or *.allow that could reach it) may only read it, or move it between
# working tree, index and history with git. Every other form is denied: Claude never changes
# which files the guard treats as ordinary. A commit message in a quoted heredoc is data, and
# so is one that a lone cat or tee writes, or quoted text echo or printf adds to a notes file.
_al_raw="$(lower "$cmd")"
_al_one="$(lower "$cmd_scan")"
if [[ "$cmd_scan" != "$cmd" && "$_al_one" != *$'\n'* && "$_al_one" =~ ^[[:space:]]*(cat|tee)[[:space:]][^\;\&\|\`\$\(\)]*$ ]]; then
  _al_raw="$_al_one"
fi
_al_flat="$(printf '%s' "$_al_raw" | tr -d "\"'\\\\")"
if [[ "$_al_flat" == *"$ALLOW_FILE"* || "$_al_flat" =~ ai-config\.[a-z]*[*?[] || "$_al_flat" =~ [*?]\.?allow ]]; then
  _al_check="$_al_raw"
  _al_first="${_al_raw%%$'\n'*}"
  _al_hd_re="^[[:space:]]*git[[:space:]]+commit[^;&|<>]*[[:space:]]-f[[:space:]]+-[[:space:]]*<<-?[[:space:]]*['\"]([a-z_][a-z0-9_]*)['\"][[:space:]]*$"
  if [[ "$_al_raw" == *$'\n'* && "$_al_first" =~ $_al_hd_re ]]; then
    _al_tag="${BASH_REMATCH[1]}"
    _al_check="${_al_first%%<<*}"
    _al_in=1
    while IFS= read -r _al_line; do
      if [[ $_al_in == 1 ]]; then
        [[ "${_al_line#"${_al_line%%[![:space:]]*}"}" == "$_al_tag" ]] && _al_in=0
        continue
      fi
      _al_check+=$'\n'"$_al_line"
    done <<< "${_al_raw#*$'\n'}"
    [[ $_al_in == 1 ]] && _al_check="$_al_raw"   # unterminated: judge the whole command
  fi
  # Quoted text becomes @, so a target that is partly quoted can't pass for a plain name.
  _al_check="$(printf '%s' "$_al_check" | sed -E "s/'[^']*'/@/g; s/\"[^\"]*\"/@/g")"
  _al_check="$(printf '%s' "$_al_check" | sed -E '/ai-config/!s#^([[:space:]]*(echo|printf)[[:space:]][^;&|<>]*)>{1,2}[[:space:]]*[a-z0-9_./-]+\.(md|mdx|txt|rst|log)[[:space:]]*$#\1#')"
  # Output thrown away or merged (2>/dev/null, >/dev/null, 2>&1) writes nothing.
  _al_check="$(printf '%s' "$_al_check" | sed -E 's#(^|[[:space:]])[0-9]?>{1,2}[[:space:]]*/dev/null([[:space:];&|]|$)#\1\2#g; s#(^|[[:space:]])[0-9]?>&[0-9]([[:space:];&|]|$)#\1\2#g')"
  _al_check="${_al_check//$'\n'/;}"
  _al_read_re='^(cat|head|tail|less|more|wc|grep|egrep|fgrep|rg|diff|ls|stat|file|jq|echo|printf|pwd|cd|gh[[:space:]]+(pr|issue)[[:space:]]+(create|edit|comment|view|list)|git[[:space:]]+(add|status|diff|log|show|commit|blame|ls-files))([[:space:]][^<>`$()]*)?$'
  IFS=$'\037' read -ra _al_segs <<< "$(printf '%s' "$_al_check" | sed -E 's/[;&|]+/'$'\037''/g')"
  for _al_seg in ${_al_segs[@]+"${_al_segs[@]}"}; do
    _al_seg="${_al_seg#"${_al_seg%%[![:space:]]*}"}"; _al_seg="${_al_seg%"${_al_seg##*[![:space:]]}"}"
    [[ -n "$_al_seg" ]] || continue
    if ! [[ "$_al_seg" =~ $_al_read_re ]] || [[ "$_al_seg" == *--output* ]]; then
      decide deny "$ALLOW_REASON"
    fi
  done
  # A redirection or substitution anywhere (even one sed's quote-stripping hid) writes or runs.
  [[ "$_al_check" =~ [\<\>\`]|\$\( ]] && decide deny "$ALLOW_REASON"
fi

# Start of a command segment (including inside quotes, e.g. bash -c "git push"),
# allowing env assignments and wrappers (sudo, xargs…).
S='(^|[;&|({`"'"'"']|\$\()[[:space:]]*(([a-z_][a-z0-9_]*=("[^"]*"|'"'[^']*'"'|[^[:space:]]*)|sudo|command|exec|time|nohup|xargs|do|then|else|elif|if|while|until|!)[[:space:]]+)*'
# `git` plus any global options before the subcommand (git -C dir push).
# Package runners that fetch and run a CLI (npx -y wrangler@4 …), and the noslop skill's Cloudflare
# helper, which hands wrangler its token: a deploy through either must still be seen as a deploy.
R='((npx|bunx|pnpm[[:space:]]+(dlx|exec)|yarn[[:space:]]+dlx)([[:space:]]+-[^[:space:]]*)*[[:space:]]+)?'
CF_HELPER='[^[:space:]]*cloudflare\.sh[[:space:]]+wrangler'
G='git([[:space:]]+(-c|--git-dir|--work-tree)[[:space:]]+[^[:space:]]+|[[:space:]]+--?[a-z][a-z-]*(=[^[:space:]]+)?)*[[:space:]]+'

# --- Tracked config files that must stay committable ------------------------
# EE's system/user/config/config.php is a secret path, but unlike .env it is tracked:
# every EE upgrade rewrites it and the upgrade is not shipped until it is committed.
# These git subcommands only move a file between working tree, index and remote, and
# never print it, so a path named only as their argument is exempt. Anything that shows
# content (cat, git diff/show/log -p, add -p, status -v) still hits the checks below.
GIT_STAGE_RE="${S}${G}(add|commit|status|restore|reset|rm|push)([[:space:]]+[^;&|<>\`\$]*)?"
GIT_SHOWS_CONTENT_RE='[[:space:]](-[a-z]*[piv][a-z]*|--patch|--interactive|--verbose|--edit)([[:space:]]|$)'

# git_stage_only <lowercased token> — true when every mention of the token is an
# argument to a GIT_STAGE_RE subcommand that cannot print it.
git_stage_only() {
  local tok="$1" rest="$lc" seg
  [[ "$tok" =~ $TRACKED_CONFIG_RE ]] || return 1
  while [[ "$rest" =~ $GIT_STAGE_RE ]]; do
    seg="${BASH_REMATCH[0]}"
    [[ "$seg" =~ $GIT_SHOWS_CONTENT_RE ]] && return 1
    rest="${rest/"$seg"/ }"
  done
  [[ "$rest" != *"$tok"* ]]
}
STAGE_ONLY_TOKS=" "

# --- Secrets referenced from the shell --------------------------------------
# bare_word_exists <name> — a file by that name in the session's folder, the hook's own
# folder, or any folder the command cds into (relative to the session folder).
_bw_cwd="$(json_field .cwd)"
_bw_dirs=("$PWD" "${_bw_cwd:-$PWD}")
_bw_rest="$cmd"
_bw_re='(^|[;&|(])[[:space:]]*cd[[:space:]]+([^;&|()[:space:]]+)'
while [[ "$_bw_rest" =~ $_bw_re ]]; do
  _d="${BASH_REMATCH[2]//[\"\']/}"
  case "$_d" in "~"*) _d="$HOME${_d#\~}" ;; esac
  case "$_d" in /*) _bw_dirs+=("$_d") ;; *) _bw_dirs+=("${_bw_cwd:-$PWD}/$_d") ;; esac
  _bw_rest="${_bw_rest#*"${BASH_REMATCH[0]}"}"
done

# find_excluded_only <token> <command text> — true when every mention of the token is a path
# find leaves out (-not -path X, ! -path X). Judged per segment, so the same words after another
# command, inside \( … \) or negated twice don't count.
find_excluded_only() {
  local tok="$1" rest="$2" seg out="" neg q star find_re='^[[:space:]]*(sudo[[:space:]]+)?find[[:space:]]'
  [[ "$rest" == *"$tok"* && "$rest" =~ (-not|!)[[:space:]]+-path ]] || return 1
  rest="$(printf '%s' "${rest//\\\*/*}" | tr '\n;&|()`<>' ';;;;;;;;;' | tr -s '[:space:]' ' ')"
  while IFS= read -r -d ';' seg; do
    if [[ "$seg" =~ $find_re ]]; then
      seg="$seg "
      for neg in '-not' '\!' '!'; do for q in '' "'" '"'; do for star in '' '*'; do
        seg="${seg//" $neg -path $q$tok$star$q "/ __excluded__ }"
      done; done; done
      [[ "$seg" =~ (-not|!)[[:space:]]__excluded__ ]] && return 1
    fi
    out+="$seg;"
  done <<< "$rest;"
  [[ "$out" != *"$tok"* ]]
}

# excluded_only <token> <command text> — true when every mention of the token is the value
# of a search exclusion (grep --exclude=/--exclude-dir=, rg -g/--glob/--iglob '!…'): the
# command never opens that file, so neither the name check nor the content scan applies.
excluded_only() {
  find_excluded_only "$1" "$2" && return 0
  local tok="$1" rest="$2" flag q search_re='(^|[;&|(`[:space:]])(grep|egrep|fgrep|zgrep|rg|ag|ack)([[:space:]]|$)'
  # Only for a search tool that honours these flags, and never once "--" ends the options
  # (after it, "--exclude=x" is just a file name).
  [[ "$rest" =~ $search_re ]] || return 1
  # A name with its quotes removed may not appear as written, which isn't an exclusion.
  [[ "$rest" == *"$tok"* ]] || return 1
  [[ "$rest" =~ [[:space:]]--([[:space:]]|$) ]] && return 1
  for flag in "--exclude=" "--exclude " "--exclude-dir=" "--exclude-dir " "-g !" "--glob=!" "--glob !" "--iglob=!" "--iglob !"; do
    for q in "" "'" '"'; do rest="${rest//"$flag$q$tok"/ }"; done
    rest="${rest//"$flag'!$tok"/ }"; rest="${rest//"$flag\"!$tok"/ }"
  done
  for q in "'" '"'; do rest="${rest//"-g $q!$tok"/ }"; rest="${rest//"--glob=$q!$tok"/ }"; rest="${rest//"--glob $q!$tok"/ }"; done
  [[ "$rest" != *"$tok"* ]]
}

bare_word_exists() {
  local d
  for d in "${_bw_dirs[@]}"; do [[ -e "$d/$1" ]] && return 0; done
  # Case-insensitive filesystems: tokens are lowercased, the file may not be.
  local f found=1
  shopt -s nocasematch
  for d in "${_bw_dirs[@]}"; do
    for f in "$d"/*; do [[ "${f##*/}" == "$1" ]] && { found=0; break 2; }; done
  done
  shopt -u nocasematch
  return $found
}

# lc_paths — the command with each grep/rg/sed pattern or script argument blanked: in
# `grep -n '^\.git' f` or `sed 's/credentials/x/' f` the first argument is a pattern, and the
# files come after it. Not when the pattern is read from a file (-f, --file), and an argument
# the parser can't place stays in, so a misparse can only over-match.
lc_paths="$lc"
# pattern_arg_blankable <tool> <options text> <argument> — true only when the argument is surely
# a pattern or a plain substitution: every option before it is a known on/off flag (anything
# that takes a value, like rg -g/-t/--pre, grep -e/-f/-d/--include X, keeps it in), and a sed
# script is one s/…/…/ with no w or e flag (r, w, e and the rest can read or run files).
# Lowercased input: -E reads as -e here, which only keeps more in (fails closed).
pattern_arg_blankable() {
  local tool="$1" opts="$2" arg="$3" o prev=""
  # shellcheck disable=SC2086
  for o in $opts; do
    if [[ "$prev" =~ ^-[abcm]$ && "$o" =~ ^[0-9]+$ ]]; then prev=""; continue; fi
    prev="$o"
    case "$tool" in
      sed)
        [[ "$o" =~ ^(-[inrus]+|--in-place(=[^[:space:]]*)?|--quiet|--silent|''|\"\")$ ]] || return 1 ;;
      *)
        [[ "$o" =~ ^-[rnilvwcoqshxzu]+$ || "$o" =~ ^-[abcm]$ \
           || "$o" =~ ^--(colou?r(=[a-z]+)?|line-number|ignore-case|recursive|count|files-with-matches|files-without-match|extended-regexp|fixed-strings|word-regexp|invert-match|no-filename|with-filename|hidden|no-ignore|smart-case|only-matching|quiet|no-messages|null|(include|exclude|exclude-dir)=[^[:space:]]+)$ ]] || return 1 ;;
    esac
  done
  [[ "$prev" =~ ^-[abcm]$ ]] && return 1
  if [[ "$tool" == sed ]]; then
    local script="${arg#[\'\"]}"; script="${script%[\'\"]}"
    [[ "$script" =~ ^[0-9,\$]*s/[^/]*/[^/]*/[gip0-9]*$ ]] || return 1
  fi
  return 0
}
_pat_re="${S}(grep|egrep|fgrep|rg|ag|ack|sed)((([[:space:]]+-[a-z][a-z-]*(=[^[:space:]]*)?)|([[:space:]]+-[abcm][[:space:]]+[0-9]+)|([[:space:]]+-i[[:space:]]+(''|\"\")))*)[[:space:]]+('[^']*'|\"[^\"]*\"|[^-[:space:];&|'\"][^[:space:];&|'\"]*)"
_guard=0
while [[ "$lc_paths" =~ $_pat_re ]] && (( _guard++ < 20 )); do
  # ${S} has its own groups, so take the pattern argument as the last group, and the tool and
  # options from the matched text itself.
  _full="${BASH_REMATCH[0]}"; _arg="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"
  [[ "$_full" =~ (grep|egrep|fgrep|rg|ag|ack|sed) ]]; _tool="${BASH_REMATCH[1]}"
  _opts="${_full%"$_arg"}"
  if ! pattern_arg_blankable "$_tool" "${_opts#*"$_tool"}" "$_arg"; then
    _new="${_full/"$_tool"/"${_tool}_"}"
  else
    _new="${_full%"$_arg"}"; _new="${_new/"$_tool"/"${_tool}_"} __pattern__"
  fi
  lc_paths="${lc_paths/"$_full"/"$_new"}"
done

# --- Commits: nothing secret goes into git history ---------------------------
US=$'\037'
check_commit() {
  m "${S}${G}commit([[:space:]]|$)" || return 0
  _dir="$(json_field .cwd)"; _dir="${_dir:-${CLAUDE_PROJECT_DIR:-$PWD}}"
  # What the same command stages first isn't in the index yet, so it is worked out here.
  _recs="$(printf '%s' "$cmd" | GW_CWD="$_dir" guard_awk commit)" || exit 3
  _cdre='(^|[;&|(])[[:space:]]*cd[[:space:]]+([^;&|()[:space:]]+)'
  if [[ "$cmd" =~ $_cdre ]]; then
    _d="${BASH_REMATCH[2]//[\"\']/}"; case "$_d" in "~"*) _d="$HOME${_d#\~}" ;; esac
    case "$_d" in /*) _dir="$_d" ;; *) _dir="$_dir/$_d" ;; esac
  fi
  if [[ "$cmd" =~ git[[:space:]]+-C[[:space:]]+([^[:space:];&|]+) ]]; then
    _d="${BASH_REMATCH[1]//[\"\']/}"; case "$_d" in /*) _dir="$_d" ;; *) _dir="$_dir/$_d" ;; esac
  fi
  _all=0
  m "commit([[:space:]]+[^;&|]*)?[[:space:]](-[b-z]*a[a-z]*|--all)([[:space:]]|$)" && _all=1
  COMMIT_DECISION=""
  _adds="$(grep "^add$US" <<< "$_recs")"
  _commits="$(grep "^commit$US" <<< "$_recs")"
  if [[ -z "$_commits" ]]; then
    # A commit the parser couldn't place: check the folder found above, and everything in it
    # when the command also stages something.
    _commits="commit$US$_dir$US$_all"
    m "${S}${G}(add|stage|update-index)([[:space:]]|$)" && _adds="add$US$_dir$US-A$US:/"
  fi
  while IFS="$US" read -r _ _cdir _call; do
    [[ "$_all" == 1 ]] && _call=1
    commit_check "$_cdir" "$_call" "$_adds"
    [[ -n "$COMMIT_DECISION" ]] && decide "$COMMIT_DECISION" "$COMMIT_REASON"
  done <<< "$_commits"
}

# Naming a secret file in an ignore file (echo .env >> .gitignore) or looking it up there
# (grep .env .gitignore) doesn't read it. IGN_REST is the command without those mentions, one
# segment per line; a name still in it is used some other way. IGN_USED holds the names when
# another command takes them (… | tee -a .gitignore | xargs cat): then nothing is exempt.
IGNORE_FILE='(^|[[:space:]/;&|"'"'"'])\.(git|docker|prettier|eslint|npm|stylelint)?ignore([[:space:];&|)"'"'"']|$)|\.gitattributes'
IGN_REST="" IGN_EDITS="" IGN_USED="" ign_edit=""
if m "$IGNORE_FILE"; then
  _ign="$(printf '%s' "$cmd" | guard_awk ignore)" || exit 3
  if [[ "$_ign" == *$'\037'* ]]; then
    IGN_EDITS="$(lower "${_ign%%$'\037'*}")"
    _ign="${_ign#*$'\037'}"
    IGN_USED="$(lower "${_ign%%$'\037'*}")"
    IGN_REST="$(lower "${_ign#*$'\037'}") "
  fi
fi

secret=""
while IFS= read -r tok; do
  [[ -n "$tok" ]] || continue
  if is_secret_path "$tok"; then
    if [[ -n "$IGN_REST" && "$IGN_REST" != *"$tok"* ]]; then
      [[ "$IGN_EDITS" == *"$tok"* ]] && ign_edit="$tok"
      STAGE_ONLY_TOKS+="$tok "
      continue
    fi
    # json.dump(…) in `python3 -c "…"`: a method call, not a file. Only a dotted identifier
    # (no leading dot, no slash), only called, and only inside an interpreter's inline code:
    # under zsh `cat .env(N)` is a glob qualifier, a real read.
    if [[ "$tok" =~ ^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)+$ ]]; then
      _tok_re="${tok//./\\.}"
      _inline_re="(python[0-9.]*|node|deno|bun|ruby|perl|php)[[:space:]]+(-[a-z]+[[:space:]]+)*-[ce][[:space:]]*(\"[^\"]*|'[^']*)(^|[^a-z0-9_.])${_tok_re}\("
      _rest="${lc_paths//"$tok("/}"
      [[ "$lc_paths" =~ $_inline_re && "$_rest" != *"$tok"* ]] && continue
    fi
    # The same call in a program given to an interpreter as a quoted heredoc (python3 - <<'EOF').
    if [[ "$tok" =~ ^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)+$ && "$_rest" != *"$tok"* ]]; then
      [[ -n "${_hd_outside+x}" ]] || _hd_outside="$(printf '%s\n' "$cmd" | drop_heredocs)" || _hd_outside="$cmd"
      _hd_flat="$(lower "$_hd_outside" | tr '\n' ';')"
      _hd_re="(^|[;&|])[[:space:]]*(python[0-9.]*|node|deno|bun|ruby|perl|php)([[:space:]]+-)?[[:space:]]*<<-?[[:space:]]*['\"][a-z_]"
      _sh_re='(^|[^a-z0-9_.])((ba|z|da|k|fi)?sh|eval|source)([^a-z0-9_]|$)'
      [[ "$_hd_flat" != *"$tok"* && "$_hd_flat" =~ $_hd_re && "${_hd_flat#*<<}" != *"<<"* && ! "$_hd_flat" =~ $_sh_re ]] && continue
    fi
    # A bare word ("credentials", "secrets") is prose in an echo or a commit message far more
    # often than a file name: only an existing file by that name counts. Key names still do.
    if [[ "$tok" != */* && "$tok" != *.* ]] && ! bare_word_exists "$tok" \
       && [[ ! "$tok" =~ ^id_(rsa|dsa|ecdsa|ed25519)(\.pub)?$ ]]; then
      continue
    fi
    if git_stage_only "$tok"; then
      STAGE_ONLY_TOKS+="$tok "
      continue
    fi
    # A search that EXCLUDES the file (grep --exclude='.env*', rg -g '!*.sql') never opens it.
    excluded_only "$tok" "$lc" && continue
    # `ssh -i ~/.ssh/key` and `mysql --defaults-extra-file=~/.mysql-site.cnf` use a credential
    # file without printing it; only that exact argument is exempt.
    if [[ "$lc" =~ ${S}(ssh|scp|sftp)[[:space:]] && "$lc" == *"-i $tok"* ]]; then
      _rest="${lc/"-i $tok"/}"
      [[ "$_rest" != *"$tok"* ]] && continue
    fi
    for _flag in "--defaults-extra-file=" "--defaults-file="; do
      if [[ "$lc" == *"$_flag$tok"* ]]; then
        _rest="${lc/"$_flag$tok"/}"
        [[ "$_rest" != *"$tok"* ]] && continue 2
      fi
    done
    # `ddev export-db --file=backups/x.sql.gz` writes a new dump and never prints it (the
    # DDEV relay refuses an existing file), so the --file argument is exempt the same way.
    if [[ "$lc" =~ ${S}ddev[[:space:]]+export-db([[:space:]]|$) ]]; then
      for _flag in "--file=" "--file " "-f "; do
        if [[ "$lc" == *"$_flag$tok"* ]]; then
          _rest="${lc//"$_flag$tok"/}"
          [[ "$_rest" != *"$tok"* ]] && continue 2
        fi
      done
    fi
    secret="$tok"
    break
  fi
done <<EOF
$(printf '%s\n%s' "$lc_paths" "$IGN_USED" | tr -c 'a-z0-9._/~*@+:%-' '\n')
EOF

# Each may follow a wrapper (env, nice, timeout 5 …) or be given by its path (/bin/cat).
_wrap='((env|nice|sudo|doas|timeout|gtimeout|stdbuf|caffeinate|ionice|setsid|nohup|time|command|exec|builtin|noglob|nocorrect|xargs|busybox|toybox)([[:space:]]+(-[^[:space:];&|]*|[0-9.]+[smhd]?|[a-z_][a-z0-9_]*=[^[:space:];&|]*))*[[:space:]]+)*([a-z0-9_.~-]*/)*'
# Tools, then the languages and words that also stand in program code (see _not_files).
_tools="cat|zcat|gzcat|bzcat|xzcat|zless|zmore|zgrep|gunzip|unzip|less|more|head|tail|bat|batcat|nl|tac|strings|xxd|od|hexdump|base64|grep|egrep|fgrep|rg|ag|ack|cut|sort|uniq|diff|cmp|jq|yq|cp|scp|rsync|curl|wget|nc|ncat|openssl|gpg|vi|vim|nvim|nano|emacs|pbcopy|xclip|tee|zip|tar|rev|fold|pr|column|colrm|paste|expand|unexpand|fmt|iconv|join|comm|shuf|split|csplit|look|dd|tr|m4|install|ditto|pax|cpio|tsort|ptx|ed|ex|view|vimdiff|sdiff|diff3|colordiff|delta|hd|hexyl|most|glow|lolcat|pygmentize|highlight|textutil|say|base32|basenc|uuencode|xzgrep|bzgrep|zegrep|zfgrep|zstdcat|zstdgrep|lzcat|lz4cat|lzgrep|bunzip2|unxz|7z|sqlite3|mapfile|readarray|g(cat|head|tail|nl|tac|od|grep|sed|cut|sort|uniq|cp|fold|pr|paste|expand|fmt|join|comm|shuf|split|dd|tr|base64)"
_langs="source|\.|awk|gawk|sed|code|open|python|python3|node|deno|php|ruby|perl|export|dotenv|echo|printf|eval|read|mawk|nawk|bun|lua|tclsh|osascript|print"
READ_VERBS="${S}${_wrap}(${_tools}|${_langs})([[:space:]<>;&|)]|$)|${S}${G}[^;&|]*--no-index"
# The ones that are rarely anything but a command, wherever the word stands (sudo -u me cat x).
READ_WORDS='[gz]?cat|[bx]zcat|tac|[g]?(head|tail|nl|od|sed|sort|cut)|less|more|bat|strings|xxd|hexdump|base64|[efgz]?grep|rg|awk|gawk|mawk|nawk|jq|yq|cp|scp|rsync'
# A command name the shell works out: $c x, ca$@t x, /bin/c?t x, =cat x (zsh), `echo cat` x.
# A wildcard on its own is no name: SELECT COUNT(*).
_nc="[^][:space:];&|()<>=[{\"']"
_odd_name="${S}(${_nc}*[\$\`]|${_nc}*[a-z/]${_nc}*[*?{[]|[*?]+[a-z]|[{][a-z./]+,|=[a-z])"

# The command's words as the shell reads them, without heredoc bodies.
_glob_lost=""
_glob_src="$(printf '%s\n' "$cmd" | drop_heredocs)" || _glob_lost=1
_shell_words="$(printf '%s\n' "$_glob_src" | shell_words)"
_unquoted="$(printf '%s' "$lc" | tr -d "\"'\\\\")"   # tr: bash 3.2 is slow at this on long text
# names_reader — a command that prints files, also when its name is quoted (c"a"t, $'cat').
names_reader() {
  m "$READ_VERBS" || [[ "$_unquoted" =~ $READ_VERBS || "$cmd" == *"\$'"* || "$cmd" == *'$"'* ]]
}
# reads_file — the same, or a name the shell works out, or one standing anywhere as a word.
reads_file() {
  names_reader || [[ "$lc" =~ $_odd_name ]] \
    || LC_ALL=C grep -qixE "[GL](.*/)?($READ_WORDS)" <<< "$_shell_words"
}

if [[ -n "$secret" ]]; then
  TEMPLATE_COPY="${S}cp[[:space:]]+(-[a-z]+[[:space:]]+)*[^[:space:]]*\.(example|sample|template|dist)[[:space:]]+[^[:space:]]*\.env[^[:space:];&|]*[[:space:]]*($|[;&|])"
  EXISTENCE_ONLY="${S}(ls|test|\[|stat|file|touch|chmod|chown)([[:space:]]|$)"

  # With an ignore file in the command, judge only the segments that use the name, unless a
  # variable, a substitution or xargs could carry it into another one.
  _ref="$lc"
  if [[ -n "$IGN_REST" ]]; then
    _ref="$IGN_REST"
    [[ "$IGN_REST" =~ [\$\`]|(^|[^a-z])xargs ]] || _ref="$(grep -F -e "$secret" <<< "$IGN_REST")"
    _ref="${_ref//$'\n'/;}"
  fi
  ref_m() { [[ "$_ref" =~ $1 ]]; }

  if ref_m "$TEMPLATE_COPY"; then
    decide ask "This copies a template over '${secret}' and would overwrite existing secrets. Confirm it is intended."
  elif ref_m "$READ_VERBS" || { [[ -z "$IGN_REST" ]] && names_reader; }; then
    decide deny "Blocked by ai-config safety guard: '${secret}' $SECRET_REASON"
  elif ref_m "$EXISTENCE_ONLY" && ! ref_m '[|>]|\$\(|`'; then
    :
  else
    check_commit   # staging it and committing at once is denied, not asked about
    decide ask "This command references '${secret}', which may contain secrets. Confirm it will not read or expose secret values."
  fi
fi

# --- Secrets inside files the command would read ----------------------------
# The checks above match on the path. This one opens the file. Tokens come from the
# original command, not the lowercased copy, so paths survive on a case-sensitive
# filesystem. Every file is scanned; a command naming too many to check is denied.
if reads_file; then
  # `cd dir; cat x` reads dir/x. A relative name is scanned as written and under every
  # directory the command cds into (fail closed: which one applies depends on order).
  CD_DIRS=()
  _rest="$cmd" _cur=""
  _cd_re='(^|[;&|(])[[:space:]]*cd[[:space:]]+([^;&|()[:space:]]+)'
  while [[ "$_rest" =~ $_cd_re ]]; do
    _d="${BASH_REMATCH[2]//[\"\']/}"
    case "$_d" in "~"*) _d="$HOME${_d#\~}" ;; esac
    case "$_d" in /*) _cur="$_d" ;; *) _cur="${_cur:+$_cur/}$_d" ;; esac
    CD_DIRS+=("$_cur")
    _rest="${_rest#*"${BASH_REMATCH[0]}"}"
  done
  too_many() {
    decide deny "Blocked by ai-config safety guard: this command names more files than can be checked for credentials at once. Splitting it into smaller commands, or a narrower wildcard, is fine: each file is then checked."
  }
  SCAN_LIST=() seen_files=$'\n' reached=$'\n'
  # add_scan_file <path> [reached] — "reached" marks a file the command doesn't name as
  # written (a wildcard, a quoted name), which the path check above can't have seen.
  add_scan_file() {
    [[ -f "$1" ]] || return 0
    # A program given by its path (/usr/local/bin/node x.js) is run, not read, and can be larger
    # than all that may be scanned. Compiled ones only: the scan passes over those anyway.
    if [[ "$1" == */bin/* && -x "$1" ]] \
       && [[ "$(LC_ALL=C head -c 512 -- "$1" 2>/dev/null | LC_ALL=C tr -d '\000' | wc -c)" -lt "$(LC_ALL=C head -c 512 -- "$1" 2>/dev/null | wc -c)" ]]; then
      return 0
    fi
    # Marked even when already listed: grep -v .env .en* names it first as the pattern.
    [[ -z "${2:-}" || "$reached" == *$'\n'"$1"$'\n'* ]] || reached+="$1"$'\n'
    [[ "$seen_files" != *$'\n'"$1"$'\n'* ]] || return 0
    seen_files+="$1"$'\n'
    SCAN_LIST+=("$1")
    [[ ${#SCAN_LIST[@]} -le $SCAN_MAX_NAMED ]] || too_many
  }
  # add_glob_files <word> — every file the wildcard reaches. Denied when that takes more than
  # about 4 seconds over the whole command: a hook that times out lets the command run.
  _glob_start=$SECONDS
  add_glob_files() {
    local g pid="" ended=""
    while IFS= read -r -t 2 g; do
      case "$g" in
        "//pid "*) pid="${g#//pid }" ;;
        //end) ended=1; break ;;
        *) if [[ ${#SCAN_LIST[@]} -ge $SCAN_MAX_NAMED ]]; then break; fi
           add_scan_file "$g" reached ;;
      esac
      [[ $((SECONDS - _glob_start)) -lt 4 ]] || break
    done < <(expand_glob "$1")
    [[ -z "$ended" ]] || return 0
    [[ "$pid" =~ ^[0-9]+$ ]] && kill "$pid" 2>/dev/null
    too_many
  }
  # Each word below starts with G (the shell expands its wildcards) or L (a literal name).
  # A shell given a string or a heredoc (bash -c "cat *.log") expands what is inside it too.
  _inner="" _strings="" _not_files='^G$' _inner_re='(^|[^a-z0-9_.-])(bash|sh|zsh|dash|ksh|ash|fish|busybox|eval|source)([^a-z0-9_.-]|$)|(^|[;&|({`])[[:space:]]*\.[[:space:]]'
  # These are ordinary words too, so they count only where a command name goes.
  _runs_re='(^|[;&|({`!]|[[:space:]](then|do|else)[[:space:]])[[:space:]]*(([a-z0-9_./-]*/)?(sudo|doas|env|nohup|time|nice|exec|command|builtin|timeout|caffeinate)[[:space:]]([^;&|]*[[:space:]])?|[a-z_][a-z0-9_]*=[^[:space:]]*[[:space:]]+)*([a-z0-9_./-]*/)?(trap|su|runuser|watch|script|parallel|flock|at|batch|screen|tmux|entr|expect|hyperfine|ddev[[:space:]]+exec|(npx|npm|pnpm|yarn)[[:space:]]([^;&|]*[[:space:]])?(-c|--call))([[:space:]=]|$)'
  _code_re='(^|[^a-z0-9_.-])([gmn]?awk|python[0-9.]*|perl[0-9.]*|ruby|node|deno|bun|php|lua|tclsh|osascript|sed|vim?|nvim|ex)([^a-z0-9_.-]|$)'
  # What it calls to run something or list files; backticks only where they run a command.
  _opens_re='(system|popen|shell_exec|passthru|exec[a-z]*|spawn[a-z]*|check_output|subprocess\.[a-z_]+|i?glob|glob\.[a-z]+)[[:space:]]*\(|getline|do shell script|(perl|ruby|php)[^a-z].*(`[a-z/]+[[:space:]][^`]*[*?]|qx|%x|<[^>;[:space:]]*[*?])|(vim?|ex)[[:space:]].*![a-z]'
  # Names are compared without their quotes, and also as the shell decodes them.
  _flat="$(lower "$_glob_src" | tr '\n' ';' | tr -d "\"'\\\\")"
  _cooked="$(lower "$_shell_words" | sed 's/^.//' | tr '\n' ' ')"
  if [[ "$_flat" =~ $_inner_re || "$_cooked" =~ $_inner_re || "$_flat" =~ $_runs_re ]]; then
    _inner="$cmd"
    # The string's own words, with the quotes inside it resolved: bash -c 'cat .e"n"v'.
    _strings="$(printf '%s\n' "$_shell_words" | sed 's/^.//' | grep '[[:space:]]' | shell_words)"
  elif [[ "$_flat" =~ $_code_re && "$(lower "$cmd")" =~ $_opens_re ]]; then
    # Python, awk, Perl … that runs a command or lists files itself. A lone * is
    # multiplication there far more often than a wildcard, unless something reads it.
    _inner="$cmd"
    if [[ -z "$_glob_lost" && "$_glob_src" != *'$('* && "$_glob_src" != *'`'* && "$_shell_words" != *Uopen ]] \
       && [[ ! "$(tr '\n' ';' <<< "$_al_flat")" =~ ($READ_WORDS|$_tools)[[:space:]]([^\;\&\|]*[[:space:]])?[*/]*[*]|glob[a-z.]*\([^\)]*[*]|\<[*] ]]; then
      _not_files='^G[*/]*$'
    fi
  elif [[ -n "$_glob_lost" ]]; then
    _inner="$cmd"
  elif [[ "$_glob_src" == *'$('* || "$_glob_src" == *'`'* || "$_shell_words" == *Uopen ]]; then
    _inner="$_glob_src"   # "$(cat *.log)" expands inside its double quotes
  fi
  [[ "$_shell_words" != *'$'* ]] || _strings+=$'\n'"$(printf '%s\n%s\n' "$_shell_words" "$_strings" | fill_variables)"
  [[ $'\n'"$_strings"$'\n' != *$'\nUmany\n'* ]] || too_many
  while IFS= read -r tok; do
    _kind="${tok:0:1}" tok="${tok:1}"
    [[ -n "$tok" ]] || continue
    _as=""
    case "$_kind" in g) _kind=G _as=reached ;; l) _kind=L _as=reached ;; esac
    [[ $((SECONDS - _glob_start)) -lt 6 ]] || too_many
    _path="${tok//\$\{HOME\}/$HOME}"
    _path="${_path//\$HOME/$HOME}"
    # shellcheck disable=SC2088  # a literal ~ from the command text, expanded here
    case "$_path" in "~"|"~/"*) _path="$HOME${_path#\~}" ;; esac
    # Most words of a long command name no file. Pass over them before the slower checks.
    if [[ "$_kind" != G || "$_path" != *[*?[\{]* ]]; then
      _hit=""
      [[ -f "$_path" ]] && _hit=1
      if [[ -z "$_hit" && "$_path" != /* ]]; then
        for _d in ${CD_DIRS[@]+"${CD_DIRS[@]}"}; do [[ -f "$_d/$_path" ]] && { _hit=1; break; }; done
      fi
      [[ -n "$_hit" ]] || continue
    fi
    [[ "$cmd" == *"$tok"* ]] || _as=reached
    # Both of these look for the name in the raw text, so they can't speak for one spelled
    # another way there.
    if [[ -z "$_as" ]]; then
      [[ "$STAGE_ONLY_TOKS" == *" $(lower "$tok") "* ]] && continue
      excluded_only "$tok" "$cmd" && continue
    fi
    tok="$_path"
    _words="$tok"
    if [[ "$_kind" == G && "$tok" == *"{"*"}"* ]]; then _words="$tok"$'\n'"$(expand_braces "$tok")" || too_many; fi
    while IFS= read -r _w; do
      _cands=("$_w")
      if [[ "$_w" != /* ]]; then
        for _d in ${CD_DIRS[@]+"${CD_DIRS[@]}"}; do _cands+=("$_d/$_w"); done
      fi
      for _f in "${_cands[@]}"; do
        if [[ "$_w" == "$tok" ]]; then add_scan_file "$_f" "$_as"; else add_scan_file "$_f" reached; fi
        [[ "$_kind" == G && "$_f" == *[*?[]* ]] || continue
        add_glob_files "$_f"
      done
    done <<< "$_words"
  done <<EOF
$({ printf '%s\n' "$cmd" | tr -c 'A-Za-z0-9._/~*@+:%-' '\n' | sed 's/^/L/'
    printf '%s\n' "$_shell_words" "$_strings"
    [[ -z "$_inner" ]] || printf '%s\n' "$_inner" | tr ' \t;&|()<>`="'"'" '\n' | sed 's/^/G/' \
      | grep -vE -e "$_not_files"
  } | LC_ALL=C awk 'length($0) > 1 && !seen[$0]++')
EOF

  if [[ "$reached" != $'\n' ]]; then
    while IFS= read -r _f; do
      [[ $((SECONDS - _glob_start)) -lt 6 ]] || too_many
      [[ -n "$_f" ]] && is_secret_path "$_f" \
        && decide deny "Blocked by ai-config safety guard: this command would read '${_f##*/}', which $SECRET_REASON"
    done <<< "$(lower "$reached")"
  fi

  if [[ ${#SCAN_LIST[@]} -gt 0 ]]; then
    # One pass over all the files picks out those with a word worth the full scan, so a
    # wildcard over a source folder stays quick. If that pass fails, every file gets the scan.
    _paths=()
    for _f in "${SCAN_LIST[@]}"; do
      [[ -r "$_f" ]] || continue
      case "$_f" in /*|./*) _paths+=("$_f") ;; *) _paths+=("./$_f") ;; esac
    done
    if [[ ${#_paths[@]} -gt 0 ]]; then
      _total=$(wc -c "${_paths[@]}" 2>/dev/null | tail -1 | awk '{print $1}')
      [[ "$_total" =~ ^[0-9]+$ && "$_total" -le "$SCAN_MAX_TOTAL_BYTES" ]] || too_many
      _hot="$(SECRET_ANCHORS_RE="$SECRET_ANCHORS_RE" LC_ALL=C awk '
        BEGIN { re = ENVIRON["SECRET_ANCHORS_RE"] }
        FILENAME != last { last = FILENAME; hit = 0 }
        !hit && tolower($0) ~ re { print FILENAME; hit = 1 }' "${_paths[@]}" 2>/dev/null)" \
        || _hot="$(printf '%s\n' "${_paths[@]}")"
      scanned=0
      while IFS= read -r _f; do
        [[ -n "$_f" ]] || continue
        scanned=$((scanned + 1))
        [[ $scanned -le $SCAN_MAX_FILES ]] || too_many
        scan_msg="$(secret_scan "$_f")"
        case $? in
          0) decide deny "Blocked by ai-config safety guard: '${_f#./}' contains ${scan_msg}. $SCAN_TAIL" ;;
          2) decide deny "Blocked by ai-config safety guard: '${_f#./}' ${scan_msg}. $SCAN_BIG_TAIL" ;;
        esac
      done <<< "$_hot"
    fi
  fi
fi

# --- Commands that print a credential ----------------------------------------
# gh auth token, a Keychain lookup with -w, op read … put the secret itself on stdout.
# Inside $( ) the value usually flows into another command (GH_TOKEN=$(gh auth token) gh api),
# which is fine, unless that command echoes it.
PRINTS_SECRET_RE="${S}(gh[[:space:]]+auth[[:space:]]+token|security[[:space:]]+find-(generic|internet)-password([[:space:]][^;&|]*)?[[:space:]]-[a-z]*[wg]([[:space:]]|$)|op[[:space:]]+read[[:space:]]|op[[:space:]]+document[[:space:]]+get[[:space:]]|op[[:space:]]+signin[^;&|]*--raw|op[[:space:]]+item[[:space:]]+get[^;&|]*--reveal|aws[[:space:]]+configure[[:space:]]+(get|export-credentials)|gcloud[[:space:]]+auth[[:space:]]+(application-default[[:space:]]+)?print-(access|identity)-token|heroku[[:space:]]+auth:token|doppler[[:space:]]+(secrets([[:space:]]+(get|download)|[[:space:]]*($|[;&|>])|[[:space:]]+--?[a-z-]*(plain|raw|json|only-names=false))|configure[[:space:]]+get|configs[[:space:]]+tokens[[:space:]]+create|run[[:space:]][^;&|]*(--command[= ][\"']?[[:space:]]*(env|printenv)|--[[:space:]]+(env|printenv)([[:space:]]|$)))|vault[[:space:]]+(kv[[:space:]]+get|read)[[:space:]]|${G}credential[[:space:]]+fill|npm[[:space:]]+token[[:space:]]+create|bw[[:space:]]+(get[[:space:]]+(password|item|notes|totp|attachment)|list[[:space:]]+items|export)|bws[[:space:]]+(secret|secrets)[[:space:]]+(get|list))"
if m "$PRINTS_SECRET_RE"; then
  _top="$lc"
  # No exemption for op document get --out-file: /dev/stdout, a later cat, or a second call
  # can still print it. Claude never fetches a stored document; the developer does.
  # A commit message describing such a command is prose, not a call. Its -m strings are
  # removed first; then a heredoc is dropped only when it directly follows -F - / --file=- on
  # the git commit line, outside quotes, and its terminator line is found. Otherwise every line
  # is kept (fail closed). Anything chained after the commit still counts.
  if m "${S}${G}commit([[:space:]]|$)"; then
    _top="$(lower "$cmd" | sed -E "s/(-m|--message)[[:space:]]*(\"[^\"]*\"|'[^']*')/ /g" | awk '
      function quotes_balanced(s,   d, q) { d = gsub(/"/, "&", s); q = gsub(/\047/, "&", s); return (d % 2 == 0 && q % 2 == 0) }
      hd { body = body $0 "\n"; if ($0 == term) { hd = 0; body = "" } ; next }
      {
        print
        # Only when git commit -F - is the line'"'"'s first command (optionally after cd … &&),
        # the heredoc marker ends the line, and it is the line'"'"'s only "<<". A "<<-" heredoc
        # (tab-indented terminator) gets no exemption: its end can differ from ours.
        tmp = $0
        if (gsub(/<</, "&", tmp) == 1 && match($0, /^[ \t]*(cd[ \t]+[^;&|<]*&&[ \t]*)?git([ \t]+-c[ \t]+[^ \t;&|<]+)*[ \t]+commit[ \t][^;&|<]*(-f|--file)[ \t]*=?[ \t]*-[ \t]*<<[ \t]*["\047]?[a-z_][a-z0-9_]*["\047]?[ \t]*$/)) {
          pre = $0
          sub(/<<.*/, "", pre)
          if (quotes_balanced(pre)) {
            term = substr($0, RSTART, RLENGTH); sub(/.*<<-?[ \t]*["\047]?/, "", term); sub(/["\047]$/, "", term)
            hd = 1; body = ""
          }
        }
      }
      END { if (hd) printf "%s", body }' | tr '\n' ';')"
  fi
  while [[ "$_top" =~ \$\([^()]*\) ]]; do _top="${_top/"${BASH_REMATCH[0]}"/ }"; done
  _top="$(printf '%s' "$_top" | sed 's/`[^`]*`/ /g')"
  if [[ "$_top" =~ $PRINTS_SECRET_RE ]] || [[ "$_top" =~ ${S}(echo|printf|print|cat|tee)([[:space:]]|$) ]]; then
    decide deny "Blocked by ai-config safety guard: this command prints a credential (token, password or key) into the transcript (Safety Guardrail #1). Pass it straight to the command that needs it instead, e.g. GH_TOKEN=\$(gh auth token) gh api …, or ask the developer to run it themselves."
  fi
fi

# --- Recursive searches that would return lines from secret files -----------
# The command is split with Python's shlex (quotes, -e, --include, rg -g '!x'): one line per
# recursive search, fields as search_leak takes them.
IFS= read -r -d '' SEARCH_PY <<'PY' || true
import os, shlex, sys
cmd, cwd = sys.argv[1], sys.argv[2]
try:
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=';&|()')
    lex.whitespace_split = True
    toks = list(lex)
except ValueError:
    sys.exit(0)
segs, cur = [], []
for t in toks:
    if t and set(t) <= set(';&|()'):
        segs.append(cur); cur = []
    else:
        cur.append(t)
segs.append(cur)
US = '\x1f'
d = cwd
# options that take a value, per tool family
GREP_SHORT, GREP_LONG = set('efmABCdD'), {'--regexp', '--file', '--max-count', '--after-context',
    '--before-context', '--context', '--include', '--exclude', '--exclude-dir', '--exclude-from',
    '--label', '--directories', '--devices', '--binary-files', '--group-separator'}
RG_SHORT, RG_LONG = set('efgtTmABCMjErd'), {'--regexp', '--file', '--glob', '--iglob', '--type',
    '--type-not', '--max-count', '--after-context', '--before-context', '--context', '--max-columns',
    '--threads', '--encoding', '--replace', '--max-depth', '--type-add', '--sort', '--sortr',
    '--colors', '--pre', '--pre-glob', '--ignore-file', '--path-separator', '--engine'}
for s in segs:
    while s and (s[0] in ('sudo', 'command', 'exec', 'time', 'nohup', 'xargs', 'env')
                 or ('=' in s[0] and s[0].split('=', 1)[0].replace('_', 'a').isalnum())):
        s = s[1:]
    if not s:
        continue
    c = os.path.basename(s[0])
    if c == 'cd':
        if len(s) > 1:
            d = os.path.normpath(os.path.join(d, os.path.expanduser(s[1])))
        continue
    if c not in ('grep', 'egrep', 'fgrep', 'zgrep', 'rg', 'ag', 'ack'):
        continue
    grepish = c in ('grep', 'egrep', 'fgrep', 'zgrep')
    short, long_ = (GREP_SHORT, GREP_LONG) if grepish else (RG_SHORT, RG_LONG)
    rec = not grepish
    fixed = c == 'fgrep'
    icase = False
    hidden = c == 'ack' or grepish
    noignore = c == 'ack' or grepish
    pats, pos, inc, exc, excdir, patfile, u = [], [], [], [], [], False, 0
    args, i = s[1:], 0
    endopts = False
    while i < len(args):
        a = args[i]; i += 1
        if endopts or not a.startswith('-') or a == '-':
            pos.append(a); continue
        if a == '--':
            endopts = True; continue
        if a.startswith('--'):
            name, eq, val = a.partition('=')
            if name in long_ and not eq:
                val = args[i] if i < len(args) else ''; i += 1
            if name == '--recursive' or name == '--dereference-recursive': rec = True
            elif name in ('--fixed-strings',): fixed = True
            elif name in ('--ignore-case',): icase = True
            elif name == '--regexp': pats.append(val)
            elif name == '--file': patfile = True
            elif name == '--include': inc.append(val)
            elif name == '--exclude': exc.append(val)
            elif name == '--exclude-dir': excdir.append(val)
            elif name in ('--glob', '--iglob'):
                if val.startswith('!'): exc.append(val[1:]); excdir.append(val[1:])
                else: inc.append(val)
            elif name in ('--hidden',): hidden = True
            elif name in ('--no-ignore', '--no-ignore-vcs', '--skip-vcs-ignores'): noignore = True
            elif name in ('--unrestricted',): hidden = noignore = True
            elif name == '--directories' and val == 'recurse': rec = True
            continue
        j = 1
        while j < len(a):
            ch = a[j]; j += 1
            if ch in short:
                val = a[j:] if j < len(a) else (args[i] if i < len(args) else '')
                if j >= len(a): i += 1
                j = len(a)
                if ch == 'e': pats.append(val)
                elif ch == 'f': patfile = True
                elif ch == 'g' and not grepish:
                    if val.startswith('!'): exc.append(val[1:]); excdir.append(val[1:])
                    else: inc.append(val)
                elif ch == 'd' and grepish and val == 'recurse': rec = True
                continue
            if grepish and ch in 'rR': rec = True
            elif ch == 'F': fixed = True
            elif ch == 'i': icase = True
            elif ch == 'u' and not grepish: u += 1
            elif ch == '.' and not grepish: hidden = True
    if not rec:
        continue
    if u >= 1: noignore = True
    if u >= 2: hidden = True
    if not pats and not patfile:
        if not pos:
            continue
        pats.append(pos.pop(0))
    if patfile:
        pats = []
    roots = [os.path.normpath(os.path.join(d, os.path.expanduser(p))) for p in pos] or [d]
    print('\x1e'.join([US.join(pats), '1' if fixed else '0', '1' if icase else '0', US.join(inc),
                     US.join(exc), US.join(excdir), '1' if hidden else '0', '1' if noignore else '0',
                     'grep' if grepish else 'rg', US.join(roots)]))
PY
if m "${S}(grep|egrep|fgrep|zgrep|rg|ag|ack)([[:space:]]|$)" && command -v python3 >/dev/null 2>&1; then
  _cwd="$(json_field .cwd)"; _cwd="${_cwd:-${CLAUDE_PROJECT_DIR:-$PWD}}"
  # \x1e, not a tab: bash collapses runs of whitespace IFS, which would drop empty fields.
  while IFS=$'\x1e' read -r _pats _fx _ci _inc _exc _excdir _hid _noign _eng _roots; do
    [[ -n "$_roots" ]] || continue
    _rootv=()
    while IFS= read -r -d $'\x1f' _r; do [[ -n "$_r" ]] && _rootv+=("$_r"); done <<< "$_roots"$'\x1f'
    if _hit="$(SEARCH_ENGINE="$_eng" EXCLUDE_DIRS="$_excdir" search_leak "$_pats" "$_fx" "$_ci" "$_inc" "$_exc" "$_hid" "$_noign" "${_rootv[@]}")"; then
      decide deny "Blocked by ai-config safety guard: this search would print lines from '${_hit}', which $SECRET_REASON $SEARCH_TAIL"
    fi
  done < <(python3 -I -c "$SEARCH_PY" "$cmd" "$_cwd" 2>/dev/null)
fi

check_commit

# --- Local database queries that return personal data ------------------------
# Local CMS databases are often copies of production. A query that returns names, emails or
# whole rows from a members/users table puts that personal data into the transcript. Counts,
# ids and other columns pass; remote queries are handled (and asked about) below.
LOCAL_DB_RE="${S}(ddev[[:space:]]+(mysql|psql|wp[[:space:]]+db[[:space:]]+query|craft[[:space:]]+db)|mysql|mariadb|psql|sqlite3|wp([[:space:]]+[^;&|]*)?[[:space:]]+db[[:space:]]+query|php[[:space:]]+craft[[:space:]]+db)([[:space:]]|$)"
PII_TABLE_RE="select[[:space:]]+(.+)[[:space:]]from[[:space:]]+[\`\"]?[a-z0-9_.]*(member|user|customer|patient|donor|subscriber|contact|account|people|person|registrant|applicant|volunteer|famil|guardian|submission|form_entr|usermeta|order)"
if m "$LOCAL_DB_RE" && [[ "$lc" =~ $PII_TABLE_RE ]]; then
  _sel="${BASH_REMATCH[1]}"
  _sel="$(printf '%s' "$_sel" | sed -E 's/count\([^)]*\)//g; s/[[:space:]]from[[:space:]].*//')"
  if [[ "$_sel" =~ (\*|mail|name|phone|address|street|city|postal|zip|birth|dob|ssn|health|ip_address|password|meta_value|first|last|contact|note) ]]; then
    decide ask "This query returns personal data (${BASH_REMATCH[1]} from a people table). Local databases are often copies of production, so the rows would go into the transcript. Select only the columns you need (ids, counts, statuses), or approve if this data is safe to see."
  fi
fi

# --- Catastrophic / irreversible: deny ---------------------------------------
RM_TARGET='["'"'"']?(/|/\*|~|~/|~/\*|\$home|\$\{home\}|\$home/|\$home/\*|\*|\.|\./|\.\.|\.\./)["'"'"']?([[:space:]]|$|[;&|])'
if m "${S}rm([[:space:]]+-[a-z-]+)*[[:space:]]+-[a-z-]*r[a-z-]*([[:space:]]+-[a-z-]+)*[[:space:]]+${RM_TARGET}"; then
  decide deny "Blocked by ai-config safety guard: recursive delete of a root, home, or whole-project path. Ask the developer to run it themselves if truly intended."
fi
if m "${S}(mkfs(\.[a-z0-9]+)?|fdisk|diskutil[[:space:]]+(erase|zero|partition))([[:space:]]|$)" || m "${S}dd[[:space:]].*of=/dev/" || m ':\(\)[[:space:]]*\{[[:space:]]*:\|:&'; then
  decide deny "Blocked by ai-config safety guard: disk-level destructive command."
fi

# --- Killing processes by name -------------------------------------------------
# pkill/killall match by pattern, so a slip kills unrelated apps. macOS pkill stops reading
# options at the first pattern: `pkill -f "x --serve" -u "$(id -u)"` searches for "-u" and the
# UID too, which matched VS Code's and Chrome's helpers (--user-data-dir) and killed them
# (2026-11-23). Linux reorders the arguments, so the same line looked fine there. Ask when an
# option comes after a pattern, when a pattern is under four characters, when there is no
# pattern (pkill -u <uid>: everything the user runs), or the arguments can't be parsed.
# `kill -1` / `kill -- -1` signals every process the user owns. Killing one PID is not checked.
kill_risk() { # $1 = pkill|killall, $2 = its arguments (original case); prints a reason or nothing
  local tool="$1" args="$2" tok saw_pattern=false want_value=false patterns=0 short=""
  # Options that take a value (pkill on macOS and Linux; killall on macOS and Linux).
  local value_opts=' -F -G -g -P -s -t -U -u -j '
  [[ "$tool" == killall ]] && value_opts=' -u -t -c -s -o -y '
  local toks
  toks=$(printf '%s\n' "$args" | xargs -n1 printf '%s\n' 2>/dev/null) || { printf 'its arguments could not be parsed'; return; }
  while IFS= read -r tok; do
    [[ -z "$tok" ]] && continue
    if [[ "$want_value" == true ]]; then want_value=false; continue; fi
    if [[ "$tok" == -* && "$tok" != - ]]; then
      if [[ "$saw_pattern" == true ]]; then
        printf "an option (%s) comes after the pattern; on macOS %s reads it as another pattern" "$tok" "$tool"; return
      fi
      [[ "$value_opts" == *" $tok "* ]] && want_value=true
      continue
    fi
    saw_pattern=true; patterns=$((patterns + 1))
    (( ${#tok} < 4 )) && short="$tok"
  done <<< "$toks"
  if [[ -n "$short" ]]; then printf "the pattern '%s' is under four characters and can match unrelated processes" "$short"; return; fi
  # -F <pidfile> names its target through the file; otherwise no pattern means "everything".
  (( patterns == 0 )) && [[ " $args " != *" -F "* ]] && printf 'it names no process, so it can signal everything the user runs'
}
# $(…) and `…` become one placeholder value, so their parentheses and quotes don't cut the arguments.
kill_src=$({ printf '%s' "$cmd" | tr '\n' ';'; echo; } | sed -E 's/\$\([^()]*\)/SUBST/g; s/`[^`]*`/SUBST/g')
kill_segs=$(printf '%s\n' "$kill_src" | grep -oE "(^|[;&|({\`]|\\\$\\()[[:space:]]*((sudo|command|exec|nohup)[[:space:]]+)*(pkill|killall)([[:space:]]+[^;&|)]*)?" || true)
while IFS= read -r seg; do
  [[ -z "$seg" ]] && continue
  [[ "$seg" =~ (pkill|killall)([[:space:]]+(.*))?$ ]] || continue
  why=$(kill_risk "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]:-}")
  [[ -n "$why" ]] && decide ask "This ${BASH_REMATCH[1]} command kills processes by name, and ${why}. Put every option before the pattern, use a pattern specific to one program (or kill the PID your own script started), and approve only if that is what you mean."
done <<< "$kill_segs"
if m "${S}kill([[:space:]]+-[a-z0-9]+)*[[:space:]]+(--[[:space:]]+)?-1([[:space:]]|$|[;&|])"; then
  decide ask "kill -1 sends the signal to every process you own (VS Code, the browser, this shell). Name the PID instead, and approve only if you really mean all of them."
fi

# --- EE migration runner -----------------------------------------------------
# .admin-scripts/ee-migrate.sh is the only sanctioned path for EE migrations to reach a
# server (EE Migrate spec §8). Its own checks gate staging; production apply always asks.
# Only a plain, canonical invocation is recognised — anything wrapped or chained asks.
if [[ "$lc" == *ee-migrate.sh* ]]; then
  EEM_CANON='^([[:space:]]*cd[[:space:]]+[^;&|`$()]+[[:space:]]*&&[[:space:]]*)?(bash[[:space:]]+)?\.admin-scripts/ee-migrate\.sh[[:space:]]+(local[[:space:]]+test[[:space:]]+[a-z0-9_]+|(staging|prod)[[:space:]]+(status|rehearse)|(staging|prod)[[:space:]]+apply[[:space:]]+--expect=[a-z0-9_,]+)[[:space:]]*$'
  if [[ ! "$lc" =~ $EEM_CANON ]]; then
    decide ask "ee-migrate.sh was called in a form the safety guard does not recognise (wrapped, chained, absolute path or unknown mode). Run it plainly from the repo root, or confirm this exact command."
  elif [[ "$lc" =~ (^|[[:space:]])prod[[:space:]]+apply([[:space:]]|$) ]]; then
    decide ask "Production migration: ee-migrate.sh will back up the production database and run the listed migrations. Approve only for this exact set."
  fi
fi

# --- Remote servers and databases -------------------------------------------
# An SSH alias is not a safety boundary: staging and production often share a host, a
# login and a database server, so the only thing separating them is the path or database
# the command names. The project declares those in ai-config.conf:
#
#   [remote]
#   production = /var/www/example.com        # paths, host aliases, database names, @aliases
#   staging    = /var/www/stg.example.com
#   assert-database = true    # optional: a staging write must run SELECT DATABASE() first
#
# Every remote invocation — ssh, scp/rsync, wp @alias / --ssh, a database client with a
# non-local host or connection URI — is parsed (quotes, heredocs, bash -c, VAR=…; $VAR)
# and its commands classified:
#   safe    read-only and output-safe (versions, status, listings, counts, hashes) → defer
#   content returns file contents, config, logs or rows; unscanned, may hold secrets or PII → ask
#   write   changes something, or is not recognised                                → ask; deny on production
#   opaque  cannot be inspected: interactive, a script file, a tunnel               → ask; deny on production
# Markers match longest first, so a staging path that contains the production one
# (stg.example.com vs example.com) is not mistaken for it. Any production marker wins.
REMOTE_MARKERS=""
REMOTE_POLICY=false
REMOTE_ASSERT_DB=false
for _pol in ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/ai-config.conf"} "${BASH_SOURCE[0]%/*}/../../ai-config.conf"; do
  [[ -f "$_pol" ]] || continue
  _section=""
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _line="${_line%$'\r'}"
    _line="${_line%%[[:space:]]#*}"
    _line="${_line#"${_line%%[![:space:]]*}"}"
    _line="${_line%"${_line##*[![:space:]]}"}"
    case "$_line" in ''|'#'*|';'*) continue ;; '['*) _section="$_line"; continue ;; esac
    [[ "$_section" == "[remote]" && "$_line" == *=* ]] || continue
    _key="$(lower "${_line%%=*}")"; _key="${_key//[[:space:]]/}"
    if [[ "$_key" == assert-database ]]; then
      case "$(lower "${_line#*=}")" in *true*|*yes*|*on*|*1*) REMOTE_ASSERT_DB=true ;; esac
      continue
    fi
    [[ "$_key" == production || "$_key" == staging ]] || continue
    IFS=',' read -r -a _vals <<< "${_line#*=}"
    for _v in ${_vals[@]+"${_vals[@]}"}; do
      _v="$(lower "$_v")"; _v="${_v#"${_v%%[![:space:]]*}"}"; _v="${_v%"${_v##*[![:space:]]}"}"
      while [[ "$_v" == */ && "$_v" != / ]]; do _v="${_v%/}"; done
      [[ -n "$_v" ]] || continue
      REMOTE_MARKERS+="${_key}"$'\t'"${_v}"$'\n'
      [[ "$_key" == production ]] && REMOTE_POLICY=true
    done
  done < "$_pol"
  break
done

SSH_CLEARED=false
if m '(^|[^a-z0-9_.-])(ssh|scp|rsync|wp|mysql|mariadb|psql|mongosh|mongo|redis-cli)([[:space:]]|$)|(mongodb|redis|rediss|postgres|postgresql|mysql|mariadb|mssql|sqlserver)(\+srv)?://'; then
  _remote="$(printf '%s' "$cmd" | RG_MARKERS="$REMOTE_MARKERS" guard_awk remote)" || exit 3
  IFS=$'\037' read -r r_dec r_what r_tgt r_mark r_cls r_det r_nssh <<< "$_remote"
  case "${r_tgt:-}" in
    production) r_where="production (it names '${r_mark}')" ;;
    staging) r_where="staging (it names '${r_mark}')" ;;
    *) if [[ "$REMOTE_POLICY" == true ]]; then
         r_where="a remote environment that matches no staging or production target in ai-config.conf [remote]"
       else
         r_where="a remote environment"
       fi ;;
  esac
  case "${r_dec:-}" in
    deny)
      if [[ "$r_cls" == opaque ]]; then
        decide deny "Blocked by ai-config safety guard: this ${r_what} command would run commands on production that the guard cannot inspect (${r_det}); it names '${r_mark}'. Pass read-only commands inline so they can be checked. Changes to production are for the developer to run."
      fi
      decide deny "Blocked by ai-config safety guard: this ${r_what} command changes production (${r_det}); it names '${r_mark}'. Changes to production are made by the developer, not by Claude: give them the exact command and let them run it (in Claude Code they can prefix it with !). Read-only checks against production are still allowed."
      ;;
    ask)
      case "$r_cls" in
        content)
          decide ask "This ${r_what} command returns file contents, configuration, logs or database rows from ${r_where} (${r_det}). That output reaches the transcript unscanned and can hold secrets or personal data. Prefer counts and hashes (wc -l, SELECT COUNT(*), sha256sum); approve only if the full output is needed." ;;
        opaque)
          decide ask "This ${r_what} command runs commands on ${r_where} that the guard cannot inspect (${r_det}). ${PROD}" ;;
        *)
          if [[ "$r_tgt" == staging && "$REMOTE_ASSERT_DB" == true ]] \
            && ! m 'select[[:space:]]+database[[:space:]]*\([[:space:]]*\)'; then
            decide deny "Blocked by ai-config safety guard: this ${r_what} command changes ${r_where} (${r_det}) without proving the database first. This project sets assert-database in ai-config.conf [remote]: run SELECT DATABASE() in the same command, before the write, and check it names the staging database."
          fi
          if [[ "$r_tgt" == staging ]]; then
            decide ask "This ${r_what} command changes ${r_where} (${r_det}). Staging and production can share a server and database host: confirm the path, and prove the database (SELECT DATABASE()) before any write."
          elif [[ "$REMOTE_POLICY" == true ]]; then
            decide ask "This ${r_what} command may change ${r_where} (${r_det}). Confirm which environment it reaches before approving."
          fi
          decide ask "This ${r_what} command may change ${r_where} (${r_det}). ${PROD} To block production changes outright, declare this project's production paths, hosts and database names under [remote] in ai-config.conf." ;;
      esac
      ;;
    none)
      # Every ssh the parser found is read-only. Clear the blanket ssh ask only if it saw
      # every ssh in the command — anything it missed keeps the prompt.
      _nssh_seen="$(printf '%s' "$lc" | grep -oE '(^|[^a-z0-9_.-])ssh([[:space:]]|$)' | wc -l | tr -d '[:space:]')"
      [[ "${r_nssh:-0}" -ge "${_nssh_seen:-1}" ]] && SSH_CLEARED=true
      ;;
  esac
fi

# --- A secret's name in an ignore file: asked once nothing above has denied ---
if [[ -z "$secret" && -n "$ign_edit" ]]; then
  decide ask "This command touches an ignore file and references '${ign_edit}'. Confirm it does not expose secret values."
fi

# --- Credential-shaped strings in the command (heredocs, echo/tee, curl) ------
# Same patterns as file writes. Runs after the secret-file and catastrophic checks, so those
# decisions keep precedence. grep -c reads all input (no SIGPIPE on long commands).
hits="$(printf '%s' "$cmd" | LC_ALL=C grep -Ec -e "$SECRET_CONTENT_RE")"
if [[ "${hits:-0}" != 0 ]]; then
  decide ask "This command contains what looks like a real credential (private key or API token). Safety Guardrail #1: never put secrets into code, files, or command lines — read the value from an environment variable kept in the untracked .env. Approve only if this is a placeholder or test fixture."
fi

# --- Ask: each rule is "regex<TAB>reason" ------------------------------------
ask_rules=(
  "${S}${G}push([[:space:]]|$)	git push — ${PUBLISH}"
  "${S}gh[[:space:]]+(pr[[:space:]]+merge|release[[:space:]]+(create|upload|delete|edit)|repo[[:space:]]+(create|delete|edit|rename|archive|fork)|issue[[:space:]]+delete|workflow[[:space:]]+run|run[[:space:]]+(rerun|cancel)|secret|variable)([[:space:]]|$)	GitHub write via gh — ${PUBLISH}"
  "${S}gh[[:space:]]+api[[:space:]].*(-[a-z]*x|--method)[[:space:]=]*[\"']?(post|put|patch|delete)	GitHub API write — ${PUBLISH}"
  "${S}gh[[:space:]]+api[[:space:]]([^;&|]*[[:space:]])?(-[a-z]*f[^[:space:]]*|--field|--raw-field|--input)([[:space:]=]|$)	GitHub API write (fields or --input make gh api send a POST) — ${PUBLISH}"
  "${S}gh[[:space:]]+gist[[:space:]]+(create|edit|rename|delete|clone)([[:space:]]|$)	gist write — a gist publishes text outside the project (Safety Guardrail #2: ${PUBLISH})"
  "${S}(npm|pnpm|yarn|bun)[[:space:]]+publish|${S}(twine[[:space:]]+upload|gem[[:space:]]+push|cargo[[:space:]]+publish|docker[[:space:]]+push)	package/image publish — ${PUBLISH}"
  "${S}${R}vercel(@[^[:space:]]*)?([[:space:]].*)?[[:space:]](--prod|--production|deploy|promote|rollback|redeploy|alias|domains|dns|remove|rm)([[:space:]]|$)|${S}${R}vercel(@[^[:space:]]*)?[[:space:]]*($|[;&|])|${S}${R}vercel(@[^[:space:]]*)?[[:space:]]+env[[:space:]]+(add|rm|remove)	Vercel deploy/config — ${PROD}"
  "${S}${R}netlify(-cli)?(@[^[:space:]]*)?[[:space:]]+(deploy|env:set|env:unset|env:import|sites:delete|link)	Netlify deploy/config — ${PROD}"
  "${S}(${R}wrangler(@[^[:space:]]*)?|${CF_HELPER})[[:space:]]+(deploy|publish|delete|rollback|secret|versions[[:space:]]+deploy|d1[[:space:]]+.*--remote|kv[[:space:]].*(put|delete)|r2[[:space:]].*(put|delete))	Cloudflare deploy/data — ${PROD}"
  "${S}[^[:space:]]*cloudflare\.sh[[:space:]]+(delete|prune([[:space:]].*)?[[:space:]]--delete|passcode)([[:space:]]|$)	Cloudflare page delete or passcode change — ${PROD}"
  "${S}(firebase[[:space:]]+deploy|flyctl?[[:space:]]+(deploy|secrets|destroy|scale)|heroku[[:space:]]|railway[[:space:]]+(up|variables)|dep[[:space:]]+deploy|cap[[:space:]]+production|envoy[[:space:]]+run|forge[[:space:]]+deploy|ansible-playbook)	deploy — ${PROD}"
  "${S}(terraform|tofu)[[:space:]]+(apply|destroy|import|taint|state[[:space:]]+(rm|mv|push))|${S}pulumi[[:space:]]+(up|destroy|refresh)|${S}kubectl[[:space:]]+(apply|create|delete|edit|patch|replace|scale|rollout|set|drain|cordon|exec)|${S}helm[[:space:]]+(install|upgrade|uninstall|rollback|delete)	infrastructure change — ${PROD}"
  "${S}(aws|gcloud|gsutil|az|doctl|linode-cli|hcloud)[[:space:]]	cloud provider CLI — ${PROD}"
  "${S}ssh[[:space:]]	SSH"
  "${S}(sftp|ftp|lftp|mosh)[[:space:]]	remote shell/transfer — ${PROD}"
  "(^|[^a-z0-9_])(app_env|node_env|wp_env|craft_environment|craft_env|rails_env|django_settings_module|environment|env)=[\"']?prod(uction)?([^a-z]|$)|--env(ironment)?[= ][\"']?prod(uction)?([^a-z]|$)|--(prod|production)([[:space:]]|$)|\.env\.prod(uction)?([^a-z]|$)	targets a production environment — ${PROD}"
  "${S}(npx[[:space:]]+)?(sanity[[:space:]]+(dataset[[:space:]]+(import|delete|copy|alias|create|visibility)|documents[[:space:]]+(delete|create)|graphql[[:space:]]+(deploy|undeploy)|deploy|undeploy|cors[[:space:]]+(add|delete)|hook[[:space:]]+(create|delete)|migration[[:space:]]+run)|strapi[[:space:]]+(transfer|import|admin:reset-user-password|configuration:restore))	headless CMS data/deploy change — ${PROD}"
  "${S}(scp|rsync)[[:space:]].*[a-z0-9_.-]+@?[a-z0-9_.-]*:[^[:space:]]*	remote copy — ${PROD}"
  "${S}ddev[[:space:]]+(push|pull|delete|import-db|import-files|snapshot[[:space:]]+restore)([[:space:]]|$)	DDEV database/hosting sync — ${PROD}"
  "(drop[[:space:]]+(database|schema|table)|truncate[[:space:]]+(table[[:space:]]+)?[a-z_\`\"]|delete[[:space:]]+from[[:space:]]+[a-z_\`\".]+[[:space:]]*($|[;\"'])|alter[[:space:]]+table[[:space:]].*[[:space:]]drop[[:space:]])	destructive SQL — ${DESTRUCTIVE} ${PROD}"
  "${S}${G}(reset[[:space:]]+(.*[[:space:]])?--hard|clean[[:space:]]+(.*[[:space:]])?-[a-z]*f|checkout[[:space:]]+(--[[:space:]]+)?\.([[:space:]]|$)|restore[[:space:]]+(.*[[:space:]])?\.([[:space:]]|$)|branch[[:space:]]+(.*[[:space:]])?(-d|--delete)|stash[[:space:]]+(drop|clear)|filter-branch|filter-repo|update-ref[[:space:]]+-d|reflog[[:space:]]+expire)	destructive git operation — ${DESTRUCTIVE}"
  "(curl|wget)[^|;&]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da|k)?sh([[:space:]]|$)	piping a remote script into a shell — confirm the source is trusted."
  "${S}(printenv|env|set|export[[:space:]]+-p|declare[[:space:]]+-x)[[:space:]]*($|[;&|>])	dumps environment variables, which may include secrets (Safety Guardrail #1)."
)

# PRs and issues change GitHub but deploy nothing. They ask too, unless the session's
# settings set AI_CONFIG_GH_LIGHT_WRITES=allow: ai-config dev containers do, in root-owned
# managed settings, so a command inside can't switch it on. Merges, releases and workflow
# runs (the deploying writes) always ask.
GH_LIGHT_RE="${S}gh[[:space:]]+(pr[[:space:]]+(create|close|reopen|edit|comment|review|ready)|issue[[:space:]]+(create|close|comment|edit))([[:space:]]|$)"
if [[ "${AI_CONFIG_GH_LIGHT_WRITES:-}" != allow ]]; then
  ask_rules+=("${GH_LIGHT_RE}	GitHub write via gh — ${PUBLISH}")
else
  # Allowed only against this repository: aimed at another one, a PR or issue is a way to post
  # the project's contents somewhere else. Another repository can be named by -R/--repo (also
  # attached: -Rowner/repo), a full URL, GH_REPO/GH_HOST (set inline or exported for later
  # calls), or by running gh from another folder (cd first, or a shell already elsewhere).
  _gh_other="GitHub write to another repository — ${PUBLISH}"
  ask_rules+=("${GH_LIGHT_RE}([^;&|]*[[:space:]])?((-r[^[:space:]]*|--repo)([[:space:]=]|$)|[^;&|[:space:]]*https?://[^[:space:]]*/(pull|pulls|issues)/)	${_gh_other}")
  _gh_vars='gh_(repo|host|token|enterprise_token|config_dir)|github_(token|enterprise_token)|git_(dir|work_tree)'
  ask_rules+=("(^|[^a-z0-9_])(${_gh_vars})=	GH_REPO/GH_HOST/GH_TOKEN/GIT_DIR and similar point gh at another repository or account — ${PUBLISH}")
  # Set without "=": read, printf -v, declare/typeset/local, export of an existing variable.
  ask_rules+=("(^|[;&|(\`\"'[:space:]])(export|declare|typeset|local|read|printf[[:space:]]+-v)[^;&|]*[^a-z0-9_](${_gh_vars})([^a-z0-9_]|$)	sets a variable that points gh at another repository or account — ${PUBLISH}")
  # Another folder first: cd/pushd (also inside quotes or \$(…)), env -C/--chdir.
  ask_rules+=("(^|[^a-z0-9_./-])(cd|pushd)[[:space:]].*${GH_LIGHT_RE}	${_gh_other}")
  ask_rules+=("(^|[^a-z0-9_])env[[:space:]]([^;&|]*[[:space:]])?(-c|--chdir)([[:space:]=]|[^[:space:]]).*[[:space:]]gh[[:space:]]+(pr|issue)[[:space:]]	${_gh_other}")
  # Changing which repository later calls reach: gh's default, or the git remotes.
  ask_rules+=("${S}gh[[:space:]]+repo[[:space:]]+set-default([[:space:]]|$)	changes the repository later gh calls write to — ${PUBLISH}")
  ask_rules+=("${S}${G}(remote[[:space:]]+(add|set-url|rename)|config[[:space:]]([^;&|]*[[:space:]])?remote\.[^[:space:]]+\.(url|pushurl))([[:space:]]|$)	changes the repository later gh and git calls reach — ${PUBLISH}")
  _gh_cwd="$(json_field .cwd)"
  if [[ -n "${CLAUDE_PROJECT_DIR:-}" && -n "$_gh_cwd" && "$_gh_cwd" != "$CLAUDE_PROJECT_DIR" && "$_gh_cwd" != "$CLAUDE_PROJECT_DIR"/* ]]; then
    ask_rules+=("${GH_LIGHT_RE}	the shell is outside the project folder, so this ${_gh_other}")
  fi
fi

# DDEV relay jobs (ai-devcontainer 2.4.0): `ddev upgrade local|staging|prod` and `ddev sync prod`
# go through the relay on the Mac, whose Allow dialog is the developer's approval for staging and
# production. Only that plain form, alone, passes: --yes comes from the relay after the dialog,
# and a chained, piped or wrapped form would run more than the one command the dialog names.
# Mentions pass: only the first line is checked, so a heredoc body (a commit message, a README)
# can name these commands, and quoted text is dropped first (grep "ddev upgrade prod" README.md)
# unless the line hands it to a shell (bash -c, sh -c, eval). The relay refuses any other argument
# whatever form reaches it.
_relay_first="$(lower "${cmd%%$'\n'*}")"
_relay_shell_re='(^|[;&|({[:space:]])((ba|z|da|k)?sh[[:space:]]+-[a-z]*c|eval)([[:space:]]|$)'
_relay_job_re="${S}ddev[[:space:]]+(upgrade|sync)([[:space:]\"']|\$)"
if ! [[ "$_relay_first" =~ $_relay_shell_re ]]; then
  _relay_first="$(printf '%s' "$_relay_first" | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g")"
fi
if [[ "$_relay_first" =~ $_relay_job_re ]]; then
  _relay_job="$(printf '%s' "$cmd" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  if ! [[ "$_relay_job" =~ ^ddev[[:space:]]+(upgrade[[:space:]]+(local|staging|prod)|sync[[:space:]]+prod)$ ]]; then
    decide deny "Only the plain forms run through the DDEV relay: ddev upgrade local|staging|prod, ddev sync prod. Run it alone, without --yes (the relay adds it after you click Allow on the Mac). ddev sync staging isn't relayed: sync.sh dev pushes local data to staging."
  fi
fi

for rule in "${ask_rules[@]}"; do
  re="${rule%%	*}"
  reason="${rule#*	}"
  if m "$re"; then
    if [[ "$reason" == "SSH" ]]; then
      [[ "$SSH_CLEARED" == true ]] && continue
      reason="remote shell — ${PROD}"
    fi
    decide ask "$reason"
  fi
done

# --- Safety configuration ------------------------------------------------------
# .claude/settings*, .claude/hooks/ and ai-config.conf decide what this guard enforces. A list
# of commands that write can't be complete (python3 -c "open(…,'w')"), so any command that names
# them asks unless every part of it is known only to read.
_cfg_flat="$_unquoted"
_cfg_end='([[:space:];&|)]|$)'
_cfg_re='\.claude/+(\./+)*(settings|hooks|[^/[:space:];&|]*[*?[]|\{[^}]*(settings|hooks)|[^[:space:];&|]*\.\.)|ai-config\.(conf|[a-z]*[*?[])'
# The folder itself: moved into, or removed as a whole.
_cfg_dir_re="(^|[;&|(\`[:space:]])((cd|pushd|rm|mv|-c|--chdir)[[:space:]]+([^;&|]*[[:space:]])?|--chdir=)([^;&|[:space:]]*/)?\.claude(/+\.?)*${_cfg_end}"
_cfg_cwd="$(lower "$(json_field .cwd)")"
if [[ "$_cfg_flat" =~ $_cfg_re || "$_cfg_flat" =~ $_cfg_dir_re || "$_cfg_cwd" =~ /\.claude/hooks(/|$) \
      || ( "$_cfg_cwd" =~ /\.claude/?$ && "$_cfg_flat" =~ settings|hooks ) ]]; then
  [[ "$(printf '%s' "$cmd" | guard_awk readonly)" == 1 ]] \
    || decide ask "This may modify safety configuration (.claude/settings, .claude/hooks, or ai-config.conf). Confirm the change is intended."
fi

exit 0
