#!/usr/bin/env node
'use strict';
/**
 * build-order.cjs - the text of an order for a visible change, printed only with words the operator really said.
 *
 *   node core/scripts/build-order.cjs --quote "<operator's words>" --changes "<...>" --stays "<...>" --added "<...|nothing>"
 *        --place "<whole path>" [--session <id> | --transcript <path>]      every field may repeat; the session is this one by default
 *
 * WHY (operator 2026-12-20, translated: "we have to reflect and mirror what we mean more exactly again and make sure we
 * understand each other before we build something"): the creative session mirrors, the operator says yes, the building
 * session gets the order. Written by hand, such an order mixed the operator's words with the AI's reading of them, and
 * left out what must not change. Here the five parts are apart, none can be missing, and a quote the operator did not
 * type or answer in this session (scripts/operator-words.cjs, the one reader) ends without an order. An instance alpha
 * wrote 40 orders in 10 days and refused 2: one paraphrase, and one quote its first reader had missed.
 * `--place` (operator 2026-12-31, translated: "every time you file things somewhere, without a thought for how I use them"): where
 * the finished result will lie, as a whole path, so the operator sees it in the mirror before anything is built.
 *
 * Exit 0 the order on stdout, 1 no order (the reason on stderr), 2 usage.
 */
const fs = require('fs');
const path = require('path');
const { wordsOf } = require('./operator-words.cjs');
const { projectTranscriptDir } = require('../helpers/turn-kind.cjs');

const PARTS = { quote: 'THE OPERATOR CONFIRMED, word for word:', changes: 'THIS CHANGES:', stays: 'THIS STAYS EXACTLY AS IT IS:', added: 'ADDED BY THE AI, not by the operator:', place: 'THE FINISHED RESULT WILL LIE HERE:' };
/** Whole words only, so "yes" is not found in "yesterday"; case, punctuation and line breaks do not matter. */
const norm = (s) => ` ${String(s).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim()} `;

/** {text} or {why}. `said` = the operator's own words of the session. */
function order(fields, said) {
  const missing = Object.keys(PARTS).filter((k) => !fields[k].some((v) => v.trim()));
  if (missing.length) return { why: `missing: ${missing.map((k) => `--${k}`).join(', ')} (nothing added: --added "nothing")` };
  const loose = fields.place.find((v) => v.trim() && !/^(?:~?[\\/]|[A-Za-z]:[\\/])\S/.test(v.trim()));
  if (loose !== undefined) return { why: `--place is no whole path: "${loose}"` };
  const heard = said.map(norm);
  const foreign = fields.quote.find((q) => !norm(q).trim() || !heard.some((t) => t.includes(norm(q))));
  if (foreign !== undefined) return { why: `not in the operator's own words of this session: "${foreign}" - mirror it to them first` };
  return { text: Object.entries(PARTS).map(([k, head]) => [head, ...fields[k].filter((v) => v.trim()).map((v) => `- ${v.trim()}`)].join('\n')).join('\n\n') };
}

function main(argv) {
  const o = { quote: [], changes: [], stays: [], added: [], place: [], session: [process.env.CLAUDE_CODE_SESSION_ID || ''], transcript: [] };
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i].replace(/^--/, '');
    if (!argv[i].startsWith('--') || !Object.hasOwn(o, k) || argv[i + 1] === undefined) {
      console.error('usage: build-order.cjs --quote <words> --changes <...> --stays <...> --added <...|nothing> --place <whole path> [--session <id> | --transcript <path>]');
      return 2;
    }
    o[k].push(argv[i + 1]);
  }
  const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  const file = o.transcript.pop() || path.join(projectTranscriptDir(root), `${o.session.pop()}.jsonl`);
  let r;
  try { r = order(o, wordsOf(file)); } catch (e) { r = { why: `transcript not readable: ${file} - give --session or --transcript` }; }
  if (r.why) { console.error(`NO ORDER - ${r.why}`); return 1; }
  fs.writeSync(1, `${r.text}\n`);
  return 0;
}

if (require.main === module) process.exitCode = main(process.argv.slice(2));
module.exports = { order };
