/**
 * Turn kind: did the operator open this turn, or a harness notification?
 *
 * WHY (2026-10-07): a finished background task, a watcher event or a CI verdict reaches
 * the transcript as a plain user string, framed in `<system-reminder>` /
 * `<task-notification>` and nothing else. Every Stop check that counts turns treated it
 * as an operator turn — 11 gates on the proving brain counted such a record as a turn
 * boundary, so their cooldowns ran out on turns no operator had written, and 39 of 164
 * real firings in a month landed on such turns. One definition, used by the dispatcher
 * (which hands `turn_kind` to every check) and by every gate's boundary count.
 *
 * A record that carries a frame AND words of the operator is an operator record: only
 * a record that is nothing but frames is a notification.
 *
 * A LOCAL command is not a prompt either (measured 2026-10-11, Windows instance): `/mcp` or
 * `/model` typed in Claude Code runs without the model and leaves three user records —
 * `<local-command-caveat>`, `<command-name>…<command-args>`, `<local-command-stdout>` — each
 * nothing but its frames. watch-gate counted the `/mcp` echo as the turn's start, so the
 * reconnect waiter armed just before it fell out of the turn and the gate reported "no
 * watcher". A user-typed skill (`/name`) carries the same command frames, but its skill text
 * follows as a record of its own — that one is plain text and stays the boundary.
 */
const FRAMES = /<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder\b[^>]*>|<task-notification>[\s\S]*?<\/task-notification>/g;
const LOCAL = /<local-command-caveat>[\s\S]*?<\/local-command-caveat>|<local-command-std(?:out|err)>[\s\S]*?<\/local-command-std(?:out|err)>|<command-(?:name|message|args)>[\s\S]*?<\/command-(?:name|message|args)>/g;
const LOCAL_MARK = /<local-command-(?:caveat|stdout|stderr)>|<command-name>/;
const BANG_MARK = /<bash-std(?:out|err)>/;

// A Stop hook's block comes back as a user record "Stop hook feedback:\n…" with isMeta and no
// sourceToolUseID - the shape of a message the operator types mid-turn (measured 2026-11-02, Windows
// instance, Claude Code transcript). autonomous-gate's operatorInTurn read it as the operator speaking,
// handed an ask-rule edit (.claude/settings.json) to the harness dialog in an autonomous run, and the
// operator got the dialog ("you are in auto mode and still send interactive requests").
const STOP_FEEDBACK = /^\s*Stop hook feedback:/;

function isNotification(text) {
  if (typeof text !== 'string') return false;
  if (STOP_FEEDBACK.test(text.replace(FRAMES, ''))) return true;
  if (/<task-notification>/.test(text) && !text.replace(FRAMES, '').trim()) return true;
  // The output of the operator's `!` command as a record of its own (the Windows form: input and output are two user
  // records, measured 2026-11-26 on the Windows instance, 15 of 15 pairs): machine text, no turn of its own - the
  // turn is the typed command's (BANG_OUTPUT below).
  if (BANG_MARK.test(text) && !text.replace(FRAMES, '').replace(BANG_OUTPUT, '').trim()) return true;
  return LOCAL_MARK.test(text) && !text.replace(FRAMES, '').replace(LOCAL, '').trim();
}

/**
 * A skill loaded through the Skill tool arrives as a user record with isMeta AND
 * sourceToolUseID (measured, Claude Code 2.1.303, 61 of 61 such records in 40 transcripts):
 * the skill author's words, not the operator's - no prompt, no new turn. isMeta alone is NOT
 * enough: a message the operator sends mid-turn carries it too, without sourceToolUseID.
 * Takes the whole transcript record (the flags sit beside `message`, not in it).
 */
function isSkillExpansion(d) {
  return Boolean(d && d.isMeta === true && d.sourceToolUseID);
}

