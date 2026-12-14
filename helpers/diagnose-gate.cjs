#!/usr/bin/env node
/**
 * Stop hook: the trigger for CAUSAL claims — carrier of "evidence chain or silence"
 * (rules/thinking-protocol.md, Anti-Hallucination rule 0), sister of class-gate.
 *
 * Origin (operator, 2026-08-07, translated: "what do you learn from this? consequences? or do we
 * stay in this pattern of concessions made after the fact?") — on a day with five misdiagnoses
 * on the proving instance, each recognised as one only after the operator pointed at it.
 *
 * WHY a hook and not another register line: the rules were written down already and were broken
 * again the same day — one of them in the very turn that wrote it. A register is read when one
 * SEARCHES for it; nobody searches while formulating an explanation. The only carrier that
 * demonstrably worked that day was class-gate.
 *
 * The root the operator named: rules hung on WORDS instead of EFFECTS. A rule tied to the word
 * "reset" did not fire on a "test"; the negative control tied to "measurement" did not fire on
 * an "explanation". This gate therefore hangs on the EFFECT: a tool reported a failure.
 *
 * The blind spot it asks about explicitly: the agent models a system as one only it works on.
 * The operator is a second actor — the "inexplicable" link loss of 2026-08-07 was the operator
 * re-plugging a cable, announced three messages earlier. A human in the time window is the most
 * often missed cause.
 *
 * TRIGGER (narrow on purpose, so it does not become wallpaper):
 *   a tool_result in the turn reports a STATE failure (unreachable, packet loss, auth broken,
 *   timeout) AND no log or journal was read in the same turn.
 * Whoever read the log ran the counter-check — then the gate is silent. Refused actions
 * (REFUSED, PREVIEW, permission denied) are no failure: those are guards doing their job.
 *
 * Version 2 (2026-08-07, the first firing was a FALSE POSITIVE): the gate matched "timeout" and
 * "unreachable" in SOURCE CODE the agent had shown with grep/sed in the same turn. A tool_result
 * can be a STATE REPORT or a DISPLAY OF TEXT, and the pattern alone cannot tell them apart. So
 * only results of tools that query a DEVICE count — not those of file and text tools.
 *
 * Language and site data (instance file `.claude/rules/diagnose-patterns.json`, template
 * `templates/rules-instance/diagnose-patterns.json`): `failure_patterns`, `not_failure_patterns`
 * and `log_read_patterns` EXTEND the built-ins below — a brain adds the log tools of its own
 * systems (an MCP log tool, a device's log command) and the failure wording of its tools.
 *
 * Version 4 (2026-12-14, inventory of word-pattern gates 2026-12-11, item 10): whether the reply CLAIMS a cause is read
 * by the reply classifier (helpers/reply-classifier.cjs, fields `cause_claim` / `cause_measured`) when it has a record
 * of THIS turn end: claim and not measured = hold, claim and measured = pass; a word claim it reads as no cause at all
 * (a state claim, a shape the field does not ask for) stays with the words. The classifier runs async on the
 * same Stop event, so the gate waits for its record (DIAGNOSE_CLASSIFIER_WAIT_MS, default 7000; measured p90 7.6 s) -
 * only in the narrow case that already has a failure and no log read. No record (not wired, failed, too slow, an
 * agent's stop) = the words below decide as before. The device error lines (BUILTIN_FAILURE) and the log-read
 * exemption stay patterns: fixed tool output, no language judgement.
 *
 * Wiring: row DIAGNOSE-GATE in `templates/rules-instance/stop-checks.json`, mode record (the
 * block is recorded as would_block); blocking is the operator's decision per brain.
 * Fixture: `scripts/test-diagnose-gate.sh`. Ported from the macOS instance's alpha
 * (2026-08-07 to 2026-11-07, Working Rule #11).
 */

const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
// A harness notification (task done, watcher event) is not an operator turn — it must not
// count down this gate's cooldown (2026-10-07; one definition: turn-kind.cjs).
const { isNotification } = require('./turn-kind.cjs');
// Own echo: legacy token or, behind the dispatcher, the label line (stop-echo.cjs).
const { ownEcho, declare } = require('./stop-echo.cjs');

function allow() { hookExit(0); }

const HOOK_ECHO = /^Stop hook feedback:/;
let OWN_ECHO = /DIAGNOSE-GATE/;
const COOLDOWN_TURNS = 3;
const TAIL_BYTES = 4 * 1024 * 1024;

