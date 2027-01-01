#!/usr/bin/env node
/**
 * Stop hook + small CLI: a question to the operator stays open until it is RESOLVED by an
 * act, not until the chat scrolls past it.
 *
 * The class (operator, 2026-10-09: "das geht oft unter bei multiplen tasks, wenn du einen
 * vorschlag machst"): in one session two proposals ended as questions ("shall I build the
 * clock check as a PR?", "run the overdue brain-scan now or later?"). Background events
 * arrived, other work followed, the operator's next prompts were about something else —
 * and both questions were gone. Nobody had declined them; they had simply scrolled away.
 * Same shape as the unwatched reaction (watch-gate.cjs): an omission leaves no artifact.
 * The core had a carrier for the agent's PROMISES (commitments.py) and for requests from
 * OTHER instances (open-items.py), none for the agent's own open QUESTIONS.
 *
 * Detection: every reply the operator saw (an assistant text right before a user record —
 * operator prompt, notification or hook echo — or the reply this Stop ends) is split into
 * sentences; a sentence that ends in "?" outside code and quotes AND matches a question
 * pattern (English built-ins; other languages as instance data
 * `.claude/rules/open-questions.json` {"question_patterns": [...]}) is a question to the
 * operator. Id = hash of the normalised sentence.
 *
 * Gate: block when a question asked BEFORE the operator's latest prompt is still `open` in
 * `.claude-state/open-questions.json` — the operator has had the chance to answer, so this
 * reply is where it gets settled. Settled means one call:
 *   node core/helpers/question-gate.cjs resolve <id>=answered|dropped|unanswered|deferred:<words>
 * Two kinds of "not decided", never one word for both (operator decision 2026-10-10):
 * - `deferred` = the OPERATOR postponed it in their own words ("later", "not now", a date).
 *   The note must quote those words - without them the status is refused. Listed at every
 *   session start, not raised again inside the session (a postponed point is said once).
 * - `unanswered` = the operator replied without addressing it. That is not a postponement:
 *   listed at every session start AND asked again where it matters, louder each time.
 *   Measured 2026-10-10 (Windows instance): questions the operator had simply not answered
 *   were filed as `deferred` - the gate itself offered no other word for "still open".
 * Who closes (operator decision 2026-10-11): the AGENT resolves its own question as
 * `answered` once its work has answered it (measured, built, read instead of waited); the
 * operator's words are needed only for `deferred`. The call needs the template permission
 * `Bash(node core/helpers/*)` — without it the harness prompts, or its classifier refuses the
 * call as a workaround (measured 2026-10-11, Windows); hook-coverage.py reports a brain that
 * lacks it.
 * Questions of the reply being ended are recorded, never blocked — the operator has not
 * seen them yet. Once per turn; a re-issue passes. Fails open without a transcript.
 * Frequency design: fires only on a hit, once per turn, no turn cooldown — the hit is a
 * question still unsettled, and settling it (answered/deferred) ends it.
 *
 * Orphans and evidence (issue #269, operator 2026-10-11: "there is no active session any more
 * for 'which way do you want' — nobody feels responsible, that is a core bug"): a record keeps
 * the TRANSCRIPT it came from, so any later session can read what the operator said after the
 * question. `deferred:<words>` is accepted only when those words stand verbatim in an operator
 * prompt after the question in that transcript — a note in the agent's own words is refused,
 * and so is a deferral nobody can check (transcript gone). `adopt <id>` prints the operator's
 * prompts after the question (bounded) and marks the record adopted, so the session that
 * starts next settles it from evidence instead of leaving it to the session that no longer
 * exists; `list` names that call for every record not settled by its own session.
 *
 * The close turn (coherence scan 2026-10-15, P1-2): skill `session-close` carries an open
 * question to the next session instead of asking it again while the operator leaves. A close
 * stamp of this session and turn (close-stamp.cjs) passes exactly the questions the close's
 * session-log entry lists as an open end, by id or by sentence; an unlisted one still blocks.
 * The record stays `open`, so the next session start lists it.
 *
 * A question is not asked again from the register's snapshot (measured 2026-10-26, macOS instance):
 * a question postponed ten days earlier ("shall I start with step 1?" — an eSIM on an LTE uplink,
 * firmware update) was put to the operator again through the question tool, built word for word
 * from this file's record (`q` + `about`), while the ledger and the device already carried the
 * answer (firmware done the day the question was asked, the SIM path changed and the tariff live
 * two days before the re-ask). The operator: "it is active already — something went wrong". The
 * record is a SNAPSHOT of the moment the question was asked; nothing re-measured its topic before
 * it was raised again, and `list` presented a deferred record under "open questions" every start
 * with no step between listing and asking. The rule has that step ("it returns when a measurement
 * changes the situation" — `intelligence.md`, Presenting to the Operator), the carrier had not.
 * Now: `list` names the measurement call for a deferred record, and a PreToolUse hook on the
 * question tool (hooks/hooks.json) refuses a question that matches a deferred, unanswered or
 * orphaned record until the record carries a fresh `recheck` stamp —
 *   node core/helpers/question-gate.cjs recheck <id>=<what was measured, where, with what result>
 * — or is settled (`resolve <id>=answered|dropped:<evidence>`). Match = the record's sentence
 * inside the question, or most of its content words (sentence + context) present in it
 * (thresholds at `raisesAgain`, set by a replay over the history); the stamp is fresh for a day.
 * A record asked today by this session passes: the operator has not seen it yet.
 *
 * Classifier readings beside the words (2026-12-18, ledger wortmuster-05-frage-2026-12-11; replay counts at `gate` and
 * `repeatsKnown`): at the Stop, the reply classifier's record of an earlier reply (`asks_operator`) adds the "?"
 * sentences of its closing message the patterns miss; the patterns keep their own hits. At the question tool, a record
 * hit by shared words alone goes to a model that judges the matter (`repeats_known_question`); the record's own sentence
 * inside the new question still holds without it, and no verdict keeps the hold.
 *
 * Language (2026-12-21): the question tool's text is judged by reply-language-gate.cjs (`config` + `judge`, its word
 * lists and stripping), so a question in English to an operator whose instance declares another language is refused
 * before it is shown. No declared language = no check.
 *
 * Fixture: scripts/test-question-gate.sh.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const crypto = require('crypto');
const { isNotification, isPeerMessage, isScheduledPrompt, isTranscriptRecord, operatorWords, queuedHumanPrompt } = require('./turn-kind.cjs');
const { closeOpenEnds, listed } = require('./close-stamp.cjs');

// Own echo: legacy token or, behind the dispatcher, the label line (stop-echo.cjs).
const { ownEcho, declare } = require('./stop-echo.cjs');
let OWN_ECHO = /QUESTION-GATE/;
const HOOK_ECHO = /^Stop hook feedback:/;
const TAIL_BYTES = 4 * 1024 * 1024;
const STATUSES = new Set(['open', 'answered', 'dropped', 'deferred', 'unanswered']);
const BUILTIN = [
  '\\bshall I\\b', '\\bshould I\\b', '\\bdo you want\\b', '\\bwant me to\\b',
  '\\bwould you like\\b', '\\b(ok|okay) (to|if I)\\b', '\\bgo ahead\\b', '\\bnow or later\\b',
  '\\bor (rather|later|not)\\b', '\\bwhich (one|option|do you)\\b',
  // The question shape, one source with stoppen-gate.cjs ("Could you live with the old head?"
  // was held at the turn end but never recorded here - Windows content review 2026-11-26).
  ...require('./question-shape.cjs').YOU_QUESTION,
];

function root(cwd) { return process.env.CLAUDE_PROJECT_DIR || cwd || process.cwd(); }
function statePath(r) { return path.join(r, '.claude-state', 'open-questions.json'); }
function load(r) { try { return JSON.parse(fs.readFileSync(statePath(r), 'utf8')); } catch (e) { return {}; } }
function save(r, s) {
  fs.mkdirSync(path.dirname(statePath(r)), { recursive: true });
  fs.writeFileSync(statePath(r), JSON.stringify(s, null, 2) + '\n');
}

function questionRegex(r) {
  const list = [...BUILTIN];
  try {
    const extra = JSON.parse(fs.readFileSync(path.join(r, '.claude', 'rules', 'open-questions.json'), 'utf8'));
    for (const s of extra.question_patterns || []) { try { new RegExp(s); list.push(s); } catch (e) { /* skip */ } }
  } catch (e) { /* no instance file — English only */ }
  return new RegExp(list.join('|'), 'iu');
}

