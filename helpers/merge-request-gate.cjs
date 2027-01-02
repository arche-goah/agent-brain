#!/usr/bin/env node
/**
 * PreToolUse Hook (Bash): `gh pr merge` waits while the PR's body asks THIS machine for a check
 * that no comment of this instance has answered.
 *
 * WHY (measured 2026-10-24, retroactive review run on the macOS instance): three PR bodies asked
 * "please counter-check on macOS" (agent-brain #67, #68, #23); all three were merged under this
 * login with no answer in the thread. The request was in plain sight; nothing made the merging
 * AI read it. Operator decision the same day: read the request before the merge.
 *
 * A REQUEST: one line of the body that names this machine's OS (macOS / Windows / Linux) and
 * asks (counter-check, please, run, check, test, verify). Not a request when
 * the body carries this instance's key — the PR is our own and the request goes to the others.
 * ANSWERED: a comment that carries this instance's key and names the same OS.
 * Override, said in the call: `# REQUEST-ANSWERED: <where it was answered>` - for this check only; until 2026-12-22 it
 * switched off the three below as well, red CI and an open finding included.
 *
 *
 * SECOND CHECK — every required OS at the head (CONVENTIONS §11: "A merge checked on ONE system
 * only is allowed solely as a beta, labelled with that system"). Measured 2026-10-26: two
 * content-toolsuite PRs were merged with author and reviewer both on Windows; the rule stood in
 * CONVENTIONS and in the instance's merge table, nothing read it at the merge. For a repo that
 * carries `dependencies.json` (a suite, or the core), the thread needs, per required OS, a line
 * that names the OS and says OK / pass / green / rc 0, in a text that names the head's short
 * sha. Required OS: `required_os` in that file, default macOS + Windows. Otherwise the merge
 * names itself a beta: `# BETA-MERGE: <system checked>, <other> open` in the call. A PR whose base is the release
 * branch (train/next) needs none (2026-12-10): the cut's full 3-OS run and the one release review carry it.
 *
 * THIRD CHECK — CI green at the head (`# CI-RED-OK: <why>` overrides); FOURTH CHECK — no own
 * finding left open in the thread (`# FINDING-CLOSED: <where>` overrides). Both read merge-table
 * conditions that stood in prose only (2026-10-26); see ciNotGreen / findingOpen below.
 *
 * FIFTH CHECK — a high-risk PR of a suite carries the building side's own deep read at its head as well (deepOpen).
 *
 * Unreadable PR (no repo or number in the command, gh fails) = allow, said on stderr — the
 * merge itself fails on the same cause. No instance key = allow, said on stderr.
 * MERGE_REQUEST_GATE_GH / MERGE_REQUEST_GATE_OS / MERGE_REQUEST_GATE_DEPS are fixture seams
 * only. Exit 2 = block.
 * INPUT IS READ TO ITS END, never on a timer (see file-guard.cjs for the measured reason).
 */
const { execFileSync } = require('child_process');
const { keyFor, selfId } = require('./instance-key-gate.cjs');

const OS_RX = { darwin: /\bmac\s?os\b|\bmac\b/i, win32: /\bwindows\b|\bwin\b/i, linux: /\blinux\b/i };
const ASK_RX = /counter-?check|\bplease\b|\b(run|check|test|verify)\b/i;
// Which PRs the command merges: helpers/merge-targets.cjs, the one reader for all merge gates.
const { targets, mergeTarget } = require('./merge-targets.cjs');
const target = (cmd, ps, cwd) => targets(cmd, ps, cwd)[0] || null;

function readPr(t) {
  const fake = process.env.MERGE_REQUEST_GATE_GH;
  const args = ['pr', 'view', t.nr, '-R', t.repo, '--json', 'author,body,comments,reviews,headRefOid,commits,statusCheckRollup,files,changedFiles,baseRefName,headRefName,isCrossRepository'];
  const out = execFileSync(fake ? process.execPath : 'gh', fake ? [fake, ...args] : args,
    { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'pipe'] });
  return JSON.parse(out);
}

// The login gh acts as; with the PR's author it decides "is this mine?" (scripts/instance_key.py is_self).
function viewerLogin() {
  const fake = process.env.MERGE_REQUEST_GATE_GH;
  const args = ['api', 'user', '--jq', '.login'];
  return execFileSync(fake ? process.execPath : 'gh', fake ? [fake, ...args] : args,
    { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'pipe'] }).trim();
}

// The OS verdict of a line is read by the ONE reader of OS reviews, shared with release-preflight check 8
// (two readers disagreed on the same threads, measured 2026-11-06 - see helpers/os-review.cjs).
const { saysOk, saysNo, formSays, NAME_RX } = require('./os-review.cjs');

const RB = require('./review-block.cjs');

/** Does this text say OK for `os` at the head? The structured form decides alone where present (os-review.cjs); with
 * `ctx` (review-block.cjs ctxOf: the PR and the comment that carries the text) a trusted review block counts as that form. `prose` false (a comment from the review-block
 * cutoff on): only the forms count, never the words. */
function textOk(x, os, shas, ctx, prose = true) {
  const form = formSays(x, os, shas, ctx);
  if (form !== null) return form;
  return prose && !saysNo(x, os) && x.split(/\r?\n/).some((l) => saysOk(l, os));
}

/** The repo's `dependencies.json` as an object, null when it has none (HTTP 404: not a suite). Any other failure throws:
 * an answer GitHub did not give is not "no suite" - the OS coverage was skipped in silence on it. */
