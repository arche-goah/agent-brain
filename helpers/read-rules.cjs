'use strict';
/**
 * read-rules.cjs - ONE reader for the JSON files a gate decides by (instance rules, stop-checks.json, a tool's
 * mechanism-rules.json, the template).
 *
 * WHY (weak-checks audit 2026-11-29, measured on copies): 88 places read `JSON.parse(fs.readFileSync(f))` inside a
 * try/catch whose fallback is "no rules". A rules file saved with a UTF-8 byte order mark (what PowerShell 5.1
 * `Out-File -Encoding utf8` writes) or with one comma too many therefore switched the instance's rules off without a
 * word: mechanism-guard DENY -> PASS, live-read-gate DENY -> PASS, release-freeze-gate rc 2 -> rc 0, and a broken
 * stop-checks.json dropped every instance stop check with rc 0. A missing file is a legitimate state (a brain that
 * never wrote one); an unreadable one is not - it is a finding, and a gate that cannot read its rules says so.
 *
 *   readJson(file)       -> { value, missing, error, reason }  (error = "<file>: <reason>")  BOM (UTF-8) and UTF-16 LE/BE are decoded, never an exception.
 *                           `missing` = the file is not there; `error` = it is there and could not be read or parsed.
 *                           An error is also recorded (below), so the stop dispatcher names it at the turn end.
 *   parseJsonFile(file)  -> the value; throws like `JSON.parse(fs.readFileSync(file, 'utf8'))` did (missing file,
 *                           bad JSON), with the BOM taken off and the parse error recorded. The drop-in for a site
 *                           that keeps its own fallback.
 *   stillUnreadable()    -> [{ file, error }] for every recorded file that is still broken; recorded files that
 *                           read again (or are gone) are dropped from the record. Read by helpers/stop-dispatcher.cjs.
 *
 * The record is `.claude-state/rules-unreadable.jsonl` under CLAUDE_PROJECT_DIR (else the working folder), written
 * only where that folder has a `.claude/` - a fixture run in a bare temp folder leaves nothing behind.
 * A new direct `JSON.parse(fs.readFileSync(` in helpers/ is held by scripts/json-reader-lint.py (shrink-only list).
 * Fixture: scripts/test-read-rules.sh
 */
const fs = require('fs');
const path = require('path');

function root() { return process.env.CLAUDE_PROJECT_DIR || process.cwd(); }
function recordFile() { return path.join(root(), '.claude-state', 'rules-unreadable.jsonl'); }

function decode(buf) {
  if (buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xfe) return buf.toString('utf16le').slice(1);
  if (buf.length >= 2 && buf[0] === 0xfe && buf[1] === 0xff) {
    const sw = Buffer.from(buf.subarray(0, buf.length - (buf.length % 2))); sw.swap16(); return sw.toString('utf16le').slice(1);
  }
  const t = buf.toString('utf8');
  return t.charCodeAt(0) === 0xfeff ? t.slice(1) : t;
}

function read(file) {
  let buf;
  try { buf = fs.readFileSync(file); } catch (e) {
    if (e && (e.code === 'ENOENT' || e.code === 'ENOTDIR')) return { value: null, missing: true, error: null, cause: e };
    return { value: null, missing: false, error: `unreadable (${(e && e.code) || (e && e.message) || e})`, cause: e };
  }
  try { return { value: JSON.parse(decode(buf)), missing: false, error: null }; } catch (e) {
    return { value: null, missing: false, error: `not valid JSON (${e.message})`, cause: e };
  }
}

function record(file, error) {
  try {
    if (!fs.existsSync(path.join(root(), '.claude'))) return;
    fs.mkdirSync(path.dirname(recordFile()), { recursive: true });
    fs.appendFileSync(recordFile(), JSON.stringify({ at: new Date().toISOString(), file: path.resolve(file), error }) + '\n');
  } catch (_) { /* the gate that called still says it in its own output */ }
}

function readJson(file) {
  const r = read(file);
  if (r.error) record(file, r.error);
  return { value: r.value, missing: r.missing, error: r.error ? `${file}: ${r.error}` : null, reason: r.error };
}

function parseJsonFile(file) {
  const r = read(file);
  if (r.missing) throw r.cause;
  if (r.error) { record(file, r.error); throw new Error(`${file}: ${r.error}`); }
  return r.value;
}

function stillUnreadable() {
  let lines = [];
  try { lines = fs.readFileSync(recordFile(), 'utf8').split('\n').filter(Boolean); } catch (_) { return []; }
  const seen = new Set();
  for (const l of lines) {
    try { const d = JSON.parse(l); if (d && d.file) seen.add(d.file); } catch (_) { /* a torn line */ }
  }
  const broken = [];
  for (const file of seen) {
    const r = read(file);
    if (r.error) broken.push({ file, error: r.error });
  }
  try {
    if (broken.length) fs.writeFileSync(recordFile(), broken.map((b) => JSON.stringify(b)).join('\n') + '\n');
    else fs.unlinkSync(recordFile());
  } catch (_) { /* next turn reads it again */ }
  return broken;
}

module.exports = { readJson, parseJsonFile, stillUnreadable, decode };
