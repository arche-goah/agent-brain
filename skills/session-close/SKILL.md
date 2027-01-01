---
name: session-close
description: Close a session cleanly — persist open work (states to their ledger, lessons to their carrier, facts to memory), write handoff + session log, run the memory export, then give the explicit release "you can shut down". Use when the operator says "session abschliessen", "beende die session", "session beenden", "ich fahre jetzt (dann) alles runter", "kann ich die session beenden?", "wir sind fertig fuer heute", "mach schluss", "shutdown" — or the English equivalents "close the session", "end the session", "I'm shutting everything down now", "can I end the session?", "we're done for today", "wrap it up". NOT on a mere topic change.
---

# Session Close (active shutdown)

The SessionEnd hook is best-effort only (it does not fire on a hard kill). This skill is the
reliable path: the operator triggers it IN the session, everything is persisted deliberately,
then an explicit release follows.

## Procedure (in this order)

0. **End the autonomous mode first** (operator decision 2026-11-03): closing is a change of
   state, not one more autonomous step. A close step that needs the operator's word (a gated
   push, a release) is asked through the question tool, which an autonomous run forbids; with
   the mode still on, those steps were collected as prose and the release could not be given.
   The `memory-sync.cjs prune` of step 2 is NOT one of them: it drops only the snapshot copies
   of memory files this session deleted, merged or renamed, and git keeps them — it runs
   without asking, as step 2 says. The close prompt itself ends the mode when it carries a close word: the core's
   English ones or the instance's `close_patterns` (not `off_patterns`: an off-word opens a question under `mode_confirm`).
   A phrase that fires this skill and matches neither - any other language without instance data, a bare "shutdown" -
   leaves the mode on until the close stamp of step 2 ends it: say in the first close line that the run ends here, and
   put no question before that stamp. **The switch takes no question**
   (operator decision 2026-11-25): a close word is no mode change to confirm - a close stuck in the autonomous mode
   cannot finish. **And the close asks only when a clean close is impossible without it** (same decision): what
   the agent can settle itself (a commit its instance rule allows, a ledger state, a log line, a memory pointer)
   it does and reports; a question is put only for a step that needs the operator's word (a gated push or release,
   an instance with no written commit rule - step 4), one question per such step; a step only their hand can take
   is no question - it is written out as step 5 says.

