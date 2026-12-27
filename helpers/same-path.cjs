/**
 * same-path.cjs - the one path comparison of the gates: do two spellings name the same file, does one lie in the other?
 *
 * WHY (2026-12-23, both reads of #1263): session-areas, claim-write-gate and live-read-gate each had their own copy, so a
 * fix reached one of them. A session in another letter case was seen, its claim did not hold; a write through an 8.3 short
 * name was held, a Read of the required file through one did not count.
 *
 * Compared is the name the disk gives (links, 8.3 short names and another letter case resolved), with forward slashes. So
 * the volume decides whether two names that differ in letter case only are one file. What is not on the disk yet, and a
 * path as written, go by the system: without letter case on Windows and macOS. Fixtures: scripts/test-session-areas.sh,
 * test-claim-write-gate.sh, test-live-read-gate.sh
 */
'use strict';
const fs = require('fs');
const path = require('path');

const win = () => process.platform === 'win32';
const slashes = (p) => (win() ? p.replace(/\\/g, '/') : p);   // elsewhere a backslash is a letter of the name
// Git Bash, WSL and Cygwin write C:/x as /c/x, /mnt/c/x, /cygdrive/c/x
const drive = (p) => (win() ? p.replace(/^\/(?:mnt\/|cygdrive\/)?([a-z])(?=\/|$)\/?/i, '$1:/') : p);
const full = (p) => path.resolve(drive(slashes(String(p))));
/** The path as written, absolute, forward slashes, no slash at the end but the root's own: to store and to show. */
const norm = (p) => { const s = slashes(full(p)).replace(/\/+$/, ''); return /^(?:[a-z]:)?$/i.test(s) ? s + '/' : s; };
const join = (top, rest) => [rest.length ? top.replace(/\/$/, '') : top, ...rest].join('/');
const fold = (p) => (/^(?:win32|darwin)$/.test(process.platform) ? p.toLowerCase() : p);

/** The name the disk gives. What is not there yet resolves through its nearest existing folder, a link to it through its
 *  text: a write through such a link creates the target. `loose` is applied to the part the disk does not know. Never
 *  throws: a gate that fails lets its call pass. */
function real(p, loose = (x) => x) {
  let at = full(p); const rest = [];
  if (at.length > (win() ? 32767 : 4096)) return loose(norm(at));   // no system opens such a path: as written
  for (let links = 0; ;) {
    try { return join(norm(fs.realpathSync.native(at)), rest.map(loose)); } catch (e) { /* not there yet */ }   // CHECK-OK: the lines below are the answer for such a path
    const up = path.dirname(at);
    try {
      if (links < 40) { at = path.resolve(fs.realpathSync.native(up), fs.readlinkSync(at)); links++; continue; }
    } catch (e) { /* no link */ }   // CHECK-OK: no link, so its folder decides
    if (up === at) return loose(join(norm(at), rest));
    rest.unshift(path.basename(at)); at = up;
  }
}

const known = new Map();   // a hook process compares the same few paths again and again
/** Both names of a path to compare by: the disk's and the written one. */
function names(p) {
  let n = known.get(p);
  if (!n) known.set(p, n = [real(p, fold), fold(norm(p))]);
  return n;
}
const key = (p) => names(p)[0];

const same = (a, b) => key(a) === key(b);
const under = (a, b) => a === b || a.startsWith(b.endsWith('/') ? b : b + '/');
/** a lies in (or is) b, by the disk's names or as written: a link out of b is still a name in b. */
const inside = (a, b) => { const x = names(a), y = names(b); return under(x[0], y[0]) || under(x[1], y[1]); };

/** a lies in b, and b is a folder deeper inside c - by the disk's names, or all three as written, never one by each. */
const between = (a, b, c) => { const [x, y, z] = [a, b, c].map(names); return [0, 1].some((i) => under(x[i], y[i]) && under(y[i], z[i]) && y[i] !== z[i]); };

module.exports = { norm, real, key, same, inside, between };
