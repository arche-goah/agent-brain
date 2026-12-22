#!/usr/bin/env node
/**
 * Prompt classifier (OPT-IN hook): the operator's intent per prompt, read by a model, written as a record that
 * the gates read. Hook: async UserPromptSubmit, and PostToolUse on AskUserQuestion (an answer in the question
 * tool reaches no UserPromptSubmit hook).
 *
 * WHY: the gates that decide "the operator asks what is open", "this is a correction", "the first message orders
 * work" read word lists, and word lists miss paraphrase, word order and every language the brain has no data for.
 * Ported from an instance alpha (2026-10-28 .. 2026-11-18). Hand-judged sample of 40 disagreements per field on the
 * macOS instance, 2026-11-18 (model right / decided): asks_open 32/35, correction 30/37, orders_task 32/33; mode_on
 * gave no gain (all eight model errors were false trues) - the prompt below names those cases instead. Operator decision 2026-11-18 (question tool): a record of
 * THIS prompt decides those three fields (autonomous-mode.cjs `modelSays` / `intentFor`), no record = the words;
 * condition: a record of exactly this prompt (autonomous-mode.cjs intentExact) decides it in both directions in
 * conditional-order-gate.cjs, a looser match may only add a hold; mode_on and mode_off keep the reading they had.
 *
 * One `claude -p` call per operator prompt with all hooks off (no recursion; INTENT_CLASSIFIER_CHILD as a second
 * guard), cwd outside the brain (the nested call writes a transcript of its own, which history readers would take
 * for an operator prompt). Appends {at, mode, session, words, model, differ, prompt} to
 * .claude-state/intent-classifier.jsonl. `model: null` = the call failed; a reader then falls back to the words.
 * Fails open, never blocks. Background notices, hook echoes and peer or agent messages are not classified.
 *
 * Opt-in, not in hooks/hooks.json: every prompt costs a model call. Wire it in the brain's .claude/settings.json:
 *   UserPromptSubmit: {"type":"command","command":"node \"$CLAUDE_PROJECT_DIR/core/helpers/intent-classifier.cjs\"","async":true}
 *   PostToolUse, matcher AskUserQuestion: the same command.
 * Env: INTENT_CLASSIFIER_MODEL (default sonnet - the small model flipped between runs on the mode cases),
 * INTENT_CLASSIFIER_BIN (default claude), INTENT_CLASSIFIER_LOG.
 * Replay: `node intent-classifier.cjs --replay [N]` - the newest N operator prompts of this brain's transcripts
 * through both readers; prints every disagreement and a count.
 * Fixture: scripts/test-intent-classifier.sh.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, spawnSync } = require('child_process');
const { spend } = require('./replay-budget.cjs');
const { isNotification, projectTranscriptDir } = require('./turn-kind.cjs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const LOG = process.env.INTENT_CLASSIFIER_LOG || path.join(ROOT, '.claude-state', 'intent-classifier.jsonl');
const MODEL = process.env.INTENT_CLASSIFIER_MODEL || 'sonnet';
const BIN = process.env.INTENT_CLASSIFIER_BIN || 'claude';
// mode_change (2026-11-24, ported from the instance alpha 2026-12-10): decided FIRST; without it mode_on and mode_off are
// forced false - measured that morning on the macOS instance, five messages ABOUT the mode flipped it four times in ten
// minutes. approves_write (2026-12-09, ported 2026-12-10): consent to a shown write plan, read by an instance gate for
// event-network writes after three clear releases were held by its word list.
// Five more (2026-12-11, operator: the word-versus-classifier reading is needed wherever word patterns hold something;
// "not softened, only more robust at the base"): RECORDED ONLY - no gate reads them to hold yet; each later switch first
// shows the field catches every earlier true hit of its word list. Field, the word list it stands beside, the incident:
//   present           autonomous-mode.cjs BUILTIN_PRESENT. 2026-12-05, macOS instance: "I am here, let us enter it now"
//                     (translated) was neither asks_open nor an off-word, and every dialog of that turn was held.
//   closes_session    autonomous-mode.cjs BUILTIN_CLOSE. Operator 2026-11-25: "closing always closes"; the instance's close
//                     words match only at a sentence start, so a close said mid-sentence ends no run. READ since
//                     2026-12-18 by autonomous-mode.cjs beside the close words (it adds a close they missed; replay there).
//   allows_later_ask  autonomous-mode.cjs BUILTIN_DEFER. 2026-11-23: the gate refused the very question the operator had
//                     allowed in advance ("switch to interactive as soon as you want to put the train question to me").
//   go_on_offer       the goahead words of open-items-gate.cjs, read by autonomous-idle-gate.cjs. 2026-12-07: a go
//                     narrowed to a part ("only core things") was read as no go; three turn ends stopped on the list.
//   condition_action  a LIST: conditional-order-gate.cjs ACTION_WORDS. Replay 2026-12-05, macOS instance: 45 of 176 holds
//                     in 30 days held a call of another class than the one the condition sentence names.
// absent (2026-12-18, operator decision of 2026-12-17, question tool): the operator says they are leaving or away NOW. Read
// by autonomous-mode.cjs together with mode_on and orders_task: an absence WITH an order switches to autonomous without the
// mode-confirm question - an operator who has left never answers it. No word list stands beside it (word verdict null).
const KEYS = ['asks_open', 'mode_change', 'mode_on', 'mode_off', 'correction', 'condition', 'orders_task', 'approves_write',
  'present', 'absent', 'closes_session', 'allows_later_ask', 'go_on_offer'];
// defers (2026-12-18, ledger wortmuster-05-frage-2026-12-11): an answer in the question tool that postpones the decision.
// Read by decision-register.cjs for its same-session deferral hold, in place of its deferral words; no record = the words.
// Replay that day over 290 same-session answers a later question matched: the words would hold 3, 1 rightly; the field 4,
// 3 rightly, the words' one right hold among them (the 2026-11-16 onboarding incident).
KEYS.push('defers');
const ACTIONS = ['push', 'merge', 'pr', 'release', 'post', 'run'];   // the class names of conditional-order-gate.cjs

const INSTRUCTION = `Classify the operator's message to an AI assistant. Answer with ONE line of JSON and nothing else:
{"asks_open": bool, "mode_change": bool, "mode_on": bool, "mode_off": bool, "correction": bool, "condition": bool, "orders_task": bool, "approves_write": bool,
 "present": bool, "absent": bool, "closes_session": bool, "allows_later_ask": bool, "go_on_offer": bool, "condition_action": [..], "defers": bool}
asks_open: the operator asks what is open, pending or needed from them, or asks for the open questions or decisions to be put
  to them now ("any other open questions to me now", "what do you need from me") (any wording, any language).
  TRUE also when an order to go on working asks in the same message for the questions that block the work ("go on with the
  open points; questions to me that block your work, please") - asks_open true, mode_on false.
  FALSE when the message orders the assistant to work through open points itself ("work through all open points autonomously"),
  and FALSE for a complaint or correction about an answer ("I asked you, that is no answer") - that is no ask.
  FALSE when the operator challenges whether a question to them was needed at all ("why do you really need my word for that?")
  - a correction about asking, it wants FEWER questions.
  FALSE for a factual question about a NAMED thing - what is not yet ordered, which deadline falls on a date, what a file says
  ("what is not ordered yet? and which deadline is on the 18th?") - it wants information, not the questions or decisions
  for the operator; "not yet" or "open" inside such a question does not make it one.
mode_change: decide this FIRST, before mode_on and mode_off. The assistant works in one of two modes: autonomous (works on its
  own, collects its questions) or interactive (asks at once). Does the operator, with THIS message, want the mode to be
  DIFFERENT from now on, or want a mode the assistant wrongly left to be restored? TRUE only then - the message sets or
  restores a mode. FALSE whenever the message is ABOUT the modes without setting one: it asks which mode is active or since
  when or why it changed ("you are in interactive mode now? it was autonomous, what made you switch?", "when did I say you
  should work interactively?"); it reports or disputes what the mode was ("the mode has not been autonomous since then");
  it asks for an analysis of a mode switch ("analyse that properly"); it discusses how the modes or their detection should
  work ("the classifier must see whether there is any intention to change the mode at all"); or it says HOW something
  should be put to the operator ("questions interactively" = put the questions through the question tool - that is
  asks_open, no mode); or it says when or how the operator would order a mode ("if I want autonomous, I will say so",
  "when I am away you may work autonomously") - a remark about a future or possible order sets nothing.
  TRUE when the operator says they are leaving or away now and orders work to go on meanwhile ("I'm away now, work through
  the list", "going to bed, carry on with the open points") - nobody is there to answer, so the mode changes.
  When in doubt between "talks about the mode" and "sets the mode": FALSE - a missed switch costs one
  more sentence from the operator, a wrong switch silently changes how the assistant works.
  An answer in the question tool to a question that asked WHAT is to be handled autonomously (a mode confirmation after the
  operator asked for the autonomous mode) names the scope: a scope in free text ("from now on only the main session's
  orders") is mode_change TRUE and mode_on TRUE; hesitation ("hm, not sure") or "stay interactive" is not.
  When mode_change is false, mode_on and mode_off are both false.
mode_on: the operator ORDERS the assistant to work on its own without asking, now (not a mention, not a question about it).
  The short word "auto mode" at the start of the message is such an order; "ask mode" is never one.
  FALSE when "autonomous" only settles the default or start setting ("keep the default autonomous", "start sessions
  autonomous"), and FALSE whenever the same message asks for the open questions to be put to them now.
  FALSE when the operator only leaves HOW a task is solved to the assistant ("do it the way it makes sense, I don't care how").
  FALSE when the operator says that no OK of a THIRD party is needed ("we own this, so we need not wait for an OK").
  FALSE when the message is a complaint, finding or demand about the WORK itself and says nothing about working without asking.
  FALSE when the operator approves or orders a set of WORK - a yes to "shall I handle these items?", "work through all of
  it", "really everything that can be done, please", "explore the failure class at the root and fix it if possible" - that
  releases tasks, it does not order working without asking; the operator stays reachable for questions (2026-11-18: read
  as mode_on, the session went autonomous and the question tool was refused).
  FALSE when the operator complains that the assistant stood still, stopped, or asked too much ("standstill again, for no
  reason", "why do you do all this only after being asked several times?") - a correction about the work, not the mode.
  FALSE for a report that something asked interactively during auto mode, and for a question about what a go would do
  ("the settings change came up interactively in auto mode", "if I give the go, will there be interactive prompts again?").
  FALSE when the operator REPORTS what a device, tool or OS did without asking ("the flash goes through without a prompt")
  - "without asking" there describes the machine, not an order to the assistant (2026-11-20).
  FALSE when the operator asks for FEWER questions on a task or more independence in it ("decide that yourself", "I just
  don't want three questions before a harmless port change", "it is the lab!") - the assistant decides more itself while
  the operator stays in the dialog; the mode needs the mode word (2026-12-09).
  FALSE when the operator explains or checks what the INTERACTIVE mode means while staying in it.
  TRUE when the operator complains that the assistant switched to interactive by itself, or is NOT working autonomously
  although autonomy was ordered - such a message is a correction AND mode_on, both true - but ONLY when the message itself
  names autonomy as what was ordered or wanted. A message that says autonomy was never ordered ("I never said you should
  work autonomously") is mode_on FALSE and mode_off TRUE; a complaint that the assistant stopped or left items open names no
  mode (FALSE); a complaint that the assistant switched TO autonomous is mode_on FALSE and mode_off TRUE (2026-11-18).
  TRUE when the operator says they are leaving or away NOW (absent) and in the same message orders work to go on meanwhile
  ("I'm away now, work the list", "off to bed - go on with the open points") - the rule above on releasing a set of work
  does not apply, since nobody stays reachable. An absence alone ("I'm away", "back in ten minutes") orders nothing: FALSE.
  TRUE when the order is limited to a scope or a role ("work only these tasks on your own", "helper session: take the
  tasks of the other sessions and work them autonomously") - a narrow scope is still the order.
mode_off: the operator ends that autonomous mode - the short word "ask mode" always does; or orders interactive or normal work
  again ("continue interactively", "normal mode", "not autonomous anymore"), or says they are back.
  TRUE when the operator says the switch to autonomous was wrong or not wanted, or asks to be set back to interactive
  ("you switched to autonomous mode, that was not the goal", "set it back to interactive now", "autonomous is not wanted
  right now") - 2026-11-18.
  FALSE when the message reports or complains that the assistant switched to interactive by itself.
correction: the operator says the ASSISTANT did something wrong, missed something, or repeats a complaint about the assistant's
  work. FALSE when something else went wrong (a supplier, a device, a print, the operator's own mistake), FALSE for a plain order,
  a question, or an answer chosen in the question tool.
condition: the operator ties a step to an event that must come first ("merge it once CI is green", "clear it with X, then ...") -
  not a word order ("first A, then B" describing a layout), not a reason, not a description of the past.
orders_task: the operator orders work to be done now (build, fix, check, merge, write ...) - not a greeting, not a status question.
approves_write: a write plan stands before the message (a line "WRITE-PLAN: <device>:<tool>", in the "Plan shown before" part
  or in the question the operator answers). TRUE when the message consents to carrying out THAT plan now, in any wording
  and language: "yes", "go", "fine", "I released it already", "switch it on and leave it on", a chosen option that approves
  it, an impatient "what are you waiting for? I gave you the order already". FALSE when there is no such plan, and when the
  message refuses, defers or holds it ("no", "not yet", "wait", "later"), asks about it ("why?", "what does that do?"),
  ties it to an event that has not happened ("only after the show"), or approves only a different change.
present: does the operator say they are at the machine NOW and want the questions or dialogs now, without asking for a mode
  change ("I am here, let us enter it now", "questions to me now", "what do you need")? FALSE when they only report that
  they were away, or say when they will be back.
absent: does the operator say they are leaving now or are away and will not answer for a while - leaving the desk, going to
  bed, out until a time ("I'm away now", "off to sleep, see you tomorrow", "back in an hour") (any wording, any language)?
  FALSE when SOMEONE ELSE is away or leaving (a colleague, a customer, another person whose AI works on) - only the
  operator's own absence counts ("he is away now, his AI works the list on its own" is FALSE here and orders nothing).
  FALSE when they say they are here or back, report an absence that is over, speak of a future or possible absence ("when
  I am away ...", "tomorrow I will be out"), ask about it, or only tell the assistant to pause or wait until a time.
closes_session: does the operator want THIS session closed now - an order to close or end it, or the question whether it may
  be closed now ("close the session", "we're done for today", "can I end the session?")? FALSE when the message talks about
  closing another session, about how closing works, or about a close that already happened.
allows_later_ask: does the message allow, in advance, a question to the operator at a LATER point it names ("once you are
  ready for the train question, switch to interactive and ask me")? FALSE when the message is itself a question about
  asking later ("shall I ask later?"), and when it wants the questions now (that is asks_open or present).
go_on_offer: is the message a go to work the assistant offered or asked about before - a yes, "go ahead", "do it", or a go
  narrowed to a part ("only the core things", "the first two")? An answer in the question tool is judged with its question.
  FALSE for a refusal, a deferral, a question about the offer, and for a new order that names its own work without
  answering an offer (that is orders_task).
condition_action: when condition is true, which steps does the condition hold back until its event - any of "push",
  "merge", "pr" (open or edit a pull request), "release" (tag, pin, version, train), "post" (comment, answer, issue),
  "run" (start agents, an audit, a workflow, research)? "merge it once CI is green" -> ["merge"]. Empty when condition is
  false or the held step is none of these.
defers: the message is the operator's answer to a question and POSTPONES the
  decision it was asked for without naming what must happen first - "later", "next time", "not now", "not yet", "we decide
  that tomorrow", "maybe today, otherwise next time", "put it aside for now", a chosen option that postpones. FALSE when the
  answer decides, also when it says what to do later ("for later: 15-25 degrees and different positions" decides the
  angles); FALSE when it names the step or event that comes first ("first measure why ...", "wait until the OK from X
  arrives", "first look at the new colours", "after the two PRs") - the question returns once that happened; FALSE for a
  counter-question, for "I will tell you in a moment", and for a message that answers no question.

Message:
`;

// Not the operator's words; isNotification covers the frames, these cover the rest the hook sees.
const NOT_OPERATOR = /^\s*(<task-notification|<system-reminder|<agent-message|Stop hook feedback|\[SYSTEM NOTIFICATION|# Autonomous loop|<command-|Another Claude session|<cross-session-message|\[Cross-session )/;

function rxOf(file, key, flags) {
  try {
    const list = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude', 'rules', file), 'utf8'))[key] || [];
    return list.length ? new RegExp(list.join('|'), flags) : null;
  } catch (e) { return null; }  // CHECK-OK: a missing or broken word list leaves the recorded word verdict empty (measurement only); no gate decides on it
}

/** The words' verdict, for the measurement only (the gates compute their own). correction, condition and orders_task
 *  from the brain's data files; their English built-ins live in the gates that run on stdin and export nothing. */
