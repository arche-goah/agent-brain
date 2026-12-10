#!/usr/bin/env node
/**
 * close-release-position-gate.cjs - Stop check CLOSE-POSITION: the release of a closing reply stands alone, as the
 * FIRST or the LAST non-empty line, never buried in the middle.
 *
 * Why (operator correction 2026-12-03, translated: "you wrote the 'you can shut down' very nested. It has to stand
 * clearly at the start of the message or at the end. That, or 'not yet ... because something important is open'").
 * Cause, measured by the session that was corrected: after a re-issued closing reply the correction sentence led and
 * the release slid into sentence two; skill session-close step 5 named no position and no check read it. The
 * neighbouring check close-loss-gate reads WHETHER a release may stand, none read WHERE it stands.
 *
 * Rule: when the closing reply releases the operator (the release phrases of close-loss-gate, built-in plus the
 * instance's `.claude/rules/close-loss.json` `release_patterns`), the line carrying the release is the first or the
 * last non-empty line. A release phrase inside quotes or backticks is talked ABOUT, not said (first live run of the
 * local alpha, 2026-12-03: a report describing this rule quoted the phrase mid-text and was held).
 * Reads the same reply text as close-loss-gate (its `replyText`), so both checks judge one text.
 *
 * Frequency design: no cooldown on purpose, as close-loss-gate. The trigger is a release phrase, said once per
 * close; moving the line to the top or the bottom ends it, a quiet period would let the buried release through.
 * Fails open: an unreadable input never holds a turn; the fixture guards the logic.
 * Fixture: scripts/test-close-release-position-gate.sh.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { replyText, BUILTIN_RELEASE, rx } = require('./close-loss-gate.cjs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)

function releaseRe(cwd) {
  let inst = {};
  try { inst = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'close-loss.json'), 'utf8')); } catch (e) { /* built-ins */ }  // CHECK-OK: close-loss.json is optional instance data; without it the built-in release words still judge
  return rx(BUILTIN_RELEASE, inst.release_patterns);
}

const QUOTED = /„[^“”"\n]*[“”"]|"[^"\n]*"|“[^”\n]*”|`[^`\n]*`/g;

/** null = fine; else the reason. Pure, so the fixture can feed it text. */
function judgeText(text, re) {
  const lines = String(text || '').split('\n').map((l) => l.replace(QUOTED, ' ').trim()).filter(Boolean);
  const hits = lines.map((l, i) => (re.test(l) ? i : -1)).filter((i) => i >= 0);
  if (!hits.length) return null;
  if (hits.some((i) => i === 0 || i === lines.length - 1)) return null;
  return `CLOSE-POSITION: the release stands in line ${hits[0] + 1} of ${lines.length} - ` +
    'put it alone as the first or the last line of the reply ("You can shut down." or "Not yet, because X.").';
}

module.exports = { judgeText, releaseRe };

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let reason = null;
    try {
      const input = JSON.parse(raw);
      const cwd = input.cwd || process.env.CLAUDE_PROJECT_DIR || process.cwd();
      if (input.transcript_path) reason = judgeText(replyText(input.transcript_path), releaseRe(cwd));
    } catch (e) { reason = null; }
    if (reason) console.log(JSON.stringify({ decision: 'block', reason }));
    hookExit(0);
  });
}
