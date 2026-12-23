#!/usr/bin/env node
/**
 * ONE Stop hook that runs the others and reports their findings TOGETHER.
 *
 * Why (operator, 2026-08-20): seven Stop hooks each wrote their own block, so a turn
 * that tripped three of them buried the answer under ~20 lines of machine text in three
 * separate slabs. The rounds do not change — the gates fire in parallel and their
 * feedback arrives bundled, so it was one re-issue before and it is one now. What
 * changes is what the operator has to read.
 *
 * Each check keeps its own file, its own detection and its own fixtures. This
 * dispatcher feeds every one of them the SAME stdin payload, collects whoever blocks,
 * and compresses each block into one line. The long form of a rule belongs in the hook
 * header and the rule files, not in every message.
 *
 * WHICH checks run is INSTANCE DATA, never code: `.claude/rules/stop-checks.json`.
 * That file is also where the operator's language lives — labels, the header, and the
 * per-check phrasing. The engine itself carries no wording beyond an English fallback,
 * which is what lets the same file serve a brain that speaks something else.
 *
 * Config shape (array under "checks", first match wins, order = display order):
 *   {
 *     "header": "STOP-CHECKS ({n})",        // optional, only used for 2+ findings
 *     "reissueLine": "Re-issue the whole ...", // optional, closing line of every block;
 *                                          //   "", false, null or 0 = off (see RE-ISSUE LINE)
 *     "checks": [{
 *       "label":   "CLASS",                 // what the operator reads
 *       "marker":  "CLASS-GATE",            // the check's id: log name, legacy echo token
 *       "cmd":     "core/helpers/class-gate.cjs",   // relative to the project root
 *       "mode":    "block" | "record",      // record = never blocks, writes a log
 *       "args":    ["--record"],            // optional argv for the child
 *       "extract": "Touched this turn:\\s*(.+)",    // optional capture from the block
 *       "template":"{1} -> class? register?",       // {1}.. = capture groups
 *       "basename": true,                   // optional: paths in {1} to basenames
 *       "onNotification": "skip",           // optional: sit out notification turns
 *       "onReissue": "run",                 // optional: also run on the re-issue pass
 *       "scope": {"tools": "mcp__x.*", "paths": ["dir"]}  // optional: only where the session used them (check-scope.cjs)
 *     }]
 *   }
 *
 * RE-ISSUE PASS (stop_hook_active). By default the dispatcher stays silent once a stop hook
 * has blocked in the turn — a re-issue passes. A check whose point is that a repetition must
 * NOT pass (stoppen-gate since 2026-10-15: an operator decision re-issued as closing prose
 * instead of through the question tool) opts in with `"onReissue": "run"`; only those checks
 * run then, and each judges the re-issue itself. A check may also answer without blocking but
 * with a `systemMessage` (a loud let-through); the dispatcher forwards it to the operator.
 *
 * Three properties that are easy to lose and were built in deliberately:
 *
 *  - COOLDOWNS KEEP WORKING. Every gate reads its own echo back out of the replayed
 *    feedback to know it just fired. Each check gets `stop_check: {label, marker}` in its
 *    payload; a gate that finds its echo by the label at the start of its line says so
 *    with `echo: "label"` in its block, and its line goes out without a token. Every
 *    other line keeps the marker in brackets — dropping it for a gate that still reads
 *    the token kills that gate's cooldown, the exact class of defect these gates exist
 *    to catch (helpers/stop-echo.cjs; operator 2026-10-10: no codes in the lines).
 *  - NOTHING IS SWALLOWED. A block whose `extract` does not match is passed through in
 *    full. A compressor that silently drops a finding is worse than the noise it saves.
 *  - NO HEADER AROUND A SINGLE FINDING. The harness already prints "Ran 1 stop hook"
 *    above; a header and a counter around one line of content are overhead. The one
 *    line that does follow a single finding too is the re-issue line (2026-11-29, below):
 *    it is not frame but the instruction that keeps the report whole.
 *
 * RE-ISSUE LINE (2026-11-29). A block makes the model write a NEW last message. In a view that
 * shows only the last message (a focus view), a short correction then replaces the whole held
 * report, and the operator sees only the correction. So every block, a single finding included,
 * ends with one line: re-issue the whole closing message, never a correction alone. A brain words
 * it in its language with `"reissueLine"` (not to be confused with a check's `onReissue`, which
 * decides whether that check runs on the re-issue pass); "", whitespace, false, null or 0 turn it
 * off - a brain without a focus view may, because the cost is real: the report is written again on
 * every block, up to three times in one turn with the loop brake and the onReissue checks. The
 * dispatcher puts a fixed "— " in front of the line, so a wording that starts with a check's label
 * is never read back as that check's echo (loop brake, label cooldowns: both match a label at the
 * start of a line). The wording must not contain a check's bracketed marker ("[CLASS-GATE]").
 *
 * A check in mode "record" never blocks: it appends what it found to
 * `.claude-state/<marker>.jsonl` (gitignored — a measurement series is not
 * documentation) for a report tool to read back. Switching a noisy-but-usually-right
 * check from blocking to recording is a one-word change in the config.
 *
 * TURN KIND (2026-10-07). Not every turn answers the operator: a background task that
 * finishes, a watcher event, a CI verdict arrives as a user record of its own, and the
 * reply to it ends a turn like any other. Measured on the proving brain: 39 of 164 real
 * Stop-check firings (24 %) in 2026-09-07..10-06 landed on such a notification turn,
 * spread across five checks — so the cut belongs here, not in one gate. The dispatcher
 * reads which record OPENED the running turn and hands every check `turn_kind`
 * ("operator" | "notification" | "unknown") in its stdin payload. A check entry may say
 * `"onNotification": "skip"` to sit those turns out; without it every check runs as
 * before — the default changes nothing, and each switch is a measured, per-check
 * decision in the instance config.
 *
 * `--list` (2026-11-14): prints the EFFECTIVE check list as one JSON object on stdout
 * (`{"config": <path>, "checks": [...]}`: the instance file's checks plus the template's
 * required ones the instance lacks, each of those with `fromTemplate: true`) and exits
 * without reading stdin. Which checks run was computed here and re-derived by every reader
 * (content review 2026-11-10: recorder-report.py had rebuilt the required-from-template
 * merge on its own); a reader asks this instead (recorder-report.py does).
 *
 * Fails open by design: a broken dispatcher silently disables every check at once, so
 * its fixture run (`scripts/test-stop-dispatcher.sh`) is the only proof they still
 * fire and belongs in the recurring audit, not in someone's memory.
 */
