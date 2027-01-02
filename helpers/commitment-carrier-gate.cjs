#!/usr/bin/env node
/**
 * Stop check: a promise about future conduct ("from now on I …", or the instance's own phrasing) in this turn's reply
 * needs a MECHANISM written in the same turn — or the turn does not end.
 *
 * Why (operator, 2026-10-26): "a rule in the protocol is no binding mechanic, we have known that for
 * months … a rule entered in the feedback amounts to an empty promise in the long run". Measured the
 * same day with scripts/commitments.py over 14 days of one brain: 17 promises, 2 carried by a
 * mechanism, 13 only by rule text / memory / feedback. commitments.py is a report at session close;
 * by then the turn that made the promise is long over. This check sits at the turn end.
 *
 * Carried = an Edit/Write/MultiEdit in THIS turn to a mechanism path (helpers/*.cjs|js|sh,
 * scripts/*.py|sh|js, hooks/, .claude/settings*.json, .claude/rules/*.json, mechanism-rules.json,
 * .github/workflows/) sharing at least two load-bearing words with the promise (the file name counts).
 * A write to rule text, memory or a feedback file does NOT carry — that is the class this check exists for.
 *
 * Phrasing: English built in; other languages from .claude/rules/commitments.json (the same instance
 * file scripts/commitments.py reads: patterns, first_person, stopwords). Quoted text is a mention, not
 * a promise. Only first-person sentences count.
 * Way out: build the mechanism in this turn, or take the promise back (say what is NOT guaranteed).
 * Wired in .claude/rules/stop-checks.json with "onReissue": "run", so a re-issue that repeats the
 * promise without a mechanism blocks again.
 *
 * Frequency design: no cooldown on purpose. The trigger is not an ordinary turn but a first-person
 * promise about future conduct in THIS turn's reply; a turn without one never meets the check, and
 * the operator's next message opens a new window. It blocks again on a re-issue only while the
 * promise still stands uncarried - one mechanism write or one retraction ends it. A quiet period
 * would let exactly the case it exists for through: the second empty promise of the same hour.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { isNotification, isAgentOrigin, isTranscriptRecord, questionAnswers, isTurnEnd, turnWindows, answerText, settleByAnswer } = require('./turn-kind.cjs');
const { declare, ownEcho } = require('./stop-echo.cjs');
const { replyReading, seenAll } = require('./reply-record.cjs');

const HOOK_ECHO = /^Stop hook feedback:/;
const TAIL_BYTES = 4 * 1024 * 1024;
const BUILTIN = [/\bfrom now on\b/i, /\bgoing forward\b/i, /\bin future,? i(?:'ll| will)\b/i,
  /\bi(?:'ll| will) always\b/i, /\bfrom here on\b/i, /\bhenceforth\b/i];
const FIRST = [/\b(i|we)\b/i, /\bi'(ll|m)\b/i];
const RETRACT = [/\bi take (that|it|this|the promise|the statement) back\b/i, /\bis not guaranteed\b/i, /\bi withdraw (that|it|the promise)\b/i];
// A promise bounded by THIS session or run ("for the rest of this session", "in this run") is no promise about the
// future: it ends with the session, so no mechanism that outlives it is owed (Working Rule #10 is about "from now on").
// Measured 2026-12-05 on the macOS instance: a test-run sentence "I no longer report such attempts one by one" (valid
// until the run ended) was held as a lasting promise; it took a retraction formula to pass. An instance adds its
// language in commitments.json session_scope_patterns.
const SESSION_SCOPE = [/\b(?:this|the current) (?:session|run|test run)\b/i, /\buntil (?:the )?(?:end of (?:the |this )?)?(?:session|run) (?:ends|is over|closes)?/i, /\bfor the rest of (?:this|the) (?:session|run)\b/i];
const STOP = new Set(['which', 'every', 'their', 'there', 'these', 'those', 'about', 'after', 'before', 'where',
  'would', 'should', 'could', 'other', 'being', 'doing', 'start', 'starts', 'always', 'future', 'going', 'forward']);
const MECH = /\/helpers\/[^/]+\.(?:c?js|mjs|sh)$|\/scripts\/[^/]+\.(?:py|sh|c?js|mjs|ps1)$|\/hooks\/|\/\.claude\/(?:settings(?:\.local)?\.json|rules\/[^/]+\.json)$|mechanism-rules\.json$|\/\.github\/workflows\//i;

// A mechanism path: the built-in MECH, or one the instance names in commitments.json `mechanism_paths` (regexes) -
// a project folder in the operator's language ("skripte") was never one (Windows instance, 2026-12-03).
function isMech(file, inst) {
  if (MECH.test(file)) return true;
  for (const p of (inst && inst.mechanism_paths) || []) { try { if (new RegExp(p, 'i').test(file)) return true; } catch (e) { /* skip */ } }  // CHECK-OK: a broken instance regex adds no mechanism path; the built-in MECH still decides (strict side)
  return false;
}

