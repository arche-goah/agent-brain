#!/usr/bin/env node
/**
 * review-cover.cjs — ONE reader for "is this head covered by reviews?": review chain plus tree equality.
 *
 * WHY (operator 2026-12-08, translated: "a review of the whole train by the second side ... at best only one review
 * round of the whole train"; measured the same day, docs of the macOS instance zug-review-runden_v1_2026-12-08): every
 * head move after a review asked for a full review at the exact new head - train #832 went through four heads and three
 * requests to the Windows side, two of them for fixes a delta review covers, and a rebuild with the SAME tree under a
 * new commit was asked again. The readers (content-review-gate, release-preflight check 8, the instance's pin-review
 * report and stamp gate) each compared the review's sha with the head, character by character.
 *
 * A head H is COVERED when
 *   - its tree equals the tree of a commit a positive review signs (a rebuild, a re-merge, a release commit on the same
 *     tree), or
 *   - a chain leads to it: a positive full review at H0, then positive delta reviews "A..B" (a review naming the range
 *     it read) whose A is covered, up to a B whose tree equals H's;
 * and no NEGATIVE review that names H (its sha, a sha of the same tree, or the B of a range) came after the last
 * positive one that covers it.
 * Trees, never clocks or commit ids alone: the same code under another commit id is the same code.
 *
 * Library: covers({ dir, head, reviews }) -> { ok, why, via }; reviews = [{ pos, ok, text }] in time order (pos rises).
 * CLI:     node review-cover.cjs --dir <repo> --head <sha>   (stdin: JSON array [{ ok, text }]; exit 0 covered, 1 not,
 *          2 head unreadable, 3 stdin no JSON array) - for the shell and Python readers. The review text is read
 *          through signedText() here, for every caller: the gate and release-preflight read a review the same way.
 */
'use strict';
const { execFileSync } = require('child_process');

const RANGE_RX = /\b([0-9a-f]{7,40})\.\.\.?([0-9a-f]{7,40})\b/gi;
const HEX_RX = /\b[0-9a-f]{7,40}\b/gi;

/** A review's `Verdict:` line (trimmed), or null when it has none. The LAST such line outside fenced code blocks and
 * outside `>` quotes: the form puts the verdict at the end, and a quoted earlier verdict, a probe input listed in Gaps
 * or a form template in a fence above it is not this review's conclusion (Windows review of #697, 2026-11-28: the
 * first match held an OK review on a quoted `> Verdict: changes needed` and passed a not OK under a fenced template).
 * `Verdict - not OK` (a dash for the colon) counts as a verdict line too. */
function verdictLine(text) {
  const isVerdict = (raw) => /^\s*(?:(?:[-*]|\d+[.)])\s*)*(?:\*\*)?verdict(?:\*\*)?\s*(?::|\s[-–—])/i.test(raw);
  let fence = null, last = null, inFence = null;
  for (const raw of String(text || '').split(/\r?\n/)) {
    if (fence) {
      // CommonMark: a fence closes on the same character, at least as long, with only blanks after it
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(raw);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) { fence = null; inFence = null; continue; }
      if (isVerdict(raw)) inFence = raw.trim();
      continue;
    }
    // CommonMark: a backtick fence's info string holds no backtick, so a line opening with ```x``` is an inline span
    const o = /^\s*(?:(`{3,})(?!.*`)|(~{3,}))/.exec(raw);
    if (o) { fence = o[1] || o[2]; continue; }
    if (isVerdict(raw)) last = raw.trim();
  }
  // a fence left open to the end is likelier a typo than a template: its verdict line counts, so the error holds
  // (Windows review of #697, round four: an unclosed fence hid the final not OK and the merge passed)
  return fence && inFence ? inFence : last;
}
/** A line that says which head the review read: "Train head reviewed: <sha>", "Reviewed at <sha>", "Content review at". */
const HEAD_LINE_RX = /\b(?:head\s+(?:reviewed|read|checked)|reviewed\s+(?:at|head)|review\s+(?:at|of))\b/i;
/** A line that names a sha the reviewer says it did NOT read ("moved to <sha> since, which I have not read"). */
const UNREAD_RX = /\bnot\s+(?:yet\s+)?(?:read|reviewed|checked|looked\s+at)\b|\bunread\b/i;
/** The review's lines outside fenced code blocks and `>` quotes (the prose the reviewer signs). */
function proseLines(text) {
  const out = [];
  let fence = null;
  for (const raw of String(text || '').split(/\r?\n/)) {
    if (fence) {
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(raw);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) fence = null;
      continue;
    }
    const o = /^\s*(?:(`{3,})(?!.*`)|(~{3,}))/.exec(raw);
    if (o) { fence = o[1] || o[2]; continue; }
    if (!/^\s*>/.test(raw)) out.push(raw);
  }
  return out;
}
/** The sha(s) a review signs (lowercase hex tokens), read in this order (Windows train review at d06e26e, 2026-11-29:
 * a sha anywhere - in a fence, in "moved to <sha> since, not read" - counted as "reviewed at"): (1) the first sha on the
 * `Verdict:` line; (2) else the first sha on each head line ("Train head reviewed: <sha>", "Reviewed at <sha>"); (3) else
 * every sha in the prose outside fences and quotes, except on a line that says the sha was not read. */