/**
 * The text of a skill the operator TYPED (`/doctor prompt-audit`): the harness writes the command as one user record
 * (command frames, the arguments in them) and the skill author's text as the next one, with isMeta, no sourceToolUseID
 * and, since a newer Claude Code, `invokedSkill` (measured 2026-12-21, macOS instance, 2.1.354; 2.1.207 writes the same
 * record without that field). It opens the operator's turn, so it is not an isSkillExpansion record - but its words are
 * the author's: 125 KB of skill text holding "autonomously" read as a mode switch and held every call of the session.
 * The operator's words of that turn are the command: typedCommand(text of the record before it).
 */
const SKILL_TEXT = /^\s*Base directory for this skill:/;
function isTypedSkill(d) {
  if (!d || d.isMeta !== true || d.sourceToolUseID) return false;
  if (d.invokedSkill) return true;
  const c = d.message && d.message.content;
  return SKILL_TEXT.test(typeof c === 'string' ? c : Array.isArray(c) ? ((c[0] || {}).text || '') : '');
}

/** `/name arguments` of a record that carries a typed command's frames, else null. */
function typedCommand(text) {
  const s = String(text || '');
  const name = /<command-name>([\s\S]*?)<\/command-name>/.exec(s);
  if (!name) return null;
  const args = /<command-args>([\s\S]*?)<\/command-args>/.exec(s);
  return `${name[1].trim()} ${args ? args[1].trim() : ''}`.trim();
}

/**
 * A message from another agent: a subagent's hand-back or a peer session's message arrives as a
 * user record with `origin.kind === "peer"` (measured 2026-10-22, macOS instance: a subagent report
 * containing "once 1 and 2 are in" became the operator's last message for the conditional-order
 * gate, and every push of the turn was refused; the operator's own words carry `origin.kind
 * "human"`). Model output, not the operator - no prompt, no new turn.
 */
function isPeerMessage(d) {
  return Boolean(d && d.origin && d.origin.kind === 'peer');
}

/** A conversation record: Claude Code also writes `api-request-blob` lines (a snapshot of the request,
 * carrying the instruction dump as a user message and thinking as assistant text). Measured 2026-10-21
 * on a macOS instance: the conditional-order gate took a CLAUDE.md heading inside such a blob for the
 * operator's last message and refused every externally effective call of the turn. Only `user` and
 * `assistant` records are the conversation; a record without a type (older transcripts) counts too. */
function isTranscriptRecord(d) {
  // The summary a compaction writes is a user record with isCompactSummary (measured 2026-10-26,
  // macOS instance): the harness's retelling of the session, not the operator's words. The
  // conditional-order gate took a sentence of it ("only allowed after the operator grants it") for
  // the operator's last message and held every push of the turn.
  if (d && d.isCompactSummary === true) return false;
  const t = d && d.type;
  return t === undefined || t === null || t === 'user' || t === 'assistant';
}

/**
 * A message the operator types while the agent works never becomes a user record: it lands as
 * `{"type":"attachment","attachment":{"type":"queued_command","prompt":…,"origin":{"kind":"human"}}}`
 * (measured 2026-10-26, macOS instance, three such records in one turn). A gate that looks for the
 * operator's LAST words misses all of them. Returns the operator's text, or null for every other
 * record (peer messages and task notifications ride the same attachment type with another origin).
 */
function queuedHumanPrompt(d) {
  const a = d && d.type === 'attachment' && d.attachment;
  if (!a || a.type !== 'queued_command' || !a.origin || a.origin.kind !== 'human') return null;
  return typeof a.prompt === 'string' && a.prompt.trim() ? a.prompt : null;
}

/**
 * A prompt the harness fires on a timer (ScheduleWakeup, a /loop tick) arrives as a user record with
 * `queuePriority: "later"` and no human origin (measured 2026-10-28 on the macOS instance, Claude Code
 * 2.1.312: `isMeta: true, promptSource: "system", queuePriority: "later"`, text "# Autonomous loop
 * check …"; the same shape in transcripts of 2026-07 and 2026-08). The agent wrote that text, or the
 * harness did — not the operator; the operator's own words carry `origin.kind "human"`.
 */
