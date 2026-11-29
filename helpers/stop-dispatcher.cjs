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
 *       "onReissue": "run"                  // optional: also run on the re-issue pass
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
 *  - NO FRAME AROUND A SINGLE FINDING. The harness already prints "Ran 1 stop hook"
 *    above; a header, a counter and a closing instruction around one line of content
 *    are three lines of overhead.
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
 * LOUD ON FAILURE (weak-checks audit 2026-11-29). A block check that crashes, times out or prints no JSON blocks
 * once with that reason (a recorder records it); a stop-checks.json or template that cannot be parsed, and any rules
 * file a gate could not read (helpers/read-rules.cjs), are one RULES line - never an empty list with rc 0. A broken
 * dispatcher itself still disables every check at once, so its fixture run (`scripts/test-stop-dispatcher.sh`)
 * stays the proof they fire.
 */
const { execFile } = require('child_process');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const fs = require('fs');
const path = require('path');

let data = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { data += c; });

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const CONFIG = path.join(ROOT, '.claude', 'rules', 'stop-checks.json');
const DEFAULT_HEADER = 'STOP-CHECKS ({n})';
const TAIL_BYTES = 4 * 1024 * 1024;
const HOOK_ECHO = /^\s*Stop hook feedback/;
// One definition of "notification record", shared with every gate's cooldown count.
const { isNotification, queuedHumanPrompt, isTranscriptRecord } = require('./turn-kind.cjs');
const { readJson, stillUnreadable } = require('./read-rules.cjs');
// How long one check may take. 10 s in a turn; a fixture shortens it to prove the timeout is loud.
const CHECK_TIMEOUT_MS = Number(process.env.STOP_CHECK_TIMEOUT_MS) > 0 ? Number(process.env.STOP_CHECK_TIMEOUT_MS) : 10000;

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

//
// A REQUIRED CHECK IS NOT DOWNGRADED BY A ROW (weak-checks audit 2026-11-29, measured with `--list` on the macOS
// instance: AUTONOMOUS-IDLE, HAND-STEP-GATE and PEER-SESSION-GATE - required, block - ran as recorders because the
// instance file carried a row with the same marker and `"mode": "record"`; the way through `disabled` with a reason
// was bypassed without a word). An instance row for a required marker keeps its cmd and wording, but its mode and
// args come from the template. A brain that wants a required check as a recorder says so by name with a reason:
// `"downgraded": {"<MARKER>": "<why>"}` - the same shape as `disabled`; `--list` marks both kinds. A row that makes
// a required recorder BLOCK stands: stricter is the instance's choice.
const hasReason = (map, marker) => !!(map && typeof map[marker] === 'string' && map[marker].trim());

function loadTemplate() {
  const r = readJson(TEMPLATE);
  return { checks: (r.value && Array.isArray(r.value.checks)) ? r.value.checks : [],
    error: r.error ? { file: path.resolve(TEMPLATE), error: r.reason } : null };
}

function requiredFromTemplate(instanceChecks, disabled, tplChecks) {
  const have = new Set(instanceChecks.map((c) => c.marker));
  return tplChecks
    .filter((c) => c.required === true && c.marker && !have.has(c.marker) && !hasReason(disabled, c.marker))
    .map((c) => ({ ...c, fromTemplate: true }));
}

function enforceRequired(instanceChecks, cfg, tplChecks) {
  const req = new Map(tplChecks.filter((c) => c.required === true && c.marker).map((c) => [c.marker, c]));
  return instanceChecks.map((c) => {
    const t = c && req.get(c.marker);
    if (!t || hasReason(cfg.downgraded, c.marker) || hasReason(cfg.disabled, c.marker)) return c;
    // Only a DOWNGRADE is overridden: a required block check run as a recorder. A row that makes a required
    // recorder block is the instance's stricter choice and stands.
    // `--record` in the args turns a gate into a recorder by itself (time-gate, promise-gate): the same downgrade.
    const recArg = (a) => Array.isArray(a) && a.includes('--record');
    const blocks = (x) => (x.mode || 'block') !== 'record' && !recArg(x.args);
    if (!blocks(t) || blocks(c)) return c;
    return { ...c, mode: t.mode || 'block', args: t.args, modeFromTemplate: true, instanceMode: c.mode || 'block' };
  });
}

function loadConfig() {
  const r = readJson(CONFIG);
  const cfg = (r.value && typeof r.value === 'object' && !Array.isArray(r.value)) ? r.value : {};
  const tpl = loadTemplate();
  const checks = enforceRequired(Array.isArray(cfg.checks) ? cfg.checks : [], cfg, tpl.checks);
  return {
    header: typeof cfg.header === 'string' ? cfg.header : DEFAULT_HEADER,
    checks: checks.filter(Boolean).concat(requiredFromTemplate(checks.filter(Boolean), cfg.disabled, tpl.checks)),
    // Unreadable config or template: said at the turn end, never read as an empty list (weak-checks audit 2026-11-29:
    // one comma too many dropped every instance check with rc 0).
    errors: [r.error ? { file: path.resolve(CONFIG), error: r.reason } : null, tpl.error].filter(Boolean),
  };
}

