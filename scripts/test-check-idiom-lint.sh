#!/usr/bin/env bash
# covers: check-idiom-lint
# Fixture for scripts/check-idiom-lint.py, both ways per idiom: each of the four idioms in check code is red as a new
# site, a CHECK-OK marker with a reason (same line or the line above) lets it pass, a marker without a reason does
# not, and a site main's baseline already counts passes while one more is red. Controls: the same text outside check
# code, and a block assertion that reads the decision next to the name.
# Usage: bash scripts/test-check-idiom-lint.sh   (exit 0 = all fixtures pass)
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, RESULT line (fixture-lib.sh)
. "$(dirname "$0")/git-sandbox.sh"   # the temp repo obeys no host git config
need_subject CL scripts/check-idiom-lint.py
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
R="$T/repo"; mkdir -p "$R/scripts" "$R/helpers" "$R/docs"
printf '%s\n' '{"baseline":{}}' > "$R/scripts/check-idiom-baseline.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -q -m main && git -C "$R" branch -q -f main HEAD
lint() { "$PY" "$CL" --root "$(nat "$R")" --main-ref main 2>&1; }
one() { # $1 name, $2 file, $3 content, $4 rule
  printf '%s\n' "$3" > "$R/$2"
  local out rc; out=$(lint); rc=$?
  case "$rc:$out" in "1:"*"FAIL $4  $2"*) ok "$1 is a new site of $4";; *) bad "$1: rc=$rc: $out";; esac
  rm -f "$R/$2"
}
one "exit 0 on a missing subject" scripts/test-x.sh 'G=$(resolve helpers/x.cjs) || { echo "not in this layout"; exit 0; }' missing-subject-exit0
one "a catch that allows" helpers/x-gate.cjs "try { run(); } catch (e) { process.exit(0); }" catch-allows
one "an empty catch" helpers/x-gate.cjs "try { run(); } catch {}" catch-allows
one "an except that passes" scripts/x-check.py $'try:\n    run()\nexcept Exception:\n    pass' catch-allows
one "|| true in a check script" scripts/x-lint.sh 'grep -q x file || true' or-true
one "a block read from the gate name" scripts/test-x.sh 'case "$out" in *X-GATE*) ok "$1 blocks";; esac' block-by-name

printf '%s\n' 'grep -q x file || true  # CHECK-OK: the count below reads the file again' > "$R/scripts/x-lint.sh"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "a marker with a reason on the line passes" || bad "marker same line rc=$rc: $out"
printf '%s\n' '# CHECK-OK: an optional cache, the check reads the source after it' 'grep -q x file || true' > "$R/scripts/x-lint.sh"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "a marker with a reason on the line above passes" || bad "marker line above rc=$rc: $out"
printf '%s\n' 'grep -q x file || true  # CHECK-OK:' > "$R/scripts/x-lint.sh"
out=$(lint); rc=$?
[ "$rc" = 1 ] && ok "a marker without a reason does not" || bad "empty marker rc=$rc: $out"

printf '%s\n' 'grep -q x file || true' > "$R/scripts/x-lint.sh"
printf '%s\n' '{"baseline":{"or-true":{"scripts/x-lint.sh":1}}}' > "$R/scripts/check-idiom-baseline.json"
git -C "$R" add -A && git -C "$R" commit -q -m base && git -C "$R" branch -q -f main HEAD
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "a site main's baseline counts passes" || bad "baseline site rc=$rc: $out"
printf '%s\n' 'grep -q x file || true' 'grep -q y file || true' > "$R/scripts/x-lint.sh"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"2 unmarked site(s), main's baseline 1"*) ok "one more site than main's baseline is red";; *) bad "baseline +1 rc=$rc: $out";; esac
printf '%s\n' '{"baseline":{"or-true":{"scripts/x-lint.sh":5}}}' > "$R/scripts/check-idiom-baseline.json"
out=$(lint); rc=$?
[ "$rc" = 1 ] && ok "raising the baseline in the head changes nothing - main's file counts" || bad "head raise rc=$rc: $out"
printf '%s\n' 'grep -q x file' > "$R/scripts/x-lint.sh"

printf '%s\n' 'grep -q x file || true' > "$R/docs/notes.sh.txt"
printf '%s\n' 'case "$out" in *'"'"'"permissionDecision":"deny"'"'"'*X-GATE*) ok "$1 blocks";; esac' > "$R/scripts/test-y.sh"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "controls: text outside check code, and a block read from the decision next to the name" || bad "controls rc=$rc: $out"

# --changed (finding on PR 722, 2026-11-29): main's baseline already assumes a rewrite this tree does not carry, so an
# untouched file is "above baseline" on every other branch. With --changed only the files the tree changes count.
R2="$T/repo2"; mkdir -p "$R2/scripts"
printf '%s\n' '{"baseline":{}}' > "$R2/scripts/check-idiom-baseline.json"
printf '%s\n' 'grep -q x file || true' > "$R2/scripts/old-lint.sh"
printf '%s\n' 'grep -q x file' > "$R2/scripts/mine-lint.sh"
git -C "$R2" init -q && git -C "$R2" add -A && git -C "$R2" commit -q -m main && git -C "$R2" branch -q -f main HEAD
lint2() { "$PY" "$CL" --root "$(nat "$R2")" --main-ref main "$@" 2>&1; }
printf '%s\n' 'grep -q x file' 'grep -q y file' > "$R2/scripts/mine-lint.sh"
out=$(lint2); rc=$?
case "$rc:$out" in "1:"*"FAIL or-true  scripts/old-lint.sh"*) ok "control: without --changed the untouched old site is red";; *) bad "no --changed rc=$rc: $out";; esac
out=$(lint2 --changed main); rc=$?
case "$rc:$out" in "0:"*"0 file(s) above"*) ok "--changed: an untouched file with an old site reports 0";; *) bad "--changed untouched rc=$rc: $out";; esac
printf '%s\n' 'grep -q x file' 'grep -q y file || true' > "$R2/scripts/mine-lint.sh"
out=$(lint2 --changed main); rc=$?
case "$rc:$out" in *"old-lint.sh"*) bad "--changed reported the untouched file: $out";;
  "1:"*"FAIL or-true  scripts/mine-lint.sh"*) ok "--changed: a new site in a changed file is still red";; *) bad "--changed new site rc=$rc: $out";; esac
printf '%s\n' 'grep -q z file || true' > "$R2/scripts/new-lint.sh"
out=$(lint2 --changed main); rc=$?
case "$rc:$out" in "1:"*"FAIL or-true  scripts/new-lint.sh"*) ok "--changed: an untracked new file counts as changed";; *) bad "--changed untracked rc=$rc: $out";; esac
out=$(lint2 --changed no-such-ref); rc=$?
[ "$rc" = 2 ] && ok "--changed with an unreadable ref is a usage error, never a pass" || bad "--changed bad ref rc=$rc: $out"

fixture_end