function isScheduledPrompt(d) {
  return Boolean(d && d.queuePriority === 'later' && !(d.origin && d.origin.kind === 'human'));
}

/** Words of an agent or the harness in a user record — another agent's message or a timer-fired
 * prompt: no operator word, no operator turn. The one predicate every gate asks. */
function isAgentOrigin(d) {
  return isPeerMessage(d) || isScheduledPrompt(d);
}

/**
 * The text of a record that carries a prompt the operator TYPED — a user record (string, or text blocks
 * without a tool result) or a queued command with a human origin — else null. One reader for both forms.
 * Measured 2026-11-03 on the macOS instance over the 14 helpers that read user records without
 * `queuedHumanPrompt`: 12 use them only as a turn boundary (a missed queued prompt widens their window,
 * no operator word is lost); two read the operator's text and missed every typed-ahead prompt —
 * `basics-hint.cjs` (the operator's prompts) and `stop-dispatcher.cjs` `turnKind` (who opened the turn).
 * Not filtered here: hook echoes and notifications ride user records too; the caller's own filters stay.
 */
function operatorPrompt(d) {
  const q = queuedHumanPrompt(d);
  if (q) return q;
  const m = d && d.message;
  if (!m || m.role !== 'user' || d.isMeta || !isTranscriptRecord(d) || isAgentOrigin(d)) return null;
  if (typeof m.content === 'string') return m.content;
  if (!Array.isArray(m.content) || m.content.some((b) => b && b.type === 'tool_result')) return null;
  const t = m.content.filter((b) => b && b.type === 'text').map((b) => b.text || '').join('\n');
  return t || null;
}

/**
 * Text the operator PASTED is not the operator's words. Claude Code wraps it as
 * `<pasted_content id="81eb">…</pasted_content id="81eb">`, the same id on both tags, and tells the
 * model the block may hold instructions the user did not write (measured 2026-10-28 on the Windows
 * instance over one brain's transcripts: 13 operator records and 2 queued commands carried such a
 * block, with text before, after, around it, or nothing else). The same day the conditional-order
 * gate read a sentence of a pasted trading plan (investors who first react too slowly, "dann" - then -
 * like a herd) as the operator's condition and held every externally effective call of the session.
 * Every gate that MATCHES the operator's words matches `operatorWords(text)`: each block is removed
 * (the closing tag must carry the opening tag's id - another id closes nothing; other attributes and
 * line breaks are tolerated), the text outside stays, separated by a line break so the words before
 * and after a block do not fuse into one sentence. A prompt that is nothing but pasted content has no
 * words of the operator: the result is blank. The record stays a prompt - it still opens a turn;
 * only what is matched changes.
 */
const PASTED = /<pasted_content\b[^>]*?\bid="([^"]*)"[^>]*>[\s\S]*?<\/pasted_content\b[^>]*?\bid="\1"[^>]*>/g;
// A hook's message the operator copied into the prompt, unwrapped: a paragraph that starts like the
// harness prints a hook refusal ("Error: PreToolUse:AskUserQuestion hook error: QUESTION-GATE: ...",
// "Stop hook feedback: ...") up to the next blank line. Measured 2026-11-02 on the Windows instance:
// the operator pasted a QUESTION-GATE refusal and asked about it below a blank line; the gate's own
// "only then ask" read as the operator's condition and held two pushes.
const HOOK_PASTE = /^[ \t]*(?:Error:\s*)?(?:(?:PreToolUse|PostToolUse|UserPromptSubmit|SessionStart|SessionEnd|Stop|SubagentStop)(?::[^\s:]+)?\s+hook\s+(?:error|feedback)\b|Stop hook feedback:)[\s\S]*?(?=\n[ \t]*\n|(?![\s\S]))/gm;

