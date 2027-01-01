#!/usr/bin/env node
/**
 * Stop check: a live peer session in the same working copy has heard nothing from this session.
 *
 * Incident 2026-11-09 (the macOS instance): a second session joined the brain's working copy. The signals reached
 * this session twice - the collision line of the session start and the session-areas OVERLAP line "Coordinate now:
 * SendMessage to ..." - and the session only committed and pushed. Both are prose that nothing holds; the operator
 * found it by asking. Ported from an instance alpha (2026-11-09 to 2026-11-23): 70 decisions recorded, 58 blocks
 * and 12 re-issues after a block, the most for one session 4.
 *
 * Rule: at a turn end, every live session in the same project root (session-areas registry) that this session's
 * transcript never sent a SendMessage to (by ListAgents name or by its reply address) holds the turn. The block
 * names the peers and the one step: SendMessage what you work on and which area you take, then claim it.
 * Only a peer whose area MEETS this session's counts (2026-12-22): both write one place, or one writes into the other's
 * claim. Before, every live peer did - on the macOS instance the hits read out of 343 asked for messages between
 * sessions on unrelated topics, one of them already closed. A session that has written nothing yet meets nobody.
 * Frequency design: once per turn (the re-issue passes, stop_hook_active), and a cooldown of COOLDOWN_MIN per
 * peer after a block - a session that read the block and decided the peer only reads is not held again on every
 * turn. One SendMessage to the peer ends it for the session for good.
 *
 * A HELPER'S OPEN ITEM (2026-12-31), a RECORD, no hold: a helper session (session-scope.cjs) whose closing reply leaves
 * something only the operator can settle, in a turn that sent its main session nothing. The main session judges whether it is
 * really the operator's, asks once for all helpers, or answers itself (operator 2026-12-06, translated: "nothing stays lying
 * at the helper, it is carried to the main session"). The text alone did not carry it. helperItems() hands it to the main
 * session before its next reply (inbox-hint.cjs), so it arrives also when the helper forgets. Why no hold: nothing here is
 * irreversible, and the reading is thin (Windows review of #1350). An instance alpha held 63 turn ends in 26 days; read case
 * by case, "a blocker line" caught 3 of 33 and is not ported, "needs the operator" 8 of 30. So only a need in the present
 * counts, and a sentence that names the main session is already on its way: replayed over 1240 turn ends of helpers, 5 notes,
 * 3 of them true. Whether it should hold is decided when about 20 recorded cases are read.
 * Words are data: `needs_operator` in templates/rules-instance/session-kinds.json, joined with the brain's own file;
 * without the brain's file this half is silent.
 *
 * Measurement: every decision -> .claude-state/peer-talk-gate.jsonl {at, session, decision, peers}; the last block
 * per session and peer in .claude-state/peer-talk-gate-last.json (the cooldown). Fails open.
 * Test: scripts/test-peer-talk-gate.sh
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { sessions, overlaps, talkedTo, talkedWith, isTurnEndLine, claimCmd } = require('./session-areas.cjs');

const COOLDOWN_MIN = 30;

function readJson(p, d) { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch (e) { return d; } }

function log(root, rec) {
  try {
    const dir = path.join(root, '.claude-state');
    fs.mkdirSync(dir, { recursive: true });
    fs.appendFileSync(path.join(dir, 'peer-talk-gate.jsonl'), JSON.stringify({ at: new Date().toISOString(), ...rec }) + '\n');
  } catch (e) { /* measurement is best effort */ }
}

/** {says, unless}: the brain's `needs_operator` patterns joined with the core's; null without the brain's session-kinds file. */
function needs(root) {
  const { readJson: read } = require('./session-kind.cjs');
  const inst = read(path.join(root, '.claude', 'rules', 'session-kinds.json'));
  if (!inst) return null;
  const core = read(path.join(__dirname, '..', 'templates', 'rules-instance', 'session-kinds.json')) || {};
  const rxs = (key) => [core, inst].flatMap((d) => [].concat((d.needs_operator || {})[key] || []))
    .flatMap((s) => { try { return [new RegExp(s, 'iu')]; } catch (e) { return []; } });  // CHECK-OK: one broken pattern of a brain must not switch the others off
  return { says: rxs('says'), unless: rxs('unless') };
}

