#!/usr/bin/env bash
# Tests for devcontainer-kit/files/ddev-relay.pl: a relay on a spare port with its own HOME,
# talked to over TCP the way ddev-relay-client.sh does. The project's ee-migrate.sh is a fake
# that prints what it was given, so nothing reaches a server or DDEV.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY="$HERE/devcontainer-kit/files/ddev-relay.pl"
PORT=20199
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass + 1)); }
ko() { echo "FAIL: $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else ko "$1 [rc=$RC out=${OUT:0:300}]"; fi; }

work=$(mktemp -d)
relay_pid=""
cleanup() { [ -n "$relay_pid" ] && kill "$relay_pid" 2>/dev/null; rm -rf "$work"; }
trap cleanup EXIT

export HOME="$work/home"
STATE="$HOME/.cache/ai-devcontainer/relay"
mkdir -p "$STATE/tokens"
site="$work/site"
mkdir -p "$site/.admin-scripts/.ee-migrate" "$site/.ddev" "$site/.devcontainer"
echo "name: site" > "$site/.ddev/config.yaml"
site="$(cd "$site" && pwd -P)"
TOKEN=$(printf '%064d' 7)
echo "$TOKEN" > "$STATE/tokens/site.token"
echo "$site" > "$STATE/tokens/site.root"
cat > "$site/.admin-scripts/ee-migrate.sh" <<'EOS'
#!/usr/bin/env bash
echo "ARGS:$*"
echo "PWD:$PWD"
echo "ROOT:${EE_MIGRATE_REPO_ROOT:-}"
echo "STAMPS:${EE_MIGRATE_STAMP_DIR:-}"
echo "VIA:${EE_MIGRATE_VIA_RELAY:-}"
echo "FUNCS:${EE_MIGRATE_FUNCTIONS:-unset}"
EOS
APPROVED="$STATE/approved/site/ee-migrate.sh"
approve() { mkdir -p "$(dirname "$APPROVED")" && cp "$site/.admin-scripts/ee-migrate.sh" "$APPROVED"; }

start_relay() { # start_relay <allow|deny>
  [ -n "$relay_pid" ] && kill "$relay_pid" 2>/dev/null && wait "$relay_pid" 2>/dev/null
  EE_MIGRATE_FUNCTIONS=/should/be/removed AI_DEVCONTAINER_RELAY_PORT=$PORT AI_DEVCONTAINER_RELAY_ASSUME="$1" \
    AI_DEVCONTAINER_RELAY_DDEV="$work/bin/ddev" BASH_ENV=/should/be/removed EE_UPGRADE_ASSUME_YES=1 \
    perl "$RELAY" --serve >>"$work/relay.out" 2>&1 &
  relay_pid=$!
  for _ in $(seq 1 50); do
    AI_DEVCONTAINER_RELAY_PORT=$PORT perl "$RELAY" --ping >/dev/null 2>&1 && return 0
    sleep 0.1
  done
  echo "relay did not start"; cat "$work/relay.out"; exit 1
}

# req ARGS… → OUT (relay output) and RC (the relay's exit code)
req() {
  local line
  OUT="" RC=99
  exec 3<>"/dev/tcp/127.0.0.1/$PORT" || return
  { printf 'AIRELAY1\n%s\n%s\n%s\n' "$TOKEN" /workspace "$#"; printf '%s\n' "$@"; } >&3
  while IFS= read -r line <&3; do
    if [[ "$line" == $'\x1e'EXIT\ * ]]; then RC=${line#$'\x1e'EXIT }; break; fi
    OUT+="$line"$'\n'
  done
  exec 3<&-
}

start_relay deny

req ee-migrate staging status
check 'not approved -> refused with the approve command' '[[ $RC -eq 2 && "$OUT" == *"isn'"'"'t approved yet"*"--approve ee-migrate site"* ]]'

approve
req ee-migrate staging status
check 'status runs the approved copy, no dialog' '[[ $RC -eq 0 && "$OUT" == *"ARGS:staging status"* ]]'
check 'runs in the project root' '[[ "$OUT" == *"PWD:$site"$'"'"'\n'"'"'* && "$OUT" == *"ROOT:$site"$'"'"'\n'"'"'* ]]'
check 'stamps in the relay state folder' '[[ "$OUT" == *"STAMPS:$STATE/ee-migrate-stamps/site"* && -d "$STATE/ee-migrate-stamps/site" ]]'
check 'stamp folder is private' '[[ "$(ls -ld "$STATE/ee-migrate-stamps/site" | cut -c1-10)" == drwx------ ]]'
check 'EE_MIGRATE_VIA_RELAY set, EE_MIGRATE_FUNCTIONS cleared' '[[ "$OUT" == *"VIA:1"* && "$OUT" == *"FUNCS:unset"* ]]'

echo 'echo PLANTED' >> "$site/.admin-scripts/ee-migrate.sh"
req ee-migrate staging status
check 'repo script edited -> refused, edited code not run' '[[ $RC -eq 2 && "$OUT" == *"changed since it was approved"* && "$OUT" != *PLANTED* ]]'
approve

req ee-migrate local test a
check 'local test -> refused, points inside the container' '[[ $RC -eq 2 && "$OUT" == *"runs inside the container"* ]]'
req ee-migrate prod apply '--expect=a;rm'
check 'unsafe --expect -> refused' '[[ $RC -eq 2 && "$OUT" != *ARGS:* ]]'
req ee-migrate prod apply
check 'apply without --expect -> refused' '[[ $RC -eq 2 ]]'
req ee-migrate staging status --extra
check 'status with extra arguments -> refused' '[[ $RC -eq 2 ]]'
req ee-migrate dev status
check 'unknown target -> refused' '[[ $RC -eq 2 ]]'

ln -s /etc/hosts "$site/.admin-scripts/.ee-migrate/dump.sql.gz"
req ee-migrate staging status
check 'symlink in .admin-scripts/.ee-migrate -> refused' '[[ $RC -eq 2 && "$OUT" == *"is a symlink"* ]]'
rm "$site/.admin-scripts/.ee-migrate/dump.sql.gz"

req ee-migrate staging rehearse
check 'rehearse, dialog denied -> exit 3, not run' '[[ $RC -eq 3 && "$OUT" != *ARGS:* ]]'
req ee-migrate prod apply --expect=a,b
check 'apply, dialog denied -> exit 3, not run' '[[ $RC -eq 3 && "$OUT" != *ARGS:* ]]'
req snapshot restore x
check 'existing verbs: snapshot restore still asks' '[[ $RC -eq 3 ]]'
req logs -f
check 'existing verbs: logs -f still refused' '[[ $RC -eq 2 && "$OUT" == *"not allowed here"* ]]'

start_relay allow
req ee-migrate prod apply --expect=a,b
check 'apply, dialog allowed -> runs with --expect, no DDEV snapshot' \
  '[[ $RC -eq 0 && "$OUT" == *"ARGS:prod apply --expect=a,b"* && "$OUT" != *"taking snapshot"* ]]'
req ee-migrate staging rehearse
check 'rehearse, dialog allowed -> runs' '[[ $RC -eq 0 && "$OUT" == *"ARGS:staging rehearse"* ]]'

mkdir -p "$STATE/locks/site.db-job"
echo $$ > "$STATE/locks/site.db-job/pid"
req ee-migrate staging status
check 'another run in progress -> refused' '[[ $RC -eq 1 && "$OUT" == *"still running"* && "$OUT" != *ARGS:* ]]'
echo 999999 > "$STATE/locks/site.db-job/pid"
req ee-migrate staging status
check 'stale lock is taken over' '[[ $RC -eq 0 && "$OUT" == *ARGS:* && ! -d "$STATE/locks/site.db-job" ]]'

check 'audit log records the runs' 'grep -q "site RUN     ddev ee-migrate prod apply --expect=a,b" "$STATE/relay.log"'

# --- upgrade and sync (ai-devcontainer 2.4.0) ----------------------------------------------
# Stub scripts that source a functions file outside the project, as the real ones do.
mac="$work/mac-scripts"
mkdir -p "$mac" "$work/bin"
printf 'helper() { :; }\n' > "$mac/functions.sh"
write_site_script() { # write_site_script <upgrade|sync> [STAGING_DOMAIN line]
  # Set outside the heredoc: bash 3.2 (macOS) would keep the backslashes of \" there.
  local staging='STAGING_DOMAIN="stg.example.org"'
  [[ $# -lt 2 ]] || staging="$2"
  cat > "$site/.admin-scripts/$1.sh" <<EOS
#!/bin/bash
PRODUCTION_DOMAIN="example.org"
$staging
FUNCTIONS=$mac
. \$FUNCTIONS/functions.sh
echo "SCRIPT:$1 ARGS:\$*"
echo "VIA:\${AI_DEVCONTAINER_VIA_RELAY:-} BASHENV:\${BASH_ENV:-unset} YES:\${EE_UPGRADE_ASSUME_YES:-unset}"
EOS
}
write_site_script upgrade
write_site_script sync
cat > "$work/bin/ddev" <<EOS
#!/bin/bash
echo "FAKE-DDEV:\$*" >> "$work/ddev.log"
[ -f "$work/snapshot-fails" ] && exit 1
exit 0
EOS
chmod +x "$work/bin/ddev"
# approve_tty <answer> <relay args…>: --approve reads its answer from /dev/tty, so run it in a
# pseudo-terminal that answers the [y/N] prompt. (macOS's `script` sends end-of-file first.)
cat > "$work/pty-answer.py" <<'EOS'
import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
out, sent = b"", False
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if not sent and b"[y/N]" in out:
        os.write(fd, sys.argv[1].encode() + b"\n")
        sent = True
os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace").replace("\r", ""))
EOS
approve_tty() {
  local answer=$1; shift
  python3 "$work/pty-answer.py" "$answer" perl "$RELAY" "$@" 2>&1
}
# shellcheck disable=SC2034 # used inside the check strings, which check() evals
UP="$STATE/approved/site/upgrade.sh"

start_relay deny
req upgrade local
check 'upgrade: not approved -> refused with the new approve command' \
  '[[ $RC -eq 2 && "$OUT" == *"--approve upgrade site"* && "$OUT" != *SCRIPT:* ]]'
OUT=$(approve_tty n --approve upgrade site)
check '--approve: first approval, answered no -> nothing stored' '[[ "$OUT" == *"First approval"* && "$OUT" == *"not approved"* && ! -e "$UP" ]]'
OUT=$(approve_tty y --approve upgrade site)
check '--approve: answered yes -> copy stored, private' '[[ "$OUT" == *"site: approved"* ]] && cmp -s "$UP" "$site/.admin-scripts/upgrade.sh" && [[ "$(ls -l "$UP" | cut -c1-10)" == -rw------- ]]'
check '--approve: the sourced file is pinned and named' \
  '[[ "$OUT" == *"Sources $mac/functions.sh"* ]] && grep -q "	$mac/functions.sh$" "$STATE/approved/site/upgrade.pins"'
check '--approve: logged with both hashes' 'grep -q "site APPROVED upgrade.sh sha256 [0-9a-f]*, sources $mac/functions.sh sha256" "$STATE/relay.log"'

req upgrade local
check 'upgrade local: runs the approved copy with local, no dialog' '[[ $RC -eq 0 && "$OUT" == *"SCRIPT:upgrade ARGS:local"* ]]'
check 'upgrade: relay marker set, BASH_ENV and EE_UPGRADE_ASSUME_YES removed' '[[ "$OUT" == *"VIA:1 BASHENV:unset YES:unset"* ]]'
req upgrade staging
check 'upgrade staging, dialog denied -> exit 3, not run' '[[ $RC -eq 3 && "$OUT" != *SCRIPT:* ]]'
req upgrade prod
check 'upgrade prod, dialog denied -> exit 3, not run' '[[ $RC -eq 3 && "$OUT" != *SCRIPT:* ]]'
for bad in '' dev production 'prod extra' 'prod --yes' '-y' 'local --yes'; do
  # shellcheck disable=SC2086 # split on purpose: each case is a list of arguments
  req upgrade $bad
  check "upgrade refused: '$bad'" '[[ $RC -eq 2 && "$OUT" != *SCRIPT:* ]]'
done
req upgrade prod --yes
check 'upgrade: --yes in the request gets its own message' '[[ "$OUT" == *"leave out --yes"* ]]'

start_relay allow
req upgrade staging
check 'upgrade staging, allowed -> dev --yes' '[[ $RC -eq 0 && "$OUT" == *"ARGS:dev --yes"* ]]'
req upgrade prod
check 'upgrade prod, allowed -> prod --yes, no DDEV snapshot' '[[ $RC -eq 0 && "$OUT" == *"ARGS:prod --yes"* && ! -e "$work/ddev.log" ]]'
check 'upgrade: runs and exits are logged' 'grep -q "site RUN     ddev upgrade prod" "$STATE/relay.log" && grep -q "site EXIT 0  ddev upgrade prod" "$STATE/relay.log"'

echo 'echo PLANTED' >> "$site/.admin-scripts/upgrade.sh"
req upgrade local
check 'upgrade: script edited -> refused, edited code not run' '[[ $RC -eq 2 && "$OUT" == *"changed since it was approved"* && "$OUT" != *PLANTED* ]]'
OUT=$(approve_tty y --approve upgrade site)
check '--approve: re-approval shows the diff' '[[ "$OUT" == *"Changes since the approved copy"* && "$OUT" == *"+echo PLANTED"* ]]'

echo 'helper2() { :; }' >> "$mac/functions.sh"
req upgrade local
check 'upgrade: sourced file changed -> refused' '[[ $RC -eq 2 && "$OUT" == *"functions.sh changed since upgrade.sh was approved"* && "$OUT" != *SCRIPT:* ]]'
OUT=$(approve_tty y --approve upgrade site)
check '--approve: shows how the sourced file changed' '[[ "$OUT" == *"Sourced file $mac/functions.sh changed"* && "$OUT" == *"+helper2"* ]]'
req upgrade local
check 'upgrade: runs again after re-approval' '[[ $RC -eq 0 && "$OUT" == *SCRIPT:upgrade* ]]'

mv "$mac/functions.sh" "$mac/real.sh" && ln -s "$mac/real.sh" "$mac/functions.sh"
req upgrade local
check 'upgrade: sourced file is a symlink -> refused' '[[ $RC -eq 2 && "$OUT" == *"is a symlink"* ]]'
rm "$mac/functions.sh" && mv "$mac/real.sh" "$mac/functions.sh"
printf 'mac\t%s\tx\tx\n' "$mac" > "$site/.devcontainer/mounts.conf"
req upgrade local
check 'upgrade: sourced file in a mounted folder -> refused' '[[ $RC -eq 2 && "$OUT" == *"mounted into a container"* ]]'
rm "$site/.devcontainer/mounts.conf"

write_site_script upgrade ''
OUT=$(approve_tty y --approve upgrade site)
req upgrade staging
check 'upgrade staging: no STAGING_DOMAIN -> refused before the dialog' '[[ $RC -eq 2 && "$OUT" == *"has no staging site"* ]]'
write_site_script upgrade
OUT=$(approve_tty y --approve upgrade site)

mkdir -p "$site/lib" && cp "$mac/functions.sh" "$site/lib/"
sed "s|^FUNCTIONS=.*|FUNCTIONS=$site/lib|" "$site/.admin-scripts/upgrade.sh" > "$work/in-project.sh"
cp "$work/in-project.sh" "$site/.admin-scripts/upgrade.sh"
OUT=$(approve_tty y --approve upgrade site)
check '--approve: a sourced file inside the project is refused' '[[ "$OUT" == *"inside the project"* && "$OUT" == *"not approved"* ]]'
printf '#!/bin/bash\n. "$HOME/functions.sh"\n' > "$site/.admin-scripts/upgrade.sh"
OUT=$(approve_tty y --approve upgrade site)
check "--approve: a source line it can't resolve is refused" '[[ "$OUT" == *"can'"'"'t tell which file"* && "$OUT" == *"not approved"* ]]'
write_site_script upgrade
OUT=$(approve_tty y --approve upgrade site)

OUT=$(approve_tty y --approve sync site)
req sync staging
check "sync staging: refused, it pushes to staging" '[[ $RC -eq 2 && "$OUT" == *"pushes your local database"* && "$OUT" != *SCRIPT:* ]]'
for bad in '' prod-x 'prod --yes' 'prod extra'; do
  # shellcheck disable=SC2086
  req sync $bad
  check "sync refused: '$bad'" '[[ $RC -eq 2 && "$OUT" != *SCRIPT:* ]]'
done
start_relay deny
req sync prod
check 'sync prod, dialog denied -> exit 3, no snapshot, not run' '[[ $RC -eq 3 && "$OUT" != *SCRIPT:* && ! -e "$work/ddev.log" ]]'
start_relay allow
req sync prod
check 'sync prod, allowed -> snapshot first, then sync.sh with no argument' \
  '[[ $RC -eq 0 && "$OUT" == *"SCRIPT:sync ARGS:"$'"'"'\n'"'"'* ]] && grep -q "FAKE-DDEV:snapshot --name relay-before-sync-" "$work/ddev.log"'
touch "$work/snapshot-fails"
req sync prod
check 'sync prod: failed snapshot -> nothing run, lock released' \
  '[[ $RC -eq 1 && "$OUT" == *"snapshot failed"* && "$OUT" != *SCRIPT:* && ! -d "$STATE/locks/site.db-job" ]]'
rm "$work/snapshot-fails"
mkdir -p "$site/public" && ln -s "$work" "$site/public/uploads"
req sync prod
check 'sync: public/uploads is a symlink -> refused' '[[ $RC -eq 2 && "$OUT" == *"public/uploads is a symlink"* ]]'
rm "$site/public/uploads"

mkdir -p "$STATE/locks/site.db-job" && echo $$ > "$STATE/locks/site.db-job/pid"
req upgrade local
check 'one database job per project: upgrade waits for a running job' '[[ $RC -eq 1 && "$OUT" == *"another database job"* && "$OUT" != *SCRIPT:* ]]'
req ee-migrate staging status
check 'one database job per project: ee-migrate shares the lock' '[[ $RC -eq 1 && "$OUT" == *"another database job"* ]]'
rm -rf "$STATE/locks/site.db-job"

# The real ee-migrate.sh sources its library through a variable with a $HOME default.
printf 'helper() { :; }\n' > "$HOME/sync-lib.sh"
cat >> "$site/.admin-scripts/ee-migrate.sh" <<'EOS'
load_lib() {
  local lib
  lib="${EE_MIGRATE_FUNCTIONS:-$HOME/sync-lib.sh}"
  source "$lib"
}
EOS
OUT=$(approve_tty y --approve ee-migrate site)
check "--approve: ee-migrate's lib=\${EE_MIGRATE_FUNCTIONS:-\$HOME/…}; source \"\$lib\" resolves and is pinned" \
  '[[ "$OUT" == *"Sources $HOME/sync-lib.sh"* && "$OUT" == *"site: approved"* ]]'
req ee-migrate staging status
check 'ee-migrate with a pinned library still runs' '[[ $RC -eq 0 && "$OUT" == *"ARGS:staging status"* ]]'

echo '# edited' >> "$site/.admin-scripts/ee-migrate.sh"
OUT=$(approve_tty y --approve-ee-migrate site)
check '--approve-ee-migrate still works' '[[ "$OUT" == *"site: approved"* ]] && cmp -s "$APPROVED" "$site/.admin-scripts/ee-migrate.sh"'
OUT=$(approve_tty y --approve nonsense site)
check '--approve with an unknown script is a usage error' '[[ "$OUT" == *"usage:"* ]]'

# --- sandbox-domains (ai-devcontainer 2.x) -------------------------------------------------
DC="$site/.devcontainer/domains.conf"
printf '# mine\n[allow]\n\n[block]\n' > "$DC"
# The kit 2.x client's protocol line; CPSRELAY1 (above) stays accepted for 1.x containers.
req2() {
  local line
  OUT="" RC=99
  exec 3<>"/dev/tcp/127.0.0.1/$PORT" || return
  { printf 'AIRELAY1\n%s\n%s\n%s\n' "$TOKEN" /workspace "$#"; printf '%s\n' "$@"; } >&3
  while IFS= read -r line <&3; do
    if [[ "$line" == $'\x1e'EXIT\ * ]]; then RC=${line#$'\x1e'EXIT }; break; fi
    OUT+="$line"$'\n'
  done
  exec 3<&-
}
start_relay deny
req2 sandbox-domains allow api.example.com 'webhook test'
check 'allow, dialog denied -> exit 3, file unchanged' '[[ $RC -eq 3 ]] && ! grep -q api.example.com "$DC"'
req2 sandbox-domains block ads.example.com ''
check 'block needs no dialog' '[[ $RC -eq 0 ]] && sed -n "/^\[block\]/,\$p" "$DC" | grep -q "^ads.example.com"'
req2 sandbox-domains block claude.ai ''
check 'Claude Code hosts cannot be blocked' '[[ $RC -eq 2 && "$OUT" == *"can'"'"'t be blocked"* ]]'
for bad in 1.2.3.4 '*.example.com' 'https://x.example.com' com 'a b.example.com' 'x.example.com/path'; do
  req2 sandbox-domains allow "$bad" ''
  check "invalid name refused: $bad" '[[ $RC -eq 2 ]]'
done
start_relay allow
req2 sandbox-domains allow API.Example.com 'webhook test'
check 'allow, dialog allowed -> saved in [allow], lower-case, with the reason' \
  '[[ $RC -eq 0 ]] && sed -n "/^\[allow\]/,/^\[block\]/p" "$DC" | grep -q "^api.example.com .*webhook test"'
req2 sandbox-domains allow api.example.com ''
check 'allowing twice changes nothing' '[[ $RC -eq 0 && "$OUT" == *"nothing to change"* ]] && [[ $(grep -c "^api.example.com" "$DC") -eq 1 ]]'
req2 sandbox-domains allow ads.example.com ''
check 'a blocked name must be unblocked first' '[[ $RC -eq 2 && "$OUT" == *unblock* ]]'
req2 sandbox-domains unblock ads.example.com ''
check 'unblock (dialog allowed) removes it from [block]' '[[ $RC -eq 0 ]] && ! grep -q "^ads.example.com" "$DC"'
req2 sandbox-domains block api.example.com ''
check 'block moves a name out of [allow]' \
  '[[ $RC -eq 0 ]] && ! sed -n "/^\[allow\]/,/^\[block\]/p" "$DC" | grep -q "^api.example.com" && sed -n "/^\[block\]/,\$p" "$DC" | grep -q "^api.example.com"'
check 'comments in domains.conf are kept' 'grep -q "^# mine" "$DC"'
req2 sandbox-domains list
check 'list prints domains.conf' '[[ $RC -eq 0 && "$OUT" == *"[block]"* ]]'
check 'domain requests are logged' 'grep -q "site BLOCKED sandbox-domains block ads.example.com" "$STATE/relay.log"'
mv "$DC" "$DC.real"; ln -s "$DC.real" "$DC"
req2 sandbox-domains block x.example.com ''
check 'a symlinked domains.conf is refused' '[[ $RC -eq 1 && "$OUT" == *link* ]]'
rm "$DC"; mv "$DC.real" "$DC"
# A project without DDEV still gets domain requests, but no ddev commands.
rm "$site/.ddev/config.yaml"
req2 logs
check 'ddev commands refused for a project without DDEV' '[[ $RC -eq 2 && "$OUT" == *"no DDEV config"* ]]'
req2 sandbox-domains block y.example.com ''
check 'domain requests still work without DDEV' '[[ $RC -eq 0 ]]'

[[ $fail -eq 0 ]] && echo "All $pass tests passed" || echo "ddev-relay: $pass passed, $fail failed"
[[ $fail -eq 0 ]]
