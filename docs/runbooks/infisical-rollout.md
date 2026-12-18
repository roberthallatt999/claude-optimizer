# Infisical rollout

Which org sites get their secrets from Infisical through `.admin-scripts/push-env.sh`. The
`infisical-onboard` skill updates a row after each step (0–8, as in the skill). Spec:
`docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.

| Repo | Stack | Staging | push-env | Last step done | Notes |
|---|---|---|---|---|---|
| org | EE | yes | pre-1.0 | 8 | moved 2026-12-17; update with the installer |
| site-a | EE | no | pre-1.0 | 7 | moved 2026-12-18; `secrets.yaml` not yet deleted |
| site-b | EE | yes | – | – | |
| site-c | EE | yes | – | – | |
| diabetes | Coilpack | no | – | – | |
| other-backend | Coilpack | no | – | – | |
| example-site | Craft | check | – | – | |
| example-site | Craft | check | – | – | |
| statements-site | Laravel | check | – | – | links `shared/.env` |
| member-site, docs, other-frontend, expenses | check | check | – | – | env source to confirm in preflight |