function readDeps(t) {
  const seam = process.env.MERGE_REQUEST_GATE_DEPS;
  if (seam !== undefined) return seam === 'none' ? null : JSON.parse(require('fs').readFileSync(seam, 'utf8'));
  const fake = process.env.MERGE_REQUEST_GATE_GH;
  if (fake && !process.env.MERGE_REQUEST_GATE_GH_DEPS) return null; // fixture without the seam: not a suite
  let b64;
  try {
    b64 = execFileSync(fake ? process.execPath : 'gh', [...(fake ? [fake] : []), 'api', `repos/${t.repo}/contents/dependencies.json`, '--jq', '.content'],
      { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    if (/HTTP 404/.test(String(e.stderr || ''))) return null;
    if (/expected an object but got/.test(String(e.stderr || ''))) e.broken = true;   // a folder of that name
    throw e;
  }
  try { return JSON.parse(Buffer.from(b64.replace(/\s/g, ''), 'base64').toString('utf8')); } catch (e) { e.broken = true; throw e; }
}

// The walk below ends itself before this gate's row in hooks/pretool-gates.json does (15 s, onFailure block): a PR
// checked three base merges back was held as "timed out after 15 s", which names neither the cause nor a way on (review
// of #1188). Counted from the start of gate(); the rest is room for the start of node and the end of a killed gh.
const WALK_BUDGET_MS = 13000;
const MANY_BUDGET_MS = 7000;   // no further PR of the same call is begun after this; one check took 2-4 s
let deadline = Infinity;
class OutOfTime extends Error {}

/** Run a program within the walk's budget; its stdout. */
function inTime(bin, args) {
  const left = deadline - Date.now();
  if (left < 100) throw new OutOfTime();
  try {
    return execFileSync(bin, args,
      { encoding: 'utf8', timeout: Math.min(10000, left), maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    throw e.code === 'ETIMEDOUT' && left < 10000 ? new OutOfTime() : e;
  }
}

/** GitHub's answer to `gh api <path>` as JSON; the fixture's fake gh answers in its place. */
function api(path, walk) {
  const fake = process.env.MERGE_REQUEST_GATE_GH;
  return JSON.parse((walk && walk.read.get(path)) || inTime(fake ? process.execPath : 'gh', [...(fake ? [fake] : []), 'api', path]));
}

/** Read several `gh api` paths at the same time into walk.read. One that fails is left out: api() asks for it again and
 * its error is the one that counts. */
const READ_ALL = `const [bin, pre, paths] = JSON.parse(process.argv[1]);
Promise.all(paths.map((p) => new Promise((done) => require('child_process').execFile(bin, [...pre, 'api', p],
  { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, windowsHide: true }, (e, out) => done(e ? null : out)))))
  .then((all) => process.stdout.write(JSON.stringify(all)));`;
function readAhead(paths, walk) {
  const fake = process.env.MERGE_REQUEST_GATE_GH;
  const all = JSON.parse(inTime(process.execPath, ['-e', READ_ALL, JSON.stringify([fake ? process.execPath : 'gh', fake ? [fake] : [], paths])]));
  paths.forEach((p, i) => { if (all[i]) walk.read.set(p, all[i]); });
}
const compare = (t, base, head) => `repos/${t.repo}/compare/${base}...${head}`;
const inBase = (t, base, sha) => compare(t, encodeURIComponent(base), sha);

/** What `base...head` changes, file by file: the added and removed lines in order, without their place in the file and
 * without whitespace-only ones. So a merge that only moves the PR's own lines under other context, or adds blank or
 * whitespace-only lines, counts as unchanged - the limit of this reader. A file GitHub shows no patch for (binary, too
 * long) counts by its blob. `change` is null when the list is missing or may be cut off (300 files); `from` = the merge
 * base the change is counted from. */
function ownChange(t, base, head, walk) {
  const { files, merge_base_commit: from } = api(compare(t, base, head), walk);
  return { head, from: from && from.sha, change: !Array.isArray(files) || files.length >= 300 ? null
    : JSON.stringify(files.map((f) => [f.filename, f.status, typeof f.patch === 'string'
      ? f.patch.split('\n').filter((l) => /^[+-]\s*\S/.test(l)) : f.sha]).sort((a, b) => (a[0] < b[0] ? -1 : 1))) };
}

/** The parents of a PR commit. One read lists the newest up to 100 commits of the PR; only one it lacks costs its own.
 * The list also names every merge below the head, so what the walk will ask about the first eight is read at once. */
function parentsOf(t, base, sha, walk) {
  if (!walk.parents) {
    const list = api(`repos/${t.repo}/pulls/${t.nr}/commits?per_page=100&page=${Math.max(1, Math.ceil(walk.count / 100))}`);
    walk.parents = new Map((Array.isArray(list) ? list : []).map((c) => [c.sha, c.parents]));
    const paths = [];
    for (let at = sha, p; paths.length < 10 && (p = walk.parents.get(at)) && p.length === 2; at = p[0].sha) {
      if (at === sha) paths.push(inBase(t, base, p[1].sha), compare(t, p[1].sha, sha));
      paths.push(compare(t, p[1].sha, p[0].sha));
    }
    if (paths.length) readAhead(paths, walk);
  }
  return (walk.parents.get(sha) || api(`repos/${t.repo}/commits/${sha}`).parents || []).map((p) => p.sha);
}

/**
 * Is this commit only a merge of the base branch? Read from its content, never its headline: two parents, the second one a
 * commit of the base branch, and the PR's own change the same before and after. Returns the first parent, or null.
 * Until 2026-12-22 the headline decided (`Merge branch '...' into`). That dropped valid checks when git wrote `Merge
 * remote-tracking branch 'origin/main' into ...` or a hand wrote the line (2026-12-14, two suite PRs checked again for
 * nothing), and it kept old checks over a merged feature branch nobody had looked at.
 * One read per merge, not four (review of #1188): the "before" of a merge, counted from the merge under it, is that
 * one's "after" - and its second parent, an ancestor of a commit of the base, is one too.
 */
function baseMergeParent(t, base, sha, walk) {
  const parents = parentsOf(t, base, sha, walk);
  if (parents.length !== 2) return null;
  const [own, other] = parents;
  const known = walk.last && walk.last.head === sha && walk.last.from === other ? walk.last : null;
  if (!known && api(inBase(t, base, other), walk).ahead_by !== 0) return null;
  const after = known || ownChange(t, other, sha, walk);
  if (after.change === null) return null;
  walk.last = ownChange(t, other, own, walk);
  return walk.last.change === after.change ? own : null;
}

/**
 * Short shas that count as "the head": the head itself, plus every earlier head that only a base-branch merge separates
 * from it. Measured 2026-10-28, agent-brain #157: the ruleset "branches up to date" forces such a merge after every
 * merge on main, which moved the head away from both OS checks and blocked a PR whose content had not changed.
 */
function* headShas(pr, t) {
  let sha = String(pr.headRefOid || '');
  const mine = new Set((Array.isArray(pr.commits) ? pr.commits : []).map((c) => String(c.oid || '')));
  const walk = { count: mine.size, parents: null, last: null, read: new Map() };
  for (let n = 0; sha && n < 20; n++) {
    yield sha.slice(0, 7);
    if (!mine.has(sha)) return;
    sha = baseMergeParent(t, String(pr.baseRefName || 'main'), sha, walk);
  }
}

/** Required systems without an OK line at the head: [] when covered or not a suite. */
/**
 * The OS proof a green CI job gives, per repo (instance data `.claude/rules/os-proof.json`,
 * `ci_counts_as_os_check`: {"<owner/repo>": ["Windows", ...]}). Operator decision 2026-11-06 (question tool,
 * "Ja, auf solche Suiten ausweiten"): for a suite without devices, desk or live behaviour the green Windows CI job
 * counts as the Windows check, as it already does for a core merge; suites that keep a hand check are simply not
 * listed. Measured the same day: three suite PRs with a green windows-latest job waited for a Windows instance.
 */
function ciProof(repo) {
  const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  try {
    const d = JSON.parse(require('fs').readFileSync(require('path').join(root, '.claude', 'rules', 'os-proof.json'), 'utf8'));
    const m = (d && d.ci_counts_as_os_check) || {};
    const hit = Object.keys(m).find((k) => k.toLowerCase() === String(repo || '').toLowerCase());
    return hit && Array.isArray(m[hit]) ? m[hit] : [];
  } catch (e) { return []; }
}

/** A green CI check at the head whose name names the OS (`windows-latest`, `portability (windows-latest)`). */
/** The newest `portability (<os>-latest)` check of the PR's head, each of that name green. */
function cutRan(pr, os) {
  const name = `portability (${os.toLowerCase()}-latest)`;
  const own = (pr.statusCheckRollup || []).filter((c) => String(c.name || '') === name);
  return own.length > 0 && own.every((c) => String(c.conclusion || '').toUpperCase() === 'SUCCESS');
}
/** A commit's file list as the diff release-only.cjs judges, so a file moved into changelog.d/ and a line of plugin.json beside
 *  the version are seen here as there (second look of #1365). A JSON file without its patch is not read, so no text. */
function textCommit(c) {
  const files = c.files || [];
  if (!files.length || files.length >= 300 /* GitHub's page: a longer list is cut */ || (c.parents || []).length !== 1) return false;
  if (files.some((f) => /\.json$/.test(f.filename) && !f.patch)) return false;
  return require('./release-only.cjs').judgeDiff(files.map((f) => `diff --git a/${f.previous_filename || f.filename} b/${f.filename}\n${f.patch || ''}`).join('\n')).ok;
}
/** The names above are what the PR's own ci.yml reports, and a commit on top of the cut could rewrite that file. So the full
 *  run itself is asked for, as release-preflight check 8 does: started on the release branch, green, at the head - or at its one parent
 *  when the head commit touches the release texts only (deep read of #1365). Not readable = no shortcut, the OK by hand is asked. */
function cutRecord(repo, head) {
  const { RELEASE_BRANCH } = require('./content-review-gate.cjs');
  try {
    const c = api(`repos/${repo}/commits/${head}`);
    const text = textCommit(c);
    return [head, ...(text ? [c.parents[0].sha] : [])].some((sha) => (api(
      `repos/${repo}/actions/workflows/ci.yml/runs?event=workflow_dispatch&status=success&head_sha=${sha}`).workflow_runs || [])
      .some((r) => r.head_branch === RELEASE_BRANCH && r.head_sha === sha));
  } catch (e) { return false; }  // CHECK-OK: no record read = the way without the shortcut, which asks for the OK
}
function ciGreenFor(pr, os) {
  const rx = NAME_RX[os];
  if (!rx) return false;
  const checks = Array.isArray(pr.statusCheckRollup) ? pr.statusCheckRollup : [];
  return checks.some((c) => rx.test(String(c.name || c.context || ''))
    && String(c.conclusion || c.state || '').toUpperCase() === 'SUCCESS');
}

/**
 * A PR whose every file lies under the suite's own `data_paths` (globs in its `dependencies.json`, e.g.
 * "releases/*.md") is a data change: no OS behaviour to check, so no OS OK is required. Operator decision
 * 2026-11-15 (question tool, "Ja, bauen"); measured 2026-11-13 on a suite: five result rows in a release record
 * could only pass as a `BETA-MERGE`, a label that was false for a data change. A PR without a readable file list,
 * or with one file outside the globs, is not a data change. Globs are anchored: `*` stays inside one path segment,
 * `**` crosses segments.
 */
function dataOnly(pr, deps) {
  const globs = Array.isArray(deps && deps.data_paths) ? deps.data_paths.filter((g) => typeof g === 'string' && g) : [];
  const files = allFiles(pr);
  if (!globs.length || !files.length) return false;
  const rx = globs.map((g) => new RegExp('^' + g.replace(/[.+^${}()|[\]\\]/g, '\\$&')
    .replace(/\*\*/g, '\u0000').replace(/\*/g, '[^/]*').replace(/\u0000/g, '.*') + '$'));
  return files.every((f) => rx.some((r) => r.test(f)));
}

/** Every path of the PR, [] when the list is missing or cut: gh returns at most one page of files, and a list shorter
 * than the PR's own count hides files, so it is no proof. */
function allFiles(pr) {
  const files = Array.isArray(pr.files) ? pr.files.map((f) => String((f && f.path) || '')).filter(Boolean) : [];
  return typeof pr.changedFiles === 'number' && pr.changedFiles === files.length ? files : [];
}

/** Text only (every file `.md`) and approved by another instance's review block at the head: no system runs it, the
 * review is the check. Measured 2026-12-22 on a suite: a PR of two .md files, approved with `os=-`, was held for a
 * Windows OK nobody could have measured. Without that approve the text still needs its OS OK - a table row may claim
 * what a device does, and the reviewer is the one who asks for its measurement. A renamed file is no text: gh lists it
 * under its new path only, so a script moved to `x.md` would pass. An open no of any reviewer at the head keeps the old
 * rule, whatever another review says: a review block of any kind, or an OS FAIL in words (second read of #1223). */
function docsApproved(pr) {
  const files = allFiles(pr);
  if (!files.length || !files.every((f) => /\.md$/i.test(f))) return false;
  if (!pr.files.every((f) => ['ADDED', 'MODIFIED', 'DELETED'].includes(f.changeType))) return false;
  const at = (c) => String(c.createdAt || c.submittedAt || '');
  const posts = [...(pr.comments || []), ...(pr.reviews || [])].map((c, i) => ({ c, i, b: RB.trustedIn(c, pr) }))
    .sort((x, y) => (at(x.c) < at(y.c) ? -1 : at(x.c) > at(y.c) ? 1 : x.i - y.i));
  const head = String(pr.headRefOid || '').toLowerCase(), author = RB.authorKey(pr.body);
  const no = new Set();   // `<reviewer> content|os` whose newest word is a no
  let last = null;
  for (const { c, b } of posts) {
    const text = String(c.body || ''), key = RB.authorKey(text);
    if (b) {
      const parts = [RB.CONTENT_KINDS.includes(b.kind) && 'content', b.os && 'os'].filter(Boolean);
      for (const k of parts) no[b.verdict === 'approve' ? 'delete' : 'add'](`${key} ${k}`);
      if (parts.includes('content')) last = b;
    } else if (key !== author && [...text.matchAll(AT_HEAD_RX)].some((m) => head.startsWith(m[1].toLowerCase()))) {
      // "not Windows OK", "Windows FAIL", "Windows: not OK"; "needs no Windows OK" is no verdict here
      const words = text.replace(/\bno\b/gi, '');
      for (const os of Object.keys(NAME_RX)) if (saysNo(words, os)) no.add(`${key} os`);
    }
  }
  return !!last && last.verdict === 'approve' && !no.size;
}

function uncovered(pr, deps, repo, nr) {
  if (!deps) return [];
  // ONE REVIEW ROUND (operator 2026-12-10): a PR into the release branch needs no hand OS check at its head - the one
  // full 3-OS run at the cut and the one review round at the release head carry it (content-review-gate.cjs
  // checkRelease). A merge into main keeps this check.
  const { RELEASE_BRANCH } = require('./content-review-gate.cjs');
  if (String(pr.baseRefName || '') === RELEASE_BRANCH) {
    console.error(`merge-request-gate: ${repo}#${nr} goes into ${RELEASE_BRANCH} - no hand OS check at its head; the cut's 3-OS run and the release review carry it`);
    return [];
  }
  if (dataOnly(pr, deps)) {
    console.error('merge-request-gate: every file is under the suite\'s data_paths - a data change, no OS OK required');
    return [];
  }
  if (docsApproved(pr)) {
    console.error('merge-request-gate: only .md files, approved at the head by another instance - no OS OK required');
    return [];
  }
  // A release-only change (changelog text, the version line, a pin ref) inherits every OS check of the head it sits on
  // (helpers/release-only.cjs, the one reader). Measured 2026-12-09, release 2.1.9: #902 and the pin #909 asked a hand
  // OS line for identical code; content-review-gate and preflight 8 already skip it, this gate did not.
  const ro = releaseOnly(nr, repo);
  if (ro) {
    console.error(`merge-request-gate: ${ro} - inherits the OS checks of its head, no OS OK required`);
    return [];
  }
  const want = Array.isArray(deps.required_os) && deps.required_os.length ? deps.required_os : ['macOS', 'Windows'];
  if (!pr.headRefOid) return [];
  // the body is the author's own text: no context, so no block in it is ever trusted
  // Its form (`pr-form.cjs --ran`) says one system; it also puts the head into the body, and the sentences around it ("a
  // Windows finding ... passes", "Not run on Windows") are then no OK of another system (3 of 103 real bodies read so).
  const body = String(pr.body || '');
  const texts = [{ x: body, prose: !/<!--\s*os-review:/i.test(body), ctx: null },
    ...(pr.comments || []).map((c) => ({ x: String(c.body || ''), prose: RB.proseCounts(c), ctx: RB.ctxOf(c, pr) }))];
  // The release PR train/next -> main: its `portability (<os>)` checks are green only when the full run of the cut ran on
  // that system (ci.yml, job `proven`), and that run is the OS check of a release (operator 2026-12-10, above). Measured
  // 2027-01-02, release 2.2.1: a macOS OK by hand was still asked, and 306 suites ran a second time on identical code.
  if (String(pr.headRefName || '') === RELEASE_BRANCH && pr.isCrossRepository === false && want.every((os) => cutRan(pr, os))
      && cutRecord(repo, String(pr.headRefOid || ''))) {
    console.error(`merge-request-gate: ${repo}#${nr} is the release of ${RELEASE_BRANCH} - the cut's full run on ${want.join(' and ')} is its OS check`);
    return [];
  }
  const byCi = ciProof(repo);
  let gone = want.filter((os) => !(byCi.includes(os) && ciGreenFor(pr, os)));
  const shas = [];
  if (gone.length) for (const sha of headShas(pr, { repo, nr })) {   // an earlier head is looked up only while a system is still missing
    shas.push(sha);
    const at = texts.filter(({ x }) => shas.some((s) => x.includes(s)));
    gone = gone.filter((os) => !at.some(({ x, prose, ctx }) => textOk(x, os, shas, ctx, prose)));
    if (!gone.length) break;
  }
  return gone;
}

/** Changelog text, the version line or a pin ref only (helpers/release-only.cjs, the one reader); its reason, or null. */
function releaseOnly(nr, repo) {
  if (!nr || !repo) return null;
  try { const ro = require('./release-only.cjs').releaseOnlyPr(nr, repo); return ro.ok === true ? ro.why : null; }
  catch (e) { return null; } // CHECK-OK: unread is never release-only (strict side)
}

const POST = require('path').join(__dirname, '..', 'scripts', 'review-post.py').replace(/\\/g, '/');
const DEEP_WAIVED = /#\s*DEEP-READ-WAIVED:\s*operator\s+"[^"]{8,}"\s+20\d\d-\d\d-\d\d/;
/**
 * FIFTH CHECK (operator 2026-12-27, translated: "no unnecessary extra rounds, ever" - "the only exception are risky
 * features, as in the core: they get one extra review"): a suite PR of low or medium risk needs the other side's review
 * and nothing more; one of HIGH risk also needs the deep read of the side that built it, by a fresh agent, after that
 * review. In the core the train carries it (docs/content-review.md, "The release path"), so `train/next` is not asked here.
 * Read from a `deep` review block (scripts/review-post.py --kind deep) at the head or behind merges of the base alone;
 * the newest one decides, and one older than the other side's first content review does not count. Text, data and release-only changes owe none. Returns why it is held, or null.
 */
function deepOpen(pr, deps, t, cmd) {
  if (!deps) return null;
  const crg = require('./content-review-gate.cjs');
  if (crg.RISKS[crg.prRisk(pr)] !== 'high') return null;
  if ([pr.baseRefName, pr.headRefName].includes(crg.RELEASE_BRANCH)) return null;
  const files = allFiles(pr);
  if (dataOnly(pr, deps) || (files.length && files.every((f) => /\.md$/i.test(f))
    && pr.files.every((f) => f.changeType !== 'RENAMED'))) return null;   // a script renamed to x.md is no text
  if (DEEP_WAIVED.test(cmd)) { console.error('merge-request-gate: deep read waived by the operator\'s word in the call'); return null; }
  const order = (x, y) => (x.at < y.at ? -1 : x.at > y.at ? 1 : x.i - y.i);
  const posts = [...(pr.comments || []), ...(pr.reviews || [])].map((c, i) => ({ at: String(c.createdAt || c.submittedAt || ''), i, c })).sort(order);
  const author = RB.authorKey(pr.body);
  const other = posts.findIndex(({ c }) => { const b = RB.parse(c.body); return b && RB.CONTENT_KINDS.includes(b.kind) && !RB.sameParty(b.key, author); });
  const early = posts.slice(0, Math.max(other, 0)).some(({ c }) => RB.deepIn(c, pr));
  const reads = posts.slice(other + 1).map(({ c }) => RB.deepIn(c, pr)).filter(Boolean);
  let last = null;
  if (reads.length) for (const sha of headShas(pr, t)) if ((last = reads.filter((b) => b.head.startsWith(sha)).pop())) break;
  if (last && last.verdict === 'approve' && crg.tier(last.model) >= crg.need('high', 'review')) return null;
  if (!last && releaseOnly(t.nr, t.repo)) return null;
  return !last ? (reads.length ? `the deep read there is stands at \`${reads[reads.length - 1].head.slice(0, 7)}\`, not at this head` : early ? 'the deep read there is stands before the other side\'s review' : 'no deep read by the side that built it')
    : last.verdict === 'approve' ? `the deep read ran on ${last.model}, below what high risk asks for` : 'the deep read asks for changes';
}

function heldForDeep(t, pr, why) {
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} is a suite PR of HIGH risk at \`${String(pr.headRefOid).slice(0, 7)}\`: ${why}.\n` +
    'High risk gets one extra review: after the other side\'s review and its fixes, a fresh agent of the building side (no ' +
    'session context) reads the change in depth and tries to break it. It writes: ' +
    `python3 "${POST}" (or \`python\`) <owner/repo> <pr> ` +
    '--head <sha> --kind deep --verdict ... --fit --design --cost --gaps ... - and posts the printed line; a fix after it needs ' +
    'only its delta read. Low and medium risk owe none of this.\n' +
    'The operator let it go without: `# DEEP-READ-WAIVED: operator "<words>" <YYYY-MM-DD>`.\n' +
    'Why: operator 2026-12-27 - no extra rounds, except one more review for risky features, in the suites as in the core.');
  return 2;
}

/** A merge whose PR cannot be read is held: passing it dropped every check below in silence (the dispatcher shows a
 * gate's stderr only on a refusal), exactly while GitHub answered slowly (2026-12-21). */
function unread(t, what, e) {
  const why = String((e && (e.code || e.stderr || e.message)) || e).trim().split('\n')[0].slice(0, 120);
  console.error(e && e.broken
    ? `BLOCKED (merge-request-gate): GitHub answered, but ${what} of ${t.repo}#${t.nr} is no readable JSON file (${why}).\n` +
      'The same merge again changes nothing: repair the file on the default branch first, or merge as a beta - add ' +
      '`# BETA-MERGE: <system checked>, <other> open` to the call and say the same in the PR.'
    : `BLOCKED (merge-request-gate): ${what} of ${t.repo}#${t.nr} could not be read from GitHub (${why}), ` +
      'so nothing about this merge is checked.\nRun the same merge again once `gh pr view` answers.');
  return 2;
}

/** The walk over the base merges ran out of its time: said as that, with the ways on. */
function tooSlow(t, pr) {
  const head = String(pr.headRefOid).slice(0, 7);
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} - no OK of every system names the head \`${head}\`, and GitHub answered too ` +
    `slowly to read within ${WALK_BUDGET_MS / 1000} s whether only merges of the base lie between the head and an earlier OK.\n` +
    'This says nothing against the PR. Run the same merge again, or have the checker say in the PR that the OK stands at ' +
    `\`${head}\` (then nothing is walked). Not \`# BETA-MERGE\`: that label says a system was not checked.`);
  return 2;
}

