#!/usr/bin/env node
/**
 * shared-working-copy-guard.cjs — PreToolUse(Bash|PowerShell|Monitor): two sessions, one working
 * copy — git writes that act on the WHOLE index or HEAD are refused while another session
 * works in the same checkout, and a merge/rebase another session started is not touched.
 *
 * WHY (three incidents in three days on the proving brain, 2026-10-11..13; the ledger
 * entry had the invariant each time and no carrier): (1) `git add -A <paths>` staged into
 * a rebase the other session had open; (2) `git commit --amend` rewrote the other
 * session's commit that had landed between two own commits; (3) `git commit -m` took the
 * whole index — the other session's staged files went out under the wrong message. All
 * three share one root: a working copy has ONE index and ONE HEAD, and git cannot tell
 * two sessions apart. Separate worktrees do not fit a brain: both sessions append to the
 * same protocol, log and ledger files, so a branch per session only moves the collision
 * into the merge. The operator's direction (2026-10-13): "the agreement between local
 * parallel sessions needs extended mechanics that ensures clean parallel work without
 * conflicts".
 *
 * WHAT IT DOES. Only when the target checkout is SHARED (see below):
 *   - `git commit` without a pathspec, `commit -a/--all`, `commit --amend`  → deny
 *     (commit BY PATH: `git commit <paths> -m …` takes only those files)
 *   - `git add -A/--all/-u/--update/.`                                        → deny
 *   - `git stash …`, `git reset --hard/--merge/--keep`, `git checkout <branch>`,
 *     `git switch …`                                                           → deny
 *   - `git rebase`, `git merge` (not --ff-only), `git pull` (not --ff-only),
 *     `git cherry-pick`, `git revert`                                          → deny
 *   - `git push --force/-f/--force-with-lease`                                 → deny
 *   Every refusal names the by-path form that passes. The marker `# MECHANISM-OK: <why>`
 *   opens a rule, as with mechanism-guard — a deviation is possible, never silent.
 * And in every checkout, shared or not, when `.git/rebase-merge`, `rebase-apply`,
 * `MERGE_HEAD` or `CHERRY_PICK_HEAD` exists: the operation belongs to the session that
 * started it. The guard writes `.git/claude-op-owner` (the session id from the hook input)
 * when it lets a rebase/merge/pull/cherry-pick start; while the operation is open, a git
 * write from a session that is not the owner is refused — WHEN a second session runs.
 * With one session on the machine the owner file is ignored: a leftover operation of a
 * dead session is the live session's to finish.
 *
 * SHARED means: a second claude session exists on this machine (process list, CLI calls
 * such as `claude plugin list` filtered out as in scripts/parallel-sessions.sh), AND the
 * target checkout is not private to this session. Private: a path under the harness's
 * scratchpad tree (`…/claude-<uid>/<project>/<session>/…`, on Windows `…\claude\<project>\<session>\…`, e.g. a `git worktree` a
 * session made for one PR; and the newer `…/claude-<uid>/s/<number>/scratchpad/…`, on Windows again without the uid). Repo-exact detection (lsof: another session's cwd IS this
 * checkout) marks shared for sure; without lsof the count alone decides — a checkout
 * both sessions reach via `git -C <path>` (the shared-memory repo) is shared although it
 * is nobody's cwd, and that is exactly incident (2) and (3).
 * Since 2026-12-08 a call that moves HEAD or starts an operation asks WHO works in the
 * checkout (session-areas.cjs presenceIn: a live peer's session folder, claim or recent
 * write there); with none it passes, and the session's own claim makes the checkout its
 * own. A whole-index commit or add keeps the count rule. The registry naming no live peer
 * leaves the count rule in place.
 *
 * Fail-open on every error (read-only hook, no decision on a broken probe). Log:
 * <project>/.claude-state/shared-working-copy-guard.log.
 * Fixture seam: SHARED_COPY_FIXTURE_SESSIONS="<cwd1>;<cwd2>" stands in for the process
 * list (one entry per session), so the logic is testable on every platform.
 */
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const OP_STATES = ['rebase-merge', 'rebase-apply', 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD'];

// OS-15: a hook never starts a Git-Bash tool by bare name — on Windows the hook's PATH has no
// Git\usr\bin. `ps` runs only on macOS/Linux (the win32 branch uses PowerShell) and is
// resolved to its absolute path; an unresolvable tool makes the count "unknown" (fail-open).
const PS = ['/bin/ps', '/usr/bin/ps'].find((p) => fs.existsSync(p)) || null;

// A command typed in Git Bash carries MSYS paths (`git -C /c/work/repo`); node resolves
// `/c/...` against the drive of the cwd and lands in `C:\c\...`. Translate the drive form;
// an MSYS-only path (`/tmp/...`) stays unresolvable and the call is skipped (fail-open).
function fromShellPath(p) {
  if (process.platform !== 'win32') return p;
  const m = /^\/([a-zA-Z])(\/.*)?$/.exec(p);
  return m ? `${m[1].toUpperCase()}:${m[2] || '/'}` : p;
}
const OWNER_FILE = 'claude-op-owner';
// `claude-<uid>` on macOS/Linux, plain `claude` on Windows (`%TEMP%\claude\<project>\<session>\`):
// there is no numeric uid there (measured on a Windows workstation 2026-10-13, OS-trap form A).
// 2026-12-10: the harness also uses `claude-<uid>/s/<number>/scratchpad/` (measured on the macOS instance; two sessions
// were held on git calls in their own scratchpad worktrees, one per session) - both shapes are private.
// 2026-12-24: that shape has no uid on Windows either (`%TEMP%\claude\s\<number>\scratchpad\`, measured on the Windows
// instance: a commit in the session's own scratchpad worktree was held as soon as a second session ran).
const SCRATCHPAD_RE = /[\\/]claude(?:-\d+)?[\\/][^\\/]+[\\/][0-9a-f-]{36}[\\/]|[\\/]claude(?:-\d+)?[\\/]s[\\/]\d+[\\/]scratchpad[\\/]/;

function isCliCall(args) {
  // the program first, quoted when its path has a space - as parallel-sessions.sh reads it (held equal by test-parallel-sessions.sh)
  const first = (args || '').trim().replace(/^("[^"]*"|\S+)\s*/, '').split(/\s+/)[0];
  return /^(plugin|mcp|config|update|doctor|install|setup-token|migrate-installer|--ant-search-server|--version|-v|--help|-h)$/.test(first);
}

// Every other claude session on this machine, as {pid, cwd|null}.
function sessions() {
  const fx = process.env.SHARED_COPY_FIXTURE_SESSIONS;
  if (fx !== undefined) {
    return fx.split(';').filter((s) => s !== '').map((cwd, i) => ({ pid: 1000 + i, cwd: cwd === '-' ? null : cwd }));
  }
  const out = [];
  if (process.platform === 'win32') {
    const r = spawnSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command',
      "Get-CimInstance Win32_Process -Filter \"Name='claude.exe'\" | ForEach-Object { $_.ProcessId.ToString() + ' ' + $_.CommandLine }"],
      { encoding: 'utf8', timeout: 5000 });
    if (r.status !== 0) return null;
    for (const line of (r.stdout || '').split(/\r?\n/)) {
      const m = /^(\d+)\s+(.*)$/.exec(line.trim());
      if (!m || isCliCall(m[2])) continue;
      out.push({ pid: Number(m[1]), cwd: null });
    }
    return out;
  }
  if (!PS) return null;
  const ps = spawnSync(PS, ['-axo', 'pid=,comm=,args='], { encoding: 'utf8', timeout: 5000 });
  if (ps.status !== 0) return null;
  for (const line of (ps.stdout || '').split('\n')) {
    const m = /^\s*(\d+)\s+(\S+)\s+(.*)$/.exec(line);
    if (!m || !/(^|\/)claude$/.test(m[2]) || isCliCall(m[3])) continue;
    out.push({ pid: Number(m[1]), cwd: null });   // only the count is read: one lsof per session bought nothing (2027-01-01)
  }
  return out;
}

