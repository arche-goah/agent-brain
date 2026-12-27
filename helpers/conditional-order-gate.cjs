#!/usr/bin/env node
/**
 * PreToolUse hook: an order that names a CONDITION is not acted on before the condition
 * is checked — the mirror of promise-gate.cjs, on the operator's side of the sentence.
 *
 * The class (measured on a collaborating instance, 2026-10-16): the operator wrote
 * "then coherence scan" (in their own language), meaning AFTER the answer the two other
 * instances had been asked for, and after the core update they had recommended first. The agent read
 * "then" as "now", started nine analysis agents, and mentioned the recommendation in its
 * text without waiting for it. The operator stopped the run ("why do you work AGAINST
 * the recommendation?"); the tokens were spent. Nothing in the core carried the case:
 * promise-gate stores the agent's OWN conditional commitments, premise-gate checks
 * generalisations, "a question is not an approval" (order fidelity #7) names no
 * sequencing word. The same class covers a delegated decision ("clear it with X",
 * "X decides"): that too is a condition — X's answer — that has to arrive first.
 *
 * What it does: when the operator's LAST message (not a harness notification, not a hook
 * echo) carries a condition word — then / after / once / when … has answered / wait for /
 * clear it with … — the first EXPENSIVE or EXTERNALLY EFFECTIVE call of the turn is held:
 *   - `Workflow` always;
 *   - `Agent` from the third call in the turn (one or two agents are a lookup, nine are a
 *     scan — the collaborator's threshold);
 *   - a shell command that leaves the machine or starts a model: `claude -p`, `git push`, `shared-memory-post.py … --push`,
 *     a writing `gh pr|issue|release|repo|workflow|secret|variable|label` verb (list: GH_EXTERNAL), `gh api` with a
 *     method other than GET, or without a method with a field or an input file (an explicit GET stays a read;
 *     `gh api graphql` only with a mutation, a query file or `--input`) - read through the shared gh parser
 *     (`gh.exe`, a quoted path, `bash -c`, `gh -R x`).
 * It passes once the agent has written, in this turn, either
 *   CONDITION-MET: <the condition, in the operator's words> — <evidence: where/when it was met>
 * or
 *   CONDITION-NONE: <why this word is no condition here>
 * CONDITION-NONE does not pass a release (a pushed tag, `gh release`) when the message that carries the condition names a
 * release itself: "we want his feedback before the cut", and the tag went out 23 seconds after the hold with a reading of
 * the agent's own (operator 2026-12-27). Then only CONDITION-MET with its evidence passes, or the operator's answer to a
 * question. Replay over 45 days: 492 holds, 366 passed by CONDITION-NONE; this one is the only release among them whose
 * condition named the release.
 * A stop on a release ("do not cut yet", "wait with the release until X") stays in force over later messages: the gate read
 * the last message only, so any other word of the operator in between ended it. No model verdict waives it, and only a
 * CONDITION-MET line passes; the operator's go is such evidence. Words: BUILTIN_STOP and the wait words, in a sentence that
 * names a release; other languages as `stop_patterns` in condition-patterns.json.
 * The gate does not judge the condition; it forces the check that was skipped. A false
 * positive costs one line. Everything else — a read, an edit, a commit, a single agent —
 * stays free: those are the steps that establish whether the condition holds.
 *
 * Fail-open where it cannot measure: no transcript, unreadable transcript, no operator
 * message in the turn — the gate allows and says nothing (same contract as promise-gate).
 *
 * Language-agnostic by contract (operator order 2026-08-19): built-in patterns are
 * ENGLISH; every other language is DATA in `.claude/rules/condition-patterns.json`
 * ({"condition_patterns": [...]}, regex strings; template in templates/rules-instance/).
 * A class fix lands in the built-ins FIRST.
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { isNotification, isTranscriptRecord, isAgentOrigin, isSkillExpansion, queuedHumanPrompt, operatorPrompt, operatorWords, questionAnswers } = require('./turn-kind.cjs');
// The classifier's own form of a question-tool answer: its record of the answer is matched on this text.
const { answerTexts: classifierAnswerTexts } = require('./intent-classifier.cjs');
// A push is git's push SUBCOMMAND, not "git … push" anywhere in the line (git-push.cjs, 2026-10-26).
const { isGitPush, isSharedMemoryPush } = require('./git-push.cjs');
const { answerHalves, invocations } = require('./published-text.cjs');
const { intents, intentFor, intentExact } = require('./autonomous-mode.cjs');

let data = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { data += c; });

function allow() { hookExit(0); }

const HOOK_ECHO = /^Stop hook feedback:/;
const TAIL_BYTES = 4 * 1024 * 1024;
const AGENT_THRESHOLD = 3;   // the call that trips the gate: this many Agent calls in one turn
const EXTERNAL = /(?:^|[\s;&|(`])(?:claude\s+-p\b|gh\s+pr\s+(?:create|comment|review|merge|edit|ready|close|reopen)\b|gh\s+issue\s+(?:create|comment|edit|close|reopen)\b|gh\s+release\s+(?:create|edit|delete)\b|gh\s+api\b[^\n|;&]*\s-X\s+(?!GET\b))/i;
// The same calls read by the shared gh parser (published-text.cjs `invocations`), with this gate's own verb list
// (review of agent-brain #686, 2026-11-26, Windows: the regex above missed `gh.exe pr ready`, `& "<dir>\gh.exe" pr edit`,
// `bash -c 'gh pr edit …'`, `gh -R o/r pr edit`, `gh api … -f body=x` / `--method PATCH`, `gh release upload` and
// `gh issue delete`). The regex stays as the fallback for a text the parser cannot read; a call either one names is held.
const GH_EXTERNAL = {
  pr: ['create', 'comment', 'review', 'merge', 'edit', 'ready', 'close', 'reopen', 'update-branch', 'lock', 'unlock'],
  issue: ['create', 'comment', 'edit', 'close', 'reopen', 'delete', 'transfer', 'lock', 'unlock', 'pin', 'unpin'],
  release: ['create', 'edit', 'delete', 'upload', 'delete-asset'],
  repo: ['create', 'edit', 'delete', 'rename', 'archive', 'unarchive', 'fork'],
  // review of #686, 2026-11-28: external writes outside the first list (`run rerun` stays out on purpose)
  workflow: ['run', 'enable', 'disable'],
  secret: ['set', 'delete', 'remove'],
  variable: ['set', 'delete'],
  label: ['create', 'edit', 'delete', 'clone'],
};
const GH_GLOBAL_WITH_VALUE = /^(?:-R|--repo|--hostname)$/;
function ghExternal(cmd, ps) {
  const calls = invocations(cmd, ps, 'gh');
  if (!calls) return false;
  for (const w of calls) {
    let i = 1;
    while (i < w.length && /^-/.test(w[i])) i += GH_GLOBAL_WITH_VALUE.test(w[i]) ? 2 : 1;   // `gh -R o/r pr edit`
    const sub = String(w[i] || '').toLowerCase();
    const verb = String(w[i + 1] || '').toLowerCase();
    if (sub === 'api') {
      const args = w.slice(i + 1);
      // The method first (review of #686, 2026-11-28, Windows): an explicit GET is a read even with fields - gh
      // sends them as query parameters; any other explicit method writes.
      const methods = [];
      for (let k = 0; k < args.length; k++) {
        const m = /^(?:-X|--method)(?:=?(.+))?$/.exec(args[k]);
        if (m) methods.push(m[1] !== undefined ? m[1] : String(args[k + 1] || ''));
      }
      if (methods.some((x) => !/^GET$/i.test(x))) return true;
      if (methods.length) continue;
      // Without a method a field or an input file makes gh POST. `gh api graphql` POSTs every query, a read too:
      // there only a mutation in the query, a query read from a file (`-F query=@f`) or `--input` is held.
      const fields = [];
      let input = false;
      for (let k = 0; k < args.length; k++) {
        const a = args[k];
        if (/^--input(?:=|$)/.test(a)) input = true;
        const m = /^(?:-f|-F|--field|--raw-field)(?:=(.*))?$/.exec(a) || /^-[fF](\S.*)$/.exec(a);
        if (m) fields.push(m[1] !== undefined ? m[1] : String(args[k + 1] || ''));
      }
      if (args.includes('graphql')) {
        if (input || fields.some((f) => /^query=(?:@|[\s\S]*\bmutation\b)/i.test(f))) return true;
        continue;
      }
      if (input || fields.length) return true;
      continue;
    }
    if ((GH_EXTERNAL[sub] || []).includes(verb)) return true;
  }
  return false;
}
const MET = /CONDITION-MET:\s*(\S[^\n]{19,})/;
const NONE = /CONDITION-NONE:\s*(\S[^\n]{14,})/;

// English built-ins. Sequencing words that bind an order to an event, and the delegated
// decision. "then" alone is in: it is the word of the incident, and the price of a hit is
// one marker line.
const BUILTIN_CONDITION = [
  '\\bthen\\b',
  '\\bafter\\s+(?:the|your|his|her|their|that|this|my|our|[A-Z]\\w+(?:\'s)?)\\b',
  '\\bafterwards\\b',
  '\\bonce\\s+\\w+',
  '\\bwhen\\s+(?:\\w+\\s+){0,3}(?:has\\s+|have\\s+|is\\s+|are\\s+)?(?:answered|replied|responded|done|finished|merged|green|back|through|ready)\\b',
  '\\bwait\\s+(?:for|until|till)\\b',
  '\\bnot\\s+before\\b',
  '\\bonly\\s+(?:after|once|when)\\b',
  '\\bas\\s+soon\\s+as\\b',
  '\\b(?:clear|sort|settle|check)\\s+(?:it|that|this)\\s+(?:out\\s+)?with\\b',
  '\\b(?:ask|consult)\\s+\\w+\\s+first\\b',
  '\\b\\w+\\s+decides\\b',
  '\\bup\\s+to\\s+\\w+\\s+to\\s+decide\\b',
];

function buildRegex(cwd) {
  const patterns = [...BUILTIN_CONDITION];
  try {
    const p = path.join(cwd, '.claude', 'rules', 'condition-patterns.json');
    const extra = JSON.parse(fs.readFileSync(p, 'utf8'));
    if (Array.isArray(extra.condition_patterns)) {
      for (const s of extra.condition_patterns) {
        try { new RegExp(s); patterns.push(s); } catch (e) { /* skip broken regex */ }
      }
    }
  } catch (e) { /* no instance file -- built-ins only */ }
  return new RegExp(patterns.join('|'), 'iu');
}

