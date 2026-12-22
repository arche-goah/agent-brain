'use strict';
/**
 * The reply classifier's reading of THIS closing reply, for a Stop check whose word list has already hit.
 *
 * WHY (audit-audit 2026-12-14 AA-17, ledger series wortmuster-*): Stop checks read the closing message through word
 * lists while reply-classifier.cjs already reads the same message for the same shapes. A check switches one field at a
 * time, each only after a replay shows the field keeps every earlier real catch; the words stay the trigger (a check
 * waits only on its own hit) and the fallback. Readers: stoppen-gate (`announces_undone`), commitment-carrier-gate
 * (`future_promise`), root-cause-gate (`mishap`).
 *
 * The record (async Stop hook, written ~4 s later: median 4.2 s, p90 7.6 s over 3852 hook records on the macOS instance)
 * is matched by session, by the sha1 of the whole folded reply where the record carries one (`sha1`; older records
 * without it keep the tail match), by the reply's tail - it keeps the last 600 characters - and by its time: written
 * after this check started (less 1 s) and not more than 1 s ahead of the clock. The sha1 is what keeps an older reply
 * with the same tail from deciding when its record lands late (review #1081); the time bound alone did not. Waited for only where the log was
 * written in the last week (wired), at most REPLY_RECORD_WAIT_MS (7000) and never past 8 s of the caller's run (the
 * stop dispatcher kills a check at 10 s; a killed check judges nothing). Returns the model's object when it carries
 * `field` as a boolean, else null (no record in time, a failed call, an older classifier without the field): the
 * caller's words decide. The same matching as close-loss-gate's local reader (#1047), plus the sha1 and the time bound.
 * `earlierReadings`: the replies BEFORE this turn end (question-gate, `asks_operator`), matched by tail and time, no wait.
 * `SEEN`: the classifier reads the first 6000 characters of the reply; a hit beyond them is the words' alone.
 */
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const T0 = Date.now();
const BUDGET_MS = 8000;
const LEAD_MS = 1000;
const WIRED_MS = 7 * 24 * 3600 * 1000;
const SEEN = 6000;
const fold = (s) => String(s || '').replace(/\s+/g, ' ').trim();
/** The record's identity of the whole reply, written by reply-classifier.cjs next to the 600-character tail. */
const replySha1 = (s) => crypto.createHash('sha1').update(fold(s)).digest('hex');

/** ON DEMAND (audit-audit 2026-12-21 AA-10): a reader that has a hit asks for the reading of THIS reply by dropping an
 * empty file; reply-classifier.cjs --on-demand runs its model only for a reply that was asked for. The reader's own hit is
 * the trigger, so no second copy of its words decides whether the model runs. Written before the reader looks whether the
 * log is fresh: a week without a request would otherwise age the log and no request would ever be made again. */
const requestDir = (log) => path.join(path.dirname(log), 'reply-requests');
const requestFile = (log, session, text) => path.join(requestDir(log),
  crypto.createHash('sha256').update(`${session}\n${fold(text)}`).digest('hex'));
function requestReading(log, session, text) {
  try {
    if (!fs.existsSync(log)) return;   // no classifier writes here
    fs.mkdirSync(requestDir(log), { recursive: true });
    fs.writeFileSync(requestFile(log, session, text), '');
  } catch (e) { /* CHECK-OK: no request = no record in time; the caller's words decide */ }
}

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
  const id = replySha1(text);
  let lines;
  try { lines = tailLines(file, 512 * 1024); } catch (e) { return undefined; }  // CHECK-OK: no log = no record; the words decide
  for (let i = lines.length - 1; i >= 0; i--) {
    let r; try { r = JSON.parse(lines[i]); } catch (e) { continue; }
    if (!r || r.mode !== 'hook' || r.session !== session) continue;
    // written for THIS turn end: the classifier starts at the same Stop and takes >= 2.3 s (fastest of 3852 hook
    // records), so an older record is another reply - replies re-issued after a hold often share their 600-character
    // tail (replay 2026-12-15: nine records of one session with the same tail, one of them the held promise)
    // and never from the future: a wrong clock or a hand-written line would match every later reply with that tail
    const at = Date.parse(r.at);
    if (!(at >= T0 - LEAD_MS) || at > Date.now() + LEAD_MS) continue;
    // the same whole reply where the record names it (sha1): a re-issued reply's record landing after this check
    // started shares the tail but not the reply (review #1081). A record WITHOUT the field keeps the tail match: a
    // transition branch for writer/reader skew only - the writer runs from the core submodule, this reader from the
    // plugin cache, so after a plugin update the submodule's older writer can still write records without sha1 for a
    // while. For such a record review #1081's regression (a late record of another reply with the same tail decides)
    // stays open. Drop this branch (require r.sha1) once the pinned core carries the writer that writes sha1.
    if (r.sha1 !== undefined && r.sha1 !== id) continue;
    const got = fold(r.text);
    if (!got || !want.endsWith(got) || got.length < Math.min(want.length, 300)) continue;
    return r.model && typeof r.model[field] === 'boolean' ? r.model : null;
  }
  return undefined;
}

