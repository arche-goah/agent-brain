#!/usr/bin/env node
/**
 * Stop hook: at the right moment, the operator's open decisions go through the question tool.
 *
 * WHY (measured 2026-10-26 on the Windows instance): asked "is anything open for me?", the reply
 * listed four real operator decisions in prose, each with "recommendation: yes" and no question
 * mark, so stoppen-gate (which looks for a closing question) let it pass. The operator had to ask
 * again (translated): "then put the decisions to me clearly, interactively", and then ordered: the
 * core must make sure that real operator decisions are put as interactive questions, at the right
 * moment only, and never during an autonomous run. The same evening (translated): "as soon as I ask
 * whether anything is open for me, I am obviously here ... that ends the autonomous mode. The last
 * question is always: continue autonomously?" On the macOS instance the same day, clarified through the
 * question tool (translated): collect during the run; at its end every HAND STEP and decision goes
 * through the tool, never prose, and the last question is "continue autonomously?".
 *
 * The right moment (autonomous-mode.cjs, a latch):
 *   - the operator's newest prompt asks what is open (built-ins plus the instance's `ask_patterns`
 *     in .claude/rules/open-items.json) - that also ends a running autonomous mode, or
 *   - the newest prompt ended the autonomous mode (an off-word). A status question or a remark
 *     mid-run ends nothing, so it is no such moment; nor is a turn after "yes, continue".
 * What is demanded, once the moment has come and the mode is not on again by the end of the turn:
 *   - open OPERATOR decisions go through AskUserQuestion. Counted: entries `- [ ]` with
 *     `class: decision` or `class: hand-step` (a step only the operator's hand can take) in the registered ledgers (.claude/rules/ledgers.json) whose `circle:` is
 *     the operator's (B own decision, E several people, F between people - open-items.py); A (the AI
 *     alone), C (the AIs among themselves) and D (another person's word) never reach the operator's
 *     question tool (macOS finding on #143: 27 "decisions" on one brain, a collaborator's among
 *     them). An entry without `circle:` counts, named apart so it gets one. Plus questions in the
 *     question-gate register (.claude-state/open-questions.json), status deferred or unanswered.
 *   - when the autonomous mode was on before this prompt, the LAST question of the turn's last
 *     AskUserQuestion carries an on-word ("continue autonomously?") - with or without open decisions.
 * The close turn (measured 2026-11-02 on the macOS instance, the operator: the question is needless and
 * wrong there): a session that closes continues nothing, so "continue autonomously?" is not demanded
 * when a close stamp covers the running turn (close-stamp.cjs, the same carrier the watch, question and
 * autonomous-idle gates accept). Open hand steps and decisions are still demanded through the tool.
 * This hook demands the tool and that last question, never the other wording, and does NOT check
 * that a question was re-measured before it is put - that is not carried here.
 * Output: {"decision":"block","reason":"..."}. Fails open on unreadable input.
 *
 * Frequency design: no cooldown on purpose. The trigger is the moment, not a turn: the operator's
 * newest prompt asked what is open or ended the autonomous mode; any other turn never meets the
 * check. It blocks at most once per turn (stop_hook_active lets the re-issue through), and one
 * AskUserQuestion call ends it. A quiet period would skip the second asking prompt of the hour,
 * which is the same operator present again and owed the same tool.
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { promptModes, words } = require('./autonomous-mode.cjs');
const ITEM_CLASS = /\bclass:\s*`?(decision|hand-step)\b/i;
const { queuedHumanPrompt, isTranscriptRecord } = require('./turn-kind.cjs');
const { closeOpenEnds } = require('./close-stamp.cjs');
const { newestExitKind } = require('./ledger-exit.cjs');
const { pathInside } = require('./check-scope.cjs');
const { mine } = require('./project-start.cjs');

// Decision circles that need the operator (open-items.py CIRCLE_WORDS: B, E, F = human).
const OPERATOR_CIRCLES = new Set(['B', 'E', 'F']);

function readJson(p) { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch (e) { return null; } }

/** An open question to the operator inside an entry: a `question:` field line, or an instance pattern. */
function questionRx(cfg) {
  const extra = (cfg && Array.isArray(cfg.operator_question_patterns) ? cfg.operator_question_patterns : [])
    .filter((p) => { try { new RegExp(p); return true; } catch (e) { return false; } });
  return new RegExp(['^\\s*(?:[-*]\\s+)?question:\\s*\\S', ...extra].join('|'), 'm');
}

/** Open `class: decision` and `class: hand-step` entries of the registered ledgers, as short titles. */
// The paths this session claimed (helpers/session-areas.cjs record); none = every ledger counts. A topic session counts
// only the ledgers inside its claims (2026-12-21, macOS instance: a light-installation session was made to put three
// website decisions through the question tool; the operator asked "is that your topic?"). Claims that cover no registered
// ledger - a project repo outside the brain, a few files inside it - name no topic: every ledger counts (review of #1147).
// A session of one project (start screens) needs no claim: its project says which ledgers and questions are its own
// (project-start.cjs mine, 2026-12-31).
function claimedPaths(root, sessionId) {
  if (!sessionId || !/^[\w-]+$/.test(sessionId)) return [];
  const rec = readJson(path.join(root, '.claude-state', 'session-areas', `${sessionId}.json`)) || {};
  return (rec.claims || []).map((c) => c && c.path && path.resolve(String(c.path))).filter(Boolean);
}

