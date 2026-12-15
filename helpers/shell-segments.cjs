/**
 * Shell command segments: a command line split at newline ; && || | & $( ( — only OUTSIDE quotes.
 *
 * WHY (measured 2026-10-28 on the macOS instance): shared-working-copy-guard split `git commit -m
 * "gate (alpha, …)" -- <paths>` at the "(" inside the message, the pathspec landed in another
 * segment, and a path-scoped commit was refused as "no pathspec" (twice in a row; `-F <file>` passed).
 * absence-gate split `grep -E "a|b" dir` at the "|" inside the pattern the same way. One splitter for
 * every helper that cuts a command into its parts.
 */
'use strict';

function segments(cmd) {
  const s = String(cmd || '');
  const out = [];
  let cur = '';
  let q = null;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (q) {
      if (c === '\\' && q === '"' && i + 1 < s.length) { cur += c + s[++i]; continue; }
      if (c === q) q = null;
      cur += c;
      continue;
    }
    if (c === '"' || c === "'") { q = c; cur += c; continue; }
    const two = s.slice(i, i + 2);
    if (two === '&&' || two === '||' || two === '$(') { out.push(cur); cur = ''; i++; continue; }
    if (c === '\n' || c === ';' || c === '|' || c === '&' || c === '(') { out.push(cur); cur = ''; continue; }
    cur += c;
  }
  out.push(cur);
  return out;
}

/** Words of one segment, quote-aware: quotes are removed, a quoted word stays one word (`q` marks it was quoted). */
function words(seg) {
  const out = [];
  let cur = '', q = null, quoted = false, any = false;
  const push = () => { if (any) out.push({ w: cur, q: quoted }); cur = ''; quoted = false; any = false; };
  for (let i = 0; i < seg.length; i++) {
    const c = seg[i];
    if (q) {
      if (c === '\\' && q === '"' && i + 1 < seg.length) { cur += seg[++i]; continue; }
      if (c === q) { q = null; continue; }
      cur += c; continue;
    }
    if (c === '"' || c === "'") { q = c; quoted = true; any = true; continue; }
    if (/\s/.test(c)) { push(); continue; }
    if (c === '>' ) {                       // a redirection is its own word: >, >>, 2>, &>
      if (any && !/^[0-9&]$/.test(cur)) push();
      let op = (any ? cur : '') + '>'; cur = ''; any = false; quoted = false;
      if (seg[i + 1] === '>') { op += '>'; i++; }
      out.push({ w: op, q: false, redirect: true });
      continue;
    }
    cur += c; any = true;
  }
  push();
  return out;
}

