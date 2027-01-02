#!/usr/bin/env node
/**
 * Stop hook: while the operator's autonomous order runs, a turn ends only in one of the run's own
 * end forms — never idle.
 *
 * WHY (measured 2026-10-28 on the macOS instance): after the order "if anything is left, then
 * autonomously", the session ended 53 turns; 14 of them were followed by more than five idle minutes,
 * 264 minutes in all, the longest 47. Each turn closed on a status report while own items stayed open;
 * only a CI watcher, a peer message or the operator woke it again. The operator: "open with you, but
 * you are not working on it — why exactly?" and "several times, right? you paused long". Skill
 * autonomous-run already says it (list run: a forced turn end arms ScheduleWakeup; the work ends only
 * when the list is empty or BLOCKED) — but nothing carried that rule when the skill was not loaded, and
 * the instance's own-open gate judged WORDING (its phrases missed "still with me, not started") and let
 * any running waiter count as continuation, although a CI watch continues nothing but its PR.
 *
 * So this gate judges STATE, not wording. THE END LINES - the one statement of what ends an autonomous turn; every
 * other passage (skill autonomous-run, docs/run-modes.md, rules) points here. In autonomous mode (autonomous-mode.cjs)
 * the turn may end only:
 *   - with a line `BLOCKED: <item> — <what restores it, who>` (every item left is blocked; the item named by a handle,
 *     the restorer not empty - since 2026-12-08, see bareBlocked), or
 *   - with a line `HAND STEP: <what the operator does>`, judged as a BLOCKED line is: the list measured, every other own
 *     item named (since 2026-12-17; until then it passed with ordered work open and unnamed), or
 *   - with a line `POOL EMPTY: <how it was measured>` (nothing left to do), or `LIST EMPTY: <the order, how measured>`
 *     for an ordered list, or
 *   - with a line `RUNNING: <item> — <what runs, how its end arrives>` (the item is being worked right now by a
 *     background run: one THIS turn started - a Bash/PowerShell or Agent call with run_in_background, a command the
 *     harness moved to the background itself, a Monitor, or a
 *     SendMessage that resumed an agent - or one an earlier turn started that has not reported its end (since
 *     2026-12-10). It counts like BLOCKED, also for naming a released entry; with no live run it does not count. Why (2026-12-07, macOS instance): with no form of its own, running work
 *     was written as BLOCKED and the operator read a false state ("is it coming and running, or is it BLOCKED?").
 * The tokens are fixed and language-neutral; the text around them is the instance's language.
 * Neither a ScheduleWakeup nor a running waiter counts (since 2026-10-29, see judge()): a wakeup while own
 * work is doable now is the same idle stop under another name, and a waiter wakes the session for its own
 * event only. The skill autonomous-run sets a wakeup at every turn end but the last - it keeps the run alive, it does
 * not end the turn. (This list named the wakeup as a third end form until 2026-11-02; measured that day on the
 * Windows instance: a turn ended on a wakeup alone, trusting this header, and was blocked.)
 * Every end line is a claim about the list, so the same turn must have MEASURED the list:
 * a call of `core/scripts/open-items.py`, or of an instance command named as data
 * (`own_items_commands`, regexes, in .claude/rules/autonomous-patterns.json). Measured 2026-10-28 on the
 * macOS instance: a turn ended on "BLOCKED: waiting on the CI watchers, the peer, the operator" while the
 * session start listed 16 own items; the line was the AI's recollection that "its strand was empty",
 * never read against the list — the operator: "so everything is done on your side? or why did you stop?"
 * Fails open on unreadable input.
 *
 * INTERACTIVE, for released work (operator decision 2026-11-02 on the macOS instance, question tool): the same
 * state check holds outside the autonomous mode, but only for own work the operator RELEASED in this session.
 * Measured the same day: an interactive turn closed on "Next: package A …" while the operator had released that
 * plan in the session; the word-pattern gates missed the sentence, and the operator is against more word lists.
 * Released = an OPEN entry of a registered ledger (.claude/rules/ledgers.json) whose last exit is `ai-does-it`
 * and which carries `released: "<the operator's words>"` — and those words stand in one of the operator's own
 * messages of THIS transcript (a prompt, a message typed mid-turn, a question-tool answer). A quote the agent
 * invents releases nothing. Since 2026-12-07 the operator's work-through order releases without that line: an answer
 * to the agent's offer to work its own items, a go-ahead or a go-ahead for a part ("only core ..."), releases the
 * `ai-does-it` entries of that part (see workThroughOrders()). A release is superseded once the operator writes, after it, a message of their own
 * that names neither the id nor the release words (operator decision 2026-11-10 after the alpha evaluation; see
 * superseded()). With such an entry open, the turn may end only:
 *   - with an AskUserQuestion call in this turn, or a line `HAND STEP: <what the operator does>`, or
 *   - when every released entry is named by its id in a `BLOCKED: <id> — <what restores it>` line (or a RUNNING line
 *     over a live background run), after
 *     measuring the list (as above). A running waiter is no end, even with its condition named (operator,
 *     2026-11-02: while a waiter waits 15 minutes there is always something to work on): it explains why ONE
 *     item waits, and that item then stands in its own BLOCKED line.
 *   Many ids are named at once by a list file (since 2026-12-12, see listRefs): `BLOCKED: `<absolute path>` (<count>) —
 *   <what restores them, who>`, the file written in this turn with exactly <count> ids; the hold that asks writes it.
 * It holds once per turn: the re-issue after its block (stop_hook_active) passes. Autonomous behaviour unchanged.
 * Fixture: scripts/test-autonomous-idle-gate.sh.
 *
 * Frequency design: no cooldown on purpose. The trigger is a state, not a turn: the autonomous mode is on
 * (an operator order in words), or released work stands open interactively. Outside both it never
 * blocks. In the autonomous mode every stop is judged, the re-issue included, because the demand is
 * one line plus one reading command; interactively it holds once per turn (stop_hook_active). A
 * quiet period would bring back the measured case it was built for: idle stops minutes apart while
 * own work stays doable.
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list
const { segments, commandWords, plainWrappers } = require('./shell-segments.cjs');
const { autonomousMode, answers, promptText, HOOK_ECHO: PROMPT_ECHO } = require('./autonomous-mode.cjs');
const { transcriptLines, isTranscriptRecord, isNotification, isSkillExpansion, isTypedSkill, typedCommand, isAgentOrigin, queuedHumanPrompt, operatorWords, FRAMES, LOCAL } = require('./turn-kind.cjs');
const { closeOpenEnds } = require('./close-stamp.cjs');
const { newestExitKind } = require('./ledger-exit.cjs');

// LIST EMPTY (2026-11-02, coherence register P0-1): a list run ends when the ORDERED list is done -
// Order Fidelity #3, an empty list is a success, not a reason to take the rest of the ledger as the pool.
const END_LINE = /^[ \t>*_`-]*(BLOCKED|POOL EMPTY|LIST EMPTY|RUNNING):\s*\S/m;
const RUNNING_LINE = /^[ \t>*_`-]*RUNNING:\s*\S/;
const BLOCKED_LINE = /^[ \t>*_`-]*BLOCKED:\s*\S/;
/** The text an end line is read from: a RUNNING line counts only over a background run that is alive (turnOf). */
const effective = (text, started) => (started ? text : String(text || '').split('\n').filter((l) => !RUNNING_LINE.test(l)).join('\n'));
/** The lines that name an item as not workable now: BLOCKED, and RUNNING when a background run stands behind it. */
const namingLines = (text, started) => String(text || '').split('\n').filter((l) => BLOCKED_LINE.test(l) || (started && RUNNING_LINE.test(l)));
/** A tool call that starts work running past the turn: a background shell or agent, a Monitor, a workflow (always in
 *  the background), a resumed agent. */
const startsRun = (b) => b.name === 'Monitor' || b.name === 'Workflow' || b.name === 'SendMessage'
  || ((isShell(b.name) || b.name === 'Agent') && b.input && b.input.run_in_background === true);
/** A run that only observes: a persistent Monitor, or a watcher script (collab-watch, ci-watch, watch-pr, wait-link ...)
 *  as a Monitor or in the background. It carries a RUNNING line, but nothing dies when it stays silent (keepWatchdog). */