const { execFile } = require('child_process');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const fs = require('fs');
const path = require('path');

let data = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { data += c; });

// per check; the variable is for the fixture. Anything but a whole number from 1000 to the default is the default: a stray
// small value killed every check before its answer and the turn end passed without a word (review of #1235)
const asked = Number(process.env.STOP_CHECK_LIMIT_MS);
const LIMIT_MS = Number.isInteger(asked) && asked >= 1000 && asked <= 10000 ? asked : 10000;
const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const CONFIG = path.join(ROOT, '.claude', 'rules', 'stop-checks.json');
const DEFAULT_HEADER = 'STOP-CHECKS ({n})';
// RE-ISSUE LINE (header). Measured on the macOS instance 2026-11-29: twice "correction to my last message: ..."
// stood alone, the operator: "your closing messages often seem not conclusive, as if something were missing".
const DEFAULT_REISSUE ='Re-issue the whole closing message with the fix, never a correction alone - the operator may see only the last message.';
const TAIL_BYTES = 4 * 1024 * 1024;
const HOOK_ECHO = /^\s*Stop hook feedback/;
// One definition of "notification record", shared with every gate's cooldown count.
const { isNotification, queuedHumanPrompt, isTranscriptRecord } = require('./turn-kind.cjs');

// An agent that reports through the SubagentHandback tool (Claude Code v2.1.271+) leaves its REPORT in that tool call's
// `message`, and its last text block is closing text or empty (measured 2026-12-06 on a macOS instance: 2 of 2 agent
// transcripts; the hooks reference says the same of `last_assistant_message`). The checks read the last assistant text,
// so they get a view of the agent transcript with the last handed-back report appended as the final text. The agent's
// own file is never written; without a handback the original path is returned unchanged.
function handbackView(p) {
  try {
    let report = null;
    const raw = fs.readFileSync(p, 'utf8');
    for (const line of raw.split('\n')) {
      if (!line.includes('SubagentHandback')) continue;
      let r; try { r = JSON.parse(line); } catch (e) { continue; }
      const c = r && r.message && r.message.content;
      if (Array.isArray(c)) for (const b of c) {
        if (b && b.type === 'tool_use' && b.name === 'SubagentHandback' && b.input && typeof b.input.message === 'string') report = b.input.message;
      }
    }
    if (report === null) return p;
    // ponytail: one small temp dir per agent stop, left to the OS temp cleanup; reap it if agent stops get frequent
    const dir = fs.mkdtempSync(path.join(require('os').tmpdir(), 'subagent-stop-'));
    const view = path.join(dir, path.basename(p));
    fs.writeFileSync(view, raw.replace(/\n?$/, '\n') + JSON.stringify({ type: 'assistant', message: { role: 'assistant',
      content: [{ type: 'text', text: report }] } }) + '\n');
    return view;
  } catch (e) { return p; }   // CHECK-OK: unreadable - the rows read what they read before
}

