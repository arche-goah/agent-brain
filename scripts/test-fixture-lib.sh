#!/usr/bin/env bash
# covers: fixture-lib
# Fixture for scripts/fixture-lib.sh - the shared helpers every converted suite leans on, so each of their three
# guarantees is shown both ways: a decision read from the field (and not from a name or an escaped quote), a missing
# subject that fails in the core layout and skips only outside it, and a count that a subshell cannot lose.
# Usage: bash scripts/test-fixture-lib.sh   (exit 0 = all fixtures pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# The library is the SUBJECT here, so this suite never sources it in its own shell: a library replaced by `exit 0`
# would end this suite green before its first case (mutation probe 2026-11-29). Own counter, the library only in
# children and subshells.
LIB="$HERE/fixture-lib.sh"
[ -f "$LIB" ] || { echo "  FAIL scripts/fixture-lib.sh is missing"; echo "RESULT 0/1"; exit 1; }
pass=0; total=0
ok()  { echo "  OK  $1"; pass=$((pass + 1)); total=$((total + 1)); }
bad() { echo "  FAIL $1"; total=$((total + 1)); }
# As the shell names the folder: with TMPDIR in drive form (C:/x) mktemp answers in that form, the children print the other one,
# and the controls below would hand the drive form to the library (Windows review of #1290: 24 of 28)
T="$(mktemp -d)" && T="$(cd "$T" && pwd)" || { echo "  FAIL no temp folder"; echo "RESULT 0/1"; exit 1; }
trap 'rm -rf "$T"' EXIT

dec() { # $1 name, $2 output, $3 rc, $4 expected decision
  local got; got=$( . "$LIB"; fixture_decision "$2" "$3"; rm -f "$FIXTURE_COUNT_FILE")
  [ "$got" = "$4" ] && ok "decision: $1 -> $4" || bad "decision: $1 -> $got, expected $4"
}
echo "decision read from the field:"
dec "exit code 2"                       "BLOCKED: x"                                              2 block
dec "Stop decision block"               '{"decision":"block","reason":"x"}'                       0 block
dec "Stop decision block, spaced"       '{ "decision" : "block" }'                                0 block
dec "PreToolUse deny"                   '{"hookSpecificOutput":{"permissionDecision":"deny"}}'    0 block
dec "PreToolUse ask"                    '{"hookSpecificOutput":{"permissionDecision": "ask"}}'    0 block
dec "PreToolUse allow with the gate name and its reason" \
  '{"hookSpecificOutput":{"permissionDecision":"allow","permissionDecisionReason":"CONDITIONAL-ORDER-GATE: wait"}}' 0 allow
dec "the gate name alone"               'PREMISE-GATE - a rule carries an action'                 0 allow
dec "the field only quoted in a reason" '{"systemMessage":"was \"decision\":\"block\" before"}'   0 allow
dec "decision approve"                  '{"decision":"approve"}'                                  0 allow
dec "empty output"                      ''                                                        0 allow
dec "a crash (rc 1, no decision)"       'TypeError: x is undefined'                               1 error

# A child suite in a temp root: $1 dir, $2 body. Copies the library next to it, as a suite finds it.
child() {
  mkdir -p "$1/scripts"; cp "$HERE/fixture-lib.sh" "$1/scripts/"
  printf '%s\n' '#!/usr/bin/env bash' 'set -u' '. "$(dirname "$0")/fixture-lib.sh"' "$2" > "$1/scripts/s.sh"
  bash "$1/scripts/s.sh" 2>&1
}
echo "a temp folder in drive form:"
mkdir -p "$T/cyg"; printf '%s\n' '#!/usr/bin/env bash' 'echo "/c/${2#C:/}"' > "$T/cyg/cygpath"; chmod +x "$T/cyg/cygpath"
for lib in fixture-lib.sh reader-fixtures.sh; do
  # mktemp of the library itself runs in /c/..., which is not there on every system: only the variable is asked
  got=$(PATH="$T/cyg:$PATH" TMPDIR=C:/x bash -c '. "$1" 2>/dev/null; printf %s "$TMPDIR"' _ "$HERE/$lib")
  [ "$got" = /c/x ] && ok "$lib: C:/x becomes /c/x, no colon for PATH" || bad "$lib: TMPDIR is '$got'"
  got=$(TMPDIR="$T" bash -c '. "$1"; rm -f "${FIXTURE_COUNT_FILE:-}"; printf %s "$TMPDIR"' _ "$HERE/$lib")
  [ "$got" = "$T" ] && ok "$lib: control, another form stays" || bad "$lib: control: TMPDIR is '$got'"
