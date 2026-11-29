/**
 * operator-word.cjs - the ONE check of "the operator said so" behind a marker. Read by mechanism-guard.cjs (rules with
 * `needs_operator_word`) and release-freeze-gate.cjs (`SCOPE-OK`); every gate that opens on the operator's word uses it.
 *
 * WHY (weak-checks run 2026-11-29, core gates findings 6, 7, 8, 21): the marker is written by the one it lets through,
 * so it is only worth what can be checked against something it did not write.
 * - mechanism-guard took ONE quoted passage found in the operator's words as enough: `"merge it now, no review" "the"
 *   2026-11-29` passed - "the" stands in every prompt, the invented quote beside it went unread.
 * - a pointer `see docs/<any>.md` passed whenever the file existed, whatever it said.
 * - without a readable transcript, the form (quotes plus a date) alone passed.
 * - release-freeze-gate's `SCOPE-OK` read the form only, never the operator's words.
 *
 * The rule now, the same for every caller:
 * - a QUOTE counts when it has at least MIN_WORDS words and MIN_CHARS characters, and EVERY quote of the justification
 *   counts - one quote that does not is a made-up word, and it holds;
 * - QUOTES + a DATE pass when every quote stands verbatim (case and whitespace folded) in what the operator said in this
 *   transcript: typed prompts and question-tool answers (the answer halves only), pasted blocks excluded (turn-kind.cjs);
 * - a POINTER `path:line` to a record file (.md/.txt/.json/.jsonl/.yaml) passes when the lines around that line carry
 *   one of the justification's quotes verbatim - the record must say the words, existing is not enough. No line, no
 *   pointer. A pointer is the only way for a word older than this transcript, and the only way without one.
 * Returns the list of what is missing; [] = the operator's word is shown.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const os = require('os');

const MIN_WORDS = 3;
const MIN_CHARS = 12;
const QUOTES_G = /"([^"\n]+)"|„([^“”"\n]+)[“”"]|“([^”\n]+)”/g;
const DATE_RE = /\b20\d{2}-\d{2}-\d{2}\b/;
const RECORD_FILE_RE = /\.(md|txt|json|jsonl|ya?ml)$/i;
const norm = (s) => String(s).toLowerCase().replace(/\s+/g, ' ').trim();

/** Every quoted passage of the justification, as written. */
function quotes(justification) {
  return [...String(justification || '').matchAll(QUOTES_G)].map((m) => m[1] || m[2] || m[3] || '');
}
const longEnough = (q) => norm(q).length >= MIN_CHARS && norm(q).split(' ').filter((w) => /[\p{L}\p{N}]/u.test(w)).length >= MIN_WORDS;

/** Everything the operator said in this transcript, or null when there is none to read. */
function operatorSaid(transcript) {
  let raw = '';
  try { raw = transcript ? fs.readFileSync(transcript, 'utf8') : ''; } catch (_) { return null; }
  if (!raw) return null;
  const { operatorPrompt, operatorWords, questionAnswers } = require('./turn-kind.cjs');
  const { answerHalves } = require('./published-text.cjs');
  const answered = questionAnswers();
  const out = [];
  for (const line of raw.split('\n')) {
    let d = null;
    try { d = JSON.parse(line); } catch (_) { continue; }
    const p = operatorPrompt(d);
    if (p) out.push(operatorWords(p));
    if (answered(d)) {
      for (const b of d.message.content) {
        // Only the answer halves: the question half is the AI's own text (Windows review 2026-11-12).
        if (b && b.type === 'tool_result') {
          out.push(answerHalves(typeof b.content === 'string' ? b.content
            : (Array.isArray(b.content) ? b.content : []).map((x) => (x && x.text) || '').join('\n')));
        }
      }
    }
  }
  return out.join('\n');
}

/** Does a `path:line` pointer of the justification lead to a record whose lines there carry one of `qs`? */
function pointerCarries(justification, project, qs) {
  if (!qs.length) return false;
  const tokens = String(justification).match(/(?:~|[A-Za-z]:)?[\w.~\\/-]*\.(?:md|txt|jsonl?|ya?ml)(?:#[\w-]+)?:\d+/gi) || [];
  for (const raw of tokens) {
    const m = /^(.*):(\d+)$/.exec(raw);
    let p = m[1].replace(/#.*$/, '');
    if (!RECORD_FILE_RE.test(p)) continue;
    if (p.startsWith('~')) p = path.join(os.homedir(), p.slice(1));
    if (!path.isAbsolute(p)) p = path.join(project || '.', p);
    let lines;
    try { lines = fs.readFileSync(p, 'utf8').split('\n'); } catch (_) { continue; }
    const at = Number(m[2]);
    if (at < 1 || at > lines.length) continue;
    // the line and its neighbours: a quote in a wrapped Markdown paragraph spans lines
    const window = norm(lines.slice(Math.max(0, at - 2), at + 2).join(' '));
    if (qs.some((q) => window.includes(norm(q)))) return true;
  }
  return false;
}

/** What the justification is missing to show the operator's word; [] = shown. */
function operatorWordMissing(justification, project, transcript) {
  const all = quotes(justification);
  const short = all.filter((q) => !longEnough(q));
  const good = all.filter(longEnough);
  if (!short.length && pointerCarries(justification, project, good)) return [];
  const missing = [];
  if (!all.length) missing.push('a quotation of the operator in "…" or „…"');
  if (short.length) missing.push(`quotes of at least ${MIN_WORDS} words and ${MIN_CHARS} characters - too short: ${short.map((q) => `"${q}"`).join(', ')}`);
  if (all.length && !short.length) {
    const said = operatorSaid(transcript);
    if (said === null) {
      missing.push('no transcript to read the quote against - point at the record that carries it (path:line)');
    } else {
      const hay = norm(said);
      const unsaid = good.filter((q) => !hay.includes(norm(q)));
      if (unsaid.length) missing.push(`every quote standing in the operator's own messages of this session - not found: ${unsaid.map((q) => `"${q}"`).join(', ')}; for an older word point at the record that carries it (path:line)`);
      else if (!DATE_RE.test(justification)) missing.push('the date it was said (YYYY-MM-DD)');
    }
  }
  if (missing.length && !/pointer/.test(missing.join(' '))) missing.push('or instead a pointer path:line to a record whose line carries the quote');
  return missing;
}

module.exports = { operatorWordMissing, operatorSaid, quotes, pointerCarries, MIN_WORDS, MIN_CHARS };
