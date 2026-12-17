#!/usr/bin/env node
/**
 * Is a rebuild of a merge train allowed once its review was asked? The freeze half of scripts/merge-train.sh.
 *
 * WHY (measured 2026-12-03 on the macOS instance, release 2.1.8, docs: the release review of that day, cause 1): 16 of
 * 24 requests between the two machines were re-reviews after a fix (9) or members added after the round started (7);
 * train #711 had seven heads. Every new head voids the review and the hand checks of the last one. The operator decided
 * 2026-12-05 (translated): at the cut one asks whether everything needed is there; once the operator's OK for a scope
 * stands, it is not questioned for days - "everything into the train" holds only until the cut. Nothing in the tools
 * held a member pushed into a train whose head was already asked for review.
 *
 * The freeze starts when the train PR is open (merge-train.sh is the one place the head is built, and the train PR is
 * opened together with the review request). A rebuild of that train (same name) that changes its member list or a
 * member's head is refused unless:
 *   - the latest content review on the train PR, at its current head, by some instance says the train is not OK
 *     (content-review-gate's verdict reading) and the rebuild only moves heads of existing members - a blocking finding
 *     fixed; recorded as class `behaviour-after-review`; or
 *   - the caller names an exception class (helpers/release-exceptions.json) and why: `--class <c> --why <text>`.
 *     Class `unclassified` is allowed too - a check is never refused for budget - and is printed as a finding.
 * A rebuild whose members and heads are unchanged (main moved under it) passes. Every rebuild after the freeze is
 * recorded as a line in the new manifest, and the lines of earlier rebuilds are carried over, so the train PR body
 * counts the rounds.
 *
 *   node helpers/train-freeze.cjs --pr-json FILE [--class C --why TEXT] -- '#N <sha>' ...
 * FILE: `gh pr view <train> --json author,body,headRefOid,comments,reviews`. Exit 0 = allowed (stdout: the record lines for
 * the manifest), 1 = refused (stderr: why and what to do), 2 = could not read.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { latestByKey, verdictLine, negative, namesSha } = require('./content-review-gate.cjs');

const RECORD = 'Rebuilt after the review request';
const CLASSES = JSON.parse(fs.readFileSync(path.join(__dirname, 'release-exceptions.json'), 'utf8')).classes;

/** The manifest's members { <n>: <sha> }: the form merge-train.sh writes, above "Left out:" (content-review-gate's). */
function members(body) {
  const out = {};
  const contains = String(body || '').split(/^Left out:/m)[0];
  for (const m of contains.matchAll(/^- #(\d+) \S+ ([0-9a-f]{7,40})[ \t]*$/gm)) out[m[1]] = m[2].toLowerCase();
  return out;
}

/** What changed between the frozen manifest and the new build: { added, dropped, moved } (PR numbers). */
function diff(old, now) {
  const same = (a, b) => a.startsWith(b) || b.startsWith(a);
  return {
    added: Object.keys(now).filter((n) => !(n in old)),
    dropped: Object.keys(old).filter((n) => !(n in now)),
    moved: Object.keys(now).filter((n) => n in old && !same(old[n], now[n])),
  };
}

/** The newest negative content review on the train PR that signs its current head, or null. */
function blocking(pr) {
  const head = String(pr.headRefOid || '').toLowerCase();
  const reviews = Object.entries(latestByKey(pr)).map(([key, { t, pos }]) => ({ key, t, pos, line: verdictLine(t) }))
    .filter((r) => namesSha(r.t, head)).sort((a, b) => b.pos - a.pos);
  return reviews.length && negative(reviews[0].line) ? reviews[0] : null;
}

function judge(pr, now, cls, why) {
  const old = members(pr.body);
  const d = diff(old, now);
  const carried = String(pr.body || '').split(/\r?\n/).filter((l) => l.startsWith(`- ${RECORD}`));
  if (!d.added.length && !d.dropped.length && !d.moved.length) return { ok: true, lines: carried };
  const what = [d.added.length && `new ${d.added.map((n) => '#' + n).join(' ')}`,
    d.dropped.length && `dropped ${d.dropped.map((n) => '#' + n).join(' ')}`,
    d.moved.length && `moved ${d.moved.map((n) => '#' + n).join(' ')}`].filter(Boolean).join(', ');
  const head = String(pr.headRefOid || '').slice(0, 7);
  if (cls) {
    if (!CLASSES[cls]) return { ok: false, why: `--class ${cls} is not an exception class (${Object.keys(CLASSES).join(', ')})` };
    if (!String(why || '').trim()) return { ok: false, why: '--class needs --why <text>: what the new head shows that the asked one could not' };
    const line = `- ${RECORD} at ${head} (class: ${cls}${cls === 'unclassified' ? ' - a finding' : ''}): ${what} - ${String(why).trim()}`;
    return { ok: true, lines: [...carried, line] };
  }
  const b = blocking(pr);
  if (b && !d.added.length && !d.dropped.length) {
    return { ok: true, lines: [...carried, `- ${RECORD} at ${head} (class: behaviour-after-review): ${what} - the review at the head by ${b.key} says "${b.line}"`] };
  }
  return { ok: false, why: `the train's review was asked at ${head || 'its head'} (the train PR is open); this rebuild changes it: ${what}.\n` +
    'A new member or a fix for a non-blocking finding rides the next train (ledger line `exit: next-train`). ' +
    'A blocking finding (a review at the head whose `Verdict:` is not OK) lets the members it names move without a flag. ' +
    `Otherwise name the exception: --class <${Object.keys(CLASSES).join('|')}> --why <text>.` };
}

if (require.main === module) {
  const a = process.argv.slice(2);
  const sep = a.indexOf('--');
  const end = sep >= 0 ? sep : a.length;
  const opt = (k) => { const i = a.indexOf(k); return i >= 0 && i + 1 < end ? a[i + 1] : ''; };
  let pr;
  try { pr = JSON.parse(fs.readFileSync(opt('--pr-json'), 'utf8')); } catch (e) {
    console.error(`train-freeze: the train PR could not be read (${e.message}) - not judged`); process.exit(2);
  }
  const now = {};
  for (const s of sep >= 0 ? a.slice(sep + 1) : []) {
    const m = /^#?(\d+)\s+([0-9a-f]{7,40})$/i.exec(s.trim());
    if (m) now[m[1]] = m[2].toLowerCase();
  }
  const r = judge(pr, now, opt('--class'), opt('--why'));
  if (!r.ok) { console.error(`train-freeze: ${r.why}`); process.exit(1); }
  if (r.lines.length) process.stdout.write(r.lines.join('\n') + '\n');
  process.exit(0);
}

module.exports = { members, diff, blocking, judge, RECORD };
