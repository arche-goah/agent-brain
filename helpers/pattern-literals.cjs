/**
 * pattern-literals.cjs - what a text must contain before a regular expression can match it.
 *
 * WHY (measured 2026-12-19 on the macOS instance): mechanism-guard tests some 60 rule patterns against every command.
 * Most start with "after a separator, optional wrappers, an optional path" and only then name their program, so on a long
 * command each of them scans from every separator to the end of the word. 2000 opening parentheses took 11 s, past the
 * hook's limit, and the command was held for nothing. A pattern whose words are not in the text cannot match; asking for
 * the words first is linear.
 *
 * `possible(source)` returns (text) => boolean. false = no match is possible; true = run the pattern. It only ever errs
 * towards true: what it does not read (classes, escapes, optional parts, negative lookarounds) asks for nothing, and a
 * source it cannot read to the end asks for nothing at all.
 */
'use strict';

const CHAR_ESCAPE = /[dDwWsSbBnrtfv0-9]/;   // a class, an assertion, a control character or a back reference: no literal

function parse(src) {
  let i = 0;
  // a quantifier at i: 0 = the part may be missing, 1 = it is there and repeats, null = none
  const quantifier = () => {
    const m = /^(?:[*+?]|\{(\d+)(?:,\d*)?\})\??/.exec(src.slice(i));
    if (!m) return null;
    i += m[0].length;
    return /^[*?]/.test(m[0]) || Number(m[1]) === 0 ? 0 : 1;
  };
  // an alternation: a list of alternatives, each a list of parts that must all hold (a string, or a nested alternation)
  const alternation = (depth) => {
    const alts = [[]];
    let run = '';
    const flush = () => { if (run) alts[alts.length - 1].push(run); run = ''; };
    for (;;) {
      if (i >= src.length) { if (depth) throw new Error('open group'); flush(); return alts; }
      const c = src[i];
      if (c === ')') { if (!depth) throw new Error('stray )'); i++; flush(); return alts; }
      if (c === '|') { i++; flush(); alts.push([]); continue; }
      if (c === '^' || c === '$' || c === '.') { i++; flush(); quantifier(); continue; }
      if (c === '[') {
        for (i++; src[i] !== ']'; i++) { if (i >= src.length) throw new Error('open class'); if (src[i] === '\\') i++; }
        i++; flush(); quantifier(); continue;
      }
      if (c === '(') {
        flush();
        const m = /^\((?:\?(?:([:=])|(!|<!)|<=|<[A-Za-z_$][\w$]*>|([a-z]*(?:-[a-z]+)?:)))?/.exec(src.slice(i));
        i += m[0].length;
        if (src[i] === '?' && m[0] === '(') throw new Error('unknown group');
        const inner = alternation(depth + 1);
        const asks = quantifier() !== 0 && !m[2] && !m[3];   // (?i:...) changes the letters' case: not read
        if (asks) alts[alts.length - 1].push(inner);
        continue;
      }
      // a surrogate pair is one atom: under the u flag a quantifier after it takes both halves (without u only the low one,
      // and reading both as optional asks for less)
      let lit = String.fromCodePoint(src.codePointAt(i));
      if (c === '\\') {
        const e = src[i + 1];
        if (e === undefined) throw new Error('trailing backslash');
        if (/[xuckpP]/.test(e)) {
          // a name never holds | ( ) [ - without u, \p{a|b} is letters around an alternation, not an escape
          const m = /^\\(?:x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]+\}|u[0-9a-fA-F]{4}|c[A-Za-z]|k<[^>|()[]*>|[pP]\{[^}|()[]*\})/.exec(src.slice(i));
          i += m ? m[0].length : 2; flush(); quantifier(); continue;
        }
        if (CHAR_ESCAPE.test(e)) { i += 2; while (/\d/.test(e) && /\d/.test(src[i] || '')) i++; flush(); quantifier(); continue; }
        lit = e; i++;
      }
      i += lit.length;
      const q = quantifier();
      if (q === 0) { flush(); continue; }
      run += lit;
      if (q === 1) flush();
    }
  };
  return alternation(0);
}

const holds = (alts, text) => alts.some((parts) => parts.every((p) => (typeof p === 'string' ? text.includes(p) : holds(p, text))));

function possible(source, flags = '') {
  if (/[ivx]/.test(flags)) return () => true;
  let alts;
  try { alts = parse(String(source)); } catch (_) { return () => true; }   // CHECK-OK: not readable = the pattern is run as before
  return (text) => holds(alts, String(text));
}

module.exports = { possible, parse };
