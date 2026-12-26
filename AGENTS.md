# AGENTS.md — agent-brain

Rules for any agent working in this repository. They exist because this repo is
consumed by more than one person's setup — a sloppy commit here breaks someone else's
session start.

1. **Tool, not instance.** Nothing personal enters this repo: no names, private IPs,
   MACs, home paths, show/venue/rig identifiers. `scripts/leak-scan.py` must print
   `0 findings` before every commit. If a rule needs an example, write it generically
   ("the operator", documentation IPs).
2. **No file travels twice.** A file lives in the plugin channel (`skills/`,
   `output-styles/`) OR the submodule channel (everything else) — never both, never
   additionally copied into a consuming brain.
3. **Paths are derived, never hardcoded.** Helpers use `$CLAUDE_PROJECT_DIR`/cwd;
   scripts resolve CORE (their own checkout) and INSTANCE (cwd or `BRAIN_DIR`)
   separately. A path that only resolves on one machine is a defect.
4. **Renames are breaking.** A helper name, script name, config key or hook wiring is
   interface: renaming needs a major bump of `contract_version` in
   `core-contract.json` (with a WHY in its history) and one version of alias/deprecation.
5. **Versions are explicit — and graded by CONTENT, not by habit** (operator order
   2026-08-13: nine minor bumps in four days drifted toward a 2.0 that would mean
   nothing). Every PR writes its CHANGELOG entry as its own file `changelog.d/<slug>.md`,
   never into `CHANGELOG.md` (a shared `## Unreleased` collided at every second parallel
   PR; `changelog.d/README.md`). Every release: bump `version` in
   `.claude-plugin/plugin.json`, run `python3 scripts/changelog-assemble.py X.Y.Z` (moves
   the fragments under `## X.Y.Z — <date>`), tag `vX.Y.Z`. The marketplace pins tags, never `main` — an
   untagged change reaches nobody. Grading (operator order 2026-08-14, tightening
   the 2026-08-13 wording): **patch (third digit) is the DEFAULT** — fixes, docs,
   rule wording, CI plumbing, AND new capabilities that have not yet PROVEN
   themselves in real runs. Felt size is not a criterion: the stabilization phase
   after a release keeps producing "one more thing that wasn't final", and every
   one of those is a patch. **minor** (second digit) = a deliberate re-release
   with clear notes once a feature set is ROBUSTLY PROVEN (ran in production
   sessions, not merely built and merged); **major** (first digit) = only a big,
   solid, THOROUGHLY TESTED mega step (breaking changes always land here, but
   size and proof are the bar, not breakage alone). A batch takes the highest
   grade inside it — which, under the patch default, is normally still a patch.
   `x.10+` and `x.y.10+` are normal — never round to a milestone number for
   aesthetics; 2.0.0 is earned by the step, not by the counter.
   **Mechanically carried:** run `bash scripts/release-preflight.sh vX.Y.Z` BEFORE
   tagging — it enforces manifest==tag, a CHANGELOG section, no fragment left behind, no pre-existing tag
   (the race guard: an existing tag or open release PR means the release happened
   elsewhere — comment there, never re-cut), and HEAD==origin/main; check 10 replays the
   readers on a REAL brain against the previous tag (`RELEASE_REPLAY_BRAIN=<brain root>`,
   `scripts/real-data-replay.py`) — fixtures alone let fixes ship that did not hold; check 11 demands
   that every own open PR, unshipped branch and active shared ledger entry stands in the release scope or
   is excluded with a reason (`RELEASE_SCOPE_BRAIN=<brain root>`, `scripts/release-scope.py`); the scope opens
   only when the pin is due, with the operator's quoted word naming the release — before that there is none and
   the train collects everything. CI re-checks
   manifest+CHANGELOG on every pushed `v*` tag, so a broken tag turns red on the
   repo page instead of failing silently on the next consumer update (the v1.2.0
   incident: tagged with the manifest still on 1.1.2).
