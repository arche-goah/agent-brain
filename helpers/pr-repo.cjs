/**
 * pr-repo.cjs — which repo(s) does a `gh pr create` in this command target? ['owner/repo', ...] (lowercase).
 *
 * WHY (measured 2026-11-08 on the macOS instance): two instance rules that hold a PR in a self-run repo matched the
 * repo's NAME in the command text, so `env -C <checkout> gh pr create --fill` (repo only implied by the directory)
 * went through. The operator released a core guard that resolves the repo itself (question tool, 2026-11-08).
 *
 * Order, per `gh pr create` invocation: `--repo/-R <owner/repo>`; else the directory it runs in — `env -C <dir>`
 * before `gh`, else the last `cd <dir>` earlier in the same command, else the hook's cwd — read through
 * `git -C <dir> config --get remote.origin.url`. An unreadable command or a directory without an origin gives no
 * entry for that invocation (the caller decides; mechanism-guard treats "no repo" as "no match").
 * `prCalls` gives the same resolution as the directory per invocation (content-review-gate reads the branch there).
 */
const path = require('path');
const { execFileSync } = require('child_process');
const { shellSegments, nativePath } = require('./published-text.cjs');

function slug(url) {
  const m = /[/:]([^/:]+)\/([^/]+?)(?:\.git)?\/?$/.exec(String(url || '').trim());
  return m ? `${m[1]}/${m[2]}`.toLowerCase() : '';
}

function originOf(dir) {
  try {
    return slug(execFileSync('git', ['-C', dir, 'config', '--get', 'remote.origin.url'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }));
  } catch (_) { return ''; }
}

function flagValue(w, i, names) {
  const t = w[i];
  for (const f of names) {
    if (t === f) return w[i + 1] || '';
    if (f.startsWith('--') && t.startsWith(f + '=')) return t.slice(f.length + 1);
  }
  return null;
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
  const out = [];
  for (const w of segs) {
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
    out.push({ dir: here, verb: w[g + 2], repoFlag: repo });
  }
  return out;
}

function prTargets(cmd, cwd, ps) {
  const out = [];
  for (const c of prCalls(cmd, cwd, ps, ['create']) || []) {
    const r = c.repoFlag ? (c.repoFlag.includes('/') ? c.repoFlag.toLowerCase() : '') : originOf(c.dir);
    if (r) out.push(r);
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
 * number, a PR URL (which also names the repo) or a branch; none = the branch checked out where the call runs. The repo
 * is `-R/--repo` (OWNER/REPO or HOST/OWNER/REPO), else the origin of the directory the call runs in (prCalls). A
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
    const url = /github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/.exec(sel || '');
    if (url) { out.push({ repo: url[1].toLowerCase(), nr: url[2], why: '' }); return; }
    let repo = flag ? flag.split('/').slice(-2).join('/').toLowerCase() : originOf(c.dir);
    if (flag && !/^[\w.-]+\/[\w.-]+$/.test(repo)) repo = '';
    if (!repo) { out.push({ repo: '', nr: null, why: flag ? `the repo "${flag}" is no OWNER/REPO` : `the folder ${c.dir} has no origin remote` }); return; }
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

module.exports = { prTargets, prCalls, prTargetsOf, slug };
