#!/usr/bin/env node
'use strict';
/**
 * gpu-apps-gate.cjs - PreToolUse (mcp__.*): one GPU-heavy program per session; a call to a second one waits for the
 * operator's own yes to exactly that switch.
 *
 * WHY (operator order 2026-11-14 on the Windows instance, translated): "please do not work in both programs at the
 * same time, those are heavy GPU-bound tasks that send the PC away. Make it a rule and always ask whether I want you
 * to work in several GPU-heavy programs. But ALWAYS ASK." A session had a node tool's path tracer and a 3D program
 * cooking in one turn. The same day, a second time: a yes for one switch had stayed valid and let the next round
 * through unasked - so one yes covers ONE switch. Ran as instance machinery since 2026-11-14; ported because any brain
 * driving several GPU programs on one workstation has the same risk.
 *
 * How: the first call to a listed program makes it the session's active program. A call to another listed program is
 * denied and the denial is remembered (the transcript's length at that moment). The operator is asked through the
 * question tool - an order that merely needs the second program is NOT the yes. Their words are recorded with
 *     node core/helpers/gpu-apps-gate.cjs allow <program> "<the operator's words>" [--session <id>]
 * and checked at the next call by the core's ONE operator-word check (helpers/operator-word.cjs: every quote at least
 * three words, verbatim in what the operator typed or answered; a picked option counts with its question quoted
 * beside it) - and only against what the operator said AFTER the denial, so words from an earlier, unrelated message
 * open nothing. One yes covers one switch: the program becomes the active one, the way back asks again.
 * `allow-session <program> "<words>"` frees the active program and <program> for the rest of the session (only when
 * the operator said so in words after the denial, checked the same way).
 * Fail closed on the switch: an unreadable transcript, or a core without helpers/operator-word.cjs, leaves the switch
 * denied - the words cannot be checked, so they open nothing.
 * State is keyed by session in .claude-state/gpu-apps.json {"sessions": {"<id>": {...}}}: a parallel session in the
 * same brain never resets another session's active program (macOS review of #904, 2026-12-09). Entries older than
 * seven days are dropped.
 *
 * Data: the brain's .claude/rules/gpu-apps.json {"programs": {"<name>": "<regex on the tool name>"}} - which programs
 * are GPU-heavy is the instance's call (template: templates/rules-instance/gpu-apps.json). No file or no programs =
 * inert. Not covered: a program started from the shell; two SESSIONS each in their own GPU program at the same time
 * (each session is judged alone). Unreadable input or data fails open (the gate does nothing it cannot read).
 * Fixture: scripts/test-gpu-apps-gate.sh.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

const KEEP_MS = 7 * 24 * 3600 * 1000;
const root = () => process.env.CLAUDE_PROJECT_DIR || process.cwd();
const stateFile = () => path.join(root(), '.claude-state', 'gpu-apps.json');
const BOM = String.fromCharCode(0xfeff);

function readJson(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8').replace(BOM, '')); } catch (_) { return null; }  // CHECK-OK: null = no data (inert gate) or no state (empty); the header documents it
}

/** [name, RegExp] pairs from the instance's data; a broken pattern is skipped, never thrown. */
function programs(data) {
  const out = [];
  for (const [name, rx] of Object.entries((data && data.programs) || {})) {
    try { out.push([name, new RegExp(String(rx))]); } catch (_) { /* skip */ }  // CHECK-OK: a broken instance pattern lists no program; the valid ones still judge
  }
  return out;
}

const family = (progs, tool) => (progs.find(([, rx]) => rx.test(tool || '')) || [])[0] || null;
const today = () => new Date().toISOString().slice(0, 10);
const withDate = (w) => (/\b20\d{2}-\d{2}-\d{2}\b/.test(w) ? w : `${w} ${today()}`);

/** The transcript from `offset` on, as a file the operator-word check can read; null when unreadable. */
function tailFile(transcript, offset) {
  let buf;
  try { buf = fs.readFileSync(transcript); } catch (_) { return null; }  // CHECK-OK: null = unreadable; the caller denies the switch
  const tail = buf.subarray(Math.min(Number(offset) || 0, buf.length)).toString('utf8');
  const p = path.join(os.tmpdir(), `gpu-apps-gate-${process.pid}-${Date.now()}.jsonl`);
  fs.writeFileSync(p, tail);
  return p;
}

/**
 * Did the operator say `words` after the denial? true | string (why not). Uses the core's one check; a missing
 * library or transcript is a "not shown", never a pass.
 */
function spokenAfter(words, transcript, offset) {
  let lib;
  try { lib = require('./operator-word.cjs'); } catch (_) {  // CHECK-OK: without the shared check the switch stays denied (fail closed)
    return 'the core has no shared operator-word check (helpers/operator-word.cjs, agent-brain #723) - the switch stays closed until it ships';
  }
  if (!transcript) return 'no transcript to read the words against';
  const tail = tailFile(transcript, offset);
  if (!tail) return 'the transcript cannot be read';
  try {
    const missing = lib.operatorWordMissing(withDate(words), root(), tail);
    return missing.length ? missing.join('; ') : true;
  } finally { try { fs.unlinkSync(tail); } catch (_) { /* gone */ } }  // CHECK-OK: a temp file left behind changes no decision
}