const SKIP_TARGET = /^(\/dev\/(null|stdout|stderr|tty)|&\d*|-)$/;
// a path-like word: has a slash or a file extension, no shell expansion we cannot resolve
const PATHLIKE = /^[^\s$`*?{}]+$/;
const looksPath = (w) => PATHLIKE.test(w) && (w.includes('/') || /\.[A-Za-z0-9]{1,6}$/.test(w));
// inline code that writes a file (python -c / node -e): the literal paths in it are its targets
const CODE_WRITES = /open\s*\([^)]*,\s*["'][wax]b?\+?["']|\.write_text\s*\(|\.write_bytes\s*\(|writeFileSync\s*\(|appendFileSync\s*\(|shutil\.(copy|move)|os\.(remove|rename|replace)\s*\(/;
const CODE_LITERALS = /["']([^"'\n]{2,300})["']/g;

/**
 * The files a command line WRITES (2026-12-05, machinery reduction plan: gates read a path or pattern anywhere in the
 * text - a grep pattern, a quoted register line - as the call's target, and a claim gate read no shell write at all, so a
 * `python -c` write went into another session's claimed ledger). Read from the command's structure: redirections
 * (> >> 2> &>), `tee`, the destination of cp/mv/install, `sed -i`, touch/truncate/rm, and the literal paths of inline
 * code that writes a file (python -c, node -e). Quoted text that is not such an argument (a grep pattern, an echo, a
 * commit message) is never a target. Unresolvable words ($VAR, globs) are left out - a debt, not a guess.
 */
// A Git Bash word carries MSYS paths: `/d/w/x` is `D:/w/x`, `/tmp/x` is the user's temp folder. Node resolves both
// against the cwd's drive (`D:\d\w\x`, `D:\tmp\x`), so a shell write into a claimed file went unseen (Windows review of
// #832, measured). Only on win32; elsewhere the word is returned as it is.
function fromShellPath(p, platform = process.platform) {
  if (platform !== 'win32') return p;
  const m = /^\/([a-zA-Z])(\/.*)?$/.exec(p);
  if (m) return `${m[1].toUpperCase()}:${m[2] || '/'}`;
  const t = /^\/tmp(\/.*)?$/.exec(p);
  return t ? require('os').tmpdir().replace(/\\/g, '/') + (t[1] || '') : p;
}

function writeTargets(cmd, cwd) {
  const out = new Set();
  // with a cwd, targets come back absolute; a `cd <dir>` segment moves the base for the segments after it
  const path = require('path');
  let base = cwd || '';
  const add = (w) => {
    w = String(w || '').replace(/\)+$/, '');
    if (!w || SKIP_TARGET.test(w) || !PATHLIKE.test(w)) return;
    w = fromShellPath(w);
    if (base && !w.startsWith('~')) w = path.resolve(base, w);
    out.add(w);
  };
  for (const seg of segments(cmd)) {
    const ws = words(seg);
    if (base && ws[0] && ws[0].w === 'cd' && ws[1] && PATHLIKE.test(ws[1].w) && !ws[1].w.startsWith('~')) { base = path.resolve(base, fromShellPath(ws[1].w)); continue; }
    for (let i = 0; i < ws.length; i++) if (ws[i].redirect && ws[i + 1] && !ws[i + 1].redirect) add(ws[i + 1].w);
    // drop the redirection targets from the argument list
    const args = [];
    for (let i = 0; i < ws.length; i++) { if (ws[i].redirect) { i++; continue; } args.push(ws[i]); }
    let k = 0;
    while (k < args.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(args[k].w)) k++;     // VAR=value prefixes
    if (args[k] && /^(env|command|sudo|nice|time)$/.test(args[k].w)) k++;
    const prog = args[k] ? args[k].w.split('/').pop() : '';
    const rest = args.slice(k + 1).map((x) => x.w);
    const files = rest.filter((w) => w && !w.startsWith('-'));
    if (prog === 'tee') files.forEach(add);
    else if (/^(cp|mv|install|rsync)$/.test(prog) && files.length >= 2) add(files[files.length - 1]);
    else if (/^(touch|truncate|rm|unlink|mkdir)$/.test(prog)) files.forEach(add);
    else if (prog === 'sed' && rest.some((w) => /^-[a-zA-Z]*i/.test(w) || w === '--in-place')) {
      // the script is the word after -e / -f, or else the first non-option word; the rest are the edited files
      const f = []; let script = rest.some((w) => w === '-e' || w === '-f');
      for (let i = 0; i < rest.length; i++) {
        if (rest[i] === '-e' || rest[i] === '-f') { i++; continue; }
        if (!rest[i] || rest[i].startsWith('-')) continue;
        if (!script) { script = true; continue; }
        f.push(rest[i]);
      }
      f.forEach(add);
    }
    else if (/^(python3?|node|perl|ruby)$/.test(prog)) {
      const ci = rest.findIndex((w) => w === '-c' || w === '-e');
      const code = ci >= 0 ? rest[ci + 1] || '' : '';
      if (CODE_WRITES.test(code)) {
        // a literal written directly (open("x", "w"), writeFileSync("x")) names the target; only when the code writes
        // through a variable are all its path-like literals taken (the replay incident: p="..."; open(p, "w"))
        const direct = [...code.matchAll(/(?:open|writeFileSync|appendFileSync)\s*\(\s*[rbuf]?["\x27]([^"\x27\n]+)["\x27]\s*,\s*["\x27]?[wax]?/g)]
          .filter((m) => !/open\s*\(\s*[rbuf]?["\x27][^"\x27]+["\x27]\s*\)/.test(m[0]) && (/writeFileSync|appendFileSync/.test(m[0]) || /["\x27][wax]/.test(m[0].slice(m[0].lastIndexOf(',')))))
          .map((m) => m[1]);
        if (direct.length) direct.forEach(add);
        else for (const m of code.matchAll(CODE_LITERALS)) if (looksPath(m[1])) add(m[1]);
      }
    }
  }
  return [...out];
}

// COMMAND WORDS (2026-12-12, macOS instance): a rule about RUNNING a script reads the programs the line runs, not its
// text. The foreground rule for the two lint wrappers matched a script name that stood only in a quoted register value
// after "(" ("... (core-push-lint.sh writes <sha>.red; ...)") - three holds that day, none ran a lint; the regex took the
// "(" inside the quotes for a subshell. A rule with `command_word` (a regex on the program's file name) is tested
// against the first word of every segment (shell-segments.cjs: split only outside quotes) after assignments and the
// wrappers env/command/exec/nohup/time/bash/sh/zsh and the loop keywords. A quoted word in that place is the program
// too (review of #1030: excluding it let `bash "core/scripts/x.sh"` pass); `$X` / `${X}` inside the word is expanded
// from an assignment of the same line (`L=<path>; bash "$L"`, `D=<dir>; bash "$D/x.sh"`), a variable left unresolved
// names no program; a subshell's `(` `)` and backticks around the word are dropped (`(x.sh)`, `$(x.sh)`).
// Moved here from mechanism-guard.cjs for its second reader, git-target.cjs (delta review of #1043 at 6e042391: a
// first-word test missed `{ source f; }`, `then . f`, `builtin source f`, `x=1 source f`); `{`, `elif` and `builtin`
// joined the wrappers then.
const WRAPPER_WORDS = new Set(['env', 'command', 'exec', 'nohup', 'time', 'bash', 'sh', 'zsh', 'until', 'while', 'if',
  'then', 'elif', 'do', 'else', '!', '{', 'builtin']);
function commandWords(cmd) {
  const vars = {}; const out = [];
  for (const seg of segments(cmd)) {
    const ws = words(seg);
    let i = 0, afterWrapper = false;
    for (; i < ws.length; i++) {
      const a = /^([A-Za-z_]\w*)=(.*)$/.exec(ws[i].w);
      if (a) { vars[a[1]] = a[2]; afterWrapper = false; continue; }
      if (!ws[i].q && WRAPPER_WORDS.has(ws[i].w)) { afterWrapper = true; continue; }
      if (afterWrapper && !ws[i].q && ws[i].w.startsWith('-')) continue;   // env -i, bash -x
      break;
    }
    if (i >= ws.length) continue;
    const w = ws[i].w.replace(/\$\{?([A-Za-z_]\w*)\}?/g, (m, n) => (vars[n] !== undefined ? vars[n] : m))
      .replace(/^[(`]+/, '').replace(/[)`;]+$/, '');
    if (w && !/^\$\{?[A-Za-z_]\w*\}?$/.test(w)) out.push(w);
  }
  return out;
}

module.exports = { segments, words, writeTargets, fromShellPath, commandWords };
