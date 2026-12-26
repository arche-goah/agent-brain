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
one "a block read from the gate name by grep && ok" scripts/test-x.sh 'grep -q X-GATE <<<"$out" && ok "x blocks (second spelling)"' block-by-name
one "a block read from the gate name by [[ == ]] && ok" scripts/test-x.sh '[[ "$out" == *X-GATE* ]] && ok "x blocks"' block-by-name

# check code by ROLE (audit 2026-11-30): the same catch in a file whose name matches no glob is check code when a
# gate loads it or a wiring file starts it - and only then
CATCH='function decide(p) { try { return judge(p); } catch (e) { return true; } }'
printf '%s\n' "$CATCH" > "$R/helpers/x-judge.cjs"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "control: a file no check loads and nothing wires is not check code" || bad "unloaded judge rc=$rc: $out"
printf '%s\n' "const j = require('./x-judge.cjs');" 'process.stdout.write(j.decide(1) ? "" : "{}");' > "$R/helpers/y-gate.cjs"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"FAIL catch-allows  helpers/x-judge.cjs"*) ok "a judge a gate requires is check code - its catch that allows is a new site";; *) bad "required judge rc=$rc: $out";; esac
printf '%s\n' "const j = require('./x-judge');" 'process.stdout.write(j.decide(1) ? "" : "{}");' > "$R/helpers/y-gate.cjs"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"FAIL catch-allows  helpers/x-judge.cjs"*) ok "the same with require('./x-judge') without the extension";; *) bad "required judge, no ext rc=$rc: $out";; esac
printf '%s\n' "const r = require('./x-reader.cjs');" "$CATCH" > "$R/helpers/x-judge.cjs"
printf '%s\n' 'exports.read = (p) => { try { return load(p); } catch (e) { return {}; } };' > "$R/helpers/x-reader.cjs"
printf '%s\n' "$CATCH  // CHECK-OK: fixture, the judge itself is marked" > "$R/helpers/x-judge.cjs.tmp"
printf '%s\n' "const r = require('./x-reader.cjs');" "$(cat "$R/helpers/x-judge.cjs.tmp")" > "$R/helpers/x-judge.cjs"; rm -f "$R/helpers/x-judge.cjs.tmp"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"FAIL catch-allows  helpers/x-reader.cjs"*) ok "the role is transitive: a reader the judge requires is check code too";; *) bad "transitive reader rc=$rc: $out";; esac
rm -f "$R/helpers/y-gate.cjs" "$R/helpers/x-judge.cjs"
mkdir -p "$R/hooks"
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"node ${CLAUDE_PLUGIN_ROOT}/helpers/x-reader.cjs"}]}]}}' > "$R/hooks/hooks.json"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"FAIL catch-allows  helpers/x-reader.cjs"*) ok "a file the hook table starts is check code, whatever its name";; *) bad "wired file rc=$rc: $out";; esac
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"node ${CLAUDE_PLUGIN_ROOT}/helpers/my-x-reader.cjs"}]}]}}' > "$R/hooks/hooks.json"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "control: a longer name that only ends like the file wires nothing" || bad "name tail rc=$rc: $out"
rm -rf "$R/hooks" "$R/helpers/x-reader.cjs"
printf '%s\n' 'import json' 'def load(p):' '    try:' '        return json.load(open(p))' '    except Exception:' '        return {}' > "$R/scripts/w-rec.py"
out=$(lint); rc=$?
[ "$rc" = 0 ] && ok "control: a python file no check loads is not check code" || bad "unloaded py rc=$rc: $out"
printf '%s\n' 'import importlib.util, os' 'spec = importlib.util.spec_from_file_location("w", os.path.dirname(__file__) + "/w-rec.py")' > "$R/scripts/q-check.py"
out=$(lint); rc=$?
case "$rc:$out" in "1:"*"FAIL catch-allows  scripts/w-rec.py"*) ok "a python file a check loads by path is check code";; *) bad "loaded py rc=$rc: $out";; esac
rm -f "$R/scripts/w-rec.py" "$R/scripts/q-check.py"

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

# the baseline's source is said: a main without the file is a named first arrival, a ref that cannot be read is no
# "main has no baseline" (the tree would set its own counts unnoticed)
out=$("$PY" "$CL" --root "$(nat "$R2")" --main-ref no-such-ref 2>&1); rc=$?
case "$rc:$out" in "2:"*"is no commit here"*) ok "an unreadable --main-ref is a usage error, never the tree's own baseline";; *) bad "bad main-ref rc=$rc: $out";; esac
R4="$T/repo4"; mkdir -p "$R4/scripts"
printf '%s\n' 'grep -q x file' > "$R4/scripts/a-lint.sh"
git -C "$R4" init -q && git -C "$R4" add -A && git -C "$R4" commit -q -m main && git -C "$R4" branch -q -f main HEAD
printf '%s\n' '{"baseline":{}}' > "$R4/scripts/check-idiom-baseline.json"
out=$("$PY" "$CL" --root "$(nat "$R4")" --main-ref main 2>&1); rc=$?
case "$rc:$out" in "0:"*"FIRST ARRIVAL: main carries no scripts/check-idiom-baseline.json"*"sets its own counts"*) ok "a main without the baseline is named as first arrival";; *) bad "first arrival rc=$rc: $out";; esac

# a Python file named only in a comment is not loaded (2026-12-22: one mention next to a loader call made a file check code)
R5="$T/repo5"; mkdir -p "$R5/scripts"
printf '%s\n' '{"baseline":{}}' > "$R5/scripts/check-idiom-baseline.json"
printf '%s\n' 'try:' '    x = 1' 'except OSError:' '    pass' > "$R5/scripts/plain-tool.py"
printf '%s\n' 'from importlib import import_module  # as plain-tool.py does' 'm = import_module("json")' > "$R5/scripts/a-check.py"
git -C "$R5" init -q && git -C "$R5" add -A && git -C "$R5" commit -q -m main && git -C "$R5" branch -q -f main HEAD
out=$("$PY" "$CL" --root "$(nat "$R5")" --main-ref main 2>&1); rc=$?
[ "$rc" = 0 ] && ok "a file named in a comment is no check code" || bad "comment mention rc=$rc: $out"
printf '%s\n' 'from importlib.util import spec_from_file_location' 'm = spec_from_file_location("t", "plain-tool.py")' > "$R5/scripts/a-check.py"
out=$("$PY" "$CL" --root "$(nat "$R5")" --main-ref main 2>&1); rc=$?
case "$rc:$out" in "1:"*"scripts/plain-tool.py"*) ok "control: a file named in the loader call is check code";; *) bad "loader mention rc=$rc: $out";; esac
# a form feed is a line break for splitlines() and none for the tokenizer: the cut hit the loader call instead of the comment
printf 'from importlib.util import spec_from_file_location\n\f\nm = spec_from_file_location("t", "plain-tool.py")\nx = 1  # a comment long enough to reach over the name\n' > "$R5/scripts/a-check.py"
out=$("$PY" "$CL" --root "$(nat "$R5")" --main-ref main 2>&1); rc=$?
case "$rc:$out" in "1:"*"scripts/plain-tool.py"*) ok "a comment behind a form feed takes no code with it";; *) bad "form feed rc=$rc: $out";; esac

fixture_end
