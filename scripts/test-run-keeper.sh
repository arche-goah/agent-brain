#!/usr/bin/env bash
# covers: run-keeper
# Effect proof for run-keeper.py: own start seen (no double start), a shell holding the text is no driver, grace,
# give-up after three restarts without progress, progress lifts the give-up, a working foreign GPU program blocks the
# start while an idle one does not, a pause with an end and a bare pause expire, a second pass exits on the lock.
# The cases live in the script's own selftest so the fixture and the code cannot drift apart.
set -u
PY=python3
"$PY" -c 'import sys' 2>/dev/null || PY=python
out=$("$PY" -I "$(dirname "$0")/run-keeper.py" --selftest 2>&1)
rc=$?
echo "$out"
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -aq 'selftest ok' || { echo "run-keeper: FAIL"; exit 1; }
echo "run-keeper fixtures: ALL passed"