function replyReading(cwd, session, text, field, waitMs = Number(process.env.REPLY_RECORD_WAIT_MS || 7000)) {
  if (!session || !fold(text)) return null;
  const file = process.env.REPLY_CLASSIFIER_LOG || path.join(cwd, '.claude-state', 'reply-classifier.jsonl');
  requestReading(file, session, text);
  try { if (Date.now() - fs.statSync(file).mtimeMs > WIRED_MS) return null; } catch (e) { return null; }  // CHECK-OK: not wired = words
  const until = Math.min(Date.now() + waitMs, T0 + BUDGET_MS);
  for (;;) {
    const m = recordOf(file, session, text, field);
    if (m !== undefined) return m;
    if (Date.now() >= until) return null;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
  }
}

/** The readings of EARLIER replies of a session, for a Stop check that looks back over the session (question-gate: a
 *  question asked several replies ago). No wait - the record of a reply the operator has answered since landed long ago.
 *  One read of the log tail; returns (replyText, endedAt) => the model object when a record of that reply carries `field`
 *  as a boolean, else null (not wired, no record, an older classifier without the field). Matched by the 600-character
 *  tail (the closing message ends the reply) and by time: the FIRST such record written after the reply ended (less 1 s),
 *  not the newest - a later reply re-issued with the same tail is another reply. The caller passes the
 *  closing message, the part the record holds. Without `endedAt` the newest match. */
function earlierReadings(cwd, session, field) {
  const none = () => null;
  if (!session) return none;
  const file = process.env.REPLY_CLASSIFIER_LOG || path.join(cwd, '.claude-state', 'reply-classifier.jsonl');
  let lines;
  try {
    if (Date.now() - fs.statSync(file).mtimeMs > WIRED_MS) return none;
    lines = tailLines(file, 2 * 1024 * 1024);
  } catch (e) { return none; }  // CHECK-OK: not wired or unreadable = no reading; the caller's words decide
  const recs = [];
  for (const l of lines) {
    let r; try { r = JSON.parse(l); } catch (e) { continue; }
    if (r && r.mode === 'hook' && r.session === session && r.model && typeof r.model[field] === 'boolean') recs.push(r);
  }
  return (text, endedAt) => {
    const want = fold(text);
    if (!want) return null;
    const from = Date.parse(endedAt || '') - LEAD_MS;
    const fits = (r) => { const got = fold(r.text); return got && want.endsWith(got) && got.length >= Math.min(want.length, 300); };
    const hit = Number.isNaN(from) ? recs.filter(fits).pop() : recs.find((r) => Date.parse(r.at) >= from && fits(r));
    return hit ? hit.model : null;
  };
}

/** Is every hit sentence inside the part of the reply the classifier read? */
function seenAll(reply, hits) {
  const seen = fold(String(reply || '').slice(0, SEEN)).toLowerCase();
  return hits.length > 0 && hits.every((h) => seen.includes(fold(h).toLowerCase()));
}

module.exports = { replyReading, recordOf, earlierReadings, seenAll, replySha1, SEEN, requestReading, requestFile, requestDir };