function gate(input) {
  if (!input || !['Bash', 'PowerShell'].includes(input.tool_name)) return 0;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  if (!/\bmerge\b/i.test(cmd)) return 0;
  const all = targets(cmd, input.tool_name === 'PowerShell', input.cwd);
  if (!all.length && !all.unread.length) return 0;   // the reader's word is the gate's: a question of its own in front missed a trap (fourth review of #1231)
  deadline = Date.now() + WALK_BUDGET_MS;
  const key = keyFor(selfId(process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd()));
  if (!key) { console.error('merge-request-gate: no instance key, nothing checked'); return 0; }
  if (all.blind.length) {
    console.error(
      `BLOCKED (merge-request-gate): this call merges a PR whose number or repo is known only while it runs: ${all.blind.join(' | ')}\n` +
      'No gate can read that PR before the merge. Write the numbers (and `-R <owner/repo>`) into the call: ' +
      '`gh pr merge 5 -R <owner/repo> ...`, or `for n in 5 6; do gh pr merge $n -R <owner/repo> ...; done`.');
    return 2;
  }
  if (all.unread.length) console.error(`merge-request-gate: ${all.unread.length} merge call(s) of this command name no PR that can be read here, not checked: ${all.unread.join(' | ')}`);
  if (!all.length) { console.error('merge-request-gate: no repo and number in the command, nothing checked'); return 0; }
  // Every PR of the call is read from GitHub within the one hook timeout. A list that does not fit is held by the gate
  // itself with the way on - a killed gate would say "malfunction" (measured in the history: up to 18 merges per call).
  const start = Date.now();
  for (const [i, t] of all.entries()) {
    if (i && Date.now() - start > MANY_BUDGET_MS) return tooMany(all, i);
    const rc = check(t, key, cmd);
    if (rc) return rc;
  }
  return 0;
}

