#!/usr/bin/env node
/**
 * Stop check: a reply that releases the operator ("you can shut down") while something can still be
 * lost does not end the turn.
 *
 * Why (operator, 2026-10-26, through the question tool): "a session must not count as cleanly closed
 * while something that can be lost is still open, something that has to be done in the session".
 * Same day, Windows instance: a close report opened with "Persisted - you can shut down" and carried,
 * in its fourth bullet, a command only the operator could run, pointing into the session's scratchpad
 * that vanishes with it (the operator: "that is fatal"). Skill session-close step 5 (#146) says it in
 * prose; this check makes it bind.
 *
 * Fires only when the turn's closing reply (its last text) contains a RELEASE phrase (English built-ins plus the instance's
 * `release_patterns`). Then it measures, and blocks on any of:
 *   - commits on the current branch that its upstream does not have (`git rev-list @{u}..HEAD`) - in
 *     the working repo, in the shared-memory repo (`$SHARED_MEMORY_REPO`, default
 *     ~/Projects/brain-shared-memory - the path helpers/session-closing.sh reads) and in every repo the
 *     instance lists under `repos` (class search after #149: the close skill only REPORTED the
 *     shared-memory repo, a release outside the skill let its unpushed entries go);
 *   - a hand step left in the reply: a "! <command>" line for the operator (by its form, always), or a hand step read
 *     by the reply classifier (field `hand_step` of its record of THIS reply, .claude-state/reply-classifier.jsonl);
 *     without such a record, a hand-step word (built-in "hand step", instance `hand_patterns`, negation guard);
 *   - a path inside a session scratchpad named in the reply (it ends with the session).
 *   - a release of THIS SESSION ("you can close this session") although no close ran in it: skill session-close leaves
 *     a stamp under `.claude-state/` (scripts of step 2; read by helpers/close-stamp.cjs `closeRan`). Operator, 2026-12-22 (translated): "sessions
 *     sometimes say 'you can close this session' although no close ran at all"; measured the same day over 8 days: 2 real
 *     cases in 83 sessions, one with two unpushed commits. A phrase in quotes, or one that hangs on something still to
 *     come ("after that you can close ..."), releases nothing now. A device ("you can shut down the Mac") is no session.
 * Instance data: .claude/rules/close-loss.json {"release_patterns", "session_release_patterns", "later_words",
 * "hand_patterns"} - regexes;
 * "repos" - more repo paths to measure (a leading ~ is the home directory).
 * Output: {"decision":"block","reason":"CLOSE-LOSS: ... Open: <items>"}. Fails open on unreadable input.
 *
 * Frequency design: no cooldown on purpose. The trigger is a release phrase, which a session says once,
 * at its close - not a pattern of ordinary turns - and every block names a loss that is measured, not
 * guessed (an unpushed commit, a hand step, a scratchpad path). Clearing the item or holding the release
 * back ends it; a quiet period would let exactly the fatal case (release with a loss open) through.
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { requestReading } = require('./reply-record.cjs');
const { execFileSync } = require('child_process');
const os = require('os');
const { closeRan } = require('./close-stamp.cjs');
const { isNotification, isAgentOrigin, isTranscriptRecord } = require('./turn-kind.cjs');

const HOOK_ECHO = /^Stop hook feedback:/;
const TAIL_BYTES = 4 * 1024 * 1024;
const BUILTIN_RELEASE = ['\\byou can (now )?(shut (it )?down|close (the session|everything)|end the session|turn (it|everything) off)\\b',
  '\\bsafe to (shut down|close the session|end the session)\\b'];
// "this", "the" or "your" session; a window, a tab, a terminal only as "this" one ("you can close the window" is about a
// login page); a button or a key behind it is about a program ("you can close the chat with the X button"); "can be
// closed" of "the" session only where the clause ends ("the session can be closed by the server after 30 minutes" is not).
const OWN_SESSION = '(?:(?:this|the|your) (?:session|chat|conversation)|this (?:window|tab|terminal)|claude code)\\b(?!\\s+(?:panel|(?:with|via|by|using) (?:the|a|esc|ctrl|cmd|alt)\\b))';
const FILL = '(?:(?:now|safely|simply|just|also) ){0,3}';
const BUILTIN_SESSION = [
  // "I will go ahead and ..." and "shall I go ahead and ...?" speak of the writer's own step
  `\\b(?:you (?:can|may) ${FILL}|feel free to |go ahead and (?<!\\b(?:I|we|me)\\b(?:(?!\\byou\\b)[^,;:.])*))(?:close|end) ${OWN_SESSION}`,
  `\\bthis session (?:(?:is|has)\\b[^.]{0,40}\\band )?(?:can|may) ${FILL}be (?:closed|ended)\\b`,
  `\\bthe session (?:can|may) ${FILL}be (?:closed|ended)(?: now)?(?=\\s*(?:[.!,:;(–—-]|$))`,
  '\\bsafe to (?:close|end) (?:this|the|your) session\\b'];
// A courtesy waits for the reader alone ("when you are ready", "if there's nothing else", "after reading this"): it is
// taken out of the sentence before anything is read, so it is no condition in front of the phrase nor behind it.
const COURTESY = new RegExp([
  "\\b(?:if|when|whenever)\\s+you(?: are|['’]re)? (?:ready|like|want|done)\\b",
  "\\b(?:if|when|once|unless|as long as)\\s+(?:" + [
    "there(?: is|['’]s) (?:nothing|something|anything|no \\w+) (?:else|more|left)\\b",
    "that(?: is|['’]s) (?:all|it|everything)\\b",
    'you (?:have|need|want) (?:(?:no|any|some|further|other|more) )*(?:(?:nothing|something|anything)(?: (?:else|more|further))?|questions?|requests?)\\b',
    '(?:it|that) suits you\\b', "you(?:['’]ve| have) read (?:this|it)\\b"].join('|') + ')',
  '\\b(?:after|before) (?:reading (?:this|it)|(?:you|I) (?:go|leave))\\b'].join('|'), 'giu');
const CONDITION = 'once(?! more\\b| again\\b)|when|if|until|unless|as (?:soon|long) as';
const BUILTIN_LATER = [`\\b(?:after that|afterwards|${CONDITION})\\b`, '\\bthen,?\\s+(?:you|feel|go|this|the)\\b', '\\bthen\\b.*\\band\\s*$',
  // "before" and "after" put it off where they open a clause; inside one they tell when a thing was done
  '(?:^\\W*|[,;:(–—-]\\s*)(?:before|after(?! all\\b))\\b', '\\bbefore\\s*$',
  "(?:\\bnot|n['’]t|\\bnever|\\bcannot)(?:\\s+(?!(?:and|but|so)\\b)[\\w'’-]+){0,3}\\s*$"];
// a condition that follows the phrase: "you can close this session now, but only once CI is green"
const BEHIND = '^[\\s,(–—-]*(?:(?:now|safely|but|only)[\\s,(–—-]+)*';
const QUOTED = /„[^“”"\n]*[“”"]|"[^"\n]*"|“[^”\n]*”|`[^`\n]*`/g;
/** The sentence that releases this session now, or ''. */
function sessionRelease(text, inst) {
  const re = rx(BUILTIN_SESSION, inst.session_release_patterns), later = rx(BUILTIN_LATER, inst.later_words);
  const after = rx([`${BEHIND}(?:${CONDITION}|after)\\b`], (inst.later_words || []).map((w) => `${BEHIND}(?:${w})`));
  return String(text || '').replace(/```[\s\S]*?```/g, ' ').replace(QUOTED, ' ').split(/(?<=[.!?])\s+|\n/)
    .find((sentence) => {
      const s = sentence.replace(COURTESY, ' ');
      const m = re.exec(s);
      if (!m || after.test(s.slice(m.index + m[0].length))) return false;
      // what stands before a ", so" is the reason, not a condition: "I checked it when CI was done, so you can close ...";
      // without the comma it is part of the condition: "once you have done so you can close ..."
      const lead = s.slice(0, m.index).replace(/^.*[,;]\s+so\b/i, '');
      return !later.test(lead) && !later.test(lead + m[0]);
    }) || '';
}
// "no hand step" names none (2026-10-28: a negated hand word blocked a clean close)
const BUILTIN_HAND = ['(?<!\\bno )(?<!\\bwithout )\\bhand step\\b(?!-)'];
// A line that starts with "! <command>" is a command for the operator's prompt by its form, in any language: it holds
// whatever the classifier says (the incident of 2026-10-26 was such a line).
const BANG = /(^|\n)\s*[-*]?\s*`?!\s?[a-z]/iu;
const SCRATCH = /\/(?:private\/)?tmp\/claude-[^\s`'")]*\/scratchpad\b[^\s`'")]*/;

