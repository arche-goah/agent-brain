# Weekly core check + collaboration watch — design

Build state: stages 1 and 2 are built — `scripts/core-check.py` (`collect`, `judge`, `result`, `due`, `--fixture`)
with C0-C8, fixture `scripts/core-check-test.py`, data `core-check.json`. Built in a nearer form than written below
(reason in `changelog.d/feat-core-check.md`): C3's session owner (no registry of session names exists, so an exit
line owned by one session counts as gone unless it names a party-level fallback; English patterns only), C5 (PR
merge conditions through `helpers/os-review.cjs` plus ledger-reconcile's checkbox result; CHANGELOG/pin vs tag and
register "fixed" not built), C6 (only the session-start PR line is replayed; open-items and the inbox are not),
C7 (a record-mode duty is carried only by a named reader that exists - the `reader:` field of P1; the watch-gap
part needs the heartbeat of P2 and is not built). Not built: the skill, the wiring of `due` into the session start
(operator's decision), the watch proposals (section 7). The text below is the design as decided on.

Status: design for the operator's decision, 2026-12-03. Read-only research at the time of writing.
Yardstick: the weakness classes W1-W10 (the weakness rubric of the macOS instance's 2026-11-29 audit;
core PR #733 carries them as `docs/check-weakness-classes.md`, not read here).
Evidence labels: **measured** (run or read here, 2026-12-02/03), **derived** (read from code, not run), **assumed**.
Core state read: `origin/main` b7433c5e (a scratch clone); the brain's pinned core 83575c46.
Snapshot files used for the replay (scratch, deleted since): the GraphQL PR graph fetched 2026-12-02 ~23:5x UTC,
and the shared memory at 96727702^ (the state before the 22:57 UTC reply commit).

Design rule from the operator (2026-12-03): generic over the whole population, not fitted to tonight. Every check
below is stated over **every open item of every kind** (PR, review/comment/finding, CI run, shared-memory
request/note/reply, ledger entry, register case, train/release stage), **every repo** the contributor brains watch
(core + suites + shared memory, list = each brain's `.claude/rules/collab-watch.json`), **both contributor parties**.
Tonight's six incidents are the replay, not the spec.

---

## 0. The failure classes the checks are derived from

| Class | Invariant violated |
|---|---|
| F1 no next actor | every open item names who moves next, resolvable to a party AND to something a session of that party will read (ledger line, open request with `next:`, live claim) |
| F2 answer never reached the sender's state | when the addressee answered (anywhere), the asker's record of the ask flips (closed / answered / next step) |
| F3 owner went away | an obligation owned by a session or device survives that owner's end (closed session, machine idle) by landing on a carrier the party's next session reads |
| F4 reader saw less than was delivered | every reader (start line, watch, inbox, check) either covers the whole population or prints what it cut, and a failed read is said, never silent |
| F5 no deadline / escalation | every obligation has an age, a due class and a next louder channel when the due passes |
| F6 asserted state nobody re-measures | a status written by a party (`status:`, `[x]`, "ready", "fixed", "OK at head") is re-measured against the artifact it describes |
| F7 carrier switched off without a substitute | a gate in `record` mode, an expired watch, a check never run: its duty has another carrier, or its silence is a finding |

---

## 1. Inventory — what exists, what it really reads, the gaps

| Existing | Reads (measured unless noted) | Covers | Gap (W-class, evidence) |
|---|---|---|---|
| `helpers/session-bootup.sh` + `scripts/pr-ball.py` (main) | one GraphQL search `user:<owner> is:pr is:open`, first 100, comments/reviews last 30 (bootup.sh:336-344) | own move per PR: changes requested, reply since last commit, "no review asked", other login merge-ready | **W5 measured:** the exact query returned `HTTP 502` on 2 of 3 tries tonight; bootup sends gh stderr to /dev/null and pr-ball returns 0 on unparsable JSON (pr-ball.py "no JSON stays silence") — the line is silent, identical to "nothing waits". **W10 measured:** prints `found[:6]` oldest-first with no count: tonight 33 moves, the 6 printed were 102 h old; #711, #725/#727/#728 and the "no review asked" PRs were hidden. **W1/W8 measured:** "asked" = any own core file naming the number (`shared_answers.own_named_numbers`); notes masked #716, #723, #724 (replay §3). |
| `scripts/open-items.py` | open shared-memory requests addressed to this instance (`shared-memory-inbox --open`, all channels) + every open PR under the owner; per-machine repeat counter | "open for us" at session start, split by who acts; Stop gate `open-items-gate.cjs` | `--top 5` per side (bootup.sh:744); the head line names its objects, no total (2026-12-12). Reads only items *addressed to* this instance: an own request answered elsewhere (F2) and an item with no addressee (F1) are not its population. Runs only at session start (F7: no start = no reading). Not run here: it writes per-machine state. |
| `helpers/watch-gate.cjs` case (g) | `.claude/rules/collab-watch.json` filled + any live lock in the collab state dirs (watch-gate.cjs:398-414) | "no standing watch lives" at every turn end | **F7 measured:** wired in this brain as `"mode": "record"` (`.claude/rules/stop-checks.json:193`) since 2026-11-24 (commit 29eee272, operator's removal experiment variant B, 18 of 21 turn-end checks record-only until 2026-12-08). It recorded 245 times on 2026-12-02 in 6 sessions (`.claude-state/watch-gate.jsonl`); nothing reads that record for this case. **W6 derived:** a Stop check needs a turn; an idle session never meets it. |
| `scripts/collab-watch.sh` + `repo-activity-watch.sh` + `shared-memory-watch.sh` | per round: `issues/comments` + `pulls/comments` `?since=<cursor>&per_page=50`, open PRs (limit 1000), merged (limit 50), runs (limit 50); shared-memory commits | the live channel | **W5 derived:** each call `2>/dev/null`; only `rate_limit` reachability is said (`WATCH-ERROR`). ONE cursor per repo group across all kinds (repo-activity-watch.sh:157-186, filter:25-29): a failed comments call + a successful runs call (runs key on `updatedAt`, usually newest) moves the cursor past unread comments = **loss**. **W10 derived:** `per_page=50` without paging; runs/merged `--limit 50` after a long gap. **F4 derived:** PR *reviews* (review objects with a body) are no polled kind at all — only issue comments and line comments. |
| PR #738 (open) BATCH line | collab-watch output loop | says "long burst, read events.log" | threshold 8 lines is a guess (its own Reflection); only fires on bursts with gaps < 3 s. Tonight-fitted, generalise (§7 P6). |
| branch `feat/collab-inbox` `helpers/inbox.cjs` (unpushed) | `events.log` from a byte cursor; items COMMENT/PR/MERGED/PUSH/CI-RED/FOUND/¶ | read in full, triage, done; Stop check INBOX | **W5 derived:** `--stop` catch → `return 0` (inbox.cjs:191); unreadable events.log → 0 items (:85). **W6:** fed only by an armed watch — no watch, empty inbox, green Stop check (tonight's actual failure). **W8:** COMMENT regex matches only `#issuecomment-N`; line comments (`#discussion_r…`) and reviews never become items. **W4:** priority is the agent's free choice. |
| `scripts/ledger-reconcile.py` | `check:` commands of registered ledgers; DONE-OPEN, REGRESSED, NO-CHECK, UNPROVEN, PIN-MET, PARKED, MERGED-MAIN | F6 for ledgers | own brain only; never sees the other party's ledger or shared memory status. |
| `scripts/shared-memory-index.py` → `core/OPEN.md` | `status: open` not settled by `answers:`/`closes:` | F2 partly: OPEN.md lists 16 open in core | **measured:** 394 files in `core/` still say `status: open`, 298 of them `von:` the macOS instance; only the generated OPEN.md is usable, the field itself is not. Settlement needs a written `answers:`; an answer given as a PR comment (incident 4) settles nothing. |
| `scripts/device-status.py` | `<shared>/devices/*.json` | which device runs what, last report | **measured:** `next:` lists of open core requests name a Windows device of the collaborator (last report 30 d) and the Windows instance (8 d) — no check relates addressees to liveness (F3). |
| `scripts/merge_ready.py` | other login's PR, CLEAN + macOS AND Windows OK at head | other party's PR ready | never asked for own PRs: an own train whose only missing condition is an own step shows as a generic "reply since your last commit" (and was cut, see pr-ball). |
| `scripts/start-findings.py`, `gate-health.py`, `check-catalog.py`, `decision-readiness.py`, `watch-readiness.py` | own brain's start lines, transcripts, file headers, permission config, watch config | local self-check | local only; none reads GitHub or the other party. `gate-health` counts refusals, not record-mode records left unread. |
| brain-scan (`workflows/brain-scan.js`, rules/intelligence.md:29-45) | the local brain | local conformance, 14 d | explicitly local; nothing equivalent for the shared core/GitHub state. |
| the macOS instance's carrier register case for the cut batch | — | — | its `check: grep -q BATCH core/scripts/collab-watch.sh` is **W1** (a word exists), not the outcome. |

**Gap summary:** no check owns the *population* "every open obligation across GitHub + shared memory + ledgers, both
parties". Existing readers are start-time, own-addressed, capped, or fail silent; the only watch-liveness carrier is
switched to record and its record has no reader.

---

## 2. The checks

Common machinery (one collector, many verdicts): `core-check.py collect` builds ONE obligation table
`obligations.json` = one row per item: `id, kind, repo|topic, url|path, created, last_event, last_event_by
(party, device|key), waiting_on (party, device|session|ledger-id|none), due_class, evidence[]`. Every check is a
pure function over that table (fixture-testable), so a negative control is a table row, not a live system.

Run verdict per check: `RED` (finding), `GREEN` (population read whole, nothing found), `INCOMPLETE` (a source
failed or was cut — never green). The run's verdict is the worst of its checks.

### C0 — Run integrity: the population was read whole
- **Invariant:** every source of the table was read completely, and the read is proven, not assumed.
- **Source:** per repo: GraphQL `search(type: ISSUE, first: 25)` paged until `pageInfo.hasNextPage=false`, per PR
  `comments(first:100)`/`reviews(first:100)`/`reviewThreads` paged likewise; REST `repos/<r>/issues/comments?since=<run-8d>&per_page=100 --paginate`
  and `pulls/comments` likewise; `gh run list --branch main` + check runs at each open PR head; shared memory
  `git -C <clone> fetch` then read at `origin/main`; registered ledgers via `.claude/rules/ledgers.json`.
- **Verdict:** RED/INCOMPLETE if `issueCount != rows read`, a page cursor left unread, any gh call non-zero after
  3 retries with backoff, or the shared-memory fetch failed. Each such source is named.
- **Acts:** the running session; INCOMPLETE is retried in the same run once, then reported as "core check
  incomplete: <source>" in the result (§4) — the next session start repeats it until a complete run exists.
- **W:** W5 closed by INCOMPLETE as a verdict of its own; W10 by count equality; W7 by fetching, never reading a
  cache older than the run; W9 by checking counts, not exit codes.
- **Second case:** a suite repo the token cannot read (renamed, access removed) → INCOMPLETE naming it.
- **Negative control (must flag):** fixture where page 2 returns 502 → INCOMPLETE, never GREEN.
  **Must NOT flag:** a repo with zero open PRs and `issueCount: 0` → GREEN.
- **Measured motivation:** tonight's bootup query (first:100 with bodies) 502 on 2 of 3 tries → page at 25.

### C1 — Every open item has a concrete next actor (F1)
- **Invariant:** each open row resolves `waiting_on` to a party AND to a carrier that party's next session reads:
  an open request whose `next:` names a live device, an instance ledger entry (`exit:` with owner), or a GitHub
  review request. "the macOS instance", "PR author", "the reviewer" without one of those = no actor.
- **Derivation per kind (data, `core-check.json`):** PR in a review-required repo (`pr-risk.json` / content-review
  rules) with no other-party review at its head → actor = other party *only if* an open request file names the
  PR in its `next:`-bearing frontmatter or table (mention in a note ≠ request); finding comment (verdict
  findings/changes requested) with no author answer after it → actor = PR author's party, carried only if a
  ledger line or the PR's own body names a builder; red required check at an open head → author's party; train
  PR → the first unmet condition's owner (C5).
- **Verdict:** RED per row with `waiting_on.carrier == none`, age shown.
- **Acts:** own-party rows → the running session writes/updates ONE ledger entry per row (`exit: ai-does-it`,
  owner party, due) — that is how a concrete later session gets it (open-items + ledger-reconcile read ledgers at
  start); other-party rows → one shared-memory request to that party (`next:` = its live devices, §C3).
- **Escalation:** unchanged at the next weekly run → `!!` at every session start of the owning party (start
  finding) → after 2 runs the operator of that party (their brain's operator channel).
- **W:** W1/W8 (mention counted as ask — measured in pr-ball) closed by requiring a request *record*; W4 the
  PR body's "review asked" is not trusted, the request file is; W10 whole table.
- **Second case:** a suite PR by the collaborator whose CI is red and nobody commented → actor = author's party,
  carrier none → flagged.
- **Must NOT flag:** a draft PR; a PR with `waiting-until: <future date>` in its body (same mark pr-ball reads);
  a PR with an open request file listing it and `next:` naming a device seen < 7 d.

### C2 — An answer reaches the asker's state (F2)
- **Invariant:** for every open request (any party), if the addressee answered — a reply/`answers:` file, a LOG
  section by the addressee, OR a GitHub comment/review by the addressee's login+key on a PR the request names,
  created after the request — the request is settled or its remaining part is named.
- **Source:** shared memory request files (frontmatter `von`, `status`, `next`, `date`, PR refs in description/
  table — same parser as `shared_answers.REQ_PR`), the C0 comment table.
- **Verdict:** RED "answered, still open" when every named PR has an addressee answer at or after the request
  date; AMBER "partly answered" with the unanswered list.
- **Acts:** the request's author party (own: the running session settles with a reply file listing the answering
  comment URLs; other: a note to that party).
- **W:** W4 (the `status:` field is self-written — measured 394 stale `open`) closed by recomputing; W8 a comment
  counts only from the addressee's login AND instance key (one login carries several instances); W2 the answer
  must carry a verdict line (OK / findings / changes), "seen, later" is no answer.
- **Second case:** the collaborator's request for a Windows check of a hotfix answered by our hand-check comment on
  the PR, request left open (shape of `reply-core-668-...-2026-11-26`, 6 d in OPEN.md).
- **Must NOT flag:** an addressee comment "will review tomorrow" without verdict; an answer on a different PR
  than the request names; an answer older than the request.

### C3 — Obligations survive their owner (F3)
- **Invariant:** an obligation whose owner is a session or a device is carried by a party-level carrier once that
  owner is gone: session gone = its transcript ended / no live session claims it; device gone = no
  `devices/<id>.json` report and no shared-memory entry for > 7 d.
- **Source:** ledger `exit:` lines naming a session (e.g. "session 2f or its successor"), `next:` lists,
  `device-status.py table`, `scripts/parallel-sessions.sh` (own machine only).
- **Verdict:** RED when every device in a `next:` list is idle > 7 d, or a ledger owner is a session name that is
  no longer live and the entry has no party fallback; AMBER when part of a `next:` list is idle.
- **Acts:** the obligation's party; own → ledger owner rewritten to the party; other → request re-addressed to a
  live device of that party (`person:<p>` audience).
- **W:** W7 device liveness from the device file's own timestamp, never from memory; W4 a session's "I will" is
  not a carrier.
- **Second case:** a Windows check requested only from a Windows device of the collaborator idle for 30 d — measured as a `next:`
  member of three open core requests.
- **Must NOT flag:** a `next:` list where at least one device reported < 7 d and the request also has
  `audience: person:<p>`.

### C4 — Every obligation has a due and an escalation (F5)
- **Invariant:** each row's age is compared with its due class; past due it is louder, never quieter.
- **Due classes (data, operator's taste — §6):** review request 48 h; blocking finding answer 24 h; incoming
  request first reply 24 h; red check on main 4 h; train with all-but-one condition met 24 h; derived ledger
  todo 14 d.
- **Verdict:** per row stage 0 (in due), 1 (past due: start finding at the owner), 2 (2× due: the other party's
  channel), 3 (4× due or 2 weekly runs: owner's operator).
- **Acts:** the owning party; the stage is recorded in the result so the next run escalates, not restarts.
- **W:** W5 a row with an unparsable date is RED "no date", never in due; W10 every row.
- **Second case:** a merged-PR finding (posted on a closed PR) with no follow-up entry — Working Across Parties #5
  says it needs an entry naming its builder; age grows silently today.
- **Must NOT flag:** `waiting-until:` future; a row whose `last_event_by` is the other party *and* whose actor is
  the other party (their stage, reported to them, not to us).

### C5 — Asserted states are re-measured (F6)
- **Invariant:** every written state about a shared artifact equals the artifact's state: `status:` (C2), ledger
  `[x]`/`[ ]` (ledger-reconcile, both parties' public parts), "OK at head X" vs current head, train "ready",
  CHANGELOG/pin vs tag, register "fixed" vs its check's RESULT.
- **Sources:** PR head oid + check rollup + `mergeStateStatus`; the OS-review reader `helpers/os-review.cjs`
  (one reader for "OK at head"); `merge_ready.py` generalised to own PRs; `release-preflight.sh`
  (read-only parts); ledger-reconcile in report mode.
- **Verdict:** RED "met except own step" when every condition of a merge/train/release stage holds except one owned
  by the viewer's party; RED "stale OK" when an OK names an older head.
- **Acts:** the party owning the missing step (C1 carrier).
- **W:** W4 nothing self-reported counts without the artifact; W7 head sha is the freshness proof; W9 check
  conclusions read, not the run's existence.
- **Second case:** a suite PR with macOS + Windows OK at head and CLEAN but authored by us (merge_ready skips own)
  — sits unnamed (same shape as the 19-day suite PR merge_ready.py was written for, mirrored).
- **Must NOT flag:** a train whose Windows OK names an older head (that is the other party's move, flagged to them),
  a PR with failing required checks (not "met").

### C6 — Readers saw what was delivered (F4)
- **Invariant:** every reader a session relies on (bootup PR line, open-items, the watch, the inbox) names every
  row of C1-C5 that concerns its viewer, or prints how many it cut; a reader that failed says so.
- **Source:** replay each reader on the run's snapshot: `pr-ball.moves()` on the same GraphQL JSON,
  `open-items.py --top 0` in a temp state dir, the watch's filter on the comment table, `inbox.itemsOf()` on the
  run's events.
- **Verdict:** RED per reader with `rows_named < rows_due_to_viewer` and no cut line; RED per reader that is
  silent on an injected error.
- **Acts:** the core (a reader defect → core PR, builder named in the result).
- **W:** W3 the injected-error case is the negative control; W10 is the class itself.
- **Second case:** `open-items --top 5` naming 5 of 12 own items — fine only because counts stay whole; a future
  reader without counts is flagged.
- **Must NOT flag:** a reader capped at N that prints "N of M" (open-items today).

### C7 — Every duty has a live carrier (F7)
- **Invariant:** each duty the core assigns to a gate/watch/scan is carried in effect: a gate in `record` mode has
  a reader of its record; the standing watch had a heartbeat while sessions lived; this weekly check ran.
- **Source:** the instance's `stop-checks.json` modes vs the core template (`templates/rules-instance/
  stop-checks.json`), record files (`.claude-state/<gate>.jsonl`) row counts for the last 7 d, watch heartbeat
  (§7 P2), session transcripts' start/end times (own machine).
- **Verdict:** RED "record-mode duty unread" when a record-mode check has ≥ 1 record in 7 d and no named reader
  acted; RED "watch gap" when sessions lived > 1 h without a heartbeat.
- **Acts:** the brain's own party (instance config) — a declared experiment is reported, not overridden; the
  finding goes to the experiment's evaluation record.
- **W:** W6 is the class; W7 heartbeat timestamped; W3 negative control below.
- **Second case:** a brain whose `collab-watch.json` says `"standing_watch": "off: <why>"` but whose `next:`
  appears in open requests → the duty (answering) has no live carrier.
- **Must NOT flag:** a record-mode check with 0 records; a machine with no live session in the window.

### C8 — Both parties ran the check, and their readings agree
- **Invariant:** every contributor brain has a complete (C0 green) result younger than 8 d, and items one party's
  run assigns to the other appear in the other's latest result.
- **Source:** shared memory `core/core-check/<YYYY-MM-DD>-<device>.md` (§4), frontmatter counts per source.
- **Verdict:** RED "no run" per party; RED "reading differs" per row present in A's table for B and absent from
  B's run of the same window (two independent readers = a standing negative control on each other).
- **Acts:** the party missing; a difference goes to both (a reader defect on one side).
- **W:** W4 a result without per-source counts and run time is refused as a result; W7 age from the file's own
  `date` and commit time.
- **Must NOT flag:** a difference on an item that changed state between the two runs (last_event after the earlier run).

Count: **9 checks (C0-C8).**

---

## 3. Replay against tonight (evidence, read-only)

Weekly cadence cannot catch a 5-hour delay *in time*; the replay shows each incident is in a check's population
(the class is caught at the next run), and §7 carries the timely net.

| # | Incident | Caught by | Evidence (measured unless said) |
|---|---|---|---|
| 1 | 26 review comments of the Windows instance (17:34:34-18:19:56 UTC on #670 #703-#705 #725 #727 #728 #653 #662 #722 #726 #729-#734 #711 #706-#710 #713-#715) unread ~4.5 h | **C7** (cause), C1/C4 (rows), C6 (reader) | No `collab-watch.sh` Monitor/background call in any transcript of this project from 2026-12-01 23:00 local to 2026-12-02 22:13:32 UTC (first arm, coordinator session); watch-gate (g) recorded "no standing watch lives" 245× that day in 6 sessions while in `record` mode → C7 RED. The comments reached events.log only after the 22:13 arm (log lines ~1031-1050), together with own comments of 11-30 → cursor kept them (delayed, not lost). pr-ball on the snapshot: 33 moves, printed 6 (all 102 h old), the 26 new ones hidden → C6 RED. Each comment = C1 row "reply since last commit", actor us. (The task said 23; the API lists 26 in that window.) |
| 2 | #716-#721, #723, #724 never requested for review | **C1** | Replay with shared memory at 96727702^: pr-ball flags #717, #718, #719, #720 "no review asked" 74-75 h (below the 6-item cut, so never shown); #716, #724 masked by `note-session-2026-11-29-...` and #723 by `note-core-strand-...-2026-12-01` (own notes, counted as asks by `own_named_numbers`). #721 not flagged by pr-ball — cause not measured (it has other comments; not read). C1 requires a request record → all eight RED until `request-content-reviews-for-the-next-core-train-716-721-72-2026-12-02.md` (commit 96727702, 22:57 UTC). |
| 3 | Blocking findings on #725, #727, #728 owned by "the macOS instance", authoring sessions closed | **C1 + C3** | Findings posted 17:36 UTC; a ledger entry of the macOS instance written later that night ("unread until 23:30"), its `exit:` names "the macOS instance" and a second entry names "session 2f or its successor" (a session) → C3 RED (session owner, no party fallback) and C1 RED before the entry existed. |
| 4 | Own requests (eight-PR 2026-12-01; 725-728 2026-11-30) answered by PR comments, still `status: open` | **C2** | Windows comments on #725 #727 #728 (17:36) and #722 #726 #730 #731 #733 (17:38-17:39) each say "Requested in core/request-c…"; both files stayed open until reply commit 96727702 (22:57 UTC). Population: 394 `status: open` files in core/, OPEN.md 16 → the field is not maintained. |
| 5 | Train #711 review-OK on Windows, CI green, waiting on the macOS check at its head | **C5** (+C1) | Head 15a4f0d; Windows "OK at head 15a4f0da" 18:19:24 UTC; all 15 checks SUCCESS/SKIPPED; `mergeStateStatus: CLEAN`; the only macOS check comment names head bc939c98 (2026-11-29) → "met except own step: macOS check at 15a4f0d". pr-ball had #711 as "reply since your last commit, 5 h" but cut. |
| 6 | Collaborator request `request-content-review-gate-false-holds-...-2026-12-02` (next: the macOS instance) waiting for its builder | **C1, C4** | 18:20 UTC push (4af02c3a); it appeared in events.log's shared-memory inbox line after the 22:13 arm; no reply file, no ledger line until the session built #737 (22:16 UTC) — at a weekly run it would be C4 stage ≥1 and C1 RED if still without a carrier. Caught only if open at run time. |

No incident is uncaught by population. **Not caught in time** by any weekly check: 1, 6 (hours-scale) — §7.

Second (non-tonight) cases per check are listed in §2 under each check.

---

## 4. Cadence and run model

- **Who:** every contributor brain (both parties; device = the one the party's operator works on most, any device
  may run it). Each run reads the **whole** population (both parties' items) but **acts only on its own party's
  rows**; rows for the other party go into the result. Two independent full readings give C8 its cross-check.
- **When:** at least weekly per party. Due after 7 d since the party's last complete result (C8 source), overdue
  after 10 d. Started in an active session (§5).
- **Result:** one shared-memory fact file per run `core/core-check/<date>-<device>.md`
  (`von:`, `audience: person:<both>`, `topic: core`, `status: answered` — it is a report, never a request) with:
  run window, per-source counts read vs expected, verdict per check, the row table (id, kind, actor, age, stage),
  and the obligations it created (ledger ids / request files). Own-party rows → the instance ledger
  (`docs/maintenance/brain-scan-auftraege.md` or the domain ledger) — one entry per row, deduplicated by row id.
  Other-party rows → one request file to that party listing them (not one per row).
- **Cost (derived from the query shapes; measure on the first run):** GraphQL: ~85 open PRs → 4 pages of 25 with
  comments/reviews 100 each ≈ 4-8 calls (+1 per PR with >100 comments); REST comments/line comments since 8 d:
  ≈ 2 calls × ~14 watched repos ≈ 30; runs/check runs ≈ 14 + one per open head in review-required repos (≈ 80;
  can use GraphQL `statusCheckRollup` instead → 0 extra). Total ≈ 50-130 REST + ≤ 10 GraphQL per run, against
  5000/h shared by all own machines (measured at run time: REST 1590 used, GraphQL 393 used). Weekly: < 0.1 % of
  a week's budget. Time: dominated by gh latency, est. 1-3 min (run detached, working rule #13). Token cost:
  the table is produced by the script; the session reads only verdicts and RED rows.

---

## 5. Where it lives and how it is started without a scheduler

- **Core:** `scripts/core-check.py` (`collect`, `judge`, `result`, `--fixture <table.json>`), data
  `core-check.json` (due classes, kinds, review-required repos ← `pr-risk.json`), fixtures
  `scripts/core-check-test.py` (each check's positive, second and must-not cases from §2, plus C0's 502 page).
  Skill `skills/core-check/SKILL.md` (procedure: run detached → read verdicts → write own rows to the ledger →
  one request to the other party → post the result). A new core feature → agreed with the operator first
  (working rule #11); collaborator's AI reviews (both parties run it).
- **Start without a scheduler (brain-scan model, rules/intelligence.md:29):** the session-start section reads the
  party's newest result file in shared memory (the artifact, not a local stamp — W4/W7) and prints
  `core check due (last complete run N d ago)` / `OVERDUE` / `last run INCOMPLETE: <source>`; the first reply asks
  (question tool) unless the operator grants a standing approval (§6 D1). Because the check is read-only, the
  approval question is about the shared-memory post and the ledger writes, not the reading.
- **What stops it from silently not running:** (1) the start line is computed from shared memory, so a run that
  never posted counts as no run; (2) C8 in the *other* party's run flags our missing run to them and into our
  inbox; (3) a result without per-source counts is refused by the start reader; (4) the start line itself has a
  fixture whose negative control is "no result file → DUE, never silent", and "shared memory unreadable → line
  says NOT checked".

---

## 6. Open decisions for the operator

1. **D1 — Standing approval to run when due (recommended) vs ask each time.** Read-only + one shared-memory post +
   own ledger lines. Recommendation: standing approval recorded in `.claude/rules/open-items-standing.json` with
   your quoted words; the start line then runs it detached at the first due start.
2. **D2 — Both parties read everything and cross-check (recommended) vs each reads only its own items.** Costs
   ×2 API (still negligible) and needs the collaborator's agreement (decision of the KIs of both sides plus both
   operators for a new shared duty). Recommendation: everything, act on own, C8 diff.
3. **D3 — The standing watch during the removal experiment (§7 P1).** Recommendation: take watch-gate case (g)
   out of the record-only experiment now (it carried the 245 unread records), keep the rest of the experiment to
   2026-12-08.
4. **D4 — Due classes and escalation (C4).** Proposed 24 h findings/requests, 48 h review requests, stage 3 to the
   owner's operator after 2 runs. Your taste; recommendation as proposed. Two more classes stand as data,
   marked proposed (`due_hours_proposed` in `core-check.json`): a red check at an open PR head 24 h, an own
   ledger row of operator origin 7 d. Rows past them are listed, never red, until they move into `due_hours`.
5. **D5 — Result place.** shared memory `core/core-check/` (recommended, both parties read it) vs private ledgers only.

---

## 7. Collaboration watch: robustness and judgement

### (a) Why no watch was armed for ~5 h — cause, measured
- Zero `collab-watch.sh` arms (Monitor or background) in any transcript of this project between 2026-12-01 23:00
  local and 2026-12-02 22:13:32 UTC (parsed every `.jsonl` incl. subagents newer than that time).
- watch-gate case (g) DID see it: 245 records "no standing watch lives" that day in 8 sessions
  (`.claude-state/watch-gate.jsonl`), including every
  hour 12-22 UTC.
- It could not hold: this brain wires watch-gate with `"mode": "record"` (`.claude/rules/stop-checks.json:193`)
  since commit 29eee272 (2026-11-24, removal experiment variant B, until 2026-12-08; core template ships
  `"block"`). No reader acts on `watch-gate.jsonl`.
- Secondary (derived): a Stop check cannot fire in an idle session (coordinator idle 16:13-20:56 UTC); the
  events.log NOTE lines carry no timestamp, so arm times are readable only from transcripts (missing measurement).
- **Cause:** the only carrier of "a standing watch lives" was switched to record during an experiment with no
  substitute carrier and no reader of its record. Class F7.

### (b) Monitor expiry — what is lost or delayed
- On expiry the Monitor ends its command; `repo-activity-watch.sh` exits when its parent is gone
  (watch.sh:196-199). Until re-arm nothing polls: **delay** = expiry → re-arm.
- Cursors kept events across tonight's 45-hour gap (comments of 11-30/12-01 and 12-02 re-delivered at the 22:13
  arm) → **delayed, not lost**, measured.
- **Loss paths (derived, not observed tonight):** (1) one cursor per group across kinds: a failed comments call and
  a succeeded runs call move the cursor past the unread comments; (2) `per_page=50` comments without paging +
  newer runs timestamp → comments 51+ skipped (tonight 43 since cursor, under the cap — measured); (3)
  `--limit 50` on runs/merged after a long gap; (4) PR review objects are never polled.

### (c)-(e) Proposals

| # | Proposal | Cause addressed | Mechanism | W exposure → negative control | Cost | Mark |
|---|---|---|---|---|---|---|
| P1 | A duty never rides only on a record-mode check | (a) F7 | stop-dispatcher: a `record` check whose template mode is `block` needs `reader:` in stop-checks.json; session start (`gate-health.py`) prints "record-mode check X: N records in 24 h, reader Y" and C7 reads it weekly. For the experiment: exempt watch-gate (g) (D3). | W6/W3: fixture with watch-gate in record + 3 records → start line names it; must NOT print with 0 records | small; start +1 file read | **recommend** |
| P2 | Watch heartbeat + timestamped log | (a),(b) unmeasurable arm/gap | collab-watch.sh writes `heartbeat.json` {pid, session, ts} each round and prefixes events.log lines with receive UTC; session start prints "watch gap: N h while sessions lived" (C7 source) | W7: heartbeat older than 2 rounds = dead even if pid alive (pid reuse; `repo-activity-agentbrain.pid` from 2026-10-05 still lies in the dir — measured); must NOT flag when no session lived | negligible | **recommend** |
| P3 | Lossless per-kind cursors + reviews as a kind | (b) loss paths | cursor per (repo, kind); advance only when the call succeeded AND the page was not full (else page on); a failed call prints `WATCH-ERROR <repo> <kind>` and keeps that cursor; add `pulls/{n}/reviews` (or GraphQL reviews) as kind `review` | W5/W10: fixture comments-call 502 + runs newer → cursor of comments unchanged and an error line; fixture 120 comments → all 120 emitted; must NOT emit duplicates on re-arm | +1 call/round per repo with open PRs (reviews) — budget guard already exists | **recommend** |
| P4 | Data-ranked priority, not free triage | (c) noise: of 1090 log lines 368 SESSIONS/OVERLAP, 141 PUSH (mostly own), 115 own comments vs 132 by the other party (measured) | rank table in data (`collab-watch.json` → `ranks`), applied by `inbox.cjs ingest`: **P1** other party's verdict with blocking finding / changes requested on an own item, a request addressed to self, a train/merge condition now met except own step (C5 rule live); **P2** other party's comment/review without blocking verdict, CI-RED on an own head or main, first OVERLAP of a pair; **P3** other party's merge/push, MERGED; **none (auto, reason logged)** own comment carrying own instance key, own push, SESSIONS identical to the previous, OVERLAP identical to one < 1 h old. Agent may raise, never lower, a rank (lowering needs a reason line). | W8/W4: must NOT auto-none a comment by the own *login* without the own *key* (the operator's other machine); must NOT P1 "0 findings" or "earlier finding fixed" (the false-hold shape of #737); must P1 a verdict "changes requested" in a review object (P3) | small; one table | **recommend** |
| P5 | Inbox fail-closed and independent of the watch having run | (a) W6, inbox gaps | `inbox.cjs --stop` on exception → block "inbox unreadable: <err>"; unreadable events.log → block; `itemsOf` also takes `#discussion_r` and review URLs; at session start `ingest --github-since <inbox cursor time>` reads the C0 comment/review sources directly, so an unwatched period still fills the inbox | W5/W6: fixture missing events.log → block, not pass; fixture with no watch run but 3 GitHub comments since cursor → 3 items; must NOT block on an empty, readable log | start +2-3 REST calls | **recommend** |
| P6 | Every cut is counted (generalises #738's BATCH 8) | F4; #738's threshold is a guess fitted to tonight | every watch notification ends with `events <a>-<b> of events.log (<n> lines)`; every capped reader prints "k of n" (pr-ball today prints `found[:6]` silently — fix there, and add the idiom to #722's idiom lint: a slice/`head -n`/`--top` in a reader without an "of" count) | W10: pr-ball fixture with 33 moves → "6 of 33"; must NOT print a cut line at ≤ cap | trivial | **recommend** |
| P7 | Planning after triage: one worklist, three horizons, no duplication | (d), F1/F3 | `inbox.cjs list` orders P1 by "blocks a merge/train/other party" then age; each P1/P2 item must leave the session with exactly one of: `done`, a ledger id (outlives the session; owner = party, due = C4 class), a request file to the other party, or a claim by a named live session (SendMessage). Stop check at session close (extend INBOX): a P1/P2 item without one of these holds the close. Horizons: inbox = hours (events), ledger = days (obligations), weekly check = population audit reading both — it never creates inbox items, only ledger rows and requests. Builder rule: the item's PR author party builds findings on its PR unless the finding names another builder (working rule "one finding, one builder"); a session hands to another own session only via claim + SendMessage, never by a line in its reply. | W4: "handed to X" counts only with the artifact (ledger id exists, request file exists, claim recorded); must NOT hold a close for P3/none items or for an item marked done with its comment URL | small | **recommend** |
| P8 | A review "asked" means a request record, not a mention | incident-2 class (F1/W1) | `pr-ball` and C1 use `own_open_requests`-style parsing (request file, `next:`, PR in description/table) instead of `own_named_numbers` | W1/W8: own note naming #N → still "no review asked"; must NOT flag a PR named in an open request file | trivial | **recommend** |
| P9 | Poller outlives the Monitor; the Monitor only tails | (b) delay on expiry | collab-watch pollers run detached (background, parent = the session process, not the Monitor shell); the Monitor tails events.log from a byte offset; expiry then loses no polling, re-arm re-tails | W6: fixture: Monitor killed → heartbeat continues; must stop when the session process ends (no orphan pollers — budget) | medium (process model change) | optional |
| P10 | Bootup PR query fails loud | F4/W5, measured 502 2/3 | page `first: 25`, retry 2× with backoff; on final failure print "PR moves NOT checked: <gh error>" instead of silence | W5: fixture empty stdin → NOT-checked line; must NOT print on a valid empty search | trivial | **recommend** |

Dropped as tonight-fitted: a rule "after 23 comments read events.log" (→ P6, any cut), "macOS check at train head"
(→ C5, any stage met except own step), "#738 threshold 8" (→ P6), "watch for the collaborator's login" (→ P4 by party
and key, any login).

**Top 3 watch proposals:** P1 (a duty never rides only on a record-mode check; exempt watch-gate (g) now),
P3 (lossless per-kind cursors + reviews polled), P5+P4 together (inbox fail-closed, fed from GitHub at start,
ranked by data).
