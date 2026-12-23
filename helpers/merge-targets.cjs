/**
 * merge-targets.cjs - which PRs does this shell command merge? The ONE reader for merge-request-gate,
 * content-review-gate, core-merge-lint-gate and (its own-PR rule) mechanism-guard. Library, no hook.
 *
 * WHY: three gates read the same call three ways (review of #1057, Windows instance), only the first merge of a command
 * was checked, and a repo or number in a variable was "nothing checked" (2026-12-23). The first fix read variables and
 * loops anywhere in the text: a loop that only LOOKED at PRs gave its numbers to the merge loop behind it, so the gates
 * checked the wrong PRs and said nothing (second read of #1231). So the command is walked in its order, as the shell runs
 * it: an assignment counts from where it stands, `NAME=value` in front of a call for that call alone, a loop between its
 * `for` and `done`, a `cd` until the next one or the end of its `( )`.
 *
 * targets(cmd, ps, cwd) -> [{ repo, nr }], each PR once, in the order of the calls. The list carries `unread`: the calls
 * it saw and could not resolve (the PR of the branch, a clone that is gone), so a gate can name them instead of passing
 * them in silence, and `blind`: those of them whose number or repo is a variable or a loop value only the running command
 * knows. Such a call can be written with its numbers; merge-request-gate holds it (2 of 2050 merge commands).
 * Not seen at all: a call by another name (`alias`, `$G pr merge`), and what `xargs` appends.
 * Fixture: scripts/merge-targets-test.cjs
 */
const path = require('path');
const { execFileSync } = require('child_process');
const { shellSegments, ranTexts, isGh, nativePath } = require('./published-text.cjs');
const { slug } = require('./pr-repo.cjs');

const VALUE_FLAGS = new Set(['-R', '--repo', '-b', '--body', '-F', '--body-file', '-t', '--subject', '-A',
  '--author-email', '--match-head-commit']);
