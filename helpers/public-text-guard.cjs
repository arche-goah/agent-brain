#!/usr/bin/env node
/**
 * PreToolUse Hook (Bash): blocks text that names someone from the brain's watch list
 * BEFORE it reaches a public repository — a PR title or body, a comment, a review, a
 * release note, a field sent through `gh api`, or a commit message.
 *
 * WHY: `scripts/staged-names.py` checks the ADDED LINES of a commit, and nothing checked the
 * text that goes out through `gh` or `git commit -m`. Measured 2026-10-10 on the proving
 * instance: 149 texts in a public core repo named people from the brain's own watch list
 * (77 comments, 65 PR titles/bodies, 7 reviews), plus names in 25 commit messages. One
 * comment was caught by the agent five seconds after posting and EDITED — and the edit
 * history kept the names visible, because an edit is not a removal. Hence a gate in front
 * of the write, not a scan after it.
 *
 * WHAT COUNTS: a write subcommand of `gh pr|issue|release`, `gh api` with a field, input
 * file or a writing method, and `git commit`/`git tag` with a message. Scanned: exactly the
 * text that reaches GitHub (publishedText below) — the values of `--title/-t`, `--body/-b`,
 * `--notes/-n`, `--subject`, `-f/-F/--field/--raw-field key=value`, the `gh api` endpoint,
 * `git commit|tag -m/--message`, plus every file handed over (`--body-file`, `--notes-file`,
 * `-F <file>`, `--file`, `--input`, `key=@file`, `$(cat <file>)`). Paths, flags, the working
 * directory, shell comments and the environment are never published and never scanned.
 * A local shell script the command runs (`bash <file>`, `./x.sh`) is read one level deep and its
 * command lines go through the same reading (2026-11-12; see gate() and scriptBodies).
 * Until 2026-10-19 the guard scanned the WHOLE command and masked known path forms: every new
 * form was a new false alarm, and a path-shaped word inside a body was masked, i.e. not
 * checked. A command the parser cannot read to the end (a heredoc, an unbalanced quote) is
 * scanned whole, as before: unsure means stricter. Text that arrives through a
 * shell variable (`--body "$BODY"`) is invisible here — so for a public repo it is REFUSED
 * (write it to a file, pass --body-file): unsure means stricter (2026-10-25). Watch list:
 * `<brain>/.claude/rules/leak-names.json` (`names` + `instances`, whole words,
 * case-insensitive) — the same list staged-names.py reads; the core ships no names — PLUS
 * the people and device ids of the organisation's `parties.json` in the shared-memory repo
 * (`$SHARED_MEMORY_REPO`, default `~/Projects/brain-shared-memory`), since 2026-10-25: a
 * collaborator's brain posted a person's name into the public core through exactly this
 * guard's path (`gh pr comment --body-file`) and nothing refused it; a watch list every
 * brain fills by hand misses the names it never wrote down, parties.json already names
 * every party. legacy_ids stay out (plain words such as a machine class would hit prose).
 *
 * PUBLIC ONLY: names are legitimate in private repos shared by the people they name. The
 * target repo comes from `-R/--repo`, the `repos/<owner>/<repo>` path of `gh api`, or the
 * origin of the repo the command runs in (`git -C <dir>`, else the session cwd). Visibility
 * is read from GitHub once a day per repo and cached in `<brain>/.claude-state/
 * repo-visibility.json`. A repo whose visibility cannot be read is treated as PUBLIC: the
 * gate errs toward silence in public, never toward a leak.
 *
 * INPUT IS READ TO ITS END, never on a timer (see file-guard.cjs for the measured reason).
 * Exit 2 = block. No watch list = allow (nothing to check against), said on stderr.
 * INERT-WITHOUT: .claude/rules/leak-names.json names|instances
 *   (read by scripts/hook-coverage.py: no file or an empty watch list = reported)
 */
const fs = require('fs');
const path = require('path');
const os = require('os');
const { execFileSync } = require('child_process');

// The writing gh subcommands come from the ONE list in published-text.cjs (weak-checks run 2026-11-29, finding 15:
// `gh gist create --public`, `gh repo edit --description` and `gh label create` were no write here).
const { GH_WRITES } = require('./published-text.cjs');
const GH_WRITE_RX = Object.entries(GH_WRITES).map(([sub, verbs]) => new RegExp(`(^|[;&|(]\\s*|\\s)gh(?:\\.exe)?\\s+${sub}\\s+(${verbs.join('|')})\\b`));
const WRITE_RX = [
  ...GH_WRITE_RX,
  /(^|[;&|(]\s*|\s)git\s+(-C\s+(?:"[^"]*"|'[^']*'|\S+)\s+)?(commit|tag)\b[^;&|]*\s(-[a-zA-Z]*m|--message|-F|--file)\b/,
];
// Any commit or tag carries an AUTHOR identity (git config user.name / user.email), message or
// not. Measured 2026-10-10 in a public core repo: 46 commits carried a full real name and a
// private address as author — the message checks above never looked there.
const AUTHOR_RX = /(^|[;&|(]\s*|\s)git\s+(-C\s+("[^"]+"|'[^']+'|\S+)\s+)?(commit|tag)\b/;
const GH_API_RX = /(^|[;&|(]\s*|\s)gh\s+api\b([^;&|]*)/g;
const TTL_MS = 24 * 3600 * 1000;

function brainRoot(input) {
  return process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
}

// The organisation's own list of parties (shared memory, private): person keys and device ids.
// Missing or unreadable = nothing added; the file is the org's, the core ships no names.
function partiesList() {
  const repo = process.env.SHARED_MEMORY_REPO || path.join(os.homedir(), 'Projects', 'brain-shared-memory');
  try {
    const d = JSON.parse(fs.readFileSync(path.join(repo, 'parties.json'), 'utf8'));
    const out = [];
    for (const [person, p] of Object.entries(d.people || {})) {
      out.push(person);
      for (const dev of Object.keys((p && p.devices) || {})) out.push(dev);
    }
    return out.map((n) => String(n).trim().toLowerCase()).filter(Boolean);
  } catch (e) {
    return [];
  }
}

// GitHub logins of the collaborators (`accounts` in the same list, the one leak-scan.py reads): a login is the public
// account every PR shows, and a person name inside a login ("<name>-lights") is no leak of the name - masked before
// matching, as leak-scan does (2026-12-14, Windows MA3 instance: its login holds a watch-list name and every core commit
// of that side was refused as "the commit author").
const AUTHOR_IN_CMD = /(?:--author[=\s]+|-c\s+["']?(?:user|author|committer)\.(?:name|email)=|\bGIT_(?:AUTHOR|COMMITTER)_(?:NAME|EMAIL)=|\$env:GIT_(?:AUTHOR|COMMITTER)_(?:NAME|EMAIL)\s*=\s*)("[^"]*"|'[^']*'|[^\s;&|)]+)/gi;
function accountsOf(root) {
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'leak-names.json'), 'utf8'));
    return (d.accounts || []).map((a) => String(a).trim()).filter(Boolean);
  } catch (e) { // CHECK-OK: no list = no login masked = stricter; a missing watch list is reported by watchList's caller
    return [];
  }
}
// The JS copy of scripts/leak-scan.py mask_accounts(), the one rule (held equal by scripts/test-public-text-guard.sh):
// a login masks only as a whole word; an account equal to a watched name masks nothing (review of #1051).
const maskAccounts = (text, accounts, names = []) => {
  const bare = new Set(names.map((n) => String(n).toLowerCase()));
  return accounts.filter((a) => !bare.has(String(a).toLowerCase())).reduce((t, a) =>
    t.replace(new RegExp(`(?<![\\w-])${a.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?![\\w-])`, 'gi'), '<account>'), String(text));
};

function watchList(root) {
  try {
    const d = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'leak-names.json'), 'utf8'));
    return ['names', 'instances'].flatMap((k) => d[k] || []).map((n) => String(n).trim().toLowerCase()).filter(Boolean);
  } catch (e) {
    return null;
  }
}

