<!-- BEGIN ORCHESTRATOR POLICY (managed by ai-config --orchestrator; do not edit between markers) -->
## Model & Delegation Policy

This project runs Opus in the main session and Sonnet in subagents.

- **Main session model:** Opus (pinned via `model` in `.claude/settings.local.json`).
- **Subagent model:** `CLAUDE_CODE_SUBAGENT_MODEL=sonnet` in `.claude/settings.local.json`
  runs subagents on Sonnet when nothing else picks a model. A model you pass when starting a
  subagent, or a `model:` line in its definition, wins over it. The shipped agents name
  `sonnet`, except `security-reviewer` (`inherit`: it reviews on this session's model).

Delegation is a cost lever, not a rule. Hand work to the `implementer` subagent when it is
self-contained and large enough that a fresh context is cheaper than doing it here: a
decided feature, scaffolding, a mechanical refactor across many files. Keep it here when it
needs back-and-forth, depends on context built up in this conversation, or is small enough
that writing the spec costs about as much as the work. The implementer can't see this
conversation, so its spec has to stand alone.

Review its result before accepting it: read the diff for correctness and send corrections
back as a new spec if needed. For changes to login, access checks, forms, uploads or personal
data, the `security-reviewer` agent gives a review from a fresh context.
<!-- END ORCHESTRATOR POLICY -->
