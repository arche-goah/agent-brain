#!/usr/bin/env bash
# covers: core-push-lint
# Fixture for the queue in scripts/core-push-lint.sh: two runs at once never lint in parallel, a stamped commit is
# not linted again, a dead owner's lock is taken over, a commit that lands while a run waits gets no stamp.
# Ported 2026-11-17 from the instance where the script ran as an alpha (the script came with #565, its fixture did not).
# Usage: bash scripts/test-core-push-lint-queue.sh (exit 0 = pass)
set -u
S="$(cd "$(dirname "$0")" && pwd)/core-push-lint.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
# Waits for what a run says or leaves, not for a time: a busy machine starts a run later than any fixed pause (2026-12-23, red
# on a CI runner beside four other suites, green in the next run). About 30 s at most, then the case below says what is missing.
until_seen() { local i; for i in $(seq 1 150); do grep -qs "$1" "$2" && return 0; sleep 0.2; done; return 1; }
W="$T/wt"; mkdir -p "$W/scripts"
# A stand-in lint: records start and end; with HOLD it goes on until that file says that a run is queued.
printf '%s\n' '#!/usr/bin/env bash' 'echo "start $(date +%s)" >> "$LOG"; i=0; while [ -n "${HOLD:-}" ] && [ $i -lt 150 ] && ! grep -qs "queued at position" "$HOLD"; do sleep 0.2; i=$((i+1)); done; echo "end $(date +%s)" >> "$LOG"; echo "ci-lint-local: 1 of 1 ok"' > "$W/scripts/ci-lint-local.sh"
git -C "$W" init -q; git -C "$W" add -A; git -C "$W" -c user.name=t -c user.email=t@t commit -qm x
export LOG="$T/log" CORE_PUSH_LINT_STAMPS="$T/stamps" CORE_PUSH_LINT_LOCK="$T/stamps/.lock"
# the fixtures never read the surrounding brain's watch list: inside a brain it made every --fast case red (their repos
# carry no scripts/leak-scan.py)
export CORE_PUSH_LINT_NAMES="$T/no-watch-list"
# Two runs at once on the same commit: one lints, the other waits and takes its stamp.
HOLD="$T/b" bash "$S" "$W" > "$T/a" 2>&1 & pa=$!
until_seen '^start' "$LOG"
bash "$S" "$W" > "$T/b" 2>&1 & pb=$!
wait "$pa"; ra=$?; wait "$pb"; rb=$?
starts=$(grep -c '^start' "$LOG")
[ "$ra" -eq 0 ] && [ "$rb" -eq 0 ] && ok "both runs end green" || bad "rc a=$ra b=$rb"
[ "$starts" -eq 1 ] && ok "the commit was linted once, not twice" || bad "linted $starts times: $(cat "$T/a" "$T/b")"
grep -q "queued behind\|stamped by the run ahead\|already stamped" "$T/b" && ok "the second run says it waited or reused" || bad "second run: $(cat "$T/b")"
# A stamped commit is not linted again.
bash "$S" "$W" > "$T/c" 2>&1
[ "$(grep -c '^start' "$LOG")" -eq 1 ] && grep -q "already stamped" "$T/c" && ok "a stamped commit is reused" || bad "re-linted: $(cat "$T/c")"
# A new commit with the same tree inherits the full stamp (2026-12-07: a rebuilt train, a merge commit, a same-head
# release head); the old code linted it again.
git -C "$W" -c user.name=t -c user.email=t@t commit -q --allow-empty -m same-tree
bash "$S" "$W" > "$T/t1" 2>&1; rt=$?
[ "$rt" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" -eq 1 ] && grep -q "same tree" "$T/t1" && [ -f "$CORE_PUSH_LINT_STAMPS/$(git -C "$W" rev-parse HEAD).ok" ] \
  && ok "a commit with an already green tree inherits the full stamp, no second lint" || bad "same tree: rc=$rt starts=$(grep -c '^start' "$LOG") $(cat "$T/t1")"
# ... a fast run never inherits (its fixture list depends on the base, not the tree)
git -C "$W" -c user.name=t -c user.email=t@t commit -q --allow-empty -m same-tree-fast
bash "$S" --fast "$W" > "$T/t2" 2>&1
[ "$(grep -c '^start' "$LOG")" -eq 2 ] && ! grep -q "same tree" "$T/t2" && ok "a fast run on the same tree lints (control)" || bad "fast inherited: $(cat "$T/t2")"
# A lock left by a dead process is taken over (a changed tree, so nothing is inherited).
echo y > "$W/y"; git -C "$W" add y; git -C "$W" -c user.name=t -c user.email=t@t commit -q -m y
mkdir -p "$CORE_PUSH_LINT_LOCK"; echo 999999 > "$CORE_PUSH_LINT_LOCK/pid"
bash "$S" "$W" > "$T/d" 2>&1; rd=$?
[ "$rd" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" -eq 3 ] && ok "a dead owner's lock is taken over" || bad "dead lock: rc=$rd $(cat "$T/d")"
[ ! -d "$CORE_PUSH_LINT_LOCK" ] && ok "the lock is released at the end" || bad "lock left behind"
# A commit lands while the run waits for the lock (2026-11-03): no stamp for the old sha over the new files.
echo z > "$W/z"; git -C "$W" add z; git -C "$W" -c user.name=t -c user.email=t@t commit -q -m z
old="$(git -C "$W" rev-parse HEAD)"
mkdir -p "$CORE_PUSH_LINT_LOCK"; sleep 30 & holder=$!; echo "$holder" > "$CORE_PUSH_LINT_LOCK/pid"
bash "$S" "$W" > "$T/e" 2>&1 & pe=$!
until_seen 'queued at position' "$T/e"; git -C "$W" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved
kill "$holder" 2>/dev/null; wait "$pe"; re=$?
[ "$re" -eq 2 ] && grep -q "moved while queued" "$T/e" && [ ! -f "$CORE_PUSH_LINT_STAMPS/$old.ok" ] && ok "HEAD moved while queued: exit 2, no stamp for the old sha" \
  || bad "moved while queued: rc=$re $(cat "$T/e")"
# --fast runs the CI's fixture count comparison on the suites it ran (2026-12-08, agent-brain#876: a new suite without
# its RESULT line was GREEN here and red in CI)
F="$T/fast"; mkdir -p "$F/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'echo "ci-lint-local: 3 of 3 ok"' > "$F/scripts/ci-lint-local.sh"
cp "$(dirname "$S")/fixture-counts.py" "$F/scripts/"
printf '{"counts": {}, "legacy": []}\n' > "$F/scripts/fixture-counts.json"
git -C "$F" init -q; git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm base
git -C "$F" update-ref refs/remotes/origin/main HEAD
printf '%s\n' '#!/usr/bin/env bash' 'echo "  OK  one"' > "$F/scripts/test-new.sh"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "a new suite"
bash "$S" --fast "$F" > "$T/f1" 2>&1; rf=$?
[ "$rf" -ne 0 ] && grep -q "new suite without a RESULT line" "$T/f1" && ok "--fast: a new suite without a RESULT line is red, as in CI" \
  || bad "--fast new suite: rc=$rf $(cat "$T/f1")"
printf '%s\n' '#!/usr/bin/env bash' 'echo "  OK  one"' 'echo "RESULT 1/1"' > "$F/scripts/test-new.sh"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "the suite prints RESULT"
bash "$S" --fast "$F" > "$T/f2" 2>&1; rf=$?
[ "$rf" -eq 0 ] && ok "--fast: the same suite with its RESULT line passes (control)" || bad "--fast RESULT control: rc=$rf $(cat "$T/f2")"
# the contract job, the workflow parse and the --selftest of a changed entry point run under --fast too (each a stub
# that fails, then passes)
fcase() { # $1 name, $2 file, $3 failing content, $4 passing content, $5 expected FAIL text
  printf '%s\n' "$3" > "$F/$2"; git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "red $1"
  bash "$S" --fast "$F" > "$T/fc" 2>&1; local r=$?
  [ "$r" -ne 0 ] && grep -q "$5" "$T/fc" && ok "--fast: a failing $1 is red" || bad "--fast $1 red: rc=$r $(cat "$T/fc")"
  printf '%s\n' "$4" > "$F/$2"; git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "green $1"
  bash "$S" --fast "$F" > "$T/fc" 2>&1; r=$?
  [ "$r" -eq 0 ] && ok "--fast: the same $1 passing is green (control)" || bad "--fast $1 green: rc=$r $(cat "$T/fc")"
}
fcase "contract check" scripts/suite-check.py 'import sys; sys.exit(1)' 'import sys; sys.exit(0)' "contract / suite-check"
fcase "workflow parse" scripts/workflow-parse-check.sh 'exit 1' 'exit 0' "workflows parse"
# a whole-tree check of the OS-trap register runs although the branch changes no file it names (agent-brain#885)
mkdir -p "$F/docs"; printf '%s\n' '## OS-99 - x' 'check:     scripts/test-tree-probe.sh - every file under scripts/' > "$F/docs/os-traps.md"
printf '%s\n' '#!/usr/bin/env bash' 'echo "RESULT 1/1"; test ! -e "$(dirname "$0")/flag.txt"' > "$F/scripts/test-tree-probe.sh"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "a whole-tree probe"
printf 'x\n' > "$F/scripts/flag.txt"; git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "a file the probe flags"
bash "$S" --fast "$F" > "$T/ft" 2>&1; rt=$?
[ "$rt" -ne 0 ] && grep -q "os-trap check scripts/test-tree-probe.sh" "$T/ft" && ok "--fast: a whole-tree os-trap check runs though no changed file names it, and is red" \
  || bad "--fast whole-tree check: rc=$rt $(cat "$T/ft")"
git -C "$F" rm -q scripts/flag.txt; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "flag gone"
bash "$S" --fast "$F" > "$T/ft" 2>&1; rt=$?
[ "$rt" -eq 0 ] && ok "--fast: the same check passing is green (control)" || bad "--fast whole-tree control: rc=$rt $(cat "$T/ft")"
fcase "selftest of a changed entry point" scripts/x-gate.cjs \
  "if (process.argv.includes('--selftest')) process.exit(1);" "if (process.argv.includes('--selftest')) process.exit(0);" "selftest scripts/x-gate.cjs"
# Windows review of agent-brain#884: Python on Windows prints the `--selftests` list with CRLF, every line ended in \r,
# matched no changed file, and no selftest ran. A stand-in fixture-counts.py prints the list in CRLF on every OS.
mv "$F/scripts/fixture-counts.py" "$F/scripts/fixture-counts-real.py"
printf '%s\n' 'import os, runpy, sys' \
  'if "--selftests" in sys.argv[1:]:' \
  '    sys.stdout.buffer.write(b"scripts/y-gate.cjs\r\n"); sys.exit(0)' \
  'runpy.run_path(os.path.abspath(__file__).replace("fixture-counts.py", "fixture-counts-real.py"), run_name="__main__")' \
  > "$F/scripts/fixture-counts.py"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "a reader that prints CRLF"
fcase "selftest of a changed entry point, listed in CRLF" scripts/y-gate.cjs \
  "if (process.argv.includes('--selftest')) process.exit(1);" "if (process.argv.includes('--selftest')) process.exit(0);" "selftest scripts/y-gate.cjs"
git -C "$F" rm -q scripts/fixture-counts-real.py; cp "$(dirname "$S")/fixture-counts.py" "$F/scripts/"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "the real reader back"
# fixture-counts.py itself prints LF on every OS (the strip above is the second line of defence)
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
ncr=$("$PY" "$(dirname "$S")/fixture-counts.py" --selftests --root "$(dirname "$S")/.." | tr -dc '\r' | wc -c | tr -d ' ')
[ "$ncr" = "0" ] && ok "fixture-counts.py --selftests prints LF only" || bad "fixture-counts.py --selftests printed $ncr CR byte(s)"
# An os-trap `check:` naming a script in a form --fast does not run is named in a note, never skipped in silence
printf '%s\n' '## OS-99 - x' 'check:     scripts/test-tree-probe.sh - every file under scripts/' \
  '## OS-98 - y' 'check:     scripts/other-probe.sh - a form the fast path does not run' > "$F/docs/os-traps.md"
git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@t commit -qm "a check in another form"
bash "$S" --fast "$F" > "$T/fn" 2>&1; rn=$?
[ "$rn" -eq 0 ] && grep -q "os-trap check(s) not run by --fast.*scripts/other-probe.sh" "$T/fn" \
  && ok "--fast: an os-trap check in another form is named in a note" || bad "--fast os-trap note: rc=$rn $(cat "$T/fn")"
# --partial with a log that is present but empty (the reviewer's open probe): a counted suite with an empty log is
# judged, and is red - --partial skips only the suites that have no log at all
P="$T/partial"; mkdir -p "$P/scripts" "$P/logs"
cp "$(dirname "$S")/fixture-counts.py" "$P/scripts/"
printf '{"counts": {"test-x.sh": 2}, "legacy": []}\n' > "$P/scripts/fixture-counts.json"
git -C "$P" init -q; git -C "$P" add -A; git -C "$P" -c user.name=t -c user.email=t@t commit -qm base
: > "$P/logs/test-x.sh.log"
(cd "$P" && "$PY" scripts/fixture-counts.py --logs logs --os macOS --main-ref HEAD --partial) > "$T/fp" 2>&1; rp=$?
[ "$rp" -eq 1 ] && grep -q "test-x.sh: main counts 2 case(s), this run printed no RESULT line" "$T/fp" \
  && ok "--partial: a counted suite with an empty log is red" || bad "--partial empty log: rc=$rp $(cat "$T/fp")"
# First come, first served (2026-12-08: 16 runs queued, the lock went to whichever waiter polled first). Three runs on
# three commits arrive one after the other while a holder keeps the lock; the holder is released just after the LAST arrival's
# phase, so a poll race would let the last one in first. They must lint in arrival order.
rm -rf "$CORE_PUSH_LINT_LOCK" "$CORE_PUSH_LINT_LOCK.queue"
for n in a b c; do
  mkdir -p "$T/q$n/scripts"
  printf '%s\n' '#!/usr/bin/env bash' "echo \"start $n\" >> \"\$QLOG\"; sleep 1; echo \"ci-lint-local: 1 of 1 ok\"" > "$T/q$n/scripts/ci-lint-local.sh"
  git -C "$T/q$n" init -q; git -C "$T/q$n" add -A; git -C "$T/q$n" -c user.name=t -c user.email=t@t commit -qm "$n"
done
export QLOG="$T/qlog"; : > "$QLOG"
mkdir -p "$CORE_PUSH_LINT_LOCK"; sleep 60 & holder=$!; echo "$holder" > "$CORE_PUSH_LINT_LOCK/pid"
bash "$S" "$T/qa" > "$T/qa.out" 2>&1 & q1=$!; until_seen 'queued at position' "$T/qa.out"
bash "$S" "$T/qb" > "$T/qb.out" 2>&1 & q2=$!; until_seen 'queued at position' "$T/qb.out"
bash "$S" "$T/qc" > "$T/qc.out" 2>&1 & q3=$!; until_seen 'queued at position' "$T/qc.out"
sleep 4.8; kill "$holder" 2>/dev/null
wait "$q1" "$q2" "$q3"
order="$(tr '\n' ' ' < "$QLOG")"
[ "$order" = "start a start b start c " ] && ok "three queued runs lint in arrival order" || bad "arrival order not kept: $order"
grep -q "queued at position 3 of 3" "$T/qc.out" && grep -q "first in line: pid" "$T/qc.out" \
  && ok "the queue line names the position and who is first" || bad "queue line: $(cat "$T/qc.out")"
# A ticket whose run died never blocks the queue.
# a changed tree: a commit with an already green tree inherits its stamp before it ever reaches the queue
echo dead > "$T/qa/dead.txt"; git -C "$T/qa" add dead.txt
git -C "$T/qa" -c user.name=t -c user.email=t@t commit -q -m dead
mkdir -p "$CORE_PUSH_LINT_LOCK.queue"; echo "ghost 0000000" > "$CORE_PUSH_LINT_LOCK.queue/00000000000000000001-999999"
CORE_PUSH_LINT_POLL=1 bash "$S" "$T/qa" > "$T/qdead.out" 2>&1; rdead=$?
[ "$rdead" -eq 0 ] && [ ! -e "$CORE_PUSH_LINT_LOCK.queue/00000000000000000001-999999" ] \
  && ok "a dead ticket ahead is skipped and removed" || bad "dead ticket: rc=$rdead $(cat "$T/qdead.out")"
[ -z "$(ls -A "$CORE_PUSH_LINT_LOCK.queue" 2>/dev/null)" ] && ok "no ticket is left behind" || bad "tickets left: $(ls "$CORE_PUSH_LINT_LOCK.queue")"
echo
[ "$fail" -eq 0 ] && echo "core-push-lint queue: all cases pass" || echo "core-push-lint queue: FAILURES"
exit "$fail"
