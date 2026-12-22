#!/usr/bin/env node
'use strict';
// covers: operator-words
// Fixture for scripts/operator-words.cjs: the operator's words come out, everything a machine wrote stays out.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const S = path.join(__dirname, 'operator-words.cjs');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'operator-words-'));
let fails = 0;
let total = 0;
const ok = (c, name, got) => { total++; console.log(`  ${c ? 'OK  ' : 'FAIL'} ${name}${c ? '' : `: ${JSON.stringify(got)}`}`); if (!c) fails++; };
const user = (content, more = {}) => ({ type: 'user', message: { role: 'user', content }, ...more });
const ask = (id) => ({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name: 'AskUserQuestion', input: {} }] } });
const result = (id, answers) => user([{ type: 'tool_result', tool_use_id: id, content: 'The user answered: "q"="a"' }], { toolUseResult: { answers } });
const file = (name, recs) => { const p = path.join(T, name); fs.writeFileSync(p, `${recs.map((r) => (typeof r === 'string' ? r : JSON.stringify(r))).join('\n')}\n`); return p; };
const run = (args, input = '') => { const r = spawnSync(process.execPath, [S, ...args], { encoding: 'utf8', input }); return { rc: r.status, words: JSON.parse(r.stdout || 'null'), err: r.stderr }; };

const a = file('a.jsonl', [
  user('typed prompt'), user([{ type: 'text', text: 'typed as a block' }]),
  { type: 'attachment', attachment: { type: 'queued_command', prompt: 'typed while the AI worked', origin: { kind: 'human' } } },
  ask('q1'), result('q1', { 'the AI asks?': 'the chosen answer' }),
  // none of these is the operator speaking
  user('peer text', { origin: { kind: 'peer' } }), user('summary text', { isCompactSummary: true }), user('meta text', { isMeta: true }),
  user('sub-agent text', { isSidechain: true }), result('b1', { x: 'another tool result' }),
  { type: 'attachment', attachment: { type: 'queued_command', prompt: 'system notice', origin: { kind: 'task' } } },
  user('<task-notification>done</task-notification>'), user('kept <system-reminder>reminder text</system-reminder> words'),
  { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: 'the AI says' }] } }, '{"type":"user","mess',
]);
const all = run([a]);
ok(all.rc === 0 && JSON.stringify(all.words.slice(0, 4)) === JSON.stringify(['typed prompt', 'typed as a block', 'typed while the AI worked', 'the chosen answer']),
  'typed prompts, a prompt typed mid-turn and the chosen answer come out', all);
ok(all.words.length === 5 && /kept\s+words/.test(all.words[4]), 'nothing else does: peer, summary, meta, sub-agent, notice, reminder, other tool results', all.words);
ok(!run(['--typed', a]).words.includes('the chosen answer'), '--typed leaves the answers out', run(['--typed', a]).words);
const h = file('h.jsonl', [{ entrypoint: 'sdk-cli', ...user('a classifier prompt') }]);
ok(run([h]).words.length === 0, 'a headless transcript holds no operator', run([h]).words);
const many = run([], `${a}\n${path.join(T, 'missing.jsonl')}\n${h}\n`);
ok(many.rc === 1 && many.words.length === 5 && /missing/.test(many.err), 'paths on stdin; a file that cannot be read is exit 1, the others are printed', many);
fs.rmSync(T, { recursive: true, force: true });
console.log(fails ? `operator-words: ${fails} FAILURE(S)` : 'operator-words: all cases pass');
console.log(`RESULT ${total - fails}/${total}`);
process.exitCode = fails ? 1 : 0;
