---
type: Integration
title: Infisical secrets and push-env.sh
description: Where the site's env values and GitHub deploy secrets live (the Mac's Infisical) and how they reach local, the servers and GitHub (.admin-scripts/push-env.sh, never the deploy).
tags: [secrets, deploy, infisical]
status: stable
generated: { by: claude-code/<model>, at: <ISO 8601> }
stale_after: <ISO 8601, six months on>
sources:
  - id: script
    resource: .admin-scripts/push-env.sh
  - id: yaml
    resource: .infisical.yaml
---

# What it does

Infisical holds the values the site reads from `<LOCAL_ENV_FILE>`. It runs on the developer's Mac
(`http://localhost:8088`), so GitHub Actions can't reach it and the deploy doesn't use it. Project
`<project name>`; its ID is in `.infisical.yaml`.[^yaml] Environments: `dev` (local)<, `staging`>,
`prod`. GitHub deploy secrets are in `prod` → `/github-actions`.

The server file `<PROD_ENV_FILE>`< and `<STAGING_ENV_FILE>`> is written from the Mac with
`.admin-scripts/push-env.sh` (gitignored; installed by claude-config-repo `push-env-install.sh`):[^script]

- `./push-env.sh` compares every target and GitHub with Infisical by name, and reports file modes;
- `./push-env.sh local|staging|prod` writes one (servers ask first; production needs `prod` typed);
- `./push-env.sh github` sets the deploy secrets.

# Rules for Claude

- Infisical commands and `push-env.sh` run on the Mac, by the developer.
- Report names only, never values.
- A server push is a remote config change: hand the command to the developer.

[^script]: `.admin-scripts/push-env.sh`
[^yaml]: `.infisical.yaml`
