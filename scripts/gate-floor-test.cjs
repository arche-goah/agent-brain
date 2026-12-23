#!/usr/bin/env node
'use strict';
// covers: gate-floor, gate-floor-worlds
// A small repository with a push gate of three lines: the base version holds every push that names main, the changed versions
// lose some of it, hang, or stay the same. Run: node scripts/gate-floor-test.cjs
const fs = require('fs'); const os = require('os'); const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'gate-floor-test-')));
const git = (...a) => execFileSync('git', ['-C', T, '-c', 'user.name=t', '-c', 'user.email=t@example.org', '-c', 'core.hooksPath=/dev/null', ...a], { stdio: 'ignore' });
const gate = (body) => fs.writeFileSync(path.join(T, 'helpers/core-merge-lint-gate.cjs'), `const word = require('./word.cjs');\nexports.judge = (i) => { const c = i.tool_input.command; ${body} };\n`);
fs.mkdirSync(path.join(T, 'helpers')); fs.mkdirSync(path.join(T, 'scripts'));
for (const f of ['gate-floor.cjs', 'gate-floor-worlds.cjs']) fs.copyFileSync(path.join(__dirname, f), path.join(T, 'scripts', f));
fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main/;\n');
gate('return word.test(c);'); git('init', '-q', '-b', 'main'); git('add', '-A'); git('commit', '-qm', 'base');
const run = (...a) => { const r = spawnSync(process.execPath, [path.join(T, 'scripts/gate-floor.cjs'), '--base', 'HEAD', '--seconds', '1', ...a], { encoding: 'utf8', timeout: 60000 }); return { rc: r.status, out: r.stdout + r.stderr }; };
let bad = 0; let n = 0;
const check = (name, r, rc, ...words) => {
  const good = r.rc === rc && words.every((w) => (w instanceof RegExp ? w.test(r.out) : r.out.includes(w)));
  n++; if (!good) bad++; console.log(`  ${good ? 'OK  ' : 'FAIL'} ${name}${good ? '' : `: rc ${r.rc}\n${r.out}`}`);
};

check('the same gate loses nothing', run('push'), 0, ' 0 lost');
check('--changed skips a gate that did not change', run('push', '--changed'), 0, 'push: unchanged');
gate('return word.test(c) || /fix/.test(c);');
check('a gate that holds more loses nothing', run('push'), 0, ' 0 lost');
gate('return word.test(c) && !/--thin/.test(c);');
check('a gate that lets one form go is found, with the command', run('push'), 1, /[1-9]\d* lost/, 'LOST the hold of the whole command', '--thin');
check('... and the clone is gone afterwards', { rc: fs.readdirSync(os.tmpdir()).filter((f) => /^gate-floor-(?!test)/.test(f) && fs.existsSync(path.join(os.tmpdir(), f, 'base/helpers/word.cjs'))).length, out: '' }, 0);
gate('return word.test(c) && !/(?:^|\\s)-oauto/.test(c);');
check('two words joined are tried without a rule for it', run('push', '--seconds', '4'), 1, '-oauto');
gate('if (/--thin/.test(c)) for (;;); return word.test(c);');
check('a gate that never ends is a loss, not a hang', run('push', '--limit', '1', '--seconds', '6'), 1, 'LOST no answer in 1 s');
gate('if (/--thin/.test(c)) throw new Error("x"); return word.test(c);');
check('a gate that throws is a loss', run('push'), 1, 'LOST Error: x');
gate('return word.test(c);'); fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main$/;\n');
check('--changed sees a module the gate loads', run('push', '--changed'), 1, 'LOST');
fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /never/;\n'); git('commit', '-qam', 'blind');
check('a base that holds nothing is no floor', run('push'), 2, 'not measured');
check('an unknown base is not measured', run('push', '--base', 'nosuch'), 2, 'not measured');
check('an unknown gate is not measured', run('nosuch'), 2, 'unknown argument nosuch');
{
  const tx = path.join(T, 'tx/deep'); fs.mkdirSync(tx, { recursive: true });
  fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main/;\n'); git('commit', '-qam', 'base again'); gate('return word.test(c) && !/my-own-form/.test(c);');
  const line = (command) => `${JSON.stringify({ cwd: T, message: { content: [{ type: 'tool_use', name: 'Bash', input: { command } }] } })}\n`;
  fs.writeFileSync(path.join(tx, 'a.jsonl'), `${line('git push my-own-form main')}{"cut off\n${line('ls main')}`);
  check('a past command shows what no random one has', run('push', '--transcripts', path.join(T, 'tx')), 1, 'and 1 past ones', 'my-own-form');
}
fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${n - bad}/${n}`);
process.exitCode = bad ? 1 : 0;