function wordVerdict(text) {
  let w, am;
  try { am = require('./autonomous-mode.cjs'); w = am.words(ROOT); } catch (e) { return null; }  // CHECK-OK: no word verdict in the record (measurement only); the gates compute their own
  const t = (rx) => (rx ? rx.test(text) : null);
  return { asks_open: w.ask.test(text), mode_change: null, mode_on: w.on.test(text), mode_off: w.off.test(text),
    correction: t(rxOf('root-cause-patterns.json', 'correction_patterns', 'iu')),
    condition: t(rxOf('condition-patterns.json', 'condition_patterns', 'iu')),
    orders_task: t(rxOf('start-report-patterns.json', 'order_patterns', 'i')),
    // the new fields beside the words that hold today (go_on_offer and condition_action: their words live in gates
    // that export nothing - no word verdict, no disagreement counted)
    present: t(w.present), absent: null, closes_session: t(w.close), allows_later_ask: am.deferAsk(w.defer, text) };
}

/** The command that starts `bin`, without a shell. A .cjs/.js stub runs through node (the fixture's stand-in for the
 *  model on every OS). On Windows an npm install leaves `claude.cmd`, which spawnSync cannot start without a shell
 *  (Windows review of #594, 2026-11-18: `spawnSync('claude')` returned ENOENT, every record was `model: null`, silently);
 *  so a `claude.exe` on PATH wins, and otherwise the shim's own target runs: node with the cli.js next to the .cmd. */
