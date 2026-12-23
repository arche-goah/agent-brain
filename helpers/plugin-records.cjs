/**
 * plugin-records.cjs - which install record of a plugin applies to THIS brain: the node side of scripts/plugin_records.py
 * (the why stands there). `installed_plugins.json` keeps one record per scope, and the records of OTHER projects on the
 * machine sit in the same list. A record for this project wins over the user record; another project's is never ours.
 * A git worktree is the same project: Claude Code loads the main checkout's project plugins there (measured 2026-12-23,
 * 2.1.356), so a record for the main checkout counts too. A record whose folder is gone loads nothing; the next one counts.
 * Library, no hook. Fixture: scripts/plugin-records-test.py.
 */
const fs = require('fs');
const path = require('path');

const real = (p) => { try { return fs.realpathSync.native(p); } catch (e) { return String(p); } }; // CHECK-OK: a folder that is gone keeps its written path and matches no brain
const same = (a, b) => (process.platform === 'win32' ? real(a).toLowerCase() === real(b).toLowerCase() : real(a) === real(b));

/** The main checkout when `root` is a git worktree (its `.git` is a file that names it), else ''. No process: a hook asks per call. */
function mainCheckout(root) {
  try {
    const m = /^gitdir:\s*(.+?)[\\/]\.git[\\/]worktrees[\\/][^\\/]+\s*$/.exec(fs.readFileSync(path.join(root, '.git'), 'utf8'));
    return m ? path.resolve(root, m[1]) : '';
  } catch (e) { return ''; } // CHECK-OK: .git is a folder or missing - no worktree
}

/** The record that applies to the project `root`, or null. `records` = the list under a plugin id. */
function ownRecord(records, root) {
  const all = (Array.isArray(records) ? records : []).filter((r) => r && typeof r === 'object');
  const of = (dir) => all.filter((r) => dir && typeof r.projectPath === 'string' && r.projectPath && same(r.projectPath, dir))
    .sort((a, b) => (b.scope === 'local') - (a.scope === 'local'));   // the narrower scope first, as in the settings
  let fit = of(root);
  if (!fit.length && root) fit = of(mainCheckout(root));
  fit = [...fit, ...all.filter((r) => !r.projectPath)];
  return fit.find((r) => !r.installPath || fs.existsSync(r.installPath)) || fit[0] || null;
}

module.exports = { ownRecord };
