# EE constants.php from the kit: owner-only write modes on every EE site

- **Status:** draft design (2026-12-21), not yet planned
- **Owner:** Robert
- **Applies to:** every repo on an ExpressionEngine stack: `expressionengine` (cps, cfk, cpsp, cyntc),
  `coilpack` (diabetes, intranet-backend), `ee-nextjs` (no CPS site today)
- **Part of:** companion spec B in `2026-12-18-push-env-fleet-design.md` (server hardening). This
  spec covers only EE `constants.php`; upload/backup modes on the servers and base-deploy's env
  loading stay in B.
- **Depends on:** kit commit `34b2540` (EE and Coilpack stacks block `database.php` and
  `local.config.php` by name, not the whole `system/user/config/` folder).

## 1. Problem

ExpressionEngine creates uploads, image sizes and cache files with `FILE_WRITE_MODE` 0666 and
folders with `DIR_WRITE_MODE` 0777 (`system/ee/ExpressionEngine/Config/constants.php`), so every
account on the server can write to them. EE lets a site override those defaults: it merges the
array returned by `<system dir>/user/config/constants.php` over its own
(`ExpressionEngine/Boot/boot.php`, lines 27–37). Coilpack loads the same file the same way
(`vendor/expressionengine/coilpack/src/boot.php`, line 21).

Each site got the override by hand between 2026-12-17 and 2026-12-18:

| Repo | Stack | System dir | constants.php | Tracked |
|---|---|---|---|---|
| cps | EE | `system` | same content | yes (`806f9dbf4`, 2026-12-17) |
| cfk | EE | `system` | same content | yes (`a4934fca`, 2026-12-18) |
| cpsp | EE | `system` | same content | yes (`3b646f1b`, 2026-12-18) |
| cyntc | EE | `system` | same content | yes (`f51e3d99`, 2026-12-18) |
| diabetes | Coilpack | `ee/system` | same content | **no**: the pre-commit guard blocked it (kit `79074a9`) |
| intranet-backend | Coilpack | `ee/system` | same content | **no** |

"Same content" means byte-identical (`shasum` starts `4c9776ce`). The two Coilpack sites
therefore still run production on 0666/0777: the file is on the developer's Mac only.

Goal: the kit owns this file. A new EE site gets it on its first `ai-config` run, an existing one
keeps it current on `--refresh`, and nobody copies it by hand again.

## 2. Scope

In: installing and updating `<system dir>/user/config/constants.php` on the three EE stacks; the
guard letting Claude read and commit it; tests; the rollout to the six sites.

Out: changing modes of files that already exist on the servers (spec B); other EE constants;
non-EE stacks; committing or deploying on a site's behalf (the kit never commits).

Decisions taken:

| Decision | Choice |
|---|---|
| Who owns the file | the kit, as a shipped file installed with `install_file` |
| Content | byte-identical to today's copies, so the six sites match it and need no change |
| A site that needs other modes | edits its copy (the kit keeps it and stages the new version in `.claude/ai-config/pending/`), or lists the path under `[exclude]` in `ai-config.conf` |
| Where it is installed | `$EE_SYSTEM_DIR/user/config/constants.php` (`system`, a renamed system folder, or `ee/system` on Coilpack) |
| Guard | no special rule: after `34b2540` the file is outside every protected pattern; a test pins that |

## 3. Design

### 3.1 Template

One file, `projects/expressionengine/site-files/constants.php`, used by all three EE stacks. Its
content is exactly today's file:

```php
<?php
// Modes EE uses for files and folders it creates (uploads, image sizes, caches).
// EE's defaults (0666 / 0777) let every account on the server write to them. PHP runs as
// the files' owner on our server, so owner-only write is enough.
return [
    'FILE_WRITE_MODE' => 0644,
    'DIR_WRITE_MODE' => 0755,
];
```

Confirm the bytes against `cps/system/user/config/constants.php` when creating it. If they don't
match, every site would see its copy as "edited" and get a pending file instead of a silent match.

No `{{PLACEHOLDERS}}`: the file is the same everywhere, so it goes through `install_file` directly,
not `render_template`.

### 3.2 Install step in `setup-project.sh`

After `EE_SYSTEM_DIR` is detected (line ~783), and only when the stack is `expressionengine`,
`coilpack` or `ee-nextjs` **and** EE is really there (`$EE_SYSTEM_DIR/ee` exists or
`$EE_SYSTEM_DIR/user/config/config.php` exists, the same test as line ~819):

