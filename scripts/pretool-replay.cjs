#!/usr/bin/env node
'use strict';
/**
 * pretool-replay.cjs - the proof for helpers/pretool-dispatcher.cjs: the PreToolUse inputs of real transcripts, run
 * through every gate as its own process (the way the harness ran them before) and through the dispatcher, compared
 * gate by gate and as one decision.
 *
 * WHY (condition of the macOS instance, 2026-12-09, shared memory core/reply-pretooluse-dispatcher-yes-fail-closed-
 * 2026-12-09.md): "replay the PreToolUse inputs of real transcripts through old and new and compare every decision (zero
 * differences), plus the timing on both OS". This script is that replay, so the other OS runs the same thing.
 *
 * It never runs a tool call: an input is only handed to the gates, which judge it. Two sandboxes (old, new), each a
 * fresh project root with `core` linked to the core under test and copies of the brain's .claude/, config/, scripts/
 * and docs/maintenance/ - whatever the gates write (state, logs, registers) lands there, and both sides see the same
 * sequence of inputs, so a gate's state evolves the same way on both. Made inert on both sides alike: a live-watchdog
 * check (it would run a command against a live system) becomes `node -e "process.exit(0)"`, and decision-register's
 * model call a stub that answers `{}` (no verdict - its documented fail-open), so the replay costs nothing and touches
 * no program. Git and gh calls of the gates stay real (read-only).
 *
 * Usage: node scripts/pretool-replay.cjs --transcripts <dir> --brain <brain root> --work <empty scratch dir>
 *          [--core <core root, default this repo>] [--max 600] [--files 40]
 * Prints one summary; exit 0 = zero differences. Details: <work>/replay-report.json.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const args = process.argv.slice(2);
const arg = (k, d) => { const i = args.indexOf(k); return i >= 0 && args[i + 1] ? args[i + 1] : d; };
const CORE = path.resolve(arg('--core', path.join(__dirname, '..')));
const TX = arg('--transcripts');
const BRAIN = arg('--brain');
const WORK = arg('--work');
const MAX = Number(arg('--max', '600'));
const FILES = Number(arg('--files', '40'));
// default: half of --max each way, so neither path crowds the other out at any --max
const ALLOWED = Number(arg('--allowed', String(Math.ceil(MAX / 2))));
if (!TX || !BRAIN || !WORK) { console.error('usage: pretool-replay.cjs --transcripts <dir> --brain <root> --work <dir> [--core <dir>] [--max N] [--allowed N] [--files N]'); process.exit(2); }

const D = require(path.join(CORE, 'helpers', 'pretool-dispatcher.cjs'));
const TAIL = 8 * 1024 * 1024;

// ---------- 1. inputs from transcripts
function textOf(c) {
  if (typeof c === 'string') return c;
  if (Array.isArray(c)) return c.map((b) => (b && typeof b.text === 'string' ? b.text : '')).join('\n');
  return '';
}
const DENY_TEXT = /PreToolUse:[^\n]{0,80}hook error|PreToolUse[^\n]{0,40}(?:blocked|denied)/;

function collect() {
  const files = fs.readdirSync(TX).filter((f) => f.endsWith('.jsonl')).map((f) => path.join(TX, f))
    .map((f) => ({ f, st: fs.statSync(f) }))
    .filter((x) => x.st.size < 160 * 1024 * 1024 && Date.now() - x.st.mtimeMs > 10 * 60 * 1000) // not a running session
    .sort((a, b) => b.st.mtimeMs - a.st.mtimeMs).slice(0, FILES).map((x) => x.f);
  const uses = [];
  for (const f of files) {
    const buf = fs.readFileSync(f);
    const denied = new Set();
    const lines = [];
    let off = 0;
    while (off < buf.length) {
      let nl = buf.indexOf(10, off); if (nl < 0) nl = buf.length;
      lines.push([off, nl + 1]); off = nl + 1;
    }
    const recs = [];
    let mode = 'default';
    for (const [s, e] of lines) {
      let d; try { d = JSON.parse(buf.toString('utf8', s, e)); } catch (err) { continue; } // CHECK-OK: a torn line is no input
      if (d.permissionMode) mode = d.permissionMode;
      const a = d.attachment;
      if (a && a.hookEvent === 'PreToolUse' && a.type === 'hook_blocking_error' && a.toolUseID) denied.add(a.toolUseID);
      const content = d.message && Array.isArray(d.message.content) ? d.message.content : [];
      for (const b of content) {
        if (b && b.type === 'tool_result' && DENY_TEXT.test(textOf(b.content))) denied.add(b.tool_use_id);
        if (b && b.type === 'tool_use' && d.type === 'assistant' && !d.isSidechain) recs.push({ b, end: e, cwd: d.cwd, sid: d.sessionId, mode });
      }
    }
    for (const r of recs) uses.push({ file: f, buf, end: r.end, cwd: r.cwd, sid: r.sid, mode: r.mode, id: r.b.id, tool: r.b.name, input: r.b.input || {}, denied: denied.has(r.b.id) });
  }
  return uses;
}

const QUOTA = { Bash: 260, PowerShell: 40, Edit: 50, Write: 45, MultiEdit: 5, NotebookEdit: 5, Read: 30, Grep: 15, Glob: 10,
  Agent: 25, Workflow: 10, AskUserQuestion: 30, Monitor: 10, mcp: 45, other: 20 };
function select(uses) {
  let seed = 20261209;
  const rnd = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };
  const shuffle = (a) => a.map((u) => ({ u, k: rnd() })).sort((x, y) => x.k - y.k).map((x) => x.u);
  const rest = shuffle(uses.filter((u) => !u.denied));
  const allowed = [];
  const taken = new Set();
  const n = {};
  const take = (limit) => {
    for (const u of rest) {
      if (allowed.length >= limit) break;
      if (taken.has(u)) continue;
      const cat = u.tool.startsWith('mcp__') ? 'mcp' : (QUOTA[u.tool] !== undefined ? u.tool : 'other');
      n[cat] = n[cat] || 0;
      if (n[cat] >= QUOTA[cat]) continue;
      n[cat]++; taken.add(u); allowed.push(u);
    }
  };
  // the allowed path is the dispatcher's common case: it gets its share first, so many known
  // denials can no longer crowd it out (macOS replay 2026-12-09: 1053 denials, 0 allowed at --max 600)
  take(Math.min(ALLOWED, MAX));
  const denied = shuffle(uses.filter((u) => u.denied)).slice(0, Math.max(0, MAX - allowed.length));
  take(MAX - denied.length);
  const pick = denied.concat(allowed);
  // in transcript order, so state the gates keep (cooldowns, once-per-session) evolves as it did
  return pick.sort((a, b) => (a.file === b.file ? a.end - b.end : a.file < b.file ? -1 : 1));
}

// ---------- 2. sandboxes
function copyDir(src, dst) {
  if (!fs.existsSync(src)) return;
  fs.cpSync(src, dst, { recursive: true, filter: (p) => !/[\\/](\.git|node_modules|__pycache__)$/.test(p) });
}
function sandbox(name) {
  const root = path.join(WORK, name);
  fs.rmSync(root, { recursive: true, force: true });
  fs.mkdirSync(root, { recursive: true });
  fs.symlinkSync(CORE, path.join(root, 'core'), 'junction');
  for (const d of ['.claude', 'config', 'scripts', path.join('docs', 'maintenance')]) copyDir(path.join(BRAIN, d), path.join(root, d));
  for (const f of ['CLAUDE.md', '.gitmodules']) if (fs.existsSync(path.join(BRAIN, f))) fs.copyFileSync(path.join(BRAIN, f), path.join(root, f));
  fs.rmSync(path.join(root, '.claude-state'), { recursive: true, force: true });
  const lw = path.join(root, '.claude', 'rules', 'live-watchdog.json');
  try {
    const d = JSON.parse(fs.readFileSync(lw, 'utf8').replace(/^\uFEFF/, ''));
    for (const s of d.suites || []) s.check = ['node', '-e', 'process.exit(0)'];
    fs.writeFileSync(lw, JSON.stringify(d, null, 2));
  } catch (e) { /* no live-watchdog data: nothing to make inert */ } // CHECK-OK: absent file = inert already
  return root;
}