function stripQuoted(t) {
  return t.replace(/```[\s\S]*?```/g, ' ').replace(/`[^`\n]*`/g, ' ')
    .replace(/„[^“”"\n]*[“”"]/g, ' ').replace(/“[^”]*”/g, ' ').replace(/"[^"\n]*"/g, ' ')
    .replace(/^\s*>.*$/gm, ' ');
}

function sentences(text) {
  // Emphasis markers around a question ("**shall I?**") would hide the final "?".
  return stripQuoted(text).replace(/\*\*|__/g, '').split(/(?<=[.!?])\s+|\n+/).map((s) => s.replace(/^[\s*\-\d.)]+/, '').trim())
    .filter(Boolean);
}

function questions(text, rx) {
  return sentences(text).filter((s) => s.endsWith('?') && rx.test(s));
}

/**
 * The text right before a question, so a later session knows what it is about. Measured
 * 2026-10-12 (Windows instance): "Do you want it, and when?" stood at three session starts
 * with nothing else; the operator had decided it the same day it was asked (the ledger held
 * the order), but no session could tell which topic the bare sentence meant, so none closed it.
 */
function contextOf(text, q) {
  const all = sentences(text);
  const i = all.indexOf(q);
  return i > 0 ? all.slice(0, i).join(' ').slice(-160).trim() : '';
}

function qid(q) { return crypto.createHash('sha1').update(q.toLowerCase().replace(/\s+/g, ' ')).digest('hex').slice(0, 8); }

function promptText(msg) {
  if (typeof msg.content === 'string') return msg.content;
  if (!Array.isArray(msg.content) || msg.content.some((b) => b.type === 'tool_result')) return null;
  return msg.content.filter((b) => b.type === 'text').map((b) => b.text).join('\n') || null;
}

/** Shown replies in order, each tagged with how many operator prompts came after it. */
function scan(tp) {
  const size = fs.statSync(tp).size;
  const start = Math.max(0, size - TAIL_BYTES);
  const fd = fs.openSync(tp, 'r');
  const buf = Buffer.alloc(size - start);
  try { fs.readSync(fd, buf, 0, buf.length, start); } finally { fs.closeSync(fd); }
  const lines = buf.toString('utf8').split('\n');
  if (start > 0) lines.shift();
  const replies = []; // { text, fin: the text of its closing record, as the reply classifier joins it, end: its time, prompt: index of the operator prompt it belongs to }
  let operator = 0; let last = null; let fin = ''; let end = ''; let fired = false;
  const push = () => { replies.push({ text: last, fin, end, prompt: operator }); last = null; };
  let calls = []; let since = ''; // the running turn's shell calls and start (close stamp)
  for (const line of lines) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    // A message typed while the agent works is a queued_command attachment, not a user record: an operator
    // prompt all the same (measured 2026-10-29 on the macOS instance: every word of one long turn came this way).
    if (queuedHumanPrompt(d)) {
      if (last !== null) push();
      operator++; fired = false; calls = []; since = d.timestamp || '';
      continue;
    }
    const msg = d.message; if (!msg || !isTranscriptRecord(d)) continue;
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        // every text block of the turn, not only the last (outside review 2026-12-03: a question written between tool
        // calls of a long autonomous turn was never recorded - only the final block was kept)
        if (b.type === 'text' && b.text) { last = last === null ? b.text : `${last}\n${b.text}`; end = d.timestamp || end; }
        if (b.type === 'tool_use') calls.push({ cmd: String((b.input || {}).command || '') });
      }
      fin = msg.content.filter((b) => b.type === 'text' && b.text).map((b) => b.text).join('\n').trim() || fin;
      continue;
    }
    if (msg.role !== 'user') continue;
    const t = promptText(msg);
    if (t === null) continue;
    if (last !== null) push();
    if (HOOK_ECHO.test(t)) { if (OWN_ECHO.test(t)) fired = true; continue; }
    // Another session's message or a timer's prompt is no operator prompt: the operator has not had the chance to
    // answer (measured 2026-12-22, macOS instance: messages of helper sessions held two turns over fresh questions).
    if (isNotification(t) || isPeerMessage(d) || isScheduledPrompt(d)) continue;
    operator++; fired = false; calls = []; since = d.timestamp || '';
  }
  if (last !== null) push();
  return { replies, operator, fired, calls, since };
}

function gate(input) {
  OWN_ECHO = ownEcho(input, OWN_ECHO);
  if (input.stop_hook_active || !input.transcript_path) return;
  const r = root(input.cwd);
  const rx = questionRegex(r);
  const { replies, operator, fired, calls, since } = scan(input.transcript_path);
  const state = load(r);
  let pending = [];
  let changed = false;
  // The reply classifier's reading of a reply the operator has answered since (reply-classifier.cjs `asks_operator`,
  // record only, read through reply-record.cjs) ADDS the questions the words miss: when it says the closing message asks
  // the operator, every "?" sentence of that message outside code and quotes is a question. It never removes a word hit.
  // Replay 2026-12-18, macOS instance (wortmuster-05-frage-2026-12-11), translated: 3997 turn-end records; 67 replies
  // whose closing message asked the operator without a word hit ("Is the year right?", "Do the six quotes suit you?",
  // "Which topic shall this session take?") - all of them questions to the operator. Of 145 questions the words held in
  // 60 days the model read 2 as no question, both its misses ("Does that fit, or shall the page just be called ...?").
  // So the words keep their hits; without a record (not wired, the call failed, a reply not yet read) they alone decide.
  let reading = () => null; let seen = 6000;   // the classifier reads the first characters of the closing message only
  try { const rr = require('./reply-record.cjs'); reading = rr.earlierReadings(r, input.session_id, 'asks_operator'); seen = rr.SEEN; } catch (e) { /* words alone */ }  // CHECK-OK: no reader = the words decide, as before the classifier
  for (const rep of replies) {
    const found = questions(rep.text, rx);
    const m = rep.prompt < operator ? reading(rep.fin, rep.end) : null;
    if (m && m.asks_operator) {
      for (const s of sentences(rep.fin.slice(0, seen))) if (s.endsWith('?') && !found.includes(s)) found.push(s);
    }
    for (const q of found) {
      const id = qid(q);
      if (!state[id]) {
        state[id] = { q: q.slice(0, 240), about: contextOf(rep.text, q), asked: new Date().toISOString(),
          session: input.session_id || '', status: 'open', transcript: input.transcript_path };
        changed = true;
      }
      if (rep.prompt < operator && state[id].status === 'open' && !pending.includes(id)) pending.push(id);
    }
  }
  // A question recorded by `add` in this session before the operator's latest prompt holds like a reply question
  // (second review 2026-12-03: an `add` record was listed at the next start but held nothing in the session).
  const sinceMs = Date.parse(since || '');
  for (const [id, v] of Object.entries(state)) {
    if (v.via === 'add' && v.status === 'open' && v.session && v.session === input.session_id
      && !Number.isNaN(sinceMs) && Date.parse(v.asked || '') < sinceMs && !pending.includes(id)) pending.push(id);
  }
  if (changed) { try { save(r, state); } catch (e) { /* state is best effort */ } }
  if (!pending.length || fired) return;
  // The close turn (close-stamp.cjs): a question its session-log entry lists as an open end —
  // by id or by its sentence — passes; it stays open in the state and reaches the next start.
  const ends = closeOpenEnds(r, { sessionId: input.session_id, since, calls });
  if (ends) pending = pending.filter((id) => !(listed(ends, [id]) || listed(ends, [squash(state[id].q)])));
  // An autonomous run may not ask: its question goes into this ledger and stands word for word in the closing message,
  // where the operator reads it. That is all the run can do, so it holds no turn end (2026-12-27, macOS instance: five
  // holds in one evening over such a question, the operator read the same message twice). It stays open here.
  if (pending.length) {
    // bold, code and quote marks are the message's dress; whole words with their question mark, or `Ok?` stands in "Token" (review of #1332)
    const plain = (t) => ` ${squash(String(t || '').replace(/^[ \t]*>+/gm, ' ').replace(/[*`]/g, '')).replace(/[^\p{L}\p{N}?]+/gu, ' ').replace(/[ ?]*\?/g, '?').trim()} `;
    const fin = plain((replies[replies.length - 1] || {}).fin);
    const told = (id) => { const q = plain(state[id].q.length < 240 ? state[id].q : state[id].q.replace(/\S+$/, '')); return (q.includes('?') || q.trim().split(' ').length > 2) && fin.includes(q); };   // the record keeps 240 characters: its last word may be half of one; one or two words without a question mark are no quote
    let auto = false;
    try { auto = pending.some(told) && require('./autonomous-mode.cjs').autonomousMode(input.transcript_path, r); } catch (e) { /* holds as before */ }  // CHECK-OK: no mode reader = the hold stands
    if (auto) pending = pending.filter((id) => !told(id));
  }
  if (!pending.length) return;
  const list = pending.slice(0, 5).map((id) => `${id} "${state[id].q}"`).join(' · ');
  process.stdout.write(JSON.stringify(declare({
    decision: 'block',
    reason: `QUESTION-GATE: ${pending.length} question(s) to the operator are still open after their reply: ${list}`
      + (pending.length > 5 ? ` (+${pending.length - 5})` : '')
      + '. Settle each: node core/helpers/question-gate.cjs resolve <id>=answered|dropped|unanswered|deferred:<their words>'
      + ' - answered = the operator decided it (also EARLIER: an order already in the ledger or a prior prompt); unanswered = they replied without addressing it (ask again where it'
      + ' matters); deferred = THEY postponed it, quote their words in the note (an overlooked question is not deferred).'
      + (ends ? ' Closing: the close stamp passes a question its session-log entry lists as "open end: question <id> …".' : ''),
  }, input)));
}

/**
 * The operator's prompts AFTER the reply that asked `q`, read from the record's transcript.
 * Returns null when the transcript cannot be read or the question is not found in it.
 */
/** The transcript of a session by its id: <config>/projects/<any>/<id>.jsonl; '' when none is found. */
function transcriptOf(session) {
  if (!/^[\w-]{8,}$/.test(session || '')) return '';
  const base = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(require('os').homedir(), '.claude'), 'projects');
  let dirs = [];
  try { dirs = fs.readdirSync(base); } catch (e) { return ''; }  // CHECK-OK: the transcript path is a record field, never a verdict; empty = not found
  for (const d of dirs) { const p = path.join(base, d, `${session}.jsonl`); if (fs.existsSync(p)) return p; }
  return '';
}

function operatorAfter(tp, q, rx, after) {
  let lines;
  try { lines = fs.readFileSync(tp, 'utf8').split('\n'); } catch (e) { return null; }
  const want = qid(q);
  // A question recorded by `add` is not a reply sentence: it counts from the time it was recorded (`after`).
  const since = after ? Date.parse(after) : NaN;
  let seen = false; const out = [];
  for (const line of lines) {
    if (!line.trim()) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    if (!seen && !Number.isNaN(since) && Date.parse(d.timestamp || '') >= since) seen = true;
    const queued = queuedHumanPrompt(d);   // typed while the agent worked: no user record, the operator's words all the same
    if (queued) { if (seen) out.push(queued.trim()); continue; }
    const msg = d.message; if (!msg || !isTranscriptRecord(d)) continue;
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      if (!seen) {
        for (const b of msg.content) {
          // any question sentence: one the reply classifier added has no word hit (gate above)
          if (b.type === 'text' && b.text && sentences(b.text).some((x) => x.endsWith('?') && qid(x) === want)) seen = true;
        }
      }
      continue;
    }
    if (!seen || msg.role !== 'user') continue;
    const t = promptText(msg);
    if (t === null || HOOK_ECHO.test(t) || isNotification(t) || isPeerMessage(d) || isScheduledPrompt(d)) continue;
    out.push(t.trim());
  }
  return seen ? out : null;
}

const squash = (t) => String(t || '').toLowerCase().replace(/\s+/g, ' ').trim();

const RECHECK_FRESH_MS = 24 * 60 * 60 * 1000;
const RECHECK_CALL = 'node core/helpers/question-gate.cjs recheck <id>=<what was measured, where, result>';

/** Content words of a text: letters only, at least five of them, unique, lower-cased. */
function contentWords(t) {
  const out = new Set();
  for (const w of squash(t).replace(/[^\p{L}\p{N}]+/gu, ' ').split(' ')) if (w.length >= 5) out.add(w);
  return out;
}

/**
 * Does the question tool's text raise the recorded question again? The record's sentence inside
 * the text (trailing punctuation aside, at least four content words — a recorded bare "shall I?"
 * is inside every question), or at least 70 % of the content words of sentence + context, when
 * those are eight or more. Thresholds replayed over this brain's history (2026-10-26, 384
 * transcripts, 366 questions through the tool): at 60 % and three words 38 false hits, all of
 * them the recurring session-start question ("n items I can handle — shall I?") against each
 * other; the incident itself scored 0.77 over 13 words; 70 % and eight words hit it and nothing else.
 */
function raisesAgain(record, text) {
  const hay = squash(text);
  const sentence = squash(record.q).replace(/[?.!\s]+$/u, '');
  if (sentence && contentWords(sentence).size >= 4 && hay.includes(sentence)) return 'sentence';
  const words = contentWords(`${record.q || ''} ${record.about || ''}`);
  if (words.size < 8) return false;
  let hit = 0;
  const have = contentWords(hay);
  for (const w of words) if (have.has(w)) hit++;
  return hit / words.size >= 0.7;
}

/**
 * repeats_known_question: does the new question raise a recorded question's MATTER again? A model reads the new question
 * against the records the words picked (raisesAgain) and names the ones it raises; it runs only when the words hit.
 * Replay 2026-12-18, macOS instance (wortmuster-05-frage-2026-12-11): the words held 3 question-tool calls in 60 days.
 * One was false - "which topic shall this session take?" against "N points I can handle - shall I?" (shared generic
 * words); the judge releases it. Two were right and stay held in 4 of 4 runs: two firmware/UI findings re-asked from
 * their records (judge), and "question of yesterday, still open: ..." (the record's own sentence). The incident behind
 * the hold (2026-10-26: a postponed eSIM question re-asked from its own record), rebuilt, holds. Returns the ids judged the same, or null (no binary, a
 * failed or unreadable call: the words' hold stands). Env QUESTION_GATE_BIN (a .cjs/.js runs through node - the
 * fixture's stand-in), QUESTION_GATE_MODEL (default sonnet).
 */
const REPEAT_INSTRUCTION = `An AI assistant is about to put a NEW question to its operator. Below are EARLIER questions it put
to the operator that are still on record unsettled (postponed, unanswered, or left open by an earlier session), each with the
text that stood before it. For each earlier question decide: does the NEW question raise the SAME matter again - the same
object (the same device, file, list, PR, purchase, step) and the same choice - in any wording or language? A restatement
("still open: ...", "my question from yesterday: ...") counts.
NOT the same: another object of the same kind (another list, project, PR, finding, part); a check-in asked anew in every
session by design (which topic this session takes, whether to work through the open items, whether to continue); a question
that only shares generic words ("shall I do that?", "work through the points").
Answer with ONE line of JSON and nothing else: {"repeats_known_question": [<numbers of the EARLIER questions the NEW one raises again>]}
`;
// The text of one question as the word match reads it; the judge gets the same (second review of #1121: it saw question
// and labels only, all questions of the call cut at 1500 characters - a re-ask in the fourth question, or in an option's
// description, was judged on a text that did not hold it, and "not the same" released the hold).
const askText = (q) => [q.question, q.header, ...((q.options || []).map((o) => `${o.label || ''} ${o.description || ''}`))].join(' ');
const JUDGE_MAX = 12000;   // a longer text is not cut and judged: no verdict
function repeatsKnown(hits) {
  const { resolveBin } = require('./intent-classifier.cjs');
  const [cmd, pre] = resolveBin(process.env.QUESTION_GATE_BIN || 'claude');
  if (!cmd) return null;
  const text = [...new Set(hits.flatMap((h) => h.texts))].join('\n');   // only the questions that hit
  // the gate's row in hooks/pretool-gates.json gives it 10 s, and a gate the dispatcher kills fails open - the words'
  // hold would be lost exactly when the judge is slow. The call gets what is left of 9 s (the ledger checks ran before
  // it), 7 at most, and ends hard; no verdict keeps the hold.
  const ms = Math.min(Number(process.env.QUESTION_GATE_JUDGE_MS) || 7000, 9000 - process.uptime() * 1000);
  if (text.length > JUDGE_MAX || ms < 500) return null;
  const body = `${REPEAT_INSTRUCTION}\nNEW: ${text}\n\n`
    + hits.map(({ v }, k) => `EARLIER ${k + 1} (asked ${(v.asked || '').slice(0, 10)}, ${v.status}): ${v.q}\nTEXT BEFORE IT: ${v.about || '(none)'}`).join('\n\n');
  // lean call, the same flags as intent-classifier.cjs (own system prompt, no tools, no MCP); cwd outside the brain
  const r = require('child_process').spawnSync(cmd, [...pre, '-p', '--model', process.env.QUESTION_GATE_MODEL || 'sonnet',
    '--settings', '{"disableAllHooks": true}', '--system-prompt', 'You classify text for a monitoring tool and answer with exactly one line of JSON.',
    '--tools', '', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}'], {
    input: body, encoding: 'utf8', timeout: Math.round(ms), killSignal: 'SIGKILL', cwd: require('os').tmpdir(), windowsHide: true,
    env: { ...process.env, INTENT_CLASSIFIER_CHILD: '1' },
  });
  const m = r.status === 0 && /\{[^{}]*\}/.exec(r.stdout || '');
  if (!m) return null;
  let list;
  try { list = JSON.parse(m[0]).repeats_known_question; } catch (e) { return null; }  // CHECK-OK: an unreadable answer is no verdict; the words' hold stands
  if (!Array.isArray(list)) return null;
  // any element that names no earlier question is no verdict: [9] of two filtered to [] and released every hit (Windows
  // review of #1121)
  const ks = list.map(Number);
  if (ks.some((k) => !Number.isInteger(k) || k < 1 || k > hits.length)) return null;
  return ks.map((k) => hits[k - 1].id);
}

