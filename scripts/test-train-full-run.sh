#!/usr/bin/env bash
# covers: train-full-run
# Fixture for scripts/train-full-run.sh: a stand-in gh answers from files and notes what it is told to start.
set -u
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/fixture-lib.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# answers: $T/a/<key>; a file `down` holds how many questions fail first, `deaf` a text whose questions all fail
cat > "$T/bin/gh" <<'SH'
#!/usr/bin/env bash
A="$GH_ANSWERS"
case "$1 $2" in
  "run rerun") echo "rerun $3" >> "$A/started"; exit 0;;
  "workflow run") echo "new" >> "$A/started"; exit 0;;
esac
if [ -s "$A/deaf" ] && printf '%s' "$*" | grep -aqF -- "$(cat "$A/deaf")"; then echo "HTTP 502" >&2; exit 1; fi
n=$(cat "$A/down" 2>/dev/null || echo 0)
if [ "$n" -gt 0 ]; then echo $((n-1)) > "$A/down"; echo "HTTP 502" >&2; exit 1; fi
case "$*" in
  *commits/train/next*) cat "$A/head";;
  *"--event push"*) cat "$A/push";;
  *"--event workflow_dispatch"*)   # as many rows as the real gh lists: 20, or what -L says
    max=20; q="$*"; case "$q" in *"-L "*) max="${q#*-L }"; max="${max%% *}";; esac
    case "$*" in *"--commit"*) cat "$A/full";; *) cat "$A/full" "$A/other" 2>/dev/null;; esac | head -n "$max"; exit 0;;
  *"/jobs?per_page"*) k="${2%/jobs*}"; cat "$A/jobs-${k##*/}" 2>/dev/null || cat "$A/jobs";;
  *annotations*) k="${2%/annotations}"; cat "$A/why-${k##*/}" 2>/dev/null; exit 0;;
  *actions/runs/*) cat "$A/runhead";;
esac
SH
chmod +x "$T/bin/gh"
# never the real gh: it would start and repeat runs
[ "$(PATH="$T/bin:$PATH" command -v gh)" = "$T/bin/gh" ] || { bad "the stand-in gh is not the one that answers"; fixture_end; exit 1; }
reset() {
  rm -rf "$T/a"; mkdir -p "$T/a"; cd "$T/a" || exit 1
  echo aaaaaaa1 > ./head; echo success > push; : > full; : > started; echo "1 aaaaaaa1" > runhead
  # the job list as GitHub gives it, before any filter; the annotations with their level (both read from real runs, 2026-12-23)
  { echo "10 success lint"; echo "11 cancelled portability shard (macos-latest, 1/2)"; echo "12 failure portability (macos-latest)"; echo "13 skipped release-tag"; } > ./jobs
  { echo "failure The job was not acquired by Runner of type hosted even after multiple attempts"; echo "notice Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."; } > why-11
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
hung="failure The job running on runner x has exceeded the maximum execution time of 15 minutes."
reset; echo "7 1 completed cancelled" > full; echo "$hung" > why-11; run "start: a run that hung until its time limit is not started again" "" 0 start
reset; echo "7 1 completed cancelled" > full; printf 'failure Canceling since a higher priority waiting request exists\nfailure The operation was canceled.\n' > why-11; run "start control: a run a newer one cancelled is started anew" new 0 start
reset; echo "7 1 completed cancelled" > full; echo "runs/7/jobs" > deaf; run "start: the jobs of a cancelled run not readable" "" 1 start
reset; echo "7 1 completed cancelled" > full; echo annotations > deaf; run "start: the reason of a cancelled job not readable" "" 1 start
reset; printf '9 1 completed cancelled\n7 1 completed failure\n' > full; echo "20 cancelled lint" > jobs-9; echo "$hung" > why-20; run "retry: another run of the head hung" "" 0 retry 7
reset; run "retry: only a runner was missing" "rerun 7" 0 retry 7
reset; echo "12 failure lint" >> ./jobs; run "retry: a real failure beside it is not run again" "" 0 retry 7
reset; : > ./jobs; run "retry: no failed job found" "" 0 retry 7
reset; echo "1 bbbbbbb2" > runhead; run "retry: a run of an older head would cancel the newer one" "" 0 retry 7
reset; printf '9 1 in_progress \n7 1 completed failure\n' > full; run "retry: a newer full run of the same head goes on" "" 0 retry 7
reset; echo "7 1 completed failure" > full; run "retry: its own red run is no reason to wait" "rerun 7" 0 retry 7
reset; echo "failure Process completed with exit code 1." >> why-11; run "retry: a real error beside the runner text" "" 0 retry 7
reset; echo "14 timed_out portability shard (ubuntu-latest, 1/2)" >> ./jobs; run "retry: a job that timed out is red too" "" 0 retry 7
reset; echo "14 action_required x" >> ./jobs; run "retry: an end nobody listed is red too" "" 0 retry 7
reset; echo "14 neutral x" >> ./jobs; run "retry control: neutral is no failure" "rerun 7" 0 retry 7
reset; echo "7 1 completed startup_failure" > full; : > ./jobs; run "start: a run that could not start is not started again" "" 0 start
reset; echo "7 1 completed timed_out" > full; echo "11 timed_out portability shard (ubuntu-latest, 1/2)" > ./jobs; : > why-11; run "start: a run that timed out is not started again" "" 0 start
reset; printf '8 1 completed cancelled\n7 1 completed failure\n' > full; echo "20 failure lint" > jobs-7; run "start: a real failure behind a cancelled run stops too" "" 0 start
reset; printf '8 1 completed failure\n7 1 completed failure\n' > full; echo "20 failure lint" > jobs-7; run "start: a real failure behind a run without a runner stops too" "" 0 start
reset; printf '8 2 completed failure\n7 1 completed failure\n' > full; run "start: two runs without a runner, the newest runs again" "rerun 8" 0 start
reset; echo 2 > down; run "retry: two failed answers are asked again" "rerun 7" 0 retry 7
reset; echo 99 > down; run "retry: no answer three times ends red" "" 1 retry 7
reset; echo "9 1 in_progress " > other; run "start: a full run of an older head goes on" "" 0 start
reset; { for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do echo "1$i 1 completed success"; done; echo "9 2 in_progress "; } > other; run "start: a run under way behind 20 newer ones" "" 0 start
reset; echo "failure reached its time limit" > why-11; run "retry: a shard cancelled for another reason than a runner is red for real" "" 0 retry 7
reset; echo "9 1 completed failure" > other; run "start control: a finished run of an older head says nothing" new 0 start
reset; echo "9 1 queued " > other; run "retry: a full run of another head goes on" "" 0 retry 7
reset; echo "7 1 in_progress " > full; run "retry: its own run, still listed as running, is no other run" "rerun 7" 0 retry 7
reset; printf '9 1 completed failure\n7 1 completed failure\n' > full; echo "20 failure lint" > jobs-9; run "retry: another run of the head is red for real" "" 0 retry 7
reset; printf '9 1 completed failure\n7 1 completed failure\n' > full; run "retry control: another run missed a runner too" "rerun 7" 0 retry 7
reset; echo "40 aaaaaaa1" > runhead; run "retry: not past attempt 40" "" 0 retry 7
reset; : > runhead; run "retry: an empty answer for its run is an error" "" 1 retry 7
reset; echo "7 1 completed failure" > full; echo "--commit" > deaf; run "start: the list of the head's runs not readable" "" 1 start
reset; echo "--event workflow_dispatch" > deaf; run "retry: the list of full runs not readable" "" 1 retry 7
reset; echo "7 1 completed failure" > full; echo "/jobs?per_page" > deaf; run "start: the jobs of a red run not readable" "" 1 start
reset; echo "7 1 completed failure" > full; echo annotations > deaf; run "start: the reason of a red job not readable" "" 1 start
reset; echo "9 1 completed failure" > full; echo "runs/9/jobs" > deaf; run "retry: another run of the head not readable" "" 1 retry 7
reset; echo "runs/7/jobs" > deaf; run "retry: its own jobs not readable" "" 1 retry 7
reset; : > ./head; run "start: an empty answer for the head is an error" "" 1 start
reset; run "no command: usage" "" 2 nothing

W="$D/../.github/workflows/train-full-run.yml"
if [ -f "$W" ]; then
  grep -q 'train-full-run.sh start' "$W" && grep -q 'train-full-run.sh retry "\$RUN"' "$W" && ok "the workflow runs this script" || bad "the workflow does not run this script"
  [ "$(grep -c '^    concurrency:$' "$W")" = 2 ] && [ "$(grep -c '^      group: train-full-run$' "$W")" = 2 ] && [ "$(grep -c '^      queue: max$' "$W")" = 2 ] && ok "start and retry wait for each other, none is thrown out" || bad "start and retry can run at the same time"
  # beside `queue: max` GitHub refuses the whole workflow, and neither job would start
  alone() { ! grep -Eq '^[^#]*cancel-in-progress' "$1"; }
  alone "$W" && ok "no cancel-in-progress beside queue: max" || bad "cancel-in-progress beside queue: max is refused by GitHub"
  awk '{print} /queue: max/{print "      cancel-in-progress: true"}' "$W" > "$T/both.yml"; alone "$T/both.yml" && bad "cancel-in-progress is not noticed" || ok "  ... and one that is added is noticed (control)"
  for w in "$W" "${W%/*}/ci.yml"; do
    jobs=$(grep -c '^    runs-on:' "$w"); limits=$(grep -c '^    timeout-minutes: [0-9]' "$w")
    [ "$jobs" -gt 0 ] && [ "$jobs" = "$limits" ] && ok "every job of ${w##*/} has a time limit" || bad "${w##*/}: $jobs jobs, $limits with a time limit"
  done
fi
fixture_end
