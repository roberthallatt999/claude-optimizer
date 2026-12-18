# Server hardening: file modes, backups and deploy fixes on every CPS site

- **Status:** approved design (2026-12-18), not yet planned
- **Owner:** Robert Hallatt
- **Applies to:** the same SSH sites as the push-env fleet spec (`2026-12-18-push-env-fleet-design.md`)
- **Runs alongside:** the `infisical-onboard` skill. Each site gets both passes in one visit.

## 1. Problem

Hardening done by hand on cps (2026-12-17) and audited on cfk (2026-12-18) found the same faults.
They come from shared code, so every site on `base-deploy.yml` likely has them.

| Fault | Seen on | Source |
|---|---|---|
| `shared/images`, `shared/uploads` mode 777; cfk had 43 world-writable folders and 2,888 world-writable files | cps (fixed), cfk | EE's default write modes 0666/0777 |
| Database dumps in `<base>/backups/` readable by other accounts (644); folder 755 | cps staging (fixed), cfk | `base-deploy.yml` runs `mysqldump > file` with the default umask |
| `pre_upgrade_*` dumps writable by other accounts (666) | cps, cfk | `.admin-scripts/upgrade.sh` |
| Dumps named for another site (`cyntc-*.sql` in cfk) never pruned | cfk | `base-deploy.yml` prunes only `${SITE_ID}-*.sql` |
| Database password on the `mysqldump` command line (`--password=`), visible in the server's process list while it runs | all base-deploy sites | `base-deploy.yml` line ~291 |
| Env file loaded with `export $(grep -v '^#' .env \| xargs)`, which breaks on values with spaces, quotes or `#` | sites using `<base>/.env` | `base-deploy.yml` lines 318–322 |
| Committing EE `constants.php` needs `--no-verify` | cps, cfk, and the 4 other EE sites | the kit's pre-commit guard protects the whole EE config folder, not just the files with credentials |
| Unused `mcp` add-on left in the code after uninstall | cfk (uninstalled 2026-12-18, code still present) | removed from cps 2026-12-17 |

Script-like files in upload folders: 0 found on cps and cfk. Checked every time, because a
world-writable upload folder is where one would appear.

## 2. Scope

In: file and folder modes on the server (env file, uploads, backups), each CMS's own write modes,
the three `base-deploy.yml` faults, the `upgrade.sh` dump mode, the kit's pre-commit rule, and unused
add-on code.

Out: database users and privileges (decided 2026-12-18: EE needs CREATE/ALTER for upgrades and
migrations; the check is that each site's user reaches only its own database, done once in Plesk);
the env file's own mode (push-env spec: its check reports it); web-server config; secrets rotation.

## 3. Components

| Unit | Where | Job |
|---|---|---|
| Audit script | kit `projects/common/templates/site-audit/site-audit.sh`, installed to `.admin-scripts/` by `push-env-install.sh` (one installer, two scripts) | read-only report for one site and environment |
| CMS write modes | per stack, in the site repo (4.2) | new uploads get 0644/0755 |
| Deploy fixes | `deployment-workflows/.github/workflows/base-deploy.yml` (and `base-rollback.yml` where it repeats the code) | dumps private, password off the command line, prune all dumps, safe env loading |
| `upgrade.sh` fix | kit template for `.admin-scripts/upgrade.sh` | `pre_upgrade_*` dumps 600 |
| Pre-commit rule | kit protected-paths list and its test | protect `config.php` / `config.local.php`, not the whole folder |
| Skill | kit `global-skills/site-hardening/SKILL.md` | the per-site runbook |
| Tracker | a "Hardening" column in `docs/runbooks/infisical-rollout.md` | progress per site |

## 4. Design

### 4.1 Audit script (`site-audit.sh prod|staging`)

Read-only, over the site's `SSH_HOST` (read from `push-env.sh`'s site config block, so it isn't
configured twice). Prints counts, modes and file names, never contents:

- modes of `<base>`, `shared/`, each upload folder, `backups/`, `db-backups/`;
- counts of world-writable folders and files under `shared/`;
- count of script-like files (`*.php*`, `*.phtml`, `*.phar`, `*.sh`, `*.cgi`, `*.pl`) in upload folders, with their paths if any;
- dump files: count, total size, how many aren't 600, and names that don't start with this site's ID;
- whether unused add-on code is present (EE: `system/user/addons/mcp`).