function signedShas(text) {
  const first = (line) => ((String(line || '').match(HEX_RX) || [])[0] || '').toLowerCase();
  const v = first(verdictLine(text));
  if (v) return [v];
  const lines = proseLines(text);
  const heads = lines.filter((l) => HEAD_LINE_RX.test(l)).map(first).filter(Boolean);
  if (heads.length) return [...new Set(heads)];
  return [...new Set(lines.filter((l) => !UNREAD_RX.test(l)).flatMap((l) => (l.match(HEX_RX) || []).map((x) => x.toLowerCase())))];
}
/** The text the chain reader reads: the shas the review signs and the "A..B" ranges it names, nothing from fences or quotes. */
function signedText(text) {
  const ranges = proseLines(text).join('\n').match(/\b[0-9a-f]{7,40}\.\.\.?[0-9a-f]{7,40}\b/gi) || [];
  // a sha that only stands as the end of a range is no full review of that commit (a delta review "A..B" read A in full
  // before, or not at all)
  const ends = new Set(ranges.flatMap((r) => r.toLowerCase().split(/\.\.\.?/)));
  return [...signedShas(text).filter((s) => !ends.has(s)), ...ranges].join(' ');
}

/** The shas a review SIGNS: delta ranges "A..B" and the single shas outside them, read through signedText() - no sha from a
 * fence, a `>` quote or a "not read" line (Windows review of PR 876: the --b64 path read every hex word as a full review). */
function named(text) {
  const t = signedText(text);
  const deltas = [...t.matchAll(RANGE_RX)].map((m) => [m[1].toLowerCase(), m[2].toLowerCase()]);
  const rest = t.replace(RANGE_RX, ' ');
  const full = [...new Set((rest.match(HEX_RX) || []).map((x) => x.toLowerCase()))];
  return { full, deltas };
}

function treeReader(dir) {
  const cache = new Map();
  return (sha) => {
    if (!sha) return null;
    if (cache.has(sha)) return cache.get(sha);
    let t = null;
    try {
      t = execFileSync('git', ['-C', dir, 'rev-parse', '--verify', '--quiet', `${sha}^{tree}`],
        { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] }).trim() || null;
    } catch (e) { t = null; }
    cache.set(sha, t);
    return t;
  };
}

/** { ok, why, via } - see the header. `tree` may be passed (fixtures); else read with git in `dir`. */
function covers({ dir, head, reviews, tree }) {
  const treeOf = tree || treeReader(dir || '.');
  const hTree = treeOf(String(head || '').toLowerCase());
  if (!hTree) return { ok: false, unreadable: true, why: `the head ${String(head || '?').slice(0, 7)} is not readable in ${dir || '.'}` };
  const rs = (reviews || []).map((r, i) => ({ pos: r.pos === undefined ? i : r.pos, ok: !!r.ok, ...named(r.text) }))
    .sort((a, b) => a.pos - b.pos);
  // covered trees and the last position of a positive review that brought each one in
  const covered = new Map();
  for (const r of rs.filter((x) => x.ok)) {
    for (const s of r.full) { const t = treeOf(s); if (t && !covered.has(t)) covered.set(t, { pos: r.pos, via: s }); }
  }
  for (let changed = true; changed;) {
    changed = false;
    for (const r of rs.filter((x) => x.ok)) {
      for (const [a, b] of r.deltas) {
        const ta = treeOf(a); const tb = treeOf(b);
        if (ta && tb && covered.has(ta) && !covered.has(tb)) { covered.set(tb, { pos: r.pos, via: `${a.slice(0, 7)}..${b.slice(0, 7)}` }); changed = true; }
      }
    }
  }
  const hit = covered.get(hTree);
  // the latest review that names this head's tree in any way decides when it is negative
  const neg = rs.filter((r) => !r.ok && (r.full.some((s) => treeOf(s) === hTree) || r.deltas.some(([, b]) => treeOf(b) === hTree)))
    .sort((a, b) => b.pos - a.pos)[0];
  if (neg && (!hit || neg.pos > hit.pos)) return { ok: false, why: 'a later review of this head is negative' };
  if (!hit) return { ok: false, why: `no positive review signs ${String(head).slice(0, 7)} or a commit of the same tree, and no delta chain reaches it` };
  return { ok: true, why: '', via: hit.via };
}

if (require.main === module) {
  const a = process.argv.slice(2);
  const opt = (k) => { const i = a.indexOf(k); return i >= 0 ? a[i + 1] : ''; };
  // --b64 <text>...: every following argument is one POSITIVE review, base64 (the shell readers' form, one per text)
  const b = a.indexOf('--b64');
  if (b >= 0) {
    const reviews = a.slice(b + 1).map((x, i) => ({ pos: i, ok: true, text: Buffer.from(x, 'base64').toString('utf8') }));
    const r = covers({ dir: opt('--dir') || '.', head: opt('--head'), reviews });
    process.stdout.write((r.ok ? `covered via ${r.via}` : `not covered: ${r.why}`) + '\n');
    process.exit(r.ok ? 0 : r.unreadable ? 2 : 1);
  }
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let reviews;
    try { reviews = JSON.parse(raw || '[]'); } catch (e) { process.stderr.write('review-cover: stdin is no JSON array\n'); process.exit(3); }
    const r = covers({ dir: opt('--dir') || '.', head: opt('--head'), reviews });
    process.stdout.write((r.ok ? `covered via ${r.via}` : `not covered: ${r.why}`) + '\n');
    process.exitCode = r.ok ? 0 : r.unreadable ? 2 : 1;
  });
}

module.exports = { covers, named, treeReader, verdictLine, proseLines, signedShas, signedText };