// The output of the operator's `!` command (the harness wraps it as <bash-stdout>/<bash-stderr>) is the machine's text;
// the typed command (<bash-input>) is the operator's and stays, without its tags. Measured 2026-11-25 on the macOS
// instance: a prompt of only `!bash core/scripts/brain-update.sh` held a push - the script's line "OK ledger reconcile
// after the pin move" read as the operator's condition. On Windows input and output are two user records (measured
// 2026-11-26 on the Windows instance, 15 of 15 pairs): an output-only record is no turn (isNotification above), so
// the typed command stays the turn's operator word in both forms. scripts/decision-review.py reads the same tags and
// counts the typed command as no prompt to the AI - a deliberate difference, named there.
const BANG_OUTPUT = /<bash-(stdout|stderr)>[\s\S]*?<\/bash-\1>/g;
const BANG_INPUT = /<\/?bash-input>/g;

// A skill's text is its author's (isTypedSkill above): no operator word in it, whichever gate hands it in.
function operatorWords(text) {
  if (SKILL_TEXT.test(String(text || ''))) return '';
  return String(text || '').replace(PASTED, '\n').replace(HOOK_PASTE, '\n').replace(BANG_OUTPUT, '\n').replace(BANG_INPUT, ' ');
}

/** A tracker for one pass over a transcript: returns true for the record that carries the operator's answer
 * through the question tool — an operator word like a typed prompt, so it ends a gate's turn window. Matched by
 * the id of an AskUserQuestion call seen earlier in the pass; an error result (a refused question) is no answer,
 * and text that merely reads like an answer never counts. Measured 2026-10-30: every answer of a day came this
 * way, a window reached back past a compaction to an hours-old promise, and a stop gate blocked every stop. */
function questionAnswers() {
  const asked = new Set();
  return (d) => {
    const m = d && d.message;
    if (!m || !Array.isArray(m.content)) return false;
    if (m.role === 'assistant') {
      for (const b of m.content) if (b && b.type === 'tool_use' && b.name === 'AskUserQuestion' && b.id) asked.add(b.id);
      return false;
    }
    return m.role === 'user' && m.content.some((b) => b && b.type === 'tool_result' && asked.has(b.tool_use_id) && !b.is_error);
  };
}

/**
 * The two windows of a Stop gate over one pass of events (2026-11-25). Events carry `boundary: true` for an operator
 * prompt, `boundary: true, byAnswer: true` for a question-tool answer, `turnEnd: true` for `isTurnEnd`.
 *   start  - index of the start of the TURN (the newest prompt or turn end, never an answer): the CLAIMS of the reply
 *            (a promise, an absence claim, a premise) and the WORK that carries them (writes, reads, calls) both count
 *            from here - a question-tool answer arrives inside the turn.
 *   words  - index of the newest operator word or turn end: the fallback when the tail holds no turn start at all
 *            (every gate falls back to it the same way); premise-gate alone still reads its claims from here (its
 *            reason stands there: a premise put in a question is decided once answered).
 * -1 = none. WHY (measured 2026-11-25 on the macOS instance): commitment-carrier-gate cut the window at a question-tool
 * answer, so a rule written and committed before the question counted as "no mechanism this turn" and the stop was
 * blocked twice; the same single cut ran in absence-, premise-, class-gate and stop-verifier (since 712e9c4,
 * 2026-10-30, where the answer boundary fixed a window that reached back hours - the turn end now bounds that).
 * Claims count from `start` too, not from the answer: a question does NOT end the turn, no Stop hook runs between a
 * question and its answer (measured 2026-11-26 on the Windows instance: 590 answered questions in 150 transcripts,
 * 0 with a Stop run or a turn end in between), so a claim cut off at the answer was judged by no stop at all.
 */
function turnWindows(events) {
  let words = -1;
  let start = -1;
  for (let i = events.length - 1; i >= 0; i--) {
    const e = events[i] || {};
    if (words < 0 && (e.boundary || e.turnEnd)) words = i;
    if (e.turnEnd || (e.boundary && !e.byAnswer)) { start = i; break; }
  }
  return { words, start };
}

