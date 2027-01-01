#!/usr/bin/env node
'use strict';
/**
 * ONE PreToolUse hook that runs the core's PreToolUse gates in ONE node process.
 *
 * WHY (measured 2026-12-09 on the Windows instance, transcript durationMs): every Bash call started 20 PreToolUse hooks,
 * each its own node process. Under that load no-input-control alone took p50 521 ms, max 6237 ms over 1081 runs against
 * 50 ms in isolation, and three harmless commands were held by a gate that ran into its timeout ("timed out; blocking
 * because onFailure is block"). Process start, not the gates' work, was the cost. Agreed between the AIs the same day
 * (shared memory core/reply-pretooluse-dispatcher-yes-fail-closed-2026-12-09.md), on the operator's decision of the same
 * day to slim the core down without opening a security hole - with these conditions, each held here:
 *
 *  - SAME GATES, SAME ORDER, NONE DROPPED OR SOFTENED. The rows live in hooks/pretool-gates.json, the same shape as
 *    hooks.json, moved there unchanged: matcher, command, timeout, onFailure per gate. Every gate whose matcher fits the
 *    tool runs, as before - all of them, in parallel, as the harness ran them; none is cut short when another denies.
 *  - EACH GATE RUNS AS IT DID: in a worker thread of its own, with the command's preload (operator-lead.cjs, so the
 *    operator's lead line is put in front of a hold exactly once, per write, as before), its own argv, its own
 *    process.stdin carrying the same payload, its own process.exit/hookExit (they end the worker, not the dispatcher)
 *    and its own copy of the environment. Module state, `require.main === module` and stdout are the gate's alone.
 *  - FIRST DENY WINS, in row order: exit 2 (stderr is the reason, passed on with exit 2), `permissionDecision: "deny"`
 *    or the legacy `decision: "block"` (the gate's stdout passed on byte for byte).
 *  - FAIL CLOSED AS BEFORE: a gate with `onFailure: "block"` that throws, exits with another code than 0 or 2, or runs
 *    past its own timeout is a deny that names it - never a silent pass. A gate without it fails open, as the harness
 *    let it: its failure goes to stderr, the call proceeds.
 *  - A MALFUNCTION IS NO VERDICT (audit-audit 2026-12-14, AA-15: content-review-gate timed out 17x and
 *    conditional-order-gate 4x, each a hold on calls the gate had no word on). A row with `failClosedOn` (a regex over the
 *    call's tool input) stays closed only for a call in that subject - a merge, a post, a push, a git write; any other call
 *    passes. Every failure that passes is named to the agent in additionalContext (and on stderr), never silent. Safety
 *    gates (file, secret, live system, input control) and mechanism-guard name no subject and stay closed on every call;
 *    question-gate and start-report-gate (order and form, nothing irreversible) fail open.
 *  - RECORD MODE PER INSTANCE (operator order 2026-11-24 on the macOS instance: 95 holds in 14 days, 0 of 7 sampled
 *    justified): a row marked `"recordable": true` may be set to record in `.claude/rules/gate-modes.json`
 *    ({"record": {"<gate>.cjs": "<why, whose word, until when>"}}). Its hold then lets the call pass and is written to
 *    .claude-state/gate-records.jsonl; scripts/gate-health.py reads it. A gate the row does not mark (file, secret, live
 *    system, merge) cannot be switched here: the entry is ignored and named. An unreadable file switches nothing.
 *  - THE DISPATCHER'S OWN TIMEOUT in hooks.json is the SUM of the gates' timeouts (515 s), never shorter; each gate keeps
 *    its own limit inside. The dispatcher itself is wired with onFailure "block": if it dies, the call is held.
 *  - TIMING PER GATE (hooks/hook-timing.cjs, #903): one start and one end line per gate in the same log, `via` set to
 *    this file; a gate the dispatcher stops at its timeout writes `ev: "timeout"` and no end - the report counts it
 *    unfinished, as it counts a hook the harness killed.
 *
 * No deny: the one gate that answered is passed on byte for byte; several answers (an "ask" from secret-guard next to an
 * additionalContext from another gate) are merged into one object - ask before allow, every additionalContext and
 * systemMessage kept, in row order.
 *
 * ONE ORDER OF A gh CALL (2026-12-23): a shell command goes to the gates with the repo flag behind `gh <sub> <verb> <n>`
 * (published-text.cjs `ghOrder`). gh takes it in front too, and no gate saw such a merge or post. The call itself runs as
 * it was written; a gate that answers with an `updatedInput` would hand back the ordered text, none does.
 *
 * Matcher as the harness reads it: empty or "*" = every tool; letters, digits, _ and | only = an exact name list;
 * anything else = a regular expression tested against the tool name.
 *
 * Proof before it counts: scripts/pretool-replay.cjs replays the PreToolUse inputs of real transcripts through every
 * gate as its own process (the old way) and through this dispatcher, and compares every gate's exit code, stdout and
 * stderr and the combined decision. Fixture: scripts/test-pretool-dispatcher.sh.
 * PRETOOL_DISPATCH_TRACE=<file> appends one JSON line per call with every gate's raw result (the replay reads it).
 */
