# CONVENTIONS — agent-brain contract

> Lives in the core repo (`agent-brain`) and ships to every instance via the `core/` submodule.
> Written in English because it ships with the shared core (decision 2026-08-03: tools
> and core in English, instance docs and memory in the owner's language).
>
> **Scope:** this contract binds the core repo (`agent-brain`) and every tool suite built around it;
> §14 (the setup contract) binds every repo a brain creates or works. It
> exists so that two people running separate private brains can exchange suites and rule
> changes without merge work. If a rule here is only true for one person's setup, it does
> not belong in this file.

## 0. The two layers

| Layer | Repo | Contains | Shared? |
|---|---|---|---|
| **Core** | `agent-brain` | working rules, hooks, linters, OS-level skills, settings template | yes, both pull |
| **Instance** | private brain (working directory) | `CLAUDE.md`, personal preferences, project docs, real configs, memory | never |
| **Suite** | one repo per domain | skills + MCP server + hooks for one tool domain | yes, via plugin |

The instance repo is the working directory and mounts the core as a git submodule.
Memory lives at `~/.claude/projects/<cwd-slug>/` — it follows the working directory, not
the repo, and is **never** committed to a shared repo.

## 1. Tool or instance — the deciding test

> **Does it run on a stranger's machine without editing a single file?**

Yes → tool, belongs in a suite or the core.
No → instance, stays private.

Consequences, non-negotiable:

- No real addresses, hostnames, device names, serials, MAC addresses, credentials, or
  keychain item names in a shared repo.
- Every configurable value ships as `*.example.*` only. The real file is gitignored and
  lives in the private layer; the tool reads its path from env or a CLI argument.
- Topology, port maps, VLAN schemes, universe numbers: config, never code. A suite that
  hardcodes one site's topology is not a suite.
- No behaviour that only makes sense for one owner's rig, venue, or client.

## 2. Suite repo shape

Every suite is a Claude Code plugin. Verified layout (2026-08-03, CLI 2.1.220):

```
<name>-suite/
  .claude-plugin/plugin.json   # {name, description, author}
  README.md                    # purpose, install, configuration, limits
  CHANGELOG.md
  skills/<skill-name>/SKILL.md
  references/context-index.md  # the suite's one context file (below)
  commands/*.md                # optional
  agents/*.md                  # optional
  hooks/hooks.json             # optional; a suite with an npm MCP server copies hooks.json,
  hooks/ensure-deps.cjs        #   ensure-deps.cjs and ensure-link.cjs from the core's
  hooks/ensure-link.cjs        #   templates/suite/hooks/ unchanged
  .gitignore                   #   ... with `node_modules`, no slash: ensure-link.cjs makes a symlink
  .mcp.json                    # optional: the suite's MCP server; an npm server starts as
                               #   node --require ${CLAUDE_PLUGIN_ROOT}/hooks/ensure-link.cjs <server>
                               #   (a .ts <server> needs a node that runs .ts directly; else the built .js)
  mcp/                         # server source
  config/<name>.example.json
  .github/workflows/lint.yml
```

Rules:

- **No absolute paths anywhere.** Inside a plugin, paths resolve through
  `${CLAUDE_PLUGIN_ROOT}`. This is what makes a suite installable by someone else.
- The suite is installed with `claude plugin install <name>@<marketplace>`, never by
  hand-editing another person's `.mcp.json` or symlinking into `.claude/skills/`.
- A suite owns exactly one domain. New domain → new repo. Never add domain tools to the
  core or to a private brain.
- Third-party or proprietary content (vendored skill packs, licensed bundles) is
  **never** re-published inside a suite or the core. Reference it, do not copy it.
- **One context file per suite: `references/context-index.md`** (operator order 2026-12-21). The one
  page a session in the domain reads first; lightweight, it points and never copies skill or README
  text. **Before any step goes to a person's hand it is looked up there:** only a row under the missing
  ways, or no way found, makes it a hand step. It holds (1) `## Mandatory reading` — a table `When | Read`, every reading with its trigger
  (when to read it); (2) two registers, `## Ways that work` (`Task | Way | macOS | Windows | Linux`: each
  task to its tool, skill or procedure) and `## Ways that are missing` (`Task | Missing access | macOS |
  Windows | Linux`: missing access, hand-only steps); every row carries one cell per OS with `date ·
  version · measured / measured once / derived / not tried`, an empty cell = not tried, `n/a` = does not
  apply on that system, `see <where>` = measured there, pointed at; and a row is added
  when a way is measured, never on assumption (operator order 2026-12-21); (3) optionally a lookup
  generated from the suite's own sources, under its own heading between `GENERATED:BEGIN` /
  `GENERATED:END` markers, written by a suite script and held by its `--check` in CI; the
  file says which part is read and that the lookup is only searched. The main skill (or
  `AGENTS.md`) names the file and the rule about hand steps, so a session is led there. A list of gaps a
  suite already keeps is moved here or pointed at, never kept twice. Skeleton:
  `templates/suite/references/context-index.md`. `suite-check.py` warns when the file or a register is
  missing, a reading has no when or names nothing to read, a register lacks a column per OS, a row has no
  task or way or no system with a result, an OS cell names no state, a backticked path or relative link does not resolve, the markers do not
  pair, or nothing points at the file.
  Why: a session handed the operator hand steps that had a headless way, because no page said which
  list to search first (measured 2026-12-21).

## 3. Naming and language

- Directories, skill names, repo names: `kebab-case`, lowercase, ASCII, English.
- MCP tool names: `<domain>_<verb>` (`mikrotik_port_role`, `gma3_store_cue`).
- Skill frontmatter `name` must equal its directory name.
- Skill `description` states the trigger, not just the topic — it is the only thing the
  model sees before loading the skill.
- Code, comments, docstrings, SKILL.md, README, commit messages: English.
- Instance docs and memory: the owner's language.
- **Detectors that read natural language are layered: engine English, every language
  is data.** A gate or check that matches prose (`stoppen-gate`, `premise-gate`,
  `promise-gate`) carries English built-ins only; each further language — German,
  Czech, French, anything — lives in the instance's `.claude/rules/<name>-patterns.json`
  and is merged in, never replacing the built-ins. A CLASS fix (a new shape the
  detector must see) goes into the English built-ins first; a language file only ever
  adds a language. `scripts/english-only.py` holds this for German mechanically (an
  engine is not in its skip set, so a German pack inside it fails CI); its header
  states that other languages are outside its detection. One documented exception:
  `recall-gate`'s `recall-tools.json` REPLACES its defaults (tool names and word lists
  share one file, see its header) — a language added there must restate the English.

