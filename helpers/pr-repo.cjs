/**
 * pr-repo.cjs — which repo(s) does a `gh pr create` in this command target? ['owner/repo', ...] (lowercase).
 *
 * WHY (measured 2026-11-08 on the macOS instance): two instance rules that hold a PR in a self-run repo matched the
 * repo's NAME in the command text, so `env -C <checkout> gh pr create --fill` (repo only implied by the directory)
 * went through. The operator released a core guard that resolves the repo itself (question tool, 2026-11-08).
 *
 * Order, per `gh pr create` invocation, gh's own: `--repo/-R <owner/repo>` (also `-R<value>`); else GH_REPO as gh
 * sees it (a prefix of the call, an `export` or PowerShell `$env:GH_REPO` earlier in the command, the process env);
 * else the base repo of the directory it runs in — `env -C <dir>` before `gh`, else the last `cd <dir>` earlier in the
 * same command, else the hook's cwd — read by baseRepoOf (the remote `gh repo set-default` marked, else the one repo
 * the remotes point at; several without a default give all of them here). An unreadable command or a directory
 * without a remote gives no entry for that invocation (the caller decides; mechanism-guard: "no repo" = "no match").
 * `prCalls` gives the same resolution as the directory per invocation (content-review-gate reads the branch there).
 */
const path = require('path');
const { execFileSync } = require('child_process');
const { shellSegments, nativePath } = require('./published-text.cjs');

function slug(url) {
  const m = /[/:]([^/:]+)\/([^/]+?)(?:\.git)?\/?$/.exec(String(url || '').trim());
  return m ? `${m[1]}/${m[2]}`.toLowerCase() : '';
}

/**
 * The repo gh takes as the base when a call names none, read the way gh reads it (Windows content review: the reader
 * always took `origin`): the remote `gh repo set-default` marked (`remote.<name>.gh-resolved`), else the one GitHub
 * repo the folder's remotes point at. Several remotes on different repos and no default: gh's own pick is not
 * repeated here - { repo: '', all: [...], why }. The caller holds; prTargets (a match list) takes all of them.
 */
