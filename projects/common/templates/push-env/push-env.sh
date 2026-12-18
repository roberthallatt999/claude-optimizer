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
  import) import_target "${2:-}" ;;
  *) push "$1" ;;
esac
