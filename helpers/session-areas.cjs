#!/usr/bin/env node
/**
 * session-areas.cjs — every session in a brain knows who else works there, on what, and who owns
 * which area. Hook and CLI in one file.
 *
 * WHY (measured 2026-11-08 on the macOS instance): two sessions in one brain edited the same
 * project folder (a PCB in a project repo) without knowing of each other. The parallel-sessions
 * check named pid, cwd and a count — never WHAT each one worked on — and coordination started only
 * after the operator asked. Who writes where is already in every tool call; it only has to be
 * written down where the other sessions read.
 *
 *   PostToolUse  (Write|Edit|MultiEdit|NotebookEdit|Bash|PowerShell):  session-areas.cjs record
 *       derives the written area from the call (file path; `git commit -- <paths>` for a shell) and
 *       stores it in `.claude-state/session-areas/<session id>.json`. When that write meets a
 *       live peer's area or claim for the first time, the session is told at once (additionalContext).
 *   UserPromptSubmit:  session-areas.cjs prompt
 *       the operator's prompt names other / parallel sessions (regexes in `session-areas.json` at the
 *       core root, the instance's language in `.claude/rules/session-areas.json`) -> the session map
 *       plus the order to coordinate now.
 *   CLI:  claim <path> [--note <text>] · release [<path>] · show [--brief] [--peers-only] · overlaps
 *       (`--root <brain>`, `--session <id>`; default CLAUDE_PROJECT_DIR / cwd and CLAUDE_CODE_SESSION_ID)
 *
 * Who a session is (name as ListAgents shows it, pid, status) is read from the harness's own session
 * registry `<config dir>/sessions/<pid>.json`, never rebuilt. A record whose pid is gone is deleted.
 * An area is the written file's folder, cut to AREA_DEPTH levels below its repo root; two areas
 * overlap when equal, or when one contains the other AND the outer one's writes reach into the inner
 * one (`reachesInto`) — a repo root alone (a commit without paths) is shown, never an overlap, since
 * every session commits in the brain. Fails open: a hook error is
 * silence. Fixture: scripts/test-session-areas.sh.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { shellSegments, unquote, nativePath } = require('./published-text.cjs');
const { norm, real, key, same, inside } = require('./same-path.cjs');

const AREA_DEPTH = 3;          // levels below the repo root an area keeps
const AREA_TTL_H = 8;          // a write older than this is no longer "recent"
const MAX_AREAS = 12;          // per session, newest kept
const MAX_FILES = 20;          // written files kept per area (for claims on a file)
const NO_PID_TTL_H = 12;       // a record without a known pid expires after this
// System text that arrives as a prompt (the list of basics-hint.cjs plus <agent-message).
const NOT_A_PROMPT = /^\s*(<task-notification|<system-reminder|<cross-session-message|<agent-message|<local-command|Stop hook feedback|\[Request interrupted)/;
// Another session's or a subagent's words anywhere in the prompt (measured 2026-11-08: a subagent hand-back arrived
// as a queued peer command `<agent-message from="…">\n[Subagent hand-back] …` naming "parallel sessions" and fired the map).
const PEER_TEXT = /<agent-message\b|\[Subagent hand-back\]|<cross-session-message\b/;

function readJson(p, d) { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch (e) { return d; } }
const home = norm(os.homedir());
const tilde = (p) => (p === home || p.startsWith(home + '/') ? '~' + p.slice(home.length) : p);

function stateDir(root) { return path.join(root, '.claude-state', 'session-areas'); }

/** The harness's session registry: [{pid, sessionId, cwd, name, status}]. */
function registry() {
  const dir = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'sessions');
  let files = [];
  try { files = fs.readdirSync(dir).filter((f) => f.endsWith('.json')); } catch (e) { return []; }
  return files.map((f) => readJson(path.join(dir, f), null)).filter((r) => r && r.sessionId);
}

function alive(pid) {
  if (process.env.SESSION_AREAS_ALIVE) return process.env.SESSION_AREAS_ALIVE.split(',').includes(String(pid)); // fixture seam
  try { process.kill(Number(pid), 0); return true; } catch (e) { return e.code === 'EPERM'; }
}

const repoCache = new Map();
function repoRoot(dir) {
  if (repoCache.has(dir)) return repoCache.get(dir);
  let d = dir; let found = null;
  for (;;) {
    if (fs.existsSync(path.join(d, '.git'))) { found = norm(d); break; }
    const up = path.dirname(d);
    if (up === d) break;
    d = up;
  }
  repoCache.set(dir, found);
  return found;
}

/** A written path -> {area, root, file}. A folder path (commit pathspec) counts as itself; `file` is the
 *  written file itself (null for a folder), so a claim on a FILE can be compared against files. */