function rechecked(v) {
  const t = Date.parse(v.rechecked || '');
  return Number.isFinite(t) && Date.now() - t < RECHECK_FRESH_MS;
}

/** Records a question tool call may not raise again without a fresh measurement. */
function staleRecords(state, sessionId) {
  const today = new Date().toISOString().slice(0, 10);
  return Object.entries(state).filter(([, v]) => {
    if (v.status === 'deferred' || v.status === 'unanswered') return true;
    // An open question of an earlier day or another session is an orphan (adopt it first).
    return v.status === 'open' && ((v.asked || '').slice(0, 10) < today || (sessionId && v.session && v.session !== sessionId));
  });
}

/**
 * The question sets of the OTHER question-tool calls in the assistant message that carries
 * `toolUseId`. The harness writes each tool_use of one message as its own record with the same
 * message id (measured 2026-10-31: two records 2 s apart, one id). Reads the transcript tail only;
 * fails open (no siblings) without a transcript or when this call is not written yet.
 */
function siblingQuestionSets(tp, toolUseId) {
  if (!tp || !toolUseId) return [];
  let lines;
  try { lines = fs.readFileSync(tp, 'utf8').split('\n').slice(-400); } catch (e) { return []; }
  const calls = [];
  let msgId = null;
  for (const l of lines) {
    let d;
    try { d = JSON.parse(l); } catch (e) { continue; }
    const m = d && d.type === 'assistant' && d.message;
    if (!m || !Array.isArray(m.content)) continue;
    for (const c of m.content) {
      if (!c || c.type !== 'tool_use' || c.name !== 'AskUserQuestion') continue;
      calls.push({ id: c.id, msg: m.id, qs: ((c.input || {}).questions || []) });
      if (c.id === toolUseId) msgId = m.id;
    }
  }
  if (!msgId) return [];
  return calls.filter((c) => c.msg === msgId && c.id !== toolUseId && Array.isArray(c.qs) && c.qs.length).map((c) => c.qs);
}

