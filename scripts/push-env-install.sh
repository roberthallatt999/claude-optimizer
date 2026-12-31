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
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