function gitDir(repo) {
  const r = spawnSync('git', ['-C', repo, 'rev-parse', '--git-dir'], { encoding: 'utf8', timeout: 5000 });
  if (r.status !== 0) return null;
  const d = (r.stdout || '').trim();
  return path.isAbsolute(d) ? d : path.join(repo, d);
}

// A run that reads this checkout marks it busy in its own git dir (scripts/busy-tree.sh: core-push-lint, core-merge-lint).
// Measured 2026-11-23 on the macOS instance: a branch switch in a core clone while a detached push lint ran there; the lint
// stamped the SHA, not the tree it read. The first form read the process list (#649) and never fired on Windows (no `ps`
// for node, four spellings of one path - Windows review 2026-11-24); the mark needs neither. A mark older than two hours
// is a run killed hard and counts no more.
const BUSY_MAX_MS = 2 * 60 * 60 * 1000;
function busyMarks(gd) {
  const dir = path.join(gd, 'agent-busy');
  let names = [];
  try { names = fs.readdirSync(dir); } catch (_) { return []; }  // CHECK-OK: no agent-busy folder means no busy marks - the normal state
  const out = [];
  for (const n of names) {
    const f = path.join(dir, n);
    try {
      if (Date.now() - fs.statSync(f).mtimeMs > BUSY_MAX_MS) continue;
      out.push({ file: f, what: fs.readFileSync(f, 'utf8').trim() || n });
    } catch (_) {}
  }
  return out;
}