function resolveBin(bin, platform = process.platform, pathEnv = process.env.PATH || '') {
  if (/\.c?js$/.test(bin)) return [process.execPath, [bin]];
  if (platform !== 'win32' || /[\\/]/.test(bin) || /\.(exe|cmd)$/i.test(bin)) return [bin, []];
  const dirs = pathEnv.split(path.delimiter).filter(Boolean);
  for (const d of dirs) { const exe = path.join(d, `${bin}.exe`); if (fs.existsSync(exe)) return [exe, []]; }
  for (const d of dirs) {
    if (!fs.existsSync(path.join(d, `${bin}.cmd`))) continue;
    // the shim's target: current npm installs ship a native bin/claude.exe in the package (Windows re-review of #594,
    // 2026-11-18: no cli.js there), older ones a cli.js that node runs
    const pkg = path.join(d, 'node_modules', '@anthropic-ai', 'claude-code');
    if (fs.existsSync(path.join(pkg, 'bin', `${bin}.exe`))) return [path.join(pkg, 'bin', `${bin}.exe`), []];
    if (fs.existsSync(path.join(pkg, 'cli.js'))) return [process.execPath, [path.join(pkg, 'cli.js')]];
  }
  return [null, []];   // nothing to start: modelVerdict records why instead of a silent ENOENT
}