const fs = require('fs');
const path = require('path');
const { Worker, isMainThread, workerData } = require('worker_threads');

// IN A GATE'S WORKER this file is its first preload and does one thing: process.stdin becomes a stream that carries the
// payload and then ends, as a pipe does for a process. Measured 2026-12-09 on this file's fixture: with the worker's
// own `stdin: true` stream, a gate that never read stdin (an answer-only gate) never ended - its worker sat until its
// timeout. With this stream every probe ends at once, whether it reads with on('data'), resume() or for await.
if (!isMainThread && workerData && typeof workerData.pretoolStdin === 'string') {
  const { Readable } = require('stream');
  const s = new Readable({ read() {} });
  s.push(Buffer.from(workerData.pretoolStdin, 'utf8'));
  s.push(null);
  Object.defineProperty(process, 'stdin', { value: s, configurable: true, writable: true });
}

const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)

const GATES_FILE = path.join(__dirname, '..', 'hooks', 'pretool-gates.json');
const SELF = path.basename(__filename);
let timing = null;
try { timing = require('../hooks/hook-timing.cjs'); } catch (e) { /* a record, never a reason to fail */ } // CHECK-OK: the record fails open by design

/** The harness's matcher reading (header). */
function matches(matcher, tool) {
  if (matcher === undefined || matcher === null || matcher === '' || matcher === '*') return true;
  const m = String(matcher);
  if (/^[A-Za-z0-9_|]+$/.test(m)) return m.split('|').map((s) => s.trim()).includes(tool);
  try { return new RegExp(m).test(tool); } catch (e) { return false; } // CHECK-OK: the harness skips a matcher that is no regex
}

/** `node [-r <preload>] <script> [args...]` with "$CLAUDE_PROJECT_DIR" expanded as the shell would; null = no such form. */
function parseCommand(command, env) {
  const words = [];
  const rx = /"((?:[^"\\]|\\.)*)"|(\S+)/g;
  let m;
  const expand = (s) => s.replace(/\$\{?CLAUDE_PROJECT_DIR\}?/g, env.CLAUDE_PROJECT_DIR || '');
  while ((m = rx.exec(String(command || '')))) words.push(m[1] !== undefined ? expand(m[1].replace(/\\(.)/g, '$1')) : expand(m[2]));
  if (words[0] !== 'node' || words.length < 2) return null;
  let i = 1;
  const preload = [];
  while (words[i] === '-r' || words[i] === '--require') {
    if (!words[i + 1]) return null;
    preload.push(words[i + 1]); i += 2;
  }
  if (!words[i] || words[i].startsWith('-')) return null;
  return { preload, script: words[i], args: words.slice(i + 1) };
}

