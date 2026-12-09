#!/usr/bin/env node
'use strict';
/**
 * question-codes.cjs - the reader behind "kind and matter in plain words, never a priority or ledger code"
 * (rules/intelligence.md, Session Start): a question through the question tool carries no internal code as its
 * carrying word. A code is a lookup handle - allowed only as the trailing reference in parentheses.
 *
 * WHY (ported 2026-12-09 from the Windows instance, where it ran as instance machinery since 2026-11-01): the
 * operator answered two questions in a row (2026-10-26, translated) "no idea what you mean - you have to express
 * yourself more understandably, I do not have the context you have" and "I do not understand what you are asking
 * me"; both carried ledger ids and gate names as their carrying words. The core rule stood without a carrier.
 *
 * What counts as a code, OUTSIDE parentheses, in the question, header, option labels and descriptions:
 *   - a PR or issue number (#242)
 *   - a commit id (7-40 hex characters with a digit and a letter)
 *   - an internal id: a lowercase kebab token of three or more parts (a ledger id, a branch, a slug) - except an
 *     English phrase whose inner part is a connecting word (up-to-date, end-to-end, step-by-step, state-of-the-art)
 *   - a priority code (P0-P3)
 *   - a gate or hook name (*-gate, *-guard)
 *   - a bare script or data file name without its path (summary-gate.cjs)
 * Not a code: anything inside parentheses (the trailing reference), an absolute path (C:\..., /opt/..., ~/...; a
 * file the operator can open), a date.
 *
 * Read by helpers/question-gate.cjs (PreToolUse on AskUserQuestion, one process for all question checks).
 * Replay over transcripts: node core/helpers/question-codes.cjs --replay <dir with *.jsonl> - counts the question
 * calls and lists the ones that would be held. Fixture: scripts/test-question-codes.sh.
 */
const fs = require('fs');
const path = require('path');

const CONNECT = new Set(['to', 'by', 'of', 'the', 'in', 'on', 'and', 'or', 'a', 'an', 'for', 'at', 'with', 'from']);
const RULES = [
  [/#\d+\b/g, 'PR or issue number'],
  [/\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b/g, 'commit id'],
  [/(?<![\w./\\-])[a-z0-9]+(?:-[a-z0-9]+){2,}(?![\w-])/g, 'internal id (ledger, branch, slug)'],
  [/\bP[0-3]\b/g, 'priority code'],
  [/\b[a-z][a-z0-9-]*-(?:gate|guard)\b/g, 'gate or hook name'],
  // a product name like Node.js / Three.js is no file (replay 2026-12-09: "Node.js" in two questions)
  [/(?<![\\/:\w.-])(?![A-Z][A-Za-z]*\.js\b)[\w-]+\.(?:cjs|mjs|js|py|sh|ps1|json|jsonl|ya?ml)\b/g, 'script or data file name without its path'],
];
const ABS_PATH = /(?:\b[A-Za-z]:[\\/]|(?<![\w.])~?\/(?=[\w.~-]))[^\s"'`)]*/g;
const DATE = /\b\d{4}-\d{2}-\d{2}\b/g;

/** An English phrase, not an id: alphabetic parts with a connecting word inside (up-to-date, step-by-step). */
const phrase = (tok) => {
  const parts = tok.split('-');
  return parts.every((p) => /^[a-z]+$/.test(p)) && parts.slice(1, -1).some((p) => CONNECT.has(p));
};

/** The carrying words: text outside parentheses, without absolute paths and dates. */
function carrying(text) {
  let s = String(text || '');
  let prev;
  do { prev = s; s = s.replace(/\([^()]*\)/g, ' '); } while (s !== prev);
  return s.replace(ABS_PATH, ' ').replace(DATE, ' ');
}

/** [{code, kind}] found in the carrying words of one AskUserQuestion input. */
function findings(toolInput) {
  const out = [];
  for (const q of (toolInput && toolInput.questions) || []) {
    const parts = [q.question, q.header, ...((q.options || []).flatMap((o) => [o && o.label, o && o.description]))];
    const text = carrying(parts.filter(Boolean).join('\n'));
    for (const [rx, kind] of RULES) {
      for (const m of text.match(rx) || []) {
        if (kind.startsWith('internal id') && phrase(m)) continue;
        if (!out.some((f) => f.code === m)) out.push({ code: m, kind });
      }
    }
  }
  return out;
}

/** The hold text for a list of findings. */
function reason(found) {
  const list = found.slice(0, 6).map((f) => `"${f.code}" (${f.kind})`).join(', ');
  return `QUESTION-GATE: the question carries internal codes the operator cannot read without your context: ${list}. `
    + 'Say WHAT it is and what they see (the place in the tool, the button, their own word from the order); a code may '
    + 'stand only in parentheses at the end, as the reference (rules/intelligence.md, "Kind and matter in plain words").';
}

function replay(dir) {
  let calls = 0, hit = 0;
  for (const f of fs.readdirSync(dir).filter((n) => n.endsWith('.jsonl'))) {
    let raw = '';
    try { raw = fs.readFileSync(path.join(dir, f), 'utf8'); } catch (_) { continue; }
    for (const line of raw.split('\n')) {
      if (!line.includes('AskUserQuestion')) continue;
      let d;
      try { d = JSON.parse(line); } catch (_) { continue; }
      for (const b of (d.message && Array.isArray(d.message.content) && d.message.content) || []) {
        if (!b || b.type !== 'tool_use' || b.name !== 'AskUserQuestion') continue;
        calls++;
        const found = findings(b.input);
        if (found.length) { hit++; process.stdout.write(`${f.slice(0, 8)} ${d.timestamp || ''} ${found.map((x) => x.code).join(' ')}\n`); }
      }
    }
  }
  process.stdout.write(`question-codes replay: calls=${calls} would_hold=${hit}\n`);
  return calls;
}

if (require.main === module) {
  const [flag, dir] = process.argv.slice(2);
  if (flag !== '--replay' || !dir) {
    process.stderr.write('usage: node question-codes.cjs --replay <dir with *.jsonl>\n');
    process.exitCode = 1;
  } else {
    try { replay(dir); } catch (e) { process.stderr.write(`question-codes replay: cannot read ${dir}: ${e.message}\n`); process.exitCode = 1; }
  }
}

module.exports = { findings, carrying, reason, phrase };