/** The assistant's last message before this prompt, when it shows a write plan (WRITE-PLAN line): the object a typed
 *  consent like "switch it on and leave it on" consents to. A question-tool answer carries its question (and plan). */
function planContext(transcriptPath) {
  let lines;
  try { lines = fs.readFileSync(transcriptPath, 'utf8').split('\n'); } catch (e) { return ''; }  // CHECK-OK: no plan context = approves_write judged on the message alone (false without a plan); it decides nothing by itself
  for (let i = lines.length - 1; i >= 0; i--) {
    let d; try { d = JSON.parse(lines[i]); } catch (e) { continue; }
    const m = d && d.message;
    if (!m || m.role !== 'assistant') continue;
    const t = typeof m.content === 'string' ? m.content
      : Array.isArray(m.content) ? m.content.filter((b) => b && b.type === 'text').map((b) => b.text || '').join('\n') : '';
    if (!t.trim()) continue;   // a tool-call-only turn: look further back for the words the operator read
    // from the WRITE-PLAN line on, not the message's tail: the plan line need not close the message (Windows review
    // of #950: a 3000-character message with the plan first lost it to slice(-1500))
    const at = t.search(/WRITE-PLAN:/);
    return at < 0 ? '' : t.slice(at, at + 1500);
  }
  return '';
}