function rx(builtins, extra) {
  const list = [...builtins];
  for (const s of extra || []) { try { new RegExp(s); list.push(s); } catch (e) { /* skip a broken regex */ } }
  return new RegExp(list.join('|'), 'iu');
}

// A hand word right after a negation names no hand step - in ANY pattern, built-in or instance (2026-11-06,
// Windows instance: the German instance pattern "handgriff" had no lookbehind, and "kein Handgriff" held a clean
// release twice). The guard lives here once instead of in every pattern; an instance adds its language's words
// as `negation_words` (template: templates/rules-instance/close-loss.json).
const BUILTIN_NEGATION = ['no', 'not', 'without', 'none', 'nothing'];
// Words that may stand between a negation and the hand word it still governs: determiners, possessives, adjectives of
// state, "for/of", and the verbs of waiting/needing ("nothing waits for a hand step"). An instance adds its language's
// as `negation_bridge_words`.
const BUILTIN_BRIDGE = ['a', 'an', 'the', 'any', 'one', 'single', 'more', 'further', 'other', 'open', 'pending',
  'remaining', 'outstanding', 'manual', 'your', 'my', 'our', 'their', 'for', 'of', 'waits', 'wait', 'waiting', 'awaits',
  'needs', 'requires', 'calls'];

/** True when a negation governs the hand word: it stands in the hand word's clause (back to the last . ! ? ; : , or line
 * break, at most 120 characters) and only bridge words follow it - or it is one of the two words right before (the
 * original window, kept so "keinen offenen Handgriff" needs no data). A negation of something else in the clause
 * ("Not done yet and a hand step is open", "I could not finish it so a hand step ...") governs nothing (2026-12-06,
 * macOS instance, merge-train review: the whole-clause window let both through). */
