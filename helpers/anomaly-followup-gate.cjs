#!/usr/bin/env node
/**
 * Stop check: an anomaly the agent names itself is measured and fixed in the same turn, or given a measured reason.
 *
 * Why (operator order 2026-12-09, Windows instance): "something is off and there is no reason for it: measure and fix,
 * do not only report". The day's case: preview copies were missing from clip 03 on; the reply said so and moved on.
 * Measured afterwards: no driver copied them, the first two were copies by hand; the fix was one function in the
 * driver. root-cause-gate.cjs fires on an OPERATOR's correction; nothing fired when the agent itself named an anomaly
 * in its closing text and left it there.
 *
 * What fires: the CLOSING text of the turn (the assistant text after the turn's last tool call - what the operator
 * reads last) names an anomaly ("missing", "does not match", "unexpected", "for some reason", "not sure why", ...) AND
 * the same closing text carries no resolution: a cause line, a measured reason, a fix ("Cause:", "fixed in",
 * "measured:", "cause unknown - missing: ..."). An anomaly named mid-turn and followed by tool calls passes: the calls
 * are the measurement. Quotes, code and blockquotes are stripped (a quoted log line is not the agent's claim).
 * Language data: `.claude/rules/anomaly-patterns.json` {"anomaly_patterns": [...], "resolved_patterns": [...]} adds an
 * instance's language to the English built-ins.
 * Modes: Stop hook · `--record` (.claude-state/anomaly-followup.jsonl, never blocks) · `--replay <transcript dir>` ·
 * `--selftest`.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { exit } = require('./hook-exit.cjs');
const { operatorPrompt } = require('./turn-kind.cjs');

// A bare "missing" / "is gone" held mostly open items ("the count is still missing") in the first replay (German
// equivalents, 19 of 822 turn ends, nearly all false) - so only the form that dates an anomaly counts.
const BUILTIN_ANOMALY = ['\\b(?:is|are|went|go) missing (?:from|since|after)\\b', '\\bdoes(?:n\'t| not) match\\b',
  '\\bunexpected(?:ly)?\\b', '\\bfor some reason\\b', '\\bnot sure why\\b', '\\bunclear why\\b', '\\bstrangely\\b',
  '\\boddly\\b', '\\bshould(?:n\'t| not) (?:be|happen)\\b', '\\bsuddenly (?:gone|disappeared)\\b'];
const BUILTIN_RESOLVED = ['\\b(?:root )?cause\\b', '\\bfixed\\b', '\\breason(?: is|:)', '\\bmeasured\\b', '\\bbecause\\b',
  '\\brestored\\b', '\\bintended\\b', '\\bby design\\b'];

function patterns(root, key, builtin) {
  let extra = [];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'anomaly-patterns.json'), 'utf8'));
    extra = Array.isArray(d[key]) ? d[key].filter((s) => typeof s === 'string') : [];
  } catch (e) { /* no instance data: built-ins only */ }
  const ok = [];
  for (const p of [...builtin, ...extra]) { try { new RegExp(p, 'iu'); ok.push(p); } catch (e) { /* a broken pattern is skipped */ } }
  return new RegExp(ok.join('|'), 'iu');
}

function stopFeedback(e) {
  const c = e && e.message && e.message.content;
  const t = typeof c === 'string' ? c : Array.isArray(c) ? c.map((b) => (b && b.text) || '').join('') : '';
  return e && e.type === 'user' && /^Stop hook feedback/.test(t);
}

/** Closing text of the turn: assistant text after the last tool call since the operator's last message. */
function closingText(lines) {
  const parts = [];
  for (let i = lines.length - 1; i >= 0; i--) {
    let e;
    try { e = JSON.parse(lines[i]); } catch (err) { continue; }
    if (operatorPrompt(e) || stopFeedback(e)) break;
    if (e.type !== 'assistant' || e.isSidechain) continue;
    const c = e.message && e.message.content;
    const blocks = Array.isArray(c) ? c : [{ type: 'text', text: String(c || '') }];
    if (blocks.some((b) => b && b.type === 'tool_use')) break;
    parts.unshift(...blocks.filter((b) => b && b.type === 'text').map((b) => b.text || ''));
  }
  return parts.join('\n');
}

