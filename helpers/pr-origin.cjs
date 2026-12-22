/**
 * pr-origin.cjs - who wanted a PR and which model wrote it, checked at `gh pr create` by content-review-gate.cjs.
 *
 * WHY (operator 2026-11-23, translated): an AI may build and open pull requests nobody asked for, but "every PR must be
 * marked clearly: purely AI-autonomous, or ordered directly", with "a clear marking of the model that writes it", and
 * "there must be a clear switch that turns AI-autonomous PRs on and off, per instance". It ran as one instance's own hook
 * for four weeks (778 PRs recorded) and is here because the reading of the body and of the model already was.
 *
 * Asked only in a brain that has the switch file `.claude/rules/ai-prs.json` (template: templates/rules-instance/) -
 * no file, nothing asked. `scripts/pr-form.cjs body` writes the lines. The body then carries
 *   Origin: operator-ordered    the operator asked for this change
 *           operator-prompted   the operator pointed at the finding; the change is the AI's design
 *           ai-autonomous       nobody asked; the AI found the cause and builds the fix
 *   Model:  family and version of the model the caller runs on (measured from its transcript)
 * and an ai-autonomous one also the six sections of SECTIONS, so the review has the reasoning to read.
 *
 * The switch: `"autonomous_prs"` with any value but `"on"` holds ai-autonomous PRs only. Turning it off is free for every session. Turning it
 * back on is the operator's word (2026-11-24): `on_word` - the quoted words with their date - must then differ from
 * what it was at the switch-off. For that the switch is read on every shell call and what was seen is kept in
 * `.claude-state/ai-pr-switch.json`. A switch file that cannot be read counts as off.
 * ponytail: a session can invent the quote, as with every marker that asks for the operator's word.
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ORIGINS = ['operator-ordered', 'operator-prompted', 'ai-autonomous'];
const SECTIONS = ['Cause', 'Necessity', 'Alternatives', 'Risk', 'Tests', 'Reflection'];

/** The switch as it stands: null = this brain does not use it; else { off, reopened }. Keeps what it saw. */
function observe(root) {
  const cfg = path.join(root, '.claude', 'rules', 'ai-prs.json');
  const state = path.join(root, '.claude-state', 'ai-pr-switch.json');
  const read = (f) => { try { return JSON.parse(fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '')); } catch (e) { return null; } };   // CHECK-OK: null is told apart below - a switch file that cannot be read counts as off
  const st = read(state) || {};
  if (!fs.existsSync(cfg) && !st.sawOff) return null; // deleting the file after a switch-off is no way back on
  const c = read(cfg);
  if (!c && fs.existsSync(cfg)) return { off: true, reopened: false };
  const off = !!c && String(c.autonomous_prs).trim().toLowerCase() !== 'on';   // only the word `on` turns it on
  const word = String((c || {}).on_word || '').trim();
  let next = st;
  if (off) { if (!st.sawOff) next = { sawOff: true, wordAtOff: st.word !== undefined ? st.word : word }; }
  else if (st.sawOff) { if (word && word !== st.wordAtOff) next = { word }; }
  else if (st.word !== word) next = { word };
  if (next !== st) {
    try { fs.mkdirSync(path.dirname(state), { recursive: true }); fs.writeFileSync(state, JSON.stringify(next)); } catch (e) {
      console.error(`content-review-gate: the PR switch state was not kept (${e.code || e.message})`);
    }
  }
  return { off, reopened: !off && !!next.sawOff };
}

/** { family, version } of a model id (`claude-opus-5-6` -> opus 5.6), or null. */
function parts(id) {
  const x = /^claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?:-|\[|$)/.exec(String(id || ''));
  return x ? { family: x[1], version: x[3] ? `${x[2]}.${x[3]}` : x[2] } : null;
}

/** What the body lacks, one sentence each; [] = fine. `model` = the measured id or null (then the name is not compared). */
function problems(text, model, sw) {
  const out = [];
  const o = /^[ \t>*-]*Origin:[ \t]*([a-z-]+)/im.exec(text);
  const origin = o && ORIGINS.includes(o[1].toLowerCase()) ? o[1].toLowerCase() : null;
  if (!origin) out.push(`a line \`Origin: ${ORIGINS.join(' | ')}\` - who wanted this change${o ? `; "${o[1]}" is none of the three` : ''}`);
  const ml = (/^[ \t>*-]*Model:[ \t]*(\S.*)$/im.exec(text) || [])[1];
  const m = parts(model);
  if (!ml) out.push(`a line \`Model: <family and version>\`${m ? ` - this session runs on ${model}` : ''}`);
  else if (m && !(ml.toLowerCase().includes(m.family) && new RegExp(`(?<![\\d.-])${m.version.replace('.', '[.-]')}(?![\\d.]\\d|\\d)`).test(ml.replace(new RegExp(`${m.family}-`, 'ig'), `${m.family} `))))
    out.push(`the measured model: the body says "${ml.trim()}", this session runs on ${model} (${m.family} ${m.version})`);
  if (origin !== 'ai-autonomous') return out;
  if (sw.off) out.push('AI-autonomous PRs are switched OFF in this brain (.claude/rules/ai-prs.json): file the case with its cause for the operator\'s next report instead');
  else if (sw.reopened) out.push('AI-autonomous PRs were switched off and are on again without a new word of the operator: quote it with its date in `on_word` of .claude/rules/ai-prs.json, or leave the switch off');
  const lacking = SECTIONS.filter((h) => !new RegExp(`^#{1,4}[ \\t]*${h}\\b`, 'im').test(text));
  if (lacking.length) out.push(`the sections an AI-autonomous PR shows its reasoning in, as headings: ${lacking.join(', ')}`);
  const left = (text.match(/^<[A-Z][^>\n]*>?[ \t]*$/gm) || []).length;
  if (left) out.push(`${left} placeholder line(s) of a template filled (lines that start "<...")`);
  return out;
}

module.exports = { observe, problems, parts, ORIGINS, SECTIONS };
