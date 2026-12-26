/**
 * crash-recorder.cjs - loaded in front of every node program a fixture suite starts (NODE_OPTIONS, set by fixture_one in
 * reader-fixtures.sh): notes in GATE_CRASH_LOG when a program out of helpers/ of the tree under test (GATE_CRASH_TREE)
 * dies of an uncaught error.
 *
 * WHY (2026-12-23, #1277): skill-gate.cjs lost an import and threw on every call; its suite read the empty answer as
 * "allow" and said 37 of 37 green. Measured the same day over 70 suites: with every gate made to crash, 53 suites kept
 * green cases. A suite cannot be trusted to notice, so the runner does.
 *
 * Not noted: a program outside helpers/ of that tree (a dispatcher fixture's crash.cjs, a mutant in a copy of the tree),
 * and an error a suite throws on purpose - its message starts with `probe:`. Not seen either: a gate started by `node -e` with
 * its path inside the script text, a process killed by a timeout, a fixture line that sets NODE_OPTIONS without keeping the
 * caller's value, `env -i`, a gate read from stdin or loaded by `node -r`, a gate file that is not there, a gate that dies
 * after its suite has ended. A gate that catches the error itself is noted all the same; no helper does that.
 */
const fs = require('fs');
const path = require('path');

const log = process.env.GATE_CRASH_LOG;
if (log) process.on('uncaughtExceptionMonitor', (e) => {
  try {
    const real = (p) => fs.realpathSync.native(p);   // the JS one keeps a Windows 8.3 name (RUNNER~1), node's own cwd is the long form
    const rel = path.relative(real(path.join(process.env.GATE_CRASH_TREE || path.join(__dirname, '..'), 'helpers')), real(process.argv[1])).replace(/\\/g, '/');
    const text = String((e && e.stack) || e);
    if (rel.startsWith('..') || path.isAbsolute(rel) || /^(?:\w*Error: )?probe:/m.test(text.split('\n    at ')[0])) return;
    const at = /^(\S.*:\d+)$/m.exec(text) || /\(?([^\s()]+:\d+):\d+\)?$/m.exec(text.split('\n').slice(1).filter((l) => !l.includes('node:')).join('\n'));
    fs.appendFileSync(log, `helpers/${rel}: ${String((e && e.message) || e).split('\n')[0]}${at ? ` (${path.basename(at[1])})` : ''}\n`);
  } catch (x) { /* CHECK-OK: a program without a file (node -e) is no gate; the recorder never changes what a suite sees */ }
});