/** The sentence of a closing reply that needs the operator and does not say it is with `main`; '' = none. */
function openForOperator(text, main, rxs) {
  return String(text).split(/\n+|(?<=[.!?])\s+/)
    .find((s) => rxs.says.some((r) => r.test(s.replace(/`[^`]*`/g, '`'))) && !(main && s.includes(main)) && !rxs.unless.some((r) => r.test(s))) || '';
}

/** The last text of the running turn. */
function closing(transcript) {
  let text = '';
  for (const l of fs.readFileSync(transcript, 'utf8').split('\n')) {
    if (isTurnEndLine(l)) text = '';
    if (!l.includes('"assistant"') || !l.includes('"text"')) continue;
    let d; try { d = JSON.parse(l); } catch (e) { continue; }  // CHECK-OK: a torn line holds no reply; without a reply nothing is held
    if (d.isSidechain || !d.message || d.message.role !== 'assistant' || !Array.isArray(d.message.content)) continue;
    text = d.message.content.filter((b) => b && b.type === 'text').map((b) => b.text).join('\n').trim() || text;
  }
  return text;
}

/** {main, said} when this helper leaves an operator item its main session did not hear of in this turn, else null. */
function uncarried(root, input, all) {
  const rxs = all.length > 1 && !input.stop_hook_active && needs(root);
  if (!rxs) return null;
  const text = closing(input.transcript_path);
  if (!openForOperator(text, '', rxs)) return null;   // the cheap half first: whose helper this is reads the transcript again
  const { operatorMessages } = require('./autonomous-idle-gate.cjs');
  const scope = require('./session-scope.cjs').scopeOf(root, input.transcript_path, operatorMessages(input.transcript_path));
  const main = scope && all.find((s) => s.name === scope.of && s.id !== input.session_id);   // a main session that is gone cannot be told
  const said = main && openForOperator(text, main.name, rxs);
  return said && !talkedWith(talkedTo(input.transcript_path, true), main) ? { main, said: said.trim().slice(0, 120) } : null;
}

/** What helpers left for the operator and this main session was not told yet: [{helper, said}]. Telling it is recorded: each comes once. */
function helperItems(root, session) {
  let recs;
  try {
    recs = fs.readFileSync(path.join(root, '.claude-state', 'peer-talk-gate.jsonl'), 'utf8').split('\n').filter((l) => l.includes(session))
      .flatMap((l) => { try { return [JSON.parse(l)]; } catch (e) { return []; } });  // CHECK-OK: a torn line names nothing
  } catch (e) { return []; }  // CHECK-OK: no record yet = no helper left anything
  const fresh = new Map(); const told = new Set();
  for (const r of recs.filter((x) => x.to === session)) {
    const key = `${r.session} ${r.helper_item}`;
    if (r.decision === 'helper-item-told') { for (const k of fresh.keys()) told.add(k); fresh.clear(); }
    else if (r.decision === 'helper-item' && !told.has(key)) fresh.set(key, { helper: r.helper, said: r.helper_item });
  }
  if (fresh.size) log(root, { decision: 'helper-item-told', to: session });
  return [...fresh.values()];
}

function decide(input, now) {
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  let peers = [];
  try {
    const all = sessions(root, now);
    const me = all.find((s) => s.id === input.session_id);
    if (!me) return null;
    let left = null;
    try { left = uncarried(root, input, all); } catch (e) { left = null; }  // CHECK-OK: an unreadable transcript holds nobody, as the rest of this gate; the overlap half below still runs
    if (left) log(root, { session: input.session_id, decision: 'helper-item', helper: me.name, to: left.main.id, helper_item: left.said });
    peers = all.filter((s) => s.id !== input.session_id && overlaps(me, [s], now).length);
  } catch (e) { return null; }
  if (!peers.length) return null;
  const talked = talkedTo(input.transcript_path);
  const silent = peers.filter((p) => !talkedWith(talked, p));
  if (!silent.length) return null;
  const names = silent.map((p) => p.name);
  if (input.stop_hook_active) { log(root, { session: input.session_id, decision: 'pass-after-block', peers: names }); return null; }
  const lastFile = path.join(root, '.claude-state', 'peer-talk-gate-last.json');
  const last = readJson(lastFile, {});
  const mine = last[input.session_id] || {};
  const due = silent.filter((p) => !mine[p.id] || (now - Date.parse(mine[p.id])) / 6e4 >= COOLDOWN_MIN);
  if (!due.length) { log(root, { session: input.session_id, decision: 'pass-cooldown', peers: names }); return null; }
  for (const p of due) mine[p.id] = new Date(now).toISOString();
  last[input.session_id] = mine;
  try { fs.mkdirSync(path.dirname(lastFile), { recursive: true }); fs.writeFileSync(lastFile, JSON.stringify(last) + '\n'); } catch (e) { /* fail open */ }
  const dueNames = due.map((p) => p.name);
  log(root, { session: input.session_id, decision: 'block', peers: dueNames });
  return {
    decision: 'block',
    reason: 'PEER-TALK-GATE: another session works in this working copy and has heard nothing from you.\n'
      + `Peers not messaged: ${dueNames.join(', ')}\n`
      + 'SendMessage each (its ListAgents name): what you work on and which files or folders you take; then record it '
      + `with \`${claimCmd()}\`. Committing and pushing is no agreement. If nothing is to be agreed (the peer only `
      + `reads), say so in one line and re-issue - the re-issue passes, and this peer is not raised again for ${COOLDOWN_MIN} min.`,
  };
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let out = null;
    try {
      const now = process.env.SESSION_AREAS_NOW ? Date.parse(process.env.SESSION_AREAS_NOW) : Date.now();
      out = decide(JSON.parse(raw), now);
    } catch (e) { out = null; }
    if (out) console.log(JSON.stringify(out));
    process.exitCode = 0;   // no forced exit: it hung at Node shutdown after a transcript read (2026-11-23)
  });
}

module.exports = { decide, openForOperator, helperItems, COOLDOWN_MIN };