function topLevel(repo) {
  const r = spawnSync('git', ['-C', repo, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', timeout: 5000 });
  return r.status === 0 ? (r.stdout || '').trim() : null;
}

// Command segments split only OUTSIDE quotes (shell-segments.cjs; a "(" inside a commit message
// cut the pathspec off, measured 2026-10-28).
const { segments } = require('./shell-segments.cjs');

// Split a shell line into the git invocations at command position: start of line or after
// ; & | ( — with an optional sudo/env/VAR= prefix. Returns [{repo, sub, args[]}].
function gitCalls(cmd, project, ps) {
  // The shared reader of the git target (`cd <dir> &&`, `env -C`, quoted `-C`, `~`, Git Bash drive form); the local
  // split below stays only for a line the shell parser cannot read to its end (a heredoc, an open quote).
  // `plain`: without redirects and their files, a `2>&1` is no path; a heredoc whose end word is quoted is the message, no
  // command (deep read of #1379: 27 of 800 real commits passed for the redirect alone)
  const read = require('./git-target.cjs').gitCalls;
  const { withoutQuotedHeredocs, runsNoText } = require('./published-text.cjs');
  const bare = ps ? cmd : withoutQuotedHeredocs(cmd);
  // only where nothing in the command runs the text: `bash <<'E'` does, and the split below reads its lines (review of #1381)
  const shared = read(cmd, project, ps) || (bare !== cmd && runsNoText(bare) ? read(bare, project, ps) : null);
  if (shared) return shared.map((c) => ({ repo: c.dir, sub: c.sub, args: c.plain }));
  const calls = [];
  for (const seg of segments(cmd)) {
    const m = /^\s*(?:(?:sudo|env)\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:\S*[\\/])?git\s+(.*)$/.exec(seg);
    if (!m) continue;
    const toks = tokens(m[1]);
    let repo = project;
    let i = 0;
    while (i < toks.length && toks[i].startsWith('-')) {
      if (toks[i] === '-C' && toks[i + 1]) { repo = path.resolve(project, fromShellPath(toks[i + 1])); i += 2; continue; }
      if (toks[i].startsWith('-C') && toks[i].length > 2) { repo = path.resolve(project, fromShellPath(toks[i].slice(2))); i += 1; continue; }
      if (toks[i] === '-c' && toks[i + 1]) { i += 2; continue; }
      i += 1;
    }
    if (i >= toks.length) continue;
    calls.push({ repo, sub: toks[i], args: toks.slice(i + 1) });
  }
  return calls;
}

function tokens(s) {
  const out = [];
  const re = /"((?:[^"\\]|\\.)*)"|'([^']*)'|(\S+)/g;
  let m;
  while ((m = re.exec(s))) out.push(m[1] !== undefined ? m[1] : m[2] !== undefined ? m[2] : m[3]);
  return out.map((t) => t.replace(/^#.*$/, '')).filter((t) => t !== '');
}

// Options of `git commit` that take a value, so the value is not mistaken for a pathspec.
const COMMIT_VALUE_OPTS = new Set(['-m', '-F', '--file', '--message', '--author', '--date', '-C', '-c',
  '--reuse-message', '--reedit-message', '--fixup', '--squash', '--cleanup', '--template', '-t', '--trailer']);

function commitHasPathspec(args) {
  // `--pathspec-from-file` limits the commit to the named paths as much as paths on the line do (2026-12-03,
  // macOS instance: a commit of a long path list passed as a file was held as "without a pathspec").
  if (hasOpt(args, '--pathspec-from-file')) return true;
  let i = 0;
  while (i < args.length) {
    const a = args[i];
    if (a === '--') return args.length > i + 1;
    if (a.startsWith('-')) {
      if (COMMIT_VALUE_OPTS.has(a) && !a.includes('=')) i += 2; else i += 1;
      continue;
    }
    return true;
  }
  return false;
}

/** `git commit -am x` is `-a -m x`: short options written together, taken apart up to the first one with a value (deep read
 *  of #1375: `-am` and `-qm` passed where `-a` and a commit without a path are refused). Behind `--` stand paths. */
function splitShort(args) {
  const out = []; let value = false, paths = false;
  for (const a of args) {
    if (value) { out.push('value'); value = false; continue; }   // the word behind -m, -F, ... is a text, never an option
    if (a === '--') paths = true;
    const m = paths ? null : /^-([aeinopqsvz]+)([mFCctuS][^]*)?$/.exec(a);
    const parts = m ? [...m[1]].map((c) => `-${c}`).concat(m[2] ? `-${m[2]}` : []) : [a];
    out.push(...parts); value = !paths && COMMIT_VALUE_OPTS.has(parts[parts.length - 1]);
  }
  return out;
}

function hasOpt(args, ...names) {
  return args.some((a) => names.includes(a) || names.some((n) => n.startsWith('--') && a.startsWith(n + '=')));
}

// What a git call does to a shared checkout. Returns null (fine), or {was, instead, starts}.
function judge(call) {
  const { sub } = call;
  const args = sub === 'commit' ? splitShort(call.args) : call.args;
  const pos = args.filter((a) => !a.startsWith('-'));
  switch (sub) {
    case 'commit':
      if (hasOpt(args, '--amend')) return { was: '`git commit --amend` rewrites HEAD — in a shared working copy HEAD may be the other session\'s commit (measured 2026-10-12: four files landed in a foreign commit)',
        instead: 'a new commit by path: `git commit <paths> -m "…"`; what is wrong in an old commit gets a follow-up commit' };
      if (hasOpt(args, '-a', '--all')) return { was: '`git commit -a` commits every modified file — including the other session\'s',
        instead: 'commit by path: `git commit <paths> -m "…"`' };
      if (args.some((a) => /^(?:\.\/?|\*|:\/?|:\([^)]*\)|:[!^].*|:\([^)]*exclude.*)$/.test(a))) return { was: '`git commit .` commits every modified file — including the other session\'s', instead: 'commit by path: `git commit <paths> -m "…"`' };
      // `-i`, `-p` and `--interactive` take the whole index along beside their path (reviews of #1375 and #1379, run with git)
      if (!commitHasPathspec(args) || hasOpt(args, '-i', '--include', '-p', '--patch', '--interactive')) return { was: '`git commit` without a pathspec takes the WHOLE index — the other session\'s staged files go out under your message (measured 2026-10-13)',
        instead: 'commit by path: `git commit <paths> -m "…"` — only those files, whatever else is staged' };
      return null;
    case 'add':
      // `-A`/`-u` with a pathspec stage only under those paths, as a plain `git add <dir>` does (2026-12-07, macOS
      // instance: 4 holds in a month were `add -A -- <named paths>`). Without one, or with a pathspec that names the
      // whole tree (`.`, `:/`, `*`, a magic pathspec), they stage the other session's edits too.
      if (pos.some((p) => p === '.' || p === '*' || p.startsWith(':'))
          || (hasOpt(args, '-A', '--all', '-u', '--update', '--no-ignore-removal') && !pos.length))
        return { was: '`git add -A/-u/.` stages the other session\'s edits too', instead: 'stage by path: `git add <paths>` (or `git add -A -- <paths>`)' };
      return null;
    case 'stash':
      // `stash list` and `stash show` only read (measured 2026-10-30: a brain-scan could not list the stashes and left
      // the check unmeasured); every other form moves work out of the shared tree.
      if (pos[0] === 'list' || pos[0] === 'show') return null;
      return { was: '`git stash` removes the other session\'s uncommitted work from the tree', instead: 'commit your own files by path instead of stashing; the tree is shared' };
    case 'reset':
      if (hasOpt(args, '--hard', '--merge', '--keep')) return { was: '`git reset --hard/--merge/--keep` discards the other session\'s uncommitted work',
        instead: '`git restore <paths>` for your own files; `git reset --soft <commit>` only for a commit that is yours' };
      return null;
    case 'checkout':
      if (pos.length && !args.includes('--') && !hasOpt(args, '-b', '-B')) {
        // `git checkout <branch>` moves HEAD for both; `git checkout -- <paths>` / `checkout <ref> -- <paths>` is file-level
        const ref = pos[0];
        const r = spawnSync('git', ['-C', call.repo, 'rev-parse', '--verify', '--quiet', ref + '^{commit}'], { encoding: 'utf8', timeout: 5000 });
        if (r.status === 0 && pos.length === 1) return { was: '`git checkout <branch>` moves HEAD for every session in this working copy', instead: 'a `git worktree add` under your scratchpad for branch work; the shared checkout stays on its branch' };
      }
      if (hasOpt(args, '-b', '-B')) return { was: 'a new branch in a shared working copy moves HEAD for the other session too', instead: '`git worktree add -b <branch> <scratchpad-dir> origin/main` — your own index and HEAD' };
      return null;
    case 'switch':
      return { was: '`git switch` moves HEAD for every session in this working copy', instead: '`git worktree add` under your scratchpad for branch work' };
    case 'rebase':
      if (hasOpt(args, '--continue', '--abort', '--skip', '--quit')) return null; // owner check below
      return { was: '`git rebase` rewrites commits that may be the other session\'s and leaves a state the other session walks into (measured 2026-10-11)', instead: '`git pull --ff-only`; if main diverged: commit your paths, then `git pull --rebase` with the marker, and finish it in the same turn', starts: true };
    case 'merge':
      if (hasOpt(args, '--continue', '--abort', '--quit')) return null;
      if (hasOpt(args, '--ff-only')) return null;
      return { was: '`git merge` can leave a conflict state the other session walks into', instead: '`git merge --ff-only`, or the merge with the marker, finished in the same turn', starts: true };
    case 'pull':
      if (hasOpt(args, '--ff-only')) return null;
      return { was: '`git pull` (merge or rebase) can leave a conflict state the other session walks into', instead: '`git pull --ff-only`; if that fails, commit your paths first, then pull with the marker and finish in the same turn', starts: true };
    case 'cherry-pick':
    case 'revert':
      if (hasOpt(args, '--continue', '--abort', '--skip', '--quit')) return null;
      return { was: `\`git ${sub}\` can leave a conflict state the other session walks into`, instead: 'run it with the marker and finish it in the same turn', starts: true };
    case 'push':
      if (hasOpt(args, '-f', '--force', '--force-with-lease', '--force-if-includes')) return { was: 'a force-push in a shared working copy throws away commits that may be the other session\'s', instead: '`git push` (fast-forward); a wrong commit gets a follow-up commit, never a rewrite' };
      return null;
    default:
      return null;
  }
}

