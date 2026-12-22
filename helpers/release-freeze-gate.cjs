#!/usr/bin/env node
/**
 * PreToolUse Hook (Bash/PowerShell): while a release scope is open, new work on the release's repo starts only
 * inside the scope.
 *
 * WHY (operator 2026-11-06, translated: "the trains do not solve it ... you do not wait with pins and releases until
 * everything is together"; the operator agreed to this gate in the question tool the same day). Measured on the
 * macOS instance for beta 2.1.4: the train was closed and the Windows hand check requested while the same instance
 * still started and carried new core branches; each new branch moved the release again. A release scope
 * (scripts/release-scope.py, state `<brain>/.claude-state/release-scope.json`) names what the release holds;
 * while it is open, a command that starts NEW work on that repo -
 *   git worktree add ... -b|-B <branch>   git checkout -b|-B <branch>   git switch -c|-C|--create <branch>
 *   gh pr create [--head <branch>]        (no --head: the current branch of the working directory)
 * - for a branch the scope does not list is held. Ways out: `release-scope.py add <branch>` (it belongs to this
 * release) or `# SCOPE-OK: "<the operator's words>" <YYYY-MM-DD>` in the command (the operator's quoted word).
 *
 * The target repo is the origin URL's last path part of the directory the command works in (`git -C <dir>`, else the
 * hook's cwd) or the `--repo` of gh; it must equal the scope's `repo`. A scope whose tag `v<version>` already stands
 * in that directory counts as closed (the release shipped; closing it by hand was a forgotten step). No scope is the
 * NORMAL state: until a pin is due the train collects everything (operator 2026-11-12). Fails open: no scope, a
 * closed scope, a scope without the operator's word (`operator_word`, written by `open --operator-word`), an
 * unreadable state file, a command it cannot read to the end, or a target repo it cannot name.
 *
 * RELEASE PATH train/next (2026-12-09; markers and inventory #7 of docs/research/release-weg-probelauf_v1.md: the scope
 * was hand-extended three times for new branches that never touched the release). Once the scope records the cut -
 * `head` (the release commit's full sha) and `branch` (train/next), written by `release-scope.py cut` - new work
 * targets the collecting branch and cannot move the release: branch starts and `gh pr create` are no longer held. What
 * is held is a `git push` to that branch between cut and tag, unless what it pushes IS the cut (the release commit
 * itself), a delete of that branch, and a `gh pr merge` whose PR's base is that branch (an unreadable base holds).
 * Without `head` the scope behaves as before (the train/* flow).
 * Exit 2 = block. Input is read to its end.
 */
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { invocations } = require('./published-text.cjs');
const { gitStarts, value, nativeDir } = require('./branch-start.cjs');