/** The mode question asked alone right after an answered question-tool call with no other tool call since; once per
 *  distinct question (state .claude-state/question-gate-mode.json). Fails open on any read error. */
function modeAlone(input, q) {
  let on = null; let asksMode = null;
  try {
    const am = require('./autonomous-mode.cjs');
    // the mode-confirm question answers a mode word the operator just said - it never waits behind earlier answers
    if (am.isConfirm(q)) return false;
    on = am.words(root(input.cwd)).on; asksMode = am.asksMode;
  } catch (e) { return false; }
  if (!on || !asksMode || !asksMode(on, String(q.question || ''))) return false;
  let lines;
  try { lines = fs.readFileSync(input.transcript_path, 'utf8').split('\n'); } catch (e) { return false; }
  const askIds = new Set(); let answered = false; let calls = 0; let round = '';
  for (const l of lines) {
    let d; try { d = JSON.parse(l); } catch (e) { continue; }
    const content = d && d.message && Array.isArray(d.message.content) ? d.message.content : [];
    for (const b of content) {
      if (b && b.type === 'tool_use') {
        if (b.name === 'AskUserQuestion') askIds.add(b.id);
        else if (answered) calls += 1;
      } else if (b && b.type === 'tool_result' && askIds.has(b.tool_use_id) && b.tool_use_id !== input.tool_use_id && !b.is_error) {
        answered = true; calls = 0; round = b.tool_use_id;
      }
    }
  }
  if (!answered || calls) return false;
  // the key is the answer round: a new round of answers holds the mode question anew (Windows review 2026-11-18:
  // keyed by the question text alone, a hold that was released stayed `held`, and the next round passed unheld)
  const key = require('crypto').createHash('sha1').update(`${round}\n${String(q.question || '')}`).digest('hex');
  const sp = path.join(root(input.cwd), '.claude-state', 'question-gate-mode.json');
  let st = {}; try { st = JSON.parse(fs.readFileSync(sp, 'utf8')); } catch (e) { /* first */ }
  try { fs.mkdirSync(path.dirname(sp), { recursive: true }); fs.writeFileSync(sp, JSON.stringify(st.held === key ? { passed: key } : { held: key })); } catch (e) { /* ignore */ }
  return st.held !== key;
}