function recordText(msg) {
  if (typeof msg.content === 'string') return msg.content;
  if (!Array.isArray(msg.content) || msg.content.some((b) => b.type === 'tool_result')) return null;
  const t = msg.content.filter((b) => b.type === 'text').map((b) => b.text).join('\n');
  return t || null;
}

/** Which record opened the running turn: the operator, or a harness notification. */
function turnKind(transcriptPath) {
  try {
    const size = fs.statSync(transcriptPath).size;
    const start = Math.max(0, size - TAIL_BYTES);
    const fd = fs.openSync(transcriptPath, 'r');
    const buf = Buffer.alloc(size - start);
    try { fs.readSync(fd, buf, 0, buf.length, start); } finally { fs.closeSync(fd); }
    let kind = 'unknown';
    for (const line of buf.toString('utf8').split('\n')) {
      if (!line.trim()) continue;
      let d;
      try { d = JSON.parse(line); } catch (e) { continue; }
      // A prompt the operator typed while the agent worked is a queued command, never a user record
      // (turn-kind.cjs operatorPrompt; read from the code 2026-11-03: a turn opened by a notification
      // in which the operator then typed a prompt still read as 'notification'; fixture case added).
      if (queuedHumanPrompt(d)) { kind = 'operator'; continue; }
      // An `api-request-blob` carries the instruction dump as a user message - no turn opener.
      if (!isTranscriptRecord(d)) continue;
      if (!d.message || d.message.role !== 'user') continue;
      const t = recordText(d.message);
      if (t === null || HOOK_ECHO.test(t)) continue;
      kind = isNotification(t) ? 'notification' : 'operator';
    }
    return kind;
  } catch (e) {
    return 'unknown';
  }
}

// LOOP BRAKE (operator 2026-10-31, question tool: "Ja, Bremse bauen"). A check that judges text the
// new reply cannot change (an earlier reply of the turn, a sentence the operator wrote) blocks every
// re-issue and the turn never ends. Measured over the macOS instance's transcripts: 27 runs of >= 3
// consecutive blocks of one check, the longest 33 (empty promise), 14 (clock), 11 (close loss).
// So: how many Stop feedbacks IN A ROW (no other string record between - an operator prompt, a
// notification or a scheduled prompt resets; tool work does not) carried this check's line.
// From the third block on, the check lets the turn end with a loud systemMessage instead.
const LOOP_LIMIT = 2;

function priorStreaks(transcriptPath, checks) {
  const streak = new Map();
  try {
    const size = fs.statSync(transcriptPath).size;
    const start = Math.max(0, size - TAIL_BYTES);
    const fd = fs.openSync(transcriptPath, 'r');
    const buf = Buffer.alloc(size - start);
    try { fs.readSync(fd, buf, 0, buf.length, start); } finally { fs.closeSync(fd); }
    const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const tests = checks.map((c) => ({
      c, re: new RegExp(`(?:^|\\n)(?:· )?${esc(c.label)}(?: —|\\s)|\\[${esc(c.marker)}\\]`, 'u'),
    }));
    for (const line of buf.toString('utf8').split('\n')) {
      if (!line.trim()) continue;
      let d;
      try { d = JSON.parse(line); } catch (e) { continue; }
      if (!d.message || d.message.role !== 'user') continue;
      const t = recordText(d.message);
      if (t === null) continue; // a tool result: work inside the turn, no reset
      if (!HOOK_ECHO.test(t)) { streak.clear(); continue; }
      for (const { c, re } of tests) {
        if (re.test(t)) streak.set(c.marker, (streak.get(c.marker) || 0) + 1);
        else streak.delete(c.marker);
      }
    }
  } catch (e) { /* unreadable transcript: no brake, the checks judge as before */ }
  return streak;
}

