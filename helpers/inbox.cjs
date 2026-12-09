#!/usr/bin/env node
/**
 * The collaboration inbox: every event the collaboration watch logs becomes an item that is READ IN FULL, then
 * TRIAGED (priority + action, or "none" with a reason), then worked to DONE. A Stop check holds the turn while an
 * item is unread or untriaged.
 *
 * WHY (operator order 2026-12-02, after 23 reviews of the other instance lay unread for hours: the watch delivered
 * them as one burst, the notification was cut after its head, and the session worked only what it saw): "every
 * memory entry, comment, PR, review is read in full, then prioritised and worked in a structured way - that needs
 * binding mechanics". A watch that reports is not a watch that is read; this makes the reading the recorded step.
 *
 * Source: the watch's own log, `<root>/.claude-state/collab-watch/events.log` (every line any session was told),
 * read from a byte cursor, so nothing the watch saw can be skipped. Items:
 *   COMMENT <repo> <url#issuecomment-N>  -> c:<N>             read: the comment body (gh api)
 *   PR <repo> #n / MERGED <repo> #n       -> pr:<repo>#<n>     read: title, body, files (gh pr view)
 *   PUSH <repo> #n ... new head <sha>     -> push:<repo>#<n>@<sha>   read: the commits of the PR (gh pr view)
 *   CI-RED <repo> ... <run url>           -> ci:<url>          read: the failed log lines (gh run view)
 *   shared-memory inbox "¶ <path>" and FOUND file lists -> sm:<path>   read: the file from the shared-memory clone
 * NOTE / SESSIONS / OVERLAP / ERROR lines are watch state, not items.
 * The first run starts at the log's end (its history was reported by the watch already); a log emptied and regrown
 * in place is read from its start again (the bytes before the cursor identify it); items are kept once, by id.
 *
 * Frequency design: every turn end in a brain that has a watch log, no quiet period, on purpose - the case it exists
 * for is an event that arrived in a burst nobody looked at, and a quiet period would let exactly that turn end. What
 * keeps it cheap: only lines after the cursor are new (measured on Windows 2026-12-09: 86 ms with 5000 logged pushes);
 * the first run takes no history in; own posts, own PRs and pushes to them are done on read; one `read --all` plus
 * one triage sentence per item ends the hold, and `triage <id> none "<why>"` is the way out for an item that needs
 * nothing. Not a sub-agent check (no `subagent` key in the template row): the session that armed the watch triages.
 *
 * Next to `delivered-read-gate.cjs` (Stop check UNREAD): that gate holds a shared-memory fact file DELIVERED into
 * this turn (an inbox line in the transcript) and not opened in the same turn; this inbox holds what the watch LOGGED
 * across turns, including entries a cut notification never delivered. Both mean "delivered is not read". A
 * `read sm:<path>` here prints the file whole by a command that names its file name, the form UNREAD counts as read.
 *
 * CLI (state `<root>/.claude-state/inbox.json`; root = $CLAUDE_PROJECT_DIR or the working directory):
 *   node inbox.cjs ingest                     take the log's new lines in
 *   node inbox.cjs read <id>... | --all       print every unread item IN FULL and record the read (chars, sha256);
 *                                             an item carrying this instance's key is done as "own post"
 *   node inbox.cjs triage <id> P1|P2|P3 "<action>"   after the read: priority and what is done
 *   node inbox.cjs triage <id> none "<why>"   after the read: nothing to do, with the reason (done)
 *   node inbox.cjs done <id> "<how>"          the action is carried out
 *   node inbox.cjs list                       open items by priority - the worklist
 *   node inbox.cjs status                     counts
 *   node inbox.cjs --stop                     Stop check: block while an item is unread or untriaged
 * Env: INBOX_EVENTS (log path), INBOX_SM_REPO (shared-memory clone; default from .claude/rules/collab-watch.json),
 * INBOX_GH (gh binary, fixtures), SHARED_MEMORY_SELF (instance id -> own key).
 */
'use strict';
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');
const { execFileSync } = require('child_process');

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const STATE = path.join(ROOT, '.claude-state', 'inbox.json');
const EVENTS = process.env.INBOX_EVENTS || path.join(ROOT, '.claude-state', 'collab-watch', 'events.log');
const GH = process.env.INBOX_GH || 'gh';
const PRIOS = ['P1', 'P2', 'P3'];