const WATCHER_SCRIPT = /(?:^|[\s"'/\\])(?:[\w-]+-watch|watch-[\w-]+|wait-[\w-]+)\.sh\b/;
/** A part of a chained command that runs something else than a watcher (`./build-all && bash ci-watch.sh ...`): that
 *  command works. Any program counts except the ones that only prepare, print or read (review of #1199: a list of runners
 *  missed every other program); what stands behind a pipe filters. */
const NO_WORK = /^(?:cd|pushd|popd|echo|printf|export|unset|set|shopt|source|\.|:|true|false|exit|return|break|continue|for|case|esac|done|fi|\}|\)|test|\[{1,2}|\]{1,2}|sleep|wait|kill|trap|read|local|date|pwd|ls|cat|head|tail|wc|grep|rg|sed|awk|jq|tr|cut|sort|uniq|diff|find|stat|mkdir|touch|rm|cp|mv|seq|command|which|pgrep|ps|ping|git|gh)(?:\.exe)?$/i;
const LIMITS = /\b(?:nice(?:\s+-n)?\s+-?\d+|timeout\s+(?:-\S+\s+)*\d\S*)\s+/g;   // `nice -n 19 <program>`: the program counts
const runsWork = (cmd) => {
  const seps = [];
  return segments(cmd.replace(/\\(?=\w)/g, '/').replace(LIMITS, ''), seps).some((seg, i) => seps[i - 1] !== '|'
    && commandWords(plainWrappers(seg)).some((w) => !NO_WORK.test(w.replace(/^.*\//, '')) && !WATCHER_SCRIPT.test(w)));
};
const observes = (b) => {
  const cmd = (b.input && b.input.command) || '';
  return (b.name === 'Monitor' && b.input && b.input.persistent === true)
    || ((b.name === 'Monitor' || isShell(b.name)) && WATCHER_SCRIPT.test(cmd) && !runsWork(cmd));
};
/** The result of a SendMessage that reached an agent of this session; a message to another session starts no work here.
 *  The field is unescaped only in the harness's own JSON, never in a quoted message. */
const AGENT_RESUMED = /"resumedAgentId":"|^\{"success":true,"message":"Message queued for delivery to /;
/** The id a start's result gives its run; a notification can name the run by it alone (a resumed agent). */
const RUN_ID = /(?:"resumedAgentId":"|queued for delivery to |\bagentId: |\bwith ID: |\bTask ID: )([\w-]+)/;
/** A notification that a run ended: its task id, its tool-use id (absent on some), its last status. */
const RUN_END = /<task-id>([\w-]+)<\/task-id>(?:(?!<\/task-notification>)[\s\S]){0,900}?<status>(?:completed|failed|killed|cancelled|stopped|expired|timeout)/;
const HOOK_ECHO = /^Stop hook feedback:/;
/** The tool result of an Agent call the harness started in the background on its own. */
const ASYNC_AGENT = /^Async agent launched\b/;
/** The first text of a tool result: its string content, or the first text block of an array (the harness shape). */
const firstText = (r) => typeof r.content === 'string' ? r.content
  : Array.isArray(r.content) ? ((r.content.find((x) => x && x.type === 'text') || {}).text || '') : '';

// A BLOCKED line names its object (measured 2026-12-03/04 on the macOS instance): an item the operator ordered was
// deferred inside a bucket line "BLOCKED: remaining own items — ... drafts (<three items>) need you in the conversation",
// and another ended "BLOCKED: next step is the PR ..., once the check is done" with no item at all - the gate checked
// that the line existed, never what it blocked. The form stays the one this gate asks for,
// `BLOCKED: <item> — <what restores it, who>`: the item carries a handle (an id, a path or file, a PR or issue number,
// a version, a code name in backticks) and the restorer is not empty. A reason alone, or a bucket, is no blocker.
const BLOCKED_SEP = /\s[—–-]\s/;
const HANDLE = new RegExp([
  /#\d+/.source,                                          // PR or issue: #12, repo#12
  /(?:^|[\s(])(?:~|\.{1,2})?\/[\w./-]+/.source,           // a path from the root, home or here
  /[\w.-]+\/[\w./-]+\.[a-z][a-z0-9]{0,4}\b/.source,       // a relative path to a file
  /\b[\w-]+\.[a-z][a-z0-9]{1,4}\b/.source,                // a file name: settings.json
  /\b[0-9a-f]{7,40}\b/.source,                            // a commit or finding id
  /\b[a-z0-9]+(?:-[a-z0-9]+)+\b/.source,                  // a kebab id: pkg-b, open-items-2026-11-23
  /\bv?\d+\.\d+\.\d+\b/.source,                           // a version: 2.1.8
  /`[^`\n]+`/.source,                                     // a code name
].join('|'));

/** The BLOCKED line without its object: no `<item> — <restorer>` form, no handle in the item, or no restorer. */
function bareBlocked(line) {
  const body = line.replace(/^[ \t>*_`-]*BLOCKED:\s*(?:\*\*)?\s*/, '');
  const sep = body.match(BLOCKED_SEP);
  if (!sep) return true;
  const item = body.slice(0, sep.index);
  const why = body.slice(sep.index + sep[0].length);
  return !HANDLE.test(item) || !/\w/.test(why);
}

// A LIST FILE names many ids in one line (operator 2026-12-12, question tool, "Zusammenfassung bauen (Recommended)"):
// a closing message carried about 90 ids to pass this gate, none of them acute for the operator. The record carries the
// ids, the reply one line: BLOCKED: `<absolute path>` (<count>) — <what restores them, who> (or RUNNING over a live run).
// The file counts only when it exists, was written in this turn (mtime at or after the turn's opening record) and holds
// exactly <count> ids; a failing list holds the turn (listFault). The hold that asks for names writes the file itself.
// The reference stands in the line's item position, right after `BLOCKED:` / `RUNNING:` - an absolute path with a
// count further on is prose, not a list (Windows review of #1008: an incidental `/var/log/x.txt (3)` held a valid end
// line). A path with a space stands in backticks, the form the hold offers (a brain root under `C:\Users\First Last`).
const LIST_REF = /^[ \t>*_`-]*(?:BLOCKED|RUNNING):\s*(?:`((?:\/|[A-Za-z]:[\\/])[^`]+)`|((?:\/|[A-Za-z]:[\\/])[^\s()`]+))\s*\((\d+)\)/;
const listTokens = (s) => new Set(String(s || '').split(/[\s,;]+/).map((x) => x.replace(/^[`*-]+|[`*.:]+$/g, '')).filter(Boolean));
/** The list files the naming lines refer to: [{path, count, ids: Set|null, fault: string|null}]. */
// The one exception to "written in this turn": the list this gate wrote itself for this session (writeList). A turn that
// opens after the hold (a watcher notification, the next prompt) could not pass with it, and a brain that denies the
// agent writes under .claude-state could not refresh it either (macOS instance 2026-12-14: "Missing: a fresh list file",
// the list unchanged, the Edit refused). Its ids still have to cover every open id (namedBy), so an old list names
// nothing new.
const ownList = (root, sessionId) => path.join(root, '.claude-state', `idle-list-${String(sessionId || 'session').replace(/[^\w.-]/g, '_')}.txt`);
function listRefs(named, since, own) {
  const out = []; const start = Date.parse(since || '');
  for (const l of named) {
    const m = l.match(LIST_REF);
    if (m) {
      const ref = { path: m[1] || m[2], count: Number(m[3]), ids: null, fault: null };
      let st; let body;
      try { st = fs.statSync(ref.path); body = fs.readFileSync(ref.path, 'utf8'); } catch (e) { ref.fault = 'missing or unreadable'; out.push(ref); continue; }
      const ids = listTokens(body);
      if (path.resolve(ref.path) !== own && (!Number.isFinite(start) || st.mtimeMs < start)) ref.fault = 'stale - not written in this turn';
      else if (ids.size !== ref.count) ref.fault = `holds ${ids.size} id(s), the line says ${ref.count}`;
      else ref.ids = ids;
      out.push(ref);
    }
  }
  return out;
}
/** Named = the id stands in a naming line, or in a valid list file one of them refers to. */
const namedBy = (named, refs) => (id) => named.some((l) => l.includes(id)) || refs.some((r) => r.ids && r.ids.has(id));
const listFault = (refs) => {
  const r = refs.find((x) => x.fault);
  return r ? `IDLE: the end line names the list ${r.path} (${r.count}), but the list does not count: ${r.fault}. `
    + 'Write the open ids into it in this turn, one per line, and give their number in the line. Missing: a fresh list file' : null;
};
/** The hold writes the ids still open into the session's list file, so the next end needs one line, not every id. */
function writeList(root, sessionId, ids) {
  if (ids.length < 2) return '';
  const p = ownList(root, sessionId);
  try { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, ids.join('\n') + '\n'); } catch (e) { return ''; }  // CHECK-OK: the hold still stands; without the file it asks for the ids by name, as before
  // After `Missing:` on purpose: the stop dispatcher shows only that part (see MEASURE_MISSING).
  return ` - or, for all ${ids.length} at once (written to ${p}), one line BLOCKED: \`${p}\` (${ids.length}) — <what restores them, who> names them all `
    + '(RUNNING in place of BLOCKED while a live background run works them); the list counts in this turn only.';
}

/** The running turn: its final assistant text and whether it called ScheduleWakeup. */
function turnOf(tp) {
  let lines;
  try { lines = transcriptLines(tp); } catch (e) { return null; }
  let text = ''; let wake = false; let asked = false; let ans = ''; let cmds = []; let prev = null; let lastUserIsNotification = false; let since = '';
  let opener = '';   // the user record that opened the turn (see ownEventsOnly)
  let lastEndText = ''; let lastEndAt = 0; let said = 0;   // its text, and how many calls of the session it already knew
  const askIds = new Set();
  const watchers = new Set();   // ids of calls that only observe
  const agentIds = new Set();   // ids of Agent calls: only their result can report an async launch (Windows review of #1016)
  // Every command of the session in order, with its time: an earlier measurement can still stand (see judge).
  const all = [];
  // Every background run of the session, by the id of the call that started it: {at: line of the start, works: not
  // observes(), said: its start's result, end: line where it was refused or stopped}, and the lines where a notification
  // reported an end, by tool-use id or task id. A call is no run: what a RUNNING line stands on is a run ALIVE when the
  // line was written (review of #1187: a start refused or stopped in the same turn carried the line, and since that run
  // was dead for the guard as well, the turn ended idle over nothing with no alarm).
  const runs = new Map(); const endAt = new Map(); const stops = new Map(); let textAt = 0;
  lines.forEach((line, i) => {
    const m = line.match(/<tool-use-id>(toolu_[A-Za-z0-9]+)<\/tool-use-id>[\s\S]{0,800}?<status>(completed|failed|killed|cancelled|stopped|expired|timeout)/);
    if (m) endAt.set(m[1], i);
    const k = line.includes('<status>') && line.match(RUN_END);
    if (k) endAt.set(k[1], i);
  });
  const endedBy = (id, r, i) => r.end < i || endAt.get(id) < i || (endAt.get(r.task) > r.at && endAt.get(r.task) < i);
  const alive = (i, need) => [...runs].some(([id, r]) => r.at < i && (!need || r[need]) && !endedBy(id, r, i));
  for (const [i, line] of lines.entries()) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    const msg = d.message;
    if (!msg || !isTranscriptRecord(d)) continue;
    if (msg.role === 'user') {
      const c = msg.content;
      const t = typeof c === 'string' ? c
        : Array.isArray(c) && !c.some((b) => b && b.type === 'tool_result') ? c.map((b) => (b && b.text) || '').join('\n') : null;
      // Every new user record that is no tool result starts a turn — an operator prompt, a
      // notification or a peer message alike: each of them is a turn that can end idle.
      // A notification that lands AFTER the turn's closing text (a watcher's event between the reply and the Stop
      // check, measured 2026-10-31 on the macOS instance: four loops in one evening, each reset the BLOCKED line
      // and the measurement away) starts a turn with nothing in it yet - the turn being judged is the one before.
      if (t !== null && !HOOK_ECHO.test(t)) {
        lastUserIsNotification = /<task-notification>|<cross-session-message\b/.test(t);
        const started = alive(textAt);
        if (text) prev = { text, wake, asked, answers: ans, cmds, since, opener, started };
        // The newest end line of an earlier turn, carried across quiet turns (see judge: a BLOCKED list that still
        // stands). Windows review 2026-11-12: keeping only the turn before let the "Noted" turn of the first quiet
        // event hide the list, so every second event asked for it again; standingMeasurement still ends it on a change.
        if (text && END_LINE.test(effective(text, started))) { lastEndText = effective(text, started); lastEndAt = said; }
        text = ''; wake = false; asked = false; ans = ''; cmds = []; since = d.timestamp || ''; opener = t;
      } else if (t === null) {
        for (const [, a] of answers(msg, askIds)) ans += '\n' + squash(a); // the operator's answers in this turn
        // An Agent call runs in the background without run_in_background on harnesses that launch agents async by
        // default; the tool result says so (measured 2026-12-12 on the macOS instance: "Async agent launched
        // successfully", no run_in_background in the call, the RUNNING line was held as standing on nothing).
        // Bound to the Agent call and to the start of its result: a Read, Bash or agent report that only QUOTES the
        // phrase arms nothing (Windows review of #1016: such a quote armed an id no notification ever ends).
        for (const r of Array.isArray(c) ? c : []) {
          if (r && r.type === 'tool_result' && agentIds.has(r.tool_use_id) && ASYNC_AGENT.test(firstText(r))) {
            runs.set(r.tool_use_id, { at: i, works: true });
          }
          if (!r || r.type !== 'tool_result') continue;
          // A foreground command the harness moved itself (its time limit, auto-background) carries no flag in the call; the
          // result's own field says so (measured 2026-12-22, macOS instance: 460 such commands in its transcripts).
          if (d.toolUseResult && d.toolUseResult.backgroundTaskId) {
            runs.set(r.tool_use_id, { at: i, works: !watchers.has(r.tool_use_id) });
          }
          // A start that was refused never ran, and a stopped run may send no notification: without these two it counted
          // as alive for good (measured 2026-12-22 on the macOS instance over all its transcripts: 2818 starts with no
          // reported end, 829 of them stopped, 199 refused).
          const run = runs.get(r.tool_use_id);
          if (run) {
            run.said = firstText(r); run.task = (run.said.match(RUN_ID) || [])[1] || (d.toolUseResult || {}).backgroundTaskId;
            if (r.is_error || (run.sent && !AGENT_RESUMED.test(run.said))) run.end = i;   // a message to another session starts no run here
          }
          const task = !r.is_error && stops.get(r.tool_use_id);
          if (task) for (const x of runs.values()) if (x.said && x.said.split(/[^\w-]+/).includes(task)) x.end = i;
        }
      }
      continue;
    }
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (b && b.type === 'text' && b.text) { text = b.text; textAt = i; said = all.length; }
        if (b && b.type === 'tool_use' && b.name === 'ScheduleWakeup') wake = true;
        if (b && b.type === 'tool_use' && b.name === 'AskUserQuestion') { asked = true; askIds.add(b.id); }
        if (b && b.type === 'tool_use' && b.name === 'Agent') agentIds.add(b.id);
        if (b && b.type === 'tool_use' && observes(b)) watchers.add(b.id);
        if (b && b.type === 'tool_use' && startsRun(b)) runs.set(b.id, { at: i, works: !observes(b), sent: b.name === 'SendMessage' });
        if (b && b.type === 'tool_use' && b.name === 'TaskStop') stops.set(b.id, String((b.input && (b.input.task_id || b.input.shell_id)) || ''));
        if (b && b.type === 'tool_use' && b.input && typeof b.input.command === 'string') cmds.push(b.input.command);
        if (b && b.type === 'tool_use') all.push({ name: b.name, cmd: (b.input && typeof b.input.command === 'string') ? b.input.command : '', file: (b.input && typeof b.input.file_path === 'string') ? b.input.file_path : '', ts: Date.parse(d.timestamp || '') || 0 });
      }
    }
  }
  const waiting = alive(lines.length);
  const works = alive(lines.length, 'works');   // a background run that does work is alive
  if (!text && prev && lastUserIsNotification) return { ...prev, waiting, works, all, lastEndText: '' };
  return { text, wake, asked, started: alive(textAt), answers: ans, cmds, since, waiting, works, all, opener, lastEndText, lastEndAt };
}

/** A watcher event that reports only this instance's own doing, or the watcher's own state - nothing to act on.
 *  Operator decision 2026-11-05 (question tool, "Beides"), after measuring this gate's holds by the kind of turn
 *  (one brain, 150 transcripts since 2026-10-27): notification turns were held 277 times, 160 of them as idle, while
 *  the long hold chains came after the operator's own prompts. A turn opened by such an event acknowledges and ends;
 *  every other event (a peer's PR, a red CI, a comment without this instance's key) still needs its continuation.
 *  Own = a line naming a branch made on this machine, a comment carrying this instance's key, or the watcher's own
 *  state lines (armed, already armed, skipped, expired). Every <event> line must be one of these. */
const OWN_STATE = /^(NOTE: collaboration watch armed|already armed\b|WATCHER-SKIPPED:|SESSIONS:|\[Monitor expired after\b)/;
function ownEventsOnly(opener, key) {
  const m = String(opener || '').match(/<event>([\s\S]*?)<\/event>/);
  if (!/<task-notification>/.test(opener || '') || !m) return false;
  const lines = m[1].split('\n').map((l) => l.trim()).filter(Boolean);
  if (!lines.length) return false;
  const keyRx = key ? new RegExp(`instance-key:\\s*${key}\\b`) : null;
  return lines.every((l) => OWN_STATE.test(l)
    || /branch is LOCAL in this machine's clone/.test(l)
    || (keyRx && /^COMMENT\b/.test(l) && keyRx.test(l)));
}

/** Everything the operator wrote in this transcript, squashed: prompts, messages typed mid-turn and question-tool
 *  answers — never a notification, a hook echo, a loaded skill, a peer's or the harness's text, frames or pasted
 *  blocks. The same filters as autonomous-mode.cjs promptModes. */
const squash = (s) => String(s || '').toLowerCase().replace(/[\s ]+/g, ' ').trim();
const operatorSaid = (tp) => operatorMessages(tp).map((m) => m.s).join('\n');
/** The same, one squashed entry per operator message, in transcript order: {s, ans} - ans marks a question-tool answer. */
const messages = new WeakMap();   // by the lines they were read from: asked three times per turn end
function operatorMessages(tp) {
  let lines;
  try { lines = transcriptLines(tp); } catch (e) { return []; }
  if (messages.has(lines)) return messages.get(lines);
  const out = []; const askIds = new Set(); let command = '';
  messages.set(lines, out);
  for (const line of lines) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    const queued = queuedHumanPrompt(d);
    if (queued) { out.push({ s: operatorWords(queued.replace(FRAMES, ' ').replace(LOCAL, ' ')) }); continue; }
    if (!isTranscriptRecord(d) || isSkillExpansion(d) || isAgentOrigin(d) || !d.message) continue;
    const msg = d.message;
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) if (b && b.type === 'tool_use' && b.name === 'AskUserQuestion') askIds.add(b.id);
      continue;
    }
    if (msg.role !== 'user') continue;
    // a typed skill: the operator's message is the command, not the author's text after it (`/insights`, 2026-12-21)
    if (isTypedSkill(d)) { if (command) out.push({ s: command }); command = ''; continue; }
    for (const [, a] of answers(msg, askIds)) out.push({ s: a, ans: true });
    const t = promptText(msg);
    command = typedCommand(t) || '';
    if (!t || PROMPT_ECHO.test(t) || isNotification(t)) continue;
    out.push({ s: operatorWords(t.replace(FRAMES, ' ').replace(LOCAL, ' ')) });
  }
  return out.map((m) => ({ s: squash(m.s), ans: !!m.ans })).filter((m) => m.s);
}

/** Open entries of the registered ledgers that the operator released in this session (see the header):
 *  last exit `ai-does-it`, a `released: "<words>"` clause, the words found in what the operator said.
 *  Returns their ids; [] on any unreadable part (fail open). The entry shape is the one open-items.py and
 *  decision-presentation-gate.cjs read: a `- [ ]` line and its indented lines. */
const RELEASED = /\breleased:\s*["„“”]([^"„“”\n]{4,})["“”]/gu;

/** A release is SUPERSEDED once the operator, after the message that released it, writes a message of their own
 *  that names neither the entry's id nor the release words — a new topic. Measured 2026-11-10 (evaluation of the
 *  interactive alpha on the macOS instance): 28 of 36 interactive blocks fell in ONE session, every one on a
 *  release the operator had given at 18:01 and then left for other topics for five hours; the check kept holding
 *  each turn on the old item. A short reply (`ja`, `ok`, under SHORT characters) is no new topic. */
// Windows review of #480: 79 of 80 operator messages on one machine were 12 characters or longer, 36 of them
// question-tool answers carrying " (recommended)" (14 characters alone), so a release lasted about one message. Now a
// question-tool answer never supersedes (it answers the agent's own question, mostly on the work in hand), the
// suffix is cut before the length is measured, and a bare continuation ("please continue") is no new topic either:
// English built in, other languages as data (`continue_patterns` in autonomous-patterns.json).
const SHORT = 12;
const RECOMMENDED = /\s*\(recommended\)/gi;
const CONTINUE_BUILTIN = ['^(?:please\\s+|ok,?\\s+|yes,?\\s+)?(?:continue|go on|go ahead|keep going|carry on|proceed|next)\\b[\\s.!,]*(?:please)?[\\s.!]*$'];
function continuation(root) {
  const list = [...CONTINUE_BUILTIN];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    for (const x of (d && d.continue_patterns) || []) { try { new RegExp(x); list.push(x); } catch (e) { /* skip */ } }
  } catch (e) { /* no data: English only */ }
  return new RegExp(list.join('|'), 'i');
}
function superseded(msgs, quotes, id, cont) {
  let last = -1;
  msgs.forEach((m, i) => { if (quotes.some((q) => m.s.includes(q))) last = i; });
  const idl = String(id || '').toLowerCase();
  return msgs.slice(last + 1).some((m) => {
    if (m.ans) return false;
    const s = m.s.replace(RECOMMENDED, '').trim();
    return s.length >= SHORT && !(cont && cont.test(s)) && !(idl && s.includes(idl)) && !quotes.some((q) => s.includes(q));
  });
}
/** WORK-THROUGH ORDERS: the operator's answer to the agent's offer to work its own items releases them, with no
 *  hand-written `released:` line. Measured 2026-12-07 on the macOS instance: the operator answered the question
 *  "31 own open points ... shall this be the goal of the session?" (option "yes, work through them") with "only core
 *  things, ...", nothing wrote `released:`, and three turns that day ended on a list of own doable items; a second
 *  session the same day measured the same after a typed "work through the open points". An order is an operator
 *  message that answers an offer - a question-tool question whose text or options match the start report's `offer`
 *  or `goahead` patterns, or an assistant text matching `offer` followed by a typed reply - and that is a go-ahead
 *  (`goahead`, or a plain yes) or a go-ahead for a part (`scope`, open-items-gate.cjs; instance words in open-items.json). Returns
 *  [{words, scope}] in transcript order: words = the operator's squashed message (as operatorMessages gives it, so the
 *  release is superseded like a written one), scope = the words after the `scope` match up to the first comma, each
 *  of 4+ letters ([] = every own item). No new word list: the start report's lists decide. */
// A plain yes is a go-ahead only as the answer to an offer, so it lives here, not in the start report's `goahead` list
// (there it would excuse a first reply from its offer). Other languages: the instance's goahead_patterns (e.g. `^\\s*ja\\b`).
const AFFIRM = /^\s*yes\b/i;
// An offer of the own list names a count of own or open items ("2 own open points ...", "31 own open points", "2 items are
// mine"); the core's own words, an instance adds none here.
const LIST_OFFER = /\b\d+\s+(?:\S+\s+){0,3}?(?:items?|points?|entries|tasks?)\b|\b(?:all|every)\s+(?:own|open)\b/i;
// The instance's own words for a list offer (`.claude/rules/open-items.json` `list_offer_patterns`), e.g. its language.
function listOfferInstance(root) {
  try {
    const j = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'open-items.json'), 'utf8'));
    return (j.list_offer_patterns || []).map((x) => new RegExp(x, 'iu'));
  } catch (e) { return []; }  // CHECK-OK: no instance words, the core's English ones still read
}
// A ledger id: lowercase words joined by hyphens, three or more parts (core-a in a fixture has two - the list offer names it).
const LEDGER_ID = /\b[a-z][a-z0-9]*(?:-[a-z0-9]+){2,}\b/g;
function workThroughOrders(root, tp) {
  let offer, go, scope;
  try { const oi = require('./open-items-gate.cjs'); offer = oi.patterns(root, 'offer'); go = oi.patterns(root, 'goahead'); scope = oi.patterns(root, 'scope'); }
  catch (e) { return []; }  // CHECK-OK: [] = no order read; a written released: line still releases
  let lines;
  try { lines = transcriptLines(tp); } catch (e) { return []; }  // CHECK-OK: unreadable transcript proves no order
  const out = []; const offerAsks = new Map(); let pending = null;
  const take = (raw, offerText) => {
    const s = squash(raw);
    // Only an offer of the own LIST releases the list (2026-12-10, macOS instance: a yes to "shall I enter this line in
    // ~/.zshrc?" and a typed "yes, as said several times" to "shall I wire these three fixes?" each released all 30
    // own entries, and the idle hold asked the end line to name every one - seven held turn ends in a row; the operator said the
    // agent took five minutes and still gave no normal answer). Any other offer releases only the
    // entries it names by id; one that names none is a yes to that one step, no work-through order.
    if (!LIST_OFFER.test(offerText) && !listOfferInstance(root).some((r) => r.test(offerText))) {
      const ids = [...new Set((String(offerText).toLowerCase().match(LEDGER_ID) || []))];
      if (ids.length && (go.test(squash(raw).replace(RECOMMENDED, '').trim()) || AFFIRM.test(squash(raw)))) out.push({ words: s, scope: ids });
      return;
    }
    const bare = s.replace(RECOMMENDED, '').trim();
    const m = scope.exec(bare);
    if (m) {
      const part = bare.slice(m.index + m[0].length).split(/[,.;!?]/)[0];
      out.push({ words: s, scope: (part.match(/\p{L}{4,}/gu) || []).map((w) => w.toLowerCase()) });
    } else if (go.test(bare) || AFFIRM.test(bare)) out.push({ words: s, scope: [] });
  };
  for (const line of lines) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    const queued = queuedHumanPrompt(d);
    if (queued) { if (pending) take(operatorWords(queued.replace(FRAMES, ' ').replace(LOCAL, ' ')), pending); pending = null; continue; }
    if (!isTranscriptRecord(d) || isSkillExpansion(d) || isAgentOrigin(d) || !d.message) continue;
    const msg = d.message;
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (b && b.type === 'text' && offer.test(String(b.text || ''))) pending = String(b.text);
        if (b && b.type === 'tool_use' && b.name === 'AskUserQuestion') {
          const q = JSON.stringify((b.input && b.input.questions) || []);
          if (offer.test(q) || go.test(q)) offerAsks.set(b.id, ((b.input && b.input.questions) || []).map((x) => String((x && x.question) || '')).join('\n'));
        }
      }
      continue;
    }
    if (msg.role !== 'user') continue;
    if (offerAsks.size) {
      for (const blk of (Array.isArray(msg.content) ? msg.content : [])) {
        if (!blk || blk.type !== 'tool_result' || !offerAsks.has(blk.tool_use_id)) continue;
        const one = new Set([blk.tool_use_id]);
        for (const [, a] of answers({ content: [blk] }, one)) take(a, offerAsks.get(blk.tool_use_id));
      }
    }
    const t = promptText(msg);
    if (!t || PROMPT_ECHO.test(t) || isNotification(t)) continue;
    if (pending) take(operatorWords(t.replace(FRAMES, ' ').replace(LOCAL, ' ')), pending);
    pending = null;
  }
  return out;
}

