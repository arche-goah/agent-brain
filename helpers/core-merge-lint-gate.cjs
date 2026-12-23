#!/usr/bin/env node
/**
 * PreToolUse hook (Bash): two calls on the CORE repo run only on a green local lint stamp.
 *
 * 1. MERGE — `gh pr merge <n> -R <core>` runs only when scripts/core-merge-lint.sh stamped green for exactly
 *    this PR head merged with today's main (<brain>/.claude-state/core-merge-lint/<head>-<main>.ok). The core
 *    ruleset does not demand "branch up to date"; this gate carries what that rule caught (2026-10-27: CI green
 *    against an old main, red against today's). Head and main are read live with `git ls-remote`, never from the
 *    API (measured 2026-10-28: `gh pr view` reported a head one update behind); the head is the PR's BRANCH, not
 *    refs/pull/N/head (measured 2026-10-31: the pull ref stood one push behind the branch).
 * 2. PUSH — `git -C <worktree> push …` to the core (by URL, or by a remote name resolved in that worktree —
 *    2026-11-01 a push by remote name from a fresh clone went out unlinted) runs only when scripts/core-push-lint.sh
 *    stamped the pushed commit (<sha>.ok or <sha>.fast.ok in .claude-state/core-push-lint/). The pushed commit is the
 *    source of the first refspec, else HEAD (2026-11-02: a clone standing on main pushed another branch on main's
 *    stamp). Measured class: pushed on fixtures alone, the CI lint went red minutes later — 2026-10-21 twice,
 *    2026-10-26 three times, 2026-10-30.
 *
 * Ported 2026-11-17 from an instance alpha (in use since 2026-10-28, 129 sessions). THE CORE REPO is data, never a
 * name in this file: CORE_LINT_REPO=<owner/name>, else the origin of the core checkout this helper lives in (in a
 * brain: its core/ submodule). No readable repo = inert. A merge whose PR heads cannot be read
 * is held (since 2026-12-21). A merge whose PR base is the release branch (RELEASE_BRANCH, content-review-gate.cjs)
 * needs no stamp, nor does one whose base is the branch of another open PR (it reaches no main; that PR is judged at its
 * own merge) - if that merge is the only call of the command. Seams for the fixture: CORE_MERGE_LINT_REFS (JSON ref -> sha), CORE_MERGE_LINT_BASE,
 * CORE_MERGE_LINT_OPEN (JSON, the open PRs as `gh pr list` gives them), CORE_MERGE_LINT_BEHIND, CORE_MERGE_LINT_STAMPS,
 * CORE_PUSH_LINT_STAMPS, CORE_PUSH_LINT_HEAD, CORE_PUSH_REMOTE_URL, CORE_LINT_CHECKOUT.
 * Fixture: scripts/test-core-merge-lint-gate.sh.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { gitCalls } = require('./git-target.cjs');
const { RELEASE_BRANCH } = require('./content-review-gate.cjs');

function git(args, timeout = 5000) {
  return execFileSync('git', args, { encoding: 'utf8', timeout, stdio: ['ignore', 'pipe', 'ignore'] });
}

/** owner/name of a GitHub URL, or null. */
function slug(url) {
  const m = /github\.com[:/]+([\w.-]+\/[\w.-]+?)(?:\.git)?\/?\s*$/.exec(String(url || '').trim());
  return m ? m[1] : null;
}

