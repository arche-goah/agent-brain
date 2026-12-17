#!/usr/bin/env bash
# covers: path-copy-gate
# Effect proof for helpers/path-copy-gate.cjs: a path in a table cell, a shortened path and a relative file path are
# held; a path on its own line, in a code block, a repo slug and a branch pass; a Stop feedback starts a new count.
# The cases live in the helper's own selftest so fixture and code cannot drift apart.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject H helpers/path-copy-gate.cjs
out=$(node "$H" --selftest 2>&1)
rc=$?
echo "$out"
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -aq '13 ok'; then
  ok "selftest: 13 cases (table, shortened, relative held; own line, code block, slug, branch pass; Stop feedback resets)"
else
  bad "selftest: rc=$rc, expected '13 ok'"
fi
fixture_end
