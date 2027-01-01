# Changelog

What changed and why, newest first. For every commit, run `git log --oneline` in the ai-config folder.

## December 2026

- **A tidier repository.** Tests are in `tests/` (run them with `tests/run-tests.sh`), `update-superpowers.sh` and
  `push-env-install.sh` are in `scripts/`, and the sample `CLAUDE.md` files are in `docs/examples/`.
- **Easier first run.** The installer says so when `jq` is missing, can be run twice, works without a terminal,
  and finishes its setup when the commands are already in your shell.
- **Nothing in the repo belongs to one organization.** Tooling written for particular sites moved out. A test
  (`test-private-names.sh`) keeps private names from coming back.
- **Says up front that it's opinionated.** The README and docs home explain that the choices are personal, and how to
  switch parts off, add your own or fork it.
- **Dev containers say what they need.** `--devcontainer` tells you when VS Code's Dev Containers extension is missing
  and how to install it, and the guides ask for it first.
- **Every change gets a log entry.** With `--okf-memory`, Claude is sent back once when files changed but
  `.okf/log.md` has no new entry, and is told about changes made outside Claude. `change-log-check = false` turns it
  off. A copy set up by hand in `.claude/scripts/` is moved to the standard place on refresh.
- **Moving from `MEMORY.md` leaves less to tidy.** Index entries use the first sentence instead of a table row, the
  handoff asks Claude to check old notes against the code, and lines in your `CLAUDE.md` that still mention
  `MEMORY.md` are pointed out. A refresh no longer adds the old session handoff again after you've rewritten it.
- **Two false alarms fixed in the guard.** Python's `json.dump(…)` in a heredoc isn't a database dump, and a note that
  only mentions `ai-config.allow` isn't an edit to it.
- **A refresh no longer stops halfway in a project with an `ai-config.allow`.** It ended silently after the safety
  policy when your user settings blocked nothing on the list. Run `--refresh` again in those projects. The health
  check also no longer reports a rule as missing when it was left out for a file you listed.
- **Docs online.** The same pages `ai-config-docs` shows are published with GitHub Pages.
- **The safety guard checks every file a command would read.** Wildcards, `~`, quoted names, names built from
  variables, and files listed after the first are all followed. If the check can't finish in eight seconds, the
  command is refused instead of let through.
- **Fewer ways around the guard's own protection.** `env -S`, `sed -l -i`, `tree -o` and `less -O` now ask before
  changing its files, and a secret's name written to `.gitignore` can't be piped on to a command that opens it.
  After such a write, only known-safe uses of the ignore file pass (git, printing, copying, exclude options);
  anything else that takes it as input asks.
- **`ai-config.allow`: files you vouch for.** List a file the guard blocks by name but that holds no secret, and
  Claude can read it. Its content is still scanned, and Claude can't change the list. See
  [How it keeps you safe](../guides/safety.md).
- **Token budget check.** Each run estimates what a project loads into every request and warns over 10,000
  tokens. Command output over 15,000 characters goes to a file instead of the conversation.
- **Updates keep your own text.** Anything between `<!-- BEGIN PROJECT -->` and `<!-- END PROJECT -->` in a
  shipped file is carried into the new version. `--apply-pending=PATH` adopts one file at a time.
- **Shorter agents and rules.** Framework specialists are brief checklists that point at your installed version's
  docs. General role agents were retired in favour of one read-only `security-reviewer`.

## November 2026

- **Sandboxes.** `--devcontainer`, `--sandbox=enclave` and `--sandbox=claude` share one list of allowed hosts.
- **A guard for every session**, not only in ai-config projects, plus a secret check on every commit.
- **Live servers.** Commands sent over SSH are parsed: reading is allowed, writing asks, and writing to a
  declared production target is refused.
- **Content scanning.** Files are checked for credentials before Claude reads them, whatever they're called.
- **Engineering practices.** Rules for AI-assisted code, and a check that CI runs the audits a project needs.
- **`.gitignore` rules that don't hide files a site needs**, checked against each framework's own starter.
- **Profiles.** Your name, organization and voice per context, kept in a private folder.
- **`ai-config.conf`.** A committed file that keeps a project's choices through a fresh clone.
- **Design skills** for front-end projects, pinned to a reviewed commit.

## Earlier

- Refreshes add and update files without overwriting your edits.
- Project memory as an `.okf/` folder, with a template map for CMS sites.
- Front-end detection for more than 50 frameworks and tools.
- Headless CMS stacks, and stand-alone Astro, Nuxt, Remix, SvelteKit and T3 stacks.
