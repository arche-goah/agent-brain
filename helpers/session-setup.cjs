#!/usr/bin/env node
/**
 * session-setup.cjs - sets the start selection up on this machine: the brain's data file and the `claude` function of the
 * person's shell. Run as `session-start.cjs setup`.
 *
 * Why (operator, 2026-12-31, translated): "by default lead through the set-up and set it up. Only afterwards, on explicit
 * wish, deactivate or adjust again." In 2.2.0 the selection was there but set up by hand only, so a collaborator never saw it.
 *
 *   setup [--label <kind>=<name>]...   writes what is missing; a second run changes nothing
 *   setup --check                      one line per part (0 = set up, 1 = something is missing, 2 = could not be read)
 *   setup --off                        takes the function out and records `"off": true` in the brain's session-kinds.json
 *
 * The profile gets ONE marked block; a dated copy of the file is made before every write, and no copy = no write. A `claude`
 * function or alias that is not ours stays untouched, wherever it is defined (a new shell is asked, not only the file read);
 * the block is then printed. The brains stand in the block as fixed paths: a function that took the launcher of the folder
 * it is called in would run the code of any cloned repo before claude's own trust dialog. Without launcher or node the
 * function starts plain claude.
 *
 * How it reaches people: offer(), called by the prompt hook of session-kind.cjs at a session's first prompt, until this
 * machine is set up (`.claude-state/session-start-setup.json`), a session was started through the launcher here, or the
 * brain is switched off. Never in a one-shot run, in CI, in a cloud session or in a helper session. Texts: `setup_*` in
 * templates/rules-instance/session-kinds.json. Fixture: scripts/test-session-setup.cjs.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const BEGIN = '# >>> brain session-start >>>'; const END = '# <<< brain session-start <<<';
// never over a second begin: between a block that lost its end and a whole one stand the person's own lines
const BLOCK = new RegExp(`${BEGIN}(?:(?!${BEGIN})[\\s\\S])*?${END}`, 'g');
const REL = '.claude/rules/session-kinds.json';
const TEMPLATE = path.join(__dirname, '..', 'templates', 'rules-instance', 'session-kinds.json');
const kindsFile = (root) => path.join(root, REL);
const recordFile = (root) => path.join(root, '.claude-state', 'session-start-setup.json');
const launcherOf = (root) => path.join(root, 'core', 'helpers', 'session-start.cjs');
/** Only a missing file reads as null: an unreadable profile must never be taken for an empty one and written over. */
const read = (f) => { try { return fs.readFileSync(f); } catch (e) { if (e.code === 'ENOENT') return null; throw e; } };
const write = (f, text, enc) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, text, enc); };
const object = (s) => { let v; try { v = JSON.parse(s.replace(/^\uFEFF/, '')); } catch (e) { v = null; } if (!v || typeof v !== 'object' || Array.isArray(v)) throw new Error('no readable JSON, left as it is'); return v; };
/** The brain's data as it stands, null = no file yet. */
const brainData = (root) => { const raw = read(kindsFile(root)); return raw && object(raw.toString('utf8')); };

// ---------- the function
const sh = (s) => `'${s.replace(/'/g, "'\\''")}'`;
/** PowerShell 5.1 reads a profile without BOM in the machine's old code page: other signs than ASCII go in by number. */
const ps = (s) => { const t = `'${s.replace(/'/g, "''").replace(/[^\x20-\x7e]/g, (c) => `' + [char]0x${c.charCodeAt(0).toString(16)} + '`)}'`; return t.includes("' + [char]") ? `(${t})` : t; };
const ascii = (v) => JSON.stringify(v).replace(/[^\x20-\x7e]/g, (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));