// The state is kept, never silently reset (Windows review of #739, 2026-12-09: a corrupt inbox.json read as an empty
// one, the Stop check restarted from cursor 0 and overwrote all earlier triage). Missing = a new inbox (null); a file
// that is not a state throws, names itself and stays as it is.
function load() {
  let t;
  try { t = fs.readFileSync(STATE, 'utf8'); } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw e;
  }
  let s;
  try { s = JSON.parse(t.charCodeAt(0) === 0xFEFF ? t.slice(1) : t); } catch (e) {   // a BOM is no broken file
    throw new Error(`the inbox state ${STATE} is not valid JSON (${e.message}); it is kept as it is - repair it or move it aside`);
  }
  if (!s || typeof s !== 'object' || !Number.isInteger(s.cursor) || !s.items || typeof s.items !== 'object') {
    throw new Error(`the inbox state ${STATE} has no cursor and items; it is kept as it is - repair it or move it aside`);
  }
  return s;
}
// Written to a temp file and renamed: a torn write never leaves half a state.
function save(s) {
  fs.mkdirSync(path.dirname(STATE), { recursive: true });
  const tmp = `${STATE}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(s, null, 1) + '\n');
  fs.renameSync(tmp, STATE);
}
// Two sessions on one working copy (core working rule #12) both load-modify-save this file at their turn ends: the
// change runs under a lock file, so one session's triage is never overwritten by the other's. A lock older than
// LOCK_STALE_MS is a crashed holder and is taken over; a fresh one is waited for, then named.
const LOCK = STATE + '.lock';
const LOCK_STALE_MS = 30000;
function withLock(fn) {
  fs.mkdirSync(path.dirname(STATE), { recursive: true });
  const until = Date.now() + 3000;
  for (;;) {
    try { fs.closeSync(fs.openSync(LOCK, 'wx')); break; } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      let age = 0;
      try { age = Date.now() - fs.statSync(LOCK).mtimeMs; } catch (_) { continue; }
      if (age > LOCK_STALE_MS) { fs.rmSync(LOCK, { force: true }); continue; }
      if (Date.now() > until) throw new Error(`the inbox is locked by another session (${LOCK}); a lock older than ${LOCK_STALE_MS / 1000} s is taken over`);
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 50);
    }
  }
  try { return fn(); } finally { fs.rmSync(LOCK, { force: true }); }
}
/** Load (a new inbox when none exists), change, save - under the lock. */
function update(fn) {
  return withLock(() => {
    const s = load() || { cursor: null, items: {} };
    const r = fn(s);
    save(s);
    return r;
  });
}

function smRepo() {
  if (process.env.INBOX_SM_REPO) return process.env.INBOX_SM_REPO;
  try {
    const c = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude', 'rules', 'collab-watch.json'), 'utf8'));
    const r = c.shared_memory && c.shared_memory.repo;
    return r ? r.replace(/^~(?=$|[\\/])/, os.homedir()) : '';
  } catch (e) { return ''; }
}

const SM_SKIP = /(^|\/)(INDEX|LOG|OPEN|README)\.md$/;
/** The items one log line names (pure: fixtures call it). */
function itemsOf(line) {
  const out = [];
  let m;
  if ((m = /^COMMENT (\S+) (\S+#issuecomment-(\d+))/.exec(line))) out.push({ id: `c:${m[3]}`, kind: 'comment', repo: m[1], url: m[2] });
  // an inline review comment (design review 2026-12-03: the watch emits them, the inbox took none in)
  else if ((m = /^COMMENT (\S+) (\S+#discussion_r(\d+))/.exec(line))) out.push({ id: `rc:${m[3]}`, kind: 'review-comment', repo: m[1], url: m[2] });
  // a review object without an inline comment (approve, changes requested), from the watch's REVIEW kind
  else if ((m = /^REVIEW (\S+) (\S+\/pull\/(\d+)#pullrequestreview-(\d+))/.exec(line))) out.push({ id: `rv:${m[4]}`, kind: 'review', repo: m[1], url: m[2], n: m[3] });
  else if ((m = /^(?:PR|MERGED|READY) (\S+) #(\d+)/.exec(line))) out.push({ id: `pr:${m[1]}#${m[2]}`, kind: 'pr', repo: m[1], n: m[2] });
  else if ((m = /^PUSH (\S+) #(\d+):.*new head ([0-9a-f]{7,40})/.exec(line))) out.push({ id: `push:${m[1]}#${m[2]}@${m[3]}`, kind: 'push', repo: m[1], n: m[2] });
  else if ((m = /^CI-RED (\S+) .*?(https:\/\/\S+\/runs\/\d+)/.exec(line))) out.push({ id: `ci:${m[2]}`, kind: 'ci', repo: m[1], url: m[2] });
  else if ((m = /^FOUND: .*? — (.+)$/.exec(line))) {
    for (const f of m[1].split(/,\s*/)) if (/\.md$/.test(f.trim()) && !SM_SKIP.test(f.trim())) out.push({ id: `sm:${f.trim()}`, kind: 'sm', path: f.trim() });
  }
  if ((m = /¶\s*(\S+\.md)/.exec(line)) && !SM_SKIP.test(m[1])) out.push({ id: `sm:${m[1]}`, kind: 'sm', path: m[1] });
  return out;
}

// The bytes just before the cursor identify the log the cursor belongs to. The watch empties events.log in place at
// arming (`: > events.log` above 1 MB: same file, same first line "NOTE: ... armed"), and a log regrown past the old
// cursor before the next turn end had its first lines skipped for good (Windows review of #739, 2026-12-09). A
// mismatch reads the log from its start; items already known are kept once (by id).
const markAt = (buf, at) => crypto.createHash('sha256').update(buf.subarray(Math.max(0, at - 256), at)).digest('hex').slice(0, 16);

function ingest(s) {
  let buf;
  try { buf = fs.readFileSync(EVENTS); } catch (e) {
    if (s.cursor === null) s.cursor = 0;   // an inbox before its log: the log is new from its first line on
    return 0;
  }
  if (s.cursor === null) {
    // The first run starts at the log's end (review of #739: the whole history - up to 1 MB - became unread items
    // before any turn could end). What the watch logged before the inbox existed was reported by the watch itself.
    s.cursor = buf.lastIndexOf(10) + 1;
    s.mark = markAt(buf, s.cursor);
    s.since = new Date().toISOString();
    return 0;
  }
  if (s.cursor > buf.length || (s.cursor > 0 && s.mark && markAt(buf, s.cursor) !== s.mark)) s.cursor = 0;   // replaced or regrown
  const text = buf.slice(s.cursor).toString('utf8');
  const cut = text.lastIndexOf('\n') + 1;    // a half-written last line waits for the next call
  let n = 0;
  for (const line of text.slice(0, cut).split('\n')) {
    for (const it of itemsOf(line.replace(/^\s*-\s*/, '').trim())) {
      if (s.items[it.id]) continue;
      s.items[it.id] = { ...it, line: line.trim().slice(0, 300), status: 'unread', seen: new Date().toISOString() };
      n++;
    }
  }
  s.cursor += Buffer.byteLength(text.slice(0, cut), 'utf8');
  s.mark = markAt(buf, s.cursor);
  return n;
}

// A .cmd launcher (a fixture's gh on Windows) runs only through the shell since Node's 2024 spawn fix.
function gh(args) {
  return execFileSync(GH, args, { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'pipe'], shell: /\.cmd$/i.test(GH) });
}

function fullText(it) {
  if (it.kind === 'comment' || it.kind === 'review-comment') {
    const ep = it.kind === 'comment' ? `issues/comments/${it.id.slice(2)}` : `pulls/comments/${it.id.slice(3)}`;
    const d = JSON.parse(gh(['api', `repos/${it.repo}/${ep}`]));
    const where = d.path ? `\n(on ${d.path}${d.line ? `:${d.line}` : ''})` : '';
    return `${d.user && d.user.login} ${d.created_at} ${d.html_url}${where}\n\n${d.body || ''}`;
  }
  if (it.kind === 'review') {
    const d = JSON.parse(gh(['api', `repos/${it.repo}/pulls/${it.n}/reviews/${it.id.slice(3)}`]));
    return `${d.user && d.user.login} ${d.submitted_at} ${d.state} ${d.html_url}\n\n${d.body || ''}`;
  }
  if (it.kind === 'pr' || it.kind === 'push') {
    // a push carries its PR's body too: the instance key there says whose PR it is
    const fields = it.kind === 'pr' ? 'number,title,state,author,headRefOid,body,files' : 'number,title,headRefOid,body,commits';
    return gh(['pr', 'view', it.n, '-R', it.repo, '--json', fields]);
  }
  if (it.kind === 'ci') return gh(['run', 'view', it.url.replace(/.*\/runs\//, ''), '-R', it.repo, '--log-failed']);
  if (it.kind === 'sm') {
    const repo = smRepo();
    if (!repo) throw new Error('no shared-memory clone known (INBOX_SM_REPO or .claude/rules/collab-watch.json)');
    return fs.readFileSync(path.join(repo, it.path), 'utf8');
  }
  throw new Error(`unknown kind ${it.kind}`);
}

function ownKey() {
  const id = (process.env.SHARED_MEMORY_SELF || '').trim().toLowerCase().split(/[,\s]+/)[0];
  return id ? crypto.createHash('sha256').update('instance-key:' + id).digest('hex').slice(0, 10) : '';
}

// The gh calls run outside the lock (a read of many items takes long); `read` returns what to record, `applyRead`
// records it in the state loaded under the lock.
function read(s, ids) {
  let rc = 0;
  const got = [];
  for (const id of ids) {
    const it = s.items[id];
    if (!it) { console.log(`=== ${id}: no such item`); rc = 1; continue; }
    let text;
    try { text = fullText(it); } catch (e) {
      console.log(`=== ${id}: NOT READ - ${String(e.message || e).split('\n')[0]}`); rc = 1; continue;
    }
    console.log(`=== ${id} (${it.kind}) - ${it.line.slice(0, 160)}\n${text}\n=== end of ${id}`);
    got.push([id, text]);
  }
  return { rc, got };
}
function applyRead(s, got) {
  const key = ownKey();
  for (const [id, text] of got) {
    const it = s.items[id];
    if (!it) continue;
    it.read = { at: new Date().toISOString(), chars: text.length, sha: crypto.createHash('sha256').update(text).digest('hex').slice(0, 12) };
    it.suggest = suggestPrio(it, text);
    // An own post, an own PR and a push to it (this instance's key in the text) are done on read (review of #739:
    // own work needed a triage sentence each).
    const mine = key && new RegExp(`instance-key:\\s*${key}\\b`, 'i').test(text);
    if (mine && ['comment', 'review-comment', 'review', 'pr', 'push'].includes(it.kind)) Object.assign(it, { status: 'done', triage: { prio: 'none', action: 'own post' } });
    else if (it.status === 'unread') it.status = 'read';
  }
}

// The suggested priority, from the full text (design review 2026-12-03, P4): a blocking finding, a negative verdict
// or an open request = P1; any other comment or a red run = P2; a PR, push or merge = P3. The agent may raise a
// priority freely; lowering below the suggestion needs `--lower "<why>"`, so a P1 is never dropped by habit.
// anywhere in the text, not only at a line start: a suggestion errs toward a higher priority, never a lower one
const BLOCKING = /\bCHANGES_REQUESTED\b|\*\*finding(?:\s+\d+)?\s*\(builder(?![^)\n]*non-blocking)|verdict:?\**\s*(?:not ok|findings|changes requested)/i;
function suggestPrio(it, text) {
  if (BLOCKING.test(text) || (it.kind === 'sm' && /^\s*status:\s*open\b/m.test(text) && /\/request-/.test('/' + it.path))) return 'P1';
  if (['comment', 'review-comment', 'review', 'ci', 'sm'].includes(it.kind)) return 'P2';
  return 'P3';
}

function triage(s, id, prio, action, lower) {
  const it = s.items[id];
  if (!it) return `no such item ${id}`;
  if (!it.read) return `${id} is not read yet - read it in full first: node inbox.cjs read ${id}`;
  if (!(prio === 'none' || PRIOS.includes(prio))) return `priority is P1, P2, P3 or none, not "${prio}"`;
  const rank = (p) => (p === 'none' ? 9 : Number(p.slice(1)));
  if (prio !== 'none' && it.suggest && rank(prio) > rank(it.suggest) && String(lower || '').trim().split(/\s+/).length < 3) {
    return `${id} reads as ${it.suggest} (${it.suggest === 'P1' ? 'a blocking finding, a negative verdict or an open request' : 'a comment, a red run or a shared-memory entry'}); `
      + `lowering it to ${prio} needs --lower "<why, a sentence>"`;
  }
  if (String(action || '').trim().split(/\s+/).length < 3) return 'the action (or, for none, the reason) needs a sentence of at least three words';
  it.triage = { prio, action: action.trim(), at: new Date().toISOString(), ...(lower ? { lowered: lower.trim() } : {}) };
  it.status = prio === 'none' ? 'done' : 'open';
  return '';
}

function counts(s) {
  const c = { unread: 0, read: 0, open: 0, done: 0 };
  for (const it of Object.values(s.items)) c[it.status] = (c[it.status] || 0) + 1;
  return c;
}

function list(s) {
  const open = Object.entries(s.items).filter(([, it]) => it.status === 'open')
    .sort((a, b) => a[1].triage.prio.localeCompare(b[1].triage.prio) || a[1].seen.localeCompare(b[1].seen));
  for (const [id, it] of open) console.log(`${it.triage.prio}  ${id}  ${it.triage.action}`);
  const pend = Object.entries(s.items).filter(([, it]) => it.status === 'unread' || it.status === 'read');
  for (const [id, it] of pend) console.log(`${it.status === "unread" ? "UNREAD " : "UNTRIAGED"}  ${id}${it.suggest ? ` (reads as ${it.suggest})` : ""}  ${it.line.slice(0, 120)}`);
  if (!open.length && !pend.length) console.log('inbox: nothing open');
}

function stop(s) {
  const pend = Object.entries(s.items).filter(([, it]) => it.status === 'unread' || it.status === 'read');
  if (!pend.length) return '';
  const unread = pend.filter(([, it]) => it.status === 'unread').length;
  const ids = pend.slice(0, 6).map(([id]) => id).join(', ') + (pend.length > 6 ? `, +${pend.length - 6} more` : '');
  return `INBOX: ${pend.length} collaboration item(s) not worked - ${unread} unread, ${pend.length - unread} read but not triaged: ${ids}.\n`
    + 'Read each IN FULL (`node core/helpers/inbox.cjs read --all`), then triage each '
    + '(`triage <id> P1|P2|P3 "<action>"` or `triage <id> none "<why>"`), then work the list by priority (`list`).\n'
    + 'Why: operator order 2026-12-02 - 23 reviews lay unread for hours behind a cut notification.';
}

function main(argv) {
  const [cmd, ...rest] = argv;
  if (cmd === '--stop') {
    // The Stop check: an instance without the watch log has no inbox (silent). An inbox that cannot be read or saved
    // holds - silence on an error would read like an empty inbox (design review 2026-12-03, W5); a corrupt state is
    // such an error, never an empty inbox (review of #739).
    let msg = '';
    try { msg = update((s) => { ingest(s); return stop(s); }); } catch (e) {
      msg = `INBOX: the inbox could not be read or saved - ${String(e.message || e).split('\n')[0]}.\n`
        + 'Nothing is known about unread items until it can - fix the state file or the watch log, then read and triage.';
    }
    if (msg) process.stdout.write(JSON.stringify({ decision: 'block', reason: msg }) + '\n');
    return 0;
  }
  try { return command(cmd, rest); } catch (e) {
    console.error(`inbox: ${String(e.message || e).split('\n')[0]}`);
    return 2;
  }
}

function command(cmd, rest) {
  if (cmd === 'read') {
    const snap = update((s) => { ingest(s); return s; });
    const ids = rest[0] === '--all' ? Object.keys(snap.items).filter((id) => snap.items[id].status === 'unread') : rest;
    if (!ids.length) console.log('inbox: nothing unread');
    const { rc, got } = read(snap, ids);
    update((s) => applyRead(s, got));
    return rc;
  }
  return update((s) => {
    ingest(s);
    return run(s, cmd, rest);
  });
}

function run(s, cmd, rest) {
  let rc = 0;
  if (cmd === 'ingest') console.log(`inbox: ${JSON.stringify(counts(s))}`);
  else if (cmd === 'triage') {
    const li = rest.indexOf('--lower');
    const lower = li >= 0 ? rest.slice(li + 1).join(' ') : '';
    const words = li >= 0 ? rest.slice(2, li) : rest.slice(2);
    const err = triage(s, rest[0], rest[1], words.join(' '), lower);
    if (err) { console.error(`inbox: ${err}`); rc = 2; }
  } else if (cmd === 'done') {
    const it = s.items[rest[0]];
    if (!it || it.status !== 'open') { console.error(`inbox: ${rest[0]} is not an open (triaged) item`); rc = 2; }
    else if (String(rest.slice(1).join(' ')).trim().split(/\s+/).length < 3) { console.error('inbox: say how it was done, three words at least'); rc = 2; }
    else Object.assign(it, { status: 'done', done: { how: rest.slice(1).join(' ').trim(), at: new Date().toISOString() } });
  } else if (cmd === 'list') list(s);
  else if (cmd === 'status') console.log(`inbox: ${JSON.stringify(counts(s))}`);
  else { console.error('usage: inbox.cjs ingest | read <id>...|--all | triage <id> P1|P2|P3|none "<text>" | done <id> "<how>" | list | status | --stop'); rc = 2; }
  return rc;
}

module.exports = { itemsOf, triage, stop };
if (require.main === module) process.exitCode = main(process.argv.slice(2));
