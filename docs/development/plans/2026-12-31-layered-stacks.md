# Layered stacks: Craft CMS + Nuxt implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A combined stack is described by a short list of the single stacks it's made from, not by a second copy of their files. `craftcms-nuxt` goes first.

**Architecture:** `setup-project.sh` reads every stack file through one variable, `STACK_DIR`. When a stack folder holds a `layers.conf`, the script builds a merged folder in a temporary directory and points `STACK_DIR` at it. The rest of the script stays as it is. The stack's own folder is always the last layer, so a file kept there wins.

**Tech stack:** bash 3.2 (the macOS system bash), `jq`, the repo's own `tests/test-*.sh` style.

**Spec:** the "Design" section below. There's no separate spec.

## Design

Why: the combined stacks repeat the single ones. `craftcms-nuxt/settings.local.json` is byte for byte `craftcms/settings.local.json`, so it's missing the Nuxt permissions the `nuxt` stack ships. Every new pairing needs another folder.

What stays per stack: detection, protected paths, permissions, and specialist rules, agents and skills. What Claude finds out for itself (structure, commands, conventions) stays with `/project-discover`.

`projects/craftcms-nuxt/layers.conf`:

```ini
# <stack> [folder it lives in]   first line first; this stack's own files go on top
craftcms
nuxt frontend

[omit]
rules/craft-templates.md
rules/alpinejs.md
commands/alpine-component-gen.md
```

How each kind of file is merged:

| File | Rule |
|---|---|
| `rules/`, `agents/`, `commands/`, `skills/`, `.vscode/`, `*.template` | Copied in order; a later layer replaces a file of the same name |
| `settings.local.json` | First layer's object; `permissions.allow`, `.ask` and `.deny` are the union, in order, without repeats |
| `protected-paths.conf` | Lines joined under `[deny]` and `[ignore]`. A layer with a folder gets it as a prefix in both sections |
| `gitignore-security.txt` | Lines joined. For a layer with a folder, only lines starting with `/` get the prefix (`/dist/` → `/frontend/dist/`); the others already match at any depth |
| `[omit]` paths | Removed from the layers, never from the stack's own folder |

Only stacks with a `layers.conf` change. Out of scope: the other combined stacks, new stack names, changes to detection, and moving `accessibility.md` to one shared copy. Each gets its own plan once this one has run on a real project.

## Global constraints

- bash 3.2: no associative arrays, no `${x,,}`, no `mapfile`.
- `--stack=craftcms-nuxt`, its detection and the `stack=craftcms-nuxt` stamp stay as they are.
- `--refresh` on an existing project stays additive: edited files are kept, and a file the developer deleted stays deleted.
- No protected path is lost. Every `[deny]` and `[ignore]` line `craftcms-nuxt` deploys today is still deployed.
- A layer error stops the run before anything is written to the project.
- Tests deploy to temporary folders with `HOME` set to a temporary folder.
- Changes are recorded in `docs/development/changelog.md`, not `CLAUDE.md`.

## Review focus

- A run is interrupted or fails: the temporary folder is still removed. The script already sets an `EXIT` trap for `FRONTEND_TMP_DIR`, and a second `trap` would replace it. (Task 1)
- `layers.conf` has Windows line endings, trailing spaces or no final newline: it's read correctly. (Task 1)
- A layer is misspelled, or itself has a `layers.conf`: a clear error, nothing deployed. (Task 1)
- An unedited project deployed before this change is refreshed: it gets the new files without anything staged in `pending/`. (Task 3)
- The Nuxt app isn't in `frontend/`: detection already doesn't match, so the project is plain `craftcms`, as today. (Task 3)

---

### Task 1: Build a merged stack folder

**Files:**
- Create: `scripts/stack-layers.sh` (functions only, sourced by `setup-project.sh`)
- Create: `tests/test-stack-layers.sh`
- Modify: `.github/workflows/tests.yml` (add both files to the shellcheck list)

**Interfaces:**
- Produces: `build_layered_stack <projects_dir> <stack> <out_dir>`. Returns 0 and fills `<out_dir>`; returns 1 with one line on stderr. `stack_has_layers <projects_dir> <stack>` returns 0 when `layers.conf` exists.

- [ ] **Step 1: Write the failing tests.** Fixture stacks `base`, `front` and `pair` go in a temporary folder, with `pair/layers.conf` listing `base`, `front frontend`, and `[omit] rules/drop.md`. Assert, using the `record`/`PASS`/`FAIL` style of `tests/test-stack-detection.sh`:

```bash
# base/rules/{a,drop,same}.md, front/rules/same.md, pair/rules/own.md
[[ -f $out/rules/a.md && -f $out/rules/own.md && ! -e $out/rules/drop.md ]]
[[ "$(cat "$out/rules/same.md")" == front ]]
# allow: base [A,B], front [B,C]
[[ "$(jq -c .permissions.allow "$out/settings.local.json")" == '["A","B","C"]' ]]
# protected-paths: base deny *.sql, front ignore .nuxt/
grep -qx 'frontend/.nuxt/' "$out/protected-paths.conf"; grep -qx '\*.sql' "$out/protected-paths.conf"
# gitignore: front has /dist/ and .nuxt/
grep -qx '/frontend/dist/' "$out/gitignore-security.txt"; grep -qx '.nuxt/' "$out/gitignore-security.txt"
```

  Also: the same result with CRLF line endings and no final newline; an unknown layer returns 1 with `Unknown layer 'nope' in pair/layers.conf`; a layer that has its own `layers.conf` returns 1 with `Layer 'pair' in outer/layers.conf is itself layered`; `[omit] rules/own.md` leaves `pair/rules/own.md` in place.