function tooMany(all, done) {
  const names = (list) => list.map((t) => `${t.repo}#${t.nr}`).join(', ');
  console.error(
    `BLOCKED (merge-request-gate): this call merges ${all.length} PRs, and the time was enough to check ${done} of them.\n` +
    `Checked, nothing found: ${names(all.slice(0, done))}. Not checked: ${names(all.slice(done))}.\n` +
    `Merge ${done === 1 ? 'one' : `at most ${done}`} per call, so each one is checked.`);
  return 2;
}

function check(t, key, cmd) {
  let pr;
  try { pr = readPr(t); } catch (e) { return unread(t, 'the PR', e); }  // CHECK-OK: unread() holds the merge
  const answered = /#\s*REQUEST-ANSWERED:\s*\S/.test(cmd);   // answers the request, nothing else
  const blocked = (!answered && requestOpen(pr, key, t)) || ciNotGreen(pr, t, cmd) || findingOpen(pr, key, t, cmd)
    || headFindingOpen(pr, key, t, cmd);
  if (blocked) return blocked;
  const beta = /#\s*BETA-MERGE:\s*\S/.test(cmd);   // answers which systems were checked, nothing else
  if (beta) console.error('merge-request-gate: merged as a beta (BETA-MERGE) - say in the PR which system was checked and which is open');
  let deps, gone, deep;
  try { deps = readDeps(t); } catch (e) {  // CHECK-OK: unread() holds the merge; a declared beta is the named way past a broken file
    if (beta) return 0;
    return unread(t, 'the dependencies.json (which systems must be checked)', e);
  }
  try { gone = beta ? [] : uncovered(pr, deps, t.repo, t.nr); deep = deepOpen(pr, deps, t, cmd); } catch (e) {  // CHECK-OK: tooSlow() and unread() hold the merge
    if (e instanceof OutOfTime) return tooSlow(t, pr);
    return unread(t, 'the commits (does the last one only merge the base?)', e);
  }
  if (!gone.length) return deep ? heldForDeep(t, pr, deep) : 0;
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} is a suite or core PR, and no comment says OK at the head ` +
    `\`${String(pr.headRefOid).slice(0, 7)}\` on: ${gone.join(', ')}.\n` +
    'CONVENTIONS §11: a merge checked on one system only is a beta, labelled with that system. Either get the check on ' +
    'the missing system at this head (a PR comment naming the OS, "OK" and the short sha - an OK only in the shared ' +
    'memory is not read here, so the checker posts it on the PR too; the builder writes the line of its own system into the PR text with `pr-form.cjs body --ran`), or merge it as a beta: add ' +
    '`# BETA-MERGE: <system checked>, <other> open` to the call and say the same in the PR.\n' +
    (deep ? `Open as well, so ask for both in one round: high risk, and ${deep} (\`review-post.py --kind deep\`).\n` : '') +
    'Why: 2026-10-26, two suite PRs were merged checked on Windows only; the rule stood in prose, nothing read it.');
  return 2;
}