/** `own.has(ledger)`: in a session of one project the operator's "go ahead" means that project's list (project-start.cjs mine).
 *  An entry elsewhere still counts when it quotes words the operator said in this session. */
function releasedOpen(root, tp, own = { has: () => true }) {
  let cfg;
  try { cfg = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'ledgers.json'), 'utf8')); } catch (e) { return []; }
  const out = []; let said = null; let cont = null; let orders = null;
  for (const rel of (cfg && cfg.ledgers) || []) {
    let text;
    try { text = fs.readFileSync(path.join(root, rel), 'utf8'); } catch (e) { continue; }
    const lines = text.split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      const m = /^- \[ \] (.*)$/.exec(lines[i]);
      if (!m) continue;
      const block = [lines[i]];
      for (let j = i + 1; j < lines.length && lines[j].startsWith(' '); j++) block.push(lines[j]);
      const body = block.join('\n');
      const exit = newestExitKind(body);
      if (exit && exit !== 'ai-does-it') continue;
      if (!body.includes('released:') && exit !== 'ai-does-it') continue;
      if (said === null) said = operatorMessages(tp);
      const quotes = [...body.matchAll(RELEASED)].map((q) => squash(q[1]));
      let found = quotes.filter((q) => said.some((m) => m.s.includes(q)));
      // No written release: an operator's work-through order of this session releases an ai-does-it entry in its scope.
      if (!found.length && exit === 'ai-does-it' && own.has(rel)) {
        if (orders === null) orders = workThroughOrders(root, tp);
        const low = body.toLowerCase();
        found = orders.filter((o) => !o.scope.length || o.scope.some((w) => low.includes(w))).map((o) => o.words);
      }
      if (!found.length) continue;
      const idm = /\bid:\s*`?([\w.:/-]+)/.exec(body);
      const id = idm ? idm[1].replace(/[.:]+$/, '') : m[1].replace(/[*`]/g, '').slice(0, 60);
      if (superseded(said, found, id, cont || (cont = continuation(root)))) continue;
      out.push({ id, quotes: found });
    }
  }
  return out;
}

