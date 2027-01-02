#!/usr/bin/env node
'use strict';
/**
 * mode-owed.cjs - once the operator opened a question dialog in an autonomous run and a question round was answered,
 * the mode question ("continue autonomously?") is OWED until it is asked; work does not run on past it.
 *
 * WHY (measured 2026-11-23 on the macOS instance, from a session transcript): the run was autonomous; the operator
 * asked what was open for them. The agent asked round 1 (4 questions), did measuring calls, asked round 2 (4), then ran
 * about 40 work calls (PR creates, task messages, a shared-memory post, edits, a build), asked round 3 (2) in the
 * middle of the work, and never asked the mode question. The operator (translated): "the mode question never came ...
 * I want the questions always collected as well as possible, then continue working." mode-question-order-gate
 * (question-gate.cjs `modeAlone`) holds a mode question that comes too EARLY; nothing held work while it was owed, and
 * nothing held a turn end with it owed. Questions known at round 1 came only in rounds 2 and 3.
 *
 * Three entries:
 *   post   PostToolUse on the question tool: the answered call asked the mode question -> nothing owed; otherwise, when
 *          the operator's newest prompt asked what is open in a run that was autonomous before it, the mode question is
 *          owed from this answer round on (state .claude-state/mode-owed/<session>.json, the ids of counted calls beside it).
 *   pre    called by autonomous-gate.cjs on every tool call (no extra process): while owed, the question tool, reading
 *          tools and a call that opens a dialog of its own (an ask rule, hook or permission data) pass uncounted; after
 *          BUDGET other calls every further one is held: the remaining questions or the mode question NOW, the work after it.
 *          Only while the operator's asking turn runs (askWindow): a finished background task that wakes the run has nobody
 *          there to answer, and the debt waits for the next prompt (Windows review of #1360: 6 of 6 held).
 *   stop   Stop check (stop-dispatcher row MODE-OWED): a turn end with the mode question owed is held once; a newer
 *          operator prompt that did not ask what is open ends the debt instead.
 * AT ONCE (2027-01-01, macOS instance; the operator, translated: "no continue-autonomously question came. Further dialogs must
 * come at once, if needed, otherwise the autonomous question"). Two decisions were answered, the mode question came 3 min 20 s
 * later: the hold said "carry out what their answers set off, then ask", was held once, and a re-issue opened the rest of
 * the round - so the agent built, tested, committed and opened a PR first. Only a step that opens a dialog needs the
 * operator who is here; building does not. So the text says so, and the hold stands for every new call, not for one.
 * Frequency design: `pre` holds until the mode question is asked, one question call away; the identical call re-issued
 * passes, several of them too (a merge the classifier holds, which no rule names; the description does not count), a newer
 * operator prompt ends the debt, a sub-agent is never
 * held (it has no question tool). One hold per round at the turn end. BUDGET = 1: recording the answers. Fails open on
 * every read error. Replay: node mode-owed.cjs --replay <transcript>
 * Fixture: scripts/test-mode-owed.sh
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const BUDGET = 1;
// beside the reads: Skill (a skill gate can ask for one before the question), ExitPlanMode (a dialog of its own)
const READS = new Set(['Read', 'Grep', 'Glob', 'LS', 'NotebookRead', 'ToolSearch', 'ListAgents', 'Skill', 'ExitPlanMode', 'TaskOutput', 'TaskGet', 'TaskList']);

function root(input) { return process.env.CLAUDE_PROJECT_DIR || (input && input.cwd) || process.cwd(); }
// One file per session, and the counted calls appended line by line: eight calls of one message run their hooks at the same
// time, and one file written back whole kept 3 of the 8 ids and brought back a debt another session had paid (same review).
const sid = (input) => String((input && input.session_id) || 'no-session').replace(/[^\w-]/g, '_');
const stateFile = (r, input, ext = 'json') => path.join(r, '.claude-state', 'mode-owed', `${sid(input)}.${ext}`);
function load(r, input) { try { return JSON.parse(fs.readFileSync(stateFile(r, input), 'utf8')); } catch (e) { return null; } }
function save(r, input, s) {
  try { fs.mkdirSync(path.dirname(stateFile(r, input)), { recursive: true }); fs.writeFileSync(stateFile(r, input), JSON.stringify(s) + '\n'); } catch (e) { /* fail open */ }
}
function clear(r, input) { for (const ext of ['json', 'calls']) fs.rmSync(stateFile(r, input, ext), { force: true }); }
function counted(r, input) { try { return fs.readFileSync(stateFile(r, input, 'calls'), 'utf8').split('\n').filter(Boolean); } catch (e) { return []; } }   // CHECK-OK: no file yet = no call counted