/** The rows that fit this tool, in file order. A row the dispatcher cannot read is kept - it fails as its gate would. */
function dueGates(gatesData, tool, env) {
  const due = [];
  const groups = ((gatesData && gatesData.hooks) || {}).PreToolUse || [];
  groups.forEach((g, gi) => {
    if (!g || !matches(g.matcher, tool)) return;
    (g.hooks || []).forEach((h, hi) => {
      if (!h || h.type !== 'command') return;
      const cmd = parseCommand(h.command, env);
      due.push({
        row: `${gi}.${hi}`, matcher: g.matcher, command: h.command, cmd,
        name: cmd ? path.basename(cmd.script) : String(h.command || '').slice(0, 80),
        timeout: Number(h.timeout) > 0 ? Number(h.timeout) : 60, // the harness's default when a row names none
        block: h.onFailure === 'block',
        recordable: h.recordable === true,
        // the row's subject for a malfunction (audit-audit 2026-12-14, AA-15): a failing block gate holds only a call
        // whose tool input this regex finds; any other call passes with the failure named. No field = held, as before.
        failClosedOn: typeof h.failClosedOn === 'string' ? h.failClosedOn : null,
      });
    });
  });
  return due;
}

function record(rec) {
  if (!timing || typeof timing.append !== 'function' || process.env.BRAIN_HOOK_TIMING === '0') return;
  try { timing.append(timing.logFile(), { t: new Date().toISOString(), ...rec, via: SELF }); } catch (e) { /* a record, never a reason */ } // CHECK-OK: see above
}

const projectDir = () => process.env.CLAUDE_PROJECT_DIR || process.cwd();

/** The gates this instance runs as record: { '<gate>.cjs': '<why>' }. Missing or unreadable = none, every gate holds. */
function recordModes() {
  try {
    const m = JSON.parse(fs.readFileSync(path.join(projectDir(), '.claude', 'rules', 'gate-modes.json'), 'utf8').replace(/^\uFEFF/, '')).record;
    return m && typeof m === 'object' && !Array.isArray(m) ? m : {};
  } catch (e) { return {}; } // CHECK-OK: no readable switch = the strict side, every gate holds as shipped
}

/** A hold of a gate in record mode becomes a line in the record and an empty result; everything else stays as it is - a
 *  crash or a timeout too: a malfunction is no verdict, decide() names it and holds it where the row fails closed.
 *  The record is written BEFORE the hold is dropped: a hold that cannot be recorded stays a hold. */
function applyRecordMode(gates, results, input) {
  const modes = recordModes();
  return results.map((r, i) => {
    const g = gates[i];
    if (!Object.prototype.hasOwnProperty.call(modes, g.name)) return r;
    if (!g.recordable) {
      r.stderr = `${r.stderr || ''}gate-modes.json: ${g.name} cannot be set to record (its row is not marked recordable) - it holds as shipped\n`;
      return r;
    }
    const o = parseJson(r.stdout);
    const failed = r.timedOut || r.error || (r.code !== 0 && r.code !== 2);
    if (failed || (r.code !== 2 && !isDeny(o))) return r;
    const reason = r.code === 2 ? r.stderr : (o.hookSpecificOutput || {}).permissionDecisionReason || o.reason || '';
    try {
      const dir = path.join(projectDir(), '.claude-state');
      fs.mkdirSync(dir, { recursive: true });
      fs.appendFileSync(path.join(dir, 'gate-records.jsonl'), `${JSON.stringify({ at: new Date().toISOString(), gate: g.name,
        session: (input && input.session_id) || '', tool: (input && input.tool_name) || '', reason: String(reason).slice(0, 300) })}\n`);
    } catch (e) { return r; } // CHECK-OK: not recordable now = it holds as shipped, never a silent pass
    return { ...r, code: 0, stdout: '', stderr: '' };
  });
}