/** PreToolUse on the question tool: an aged question is measured before it is asked again. */
/** Ledger ids named in the questions whose `check:` passes now (core/scripts/ledger-reconcile.py --ids).
 *  Candidates are slugs of three or more parts; the script answers only for ids its registered ledgers carry.
 *  Fails open: no interpreter, a timeout or an unreadable answer = no hit. */
function doneLedgerIds(input, qs) {
  const text = qs.map((q) => [q.question, q.header, ...((q.options || []).map((o) => `${o.label || ''} ${o.description || ''}`))].join(' ')).join(' ');
  // slugs of three or more parts, and the codes a ledger title opens with (KS-110, FA22-03 - 2026-11-18)
  const ids = [...new Set(text.match(/\b[a-z0-9]+(?:-[a-z0-9]+){2,}\b|\b[A-Z][A-Z0-9]*-[0-9]+\b/g) || [])];
  if (!ids.length) return [];
  const r = root(input.cwd);
  const script = path.join(__dirname, '..', 'scripts', 'ledger-reconcile.py');
  const { spawnSync } = require('child_process');
  // python3 first; on Windows it can be the Store stub (OS-17), so an answer that is not JSON tries `python`.
  for (const py of ['python3', 'python']) {
    const p = spawnSync(py, [script, '--root', r, '--ids', ids.join(',')], { encoding: 'utf8', timeout: 8000, windowsHide: true });
    let res; try { res = JSON.parse(String(p.stdout || '').trim().split('\n').pop()); } catch (e) { continue; }
    return Object.entries(res || {}).filter(([, v]) => v === 'pass' || v === 'ticked').map(([k]) => k);
  }
  return [];
}