function asksModeQ(r, qs) {
  try {
    const am = require('./autonomous-mode.cjs');
    const on = am.words(r).on;
    return (qs || []).some((q) => am.isConfirm(q) || am.asksMode(on, String((q && q.question) || '')));
  } catch (e) { return false; }
}

/** Did the operator's newest prompt ask what is open, in a run that was autonomous before it, and is the mode question not
 *  answered since? "Stay interactive" ends it: no second mode question after it (operator 2026-11-28, decision-presentation-gate). */
function dialogOpened(transcript, r) {
  let rows = [];
  try { rows = require('./autonomous-mode.cjs').promptModes(transcript, r); } catch (e) { return null; }
  let i = rows.length - 1;
  while (i >= 0 && rows[i].answer) i -= 1;
  if (i < 0 || !rows[i].asks) return false;
  if (rows.slice(i + 1).some((x) => x.confirmed || !x.autonomous)) return false;
  return i > 0 && Boolean(rows[i - 1].autonomous);
}

function post(input) {
  const r = root(input);
  const qs = (input.tool_input && input.tool_input.questions) || [];
  const prev = load(r, input);
  clear(r, input);
  if (asksModeQ(r, qs)) return;
  // a debt left from an earlier prompt is not renewed by an ordinary question of a newer one (deep read of #1360)
  if (!(prev && !released(input, r, prev)) && !dialogOpened(input.transcript_path || '', r)) return;
  save(r, input, { owed: true, round: String(input.tool_use_id || Date.now()), stopHeld: false, at: new Date().toISOString() });
}

const HOLD = 'MODE-OWED: the operator opened a question dialog and a question round is answered - the mode question ("continue '
  + 'autonomously?") is owed NOW, and work has started in front of it. Not issued. The next call is one of three: the REMAINING collected '
  + 'questions, all of them in one question-tool call; a step of the answers that opens a dialog of its own (a permission prompt, '
  + 'a merge the classifier holds) or a call the next question needs (its recheck, the ledger list): re-issue that call unchanged, it passes; else the mode question, alone, as the mode-confirm '
  + 'question (header mode-confirm, interactive option last, with the short explanation of the modes). Everything else the answers '
  + 'set off - edits, tests, commits, PRs - comes after its answer. (Measured 2027-01-01: the operator waited 3 min 20 s for it.)';

/** Any newer operator prompt frees the calls. The debt itself ends with it only when that prompt does not ask again what is
 *  open: "anything else open?" with nothing more open still closes with the mode question (settle; deep read of #1360). */
function released(input, r, s) {
  let rows = []; try { rows = require('./autonomous-mode.cjs').promptModes(input.transcript_path || '', r); } catch (e) { rows = []; }
  const last = rows.filter((x) => !x.answer).pop();
  return Boolean(last && last.at && Date.parse(s.at) < last.at);
}

function settle(input, r) {
  if (dialogOpened(input.transcript_path || '', r) !== false) return false;
  clear(r, input);
  return true;
}
/** Does the turn of the operator's asking prompt still run? An event inside it leaves it open, a turn of its own closes it.
 *  `unread` = the answer when the transcript cannot be read: no for a call (it runs on), yes for the turn end (held once). */
function asking(input, r, unread) {
  try { fs.accessSync(input.transcript_path || '', fs.constants.R_OK); return require('./autonomous-mode.cjs').askWindow(input.transcript_path, r) === 'turn'; } catch (e) { return unread; }   // CHECK-OK: the caller says which way it fails
}

