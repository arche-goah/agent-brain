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
 * Not seen at all: a call by another name (`alias`, `$G pr merge`), what `xargs` appends, and a script file this command
 * does not write itself.
 * Fixture: scripts/merge-targets-test.cjs
 */
const path = require('path');
const { execFileSync } = require('child_process');
const { shellSegments, ranTexts, isGh, nativePath } = require('./published-text.cjs');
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
  if (/\$\(|`/.test(x)) return null;
  let unknown = false;
  const out = String(x).replace(/\$(?:\{(?:env:)?(\w+)\}|(?:env:)?(\w+)|[^\s\w])/g, (all, a, b) => {
    const name = a || b;
    const v = name && lookup(name, env, ps);
    if (v === undefined || v === null) unknown = true;
    return String(v);
  });
  return unknown ? null : out;
}
const key = (name, ps) => (ps ? name.toLowerCase() : name);
function lookup(name, env, ps) {
  if (env.has(key(name, ps))) return env.get(key(name, ps));
  if (env.has(ANY) && !/^(?:GH_REPO|HOME|USERPROFILE)$/i.test(name)) return null;
  return name === '_' ? undefined : process.env[name];   // $_ is PowerShell's pipe value, and each shell's own
}

const KEYWORD = /^(?:do|then|else|elif|if|while|until|!|\{|\}|time)$/;
const SHELL = /^(?:\S*\/)?(?:ba|z|da|k)?sh(?:\.exe)?$/;
const CHANGE = /^\$?(\w+)(?:\+\+|--|[-+*\/]=|\[)/;   // n++, n+=1, n[0]=1
const ANY = '\0any';   // in a variable map: a text this reader does not see may have set any name
const SET_PS = /^\$(?:(?:env|script|global|local|private):)?(\w+)\s*=(?!=)\s*(.*)$/s;
const FUNCTION = /(?:^|[\s;&|(){}])(?:function\s+[\w-]+|[\w-]+\s*\(\s*\)\s*[{(])/;
const MARK = /\x01(\d+)\x01/g;
const DECLARE = /^(?:export|declare|local|readonly|typeset)$/;
const TEXT_ONLY = /^(?:echo|printf|write-output|write-host)$/i;   // its words are printed, not run
const CD = /^(?:cd|pushd)$/;
const BACK = /^(?:popd|pop-location)$/i;
const CD_PS = /^(?:cd|chdir|sl|set-location|push-location|pushd)$/i;
const MAX_CALLS = 400;   // values of nested loops multiply

/** What one segment does to variables beyond a plain assignment: { all, names }, `all` = any name. `raw` is its text,
 *  `arith` says it stands in `(( ))`. A name too many costs a hold with a way on, a name too few names the wrong PR. */
function touched(w, k, raw, arith, ps) {
  const names = new Set(); let all = false;
  const ids = (xs) => { for (const x of xs) for (const m of String(x).matchAll(/[A-Za-z_]\w*/g)) names.add(m[0]); };
  let i = k;
  while (/^(?:\w+=|command$|builtin$)/.test(w[i] || '')) i++;
  const c = w[i] || ''; const rest = w.slice(i + 1);
  const change = CHANGE.exec(c); if (change) names.add(change[1]);
  if (ps) {
    const line = w.slice(k).join(' ');
    if (/^[$[]/.test(line) && /=|\+\+|--/.test(line) && !SET_PS.test(line)) for (const m of line.matchAll(/\$\{?(?:\w+:)?(\w+)/g)) names.add(m[1]);
    if (/^(?:(?:set|new|clear|remove)-variable|[snr]v|clv)$/i.test(c)) ids(rest);
    for (const m of raw.matchAll(/\s-(?:\w+variable|[oepwi]v)\s+["']?\+?(\w+)/gi)) names.add(m[1]);   // -OutVariable n
    return { all: /^(?:\.|iex|invoke-expression)$/i.test(c), names };
  }
  if (arith) ids(w);
  if (/^(?:let|mapfile|readarray|getopts)$/.test(c) || (c === 'printf' && /^-v/.test(rest[0] || ''))) ids(rest.map((x) => x.replace(/^-v/, '')));
  if (c === 'read') for (const x of rest) if (/^\w+$/.test(x)) names.add(x);
  if (DECLARE.test(c)) {
    const flags = rest.filter((x) => /^-/.test(x)).join('');
    if (flags.includes('n')) all = true;   // a second name for another variable
    for (const x of rest) if (flags.includes('i') || CHANGE.test(x)) ids([x.split('=')[0]]);
  }
  for (const m of raw.matchAll(/\$\{(\w+):?=/g)) names.add(m[1]);
  for (const m of raw.matchAll(/\$\(\(([\s\S]*?)\)\)/g)) if (/\+\+|--|(?:^|[^=!<>])=(?!=)/.test(m[1])) ids([m[1]]);
  return { all: all || /^(?:eval|source|\.)$/.test(c), names };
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
  return out.every((v) => /^[\w./#:@+-]+$/.test(v)) ? out : null;
}

/** Heredoc bodies out of the text. One that is run comes back as a text of its own: fed to a shell (`bash <<E`, `<<E | sh`,
 *  `ssh h "bash -s" <<E`), or written to a file this command runs further on. */
function heredocs(cmd) {
  if (!cmd.includes('<<')) return { text: cmd, run: [] };
  const run = []; const out = []; const lines = cmd.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const tags = []; const first = lines[i];
    const line = first.replace(/(^|[^<])<<-?[ \t]*(['"]?)([A-Za-z_][\w-]*)\2/g, (all, before, q, tag) => { tags.push(tag); return `${before} `; });
    out.push(line);
    for (const tag of tags) {
      const end = lines.findIndex((l, k) => k > i && l.trim() === tag);
      if (end < 0) break;   // no closing line: not a heredoc, or a broken one - the text stays
      const body = lines.slice(i + 1, end).join('\n');
      i = end;
      if (!/\bmerge\b/.test(body)) continue;
      if (/(?:^|[;&|(\s/"'])(?:ba|z|da|k)?sh\b[^;&|]*$/.test(first.slice(0, first.indexOf('<<')))
        || /\|\s*(?:sudo\s+)?(?:\S*\/)?(?:ba|z|da|k)?sh\b/.test(line)
        || runLater(line, () => `${line}\n${lines.slice(end + 1).join('\n')}`)) run.push(body);
    }
  }
  return { text: out.join('\n'), run };
}

/** Is the file this line writes run by the rest of the command? By its name: the folder can be written another way there. */
const RUN_WORD = /(?:(?:^|[\s;&|(])(?:(?:(?:ba|z|da|k)?sh|source|\.|exec|nohup|time|sudo|command)\s+(?:-\w+\s+)*)+|(?:^|[;&|(\n])\s*)["']?([^\s"';&|()<>]+)/g;
function runLater(line, rest) {
  const base = (x) => path.posix.basename(x.replace(/\\/g, '/'));
  const to = /(?:>>?\|?|\btee\s+(?:-a\s+)?)\s*(?!&)(?:"([^"]+)"|'([^']+)'|([^\s;&|<>]+))/.exec(line);
  const name = to && base(to[1] || to[2] || to[3]);
  return Boolean(name) && [...rest().matchAll(RUN_WORD)].some((m) => base(m[1]) === name);
}

/** PowerShell in the form the walk reads: `@(5,6)` as `5,6`, each brace a line of its own (outside quotes and `${name}`). */
function plainPs(cmd) {
  return cmd.replace(/@\(\s*([\w"'$,.\s/#:-]*?)\s*\)/g, (all, list) => list.replace(/\s*[,\n]\s*/g, ','))
    .replace(/"(?:[^"`]|`[\s\S])*"|'[^']*'|\$\{[^}]*\}|[{}]/g, (x) => (x === '{' || x === '}' ? `\n${x}\n` : x));
}

function targets(command, ps, cwd) {
  const out = []; out.unread = []; out.blind = [];
  const add = (t) => { if (!out.some((o) => o.nr === t.nr && o.repo.toLowerCase() === t.repo.toLowerCase())) out.push(t); };
  const put = (list, x) => { if (!list.includes(x)) list.push(x); };
  let count = 0;
  const every = [];   // the loops seen, by the number in their mark
  // a here-string is an argument of its command (`read n <<< 5`), unless it is a text a shell may run
  const cmd = ps ? plainPs(String(command || ''))
    : String(command || '').replace(/<<<\s*("(?:[^"\\]|\\[\s\S])*"|'[^']*'|[^\s;&|]+)/g, (all, x) => (/\bmerge\b/.test(x) ? all : ' '));
  // a function runs where it is called, not where it stands: beside one, a name that is set in two places is unknown
  const twice = new Set();
  if (!ps && FUNCTION.test(cmd)) {
    const once = new Set();
    for (const m of cmd.matchAll(/(?:^|[\s;&|(){}])(?:(\w+)\+?=|for\s+(\w+)\s)/g)) { const n = m[1] || m[2]; if (once.has(n)) twice.add(n); once.add(n); }
  }
  const readable = read(cmd, new Map(), cwd || process.cwd(), [], 0);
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
    if (depth > 4) return true;
    const doc = heredocs(text);
    const ok = walk(doc.text, env, dir, loops, depth);
    if (!ok) { const t = lineTarget(doc.text); if (t) add(t); }
    for (const body of doc.run) read(body, new Map(), null, [], depth + 1);
    return ok;
  }

  // dir: the directory a call without a repo runs in; null = not known
  function walk(cmd, env, dir, outer, depth) {
    const segs = shellSegments(cmd, ps);
    if (!segs) return false;
    const val = (x) => expand(x, env, ps);
    const set = (name, v) => env.set(key(name, ps), twice.has(name) ? null : v);
    const loops = [...outer]; const ends = [];   // ends: what `done`, `fi`, `esac` and `}` close
    const shells = []; const dirs = []; const seen = new Set();
    let pos = 0; let body = null; let apart = false;   // apart: behind && or ||, or a stage of a pipe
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
      if (t.all) { for (const n of env.keys()) if (!/^gh_repo$/i.test(n)) env.set(n, null); env.set(ANY, null); }
      for (const n of t.names) set(n, null);
    };
    const close = (kind) => { const i = ends.map((e) => e.kind).lastIndexOf(kind); return i < 0 ? null : ends.splice(i)[0]; };
    for (const [n, w] of segs.entries()) {
      const gap = cmd.slice(pos, w.spans[0][0]).replace(/#[^\n]*/g, '');
      if (!ps) {
        for (const [i, c] of [...gap].entries()) {   // `(( ))` is no shell of its own
          if (c === '(') shells.push(gap[i + 1] === '(' || gap[i - 1] === '(' ? null : { env: new Map(env), dir });
          else if (c === ')' && shells.length) { const s = shells.pop(); if (s) ({ env, dir } = s); }
        }
      }
      pos = w.spans[w.length - 1][1];
      const piped = /(?:^|[^|])\|&?\s*$/.test(gap) || /^\s*(?:\|(?!\|)|&(?![&>]))/.test(cmd.slice(pos));   // or in the background
      apart = piped || /&&|\|\|/.test(gap);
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
      const own = new Map(env); let here = dir;
      runs(w, k);
      change(touched(w, k, cmd.slice(w.spans[0][0], pos), !ps && arithmetic(gap), ps));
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
      if (!ps && c === 'case') ends.push({ kind: 'case', before: new Map(env) });   // always joined
      if (!ps && c === 'esac') { const e = close('case'); if (e) env = join([e.before, env]); continue; }
      if (!ps && c === 'fi') { const e = close('if'); if (e) env = join([...e.ways, env, ...(e.open || e.apart || piped ? [e.before] : [])]); continue; }
      const keep = (name, v) => {
        const had = lookup(name, env, ps);
        set(name, piped || (apart && had !== undefined && had !== v) ? null : v);
      };
      if (ps) {
        const a = SET_PS.exec(w.slice(k).join(' '));
        if (a) { keep(a[1], val(a[2])); continue; }
      }
      if (c === 'unset') { for (const x of w.slice(k + 1)) if (/^\w+$/.test(x)) keep(x, ''); continue; }
      const assign = (x, to) => { const a = /^(\w+)=([\s\S]*)$/.exec(x); if (a) to(a[1], val(a[2])); return Boolean(a); };
      const from = DECLARE.test(c) ? k + 1 : k;
      if (w.slice(from).every((x) => /^(?:\w+=|-)/.test(x) || from > k)) {   // nothing but assignments: they stay
        for (const x of w.slice(from)) assign(x, keep);
        continue;
      }
      while (assign(w[k], (name, v) => own.set(key(name, ps), v))) k++;
      if (BACK.test(w[k])) { dir = dirs.length ? dirs.pop() : null; continue; }
      if ((ps ? CD_PS : CD).test(w[k])) {
        const to = w.slice(k + 1).find((x) => !/^-(?:-|P|L|Path|LiteralPath)$/i.test(x));
        if (/^push/i.test(w[k])) dirs.push(dir);
        dir = to && to !== '-' ? into(dir, val(to)) : null;
        continue;
      }
      const g = w.findIndex((x, i) => i >= k && isGh(x));
      if (g < 0 || w[g + 1] !== 'pr' || w[g + 2] !== 'merge' || TEXT_ONLY.test(w[k]) || w.slice(g).some((x) => /^(?:-h|--help)$/.test(x))) continue;
      place(w, k, g);
      count++;
      call(w.slice(g), own, here, env);

      /** What stands in front of the program: `env -C <dir> A=b`, `sudo`. */
      function place(words, a, b) {
        for (let i = a; i < b; i++) {
          if (words[i] === '-C') here = into(here, val(words[i + 1] || ''));
          else { const x = /^(\w+)=([\s\S]*)$/.exec(words[i]); if (x) own.set(key(x[1], ps), val(x[2])); }
        }
      }
      /** The texts this segment runs: `$( )` with the variables and the directory of the shell around it, the text of a
       *  `bash -c` with those of the call. */
      function runs(words, a) {
        const text = cmd.slice(words.spans[0][0], pos);
        const list = ranTexts(text);
        if (!list.length) return;
        const sh = words.findIndex((x, i) => i >= a && SHELL.test(x));
        for (const x of list) {
          seen.add(x);
          if (sh >= 0) place(words, a, sh);
          read(x, new Map(sh >= 0 ? own : env), sh >= 0 ? here : dir, loops, depth + 1);
        }
        here = dir;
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
    const repo = lookup('GH_REPO', own, ps);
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
        : mergeTarget([...mine, '-R', repo ? fill(repo) : repo === null || !dir ? '' : cloneRepo(fill(dir).split('\x02').reduce(into))]));
      if (t) add(t); else all = false;
    }
    if (all) return;
    const said = w.join(' ').replace(/\s+/g, ' ').slice(0, 120);
    put(out.unread, said);
    if (!rows.length || selector(w).some((x) => expand(x, env, ps) === null)) put(out.blind, said);
  }
}

/** What the body of the loop at segment `at` changes, up to its `done` or its brace: { all, names }. */
function changedIn(segs, at, ps, cmd) {
  const names = new Set(); let all = false;
  let depth = 0; let from = 0;
  for (const [i, w] of segs.slice(at).entries()) {
    let k = 0;
    const gap = i ? cmd.slice(from, w.spans[0][0]) : ''; from = w.spans[w.length - 1][1];
    if (ps && w[0] === '{') { depth++; continue; }
    if (ps && w[0] === '}') { if (--depth <= 0) break; continue; }
    const t = touched(w, 0, cmd.slice(w.spans[0][0], from), !ps && arithmetic(gap), ps);
    all = all || t.all; for (const n of t.names) names.add(n);
    if (ps) { const a = SET_PS.exec(w.join(' ')); if (a) names.add(a[1]); continue; }
    for (; k < w.length && KEYWORD.test(w[k]); k++) if (w[k] === 'while' || w[k] === 'until') depth++;
    if (w[k] === 'for' || w[k] === 'select') { depth++; if (i) names.add(w[k + 1] || ''); }
    if (w[k] === 'done' && --depth <= 0) break;
    if (k) { const u = touched(w, k, '', false, ps); all = all || u.all; for (const n of u.names) names.add(n); }
    if (DECLARE.test(w[k])) k++;
    let a;
    for (; (a = /^(\w+)=/.exec(w[k] || '')); k++) names.add(a[1]);
  }
  names.delete('');
  return { all, names };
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
function cloneRepo(dir) {
  let text = '';
  try {
    text = execFileSync('git', ['-C', dir, 'config', '--get-regexp', '^remote\\..*\\.(url|gh-resolved)$'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 });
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
  if (/[\x01\x02]/.test(d + base)) return base && `${base}\x02${d}`;   // a loop value: resolved per value, in call()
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
