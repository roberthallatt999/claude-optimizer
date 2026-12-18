# push-env fleet: site secrets from Infisical on every CPS site

- **Status:** approved design (2026-12-18), not yet planned
- **Owner:** Robert Hallatt
- **Applies to:** every CPS repo that deploys over SSH: ExpressionEngine (cps, cfk, cpsp, cyntc),
  ExpressionEngine on Coilpack (diabetes, intranet-backend), Craft (healthy-screen-use,
  healthygenerations), Laravel (statements-studio, expenses), and the other SSH apps (membercentre,
  docs, intranet-frontend) once their env source is confirmed
- **Companion spec (not yet written):** B, server hardening: upload and backup modes, EE
  `constants.php`, kit protected-path rule, base-deploy's env loading

## 1. Problem

Site secrets live in three places that drift: each server's env file, GitHub Actions secrets
(uploaded from a gitignored `secrets.yaml` by `manage-secrets.sh`), and the local env file. A
self-hosted Infisical now runs on the developer's Mac (`http://localhost:8088`) as the one source.
cps (2026-12-17) and cfk (2026-12-18) were moved by hand with `.admin-scripts/push-env.sh`; the two
copies already differ (cfk added a staging skip), and the cfk import into Infisical was ad hoc shell.

Goal: the same move, done the same way, for every SSH site, with one tested script, an installer
that keeps per-site settings, and a runbook skill.

## 2. Scope

In: SSH-deployed sites whose server env file is dotenv format (`NAME=value`), their local env file,
and their GitHub Actions deploy secrets.

Out (for now): Cloudflare/Vercel platform secrets; local-only repos with no deploy; file secrets
such as Craft's `config/license.key`; changing a site's deploy so its env file moves to `shared/`
(a separate decision per site); everything in spec B.

Decisions taken:

| Decision | Choice |
|---|---|
| Infisical layout | one project per repo (`website-<repo>` / `app-<repo>`); environments `dev`, `staging` (if the site has one), `prod`; GitHub deploy secrets in `prod` → `/github-actions` |
| Shared project with secret references | no: `push-env.sh` exports with `--expand=false` so values containing `$` arrive unchanged, and references need expansion |
| Packaging | template + installer + skill, the ee-migrate pattern |
| Import into Infisical | a script mode, not runbook commands |

## 3. Components

| Unit | Path in claude-config-repo | Job |
|---|---|---|
| Template script | `projects/common/templates/push-env/push-env.sh` | the only copy of the logic; site settings between markers |
| Installer | `push-env-install.sh` (repo root, beside `ee-migrate-install.sh`) | copy the template into a site, keep or pre-fill its settings |
| Tests | `test-push-env.sh` (picked up by `run-tests.sh`) | script and installer against stub `infisical`, `ssh`, `gh` |
| Skill | `global-skills/infisical-onboard/SKILL.md` (linked by `link-global-skills.sh`) | the per-site runbook |
| Note template | `global-skills/infisical-onboard/okf-integration.md` | the site's `.okf/integrations/infisical.md` |
| Rollout tracker | `docs/runbooks/infisical-rollout.md` | one row per repo: stack, staging, last step done |

## 4. The script (`push-env.sh`)

### 4.1 Commands

| Command | Effect |
|---|---|
| `./push-env.sh` | compare every configured target and GitHub with Infisical, by name; report each server file's mode; change nothing |
| `./push-env.sh local\|staging\|prod` | write one env file from Infisical; servers ask first (`y`; production needs `prod` typed) |
| `./push-env.sh github` | set `GITHUB_SECRET_NAMES` from Infisical; asks first |
| `./push-env.sh import local\|staging\|prod` | one-time load of an existing env file into Infisical (4.3) |

