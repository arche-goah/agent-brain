'use strict';
/**
 * hook-timing.cjs - required by operator-lead.cjs, so it runs in every hook started with `node -r operator-lead.cjs`.
 * Writes one `start` line when the hook process comes up and one `end` line when it exits, to
 * <project>/.claude-state/hook-timing/timing.jsonl. A hook the harness kills at its timeout never writes `end`: an
 * unmatched `start` IS the timeout, with the hook's name, the time and how long node took to come up (`boot_ms`).
 *
 * WHY (measured on the Windows instance): 2026-12-03 no-input-control held a `git push` with "timed out; blocking
 * because onFailure is block" (8 runs measured afterwards: 7 of 137-269 ms, one 1702 ms); 2026-12-09 12:17
 * conditional-order-gate held a `gh pr create` the same way, the retry seconds later passed. content-review-gate and
 * public-text-guard showed the same message. Cause unknown both times: nothing recorded how long a hook ran at the
 * moment it ran out of time - this file is that record.
 *
 * Cost: one appendFileSync at start and one at exit (a line under 300 bytes); the file rotates once it passes 5 MB
 * (timing.jsonl -> timing.1.jsonl, one generation kept). Off with BRAIN_HOOK_TIMING=0. Fails open: an error here never
 * changes a hook's output or exit code.
 * Report: `node core/hooks/hook-timing.cjs --report [file]` - per hook: runs, unfinished (start without end), p50/p95/
 * max of the run time and of boot_ms. Fixture: scripts/test-hook-timing.sh.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

const MAX_BYTES = 5 * 1024 * 1024;

function logFile(root) {
  return path.join(root || process.env.CLAUDE_PROJECT_DIR || process.cwd(), '.claude-state', 'hook-timing', 'timing.jsonl');
}

function append(file, rec) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  try { if (fs.statSync(file).size > MAX_BYTES) fs.renameSync(file, file.replace(/\.jsonl$/, '.1.jsonl')); } catch (e) { /* no file yet */ }
  fs.appendFileSync(file, JSON.stringify(rec) + '\n');
}

function start() {
  if (process.env.BRAIN_HOOK_TIMING === '0') return;
  const script = process.argv[1] || '';
  if (path.basename(script) === 'hook-timing.cjs') return; // the report itself is no hook
  // A gate in a worker thread of helpers/pretool-dispatcher.cjs: the dispatcher writes its lines (uptime here is the
  // process's, not the gate's).
  if (!require('worker_threads').isMainThread) return;
  const file = logFile();
  const id = `${process.pid}-${Date.now()}`;
  const hook = path.basename(script);
  try {
    append(file, { t: new Date().toISOString(), id, hook, ev: 'start', boot_ms: Math.round(process.uptime() * 1000),
      free_mb: Math.round(os.freemem() / 1048576) });
  } catch (e) { return; } // CHECK-OK: a record, not a gate - an unwritable log must never hold a hook
  process.on('exit', (code) => {
    try { append(file, { t: new Date().toISOString(), id, hook, ev: 'end', ms: Math.round(process.uptime() * 1000), code }); } catch (e) { /* see above */ } // CHECK-OK: as above
  });
}

function pct(xs, p) {
  if (!xs.length) return null;
  const s = [...xs].sort((a, b) => a - b);
  return s[Math.min(s.length - 1, Math.floor((p / 100) * s.length))];
}

function report(files) {
  const starts = new Map(); const ends = new Map();
  for (const f of files) {
    let text = '';
    try { text = fs.readFileSync(f, 'utf8'); } catch (e) { continue; } // CHECK-OK: a missing rotation file is no error
    for (const line of text.split('\n')) {
      let r; try { r = JSON.parse(line); } catch (e) { continue; } // CHECK-OK: a torn last line is skipped, not counted
      if (r.ev === 'start') starts.set(r.id, r); else if (r.ev === 'end') ends.set(r.id, r);
    }
  }
  const by = {};
  for (const [id, s] of starts) {
    const b = (by[s.hook] = by[s.hook] || { runs: 0, unfinished: [], ms: [], boot: [] });
    b.runs++;
    const e = ends.get(id);
    // the dispatcher knows a gate's boot only at its end (helpers/pretool-dispatcher.cjs)
    const boot = Number.isFinite(s.boot_ms) ? s.boot_ms : e && Number.isFinite(e.boot_ms) ? e.boot_ms : null;
    if (boot !== null) b.boot.push(boot);
    if (e) b.ms.push(e.ms); else b.unfinished.push(s.t);
  }
  const out = [];
  for (const [hook, b] of Object.entries(by).sort((a, c) => c[1].unfinished.length - a[1].unfinished.length || c[1].runs - a[1].runs)) {
    out.push(`${hook}: runs ${b.runs}, unfinished ${b.unfinished.length}${b.unfinished.length ? ` (last ${b.unfinished[b.unfinished.length - 1]})` : ''}, ms p50 ${pct(b.ms, 50)} p95 ${pct(b.ms, 95)} max ${pct(b.ms, 100)}, boot_ms p50 ${pct(b.boot, 50)} p95 ${pct(b.boot, 95)} max ${pct(b.boot, 100)}`);
  }
  return out.join('\n') || 'hook-timing: no records';
}

if (require.main === module) {
  if (process.argv[2] === '--report') {
    const f = process.argv[3] || logFile();
    console.log(report([f.replace(/\.jsonl$/, '.1.jsonl'), f]));
  } else {
    console.log('usage: node hook-timing.cjs --report [timing.jsonl]');
  }
} else {
  start();
}

module.exports = { report, logFile, append };