// The action a condition binds, by class (2026-12-05, macOS instance, replay of 176 holds in 30 days: 45 held a call
// of another class than the one the sentence names - "once the pin is due, collect" held a branch push - and all 45
// passed with CONDITION-NONE or with a CONDITION-MET about another action). When the condition sentence names an
// action of some class and the held call belongs to none of the named classes, the condition is not about this call.
// A sentence that names no action class holds a shell call only when it says to wait (WAIT_WORDS): replay 2026-12-13
// (macOS instance, 227 holds in 30 days): 148 came from sentences naming no action class - "dann" as a particle
// ("that would look better aligned then"), a decision to wait for others ("then we wait for more"), a device
// describing itself ("... then the window reloads") - and none bound the held push, comment or merge; 3 of them
// said to wait ("only once the helpers rest") and still hold. Every sentence of the message that carries a condition
// word is read, not only the first (Windows review of #1038: "That looks better then. Once CI is green, push it."
// released the push on its particle sentence). A stop form - "first X, then Y", "hold off" - is a wait form too: after
// X the agent stops for the operator's OK. English built-ins; the instance adds its language as `action_patterns`
// {class: [regex]} and `wait_patterns` [regex] in condition-patterns.json (the review's probes in the operator's
// language: a first-X-then-Y stop form, inflected forms of "wait").
const BUILTIN_WAIT = [
  '\\bwait\\w*',
  '\\buntil\\b',
  '\\btill\\b',
  '\\bhold\\s+off\\b',
  '\\bnot\\s+before\\b',
  '\\bonly\\s+(?:after|once|when|then)\\b',
  '\\bfirst\\b[^\\n]{0,120}\\bthen\\b',
  // the delegated decision (BUILTIN_CONDITION): the event is the other one's answer, the sentence names no step
  '\\b(?:clear|sort|settle|check)\\s+(?:it|that|this)\\s+(?:out\\s+)?with\\b',
  '\\b(?:ask|consult)\\s+\\w+\\s+first\\b',
  '\\b\\w+\\s+decides\\b',
  '\\bup\\s+to\\s+\\w+\\s+to\\s+decide\\b',
];
// a stop on a release, read only in a sentence that names one (operator 2026-12-27: "not cut yet", and the tag went out)
const BUILTIN_STOP = ['\\bnot\\b[^\\n]{0,40}\\byet\\b', "\\b(?:don't|do\\s+not|never)\\b", '\\bno\\s+(?:new\\s+)?(?:release|tag|cut|version)\\b', '\\bbefore\\s+(?:the|you|we|any)\\b'];
function waitRegex(cwd, stop) {
  const patterns = stop ? [...BUILTIN_WAIT, ...BUILTIN_STOP] : [...BUILTIN_WAIT];
  try {
    const extra = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'condition-patterns.json'), 'utf8'));
    for (const s of [extra.wait_patterns, stop && extra.stop_patterns].filter(Array.isArray).flat()) {
      try { new RegExp(s); patterns.push(s); } catch (e) { /* skip broken regex */ }  // CHECK-OK: a broken instance regex is dropped; the built-in wait words still hold
    }
  } catch (e) { /* built-ins only */ }  // CHECK-OK: condition-patterns.json is optional; without it the built-in wait words judge
  return new RegExp(patterns.join('|'), 'iu');
}
const ACTION_WORDS = {
  push: ['\\bpush\\w*', '\\bupload\\w*'],
  merge: ['\\bmerg\\w*'],
  pr: ['\\bprs?\\b', '\\bpull[- ]requests?\\b', '\\bready\\b', '\\bdraft\\b'],
  release: ['\\btag\\w*', '\\brelease\\w*', '\\bpin\\w*', '\\btrain\\b', '\\bbeta\\b', '\\bstable\\b', '\\bversion\\w*', '\\bcut\\b'],
  post: ['\\bcomment\\w*', '\\bpost\\w*', '\\banswer\\w*', '\\brepl\\w*', '\\bissue\\w*'],
  run: ['\\bagents?\\b', '\\baudit\\w*', '\\bworkflow\\w*', '\\bresearch\\w*', '\\banaly\\w*', '\\bscan\\w*', '\\brun\\b', '\\bstart\\w*'],
};
const CALL_CLASS = {
  push: (tool, cmd) => /\bgit\b[^\n|;&]*\bpush\b/.test(cmd) || isSharedMemoryPush(cmd, tool === 'PowerShell'),
  // another branch pushed onto main is a merge without a PR; a bare `push origin main` cannot be told from a commit
  merge: (tool, cmd) => /\bgh\s+pr\s+merge\b/.test(cmd)
    || /\bgit\b[^\n;|&]*\bpush\s[^\n;|&]*[^\s"':]:(?:refs\/heads\/)?(?:main|master)\b/.test(cmd),
  pr: (tool, cmd) => /\bgh\s+pr\s+(?:create|edit|ready|close|reopen|comment|review)\b/.test(cmd),
  // every form a tag reaches the remote in: --tags, --follow-tags (release.sh pushes main with its tag), a refs/tags/
  // refspec (release.sh's own form), a bare v<N> tag name (review of #1021 at ca2cb61, macOS instance), also quoted or
  // after a refspec colon - "v2.1.15", 'v2.1.15', HEAD:v2.1.15 (delta review at 152a97bf, Windows instance). A tag name
  // without a leading v cannot be told from a branch by its name.
  // A ref this file cannot read - a variable, a substitution - is no branch on a guess; `--mirror`, `tag <t>`,
  // `push.followTags` and a prefixed `core-v2.1.15` carry a tag too (deep review of e654e413, macOS instance).
  release: (tool, cmd) => /\bgh\s+release\b/.test(cmd)
    || /\bgit\b[^\n]*\bpush\b[^\n]*(?:--(?:follow-)?tags\b|refs\/tags\/|[\s"'+:]v\d)/.test(cmd)
    || /\bgit\b[^\n;|&]*\bpush\s[^\n;|&]*(?:--mirror\b|\stag\s|[$`]|-v\d+\.\d)|\bpush\.followTags\b/i.test(cmd),
  // A GitHub class in a list (post, pr, merge, release) holds every gh write the list does not name - over-hold on the
  // safe side, the #686 rule "never release on a guess"; not a bug (delta review of #1021, Windows instance).
  post: (tool, cmd) => /\bgh\s+(?:pr|issue)\s+comment\b|\bgh\s+issue\s+create\b|\bgh\s+api\b/.test(cmd)
    || isSharedMemoryPush(cmd, tool === 'PowerShell'),   // a push AND a post: "once X is green, answer him" binds it
  run: (tool, cmd) => tool === 'Agent' || tool === 'Workflow' || /\bclaude\s+-p\b/.test(cmd),
};

function actionClasses(cwd) {
  const words = {};
  for (const [k, v] of Object.entries(ACTION_WORDS)) words[k] = [...v];
  try {
    const extra = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'condition-patterns.json'), 'utf8'));
    for (const [k, v] of Object.entries(extra.action_patterns || {})) {
      if (!words[k] || !Array.isArray(v)) continue;
      for (const s of v) { try { new RegExp(s); words[k].push(s); } catch (e) { /* skip broken regex */ } }  // CHECK-OK: a broken instance regex is dropped; the built-in condition words still hold
    }
  } catch (e) { /* built-ins only */ }  // CHECK-OK: condition-patterns.json is optional; without it the built-in words judge
  const out = {};
  for (const [k, v] of Object.entries(words)) out[k] = new RegExp(v.join('|'), 'iu');
  return out;
}

/** True when the call belongs to none of the named action classes. */
function outside(named, tool, raw) {
  const cmd = raw.replace(/[\\`]\r?\n/g, ' ');   // a continued line is one command (Bash `\`, PowerShell backtick)
  // a gh write in a form the class regexes do not read (gh.exe, a quoted path, `gh repo edit`) counts for every
  // GitHub class: never released on a guess (review fixtures of #686)
  const gh = ['pr', 'merge', 'release', 'post'];
  if (named.some((k) => gh.includes(k)) && (ghExternal(raw, tool === 'PowerShell') || ghExternal(cmd, tool === 'PowerShell'))) return false;
  // a class name this file has no reader for holds: unknown is never released on a guess (Windows review of #1021)
  return !named.some((k) => !CALL_CLASS[k] || CALL_CLASS[k](tool, cmd));
}

/** True when the condition is not about this call: the sentence names action classes the call belongs to none of,
 *  or names none at all and does not say to wait. `confirmed`: the classifier's record of this prompt read a
 *  condition - a sentence that names no step then cannot show the call is outside it, and it holds. */
function otherAction(sentence, tool, cmd, cwd, confirmed) {
  const cls = actionClasses(cwd);
  const named = Object.keys(cls).filter((k) => cls[k].test(sentence));
  if (!named.length) return !confirmed && !waitRegex(cwd).test(sentence);
  return outside(named, tool, cmd);
}

// Talk ABOUT a condition quotes it; an order is given bare. Same stripper as promise-gate.
function stripQuoted(text) {
  return text
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`[^`\n]*`/g, ' ')
    .replace(/„[^“”"\n]*[“”"]/g, ' ')
    .replace(/“[^”]*”/g, ' ')
    .replace(/"[^"\n]*"/g, ' ')
    .replace(/‹[^›]*›|«[^»]*»/g, ' ')
    .replace(/^\s*>.*$/gm, ' ');
}

function sentences(text) {
  return text.split(/(?<=[.!?])\s+|\n+/).map((s) => s.trim()).filter(Boolean);
}

/** The operator's half of a question-tool answer record (its tool_result content, string or text blocks): only the
 * answer of each `"question"="answer"` pair - the whole pair is quoted and stripQuoted would drop it (Windows review
 * 2026-11-12). No pair: the whole text, unsure means stricter. */
function answerText(msg) {
  const r = msg.content.find((b) => b && b.type === 'tool_result') || {};
  const t = typeof r.content === 'string' ? r.content
    : (Array.isArray(r.content) ? r.content : []).filter((b) => b && b.type === 'text').map((b) => b.text).join('\n');
  return answerHalves(t) || t;
}

/** Last operator message, the assistant texts since it, and the Agent calls since it. */
function analyze(transcriptPath, isStop) {
  const size = fs.statSync(transcriptPath).size;
  const start = Math.max(0, size - TAIL_BYTES);
  const fd = fs.openSync(transcriptPath, 'r');
  let lines;
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    lines = buf.toString('utf8').split('\n');
    if (start > 0) lines.shift();
  } finally {
    fs.closeSync(fd);
  }
  let operator = null;
  let operatorAt = '';
  let answerKey = null;   // set when the newest operator word is a question-tool answer
  let texts = [];
  let agents = 0;
  let stop = '';          // the newest sentence of the operator that stops a release, over all messages read
  let last = null;
  const answered = questionAnswers();
  for (const line of [...lines, '']) {
    if (operator !== last) { last = operator; stop = sentences(stripQuoted(operatorWords(operator || ''))).filter(isStop).pop() || stop; }
    if (!line.trim()) continue;
    let d;
    try { d = JSON.parse(line); } catch (e) { continue; }
    const queued = queuedHumanPrompt(d);
    if (queued !== null) { operator = queued; operatorAt = d.timestamp || ''; answerKey = null; texts = []; agents = 0; continue; }
    const msg = d.message;
    if (!msg || !isTranscriptRecord(d)) continue;
    // The operator's answer in the question tool is the newest operator word too (measured 2026-11-07: the gate held
    // a push on a condition from the FIRST prompt although an answer in the question tool came after it; a typed-prompt
    // reader skips every tool_result). The answer text itself may carry a condition, so it becomes `operator`.
    if (answered(d)) {
      operator = answerText(msg); operatorAt = d.timestamp || ''; texts = []; agents = 0;
      // The classifier's text of this answer (its record keeps the same "Question: … Answer: …" form), so the answer's
      // own record can decide like a typed prompt's (below).
      answerKey = d.toolUseResult && typeof d.toolUseResult === 'object' ? classifierAnswerTexts({ tool_response: d.toolUseResult }) : [];
      continue;
    }
    if (msg.role === 'user') {
      // Only a prompt the operator typed is the operator's word (turn-kind.cjs operatorPrompt). A user record with
      // isMeta is the harness's or another agent's text: a loaded skill (2026-10-19, "then" in session-close), a Stop
      // hook's feedback, an image note, and the instruction /goal writes ("Briefly acknowledge the goal, then
      // immediately start …"), which held every push of two sessions (macOS instance, 2026-11-27/28). Measured
      // 2026-12-08 on the macOS instance over 1360 transcripts (Claude Code 2.1.205-2.1.339): 9422 isMeta user records
      // without a source tool, a peer or a timer origin, 0 of them with a text the operator typed in the same
      // transcript; a message typed mid-turn arrives as a queued_command (handled above).
      // The /goal frame is harness text (never the operator's word, above), but it opens a turn that names no
      // condition: an earlier typed condition does not carry past it. It arrives as an isMeta record, which
      // operatorPrompt skips, so it is read from the record's own text before that filter - but only from a harness
      // record (isMeta, no source tool, no peer or timer origin): a sub-agent hand-back or a loaded skill whose text
      // begins with that sentence is not the frame and ends no condition (train review 2026-12-09).
      const harness = d.isMeta === true && !isAgentOrigin(d) && !isSkillExpansion(d);
      const raw = !harness ? '' : typeof msg.content === 'string' ? msg.content
        : (Array.isArray(msg.content) ? msg.content.filter((b) => b && b.type === 'text').map((b) => b.text || '').join('\n') : '');
      if (/^A session-scoped Stop hook is now active with condition:/.test(raw)) { operator = ''; operatorAt = d.timestamp || ''; answerKey = null; texts = []; agents = 0; continue; }
      const t = operatorPrompt(d);
      if (t === null || HOOK_ECHO.test(t) || isNotification(t)) continue;
      operator = t; operatorAt = d.timestamp || ''; answerKey = null; texts = []; agents = 0;   // a new turn starts here
      continue;
    }
    if (msg.role === 'assistant' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (!b) continue;
        if (b.type === 'text' && b.text) texts.push(b.text);
        if (b.type === 'tool_use' && b.name === 'Agent') agents++;
        if (b.type === 'tool_use' && b.input) {
          const inner = (v) => (typeof v === 'string' ? [v] : v && typeof v === 'object' ? Object.values(v).flatMap(inner) : []);
          for (const s of inner(b.input)) if (/CONDITION-(?:MET|NONE):/.test(s)) texts.push(s);
        }
      }
    }
  }
  return { operator, operatorAt, answerKey, texts, agents, stop };
}

function deny(hit, why, cut) {
  process.stdout.write(JSON.stringify({
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        'CONDITIONAL-ORDER-GATE: the operator\'s last message binds the order to a condition, '
        + `and this call is ${why}.\n`
        // The classifier records only "condition: true", never the sentence: showing the message's first sentence
        // as the condition misled (macOS instance 2026-11-08 — "was willst du vorbereiten schon wieder?" shown, while the
        // condition was "in einigen tagen" two sentences later). Say where the reading came from instead.
        + (hit.classifier
          ? `The prompt classifier read a condition in that message (it records no sentence); message: "${hit.sentence.slice(0, 160)}"\n`
          : `Sentence: "${hit.sentence.slice(0, 160)}" (condition word: ${hit.word})\n`)
        + 'Write ONE line, then call again — either as a comment IN the call (`# CONDITION-NONE: …` in the command, a line in the prompt), or in the answer, letting that message end before the next call (its record lands only after it):\n'
        + '  CONDITION-MET: <the condition in the operator\'s words> — <evidence: where and when it was met>\n'
        + (cut ? '  CONDITION-NONE does not pass here: the message names the release itself. Not met yet: do not release, go on collecting, or ask the operator.\n'
          : '  CONDITION-NONE: <why this word is no condition here>\n')
        + 'Reads, edits, commits and a single agent stay free — they are how the condition gets checked. '
        + '(Example: "then run the audit", written while an answer is pending, means "after that answer", not "now".)',
    },
  }));
  hookExit(0);
}

