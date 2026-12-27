#!/usr/bin/env node
'use strict';
/**
 * live-peer-write-gate.cjs - PreToolUse (mcp__.*): a write into a live tool is held while ANOTHER live session of this
 * machine wrote to the same tool within the last minutes. Two sessions that build in one running program (a node network,
 * a scene, a composition) overwrite each other, and the program keeps no history that would tell.
 *
 * WHY (operator 2026-12-03, translated: "you may build there, only take care: when another session is active in it, we
 * must avoid conflicts"). Local alpha on the macOS instance 2026-12-04 to 2026-12-23: 11 holds on three days, eight of them
 * while a peer's write was 0 to 7 minutes old. False ones changed the gate: a session that had handed the tool over in a
 * message (2026-12-05), and three holds on a peer's call that a gate had refused (2026-12-18) - two sessions held each other
 * by their refused attempts. A call that never ran is no write.
 *
 * WHICH tools: instance data, .claude/rules/live-peer-write.json
 *   { "window_min": 30, "tools": [ { "name": "<tool>", "write": "^mcp__(<server>)__(<write call>|...)$" } ] }
 * Group 1 of `write` is the server (without a group: the server part of the name): only the same server collides. No file or no tools = nothing is held,
 * and nobody is asked for one: most brains run one session per live tool.
 *
 * Measured from the peers' own transcripts (registry ~/.claude/sessions, live pid). A call `write` does not match is never
 * held; a tool with several actions is judged by its name, its reading action too. Released by ANY delivered message of the
 * peer to this session after its last write, also under a name it had until then (`formerNames` of its session record,
 * 2026-12-23, seen on Windows): the words are the asking session's to read, a "no" is one. The hold ends by
 * itself with the window. No marker opens it: the ways out are those two, or the end of the other session.
 * Not seen: a person working in the tool by hand, a sub-agent's calls (their own transcript), a session on another machine.
 * A failure of this gate lets the call pass. Fixture: scripts/test-live-peer-write-gate.cjs
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const { exit } = require('./hook-exit.cjs');
const { registry, alive, talkedWith } = require('./session-areas.cjs');

const TAIL_BYTES = 2 * 1024 * 1024;
const TAIL_MAX = 64 * 1024 * 1024;

function config(root) {
  let raw;
  try { raw = fs.readFileSync(path.join(root, '.claude', 'rules', 'live-peer-write.json'), 'utf8'); } catch (e) { return null; }   // CHECK-OK: no file = the gate is not used here
  const d = JSON.parse(raw.replace(/^\uFEFF/, ''));
  return { windowMs: (Number(d.window_min) || 30) * 60e3, writes: (d.tools || []).filter((t) => t.write).map((t) => new RegExp(t.write)) };
}

/** The server a tool name writes to, or ''. */
function target(name, writes) {
  for (const r of writes) { const m = r.exec(name || ''); if (m) return m[1] || String(name).split('__')[1] || m[0]; }
  return '';
}

/** A session's transcript from `since` on as records, whichever project folder it lies in. Read from the end, further back
 *  until a record is older: one image result can be larger than the first read (2 % of the window time over 21 days). */
function records(id, since) {
  const base = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'projects');
  const file = fs.readdirSync(base).map((d) => path.join(base, d, `${id}.jsonl`)).find((f) => fs.existsSync(f));
  if (!file) return [];
  const fd = fs.openSync(file, 'r');
  try {
    const size = fs.fstatSync(fd).size;
    for (let len = Math.min(size, TAIL_BYTES); ; len = Math.min(size, len * 4)) {
      const buf = Buffer.alloc(len);
      fs.readSync(fd, buf, 0, len, size - len);
      const recs = buf.toString('utf8').split('\n').flatMap((l) => { try { return [JSON.parse(l)]; } catch (e) { return []; } });   // CHECK-OK: the first line of a tail is cut
      const first = recs.find((r) => Date.parse(r.timestamp || ''));
      if (len >= size || len >= TAIL_MAX || (first && Date.parse(first.timestamp) < since)) return recs;
    }
  } finally { fs.closeSync(fd); }
}

/** The error result of a call that never reached the tool: a hook, the permission layer or the person stopped it. Any
 *  other error came from the tool, which may have written before it failed. */
const NEVER_RAN = /^\s*(?:Error:\s*)?(?:PreToolUse:\S+ hook error|Permission (?:for this action|to use )[\s\S]{0,400}?\bdenied\b|The user doesn't want to proceed)/;

function errors(recs) {
  const out = new Map();
  for (const r of recs) {
    const c = r.type === 'user' && r.message && r.message.content;
    for (const b of Array.isArray(c) ? c : []) {
      if (b && b.type === 'tool_result' && b.is_error) out.set(b.tool_use_id, typeof b.content === 'string' ? b.content : (b.content || []).map((x) => (x && x.text) || '').join(' '));
    }
  }
  return out;
}

/** Time of the peer's newest write to `server` after its last message to `me`, or 0. */
function openWrite(recs, server, writes, me) {
  const failed = errors(recs);
  let write = 0;
  for (const r of recs) {
    const at = Date.parse(r.timestamp || '') || 0;
    if (!at) continue;   // a record without a time repeats earlier blocks, it is no event
    const c = r.message && r.message.content;
    for (const b of r.type === 'assistant' && Array.isArray(c) ? c : []) {
      if (!b || b.type !== 'tool_use') continue;
      if (b.name === 'SendMessage') {
        const to = String((b.input || {}).to || '').replace(/\s*\[[^\]]*\]\s*$/, '');
        // a former name counts up to its `until` only: later it can be another session's
        if (me && !failed.has(b.id) && (talkedWith(new Set([to]), me) || (me.former || []).some((f) => f && f.name === to && at <= f.until))) write = 0;
      } else if (target(b.name, writes) === server && !(failed.has(b.id) && NEVER_RAN.test(failed.get(b.id)))) write = at;
    }
  }
  return write;
}

/** The refusal, or null. */
function decide(tool, id, cfg, now = Date.now(), reg = registry(), read = records) {
  const server = cfg && target(tool, cfg.writes);
  if (!server) return null;
  const mine = reg.find((r) => r.sessionId === id);
  const me = mine && { name: mine.name || '', pid: mine.pid, sock: mine.messagingSocketPath || '', former: Array.isArray(mine.formerNames) ? mine.formerNames : [] };
  for (const p of reg) {
    if (!p.sessionId || p.sessionId === id || (mine && String(p.pid) === String(mine.pid)) || !alive(p.pid)) continue;
    const at = openWrite(read(p.sessionId, now - cfg.windowMs), server, cfg.writes, me);
    if (!at || now - at >= cfg.windowMs) continue;
    return `LIVE-PEER-WRITE: session ${p.name || p.sessionId.slice(0, 8)} wrote to ${server} ${Math.round((now - at) / 60e3)} min ago. `
      + 'Do not build into its open work: ask it for the tool with SendMessage (ListAgents) - any answer releases this hold, so read it: a no stays a no -, work in '
      + `a file of your own, or go on with something else until it has been quiet for ${cfg.windowMs / 60e3} min.`;
  }
  return null;
}

function main() {
  let raw = '';
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    const d = JSON.parse(raw);
    const root = process.env.CLAUDE_PROJECT_DIR || d.cwd || process.cwd();
    const reason = decide(d.tool_name, d.session_id, config(root));
    if (reason) process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
    exit(0);
  });
}

if (require.main === module) main();

module.exports = { config, decide, openWrite, target };
