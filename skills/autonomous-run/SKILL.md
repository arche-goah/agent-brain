---
name: autonomous-run
description: Time-boxed autonomous work run ("arbeite die naechsten 2 h selbstaendig durch" / "work through the next 2 h on your own") — fix the reserve pool up front, arm the watchdog WITH a deadline, set ScheduleWakeup after every step, finish at REMAINING 0 (or earlier only via the explicit "pool empty" or "BLOCKED" report) and report the measured time evidence. Use when the operator orders a run over a DURATION ("zieh das 2h durch" / "push it through for 2h", "arbeite n minuten/stunden autonom" / "work n minutes/hours autonomously", "/loop <auftrag>" WITH a stated duration — a bare "/loop <auftrag>" is asked for its duration first and starts no run). NOT for normal orders — there the rule is order done, then check-in.
---

# Autonomous Run (time-boxed)

> **Why this skill exists:** a time-boxed run that ended long before its time was up
> (why: Evidence, 2026-08-02).

## Distinction — which mode applies?

| | **Normal operation (default)** | **Autonomous run** |
|---|---|---|
| Trigger | any normal request | the operator names a **DURATION** ("2h autonom" / "2h autonomously", "arbeite n min durch" / "work through n min"), also as `/loop <auftrag>` with that duration — a bare `/loop <auftrag>` is asked for its duration first (hard gate 1) and starts no run |
| End | **order done → check-in with the operator** | **when the time is up** (`remaining` = 0) — or earlier ONLY through the explicit "pool empty, time was still left" report (step 4) or the BLOCKED end (hard gate 6) |
| Tasks | exactly the order | the order **+ the reserve pool agreed up front** |
| Deriving own follow-up tasks | **no** | yes, but ONLY from the pool |

⚠ **Without a stated duration it is NOT a time-boxed run** — unless the operator's explicit
word makes it a List run (table below; "autonomous" is such a word, so no duration is asked
then). When neither holds and in doubt, ask — do not assume.

## The mechanisms (and what each one CANNOT do)

| Mechanism | What it does | Limit |
|---|---|---|
| **`/loop <auftrag>` without interval** | self-paced mode: I schedule myself again after every turn | knows **no total duration** — only intervals |
| **`ScheduleWakeup`** (tool) | **THE continuation mechanism.** Wakes me up again with the same `/loop` prompt; `stop:true` ends it | lives IN the session — if the session dies, the alarm dies |
| **`core/scripts/loop-watchdog.sh`** | external guard: reports silence **and** an exceeded deadline; tracks start/deadline; `disarm` prints the **measured time evidence**. `arm`/`beat`/`core-done`/`disarm` are plain file writes and run anywhere; the periodic `check` needs an OS scheduler that the INSTANCE sets up (launchd on macOS, Task Scheduler on Windows, cron on Linux) calling `core/scripts/loop-watchdog.sh check` every few minutes — without that scheduler the guard is a state file, not a watchdog — but a state file a crashed run left armed is named at the next session start (`status --brief`, with the disarm command). The alert is a macOS notification plus a log line; on Windows/Linux only the log line lands | **reporter, not a motor** — restarts nothing |
| **`/schedule`** (built-in) | cloud routine at a fixed time / once at a later time | different use case: "start at X", not "run for n hours" |
| **`/loop 20m <cmd>`** | fixed interval | ⚠ **`2h` here would be the INTERVAL, not the runtime** — the most common mix-up |

**Mnemonic:** `ScheduleWakeup` keeps me running, the watchdog notices when I no longer
do, and the deadline lives in the watchdog state. None of them replaces the others.

## ⭐ The duration is a MINIMUM limit, not a cap (operator directive 2026-08-02)

**The core order beats the clock — in both directions.**