/** The core repo: data first, then the origin of the checkout this helper lives in. */
function coreRepo() {
  if (process.env.CORE_LINT_REPO) return process.env.CORE_LINT_REPO.replace(/^https:\/\/github\.com\//, '').replace(/\.git$/, '');
  const dir = process.env.CORE_LINT_CHECKOUT || path.join(__dirname, '..');
  try { return slug(git(['-C', dir, 'config', '--get', 'remote.origin.url'])); } catch (e) { return null; }
}

function projectDir(input) {
  return process.env.CLAUDE_PROJECT_DIR || (input && input.cwd) || process.cwd();
}

/** How the brain calls the core's scripts: core/scripts in a brain, scripts in a core checkout. */
function scriptsRel(root) {
  const rel = path.relative(root, path.join(__dirname, '..', 'scripts')).split(path.sep).join('/');
  return rel && !rel.startsWith('..') ? rel : 'core/scripts';
}

/** The PR numbers of every core merge the command runs; the reader is merge-targets.cjs, no pattern of its own. */
function targets(cmd, repo, ps, cwd) {
  return require('./merge-targets.cjs').targets(cmd, ps, cwd)
    .filter((t) => t.repo.toLowerCase() === repo.toLowerCase()).map((t) => t.nr);
}

/** The URL a push names: the URL itself, or the remote it names (first non-option argument, default origin). */
function pushUrl(dir, args) {
  const remote = (args.trim().split(/\s+/).filter((a) => a && !a.startsWith('-'))[0]) || 'origin';
  if (/:\/\/|@[\w.-]+:/.test(remote)) return remote;
  if (process.env.CORE_PUSH_REMOTE_URL !== undefined) return process.env.CORE_PUSH_REMOTE_URL;
  try { return git(['-C', dir, 'remote', 'get-url', '--push', remote]); } catch (e) { return ''; }
}

// Fallback reader for a command the shell-word reader cannot read (a heredoc): an absolute `git -C <dir> push` only.
const PUSH_RX = /(?:^|[\n;&|(]\s*)git\s+-C\s+("[^"]+"|'[^']+'|\S+)\s+push\b([^\n;&|]*)/;

/** { dir, args } of a core push, null for no core push, or { unresolved } for a worktree the same command creates.
 *  Where the push runs comes from the one shared reader (git-target.cjs): `cd`/`pushd`, PowerShell Set-Location and
 *  kin, every `-C` relative to the last, the Git Bash drive and MSYS forms made native (2026-11-28: `cd <scratch> &&
 *  git clone … ab-mine && … git -C ab-mine push origin <branch>` - the gate read `ab-mine` against the hook's cwd, found
 *  no remote and let three unlinted commits with a personal author through). A worktree that does not exist is held
 *  only when an earlier call of the same command creates it (clone, worktree add); any other unreadable path passes as
 *  before, so a spelling the reader does not know is no hold on pushes to every repo (Windows train review
 *  2026-11-29: `cd /tmp/...` in Git Bash and PowerShell Set-Location were held). */
function pushTarget(cmd, repo, root, ps) {
  const calls = gitCalls(cmd, root || process.cwd(), ps);
  if (!calls) {
    const m = PUSH_RX.exec(cmd);
    if (!m) return null;
    const dir = m[1].replace(/^["']|["']$/g, '');
    return slug(pushUrl(dir, m[2])) === repo ? { dir, args: m[2] } : null;
  }
  for (let i = 0; i < calls.length; i++) {
    if (calls[i].sub !== 'push') continue;
    const { dir } = calls[i];
    const args = calls[i].args.join(' ');
    const url = pushUrl(dir, args);
    if (!url && !fs.existsSync(dir)) {
      const made = calls.slice(0, i).some((c) => c.sub === 'clone' || (c.sub === 'worktree' && c.args[0] === 'add'));
      if (made) return { unresolved: dir };
      continue;
    }
    if (slug(url) === repo) return { dir, args };
  }
  return null;
}

/** The commit a push sends: the source of its first refspec, else HEAD. */
function headOf(dir, args) {
  if (process.env.CORE_PUSH_LINT_HEAD) return process.env.CORE_PUSH_LINT_HEAD;
  const words = String(args || '').trim().split(/\s+/).filter((w) => w && !w.startsWith('-'));
  const src = words.length >= 2 ? words[1].replace(/^\+/, '').split(':')[0] : '';
  const rev = src && src !== 'HEAD' ? `${src}^{commit}` : 'HEAD';
  return git(['-C', dir, 'rev-parse', '--verify', '-q', rev]).trim();
}

/**
 * FAST MODE (operator 2026-12-10, question tool: "Ja, sofort so (Recommended)"; analysis
 * docs/research/zug-kritischer-pfad_v1_2026-12-10.md in the macOS brain): a branch built on the release branch is a
 * train member. Its PR CI judges it before it can be merged, and the full run at the train head judges the train, so a
 * red member branch reaches nobody - while the local stamp ran one at a time per machine (measured 3-10 min per member,
 * 16 members = 1-2.5 h in a row, the critical path of release 2.1.13). A push to main or to the release branch itself
 * keeps the stamp.
 */
function releaseMember(dir, head, args) {
  const dst = pushedTo(dir, args);
  if (!dst || dst === 'HEAD' || dst === 'main' || dst === RELEASE_BRANCH) return false;
  // Built on the release branch = it carries at least one release-branch commit that main does not have. Not "the
  // current tip is an ancestor": the tip moves with every member merge, and a branch cut a few merges back is still a
  // member (2026-12-10, release 2.1.13: the tip test held such a push for a stamp).
  try {
    const base = git(['-C', dir, 'merge-base', head, `origin/${RELEASE_BRANCH}`]).trim();
    return Boolean(base) && Number(git(['-C', dir, 'rev-list', '--count', `origin/main..${base}`]).trim()) > 0;
  } catch (e) { return false; }  // CHECK-OK: not built on the release branch (or no such ref) = the stamp is owed
}

/** The branch a push writes to: the right side of its refspec, else the branch the checkout is on ('' when unreadable). */
function pushedTo(dir, args) {
  const words = String(args || '').trim().split(/\s+/).filter((w) => w && !w.startsWith('-'));
  let dst = words.length >= 2 ? words[1].replace(/^\+/, '').split(':').pop() : '';
  if (!dst || dst === 'HEAD') { try { dst = git(['-C', dir, 'rev-parse', '--abbrev-ref', 'HEAD']).trim(); } catch (e) { return ''; } }  // CHECK-OK: unreadable branch = no exemption (strict side)
  return dst.replace(/^refs\/heads\//, '');
}

function judgePush(cmd, repo, root, ps) {
  const t = pushTarget(cmd, repo, root, ps);
  if (!t) return null;
  if (t.unresolved) {
    return `CORE-PUSH-LINT: the push names a worktree the same command creates (${t.unresolved}), so its remote and ` +
      'commit cannot be read. Create the clone in one call, run core-push-lint.sh --fast on it, then push in its own call.';
  }
  const { dir } = t;
  let head;
  try { head = headOf(dir, t.args); } catch (e) { return null; }
  const stamps = process.env.CORE_PUSH_LINT_STAMPS || path.join(root, '.claude-state', 'core-push-lint');
  if (fs.existsSync(path.join(stamps, `${head}.ok`)) || fs.existsSync(path.join(stamps, `${head}.fast.ok`))) return null;
  if (releaseMember(dir, head, t.args)) {
    // A member owes no stamp (operator 2026-12-10), but a MEASURED red is not overlooked: core-push-lint.sh leaves
    // <sha>.red for a head it found red with FAIL lines (never for a run that could not check), and that head does not
    // go out until a green run stamps it (2026-12-12, macOS
    // instance: the verdict was read in the same call as the push, `core-push-lint: RED fe9a1e3` went out unseen).
    if (fs.existsSync(path.join(stamps, `${head}.red`))) {
      return `CORE-PUSH-LINT: core-push-lint.sh found ${head.slice(0, 7)} RED (${path.join(stamps, `${head}.red`)}). A member ` +
        'owes no stamp, but a measured red is not pushed: fix it, commit, run the lint again, read its line, then push.';
    }
    console.error(`core-push-lint-gate: ${head.slice(0, 7)} is built on ${RELEASE_BRANCH} - a member; its PR CI is its check`);
    return null;
  }
  // the lint sees the checkout, not the push: from a branch of another name it takes the head for a member and stamps nothing
  // (release 2.2.0, 2026-12-23: the release commit on train/release-2.2.0), so the target is named to it
  const dst = pushedTo(dir, t.args);
  const to = dst === 'main' || dst === RELEASE_BRANCH ? `--to ${dst} ` : '';
  return `CORE-PUSH-LINT: the core branch in ${dir} has no green ci-lint-local stamp for ${head.slice(0, 7)}. ` +
    `Run \`bash ${scriptsRel(root)}/core-push-lint.sh --fast ${to}${dir}\` detached (seconds; the full run belongs to a merge ` +
    'train head only), read its GREEN line, then push. Pushed on fixtures alone, the CI lint went red minutes later ' +
    '(2026-10-21, 2026-10-26 three times, 2026-10-30).';
}

/** { ref, base } of a PR: refs/heads/<branch> of a same-repo PR (or a ref that resolves to nothing) and its base
 * branch ('' when unreadable - the stamp is then still demanded). Seam: CORE_MERGE_LINT_BASE. */
function prRefs(pr, repo) {
  if (process.env.CORE_MERGE_LINT_REFS) return { ref: `branch-of-${pr}`, base: process.env.CORE_MERGE_LINT_BASE || 'main' };
  try {
    const j = JSON.parse(execFileSync('gh', ['pr', 'view', pr, '-R', repo, '--json', 'headRefName,isCrossRepository,baseRefName'],
      { encoding: 'utf8', timeout: 15000 }));
    return { ref: !j.isCrossRepository && j.headRefName ? `refs/heads/${j.headRefName}` : 'refs/heads/-none-', base: j.baseRefName || '' };
  } catch (e) { return { ref: 'refs/heads/-none-', base: '' }; }
}

/** Is this base the branch of another open PR of the repo? A fork's branch of the same name is not it, and neither is
 * main, whatever PR it heads. Unreadable = false (strict side). Seam: CORE_MERGE_LINT_OPEN. */
function stackedOn(base, repo) {
  if (!base || base === 'main') return false;
  try {
    const raw = process.env.CORE_MERGE_LINT_REFS ? process.env.CORE_MERGE_LINT_OPEN || '[]'
      : execFileSync('gh', ['pr', 'list', '-R', repo, '--state', 'open', '--limit', '100', '--head', base, '--json', 'headRefName,isCrossRepository'],
        { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] });
    return JSON.parse(raw).some((p) => p.headRefName === base && p.isCrossRepository === false);
  } catch (e) { return false; } // CHECK-OK: unread keeps the stamp demand (strict side)
}

/** Is the merge the only call of the command? The base of a stacked PR is read before the command runs, and anything else in
 * it could bring the PR to main unseen: the lower PR merged first, `gh pr edit --base main` before or behind it with a second
 * merge (reads of #1279). Behind it only a comment or an `echo` of the exit code. A substitution or a variable is a call or a
 * value nobody reads here, `--auto` merges at a time nobody knows. */
function onlyCall(cmd, ps) {
  const [merge, after, ...more] = require('./published-text.cjs').shellSegments(cmd, ps) || [];
  return Boolean(merge) && !more.length && merge.slice(0, 3).join(' ') === 'gh pr merge'
    && !merge.some((w) => /[$`]|^--auto(?:=|$)/.test(w))
    && (!after || (after[0] === 'echo' && !after.some((w) => /[$`]/.test(w.replace(/\$(?:\?|LASTEXITCODE\b)/g, '')))));
}

/** Does the command itself point THIS PR at another base than the release branch? Then the base read here is not the one it
 * merges into: `gh pr edit 7 --base main && gh pr merge 7`. A change of another PR or another repo, both written out, is
 * none; one whose number or repo is not (a variable, a branch name, no -R) may be this one. A command that cannot be taken
 * apart counts as one that does when the words are in it. */
function movesBase(cmd, ps, pr, repo) {
  const { invocations } = require('./published-text.cjs');
  const edits = invocations(cmd, ps, 'gh', ['pr'], null); const api = invocations(cmd, ps, 'gh', ['api'], null);
  if (!edits || !api) return /\bpr\s+(?:(?:-R|--repo)[=\s]*\S+\s+)?edit\b[\s\S]*(?:--base|\s-B)|\bapi\b[\s\S]*\bbase(?:RefName)?\s*[=:]/.test(cmd);
  const away = (b) => b !== RELEASE_BRANCH;
  const other = (nr, of) => Boolean((nr && nr !== String(pr)) || (of && of.toLowerCase() !== repo.toLowerCase()));
  for (const w of edits) {
    const at = w.findIndex((x, i) => i > 1 && !/^-/.test(x) && !/^(?:-R|--repo)$/.test(w[i - 1]));   // `gh pr -R o/r edit 7`
    if (w[at] !== 'edit') continue;
    const value = (long, short) => w.flatMap((x, i) => (x === long || x === short ? [w[i + 1] || ''] : x.startsWith(`${long}=`) ? [x.slice(long.length + 1)]
      : x.startsWith(short) && x.length > 2 ? [x.slice(2).replace(/^=/, '')] : []));
    if (!value('--base', '-B').some(away)) continue;
    // its PR: the one number or URL that is no value of a flag, and only while no word is a variable
    const said = w.slice(at + 1).filter((x, i) => !/^-/.test(w[at + i])).map((x) => /^(?:https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/|#)?(\d+)$/.exec(x)).filter(Boolean);
    const one = said.length === 1 && !w.some((x) => /[$`]/.test(x)) ? said[0] : null;
    const of = one && (one[1] || (/^(?:[\w.-]+\/)?([\w.-]+\/[\w.-]+)$/.exec(value('--repo', '-R').pop() || '') || [])[1]);
    if (!other(one && one[2], of)) return true;
  }
  for (const w of api) {
    const path = w.slice(2).map((x) => /^\/?repos\/([\w.-]+\/[\w.-]+)\/pulls\/(\d+)$/.exec(x)).find(Boolean);
    // exactly `repos/o/r/pulls` lists or creates PRs; the text of --jq, and a graphql query written out that is no mutation,
    // read `baseRefName`. Every other form may move this PR (two reviews of #1287)
    if (w.slice(2).some((x) => /^\/?repos\/[\w.-]+\/[\w.-]+\/pulls$/.test(x))) continue;
    const reads = (x, i) => /^(?:--jq|-q)$/.test(w[i - 1] || '') || /^--jq=/.test(x) || (/^query=/.test(x) && !/\bmutation\b|[$`]|^query=@/.test(x));
    const to = w.flatMap((x, i) => { const m = /^(?:-[fF]=?|--(?:raw-)?field=)?base=(.*)$/.exec(x) || (!reads(x, i) && /\bbaseRefName\s*[=:]\s*["']?([\w.\/-]*)/.exec(x)); return m ? [m[1]] : []; });
    if (to.some(away) && !(path && other(path[2], path[1]))) return true;
  }
  return false;
}

function lsRemote(ref, repo) {
  if (process.env.CORE_MERGE_LINT_REFS) return JSON.parse(process.env.CORE_MERGE_LINT_REFS)[ref] || null;
  const out = git(['ls-remote', `https://github.com/${repo}`, ref], 15000);
  return (out.split(/\s/)[0] || '').trim() || null;
}

/** Is main an ancestor of head (GitHub compare: head is 0 commits behind main)? Unreadable = false (strict side). */
function mainInHead(repo, main, head) {
  if (process.env.CORE_MERGE_LINT_BEHIND !== undefined) return process.env.CORE_MERGE_LINT_BEHIND === '0';
  try {
    return execFileSync('gh', ['api', `repos/${repo}/compare/${main}...${head}`, '--jq', '.behind_by'],
      { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] }).trim() === '0';
  } catch (e) { return false; } // CHECK-OK: unread keeps the stamp demand (strict side)
}

function judge(input) {
  // PowerShell too (Windows review 2026-11-17): the hook group is registered for both, but a Bash-only check here let a
  // merge or a push through the PowerShell tool on Windows pass unseen.
  if (!input || (input.tool_name !== 'Bash' && input.tool_name !== 'PowerShell')) return null;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  if (!/\bgh\b[\s\S]*\bmerge\b|\bgit\b[^\n]*\bpush\b/i.test(cmd)) return null;
  const repo = coreRepo();
  if (!repo) return null;
  const root = projectDir(input);
  const push = judgePush(cmd, repo, root, input.tool_name === 'PowerShell');
  if (push) return push;
  const prs = targets(cmd, repo, input.tool_name === 'PowerShell', input.cwd);
  const alone = prs.length === 1 && onlyCall(cmd, input.tool_name === 'PowerShell');
  for (const pr of prs) {
    const held = judgeMerge(pr, repo, root, alone, () => movesBase(cmd, input.tool_name === 'PowerShell', pr, repo));
    if (held) return held;
  }
  return null;
}

function judgeMerge(pr, repo, root, alone, moves) {
  const info = prRefs(pr, repo);
  // ONE REVIEW ROUND (operator 2026-12-10): a PR into the release branch merges on its PR CI - the merged tree is the
  // head that CI judged; the release branch's push run and the full 3-OS run at the cut follow. Merges into main keep it.
  if (info.base === RELEASE_BRANCH) {
    return moves() ? `CORE-MERGE-LINT: core PR #${pr} goes into ${RELEASE_BRANCH}, but this command points it, or a PR it does not write out, at another base. ` +
      'Run the change of the base and the merge as two commands, so the merge is judged by the base it has then.' : null;
  }
  // Onto another open PR's branch: nothing reaches main here, and a stamp for main would judge a state this merge does
  // not create (2026-12-23: #1052 onto #1111, 8 lines, held).
  if (stackedOn(info.base, repo)) {
    if (alone) return null;
    return `CORE-MERGE-LINT: core PR #${pr} goes onto the branch ${info.base} of another open PR and needs no lint stamp, but only as a command ` +
      'of its own: run `gh pr merge ' + pr + ' ...` alone, without --auto and without a \`$\` or a backtick anywhere in it, a text included.';
  }
  let head = null, main = null;
  try { head = lsRemote(info.ref, repo) || lsRemote(`refs/pull/${pr}/head`, repo); main = lsRemote('refs/heads/main', repo); } catch (e) { /* held below */ } // CHECK-OK: null heads are refused in the next line
  if (!head || !main) {
    return `CORE-MERGE-LINT: the heads of core PR #${pr} and main could not be read from GitHub, so no lint stamp can be ` +
      'matched. Run the same merge again once `git ls-remote` answers.';
  }
  const stamps = process.env.CORE_MERGE_LINT_STAMPS || path.join(root, '.claude-state', 'core-merge-lint');
  if (fs.existsSync(path.join(stamps, `${head}-${main}.ok`))) return null;
  // main already in the head: the merged tree IS the head's and the CI at the head judged it; core-merge-lint.sh
  // stamps green without a run in this case, so demanding the run only costs a round (measured 2026-12-09, pin #909).
  if (mainInHead(repo, main, head)) return null;
  return `CORE-MERGE-LINT: core PR #${pr} has no green lint stamp for head ${head.slice(0, 7)} merged with main ${main.slice(0, 7)}. ` +
    `Run \`bash ${scriptsRel(root)}/core-merge-lint.sh ${pr}\` detached, read its GREEN line, then merge. ` +
    'The ruleset does not demand an up-to-date branch; this lint on the merged state carries what that rule caught.';
}

module.exports = { judge, targets, pushTarget, coreRepo, slug, releaseMember };

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input = null;
    try { input = JSON.parse(raw); } catch (e) { /* unparsable input: nothing to check */ } // CHECK-OK: only the parse is caught; a crash in judge() ends the hook, and onFailure block holds the call
    const reason = judge(input);
    if (reason) {
      process.stdout.write(JSON.stringify({ hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
    }
    process.exit(0);
  });
}