// State failures: a symptom that raises a cause question.
const BUILTIN_FAILURE = [
  '\\b[1-9][0-9.]*% packet loss', // 0.0% is healthy and must not trigger
  '\\bstill failing\\b',
  '\\bunreachable\\b',
  '\\bURLError\\b',
  '\\btimed? ?out\\b',
  '\\bERROR (HTTPError|ConnectionError|OSError)',
  '\\blink (down|lost)\\b',
  '\\bnot responding\\b',
  '\\bconnection refused\\b',
];
// Guards and previews are intent, not a defect — they must never trigger. The harness moving a long command to the
// background is no failure either (2026-12-05 replay: "exceeded the 120s timeout ... moved to the background").
const BUILTIN_NOT_FAILURE = ['REFUSED', 'PREVIEW', 'Permission (for this action )?was denied', 'permission denied',
  'moved to the background', 'running in background'];
// Version 3 (2026-12-05, macOS instance, replay of 128 would-block records since 2026-10-27: 0 of 9 sampled were real,
// and two real cases were missed): the gate fired on any failure word in a tool output and never asked whether the
// reply CLAIMED a cause; and a claim resting on a failure from an earlier turn passed. Now it fires when the closing
// reply has a sentence that both names a failure and claims a cause or a state from it, and a failure was reported in
// this turn or the two before. Replay: 10 of 128 records keep firing. English built-ins; the instance adds its language
// as `causal_patterns` and `failure_words` in diagnose-patterns.json.
const BUILTIN_CAUSAL = [
  '\\b(?:because|caused by|due to|the cause|root cause|that is why|which is why)\\b',
  '\\b(?:is|was|are|were) (?:probably |likely |still )?(?:down|offline|dead|unreachable|crashed|broken|off)\\b',
  '\\bstill (?:down|offline|unreachable|dead)\\b',
];
const BUILTIN_FAILURE_WORDS = [
  '\\b(?:time ?out|timed out|unreachable|not responding|no connection|connection|ping|link|offline|down|error|failed|refused|loss|no power|does not boot|does not start|broken|dead|crashed)\\b',
];
const FAILURE_TURNS = 3;   // this turn and the two before
// Whoever read the log asked the origin question. Generic log readers; a brain adds its own.
const BUILTIN_LOG_READ = [
  '\\bjournalctl\\b', '\\blog show\\b', '\\bGet-WinEvent\\b', '\\bGet-EventLog\\b',
  'journal\\.jsonl', '\\.log\\b', '_logs?\\b', '/log\\b', '\\blog print\\b',
];

const READS_TEXT = /^(Read|Grep|Glob|NotebookRead)$/;
const SHOWS_CODE = /\b(grep|sed|awk|cat|head|tail|rg|ugrep|less|more|type|Get-Content|Select-String)\b/;
const SOURCEY = /\.(py|cjs|js|ts|sh|ps1|json|md)\b|def \w+\(|function \w+\(|=>|^\s*#/m;

function loadPatterns(cwd) {
  let cfg = {};
  try { cfg = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'diagnose-patterns.json'), 'utf8')); }
  catch (e) { /* built-ins only */ }
  const list = (builtins, extra) => {
    const out = [...builtins];
    if (Array.isArray(extra)) for (const p of extra) { try { new RegExp(p); out.push(p); } catch (e) { /* skip */ } }
    return out;
  };
  return {
    failure: list(BUILTIN_FAILURE, cfg.failure_patterns).map((p) => new RegExp(p, 'iu')),
    notFailure: new RegExp(list(BUILTIN_NOT_FAILURE, cfg.not_failure_patterns).join('|'), 'iu'),
    logRead: new RegExp(list(BUILTIN_LOG_READ, cfg.log_read_patterns).join('|'), 'iu'),
    causal: new RegExp(list(BUILTIN_CAUSAL, cfg.causal_patterns).join('|'), 'iu'),
    failureWord: new RegExp(list(BUILTIN_FAILURE_WORDS, cfg.failure_words).join('|'), 'iu'),
  };
}

function readTail(file) {
  const size = fs.statSync(file).size;
  const start = Math.max(0, size - TAIL_BYTES);
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    const lines = buf.toString('utf8').split('\n');
    if (start > 0) lines.shift();
    return lines;
  } finally {
    fs.closeSync(fd);
  }
}

