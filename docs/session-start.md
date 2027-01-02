# Starting a session: kind, project, areas

The first session after an update to a core that has this leads through the set-up; `setup --off` switches it off for good. Until
then, and for every start that does not go through the launcher, `claude` starts exactly as before.

## What the person sees

`claude` asks two things before it starts: what kind of session (Enter = the first row), then which project (Enter = the general
area). Everything can be typed at once: `2 website`, or behind the command: `claude 2 website`. The session then opens by itself
with its start report (`"opening_prompt"` in the data is what it is sent, translated with the other texts so that the first reply comes in the person's language; `""` = it waits for the person). Two more questions come only when they are needed: an unknown name shows
the related projects first, and a project whose technical session already runs asks whether this one is its helper. `b` goes back
on every screen.

| Role | Works with | Gets its orders from |
|---|---|---|
| Creative | the effect: understands, proposes, objects, accepts the result; builds nothing | the operator |
| Technical | the function: builds, measures, operates | the operator, or the creative session of the same project |
| Helper (technical, any number) | the single orders of one technical session, its main | its main only |

## Setting it up

```
node core/helpers/session-start.cjs setup            # what is missing: the brain's file and the shell's function
node core/helpers/session-start.cjs setup --texts    # prints the texts of the selection; with a file it takes a translation
node core/helpers/session-start.cjs setup --check    # one line per part, changes nothing
node core/helpers/session-start.cjs setup --off      # takes the function out and records it: nobody asks again
```

Nobody has to know the command: until a machine is set up or the brain is switched off, the first prompt of a session makes the
AI explain it, ask for the names of the two kinds where the person's language is not English, and run it. Not in `claude -p`, in
CI or in a helper session.

- `.claude/rules/session-kinds.json` is written when it is missing, with only what is needed (`--label creative="<name>"` names a
  kind); a file that is there is never changed, `--off` and a later `setup` only add and remove its `"off": true`. It belongs to
  the brain: commit it. The function belongs to the machine: run `setup` on each one.
- Where the person's language is not English, the AI then translates the texts of the selection. `setup --texts <file>` refuses a
  text whose `{mark}` got lost and never overwrites one the brain has set by hand.
- The function goes into the profile the shell really reads (zsh, bash, Windows PowerShell and PowerShell 7, Git Bash where a
  `.bashrc` exists), between two marks, with a dated copy of the file beside it. Then a new shell is asked whether it has it.
- A `claude` function or alias of your own stays as it is; `setup` prints the block for you to merge.
  One that your profile loads only where a real terminal is attached (`[[ -t 0 ]] && . file`) is not seen: `setup` asks a
  shell without one. Keep such a line below our block, then yours wins.
  What stands between our two marks counts as ours, also where somebody typed it in by hand: `setup` replaces it.
- `setup --off` takes the block out. A profile that had no last line break keeps the one `setup` added, and a profile that did not
  exist before stays as an empty file.
- After a core update that changes the function the AI is told once to run `setup` again.

What it writes, for zsh and bash:

```bash
# >>> brain session-start >>>
# Written by core/helpers/session-start.cjs setup, which also replaces it; setup --off takes it out.
# brains: ["/path/to/brain"]
function claude {
  local launcher=''
  case "$(pwd -P)/" in
    '/path/to/brain/'*) launcher='/path/to/brain/core/helpers/session-start.cjs';;
  esac
  if [[ -f "$launcher" && ( $# -eq 0 || "$1" == "-r" || "$1" == "--resume" || "$1" == [1-9] ) ]] && command -v node >/dev/null; then
    node "$launcher" start - "$@"
  else
    command claude "$@"
  fi
}
# <<< brain session-start <<<
```

For PowerShell (the text is checked, its run on a Windows machine is not yet measured):

```powershell
# >>> brain session-start >>>
# Written by core/helpers/session-start.cjs setup, which also replaces it; setup --off takes it out.
# brains: ["C:\\path\\to\\brain"]
function claude {
  $brain = @('C:\path\to\brain') | Where-Object { "$PWD\".StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
  $launcher = "$brain\core\helpers\session-start.cjs"
  if ($brain -and ($args.Count -eq 0 -or $args[0] -cmatch '^(-r|--resume|[1-9])$') -and (Test-Path -LiteralPath $launcher) -and (Get-Command node -ErrorAction SilentlyContinue)) {
    node $launcher start - @args
  } else {
    $exe = Get-Command claude -CommandType Application | Where-Object Extension -in '.exe', '.cmd' | Select-Object -First 1
    # a function does not pass what is piped into it on by itself
    if ($MyInvocation.ExpectingInput) { $input | & $exe.Source @args } else { & $exe.Source @args }
  }
}
# <<< brain session-start <<<
```

A session started this way always runs in the brain's root, from a subfolder too; in a repo of its own inside the brain (the
core, a worktree) a bare `claude` starts there as without the function.

