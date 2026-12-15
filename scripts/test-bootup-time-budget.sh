#!/usr/bin/env bash
# The session start names its own duration once it uses two thirds of its hook timeout
# (class carrier, 2026-10-11: the bootup grew from 9 s to past its 30 s limit and was killed,
# which swallows every line it would have printed). Runs the real helpers/session-bootup.sh
# on a throwaway brain and checks both directions:
#   positive  — a limit of 0 s is always exceeded: the line appears, with the slowest parts
#   negative  — a limit far above any run: no line
#   settings  — no override: the limit comes from the brain's own SessionStart hook entry
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BOOT="$HERE/../helpers/session-bootup.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/bootup-budget.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
git -C "$TMP" init -q
mkdir -p "$TMP/.claude"
fail=0
check() { # name, output, expect: line|no-line, [extra text that must appear]
  local got=no-line; [[ "$2" == *"session start took "* ]] && got=line
  if [ "$got" != "$3" ]; then echo "FAIL $1 (want $3, got $got)"; fail=1; return; fi
  if [ -n "${4:-}" ] && [[ "$2" != *"$4"* ]]; then echo "FAIL $1 (missing: $4)"; fail=1; return; fi
  echo "ok   $1"
}
# The brain path travels as an env var and reaches python as a settings path: stated natively
# (OS-3), on Git Bash a /tmp path would resolve nowhere and the settings case would pass for
# the wrong reason (default limit instead of the file's).
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
# A home of its own (2026-11-02): the bootup heals the statusline into ~/.claude - never the
# real one of the machine running this. USERPROFILE: Python and node read it on Windows, not HOME.
mkdir -p "$TMP/home"; export HOME="$TMP/home" USERPROFILE="$(native "$TMP/home")" CLAUDE_CONFIG_DIR="$(native "$TMP/home")/.claude"
run() { CLAUDE_PROJECT_DIR="$(native "$TMP")" SHARED_MEMORY_REPO="$(native "$TMP")/no-shared-memory" bash "$BOOT" < /dev/null 2>/dev/null; }

out="$(BOOTUP_TIMEOUT_S=0 run)"
check "limit exceeded: line appears"            "$out" line "of its 0 s limit"
check "limit exceeded: slowest parts named"     "$out" line "slowest: "
out="$(BOOTUP_TIMEOUT_S=100000 run)"
check "far below limit: no line"                "$out" no-line
printf '%s\n' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash core/helpers/session-bootup.sh","timeout":0}]}]}}' > "$TMP/.claude/settings.json"
out="$(run)"
check "limit read from the brain's settings"    "$out" line "of its 0 s limit"
printf '%s\n' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash core/helpers/session-bootup.sh","timeout":100000}]}]}}' > "$TMP/.claude/settings.json"
out="$(run)"
check "settings limit far above: no line"       "$out" no-line
# the trend (audit-audit 2026-11-30): a start more than twice the median of the last starts says so, below the limit
rm -f "$TMP/.claude/settings.json"
mkdir -p "$TMP/.claude-state"
L="$TMP/.claude-state/bootup-times.log"
W="$TMP/.claude-state/bootup-trend-warned"
seed() { : > "$L"; rm -f "$W"; for v in "$@"; do echo "2026-11-01T10:00:00 $v" >> "$L"; done; }
trend() { # name, expect line|silent, took, [min] - each call a fresh day (the warned stamp removed)
  rm -f "$W"
  local out
  if [ -n "${4:-}" ]; then out="$(BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S="$3" BOOTUP_TREND_MIN_S="$4" run)"
  else out="$(unset BOOTUP_TREND_MIN_S; BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S="$3" run)"; fi   # no 4th: the default floor
  local got=silent; [[ "$out" == *"more than twice its baseline"* ]] && got=line
  [ "$got" = "$2" ] && echo "ok   trend: $1" || { echo "FAIL trend: $1 (want $2, got $got)"; fail=1; }
  LAST="$out"
}
seed 10 10 10 10 10 10
trend "21 s against a baseline of 10 s says so"            line   21
[[ "$LAST" == *"slowest: "* ]] && echo "ok   trend: the line names the slowest parts" || { echo "FAIL trend: no slowest parts"; fail=1; }
[[ "$LAST" == *"delete .claude-state/bootup-times.log"* ]] && echo "ok   trend: the line names how to reset the baseline" || { echo "FAIL trend: no reset named"; fail=1; }
trend "20 s is not MORE than twice 10 s"                    silent 20
seed 5 5 5 5 5 5
trend "14 s against 5 s stays silent under the 15 s floor"  silent 14
trend "  ... the same with the floor at 0 says so (control)" line 14 0
seed 10 10 10 10
trend "fewer than five starts: no baseline yet"             silent 50
# the MEDIAN, not the max or min: 1 5 5 50 50 -> median 5, min 1, max 50
seed 1 5 5 50 50
trend "9 s against median 5 is silent (min would fire)"     silent 9 0
trend "11 s against median 5 says so (max would not)"       line   11 0
# a gradual ramp: 20 oldest at 10 s, then 180 rising to 79 s - the baseline stays where it began
seed $(for i in $(seq 1 20); do echo 10; done) $(for i in $(seq 1 180); do echo $(( 10 + i * 69 / 180 )); done)
trend "a slow ramp 10 -> 79 s is measured against its start" line 31
# broken lines in the log: without the numeric filter the median is the word "abc" and set -u ends the hook
seed abc abc abc abc abc 100 100 100
out="$(rm -f "$W"; BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S=150 run)"
[[ "$out" == *"=== END BOOTUP ==="* && "$out" != *"more than twice"* ]] && echo "ok   trend: broken log lines are skipped, the report survives" || { echo "FAIL trend: broken log lines"; fail=1; }
# once a day: the second slow start of the same day stays silent
seed 10 10 10 10 10 10
rm -f "$W"
BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S=30 run >/dev/null
out="$(BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S=30 run)"
[[ "$out" != *"more than twice"* ]] && echo "ok   trend: said once a day" || { echo "FAIL trend: repeated on the same day"; fail=1; }
echo "2000-01-01" > "$W"
out="$(BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S=30 run)"
[[ "$out" == *"more than twice"* ]] && echo "ok   trend: a stamp of an earlier day lets it speak again" || { echo "FAIL trend: silent on a new day"; fail=1; }
# the override reaches the trend only: the limit line and the log keep the real duration
seed 10 10 10 10 10 10
BOOTUP_TIMEOUT_S=100000 BOOTUP_TOOK_S=77 run >/dev/null
[ "$(tail -1 "$L" | awk '{print $2}')" != 77 ] && echo "ok   the fixture override does not reach the log" || { echo "FAIL the override was logged as the duration"; fail=1; }
out="$(BOOTUP_TIMEOUT_S=1 BOOTUP_TOOK_S=0 run)"
took_real=$(tail -1 "$L" | awk '{print $2}')
if (( took_real >= 1 )); then
  [[ "$out" == *"of its 1 s limit"* ]] && echo "ok   the fixture override leaves the limit warning alone" || { echo "FAIL override silenced the limit line"; fail=1; }