function textOf(block) {
  if (typeof block === 'string') return block;
  if (!block || typeof block !== 'object') return '';
  if (typeof block.content === 'string') return block.content;
  if (Array.isArray(block.content)) return block.content.map(textOf).join('\n');
  if (typeof block.text === 'string') return block.text;
  return '';
}

function analyze(transcriptPath, pats) {
  const lines = Array.isArray(transcriptPath) ? transcriptPath : readTail(transcriptPath);   // lines: the replay's cut
  const events = [];
  // tool_use_id -> which tool produced the result. Without it, a hit in a result cannot be
  // told apart from a hit in displayed source text.
  const origin = new Map();
  for (const line of lines) {
    if (!line.trim()) continue;
    let d;
    try { d = JSON.parse(line); } catch (e) { continue; }
    const msg = d.message;
    if (!msg) continue;

    if (msg.role === 'user') {
      if (typeof msg.content === 'string') {
        if (HOOK_ECHO.test(msg.content)) {
          if (OWN_ECHO.test(msg.content)) events.push({ gate: true });
          continue;
        }
        if (!isNotification(msg.content)) events.push({ boundary: true });
        continue;
      }
      if (Array.isArray(msg.content)) {
        for (const b of msg.content) {
          if (b.type !== 'tool_result') continue;
          const t = textOf(b);
          if (!t) continue;
          // A file or text tool SHOWS content; it reports nothing about a device.
          const src = origin.get(b.tool_use_id) || {};
          if (READS_TEXT.test(src.name || '')) continue;
          if (/^(Bash|PowerShell)$/.test(src.name || '') && SHOWS_CODE.test(src.cmd || '')) continue;
          if (SOURCEY.test(t)) continue;
          for (const pat of pats.failure) {
            const m = t.match(pat);
            if (m && !pats.notFailure.test(t.slice(Math.max(0, m.index - 120), m.index + 120))) {
              events.push({ failure: m[0].trim().slice(0, 60) });
              break;
            }
          }
        }
      }
      continue;
    }

    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (b.type === 'text' && b.text) { events.push({ text: b.text }); continue; }
        if (b.type !== 'tool_use') continue;
        if (b.id) origin.set(b.id, { name: b.name || '', cmd: (b.input && b.input.command) || '' });
        const probe = JSON.stringify(b.input || {}) + ' ' + (b.name || '');
        if (pats.logRead.test(probe)) events.push({ logread: true });
      }
    }
  }

  let last = events.length;
  for (let i = events.length - 1; i >= 0; i--) {
    if (events[i].boundary) { last = i; break; }
  }
  const turn = events.slice(last);
  // the failure may stand in an earlier turn: the claim resting on it is made now (2026-11-29, "the CRS is off")
  let first = events.length, seenB = 0;
  for (let i = events.length - 1; i >= 0; i--) {
    if (events[i].boundary && ++seenB >= FAILURE_TURNS) { first = i; break; }
    first = i;
  }
  const windowEv = events.slice(first);
  const texts = turn.filter((e) => e.text).map((e) => e.text);
  const reply = texts.join('\n');   // every text of the turn: a claim in an earlier block is said too
  const claim = reply.split(/(?<=[.!?:])\s+|\n+/).find((x) => pats.causal.test(x) && pats.failureWord.test(x)) || '';

  let lastGate = -1;
  for (let i = events.length - 1; i >= 0; i--) {
    if (events[i].gate) { lastGate = i; break; }
  }
  let turnsSinceGate = Infinity;
  if (lastGate >= 0) {
    turnsSinceGate = 0;
    for (let i = lastGate + 1; i < events.length; i++) if (events[i].boundary) turnsSinceGate++;
  }

  return {
    failures: [...new Set(windowEv.filter((e) => e.failure).map((e) => e.failure))],
    logread: turn.some((e) => e.logread),
    claim,
    reply,
    quiet: turnsSinceGate < COOLDOWN_TURNS,
  };
}

const norm = (t) => String(t || '').replace(/\s+/g, ' ').trim().slice(-200);

/** The reply classifier's verdict on THIS turn end: the newest record of the session, written at or after `since`,
 *  whose text ends like `last`. Polls until `waitMs` ran out. null = no usable record (the words decide). */
