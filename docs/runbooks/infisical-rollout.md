# Infisical rollout

Which CPS sites get their secrets from Infisical through `.admin-scripts/push-env.sh`. The
`infisical-onboard` skill updates a row after each step (0–8, as in the skill). Spec:
`docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.

| Repo | Stack | Staging | push-env | Last step done | Notes |
|---|---|---|---|---|---|
| cps | EE | yes | 1.0.0 | 8 | moved 2026-12-17; on the template 2026-12-18 |
| cfk | EE | no | 1.0.0 | 8 | moved 2026-12-18; old file deleted 2026-12-18 |
| cpsp | EE | yes | 1.0.0 | 8 | moved 2026-12-18; server files 600, old file deleted 2026-12-18. Key had to be set with @file (UI paste broke its line breaks) |
| cyntc | EE | yes | 1.0.0 | 8 | moved 2026-12-18; server files 600 (prod was 777), old file deleted 2026-12-18. Prod shared/, images/, uploads/ still 777 |
| diabetes | Coilpack | no | 1.0.0 | 8 | moved 2026-12-21; old file deleted 2026-12-21; server file 666 to 600 |
| intranet-backend | Coilpack | no | – | – | |
| healthy-screen-use | Craft | check | – | – | |
| healthygenerations | Craft | check | – | – | |
| statements-studio | Laravel | check | – | – | links `shared/.env` |
| membercentre, docs, intranet-frontend, expenses | check | check | – | – | env source to confirm in preflight |