- [ ] **Step 2: Run** `bash tests/test-stack-layers.sh`. Expected: fails, `build_layered_stack: command not found`.
- [ ] **Step 3: Implement both functions.** Check every layer before copying anything. A negated gitignore line (`!/x`) keeps the `!` in front of the prefix.
- [ ] **Step 4: Run it again.** Expected: `0 failed`. Then `shellcheck -S warning scripts/stack-layers.sh tests/test-stack-layers.sh`: no output.
- [ ] **Step 5: Commit** `feat(stacks): build a stack from layers`.

### Task 2: Use it in the setup script

**Files:**
- Modify: `setup-project.sh:949-958` (where `STACK_DIR` is set), `:1280` (the `EXIT` trap), `:3000` (path built from `$STACK`)
- Test: `tests/test-stack-layers.sh`

**Interfaces:**
- Consumes: both functions from Task 1.
- Produces: `STACK_DIR` is the merged folder for a layered stack. `STACK_SOURCE_DIR` is always `$SCRIPT_DIR/projects/$STACK`.

- [ ] **Step 1: Write the failing tests.** Copy the repo (without `.git`) to a temporary folder, add the `base`/`front`/`pair` fixtures to its `projects/`, and run its `setup-project.sh --stack=pair`. Assert that the project gets `rules/a.md` and `rules/own.md` but not `rules/drop.md`; that `.claude/ai-config/version` has `stack=pair`; that a misspelled layer exits non-zero and leaves no `.claude/`; and that no `ai-config-stack.*` folder is left in `$TMPDIR` after either run.
- [ ] **Step 2: Run them.** Expected: the `rules/a.md` assertion fails.
- [ ] **Step 3: Implement.** Create the folder with `mktemp -d "${TMPDIR:-/tmp}/ai-config-stack.XXXXXX"`. Replace the inline trap at `:1281` with one `cleanup_tmp` function that removes both folders. At `:3000` use `$STACK_SOURCE_DIR`, since `is_unedited_copy` looks that path up in git history.
- [ ] **Step 4: Run** `tests/run-tests.sh`. Expected: every suite passes. No shipped stack has a `layers.conf` yet, so no other result may change.
- [ ] **Step 5: Commit** `feat(stacks): deploy layered stacks`.

### Task 3: Turn `craftcms-nuxt` into layers

**Files:**
- Create: `projects/craftcms-nuxt/layers.conf` (exact content in "Design")
- Keep: `CLAUDE.md.template`, `AGENTS.md.template`, `rules/craft-graphql.md`, `rules/nuxt-patterns.md`, `rules/accessibility.md`, `rules/performance.md`, `rules/tailwind-css.md`, `agents/`, `commands/project-analyze.md`, `.vscode/settings.json`, `.vscode/tasks.json`
- Delete: `settings.local.json`, `protected-paths.conf`, `gitignore-security.txt`, `.vscode/launch.json`
- Test: `tests/test-stack-layers.sh`

- [ ] **Step 1: Record today's output.** Deploy the current `craftcms-nuxt` to a temporary project. Save its sorted file list, `permissions` and `.claude/hooks/protected-paths.conf` as `tests/fixtures/craftcms-nuxt-before/`.
- [ ] **Step 2: Write the failing tests** against a fresh deployment: every line of the saved `protected-paths.conf` and every saved permission is still there; every saved file still exists; `Bash(npm run:*)` and `frontend/.nitro/` are now there too; `rules/craft-templates.md` isn't.
- [ ] **Step 3: Add the refresh test.** Deploy with the old files, edit `rules/craft-graphql.md`, delete `agents/nuxt-specialist.md`, then `--refresh` with the new ones. The edit is kept, the deleted agent stays gone, and `.claude/ai-config/pending/` doesn't exist.
- [ ] **Step 4: Run them.** Expected: the `Bash(npm run:*)` and `frontend/.nitro/` assertions fail.
- [ ] **Step 5: Add `layers.conf` and delete the four files.** If a saved line is missing afterwards, keep it in `projects/craftcms-nuxt/` as that stack's own file.
- [ ] **Step 6: Run** `tests/run-tests.sh`. Expected: every suite passes.
- [ ] **Step 7: Commit** `refactor(craftcms-nuxt): build from the Craft and Nuxt stacks`.

### Task 4: Document it

**Files:** Modify `docs/development/contributing.md`, `docs/reference/stacks.md`, `docs/reference/file-structure.md`, `docs/development/changelog.md`

- [ ] **Step 1:** In `contributing.md`, add "Combine two stacks": the `layers.conf` format, the merge table and the `[omit]` rule from this plan. In `stacks.md`, say which stacks are layered. Add `layers.conf` to `file-structure.md` and an entry to the changelog.
- [ ] **Step 2: Run** `tests/run-tests.sh` and open the changed pages with `ai-config-docs`. Expected: suites pass and the links work.
- [ ] **Step 3: Commit** `docs: how layered stacks work`.

## Before converting the next pair

Refresh one real Craft + Nuxt project and read the diff. Then `craftcms-nextjs`, `ee-nextjs` and the `astro-*` pairs can follow, one plan each.