function classifierVerdict(log, session, last, since, waitMs, now = Date.now) {
  const want = norm(last);
  if (!want || !fs.existsSync(log)) return null;   // no log = the classifier is not wired here: nothing to wait for
  const deadline = now() + waitMs;
  for (;;) {
    let lines = [];
    try { lines = readTail(log); } catch (e) { lines = []; }  // CHECK-OK: no classifier log = no record; the words decide
    for (let i = lines.length - 1; i >= 0; i--) {
      let r; try { r = JSON.parse(lines[i]); } catch (e) { continue; }  // CHECK-OK: a torn line is skipped
      if (!r || r.mode !== 'hook' || (session && r.session !== session)) continue;
      if (Date.parse(r.at) < since) break;   // older than this stop: no record of this turn yet
      if (norm(r.text) !== want) continue;
      return r.model && typeof r.model === 'object' ? r.model : null;   // model null = the call failed
    }
    if (now() >= deadline) return null;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
  }
}

function main() {
let data = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { data += c; });
process.stdin.on('end', () => {
  const started = Date.now();
  let input = {};
  try { input = JSON.parse(data); } catch (e) { return allow(); }
  OWN_ECHO = ownEcho(input, OWN_ECHO);
  if (input.stop_hook_active) return allow();
  if (!input.transcript_path) return allow();

  let seen;
  const cwd = input.cwd || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  try {
    seen = analyze(input.transcript_path, loadPatterns(cwd));
  } catch (e) {
    return allow(); // no readable transcript — never block because of that
  }
  if (seen.quiet) return allow();
  if (seen.failures.length === 0) return allow();
  if (seen.logread) return allow(); // the counter-check demonstrably ran
  // An agent's stop has no classifier record (it is wired on Stop only): no wait, the words decide.
  const sub = input.subagent || input.hook_event_name === 'SubagentStop';
  const log = process.env.REPLY_CLASSIFIER_LOG || path.join(cwd, '.claude-state', 'reply-classifier.jsonl');
  const waitMs = sub ? 0 : Math.max(0, parseInt(process.env.DIAGNOSE_CLASSIFIER_WAIT_MS || '7000', 10) || 0);
  const v = sub ? null : classifierVerdict(log, input.session_id || '', input.last_assistant_message || seen.reply,
    started - 2000, waitMs);
  // The classifier decides a CAUSE claim in both directions. A word hit it reads as no cause claim at all is a STATE
  // claim ("the rig is off", from a ping that only proves "unreachable") - a shape `cause_claim` does not ask for; the
  // words keep it (replay 2026-12-14: 1 of 3 word holds the field alone released was such a state claim).
  const byModel = !!(v && v.cause_claim && !v.cause_measured);
  if (!byModel && !(seen.claim && !(v && v.cause_measured))) return allow();   // no unmeasured cause or state claimed
  const claimed = byModel
    ? `the reply classifier read a cause claim without a measurement${seen.claim ? `; sentence: "${seen.claim.slice(0, 140)}"` : ''}`
    : `"${seen.claim.slice(0, 160)}"`;

  const shown = seen.failures.slice(0, 3).map((f) => `"${f}"`).join(', ');

  console.log(JSON.stringify(declare({
    decision: 'block',
    reason:
      'DIAGNOSE-GATE (fires because a tool reported a FAILURE and no log or journal was read in this turn).\n' +
      `Reported: ${shown}\n` +
      `The reply claims: ${claimed}\n` +
      'Answer briefly, then stop — no new round of work:\n' +
      '1. ORIGIN FIRST: did a HUMAN act in the time window (re-plugged, restarted, rebuilt, an admin tool open)? ' +
      'That is the most often missed cause — the operator works on the same system in parallel. Announced ' +
      'actions count: does it stand further up in the conversation?\n' +
      '2. SYMPTOM OR CAUSE: did the reply claim a "because"? Then which measurement connects A with B? ' +
      '"No ping" proves "unreachable", not "the import aborted". "It arrives" proves "ONE path carries", not ' +
      '"THIS path carries". Without a nameable measurement the answer is "cause unknown" — a hedge word ' +
      'replaces no evidence.\n' +
      '3. SECOND PATH: which OTHER cause would have produced the same symptom, and what excluded it? An ' +
      'explanation that FITS the expectation is the reason for the counter-check, not against it.\n' +
      '4. Not explained yet, only observed? Then say "only observed, no cause claimed" and stop. That is a ' +
      'valid answer.',
  }, input)));
  hookExit(0);
});
process.stdin.resume();
}

module.exports = { analyze, loadPatterns, classifierVerdict };
if (require.main === module) main();