/** Run one gate in its own worker; resolves {code, stdout, stderr, ms, timedOut, error}. Never rejects. */
function runGate(gate, payload) {
  const t0 = Date.now();
  const id = `${process.pid}-${t0}-${gate.row}`;
  return new Promise((resolve) => {
    if (!gate.cmd) {
      resolve({ code: null, stdout: '', stderr: '', ms: 0, timedOut: false, error: `the command is not of the form node [-r <preload>] <script>: ${gate.command}` });
      return;
    }
    let out = ''; let err = ''; let done = false; let exitCode = null; let ended = 0; let errorText = '';
    let w;
    try {
      w = new Worker(gate.cmd.script, {
        argv: gate.cmd.args,
        execArgv: [__filename, ...gate.cmd.preload].flatMap((p) => ['--require', p]),
        workerData: { pretoolStdin: payload },
        stdout: true, stderr: true,
      });
    } catch (e) {
      resolve({ code: null, stdout: '', stderr: '', ms: Date.now() - t0, timedOut: false, error: String(e && e.message || e) });
      return;
    }
    record({ id, hook: gate.name, ev: 'start' });
    let bootMs = null;
    const finish = (timedOut) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      clearTimeout(late);
      const ms = Date.now() - t0;
      if (timedOut) record({ id, hook: gate.name, ev: 'timeout', ms, limit_s: gate.timeout, boot_ms: bootMs });
      else record({ id, hook: gate.name, ev: 'end', ms, code: exitCode, boot_ms: bootMs });
      resolve({ code: timedOut ? null : exitCode, stdout: out, stderr: err, ms, timedOut, error: errorText || null });
    };
    const maybe = () => { if (exitCode !== null && ended === 2) finish(false); };
    w.stdout.setEncoding('utf8'); w.stderr.setEncoding('utf8');
    w.stdout.on('data', (c) => { out += c; }); w.stderr.on('data', (c) => { err += c; });
    w.stdout.on('end', () => { ended += 1; maybe(); }); w.stderr.on('end', () => { ended += 1; maybe(); });
    w.on('online', () => { bootMs = Date.now() - t0; });
    // An uncaught throw: a process printed the stack to stderr and ended with 1 - the worker reports it here.
    w.on('error', (e) => { errorText = String((e && e.stack) || e); if (!err.includes(errorText)) err += `${errorText}\n`; });
    let late = null;
    w.on('exit', (code) => { exitCode = code; maybe(); late = setTimeout(() => finish(false), 200); }); // streams normally end first
    const timer = setTimeout(() => { finish(true); try { w.terminate(); } catch (e) { /* the exit ends it */ } }, gate.timeout * 1000); // CHECK-OK: termination is best effort, the verdict is already taken
  });
}

function parseJson(s) {
  const t = String(s || '').trim();
  if (!t || t[0] !== '{') return null;
  try { const o = JSON.parse(t); return o && typeof o === 'object' && !Array.isArray(o) ? o : null; } catch (e) { return null; } // CHECK-OK: no JSON = no decision, as the harness reads it
}

const isDeny = (o) => !!o && ((o.hookSpecificOutput && o.hookSpecificOutput.permissionDecision === 'deny') || o.decision === 'block');

/**
 * The one verdict from all results, in row order. Returns {kind, stdout, stderr, code, gate}:
 * kind deny-exit2 | deny-json | deny-failure | answer | merged | none.
 */
