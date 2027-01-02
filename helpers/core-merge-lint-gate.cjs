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
 *    source of each refspec, else HEAD (2026-11-02: a clone standing on main pushed another branch on main's
 *    stamp); every push of the command and every refspec of it is asked. Measured class: pushed on fixtures alone, the CI lint went red minutes later — 2026-10-21 twice,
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

/** The words of a push: its remote and refspecs without options and what these take as a value (redirects are gone before, `plain`); `all`, `force`,
 *  `tags` and `gone` (a deletion) as flags. `-o ci.skip origin x` was read as a push to the remote
 *  `ci.skip`, so no core push at all (Windows review of #1286); `-ofoo` has its value joined (read of #1291). */
const TAKES_VALUE = /^(?:-[^-o]*o|--(?:pu[a-z-]*|rece[a-z-]*|recu[a-z-]*|e[a-z]*))$/;   // a long option may be cut short
function pushWords(args) {
  const list = Array.isArray(args) ? args.map(String) : String(args || '').trim().split(/\s+/).filter(Boolean);
  const out = { words: [], repo: '', all: false, force: false, tags: false, gone: false };
  for (let i = 0; i < list.length; i++) {
    const w = list[i];
    if (/^--rep(?:o)?$/.test(w)) out.repo = list[++i] || '';
    else if (/^--rep(?:o)?=/.test(w)) out.repo = w.replace(/^[^=]*=/, '');
    else if (TAKES_VALUE.test(w)) i++;
    else if (/^--(?:al\w*|b\w*|m\w*)$/.test(w)) { out.all = true; if (/^--m/.test(w)) out.force = true; }
    else if (/^(?:--force.*|-[^-o]*f[^o]*)$/.test(w)) out.force = true;
    else if (/^--ta\w*$/.test(w)) out.tags = true;
    else if (/^(?:--de\w*|-[^-o]*d[^o]*)$/.test(w)) out.gone = true;
    else if (w && !w.startsWith('-')) out.words.push(w);
  }
  return out;
}

const config = (dir, key) => { try { return git(['-C', dir, 'config', '--get-all', key]).trim().split('\n').filter(Boolean); } catch (e) { return []; } };   // CHECK-OK: an unset key is no setting
const branchOf = (dir) => { try { return git(['-C', dir, 'rev-parse', '--abbrev-ref', 'HEAD']).trim(); } catch (e) { return ''; } };   // CHECK-OK: unreadable branch = no exemption (strict side)

/** The remotes a push may go to: the one it names, else `origin` and what this clone sets for a push without one. */
function remotesOf(dir, args) {
  const { words, repo } = pushWords(args);
  if (words[0] || repo) return [words[0] || repo];
  const b = branchOf(dir);
  return [...new Set(['origin', ...config(dir, `branch.${b}.pushRemote`), ...config(dir, 'remote.pushDefault'), ...config(dir, `branch.${b}.remote`)])].filter((x) => x !== '.');
}

/** The URLs a push names: the URL itself, or every push URL of the remote. */
function pushUrls(dir, args) {
  return remotesOf(dir, args).flatMap((remote) => {
    if (/:\/\/|@[\w.-]+:/.test(remote)) return [remote];
    if (process.env.CORE_PUSH_REMOTE_URL !== undefined) return [process.env.CORE_PUSH_REMOTE_URL];
    try { return git(['-C', dir, 'remote', 'get-url', '--push', '--all', remote]).trim().split('\n'); } catch (e) { return []; }   // CHECK-OK: no such remote = no core push, as before
  }).filter(Boolean);
}

