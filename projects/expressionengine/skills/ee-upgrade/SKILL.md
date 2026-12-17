---
name: ee-upgrade
description: >
  Upgrade ExpressionEngine core (for example 7.5.27 to 7.6.0) through the site's own
  .admin-scripts/upgrade.sh: local DDEV first, then staging, then production, database before code at
  each tier. Use when the developer asks to upgrade, update or patch ExpressionEngine, move to the latest
  EE release, or apply an EE security release. Not for add-on updates or migrations (use ee-migrate).
---

# EE Upgrade

`.admin-scripts/upgrade.sh` does the upgrade itself: a timestamped database backup, then EE's own
`eecli.php update`, which downloads the release from update.expressionengine.com, replaces `system/ee`
and the EE themes, and updates the database. This skill wraps it in checks before and after. Do the
steps in order.

The script is gitignored (`/.admin-scripts`), so it exists only on the developer's machine and differs
per site. Read it before every upgrade; never assume another site's paths, targets or branch mapping.

**Where you are decides how each tier runs.** `head -2 /usr/local/bin/ddev 2>/dev/null` printing a
"Stand-in for `ddev`" comment means you are in the Claude dev container. There, every tier goes through
the DDEV relay, which runs the developer's approved copy of `upgrade.sh` on the Mac with real DDEV and
their SSH: `ddev upgrade local`, `ddev upgrade staging`, `ddev upgrade prod`. Staging and production open
an Allow/Deny dialog on the Mac, and that Allow is the developer's approval for the run. Outside the
container you run the script directly, and the remote tiers stay with the developer (step 4).

## 1. Preflight (read-only)

1. **Read the script.** `.admin-scripts/upgrade.sh`: note the targets in its `case` block (a site with no
   staging refuses `dev`), the server paths, and its header line saying which branch deploys to which
   server. If the script is missing, stop and tell the developer; do not write one.
2. **Versions.**
   - Current: `grep -oE "APP_VER', '[^']+'" system/ee/legacy/libraries/Core.php`. Don't use
     `ddev ee version` for this: it prints only the build date and the PHP version.
   - Latest: `curl -sS https://api.github.com/repos/ExpressionEngine/ExpressionEngine/releases/latest`
     (`tag_name`, `body`).
3. **Read what changed** between the two versions: the release notes (`body`) of each release in between,
   and the version notes from GitHub, because docs.expressionengine.com refuses fetch tools:
   `curl -sS -H 'Accept: application/vnd.github.raw' https://api.github.com/repos/ExpressionEngine/ExpressionEngine-User-Guide/contents/docs/installation/version-notes.md`.
   Flag any manual step, a new PHP or MySQL minimum (compare with `php_version` in `.ddev/config.yaml`),
   and anything touching an add-on in `system/user/addons/`. A major version (7 to 8) is out of scope:
   stop and plan it with the developer.