// The files a shell command WRITES: a redirection (`>`, `>>`), `tee`, `sed -i`, the target of `cp`/`mv`/`install`
// (Windows instance 2026-12-03: a mechanism written by a shell script counted as no write, three stops in a row).
// A read (`cat x`, `grep`) names no write; a path inside quotes after `-m`/`--body` is text, not a target.
// The body of a heredoc that `cat`/`tee` writes to a file is that file's text, not a command: a probe script whose text
// held `echo … >> <memory path>` counted as a write into memory (2026-12-26, macOS instance: one closing message held
// six times, no reply could clear it). A body stays in when anything else takes it, or when the command runs that file:
// in a shell, by its own path or through eval (Windows review of #1306; CRLF line ends are read too). Known limit: a path
// behind another word (`env A=1 /tmp/p.sh`, `timeout 5 /tmp/p.sh`, `if /tmp/p.sh; then`, `powershell -File p.ps1`).
function withoutTextBodies(cmd) {
  return cmd.replace(/(^|\n)([^\n]*?)(<<-?\s*(['"]?)(\w+)\4([^\n]*))\n[\s\S]*?\n[ \t]*\5(?=\r?\n|$)/g, (all, lead, before, _op, _q, _tag, after, at) => {
    if (!/(?:^|[|;&(])\s*(?:cat|tee)(?:\s+[^<|;&]*)?$/.test(before) || after.includes('|')) return all;
    const file = (/(?:>>?|\btee(?:\s+-a)?)\s*["']?([^\s"'<>;|&]+)["']?\s*$/.exec(before) || /^\s*>>?\s*["']?([^\s"'<>;|&]+)/.exec(after) || [])[1];
    const rest = after + cmd.slice(at + all.length);
    const name = file && path.posix.basename(file).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    if (!name || new RegExp(`(?:\\b(?:ba|z|da|k)?sh\\b|\\bsource\\b|(?:^|[\\s;&|])\\.\\s|\\bchmod\\b|\\beval\\b)[^\\n;&|]*${name}|(?:^|[\\n;&|(])\\s*["']?[^\\s"';&|()<>]*${name}(?![\\w.-])`).test(rest)) return all;
    return `${lead}${before}${after}`;
  });
}

function shellWrites(cmd) {
  const out = [];
  const c = withoutTextBodies(String(cmd || ''));
  const unq = c.replace(/"(?:[^"\\]|\\.)*"|'[^']*'/g, ' ');   // a ">" inside a quoted message is text
  for (const m of unq.matchAll(/(?:^|[^<>&0-9])>>?\s*([^\s"';|&<>()]+)/g)) out.push(m[1]);
  for (const m of c.matchAll(/\btee\s+(?:-a\s+)?"?([^\s"';|&<>()]+)/g)) out.push(m[1]);
  for (const m of c.matchAll(/\bsed\s+(?:-[a-zA-Z]*i[a-zA-Z]*|--in-place)(?:\s+''|\s+"")?\s+(?:-e\s+)?(?:'[^']*'|"[^"]*"|\S+)\s+"?([^\s"';|&<>()]+)/g)) out.push(m[1]);
  for (const m of c.matchAll(/\b(?:cp|mv|install)\s+(?:-\S+\s+)*(?:"[^"]+"|\S+)\s+"?([^\s"';|&<>()]+)/g)) out.push(m[1]);
  return out.filter((f) => f && f !== '/dev/null' && !/^&?\d$/.test(f));
}

function allow() { hookExit(0); }

function readTail(file) {
  const size = fs.statSync(file).size;
  const start = Math.max(0, size - TAIL_BYTES);
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    const lines = buf.toString('utf8').split('\n');
    if (start > 0) lines.shift();
    return lines;
  } finally { fs.closeSync(fd); }
}

const fold = (s) => s.toLowerCase().replace(/\u00e4/g, 'ae').replace(/\u00f6/g, 'oe').replace(/\u00fc/g, 'ue').replace(/\u00df/g, 'ss');
function words(text, stop) {
  return new Set((fold(text).match(/[a-z]{5,}/g) || []).filter((w) => !stop.has(w)));
}

/** Lines of `neu` that `old` did not have: an Edit repeats its context, and an old "never" in it is no new rule. */
function addedLines(old, neu) {
  const had = new Set(String(old || '').split('\n').map((l) => l.trim()));
  return String(neu || '').split('\n').filter((l) => !had.has(l.trim())).join('\n');
}

/** This turn: [{kind:'text', text}] and [{kind:'write', file, text, added}] since the last operator message. */
function turnEvents(transcriptPath, input = {}) {
  const events = [];
  // only THIS gate's own hold drops the held draft: another check's hold may be answered by a fragment, and the
  // operator has read the held draft (Windows review of #871, probes P1/P2/P4)
  const own = ownEcho(input, /EMPTY PROMISE/);
  const questionAnswered = questionAnswers();   // the operator's question-tool answer ends the window too
  for (const line of readTail(transcriptPath)) {
    if (!line.trim()) continue;
    let d;
    try { d = JSON.parse(line); } catch (e) { continue; }
    if (isTurnEnd(d)) { events.push({ turnEnd: true }); continue; }
    const msg = d.message;
    if (!msg || !isTranscriptRecord(d)) continue;
    if (questionAnswered(d)) { events.push({ boundary: true, byAnswer: true, answer: answerText(d) }); continue; }
    if (msg.role === 'user' && typeof msg.content === 'string') {
      if (HOOK_ECHO.test(msg.content)) { if (own.test(msg.content)) events.push({ held: true }); continue; }
      if (!isNotification(msg.content) && !isAgentOrigin(d)) events.push({ boundary: true });
      continue;
    }
    if (msg.role !== 'assistant' || !Array.isArray(msg.content)) continue;
    for (const b of msg.content) {
      if (b.type === 'text' && b.text) events.push({ kind: 'text', text: b.text });
      if (b.type !== 'tool_use' || !b.input) continue;
      if ((b.name === 'Bash' || b.name === 'PowerShell') && b.input.command) {
        for (const f of shellWrites(b.input.command)) {
          events.push({ kind: 'write', file: '/' + String(f).replace(/\\/g, '/').replace(/^\/+/, ''), text: b.input.command, added: b.input.command, shell: String(f) });
        }
        continue;
      }
      const file = String(b.input.file_path || '').replace(/\\/g, '/');
      if (!file) continue;
      let text = '', added = '';
      if (b.name === 'Edit') { text = b.input.new_string || ''; added = addedLines(b.input.old_string, b.input.new_string); }
      else if (b.name === 'Write') { text = b.input.content || ''; added = text; }
      else if (b.name === 'MultiEdit') {
        text = (b.input.edits || []).map((e) => e.new_string || '').join(' ');
        added = (b.input.edits || []).map((e) => addedLines(e.old_string, e.new_string)).join('\n');
      } else continue;
      events.push({ kind: 'write', file, text, added });
    }
  }
  // promises and the writes that carry them both from the start of the turn (turnWindows); no turn start in the
  // tail = from the newest operator word, as the other gates fall back (Windows review 2026-11-26, probe P6)
  const { words, start } = turnWindows(events);
  const from = start < 0 ? words : start;
  // an offer the answer declined ("if you say yes, I will ..." + "no") or a promise "until you answer" is settled by
  // the answer and not judged again (turn-kind.cjs settleByAnswer, Windows review of #676 probe F2)
  const turn = settleByAnswer(events).filter((e, i) => i > from && (e.kind === 'text' || e.kind === 'write' || e.held));
  // A reply a Stop check held is replaced by the re-issue the hold demands ("the whole closing message"): its text is
  // no longer the reply, so only text after the last hold is judged; the turn's writes still carry. Measured 2026-12-07
  // on the macOS instance: three holds quoted a promise that stood only in the earlier held draft of the same turn,
  // each passed by adding a retraction sentence to a reply that no longer made the promise.
  const lastHold = turn.map((e) => !!e.held).lastIndexOf(true);
  return turn.filter((e, i) => !e.held && (e.kind === 'write' || i > lastHold));
}

function loadInstance(cwd) {
  try {
    return JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'commitments.json'), 'utf8'));
  } catch (e) { return {}; }
}

/** The promises in `text` that no mechanism write of the turn carries. Exported for the fixture. */
function looseCommitments(events, inst) {
  const patterns = BUILTIN.concat((inst.patterns || []).map((p) => new RegExp(p, 'i')));
  const first = FIRST.concat((inst.first_person || []).map((p) => new RegExp(p, 'i')));
  const stop = new Set([...STOP, ...(inst.stopwords || []).map((s) => s.toLowerCase())]);
  const mech = events.filter((e) => e.kind === 'write' && isMech(e.file, inst))
    .map((e) => words(e.text + ' ' + path.basename(e.file).replace(/[^A-Za-z]+/g, ' '), stop));
  // The mechanism files' names without extension ("open-items-gate"), long enough not to match by chance.
  const stems = events.filter((e) => e.kind === 'write' && isMech(e.file, inst))
    .map((e) => path.basename(e.file).replace(/\.[^.]+$/, '').toLowerCase()).filter((s) => s.length >= 8);
  // A later text of the same turn that takes the promise back clears what came before it — the
  // way out the block message names. Measured 2026-10-28: the retraction was written, and the gate
  // read the earlier sentence again on every stop, a loop.
  const retract = RETRACT.concat((inst.retract_patterns || []).map((p) => new RegExp(p, 'iu')));
  const scoped = SESSION_SCOPE.concat((inst.session_scope_patterns || []).map((p) => new RegExp(p, 'iu')));
  let out = [];
  for (const e of events.filter((x) => x.kind === 'text')) {
    if (retract.some((p) => p.test(e.text))) { out = []; continue; }
    for (const sent of e.text.split(/(?<=[.!?])\s+|\n+/)) {
      const bare = sent.replace(/„[^“”"]*[“”"]|"[^"]*"|`[^`]*`|'[^']{3,}'/g, ' ');
      if (!patterns.some((p) => p.test(bare)) || !first.some((p) => p.test(bare))) continue;
      if (scoped.some((p) => p.test(bare))) continue;   // bounded by this session: no future promise
      const need = words(sent, stop);
      // A sentence that NAMES the mechanism file written this turn is carried by it, whatever language the prose is in
      // (measured 2026-11-06 on the macOS instance: a sentence in the operator's language naming "open-items-Gate" was held
      // three times although helpers/open-items-gate.cjs was edited in the same turn - prose in another language and
      // English code share no word of five letters).
      const lower = sent.toLowerCase();
      const named = stems.some((s) => lower.includes(s));
      const carried = named || (need.size && mech.some((w) => [...need].filter((x) => w.has(x)).length >= Math.min(2, need.size)));
      if (!carried) out.push(sent.trim().slice(0, 160));
    }
  }
  return out;
}

// The write IS the promise (operator, 2026-10-28: "a note … is not enough, we need mechanically binding ways of
// working"; measured the same day: a rule went straight into memory, the reply carried no future word, this check
// stayed silent). A write to a prose file whose ADDED lines carry rule words, in a turn that writes no mechanism,
// is a promise without a carrier — unless the text names an existing mechanism file as its carrier.
// Replay of the instance alpha over one brain's history (393 transcripts): 568 such writes in 207 sessions.
const PROSE = [/\/\.claude\/projects\/[^/]+\/memory\/[^/]+\.md$/i, /\/\.claude\/rules\/[^/]+\.md$/i, /\/CLAUDE\.md$/, /\/AGENTS\.md$/];
const PROSE_EXEMPT = [/\/memory\/MEMORY\.md$/i, /\/docs\/memory-snapshot\//i, /\/SKILL\.md$/i];
const RULE_WORDS = [/\bnever\b/i, /\balways\b/i, /\bmust\b/i, /\bbefore every\b/i, /\bfrom now on\b/i];
const CARRIER_WORDS = ['Carrier', 'carried by'];

function carrierNamed(text, root, inst) {
  const label = CARRIER_WORDS.concat(inst.carrier_words || []).join('|');
  const line = new RegExp(`(?:${label})\\s*:?\\s*\`?([^\`\\s,;)]+)`, 'giu');
  let m;
  while ((m = line.exec(text))) {
    const p = m[1].replace(/^~(?=\/)/, require('os').homedir());
    const abs = path.isAbsolute(p) ? p : path.join(root, p);
    if (fs.existsSync(abs) && isMech('/' + abs.replace(/\\/g, '/'), inst)) return true;
  }
  return false;
}

/** The content of a file a shell command wrote (`~` and Git Bash `/c/` paths resolved), or null if unreadable. */
function shellFile(raw, root) {
  const f = raw.replace(/\\/g, '/').replace(/^(?:~|\$HOME|\$\{HOME\})(?=\/)/,require('os').homedir());
  const native = process.platform === 'win32' ? f.replace(/^\/([a-zA-Z])\//, '$1:/') : f;
  try { return fs.readFileSync(path.resolve(root, native), 'utf8'); } catch (e) { return null; }   // CHECK-OK: unreadable = the caller keeps the hit (strict side)
}

/** Does `line` hold a rule word that `command` wrote there: the word with 12 characters after it, or before it (a
 *  replacement may start or end right at the word). A side shorter than that is no evidence, unless it is the line. */
function broughtBy(line, p, command) {
  const l = line.trim();
  for (const m of l.matchAll(new RegExp(p.source, 'giu'))) {
    const end = m.index + m[0].length;
    const sides = [l.length - end >= 12 && l.slice(m.index, end + 12), m.index >= 12 && l.slice(m.index - 12, end)].filter(Boolean);
    if ((sides.length ? sides : [l]).some((x) => command.includes(x))) return true;
  }
  return false;
}

/** Prose writes of the turn that carry a rule and no mechanism: ["<file>: <line>"]. Exported for the fixture. */
function proseRules(events, inst, root) {
  const rx = (l) => (l || []).map((p) => new RegExp(p, 'iu'));
  const prose = PROSE.concat(rx(inst.prose_paths));
  const exempt = PROSE_EXEMPT.concat(rx(inst.exempt_paths));
  const ruleWords = RULE_WORDS.concat(rx(inst.rule_words));
  const writes = events.filter((e) => e.kind === 'write');
  const isProse = (f) => prose.some((p) => p.test(f));
  if (writes.some((e) => isMech(e.file, inst) && !isProse(e.file))) return [];
  const out = [];
  for (const w of writes) {
    if (!isProse(w.file) || exempt.some((p) => p.test(w.file))) continue;
    const added = w.added === undefined ? w.text : w.added;
    const word = ruleWords.find((p) => p.test(added));
    if (!word || carrierNamed(added, root, inst)) continue;
    // A shell command is no file content: its search pattern, its commit trailer and the text it removes stand in it
    // too (measured 2026-12-26 on a Windows instance: a `sed -i` that REMOVED a rule from memory was held three times,
    // no reply could clear it). The rule counts when a line of the written file carries it and the command brought it.
    if (w.shell) {
      const body = shellFile(w.shell, root);
      if (body !== null) {
        const hit = body.split('\n').find((l) => ruleWords.some((p) => broughtBy(l, p, w.text)));
        if (hit) out.push(path.basename(w.file) + ': ' + hit.trim().slice(0, 120));
        continue;
      }
    }
    const line = added.split('\n').find((l) => word.test(l)) || '';
    // A line the turn wrote and then reworded is no rule any more: it counts only while the file still holds it (the
    // second read stop-verifier does; measured 2026-11-06 on the macOS instance in the instance's prose-carrier alpha,
    // the same per-write reading held a reply for a state word already rewritten). An unreadable file keeps the hit.
    let now = null;
    try { now = fs.readFileSync(w.file, 'utf8'); } catch (e) { now = null; }
    if (now !== null && line.trim() && !now.includes(line.trim())) continue;
    out.push(path.basename(w.file) + ': ' + line.trim().slice(0, 120));
  }
  return out;
}

module.exports = { looseCommitments, proseRules, MECH, shellWrites, isMech };

if (require.main === module) {
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    let input = {};
    try { input = JSON.parse(data); } catch (e) { return allow(); }
    if (!input.transcript_path) return allow();
    let loose = [], prose = [];
    try {
      const root = input.cwd || process.cwd();
      const events = turnEvents(input.transcript_path, input), inst = loadInstance(root);
      loose = looseCommitments(events, inst);
      prose = proseRules(events, inst, root);
      // The reply classifier's `future_promise` of THIS reply decides a word hit inside it (helpers/reply-record.cjs,
      // AA-17): a quote, a negation or a promise bound to this session is no lasting promise. Prose writes stay structural.
      const reply = input.last_assistant_message;
      if (loose.length && seenAll(reply, loose)) {
        const r = replyReading(root, input.session_id || path.basename(input.transcript_path, '.jsonl'), reply, 'future_promise');
        if (r && !r.future_promise) loose = [];
      }
    } catch (e) { return allow(); }   // unreadable transcript never blocks
    if (!loose.length && !prose.length) return allow();
    console.log(JSON.stringify(declare({
      decision: 'block',
      reason: 'EMPTY PROMISE: conduct promised without a mechanism written this turn:\n' +
        loose.slice(0, 5).map((s) => '  - ' + s).join('\n') + (loose.length ? '\n' : '') +
        prose.slice(0, 5).map((s) => '  - rule written into prose: ' + s).join('\n') + (prose.length ? '\n' : '') +
        'Build the carrier now (a tool or default that does it, a writer, a record with a named reader, a CI step; a gate only where none of these can) — a rule text, memory or ' +
        'feedback entry does not carry it; a written rule may name an existing mechanism file ("Carrier: <path>") — ' +
        'or take the promise back and say what is not guaranteed, in a sentence this gate reads as a retraction, e.g. ' +
        '"I take that back - it is not guaranteed." (an instance adds its language in commitments.json retract_patterns).',
    }, input)));
    hookExit(0);
  });
  process.stdin.resume();
}
