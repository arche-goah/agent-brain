#!/usr/bin/env node
'use strict';
/**
 * operator-words.cjs - the operator's own words of session transcripts, as a JSON list, for a check that is no node script.
 *
 *   node scripts/operator-words.cjs [--typed] <transcript.jsonl> [...]     without a file: paths on stdin, one per line
 *
 * Every typed prompt and every answer given in the question tool; --typed leaves the answers out. What counts as typed is
 * decided by helpers/turn-kind.cjs, the one reader; this is only the way to it for Python and shell. Of an answer only the
 * answer half counts: the question is the AI's text.
 *
 * WHY (audit 2026-12-21, macOS instance): three checks that ask "did the operator say this?" had a reader of their own and
 * took peer messages, compaction summaries, classifier prompts or the AI's question for the operator's words.
 *
 * Exit 1 = a file could not be read (named on stderr, the others are still printed): a check that asks for a release holds.
 */
const fs = require('fs');
const path = require('path');

const near = path.join(__dirname, '..', 'helpers', 'turn-kind.cjs');   // in the core; a brain's local copy finds core/
const k = require(fs.existsSync(near) ? near : path.join(__dirname, '..', 'core', 'helpers', 'turn-kind.cjs'));

function wordsOf(file, typedOnly = false) {
  const out = [];
  if (k.isHeadlessTranscript(file)) return out;
  const isAnswer = k.questionAnswers();
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    if (!line.includes('"user"') && !line.includes('"queued_command"') && !line.includes('"AskUserQuestion"')) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; } // CHECK-OK: a torn line gives no words, never extra ones
    if (!d || d.isSidechain) continue;
    if (isAnswer(d)) {
      const a = (d.toolUseResult || {}).answers;
      if (!typedOnly && a && typeof a === 'object') out.push(...Object.values(a).map(String));
      continue;
    }
    const t = k.operatorPrompt(d);
    if (!t || k.isNotification(t)) continue;
    const w = k.operatorWords(t.replace(k.FRAMES, '\n')).trim();
    if (w) out.push(w);
  }
  return out;
}

if (require.main === module) {
  const args = process.argv.slice(2);
  const typed = args.includes('--typed');
  let files = args.filter((a) => a !== '--typed');
  if (!files.length) files = fs.readFileSync(0, 'utf8').split(/\r?\n/).filter(Boolean);
  const out = [];
  for (const f of files) {
    try { out.push(...wordsOf(f, typed)); } catch (e) { console.error(`operator-words: ${e.message}`); process.exitCode = 1; }
  }
  process.stdout.write(JSON.stringify(out));
}
module.exports = { wordsOf };