function recordLoop(r, n) {
  try {
    fs.mkdirSync(path.join(ROOT, '.claude-state'), { recursive: true });
    fs.appendFileSync(path.join(ROOT, '.claude-state', 'stop-loops.jsonl'), JSON.stringify({
      at: new Date().toISOString(), label: r.check.label, marker: r.check.marker, blocks: n + 1,
      reason: short(r.reason, 300),
    }) + '\n');
  } catch (e) { /* the systemMessage still names it */ }
}

// REQUIRED CHECKS REACH EVERY BRAIN (2026-10-26). The template reaches a brain once, at bootstrap — a
// check added to it later shipped with the plugin and ran nowhere (same class as hook-coverage.py). A
// template check marked `"required": true` therefore runs in every brain whose instance file lacks its
// marker. A brain switches one off only by name with a reason: `"disabled": {"<MARKER>": "<why>"}`.
const TEMPLATE = path.join(__dirname, '..', 'templates', 'rules-instance', 'stop-checks.json');

function requiredFromTemplate(instanceChecks, disabled) {
  let tpl;
  try { tpl = JSON.parse(fs.readFileSync(TEMPLATE, 'utf8')); } catch (e) { return []; }
  const have = new Set(instanceChecks.map((c) => c.marker));
  return (Array.isArray(tpl.checks) ? tpl.checks : [])
    .filter((c) => c.required === true && c.marker && !have.has(c.marker)
      && !(disabled && typeof disabled[c.marker] === 'string' && disabled[c.marker].trim()))
    .map((c) => ({ ...c, fromTemplate: true }));
}

/** The closing line: absent (or true) = the default, a string = the brain's wording, anything else = off. */
function reissueLine(cfg) {
  const v = cfg.reissueLine;
  if (v === undefined || v === true) return DEFAULT_REISSUE;
  return typeof v === 'string' ? v.trim() : '';
}

function loadConfig() {
  let cfg = {};
  // A BOM (PowerShell 5.1 `Out-File -Encoding utf8` writes one) made JSON.parse fail and dropped every check.
  try { cfg = JSON.parse(fs.readFileSync(CONFIG, 'utf8').replace(/^\uFEFF/, '')); } catch (e) { cfg = {}; }
  const checks = Array.isArray(cfg.checks) ? cfg.checks : [];
  return {
    header: typeof cfg.header === 'string' ? cfg.header : DEFAULT_HEADER,
    reissueLine: reissueLine(cfg),
    checks: checks.concat(requiredFromTemplate(checks, cfg.disabled)),
  };
}

// `--list`: the effective list for a reader, then out — stdin is never read (header, `--list`).
const LIST = process.argv.includes('--list');
if (LIST) {
  const text = JSON.stringify({ config: CONFIG.split(path.sep).join('/'), checks: loadConfig().checks }) + '\n';
  process.stdout.write(text, () => hookExit(0));
}

function short(s, n) {
  const t = String(s).trim();
  return t.length > n ? `${t.slice(0, n - 1)}…` : t;
}

/** One line out of a block: capture, optionally shorten paths, fill the template. */
function compress(check, reason) {
  if (!check.extract || !check.template) return null;
  let m;
  try { m = new RegExp(check.extract, 'u').exec(reason); } catch (e) { return null; }
  if (!m) return null;
  return check.template.replace(/\{(\d+)\}/g, (_, i) => {
    let v = m[Number(i)] || '';
    if (check.basename) {
      v = v.split(',').map((f) => path.basename(f.trim())).join(', ');
    }
    return short(v, check.maxLength || 70);
  });
}

/**
 * Size-based rotation, one generation: a log at or above the limit is renamed to
 * `<name>.1.jsonl` (replacing the older generation) and the append starts a fresh file.
 * Measured 2026-10-09 on the proving brain: one recorder log had grown to 539 KB with
 * nothing ever trimming it. Limit: `STOP_RECORD_MAX_BYTES` (default 512 KiB, 0 = off).
 */
const RECORD_MAX_BYTES = (() => {
  const n = Number(process.env.STOP_RECORD_MAX_BYTES);
  return Number.isFinite(n) && n >= 0 && process.env.STOP_RECORD_MAX_BYTES !== '' ? n : 512 * 1024;
})();
// A recorder that IS the record of the past (`keep_history: true`, e.g. MODE-LOG: readers of old stops read the mode
// written then) never loses a generation: a full log moves to `<name>.<stamp>.jsonl` instead of overwriting `.1`
// (measured 2026-12-05 on a macOS instance: every MODE-LOG row before 2026-11-20 was gone after two rotations).
function rotate(file, keepHistory) {
  try {
    if (RECORD_MAX_BYTES > 0 && fs.statSync(file).size >= RECORD_MAX_BYTES) {
      const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*$/, '');
      fs.renameSync(file, file.replace(/\.jsonl$/, keepHistory ? `.${stamp}.jsonl` : '.1.jsonl'));
    }
  } catch (e) { /* no file yet, or rotation failed: append as before */ }
}

