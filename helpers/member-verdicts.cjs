#!/usr/bin/env node
/**
 * The content reviews of a merge train's members, read ONCE when the train is built (scripts/merge-train.sh), written
 * into the manifest for content-review-gate to fall back on at the merge.
 *
 * WHY (measured 2026-12-03 on the macOS instance, release 2.1.8): the merge of train #711 was held because thirteen
 * members came back "unreadable" from GitHub inside the hook's time budget (`gh` reads of 51 members); the reviews were
 * there, and the merge went through with a CONTENT-REVIEW-OK marker. Over 30 days the gate timed out 50 times and its
 * marker sat in 80 calls - a marker that is always needed hides the case where the gate is right. The members' reviews
 * do not change between the build and the merge unless someone posts a new one, so the build - which reads every member
 * anyway - writes what it read, and an unreadable member at the merge is a malfunction report, not a hold.
 *
 *   node helpers/member-verdicts.cjs <owner/repo> <train head sha> <n>:<member head sha> ...
 * Prints:
 *   Reviews read at build (train head <sha>):
 *   - review #<n> <member sha> ok by <key>     a content review by another instance signs the member at that head
 *   - review #<n> <member sha> open            no such review at that head (the merge gate reads it live)
 *   - review #<n> <member sha> unread          gh did not answer
 * The gate counts only `ok` lines, only for a member it could not read itself, only when the train head named here is
 * the PR's head and the member sha is the one in the manifest. Exit 0 printed, 2 usage. Seam: CONTENT_REVIEW_GATE_GH.
 */
'use strict';
const { readPrs, reviewed, namesSha, KEY_RX } = require('./content-review-gate.cjs');

const HEADER = 'Reviews read at build (train head ';

function lines(repo, head, members) {
  const read = readPrs(repo, members.map((m) => m.n));
  const out = [`${HEADER}${head}):`];
  for (const { n, sha } of members) {
    const p = read[n];
    if (!p) { out.push(`- review #${n} ${sha} unread`); continue; }
    const r = reviewed(p);
    const at = r.ok ? r.oks.find((t) => namesSha(t, sha)) : null;
    const key = at ? ((KEY_RX.exec(at) || [])[1] || '').toLowerCase() : '';
    out.push(at && key ? `- review #${n} ${sha} ok by ${key}` : `- review #${n} ${sha} open`);
  }
  return out;
}

/** The record in a train PR body: { head, ok: { <n>: { sha, key } } }, or null when the body has none.
 * `header` is the record's first words (HEADER; a parameter so the escaping is testable), matched literally. */
function parse(body, header = HEADER) {
  const text = String(body || '');
  const lit = String(header).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const h = new RegExp(`^${lit}([0-9a-f]{40})\\):[ \\t]*$`, 'm').exec(text);
  if (!h) return null;
  const ok = {};
  for (const m of text.slice(h.index).matchAll(/^- review #(\d+) ([0-9a-f]{7,40}) ok by ([0-9a-f]{6,})[ \t]*$/gm)) {
    ok[m[1]] = { sha: m[2].toLowerCase(), key: m[3].toLowerCase() };
  }
  return { head: h[1].toLowerCase(), ok };
}

if (require.main === module) {
  const [repo, head, ...rest] = process.argv.slice(2);
  const members = rest.map((s) => /^#?(\d+):([0-9a-f]{7,40})$/i.exec(s)).filter(Boolean)
    .map((m) => ({ n: m[1], sha: m[2].toLowerCase() }));
  if (!repo || !/^[0-9a-f]{40}$/i.test(head || '') || !members.length) {
    console.error('usage: member-verdicts.cjs <owner/repo> <train head sha, 40 hex> <n>:<sha> ...');
    process.exitCode = 2;
  } else {
    process.stdout.write(lines(repo, head.toLowerCase(), members).join('\n') + '\n');
  }
}

module.exports = { lines, parse, HEADER };