// Where a write word sits decides whether it is one. Outside quotes it is a command; inside quotes it is data
// (measured 2026-10-29 on the macOS instance: `git grep -E "heredoc|git tag|gh pr merge"` in a clone with a
// named author was refused as a tag). Except where a shell RUNS the quoted text - `bash -c "…"`, `eval`, `$( )`,
// backticks: there the quoted text is read as a command too (before this, `bash -c "git commit -m x"` passed
// the author check: the anchor wanted whitespace or a separator before `git`, and found a quote).
const { segments } = require('./shell-segments.cjs');
const RUNS_QUOTED = /\b(?:ba|z|da)?sh\s+(?:-\w+\s+)*-[a-z]*c[a-z]*\b|\beval\b|\$\(|`/;
const QUOTED = /"(?:[^"\\]|\\.)*"|'[^']*'/g;

// Each command text as { judge, raw }: `judge` has its quoted parts emptied (what decides whether it is a write),
// `raw` keeps them (where a quoted `git -C "<dir with spaces>"` is read from).
// gh as the command word in any spelling - `"gh"`, `'gh'`, `/opt/homebrew/bin/gh`, `gh.exe` - reads as `gh` (macOS deep
// review of #1043, 2026-12-14: each one was no write here, its post went out unread)
const GH_WORD = /(^|[\s;&|(])(?:"(?:[^"]*[\\/])?gh(?:\.exe)?"|'(?:[^']*[\\/])?gh(?:\.exe)?'|[^\s;&|()'"]*[\\/]gh(?:\.exe)?|gh\.exe)(?=\s)/gi;
const ghWord = (s) => s.replace(GH_WORD, '$1gh');
// A backslash at a line end continues the line: joined first, or a `gh api <endpoint>` with its `-f body=...` on the next line
// falls into two parts and neither is a write (builder's deep review of #1043, 2026-12-17).
function commandParts(text) {
  const cmd = String(text).replace(/\\\r?\n/g, '');
  const outside = segments(cmd).map((s) => ({ judge: ghWord(s).replace(QUOTED, '""').trim(), raw: ghWord(s).trim() }));
  return [...outside, ...ranTexts(cmd).flatMap((t) => segments(t).map((s) => ({ judge: ghWord(s).trim(), raw: ghWord(s).trim() })))];
}
const commandTexts = (cmd) => commandParts(cmd).map((p) => p.judge);

function isWrite(cmd, cwd, ps) {
  const texts = commandTexts(cmd);
  if (texts.some((t) => WRITE_RX.some((rx) => rx.test(t)) || AUTHOR_RX.test(t))) return true;
  // the git calls that carry a text or an author, read by the shared reader from the ONE list below (review of #679,
  // 2026-11-26, Windows: isWrite kept its own regex list - `git notes add -m`, `git merge -m`, `git -c x=y -C <dir>
  // commit`, `git --git-dir=<dir>/.git commit` and `-C a\ b commit` were no write, and `commit-tree` was one only
  // through the regex's `\b`, while the target reader did not count it)
  if (textCalls(cmd, cwd, ps).length) return true;
  // over the command parts as judged (quoted data emptied), not the raw text: a quoted `gh api … -f x` is a probe
  // argument, not a call (2026-11-18, the same 7-of-14 measurement)
  return texts.some(ghApiWrites);
}