function baseRepoOf(dir) {
  let lines = [];
  try {
    lines = execFileSync('git', ['-C', dir, 'config', '--get-regexp', '^remote\\..*\\.(url|gh-resolved)$'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).split('\n');
  } catch (_) { lines = []; }
  const url = new Map();
  let resolved = '';
  for (const l of lines) {
    const m = /^remote\.(.+)\.(url|gh-resolved) (.*)$/.exec(l.trim());
    if (!m) continue;
    if (m[2] === 'url') url.set(m[1], slug(m[3]));
    else resolved = m[3].trim() === 'base' ? m[1] : (/^[\w.-]+\/[\w.-]+$/.test(m[3].trim()) ? `=${m[3].trim()}` : resolved);
  }
  if (resolved.startsWith('=')) return { repo: resolved.slice(1).toLowerCase(), all: [resolved.slice(1).toLowerCase()], why: '' };
  if (resolved && url.get(resolved)) return { repo: url.get(resolved), all: [url.get(resolved)], why: '' };
  const all = [...new Set([...url.values()].filter(Boolean))];
  if (all.length === 1) return { repo: all[0], all, why: '' };
  if (!all.length) return { repo: '', all, why: `the folder ${dir} has no GitHub remote` };
  return { repo: '', all, why: `the folder ${dir} has several remotes (${[...url.keys()].join(', ')}) and no \`gh repo set-default\`` };
}

// gh's GH_REPO: OWNER/REPO or HOST/OWNER/REPO -> 'owner/repo', else ''.
function ownerRepo(v) {
  const r = String(v || '').replace(/\/+$/, '').split('/').slice(-2).join('/').toLowerCase();
  return /^[\w.-]+\/[\w.-]+$/.test(r) ? r : '';
}

function flagValue(w, i, names) {
  const t = w[i];
  for (const f of names) {
    if (t === f) return w[i + 1] || '';
    if (f.startsWith('--') && t.startsWith(f + '=')) return t.slice(f.length + 1);
    // a short flag with its value attached, as gh's flag parser takes it (`-Ro/r`; Windows content review)
    if (!f.startsWith('--') && t.startsWith(f) && t.length > f.length) return t.slice(f.length);
  }
  return null;
}

/**
 * GH_REPO as gh sees it for one segment of the command (Windows content review: `GH_REPO=o/r gh pr merge 5` and
 * `$env:GH_REPO='o/r'; gh pr merge 5` were read as the folder's origin). `cur` is the value carried from earlier
 * segments; returns { next, local }: `next` for the segments after this one, `local` for a gh call IN this segment.
 * Bash: `export GH_REPO=v`, `unset GH_REPO`, a bare `GH_REPO=v` only while it is exported already (else gh never
 * sees it), and `GH_REPO=v` / `env GH_REPO=v` as a prefix of the call. PowerShell: `$env:GH_REPO = v` (any case).
 */
const GH_REPO_RE = /^GH_REPO=(.*)$/;
function ghRepoEnv(w, ps, cur, exported) {
  if (ps) {
    const j = w.join(' ').replace(/\s*=\s*/, '=');
    const m = /^\$env:GH_REPO=(.*)$/i.exec(j);
    return m && w.length <= 3 ? { next: m[1], local: m[1] } : { next: cur, local: cur };
  }
  if (w[0] === 'export') {
    let next = cur;
    for (const x of w.slice(1)) { const m = GH_REPO_RE.exec(x); if (m) next = m[1]; }
    return { next, local: next, exported: true };
  }
  if (w[0] === 'unset' && w.includes('GH_REPO')) return { next: '', local: '' };
  if (w.length && w.every((x) => /^[A-Za-z_]\w*=/.test(x))) {
    const m = w.map((x) => GH_REPO_RE.exec(x)).filter(Boolean).pop();
    return m && exported ? { next: m[1], local: m[1] } : { next: cur, local: cur };
  }
  // a prefix of the call: `GH_REPO=v gh ...`, `env [-C d] GH_REPO=v gh ...` - for this call only
  let local = cur;
  for (let i = 0; i < w.length; i++) {
    const x = w[i];
    const m = GH_REPO_RE.exec(x);
    if (m) { local = m[1]; continue; }
    if (/^[A-Za-z_]\w*=/.test(x) || /(^|\/)env$/.test(x) || /^-/.test(x)) continue;
    if (/^-/.test(w[i - 1] || '') && /(^|\/)env$/.test(w[0])) continue;   // the value of an env flag (`-C <dir>`)
    break;                                                                 // the command itself
  }
  return { next: cur, local };
}

/**
 * Every `gh pr <verb>` invocation (verbs: e.g. ['create']) with the directory it runs in: [{ dir, verb, repoFlag }].
 * `dir` follows `env -C <dir>` before `gh`, else the last `cd <dir>` earlier in the command, else `cwd`; `repoFlag`
 * is the raw `--repo/-R` value or ''. null when the command cannot be read to its end. Also the reader of the
 * directory for content-review-gate (2026-11-12: it scored the hook cwd's branch, not the `env -C` clone's).
 */
const DIR_SH = /^(?:cd|pushd)$/;
const DIR_PS = /^(?:cd|chdir|sl|set-location|push-location|pushd)$/i;

function prCalls(cmd, cwd, ps, verbs) {
  const segs = shellSegments(String(cmd || ''), ps);
  if (!segs) return null;
  const home = process.env.HOME || process.env.USERPROFILE || '';
  // nativePath: a Git Bash `cd /c/...` is no directory node can use on Windows (docs/os-traps.md OS-19)
  const abs = (base, d) => path.resolve(base, nativePath(String(d).replace(/^~(?=$|\/)/, home)));
  let dir = cwd || process.cwd();
  let ghRepo = process.env.GH_REPO || '';
  let exported = Object.prototype.hasOwnProperty.call(process.env, 'GH_REPO');
  const out = [];
  for (const w of segs) {
    const env = ghRepoEnv(w, ps, ghRepo, exported);
    ghRepo = env.next;
    if (env.exported) exported = true;
    // A directory change (Windows review of #526, 2026-11-13: only a lower-case `cd` was read). Bash: cd, pushd.
    // PowerShell (case-insensitive): cd, chdir, sl, Set-Location, Push-Location, pushd; a -Path / -LiteralPath flag
    // word is skipped. `cd -` and popd are not followed (the earlier directory is not tracked).
    if (ps ? DIR_PS.test(w[0] || '') : DIR_SH.test(w[0] || '')) {
      const to = w.slice(1).find((x) => !/^-(?:-|P|L|Path|LiteralPath)$/i.test(x));
      if (to && to !== '-') dir = abs(dir, to);
      continue;
    }
    // `gh`, a path to it, or gh.exe (the same review: `gh.exe pr create` was not seen as a gh call)
    const g = w.findIndex((x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '') === 'gh');
    if (g < 0 || w[g + 1] !== 'pr' || !verbs.includes(w[g + 2])) continue;
    let here = dir;
    for (let i = 0; i < g; i++) {
      if (w[i] === 'env' || /(^|\/)env$/.test(w[i])) {
        for (let j = i + 1; j < g; j++) if (w[j] === '-C' && w[j + 1]) here = abs(here, w[j + 1]);
      }
    }
    let repo = '';
    for (let j = g + 3; j < w.length; j++) repo = flagValue(w, j, ['--repo', '-R']) || repo;
    out.push({ dir: here, verb: w[g + 2], repoFlag: repo, repoEnv: env.local });
  }
  return out;
}

function prTargets(cmd, cwd, ps) {
  const out = [];
  for (const c of prCalls(cmd, cwd, ps, ['create']) || []) {
    // gh's order: -R/--repo, then GH_REPO, then the folder's base repo; several remotes without a default give all
    // of them (a match list: a rule naming any of them holds).
    if (c.repoFlag) { if (c.repoFlag.includes('/')) out.push(ownerRepo(c.repoFlag) || c.repoFlag.toLowerCase()); continue; }
    if (c.repoEnv) { if (ownerRepo(c.repoEnv)) out.push(ownerRepo(c.repoEnv)); continue; }
    out.push(...baseRepoOf(c.dir).all);
  }
  return out;
}

/**
 * The PR every `gh pr <verb>` invocation of the command acts on: [{ repo, nr, why }] - `repo` 'owner/repo' (lowercase),
 * `nr` a number string, or nr null with `why` when the target cannot be resolved. The caller HOLDS an unresolved
 * target; it never reads "no target" as "nothing to check".
 *
 * WHY (weak-checks run 2026-11-29, core gates finding 18): content-review-gate and merge-request-gate each read the
 * target with their own regex, only as `gh pr merge <nr> [-R x]` with the number right after the verb - so
 * `gh pr merge 5 --squash` in the repo's folder (no -R), `gh pr merge --squash 5 -R o/r`, `gh pr merge -R o/r --squash 5`
 * and `gh pr merge feat/x -R o/r` passed both with "no repo and number in the command, nothing checked".
 *
 * Read the way gh reads it: the selector is the first word after the verb that is no flag and no flag's value - a
 * number, a PR URL in any case (which also names the repo) or a branch; none = the branch checked out where the call
 * runs. The repo is `-R/--repo` (OWNER/REPO or HOST/OWNER/REPO, `-R<value>` too), else GH_REPO as gh sees it, else the
 * base repo of the directory the call runs in (baseRepoOf); several remotes and no `gh repo set-default` is unresolved
 * - gh's own pick there is not repeated, so the caller holds (Windows content review: the reader took `origin` and
 * checked a PR gh would not merge). A
 * branch is turned into its number through `gh pr view <branch> -R <repo> --json number` (`ghRun(args)` -> stdout, the
 * caller's seam); without `ghRun`, or when that read fails, the target is unresolved.
 */
// gh pr flags that take a value (merge, view, comment, review, edit, close, ready, checkout): the value is no selector.
const PR_VALUE_FLAGS = new Set(['-R', '--repo', '-t', '--subject', '-b', '--body', '-F', '--body-file', '-A', '--author-email',
  '--match-head-commit', '-q', '--jq', '--json', '-T', '--template', '--add-label', '--remove-label', '--add-reviewer',
  '--remove-reviewer', '--add-assignee', '--remove-assignee', '--add-project', '--remove-project', '-B', '--base',
  '--milestone']);
// Not here on purpose: `-m` (merge: --merge), `-c` (review: --comment), `-d` (merge: --delete-branch) take no value.
function prSelectors(cmd, ps, verb) {
  const segs = shellSegments(String(cmd || ''), ps);
  if (!segs) return null;
  const out = [];
  for (const w of segs) {
    const g = w.findIndex((x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '') === 'gh');
    if (g < 0 || w[g + 1] !== 'pr' || w[g + 2] !== verb) continue;
    let sel = null;
    let repo = '';
    for (let j = g + 3; j < w.length; j++) {
      const t = w[j];
      const r = flagValue(w, j, ['--repo', '-R']);
      if (r !== null) repo = r;
      if (t.startsWith('-')) { if (PR_VALUE_FLAGS.has(t)) j++; continue; }
      if (sel === null) sel = t;
    }
    out.push({ sel, repo });
  }
  return out;
}

function prTargetsOf(cmd, cwd, ps, verb, ghRun) {
  const calls = prCalls(cmd, cwd, ps, [verb]);
  const sels = prSelectors(cmd, ps, verb);
  if (calls === null || sels === null) return [{ repo: '', nr: null, why: 'the command cannot be read to its end (a heredoc or an open quote)' }];
  const out = [];
  calls.forEach((c, i) => {
    const { sel, repo: flag } = sels[i] || { sel: null, repo: '' };
    const url = /github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/i.exec(sel || '');
    if (url) { out.push({ repo: url[1].toLowerCase(), nr: url[2], why: '' }); return; }
    // gh's order (Windows content review): -R/--repo, then GH_REPO, then the folder's base repo (baseRepoOf).
    let repo;
    let why = '';
    if (flag) { repo = ownerRepo(flag); if (!repo) why = `the repo "${flag}" is no OWNER/REPO`; }
    else if (c.repoEnv) { repo = ownerRepo(c.repoEnv); if (!repo) why = `GH_REPO "${c.repoEnv}" is no OWNER/REPO`; }
    else { const b = baseRepoOf(c.dir); repo = b.repo; why = b.why; }
    if (!repo) { out.push({ repo: '', nr: null, why }); return; }
    if (sel && /^#?\d+$/.test(sel)) { out.push({ repo, nr: sel.replace(/^#/, ''), why: '' }); return; }
    // a branch, or no selector at all: the PR of that branch (gh's own rule: no selector = the current branch)
    let branch = sel;
    if (!branch) {
      try {
        branch = execFileSync('git', ['-C', c.dir, 'symbolic-ref', '--short', '-q', 'HEAD'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).trim();
      } catch (_) { branch = ''; }
      if (!branch || branch === 'HEAD') { out.push({ repo, nr: null, why: `no PR named and no branch checked out in ${c.dir}` }); return; }
    }
    if (typeof ghRun !== 'function') { out.push({ repo, nr: null, why: `the PR of branch "${branch}" was not looked up` }); return; }
    try {
      const n = String(JSON.parse(ghRun(['pr', 'view', branch, '-R', repo, '--json', 'number'])).number || '');
      if (/^\d+$/.test(n)) { out.push({ repo, nr: n, why: '' }); return; }
    } catch (_) { /* below */ }
    out.push({ repo, nr: null, why: `no PR found for branch "${branch}" in ${repo}` });
  });
  return out;
}

/** Why no `gh pr <verb>` call was read although the gate saw one: a nested shell is named as such (Windows content review). */
function noCallWhy(cmd, verb) {
  const nested = /(?:^|[\s;&|(])(?:bash|sh|zsh|dash|pwsh|powershell|cmd)(?:\.exe)?(?:\s+-\w+)*\s+(?:-c|-Command|\/c)\b/i.test(String(cmd || ''));
  return nested
    ? `no gh pr ${verb} call read at the top level: it sits inside a nested shell (bash -c, pwsh -Command, cmd /c), which the reader does not open`
    : `no gh pr ${verb} call read`;
}

module.exports = { prTargets, prCalls, prTargetsOf, noCallWhy, baseRepoOf, slug };
