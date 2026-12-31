#!/usr/bin/env node
/**
 * session-scope.cjs - a HELPER session's scope: it works only the orders its main session sends it.
 *
 * Why (operator 2026-11-23, translated: "work autonomously, but ONLY what the main session assigns you"; then, via the
 * main session's question tool: "yes, build it"): a helper session that had finished every order was held twice in a
 * row by autonomous-idle-gate - for the brain's own-items measurement, then for "continuation on own start findings" -
 * work that belongs to the main session and that the operator had excluded. With a scope the gates count the helper's
 * ORDERS instead: the cross-session messages from its main session, not the brain's start findings, ledger releases
 * or open items.
 *
 * WHO SETS IT: the operator, by an ordinary typed message (operator 2026-11-23, to "who sets a helper scope": "not by
 * a ! command, but by an ordinary message"). There is no set command and no state file: the reader takes the
 * operator's TYPED prompts of the session's own transcript - never a frame, a peer's message, a tool result or queued
 * AI text (the caller's reader, autonomous-idle-gate's operatorMessages) - and finds the newest helper statement
 * (`helper_scope_patterns`) or clearing statement (`helper_clear_patterns`); the newer one wins. Nothing the AI can
 * write frees it (measured the same day: a helper's own `set` call was refused by the auto-mode classifier as
 * undermining oversight).
 *
 * THE MAIN SESSION: a session name in the statement, when the instance names its form (`helper_main_name`, a regex;
 * no built-in - names are not guessed); without one, the session that sent the most messages after the statement, the
 * earlier on a tie (the operator's own sentence on the macOS instance: "find out yourself who that is").
 *
 * THE START SCREENS (2026-12-22): a session the operator started as a helper (helpers/session-start.cjs) carries its main
 * session in its record (`helps`). That choice counts like the typed statement; a later clearing statement ends it.
 *
 * THE MAIN SESSION CLOSES (operator 2026-12-12, translated: "as soon as one closes it hands over to the next one
 * automatically, and that one becomes active by it"): `hand-over`, called by session-closing.sh once the close stamp is
 * written, makes one running helper the main session - a free one (no claimed path) before a busy one, then the one
 * started first - and points the others at it. An instance alpha did this 17 times in 12 days. Its Stop check, which
 * held the closing session until it had told the successor, is not ported: 3 of its 7 holds were false (told by address
 * or under a new name); the close prints the line instead, while the session still works through its steps.
 * ponytail: only helpers of the start screens; one that became a helper by a typed sentence has no record to rewrite.
 *
 *   node core/helpers/session-scope.cjs show --transcript <path> [--root <brain>]     (read-only)
 *   node core/helpers/session-scope.cjs hand-over --session <id> [--root <brain>]     (only for a session whose close ran)
 * Patterns: English built in, other languages in .claude/rules/autonomous-patterns.json.
 */
'use strict';
const fs = require('fs');
const path = require('path');

// "you are a helper" alone orders nothing (Windows review of #644, 2026-11-24: praise like "thanks, you are a helper -
// now go on" set the scope): the built-in form needs the order part, in the same sentence.
const ORDER_PART = 'only (?:the )?(?:orders|tasks) (?:of|from) (?:the |my )?main session\\b';
const SCOPE_BUILTIN = [`\\b${ORDER_PART}`, `\\byou are (?:a |the )?helper(?: session)?\\b[^.!?]{0,40}\\b${ORDER_PART}`];
const CLEAR_BUILTIN = ['\\b(?:scope off|no longer (?:a |the )?helper|not (?:a |the )?helper|stop being (?:a |the )?helper|(?:a |as a |the )?normal session)\\b'];

// A MENTION sets nothing (second independent review of the strand, 2026-11-23: a question that names it, a text to pass
// on to another session, a conditional, a quoted block all set the scope). The statement must open the message: at
// most LEAD words before it, no `:` or condition word among them, the sentence it stands in is no question, and quoted
// text (`> …`, after the squash a ` > ` or `: >`) is cut off first. Conditions: English built in, other languages as
// data (`helper_condition_words`).
const LEAD = 4;
const CONDITION_BUILTIN = ['if', 'when', 'unless', 'once', 'tomorrow', 'later'];
function unquoted(s) {
  const i = String(s).search(/(?:^|[\s:])>\s/);
  return i < 0 ? String(s) : String(s).slice(0, i);
}
let condRx = null;
function conditionRx(root) {
  if (condRx) return condRx;
  let words = [...CONDITION_BUILTIN];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    words = words.concat((d && d.helper_condition_words) || []);
  } catch (e) { /* English only */ }
  condRx = new RegExp(`\\b(?:${words.map((w) => String(w).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})\\b`, 'iu');
  return condRx;
}
let ROOT = '.';
function statement(s, on) {
  const text = unquoted(s);
  const m = on.exec(text);
  if (!m) return false;
  const lead = text.slice(0, m.index);
  if (lead.includes(':') || (lead.match(/[^\s,;]+/g) || []).length > LEAD || conditionRx(ROOT).test(lead)) return false;
  const end = text.slice(m.index).search(/[.!?]/);
  return !(end >= 0 && text.slice(m.index)[end] === '?');
}

