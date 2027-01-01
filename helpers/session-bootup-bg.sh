#!/usr/bin/env bash
# session-bootup-bg.sh — the session start report built in the background, so the operator's first message is not held.
#
# WHY (measured on a macOS instance): as a SessionStart hook the report held the first input until it was done - 162
# starts 2026-12-06 to 12-26: median 49 s, p90 88 s, at most 259 s, while the first prompt came 2 s after the start.
# Default since 2026-12-26 (operator decision after that evaluation); `.claude/rules/bootup-background.json`
# {"enabled": false} takes the old way, {"enabled": true} the background in any case. Which way a start takes is decided
# in ONE place, helpers/session-bootup.sh (bg_wanted).
#
#   start    (SessionStart; payload on stdin)  starts session-bootup.sh detached with the same payload, its output into
#            .claude-state/bootup-bg/<session>.out, returns at once with one line saying the report is on its way.
#            Exit 1 without a word when there is no session id or no writable state folder: the caller takes the old way.
#   deliver  (UserPromptSubmit, hooks/hooks.json; payload on stdin)  once per session: prints the finished report as this
#            prompt's context; not finished yet = one line naming `fetch`, silent while a fetch is running. It does not
#            wait (BOOTUP_BG_WAIT, default 0): 224 of 230 waits of 3 s ended without a report (same 162 starts).
#   fetch <session>  the AI's own way to the report: waits up to BOOTUP_BG_FETCH_WAIT seconds (default 600) for it and
#            prints it. The operator never sends a message only to carry the report in (incident 2026-12-18). A child
#            that is GONE without a report (killed with its hook - the open question on Windows) is not waited for:
#            fetch builds the report itself, says so, and records it.
# A build is stopped after BOOTUP_BG_LIMIT seconds (default 540: the longest of 162 took 259, and a fetch waits 600). As a
# hook the harness ended it; in the background a report that hung on one question stayed for good and fetch had nothing to
# show. What it had written by then is the report, marked incomplete. A job the report starts to outlive it (the updates of
# session-bootup.sh) has a process group of its own and runs on. Known limit: a hook killed together with this script leaves
# a hanging report without its watcher; the next fetch builds its own. On Windows the stop reaches the shells and the native
# program they wait for, not what that program started itself (measured there 2026-12-27: python ended, its ping went on).
#
# Delivered ONCE, whoever comes first: `.delivered` is created with noclobber (one atomic create), so two deliver hooks
# (the plugin's and one an instance still wires itself) or a deliver and a fetch never print the same report twice.
# A one-shot run (`claude -p`, the GitHub action) has nobody waiting and may end before the report: it gets one line with
# the file's path and no order to fetch.
# A compaction or a resume runs the old way synchronously: the session is already open, nobody waits on a question.
# State per session in .claude-state/bootup-bg/: .in payload · .pid who builds · .out report · .done · .fetch pid of a
# running fetch · .delivered; files older than 30 days go. The record .claude-state/bootup-bg.jsonl (start, deliver,
# rebuild) is read by scripts/bootup-bg-report.py.
# Seams for the fixture: BOOTUP_BG_SCRIPT (the report script), BOOTUP_BG_WAIT, BOOTUP_BG_FETCH_WAIT, BOOTUP_BG_LIMIT.
set -u
R="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# The AI's shell has no CLAUDE_PROJECT_DIR; started from another folder, a fetch still finds its brain above core/helpers.
[[ -n "${CLAUDE_PROJECT_DIR:-}" || -d "$R/.claude-state/bootup-bg" || ! -d "$HERE/../../.claude-state/bootup-bg" ]] || R="$(cd "$HERE/../.." && pwd)"
SCRIPT="${BOOTUP_BG_SCRIPT:-$HERE/session-bootup.sh}"
# The form the settings template allows (`Bash(bash core/helpers/*)`): with an absolute path every start would open a
# permission dialog in a brain that asks.
FETCH="bash \"$HERE/session-bootup-bg.sh\" fetch"
[[ "$HERE" -ef "$R/core/helpers" ]] && FETCH="bash core/helpers/session-bootup-bg.sh fetch"
DIR="$R/.claude-state/bootup-bg"
REC="$R/.claude-state/bootup-bg.jsonl"
mode="${1:-}"
payload=""; sid=""
if [[ "$mode" == fetch ]]; then
  sid="${2:-}"
