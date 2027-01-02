#!/usr/bin/env node
/**
 * agent-model-gate — a spawned agent names its model class and why (PreToolUse on Agent). A RECORD, not a hold.
 *
 * Mode (audit-audit 2026-12-14, AA-27, design change, said in the PR): it first DENIED a spawn whose Model line was
 * missing, disagreed with the call or gave no reason. Measured over the history: 72 % of spawns on the top class,
 * 37 % reasons that were formulas - the hold made the line appear, not the choice better. It now never denies: every
 * Agent call (a fork excepted) leaves one line in agent-spawns.jsonl, a flaw as `flaw`, and the session gets the flaw
 * as a note. `scripts/run-price.py` reads the record and reports the fit of class to task per agent type.
 *
 * WHY: `rules/intelligence.md`, Model Routing, says "Before EVERY agent spawn … evaluate the model class …
 * inheriting counts as a choice". Nothing carried it: measured 2026-11-23 on a macOS instance, the only hook on an
 * Agent call was the conditional-order gate, which reads the operator's condition words, not the model. A session
 * had just started ten agents with a deliberate split (six readers on a small model, four judging ones on the
 * session model) and the operator asked whether that deliberation is anchored anywhere - it stood in the session's
 * reasoning and nowhere a reader could find it. Ordered by that operator as a normal core change.
 *
 * What it asks of an Agent call: one line in the prompt
 *     Model: <haiku|sonnet|opus|fable|inherit> — <why this class for this task>
 * Every such line is read and the one naming the call's class counts: a brief may quote another (the review form
 * asks the agent to return `Model: <family>`). The `model` parameter counts by family (`claude-sonnet-4-5` = sonnet).
 * - no such line: flaw, with the rule in one sentence;
 * - the line names another class than the call's `model` parameter (or names a class while the call inherits, or
 *   says inherit while the call sets one): flaw - the reason and the call say the same thing;
 * - a reason shorter than MIN_WHY characters ("ok", "n/a"): flaw.
 * Not asked: `subagent_type: "fork"` (a fork always runs on the parent's model, the parameter is ignored).
 * What it records: one line per spawn, in <project>/.claude-state/agent-spawns.jsonl (`model` = the class the line
 * states, `called` = the call's raw model word, `ran` = the class the spawn runs on, agent type, the reason, `flaw`
 * when the line was missing or wrong, `call` = the call id, by which run-price.py finds the agent's transcript and
 * with it the model that ran: this line is written before the start and cannot know what `inherit` becomes) - calls without a session id (fixtures) write nothing. The line is written at
 * PreToolUse, before the call runs: a spawn another PreToolUse hook then refuses (an instance gate, a later hold) is
 * still recorded, so a refusal plus its re-issue leaves two lines for one spawn - the record counts attempts.
 *
 * EFFORT (operator order 2026-12-31): the same line names the reasoning effort, `Model: opus, effort high — <why>`, and
 * the call sets the same `effort` parameter. Why: measured that day on a macOS instance, 1123 of 1124 agents on the
 * current models had run at `medium`, high-risk reviews included - nobody had chosen it, it is the model's default.
 * effortNote() says so when the line names no level, when line and call differ, and when a checking brief that names
 * its risk (`Risk: high`, "high-risk") asks for less than pr-risk.json `effort`. A note like the rest, written to the
 * record as `effort` (the call's level) and `effort_flaw`; `effort inherit` is a choice (an older harness has no such
 * parameter). The level that RAN stands in the agent's transcript; run-price.py reads it there.
 *
 * It checks that a choice was written down and agrees with the call. Whether the choice is RIGHT is a judgment;
 * the record is what a review reads for that. Class names come from pr-risk.json `tiers` (one list with the
 * content-review gate). Fails open on unreadable input.
 * Not seen (Windows review of #653, derived from the hook matcher): a spawn the Workflow runtime makes (`agent()` in a
 * workflow script) is no Agent tool call, so it never reaches this gate and leaves no record; a workflow names its
 * model per stage in the script (`args.models`), which a review reads there.
 */
'use strict';
const fs = require('fs');
const path = require('path');

const MIN_WHY = 12;
// an agent whose result is findings, by the words of its reason (run-price.py CHECKING reads the same ones)
const CHECKING = /\b(judge|judging|verify|verifying|verification|review|reviewing|audit|auditing|adversarial|refut\w+|fresh[- ]eyes|(?:deep|second)[- ]read)\b/i;
// a brief that only quotes the review's return form (`Model: <id>`) has no line of its own (review of #653, round two)
const QUOTED = 'A quoted return-form line without a reason does not count - add your own line:';

const EFFORT_AT = /^effort[ \t:=]*([a-z]+)\b[ \t]*[-—–:,;)]*[ \t]*/i;   // right behind the class: "opus, effort high — why"

function riskData() {
  try { return JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'pr-risk.json'), 'utf8')); } catch (e) { return {}; }
}
function tiers() { return riskData().tiers || ['haiku', 'sonnet', 'opus', 'fable']; }