/** The lines of `text` that ask the machine on `platform` (a process.platform value) for a check - the ONE reader of
 * such a request, shared with scripts/review-duty.cjs (2026-12-10). [] for an unknown platform. */
function asksOs(text, platform) {
  const os = OS_RX[platform];
  return os ? String(text || '').split(/\r?\n/).filter((l) => os.test(l) && ASK_RX.test(l)) : [];
}

/** The first check: a request in the body to THIS machine that no comment of this instance answered. */
function requestOpen(pr, key, t) {
  const mine = new RegExp(`<!--\\s*instance-key:\\s*${key}\\s*-->`, 'i');
  const body = String(pr.body || '');
  if (mine.test(body)) return 0;
  const platform = process.env.MERGE_REQUEST_GATE_OS || process.platform;
  const os = OS_RX[platform];
  if (!os) return 0;
  const asks = asksOs(body, platform);
  if (!asks.length) return 0;
  const answered = (pr.comments || []).some((c) => mine.test(String(c.body || '')) && os.test(String(c.body || '')));
  if (answered) return 0;
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} asks this machine for a check, and no comment of this instance answers it:\n` +
    asks.slice(0, 3).map((l) => '  > ' + l.trim().slice(0, 200)).join('\n') + '\n' +
    'Run the check at the head, post the result as a comment (with the instance key, naming the OS), then merge.\n' +
    'Answered elsewhere: add `# REQUEST-ANSWERED: <where>` to the merge call.\n' +
    'Why: 2026-10-24, three such requests were merged unanswered (retroactive review run).');
  return 2;
}

