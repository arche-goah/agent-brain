#!/usr/bin/env bash
# session-bootup-bg.sh — the session start report built in the background; a LOCAL TEST ALPHA, not wired by the core.
#
# WHY (2026-12-03, measured on a macOS instance, session ebcdf2ca): the SessionStart hook session-bootup.sh ran 39.9 s with
# a warm cache and up to 120 s cold, and the harness holds the first input until it ends - the mode question came after
# 2 min 18 s. The operator (2026-12-03, translated): "we absolutely must test this locally as an alpha before we hook it
# into the core - 1:1 tested and verified, on several systems, not only ours". So this ships as an opt-in helper the
# instance wires itself; the core's hooks.json keeps session-bootup.sh.
#
#   start    (SessionStart; payload on stdin)  starts session-bootup.sh detached with the same payload, its output into
#            .claude-state/bootup-bg/<session>.out, returns at once with one line saying the report is on its way
#   deliver  (UserPromptSubmit; payload on stdin)  once per session: waits up to BOOTUP_BG_WAIT seconds (default 3) for the
#            finished report and prints it as this prompt's context; not finished yet = one line naming `fetch`
#   fetch <session>  the AI's own way to the report (2026-12-18): waits up to BOOTUP_BG_FETCH_WAIT seconds (default 600)
#            for it, prints it and marks it delivered. Run in the background by the AI the moment the report is still
#            missing - the operator never sends a message only to carry the report in (incident 2026-12-18: the AI
#            relayed "it comes with the next message" to the operator as "send any message").
#
# The measurement is the record .claude-state/bootup-bg.jsonl (one line per start and per delivery: session, epoch
# seconds, ready, waited, bytes) - read by scripts/bootup-bg-report.py, which adds the question time from the transcript
# and compares the delivered report with the old way's.
# A compaction or a resume runs the old way synchronously: the session is already open, nobody waits on a question.
# Opt-in: session-bootup.sh hands a session START over to `start` when the instance holds
# .claude/rules/bootup-background.json {"enabled": true}; `deliver` is wired by the instance as a UserPromptSubmit hook.
# Seams for the fixture: BOOTUP_BG_SCRIPT (the report script), BOOTUP_BG_WAIT.
set -u
R="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
SCRIPT="${BOOTUP_BG_SCRIPT:-$HERE/session-bootup.sh}"
DIR="$R/.claude-state/bootup-bg"
REC="$R/.claude-state/bootup-bg.jsonl"
mode="${1:-}"
payload=""
[[ -t 0 ]] || IFS= read -r -t 2 payload 2>/dev/null || true  # CHECK-OK: no payload = session "nosession", the report still runs
sid=$(printf '%s' "$payload" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p' | head -1)
[[ "$mode" == fetch && -n "${2:-}" ]] && sid="$2"
[[ -n "$sid" ]] || sid="nosession"
mkdir -p "$DIR" 2>/dev/null || true  # CHECK-OK: without the folder no .done appears, and deliver says the report is still missing
# The report ends with its closing tag (session-bootup.sh, last line). Without it the script died on the way, and the half
# report was handed over as a whole one (audit-audit 2026-12-21, AA-15): said now, first line and record.
END_MARK='</session-bootup>'
print_report() {
  whole=true
  tail -n 3 "$DIR/$sid.out" 2>/dev/null | grep -aqF "$END_MARK" || whole=false
  [[ "$whole" == true ]] || printf '%s\n' "!! session start report INCOMPLETE: its script ended early, checks after its last line did NOT run - run it again: bash \"$SCRIPT\"; until then nothing missing below counts as green."
  cat "$DIR/$sid.out"
}
rec() { printf '{"session":"%s","event":"%s","t":%s%s}\n' "$sid" "$1" "$(date +%s)" "${2:-}" >> "$REC" 2>/dev/null || true; }  # CHECK-OK: the record measures the alpha, a failed line never stops a start

case "$mode" in
  start)
    if [[ "$payload" =~ \"source\"[[:space:]]*:[[:space:]]*\"(compact|resume)\" ]]; then
      printf '%s\n' "$payload" | BOOTUP_BG_CHILD=1 bash "$SCRIPT"
      exit 0
    fi
    rm -f "$DIR/$sid.out" "$DIR/$sid.done" "$DIR/$sid.delivered"
    rec start
    # Detached: the hook returns at once; the report lands in the file. A disowned subshell in the background; whether it
    # outlives the hook under each system's harness is what the alpha measures (a start without a .done never delivers).
    ( printf '%s\n' "$payload" | BOOTUP_BG_CHILD=1 bash "$SCRIPT" > "$DIR/$sid.out" 2>&1; date +%s > "$DIR/$sid.done" ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true  # CHECK-OK: a shell without job control has nothing to disown
    printf '%s\n' "-> Claude: the session start report is being built in the background (local alpha bootup-bg). Ask the mode question first. If the report has not arrived with the operator's answer, fetch it yourself (Bash, run_in_background): bash \"$HERE/session-bootup-bg.sh\" fetch $sid - never ask the operator for a message to carry it."
    ;;
  deliver)
    [[ -f "$DIR/$sid.delivered" || ! -f "$REC" ]] && exit 0
    grep -q "\"session\":\"$sid\",\"event\":\"start\"" "$REC" 2>/dev/null || exit 0
    wait_s="${BOOTUP_BG_WAIT:-3}"; waited=0
    while [[ ! -f "$DIR/$sid.done" && "$waited" -lt "$wait_s" ]]; do sleep 1; waited=$((waited + 1)); done
    if [[ -f "$DIR/$sid.done" ]]; then
      bytes=$(wc -c < "$DIR/$sid.out" | tr -d ' ')
      print_report
      : > "$DIR/$sid.delivered"
      rec deliver ",\"ready\":true,\"waited\":$waited,\"bytes\":$bytes,\"complete\":$whole"
    else
      rec deliver ",\"ready\":false,\"waited\":$waited"
      printf '%s\n' "-> Claude: the session start report is still being built in the background. Fetch it yourself now (Bash, run_in_background): bash \"$HERE/session-bootup-bg.sh\" fetch $sid - never ask the operator for a message to carry it."
    fi
    ;;
  fetch)
    [[ "$sid" != nosession ]] || { echo "usage: session-bootup-bg.sh fetch <session>" >&2; exit 2; }
    [[ -f "$DIR/$sid.delivered" ]] && { echo "session start report already delivered: $DIR/$sid.out"; exit 0; }
    wait_s="${BOOTUP_BG_FETCH_WAIT:-600}"; waited=0
    while [[ ! -f "$DIR/$sid.done" && "$waited" -lt "$wait_s" ]]; do sleep 1; waited=$((waited + 1)); done
    if [[ -f "$DIR/$sid.done" ]]; then
      bytes=$(wc -c < "$DIR/$sid.out" | tr -d ' ')
      print_report
      : > "$DIR/$sid.delivered"
      rec deliver ",\"ready\":true,\"waited\":$waited,\"bytes\":$bytes,\"complete\":$whole,\"by\":\"fetch\""
    else
      rec deliver ",\"ready\":false,\"waited\":$waited,\"by\":\"fetch\""
      echo "session start report not done after $waited s: $DIR/$sid.out has no .done - the background child did not finish" >&2
      exit 1
    fi
    ;;
  *) echo "usage: session-bootup-bg.sh start|deliver|fetch <session>  (start/deliver: hook payload on stdin)" >&2; exit 2 ;;
esac
exit 0
