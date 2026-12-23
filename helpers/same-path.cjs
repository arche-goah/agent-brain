/**
 * same-path.cjs - the one path comparison of the gates: do two spellings name the same file, does one lie in the other?
 *
 * WHY (2026-12-23, both reads of #1263): session-areas, claim-write-gate and live-read-gate each had their own copy, so a
 * fix reached one of them. A session in another letter case was seen, its claim did not hold; a write through an 8.3 short
 * name was held, a Read of the required file through one did not count.
 *
 * Compared is the name the disk gives (links and 8.3 short names resolved), with forward slashes, and without letter case
 * on Windows and macOS. That goes by the system, not by the volume: on a Mac volume that tells letter case apart, two names
 * that differ only there count as one. Fixtures: scripts/test-session-areas.sh, test-claim-write-gate.sh,
 * test-live-read-gate.sh
 */
'use strict';
const fs = require('fs');
const path = require('path');

const full = (p) => path.resolve(String(p).replace(/\\/g, '/'));
/** The path as written, absolute, forward slashes, no slash at the end: to store and to show. */
const norm = (p) => full(p).replace(/\\/g, '/').replace(/\/+$/, '');
const fold = (p) => (/^(?:win32|darwin)$/.test(process.platform) ? p.toLowerCase() : p);

/** The name the disk gives. What is not there yet resolves through its nearest existing folder, a link to it through its
 *  text: a write through such a link creates the target. */
function real(p, links = 0) {
  const at = full(p), up = path.dirname(at);
  try { return norm(fs.realpathSync.native(at)); } catch (e) { /* not there yet */ }   // CHECK-OK: the lines below are the answer for such a path
  let to = '';
  try { to = links < 40 ? fs.readlinkSync(at) : ''; } catch (e) { /* no link */ }   // CHECK-OK: no link, so its folder decides
  if (to) return real(path.resolve(`${real(up)}/`, to), links + 1);
  return up === at ? norm(at) : `${real(up, links)}/${path.basename(at)}`;
}

const known = new Map();   // a hook process compares the same few paths again and again
/** Both names of a path to compare by: the disk's and the written one. */
function names(p) {
  let n = known.get(p);
  if (!n) known.set(p, n = [fold(real(p)), fold(norm(p))]);
  return n;
}
const key = (p) => names(p)[0];

const same = (a, b) => key(a) === key(b);
const under = (a, b) => a === b || a.startsWith(b + '/');
/** a lies in (or is) b, by the disk's names or as written: a link out of b is still a name in b. */
const inside = (a, b) => { const x = names(a), y = names(b); return under(x[0], y[0]) || under(x[1], y[1]); };

module.exports = { norm, real, key, same, inside };