/**
 * Third check — CI green at the head (merge table condition 3). Measured 2026-10-26: in a repo
 * without branch protection `gh pr merge` goes through on red CI; nothing read the condition.
 * Red = a check run that concluded failure/cancelled/timed out/action required, or a status
 * that failed; pending = a check run not completed, a status pending. No checks at all = the repo
 * has no CI, nothing to wait for. Override, said in the call: `# CI-RED-OK: <why>`.
 */
const RED = new Set(['FAILURE', 'CANCELLED', 'TIMED_OUT', 'ACTION_REQUIRED', 'STARTUP_FAILURE', 'ERROR']);
function ciNotGreen(pr, t, cmd) {
  if (/#\s*CI-RED-OK:\s*\S/.test(cmd)) return 0;
  const checks = Array.isArray(pr.statusCheckRollup) ? pr.statusCheckRollup : [];
  const bad = checks.filter((c) => RED.has(String(c.conclusion || c.state || '').toUpperCase()) ||
    (c.status ? (String(c.status).toUpperCase() !== 'COMPLETED' && !c.conclusion) : ['PENDING', 'EXPECTED'].includes(String(c.state || '').toUpperCase())));
  // ^ a conclusion counts over a stale status: GitHub left dependency-review IN_PROGRESS with conclusion SUCCESS on #968
  //   (2026-12-10) and the merge was held as "not green" - ci-watch already counts such a check by its conclusion
  if (!bad.length) return 0;
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} - CI is not green at the head: ` +
    bad.slice(0, 5).map((c) => `${c.name || c.context || '?'}=${c.conclusion || c.state || c.status}`).join(', ') + '.\n' +
    'Wait for the run (scripts/ci-watch.sh pr <repo> <nr>) and merge on green. A red check that does not ' +
    'concern this PR: add `# CI-RED-OK: <why>` to the call and say it in the PR.\n' +
    'Why: 2026-10-26, the merge table names "CI green", and gh merges on red CI where no branch protection asks.');
  return 2;
}

