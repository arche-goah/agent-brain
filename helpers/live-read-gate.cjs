#!/usr/bin/env node
/**
 * live-read-gate.cjs — PreToolUse: a LIVE system is not touched before its mandatory
 * reading has been read IN THIS SESSION — completely, not in part.
 *
 * WHY (operator order on the proving instance, 2026-09-02, after an incident the same
 * day): the agent probed a live network with ad-hoc pings and MCP calls, diagnosed
 * "device down" and asked the operator to restart it — without having read the domain
 * ledger whose first section exists exactly to prevent false "unreachable" diagnoses.
 * The prose rule "read the ledger before any work on this system" had stood in the
 * instance's CLAUDE.md for weeks. Prose is a resolution; this hook is the carrier.
 *
 * WHAT COUNTS AS READ: the DELIVERED line windows of `Read` results on the required file,
 * taken together, cover the whole file as it is now. The harness records for every Read
 * what it actually delivered (`toolUseResult.file`: startLine, numLines, totalLines), and
 * that record is the measurement — never the call. Two gaps were closed on the proving
 * instance before this port:
 *  1. The first version looked at the CALL ("Read without offset/limit = complete"), while
 *     the harness caps a single read by tokens: on a 1468-line ledger it delivered lines
 *     1-426 and the gate opened at 29 % (coherence scan 2026-09-18). The same fix ends the
 *     opposite failure — a session paging through with offset/limit counted as "partial"
 *     forever.
 *  2. The first version scanned only the last 16 MB of the transcript; a session with
 *     many image captures pushed its own reads out of that window and the gate blocked
 *     work whose reading had happened (2026-09-02). The whole transcript is walked now.
 * A Bash `cat` counts only for a file small enough that Bash output is not truncated, and only by its OUTPUT: the
 * tool_result of that call must be no error and carry the whole file (a pipe, a redirect or a failed cat is no read).
 * grep/head/sed/tail never count. The transcript is the source — per session, so an
 * earlier session's read does not carry, and a forked subagent has its own transcript
 * and must read for itself.
 *
 * KNOWN LIMITS, stated rather than hidden:
 *  - Coverage is measured in LINE NUMBERS against the file's current length. Lines
 *    appended after the read are caught (they were never delivered); a file REWRITTEN in
 *    place to the same or a shorter length is not. Invalidating every window on any
 *    change would punish the session's own small edits to the ledger with a full re-read
 *    each time, so the lenient side was chosen on purpose.
 *  - Paths are compared by the name the disk gives (same-path.cjs): a Read through a link or an
 *    8.3 short name counts (2026-12-23, Windows review of #1263). A Git Bash form
 *    (`cat /c/...`) does not resolve to the native path and simply does not count — the
 *    gate fails CLOSED there, and a Read satisfies it. So does a `cat` that gives the file another name.
 *
 * WHICH tools are live and WHICH files they require is INSTANCE DATA:
 *   <project>/.claude/rules/live-read.json
 *   { "domains": [ { "name", "tools": [regex on tool name], "bash": [regex on the Bash
 *     command], "paths": [regex on the file a Write/Edit targets],
 *     "required": [ { "path": "<project-relative | absolute | ~/...>", "label" } ] } ] }
 * `paths` (2026-12-23): a change for a live system can reach it through the operator's hand - a command block written as
 * a file and pasted by them. Measured on the macOS instance: a router rule was written 34 s after the request, with the
 * network overview only searched and no print of the chain; every check looked at commands, none at the file. The path
 * is resolved, then matched with forward slashes on every OS; a `\\` in the pattern is read as one of them. A block given only in chat is not seen. A required file
 * must not match its own domain's `paths` while it does not exist yet: the write that would create it is held.
 * Template: templates/rules-instance/live-read.json (ships with no domains).
 * No file → silent no-op. Broken file → no-op, logged to .claude-state/live-read-gate.log
 * (fail-open: a read-only hook must never take the session hostage over its own config).
 * INERT-WITHOUT: .claude/rules/live-read.json domains
 *   (read by scripts/hook-coverage.py: wired with no file or no domains = reported, unless the
 *   file says why in `"inert_ok": "<reason>"` — e.g. a brain with no live systems)
 * The settings matcher must cover every tool a domain names; hooks/pretool-gates.json wires
 * `Bash|PowerShell|mcp__.*|Write|Edit|MultiEdit|NotebookEdit`, an instance gating other tools widens it.
 *
 * No bypass marker on purpose. Reading the file is ONE tool call; an emergency that
 * cannot afford it does not exist — the incident that motivated this gate was itself a
 * "quick look".
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const os = require('os');
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list
const same = require('./same-path.cjs');

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const LOG = path.join(ROOT, '.claude-state', 'live-read-gate.log');
// Bash output is truncated around 30k characters; a `cat` of anything bigger proves nothing.
const CAT_MAX_BYTES = 24 * 1024;

function log(line) {
  try { fs.appendFileSync(LOG, `${new Date().toISOString()} ${line}\n`); } catch (_) {}
}

function expand(p) {
  if (p.startsWith('~/')) return path.join(os.homedir(), p.slice(2));
  return path.isAbsolute(p) ? p : path.join(ROOT, p);
}

/** Comparable form of a path. */
const key = (p) => same.key(expand(String(p)));

