#!/usr/bin/env node
'use strict';
/**
 * live-peer-write-gate.cjs - PreToolUse (mcp__.*): a write into a live tool is held while ANOTHER live session of this
 * machine wrote to the same tool within the last minutes. Two sessions that build in one running program (a node network,
 * a scene, a composition) overwrite each other, and the program keeps no history that would tell.
 *
 * WHY (operator 2026-12-03, translated: "you may build there, only take care: when another session is active in it, we
 * must avoid conflicts"). Local alpha on the macOS instance 2026-12-04 to 2026-12-23: 15 holds on three days, each while a
 * peer's write was 0 to 7 minutes old. Two false ones changed the gate: a session that had handed the tool over in a
 * message (2026-12-05), and a hand-over followed by the giving session's own check calls (2026-12-18).
 *
 * WHICH tools: instance data, .claude/rules/live-peer-write.json
 *   { "window_min": 30, "tools": [ { "name": "<tool>", "write": "^mcp__(<server>)__(<write call>|...)$" } ] }
 * Group 1 of `write` is the server: only the same server collides. No file or no tools = nothing is held,
 * and nobody is asked for one: most brains run one session per live tool.
 *
 * Measured from the peers' own transcripts (registry ~/.claude/sessions, live pid). Reads are never held. Released by a
 * message of the peer to this session after its last write. A write up to GRACE_MS after that message leaves it standing
 * unless an operator prompt lies between: it is the giving turn's own tail. The hold ends by itself with the window.
 * Not seen: a person working in the tool by hand, a sub-agent's calls (their own transcript), a session on another machine.
 * A failure of this gate lets the call pass. Fixture: scripts/test-live-peer-write-gate.cjs
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const { exit } = require('./hook-exit.cjs');
const { registry, alive, talkedWith } = require('./session-areas.cjs');

const GRACE_MS = 120e3;
const TAIL_BYTES = 2 * 1024 * 1024;

function config(root) {
  let raw;
  try { raw = fs.readFileSync(path.join(root, '.claude', 'rules', 'live-peer-write.json'), 'utf8'); } catch (e) { return null; }   // CHECK-OK: no file = the gate is not used here
  const d = JSON.parse(raw.replace(/^\uFEFF/, ''));
  return { windowMs: (Number(d.window_min) || 30) * 60e3, writes: (d.tools || []).filter((t) => t.write).map((t) => new RegExp(t.write)) };
}

/** The server a tool name writes to, or ''. */
function target(name, writes) {
  for (const r of writes) { const m = r.exec(name || ''); if (m) return m[1] || m[0]; }
  return '';
}

/** The end of a session's transcript as records, whichever project folder it lies in. */
function records(id) {
  const base = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'projects');
  const file = fs.readdirSync(base).map((d) => path.join(base, d, `${id}.jsonl`)).find((f) => fs.existsSync(f));
  if (!file) return [];
  const fd = fs.openSync(file, 'r');
  try {
    const size = fs.fstatSync(fd).size, len = Math.min(size, TAIL_BYTES), buf = Buffer.alloc(len);
    fs.readSync(fd, buf, 0, len, size - len);
    return buf.toString('utf8').split('\n').flatMap((l) => { try { return [JSON.parse(l)]; } catch (e) { return []; } });   // CHECK-OK: the first line of a tail is cut
  } finally { fs.closeSync(fd); }
}

function isPrompt(r) {
  if (r.type !== 'user' || r.isMeta || r.isSidechain) return false;
  const c = r.message && r.message.content;
  if (typeof c === 'string') return !/^\s*<(command|local-command|task-notification|system-reminder)/.test(c);
  return Array.isArray(c) && c.length > 0 && c.every((b) => b && b.type === 'text');
}

/** Time of the peer's newest write to `server` that no hand-over to `me` covers, or 0. */
function openWrite(recs, server, writes, me) {
  let write = 0, handed = 0;
  for (const r of recs) {
    const at = Date.parse(r.timestamp || '') || 0;
    if (!at) continue;   // a record without a time repeats earlier blocks, it is no event
    if (handed && isPrompt(r)) handed = 0;   // the turn that handed over is done
    const c = r.message && r.message.content;
    for (const b of r.type === 'assistant' && Array.isArray(c) ? c : []) {
      if (!b || b.type !== 'tool_use') continue;
      if (b.name === 'SendMessage' && me && talkedWith(new Set([String((b.input || {}).to || '').replace(/\s*\[[^\]]*\]\s*$/, '')]), me)) {
        handed = at;
        write = 0;
      } else if (target(b.name, writes) === server && !(handed && at - handed <= GRACE_MS)) write = at;
    }
  }
  return write;
}

/** The refusal, or null. */
function decide(tool, id, cfg, now = Date.now(), reg = registry(), read = records) {
  const server = cfg && target(tool, cfg.writes);
  if (!server) return null;
  const mine = reg.find((r) => r.sessionId === id);
  const me = mine && { name: mine.name || '', pid: mine.pid, sock: mine.messagingSocketPath || '' };
  for (const p of reg) {
    if (!p.sessionId || p.sessionId === id || (mine && String(p.pid) === String(mine.pid)) || !alive(p.pid)) continue;
    const at = openWrite(read(p.sessionId), server, cfg.writes, me);
    if (!at || now - at >= cfg.windowMs) continue;
    return `LIVE-PEER-WRITE: session ${p.name || p.sessionId.slice(0, 8)} wrote to ${server} ${Math.round((now - at) / 60e3)} min ago. `
      + 'Do not build into its open work: ask it for the tool with SendMessage (ListAgents) - its answer releases this hold -, work in '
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
