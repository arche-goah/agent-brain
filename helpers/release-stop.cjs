/**
 * The operator's stop on a release ("do not cut yet", "before the cut we want his feedback") and the calls it holds.
 * Read by conditional-order-gate.cjs.
 *
 * Why (2026-12-27, macOS instance): a tag went out against such a stop. The gate read the last message only, so any other
 * word of the operator ended the stop, and it took any reason of the agent's own (CONDITION-NONE).
 *
 * CONDITION-NONE does not lift this hold. What ends a stop is never read from words here: four reviews of #1326 found
 * everyday sentences that a list of orders took for a go ("Once he has answered, cut the release", "Morgen" to "cut
 * now?"). A wrong go lets a tag out, a wrong stop costs one line. So a stop stands until the call carries CONDITION-MET:
 * the event that met it, or the operator's newer order in his own words - and a quote is looked up in what he wrote after
 * the stop (quoteCheck). The quoted sentence has to name the release, or answer a question that does: "ok" and "go on"
 * are his words too (Windows review of #1326).
 *   - a stop is a whole form with the cut word in it; a question is none; the newest one counts;
 *   - an answer in the question tool is read with what was asked: "Cut the release now?" - "No, not yet", "Shall I hold
 *     the release?" - "Yes" and "Yes, after his feedback" are stops;
 *   - a call counts by its parsed words, a variable by its assignment in the same command. Not seen: a loop variable, a
 *     value from a file, a PowerShell variable, a script that holds the push, the merge of a release PR or a pin.
 * The whole transcript is read, not its tail: a stop from hours ago is the one an unattended run forgets.
 * Other languages: `cut_words`, `stop_patterns`, `ask_wait_words` (a question for waiting) and `answer_wait_words` (a yes
 * with a condition) in .claude/rules/condition-patterns.json; an answer is matched as `cut: <answer>`, where the question
 * names a cut word.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { isNotification, isTranscriptRecord, queuedHumanPrompt, operatorPrompt, operatorWords, questionAnswers } = require('./turn-kind.cjs');
const { invocations, expandVars } = require('./published-text.cjs');
const { answerTexts } = require('./intent-classifier.cjs');

const CUT = '(?:cut(?:ting)?|tag(?:ging|s)?|releas(?:es?|ing))\\b(?!\\s+notes?\\b)';
// what a cut verb acts on; "release the GPU memory", "tag the photo", "cut the clip" are other work
const OBJECT = '(?:(?:it|them|both|all|v?\\d\\S*)\\b|(?:(?:the|a|an|this|that|any|our|your|new|next)\\s+){0,2}(?:[\\w-]+\\s+)?(?:cut|release|tag|beta|version|suite|core|train|patch|pin)s?\\b)';
const END = '(?=\\s*(?:$|[.,;:!?)]))';
const WHEN = '(?:yet|now|today|tonight|tomorrow|again|any(?:more|thing)|until|before|without|unless|for\\s+now|this\\s+week)\\b';
const ACT = `${CUT}(?:\\s+(?:${OBJECT}|(?:this|that)(?:${END}|\\s+${WHEN})|${WHEN})|${END})`;
const NOT = "(?:(?:do|is|must|should)n['’]?t|can['’]?t|won['’]?t|(?:do|can|will|must|should)\\s+not|cannot|not|never|no|nothing)";
const LINK = '(?:(?:a|the|any|this|that|new|more|further|want\\s+to|to|be|have|ready\\s+to|going\\s+to|we|you|push|create|make|do|set|start|publish)\\s+){0,4}';
const BUILTIN = {
  // in a question "tag" counts only beside a version or a release: it is the German word for day
  cut_words: ['\\bcut(?:ting)?\\b', '\\breleas(?:es?|ing)\\b(?!\\s+notes?\\b)', '\\btagging\\b', '\\btags?\\s+(?:and\\b|v?\\d)', '\\b(?:push|set|create|the|a)\\s+tags?\\b'],
  stop_patterns: [
    `\\b${NOT}\\s+${LINK}${ACT}`,
    `\\b${NOT}\\s+publish(?:ing)?\\b(?:\\s+(?:${OBJECT}|${WHEN})|${END})`,
    `\\bnot\\s+now\\s+with\\s+(?:the\\s+)?${CUT}`,
    `\\bleave\\s+(?:the\\s+)?${CUT}\\s+(?:for|until|till)\\b`,
    `\\b(?:hold(?:\\s+off)?|stop|pause|postpone|cancel|delay|wait\\s+(?:with|for))\\s+(?:(?:on|with|the|a|any|this|that|next|new)\\s+){0,3}(?:${ACT}|(?:beta|version)\\b)`,
    `\\b${CUT}[^\\n]{0,60}\\b(?:not\\s+yet|waits?\\b|(?:only\\s+)?(?:once|after|when|until)\\b|only\\s+with\\b)`,
    `\\b(?:before|until)\\s+(?:(?:the|any|you|we)\\s+)?(?:(?:next|new)\\s+)?${CUT}(?!\\s+of\\b)`,
    '\\bno\\s+(?:more\\s+|new\\s+|next\\s+)?(?:beta|version)s?\\s+(?:yet|today|for\\s+now|until|before|without)\\b',
    '^cut:\\s+(?:no|nope|not|never|later|wait|hold|stop|don[\'’]?t)\\b',
  ],
  // `until the next release` names a time, it asks for no waiting - unless a release is what waits (Windows review of #1336)
  ask_wait_words: ['\\b(?:hold|wait|stop|skip|cancel|postpone|delay|pause|later|not\\s+(?:yet|now))\\b', `\\buntil\\b(?!\\s+(?:(?:the|a|our|your)\\s+)?(?:(?:next|new|coming)\\s+)?${CUT})`, `\\b${CUT}[^\\n?]*\\buntil\\b`],
  answer_wait_words: ['\\b(?:hold|wait|postpone|delay|pause|later|until|not|don[’\']?t|after|once|when|if|before|first|unless|tomorrow|tonight|as\\s+soon\\s+as)\\b'],
};
const ALTERNATIVE = /\s(?:or|oder)\s/i;
const YES = /^\s*(?:yes|ok(?:ay)?|ja|sure|go|hold|wait|warten)\b/i;

/** The built-in forms and the instance's, as one regex. A broken instance regex is dropped, the rest still reads. */
function forms(cwd, key) {
  let own = [];
  try {
    const extra = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'condition-patterns.json'), 'utf8'));
    own = (Array.isArray(extra[key]) ? extra[key] : []).filter((p) => { try { return new RegExp(p, 'iu'); } catch (e) { return false; } });  // CHECK-OK: one broken regex is dropped; the other forms still hold
  } catch (e) { /* built-ins only */ }  // CHECK-OK: condition-patterns.json is optional; without it the built-in forms judge
  return new RegExp([...BUILTIN[key], ...own].join('|'), 'iu');
}

