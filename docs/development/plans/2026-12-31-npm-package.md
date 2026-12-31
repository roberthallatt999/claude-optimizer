# npm package implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `npx <package> --project=.` sets a project up without cloning the repo, and `npm install -g <package>` gives the same three commands as `install.sh`.

**Architecture:** The package holds the same shell scripts. A small Node launcher copies the package to a permanent folder in the user's home, then runs the script from there with `bash`. Nothing depends on where npm unpacked it, so `npx`, a global install and a project dependency all behave the same.

**Tech stack:** bash 3.2, Node 18+ (launcher only, no dependencies), npm, GitHub Actions.

**Spec:** the "Design" section below. There's no separate spec.

## Design

`git clone` stays the main way to install. npm is a second way in for people who already have Node. PHP projects don't need Node for `ai-config` itself, so it can't become a requirement.

What a trial on 2026-12-31 showed (`npm pack`, unpack, deploy, refresh and health check with a temporary `HOME`):

| Found | What the plan does about it |
|---|---|
| Deploy, refresh and `--doctor` all worked from the unpacked package (2.4 MB) | Nothing to change in the templates |
| npm starts commands through a symlink, and `setup-project.sh` then can't find `projects/` | A Node launcher, which knows its real folder |
| The global skills and the guard in `~/.claude` are links into the install folder. The `npx` cache and `node_modules` can both be deleted | Copy to a permanent folder first |
| `setup-project.sh` asks `git` about its own folder. Inside a project's `node_modules`, that's the user's repository | Only use `git` when the folder is this repo's own checkout |
| The version stamp was `commit=unknown` | Use the package version when there's no checkout |
| npm dropped `send/node_modules/ms` from the brainstorm preview's libraries, plus four dotfiles that don't matter | Ship those libraries as one archive |

The permanent folder:

```
~/.local/share/ai-config/
├── versions/1.0.0/     # a copy of the package
└── current -> versions/1.0.0
```

Scripts always run through `current`, so links made in `~/.claude` point there and survive an update. A new version is copied to a temporary name and renamed, so an interrupted copy is never used. The previous version is kept; older ones are removed.

**Not in scope:** Windows without WSL, rewriting anything in JavaScript, automatic updates, and removing `install.sh`.

## Decisions needed before Task 4

- **The name.** `claude-optimizer` on npm belongs to someone else. A scoped name such as `@roberthallatt999/ai-config` needs an npm account or organization with that scope. The tasks below use `$PKG`.
- **First version number.** The plan assumes `1.0.0`.

## Global constraints

- `ai-config` from a git clone behaves exactly as today, including `commit=<sha>` in the version stamp.
- The launcher has no npm dependencies and no `postinstall` script. Installing the package changes nothing outside npm's own folders until a command is run.
- `package.json` has `"os": ["darwin", "linux"]` and `"engines": {"node": ">=18"}`.
- Links in `~/.claude` that point to a git clone are never repointed by the npm version. It says so and carries on.
- No npm token is stored anywhere. Releases use npm's trusted publishing from GitHub Actions.
- Tests set `HOME` to a temporary folder and never publish.

## Review focus

- Two `npx` runs at once on a new computer: both succeed, and `current` points at a complete copy. (Task 2)
- `bash`, `git` or `jq` is missing: one clear sentence, not a Node stack trace. (Task 2)
- `Ctrl+C` during a question, or a non-zero exit from the script: the same exit status reaches the caller. (Task 2)
- The home folder has a space in its path. (Task 2)
- A secret or private file in the working folder at publish time: `files` lists what goes in, and a test checks the list. (Task 3)

---

### Task 1: Only trust git in our own checkout

**Files:**
- Modify: `setup-project.sh:1575` (`is_unedited_copy`), `:1917` (`ai_config_commit`), `:5626` (`update_superpowers`)
- Modify: `scripts/update-superpowers.sh` (preflight)
- Create: `tests/test-npm-package.sh`

**Interfaces:**
- Produces: `own_checkout`, returning 0 only when `git -C "$SCRIPT_DIR" rev-parse --show-toplevel` is the real path of `$SCRIPT_DIR`. `ai_config_commit` prints `<sha>`, else `v<version>` from `$SCRIPT_DIR/package.json`, else `unknown`.

- [ ] **Step 1: Write the failing tests.** Copy the repo without `.git` into `$work/site/node_modules/pkg`, with `$work/site` a clean git repository that ignores `node_modules`, and add a `package.json` with version `9.9.9`. Deploy to `$work/site` from that copy.

```bash
check "the stamp is the package version" 'grep -qx "commit=v9.9.9" "$site/.claude/ai-config/version"'
check "the project's own history isn't touched" '[[ $(git -C "$site" rev-list --count HEAD) == "$before" ]]'
check "the skills updater says it was skipped" '[[ $("$pkg/scripts/update-superpowers.sh" 2>&1) == *"not its own git checkout"* ]]'
```

- [ ] **Step 2: Run** `bash tests/test-npm-package.sh`. Expected: the first and third fail.
- [ ] **Step 3: Implement `own_checkout`** and use it in the three functions. The updater needs the same check in its own preflight, since it can be run directly. Without a checkout, `is_unedited_copy` returns 1 for a file with no manifest entry: the file counts as edited and is kept.
- [ ] **Step 4: Run** `tests/run-tests.sh`. Expected: every suite passes.
- [ ] **Step 5: Commit** `fix(setup): don't ask the project's git about ai-config`.

### Task 2: The launcher

**Files:**
- Create: `bin/run.js`, `bin/ai-config.js`, `bin/ai-config-fleet.js`, `bin/ai-config-docs.js`
- Create: `package.json` (name, version, `bin`, `os`, `engines`, `license`, `repository`; no dependencies)
- Test: `tests/test-npm-package.sh`

