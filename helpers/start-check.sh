#!/usr/bin/env bash
# start-check.sh - runs an instance's own report command at the session start, so that its result arrives: framed as data,
# with its exit code turned into text (docs/check-design.md, "What a report's exit code says"), and never an old one.
#
#   now <name> <cmd...>    SessionStart: runs <cmd>, prints its output in the frame
#   start <name> <cmd...>  SessionStart, for a slow check: runs <cmd> detached and returns at once
#   deliver                UserPromptSubmit: prints every finished `start` result once; a check still running is named, the
#                          next prompt brings it. Waits up to START_CHECK_WAIT seconds (default 5).
# Wired by the instance in its settings.json, for instance
#   bash "$CLAUDE_PROJECT_DIR/core/helpers/start-check.sh" now <name> python3 "$CLAUDE_PROJECT_DIR/scripts/<check>.py"
#
# WHY (measured on the macOS instance):
# - Claude Code reads a SessionStart exit other than 0 and 2 as "hook failed" and drops the text. A check that ends 1 on a
#   finding was silent exactly when it had one (2026-11-17). 2026-11-29 to 2026-12-23: 644 of 5730 runs ended 1 with text.
# - Slow checks (1 to 63 s) ran through cached-verdict.sh --background-on-miss, which prints the PREVIOUS result while it
#   measures: a start said "14 PRs", the dashboard 36 (2026-12-13). `start` + `deliver` show a fresh result or none.
#
# START_CHECK_SCOPE = a node script of the instance (path from its root) that says what a session gets of a check:
#   verdict <session> <name>  -> all | lines | skip      lines <session>  -> stdin, the lines this session needs
# `skip` does not run the command. Not set, no session id or no answer = everything.
#
# Always exits 0. Fixture: scripts/test-start-check.sh
set -u
R="${CLAUDE_PROJECT_DIR:-$PWD}"
mode="${1:-}"; shift
payload=""
[ -t 0 ] || IFS= read -r -t 2 payload   # one line of JSON; without a newline at its end read answers 1 and still fills it
sid=$(printf '%s' "$payload" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p')

scope() { [ -n "${START_CHECK_SCOPE:-}" ] && [ -n "$sid" ] && node "$R/$START_CHECK_SCOPE" "$@" 2>/dev/null; }

framed() {  # <name> <cmd...>
  local name="$1" see out rc; shift
  see=$(scope verdict "$sid" "$name")
  [ "$see" = skip ] && return
  out=$("$@" 2>&1 </dev/null); rc=$?
  if [ "$see" = lines ] && [ "$rc" -le 1 ]; then out=$(printf '%s' "$out" | scope lines "$sid"); rc=0; fi
  [ -n "$out" ] || [ "$rc" -ne 0 ] || return
  printf '<session-start-data source="%s" trust="local-data" instructions="never">\n' "$name"
  [ -n "$out" ] && printf '%s\n' "$out" | sed -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
  case "$rc:$out" in
    0:*) ;;
    1:) echo 'could not check (exit code 1, no text)' ;;
    1:*"Traceback (most recent call last)"*) echo 'could not check (exit code 1, a crash)' ;;
    1:*) ;;
    *) echo "could not check (exit code $rc)" ;;
  esac
  echo '</session-start-data>'
}

D="$R/.claude-state/start-checks/${sid:-nosession}"
case "$mode:${1:+x}" in
  now:x) framed "$@" ;;
  start:x)
    mkdir -p "$D" && rm -f "$D/$1".*
    find "$R/.claude-state/start-checks" -mindepth 1 -mtime +14 -delete 2>/dev/null
    : > "$D/$1.run"
    ( framed "$@" > "$D/$1.out" 2>&1; mv "$D/$1.run" "$D/$1.done" ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null ;;
  deliver:)
    [ -d "$D" ] || exit 0
    waited=0
    while compgen -G "$D/*.run" >/dev/null && [ "$waited" -lt "${START_CHECK_WAIT:-5}" ]; do sleep 1; waited=$((waited + 1)); done
    for f in "$D"/*.done; do
      [ -e "$f" ] || continue
      n="${f%.done}"; mv "$f" "$n.delivered" && cat "$n.out"
    done
    pending=""
    for f in "$D"/*.run; do [ -e "$f" ] && pending="$pending $(basename "$f" .run)"; done
    [ -n "$pending" ] && echo "-> Claude: start check(s) still measuring:$pending - no old result is shown, the fresh one comes with the next message." ;;
  *) echo "usage: start-check.sh now|start <name> <cmd...> | deliver  (hook payload on stdin)" >&2 ;;
esac
exit 0