/**
 * Append what a recording check found, one JSON object per line.
 *
 * `.claude-state/` is gitignored on purpose: this grows with every session, and the
 * conclusions belong in the invariant register, not in the raw log. It is bounded by
 * `rotate()` above — the newest generation plus one older stay on disk.
 */
/**
 * The one place that names a recorder's log: `.claude-state/<marker>.jsonl`, or null when the marker is no plain
 * file name. A marker like `..\..\escaped` would otherwise write two folders above `.claude-state` (Windows review of
 * #693, 2026-11-26: measured on main for a hit, and on every clean run once empty runs leave their file). Only what
 * can leave the folder is refused - a path separator or a leading dot (which also covers `..`); a letter of any
 * language, a digit, a space, `.`, `_` and `-` stay allowed (Windows review 2026-11-28: an ASCII-only rule silently
 * stopped a marker with an umlaut or a space from recording, which such markers did before). A refused marker is named in
 * run(), never silent.
 */
const MARKER_FILE = /^[\p{L}\p{N}][\p{L}\p{N} ._-]*$/u;
// A BLOCKING check's trace goes to `<marker>.runs.jsonl`, never `<marker>.jsonl`: some blocking gates keep their own
// log under that name (hand-step-gate, peer-talk-gate), and one block was written twice in two schemas (Windows review
// of #730, 2026-12-02). The recorders keep `<marker>.jsonl`.
function recordFile(check, suffix = '') {
  const marker = String((check && check.marker) || '');
  if (!MARKER_FILE.test(marker)) return null;
  const dir = path.join(ROOT, '.claude-state');
  fs.mkdirSync(dir, { recursive: true });
  return path.join(dir, `${marker.toLowerCase()}${suffix}.jsonl`);
}

function record(check, items, payload, suffix = '') {
  try {
    const input = JSON.parse(payload);
    const file = recordFile(check, suffix);
    if (!file) return;
    const session = path.basename(input.transcript_path || 'unknown', '.jsonl');
    const stamp = new Date().toISOString();
    const lines = items.map((it) => JSON.stringify({
      at: stamp, session, check: check.marker, ...it,
    })).join('\n');
    rotate(file, Boolean(check.keep_history));
    fs.appendFileSync(file, `${lines}\n`);
  } catch (e) { /* recording must never break a turn */ }
}

/**
 * A recording check that ran and found nothing still leaves its trace: the record file exists and its mtime is the
 * last run, with no line added. Before, a recorder with 0 hits had no file at all, and "never ran" looked the same
 * (measured 2026-11-26 on a macOS instance: two record-mode gates ran for 6 and 15 days, no .jsonl existed, and the
 * alpha review could not tell an idle instrument from a dead one).
 * Only a CLEAN run counts (`cleanRun` in run()): no error, and the output was empty or JSON without a malformed
 * block. Output that cannot be parsed, or `{"decision":"block"}` with no reason, leaves nothing - such a recorder
 * goes stale and the review asks about it, instead of reading as idle and healthy (Windows review of #693).
 */
function ranEmpty(check, suffix = '') {
  try {
    const file = recordFile(check, suffix);
    if (!file) return;
    fs.closeSync(fs.openSync(file, 'a'));
    const now = new Date();
    fs.utimesSync(file, now, now);
  } catch (e) { /* recording must never break a turn */ }
}

