#!/usr/bin/env bash
# covers: start-findings-wrap start-findings
#
# Fixture for helpers/start-findings-wrap.sh in the form hooks/hooks.json registers it:
#   bash start-findings-wrap.sh <source> -- bash <hook.sh>
# Bash calls bash here on purpose (os-traps OS-14): the wrapper's Python must start the `bash` that comes first on
# the PATH it was given (Git Bash on Windows), never the one the OS loader prefers (System32's WSL launcher - the
# Windows review of the wrapper measured `WSL ... execvpe /bin/bash failed`, the hook never ran, nothing recorded).
# Cases: a `bash <script>` hook's line is recorded; a fake `bash` first on PATH is the one that runs; a failing hook
# leaves a finding of its source (exit 0, printed in full) instead of silence; a hook that prints nothing passes.
#
# Usage: bash scripts/test-start-findings-wrap.sh   (exit 0 = all cases pass)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAP="$HERE/../helpers/start-findings-wrap.sh"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
fails=0
cases=0
ok()  { echo "  ok   $1"; cases=$((cases + 1)); }
bad() { echo "  FAIL $1 — $2"; fails=$((fails + 1)); cases=$((cases + 1)); }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "missing [$2] in [$3]" ;; esac; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# A path handed to a native process as DATA must be in its form (os-traps OS-3).
native() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
mkdir -p "$T/brain/.claude-state" "$T/fakebin"
export CLAUDE_PROJECT_DIR="$(native "$T/brain")" START_FINDINGS_TODAY=2026-12-12
STATE="$(native "$T/brain/.claude-state/start-findings.json")"
# texts of the open findings of one source, one per line
texts() {
  "$PY" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
print("\n".join(e.get("text","") for e in d.get("findings",{}).values() if e.get("source")==sys.argv[2] and not e.get("closed_at")))' "$STATE" "$1" 2>/dev/null
}
# "$BASH" (this shell) runs the wrapper itself: the PATH-order case puts a fake `bash` first on PATH.
run() { printf '{"session_id":"%s"}' "$1" | "$BASH" "$WRAP" "$2" -- "${@:3}"; }

printf '%s\n' 'cat >/dev/null' "echo '!! shellhook: 1 item to look at'" > "$T/hook.sh"
printf '%s\n' 'cat >/dev/null' "echo 'no network' >&2" 'exit 3' > "$T/bad.sh"
printf '%s\n' 'cat >/dev/null' 'exit 0' > "$T/quiet.sh"

out=$(run s-1 instance-sh bash "$T/hook.sh"); rc=$?
[ "$rc" -eq 0 ] && ok "a bash hook through the wrapper exits 0" || bad "a bash hook through the wrapper exits 0" "rc=$rc out=[$out]"
has "a bash hook's line is recorded under its source" "shellhook: 1 item to look at" "$(texts instance-sh)"

# The `bash` that runs is the first on PATH. bash.bat: what Python's shutil.which finds there on Windows (PATHEXT).
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' "echo '!! fake-bash: the bash first on PATH ran'" > "$T/fakebin/bash"
chmod +x "$T/fakebin/bash"
printf '@echo off\r\necho !! fake-bash: the bash first on PATH ran\r\n' > "$T/fakebin/bash.bat"
out=$(PATH="$T/fakebin:$PATH" run s-1 instance-path bash "$T/hook.sh")
has "the wrapped program is resolved in PATH order (the fake bash first on PATH ran)" "fake-bash: the bash first on PATH ran" "$(texts instance-path)"

out=$(run s-2 instance-sh bash "$T/bad.sh" 2>/dev/null); rc=$?
[ "$rc" -eq 0 ] && ok "a failing hook: the wrapper exits 0, so its output reaches the session" || bad "a failing hook: the wrapper exits 0" "rc=$rc"
has "a failing hook leaves a finding of its source" "instance-sh: the hook command failed" "$(texts instance-sh)"
has "the failure is printed in full" "instance-sh: the hook command failed" "$out"
has "the failure names the exit code" "exit 3" "$out"
has "the failure names the last stderr line" "no network" "$out"
has "a failed run keeps the source's earlier finding open" "shellhook: 1 item to look at" "$(texts instance-sh)"

out=$(run s-3 instance-quiet bash "$T/quiet.sh"); rc=$?
[ "$rc" -eq 0 ] && [ -z "$(texts instance-quiet)" ] && ok "a hook that prints nothing records nothing" || bad "a hook that prints nothing records nothing" "rc=$rc texts=[$(texts instance-quiet)]"

echo
echo "RESULT $((cases - fails))/$cases"   # the line scripts/fixture-counts.py compares, where the core has it
if [ "$fails" -eq 0 ]; then echo "start-findings-wrap fixtures: ALL passed"; else echo "start-findings-wrap fixtures: $fails FAILED"; fi
[ "$fails" -eq 0 ]