// `--list`: the effective list for a reader, then out — stdin is never read (header, `--list`).
const LIST = process.argv.includes('--list');
if (LIST) {
  const lc = loadConfig();
  const text = JSON.stringify({ config: CONFIG.split(path.sep).join('/'), checks: lc.checks,
    ...(lc.errors.length ? { errors: lc.errors } : {}) }) + '\n';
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
function rotate(file) {
  try {
    if (RECORD_MAX_BYTES > 0 && fs.statSync(file).size >= RECORD_MAX_BYTES) {
      fs.renameSync(file, file.replace(/\.jsonl$/, '.1.jsonl'));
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
function record(check, items, payload) {
  try {
    const input = JSON.parse(payload);
    const dir = path.join(ROOT, '.claude-state');
    fs.mkdirSync(dir, { recursive: true });
    const session = path.basename(input.transcript_path || 'unknown', '.jsonl');
    const stamp = new Date().toISOString();
    const file = path.join(dir, `${check.marker.toLowerCase()}.jsonl`);
    const lines = items.map((it) => JSON.stringify({
      at: stamp, session, check: check.marker, ...it,
    })).join('\n');
    rotate(file);
    fs.appendFileSync(file, `${lines}\n`);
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
function insideAllowed(file) {
  const norm = (p) => (process.platform === 'win32' ? p.toLowerCase() : p);
  const f = norm(path.resolve(file));
  return allowedRoots().some((r) => { const root = norm(r); return f === root || f.startsWith(root + path.sep); });
}

// The line of a crash's stderr that says what broke (Node ends with its version line, the error sits above it).
function errLine(stderr) {
  const lines = String(stderr || '').split('\n').map((l) => l.trim()).filter(Boolean);
  return lines.find((l) => /^\w*(Error|Exception)\b|^Error:/.test(l)) || lines[0] || '';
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
    const child = execFile('node', [cmd, ...(check.args || [])], { timeout: CHECK_TIMEOUT_MS },
      (err, stdout, stderr) => {
        let parsed = {};
        let unreadable = false;
        const out = String(stdout || '').trim();
        try { parsed = JSON.parse(out || '{}'); }
        catch (e) { unreadable = true; /* printed something that is no hook answer */ }
        // A check that crashed, timed out or answered no JSON judged NOTHING - that is no "nothing to say"
        // (weak-checks audit 2026-11-29, measured: a throwing block check and one over the 10 s limit both
        // left rc 0 and no word). Every core gate ends with exit 0, so a non-zero exit is a failure.
        const failed = err || unreadable;
        if (failed) {
          const why = err && (err.killed || err.signal) ? `timed out or was killed after ${CHECK_TIMEOUT_MS} ms`
            : err ? `crashed (exit ${err.code}${errLine(stderr) ? `: ${short(errLine(stderr), 90)}` : ''})`
            : `answered no JSON (${short(out, 80)})`;
          if (check.mode === 'record') {
            record(check, [{ crashed: true, why }], payload);
            return resolve(null);
          }
          return resolve({ check, reason: `the check ${why} - it judged nothing this turn. Fix the check `
            + `(${check.cmd}); until then this line stands in for it.`, crashed: true });
        }
        if (check.mode === 'record') {
          if (Array.isArray(parsed.record) && parsed.record.length) {
            record(check, parsed.record, payload);
          } else if (parsed.decision === 'block' && parsed.reason) {
            // A gate without a --record mode answers a recorder slot with a block. Dropping
            // it recorded nothing, ever: measured 2026-10-23, premise-gate ran as a recorder
            // in the template and no premise-gate.jsonl existed on any brain checked.
            record(check, [{ would_block: true, reason: short(parsed.reason, 300) }], payload);
          }
          return resolve(null); // a recorder never blocks, by construction
        }
        const message = typeof parsed.systemMessage === 'string' && parsed.systemMessage.trim()
          ? parsed.systemMessage.trim() : null;
        if (parsed.decision === 'block' && parsed.reason) {
          return resolve({ check, reason: parsed.reason, message, byLabel: parsed.echo === 'label' });
        }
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
  // Rules files that cannot be read: this file, the template, and every file a gate recorded through
  // helpers/read-rules.cjs (its gate ran on built-ins or held). Blocks once per turn, a note on the re-issue.
  const RULES = { label: 'RULES', marker: 'RULES-UNREADABLE', maxLength: 400 };
  let broken = [];
  try { broken = stillUnreadable(); } catch (e) { broken = []; }
  const shown = (f) => { const rel = path.relative(ROOT, f); return (rel && !rel.startsWith('..') && !path.isAbsolute(rel) ? rel : f).split(path.sep).join('/'); };
  const unreadable = [...new Map([...cfg.errors, ...broken].map((b) => [shown(b.file), `${shown(b.file)} ${b.error}`])).values()];
  const rulesFinding = unreadable.length ? { check: RULES, reason: `Unreadable, so the checks that read it run without it: `
    + `${unreadable.join('; ')}.` } : null;
  const eligible = cfg.checks.filter((c) => !reissue || c.onReissue === 'run');
  if (eligible.length === 0 && !rulesFinding) hookExit(0);

  const kind = input.transcript_path ? turnKind(input.transcript_path) : 'unknown';
  const payload = { ...input, turn_kind: kind };
  const due = eligible.filter((c) => !(kind === 'notification' && c.onNotification === 'skip'));
  const answered = (await Promise.all(due.map((c) => run(c, payload))))
    .filter(Boolean);
  if (rulesFinding) answered.push(reissue ? { check: RULES, message: rulesFinding.reason } : rulesFinding);
  // A let-through never comes back as hook feedback, so no cooldown reads it: the label
  // names the check, no token needed.
  let notes = answered.filter((r) => r.message).map((r) => `${r.check.label} — ${r.message}`);
  let results = answered.filter((r) => r.reason);
  // Loop brake: a check that blocked the last LOOP_LIMIT Stop passes in a row lets the turn end now.
  if (results.length && input.transcript_path) {
    const streaks = priorStreaks(input.transcript_path, results.map((r) => r.check));
    const braked = results.filter((r) => (streaks.get(r.check.marker) || 0) >= LOOP_LIMIT);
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
    + detail;

  console.log(JSON.stringify(notes.length
    ? { decision: 'block', reason, systemMessage: notes.join('\n') }
    : { decision: 'block', reason }));
  hookExit(0);
});