// Fallback reader for a command the shell-word reader cannot read (a heredoc): an absolute `git -C <dir> push` only.
const PUSH_RX = /(?:^|[\n;&|(][^\S\n]*)git\s+-C\s+("[^"]+"|'[^']+'|\S+)\s+push\b/g;

/** The words of the push whose text begins here, in every reading a shell has. The pattern above finds only the START: where it
 *  also decided the end, a quote or a sign it misread cut the push short or took the next one along (own reads of #1291).
 *  Text the shell reader cannot follow (an open quote, a heredoc in `$(...)`) is read to the first sign, as it stands and
 *  without redirects. PowerShell's reading, where a sign inside a word is a letter (`-ox<<`), counts beside the first. */
function textReadings(text, ps) {
  const { shellSegments, redirectReadings } = require('./published-text.cjs');
  const segs = shellSegments('push' + text, false, true);   // with its verb, or a bare push would take the next line for its words
  const own = ps && shellSegments('push' + text, true, true);
  const read = [segs, own].filter(Boolean).flatMap((s) => redirectReadings(s[0]).map((words) => words.slice(1)));
  if (segs) return read;
  const line = /^[^\n;&|]*/.exec(text)[0];
  return [...read, line, line.replace(/(?:(?<!\S)\d+)?[<>]+[&|-]?\s*\S*/g, ' ')];
}

/** Does no program of this Bash command, nor of a substitution in it, run a text it is handed? Then a heredoc with a quoted end
 *  word is only written or sent. Any other program (`bash`, `ssh`, a script just written) may run it, and its body stays judged. */
const RUNS_NO_TEXT = /^(?:cat|tee|cd|echo|printf|git|gh|ls|mkdir|rm|head|tail|wc|grep|sleep|true)$/;
// git and gh start a program too, and a text written to a shell start file runs later (Windows review of #1333, 11 forms)
const RUNS_IT_AFTER_ALL = new RegExp(['\\balias\\.', 'hooks[\\\\/]', '\\.husky[\\\\/]', '\\bgh(?:\\.exe)?\\s+(?:codespace|cs|alias)\\b', '\\bforeach\\b', '\\bbisect\\s+run\\b',
  '(?:^|\\s)(?:-x|--exec|--extcmd)', '\\b(?:core|sequence|credential|diff|filter)\\.\\S*(?:editor|pager|sshcommand|hookspath|helper|external|command|clean|smudge)\\b',
  '\\b(?:GIT_\\w*)?(?:EDITOR|PAGER|SSH|SSH_COMMAND|ASKPASS|EXTERNAL_DIFF|VISUAL)=',
  '\\.(?:bash_profile|bash_login|bash_logout|bashrc|profile|zshrc|zprofile|zshenv|zlogin)\\b'].join('|'), 'i');
function runsNoText(cmd) {
  const { shellSegments, substitutionSpans } = require('./published-text.cjs');
  const segs = RUNS_IT_AFTER_ALL.test(cmd) ? null : shellSegments(cmd);
  return Boolean(segs) && segs.every((s) => RUNS_NO_TEXT.test(s.find((w) => !/^\w+=/.test(w)) || 'cd'))
    && substitutionSpans(cmd).every(([a, b]) => runsNoText(cmd.slice(a, b)));
}

/** Every core push of a command: [{ dir, args, mode }], or { unresolved } for a worktree the same command creates.
 *  Where the push runs comes from the one shared reader (git-target.cjs): `cd`/`pushd`, PowerShell Set-Location and
 *  kin, every `-C` relative to the last, the Git Bash drive and MSYS forms made native (2026-11-28: `cd <scratch> &&
 *  git clone … ab-mine && … git -C ab-mine push origin <branch>` - the gate read `ab-mine` against the hook's cwd, found
 *  no remote and let three unlinted commits with a personal author through). A worktree that does not exist is held
 *  only when an earlier call of the same command creates it (clone, worktree add); any other unreadable path passes as
 *  before, so a spelling the reader does not know is no hold on pushes to every repo (Windows train review
 *  2026-11-29: `cd /tmp/...` in Git Bash and PowerShell Set-Location were held). */
function pushTargets(cmd, repo, root, ps, depth = 0) {
  let calls = gitCalls(cmd, root || process.cwd(), ps);
  const core = (dir, args) => pushUrls(dir, args).some((u) => slug(u) === repo);
  const out = [];
  if (!calls) {
    const bare = ps ? cmd : require('./published-text.cjs').withoutQuotedHeredocs(cmd);
    const text = runsNoText(bare) ? bare : cmd;
    out.push(...[...text.matchAll(PUSH_RX)].flatMap((m) => textReadings(text.slice(m.index + m[0].length), ps).map((args) => ({ dir: m[1].replace(/^["']|["']$/g, ''), args })))
      .filter((t) => core(t.dir, t.args)));
    // beside it, never instead: the pattern sees a push in `$(...)`, this one a push behind `cd` (deep read of #1291)
    calls = (ps && gitCalls(cmd, root || process.cwd(), ps, true)) || [];
  }
  for (let i = 0; i < calls.length; i++) {
    if (calls[i].sub !== 'push') continue;
    const { plain: args, readings, words, known } = calls[i];
    let { dir } = calls[i];
    if (!fs.existsSync(dir) && !pushUrls(dir, args).length) {
      const made = calls.slice(0, i).some((c) => c.sub === 'clone' || (c.sub === 'worktree' && c.args[0] === 'add'));
      if (made) out.push({ unresolved: dir });
      if (made || !known) continue;
    }
    // a folder from a substitution (`cd "$(git rev-parse --show-toplevel)"`) is judged where the reader last knew it (review of #1304)
    if (known && !fs.existsSync(dir)) dir = known;
    const set = words.map((w, k) => (words[k - 1] === '-c' ? /^push\.default=(\w+)$/i.exec(w) : null)).filter(Boolean).pop();
    for (const a of readings) if (core(dir, a)) out.push({ dir, args: a, mode: set && set[1] });
  }
  if (depth < 4) for (const text of nestedTexts(cmd, ps)) out.push(...pushTargets(text, repo, root, ps, depth + 1));
  return out;
}

/** The texts the shell runs inside the command, `$(…)` and in Bash the backticks: a push whose output goes into a variable or a
 *  message is a push (review of #1291: `o=$(git push …)` passed in every version). Each comes behind the lines in front of it that
 *  set a folder or a variable; a line that is a push itself is left out, it is judged at its own place. A substitution with a push
 *  or a heredoc in it, and every backtick pair, is blanked first: no text in them hides a line, and none is run twice (own deep read of #1304: `cd …/push-gate`
 *  and `cd "$(…)"` were dropped, and the push was judged in the wrong folder). A comment and a heredoc whose end word is quoted
 *  are text. */
function nestedTexts(cmd, ps) {
  if (!/\$\(|`/.test(cmd)) return [];
  const { shellSegments, substitutionSpans, withoutQuotedHeredocs } = require('./published-text.cjs');
  const text = ps ? cmd : withoutQuotedHeredocs(cmd);
  const spans = substitutionSpans(text, ps, ps || !/<<-?[ \t]*[\w{]/.test(text));
  const blank = spans.filter(([a, b]) => text[a - 1] === '`' || /\spush\b|<</i.test(text.slice(a, b))).reduce((t, [a, b]) => t.slice(0, a) + '_'.repeat(b - a) + t.slice(b), text);
  const segs = shellSegments(blank, ps) || [];
  return spans.filter(([a, b]) => /\bpush\b/i.test(text.slice(a, b))).map(([a, b]) => {
    const at = segs.findIndex((s) => s.spans.some(([x, y]) => x <= a && a < y));
    const before = segs.slice(0, Math.max(at, 0)).filter((s) => !s.includes('push')).map((s) => blank.slice(s.spans[0][0], s.spans[s.spans.length - 1][1]));
    return [...before, text.slice(a, b)].join('\n');
  });
}

/** What a push writes: [{ src, dst }], every refspec of it. Without one: the branch the checkout is on, and beside it what
 *  this clone's configuration sends (`push.default=upstream`, `remote.<name>.push`). `dst` is a branch name, '' = not readable.
 *  The reader before took the second word for the one refspec: a second one, and a branch of another name with the release
 *  branch as its upstream, reached train/next without a stamp (Windows review of #1286). */
function pushPairs(dir, args, mode) {
  const { words, all, force, tags, gone } = pushWords(args);
  const bare = gone || (tags && words.length < 2);   // no branch goes to its upstream
  const here = branchOf(dir);
  const how = String(mode || config(dir, 'push.default').pop() || '').toLowerCase();
  const pairs = [];
  const branch = (x) => x.replace(/^(?:refs\/)?heads\//, '');
  const add = (src, dst) => { const d = branch(dst); if (!pairs.some((p) => p.src === src && p.dst === d)) pairs.push({ src, dst: d }); };
  // git sends a branch named without a target, or no refspec at all, to the upstream; `HEAD` keeps its own name
  const upstream = (b) => { if (!bare && /^(?:upstream|tracking)$/.test(how)) for (const m of config(dir, `branch.${branch(b)}.merge`)) add(b === here ? 'HEAD' : b, m); };
  // many branches at once: those that land on main or the release branch, where this clone has something for them
  const many = (from, to, forced) => {
    let refs = []; try { refs = git(['-C', dir, 'for-each-ref', '--format=%(refname)', 'refs/heads']).split('\n').filter(Boolean); } catch (e) { return; }   // CHECK-OK: no branches = nothing is pushed
    const [a, z] = from.split('*');
    for (const ref of refs) {
      if (!ref.startsWith(a) || !ref.endsWith(z || '') || ref.length < a.length + (z || '').length) continue;
      const dst = to.replace(/\*/g, () => ref.slice(a.length, ref.length - (z || '').length)); const b = branch(dst);
      if (b !== 'main' && b !== RELEASE_BRANCH) continue;
      try { git(['-C', dir, 'merge-base', '--is-ancestor', ref, `refs/remotes/origin/${b}`]); if (!forced) continue; git(['-C', dir, 'merge-base', '--is-ancestor', `refs/remotes/origin/${b}`, ref]); } catch (e) { add(ref, b); }   // CHECK-OK: something new, or never seen there = it is pushed
    }
  };
  const EVERY = 'refs/heads/*';
  const mapped = remotesOf(dir, args).flatMap((remote) => config(dir, `remote.${remote}.push`));
  const specs = words.slice(1);
  if (!specs.length) {
    add('HEAD', here); if (!all) upstream(here);
    if (how === 'matching' && !bare) many(EVERY, EVERY, force);
    specs.push(...mapped);
  }
  if (all) many(EVERY, EVERY, force);
  for (let i = 0; i < specs.length; i++) {
    const plus = specs[i].startsWith('+'); const spec = specs[i].replace(/^\+/, '');
    if (spec === 'tag' && specs[i + 1]) { i++; add(`refs/tags/${specs[i]}`, `refs/tags/${specs[i]}`); continue; }
    if (spec === ':') { add('HEAD', here); many(EVERY, EVERY, force || plus); continue; }
    const [from, to] = [spec.split(':')[0], spec.split(':').pop()];
    if (spec.includes('*')) { many(from, to, force || plus); continue; }
    const src = !from || from === '@' ? 'HEAD' : from;
    add(src, !to || to === 'HEAD' || to === '@' ? here : to);
    if (spec.includes(':') || src === 'HEAD') continue;
    upstream(src);
    for (const m of mapped) { const [f, t] = m.replace(/^\+/, '').split(':'); if (t && f === `refs/heads/${branch(src)}`) add(src, t); }   // git maps the full name alone
  }
  return pairs;   // none: what is named reaches neither main nor the release branch
}

/** The commit a push sends for one source. */
function headOf(dir, src) {
  if (process.env.CORE_PUSH_LINT_HEAD) return process.env.CORE_PUSH_LINT_HEAD;
  return git(['-C', dir, 'rev-parse', '--verify', '-q', src && src !== 'HEAD' ? `${src}^{commit}` : 'HEAD']).trim();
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
  const pairs = pushPairs(dir, args);
  return pairs.length > 0 && pairs.every((p) => memberTo(dir, head, p.dst));
}
function memberTo(dir, head, dst) {
  if (!dst || dst === 'HEAD' || dst === 'main' || dst === RELEASE_BRANCH) return false;
  // Built on the release branch = it carries at least one release-branch commit that main does not have. Not "the
  // current tip is an ancestor": the tip moves with every member merge, and a branch cut a few merges back is still a
  // member (2026-12-10, release 2.1.13: the tip test held such a push for a stamp).
  try {
    const base = git(['-C', dir, 'merge-base', head, `origin/${RELEASE_BRANCH}`]).trim();
    if (!base) return false;
    if (Number(git(['-C', dir, 'rev-list', '--count', `origin/main..${base}`]).trim()) > 0) return true;
    // Right after a release main has every release-branch commit, so the count is 0 for a member too, until the first merge of
    // the next train and for a branch cut before it also after that (2027-01-02, macOS instance: three corrections to
    // agent-brain#1365 ran the same 176 suites three times). Then the place tells: main reached the old train through its
    // release merge, so a branch cut from the train meets main beside main's own line and on the train's, one cut from main meets it on main's line, a hotfix branch already merged on neither.
    // A fast-forward release reads as "not a member", the strict side.
    const met = git(['-C', dir, 'merge-base', head, 'origin/main']).trim();
    const on = (ref) => git(['-C', dir, 'rev-list', '--first-parent', ref]).split('\n').includes(met);
    return met === base && on(`origin/${RELEASE_BRANCH}`) && !on('origin/main');
  } catch (e) { return false; }  // CHECK-OK: not built on the release branch (or no such ref) = the stamp is owed
}

function judgePush(cmd, repo, root, ps) {
  for (const t of pushTargets(cmd, repo, root, ps)) {
    const held = t.unresolved ? judgePair(t, null, root) : pushPairs(t.dir, t.args, t.mode).map((p) => judgePair(t, p, root)).find(Boolean);
    if (held) return held;
  }
  return null;
}

/** One target of one push. */
function judgePair(t, pair, root) {
  if (t.unresolved) {
    return `CORE-PUSH-LINT: the push names a worktree the same command creates (${t.unresolved}), so its remote and ` +
      'commit cannot be read. Create the clone in one call, run core-push-lint.sh --fast on it, then push in its own call.';
  }
  const { dir } = t;
  let head;
  try { head = headOf(dir, pair.src); } catch (e) { return null; }
  const stamps = process.env.CORE_PUSH_LINT_STAMPS || path.join(root, '.claude-state', 'core-push-lint');
  if (fs.existsSync(path.join(stamps, `${head}.ok`)) || fs.existsSync(path.join(stamps, `${head}.fast.ok`))) return null;
  if (memberTo(dir, head, pair.dst)) {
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
  const { dst } = pair;
  const to = dst === 'main' || dst === RELEASE_BRANCH ? `--to ${dst} ` : '';
  let elsewhere = '';
  try { if (headOf(dir, 'HEAD') !== head) elsewhere = ` The lint stamps what is checked out, and ${head.slice(0, 7)} (${pair.src}) is not: run it in a worktree that stands on it.`; } catch (e) { /* no HEAD to compare with */ }   // CHECK-OK: only the advice is shorter
  return `CORE-PUSH-LINT: the core branch in ${dir} has no green ci-lint-local stamp for ${head.slice(0, 7)}. ` +
    `Run \`bash ${scriptsRel(root)}/core-push-lint.sh --fast ${to}${dir}\` detached (seconds; the full run belongs to a merge ` +
    'train head only), read its GREEN line, then push.' + elsewhere + ' Pushed on fixtures alone, the CI lint went red minutes later ' +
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

module.exports = { judge, targets, pushTargets, coreRepo, slug, releaseMember };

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
