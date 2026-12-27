/**
 * The operator's stop on a release ("do not cut yet", "before the cut we want his feedback") and the calls it holds.
 * Read by conditional-order-gate.cjs.
 *
 * Why (2026-12-27, macOS instance): a tag went out against such a stop. The gate read the last message only, so any other
 * word of the operator ended the stop, and it took any reason of the agent's own (CONDITION-NONE).
 *
 * CONDITION-NONE does not lift this hold, so both readers are narrow (reviews of #1326: with every wait word and every
 * word of the release class, 15 of 21 real releases would have been held wrongly):
 *   - a stop or a go is a whole form with the cut word in it; a question is neither;
 *   - the newest of them counts: a later "cut it now" lifts the stop;
 *   - an answer in the question tool is read with its question: "Cut the release now?" - "No, not yet". A yes to waiting
 *     ("Shall I hold the release?" - "Yes") is a stop, and so is a yes with a condition ("Yes, after his feedback"); where
 *     the question offers both, the answer speaks for itself (deep read of #1326: each of these lifted the stop);
 *   - a call counts by its parsed words, a variable by its assignment in the same command. A tag in a variable set
 *     elsewhere is not seen, nor is the merge of a release PR or a pin: named debt.
 * The whole transcript is read, not its tail: a stop from hours ago is the one an unattended run forgets.
 * Other languages: `cut_words`, `stop_patterns`, `go_patterns`, `ask_wait_words` (a question for waiting) and
 * `answer_wait_words` (a yes with a condition) in .claude/rules/condition-patterns.json; an answer is matched as
 * `cut: <answer>`, where the question names a cut word.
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
// in an order the thing cut needs its article: "Release train is broken", "Release 1.3.6 is out" order nothing
const ORDERED = '(?:(?:it|them|both|all)\\b|v?\\d[\\w.-]*(?=\\s*(?:$|[,;!]|\\.\\s|\\.$|now\\b))|(?:the|a|an|this|that|our|your)\\s+(?:(?:new|next)\\s+)?(?:[\\w-]+\\s+)?(?:cut|release|tag|beta|version|suite|core|train|patch|pin)s?\\b)';
const END = '(?=\\s*(?:$|[.,;:!?)]))';
const WHEN = '(?:yet|now|today|tonight|tomorrow|again|any(?:more|thing)|until|before|without|unless|for\\s+now|this\\s+week)\\b';
const ACT = `${CUT}(?:\\s+(?:${OBJECT}|${WHEN})|${END})`;
const NOT = "(?:(?:do|is|must|should)n['’]?t|can['’]?t|won['’]?t|(?:do|can|will|must|should)\\s+not|cannot|not|never|no|nothing)";
const LINK = '(?:(?:a|the|any|this|that|new|more|further|want\\s+to|to|be|have|ready\\s+to|going\\s+to|we|you)\\s+){0,3}';
const BUILTIN = {
  // in a question "tag" counts only beside a version or a release: it is the German word for day
  cut_words: ['\\bcut(?:ting)?\\b', '\\breleas(?:es?|ing)\\b', '\\btagging\\b', '\\btags?\\s+(?:and\\b|v?\\d)', '\\b(?:push|set|create|the|a)\\s+tags?\\b'],
  stop_patterns: [
    `\\b${NOT}\\s+${LINK}${ACT}`,
    `\\b${NOT}\\s+publish(?:ing)?\\b(?:\\s+(?:${OBJECT}|${WHEN})|${END})`,
    `\\bnot\\s+now\\s+with\\s+(?:the\\s+)?${CUT}`,
    `\\bleave\\s+(?:the\\s+)?${CUT}\\s+(?:for|until|till)\\b`,
    `\\b(?:hold(?:\\s+off)?|stop|pause|postpone|cancel|delay|wait\\s+(?:with|for))\\s+(?:(?:on|with|the|a|any|this|that|next|new)\\s+){0,3}(?:${ACT}|(?:beta|version)\\b)`,
    `\\b${CUT}[^\\n]{0,60}\\b(?:not\\s+yet|waits?\\b|(?:only\\s+)?(?:once|after|when|until)\\b|only\\s+with\\b)`,
    `\\b(?:before|until)\\s+(?:(?:the|any|you|we)\\s+)?(?:(?:next|new)\\s+)?${CUT}(?!\\s+of\\b)`,
    '\\bno\\s+(?:more\\s+|new\\s+|next\\s+)?(?:beta|version)s?\\s+(?:yet|today|for\\s+now|until|before|without)\\b',
    '^cut:\\s+(?:no\\b|not\\b|later\\b|wait\\b)',
  ],
  go_patterns: [
    `(?:^|[,;:]\\s*)(?:(?:yes|ok(?:ay)?|go|now|please|then|fine|and|so)\\b[,\\s]*)*(?:you\\s+(?:can|may)\\s+(?:now\\s+)?)?(?:ahead\\s+and\\s+)?${CUT}(?:\\s+(?:${ORDERED}|now\\b)|${END})`,
    `\\bgo\\s+for\\s+(?:the\\s+)?(?:\\w+\\s+)?${CUT}`,
    '^cut:\\s+(?:yes|ok(?:ay)?|go)\\b',
  ],
  ask_wait_words: ['\\b(?:hold|wait|postpone|delay|pause|later|until|not\\s+(?:yet|now))\\b'],
  answer_wait_words: ['\\b(?:hold|wait|postpone|delay|pause|later|until|not|don[’\']?t|but|after|once|when|if|before|first|unless|only)\\b'],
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

/** The operator texts of one transcript line: a typed or queued message, or one per answer of the question tool. */
function wordsOf(line, answered, { cutWords, askWait, answerWait }) {
  let d;
  try { d = JSON.parse(line); } catch (e) { return []; }  // CHECK-OK: a cut or foreign line is no operator message
  const queued = queuedHumanPrompt(d);
  if (queued !== null) return [queued];
  if (!d.message || !isTranscriptRecord(d)) return [];
  if (answered(d)) {
    const qa = d.toolUseResult && typeof d.toolUseResult === 'object' ? answerTexts({ tool_response: d.toolUseResult }) : [];
    return qa.map((t) => {
      const m = /^Question: ([\s\S]*?)\nAnswer: ([\s\S]*)$/.exec(t);
      // what is asked, not the lines that explain it ("the audit is not in yet. Shall I cut the release?")
      const asked = m && ((m[1].match(/[^.!?\n]*(?:\.(?!\s)[^.!?\n]*)*\?/g) || []).join(' ') || m[1]);
      if (!m || !cutWords.test(m[1]) || ALTERNATIVE.test(asked)) return m ? m[2] : t;
      if (askWait.test(asked)) return YES.test(m[2]) ? `cut: no (${m[2].replace(/\s+/g, ' ')})` : m[2];
      return `cut: ${answerWait.test(m[2]) ? 'no ' : ''}${m[2].replace(/\s+/g, ' ')}`;
    });
  }
  if (d.message.role !== 'user') return [];
  const t = operatorPrompt(d);
  return t === null || isNotification(t) || /^Stop hook feedback:/.test(t) ? [] : [t];
}

/** The operator's sentence that stops releases now, or ''. `strip` and `split`: the gate's own readers of a message. */
function standingStop(transcriptPath, cwd, strip, split) {
  const ask = { cutWords: forms(cwd, 'cut_words'), askWait: forms(cwd, 'ask_wait_words'), answerWait: forms(cwd, 'answer_wait_words') };
  const stops = forms(cwd, 'stop_patterns'), goes = forms(cwd, 'go_patterns');
  const answered = questionAnswers();
  let stop = '';
  const read = (line) => {
    // a line that can be neither the operator's word nor the question tool's call is not parsed
    if (!/"role":\s*"user"|queued_command|AskUserQuestion/.test(line) || (/"tool_result"/.test(line) && !/"answers"/.test(line))) return;
    for (const text of wordsOf(line, answered, ask)) {
      for (const s of split(strip(operatorWords(text)))) {
        const said = s.replace(/^cut: /, '');
        if (/\?\s*$/.test(said)) continue;
        if (stops.test(s)) stop = said;
        else if (goes.test(s)) stop = '';
      }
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
  return stop;
}

module.exports = { cutCall, standingStop, forms };
