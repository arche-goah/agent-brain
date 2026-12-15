'use strict';
/**
 * The reply classifier's reading of THIS closing reply, for a Stop check whose word list has already hit.
 *
 * WHY (audit-audit 2026-12-14 AA-17, ledger series wortmuster-*): Stop checks read the closing message through word
 * lists while reply-classifier.cjs already reads the same message for the same shapes. A check switches one field at a
 * time, each only after a replay shows the field keeps every earlier real catch; the words stay the trigger (a check
 * waits only on its own hit) and the fallback. Readers: stoppen-gate (`announces_undone`), commitment-carrier-gate
 * (`future_promise`).
 *
 * The record (async Stop hook, written ~4 s later: median 4.2 s, p90 7.6 s over 3852 hook records on the macOS instance)
 * is matched by session, by the reply's tail - it keeps the last 600 characters - and by its time: written after this
 * check started (less 1 s), so an older reply with the same tail never decides. Waited for only where the log was
 * written in the last week (wired), at most REPLY_RECORD_WAIT_MS (7000) and never past 8 s of the caller's run (the
 * stop dispatcher kills a check at 10 s; a killed check judges nothing). Returns the model's object when it carries
 * `field` as a boolean, else null (no record in time, a failed call, an older classifier without the field): the
 * caller's words decide. The same matching as close-loss-gate's local reader (#1047), plus the time bound.
 * `SEEN`: the classifier reads the first 6000 characters of the reply; a hit beyond them is the words' alone.
 */
const fs = require('fs');
const path = require('path');

const T0 = Date.now();
const BUDGET_MS = 8000;
const LEAD_MS = 1000;
const WIRED_MS = 7 * 24 * 3600 * 1000;
const SEEN = 6000;
const fold = (s) => String(s || '').replace(/\s+/g, ' ').trim();

function tailLines(file, bytes) {
  const size = fs.statSync(file).size;
  const start = Math.max(0, size - bytes);
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    return buf.toString('utf8').split('\n');
  } finally { fs.closeSync(fd); }
}

/** undefined = no record of this reply yet; null = found, no reading of `field`; else the model object. */
function recordOf(file, session, text, field) {
  const want = fold(text);
  let lines;
  try { lines = tailLines(file, 512 * 1024); } catch (e) { return undefined; }  // CHECK-OK: no log = no record; the words decide
  for (let i = lines.length - 1; i >= 0; i--) {
    let r; try { r = JSON.parse(lines[i]); } catch (e) { continue; }
    if (!r || r.mode !== 'hook' || r.session !== session) continue;
    // written for THIS turn end: the classifier starts at the same Stop and takes >= 2.3 s (fastest of 3852 hook
    // records), so an older record is another reply - replies re-issued after a hold often share their 600-character
    // tail (replay 2026-12-15: nine records of one session with the same tail, one of them the held promise)
    if (!(Date.parse(r.at) >= T0 - LEAD_MS)) continue;
    const got = fold(r.text);
    if (!got || !want.endsWith(got) || got.length < Math.min(want.length, 300)) continue;
    return r.model && typeof r.model[field] === 'boolean' ? r.model : null;
  }
  return undefined;
}

function replyReading(cwd, session, text, field, waitMs = Number(process.env.REPLY_RECORD_WAIT_MS || 7000)) {
  if (!session || !fold(text)) return null;
  const file = process.env.REPLY_CLASSIFIER_LOG || path.join(cwd, '.claude-state', 'reply-classifier.jsonl');
  try { if (Date.now() - fs.statSync(file).mtimeMs > WIRED_MS) return null; } catch (e) { return null; }  // CHECK-OK: not wired = words
  const until = Math.min(Date.now() + waitMs, T0 + BUDGET_MS);
  for (;;) {
    const m = recordOf(file, session, text, field);
    if (m !== undefined) return m;
    if (Date.now() >= until) return null;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
  }
}

/** Is every hit sentence inside the part of the reply the classifier read? */
function seenAll(reply, hits) {
  const seen = fold(String(reply || '').slice(0, SEEN)).toLowerCase();
  return hits.length > 0 && hits.every((h) => seen.includes(fold(h).toLowerCase()));
}

module.exports = { replyReading, recordOf, seenAll, SEEN };
