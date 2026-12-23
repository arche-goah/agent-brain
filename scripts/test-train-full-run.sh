#!/usr/bin/env bash
# Fixture for scripts/train-full-run.sh: a stand-in gh answers from files and notes what it is told to start.
set -u
D="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
mkdir -p "$T/bin"
# answers: $T/a/<key>; a file `down` holds how many questions fail first
cat > "$T/bin/gh" <<'SH'
#!/usr/bin/env bash
A="$GH_ANSWERS"
case "$1 $2" in
  "run rerun") echo "rerun $3" >> "$A/started"; exit 0;;
  "workflow run") echo "new" >> "$A/started"; exit 0;;
esac
n=$(cat "$A/down" 2>/dev/null || echo 0)
if [ "$n" -gt 0 ]; then echo $((n-1)) > "$A/down"; echo "HTTP 502" >&2; exit 1; fi
case "$*" in
  *commits/train/next*) cat "$A/head";;
  *"--event push"*) cat "$A/push";;
  *"--event workflow_dispatch"*) cat "$A/full";;
  *"/jobs?per_page"*) cat "$A/jobs";;
  *annotations*) k="${2%/annotations}"; cat "$A/why-${k##*/}" 2>/dev/null; exit 0;;
  *actions/jobs/*) cat "$A/name-${2##*/}";;
  *actions/runs/*) cat "$A/runhead";;
esac
SH
chmod +x "$T/bin/gh"
reset() {
  rm -rf "$T/a"; mkdir -p "$T/a"; cd "$T/a" || exit 1
  echo aaaaaaa1 > ./head; echo success > push; : > full; : > started; echo aaaaaaa1 > runhead
  printf '11\n12\n' > ./jobs; echo "portability shard (macos-latest, 1/2)" > name-11; echo "portability (macos-latest)" > name-12
  echo "The job was not acquired by Runner of type hosted even after multiple attempts" > why-11
}
run() { # $1 name, $2 what must be started ("" = nothing), $3 exit code, then the arguments
  local name="$1" want="$2" code="$3"; shift 3
  out=$(PATH="$T/bin:$PATH" GH_ANSWERS="$T/a" ASK_PAUSE=0 R=o/r bash "$D/train-full-run.sh" "$@" 2>&1); rc=$?
  got=$(tr '\n' ' ' < "$T/a/started" | sed 's/ $//')
  if [ "$got" = "$want" ] && [ "$rc" = "$code" ]; then ok "$name"; else bad "$name: started '$got' (want '$want'), exit $rc (want $code): $out"; fi
}

reset; run "start: a green head without a full run gets one" new 0 start
reset; echo failure > push; run "start: no full run on a red head" "" 0 start
reset; echo "7 1 in_progress " > full; run "start: one that runs is enough" "" 0 start
reset; printf '8 1 completed failure\n7 1 completed success\n' > full; run "start: one that is green is enough" "" 0 start
reset; echo "7 1 completed failure" > full; run "start: a run of the schedule that missed a runner is run again" "rerun 7" 0 start
reset; echo "7 40 completed failure" > full; run "start: not past attempt 40" "" 0 start
reset; echo "7 1 completed failure" > full; : > why-11; run "start: a real failure is not run again" "" 0 start
reset; echo "7 1 completed cancelled" > full; run "start: a cancelled run is started anew" new 0 start
reset; run "retry: only a runner was missing" "rerun 7" 0 retry 7
reset; echo lint > name-12; run "retry: a real failure beside it is not run again" "" 0 retry 7
reset; : > ./jobs; run "retry: no failed job found" "" 0 retry 7
reset; echo bbbbbbb2 > runhead; run "retry: a run of an older head would cancel the newer one" "" 0 retry 7
reset; echo 2 > down; run "retry: two failed answers are asked again" "rerun 7" 0 retry 7
reset; echo 99 > down; run "retry: no answer three times ends red" "" 1 retry 7
reset; run "no command: usage" "" 2 nothing

W="$D/../.github/workflows/train-full-run.yml"
if [ -f "$W" ]; then
  grep -q 'train-full-run.sh start' "$W" && grep -q 'train-full-run.sh retry "\$RUN"' "$W" && ok "the workflow runs this script" || bad "the workflow does not run this script"
fi
[ "$fail" = 0 ] && echo "test-train-full-run: all checks passed" || echo "test-train-full-run: FAILED"
exit "$fail"