const HAND_STEP_LINE = /^[ \t>*_`-]*HAND STEP:\s*\S/m;

/** The AI's own open session-start findings (scripts/start-findings.py state): owner ai, neither handled nor closed.
 *  Why (2026-11-18, the macOS instance, the operator: the standstill was needless again): with every released entry
 *  named BLOCKED the turn ended four times in a row while the start report tracked 27 findings for the AI. */
function ownStartFindings(root) {
  let st;
  try { st = JSON.parse(fs.readFileSync(path.join(root, '.claude-state', 'start-findings.json'), 'utf8')); } catch (e) { return []; }
  // A waiting finding (start-findings.py wait: on another party or a date) is not workable now and counts no more
  // (2026-12-05, operator: "a task that cannot be done right now must not block again and again"); measured the same
  // day, one helper session re-issued the same 10-14 BLOCKED lines at almost every turn end. Its own date ends the wait.
  // The LOCAL date, as start-findings.py's today() takes it (a UTC date disagreed for the offset hours near midnight).
  const n = new Date();
  const today = `${n.getFullYear()}-${String(n.getMonth() + 1).padStart(2, '0')}-${String(n.getDate()).padStart(2, '0')}`;
  const waits = (e) => e.waiting && !(e.waiting.until && e.waiting.until < today);
  return Object.values((st && st.findings) || {})
    .filter((e) => e && (e.owner || 'ai') === 'ai' && !e.handled_at && !e.closed_at && !waits(e))
    .sort((a, b) => (Number(b.sessions_seen) || 0) - (Number(a.sessions_seen) || 0));
}
// The ids a turn's own commands handled or set waiting: only those leave the count (2026-12-05: one handled call
// used to clear the whole check, whatever the number of findings still open).
const HANDLED_IDS = /start-findings\.py\s+(?:handled|wait)\s+([0-9a-f]{8})\b/g;
function idsHandledIn(cmds) {
  const out = new Set();
  for (const c of cmds) for (const m of String(c).matchAll(HANDLED_IDS)) out.add(m[1]);
  return out;
}
/** Interactive mode counts own start findings only once the operator released them in this session (operator
 *  2026-11-18, question tool: "Nur autonom oder freigegeben (Recommended)"; the Windows review of this PR measured a plain
 *  answer to an info question held while one finding was open). The release is `start-findings.py release --words`,
 *  and its words must stand in what the operator said in THIS transcript - that alone ties it to the session. It is not
 *  compared with `last_session`: that field names the session that STARTED last, and a parallel start overwrote it
 *  (measured 2026-12-06 on the macOS instance: a release recorded in the main session carried the session id of a topic
 *  session started minutes before, so the main session's turns were no longer held and it ended on a watcher). */
function startReleased(root, tp) {
  if (answeredStartOffer(root, tp)) return true;
  let st;
  try { st = JSON.parse(fs.readFileSync(path.join(root, '.claude-state', 'start-findings.json'), 'utf8')); } catch (e) { return false; }
  const r = st && st.released;
  if (!r || !r.words) return false;
  return squash(operatorSaid(tp)).includes(squash(r.words));
}

/** The release read from the transcript itself, so it no longer depends on the agent calling `start-findings.py
 *  release` (measured 2026-12-06 on the macOS instance: the operator answered the start offer "shall I?" with a two-word yes,
 *  the release was never recorded, and a later turn ended on a watcher with released work open - the operator:
 *  "unnecessary pauses we do not need"). Released = the FIRST assistant reply that carries the offer question
 *  (open-items-gate `offer` patterns, the same the start report is checked with) is answered by the operator's next
 *  typed message with a go-ahead (open-items-gate `goahead` patterns: built-ins plus the instance's
 *  `goahead_patterns`). No new word list: both lists already exist for the start report. */
function answeredStartOffer(root, tp) {
  let offer, go;
  try { const oi = require('./open-items-gate.cjs'); offer = oi.patterns(root, 'offer'); go = oi.patterns(root, 'goahead'); }
  catch (e) { return false; }  // CHECK-OK: false = this reader proves no release; the recorded release (start-findings.py release) still decides - the path before this reader
  let lines;
  try { lines = transcriptLines(tp); } catch (e) { return false; }  // CHECK-OK: an unreadable transcript proves no answered offer; the recorded release still decides
  let offered = false;
  for (const line of lines) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    if (!offered) {
      const msg = d.message;
      if (!isTranscriptRecord(d) || isAgentOrigin(d) || !msg || msg.role !== 'assistant' || !Array.isArray(msg.content)) continue;
      if (msg.content.some((b) => b && b.type === 'text' && offer.test(String(b.text || '')))) offered = true;
      continue;
    }
    const queued = queuedHumanPrompt(d);
    let t = queued;
    if (!t) {
      if (!isTranscriptRecord(d) || isSkillExpansion(d) || isAgentOrigin(d) || !d.message || d.message.role !== 'user') continue;
      t = promptText(d.message);
      if (!t || PROMPT_ECHO.test(t) || isNotification(t)) continue;
    }
    return go.test(operatorWords(String(t).replace(FRAMES, ' ').replace(LOCAL, ' ')));   // the next typed message decides
  }
  return false;
}

/** A measurement from an EARLIER turn still stands when nothing was done since and it is fresh.
 *  Measured 2026-10-31 on the macOS instance over 80 sessions: 31 of 86 idle blocks were answered by re-running the
 *  same measurement and re-sending the same text - each watcher notification starts a turn, and the turn before had
 *  measured already. "Nothing done" = no tool call that changes state (an edit, a commit, a push, a merge, a post) after
 *  the measurement; "fresh" = at most STANDING_MIN minutes old. */
const STANDING_MIN = 30;
// Only a step that can ADD an own open item voids the reading (friction report 2026-12-14, macOS instance: 201 of 219
// holds of this gate asked for the measurement again, mostly after a merge, a commit or a push minutes after the last
// one - steps that close items or change none, while the gate names every released and start-tracked id itself): a new
// PR or issue, a shared-memory post, an edit of a ledger file. The rest keeps the reading for its STANDING_MIN.
const CHANGES = /\bgh\s+(pr|issue)\s+create\b|shared-memory-post/;
const CHANGE_TOOLS = new Set(['Edit', 'Write', 'NotebookEdit', 'MultiEdit']);
const LEDGER_FILE = /offene-punkte|ledger|wip-liste|auftraege|open-items|\.claude[\\/]rules[\\/]ledgers\.json/i;
// Even then only for a line that says NOTHING is left: what this session itself opened, posted or wrote it knows, and a
// RUNNING or BLOCKED line names one thing and claims no empty list (2026-12-29, macOS instance: 38 of 94 holds for this
// reading since 2026-12-14 came minutes after one, voided by the session's own PR, post or ledger line; 2 of the 94
// replies said the list was empty).
const EMPTY_LINE = /^[ \t>*_`-]*(POOL EMPTY|LIST EMPTY):\s*\S/m;
const lastMeasured = (all, measurers) => (Array.isArray(all) ? all : []).reduce((at, c, i) => (c.cmd && measurers.some((r) => r.test(c.cmd)) ? i : at), -1);
function standingMeasurement(all, measurers, now, text = '', known = 0) {
  const at = lastMeasured(all, measurers);
  if (at < 0) return false;
  const ts = all[at].ts;
  if (!ts || (now || Date.now()) - ts > STANDING_MIN * 60000) return false;
  if (text && !EMPTY_LINE.test(text)) return true;
  return !all.slice(Math.max(at + 1, known)).some((c) => (CHANGE_TOOLS.has(c.name) && LEDGER_FILE.test(c.file || '')) || (c.cmd && CHANGES.test(c.cmd)));
}

