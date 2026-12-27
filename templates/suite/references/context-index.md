# <suite> context index — read before any step in this domain, and before any hand step

> The one page for every session in this domain (CONVENTIONS §2): what to read when, which ways work, and which are
> missing. It points, it does not copy: skill text stays in the skills. Paths in backticks are relative to the repo
> root. The main skill names this file in its first section.
>
> **Before you hand ANY step to a person, look it up here.** Only a row under "Ways that are missing", or no way found, makes
> it a hand step.
>
> OS cells: `date · version · measured / measured once / derived / not tried`; an empty cell = not tried; `n/a` = does not
> apply on that system; `see …` = measured there, pointed at.

## Mandatory reading

| When | Read |
|---|---|
| <trigger: every session, before the first tool call> | `<skills/<main-skill>/SKILL.md>` |
| <trigger: before X> | `<references/<file>.md>` |

## Ways that work

| Task | Way | macOS | Windows | Linux |
|---|---|---|---|---|
| <task> | <tool / skill / procedure> | <date · version · measured> | | |

## Ways that are missing

| Task | Missing access | macOS | Windows | Linux |
|---|---|---|---|---|
| <task> | <what is missing; hand only: why> | <date · version · measured> | | |

Add a row whenever a way is measured; never on assumption.

<!-- Optional: a lookup generated from the suite's own sources (tool list, API list) under its own heading,
     between GENERATED:BEGIN / GENERATED:END markers, written by a suite script with --write and held by its
     --check in CI. Say at the top that it is searched, not read. Delete this comment if the suite has none. -->
