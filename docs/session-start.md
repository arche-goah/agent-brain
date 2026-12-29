# Starting a session: kind, project, areas

Opt-in. A brain without `.claude/rules/session-kinds.json` starts exactly as before; so does every start that does not go through
the launcher.

## What the person sees

`claude` asks two things before it starts: what kind of session (Enter = the first row), then which project (Enter = the general
area). Everything can be typed at once: `2 website`. Two more questions come only when they are needed: an unknown name shows
the related projects first, and a project whose technical session already runs asks whether this one is its helper. `b` goes back
on every screen.

| Role | Works with | Gets its orders from |
|---|---|---|
| Creative | the effect: understands, proposes, objects, accepts the result; builds nothing | the operator |
| Technical | the function: builds, measures, operates | the operator, or the creative session of the same project |
| Helper (technical, any number) | the single orders of one technical session, its main | its main only |

## Setting it up

1. Create `.claude/rules/session-kinds.json`. `{"ask": false}` is enough to begin with; the defaults come from
   `templates/rules-instance/session-kinds.json`. Do not copy the template: name only what differs (labels, texts, words).
2. Let the shell send `claude` through the launcher. For zsh and bash, with the brain's own path:

   ```bash
   claude() {
     if [[ "$PWD/" == "$HOME/brain/"* && ( $# -eq 0 || "$1" == "-r" || "$1" == "--resume" ) ]]; then
       node "$HOME/brain/core/helpers/session-start.cjs" start - "$@"
     else
       command claude "$@"
     fi
   }
   ```

   For PowerShell, in the file `$PROFILE` names (not yet run on a Windows machine):

   ```powershell
   function claude {
     $brain = "$HOME\brain"
     $here = "$PWD\".StartsWith("$brain\", [StringComparison]::OrdinalIgnoreCase)
     if ($here -and ($args.Count -eq 0 -or $args[0] -cin '-r', '--resume')) {
       node "$brain\core\helpers\session-start.cjs" start - @args
     } else {
       $exe = Get-Command claude -CommandType Application | Where-Object Extension -in '.exe', '.cmd' | Select-Object -First 1
       # a function does not pass what is piped into it on by itself
       if ($MyInvocation.ExpectingInput) { $input | & $exe.Source @args } else { & $exe.Source @args }
     }
   }
   ```

   A session started this way always runs in the brain's root, from a subfolder too. If other repos or worktrees lie inside
   the brain's folder, leave them out in the condition.

   With either one, set `"resume_command": "claude --resume {name}"`.
3. Name projects and areas when a session should load less:

   ```json
   {
     "ask": false,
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

## The vision

A creative session looks for a line `confirmed: <date>` in `docs/vision.md` (`vision.file`, `vision.confirmed`). Without one it
reads what the brain knows and asks openly; `later: <date>` puts that off. The file is written only after the person's yes and
grows with them.
