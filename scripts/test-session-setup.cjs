#!/usr/bin/env node
// covers: session-setup, session-start, session-kind
/**
 * Fixture for helpers/session-setup.cjs: the set-up of the start selection, and the way it reaches people.
 * Everything lies in a temp folder: HOME, the profiles, a brain with a blank and a quote in its path. No real profile is
 * read or written - ZDOTDIR and SHELL of the caller are taken out first. PowerShell is a stub that answers like the real
 * one: what the block does on Windows is not measured here, only its text.
 * Usage: node scripts/test-session-setup.cjs   (exit 0 = pass, last line RESULT <pass>/<total>)
 */
'use strict';
const fs = require('fs'); const os = require('os'); const path = require('path');
const { spawnSync } = require('child_process');
const CORE = path.resolve(__dirname, '..');
const T = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'session-setup-')));
const WIN = process.platform === 'win32'; const ROOTLIKE = !WIN && process.getuid() === 0;
let pass = 0; let total = 0;
const ok = (name, cond, got) => { total++; if (cond) pass++; console.log(`  ${cond ? 'OK ' : 'FAIL'} ${name}${cond ? '' : `: ${typeof got === 'string' ? got : JSON.stringify(got)}`}`); };
const write = (f, v, enc) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, typeof v === 'object' && !Buffer.isBuffer(v) ? JSON.stringify(v) : v, enc); };
const readT = (f) => (fs.existsSync(f) ? fs.readFileSync(f, 'utf8') : '');
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));