/**
 * Fourth check — an own finding still open (merge table: "open own findings hold the merge").
 * Read per own comment (this instance's key), in order; the last one that says something decides:
 *  - an answer to a review (first line "Answer to" / "Reply to" / "Thanks ...") closes nothing; it opens one only when it
 *    raises a finding (ANSWER_RAISES_RX);
 *  - a review with a verdict line: approve / OK closes, changes requested / not OK opens, comment opens only with a
 *    blocking finding line and closes otherwise;
 *  - a comment without a verdict: a blocking finding line opens; a first line that says OK closes.
 * Override, said in the call: `# FINDING-CLOSED: <where>`.
 * Why the verdict line (measured 2026-12-05 on #729, #732, #735, macOS instance): the earlier reader closed on "ok",
 * "pass" or "green" anywhere in a comment and knew only `finding` / `FAIL` at a line start - it held two approving
 * re-reviews that listed non-blocking findings and let three changes-requested reviews with `**F1` / `**N1` lines pass.
 */
// A finding line: `Finding`, `FAIL`, `**F1` / `**N1` (the reviews' numbered forms), in a list, a quote or a table row.
const FINDING_RX = /^\s*(?:[-*>|]\s*)*(?:(?:\*\*)?(?:finding|FAIL)\b|\*\*[FN]\d+\b)/im;
// Blocking unless the line itself says non-blocking (the reviews' own marker).
// The header row of a table (`| finding | now |` over `|---|`) names a column, no finding: it held a merge whose findings
// were all fixed (2026-12-23, #1209, the author's own list of what was done). Only a bare column name: a first row that
// reads "| Finding 1: ... |" or "| FAIL ... |" is one.
const blockingLine = (b) => b.split(/\r?\n/).find((l, i, all) => FINDING_RX.test(l) && !/non-blocking/i.test(l)
  && !(/^\s*\|\s*\**findings?(?:\s+[a-z]+){0,2}\**\s*\|/i.test(l) && /^\s*\|\s*:?-{3,}/.test(all[i + 1] || '')));
