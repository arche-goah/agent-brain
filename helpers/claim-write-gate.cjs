#!/usr/bin/env node
/**
 * claim-write-gate.cjs — PreToolUse (Write|Edit|MultiEdit|NotebookEdit|Bash): a claim is exclusive. A session does not write
 * into a path that another LIVE session of the same brain has claimed (`session-areas.cjs claim`).
 *
 * WHY (operator order 2026-11-09, translated): coordinating between sessions means splitting areas and responsibility —
 * one does this, the other does something else; never both working on the same topic. This is a general rule and
 * belongs into the core as a mechanism. Measured that day on the macOS instance: one session had claimed the shopping
 * list, a second session "coordinated" by relaying its own shopping decisions to the first one to write them down — two
 * sessions on one topic. session-areas.cjs only TOLD about a write into a peer's claim; nothing held it, so a claim
 * meant nothing.
 *
 * Rule: a write into a file inside a path that a live peer claimed (same project root) is denied, naming the owner and
 * the way on: send the need to the owner, or the owner releases, or the operator reassigns the area. An own claim that is
 * deeper than the peer's (a sub-area handed over) wins. A peer whose process is gone does not count (sessions() deletes
 * its record). Fails open: a hook error is silence.
 *
 * Measurement: `.claude-state/claim-write-gate.jsonl` {at, session, decision, file, owner}.
 * Test: scripts/test-claim-write-gate.sh
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const { sessions } = require('./session-areas.cjs');
const { norm, inside, between } = require('./same-path.cjs');
const { writeTargets } = require('./shell-segments.cjs');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list

// A link at one of these places counts too: what it leads to is then written by every close.
// Written by every closing session by construction (working-rules #12; the paths session-closing.sh, the session-close
// skill and memory-sync.cjs write): no claim makes them one session's (2026-12-14, macOS instance: a project session's
// close was held from its session-log lines because the main session had claimed docs/maintenance).
const BY_CONSTRUCTION = ['docs/maintenance/session-log.md', '.claude/HANDOFF.md', 'docs/memory-snapshot'];

function log(root, rec) {
  try {
    const dir = path.join(root, '.claude-state');
    fs.mkdirSync(dir, { recursive: true });
    fs.appendFileSync(path.join(dir, 'claim-write-gate.jsonl'), JSON.stringify({ at: new Date().toISOString(), ...rec }) + '\n');
  } catch (e) { /* best effort */ }
}

let raw = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { raw += c; });
process.stdin.on('end', () => {
  try {
    const input = JSON.parse(raw);
    const ti = input.tool_input || {};
    const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
    // A shell write is a write too (2026-12-05, macOS instance: a `python3 -c` write went into a ledger another session
    // had claimed; this gate saw only Write/Edit). The targets come from the command's structure (shell-segments
    // writeTargets): redirections, tee, cp/mv destinations, sed -i, inline code that writes - never a quoted pattern.
    const targets = isShell(input.tool_name)
      // PowerShell reads a backslash as a separator on every OS
      ? writeTargets(String(ti.command || ''), input.cwd || root).map((t) => (input.tool_name === 'PowerShell' ? t.replace(/\\/g, '/') : t))
      : [ti.file_path || ti.notebook_path].filter(Boolean);
    if (!targets.length) hookExit(0);
    const me = input.session_id || process.env.CLAUDE_CODE_SESSION_ID || '';
    const now = process.env.SESSION_AREAS_NOW ? Date.parse(process.env.SESSION_AREAS_NOW) : Date.now();
    const all = sessions(root, now);
    // a record with an entry that is no claim keeps its other claims (Windows review of #1269: `claims: [null, ...]` let all pass)
    const claims = (s) => (Array.isArray(s && s.claims) ? s.claims : []).filter((c) => c && c.path && typeof c.path === 'string');
    const mine = claims(all.find((s) => s.id === me));
    for (const file of targets) {
    const f = norm(file);
    for (const p of all) {
      if (p.id === me) continue;
      for (const c of claims(p)) {
        const cp = norm(c.path);
        if (!inside(f, cp)) continue;   // first: without a claim of a peer the disk is not asked
        if (mine.some((o) => between(f, o.path, cp))) continue;   // deeper by place, not by length
        if (BY_CONSTRUCTION.some((b) => inside(f, path.join(root, b)))) continue;
        log(root, { session: me, decision: 'deny', file: f, owner: p.name });
        const reason = `CLAIM: ${f} lies in ${cp}, claimed by the live session ${p.name}${c.note ? ` ("${c.note}")` : ''}. `
          + 'One topic, one owner: do not write there. Send the need to the owner (SendMessage: what, why, deadline) — '
          + 'or the owner releases (`session-areas.cjs release <path>`) / the operator reassigns the area.';
        process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
        hookExit(0);
      }
    }
    }
  } catch (e) { /* fail open */ }
  hookExit(0);
});