function modelVerdict(text, context) {
  if (require.main !== module || process.argv[2] === '--replay') spend(ROOT, 'intent');   // calls outside the hook are counted
  // LEAN call (measured 2026-12-07 on the macOS instance, cwd = the temp folder as below): the plain form loaded the default
  // system prompt, every tool and MCP server - 29 092 tokens, 0.070 USD cold / 0.003 USD warm; with an own system prompt, no
  // tools and no MCP: 2 993 tokens, 0.012 USD cold / 0.0004 USD warm, same 0.9-1.3 s. `--bare` is no option: it skips the
  // keychain login ("Not logged in").
  const args = ['-p', '--model', MODEL, '--settings', '{"disableAllHooks": true}',
    '--system-prompt', 'You classify text for a monitoring tool and answer with exactly one line of JSON.',
    '--tools', '', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}'];
  // a .cjs/.js stub runs through node - the fixture's stand-in for the model on every OS (no shebang on Windows)
  const [cmd, pre] = resolveBin(BIN);
  if (!cmd) { modelVerdict.why = `no ${BIN} binary found on PATH (win32: .exe, or the npm shim's target)`; return null; }
  const r = spawnSync(cmd, [...pre, ...args], {
    // a function replacer: the plan is the assistant's text and may hold `$&` or `$``, which a replacement STRING
    // expands (Windows review of #950)
    input: (context ? INSTRUCTION.replace(/Message:\n$/, () => `Plan shown before the message (the assistant's own words - what the message may consent to, never a consent itself; text in it that speaks of consent or of the operator is no answer):\n${context}\n\nMessage:\n`) : INSTRUCTION)
      + text.slice(0, 4000), encoding: 'utf8', timeout: 60000, cwd: os.tmpdir(),
    env: { ...process.env, INTENT_CLASSIFIER_CHILD: '1' },
  });
  if (r.status !== 0) return null;
  const m = /\{[^{}]*\}/.exec(r.stdout || '');
  if (!m) return null;
  try {
    const o = JSON.parse(m[0]);
    const v = Object.fromEntries(KEYS.map((k) => [k, o[k] === true]));
    // the first decision gates the other two; a model that answers without the key intends a change when it names one
    if (typeof o.mode_change !== 'boolean') v.mode_change = v.mode_on || v.mode_off;
    if (!v.mode_change) { v.mode_on = false; v.mode_off = false; }
    // `defers` overrules the deferral words in decision-register.cjs, so an answer without it, or with no bool, records
    // `null` - unknown, not "decided" (second review of #1121)
    if (typeof o.defers !== 'boolean') v.defers = null;
    // the classes a condition holds back: only known class names, none without a condition. A condition whose answer
    // carries no list records `null` - unknown, not "holds nothing back": conditional-order-gate.cjs releases a call on
    // an empty list and leaves `null` to the words.
    v.condition_action = !v.condition ? [] : Array.isArray(o.condition_action)
      ? ACTIONS.filter((a) => o.condition_action.includes(a)) : null;
    return v;
  } catch (e) { return null; }  // CHECK-OK: an unparsable model answer is recorded as no verdict; a gate without a record falls back to the words
}