const WRITES = new Set(['add', 'commit', 'rebase', 'merge', 'pull', 'cherry-pick', 'revert', 'reset', 'checkout', 'switch', 'stash', 'am', 'apply', 'rm', 'mv', 'restore']);

function openOperation(gd) {
  return OP_STATES.find((s) => fs.existsSync(path.join(gd, s))) || null;
}

// `git worktree add X && git -C X merge Y` in ONE command: when the hook runs, X does not exist, so there is no git dir to
// write the owner into, and the session's next call met its own merge as "no owner recorded". The start is written to
// this guard's log instead, with what it takes in. The line is written BEFORE the command runs, so it proves no start on
// its own (a later hook refuses the call, the folder is made again by a script - review of #1200): it counts only when the
// open operation takes in a commit the logged call names, opened within ten minutes. The LAST such line wins.
// ponytail: names are resolved at the lookup, so a branch that moved meanwhile holds; the same commit merged there by
// somebody else within the ten minutes passes. Exact needs a hook after the command.
function logLine(project, line) {
  try { fs.appendFileSync(path.join(project, '.claude-state', 'shared-working-copy-guard.log'), `${new Date().toISOString()} ${line}\n`); } catch (_) {}
}
const OPENS = { 'rebase-merge': ['rebase', 'pull'], 'rebase-apply': ['rebase', 'pull'], MERGE_HEAD: ['merge', 'pull'], CHERRY_PICK_HEAD: ['cherry-pick'], REVERT_HEAD: ['revert'] };
/** The words of a call that can name what it takes in: no option, no value of one (`merge -m foreign own` names only
 *  `own`), and of a rebase only its new base (`--onto`, else the first word). */