```bash
install_shipped_file "$SCRIPT_DIR/projects/expressionengine/site-files/constants.php" \
  "$PROJECT_DIR/$EE_SYSTEM_DIR/user/config/constants.php"
```

`install_file` already gives the behaviour wanted:

| Site's copy | Result |
|---|---|
| missing | added, recorded in the manifest |
| same bytes as the template | nothing written; manifest recorded (all six sites today) |
| unedited since the kit wrote it, template changed | updated; previous copy in `.claude/ai-config/backups/` |
| edited by the developer | kept; new version staged in `.claude/ai-config/pending/` |
| path under `[exclude]` | skipped |

Backups go to `$AI_CONFIG_DIR/backups/…`, not next to the file, so no stray copy lands in
`user/config/` and ships to production.

When the step adds or updates the file, the summary says so in its own line. This file deploys, so
the developer needs to see it:

```
  ✓ Added ee/system/user/config/constants.php — deploys with the site: commit it and ship
```

The kit does not `git add` it.

### 3.3 Guard

After `34b2540` nothing in the EE or Coilpack `protected-paths.conf` covers `constants.php`, and
the guard's built-in `config.php` / `config.local.php` / `*.key` rules don't either. Add tests so
a later change can't bring the folder-wide block back:

- Read, `git add` and the pre-commit check of `constants.php` pass under `system/`, `ee/system/`
  and a renamed system dir (e.g. `lcmin/`).
- `config.php`, `config.local.php`, `database.php`, `local.config.php` and `license.key` in the
  same folders stay blocked.

The `Read(**/system/user/config/**)` settings rule that older kits wrote (cpsp kept one) is
removed by `--refresh` since `3ff68ba`. Check each site's `.claude/settings.local.json` after the
refresh.

### 3.4 Docs

- `docs/guides/safety.md` and the EE / Coilpack `AGENTS.md.template`: one line saying the kit ships
  `constants.php` (owner-only write modes) and that it holds no secrets.
- `docs/guides/project-policy.md`: the `ai-config.allow` example uses
  `system/user/config/constants.php`. Swap it for another example, since the file no longer needs
  vouching for.
- `CLAUDE.md` "Recent Changes": one entry, with the version bump.

## 4. Tests

New `test-ee-constants.sh` (wired into `run-tests.sh`), each case on a scratch project:

1. EE stack, file missing → added at `system/user/config/constants.php`, byte-identical to the
   template.
2. Coilpack layout (`ee/system/ee` present) → added at `ee/system/user/config/constants.php`.
3. Renamed system dir named in `admin.php` → added under that folder.
4. File already present and identical → no write, no backup, manifest recorded.
5. Developer-edited file → kept unchanged; pending copy staged.
6. Path under `[exclude]` → not created.
7. Non-EE stack (craftcms, laravel) → nothing created.
8. `--dry-run` → reports "Add …", writes nothing.
9. Guard cases from 3.3.

## 5. Rollout

1. Push kit `main` (the commits since `origin/main`, including `34b2540`, `3ff68ba`, `d3d02bd` and
   this change). Needs Robert's yes.
2. `ai-config --refresh` in cps, cfk, cpsp, cyntc: expected result is no change to `constants.php`
   (manifest recorded only). Anything else means the template bytes are wrong: stop and fix the
   template.
3. diabetes and intranet-backend: refresh, then commit `ee/system/user/config/constants.php`. The
   pre-commit guard must now allow it (that's the test that the kit change worked).
4. Ship each Coilpack site with `cps-ship.sh` and Robert's yes. **This is a production behaviour
   change**: files and folders EE creates from then on are 644/755. Existing files keep their
   modes.
5. Verify on each Coilpack site after the deploy: upload a test image in the control panel, then
   `ssh <host> 'ls -l <uploads dir>'` (a listing shows names and modes only). Expect `-rw-r--r--`
   owned by the site user, then delete the test image. If PHP turns out to run as a different user
   than the files' owner, owner-only write would break uploads: roll back with the deploy
   workflow's `rollback` input and reopen this design.

## 6. Open questions

- **ee-nextjs:** no CPS site uses it. Ship the step for it anyway (same EE), or leave it out until
  one does? Suggested: include it, since the test cost is one case.
- **PHP user on each server:** the file's comment says PHP runs as the files' owner. That is true
  where cps, cfk, cpsp and cyntc have run with it since 2026-12-17/18. Step 5 confirms it for the
  Coilpack servers before relying on it.
