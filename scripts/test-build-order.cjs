#!/usr/bin/env node
'use strict';
// covers: build-order
// Fixture for scripts/build-order.cjs: an order comes out only complete and only with the operator's own words.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { projectTranscriptDir } = require('../helpers/turn-kind.cjs');

const S = path.join(__dirname, 'build-order.cjs');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'build-order-'));
process.env.CLAUDE_CONFIG_DIR = path.join(T, 'cfg');
const root = path.join(T, 'brain'); fs.mkdirSync(root);
let fails = 0; let total = 0;
const ok = (c, name, got) => { total++; console.log(`  ${c ? 'OK  ' : 'FAIL'} ${name}${c ? '' : `: ${JSON.stringify(got)}`}`); if (!c) fails++; };
const user = (content, more = {}) => ({ type: 'user', message: { role: 'user', content }, ...more });
const recs = [
  user('the wave may be  slower, but the\nchange of colours stays'),
  { type: 'attachment', attachment: { type: 'queued_command', prompt: 'only from the middle on', origin: { kind: 'human' } } },
  { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: 'I rebuild everything' }, { type: 'tool_use', id: 'q1', name: 'AskUserQuestion', input: {} }] } },
  user([{ type: 'tool_result', tool_use_id: 'q1', content: 'The user answered: "Shall the head go?"="Yes, like that"' }], { toolUseResult: { answers: { 'Shall the head go?': 'Yes, like that' } } }),
  user('take the blue one', { origin: { kind: 'peer' } }),
];
const dir = projectTranscriptDir(root); fs.mkdirSync(dir, { recursive: true });
const file = path.join(dir, 's1.jsonl'); fs.writeFileSync(file, `${recs.map((r) => JSON.stringify(r)).join('\n')}\n`);
const run = (fields, where = ['--session', 's1'], env = {}) => {
  const args = Object.entries(fields).flatMap(([k, v]) => [].concat(v).flatMap((x) => [`--${k}`, x]));
  const r = spawnSync(process.execPath, [S, ...args, ...where], { encoding: 'utf8', env: { ...process.env, CLAUDE_PROJECT_DIR: root, CLAUDE_CODE_SESSION_ID: '', ...env } });
  return { rc: r.status, out: r.stdout, err: r.stderr };
};
const all = { quote: 'The wave may be slower', changes: 'wave 3 s to 5 s', stays: 'the change of colours', added: 'nothing', place: '~/work/hall/website/' };

const full = run({ ...all, quote: ['The wave may be slower', 'yes, like that'] });
ok(full.rc === 0 && /CONFIRMED[^]*- The wave may be slower\n- yes, like that\n\nTHIS CHANGES:\n- wave 3 s[^]*STAYS[^]*- the change of colours\n\nADDED BY THE AI[^]*- nothing\n\nTHE FINISHED RESULT[^]*- ~\/work\/hall\/website\/\n$/.test(full.out), 'typed words and a chosen answer: the order with its five parts', full);
ok(run({ ...all, quote: 'slower, but the change' }).rc === 0, 'a line break in the typed text does not matter');
ok(run({ ...all, quote: 'only from the middle on' }).rc === 0, 'words typed while the AI worked count');
ok(run(all, [], { CLAUDE_CODE_SESSION_ID: 's1' }).rc === 0, 'without --session it is the running session');
ok(run(all, ['--transcript', file]).rc === 0, 'a transcript by path');
for (const [name, quote] of [['a paraphrase', 'slow the wave down'], ["the AI's words", 'I rebuild everything'], ["the question's text", 'Shall the head go'],
  ["a peer's words", 'take the blue one'], ['half a word', 'slow'], ['no words at all', '...']]) {
  const r = run({ ...all, quote });
  ok(r.rc === 1 && !r.out && r.err.includes('NO ORDER'), `${name}: no order`, r);
}
const two = run({ ...all, quote: ['The wave may be slower', 'and the wall too'] });
ok(two.rc === 1 && two.err.includes('and the wall too'), 'one foreign quote among true ones: no order, and it is named', two);
for (const k of Object.keys(all)) {
  const r = run({ ...all, [k]: ' ' });
  ok(r.rc === 1 && r.err.includes(`--${k}`), `${k} empty: no order`, r);
}
for (const place of ['/srv/hall/out', 'D:\\work\\hall', 'C:/work/hall']) ok(run({ ...all, place }).rc === 0, `a whole path passes: ${place}`);
for (const place of ['website/', './out', 'in the project']) {
  const r = run({ ...all, place });
  ok(r.rc === 1 && r.err.includes('no whole path') && r.err.includes(place), `no whole path, no order: ${place}`, r);
}
ok(run(all, ['--session', 'nobody']).rc === 1, 'a session without a transcript: no order');
ok(run({ ...all, colour: 'x' }).rc === 2, 'an unknown field is a usage error');
fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${total - fails}/${total}`);
process.exitCode = fails ? 1 : 0;