// ---------- 3. running
function run(argv, payload, env, cwd, timeoutMs) {
  return new Promise((resolve) => {
    const t0 = process.hrtime.bigint();
    const p = spawn(process.execPath, argv, { cwd, env, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
    let out = ''; let err = ''; let timedOut = false;
    p.stdout.setEncoding('utf8'); p.stderr.setEncoding('utf8');
    p.stdout.on('data', (c) => { out += c; }); p.stderr.on('data', (c) => { err += c; });
    const timer = setTimeout(() => { timedOut = true; try { p.kill(); } catch (e) { /* gone */ } }, timeoutMs); // CHECK-OK: best effort kill
    p.on('error', (e) => { err += String(e.message); });
    p.on('close', (code) => {
      clearTimeout(timer);
      resolve({ code: timedOut ? null : code, stdout: out, stderr: err, timedOut, ms: Number(process.hrtime.bigint() - t0) / 1e6 });
    });
    p.stdin.on('error', () => {});
    p.stdin.end(payload);
  });
}

function normalize(s, sb) {
  let t = String(s || '');
  for (const r of sb) {
    for (const v of [r, r.replace(/\\/g, '/'), r.replace(/\\/g, '\\\\'), JSON.stringify(r).slice(1, -1)]) t = t.split(v).join('<SB>');
  }
  return t.replace(/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z/g, '<T>');
}
const decisionOf = (v) => {
  if (v.code === 2) return 'deny';
  const o = (() => { try { return JSON.parse(String(v.stdout || '').trim()); } catch (e) { return null; } })(); // CHECK-OK: no JSON = no decision
  if (!o) return 'none';
  if ((o.hookSpecificOutput && o.hookSpecificOutput.permissionDecision === 'deny') || o.decision === 'block') return 'deny';
  return (o.hookSpecificOutput && o.hookSpecificOutput.permissionDecision) || (Object.keys(o).length ? 'answer' : 'none');
};
const reasonOf = (v) => {
  if (v.code === 2) return String(v.stderr || '').trim();
  try {
    const o = JSON.parse(String(v.stdout || '').trim());
    return [o.hookSpecificOutput && o.hookSpecificOutput.permissionDecisionReason, o.reason,
      o.hookSpecificOutput && o.hookSpecificOutput.additionalContext, o.systemMessage].filter(Boolean).join('\n');
  } catch (e) { return ''; } // CHECK-OK: no JSON = no reason
};
function pct(xs, p) { const s = [...xs].sort((a, b) => a - b); return s.length ? Math.round(s[Math.min(s.length - 1, Math.floor(p / 100 * s.length))]) : null; }

async function main() {
  fs.mkdirSync(WORK, { recursive: true });
  const all = collect();
  const sel = select(all);
  const poolDenials = all.filter((u) => u.denied).length;
  const A = sandbox('old'); const B = sandbox('new');
  const stub = path.join(WORK, 'model-stub.cjs');
  fs.writeFileSync(stub, "process.stdout.write('{}\\n');\n");
  const txDir = path.join(WORK, 'tx'); fs.mkdirSync(txDir, { recursive: true });
  const trace = path.join(WORK, 'trace.jsonl'); fs.rmSync(trace, { force: true });
  const gatesData = JSON.parse(fs.readFileSync(D.GATES_FILE, 'utf8'));
  const lead = path.join(CORE, 'hooks', 'operator-lead.cjs');
  const disp = path.join(CORE, 'helpers', 'pretool-dispatcher.cjs');
  const baseEnv = { ...process.env, DECISION_REGISTER_BIN: stub };
  delete baseEnv.PRETOOL_DISPATCH_TRACE;
  const res = { inputs: 0, byTool: {}, knownDenials: 0, oldDeny: 0, newDeny: 0, gateRuns: 0, gateDiffs: [], finalDiffs: [],
    timing: { all: { old: [], new: [] }, Bash: { old: [], new: [] } }, oldKinds: {}, newKinds: {} };
  for (let i = 0; i < sel.length; i++) {
    const u = sel[i];
    const tx = path.join(txDir, `${i}.jsonl`);
    const from = Math.max(0, u.end - TAIL);
    let start = from === 0 ? 0 : u.buf.indexOf(10, from) + 1;
    fs.writeFileSync(tx, u.buf.subarray(start, u.end));
    const cwd = u.cwd && fs.existsSync(u.cwd) ? u.cwd : A;
    const payload = (sb) => JSON.stringify({ session_id: u.sid, transcript_path: tx, cwd, permission_mode: u.mode,
      hook_event_name: 'PreToolUse', tool_name: u.tool, tool_input: u.input, tool_use_id: u.id });
    // old: every due gate its own process, all at once (as the harness starts them)
    const envA = { ...baseEnv, CLAUDE_PROJECT_DIR: A };
    const due = D.dueGates(gatesData, u.tool, envA);
    const t0 = process.hrtime.bigint();
    const old = await Promise.all(due.map((g) => (g.cmd
      ? run([...g.cmd.preload.flatMap((p) => ['-r', p]), g.cmd.script, ...g.cmd.args], payload(A), envA, u.cwd && fs.existsSync(u.cwd) ? u.cwd : A, g.timeout * 1000)
      : Promise.resolve({ code: null, stdout: '', stderr: '', timedOut: false, ms: 0, error: 'unparsed' }))));
    const oldMs = Number(process.hrtime.bigint() - t0) / 1e6;
    const vOld = D.decide(due, old.map((r) => ({ ...r, error: r.error || null })));
    // new: the dispatcher, one process
    const envB = { ...baseEnv, CLAUDE_PROJECT_DIR: B, PRETOOL_DISPATCH_TRACE: trace };
    const before = fs.existsSync(trace) ? fs.readFileSync(trace, 'utf8').split('\n').filter(Boolean).length : 0;
    const nw = await run(['-r', lead, disp], payload(B), envB, u.cwd && fs.existsSync(u.cwd) ? u.cwd : B, 600000);
    const tl = fs.existsSync(trace) ? fs.readFileSync(trace, 'utf8').split('\n').filter(Boolean) : [];
    const tr = tl.length > before ? JSON.parse(tl[tl.length - 1]) : { gates: [], kind: 'none' };
    res.inputs++; res.byTool[u.tool.startsWith('mcp__') ? 'mcp__*' : u.tool] = (res.byTool[u.tool.startsWith('mcp__') ? 'mcp__*' : u.tool] || 0) + 1;
    if (u.denied) res.knownDenials++;
    res.timing.all.old.push(oldMs); res.timing.all.new.push(nw.ms);
    if (u.tool === 'Bash') { res.timing.Bash.old.push(oldMs); res.timing.Bash.new.push(nw.ms); }
    // gate by gate
    if (due.length && tr.gates.length !== due.length) res.gateDiffs.push({ i, tool: u.tool, what: `gate count old ${due.length} new ${tr.gates.length}` });
    due.forEach((g, k) => {
      const o = old[k]; const n = tr.gates[k] || {};
      res.gateRuns++;
      const diffs = [];
      if (n.name !== g.name) diffs.push(`name ${g.name} / ${n.name}`);
      if ((o.timedOut ? 'timeout' : o.code) !== (n.timedOut ? 'timeout' : n.code)) diffs.push(`exit ${o.timedOut ? 'timeout' : o.code} / ${n.timedOut ? 'timeout' : n.code}`);
      if (normalize(o.stdout, [A, B]) !== normalize(n.stdout, [A, B])) diffs.push('stdout');
      if (normalize(o.stderr, [A, B]).trim() !== normalize(n.stderr, [A, B]).trim()) diffs.push('stderr');
      if (diffs.length) res.gateDiffs.push({ i, tool: u.tool, gate: g.name, diffs, old: { code: o.code, stdout: o.stdout.slice(0, 600), stderr: o.stderr.slice(0, 600) }, new: { code: n.code, stdout: String(n.stdout || '').slice(0, 600), stderr: String(n.stderr || '').slice(0, 600) } });
    });
    // one decision
    const dOld = decisionOf(vOld); const dNew = decisionOf(nw);
    res.oldKinds[vOld.kind] = (res.oldKinds[vOld.kind] || 0) + 1; res.newKinds[tr.kind] = (res.newKinds[tr.kind] || 0) + 1;
    if (dOld === 'deny') res.oldDeny++;
    if (dNew === 'deny') res.newDeny++;
    const rOld = normalize(reasonOf(vOld), [A, B]); const rNew = normalize(reasonOf(nw), [A, B]);
    if (dOld !== dNew || rOld !== rNew || vOld.code !== nw.code) {
      res.finalDiffs.push({ i, tool: u.tool, id: u.id, old: { decision: dOld, kind: vOld.kind, code: vOld.code, reason: rOld.slice(0, 800) }, new: { decision: dNew, kind: tr.kind, code: nw.code, reason: rNew.slice(0, 800), stderr: nw.stderr.slice(0, 400) } });
    }
    if ((i + 1) % 50 === 0) process.stderr.write(`replay: ${i + 1}/${sel.length}\n`);
  }
  const t = (k) => ({ old: { p50: pct(res.timing[k].old, 50), p95: pct(res.timing[k].old, 95), max: pct(res.timing[k].old, 100) },
    new: { p50: pct(res.timing[k].new, 50), p95: pct(res.timing[k].new, 95), max: pct(res.timing[k].new, 100) }, n: res.timing[k].old.length });
  const summary = { node: process.version, os: `${os.platform()} ${os.release()}`, cpus: os.cpus().length, inputs: res.inputs, byTool: res.byTool,
    allowedInputs: res.inputs - res.knownDenials, knownDenials: res.knownDenials, oldDeny: res.oldDeny, newDeny: res.newDeny, oldKinds: res.oldKinds, newKinds: res.newKinds,
    gateRuns: res.gateRuns, gateDiffs: res.gateDiffs.length, finalDiffs: res.finalDiffs.length, timingMs: { Bash: t('Bash'), all: t('all') } };
  fs.writeFileSync(path.join(WORK, 'replay-report.json'), JSON.stringify({ summary, gateDiffs: res.gateDiffs, finalDiffs: res.finalDiffs }, null, 1));
  console.log(JSON.stringify(summary, null, 1));
  if (summary.allowedInputs === 0) console.error('replay: 0 allowed inputs - the common path went untested, this run proves nothing about it');
  const noDenials = summary.knownDenials === 0 && poolDenials > 0;
  if (noDenials) console.error(`replay: 0 of ${poolDenials} known denials replayed - the deny path went untested; raise --max or lower --allowed`);
  process.exitCode = res.gateDiffs.length || res.finalDiffs.length ? 1 : summary.allowedInputs === 0 || noDenials ? 2 : 0;
}

main().catch((e) => { console.error(e.stack || e); process.exitCode = 2; });
