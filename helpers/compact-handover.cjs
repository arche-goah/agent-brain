#!/usr/bin/env node
/**
 * compact-handover.cjs - hand over, compact, go on in the SAME session: the auto-compaction waits for a written handover.
 *
 * WHY (operator 2026-12-18, translated): "do it, but make sure nothing gets lost ... it must not cut our context off
 * early". The harness compacts at its window and keeps only its own summary. Here the session writes a handover first,
 * marks it, and reads it back after the compaction. Measured as an instance alpha 2026-12-18 to 12-22: 93
 * auto-compactions, 90 from a handover; the 3 without ran past 900k inside one long turn, before `nudge` existed.
 *
 * OFF unless the brain has `.claude/rules/handover-context.json` with all three numbers (docs/handover-compaction.md):
 *   threshold_tokens   from here the session is asked for its handover, once
 *   step_tokens        asked again each further step
 *   hard_tokens        the hold gives way here, handover or not; must lie below the model's real window
 *
 * Modes, all through this one file:
 *   ready --session <id> <file>   (the AI)  marks the handover it wrote
 *   off | on --session <id>       (the AI, on the operator's word)  no auto-compaction for this session / again
 *   stop    (Stop check HANDOVER-CONTEXT)   asks at a turn end
 *   nudge   (PostToolUse through compact-handover-nudge.sh, only while `held/` exists)   asks in the middle of a long turn, after a held compaction
 *   pre     (PreCompact)   trigger auto without a mark: exit 2, the harness skips this compaction and the session goes on;
 *                          with a mark: stdout = what the summary has to keep. A manual /compact is never held.
 *   post    (SessionStart, source compact)   names the handover to read first and starts the steps over
 * One question per step, whichever of stop and nudge comes first. A held compaction below the threshold (a smaller window
 * than the data file assumes) asks at once, so a hold is never silent.
 *
 * Two valves, so a full window never wedges: hard_tokens, and SAME_CONTEXT holds in a row at an unchanged context - no
 * request got through in between. In the alpha's 1883 holds the longest such run was 17.
 * Record: .claude-state/handover-context.jsonl. Any error or unreadable input lets the compaction go ahead.
 * Fixture: scripts/test-compact-handover.cjs.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { exit: hookExit } = require('./hook-exit.cjs');

const ROOT = process.env.CLAUDE_PROJECT_DIR || path.resolve(__dirname, '..', '..');
const STATE = path.join(ROOT, '.claude-state');
const DIR = path.join(STATE, 'compact-handover');
const HELD = path.join(DIR, 'held');
const TAIL = 8 * 1024 * 1024;
const SAME_CONTEXT = 25;
const KEEP_DAYS = 30;
const HELD_DAYS = 1;

function config() {
  let c;
  try { c = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude', 'rules', 'handover-context.json'), 'utf8').replace(/^\uFEFF/, '')); } catch (e) { return null; } // CHECK-OK: no file = the feature is off, by design
  const n = [c.threshold_tokens, c.step_tokens, c.hard_tokens];
  return n.every((x) => Number.isFinite(x) && x > 0) && c.threshold_tokens < c.hard_tokens ? c : null;
}

const sessionOf = (input) => {
  const s = input.session_id || (input.transcript_path ? path.basename(input.transcript_path, '.jsonl') : '');
  return /^[\w-]+$/.test(s) ? s : '';   // it becomes a file name
};
const stateFile = (s) => path.join(DIR, `${s}.json`);
/** { mark, said, off, ctx, same } of one session; {} when there is none. */
function load(s) { try { return JSON.parse(fs.readFileSync(stateFile(s), 'utf8')); } catch (e) { return {}; } } // CHECK-OK: no state yet
/** Written beside and renamed over: a read during a write in place gave {}, and the next save lost the mark and the count. */
function save(s, st) {
  fs.mkdirSync(DIR, { recursive: true });
  const text = JSON.stringify(st) + '\n', tmp = `${stateFile(s)}.${process.pid}.tmp`;
  try { fs.writeFileSync(tmp, text); fs.renameSync(tmp, stateFile(s)); } catch (e) { // CHECK-OK: Windows refuses a rename over a file another process has open - then in place, as before
    try { fs.unlinkSync(tmp); } catch (e2) { /* not written */ } // CHECK-OK: nothing to remove
    fs.writeFileSync(stateFile(s), text);
  }
}
const written = (f) => { try { return /\S/.test(fs.readFileSync(f, 'utf8')); } catch (e) { return false; } }; // CHECK-OK: missing, a folder or unreadable = no handover
const markOf = (st) => (st.mark && written(st.mark) ? st.mark : '');
const isHeld = (s) => fs.existsSync(path.join(HELD, s));
/** `held/` exists only while a session waits: compact-handover-nudge.sh then starts no node on a normal tool call. */
function hold(s, on) {
  if (on) { fs.mkdirSync(HELD, { recursive: true }); fs.writeFileSync(path.join(HELD, s), ''); return; }
  try { fs.unlinkSync(path.join(HELD, s)); } catch (e) { /* not held */ } // CHECK-OK: nothing to remove
  try { fs.rmdirSync(HELD); } catch (e) { /* another session waits, or none did */ } // CHECK-OK: a folder in use stays
}
/** Files of ended sessions. A session that ended while it was held left its marker, and every tool call of the brain then
 * started node (review of #1192); a waiting session renews its marker with each hold. */
