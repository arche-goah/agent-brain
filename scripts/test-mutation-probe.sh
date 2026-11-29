#!/usr/bin/env bash
# covers: mutation-probe
# Negative control for scripts/mutation-probe.py: a throwaway repo with one gate, a STRONG suite (reads the decision,
# fails when the gate is missing) and a deliberately WEAK suite (skips when the gate is missing, allow cases only).
# The probe must report the weak suite under both mutants and never the strong one; a suite red without a mutant is
# "not measured" and red; a declared survivor needs a reason. A Python subject shows the stub is language-aware.
# Usage: bash scripts/test-mutation-probe.sh   (exit 0 = all fixtures pass)
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, RESULT line (fixture-lib.sh)
need_subject MP scripts/mutation-probe.py
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
R="$T/repo"; mkdir -p "$R/helpers" "$R/scripts"

printf '%s\n' "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{if(s.includes('bad'))console.log(JSON.stringify({decision:'block',reason:'DEMO-GATE'}));process.exit(0)});" > "$R/helpers/demo-gate.cjs"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' \
  '[ -f "$G" ] || { echo "FAIL gate missing"; exit 1; }' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) echo "FAIL bad not blocked"; exit 1;; esac' \
  'out=$(echo good | node "$G"); [ -z "$out" ] || { echo "FAIL good blocked"; exit 1; }' 'echo "RESULT 2/2"' > "$R/scripts/test-demo-gate.sh"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' \
  '[ -f "$G" ] || { echo "  --  demo-gate not in this layout"; exit 0; }  # CHECK-OK: the deliberately weak suite of the negative control' \
  'out=$(echo good | node "$G"); [ -z "$out" ] && echo "OK good allows" || exit 1' > "$R/scripts/test-weak-demo.sh"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'echo "broken setup"; exit 1' > "$R/scripts/test-broken-demo.sh"
printf '%s\n' 'import sys' 'print("FOUND 1" if "x" in sys.argv[1:] else "FOUND 0")' > "$R/scripts/demo-check.py"
printf '%s\n' 'import subprocess, sys, os' 'here = os.path.dirname(os.path.abspath(__file__))' \
  'out = subprocess.run([sys.executable, os.path.join(here, "demo-check.py"), "x"], capture_output=True, text=True).stdout' \
  'sys.exit(0 if "FOUND 1" in out else 1)' > "$R/scripts/demo-check-test.py"

run() { "$PY" "$MP" --root "$R" --jobs 2 --timeout 60 "$@" 2>&1; }
out=$(run); rc=$?
[ "$rc" = 1 ] && ok "a weak suite makes the probe red (rc 1)" || bad "probe rc=$rc on a weak suite: $out"
case "$out" in *"SURVIVED  stub   helpers/demo-gate.cjs <- scripts/test-weak-demo.sh"*) ok "the weak suite survives the always-allow stub - reported";;
  *) bad "the stub survivor is not reported: $out";; esac
case "$out" in *"SURVIVED  delete helpers/demo-gate.cjs <- scripts/test-weak-demo.sh"*) ok "the weak suite survives the deleted gate - reported";;
  *) bad "the delete survivor is not reported: $out";; esac
case "$out" in *"<- scripts/test-demo-gate.sh"*) bad "the strong suite was reported: $out";; *) ok "the strong suite kills both mutants (not reported)";; esac
case "$out" in *"<- scripts/demo-check-test.py"*) bad "the python suite was reported - the .py stub is not language-aware: $out";;
  *) ok "a python subject is stubbed in python and its suite kills it";; esac
case "$out" in *"NOT MEASURED  scripts/test-broken-demo.sh"*) ok "a suite red without a mutant is reported as not measured";;
  *) bad "the broken suite is not reported: $out";; esac
case "$out" in *"4 pair(s)"*) ok "four pairs discovered (three by covers:, one by name)";; *) bad "pair count: $out";; esac

out=$(run --gate demo-check); rc=$?
case "$rc:$out" in "0:"*"1 pair(s), 2 mutant(s): 2 killed"*) ok "--gate: fast mode probes one subject only";; *) bad "--gate rc=$rc: $out";; esac
out=$(run --gate no-such-gate); rc=$?
[ "$rc" = 2 ] && ok "--gate on a subject no suite covers is a usage error, never green" || bad "--gate unknown rc=$rc: $out"

rm "$R/scripts/test-broken-demo.sh"
printf '%s\n' '{"accepted":[' \
  '{"subject":"helpers/demo-gate.cjs","suite":"scripts/test-weak-demo.sh","mutant":"stub","reason":"fixture: declared on purpose"},' \
  '{"subject":"helpers/demo-gate.cjs","suite":"scripts/test-weak-demo.sh","mutant":"delete","reason":"fixture: declared on purpose"}]}' > "$R/scripts/mutation-probe.json"
out=$(run); rc=$?
case "$rc:$out" in "0:"*"declared  stub"*"2 declared"*) ok "a survivor declared with a reason passes and is still printed";; *) bad "declared rc=$rc: $out";; esac
sed -i.bak 's/"reason":"fixture: declared on purpose"}]}/"reason":""}]}/' "$R/scripts/mutation-probe.json"
out=$(run); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  delete"*) ok "a declaration without a reason declares nothing";; *) bad "empty reason rc=$rc: $out";; esac

fixture_end
