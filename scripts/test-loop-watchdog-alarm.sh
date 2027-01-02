#!/usr/bin/env bash
# covers: loop-watchdog
# Fixture: an alarm the watchdog raises outside a session reaches the operator (operator
# decision 2026-10-15: an issue in the instance's private repo, which GitHub mails) and the
# next session start (measured 2026-10-28: after `check` moved the state to .stale, `status
# --brief` said nothing). gh is a stub that records its arguments.
# Usage: bash scripts/test-loop-watchdog-alarm.sh   (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
W="$(cd "$(dirname "$0")" && pwd)/loop-watchdog.sh"
unset CLAUDE_CODE_SESSION_ID   # run from inside a session: the un-keyed cases mean a shell without an id
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
P="$T/brain"; mkdir -p "$P/.claude-state" "$P/.claude/rules"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$*\" >> \"$T/gh-calls\"" > "$T/gh"; chmod +x "$T/gh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
wd() { CLAUDE_PROJECT_DIR="$(native "$P")" LOOP_WATCHDOG_GH="$T/gh" LOOP_WATCHDOG_NO_NOTIFY=1 bash "$W" "$@" 2>&1; }
stale() { printf '%s\n' "$1" 30 "$(( $(date +%s) - 5400 ))" "$(( $(date +%s) - 7200 ))" 0 0 > "$P/.claude-state/loop-watchdog.state"; }

stale run-a; wd check >/dev/null
[ -f "$P/.claude-state/loop-watchdog.state.stale" ] && ok "check moves the silent run to .stale" || bad "no .stale after check"
[ -s "$T/gh-calls" ] && bad "an issue was opened without instance data: $(cat "$T/gh-calls")" || ok "no issue_repo: no issue opened"
out=$(wd status --brief); rc=$?
case "$out" in *"raised an alarm while no session watched: 'run-a'"*"disarm"*) ok "the next start reports the alarm that fired";; *) bad "start line: '$out'";; esac
[ "$rc" -eq 1 ] && ok "status --brief exits 1 on a fired alarm" || bad "rc=$rc"
out=$(wd disarm)
case "$out" in *"cleared the alarm of 'run-a'"*) ok "disarm clears the fired alarm";; *) bad "disarm: '$out'";; esac
[ -z "$(wd status --brief)" ] && ok "after disarm the start is silent" || bad "still reported after disarm"

# A limit inside the wake-up rhythm of a waiting session is lifted: silent for 61 minutes is a session that waits, 76 is an alarm.
out=$(wd arm run-w 30)
case "$out" in *"max 75 min silence, 30 is inside"*) ok "arm lifts a limit of 30 and says so";; *) bad "arm 30: '$out'";; esac
quiet() { { head -2 "$P/.claude-state/loop-watchdog.state"; echo "$(( $(date +%s) - $1 * 60 ))"; tail -3 "$P/.claude-state/loop-watchdog.state"; } > "$T/s" && cp "$T/s" "$P/.claude-state/loop-watchdog.state"; }
quiet 61; wd check >/dev/null
[ -f "$P/.claude-state/loop-watchdog.state" ] && ok "61 quiet minutes raise no alarm" || bad "alarm inside the wake-up rhythm"
quiet 76; wd check >/dev/null
[ -f "$P/.claude-state/loop-watchdog.state.stale" ] && ok "76 quiet minutes do" || bad "no alarm after 76 minutes"
wd disarm >/dev/null
case "$(wd arm run-x 120)" in *"max 120 min silence, NO"*) ok "a longer limit stays";; *) bad "arm 120 changed";; esac
wd disarm >/dev/null

printf '%s\n' '{"issue_repo": "owner/private-brain"}' > "$P/.claude/rules/loop-watchdog.json"
stale run-b; wd check >/dev/null
case "$(cat "$T/gh-calls" 2>/dev/null)" in *"issue create -R owner/private-brain --title loop-watchdog: Loop 'run-b'"*) ok "with issue_repo the alarm opens an issue there";; *) bad "gh calls: '$(cat "$T/gh-calls" 2>/dev/null)'";; esac
grep -q "issue opened in owner/private-brain" "$P/.claude-state/loop-watchdog.log" && ok "the opened issue is logged" || bad "no log line for the issue"
wd disarm >/dev/null

printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$T/gh"
stale run-c; wd check >/dev/null
grep -q "issue NOT opened in owner/private-brain: gh failed" "$P/.claude-state/loop-watchdog.log" && ok "a failed issue is logged, never silent" || bad "failed issue not logged"