/**
 * Pure decision over one session's entry. said(words, offset) -> true | string. size = the transcript's length now.
 * Returns {ok, entry, reason}.
 */
function decide(entry, tool, progs, said, size) {
  const fam = family(progs, tool);
  if (!fam) return { ok: true, entry };
  if (!entry) entry = { active: fam, allowed: {}, pending: {} };
  entry.allowed = entry.allowed || {};
  entry.pending = entry.pending || {};
  entry.at = new Date().toISOString();
  if (entry.active === fam) return { ok: true, entry };
  const pair = entry.session_pair || [];
  if (pair.includes(fam) && pair.includes(entry.active) && entry.session_words
      && said(entry.session_words, entry.pair_offset || 0) === true) {
    entry.active = fam; return { ok: true, entry };
  }
  const words = entry.allowed[fam];
  const verdict = words ? said(words, entry.pending[fam] || 0) : null;
  if (words && verdict === true) {
    delete entry.allowed[fam]; delete entry.pending[fam]; entry.active = fam;
    return { ok: true, entry };
  }
  if (entry.pending[fam] === undefined) entry.pending[fam] = size || 0;
  const why = words ? ` The recorded words do not open it: ${verdict}.` : '';
  return {
    ok: false, entry,
    reason: `GPU-APPS-GATE: this session works in "${entry.active}"; the call goes to "${fam}", a second GPU-heavy program.${why} ` +
      'Running both can take the machine down; the operator decides each switch. Ask through the question tool now; after ' +
      `their answer: node core/helpers/gpu-apps-gate.cjs allow ${fam} '"<their words, verbatim>"' (one switch), or ` +
      `allow-session ${fam} '"..."' when they freed both for the session. Only words said after this denial count; an ` +
      'order that needs the program is not the yes.',
  };
}

const save = (s) => { fs.mkdirSync(path.dirname(stateFile()), { recursive: true }); fs.writeFileSync(stateFile(), JSON.stringify(s, null, 1) + '\n'); };
function loadAll() {
  const s = readJson(stateFile());
  const sessions = (s && s.sessions && typeof s.sessions === 'object') ? s.sessions : {};
  const now = Date.now();
  for (const [k, v] of Object.entries(sessions)) if (!v || !(now - Date.parse(v.at || 0) < KEEP_MS)) delete sessions[k];
  return { sessions };
}

function cli(cmd, args) {
  const si = args.indexOf('--session');
  const sid = si >= 0 ? args[si + 1] : null;
  const rest = si >= 0 ? args.filter((_, i) => i !== si && i !== si + 1) : args;
  const [fam, ...words] = rest;
  const text = words.join(' ').trim();
  const all = loadAll();
  const usage = `usage: node gpu-apps-gate.cjs ${cmd} <program> '"<the operator's words>"' [--session <id>] (after the denial)\n`;
  if (!fam || text.length < 3) { process.stderr.write(usage); return 1; }
  const cands = sid ? (all.sessions[sid] ? [sid] : [])
    : Object.keys(all.sessions).filter((k) => (all.sessions[k].pending || {})[fam] !== undefined);
  if (cands.length !== 1) {
    process.stderr.write(cands.length ? `several sessions wait for ${fam}: ${cands.join(', ')} - name one with --session <id>\n`
      : `no session was denied a call to ${fam} - the record follows the denial\n${usage}`);
    return 1;
  }
  const e = all.sessions[cands[0]];
  if (cmd === 'allow') {
    e.allowed = e.allowed || {}; e.allowed[fam] = text;
    process.stdout.write(`recorded for session ${cands[0]}: one switch to ${fam} (active: ${e.active}); the words are checked at the call\n`);
  } else {
    e.session_pair = [...new Set([e.active, fam])]; e.session_words = text; e.pair_offset = (e.pending || {})[fam] || 0;
    process.stdout.write(`recorded for session ${cands[0]}: ${e.session_pair.join(' + ')} free for this session once the words check out\n`);
  }
  save(all);
  return 0;
}

if (require.main === module) {
  const [cmd, ...args] = process.argv.slice(2);
  if (cmd === 'allow' || cmd === 'allow-session') process.exitCode = cli(cmd, args);
  else {
    let raw = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { raw += c; });
    process.stdin.on('end', () => {
      let r = { ok: true };
      try {
        const input = JSON.parse(raw);
        const progs = programs(readJson(path.join(root(), '.claude', 'rules', 'gpu-apps.json')));
        if (progs.length && family(progs, input.tool_name)) {
          const all = loadAll();
          const sid = input.session_id || 'unknown';
          let size = 0;
          try { size = fs.statSync(input.transcript_path).size; } catch (_) { size = 0; }  // CHECK-OK: no transcript = offset 0; the switch check then fails closed on reading
          r = decide(all.sessions[sid], input.tool_name, progs, (w, off) => spokenAfter(w, input.transcript_path, off), size);
          all.sessions[sid] = r.entry;
          save(all);
        }
      } catch (_) { r = { ok: true }; }  // CHECK-OK: unreadable input or data: the gate does nothing it cannot read (header)
      if (!r.ok) {
        process.stdout.write(JSON.stringify({ hookSpecificOutput: {
          hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: r.reason } }));
      }
    });
  }
}

module.exports = { decide, family, programs, spokenAfter };