/** A page a shared tool regenerates on every post (the shared-memory repo, the one with parties.json at its top:
 *  INDEX.md, LOG.md and each topic's OPEN.md) is no write into that folder (2026-12-08, macOS instance: a post under
 *  grandma3/ regenerated core/OPEN.md and counted as a write
 *  into the main core session's claim on core/). */
const GENERATED_PAGE = /^(?:(?:INDEX|LOG)\.md|[^/]+\/OPEN\.md)$/;   // only this layout (Windows review of #881)
function generatedPage(root, rel) {
  return GENERATED_PAGE.test(String(rel)) && fs.existsSync(path.join(root, 'parties.json'));
}

function areaOf(p, isDir) {
  const abs = norm(p);
  const dir = isDir ? abs : norm(path.dirname(abs));
  const file = isDir ? null : abs;
  const root = repoRoot(dir);
  if (!root) return { area: dir, root: null, file };
  const rel = dir === root ? [] : dir.slice(root.length + 1).split('/').slice(0, AREA_DEPTH);
  return { area: rel.length ? `${root}/${rel.join('/')}` : root, root, file };
}

/** The files of the commit a Bash call made, read from its own output `[<branch> <sha>] …`. */
function committedFiles(root, resp) {
  const text = typeof resp === 'string' ? resp : resp ? String(resp.stdout || '') : '';
  const m = text.match(/^\[[^\]\n]*?\s([0-9a-f]{7,40})\]/m);
  if (!m) return [];
  try {
    return require('child_process').execFileSync('git', ['-C', root, 'show', '--name-only', '--format=', m[1]],
      { encoding: 'utf8', timeout: 2000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
  } catch (e) { return []; }
}

/** The word arrays of every `git … commit …` call in a command line. A line the parser cannot read to the
 *  end (a heredoc, an open quote) falls back to a plain split — a hook here only records, never blocks. */
function commitCalls(cmd, ps) {
  const segs = shellSegments(cmd, ps) || cmd.split(/&&|\|\||;|\n/).map((s) => s.trim().split(/\s+/).map(unquote));
  const at = (w) => w.findIndex((x) => /^[({]*git$/.test(x));   // `{git commit …}` of a PowerShell block, as gitCalls counts it
  return segs.filter((w) => { const g = at(w); return g >= 0 && w.indexOf('commit', g) > g; }).map((w) => w.slice(at(w)));
}

/** The areas one tool call writes to. */
function areasFromCall(input) {
  const ti = input.tool_input || {};
  const cwd = input.cwd || process.cwd();
  const fp = ti.file_path || ti.notebook_path;
  if (fp && /^(Write|Edit|MultiEdit|NotebookEdit)$/.test(input.tool_name || '')) return [areaOf(path.resolve(cwd, fp), false)];
  const ps = input.tool_name === 'PowerShell';
  if ((input.tool_name !== 'Bash' && !ps) || typeof ti.command !== 'string') return [];
  const out = [];
  // Every `git [-C <dir>] … commit … [-- <paths>]` segment, read as the shell reads it (quotes, comments)
  // with published-text's word split; a path in the shell's form is made native first (OS-19: Git Bash
  // `/c/...` resolved by node on Windows to `C:\c\...`, measured 2026-11-11 on the Windows instance).
  // The target directory comes from the shared reader (git-target.cjs: `cd <dir> &&`, `env -C`, every `-C`, `~`,
  // drive form); the local reading below stays for a line the shell parser cannot read to its end.
  const shared = (require('./git-target.cjs').gitCalls(ti.command, cwd, ps) || []).filter((g) => g.sub === 'commit');
  let k = 0;
  for (const words of commitCalls(ti.command, ps)) {
    const ci = words.indexOf('commit');
    const sh = shared[k++];
    // A target directory the command names through a variable it does not set is unknown: no area at all, never a guess
    // at the cwd (measured 2026-12-06: `git -C $W commit -- mcp/scripts/x.sh` was recorded as `<brain>/mcp/scripts`).
    if (sh ? sh.unresolved : /\$/.test(words.slice(0, ci).join(' '))) continue;
    const c = words.slice(0, ci).indexOf('-C');   // `git commit -C <sha>` after the verb is a message source
    // A leading `~` is the home folder (measured 2026-11-20: `git -C ~/Projects/<repo> commit -- scripts/x.py` from
    // the brain resolved to `<brain>/~/...`, no folder, and the file landed in `<brain>/scripts` - a false OVERLAP).
    let dir = c >= 0 ? words[c + 1] : '.';
    if (dir === '~' || /^~[\\/]/.test(dir)) dir = path.join(require('os').homedir(), dir.slice(1));
    const base = sh ? sh.dir : path.resolve(cwd, nativePath(dir));
    const dd = words.indexOf('--', ci);
    const specs = dd >= 0 ? words.slice(dd + 1).filter((s) => !/^[|>]/.test(s)) : [];
    if (!specs.length) {
      // No pathspec: the files of the commit this call made (its sha from the tool's own output); else the
      // repo root, which is an unknown area — shown, never an overlap.
      const r = repoRoot(norm(base));
      if (!r) continue;
      const files = committedFiles(r, input.tool_response);
      const own = files.filter((f) => !generatedPage(r, f));
      if (own.length) for (const f of own) out.push(areaOf(path.join(r, f), false));
      else if (files.length) continue;   // only regenerated index pages: no area
      else out.push({ area: r, root: r, file: null });
      continue;
    }
    for (const s of specs) {
      if (/\$/.test(s)) continue;   // a pathspec through an unset variable is unknown too
      const abs = path.resolve(repoRoot(norm(base)) || base, nativePath(s));
      let isDir = false; try { isDir = fs.statSync(abs).isDirectory(); } catch (e) { isDir = false; }
      out.push(areaOf(abs, isDir));
    }
  }
  return out;
}

/** Live sessions of this brain: harness registry + records, dead records deleted. */
function sessions(root, now) {
  const dir = stateDir(root);
  const reg = registry();
  const byId = new Map();
  for (const r of reg) {
    if (!same(r.cwd || '', root) || !alive(r.pid)) continue;
    byId.set(r.sessionId, { id: r.sessionId, name: r.name || r.sessionId.slice(0, 8), pid: r.pid, status: r.status || '', sock: r.messagingSocketPath || '', areas: {}, claims: [] });
  }
  let files = [];
  try { files = fs.readdirSync(dir).filter((f) => f.endsWith('.json')); } catch (e) { files = []; }
  for (const f of files) {
    const rec = readJson(path.join(dir, f), null);
    if (!rec || !rec.id) continue;
    const reg1 = reg.find((r) => r.sessionId === rec.id);
    const pid = reg1 ? reg1.pid : rec.pid;
    // A cleared session (/clear) keeps its process: the registry then names the SAME pid with a NEW session id, and
    // the old record - claims included - would live as long as the process (incident 2026-12-09, a claim held 2 days).
    const replaced = !reg1 && pid && reg.some((r) => String(r.pid) === String(pid) && r.sessionId !== rec.id);
    const gone = replaced || (pid ? !alive(pid) : (now - Date.parse(rec.updated || 0)) / 36e5 > NO_PID_TTL_H);
    if (gone) { try { fs.unlinkSync(path.join(dir, f)); } catch (e) { /* another session pruned it */ } continue; }
    const s = byId.get(rec.id) || { id: rec.id, name: rec.name || rec.id.slice(0, 8), pid, status: '', sock: reg1 ? reg1.messagingSocketPath || '' : '' };
    byId.set(rec.id, { ...s, areas: rec.areas || {}, claims: rec.claims || [], told: rec.told || [] });
  }
  return [...byId.values()];
}

function recent(s, now) {
  return Object.entries(s.areas || {})
    .filter(([, v]) => (now - Date.parse(v.at)) / 36e5 <= AREA_TTL_H)
    .sort((a, b) => Date.parse(b[1].at) - Date.parse(a[1].at));
}

/** Does a claim meet a written area? A claim on a FILE meets only that file written (measured 2026-11-20: two
 *  claims on different files of one folder were reported as an overlap on every write, the folder being the
 *  only thing compared); a claim on a folder meets every area inside it or containing it. A write whose last time
 *  (`v.at`) is older than the claim (`c.at`) does not meet it (measured 2026-11-28, macOS instance: the OVERLAP line
 *  "claimed by A, written by B" came back on every re-arm although B's last write into the folder was older than A's
 *  claim - only the paths were compared). A claim or write without a readable time keeps the path rule.
 *  A claim on a FILE compares that file's own time (`v.fileAt`), not the folder's (measured 2026-12-03, macOS
 *  instance: a peer wrote file B before the claim on B and file A of the same folder after it; the folder time moved
 *  with A, and B, still in the folder's file list, read as written after the claim). */
function claimMeets(c, area, v, intoOnly) {
  if (v.root === area) return false;   // a write known only as a repo root is no evidence against a claim
  const f = c.file && (v.files || []).find((x) => same(x, c.path));
  const t = (f && v.fileAt && v.fileAt[f]) || v.at;
  const claimed = Date.parse(c.at || ''); const wrote = Date.parse(t || '');
  if (!Number.isNaN(claimed) && !Number.isNaN(wrote) && wrote < claimed) return false;
  if (c.file) return !!f;
  // a claim INSIDE the written folder meets only when the write reaches into it (reachesInto): a file written directly
  // in a parent folder is no write into a claimed sub folder (2026-12-18, macOS instance: an edit of ~/.zshrc, record
  // ~ outside any repo, was reported as "claimed by" against two peers whose claims lay under ~)
  return inside(area, c.path) || (!intoOnly && inside(c.path, area) && reachesInto(area, v, c.path));
}

/** Does a write record of folder `outer` reach into the folder `inner` it contains? Only when one of its written
 *  files lies in `inner` (a file cut to AREA_DEPTH), or when its files are unknown (a folder pathspec): a file
 *  written directly in a parent folder is no write into a sub folder (measured 2026-12-07, macOS instance: a
 *  session that wrote only `scripts/awake-time.py` - record `scripts` - was reported as "both write scripts/hooks"
 *  against a session writing `scripts/hooks/*.cjs`, on every watch re-arm; the same for `docs/maintenance`). */
function reachesInto(outer, vo, inner) {
  if (same(outer, inner)) return true;
  const files = vo.files || [];
  return !files.length || files.some((f) => inside(f, inner));
}

function isTurnEndLine(line) {
  if (!line.includes('"turn_duration"')) return false;
  try { return require('./turn-kind.cjs').isTurnEnd(JSON.parse(line)); } catch (e) { return false; }  // CHECK-OK: a torn line is no turn end; the turn then reads longer and a message counts, never the other way
}

/** The ListAgents names (and reply addresses) this session sent a SendMessage to, read from its transcript.
 *  The WHOLE transcript: a talk early in a long session counts (measured 2026-11-09 on the macOS instance: a 4 MB
 *  tail window missed the peer's messages at 2.9-3.2 MB of a 9.3 MB transcript). Only lines naming SendMessage
 *  are parsed. `thisTurn`: only since the harness's last turn-end record (turn-kind.cjs isTurnEnd). */
function talkedTo(transcript, thisTurn) {
  const out = new Set();
  if (!transcript) return out;
  let raw = '';
  try { raw = fs.readFileSync(transcript, 'utf8'); } catch (e) { return out; }
  for (const line of raw.split('\n')) {
    if (thisTurn && isTurnEndLine(line)) out.clear();
    if (!line.includes('"SendMessage"')) continue;
    let d; try { d = JSON.parse(line); } catch (e) { continue; }
    const c = d && d.message && Array.isArray(d.message.content) ? d.message.content : [];
    for (const b of c) if (b && b.type === 'tool_use' && b.name === 'SendMessage' && b.input && b.input.to) out.add(String(b.input.to).replace(/\s*\[[^\]]*\]\s*$/, '').trim());
  }
  return out;
}

/** Did this session message peer `p`? By its ListAgents name, or by its reply address - a reply goes to the
 *  sender's address (measured 2026-11-09: a peer answered that way and was still held): the registry's
 *  `messagingSocketPath`, else the macOS form `uds:/…/<pid>.sock`. */
function talkedWith(talked, p) {
  if (!talked) return false;
  if (talked.has(p.name)) return true;
  // The registry's own reply address first, matched exactly (measured 2026-11-23 on the Windows instance: there it is
  // a named pipe `\\.\pipe\LOCAL\cc-msg-<hash>`, not `<pid>.sock`); the pid form only where the registry names none.
  // Slashes normalised (from the Windows review, agent-brain#631): the same pipe can reach us in either slash form.
  const flat = (s) => String(s).replace(/^uds:/, '').replace(/\\/g, '/');
  if (p.sock) for (const t of talked) if (flat(t) === flat(p.sock)) return true;
  for (const t of talked) if (p.pid && new RegExp(`(^|/)${Number(p.pid)}\\.sock$`).test(t)) return true;
  return false;
}

/** Overlaps between session `me` and every peer: [{key, peer, path, why}]. `talked`: the peers this session has
 *  messaged - with them only a write INTO a claim is an overlap, not two writes into one folder (measured
 *  2026-11-09: after both sessions had messaged and claimed their files, the folder's OVERLAP lines kept coming). */
function overlaps(me, peers, now, talked) {
  const out = [];
  const mine = recent(me, now);
  for (const p of peers) {
    if (p.pid && me.pid && String(p.pid) === String(me.pid)) continue; // one process is never its own peer (2026-12-09)
    const theirs = recent(p, now);
    if (talkedWith(talked, p)) {
      for (const c of p.claims || []) for (const [a, va] of mine) if (claimMeets(c, a, va, true)) out.push({ key: `${p.id}|c|${c.file ? c.path : a}`, peer: p, path: c.file ? c.path : a, why: `claimed by ${p.name}${c.note ? ` (${c.note})` : ''}` });
      for (const c of me.claims || []) for (const [b, vb] of theirs) if (claimMeets(c, b, vb, true)) out.push({ key: `${p.id}|m|${c.file ? c.path : b}`, peer: p, path: c.file ? c.path : b, why: `claimed by ${me.name}${c.note ? ` (${c.note})` : ''}, written by ${p.name}` });
      continue;
    }
    // A session that holds file claims has named its files: against it, two writes meet only on a common file, not
    // on folders that contain each other (measured 2026-12-06: a peer with claims on scripts/onpc-watch*.sh wrote
    // scripts/onpc-watch.sh, and "both write scripts/hooks" came every few minutes against a session writing hooks).
    const byFile = [me, p].some((s) => (s.claims || []).some((c) => c.file));
    for (const [a, va] of mine) {
      for (const [b, vb] of theirs) {
        // nested folders meet only where the outer record's writes reach into the inner folder (reachesInto)
        if (!same(a, b) && (inside(b, a) ? !reachesInto(a, va, b) : inside(a, b) && !reachesInto(b, vb, a))) continue;
        const aRepo = va.root === a; const bRepo = vb.root === b;
        if (same(a, b) ? aRepo : !((inside(a, b) && !bRepo) || (inside(b, a) && !aRepo))) continue;
        if (byFile && (va.files || []).length && (vb.files || []).length && !va.files.some((f) => vb.files.some((x) => same(f, x)))) continue;
        const at = a.length >= b.length ? a : b;
        out.push({ key: `${p.id}|w|${at}`, peer: p, path: at, why: 'both write' });
      }
    }
    // A write known only as a repo root (a commit whose files are unknown) is no evidence against a claim.
    for (const c of p.claims || []) {
      for (const [a, va] of mine) if (claimMeets(c, a, va)) out.push({ key: `${p.id}|c|${c.file ? c.path : a}`, peer: p, path: c.file ? c.path : a, why: `claimed by ${p.name}${c.note ? ` (${c.note})` : ''}` });
    }
    for (const c of me.claims || []) {
      for (const [b, vb] of theirs) if (claimMeets(c, b, vb)) out.push({ key: `${p.id}|m|${c.file ? c.path : b}`, peer: p, path: c.file ? c.path : b, why: `claimed by ${me.name}${c.note ? ` (${c.note})` : ''}, written by ${p.name}` });
    }
  }
  const seen = new Set();
  return out.filter((o) => !seen.has(o.key) && seen.add(o.key));
}

function ago(at, now) {
  const m = Math.round((now - Date.parse(at)) / 6e4);
  return m < 60 ? `${m} min ago` : `${Math.round(m / 60)} h ago`;
}

/** The claim command as this file sits in the brain (core/helpers/… when pinned, a local copy in an alpha). */
function claimCmd() {
  const root = norm(process.env.CLAUDE_PROJECT_DIR || process.cwd());
  const self = norm(__filename);
  return `node ${self.startsWith(root + '/') ? self.slice(root.length + 1) : tilde(self)} claim <path> --note "<what>"`;
}

function overlapLine(me, o) {
  // A peer's write into THIS session's claim (id with `|m|`): a re-claim keeps the first claim's time, so `claim` alone
  // never settles it - the line came back on every watch re-arm after the owner had re-claimed with a note (measured
  // 2026-12-11, macOS instance: claim at 06:59Z, the agreed peer write at 07:58Z, five repeats over three hours).
  // Release and claim again starts the claim now, and writes older than that stop meeting it (claimMeets).
  const cmd = claimCmd();
  const settle = String(o.key || '').includes('|m|')
    ? `\`${cmd.replace(/ claim <path> --note "<what>"$/, ` release ${tilde(o.path)}`)}\` and then \`${cmd.replace('<path>', tilde(o.path))}\` (a re-claim alone keeps the old claim time)`
    : `\`${cmd}\``;
  return `OVERLAP: ${me.name} and ${o.peer.name} — ${o.why} ${tilde(o.path)}. Coordinate now: SendMessage to ${o.peer.name} (its ListAgents name), agree who owns which area, then record it with ${settle}.`;
}

/** The transcript of session `id` in this brain; the folder rule has one home, turn-kind.cjs projectTranscriptDir. */
function transcriptOf(root, id) {
  const f = path.join(require('./turn-kind.cjs').projectTranscriptDir(root), `${id}.jsonl`);
  return fs.existsSync(f) ? f : null;
}
/** Who `me` talked with, in either direction: the names it messaged, plus every peer whose transcript messaged it
 *  (2026-12-08: the map and the watch printed OVERLAP lines for pairs that had agreed by SendMessage - record() read
 *  the talks, map() did not). */
function talksOf(root, me, peers) {
  const t = talkedTo(transcriptOf(root, me.id));
  for (const p of peers) if (talkedWith(talkedTo(transcriptOf(root, p.id)), me)) t.add(p.name);
  return t;
}

/** Every pair's overlaps, each once (no session of its own: a watch, a hand run). */
function allOverlapLines(all, now, root) {
  const seen = new Set(); const lines = [];
  for (const s of all) {
    const others = all.filter((x) => x.id !== s.id);
    for (const o of overlaps(s, others, now, root ? talksOf(root, s, others) : undefined)) {
      const k = [s.id, o.peer.id].sort().join('|') + key(o.path);
      if (!seen.has(k)) { seen.add(k); lines.push(overlapLine(s, o)); }
    }
  }
  return lines;
}

/** The session map as text lines. */
function map(root, selfId, now, opts) {
  const all = sessions(root, now);
  const me = all.find((s) => s.id === selfId) || { id: selfId, name: 'this session', areas: {}, claims: [] };
  const peers = all.filter((s) => s.id !== selfId);
  if (opts.peersOnly && !peers.length) return [];
  const lines = [`SESSION MAP: ${all.length} live session(s) in ${tilde(norm(root))}`];
  const listed = opts.peersOnly || !selfId ? peers : [me, ...peers];
  for (const s of listed) {
    const w = recent(s, now).slice(0, opts.brief ? 3 : MAX_AREAS).map(([a, v]) => `${tilde(a)} (${ago(v.at, now)})`);
    const c = (s.claims || []).map((x) => `${tilde(x.path)}${x.note ? ` "${x.note}"` : ''}`);
    lines.push(`- ${s.name}${s.id === selfId ? ' (this session)' : ''}${s.pid ? ` pid ${s.pid}` : ''}${s.status ? ` ${s.status}` : ''}: `
      + `writes ${w.length ? w.join(', ') : 'nothing recorded yet'}; owns ${c.length ? c.join(', ') : 'nothing claimed'}`);
  }
  return lines.concat(selfId ? overlaps(me, peers, now, talksOf(root, me, peers)).map((o) => overlapLine(me, o))
    : allOverlapLines(all, now, root));
}

function writeRecord(root, rec) {
  const dir = stateDir(root);
  fs.mkdirSync(dir, { recursive: true });
  const f = path.join(dir, `${rec.id}.json`);
  fs.writeFileSync(f + '.tmp', JSON.stringify(rec, null, 1) + '\n');
  fs.renameSync(f + '.tmp', f);
}

function loadOwn(root, id) {
  const r = registry().find((x) => x.sessionId === id);
  const rec = readJson(path.join(stateDir(root), `${id}.json`), null) || { id, areas: {}, claims: [], told: [] };
  if (r) { rec.name = r.name; rec.pid = r.pid; }
  return rec;
}

/** Run fn while holding the session's record lock: read, compare and write of one record are one step.
 *  Measured 2026-11-23: two PostToolUse calls of one session (parallel tool calls) both read the record
 *  before either wrote it, and both told the same overlap (4 of 8 rounds). The lock names its holder (pid).
 *  A lock is taken over only when that holder is dead (a killed hook), or - holder unknown or unreadable - when it
 *  is older than LOCK_STALE_MS, far above a hook's run time (review on the Windows instance, 2026-11-23: a 2 s age
 *  alone could take the lock from a live holder that runs longer). Without the lock the hook still runs after the
 *  wait (fails open, as every hook here). */
const LOCK_STALE_MS = 30000;
function holderGone(lock) {
  let owner = null;
  try { owner = JSON.parse(fs.readFileSync(path.join(lock, 'owner'), 'utf8')); } catch (e) { owner = null; }
  if (owner && owner.pid) {
    try { process.kill(Number(owner.pid), 0); return false; } catch (e) { return e.code !== 'EPERM'; }
  }
  try { return Date.now() - fs.statSync(lock).mtimeMs > LOCK_STALE_MS; } catch (e) { return false; }
}
function withLock(root, id, fn) {
  const lock = path.join(stateDir(root), `${id}.lock`);
  let held = false;
  try { fs.mkdirSync(stateDir(root), { recursive: true }); } catch (e) { /* fail open */ }
  for (let i = 0; i < 100 && !held; i++) {
    try {
      fs.mkdirSync(lock); held = true;
      try { fs.writeFileSync(path.join(lock, 'owner'), JSON.stringify({ pid: process.pid })); } catch (e) { /* age decides */ }
    } catch (e) {
      try { if (holderGone(lock)) fs.rmSync(lock, { recursive: true, force: true }); } catch (e2) { /* gone */ }
      if (!held) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    }
  }
  try { return fn(); } finally { if (held) try { fs.rmSync(lock, { recursive: true, force: true }); } catch (e) { /* gone */ } }
}

/** PostToolUse: record the areas, tell the session about a NEW overlap once. */
function record(input, now) {
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const id = input.session_id;
  if (!id) return null;
  const found = areasFromCall(input);
  if (!found.length) return null;
  return withLock(root, id, () => {
    const rec = loadOwn(root, id);
    const at = new Date(now).toISOString();
    for (const f of found) {
      const prev = rec.areas[f.area] || {};
      const files = f.file ? [f.file, ...(prev.files || []).filter((x) => x !== f.file)].slice(0, MAX_FILES) : (prev.files || []);
      // when each file was last written: the folder's `at` moves with any file in it, a file claim needs its own time
      const fileAt = Object.fromEntries(files.map((x) => [x, x === f.file ? at : (prev.fileAt || {})[x]]).filter(([, t]) => t));
      rec.areas[f.area] = { at, root: f.root, files, fileAt };
    }
    rec.areas = Object.fromEntries(Object.entries(rec.areas).sort((a, b) => Date.parse(b[1].at) - Date.parse(a[1].at)).slice(0, MAX_AREAS));
    rec.updated = at;
    const all = sessions(root, now);
    const me = { ...rec, name: rec.name || id.slice(0, 8) };
    const peers = all.filter((s) => s.id !== id);
    let live = overlaps(me, peers, now);
    // The transcript is read only when there is something a talk could settle.
    if (live.length) live = overlaps(me, peers, now, talkedTo(input.transcript_path));
    const told = new Set(rec.told || []);
    const fresh = live.filter((o) => !told.has(o.key));
    // `told` keeps exactly the overlaps that are still live, so it never outgrows them. The old fixed tail of
    // 50 keys dropped the oldest once more overlaps were live (measured 2026-11-23: 60 live overlaps -> 10
    // told again on EVERY write, for good). An overlap that ended and comes back is new and told again.
    rec.told = live.map((o) => o.key);
    writeRecord(root, rec);
    return fresh.length ? fresh.map((o) => overlapLine(me, o)).join('\n') : null;
  });
}

function triggers(root) {
  const core = readJson(path.join(__dirname, '..', 'session-areas.json'), {}).triggers || [];
  const inst = readJson(path.join(root, '.claude', 'rules', 'session-areas.json'), {}).triggers || [];
  const out = [];
  for (const s of core.concat(inst)) { try { out.push(new RegExp(s, 'i')); } catch (e) { /* skip */ } }
  return out;
}

/** UserPromptSubmit: the operator speaks of other sessions -> the map and the order to coordinate. */
function prompt(input, now) {
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  const text = String(input.prompt || '');
  // A watch event, a peer's message or a hook's feedback arrives as a prompt too — it is no operator word
  // (measured 2026-11-08 in the alpha: a SESSIONS task-notification "… 2 sessions in …" fired the map).
  if (NOT_A_PROMPT.test(text) || PEER_TEXT.test(text) || !triggers(root).some((r) => r.test(text))) return null;
  const lines = map(root, input.session_id, now, {});
  return `<session-map>\nThe operator speaks of other sessions. Coordinate NOW, before further writes: for every peer below, `
    + 'SendMessage it (ListAgents name) what you work on and which area you take; settle each OVERLAP line by agreeing who '
    + `owns which path, and record your areas with \`${claimCmd()}\`. `
    + 'Tell the operator in one line who works on what.\n' + lines.join('\n') + '\n</session-map>';
}

function cli(argv, now) {
  const opt = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : undefined; };
  const root = opt('--root') || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  const id = opt('--session') || process.env.CLAUDE_CODE_SESSION_ID || '';
  const cmd = argv[0];
  const pos = argv.filter((a, i) => i > 0 && !a.startsWith('--') && !(argv[i - 1] || '').startsWith('--'));
  if (cmd === 'claim' || cmd === 'release') {
    if (!id) { console.error('session-areas: no session id (CLAUDE_CODE_SESSION_ID unset) — pass --session <id>'); return 2; }
    if (cmd === 'claim' && !pos[0]) { console.error('usage: session-areas.cjs claim <path> [--note <text>]'); return 2; }
    if (cmd === 'claim') {
      // A path a live peer already claimed is refused (2026-12-15, macOS instance: two sessions claimed the same
      // ledger and claim-write-gate held EACH write for the other's claim - neither could write). Equal paths only:
      // a deeper claim inside a peer's is a handed-over sub-area and wins there; a wider one loses inside the peer's.
      const want = norm(pos[0]);
      // The root of a disk is a slip (a lone `/`, an empty variable in front of one): such a claim holds every write of
      // every other session (Windows review of #1277). `C:` alone would be that drive's working folder.
      // Asked of the place a link leads to: its own spelling names the disk it stands on, not another one (review of #1279).
      // A volume mounted into the one tree of macOS and Linux is a folder like any other: a work tree can be one.
      const place = real(want);
      if (same(place, path.parse(place).root) || /^[a-z]:$/i.test(pos[0])) {
        console.error(`session-areas: ${pos[0]} is the root of a disk - not claimed, it would hold every write of every other session. `
          + 'Name the folder or the file you work on.');
        return 2;
      }
      for (const s of sessions(root, now)) {
        if (s.id === id) continue;
        const c = (s.claims || []).find((x) => same(x.path, want));
        if (c) {
          console.error(`session-areas: ${want} is claimed by the live session ${s.name}${c.note ? ` (${c.note})` : ''} - `
            + 'not claimed. Send the need to that session (SendMessage), or it releases (`session-areas.cjs release <path>`).');
          return 1;
        }
      }
    }
    withLock(root, id, () => {
    const rec = loadOwn(root, id);
    rec.claims = rec.claims || [];
    if (cmd === 'claim') {
      const p = norm(pos[0]);
      // A claim on a file is compared against written files, a claim on a folder against areas. A path that does
      // not exist yet counts as a file when it has an extension.
      let file; try { file = fs.statSync(p).isFile(); } catch (e) { file = path.extname(p) !== ''; }
      // A re-claim of the same path keeps the first claim's time: only writes older than the claim are dropped by
      // claimMeets(), and a fresh time would hide a peer's write made into the earlier claim. Release resets it.
      const prev = rec.claims.find((c) => same(c.path, p));
      rec.claims = rec.claims.filter((c) => !same(c.path, p)).concat({ path: p, file, note: opt('--note') || '', at: (prev && prev.at) || new Date(now).toISOString() });
    } else {
      rec.claims = pos[0] ? rec.claims.filter((c) => !same(c.path, pos[0])) : [];
    }
    rec.updated = new Date(now).toISOString();
    writeRecord(root, rec);
    });
  }
  if (['claim', 'release', 'show', 'overlaps'].includes(cmd)) {
    let lines = map(root, id, now, { brief: argv.includes('--brief'), peersOnly: argv.includes('--peers-only') });
    if (cmd === 'overlaps') lines = lines.filter((l) => l.startsWith('OVERLAP:'));
    if (lines.length) console.log(lines.join('\n'));
    return 0;
  }
  console.error('usage: session-areas.cjs record|prompt (hook, JSON on stdin) | claim <path> [--note <text>] | release [<path>] | show [--brief] [--peers-only] | overlaps  [--root <brain>] [--session <id>]');
  return 2;
}

if (require.main === module) {
  const argv = process.argv.slice(2);
  const now = process.env.SESSION_AREAS_NOW ? Date.parse(process.env.SESSION_AREAS_NOW) : Date.now();
  if (argv[0] === 'record' || argv[0] === 'prompt') {
    let raw = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { raw += c; });
    process.stdin.on('end', () => {
      let out = null;
      try { const input = JSON.parse(raw); out = argv[0] === 'record' ? record(input, now) : prompt(input, now); } catch (e) { out = null; }
      if (out && argv[0] === 'record') process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PostToolUse', additionalContext: out } }) + '\n');
      else if (out) process.stdout.write(out + '\n');
      process.exitCode = 0;   // no forced exit: it hung at Node shutdown after a transcript read (2026-11-23)
    });
  } else {
    process.exitCode = cli(argv, now);
  }
}

