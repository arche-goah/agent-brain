#!/usr/bin/env node
/**
 * Is a change a pure release commit - text and version only, no behaviour? The ONE reader for that question.
 *
 * WHY (measured 2026-12-03 on the macOS instance, release 2.1.8): train #711 was content-reviewed and hand-checked on
 * Windows at its head af975e7d. The release head d6e061c3 on top of it changed only CHANGELOG.md, changelog.d/ and the
 * version line of .claude-plugin/plugin.json (`git diff --name-only af19caf1 d6e061c3`). Still the merge gate asked a
 * content review of it, preflight check 8 and the pin report asked both OS hand reviews of it, and the release chain
 * planned a full lint and a second request to the Windows instance - one more round for identical code. A release-only
 * change inherits every check of the head it sits on; every behaviour PR still needs its own.
 *
 * Release-only: every changed file is CHANGELOG.md, a file under changelog.d/, .claude-plugin/plugin.json with only
 * its "version" line changed, or .claude-plugin/marketplace.json with only "ref" lines changed (a pin PR). Nothing
 * else, no empty diff. The pin case was measured 2026-12-05: #666 moved the beta pin v2.1.6 -> v2.1.7 (one "ref" line
 * plus a fragment) and still asked both OS hand checks; the operator the same day, translated: when only some
 * irrelevant text differs and the essential part, the reason for the OS and multi-device checks, stays identical, it
 * must not block. A ref names code that was checked as its own release; which ref a channel takes is no behaviour of
 * this repo.
 *
 *   node helpers/release-only.cjs --pr <n> [--repo owner/repo]   the PR's diff (gh pr diff)
 *   node helpers/release-only.cjs <git-dir> <base> <head>         a local range
 * Exit 0 release-only, 1 not (the line names why), 2 could not read (never counted as release-only).
 */
'use strict';
const { spawnSync } = require('child_process');

const TEXT_FILE = /^(CHANGELOG\.md|changelog\.d\/.+)$/;
// The JSON files and the one line each may change.
const ONLY_LINE = {
  '.claude-plugin/plugin.json': /^\s*"version"\s*:\s*"[^"]*"\s*,?\s*$/,
  // a release tag only: a ref to a branch or a bare sha names code no release checked (Windows review 2026-12-09, S1)
  '.claude-plugin/marketplace.json': /^\s*"ref"\s*:\s*"v\d+\.\d+\.\d+"\s*,?\s*$/,
};

/** Judge a unified diff: { ok: true|false, why }. */
function judgeDiff(diff) {
  if (!diff || !diff.trim()) return { ok: false, why: 'empty diff' };
  let file = null;
  let hunk = false;  // file headers (+++/---) stand only before a file's first @@ (Windows review 2026-12-09, N3)
  const files = new Set();
  for (const line of diff.split(/\r?\n/)) {
    // a binary diff shows no +/- line to refuse (Windows review of #913, G2: plugin.json with a NUL byte, or `*.json
    // binary` in an attributes file, passed): never release-only
    if (/^Binary files .* differ$/.test(line) || line.startsWith('GIT binary patch')) return { ok: false, why: `binary diff: ${line.slice(0, 80)}` };
    const h = /^diff --git a\/(.+?) b\/(.+)$/.exec(line);
    // git quotes a path with a non-ASCII character, `"` or `\` ("a/..." "b/..."): a header this reader cannot parse is
    // never release-only (macOS train review 2026-12-09: CHANGELOG.md plus a quoted new skills/<x>/SKILL.md passed).
    if (!h && line.startsWith('diff --git ')) return { ok: false, why: `unreadable file header: ${line.slice(0, 80)}` };
    if (h) {
      if (h[1] !== h[2]) return { ok: false, why: `renamed: ${h[1]} -> ${h[2]}` };
      file = h[2];
      hunk = false;
      files.add(file);
      if (!ONLY_LINE[file] && !TEXT_FILE.test(file)) return { ok: false, why: `changes ${file}` };
      continue;
    }
    if (line.startsWith('@@')) { hunk = true; continue; }
    if (!ONLY_LINE[file] || (!hunk && (line.startsWith('+++') || line.startsWith('---')))) continue;
    if ((line.startsWith('+') || line.startsWith('-')) && !ONLY_LINE[file].test(line.slice(1))) {
      return { ok: false, why: `${file} changes more than its allowed line: ${line.slice(0, 80)}` };
    }
  }
  if (!files.size) return { ok: false, why: 'no file in the diff' };
  return { ok: true, why: `release-only: ${files.size} file(s), text and version` };
}

function run(cmd, args) {
  // a .js/.cjs seam runs under this node: Windows refuses a .cmd shim through spawn (Windows review 2026-12-09, B3)
  if (/\.c?js$/.test(cmd)) { args = [cmd, ...args]; cmd = process.execPath; }
  const r = spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, windowsHide: true });
  return r.status === 0 ? r.stdout : null;
}

function releaseOnlyPr(n, repo) {
  const d = run(process.env.RELEASE_ONLY_GH || 'gh', ['pr', 'diff', String(n), ...(repo ? ['--repo', repo] : [])]);
  return d === null ? { ok: null, why: `PR #${n}: diff unreadable` } : judgeDiff(d);
}

function releaseOnlyRange(dir, base, head) {
  // --text: a file git or an attributes line calls binary still shows its lines (Windows review of #913, G2)
  const d = run('git', ['-C', dir, 'diff', '--no-color', '--no-renames', '--text', '--no-ext-diff', '--no-textconv', base, head]);
  return d === null ? { ok: null, why: `git diff ${base} ${head}: unreadable` } : judgeDiff(d);
}

module.exports = { judgeDiff, releaseOnlyPr, releaseOnlyRange };

if (require.main === module) {
  const a = process.argv.slice(2);
  let res;
  if (a[0] === '--pr' && a[1]) {
    const i = a.indexOf('--repo');
    res = releaseOnlyPr(a[1], i >= 0 ? a[i + 1] : '');
  } else if (a.length === 3) {
    res = releaseOnlyRange(a[0], a[1], a[2]);
  } else {
    process.stderr.write('usage: release-only.cjs --pr <n> [--repo owner/repo] | <git-dir> <base> <head>\n');
    process.exit(2);
  }
  process.stdout.write(res.why + '\n');
  process.exit(res.ok === null ? 2 : res.ok ? 0 : 1);
}