6. **CI must stay meaningful — and within its minutes quota.** `ci.yml` runs
   leak-scan, skill-lint, content-guard, shellcheck and suite-check against this repo
   itself. Never replace a failing check with an echo, and never silence
   content-guard by editing a pattern — an inline `content-guard-ok: <reason>` is the
   visible way, and it is a review event. Actions are pinned by commit SHA (Dependabot
   proposes bumps); the token is read-only; `main` requires a code-owner review and
   green required checks (ruleset), so a fork PR from a collaborator is reviewed here
   before it runs in anyone's brain. Actions minutes are a limited quota: `push`
   triggers are always branch/tag-filtered (an unfiltered `push` plus `pull_request`
   runs every PR branch twice — measured 2026-08-13, that used up a monthly quota
   mid-month and stopped CI in every repo drawing on it), and macOS/Windows runners
   (10x/2x minute multipliers) run only where the check needs that OS.
   `scripts/suite-check.py` enforces the trigger rule for every repo it sweeps. Cut
   branches from FRESH main: push events run the ci.yml of the pushed ref, so a branch
   forked before a trigger fix keeps burning minutes under the old config (measured
   2026-08-13 on a pre-#53 branch) — no lint on main can catch that.
7. **Language: English only** (operator order 2026-08-13 — supersedes the earlier
   "German content stays German" clause). Everything in this repo and anything else
   that may ever go public — rules, skills, helpers, scripts, templates, workflows,
   docs, commit messages, PR text — is written in English. German is reserved for the
   private brain repos (conversation, session/decision logs with verbatim quotes,
   memory). Existing German content is legacy awaiting dedicated translation sweeps:
   do not add to it, do not mix languages within a change; a CI english-only check
   lands together with the completed sweep (earlier it would be permanently red).
   **Scope: this governs ARTIFACTS** (repo content, file names, logs, docs, commits).
   Conversational chat output is NOT an artifact — it follows the operator's
   language with its native orthography: umlauts/accents are fine in chat
   (operator order 2026-08-13). The ASCII transliteration (ae/oe/ue digraphs) is an
   artifact convention and must not leak into conversation.
8. **Assume a second session.** Working copies on a machine are SHARED between
   parallel Claude sessions. Before push/rebase/branch surgery: run
   `scripts/parallel-sessions.sh` (the bootup hook warns automatically). Rules when
   it flags: commit after every block, NEVER force-push a shared remote, hand work
   over via an explicit note (memory/PR comment) instead of leaving state in the
   tree — and version numbers are assigned by ONE session per release, never two.

9. **An instance's `settings.json` is invisible from here — and every one differs**
   (operator finding 2026-08-20). A capability that must run in EVERY brain is not
   delivered by shipping the file. The measured case: `brain-check.sh` shipped with
   v1.3.15, a second instance updated, started a fresh session, and nothing ran —
   because the hook existed in one brain's settings and nowhere else. The author had
   silently assumed other instances look like his own.
   **Three things are needed, and shipping the file is only the first:**
   - the capability itself in `helpers/` or `scripts/`,
   - the wiring in `hooks/hooks.json` — the plugin ships it, so every brain that runs
     the plugin runs the hook on its next start (operator order 2026-10-23; until 2.0.3
     the wiring stood in `templates/settings.json`, which a brain copies ONCE at
     bootstrap, and a new hook reached existing brains only as a CHANGELOG sentence),
   - and the DEMAND: `scripts/hook-coverage.py` diffs `hooks/hooks.json` against the
     brain — a core hook still copied into a brain's `settings.json` fires twice and is
     named as a duplicate; a brain without the plugin is told what to wire — the bootup
     voices it every session, and `brain-update.sh` warns after an update.
   Consequence for a reader as much as for a writer: `hooks/hooks.json` plus the
   `hook-coverage` output is the answer to "what should be wired here" — never another
   instance's file, and never memory of one. `templates/settings.json` keeps the
   permissions and the plugin entry; a brain's own hooks go into its `settings.json`.

10. **A platform divergence is registered before it is fixed** (operator order
   2026-08-31: "keep all mac/win issues in the register and derive error classes, so we
   do not keep getting stuck in new instances and patching everything by hand").
   CI runs on Linux, most of this repo is written on macOS, and the divergences surface
   on Windows — where they are silent, because the failing path produces nothing to look
   at on the platform that can reproduce it. `docs/os-traps.md` is where they live:
   - **at instance 1**, as an INVARIANT plus the search spanning its space, not as an
     anecdote and not after the third occurrence;
   - stating which of the three shapes it is (A: the platform reshapes a string in
     transit · B: the same command name is a different program · C: the gate does not run
     where the defect lives) — and if it fits none, naming the fourth shape there;
   - with a baseline of the sites that are CORRECT, so a NEW site surfaces and is read.
   The searches run in CI and in `portability-smoke.sh`, which is the point: they execute
   on the platform that cannot reproduce the defect. Six entries came out of a single day
   in which four of them were classes that had already been fixed once and came back
   under a different spelling.
   **Then regenerate the signpost:** `scripts/os-traps-export.py --write` produces a
   pointer entry in the shared-memory repo. A tool repo is read when somebody checks it
   out; the shared memory is read by every instance at session start, so a finding that
   only lands here reaches the other instance days late or never. The entry is generated
   and carries no text of its own — adding a line by hand drifts by the next trap.

11. **Merging into `main` meets two walls — one on GitHub, one on the machine** (measured
   2026-09-24, #158). Read both before searching for a third.
   - **GitHub (ruleset `main-protection`):** a merge needs one approving review from a code
     owner, and `.github/CODEOWNERS` names ONE account. A PR opened by any other account:
     the code owner approves (`gh pr review <n> --approve`), then merges. A PR opened BY the
     code-owner account — from any machine or instance that uses it — can never be approved:
     GitHub forbids self-approval, and an approval from a non-owner does not count. For those
     the configured path is the admin bypass, `gh pr merge <n> --squash --admin`, after the
     change works on macOS AND Windows and CI is green. Without `--admin` the refusal reads
     `the base branch policy prohibits the merge` — that is the missing approval, not red CI.
   - **The machine (Claude Code permissions):** the bypass call itself may never leave the
     machine. With no `allow` rule matching `gh pr merge`, the auto-mode classifier decides —
     and it refused `--admin` on one instance while another merged the same way all day,
     because that one's `settings.json` allows `Bash(gh pr *)`. The refusal reads
     `Permission for this action was denied by the Claude Code auto mode classifier`. That
     is an instance permission, granted or withheld by that brain's operator (rule 9: every
     instance's `settings.json` differs) — not a repo defect, so do not debug it here.
   Merge with `--match-head-commit <sha>` of the state you reviewed, so a push that lands
   between review and merge cannot ride along unread.

12. **Who merges, who releases** (operator decisions 2026-08-30 to 2026-10-05).
   - **Contributing:** collaborators get `write` and branch IN this repo — a fork is not
     the default; `main` is protected by the ruleset, not by missing write access. Anyone
     opens PRs against `train/next` (`gh pr create --base train/next`; since 2026-12-09 the fixed
     train branch, `docs/content-review.md`), never against `main` - `main` takes only the release
     PR from `train/next`; the code owner merges after a counter-check. The code
     owner's own PRs go to the collaborators for review — requested, never waited on.
   - **Merge-ready** — a member of `train/next`: by its risk, `docs/content-review.md`, "Merge trains", the one place.
     The release PR into `main`: works on macOS AND Windows (any party's Windows machine counts),
     CI green, read, findings settled. A PR that is no draft counts as reported done; what
     holds it is the draft state or the author's "wait" in the thread. A draft its author put up for "your yes first" is finished with the
     yes: mark it ready, approve and merge in the same turn.
   - **Release:** building, merging and measuring run autonomously; a stable tag, a
     release and the stable marketplace pin are the code owner's decision. Before stable,
     a beta tag on the testing channel (`<plugin>-next`): cut by the maintaining agent
     when the state is round — CHANGELOG matched against `git log <last-tag>..main`,
     preflight and `main` green, nothing half-done, no open PR labelled `beta-candidate`
     (the canonical rule: CONVENTIONS.md §6 item 2; stable: item 3) — and at most ONE beta
     tag per work strand. A fix merged after it waits for the next round cut, bridged by a named
     workaround. A hotfix only for real damage from waiting, and then on the code
     owner's word.
   - **A beta names its platform scope — in the state table, not in the tag** (operator
     decision 2026-10-11, worked out by both instances; corrected after measuring
     `release-preflight.sh`, which demands manifest `version` == tag and a CHANGELOG section
     of that name). The tag stays `vX.Y.Z`: **beta is a channel, not a name** — the
     `<plugin>-next` marketplace entry pins the tag, the stable entry later pins the SAME
     tag, no new tag and no new commit. A scope suffix in the tag would force the manifest
     to carry it too, and promoting to stable on the same commit would then need a different
     commit. So the scope is visible where it can change without code: (1) the check state
     of every tag as one **generated table** that never names a system in its shape: a
     **list of checks** (id + what is checked), and **results — one line per check and
     device**: `check | device | os | software | commit | date | result | note`, where the
     result is `pass`, `fail — <what>` or `n/a — <why>`; the header carries
     `required_os: <system, system>`. The OS is a field every device enters, not a column, so
     a new system or a second device on the same system changes no table. Results live in
     the repo, a script renders them, never hand-kept; the pattern is a check script in the
     repo that appends the lines, and `scripts/check-table.py` reads and renders them.
     Entries are appended, never overwritten, and an open `fail` keeps the check red. The **owner's word has its
     own section** (what the owner judged, in the owner's words) — it is a condition for
     stable, not a checked line; (2) the GitHub release of the tag is marked pre-release and its title and
     text carry the scope ("beta — checked on macOS, Windows unchecked") and the rendered
     table; (3) the `<plugin>-next` entry's description says the same. It applies to every
     beta; a pure T0 beta counts as every required system once the CI runs are green. A tag is
     never re-cut when another system catches up — only the result lines change (a data
     change, its author merges at once). **Stable** = the stable marketplace pin moves to
     the tag once every check has a `pass` on every `required_os`, no `fail` is open and the
     owner's word is recorded; a required system nobody can check keeps its checks without
     a `pass` and blocks stable, unless the code owner records `n/a — <reason>` — no silent
     tick. Stable pin and release stay
     the code owner's decision. Pull requests are collected: merging goes on continuously,
     but a beta is cut per round (one per work strand, above) and a pin follows a release,
     never a tag cut — no tag per PR, no pin per tag.
   - **Test class on every CHANGELOG entry** `(test: T0|T1|T2)`: **T0** needs no test
     phase (docs, comments, fixtures, CI, removal); **T1** a macOS + Windows check
     suffices (runs only when called); **T2** needs runtime (runs by itself in every
     session — hooks — writes to a shared carrier, or touches the update/install chain)
     and is stable-ready once it ran without regression on a collaborator's machine and
     on Windows. A new PR resets a beta tag's clock only when it fixes a regression of
     that tag.