else echo "SKIP limit-vs-override: this start took under 1 s"; fi
seed 10 10 10 10 10 10
BOOTUP_TIMEOUT_S=100000 run >/dev/null
n=$(wc -l < "$L" | tr -d ' ')
[ "$n" = 7 ] && echo "ok   every start writes its duration" || { echo "FAIL duration log has $n lines, want 7"; fail=1; }
last=$(tail -1 "$L")
[[ "$last" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}\ [0-9]+$ ]] && (( ${last##* } < 600 )) && echo "ok   the logged line is <time> <real seconds>" || { echo "FAIL logged line: $last"; fail=1; }
seed $(seq 1 401)
BOOTUP_TIMEOUT_S=100000 run >/dev/null
n=$(wc -l < "$L" | tr -d ' ')
[ "$n" = 200 ] && echo "ok   the log is trimmed to 200 past 400" || { echo "FAIL trim: $n lines, want 200"; fail=1; }
# a start killed at its limit (Windows instance 2026-12-11): its `started` line stays; the next start names it once
seed 10 10 10 10 10 10
grep -c ' started ' "$L" >/dev/null && echo "FAIL seed already holds a started line" && fail=1
BOOTUP_TIMEOUT_S=100000 run >/dev/null
grep -q ' started ' "$L" && { echo "FAIL a finished start left its started line"; fail=1; } || echo "ok   a finished start leaves no started line"
true & dead=$!; wait "$dead"   # a pid that is surely gone
echo "2026-12-10T13:15:00 started $dead" >> "$L"
out="$(BOOTUP_TIMEOUT_S=100000 run)"
[[ "$out" == *"1 earlier session start(s) never finished (last began 2026-12-10T13:15:00)"* ]] && echo "ok   an unfinished start is named" || { echo "FAIL unfinished start not named"; fail=1; }
grep -q "^2026-12-10T13:15:00 killed $dead\$" "$L" && echo "ok   ... and marked killed" || { echo "FAIL not marked killed: $(grep " $dead\$" "$L")"; fail=1; }
out="$(BOOTUP_TIMEOUT_S=100000 run)"
[[ "$out" == *"never finished"* ]] && { echo "FAIL a killed start named twice"; fail=1; } || echo "ok   ... and named only once"
# a start of another session that is still running (live pid) is neither named nor marked (Windows review of #983)
sleep 30 & live=$!
echo "2026-12-11T08:00:00 started $live" >> "$L"
out="$(BOOTUP_TIMEOUT_S=100000 run)"
[[ "$out" == *"never finished"* ]] && { echo "FAIL a live start named as never finished"; fail=1; } || echo "ok   a live start of another session is not named"
grep -q "^2026-12-11T08:00:00 started $live\$" "$L" && echo "ok   ... and stays started" || { echo "FAIL live start rewritten: $(grep " $live\$" "$L")"; fail=1; }
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
# release review 2.1.14 (#983): a second start appends while this one's completion rewrite is between its read and its
# mv - the hook seam runs exactly there. The append goes through the log's own lock (boot_append), so it waits and survives.
seed 10 10 10 10 10 10
BOOTUP_TIMEOUT_S=100000 BOOTUP_TEST_IN_REWRITE="boot_append '2026-12-12T09:00:00 started 424242' & sleep 0.5" run >/dev/null
# the append runs in the background of the start: the start's bash ends without waiting for it, so the line may land a
# moment after run() returns (red on a loaded macOS runner, train/next full run 2026-12-13) - poll, up to the lock's 2 s
for _ in $(seq 1 30); do grep -q "^2026-12-12T09:00:00 started 424242\$" "$L" && break; sleep 0.1; done
grep -q "^2026-12-12T09:00:00 started 424242\$" "$L" && echo "ok   a start appending during another's rewrite is not lost" || { echo "FAIL concurrent start line lost"; fail=1; }
[ -d "$L.lock" ] && { echo "FAIL the log lock stays after the run"; fail=1; } || echo "ok   no lock left behind"
[ "$fail" = 0 ] && echo "bootup-time-budget: all cases pass" || { echo "bootup-time-budget: FAILURES"; exit 1; }
