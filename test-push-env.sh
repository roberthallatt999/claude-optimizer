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

# ---- Installer ----
# make_repo <dir>: an empty git repo with the folders the fixtures write into.
make_repo() {
  rm -rf "$1"
  mkdir -p "$1/.admin-scripts" "$1/.github/deploy-scripts" "$1/.github/workflows"
  git init -q "$1"
}
setting_in() { sed -nE "s/^$2=\"([^\"]*)\".*/\1/p" "$1/.admin-scripts/push-env.sh" | head -1; }

# EE without staging (site-a-like): upgrade.sh lists a staging path, which must be ignored.
ee="$work/ee"
make_repo "$ee"
mkdir -p "$ee/system/ee"
printf 'SSH_HOST="webhost-ee"\nPROD_PATH="/srv/ee/httpdocs/current"\nHAS_STAGING="no"\nSTAGING_PATH=""\n' \
  > "$ee/.admin-scripts/ee-migrate.sh"
printf 'SSH_HOST="webhost-ee"\nSTAGING_PATH="/srv/stg.ee/httpdocs/current"\n' > "$ee/.admin-scripts/upgrade.sh"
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
check "EE ssh host" '[[ "$(setting_in "$ee" SSH_HOST)" == webhost-ee ]]'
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
printf 'SSH_HOST="webhost-c"\nPROD_REMOTE_PATH="/srv/c/httpdocs/current"\nDEV_REMOTE_PATH="/srv/stg.c/httpdocs/current"\n' \
  > "$craft/.admin-scripts/sync.sh"
# shellcheck disable=SC2016
printf 's: ${{ secrets.STAGE_DB_PASS }}\n' > "$craft/.github/workflows/deploy-c-staging.yml"
"$INSTALL" "$craft" >/dev/null 2>&1
check "Craft local file" '[[ "$(setting_in "$craft" LOCAL_ENV_FILE)" == .env ]]'
check "Craft prod file at base" '[[ "$(setting_in "$craft" PROD_ENV_FILE)" == /srv/c/httpdocs/.env ]]'
check "Craft staging file at base" '[[ "$(setting_in "$craft" STAGING_ENV_FILE)" == /srv/stg.c/httpdocs/.env ]]'
check "staging site keeps STAGE_ names" '[[ "$(setting_in "$craft" GITHUB_SECRET_NAMES)" == STAGE_DB_PASS ]]'

# Laravel linking ${SHARED_DIR}/.env (statements-site style).
lar="$work/laravel"
make_repo "$lar"
touch "$lar/artisan"
printf 'SSH_HOST="webhost-l"\nPROD_REMOTE_PATH="/srv/l/current"\n' > "$lar/.admin-scripts/sync.sh"
# shellcheck disable=SC2016
printf 'ln -sfn "${SHARED_DIR}/.env" "${RELEASE_DIR}/.env"\n' > "$lar/.github/deploy-scripts/l-production.sh"
"$INSTALL" "$lar" >/dev/null 2>&1
check "Laravel prod file in shared/" '[[ "$(setting_in "$lar" PROD_ENV_FILE)" == /srv/l/shared/.env ]]'

# Coilpack: matches EE and Laravel, must be detected first.
coil="$work/coil"
make_repo "$coil"
mkdir -p "$coil/ee/system/ee"
touch "$coil/artisan"
printf 'SSH_HOST="webhost-d"\nPROD_PATH="/srv/d/httpdocs/current"\nHAS_STAGING="no"\n' > "$coil/.admin-scripts/ee-migrate.sh"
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

# Pre-1.0 copy (org/site-a) with the old markers is converted, its values kept.
old="$work/old"
make_repo "$old"
printf '#!/bin/bash\n# ---- Site settings ----\nSITE_NAME="Old Site"\nSSH_HOST="webhost-o"\n# ---- End of site settings ----\necho old logic\n' \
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

# ---- Last check: no value ever printed ----
check "no output contains a value" '[[ "$all_output" != *MARKER* ]]'

echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
