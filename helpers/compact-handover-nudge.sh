#!/usr/bin/env bash
# compact-handover-nudge.sh - PostToolUse on every tool: starts node only while a session waits for its handover.
# The folder exists only then (compact-handover.cjs `hold`); a node start on each tool call would cost every brain.
# Its own file, not a `[ -d ... ] || node ...` line in hooks.json: the readers of a hook command take a script path.
R="${CLAUDE_PROJECT_DIR:-$PWD}"
[ -d "$R/.claude-state/compact-handover/held" ] || exit 0
exec node -r "$R/core/hooks/operator-lead.cjs" "$R/core/helpers/compact-handover.cjs" nudge
