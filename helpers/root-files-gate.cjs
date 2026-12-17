#!/usr/bin/env node
/**
 * Stop check: no stray file or folder in the repo root.
 *
 * WHY (operator decision 2026-11-18, question dialog, translated: "a check at the turn end"): the
 * File Rules (`rules/working-rules.md`) name the files that may live in a brain's root and say
 * "never place other files in root". That line was prose. Measured that day: a browser tool wrote
 * two captures into a brain's root because it resolved a relative file name against the project
 * directory, and nothing held the turn; no running check read the root at all.
 *
 * The check does not care WHICH tool wrote it — it reads the state: an untracked, not ignored
 * file or folder directly in the root whose name is not on the list. Tracked ones are the repo's
 * history and a scan's matter, ignored ones are declared.
 *
 * Folders since 2026-12-17: the filter dropped every path with a "/", and git prints an untracked
 * folder as "name/", so a 114 MB render folder stood in a brain's root unreported. A folder counts
 * only when NOTHING in it is tracked: one with some new files, a submodule and a staged folder are
 * tracked. A nested git worktree or clone is an untracked folder like any other. `.claude` is the
 * harness's own, and before the first commit every folder is new, so none is judged there.
 *
 * The list: the core's root files below, plus what the instance declares in
 * `.claude/rules/root-files.json` (`{"allowed": ["name", …]}`) — an instance may extend the
 * whitelist, never silently.
 *
 * Exit 0 always; a block is `{decision: "block"}` on stdout. Fails open where it cannot measure
 * (no project directory, not a git repo, git missing).
 *
 * Frequency design: no cooldown on purpose. The trigger is a state, not a turn: it holds only
 * while a stray file exists, names each one, and moving or deleting it ends it for good. It holds
 * a turn at most once (`stop_hook_active` lets the re-issue through).
 */
const fs = require('fs');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
const { declare } = require('./stop-echo.cjs');

const CORE = ['README.md', 'CLAUDE.md', 'LICENSE', '.gitignore', '.gitattributes', '.gitmodules', '.mcp.json',
  '.env', '.env.example'];

function allowed(root) {
  let own = [];
  try {
    own = JSON.parse(fs.readFileSync(path.join(root, '.claude', 'rules', 'root-files.json'), 'utf8')).allowed || [];
  } catch (e) { /* no instance list */ }
  return new Set([...CORE, '.claude', ...own.map((n) => String(n).replace(/\/$/, ''))]);
}

/** Untracked or newly staged (added, renamed or copied into place), not ignored files directly in `root` that are
 * not on the list, and untracked folders there (named with their trailing "/"). A staged new file is still new to
 * the root (weak-checks run 2026-11-29, G22: `git add` of a stray file made it invisible here). */
function stray(root) {
  const out = execFileSync('git', ['-C', root, 'status', '--porcelain', '-z', '--untracked-files=normal'],
    { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  const ok = allowed(root);
  const isDir = (p) => Boolean(fs.statSync(path.join(root, p), { throwIfNoEntry: false })?.isDirectory());
  const fresh = [];
  const parts = out.split('\0');
  for (let i = 0; i < parts.length; i++) {
    const e = parts[i];
    if (e.length < 4) continue;
    const x = e[0];
    if (x === 'R' || x === 'C') i++; // -z: the source path follows as its own field
    if (e.startsWith('?? ')) fresh.push(e.slice(3));
    else if ('ARC'.includes(x) && !isDir(e.slice(3))) fresh.push(e.slice(3)); // a staged submodule has no "/"
  }
  const hits = fresh.filter((p) => !p.slice(0, -1).includes('/') && !ok.has(p.replace(/\/$/, '')));
  return hits.some((p) => p.endsWith('/')) && !hasCommit(root) ? hits.filter((p) => !p.endsWith('/')) : hits;
}

function hasCommit(root) {
  return spawnSync('git', ['-C', root, 'rev-parse', '--verify', '-q', 'HEAD'], { stdio: 'ignore' }).status === 0;
}

module.exports = { stray, CORE };

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input = {};
    try { input = JSON.parse(raw); } catch (e) { process.exit(0); }
    const root = process.env.CLAUDE_PROJECT_DIR || input.cwd;
    if (input.stop_hook_active || !root) process.exit(0);
    let files = [];
    try { files = stray(root); } catch (e) { process.exit(0); }
    if (!files.length) process.exit(0);
    console.log(JSON.stringify(declare({
      decision: 'block',
      reason: `ROOT-FILES — stray in the repo root: ${files.join(', ')}. Only the listed root files and ` +
        'the tracked folders live there (working-rules.md, File Rules). Move each to its folder, or delete it if ' +
        'you made it; generated output goes into .gitignore, a worktree leaves with `git worktree remove`. What ' +
        'belongs in the root is declared in .claude/rules/root-files.json ("allowed"), with the operator\'s word.',
    }, input)));
    process.exit(0);
  });
}
