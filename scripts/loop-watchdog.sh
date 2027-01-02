#!/bin/bash
# loop-watchdog.sh — external heartbeat guard for autonomous Claude loops (F9).
# Problem (memory autonomous-means-never-stop + SOTA research): ScheduleWakeup
# lives IN the session — if the session dies, the wakeup dies silently. This
# watchdog runs outside (launchd) and reports when a loop marked "running" stops
# writing its heartbeat.
#
# Contract (deliberately simple, file-based like the rig):
#   Loop on:    scripts/loop-watchdog.sh arm "<name>" <max-silence-minutes>   (at least MIN_SILENCE)
#   Heartbeat:  scripts/loop-watchdog.sh beat      (on every loop step)
#   Loop off:   scripts/loop-watchdog.sh disarm
#   BLOCKED:    scripts/loop-watchdog.sh disarm --blocked "<reason>"   (the reason goes out on the alarm channel)
#   Check:      scripts/loop-watchdog.sh check     (launchd, every 5 min)
#   Start:      scripts/loop-watchdog.sh status --brief   (session-bootup: one line + exit 1
#               when an armed state is stale, silent otherwise)
# State: .claude-state/loop-watchdog.<session id>.state (not in git), one per session: until 2026-12-17 one file
#   served them all, so one session's turn end could beat or end another's guard. The session is
#   CLAUDE_CODE_SESSION_ID, or `--session <id>` right after the command (`-` = the state without an id). Without an id
#   (a terminal, an older harness, a file of an earlier version) it is .claude-state/loop-watchdog.state; a command
#   typed in a session that has no state of its own acts on that one. `check` and `status --brief` read every state.
set -euo pipefail
# The state lives in the BRAIN, not in the directory above this script: mounted as the
# submodule `core/`, that parent is core/ itself (measured 2026-10-11 for the watchers).
. "$(cd "$(dirname "$0")" && pwd)/project-dir.sh"
STATE_DIR="$(resolve_project_dir "$(cd "$(dirname "$0")" && pwd)")/.claude-state"
CMD="${1:-check}"; [ "$#" -eq 0 ] || shift
state_of() { printf '%s' "$STATE_DIR/loop-watchdog${1:+.$1}.state"; }
if [ "${1:-}" = "--session" ]; then
  SID="${2:?--session needs an id, or - for the state without one}"; shift 2
  if [ "$SID" = "-" ]; then SID=""; fi
  SID="${SID//[^A-Za-z0-9_-]/_}"
else
  SID="${CLAUDE_CODE_SESSION_ID:-}"; SID="${SID//[^A-Za-z0-9_-]/_}"
  own="$(state_of "$SID")"; bare="$(state_of "")"
  if [ "$CMD" != arm ] && [ ! -f "$own" ] && [ ! -f "$own.stale" ] && { [ -f "$bare" ] || [ -f "$bare.stale" ]; }; then SID=""; fi
fi
STATE="$(state_of "$SID")"
# A waiting session beats only when something wakes it: a Monitor ends after at most 30 minutes, a ScheduleWakeup comes after
# at most 60. A limit inside that rhythm calls a living session dead (2027-01-02, macOS instance: limit 30, the wake-up came
# at 30 minutes and some seconds, the operator got a mail). So `arm` lifts a shorter limit to the longest wake-up plus 15.
MIN_SILENCE=75
# Point SID, STATE and LABEL at one state file (the loops of `check` and `status --brief`).
use_state() {
  STATE="$1"; SID="${1##*/loop-watchdog}"; SID="${SID%.state}"; SID="${SID#.}"
  LABEL="${SID:+ (session $SID)}"
}
mkdir -p "$STATE_DIR"
# A scheduler may start this file with zsh, where a glob without a match ends the script.
if [ -n "${ZSH_VERSION:-}" ]; then setopt nonomatch; fi

