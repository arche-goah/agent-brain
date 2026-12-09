#!/usr/bin/env bash
# covers: path-copy-gate
# Effect proof for helpers/path-copy-gate.cjs: a path in a table cell, a shortened path and a relative file path are
# held; a path on its own line, in a code block, a repo slug and a branch pass; a Stop feedback starts a new count.
# The cases live in the helper's own selftest so fixture and code cannot drift apart.
set -u
H="$(dirname "$0")/../helpers/path-copy-gate.cjs"
out=$(node "$H" --selftest 2>&1)
rc=$?
echo "$out"
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -aq '13 ok' || { echo "path-copy-gate: FAIL"; exit 1; }
echo "path-copy-gate fixtures: ALL passed"