// The stop dispatcher shows only the text after `Missing:` (stop-checks.json `extract`), so the form the
// measurement must take stands IN that value (measured on the macOS instance 2026-11-11, review of #494).
const MEASURE_MISSING = 'own-items measurement (open-items.py as a command of its own, no pipe after it)';

/** The commands that measure the brain's own open items: the core's, plus the instance's (data). */
function measurers(root) {
  // Nothing may follow the view: measured on an instance, the list piped into a filter kept the counts and
  // dropped every item (and its open exit).
  // The whole view written to a file counts too, whatever follows it (`open-items.py > f 2>&1; echo rc=$?; grep … f`):
  // the house form "output to a file, then read the file" (measured 2026-12-15 on the macOS instance: 6 of 31 holds
  // for this measurement with no plain reading in the session had run exactly that form). Not: stderr only (`2>…`),
  // `/dev/null`, a pipe before the redirect.
  const out = [/open-items\.py\b[^\n|;&]*$/,
    /open-items\.py\b(?:[^\n|;&>]*[^\n|;&>0-9])?>\s*(?!\/dev\/null)[^\s&|;>]/];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    for (const s of (d && d.own_items_commands) || []) { try { out.push(new RegExp(s)); } catch (e) { /* skip */ } }
  } catch (e) { /* no data: the core's command only */ }
  return out;
}