4. **Reachability** (outside the dev container only; there, the relay runs the updater on the Mac). The
   updater calls only `update.expressionengine.com`:
   `curl -sS -D - -o /dev/null --max-time 15 https://update.expressionengine.com | grep -iE '^(HTTP|server)'`.
   A `Server: squid` line means a firewall blocked it, whatever the status code; any other response
   (EE's nginx answers a bare GET with 403 or 500) means it is reachable.
5. **Branch.** Cut `upgrade/<version>` from the production branch (`main`), not from `staging`, which is
   often ahead with unreleased work. Before switching, check `git status`: stop on real uncommitted
   changes. Files the dev container mounts read-only (`.devcontainer/`, `.claude/hooks/`,
   `ai-config.conf`) can't be swapped by `git switch` and then show as modified. Leave them unstaged.
6. **Fresh local data** (optional, when the local database is stale): copy production into DDEV so the
   upgrade is rehearsed on current data. In the dev container: `ddev sync prod` (the Mac asks first and
   takes a DDEV snapshot). Outside it, `cd .admin-scripts && ./sync.sh`, only after the developer's yes,
   since it replaces the local database. Never `sync.sh dev`: it pushes local data to staging.
7. **Schema baseline** (sites with the `cps_tools` add-on, listed by `ddev ee list | grep cps:`):
   `ddev ee cps:schema-check --baseline=system/user/cache/schema-pre-<version>.json`

Report the versions, anything flagged in step 3, and the plan in a few lines. Continue without waiting
unless step 3 found a manual step or a blocker.

## 2. Local upgrade

- **In the dev container:** run `ddev upgrade local`. Don't run `upgrade.sh` or `ddev ee update` there:
  EE's updater can't parse responses through the container's HTTPS proxy, so it fails with
  `command_update_unable_to_get_version_info` even when the host is allowed. The relay runs it on the
  Mac, inside the real DDEV web container, with no proxy.
- **Outside it:** run exactly `cd .admin-scripts && ./upgrade.sh local`.

The script backs up the database first and aborts if that fails; don't take a second backup. Note the
`pre_upgrade_<timestamp>` backup name it prints. If its "ExpressionEngine x.y.z" line shows the PHP
version, ignore it (step 1.2 has the real check).

If the relay answers that `upgrade.sh` isn't approved, or changed since it was approved, stop and give the
developer the command it printed (`perl ~/.cache/ai-devcontainer/relay/ddev-relay.pl --approve upgrade
<project>`), to run in a terminal on the Mac. It shows the diff and asks them; wait for their answer. The
same applies to a file the script sources.

`command_update_unable_to_get_version_info` outside the container means the update server was
unreachable (step 1.4); the backup ran but nothing else changed. For any other failure, read the output
and stop. Restore only with the developer's agreement, from the backup it named.

## 3. Verify locally

Every check must pass before anything is committed:

1. **Version:** `APP_VER` in `Core.php` is the target, and `app_version` in `system/user/config/config.php`
   matches it.
2. **Scope:** `git status --short` shows changes only under `system/ee/`, the EE themes folder
   (`public/themes/ee/` or the site's equivalent) and `system/user/config/config.php`. No `installer`
   folder is left in `system/ee/`. Anything else: stop and explain.
3. **Schema:** `ddev ee cps:schema-check --compare=system/user/cache/schema-pre-<version>.json` reports
   no new failures.
4. **Caches and logs:** `ddev ee cache:clear`, then `ddev ee cps:logs -s 1h` shows no new errors.
5. **Pages:** the home page in each language (for example `/` and `/fr/`) and the control panel login
   (`eecp.php` or the site's CP entry) return 200 with no PHP error text. Fetch with `curl -sk` against the
   local URL from `CLAUDE.md`.
6. **Developer check:** ask the developer to log in to the local control panel, open an entry and save it,
   and look at Add-ons for update notices. Wait for the answer.

Then commit on the branch: `chore(ee): upgrade ExpressionEngine <old> → <new>`. Stage the paths from
check 2 by name, never `git add -A`.

## 4. Remote tiers

Order at each tier: **database first, then code.** The server's `eecli.php update` upgrades the database
and that release's files; the deploy that follows ships the same files from git.

| Step | In the dev container | Outside it |
|---|---|---|
| Staging database | `ddev upgrade staging`; the Mac's dialog is the approval | `cd .admin-scripts && ./upgrade.sh dev --yes`, only after the developer's yes for this step |
| Merge `upgrade/<version>` into `staging` (`--no-ff`), push `staging` | After a separate yes for the push | Same |
| Production database | `ddev upgrade prod`; the dialog names PRODUCTION and is the approval | The developer runs `./upgrade.sh prod` in their own terminal |
| Fast-forward `main` onto the upgrade commit or merge it, push `main` | After a separate yes for the push | Same |

- Never add `--yes` to a `ddev upgrade` request: the relay adds it after the Allow click, and refuses a
  request that carries it. Never run `upgrade.sh` with no target: it defaults to production.
- A Deny, or a dialog left to time out (exit 3), ends that step. Tell the developer and wait; don't
  send the request again unless they ask.
- After each tier, check the live site's home page and CP login return 200, and record the backup name the
  script printed.
- A site with no staging (`ddev upgrade staging` says so, or the script refuses `dev`): skip the staging
  rows and go to production after the local checks pass.

## 5. Record

- The project's memory log (`.okf/log.md`, or `MEMORY.md`): one entry with old and new versions, the tiers
  done, each tier's backup name, the rollback commit (the production branch head before the merge) and the
  upgrade commit.
- Tell the developer to rerun the ee-migrate fieldtype fixtures (the ee-migrate skill's
  `references/fieldtypes/run-fixtures.sh <site-repo>`). A FAIL means a fieldtype reference is out of date
  for the new version.
- Delete the `upgrade/<version>` branch only after it is merged into both `staging` and `main`, and only
  when the developer asks.
