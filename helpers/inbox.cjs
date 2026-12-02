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

function load() {
  try {
    const t = fs.readFileSync(STATE, 'utf8');
    return JSON.parse(t.charCodeAt(0) === 0xFEFF ? t.slice(1) : t);   // a BOM is no broken file
  } catch (e) { return { cursor: 0, items: {} }; }
}
function save(s) {
  fs.mkdirSync(path.dirname(STATE), { recursive: true });
  fs.writeFileSync(STATE, JSON.stringify(s, null, 1) + '\n');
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

function ingest(s) {
  let buf;
  try { buf = fs.readFileSync(EVENTS); } catch (e) { return 0; }
  if (s.cursor > buf.length) s.cursor = 0;   // the log was rotated or replaced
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
    const fields = it.kind === 'pr' ? 'number,title,state,author,headRefOid,body,files' : 'number,title,headRefOid,commits';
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

function read(s, ids) {
  const key = ownKey();
  let rc = 0;
  for (const id of ids) {
    const it = s.items[id];
    if (!it) { console.log(`=== ${id}: no such item`); rc = 1; continue; }
    let text;
    try { text = fullText(it); } catch (e) {
      console.log(`=== ${id}: NOT READ - ${String(e.message || e).split('\n')[0]}`); rc = 1; continue;
    }
    console.log(`=== ${id} (${it.kind}) - ${it.line.slice(0, 160)}\n${text}\n=== end of ${id}`);
    it.read = { at: new Date().toISOString(), chars: text.length, sha: crypto.createHash('sha256').update(text).digest('hex').slice(0, 12) };
    it.suggest = suggestPrio(it, text);
    const mine = key && new RegExp(`instance-key:\\s*${key}\\b`, 'i').test(text);
    if (mine && ['comment', 'review-comment', 'review'].includes(it.kind)) Object.assign(it, { status: 'done', triage: { prio: 'none', action: 'own post' } });
    else if (it.status === 'unread') it.status = 'read';
  }
  return rc;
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
  const s = load();
  const [cmd, ...rest] = argv;
  if (cmd === '--stop') {
    // The Stop check: an instance without the watch log has no inbox (silent). An inbox that cannot be read or saved
    // holds - silence on an error would read like an empty inbox (design review 2026-12-03, W5).
    let msg = '';
    try { ingest(s); save(s); msg = stop(s); } catch (e) {
      msg = `INBOX: the inbox could not be read or saved (${String(e.message || e).split('\n')[0]}).\n`
        + 'Nothing is known about unread items until it can - fix the state file or the watch log, then read and triage.';
    }
    if (msg) process.stdout.write(JSON.stringify({ decision: 'block', reason: msg }) + '\n');
    return 0;
  }
  ingest(s);
  let rc = 0;
  if (cmd === 'ingest') console.log(`inbox: ${JSON.stringify(counts(s))}`);
  else if (cmd === 'read') {
    const ids = rest[0] === '--all' ? Object.keys(s.items).filter((id) => s.items[id].status === 'unread') : rest;
    if (!ids.length) console.log('inbox: nothing unread');
    rc = read(s, ids);
  } else if (cmd === 'triage') {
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
  save(s);
  return rc;
}

module.exports = { itemsOf, triage, stop };
if (require.main === module) process.exitCode = main(process.argv.slice(2));