/** The class a model word or a `model` parameter names: a full id or a variant counts by its family
 * (`claude-sonnet-4-5`, `sonnet[1m]`, `Sonnet` -> sonnet), empty or "inherit" -> inherit, anything else -> null.
 * Same matching by family as content-review-gate. */
function classOf(word, classes) {
  const w = String(word || '').toLowerCase().trim();
  if (!w || w === 'inherit') return 'inherit';
  return classes.find((c) => w.includes(c)) || null;
}

/** Every Model line of the prompt as { cls, why, word }. A brief may QUOTE another Model line before its own one
 * (the review form of docs/content-review.md asks the agent to return `Model: <family>`), so no single line is
 * "the" line: judge() takes the one that names the call's class. */
function modelLines(prompt, classes) {
  // a list item (`-`, `*`, `1.`), a quote (`>`) and markdown bold (`**Model:**`) are the same line (review of #653, round two)
  const re = /^[ \t>*-]*(?:\d+[.)][ \t]+)?[ \t>*-]*Model(?:[ \t]+choice)?\**:\**[ \t]*([A-Za-z][\w.\-[\]]*)[ \t]*(?:\d[\d.]*[ \t]*|\((?![^)\n]*effort)[^)\n]*\)[ \t]*(?=,[ \t]*effort[ \t:=]*[a-z]+\b[ \t]*[-—–:,;]))?(?:[-—–:,(][ \t]*)?(.*)$/gim;
  const out = [];
  for (let m; (m = re.exec(String(prompt || ''))) !== null;) {
    const e = EFFORT_AT.exec(m[2]);
    out.push({ cls: classOf(m[1], classes), why: (e ? m[2].slice(e[0].length) : m[2]).replace(/[)\s]+$/, '').trim(), word: m[1], effort: e ? e[1].toLowerCase() : null });
  }
  return out;
}

/** A checking agent whose brief never asks for the count: a note (AA-30, 2026-12-21: 61 review runs in eight days, no
 * finding count in one of them, so no check could say what a finding costs). No flaw - the Model line may be right. */
function countNote(input, why) {
  const p = String(input && input.tool_input && input.tool_input.prompt || '');
  if (!CHECKING.test(why || '') || /findings[*`]*:[*`]*[ \t]*(?:<|\d|n\b)/i.test(p)) return '';   // the asked form, not "list the findings: one per line"
  return 'this agent checks something, but its brief asks for no count. End such a brief with: "Last line of your report: findings: <n>" - run-price.py counts it. For the running agent, count its findings yourself.';
}

/** The effort half of the line against the call: a note text or ''. `line` = the Model line judge() counted. */
function effortNote(input, line) {
  const data = riskData();
  const levels = data.efforts || ['low', 'medium', 'high', 'xhigh', 'max'];
  const ti = input.tool_input;
  const called = String(ti.effort || 'inherit').toLowerCase();
  const form = `Model: ${line.word}, effort <${levels.join('|')}|inherit> — <why>`;
  if (!line.effort) return `the model line names no effort. Unset, the agent runs at its model's default, whatever the task needs (rules/intelligence.md, Model Routing) - choose it and set the call's effort parameter to the same level:\n  ${form}`;
  if (line.effort !== 'inherit' && !levels.includes(line.effort)) return `the model line names effort "${line.effort}", which is no level.\n  ${form}`;
  if (line.effort !== called) return `the model line says effort ${line.effort}, the call ${called === 'inherit' ? 'sets none' : 'sets ' + called}. Line and call say the same level.`;
  if (!CHECKING.test(line.why)) return '';
  // the risk the brief itself names: the higher of the line's own reason ("review of a high-risk change" above a quoted
  // `Risk: medium`, deep read of #1344) and an explicit `Risk: <level>`, whose highest one counts, a brief may quote the scale.
  // The words "high-risk" elsewhere only where neither says it ("it touches no high-risk file", Windows review of #1344)
  const p = String(ti.prompt || '');
  const named = (pre, post) => ['high', 'medium', 'low'].find((r) => new RegExp(`${pre}${r}${post}`, 'im').test(p));
  const words = (t) => ['high', 'medium', 'low'].find((r) => new RegExp(`\\b${r}[- ]risk\\b`, 'i').test(t));
  // without a sign between them only at the start of a line, in brackets or in a table: "Is the risk high enough to hold?"
  // states nothing (Windows review of #1344)
  const stated = [named('(?:^|[\\s(>*`"\'\\[|-])Risk(?: level)?[*`]*[ \\t]*[-:=][ \\t]*[*`"]*[ \\t]*', '\\b(?!\\|)'),
    named('(?:^[ \\t>*`"\'|-]*|[(\\[|])[*`]*Risk(?: level)?[*`]*[ \\t]*[*`"]*[ \\t]*', '\\b(?!\\|)')];
  const risk = ['high', 'medium', 'low'].find((r) => stated.includes(r) || r === words(line.why)) || words(p);
  const least = risk && data.effort && data.effort[risk] && data.effort[risk].review;
  if (!least || levels.indexOf(called) >= levels.indexOf(least)) return '';
  return `a ${risk}-risk review runs at effort ${least} or above (pr-risk.json, effort), this call ${called === 'inherit' ? 'sets none' : 'sets ' + called}.`;
}

