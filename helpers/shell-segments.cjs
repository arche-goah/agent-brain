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

// `seps` (optional array) receives the separator behind each segment but the last (`|&` as `|`).
function segments(cmd, seps = []) {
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
    // an escaped quote opens nothing, and an apostrophe in a comment neither (deep review of #1073: `grep \\" x; ...` and
    // `ls # don't` made the following commands one quoted argument)
    if (c === '\\' && /[\\"']/.test(s[i + 1] || '')) { cur += c + s[++i]; continue; }
    if (c === '#' && (i === 0 || /[\s;|&()]/.test(s[i - 1]))) { while (i + 1 < s.length && s[i + 1] !== '\n') i++; continue; }
    if (c === '"' || c === "'") { q = c; cur += c; continue; }
    const two = s.slice(i, i + 2);
    if (two === '&&' || two === '||' || two === '$(' || two === '|&') { out.push(cur); seps.push(two === '|&' ? '|' : two); cur = ''; i++; continue; }
    if (c === '|' && s[i - 1] === '>') { cur += c; continue; }   // `>|` is a redirect (clobber), not a pipe
    if (c === '&' && (s[i - 1] === '>' || s[i + 1] === '>')) { cur += c; continue; }   // `>&` and `&>` are redirects
    if (c === '\n' || c === ';' || c === '|' || c === '&' || c === '(') { out.push(cur); seps.push(c); cur = ''; continue; }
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
      // in double quotes a backslash escapes only these and stays before anything else: "C:\x\y" (review of #1073)
      if (c === '\\' && q === '"' && /[$`"\\]/.test(seg[i + 1] || '')) { cur += seg[++i]; continue; }
      if (c === q) { q = null; continue; }
      cur += c; continue;
    }
    if (c === '\\' && /["']/.test(seg[i + 1] || '')) { cur += seg[++i]; any = true; continue; }
    if (c === '\\' && seg[i + 1] === '\\') { cur += c + seg[++i]; any = true; continue; }
    if (c === '"' || c === "'") { q = c; quoted = true; any = true; continue; }
    if (/\s/.test(c)) { push(); continue; }
    if (c === '>' ) {                       // a redirection is its own word: >, >>, 2>, &>
      if (any && !/^[0-9&]$/.test(cur)) push();
      let op = (any ? cur : '') + '>'; cur = ''; any = false; quoted = false;
      if (seg[i + 1] === '>') { op += '>'; i++; }
      else if (seg[i + 1] === '|') i++;   // `>|` writes like `>`
      else if (seg[i + 1] === '&' && !/[\d-]/.test(seg[i + 2] || '')) i++;   // `>& f` too; `2>&1` is no file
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
// interpreter names: python, python3, python3.12, the Windows launcher py, node, perl, ruby (an .exe suffix too)
const INTERP = /^(?:py|python[\d.]*|node|perl|ruby)(?:\.exe)?$/i;
// an interpreter reading its script from a heredoc: m[3] is the body
const INTERP_HEREDOC = /(?:^|[\s;&|(\/])(?:py|python[\d.]*|node)(?:\.exe)?\s[^\n]*?<<-?\s*(['"]?)(\w+)\1[^\n]*\n([\s\S]*?)\n[ \t]*\2\b/g;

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

// The literal paths inline code writes (python -c / node -e, or an interpreter reading its script from a heredoc).
function codeTargets(code, add) {
  if (!CODE_WRITES.test(code)) return;
  // a literal written directly (open("x", "w"), writeFileSync("x")) names the target; only when the code writes
  // through a variable are all its path-like literals taken (the replay incident: p="..."; open(p, "w"))
  const direct = [...code.matchAll(/(?:open|writeFileSync|appendFileSync)\s*\(\s*[rbuf]?["\x27]([^"\x27\n]+)["\x27]\s*,\s*["\x27]?[wax]?/g)]
    .filter((m) => !/open\s*\(\s*[rbuf]?["\x27][^"\x27]+["\x27]\s*\)/.test(m[0]) && (/writeFileSync|appendFileSync/.test(m[0]) || /["\x27][wax]/.test(m[0].slice(m[0].lastIndexOf(',')))))
    .map((m) => m[1]);
  if (direct.length) direct.forEach(add);
  else for (const m of code.matchAll(CODE_LITERALS)) if (looksPath(m[1])) add(m[1]);
}

// `unresolved` (optional array): a target word left out because it holds `$VAR`, `~` or a glob is pushed there, so a
// reader that must fail closed (mechanism-guard `writes_to`) can still see it.
function writeTargets(cmd, cwd, unresolved) {
  const out = new Set();
  // with a cwd, targets come back absolute; a `cd <dir>` segment moves the base for the segments after it
  const path = require('path');
  let base = cwd || '';
  const add = (w) => {
    w = String(w || '').replace(/\)+$/, '');
    if (w && !SKIP_TARGET.test(w) && !PATHLIKE.test(w) && unresolved) unresolved.push(w);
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
    else if (INTERP.test(prog)) {
      const ci = rest.findIndex((w) => w === '-c' || w === '-e');
      codeTargets(ci >= 0 ? rest[ci + 1] || '' : '', add);
    }
  }
  // an interpreter reading its script from a heredoc (`python3 - <<X`, allowed since 2026-12-06) writes what that script
  // writes; the body lines above were split into segments of their own and read as nothing (2026-12-15)
  for (const m of String(cmd).matchAll(INTERP_HEREDOC)) {
    base = cwd || '';
    codeTargets(m[3], add);
  }
  return [...out];
}

module.exports = { segments, words, writeTargets, fromShellPath, INTERP, INTERP_HEREDOC };