function negated(tokens, neg, bridge) {
  for (let i = tokens.length - 1; i >= 0; i--) {
    if (!neg.has(tokens[i])) continue;
    if (i >= tokens.length - 2 || tokens.slice(i + 1).every((w) => bridge.has(w))) return true;
  }
  return false;
}

function handNamed(text, patterns, negations, bridges) {
  const lower = (l) => new Set(l.map((w) => String(w).toLowerCase()));
  const neg = lower([...BUILTIN_NEGATION, ...(negations || [])]);
  const bridge = lower([...BUILTIN_BRIDGE, ...(bridges || [])]);
  for (const s of patterns) {
    let re;
    try { re = new RegExp(s, 'giu'); } catch (e) { continue; } // skip a broken regex
    for (const m of text.matchAll(re)) {
      // 2026-11-24 (macOS instance): "Nothing waits for a hand step of yours" was held twice - "Nothing" stood four
      // words before; the clause window plus the bridge words reach it
      const head = text.slice(Math.max(0, m.index - 120), m.index);
      const clause = head.slice(Math.max(...['.', '!', '?', ';', ':', ',', '\n'].map((c) => head.lastIndexOf(c))) + 1);
      const before = clause.toLowerCase().match(/[\p{L}']+/gu) || [];
      if (!negated(before, neg, bridge)) return true;
    }
  }
  return false;
}

// The reply classifier's reading of THIS closing reply decides the hand step (wortmuster plan item 8, 2026-12-14): four
// false-hold rounds (2026-10-28, 10-31, 11-24, 12-06) came from negations and compounds the word lists could not read.
// Its record (helpers/reply-classifier.cjs, async Stop hook) is matched by session and by the reply's tail - the record
// keeps the last 600 characters - so an older reply's record never decides. The classifier runs at the same Stop and
// writes ~4 s later (median of 3567 hook records on the macOS instance, 2026-12-14), so the gate waits for it - only on a
// release turn, only where the log was written in the last week (wired), at most CLOSE_LOSS_WAIT_MS (default 7000) and
// never past 8 s of the gate's own run. No record in time, a failed call or a record without the field: the words decide.
const CLASSIFIER_LOG = (cwd) => process.env.REPLY_CLASSIFIER_LOG || path.join(cwd, '.claude-state', 'reply-classifier.jsonl');
const WAIT_MS = Number(process.env.CLOSE_LOSS_WAIT_MS || 7000);
// The whole run stays under 8 s, whatever the git calls took before: the dispatcher kills a check at 10 s and a killed
// check judges nothing (measured twice on the macOS instance: "the check timed out or was killed after 10000 ms").
const T0 = Date.now();
const BUDGET_MS = 8000;
const WIRED_MS = 7 * 24 * 3600 * 1000;
const fold = (s) => String(s || '').replace(/\s+/g, ' ').trim();

function recordOf(file, session, text) {
  const want = fold(text);
  let lines;
  try { lines = readTail(file, 512 * 1024); } catch (e) { return undefined; }  // CHECK-OK: no log = no record; the words decide
  for (let i = lines.length - 1; i >= 0; i--) {
    let r; try { r = JSON.parse(lines[i]); } catch (e) { continue; }
    if (!r || r.mode !== 'hook' || r.session !== session) continue;
    const got = fold(r.text);
    if (!got || !want.endsWith(got) || got.length < Math.min(want.length, 300)) continue;
    return r.model && typeof r.model.hand_step === 'boolean' ? r.model : null;  // a failed call: found, no reading
  }
  return undefined;
}

function classifierReading(cwd, session, text, waitMs = WAIT_MS) {
  const file = CLASSIFIER_LOG(cwd);
  requestReading(file, session, text);   // the classifier may run on demand only (helpers/reply-record.cjs)
  try { if (Date.now() - fs.statSync(file).mtimeMs > WIRED_MS) return null; } catch (e) { return null; }  // CHECK-OK: not wired = words
  const until = Math.min(Date.now() + waitMs, T0 + BUDGET_MS);
  for (;;) {
    const m = recordOf(file, session, text);
    if (m !== undefined) return m;
    if (Date.now() >= until) return null;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
  }
}

function readTail(file, bytes = TAIL_BYTES) {
  const size = fs.statSync(file).size;
  const start = Math.max(0, size - bytes);
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    const lines = buf.toString('utf8').split('\n');
    if (start > 0) lines.shift();
    return lines;
  } finally { fs.closeSync(fd); }
}

/** The closing reply of the running turn: the text of the agent's LAST message that has text, after the operator's
 * last message. Not every text of the turn: a corrected close report replaces the one before it, as the operator
 * reads it — measured 2026-10-28 (macOS instance): the first report released and named a reload, the corrected
 * report dropped it, and the check read the first one again on every stop until the operator wrote (a loop). */
function replyText(transcriptPath) {
  let last = '';
  for (const line of readTail(transcriptPath)) {
    if (!line.trim()) continue;
    let d;
    try { d = JSON.parse(line); } catch (e) { continue; }
    const msg = d.message;
    if (!msg || !isTranscriptRecord(d)) continue;
    if (msg.role === 'user' && typeof msg.content === 'string') {
      if (!HOOK_ECHO.test(msg.content) && !isNotification(msg.content) && !isAgentOrigin(d)) last = '';
      continue;
    }
    if (msg.role !== 'assistant' || !Array.isArray(msg.content)) continue;
    const text = msg.content.filter((b) => b && b.type === 'text' && b.text).map((b) => b.text).join('\n');
    if (text) last = text;
  }
  return last;
}

/** When the session began: the first timestamp of its transcript, or ''. */
function sessionBegan(transcriptPath) {
  const fd = fs.openSync(transcriptPath, 'r');
  try {
    const buf = Buffer.alloc(256 * 1024);
    const m = /"timestamp":\s*"([^"]+)"/.exec(buf.toString('utf8', 0, fs.readSync(fd, buf, 0, buf.length, 0)));
    return m ? m[1] : '';
  } finally { fs.closeSync(fd); }
}