/** null = nothing to say; else the flaw text (a note, never a hold). `out` gets the record of every judged spawn. */
function judge(input, out) {
  if (!input || input.tool_name !== 'Agent') return null;
  const ti = input.tool_input;
  if (!ti || typeof ti !== 'object') return null; // unreadable input fails open, as the header says
  if (String(ti.subagent_type || '').toLowerCase() === 'fork') return null;
  const classes = tiers();
  const called = classOf(ti.model, classes);
  const callWord = ti.model ? String(ti.model) : 'inherit';
  const lines = modelLines(ti.prompt, classes);
  const first = lines.find((l) => l.cls) || lines[0];
  // `ran` = the class the spawn runs on (the call's, as a class), `model` = the class its line states: the reader
  // fits on `ran` (review of #1087: a disagreeing or inherit row was fitted on a class that did not run)
  if (out) Object.assign(out, { model: first && first.cls || null, called: callWord, ran: called, effort: String(ti.effort || 'inherit').toLowerCase(), type: String(ti.subagent_type || 'general-purpose'), why: first ? first.why.slice(0, 300) : '' });
  const form = `Model: <${classes.join('|')}|inherit> — <why this class for this task>`;
  if (!lines.length) return `the agent's prompt carries no model line. Every spawn names its model class and why (rules/intelligence.md, Model Routing: "inheriting counts as a choice") - add one line to the prompt:\n  ${form}\nThis call: model ${callWord}.`;
  if (!called) return `the call's model "${callWord}" names no model class (${classes.join(', ')}, inherit) - set the model parameter to a class.`;
  // among the lines of the call's class, the first with a reason: a high-risk review brief quotes a bare
  // `Model: fable` of the SAME class ahead of its own line (re-review of #653, 2026-11-25)
  const line = lines.find((l) => l.cls === called && l.why.length >= MIN_WHY) || lines.find((l) => l.cls === called);
  if (!line) {
    const named = lines.filter((l) => l.cls);
    if (!named.length) return `the model line names "${lines[0].word}", which is no model class (${classes.join(', ')}, inherit).\n  ${form}`;
    const quoted = named.every((l) => l.why.length < MIN_WHY) ? `\n${QUOTED}\n  ${form}` : '';
    return `the model line says ${named.map((l) => l.cls).join(', ')}, the call ${called === 'inherit' ? 'sets no model (it inherits the session\'s)' : 'sets model ' + called}. Reason and call say the same thing - change one of them (every Model line is read; the one naming the call's class counts).${quoted}`;
  }
  // the quoted-line hint only for a bare line (no reason at all); a reason that is merely too short gets the form alone
  // (review of #653, Windows instance 2026-11-28: "Model: opus - judging" was told it was a quoted line)
  if (line.why.length < MIN_WHY) return `the model line gives no reason ("${line.why}"). Say why ${line.cls} fits THIS task: reading and collecting, or judging, verifying, writing.\n${line.why ? '' : `${QUOTED}\n`}  ${form}`;
  if (out) {
    Object.assign(out, { model: line.cls, why: line.why.slice(0, 300) });
    const note = effortNote(input, line);
    if (note) out.effort_flaw = note.split('\n')[0].slice(0, 200);
    Object.defineProperty(out, 'effortNote', { value: note });   // for main(), not for the record
  }
  return null;
}

function main(raw) {
  let input;
  try { input = JSON.parse(String(raw).replace(new RegExp('^' + String.fromCharCode(0xFEFF)), '')); } catch (e) { return ''; } // a BOM must not make a flawed call pass unnoted
  const rec = {};
  let flaw;
  try { flaw = judge(input, rec); } catch (e) { return ''; }
  if (flaw) rec.flaw = flaw.split('\n')[0].slice(0, 200);
  if (rec.called && input.session_id) {
    try {
      const dir = path.join(process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd(), '.claude-state');
      fs.mkdirSync(dir, { recursive: true });
      fs.appendFileSync(path.join(dir, 'agent-spawns.jsonl'), JSON.stringify({ at: new Date().toISOString(), session: input.session_id, agent: input.agent_id || null, call: input.tool_use_id || null, ...rec }) + '\n');
    } catch (e) { /* the record is no reason to hold a spawn */ }
  }
  // a note, never a hold: the spawn goes on
  const note = [flaw, rec.effortNote, rec.called ? countNote(input, rec.why) : ''].filter(Boolean).join('\n');
  return note ? JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', additionalContext: 'AGENT-MODEL (note, the spawn goes on): ' + note } }) : '';
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => { const o = main(raw); if (o) process.stdout.write(o); });
}
module.exports = { judge, modelLines, classOf, effortNote };