// A check row names a script the dispatcher runs with node at every turn end. Whoever can write
// stop-checks.json (or a file it names) would otherwise run code from anywhere (Windows coherence scan
// 2026-11-16, agreed by the operator the same day). Allowed: the brain's core helpers, its scripts/,
// its .claude/ folder, and the folders of this dispatcher's own core (the plugin copy of the same
// helpers). Compared after normalising, so `..` cannot climb out; case-insensitive on Windows.
const OWN_CORE = path.resolve(__dirname, '..');
function allowedRoots() {
  return [path.join(ROOT, 'core', 'helpers'), path.join(ROOT, 'scripts'), path.join(ROOT, '.claude'),
    path.join(OWN_CORE, 'helpers'), path.join(OWN_CORE, 'scripts')].map((p) => path.resolve(p));
}
// One folder test for the dispatcher and the scope reader (check-scope.cjs pathInside; Windows review of the scope
// PR: a second, case-sensitive copy let a scoped check sit out on a lower-case drive letter). Loaded outside the
// turn's path: a copy without the helper refuses every check by name below, never silently.
let scopeLib = null;
try { scopeLib = require('./check-scope.cjs'); } catch (e) { /* reported per check by insideAllowed */ }  // CHECK-OK: a missing scope helper is not silent - insideAllowed then refuses every check by name (the STOP-CHECK path message)
// The same folder reached through a symlink is the same folder: the check path and the roots are also compared after
// resolving links (measured 2026-12-04 on the macOS instance: from a shell in a symlinked project path every check of
// the dispatcher's own core was refused as "outside", because OWN_CORE comes from __dirname - always the real path).
function real(p) { try { return fs.realpathSync.native(p); } catch (e) { return p; } }  // CHECK-OK: a path that cannot be resolved is compared as written - the pre-2026-12-04 behaviour
function insideAllowed(file) {
  if (!scopeLib) return false;
  const roots = allowedRoots();
  return roots.some((r) => scopeLib.pathInside(file, r)) || roots.some((r) => scopeLib.pathInside(real(path.resolve(file)), real(r)));
}

// TIME PER CHECK (2026-12-23): one start and one end line per check in the hook-timing log, `via` this file, as
// pretool-dispatcher.cjs writes them. The checks run as children without the preload that times a hook, so a turn end
// that took 10 or 20 s named no check (macOS instance: five such turn ends, nothing to read afterwards). A check killed
// at its limit writes `ev: "timeout"` and no end: the report counts it unfinished. What it had answered before the kill
// still counts; one killed before its answer judged nothing in that turn.
let timing = null;
try { if (!LIST) timing = require('../hooks/hook-timing.cjs'); } catch (e) { /* a record, never a reason to fail */ }  // CHECK-OK: the record fails open by design
let runs = 0;
function stopwatch(cmd) {
  const id = `${process.pid}-${Date.now()}-${++runs}`; const hook = path.basename(cmd); const t0 = Date.now();
  const put = (rec) => {
    if (!timing || process.env.BRAIN_HOOK_TIMING === '0') return;
    try { timing.append(timing.logFile(ROOT), { t: new Date().toISOString(), id, hook, ...rec, via: 'stop-dispatcher.cjs' }); } catch (e) { /* see above */ }  // CHECK-OK: see above
  };
  put({ ev: 'start' });
  return (err) => put({ ev: err && err.killed ? 'timeout' : 'end', ms: Date.now() - t0, code: err ? err.code : 0 });
}