for (const k of ['CLAUDE_SESSION_KIND', 'CLAUDE_SESSION_TOPIC', 'CLAUDE_SESSION_RECORD', 'ZDOTDIR', 'SHELL', 'CI', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_PROJECT_DIR']) delete process.env[k];
const S = require(path.join(CORE, 'helpers', 'session-setup.cjs')); const K = require(path.join(CORE, 'helpers', 'session-kind.cjs')); const Start = require(path.join(CORE, 'helpers', 'session-start.cjs'));

let H; let B; let n = 0;
/** A new person: an empty home and a brain that carries the core. */
function fresh() {
  H = path.join(T, `home${++n}`); B = path.join(H, "my brain's");
  fs.mkdirSync(H, { recursive: true });
  write(path.join(B, 'core', 'helpers', 'session-start.cjs'), '// stands for the launcher\n'); write(path.join(B, '.git', 'HEAD'), 'x');
  write(path.join(B, '.claude', 'rules', 'ledgers.json'), { ledgers: ['docs/website/open.md'] });
  Object.assign(process.env, { HOME: H, USERPROFILE: H, CLAUDE_CONFIG_DIR: path.join(H, 'cfg') });
}
const kinds = () => path.join(B, '.claude', 'rules', 'session-kinds.json');
const record = () => path.join(B, '.claude-state', 'session-start-setup.json');
const baks = (d = H) => fs.readdirSync(d).filter((f) => f.endsWith('.bak'));
const prompt = (text = 'hello', id = `s${++n}`, extra = {}) => K.onPrompt({ prompt: text, transcript_path: path.join(T, `${id}.jsonl`), session_id: id, ...extra }, B);
const offered = (t) => t.includes('START SELECTION NOT SET UP');

const zsh = !WIN && ['/bin/zsh', '/usr/bin/zsh'].find((f) => fs.existsSync(f)); const bash = !WIN && ['/bin/bash', '/usr/bin/bash'].find((f) => fs.existsSync(f));
for (const [shell, rc] of [[zsh, '.zshrc'], [bash, process.platform === 'darwin' ? '.bash_profile' : '.bashrc']]) {
  if (!shell) { if (!WIN) console.log(`  SKIP no ${rc} shell here`); continue; }
  const env = () => ({ ...process.env, SHELL: shell }); const run = (...a) => S.setup(B, a, process.platform, env());
  const name = path.basename(shell); console.log(`- ${name}`);
  fresh(); const file = path.join(H, rc); const mine = 'export MINE=1\n# Gr\u00fc\u00dfe\nalias claude-old=x'; write(file, Buffer.from(mine, 'latin1')); fs.chmodSync(file, 0o600);
  let r = run('--check'); ok('check before: missing, nothing written', r.code === 1 && /missing/.test(r.text) && !fs.existsSync(kinds()) && baks().length === 0, r);
  r = run('--label', 'creative=Kreativ', '--label', 'technical=Technisch');
  const text = fs.readFileSync(file, 'latin1');
  ok('fresh: set up, and a new terminal has the function', r.code === 0 && r.text.includes('a new terminal has it') && r.text.includes('website'), r);
  ok('the rest of the profile keeps every byte', text.startsWith(mine) && text.includes(S.block('posix', [B])), text);
  ok('a dated copy with the old content and its rights', baks().length === 1 && fs.readFileSync(path.join(H, baks()[0]), 'latin1') === mine && (fs.statSync(path.join(H, baks()[0])).mode & 0o777) === 0o600, baks());
  const d = JSON.parse(readT(kinds())); ok('the file holds only what is needed', JSON.stringify(d) === '{"resume_command":"claude --resume {name}","kinds":{"creative":{"label":"Kreativ"},"technical":{"label":"Technisch"}}}', d);
  ok('a session outside the terminal is still asked in the chat', K.load(B).ask === true && prompt().includes('"Technisch"'));
  r = run(); ok('second run changes nothing', r.code === 0 && fs.readFileSync(file, 'latin1') === text && baks().length === 1 && JSON.stringify(JSON.parse(readT(kinds()))) === JSON.stringify(d), r);
  ok('check after: set up', run('--check').code === 0, run('--check'));

  // what the function does, with stubs for node and claude
  for (const x of ['node', 'claude']) { write(path.join(H, 'bin', x), `#!/bin/sh\necho "${x} $*"\n`); fs.chmodSync(path.join(H, 'bin', x), 0o755); }
  fs.mkdirSync(path.join(B, 'sub'), { recursive: true }); fs.mkdirSync(B + 'torm', { recursive: true });
  const call = (dir, line, PATH = `${path.join(H, 'bin')}:/usr/bin:/bin`) => spawnSync(shell, ['-c', `${S.block('posix', [B])}\n${line}`], { cwd: dir, encoding: 'utf8', env: { HOME: H, PATH } }).stdout.trim();
  const L = `node ${B}/core/helpers/session-start.cjs start -`;
  let got = [call(B, 'claude'), call(path.join(B, 'sub'), 'claude -r x'), call(B, 'claude "a task"'), call(B, 'claude -p x'), call(B + 'torm', 'claude'), call(H, 'claude'), call(B, 'claude 2 website'), call(B, 'claude 20 tests fail'), call(H, 'claude 2 website')];
  ok('bare starts and resumes in the brain ask, everything else is plain claude', JSON.stringify(got) === JSON.stringify([L, `${L} -r x`, 'claude a task', 'claude -p x', 'claude', 'claude', `${L} 2 website`, 'claude 20 tests fail', 'claude 2 website']), got);
  fs.renameSync(path.join(B, 'core'), path.join(B, 'away')); ok('without the launcher claude still starts', call(B, 'claude') === 'claude'); fs.renameSync(path.join(B, 'away'), path.join(B, 'core'));
  fs.mkdirSync(path.join(H, 'nonode')); fs.copyFileSync(path.join(H, 'bin', 'claude'), path.join(H, 'nonode', 'claude'));
  ok('without node too', call(B, 'claude', path.join(H, 'nonode') + ':/bin') === 'claude' || fs.existsSync('/bin/node'));

  // an older block, a second brain, off
  const other = path.join(H, 'other brain'); write(file, text.replace('local launcher', 'local old launcher').replace(JSON.stringify([B]), JSON.stringify([B, other])), 'latin1');
  ok('check names an older block', run('--check').code === 1 && run('--check').text.includes('not as this core writes it'));
  r = run(); let now = fs.readFileSync(file, 'latin1'); ok('replaced inside its markers, the other brain stays in it', r.code === 0 && now.startsWith(mine) && now.includes(S.block('posix', [B, other].sort())) && now.split('>>> brain').length === 2, now);
  r = run('--off'); now = fs.readFileSync(file, 'latin1'); ok('off takes only this brain out', now.includes(S.block('posix', [other])) && !now.includes(B), now);
  ok('off is recorded, the data stays', JSON.parse(readT(kinds())).off === true && readT(kinds()).includes('Kreativ') && K.load(B) === null);
  fs.rmSync(record()); ok('off, then a new start (its machine record gone too): silent', prompt() === '');
  const lines = readT(kinds()); run('--off'); ok('off twice changes nothing', readT(kinds()) === lines);
  write(file, text, 'latin1'); r = run('--off'); ok('off gives the profile back', fs.readFileSync(file, 'latin1') === mine + '\n', fs.readFileSync(file, 'latin1'));
  r = run(); ok('setup switches it on again with the names', r.code === 0 && K.load(B).kinds.creative.label === 'Kreativ' && !readT(kinds()).includes('off'), r);

  console.log(`- ${name}: a claude of the person's own`);
  for (const [what, line] of [['function', 'claude() { command claude --model x "$@"; }'], ['function keyword', 'function claude { :; }'], ['alias', 'alias claude="/opt/x/claude"'], ['alias in a sourced file', '. "$HOME/more.sh"']]) {
    fresh(); const f = path.join(H, rc); write(f, line + '\n'); write(path.join(H, 'more.sh'), 'alias claude=/opt/x/claude\n');
    r = run(); ok(`${what}: untouched, said, block printed`, r.code === 1 && readT(f) === line + '\n' && !baks().length && r.text.includes("person's own") && r.text.includes(S.block('posix', [B])), r);
    ok('  ... and settled: nobody is asked again', prompt() === '' || !offered(prompt()));
  }
  fresh(); write(path.join(H, rc), '# alias claude=x\nalias claude-old=y\nfunction claude_x { :; }\n'); ok('a comment or a longer name is none', run().code === 0);
  fresh(); write(path.join(H, rc), S.block('posix', [B]).replace(/\n# <<<.*/, '\n')); r = run(); ok('our block without its last line is left alone', r.code === 1 && r.text.includes('lost its last line') && !baks().length, r);

  console.log(`- ${name}: deep read of #1347`);
  const sourced = '. "$HOME/more.sh"\n'; const exits = name === 'zsh' ? 'zshexit() { printf bye; }\n' : 'trap "printf bye" EXIT\n';
  for (const [what, line, own] of [['a title without a line end', 'printf "\\033]0;%s\\007" me\n', true], ['output at the exit', exits, true], ['a title, no function of their own', 'printf "\\033]0;%s\\007" me\n', false]]) {
    fresh(); const f = path.join(H, rc); write(f, sourced + line); write(path.join(H, 'more.sh'), own ? 'claude() { echo OWN; }\n' : 'x=1\n'); r = run();
    ok(`${what}: ${own ? 'the sourced function stays' : 'the new function is seen'}`, own ? r.code === 1 && readT(f) === sourced + line && r.text.includes("person's own") : r.code === 0 && r.text.includes('a new terminal has it'), r);
  }
  if (name === 'bash') { fresh(); const f = path.join(H, rc); const own = `${sourced}set -T\ntrap 'echo -ne "\\033]0;\${BASH_COMMAND}\\007"' DEBUG\n`; write(f, own); write(path.join(H, 'more.sh'), 'claude() { echo OWN; }\n'); r = run(); ok('a title trap inside the question too: the sourced function stays', readT(f) === own && r.text.includes('comes from another file'), r); }
  fresh(); { const f = path.join(H, rc); write(f, 'exec false\n'); r = run(); ok('a shell that gives no answer: nothing written, block printed', r.code === 1 && !r.text.includes('It works from') && readT(f) === 'exec false\n' && r.text.includes('gave no answer') && r.text.includes('function claude {') && !fs.existsSync(record()), r); }
  fresh(); { const f = path.join(H, rc); const own = 'claude() { echo OWN; }\nexec false\n'; write(f, own); r = run(); ok('a function of their own and no answer: settled all the same', readT(f) === own && r.text.includes("person's own") && fs.existsSync(record()), r); }
  fresh(); { const f = path.join(H, rc); const own = `${sourced}${name === 'bash' ? 'trap \'echo -ne "\\033]0;${BASH_COMMAND}\\007"\' DEBUG' : 'exec 2>&1; setopt xtrace'}\n`; write(f, own); write(path.join(H, 'more.sh'), 'claude() { echo OWN; }\n'); r = run(); ok('a profile that prints every command: the sourced function stays', readT(f) === own && r.text.includes('comes from another file'), r); }
  fresh(); { const f = path.join(H, rc); write(f, 'x=1\n'); fs.linkSync(f, path.join(H, 'dot')); r = run(); ok('a hard link stays one file', r.code === 0 && readT(path.join(H, 'dot')).includes('function claude {') && readT(path.join(H, 'dot')) === readT(f), r); }
  { const whole = S.block('posix', [B]); const cut = whole.replace(/\n# <<<.*/, '\n'); const between = 'export KEEP=1\nalias ll=x\n'; const both = cut + between + whole + '\n';
    for (const mode of [[], ['--off']]) { fresh(); const f = path.join(H, rc); write(f, both); r = run(...mode); ok(`a block without its end before a whole one${mode}: the lines between stay`, readT(f) === both && r.text.includes('lost its last line'), r); }
    fresh(); const f = path.join(H, rc); const mineB = S.block('posix', [B]); const o = path.join(H, 'other'); write(f, `${S.block('posix', [o])}\n${between}${mineB}\n`);
    ok('two whole blocks: check says so', run('--check').code === 1); r = run(); const one = readT(f);
    ok('  ... setup leaves one, with both brains', r.code === 0 && one.split('>>> brain').length === 2 && one.includes(between) && one.includes(S.block('posix', [B, o])), one);
    write(f, `${mineB}\n${between}${mineB}\n`); run('--off'); ok('  ... off takes out both', readT(f).trim() === between.trim(), readT(f)); }
  if (!ROOTLIKE) { fresh(); const f = path.join(H, rc); write(f, 'x=1\n'); fs.chmodSync(f, 0o444); r = run(); run(); ok('a read-only profile: not written, no copies', r.code === 1 && readT(f) === 'x=1\n' && !baks().length && r.text.includes('nothing written'), r); }
  { fresh(); const f = path.join(H, 'dot', 'rc'); write(f, 'x=1\n'); fs.symlinkSync(f, path.join(H, rc)); r = run(); ok('a linked profile stays a link, no half file left', r.code === 0 && fs.lstatSync(path.join(H, rc)).isSymbolicLink() && readT(f).includes('function claude {') && fs.readdirSync(path.dirname(f)).length === 1, r); }
  { fresh(); const was = fs.renameSync; fs.renameSync = () => { throw new Error('ENOSPC'); }; const f = path.join(H, rc); write(f, 'x=1\n'); r = run(); fs.renameSync = was; ok('a write that fails leaves the profile whole and nothing beside it', readT(f) === 'x=1\n' && fs.readdirSync(H).filter((x) => x.startsWith(rc)).length === 1 && r.text.includes('nothing written'), r); }
  { const lines = S.block('posix', [B, path.join(B, 'in')]).split('\n'); const at = (x) => lines.findIndex((l) => l.includes(x)); ok('a brain inside another one stands first', at("/in/'*)") > 0 && at("/in/'*)") < at("s/'*)"), lines); }

  console.log(`- ${name}: the profile cannot be written`);
  fresh(); fs.mkdirSync(path.join(H, rc)); r = run();
  ok('named, the block printed, no throw, not recorded as done', r.code === 1 && r.text.includes('nothing written') && r.text.includes('function claude {') && !fs.existsSync(record()), r);
  ok('the next session brings it again', offered(prompt()));
  r = run('--off'); ok('off works all the same', JSON.parse(readT(kinds())).off === true && prompt() === '', r);
  if (!ROOTLIKE) {
    fresh(); const f = path.join(H, rc); write(f, 'x=1\n'); fs.chmodSync(H, 0o555); r = run(); fs.chmodSync(H, 0o755);
    ok('no copy possible: the writable profile is not touched', r.code === 1 && readT(f) === 'x=1\n' && r.text.includes('nothing written'), r);
    fresh(); const g = path.join(H, rc); write(g, 'x=1\n'); fs.chmodSync(g, 0o000); r = run(); fs.chmodSync(g, 0o644);
    ok('an unreadable profile is not taken for an empty one', r.code === 1 && readT(g) === 'x=1\n', r);
  }
}

if (!WIN) {
  console.log('- another shell, a wrong call');
  fresh(); let r = S.setup(B, [], process.platform, { ...process.env, SHELL: '/usr/bin/fish' }); ok('fish: said, nothing written', r.code === 1 && r.text.includes('neither zsh') && fs.readdirSync(H).length === 1, r);
  fresh(); r = S.setup(B, ['--chekc'], process.platform, { ...process.env, SHELL: zsh || bash }); ok('a mistyped option writes nothing', r.code === 2 && fs.readdirSync(H).length === 1 && !fs.existsSync(kinds()), r);
  r = S.setup(H, []); ok('a folder that is no brain is refused', r.code === 2 && r.text.includes('is no brain'), r);
  fresh(); write(kinds(), '{"ask": false,}'); r = S.setup(B, [], process.platform, { ...process.env, SHELL: '/usr/bin/fish' }); ok('a file that is no JSON is left as it is', r.code === 1 && readT(kinds()) === '{"ask": false,}' && r.text.includes('no readable JSON'), r);
  fresh(); const own = '{\n  "ask": false,\n  "projects": {"tour": {"label": "Tour"}}\n}\n'; write(kinds(), own); S.setup(B, ['--label', 'creative=X'], process.platform, { ...process.env, SHELL: '/usr/bin/fish' }); ok('an existing file is not changed by a byte', readT(kinds()) === own, readT(kinds()));

  if (!ROOTLIKE) { fs.chmodSync(kinds(), 0o200); r = S.setup(B, [], process.platform, { ...process.env, SHELL: '/usr/bin/fish' }); fs.chmodSync(kinds(), 0o644); ok('an unreadable file is not taken for a missing one', r.code === 1 && readT(kinds()) === own, r); }

  console.log('- PowerShell, answered by a stub');
  fresh(); const doc = path.join(H, 'One Drive', 'WindowsPowerShell', 'profile.ps1'); const state = path.join(H, 'kind');
  write(path.join(H, 'bin', 'powershell.exe'), `#!/bin/sh\n[ -n "$PSModulePath" ] && exit 1\ncase "$*" in *PROFILE*) printf '\\357\\273\\277${doc}\\r\\n';; *) if LC_ALL=C tr -d '\\000' < '${doc}' 2>/dev/null | grep -q 'function claude'; then a="\${PS_LOADS:-Function}"; else a="\${PS_OWN:-Application}"; fi; printf '%s' "$PS_BEFORE"; [ -n "$PS_DEAD" ] && exit 3; case "$*" in *'@@{0}={1}@@'*) echo "@@claude=$a@@";; *) echo "$a";; esac; printf '%s' "$PS_AFTER";; esac\n`); fs.chmodSync(path.join(H, 'bin', 'powershell.exe'), 0o755);
  const env = { ...process.env, PATH: `${path.join(H, 'bin')}:/usr/bin:/bin`, PSModulePath: 'x' }; const win = (...a) => S.setup(B, a, 'win32', env);
  r = win(); let t = fs.readFileSync(doc, 'latin1');
  ok('the profile it names is written, folder with a blank included', r.code === 0 && t === S.block('powershell', [B]) + '\r\n', r);
  ok('every line ends in CRLF', !/[^\r]\n/.test(t) && t.split('\r\n').length > 10);
  r = win(); ok('second run changes nothing', r.code === 0 && fs.readFileSync(doc, 'latin1') === t && !baks(path.dirname(doc)).length, r);
  env.PS_LOADS = 'Application'; r = win(); ok('a profile the policy does not load is said', r.code === 1 && r.text.includes('execution policy'), r); delete env.PS_LOADS;
  write(doc, Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from('$x = "\u00fc"\r\n', 'utf16le')])); r = win(); t = fs.readFileSync(doc);
  ok('a UTF-16 profile stays one', r.code === 0 && t[0] === 0xff && t.toString('utf16le').startsWith('\ufeff$x = "\u00fc"\r\n') && t.toString('utf16le').includes('function claude {'), r);
  for (const own of ['Set-Alias claude C:\\x\\claude.exe', 'function global:claude { }']) { write(doc, own + '\r\n'); r = win(); ok(`left alone: ${own}`, r.code === 1 && readT(doc) === own + '\r\n', r); }
  // a profile that prints without a line end or at the exit, or ends the shell (Windows review of #1347 for 2.2.1)
  for (const [what, noise] of [['a title without a line end', { PS_BEFORE: 'my title' }], ['output at the exit', { PS_AFTER: 'bye' }]]) {
    write(doc, '$x = 1\r\n'); Object.assign(env, noise, { PS_OWN: 'Function' }); r = win();
    ok(`PowerShell, ${what}: a function of their own from another file stays in charge`, r.code === 1 && readT(doc) === '$x = 1\r\n' && r.text.includes('another file'), r);
    delete env.PS_OWN; r = win(); ok('  ... without one of their own it is set up, and seen', r.code === 0 && readT(doc).includes('function claude {') && r.text.includes('a new terminal has it'), r);
    for (const k of Object.keys(noise)) delete env[k];
  }
  write(doc, '$x = 1\r\n'); env.PS_DEAD = '1'; r = win(); ok('PowerShell, a profile that ends the shell: no answer, nothing written, said', r.code === 1 && readT(doc) === '$x = 1\r\n' && r.text.includes('gave no answer'), r); delete env.PS_DEAD;
  win(); env.PS_DEAD = '1'; r = win(); ok('  ... with our function in place: said that it was asked and gave none', r.code === 0 && r.text.includes('gave no answer') && !r.text.includes('not tried out'), r); delete env.PS_DEAD;
  write(path.join(H, '.bashrc'), 'x=1\n'); r = win(); ok('Git Bash, where it is used, gets its function too', readT(path.join(H, '.bashrc')).includes('function claude {') && r.text.includes('not tried out'), r);
}
{
  const b = S.block('powershell', ['C:\\Gr\u00fcn\'s\\my brain']);
  ok('a path with a blank, a quote and an umlaut, as pure ASCII', b.includes("@(('C:\\Gr' + [char]0xfc + 'n''s\\my brain'))") && !/[^\x00-\x7f]/.test(b), b);
  const doc = fs.readFileSync(path.join(CORE, 'docs', 'session-start.md'), 'utf8').replace(/\r\n/g, '\n');
  ok('docs/session-start.md shows what is written', doc.includes(S.block('posix', ['/path/to/brain'])) && doc.includes(S.block('powershell', ['C:\\path\\to\\brain']).replace(/\r\n/g, '\n')));
}

console.log('- how it reaches the person');
fresh(); let t = prompt('hello', 'one');
ok('first prompt of a brain that is not set up', offered(t) && t.includes('setup --label creative=') && t.includes('desktop app') && !/\{\w+\}/.test(t), t);
ok('once per session', prompt('more', 'one') === '');
ok('again in the next one, as long as nothing is decided', offered(prompt()));
write(path.join(T, 'late.jsonl'), '{"type":"user","message":{"role":"user","content":"an earlier prompt"}}\n'); ok('not in the middle of a session', prompt('x', 'late') === '');
for (const e of ['sdk-cli', 'sdk-ts', 'claude-code-github-action']) { process.env.CLAUDE_CODE_ENTRYPOINT = e; ok(`nothing in a one-shot run (${e})`, prompt() === ''); }
write(kinds(), {}); ok('  ... no chat question either', prompt() === ''); process.env.CLAUDE_CODE_ENTRYPOINT = 'cli';
t = prompt(); ok('with data but no function: no question about names, the chat question beside it', offered(t) && t.includes('has its data already') && !t.includes('--label') && t.includes('"Session kind"'), t);
process.env.CLAUDE_SESSION_KIND = 'technical'; process.env.CLAUDE_SESSION_TOPIC = 'website'; t = prompt(); delete process.env.CLAUDE_SESSION_KIND; delete process.env.CLAUDE_SESSION_TOPIC;
let named = {}; try { named = JSON.parse(t).hookSpecificOutput; } catch (e) { named = {}; }
ok('with a session name in the same answer: one readable JSON, the set-up in its text', named.sessionTitle && offered(named.additionalContext || '') && named.additionalContext.includes('SESSION KIND'), t); fs.rmSync(kinds());
process.env.CI = 'true'; ok('nothing in CI', prompt() === ''); delete process.env.CI;
process.env.CLAUDE_CODE_REMOTE = 'true'; ok('nothing in a cloud session', prompt() === ''); delete process.env.CLAUDE_CODE_REMOTE;
write(kinds(), {}); ok('no chat question for a helper', prompt('You are a helper, only orders from the main session') === ''); ok('  ... and it says not in an autonomous run', prompt().includes('autonomous run: then go on without asking')); fs.rmSync(kinds());
ok('nothing for a helper', prompt('You are a helper, only orders from the main session') === '');
write(path.join(B, '.claude-state', 'session-kind', 'h.json'), { helps: 'x' }); ok('nothing for a helper of the launcher', prompt('x', 'h') === '');
write(path.join(B, '.claude-state', 'session-kind', 'l.json'), { launched: '2026-01-01T00:00:00Z', kind: 'technical' }); ok('nothing where a start through the launcher worked', prompt() === ''); fs.rmSync(path.join(B, '.claude-state'), { recursive: true });
fs.renameSync(path.join(B, 'core'), path.join(B, 'away')); ok('nothing in a repo without the core', prompt() === ''); fs.renameSync(path.join(B, 'away'), path.join(B, 'core'));
write(record(), { at: 'x', block: 'older' }); t = prompt(); ok('an older function: one line', t.startsWith('START SELECTION: the') && t.includes('setup`'), t);
ok('  ... once per version of the text', prompt() === '' && JSON.parse(readT(record())).block === 'older');
write(record(), { at: 'x', block: S.blockId() }); ok('set up: silent', prompt() === '');
fs.rmSync(record()); write(kinds(), { off: true }); ok('switched off: silent', prompt() === '');
fs.rmSync(path.join(B, '.claude-state'), { recursive: true, force: true }); fs.rmSync(kinds()); write(path.join(B, '.claude-state'), 'a file where the folder should be');
let threw = null; try { t = prompt(); } catch (e) { threw = e.message; } ok('a state folder that cannot be written: silent, no throw', threw === null && t === '', threw || t);

console.log('- the command and the launcher');
{
  fresh(); const env = { ...process.env, CLAUDE_PROJECT_DIR: B, ...(WIN ? {} : { SHELL: '/usr/bin/fish' }) }; const cli = (...a) => spawnSync('node', [path.join(CORE, 'helpers', 'session-start.cjs'), ...a], { encoding: 'utf8', input: '', env, cwd: B });
  { // the texts in another language
    const f = path.join(H, 'texts.json'); const put = (v) => { write(f, v); return cli('setup', '--texts', f); }; const en = JSON.parse(cli('setup', '--texts').stdout);
    ok('texts: printed as JSON, every screen in it', en.screens.kind && en.kinds.creative.general.label && en.words.back.includes('b'), en);
    ok('texts: before the set-up nothing is taken', put(en).status === 1 && !fs.existsSync(kinds()));
    write(kinds(), { kinds: { creative: { label: 'Kreativ' } }, screens: { kind: 'von Hand' } });
    const de = JSON.parse(JSON.stringify(en)); de.screens.kind = 'Neue Session.'; de.screens.loads = 'L\u00e4dt: {on}'; de.kinds.creative.general.label = 'Allgemein'; de.words.back = ['zur\u00fcck']; de.opening_prompt = 'Hallo, was steht an?';
    let q = put(de); let d = K.load(B);
    ok('texts: taken over, the hand-set one stays', q.status === 0 && d.screens.loads === 'L\u00e4dt: {on}' && d.screens.kind === 'von Hand' && d.kinds.creative.label === 'Kreativ' && d.kinds.creative.general.label === 'Allgemein', d.screens);
    ok('texts: the first message is translated too', en.opening_prompt === 'Session start' && d.opening_prompt === 'Hallo, was steht an?', d.opening_prompt);
    ok('texts: the English words still count', d.words.back.includes('b') && d.words.back.includes('zur\u00fcck'), d.words.back);
    ok('texts: what was set by hand is named', q.stdout.includes('left as they are') && q.stdout.includes('screens.kind') && !q.stdout.includes('screens.loads'), q.stdout);
    for (const [name, v] of [['a trailing comma', '{"a": 1,}'], ['an empty file', ''], ['a list', '[]']]) { write(f, v); q = cli('setup', '--texts', f); ok(`texts: ${name} is one line, no stack trace`, q.status === 2 && q.stdout.includes('no readable JSON') && q.stderr === '', q); }
    { const keep = readT(kinds()); write(kinds(), '{"a": 1,}'); write(f, {}); q = cli('setup', '--texts', f); ok('texts: a broken file of the brain is one line too', q.status === 2 && q.stderr === '' && q.stdout.includes('no readable JSON'), q); write(kinds(), keep); }
    { const keep = readT(kinds()); write(kinds(), { opening_prompt: '--dangerously-skip-permissions' }); ok('a first message is never an option of claude', K.load(B).opening_prompt === 'dangerously-skip-permissions'); write(kinds(), keep); }
    const was = readT(kinds());
    for (const [name, v] of [['a lost mark', { screens: { loads: 'L\u00e4dt' } }], ['an unknown key', { ask: false }], ['a kind that is none', { kinds: { other: {} } }], ['a number', { screens: { kind: 3 } }], ['a word that is no list', { words: { back: 'z' } }]]) {
      q = put(v); ok(`texts: refused, nothing written: ${name}`, q.status === 1 && readT(kinds()) === was, q);
    }
    fs.rmSync(kinds());
  }
  let r = cli('setup', '--nope'); ok('session-start.cjs setup reaches it, with its exit code', r.status === 2 && r.stdout.includes('usage: session-start.cjs setup'), r);
  if (!WIN) {
    r = cli('setup', '--check'); ok('check through the command', r.status === 1 && r.stdout.includes('missing'), r);
    write(path.join(H, 'bin', 'claude'), '#!/bin/sh\necho "ARGS $* IN $PWD"\n'); fs.chmodSync(path.join(H, 'bin', 'claude'), 0o755); env.PATH = `${path.join(H, 'bin')}:${env.PATH}`;
    write(kinds(), { off: true }); r = cli('start', '-', '-r', 'x'); ok('switched off, an old function still there: plain claude, no complaint', r.stdout.startsWith('ARGS -r x') && r.stderr === '', r);
    r = cli('start', '-', '5', 'ideas'); ok('  ... the words behind claude go on to it', r.stdout.startsWith('ARGS 5 ideas'), r);
    write(kinds(), {}); write(path.join(B, 'core', '.git'), 'gitdir: x');
    write(path.join(B, '.claude-state', 'session-kind', 'abc.json'), { launched: '2026-01-01T00:00:00Z', kind: 'technical', name: 'technical-general' });
    const at = (cwd) => spawnSync('node', [path.join(CORE, 'helpers', 'session-start.cjs'), 'start', '-', '--resume', 'abc'], { encoding: 'utf8', input: '', env, cwd }).stdout.trim();
    ok('in a repo of its own inside the brain claude is that repo\'s', at(path.join(B, 'core', 'helpers')) === `ARGS --resume abc IN ${path.join(B, 'core', 'helpers')}`, at(path.join(B, 'core', 'helpers')));
    ok('  ... in a folder of the brain it is the brain\'s', at(path.join(B, '.claude')).endsWith(`--name technical-general --resume abc IN ${B}`), at(path.join(B, '.claude')));
  }
}
console.log(`RESULT ${pass}/${total}`);
process.exitCode = pass === total ? 0 : 1;
