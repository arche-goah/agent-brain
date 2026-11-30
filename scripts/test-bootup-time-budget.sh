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
for i in 1 2 3 4 5 6; do echo "2026-11-0${i}T10:00:00 0"; done > "$TMP/.claude-state/bootup-times.log"
t0=$(date +%s); out="$(BOOTUP_TIMEOUT_S=100000 BOOTUP_TREND_MIN_S=0 run)"; took=$(( $(date +%s) - t0 ))
if (( took >= 1 )); then
  [[ "$out" == *"twice its median of 0 s"* ]] && echo "ok   trend: a start slower than twice the median says so" || { echo "FAIL trend line missing"; fail=1; }
else echo "ok   trend: skipped, the start took under 1 s here (no measurable doubling)"; fi
for i in 1 2 3 4 5 6; do echo "2026-11-0${i}T10:00:00 100000"; done > "$TMP/.claude-state/bootup-times.log"
out="$(BOOTUP_TIMEOUT_S=100000 BOOTUP_TREND_MIN_S=0 run)"
[[ "$out" != *"twice its median"* ]] && echo "ok   trend: a start faster than the median is silent" || { echo "FAIL trend line on a fast start"; fail=1; }
n=$(wc -l < "$TMP/.claude-state/bootup-times.log" | tr -d ' ')
[ "$n" = 7 ] && echo "ok   every start writes its duration" || { echo "FAIL duration log has $n lines, want 7"; fail=1; }
[ "$fail" = 0 ] && echo "bootup-time-budget: all cases pass" || { echo "bootup-time-budget: FAILURES"; exit 1; }
