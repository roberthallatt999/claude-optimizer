# Claude Optimizer

Automated Claude Code configuration for modern web development stacks with VS Code integration.

## Project Overview

This repository provides automated Claude Code configuration deployment across **19 technology stacks** with:
- Automatic stack detection
- Memory bank for persistent context (or an OKF `.okf/` bundle with `--okf-memory`)
- A shared safety policy (deny/ask rules + a PreToolUse hook) merged into every project
- Stack-aware protected paths (`protected-paths.conf` → deny rules, hook patterns, `.claudeignore`)
- Content scanning: files are checked for credentials before Claude can read them
- A global guard for sessions outside ai-config projects, and secret checks at commit time (Claude's commits and a git pre-commit hook)
- Additive, non-destructive `--refresh` (edits are kept, backed up, and staged in `pending/`)
- Token optimization and sensitive file protection rules
- VSCode settings (formatters, Xdebug, tasks)
- 16 Superpowers workflow skills
- Global `noslop` and `humanizer` skills, linked into `~/.claude/skills/` on install and on every run
- Per-project design skills (Impeccable, web-design-guidelines, GSAP when detected), pinned in `vendor/skills.conf`
- Profiles (who you are per context: work, volunteer, side work) from a private repo at `~/.config/ai-config`
- `settings.local.json` with stack-appropriate permissions

**Repository Path:** `/Users/robert/data/business/_tools/claude-optimizer`

## Supported Stacks

### Monolithic Stacks

| Stack ID | Framework | Template Engine |
|----------|-----------|-----------------|
| `expressionengine` | ExpressionEngine 7.x | EE Templates |
| `coilpack` | Laravel + EE | Blade/Twig/EE |
| `craftcms` | Craft CMS | Twig |
| `wordpress-roots` | WordPress/Bedrock | Blade (Sage) |
| `wordpress` | WordPress | PHP |
| `nextjs` | Next.js 14+ | React/TSX |
| `docusaurus` | Docusaurus 3+ | MDX |
| `custom` | Discovery mode | Any |

### JS / Static Stacks

| Stack ID | Framework | Notes |
|----------|-----------|-------|
| `astro` | Astro 4.x | Standalone Astro (Content Collections, MDX) |
| `nuxt` | Nuxt 3 | Vue 3, Pinia, server API routes |
| `remix` | Remix / React Router v7 | Loaders/actions, Zod validation |
| `sveltekit` | SvelteKit 2 | Svelte 5 Runes, load functions, form actions |
| `t3-stack` | Next.js + tRPC + Prisma | NextAuth, shadcn/ui, Zod (detected before generic `nextjs`) |

### Headless CMS Stacks

| Stack ID | Backend | Frontend |
|----------|---------|----------|
| `craftcms-nuxt` | Craft CMS (GraphQL) | Nuxt 3 (Vue SSR/SSG) |
| `craftcms-nextjs` | Craft CMS (GraphQL) | Next.js 14+ (React SSR/SSG) |
| `ee-nextjs` | EE Coilpack (Laravel REST API) | Next.js 14+ (React SSR/SSG) |
| `astro-strapi` | Strapi (REST/GraphQL) | Astro (Islands) |
| `astro-sanity` | Sanity.io (GROQ) | Astro (Islands) |
| `astro-tina` | Tina CMS (Git-based, MDX/Markdown) | Astro (Islands) |

## Key Files

### Scripts
- `setup-project.sh` - Main deployment script (aliased as `ai-config`)
- `serve-docs.sh` - Local documentation server (aliased as `ai-config-docs`)
- `ai-config-fleet.sh` - Run `--doctor` / `--refresh` across every project under a folder (aliased as `ai-config-fleet`)
- `run-tests.sh` - Run every `test-*.sh` suite, in parallel (`-j N`; CI: `.github/workflows/tests.yml`)
- `scripts/sync-noslop.sh` - Build (or `--update`) the global `noslop` skill from its CPS overlay and pinned upstream copy
- `scripts/vendor-skills.sh` - `--list` / `--fetch` / `--bump` the third-party skills pinned in `vendor/skills.conf` (patches in `vendor/patches/`)
- `scripts/link-global-skills.sh` - Link `global-skills/*` and the private `~/.config/ai-config/skills/*` into `~/.claude/skills/` (used by `install.sh` and every `ai-config` run)
- `global-skills/noslop/scripts/profile.sh` - Print the active profile (env, nearest `ai-config.conf`, machine default)

### Template Structure
```
projects/
├── common/                    # Global/shared templates
│   ├── rules/                 # Shared memory, token, safety & design rules
│   ├── hooks/                 # safety-guard.sh (PreToolUse hook source)
│   ├── okf/                   # OKF bundle templates + template-map.sh (--okf-memory)
│   ├── orchestrator/          # --orchestrator templates (CLAUDE block + implementer agent)
│   ├── detect-frontend.sh     # Front-end stack detection (50+ frameworks/tools)
│   ├── security.settings.local.json   # Shared safety policy merged into every project
│   ├── protected-paths.conf   # Universal [deny]/[ignore] paths; each stack adds its own
│   ├── memory-protocol.md, safety-guardrails.md, engineering-practices.md, response-style.md,
│   │   code-index.md, okf-memory-protocol.md   # Managed CLAUDE.md/AGENTS.md block sources
│   └── MEMORY.md.template     # Memory bank template
├── expressionengine/          # Full Claude config
├── coilpack/                  # Full Claude config
├── craftcms/                  # Full Claude config
├── wordpress-roots/           # Full Claude config
├── wordpress/                 # Full Claude config
├── nextjs/                    # Full Claude config
├── nuxt/, remix/, sveltekit/, t3-stack/   # Standalone JS framework stacks
├── docusaurus/                # Full Claude config
├── craftcms-nuxt/             # Headless Craft CMS + Nuxt
├── craftcms-nextjs/           # Headless Craft CMS + Next.js
├── ee-nextjs/                 # Headless EE Coilpack + Next.js
├── astro/                     # Astro standalone (Content Collections, MDX)
├── astro-strapi/              # Astro + Strapi
├── astro-sanity/              # Astro + Sanity Studio
├── astro-tina/                # Astro + Tina CMS (Git-based)
└── custom/                    # Discovery mode base

global-skills/                # Linked into ~/.claude/skills/ (noslop, humanizer)
design-skills/                # Copied per project by ai-config (impeccable, web-design-guidelines, gsap-*)
vendor/skills.conf            # Repo + pinned commit for every third-party skill; vendor/patches/ for edits
profiles/example.conf         # Profile keys; real profiles live in the private ~/.config/ai-config repo

superpowers/
├── skills/                   # 16 workflow skills
│   ├── brainstorming/
│   ├── writing-plans/
│   ├── systematic-debugging/
│   ├── test-driven-development/
│   └── ...
├── commands/                 # Slash commands
└── hooks/                    # Session hooks

test-*.sh                     # 29 test suites, each independently runnable
run-tests.sh                  # Runs every test-*.sh suite, or a selected subset
ai-config-fleet.sh            # --doctor / --refresh / --list across many projects
.github/workflows/tests.yml   # CI: Ubuntu suites + shellcheck on pushes to main (Docker suite skipped)
```

## Memory System

Every deployment includes persistent memory:

| Component | Purpose |
|-----------|---------|
| `MEMORY.md` | Project memory bank (preserved on refresh) |
| Memory Protocol block | Managed `<!-- BEGIN/END MEMORY PROTOCOL -->` block in `CLAUDE.md`/`AGENTS.md` — read MEMORY.md before substantive work, log meaningful changes |
| `memory-management.md` | Memory update protocols (`.claude/rules/`) |
| `token-optimization.md` | Token efficiency rules |
| `sensitive-files.md` | Prevents reading credentials/secrets |
| `--okf-memory` | Records project memory as an OKF bundle in `.okf/` instead of `MEMORY.md` |

See `docs/guides/memory-system.md` for full documentation.

## Usage

### Deploy to a Project
```bash
# Auto-detect stack and deploy
ai-config --project=/path/to/project

# Specify stack manually
ai-config --stack=expressionengine --project=/path/to/project

# Discovery mode for unknown stacks
ai-config --discover --project=/path/to/project
```

### Update Existing Project
```bash
# --refresh auto-detects the stack from the deployed CLAUDE.md; additive (see Recent Changes)
ai-config --refresh --project=/path/to/project
```

### View Documentation
```bash
ai-config-docs  # Opens at http://localhost:8000
```

## Stack Templates

Each stack includes:

- `CLAUDE.md.template` - Main project context
- `settings.local.json` - Claude Code permissions and MCP config
- `protected-paths.conf` - Paths this stack blocks (`[deny]`) or keeps out of context (`[ignore]`)
- `rules/` - Stack-specific coding standards (every file deploys; `tailwind-css`, `alpinejs`, `bilingual-content` only when detected)
- `agents/` - Specialized agent personas (optional)
- `commands/` - Stack-specific slash commands (optional)
- `skills/` - Stack-specific skills (optional)
- `.vscode/` - VSCode settings and tasks

## Superpowers Skills

16 workflow skills deployed by default (see `docs/guides/superpowers.md` for the full list):

| Skill | Purpose |
|-------|---------|
| `brainstorming` | Idea generation |
| `writing-plans` | Implementation planning |
| `executing-plans` | Step-by-step execution |
| `systematic-debugging` | Root cause analysis |
| `test-driven-development` | TDD workflow |
| `using-git-worktrees` | Isolated workspace per feature |

Disable with `--no-superpowers`. Skipped automatically when the superpowers plugin is already enabled globally (avoids loading it twice).

## Template Variables

Templates use `{{VARIABLE}}` syntax, replaced during deployment:

| Variable | Source |
|----------|--------|
| `{{PROJECT_NAME}}` | Directory name or `--name` flag |
| `{{PROJECT_SLUG}}` | Derived from name |
| `{{PROJECT_PATH}}` | Absolute path |
| `{{DDEV_NAME}}` | `.ddev/config.yaml` |
| `{{DDEV_PRIMARY_URL}}` | `.ddev/config.yaml` |
| `{{DDEV_PHP}}` | `.ddev/config.yaml` |
| `{{DDEV_DB_TYPE}}` | `.ddev/config.yaml` |
| `{{DDEV_DB_VERSION}}` | `.ddev/config.yaml` |
| `{{DDEV_DOCROOT}}` | `.ddev/config.yaml` |
| `{{TEMPLATE_GROUP}}` | EE template directory |
| `{{GIT_MAIN_BRANCH}}` | Git default branch |
| `{{GIT_INTEGRATION_BRANCH}}` | Git integration branch |
| `{{BRAND_GREEN}}` | Project brand color (discovered from Tailwind config) |
| `{{BRAND_BLUE}}` | Project brand color |
| `{{BRAND_ORANGE}}` | Project brand color |
| `{{BRAND_LIGHT_GREEN}}` | Project brand color |

Placeholders are rendered in `CLAUDE.md` / `AGENTS.md` templates and in copied stack agents, rules,
commands, and skills. Unset or unsupported values (brand colors, `{{PROJECT_DOMAIN}}`, …) become
readable text such as `(brand green: not set)` rather than a fake value.

## Development Guidelines

### Adding Stack-Specific Templates

1. Create template in `projects/{stack}/`
2. Stack-specific automatically takes priority over common
3. No script changes needed

### Code Style (This Repository)

- Bash scripts: Use `set -e`, quote variables, meaningful names
- Markdown: ATX headings, fenced code blocks, reference links
- Templates: `{{UPPERCASE}}` for variables, no hardcoded project-specific values

## Documentation

- `docs/getting-started/` - Installation, quick start, configuration
- `docs/guides/` - Setup script, memory system, MCP integration, Superpowers, conditional deployment, updating projects
- `docs/reference/` - Stacks, file structure, commands
- `docs/development/` - Project status, contributing

## Recent Changes

- **`ai-config.allow`: files the developer vouches for (kit 2.5.0)** — fighting the guard over files
  that hold no secrets (an EE `constants.php` under a blocked config folder) slowed work down, and the
  only fix was editing the kit. A committed `ai-config.allow` at the project root lists project-relative
  paths or globs (same narrowness rule as `[scan] allow`). The guard reads it on every call, so reads,
  searches and commits of a listed file work as soon as it's saved; the content scan still runs.
  `is_unliftable_path` keeps `.env*`, binary key stores, credential files, `*.secret/.token/.password`,
  SSH/cloud folders and DDEV snapshots blocked regardless. Claude can't change the list: the guard denies
  Edit/Write/MCP writes and any Bash command naming it (quotes and globs seen through) except plain reads
  and `git add/commit/status/diff/log/show`; the policy adds `Edit`/`Write(**/ai-config.allow)` denies; the
  dev container mounts it read-only and `--write` creates it. `--refresh` asks the guard
  (`safety-guard.sh --allowed-paths`) which entries count, leaves out `Read()` rules that would block one
  (native rules run before the hook and have no exceptions), reports ignored entries, and warns about
  user-settings rules it can't touch. Found on the way: the settings merge never removed a rule for a
  protected pattern the stack had dropped (cpsp kept `Read(**/system/user/config/**)`); a refresh now
  removes rules written for the previous conf that neither the stack nor an edited conf still has. The EE
  and Coilpack stacks block `database.php`/`local.config.php` by name instead of the whole
  `system/user/config/` folder. Tests: `test-allow-file.sh` (74).
- **EE upgrades and production data through the DDEV relay (kit 2.4.0, relay v5)** — inside the dev
  container `ddev upgrade local|staging|prod` and `ddev sync prod` run the site's gitignored
  `.admin-scripts/upgrade.sh` / `sync.sh` on the Mac, with real DDEV and the developer's SSH; EE's
  updater can't parse responses through the container's HTTPS proxy, so the local upgrade has to run
  there too. Decided by the developer: an Allow click in the relay's dialog counts as their approval
  for a staging or production run, so Claude may start one (guardrail #4 says so); `upgrade local`
  doesn't ask; `sync prod` asks and takes a DDEV snapshot. Found while building: `sync.sh dev`
  *pushes* local data to staging (drops every staging table, rsyncs uploads with `--delete`), so it
  isn't relayed. The relay adds `--yes` after the Allow and refuses requests carrying it, refuses
  staging when the script sets no `STAGING_DOMAIN`, and runs only approved copies:
  `--approve <ee-migrate|upgrade|sync>` (`--approve-ee-migrate` kept) also pins each sourced file
  (`FUNCTIONS=…; . $FUNCTIONS/x.sh`) by SHA-256, refusing one that changed, is a symlink, or lies in
  the project or a `mounts.conf` folder. ee-migrate, upgrade and sync share one `<project>.db-job`
  lock (not `.db`, which the guard reads as a database file). The guard denies any form but the
  plain one alone, checking only the first line with quoted text dropped unless it goes to
  `bash -c`/`eval`, so commit messages and greps can mention the commands. The `ee-upgrade` skill
  moved from the cps repo into `projects/expressionengine/skills/`, neutral, deployed with ee-migrate
  by `deploy_ee_site_skills` where `upgrade.sh` exists, including on `--refresh` (which never added
  stack skills before). Tests: `test-ddev-relay.sh` (85; `--approve` driven through a Python pty,
  since macOS `script` sends EOF first), `test-safety-guard.sh` (356), `test-lifecycle.sh` (90).
- **Token budget check; long command output kept out of the conversation** — Claude Code caches
  the fixed part of each request (system prompt, `CLAUDE.md`, tool and skill listings), so after
  the first request it costs about a tenth of the input price; what grows cost is output re-sent
  on every later request. Two changes. `lean-context` (on by default) sets `bashOutputMaxChars`
  to 15000 in `settings.local.json`, half Claude Code's default; longer output goes to a file
  with a 2,000-character preview, which Claude reads as needed. Only set when the project has no
  value; `lean-context = false` / `--no-lean-context` removes it only while it is still 15000;
  `--uninstall` withdraws it the same way. Not lower: Claude Code reads PATH back through the same
  limit. Every run and `--doctor` (`check_token_budget`) estimates what a project loads into every
  request (`CLAUDE.md`/`CLAUDE.local.md` and their `@imports`, rules without `paths:`, skill, agent
  and command name/description lines; 4 bytes ≈ 1 token) and warns over `token-budget` (default
  10000; CPS sites measured 7.1–8.7k, the EE ones carry a 1.5k shared stack import). It also warns
  when `ENABLE_TOOL_SEARCH=false` turns off Claude Code's deferred MCP tool loading. Researched and
  not done: `ENABLE_TOOL_SEARCH` (already on by default), a one-hour cache TTL (subscription
  sessions already get it), lowering `MAX_MCP_OUTPUT_TOKENS` (what happens past the limit isn't
  documented), and output-trimming hooks (risk of hiding the error line). Tests:
  `test-token-budget.sh` (43).
- **Updates that keep site-specific text** — adopting staged updates with `--apply-pending` replaced
  every edited file wholesale. In the fleet rollout that would have swapped site-written security
  reviewers (obscured admin paths, a site's one public endpoint) for the generic one. Now:
  `--apply-pending=PATH[,PATH]` adopts only the named files; and text between
  `<!-- BEGIN PROJECT -->` and `<!-- END PROJECT -->` in a shipped Markdown file isn't an edit. A
  file changed only there keeps updating, every update and adoption carries the sections into
  the new version (appended in order), and a retired agent with a section is never removed.
  The manifest records the hash without sections (`content_sha`); uninstall and `--doctor`
  still see the raw file, so they keep it. `--refresh` also updates the stack's own agents
  that are present (it never did, so projects kept the first version deployed). Guide:
  `docs/guides/updating-projects.md`. Tests: `test-refresh-additive.sh` (88).
- **Prompts fitted to Opus 5-generation models** — after Anthropic's "unhobbling agent
  harnesses" guidance and a prompt audit of social.mintoskatingclub.com. Only the prompt side
  changed: the guard, deny/ask rules, scanners, pre-commit check, sandboxes and per-action
  approvals are untouched. Stack rules lost their MUST/ALWAYS/NEVER shouting (same rules,
  plain wording). The `--orchestrator` block treats delegation as a cost lever, not an order,
  and the implementer has a definition of done instead of a "verify your work" ritual.
  Engineering Practices states goals instead of steps, and "ask" became "find out from the
  code, callers, tests and history; ask if they don't settle it". In `--okf-memory` projects,
  shipped rules now point at `.okf/` (`{{MEMORY_HOME}}`/`{{MEMORY_INDEX}}`/`{{MEMORY_LOG}}`,
  `{{#OKF_MEMORY}}`/`{{#MEMORY_MD}}` sections) instead of telling Claude to write to the
  read-only `MEMORY.md`. The framework-first security table keeps only the stack's columns
  (`<!-- STACK COLUMNS -->`). Six generic role agents (frontend/backend architect, devops,
  code quality, performance, security-expert) are retired: `--refresh` removes unedited copies
  with a backup and keeps edited ones. A read-only `security-reviewer` (Write/Edit disallowed,
  `model: inherit`) replaces them on every stack. Every stack specialist (framework, CMS,
  server-admin, data-migration) went from a 600–2,000-word tutorial to a ~150-word brief: read
  `CLAUDE.md` and the stack's rules, check the installed version and its docs, the security
  points for that stack, a definition of done and a report shape. server-admin hands any
  server change, and anything on production, to the developer as commands. The EE stack no
  longer ships other stacks' agents (Next.js, React, WordPress, Craft, Coilpack), and
  `ee-template-expert`/`wordpress-theme-expert` (duplicates of their stack specialist) are
  retired the same way (`<stack>/<name>` in `RETIRED_AGENTS`). Front-end detection skips `.worktrees/`. The
  orchestrator block had the model order wrong: per the Claude Code docs, a subagent's
  `model:` wins over `CLAUDE_CODE_SUBAGENT_MODEL`. Tests: `test-refresh-additive.sh`,
  `test-okf-memory.sh`, `test-engineering-practices.sh`, `test-frontend-detection.sh`.
- **Front-end detection skips Python virtual environments** — `detect-frontend.sh` read
  `.venv/…/site-packages/playwright/driver/package/lib/bootstrap.js` as the site's own Bootstrap,
  so a refresh wrote "Bootstrap" and a Bootstrap library reference into statements-studio's
  `CLAUDE.md` (and a venv's bundled `package.json` could add React). `.venv`, `venv`, any
  `site-packages` and `__pycache__` are now pruned like `node_modules`. Tests:
  `test-frontend-detection.sh` (71).
- **Parallel test runner** — `run-tests.sh` runs suites in parallel (one per CPU, at most 8;
  `-j N`, `-j 1` for one at a time), slowest first from timings it records in
  `~/.cache/ai-config/test-times.tsv`. A full run went from ~34 minutes to under 8, bounded by
  `test-refresh-additive.sh` and `test-gitignore-safety.sh`. Every suite gets
  `AI_CONFIG_SKIP_SUPERPOWERS_UPDATE=1` (new: a test deploy never pulls the superpowers subtree
  into this repo) and a run-scoped `AI_CONFIG_CLAUDE_DIR`, linked once before any suite starts,
  so parallel deploys never race on skill links and tests never write to `~/.claude`. Works on
  bash 3.2 (polls instead of `wait -n`). It also counts the `name: N passed, M failed` summary
  format. Tests: `test-run-tests.sh` (23).
- **Dev container review** — `ai-devcontainer.py --json` (kit 2.2.0, `devcontainer-kit/review.py`)
  prints a read-only fact sheet per project (a list with `--root`): stack, integrations, the
  extensions and settings the kit would generate next to `devcontainer.json` on disk, allowed
  hosts, `[vscode]`/`[sandbox]`, `.vscode` overrides, config files in use (`phpstan.neon`,
  `.stylelintrc`, `pint.json`, test runners…), template file counts by type and dependency names.
  Names only: nothing from scripts, Composer config or secret files. The `ai-devcontainer` skill's
  **Review an existing container** step compares it against a signal → extension table and the
  sandbox's hosts, and reports suggested `ai-config.conf` lines per project with a reason each,
  applying only what's approved; suggestions shared by several projects are flagged as kit-rule
  candidates. EE templates now map by `**/user/templates/**`. From the first review (kit 2.3.0):
  Coilpack projects with EE templates in `ee/system/user/templates` get the EE extension,
  association and format-on-save off (diabetes, intranet-backend had none), and the fact sheet
  finds templates two levels down. Tests: `test-vscode-config.sh` (44).
- **VS Code in dev containers: per-project `[vscode]`, overrides reported** — personal editor
  preferences live in the Mac's own VS Code user settings, which VS Code already applies in every
  container window. The kit writes codebase facts into `devcontainer.json` (extensions, formatters
  picked from what the repo requires, template associations), and a project changes them with
  `[vscode]` in `ai-config.conf`: `extensions = +id, -id` and `key = <JSON>` /
  `lang: key = <JSON>` lines, merged over the kit's (`devcontainer-kit/vscode_policy.py`, kit
  2.1.0). A new extension publisher's download hosts go through the widening confirmation;
  isolation settings (git/GitHub auth, terminal env and profiles, `http.*`, `remote.*`,
  `dev.containers.*`, `security.*`) are locked; Claude Code can't be removed. A project's
  `.vscode/settings.json` wins over both layers and is gitignored in most CPS repos, so `--doctor`
  (via `ai-devcontainer.py --vscode-overrides`, reading JSONC) warns about each key that overrides
  the container (membercentre's PHP formatter undid the kit's PHP CodeSniffer choice) and lists keys
  that override the user's settings or set personal preferences. It never edits the file. The 13
  stack `.vscode/settings.json` templates dropped `rulers`, `wordWrap`, `renderWhitespace` and the
  bracket-pair keys; EE's mapped every `*.html` to plain HTML, turning off the EE extension in
  templates, and now maps `**/user/templates/**/*.html` to `expressionengine`. Fixed on the way:
  the bash policy parser reported `[sandbox]` as an unknown section and `--save-policy` deleted it
  (host allowances included); `[sandbox]` and `[vscode]` are now kept verbatim. Guide:
  `docs/guides/sandbox.md`. Tests: `test-vscode-config.sh` (30).
- **Engineering Practices for AI-assisted code** — a security review of an AI-built Laravel
  app found most problems in hand-written login, sanitiser and access-check code, two comments
  that promised protection the code didn't give, a 2,300-line editor component nobody could
  check for access control, and nothing in CI watching for outdated packages. A new always-on
  managed block (`projects/common/engineering-practices.md`, placed before Response Style) and
  a path-scoped rule (`projects/common/rules/engineering-practices.md`, with a per-stack table of
  the framework features to use instead) set how Claude works (state assumptions, read before
  writing, simplest code that works, surgical changes, verifiable goals, no hacks, report what
  wasn't verified; adapted from Andrej Karpathy's notes on LLM coding mistakes), code quality
  (names, constants, one job per function, why-comments, tests that encode intent), a
  server-side security checklist, and tell Claude to: use the framework's security features
  first; back every security claim in a comment with a test that attacks it over a real request;
  write that test before the fix and show it failing; treat earlier sessions' comments as claims;
  leave audits, tests and static analysis to CI; suggest a fresh-eyes security review each
  quarter; and split a file over ~1,000 lines before adding to it. `--doctor` (and every deploy)
  warns when a project's `.github/workflows` don't run `composer audit`, `npm audit`, PHP tests
  or PHPStan that its lockfiles and config call for; the shared CPS deploy workflows run none
  today. `--refresh` adds the rule to older projects unless it was deleted on purpose. Opt out
  with `--no-engineering-practices` / `engineering-practices = false`. Tests:
  `test-engineering-practices.sh`. Response Style gained: no apologies, real file links, and no
  confirmation requests for what's already known (per-action approval for pushes, deploys and
  production stays). From a pasted guideline set, three items were changed on purpose: "assume
  nothing is in production, break compatibility freely" became "breaking changes are fine when
  they're the right design, but name what breaks and update every caller" (these are live sites);
  "refactor continuously" yields to surgical changes (wider cleanup is a separate, proposed
  commit); and "keep every dependency on the latest version" became "patch promptly, upgrade
  majors and CMS versions through the staged upgrade workflow". The shared CPS
  `base-deploy.yml` now runs `composer audit` / `npm audit` (`dependency_audit: warn|block|off`),
  and `--doctor` counts it as covering both.
- **Claude Code's own sandbox; a managed-settings floor; GitHub and Doppler rules; no writes
  through outside links** — `--sandbox=claude` writes the `sandbox` block of
  `.claude/settings.local.json` from the same policy as the other two sandboxes
  (`devcontainer-kit/claude-sandbox-policy.py`): `enabled`, `failIfUnavailable`,
  `allowUnsandboxedCommands: false`, `network.allowedDomains` (`.x.org` → `*.x.org` + `x.org`)
  and `deniedDomains`; your own keys are kept, its record lives outside the project, a widening
  asks first. Only Bash is sandboxed and no token is injected; the runbook compares the three.
  `scripts/install-managed-settings.sh` builds `managed-settings.d/50-ai-config.json` (shared
  deny rules, `disableBypassPermissionsMode`, a hook running a root-owned copy of the guard in
  `…/ClaudeCode/ai-config/`; `--strict` adds
  `allowManagedHooksOnly`/`allowManagedPermissionRulesOnly`) and prints one `sudo sh -c` line
  for you to run, which checks each staged file's SHA-256 on its root-owned copy before moving
  it into place; `--check`, `--remove`. The guard now asks before gists, `gh api` with
  fields or `--input` (an implicit POST, attached `-fkey=v` and `--method=` too), and, where
  light writes are allowed (dev container), PR/issue writes aimed at another repository
  (`-R`/`--repo`, attached `-Rowner/repo`, a PR/issue URL, `GH_REPO`/`GH_HOST`, a `cd` first,
  `GIT_DIR`, `GH_CONFIG_DIR`, `read`/`printf -v` of those, `cd` or `env -C` first, a shell outside the project, or `gh repo set-default`/`git remote set-url` changing the target); denies the Doppler commands that print values
  (`doppler secrets get/download`, `configure get`, `configs tokens create`, `run -- env`) while
  `secrets names` passes; treats `~/.doppler/` as secret; and scans for `dp.st.`/`dp.sa.`/
  `dp.pt.`/`dp.ct.`/`dp.scim.`/`dp.audit.` tokens (also in `okf-check.sh`). Every run (and
  `--doctor`) refuses when a path ai-config writes is a link leading out of the project.
  `scripts/scan-transcripts.sh` checks `~/.claude/projects/*.jsonl` with the guard's credential
  patterns and lists files and counts, never values. Runbooks: `docs/runbooks/claude-sandbox.md`,
  `docs/runbooks/safety-checkup.md` (monthly: fleet `--doctor`, global/managed `--check`,
  transcripts, Philter, `ignore-scripts`, token scope). Tests: `test-claude-sandbox.sh` (35),
  `test-safety-guard.sh` (332).
- **Safety guard: mentions aren't reads; pkill/killall asks** — the guard split every command
  into words and denied when any word looked like a secret file while a reading tool appeared
  anywhere, so it blocked `json.dump(…)`, a sed substitution naming `credentials.conf`,
  `grep '^\.git'`, and heredocs writing config lines. Now: bodies of quoted heredocs that
  `cat`/`tee` write to a file aren't scanned as paths (never when the command also runs
  something, pipes on, or uses `>(…)`); a grep/rg/ag/ack pattern is blanked only when every
  option before it is a known on/off flag, and a sed script only when it is one plain
  `s/…/…/` with no `w`/`e`; a dotted name followed by `(` is a call only inside
  `python -c`/`node -e` code (zsh's `cat .env(N)` is a read); `.crt/.cer/.csr` aren't secret
  paths (`.der` is). The raw command is still scanned for credential shapes. `pkill`/`killall`
  ask when an option follows the pattern (macOS reads it as another pattern: a test line
  `pkill -f "…" -u "$(id -u)"` killed VS Code and Chrome), a pattern is under four characters,
  there's no pattern, or quoting can't be parsed; `kill -1` asks. Tests: `test-safety-guard.sh`
  (285, each review-found bypass included).
- **Sandbox trust boundary** — the project folder is writable from inside a sandbox, so nothing
  in it may widen the sandbox unseen. Settings used in an integration's `[credential]` or
  `[mount]` come from the profile only (a `[sandbox]` `plausible_host` can't redirect the token);
  `ai-config.conf` is always mounted read-only (created empty if missing); a refresh that adds a
  host to reach or send a token to lists it and asks (`--force`/`--yes` applies); project keys
  carry a hash of the folder, and the relay and egress folders refuse a key another workspace
  owns; writes into the project never follow links; Enclave's ownership record and backups live
  next to its config, outside the repo. Runbooks: `docs/runbooks/devcontainer.md`,
  `docs/runbooks/enclave.md`.
- **Optional sandbox: `ai-config --devcontainer` (ai-devcontainer 2.0.0)** — the dev container
  kit is no longer CPS-only. `--devcontainer` (or `--sandbox=devcontainer`) deploys the project's
  config, then runs `devcontainer-kit/ai-devcontainer.py --update`; it's sticky (the kit's
  `.ai-devcontainer.manifest`, or `sandbox = devcontainer` in `ai-config.conf`), and
  `--sandbox=none` stops updating without deleting. Without a flag nothing changes. What a container
  reaches comes from `devcontainer-kit/sandbox_policy.py`: the profile's `devcontainer_*` keys, the
  project's `[sandbox]` section (`integrations = +x, -y`, `domains`, `hosts`, `block`), and
  integration files (`devcontainer-kit/integrations/*.conf`: github, playwright, plausible,
  google-analytics, cloudflare, doppler, mailtrap, mailchimp, mandrill, moneris, stripe, airtable,
  flowbite, cleanshot, context7; private ones in `~/.config/ai-config/devcontainer/integrations/`
  win). Each can add hosts, a Keychain token the egress proxy injects (`token-hosts.conf`: bearer,
  token or github scheme), a read-only config mount with a placeholder key, skills, deny rules and
  image blocks (Playwright, wrangler). The CPS lists moved to the private `cps` profile; with it, the
  allowlist matches 1.16.0's exactly, and the Keychain items and volume names are unchanged.
  `sandbox-domains allow|block|unblock|list` inside goes through the relay (now for every project):
  allow and unblock ask in a Mac dialog, block doesn't, all land in `.devcontainer/domains.conf`
  (never regenerated, read by proxy and firewall, a block beats every allow, Claude Code's own hosts
  can't be blocked). Tokens live per project in `~/.cache/ai-devcontainer/egress/projects/<key>/`.
  On a Mac with `~/.cache/cps-devcontainer`, the new path links to it, so 1.x containers keep
  working; a 1.x `.devcontainer/` is left alone unless `--force` (backed up first).
  `cps-devcontainer.py` is a one-release wrapper. Guide: `docs/guides/sandbox.md`. Tests:
  `test-devcontainer.sh`, `test-egress-proxy.sh` (15, Docker), `test-ddev-relay.sh` (42).
  `--sandbox=enclave` writes the same policy as Eclipse Enclave's project config
  (`devcontainer-kit/enclave-policy.py`: `allow_domains`, `add_readonly_dirs`, `+github-cli`, and
  a Claude settings patch with the safety hook and deny rules), outside the repo, merging with your
  own entries (`.claude/ai-config/enclave.json` records ours), validated by Enclave and rolled back
  if invalid. Enclave has no block list, injects only the GitHub token and has no approve-from-inside;
  ai-config reports those gaps.
- **Philter policy set per project (opt-in)** — `philter = <set>` under `[options]` in
  `ai-config.conf` makes setup and `--refresh` write a committed `.philter` naming the
  [philter-guard](https://github.com/roberthallatt999/philter-guard) policy set for that
  codebase. Without the option nothing is written: Philter itself (the local server, the
  `philter` MCP server and the `/scrub` plugin) is installed once per computer by
  philter-guard, never by ai-config. A `.philter` ai-config didn't write, or a symlink, is left
  alone; `--doctor` reports the set (info only). philter-guard now publishes on
  `127.0.0.1:27840` (MCP) and `:27843` (API), because `localhost:8000` lost to an SSH
  `LocalForward` on `[::1]`. Guide: `docs/guides/philter.md`.
- **`.gitignore` rules that never hide files a site needs** — the rules ai-config added hid
  files on 15 sites. On EE, a bare `cache/` hid Freeform's vendor code and EE core caches;
  `database.php` hid EE's `Database.php`, because git on macOS matches case-insensitively;
  `*.sql` hid add-on install files; `*.key` hid `license.key`. Leftovers from an earlier
  `custom` detection (`logs/`, `log/`, `vendor/`) hid `Controller/Logs/` and the control
  panel's CodeMirror. On Craft, `config/general.php` was ignored. The sites still ran only
  because those files were committed before the rules existed. Every template was checked
  against the stack's official starter `.gitignore` and docs (EE core repo, craftcms/craft,
  roots/bedrock, laravel/laravel, create-next-app, create-t3-app, nuxt/starter, create-astro,
  sv create, react-router-templates, create-docusaurus, create-strapi-app, Sanity, tinacms
  init) and rewritten. Rules are anchored to where the stack keeps the file. EE rules follow
  the detected system folder (`{{EE_SYSTEM_DIR}}`, now found on every run; Coilpack's
  `ee/system/` is detected). A folder the app needs keeps its placeholder (`cache/*` plus
  `!index.html`). Craft's and EE's `license.key` stay ignored by the common `*.key` rule (many
  sites keep it in `shared/` on the server; a site that commits it adds the `!` line itself).
  Files a framework commits stay addable: Bedrock's `config/application.php` and `web/wp-config.php`, Laravel's `storage/` and
  `bootstrap/cache/` skeleton, Strapi's `database/migrations`, `tina/tina-lock.json`, CA
  bundles, `.env.test`, `.env.encrypted`. `.npmrc`/`.yarnrc` and the loose `*apikey*` /
  `*_token.*` globs were dropped, and `auth.json` is anchored to the root; the commit-time
  secret scan covers what they caught. EE's `config.php` and WordPress's `wp-config.php` are
  `?secret` rules. The script (never Claude) checks whether the file writes a password
  (database or SMTP) as a quoted value; reading one from `getenv()`/`$_ENV`/`env()` or an
  included file doesn't count. The file is ignored while it holds one, or before it exists,
  and stays committable otherwise, because the app can't run without it. App keys alone
  (`encryption_key`, `session_crypt_key`, WordPress salts) don't make it secret: many sites
  commit `config.php` with them and keep the database login in an uncommitted
  `config.local.php` (now ignored), and `--doctor` notes the keys as info. A committed file
  with a password is reported on each run and by `--doctor`. Messages name settings, never
  values. Astro, Tina, Nuxt, SvelteKit, Remix and T3 got rules
  for the first time. On every run, `GITIGNORE_RETIRED` lines are removed from the part of
  `.gitignore` below ai-config's header (backed up; lines above it are never touched). A stack
  rule that matches tracked files isn't added, `--doctor` warns about any ai-config rule that
  matches tracked files, and `ai-config.conf [gitignore] skip = …` turns a rule off for one
  codebase. `/project-discover` gained a step that works out the project's `.gitignore` from
  official sources. A rule is added only when the file doesn't already do what it does, in
  any spelling: git is asked, in a scratch repo so this machine's global excludes don't
  count, whether the rule's sample paths are already ignored (the site's `vendor` covers
  `/vendor/`). Earlier copies in ai-config's part of the file are removed, and a folder with
  its own tracked `.gitignore` (Craft's `storage/*-backups/`) is left to it. `?junk` rules
  (EE's leftover `ee/installer_*/`) are added even when such files are tracked, with the
  `git rm --cached` to run. `ai-config-fleet` used to stop at the first project it found, so
  `~/data/digital-designs` (itself a project) hid the 15 sites inside it. It now keeps
  searching inside a project and counts a nested one when it's a separate git repository; the
  default depth went from 3 to 5. Tests: `test-gitignore-safety.sh`, `test-fleet.sh`.
- **Profiles by folder; Cloudflare per profile** — every project uses exactly one profile
  (on Robert's Macs: cps on the work Mac; personal, lat45designs and digitaldesigns on the
  personal one). `~/.config/ai-config/folders` maps folders to profiles (longest match
  wins). `profile.sh` checks `AI_CONFIG_PROFILE`, then the nearest `ai-config.conf` that
  *names* a profile (one holding only `[remote]` no longer stops the search), then the folder
  map, then the machine default. `--doctor` shows the project's profile, and warns when a
  machine with profiles resolves none. `cloudflare.sh` keeps each profile's account, token and
  page records apart (`~/.config/ai-config-cloudflare/<profile>/`, Keychain
  `cloudflare-api-<profile>`; cps keeps its original location). A profile can share another's
  setup with `cloudflare = <profile>` when its share domain is in that account.
  Tests: `test-global-skills.sh`.
- **Moved repo, renamed EE system folders, rollout to 30 projects** — the repo now lives at
  `~/data/lat45designs/_tools/claude-optimizer`. A move breaks the global guard and skill
  links: rerun `scripts/install-global-guard.sh` and `scripts/link-global-skills.sh`, which
  repoint them, and update `AI_CONFIG_REPO` in the shell config. Refresh falls back to the
  stack in `.claude/ai-config/version`. EE detection follows a renamed system folder
  (`$system_path` in admin.php), and its `user/config/config.php` is protected.
- **Hand risky steps to the developer** — a new Safety Guardrail #5 in the always-on block,
  and a closing line on every guard deny. When a step needs a secret, production access or
  anything blocked, Claude gives the exact command to run in the developer's own terminal (a
  separate window: a `!` command's output comes back into the chat), or numbered dashboard
  steps (GitHub, Cloudflare). It asks back only for a non-secret result, and never for a
  secret pasted into the chat. noslop's Cloudflare `setup` step now says "separate terminal"
  instead of `!`.
- **CMS stacks for any client, not just CPS** — EE, Craft and WordPress deploy the same way
  for side work. The `ee-migrate` skill drives CPS's migration tooling (the `cps_tools` add-on
  and `.admin-scripts/ee-migrate.sh`), so it now deploys only where that tooling is installed;
  the committed add-on is what a fresh clone of a CPS site has. Its wording is neutral: "the
  developer", with the voice taken from the active profile and no list of CPS sites. "Robert"
  in stack comments and runner output became "the developer" / "you". The add-on keeps its
  name, because renaming it would break the CPS servers' installs. Per-project customization is
  unchanged: edit any deployed file (kept on refresh; the new version is staged in `pending/`),
  record removals in `[exclude]`, and set options in `ai-config.conf`.
- **Leak guards: every session, every commit, every search** — a review on 2026-11-11 tested
  the guard with fake secrets and found gaps; each is closed so a refresh can't reopen it.
  Tests: `test-leak-guards.sh` (80).
  - *Every session.* Outside an ai-config project nothing was guarded, while the user-level
    settings allowed `Read(//Users/robert/**)`, `gh auth:*`, `gh repo:*` and `gh api:*`.
    `scripts/install-global-guard.sh` (run by `install.sh`) links
    `~/.claude/hooks/safety-guard.sh` to this repo and registers it in
    `~/.claude/settings.json` with `AI_CONFIG_GUARD_SCOPE=global`. That trusted copy **always**
    runs and also applies the project's protected paths. Project files can't switch it off: a
    first version let a project's settings and hook do that, and a security review caught it.
    To avoid checking twice, the *project* copy stands aside instead. It does so only for a
    real session call (one with a `session_id`), and only when the user-owned settings register
    an identical global copy. The installer adds the
    shared secret-file deny rules and removes broad allows (whole-home reads, gh
    auth/repo/api wildcards, workflow runs, repo visibility changes, `git push`). Settings
    are backed up; there are `--check` and `--remove` options. `--doctor` warns when it's missing.
  - *Commits.* Nothing scanned `git commit`. The guard now checks the staged files (and
    unstaged ones with `-a`). A secret file or a credential-shaped added line is **denied**
    with the fix; a finding only gitleaks makes **asks**. The same check runs as
    `safety-guard.sh --pre-commit`, which ai-config installs as `.git/hooks/pre-commit` for
    commits made outside Claude. An existing hook or `core.hooksPath` is left alone and
    reported, `--uninstall` removes it, and `--doctor` checks it.
  - *No `.gitignore`.* ai-config used to skip the security patterns when a project had no
    `.gitignore`, so a new project's first `git add -A` staged `.env`. It now creates one.
    CMS stacks that deny `*.sql` also ignore it.
  - *Recursive searches.* `grep -r DB_PASSWORD .` and a project-wide Grep printed `.env`
    lines. The guard finds the secret files a search would open (respecting `--include`,
    `--exclude`, `rg -g '!…'`, rg's hidden and ignore rules, `cd`), and denies only when the
    pattern matches a line in one. Everyday searches never prompt.
  - *Commands that print secrets.* `gh auth token`, Keychain `-w`, `op read`,
    `gcloud … print-access-token` and similar are denied. Passing the value on
    (`GH_TOKEN=$(gh auth token) gh api …`) still works.
  - *MCP.* A write whose content holds a credential is denied rather than asked; a read of a
    secret path (`get_file_contents .env`) is denied.
  - *Personal data.* Local `mysql`/`ddev mysql`/`wp db query`/`psql` queries ask only when
    they select personal columns (`*`, email, name, phone…) from a people table. Counts and
    ids pass.
  - *Scanner.* It now catches `'password' => 'value'` and `"api_key": "value"`; a value needs
    a digit, so validation rules and labels pass. A placeholder pattern that excused any
    `<?php … =>` line was tightened, and `import.meta.env` is forgiven like `process.env`. A
    bare word ("credentials") counts as a secret file only if such a file exists.
    `ai-config.conf [scan] allow = …` exempts test fixtures from the content scan; this repo
    uses it for `test-*.sh`. `--doctor`'s own test fixture is assembled at run time, so the
    script holds no credential shape.
  - *GitHub.* Secret scanning and push protection were turned on for all 14 public repos.
    For private repos GitHub charges for these, so the commit check covers them.
- **Profiles and per-project design skills** — the repo serves CPS, volunteer projects and
  side work, so nothing global assumes who the author is. *Profiles*
  (`profiles/example.conf`; real ones live in a private repo at `~/.config/ai-config`, never
  here, since this repo is public) give the name, organization, voice, spelling, share domain
  and what counts as sensitive. The active profile is the first of `AI_CONFIG_PROFILE`, `profile =` in the
  nearest `ai-config.conf`, and the machine default in `~/.config/ai-config/profile`;
  `global-skills/noslop/scripts/profile.sh` prints it. noslop's `cps-overlay.md` became a
  profile-driven `overlay.md`, and `cloudflare.sh` takes its default share domain from the
  profile (no default without one). Own skills (forge-api, ee-upgrade) moved to the private
  repo's `skills/`, which the link step also links, so a new Mac gets them back.
  *Design skills*: three of the ten candidates vetted on 2026-11-11 were kept (reasons for the
  rest are in `vendor/skills.conf` and `docs/guides/profiles.md`). Impeccable (+ its 4 agents),
  web-design-guidelines (its rules pinned in `guidelines.md` instead of fetched from GitHub on every run) and
  the official GSAP skills (patched to stop recommending GSAP; deployed only where GSAP is
  detected, `gsap-react`/`gsap-frameworks` by framework) are copied into `.claude/skills/` on
  JS front-end stacks, and on CMS stacks with `--design-skills` / `design-skills = true`.
  Impeccable deploys with `IMPECCABLE_NO_TELEMETRY=1` and no hooks. The global Impeccable
  install (3 hooks in every session, against the decision above) was removed and backed up.
  Every third-party skill is pinned in `vendor/skills.conf` (repo + commit), edits are
  `vendor/patches/*.patch`, and `scripts/vendor-skills.sh --bump` updates one, failing if a
  patch no longer applies; it replaces `sync-humanizer.sh`. `design-system.md` gained an
  "Avoiding Generic AI Design" section (real content, a reference site, a short ban list)
  and covers Twig/HTML/Blade. The dev-container kit mounts only skills that exist on the Mac
  (`plausible` and `webapp-testing` didn't). Tests: `test-design-skills.sh`,
  `test-global-skills.sh`. Guide: `docs/guides/profiles.md`.
- **Global `humanizer` skill; every run links global skills** — Siqi Chen's humanizer
  ([blader/humanizer](https://github.com/blader/humanizer), MIT) joins `noslop` in
  `global-skills/`, pinned verbatim at 4.0.0 (`b48c832`) with its licence and commit in
  `upstream/`. No overlay. 4.0.0 drops the no-new-facts rule: where text is generic it may
  add a specific detail it believes is true, and it still keeps every original claim.
  `scripts/vendor-skills.sh --bump humanizer` pulls a newer upstream for review and never commits.
  The links used to be made only by `install.sh`, so a skill added to the repo after the last
  install never reached Claude (noslop was unlinked on Robert's Mac). `scripts/link-global-skills.sh`
  now runs on every deploy and `--refresh`. A project run only creates missing or broken
  links; it never repoints a link to another checkout (so a test run in a temporary worktree
  can't take the links), and it never replaces a real directory. `install.sh` repoints.
  `--doctor` warns about unlinked skills. `AI_CONFIG_CLAUDE_DIR` overrides `~/.claude`;
  `AI_CONFIG_SKIP_GLOBAL_SKILLS=1` skips the step. Dev containers (kit 1.14.0) mount
  humanizer read-only. Tests: `test-global-skills.sh`.
- **Global `noslop` skill** — Ruben Hassid's "no slop" rules ([rubenhassid1/grenade](https://github.com/rubenhassid1/grenade),
  MIT) for pages someone else reads: the form picked from the reader's job (decision page,
  report, dashboard, guide, slides, tool, cheat sheet), a header line saying what it is and who
  it's from, visuals over paragraphs, hard limits, a fix procedure and a pre-ship checklist.
  It lives in `global-skills/noslop/` and is linked into `~/.claude/skills/` by `install.sh`
  (symlink, so a pull updates it), not deployed per project: reports aren't tied to one site,
  and a skill costs only its description until used. The upstream text is kept verbatim in
  `upstream/` at a recorded commit, with its licence; `overlay.md` (was `cps-overlay.md`) carries the frontmatter
  and CPS overrides (first person from Robert, not for site templates, WCAG AA fixes for two
  style-kit colours that fail 4.5:1, per-action approval and no personal information for the
  GitHub/Vercel web version, Canadian spelling). `scripts/sync-noslop.sh` builds `SKILL.md`;
  `--update` pulls a newer upstream for review, never commits. Pinned rather than installed
  as the upstream plugin so a stranger's repo can't change Claude's instructions unreviewed.
  The web version and shareable mock-ups deploy to Cloudflare, not GitHub and Vercel:
  `scripts/cloudflare.sh` (token in the Keychain, or on the shared `cps-cloudflare-config`
  volume in containers, never printed) scaffolds a passcode-gated Worker at its own path,
  `share.cps.ca/<topic>-<8-hex hash>/` (path routes on the cps.ca zone; two-level subdomains
  like `x.share.cps.ca` aren't covered by Universal SSL). The hash keeps every route unique,
  and `new` checks the name with Cloudflare; rerunning it in a page's folder keeps the name.
  The gate scopes its cookie to the page's path, serves nothing until `PASSCODE` is set, and
  sends noindex. Pages expire (`EXPIRES`, default 30 days; the gate answers 410 after it). `cloudflare.sh
  list`/`prune [--delete]`/`delete` manage them and touch only Workers on the share domain;
  `scripts/install-noslop-prune.sh` installs a weekly LaunchAgent (Mondays 09:00) that runs
  `prune --delete` and logs to `~/Library/Logs/noslop-prune.log`. Robert installs it himself.
  Dev containers (kit 1.11.0) mount the skill read-only and install wrangler on its own Node 22.
  `safety-guard.sh` now sees deploys through `npx --yes wrangler@4`, `pnpm dlx` and the helper.
  The Response Style block gained a short plain-language section adapted from the same rules.
  Polish tools from the newsletter (Emil Kowalski's skills, Impeccable, Magic UI) are offered
  per page, never installed globally: 16 skill descriptions and an edit hook in every session
  cost more than they return. Tests: `test-global-skills.sh`.
- **Per-request token budget** — measured on CPS projects, 15–31k tokens of instructions loaded
  into every request. Four causes, each fixed so a refresh can't bring it back: (1) rules
  edited before path scoping kept no `paths:` frontmatter and loaded always;
  `scope_unscoped_rules` prepends the shipped frontmatter on refresh (body untouched, backed up).
  (2) Library `@imports` in an *edited* CLAUDE.md were never converted (only fresh renders
  were); now they are, including `@~/.claude/libraries/…`, with duplicates collapsed. (3) The
  superpowers SessionStart bootstrap (~1.3k tokens, plus "invoke a skill at 1% chance") is now
  opt-in: `--superpowers-bootstrap` / `superpowers-bootstrap = true`; without it a refresh
  unregisters the hook and drops the CLAUDE.md section, skills stay available by name.
  (4) `orchestrator = false` in `ai-config.conf` now beats stickiness and removes the Opus
  pin, subagent model, implementer agent and policy block (a non-opus `model` is kept). The
  Context7 how-to section left the templates (tool descriptions already carry it).
  Tests: `test-token-budget.sh`.
- **Remote servers and databases** — an SSH alias is not a safety boundary (staging and
  production often share a host, a login and a database server), so `safety-guard.sh` now
  parses every remote invocation instead of asking before every `ssh`. That covers `ssh`,
  `scp`/`rsync`, `wp @alias`/`--ssh=`, `mysql`/`psql`/`mongosh`/`redis-cli` with a non-local
  host, and any tool handed a remote database URI. The parser is one bash-3.2-safe awk pass
  that follows quotes, heredocs, `bash -c`, `$(…)` and `VAR=…; $VAR`. It classifies the
  commands a remote invocation would run: read-only and output-safe (defer), returns
  contents/config/rows (ask: unscanned, may hold secrets or PII), write or unrecognised
  (ask), or uninspectable (ask). Production is declared per project under `[remote]` in
  `ai-config.conf` (paths, aliases, database names; matched longest-first, any production
  marker wins), and a production write or uninspectable command is **denied**. The CLIs
  covered span all 19 stacks (WP-CLI, artisan, craft, EE, drush, composer, npm, git,
  systemctl, docker, curl, SQL/Mongo/Redis). A production environment flag (`--env=production`,
  `NODE_ENV=production`, `.env.production`, …) and Sanity/Strapi data commands now ask.
  The shared policy now allows `Bash(ssh:*)` (withdrawn on `--uninstall`), so read-only
  checks stop prompting. The hook fails closed: with no `jq`/`python3` it asks before any
  `ssh`. Server MySQL credential files (`.mysql*.cnf`, `.my*.cnf`) are secret paths, and
  `--defaults-extra-file=` is exempt the way `ssh -i` is. `--doctor` probes every production
  marker. Opt-in `assert-database = true` denies a staging write that doesn't run `SELECT DATABASE()`
  first (for staging on a cloned production database). `ai-config.conf` edits ask like other
  safety config. The always-on guardrails block gains
  #4 (read freely, change nothing unprompted, prove the database). `--save-policy` keeps
  `[remote]`; `--doctor` live-tests the production deny, or warns when a project uses SSH
  without declaring production. Verified on BSD awk, mawk and gawk (gawk 5.2 double-frees an
  unset array element passed to a function; `classify_wp` pre-sets them). Tests:
  `test-remote-guard.sh`.
- **Content scanning before read** — path rules only block what can be named, so
  `safety-guard.sh` now opens the file. `Read`/`Grep`, and Bash reading verbs (`cat`, `tail`,
  `grep`, `strings`, …), are checked for credential-shaped content before it reaches the
  transcript; a hit is a **deny** naming the pattern class and line numbers, never the value.
  This closes a hole where `cat storage/logs/laravel.log` was unprotected end to end: the
  shared policy's `Read(**/*.log)` rules bind the Read tool only, and `Bash(cat …)` is a
  different rule namespace. Logs are scanned rather than blanket-denied, so a clean log stays
  readable — a guard too annoying to live with gets switched off. The patterns now cover
  **database credentials** (connection URIs with an inline password, `DB_PASSWORD=`,
  `aws_secret_access_key=`, JWTs) alongside the vendor token shapes, and are shared with the
  write path; writes to `MEMORY.md`/`.okf/**` are denied rather than prompted, since those
  reload every session. Template files and documentation-shaped lines are forgiven by design.
  Fail-closed: a file too large to scan (`AI_CONFIG_SCAN_MAX_BYTES`, default 20 MB) is denied.
  Two-stage by necessity — one compiled `awk` alternation rejects most files and the precise
  regexes run only over candidate lines, because on BSD `awk`/`grep` (macOS, and the macOS CI
  runner) the one-stage forms cost 3.3s per read versus ~160ms on a 4 MB log. `okf-check.sh`
  shares the patterns. Tests: `test-secret-scanning.sh`.
- **Stack-aware protected paths** — `projects/common/protected-paths.conf` plus a
  `protected-paths.conf` in each of the 19 stacks, in two tiers. `[deny]` (secrets, credentials,
  `.git/`, database dumps) becomes a `Read()` rule in `settings.local.json` *and* a pattern in the
  generated `.claude/hooks/protected-paths.conf`, which `safety-guard.sh` now reads and enforces for
  file tools and Bash alike — closing real gaps in the shared list (`*.sqlite`/`*.db`/`*dump*.sql`,
  `.git/`, `credentials*`/`secrets*`). `[ignore]` (dependencies, build output, lockfiles, media) is
  written only to `.claudeignore`; denying `node_modules/` or `dist/` would break ordinary debugging.
  A stack may promote an `[ignore]` pattern to `[deny]` — the CMS stacks do this with `*.sql`, where a
  loose `.sql` file is a dump, while Prisma/Drizzle migrations on JS stacks stay readable.
  **`.claudeignore` is advisory:** Claude Code does not read it
  ([anthropics/claude-code#29455](https://github.com/anthropics/claude-code/issues/29455) is still
  open); it documents the project's boundaries and serves gitignore-syntax tools, and its header says
  so. `--no-claudeignore` skips the file and keeps the deny rules. Both generated files go through
  `install_file`, so edits are kept and staged; `--doctor` checks the conf is current and runs the
  hook against a test dump; `--uninstall` withdraws the rules using the conf the project was actually
  deployed with. Tests: `test-protected-paths.sh`.
- **Every stack rule now deploys** — the rule copy step only knew a fixed list of file names, so 12 shipped stack rules never reached a project (`sveltekit-patterns`, `nuxt-patterns`, `astro-patterns` ×2, `sanity-patterns`, `strapi-patterns`, `craft-graphql` ×2, `laravel-api`, `wordpress-coding-standards`, `wordpress-security`, custom's `coding-standards`). `stack_rule_sources()` now copies every file in a stack's `rules/` except the detection-gated `tailwind-css`/`alpinejs`/`bilingual-content`, plus the shared, now path-scoped `typescript-patterns.md` (when `tsconfig.json` exists), `design-system.md` and `api-design.md` (JS-framework stacks). `--refresh` adds rules older versions never deployed when they're missing and absent from the manifest; rules deleted on purpose stay deleted. Tests: `test-refresh-additive.sh`.
- **Project policy (`ai-config.conf`)** — a committed, project-root file that ai-config reads on
  every run, before it writes anything. It exists because every other thing ai-config produces
  (`.claude/`, `CLAUDE.md`, `MEMORY.md`, `.okf/`) is gitignored in most projects, so a fresh
  clone had no manifest and no stickiness markers and silently rebuilt the stock config —
  re-adding pruned library references, sending a relocated decision log back into `MEMORY.md` /
  `.okf/`, and dropping `--okf-memory` / `--orchestrator` / `--shared-policy`. `[options]`
  supplies the stack and those flags (an explicit CLI flag still wins); `[decisions] path`
  redirects architectural decisions to a tracked file and is re-rendered into the managed Memory
  Protocol block and the memory rules (including their `paths:` frontmatter) on every run, so it
  can't drift back; `[exclude]` lists shipped files removed on purpose or taken over, the one
  case where "missing" does not mean "add". `--save-policy` writes the file from a project's
  current state (union with what's already there, no timestamp churn); `--doctor` flags an
  uncommitted policy file and removals that aren't recorded yet. Malformed lines are reported,
  never fatal. Tests: `test-project-policy.sh`. Guide: `docs/guides/project-policy.md`.
- **Front-end stack detection** — `projects/common/detect-frontend.sh` replaces the Tailwind/Foundation/SCSS/Alpine-only checks with a 50+ entry catalog (CSS frameworks and tooling, UI kits, JS frameworks and libraries, build tools, TypeScript), read from every `package.json` (theme folders included), vendored asset names, CDN/`wp_enqueue` references, and `x-data`/`hx-*` markup, with versions and evidence. CMS core and third-party folders are skipped. Projects without a framework are reported as "custom JavaScript/CSS, no framework detected" with file counts; vanilla JS is no longer assumed whenever Tailwind/Foundation/Alpine are absent. Results go to the scan summary, a deterministic **Front-End Stack** managed block in `CLAUDE.md`/`AGENTS.md`, discovery mode, and new Bootstrap/Bulma/jQuery/Material UI/Foundation/vanilla-JS library references. Tests: `test-frontend-detection.sh`.
- **Gap fixes: superpowers, MCP guard, placeholders, lifecycle** — Superpowers skills deploy to `.claude/skills/<skill>/` (the nested `.claude/skills/superpowers/` layout was never discovered, and the session-start hook injected a read error instead of the skill); refresh moves nested copies up and re-registers the hook with `CLAUDE_PLUGIN_ROOT`. `safety-guard.sh` covers MCP tools (push/merge/deploy/send/buy/delete/write, SQL writes) and credential-shaped content in Write/Edit; the managed hook matcher is updated on refresh. Copied stack files render `{{VARIABLES}}` (unset ones become readable text; brand colors are no longer faked as `#000000`). New `--shared-policy`, `--uninstall`, `.claude/ai-config/version` stamps, `ai-config-fleet.sh`, `run-tests.sh` + CI workflow; `--doctor` flags missing/stale `@~/.claude/stacks` imports and undefined `enabledMcpjsonServers`; the dead `context7` entry was dropped from stack templates. Tests: `test-lifecycle.sh`, `test-fleet.sh`.
- **`--install-deps`** — installs missing required tools (`jq`, `perl`, `shasum`, …) and `git` through the system package manager (Homebrew; `apt-get` with update-and-retry, `dnf`, `yum`, `pacman`, `zypper`, `apk`; `sudo` only for system managers when not root), and for PHP stacks Intelephense via `npm install -g` (Node.js/npm from the package manager first if needed). Shows the commands, asks on a terminal unless `--force`, and `--dry-run` only prints the plan. Never installs a package manager, never pipes remote install scripts (codegraph and Claude Code stay manual and are named), never runs npm with `sudo`. `AI_CONFIG_PKG_MANAGER` overrides detection. Tests: `test-install-deps.sh`.
- **CMS code intelligence + health checks** — PHP stacks enable the official `php-lsp` plugin (`claude plugin install … --scope local`) when Intelephense is on PATH, respecting explicit settings. `--okf-memory` projects on EE/Coilpack/Craft/Sage get `.okf/architecture/templates.md` from `projects/common/okf/template-map.sh` (embeds, layouts, includes, partials, components, channels/sections/add-ons, reverse index, Craft section routes; deterministic, rewritten only on real changes, additive). Every run preflights required tools (`jq`, `perl`, `shasum`, …) and stops before writing if one is missing, then runs `verify_deployment` (live safety-hook test, policy rules, managed blocks, OKF conformance, codegraph/php-lsp consistency, gitignore) and exits 1 on a critical failure; `--doctor` runs the same checks read-only. `claude` CLI calls read `</dev/null` so a prompt can't hang the script. Tests: `test-cms-intelligence.sh`.
- **OKF memory + code index (opt-in)** — `--okf-memory` records project memory as a Google Open Knowledge Format v0.2 bundle in `.okf/` (read `index.md` first, open only needed concepts; `generated`/`verified`/`stale_after` trust fields), with a managed OKF Memory Protocol block, a `.okf/**`-scoped rule, and `okf-check.sh` conformance/hygiene checks. Seed files are create-only and the mode is sticky. An existing `MEMORY.md` is migrated deterministically on first `--okf-memory` run (sections → concepts, each Decision Log entry → `decisions/<id>.md`, session sections → `handoff.md`; create-only, no model rewrites) and kept unchanged as history. For JS-framework stacks, an installed codegraph with an existing `.codegraph/` index is registered at local MCP scope (never installed) and a Code Index block is added. A per-commit LLM wiki pipeline was evaluated and rejected (token cost, code egress, trust drift). Tests: `test-okf-memory.sh`.
- **Refresh and redeploy are additive** — every shipped file goes through `install_file` / `install_rendered`: missing → added; unedited (hash in `.claude/ai-config/manifest.tsv`, or for legacy projects any committed version in this repo's git history) → updated with a backup; edited → kept, new version staged in `.claude/ai-config/pending/` (`--apply-pending` adopts, with backup). In-place changes — order-preserving `settings.local.json` unions that never remove entries, append-only `.gitignore`, managed CLAUDE.md blocks refreshed between their markers — are backed up per run to `.claude/ai-config/backups/<run>/` and written only on a real change. `--clean` moves config into a backup instead of `rm -rf`; a sticky orchestrator no longer resets a changed `model`. Tests: `test-refresh-additive.sh`.
- **Enforced safety policy for every stack** — `apply_security_policy()` merges `projects/common/security.settings.local.json` into each project on deploy and `--refresh`: secret-file `deny` rules, `ask` rules (push, PRs, publishing, prod deploys, `rm`, destructive git), `ask` rules that override the `git push`/`rm` auto-allows every stack used to ship, `enableAllProjectMcpServers: false` when unset, and registration of the `.claude/hooks/safety-guard.sh` PreToolUse hook (catches `bash -c`, `source .env`, remote copies, cloud CLIs, destructive SQL/git, harness self-edits). Stack templates no longer carry deny lists or hooks. Tests: `test-safety-guard.sh`, `test-security-policy.sh`.
- **Token-cost defaults** — new managed **Response Style** block (concise output; `--no-response-style` opts out); library `@imports` rewritten to on-demand references (`--eager-libraries` keeps them); stack rules path-scoped with `paths:` frontmatter; common rules and managed blocks compressed and scoped; superpowers project copy skipped when the plugin is enabled globally; optional `--effort=<level>`.
- **Harness fixes** — 97 of 108 subagent files had no `name`/`description` frontmatter and were silently ignored by Claude Code (fixed, `model: sonnet`); hook registration merges instead of overwriting `.hooks`; `merge_settings_json` unions `ask` rules and no longer aborts `--refresh` under `set -e`; common safety rules deploy to stacks without a `rules/` dir; removed a hardcoded client name from the EE/Coilpack templates.
- **`--refresh` now respects library curation** — `.claude/libraries/` is no longer blindly re-copied. A library that's already present is updated; a deleted one is re-added only when this refresh newly *detects* its technology (`tailwind.md`/`alpinejs.md`/`foundation.md`/`scss.md` via `library_is_detected()`). Framework libraries are stack-implied and stay removed once curated away. Rules/agents/skills were already not re-copied on refresh (refresh exits before those blocks).
- **Added always-on memory protocol block** — `append_memory_policy()` appends a managed `<!-- BEGIN/END MEMORY PROTOCOL -->` block to every `CLAUDE.md` (and `AGENTS.md` with `--with-openai`), so the read-MEMORY.md-at-start / log-every-change behavior is actually in always-loaded context (the `.claude/rules/memory-management.md` rule was deployed but never `@import`ed). Source: `projects/common/memory-protocol.md`. Idempotent across refresh.
- **Added always-on safety guardrails** — every deploy/refresh appends a managed **Operational Safety Guardrails** block to each project's `CLAUDE.md` (and `AGENTS.md` with `--with-openai`): never read secrets/`.env`/credentials, never push to GitHub without explicit per-action approval, never change production without explicit permission. Source: `projects/common/safety-guardrails.md`; reference rule: `projects/common/rules/deployment-safety.md` (deployed to `.claude/rules/`). Idempotent across refresh via `<!-- BEGIN/END SAFETY GUARDRAILS -->` markers.
- **Superpowers auto-updates on deploy/refresh** — `deploy_superpowers()` now runs `update-superpowers.sh` (best-effort) first, pulling the latest squashed subtree from the fork. Skips cleanly when the optimizer repo is dirty/offline. Opt out with `--skip-superpowers-update`.
- **Documented `--with-openai`** — the AGENTS.md flag for OpenAI Codex / API tools is now covered in `docs/guides/setup-script.md`.
- **Added `--orchestrator` flag** — opt-in Opus orchestrator + Sonnet implementer pattern. Pins the main session to Opus (`model: "opus"`), forces all subagents to Sonnet (`CLAUDE_CODE_SUBAGENT_MODEL=sonnet`), deploys an `implementer` subagent, and appends a Model & Delegation Policy block to `CLAUDE.md`. Sticky across `--refresh`. Templates live in `projects/common/orchestrator/`. Requires `jq`.
- **Fixed SessionStart hook deployment** — hooks now injected into `settings.local.json` (where Claude Code actually reads them) instead of a standalone `hooks.json` that was never loaded
- **Fixed `@import` paths** in `nextjs`, `craftcms`, `wordpress-roots`, and `docusaurus` templates — broken `../shared/knowledge/` paths replaced with correct `.claude/libraries/` paths
- **Added `astro` standalone stack** — handles plain Astro projects (Content Collections, MDX, islands) that previously fell through to `custom`
- **Added `bun` and `pnpm`** to allowed commands in all stack `settings.local.json` templates
- **Removed dead `detect_stack()` function** — stack detection code was duplicated; consolidated into the single inline detection block
- **Fixed standalone Astro detection** — plain Astro projects (no Sanity/Strapi) now correctly detected instead of falling through undetected
- **Fixed `frontend/astro.config.*` detection** — subdirectory-layout Astro projects without Strapi now correctly fall back to `astro` stack instead of being undetected
- **Added package.json Strapi fallback** — `astro-strapi` detection now works via `package.json` when no `astro.config.*` config file is present
- **Updated `token-optimization.md`** — removed outdated token budget table; replaced with current strategy guidance
- **Cleaned up repo `settings.local.json`** — removed accumulated junk command approvals
- Genericized all templates (replaced hardcoded project references with `{{PLACEHOLDER}}` variables)
- Added `sensitive-files.md` rule to prevent reading credentials, secrets, and API keys
- Added 5 headless CMS stacks: `craftcms-nuxt`, `craftcms-nextjs`, `ee-nextjs`, `astro-strapi`, `astro-sanity`
- Added `settings.local.json` with stack-appropriate permissions to all stacks
- Added `{{BRAND_*}}` color placeholders for project brand colors
- Fixed cross-platform `sed -i` compatibility (macOS/Linux)
- Implemented `--skip-vscode` and `--install-extensions` CLI flags
- Added memory bank system (`MEMORY.md`, memory rules, memory skill)
- Added token optimization rules
- Added 15 Superpowers workflow skills

## Quick Reference

```bash
# Auto-detect and deploy
ai-config --project=.

# Discovery mode for unknown stacks
ai-config --discover --project=.

# Refresh (additive: keeps your edits, backs up changes, never touches MEMORY.md)
ai-config --refresh --project=.

# Project memory as an OKF bundle (.okf/) instead of MEMORY.md
ai-config --project=. --okf-memory

# Read-only health check: prerequisites, live safety-hook test, config consistency
ai-config --doctor --project=.

# Install missing tools first (jq, git; Intelephense for PHP stacks) — asks unless --force
ai-config --project=. --install-deps

# Share the safety policy with teammates (committed .claude/settings.json)
ai-config --project=. --shared-policy

# Apply the stack's protected paths but skip the advisory .claudeignore
ai-config --project=. --no-claudeignore

# Remove ai-config from a project (unedited files only; everything backed up)
ai-config --uninstall --project=.

# Record this project's policy in a committed ai-config.conf (stack, flags, decisions
# path, files removed on purpose, [remote] production targets) so a fresh clone redeploys the tuned config
ai-config --save-policy --project=.

# Health check (or --refresh) every ai-config project under a folder
ai-config-fleet --root=~/sites

# Adopt staged new versions of files you edited (backs up first)
ai-config --refresh --apply-pending --project=.

# Preview without changes
ai-config --dry-run --project=.

# Skip VSCode settings
ai-config --project=. --skip-vscode

# Install VSCode extensions
ai-config --project=. --install-extensions

# Force clean reinstall
ai-config --clean --force --project=.

# Deploy AGENTS.md for OpenAI Codex / API tools (opt-in)
ai-config --project=. --with-openai

# Opus orchestrator + Sonnet implementer pattern (opt-in)
ai-config --project=. --orchestrator

# Guard every Claude session on this machine (install.sh runs it; --check / --remove)
scripts/install-global-guard.sh

# Front-end design skills on a CMS project (JS stacks get them by default)
ai-config --project=. --design-skills

# Profiles (who you are per context) live in the private ~/.config/ai-config repo:
echo personal > ~/.config/ai-config/profile                # this computer's default
code ~/.config/ai-config/profiles/personal.conf            # your details
~/.claude/skills/noslop/scripts/profile.sh                 # which profile is active here
# A project uses another with "profile = cps" under [options] in ai-config.conf.
# Full steps: docs/guides/profiles.md
```
