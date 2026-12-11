'use strict';
/**
 * pin-guard.cjs - the preload of the blocking PreToolUse hook, loaded from the PLUGIN (${CLAUDE_PLUGIN_ROOT}), not
 * from the brain's core/ pin.
 *
 * WHY (measured 2026-12-10 on a Windows instance): the plugin is updated by the marketplace, the core/ pin by
 * brain-update.sh - two carriers of one version that move apart. Plugin 2.1.12 over a v2.1.8 pin pointed the hook at
 * core/helpers/pretool-dispatcher.cjs, which v2.1.8 does not have; node failed with "Cannot find module", the hook's
 * onFailure "block" held EVERY tool call, and the AI could not even read a file - six hand-step round trips to get out.
 *
 * NARROW, not total (Windows release review of #959): passing every call would turn every PreToolUse guard off for the
 * whole session (input control, secrets, mechanism) with a stderr line the model never sees. So on a pin without the
 * dispatcher: reading tools and the core update itself pass; every other call is DENIED with a reason that names the
 * update - the AI sees it and runs the update itself, no hand step. When the pin has the dispatcher, the guard loads the
 * pin's own preload (hooks/operator-lead.cjs) as the command did before.
 * One preload only: the readers of hooks.json name a hook by its last script token (gate-malfunction.json).
 */
const fs = require('fs');
const path = require('path');
const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const main = process.argv[1] || '';
const READ_ONLY = new Set(['Read', 'Grep', 'Glob', 'LS', 'NotebookRead']);
const UPDATE = /(^|[\s;&|"'/])brain-update\.sh\b/;

if (!main || !fs.existsSync(main)) {
  let input = {};
  try { input = JSON.parse(fs.readFileSync(0, 'utf8') || '{}'); } catch (e) { input = {}; }  // CHECK-OK: unreadable input = an unknown call, denied below (strict side)
  const tool = String(input.tool_name || '');
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  if (READ_ONLY.has(tool) || ((tool === 'Bash' || tool === 'PowerShell') && UPDATE.test(cmd))) process.exit(0);
  const missing = path.relative(root, main) || 'core/helpers/pretool-dispatcher.cjs';
  process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
    permissionDecisionReason: `brain-core: the plugin is newer than this brain's core/ pin (${missing} is missing), so the ` +
      'guards cannot run. Reading still works. Run the core update first: bash core/scripts/brain-update.sh' } }));
  process.exit(0);
}
const lead = path.join(path.dirname(path.dirname(main)), 'hooks', 'operator-lead.cjs');
if (fs.existsSync(lead)) require(lead);