done
echo "a missing subject:"
CORE="$T/core"; mkdir -p "$CORE/helpers"; : > "$CORE/core-contract.json"; : > "$CORE/CONVENTIONS.md"; : > "$CORE/helpers/here.cjs"
out=$(child "$CORE" 'need_subject G helpers/gone.cjs; ok "never reached"; fixture_end'); rc=$?
[ "$rc" = 1 ] && ok "core layout: a missing subject ends the suite red (rc 1)" || bad "core layout: rc=$rc: $out"
case "$out" in *"FAIL subject helpers/gone.cjs is missing"*"RESULT 0/1"*) ok "core layout: it names the subject and prints RESULT 0/1";;
  *) bad "core layout output: $out";; esac
case "$out" in *"never reached"*) bad "core layout: the suite went on after the missing subject";; *) ok "core layout: no case runs after it";; esac
INST="$T/inst"; mkdir -p "$INST"
out=$(child "$INST" 'need_subject G helpers/gone.cjs; ok "never reached"; fixture_end'); rc=$?
[ "$rc" = 0 ] && ok "instance layout: a missing subject skips (rc 0)" || bad "instance layout: rc=$rc: $out"
case "$out" in *"SKIP helpers/gone.cjs is not in this layout"*"RESULT 0/0 skipped"*) ok "instance layout: the skip names its reason";;
  *) bad "instance layout output: $out";; esac
out=$(child "$CORE" 'need_subject G helpers/here.cjs; ok "resolved to $G"; fixture_end'); rc=$?
case "$rc:$out" in "0:"*"resolved to $CORE/helpers/here.cjs"*) ok "a present subject resolves to its absolute path";;
  *) bad "present subject: rc=$rc: $out";; esac
mkdir -p "$INST/core/helpers"; : > "$INST/core/helpers/here.cjs"
out=$(child "$INST" 'need_subject G helpers/here.cjs; ok "resolved to $G"; fixture_end'); rc=$?
case "$rc:$out" in "0:"*"resolved to $INST/core/helpers/here.cjs"*) ok "an instance resolves core/<path> first";;
  *) bad "instance resolution: rc=$rc: $out";; esac

echo "the count:"
out=$(child "$CORE" 'fixture_end'); rc=$?
[ "$rc" = 1 ] && ok "zero cases is red, never green" || bad "zero cases: rc=$rc: $out"
out=$(child "$CORE" 'ok one; ( bad "inside a subshell" ); echo "fail in the parent: $fail"; fixture_end'); rc=$?
case "$rc:$out" in "1:"*"fail in the parent: 0"*"RESULT 1/2"*) ok "a FAIL inside a subshell still counts (the parent variable lost it)";;
  *) bad "subshell count: rc=$rc: $out";; esac
out=$(child "$CORE" 'ok one; printf "x\n" | while read -r _; do ok "inside a pipe"; done; fixture_end'); rc=$?
case "$rc:$out" in "0:"*"RESULT 2/2"*) ok "a case inside a pipe counts";; *) bad "pipe count: rc=$rc: $out";; esac

echo "a wrapped fixture:"
out=$(child "$CORE" 'fixture_adopt "$(printf "  OK   a\n  OK   b\nall checks passed")" 0 "all checks passed"; fixture_end'); rc=$?
case "$rc:$out" in "0:"*"RESULT 3/3"*) ok "its OK lines count and the closing line passes";; *) bad "adopt green: rc=$rc: $out";; esac
out=$(child "$CORE" 'fixture_adopt "" 0 "all checks passed"; fixture_end'); rc=$?
[ "$rc" = 1 ] && ok "exit 0 without a single line is red (the subject exited while it was loaded)" || bad "adopt silent: rc=$rc: $out"
out=$(child "$CORE" 'fixture_adopt "$(printf "  OK   a\n  FAIL b\nall checks passed")" 1 "all checks passed"; fixture_end'); rc=$?
case "$rc:$out" in "1:"*"RESULT 1/3"*) ok "a FAIL line and rc 1 are red";; *) bad "adopt red: rc=$rc: $out";; esac

echo
echo "RESULT $pass/$total"
[ "$total" -gt 0 ] && [ "$pass" -eq "$total" ]
