<p align="center">
  <img src="assets/hero.png" width="100%" alt="Claude Optimizer. One command teaches Claude Code how your project is built, and puts a gate in front of anything that could do damage. npm test goes through, git push waits for your yes, and cat .env is stopped.">
</p>

<p align="center">
  <a href="https://roberthallatt999.github.io/claude-optimizer/"><strong>Read the docs</strong></a> &nbsp;|&nbsp;
  <a href="#install"><strong>Install</strong></a> &nbsp;|&nbsp;
  <a href="https://roberthallatt999.github.io/claude-optimizer/#docs/reference/stacks.md"><strong>Supported stacks</strong></a>
</p>

<p align="center">
  <a href="https://github.com/roberthallatt999/claude-optimizer/actions/workflows/tests.yml"><img src="https://github.com/roberthallatt999/claude-optimizer/actions/workflows/tests.yml/badge.svg" alt="Tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License: MIT"></a>
</p>

# Claude Optimizer

Claude Code starts every project knowing nothing about it, and it can run almost any command you can. Claude
Optimizer fixes both. Run `ai-config` in a project folder and it works out what the site is built with, then sets
Claude Code up for it.

> [!NOTE]
> **This is an opinionated setup.** The stacks, rules and skills here are the ones I use and trust, not a list of
> everything good. If something you like is missing, that isn't a verdict on it. You can
> [switch parts off or change them per project](docs/README.md#make-it-yours), or fork the repo and make it your own.
> It's MIT-licensed, so you don't need to ask.

```console
$ ai-config --project=.
Auto-detected stack from project files: nextjs
  ✓ CSS: Tailwind CSS 4.0.0 (package.json)
  ✓ JavaScript: React 19.0.0 (package.json)
  …
Additive update summary: 122 added, 0 updated (unedited), 0 kept with your edits
  Health check: 0 failures, 0 warning(s)
```

## What you get

- **Claude knows your stack.** It gets your framework's rules, commands and library notes. There are
  [19 setups](docs/reference/stacks.md), including WordPress, Craft CMS, ExpressionEngine, Next.js, Nuxt, SvelteKit
  and Astro, and a discovery mode for everything else.
- **Secrets stay unread.** A guard checks each command before it runs. It blocks `.env` files, keys and password
  files by name, and looks inside other files for credentials before Claude sees them.
- **Risky steps wait for you.** `git push`, deploys, deletes and changes to a live server ask first.
- **Claude remembers.** Decisions and changes are written down, so the next session doesn't start from zero.
- **Lower running cost.** Rules and library notes load only when they're needed, and long command output stays out
  of the conversation.
- **Your edits are safe.** Updates keep files you changed, back up everything, and `--uninstall` takes it all out.

It's shell scripts. There's no account, no service and nothing running in the background.

> **What the guard is and isn't.** It catches mistakes, and it's tested against hundreds of ways a command can reach
> a secret. It isn't a wall: a program Claude writes and runs can still open files. When you need a wall, add a
> [sandbox](docs/guides/sandbox.md).

## Install

You need [Claude Code](https://claude.com/claude-code), `git` and `jq` on a Mac, Linux, or Windows with WSL. If you
don't have `jq`, run `brew install jq` on a Mac or `sudo apt-get install jq` on Ubuntu.

Run these three commands in Terminal, one at a time.

```bash
git clone https://github.com/roberthallatt999/claude-optimizer.git ~/.ai-config
```

```bash
~/.ai-config/install.sh
```

```bash
source ~/.zshrc
```

If you use bash rather than zsh, run `source ~/.bashrc` for the last one instead. More detail:
[Install](docs/getting-started/installation.md).

## Set up a project

Go to the project's folder. Change the path to your own project:

```bash
cd ~/sites/my-site
```

Then run:

```bash
ai-config --project=.
```

That's all. Start Claude Code in that folder as usual. More detail:
[Set up a project](docs/getting-started/quick-start.md).

## The commands you'll use most

Run each one from inside the project folder.

| To do this | Run |
|---|---|
| Set up a project | `ai-config --project=.` |
| Update it after you update ai-config | `ai-config --refresh --project=.` |
| Check everything works (changes nothing) | `ai-config --doctor --project=.` |
| See what would happen, without changing anything | `ai-config --dry-run --project=.` |
| Remove ai-config from the project | `ai-config --uninstall --project=.` |

To check every project in a folder at once:

```bash
ai-config-fleet --root=~/sites
```

Every option is listed on [All ai-config options](docs/guides/setup-script.md).

## Read the docs

The docs are online at **[roberthallatt999.github.io/claude-optimizer](https://roberthallatt999.github.io/claude-optimizer/)**. Every command has a **Copy**
button. To read them offline, run `ai-config-docs`.

## Where to go next

| I want to… | Read |
|---|---|
| Install it | [Install](docs/getting-started/installation.md) |
| Set up my first project | [Set up a project](docs/getting-started/quick-start.md) |
| Know what files it adds | [What it adds to a project](docs/getting-started/configuration.md) |
| Update projects | [Keep projects up to date](docs/guides/updating-projects.md) |
| Understand the safety rules | [How it keeps you safe](docs/guides/safety.md) |
| Save settings for one project | [The project settings file](docs/guides/project-policy.md) |
| Run Claude in a locked-down container | [Sandboxes](docs/guides/sandbox.md) |
| Change ai-config itself | [Contributing](docs/development/contributing.md) |

## Take part

Found a bug, or want your framework supported? [Open an issue](https://github.com/roberthallatt999/claude-optimizer/issues)
or read [Contributing](docs/development/contributing.md). If it saves you time, a star helps other people find it.

## Credits and licence

MIT licence. See [LICENSE](LICENSE).

The workflow skills come from [Superpowers](https://github.com/obra/superpowers) by Jesse Vincent, through
[this fork](https://github.com/roberthallatt999/superpowers). They're MIT-licensed separately; see
[superpowers/LICENSE](superpowers/LICENSE).
