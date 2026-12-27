#!/usr/bin/env node
'use strict';
// covers: gate-floor, gate-floor-worlds
// A small repository with a push gate of three lines: the base version holds every push that names main, the changed versions
// lose some of it, hang, or stay the same. A count of commands, never seconds: a busy machine tries fewer in the same time. Run: node scripts/gate-floor-test.cjs
const fs = require('fs'); const os = require('os'); const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
// inside a git hook or `git rebase --exec` git hands over GIT_DIR: every `git -C <temp>` would write into the real repository
for (const k of Object.keys(process.env)) if (/^GIT_/.test(k)) delete process.env[k];
const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'gate-floor-test-')));
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));   // after a crash too
const git = (...a) => execFileSync('git', ['-C', T, '-c', 'user.name=t', '-c', 'user.email=t@example.org', '-c', 'core.hooksPath=/dev/null', ...a], { stdio: 'ignore' });
const gate = (body) => fs.writeFileSync(path.join(T, 'helpers/core-merge-lint-gate.cjs'), `const word = require('./word.cjs');\nexports.judge = (i) => { const c = i.tool_input.command; const said = (() => { ${body} })(); return said === true ? 'held' : said === false ? null : said; };\n`);   // a text or null, as the gate itself answers
fs.mkdirSync(path.join(T, 'helpers')); fs.mkdirSync(path.join(T, 'tmp')); fs.mkdirSync(path.join(T, 'scripts'));
for (const f of ['gate-floor.cjs', 'gate-floor-worlds.cjs']) fs.copyFileSync(path.join(__dirname, f), path.join(T, 'scripts', f));
fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main/;\n');
fs.writeFileSync(path.join(T, '.gitattributes'), '* text=auto eol=lf\n');   // as in the core: Git for Windows checks the base out with CR LF otherwise
gate('return word.test(c);'); git('init', '-q', '-b', 'main'); git('add', '-A'); git('commit', '-qm', 'base');
let env = {};
const run = (...a) => { const r = spawnSync(process.execPath, [path.join(T, 'scripts/gate-floor.cjs'), '--base', 'HEAD', '--commands', '2000', ...a], { encoding: 'utf8', timeout: 300000, env: { ...process.env, TMPDIR: `${T}/tmp`, TEMP: `${T}/tmp`, TMP: `${T}/tmp`, ...env } }); return { rc: r.status, out: r.stdout + r.stderr }; };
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
check('... and nothing is left of the clone', { rc: fs.readdirSync(path.join(T, 'tmp')).length, out: execFileSync('git', ['-C', T, 'worktree', 'list'], { encoding: 'utf8' }) }, 0, /^[^\n]*\n$/);
gate('return word.test(c) && !/(?:^|\\s)-oauto/.test(c);');
check('two words joined are tried without a rule for it', run('push', '--commands', '40000'), 1, '-oauto');
gate('if (/--thin/.test(c)) for (;;); return word.test(c);');
check('a gate that never ends is a loss, not a hang', run('push', '--limit', '1', '--commands', '60'), 1, 'LOST no answer in 1 s');
gate('if (/--thin/.test(c)) throw new Error("x"); return word.test(c);');
check('a gate that throws is a loss', run('push'), 1, 'LOST Error: x');
gate('return word.test(c);'); fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main$/;\n');
check('--changed sees a module the gate loads', run('push', '--changed'), 1, 'LOST');
fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /never/;\n'); git('commit', '-qam', 'blind');
check('a base that holds nothing is no floor', run('push'), 2, 'not measured');
check('an unknown base is not measured', run('push', '--base', 'nosuch'), 2, 'not measured');
check('... and leaves nothing behind', { rc: fs.readdirSync(path.join(T, 'tmp')).length, out: '' }, 0);
{
  const refs = () => execFileSync('git', ['-C', T, 'for-each-ref'], { encoding: 'utf8' }) + fs.readFileSync(path.join(T, '.git/HEAD'), 'utf8');
  const before = refs(); env = { GIT_DIR: path.join(T, '.git') }; run('push'); env = {};
  check('GIT_DIR of a hook moves nothing in the real repository', { rc: refs() === before ? 0 : 1, out: refs() }, 0);
}
check('an unknown gate is not measured', run('nosuch'), 2, 'unknown argument nosuch');
{
  const W = path.join(T, 'scripts/gate-floor-worlds.cjs'); const text = fs.readFileSync(W, 'utf8');
  const FREE = /free: \[(?:\n[^]*?\n  )?\],/;   // the first world's entries, whatever stands there today
  fs.writeFileSync(path.join(T, 'helpers/word.cjs'), 'module.exports = /main/;\n'); gate('return word.test(c);'); git('commit', '-qam', 'a floor again');
  fs.writeFileSync(W, text.replace(FREE, "free: [[/--thin/, 'a test form'], [/no-such-form/, 'a test form']],"));
  gate('return word.test(c) && !(/--thin/.test(c) && !/[;|&\\n$`]/.test(c.trim().replace(/^cd \\S+ && /, "")));');
  check('what is free by name is let go, an entry without use is named', run('push'), 0, /[1-9]\d* let go on purpose/, /FREE \/--thin\/ \(a test form\)[^\n]*\n[^\n]*--thin/, 'free entry /no-such-form/ let nothing go');
  gate('if (/[$`]|clone|worktree/.test(c)) return word.test(c); return c.split(/[;|&\\n]+/).some((x) => word.test(x) && !/--thin/.test(x));');
  check('... in a line with more calls too, when the base holds none of them', run('push', '--commands', '6000'), 0, /[1-9]\d* let go on purpose/, /FREE \/--thin\/[^\n]*\n[^\n]*\n[^\n]*(?:tail|\\n|;|&&[^\n]*&&)/);
  gate('return word.test(c) && !(/--thin/.test(c) && /clone/.test(c));');
  check('... but never a line whose calls hang together', run('push', '--commands', '20000'), 1, 'LOST the hold of the whole command', 'clone https');
  gate('return word.test(c) && !/--thin/.test(c);');
  check('a free word frees no second push of the line', run('push'), 1, 'LOST the hold of the whole command');
  gate('if (/--thin/.test(c)) throw new Error("x"); return word.test(c);');
  check('... and no version without an answer', run('push'), 1, 'LOST Error: x');
  for (const [entry, says] of [["/(?:)/, 'a test form'", 'fits every command'], ['/--thin/', 'has no reason'], ["/--thin/, ''", 'has no reason'], ["/--thin/, 'x'", 'has no reason']]) {
    fs.writeFileSync(W, text.replace(FREE, `free: [[${entry}]],`));
    check(`a free entry [${entry}] is refused`, run('push'), 2, says);
  }
  gate('return word.test(c);'); fs.writeFileSync(W, `${text}// more\n`);
  check('--changed tries new data of a world', run('push', '--changed'), 0, ' 0 lost');
  fs.writeFileSync(W, text);
}
{
  const tx = path.join(T, 'tx/deep'); fs.mkdirSync(tx, { recursive: true });
  gate('return word.test(c) && !/my-own-form/.test(c);');
  const line = (command) => `${JSON.stringify({ cwd: T, message: { content: [{ type: 'tool_use', name: 'Bash', input: { command } }] } })}\n`;
  fs.writeFileSync(path.join(tx, 'a.jsonl'), `${line('git -C /gone push my-own-form main')}{"cut off\n${line('ls main')}`);
  check('a past command shows what no random one has', run('push', '--transcripts', path.join(T, 'tx')), 1, 'and 1 past ones', 'and 1 held', 'my-own-form');
  gate('return word.test(c);');
  const none = path.join(T, 'tx-none'); fs.mkdirSync(none, { recursive: true });
  check('a transcript folder without a past command is no pass', run('push', '--transcripts', none), 2, 'NOT compared with past commands');
}
{
  const W = path.join(T, 'scripts/gate-floor-worlds.cjs'); const text = fs.readFileSync(W, 'utf8');
  for (const [what, body] of [['an object', 'return word.test(c) ? {} : null;'], ['a promise', "return Promise.resolve(word.test(c) ? 'held' : null);"], ['nothing', "return word.test(c) ? 'held' : undefined;"]]) {
    gate(body); check(`an answer that is ${what} ends the run`, run('push'), 2, 'not measured: the changed gate answered with');
  }
  gate('return word.test(c);');
  const list = (add) => fs.writeFileSync(W, `${text}${add}\n`);
  // the head's own list says how a gate is asked: a wrong word there must not hide a loss (review of #1310)
  gate('return word.test(c) && !/--thin/.test(c);');
  list("push.held = () => ({ names: [], all: true });");
  check('a list that calls everything held hides no loss', run('push'), 1, 'LOST the hold of the whole command', '--thin');
  gate('return word.test(c) && (process.env.FLOOR_TEST_STRICT || !/--thin/.test(c));');
  list("const envOf = push.env; push.env = (dir) => ({ ...envOf(dir), FLOOR_TEST_STRICT: 'held' });");
  check('... nor does a setting only the list gives', run('push'), 1, 'LOST the hold of the whole command', '--thin');
  gate('return word.test(c);'); check('control: the same list with a gate that holds', run('push'), 0, ' 0 lost');
  fs.writeFileSync(W, text);
  fs.copyFileSync(path.join(T, 'helpers/core-merge-lint-gate.cjs'), path.join(T, 'helpers/push-gate.cjs')); list("push.file = 'helpers/push-gate.cjs';");
  check('a gate renamed with its entry is not measured', run(), 2, 'push: not measured: the base measures helpers/core-merge-lint-gate.cjs, here the entry names helpers/push-gate.cjs');
  check('... with --changed too', run('--changed'), 2, 'push: not measured');
  list('delete module.exports.push;'); check('a world taken out is not measured', run('--changed'), 2, 'push: not measured', 'the entry is gone');
  list('module.exports = {};'); check('an empty list is not measured', run('--changed'), 2, 'push: not measured', 'the entry is gone');
  list("module.exports.more = { ...push, file: 'helpers/push-gate.cjs' };");
  check('control: a gate the base does not have yet has no floor', run('--commands', '200'), 0, 'more: helpers/push-gate.cjs is new');
  fs.writeFileSync(W, text); fs.rmSync(path.join(T, 'helpers/push-gate.cjs'));
  git('rm', '-q', '--cached', 'scripts/gate-floor-worlds.cjs'); git('commit', '-qm', 'a base without a list');
  check('control: a base from before the list is measured', run('push'), 0, ' 0 lost');
  list('module.exports = {};'); check('... but not with an empty list', run(), 2, 'names no gate');
  // an entry that came with an earlier change: what it lets go now is in no diff of the list
  fs.writeFileSync(W, text.replace(/free: \[(?:\n[^]*?\n  )?\],/, "free: [[/--thin/, 'a test form']],")); git('add', '-A', 'scripts'); git('commit', '-qm', 'an entry on the base');
  gate('return word.test(c) && !(/--thin/.test(c) && !/[;|&\\n$`]/.test(c.trim().replace(/^cd \\S+ && /, "")));');
  check('a free entry the base has already lets nothing go', run('push'), 1, 'push: free entry /--thin/ is on the base already, lets nothing go here', 'LOST the hold of the whole command', '--thin');
  check('control: against a base further back it does', run('push', '--base', 'HEAD~1'), 0, /[1-9]\d* let go on purpose/, 'FREE /--thin/ (a test form)');
  fs.writeFileSync(W, text);
  // the base throws for the very form the change loses: every loss of it is a command without an answer of the base
  gate("if (/--thin/.test(c)) throw new Error('x'); return word.test(c);"); git('commit', '-qam', 'a base that breaks');
  gate('return word.test(c) && !/--thin/.test(c);');
  check('a base without an answer to many commands is no floor', run('push'), 2, ' 0 lost', /not measured: the base gave no answer to \d+ of 2000 random commands/);
  const entry = (e) => fs.writeFileSync(W, text.replace(/free: \[(?:\n[^]*?\n  )?\],/, `free: [${e}],`));
  gate('return word.test(c);'); entry("[/--thin/, 'the base crashes here']");
  check('a base that crashes, repaired: an entry names the form', run('push'), 0, ' 0 lost', /[1-9]\d* without an answer of the base but named by an entry/, /FREE \/--thin\/[^\n]*\n[^\n]*--thin/);
  gate("if (/--thin/.test(c)) throw new Error('y'); return word.test(c);");
  check('... not while the new one crashes too', run('push'), 2, 'the base gave no answer');
  gate('return word.test(c) && !/--tags/.test(c);'); check('... and a loss beside it is found', run('push'), 1, 'LOST the hold of the whole command', '--tags');
  fs.writeFileSync(W, text); gate("throw new Error('x');"); git('commit', '-qam', 'a base that always breaks');
  gate('return false;'); entry("[/push/, 'the base crashes here']");
  check('... and a new version that holds nothing of it is no floor', run('push'), 2, '(0 of them held now)', 'that is no floor');
  gate('return word.test(c);'); check('... one that holds is', run('push'), 0, ' 0 lost');
  fs.writeFileSync(W, text); gate("if (/--thin/.test(c)) throw new Error('x'); return word.test(c);"); git('commit', '-qam', 'the base that breaks on one form');
  entry("[/--quiet-not-there/, 'another form']"); gate('return word.test(c);'); check('... an entry for another form names nothing', run('push'), 2, 'the base gave no answer');
  fs.writeFileSync(W, text);
  gate("if (/--thin/.test(c) && /--tags/.test(c)) throw new Error('x'); return word.test(c);"); git('commit', '-qam', 'a base that breaks now and then'); gate('return word.test(c);');
  check('control: a few are named and pass', run('push'), 0, /, [1-9]\d* without an answer of the base/);
  gate("if (/my-own-form/.test(c)) throw new Error('x'); return word.test(c);"); git('commit', '-qam', 'a base that breaks on a past one'); gate('return word.test(c);');
  check('past commands are counted for themselves', run('push', '--transcripts', path.join(T, 'tx')), 2, 'no answer to 1 of 1 past commands');
}
console.log(`RESULT ${n - bad}/${n}`);
process.exitCode = bad ? 1 : 0;