/** The question tool's text in the instance's declared chat language, judged by reply-language-gate.cjs - the one
 *  reader, word lists and config of the reply check. null = passes (no declared language, or not English). */
function wrongLanguage(input, qs) {
  try {
    const rl = require('./reply-language-gate.cjs');
    const cfg = rl.config(root(input.cwd));
    if (!cfg) return null;
    // fields one per line, so the reader's line rules (a `> ` quote line) stay per field
    const text = qs.map((q) => [q.question, q.header, ...((q.options || []).map((o) => `${o.label || ''}\n${o.description || ''}`))].join('\n')).join('\n');
    const r = rl.judge(text, cfg);
    return r.english ? { ...r, lang: cfg.lang } : null;
  } catch (e) { return null; }  // CHECK-OK: no reader = the question goes on, as before this check
}

function preTool(input) {
  if (String(input.tool_name || '') !== 'AskUserQuestion') return;
  const qs = ((input.tool_input || {}).questions || []);
  if (!Array.isArray(qs) || !qs.length) return;
  // The question in the operator's language (2026-12-21, macOS instance: a decision went out through this tool in
  // English right after English peer messages and code; the operator: "German please". The reply-language Stop check
  // reads only the closing reply, never this tool's input. Replay over that instance's question calls since
  // 2026-11-01: 1977 calls, 27 English, 0 false alarms). First, before the checks that call out to other processes.
  const wl = wrongLanguage(input, qs);
  if (wl) {
    process.stdout.write(JSON.stringify({
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'deny',
        permissionDecisionReason:
          `QUESTION-GATE: the question is English (${wl.en} English, ${wl.declared} ${wl.lang} function words); this instance `
          + `declares "${wl.lang}" as the operator's language (.claude/rules/reply-language.json). Ask it again in that language - `
          + 'question, header and options. Code, paths and names in backticks do not count. A text ordered in English (a PR title, '
          + 'a draft as an option) goes in double quotes, up to 200 characters on one line, or on lines starting with `> `.',
      },
    }));
    return;
  }
  // The mode question ("continue autonomously?") is asked ALONE, after every step that opens a
  // dialog. Measured 2026-10-26 on the macOS instance: the operator answered "yes, change the rule
  // file" and "continue autonomously" in ONE call; the edit ran afterwards, its permission dialog
  // came up in the run that was already autonomous again (operator: "you gave me an interactive
  // request in the autonomous part again"). The mode words are the run's on-words (autonomous-mode.cjs).
  // The same holds across calls (2026-10-31, macOS instance): two question-tool calls in ONE message
  // run side by side - a decision and the mode question - and the answers come back together; the
  // edit the decision needed was then held by the autonomous gate (operator: "you switched to
  // autonomous before you sent me the dialog"). Siblings are read from the transcript by the
  // message id of this call.
  const siblings = siblingQuestionSets(input.transcript_path, input.tool_use_id);
  if (qs.length > 1 || siblings.length) {
    let on = null;
    let asksMode = null;
    let isConfirm = () => false;
    try {
      const am = require('./autonomous-mode.cjs');
      on = am.words(root(input.cwd)).on;
      asksMode = am.asksMode;
      isConfirm = am.isConfirm;
    } catch (e) { on = null; }
    // Only the LAST question of a call counts: that is where the mode question stands by rule, and a
    // question ABOUT autonomy earlier in the call ("how autonomous should the loop be?") is a decision,
    // not the mode question (replayed over the history 2026-10-26: matching any question hit two such).
    // And within it only the question sentence (2026-10-31, the same reader as autonomous-mode.cjs): a
    // decision that merely mentions "the autonomous gate" in its context is no mode question.
    // A question with the mode-confirm header IS the mode question in any wording (2026-12-03, macOS instance: "Weiter
    // autonom an der Liste?" as the last of four questions matched no on-word sentence, the call passed, its answer made the
    // run autonomous before the three dialog edits the same answers had released, and the mode question had to be asked
    // twice). The header is language-independent; the wording test stays for a mode question without that header.
    const isMode = (set) => {
      const lastQ = set[set.length - 1] || {};
      if (isConfirm(lastQ)) return lastQ;
      return on && asksMode && asksMode(on, String(lastQ.question || '')) ? lastQ : null;
    };
    const others = qs.length - 1 + siblings.reduce((n, s) => n + s.length, 0);
    const mode = isMode(qs) || siblings.map(isMode).find(Boolean) || null;
    if (mode) {
      process.stdout.write(JSON.stringify({
        hookSpecificOutput: {
          hookEventName: 'PreToolUse',
          permissionDecision: 'deny',
          permissionDecisionReason:
            `QUESTION-GATE: the mode question ("${String(mode.question || '').slice(0, 80)}") is asked together with ${others} other question(s)`
            + (siblings.length ? ` (${siblings.length + 1} question calls in one message)` : '') + '. '
            + 'Ask the decisions first, then only the steps of their answers that open a dialog (an edit behind an ask rule, a merge the classifier holds, a hand step), '
            + 'then AT ONCE the mode question ALONE - those dialogs would else open in the run that is autonomous again. Work without a dialog (edits, tests, commits) comes after it. '
            + '(Measured 2026-10-26.)',
        },
      }));
      return;
    }
  }
  // The mode question ALONE, but right after answered decisions with no step run since (2026-11-18, macOS instance;
  // the operator: "you put the mode question before the interactive things were done"): the settings.json edit just
  // allowed then met the autonomous gate and stayed undone. Held ONCE per distinct question - the answers may have
  // needed no step, then the same call passes. ponytail: any tool call counts as "the steps ran"; an unrelated call
  // between the answers and the mode question passes. Upgrade: match the answered options to the calls they need.
  if (qs.length === 1 && !siblings.length && modeAlone(input, qs[0])) {
    process.stdout.write(JSON.stringify({
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'deny',
        permissionDecisionReason:
          'QUESTION-GATE: the mode question comes right after answered decisions, with no step run since. '
          + 'If an answer needs a step that opens a dialog (an edit behind an ask rule, a merge the classifier holds, a hand step), do that one first. '
          + 'If none does, ask it again unchanged now - it passes; work without a dialog comes after it. (Measured 2026-11-18.)',
      },
    }));
    return;
  }
  // A question that names a ledger entry runs that entry's check first (operator 2026-10-31, question tool:
  // "Ja, Kern-PR bauen"). Measured twice that evening on the macOS instance: points taken from a register and
  // from a three-hour-old start report went to the operator as decisions while their checks were green - 2 of 4,
  // then 4 of 4 already done. A green check = the item is done: report it, do not ask.
  const done = doneLedgerIds(input, qs);
  if (done.length) {
    process.stdout.write(JSON.stringify({
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'deny',
        permissionDecisionReason:
          `QUESTION-GATE: this question names ledger item(s) that are done (check passes now, or ticked): ${done.slice(0, 4).join(', ')}. `
          + 'A green check means the item is done - tick it with the evidence and report it; ask only what is still open. '
          + '(Measured 2026-10-31: points from an older report reached the operator although they were done.)',
      },
    }));
    return;
  }
  // Kind and matter in plain words (rules/intelligence.md): a code is a lookup handle, at most the trailing reference
  // in parentheses. Ported 2026-12-09 from the Windows instance (operator 2026-10-26, translated: "no idea what you
  // mean - I do not have the context you have"); the reader is question-codes.cjs. A RECORD, not a refusal (macOS
  // content review under "Fewest holds", #918, 2026-12-10): the question goes on, `list` counts it at the session start.
  try {
    const qc = require('./question-codes.cjs');
    const codes = qc.findings(input.tool_input, root(input.cwd));
    if (codes.length) qc.record(root(input.cwd), input.session_id, codes);
  } catch (e) { /* the other question checks still run */ }  // CHECK-OK: a reader that cannot load records nothing; it never held a question
  const state = load(root(input.cwd));
  const hits = [];
  for (const q of qs) {
    const text = askText(q);
    for (const [id, v] of staleRecords(state, input.session_id)) {
      const how = !rechecked(v) && raisesAgain(v, text);
      if (!how) continue;
      const known = hits.find((h) => h.id === id);
      if (!known) hits.push({ id, v, how, texts: [text] });
      else { known.texts.push(text); if (how === 'sentence') known.how = how; }
    }
  }
  if (!hits.length) return;
  // The record's own sentence inside the new question holds as before - a restatement, not a guess. A hit by shared
  // words only goes to a model that judges the matter (`repeats_known_question`): its "not the same" releases that
  // record, no verdict keeps the words' hold.
  const fuzzy = hits.filter((h) => h.how !== 'sentence');
  const same = fuzzy.length ? repeatsKnown(fuzzy) : null;
  if (same) hits.splice(0, hits.length, ...hits.filter((h) => h.how === 'sentence' || same.includes(h.id)));
  if (!hits.length) return;
  const list = hits.slice(0, 3).map(({ id, v }) => `${id} [${v.status}, asked ${(v.asked || '').slice(0, 10)}] "${v.q}"`).join(' · ');
  process.stdout.write(JSON.stringify({
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        `QUESTION-GATE: this question was asked before and is still on record: ${list}. `
        + 'The record is a snapshot of the day it was asked — measure its topic BEFORE asking again '
        + '(the ledger, the device, the log: what a tool can read is not an open point), then ONE call and ask again: '
        + `${RECHECK_CALL} — or, if the topic is settled meanwhile, node core/helpers/question-gate.cjs resolve <id>=answered|dropped:<evidence>; `
        + 'an orphan (open, earlier session) is adopted first: adopt <id>. '
        + '(Measured 2026-10-26: a question postponed ten days earlier was re-asked from its record while the device already carried the answer.)',
    },
  }));
}

