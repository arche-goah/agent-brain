#!/usr/bin/env bash
# covers: run-keeper
# Effect proof for run-keeper.py: own start seen (no double start), a shell holding the text is no driver, grace,
# give-up after three restarts without progress, progress lifts the give-up, a working foreign GPU program blocks the
# start while an idle one does not, a pause with an end and a bare pause expire, an unreadable pause end keeps the
# pause, a second pass exits on the lock.
# The cases live in the script's own selftest so the fixture and the code cannot drift apart.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, RESULT line (fixture-lib.sh)
PY=python3
"$PY" -c 'import sys' 2>/dev/null || PY=python
out=$("$PY" -I "$(dirname "$0")/run-keeper.py" --selftest 2>&1)
rc=$?
echo "$out"
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -aq 'selftest ok'; then
  ok "run-keeper selftest passes"
else
  bad "run-keeper selftest: rc=$rc"
fi
# An unknown argument is the usage and exit 2, never a live pass (2026-12-10: `--help` ran one). Run in an empty
# brain so a live pass, if it happened, would leave its log there.
E="$(mktemp -d)"; mkdir -p "$E/scripts"; cp "$(dirname "$0")/run-keeper.py" "$E/scripts/"
cp "$(dirname "$0")"/json_file.py "$E/scripts/" 2>/dev/null
for arg in --help -h --dryy; do
  out=$(cd "$E" && "$PY" -I scripts/run-keeper.py "$arg" 2>&1); rc=$?
  if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -aq 'Usage:'; then ok "run-keeper $arg: usage, exit 2"
  else bad "run-keeper $arg: rc=$rc, wanted 2 with the usage: ${out:0:120}"; fi
done
if ls "$E/.claude-state" >/dev/null 2>&1; then bad "run-keeper: an unknown argument left a .claude-state (a live pass ran)"
else ok "run-keeper: an unknown argument runs no pass (no .claude-state written)"; fi
out=$(cd "$E" && "$PY" -I scripts/run-keeper.py --dry 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "run-keeper --dry still runs (control)" || bad "run-keeper --dry: rc=$rc ${out:0:120}"
rm -rf "$E"
fixture_end
