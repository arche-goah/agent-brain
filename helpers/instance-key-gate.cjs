#!/usr/bin/env node
/**
 * PreToolUse Hook (Bash): a PR, comment or review an AI posts to GitHub carries its INSTANCE
 * KEY — one line `<!-- instance-key: <key> -->` — or it is not sent.
 *
 * WHY (measured 2026-10-11, and 2026-09-24 before it): one GitHub login can carry several
 * instances — an operator's two machines, a collaborator's three. Every check that decides
 * "is this mine?" by login (scripts/pr-ball.py, scripts/open-items.py) read the other
 * machine's PR and its "OK to merge" as its own and stayed silent; a test fix waited for a
 * second OK nobody was shown until the operator asked on every side. The git author name is
 * configuration, not proof. A key in the posted text is the one mark the readers can rely on
 * (scripts/instance_key.py, which defines the key and the decision rule).
 *
 * THE KEY: first 10 hex digits of sha256("instance-key:" + <instance id>), the id being the
 * first token of SHARED_MEMORY_SELF (process env, else the brain's .claude/settings*.json
 * env block). Opaque: public repos carry no machine id, and this names nobody — so it never
 * collides with helpers/public-text-guard.cjs, which only looks for names.
 *
 * WHAT COUNTS: `gh pr create|comment|review` and `gh issue create|comment`. The key may stand
 * in the command text or in a file it hands over (`--body-file`, `-F`). A review without a
 * body (`gh pr review --approve`) has no place for it — the gate asks for `--body`.
 * Not covered (named limit): `gh api` writes and the web UI; the operator's own hand-written
 * comments carry no key, and the readers count an unkeyed text under our login as ours.
 *
 * COMMIT POINTERS (2026-11-12): a backticked sha that is a local-only commit must be on the remote -
 * push first, then post (pointedShas/localState/apiHas below; fixture seam INSTANCE_KEY_GATE_GH, a
 * node script standing in for gh). Checked with or without a key; a sha no local checkout knows,
 * unreadable, or over the shared API budget = pass with one stderr line.
 *
 * No instance id configured = allow, said on stderr: a brain that has not named itself has
 * no key to give (and its readers keep the old login-only rule). Exit 2 = block.
 * INPUT IS READ TO ITS END, never on a timer (see file-guard.cjs for the measured reason).
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const { invocations } = require('./published-text.cjs');

// The shaped path every hold below points at (audit of the holds 2026-12-14: these holds carried no judgment, only a
// field typed by hand): the writer fills key, level field and risk line by construction.
// quoted: a checkout under a path with a space must paste as one argument (review of #1075)
const WRITER = `The writer fills these fields for you: node "${path.join(__dirname, '..', 'scripts', 'pr-form.cjs').replace(/\\/g, '/')}" ` +
  'body --text <content.md> --out <body.md> --risk-why "..." (PR body with key) | fragment --entry ... --level ... (changelog fragment)';

// Which posts the line RUNS — found among its commands, never in its message text: a commit
// message that quotes the PR command is no post (measured 2026-10-19: such a `git commit` was
// held for a missing key). The regexes stay only for a line the shell parser cannot read to
// the end (heredoc, unbalanced quote): unsure means stricter.
const WRITE_RX = /(^|[;&|(]\s*|\s)gh\s+(pr\s+(create|comment|review)|issue\s+(create|comment))\b/;
const CREATE_RX = /(^|[;&|(]\s*|\s)gh\s+pr\s+create\b/;
// A text the parser cannot read whole is read line by line, the regex only on a line that stays unreadable (measured
// 2026-11-25, macOS instance: one heredoc made a whole core fixture, scripts/test-template-drift.sh, unreadable, and
// its JSON data `"Bash(gh pr create*)"` read as a post - six refused hand runs in 150 transcripts).
function runs(cmd, ps, subs, verbs, rx) {
  const hit = invocations(cmd, ps, 'gh', subs, verbs);
  if (hit !== null) return hit.length > 0;
  // a continued line (`gh \` + `pr comment …`) is one command line here too (review of #680, 2026-11-26)
  return (ps ? String(cmd) : String(cmd).replace(/\\\r?\n/g, ' ')).split('\n').some((l) => {
    const h = invocations(l, ps, 'gh', subs, verbs);
    return h === null ? rx.test(l) : h.length > 0;
  });
}
const posts = (cmd, ps) => runs(cmd, ps, ['pr'], ['create', 'comment', 'review'], WRITE_RX)
  || runs(cmd, ps, ['issue'], ['create', 'comment'], WRITE_RX);
const creates = (cmd, ps) => runs(cmd, ps, ['pr'], ['create'], CREATE_RX);

function unquote(s) {
  return s.replace(/^(['"])(.*)\1$/, '$2');
}

/** The text of a settings file, decoded as scripts/json_file.py does it: one file gives every reader one id (review of #1274). */
function settingsText(file) {
  const b = fs.readFileSync(file);
  const wide = b.length > 1 && (b[0] === 0xff && b[1] === 0xfe ? b : b[0] === 0xfe && b[1] === 0xff ? b.swap16() : null);
  return (wide ? wide.toString('utf16le') : b.toString('utf8')).replace(/^\uFEFF/, '');
}