// The verdict a review states; "not ok" before "ok", "changes requested" before anything else.
const VERDICT_RX = /\bverdict\b\**\s*[:—–-]?\s*\**\s*(changes requested|not ok|approved?|ok|comment)\b/i;
// An author's answer to a review lists the findings one by one with what was done ("- **Finding 3 (...)** - the body
// now names ..."): it quotes findings, it raises none (measured 2026-11-28, macOS instance, a private project repo: the
// gate held the merge on its own answer line; 2026-12-05 on #729: an answer opening "Thanks for the review." passed as
// a review and its "green" closed). Both raising forms only at the start of a line, the way a review writes them: an
// answer that QUOTES the form in prose or backticks raises nothing.
// "Author answer to the review" (2026-12-14, #1016/#1017) and "Finding taken in <sha>" / "Both findings taken" (2026-12-11,
// #979/#982/#984) are the same answer - each was held as an open own finding (macOS instance).
// A markdown heading or quote before the words is the same answer (delta review of #1049, Windows instance, non-blocking).
const ANSWER_RX = /^\s*(?:[#>]+\s*)?(?:\*\*)?(?:(?:author(?:'s)?\s+)?(?:answer|reply) to\b|thanks\b|(?:(?:both|all)\s+)?findings?\s+taken\b)/i;
// The finding form, ONE source for the three readers below: `**Finding (builder: …)` and the numbered
// `**Finding 1 (builder: …)` the reviews also write (Windows review of #705, 2026-12-02: a numbered reopen passed).
const FINDING_HEAD = String.raw`\*\*finding(?:\s+\d+)?\s*\(builder`;
// In an answer, a line raises a finding when it is a finding form - `**Finding (builder`, or a bold numbered `**F<n>` /
// `**N<n>` anywhere on the line, outside backticks - that does not report itself fixed or non-blocking ("not fixed"
// raises), a FAIL line, or a verdict "changes requested" / "not ok". Delta review of #1049 at 2aefbd32 (Windows
// instance): with the wider openings ('Finding taken', 'All findings taken', 'Author answer') an own **F2** still open, a
// FAIL line or "Verdict: changes requested" passed the merge (R1-R4, R7).
const ANSWER_FINDING_RX = new RegExp(String.raw`^\s*(?:[-*>]\s*)*${FINDING_HEAD}|\*\*[FN]\d+\b`, 'i');
// Judged per numbered finding, not per line ("**F1** fixed; **F2** still open"), and a negated or unfinished "fixed"
// ("not yet fixed", "isn't fixed", "cannot be fixed", "to be fixed", "partly fixed") is open (deep review of e654e413).
const ANSWER_OPEN_RX = /(?:\b(?:not|never|cannot|partly|partially|(?:to|will) be)|n['’]t)(?:\s+(?:yet|be|been|fully|completely|entirely))*\s+fixed\b/i;
const ANSWER_MARKED_RX = { test: (s) => /non-blocking/i.test(s) || (/\bfixed\b/i.test(s) && !ANSWER_OPEN_RX.test(s)) };
const ANSWER_RAISES_RX = { test: (b) => String(b).split(/\r?\n/).some((l) => {
  const t = l.replace(/`[^`]*`/g, '');
  if (/^\s*(?:[-*>|]\s*)*FAIL\b/.test(t)) return true;
  if (/(?:\*\*)?verdict(?:\*\*)?\s*[:—–-]?\s*(?:\*\*)?\s*(?:changes requested|not ok)\b/i.test(t)) return true;
  // an enumeration (**F1**, **F2** and **F3** fixed) is one statement
  return t.replace(/\*\*[FN]\d+\*\*\s*(?:,|and|to|&|\+|\/)\s*(?=\*\*[FN]\d)/gi, '').split(/(?=\*\*[FN]\d+\b)/i).some((s) => ANSWER_FINDING_RX.test(s) && !ANSWER_MARKED_RX.test(s));
}) };
function says(b) {
  const first = b.split(/\r?\n/).map((l) => l.trim()).find((l) => l && !(l.startsWith('<!--') && l.endsWith('-->'))) || '';
  if (ANSWER_RX.test(first)) return ANSWER_RAISES_RX.test(b) ? 'open' : null;
  const v = (VERDICT_RX.exec(b) || [])[1];
  if (v) {
    const w = v.toLowerCase();
    if (w === 'changes requested' || w === 'not ok') return 'open';
    if (w === 'comment') return blockingLine(b) ? 'open' : 'close';
    return 'close';
  }
  if (blockingLine(b)) return 'open';
  return /\bok\b/i.test(first) && !/\b(?:not|no)\b[^.]*\bok\b/i.test(first) ? 'close' : null;
}
function findingOpen(pr, key, t, cmd) {
  if (/#\s*FINDING-CLOSED:\s*\S/.test(cmd)) return 0;
  const mine = new RegExp(`<!--\\s*instance-key:\\s*${key}\\s*-->`, 'i');
  let open = null;
  for (const c of pr.comments || []) {
    const b = String(c.body || '');
    if (!mine.test(b)) continue;
    // a review block at the head (helpers/review-block.cjs) says it in fields: blocking findings or changes-requested
    // open, else it closes - no word of its prose is read
    const blk = RB.trustedIn(c, pr);
    const s = blk ? (blk.findings > 0 || blk.verdict === 'changes-requested' ? 'open' : 'close') : says(b);
    if (s === 'open') open = b;
    else if (s === 'close') open = null;
  }
  if (!open) return 0;
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} - an own finding is still open:\n` +
    '  > ' + (blockingLine(open) || open.split(/\r?\n/).find((l) => ANSWER_RAISES_RX.test(l) || VERDICT_RX.test(l)) || '').trim().slice(0, 200) + '\n' +
    'Close it with a later comment of this instance whose verdict is approve or OK at the head, or, settled elsewhere: ' +
    'add `# FINDING-CLOSED: <where>` to the call.\n' +
    'Why: 2026-10-26, the merge table says open own findings hold the merge; nothing read it.');
  return 2;
}

/**
 * FIFTH CHECK - a review finding AT THIS HEAD, by any instance (port of an instance alpha, 2026-10-27 to 2026-11-17;
 * follow-up item 5): a note that names the current head (`at <sha>`, `at head <sha>`) and carries a finding - an OS
 * FAIL, `**Finding (builder ...)` that is not marked non-blocking, or "recommended before merge" - holds the merge. A
 * new commit moves the head and lifts it (the fix then gets its own look); a note naming no head is not judged. The
 * author's own answer quotes the finding and names the new head - a text with THIS instance's key is no finding.
 * Override: `# FINDING-CLOSED: <where>`.
 */
// The form a review writes a finding in, so this gate can read it (blocking unless marked non-blocking).
const FINDING_FORM_RX = new RegExp(FINDING_HEAD, 'i');
const HEAD_FINDING_RX = new RegExp(String.raw`\b(?:windows|macos|linux) fail\b|${FINDING_HEAD}(?![^)\n]*non-blocking)|recommended before merge(?!, not blocking)`, 'i');
const AT_HEAD_RX = /\bat (?:head )?`?([0-9a-f]{7,40})\b/gi;
function headFindingOpen(pr, key, t, cmd) {
  if (/#\s*FINDING-CLOSED:\s*\S/.test(cmd)) return 0;
  const head = String(pr.headRefOid || '').toLowerCase();
  if (!head) return 0;
  const mine = new RegExp(`instance-key:\\s*${key}\\b`, 'i');
  // the body has no comment author: its block is never trusted (null), only its prose is read
  const items = [{ body: pr.body }, ...(pr.comments || []), ...(pr.reviews || [])];
  const found = items.find((c) => {
    const b = String((c && c.body) || '');
    if (mine.test(b)) return false;
    // a review block at this head, by the login that owns its key, decides by its count of blocking open findings
    const blk = c === items[0] ? null : RB.trustedIn(c, pr);
    if (blk) return blk.findings > 0;
    return HEAD_FINDING_RX.test(b) && [...b.matchAll(AT_HEAD_RX)].some((m) => head.startsWith(m[1].toLowerCase()));
  });
  if (!found) return 0;
  const hit = String(found.body || '');
  console.error(
    `BLOCKED (merge-request-gate): ${t.repo}#${t.nr} - a review finding names the current head \`${head.slice(0, 7)}\`:\n` +
    '  > ' + (hit.split(/\r?\n/).find((l) => HEAD_FINDING_RX.test(l)) || (hit.match(/<!--\s*review:[^>]*-->/) || [''])[0]).trim().slice(0, 200) + '\n' +
    'Fix it with a new commit (the head moves, the finding gets its own look), or, settled elsewhere: ' +
    'add `# FINDING-CLOSED: <where>` to the call.\n' +
    'Why: a finding at the head held the merge only in an instance alpha (2026-10-27); the core read only own findings.');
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

module.exports = { gate, target, targets, mergeTarget, WALK_BUDGET_MS, readPr, viewerLogin, saysOk, textOk, ciNotGreen, findingOpen, asksOs, OS_RX, FINDING_FORM_RX };