function run(check, base) {
  // Each check learns its own label and marker, so it can find its echo without a token
  // in the operator's line (helpers/stop-echo.cjs).
  const payload = JSON.stringify({ ...base, stop_check: { label: check.label, marker: check.marker } });
  return new Promise((resolve) => {
    const cmd = path.isAbsolute(check.cmd) ? check.cmd : path.join(ROOT, check.cmd);
    if (!insideAllowed(cmd)) {
      return resolve({ check, message: `STOP-CHECK ${check.label || check.marker}: check path outside the allowed folders `
        + `(${check.cmd}) — this check does not run. Allowed: core/helpers/, scripts/, .claude/ of the project.` });
    }
    // A wired check whose file is gone is a silent hole, not "nothing to say" (audit-audit 2026-11-02,
    // macOS instance: five places checked hook targets and none saw a stop-check row whose script was
    // missing — the dispatcher skipped it without a word). Say it, every turn, until the row is fixed.
    if (!fs.existsSync(cmd)) {
      // A required core row names `core/helpers/...`; outside a brain (the core repo itself, a fixture's
      // project root) there is no core/ folder and nothing is missing.
      if (check.fromTemplate && !fs.existsSync(path.join(ROOT, 'core'))) return resolve(null);
      return resolve({ check, message: `STOP-CHECK ${check.label || check.marker}: wired in stop-checks.json, `
        + `but its file is missing (${check.cmd}) — this check does not run. Fix the row or restore the file.` });
    }
    // A recorder whose marker names no plain file has nowhere to write: say so, like a missing file.
    if (check.mode === 'record' && !MARKER_FILE.test(String(check.marker || ''))) {
      return resolve({ check, message: `STOP-CHECK ${check.label || check.marker}: marker "${check.marker || ''}" is no plain `
        + 'file name (allowed: letters, digits, space, . _ -, no leading dot) - this recorder records nothing. Rename the marker in stop-checks.json.' });
    }
    const done = stopwatch(cmd);
    const child = execFile('node', [cmd, ...(check.args || [])], { timeout: LIMIT_MS },
      (err, stdout) => {
        done(err);
        let parsed = {};
        let readable = true;
        try { parsed = JSON.parse(String(stdout || '').trim() || '{}'); }
        catch (e) { readable = false; /* a check that prints nothing has nothing to say */ }
        if (!parsed || typeof parsed !== 'object') { parsed = {}; readable = false; }
        if (check.mode === 'record') {
          if (Array.isArray(parsed.record) && parsed.record.length) {
            record(check, parsed.record, payload);
          } else if (parsed.decision === 'block' && parsed.reason) {
            // A gate without a --record mode answers a recorder slot with a block. Dropping
            // it recorded nothing, ever: measured 2026-10-23, premise-gate ran as a recorder
            // in the template and no premise-gate.jsonl existed on any brain checked.
            record(check, [{ would_block: true, reason: short(parsed.reason, 300) }], payload);
          } else if (!err && readable && parsed.decision !== 'block') {
            ranEmpty(check); // cleanRun: see ranEmpty()
          }
          return resolve(null); // a recorder never blocks, by construction
        }
        const message = typeof parsed.systemMessage === 'string' && parsed.systemMessage.trim()
          ? parsed.systemMessage.trim() : null;
        // A blocking check leaves the same trace as a recorder (audit of the checks 2026-11-30): its block as a
        // row `blocked: true`, a clean run as the file's mtime. Before, only `record` rows wrote anything, and for
        // every blocking check the session transcript was the one proof that it ever ran or held a turn.
        if (parsed.decision === 'block' && parsed.reason) {
          record(check, [{ blocked: true, reason: short(parsed.reason, 300) }], payload, '.runs');
          return resolve({ check, reason: parsed.reason, message, byLabel: parsed.echo === 'label' });
        }
        if (!err && readable && parsed.decision !== 'block') ranEmpty(check, '.runs'); // cleanRun: see ranEmpty()
        resolve(message ? { check, message } : null);
      });
    child.stdin.end(payload);
  });
}