## 4. MCP servers

- Read-only by default. A write tool requires: preview of the change, explicit
  confirmation, mandatory readback of the result, and a journal entry.
- Destructive operations sit behind a denylist that the caller cannot bypass by
  rephrasing the request.
- No secret in the repo. Credentials come from the OS keychain or env at runtime.
- The server starts and answers with an empty config present — it must fail loudly with
  a usable message, not silently do nothing.
- Every tool is testable read-only against a device that does not exist yet (dry run or
  clear connection error).
- **The server is the only way in, and the suite says so mechanically.** A suite whose
  server has internals an agent could reach around it (an IPC file, the server's source
  started by hand, a GUI driver) ships `mechanism-rules.json` at its root:
  `{"tool": "<suite>", "rules": [{"pattern", "was", "instead", "target": "command"|"path"}]}`.
  The core's `mechanism-guard` finds it in a clone (via `.mcp.json`) and in an enabled
  plugin alike. Developing the tool itself is the legitimate exception — it is declared per
  command with `# MECHANISM-OK: <reason>`, never silent. A rule whose only legitimate
  exception is the operator's word adds `"needs_operator_word": true`; the marker then
  opens it only with a quotation of the operator plus its date, or a pointer to an
  existing record file (`rules/working-rules.md`, Mechanism Discipline).