const VALUE_OPTION = {
  merge: /^(?:-[nqve]*[mFsX]|--(?:message|file|strategy|strategy-option|into-name|cleanup))$/,
  rebase: /^(?:-[iqvf]*[sXx]|--(?:strategy|strategy-option|exec|whitespace))$/,
  'cherry-pick': /^(?:-[enx]*[mX]|--(?:mainline|strategy|strategy-option|cleanup))$/,
};
VALUE_OPTION.pull = VALUE_OPTION.merge; VALUE_OPTION.revert = VALUE_OPTION['cherry-pick'];
function namingWords(sub, args) {
  const words = []; let onto = '';
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (sub === 'rebase' && a === '--onto') onto = args[++i] || '';
    else if (sub === 'rebase' && a.startsWith('--onto=')) onto = a.slice(7);
    else if (VALUE_OPTION[sub] && VALUE_OPTION[sub].test(a)) i++;
    else if (!a.startsWith('-')) words.push(a);
  }
  return sub !== 'rebase' ? words : onto ? [onto] : words.slice(0, 1);
}
/** Does the open operation take in what the logged call names? Merge heads, the picked commit, or a rebase's `onto`. */
function takesIn(top, opPath, call) {
  const op = path.basename(opPath);
  if (!OPENS[op].includes(call.sub)) return false;
  const open = fs.readFileSync(op.startsWith('rebase') ? path.join(opPath, 'onto') : opPath, 'utf8').split(/\s+/).filter(Boolean);
  // `pull <remote> <branch>` names the remote branch; a call that names nothing takes the upstream
  const words = call.sub !== 'pull' ? call.words : call.words.length > 1 ? [call.words.slice(0, 2).join('/')] : [];
  const named = (words.length ? words : ['@{upstream}']).flatMap((w) =>
    (spawnSync('git', ['-C', top, 'rev-list', '--no-walk', w, '--'], { encoding: 'utf8', timeout: 5000 }).stdout || '').split('\n'));
  return open.length > 0 && open.every((c) => named.includes(c));
}
function startedBy(project, top, opPath) {
  let lines = [];
  try { lines = fs.readFileSync(path.join(project, '.claude-state', 'shared-working-copy-guard.log'), 'utf8').split('\n'); } catch (_) { return ''; }  // CHECK-OK: no log = nobody recorded a start = the hold stands
  for (const l of lines.reverse()) {
    const m = /^(\d{4}-\S+Z) STARTS (\S+) (\{.+\})$/.exec(l);
    if (!m) continue;
    try {
      const call = JSON.parse(m[3]);
      if (Math.abs(fs.statSync(opPath).mtimeMs - Date.parse(m[1])) < 10 * 60 * 1000 && fs.existsSync(call.repo)
          && topLevel(call.repo) === top && takesIn(top, opPath, call)) return m[2];
    } catch (_) {}  // CHECK-OK: a broken line or an operation that ended meanwhile names nobody = the hold stands
  }
  return '';
}

