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
# The probe runs on Windows when the bash Python starts is Git Bash and refuses where it is WSL's or none
# (docs/os-traps.md OS-14). Where it refuses, its cases would pass on the refusal line alone (Windows review of #722,
# 2026-12-02: 9 of 29 passed vacuously), so the suite ends there - and it asks the probe, not the system's name: until
# 2026-12-24 it skipped on every Windows, and a new case (the entry with its folder, #1296) ran on no Windows machine
# while the probe itself ran there. Measured on Windows 11 with Git Bash: 42 of 42.
refusal=$("$PY" "$MP" --list 2>&1 >/dev/null)
case "$refusal" in *"the probe refuses"*)
  echo "  --  the probe refuses here: the bash Python starts is not Git Bash (docs/os-traps.md OS-14)"; echo "RESULT 0/0 skipped: probe refuses here"; exit 0;; esac
# absent out needle ok-text bad-text : an absence counts only in output where the probe really ran
absent() {
  case "$1" in *"$2"*) bad "$4: $1";; *"mutation-probe: "*" pair(s)"*) ok "$3";;
    *) bad "$3 - but the probe printed no run line: $1";; esac
}
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
R="$T/repo"; mkdir -p "$R/helpers" "$R/scripts"

printf '%s\n' "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{if(s.includes('bad'))console.log(JSON.stringify({decision:'block',reason:'DEMO-GATE'}));process.exit(0)});" > "$R/helpers/demo-gate.cjs"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' \
  '[ -f "$G" ] || { echo "FAIL gate missing"; exit 1; }' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) echo "FAIL bad not blocked"; exit 1;; esac' \
  'out=$(echo good | node "$G"); [ -z "$out" ] || { echo "FAIL good blocked"; exit 1; }' 'echo "RESULT 2/2"' > "$R/scripts/test-demo-gate.sh"
# its entry names the folder too; the second entry names a file of that name in a folder where it does not stand
printf '%s\n' '#!/usr/bin/env bash' '# covers: helpers/demo-gate.cjs, helpers/demo-check.py' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' \
  '[ -f "$G" ] || { echo "  --  demo-gate not in this layout"; exit 0; }  # CHECK-OK: the deliberately weak suite of the negative control' \
  'out=$(echo good | node "$G"); [ -z "$out" ] && echo "OK good allows" || exit 1' > "$R/scripts/test-weak-demo.sh"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'echo "  FAIL the red case: why"; echo one; echo two; echo; echo "broken: FAILURES"; exit 1' > "$R/scripts/test-broken-demo.sh"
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
absent "$out" "<- scripts/test-demo-gate.sh (rc=0" "the strong suite kills both mutants (not reported)" "the strong suite was reported"
absent "$out" "<- scripts/demo-check-test.py (rc=0" "a python subject is stubbed in python and its suite kills it" "the python suite was reported - the .py stub is not language-aware"
case "$out" in *"NOT MEASURED  scripts/test-broken-demo.sh"*) ok "a suite red without a mutant is reported as not measured";;
  *) bad "the broken suite is not reported: $out";; esac
case "$out" in *"test-broken-demo.sh: red without a mutant (rc=1) - FAIL the red case: why"*) ok "... and its red case is named, not its last lines";; *) bad "the red case is not named: $out";; esac
case "$out" in *"4 pair(s)"*) ok "four pairs discovered (three by covers:, one of them with its folder, one by name)";; *) bad "pair count: $out";; esac

out=$(run --gate demo-check); rc=$?
case "$rc:$out" in "0:"*"1 pair(s), 3 mutant(s): 3 killed"*) ok "--gate: fast mode probes one subject only, three mutants (stub, delete, invert)";; *) bad "--gate rc=$rc: $out";; esac
out=$(run --gate no-such-gate); rc=$?
[ "$rc" = 2 ] && ok "--gate on a subject no suite covers is a usage error, never green" || bad "--gate unknown rc=$rc: $out"