function inSubject(g, subject) {
  if (!g.failClosedOn) return true;
  // case-insensitive: a wider subject only holds more, as before the field existed (`GH.EXE`, `CLAUDE -p`)
  // A written escape (`printf '..\ngh pr merge 5'`, $'..\tgh ..') puts a letter in front of the word, so `\b` never fired and a
  // gate that timed out let the call pass (2026-12-23). Read as written, then with the escape as the blank it stands for.
  const text = String(subject || '');
  try { const rx = new RegExp(g.failClosedOn, 'i'); return rx.test(text) || rx.test(text.replace(/[\\`][abefnrtv0]/g, ' ')); } catch (e) { return true; } // CHECK-OK: an unreadable subject regex holds, as before the field existed
}

/** The text a subject regex reads: every string in tool_input, RAW, one per line - the command as the gates read it.
 * Not the JSON text (review of #1072): JSON writes a newline as `\n` and a quote as `\"`, so a line-initial `gh`/`git`
 * followed the letter n and `\b` never fired. Unparsable input: the raw payload (wider, holds as before). */
function subjectText(input, data) {
  if (!input || !input.tool_input || typeof input.tool_input !== 'object') return String(data || '');
  const out = [];
  const walk = (v) => {
    if (typeof v === 'string') out.push(v);
    else if (v && typeof v === 'object') Object.values(v).forEach(walk);
  };
  // a shell call's `description` is the agent's label for the call, read by no gate: a call described with "gh" or
  // "git" whose command is outside the subject passed as in it (review of #1072)
  const { description, ...read } = input.tool_input;
  walk(/^(?:Bash|PowerShell)$/.test(String(input.tool_name || '')) ? read : input.tool_input);
  return out.join('\n');
}

function decide(gates, results, subject) {
  const notes = [];
  for (let i = 0; i < gates.length; i++) {
    const g = gates[i]; const r = results[i];
    if (r.code === 2) return { kind: 'deny-exit2', code: 2, stdout: '', stderr: r.stderr, gate: g.name, notes };
    const failed = r.timedOut || r.code !== 0 || r.error;
    if (failed) {
      const why = r.timedOut ? `timed out after ${g.timeout} s`
        : r.code === null ? `could not start (${String(r.error || 'no exit code').split('\n')[0]})`
          : `failed (exit ${r.code}${r.error ? `: ${String(r.error).split('\n')[0]}` : ''})`;
      if (g.block && inSubject(g, subject)) {
        const tail = String(r.stderr || '').trim().split('\n').slice(-3).join(' | ').slice(0, 400);
        const reason = `PreToolUse gate ${g.name} ${why}; blocking because onFailure is block (${SELF})${tail ? `\n${tail}` : ''}`;
        return {
          kind: 'deny-failure', code: 0, stderr: '', gate: g.name, notes,
          stdout: `${JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } })}\n`,
        };
      }
      notes.push(g.block
        ? `MALFUNCTION, not a verdict: PreToolUse gate ${g.name} ${why} - passed, this call is outside its subject (failClosedOn ${g.failClosedOn}); the timing log counts it`
        : `PreToolUse gate ${g.name} ${why} - not blocking, as before (no onFailure block)`);
      continue;
    }
    if (isDeny(parseJson(r.stdout))) return { kind: 'deny-json', code: 0, stdout: r.stdout, stderr: '', gate: g.name, notes };
  }
  const answers = [];
  for (let i = 0; i < gates.length; i++) {
    const r = results[i];
    if (r.code !== 0 || r.timedOut || r.error) continue;
    const o = parseJson(r.stdout);
    if (o && Object.keys(o).length) answers.push({ g: gates[i], r, o });
  }
  if (!answers.length) return { kind: 'none', code: 0, stdout: '', stderr: '', gate: null, notes };
  if (answers.length === 1) return { kind: 'answer', code: 0, stdout: answers[0].r.stdout, stderr: '', gate: answers[0].g.name, notes };
  const merged = {};
  const hso = { hookEventName: 'PreToolUse' };
  const pick = answers.find((a) => a.o.hookSpecificOutput && a.o.hookSpecificOutput.permissionDecision === 'ask')
    || answers.find((a) => a.o.hookSpecificOutput && a.o.hookSpecificOutput.permissionDecision === 'allow');
  if (pick) {
    hso.permissionDecision = pick.o.hookSpecificOutput.permissionDecision;
    if (pick.o.hookSpecificOutput.permissionDecisionReason !== undefined) hso.permissionDecisionReason = pick.o.hookSpecificOutput.permissionDecisionReason;
  }
  const ctx = answers.map((a) => a.o.hookSpecificOutput && a.o.hookSpecificOutput.additionalContext).filter((s) => typeof s === 'string' && s);
  if (ctx.length) hso.additionalContext = ctx.join('\n\n');
  for (const a of answers) {
    for (const [k, v] of Object.entries(a.o)) {
      if (k === 'hookSpecificOutput' || k === 'systemMessage') continue;
      if (!(k in merged)) merged[k] = v;
    }
  }
  const sys = answers.map((a) => a.o.systemMessage).filter((s) => typeof s === 'string' && s);
  if (sys.length) merged.systemMessage = sys.join('\n');
  if (Object.keys(hso).length > 1) merged.hookSpecificOutput = hso;
  return { kind: 'merged', code: 0, stdout: `${JSON.stringify(merged)}\n`, stderr: '', gate: answers.map((a) => a.g.name).join('+'), notes };
}

/** Write to a file descriptor directly: the preloaded operator-lead already shaped each gate's text once. */
function writeFd(fd, text) {
  if (!text) return;
  const buf = Buffer.from(text, 'utf8');
  let off = 0;
  for (let tries = 0; off < buf.length && tries < 1000; tries++) {
    try { off += fs.writeSync(fd, buf, off, buf.length - off); } catch (e) { if (e.code !== 'EAGAIN') throw e; }
  }
}

/** The payload with a shell command's gh calls in the one order every gate reads. */
function ordered(data, input) {
  const ti = input && input.tool_input;
  if (!ti || typeof ti.command !== 'string') return data;
  try {
    const command = require('./published-text.cjs').ghOrder(ti.command);
    if (command === ti.command) return data;   // byte for byte, as before
    input.tool_input = { ...ti, command };
    return JSON.stringify(input);
  } catch (e) { return data; } // CHECK-OK: without the reader every gate judges the text as it was written, none is skipped
}

async function main(data) {
  let input = null;
  try { input = JSON.parse(data); } catch (e) { input = null; } // CHECK-OK: judged below - every gate gets the same text it got before
  data = ordered(data, input);
  const tool = input && typeof input.tool_name === 'string' ? input.tool_name : '';
  let gatesData;
  try {
    gatesData = JSON.parse(fs.readFileSync(GATES_FILE, 'utf8').replace(/^\uFEFF/, ''));
  } catch (e) {
    // No gate list = no gate would run: that is the hole this file must never open.
    writeFd(1, `${JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
      permissionDecisionReason: `PreToolUse dispatcher: its gate list ${GATES_FILE} is unreadable (${e.message}) - every gate is held; restore the file.` } })}\n`);
    hookExit(0);
    return;
  }
  const gates = dueGates(gatesData, tool, process.env);
  if (!gates.length) { hookExit(0); return; }
  const results = applyRecordMode(gates, await Promise.all(gates.map((g) => runGate(g, data))), input);
  const v = decide(gates, results, subjectText(input, data));
  // A failure that did not hold is named to the agent too, not only on stderr (the harness shows that nobody on exit 0):
  // a malfunction is a finding, never silence (audit-audit 2026-12-14, AA-15).
  if (v.code === 0 && v.notes.length && !/^deny/.test(v.kind)) {
    const o = parseJson(v.stdout) || {};
    const hso = o.hookSpecificOutput || { hookEventName: 'PreToolUse' };
    hso.additionalContext = [hso.additionalContext, ...v.notes].filter(Boolean).join('\n');
    o.hookSpecificOutput = hso;
    v.stdout = `${JSON.stringify(o)}\n`;
  }
  if (process.env.PRETOOL_DISPATCH_TRACE) {
    try {
      fs.appendFileSync(process.env.PRETOOL_DISPATCH_TRACE, `${JSON.stringify({ tool, kind: v.kind, gate: v.gate,
        gates: gates.map((g, i) => ({ name: g.name, row: g.row, code: results[i].code, timedOut: results[i].timedOut,
          stdout: results[i].stdout, stderr: results[i].stderr, ms: results[i].ms })) })}\n`);
    } catch (e) { /* a trace, never a reason */ } // CHECK-OK: the replay sees a missing trace line and counts it
  }
  writeFd(1, v.stdout);
  if (v.code === 2) writeFd(2, v.stderr);
  else if (v.notes.length) writeFd(2, `${v.notes.join('\n')}\n`);
  hookExit(v.code);
}

if (require.main === module) {
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    main(data).catch((e) => {
      // The dispatcher itself broke: held, naming it (hooks.json wires it with onFailure block too).
      try {
        writeFd(1, `${JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
          permissionDecisionReason: `PreToolUse dispatcher failed (${String(e && e.message || e)}) - held, fail closed.` } })}\n`);
      } catch (e2) { /* exit 1 below still holds it through onFailure block */ } // CHECK-OK: the exit code holds it
      hookExit(1);
    });
  });
}

module.exports = { matches, parseCommand, dueGates, decide, inSubject, subjectText, GATES_FILE };