function cli(args) {
  const r = root();
  const state = load(r);
  const rx = questionRegex(r);
  // Record a question directly (2026-12-03, outside review of the autonomous refusal: a collected question reached the
  // ledger only by the regex of a reply sentence, and a bare "Release now?" or a question in a code span was lost).
  if (args[0] === 'add') {
    const q = String(args[1] || '').replace(/\s+/g, ' ').trim();
    const ai = args.indexOf('--about', 2);
    const about = ai > 1 ? String(args[ai + 1] || '').trim() : '';
    if (!q || q.startsWith('--')) { console.log('usage: question-gate.cjs add "<the question>" [--about "<context>"]'); return 2; }
    const id = qid(q);
    if (!state[id]) {
      // the asking session's transcript, so `deferred` can check the operator's words after it (second review 2026-12-03)
      const session = process.env.CLAUDE_CODE_SESSION_ID || '';
      state[id] = { q: q.slice(0, 240), about: about.slice(0, 400), asked: new Date().toISOString(),
        session, status: 'open', transcript: transcriptOf(session), via: 'add' };
      save(r, state);
    }
    console.log(`${id} ${state[id].status}: ${state[id].q}`);
    return 0;
  }
  if (args[0] === 'resolve') {
    let bad = 0;
    for (const a of args.slice(1)) {
      const m = /^([0-9a-f]{8})=(\w+)(?::(.*))?$/.exec(a);
      if (!m || !state[m[1]] || !STATUSES.has(m[2])) { console.log(`unknown id or status: ${a}`); bad = 1; continue; }
      if (m[2] === 'deferred') {
        const words = (m[3] || '').trim();
        if (!words) {
          console.log(`${m[1]}: deferred needs the operator's own words (deferred:<quote>); an unanswered question is 'unanswered'`);
          bad = 1; continue;
        }
        // The words must be the OPERATOR's, after the question — checkable, so checked (#269 gap 4).
        // Text the operator pasted is not their words (turn-kind.cjs operatorWords, 2026-10-28).
        const after = state[m[1]].transcript ? operatorAfter(state[m[1]].transcript, state[m[1]].q, rx, state[m[1]].via === 'add' ? state[m[1]].asked : undefined) : undefined;
        if (after === undefined || after === null) {
          console.log(`${m[1]}: deferred cannot be checked — the asking transcript is not readable; `
            + "file it 'unanswered' and ask again, or quote the operator from a prompt of THIS session via adopt");
          bad = 1; continue;
        }
        if (!after.some((p) => squash(operatorWords(p)).includes(squash(words)))) {
          console.log(`${m[1]}: "${words}" is not what the operator wrote after the question (${after.length} prompt(s) read) — `
            + "a paraphrase is not a quotation; an overlooked question is 'unanswered'");
          bad = 1; continue;
        }
      }
      Object.assign(state[m[1]], { status: m[2], note: m[3] || '', resolved: new Date().toISOString() });
      console.log(`${m[1]} -> ${m[2]}`);
    }
    save(r, state);
    return bad;
  }
  if (args[0] === 'recheck') {
    // The measurement that allows an aged question to be raised again: what was read, where,
    // with what result. Words are required — a bare stamp would be the snapshot problem again.
    let bad = 0;
    for (const a of args.slice(1)) {
      const m = /^([0-9a-f]{8})=(.*)$/s.exec(a);
      if (!m || !state[m[1]]) { console.log(`unknown id: ${a}`); bad = 1; continue; }
      const note = m[2].trim();
      if (note.replace(/[^\p{L}\p{N}]+/gu, '').length < 12) {
        console.log(`${m[1]}: recheck needs the measurement in words (what was read, where, result)`);
        bad = 1; continue;
      }
      Object.assign(state[m[1]], { rechecked: new Date().toISOString(), recheck_note: note.slice(0, 300) });
      console.log(`${m[1]} rechecked — ask it again now, or resolve it: answered|dropped:<evidence>`);
    }
    save(r, state);
    return bad;
  }
  if (args[0] === 'adopt') {
    // An orphan: the session that asked is gone. The next session takes it WITH the evidence
    // (#269 gaps 2 and 3): what did the operator write after the question?
    const id = args[1] || '';
    const v = state[id];
    if (!v) { console.log(`unknown id: ${id}`); return 1; }
    const after = v.transcript ? operatorAfter(v.transcript, v.q, rx, v.via === 'add' ? v.asked : undefined) : null;
    console.log(`${id} [${v.status}] ${v.q}`);
    if (v.about) console.log(`  about: ${v.about}`);
    if (after === null) {
      console.log('  operator prompts after it: transcript not readable or question not found in it — '
        + 'settle from the ledger or ask again');
    } else if (!after.length) {
      console.log('  operator prompts after it: none — the session ended on the question');
    } else {
      console.log(`  operator prompts after it (${after.length}, newest last):`);
      for (const p of after.slice(-5)) console.log(`    > ${p.replace(/\s+/g, ' ').slice(0, 200)}`);
    }
    v.adopted = new Date().toISOString();
    save(r, state);
    console.log(`  settle: node core/helpers/question-gate.cjs resolve ${id}=answered|dropped|unanswered|deferred:<quote from above>`);
    return 0;
  }
  if (args[0] === 'list') {
    // The count of the question-codes record (question-codes.cjs): silent at zero, like every clean check.
    let rec = { n: 0 };
    try { rec = require('./question-codes.cjs').count(r); } catch (e) { rec = { n: 0 }; }  // CHECK-OK: no reader, no count line; the open questions still list
    if (rec.n) {
      console.log(`questions that carried an internal code as their main word: ${rec.n} in 14 days, ${rec.sessions} session(s) - `
        + 'say what it is in plain words, the code only in parentheses at the end (record .claude-state/question-codes.jsonl)');
    }
    const open = Object.entries(state).filter(([, v]) => ['open', 'deferred', 'unanswered'].includes(v.status));
    if (!open.length) return 0;
    console.log(`open questions to the operator: ${open.length}`);
    // The context line is what lets the next session match the question to its topic (ledger,
    // decision log) and close it once settled there; a bare sentence cannot be matched.
    const today = new Date().toISOString().slice(0, 10);
    for (const [id, v] of open) {
      console.log(`- [${v.status}] ${(v.asked || '').slice(0, 10)} ${id} ${v.q}`);
      if (v.about) console.log(`    about: ${v.about}`);
      // Asked by an earlier session and still not settled = an orphan: name the one call that
      // shows what the operator said after it, so this session can settle it from evidence.
      if ((v.asked || '').slice(0, 10) < today && v.status !== 'deferred') {
        console.log(`    orphan — settle from evidence: node core/helpers/question-gate.cjs adopt ${id}`);
      }
      // A deferred record is said once, never asked again from this snapshot: the topic is
      // measured first (its ledger, the device), and an answer found there closes it.
      if (v.status === 'deferred') {
        console.log(`    said once — before raising it again, measure its topic: ${RECHECK_CALL.replace('<id>', id)}; `
          + `settled meanwhile: resolve ${id}=answered|dropped:<evidence>`);
      }
    }
    return 0;
  }
  console.log('usage: question-gate.cjs add "<question>" [--about "<context>"] | resolve <id>=answered|dropped|unanswered|deferred:<operator words> ... | recheck <id>=<measurement> | adopt <id> | list');
  return 2;
}

if (process.argv.length > 2) {
  hookExit(cli(process.argv.slice(2)));
} else {
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    try {
      const input = JSON.parse(data || '{}');
      if (input.hook_event_name === 'PreToolUse' || input.tool_name) preTool(input); else gate(input);
    } catch (e) { /* fail open */ }
    hookExit(0);
  });
}
