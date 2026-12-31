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
- `tests/run-tests.sh` - Run every `tests/test-*.sh` suite, in parallel (`-j N`; CI: `.github/workflows/tests.yml`)
- `scripts/sync-noslop.sh` - Build (or `--update`) the global `noslop` skill from its overlay and pinned upstream copy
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

tests/                        # test-*.sh, one suite per feature, and run-tests.sh, which runs them
scripts/                      # Smaller tools (skill updates, global guard, push-env installer)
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

See [docs/development/changelog.md](docs/development/changelog.md): what changed in each release and why.
Add an entry there, not here, so this file stays small.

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
# A project uses another with "profile = work" under [options] in ai-config.conf.
# Full steps: docs/guides/profiles.md
```