const QUOTE_RE = /"[^"\n]{3,}"|„[^“”"\n]{3,}[“”"]|“[^”\n]{3,}”/;   // as mechanism-guard reads the operator's word
const DATE_RE = /\b20\d{2}-\d{2}-\d{2}\b/;

function git(dir, args) {
  try {
    return execFileSync('git', ['-C', dir, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).trim();
  } catch (e) { return ''; }
}

function repoName(s) {
  return String(s || '').replace(/\/+$/, '').split(/[/:]/).pop().replace(/\.git$/, '');
}

// Every new branch the command starts: [{ branch, dir, repo }] (dir: where it works; repo: gh --repo, if named).
// The git half is the one shared reader in branch-start.cjs (also read by pr-overlap-gate).
function starts(cmd, ps, cwd) {
  const gitOut = gitStarts(cmd, ps, cwd);
  const ghs = invocations(cmd, ps, 'gh', ['pr'], ['create']);
  if (gitOut === null || ghs === null) return null;
  const out = gitOut.map((s) => ({ ...s, repo: '' }));
  for (const w of ghs) {
    let head = '';
    let repo = '';
    for (let j = 3; j < w.length; j++) {
      head = value(w, j, ['--head', '-H']) || head;
      repo = value(w, j, ['--repo', '-R']) || repo;
    }
    head = head.replace(/^[^:]+:/, '') || git(cwd, ['rev-parse', '--abbrev-ref', 'HEAD']);
    if (head) out.push({ branch: head, dir: cwd, repo: repo ? repoName(repo) : '', full: /^[\w.-]+\/[\w.-]+$/.test(repo) ? repo : '' });
  }
  return out;
}

// Every `git push` of the command: [{ dir, dst, src }] - dst is the remote branch, src what is pushed (a ref, or HEAD).
// `git push` with no refspec pushes the current branch to its namesake (push.default simple/current).
function pushes(cmd, ps, cwd) {
  const gits = invocations(cmd, ps, 'git');
  if (gits === null) return null;
  const out = [];
  for (const w of gits) {
    let i = 1;
    let dir = cwd;
    while (i < w.length && w[i].startsWith('-')) {
      if (w[i] === '-C') { dir = path.resolve(dir, nativeDir(w[i + 1] || '')); i += 2; } else if (w[i] === '-c') i += 2; else i++;
    }
    if (w[i] !== 'push') continue;
    const del = w.slice(i + 1).some((a) => a === '--delete' || a === '-d');
    const args = w.slice(i + 1).filter((a) => !a.startsWith('-'));   // ponytail: option values (-o x) read as words
    const specs = args.slice(1);
    if (!specs.length) {
      const cur = git(dir, ['rev-parse', '--abbrev-ref', 'HEAD']);
      if (cur) out.push({ dir, dst: cur, src: 'HEAD' });
      continue;
    }
    for (const r of specs) {
      const [a, b] = r.replace(/^\+/, '').split(':');
      const strip = (x) => String(x || '').replace(/^refs\/heads\//, '');
      // a delete (`--delete`/`-d`, or the empty source of `:branch`) moves the branch whatever is local (N4, #914 review)
      out.push({ dir, dst: strip(b === undefined ? a : b), src: a || '', del: del || (b !== undefined && !a) });
    }
  }
  return out;
}

// Every `gh pr merge` of the command whose PR's base is `branch`: [{ branch, dir, repo, full }] (B2, #914 review: after
// the cut, a server-side merge into train/next moves the release as a push does). The base is read with one
// `gh pr view <n> --json baseRefName`; an unreadable base holds (the strict side). RELEASE_FREEZE_PR_BASE (JSON
// {"<n>": "<base>"}) stands in for gh in the fixture; a PR missing from it is unreadable.
function merges(cmd, ps, cwd, branch) {
  const ghs = invocations(cmd, ps, 'gh', ['pr'], ['merge']);
  if (ghs === null) return null;
  const out = [];
  for (const w of ghs) {
    let pr = '';
    let repo = '';
    for (let j = 3; j < w.length; j++) {
      const r = value(w, j, ['--repo', '-R']);
      if (r !== null) { repo = r; if (!w[j].includes('=')) j++; continue; }
      if (!pr && !w[j].startsWith('-')) pr = w[j];
    }
    // a PR given as a URL names its repo itself, never the hook's cwd (Windows review of #914, B2b)
    const u = /github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/.exec(pr);
    if (u) { if (!repo) repo = u[1]; pr = u[2]; }
    let base = null;
    try {
      if (process.env.RELEASE_FREEZE_PR_BASE) base = JSON.parse(process.env.RELEASE_FREEZE_PR_BASE)[pr] || null;
      else {
        base = execFileSync('gh', ['pr', 'view', ...(pr ? [pr] : []), ...(repo ? ['-R', repo] : []), '--json', 'baseRefName',
          '--jq', '.baseRefName'], { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 15000 }).trim() || null;
      }
    } catch (e) { base = null; }
    if (base !== null && base !== branch) continue;
    out.push({ branch: base || `${branch} (base of PR ${pr || 'of this branch'} unreadable)`, dir: cwd, pr,
      repo: repo ? repoName(repo) : '', full: /^[\w.-]+\/[\w.-]+$/.test(repo) ? repo : '' });
  }
  return out;
}

function gate(input) {
  if (!input || !['Bash', 'PowerShell'].includes(input.tool_name)) return 0;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  if (!/\b(git|gh)\b/.test(cmd)) return 0;
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const file = path.join(root, '.claude-state', 'release-scope.json');
  let scope = null;
  try { scope = JSON.parse(fs.readFileSync(file, 'utf8')); } catch (e) { return 0; }
  if (!scope || scope.status !== 'open') return 0;
  // No scope before a pin is due (operator 2026-11-12): a scope opens only with the operator's word naming the release
  // (release-scope.py open --operator-word). One without it was opened while the train was still collecting - it holds
  // nothing (measured 2026-11-12 on the macOS instance: scope 2.1.6, opened right after a train merge, closed the train).
  if (!String(scope.operator_word || '').trim()) return 0;
  const want = String(scope.repo || 'agent-brain');
  const listed = new Set([...(scope.items || []), ...Object.keys(scope.excluded || {})].map(String));
  // ROLLING TRAIN (operator 2026-12-11, translated: "it needs a way beside the train branch to make and review PRs
  // already"): a scope that lists train/next collects on that branch, so a new branch or PR elsewhere cannot move the
  // release even BEFORE the cut - it is read like the cut: only a push to train/next and a merge into it are held, and
  // the next train's PRs are built, opened and reviewed meanwhile. Measured the same day: release 2.1.14 waited ~40 min
  // on CI before its wagon, and every new core branch was held for that time. Before the cut no push is the release
  // commit (there is no head yet), so every push to train/next is held until `release-scope.py cut`.
  const rollingBranch = listed.has('train/next') ? 'train/next' : null;
  const cut = /^[0-9a-f]{40}$/.test(String(scope.head || '')) ? { head: scope.head, branch: String(scope.branch || 'train/next') }
    : rollingBranch ? { head: null, branch: rollingBranch } : null;
  const ps = input.tool_name === 'PowerShell';
  // After the cut only a push to the cut branch can move the release; a new branch or PR elsewhere cannot.
  const cwd = input.cwd || process.cwd();
  const found = cut ? [...(pushes(cmd, ps, cwd) || [])
    .filter((p) => p.dst === cut.branch && (p.del || !cut.head || git(p.dir, ['rev-parse', '--verify', '-q', `${p.src || 'HEAD'}^{commit}`]) !== cut.head))
    .map((p) => ({ branch: p.dst, dir: p.dir, repo: '' })), ...(merges(cmd, ps, cwd, cut.branch) || [])]
    : starts(cmd, ps, cwd);
  if (!found) return 0;
  // A scope whose version tag already stands is a release that has shipped: read it as closed (measured 2026-11-08 on
  // the macOS instance: scope 2.1.4 stayed `open` after tag v2.1.4 and held every new core branch for a day).
  const tagged = (dir) => !!scope.version && !!git(dir, ['rev-parse', '-q', '--verify', `refs/tags/v${scope.version}`]);
  // The tag counts where it stands: on the remote too. Measured 2026-12-05 on the macOS instance: tag v2.1.8 stood on
  // the core remote, the brain's core checkout had not fetched it, and the gate held a new PR (gh pr create runs in the
  // brain's directory) - the operator: "build our system so that no pointless extra sentences from me are needed"
  // (translated). Asked only when the local look would hold; a remote that cannot be read keeps the hold.
  const remoteTagged = (s) => {
    if (!scope.version) return false;
    const url = s.full ? `https://github.com/${s.full}.git` : git(s.dir, ['config', '--get', 'remote.origin.url']);
    return !!url && !!git(s.dir, ['ls-remote', '--tags', url, `refs/tags/v${scope.version}`]);
  };
  const held = found.filter((s) => {
    const repo = s.repo || repoName(git(s.dir, ['config', '--get', 'remote.origin.url']));
    // before the cut (no head yet) a merge of a PR the scope lists is this release's own fix and lands (#987 review:
    // #971 fixed a release-review finding on train/next before 2.1.13 was cut)
    if (cut && !cut.head && s.pr && listed.has(`${repo}#${s.pr}`)) return false;
    return repo === want && (cut || !listed.has(s.branch)) && !tagged(s.dir) && !remoteTagged(s);
  });
  if (!held.length) return 0;
  const marker = /#\s*SCOPE-OK:([^\n]*)/.exec(cmd);
  if (marker && QUOTE_RE.test(marker[1]) && DATE_RE.test(marker[1])) return 0;
  const names = held.map((s) => s.branch).join(', ');
  if (cut) {
    console.error(`BLOCKED (release-freeze-gate): release ${scope.version} ` +
      (cut.head ? `is cut on ${cut.branch} at ${cut.head.slice(0, 12)}` : `collects on ${cut.branch} and is not cut yet (release-scope.py cut records the release commit)`) +
      ' (.claude-state/release-scope.json), and this push, delete or merge would move it before the tag.\n' +
      `Merge it after the tag (release-scope.py close), or with the operator's word: # SCOPE-OK: "<the operator's words>" <YYYY-MM-DD>`);
    return 2;
  }
  console.error(`BLOCKED (release-freeze-gate): release scope ${scope.version} of ${want} is open ` +
    `(.claude-state/release-scope.json), and ${names} is not in it.\n` +
    'While a release is being collected, new work on its repo starts only inside its scope (operator 2026-11-06).\n' +
    (marker ? 'The SCOPE-OK marker carries no quotation of the operator with its date - a paraphrase is not the word.\n' : '') +
    'Two ways out:\n' +
    `  python3 core/scripts/release-scope.py add ${held[0].branch} (or \`python\`)   (it belongs to this release)\n` +
    '  # SCOPE-OK: "<the operator\'s words>" <YYYY-MM-DD>              (the operator said to start it now)');
  return 2;
}

if (require.main === module) {
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    let input = null;
    try { input = JSON.parse(data); } catch (e) { /* unparsable input: nothing to check */ }  // CHECK-OK: only the parse is caught, the harness sends JSON; a crash in the gate is not
    // gate() is not caught: its crash leaves with exit 1, and pretool-dispatcher.cjs names it and holds a call in this gate's subject
    const rc = input ? gate(input) : 0;
    process.exit(rc);
  });
  process.stdin.resume();
}

module.exports = { gate, starts, pushes, merges };
