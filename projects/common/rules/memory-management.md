---
paths:
  - "MEMORY.md"
  - "MEMORY-ARCHIVE.md"
{{DECISION_PATHS}}
---

# Memory Management

{{#OKF_MEMORY}}
This project records memory in `.okf/`. `MEMORY.md` is read-only history: read it for past
decisions, never add to it. When to update is in `CLAUDE.md` (OKF Memory Protocol); the formats
are in `.claude/rules/okf-memory.md`.
{{/OKF_MEMORY}}
{{#MEMORY_MD}}
Formats for `MEMORY.md`. The when-to-update protocol lives in `CLAUDE.md`
(Project Memory Protocol).

## Structure

```
MEMORY.md
├── Project Identity   # name, purpose, stakeholders
├── Architecture       # stack, patterns, key decisions
├── Active Context     # current focus, Recent Changes
├── Decision Log       # why choices were made
└── Session Handoff    # what the next session needs
```

## Recent Changes (one row per meaningful change)

```markdown
| Date | Change | Files |
|------|--------|-------|
| 2026-01-25 | Added user authentication | auth.ts, middleware.ts |
```

## Decision Log

Architectural decisions go in `{{DECISION_LOCATION}}`. The when-to-record protocol is in
`CLAUDE.md`; this is the format.

```markdown
### DEC-001: Decision title
- **Date:** 2026-01-25
- **Context:** why a decision was needed
- **Decision / Rationale:** what was chosen and why over alternatives
- **Consequences:** trade-offs worth remembering
```

{{/MEMORY_MD}}
## What to record

- Architectural decisions, project conventions, known issues and workarounds, key file
  locations.
- Web projects: new UI components, third-party integrations, required environment
  variable **names**, API routes/procedures, design-token decisions.

## What not to record

- Secret values (record the variable name only), personal preferences, raw error
  output (summarize), or anything already obvious from the code or git history.

{{#MEMORY_MD}}
## Compression

Past ~500 lines: move completed sections to `MEMORY-ARCHIVE.md`, leave a one-line
summary in their place, and keep only active context in `MEMORY.md`.
{{/MEMORY_MD}}