The selection appears in the terminal. In the desktop app, in an editor or after `claude "a task"` the session asks for its kind
once in the chat; `"ask": false` switches that off.

### Projects, areas, texts

Name in `.claude/rules/session-kinds.json` only what differs from `templates/rules-instance/session-kinds.json` (labels, texts,
words, all screens in your language); do not copy the template. Name projects and areas when a session should load less:

```json
{
  "areas": {
    "browser": {"label": "Browser", "servers": ["playwright"], "skills": ["dataviz"]},
    "stage": {"label": "Stage", "plugins": ["stage-suite@marketplace"], "servers": ["desk"]}
  },
  "projects": {
    "website": {"label": "Website", "words": ["web"], "repos": ["acme-site"], "loads": ["browser"]},
    "tour": {"label": "Tour", "loads": {"creative": [], "technical": ["stage", "browser"]}}
  }
}
```

What a project does not load of the areas is off for that one session; nothing on disk changes. What stands in no area is
always there, and a project without `loads` gets everything. `off` in an area takes one further setting,
`{"disableClaudeAiConnectors": true}`. Anything else there, and the core's own plugin in `plugins`, is left out and named in one
line at the start: this file cannot switch off the core's gates or a permission. A suite's plugin goes with
everything it carries, a guard of its own too. Skills inside a plugin cannot be hidden one by one.

Projects are also every `docs/<name>/` or `docs/projects/<name>/` of a registered ledger and every project confirmed in an earlier start.

## In the status line

The core's status line shows kind and project behind the run mode ("Technical: Website"), as soon as the brain has a
`.claude/rules/session-kinds.json` and the session's kind is known: from the launcher, or from the answer in the chat. Label and
colour (`"color": "r;g;b"`) are data of the kind, a helper session adds the word in `"helper_label"` ("Technical: Website (helper)"); `"statusline": false` switches it off. A brain with a status line of its own
in its project settings sees that one instead.

## Later in the session

A running session cannot load plugins or servers it was started without. It is told what is missing, and runs
`session-start.cjs area <name> --session <id>`: the skill files are readable at once, the tools come with a resume of the same
session. `switch <kind> [project]` works the same way.

## Working together

- **An order for a visible change** goes from the creative to the technical session as the output of
  `node core/scripts/build-order.cjs --quote "<the operator's words>" --changes "..." --stays "..." --added "..." --place "..."`. It prints no
  order when a part is missing, the quote is not the operator's own in that session, or the place of the finished result is no
  whole path.
- **A helper** tells its main session what only the operator can settle. When its closing reply leaves such a point and the main
  session got no message in that turn, it is recorded (`helpers/peer-talk-gate.cjs`) and the main session gets it before its next
  reply; nothing is held. The words that mean "needs the operator" are data: `needs_operator` (`says`, `unless`) in
  `.claude/rules/session-kinds.json`, joined with the English ones of the core. A brain that works in another language adds its
  own there.
- **A main session that closes** hands over: the skill `session-close` names the helper that leads from then on (a free one first,
  then the one started first), and the other helpers follow it.

## The vision

A creative session looks for a line `confirmed: <date>` in `docs/vision.md` (`vision.file`, `vision.confirmed`). Without one it
reads what the brain knows and asks openly; `later: <date>` puts that off. The file is written only after the person's yes and
grows with them.
