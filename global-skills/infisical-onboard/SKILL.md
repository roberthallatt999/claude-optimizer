---
name: infisical-onboard
description: >-
  Move a CPS site's secrets into the Mac's Infisical and manage them with
  .admin-scripts/push-env.sh: preflight, install the script, import the local, staging and
  production env files, put the GitHub deploy secrets in Infisical, ship, tighten the server
  file's mode. Use when the developer asks to move a site or app to Infisical, onboard a repo to
  push-env, "set up push-env", or update push-env across sites. SSH-deployed sites only
  (ExpressionEngine, Coilpack, Craft, Laravel).
---

# Onboard a site to Infisical with push-env.sh

Spec: claude-config-repo `docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.
Progress lives in the site's own repo: after every step, add a line to its `.okf/log.md`
(`infisical-onboard: step <N> done`, plus anything odd found on the server). To resume, read the
last such line. Nothing about one site goes in claude-config-repo.

## Rules

- Infisical commands and `push-env.sh` run on the Mac, **by the developer**. Hand them the command.
- Names only, never values. Never open an env file, `secrets.yaml` or the server's env file.
- Every production step (import prod, github, chmod) is a command handed over, never run.
- The safety hook blocks command text: no `.env` in a command, `git commit -F <file>` for
  messages that need it, no `for` loops in ssh commands, `git rev-parse` instead of a `.git` path.
  It also blocks the server file's full path (even for `stat`), the old YAML file's name and
  `manage.secrets` patterns: match README lines by their text, and let `push-env.sh` report modes.
- Pushing `main` deploys. Ship only with the developer's yes, through `cps-ship.sh`.

## Steps

| # | Who | Step |
|---|---|---|
| 0 | Claude | Preflight (below). Stop and report if the env file isn't dotenv or isn't where the stack profile expects. |
| 1 | Claude | `bash <kit>/push-env-install.sh <repo>`; settle every `TODO` with the developer (edit the gitignored copy). |
| 2 | Developer | Create or confirm the Infisical project (`website-<repo>` / `app-<repo>`), then `infisical init` in the repo. Claude commits `.infisical.yaml` (project ID only). |
| 3 | Developer | `.admin-scripts/push-env.sh import local`, `import staging` (if set), `import prod`. Each prints "Imported and verified". A "value differs" name is fixed in the UI. |
| 4 | Developer | Type the GitHub secret names into `prod` → `/github-actions` from the old `secrets.yaml`, except `SSH_PRIVATE_KEY`: set it from its key file (see "The SSH deploy key" below). `.admin-scripts/push-env.sh` must show every target "Up to date" and "All N names are in both". |
| 5 | Developer | `.admin-scripts/push-env.sh github`. Claude confirms with `gh secret list --json name,updatedAt`: every date must be today, or the push didn't happen. |
| 6 | Claude | Branch from the site's integration branch: README "Secrets" section, `.okf/integrations/infisical.md` from `okf-integration.md`, `.okf/index.md` link, `.okf/log.md` line, `git rm` the old uploader (`.github/deploy-scripts/manage-secrets.sh`), workflow missing-secret message → "Add them to Infisical (<project>, prod, folder /github-actions), then run .admin-scripts/push-env.sh github on the Mac". Run `okf-check.sh`. Ship with the developer's yes; the deploy tests the GitHub secrets (`gh run watch`). |
| 7 | Developer | For each server file the check reports with a wrong mode: `ssh <host> 'chmod 600 <file>'`, then load the site at once; rollback `chmod 644`. |
| 8 | Developer | Delete the old `secrets.yaml` once the deploy succeeded. |

## The SSH deploy key

Never paste `SSH_PRIVATE_KEY` into the Infisical web form: it joins the key's lines, and the deploy
then fails at "Upload deployment archive" with `ssh.ParsePrivateKey: ssh: no key found`. Hand the developer these, run in the repo.

**First choice: the key that deploys today.** Take it from the old YAML file the uploader read.
Its path is `SECRETS_FILE` in `.github/deploy-scripts/manage-secrets.sh` (the repo root on some
sites, `.github/deploy-scripts/` on others); the uploader read the key at `.ssh.private_key` and the
server values under `.deployment.production` (check the script: `git show` it if already removed).
`mktemp` makes a mode-600 file, removed at the end:

`k=$(mktemp) && yq -r '.ssh.private_key' <old-file> > "$k" && ssh-keygen -l -f "$k" && infisical secrets set SSH_PRIVATE_KEY=@"$k" --env=prod --path=/github-actions; rm -f "$k"`

**Fallback, when the old file has no key:** match `ssh <host> 'ssh-keygen -lf ~/.ssh/authorized_keys'`
against `for f in ~/.ssh/*.pub; do ssh-keygen -lf "$f"; done`, then
`infisical secrets set SSH_PRIVATE_KEY=@$HOME/.ssh/<deploy-key> --env=prod --path=/github-actions`.
Fingerprint matching can pick the wrong key: a key in `authorized_keys` of the
ssh alias's login isn't necessarily one `SERVER_USER` accepts.

**Check** it reads as a key (several lines and a fingerprint, nothing secret printed):
`k=$(mktemp) && infisical secrets get SSH_PRIVATE_KEY --env=prod --path=/github-actions --plain --silent > "$k" && wc -l < "$k" && ssh-keygen -l -f "$k"; rm -f "$k"`

`attempted methods [none]` in the deploy log means no key was parsed (format: set it from a file).
`[none publickey]` means a readable key the server rejected: the wrong key, or a mistyped
`SERVER_USER`/`SERVER_HOST`. Compare those with the old file without printing them:
`for n in SERVER_HOST SERVER_USER; do a=$(yq -r ".deployment.production.$n" <old-file> | tr -d '\n' | shasum); b=$(infisical secrets get $n --env=prod --path=/github-actions --plain --silent | tr -d '\n' | shasum); [ "$a" = "$b" ] && echo "$n SAME" || echo "$n DIFFERS"; done`.
A failed upload changes nothing on the server. Keep the old file until a deploy passes (step 8).

## Preflight (step 0)

1. Stack: `ee/system/ee` + `artisan` = Coilpack; `system/ee` = EE; `craft` = Craft; `artisan` = Laravel.
2. Where the server file comes from: `git grep -n -E 'shared/|SHARED_DIR|ln -s' -- .github/deploy-scripts`
   (a `shared/<file>` link wins; otherwise base-deploy.yml links `<base>/.env`). Confirm with a
   names-only listing: `ssh <host> 'ls -la <base> <base>/shared'`.
3. Staging: `ee-migrate.sh` `HAS_STAGING`, or a `deploy-*stag*.yml` workflow. Not `upgrade.sh`.
4. GitHub: `gh secret list --json name -q '.[].name'`; the old uploader under `.github/deploy-scripts/`.
5. Stack checks: Laravel — does any deploy run `config:cache`? (then a pushed `.env` needs a
   re-cache); `APP_KEY` (Laravel) and `CRAFT_SECURITY_KEY` (Craft) must import unchanged — the
   import's verify proves it.

## Updating every site

`bash <kit>/push-env-install.sh <repo>...` keeps each site block. Then the developer runs
`.admin-scripts/push-env.sh` in each; every target should still be "Up to date".
