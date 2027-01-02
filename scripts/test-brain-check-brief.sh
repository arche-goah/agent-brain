#!/usr/bin/env bash
# Fixture test for brain-check.sh --brief, the failure rendering: the failing check is NAMED,
# a Python traceback inside a fixture's output is dropped (frames and caret lines), the
# cache key of a reused verdict is dropped, and ordinary detail lines survive untouched.
# Measured 2026-10-11 on a Windows brain: the session start showed "(reused: … key …)" and
# then only "~~~~^^^^" — the name of the failing check never reached the operator.
# Usage: bash scripts/test-brain-check-brief.sh (exit 0 = pass)
set -u
S="$(cd "$(dirname "$0")" && pwd)/brain-check.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/brain"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }

# The line of a served result comes from cached-verdict.sh itself: typed here, a changed writer stayed unnoticed while the real
# stamp fell back to now (review of #1290).
served() { # $1 age in seconds, $2 key asked for (another than the stored one: "previous result"), $3 "locked": another session measures
  local V="$T/verdict" n=0; rm -rf "$V"; mkdir "$V"
  [ "${3:-}" != locked ] || { mkdir "$V/verdict-x.lock"; echo $$ > "$V/verdict-x.lock/pid"; echo other > "$V/verdict-x.lock/token"; }
  echo "9975d4ba34f4|$(( $(date +%s) - $1 ))|1" > "$V/verdict-x.meta"
  CACHED_VERDICT_STATE="$V" bash "$(dirname "$S")/cached-verdict.sh" x --key "$2" --background-on-miss -- true
  while [ "${3:-}" != locked ] && [ -d "$V/verdict-x.lock" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done   # its run in the background ends first
}
PREV="$(served 1140 new)"
case "$PREV" in *$'\n'*|'') bad "cached-verdict.sh served no single line: '$PREV'";; *) ok "cached-verdict.sh serves its line";; esac

cat > "$T/self.txt" <<EOF
brain self-test — /x/brain

fixtures (effect proof):
  ok  test-absence-gate
  !!  brain-selftest-test FAILED
          OK   a declared hand tool is not executed
          FAIL the hand tool was skipped without saying so — silence is not a report
          Traceback (most recent call last):
            File "/x/brain/core/scripts/thing.py", line 3, in <module>
              main()
              ~~~~^^
          ~~~~~~~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
$PREV
SELF-TEST: FAILURE — something with a proof failed it
EOF
out=$(CLAUDE_PROJECT_DIR="$(native "$T/brain")" BRAIN_CHECK_STUB_SELF="$(native "$T/self.txt")" BRAIN_CHECK_STUB_RC=1 bash "$S" --brief 2>&1)

case "$out" in *'!! brain-check: needs a look'*) ok "red is announced";; *) bad "no announcement: '$out'";; esac
case "$out" in *'brain-selftest-test FAILED'*) ok "the failing check is named";; *) bad "check not named: '$out'";; esac
case "$out" in *'FAIL the hand tool was skipped'*) ok "the FAIL detail line survives";; *) bad "detail line lost: '$out'";; esac
case "$out" in *'^^^'*) bad "caret line leaked: '$out'";; *) ok "caret lines are dropped";; esac
case "$out" in *'File "'*|*'Traceback'*) bad "traceback frame leaked: '$out'";; *) ok "traceback frames are dropped";; esac
case "$out" in *'(reused: '*) ok "the reused-verdict note survives";; *) bad "reused note lost: '$out'";; esac
case "$out" in *'key 9975'*) bad "cache key leaked: '$out'";; *) ok "the cache key is dropped";; esac

# negative control: the unfiltered shape (the old grep alone) DOES leak the caret line
old=$(grep -aE '^  !!|^        |^   \(reused:|FAILURE' "$T/self.txt")
case "$old" in *'^^^'*) ok "control: the old rendering leaks the caret line";; *) bad "control did not leak";; esac

# --cached (the session start): first start says the run is in the background and returns at once;
# the background run leaves the brief result, which the next start prints with its time.
C="$T/cached"; mkdir -p "$C"
cached() { CLAUDE_PROJECT_DIR="$(native "$C")" BRAIN_CHECK_STUB_SELF="$(native "$T/self.txt")" BRAIN_CHECK_STUB_RC=1 bash "$S" --cached 2>&1; }
t0=$(date +%s); first=$(cached); t1=$(date +%s)
case "$first" in *'first run measuring in the background'*) ok "--cached: a first start says the run is in the background";; *) bad "--cached first: '$first'";; esac
[ $((t1 - t0)) -le 2 ] && ok "--cached returns at once" || bad "--cached took $((t1 - t0)) s"
n=0; while [ ! -s "$C/.claude-state/brain-check.brief" ] && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n + 1)); done
[ -s "$C/.claude-state/brain-check.brief" ] && ok "--cached: the background run leaves its result" || bad "no background result"
# Wait for COMPLETION, not for absence (Windows review of #379): on a slow process start "no temporary file yet"
# and "the run is finished" look the same, so the check waits until the result file is newer than a marker.
touch "$C/marker"; sleep 1
second=$(cached)
case "$second" in *'brain-selftest-test FAILED'*) ok "--cached: the next start shows the stored result";; *) bad "--cached second: '$second'";; esac
case "$second" in *'(brain-check: result of '*) ok "--cached: the stored result says when it was measured";; *) bad "no time note: '$second'";; esac
n=0; while ! [ "$C/.claude-state/brain-check.brief" -nt "$C/marker" ] && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n + 1)); done
[ "$C/.claude-state/brain-check.brief" -nt "$C/marker" ] && ok "--cached: the second background run finished" || bad "second background run never finished"
ls "$C/.claude-state/brain-check.brief."* >/dev/null 2>&1 && bad "a temporary result file was left behind" || ok "--cached: no temporary file left behind"
[ -s "$C/.claude-state/brain-check.stamp.epoch" ] && ok "--cached: the run stores its time as a number" || bad "no epoch stamp"