/** Words that let a beta-tag / pin / Windows BLOCKED line stand: the operator's order, or the work already merged.
 *  English built in; other languages as data (`blocked_exempt_patterns`). */
function exemptWords(root) {
  const list = ['\\boperator\\b', '\\border\\b', '\\bmerged\\b', '\\bis built\\b', '\\balready built\\b'];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    for (const x of (d && d.blocked_exempt_patterns) || []) { try { new RegExp(x); list.push(x); } catch (e) { /* skip */ } }
  } catch (e) { /* no data: English only */ }
  return new RegExp(list.join('|'), 'i');
}

// The loop watchdog follows the mode, not the agent's memory (coherence register 2026-11-02 P1-12: "watchdog arming
// in prose only"; measured 2026-11-03 on the macOS instance: a list run ordered autonomous worked for over an hour with
// no watchdog armed). A turn end of a run that goes on is a life sign: armed when nothing is armed, a beat otherwise.
// Back in interactive mode a watchdog this gate armed itself (name `auto-…`) is disarmed; one the agent armed by hand
// (a time-boxed run with its deadline) is left alone. No turn is held for it. LOOP_WATCHDOG_AUTO=0 switches it off.
// A clean end is no life sign (coherence register 2026-12-17: BLOCKED, `disarm --blocked`, the same Stop armed it again;
// left alone, that guard reports the cleanly ended session as presumably dead after 75 minutes):
//   - an accepted end line ends the guard this gate armed; RUNNING does not - that run goes on and can still die. Over
//     watchers alone (observes()) it does: the session waits for others, its silence is no death (2026-12-22, macOS
//     instance: a RUNNING line over the collaboration watch armed the guard at every turn end, over the session's own
//     disarm; 48 quiet minutes later an alarm and an issue reported a living session as presumably dead);
//   - an accepted turn without an end line (an own event, an end that still stands) arms nothing;
//   - a turn that ran `disarm` is not armed again. The next turn that works is.
// Only THIS session's state is touched (one state per session, loop-watchdog.sh).
const AUTO_PREFIX = 'auto-';
const DISARMED = /loop-watchdog\.sh["']?\s+disarm\b(?!\s+--session)/;   // `--session` clears another session's leftover
function keepWatchdog(root, input, autonomous, t, accepted) {
  if (process.env.LOOP_WATCHDOG_AUTO === '0') return;
  const script = require('path').join(__dirname, '..', 'scripts', 'loop-watchdog.sh');
  const key = String(input.session_id || path.basename(input.transcript_path, '.jsonl')).replace(/[^\w-]/g, '_');
  const state = require('path').join(root, '.claude-state', `loop-watchdog.${key}.state`);
  if (!fs.existsSync(script)) return;
  let name = '';
  try { name = fs.readFileSync(state, 'utf8').split('\n')[0].trim(); } catch (_) {}
  const run = (cmd, ...args) => require('child_process').spawnSync('bash', [script, cmd, '--session', key, ...args],
    { env: { ...process.env, CLAUDE_PROJECT_DIR: root }, stdio: 'ignore', timeout: 5000 });
  const text = t && t.text ? effective(t.text, t.started || t.waiting) : '';
  const goesOn = !accepted || !text || (t.works && text.split('\n').some((l) => RUNNING_LINE.test(l)));
  const ended = !goesOn && (END_LINE.test(text) || HAND_STEP_LINE.test(text));
  const disarmed = Boolean(t) && t.cmds.some((c) => DISARMED.test(c));
  try {
    if (name.startsWith(AUTO_PREFIX) && (!autonomous || ended)) run('disarm');
    else if (autonomous && name) run('beat');
    else if (autonomous && goesOn && !disarmed) run('arm', AUTO_PREFIX + 'autonomous-run', process.env.LOOP_WATCHDOG_AUTO_MINUTES || '75');
  } catch (_) { /* fail open: the watchdog never holds a turn */ }
}

// Until when the reading behind this session's last accepted end lines stands: {session: ms}. inbox-hint.cjs reads it, so
// its note for a background turn promises "the lines still stand" only as long as this check lets them. Before, the note
// always promised it, this check held the one-line reply once the reading was STANDING_MIN old, and the operator got the
// same message twice (2027-01-01, macOS instance).
const endsFile = (root) => path.join(root, '.claude-state', 'idle-ends.json');
function endsUntil(root, session) {
  try { return JSON.parse(fs.readFileSync(endsFile(root), 'utf8'))[session]; } catch (e) { return undefined; }  // CHECK-OK: no record = the note says what it said before; this check judges the turn end by the transcript, not by this file
}
function recordEnds(root, input, t, accepted) {
  const session = String(input.session_id || '');
  if (!session || !fs.existsSync(path.dirname(endsFile(root)))) return;
  const before = endsUntil(root, session);
  let until = before;
  if (!t) until = undefined;   // no own work open: no end line is asked of this session
  else if (accepted && END_LINE.test(t.text || '')) {
    const at = lastMeasured(t.all, measurers(root));
    until = at >= 0 && t.all[at].ts ? t.all[at].ts + STANDING_MIN * 60000 : undefined;
  }
  if (until === before) return;
  try {
    let all = {};
    try { all = JSON.parse(fs.readFileSync(endsFile(root), 'utf8')); } catch (e) { /* first record */ }  // CHECK-OK: a missing or broken record starts over; nothing is judged by it
    for (const [k, v] of Object.entries(all)) if (!(v > Date.now() - 86400000)) delete all[k];
    if (until) all[session] = until; else delete all[session];
    fs.writeFileSync(endsFile(root), JSON.stringify(all) + '\n');
  } catch (e) { /* a note's record, never a reason to hold or fail a turn */ }  // CHECK-OK: the verdict is made before this line
}

/** ONE turn-end law for both run modes (operator 2026-11-18, question tool: one turn-end law for both,
 *  recommended option) - the modes behave alike except that interactive asks a question now and autonomous collects it).
 *  Own work: the autonomous run itself, the entries the operator released in this session, the AI's own open
 *  session-start findings. While any is open the turn ends only in an allowed form, judged at every stop (the re-issue
 *  included; the end forms are the valve, not a quiet period):
 *    - a question through the question tool - interactive only, the one difference: autonomous files it and goes on;
 *    - a line `HAND STEP: <what the operator does>` (autonomous: measured and named like BLOCKED, see the header);
 *    - a measured `BLOCKED:` / `POOL EMPTY:` / `LIST EMPTY:` / `RUNNING:` line - every released entry named in a BLOCKED
 *      or RUNNING line, and the own start findings worked on (a `start-findings.py handled` call) or each named; a
 *      RUNNING line counts only over a background run: one this turn started (startsRun), or an earlier one still alive;
 *    - the session close, a notification of only this instance's own events, an end line whose measurement still stands.
 *  A BLOCKED line that waits on a pin, beta tag or Windows check blocks the merge, not the building - in both modes. */
function judge(input, now) {
  // The retry after a block is judged too (measured on an instance, 2026-10-29): the second attempt ended on a
  // BLOCKED line over a sliced list and passed unread. Pair it with `onReissue: run` in the brain's stop-checks.json
  // row: without it the dispatcher never calls this gate after ANOTHER gate's block (2026-10-30).
  if (!input.transcript_path) return null;
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const autonomous = autonomousMode(input.transcript_path, root);
  const seen = {}; let reason;
  try { reason = judgeTurn(input, now, root, autonomous, seen); return reason; } finally {
    keepWatchdog(root, input, autonomous, seen.t, reason === null);   // after the verdict: an accepted end arms nothing
    recordEnds(root, input, seen.t, reason === null);
  }
}
function judgeTurn(input, now, root, autonomous, seen) {
  // A HELPER session works only the orders of the session it helps (session-scope.cjs, set by the operator's typed message):
  // the brain's ledger releases and start findings are that session's, and the orders in this transcript are the list.
  const scope = require('./session-scope.cjs').scopeOf(root, input.transcript_path, operatorMessages(input.transcript_path));
  // A PROJECT session (start screens) owes the list of its project; the start findings are about the brain itself and belong
  // to a general session. Measured on the macOS instance, 2026-12-05: a light-installation session was asked for 109 own
  // items, one of them its project's; the operator, translated: "those are not all points of our project, are they?"
  const list = require('./project-start.cjs').mine(input.session_id || path.basename(input.transcript_path, '.jsonl'), root);
  const rel = scope ? [] : releasedOpen(root, input.transcript_path, list);
  const own = !scope && !list.project && (autonomous || startReleased(root, input.transcript_path)) ? ownStartFindings(root) : [];
  if (!autonomous && !rel.length && !own.length) return null; // no own work open: nothing to hold
  const t = seen.t = turnOf(input.transcript_path);
  if (!t || !t.text) return null;
  // The session close ends every run (measured 2026-10-31 / 11-01): a close stamp written in THIS turn.
  if (closeOpenEnds(root, { sessionId: input.session_id, since: t.since, calls: t.cmds.map((cmd) => ({ cmd })) }) !== null) return null;
  {
    const { keyFor, selfId } = require('./instance-key-gate.cjs');
    if (ownEventsOnly(t.opener, keyFor(selfId(root)))) return null;
  }
  const ids = rel.map((r) => r.id);
  // The one difference between the modes: interactive asks now - a question ends the turn, unless its own answer
  // released the work (then the turn goes on with it). Autonomous collects the question and goes on.
  const releasedNow = rel.some((r) => r.quotes.some((q) => t.answers.includes(q)));
  if (!autonomous && t.asked && !releasedNow) return null;
  // A hand step ends the turn only after the independent work is done (working-rules ASK OR ACT, "named turn ends":
  // finish the independent work, arm the watcher, end with the command block). Measured 2026-11-18 on the macOS
  // instance: three turns in a row ended on a HAND STEP line while eleven own start findings were open and doable; the
  // operator: "warum hast du gestoppt, wenn bei dir was offen ist?". So with own start findings open, a HAND STEP line
  // counts only when each is handled in the turn or named in a BLOCKED line - the same test as the end lines below.
  // What a RUNNING line stands on (2026-12-10, macOS instance: three holds in a row while a core push lint and two agents
  // ran in the background - after the first hold the next turn had no start of its own, so every end line was refused):
  // a background run, of this turn or an earlier one, that was not refused, stopped or reported as ended before the line.
  const running = t.started || t.waiting;
  // That is the interactive law. In an autonomous run nobody reads the step for hours, so it takes the path of the end
  // lines below: the list measured, every released entry and own finding named (coherence register 2026-12-17).
  if (!autonomous && HAND_STEP_LINE.test(t.text)) {
    const named = namingLines(t.text, running);   // BLOCKED, and RUNNING over a live background run
    const refs = listRefs(named, t.since, path.resolve(ownList(root, input.session_id)));
    const isNamed = namedBy(named, refs);
    const done = idsHandledIn(t.cmds);
    const left = own.filter((e) => !done.has(e.id) && !isNamed(e.id));
    if (!left.length) return null;
    return listFault(refs) || (`IDLE: this turn ends on a HAND STEP while ${left.length} own start finding(s) are open - a hand step closes the `
      + `turn once the independent work is done. Work on one now - next: ${left[0].id} ${String(left[0].text || '').slice(0, 120)} `
      + '- and close it with `scripts/start-findings.py handled <id> --how "..."`, or name each in a line `BLOCKED: <id> — <why>`. '
      + 'Missing: continuation on own start findings' + writeList(root, input.session_id, left.map((e) => e.id)));
  }
  // A wakeup alone or a running waiter is no end (2026-10-29): only the forms above.
  void t.wake;
  const m = measurers(root);
  // A helper's list is its orders, read here from the transcript - no own-items command measures it.
  const measured = Boolean(scope) || t.cmds.some((c) => m.some((r) => r.test(c))) || standingMeasurement(t.all, m, now, t.text);
  // RUNNING stands only on a background run - started in this turn, or still alive from an earlier one.
  const ends = (s) => END_LINE.test(s) || (autonomous && HAND_STEP_LINE.test(s));
  if (ends(t.text) && !ends(effective(t.text, running))) {
    return 'IDLE: this turn ends on a RUNNING line, but no background run stands behind it - none was started (no '
      + 'Bash/PowerShell or Agent call with run_in_background, no Monitor, no Workflow, no SendMessage that resumed an agent), or every '
      + 'one was refused, stopped or has reported its end. Start the run now, or, if the item waits '
      + 'on something else, name it in a line `BLOCKED: <item> — <what restores it, who>`. '
      + 'Missing: the background start the RUNNING line stands on';
  }
  if (ends(t.text)) {
    if (!measured) {
      return 'IDLE: this turn ends on a BLOCKED / HAND STEP / POOL EMPTY / LIST EMPTY / RUNNING line, but the list behind it was not measured ' +
        'in this turn — the line is a recollection, not a reading. Run the brain\'s own-items measurement now ' +
        '(core/scripts/open-items.py, or the instance command in .claude/rules/autonomous-patterns.json ' +
        '`own_items_commands`) as a command of its own, without a pipe or a filter after it (`| head` keeps the counts and drops ' +
        'the items, so it does not count), do what it lists as yours, and end only when every item left is named as blocked. ' +
        `Missing: ${MEASURE_MISSING}`;
    }
    const exempt = exemptWords(root);
    // A BLOCKED line whose reason is a pin / beta tag / Windows check blocks the MERGE or the release, never the
    // building (2026-10-30). It passes when it cites the operator's order for that sequence (words, or a quote that
    // stands in what the operator said in this transcript - 2026-11-06), or when the work is already merged.
    let said = null;
    const quotesOperator = (l) => {
      for (const q of l.matchAll(/["„“”«»]([^"„“”«»\n]{12,})["“”«»]/gu)) {
        if (said === null) said = operatorSaid(input.transcript_path);
        if (said.includes(squash(q[1]))) return true;
      }
      return false;
    };
    const blockedLines = t.text.split('\n').filter((l) => BLOCKED_LINE.test(l));
    const named = namingLines(t.text, running);   // BLOCKED, and RUNNING over a live background run
    const bare = blockedLines.filter(bareBlocked);
    if (bare.length) {
      return `IDLE: a BLOCKED line names no blocked object: "${bare[0].trim().slice(0, 140)}". The form is `
        + '`BLOCKED: <item> — <what restores it, who>`, one line per item, the item named by its handle (an id, a path or '
        + 'file, a PR or issue number, a version). A reason alone or a bucket ("the rest", "remaining items") blocks '
        + 'nothing: work on the items now, or name each. Missing: the blocked object';
    }
    // In the line's REASON a wait word alone is a wait. In its ITEM it may be the topic (`#105 Windows installer`) or part of
    // an id or a path (2027-01-01: an id with "windows" in it was held, its work built and committed): there the handles are
    // taken out and the word counts only behind a word of waiting, `#12 after the next beta tag - <who>` (reviews of #1375).
    // No bare line reaches this point, so the separator is there.
    const WAIT = /beta[- ]tag|\bpin\b|windows/i;
    const ITEM_WAIT = /\b(?:after|until|once|when|waits? (?:for|on)|waiting (?:for|on))\b.{0,40}?(?:beta[- ]tag|\bpin\b|windows[- ]?check)/i;
    const waitWord = (l) => {
      const body = l.replace(/^[ \t>*_`-]*BLOCKED:\s*(?:\*\*)?\s*/, '');
      const sep = body.match(BLOCKED_SEP);
      if (!sep) return WAIT.exec(body);
      const item = body.slice(0, sep.index).replace(new RegExp(HANDLE.source, 'g'), (h) => (/^(?:beta-tag|windows-check)$/i.test(h) ? h : ' '));
      return WAIT.exec(body.slice(sep.index + sep[0].length)) || ITEM_WAIT.exec(item);
    };
    const mergeOnly = blockedLines.filter((l) => waitWord(l)
      && !exempt.test(l) && !quotesOperator(l));
    if (mergeOnly.length) {
      return 'IDLE: a BLOCKED line waits on a merge, pin, beta tag or Windows check — that blocks the merge, '
        + `not the building: "${mergeOnly[0].trim().slice(0, 140)}" (read as a wait: "${waitWord(mergeOnly[0])[0]}"). Build it now (stacked on the open PR if needed), `
        + 'or name the operator\'s order that sets this sequence. Missing: build or the order behind the wait';
    }
    const refs = listRefs(named, t.since, path.resolve(ownList(root, input.session_id)));
    const fault = listFault(refs);
    if (fault) return fault;
    const isNamed = namedBy(named, refs);
    const done = idsHandledIn(t.cmds);
    const unnamed = ids.filter((id) => !isNamed(id));
    const open = own.filter((e) => !done.has(e.id) && !isNamed(e.id));
    const list = () => writeList(root, input.session_id, [...unnamed, ...open.map((e) => e.id)]);
    if (unnamed.length) {
      return `IDLE: the operator released ${unnamed.slice(0, 5).join(', ')}${unnamed.length > 5 ? ` and ${unnamed.length - 5} more` : ''} `
        + 'in this session and the end line does not name it. Work on it now, or name each released entry in a line '
        + '`BLOCKED: <id> — <what restores it, who>` (`RUNNING: <id> — <what runs, how its end arrives>` while its background '
        + `run is alive). Missing: continuation on released work${list()}`;
    }
    if (!open.length) return null;
    return `IDLE: the end line is measured, but the session start tracks ${own.length} finding(s) for the AI that nobody `
      + `else holds. Work on one now - next: ${open[0].id} ${String(open[0].text || '').slice(0, 120)} - and close it with `
      + '`scripts/start-findings.py handled <id> --how "..."`, or name each in a line `BLOCKED: <id> — <what restores it, who>`. '
      + `Missing: continuation on own start findings${list()}`;
  }
  // A measured end line stands until the list or a blocker changes (operator 2026-11-08): when the turn before ended on
  // one and its measurement still stands (fresh, no state-changing call since), this turn ends without repeating it.
  // A BLOCKED or RUNNING line knows what was done before it was written: a PR opened or a post sent between the reading and the
  // line voids nothing later (2027-01-02, macOS instance: every quiet event after such a line was held, four in one hour).
  if (t.lastEndText && END_LINE.test(t.lastEndText)
      && standingMeasurement(t.all, m, now, '', EMPTY_LINE.test(t.lastEndText) ? 0 : t.lastEndAt)) return null;
  const what = [autonomous ? 'the autonomous run' : null, ids.length ? `released ${ids.slice(0, 3).join(', ')}` : null,
    own.length ? `${own.length} own start finding(s)` : null,
    scope ? `helper of ${scope.of}: ${scope.orders} order(s) received - the list is those orders, end with LIST EMPTY or BLOCKED on them` : null]
    .filter(Boolean).join(', ');
  return `IDLE: own work is open (${what}) and this turn ends without its continuation. `
    + 'Do the next item now (tool calls in this turn), or end in one of the allowed forms: '
    + (autonomous ? '' : 'a question through the question tool, ')
    + 'a line `HAND STEP: <what the operator does>`, a line `BLOCKED: <item> — <what restores it, who>`, '
    + 'a line `RUNNING: <item> — <what runs, how its end arrives>` for an item a live background run works on, '
    + '`POOL EMPTY: <how measured>`, or for an ordered list `LIST EMPTY: <the order, how measured>` — all after measuring '
    + 'the list in this turn. A wakeup alone is no continuation, and a running watcher continues only its own event. '
    + 'Missing: continuation (the next item now, or a BLOCKED / RUNNING / POOL EMPTY / LIST EMPTY line after measuring the list)'
    + writeList(root, input.session_id, [...ids, ...own.map((e) => e.id)]);
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let reason = null;
    try { reason = judge(JSON.parse(raw)); } catch (e) { reason = null; }
    if (reason) console.log(JSON.stringify({ decision: 'block', reason }));
    hookExit(0);
  });
}

module.exports = { judge, END_LINE, endsUntil, operatorSaid, operatorMessages, answeredStartOffer, workThroughOrders };
