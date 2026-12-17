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
 * file the operator can open), a date, and a NAME the operator knows (macOS review of #906, 2026-12-09: 622 of 1870
 * questions there would have been held, many on repo, plugin, device and session names the operator reads every day).
 * Whether a name is a code depends on the instance, so the names come from the brain:
 *   - built in: the repos and plugins of config/ecosystem.json (a plugin as `name@marketplace`, both halves), the
 *     servers of .mcp.json;
 *   - instance data .claude/rules/question-codes.json: `names` (exact, any case) and `name_patterns` (regexes on the
 *     whole token, e.g. the session names the harness shows) - template templates/rules-instance/question-codes.json.
 *
 * Read by helpers/question-gate.cjs (PreToolUse on AskUserQuestion, one process for all question checks) as a
 * RECORD: a question with a code goes through and leaves one line in .claude-state/question-codes.jsonl; the session
 * start counts the last 14 days (question-gate.cjs list). Why not a refusal: see RECORD below.
 * Replay over transcripts: node core/helpers/question-codes.cjs --replay <dir with *.jsonl> [--root <brain>] - counts
 * the question calls and lists the ones that would be held, with that brain's names. Fixture:
 * scripts/test-question-codes.sh.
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

function readJson(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8').replace(String.fromCharCode(0xfeff), '')); } catch (_) { return null; }  // CHECK-OK: a missing or broken source adds no name; the codes still hold
}

/** The names the operator knows in this brain: {names: Set (lower case), patterns: [RegExp]}. Cached per root. */
const cache = new Map();
function knownNames(root) {
  const r = root || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  if (cache.has(r)) return cache.get(r);
  const names = new Set();
  const add = (n) => { if (typeof n === 'string' && n.trim()) names.add(n.trim().toLowerCase()); };
  const eco = readJson(path.join(r, 'config', 'ecosystem.json')) || {};
  // plugins: the installed plugins as ecosystem-sync.py writes them (`name@marketplace`, both halves) - read here
  // instead of the settings layers, which have one reader (scripts/settings_layers.py, settings-layers-test.py)
  for (const k of ['repos', 'plugins']) {
    Object.keys((eco && typeof eco[k] === 'object' && eco[k]) || {}).forEach((n) => String(n).split('@').forEach(add));
  }
  Object.keys((readJson(path.join(r, '.mcp.json')) || {}).mcpServers || {}).forEach(add);
  const data = readJson(path.join(r, '.claude', 'rules', 'question-codes.json')) || {};
  (Array.isArray(data.names) ? data.names : []).forEach(add);
  const patterns = [];
  for (const s of Array.isArray(data.name_patterns) ? data.name_patterns : []) {
    try { patterns.push(new RegExp(`^(?:${s})$`, 'i')); } catch (_) { /* skip */ }  // CHECK-OK: a broken instance pattern names nothing; the codes still hold
  }
  const out = { names, patterns };
  cache.set(r, out);
  return out;
}
const isName = (known, tok) => known.names.has(tok.toLowerCase()) || known.patterns.some((p) => p.test(tok));

/** [{code, kind}] found in the carrying words of one AskUserQuestion input; root = the brain whose names count. */
function findings(toolInput, root) {
  const out = [];
  const known = knownNames(root);
  for (const q of (toolInput && toolInput.questions) || []) {
    const parts = [q.question, q.header, ...((q.options || []).flatMap((o) => [o && o.label, o && o.description]))];
    const text = carrying(parts.filter(Boolean).join('\n'));
    for (const [rx, kind] of RULES) {
      for (const m of text.match(rx) || []) {
        if (kind.startsWith('internal id') && phrase(m)) continue;
        if (isName(known, m)) continue;
        if (!out.some((f) => f.code === m)) out.push({ code: m, kind });
      }
    }
  }
  return out;
}

/** The text for a list of findings (a replay line, a report). */
function reason(found) {
  const list = found.slice(0, 6).map((f) => `"${f.code}" (${f.kind})`).join(', ');
  return `QUESTION-CODES: the question carries internal codes the operator cannot read without your context: ${list}. `
    + 'Say WHAT it is and what they see (the place in the tool, the button, their own word from the order); a code may '
    + 'stand only in parentheses at the end, as the reference (rules/intelligence.md, "Kind and matter in plain words").';
}

// A RECORD, not a refusal (macOS content review of #906 under "Fewest holds", #918, 2026-12-10): the reader judges
// the SPELLING of a code, not whether the operator understands the question - "merge #894" was held, "merge PR 894"
// passed, the plain "take option #2" was held; a hold on about 30 % of one side's questions would teach a cosmetic
// rewrite, not plain words. So the question goes through, one line lands here, and the session start counts it
// (question-gate.cjs list) - until a question built from fields, or a better test of understandability, exists.
const RECORD = ['.claude-state', 'question-codes.jsonl'];
function record(root, session, found) {
  try {
    const p = path.join(root, ...RECORD);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.appendFileSync(p, `${JSON.stringify({ at: new Date().toISOString(), session: session || '', codes: found.map((f) => f.code),
      kinds: [...new Set(found.map((f) => f.kind))], would_block: true })}\n`);
  } catch (_) { /* a record that cannot be written changes nothing for the question */ }  // CHECK-OK: a record, never a verdict
}

/** {n, sessions} of the recorded questions inside the last `days` days. */
function count(root, days = 14, today = new Date().toISOString().slice(0, 10)) {
  const since = new Date(Date.parse(`${today}T00:00:00Z`) - days * 864e5).toISOString().slice(0, 10);
  let raw = '';
  try { raw = fs.readFileSync(path.join(root, ...RECORD), 'utf8'); } catch (_) { return { n: 0, sessions: 0 }; }  // CHECK-OK: no record yet = nothing recorded
  const rows = [];
  for (const line of raw.split('\n')) {
    try { const d = JSON.parse(line); if (String(d.at || '').slice(0, 10) >= since) rows.push(d); } catch (_) { /* a torn line */ }  // CHECK-OK: one broken line is skipped, the rest still counts
  }
  return { n: rows.length, sessions: new Set(rows.map((d) => d.session)).size };
}

function replay(dir, root) {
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
        const found = findings(b.input, root);
        if (found.length) { hit++; process.stdout.write(`${f.slice(0, 8)} ${d.timestamp || ''} ${found.map((x) => x.code).join(' ')}\n`); }
      }
    }
  }
  process.stdout.write(`question-codes replay: calls=${calls} would_hold=${hit}\n`);
  return calls;
}

if (require.main === module) {
  const [flag, dir, rflag, root] = process.argv.slice(2);
  if (flag !== '--replay' || !dir || (rflag && (rflag !== '--root' || !root))) {
    process.stderr.write('usage: node question-codes.cjs --replay <dir with *.jsonl> [--root <brain>]\n');
    process.exitCode = 1;
  } else {
    try { replay(dir, root); } catch (e) { process.stderr.write(`question-codes replay: cannot read ${dir}: ${e.message}\n`); process.exitCode = 1; }
  }
}

module.exports = { findings, carrying, reason, phrase, knownNames, record, count };
