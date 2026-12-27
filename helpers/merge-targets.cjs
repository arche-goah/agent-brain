/**
 * merge-targets.cjs - which PRs does this shell command merge? The ONE reader for merge-request-gate,
 * content-review-gate, core-merge-lint-gate and (its own-PR rule) mechanism-guard. Library, no hook.
 *
 * WHY: three gates read the same call three ways (review of #1057, Windows instance), only the first merge of a command
 * was checked, and a repo or number in a variable was "nothing checked" (2026-12-23). The first fix read variables and
 * loops anywhere in the text: a loop that only LOOKED at PRs gave its numbers to the merge loop behind it, so the gates
 * checked the wrong PRs and said nothing (second read of #1231). So the command is walked in its order, as the shell runs
 * it: an assignment counts from where it stands, `NAME=value` in front of a call for that call alone, a loop between its
 * `for` and `done`, a `cd` until the next one or the end of its `( )`, and a text the shell runs (`$( )`, `bash -c`) where
 * it stands. A value that differs by the way the command takes (a branch, `&&`, a pipe stage, a `while` body, `read`) or
 * that something else may change (touched(): `let`, `eval`, a file read in, ...) is unknown, never the last one read:
 * naming the wrong PR is worse than naming none.
 *
 * targets(cmd, ps, cwd) -> [{ repo, nr }], each PR once, in the order of the calls. The list carries `unread`: the calls
 * it saw and could not resolve (the PR of the branch, a clone that is gone), so a gate can name them instead of passing
 * them in silence, and `blind`: those of them whose number or repo is a variable or a loop value only the running command
 * knows. Such a call can be written with its numbers; merge-request-gate holds it (2 of 2050 merge commands).
 * A text that is run (`eval`, `bash -c`, `trap`) is read as the shell hands it over: what double quotes fill in is filled
 * in first, `bash -c` knows exported names only, a `trap` none. A name that could be written anywhere this walk reads no
 * assignment has no value in the whole command (oddNames()); a name nobody can follow takes all with it (unsureSh()).
 * The directory is one of these values (DIR): `cd a || cd b` leaves it unknown, and the call stands in `unread`.
 * A text that cannot be taken apart gives its one call from the line; with a second call or a number in a variable it
 * gives none and is `blind`.
 * Not seen at all: a call by another name (`alias`, `$G pr merge`, `gh @a`, `Start-Process gh`), what `xargs` appends, and
 * a script file this command does not write itself, one it renames or runs through `xargs`, `find` or a glob,
 * and a directory such a file changes (`. ./env.sh`).
 * Fixture: scripts/merge-targets-test.cjs, which also runs random programs through the real shell and compares.
 */
const path = require('path');
const { execFileSync } = require('child_process');
const { withoutCommentsPs, shellSegments, ranTexts, substitutions, isGh, nativePath } = require('./published-text.cjs');
const { slug } = require('./pr-repo.cjs');

const VALUE_FLAGS = new Set(['-R', '--repo', '-b', '--body', '-F', '--body-file', '-t', '--subject', '-A',
  '--author-email', '--match-head-commit']);
