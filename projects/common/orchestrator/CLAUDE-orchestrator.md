<!-- BEGIN ORCHESTRATOR POLICY (managed by ai-config --orchestrator; do not edit between markers) -->
## Model & Delegation Policy

This project runs Opus in the main session and Sonnet in subagents.

- **Main session model:** Opus (pinned via `model` in `.claude/settings.local.json`).
- **Subagent model:** every subagent runs on Sonnet via the `CLAUDE_CODE_SUBAGENT_MODEL`
  environment variable in `.claude/settings.local.json`. This wins over a subagent's own
  `model:` frontmatter, so delegated work never uses the Opus quota.

Delegation is a cost lever, not a rule. Hand work to the `implementer` subagent when it is
self-contained and large enough that a fresh context is cheaper than doing it here: a
decided feature, scaffolding, a mechanical refactor across many files. Keep it here when it
needs back-and-forth, depends on context built up in this conversation, or is small enough
that writing the spec costs about as much as the work. The implementer can't see this
conversation, so its spec has to stand alone.

Review its result here before accepting it (a subagent reviewer would also be pinned to
Sonnet): read the diff for correctness, security, output escaping and query safety, and send
corrections back as a new spec if needed.

> `CLAUDE_CODE_SUBAGENT_MODEL=sonnet` also moves the built-in `Explore` agent from Haiku to
> Sonnet. That stays off the Opus quota; it is only slightly less efficient for file search.
<!-- END ORCHESTRATOR POLICY -->
