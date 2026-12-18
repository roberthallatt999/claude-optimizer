# Infisical rollout

Which CPS sites get their secrets from Infisical through `.admin-scripts/push-env.sh`. The
`infisical-onboard` skill updates a row after each step (0–8, as in the skill). Spec:
`docs/superpowers/specs/2026-12-18-push-env-fleet-design.md`.

| Repo | Stack | Staging | push-env | Last step done | Notes |
|---|---|---|---|---|---|
| cps | EE | yes | pre-1.0 | 8 | moved 2026-12-17; update with the installer |
| cfk | EE | no | pre-1.0 | 7 | moved 2026-12-18; `secrets.yaml` not yet deleted |
| cpsp | EE | yes | – | – | |
| cyntc | EE | yes | – | – | |
| diabetes | Coilpack | no | – | – | |
| intranet-backend | Coilpack | no | – | – | |
| healthy-screen-use | Craft | check | – | – | |
| healthygenerations | Craft | check | – | – | |
| statements-studio | Laravel | check | – | – | links `shared/.env` |
| membercentre, docs, intranet-frontend, expenses | check | check | – | – | env source to confirm in preflight |
