/**
 * plugin-records.cjs - which install record of a plugin applies to THIS brain: the node side of scripts/plugin_records.py
 * (the why stands there). `installed_plugins.json` keeps one record per scope, and the records of OTHER projects on the
 * machine sit in the same list. A record for this project wins over the user record; another project's is never ours.
 * Library, no hook. Fixture: scripts/plugin-records-test.py.
 */
const fs = require('fs');

const real = (p) => { try { return fs.realpathSync.native(p); } catch (e) { return String(p); } }; // CHECK-OK: a folder that is gone keeps its written path and matches no brain
const same = (a, b) => (process.platform === 'win32' ? real(a).toLowerCase() === real(b).toLowerCase() : real(a) === real(b));

/** The record that applies to the project `root`, or null. `records` = the list under a plugin id. */
function ownRecord(records, root) {
  const all = (Array.isArray(records) ? records : []).filter((r) => r && typeof r === 'object');
  return all.find((r) => r.projectPath && root && same(r.projectPath, root)) || all.find((r) => !r.projectPath) || null;
}

module.exports = { ownRecord };