# A run ending BLOCKED keeps the away-channel (coherence register 2026-11-02 P1-13): disarm --blocked opens the issue
# with the reason, a plain disarm opens none.
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$*\" >> \"$T/gh-calls\"" > "$T/gh"; chmod +x "$T/gh"
: > "$T/gh-calls"
wd arm run-d 30 >/dev/null; wd disarm --blocked "Windows check of PR 9 needs the workstation" >/dev/null
case "$(cat "$T/gh-calls")" in *"--title loop-watchdog: BLOCKED: run-d"*"needs the workstation"*) ok "disarm --blocked opens an issue with the reason";; *) bad "blocked gh: '$(cat "$T/gh-calls")'";; esac
[ ! -f "$P/.claude-state/loop-watchdog.state" ] && ok "disarm --blocked still ends the run" || bad "state left after disarm --blocked"
: > "$T/gh-calls"; wd arm run-e 30 >/dev/null; wd disarm >/dev/null
[ ! -s "$T/gh-calls" ] && ok "negative control: a plain disarm opens no issue" || bad "plain disarm opened: $(cat "$T/gh-calls")"
wd disarm --blocked "still no uplink" >/dev/null
case "$(cat "$T/gh-calls")" in *"BLOCKED: not armed"*"still no uplink"*) ok "disarm --blocked sends the reason with nothing armed too";; *) bad "unarmed blocked gh: '$(cat "$T/gh-calls")'";; esac

# The issue ends with its alarm (2026-12-23: three open issues of cleared or false alarms, nobody closed them).
rm -f "$P"/.claude-state/loop-watchdog*.state*
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$*\" >> \"$T/gh-calls\"" '[ "$2" != create ] || echo "https://github.com/owner/private-brain/issues/7"' > "$T/gh"
: > "$T/gh-calls"; stale run-f; wd check >/dev/null
grep -q 'issue close' "$T/gh-calls" && bad "closed while the alarm stands" || ok "a standing alarm keeps its issue open (control)"
wd disarm >/dev/null
[ "$(grep -c 'issue close https://github.com/owner/private-brain/issues/7 ' "$T/gh-calls")" = 1 ] && ok "clearing the alarm closes the issue it opened" || bad "gh: $(cat "$T/gh-calls")"
: > "$T/gh-calls"; stale run-g; wd check >/dev/null; wd arm run-g 30 >/dev/null
{ [ "$(grep -c 'issue close' "$T/gh-calls")" = 1 ] && [ ! -f "$P/.claude-state/loop-watchdog.state.stale" ]; } && ok "a session that arms again closes the false alarm" || bad "arm again: $(cat "$T/gh-calls")"
: > "$T/gh-calls"; wd disarm >/dev/null; wd arm run-h 30 >/dev/null; wd disarm >/dev/null
[ ! -s "$T/gh-calls" ] && ok "arm and disarm without an alarm call no gh (control)" || bad "gh called: $(cat "$T/gh-calls")"
printf '%s\n' '#!/usr/bin/env bash' '[ "$2" = create ] && { echo https://github.com/owner/private-brain/issues/8; exit 0; }; exit 1' > "$T/gh"
stale run-i; wd check >/dev/null; wd disarm >/dev/null; rc=$?
{ [ "$rc" -eq 0 ] && grep -q 'issue NOT closed: https://github.com/owner/private-brain/issues/8' "$P/.claude-state/loop-watchdog.log"; } && ok "a close that fails is logged and ends nothing" || bad "failed close: rc=$rc"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$*\" >> \"$T/gh-calls\"" > "$T/gh"