function sweep(dir, days) {
  let names; try { names = fs.readdirSync(dir); } catch (e) { return; } // CHECK-OK: no folder, nothing to clear
  for (const n of names) {
    const p = path.join(dir, n);
    try { const st = fs.statSync(p); if (st.isFile() && Date.now() - st.mtimeMs > days * 864e5) fs.unlinkSync(p); } catch (e) { /* gone meanwhile */ } // CHECK-OK: another session cleared it
  }
}
function record(data) {
  try {
    fs.mkdirSync(STATE, { recursive: true });
    fs.appendFileSync(path.join(STATE, 'handover-context.jsonl'), JSON.stringify({ ts: new Date().toISOString(), ...data }) + '\n');
  } catch (e) { /* a record never decides */ } // CHECK-OK: bookkeeping only
}

/** Context of the last request in the transcript: input + cache read + cache write; 0 when none is readable. */
function contextSize(file) {
  let buf;
  try {
    const size = fs.statSync(file).size;
    const start = Math.max(0, size - TAIL);
    buf = Buffer.alloc(size - start);
    const fd = fs.openSync(file, 'r');
    try { fs.readSync(fd, buf, 0, buf.length, start); } finally { fs.closeSync(fd); }
  } catch (e) { return 0; } // CHECK-OK: unreadable = size unknown, asks nothing
  let last = 0;
  for (const line of buf.toString('utf8').split('\n')) {
    if (!line.includes('"usage"')) continue;
    let r; try { r = JSON.parse(line); } catch (e) { continue; } // CHECK-OK: the first line of the tail may be cut
    const u = r && r.type === 'assistant' && !r.isSidechain && r.message && r.message.usage;
    if (!u) continue;
    const n = (u.input_tokens || 0) + (u.cache_read_input_tokens || 0) + (u.cache_creation_input_tokens || 0);
    if (n > 0) last = n;
  }
  return last;
}

/** The question for this session if one is due now, else null; it counts as asked. */
function ask(input, event) {
  const cfg = config();
  const s = sessionOf(input);
  if (!cfg || !s) return null;
  const st = load(s);
  if (st.off || markOf(st)) return null;
  const ctx = contextSize(input.transcript_path);
  const step = ctx > cfg.threshold_tokens ? Math.floor((ctx - cfg.threshold_tokens) / cfg.step_tokens) : (isHeld(s) ? -1 : null);
  if (step === null || step <= (st.said ?? -2)) return null;
  save(s, { ...st, said: step });
  record({ session: s, event, ctx, level: step });
  return { ctx: Math.round(ctx / 1000), call: `node "${__filename.replace(/\\/g, '/')}" ready --session ${s} <handover-path>` };
}
const WHAT = 'state, open ends, running agents and watches with their ids, open questions word for word, next steps';

function stop(input) {
  if (input.stop_hook_active || input.subagent || input.hook_event_name === 'SubagentStop') return '';
  const q = ask(input, 'hold');
  return q ? `HANDOVER-CONTEXT: context ${q.ctx}k tokens - write the full handover now into a versioned file (${WHAT}; no release ` +
    'line, no shutdown). Let running agents finish or name them in it. Then mark it: ' + q.call + ' - the auto-compaction waits ' +
    'for that mark, and this session goes on from the handover. Tell the operator so, then re-issue the WHOLE closing message.' : '';
}

function nudge(input) {
  sweep(HELD, HELD_DAYS);
  try { fs.rmdirSync(HELD); } catch (e) { /* a session waits */ } // CHECK-OK: a folder in use stays
  if (input.agent_id) return '';   // a sub-agent never hands over
  const q = ask(input, 'nudge');
  return q ? `HANDOVER-CONTEXT: context ${q.ctx}k tokens, the auto-compaction waits for your handover. At the next clean point of ` +
    `this turn write it into a versioned file (${WHAT}) and mark it: ${q.call}. Then go on with the work; no need to end the turn.` : '';
}