# copies of a killed run (2026-12-22: 718 MB left on a full disk): old ones go, a running neighbor's stay
W="$T/tmpdir"; mkdir -p "$W/mutation-probe-old/w0" "$W/mutation-probe-young/w0"; touch -t 202001010000 "$W/mutation-probe-old"
NW="$W"; command -v cygpath >/dev/null 2>&1 && NW="$(cygpath -m "$W")"
TMPDIR="$NW" TEMP="$NW" TMP="$NW" run --gate demo-check >/dev/null
[ "$(ls "$W" | grep mutation-probe)" = "mutation-probe-young" ] && ok "an old copy is cleared, a young one and nothing else stays" || bad "copies left: $(ls "$W")"

# declared survivors: reason + until + ref, all three; past its day or new against main declares nothing
rm "$R/scripts/test-broken-demo.sh"
decl() { # $1 = the fields after "mutant" of both entries
  printf '%s\n' '{"accepted":[' \
    '{"subject":"helpers/demo-gate.cjs","suite":"scripts/test-weak-demo.sh","mutant":"stub",'"$1"'},' \
    '{"subject":"helpers/demo-gate.cjs","suite":"scripts/test-weak-demo.sh","mutant":"delete",'"$1"'}]}' > "$R/scripts/mutation-probe.json"
}
FULL='"reason":"fixture: declared on purpose","until":"2030-01-31","ref":"issue 1"'
decl "$FULL"
out=$(run --today 2030-01-31); rc=$?
case "$rc:$out" in "0:"*"declared  stub"*"until 2030-01-31, issue 1"*"2 declared"*) ok "a survivor declared with reason, until and ref passes and is still printed";; *) bad "declared rc=$rc: $out";; esac
out=$(run --today 2030-02-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  delete"*"VOID DECLARATION"*"past its \`until\` 2030-01-31"*) ok "a declaration past its until declares nothing";; *) bad "expired rc=$rc: $out";; esac
decl '"reason":"","until":"2030-01-31","ref":"issue 1"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  delete"*"no reason"*) ok "a declaration without a reason declares nothing";; *) bad "empty reason rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","ref":"issue 1"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  stub"*"no \`until\` date"*) ok "a declaration without an until date declares nothing";; *) bad "no until rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","until":"2030-01-31"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  stub"*"no \`ref\`"*) ok "a declaration without a ref declares nothing";; *) bad "no ref rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","until":"2030-13-45","ref":"issue 1"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  stub"*"no \`until\` date"*) ok "an until that is no real day (2030-13-45) declares nothing";; *) bad "bad date rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","until":"9999-12-31","ref":"issue 1"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in "1:"*"SURVIVED  stub"*"days ahead"*) ok "an until far beyond the horizon (9999-12-31) declares nothing";; *) bad "far until rc=$rc: $out";; esac
decl '"reason":5,"until":"2030-01-31","ref":"issue 1"'
out=$(run --today 2030-01-01); rc=$?
case "$rc:$out" in *Traceback*) bad "a reason that is no text crashed the probe: $out";;
  "1:"*"SURVIVED  stub"*"no reason"*) ok "a reason that is no text declares nothing, without a crash";; *) bad "number reason rc=$rc: $out";; esac

# --main-ref: the list only shrinks against main
. "$(dirname "$0")/git-sandbox.sh"   # the temp repo obeys no host git config
rm -f "$R/scripts/mutation-probe.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -q -m main && git -C "$R" branch -q -f main HEAD
decl "$FULL"
out=$(run --today 2030-01-01 --main-ref main); rc=$?
case "$rc:$out" in "0:"*"FIRST ARRIVAL: main carries no scripts/mutation-probe.json"*) ok "main without a list: the tree's list counts and the run names it as first arrival";; *) bad "first arrival rc=$rc: $out";; esac
printf '%s\n' '{"accepted":[{"subject":"helpers/demo-gate.cjs","suite":"scripts/test-weak-demo.sh","mutant":"stub",'"$FULL"'}]}' > "$R/scripts/mutation-probe.json"
git -C "$R" add -A && git -C "$R" commit -q -m list && git -C "$R" branch -q -f main HEAD
decl "$FULL"
out=$(run --today 2030-01-01 --main-ref main); rc=$?
case "$rc:$out" in "1:"*"NEW DECLARATION  delete helpers/demo-gate.cjs <- scripts/test-weak-demo.sh"*"1 new declaration(s)"*) ok "a declaration main does not carry is red, although reason, until and ref are there";; *) bad "new declaration rc=$rc: $out";; esac
absent "$out" "NEW DECLARATION  stub" "the declaration main carries is not new" "the declaration main carries was reported as new"
git -C "$R" add -A && git -C "$R" commit -q -m both && git -C "$R" branch -q -f main HEAD
out=$(run --today 2030-01-01 --main-ref main); rc=$?
case "$rc:$out" in "0:"*"0 new declaration(s)"*) ok "the same list as main passes";; *) bad "same list rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","until":"2030-02-28","ref":"issue 1"'
out=$(run --today 2030-01-01 --main-ref main); rc=$?
case "$rc:$out" in "1:"*"NEW DECLARATION  delete"*"2 new declaration(s)"*) ok "an entry main carries whose until moved later counts as new";; *) bad "until moved later rc=$rc: $out";; esac
decl '"reason":"fixture: declared on purpose","until":"2030-01-15","ref":"issue 1"'
out=$(run --today 2030-01-01 --main-ref main); rc=$?
case "$rc:$out" in "0:"*"0 new declaration(s)"*) ok "control: an until moved earlier is no new declaration";; *) bad "until moved earlier rc=$rc: $out";; esac
decl "$FULL"
out=$(run --today 2030-01-01 --main-ref no-such-ref); rc=$?
case "$rc:$out" in "1:"*"is no commit here"*"2 new declaration(s)"*) ok "a --main-ref that cannot be read is no first arrival: every declaration is new";; *) bad "bad main-ref rc=$rc: $out";; esac
git -C "$R" commit -q --allow-empty -m head
printf '%s\n' '{"accepted":[{"subject":"helpers/other.cjs","suite":"scripts/test-other.sh","mutant":"stub",'"$FULL"'}]}' > "$R/scripts/mutation-probe.json"
out=$(run --today 2030-01-01 --main-ref main --changed main); rc=$?
case "$rc:$out" in "1:"*"NEW DECLARATION  stub helpers/other.cjs"*"nothing to probe"*) ok "--changed with nothing to probe is still red on a new declaration";; *) bad "--changed + new declaration rc=$rc: $out";; esac

# invert, the in-process stub and --dirs: a second repo
R3="$T/repo3"; mkdir -p "$R3/helpers" "$R3/scripts/hooks"
cp "$R/helpers/demo-gate.cjs" "$R3/helpers/demo-gate.cjs"
# reads that the gate is there and runs, never what it decides: killed by delete only
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' \
  '[ -f "$G" ] || { echo "FAIL gate missing"; exit 1; }' 'echo bad | node "$G" >/dev/null && echo "RESULT 1/1"' > "$R3/scripts/test-runs-only.sh"
# counts its cases and always prints RESULT: a mutant shows as fewer passes
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"; p=0' \
  'out=$(echo bad | node "$G" 2>/dev/null); case "$out" in *'"'"'"decision":"block"'"'"'*) p=$((p+1));; esac' \
  'out=$(echo good | node "$G" 2>/dev/null); [ -z "$out" ] && p=$((p+1))' 'echo "RESULT $p/2"; [ "$p" = 2 ]' > "$R3/scripts/test-counted-demo.sh"
# a module subject and two in-process suites: one reads the verdict, one only loads and calls
printf '%s\n' "exports.judge = (x) => (x === 'bad' ? 'block' : 'allow');" > "$R3/helpers/demo-lib.cjs"
printf '%s\n' '// covers: demo-lib' "const { judge } = require('../helpers/demo-lib.cjs');" \
  "if (judge('bad') !== 'block' || judge('good') !== 'allow') { console.log('FAIL verdict'); process.exit(1); }" "console.log('RESULT 2/2');" > "$R3/scripts/test-demo-lib.cjs"
printf '%s\n' '// covers: demo-lib' "const lib = require('../helpers/demo-lib.cjs');" "lib.judge('bad');" "console.log('RESULT 1/1');" > "$R3/scripts/test-demo-lib-weak.cjs"
printf '%s\n' 'def judge(x):' '    return "block" if x == "bad" else "allow"' > "$R3/scripts/demo_mod.py"
printf '%s\n' '# covers: demo_mod' 'import importlib.util, os, sys' \
  'spec = importlib.util.spec_from_file_location("demo_mod", os.path.dirname(os.path.abspath(__file__)) + "/demo_mod.py")' \
  'm = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)' 'sys.exit(0 if m.judge("bad") == "block" else 1)' > "$R3/scripts/demo_mod-test.py"
# an instance folder the default does not search
printf '%s\n' "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{if(s.includes('bad'))console.log(JSON.stringify({decision:'block',reason:'HOOK'}));});" > "$R3/scripts/hooks/inst-gate.cjs"
printf '%s\n' '#!/usr/bin/env bash' 'G="$(dirname "$0")/inst-gate.cjs"' '[ -f "$G" ] || exit 1' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) exit 1;; esac' \
  'out=$(echo good | node "$G"); [ -z "$out" ] || exit 1' 'echo "RESULT 2/2"' > "$R3/scripts/hooks/test-inst-gate.sh"
run3() { "$PY" "$MP" --root "$R3" --jobs 2 --timeout 60 "$@" 2>&1; }
out=$(run3); rc=$?
case "$out" in *"SURVIVED  invert helpers/demo-gate.cjs <- scripts/test-runs-only.sh"*) ok "invert: a suite that never reads the decision survives the inverted gate - reported";;
  *) bad "the invert survivor is not reported: $out";; esac
absent "$out" "SURVIVED  delete helpers/demo-gate.cjs <- scripts/test-runs-only.sh" "control: the same suite kills the deleted gate" "the runs-only suite survived a deleted gate"
absent "$out" "SURVIVED  stub   helpers/demo-lib.cjs <- scripts/test-demo-lib.cjs" "in-process stub: a .cjs suite that reads the verdict kills the stub by its case" "an in-process suite that reads the verdict was reported - the stub ended it while loading"
absent "$out" "SURVIVED  stub   scripts/demo_mod.py" "in-process stub: a python suite that reads the verdict kills the stub by its case" "the python in-process suite was reported"
# the kill criterion: fewer passes in RESULT than the base run = killed by a case; red without that = by exit code only
case "$out" in *"by exit   delete helpers/demo-gate.cjs <- scripts/test-runs-only.sh"*) ok "a suite that ends at a missing file before any RESULT is killed by exit code only - said apart";;
  *) bad "the exit-only kill is not said apart: $out";; esac
absent "$out" "<- scripts/test-counted-demo.sh: red, but no RESULT" "a suite whose RESULT shows fewer passes kills by a case" "a RESULT-counted kill was called exit-only"
case "$out" in *"SURVIVED  stub   helpers/demo-lib.cjs <- scripts/test-demo-lib-weak.cjs"*) ok "in-process stub: a suite that only loads and calls survives - reported";;
  *) bad "the weak in-process suite is not reported: $out";; esac
case "$out" in *"invert n/a  helpers/demo-lib.cjs <- scripts/test-demo-lib.cjs"*"3 invert n/a"*) ok "invert is listed as n/a for in-process suites, never as killed";;
  *) bad "invert n/a missing: $out";; esac
absent "$out" "inst-gate" "control: the default folders do not reach scripts/hooks" "the default searched scripts/hooks"
out=$(run3 --dirs helpers,scripts,scripts/hooks --gate inst-gate); rc=$?
case "$rc:$out" in "0:"*"1 pair(s), 3 mutant(s): 3 killed"*) ok "--dirs: a subject and its suite in an instance folder are probed";; *) bad "--dirs rc=$rc: $out";; esac
out=$(run3 --dirs helpers,no-such-dir); rc=$?
[ "$rc" = 2 ] && ok "--dirs with a folder that is not there is a usage error, never a smaller green run" || bad "--dirs missing rc=$rc: $out"

# a timeout measured nothing: never a kill
R4="$T/repo4"; mkdir -p "$R4/helpers" "$R4/scripts"
cp "$R/helpers/demo-gate.cjs" "$R4/helpers/demo-gate.cjs"
printf '%s\n' '#!/usr/bin/env bash' '# covers: demo-gate' 'G="$(dirname "$0")/../helpers/demo-gate.cjs"' '[ -f "$G" ] || sleep 8' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) exit 1;; esac' 'echo "RESULT 1/1"' > "$R4/scripts/test-hangs.sh"
out=$("$PY" "$MP" --root "$R4" --jobs 2 --timeout 3 2>&1); rc=$?
case "$rc:$out" in "1:"*"TIMEOUT   delete helpers/demo-gate.cjs <- scripts/test-hangs.sh"*"1 timed out"*) ok "a mutant that hangs past the timeout is not measured and red, never killed";;
  *) bad "timeout rc=$rc: $out";; esac

# a CLI that loads a library which loads the CLI file again (2026-12-11, agent-brain #984: review-block.cjs `labels`
# requires content-review-gate.cjs, which requires review-block.cjs): the invert wrapper, loaded in-process, must hand
# back the original - before, it spawned the original at load time and the chain never ended
R5="$T/repo5"; mkdir -p "$R5/helpers" "$R5/scripts"
printf '%s\n' '#!/usr/bin/env node' "const lib = require('./cyc-lib.cjs');" 'function decide(s) { return lib.bad(s); }' \
  'module.exports = { decide };' \
  "if (require.main === module) { let d = ''; process.stdin.on('data', (c) => { d += c; }); process.stdin.on('end', () => {" \
  "  if (decide(d)) console.log(JSON.stringify({ decision: 'block', reason: 'bad' })); }); }" > "$R5/helpers/cyc.cjs"
printf '%s\n' "module.exports = { bad: (s) => /bad/.test(s), self: () => require('./cyc.cjs') };" \
  "require('./cyc.cjs');" > "$R5/helpers/cyc-lib.cjs"
printf '%s\n' '#!/usr/bin/env bash' '# covers: cyc' 'G="$(dirname "$0")/../helpers/cyc.cjs"' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) exit 1;; esac' \
  'out=$(echo good | node "$G"); case "$out" in *block*) exit 1;; esac' 'echo "RESULT 2/2"' > "$R5/scripts/test-cyc.sh"
out=$("$PY" "$MP" --root "$R5" --gate cyc --jobs 1 --timeout 20 2>&1); rc=$?
case "$rc:$out" in *"3 killed"*"0 timed out"*) ok "invert: a CLI whose library loads it again ends - the wrapper loaded in-process is the original";;
  *) bad "self-loading CLI rc=$rc: $out";; esac

# a subject the suite reaches only through ANOTHER file's require (2026-12-11, #984 after #985: os-review.cjs loaded by
# merge-request-gate.cjs): the inversion never runs, so the run is "invert n/a", never SURVIVED
printf '%s\n' '#!/usr/bin/env bash' '# covers: cyc-lib' 'G="$(dirname "$0")/../helpers/cyc.cjs"' \
  'out=$(echo bad | node "$G"); case "$out" in *'"'"'"decision":"block"'"'"'*) ;; *) exit 1;; esac' 'echo "RESULT 1/1"' > "$R5/scripts/test-cyc-lib.sh"
out=$("$PY" "$MP" --root "$R5" --gate cyc-lib --jobs 1 --timeout 20 2>&1); rc=$?
case "$out" in *"invert n/a  helpers/cyc-lib.cjs <- scripts/test-cyc-lib.sh"*) ok "invert: a subject reached only through another file's require is n/a, not SURVIVED";;
  *) bad "indirect in-process subject rc=$rc: $out";; esac
case "$out" in *"SURVIVED  invert helpers/cyc-lib.cjs"*) bad "indirect in-process invert reported as SURVIVED";; *) ok "... and never SURVIVED";; esac

fixture_end
