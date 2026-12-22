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
// The interpreters reading their script from a heredoc: [{ node, body }]. Line by line, an end line looked up by its first
// word: the one pattern this was took 247 s on 20 kB of a text that repeats `node <<` (review of #1174, 2026-12-22).
function interpHeredocs(cmd) {
  const lines = String(cmd).split('\n'), ends = new Map(), out = [];
  lines.forEach((l, i) => { const w = (/^[ \t]*(\w+)/.exec(l) || [])[1]; if (w) ends.has(w) ? ends.get(w).push(i) : ends.set(w, [i]); });
  for (let i = 0; i < lines.length; i++) {
    const at = /(?:^|[\s;&|(\/])(?:py|python[\d.]*|node)(?:\.exe)?\s/.exec(lines[i]);
    if (!at) continue;
    const rest = lines[i].slice(at.index);
    for (const m of rest.matchAll(/<<-?\s*(['"]?)(\w+)\1/g)) {
      const end = m.index < at[0].length ? undefined : (ends.get(m[2]) || []).find((k) => k > i + 1);
      if (end === undefined) continue;
      out.push({ node: /(?:^|[\s;&|(\/])node(?:\.exe)?\s/.test(rest.slice(0, m.index)), body: lines.slice(i + 1, end).join('\n') });
      i = end - 1; break;   // the end line may open the next one
    }
  }
  return out;
}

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

// Inline code passes only when EVERY call in it is a known read (deep review of #1073: a list of write calls missed
// `open(f,'r+')`, `Path(f).open('w')`, cpSync, fileinput). Perl and ruby are never read.
const READ_CALLS = new Set(('if for while in and or not return with as assert elif except lambda switch catch function def import from '
  + 'print load loads dumps read read_text read_bytes readline readlines readFileSync parse stringify log len str int float bool list dict '
  + 'set tuple sorted reversed enumerate range zip map filter forEach sum min max any all next iter repr type isinstance items keys '
  + 'values entries get join split strip lstrip rstrip splitlines startswith endswith lower upper format count index find search match '
  + 'fullmatch findall finditer group groups compile sub test includes slice trim append push extend exists is_file basename dirname resolve '
  + 'Path expanduser require exit toString').split(' '));
function readsOnly(code) {
  if (/[\])]\s*\(|\w`|\*\*?\w+\s*\)/.test(code)) return false;   // a computed callee, a tagged template, unpacked arguments
  const osByName = /\bos\s+as\b|\bfrom\s+os\s+import\b|=\s*os\s*(?:[;\n]|$)/.test(code);   // `import os as o; o.replace(a, b)` writes
  const own = new Set([...code.matchAll(/\b(?:def|function)\s+(\w+)/g)].map((m) => m[1]));
  // one start per word: without the lookbehind every split of a long word is tried (3000 hex digits took 15 s, the
  // claim gate ran into its time limit and the write passed)
  for (const m of code.matchAll(/(?<![\w.])((?:[\w.]*\.)?)(\w+)\s*\(/g)) {
    const [, on, fn] = m;
    let depth = 1; let i = m.index + m[0].length; const from = i;
    while (i < code.length && depth) { if (code[i] === '(') depth++; else if (code[i] === ')') depth--; i++; }
    const args = code.slice(from, i - 1);
    if (fn === 'open') {
      let flat = args; while (/\([^()]*\)/.test(flat)) flat = flat.replace(/\([^()]*\)/g, '');
      const opts = flat.split(',').slice(/\.$/.test(on) && !/\b(?:io|codecs)\.$/.test(on) ? 0 : 1).map((x) => x.trim()).filter(Boolean);
      if (opts.every((o) => /^(?:["']r[bt]?["']|(?:encoding|errors|newline)\s*=\s*["'][\w-]*["'])$/.test(o))) continue;
      return false;
    }
    if (fn === 'dump' && /,\s*sys\.stdout\b/.test(args)) continue;
    if (fn === 'write' && /stdout\.$/.test(on)) continue;
    if (fn === 'replace' && !osByName && !/\bos\.$/.test(on) && /^\s*(?:["'][^"'\n]*["']|\/[^\n]+\/\w*)\s*,/.test(args)) continue;   // str.replace(a, b)
    if (!READ_CALLS.has(fn) && !own.has(fn)) return false;
  }
  return true;
}

// The files Python code writes, when that is PROVEN: every `open(<path>, "w")` in it has a path put together from literals
// and from names bound once to such a path, and every other call in it is a known read (readsOnly). null = not proven.
// Strings are blanked first (text about code is no code); an f-string stays, what it runs is read.
function constantWrites(code) {
  const strings = [];
  let text = code.replace(/(?:\b([rbuf]{1,2}))?("""[\s\S]*?"""|'''[\s\S]*?'''|"(?:[^"\\\n]|\\[\s\S])*"|'(?:[^'\\\n]|\\[\s\S])*')|#[^\n]*/gi, (m, pre, str) => {
    if (!str) return '';
    if (/f/i.test(pre || '')) return /open|write/.test(m) ? '$' : `[${m.replace(/["'`]/g, ' ')}]`;
    const val = str.slice(/^(?:"""|''')/.test(str) ? 3 : 1, /^(?:"""|''')/.test(str) ? -3 : -1);
    if (/^[\w-]*$/.test(val)) return `${pre || ''}'${val}'`;
    strings.push(val);
    return `${pre || ''}'@${strings.length - 1}'`;
  });
  // the shell fills something in, a line goes on, or a quote has no partner
  if (/[$`\\]/.test(text) || /["']/.test(text.replace(/'@?[\w-]*'/g, ''))) return null;
  const bound = new Map([...text.matchAll(/(?:^|[;\n])[ \t]*(\w+)[ \t]*=(?!=)([^;\n]*)/g)].map((m) => [m[1], m[2]]));
  // `for ... n ... in` inside one stretch without : ; or a line end. Each word is looked for once, behind the one before: as
  // one pattern, 8 kB of `for p for p` took 7.7 s and the gate that asked ran into its limit (review of #1073)
  const looped = (n) => text.split(/[:;\n]/).some((part) => {
    let at = 0;
    return ['for', n, 'in'].every((w) => {
      const re = new RegExp(`\\b${w}\\b`, 'g'); re.lastIndex = at;
      const m = re.exec(part);
      if (m) at = re.lastIndex;
      return !!m;
    });
  });
  // bound by this one assignment and nowhere else: no second one, no tuple, loop, parameter, import or `as`
  const once = (n) => (text.match(new RegExp(`\\b${n}[ \\t]*[)\\]]*[ \\t]*(?:[-+*/%&|^@<>]{1,2}|:[^=\\n;]*)?=(?!=)|:=`, 'g')) || []).length === 1
    && !new RegExp(`(?:^|[;:\\n])[ \\t(\\[]*[\\w \\t,*]*\\b${n}[ \\t]*,[\\w \\t,*()\\[\\]]*=(?!=)`
      + `|\\b(?:as|import|global|nonlocal|case|del)\\b[^\\n;]*\\b${n}\\b|\\blambda\\b[^:]*\\b${n}\\b|\\bdef\\s+\\w+\\s*\\((?:[^:]|:(?!\\s*\\n))*\\b${n}\\b`).test(text) && !looped(n);
  const value = (expr, depth = 0) => {
    let out = '';
    for (const t of expr.split('+').map((x) => x.trim())) {
      const lit = /^(["'])(@?)([\w-]*)\1$/.exec(t);
      const v = lit ? (lit[2] ? strings[Number(lit[3])] : lit[3])
        : /^[A-Za-z_]\w*$/.test(t) && bound.has(t) && depth < 5 && once(t) ? value(bound.get(t), depth + 1) : null;
      // `~` only leads a home path; inside a word it is a name (Windows 8.3: RUNNER~1/...)
      if (v === null || !/^(?!~)[^\\$`{}*?\n]*$/.test(v)) return null;
      out += v;
    }
    return out;
  };
  const targets = [];
  let proven = true;
  text = text.replace(/(?<![\w.])open\s*\(([^()]*)\)/g, (m, inner) => {
    const [file, mode, ...opts] = inner.split(',').map((x) => x.trim());
    if (!/^(?:mode\s*=\s*)?["'][wax][bt+]*["']$/.test(mode || '') || !opts.every((o) => /^(?:encoding|errors|newline)\s*=\s*["'][@\w-]*["']$/.test(o))) return m;
    const v = value(file);
    if (v) targets.push(v); else proven = false;
    return 'sys.stdout';
  });
  // the only handles left that can be written are the resolved ones; a str.replace(a, b) has two arguments, Path.replace one
  text = text.replace(/\.(?:write|writelines|dump|close|flush)\s*\(/g, '.str(').replace(/(?<!\bos)\.replace\(\s*\w+\s*,(?!\s*\))/g, ".replace('',");
  return proven && readsOnly(text) ? targets : null;
}

// The literal paths inline code writes (python -c / node -e, or an interpreter reading its script from a heredoc).
function codeTargets(code, add, python) {
  if (!CODE_WRITES.test(code)) return;
  // a path put together from constants names its file: the other literals are read, or are text (2026-12-17: a script that
  // read a claimed file and wrote `S + 'copy.js'` in a scratch folder was held, every literal in it counted as a target)
  const proven = python && constantWrites(code);
  if (proven) { proven.forEach((p) => add(p, true)); return; }
  // a literal written directly (open("x", "w"), writeFileSync("x")) names the target; only when the code writes
  // through a variable are all its path-like literals taken (the replay incident: p="..."; open(p, "w"))
  const direct = [...code.matchAll(/(?:open|writeFileSync|appendFileSync)\s*\(\s*[rbuf]?["\x27]([^"\x27\n]+)["\x27]\s*,\s*["\x27]?[wax]?/g)]
    .filter((m) => !/open\s*\(\s*[rbuf]?["\x27][^"\x27]+["\x27]\s*\)/.test(m[0]) && (/writeFileSync|appendFileSync/.test(m[0]) || /["\x27][wax]/.test(m[0].slice(m[0].lastIndexOf(',')))))
    .map((m) => m[1]);
  if (direct.length) direct.forEach(add);
  else for (const m of code.matchAll(CODE_LITERALS)) if (looksPath(m[1])) add(m[1]);
}

function writeTargets(cmd, cwd) {
  const out = new Set();
  // with a cwd, targets come back absolute; a `cd <dir>` segment moves the base for the segments after it
  const path = require('path');
  let base = cwd || '';
  // `proven`: a path read whole from the code may hold a space; PATHLIKE refuses one, and a proven path has no fallback
  // behind it (deep read of #1143: `d+'my list~1.md'` lost its folder and passed)
  // (`forEach(add)` hands its index in here, so only `true` counts)
  const add = (w, proven) => {
    w = String(w || '').replace(/\)+$/, '');
    if (!w || SKIP_TARGET.test(w) || (proven !== true && !PATHLIKE.test(w))) return;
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
      codeTargets(ci >= 0 ? rest[ci + 1] || '' : '', add, /^py/i.test(prog));
    }
  }
  // an interpreter reading its script from a heredoc (`python3 - <<X`, allowed since 2026-12-06) writes what that script
  // writes; the body lines above were split into segments of their own and read as nothing (2026-12-15)
  for (const d of interpHeredocs(cmd)) {
    base = cwd || '';
    codeTargets(d.body, add, !d.node);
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

// THE COMMANDS READ TO THEIR END, HEREDOC INCLUDED (third review round of #1174, 2026-12-22). Two rounds listed the ways a
// heredoc body can run or be handed on, and each time a reviewer found another one. So it is the other way round: a command
// is read only when ALL of it has a shape listed here; any other gives null, and the caller reads every word as before. The
// list is what real commands of 21 days needed. A new line needs such a command AND the reason why nothing in the command
// can run the text or take file names from it.
//   a document: `cat > x.md <<'X'` or `>>`. Beside it the programs of BESIDE with exactly those arguments. None of them loads
//              a .md as its configuration or as code. A .md the harness loads (LOADED: a dot folder, a skill, a command, an
//              agent) is no document: its text can name what to run.
//   python:    `python3 - <<'X'` whose code starts no program (startsNothing), and beside it only `cd`. What it wrote is
//              not known here, and a program loads files it could have written: git its config, scp the ssh config, a second
//              python its modules - and is itself a file on the PATH.
//   both:      assignments to a name of one or two capitals (no variable of a shell, git or python has such a name).
// SCAN knows no nested command, bracket, brace, comment, `<`, other variable or unquoted end word: those give null. So does a
// CR anywhere: Git Bash ends a body at the end word plus CR and runs the lines behind it, bash on macOS and zsh do not.
const ANY = /^/;
const ARG = String.raw`[\w./~][\w./~-]*`;
const BESIDE = {
  cd: /^[\w./~$-]*$/, echo: ANY, ls: ANY, rm: ANY, head: ANY, tail: ANY, cut: ANY,
  grep: /^(?!(?:.* )?--)/,                     // ugrep, which some machines run as grep, has --filter=<command>
  git: new RegExp(`^(?:push|commit(?: (?:-q|-m \\S+|--|${ARG}))*|(?:status|check-ignore)(?: (?:-[a-z]+|--short|${ARG}))*)$`),
  node: new RegExp(`^${ARG}\\.[cm]?js(?: [\\w./~=-]+)*$`),
};
const LOADED = /(?:^|[/=])(?:\.[^./]|(?:skills|commands|agents)(?:\/|$))|[^/=]\$|\$\w+[^\w/]/i;   // also a name put together from variables
const SCAN = /'[^']*'|"(?:[^"\\$`]|\\[\w.]|\$(?:\?|[A-Z][A-Z0-9]?(?!\w)))*"|\$(?:\?|[A-Z][A-Z0-9]?(?!\w))|[\w \t\n.\/~*?=:,@%+[\]^;&|>-]|<<'(\w+)'\n/y;

// Python code that can start no program: only these modules, and none of the words that reach another one or run a text.
// Read over the whole body, strings included, so no quote can hide a word.
const PY_MODULES = /^(?:json|re|os|sys|glob|time|pathlib|collections|datetime)$/;
const PY_STARTS = /__|\.git|\.ssh|\bsys\.path\b|^[ \t\f]*#.*coding[:=]|\b(?:system|popen|exec\w*|spawn\w*|posix_spawn\w*|fork\w*|startfile|eval|getattr|attrgetter|\w*(?:globals|locals|builtins|modules)|vars|environ|putenv|breakpoint|(?<!re\.)compile)\b/im;
function startsNothing(body) {
  const code = body.normalize('NFKC');   // python reads a full-width letter as the plain one
  if (PY_STARTS.test(code)) return false;
  return [...code.matchAll(/\bimport\b/g)].length === [...code.matchAll(/^[ \t]*(?:import[ \t]([\w, \t]+)|from[ \t]+(\w+)[ \t]+import[ \t][\w, \t]+)$/gm)]
    .filter((m) => (m[1] || m[2]).split(',').every((x) => PY_MODULES.test(x.trim()))).length;
}

/** { text: the command without its heredocs, code: the python body, values: the assignments }, or null when it
 * is no command of the list above. */
function knownShape(cmd) {
  const s = String(cmd || '');
  if (/[\0\x01\r]/.test(s)) return null;
  const bodies = [];
  let text = '';
  for (let i = 0; i < s.length;) {
    SCAN.lastIndex = i;
    const m = SCAN.exec(s);
    if (!m) return null;
    i = SCAN.lastIndex;
    if (!m[1]) { text += m[0]; continue; }
    const end = `\n${m[1]}\n`, at = (s + '\n').indexOf(end, i - 1);
    if (at < 0) return null;
    bodies.push(s.slice(i, at));
    text += '\x01\n'; i = at + end.length;
  }
  const seps = [], written = [], values = [], places = [], beside = [];
  let n = 0, python = false, piped = false, blank = false;
  for (const [k, seg] of segments(text, seps).entries()) {
    const all = words(seg);
    if (!(blank && seps[k - 1] === '\n')) piped = seps[k - 1] === '|';   // a line that ends in `|` goes on in the next one
    blank = !all.length;
    // the output goes nowhere (`2>&1`, `>/dev/null`): the target of any other redirection could be a file that runs
    const ws = all.filter((x, j) => !(x.redirect && /^(?:&[12]|\/dev\/null)$/.test((all[j + 1] || {}).w)) && !(j && all[j - 1].redirect && /^(?:&[12]|\/dev\/null)$/.test(x.w)));
    if (ws.every((x) => /^[A-Z][A-Z0-9]?=/.test(x.w))) { values.push(...ws.map((x) => x.w)); continue; }
    // one blank between the words and a blank inside a word marked: the lists above see where a word ends
    const line = ws.map((x) => x.w.replace(/\s/g, '\x02')).join(' ');
    if (line.endsWith('\x01')) {
      const file = /^cat >>? ((?:[\w./~$-]*\/)?([\w.-]+\.md)) \x01$/.exec(line);
      if (file) { places.push(file[1]); written.push(file[2].toLowerCase()); }
      else if (/^python3(?: -)? \x01$/.test(line) && bodies.length === 1 && startsNothing(bodies[n])) python = true;
      else return null;
      n++; continue;
    }
    if (ws.some((x) => x.redirect)) return null;
    const [, prog, args] = /^(\S+) ?(.*)$/.exec(line) || [];
    if (!Object.hasOwn(BESIDE, prog) || !BESIDE[prog].test(args)) return null;
    if (prog === 'cd') places.push(args);
    beside.push({ prog, args, piped });
  }
  if (python && beside.some((x) => x.prog !== 'cd')) return null;
  if (written.length && [...places, ...values].some((p) => LOADED.test(p))) return null;
  // a script gets a document by name or on stdin
  if (beside.some((x) => x.prog === 'node' && (x.piped || written.some((f) => x.args.toLowerCase().includes(f))))) return null;
  return { text: text.replace(/\x01/g, ''), code: python ? bodies : [], values };
}

module.exports = { segments, knownShape, words, writeTargets, fromShellPath, commandWords };
