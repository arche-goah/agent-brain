# CLAUDE.md - <your-brain-name>

> Heart of the setup, loaded every session. Bootstrapped from agent-brain/templates
> — core rules come from `core/` (submodule), core skills from the
> brain-core plugin. ONLY instance things live HERE: who you are, your projects,
> your rigs, your rule additions.

## Core (comes from agent-brain — changes only as branch + PR, never on the consumed state)

The core rules are loaded here via @-import (Claude Code memory imports —
do NOT delete them, otherwise the rules only sit on disk instead of in context):

@core/rules/alignment.md
@core/rules/thinking-protocol.md
@core/rules/techniques.md
@core/rules/working-rules.md
@core/rules/intelligence.md
- Hooks/helpers: `core/helpers/`. The core hooks are wired by the brain-core plugin (`hooks/hooks.json`,
  since 2.0.4); `.claude/settings.json` carries only the instance's own hooks - a copy there fires twice.
- Contract: `core/CONVENTIONS.md` + `core/core-contract.json`. Core changes go
  as a PR against `agent-brain`, NEVER as a local copy (CONVENTIONS §13). The way:
  a worktree of `core/` under the session scratchpad
  (`git -C core worktree add <scratchpad>/<name> -b <branch> origin/main`); `core/`
  itself stays on the pin (working rule #12 — a branch checked out in the submodule
  changes the hooks of every session on the machine). `file-guard` blocks edits to
  the consumed state (pin/main) mechanically.
- Core update: `bash core/scripts/brain-update.sh` — one command, follows the
  marketplace pin on every layer (plugin cache with provenance check, submodule
  remote, `.gitmodules`, tag). The session start runs it by itself; a show day holds it
  through `.claude/rules/core-update.json` (CONVENTIONS "The sync beat"). NOT
  `git submodule update --remote core`: that tracks `main`, not the released pin —
  and after a core repo move it resolves the OLD repo's main.

## Instance rules (yours — additions to the core, not a replacement)

- `.claude/rules/working-rules-instance.md` — folder mapping, tool paths, language.
- `.claude/rules/intelligence-instance.md` — auto-fire table (pattern → skill).
- `.claude/rules/feedback.md` — the operator's preferences/corrections (BINDING).
- `.claude/rules/mechanism-rules.json` — rules for the mechanism-guard.

## Person & Goal

<!-- Who are you, what is the goal of this brain? 3-5 lines. -->

## Project Structure

> ILLUSTRATION, not a norm. Authoritative are: the folder mapping in
> `.claude/rules/working-rules-instance.md`, the root whitelist in
> `core/rules/working-rules.md`. If either of those changes, the new state applies
> THERE — this tree does not become a second source (same rule as for the
> auto-fire table).

```
<your-brain>/
|-- <root files>   # root whitelist: see core/rules/working-rules.md (no separate list here)
|-- core/          # agent-brain submodule (edits only on a feature branch — file-guard enforces this)
|-- docs/          # your docs (maintenance/ with session-log.md + decision-log.md)
|-- config/        # your configs (ecosystem.json!)
|-- scripts/       # your utility scripts
|-- src/           # your code
`-- .claude/       # rules (instance) / skills (instance skills ONLY) / settings.json
```

## Ecosystem

`config/ecosystem.json` = which state of which suite runs here (repo × commit ×
version × requires_core). Maintenance: `python3 core/scripts/ecosystem-sync.py --write` (Windows: `python` - there `python3` is often the Microsoft Store stub).
Its optional `"owner"` names the GitHub org or account whose open PRs the session start
lists (unset: `core/scripts/eco_owner.py` decides — your marketplace's org if your login
can see it, else your own account).
Before every hand-over/take-over: `core/scripts/handover-gate.sh`.

## Memory

Auto-memory (`~/.claude/projects/<munged-project-path>/memory/`) is loaded every
session. Limits: MEMORY.md max 200 lines / 25 KB.