function patterns(root, key, builtin) {
  const list = [...builtin];
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    for (const x of (d && d[key]) || []) { try { new RegExp(x, 'iu'); list.push(x); } catch (e) { /* skip a broken one */ } }
  } catch (e) { /* no data: English only */ }
  return new RegExp(list.join('|'), 'iu');
}
function listOf(root, key) {
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    return ((d && d[key]) || []).filter((x) => { try { new RegExp(x, 'iu'); return true; } catch (e) { return false; } });  // CHECK-OK: like patterns() above, a broken instance regex is skipped - one bad entry must not disable the list
  } catch (e) { return []; }  // CHECK-OK: no instance data = an empty list, the built-in words alone read the answer (as in patterns() above)
}
function mainName(root) {
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8'));
    if (d && typeof d.helper_main_name === 'string') return new RegExp(d.helper_main_name, 'iu');
  } catch (e) { /* none */ }
  return null;
}

/** Cross-session messages of the transcript in order: [{id, from}] - one per message (a message is recorded more than
 *  once, counted by its reminder id), with the record index of its first sighting. */
function peerMessages(tp) {
  let raw = '';
  try { raw = fs.readFileSync(tp, 'utf8'); } catch (e) { return []; }
  const rx = /<system-reminder id=\\?"([\w-]+)\\?">(?:(?!<\/system-reminder)[\s\S]){0,200}?from-name=\\?"([^"\\]+)\\?"/g;
  const seen = new Set(); const out = [];
  for (const m of raw.matchAll(rx)) {
    if (seen.has(m[1])) continue;
    seen.add(m[1]);
    out.push({ id: m[1], from: m[2], at: m.index });
  }
  return out;
}
function ordersFrom(tp, name) { return peerMessages(tp).filter((p) => p.from === name).length; }

/** The position of an operator message in the raw transcript (to order it against the peers' messages). */
function posOf(raw, s) {
  const probe = s.slice(0, 40);
  const i = raw.toLowerCase().indexOf(probe);
  return i < 0 ? 0 : i;
}

/** A session the instance has PROMOTED to main session: one of the JSON files named in `helper_promoted_files` (paths
 *  from the brain root, no built-in) carries this session's id (the transcript's file name) in its field `main`.
 *  Why (2026-12-12, macOS instance): a helper promoted by succession still read its old mode answer as a helper scope
 *  and skipped the start findings it now owned - the scope must follow the same record the promotion wrote. */
function promoted(root, tp) {
  let files = [];
  try {
    files = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8')).helper_promoted_files || [];
  } catch (e) { return false; }  // CHECK-OK: no instance data = no promotion record; the answer and the sentences alone decide, as before
  const id = path.basename(String(tp)).replace(/\.jsonl$/, '');
  return files.some((f) => {
    try { return JSON.parse(fs.readFileSync(path.join(root, String(f)), 'utf8')).main === id; } catch (e) { return false; }  // CHECK-OK: a missing or unreadable record names no session - nobody is promoted by it
  });
}

/** The scope of a session, or null: {of, said, orders}. `msgs` = the operator's messages as the caller's reader gives
 *  them ([{s, ans}], squashed, in transcript order); question-tool answers do not count - the AI wrote their options. */
