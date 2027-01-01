# The start report of a session

Every start collects one report about the brain (`helpers/session-bootup.sh`, in the background by default). Who gets what of it:

| Session | Report |
|---|---|
| general, its helpers, started without the launcher, a project nobody has said yes to yet | the whole one, unchanged |
| a project, also its helpers (chosen on the start screens, `docs/session-start.md`) | cut to the project (`helpers/project-start.cjs`) |

If the cut fails for any reason, the whole report is printed.

## What a project session gets

- its open items: ledger entries in `docs/<project>/` or `docs/projects/<project>/`, changes and requests in its repos and topic
  folders; twelve, then a count
- every deadline under seven days, every security warning, every check that broke
- the lines that name the project, and the open questions its own sessions asked
- the files `.claude/rules/live-read.json` asks to read first, when a domain is named like the project or lists it in `topics`
- the reminder to register with the running sessions before the first write

What a project is called is data: id, `label`, `words` and `repos` in `.claude/rules/session-kinds.json`. A name of four letters or
fewer ("web", "tour") counts in running text only as the label exactly as written, because it means something else too often.
A ledger folder whose name differs from the project's goes into `words`.

## What a project session owes

The same reading decides what the checks at the turn end ask of it: its project's ledger entries, the questions its own sessions
asked, and nothing of the findings about the brain itself. An entry of another project counts when the operator released it in this
session in the words the entry quotes. Every other session owes the whole list.

## The session's name

The launcher names a session after kind and project (`technical-website`). A session started without it gets the same name with the
first prompt after its kind is known, once, and only when it has no name of its own.

## Nothing gets lost

- The report says that lines were left out and where the whole one lies: `.claude-state/bootup-bg/<session>.full`.
- Open items of other projects that stood in no session's report for a week come up in one line, the three oldest first; the
  next project session names the next three.
- A brain without a general session for a week is told so: findings about the brain itself are read only there.
