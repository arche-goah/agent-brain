#!/usr/bin/env bash
# covers: collab-watch.sh
# Fixture for the follow mode of collab-watch.sh: a second session on the same state dir
# follows the holder's events instead of being skipped, ignores a stale pid file, and takes
# the watch over when the holder ends.
#
# WHY (measured 2026-11-06): a second session armed collab-watch.sh, every channel answered
# "already armed by another session", and a Windows finding on that session's own PR reached
# only the first session. Negative control: with the follow mode removed, case 1 prints no
# event line and fails.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CW="$HERE/collab-watch.sh"
fails=0; checks=0
ok()  { checks=$((checks + 1)); echo "  OK   $*"; }
bad() { checks=$((checks + 1)); fails=$((fails + 1)); echo "  FAIL $*"; }

T="$(mktemp -d)"
FAKE=""; RUN=""
cleanup() { [[ -n "$RUN" ]] && kill "$RUN" 2>/dev/null; [[ -n "$FAKE" ]] && kill "$FAKE" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
# The config reaches python only as an argument (Git Bash converts argv); the state dir only
# reaches bash. Only the local session channel is configured, so a takeover polls no network.
printf '%s\n' '{"parallel_sessions": {"interval": 3600}, "parties": []}' > "$T/cfg.json"
export COLLAB_WATCH_CONFIG="$T/cfg.json" COLLAB_WATCH_STATE="$T/state" COLLAB_WATCH_FOLLOW_POLL=1
export SHARED_MEMORY_CHANNELS_CONFIG="$T/none.json"
mkdir -p "$T/state"
# An instance of its own (like test-repo-activity-watch.sh since 2026-10-16): collab-watch.sh registers a non-default state
# dir in <instance>/.claude-state/collab-watch-states, and the instance defaulted to the brain that ran the fixture.
# Measured 2026-12-12 on the macOS instance: 209 of 212 lines of the brain's registry were fixture temp dirs, and this
# fixture's "COMMENT acme/core ... example.invalid" line reached a live session's inbox (helpers/inbox-hint.cjs reads every
# registered events.log). The cases below that name their own CLAUDE_PROJECT_DIR keep it.
REAL="$(. "$HERE/project-dir.sh"; resolve_project_dir "$HERE")"
export CLAUDE_PROJECT_DIR="$T/brain0"; mkdir -p "$T/brain0/.claude-state"

wait_for() {  # $1 file, $2 fixed string, $3 tries of 0.2 s
  local i
  for ((i = 0; i < ${3:-50}; i++)); do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.2; done
  return 1
}
# What a case builds on has to stand before it goes on: a silent give-up after 10 s let a line reach the log before the
# follower did on a loaded runner, and the case called it lost (train/next 60c3666, 2026-12-25; the other places: Windows
# review of #1301). Up to 300 tries, a minute or more, and what never came is said as that.
# Every start in the background writes a file no earlier case wrote, or one removed in front of it: `bash x > f &` empties f in
# the child, after the shell went on. Case 6 took the name of case 5b, found that case's note still in the file, logged its line
# before the follower had read the size of the log, and called it lost (train/next e7b4536, 2026-12-27; ubuntu 2026-12-23).
started() { wait_for "$1" "$2" 300 || bad "never started, so the next case measures nothing: no '$2' in $(cat "$1")"; }

echo "1. a live holder: the second session follows its events"
sleep 300 & FAKE=$!
echo "$FAKE" > "$T/state/collab-watch.pid"
bash "$CW" > "$T/out1" 2>&1 & RUN=$!
wait_for "$T/out1" "following its events" 50 && ok "the follower names the holder" || bad "no follow note: $(head -3 "$T/out1")"
echo "COMMENT acme/core https://example.invalid/pull/7 :: a finding on the follower's PR" >> "$T/state/events.log"
wait_for "$T/out1" "a finding on the follower's PR" 50 && ok "a line the holder logs reaches the follower" || bad "event not relayed: $(cat "$T/out1")"
grep -q "NOTE: collaboration watch armed" "$T/out1" && bad "the follower armed channels of its own" || ok "the follower arms nothing of its own"

echo "2. the holder ends: the follower takes over"
kill "$FAKE"; wait "$FAKE" 2>/dev/null; FAKE=""
wait_for "$T/out1" "takes over the collaboration watch" 50 && ok "takeover announced" || bad "no takeover: $(cat "$T/out1")"
wait_for "$T/out1" "NOTE: collaboration watch armed" 50 && ok "the new holder arms the watch" || bad "no arm after takeover: $(cat "$T/out1")"
[[ "$(cat "$T/state/collab-watch.pid" 2>/dev/null)" == "$RUN" ]] && ok "the pid file names the new holder" || bad "pid file: $(cat "$T/state/collab-watch.pid" 2>/dev/null) vs $RUN"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""

echo "3. a stale pid file (dead pid) is no holder"
sleep 0 & dead=$!; wait "$dead" 2>/dev/null
echo "$dead" > "$T/state/collab-watch.pid"
bash "$CW" > "$T/out3" 2>&1 & RUN=$!
wait_for "$T/out3" "NOTE: collaboration watch armed" 50 && ok "a dead pid is ignored, the watch arms" || bad "stale pid not ignored: $(cat "$T/out3")"
grep -q "following its events" "$T/out3" && bad "followed a dead holder" || ok "no follow on a dead pid"

echo "4. the holder logs what it reports"
echo "NOTE: fixture line" > /dev/null
wait_for "$T/state/events.log" "NOTE: collaboration watch armed" 50 && ok "the holder's own lines land in events.log" || bad "events.log lacks the holder's arm line"
# watch design P2 (2026-12-03): the holder writes a heartbeat with its pid and the time
wait_for "$T/state/heartbeat.json" '"at": "' 50 && ok "the holder writes a heartbeat with its time (a dead watch is readable as a stale beat)" \
  || bad "no heartbeat: $(ls "$T/state")"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""
sleep 0.5
[[ -f "$T/state/collab-watch.pid" ]] && bad "the holder left its pid file on exit" || ok "the holder removes its pid file on exit"

echo "5. COLLAB_WATCH_SHOW: a session is told only its topic, the log keeps everything (2026-11-12, 3D session)"
in=$'NOTE: armed\nPR acme/3d-print-suite #4: stand\nCOMMENT acme/agent-brain https://x/pull/9 :: core\nERROR: a channel died\nFOUND: 1 new commit(s) - grandma3/LOG.md'
out=$(COLLAB_WATCH_SHOW='3d-print|3d-printing/' bash "$CW" --show-stdin <<<"$in")
grep -q "3d-print-suite #4" <<<"$out" && ok "a matching event passes" || bad "matching event dropped: $out"
grep -q "agent-brain" <<<"$out" && bad "a foreign event passed the filter" || ok "a foreign event is not told"
grep -q "^NOTE: armed" <<<"$out" && grep -q "^ERROR: a channel died" <<<"$out" && ok "NOTE and ERROR lines always pass" || bad "NOTE/ERROR dropped: $out"
[[ "$(COLLAB_WATCH_SHOW= bash "$CW" --show-stdin <<<"$in")" == "$in" ]] && ok "no filter: every line passes" || bad "empty filter changed the stream"
burst=$(for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "COMMENT acme/agent-brain https://x/pull/$i :: review $i"; done)
out=$(COLLAB_WATCH_SHOW= bash "$CW" --show-stdin <<<"$burst")
[[ "$(grep -c '^BATCH: 8+ events' <<<"$out")" == 1 ]] && ok "a burst of 12 events gets one BATCH line that names the log (2026-12-02, 23 reviews cut)" || bad "no single BATCH line: $out"
[[ "$(grep -c '^COMMENT' <<<"$out")" == 12 ]] && ok "... and every event still passes" || bad "burst lost events: $out"
out=$(COLLAB_WATCH_SHOW='pull/1[01] ' bash "$CW" --show-stdin <<<"$burst")
grep -q '^BATCH' <<<"$out" && bad "a filtered burst of 2 shown lines got a BATCH line: $out" || ok "control: only lines this session is told count toward a burst"
sleep 300 & FAKE=$!
echo "$FAKE" > "$T/state/collab-watch.pid"
COLLAB_WATCH_SHOW='3d-print' bash "$CW" > "$T/out5" 2>&1 & RUN=$!
started "$T/out5" "following its events"
echo "COMMENT acme/agent-brain https://x/pull/9 :: a core comment" >> "$T/state/events.log"
echo "PR acme/3d-print-suite #5: a 3d PR" >> "$T/state/events.log"
wait_for "$T/out5" "a 3d PR" 50 && ok "the follower tells its topic" || bad "topic event not relayed: $(cat "$T/out5")"
grep -q "a core comment" "$T/out5" && bad "the follower told a foreign event" || ok "the follower drops a foreign event"
grep -q "a core comment" "$T/state/events.log" && ok "the log still holds the foreign event for other sessions" || bad "log lost a line"
# Windows review (finding at e0022f6 and f23a27f): the filtered follower's `$!` was a bash subshell, so a takeover told
# every event twice and tail + awk leaked. The holder ends, the follower takes over: ONE arm note, and after the run
# is killed no filter process with this topic survives.
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
started "$T/out5" "NOTE: collaboration watch armed"
sleep 2
n_arm=$(grep -ac "NOTE: collaboration watch armed" "$T/out5")
[ "$n_arm" -eq 1 ] && ok "after the takeover the arm note comes once" || bad "arm note $n_arm times after the takeover: $(cat "$T/out5")"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""
# The holder's own output filter ends once its supervisors' children close the pipe - a short linger, not a leak
# (CI ubuntu-latest 2026-11-17: one awk still there 1 s after the kill). A leak is a process still there after 15 s.
for _ in $(seq 1 30); do
  left=$(ps -ef 2>/dev/null | grep -a "rx=3d-print" | grep -av grep | wc -l | tr -d ' ')
  [ "$left" -eq 0 ] && break; sleep 0.5
done
[ "$left" -eq 0 ] && ok "no filter process survives the run" || bad "$left filter process(es) left: $(ps -ef | grep -a 'rx=3d-print' | grep -av grep)"
pkill -f "rx=3d-print" 2>/dev/null || true

echo "5b. a second state dir beside the brain's others follows the live set instead of polling again (2026-12-08)"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
I="$T/inst"; mkdir -p "$I/.claude-state/collab-watch"
sleep 300 & FAKE=$!
echo "$FAKE" > "$I/.claude-state/collab-watch/collab-watch.pid"
CLAUDE_PROJECT_DIR="$I" COLLAB_WATCH_STATE="$I/.claude-state/collab-watch-topic" COLLAB_WATCH_SHOW='3d-print' bash "$CW" > "$T/out6" 2>&1 & RUN=$!
wait_for "$T/out6" "no second set" 50 && ok "the second session names the running set" || bad "no machine-set note: $(head -3 "$T/out6")"
# The read start (`from`) is fixed just before "following its events", not before "no second set": a line written
# between the two was never read - red on windows-latest three times on 2026-12-11 (cases 1 and 5 wait for it already).
wait_for "$T/out6" "following its events" 50 || bad "no follow note after the machine-set note: $(head -3 "$T/out6")"
echo "PR acme/3d-print-suite #6: seen through the set" >> "$I/.claude-state/collab-watch/events.log"
wait_for "$T/out6" "seen through the set" 50 && ok "the running set's events reach it, filtered" || bad "not relayed: $(cat "$T/out6")"
grep -q "NOTE: collaboration watch armed" "$T/out6" && bad "the second session armed a set of its own" || ok "the second session arms no set of its own"
[[ -f "$I/.claude-state/collab-watch-topic/collab-watch.pid" ]] && bad "the second session holds a set" || ok "no holder in the second state dir"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
# Release review 2.1.14 (writer level of the 5b race): the read start is fixed BEFORE the machine-set note, so a line the
# holder logs right after that note (the seam runs exactly there) is read - no wait for the second note helps the real thing.
sleep 300 & FAKE=$!
echo "$FAKE" > "$I/.claude-state/collab-watch/collab-watch.pid"; rm -rf "$I/.claude-state/collab-watch-topic"
CLAUDE_PROJECT_DIR="$I" COLLAB_WATCH_STATE="$I/.claude-state/collab-watch-topic" COLLAB_WATCH_SHOW='3d-print' \
  COLLAB_WATCH_TEST_AFTER_NOTE="echo 'PR acme/3d-print-suite #7: written in the switch moment' >> '$I/.claude-state/collab-watch/events.log'" bash "$CW" > "$T/out6d" 2>&1 & RUN=$!
wait_for "$T/out6d" "written in the switch moment" 50 && ok "a line logged right after the machine-set note is read" || bad "switch-moment line lost: $(cat "$T/out6d")"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
# The same machine set named in other spellings (Windows review of #886): the relative incident form from the brain's
# folder, a trailing slash on the state dir or on the project dir, and on Git Bash the project dir in drive form against
# the state dir in /c/ form. Each must FOLLOW, never arm a second set.
follows() { # $1 label, $2 cwd, $3 project dir, $4 state dir
  sleep 300 & FAKE=$!
  echo "$FAKE" > "$I/.claude-state/collab-watch/collab-watch.pid"
  rm -rf "$I/.claude-state/collab-watch-topic"; rm -f "$T/out6b"
  ( cd "$2" && CLAUDE_PROJECT_DIR="$3" COLLAB_WATCH_STATE="$4" exec bash "$CW" ) > "$T/out6b" 2>&1 & RUN=$!
  if wait_for "$T/out6b" "no second set" 50 && ! grep -q "NOTE: collaboration watch armed" "$T/out6b" \
     && [[ ! -f "$I/.claude-state/collab-watch-topic/collab-watch.pid" ]]; then ok "$1: follows the running set"
  else bad "$1: armed a second set: $(head -3 "$T/out6b")"; fi
  kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
}
follows "relative state dir from the brain's folder (the incident form)" "$I" "$I" ".claude-state/collab-watch-topic"
follows "trailing slash on the state dir" "$T" "$I" "$I/.claude-state/collab-watch-topic/"
follows "trailing slash on the project dir" "$T" "$I/" "$I/.claude-state/collab-watch-topic"
if command -v cygpath >/dev/null 2>&1; then
  follows "project dir in drive form, state dir in /c/ form" "$T" "$(cygpath -m "$I")" "$(cygpath -u "$I")/.claude-state/collab-watch-topic"
  follows "project dir in /c/ form, state dir in drive form" "$T" "$(cygpath -u "$I")" "$(cygpath -m "$I")/.claude-state/collab-watch-topic"
fi
# Windows review of #944: two sessions arming in the same moment - the sibling's pid appears after this one's scan
sleep 300 & FAKE=$!
rm -rf "$I/.claude-state/collab-watch-topic"; rm -f "$I/.claude-state/collab-watch/collab-watch.pid"
CLAUDE_PROJECT_DIR="$I" COLLAB_WATCH_STATE="$I/.claude-state/collab-watch-topic" \
  COLLAB_WATCH_TEST_AFTER_PID="echo $FAKE > '$I/.claude-state/collab-watch/collab-watch.pid'" bash "$CW" > "$T/out6c" 2>&1 & RUN=$!
if wait_for "$T/out6c" "no second set" 50 && grep -q "in the same moment" "$T/out6c" \
   && [[ ! -f "$I/.claude-state/collab-watch-topic/collab-watch.pid" ]]; then ok "a sibling arming in the same moment wins by the lower pid; this one follows"
else bad "same-moment start kept two sets: $(head -4 "$T/out6c")"; fi
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""
mkdir -p "$T/other/state2"; sleep 300 & FAKE=$!
echo "$FAKE" > "$I/.claude-state/collab-watch/collab-watch.pid"
CLAUDE_PROJECT_DIR="$I" COLLAB_WATCH_STATE="$T/other/state2" bash "$CW" > "$T/out7" 2>&1 & RUN=$!
wait_for "$T/out7" "NOTE: collaboration watch armed" 50 && ok "a state dir outside the brain's .claude-state keeps its own set (control)" || bad "outside state not armed: $(cat "$T/out7")"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""

echo "5c. only a holder that watches this session's repos is its set (2026-12-22: a one-repo holder blinded every other session)"
printf '%s\n' '{"parallel_sessions": {"interval": 3600}, "parties": [], "repo_watches": [{"tag": "core", "repos": ["acme/core", "acme/suite"], "interval": 3600}]}' > "$T/cfg-repos.json"
mkdir -p "$T/nogh"; printf '#!/usr/bin/env bash\nexit 1\n' > "$T/nogh/gh"; chmod +x "$T/nogh/gh"   # no network from a fixture
covered() { # $1 the holder's repos ("-" = no file), $2 out file
  sleep 300 & FAKE=$!
  rm -rf "$I/.claude-state/collab-watch-topic"; rm -f "$I/.claude-state/collab-watch/repos"
  [[ "$1" == "-" ]] || printf '%s\n' $1 > "$I/.claude-state/collab-watch/repos"
  echo "$FAKE" > "$I/.claude-state/collab-watch/collab-watch.pid"
  PATH="$T/nogh:$PATH" CLAUDE_PROJECT_DIR="$I" COLLAB_WATCH_CONFIG="$T/cfg-repos.json" COLLAB_WATCH_STATE="$I/.claude-state/collab-watch-topic" bash "$CW" > "$2" 2>&1 & RUN=$!
}
uncover() { kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""; kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""; }
covered "acme/core acme/other" "$T/out8"
wait_for "$T/out8" "NOTE: collaboration watch armed" 50 && ok "a holder without acme/suite is not followed, the session arms its own set" || bad "followed a holder that misses a repo: $(head -3 "$T/out8")"
grep -q "does not cover acme/suite - not followed" "$T/out8" && ok "the missing repo is named" || bad "missing repo not named: $(head -3 "$T/out8")"
[[ "$(tr '\n' ' ' < "$I/.claude-state/collab-watch-topic/repos")" == "acme/core acme/suite " ]] && ok "a holder writes the repos it watches" || bad "repos file: $(cat "$I/.claude-state/collab-watch-topic/repos" 2>&1)"
uncover
covered "acme/suite acme/other acme/core" "$T/out7b"
wait_for "$T/out7b" "no second set" 50 && ! grep -q "NOTE: collaboration watch armed" "$T/out7b" && ok "a holder that watches more is followed (control)" || bad "covering holder not followed: $(head -3 "$T/out7b")"
uncover
covered "-" "$T/out10"
wait_for "$T/out10" "NOTE: collaboration watch armed" 50 && ok "a holder that names no repos is not followed" || bad "followed an unknown holder: $(head -3 "$T/out10")"
uncover

echo "6. a slow tail start loses no line (portability windows-latest 2026-11-12: cases 1 and 5 flaky on Git Bash)"
mkdir -p "$T/slowbin"
REAL_TAIL="$(command -v tail)"
printf '#!/usr/bin/env bash\nsleep 2\nexec "%s" "$@"\n' "$REAL_TAIL" > "$T/slowbin/tail"; chmod +x "$T/slowbin/tail"
sleep 300 & FAKE=$!
echo "$FAKE" > "$T/state/collab-watch.pid"
PATH="$T/slowbin:$PATH" bash "$CW" > "$T/outslow" 2>&1 & RUN=$!
started "$T/outslow" "following its events"
size6=$(wc -c < "$T/state/events.log" | tr -d ' ')
echo "COMMENT acme/core https://example.invalid/pull/8 :: logged before tail is up" >> "$T/state/events.log"
if wait_for "$T/outslow" "logged before tail is up" 50; then ok "a line logged before tail is up still reaches the follower"
else
  # red once on ubuntu (2026-12-23) with nothing to tell a late line from a lost one: the red run says it itself
  now6="tail running as: $(ps -ef 2>/dev/null | grep -aF "$T/state/events.log" | grep -a "tail -c" | grep -av grep | sed 's/.*tail -c/tail -c/' | tr '\n' ';')"
  wait_for "$T/outslow" "logged before tail is up" 100 && late6="came after 10 to 30 s" || late6="never came in 30 s"
  bad "line lost in the start window: $late6; log $size6 bytes before the line, $(wc -c < "$T/state/events.log" | tr -d ' ') now; $now6 follower: $(cat "$T/outslow") | log: $(tail -n 5 "$T/state/events.log")"
fi
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""

echo "7. a filtered follower that ends takes its tail with it, even when no further line comes (macOS 2026-12-10: two"
echo "   tail -F on deleted fixture logs ran on for hours)"
sleep 300 & FAKE=$!
echo "$FAKE" > "$T/state/collab-watch.pid"
COLLAB_WATCH_SHOW='3d-print' bash "$CW" > "$T/outgone" 2>&1 & RUN=$!
started "$T/outgone" "following its events"
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""
mv "$T/state/events.log" "$T/state/events.gone"
for _ in $(seq 1 10); do
  left=$(ps -ef 2>/dev/null | grep -a "tail -c" | grep -aF "$T/state/events.log" | grep -av grep | wc -l | tr -d ' ')
  [ "$left" -eq 0 ] && break; sleep 0.5
done
[ "$left" -eq 0 ] && ok "no tail survives the filtered follower" || bad "$left tail(s) left after the follower ended"
pkill -f "tail -c .*$T/state/events.log" 2>/dev/null || true  # CHECK-OK: cleanup after the check, a red case must not leak
mv "$T/state/events.gone" "$T/state/events.log"
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null; FAKE=""

echo "7b. a wake_filter in the config: only what wakes is told, a takeover adds no second filter"
rm -f "$T/state/events.log" "$T/state/collab-watch.pid"
printf '%s\n' '{"parallel_sessions": {"interval": 3600}, "parties": [], "wake_filter": {"drop": ["^QUIET "]}}' > "$T/wake.json"
sleep 300 & FAKE=$!
echo "$FAKE" > "$T/state/collab-watch.pid"
COLLAB_WATCH_CONFIG="$T/wake.json" bash "$CW" > "$T/out7b" 2>&1 & RUN=$!
started "$T/out7b" "following its events"
printf 'QUIET one\nCI-RED acme/core main\n' >> "$T/state/events.log"
wait_for "$T/out7b" "CI-RED acme/core main" 50 && ok "the follower tells the line that wakes" || bad "not told: $(cat "$T/out7b")"
grep -q "QUIET one" "$T/out7b" && bad "the follower told a dropped line" || ok "the follower leaves the dropped line out"
kill "$FAKE"; wait "$FAKE" 2>/dev/null; FAKE=""
wait_for "$T/out7b" "NOTE: collaboration watch armed" 50 && ok "the takeover arms behind the same filter" || bad "no arm after the takeover: $(cat "$T/out7b")"
n=$(ps -ef 2>/dev/null | grep -a "collab-watch-wake.cjs" | grep -aF "$T/wake.json" | grep -avc grep)
# ps of Git Bash shows no arguments: the count says nothing there
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) echo "  SKIP the filter count (ps shows no arguments here)" ;;
  *) [[ "$n" == 1 ]] && ok "one filter process after the takeover" || bad "$n filter processes after the takeover" ;;
esac
kill "$RUN" 2>/dev/null; wait "$RUN" 2>/dev/null; RUN=""

echo "8. no state dir of this fixture lands in the registry of the brain that runs it"
# The temp dir's own name is matched, not its full path: the writer canonicalises it (/private/var on macOS, drive form
# on Git Bash). Control: the fixture's own instance holds the registry lines, so the writer did run.
TN="$(basename "$T")"
grep -q -- "$TN" "$REAL/.claude-state/collab-watch-states" 2>/dev/null \
  && bad "fixture state dir registered in the running brain ($REAL)" || ok "the running brain's registry names no fixture dir"
grep -q -- "$TN" "$T/brain0/.claude-state/collab-watch-states" 2>/dev/null \
  && ok "the registry lines land in the fixture's own instance (control)" || bad "no registry line in the fixture's instance - the writer did not run"

echo
echo "$((checks - fails))/$checks passed"
[[ $fails -eq 0 ]]