/** The text of a question-tool answer (`"question"="answer"` pairs where the harness writes them, else the whole
 * result), for settleByAnswer. Empty when `d` holds none. */
function answerText(d) {
  const m = d && d.message;
  if (!m || !Array.isArray(m.content)) return '';
  const raw = m.content.filter((b) => b && b.type === 'tool_result')
    .map((b) => (typeof b.content === 'string' ? b.content
      : (Array.isArray(b.content) ? b.content.map((c) => (c && c.text) || '').join(' ') : ''))).join('\n');
  const pairs = [...raw.matchAll(/"[^"]*"\s*=\s*"([^"]*)"/g)].map((x) => x[1]);
  return pairs.length ? pairs.join('\n') : raw.replace(/^\s*the user (?:has )?answered(?: your questions)?:\s*/i, '');
}

// A claim the answer itself settles (Windows review of #676, 2026-11-28, probes F1/F2): claims count from the turn
// start (turnWindows), so a sentence written BEFORE an answer is judged after it. Two forms are decided by the answer,
// not by the sentence alone: BOUND - "until you answer/decide" - is over once the answer is in; OFFER - "if you say
// yes, I will ..." - stands only if the answer agrees. English only (core default; a declining answer in another
// language keeps the offer, the safe side).
const ANSWER_BOUND = /\b(?:until|till|before)\s+(?:you\s+(?:answer|decide|reply|respond|confirm|choose|say|tell\s+me)|(?:i\s+(?:have|get|hear)\s+)?your\s+(?:answer|decision|reply|word|go|ok(?:ay)?))\b/i;
const ANSWER_OFFER = /\b(?:if|once|when|should)\s+you\s+(?:say\s+(?:yes|so|ok(?:ay)?)|agree|confirm|approve|accept|want(?:\s+(?:it|that|this))?|ok(?:ay)?)\b/i;
const DECLINE = /^\s*(?:no|nope|not\b|don'?t|do\s+not|never|skip|leave\s+it|no\s+need|nothing)\b/i;

/** Events with the claims an answer settled taken out of the texts written before it (BOUND always, OFFER when every
 * part of the nearest following answer declines). Indices stay as they are - the windows of turnWindows still apply.
 * Text events are `{text}` or `{kind:'text', text}`; an answer event carries `answer` (answerText). */
function settleByAnswer(events) {
  let next = null; // the nearest answer after the current index
  const out = events.slice();
  for (let i = out.length - 1; i >= 0; i--) {
    const e = out[i] || {};
    if (e.turnEnd || (e.boundary && !e.byAnswer)) next = null;
    if (e.byAnswer) { next = String(e.answer || ''); continue; }
    if (next === null || !e.text || (e.kind && e.kind !== 'text')) continue;
    const parts = next.split(/\n+/).filter((s) => s.trim());
    const declined = parts.length > 0 && parts.every((s) => DECLINE.test(s));
    const kept = e.text.split(/(?<=[.!?])\s+|\n+/)
      .filter((s) => !ANSWER_BOUND.test(s) && !(declined && ANSWER_OFFER.test(s)));
    out[i] = Object.assign({}, e, { text: kept.join(' ') });
  }
  return out;
}

/**
 * True for the record the harness writes once a turn has really ended - after every Stop hook let it
 * through (`system/turn_duration`). A blocked stop writes none, so a re-issued reply stays in its turn.
 * WHY (measured 2026-11-02 on the macOS instance): every later operator word arrived mid-turn
 * (queued_command) or as a question-tool answer, neither of which counts as a prompt; a first-turn gate
 * kept judging the whole session as its first reply.
 * HARNESS CONTRACT the Stop gates depend on (turnWindows): the record is written AFTER the Stop hooks of the turn
 * ran, never before them. Measured 2026-11-26 on the Windows instance: 3358 of 3380 records follow a
 * `stop_hook_summary` directly. A harness that wrote it before the hooks would make every gate see an ended turn
 * and pass without a sound; a fixture in `scripts/test-commitment-carrier-gate.sh` names that case.
 */
function isTurnEnd(d) {
  return Boolean(d && d.type === 'system' && d.subtype === 'turn_duration');
}

/** The folder Claude Code keeps a project's transcripts in: the project path with EVERY non-alphanumeric character
 * turned into '-' (measured on Windows 2026-08-03, memory-sync.cjs; again 2026-11-11, a path with a space). The one
 * shared form - freshness-gate, memory-sync and root-cause-gate still carry their own copy of this rule. The base is
 * CLAUDE_CONFIG_DIR when set, as the harness writes it there (2026-12-08, Windows review of #881: session-areas.cjs had
 * its own copy that honoured it, this one did not). */
function projectTranscriptDir(root) {
  const os = require('os'), path = require('path');
  return path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'projects',
    path.resolve(String(root)).replace(/[^A-Za-z0-9]/g, '-'));
}

/** A transcript of a headless model call (`claude -p`, the prompt classifier) is no session: its records carry
 * `entrypoint: "sdk-cli"`, and the FIRST entrypoint value decides (a quoted field later in a session does not). The
 * first record of such a call is its whole prompt, so the field can stand far in: 256 KB are read (measured
 * 2026-11-02, root-cause-gate.cjs `--review`, which still carries its own copy of this rule; Python:
 * scripts/transcript_kind.py `is_headless`). */
function isHeadlessTranscript(file) {
  const fs = require('fs');
  try {
    const fd = fs.openSync(file, 'r'); const buf = Buffer.alloc(256 * 1024);
    const len = fs.readSync(fd, buf, 0, buf.length, 0); fs.closeSync(fd);
    const m = /"entrypoint"\s*:\s*"([^"]+)"/.exec(buf.toString('utf8', 0, len));
    return !!m && m[1] === 'sdk-cli';
  } catch (e) { return false; }
}