process.stdin.on('end', () => {
  let input = {};
  try { input = JSON.parse(data); } catch (e) { return allow(); }
  const tool = String(input.tool_name || '');
  const ti = input.tool_input || {};
  let why = '';
  if (tool === 'Workflow') why = 'a workflow (an audit-sized run)';
  else if (tool === 'Agent') why = `agent number ${AGENT_THRESHOLD} or more in this turn`;
  else if ((tool === 'Bash' || tool === 'PowerShell') && typeof ti.command === 'string' && (EXTERNAL.test(ti.command) || ghExternal(ti.command, tool === 'PowerShell') || isGitPush(ti.command)
    || isSharedMemoryPush(ti.command, tool === 'PowerShell'))) {
    why = 'externally effective (it leaves the machine or starts a model run)';
  } else return allow();
  if (!input.transcript_path) return allow();

  const cwd = input.cwd || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  const release = actionClasses(cwd).release;
  const stops = waitRegex(cwd, true);
  let seen;
  try { seen = analyze(input.transcript_path, (s) => release.test(s) && stops.test(s)); } catch (e) { return allow(); }
  if (!seen.operator) return allow();
  // The call being judged is not in the transcript yet: it is agents + 1.
  if (tool === 'Agent' && seen.agents + 1 < AGENT_THRESHOLD) return allow();

  const isRelease = (tool === 'Bash' || tool === 'PowerShell') && CALL_CLASS.release(tool, ti.command.replace(/[\\`]\r?\n/g, ' '));
  if (isRelease && seen.stop) {
    if (MET.test(seen.texts.join('\n') + '\n' + ti.command)) return allow();
    return deny({ sentence: seen.stop, word: 'a stop on the release, in force until it is met' }, why, true);
  }
  const condition = buildRegex(cwd);
  // Every sentence with a condition word (Windows review of #1038): the first one decides an Agent or Workflow call;
  // a shell call is released only when none of them is about it (below).
  const hits = [];
  // Pasted text is not the operator's order (turn-kind.cjs operatorWords, 2026-10-28: the "then" of a
  // pasted trading plan held every push of a session); a prompt that is only a paste names no condition.
  for (const s of sentences(stripQuoted(operatorWords(seen.operator)))) {
    const m = s.match(condition);
    if (m) hits.push({ sentence: s, word: m[0] });
  }
  let hit = hits[0] || null;
  // A classifier record of THIS prompt decides, in both directions; the words decide only without one (operator
  // decision 2026-11-26, question tool: "Ja, erst messen, dann bauen"). Measured the same day on the macOS instance,
  // 5730 records: the words read a condition 794 times, the model agreed 172 times; blind hand judgement of 40
  // disagreements: words-only 0 of 20 real conditions, model-only 9 of 20. Before, the model could only add a hold
  // (2026-10-30: "after #217 and #195" in the operator's language passed the word list), and 82 of 115 holds in 14
  // days were passed by marker.
  // Waive only on the record of exactly this prompt (intentExact); a hold may come from the looser match (intentFor).
  // A question-tool answer is read against the classifier's answer records (mode "answer", the same model call on
  // PostToolUse) and their text form; a typed prompt against the prompt records. Before (macOS instance 2026-12-06), an
  // answer was matched against prompt records only and never found its own: the words alone decided it.
  const answer = seen.answerKey !== null && seen.answerKey !== undefined;
  const list = intents(input.transcript_path, cwd, answer ? 'answer' : 'hook');
  // Each answer of a dialog has its record: one that reads a condition holds; waived only when every answer's own record
  // reads none.
  const keys = (answer ? seen.answerKey : [seen.operator]).filter(Boolean);
  const owns = keys.map((k) => intentExact(list, seen.operatorAt, k));
  const bind = owns.filter((o) => o && o.condition === true);
  const own = bind.length ? { condition: true, condition_action: bind.every((o) => Array.isArray(o.condition_action)) ? bind.flatMap((o) => o.condition_action) : null }
    : owns.length && owns.every(Boolean) ? owns[0] : null;
  if (own && own.condition !== true && owns.every((o) => o.condition === false)) return allow();
  const intent = own || keys.map((k) => intentFor(list, seen.operatorAt, k)).find((o) => o && o.condition === true) || null;
  if (intent && intent.condition === true && !hit) {
    hit = { sentence: stripQuoted(seen.operator).replace(/\s+/g, ' ').trim(), word: 'the prompt classifier read a condition', classifier: true };
  }
  if (!hit) return allow();
  // shell calls only: an agent run or a workflow is held as before (its cost is the model run, not the target)
  if (tool === 'Bash' || tool === 'PowerShell') {
    // The steps the condition holds back, read by the classifier for exactly this prompt (`condition_action`, #988): a
    // call in none of them is not the step the condition binds, whichever reader found the condition. Replay 2026-12-12,
    // macOS instance, 50 holds in 14 days: 38 passed by CONDITION-NONE; the condition bound a session close, a train
    // cut, a test, a ledger line - and the gate held a shared-memory or brain push. The word path could not see it:
    // a classifier hit skipped the action-class test, and a sentence naming no class word held every call. An empty
    // list with a condition is the model's "the held step is none of these"; a record without the list (an older
    // classifier, a model that left it out: `null`) leaves the words in charge.
    const bound = own && own.condition === true && Array.isArray(own.condition_action) ? own.condition_action : null;
    // The list releases only a call no condition sentence is about: a model slip cannot release the very step a
    // sentence names ("once CI is green, push it" with a list ["merge"]; Windows review of #1021), also behind a
    // particle sentence, nor any step while a sentence says to wait (#1038's two rules; deep review of e654e413).
    // Without a word hit only the action words of the whole message are read: a wait word somewhere in it is not the
    // condition (replay 2026-12-17: that reading would have brought back a hold passed by CONDITION-NONE, no real one).
    if (bound) {
      const cls = actionClasses(cwd);
      const worded = Object.keys(cls).filter((k) => cls[k].test(hit.sentence));
      const unnamed = hits.length ? hits.every((h) => otherAction(h.sentence, tool, String(ti.command), cwd, false))
        : !worded.length || outside(worded, tool, String(ti.command));
      if (unnamed && outside(bound, tool, String(ti.command))) return allow();
    } else if (!hit.classifier) {
      // every condition sentence is read (#1038): the call is held by the first one it does not stand outside of
      // the looser record confirms too: it only adds a hold, and without any condition word it already held (above)
      const confirmed = !!(intent && intent.condition === true);
      const held = hits.filter((h) => !otherAction(h.sentence, tool, String(ti.command), cwd, confirmed));
      if (!held.length) return allow();
      hit = held[0];
    }
  }
  // The line may also stand in the call itself (a `# CONDITION-NONE: …` comment in the command,
  // a line in an agent's prompt): the hook always sees its own input, while a text written in
  // the same response as the call reached the transcript as `thinking` (2.1.303, 2026-10-19) or
  // not at all (2026-10-21, both Windows) — the way out could not be taken.
  // Nested values count too: a saved workflow is called by `name` with an `args` OBJECT, so a string-only read left a
  // named Workflow call no field for the line (macOS instance 2026-11-02: four refusals — the line written in the
  // answer reached the transcript as no text block, and once in `args` the hook did not read it).
  const strings = (v) => (typeof v === 'string' ? [v]
    : v && typeof v === 'object' ? Object.values(v).flatMap(strings) : []);
  const call = strings(ti).join('\n');
  const turn = seen.texts.join('\n') + '\n' + call;
  if (MET.test(turn)) return allow();
  // the classifier names no sentence, so the whole message is read then; a word hit has its own sentences
  const said = intent && intent.condition === true ? stripQuoted(seen.operator) : hits.map((h) => h.sentence).join('\n');
  const cut = isRelease && release.test(said);
  if (!cut && NONE.test(turn)) return allow();
  deny(hit, why, cut);
});