/** Who works in the checkout `top`, for shared-working-copy-guard: the live peers with their evidence (their
 *  session folder is inside it, a claim inside or around it, a recent write inside it) and whether this session
 *  claims it. A peer's record is read from its own brain (`<its cwd>/.claude-state/session-areas/`) and from
 *  `projectRoot`, so a session of another project that wrote here counts too. `livePeers` is the number of live
 *  peers the registry names: 0 means the registry could not tell (the guard then keeps its count rule).
 *  Measured 2026-12-08 on the macOS instance: a `git -C <brain>/core merge` was refused because a second session
 *  ran - one that worked only in docs/ of the brain, never in core/. */
function presenceIn(top, selfId, now, projectRoot) {
  // Paths compared as the disk names them: git gives the real path, a record may hold a link form (/tmp, /var on macOS).
  // A path that is gone (a deleted folder) keeps the real form of its nearest existing parent (same-path.cjs).
  const t = real(top);
  const reg = registry().filter((r) => alive(r.pid));
  const roots = [...new Set([projectRoot, ...reg.map((r) => r.cwd)].filter(Boolean).map(norm))];
  const recOf = (id) => {
    for (const r of roots) { const rec = readJson(path.join(stateDir(r), `${id}.json`), null); if (rec) return rec; }
    return null;
  };
  const peers = [];
  let livePeers = 0;
  for (const r of reg) {
    if (r.sessionId === selfId) continue;
    livePeers += 1;
    const name = r.name || r.sessionId.slice(0, 8);
    if (r.cwd && inside(real(r.cwd), t)) { peers.push({ name, why: 'its session folder is in this checkout', firm: true }); continue; }
    const rec = recOf(r.sessionId) || {};
    const c = (rec.claims || []).find((x) => inside(real(x.path), t) || inside(t, real(x.path)));
    if (c) { peers.push({ name, why: `claims ${tilde(c.path)}`, firm: true }); continue; }
    const w = recent(rec, now).find(([a]) => inside(real(a), t));
    if (w) peers.push({ name, why: `wrote in ${tilde(w[0])} ${ago(w[1].at, now)}`, firm: false });
  }
  const own = recOf(selfId) || {};
  const ownClaim = (own.claims || []).some((x) => inside(t, real(x.path)));
  return { peers, ownClaim, livePeers };
}

module.exports = { registry, alive, areasFromCall, overlaps, record, prompt, map, sessions, talkedTo, talkedWith, isTurnEndLine, claimCmd, presenceIn };
