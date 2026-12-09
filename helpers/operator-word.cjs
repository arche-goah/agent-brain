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
 *   pointer. A pointer is the only way for a word older than this transcript, and the only way without one. Written
 *   whole in backticks or double quotes, a pointer may hold a space (`my docs/x.md:3`); a quoted pointer is no quote.
 * Known limits (Windows review of #723, 2026-12-09), not closed here:
 * - a verbatim check cannot see NEGATION: "merge it now, no review has happened" quoted out of "please do not merge it
 *   now, no review has happened yet" stands in the operator's words and opens. The words were said; their sense is not
 *   checked.
 * - a pointer is worth what its record says, and the record can be one the AI wrote itself (narrower than a pointer
 *   that only had to exist, still self-writable).
 * - root-cause-gate and autonomous-idle-gate keep their own verbatim-quote checks and do not use this library yet.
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

// A pointer `path:line` to a record file; written whole in backticks or double quotes it may hold a space.
const POINTER_RE = /^(?:~|[A-Za-z]:)?[^`"\n]*\.(?:md|txt|jsonl?|ya?ml)(?:#[\w-]+)?:\d+$/i;
const isPointer = (s) => POINTER_RE.test(String(s).trim());

/** Every quoted passage of the justification, as written - a quoted pointer is a pointer, not a quote. */
function quotes(justification) {
  return [...String(justification || '').matchAll(QUOTES_G)].map((m) => m[1] || m[2] || m[3] || '').filter((q) => !isPointer(q));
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
  const text = String(justification);
  // Quoted first (a path with a space, Windows review of #723 2026-12-09), then bare tokens.
  const tokens = [...text.matchAll(/`([^`\n]+)`|"([^"\n]+)"/g)].map((m) => (m[1] || m[2]).trim()).filter(isPointer)
    .concat(text.match(/(?:~|[A-Za-z]:)?[\w.~\\/-]*\.(?:md|txt|jsonl?|ya?ml)(?:#[\w-]+)?:\d+/gi) || []);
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

/**
 * Option labels the operator picked in the question tool of this transcript, with the question they answer.
 * A pick is short by nature ("Jetzt", "Ja") and carries its meaning only with its question (2026-12-02, macOS instance:
 * the operator picked "Jetzt" for exactly the full app run a needs_operator_word rule held; MIN_WORDS refused the quote,
 * and the pointer to the decision record needs a quote of the same length - the interactive path could not be passed).
 */
function optionPicks(transcript) {
  let raw = '';
  try { raw = transcript ? fs.readFileSync(transcript, 'utf8') : ''; } catch (_) { return []; }
  const out = [];
  for (const line of raw.split('\n')) {
    let d = null;
    try { d = JSON.parse(line); } catch (_) { continue; }
    const r = d && d.toolUseResult;
    if (!r || !Array.isArray(r.questions) || !r.answers || typeof r.answers !== 'object') continue;
    for (const q of r.questions) {
      const a = r.answers[q.question];
      const labels = (q.options || []).map((o) => norm(o.label || ''));
      if (typeof a === 'string' && labels.includes(norm(a))) out.push({ q: norm(q.question), a: norm(a) });
    }
  }
  return out;
}

/** What the justification is missing to show the operator's word; [] = shown. */
function operatorWordMissing(justification, project, transcript) {
  const all = quotes(justification);
  let short = all.filter((q) => !longEnough(q));
  let good = all.filter(longEnough);
  // A short quote counts when it is an option the operator picked AND another quote names that pick's question - the
  // question quote is the AI's text, so it only ties the pick to its question and is not checked as the operator's word.
  if (short.length) {
    const picks = optionPicks(transcript);
    const tied = (s) => picks.find((p) => p.a === norm(s) && good.some((g) => p.q.includes(norm(g))));
    const used = short.map(tied).filter(Boolean);
    if (used.length === short.length) {
      good = good.filter((g) => !used.some((p) => p.q.includes(norm(g))));
      short = [];
      if (!good.length) return DATE_RE.test(justification) ? [] : ['the date it was said (YYYY-MM-DD)'];
    }
  }
  if (!short.length && pointerCarries(justification, project, good)) return [];
  const missing = [];
  if (!all.length) missing.push('a quotation of the operator in "…" or „…"');
  if (short.length) missing.push(`quotes of at least ${MIN_WORDS} words and ${MIN_CHARS} characters - too short: ${short.map((q) => `"${q}"`).join(', ')} (an option picked in the question tool counts with a quote of its question beside it)`);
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