function strip(t) {
  return String(t).replace(/```[\s\S]*?```/g, ' ').replace(/`[^`]*`/g, ' ').replace(/^\s*>.*$/gm, ' ')
    .replace(/"[^"\n]{0,200}"/g, ' ').replace(/„[^“”\n]{0,200}[“”]/g, ' ');
}

function judge(text, anomalyRx, resolvedRx) {
  const t = strip(text);
  const a = anomalyRx.exec(t);
  if (!a) return null;
  if (resolvedRx.test(t)) return null;
  return { anomaly: a[0], at: t.slice(Math.max(0, a.index - 60), a.index + 60).replace(/\s+/g, ' ').trim() };
}

function replay(dir, aRx, rRx) {
  let turns = 0;
  const hits = [];
  for (const f of fs.readdirSync(dir).filter((n) => n.endsWith('.jsonl'))) {
    const lines = fs.readFileSync(path.join(dir, f), 'utf8').split('\n');
    for (let i = 0; i < lines.length; i++) {
      let e;
      try { e = JSON.parse(lines[i]); } catch (err) { continue; }
      if (!(operatorPrompt(e) || stopFeedback(e)) || i === 0) continue;
      const r = judge(closingText(lines.slice(0, i)), aRx, rRx);
      turns++;
      if (r) hits.push(`${f.slice(0, 8)} ${String(e.timestamp || '').slice(0, 16)} | ${r.anomaly} | ${r.at}`);
    }
  }
  console.log(`anomaly-followup replay: ${turns} turn ends, ${hits.length} held`);
  for (const h of hits) console.log('  ' + h);
}

function selftest() {
  const assert = require('assert');
  const a = new RegExp(BUILTIN_ANOMALY.join('|'), 'iu');
  const r = new RegExp(BUILTIN_RESOLVED.join('|'), 'iu');
  assert(judge('Render done. The preview copies are missing from clip 03 on.', a, r), 'named and left: held');
  assert(!judge('The preview copies were missing from clip 03 on. Cause: no driver copied them; fixed in the driver.', a, r), 'cause and fix: passes');
  assert(!judge('Copies missing - measured: the folder was renamed by the operator at 09:12.', a, r), 'measured reason: passes');
  assert(!judge('All four renders are done and in the folder.', a, r), 'no anomaly: passes');
  assert(!judge('The log says `file missing` for an old path.', a, r), 'inline code is no claim');
  assert(!judge('> ERROR: missing frame 12\nThat line is from yesterday\'s run, the fix is in.', a, r), 'blockquote and fix');
  const lines = [JSON.stringify({ type: 'user', message: { content: 'go' } }),
    JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'Copies are missing.' }, { type: 'tool_use', id: 't', name: 'Bash', input: {} }] } }),
    JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'All copies are in place now.' }] } })];
  assert(!judge(closingText(lines), a, r), 'named mid-turn, then measured: the closing text decides');
  console.log('anomaly-followup-gate selftest: 7 ok');
}

if (require.main === module) {
  const args = process.argv.slice(2);
  if (args.includes('--selftest')) { selftest(); exit(0); }
  const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  const aRx = patterns(root, 'anomaly_patterns', BUILTIN_ANOMALY);
  const rRx = patterns(root, 'resolved_patterns', BUILTIN_RESOLVED);
  if (args[0] === '--replay') { replay(args[1], aRx, rRx); exit(0); }
  let raw = '';
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input = {};
    try { input = JSON.parse(raw || '{}'); } catch (e) { exit(0); }
    if (!input.transcript_path || !fs.existsSync(input.transcript_path)) exit(0);
    const r = judge(closingText(fs.readFileSync(input.transcript_path, 'utf8').split('\n').filter(Boolean)), aRx, rRx);
    if (args.includes('--record')) {
      try {
        const dir = path.join(root, '.claude-state');
        fs.mkdirSync(dir, { recursive: true });
        fs.appendFileSync(path.join(dir, 'anomaly-followup.jsonl'), JSON.stringify({ at: new Date().toISOString(), held: r }) + '\n');
      } catch (e) { /* a recorder never fails the turn */ }
      exit(0);
    }
    if (r) {
      console.log(JSON.stringify({ decision: 'block', reason: `ANOMALY-FOLLOWUP-GATE: the closing text names an anomaly ("${r.anomaly}": ${r.at}) `
        + 'and leaves it there. Measure it and fix it in this turn, or name the measured reason (Cause: ... / measured: ...), '
        + 'or "cause unknown - missing: <what>". Re-issue the whole reply.' }));
    }
    exit(0);
  });
}
module.exports = { judge, closingText };