function deny(reason, project, cmd) {
  logLine(project, `BLOCKED: ${cmd.slice(0, 200)}`);
  console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
  process.exit(0);
}

let input = '';
process.stdin.on('data', (d) => (input += d));
process.stdin.on('end', () => {
  let data;
  try { data = JSON.parse(input); } catch (_) { process.exit(0); }
  const cmd = (data.tool_input && data.tool_input.command) || '';
  if (!/\bgit\b/.test(cmd)) process.exit(0);
  const project = process.env.CLAUDE_PROJECT_DIR || data.cwd || '.';
  // A call without -C runs where the SHELL stands (the hook's cwd), not in the project dir: a session that cd-ed
  // into a clone in an earlier command runs a bare `git switch` there (Windows review of #692: such a call passed in
  // a marked checkout). The project dir stays the place of the log.
  const shellCwd = data.cwd || project;
  const sid = String(data.session_id || '');
  const marker = /MECHANISM-OK:/.test(cmd);
  let calls;
  try { calls = gitCalls(cmd, shellCwd, data.tool_name === 'PowerShell'); } catch (_) { process.exit(0); }  // CHECK-OK: an unparsable command line is no git call this guard can judge; the other permission layers still apply
  if (!calls.length) process.exit(0);

  // Sessions on this machine, this one included — counted once, only when a call needs it.
  // The hook cannot tell its own session apart by pid (it runs under a shell the session
  // spawned), so the count is the measure: two or more means the copy may be shared.
  let count = null;
  const sessionCount = () => {
    if (count === null) { const s = sessions(); count = s === null ? 0 : s.length; }
    return count;
  };

  // The hook runs before the command: an operation a call starts is not open yet for the calls after it in
  // the same command, so a later read must not clear the owner the earlier call wrote (measured 2026-10-26).
  const startedHere = new Set();
  for (const call of calls) {
    const top = topLevel(call.repo);
    if (!top) {
      if (sid && !fs.existsSync(call.repo) && (judge(call) || {}).starts) logLine(project, `STARTS ${sid} ${JSON.stringify({ repo: call.repo, sub: call.sub, words: namingWords(call.sub, call.args) })}`);
      continue;
    }
    const gd = gitDir(top);
    if (!gd) continue;
    const isPrivate = SCRATCHPAD_RE.test(top + path.sep);
    const verdict = judge(call);
    const op = openOperation(gd);
    // Asked only where the answer decides: a process list per git call, also in the session's own scratchpad and for a plain
    // `git status`, ran this guard into its 10 s limit three times on a loaded machine (2027-01-01, macOS instance).
    const second = ((verdict && !isPrivate) || (op && WRITES.has(call.sub))) && sessionCount() >= 2;
    let shared = !isPrivate && second;
    // Who works HERE, not only how many run (measured 2026-12-08: `git -C <brain>/core merge` refused while the only
    // peer worked in docs/ of the brain). A call that moves HEAD or starts an operation is held only when a live peer
    // has its session folder, a claim or a recent write in this checkout; this session's own claim on the checkout
    // makes it private unless a peer's folder or claim is there too. A whole-index commit or add keeps the count
    // rule: a peer's script can stage here without leaving a write record (incident 3 of the header).
    // ponytail: the registry knows no peer -> the count decides, as before.
    let presence = null;
    if (shared && verdict && sid && !['commit', 'add'].includes(call.sub)) {
      try { presence = require('./session-areas.cjs').presenceIn(top, sid, Date.now(), project); } catch (_) { presence = null; }
      if (presence && presence.livePeers > 0) {
        shared = presence.peers.length > 0 && !(presence.ownClaim && !presence.peers.some((p) => p.firm));
      } else presence = null;
    }
    const ownerPath = path.join(gd, OWNER_FILE);

    if (op && second && WRITES.has(call.sub)) {
      let owner = '';
      try { owner = fs.readFileSync(ownerPath, 'utf8').trim(); } catch (_) {}
      // An operation with NO owner recorded in a checkout private to a session was started there by that session, through
      // a script the hook never sees as a git call (merge-train.sh merging in its own scratch clone). Measured 2026-12-07 on
      // the macOS instance: 6 of 7 holds "in progress that THIS session did not start" were in the session's own scratch
      // clone, passed by marker. A recorded foreign owner still holds there; the old scratchpad shape names its session, so
      // a checkout in ANOTHER session's scratchpad of that shape keeps holding. The `s/<number>` shape names no session
      // (the number is not the session id): there an owner-less operation counts as the caller's in every session's
      // folder, and `isPrivate` itself compares no session for any shape (deep read of #1300, 2026-12-25, measured).
      const pathSession = (/[\\/]([0-9a-f-]{36})[\\/]/.exec(top + path.sep) || [])[1] || '';
      const ownPrivate = isPrivate && !owner && (!pathSession || !sid || pathSession === sid);
      if (!owner && sid && !ownPrivate && startedBy(project, top, path.join(gd, op)) === sid) {
        owner = sid;
        try { fs.writeFileSync(ownerPath, sid + '\n'); } catch (_) {}  // CHECK-OK: only saves the next lookup; unwritten = the log is read again
      }
      if (owner !== sid && !marker && !ownPrivate) {
        deny(`SHARED WORKING COPY (${top}): a ${op.replace(/_HEAD$/, '').toLowerCase()} is in progress that THIS session did not start` +
          (owner ? ` (owner session ${owner.slice(0, 8)}…)` : ' (no owner recorded — started outside a guarded session)') +
          `.\n\nLeave it: do not stage, commit, continue or abort it. Message the other session (SendMessage / ListAgents) or wait\n` +
          `until \`${op}\` is gone from the git dir. Your own files are safe in the tree; commit them by path once the\n` +
          `operation is finished. If the operation is yours after all: repeat with "# MECHANISM-OK: <why it is mine>".`, project, cmd);
      }
    }

    // Every call that rewrites the tree files (class sweep 2026-11-23, widened by the Windows review 2026-11-24): a
    // branch switch, stash, reset --hard/--merge/--keep, rebase, merge, pull (fast-forward included), cherry-pick,
    // revert, am, a file-level checkout or restore, clean -f. A new branch on the same commit (`-b`, `-c`) changes no file.
    // only on the SAME commit: a start point after the branch name moves the files (Windows review of #692, gap 2)
    // A `--create=<n>` / `--force-create=<n>` token carries the branch name itself, so it counts as one positional
    // (Windows review of #692, round two: `switch --create=n other` passed on the start point alone).
    const inlineName = call.args.some((a) => /^--(?:force-)?create=/.test(a)) ? 1 : 0;
    const newBranch = ((call.sub === 'checkout' && hasOpt(call.args, '-b', '-B')) || (call.sub === 'switch' && hasOpt(call.args, '-c', '-C', '--create', '--force-create')))
      && call.args.filter((a) => !a.startsWith('-')).length + inlineName <= 1;
    // A forced checkout or switch throws local changes away even on the same commit and without a positional.
    const discards = ['checkout', 'switch'].includes(call.sub) && hasOpt(call.args, '-f', '--force', '--discard-changes');
    const treeMoving = discards || !newBranch && (
      (verdict && /moves HEAD|removes|discards/i.test(verdict.was))
      || ['rebase', 'merge', 'pull', 'cherry-pick', 'revert', 'am'].includes(call.sub)
      || (call.sub === 'reset' && hasOpt(call.args, '--hard', '--merge', '--keep'))
      || (call.sub === 'checkout' && call.args.filter((a) => !a.startsWith('-')).length > 0)
      || (call.sub === 'restore' && (!hasOpt(call.args, '--staged', '-S') || hasOpt(call.args, '--worktree', '-W')))   // gap 1
      || (call.sub === 'clean' && call.args.some((a) => /^-[a-zA-Z]*f/.test(a) || a === '--force')));   // gap 4: -Xdf
    // `worktree remove` deletes ANOTHER checkout's files: its own git dir holds the mark, not the caller's.
    let busyGd = treeMoving ? gd : null;
    const wpos = call.args.filter((a) => !a.startsWith('-'));
    if (call.sub === 'worktree' && wpos[0] === 'remove' && wpos[1]) {
      // git resolves a relative target against the folder it runs in (`-C`, a `cd`, the shell's cwd), not the repo top
      // (Windows review of #692, 2026-11-28: `worktree remove --force ../wt` from a subfolder passed)
      const target = path.resolve(call.repo, fromShellPath(wpos[1]));
      busyGd = fs.existsSync(target) ? gitDir(target) : null;
    }
    if (busyGd && !marker) {
      const busy = busyMarks(busyGd);
      if (busy.length) {
        deny(`WORKTREE BUSY (${top}): a run that reads this checkout is still going: ${busy[0].what}` +
          (busy.length > 1 ? ` (+${busy.length - 1} more)` : '') +
          `\n\n  \`git ${call.sub}\` rewrites files under a run that is still reading the tree.\n\nThe form that passes:\n` +
          `  a \`git worktree add <scratchpad>/<name> <branch>\` for the other work, or wait until the run has ended\n\n` +
          `A run killed hard leaves its mark behind (${busy[0].file}): delete it, or repeat with "# MECHANISM-OK: <why>".`, project, cmd);
      }
    }
    // One session, but the copy holds uncommitted work that is not ours to move (measured 2026-11-03 on the macOS
    // instance: `git switch -c` in the operator's project checkout over their uncommitted settings and profiles —
    // core rule #12 puts branch work into a scratchpad worktree always, the guard only held with a second session).
    // Calls that move HEAD or clear the tree are held while `git status` shows any change.
    // When the presence check (not a single session) turned `shared` off, EVERY tree-moving call is held over changes:
    // a peer's script can leave work here without a record, and git merges a fast-forward over an unrelated dirty file
    // (content review of #863, Windows 2026-12-08: `merge other` with `M a.txt` exited 0 and moved HEAD).
    if (verdict && !shared && !isPrivate && !marker
        && (/moves HEAD|removes|throws away|discards/i.test(verdict.was) || (presence && treeMoving))) {
      const st = spawnSync('git', ['-C', top, 'status', '--porcelain'], { encoding: 'utf8' });
      const changes = st.status === 0 ? st.stdout.split('\n').filter(Boolean) : [];
      if (changes.length) {
        deny(`UNCOMMITTED WORK IN THIS CHECKOUT (${top}): ${changes.length} changed or new file(s), e.g. ${changes[0].trim()} —\n` +
          `work this session did not commit, most often the operator's.\n\n  ${verdict.was}\n\nThe form that passes:\n  ${verdict.instead}\n\n` +
          `If the changes are this session's own: commit them by path first, or repeat with "# MECHANISM-OK: <why>".`, project, cmd);
      }
    }
    if (verdict && shared && !marker) {
      const who = presence ? `\nWho works here: ${presence.peers.map((p) => `${p.name} (${p.why})`).join('; ')}.` : '';
      // git refuses a partial commit while a merge or a cherry-pick is open, so "commit by path" is no form that passes
      // there; `--continue` of an operation this session started does, without the marker (review of #1355)
      const open = { MERGE_HEAD: 'merge', CHERRY_PICK_HEAD: 'cherry-pick' }[op];
      const instead = call.sub === 'commit' && open
        ? `no by-path form exists during a ${open} (git refuses a partial commit, and an amend): \`git ${open} --continue\`,\n  after \`git status\` shows only your own changes staged`
        : verdict.instead;
      // a claim is named only where it lifts the refusal: `commit` and `add` keep the count rule, without a live peer in the
      // registry (`presence`) no claim is read at all, and a peer's session folder or claim in the checkout outweighs it
      const claim = !presence || presence.peers.some((p) => p.firm) ? ''
        : `A claim (\`node core/helpers/session-areas.cjs claim ${top}\`) makes the checkout this session's, unless a peer's\n` +
          `session folder or claim is in it.\n\n`;
      deny(`SHARED WORKING COPY (${top}): another claude session works on this machine, and this checkout is not private to\n` +
        `this session (one index, one HEAD for both).${who}\n\n  ${verdict.was}\n\nThe form that passes:\n  ${instead}\n\n` +
        claim +
        `If this really has to run as written: repeat with "# MECHANISM-OK: <justification>" — then finish what it starts in the\n` +
        `same turn, so the other session never meets a half-done state.`, project, cmd);
    }
    if (verdict && verdict.starts && sid) {
      // An operation that is allowed to start (marker, or no second session) belongs to this session.
      try { fs.writeFileSync(ownerPath, sid + '\n'); } catch (_) {}
      startedHere.add(gd);
    } else if (!op && !startedHere.has(gd)) {
      try { fs.unlinkSync(ownerPath); } catch (_) {}
    }
  }
  process.exit(0);
});

module.exports = { isCliCall }; // for test-parallel-sessions.sh