| Situation | Behavior |
|---|---|
| Core done **before** expiry (40 of 60 min) | work the **reserve pool** for the remaining 20 min |
| Time up, core **still open** (30-min order, core needs 45) | **push through until the core stands.** The reserve-pool question never arises. Effectively like a normal order that takes longer |
| Core done **exactly** at expiry | end |
| **No reserve pool agreed**, core done early | report and stop — invent nothing (order fidelity #3, `core/rules/working-rules.md`) |
| **No duration named**, only tasks ("push R3-R6 through") | **not an autonomous run** — normal mode: do the order, then check in (hard gate 1). No pool, no wakeup loop |
| **List run** — a task LIST plus the operator's explicit word that the agent continues without them ("I'm away", "work the list alone", "autonomous" / the instance language's word for it — that word IS the explicit word, ask no duration; whether it also switches the mode: step 1); without that word the row above applies and hard gate 1 stands. A skill with its own list loop needs the same word | wakeup yes (a forced turn end arms `ScheduleWakeup`), pool **no**, end of the WORK = list empty or BLOCKED (hard gate 6, with its reconnect watcher): a prose report whose end line is `LIST EMPTY: <the order, how measured>` or `BLOCKED: …` (the idle gate's tokens; the pool is the ordered list, never the rest of the ledger — Order Fidelity #3 — plus the AI's own open session-start findings, which the gate counts in every run), the wakeup loop stops, armed watches stay armed — the MODE ends only when the operator ends it, asks interactively themselves, or closes the session (hard gate 7); watchdog armed with a silence limit, no deadline; a skill with its own list loop points here instead of defining its own continuation |

⚠ **Never stop just because the minimum time is reached.** The number says "autonomous
for at least this long", not "stop then".

**Mechanically secured:** `core-done` marks in the watchdog state that the core order
stands. The deadline alarm fires **only** on *time up AND core done AND still running* —
with the core still open it stays silent on purpose, because overrunning is correct
there. `remaining` in that case explicitly says "CORE STILL OPEN: KEEP WORKING
(duration is a floor, not a ceiling)".

## Procedure

### 1. Before the start (with the operator, once)
- Record **order + duration**.
- **Discuss the reserve pool** and write it down in the run's plan document (an instance
  may carry its own pool template; the four admission criteria below are the contract).
  Admission only if ALL four hold: documented as open · doable without operator/hardware ·
  no pending operator decision (there: only measure/prepare) · same order space.
- Clarify the **approval frame**: what I may write/change, what stops the run.
- **Settle the MODE while the operator is there.** The run needs the mode (hard gate 7), and an order that fires this
  skill does not always switch it. The core's words are English (`docs/run-modes.md`, "Switching"); every other language
  needs the instance's `on_patterns`. A duration without such a word switches nothing ("work through the next 2 h on
  your own", "push it through for 2h"). With `mode_confirm: true` in `.claude/rules/autonomous-patterns.json` a mode word
  opens the mode-confirm question instead of switching, and until that is answered the mode
  stays interactive and the autonomous gate holds every call but reads. So ask the mode-confirm question at once, as
  the first call; nobody there to answer it = the run has not started, and the reply says so.

### 2. Start
```
core/scripts/loop-watchdog.sh arm <name> 30 <runtime-minutes>
```
The third number is new and is the core: **without it, nobody knows when the time is up.**

### 3. After EVERY work step (phase, task, tool)
```
core/scripts/loop-watchdog.sh beat        # prints REMAINING automatically
```
- **Persist** the result (runlog/plan status), so that an abort costs at most one step.
- **Set `ScheduleWakeup`** when the turn ends — with the same `/loop` prompt verbatim.
  Without the wakeup the run ends silently, exactly like on 2026-08-02.