process.stdin.on('end', async () => {
  if (LIST) return; // the list is on its way out; its write callback ends the process
  let input = {};
  try { input = JSON.parse(data); } catch (e) { hookExit(0); }
  const cfg = loadConfig();
  // The re-issue pass runs only the checks that opted in (header, RE-ISSUE PASS).
  const reissue = !!input.stop_hook_active;
  // SUBAGENT STOP (2026-12-05, replay on the macOS instance: 346 agent spawns since 2026-10-01 ended with no Stop check at
  // all; a helper's agent read on around a refusal and reported "measured" numbers no check looked at). On SubagentStop
  // only the rows marked `"subagent": true` run, against the AGENT's transcript, and as recorders unless the row says
  // `"subagent_mode": "block"` - a new reader on 857 agent transcripts earns its block by a replay first.
  const sub = input.hook_event_name === 'SubagentStop';
  const eligible = cfg.checks
    .filter((c) => (sub ? c.subagent === true : true) && (!reissue || c.onReissue === 'run'))
    .map((c) => (sub ? { ...c, mode: c.subagent_mode === 'block' ? c.mode : 'record' } : c));
  if (eligible.length === 0) hookExit(0);
  if (sub && input.agent_transcript_path) input = { ...input, transcript_path: handbackView(input.agent_transcript_path), subagent: true };

  const kind = input.transcript_path ? turnKind(input.transcript_path) : 'unknown';
  const payload = { ...input, turn_kind: kind };
  // A domain check declares `scope` (check-scope.cjs): it runs only where the session used its tools or wrote in its
  // paths; no scope, an unreadable one or no transcript = it runs (2026-12-05, operator: gates only where needed).
  const due = eligible.filter((c) => !(kind === 'notification' && c.onNotification === 'skip'))
    .filter((c) => !scopeLib || scopeLib.inScope(c.scope, input.transcript_path, ROOT));
  const answered = (await Promise.all(due.map((c) => run(c, payload))))
    .filter(Boolean);
  // A let-through never comes back as hook feedback, so no cooldown reads it: the label
  // names the check, no token needed.
  let notes = answered.filter((r) => r.message).map((r) => `${r.check.label} — ${r.message}`);
  let results = answered.filter((r) => r.reason);
  // Loop brake: a check that blocked the last LOOP_LIMIT Stop passes in a row lets the turn end now.
  if (results.length && input.transcript_path) {
    const streaks = priorStreaks(input.transcript_path, results.map((r) => r.check));
    // A check may name its own limit (`loopLimit`, an integer >= 2): a check whose way out is to work on, not to
    // rephrase (the idle gate), loses its teeth at the third block - measured 2026-12-04 on the macOS instance: 95
    // loop brakes of AUTONOMOUS-IDLE in .claude-state/stop-loops.jsonl, each an idle turn end the gate had seen.
    const limitOf = (c) => (Number.isInteger(c.loopLimit) && c.loopLimit >= LOOP_LIMIT ? c.loopLimit : LOOP_LIMIT);
    const braked = results.filter((r) => (streaks.get(r.check.marker) || 0) >= limitOf(r.check));
    for (const r of braked) {
      const n = streaks.get(r.check.marker);
      recordLoop(r, n);
      notes.push(`${r.check.label} — blocked ${n + 1} times in a row, the turn ends anyway (loop brake; .claude-state/stop-loops.jsonl)`);
    }
    results = results.filter((r) => !braked.includes(r));
  }
  if (results.length === 0) {
    if (notes.length) console.log(JSON.stringify({ systemMessage: notes.join('\n') }));
    hookExit(0);
  }

  // SHORT LINES, NOTHING SWALLOWED (2026-10-31, the operator: the stop hook "is really a background
  // process I would hide completely if I could - keep it as short and informative as possible").
  // The block reason is shown to the operator AND read by the model; it cannot be split. So every
  // finding is ONE line: the check's template, else its fixed `short` line, else the first sentence
  // of the gate's text cut to `maxLength`. Whatever a line cuts goes in full to a detail file the
  // model can read, named once at the end. Measured on the proving brain 2026-10-17..10-31: 478
  // stop feedbacks, 77 lines passed the gate's full English text through (a template whose extract
  // no longer matched, or none), median 595 characters for the worst check.
  const flat = (s) => s.split('\n').map((l) => l.trim()).filter(Boolean).join(' ');
  const cutFallback = (check, reason) => {
    if (typeof check.short === 'string' && check.short.trim()) return check.short.trim();
    const t = flat(reason);
    const first = (/^(.+?[.!?])(?:\s|$)/.exec(t) || [null, t])[1];
    return short(first, check.maxLength || 140);
  };
  const lines = results.map((r) => {
    const compressed = compress(r.check, r.reason);
    const text = compressed || cutFallback(r.check, r.reason);
    return { r, text, cut: !compressed && text !== flat(r.reason) };
  });
  let detail = '';
  if (lines.some((l) => l.cut)) {
    const rel = path.join('.claude-state', 'stop-detail.txt');
    try {
      fs.mkdirSync(path.join(ROOT, '.claude-state'), { recursive: true });
      fs.writeFileSync(path.join(ROOT, rel),
        lines.filter((l) => l.cut).map((l) => `${l.r.check.label} [${l.r.check.marker}]\n${l.r.reason.trim()}\n`).join('\n'));
      detail = `\nDetails: ${rel.split(path.sep).join('/')}`;
    } catch (e) {
      // Cannot write the detail file: never swallow, fall back to the full text.
      for (const l of lines) if (l.cut) { l.text = flat(l.r.reason); l.cut = false; }
    }
  }

  // The bracket stays only for a check that still finds its echo by the token.
  const tag = (r) => (r.byLabel ? '' : `   [${r.check.marker}]`);
  const width = Math.max(...results.map((r) => r.check.label.length));
  const header = cfg.header.trim() ? `${cfg.header.replace('{n}', String(results.length))}\n` : '';

  const reason = (results.length === 1
    ? `${lines[0].r.check.label} — ${lines[0].text}${tag(lines[0].r)}`
    : header + lines.map((l) => `· ${l.r.check.label.padEnd(width)} ${l.text}${tag(l.r)}`).join('\n'))
    + detail + (cfg.reissueLine ? `\n— ${cfg.reissueLine}` : '');

  console.log(JSON.stringify(notes.length
    ? { decision: 'block', reason, systemMessage: notes.join('\n') }
    : { decision: 'block', reason }));
  hookExit(0);
});