/** The target of one call from its words, `gh` first: a PR URL, or a number with --repo. null = not in the words. */
function mergeTarget(w) {
  let repo = '';
  let sel = '';
  for (let i = 3; i < w.length; i++) {
    const x = String(w[i]);
    const glued = /^(?:--repo=|-R=?)(.+)$/.exec(x);   // --repo=V, -R=V, -RV
    if (glued) { repo = glued[1]; continue; }
    if (x === '-R' || x === '--repo') { repo = w[++i] || ''; continue; }
    if (VALUE_FLAGS.has(x) || /^-[dmrs]+[AbFt]$/.test(x)) { i++; continue; }   // -t V, -st V
    if (!x.startsWith('-') && !sel) sel = x;
  }
  const url = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)(?:[/?#].*)?$/.exec(sel);   // also .../files, #issuecomment-1
  if (url) return { repo: url[1], nr: url[2] };
  const slug = /^(?:https?:\/\/)?(?:[\w.-]+\/)?([\w.-]+\/[\w.-]+?)(?:\.git)?$/.exec(repo);   // gh's [HOST/]OWNER/REPO, or a URL
  const nr = /^#?(\d+)$/.exec(sel);
  return nr && slug ? { repo: slug[1], nr: nr[1] } : null;
}

/** Variables of `x` from `env`, then from the environment; null while one stays unknown or a `$( )` is in it. */
function expand(x, env) {
  if (/\$\(|`/.test(x)) return null;
  let unknown = false;
  const out = String(x).replace(/\$(?:\{(?:env:)?(\w+)\}|(?:env:)?(\w+)|[^\s\w])/g, (all, a, b) => {
    const name = a || b;
    const v = name && env.has(name) ? env.get(name) : name && name !== '_' ? process.env[name] : undefined;   // $_ is PowerShell's pipe value, and each shell's own
    if (v === undefined || v === null) unknown = true;
    return String(v);
  });
  return unknown ? null : out;
}

const KEYWORD = /^(?:do|then|else|elif|if|while|until|!|\{|\}|time)$/;
const DECLARE = /^(?:export|declare|local|readonly|typeset)$/;
const TEXT_ONLY = /^(?:echo|printf|write-output|write-host)$/i;   // its words are printed, not run
const CD = /^(?:cd|pushd)$/;
const CD_PS = /^(?:cd|chdir|sl|set-location|push-location|pushd)$/i;
const MAX_CALLS = 400;   // values of nested loops multiply

/** One value list of a loop: variables, `{5..8}` and `{a,b}` resolved. null = known only to the running command. */
function listOf(words, raw, env, ps) {
  const out = [];
  for (const [k, x] of words.entries()) {
    const v = expand(x, env);
    if (v === null || /[*?]/.test(v)) return null;
    const range = /^\{(\d+)\.\.(\d+)\}$/.exec(v); const set = /^(.*)\{([^{}]*,[^{}]*)\}(.*)$/.exec(v);
    if (range) {
      const [a, b] = [Number(range[1]), Number(range[2])];
      if (Math.abs(b - a) > MAX_CALLS) return null;
      for (let n = a; a <= b ? n <= b : n >= b; n += a <= b ? 1 : -1) out.push(String(n));
    } else if (set) out.push(...set[2].split(',').map((m) => set[1] + m + set[3]));
    else out.push(...(/^["']/.test(raw[k]) ? [v] : v.split(ps ? /[\s,]+/ : /\s+/)).filter(Boolean));
  }
  return out;
}

/** Heredoc bodies out of the text; one that is fed to a shell is run, so it is returned as a text of its own. */
function heredocs(cmd) {
  if (!cmd.includes('<<')) return { text: cmd, run: [] };
  const run = []; const out = []; const lines = cmd.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const tags = [];
    const line = lines[i].replace(/(^|[^<])<<-?[ \t]*(['"]?)([A-Za-z_][\w-]*)\2/g, (all, before, q, tag) => { tags.push(tag); return `${before} `; });
    out.push(line);
    for (const tag of tags) {
      const end = lines.findIndex((l, k) => k > i && l.trim() === tag);
      if (end < 0) break;   // no closing line: not a heredoc, or a broken one - the text stays
      if (/(?:^|[;&|(\s/])(?:ba|z|da|k)?sh\b[^;&|]*$/.test(lines[i].slice(0, lines[i].indexOf('<<')))) run.push(lines.slice(i + 1, end).join('\n'));
      i = end;
    }
  }
  return { text: out.join('\n'), run };
}

function targets(command, ps, cwd) {
  const out = []; out.unread = []; out.blind = [];
  const add = (t) => { if (!out.some((o) => o.nr === t.nr && o.repo.toLowerCase() === t.repo.toLowerCase())) out.push(t); };
  let count = 0;
  const doc = heredocs(String(command || ''));
  const readable = walk(doc.text, new Map(), cwd || process.cwd(), 0);
  for (const body of doc.run) walk(body, new Map(), null, 1);
  // a text the parser cannot read to its end (an open quote): what the line names, as before
  if (!readable) { const t = lineTarget(doc.text); if (t) add(t); }
  // one call that names its number and whose clone is gone (`env -C <dir> gh pr merge 67 ... "$(gh pr view 67 -R o/r ...)"`):
  // the repo next to that number elsewhere in the line counts. For a single call only - next to another call it paired
  // this number with that call's repo (builder's deep review of #1065, 2026-12-17).
  if (readable && count === 1 && !out.length && out.unread.length) {
    const t = lineTarget(doc.text);
    if (t && new RegExp(`(?:\\s|/pull/|#)${t.nr}(?!\\d)`).test(out.unread[0])) { add(t); out.unread.length = 0; }
  }
  return out;

  // dir: the directory a call without a repo runs in; null = not known
  function walk(cmd, env, dir, depth) {
    const segs = shellSegments(cmd, ps);
    if (!segs) return false;
    const outer = dir;
    let moved = false;
    const once = new Map();   // variables set exactly once: also known to an inner text, whose place is not
    const set = (name, v) => { env.set(name, v); once.set(name, once.has(name) ? null : v); };
    const shells = []; const loops = [];
    let pos = 0;
    for (const w of segs) {
      for (const c of cmd.slice(pos, w.spans[0][0]).replace(/#[^\n]*/g, '')) {
        if (c === '(') shells.push({ env: new Map(env), dir });
        else if (c === ')' && shells.length) ({ env, dir } = shells.pop());
      }
      pos = w.spans[w.length - 1][1];
      let k = 0;
      while (k < w.length && KEYWORD.test(w[k])) k++;
      if (k === w.length) continue;
      if (w[k] === 'for' && w[k + 2] === 'in') {
        loops.push({ name: w[k + 1], values: listOf(w.slice(k + 3), w.spans.slice(k + 3).map(([a, b]) => cmd.slice(a, b)), env, ps) });
        continue;
      }
      if (ps && /^\$\w+$/.test(w[k]) && w[k + 1] === 'in') {   // foreach ($n in 5,6)
        loops.push({ name: w[k].slice(1), values: listOf(w.slice(k + 2), w.slice(k + 2), env, true) });
        continue;
      }
      if (w[k] === 'done') { loops.pop(); continue; }
      if (ps) {
        const a = /^\$(?:env:)?(\w+)\s*=\s*(.*)$/s.exec(w.slice(k).join(' '));
        if (a) { set(a[1], expand(a[2], env)); continue; }
      }
      const own = new Map(env);
      const assign = (x, to) => { const a = /^(\w+)=([\s\S]*)$/.exec(x); if (a) to(a[1], expand(a[2], env)); return Boolean(a); };
      const from = DECLARE.test(w[k]) ? k + 1 : k;
      if (w.slice(from).every((x) => /^(?:\w+=|-)/.test(x) || from > k)) {   // nothing but assignments: they stay
        for (const x of w.slice(from)) assign(x, set);
        continue;
      }
      while (assign(w[k], (n, v) => own.set(n, v))) k++;
      if ((ps ? CD_PS : CD).test(w[k])) {
        const to = w.slice(k + 1).find((x) => !/^-(?:-|P|L|Path|LiteralPath)$/i.test(x));
        dir = to && to !== '-' ? into(dir, expand(to, env)) : null;
        moved = true;
        continue;
      }
      const g = w.findIndex((x, i) => i >= k && isGh(x));
      if (g < 0 || w[g + 1] !== 'pr' || w[g + 2] !== 'merge' || TEXT_ONLY.test(w[k]) || w.slice(g).some((x) => /^(?:-h|--help)$/.test(x))) continue;
      let here = dir;
      for (let i = k; i < g; i++) {
        if (w[i] === '-C') here = into(here, expand(w[i + 1] || '', env));
        else assign(w[i], (n, v) => own.set(n, v));   // env A=b gh ...
      }
      count++;
      call(w.slice(g), own, here, loops);
    }
    // What the shell runs inside the command (`bash -c`, `$( )`). Its place in the order is not known: a variable set twice
    // is unknown there, and so is the directory once the command changes it.
    if (depth < 3) {
      const known = new Map([...env.keys()].map((n) => [n, once.has(n) ? once.get(n) : env.get(n)]));
      for (const l of loops) known.set(l.name, null);
      for (const t of ranTexts(cmd)) walk(t, new Map(known), moved || /\benv\b[^\n;&|]*\s-C\b/.test(cmd) ? null : outer, depth + 1);
    }
    return true;
  }

  function call(w, env, dir, loops) {
    const used = loops.filter((l) => new RegExp(`\\$\\{?${l.name}\\b`).test(w.join(' ')) || [...env.values()].some((v) => String(v).includes(`$${l.name}`)));
    let rows = [env];
    for (const l of used) {
      rows = l.values && rows.length * l.values.length <= MAX_CALLS
        ? rows.flatMap((e) => l.values.map((v) => new Map(e).set(l.name, v))) : [];
    }
    let all = rows.length > 0;
    for (const e of rows) {
      const words = w.map((x) => { const v = expand(x, e); return v === null ? x : v; });
      let t = mergeTarget(words);
      if (!t && !words.some((x) => /^(?:-R|--repo(?:=|$))/.test(x))) {
        const repo = e.has('GH_REPO') ? e.get('GH_REPO') : process.env.GH_REPO;
        t = mergeTarget([...words, '-R', repo || (repo === null || !dir ? '' : cloneRepo(dir))]);
      }
      if (t) add(t); else all = false;
    }
    if (all) return;
    const said = w.join(' ').replace(/\s+/g, ' ').slice(0, 120);
    out.unread.push(said);
    if (!rows.length || rows.some((e) => selector(w).some((x) => expand(x, e) === null))) out.blind.push(said);
  }
}

/** The words that say which PR: the number and the repo, not a body or a commit in a variable. */
function selector(w) {
  const out = [];
  for (let i = 3; i < w.length; i++) {
    const x = String(w[i]);
    if (x === '-R' || x === '--repo') out.push(w[++i] || '');
    else if (/^(?:--repo=|-R)/.test(x)) out.push(x);
    else if (VALUE_FLAGS.has(x) || /^-[dmrs]+[AbFt]$/.test(x)) i++;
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