// A `gh api` call that writes: a field, an input file or a writing method.
function ghApiWrites(t) {
  for (const m of t.matchAll(GH_API_RX)) {
    const args = m[2];
    if (/\s(-f|-F|--field|--raw-field|--input)\b/.test(args)) return true;
    if (/\s(-X|--method)\s*(POST|PATCH|PUT)\b/i.test(args)) return true;
  }
  return false;
}
// The gh calls of a command that publish (judged with quoted data emptied, raw kept for the target). A gh READ names no
// target (measured 2026-12-13 on the macOS instance: 4 of 13 false refusals took `-R <public repo>` from a `gh pr list`
// in the same command as a private commit, and the agent deleted dated quotes from PRIVATE commits to pass).
const ghWriteParts = (cmd) => commandParts(cmd).filter((p) => GH_WRITE_RX.some((rx) => rx.test(p.judge)) || ghApiWrites(p.judge));
// the ONE literal repo a gh call names itself, read from its tokens as targetRepos reads them (#1048: `-R`/`--repo` in
// every form, a github.com URL, the `gh api` endpoint, `GH_REPO=` before it), else null - a variable, none, or two
function ownRepo(raw) {
  const w = (shellSegments(raw) || []).find((x) => x.some(isGh));
  if (!w) {
    if (/(?:^|\s)(?:-R|--repo)[=\s]*["']?\$/.test(raw)) return null;
    const r = /(?:-R|--repo)(?:[=\s]+|(?=[\w.-]+\/))(["']?)([\w.-]+\/[\w.-]+)\1/.exec(raw) || /\brepos\/([\w.-]+\/[\w.-]+?)(?=\/|\s|$|["'?])/.exec(raw);
    return r ? r[r.length - 1] : null;
  }
  const named = [...new Set(ghCallRepos(w, w.findIndex(isGh), null))];
  return named.length === 1 && named[0] !== '?' ? named[0] : null;
}

function unquote(s) {
  return s.replace(/^(['"])(.*)\1$/, '$2');
}

// A path as the shell sees it: `~` and `$HOME` expand, then it resolves against the cwd.
// Measured 2026-10-18 (Windows instance): `git -C ~/Projects/<private clone> commit …` — the
// guard resolved the literal `~`, found no remote, called the repo "unknown" and blocked a
// private commit; the same gap let a `--body-file ~/<file>` go unread, i.e. unscanned.
// A Git Bash path (`/c/dir/x/f.md`, `/tmp/f.md`) is what the shell sees; node on Windows cannot
// open it. Measured 2026-10-25 on a collaborator's Windows brain: `--body-file /c/<home>/.../x.md`
// holding a person's name passed this guard (unreadable = skipped) and reached the public core;
// the same file as `C:/<home>/.../x.md` was blocked. Drive form is rewritten here; everything
// else that starts with `/` goes through `cygpath -m` when it exists (Git Bash ships it).
// `nativePath` lives in published-text.cjs since 2026-11-12, shared with session-areas.cjs.

function resolveFrom(cwd, p) {
  const home = require('os').homedir();
  const s = nativePath(String(p).replace(/^~(?=$|[\\/])/, home).replace(/^\$HOME(?=$|[\\/])/, home));
  return path.resolve(cwd || '.', s);
}

// Files the command hands over as text. A path the guard cannot read is NOT skipped any more
// (2026-10-25): the shell may well read it (a Git Bash path, a permission the hook lacks), so
// for a public repo an unreadable file is refused — unsure means stricter.
function referencedFiles(cmd) {
  const out = [];
  // An unquoted name ends where the shell ends the word: `-F msg.txt; git push` hands over msg.txt, not `msg.txt;`
  // (2027-01-01, macOS instance: two calls held as a text the guard cannot read, over the semicolon).
  const rxs = [
    /--(?:body-file|notes-file|file|input)[=\s]+("[^"]+"|'[^']+'|[^\s;&|)]+)/g,
    /\s-F\s+("[^"]+"|'[^']+'|[^\s=;&|)]+)(?=[\s;&|)]|$)/g, // git commit -F <file>
    /=@("[^"]+"|'[^']+'|[^\s;&|)]+)/g, // gh api -F key=@file
    /\$\(\s*cat\s+("[^"]+"|'[^']+'|[^)\s]+)\s*\)/g,
  ];
  for (const rx of rxs) for (const m of cmd.matchAll(rx)) out.push(unquote(m[1]));
  return out.filter((f) => f !== '-');
}

const { isGh, ghWrites, shellSegments, publishedText, nativePath, scriptBodies, ranTexts } = require('./published-text.cjs');

function slugFromRemote(dir) {
  try {
    const url = execFileSync('git', ['-C', dir, 'remote', 'get-url', 'origin'],
      { stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).toString().trim();
    const m = /github\.com[:/]([^/]+\/[^/.\s]+?)(?:\.git)?$/.exec(url);
    return m ? m[1] : null;
  } catch (e) {
    return null;
  }
}

// The flags of a gh post whose value is TEXT: a slug or URL there is quoted data, never the target.
const GH_TEXT_FLAGS = new Set(['-b', '--body', '-t', '--title', '-m', '--message', '-n', '--notes', '--subject', '-f',
  '-F', '--field', '--raw-field', '-d', '--description', '--body-file', '--notes-file', '--input']);
const SLUG = /^[\w.-]+\/[\w.-]+$/;
// Flags that are booleans on one gh verb although the same letter takes a value elsewhere (delta review of #1048 at
// 8cef1d5e, Windows instance: `gh pr create -d -R <public>` read `-R` as the value of -d and posted as private).
const GH_BOOL_FLAGS = { 'pr create': ['-d', '--draft', '-f', '--fill'], 'pr merge': ['-m', '--merge', '-d', '--delete-branch'] };
// The value flags of `gh api` that stand before its endpoint (-X POST, -H <hdr>, ...): the endpoint is the first
// positional after `api`, never simply the next word (same review: -X/--method/-H before repos/<public> posted to the cwd).
const GH_API_VALUE_FLAGS = new Set(['-X', '--method', '-H', '--header', '-q', '--jq', '-t', '--template', '--hostname',
  '-p', '--preview', '--cache', '-f', '-F', '--field', '--raw-field', '--input']);
// The repos ONE tokenized gh call names (macOS deep review of #1043, 2026-12-14): `GH_REPO=` before it or exported
// earlier, `-R`/`--repo` in every quoting and attached (`-Ro/r`), a github.com URL as an argument, the endpoint of
// `gh api` (`repos/$R/...` = unknown). Read from the tokens, so a slug inside a --body is no target. Empty = none named.
function ghCallRepos(w, g, env) {
  const out = [];
  // a value as gh reads it: pflag drops a leading '=' (-R=o/r), a [HOST/]OWNER/REPO keeps OWNER/REPO; any other
  // non-empty value is unknown, never "no target" (same review: -R=o/pub and -R github.com/o/pub passed)
  const add = (v) => {
    const s = String(v).replace(/^=/, '').replace(/^(?:https?:\/\/)?(?:www\.)?github\.com\//i, '');
    if (/^\$/.test(s)) out.push('?');
    else if (SLUG.test(s)) out.push(s);
    else if (s) out.push('?');
  };
  const verb = `${w[g + 1]} ${w[g + 2]}`;
  const bools = new Set(GH_BOOL_FLAGS[verb] || []);
  let endpoint = false;
  for (const t of w.slice(0, g)) { const m = /^GH_REPO=(.*)$/.exec(t); if (m) add(m[1]); }
  for (let i = g + 1; i < w.length; i++) {
    const a = String(w[i]);
    if (a === '-R' || a === '--repo') { if (w[i + 1] !== undefined) add(String(w[++i])); continue; }
    let m;
    if ((m = /^(?:--repo=|-R)(.+)$/.exec(a))) { add(m[1]); continue; }
    if (bools.has(a)) continue;
    if (w[g + 1] === 'api' && GH_API_VALUE_FLAGS.has(a)) { i++; continue; }
    // a text flag consumes its value - never a following flag (a boolean of another verb with the same letter)
    if (GH_TEXT_FLAGS.has(a)) { if (w[i + 1] !== undefined && !String(w[i + 1]).startsWith('-')) i++; continue; }
    if (/^--[\w-]+=/.test(a)) continue;
    if ((m = /^https?:\/\/github\.com\/([\w.-]+\/[\w.-]+?)(?:\.git)?(?:[/?#]|$)/.exec(a))) { add(m[1]); continue; }
    if (w[g + 1] === 'api' && i > g + 1 && !endpoint && !a.startsWith('-')) {
      endpoint = true;
      // gh api takes the full URL too; {owner}/{repo} (or :owner/:repo) is gh's own word for the repo it runs in
      if ((m = /^(?:https?:\/\/api\.github\.com)?\/?repos\/([^/\s]+\/[^/\s?]+)/i.exec(a))
        && !/^(?:\{owner\}\/\{repo\}|:owner\/:repo)$/.test(m[1])) add(m[1]);
    }
  }
  if (!out.length && env) add(env);
  return out;
}
// Whether ONE tokenized gh call writes (the tokenized twin of GH_WRITE_RX and ghApiWrites): a subcommand of the one
// GH_WRITES list, or `gh api` with a field, an input file or a writing method. A gh READ names no target (#1043,
// measured 2026-12-13: a `gh pr list -R <public repo>` beside a private commit made the commit a public post).
const GH_API_FIELD = /^(?:-f|-F|--field|--raw-field|--input)(?:=|$)|^-[fF]\S/;
function ghCallWrites(w, g) {
  const sub = w[g + 1];
  if ((GH_WRITES[sub] || []).includes(w[g + 2])) return true;
  if (sub !== 'api') return false;
  const a = w.slice(g + 2).map(String);
  return a.some((t, i) => GH_API_FIELD.test(t)
    || /^(?:-X|--method=?)(?:POST|PATCH|PUT)$/i.test(t)
    || (/^(?:-X|--method)$/.test(t) && /^(?:POST|PATCH|PUT)$/i.test(a[i + 1] || '')));
}
// The folders a command word at `at` of `text` may run in, by the shared reader (git-target.cjs: a probe `git` call put
// in its place). Its start folder stays in where that reader does not follow the shell, or the `cd` may not have run
// here: a variable it cannot expand, a folder that does not exist yet, a subshell, a function or block, `||`, a
// background job, `cd -`, popd.
function dirsAt(text, at, from, ps) {
  const before = text.slice(0, at);
  const c = (require('./git-target.cjs').gitCalls(`${before}\ngit status`, from, ps) || []).pop();
  if (!c || c.unresolved || !fs.existsSync(c.dir)) return [from];
  return /(?:^|[\s;&|])\(|\{\s|\b(?:then|else|do)\b|\|\||(?<![&>])&(?![&>])|\bcd\s+-(?=[\s;&|)]|$)|\bpopd\b/.test(before) ? [c.dir, from] : [c.dir];
}
// `why` (optional): an array the reasons for an unknown target are pushed to, for the refusal (measured 2026-12-13: a
// refusal that said only "a repo whose visibility is unknown" left the agent guessing, and it changed the text).
function targetRepos(cmd, cwd, ps, why = []) {
  const slugs = new Set();
  const unknown = (r) => { slugs.add('?'); if (!why.includes(r)) why.push(r); };
  const atRunTime = 'the -R repo is a shell variable or no OWNER/REPO, chosen at run time';
  const from = cwd || process.cwd();
  const inner = new Set(); // the repos named by posts inside the command: targets more, never instead of a commit's folder
  const bare = new Set(); // the folders of the gh posts that name no repo
  let env = process.env.GH_REPO || null;
  // the command and every text the shell runs inside it (`$( )`, backticks, `sh -c`, eval) - the same texts isWrite and
  // publishedText read: judged a post there, its -R was looked for in the outer words only, and the post counted for the
  // private folder of the session (2026-12-17, second review of #1048: `url=$(gh pr create -R <public> ...)` passed)
  for (const text of [cmd, ...ranTexts(cmd)]) {
  if (text !== cmd && /^\s*cat\s+<</.test(text)) continue; // a heredoc body is data
  const into = text === cmd ? slugs : inner;
  const segs = shellSegments(text) || null;
  if (segs) {
    // the tokenized gh calls (above); a gh call that names no repo posts where it runs (gh's own default), even when
    // another call of the command names one (a slug in a body hid the public clone before)
    for (const w of segs) {
      const ex = w.indexOf('export');
      if (ex >= 0) for (const t of w.slice(ex + 1)) { const m = /^GH_REPO=(.*)$/.exec(t); if (m) env = m[1]; }
      const g = w.findIndex(isGh);
      if (g < 0 || !ghCallWrites(w, g)) continue;
      const named = ghCallRepos(w, g, env);
      named.forEach((s) => { into.add(s); if (s === '?') unknown(atRunTime); });
      const sub = w[g + 1];
      if (!named.length && !(sub === 'gist' || (sub === 'repo' && ['create', 'new', 'edit'].includes(w[g + 2])))) {
        // a text run inside the command starts where the command's own `cd` led
        const starts = text === cmd ? [from] : dirsAt(cmd, cmd.length, from, ps);
        for (const d of starts) for (const x of dirsAt(text, w.spans[0][0], d, ps)) bare.add(x);
      }
    }
  } else {
    // ponytail: an unreadable command keeps the regex reading of before (quoted body text can count as a target there)
    const ghRaw = ghWriteParts(text).map((p) => p.raw).join('\n');   // the writing gh calls only
    for (const m of ghRaw.matchAll(/(?:-R|--repo)(?:[=\s]+|(?=[\w.-]+\/))(["']?)([\w.-]+\/[\w.-]+)\1/g)) into.add(m[2]);
    if (/(?:^|\s)(?:-R|--repo)[=\s]*["']?\$/.test(ghRaw) || /\brepos\/\$/.test(ghRaw) || /\bGH_REPO=/.test(ghRaw)) unknown(atRunTime);
    for (const m of ghRaw.matchAll(/\brepos\/([\w.-]+\/[\w.-]+?)(?=\/|\s|$|["'?])/g)) into.add(m[1]);
  }
  }
  // Targets that are no `-R` (weak-checks run 2026-11-29, finding 15): a gist belongs to no repo and can be public (its
  // visibility is unknown here, so public); `gh repo edit <owner/repo>` names its repo as a word; a new repo is
  // public unless the command says --private/--internal.
  for (const w of shellSegments(cmd) || []) {
    const g = w.findIndex(isGh);
    if (g < 0) continue;
    const sub = w[g + 1];
    const verb = w[g + 2];
    if (sub === 'gist' && GH_WRITES.gist.includes(verb)) unknown('a gist belongs to no repo and can be public');
    if (sub === 'repo' && GH_WRITES.repo.includes(verb)) {
      const pos = w.slice(g + 3).filter((x) => !x.startsWith('-'));
      if (['create', 'new'].includes(verb)) { if (!w.some((x) => /^--(private|internal)$/.test(x))) unknown('a new repo is public unless --private or --internal'); }
      else if (pos[0] && /^[\w.-]+\/[\w.-]+$/.test(pos[0])) slugs.add(pos[0]);
    }
  }
  // a gh post without a repo is one target more, never the only one: the folder of a git call that carries a text is
  // asked below as before (2026-12-17: `cd <public> && git commit -m "<name>" && gh pr create` passed, the session's
  // private folder had become the one target)
  if (!slugs.size && (!(bare.size + inner.size) || textCalls(cmd, cwd, ps).length)) {
    // the shared reader of the git target; measured 2026-11-23: the regex took `-C reader` inside a quoted commit
    // message for `git -C <repo>` and blocked the commit as "visibility unknown".
    // Only a call that publishes text is a target (measured 2026-11-25, macOS instance: a private brain's update
    // script was held as a post to the public core - the first `git -C` was a read in the core submodule, or with
    // the older reader a comment, and the brain's commit author became "a name for a public repo"). The commit's
    // target is the folder the commit runs in.
    for (const c of publishingCalls(cmd, cwd, ps)) {
      // a folder given as a shell variable neither the command nor the environment sets (git-target.cjs `unresolved`):
      // its dir is a guess, `<cwd>/$R` - unknown, said why
      if (c.unresolved) { unknown(`the folder of the git ${c.sub || 'call'} is a shell variable or command output that neither the command nor the environment sets`); continue; }
      const s = slugFromRemote(c.dir);
      // the folder is named by its last part only: a full path can carry a watch-list name into the transcript (review)
      const lacks = `the folder ...${path.sep}${path.basename(c.dir)} of the git ${c.sub || 'call'} has no GitHub origin`;
      if (s) slugs.add(s);
      else if (!why.includes(lacks)) why.push(lacks);
    }
    if (!slugs.size && /(^|\s)gh\s/.test(cmd)) unknown('the gh call names no -R and its folder has no GitHub origin'); // gh without a resolvable repo
  }
  inner.forEach((s) => slugs.add(s));
  for (const d of bare) {
    const own = slugFromRemote(d);
    if (own) slugs.add(own); else unknown('a gh post names no -R, and its folder is not a GitHub clone the guard can name');
  }
  return [...slugs];
}

// The folders of the git calls that publish text (commit and tag carry a message and the author, notes a note, push
// sends them). A text the shell reader cannot read whole (a heredoc, a here-string in a script) is read line by line,
// and a line that stays unreadable (a message running on to the next line) up to the end of its git subcommand -
// before, the whole text fell back to the cwd, and a named commit into a public clone passed from a private folder
// (measured 2026-11-25). What none of that reads keeps the cwd, as before.
// ponytail: line by line drops a `cd` of an earlier line, the call then counts in the cwd.
// ONE list of the git calls that publish, read by isWrite and by the target (review of #679, 2026-11-26): the calls that
// carry a message or the author, and push, which sends them.
const GIT_TEXT_CALLS = ['commit', 'commit-tree', 'tag', 'notes', 'merge'];
const PUBLISHING = [...GIT_TEXT_CALLS, 'push'];
// one plain word, no nested repetition (CodeQL on the first version: exponential backtracking); the shell reader decides
// whether the line up to the word holds a publishing git call
const PUBLISH_WORD = /\b(?:commit-tree|commit|tag|notes|merge|push)\b/g;
// each word re-reads the line up to it: quadratic in the words of one unreadable line (review of #679: 20000 words took
// 8.5 s) - the first ones are read, a line past the cap keeps the cwd, as before this PR
const LINE_WORD_CAP = 32;
function lineCalls(l, cwd, ps) {
  const { gitCalls } = require('./git-target.cjs');
  const all = gitCalls(l, cwd, ps);
  if (all) return all;
  let n = 0;
  for (const m of l.matchAll(PUBLISH_WORD)) {
    if (++n > LINE_WORD_CAP) break;
    const calls = gitCalls(l.slice(0, m.index + m[0].length), cwd, ps) || [];
    if (calls.some((c) => PUBLISHING.includes(c.sub))) return calls;
  }
  return [];
}
function allCalls(cmd, cwd, ps) {
  const { gitCalls } = require('./git-target.cjs');
  return gitCalls(cmd, cwd || process.cwd(), ps) || String(cmd).split('\n').flatMap((l) => lineCalls(l, cwd || process.cwd(), ps));
}
const textCalls = (cmd, cwd, ps) => allCalls(cmd, cwd, ps).filter((c) => GIT_TEXT_CALLS.includes(c.sub));
// Does the call write an object that carries the author? (Windows re-review of #679, 2026-11-28: with merge and notes
// text calls in every mode, `merge --ff-only`, `merge --abort` and `notes list` in a public clone with a named author
// were held, and `tag -l` already was.) Not: a merge that makes no commit (--ff-only, --abort, --quit), a notes read
// (list, show, get-ref; a bare `git notes` lists), a tag read or delete (-l/--list, -d/--delete, -v/--verify, a bare
// `git tag`). `merge --continue` concludes a merge commit and stays.
function createsObject(c) {
  const a = c.args || [];
  const has = (...f) => a.some((w) => f.includes(w) || f.some((x) => x.startsWith('--') && w.startsWith(x + '=')));
  if (c.sub === 'merge') return !has('--ff-only', '--abort', '--quit');
  if (c.sub === 'notes') {
    const verb = a.find((w) => !w.startsWith('-'));
    return !!verb && !['list', 'show', 'get-ref'].includes(verb);
  }
  if (c.sub === 'tag') return a.length > 0 && !has('-l', '--list', '-d', '--delete', '-v', '--verify');
  return true;
}
// A text goes where the call that carries it runs; a push in the same command sends commits made before, which were
// judged when they were made (review of #679, probe 17: `git -C <private> commit -m "<name>"; git -C <public> push`
// was held - the private message judged against the public push). So the push's folder counts only when no call
// in the command carries a text.
function publishingCalls(cmd, cwd, ps) {
  const calls = allCalls(cmd, cwd, ps);
  const of = (subs) => calls.filter((c) => subs.includes(c.sub));
  const text = of(GIT_TEXT_CALLS);
  const pub = text.length ? text : of(['push']);
  return pub.length ? pub : [{ dir: cwd }];
}

function visibility(slug, root) {
  if (slug === '?') return 'unknown';
  const cacheFile = path.join(root, '.claude-state', 'repo-visibility.json');
  let cache = {};
  try { cache = JSON.parse(fs.readFileSync(cacheFile, 'utf8')); } catch (e) { /* first run */ }
  const hit = cache[slug];
  if (hit && Date.now() - hit.at < TTL_MS) return hit.v;
  let v = 'unknown';
  // Fixture seam: a fake gh as a node script. A shell-script `gh` is not executable for
  // node on Windows (no .exe), so the real gh would answer instead (measured in CI).
  const fake = process.env.PUBLIC_TEXT_GUARD_FAKE_GH;
  const [bin, pre] = fake ? [process.execPath, [fake]] : ['gh', []];
  try {
    v = execFileSync(bin, [...pre, 'api', `repos/${slug}`, '--jq', '.visibility'],
      { stdio: ['ignore', 'pipe', 'ignore'], timeout: 6000 }).toString().trim().toLowerCase() || 'unknown';
  } catch (e) { /* offline, no access, no gh: stays unknown */ }
  if (v !== 'unknown') {
    cache[slug] = { v, at: Date.now() };
    try {
      fs.mkdirSync(path.dirname(cacheFile), { recursive: true });
      fs.writeFileSync(cacheFile, JSON.stringify(cache, null, 1) + '\n');
    } catch (e) { /* cache is an optimisation, not a verdict */ }
  }
  return v;
}

// The leak-scan patterns (home path, private IP, MAC, mail address) on the published text — through
// scripts/leak-scan.py itself (`--text --no-tree`), so the patterns and their allow-lists stay in ONE
// place. Measured 2026-10-25 on the Windows instance: a home-path placeholder went into a public PR body;
// the names check passed it, and only the repo's CI leak scan saw it - after it was public. The names stay
// with the check above (the leak-scan root is an empty folder, it reads no watch list here). No python
// that runs the script = allowed, said on stderr: the repo's CI runs the same scan as the last barrier.
const LEAK_CHECKS = new Set(['private_ip', 'mac', 'home_path', 'email']);
function leakPatterns(texts) {
  const body = texts.filter((t) => t.trim()).join('\n');
  if (!body) return [];
  const script = path.join(__dirname, '..', 'scripts', 'leak-scan.py');
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ptg-'));
  const file = path.join(tmp, 'published.txt');
  try {
    fs.writeFileSync(file, body);
    for (const py of process.env.PUBLIC_TEXT_GUARD_PYTHON ? [process.env.PUBLIC_TEXT_GUARD_PYTHON] : ['python3', 'python']) {
      let out;
      try {
        out = execFileSync(py, [script, '--no-tree', '--text', file, '--json', '--root', tmp],
          { stdio: ['ignore', 'pipe', 'ignore'], timeout: 15000 }).toString();
      } catch (e) {
        if (e.status === 1 && e.stdout) out = e.stdout.toString(); // findings = exit 1
        else continue; // not this interpreter
      }
      try { return JSON.parse(out).filter((f) => LEAK_CHECKS.has(f.check)); } catch (e) { continue; }
    }
    console.error('public-text-guard: no python ran scripts/leak-scan.py - leak patterns not checked here (the repo CI still scans)');
    return [];
  } finally {
    try { fs.rmSync(tmp, { recursive: true, force: true }); } catch (e) { /* temp */ }
  }
}

const namesOf = (root) => [...new Set([...(watchList(root) || []), ...partiesList()])];

// A script the command runs but the guard cannot read: refused where an unreadable handed file is
// refused (a public or unknown target, a watch list to check against), free elsewhere. The target is
// what the OUTER command names (its -R, its git -C, else the session folder's origin).
function unreadableScript(input, cmd, cwd, s) {
  const root = brainRoot(input);
  if (!namesOf(root).length) return 0;
  const why = [];
  const repos = targetRepos(cmd, cwd, input.tool_name === 'PowerShell', why);
  const open = repos.filter((r) => !['private', 'internal'].includes(visibility(r, root)));
  if (repos.length && !open.length) return 0;
  console.error(
    `BLOCKED (public-text-guard): the command runs the script ${s.file}, which the guard cannot read (${s.why}),\n` +
    `toward ${targetText(open, why, root)}. A script's gh and git posts are read like the command's own;\n` +
    'unsure means stricter in public. Give the script\'s literal path (on Windows C:/... not /c/...), or post from the command itself.');
  return 2;
}

// The target as the refusal names it: the open repos, and why a target is unknown (measured 2026-12-13, 13 false
// refusals: "a repo whose visibility is unknown" named no reason, and the agent changed private text to pass).
function targetText(open, why, root) {
  const reasons = [...why, ...open.filter((r) => r !== '?' && visibility(r, root) === 'unknown')
    .map((r) => `GitHub gave no visibility for ${r} - offline, no access, or no such repo`)];
  return (open.filter((r) => r !== '?').join(', ') || 'a repo whose visibility is unknown')
    + (reasons.length ? ` [unknown because: ${reasons.join('; ')}]` : '');
}

// The core's own guard fixtures, and only they: `scripts/test-guards.sh` and `scripts/test-public-text-guard.sh` (operator
// 2026-11-18, the second one: "Ja, gleiche Bedingung (Recommended)") in a checkout whose
// `helpers/public-text-guard.cjs` sits beside it. Its gh commands are probe ARGUMENTS against throw-away
// repos (o/lab, o/r) and a fake gh; read as posts they refused every hand run of the fixture on a machine
// with a watch list (2026-11-18, macOS instance, review of #533). Operator, question tool, the same day:
// "Ja, eng begrenzt (Recommended)" - no other script, no other path, every real post still read.
function ownGuardFixture(file, cwd) {
  try {
    const p = fs.realpathSync(path.resolve(cwd || '.', nativePath(String(file))));
    if (!['test-guards.sh', 'test-public-text-guard.sh'].includes(path.basename(p)) || path.basename(path.dirname(p)) !== 'scripts') return false;
    const top = path.join(path.dirname(p), '..');
    if (!fs.existsSync(path.join(top, 'helpers', 'public-text-guard.cjs'))) return false;
    // ...and the checkout is the core repo itself (review of this PR, the Windows instance 2026-11-18: any file of that
    // name passed). Not the running guard's own path: that one lives in the plugin cache, the fixture in a clone.
    const url = execFileSync('git', ['-C', top, 'remote', 'get-url', 'origin'], { stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).toString().trim();
    return /[/:]arche-goah\/agent-brain(\.git)?$/.test(url);
  } catch (e) { return false; }
}

// A gate's test feeds post commands to it as strings. scriptBodies() leaves a fixture out by the core's convention, its name
// and a `covers:` line; one that has only the name is told so (2026-12-23: a brain's own gate test, held twice as a post).
const fixtureHint = (script) => (script && /^(?:test-.+\.sh|test_.+\.py|.+-test\.py)$/.test(String(script).split(/[\\/]/).pop())
  ? '.\nA test that posts nothing says so in its first six lines, `# covers: <the gate it tests>`, and is then not read as posts' : '');

// `script`: set when `input` carries the text of a local script the command runs (scriptBodies,
// published-text.cjs) - its command lines are read as the outer command is, one level deep. Text a
// script composes at run time (`$1`, a variable, `$(printf …)` output) is beyond any reading of its
// source: its literal parts are scanned, a variable in a body or a handed path is not refused there.
function gate(input, script) {
  if (!input || !['Bash', 'PowerShell'].includes(input.tool_name)) return 0;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  const ps = input.tool_name === 'PowerShell';
  const cwd = input.cwd || process.cwd();
  if (!script) {
    for (const s of scriptBodies(cmd, ps, cwd)) {
      if (ownGuardFixture(s.file, cwd)) continue;
      const rc = s.text === null ? unreadableScript(input, cmd, cwd, s)
        : gate(Object.assign({}, input, { tool_input: { command: s.text } }, s.ps ? { tool_name: 'PowerShell' } : {}), s.file);
      if (rc) return rc;
    }
    // Each text is judged against the call that carries it (measured 2026-12-13): a command with two gh posts, each naming
    // its own repo literally and nothing else publishing, is judged post by post - a name in the private post is no text
    // for the public one. Anything else (a gh post without its own repo, a git text call, a push, a command the reader
    // cannot read) keeps the whole-command judgement: unsure means stricter.
    // The posts are cut at the shell reader's own spans, and only when both readers count the same posts: cut at the plain
    // splitter's, a text behind a line break, `$( )` or a quote idiom was in no post and went out unread. A `$` in a post may need
    // an assignment before it: the whole command is judged then (builder's deep review of #1043, 2026-12-17).
    const posts = (shellSegments(cmd, ps) || []).filter((w) => { const g = w.findIndex(isGh); return g >= 0 && ghCallWrites(w, g); })
      .map((w) => ({ raw: cmd.slice(w.spans[0][0], w.spans[w.spans.length - 1][1]) }));
    if (posts.length > 1 && posts.length === ghWriteParts(cmd).length && posts.every((p) => ownRepo(p.raw) && !/\$/.test(p.raw)) && !allCalls(cmd, cwd, ps).some((c) => PUBLISHING.includes(c.sub))) {
      for (const p of posts) {
        const rc = gate(Object.assign({}, input, { tool_input: { command: p.raw } }));
        if (rc) return rc;
      }
      return 0;
    }
  }
  // a script's own comment lines are no commands (an apostrophe in one would open a quote for isWrite)
  if (!isWrite(script ? cmd.replace(/^[ \t]*#.*$/gm, '') : cmd, cwd, ps)) return 0;
  const root = brainRoot(input);
  const names = namesOf(root);
  const accounts = accountsOf(root);
  if (!names.length) {
    console.error('public-text-guard: no watch list (.claude/rules/leak-names.json, parties.json of the shared memory) - nothing checked');
    return 0;
  }
  // `s?`: the German genitive (a file slug `reply-<name>s-...`) is the name too (2026-11-02).
  // Word edges by Unicode letters and digits, text and list in NFC (weak-checks run 2026-11-29, finding 16: `\b` is
  // ASCII-only, so a name ending in a non-ASCII letter - "josé", composed or decomposed - was never found).
  const rx = new RegExp('(?<![\\p{L}\\p{N}\\p{M}_])(' + names.map((n) => n.normalize('NFC').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|') + ')s?(?![\\p{L}\\p{N}\\p{M}_])', 'giu');
  const found = new Map(); // word -> where
  const published = []; // the texts that reach GitHub, for the leak-scan patterns below
  const scan = (text, where, isText = true, masked = accounts) => {
    if (isText) published.push(String(text));
    for (const m of maskAccounts(text, masked, names).normalize('NFC').matchAll(rx)) if (!found.has(m[1].toLowerCase())) found.set(m[1].toLowerCase(), where);
  };
  // An author, from git or named in the command: a private address is no login, also when it starts with one - only the
  // noreply address is masked.
  const scanAuthor = (who, where) => {
    scan(who, where, false);
    for (const m of who.matchAll(/<([^>]*)>|[^\s<>]+@[^\s<>]+/g)) {
      const mail = m[1] === undefined ? m[0] : m[1];
      if (!/@users\.noreply\.github\.com$/i.test(mail)) scan(mail, where, false, []);
    }
  };
  const pub = publishedText(cmd, ps);
  const unreadable = []; // what the guard could not read: a shell variable, a file node cannot open
  const readFiles = (list) => {
    for (const f of list) {
      if (script && /\$\{?[A-Za-z_\d@*#]/.test(f)) continue; // a path the script builds at run time
      try { scan(fs.readFileSync(resolveFrom(cwd, f), 'utf8'), f); } catch (e) { unreadable.push(`file ${f} (cannot be read by the guard)`); }
    }
  };
  if (pub) {
    pub.texts.forEach((t) => scan(t, 'the published text'));
    readFiles(pub.files);
    if (pub.stdin) unreadable.push('text on stdin (--body-file -, -F -, @-)');
    for (const [s, e] of pub.spans) {
      const raw = cmd.slice(s, e);
      const literal = /^'[\s\S]*'$/.test(raw.replace(/^--?[\w-]+=/, ''));
      if (!script && !literal && /\$\{?[A-Za-z_]/.test(raw)) unreadable.push(raw.length > 40 ? raw.slice(0, 40) + '…' : raw);
    }
  } else {
    // Not readable to the end (heredoc, unbalanced quote): scan it whole. Only the home part of
    // a path is masked - where the command runs is not what it publishes.
    scan(cmd.replace(/(\/Users\/|\/home\/|[A-Za-z]:[\\/]+Users[\\/]+)[^\/\\\s"']+/g, '$1<home>'), 'the command, read whole');
    readFiles(referencedFiles(cmd));
  }
  const a = commandParts(cmd).filter((p) => AUTHOR_RX.test(p.judge)).map((p) => AUTHOR_RX.exec(p.raw)).find(Boolean);
  // the author is judged for the calls that write it; the AUTHOR_RX match only where the reader saw no text call at all
  const tcAll = textCalls(cmd, cwd, ps);
  const tc = tcAll.filter(createsObject);
  if (tc.length || (a && !tcAll.length)) {
    const dir = (tc[0] && tc[0].dir) || (a && a[3] ? resolveFrom(cwd, unquote(a[3])) : cwd);
    try {
      const ident = execFileSync('git', ['-C', dir, 'var', 'GIT_AUTHOR_IDENT'],
        { stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).toString().replace(/\s+\d+\s+[+-]\d{4}\s*$/, '');
      const who = 'the commit author - set git config --local user.name/user.email to the account and its noreply address';
      scanAuthor(ident, who);
      // The advice above is already followed when the address is a noreply one: then the login is missing in the list, and
      // the message says that (2026-12-27: a collaborator's clone was right, its brain's list had no `accounts`).
      // Only for text that can be a login: a full name with a space in both fields is a person, not an account.
      const login = (/<(?:\d+\+)?([a-z\d][a-z\d-]*(?:\[bot\])?)@users\.noreply\.github\.com>/i.exec(ident) || [])[1];
      if (login && ident.startsWith(login + ' <') && !accounts.some((x) => x.toLowerCase() === login.toLowerCase())) {
        for (const [w, where] of found) {
          if (where === who) found.set(w, names.includes(login.toLowerCase())
            ? `the commit author - the login "${login}" is itself a word of the watch list, \`accounts\` does not free it`
            : `the commit author - the login "${login}" is missing under \`accounts\` in .claude/rules/leak-names.json; that list is this brain's own decision, only a login that is public anyway belongs there`);
        }
      }
    } catch (e) { /* no identity: git refuses the commit itself */ }
    // ...and an author the command names itself overrides the clone's: --author, -c user.name/user.email, a
    // GIT_AUTHOR_*/GIT_COMMITTER_* prefix or a PowerShell $env: assignment (review of #1051, Windows instance: each
    // passed a named author into a public repo - the guard read only git var). Rebasing over a named committer is not read.
    for (const m of cmd.matchAll(AUTHOR_IN_CMD)) {
      scanAuthor(unquote(m[1]), 'the commit author named in the command - use the account and its noreply address');
    }
  }
  if (!found.size && !unreadable.length && !published.some((t) => t.trim())) return 0;
  const why = [];
  const repos = targetRepos(cmd, cwd, ps, why);
  const open = repos.filter((s) => visibility(s, root) !== 'private' && visibility(s, root) !== 'internal');
  if (repos.length && !open.length) return 0;
  const target = targetText(open, why, root) + (script ? ` (posted by the script ${script})` : '');
  const leaks = found.size || unreadable.length ? [] : leakPatterns(published);
  if (!found.size && !unreadable.length && !leaks.length) return 0;
  if (leaks.length) {
    console.error(
      `BLOCKED (public-text-guard): text for ${target} carries what the core's leak-scan refuses: ` +
      leaks.slice(0, 5).map((l) => `${l.check} "${l.match}"`).join(', ') + '.\n' +
      'A home path, a private address, a MAC or a personal mail address is instance material - write a placeholder\n' +
      '(<home>, the device role, the noreply address). Same patterns as scripts/leak-scan.py, read through it' + (fixtureHint(script) || '.'));
    return 2;
  }
  if (unreadable.length) {
    console.error(
      `BLOCKED (public-text-guard): text for ${target} that the guard cannot read: ${unreadable.join(', ')}.\n` +
      'Unsure means stricter in public. A shell variable: write the text to a file and pass it (--body-file <file>,\n' +
      '-F body=@<file>) or put it literally into the command. A file: give its native absolute path (on Windows\n' +
      'C:/... not /c/...; cygpath -m <file>) and make sure it exists. Watch list: .claude/rules/leak-names.json +\n' +
      'parties.json of the shared memory' + fixtureHint(script));
    return 2;
  }
  const words = [...found].map(([w, where]) => `"${w}" (${where})`).join(', ');
  console.error(
    `BLOCKED (public-text-guard): text for ${target} names someone from the watch list: ${words}.\n` +
    'Public text names no person and no machine id. Say what the party IS: "the operator", "a collaborator",\n' +
    '"the macOS instance", "the Windows instance". Already posted? Delete and re-post - an EDIT keeps the old\n' +
    'text in the edit history. Watch list: .claude/rules/leak-names.json + parties.json of the shared memory' + fixtureHint(script));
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

module.exports = { gate, isWrite, maskAccounts, referencedFiles, targetRepos, publishedText, shellSegments, nativePath, ownGuardFixture };