# the stored text is a result measured 19 minutes ago: the stamp is that time, not now (2026-12-23)
age=$(( $(date +%s) - $(cat "$C/.claude-state/brain-check.stamp.epoch") ))
[ "$age" -ge 1140 ] && [ "$age" -lt 1300 ] && ok "a served previous result keeps the time it was measured" || bad "stamp is ${age}s old, want about 1140"
# every unit cached-verdict.sh writes (human_age), and an age nobody can read: that one is no "now" (review of #1288)
aged() { # $1 name, $2 the reused line, $3 want: seconds, or "none"
  local A="$T/aged" got; rm -rf "$A"; mkdir -p "$A/.claude-state"; echo old > "$A/.claude-state/brain-check.stamp"; echo 1 > "$A/.claude-state/brain-check.stamp.epoch"
  { grep -v '(reused:' "$T/self.txt"; printf '%s\n' "$2"; } > "$T/aged.txt"
  CLAUDE_PROJECT_DIR="$(native "$A")" BRAIN_CHECK_STUB_SELF="$(native "$T/aged.txt")" bash "$S" --brief >/dev/null 2>&1
  if [ -f "$A/.claude-state/brain-check.stamp.epoch" ]; then got=$(( $(date +%s) - $(cat "$A/.claude-state/brain-check.stamp.epoch") )); else got=none; fi
  if [ "$3" = none ]; then [ "$got" = none ] && [ ! -e "$A/.claude-state/brain-check.stamp" ]
  else [ "$got" != none ] && [ "$got" -ge "$3" ] && [ "$got" -lt $(($3 + 60)) ]; fi && ok "age: $1" || bad "age: $1: got $got, want $3"
}
for s in 45 1140 25200 259200; do aged "$s seconds, as cached-verdict.sh writes it" "$(served "$s" new)" "$s"; done
aged "19 minutes, while another session measures" "$(served 1140 new locked)" 1140
for odd in -30s abc 2d h ""; do aged "'$odd' is not readable: no stamp" "$(printf '%s\n' "$PREV" | sed "s/ 19m / $odd /")" none; done
aged "the same words in a suite's own output count for nothing" "        $PREV" 0
U="$T/unchanged"; mkdir -p "$U"
{ grep -v '(reused:' "$T/self.txt"; served 1140 9975d4ba34f4; } > "$T/same.txt"
CLAUDE_PROJECT_DIR="$(native "$U")" BRAIN_CHECK_STUB_SELF="$(native "$T/same.txt")" bash "$S" --brief >/dev/null 2>&1
age=$(( $(date +%s) - $(cat "$U/.claude-state/brain-check.stamp.epoch") ))
[ "$age" -lt 60 ] && ok "control: an unchanged verdict holds as of now" || bad "unchanged: stamp is ${age}s old"
[ "$(cut -c1-13 "$U/.claude-state/brain-check.stamp")" = "$(date '+%Y-%m-%d %H')" ] && ok "the readable stamp is written too" || bad "stamp: $(cat "$U/.claude-state/brain-check.stamp")"

# a full run by hand is a result too: the next start shows IT, not the older red under the new time (2026-12-27)
H="$T/byhand"; mkdir -p "$H/.claude-state"; echo "!! brain-check: needs a look (yesterday)" > "$H/.claude-state/brain-check.brief"
printf 'fixtures (effect proof):\n  ok  test-one\n\nSELF-TEST: everything that has a proof passed it\n' > "$T/green.txt"
full=$(CLAUDE_PROJECT_DIR="$(native "$H")" BRAIN_CHECK_STUB_SELF="$(native "$T/green.txt")" BRAIN_CHECK_STUB_RC=0 bash "$S" 2>&1)
case "$full" in *'SELF-TEST: everything'*) ok "a run by hand prints the full output";; *) bad "full output: '$full'";; esac
shown=$(BRAIN_CHECK_NO_RUN=1 CLAUDE_PROJECT_DIR="$(native "$H")" bash "$S" --cached 2>&1)
case "$shown" in *yesterday*) bad "a run by hand left the old result standing: '$shown'";; *'machinery ok'*'1 fixture(s) green'*) ok "a run by hand is what the next start shows";; *) bad "after a run by hand: '$shown'";; esac