function ledgerDecisions(root, sessionId) {
  const cfg = readJson(path.join(root, '.claude', 'rules', 'ledgers.json')) || {};
  const out = [];
  const own = mine(sessionId, root);
  const claims = own.project ? [] : claimedPaths(root, sessionId);
  const ledgers = (cfg.ledgers || []).filter(own.has);
  const claimed = ledgers.filter((rel) => claims.some((c) => pathInside(path.resolve(root, rel), c)));
  for (const rel of claimed.length ? claimed : ledgers) {
    let text;
    try { text = fs.readFileSync(path.join(root, rel), 'utf8'); } catch (e) { continue; }
    const lines = text.split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      const m = /^- \[ \] (.*)$/.exec(lines[i]);
      if (!m) continue;
      let j = i + 1;
      const block = [lines[i]];
      while (j < lines.length && lines[j].startsWith(' ')) block.push(lines[j++]);
      const body = block.join('\n');
      // ONE predicate says whether the entry waits on the operator; the class decides only where no exit is written yet.
      // Two incidents on the macOS instance each added one input form the count did not read, and each time the
      // operator's own "ask me now" left the question tool refused: 2026-11-18 a proposal filed `class: todo` with the
      // exit operator-decision; 2026-11-23 the operator's questions under the agent's own exit (below). Read apart,
      // the two fixes still missed their product: a `class: todo` entry with a question line under `ai-does-it`.
      const exit = newestExitKind(body);
      const asksOperator = (exit === 'ai-does-it' || exit === 'in-pr') && questionRx(cfg).test(body);
      if (exit ? (exit !== 'operator-decision' && !asksOperator) : !ITEM_CLASS.test(body)) continue;
      const circle = /^\s+(?:-\s*)?circle:\s*`?([A-Fa-f])\b/m.exec(body);
      if (circle && !OPERATOR_CIRCLES.has(circle[1].toUpperCase())) continue;
      // The entry's NEWEST exit line (helpers/ledger-exit.cjs) says who moves now; only
      // `operator-decision` (or no exit yet) is the operator's. Measured 2026-10-28 on the macOS
      // instance: 22 entries counted, by their exits 12 later-at-system, 5 parked, 4 other-side,
      // 1 ai-does-it — none an operator decision.
      // A field may stand as its own list item (`  - exit: ...`), as the project ledgers write it.
      // A question to the operator is its own line, not a side effect of the exit (macOS incident 2026-11-23: one entry
      // held the AI's remaining work AND the operator's questions; its exit read ai-does-it, the count was 0, and the
      // operator's "ask me now" did not end the autonomous run). A `question:` line, or a line matching the instance's
      // `operator_question_patterns` (ledgers.json), outranks the AGENT'S OWN exits (ai-does-it, in-pr - they cannot carry
      // a question to the operator); a wait (later-at-system, other-side, parked) still parks it until its reason falls.
      // `ask-when:` (operator decision 2026-10-29 on the macOS instance: "questions at the right time"): a date
      // still ahead, or a topic (`ask-when: thema|topic <regex>`, put when the operator's work touches it) - not due here.
      const when = /^\s*(?:[-*]\s+)?ask-when:\s*(.+)$/m.exec(body);
      if (when) {
        const d = /^(\d{4}-\d{2}-\d{2})\b/.exec(when[1].trim());
        if (!d || d[1] > new Date().toISOString().slice(0, 10)) continue;
      }
      out.push((circle ? '' : '(no circle) ') + m[1].replace(/\*\*/g, '').slice(0, 80));
    }
  }
  return out;
}

function registerDecisions(root, sessionId) {
  const { project } = mine(sessionId, root);
  const reg = readJson(path.join(root, '.claude-state', 'open-questions.json')) || {};
  return Object.values(reg).filter((q) => q && ['deferred', 'unanswered'].includes(q.status))
    .filter((q) => !project || mine(q.session, root).project === project)
    .map((q) => String(q.q || '').slice(0, 80));
}

/**
 * The running turn (after the newest prompt): the question lists of every AskUserQuestion it called, in
 * order, its shell commands ({cmd}, for the close stamp) and the prompt's timestamp.
 */
function turnSince(transcriptPath, lastPrompt) {
  let lines;
  const calls = []; const cmds = []; let since = '';
  try { lines = fs.readFileSync(transcriptPath, 'utf8').split('\n'); } catch (e) { return { calls, cmds, since }; }
  const key = (lastPrompt || '').trim().slice(0, 60);
  for (let i = lines.length - 1; i >= 0; i--) {
    const l = lines[i];
    if (!l.trim()) continue;
    let d;
    try { d = JSON.parse(l); } catch (e) { continue; }
    const queued = queuedHumanPrompt(d); // the newest prompt may have been typed mid-turn
    if (queued && key && queued.includes(key)) { since = d.timestamp || ''; break; }
    const msg = d.message;
    // An `api-request-blob` written after the prompt carries the prompt's text again: matched as the
    // prompt, it moved `since` past the questions of the turn (class sweep 2026-11-03).
    if (!msg || !isTranscriptRecord(d)) continue;
    if (msg.role === 'user' && key) {
      const c = msg.content;
      const t = typeof c === 'string' ? c : Array.isArray(c) ? c.filter((b) => b && b.type === 'text').map((b) => b.text).join('\n') : '';
      if (t && t.includes(key)) { since = d.timestamp || ''; break; }
    }
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (!b || b.type !== 'tool_use') continue;
        if (b.input && typeof b.input.command === 'string') cmds.unshift({ cmd: b.input.command });
        if (b.name !== 'AskUserQuestion') continue;
        const qs = (b.input && Array.isArray(b.input.questions)) ? b.input.questions : [];
        calls.unshift(qs.map((q) => String((q && q.question) || '')));
      }
    }
  }
  return { calls, cmds, since };
}

function judge(input) {
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const modes = promptModes(input.transcript_path || '', root);
  if (!modes.length) return null;
  const last = modes[modes.length - 1];
  let n = modes.length - 1;
  while (n >= 0 && modes[n].answer) n--; // the newest operator PROMPT, not an answer to a question
  if (n < 0) return null;
  const now = modes[n];
  // The asking prompt's own turn with no question answered: the run is still autonomous (autonomous-mode.cjs, the
  // window), and what is filed as open is the DUTY this hook carries - a turn that asked nothing while a decision is
  // open is held; with nothing open the run goes on and nothing is owed.
  // a PURE deferred window (an order that only pre-authorizes a later question) is no asking prompt: nothing is owed
  // in its turns (train 2026-11-23: it held the order's own turn and every timer turn after it). A prompt that asks
  // what is open AND defers a later question still owes the answer (second review of the train).
  const window = last === now && Boolean(now.window) && !(now.deferred && !now.asks);
  if (last.autonomous && !window) return null; // in the run, or "yes, continue"
  const wasOn = window || (n > 0 && modes[n - 1].autonomous);
  if (!now.asks && !wasOn) return null;
  const open = [...ledgerDecisions(root, input.session_id), ...registerDecisions(root, input.session_id)];
  const { calls, cmds, since } = turnSince(input.transcript_path, now.text);
  if (window && !open.length && !calls.length) return null;
  const missing = [];
  if (open.length && !calls.length) {
    missing.push(`${open.length} operator hand step(s) and decision(s) through the question tool (one question each, recommended option first; ` +
      `an entry marked (no circle) gets its circle: in the ledger if it is not the operator's) - ` +
      `${open.slice(0, 4).join(' | ')}${open.length > 4 ? ` (+${open.length - 4} more)` : ''}`);
  }
  if (wasOn && closeOpenEnds(root, { sessionId: input.session_id, since, calls: cmds }) === null) {
    const on = words(root).on;
    const last = calls.length ? calls[calls.length - 1] : [];
    // Asked once since this prompt and the run is not on again (checked above): the operator chose interactive, and a
    // later decision round owes no second mode question (2026-11-28, macOS instance: "weiter interaktiv" confirmed,
    // one decision asked after it, the check demanded the mode question again; the operator: "when I say continue
    // interactively, why do you question it several times?").
    const asked = calls.some((c) => c.length && on.test(c[c.length - 1]));
    if (!asked && (!last.length || !on.test(last[last.length - 1]))) missing.push('the last question "continue autonomously?" (as the mode-confirm question: header mode-confirm, interactive option last, with the short explanation)');
  }
  if (!missing.length) return null;
  const why = now.asks ? 'the operator asked what is open' : 'the autonomous run has ended';
  // The seam to question-gate (macOS instance, branch feat/question-recheck-before-reask): that hook
  // checks freshness when a register question is put again; this one only says so.
  return `DECISION-PRESENTATION: ${why}${wasOn ? ' (the autonomous mode was on)' : ''} - prose is not the way. ` +
    'Before putting a register question again, re-measure it (question-gate recheck) or close it (resolve). ' +
    `Missing: ${missing.join('; ')}`;
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input;
    try { input = JSON.parse(raw); } catch (e) { hookExit(0); }
    if (input.stop_hook_active) hookExit(0);
    let reason = null;
    try { reason = judge(input); } catch (e) { reason = null; }
    if (reason) console.log(JSON.stringify({ decision: 'block', reason }));
    hookExit(0);
  });
}

module.exports = { judge, ledgerDecisions, registerDecisions };
