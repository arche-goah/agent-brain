#!/usr/bin/env node
/**
 * The members of the rolling train branch train/next, read from git - never typed by hand.
 *
 * WHY (2026-12-10, root-cause review of the release path, cause U2): every gate on the release path reads a train's
 * members from manifest lines `- #N <branch> <sha>` in the train PR's body (content-review-gate CHECK 4,
 * release-preflight check 8, the instance pin reports). merge-train.sh writes them for a built train; for train/next
 * nobody did, so release 2.1.11 (#915) needed the list typed into the PR by hand, and a member left out of a typed list
 * would ride to main without any gate reading its review. Here the list comes from the branch itself: every PR merged
 * into train/next since main is one first-parent merge commit on it.
 *
 *   node helpers/train-members.cjs <dir> <base ref> <head ref>
 * Prints one manifest line per member, oldest first, in the form merge-train.sh writes:
 *   - #<n> <branch> <member head sha>
 * A merge commit "Merge pull request #N from <owner>/<branch>" gives its second parent as the member head. A merge of
 * main into train/next (its second parent is an ancestor of <base>) carries nothing new and is skipped, and so is a
 * release-only commit (helpers/release-only.cjs: the wagon - text and version, no behaviour). ANY other
 * first-parent commit - a direct commit, a squash - fails the read (exit 1, named on stderr): content that reached
 * train/next without its own PR merge has no review a gate could read, so the release must not ride over it (Windows
 * review of #919, M1/M2: a direct commit only reached stderr and the wagon went on with exit 0; a squash subject
 * "(#N)" could name any PR). Exit 0 printed, 1 a commit without a PR merge or git failed, 2 usage.
 */
'use strict';
const { execFileSync } = require('child_process');
const { releaseOnlyRange } = require('./release-only.cjs');

const BETA_CHANNEL = 'brain-core-next';
// Every marketplace ref that differs between a and b belongs to the beta channel and becomes `tag`; an unreadable
// file counts as a change of some other ref (false - never passed).
function onlyBetaRef(git, a, b, tag) {
  const refs = (rev) => {
    try { git('cat-file', '-e', `${rev}:.claude-plugin/marketplace.json`); } catch (e) { return {}; }  // CHECK-OK: no marketplace file at rev - no ref there
    try {
      const m = JSON.parse(git('show', `${rev}:.claude-plugin/marketplace.json`));
      return Object.fromEntries((m.plugins || []).map((p) => [p.name, (p.source || {}).ref]));
    } catch (e) { return null; }  // CHECK-OK: unreadable - the caller treats null as "not the wagon"
  };
  const ra = refs(a), rb = refs(b);
  if (!ra || !rb) return false;
  for (const name of new Set([...Object.keys(ra), ...Object.keys(rb)])) {
    if (ra[name] === rb[name]) continue;
    if (name !== BETA_CHANNEL || rb[name] !== tag) return false;
  }
  return true;
}

function members(dir, base, head) {
  const git = (...a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  const isAncestor = (a, b) => {
    try { git('merge-base', '--is-ancestor', a, b); return true; } catch (e) { return false; }  // CHECK-OK: not an ancestor or git failed - the commit is then judged as a plain commit, never passed
  };
  // %P and `rev-parse sha^2` are useless here: --first-parent rewrites the parents %P prints, and a shallow clone (the
  // brain's core submodule) grafts a merge to one parent - measured 2026-12-10 on b42b3481. The commit object itself
  // still names both parents.
  const log = git('log', '--first-parent', '--reverse', '--format=%H%x09%s', `${base}..${head}`);
  const out = [], other = [];
  for (const line of log.split('\n').filter(Boolean)) {
    const [sha, subject = ''] = line.split('\t');
    const parents = [...git('cat-file', '-p', sha).matchAll(/^parent ([0-9a-f]{40})$/gm)].map((m) => m[1]);
    const m = /^Merge pull request #(\d+) from [^/\s]+\/(\S+)/.exec(subject);
    if (m && parents[1]) { out.push(`- #${m[1]} ${m[2]} ${parents[1]}`); continue; }
    if (parents[1] && isAncestor(parents[1], base)) continue;   // main merged into train/next: nothing new
    // the wagon itself (release.sh wagon): text and version only, no behaviour a review could miss - a second wagon after
    // a late fix reads past the first one (2026-12-11, 2.1.14 #993)
    // Narrowed after the content review of #1010: release-only alone also passed a direct commit that moves the STABLE
    // pin or edits the changelog by hand. The wagon is the commit release.sh writes: its subject, release-only, and the
    // one ref it may move is the beta channel's, to that version.
    const w = /^chore: release (\d+\.\d+\.\d+)$/.exec(subject);
    if (w && !parents[1] && parents[0] && releaseOnlyRange(dir, parents[0], sha).ok === true
        && onlyBetaRef(git, parents[0], sha, `v${w[1]}`)) continue;
    other.push(`${sha.slice(0, 7)} ${subject}`);
  }
  return { out, other };
}

if (require.main === module) {
  const [dir, base, head] = process.argv.slice(2);
  if (!dir || !base || !head) {
    console.error('usage: train-members.cjs <dir> <base ref> <head ref>');
    process.exitCode = 2;
  } else {
    try {
      const { out, other } = members(dir, base, head);
      if (out.length) process.stdout.write(out.join('\n') + '\n');
      for (const o of other) console.error(`train-members: reached train/next without a PR merge, no review to read: ${o}`);
      if (other.length) process.exitCode = 1;
    } catch (e) {
      console.error(`train-members: git log ${base}..${head} failed in ${dir}`);
      process.exitCode = 1;
    }
  }
}

module.exports = { members };
