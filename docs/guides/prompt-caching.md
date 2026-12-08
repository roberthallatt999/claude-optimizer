# Prompt Caching

Claude Code caches the prompt prefix on every request by itself. There is no switch to turn
caching on, and ai-config does not add one. What a deployment *can* decide is how long the cache
survives a pause, and whether the rest of the configuration leaves the cached prefix alone.
This guide covers what ai-config sets, what `--doctor` checks, and how to see the cache working.

Sources: Anthropic's [How Claude Code uses prompt caching](https://code.claude.com/docs/en/prompt-caching),
[Manage costs](https://code.claude.com/docs/en/costs) and
[status line](https://code.claude.com/docs/en/statusline) pages (read 2026-12-08).

## How the cache works in Claude Code

Every turn re-sends the whole conversation. The API matches the start of the request (the
prefix) against what it processed recently and bills the matching part at the cached rate,
roughly a tenth of the input price. Claude Code orders each request so the parts that rarely
change come first:

| Layer | Holds | Rebuilt when |
|---|---|---|
| System prompt | Core instructions, tool definitions | The set of tool definitions changes |
| Project context | `CLAUDE.md`, auto memory, rules without `paths:` | Session start, `/clear`, `/compact` |
| Conversation | Messages, tool results | Appended to every turn |

A change anywhere in the prefix recomputes everything after it. Two things outside the table
also start a fresh cache: the **model** (each model has its own cache) and, on models before
Fable 5.1 / Opus 5.5 / Sonnet 5.5 / Haiku 5.5, the **effort level**.

The cache expires after a period of inactivity: five minutes by default, or one hour. Each
request that hits the cache resets the timer. On a Claude subscription within plan usage,
Claude Code already asks for the hour for the main conversation. On an API key, on usage
credits (once the plan's included usage is spent) or through a cloud provider, it falls back
to five minutes, and the first turn after a coffee break re-reads the whole conversation
at the full input price.

## What ai-config sets

**`promptCacheTtl: "1h"`** in `.claude/settings.local.json`, for the main conversation. This
keeps the one-hour lifetime wherever you sign in, so stepping away for 5–60 minutes does not
cost a full re-read when you come back. The trade: one-hour cache writes cost 2× the input
price instead of 1.25×, so a session that never pauses past five minutes pays a little more.
For interactive development that is the right side of the trade; a batch job that fires
requests continuously can set `5m`.

- Set once: a value already in the file is never changed by a default run.
- `--cache-ttl=5m` / `--cache-ttl=1h` sets it explicitly; `cache-ttl = 5m` under `[options]` in
  `ai-config.conf` does the same for every run, and `--save-policy` records an explicit value.
- `--cache-ttl=off` (or `cache-ttl = off`) leaves the key alone and lets Claude Code decide.
  Nothing removes the key; delete it from `settings.local.json` yourself if you change your mind.
- The key needs Claude Code 2.1.242. When an older `claude` is on PATH the run says so and
  writes nothing; `--refresh` after upgrading adds it.
- Subagents, compaction and session titles keep Claude Code's five-minute default: they run
  inside a turn and rarely idle. To change that, set `subagentPromptCacheTtl` in the same file
  (same values), or `cacheTtl` under `experimental` in one agent's frontmatter.
- `--uninstall` leaves the key in place, like `model` and `effortLevel`.

Nothing is added to `CLAUDE.md` or the rules for this. A rule *about* caching would itself be
tokens in every request, and the behaviours that matter are the developer's, not Claude's.

## What `--doctor` checks

The Prompt cache section of the health check reports:

| Check | Result |
|---|---|
| `DISABLE_PROMPT_CACHING`, `…_OPUS`, `…_SONNET`, `…_HAIKU`, `…_FABLE` set in the shell, or in the `env` block of project, shared or user settings | **warn** — every request re-reads the context uncached |
| `FORCE_PROMPT_CACHING_5M` set | **warn** — overrides `promptCacheTtl` |
| `promptCacheTtl` present and `1h` or `5m` | ok |
| `promptCacheTtl` present with another value | **warn** — Claude Code ignores it |
| `promptCacheTtl` missing | **warn**, or info when `cache-ttl = off` or Claude Code predates the key |
| `model: "opusplan"` in project or user settings | **warn** — every plan-mode toggle is a model switch |
| `ENABLE_TOOL_SEARCH=false` | **warn** — MCP schemas load into the prefix; a server connecting or a tool denied mid-session rebuilds the cache |
| `ENABLE_TOOL_SEARCH=auto…` | info |
| `.mcp.json` servers with `alwaysLoad: true` | info — their full schemas ride in every request |
| A skill or command whose frontmatter sets `model:` (not `inherit`) without `context: fork` | **warn** — each invocation on another model re-reads the conversation uncached |
| `CLAUDE.md` size, including one level of `@imports` | ok under 200 lines, info to 500, warn above |
| No `statusLine` configured anywhere | info — points at the installer below |

Warnings count toward the health-check total but never fail a deploy.

## What to avoid mid-session

These rebuild part or all of the cache, so do them at the start of a session or at a natural
break, not in the middle of a task:

- **`/model`**, `opusplan`, automatic model fallback, and skills or commands that pin a model.
- **`/effort`** on models older than Fable 5.1 / Opus 5.5 / Sonnet 5.5 / Haiku 5.5, or on
  Bedrock, Google Cloud and a Claude apps gateway on any model.
- **`/fast`**: fast mode and standard speed keep separate caches.
- **Connecting or disabling an MCP server, enabling or disabling a plugin that provides one**,
  when tool search is off. With tool search (the default) the first request's tool list is kept
  for the whole conversation.
- **A bare tool name in `permissions.deny`** (`Bash`, `WebFetch`, `mcp__*`) when tool search is
  off; scoped rules such as `Bash(rm *)` never change the tool list.
- **`/compact`**: the conversation layer is replaced and `CLAUDE.md` is re-read from disk. Run it
  between tasks, not mid-task, and prefer `/rewind` to abandon a path: it truncates back to a
  prefix that is already cached.
- Many screenshots: when a request would pass the image limit, Claude Code drops the oldest
  batch and reprocesses the conversation from that point.

Safe mid-session: editing source files, editing `CLAUDE.md` (held in memory until `/clear`,
`/compact` or restart), changing permission mode or output style, invoking skills, `/recap`,
`/rewind`, and spawning subagents (each has its own cache; the parent's is untouched).

## Seeing it work

`/usage` shows a `Prompt cache (main)` line after the first response: request count, share of
input tokens served from cache, misses with their likely cause, and whether the cache is warm.
To watch it continuously, install the status line once per computer:

```bash
scripts/install-statusline.sh
```

It registers `scripts/statusline.sh` as the user-level `statusLine` in `~/.claude/settings.json`
(backed up first), so a `git pull` updates it. The line reads:

```
Opus · my-site · main | ctx 63% | cache 91% warm 1h miss: tools changed | high | $0.55
```

`ctx` is context used as a share of the auto-compact window (yellow from 60%, red from 85%),
`cache` is the session's hit ratio with warm/cold and the TTL in effect, then the effort level
and the estimated session cost. A status line you already have is left alone (`--force`
replaces it); `--check` and `--remove` exist, and `install.sh` runs the installer when no
status line is configured. A project's `.claude/settings.json` `statusLine` takes precedence
over the user-level one.

For a fleet, the OpenTelemetry exporter reports `claude_code.token.usage` with
`type = cacheRead | cacheCreation` per user and session.