### 4. Keep working while REMAINING > 0
Order: **main order → reserve pool (ordered before derived)**.
⚠ **An empty task list is NO reason to stop while time is left** — go through the pool
first. If that too is empty: report and stop (order fidelity, Auftragstreue #3), but
then **explicitly as "pool empty, time was still left"**, not as "done".

### 5. Finish — only when the core stands AND (minimum time up OR no pool left)
```
core/scripts/loop-watchdog.sh core-done   # as soon as the CORE ORDER stands
core/scripts/loop-watchdog.sh disarm      # PRINTS THE TIME EVIDENCE
ScheduleWakeup(stop: true)
```
The `disarm` output is the evidence that belongs in the report:
`disarmed: '<name>' ran 08:49 -> 10:49 = 120 min`.

## Hard gates

1. **No duration named → no time-boxed run** (normal mode, check-in at the end) — except the
   List run, which needs the operator's explicit word instead of a duration.
2. **No reserve pool discussed → do not start** (otherwise the run drifts).
3. **A turn ends without `ScheduleWakeup` → the run is dead.** Set it at every turn end that is not the end of the
   work, with the `/loop` prompt; a run without `/loop` passes its order in one sentence plus the plan document's path.
   It keeps the run alive, it does not allow the end: which lines end a turn stands in the header of
   `helpers/autonomous-idle-gate.cjs` (gate 5).
4. **Times in the report ALWAYS from `disarm`/`remaining`**, never estimated.
   (why: Evidence, 2026-08-02)
5. **Do not finish because the work feels done** — the run ends at `remaining` = 0, or
   earlier ONLY through the explicit "pool empty, time was still left" report of step 4
   (that is order fidelity #3 applied inside a time-boxed run, not a contradiction of it),
   or through the BLOCKED end below. Nothing else ends it. Which lines end a turn, and what each must
   show, stands in one place, the header of `helpers/autonomous-idle-gate.cjs`. A `HAND STEP:` is a BLOCKED
   end (gate 6, `disarm --blocked` included): the other open items are worked on or named first. Ending is the WORK's end, never the
   session's or the run mode's.
6. **BLOCKED end — items remain, none can run** (coherence finding 2026-09-18): every
   remaining item, main order and pool alike, depends on a defined path that is
   interrupted, and restoring it needs the operator (a `/mcp` reconnect, a device, a
   decision). Waking up every few minutes to find nothing doable only keeps the watchdog
   green; building a substitute path is gated (working-rules, Mechanism Discipline). So:
   report `BLOCKED: <path> — <what restores it, who>` with the remaining items, arm a
   watcher on the path itself (the instance's reconnect or link waiter) so the run can
   resume when it comes back, then `disarm --blocked "<path> — <what restores it, who>"` and
   `ScheduleWakeup(stop: true)`. A plain `disarm` would switch the only away-channel off;
   `--blocked` sends the reason through it (the instance's `issue_repo`) and then ends the run.
   The reconnect waiter refuses a server with no boot stamp on disk (end BLOCKED without it and say so) and gives up
   after 1800 s by default: with nobody there, pass a timeout that covers the absence and re-arm it when it times out.
   **Resume after BLOCKED** (the watcher fires, or the next session or wake reads the
   report): first re-measure the blocker itself — is the path really back? Still down:
   stay blocked, say so, re-arm a watcher that timed out, nothing else. Back: re-read the plan document, `arm` again with
   the remaining minutes of the original duration (from the `disarm` evidence), and
   continue with the next open item — main order first, then the pool, which is not
   extended on resume.
7. **Never wait on a prompt** (operator decision 2026-10-18). A permission prompt halts
   the run until someone clicks. Issue only what passes without one; an action that may
   raise one (not surely in the allow list, or prompted or refused before) and every
   question for the operator go into the question ledger (`node core/helpers/question-gate.cjs add "<question>" --about "<context>"`, file `.claude-state/open-questions.json`) and reach the operator bundled
   in the report — no interactive question mid-run, and none at the seeming end either:
   the report is prose (what is done, the collected questions with a recommendation, where
   they are filed). **What counts as autonomous** (operator decision 2026-10-19): the
   operator ordered it in WORDS — a duration, or the explicit word of the List-run row —
   and it lasts until they end it, ask interactively themselves, or close the session
   (`session-close` ends it). An armed watch ALONE (a standing `collab-watch`, a ci-watch
   after a push) is not autonomous mode: permission-prompt actions still wait for the
   report there (`collab-watch`, "Never wait on a prompt"), but a decision for the operator
   is asked interactively with clear options, as always.
   **Carrier:** `helpers/autonomous-mode.cjs` reads the mode from the operator's newest prompt
   (their words: `.claude/rules/autonomous-patterns.json`). While it holds, `stoppen-gate`
   asks for the ledger instead of the question tool — the report carries one line
   `⚙ autonomous: <n> question(s) in .claude-state/open-questions.json` — and `open-items-gate` takes the order as
   the go-ahead.

## Read time, do not compute it

Times come from `date`, `git log --date=format:'%H:%M:%S'` or the watchdog —
**not** from debug output of other machines (the TD Windows timestamps led to a
self-assessment that was off by one hour on 2026-08-02).

## Evidence

The incident behind this skill. It stays with the skill so the rules keep their measured
reason; the text above carries only pointers.

2026-08-02 — why this skill exists:

> **Why this skill exists (incident 2026-08-02):** The operator ordered "komplett autonom
> durchziehen fuer 2h" ("push through completely autonomously for 2h"). What actually ran
> was **54 minutes** (08:49–09:43, proven by commit timestamps) — then the phase list was
> done, I disarmed the watchdog and reported, although the reserve pool still carried
> four items.
> **Three causes, all mechanical:** (1) `ScheduleWakeup` was never set, although it was
> in my own plan — so there was no continuation mechanism at all; (2) the watchdog is a
> **reporter, not a motor** and was wrongly treated as the safety net; (3) nobody knew
> the deadline — neither script nor loop knew when the "2h" would be up. The times in
> the report were **estimated, not read off**.

- **2026-08-02 — hard gate 4, times read off.** (On 2026-08-02, "10:15/10:45" was reported; reality was 09:15/09:43.)
