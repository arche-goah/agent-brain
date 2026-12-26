#!/usr/bin/env bash
# Fixture for scripts/wait-mcp-reconnect.sh. Both directions in both modes:
#   stamp:   a changed stamp is a reconnect; an unchanged one times out LOUD (exit 2); an
#            absent stamp at arm time is refused at once, unless --allow-absent.
#   server:  a new connected line of THIS session in the client's log is a reconnect, also for a
#            server that never came up; a failed dial and another session's line are not; an
#            unknown name and a log without this session are refused.
#   process: all old pids gone + a new match is a restart; a SHRINKING set is not; no
#            match at arm time is refused; a match that is not a child of the session's
#            parent does not count. Skipped (said so) where pgrep/ps cannot see servers.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
S="$HERE/wait-mcp-reconnect.sh"
fails=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1 — $2"; fails=$((fails + 1)); }
expect() {  # expect <title> <want-rc> <got-rc> <needle> <output>
  if [ "$3" -eq "$2" ] && case "$5" in *"$4"*) true ;; *) false ;; esac; then ok "$1"
  else bad "$1" "rc=$3 (want $2): $(printf '%s' "$5" | tr '\n' ' ' | cut -c1-200)"; fi
}

T="$(mktemp -d)"
PIDS=""
cleanup() { [ -n "$PIDS" ] && kill $PIDS 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
export MCP_WAIT_POLL=1

echo "stamp mode"
echo "boot-1" > "$T/stamp"
( sleep 2; echo "boot-2" > "$T/stamp" ) &
out="$(bash "$S" "$T/stamp" 15 2>&1)"; rc=$?
expect "a new stamp is a reconnect" 0 "$rc" "RECONNECT DETECTED" "$out"

out="$(bash "$S" "$T/stamp" 2 2>&1)"; rc=$?
expect "negative control: an unchanged stamp times out with exit 2" 2 "$rc" "TIMEOUT" "$out"

SECONDS=0
out="$(bash "$S" "$T/no-stamp" 30 2>&1)"; rc=$?
expect "an absent stamp is refused" 3 "$rc" "REFUSED" "$out"
[ "$SECONDS" -lt 5 ] && ok "refused at once, not after the timeout" || bad "refused at once" "${SECONDS}s"

( sleep 2; echo "first" > "$T/new-stamp" ) &
out="$(bash "$S" --allow-absent "$T/new-stamp" 15 2>&1)"; rc=$?
expect "--allow-absent: the first stamp ever written counts" 0 "$rc" "RECONNECT DETECTED" "$out"

out="$(bash "$S" 2>&1)"; rc=$?
expect "no argument is a usage error" 3 "$rc" "usage" "$out"
out="$(bash "$S" "$T/stamp" soon 2>&1)"; rc=$?
expect "a non-numeric timeout is a usage error" 3 "$rc" "whole seconds" "$out"

# Skill autonomous-run tells an unattended run to pass a longer timeout than the default; the number it names is this one.
d="$(sed -n 's/^TMO="${2:-\([0-9]*\)}".*/\1/p' "$S")"
[ -n "$d" ] && grep -q "after $d s by default" "${AUTORUN_SKILL:-$HERE/../skills/autonomous-run/SKILL.md}" \
  && ok "the autonomous-run skill names the default timeout ($d s) and the re-arm" || bad "skill text" "no 'after $d s by default'"

echo "server mode"
export MCP_WAIT_LOGS="$T/cache" MCP_WAIT_SESSION="s-own"
L="$T/cache/-some-project/mcp-logs-plugin-a-b"; mkdir -p "$L" "$T/cache/-some-project/mcp-logs-other"
line() { printf '{"%s":"%s","timestamp":"2026-01-01T00:00:0%s.000Z","sessionId":"%s","cwd":"/x"}\n' "$1" "$2" "$3" "$4"; }
line error "Connection failed" 1 s-own > "$L/1.jsonl"
( sleep 1; line error "Connection failed" 2 s-own >> "$L/1.jsonl"; sleep 2; line debug "Successfully connected (transport: stdio) in 9ms" 5 s-own > "$L/2.jsonl" ) &
out="$(bash "$S" --server plugin:a:b 15 2>&1)"; rc=$?
expect "a server that never came up: its first connection counts, the name as /mcp shows it" 0 "$rc" "RECONNECT DETECTED" "$out"
case "$out" in *"after 0s"*|*"after 1s"*) bad "a failed dial is not a reconnect" "$out" ;; *) ok "a failed dial is not a reconnect" ;; esac
( sleep 1; line debug "Successfully connected (transport: stdio) in 9ms" 6 s-foreign >> "$L/2.jsonl"
  line debug "Successfully connected (transport: stdio) in 9ms" 6 s-own > "$T/cache/-some-project/mcp-logs-other/1.jsonl" ) &