**Interfaces:**
- Produces: `run(script, args)` in `bin/run.js`. It makes sure `current` is this version, runs `bash <current>/<script> ...args` with `stdio: 'inherit'`, and exits with its status, or 128 plus the signal number. The three command files each call it with `setup-project.sh`, `ai-config-fleet.sh` or `serve-docs.sh`. `AI_CONFIG_HOME` overrides `~/.local/share/ai-config`.

- [ ] **Step 1: Write the failing tests.** Run the launcher through a symlink, with `HOME="$work/my home"`:
  - deploys to a project, and `current/projects` exists
  - `readlink "$HOME/.claude/skills/noslop"` contains `/ai-config/current/`
  - `--stack=nope` exits 1
  - with `PATH` lacking `bash`: exits 127 and prints `ai-config needs bash`
  - two runs started together both exit 0, and no temporary folder is left in `versions/`
  - after the version changes to `9.9.10`, `current` points to it and the old copy is still there; after `9.9.11`, `9.9.9` is gone
  - with `~/.claude/skills/noslop` already linked to another folder, that link is unchanged
- [ ] **Step 2: Run them.** Expected: fail, `bin/ai-config.js` doesn't exist.
- [ ] **Step 3: Implement.** Copy with `fs.cpSync` to `versions/.<version>.<pid>` and `fs.renameSync` into place. If the target already exists, another run won, so delete the temporary copy. Replace `current` by making a new symlink and renaming it over the old one.
- [ ] **Step 4: Run them again.** Expected: all pass.
- [ ] **Step 5: Commit** `feat(npm): run ai-config from an npm package`.

### Task 3: What goes in the package

**Files:**
- Modify: `package.json` (`files`, `scripts.prepack`), `bin/run.js`, `.gitignore` (the archive)
- Create: `scripts/npm-prepack.sh`
- Test: `tests/test-npm-package.sh`

**Interfaces:**
- Produces: `vendor/brainstorm-node-modules.tgz`, made by `prepack`. The launcher unpacks it into `superpowers/skills/brainstorming/scripts/` in the permanent copy, before the rename.

`files`: `bin/`, `setup-project.sh`, `ai-config-fleet.sh`, `serve-docs.sh`, `index.html`, `docs/`, `assets/`, `projects/`, `global-skills/`, `design-skills/`, `devcontainer-kit/`, `vendor/`, `profiles/`, `scripts/`, `superpowers/`, `!superpowers/**/node_modules`, `!docs/development/`.

- [ ] **Step 1: Write the failing tests** on `npm pack` output. Skip them with a message when `npm` isn't installed.
  - every tracked file under the listed folders is in the package, except `node_modules`, `docs/development/`, `.gitignore` and `.npmignore`
  - nothing untracked is in it, except the archive: put a file called `scripts/private-note.txt` in the copy being packed and expect `prepack` to stop with its name
  - after a run, `node -e 'require("send")'` works in the permanent copy's `superpowers/skills/brainstorming/scripts`
  - the package is under 5 MB
- [ ] **Step 2: Run them.** Expected: fail.
- [ ] **Step 3: Implement.** `npm-prepack.sh` stops if `git status --porcelain` isn't empty, then writes the archive.
- [ ] **Step 4: Run** `tests/run-tests.sh`. Expected: every suite passes.
- [ ] **Step 5: Commit** `feat(npm): choose what the package contains`.

### Task 4: Publish from GitHub

**Files:**
- Create: `.github/workflows/publish.yml`
- Modify: `.github/workflows/tests.yml` (shellcheck list), `docs/development/contributing.md`

- [ ] **Step 1: Write the workflow.** It runs on tags `v*`, on `ubuntu-latest`, with `permissions: { contents: read, id-token: write }`. In order: check that the tag equals `v` plus the version in `package.json`, run `tests/run-tests.sh`, then `npm publish --access public`. Trusted publishing adds the provenance statement by itself.
- [ ] **Step 2: Check it without publishing.** Run `npm publish --dry-run --access public`. Expected: the file list and `$PKG@1.0.0`, no errors.
- [ ] **Step 3: Add "Release a version" to `contributing.md`:** change the version, add the changelog entry, commit, tag, push the tag.
- [ ] **Step 4: Commit** `ci: publish the npm package from a tag`.
- [ ] **Step 5: The owner publishes the first version** by hand from their own terminal (`npm login`, then `npm publish --access public`). Then, on npmjs.com under the package's settings, they add this repository and `publish.yml` as the trusted publisher. Check npm's current [trusted publishing page](https://docs.npmjs.com/trusted-publishers/) first for the npm version it needs.

### Task 5: Document it

**Files:** Modify `README.md`, `docs/getting-started/installation.md`, `docs/guides/updating-projects.md`, `docs/reference/file-structure.md`, `docs/development/changelog.md`

- [ ] **Step 1:** In `installation.md`, add "Install with npm" after the `git clone` steps: `npx $PKG --project=.` to try it, `npm install -g $PKG` to keep it, `npm update -g $PKG` to update. Say that `jq` and `git` are still needed, where the permanent copy lives, and how to remove it. Say to use one way or the other, not both.
- [ ] **Step 2:** One line in the README's Install section, linking there.
- [ ] **Step 3: Run** `tests/run-tests.sh`. Expected: every suite passes.
- [ ] **Step 4: Commit** `docs: install with npm`.

## Order

Do this after the [layered stacks plan](2026-12-31-layered-stacks.md) or before it, not at the same time: both change how `setup-project.sh` finds its files.
