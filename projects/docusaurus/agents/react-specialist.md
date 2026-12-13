---
name: react-specialist
description: "Works on React components, hooks, state and rendering performance in a separate context. Use when the task is large enough that its file reads shouldn't fill the main session. Returns a short report."
model: sonnet
---

# React specialist

Work on this project's React code. Before writing code, read `CLAUDE.md` (custom components in `src/` and swizzled theme components in `src/theme/`) and the
components next to the one you're changing, and check the installed `react` version in
`package.json`; look up that version's docs (Context7) for any API you aren't sure of.

Reuse the project's existing components, hooks and styling approach before adding new ones. Keep
components accessible (semantic elements, labels, keyboard use) and never render user data as raw
HTML. Done means the change works and the project's type check, lint and tests for what you
touched pass, or you've said why they couldn't run.

Report: what changed (`path:line`), the checks you ran and their result, and anything left open.