# BRAIN_CHECK_NO_RUN (a compaction, session-bootup.sh): the stored result is shown and no run starts
touch "$C/marker2"; sleep 1
out=$(BRAIN_CHECK_NO_RUN=1 cached)
case "$out" in *'brain-selftest-test FAILED'*'no new run started'*) ok "--cached without a run: the stored result, and that no run started";; *) bad "no-run: '$out'";; esac
sleep 2
[ "$C/.claude-state/brain-check.brief" -nt "$C/marker2" ] && bad "a run started although none was asked for" || ok "--cached without a run: nothing measured in the background"
N="$T/norun"; mkdir -p "$N"
out=$(BRAIN_CHECK_NO_RUN=1 CLAUDE_PROJECT_DIR="$(native "$N")" BRAIN_CHECK_STUB_SELF="$(native "$T/self.txt")" bash "$S" --cached 2>&1)
[ -z "$out" ] && ok "--cached without a run and without a result says nothing" || bad "no-run, no result: '$out'"

# A commit after the stored result (2026-10-28: a self-test red at 12:44, fixed at 13:00, still
# read FAILURE at the 13:48 start): the reused result says that commits came after it.
G="$T/cachedgit"; mkdir -p "$G/.claude-state"
cp "$C/.claude-state/brain-check.brief" "$G/.claude-state/"
date '+%Y-%m-%d %H:%M' > "$G/.claude-state/brain-check.stamp"
echo $(( $(date +%s) - 100 )) > "$G/.claude-state/brain-check.stamp.epoch"
git -C "$G" init -q; printf x > "$G/f"; git -C "$G" add f
git -C "$G" -c user.email=t@t -c user.name=t commit -qm fix
gcached() { BRAIN_CHECK_NO_RUN=1 CLAUDE_PROJECT_DIR="$(native "$G")" BRAIN_CHECK_STUB_SELF="$(native "$T/self.txt")" BRAIN_CHECK_STUB_RC=1 bash "$S" --cached 2>&1; }
out=$(gcached)
case "$out" in *'1 commit(s) since that result'*) ok "--cached: a commit after the result is named";; *) bad "newer commit not named: '$out'";; esac
echo $(( $(date +%s) + 100 )) > "$G/.claude-state/brain-check.stamp.epoch"
out=$(gcached)
case "$out" in *'since that result'*) bad "named commits although none is newer: '$out'";; *) ok "--cached: no note when nothing is newer";; esac

# the guard suites of a start outside the core do not overwrite a red full run made by hand (deep read of #1365)
G="$T/gbrain"; mkdir -p "$G"; printf 'fixtures (effect proof):\n  !!  test-zz FAILED\n\nFAILURE\n' > "$T/red.txt"; printf 'fixtures (effect proof):\n  ok  test-a\n\nOK\n' > "$T/green.txt"
bc() { ( cd "$G" && CLAUDE_PROJECT_DIR="$(native "$G")" BRAIN_CHECK_STUB_SELF="$(native "$T/$1.txt")" BRAIN_CHECK_STUB_RC="$2" BRAIN_SELFTEST_SET="$3" bash "$S" --brief "$(native "$G")" >/dev/null 2>&1; cat "$G/.claude-state/brain-check.brief" ); }
bc red 1 "" >/dev/null
case "$(bc green 0 guards)" in *"test-zz FAILED"*) ok "a red full run stays behind green guard suites";; *) bad "the red full run was overwritten by the guard suites";; esac
case "$(bc green 0 "")" in *"test-zz"*) bad "a green full run does not clear the red";; *"fixture(s) green,"*) ok "a green full run clears it";; *) bad "no brief after the full run";; esac
case "$(bc green 0 guards)" in *"green (guards only)"*) ok "the brief says that only the guard suites ran";; *) bad "the brief does not name the set";; esac
case "$(bc red 1 guards)" in *"test-zz FAILED"*) ok "a red guard suite is stored";; *) bad "a red guard suite is lost";; esac
printf 'fixtures (effect proof):\n  ok  test-zz\n\nOK\n' > "$T/zz-green.txt"
bc red 1 "" >/dev/null; bc red 1 guards >/dev/null
case "$(bc green 0 guards)" in *"test-zz FAILED"*) ok "a red guard run in between does not lose it";; *) bad "the red full run is lost after a red guard run";; esac
case "$(bc zz-green 0 guards)" in *"test-zz FAILED"*) bad "a repaired check is still called red";; *) ok "a check this run measured green is no longer called red";; esac

[ "$fail" = 0 ] && echo "brain-check-brief: all checks passed" || echo "brain-check-brief: FAILURES"
exit "$fail"