/** PreCompact: { code, out, err }. */
function pre(input) {
  const cfg = config();
  const s = sessionOf(input);
  if (!cfg || !s || input.agent_id) return { code: 0 };   // a sub-agent never hands over; the context read here is its parent's
  const st = load(s);
  const mark = markOf(st);
  const keep = mark ? `Keep everything the handover ${mark} does not hold: running agents, watches and background jobs with their ` +
    'ids, open questions to the operator word for word, the current order and its condition. The handover file is ' +
    'authoritative; where this summary differs, the file wins.' : '';
  if (input.trigger !== 'auto') return { code: 0, out: keep };
  if (mark && !st.off) { record({ session: s, event: 'pre', allowed: true }); return { code: 0, out: keep }; }
  const ctx = contextSize(input.transcript_path);
  const same = st.ctx === ctx ? (st.same || 0) + 1 : 1;
  if (ctx >= cfg.hard_tokens || same >= SAME_CONTEXT) {
    record({ session: s, event: 'pre', allowed: true, forced: ctx >= cfg.hard_tokens ? 'hard_tokens' : 'same context', ctx });
    return { code: 0, out: keep || 'No handover was marked before the window filled. Keep every open order, running agent, watch, ' +
      'question and decision of this session in the summary; nothing may be dropped.' };
  }
  save(s, { ...st, ctx, same });
  if (same === 1) record({ session: s, event: 'pre', allowed: false, ctx, off: !!st.off });
  // another session may clear the folder between its two steps: without the marker the hold still stands
  if (!st.off) try { hold(s, true); } catch (e) { /* the next hold writes it */ } // CHECK-OK: only the mid-turn reminder waits for it
  return { code: 2, err: st.off ? 'compact-handover: auto-compaction is switched off for this session (`on --session <id>` switches it back).'
    : 'compact-handover: auto-compaction held - no handover is marked ready for this session yet. The session goes on uncompacted.' };
}

function post(input) {
  const s = sessionOf(input);
  if (input.agent_id || input.source !== 'compact' || !config() || !s) return '';
  const st = load(s);
  const mark = markOf(st);
  record({ session: s, event: 'compact', handover: mark || null });
  hold(s, false);
  save(s, st.off ? { off: true } : {});   // the mark is used up, the steps start over
  sweep(DIR, KEEP_DAYS);
  return mark ? `-> Claude: this session was compacted after a handover. Read the WHOLE handover first: ${mark} - it wins over the ` +
    'summary. Then go on from its next steps; tell the operator in one line that the session goes on after compaction.' : '';
}

function command(mode, rest) {
  const i = rest.indexOf('--session');
  const s = i >= 0 ? sessionOf({ session_id: rest[i + 1] }) : '';
  const file = rest.filter((a, j) => i < 0 || (j !== i && j !== i + 1))[0];
  if (!s || (mode === 'ready' && !file)) { console.error('usage: compact-handover.cjs ready --session <id> <handover-file> | off|on --session <id>'); return 2; }
  const st = load(s);
  if (mode === 'ready') {
    const abs = path.resolve(file);
    if (!written(abs)) { console.error(`compact-handover: no such handover file, or it is empty: ${abs}`); return 1; }
    save(s, { ...st, mark: abs });
    hold(s, false);
    record({ session: s, event: 'ready', path: abs });
    console.log(`compact-handover: ready - the next auto-compaction of ${s} goes ahead and resumes from ${abs}`);
  } else {
    save(s, { ...st, off: mode === 'off' });
    if (mode === 'off') hold(s, false);
    record({ session: s, event: mode });
    console.log(`compact-handover: auto-compaction ${mode === 'off' ? 'OFF' : 'on again'} for ${s}`);
  }
  return 0;
}

if (require.main === module) {
  const [mode, ...rest] = process.argv.slice(2);
  if (['ready', 'on', 'off'].includes(mode)) hookExit(command(mode, rest));
  let buf = '';
  process.stdin.on('data', (c) => { buf += c; });
  process.stdin.on('end', () => {
    let code = 0;
    try {
      const input = JSON.parse(buf);
      if (mode === 'pre') {
        const r = pre(input);
        if (r.out) process.stdout.write(r.out + '\n');
        if (r.err) process.stderr.write(r.err + '\n');
        code = r.code;
      } else if (mode === 'stop') {
        const reason = stop(input);
        if (reason) process.stdout.write(JSON.stringify({ decision: 'block', reason }) + '\n');
      } else if (mode === 'nudge') {
        const t = nudge(input);
        if (t) process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PostToolUse', additionalContext: t } }) + '\n');
      } else if (mode === 'post') {
        const t = post(input);
        if (t) process.stdout.write(t + '\n');
      }
    } catch (e) { code = 0; } // CHECK-OK: an error never holds a compaction or a turn
    hookExit(code);
  });
}

module.exports = { contextSize, SAME_CONTEXT };