out="$(bash "$S" --server plugin:a:b 4 2>&1)"; rc=$?
expect "negative control: another session's line, another server's line and the old connection time out" 2 "$rc" "TIMEOUT" "$out"
out="$(bash "$S" --server typo 30 2>&1)"; rc=$?
expect "an unknown name is refused and the known ones are listed" 3 "$rc" "plugin-a-b" "$out"
out="$(MCP_WAIT_SESSION=s-new bash "$S" --server plugin:a:b 30 2>&1)"; rc=$?
expect "a log without this session is refused, not waited on" 3 "$rc" "REFUSED" "$out"
out="$(env -u MCP_WAIT_SESSION -u CLAUDE_CODE_SESSION_ID bash "$S" --server plugin:a:b 30 2>&1)"; rc=$?
expect "without a session id it is refused" 3 "$rc" "no session id" "$out"

echo "process mode"
if ! command -v pgrep >/dev/null 2>&1 || command -v cygpath >/dev/null 2>&1; then
  out="$(bash "$S" --process anything 5 2>&1)"; rc=$?
  expect "without POSIX pgrep the mode refuses instead of guessing" 3 "$rc" "REFUSED" "$out"
  echo "  SKIP restart cases — pgrep/ps cannot see native servers here"
else
  MARK="wmr-fixture-$$-srv"
  srv() { bash -c "sleep 60; : $MARK-$1" & PIDS="$PIDS $!"; }
  export MCP_WAIT_PARENT=$$

  srv a; A=$!
  bash "$S" --process "$MARK" 20 > "$T/out1" 2>&1 & W=$!
  sleep 2; { kill "$A"; wait "$A"; } 2>/dev/null; srv b
  wait "$W"; rc=$?
  expect "all old pids gone + a new one = restart" 0 "$rc" "RESTART DETECTED" "$(cat "$T/out1")"

  srv c; C=$!; srv d
  sleep 1
  bash "$S" --process "$MARK" 4 > "$T/out2" 2>&1 & W=$!
  sleep 1; { kill "$C"; wait "$C"; } 2>/dev/null
  wait "$W"; rc=$?
  expect "negative control: a shrinking set is not a restart" 2 "$rc" "TIMEOUT" "$(cat "$T/out2")"

  { kill $PIDS; wait $PIDS; } 2>/dev/null; PIDS=""; sleep 1
  out="$(bash "$S" --process "$MARK" 5 2>&1)"; rc=$?
  expect "no match at arm time is refused" 3 "$rc" "REFUSED" "$out"

  # a matching process that is NOT a child of the session parent (double fork)
  ( bash -c "sleep 60; : $MARK-orphan" & echo $! > "$T/orphan" ) ; PIDS="$(cat "$T/orphan")"
  out="$(bash "$S" --process "$MARK" 5 2>&1)"; rc=$?
  expect "a foreign session's match does not count" 3 "$rc" "REFUSED" "$out"
fi

echo
if [ "$fails" -eq 0 ]; then echo "test-wait-mcp-reconnect: all checks passed"; exit 0; fi
echo "test-wait-mcp-reconnect: $fails check(s) FAILED"; exit 1
