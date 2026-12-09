#!/usr/bin/env bash
# covers: anomaly-followup-gate
# Effect proof for helpers/anomaly-followup-gate.cjs: an anomaly named in the closing text and left there is held; a
# cause and fix, a measured reason, no anomaly, inline code and a blockquote pass; an anomaly named mid-turn and
# followed by tool calls is judged by the closing text. Cases live in the helper's own selftest.
set -u
H="$(dirname "$0")/../helpers/anomaly-followup-gate.cjs"
out=$(node "$H" --selftest 2>&1)
rc=$?
echo "$out"
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -aq '7 ok' || { echo "anomaly-followup-gate: FAIL"; exit 1; }
echo "anomaly-followup-gate fixtures: ALL passed"