1. **Secure open work (semantic — no script can do this):**
   - **The instance's own close steps run first (2026-11-23):** the instance rules file
     (`.claude/rules/working-rules-instance.md`) and the instance's feedback rules
     (`.claude/rules/feedback.md` or the instance's equivalent) may each carry steps for the session close - under a heading
     or as a single bullet; every line that names the close ("session close", "close report", or
     the instance language's word for it) counts (Windows reviews of 2026-11-24 and 2026-11-26: an
     instance keeps its close rules as bullets in feedback.md, and a heading test missed them).
     Read both files now, search them for those lines, and run every step they name; a step that is skipped is
     named with its reason in the close report (step 5). Before this bullet, only the
     live-verify path was looked up there (below), so any other step an instance wrote into
     that section had no trigger — measured on a macOS instance the day a per-session audit
     was added to its close section: the line stood in an always-loaded file and nothing in
     this procedure led to it.
   - Unfinished orders and intermediate STATES go into the list that owns them — the
     domain ledger or order list (Project Work Ledgers rule) — not into memory. Memory
     gets the FACTS this session found (observe the auto-memory rules and the MEMORY.md
     index) plus a pointer to where the state lives; a LESSON goes to its carrier (Knowledge Carriers #2)
     (gate, skill step, rule — Knowledge Carriers in `rules/intelligence.md`), memory keeps
     at most the pointer to it. A state written to both
     becomes two hand-kept copies; the next session updates the ledger, and the memory
     keeps asserting the old state at every start. Do not store anything already
     finished a second time.
   - **Research leaves a carrier (2026-08-21):** if this session read a live system in
     bulk (reference showfile, device readouts, exports, doc sweeps), the FINDINGS get a
     file before the close — memory file (instance), ledger entry, suite reference
     (anything that holds on a foreign rig), or shared-memory. A summary line in the
     session log is an index, not a carrier; the next session would have to read live
     again. `core/helpers/recall-gate.cjs` asks this mechanically when wired; the
     answer "nothing reusable" is allowed, silence is not. Recalling it is the NEXT
     session's step, not this close's: before its next live read it runs
     `core/scripts/transcript-recall.py <keyword>` with the instance's Python interpreter.
     If the close leaves such a read pending, the session-log entry names the keyword.
   - If anything came up in `docs/maintenance/brain-scan-auftraege.md` or project order
     lists: update the entries.
   - **LOOSE COMMITMENTS — none leaves the session (2026-10-09):** run
     `python3 core/scripts/commitments.py --session <this session id>` (interpreter per
     instance rule). Every line `loose commitment: …` is a promise about future behaviour
     made only in chat. Per line, the same three exits as the step below (working rule #10:
     rule text does not carry a promise): build the mechanism that enforces it (a gate, gate
     data, a mechanism-rules row, a CI step; a new gate goes in as a declared alpha with an
     expiry, a follow-up in the sense of working rule #11) and name it; or file it as
     `PENDING` in the instance's ledger with its builder and date; or say in the close report
     that it is dropped and why. Prose alone (an instance rule line, a feedback entry) only
     with the operator's quoted word. The close is complete when the summary says `loose=0`
     or every remaining line has one of these exits. The brain-scan (effect-check E6) catches what a
     session without a clean close left behind.
   - **LESSONS THAT DO NOT BIND — none leaves the session (2026-10-25, sharpened 2026-10-26):** run
     `python3 core/scripts/carrier-audit.py --since <today>` (interpreter per instance rule; protocol
     path and key words from `.claude/rules/lesson-carriers.json`). Every line that is not `GATE`
     or `PENDING` is an operator correction written today that nothing enforces. Per line: build the
     mechanism (a gate, gate data, a mechanism-rules row, a CI step) and name it on the entry's
     carrier line — prose is accepted only with the operator's quoted word (`operator-ok: "<quote>"`).
     The pre-commit hook already refuses a new entry that does not bind; this step catches what was
     written but not yet committed. SUPERSEDED (operator 2026-10-26: "a rule entered in the feedback
     amounts to an empty promise in the long run"): the 2026-10-25 wording "`Prose, because …` is a
     decision, not a gap" and "the carrier question needs thought, not a block".
   - **REACH — what this session changed with reach beyond this brain reached the shared
     memory (2026-10-25):** run `python3 core/scripts/shared-reach-check.py --since <today>`
     (interpreter per instance rule; shared repo, domain roots, exclude list and the pointer
     marker words from `.claude/rules/shared-reach.json`, defaults built in). Three kinds of
     line: `FAIL shared-reach: <private> points to <shared> — …` (the canonical file is missing
     or older than the private change: update and push it, or say why the private change is
     lab-only); `FAIL shared-reach: ledger … is reach: shared but no shared file names it`
     (write the export now, by the instance's shared-memory path); and `<private> changed
     privately, no shared counterpart — lab or essence?` (one line each in the close report:
     "lab" / "stays private because …" / "moved to <shared file>"). The close is complete when
     no FAIL line stands and every unpointed line has its answer. Why: domain knowledge with
     reach (decisions, schemes, operating rules, state of the art) lives ONCE, canonically in
     the shared memory, the private brain keeps lab state and pointers (operator order
     2026-10-25 on the macOS instance: "the whole essence of the decisions and the state of the
     art should be available to the colleagues … checked as part of the session close, all
     domains"); the CROSS-INSTANCE GATE below asks the same question in prose and had no
     carrier since 2026-08-17.
   - **STANDING PROMISES — say per line whether the condition still holds (2026-09-12):**
     If `.claude-state/promises.jsonl` exists, read it and go through the promises made
     in this session. Each row carries the promise and what bound it. For every one:
     the condition still holds (it stays), or it has lapsed (it is over, and it says so
     in the close report). A promise whose condition is gone does not quietly become a
     standing rule, and it never outranks a step of this procedure (why: Evidence, 2026-09-11).
     No file, or nothing open: one sentence, move on. `core/helpers/promise-gate.cjs`
     writes the rows when wired; its absence does not excuse the question.
   - **MANDATORY GATE for live states (rig/desk/show) — tightened 2026-08-02 (operator order):**
     If the session CHANGED a live system, its state is **measured**, not copied from
     one's own docs. **WHICH verify path that is, is instance knowledge** and lives in
     the instance rules file (`.claude/rules/working-rules-instance.md`) — device, desk
     and tool names belong there, never in this shared artifact
     (CONVENTIONS.md §1: "No behaviour that only makes sense for one owner's rig").
     The result (green, or findings) goes into the close report AND the session log. A
     read-only check is NOT a "new live action" — the ban below targets rebuilds,
     not measuring. **If no verify path exists for the touched system, that is a
     REPORTING EVENT** (mechanism discipline) — no improvised substitute path, no
     silent omission (why: Evidence, 2026-08-01). In the close report and the session log it
     stands as one line of its own: `open end: <system> changed, no verify path — the operator
     checks it by hand`, so the release "you can shut down" never covers an unmeasured system.
   - **CROSS-INSTANCE GATE — if this setup shares memory with other instances or people
     (operator order 2026-08-17):** ask, per finding of this session, whether its REACH
     goes past this machine — a measurement someone else's work depends on, a correction
     that retires something the shared record still claims, a decision another instance
     must follow. If yes, it belongs in the shared record BEFORE the session ends, and
     the entry gets pushed, not left staged. Where that record lives and what the entry
     format is, is instance knowledge (instance rules file) — this artifact only demands
     that the question is asked.
     **The trap this closes:** a PR thread, a chat answer and a merged commit all FEEL
     like the finding is recorded. They are the volatile forms; the collaborator on the
     other machine reads none of them at session start (why: Evidence, 2026-08-17).
     **"If needed" is a filter, not an excuse to skip:** most sessions have nothing with
     that reach, and then this step is one sentence in the close report. A session that
     changed a SHARED tool, corrected a SHARED claim, or answered another instance's
     question almost always has something.
   - After this: no further live CHANGES (measuring stays allowed). One exception, because
     the working rules call the missing save the defect: an operated artifact whose rebuild
     this session started gets its dated after-copy now, even if the rebuild was interrupted
     — saving a copy is the last allowed write; finishing the rebuild is not. The copy is
     read back after it is written (its name, size and timestamp): the measurement of the
     live gate above vouches for the live state, not for a file written after it. A
     versioned save-as is a copy under any save gate the instance carries; overwriting the
     operated file needs the instance's word. A resource another session or instance owns
     in this period is not written at all — the missing copy is then a reporting event plus
     a "spec not met" ledger entry, never a write into someone else's ownership window.
2. **Mechanical close — BEFORE the commit in step 4, never after it.** Run from the brain
   root, in this order, one command per call: the forms below are repo-relative so they match
   the template's allow patterns (`Bash(bash core/helpers/*)`, `Bash(node core/helpers/*)`,
   `Bash(python3 core/scripts/*)`); a `"$CLAUDE_PROJECT_DIR"/core/...` form matched none of
   them and turned every close into permission prompts while the operator was leaving
   (coherence scan of a Windows instance, 2026-10-12). The two writers come FIRST and the
   scan LAST: `device-status.py` commits and pushes into the shared-memory repo and only
   WARNs when the push fails — run after `session-closing.sh`, its unpushed commit was never
   seen by the FAIL scan that step 4 relies on.
   - **Only if this session deleted, merged or renamed a memory file - first, before the export:**
     ```bash
     node core/helpers/memory-sync.cjs prune
     ```
     Export (also the SessionEnd/PreCompact hook) prunes only what this machine's base proves was
     deleted HERE; anything it holds (`snapshot-only kept` in its summary) stays, and the next
     session's import would bring the memory back. (why: Evidence, 2026-12-05)
   ```bash
   node core/helpers/memory-sync.cjs export
   ```
   ```bash
   python3 core/scripts/device-status.py report
   ```
   (interpreter per instance rule) Records which core, plugin channel and suites this device runs into the shared memory
   (`devices/<device>.json`; written only when something changed). The other devices read it
   with `device-status.py [--person <p>|--device <id>|--os <os>]`.
   ```bash
   bash core/helpers/session-closing.sh --pre-commit --session "${CLAUDE_SESSION_ID}"
   ```
   `--pre-commit` writes the session-log line without post-commit state (the close commit
   carries it) and leaves an untracked stamp, so the SessionEnd hook does not write it again.
   A `HAND OVER: <name> …` line in its output: this session had running helpers and one of them leads
   from now on. Do what the line says before the release; the other helpers already follow the new one.
   It also moves the `hook-end` lines that earlier sessions without a close left waiting in
   `.claude-state/session-log-pending.md` into the log, in front of this close's line - extra
   log lines in the close diff are those, and they belong to this commit.
   With `docs/maintenance/invariants.md` present it reads the register's drift and absorbs it
   (`invariant-check.py --write`): the drift lines it prints are the reading, the rewritten
   register belongs to this commit, and the close line names the count.
   The same stamp lets this turn end past `watch-gate` and `question-gate` — but only for the
   items step 3's entry lists as `open end:` lines (step 4); an unlisted item still blocks.
   Unset `SESSION_LOG_FOLD_MAX_BYTES` with a log above 100 000 bytes prints a `WARN
   session-log fold:` line naming the size — still no fold; set the variable.
   **It also bounds the log:** when the instance sets `SESSION_LOG_FOLD_MAX_BYTES` (its
   settings `env`), a log above that size gets its oldest whole days folded down to half
   of it by `scripts/session-log-fold.py` — entries moved byte-identically into
   `docs/maintenance/session-log-folds/<id>.md`, one `- FOLD` marker line in their place,
   reassembly verified before and after. That is not a clean-up of an append-only
   protocol: nothing is edited, merged or dropped, and today's entries never move. The
   fold line (or a `WARN session-log fold:` refusal) appears in the output; the fold file
   goes into the close commit with the log. Unset = no fold. The hook path never folds.
   **It also acknowledges the session audit:** what this session's start listed as a past
   session ended without this skill, or as a failed session start
   (`scripts/session-audit.py`, relayed in the first reply), is cleared — that is the
   one place a finding leaves the list besides `session-audit.py --ack` by hand.
   - **With `.claude/rules/folder-hygiene.json` in the brain:**
     ```bash
     python3 core/scripts/folder-hygiene.py --recent 24 --fix-junk
     ```
     names the older versions that lie beside a file written in the last day (junk of that day it deletes; a `~$` lock
     file younger than a day it only names, the document may be open). What this
     session wrote it clears itself: the older version into `old/` beside it (`git mv` where it is tracked). Another session's
     files stay as they are.
   A `device-status: WARN … push failed` line from above is handled in step 4 like a
   `FAIL shared-memory` line — the commit is local, not arrived.
   `session-closing.sh` also writes `.claude/HANDOFF.md` (git state, last commits,
   unpushed count — the HANDOFF step 4 checks) and prints a `FAIL` line for every repo
   that is dirty or has unpushed commits on its checked-out branch: the shared-memory
   repo, and every neighbour repo the brain records in `config/ecosystem.json` (suites
   the rules send tool changes to). Each such line is handled in step 4.
3. **Session log, semantic + decision log (since 2026-07-31, AFTER step 2):**
   - Append a short entry to `docs/maintenance/session-log.md`: 2-4 indented lines
     directly below the mechanical line from step 2 — the session's topic, decisions
     taken with pointers to doc/commit/memory, open ends. No prose protocol — index
     lines that point to the places where the reasoning is documented.
   - **Pillar check:** Did the session produce a fundamental/architecture decision
     (shapes future work, expensive to reverse, or explicitly set as a guardrail by
     the operator)? Then add an entry to `docs/maintenance/decision-log.md` (format in
     its header) — incl. rejected alternatives + co-dependencies. Domain decisions
     (e.g. in a network or show domain) still go FIRST into the domain's change log;
     the decision log then only links there instead of duplicating.
4. **Commit/push gate — this step VERIFIES the instance's rule, it does not set one.**
   The wording that used to stand here cached ONE instance's dated policy, and a cached
   policy goes stale silently — which is the drift the Rule-Conflict Protocol's
   back-propagation step exists to catch. So this step names no policy of its own:
   - Read the instance's commit/push rule (`.claude/rules/feedback.md` or the
     instance's equivalent) and apply it. What it allows without asking, do; what it
     gates, list — with the proposed commit message — and ask.
   - **If the instance has no written rule, ask before committing or pushing.**
     "Close the session" is not by itself a go-ahead; a closing instruction that
     already includes it ("commit and close") is.
   - **Two sessions, one working copy — measure before the commit** (working rule #12).
     Run `bash core/scripts/parallel-sessions.sh` first; while a second session is on this
     machine, stage and commit only this session's paths (`git add <paths>`,
     `git commit <paths>`), never `git add -A`, never amend, and leave a rebase or merge
     this session did not start untouched. The paths every session writes by construction
     (the memory snapshot under `docs/memory-snapshot/`, the session log, the handoff) are
     committed by EVERY closing session, by path, whether another session is listed or not
     (operator decision 2026-11-03): "the session that closes last" cannot be measured — a
     second session listed in another repo never closes in this one, and both paths stayed
     uncommitted until some later session. The export is idempotent, so a second close
     commits only what changed since. After a `git rm --cached`, never name that path in
     `git commit <paths>` (it stages it again from the working tree); check with
     `git ls-files <path>`. A core branch of this session lives in a
     worktree under the scratchpad, never checked out in `core/` (measured 2026-10-11 on a
     Windows instance: a core branch checked out in the submodule changed the hooks of
     BOTH sessions, and every Bash call of both was refused until it was moved back).
   - Feature-branch pushes toward an open PR are the technical precondition of review,
     not a merge or release, and count as allowed unless the instance says otherwise.
   - Name whatever stays uncommitted in the close report WITH a reason (secrets/.env,
     half-finished state, a deliberately local experiment, or simply "no go-ahead").
     "Forgot" is not a reason (why: Evidence, 2026-08-01); asking and getting a "not now"
     is a fine outcome, silently forgetting is not.
   - **The gate covers every repo this session wrote to, not only the brain.** Tool
     changes go to suite repos next to the brain; a suite patch left uncommitted passes a
     close that only looked at the brain's tree (coherence-scan 2026-09-18). For each
     `FAIL neighbour repo` / `FAIL shared-memory` line from step 2: commit and push under
     that repo's own rules, or name it in the close report with a reason. The goal the
     report answers for every such repo: **no work of this session lives on one disk
     only** (measured 2026-11-28 on one instance: a lab repo's work of three days stood
     only in the working copy after a close that named "files of other sessions" as its
     reason; the same repo held a second such deferral from 17 days earlier).
     - **Whose change is it?** `python3 core/scripts/own-writes.py <repo>` splits the open changes into what this
       session wrote and what is not in its record, and lists its shell commands there: what a script wrote stands in no
       record, so read those commands before calling a change another session's.
     - **Another session's work** is a reason only when that session may be alive. It counts
       as gone only on one of two records: the peer's own close in the session log, or no
       other session on the machine at all - `bash core/scripts/parallel-sessions.sh` run on
       the BRAIN's path giving exit 0 (sessions start in the brain folder and write a
       neighbour repo by absolute path, so the neighbour repo's own exit 0 does not see them;
       review of 2026-11-28). Its leftovers are then this brain's, committed by path like the
       own. Everything else - a repo-exact exit 0 for the neighbour repo alone, exit 1, exit 2 -
       means "peer status not measurable": treat the peer as alive, commit none of its paths,
       and name them in the report as such. Files of several sessions mixed in one tree are no
       reason by themselves: commit by path (working rule #12).
     - **This session's own work that stays uncommitted** on the repo's main line (a repo
       that takes only PRs, a PR not ready) goes to a backup branch without touching the
       shared working copy - no switch, no stash, no reset (working rule #12): a worktree
       under the scratchpad (`git worktree add <scratch>/wip <base>`), this session's paths
       carried over with their deletions and renames (`git -C <repo> diff <base> -- <own paths>
       | git -C <scratch>/wip apply`, plus own new files copied), committed there and pushed as
       `wip/<date>-<topic>`, then `git -C <repo> worktree remove <scratch>/wip` - a scratchpad
       a reboot clears would leave the shared repo a dangling worktree entry. The push follows the
       instance's push rule: where that rule gates it, the close asks the same question
       as above and names the branch it would push. Secrets, `.env` and paths the instance
       keeps local never go into it.
     A repo this session wrote to that `config/ecosystem.json` does not list is checked by
     hand (`git status`) and named.
     **A closing session starts no watch it cannot see through.** A push here is a commit
     reaching its remote; it does not open new duties. Where a push would expect a reaction
     — a new PR whose CI has to be read, a shared-memory request awaiting an answer — the
     close does not arm a watcher or wait on CI it will not be alive to read: it names each
     such item in the close report and as an open end in the session-log entry (step 3 —
     `.claude/HANDOFF.md` is regenerated by the SessionEnd hook): what, where, what is
     awaited, so the next session picks it up. Form, one line each, because the Stop gates
     read it (`helpers/close-stamp.cjs`): `open end: <owner>/<repo> #<n> — <what is awaited>`
     for a PR, issue or comment; `open end: <owner>/<repo> — CI of <branch>` for a push;
     `open end: <fact-file-name> — <who answers>` for a shared-memory request; and for every
     question to the operator still open, `open end: question <id> — <the question>` (ids from
     `node core/helpers/question-gate.cjs list`). With the step-2 stamp of this turn, the gates
     pass exactly what is listed; the questions stay open and come back at the next start.
     **An open end says how to check it** (operator 2026-12-11, manifest "Seen, or said with its
     source"): a line that states a condition someone else can end without this session — a
     restart owed, a device not yet synced, a step the operator takes by hand — ends with
     `· check: <one reading command>` that exits 0 once the end is done. The next session runs
     it before it says the end is still open (`scripts/open-end-check.py` at the session start); a line without one is relayed only as "as of the
     close at <time>" (why: Evidence, 2026-12-11).
   - Then a quick check: `.claude/HANDOFF.md` fresh (timestamp — written by
     `session-closing.sh` in step 2) AND ignored by git — measure it with
     `git check-ignore -q .claude/HANDOFF.md`, do not assume it: `bootstrap-brain.sh` writes the
     ignore line, but an older brain can still track the file, and then every SessionEnd leaves a
     tracked change behind the close commit (measured 2026-10-19 on the Windows instance). Not
     ignored = `git rm --cached .claude/HANDOFF.md`, add the line to `.gitignore`, commit with the
     close. `docs/memory-snapshot/` export ran and a second
     `memory-sync.cjs export` leaves it without a diff (anything else means a memory
     changed after step 2 — export and commit it with the close), working tree clean or
     the remainder justified.
5. **Close report to the operator — a fixed skeleton, not a line count.** The duty lines are
   never cut for brevity; prose around them is at most three lines (why: Evidence, 2026-12-05). In this order, a line only when it has content:
   - the release line, alone: "Persisted — you can shut down." or "Not yet, because <X>." (first
     or last line, never inside a sentence in the middle - operator correction 2026-12-03; Stop check
     CLOSE-POSITION, `helpers/close-release-position-gate.cjs`);
   - persisted: the close commit(s) and where;
   - open: each own item still open, with its location; someone else's move only as data (below);
   - uncommitted or unpushed, each with its reason;
   - live systems: the live-verify result per system the session touched, or the frozen state;
   - shared reach: which findings went to the shared memory, or that none had that reach;
   - the instance's own close duties, one line each (its rule file names them).
   What stays open
   names every item the session start listed as ours and still open, said as OURS; one is
   someone else's move only once that is on record as data (`waiting` map, `waiting-until:`,
   a fresh `open-items.py` run) — never in prose alone (`helpers/open-items-gate.cjs`). Only after
   this report is the session closed. If the setup shares memory across instances, the
   report says which findings went there **or that none had that reach** — an unstated
   cross-instance step reads as done and is the one nobody can check afterwards.
   **A hand step for the operator comes first and holds the release** (operator correction,
   Windows instance, 2026-10-26, translated: "you say in the first sentence done and I can shut
   down. If I don't read closely, I miss this nested info ... that is fatal"; why: Evidence,
   2026-10-26). So:
   - a step that needs the operator's WORD (a command the agent may run once they agree) is put
     through the question tool ("Shall I run X now?", recommended option first); on yes the agent
     runs it and measures the effect (operator, same day: "I would rather have that interactively
     than a nested instruction 'type ! and then something'");
   - a step only the operator's HAND can take (a device, a click outside the session) is written out
     as the command block that ends the reply, one block per device (`rules/intelligence.md`,
     "Presenting to the Operator", one form since 2026-11-03; the earlier "FIRST line of the report"
     form is superseded), named in the report's first line - never a bullet below the release;
   - while it is open, the report gives NO release: it says what is awaited, arms a watcher on
     the step's measurable effect, and gives the release only after the measurement — or after
     the operator defers the step in their own words;
   - a step must not depend on a path that ends with the session (the scratchpad): copy what
     it needs to a durable place first, or let it run before the release.

## Scope

- **The trigger is the operator's word in THIS session** (working rule #12, 2026-10-21). A
  peer session's message that the operator closed it ("the operator said close the
  session") is a handover, not a trigger: take over its state, log lines and export, and
  keep this session running (why: Evidence, 2026-10-21).
- Whether finished work is committed is NOT instance knowledge: Working Rule #7, commit
  continuously, name what stays uncommitted with its reason. The PUSH policy (where and
  when) is instance knowledge and lives in the instance's rule file. This skill applies
  it at close and carries no copy of it — instances differ (one brain pushes its private
  `main` freely, another asks before pushing a project repo), and whichever wording stood
  here would be wrong for the others.
- **The push policy must not live here alone.** This skill only loads at session
  end — a session that ends in a hard kill or a topic change never had it in context
  (incident "70 files uncommitted"). The instance therefore carries it as a base rule
  in `.claude/rules/feedback.md` (always loaded); this step 4 is the **verification
  point**, not the source.
- The SessionEnd hook still runs on the real exit anyway (HANDOFF is overwritten — it is
  gitignored, which step 4 measures; the session log is left alone when step 2's stamp says this session already
  wrote its line). An instance may also run `memory-sync.cjs export` at SessionEnd; it
  touches `docs/memory-snapshot/` only when a memory changed after step 2 (an unchanged
  export writes nothing, manifest included) — which is why step 4 re-runs the export and
  expects no diff. With that check passed, no hook touches a tracked file after the close
  commit.

## Evidence

The incidents and measurements behind the steps above, by date. They stay with the skill so a
rule keeps its measured reason; the steps carry only a pointer.

- **2026-08-01 — step 1, live-state gate.** ⚠ **INCIDENT 2026-08-01 that forced this gate:**
  The session changed a live
  network port's VLAN assignment. Both **full-audit AND session-close** ran that
  day — the live system was still never measured, because `full-audit` explicitly
  excludes live systems and session-close only demanded the "documented state".
  Result: a live port label contradicting the actual VLAN config stood for a day,
  although the instance's own naming check reports exactly that immediately. The
  operator found it on 2026-08-02, not the process. Lesson: "an audit ran" does
  NOT mean "the live system was checked".
- **2026-08-01 — step 4, nothing forgotten.** the 2026-08-01 incident (70 files uncommitted after
  close) must not happen again
- **2026-08-17 — step 1, cross-instance gate.** Measured 2026-08-17: three merged
  PRs corrected a claim the shared record still stated as open, and the shared entry
  had to be written after the operator asked — the close ran without it.
- **2026-09-11 — step 1, standing promises.**
  **The incident that forced this (collaborating instance, 2026-09-11):** permission
  for ONE unattended task, granted while the operator slept ("no commit, no push").
  The task ended, the operator was back in the chat, awake — and the promise was
  still being obeyed, so the mandatory commit step below was silently skipped and the
  close was reported as complete anyway. Nothing in the text marked the omission,
  which is why the check sits here and not in a hook.
- **2026-10-21 — scope, the trigger.** Measured 2026-10-21: a session ran this skill on such a
  relay; the operator asked why it was closing.
- **2026-10-26 — step 5, hand step first.** The incident: the
  report opened with "Persisted — you can shut down" and carried, in the fourth bullet, a command
  only the operator could run, pointing into the session's scratchpad that vanishes with it.

2026-12-05 - why step 2 runs prune first and step 5 has a skeleton (coherence register of that day, §P1-11): the
prune paragraph stood after the export it must precede, so a reader following the text in order ran export first;
and the close report was capped at three to five lines while steps 1-4 demand more one-line duties (live verify, uncommitted
with reason, open items, shared reach, instance duties) - nothing said which gives way, and a five-line report could
bury a half-built live system.

2026-12-11 - why an open end says how to check it: an open end "restart the harness for plugin 2.1.13 (operator)" was
relayed as open in the next session's first reply, although the operator had restarted and that session's skills loaded from
the 2.1.13 plugin path. The line spoke for the moment of the close; nothing in it let the reader look in one step.