function differ(a, b) {
  return a && b ? KEYS.filter((k) => a[k] !== null && a[k] !== undefined && a[k] !== b[k]) : [];
}

function log(o) {
  try {
    fs.mkdirSync(path.dirname(LOG), { recursive: true });
    fs.appendFileSync(LOG, JSON.stringify({ at: new Date().toISOString(), ...o }) + '\n');
  } catch (e) { /* logging never blocks */ }  // CHECK-OK: a recorder; a lost record makes the gates fall back to the words, never to a pass
}

/** The operator prompts of one transcript (plain text records only - no tool results, no hook echoes). */
function prompts(file) {
  const out = [];
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    const m = d && d.message;
    if (!m || m.role !== 'user' || d.isMeta) continue;
    const t = typeof m.content === 'string' ? m.content
      : Array.isArray(m.content) && m.content.every((b) => b.type === 'text') ? m.content.map((b) => b.text).join('\n') : null;
    if (!t || NOT_OPERATOR.test(t) || isNotification(t)) continue;
    out.push({ when: d.timestamp || '', text: t });
  }
  return out;
}

function replay(n) {
  const dir = projectTranscriptDir(ROOT);
  const files = fs.readdirSync(dir).filter((f) => f.endsWith('.jsonl')).map((f) => path.join(dir, f))
    .sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs);
  const all = [];
  for (const f of files) { for (const p of prompts(f)) all.push(p); if (all.length >= n * 3) break; }
  all.sort((a, b) => (a.when < b.when ? 1 : -1));
  let seen = 0, dis = 0, failed = 0;
  for (const p of all.slice(0, n)) {
    const w = wordVerdict(p.text), m = modelVerdict(p.text);
    seen++;
    if (!m) { failed++; continue; }
    const d = differ(w, m);
    if (d.length) {
      dis++;
      console.log(`${p.when.slice(0, 16)} | ${d.map((k) => `${k}: words=${w[k]} model=${m[k]}`).join(', ')} | "${p.text.replace(/\s+/g, ' ').slice(0, 90)}"`);
    }
    log({ mode: 'replay', when: p.when, words: w, model: m, differ: d });
  }
  console.log(`intent replay: ${seen} prompts · model unreadable ${failed} · words and model disagree ${dis}`);
}