function rx(list, write = (s) => s) {
  return (typeof list === 'string' ? [list] : Array.isArray(list) ? list : [])
    .filter((s) => typeof s === 'string')   // an object as a pattern would be the character class of "[object Object]"
    .map(write)
    .map((s) => { try { return new RegExp(s, 'i'); } catch (e) { log(`BAD-REGEX ${s}: ${e.message}`); return null; } })
    .filter(Boolean);
}

function loadDomains() {
  const p = path.join(ROOT, '.claude', 'rules', 'live-read.json');
  let text;
  try { text = fs.readFileSync(p, 'utf8'); } catch (_) { return []; } // no file: inert, silent
  let raw;
  try { raw = JSON.parse(text); } catch (e) { log(`BAD-CONFIG ${p}: ${e.message}`); return []; }
  return (Array.isArray(raw.domains) ? raw.domains : [])
    .filter((d) => d && d.name && Array.isArray(d.required) && d.required.length)
    .map((d) => ({
      name: d.name,
      tools: rx(d.tools),
      bash: rx(d.bash),
      // a path is matched with forward slashes, so a separator written as a backslash never matched (2026-12-23)
      paths: rx(d.paths, (s) => s.replace(/\\\\/g, '/')),
      required: d.required
        .filter((r) => r && r.path)
        .map((r) => ({ path: path.resolve(expand(r.path)), shown: r.path, label: r.label || '' })),
    }));
}

/**
 * Walk the WHOLE transcript line by line in fixed chunks. Lines are pre-filtered by a
 * cheap substring test before any JSON.parse, so a large transcript costs a scan, not a
 * parse.
 */
function eachLine(file, wanted, fn) {
  const fd = fs.openSync(file, 'r');
  const buf = Buffer.alloc(4 * 1024 * 1024);
  let carry = '';
  try {
    for (;;) {
      const n = fs.readSync(fd, buf, 0, buf.length, null);
      if (!n) break;
      const parts = (carry + buf.toString('utf8', 0, n)).split('\n');
      carry = parts.pop();
      for (const l of parts) if (l && wanted(l)) fn(l);
    }
    if (carry && wanted(carry)) fn(carry);
  } finally { fs.closeSync(fd); }
}

/**
 * What this session has read of the required files:
 *   windows: Map<key, [first, last][]>  — line windows the harness DELIVERED
 *   cats:    Set<key>                   — files whose Bash `cat` OUTPUT carried the whole file
 *   tried:   Set<key>                   — a cat ran, its output did not
 *   failed:  [message]                  — transcripts that could not be read to their end
 */
// A `cat` counts by the OUTPUT the tool delivered, never by the call (weak-checks audit 2026-11-29, measured on
// copies: `cat <ledger> | head -1`, `cat <ledger> > /dev/null` and a cat whose result was an error each opened the
// gate). The call is remembered by its tool_use id; it counts only when the tool_result with that id is no error and
// carries the file's whole current text (trailing whitespace aside).
function resultText(b) {
  if (typeof b.content === 'string') return b.content;
  return (Array.isArray(b.content) ? b.content : []).filter((x) => x && x.type === 'text').map((x) => x.text || '').join('\n');
}
function deliveredWhole(file, text) {
  let want;
  try { want = fs.readFileSync(file, 'utf8').replace(/\s+$/, ''); } catch (_) { return false; }  // CHECK-OK: an unreadable file was not delivered whole: false keeps the read gate holding (strict side)
  return !!want && String(text).includes(want);
}