A target whose file setting is empty is skipped by the check and refused by name ("no staging
target"). This covers sites without staging and sites whose deploy writes the env file from GitHub
secrets (managed by `github` only).

### 4.2 Site config block

```sh
# >>> site config
SITE_NAME="Caring for Kids"
SSH_HOST="websvr-cfk"
LOCAL_ENV_FILE=".env.php"      # repo-relative
STAGING_ENV_FILE=""            # empty = no staging target
PROD_ENV_FILE="/var/www/vhosts/cps.ca/caringforkids.cps.ca/httpdocs/shared/.env.php"  # empty = none
ENV_FILE_MODE="600"
INFISICAL_FOLDER="/"
INFISICAL_ENV_LOCAL="dev"
INFISICAL_ENV_STAGING="staging"
INFISICAL_ENV_PROD="prod"
GITHUB_SECRET_NAMES="SERVER_HOST SERVER_USER SSH_PRIVATE_KEY PROD_DB_HOST ..."  # empty = no github step
INFISICAL_GITHUB_ENV="prod"
INFISICAL_GITHUB_FOLDER="/github-actions"
# <<< site config
```

`PUSH_ENV_VERSION` (semver, starting `1.0.0`) sits outside the block. The script refuses to run while
any setting is `TODO`. One `SSH_HOST` serves both servers: every site today uses one host alias for
staging and production.

### 4.3 Import

1. Read the target's file: locally, or `ssh cat` into the run's private temp folder (mode 700,
   removed on any exit).
2. Format check (4.4).
3. List names already in that Infisical environment and folder. If any name in the file is there,
   refuse and list them; nothing is written. Re-importing means deleting those names in Infisical
   first.
4. Show the count and names; ask (`y`, or `prod` typed for production).
5. `infisical secrets set --file=<temp>.env --env=… --path=… --projectId=…`. Its stdout and stderr
   go to `/dev/null` because the CLI prints a table that includes values; only the exit status is
   used, and failure prints a fixed message.
6. Verify with the normal compare against the same file; it must report "Up to date". Names whose
   value changed (quotes, `#`, line breaks, Laravel `${VAR}` read as a reference) are listed for
   fixing in the UI, and the import is not reported done.

### 4.4 Format check

Before any read for import or compare and before any write, a file is refused when it starts with
`<?php`, has no `NAME=` lines, or has `export NAME=` lines (the name parser would skip them).

### 4.5 Kept from today's script

Names and checksums only, never values. Values reach servers on stdin, never a command line. Writes
are atomic in the target's folder, keep one dated backup, set `ENV_FILE_MODE` on both, refuse an
empty export or one lacking a name the current file has, and leave a matching file alone.
`github` re-checks each value is non-empty before setting it and reports "stopped after N of M" if
one can't be read.

## 5. The installer (`push-env-install.sh <repo>...`)

Never commits, never contacts Infisical or a server, never reads an env file's contents.

- **Update:** keep the block between `# >>> site config` / `# <<< site config`, replace the rest.
  The cps and cfk copies use `# ---- Site settings ----` / `# ---- End of site settings ----`; the
  installer converts those once. A copy with neither is refused.
- **New install:** pre-fill by stack, write `TODO` for anything it can't settle.

| Stack (detected by) | `LOCAL_ENV_FILE` | Server file |
|---|---|---|
| ExpressionEngine (`system/ee`) | `.env.php` | `<base>/shared/.env.php` |
| Craft (`craft`) | `.env` | `shared/.env` if the deploy script links it, else `<base>/.env` (linked by base-deploy.yml) |
| Laravel (`artisan`) | `.env` | `shared/.env` if the deploy script links it (statements-studio), else `<base>/.env` |
| EE on Coilpack (`ee/system/ee` and `artisan`: diabetes, intranet-backend) | `.env` | as Laravel: one root `.env` that `config/coilpack.php` passes to EE; no `ee/.env.php`. Neither deploy script links `shared/`, so `<base>/.env` |

Detection order: Coilpack before plain EE and plain Laravel, since a Coilpack repo matches both.

  - `SSH_HOST`: from `.admin-scripts/upgrade.sh`, `ee-migrate.sh` or `sync.sh`.
  - `<base>`: the production release path from those scripts with `/current` removed; `TODO` when the
    repo has none of those scripts. Not from GitHub (`PROD_BASE_PATH` is a secret).
  - Staging: only when `ee-migrate.sh` has `HAS_STAGING="yes"` or a `deploy-*-staging.yml` exists.
    Never from `upgrade.sh` alone: it lists staging paths for sites with no staging deploy (cfk,
    diabetes).
  - `GITHUB_SECRET_NAMES`: the `secrets.X` names in `.github/workflows/*.yml`, minus `GITHUB_TOKEN`.
  - `SITE_NAME`: `TODO`.
- **Every run:** ensure `.admin-scripts/push-env.sh` is gitignored (append once if not); print per
  repo: installed/updated, old → new version, pre-filled hosts/paths/names, remaining `TODO`s.
- Several repos per call; safe to re-run.

## 6. The skill (`infisical-onboard`)

| # | Who | Step |
|---|---|---|
| 0 | Claude | Preflight: stack; where the server env file comes from (deploy scripts + names-only `ls` on the server); staging; old uploader; `gh secret list` names. Stop on a non-dotenv file or a server file that isn't where the profile expects. |
| 1 | Claude | `push-env-install.sh <repo>`; settle `TODO`s with the developer |
| 2 | developer | create or confirm the Infisical project; `infisical init`. Claude commits `.infisical.yaml`. |
| 3 | developer | `import local`, `import staging` (if any), `import prod`; each self-verifies |
| 4 | developer | type GitHub secrets into `prod` → `/github-actions`; `./push-env.sh` all clear |
| 5 | developer | `./push-env.sh github` |
| 6 | Claude | on a branch: README section, `.okf` note from the template, remove the old uploader, point the workflow's missing-secret message at `push-env.sh github`; ship with the developer's yes. The deploy tests the new GitHub secrets. |
| 7 | developer | `chmod 600` any server env file the check reports otherwise; load the site at once (rollback `chmod 644`) |
| 8 | developer | delete the old `secrets.yaml` after the deploy succeeds |

Stack checks the skill makes outside the script: Laravel `config:cache` (a pushed `.env` needs a
re-cache if a deploy caches config; none do today), Laravel `APP_KEY` and Craft
`CRAFT_SECURITY_KEY` must survive import unchanged (step 3's verify proves it).

Rules: Infisical and `push-env.sh` run on the Mac, by the developer. Names only. Every production
step is a command handed over. Hook-safe habits: `git commit -F <file>`, no `.env` in command text,
no ssh loops. The skill updates the rollout tracker after each step.

## 7. Tests (`test-push-env.sh`)

The real script runs against stub `infisical`, `ssh` and `gh` on `PATH`, backed by temp folders.
Every stub value is a marker string; **any marker in any output fails the suite.**

| Area | Cases |
|---|---|
| Refusals | empty export; export lacking a current name; `<?php` file; `export NAME=` lines; `TODO` in the block |
| Import | fresh environment loads; existing name refuses and writes nothing; verify lists a changed value; CLI output never reaches the terminal |
| Targets | empty staging skipped by check, refused by name; set staging checked and written; empty prod handled the same |
| Writes | atomic swap; one backup; mode set; matching file untouched; wrong mode reported by the check |
| Values | `$`, quotes and `#` arrive unchanged |
| Installer | EE (cfk-like), Coilpack (detected before EE and Laravel), Craft and Laravel pre-fills; update keeps the block; old markers converted; no block refused; gitignore line added once |

## 8. Rollout

1. Build and test in the kit; publish `PUSH_ENV_VERSION=1.0.0`.
2. Update cps and cfk with the installer (marker conversion); their check must still show all clear.
3. Onboard the rest one site at a time through the skill, in tracker order: cpsp, cyntc (EE with
   staging), diabetes, intranet-backend (Coilpack), healthy-screen-use, healthygenerations,
   statements-studio, then the rest once their env source is confirmed.

## 9. Known risks

- Import verify depends on Infisical's dotenv parser; unusual values are caught, not fixed.
- `github` can stop part-way (reported); GitHub can't show values, so the deploy is the test.
- base-deploy.yml loads `<base>/.env` with `export $(grep -v '^#' .env | xargs)`, which breaks on
  values with spaces or `#`. More sites on `<base>/.env` raise the odds; fix belongs to spec B.