else
  [[ -t 0 ]] || IFS= read -r -t 2 payload 2>/dev/null || true  # CHECK-OK: no payload = session "nosession", the report still runs
  # no process for this: deliver runs at every prompt
  [[ "$payload" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([A-Za-z0-9_-]+)\" ]] && sid="${BASH_REMATCH[1]}"
fi
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || sid="nosession"
F="$DIR/$sid"
# The report ends with its closing tag (session-bootup.sh). Without it the script died on the way, and the half report was
# handed over as a whole one (audit-audit 2026-12-21, AA-15): said now, first line and record.
END_MARK='</session-bootup>'
print_report() {
  whole=true
  tail -n 3 "$F.out" 2>/dev/null | grep -aqF "$END_MARK" || whole=false
  [[ "$whole" == true ]] || printf '%s\n' "!! session start report INCOMPLETE: its script ended early, checks after its last line did NOT run - run it again: bash \"$SCRIPT\"; until then nothing missing below counts as green."
  printf '%s\n' "-> Claude: the session start report (whole text: $F.out). Where it says \"first reply\", that is your next one; leave out what you already said."
  cat "$F.out"
}
rec() { printf '{"session":"%s","event":"%s","t":%s%s}\n' "$sid" "$1" "$(date +%s)" "${2:-}" >> "$REC" 2>/dev/null || true; }  # CHECK-OK: the record is a measurement, a failed line never stops a start
rec_ready() { rec deliver ",\"ready\":true,\"waited\":$waited,\"bytes\":$(wc -c < "$F.out" | tr -d ' '),\"complete\":$whole${1:-}"; }
claim() { ( set -C; : > "$F.delivered" ) 2>/dev/null; }
# Is the process named in <file> gone? `kill -0` asks the shell, which on Git Bash knows its MSYS pids (session-bootup.sh
# reads its own log that way). "not permitted" is an answer from a living process. No readable pid = nobody is there.
gone() {
  local pid="" err
  [[ -f "$1" ]] && IFS= read -r pid < "$1"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 0
  err=$(LC_ALL=C kill -0 "$pid" 2>&1) && return 1
  [[ "$err" != *"not permitted"* ]]
}
# The report goes into a file of its own and is moved into place: two builds (a false "gone") never mix their lines.
build() {   # the brain it was found for, also when a fetch runs from another folder
  local p n=0 limit="${BOOTUP_BG_LIMIT:-540}"
  set -m   # a process group of its own: what hangs is mostly a question to the network below the script
  CLAUDE_PROJECT_DIR="$R" BOOTUP_BG_CHILD=1 bash "$SCRIPT" < "$F.in" > "$F.out.$1" 2>&1 &
  p=$!
  set +m
  while kill -0 "$p" 2>/dev/null; do
    if [[ "$n" -ge "$limit" ]]; then   # counted, not read from the clock: a laptop that slept has not hung
      { kill -9 -- "-$p" || kill -9 "$p"; } 2>/dev/null
      printf '\n%s\n' "!! stopped after $limit s: the check after the last line above gave no answer" >> "$F.out.$1"
      break
    fi
    sleep 1; n=$((n + 1))
  done
  wait "$p" 2>/dev/null
  mv -f "$F.out.$1" "$F.out" && date +%s > "$F.done"
}
one_shot() { [[ "${CLAUDE_CODE_ENTRYPOINT:-}" == sdk-cli || "${CLAUDE_CODE_ENTRYPOINT:-}" == claude-code-github-action ]]; }

case "$mode" in
  start)
    if [[ "$payload" =~ \"source\"[[:space:]]*:[[:space:]]*\"(compact|resume)\" ]]; then
      printf '%s\n' "$payload" | BOOTUP_BG_CHILD=1 bash "$SCRIPT"
      exit 0
    fi
    [[ "$sid" != nosession ]] || exit 1   # nothing could fetch it
    { mkdir -p "$DIR" && printf '%s\n' "$payload" > "$F.in"; } 2>/dev/null || exit 1
    rm -f "$F.out" "$F.done" "$F.delivered" "$F.fetch" "$F.pid"
    rec start
    # Detached: the hook returns at once. Whether the child outlives its hook is the harness's and the system's matter
    # (macOS: 161 of 162 did); where it does not, fetch finds it gone and builds.
    ( build "$$"; find "$DIR" -type f -mtime +30 -exec rm -f {} + ) </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$F.pid"
    disown 2>/dev/null || true  # CHECK-OK: a shell without job control has nothing to disown
    if one_shot; then
      printf '%s\n' "-> Claude: one-shot run - the session start report is being built in the background and nothing waits for it. Read $F.out only if the task needs it."
    else
      printf '%s\n' "-> Claude: the session start report is being built in the background. Answer the operator's own message now, and in the same step fetch the report yourself (Bash, run_in_background): $FETCH $sid - as soon as it is there, bring the reporting duties of the first reply from it. Never ask the operator for a message to carry it."
    fi
    ;;
  deliver)
    [[ -f "$F.in" && ! -f "$F.delivered" ]] || exit 0
    wait_s="${BOOTUP_BG_WAIT:-0}"; waited=0
    while [[ ! -f "$F.done" && "$waited" -lt "$wait_s" ]]; do sleep 1; waited=$((waited + 1)); done
    if [[ -f "$F.done" ]]; then
      claim || exit 0
      print_report
      rec_ready
    elif ! one_shot && gone "$F.fetch"; then
      rec deliver ",\"ready\":false,\"waited\":$waited"
      printf '%s\n' "-> Claude: the session start report is still being built in the background. Fetch it yourself now (Bash, run_in_background): $FETCH $sid - and answer the operator meanwhile. Never ask the operator for a message to carry it."
    fi
    ;;
  fetch)
    [[ "$sid" != nosession ]] || { echo "usage: session-bootup-bg.sh fetch <session>" >&2; exit 2; }
    [[ -f "$F.in" ]] || { echo "session $sid has no start report in the background; build one: bash \"$SCRIPT\"" >&2; exit 2; }
    [[ -f "$F.delivered" ]] && { echo "session start report already delivered: $F.out"; exit 0; }
    wait_s="${BOOTUP_BG_FETCH_WAIT:-600}"; waited=0
    printf '%s\n' "$$" > "$F.fetch"
    # Said at once: an AI that looks into this output early must not take an empty file for an empty report (measured
    # 2026-12-26: two of 67 fetched reports were marked delivered and never read - both read the file while it was empty).
    [[ -f "$F.done" ]] || echo "-> Claude: not ready yet - this output fills when the report is done. Read it on the completion notice, whatever you saw here before."
    while [[ ! -f "$F.done" && "$waited" -lt "$wait_s" ]] && ! gone "$F.pid"; do sleep 1; waited=$((waited + 1)); done
    # .done is asked again after "gone": a child that has just finished is gone too
    if gone "$F.pid" && [[ ! -f "$F.done" ]]; then
      printf '%s\n' "$$" > "$F.pid"   # a second fetch waits for this one instead of building a third time
      echo "!! the background build of the session start report was gone without a report (seen after $waited s) - built now by this fetch."
      rec rebuild ",\"why\":\"child gone\",\"waited\":$waited"
      rm -f "$F.out."*   # what the dead build left
      build "$$"
    fi
    rm -f "$F.fetch"
    if [[ -f "$F.done" ]]; then
      claim || { echo "session start report already delivered: $F.out"; exit 0; }
      print_report
      rec_ready ',"by":"fetch"'
    else
      rec deliver ",\"ready\":false,\"waited\":$waited,\"by\":\"fetch\""
      echo "session start report not done after $waited s, its build is still running - build one in the foreground: bash \"$SCRIPT\"" >&2
      exit 1
    fi
    ;;
  *) echo "usage: session-bootup-bg.sh start|deliver|fetch <session>  (start/deliver: hook payload on stdin)" >&2; exit 2 ;;
esac
exit 0