const REPO_FLAG = /^(?:--repo|-[dmrs]*R)$/;
const REDIRECT = /^(?:\d*|&)[<>]/;
/** The target of one call from its words, `gh` first: a PR URL, or a number with --repo. null = not in the words. */
function mergeTarget(w) {
  let repo = '';
  let sel = '';
  for (let i = 3; i < w.length; i++) {
    const x = String(w[i]);
    const glued = /^(?:--repo=|-[dmrs]*R=?)(.+)$/.exec(x);   // --repo=V, -R=V, -RV, -sRV
    if (glued) { repo = glued[1]; continue; }
    if (REPO_FLAG.test(x)) { repo = w[++i] || ''; continue; }
    if (VALUE_FLAGS.has(x) || /^-[dmrs]+[AbFt]$/.test(x)) { i++; continue; }   // -t V, -st V
    if (REDIRECT.test(x)) { if (/[<>]$/.test(x)) i++; continue; }   // `2>&1`, `> file`
    if (!x.startsWith('-') && !sel) sel = x;
  }
  const url = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)(?:[/?#].*)?$/.exec(sel);   // also .../files, #issuecomment-1
  if (url) return { repo: url[1], nr: url[2] };
  const slug = /^(?:https?:\/\/)?(?:[\w.-]+\/)?([\w.-]+\/[\w.-]+?)(?:\.git)?$/.exec(repo);   // gh's [HOST/]OWNER/REPO, or a URL
  const nr = /^#?(\d+)$/.exec(sel);
  return nr && slug ? { repo: slug[1], nr: nr[1] } : null;
}

/** Variables of `x` from `env`, then from the environment; null while one stays unknown or a `$( )` is in it. The value of
 *  a running loop is a mark (\x01<loop>\x01) that call() fills in, once per value. PowerShell names have no case. */
function expand(x, env, ps) {
  if (/\$\(|`/.test(x) || (ps && /\$\w+(?:\[|\.\w)/.test(x))) return null;   // $a[1], $p.n
  let unknown = false;
  const out = String(x).replace(ps ? NAME_PS : NAME, (all, a, b) => {
    const name = a || b;
    const v = name && lookup(name, env, ps);
    if (v === undefined || v === null) unknown = true;
    return String(v);
  });
  return unknown ? null : out;
}
const NAME = /\$(?:\{(\w+)\}|(\w+)|[^\s\w])/g;
const NAME_PS = /\$(?:\{((?:\w+:)?\w+)\}|((?:\w+:)?\w+)|[^\s\w])/g;
const key = (name, ps) => (ps ? name.toLowerCase().replace(/^(?:script|global|local|private|using):/, '') : name);
function lookup(name, env, ps) {
  const id = key(name, ps);
  if (env.has(id)) return env.get(id);
  if (env.has(ANY) && !/^(?:env:)?(?:GH_REPO|HOME|USERPROFILE)$/i.test(name)) return null;
  if (ps && !id.startsWith('env:')) return id === 'home' ? process.env.HOME || process.env.USERPROFILE : undefined;
  return name === '_' ? undefined : process.env[ps ? name.slice(4) : name];   // $_ is each shell's own
}
const OUT = '\0out:';   // in a variable map: this name is exported, so a `bash -c` knows it
const UNKNOWN = '$\x03';   // in a text: a value nobody knows, no name of any shell
/** The word a shell hands on, from its raw text: '..' as it stands, the rest with its variables filled in. */
function given(raw, env, ps) {
  const fill = (t) => substitutions(t).reduce((x, b) => x.split(`$(${b})`).join(UNKNOWN).split(`\`${b}\``).join(UNKNOWN), t)
    .replace(ps ? /`([\s\S])|\$(?:\{((?:\w+:)?\w+)\}|((?:\w+:)?\w+)|\{[^}]*\})/g : /\\([$"`\\\n])|\$(?:\{(\w+)\}|(\w+)|\{[^}]*\})/g, (all, esc, a, b) => {
      if (esc !== undefined) return esc;
      const v = a || b ? lookup(a || b, env, ps) : null;
      return v === null || v === undefined ? UNKNOWN : v;
    });
  return raw.replace(/'([^']*)'|"((?:[^"\\]|\\[\s\S])*)"|([^'"]+)/g, (all, plain, quoted, bare) => (plain !== undefined ? plain : fill(quoted !== undefined ? quoted : bare)));
}
/** PowerShell with a block that runs elsewhere, or later: a function, a script block. */
function blocksPs(cmd) {
  if (/(?:^|[\s;{}|&(])(?:function|filter|workflow)\s+[\w:-]+/i.test(cmd)) return true;
  const bare = cmd.replace(/"(?:[^"`]|`[\s\S])*"|'[^']*'|\$\{[^}]*\}/g, '""');
  for (const m of bare.matchAll(/\{/g)) if (!/(?:\)|@|(?:^|[\s;{}])(?:else|try|catch|finally|do))$/i.test(bare.slice(0, m.index).trimEnd())) return true;
  return false;
}

/** A command in which a text can become code or arithmetic: without one of these, `echo "n=$n"` or an awk text writes nothing. */
const EVALUATES = /(?:^|[\s;&|({!])(?:eval|source|\.|let|declare|typeset|local|integer|trap)\s|\(\(|\$\[|\w\[|\[\[[^\]]{0,500}\s-(?:eq|ne|lt|le|gt|ge)\s|\(\[|\$\{\w+:[^-=+?]/;
/** The names of a command this reader never takes a value of, however plain the assignment in front of the call is.
 *  A list of the ways a value can change has no end (four reviews of #1231, each found new ones), so it is asked the other
 *  way round: a name is known only while every write of it stands where the walk reads it. Any other place that could
 *  write it (a quoted `n=5`, a subscript, `$[ ]`, a trap; in PowerShell the bare name, `[ref]`, a `param`) takes it out for the whole command. */
function oddNames(cmd, ps) {
  const odd = new Set(); const put = (n) => odd.add(key(n, ps));
  if (ps) {
    const names = new Set([...cmd.matchAll(/\$\{?((?:\w+:)?\w+)/g)].map((m) => key(m[1], ps)));
    // by its name: `Get-Variable n`, `variable:n`, `-OutVariable n`; in quotes where the text is the name, or the command
    // has a way to a variable by its name. Not a flag (`-n`), not a word of the gh call itself.
    const byName = /variable|\biex\b|invoke-expression|sessionstate/i.test(cmd);
    const text = cmd.replace(/\bgh(?:\.exe)?\s+pr\b/gi, '').replace(/"(?:[^"`]|`[\s\S])*"|'[^']*'/g, (q) => (byName || /^.\w+.$/.test(q) ? q : '""'));
    for (const m of text.matchAll(/(?<![\w$-]|\$\{|\$\w+:)\w+/g)) if (names.has(m[0].toLowerCase())) put(m[0]);
    for (const m of cmd.matchAll(/\[ref\]\s*\$\{?((?:\w+:)?\w+)/gi)) put(m[1]);
    for (const m of cmd.matchAll(/\bparam\s*\(|(?:function|filter)\s+[\w:-]+\s*\(/gi)) {   // a parameter: its value comes from the caller
      let depth = 1; let i = m.index + m[0].length; const from = i;
      for (; i < cmd.length && depth; i++) depth += cmd[i] === '(' ? 1 : cmd[i] === ')' ? -1 : 0;
      for (const x of cmd.slice(from, i).matchAll(/\$(\w+)/g)) put(x[1]);
    }
    if (blocksPs(cmd)) {   // a block runs where it is called: a name set in two places is unknown beside one
      const once = new Set();
      for (const m of cmd.matchAll(/\$\{?((?:\w+:)?\w+)\}?\s*(?:(?:[-+*\/%]|\?\?)?=(?!=)|\+\+|--|in\b)|(?:\+\+|--)\$(\w+)/gi)) { const n = key(m[1] || m[2], ps); if (once.has(n)) put(n); once.add(n); }
    }
    return odd;
  }
  const WRITE = /(?<![\w$])([A-Za-z_]\w*)(?:\[[^\]]*\])?(?:\s*(?:[-+*\/%&|^]|<<|>>)?=(?![=~])|\+\+|--(?=[\s;)\]]|$))|(?:\+\+|--)([A-Za-z_]\w*)/g;
  const evaluatesIn = (text) => EVALUATES.test(text.replace(/"(?:[^"\\]|\\[\s\S])*"|'[^']*'/g, (q) => (/^"[\s\S]*(?:\$[(\[{]|`)/.test(q) || /^.\w+\[/.test(q) ? q : '""')));
  const writes = (t) => { for (const m of t.matchAll(WRITE)) put(m[1] || m[2]); };
  const whole = evaluatesIn(cmd);
  const scan = (text, depth, outer = false) => {
    if (depth > 4) return;
    const evaluates = whole || outer || (wide && evaluatesIn(text));   // asked of each text: `bash -c 'y="n=5"; ((y))'` has its (( )) inside the quotes
    let t = text;
    for (const b of substitutions(text)) { if (b.startsWith('(')) writes(b); else scan(b, depth + 1, evaluates); t = t.split(`$(${b})`).join('""').split(`\`${b}\``).join('""'); }
    // one word put together from several quotes, `bash -c 'y='n=5'; ((y))'`: read whole beside its parts
    if (wide) for (const m of t.matchAll(/(?:\beval|\s-\w*c)\s+((?:"(?:[^"\\]|\\[\s\S])*"|'[^']*'|[^\s;&|()<>"'])+)/g)) {
      const parts = m[1].match(/"(?:[^"\\]|\\[\s\S])*"|'[^']*'|[^"']+/g);
      if (parts.length > 1) scan(parts.map((x) => (/^["']/.test(x) ? x.slice(1, -1) : x)).join(''), depth + 1, evaluates);
    }
    // a quoted text is read as code only where the walk reads it: behind `eval`, `bash -c`
    t = t.replace(/"((?:[^"\\]|\\[\s\S])*)"|'([^']*)'/g, (q, d, p, at) => {
      if (/(?:\beval|\s-\w*c)\s*$/.test(t.slice(0, at))) scan(d === undefined ? p : d, depth + 1, evaluates); else if (evaluates) writes(q);
      return '""';
    });
    // arithmetic beside `(( ))`, a value of a `declare -i`, a trap: a write there is no assignment the walk reads
    for (const m of t.matchAll(/\$\[[^\]]*\]|\w\[[^\]]*\]|\$\{\w+(?:\[|:)[^}]*\}|\[\[[\s\S]*?\]\]|\btrap\b[^\n;&|]*|\bfor\s*\(\([^\n]*?\)\)/g)) writes(m[0].replace(/^\$\{\w+/, '').replace(/^\w\[/, ' '));
    for (const m of t.matchAll(/=([A-Za-z_]\w*(?:[-+*\/%]?=|\+\+|--))/g)) writes(m[1]);
    const named = /\{(\w+)\}[<>]|\bcoproc\s+(\w+)|\bwait\s/g; const name = /-p\s*(\w+)/y; let bare = 0;   // bare: up to here no `wait` has a -p
    for (let m = named.exec(t); m; m = named.exec(t)) {
      if (m[1] || m[2]) { put(m[1] || m[2]); continue; }
      if (named.lastIndex <= bare) continue;
      // `wait ... -p n`: the last -p of the line. By hand: as one pattern a line of many `wait` took seconds
      const from = named.lastIndex; const stop = /[\n;]|$/g; stop.lastIndex = from; const to = stop.exec(t).index;
      const part = t.slice(from, to); let x = null;
      for (let at = part.lastIndexOf('-p'); at >= 0; at = at ? part.lastIndexOf('-p', at - 1) : -1) { name.lastIndex = from + at; x = name.exec(t); if (x) break; }
      if (x) { put(x[1]); named.lastIndex = name.lastIndex; } else bare = to;
    }
    if (wide) for (const m of t.matchAll(/\bwait\s[^\n;]*/g)) for (const x of m[0].matchAll(/-p\s*(\w+)/g)) put(x[1]);
  };
  scan(cmd, 0);
  if (cmd.includes('<<')) for (const m of cmd.matchAll(/\$\{(\w+):?=/g)) put(m[1]);   // in a heredoc's body, which the walk takes out
  return odd;
}
/** Bash whose names nobody can follow: a trap that runs between the commands, a name put together while it runs, a
 *  `$( )` this reader cuts off at the `)` of a `case` branch. */
const unsureSh = (cmd) => cmd.split('\n').some((l) => { const i = l.search(/\btrap\b/i); return i >= 0 && /\b(?:SIG)?(?:DEBUG|ERR|RETURN)\b/i.test(l.slice(i)); }) || /\$\{![^}]*=/.test(cmd)
  || /(?:^|[\s;&|({])(?:read|mapfile|readarray|unset|let|declare|typeset|local|export|readonly|printf\s+-v)\s(?:-\w+\s+)*["']?[\w]*\$/.test(cmd.replace(/(?:^|[\s;&|({])(?:declare|typeset|local|export|readonly)\s+(?:-\w+\s+)*\w+=/g, ' '))
  || substitutions(cmd).some(function cut(b) { return (/(?:^|[\s;&|(])case\s/.test(b) && !/\besac\b/.test(b)) || substitutions(b).some(cut); });

/** PowerShell with a variable whose name is put together while it runs: `Set-Variable -Name ([char]110)`, `Get-Variable *`. */
const unsurePs = (cmd) => wide && (/\b(?:(?:get|set|new|clear|remove)-variable|[gsnr]v|clv)\s+(?:-(?!value\b)\w+\s+)*["']?[($*]/i.test(cmd) || /\bvariable:["']?[($*]|psvariable\.\w+\(\s*[^"'\s)]/i.test(cmd));

const KEYWORD = /^(?:do|then|else|elif|if|while|until|!|\{|\}|time)$/;
const SHELL = /^(?:\S*\/)?(?:ba|z|da|k)?sh(?:\.exe)?$/;
const SHELL_WIN = /^(?:\S*[\\/])?(?:pwsh|powershell|cmd)(?:\.exe)?$/i;
const CHANGE = /^\$?(\w+)(?:\+\+|--|[-+*\/]=|\[)/;   // n++, n+=1, n[0]=1
const DIR = '\0dir';   // in a variable map: the directory, joined over the ways of the command like every value (null = not known)
const ANY = '\0any';   // in a variable map: a text this reader does not see may have set any name
const SET_PS = /^(?:\[[\w.]+\]\s*)?\$\{?((?:\w+:)?\w+)\}?\s*=(?!=)\s*(.*)$/s;
const FUNCTION_WIDE = /(?:^|[\s;&|(){}])(?:function\s+[\w-]+|[\w-]+\s*\(\s*\)\s*(?:[{(]|\[\[|(?:if|for|while|until|case|select)\s))/;
const FUNCTION = /(?:^|[\s;&|(){}])(?:function\s+[\w-]+|[\w-]+\s*\(\s*\)\s*[{(])/;
const MARK = /\x01(\d+)\x01/g;
const DECLARE = /^(?:export|declare|local|readonly|typeset)$/;
const TEXT_ONLY = /^(?:echo|printf|write-output|write-host)$/i;   // its words are printed, not run
const CD = /^(?:cd|pushd)$/;
const BACK = /^(?:popd|pop-location)$/i;
const MOVES = /(?:^|[\s;&|({"'])(?:cd|chdir|pushd|popd|sl|(?:set|push|pop)-location)(?=[\s;)}"']|$)/gi;
const CD_PS = /^(?:cd|chdir|sl|set-location|push-location|pushd)$/i;
const CLOSED = 'gh pr merge, in a text the reader cannot take apart (an open quote, a heredoc inside a substitution)';
const MAX_CALLS = 400;   // values of nested loops multiply

/** What one segment does to variables beyond a plain assignment: { all, names }, `all` = any name. `raw` is its text,
 *  `arith` says it stands in `(( ))`. A name too many costs a hold with a way on, a name too few names the wrong PR. */
function touched(w, k, raw, arith, ps) {
  const names = new Set(); let all = false;
  const ids = (xs) => { for (const x of xs) for (const m of String(x).matchAll(/[A-Za-z_]\w*/g)) names.add(m[0]); };
  let i = k;
  while (/^(?:\w+=|command$|builtin$)/.test(w[i] || '') || (wide && i > k && /^(?:-p|--)$/.test(w[i] || '') && /^(?:command|builtin|-p)$/.test(w[i - 1]))) i++;
  const c = w[i] || ''; const rest = w.slice(i + 1);
  const change = CHANGE.exec(c); if (change) names.add(change[1]);
  if (ps) {
    const line = w.slice(k).join(' ');
    if (/^[$[]/.test(line) && /=|\+\+|--/.test(line) && !SET_PS.test(line)) for (const m of line.matchAll(/\$\{?((?:\w+:)?\w+)/g)) names.add(m[1]);
    const head = SET_PS.exec(line);   // a second write inside the expression: $x = $n = 5
    for (const m of (head ? head[2] : line).matchAll(/\$\{?((?:\w+:)?\w+)\}?\s*(?:(?:[-+*\/%]|\?\?)?=(?!=)|\+\+|--)|(?:\+\+|--)\$(\w+)/g)) names.add(m[1] || m[2]);
    if (/^(?:(?:set|new|clear|remove)-variable|[snr]v|clv)$/i.test(c)) ids(rest);
    for (const m of raw.matchAll(/\s-(?:\w+variable|[oepwi]v)\s+["']?\+?(\w+)/gi)) names.add(m[1]);   // -OutVariable n
    const all = /^(?:\.|iex|invoke-expression)$/i.test(c);
    return { all, names, dir: all && raw.search(MOVES) >= 0 };
  }
  if (arith) ids(w);
  // `c=read; $c n`, `printf $o n 5`: the program or its flag stands in a variable, so each name it is handed may be written.
  // Those names only, not all: `$PY x.py; gh pr merge $n` is an everyday line.
  if (wide && (/^\$/.test(c) || (c === 'printf' && /^\$/.test(rest[0] || '')))) for (const x of rest) for (const m of x.matchAll(/(?:^|[\s;])(\w+)(?=$|[-+*\/]?=|\[)/g)) names.add(m[1]);
  if (/^(?:let|mapfile|readarray|getopts)$/.test(c) || (c === 'printf' && /^-v/.test(rest[0] || ''))) ids(rest.map((x) => x.replace(/^-v/, '')));
  if (c === 'read' || c === 'unset') for (const x of rest) if (/^\w+$/.test(x)) names.add(x);
  if (DECLARE.test(c)) {
    const flags = rest.filter((x) => /^-/.test(x)).join('');
    if (flags.includes('n')) all = true;   // a second name for another variable
    for (const x of rest) if (flags.includes('i') || CHANGE.test(x)) ids([x.split('=')[0]]);
  }
  for (const m of raw.matchAll(/\$\{(\w+):?=/g)) names.add(m[1]);
  for (const m of raw.matchAll(/\$\(\(([\s\S]*?)\)\)/g)) if (/\+\+|--|(?:^|[^=!<>])=(?!=)/.test(m[1])) ids([m[1]]);
  return { all: all || /^(?:eval|source|\.)$/.test(c), names, dir: c === 'eval' && raw.search(MOVES) >= 0 };
}
const arithmetic = (gap) => /\(\(\s*$/.test(gap);

/** One value list of a loop: variables, `{5..8}` and `{a,b}` resolved. null = known only to the running command. */
function listOf(words, raw, env, ps) {
  const out = [];
  for (const [k, x] of words.entries()) {
    const v = expand(x, env, ps);
    if (v === null) return null;
    const range = (ps ? /^(\d+)\.\.(\d+)$/ : /^\{(\d+)\.\.(\d+)\}$/).exec(v); const set = /^(.*)\{([^{}]*,[^{}]*)\}(.*)$/.exec(v);
    if (range) {
      const [a, b] = [Number(range[1]), Number(range[2])];
      if (Math.abs(b - a) > MAX_CALLS) return null;
      for (let n = a; a <= b ? n <= b : n >= b; n += a <= b ? 1 : -1) out.push(String(n));
    } else if (set) out.push(...set[2].split(',').map((m) => set[1] + m + set[3]));
    else out.push(...(/^["']/.test(raw[k]) ? [v] : v.split(ps ? /[\s,]+/ : /\s+/)).filter(Boolean));
  }
  // a number, a repo, a URL, a branch: anything else (a glob, a value of an outer loop) only the running command knows
  // `~` counts in an absolute path only (/…/RUNNER~1/…): gh takes pull/5~1 for PR 5, and in front a `~` is a home folder
  return out.every((v) => /^(?:[\w./#:@+-]+|(?:[A-Za-z]:)?\/[\w./#:@+~-]*)$/.test(v)) ? out : null;
}

/** The pipelines of a text: [[words of a stage, ...], ...]. null = the text cannot be taken apart. */
function pipes(text) {
  const segs = shellSegments(text, false); if (!segs) return null;
  const out = []; let to = 0;
  for (const w of segs) {
    if (out.length && /^[^|]*\|&?[^|]*$/.test(text.slice(to, w.spans[0][0]))) out[out.length - 1].push(w); else out.push([w]);
    to = w.spans[w.length - 1][1];
  }
  return out;
}

/** Can this call run what it reads from its input? Asked beside the patterns in heredocs() and isRun(), to find more than they do;
 *  nothing they hold is taken back by it. A call with a shell in it does, unless the shell has a script file of its own
 *  (`bash lint.sh`). A `-c` text is never asked what it does: a list of what runs its input missed `xargs -I% sh -c '%'` (review of
 *  #1287). A form nobody thought of (`bash --rcfile x`) is read; `> notes/bash.md` is no shell.
 *  `own` collects the script files met on the way: whether such a script runs its input stands in the file, not in the command. */
function feeds(w, own = [], depth = 0) {
  const at = w.findIndex((x, i) => SHELL.test(x) && !REDIRECT.test(x) && !/[<>]$/.test(w[i - 1] || ''));
  if (at < 0) return w.some((x) => /\s/.test(x) && inText(x, own, depth + 1));
  for (let i = at + 1; ; i++) {
    const x = w[i];
    if (x === undefined) return true;
    if (REDIRECT.test(x)) { if (/[<>]$/.test(x)) i++; continue; }
    if (/^-\w*[cs]\w*$/.test(x)) return true;
    if (/^(?:[-+]\w*[oO]|--rcfile|--init-file|--emulate)$/.test(x)) { i++; continue; }
    if (/^[-+]/.test(x)) continue;
    // its script: a name that ends in plain letters and is no way back to the input. What stands behind it may name another shell.
    if (!/(?:^|\/)[\w.+@%:,-]*[A-Za-z][\w.+@%:,-]*$/.test(x) || /^\/(?:dev|proc)\/|(?:^|\/)stdin$/.test(x)) return true;
    own.push(x);
    return feeds(w.slice(i + 1), own, depth);
  }
}
// `"$(git config user.name)"` comes back as the same one word: past a few levels the text itself is asked
const inText = (x, own, depth) => { const segs = depth > 4 ? null : shellSegments(x, false); return segs ? segs.some((w) => feeds(w, own, depth)) : /\b(?:ba|z|da|k)?sh\b/.test(x); };

const SAYS_MERGE = /\bgh(?:\.exe)?\s[^\n;&|]*?\bpr\s+merge\b|\bgh(?:\.exe)?\s+pr\s+merge\b/i;
const handed = (own) => `gh pr merge, in a text handed to ${own[0]}, a script this reader does not see`;

/** Heredoc bodies out of the text. One that is run comes back as a text of its own: fed to a shell (`bash <<E`, `<<E | sh`,
 *  `ssh h "bash -s" <<E`), or written to a file this command runs further on. The place of a shell word on the line is the
 *  answer, in a `( )`, a loop or an `if` too, and `bash lint.sh <<E` as well: four ways to let that one go each let a merge
 *  through that something else on the line ran (#1287). feeds() only finds more. */
function heredocs(cmd) {
  if (!cmd.includes('<<')) return { text: cmd, run: [] };
  const run = []; const out = []; const lines = cmd.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const tags = []; const first = lines[i];
    const marked = first.replace(/(^|[^<])<<-?[ \t]*(?:\\(?=\w))?(['"]?)([A-Za-z_][\w-]*)\2/g, (all, before, q, tag) => { tags.push(tag); return `${before} \x04${tags.length - 1} `; });
    const line = marked.replace(/\x04\d+/g, '');
    out.push(line);
    for (const [nr, tag] of tags.entries()) {
      const end = lines.findIndex((l, k) => k > i && l.trim() === tag);
      if (end < 0) break;   // no closing line: not a heredoc, or a broken one - the text stays
      const body = lines.slice(i + 1, end).join('\n');
      i = end;
      if (!/\bmerge\b/.test(body)) continue;
      const flow = wide && pipes(marked); const mine = (w) => w.includes(`\x04${nr}`); const fed = (w) => feeds(w.filter((x) => x[0] !== '\x04'));
      const near = /(?:^|[;&|(\s/"'])(?:ba|z|da|k)?sh\b[^;&|]*$/.test(first.slice(0, first.indexOf('<<'))) || /\|\s*(?:sudo\s+)?(?:\S*\/)?(?:ba|z|da|k)?sh\b/.test(line);
      if (near || (flow || []).some((p) => p.some(mine) && p.slice(p.findIndex(mine)).some(fed))
        || runLater(line, () => `${line}\n${lines.slice(end + 1).join('\n')}`)) run.push(body);
    }
  }
  return { text: out.join('\n'), run };
}

/** Is the file this line writes run by the rest of the command? By its name: the folder can be written another way there.
 *  Asked of the words, not of the raw text: a pattern missed `chmod +x m.sh && bash m.sh` (delta read of #1231). */
const VALUED = /^(?:-[Cukgansw]|--(?:signal|kill-after|user|group|chdir|unset|adjustment))$/;   // options of these that take the next word
const PREFIX = /^(?:sudo|time|nohup|exec|command|builtin|env|nice|timeout|gtimeout|caffeinate|arch|eval)$/;
function runLater(line, rest) {
  const to = /(?:>>?\|?|\btee\s+(?:-a\s+)?)\s*(?!&)(?:"([^"]+)"|'([^']+)'|([^\s;&|<>]+))/.exec(line);
  const name = to && base(to[1] || to[2] || to[3]);
  return Boolean(name) && isRun(name, rest());
}
const base = (x) => path.posix.basename(String(x).replace(/\\/g, '/')).replace(/^\$\{(\w+)\}$/, '$$$1');
function isRun(name, text, own = []) {
  const named = text.split('\n').some((l) => { const at = l.indexOf(name); return at > 0 && /(?:(?:^|[\s;&|({])\w+=["']?[^\s;=]*|\bfor\s+\w+\s+in\s[^;]*)$/.test(l.slice(0, at)); });   // S=m.sh; bash $S
  const it = (x) => base(x) === name || (named && /^\$\{?\w+\}?$/.test(base(x)));
  const runs = (t, depth) => {
    if (depth > 3) return true;
    const segs = shellSegments(t, false);
    if (!segs) return /(?:^|[\s;&|(/])(?:(?:ba|z|da|k)?sh|source|\.)\s/.test(t) || /(?:^|[;&|(])\s*\.?\//.test(t);   // unknown: a run word in it is enough
    if (wide && pipes(t).some((p) => p.some((w, i) => w.some(it) && p.slice(i + 1).some((x) => feeds(x, own))))) return true;   // cat m.sh | bash
    return segs.some((w) => {
      let k = 0;
      while (k < w.length && (KEYWORD.test(w[k]) || /^\w+=/.test(w[k]) || (wide && w[k] === '-p' && w[k - 1] === 'time'))) k++;
      if (it(w[k] || '')) return true;
      const inner = (x) => /\s/.test(x) && x.includes(name) && runs(x, depth + 1);
      // a shell runs its first word that is no option (`bash run.sh m.sh` hands m.sh over), a prefix what stands behind it
      const sh = /^(?:source|\.)$/.test(w[k] || '') ? k : w.findIndex((x, n) => n >= k && SHELL.test(x));
      if (sh >= 0 && w.some((x, n) => n > sh && (wide ? x[0] === '<' && it(x.slice(1) || w[n + 1] || '') : x === '<' && it(w[n + 1] || '')))) return true;
      if (sh >= 0) { const file = w.slice(sh + 1).find((x, n, a) => !/^[-+]/.test(x) && !/^[-+][oO]$/.test(a[n - 1] || '')); return it(file || '') || w.slice(sh + 1).some(inner); }
      if (!PREFIX.test(w[k] || '')) return false;
      let at = k + 1;   // past the prefix's own words: options, `A=b`, a duration, a variable, another prefix
      if (!wide) while (at < w.length && (PREFIX.test(w[at]) || /^(?:-|\w+=|\d+[smhd]?$)/.test(w[at]))) at += /^-[Cukns]$/.test(w[at]) ? 2 : 1;
      else for (; at < w.length && !it(w[at]) && (PREFIX.test(w[at]) || /^(?:-|\w+=|\d+(?:\.\d+)?[smhd]?$|\$)/.test(w[at])); at++) if (VALUED.test(w[at]) && !it(w[at + 1] || '')) at++;
      return it(w[at] || '') || w.slice(k + 1).some(inner);
    }) || substitutions(t).some((b) => b.includes(name) && runs(b, depth + 1));
  };
  if (text.split('\n').some((l) => (l.includes(name) || ((named || name[0] === '$') && l.includes('$'))) && runs(l, 0))) return true;
  // `cat m.sh |` with the shell on the next line, or the pipe inside a trap's text: the words above do not show it as one pipe.
  const piped = new RegExp(`${name.replace(/[^\w]/g, '\\$&')}["']?\\s*\\|\\s*(?:sudo\\s+)?(?:\\S*/)?(?:ba|z|da|k)?sh\\b`);
  return piped.test(text);
}

const WRITES_PS = /(?:^|[\s;|({])(?:set-content|add-content|out-file|tee-object|new-item|sc|ac|ni)\b/i;
const EDITOR = /^(?:\S*\/)?(?:sed|gsed|perl|awk|ed|patch)$/;   // `sed -i s/5/6/ m.sh`: what stands in the file now is not what was written
const INLINE = /^(?:\S*\/)?(?:py|python[\d.]*|node|perl|ruby)(?:\.exe)?$/i;
/** The files a call writes, as written: behind `>`, the words of `tee`, in PowerShell every word of a -Content cmdlet that can be one. */
function outputs(w, ps) {
  const out = [];
  for (const [i, x] of w.entries()) { const m = /^(?:\d*|&)>>?(?!&)(.*)$/.exec(x); if (m) out.push(m[1] || w[i + 1] || ''); }
  const tee = w.findIndex((x) => /^(?:\S*\/)?tee$/.test(x));
  if (tee >= 0) out.push(...w.slice(tee + 1).filter((x) => !/^[-<>\d]/.test(x)));
  if (ps && w.some((x) => WRITES_PS.test(x))) out.push(...w.slice(1).filter((x) => !/^-|\s/.test(x)));
  return out.filter(Boolean);
}
/** The same question as isRun() for PowerShell: `.\m.ps1`, `& .\m.bat`, `. .\m.ps1`, `pwsh -File m.ps1`, `gc m.ps1 | iex`. */
function isRunPs(name, text, val) {
  const segs = shellSegments(text, true);
  if (!segs) return text.includes(name);
  const it = (x) => base(val(x) || x).toLowerCase() === name.toLowerCase();
  const runner = (x) => SHELL_WIN.test(x) || SHELL.test(x) || /^(?:\.|iex|invoke-expression|start-process|saps|start)$/i.test(x);
  return segs.some((w, i) => it(w[0]) || (w.some(it) && (runner(w[0]) || (segs[i + 1] && /^(?:iex|invoke-expression)$/i.test(segs[i + 1][0]))))
    || (/^(?:iex|invoke-expression)$/i.test(w[0]) && segs[i + 1] && segs[i + 1].some(it)));
}

/** `$'it\'s'` as '..': the shell's escapes read, a quote inside it dropped. */
function plainQuotes(cmd) {
  if (!cmd.includes("$'")) return cmd;
  return cmd.replace(/"(?:[^"\\]|\\[\s\S])*"|(?<!\$)'[^']*'|\$'((?:[^'\\]|\\[\s\S])*)'|\\[\s\S]|(?<=^|\s)#[^\n]*/g, (all, x) => (x === undefined ? all
    : `'${x.replace(/\\([\s\S])/g, (m, c) => ({ n: '\n', t: '\t', r: '\r', '\\': '\\', '"': '"' }[c] || (/['?]/.test(c) ? '' : m)))}'`));
}

/** PowerShell in the form the walk reads: `@(5,6)` as `5,6`, each brace a line of its own (outside quotes and `${name}`). */
function plainPs(cmd) {
  return cmd.replace(/@\(\s*([\w"'$,.\s/#:-]*?)\s*\)/g, (all, list) => list.replace(/\s*[,\n]\s*/g, ','))
    .replace(/"(?:[^"`]|`[\s\S])*"|'[^']*'|\$\{[^}]*\}|[{}]/g, (x) => (x === '{' || x === '}' ? `\n${x}\n` : x));
}

// Two readings of one command. The first is the reader as it was before #1287, rule for rule; the second (`wide`) knows more ways a
// text is run and a name is written, and may only ADD: a number, a hold, a call named. Five reads of #1287 each found a finer rule
// that took something back - a number, a directory, the one call of the line -, so nothing of the first reading passes through a
// rule of the second any more.
let wide = false;
let until = Infinity;   // the second reading's time: a gate that times out answers nothing (its row then holds or passes the call), so it stops by itself, keeps the first answer and holds
// What git may take for one command, both readings together. The shortest row that calls this reader has 15 s: two folders whose git
// hangs took 20 s, and the gate was killed without a reason.
const GIT_MS = 10000;
const inTime = () => { if (Date.now() > until) throw new Error('it took too long'); };
function targets(command, ps, cwd) {
  if (ps) command = withoutCommentsPs(String(command || ''));   // here, in front of every reader below: a comment sets and names nothing
  const asked = new Map(); asked.left = GIT_MS;   // directory -> its repo, for both readings: a slow git asked twice held an ordinary merge
  const out = reading(command, ps, cwd, asked);
  if (!/\bmerge\b/i.test(String(command || ''))) return out;
  let more;
  try { wide = true; until = Date.now() + 3000; more = reading(command, ps, cwd, asked); } catch (e) {   // CHECK-OK: the first answer stays, and the command is held with the error's name
    if (/\bpr\s+merge\b/i.test(command)) out.blind.push(`gh pr merge, in a command this reader could not finish (${e.name}: ${e.message})`);
    return out;
  } finally { wide = false; until = Infinity; }
  const has = (list, t) => list.some((o) => o.nr === t.nr && o.repo.toLowerCase() === t.repo.toLowerCase());
  const known = out.map((t) => t.nr);
  for (const t of more) if (!has(out, t)) out.push(t);
  for (const x of more.blind) if (!out.blind.includes(x)) out.blind.push(x);
  // a call the first reading gave its number is no open one because the second lost its repo
  for (const x of more.unread) if (!out.unread.includes(x) && !known.some((n) => new RegExp(`(?:\\s|/pull/|#)${n}(?!\\d)`).test(x))) out.unread.push(x);
  return out;
}

function reading(command, ps, cwd, asked) {
  const out = []; out.unread = []; out.blind = [];
  const add = (t) => { if (!out.some((o) => o.nr === t.nr && o.repo.toLowerCase() === t.repo.toLowerCase())) out.push(t); };
  const put = (list, x) => { if (!list.includes(x)) list.push(x); };
  let count = 0;
  const every = [];   // the loops seen, by the number in their mark
  // a here-string is an argument of its command (`read n <<< 5`), unless it is a text a shell may run
  // PowerShell runs the text of InvokeScript, given alone, in a scope of its own, which it can leave
  // (`$global:n`, `-Scope 1`, `$env:x`): read by itself, and no name in it is known outside
  const scoped = [];
  const cmd = ps && wide ? plainPs(String(command || '').replace(/(\.InvokeScript\(\s*)("(?:[^"`]|`[\s\S])*"|'[^']*')(?=\s*\))/gi, (all, head, x) => { scoped.push(x); return `${head}''`; }))
    : ps ? plainPs(String(command || ''))
    : plainQuotes(String(command || '')).replace(/<<<\s*("(?:[^"\\]|\\[\s\S])*"|'[^']*'|[^\s;&|)]+)/g, (all, x) => (/\bmerge\b/.test(x) ? all : ' '));
  // a function runs where it is called, not where it stands: beside one, a name that is set in two places is unknown
  const twice = new Set();
  const FN = wide ? FUNCTION_WIDE : FUNCTION;
  if (!ps && FN.test(cmd)) {
    const once = new Set();
    for (const m of cmd.matchAll(/(?:^|[\s;&|(){}])(?:(\w+)\+?=|(?:for|unset|read|export|declare|local|let|printf\s+-v)\s+(\w+))/g)) { const n = m[1] || m[2]; if (once.has(n)) twice.add(n); once.add(n); }
  }
  const lost = ps ? unsurePs(cmd) : unsureSh(cmd);
  // ... and so is the directory, unless its one change stands in front of the function (`f() { gh pr merge 5; }; cd x; f`)
  // Any function counts: where its body ends, and what it runs (`"$@"`), is not asked of the raw text.
  const later = ps ? cmd.search(/\b(?:function|filter|workflow)\s|=\s*\{/i) : cmd.search(FN); const moves = [...cmd.matchAll(MOVES)];
  const stray = scoped.some((x) => x.search(MOVES) >= 0) || (ps ? blocksPs(cmd) : later >= 0) && (moves.length > 1 || (later >= 0 && moves.some((m) => m.index > later)));
  const repos = new Map();   // one question to git per directory
  const repoOf = (d) => {
    if (!d || repos.has(d)) return d ? repos.get(d) : '';
    // no answer to the first reading may be a git that hung: asked once more, and that wait is not the second reading's
    const again = asked.get(d) === ''; const t0 = Date.now();
    if (!asked.get(d) && asked.left <= 0 && wide) throw new Error('git gives no answer');
    repos.set(d, asked.get(d) || cloneRepo(d, asked.left)); asked.set(d, repos.get(d));
    asked.left -= Date.now() - t0;
    if (again) until += Date.now() - t0;
    return repos.get(d);
  };
  for (const n of oddNames(cmd, ps)) twice.add(n);
  for (const x of scoped) for (const m of x.matchAll(/(?:env:)?\w+/gi)) twice.add(key(m[0], ps));
  const start = () => new Map([...twice, ...(lost ? [ANY] : [])].map((n) => [n, null]));   // what the caller's environment holds under such a name does not count either
  const readable = read(cmd, start(), cwd || process.cwd(), [], 0);
  for (const x of scoped) read(given(x, new Map([[ANY, null]]), ps), new Map([[ANY, null]]), null, [], 1);
  // one call that names its number and whose clone is gone (`env -C <dir> gh pr merge 67 ... "$(gh pr view 67 -R o/r ...)"`):
  // the repo next to that number elsewhere in the line counts. For a single call only - next to another call it paired
  // this number with that call's repo (builder's deep review of #1065, 2026-12-17).
  if (readable && count === 1 && !out.length && out.unread.length) {
    const t = lineTarget(heredocs(cmd).text);
    if (t && new RegExp(`(?:\\s|/pull/|#)${t.nr}(?!\\d)`).test(out.unread[0])) { add(t); out.unread.length = 0; out.blind.length = 0; }
  }
  return out;

  /** One text the shell runs, with the heredocs it runs. A text the parser cannot read to its end (an open quote): what
   *  the line names, as before. */
  function read(text, env, dir, loops, depth) {
    inTime();
    if (depth > 4) return true;
    const doc = heredocs(text);
    const ok = walk(doc.text, env, dir, loops, depth);
    if (!ok) {   // one call with its number is taken from its line; a second call, or a number in a variable, is known to nobody
      const calls = [...doc.text.matchAll(/(?:^|[\n;&|({]|\b(?:do|then|else)\s)\s*gh(?:\.exe)?\s+pr\s+merge\b\s*([^\n;&|]*)/gi)];
      const open = calls.length > 1 || calls.some((m) => /^[^\s]*\$/.test(m[1]));
      const t = open ? null : lineTarget(doc.text);
      if (t) add(t);
      const said = doc.text.match(/\bgh(?:\.exe)?\s+pr\s+merge\b/gi) || [];
      const named = said.length === 1 && /\bgh(?:\.exe)?\s+pr\s+merge\s+(?:(?:-R|--repo)[=\s]+\S+\s+)?["']?(?:\d+\b|https:)/i.test(doc.text);
      if (open || (said.length && !(t && named))) put(out.unread, CLOSED);
      if (open) put(out.blind, CLOSED);
    }
    for (const body of doc.run) read(body, start(), null, [], depth + 1);
    return ok;
  }

  // from: the directory the text starts in, which a call without a repo runs in; null = not known
  function walk(cmd, env, from, outer, depth) {
    const segs = shellSegments(cmd, ps);
    if (!segs) return false;
    env = new Map(env); env.set(DIR, stray ? null : from);
    const val = (x) => expand(x, env, ps);
    const set = (name, v) => env.set(key(name, ps), lost || twice.has(key(name, ps)) ? null : v);
    const loops = [...outer]; const ends = [];   // ends: what `done`, `fi`, `esac` and `}` close
    const shells = []; let dirs = []; const seen = new Set();
    let pos = 0; let body = null; let apart = false;   // apart: behind && or ||, or a stage of a pipe
    let chain = null;   // the variables in front of the first && or ||: what the rest sets holds inside the chain only
    let either = false;   // ... and an || was in it
    const detached = /(?:^|[^&>])&(?![&>])/.test(cmd); let list = null;   // the variables in front of a list that may go to the background as a whole
    const over = () => { if (chain) env = join([chain, env]); chain = null; either = false; };
    // the variables after a part that ran in one of several ways, or not at all: only what all of them agree on
    const join = (ways) => {
      const all = new Map(ways[0]);
      for (const n of new Set(ways.flatMap((e) => [...e.keys()]))) if (ways.some((e) => e.get(n) !== all.get(n))) all.set(n, null);
      return all;
    };
    const begin = (name, values, i) => {   // a loop: what its body changes is unknown from its first line on
      const l = { id: every.length, values, name };
      every.push(l); loops.push(l);
      ends.push({ kind: 'loop', loop: l, before: new Map(env), apart });
      if (i !== null) change(changedIn(segs, i, ps, cmd));
      if (name) set(name, values ? `\x01${l.id}\x01` : null);
    };
    const end = (l) => {   // the loop is over: its variable keeps the last value
      const last = l.values && l.values.length ? l.values[l.values.length - 1] : null;
      for (const [n, v] of env) if (typeof v === 'string' && v.includes(`\x01${l.id}\x01`)) env.set(n, last === null ? null : v.split(`\x01${l.id}\x01`).join(last));
      loops.splice(loops.indexOf(l), 1);
    };
    const change = (t) => {
      if (t.all) { for (const n of env.keys()) if (n !== DIR && !/^(?:env:)?gh_repo$/i.test(n)) env.set(n, null); env.set(ANY, null); }
      if (t.dir) env.set(DIR, null);
      for (const n of t.names) set(n, null);
    };
    const close = (kind) => { const i = ends.map((e) => e.kind).lastIndexOf(kind); return i < 0 ? null : ends.splice(i)[0]; };
    for (const [n, w] of segs.entries()) {
      inTime();   // a text can be one long line: asked only per text, the gate ran out of its own time first
      const gap = cmd.slice(pos, w.spans[0][0]).replace(/#[^\n]*/g, '');
      if (!ps) {
        const branch = ends[ends.map((e) => e.kind).lastIndexOf('case')];
        for (const [i, c] of [...gap].entries()) {   // `(( ))` is no shell of its own
          if (c === ';' && /[;&]/.test(gap[i + 1] || '') && branch) branch.pattern = true;
          const inPattern = branch && branch.pattern && branch.shells === shells.length;   // `x)` and `(x)` of a `case` branch neither
          if (inPattern && c === ')') branch.pattern = false;
          else if (inPattern && c === '(') continue;
          else if (c === '(') {
            const own = gap[i + 1] !== '(' && gap[i - 1] !== '(';
            if (own && !/&&|\|\|/.test(gap.slice(0, i))) over();
            shells.push(own ? { env: new Map(env), dirs: [...dirs], chain } : null);
            if (own) chain = null;
          } else if (c === ')' && shells.length) { const s = shells.pop(); if (s) ({ env, dirs, chain } = s); }
        }
      }
      pos = w.spans[w.length - 1][1];
      const piped = /(?:^|[^|])\|&?\s*$/.test(gap) || /^\s*(?:\|(?!\|)|&(?![&>]))/.test(cmd.slice(pos));   // or in the background
      apart = piped || /&&|\|\|/.test(gap);
      if (detached && list && /(?:^|[^&])&(?!&)/.test(gap)) { over(); env = join([list, env]); }   // `cd x && make &`: all of it ran in a shell of its own
      if (detached && !/&&|\|/.test(gap)) list = new Map(env);
      if (!/&&|\|\|/.test(gap) || KEYWORD.test(w[0]) || /^(?:for|select|case|esac|done|fi)$/.test(w[0])) over();
      else if (!chain) chain = new Map(env);
      if (/\|\|/.test(gap) && chain) { over(); chain = new Map(env); either = true; }   // from here on a value may be the one of either side
      if (ps && w[0] === '{') {
        if (body && body.values) set(body.name, `\x01${body.id}\x01`); else if (body) set(body.name, null);
        ends.push({ kind: '{', before: new Map(env), loop: body });
        const over = body; body = null;
        change(changedIn(segs, n, ps, cmd));   // a block may run again
        if (over && over.values) set(over.name, `\x01${over.id}\x01`);
        continue;
      }
      if (ps && w[0] === '}') {
        const e = close('{');
        if (e) { if (e.loop) end(e.loop); env = join([e.before, env]); if (e.loop) set(e.loop.name, null); }
        continue;
      }
      if (!ps && /;[;&]/.test(gap)) {   // the next branch of a `case` starts where the first did
        const e = ends[ends.map((x) => x.kind).lastIndexOf('case')];
        if (e) { e.ways.push(env); env = new Map(e.before); }
      }
      let k = 0;
      for (; k < w.length && KEYWORD.test(w[k]); k++) {
        if (ps) continue;
        if (w[k] === 'while' || w[k] === 'until') begin('', null, n);
        else if (w[k] === '{') ends.push({ kind: '{', before: new Map(env), apart: apart || /\)\s*$/.test(gap) });
        else if (w[k] === '}') { const e = close('{'); if (e && (e.apart || piped)) env = join([e.before, env]); }
        else if (w[k] === 'if') ends.push({ kind: 'if', before: new Map(env), ways: [], open: true, apart });
        else if (w[k] === 'else' || w[k] === 'elif') {
          const e = ends[ends.map((x) => x.kind).lastIndexOf('if')];
          if (e) { e.ways.push(env); env = new Map(e.before); if (w[k] === 'else') e.open = false; }
        }
      }
      if (k === w.length) continue;
      const c = w[k];
      const own = new Map(env); let here = env.get(DIR);
      runs(w, k, /^[^|]*\|[^|]*$/.test(gap) ? segs[n - 1] : null);
      if (wide) written(w, k, n);
      const arith = !ps && arithmetic(gap);
      change(touched(w, k, cmd.slice(w.spans[0][0], pos), arith, ps));
      if (arith) continue;   // `(( n = 5 ))`: its names are unknown from here on, it is no assignment to read
      if (!ps && (c === 'for' || c === 'select')) {
        const inner = /^\s*\(\(\s*(\w+)/.exec(cmd.slice(pos));   // for ((n=5; ...))
        if (w[k + 2] === 'in' && c === 'for') begin(w[k + 1], listOf(w.slice(k + 3), w.spans.slice(k + 3).map(([a, b]) => cmd.slice(a, b)), env, ps), n);
        else begin(w[k + 1] || (inner ? inner[1] : ''), null, n);
        continue;
      }
      if (ps && /^\$\w+$/.test(c) && w[k + 1] === 'in') {   // foreach ($n in 5,6)
        body = { id: every.length, name: c.slice(1), values: listOf(w.slice(k + 2), w.slice(k + 2), env, true) };
        if (body.values && !body.values.length) body.values = null;   // `(5..6)`: the list stands in parentheses of its own
        every.push(body); loops.push(body);
        continue;
      }
      if (!ps && c === 'done') {
        const e = close('loop');
        if (e) { end(e.loop); if (!e.loop.name || e.apart || piped) env = join([e.before, env]); }   // a `while` may not have run at all
        continue;
      }
      if (!ps && c === 'case') ends.push({ kind: 'case', before: new Map(env), ways: [], pattern: true, shells: shells.length });   // always joined
      if (!ps && c === 'esac') { const e = close('case'); if (e) env = join([e.before, ...e.ways, env]); continue; }
      if (!ps && c === 'fi') { const e = close('if'); if (e) env = join([...e.ways, env, ...(e.open || e.apart || piped ? [e.before] : [])]); continue; }
      const keep = (name, v) => {
        set(name, piped || (either && chain && lookup(name, env, ps) !== v) ? null : v);
      };
      if (ps) {
        const a = SET_PS.exec(w.slice(k).join(' '));
        // a value that starts with a word is a command (`$n = if ...`): only the running command knows it
        if (a) { const at = w.findIndex((x, i) => i >= k && /=$/.test(x)); keep(a[1], at >= 0 && /^[A-Za-z(@[]/.test(cmd.slice(...(w.spans[at + 1] || [0, 0]))) ? null : val(a[2])); continue; }
      }
      if (c === 'unset') { for (const x of w.slice(k + 1)) if (/^\w+$/.test(x)) keep(x, ''); continue; }
      const assign = (x, to) => { const a = /^(\w+)=([\s\S]*)$/.exec(x); if (a) to(a[1], val(a[2])); return Boolean(a); };
      const from = DECLARE.test(c) ? k + 1 : k;
      if (w.slice(from).every((x) => /^(?:\w+=|-)/.test(x) || from > k)) {   // nothing but assignments: they stay
        const out = c === 'export' || (from > k && w.slice(from).some((x) => /^-\w*x/.test(x)));
        for (const x of w.slice(from)) { assign(x, keep); if (out && /^\w/.test(x)) env.set(OUT + x.split('=')[0], true); }
        continue;
      }
      while (assign(w[k], (name, v) => own.set(key(name, ps), lost || twice.has(key(name, ps)) ? null : v))) k++;
      let outside = false;   // `command cd`: bash moves, zsh asks a program that moves nobody
      while (/^(?:command|builtin)$/.test(w[k]) && k + 1 < w.length) outside = w[k++] === 'command' || outside;
      const go = (to) => env.set(DIR, stray || outside || piped || (either && chain && env.get(DIR) !== to) ? null : to);
      if (BACK.test(w[k])) { go(dirs.length ? dirs.pop() : null); continue; }
      if ((ps ? CD_PS : CD).test(w[k])) {
        const to = w.slice(k + 1).find((x) => !/^-(?:-|P|L|Path|LiteralPath)$/i.test(x));
        if (/^push/i.test(w[k])) dirs.push(chain || ends.length ? null : env.get(DIR));   // it may not run
        go(to && to !== '-' ? into(env.get(DIR), val(to)) : null);
        continue;
      }
      const g = w.findIndex((x, i) => i >= k && isGh(x));
      if (g < 0 || w[g + 1] !== 'pr' || w[g + 2] !== 'merge' || TEXT_ONLY.test(w[k]) || w.slice(g).some((x) => /^(?:-h|--help)$/.test(x))) continue;
      place(w, k, g);
      count++;
      call(w.slice(g), own, here, env);

      /** A merge this segment writes into a file that the rest of the command runs: `echo '...' > m.sh; bash m.sh`,
       *  `Set-Content m.ps1 '...'; .\m.ps1`. Its text is read like a heredoc's; a writer this reader cannot look into
       *  (`python -c`, `sed`) leaves a call that is named as not checked. */
      function written(words, a, i) {
        const whole = cmd.slice(words.spans[0][0], pos);
        const net = ps && i > 0 && /::(?:write|append)all\w+$/i.test(segs[i - 1][segs[i - 1].length - 1]);   // [IO.File]::WriteAllText('m.ps1', '...')
        if (!net && !/>|\|/.test(cmd.slice(words.spans[0][0])) && !WRITES_PS.test(whole) && !INLINE.test(words[a])) return;
        const said = words.slice(a).map((x, j) => given(cmd.slice(...words.spans[a + j]), env, ps));
        if (!/\bpr\s+merge\b/.test(said.join(' '))) return;
        const stage = [words]; let to = pos; let j = i;
        while (segs[j + 1] && /^\s*\|(?!\|)&?\s*$/.test(cmd.slice(to, segs[j + 1].spans[0][0]))) { stage.push(segs[++j]); to = segs[j].spans[segs[j].length - 1][1]; }
        const files = stage.flatMap((x) => outputs(x, ps));
        // the group or loop around it may carry the redirect: `{ echo ...; } > m.sh`
        if (ends.length || shells.length) for (const x of segs.slice(j + 1)) if (/^(?:\}|done|fi|esac)$/.test(x[0]) || REDIRECT.test(x[0])) files.push(...outputs(x, ps));
        const filter = ps ? null : stage.slice(1).find((x) => !x.some((y) => /^(?:\S*\/)?(?:tee|cat)$/.test(y)));   // `echo ... | sed 's/5/6/' > m.sh`
        const opaque = !/^(?:echo|printf)$/.test(words[a]) && !ps ? words[a] : filter && filter[0];
        if (INLINE.test(words[a]) || net) for (const m of whole.matchAll(/["'(]([^"'\s(),]+)["']/g)) files.push(m[1]);
        const rest = cmd.slice(pos); const own = [];
        const run = files.some((f) => { const name = base(ps ? val(f) || f : f); return name && (ps ? isRunPs(name, rest, val) : isRun(name, rest, own)); });
        if (!run) {
          if (!ps && /^(?:echo|printf)$/.test(words[a]) && !stage.slice(1).some((x) => feeds(x, own)) && own.length && SAYS_MERGE.test(said.join(' '))) put(out.unread, handed(own));
          return;
        }
        // PowerShell: `(Get-Content m.ps1) -replace ' 1 ', ' 5 ' | Set-Content m.ps1` in front of the run (Windows review of #1287)
        const changed = ps && rest.split(/[;\n]/).some((x) => /-[ic]?replace\b|\.Replace\(/i.test(x) && (WRITES_PS.test(x) || />|::write/i.test(x)) && files.some((f) => x.includes(base(f)) || x.includes(base(val(f) || f))));
        if (changed) { put(out.unread, 'gh pr merge, in a file that is changed by a replace before it runs'); return; }
        // named, not held: among 9404 past commands the three of this kind all edited a test script by python
        const edit = opaque || ps ? null : segs.slice(j + 1).find((x) => x.some((y) => EDITOR.test(y)) && x.some((y) => files.some((f) => base(f) === base(y))));
        if (opaque || edit) { put(out.unread, `gh pr merge, written by ${opaque || edit.find((y) => EDITOR.test(y))} into a file this command runs`); return; }
        const end = said.findIndex((x, n) => n && REDIRECT.test(words[a + n]));
        let args = (end < 0 ? said : said.slice(0, end)).slice(ps ? 0 : 1);
        if (net) args = [...whole.matchAll(/"((?:[^"`]|`[\s\S])*)"|'([^']*)'/g)].map((m) => m[1] || m[2] || '');
        if (ps) args = args.filter((x) => /\bpr\s+merge\b/.test(x)).map((x) => x.replace(/^@\s*|\s*@$/g, ''));
        while (!ps && /^-[neE]+$/.test(args[0] || '')) args.shift();
        // `\065`, `%.1s`: what printf makes of them is not worked out here
        if (words[a] === 'printf' && (args.some((x) => /\\(?!n)/.test(x)) || /%(?![sdbiq%])/.test(args[0] || ''))) { put(out.unread, 'gh pr merge, written by a printf format this reader does not work out'); return; }
        if (words[a] === 'printf' && args.length > 1 && /%/.test(args[0])) {   // printf fills its format once per round of values
          const [form, ...vals] = args; args = [];
          if (vals.length > MAX_CALLS) { put(out.unread, CLOSED); put(out.blind, CLOSED); return; }   // each value is a round, and a written text may write again
          let left; do { left = vals.length; args.push(form.replace(/%(?:[-\d.]*[sdbiq]|%)/g, (x) => (x === '%%' ? '%' : vals.shift() || ''))); } while (vals.length && vals.length < left);   // a round that takes no value (`%%s`) is the last
        }
        read(args.join(ps ? '\n' : words[a] === 'printf' ? '' : ' ').replace(ps ? /$^/ : /\\n/g, '\n'), start(), null, [], depth + 1);
      }
      /** What stands in front of the program: `env -C <dir> A=b`, `sudo`. */
      function place(words, a, b) {
        for (let i = a; i < b; i++) {
          if (words[i] === '-C') here = into(here, val(words[i + 1] || ''));
          else { const x = /^(\w+)=([\s\S]*)$/.exec(words[i]); if (x) { own.set(key(x[1], ps), lost || twice.has(key(x[1], ps)) ? null : val(x[2])); own.set(OUT + x[1], true); } }
        }
      }
      /** The texts this segment runs: `$( )` with the variables and the directory of the shell around it, the text of an
       *  `eval`, a `bash -c` or a `trap` as the shell hands it over. */
      function runs(words, a, before) {
        const text = cmd.slice(words.spans[0][0], pos);
        const list = ranTexts(text);
        const raw = (i) => cmd.slice(...words.spans[i]);
        const inside = substitutions(text);
        for (const x of list) seen.add(x);
        for (const x of inside) read(x, new Map(env), env.get(DIR), loops, depth + 1);
        let at = a;
        while (/^(?:\w+=|command$|builtin$)/.test(words[at] || '')) at++;
        const none = () => new Map([...env.keys(), ANY].map((name) => [name, null]));
        if (!ps && words[at] === 'trap' && words.length > at + 2) { read(given(raw(at + 1), env, ps), none(), null, loops, depth + 1); return; }
        const win = words.findIndex((x, i) => i >= a && SHELL_WIN.test(x));
        const go = win < 0 ? -1 : words.findIndex((x, i) => i > win && /^(?:-c|-command|\/[ck])$/i.test(x));
        // the text of `iex`, `powershell -Command`, `cmd /c`: a number in it is read, a name of its own is not known
        const at0 = ps && /^(?:iex|invoke-expression)$/i.test(words[at] || '') ? at : go;
        // `@'...'@ | iex`, `$x | iex`: the text comes through the pipe (Windows review of #1279)
        if (wide && ps && at0 === at && at0 >= 0 && words.length === at + 1 && before) {
          const raw0 = cmd.slice(before.spans[0][0], before.spans[before.length - 1][1]);   // `'...' -replace 5, 6 | iex`: changed on its way, so named only
          if (/\bpr\s+merge\b/.test(raw0) && /[^\s@]/.test(raw0.replace(/"(?:[^"`]|`[\s\S])*"|'[^']*'/g, '').replace(/^\s*(?:echo|write-output)\b/i, ''))) { put(out.unread, 'gh pr merge, in a text that is changed in front of iex'); return; }
          read(before.map((x, i) => (i === 0 && TEXT_ONLY.test(x) ? '' : given(cmd.slice(...before.spans[i]), env, ps))).join(' ').replace(/^\s*@|@\s*$/g, ''), none(), here, loops, depth + 1); return;
        }
        if (at0 >= 0 && words.length > at0 + 1) { read(words.slice(at0 + 1).map((x, i) => given(raw(at0 + 1 + i), env, ps)).join(' '), none(), here, loops, depth + 1); return; }
        if (list.length === inside.length && words[at] !== 'eval') return;
        const sh = words.findIndex((x, i) => i >= a && SHELL.test(x));
        const flag = sh < 0 ? -1 : words.findIndex((x, i) => i > sh && /^-\w*c\w*$/.test(x));
        if (!ps && words[at] === 'eval') {
          place(words, a, at);
          read(words.slice(at + 1).map((x, i) => given(raw(at + 1 + i), env, ps)).join(' '), new Map(own), env.get(DIR), loops, depth + 1);
        } else if (flag > 0 && words[flag + 1] !== undefined) {
          place(words, a, sh);
          const known = none();
          if (!ps) {
            known.delete(ANY); if (own.has(ANY)) known.set(ANY, null);
            for (const [n, v] of own) known.set(n, own.get(OUT + n) || process.env[n] !== undefined || v === null ? v : null);
          }
          read(given(raw(flag + 1), env, ps), known, here, loops, depth + 1);
        } else for (const x of list.slice(inside.length)) read(x, none(), here, loops, depth + 1);
        here = env.get(DIR);
      }
    }
    // a text run across the segments (a backtick pair around a `;`): its place is not known, so nothing from here counts
    for (const x of ranTexts(cmd)) if (!seen.has(x)) read(x, new Map([...env.keys()].map((name) => [name, null])), null, [], depth + 1);
    return true;
  }

  // The words are the shell's before it sets `NAME=value` of this call: `n=1 gh pr merge $n` takes the n from before.
  function call(w, own, dir, env) {
    const words = w.map((x) => { const v = expand(x, env, ps); return v === null ? x : v; });
    const named = words.some((x) => /^(?:-[dmrs]*R|--repo(?:=|$))/.test(x));
    const repo = lookup(ps ? 'env:GH_REPO' : 'GH_REPO', own, ps);
    let rows = [[]];   // one row per value of the loops this call uses: [mark, value] pairs
    const used = [...new Set([...[...words, repo || '', dir || ''].join(' ').matchAll(MARK)].map((m) => Number(m[1])))].sort((a, b) => a - b);
    for (const id of used) {
      const { values } = every[id];
      rows = rows.length * values.length <= MAX_CALLS ? rows.flatMap((r) => values.map((v) => [...r, [`\x01${id}\x01`, v]])) : [];
    }
    let all = rows.length > 0;
    for (const r of rows) {
      const fill = (x) => r.reduce((s, [mark, v]) => s.split(mark).join(v), x);
      const mine = words.map(fill);
      const t = mergeTarget(mine) || (named ? null
        : mergeTarget([...mine, '-R', repo ? fill(repo) : repo === null || !dir ? '' : repoOf(fill(dir).split('\x02').reduce(into))]));
      if (t) add(t); else all = false;
    }
    if (all) return;
    const said = w.join(' ').replace(/[\x01-\x08]/g, '?').replace(/\s+/g, ' ').slice(0, 120);
    put(out.unread, said);
    if (!rows.length || selector(w).some((x) => expand(x, env, ps) === null)) put(out.blind, said);
  }
}

/** What the body of the loop at segment `at` changes, up to its `done` or its brace: { all, names, dir }. */
function changedIn(segs, at, ps, cmd) {
  const names = new Set(); let all = false; let dir = false;
  let depth = 0; let from = 0; let inner = 0;   // inner: in a `( )` of the body, which keeps its directory
  for (const [i, w] of segs.slice(at).entries()) {
    let k = 0;
    const gap = i ? cmd.slice(from, w.spans[0][0]) : ''; from = w.spans[w.length - 1][1];
    for (const [j, c] of [...gap].entries()) if (c === '(' && gap[j + 1] !== '(' && gap[j - 1] !== '(') inner++; else if (c === ')' && inner) inner--;
    if (ps && w[0] === '{') { depth++; continue; }
    if (ps && w[0] === '}') { if (--depth <= 0) break; continue; }
    const t = touched(w, 0, cmd.slice(w.spans[0][0], from), !ps && arithmetic(gap), ps);
    all = all || t.all; dir = dir || t.dir; for (const n of t.names) names.add(n);
    if (!inner && w.some((x, j) => (ps ? CD_PS : CD).test(x) || BACK.test(x) ? w.slice(0, j).every((y) => KEYWORD.test(y) || /^(?:\w+=|command$|builtin$)/.test(y)) : false)) dir = true;
    if (ps) { const a = SET_PS.exec(w.join(' ')); if (a) names.add(a[1]); continue; }
    for (; k < w.length && KEYWORD.test(w[k]); k++) if (w[k] === 'while' || w[k] === 'until') depth++;
    if (w[k] === 'for' || w[k] === 'select') { depth++; if (i) names.add(w[k + 1] || ''); }
    if (w[k] === 'done' && --depth <= 0) break;
    if (k) { const u = touched(w, k, '', false, ps); all = all || u.all; dir = dir || u.dir; for (const n of u.names) names.add(n); }
    if (DECLARE.test(w[k])) k++;
    let a;
    for (; (a = /^(\w+)=/.exec(w[k] || '')); k++) names.add(a[1]);
  }
  names.delete('');
  return { all, names, dir };
}

/** The words that say which PR: the number and the repo, not a body or a commit in a variable. */
function selector(w) {
  const out = [];
  for (let i = 3; i < w.length; i++) {
    const x = String(w[i]);
    if (REPO_FLAG.test(x)) out.push(w[++i] || '');
    else if (/^(?:--repo=|-[dmrs]*R)/.test(x)) out.push(x);
    else if (VALUE_FLAGS.has(x) || /^-[dmrs]+[AbFt]$/.test(x)) i++;
    else if (REDIRECT.test(x)) { if (/[<>]$/.test(x)) i++; }
    else if (!x.startsWith('-') && !out.nr) { out.push(x); out.nr = true; }
  }
  return out;
}

/** The repo gh takes in a clone: the remote `gh repo set-default` marked, else upstream before github before origin
 *  (gh 2.92.0 without a terminal, measured by the Windows instance in the review of #1231), else the first remote. */
function cloneRepo(dir, left) {
  if (left <= 0) return '';
  let text = '';
  try {
    text = execFileSync('git', ['-C', dir, 'config', '--get-regexp', '^remote\\..*\\.(url|gh-resolved)$'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: Math.min(5000, left) });
  } catch (e) { return ''; } // CHECK-OK: no clone or no remote - the call then stands in `unread`
  const url = {}; let marked = '';
  for (const l of text.split('\n')) {
    const m = /^remote\.(.+)\.(url|gh-resolved) (.+)$/.exec(l.trim());
    if (m && m[2] === 'url') url[m[1]] = url[m[1]] || slug(m[3]);
    else if (m) marked = m[3] === 'base' ? m[1] : `=${m[3]}`;
  }
  if (marked.startsWith('=')) return marked.slice(1);
  return url[marked] || url.upstream || url.github || url.origin || Object.values(url)[0] || '';
}

function into(base, d) {
  if (d === null) return null;
  if (/[\x01\x02]/.test(d + base)) return `${base || ''}\x02${d}`;   // a loop value: resolved per value, in call()
  const to = nativePath(String(d).replace(/^~(?=$|\/)/, process.env.HOME || process.env.USERPROFILE || '~'));
  return path.isAbsolute(to) ? path.resolve(to) : base && path.resolve(base, to);
}

// The call's own words before any other URL of the text: a URL in a note took the place of the merged PR (second read of #1231).
function lineTarget(cmd) {
  const own = /\bgh\s+pr\s+merge\s+["']?https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/.exec(cmd);
  if (own) return { repo: own[1], nr: own[2] };
  const repo = /(?:-R|--repo)[=\s]+["']?(?:[\w.-]+\/)?([\w.-]+\/[\w.-]+)/.exec(cmd);
  const nr = /\bgh\s+pr\s+merge\s+(?:(?:-R|--repo)[=\s]+\S+\s+)?["']?(\d+)\b/.exec(cmd);
  if (repo && nr) return { repo: repo[1], nr: nr[1] };
  const url = /github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/.exec(cmd);
  return url ? { repo: url[1], nr: url[2] } : null;
}

module.exports = { targets, mergeTarget };
