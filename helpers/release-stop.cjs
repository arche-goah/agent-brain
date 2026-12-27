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
 *   - an answer in the question tool is read with its question: "Cut the release now?" - "No, not yet";
 *   - a call counts by its parsed words. A tag in a variable is not seen here; the gate's other path holds that one.
 * The whole transcript is read, not its tail: a stop from hours ago is the one an unattended run forgets.
 * Other languages: `cut_words`, `stop_patterns` and `go_patterns` in .claude/rules/condition-patterns.json; an answer is
 * matched as `cut: <answer>`, where the question names a cut word.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { isNotification, isTranscriptRecord, queuedHumanPrompt, operatorPrompt, operatorWords, questionAnswers } = require('./turn-kind.cjs');
const { invocations } = require('./published-text.cjs');
const { answerTexts } = require('./intent-classifier.cjs');

const CUT = '(?:cut(?:ting)?|tag(?:ging|s)?|releas(?:es?|ing))\\b';
const NOT = "(?:(?:do|is|must|should)n['’]?t|can['’]?t|won['’]?t|(?:do|can|will|must|should)\\s+not|cannot|not|never|no|nothing)";
const BUILTIN = {
  cut_words: [`\\b${CUT}`],
  stop_patterns: [
    `\\b${NOT}\\s+(?:\\w+\\s+){0,2}${CUT}`,
    `\\b(?:hold(?:\\s+off)?|stop|pause|postpone|cancel|delay|wait\\s+(?:with|for))\\s+(?:\\w+\\s+){0,2}${CUT}`,
    `\\b${CUT}[^\\n]{0,60}\\b(?:not\\s+yet|waits?\\b|(?:only\\s+)?(?:once|after|when|until)\\b|only\\s+with\\b)`,
    `\\b(?:before|until)\\s+(?:(?:the|any|you|we)\\s+)?(?:\\w+\\s+)?${CUT}`,
    '\\bno\\s+(?:more\\s+|new\\s+)?(?:beta|version)s?\\s+(?:yet|today|for\\s+now)\\b',
    '^cut:\\s+(?:no\\b|not\\b|later\\b|wait\\b)',
  ],
  go_patterns: [
    `^(?:(?:yes|ok(?:ay)?|go|now|please|then|fine)\\b[,\\s]*)+(?:ahead\\s+and\\s+)?${CUT}`,
    `^${CUT}[^\\n]{0,40}\\bnow\\b`,
    `\\bgo\\s+for\\s+(?:the\\s+)?(?:\\w+\\s+)?${CUT}`,
    '^cut:\\s+(?:yes|ok(?:ay)?|go)\\b',
  ],
};

/** The built-in forms and the instance's, as one regex. A broken instance regex is dropped, the rest still reads. */
function forms(cwd, key) {
  let own = [];
  try {
    const extra = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'condition-patterns.json'), 'utf8'));
    own = (Array.isArray(extra[key]) ? extra[key] : []).filter((p) => { try { return new RegExp(p, 'iu'); } catch (e) { return false; } });  // CHECK-OK: one broken regex is dropped; the other forms still hold
  } catch (e) { /* built-ins only */ }  // CHECK-OK: condition-patterns.json is optional; without it the built-in forms judge
  return new RegExp([...BUILTIN[key], ...own].join('|'), 'iu');
}

const VERSION_REF = /^\+?(?:[^:\s]*:)?(?:refs\/tags\/\S+|v\d[\w.-]*|\d+\.\d+\.\d+[\w.-]*|[\w.]+-v\d+\.\d[\w.-]*)$/;

/** True when the command publishes a release: a pushed tag, `gh release create|edit|upload`, the same through `gh api` or a
 *  release workflow, a release script with a version. */
function cutCall(cmd, ps) {
  const flat = String(cmd).replace(/[\\`]\r?\n/g, ' ');
  for (const w of invocations(flat, ps, 'gh') || []) {
    const a = w.slice(1).map(String);
    while (a.length && /^-/.test(a[0])) a.splice(0, /^(?:-R|--repo|--hostname)$/.test(a[0]) ? 2 : 1);
    if (a[0] === 'release' && /^(?:create|edit|upload)$/.test(a[1] || '')) return true;
    if (a[0] === 'workflow' && a[1] === 'run' && /release/i.test(a.join(' '))) return true;
    if (a[0] === 'api') {
      const all = a.join(' ');
      const method = (/(?:^|\s)(?:-X\s*|--method[= ])(\w+)/.exec(all) || [])[1] || (/\s(?:-f|-F|--field|--raw-field|--input)\b/.test(all) ? 'POST' : 'GET');
      if (/^(?:POST|PATCH|PUT)$/i.test(method) && (/\/releases\b/.test(all) || /refs\/tags\//.test(all))) return true;
    }
  }
  for (const w of invocations(flat, ps, 'git') || []) {
    const a = w.map(String), at = a.indexOf('push');
    if (at < 0) continue;
    if (a.slice(0, at).some((x) => /^push\.followTags(?:=(?!false)|$)/i.test(x))) return true;
    const rest = a.slice(at + 1);
    if (rest.some((x) => /^--(?:tags|follow-tags|mirror)$/.test(x) || VERSION_REF.test(x)) || rest.indexOf('tag') > 0) return true;
  }
  return /(?:^|[\s/;&|])release\.sh["']?\s[^\n;&|]*\bv?\d+\.\d+\.\d+/.test(flat);
}

/** The operator texts of one transcript line: a typed or queued message, or one per answer of the question tool. */
function wordsOf(line, answered, cutWords) {
  let d;
  try { d = JSON.parse(line); } catch (e) { return []; }  // CHECK-OK: a cut or foreign line is no operator message
  const queued = queuedHumanPrompt(d);
  if (queued !== null) return [queued];
  if (!d.message || !isTranscriptRecord(d)) return [];
  if (answered(d)) {
    const qa = d.toolUseResult && typeof d.toolUseResult === 'object' ? answerTexts({ tool_response: d.toolUseResult }) : [];
    return qa.map((t) => {
      const m = /^Question: ([\s\S]*?)\nAnswer: ([\s\S]*)$/.exec(t);
      return !m ? t : cutWords.test(m[1]) ? `cut: ${m[2]}` : m[2];
    });
  }
  if (d.message.role !== 'user') return [];
  const t = operatorPrompt(d);
  return t === null || isNotification(t) || /^Stop hook feedback:/.test(t) ? [] : [t];
}

/** The operator's sentence that stops releases now, or ''. `strip` and `split`: the gate's own readers of a message. */
function standingStop(transcriptPath, cwd, strip, split) {
  const cutWords = forms(cwd, 'cut_words'), stops = forms(cwd, 'stop_patterns'), goes = forms(cwd, 'go_patterns');
  const answered = questionAnswers();
  let stop = '';
  const read = (line) => {
    // a line that can be neither the operator's word nor the question tool's call is not parsed
    if (!/"role":\s*"user"|queued_command|AskUserQuestion/.test(line) || (/"tool_result"/.test(line) && !/"answers"/.test(line))) return;
    for (const text of wordsOf(line, answered, cutWords)) {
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
