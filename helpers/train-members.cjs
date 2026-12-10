#!/usr/bin/env node
/**
 * The members of the rolling train branch train/next, read from git - never typed by hand.
 *
 * WHY (2026-12-10, root-cause review of the release path, cause U2): every gate on the release path reads a train's
 * members from manifest lines `- #N <branch> <sha>` in the train PR's body (content-review-gate CHECK 4,
 * release-preflight check 8, the instance pin reports). merge-train.sh writes them for a built train; for train/next
 * nobody did, so release 2.1.11 (#915) needed the list typed into the PR by hand, and a member left out of a typed list
 * would ride to main without any gate reading its review. Here the list comes from the branch itself: every PR merged
 * into train/next since main is one first-parent commit on it.
 *
 *   node helpers/train-members.cjs <dir> <base ref> <head ref>
 * Prints one manifest line per member, oldest first, in the form merge-train.sh writes:
 *   - #<n> <branch> <member head sha>
 * A merge commit "Merge pull request #N from <owner>/<branch>" gives its second parent as the member head; a squash
 * commit "<title> (#N)" gives itself (branch `squash`). Any other first-parent commit (the release wagon, a direct
 * commit) is no member and is named on stderr, so nothing rides along unnamed. Exit 0 printed, 1 git failed, 2 usage.
 */
'use strict';
const { execFileSync } = require('child_process');

function members(dir, base, head) {
  const git = (...a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  // %P and `rev-parse sha^2` are useless here: --first-parent rewrites the parents %P prints, and a shallow clone (the
  // brain's core submodule) grafts a merge to one parent - measured 2026-12-10 on b42b3481. The commit object itself
  // still names both parents.
  const log = git('log', '--first-parent', '--reverse', '--format=%H%x09%s', `${base}..${head}`);
  const out = [], other = [];
  for (const line of log.split('\n').filter(Boolean)) {
    const [sha, subject = ''] = line.split('\t');
    let m = /^Merge pull request #(\d+) from [^/\s]+\/(\S+)/.exec(subject);
    const second = m ? ([...git('cat-file', '-p', sha).matchAll(/^parent ([0-9a-f]{40})$/gm)][1] || [])[1] : '';
    if (m && second) { out.push(`- #${m[1]} ${m[2]} ${second}`); continue; }
    m = /\(#(\d+)\)\s*$/.exec(subject);
    if (m) { out.push(`- #${m[1]} squash ${sha}`); continue; }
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
      for (const o of other) console.error(`train-members: not a PR merge, no member: ${o}`);
    } catch (e) {
      console.error(`train-members: git log ${base}..${head} failed in ${dir}`);
      process.exitCode = 1;
    }
  }
}

module.exports = { members };
