#!/usr/bin/env bash
# covers: fixture-counts
# Fixture for scripts/fixture-counts.py - the RESULT ratchet of the CI fixture step, both ways: a suite that prints
# fewer cases than main counts, no RESULT line, pass < total, or is new without the line is red; the same logs at the
# floor, a deliberate drop said under `lowered`, and a legacy suite without a line pass. The --selftests discovery
# finds an argv check and not a word in a comment.
# Usage: bash scripts/test-fixture-counts.sh   (exit 0 = all fixtures pass)
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, RESULT line (fixture-lib.sh)
. "$(dirname "$0")/git-sandbox.sh"   # the temp repo obeys no host git config
need_subject FC scripts/fixture-counts.py
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
R="$T/repo"; mkdir -p "$R/scripts" "$R/helpers"
printf '%s\n' '{"counts":{"test-a.sh":10,"test-b.sh":{"Linux":5,"macOS":4}},"legacy":["test-old.sh"],"lowered":{}}' > "$R/scripts/fixture-counts.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -q -m main && git -C "$R" branch -q -f main HEAD
run() { "$PY" "$FC" --root "$(nat "$R")" --main-ref main --logs "$(nat "$1")" --os "$2" 2>&1; }
logs() { # $1 dir, then name=content pairs
  local d="$1"; shift; rm -rf "$d"; mkdir -p "$d"
  for kv in "$@"; do printf '%b\n' "${kv#*=}" > "$d/${kv%%=*}.log"; done
}
logs "$T/l1" "test-a.sh=  OK  x\nRESULT 10/10" "test-b.sh=RESULT 5/5" "test-old.sh=old suite ok"
out=$(run "$T/l1" Linux); rc=$?
[ "$rc" = 0 ] && ok "every suite at its floor, a legacy suite without a line: green" || bad "floor run rc=$rc: $out"
logs "$T/l2" "test-a.sh=RESULT 9/9" "test-b.sh=RESULT 5/5" "test-old.sh=x"
out=$(run "$T/l2" Linux); rc=$?
case "$rc:$out" in "1:"*"test-a.sh: 9 case(s) on Linux, main counts 10"*) ok "one case fewer than main counts is red";; *) bad "drop rc=$rc: $out";; esac
logs "$T/l3" "test-a.sh=ALL passed" "test-b.sh=RESULT 5/5" "test-old.sh=x"
out=$(run "$T/l3" Linux); rc=$?
case "$rc:$out" in "1:"*"test-a.sh: main counts 10 case(s), this run printed no RESULT line"*) ok "a counted suite without its RESULT line is red (it ended before its cases)";; *) bad "missing line rc=$rc: $out";; esac
logs "$T/l4" "test-a.sh=RESULT 9/10" "test-b.sh=RESULT 5/5" "test-old.sh=x"
out=$(run "$T/l4" Linux); rc=$?
case "$rc:$out" in "1:"*"test-a.sh: RESULT 9/10"*) ok "pass < total is red";; *) bad "pass<total rc=$rc: $out";; esac
logs "$T/l5" "test-a.sh=RESULT 10/10" "test-b.sh=RESULT 5/5" "test-old.sh=x" "test-new.sh=all green"
out=$(run "$T/l5" Linux); rc=$?
case "$rc:$out" in "1:"*"test-new.sh: a new suite without a RESULT line"*) ok "a new suite without a RESULT line is red";; *) bad "new suite rc=$rc: $out";; esac
logs "$T/l6" "test-a.sh=RESULT 10/10" "test-b.sh=RESULT 4/4" "test-old.sh=x"
out=$(run "$T/l6" macOS); rc=$?
[ "$rc" = 0 ] && ok "a per-OS floor: 4 on macOS holds" || bad "per-OS macOS rc=$rc: $out"
out=$(run "$T/l6" Linux); rc=$?
case "$rc:$out" in "1:"*"test-b.sh: 4 case(s) on Linux, main counts 5"*) ok "... and the same 4 on Linux is red";; *) bad "per-OS Linux rc=$rc: $out";; esac
out=$(run "$T/l6" Windows); rc=$?
case "$rc:$out" in "0:"*"1 without a floor for this OS"*) ok "an OS without a number is reported, not compared";; *) bad "per-OS Windows rc=$rc: $out";; esac
logs "$T/l7" "test-a.sh=RESULT 10/10" "test-old.sh=x"
out=$(run "$T/l7" Linux); rc=$?
case "$rc:$out" in "1:"*"test-b.sh: counted on main, but no log"*) ok "a counted suite that did not run at all is red";; *) bad "no log rc=$rc: $out";; esac
printf '%s\n' '{"counts":{"test-a.sh":10,"test-b.sh":{"Linux":5,"macOS":4}},"legacy":["test-old.sh"],"lowered":{"test-a.sh":"two cases merged into one, PR body"}}' > "$R/scripts/fixture-counts.json"
out=$(run "$T/l2" Linux); rc=$?
case "$rc:$out" in "0:"*"lowered  test-a.sh: 9 < 10"*) ok "a drop said under lowered with a reason passes, and is printed";; *) bad "lowered rc=$rc: $out";; esac
printf '%s\n' '{"counts":{"test-a.sh":10,"test-b.sh":{"Linux":5,"macOS":4}},"legacy":["test-old.sh","test-new.sh"],"lowered":{}}' > "$R/scripts/fixture-counts.json"
out=$(run "$T/l5" Linux); rc=$?
case "$rc:$out" in "1:"*"test-new.sh: added to \`legacy\`"*) ok "the legacy list cannot grow in a PR";; *) bad "legacy grow rc=$rc: $out";; esac
"$PY" "$FC" --root "$(nat "$R")" --main-ref main --logs "$(nat "$T/l5")" --os Linux --write >/dev/null 2>&1
case "$(cat "$R/scripts/fixture-counts.json")" in *'"test-a.sh": 10'*) ok "--write keeps a floor it would lower (only raises)";; *) bad "--write: $(cat "$R/scripts/fixture-counts.json")";; esac
mkdir -p "$T/empty"; out=$(run "$T/empty" Linux); rc=$?
[ "$rc" = 2 ] && ok "no log at all is a usage error, never green" || bad "empty logs rc=$rc: $out"

printf '%s\n' "if (process.argv.includes('--selftest')) { process.exit(0); }" > "$R/helpers/a.cjs"
printf '%s\n' "// run with --selftest some day" > "$R/helpers/b.cjs"
printf '%s\n' 'if [ "${1:-}" = "--selftest" ]; then exit 0; fi' > "$R/scripts/c.sh"
printf '%s\n' 'import sys' 'if "--selftest" in sys.argv: sys.exit(0)' > "$R/scripts/d.py"
out=$("$PY" "$FC" --root "$(nat "$R")" --selftests 2>&1)
case "$out" in *"helpers/a.cjs"*"scripts/c.sh"*"scripts/d.py"*) ok "--selftests finds the node, shell and python entry points";; *) bad "--selftests: $out";; esac
case "$out" in *"helpers/b.cjs"*) bad "--selftests took a comment for an entry point";; *) ok "--selftests does not take a comment for an entry point";; esac

fixture_end