# One state per session (coherence register 2026-12-17): a command of one session leaves the other's guard alone, the
# scheduler's check alarms for each of them, and the start line names the command that clears exactly that one.
ST="$P/.claude-state"; S1=aaaa-1; S2=bbbb-2
as() { local s="$1"; shift; CLAUDE_CODE_SESSION_ID="$s" wd "$@"; }
old() { printf '%s\n' "$2" 30 "$(( $(date +%s) - 5400 ))" "$(( $(date +%s) - 7200 ))" 0 0 > "$ST/loop-watchdog$1.state"; }
names() { cat "$ST"/loop-watchdog*.state 2>/dev/null | grep -a run- | tr '\n' ' '; }
rm -f "$ST"/loop-watchdog*.state*; : > "$ST/loop-watchdog.log"; : > "$T/gh-calls"
as $S1 arm run-1 30 >/dev/null; as $S2 arm run-2 30 120 >/dev/null
[ "$(names)" = "run-1 run-2 " ] && ok "two sessions are armed side by side" || bad "armed: '$(names)'"
as $S1 disarm >/dev/null
[ "$(names)" = "run-2 " ] && ok "one session's disarm leaves the other armed" || bad "after disarm: '$(names)'"
as $S1 beat >/dev/null; as $S1 disarm >/dev/null
[ "$(names)" = "run-2 " ] && ok "a session with nothing armed touches no other session's state" || bad "after the second disarm: '$(names)'"
case "$(as $S2 beat)" in *"REST "*) ok "beat prints the remaining time of its own session";; *) bad "beat of session 2: '$(as $S2 beat)'";; esac
rm -f "$ST"/loop-watchdog*.state*
old .$S1 run-1; old .$S2 run-2; old "" run-old; as cccc-3 arm run-3 30 >/dev/null
wd check >/dev/null; rc=$?
[ "$(grep -ac 'issue create' "$T/gh-calls")" = 3 ] && [ "$rc" -eq 0 ] && ok "check alarms for every silent session, an old un-keyed file included" || bad "rc=$rc alarms: $(cat "$T/gh-calls")"
[ "$(names)" = "run-3 " ] && ok "the live session stays armed (control)" || bad "left armed: '$(names)'"
wd check >/dev/null
[ "$(grep -ac 'issue create' "$T/gh-calls")" = 3 ] && ok "a second check alarms no session twice (control)" || bad "spam: $(cat "$T/gh-calls")"
out=$(as dddd-4 status --brief); rc=$?
[ "$(printf '%s\n' "$out" | grep -ac 'raised an alarm')" = 3 ] && [ "$rc" -eq 1 ] && ok "the next start names each fired alarm" || bad "rc=$rc start: '$out'"
case "$out" in *"'run-1' (session $S1)"*"Loop 'run-1'"*"disarm --session $S1"*) ok "the line carries its own alarm and its own command";; *) bad "start line: '$out'";; esac
case "$out" in *"disarm --session -"*) ok "the un-keyed one is named with -";; *) bad "no un-keyed command: '$out'";; esac
as cccc-3 disarm --session $S1 >/dev/null; as cccc-3 disarm --session - >/dev/null
out=$(as cccc-3 status --brief)
case "$out" in *run-1*|*run-old*) bad "not cleared: '$out'";; *run-2*) [ "$(names)" = "run-3 " ] && ok "the named commands clear exactly those two, not the caller's own guard" || bad "own guard: '$(names)'";; *) bad "run-2 lost: '$out'";; esac
rm -f "$ST"/loop-watchdog*.state*
# A file an earlier version left: the session that armed it has no state of its own and still reaches it ...
old "" run-old; as $S1 beat >/dev/null
[ -z "$(wd status --brief)" ] && [ "$(names)" = "run-old " ] && ok "an old un-keyed state is still beaten by its session" || bad "old state: '$(wd status --brief)'"
# ... a session with its own state never does.
old "" run-old; as $S2 arm run-2 30 >/dev/null; as $S2 beat >/dev/null; as $S2 disarm >/dev/null
case "$(wd status --brief)" in *run-old*) ok "a session with its own state leaves the un-keyed one alone";; *) bad "un-keyed state touched: '$(names)'";; esac
rm -f "$ST"/loop-watchdog*.state*; : > "$T/gh-calls"
: > "$ST/loop-watchdog.aaaa-0.state"; old .$S2 run-2; wd check >/dev/null
case "$(cat "$T/gh-calls")" in *run-2*) ok "a torn state file does not hide the next session's alarm";; *) bad "torn: '$(cat "$T/gh-calls")'";; esac
rm -f "$ST"/loop-watchdog*.state*
# A launchd job may start the script with zsh, which ends on a glob without a match.
if command -v zsh >/dev/null 2>&1; then
  CLAUDE_PROJECT_DIR="$(native "$P")" zsh "$W" check >/dev/null 2>&1 && ok "zsh: check with nothing armed exits 0" || bad "zsh: check with nothing armed failed"
  : > "$T/gh-calls"; old .$S1 run-1; old .$S2 run-2
  CLAUDE_PROJECT_DIR="$(native "$P")" LOOP_WATCHDOG_GH="$T/gh" LOOP_WATCHDOG_NO_NOTIFY=1 zsh "$W" check >/dev/null 2>&1
  [ "$(grep -ac 'issue create' "$T/gh-calls")" = 2 ] && ok "zsh: check alarms for both sessions" || bad "zsh alarms: $(cat "$T/gh-calls")"
else echo "  SKIP zsh cases - no zsh here"; fi

echo
[ "$fail" -eq 0 ] && echo "loop-watchdog-alarm: all cases pass" || echo "loop-watchdog-alarm: FAILURES"
exit "$fail"
