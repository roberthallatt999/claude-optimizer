# Infisical rollout

Which org sites get their secrets from Infisical through `.admin-scripts/push-env.sh`. The
`infisical-onboard` skill updates a row after each step (0–8, as in the skill). Spec:
`docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.

| Repo | Stack | Staging | push-env | Last step done | Notes |
|---|---|---|---|---|---|
| org | EE | yes | 1.0.0 | 8 | moved 2026-12-17; on the template 2026-12-18 |
| site-a | EE | no | 1.0.0 | 8 | moved 2026-12-18; old file deleted 2026-12-18 |
| site-b | EE | yes | 1.0.0 | 8 | moved 2026-12-18; server files 600, old file deleted 2026-12-18. Key had to be set with @file (UI paste broke its line breaks) |
| site-c | EE | yes | 1.0.0 | 8 | moved 2026-12-18; server files 600 (prod was 777), old file deleted 2026-12-18. Prod shared/, images/, uploads/ still 777 |
| diabetes | Coilpack | no | 1.0.0 | 8 | moved 2026-12-21; old file deleted 2026-12-21; server file 666 to 600 |
| other-backend | Coilpack | no | – | – | |
| example-site | Craft | check | – | – | |
| example-site | Craft | check | – | – | |
| statements-site | Laravel | check | – | – | links `shared/.env` |
| member-site, docs, other-frontend, expenses | check | check | – | – | env source to confirm in preflight |
