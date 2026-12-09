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

function operatorWords(text) {
  return String(text || '').replace(PASTED, '\n').replace(HOOK_PASTE, '\n');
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
 * True for the record the harness writes once a turn has really ended - after every Stop hook let it
 * through (`system/turn_duration`). A blocked stop writes none, so a re-issued reply stays in its turn.
 * WHY (measured 2026-11-02 on the macOS instance): every later operator word arrived mid-turn
 * (queued_command) or as a question-tool answer, neither of which counts as a prompt; a first-turn gate
 * kept judging the whole session as its first reply.
 */
function isTurnEnd(d) {
  return Boolean(d && d.type === 'system' && d.subtype === 'turn_duration');
}

/** The folder Claude Code keeps a project's transcripts in: the project path with EVERY non-alphanumeric character
 * turned into '-' (measured on Windows 2026-08-03, memory-sync.cjs; again 2026-11-11, a path with a space). The one
 * shared form - freshness-gate, memory-sync and root-cause-gate still carry their own copy of this rule. */
function projectTranscriptDir(root) {
  const os = require('os'), path = require('path');
  return path.join(os.homedir(), '.claude', 'projects', path.resolve(root).replace(/[^A-Za-z0-9]/g, '-'));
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

/**
 * Where a gate's read of the transcript tail has to START so that it holds the running turn's opener - the last
 * prompt the operator typed - and never less than `minBytes` from the end.
 *
 * WHY (weak-checks audit 2026-11-29, measured on copies): the Stop gates and conditional-order-gate read a fixed
 * 4 MB tail ("a turn fits in this by orders of magnitude"). One tool result of 5 MB in the turn (a log, screenshots)
 * pushed the operator's "then run the coherence scan" out of the window; conditional-order-gate found no operator
 * message in the turn and let the Workflow through. The fixed window stays the floor (every gate keeps what it read
 * before, cooldowns and earlier replies included); it grows backwards, doubling, until the opener is inside, up to
 * `maxBytes` (default 256 MB; `TURN_WINDOW_MAX_BYTES`). Returns the byte offset; `turnStart.capped` says whether
 * the cap was hit without finding the opener. A drop-in for `Math.max(0, size - TAIL_BYTES)`.
 */
const OPENER_HINT = /"role":\s*"user"|queued_command/;
function hasOpener(text) {
  const lines = text.split('\n');
  for (let i = lines.length - 1; i >= 0; i--) {
    const l = lines[i];
    if (!l || !OPENER_HINT.test(l)) continue;
    let d;
    try { d = JSON.parse(l); } catch (e) { continue; }
    const t = operatorPrompt(d);
    if (t !== null && !isNotification(t) && !isSkillExpansion(d)) return true;
  }
  return false;
}
/**
 * ONE scan per turn end (Windows content review: ~20 Stop checks start in parallel, each repeated the doubling scan).
 * The stop dispatcher scans once and hands the result to its checks in TURN_START_HINT (`shareTurnStart`); a check's
 * turnStart takes it when it names the same file and a size not larger than the file's now. The transcript only
 * grows, so the opener found then is still after that start; the gate's own floor is never narrowed by a hint.
 * Anything else (another file, a longer size = a replaced file, an unreadable hint) falls back to the scan.
 */
const HINT_ENV = 'TURN_START_HINT';
function hinted(file, size, minBytes) {
  const raw = process.env[HINT_ENV];
  if (!raw) return null;
  let h;
  try { h = JSON.parse(raw); } catch (e) { return null; }
  const path = require('path');
  if (!h || typeof h.file !== 'string' || path.resolve(h.file) !== path.resolve(file)) return null;
  if (!Number.isInteger(h.start) || !Number.isInteger(h.size) || h.start < 0 || h.size > size) return null;
  return { start: Math.min(h.start, Math.max(0, size - minBytes)), capped: h.capped === true };
}
function shareTurnStart(file, size, start) {
  process.env[HINT_ENV] = JSON.stringify({ file: require('path').resolve(file), size, start, capped: turnStart.capped === true });
}
function turnStart(file, size, minBytes) {
  const fs = require('fs');
  const h = hinted(file, size, minBytes);
  if (h) { turnStart.capped = h.capped; return h.start; }
  const envMax = Number(process.env.TURN_WINDOW_MAX_BYTES);
  const maxBytes = Number.isFinite(envMax) && envMax > 0 ? envMax : 256 * 1024 * 1024;
  let len = Math.min(size, minBytes);
  turnStart.capped = false;
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    for (;;) {
      const start = size - len;
      if (start <= 0) return 0;
      const buf = Buffer.alloc(len);
      fs.readSync(fd, buf, 0, len, start);
      const text = buf.toString('utf8');
      if (hasOpener(text.slice(text.indexOf('\n') + 1))) return start;
      if (len >= maxBytes) { turnStart.capped = true; return start; }
      len = Math.min(size, maxBytes, len * 2);
    }
  } catch (e) {
    return Math.max(0, size - minBytes);
  } finally {
    if (fd !== undefined) { try { fs.closeSync(fd); } catch (e) { /* closed */ } }
  }
}

module.exports = { turnStart, shareTurnStart, isHeadlessTranscript, projectTranscriptDir, isTurnEnd, isNotification, isSkillExpansion, isPeerMessage, isScheduledPrompt, isAgentOrigin, isTranscriptRecord, queuedHumanPrompt, operatorPrompt, operatorWords, questionAnswers, FRAMES, LOCAL };