function scopeOf(root, tp, msgs) {
  if (!tp || !Array.isArray(msgs)) return null;   // no typed message is no reason: a helper chosen at the start screen may live on orders alone
  if (promoted(root, tp)) return null;   // the main session now: its list is the brain's, not a main session's orders
  const on = patterns(root, 'helper_scope_patterns', SCOPE_BUILTIN);
  const off = patterns(root, 'helper_clear_patterns', CLEAR_BUILTIN);
  // An instance whose session start asks the operator for the session's mode names the ANSWER that makes it a helper
  // (`helper_scope_answers`, regexes matched against the whole answer, no built-in). Measured 2026-12-06 on the macOS
  // instance: the operator chose "Helper" in the mode question, no typed sentence followed, so this reader saw no scope -
  // the idle gate asked the helper for the brain's own-items list at every turn end and the helper read the brain's
  // "4 need you" to the operator five times. Any other answer still sets nothing (the AI writes the options; only the
  // instance's named answer counts).
  const ansList = listOf(root, 'helper_scope_answers');
  const ansRx = ansList.length ? new RegExp(ansList.map((x) => `^(?:${x})$`).join('|'), 'iu') : null;
  ROOT = root; condRx = null;
  let last = null;
  const id = path.basename(String(tp)).replace(/\.jsonl$/, '');
  let chosen = require('./session-kind.cjs').launched(id, root).helps || null;
  for (const m of msgs) {
    if (m.ans) { if (ansRx && ansRx.test(String(m.s).trim())) last = m.s; continue; }
    if (off.test(unquoted(m.s))) { last = null; chosen = null; }
    if (statement(m.s, on)) last = m.s;
  }
  if (!last && chosen) {
    const of = require('./session-start.cjs').nameOf(chosen, root);
    return { of, said: 'chosen at the start screen', orders: ordersFrom(tp, of) };
  }
  if (!last) return null;
  const nameRx = mainName(root);
  const named = nameRx && nameRx.exec(last);
  let of = named ? named[0] : null;
  const peers = peerMessages(tp);
  if (!of) {
    let raw = '';
    try { raw = fs.readFileSync(tp, 'utf8'); } catch (e) { raw = ''; }
    // the session that sent the most messages after the statement, the earlier one on a tie. Not the first sender:
    // replayed on the second helper's transcript, the first message came from a fellow helper coordinating (2), the
    // main session's orders followed (3).
    const at = posOf(raw, last);
    const n = {};
    for (const p of peers) if (p.at > at) n[p.from] = (n[p.from] || 0) + 1;
    of = Object.keys(n).sort((a, b) => n[b] - n[a])[0] || null;
  }
  return { of: of || 'the main session (none has sent an order yet)', said: last, orders: of ? peers.filter((p) => p.from === of).length : 0 };
}

/** The main session `id` closes: one of its running helpers leads from now on, the others help that one. Written into the
 *  records the start screens made, so every reader follows; null = nobody helps it. */
function handOver(root, id, now) {
  const { launched, stateFile } = require('./session-kind.cjs');
  const { closeRan } = require('./close-stamp.cjs');
  if (!closeRan(root, id)) return null;   // only a close hands over: a helper cannot make itself the main session
  const [heir, ...rest] = require('./session-areas.cjs').sessions(root, now)
    .map((s) => ({ ...s, rec: launched(s.id, root) })).filter((s) => s.id !== id && s.rec.helps === id && !closeRan(root, s.id))
    .sort((a, b) => Number(a.claims.length > 0) - Number(b.claims.length > 0) || (a.rec.launched < b.rec.launched ? -1 : 1));
  if (!heir) return null;
  const save = (s, rec) => fs.writeFileSync(stateFile(root, s.id), JSON.stringify(rec));
  const { helps, ...own } = heir.rec;
  save(heir, { ...own, followed: id });
  for (const s of rest) save(s, { ...s.rec, helps: heir.id });
  return { to: heir.name, helpers: rest.map((s) => s.name) };
}

function cli(argv) {
  const opt = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : undefined; };
  const root = opt('--root') || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  if (argv[0] === 'hand-over' && opt('--session')) {
    const h = handOver(root, opt('--session'), Date.now());
    if (h) console.log(`HAND OVER: ${h.to} is the main session from now on${h.helpers.length ? `, ${h.helpers.join(', ')} help(s) it` : ''}. Before you release the operator: `
      + `SendMessage to ${h.to} - you close and it leads now, the open points, the watchers it has to arm again, and the paths you claimed (release them first).`);
    return 0;
  }
  if (argv[0] !== 'show' || !opt('--transcript')) {
    console.error('usage: session-scope.cjs show --transcript <path> [--root <brain>]   (the operator sets a scope by an ordinary message)\n'
      + '       session-scope.cjs hand-over --session <id> [--root <brain>]   (session-closing.sh, at the close of a main session)');
    return 2;
  }
  const { operatorMessages } = require('./autonomous-idle-gate.cjs');
  console.log(JSON.stringify(scopeOf(root, opt('--transcript'), operatorMessages(opt('--transcript')))));
  return 0;
}

module.exports = { scopeOf, ordersFrom, peerMessages, handOver };

if (require.main === module) process.exitCode = cli(process.argv.slice(2));