function readEvidence(transcriptPaths, requiredPaths) {
  const names = [...new Set(requiredPaths.map((p) => path.basename(p)))];
  const byKey = new Map(requiredPaths.map((p) => [key(p), p]));
  const windows = new Map();
  const cats = new Set();
  const tried = new Set(); // a cat was called, its output did not carry the whole file
  const pending = new Map(); // tool_use id -> [keys of required files its cat named]
  // the harness's record of a Read names the file as it was asked for, which can be another name of it
  const readAs = (l) => { const m = /"filePath":("(?:[^"\\]|\\.)*")/.exec(l);
    if (!m) return false;
    // a line cut off or damaged is no read; thrown on, it ended the gate and let every live tool pass (second read of #1269)
    try { return byKey.has(key(JSON.parse(m[1]))); } catch (e) { return false; }   // CHECK-OK: such a line counts as no read, the hold stays
  };
  const wanted = (l) => names.some((n) => l.includes(n)) || readAs(l)
    || (pending.size > 0 && l.includes('tool_result') && [...pending.keys()].some((id) => l.includes(id)));
  // One record of an unknown shape counts as no read and is skipped alone: an error that left this loop let every live
  // tool pass for the rest of the session (Windows review of #1269: an assistant record whose content is [null, ...]).
  const failed = [];   // each transcript alone: the main one can prove the read a broken sub-agent one cannot
  for (const transcriptPath of transcriptPaths) {
    try {
      eachLine(transcriptPath, wanted, (line) => {
        try { take(JSON.parse(line)); } catch (_) { /* no read */ }   // CHECK-OK: the hold stays, the strict side
      });
    } catch (e) { failed.push(e.message); }
  }
  return { windows, cats, tried, failed };

  function take(d) {
    const um = d.message;
    if (um && um.role === 'user' && Array.isArray(um.content)) {
      for (const b of um.content) {
        if (!b || b.type !== 'tool_result' || !pending.has(b.tool_use_id)) continue;
        const keys = pending.get(b.tool_use_id);
        pending.delete(b.tool_use_id);
        if (b.is_error) { keys.forEach((k) => tried.add(k)); continue; }
        const text = resultText(b);
        for (const k of keys) { if (deliveredWhole(byKey.get(k), text)) cats.add(k); else tried.add(k); }
      }
    }
    // (a) the harness's own record of a Read result: what was actually delivered
    const f = d.toolUseResult && d.toolUseResult.file;
    if (f && f.filePath && Number(f.numLines) > 0) {
      const k = key(f.filePath);
      const first = Number(f.startLine || 1);
      const w = windows.get(k) || [];
      w.push([first, first + Number(f.numLines) - 1]);
      windows.set(k, w);
    }
    // (b) a Bash `cat <file>` call; sed -n, head, grep are partial by construction
    const msg = d.message;
    if (!msg || msg.role !== 'assistant' || !Array.isArray(msg.content)) return;
    for (const b of msg.content) {
      if (!b || b.type !== 'tool_use' || !isShell(b.name) || !b.input || typeof b.input.command !== 'string') continue;
      const m = b.input.command.match(/(?:^|[;&|]\s*)cat\s+(?:-[A-Za-z]+\s+)*("[^"]+"|'[^']+'|\S+)/g);
      const keys = [];
      for (const hit of m || []) {
        const file = hit.replace(/^.*?cat\s+(?:-[A-Za-z]+\s+)*/, '').replace(/^["']|["']$/g, '');
        if (byKey.has(key(file))) keys.push(key(file));
      }
      if (keys.length && b.id) pending.set(b.id, keys);
    }
  }
}

/** Line count the way the harness counts it (a trailing newline does not open a new line). */
function lineCount(file) {
  const t = fs.readFileSync(file, 'utf8');
  if (!t) return 0;
  const n = t.split('\n').length;
  return t.endsWith('\n') ? n - 1 : n;
}

/** First line (1-based) not covered by the union of windows, or 0 when 1..total is covered. */
function firstGap(wins, total) {
  let next = 1;
  for (const [a, b] of [...wins].sort((x, y) => x[0] - y[0])) {
    if (a > next) break;
    if (b >= next) next = b + 1;
  }
  return next > total ? 0 : next;
}

/** '' when the required file counts as read, otherwise the reason (shown to the agent). */
function unreadReason(req, ev) {
  let total, size;
  try { total = lineCount(req.path); size = fs.statSync(req.path).size; } catch (_) {
    return 'file does not exist — fix .claude/rules/live-read.json, the gate cannot be satisfied';
  }
  const k = key(req.path);
  if (ev.cats.has(k) && size <= CAT_MAX_BYTES) return '';
  const wins = ev.windows.get(k) || [];
  if (!wins.length) {
    if (ev.cats.has(k)) return `cat does not count here: ${size} bytes exceed what Bash returns untruncated — use Read`;
    return ev.tried && ev.tried.has(k)
      ? `a cat ran, but its output did not carry the whole file (piped, redirected or failed) — use Read (${total} lines)`
      : `not read yet (${total} lines)`;
  }
  const gap = firstGap(wins, total);
  if (!gap) return '';
  const got = [...wins].sort((x, y) => x[0] - y[0]).map(([a, b]) => `${a}-${b}`).join(', ');
  return `only lines ${got} of ${total} were delivered — continue with Read offset=${gap}`;
}

function deny(reason) {
  console.log(JSON.stringify({
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason: reason,
    },
  }));
  hookExit(0);
}

let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { input += c; });
process.stdin.on('end', () => {
  let hook;
  try { hook = JSON.parse(input); } catch (_) { hookExit(0); }
  const tool = String(hook.tool_name || '');
  const cmd = (tool === 'Bash' || tool === 'PowerShell') ? String((hook.tool_input || {}).command || '') : '';

  const ti = hook.tool_input || {};
  // resolved first: `x/../blocks/y` and a path relative to the call's folder are the same file
  const written = /^(Write|Edit|MultiEdit|NotebookEdit)$/.test(tool) ? String(ti.file_path || ti.notebook_path || '') : '';
  const target = written && path.resolve(String(hook.cwd || ROOT), written.replace(/\\/g, '/')).replace(/\\/g, '/');

  // Another name of the same file (a link, an 8.3 short name; blanks, dots and a stream suffix that Windows trims) is
  // held too: the write through it landed in the guarded file (Windows review of #1259). Asked of the disk only when a
  // domain has `paths` (2026-12-23): every other write is none of this gate's business
  const domains = loadDomains();
  const names = target && domains.some((d) => d.paths.length) ? [target, same.real(target)].flatMap((p) => [p, p.replace(/(?::[^/]*|[ .]+)$/, '')]) : [];

  const hits = domains.filter((d) => d.tools.some((r) => r.test(tool))
    || (cmd && d.bash.some((r) => r.test(cmd))) || d.paths.some((r) => names.some((n) => r.test(n))));
  if (!hits.length) hookExit(0);
  // Without a transcript that can be read the reads cannot be proven; a live tool goes to the human instead of through
  // silently (weak-checks run 2026-11-29, G5: rc 0 and a log line nobody sees in the turn - the header promises no bypass).
  const ask = (why) => {
    console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'ask',
      permissionDecisionReason: `live-read-gate: no readable transcript (${why}), so the required reading for ${hits.map((d) => d.name).join(', ')} cannot be checked - confirm only if those files were read in this session` } }));
    hookExit(0);
  };
  if (!hook.transcript_path || !fs.existsSync(hook.transcript_path)) { log(`NO-TRANSCRIPT tool=${tool}`); ask('there is none'); }

  // A sub-agent's own Reads land in ITS transcript (<session>/subagents/agent-<id>.jsonl), while the
  // hook input names the session's transcript: the agent read the file and was refused anyway
  // (2026-11-12, measured: Read 07:34:10 in the sub-agent transcript, deny 07:34:13). Both count.
  const sources = [hook.transcript_path];
  if (hook.agent_id) {
    const sub = path.join(path.dirname(hook.transcript_path), path.basename(hook.transcript_path, '.jsonl'),
      'subagents', `agent-${String(hook.agent_id).replace(/[^\w-]/g, '')}.jsonl`);
    if (fs.existsSync(sub)) sources.push(sub); else log(`NO-SUBAGENT-TRANSCRIPT agent=${hook.agent_id}`);
  }
  let ev;
  const unreadable = (e) => { log(`ERR ${e}`); ask('the transcript could not be read to its end'); };
  try { ev = readEvidence(sources, hits.flatMap((d) => d.required.map((r) => r.path))); } catch (e) { unreadable(e.message); }

  const missing = [];
  for (const d of hits) {
    for (const r of d.required) {
      const why = unreadReason(r, ev);
      if (why) missing.push({ domain: d.name, why, ...r });
    }
  }
  if (!missing.length) hookExit(0);
  if (ev.failed.length) unreadable(ev.failed.join('; '));

  const list = missing.map((m) =>
    `  - [${m.domain}] ${m.path}${m.label ? `   (${m.label})` : ''}\n      → ${m.why}`).join('\n');
  log(`BLOCKED tool=${tool} ${cmd ? 'cmd=' + cmd.slice(0, 120) : target ? 'path=' + target : ''} missing=${missing.map((m) => `${m.shown} [${m.why}]`).join(',')}`);
  deny(
    `LIVE-READ-GATE: "${tool}" ${target ? 'writes a file for' : 'touches'} a live system whose mandatory reading has not been ` +
    `read in this session.\n\nRead COMPLETELY first — what counts is what the Read tool DELIVERED, ` +
    `so a long file needs several Reads with offset/limit until every line is covered:\n${list}\n\n` +
    'grep/head/sed never count. ' +
    'Then repeat the call unchanged. This gate has no bypass marker on purpose — reading ' +
    'the file is one tool call (instance data: .claude/rules/live-read.json).'
  );
});