/** The block for these brains. docs/session-start.md shows it word for word (the fixture compares). */
function block(kind, brains) {
  brains = [...brains].sort((a, b) => b.length - a.length || (a < b ? -1 : 1));  // the first match wins: a brain inside another one's folder stands before it
  const head = [BEGIN, '# Written by core/helpers/session-start.cjs setup, which also replaces it; setup --off takes it out.', `# brains: ${ascii(brains)}`, 'function claude {'];
  if (kind === 'powershell') {
    return [...head,
      `  $brain = @(${brains.map(ps).join(', ')}) | Where-Object { "$PWD\\".StartsWith("$_\\", [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1`,
      '  $launcher = "$brain\\core\\helpers\\session-start.cjs"',
      "  if ($brain -and ($args.Count -eq 0 -or $args[0] -cmatch '^(-r|--resume|[1-9])$') -and (Test-Path -LiteralPath $launcher) -and (Get-Command node -ErrorAction SilentlyContinue)) {",
      '    node $launcher start - @args',
      '  } else {',
      "    $exe = Get-Command claude -CommandType Application | Where-Object Extension -in '.exe', '.cmd' | Select-Object -First 1",
      '    # a function does not pass what is piped into it on by itself',
      '    if ($MyInvocation.ExpectingInput) { $input | & $exe.Source @args } else { & $exe.Source @args }',
      '  }',
      '}', END].join('\r\n');
  }
  // `function claude {`, not `claude() {`: with an alias of that name the second form breaks the whole profile
  return [...head,
    "  local launcher=''",
    '  case "$(pwd -P)/" in',
    ...brains.map((b) => `    ${sh(b + '/')}*) launcher=${sh(b + '/core/helpers/session-start.cjs')};;`),
    '  esac',
    '  if [[ -f "$launcher" && ( $# -eq 0 || "$1" == "-r" || "$1" == "--resume" || "$1" == [1-9] ) ]] && command -v node >/dev/null; then',
    '    node "$launcher" start - "$@"',
    '  else',
    '    command claude "$@"',
    '  fi',
    '}', END].join('\n');
}
/** Changes with every change of the text above: a block written by an older core is told once (offer). */
const blockId = () => require('crypto').createHash('sha1').update(block('posix', ['b']) + block('powershell', ['b'])).digest('hex').slice(0, 12);
const brainsIn = (cur) => { const m = /^# brains: (\[.*\])\s*$/m.exec(cur || ''); try { return JSON.parse(m[1]); } catch (e) { return []; } };  // CHECK-OK: a block without its list names no other brain; it is replaced as a whole

// ---------- the person's shells
const lastLine = (s) => String(s || '').replace(/\uFEFF/g, '').split(/\r?\n/).map((l) => l.trim()).filter(Boolean).pop() || '';
// the answer's form does not stand in the command: a profile that prints every command answered with it (delta read of #1347)
const MARK = /@@claude=([^@\n]*)@@/; const ASK = "printf '\\n@@%s=%s@@\\n'";
const ASK_PS = "'@@{0}={1}@@' -f 'claude', (Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1).CommandType";
/** What `claude` is in a NEW terminal: function, alias, other; null = could not be asked. Every shell marks its answer: a
 *  profile may print a title without a line end, or something at the exit, and a program it starts may hold the output open. */
function asked(cmd, args, env) {
  // detached: an interactive shell would otherwise take the terminal from this process
  // SIGKILL: an interactive shell outlives the default signal, a profile that hangs held the set-up (deep read of #1363)
  const r = spawnSync(cmd, args, { env, input: '', encoding: 'utf8', timeout: 20000, killSignal: 'SIGKILL', windowsHide: true, detached: process.platform !== 'win32' });
  const m = MARK.exec(r.stdout || '');
  if (!m) return null;  // no marked answer is no answer: nothing is written over what could not be seen
  const w = (m[1].split(/\W+/).filter(Boolean).pop() || '').toLowerCase();  // the last word: a DEBUG trap may print a title in front of it
  return ['function', 'alias'].includes(w) ? w : 'other';
}
/** [{name, kind, file, brain, now()}]: the profile each shell of this person really reads. */
function shells(root, platform = process.platform, env = process.env) {
  const home = os.homedir(); const out = [];
  if (platform === 'win32') {
    // one PowerShell cannot load its modules from the other's path (setup-shell-start.sh, measured 2026-09-30)
    const e = Object.fromEntries(Object.entries(env).filter(([k]) => k.toLowerCase() !== 'psmodulepath'));
    for (const exe of ['powershell.exe', 'pwsh.exe']) {
      const r = spawnSync(exe, ['-NoProfile', '-Command', '[Console]::OutputEncoding = [Text.Encoding]::UTF8; $PROFILE'], { env: e, input: '', encoding: 'utf8', timeout: 20000, windowsHide: true });
      const file = r.error ? '' : lastLine(r.stdout);
      if (file) out.push({ name: exe.replace('.exe', ''), kind: 'powershell', file, brain: root, now: () => asked(exe, ['-NoLogo', '-Command', ASK_PS], e) });
    }
    // Git Bash only where the person uses it; it is not asked: `bash` on PATH can be another system's
    const rc = path.join(home, '.bashrc');
    if (fs.existsSync(rc)) out.push({ name: 'bash', kind: 'posix', file: rc, brain: root.replace(/\\/g, '/').replace(/^([A-Za-z]):/, (m, d) => '/' + d.toLowerCase()), blind: true, now: () => null });
    return out;
  }
  const shell = env.SHELL || os.userInfo().shell || ''; const name = path.basename(shell); const login = platform === 'darwin';
  const brain = fs.realpathSync.native(root);  // as the disk spells it: the function compares with `pwd -P`
  const add = (file, query) => out.push({ name, kind: 'posix', file, brain, now: () => asked(shell, [login ? '-lic' : '-ic', `${ASK} claude "$(${query})"`], env) });
  if (name === 'zsh') add(path.join(env.ZDOTDIR || home, '.zshrc'), 'whence -w claude');
  if (name === 'bash') {
    // a login shell reads only the first of these, and .bashrc only when that file loads it
    const first = login && (['.bash_profile', '.bash_login', '.profile'].map((f) => path.join(home, f)).find((f) => fs.existsSync(f)) || path.join(home, '.bash_profile'));
    let loads = !first; try { loads = loads || String(read(first) || '').includes('bashrc'); } catch (e) { loads = false; }  // CHECK-OK: part() reads the same file and names why it cannot
    add(loads ? path.join(home, '.bashrc') : first, 'type -t claude');
  }
  return out;
}

/** The profile as text in which every byte survives a write: latin1, or UTF-16 as Windows PowerShell's `>` writes it. */
function profile(p) {
  const buf = read(p.file) || Buffer.alloc(0);
  if (buf[0] === 0xfe && buf[1] === 0xff) throw new Error('its encoding (UTF-16 BE) is not supported');
  const enc = buf[0] === 0xff && buf[1] === 0xfe ? 'utf16le' : 'latin1';
  const text = buf.toString(enc); const blocks = text.match(BLOCK) || [];
  const code = text.replace(BLOCK, '').split(/\r?\n/).filter((l) => !/^\s*#/.test(l)).join('\n');
  const own = [/\balias\s[^\n]*\bclaude=/, /\b(?:set|new)-alias\b[^\n]*\bclaude\b/i, /\bfunction\s+(?:global:)?claude(?![\w-])/i, /(?:^|[\s;&])claude\s*\(\s*\)/].some((rx) => rx.test(code));
  return { text, enc, blocks, broken: text.replace(BLOCK, '').includes(BEGIN), own };
}
/** The dated copy first; when that fails nothing is written. The new text is complete on the disk before it takes the
 *  profile's place (a full disk left an empty profile, deep read of #1347). A link (dotfiles repo) stays a link. */
function store(file, text, enc) {
  if (!fs.existsSync(file)) { write(file, text, enc); return ' (new file)'; }
  fs.accessSync(file, fs.constants.W_OK);  // a read-only profile stays one, and collects no copies
  const at = new Date().toISOString().replace(/[:.]/g, '-'); const copy = `${file}.${at}.bak`;
  const real = fs.realpathSync.native(file); const next = `${real}.${at}.new`; const made = [];
  const take = (to) => { fs.copyFileSync(real, to, fs.constants.COPYFILE_EXCL); made.push(to); };  // its mode with it
  try {
    take(copy);
    if (fs.statSync(real).nlink > 1) {  // a hard link (dotfiles repo) would be cut by the rename: written in place, put back on a failure
      try { fs.writeFileSync(real, text, enc); } catch (e) { fs.copyFileSync(copy, real); throw e; }
    } else { take(next); fs.writeFileSync(next, text, enc); fs.renameSync(next, real); }
  } catch (e) { for (const f of made) fs.rmSync(f, { force: true }); throw e; }
  return `, the file as it was: ${copy}`;
}

/** One shell -> {state: set | own | failed | missing, line, print?}. mode: setup | check | off. */
function part(p, mode) {
  const say = (state, line, print) => ({ state, line: `${p.name}: ${p.file} - ${line}`, print });
  const text = (brains) => Buffer.from(block(p.kind, brains), 'utf8').toString('latin1');
  try {
    let now = mode === 'off' ? null : p.now();
    const f = profile(p); const eol = p.kind === 'powershell' ? '\r\n' : '\n';  // read behind the question: a profile can take seconds to load
    const named = [...new Set(f.blocks.flatMap(brainsIn))]; const others = named.filter((b) => b !== p.brain);
    let n = 0; const put = (next) => f.text.replace(BLOCK, () => (n++ ? '' : next));  // one block, wherever more stand
    if (f.broken) return say('own', 'our block has lost its last line, left as it is: take it out by hand', mode === 'setup');
    if (mode === 'off') {
      if (!named.includes(p.brain)) return say('set', 'no function of ours for this brain, nothing changed');
      return say('set', `function taken out${store(p.file, others.length ? put(text(others)) : f.text.replace(new RegExp(`(?:\\r?\\n)?${BLOCK.source}\\r?\\n?`, 'g'), ''), f.enc)}`);
    }
    let did = 'function in place';
    if (!f.blocks.length && (f.own || ['function', 'alias'].includes(now))) return say('own', `a \`claude\` function or alias of the person's own is there${f.own ? '' : ' (it comes from another file)'}, left as it is`, mode === 'setup');
    if (!f.blocks.length && now === null && !p.blind) return say('failed', 'a new terminal gave no answer whether it has a `claude` of its own, so nothing was written', mode === 'setup');
    const next = text([...others, p.brain]);
    if (f.blocks.length !== 1 || f.blocks[0] !== next) {
      if (mode === 'check') return say('missing', f.blocks.length ? 'our function, not as this core writes it: run setup' : 'no function yet: run setup');
      did = `function ${f.blocks.length ? 'replaced' : 'written'}${store(p.file, f.blocks.length ? put(next) : `${f.text}${f.text && !f.text.endsWith('\n') ? eol : ''}${f.text ? eol : ''}${next}${eol}`, f.enc)}`;
      now = p.now();
    }
    if (now === null) return say('set', `${did}; ${p.blind ? 'not tried out in a new terminal' : 'a new terminal gave no answer whether it has it'}`);
    if (now === 'function') return say('set', `${did}; a new terminal has it`);
    return say('failed', `${did}, but a new terminal does not use it: ${now === 'alias' ? 'an alias `claude` wins over it' : p.kind === 'powershell' ? 'does the execution policy let the profile load? (Get-ExecutionPolicy; RemoteSigned for the current user is enough)' : 'does this shell read that file?'}`);
  } catch (e) { return say('failed', `${mode === 'check' ? 'could not be read' : 'nothing written'}: ${e.message}`, mode === 'setup'); }  // CHECK-OK: failed is a finding: it is printed, ends with 1 or 2, and the next session brings it up again
}

// ---------- the brain's file
/** Puts `"off": true` in or takes it out; the rest of the file stays as it stands. */
function setOff(root, on) {
  const raw = read(kindsFile(root)); const text = raw ? raw.toString('utf8') : '{}'; const { off, ...rest } = object(text);
  if ((off === true) === on) return;
  const want = on ? { off: true, ...rest } : rest;
  const at = text.indexOf('{') + 1;  // the file's own first brace, nothing behind it
  let next = on ? `${text.slice(0, at)}\n  "off": true,${text.slice(at)}` : text.replace(/\s*"off"\s*:\s*true\s*,/, '');
  let same = false; try { same = JSON.stringify(object(next)) === JSON.stringify(want); } catch (e) { same = false; }  // CHECK-OK: not the same = the file is written from its data instead
  if (!same) next = JSON.stringify(want, null, 2) + '\n';
  write(kindsFile(root), next);
}
/** The brain's file with only what is needed; one that is there stays. -> its line */
function brainFile(root, labels, wired) {
  const d = brainData(root); const names = Object.keys(labels).length > 0;
  if (d && d.off === true) setOff(root, false);
  if (d && Object.keys(d).some((k) => k !== 'off')) return `${REL}: ${d.off === true ? 'switched on again' : 'there already, left as it is'}${names ? ' (put the names in by hand)' : ''}`;
  if (d && d.off !== true && !names) return `${REL}: there already, left as it is`;
  // `ask` stays on: a session that did not come through the terminal selection is asked in the chat
  write(kindsFile(root), JSON.stringify({ ...(wired ? { resume_command: 'claude --resume {name}' } : {}), ...(names ? { kinds: labels } : {}) }, null, 2) + '\n');
  return `${REL}: written, commit it with the brain`;
}

// ---------- the texts of the selection in the person's language
/** What the terminal selection shows, in the shape of the brain's file. */
function texts() {
  const t = object(fs.readFileSync(TEMPLATE, 'utf8')); const { back, new: fresh, yes, helper, general } = t.words;
  return { helper_label: t.helper_label, kinds: Object.fromEntries(Object.entries(t.kinds).map(([k, v]) => [k, { intro: v.intro, general: { label: v.general.label, note: v.general.note } }])),
    words: { back, new: fresh, yes, helper, general }, opening_prompt: t.opening_prompt, screens: t.screens };
}
const marks = (s) => [...new Set(String(s).match(/\{\w+\}/g) || [])].sort().join(' ');
/** What is wrong with a translation: a key the selection does not have, another type, a lost or invented {mark}. */
function faults(got, want, at = '') {
  if (Array.isArray(want)) return Array.isArray(got) && got.every((x) => typeof x === 'string' && x.trim()) ? [] : [`${at}: a list of words`];
  if (typeof want === 'string') return typeof got !== 'string' || !got.trim() ? [`${at}: a text`] : marks(got) !== marks(want) ? [`${at}: keep ${marks(want) || 'it without {marks}'}`] : [];
  if (!got || typeof got !== 'object' || Array.isArray(got)) return [`${at || 'the file'}: an object`];
  return Object.keys(got).flatMap((k) => (Object.hasOwn(want, k) ? faults(got[k], want[k], at ? `${at}.${k}` : k) : [`${at ? `${at}.` : ''}${k}: not one of the texts`]));
}
const plainObject = (v) => v && typeof v === 'object' && !Array.isArray(v);
/** `add` laid under what the brain's file says already: a text somebody set by hand stays. */
const under = (own, add) => { const out = { ...own }; for (const [k, v] of Object.entries(add)) out[k] = !Object.hasOwn(out, k) ? v : plainObject(out[k]) && plainObject(v) ? under(out[k], v) : out[k]; return out; };
/** The texts of `got` that are not in `now`, by name. */
const stayed = (got, now, at = '') => Object.keys(got).flatMap((k) => (plainObject(got[k]) ? stayed(got[k], now[k] || {}, `${at}${k}.`) : JSON.stringify(got[k]) === JSON.stringify(now[k]) ? [] : [at + k]));
/** `--texts` prints them, `--texts <file>` takes the translation. */
function translate(root, file) {
  if (!file) return { code: 0, text: JSON.stringify(texts(), null, 2) };
  let d; try { d = brainData(root); } catch (e) { return { code: 2, text: `${REL}: ${e.message}` }; }  // CHECK-OK: said in one line, ends with 2, nothing is written
  if (!d || d.off === true) return { code: 1, text: `${REL}: ${d ? 'switched off' : 'missing'}, run setup first` };
  let got; try { const raw = read(path.resolve(file)); if (!raw) return { code: 2, text: `${file}: not there` }; got = object(raw.toString('utf8')); } catch (e) { return { code: 2, text: `${file}: ${e.message}` }; }  // CHECK-OK: said in one line, ends with 2, nothing is written
  const bad = faults(got, texts());
  if (bad.length) return { code: 1, text: ['nothing written, put this right first:', ...bad.map((b) => `  ${b}`)].join('\n') };
  const next = under(d, got); const stay = stayed(got, next);
  write(kindsFile(root), JSON.stringify(next, null, 2) + '\n');
  return { code: 0, text: `${REL}: texts taken over, commit it with the brain. What is not translated stays English${stay.length ? `\nset there before and left as they are (change them in the file): ${stay.join(', ')}` : ''}` };
}

/** -> {code, text} */
function setup(root, argv, platform, env) {
  root = path.resolve(root);  // `D:/x` from the environment: the PowerShell function compares with backslashes
  if (argv[0] === '--texts' && argv.length <= 2) return translate(root, argv[1]);
  const kinds = Object.keys(object(fs.readFileSync(TEMPLATE, 'utf8')).kinds); const labels = {}; let mode = 'setup';
  for (let i = 0; i < argv.length; i++) {
    const m = argv[i] === '--label' && /^(\w+)=(.*\S.*)$/.exec(argv[i + 1] || '');
    if (m && kinds.includes(m[1])) { labels[m[1]] = { label: m[2].trim() }; i++; } else if (['--check', '--off'].includes(argv[i]) && argv.length === 1) mode = argv[i].slice(2);
    else return { code: 2, text: `usage: session-start.cjs setup [--label <${kinds.join('|')}>=<name>]... | setup --texts [<file>] | setup --check | setup --off` };
  }
  if (!fs.existsSync(launcherOf(root))) return { code: 2, text: `${root} is no brain: core/helpers/session-start.cjs is not there` };
  const out = []; let code = 0;
  const step = (fn, bad) => { try { out.push(fn()); } catch (e) { code = bad; out.push(`${REL}: ${e.message}`); } };
  // recorded first: where the profile cannot be written, the selection and the question about it stay away all the same
  if (mode === 'off') step(() => { setOff(root, true); return `${REL}: switched off, commit it with the brain`; }, 1);
  if (mode === 'check') step(() => { const d = brainData(root); if (!d || d.off === true) code = 1; return `${REL}: ${!d ? 'missing' : d.off === true ? 'switched off' : 'there'}`; }, 2);
  const parts = shells(root, platform, env).map((p) => ({ p, r: part(p, mode) })); const has = (s) => parts.some((x) => x.r.state === s);
  if (mode === 'setup') {
    step(() => brainFile(root, labels, has('set')), 1);
    const names = [...require('./session-start.cjs').projects(root, require('./session-kind.cjs').load(root) || { projects: {} }).values()].map((x) => x.label);
    out.push(`projects it offers: ${names.join(', ') || 'none yet - type a new one at the start, or name them in the file'}`);
  }
  for (const { p, r } of parts) {
    out.push(r.line); if (r.print) out.push('', block(p.kind, [p.brain]), '');
    if (r.state !== 'set') code = Math.max(code, mode === 'check' && r.state === 'failed' ? 2 : 1);
  }
  if (!parts.length && mode !== 'off') { code = Math.max(code, 1); out.push('no function: this shell is neither zsh, bash nor PowerShell. The selection starts with: node core/helpers/session-start.cjs start -'); }
  if (mode === 'setup') {
    // what failed is brought up again by the next session; a function of the person's own is their choice and settled
    if (!has('failed') && fs.existsSync(kindsFile(root))) write(recordFile(root), JSON.stringify({ at: new Date().toISOString(), ...(has('set') ? { block: blockId() } : {}) }));
    out.push(`${has('set') ? 'It works from the next new terminal on. ' : ''}Adjust: core/docs/session-start.md. Switch off: session-start.cjs setup --off`);
  }
  return { code, text: out.join('\n') };
}

// ---------- the way to the person
/** A machine that is thrown away after the run: CI, a cloud session. */
const passing = () => process.env.CI || process.env.CLAUDE_CODE_REMOTE === 'true';
/** A run nobody sits in front of: `claude -p`, an SDK program, the GitHub action. */
const oneShot = () => /^(sdk-|claude-code-github-action)/.test(process.env.CLAUDE_CODE_ENTRYPOINT || '');

/** The text for a session's first prompt, '' = nothing to say. */
function offer(input, root) {
  if (oneShot() || passing() || !fs.existsSync(launcherOf(root))) return '';
  const own = brainData(root);  // a file only its owner can mend throws: the hook then says nothing
  if (own && own.off === true) return '';
  const K = require('./session-kind.cjs'); const rec = K.readJson(recordFile(root));
  const old = rec && rec.block && ![rec.block, rec.told].includes(blockId());
  if (rec && !old) return '';
  const tp = input.transcript_path || ''; const file = K.stateFile(root, K.sidOf(tp, input.session_id)); const given = K.readJson(file) || {};
  if (given.setup || given.helps || (!rec && require('./session-start.cjs').sessions(root).length)) return '';  // a start through the launcher proves it is wired here
  write(file, JSON.stringify({ ...given, setup: true }));  // looked at once per session: the transcript can be long
  if (!K.firstPrompt(tp) || require('./session-scope.cjs').scopeOf(root, tp || 'none', [{ s: String(input.prompt || '') }])) return '';
  const text = object(fs.readFileSync(TEMPLATE, 'utf8')); const command = `node "${path.join(__dirname, 'session-start.cjs')}" setup`;
  if (old) { write(recordFile(root), JSON.stringify({ ...rec, told: blockId() })); return K.fill(text.setup_outdated, { command }); }
  return K.fill(K.fill(text.setup_context, { names: own ? text.setup_names_there : text.setup_names }), { command });
}

module.exports = { block, blockId, shells, setup, texts, offer, oneShot, ps };
