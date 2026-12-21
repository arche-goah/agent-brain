# <suite> context index — read before any step in this domain

> The one page for every session in this domain (CONVENTIONS §2): what to read when, which way each task takes,
> and what is measured to need the operator's hand. It points, it does not copy: skill text stays in the skills.
> Paths in backticks are relative to the repo root. The main skill names this file in its first section.

## Mandatory reading

| When | Read |
|---|---|
| <trigger: every session, before the first tool call> | `<skills/<main-skill>/SKILL.md>` |
| <trigger: before X> | `<references/<file>.md>` |

## Task routes

| Task | Way | Evidence |
|---|---|---|
| <task> | <tool / skill / procedure, or "hand only: why"> | <date · system · measured / derived> |

Add a row whenever a route is measured; never on assumption.

<!-- Optional: a lookup generated from the suite's own sources (tool list, API list) between
     GENERATED:BEGIN / GENERATED:END markers, written by a suite script with --write and held by its
     --check in CI. Delete this comment if the suite has none. -->