It ends with the exact fix commands for the developer to run, each saving a rollback list first
(`~/<site>-modes-<env>-<date>.tsv`, path and old mode per line), as was done for cps. It never runs a
fix itself. Exit status: 0 clean, 1 findings.

### 4.2 CMS write modes

| Stack | Setting |
|---|---|
| ExpressionEngine | `system/user/config/constants.php` returning `FILE_WRITE_MODE` 0644, `DIR_WRITE_MODE` 0755 (the cps file; Coilpack sites under `ee/`) |
| Craft | `config/general.php`: `defaultFileMode` 0644, `defaultDirMode` 0755 |
| Laravel | `config/filesystems.php` local disk `permissions` (file public 0644 / private 0600, dir public 0755 / private 0700); check the defaults before changing anything |

Known exception, not fixable here: the `jcogs_img` add-on hard-codes 0666 for generated images
(cps). The audit lists it as a known finding; a fix has to come from JCOGS.

Order on each site: the write-mode change deploys first, then the developer runs the audit's
mode-fix commands, so new uploads don't undo the fix.

### 4.3 base-deploy.yml

1. **Dumps private:** `umask 077` before `mysqldump`, and `chmod 700` on `backups/`. Existing dumps
   are fixed once per site by the audit's commands.
2. **Password off the command line:** pass it through `MYSQL_PWD` in the command's environment (or a
   temporary option file, mode 600, removed on exit) instead of `--password=`.
3. **Prune every dump:** keep the newest `BACKUP_LIMIT` of `*.sql`, whatever its prefix. Proposed:
   keep the `${SITE_ID}-*.sql` limit, and report (not delete) any other `*.sql` older than 30 days,
   so a hand-made dump isn't removed silently.
4. **Env loading:** replace `export $(… | xargs)`. First find what the deploy actually reads from the
   env file at that point (it may be nothing). If nothing, remove the line; if a few names, read
   only those names.

`deployment-workflows` is shared by every site, so this ships once, tested on one staging site
(cps) before any production deploy uses it.

### 4.4 upgrade.sh

`chmod 600` each `pre_upgrade_*` dump right after it's written (the script leaves them 666).

### 4.5 Pre-commit rule

Narrow the kit's protected path from the whole EE config folder to `config.php` and
`config.local.php`. Test: committing `constants.php` passes; committing `config.php` is still blocked.
Sites get it on their next kit refresh, after which the `constants.php` commits on cpsp, cyntc,
diabetes and intranet-backend need no `--no-verify`.

### 4.6 Skill (`site-hardening`)

| # | Who | Step |
|---|---|---|
| 0 | Claude | Run the audit for prod (and staging); show the findings. |
| 1 | Claude | Branch with the CMS write-mode file (4.2); unused add-on code removed if the developer has uninstalled it in each control panel. The developer commits if the guard still blocks. Ship with the developer's yes. |
| 2 | developer | Run the audit's fix commands (rollback list first); load the site at once. |
| 3 | Claude | Re-run the audit: exit 0 apart from known findings; update the tracker. |

## 5. Tests

- `site-audit.sh`: against a fake server tree under a temp folder (the push-env test's ssh stub):
  world-writable counts, script-like files listed, dump counts and foreign names, add-on presence,
  fix commands printed with a rollback list, never run, exit status; no file contents in the output.
- Pre-commit rule: the kit's existing protected-paths test, plus the two cases in 4.5.
- `base-deploy.yml`: a deploy to cps staging, after which the audit shows the new dump as 600 in a
  700 folder. The password change can't be observed in a test (it's about the process list while
  `mysqldump` runs), so it's checked by reading the diff.
- `upgrade.sh`: its kit test asserts the dump mode.

## 6. Rollout

1. Kit: audit script, pre-commit rule, `upgrade.sh` fix, skill. Ship.
2. `deployment-workflows`: 4.3, deployed through cps staging first.
3. cfk first (its `constants.php` branch exists and the audit findings are known), then each site as
   Robert works through it with `infisical-onboard`.

## 7. Decisions (approved 2026-12-18)

| Decision | Choice |
|---|---|
| Audit as its own script or a `push-env.sh` mode | own script, installed by the same installer |
| Foreign-named dumps | report after 30 days, don't auto-delete |
| Env loading in the deploy | remove if nothing reads it; otherwise named variables only |
