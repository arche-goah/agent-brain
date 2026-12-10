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
 * A hook that cannot run must not lock the brain: when the brain's core/ lacks the hook script, this guard lets the
 * call through (exit 0, no output) and writes one stderr line naming the core update. When the pin has it, the guard
 * loads the pin's own preload (hooks/operator-lead.cjs) as the command did before. Fails open by design; it decides
 * nothing else. One preload only: the readers of hooks.json name a hook by its last script token (gate-malfunction.json).
 */
const fs = require('fs');
const path = require('path');
const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const main = process.argv[1] || '';
if (!main || !fs.existsSync(main)) {
  process.stderr.write(`brain-core: the plugin is newer than this brain's core/ pin - ${path.relative(root, main) || 'the hook script'} ` +
    'is missing; the gates are OFF for this call. Run the core update (the brain-update script in core/scripts).\n');
  process.exit(0);
}
const lead = path.join(path.dirname(path.dirname(main)), 'hooks', 'operator-lead.cjs');
if (fs.existsSync(lead)) require(lead);
