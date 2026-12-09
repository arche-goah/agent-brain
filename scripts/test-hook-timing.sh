#!/usr/bin/env bash
# covers: hook-timing operator-lead
# Fixture for hooks/hook-timing.cjs (required by operator-lead.cjs, so it runs in every preloaded hook).
# Must hold: a hook that ends writes a start and an end line; a hook killed before it ends leaves a start without
# an end and the report counts it as unfinished; the hook's own output is byte for byte what it was without the
# record; BRAIN_HOOK_TIMING=0 writes nothing; a log over 5 MB rotates to timing.1.jsonl and the report reads both.
# Usage: bash scripts/test-hook-timing.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
OL="$(native "$_D/../hooks/operator-lead.cjs")"
HT="$(native "$_D/../hooks/hook-timing.cjs")"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$T/p" "$T/off" "$T/rot/.claude-state/hook-timing"
printf 'process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PreToolUse"}})+"\\n")\n' > "$T/p/quick-gate.cjs"
printf 'setTimeout(() => {}, 20000)\n' > "$T/p/slow-gate.cjs"
LOG="$T/p/.claude-state/hook-timing/timing.jsonl"

# 1. a hook that ends: start + end, its output unchanged
plain="$(node "$(native "$T/p/quick-gate.cjs")")"
out="$(CLAUDE_PROJECT_DIR="$(native "$T/p")" node -r "$OL" "$(native "$T/p/quick-gate.cjs")")"
[ "$out" = "$plain" ] && ok "the hook's output is unchanged by the record" || bad "output changed: '$out' vs '$plain'"
grep -aq '"hook":"quick-gate.cjs","ev":"start"' "$LOG" && grep -aq '"hook":"quick-gate.cjs","ev":"end"' "$LOG" \
  && ok "an ending hook writes a start and an end line" || bad "start/end missing: $(cat "$LOG" 2>/dev/null)"

# 2. a hook killed before it ends (what the harness does at a timeout): start without end, counted as unfinished
CLAUDE_PROJECT_DIR="$(native "$T/p")" node -r "$OL" "$(native "$T/p/slow-gate.cjs")" & pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -aq '"hook":"slow-gate.cjs","ev":"start"' "$LOG" 2>/dev/null && break; sleep 0.5; done
kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
grep -aq '"hook":"slow-gate.cjs","ev":"end"' "$LOG" && bad "a killed hook wrote an end line" || ok "a killed hook leaves a start without an end"
rep="$(node "$HT" --report "$(native "$LOG")")"
printf '%s' "$rep" | grep -aq '^slow-gate.cjs: runs 1, unfinished 1' && ok "the report counts the killed hook as unfinished" || bad "report: $rep"
printf '%s' "$rep" | grep -aq '^quick-gate.cjs: runs 1, unfinished 0' && ok "the report counts the ending hook as finished" || bad "report: $rep"

# 3. switched off: nothing written
CLAUDE_PROJECT_DIR="$(native "$T/off")" BRAIN_HOOK_TIMING=0 node -r "$OL" "$(native "$T/p/quick-gate.cjs")" >/dev/null
[ ! -e "$T/off/.claude-state/hook-timing/timing.jsonl" ] && ok "BRAIN_HOOK_TIMING=0 writes nothing" || bad "off still wrote"

# 4. rotation over 5 MB, the report reads both generations
RLOG="$T/rot/.claude-state/hook-timing/timing.jsonl"
printf '{"t":"x","id":"old-1","hook":"old-gate.cjs","ev":"start","boot_ms":1}\n' > "$RLOG"
head -c 5300000 /dev/zero | tr '\0' ' ' >> "$RLOG"; printf '\n' >> "$RLOG"
CLAUDE_PROJECT_DIR="$(native "$T/rot")" node -r "$OL" "$(native "$T/p/quick-gate.cjs")" >/dev/null
[ -f "$T/rot/.claude-state/hook-timing/timing.1.jsonl" ] && [ "$(wc -c < "$RLOG")" -lt 10000 ] \
  && ok "a log over 5 MB rotates to timing.1.jsonl" || bad "no rotation: $(ls -la "$T/rot/.claude-state/hook-timing")"
rep="$(node "$HT" --report "$(native "$RLOG")")"
printf '%s' "$rep" | grep -aq '^old-gate.cjs: runs 1, unfinished 1' && printf '%s' "$rep" | grep -aq '^quick-gate.cjs' \
  && ok "the report reads the rotated generation too" || bad "report after rotation: $rep"

# 5. no log: the report says so
rep="$(node "$HT" --report "$(native "$T/none.jsonl")")"
[ "$rep" = "hook-timing: no records" ] && ok "no log: 'no records'" || bad "empty report: $rep"

[ "$fail" = 0 ] && echo "hook-timing: all cases pass" || { echo "hook-timing: FAILURES"; exit 1; }
