#!/usr/bin/env node
/**
 * What the running train still owes before its cut: the merged members without a counting review by another instance at
 * the head they were merged with - the judgement content-review-gate.cjs makes at the release merge, said before it.
 *
 *   node scripts/train-review-coverage.cjs [--core <clone>] [--repo owner/name] [--branch train/next] [--base origin/main]
 *
 * Exit 0 = none missing, 1 = some, 2 = could not be read (never counted as covered).
 *
 * WHY (2027-01-01, release 2.2.1): a member of low or medium risk merges without a review, so nothing open names it. Three
 * times the operator was told that two PRs and one hand test were missing; measured later, 23 of 81 members had no counting
 * review. The list of open PRs is not the list of what is missing. `release-scope.py queue` prints this line with its list.
 */
'use strict';
const path = require('path');
const { execFileSync } = require('child_process');
const gate = require('../helpers/content-review-gate.cjs');
const { members } = require('../helpers/train-members.cjs');

const arg = (name, dflt) => { const i = process.argv.indexOf(name); return i > 0 && process.argv[i + 1] ? process.argv[i + 1] : dflt; };
const core = arg('--core', path.join(__dirname, '..'));
const repo = arg('--repo', 'arche-goah/agent-brain');
const branch = arg('--branch', 'train/next');
const base = arg('--base', 'origin/main');
const unread = (why) => { console.log(`review coverage of ${branch}: NOT read (${why})`); process.exit(2); };
process.on('uncaughtException', (e) => unread(String(e.message).split('\n')[0].slice(0, 160)));   // a throw exits 1, and 1 says "read, some missing"

let m;
try {
  execFileSync('git', ['-C', core, 'fetch', '-q', 'origin', 'main', branch], { stdio: ['ignore', 'ignore', 'pipe'], timeout: 30000 });
  m = members(core, base, `origin/${branch}`);
} catch (e) { unread(String(e.stderr || e.message).trim().split('\n')[0].slice(0, 160)); }
const nrs = m.out.map((l) => (/^- #(\d+)/.exec(l) || [])[1]).filter(Boolean);
if (m.other.length) console.log(`review coverage of ${branch}: ${m.other.length} commit(s) that belong to no PR - ${m.other.slice(0, 3).join(' · ').slice(0, 200)}`);
// a merge that carries a change of its own was seen by no member review; the release gate holds until its review names it
const altered = gate.alteredMerges(core, base, `origin/${branch}`);
if (altered.length) console.log(`  merges with a change of their own, the release review has to name them: ${altered.map((s) => s.slice(0, 7)).join(' ')}`);
if (!nrs.length) { console.log(`review coverage of ${branch}: no merged member since ${base}`); process.exit(m.other.length || altered.length ? 1 : 0); }

const read = gate.readPrs(repo, nrs);
const missing = { 'no review': [], 'review holds': [], 'not readable': [] };
const st = {};
for (const n of nrs) {
  const p = read[n], sha = String((p && p.headRefOid) || '').toLowerCase();
  if (!sha) { missing['not readable'].push(`#${n}`); continue; }
  const own = gate.reviewed(p);
  st[n] = { p, sha, own, good: own.ok && own.oks.some((x) => gate.namesSha(x, sha)) };
}
// a held member that a later member answers counts, as at the release merge; the release PR is not there yet, so its thread is empty
const noRelease = { number: 0, body: '', comments: [], reviews: [] };
let ok = 0;
for (const n of Object.keys(st)) {
  const others = Object.keys(st).filter((m) => m !== n).map((m) => st[m]);
  if (st[n].good || gate.answeredBy(n, st[n], others, noRelease)) ok++;
  else missing[st[n].own.held.length ? 'review holds' : 'no review'].push(`#${n} (${gate.RISKS[gate.prRisk(st[n].p)]})`);
}
console.log(`review coverage of ${branch}: ${ok} of ${nrs.length} merged member(s) reviewed by another instance at their head`);
for (const [k, v] of Object.entries(missing)) if (v.length) console.log(`  ${k}: ${v.join(' ')}`);
process.exit(missing['not readable'].length ? 2 : ok < nrs.length || m.other.length || altered.length ? 1 : 0);