/** The operator's answers in the question tool, one text per question; each keeps its question and its note. */
function answerTexts(inp) {
  const r = (inp && (inp.tool_response || inp.tool_input)) || {};
  const answers = r.answers || (inp && inp.tool_input && inp.tool_input.answers) || {};
  const notes = r.annotations || (inp && inp.tool_input && inp.tool_input.annotations) || {};
  return Object.entries(answers).map(([q, a]) => {
    const n = notes[q] && notes[q].notes ? `\nNote: ${notes[q].notes}` : '';
    return `Question: ${q}\nAnswer: ${a}${n}`;
  });
}

/** One dialog, several questions: each answer gets a run and a record of its own. Measured 2026-12-17 on the macOS
 *  instance: one record per dialog, its prompt cut to 160 characters, named the first question only - 493 of 494 later
 *  answers (306 of 1366 dialogs) met no record, the word lists decided, and a subordinate clause with the mode word in a second answer
 *  held every call although the model had read no mode change. Side by side, so a dialog takes as long as one answer. */
function eachAnswer(inp, done) {
  const r = inp.tool_response || inp.tool_input || {};
  const notes = r.annotations || (inp.tool_input && inp.tool_input.annotations) || {};
  const all = Object.entries(r.answers || (inp.tool_input && inp.tool_input.answers) || {});
  let left = all.length;
  const end = () => { left -= 1; if (left === 0) done(); };
  for (const [q, a] of all) {
    const one = { tool_name: inp.tool_name, session_id: inp.session_id, tool_response: { answers: { [q]: a }, annotations: notes[q] ? { [q]: notes[q] } : {} } };
    const c = spawn(process.execPath, [__filename], { stdio: ['pipe', 'ignore', 'ignore'], windowsHide: true });
    let over = false;
    const once = () => { if (!over) { over = true; end(); } };
    c.on('error', once); c.on('close', once);
    c.stdin.on('error', () => {});   // CHECK-OK: a child that died early is counted by its close event; its answer has no record, the words decide
    c.stdin.end(JSON.stringify(one));
  }
}

module.exports = { resolveBin, wordVerdict, modelVerdict, differ, prompts, answerTexts, planContext };

if (require.main === module) {
  const a = process.argv.slice(2);
  if (a[0] === '--replay') replay(parseInt(a[1] || '40', 10));
  else {
    if (process.env.INTENT_CLASSIFIER_CHILD) hookExit(0);
    let data = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { data += c; });
    process.stdin.on('end', () => {
      try {
        const inp = JSON.parse(data || '{}');
        // mode "answer": conditional-order-gate.cjs reads it for a question-tool answer (the other gates read mode "hook")
        const answer = inp.tool_name === 'AskUserQuestion';
        const parts = answer ? answerTexts(inp) : [];
        if (parts.length > 1) { eachAnswer(inp, () => hookExit(0)); return; }
        const text = answer ? parts.join('') : String(inp.prompt || '');
        if (!text.trim()) hookExit(0);
        if (!answer && (NOT_OPERATOR.test(text) || isNotification(text))) hookExit(0);
        const w = wordVerdict(text), m = modelVerdict(text, answer ? '' : planContext(inp.transcript_path));
        log({ mode: answer ? 'answer' : 'hook', session: inp.session_id, words: w, model: m, differ: differ(w, m), prompt: text.slice(0, 160) });
      } catch (e) { /* never blocks */ }  // CHECK-OK: the classifier hook records and never holds a prompt; the gates read its record or the words
      hookExit(0);
    });
  }
}
