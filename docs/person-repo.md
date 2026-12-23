# The private repo of a person

One place for everything that describes the operator as a person: who they are, their vision, how they want to be worked
with, their preferences. It is a private repo in their own account. Every brain and every device of that person reads it, so
a new instance knows them from its first start. Device state, project ledgers, logs and secrets do not belong there.

Why: an operator with three brains had this text three times, in three states, and one brain without a word of the vision
(measured 2026-12-22). What is kept in several places drifts.

## How it loads

`helpers/person-text.cjs` runs at every start. It copies `<repo>/person/*.md` to `.claude/rules/person/`, where Claude Code
loads it like every project rule. The copies are generated and ignored by git; edits go into the private repo. The data is
`.claude/rules/person-text.json`: `{"source": "~/path/to/<private-repo>/person", "clone": "git clone <url> <dir>"}`. To keep the clone up to date, list it under `extra` in
`config/session-pull.json`.

```
<private-repo>/
  README.md            first line: <!-- person-repo -->
  person/profile.md    who the person is, vision, how to talk with them
  person/preferences.md   rules of work that hold on every device
  devices/<id>.md      what is true on one device only (not copied)
```

## Setting it up in an existing brain

The operator's AI does this once, on the operator's yes. Creating a repo in somebody's account is their decision.

1. **Look first, read only.** Private repos of the account (the marker line, else a name with `brain`, `internal`, `private`,
   `personal`: README and file list only) · a second brain of the same person · `parties.json` of the shared memory for more
   devices · sections about person, goal or vision in `CLAUDE.md`, `feedback.md` and the memory · `~/.claude/CLAUDE.md`.
2. **Ask one question, and explain it.** What was found, what the repo is for, that only their account can read it, and the
   recommendation: take what exists rather than a new repo. A no is written as `{"declined": "<date>"}` and not asked
   again, unless another device joins.
3. **Compare before anything moves.** Same statement: take it once. In one place only: take it, with origin and date. A
   contradiction: show both versions, the person chooses; the newer one never wins silently. True on one device only:
   `devices/<id>.md`.
4. **Move in steps,** each one commit that can be taken back. Where somebody still reads the old place, leave a pointer.
5. **Check, then tidy up.** A list "old place, new place" is complete, and a fresh start knows the person. The old repo is
   not deleted; archiving it is a question of its own.

Special cases: the repo is public or somebody else has access: nothing personal goes in, say so first. The name is taken by
a repo without the marker line: write nothing into it, show what it holds and ask.