function selfId(root) {
  let raw = process.env.SHARED_MEMORY_SELF || '';
  if (!raw) {
    for (const name of ['settings.local.json', 'settings.json']) {
      try {
        const env = (JSON.parse(settingsText(path.join(root, '.claude', name))).env) || {};
        if (env.SHARED_MEMORY_SELF) { raw = String(env.SHARED_MEMORY_SELF); break; }
      } catch (e) { /* not there */ }
    }
  }
  return (raw.trim().toLowerCase().split(/[,\s]+/).filter(Boolean)[0]) || '';
}

function keyFor(id) {
  return id ? crypto.createHash('sha256').update('instance-key:' + id, 'utf8').digest('hex').slice(0, 10) : '';
}

function handedFiles(cmd) {
  const out = [];
  for (const rx of [/--body-file[=\s]+("[^"]+"|'[^']+'|\S+)/g, /\s-F\s+("[^"]+"|'[^']+'|[^\s=]+)(?=\s|$)/g]) {
    for (const m of cmd.matchAll(rx)) out.push(unquote(m[1]));
  }
  return out.filter((f) => f !== '-');
}

// The checkout a `gh pr create` opens its PR from: the nearest folder upward with a `.git`.
function checkoutOf(dir) {
  for (let d = path.resolve(dir); ; d = path.dirname(d)) {
    if (fs.existsSync(path.join(d, '.git'))) return d;
    if (path.dirname(d) === d) return null;
  }
}

// Every change declares its level (helpers/change-level.cjs): checked here BEFORE the PR exists,
// not first in CI - a red check found after the post is a PR that already asked for review.
// The PR's checkout is the session folder, or the one an `env -C <dir>` prefix runs gh in. A
// `--repo <owner/name>` that this checkout's origin is not leaves the fragments out of sight:
// measured 2026-11-03 (Windows instance), `gh pr create -R <core> --head <branch>` ran from the
// brain folder, whose checkout has no changelog.d - nothing was found, the PR opened, and the
// CI lint went red on the undeclared level a minute later. Such a create is held, not passed.
// Since 2026-12-19 every remote of the checkout counts, not only origin: a pin PR from a fork clone (origin = the fork,
// upstream = the target) was refused twice as "not that repo", in a repo that has no changelog.d at all.
function levelFindings(cmd, cwd, ps) {
  if (!creates(cmd, ps)) return [];
  const seg = (invocations(cmd, ps) || []).find((t) => t.join(' ').includes('gh pr create')) || [];
  const at = seg[0] === 'env' ? seg.indexOf('-C') : -1;
  // A hook reads the command TEXT, never the shell's expansion (measured 2026-11-06, Windows
  // instance): `env -C "$W/core-post" gh pr create` handed this gate the literal `$W/core-post`,
  // which resolved under the session folder, found the brain's origin and blocked with a level
  // finding although the fragment was fine. Say so instead of judging the wrong checkout.
  if (at >= 0 && /[$%]/.test(seg[at + 1] || '')) {
    return [`the env -C path "${seg[at + 1]}" is a shell variable - a hook reads the command text, ` +
      `not its expansion, so the PR's checkout cannot be found. Write the path literally: env -C <absolute path> gh pr create ...`];
  }
  // the shared reader of where a gh call runs (pr-repo.cjs prCalls: `env -C`, `cd <dir> &&`, `~`, drive form)
  const call = ((require('./pr-repo.cjs').prCalls(cmd, cwd, ps, ['create'])) || [])[0];
  let repo = checkoutOf(call ? call.dir : cwd);
  const r = seg.findIndex((t) => t === '-R' || t === '--repo' || /^--repo=/.test(t));
  const slug = r < 0 ? '' : (seg[r].startsWith('--repo=') ? seg[r].slice(7) : seg[r + 1] || '');
  const h = seg.findIndex((t) => t === '-H' || t === '--head' || /^--head=/.test(t));
  const [, user, branch] = /^(?:([^:]*):)?(.*)$/.exec(h < 0 ? '' : (seg[h].startsWith('--head=') ? seg[h].slice(7) : seg[h + 1] || ''));
  let remote = 'origin';
  if (slug) {
    remote = remoteOf(repo || cwd, slug);
    // Run from a brain, the core is at hand: its worktrees share the branches of the `core/` submodule, so a named branch is
    // read there. 64 of 102 such holds in three weeks on the macOS instance were a core PR with `--head` from the brain
    // folder, and each only wrote `env -C` in front of the same call. A branch the submodule does not know still holds.
    const near = !remote && branch && !user && path.join(repo || cwd, 'core');
    if (near && fs.existsSync(path.join(near, '.git')) && (remote = remoteOf(near, slug))) {
      if (pushedRef(cmd, ps, near, branch, remote) || git(near, ['rev-parse', '-q', '--verify', `refs/remotes/${remote}/${branch}^{commit}`])) repo = near;
      else remote = '';
    }
    if (!remote) {
      return [`gh pr create names --repo ${slug}, but the checkout it runs in (${repo || cwd}) is not that repo - ` +
        `its changelog fragments are out of sight. Run it in the PR's checkout: env -C <that checkout> gh pr create ...`];
    }
  }
  if (!repo) return [];
  // The PR's own fragments only (changedFragments, change-level.cjs); a repo whose base cannot be
  // named keeps the whole-folder check. `--base <branch>` names the base when the PR gives one.
  const lv = require('./change-level.cjs');
  const b = seg.findIndex((t) => t === '-B' || t === '--base' || /^--base=/.test(t));
  const named = b < 0 ? '' : (seg[b].startsWith('--base=') ? seg[b].slice(7) : seg[b + 1] || '');
  // the base is read on the remote the PR goes to: a fork's own main may lag behind it. An unfetched base reads as null
  // in changedFragments, which is the whole-folder check.
  const base = named || remote !== 'origin' ? `${remote}/${named || defaultBranch(repo, remote)}` : '';
  // `--head <branch>` names the PR's branch: where this checkout has it and stands elsewhere, its fragments count, not the
  // checked-out ones. gh opens the PR from the REMOTE branch (Windows review of #1136: the local one was a commit behind
  // the pushed tip), so the remote-tracking ref is read first, the local branch only where there is none (not pushed or
  // fetched yet). `<user>:<branch>` lies on that user's remote of the same repo name, not on the target's.
  // The ref is as old as the last fetch or push here: a hook asks no network, so a branch pushed from another clone is
  // judged by the older state. What this same command pushes first is read before it (pushedRef). The hold names the ref
  // it read; CI checks what the PR carries.
  // A branch this checkout does not know keeps the reading of the checkout.
  const on = user && branch ? remoteOf(repo, `${user}/${require('./pr-repo.cjs').slug(git(repo, ['remote', 'get-url', remote])).split('/')[1]}`) : remote;
  const pushed = branch ? pushedRef(cmd, ps, repo, branch, on) : '';
  for (const ref of branch ? [...(pushed ? [pushed] : []), `refs/remotes/${on}/${branch}`, `refs/heads/${branch}`] : []) {
    const tip = git(repo, ['rev-parse', '-q', '--verify', `${ref}^{commit}`]);
    if (!tip) continue;
    if (tip === git(repo, ['rev-parse', '-q', '--verify', 'HEAD'])) break;
    return lv.checkAt(repo, tip, base).findings.map((f) => `${f} (read at ${ref}${ref.startsWith('refs/remotes/')
      ? ', as last fetched or pushed here - if that is old, fetch or push first, in a command of its own' : ''})`);
  }
  const only = lv.changedFragments(repo, base);
  return lv.check(repo, only === null ? undefined : only).findings;
}

/** What a `git push` in front of the `gh pr create` of the same command puts on <branch> of the remote <on>: the commit of
 *  `<src>:<branch>`, else the local branch; '' = no push from this clone does. Read before the remote-tracking ref, which
 *  still shows the state before that push (deep read of #1136: a new bad fragment passed, a repaired one held; 240 of 2378
 *  calls push first). Only a push that lands there counts: another branch, another remote, a dry run or a push of tags
 *  leaves the PR as it was (Windows review of #1136: five such forms switched the gate to the local branch). */
function pushedRef(cmd, ps, repo, branch, on) {
  const all = invocations(cmd, ps) || [];
  const clone = (dir) => { const c = git(dir, ['rev-parse', '--git-common-dir']); return c && path.resolve(dir, c); };
  let ref = '';
  for (const w of all.slice(0, all.findIndex((t) => t.join(' ').includes('gh pr create')))) {
    let i = w.indexOf('git') + 1, dir = w[0] === 'env' && w[1] === '-C' ? w[2] : repo;
    if (!i) continue;
    for (; /^-/.test(w[i] || ''); i += /^-[Cc]$/.test(w[i]) ? 2 : 1) if (w[i] === '-C') dir = path.resolve(dir, w[i + 1] || '');
    if (w[i] !== 'push' || !clone(dir) || clone(dir) !== clone(repo)) continue;
    const flags = [], words = [];
    let to = '';
    for (let k = i + 1; k < w.length; k++) {
      if (w[k] === '--repo') to = w[++k] || '';
      else if (/^--repo=/.test(w[k])) to = w[k].slice(7);
      else if (/^(-o|--push-option|--receive-pack|--exec)$/.test(w[k])) k++;
      else (/^-/.test(w[k]) ? flags : words).push(w[k]);
    }
    if (flags.some((f) => /^(--dry-run|--delete|-[a-zA-Z]*[nd][a-zA-Z]*)$/.test(f))) continue;
    const cur = git(dir, ['symbolic-ref', '-q', '--short', 'HEAD']);
    const conf = (key) => git(dir, ['config', '--get', key]);
    to = words.shift() || to || (cur && conf(`branch.${cur}.pushRemote`)) || conf('remote.pushDefault') || (cur && conf(`branch.${cur}.remote`)) || 'origin';
    if (flags.includes('--tags') && !words.length) continue;   // tags alone; a refspec beside it is pushed too
    if (to !== on && to !== git(dir, ['remote', 'get-url', '--push', on])) continue;
    const every = flags.some((f) => /^--(all|branches|mirror)$/.test(f));
    const put = (words.length || every ? words : ['HEAD']).map((x) => /^\+?([^:]+)(?::(.+))?$/.exec(x)).filter(Boolean)
      .map(([, src, dst]) => [src, (dst || (/^(HEAD|@)$/.test(src) ? cur : src)).replace(/^refs\/heads\//, '')]).find(([, dst]) => dst === branch);
    if (put || every) ref = (put && git(dir, ['rev-parse', '-q', '--verify', `${put[0]}^{commit}`])) || `refs/heads/${branch}`;
  }
  return ref;
}

/** One line of git output, '' when git says no. */
function git(dir, args) {
  try {
    return require('child_process').execFileSync('git', ['-C', dir, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch (e) { return ''; }  // CHECK-OK: no checkout, no ref = ''; the callers hold or keep the checkout's reading
}

/** The remote's default branch as last fetched (`<remote>/HEAD`), else the one of main and master it has, else main. */
function defaultBranch(dir, remote) {
  const head = git(dir, ['symbolic-ref', '-q', '--short', `refs/remotes/${remote}/HEAD`]).slice(remote.length + 1);
  return head || ['main', 'master'].find((b) => git(dir, ['rev-parse', '-q', '--verify', `refs/remotes/${remote}/${b}`])) || 'main';
}

/** The checkout's remote that is `named` (any form gh takes: owner/name, HOST/owner/name, a URL), origin first; '' when
 * none is. Both sides go through the one address reader, pr-repo.cjs `slug`. */
function remoteOf(dir, named) {
  const { slug } = require('./pr-repo.cjs');
  const want = slug(`/${named}`);
  const hit = git(dir, ['remote', '-v']).split('\n').map((l) => /^(\S+)\t(.+?) \((?:fetch|push)\)/.exec(l))
    .filter((m) => m && want && slug(m[2]) === want).map((m) => m[1]);
  return hit.includes('origin') ? 'origin' : hit[0] || '';
}

// A commit the text points another instance at must be one the remote has (operator approval
// 2026-11-12). Measured 2026-11-12, macOS instance: nine PR comments said "fixed in the merge
// train at `4a560f8`" while that commit was only local; the Windows instance asked the API
// (422 "No commit found") and checked the old head. A pointer = a backticked hex word of 7-40
// characters with a letter and a digit (a plain number or word is no sha); hex inside a URL is
// left to GitHub. Held is only the incident's shape (review 2026-11-13, Windows instance: a 422 also
// comes for another repo's commit and for a backticked 10-hex instance key): the sha is a commit of
// a local checkout (the target repo's, or the cwd's) AND no remote branch of that checkout contains
// it (as of its last fetch) AND `gh api repos/<repo>/commits/<sha>` answers 422. A hex word no
// local checkout knows passes - it is someone else's, or no sha. The API calls share ONE budget
// (API_BUDGET_MS), each call gets what is left, and the first timeout ends the asking: the hook's
// own 10 s timeout blocks (`onFailure: block`), so a hanging network must never reach it.
// Anything else unreadable passes with one stderr line.
const API_BUDGET_MS = 3000;
function pointedShas(text) {
  const out = new Set();
  for (const m of String(text).replace(/https?:\/\/\S+/g, ' ').matchAll(/`([0-9a-f]{7,40})`/g)) {
    if (/[a-f]/.test(m[1]) && /[0-9]/.test(m[1])) out.add(m[1]);
  }
  return [...out];
}

function targetRepo(cmd, ps, cwd) {
  const url = /github\.com\/([\w.-]+\/[\w.-]+)\/(?:pull|issues)\/\d+/.exec(cmd);
  const seg = (invocations(cmd, ps, 'gh') || []).find((t) => ['pr', 'issue'].includes(t[1])) || [];
  const r = seg.findIndex((t) => t === '-R' || t === '--repo' || /^--repo=/.test(t));
  const named = r < 0 ? '' : (seg[r].startsWith('--repo=') ? seg[r].slice(7) : seg[r + 1] || '');
  const co = checkoutOf(cwd);
  let origin = '';
  try {
    origin = require('child_process').execFileSync('git', ['-C', co || cwd, 'remote', 'get-url', 'origin'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch (e) { /* no checkout */ }
  const own = (/github\.com[:/]([\w.-]+\/[\w.-]+?)(?:\.git)?\s*$/.exec(origin) || [])[1] || '';
  // `-R HOST/OWNER/REPO` is gh's long form: the last two parts are the repo
  const repo = (named.split('/').slice(-2).join('/') || (url && url[1]) || own).toLowerCase();
  return { repo, checkout: co && repo && own.toLowerCase() === repo ? co : null, local: co };
}

// 'remote' = a remote branch of the checkout holds it · 'local' = a commit only this checkout has ·
// 'unknown' = no commit of this checkout (another repo's sha, an instance key, a word).
function localState(sha, checkout) {
  const { execFileSync } = require('child_process');
  const opt = { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] };
  try { execFileSync('git', ['-C', checkout, 'cat-file', '-e', `${sha}^{commit}`], opt); } catch (e) { return 'unknown'; }
  try {
    if (execFileSync('git', ['-C', checkout, 'branch', '-r', '--contains', sha], opt).trim()) return 'remote';
  } catch (e) { /* unreadable: treat as local, the API decides */ }
  return 'local';
}

// The submodules of a checkout whose URL is the target repo (#514 review, 2026-11-17): a brain posts to the core
// from its own root, where `origin` is the brain - the core's commits live in the submodule `core/`, so a local-only
// core commit read as "not ours" and passed unchecked. Read from .gitmodules; none or unreadable = [].
function submodulesOf(checkout, repo) {
  if (!checkout || !repo) return [];
  const { execFileSync } = require('child_process');
  let out = '';
  try {
    out = execFileSync('git', ['-C', checkout, 'config', '-f', '.gitmodules', '--get-regexp', '^submodule\\..*\\.(url|path)$'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch (e) { return []; }
  const subs = {};
  for (const line of out.split('\n')) {
    const m = /^submodule\.(.+)\.(url|path) (.+)$/.exec(line.trim());
    if (m) (subs[m[1]] = subs[m[1]] || {})[m[2]] = m[3];
  }
  const want = repo.toLowerCase();
  return Object.values(subs)
    .filter((s) => s.url && s.path && ((/github\.com[:/]([\w.-]+\/[\w.-]+?)(?:\.git)?$/.exec(s.url) || [])[1] || '').toLowerCase() === want)
    .map((s) => require('path').join(checkout, s.path));
}

// true = on the remote, false = the API answers 422, null = unreadable, 'timeout' = budget spent.
function apiHas(sha, repo, ms) {
  const { execFileSync } = require('child_process');
  const fake = process.env.INSTANCE_KEY_GATE_GH;
  const args = ['api', `repos/${repo}/commits/${sha}`, '--jq', '.sha'];
  try {
    execFileSync(fake ? process.execPath : 'gh', fake ? [fake, ...args] : args,
      { encoding: 'utf8', timeout: ms, killSignal: 'SIGKILL', stdio: ['ignore', 'pipe', 'pipe'] });
    return true;
  } catch (e) {
    if (e.code === 'ETIMEDOUT' || e.signal) return 'timeout';
    const said = `${e.stdout || ''}${e.stderr || ''}`;
    if (/No commit found|HTTP 422/i.test(said)) return false;
    return null;
  }
}

function unpushed(cmd, ps, cwd, files, pub) {
  // pub: the gate's own published-text reading; its handed files arrive already read (nativePath, OS-19)
  const shas = pointedShas((pub ? pub.texts.join('\n') : cmd) + '\n' + files.join('\n'));
  if (!shas.length) return [];
  const { repo, checkout, local } = targetRepo(cmd, ps, cwd);
  if (!repo) {
    console.error(`instance-key-gate: no target repo found, commit pointers ${shas.join(', ')} not checked`);
    return [];
  }
  const checkouts = [...new Set([checkout, local, ...submodulesOf(local, repo)].filter(Boolean))];
  const missing = [];
  const end = Date.now() + API_BUDGET_MS;
  for (const sha of shas) {
    const states = checkouts.map((c) => localState(sha, c));
    if (states.includes('remote') || !states.includes('local')) continue; // pushed, or not ours
    const left = end - Date.now();
    const on = left > 0 ? apiHas(sha, repo, left) : 'timeout';
    if (on === false) missing.push(sha);
    else if (on === null) console.error(`instance-key-gate: ${repo} not readable for ${sha} (no network?) - not checked`);
    else if (on === 'timeout') {
      console.error(`instance-key-gate: ${repo} did not answer within ${API_BUDGET_MS} ms - commit pointers from ${sha} on not checked`);
      break;
    }
  }
  return missing;
}

function shaVerdict(cmd, ps, cwd, files, pub) {
  const missing = unpushed(cmd, ps, cwd, files, pub);
  if (!missing.length) return 0;
  console.error(`BLOCKED (instance-key-gate, commit pointer): this text points at ${missing.map((s) => '`' + s + '`').join(', ')}, ` +
    'which the remote does not have.\nPush first, then post. Another instance that reads the text asks GitHub for the commit ' +
    'and gets "No commit found" (measured 2026-11-12: it checked the old head instead).');
  return 2;
}

// `script`: set when `input` carries the text of a local script the command runs (scriptBodies,
// published-text.cjs, 2026-11-12: posts made inside `bash <file>` went out unread). Its posts need
// the key like the command's own; a script that cannot be read passes (as an unreadable handed file
// does here), a body or handed path the script composes at run time passes too - its key is not in
// the source. The change-level check stays with the outer command: a script may change folder first.
function gate(input, script) {
  if (!input || !['Bash', 'PowerShell'].includes(input.tool_name)) return 0;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  const ps = input.tool_name === 'PowerShell';
  if (!script) {
    const { scriptBodies } = require('./published-text.cjs');
    for (const s of scriptBodies(cmd, ps, input.cwd || process.cwd())) {
      // the core's own guard fixtures post only to throw-away repos through a fake gh - the one exception
      // public-text-guard makes (#614), read from there (measured 2026-11-25, macOS instance: a hand run of
      // scripts/test-public-text-guard.sh passed that guard and was refused here)
      if (require('./public-text-guard.cjs').ownGuardFixture(s.file, input.cwd || process.cwd())) continue;
      // a .ps1 is read as PowerShell (published-text.cjs, `ps`)
      const rc = s.text === null ? 0 : gate(Object.assign({}, input, { tool_input: { command: s.text } },
        s.ps ? { tool_name: 'PowerShell' } : {}), s.file);
      if (rc) return rc;
    }
  }
  // a script's own comment lines are no commands, as public-text-guard reads them (review of #680, 2026-11-26, Windows:
  // scripts/test-content-review-gate.sh was refused by hand - a backticked `env -C <clone> gh pr create` in a comment
  // read as a command substitution)
  if (!posts(script ? cmd.replace(/^[ \t]*#.*$/gm, '') : cmd, ps)) return 0;
  const lv = script ? [] : levelFindings(cmd, input.cwd || process.cwd(), ps);
  if (lv.length) {
    console.error('BLOCKED (instance-key-gate, change level): a changelog fragment of this PR does not declare its level.\n' +
      lv.map((f) => '  ' + f).join('\n') + '\n' +
      'Write in the fragment, next to (test: …): (level: <symptom|reader|writer|design>; higher: <level> — <why not> | none;\n' +
      'debt: <what stays open> | none). Four questions: which levels did you see, which did you build, why not the\n' +
      'higher one, what stays open? Check: node helpers/change-level.cjs check\n' + WRITER);
    return 2;
  }
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const key = keyFor(selfId(root));
  const mark = `<!-- instance-key: ${key} -->`;
  const cwd = input.cwd || process.cwd();
  // the command without its shell comments, which are never posted (Windows review of #1136); unreadable = the whole line
  const segs = invocations(cmd, ps);
  let text = segs ? segs.map((w) => w.join(' ')).join('\n') : cmd;
  const read = [];
  const unread = [];
  const pub = require('./published-text.cjs').publishedText(cmd, ps);
  // A relative --body-file is read where the gh call runs: after `cd <dir> &&` or `env -C <dir>`, not in the hook's
  // cwd (measured 2026-12-06 on the macOS instance: `cd <worktree> && gh pr create ... --body-file ../body.md` was
  // held as 'no instance key' although the file carried it; the absolute path passed).
  const calls = require('./pr-repo.cjs').prCalls(cmd, cwd, ps, ['create', 'comment', 'edit', 'review', 'merge', 'close', 'reopen', 'ready']) || [];
  const base = calls.length ? calls[0].dir : cwd;
  for (const f of pub ? pub.files : handedFiles(cmd)) {
    // `~` expands as the shell does it: a `--body-file ~/<file>` that stays unread hides its key (2026-10-18).
    // A Git Bash path (`/c/...`, `/tmp/...`) is what the shell sees; node on Windows cannot open it, so
    // the key in it went unseen and the post was blocked (measured 2026-10-14, Windows instance) - the
    // same translation public-text-guard.cjs uses.
    const v = require('./published-text.cjs').expandVars(f, cmd);
    if (v === null) { unread.push(f); continue; }
    const p = require('./public-text-guard.cjs').nativePath(v.replace(/^~(?=$|[\\/])/, require('os').homedir()));
    try { read.push(fs.readFileSync(path.resolve(base, p), 'utf8')); } catch (e) { /* the write fails on it too */ }
  }
  text += read.map((t) => '\n' + t).join('');
  if (!key) {
    console.error('instance-key-gate: SHARED_MEMORY_SELF unset - this instance has no key, key not checked');
    return shaVerdict(cmd, ps, cwd, read, pub);
  }
  // A key of another instance in our own text (measured 2026-12-07, macOS instance on grandma3-suite #260: a review
  // drafted with the Windows instance's key, copied from its comment; with our key added it would have passed, and the
  // readers would have counted the text for whichever key they met first). A post carries this instance's key only.
  const foreign = [...new Set([...text.matchAll(/<!--\s*instance-key:\s*([0-9a-f]+)\s*-->/gi)].map((m) => m[1].toLowerCase()))]
    .filter((k) => k !== key);
  if (foreign.length) {
    console.error(`BLOCKED (instance-key-gate): this GitHub text carries the instance key of another instance (${foreign.join(', ')}).\n` +
      `This instance's key is ${key}; a post carries only that one:\n  ${mark}\n` +
      'A key copied from someone else\'s comment makes the readers (pr-ball.py, open-items.py) count your text as theirs.\n' +
      'Remove the other key - quote their words without it.');
    return 2;
  }
  if (new RegExp(`<!--\\s*instance-key:\\s*${key}\\s*-->`, 'i').test(text)) return shaVerdict(cmd, ps, cwd, read, pub);
  if (script && pub && (unread.length || pub.spans.some(([s, e]) => /\$/.test(cmd.slice(s, e).replace(/^--?[\w-]+=/, '').replace(/^'[\s\S]*'$/, ''))))) {
    console.error(`instance-key-gate: the script ${script} composes its post at run time - the key is not checked there`);
    return 0;
  }
  const noBody = /\bgh\s+pr\s+review\b/.test(cmd) && !/--body(-file)?\b|\s-b\s|\s-F\s/.test(cmd);
  console.error(
    `BLOCKED (instance-key-gate): this GitHub text${script ? ` (posted by the script ${script})` : ''} carries no instance key. Add this line to its body:\n  ${mark}\n` +
    (unread.length ? `A handed file names a variable this gate cannot resolve (${unread.join(', ')}) - write the path out.\n` : '') +
    (noBody ? 'A review without a body has no place for it - add --body "<one line> ' + mark + '".\n' : '') +
    'Why: several instances can post under one GitHub login; the readers that decide whose move a PR\n' +
    'is (pr-ball.py, open-items.py) tell them apart only by this key. It is a hash and names nobody.\n' + WRITER);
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

module.exports = { gate, keyFor, selfId, handedFiles, pointedShas };
