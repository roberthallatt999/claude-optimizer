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