function unpushed(cwd) {
  try {
    const n = execFileSync('git', ['-C', cwd, 'rev-list', '--count', '@{u}..HEAD'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    return Number(n) || 0;
  } catch (e) { return 0; } // no repo or no upstream: nothing measurable to lose here
}

function judge(input) {
  const cwd = input.cwd || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  // rules and state live at the project root; the shell may stand in a subfolder or a neighbor repo (2026-12-22)
  const root = process.env.CLAUDE_PROJECT_DIR || cwd;
  if (!input.transcript_path) return null;
  const text = replyText(input.transcript_path);
  let inst = {};
  try { inst = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'close-loss.json'), 'utf8')); } catch (e) { /* built-ins */ }
  const ends = sessionRelease(text, inst);
  if (!ends && !rx(BUILTIN_RELEASE, inst.release_patterns).test(text)) return null;
  const open = [];
  const own = String(input.session_id || path.basename(input.transcript_path, '.jsonl'));
  // session-closing.sh writes to CLAUDE_PROJECT_DIR or its own folder: a close made in a worktree leaves its stamp at the
  // worktree's root, and the shell may stand below it. A shared stamp without an id counts only there and at the project
  // root: in a folder further up it is somebody else's.
  const began = ends ? sessionBegan(input.transcript_path) : '';
  let closed = !ends || closeRan(root, own, began);
  for (let d = path.resolve(cwd), last = '', top = false; !closed && d !== last; last = d, d = path.dirname(d)) {
    const here = !top && fs.existsSync(path.join(d, '.git'));
    closed = closeRan(d, own, here ? began : '');
    top = top || here;
  }
  if (!closed) {
    open.push('no close ran in this session (skill session-close) - run it if the operator asked for the end, else drop the sentence and say what the close would still save');
  }
  const home = os.homedir();
  const repos = [cwd, process.env.SHARED_MEMORY_REPO || path.join(home, 'Projects', 'brain-shared-memory'),
    ...(inst.repos || []).map((r) => String(r).replace(/^~(?=$|[\\/])/, home))];
  const seen = new Set();
  for (const r of repos) {
    const key = path.resolve(r);
    if (seen.has(key)) continue;
    seen.add(key);
    const n = unpushed(r);
    if (n) open.push(`${n} commit(s) not pushed in ${path.basename(key)}`);
  }
  const session = input.session_id || path.basename(input.transcript_path, '.jsonl');
  const reading = classifierReading(root, session, text);
  const hand = BANG.test(text) || (reading ? reading.hand_step
    : handNamed(text, [...BUILTIN_HAND, ...(inst.hand_patterns || [])], inst.negation_words, inst.negation_bridge_words));
  if (hand) open.push(`a hand step for the operator in the reply${reading && reading.hand_step ? ' (read by the reply classifier)' : ''}`);
  const sp = SCRATCH.exec(text);
  if (sp) open.push(`a path inside the session scratchpad (${sp[0].slice(0, 80)})`);
  if (!open.length) return null;
  return 'CLOSE-LOSS: the reply releases the operator, but something can still be lost - finish it first ' +
    '(push; put the step through the question tool and run it on yes; copy the file to a lasting place), ' +
    `or withhold the release and say what is awaited. Open: ${open.join('; ')}`;
}

module.exports = { judge, sessionRelease, replyText, BUILTIN_RELEASE, BUILTIN_HAND, BANG, rx, handNamed, recordOf };

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input;
    try { input = JSON.parse(raw); } catch (e) { hookExit(0); }
    let reason = null;
    try { reason = judge(input); } catch (e) { reason = null; }
    if (reason) console.log(JSON.stringify({ decision: 'block', reason }));
    hookExit(0);
  });
}