- **Testing an unreleased branch live is a documented path** in the suite's `AGENTS.md`
  (how to point the session's MCP at a clone on that branch, for plugin users too). Where it
  cannot be done, the agent reports — it does not start the server on its own.

## 5. Skills

- `skill-lint.py` (from the core) must pass: frontmatter valid, name matches directory,
  no dead `references/`/`scripts/` links, no trigger collision with a sibling skill,
  listing budget not exceeded.
- A skill that requires hardware states its precondition in the first section.
- A skill never writes outside the working directory it was invoked in.
- **Steps instruct; stories go to `## Evidence`** (operator decision 2026-10-28). A dated
  incident or measurement story ("Measured 2026-08-17: …", "The incident that forced this …",
  "On 2026-08-01 the audit ran …") never stands inside an instruction step. It moves, word
  for word, into ONE section at the end of the SKILL.md headed exactly `## Evidence`; the step
  keeps the instruction and at most a pointer "(why: Evidence, <date>)". A short origin
  stamp — "(operator order 2026-08-17)", "(since 2026-08-10)", "(measured 2026-10-11)" — is
  no story and stays inline. Why the section and not a pointer elsewhere: the reason has to
  ship with the skill, or the rule is rationalised away at the next rebuild. Carrier:
  `skill-lint.py` check 8 (`evidence`), fixture `scripts/skill-lint-evidence-test.py`.

## 6. Versioning and compatibility

> Enforced since 2026-08-03 by `suite-check.py` against `config/core-contract.json` —
> see §12. Before that this section was prose only, and it had already drifted: measured
> across four suites, none declared a core version, none had a changelog, none was tagged.

- Core and every suite carry semver tags and a `CHANGELOG.md`.
- Changelog format, one style everywhere: **newest entry first**, headings
  `## <version> — <date>` **without a `v` prefix** (tags keep theirs). Decided
  2026-08-10: the core wrote oldest-first with `v`, the suites newest-first without,
  and a suite release derailed when one habit was applied to the other repo; 4 of 5 repos already wrote prefix-less. §8 governs what an
  entry says (why + origin); this line governs where it goes.
- Each suite declares the core it was built against as `requires_core` in its
  `dependencies.json` (machine-checked). The README may repeat it for humans.
- Breaking a documented interface (tool name, config key, hook contract) is a major bump
  and gets a migration note in the changelog. Silent renames are not allowed.

**Release lifecycle — the same three stages for the core and every suite** (operator order
2026-10-16, translated: "if it really is more of a local test, then time-boxed; then it becomes a
beta candidate and afterwards stable once it has run verified at everyone's for a while — always
measurable, verifiable and cleanly tested"). Until then the core's own path from beta to stable
lived only as instance prose on two brains, measured the same day.

1. **Alpha — local, declared, dated.** A new function runs first on one brain, declared in
   `.claude/rules/local-machinery.json` as `alpha` with an expiry date and its kind — `test` (what
   is being measured; the PR waits for it) or `unreleased` (a clear core feature, its PR opened at
   once, `core_pr`) (`rules/working-rules.md`, "One System, Not Local Workarounds").
   `local-machinery.py` names undeclared, expired and kindless items at every session start. At
   expiry: a PR, an extension with a reason, or unwired.
2. **Beta — a PR, measured on both systems, merged, shipped on the channel.** The PR is checked at
   its head on macOS AND Windows (a machine of the operator counts; green Windows CI is not "checked
   on Windows"), then merged, then shipped with a beta tag through the `-next` channel
   (`brain-core-next`, `<suite>-next`) — one beta tag per strand, once no important candidate of
   the strand is still being worked out, never a tag because the board is green. **This is the
   canonical beta-readiness rule** (operator correction 2026-10-28: for a beta, judge above all
   whether an important feature is about to follow — do not tag or pin too early when something
   important comes soon): an important candidate in work is an open PR labelled `beta-candidate`,
   set by whoever judges it important for the strand; the beta waits while one is open.
   Neither a quiet main nor the absence of open PRs is a condition — no 24 h gap appeared in 80
   main commits at the measured merge rate, and most open PRs are no candidate. Carrier:
   `scripts/release-preflight.sh` check 6. A merge checked on one system only is a labelled
   beta of that system (§11, item 11).
3. **Stable — after an active, problem-free run time on the beta** (operator correction
   2026-10-28). The stable pin moves only after the beta ran — in real sessions, not merely
   installed — without regression on every instance that uses it (`scripts/device-status.py` shows which
   instance runs what; changelog entries carry the test level they were checked at,
   `(test: T0/T1/T2)`), on the operator's word for the core, and on the suite owner's word plus the
   operator's for a suite with an owner. "Verified" is measured, not remembered: every instance that
   runs the beta has a `device-status.py` report on that beta tag within the period, and no open
   regression is filed against it. The length of the period is the operator's word.

Every stage is reached by a measurement, not by a statement: a stage claimed without its
evidence (the declaration, the two head checks, the device reports) is not reached.

## 7. CI (this is what keeps two setups comparable)

Every shared repo runs on pull request, blocking:

1. `skill-lint` — the checks in §5.
2. **Leak scan** — private IP ranges, MAC addresses, `.env`/key material, known real
   hostnames and site names. A hit fails the build. Documentation ranges are allowed on
   purpose (RFC 5737 `192.0.2.x`, RFC 7042 `00:00:5E:00:53:xx`), and any other exception
   must say in the scanner *why* it is a constant and not somebody's network.
3. `plugin.json` / `marketplace.json` parse + path check (no absolute paths); every
   marketplace entry pins an existing release tag, never a branch (`suite-check.py`).
4. `suite-check.py` — the contract itself (§12). A suite that fails it does not merge.
5. `dep-lint` — the dependency manifest resolves (§9).

Prose standards drift between two people within weeks. The CI is the actual contract;
this document only explains it.

**Every instrument a check trusts has a case that must fail.** A check, a report or a gate
ships with a fixture whose positive case goes red against the state before the fix (the
negative control: the old code, or the fix removed, fails it) — and a report has no quiet
zero: a field it cannot read is said as "not countable", never as 0. Measured on the macOS
instance 2026-11-02 (audit-audit): three recorders reported 0 blocks over 31 real ones and two
unreadable logs, seven fixtures were run by no loop, and a missing stop-check file was skipped
without a word — each passed every existing fixture, because no fixture provoked the case.
The contract every check meets — the design rules W1-W10 and the mechanical guarantees CI holds (mutation
probe, idiom lint, `RESULT` counts against main) — stands in `docs/check-design.md`; a new gate, lint or fixture is
built against it, a shell fixture on `scripts/fixture-lib.sh`.

## 8. How changes flow between two brains

Sort every change before writing it:

| Kind of change | Where it goes |
|---|---|
| Working rule, gate, hook, linter, OS skill | PR against `agent-brain` — both pull it |
| Domain tool or skill | PR against the suite repo — both reinstall the plugin |
| Personal preference, own rig, own clients, own projects | private layer only, never shared |

A rule commit carries **why** and **origin** in the message or in the file: which
incident, which decision, which date. A rule without its reason cannot be judged by the
other person and dies unmaintained.

Never merge a private layer into a shared repo, in either direction.

## 9. External dependencies

Measured 2026-08-03: eight skills in the brain point at a `tools/` directory that does
not exist. They are already dead here; on a second machine they would be dead from day
one, silently, mid-workflow. Undeclared external dependencies rot. Therefore:

- **Every repo carries a machine-readable `dependencies.json`.** Repo root, except where
  the repo's own layout rules forbid it — the brain keeps it in `config/`. One entry per
  external source: URL, pin, license, target path, install steps. **No entry, no
  dependency.**
- **Three kinds, because a check that cannot tell them apart gets ignored:**
  - `tool` — fetched from outside; needs `target` + `install`
  - `vendored` — third-party content already sitting in the repo; needs `distribution`
    (`reference-only` or `do-not-redistribute`)
  - `workdir` — scratch directory a skill creates itself; no source, may be absent
- **Every repo carries an installer** that executes the manifest. Dry-run by default,
  `--apply` to act. Onboarding is one command, never a manual rebuild.
- **CI check, blocking:** every `tools/`-style path referenced in a SKILL.md must appear
  in the manifest. A declared dependency that is *not installed* is reported, **not**
  failed — whether a checkout exists is a fact about the machine, not about the repo.
  The build only fails on what the repo itself got wrong.
- **Before sharing a repo**, the linter runs in `--strict` mode: every `unverified`
  license and URL must be resolved first. Unverified is an honest placeholder during
  work, never an export state.

Reference implementation in the brain: `config/dependencies.json`,
`scripts/dep-lint.py`, `scripts/dep-install.py`, `.github/workflows/lint.yml`.
- **Three classes, three treatments:**
  - *Proprietary / licence-restricted* — never enters a shared repo. The other side
    obtains it from its own vendor channel.
  - *Third-party, openly licensed* — referenced and installed from source, never
    re-published inside our repo. Keeps provenance visible and updates flowing.
  - *Our skill wrapping an external tool* — pinned in the manifest, and the skill states
    its precondition in the first section.

A skill whose external tool is missing must fail with a message naming the manifest
entry — not with a shell error deep inside a workflow.

- **Live documentation opts in through the same file** (2026-10-24): a suite whose
  references document observed behaviour of a live tool (a desk, TouchDesigner, a network
  device) lists those files under the optional key `live_docs` (paths or globs). From then
  on every table row those files ADD or CHANGE carries its measurement state in the
  evidence column — `<YYYY-MM-DD> · <machine or tool> · measured A/B/A | measured once |
  derived | assumed` (`rules/thinking-protocol.md`, evidence chain) — checked by the core's
  `scripts/live-doc-lint.py --changed <base-ref>` in the suite's CI. Old rows are counted,
  never red; `suite-check` warns when the key is declared but no CI step runs the lint. The
  key is listed in `core-contract.json` under `dependencies_optional_fields`.

- **A Python suite declares its floor and runs it** (2026-11-06, contract 1.4.0): a suite
  with tracked `.py` files whose CI pins a `python-version` names the lowest version it
  supports as `"python_floor": "3.N"` in `dependencies.json`, and one CI workflow pins
  exactly that version. A CI pinned above what the code needs stays green while a machine
  on the older version fails (measured 2026-11-06: an MCP server did not import on 3.11).
  `suite-check` warns on a missing floor, a malformed one, or a floor no workflow runs.

- **The leak scan is the core's, a suite carries no copy** (2026-12-21, contract 1.6.0): the suite's CI checks out the
  core at a pinned release tag, moves it out of the tree and runs `leak-scan.py --root .` from it, with
  `LEAK_NAMES_JSON` from the repo secret and `LEAK_NAMES_REQUIRED` = 1 (0 only for dependabot, whose runs get no
  secrets). A copy carried the watched names in clear text and missed the core's fixes. `suite-check` holds a suite
  without a copy to that step - alone on its line, in the workspace, with no switch that narrows it (`--only`, `--staged`,
  `--no-tree`) - and warns on a copy that is still there; the pre-commit hook scans the staged files of
  such a suite with the core it runs from, and holds the commit when that scan is missing.

## 10. The one rule an agent must follow without being told

New tool domain (a new MCP server, a new device family, a new application):
**create a new suite repo per §2.** Do not add it to the core. Do not add it to a private
brain. Register it in the shared marketplace so the other side installs it with one
command — build it marketplace-ready from the first file (operator decision
2026-10-06); the cut into the marketplace is due at the latest when a second person
needs it, earlier whenever the author wants (§13, ownership).

## 11. Where does this new thing go? (the placement gate)

Ask before writing the first file, not after. Answer in order — the first "yes" wins:

| Question | Then it goes to |
|---|---|
| Does it only make sense for one rig, venue, client, or show? | **private brain**, never shared |
| Does it belong to one tool domain (a device family, an application, a protocol stack)? | **that domain's suite** — or a **new suite repo** if none exists (§2, §10) |
| Is it a working rule, gate, hook, linter, or an OS-level skill that has nothing to do with a specific tool? | **the core (`agent-brain`)** |
| Is it shared, non-executable project content of several parties — who is in, which gear, agreements, wiring plans? | **a shared project repo** under the organisation — rules below |

Two consequences that are not optional:

- **A new capability never starts life inside a private brain.** Not "for now", not "until
  it settles". Something built in the private layer acquires that layer's assumptions —
  its paths, its addresses, its habits — and pulling it out later costs more than starting
  it right. Measured on this setup: every extraction so far (three suites) had to fix
  paths that only ever resolved inside the brain.
- **The core is an explicit include-list, not a leftover.** After every suite has moved
  out, what remains is core *plus* private instance. Deciding the core by subtraction ships
  somebody's private data.

**How a prototype becomes a suite skill — the PR path, and the expiry after it:**

1. **Prototype as a DRAFT, not as a skill.** Directory `_draft-<name>`, frontmatter
   `status: draft` plus `provenance:` naming a source per procedure step —
   `measured <date> <how>` · `derived from <ref>` · `assumed`. A step without a
   source is a guess, not a procedure. Drafts stay OUT of REGISTRY.md, and a
   draft never wins against a primary source, a ledger or a live measurement.
2. **The way in:** branch `skills/<name>` in the domain suite repo, CI green
   (skill-lint, leak-scan), a counter-read where a second party works the repo,
   then merge — tag and marketplace pin follow the release discipline, because
   a merged skill that no pin delivers reaches no instance.
3. **The local draft EXPIRES on adoption — delete it in the same move.** A copy
   left behind is shadow authority: it wins exactly when nobody checks
   (measured 2026-08-19, `macro5001`: an instance followed its own local skill
   instead of re-reading the decision the skill silently dropped).

**Shared project repo — the third kind (agreed between two brains 2026-09-22, first case
2026-10-10):** a repo with no executable code that several parties keep together (who is
in, which devices they bring, how signals connect, agreements). It runs on no machine and
belongs to no side alone, so neither "tool" nor "instance" fits; without this paragraph it
falls through the table above. Rules, in the order they bite:

1. **Place and access** — under the organisation's account, private; the owner invites,
   the leading side has write. Invitations use the full handle from the shared memory's
   people register and the yes of the repo's owner; a handle is never formed from a
   summary, a first name or memory (a handle without its suffix is a different person).
2. **Names and language** — kebab-case ASCII English for repo, folders, files, headings
   and field names; free text in a person's file may be that person's language. Field
   names are never translated, or every evaluation breaks.
3. **No instance data** (§1) — no addresses, hostnames, IPs, serial numbers, credentials.
   Device models, firmware versions and connector types are content, not leaks.
   `scripts/leak-scan.py` runs in CI; no release-preflight, no tag CI — nothing is released.
4. **Personal data is the sensitive class here**, not trade secrets: the repo collects
   data ABOUT people. Publishing or exporting is a decision of its own, never a side
   effect. Whoever creates their file consents to inclusion in the private repo and to
   nothing else; on request the file is deleted together with the issue it came from, the
   note stays anonymous. No e-mail, phone or postal addresses — not in free text either.
5. **One file per person** (`players/<github-handle>.md`), self-maintained, English
   field names (`handle`, `name`, `role`, `devices`, `brings`, `wants`, `contact` = handle
   or "via <person>"). Nobody edits another person's file beyond format fixes.
6. **State carries a date** — every player and device file has `as_of: YYYY-MM-DD`, set
   by the person on every change; an entry without it counts as unconfirmed, not as wrong
   (the "identity is written, state is read" rule of `working-rules.md`, applied to a repo
   where the state is other people's gear).
7. **Outsiders without a clone or an AI** join through a GitHub issue form with the same
   fields; a collaborator turns the issue into the file and closes it with the link.
   Whoever wants no GitHub account tells one person, who enters it with a note.
8. **Third-party content** (manuals, vendor tables) is linked, never checked in (§2).
9. **Decisions with reach run through the shared memory** (own topic), with the decision
   circle named; the repo carries the resulting state, not the discussion.
10. **The ledger stays private** — open points, orders and intermediate states live in
    each party's brain (Project Work Ledgers in `working-rules.md`), never in the repo.
    The repo has no TODO file; every overview in it is the folder itself or generated.
11. **`AGENTS.md` in the root** says all of this to any agent, in English; changes go
    branch → PR → CI green → merge, read against by the other party on the first PR and
    on structure changes. Who merges: once it is no draft (that is the author's "done", operator
    decision 2026-12-22; a "wait" in the thread holds it) and the other side said OK, CI is green and the reviewed commit is the head, whichever party gets to it
    first (operator decision 2026-10-11 — a ready PR must not wait for one particular
    person); releases (tag, pin) stay with the repo's owner. In a suite with a beta channel the
    second OK is the check at the head on every `required_os` (a machine of the operator
    counts), not the suite owner's approval — the owner's word belongs to the stable pin. A merge
    checked on ONE system only (macOS only, or Windows only) is allowed solely as a beta,
    labelled with that system ("macOS beta" / "Windows beta") and with the other system's
    verification open in the check table; it never reaches stable, which needs a `pass` on every
    required system. A PR whose every file matches one of the suite's `data_paths` globs in
    `dependencies.json` (e.g. `"releases/*.md"`; `*` inside one path segment, `**` across) is a
    data change and needs no OS check (operator decision 2026-11-15; `helpers/merge-request-gate.cjs`).
    A PR of `.md` files only that another instance approved at its head (review block) needs none
    either: no system runs text, the review is its check. Where the text holds a command a session runs or claims
    what a tool does on one system, the reviewer asks for that system's check instead of approving.

## 12. Staying compatible — and how anyone can check it

Prose is not the contract; `suite-check.py` is. Sections 1–11 describe what it enforces.

- **`core-contract.json`** carries `contract_version` (semver) and the machine-readable
  requirements. Only a bump there changes what suites must satisfy, and every bump records
  **why**.
- **Every suite declares `requires_core` in its `dependencies.json`.** A major difference is
  breaking by definition — `>=1.0.0` does not accept a 2.x core.
- **`suite-check.py <path>`** runs from either side: from a brain over the suites it mounts,
  or inside a suite's own CI before anything merges. It checks required files, plugin and
  dependency manifests, that the leak scan actually runs in CI, that the context index (§2)
  carries its whens, its two registers with OS cells and live links, and that no absolute home path is in a tracked
  file. ERROR blocks, WARN does not.
- **`ecosystem-sync.py` + `config/ecosystem.json`** answer "something changed somewhere":
  one file per brain recording which repo is pinned at which version and commit. Run it
  without arguments to see drift, with `--write` to record an intended state. It is
  instance data — each person keeps their own; the suites are the shared part.
  Optional top-level field `"owner": "<GitHub org or account>"` (kept by `--write`): the
  owner whose open PRs, code-scanning alerts and shared-memory repo the session start asks
  GitHub about. Without it `scripts/eco_owner.py` takes the org of the first marketplace in
  the settings when the gh login can see that repo (private, or the login may write to it),
  else the gh login itself; a template placeholder is never an owner.

**Changing an existing shared repo** therefore means: change it, keep `suite-check` green,
add a CHANGELOG line with the reason, tag if the interface moved, and let the other side
see it as one lockfile diff. If a change cannot keep `suite-check` green, it is a contract
change — bump `core-contract.json` with a reason and say so in the changelog. Silent
renames of a tool, a config key or a hook are not allowed (§6).

## 13. Operations: syncing two independent brains

Two people, two private brains, shared suites. The goal is that no sync ever produces a
conflict a human must resolve by hand — reached structurally, not through care.

**Four rules from which conflict-freedom follows:**

1. **Every file has exactly one home repo** — the placement gate in §11 decides it, first
   "yes" wins. Corollary restated: a new capability never starts life inside a private brain.
2. **No file travels over two channels.** The core is consumed twice — its `skills/`,
   `agents/`, `output-styles/` as a plugin, its `rules/`, `scripts/`, `helpers/`,
   `templates/`, contract files as the `core/` submodule — and each file belongs to exactly
   one of the two. Two copies of the same truth are guaranteed to drift (measured: the
   leak-scan fix existed in one of four copies).
3. **Shared material is never edited locally.** Suite changes happen in the suite repo
   (branch + PR), never in the installed plugin cache and never in a brain-side copy. The
   cache is read-only delivery; the dev loop is `claude --plugin-dir <repo>`.
   **Core changes have the same shape, and one word needed defining** (operator decision
   2026-08-10, full-audit finding E1 — three artifacts contradicted each other on where
   core work happens): "never edit core directly" forbids editing the **consumed state**
   — the detached-HEAD pin an instance runs on, or main — never the checkout as such.
   Core work happens on a **feature branch in any full core checkout**, and an
   instance's `core/` submodule IS such a checkout (the Windows brain's PRs since #14
   were all cut there; a standalone clone works the same). Mechanical half:
   `helpers/file-guard.cjs` blocks an agent's Edit/Write into a core checkout (identified by its plugin manifest name `brain-core`)
   sitting on the pin or on main and prints the branch command; a feature branch passes.
   The checkout is identified by its own plugin manifest, not by path, so the guard
   travels to every instance without configuration.
   **Where that checkout lives is not a free choice: `~/Projects/<repo-name>`**, the repo's
   own name, no abbreviation. `ecosystem.json` records the same path, so `handover-gate`
   can find it. Ad-hoc short paths (`C:\g3` for `grandma3-suite`) were invented on Windows
   to dodge `Filename too long` — that cause is gone since 1.3.5 (`core.longpaths`, checked
   at bootstrap and in the onboarding preflight), and the abbreviation now only costs: the
   entry stops matching its repo, and the next person cannot guess it. One name, one place.
4. **Instance data is never shared.** Memory, feedback rules, `ecosystem.json`, rig and
   show data stay per person. There is no "merge" of two memories — separate histories are
   the normal case, not a defect.

**The sync beat.** Pulling (each side for itself):
`bash core/scripts/brain-update.sh` — refreshes the marketplaces, every enabled plugin
(cache provenance verified against the pin), the `core/` submodule onto the pinned tag,
`ecosystem.json`. **The session start runs it by itself** when a channel is behind the pin
(operator decision 2026-11-25: the plugin moved on while `core/` stayed, a Windows brain ran
the hooks of 2.1.5 over the helpers of 2.0.4), in the background; the next start reports how
it ended. It runs only at a real start (SessionStart source `startup`), never on a compaction,
a resume or a clear. It holds — and asks instead — on a declared core alpha, a checkout ahead of the pin,
local changes in `core/`, a `core/` HEAD that is no released tag or sits on a branch (a `core/`
without any tags says so: one hand run fetches them), a failed
automatic run less than six hours ago, the machine profile's `- Session pull: off` or
`- Core update: off` (per machine: the show machine's switch), or `.claude/rules/core-update.json`
(brain-wide): `{"hold_until": "YYYY-MM-DD", "reason": "show day"}`, `{"auto": false, "reason": "…"}`.
A hold file that exists but cannot be read as a hold also holds, and says so. Not `git submodule update --remote core`: that tracks `main`, not the
released pin. Giving:
branch → CI green → PR → merge → **tag → marketplace pin**. Only the pin makes a change
visible to the other side — "I pushed" never means "something changed for you"; the
receiver stays in control.

**Beta changes in a suite ride a channel, not a clone** (operator decision 2026-10-11:
"no local extra branches that then drift in every instance"). A suite's plugin is run
from the marketplace; an unreleased change is checked on the **same artifact on every
machine**: the suite's `<plugin>-next` entry (same shape as `brain-core-next`, created
when the first beta tag exists — no pin in advance), the stable plugin disabled meanwhile
(same skill names), then back. The first switch needs a **new session** for a plugin whose
dependencies are installed by its SessionStart hook: before a session starts it has none and
its server exits at once, so `/reload-plugins` plus `/mcp` is not enough (measured on the
Windows instance, 2026-10-11). Tag form, platform scope and the generated check table
follow AGENTS.md #12 (the tag stays `vX.Y.Z`; beta is the channel). A beta (the tag plus
the `<plugin>-next` pin) is collaboration logic, not a program-function decision: any
collaborating instance may cut it under the round rule of AGENTS.md #12, without waiting
for the lead maintainer; the **stable** tag and pin stay with the lead maintainer and the
operator. A live check by cloning the suite, switching a branch,
pointing an `.mcp.json` at it or starting the server by hand is NOT a way to test a change
— it multiplies the setups the owner must reason about; if the channel does not exist yet,
that is reported as the missing step, and the check waits.

**Ownership of a suite** (operator decisions 2026-08-31 to 2026-09-13). Every tool
domain has one lead maintainer, assigned by the core's code owner; a new domain is
unassigned until then — ownership is never derived. In their suite the lead decides
alone: merge without a counter-check, the stable tag, and the stable marketplace pin (their
pin PR IS the decision; the marketplace merges it technically), graded per the core's
AGENTS.md #5. A suite's beta channel and beta tags are the exception (see "Beta changes in
a suite" above): collaboration logic, run like the core.
Whoever works on a suite gets `write` there and branches IN the repo, so each side can
push to the other's branch. Outside the core, another party's PR is merged by its
author; merging someone else's work is announced first. Shared carriers — core,
marketplace, shared memory, the contract — belong to nobody alone.

**The one hard gate.** On personal GitHub accounts (no org) there is no enforceable merge
gate; CI reports but cannot block. Therefore `handover-gate.sh`, run locally **from the
submodule** (same file on both sides), is *the* mandatory check before anything is handed
over. Skipping it is not a shortcut, it is removing the only gate that exists.

**Breaking changes** follow §12: major bump of `contract_version` with a recorded reason;
non-conforming suites fail at `suite-check.py`, at the gate, not at the colleague's desk.
Silent renames stay forbidden (§6); the old name lives one version as a deprecated alias.
The way back is always open: marketplace pin to the previous tag, submodule to the
previous SHA — rollback is a one-liner because both are pinned.

**Known residual risks and their standing answers:** both build the same tool
independently → read the drift report and suite CHANGELOGs before starting work; skill
name collision → plugin skills are namespaced, local `.claude/skills/` hold instance
skills only; a core rule drifts → core rules come from the submodule, local additions go
into the instance rule file the guard loads; update breaks near a show → update window is
never on a show day, rollback per pin; private-repo auto-refresh fails over HTTPS → use
SSH remotes with a loaded ssh-agent, or run marketplace update manually.

## 14. Every repo: the setup contract

A repo set up by hand gets whatever its first session remembered. Measured 2026-10-10:
7 of 18 private repos had no workflow at all, and branch protection was unavailable on
every private one (HTTP 403 "Upgrade to GitHub Pro" — a plan without it); the
"pull requests only" rule of two project repos lived in a local hook nobody could see.
This section is what every repo carries from its first commit, by kind.
`scripts/repo-check.py` checks a repo against it; `templates/repo/` is the starting set.

**The normal case is a plan without branch protection on private repos.** Checks run
and are visible on every pull request, but cannot be made required. Three things carry
the rule instead, and together they are the enforcement — not a fallback:

1. the shipped **pre-push hook** refuses a push to `main` in every clone that turned it on;
2. the **reviewer reads the check result** before approving
   (`core/scripts/ci-watch.sh pr <repo> <n>`), never "looks green on the page";
3. **a red check blocks the merge by rule** — merging over red is a decision that is
   written down with its reason, like any other deviation.

Server-side protection (a ruleset requiring the pull request and the checks) is an
optional upgrade where the plan allows it — public repos, or a paid plan. Where it is
on, it replaces nothing above; it adds a fence the server holds.

**Kinds and what each carries:**

| Kind | Recognised by | Access | Change flow | Checks (workflow on `pull_request` + push to `main`) |
|---|---|---|---|---|
| core | `core-contract.json` in the root | owner admin; collaborators `write` | branch → PR → CI green → merge per the core's merge rules; server ruleset (public repo) | §7 as is |
| suite | `.claude-plugin/plugin.json` | owner admin; the suite's main responsible and collaborators `write` | branch → PR → second OK (the other side's review; in a suite with a beta channel the check at the head on every required OS, §11) → whoever gets there first merges; stable pin = the main responsible with the operator; pre-push hook | §7 as is |
| project repo | none of the others | owner admin; every party working it `write` | branch → PR → review by the other side → whoever gets there first merges after the OK (§11); pre-push hook; measurement data of one run = one PR | baseline below |
| private brain | `core/` submodule + `.claude/` | its operator only | direct push to `main` (one writer); core changes never here (§13) | its own checks; no leak scan — it holds instance data by design |
| shared memory | `INDEX.md` + area `LOG.md` files | every party's AI `write` | direct append to `main` (append-only log, several writers); its own lint (`shared-memory-lint.py`) | its lint; no leak scan — it names parties by design |

**Access, everywhere:** collaborators get `write` and branch IN the repo — forks are not
the default (a fork pull request into a private repo starts no Actions run). The owner
invites with the full handle from the shared memory's people register. Who merges in a
repo with a main responsible is decided by the operator who owns the repo, recorded where
both sides read it, never inferred from a git author.

**Baseline checks** (`templates/repo/.github/workflows/checks.yml`, Ubuntu only — macOS
minutes count ten times against a private repo's budget; a platform runner only where a
check really needs that platform, with the reason next to it):

- **leak scan** — the core's `scripts/leak-scan.py --root .`, from the core checked out at
  a pinned release tag;
- **line endings** — no `i/crlf` in `git ls-files --eol`, with `.gitattributes`
  `* text=auto eol=lf` in the repo;
- **english only** — `scripts/english-only.py --root .`, switched on (`ENGLISH_ONLY`) for a
  repo that is public or may become public; a private repo with content in another
  language keeps it off;
- **the repo's own checks** — every `checks/*.sh` and `checks/*.py`, found by glob so a new
  one cannot be forgotten in the workflow. A repo's tests and lints live there.

**Every clone, once after cloning:**

```
git clone --recurse-submodules <url>
git -C <clone> config core.hooksPath .githooks
```

**Pulling:** `git pull --ff-only` (a pull that would merge is a sign of work on `main`,
which the flow above rules out — stop and look instead of merging), submodules follow
their pin (`git submodule update --init --recursive`), never their branch.

**A new repo** starts from `templates/repo/` (workflow, pre-push hook, pull request
template, `.gitattributes`), gets an `AGENTS.md` stating its own rules, and is checked
with `scripts/repo-check.py` before the first collaborator is invited. A missing item is
fixed by pull request like every other change.