const VERSION_REF = /^\+?(?:[^:\s]*:)?(?:refs\/tags\/\S+|v\d+(?:\.\d+)*(?:[-+.]?(?:rc|beta|alpha|pre)[\w.-]*)?|\d+\.\d+\.\d+[\w.-]*|[\w.-]+-v\d+\.\d[\w.-]*)$/;

/** True when the command publishes a release: a pushed tag, `gh release create|edit|upload`, the same through `gh api` or a
 *  release workflow, a release script with a version. */
function cutCall(cmd, ps) {
  const flat = String(cmd).replace(/[\\`]\r?\n/g, ' ');
  const named = (w) => w.map(String).map((x) => (x.includes('$') ? expandVars(x, flat) ?? x : x));   // a variable set in this command
  const flags = (a, i) => { while (a.length > i && /^-/.test(a[i])) a.splice(i, /^(?:-R|--repo|--hostname)$/.test(a[i]) ? 2 : 1); };
  for (const w of invocations(flat, ps, 'gh') || []) {
    const a = named(w).slice(1);
    flags(a, 0);
    if (a[0] === 'release') { flags(a, 1); if (/^(?:create|new|edit|upload)$/.test(a[1] || '')) return true; }
    if (a[0] === 'workflow' && a[1] === 'run' && /release/i.test(a.join(' '))) return true;
    if (a[0] === 'api') {
      const all = a.join(' ');
      const method = (/(?:^|\s)(?:-X\s*|--method[= ])(\w+)/.exec(all) || [])[1] || (/\s(?:-f|-F|--field|--raw-field|--input)\b/.test(all) ? 'POST' : 'GET');
      if (/^(?:POST|PATCH|PUT)$/i.test(method) && (/\/releases\b/.test(all) || /refs\/tags\//.test(all))) return true;
    }
  }
  for (const w of invocations(flat, ps, 'git') || []) {
    const a = named(w), at = a.indexOf('push');
    if (at < 0) continue;
    if (a.slice(0, at).some((x) => /^push\.followTags(?:=(?!false)|$)/i.test(x))) return true;
    const rest = a.slice(at + 1);
    if (rest.some((x) => /^--(?:tags|follow-tags|mirror)$/.test(x) || VERSION_REF.test(x)) || rest.indexOf('tag') > 0) return true;
  }
  // a release script with a version, run itself or by a shell; the same words in a commit message or a search are none
  return ['release.sh', 'bash', 'sh', 'zsh'].some((sh) => (invocations(flat, ps, sh) || []).some((w) => {
    const a = named(w), at = a.findIndex((x) => /(?:^|[\\/])release\.sh$/.test(x));
    return at >= 0 && a.slice(0, at).every((x, i) => !i || /^-/.test(x)) && a.slice(at + 1).some((x) => /^v?\d+\.\d+\.\d+/.test(x));
  }));
}

/** The operator texts of one transcript line: a typed or queued message, or one per answer of the question tool (`text` as
 *  it is judged, `raw` as he gave it, without the question). */
function wordsOf(line, answered, { cutWords, askWait, answerWait }) {
  let d;
  try { d = JSON.parse(line); } catch (e) { return []; }  // CHECK-OK: a cut or foreign line is no operator message
  const queued = queuedHumanPrompt(d);
  if (queued !== null) return [{ text: queued }];
  if (!d.message || !isTranscriptRecord(d)) return [];
  if (answered(d)) {
    const qa = d.toolUseResult && typeof d.toolUseResult === 'object' ? answerTexts({ tool_response: d.toolUseResult }) : [];
    return qa.map((t) => {
      const m = /^Question: ([\s\S]*?)\nAnswer: ([\s\S]*)$/.exec(t);
      // what is asked, not the lines that explain it ("the audit is not in yet. Shall I cut the release?")
      const asked = m && ((m[1].slice(-4000).match(/[^.!?\n]*(?:\.(?!\s)[^.!?\n]*)*\?/g) || []).join(' ') || m[1].slice(-4000));
      if (!m || !cutWords.test(m[1]) || ALTERNATIVE.test(asked)) return { text: m ? m[2] : t };
      if (askWait.test(asked)) return { text: YES.test(m[2]) ? `cut: no (${m[2].replace(/\s+/g, ' ')})` : m[2], raw: m[2], onCut: true };
      return { text: `cut: ${YES.test(m[2]) && answerWait.test(m[2]) ? 'no ' : ''}${m[2].replace(/\s+/g, ' ')}`, raw: m[2], onCut: true };
    });
  }
  if (d.message.role !== 'user') return [];
  const t = operatorPrompt(d);
  return t === null || isNotification(t) || /^Stop hook feedback:/.test(t) ? [] : [{ text: t }];
}

/** The newest stop: { stop: the operator's sentence or '', later: his sentences after it, each { text, onCut: it names the
 *  release or answers a question that does } }. A line behind `>` is somebody else's. `strip` and `split`: the gate's own
 *  readers of a message. */
function standingStop(transcriptPath, cwd, strip, split) {
  const ask = { cutWords: forms(cwd, 'cut_words'), askWait: forms(cwd, 'ask_wait_words'), answerWait: forms(cwd, 'answer_wait_words') };
  const stops = forms(cwd, 'stop_patterns');
  const answered = questionAnswers();
  // three parts are a version, a date with its year or an IP address is none; "tag it" is an order, "tag them in the post" is
  // other work (second Windows review of #1336)
  const names = new RegExp(`${ask.cutWords.source}|\\bpublish\\w*|\\bv\\d+\\.\\d+|(?<![\\d.])\\d+\\.\\d+\\.\\d{1,3}(?!\\.?\\d)|\\b(?:${CUT}|ship)\\s+(?!(?:it|them|both|all)\\b(?!${END}|\\s+(?:${WHEN}|please\\b|as\\b)))${OBJECT}`, 'iu');
  const kept = (list, onCut) => list.map((t) => ({ text: t, onCut: Boolean(onCut) || (names.test(t) && !/\?\s*$/.test(t)) }));   // a question of his is no order
  let stop = '', later = [];
  const read = (line) => {
    // a line that can be neither the operator's word nor the question tool's call is not parsed
    if (!/"role":\s*"user"|queued_command|AskUserQuestion/.test(line) || (/"tool_result"/.test(line) && !/"answers"/.test(line))) return;
    for (const { text, raw, onCut } of wordsOf(line, answered, ask)) {
      const own = operatorWords(text);
      const said = split(strip(own));
      const at = said.findLastIndex((x) => stops.test(x) && !/\?\s*$/.test(x.replace(/^cut: /, '')));
      if (at >= 0) { stop = raw || said[at]; later = raw ? [] : kept(said.slice(at + 1)); } else if (stop) later.push(...(raw ? kept([raw], onCut) : kept(split(own.replace(/^\s*>.*$/gm, '')))));
    }
  };
  const fd = fs.openSync(transcriptPath, 'r');
  try {
    const buf = Buffer.alloc(8 * 1024 * 1024);
    let rest = Buffer.alloc(0);
    for (let n; (n = fs.readSync(fd, buf, 0, buf.length, null)) > 0;) {
      const all = Buffer.concat([rest, buf.subarray(0, n)]);
      const end = all.lastIndexOf(10);
      if (end >= 0) all.toString('utf8', 0, end).split('\n').forEach(read);
      rest = Buffer.from(all.subarray(end + 1));
    }
    read(rest.toString('utf8'));
  } finally {
    fs.closeSync(fd);
  }
  return { stop, later };
}

const flatten = (t) => String(t || '').normalize('NFC').toLowerCase().replace(/["'`“”„‘’«»‹›]/g, '').replace(/\s+/g, ' ').trim().replace(/[\s.,;:!…]+$/, '');

/** Why a CONDITION-MET line that calls on the operator does not lift the stop, or ''. His words stand in quotes and are
 *  looked up, whole words, in what he wrote after the stop - never in the question he was asked. The stop itself may be
 *  quoted, but whole: a piece of it is no order. A line that does not name him names an event: nothing is looked up. */
function quoteCheck(met, { stop, later }) {
  const line = (/\boperator\b.*/i.exec(String(met || '')) || [''])[0];   // the first quote behind his name
  if (!line) return '';
  const said = [/["“„”]([^"“”„\n]{2,})["“”]/, /[«»‹›]([^«»‹›\n]{2,})[«»‹›]/, /(?:^|[\s(:])['‘]([^\n]{2,}?)['’](?=[\s,.;:)—–-]|$)/].map((rx) => rx.exec(line)).find(Boolean);
  if (!said) return 'The line calls on the operator without his words in quotes';
  const q = flatten(said[1]);
  const whole = (t) => { const text = flatten(t); for (let i = text.indexOf(q); q && i >= 0; i = text.indexOf(q, i + 1)) if (!/[\p{L}\p{N}]$/u.test(text.slice(0, i)) && !/^[\p{L}\p{N}]/u.test(text.slice(i + q.length))) return true; return false; };
  if (q === flatten(stop) || later.some((x) => x.onCut && whole(x.text))) return '';
  if (later.some((x) => whole(x.text))) return `"${said[1].slice(0, 80)}" are his words, but the sentence names no release and answers no question about one`;
  return `"${said[1].slice(0, 80)}" stands in nothing he wrote after the stop (a sentence that is the stop itself: quote it whole)`;
}

module.exports = { cutCall, standingStop, quoteCheck, forms };