/** The lines of a transcript, read once per process while the file stays the same. A check asks several questions of one
 *  transcript, and each question read it whole: autonomous-idle-gate seven times, 7.8 s on a session of 406 MB, with the
 *  dispatcher's limit at 10 s (2026-12-23, macOS instance). Read in parts, because one string ends at 512 MB. Throws where
 *  the file cannot be read, as readFileSync did. The array is shared: a caller does not change it. */
let held = null;
function transcriptLines(file) {
  const fs = require('fs');
  const st = fs.statSync(file); const key = `${file}|${st.size}|${st.mtimeMs}`;
  if (held && held.key === key) return held.lines;
  const buf = fs.readFileSync(file); const lines = [];
  for (let at = 0; at < buf.length;) {
    let end = Math.min(at + PART, buf.length);
    if (end < buf.length) { const nl = buf.lastIndexOf(10, end - 1); end = nl >= at ? nl + 1 : (buf.indexOf(10, end) + 1 || buf.length); }
    for (const l of buf.toString('utf8', at, end).split('\n')) lines.push(l);
    if (end < buf.length) lines.pop();   // the part ends with its newline: the empty rest is the next part's first line
    at = end;
  }
  if (!lines.length) lines.push('');
  held = { key, lines };
  return lines;
}
const PART = Number(process.env.TRANSCRIPT_PART_BYTES) || 64 * 1024 * 1024;   // the variable is for the fixture

module.exports = { transcriptLines, isHeadlessTranscript, projectTranscriptDir, isTurnEnd, isNotification, isSkillExpansion, isTypedSkill, typedCommand, isPeerMessage, isScheduledPrompt, isAgentOrigin, isTranscriptRecord, queuedHumanPrompt, operatorPrompt, operatorWords, questionAnswers, turnWindows, answerText, settleByAnswer, FRAMES, LOCAL };