notify() {  # macOS notification + log; Telegram deliberately NOT wired (rig chain stays separate)
  # A fixture must not put a notification on the operator's screen (LOOP_WATCHDOG_NO_NOTIFY).
  [ -n "${LOOP_WATCHDOG_NO_NOTIFY:-}" ] || osascript -e "display notification \"$1\" with title \"Claude Loop-Watchdog\"" 2>/dev/null || true
  echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$STATE_DIR/loop-watchdog.log"
  issue_alarm "$1"
}

# An alarm outside a session reaches the operator only through a channel they read away from
# the machine. A desktop notification is not one: the operator decided (2026-10-15, macOS
# instance) on an issue in the instance's private repo, which GitHub mails. Instance data:
# .claude/rules/loop-watchdog.json {"issue_repo": "<owner>/<repo>"}; without it nothing is
# opened. launchd starts this script without the shell's PATH, so gh is also looked for at the
# usual install places. Every outcome is a log line — a failed issue is never silent.
# An alarm that was cleared, or whose session armed again, is answered: its issue is closed with it. Until 2026-12-23 it
# stayed open for the operator (macOS instance: three open issues, one from a hand probe, none needing anybody).
ISSUE_URL=""
find_gh() {
  local gh c
  if [ -n "${LOOP_WATCHDOG_GH:-}" ]; then printf '%s' "$LOOP_WATCHDOG_GH"; return 0; fi
  gh=$(command -v gh 2>/dev/null || true)
  for c in /opt/homebrew/bin/gh /usr/local/bin/gh /usr/bin/gh; do
    [ -z "$gh" ] && [ -x "$c" ] && gh="$c"
  done
  printf '%s' "$gh"
}
raised() {  # the alarm is out: the state becomes .stale (only ONE notification, no spam) and keeps its issue
  mv "$STATE" "$STATE.stale"
  [ -z "$ISSUE_URL" ] || printf 'issue %s\n' "$ISSUE_URL" >> "$STATE.stale"
}
drop_stale() {
  [ -f "$STATE.stale" ] || return 0
  local url gh
  url=$(sed -n 's/^issue //p' "$STATE.stale" | tail -1)
  rm -f "$STATE.stale"
  [ -n "$url" ] || return 0
  gh=$(find_gh)
  if [ -n "$gh" ] && "$gh" issue close "$url" --comment "Cleared: the watchdog state was disarmed, or its session is working again." \
      >> "$STATE_DIR/loop-watchdog.log" 2>&1; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') issue closed: $url" >> "$STATE_DIR/loop-watchdog.log"
  else
    echo "$(date '+%Y-%m-%d %H:%M:%S') issue NOT closed: $url" >> "$STATE_DIR/loop-watchdog.log"
  fi
}
issue_alarm() {  # $1 title, $2 optional body; ISSUE_URL = the issue it opened, or empty
  local cfg repo gh out body="${2:-Raised by core/scripts/loop-watchdog.sh check at $(date '+%Y-%m-%d %H:%M'): the session that armed the loop stopped writing its heartbeat. The next session start reports it as well and names the command that clears it.}"
  ISSUE_URL=""
  cfg="$(dirname "$STATE_DIR")/.claude/rules/loop-watchdog.json"
  [ -f "$cfg" ] || return 0
  repo=$(sed -n 's/.*"issue_repo"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$cfg" | head -1)
  [ -n "$repo" ] || return 0
  gh=$(find_gh)
  if [ -z "$gh" ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') issue NOT opened in $repo: gh not found (PATH and the usual places)" >> "$STATE_DIR/loop-watchdog.log"
    return 0
  fi
  if out=$("$gh" issue create -R "$repo" --title "loop-watchdog: $1" --body "$body" 2>&1); then
    printf '%s\n' "$out" >> "$STATE_DIR/loop-watchdog.log"
    ISSUE_URL=$(printf '%s\n' "$out" | tr -d '\r' | grep -aoE 'https://[^ ]+/issues/[0-9]+' | tail -1 || true)   # CHECK-OK: no address in gh's answer = nothing to close later
    echo "$(date '+%Y-%m-%d %H:%M:%S') issue opened in $repo" >> "$STATE_DIR/loop-watchdog.log"
  else
    printf '%s\n' "$out" >> "$STATE_DIR/loop-watchdog.log"
    echo "$(date '+%Y-%m-%d %H:%M:%S') issue NOT opened in $repo: gh failed (line above)" >> "$STATE_DIR/loop-watchdog.log"
  fi
}

hm() {  # epoch -> HH:MM. `date -r` means TWO things: BSD takes seconds, GNU takes a FILE
        # (--reference) — on GNU every epoch failed with "No such file" (measured on
        # Git Bash 2026-08-08, PR #27 thread), and under `set -e` above that ended
        # every arm/beat/disarm call. Hence both forms, GNU fallback `-d @<epoch>`.
  date -r "$1" '+%H:%M' 2>/dev/null || date -d "@$1" '+%H:%M' 2>/dev/null || echo '??:??'
}

# State lines: 1=name 2=max-silence-min 3=last-beat-ts 4=start-ts 5=deadline-ts(0=open)
#              6=core-done (0/1)
# Lines 4/5 were added 2026-08-02: until then the watchdog had NO idea how long a run
# was supposed to last — so "2h autonomous" could end after 54 min without anything
# firing. Line 6 (operator directive 2026-08-02): the DURATION IS A MINIMUM, NOT A CAP.
# As long as the CORE TASK is still running, overrunning it is correct and must not
# trigger an alarm — the deadline alarm only fires once the core has been reported
# DONE and is still running anyway.
case "$CMD" in
  arm)
    drop_stale
    dur="${3:-0}"                      # minimum runtime in minutes, 0 = no deadline
    max="${2:-$MIN_SILENCE}"; raised_from=""
    if [ "$max" -lt "$MIN_SILENCE" ] 2>/dev/null; then raised_from=", ${max} is inside the wake-up rhythm of a waiting session"; max=$MIN_SILENCE; fi
    now=$(date +%s)
    dl=0; [ "$dur" -gt 0 ] 2>/dev/null && dl=$(( now + dur * 60 ))
    printf '%s\n%s\n%s\n%s\n%s\n%s\n' "${1:?name missing}" "$max" "$now" "$now" "$dl" "0" > "$STATE"
    if [ "$dl" -gt 0 ]; then
      echo "armed: ${1} (max ${max} min silence${raised_from}, runtime ${dur} min, end $(hm "$dl"))"
    else
      echo "armed: ${1} (max ${max} min silence${raised_from}, NO deadline)"
    fi ;;
  beat)
    [ -f "$STATE" ] || { echo "no armed loop — beat ignored"; exit 0; }
    cd_flag=$(sed -n 6p "$STATE" 2>/dev/null || echo 0); cd_flag=${cd_flag:-0}
    { head -2 "$STATE"; date +%s; sed -n '4p;5p' "$STATE"; echo "$cd_flag"; } > "$STATE.tmp" \
      && mv "$STATE.tmp" "$STATE"
    "$0" remaining --session "${SID:--}" ;;
  core-done)
    # Marks: the CORE TASK is done. Only from now on is the deadline binding
    # (before that, overrunning is correct, see header). After this: remaining
    # time -> reserve pool.
    [ -f "$STATE" ] || { echo "no loop armed"; exit 0; }
    { head -5 "$STATE"; echo "1"; } > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
    echo "core task marked DONE"
    "$0" remaining --session "${SID:--}" ;;
  remaining)
    # IMPORTANT for the autonomous run: query after EVERY work step and only stop
    # once this reads 0 — not once the task list merely looks empty.
    [ -f "$STATE" ] || { echo "no loop armed"; exit 0; }
    dl=$(sed -n 5p "$STATE" 2>/dev/null || echo 0); dl=${dl:-0}
    start=$(sed -n 4p "$STATE" 2>/dev/null || echo 0); start=${start:-0}
    el=$(( ( $(date +%s) - start ) / 60 ))
    cd_flag=$(sed -n 6p "$STATE" 2>/dev/null || echo 0); cd_flag=${cd_flag:-0}
    core=$([ "$cd_flag" = "1" ] && echo "core DONE" || echo "core RUNNING")
    if [ "$dl" -le 0 ]; then
      echo "runtime ${el} min, no minimum time — end = once the tasks are through (${core})"
      exit 0
    fi
    rem=$(( ( dl - $(date +%s) ) / 60 ))
    [ "$rem" -lt 0 ] && rem=0
    echo "runtime ${el} min, REST ${rem} min until minimum time (end $(hm "$dl")), ${core}"
    # note '|| true': under 'set -e' a false [ ] would end the whole call with exit 1 —
    # and with it every 'beat' that calls remaining (found in self-test)
    { [ "$rem" -eq 0 ] && [ "$cd_flag" = "1" ] \
        && echo "-> MINIMUM TIME REACHED + CORE DONE: wrap up and disarm"; } || true
    { [ "$rem" -eq 0 ] && [ "$cd_flag" != "1" ] \
        && echo "-> minimum time reached, but CORE STILL OPEN: KEEP WORKING (duration is a floor, not a ceiling)"; } || true ;;
  disarm)
    # `disarm --blocked "<reason>"`: a run that ends BLOCKED while nobody watches switched its only away-channel
    # off with a plain disarm (coherence register 2026-11-02 P1-13, fifth round after KS-110). The reason goes out
    # on the alarm channel first, then the run ends as usual. It goes out with nothing armed too: after a first
    # BLOCKED end nothing is armed until the next working turn ends, and that turn may itself end BLOCKED.
    if [ "${1:-}" = "--blocked" ]; then
      reason="${2:-no reason given}"; name="not armed"
      if [ -f "$STATE" ]; then name=$(sed -n 1p "$STATE"); fi
      echo "$(date '+%Y-%m-%d %H:%M:%S') loop '$name' ended BLOCKED: $reason" >> "$STATE_DIR/loop-watchdog.log"
      issue_alarm "BLOCKED: $name" "The autonomous run '$name' ended BLOCKED at $(date '+%Y-%m-%d %H:%M'): $reason. It needs a hand step or a decision; the next session start lists the open items."
    fi
    if [ -f "$STATE" ]; then
      start=$(sed -n 4p "$STATE" 2>/dev/null || echo 0); start=${start:-0}
      name=$(sed -n 1p "$STATE")
      if [ "$start" -gt 0 ]; then
        el=$(( ( $(date +%s) - start ) / 60 ))
        # the TIME PROOF: measured runtime, not estimated (lesson 2026-08-02)
        echo "disarmed: '$name' ran $(hm "$start") -> $(date '+%H:%M') = ${el} min"
        echo "$(date '+%Y-%m-%d %H:%M:%S') loop '$name' ended after ${el} min" >> "$STATE_DIR/loop-watchdog.log"
      else echo "disarmed"; fi
      rm -f "$STATE"
    elif [ -f "$STATE.stale" ]; then
      echo "cleared the alarm of '$(sed -n 1p "$STATE.stale")'"
    else echo "no loop armed"; fi
    drop_stale ;;
  check)
   for f in "$STATE_DIR"/loop-watchdog*.state; do
    [ -f "$f" ] || continue
    use_state "$f"
    name=$(sed -n 1p "$STATE"); maxmin=$(sed -n 2p "$STATE"); last=$(sed -n 3p "$STATE")
    dl=$(sed -n 5p "$STATE" 2>/dev/null || echo 0); dl=${dl:-0}
    # a torn state file alarms (silent since 0); it must not end the loop before the other sessions are read
    last=${last:-0}; maxmin=${maxmin:-30}
    silent=$(( ( $(date +%s) - last ) / 60 ))
    if [ "$silent" -ge "$maxmin" ]; then
      notify "Loop '$name'$LABEL silent for ${silent} min (limit ${maxmin}) — session presumably dead."
      raised
    elif [ "$dl" -gt 0 ] && [ "$(date +%s)" -ge "$dl" ] \
         && [ "$(sed -n 6p "$STATE" 2>/dev/null || echo 0)" = "1" ]; then
      # second alarm class: minimum time up, CORE reported DONE — and still running
      # anyway. With an OPEN core, overrunning is correct and deliberately stays quiet.
      notify "Loop '$name'${LABEL}: minimum time up and core done, but still running — check."
      raised
    fi
   done ;;
  status)
    if [ "${1:-}" = "--brief" ]; then
      # Session-start form (measured 2026-10-12: a crashed autonomous run leaves the state
      # file "armed", and without the instance's scheduler nothing ever says so). Same two
      # alarm classes as `check`, without notification or rename: silent (exit 0) when no
      # loop is armed or the last beat is within its own limit — a live run in a parallel
      # session is not a finding; ONE line per state and exit 1 when the beat is older than the limit,
      # or the deadline passed with the core reported done (an open core may overrun, see
      # header). The caller prints the line as is.
      # An alarm `check` already raised moved the state to .stale — without this line the next
      # start said nothing about it (measured 2026-10-28 on the macOS instance: the bootup read
      # only the armed state, so the alarm that fired was the one case it never reported).
     # The line names the state's own session: a plain disarm of the reading session would end ITS guard.
     found=0
     for f in "$STATE_DIR"/loop-watchdog*.state "$STATE_DIR"/loop-watchdog*.state.stale; do
      [ -f "$f" ] || continue
      use_state "${f%.stale}"
      if [ "$f" != "$STATE" ]; then
        [ ! -f "$STATE" ] || continue   # armed again since: the armed state speaks for this session
        name=$(sed -n 1p "$f"); found=1
        echo "!! loop-watchdog raised an alarm while no session watched: '$name'$LABEL — $(grep -aF "Loop '$name'$LABEL" "$STATE_DIR/loop-watchdog.log" 2>/dev/null | tail -1 | cut -c1-200); read loop-watchdog.log, then clear it: core/scripts/loop-watchdog.sh disarm --session ${SID:--}"
        continue
      fi
      name=$(sed -n 1p "$STATE"); maxmin=$(sed -n 2p "$STATE"); last=$(sed -n 3p "$STATE")
      dl=$(sed -n 5p "$STATE" 2>/dev/null || echo 0); dl=${dl:-0}
      cd_flag=$(sed -n 6p "$STATE" 2>/dev/null || echo 0); cd_flag=${cd_flag:-0}
      now=$(date +%s); silent=$(( ( now - last ) / 60 ))
      dl_txt="no deadline"
      if [ "$dl" -gt 0 ]; then
        if [ "$now" -ge "$dl" ]; then dl_txt="deadline $(hm "$dl") PASSED"; else dl_txt="deadline $(hm "$dl") open"; fi
      fi
      stale=0
      [ "$silent" -ge "$maxmin" ] && stale=1
      [ "$dl" -gt 0 ] && [ "$now" -ge "$dl" ] && [ "$cd_flag" = "1" ] && stale=1
      [ "$stale" -eq 1 ] || continue
      found=1
      echo "!! loop-watchdog still armed: '$name'$LABEL, last beat ${silent} min ago (limit ${maxmin} min), ${dl_txt} — an earlier autonomous run never disarmed it; if no such run is live, run: core/scripts/loop-watchdog.sh disarm --session ${SID:--}"
     done
     exit "$found"
    fi
    if [ -f "$STATE" ]; then
      echo "armed: $(sed -n 1p "$STATE"), last beat $(( ( $(date +%s) - $(sed -n 3p "$STATE") ) / 60 )) min ago"
      "$0" remaining --session "${SID:--}"
    else echo "no loop armed"; fi ;;
  *) echo "usage: $0 {arm <name> <max-silence-min> [runtime-min]|beat|remaining|disarm [--blocked <reason>]|check|status [--brief]} (--session <id|-> after the command)"; exit 2 ;;
esac
