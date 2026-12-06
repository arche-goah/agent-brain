#!/usr/bin/env node
// covers: close-stamp
// (not session-closing: this suite only names session-closing.sh as a command string in the calls it hands to
// closeOpenEnds and never runs it - the mutation probe of train/2026-12-06-1253 kept it green with session-closing.sh
// stubbed, deleted and inverted. The stamp writer is covered by test-session-closing.sh.)
// pre-commit: covers
// Fixture for helpers/close-stamp.cjs: the session's own stamp wins over the shared one. Measured 2026-12-05 (macOS
// instance): two sessions closed two minutes apart, the later one overwrote the shared stamp, and the earlier session's
// close turn was no longer read as a close. rc 0 = all pass.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { closeOpenEnds } = require('../helpers/close-stamp.cjs');

let fails = 0, total = 0;
const ok = (c, m) => { console.log(`${c ? '  ok  ' : '  FAIL'} ${m}`); total++; if (!c) fails++; };
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'close-stamp-'));
fs.mkdirSync(path.join(root, '.claude-state'));
fs.mkdirSync(path.join(root, 'docs', 'maintenance'), { recursive: true });
const lineA = '- 2026-12-05 21:49 | main | close';
const lineB = '- 2026-12-05 21:52 | main | close';
fs.writeFileSync(path.join(root, 'docs', 'maintenance', 'session-log.md'),
  `${lineA}\n  open end: watch A\n${lineB}\n  open end: watch B\n`);
const calls = [{ cmd: 'bash core/helpers/session-closing.sh --pre-commit --session A' }];
// the later close (B) wrote the shared stamp; A has its own
fs.writeFileSync(path.join(root, '.claude-state', 'session-close.stamp'), `B\n${lineB}\n`);
fs.writeFileSync(path.join(root, '.claude-state', 'session-close.A.stamp'), `A\n${lineA}\n`);
const a = closeOpenEnds(root, { sessionId: 'A', since: '', calls });
ok(Array.isArray(a) && a.length === 1 && /watch a/.test(a[0]), 'the earlier session reads its own stamp after a later close overwrote the shared one');
const b = closeOpenEnds(root, { sessionId: 'B', since: '', calls });
ok(Array.isArray(b) && /watch b/.test(b[0]), 'the later session reads the shared stamp (no own stamp needed)');
fs.unlinkSync(path.join(root, '.claude-state', 'session-close.A.stamp'));
ok(closeOpenEnds(root, { sessionId: 'A', since: '', calls }) === null, 'without its own stamp, another session\'s shared stamp is no close of A (control)');
fs.rmSync(root, { recursive: true, force: true });
console.log(`RESULT ${total - fails}/${total}`);   // the count CI compares with main (scripts/fixture-counts.json)
console.log(fails ? `close-stamp: ${fails} FAILED` : 'close-stamp: all pass');
process.exitCode = fails ? 1 : 0;