/** @param {() => boolean} [opensDialog] does this call open a permission dialog? (autonomous-gate.cjs knows the rules) */
function pre(input, r, opensDialog) {
  const tool = (input && input.tool_name) || '';
  if (tool === 'AskUserQuestion' || READS.has(tool) || (input && input.agent_id)) return null;
  const rt = r || root(input);
  const s = load(rt, input);
  if (!s || !s.owed) return null;
  if (opensDialog && opensDialog()) return null;
  const id = crypto.createHash('sha1').update(`${tool}\n${JSON.stringify({ ...(input.tool_input || {}), description: undefined })}`).digest('hex');
  const before = counted(rt, input);
  if (before.includes(id)) return null;
  if (before.length >= BUDGET) {
    if (released(input, rt, s)) { settle(input, rt); return null; }
    if (!asking(input, rt, false)) return null;
  }
  try { fs.appendFileSync(stateFile(rt, input, 'calls'), id + '\n'); } catch (e) { return null; }   // CHECK-OK: an id that cannot be kept would be held for ever
  if (before.length < BUDGET) return null;
  return HOLD;
}

function stop(input) {
  const r = root(input);
  const s = load(r, input);
  if (!s || !s.owed || input.stop_hook_active) return null;
  const newer = released(input, r, s);
  if (newer && settle(input, r)) return null;
  if (s.stopHeld && !newer) return null;   // once per prompt that asked; asked again, its turn end owes the question again
  // answered in other words ("go on autonomously"), or a turn a background task opened: as in pre (third read of #1360)
  if (!asking(input, r, true)) return null;
  save(r, input, { ...s, stopHeld: true, at: new Date().toISOString() });
  return 'MODE-OWED: this turn ends with the mode question owed - the operator opened a question dialog and answered a round, '
    + 'and "continue autonomously?" was never asked. Ask the remaining collected questions (all at once), then the mode '
    + 'question alone, last, as the mode-confirm question (header mode-confirm, interactive option last). Re-issue to pass.';
}

/** Replay over a transcript: where would `pre` have held first? Prints one line per answer round and first hold. It assumes every
 *  answered round belongs to a dialog the operator opened (the live `post` checks that with promptModes). */
function replay(tp) {
  const lines = fs.readFileSync(tp, 'utf8').split('\n');
  const seen = new Set();
  const askIds = new Map(); let owed = false; let calls = 0; let held = false; let n = 0; const out = [];
  const r = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  let on = null; let asksMode = null;
  try { const am = require('./autonomous-mode.cjs'); on = am.words(r).on; asksMode = am.asksMode; } catch (e) { /* none */ }
  for (const l of lines) {
    n += 1;
    let d; try { d = JSON.parse(l); } catch (e) { continue; }
    const c = d && d.message && Array.isArray(d.message.content) ? d.message.content : [];
    for (const b of c) {
      if (b && b.type === 'tool_use') {
        if (b.name === 'AskUserQuestion') {
          const mode = asksMode && ((b.input && b.input.questions) || []).some((q) => asksMode(on, String(q.question || '')));
          askIds.set(b.id, mode); continue;
        }
        if (!owed || READS.has(b.name)) continue;
        calls += 1;
        if (calls > BUDGET && !held) { held = true; out.push(`line ${n}: hold before ${b.name} (${calls} calls after the answers) at ${d.timestamp || '?'}`); }
      } else if (b && b.type === 'tool_result' && askIds.has(b.tool_use_id) && !b.is_error) {
        if (seen.has(b.tool_use_id)) continue;   // a result can stand twice in a transcript
        seen.add(b.tool_use_id);
        if (askIds.get(b.tool_use_id)) { owed = false; continue; }
        owed = true; calls = 0; held = false;
        out.push(`line ${n}: answer round ${b.tool_use_id} at ${d.timestamp || '?'} - mode question owed`);
      }
    }
  }
  return out;
}

// Ends naturally (process.exitCode), never with a forced exit: that hung at Node shutdown after a transcript read
// (2026-11-23, agent-brain #632/#633).
if (require.main === module) {
  const cmd = process.argv[2];
  process.exitCode = 0;
  if (cmd === '--replay') {
    console.log(replay(process.argv[3]).join('\n'));
  } else {
    let raw = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { raw += c; });
    process.stdin.on('end', () => {
      let input = null;
      try { input = JSON.parse(raw); } catch (e) { input = null; }
      if (!input) return;
      try {
        if (cmd === 'post') post(input);
        else if (cmd === 'stop') { const why = stop(input); if (why) console.log(JSON.stringify({ decision: 'block', reason: why })); }
      } catch (e) { /* fail open */ }
    });
  }
}

module.exports = { pre, post, stop, replay, BUDGET };
