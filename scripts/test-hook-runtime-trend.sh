#!/usr/bin/env bash
# covers: hook-runtime-trend
# Fixture for scripts/hook-runtime-trend.py (audit-audit 2026-12-14, AA-29). Must hold: a median hook run that grew
# over 20 % (and 20 ms) between the 7 days before and the last 7 days is ONE line; a flat one, a window without a day
# of enough runs and a brain without a log are silent; the per-day summary outlives the rotation of the log.
# Usage: bash scripts/test-hook-runtime-trend.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$_D/fixture-lib.sh"
PY="${PY:-python3}"
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # OS-17: python3 can be the Windows Store stub
TODAY=2026-12-15

# day <root> <YYYY-MM-DD> <runs> <ms>: <runs> ended hook runs of <ms> each on that day
day() {
  local d="$1/.claude-state/hook-timing" i
  mkdir -p "$d"
  for ((i = 0; i < $3; i++)); do
    printf '{"t":"%sT10:00:00.000Z","id":"%s-%s","hook":"g.cjs","ev":"end","ms":%s,"code":0}\n' "$2" "$2" "$i" "$4" >> "$d/timing.jsonl"
  done
}
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
run() { "$PY" "$(native "$_D/hook-runtime-trend.py")" --root "$(native "$1")" --today "$TODAY" "${@:2}"; }

# 1. grew: 300 ms on the days 8-14 back, 400 ms on the last 7 days
G="$T/grew"
for n in 1 2 3; do day "$G" "2026-12-0$((n + 3))" 60 300; done          # 12-04..12-06: 9-11 days back
for n in 1 2 3; do day "$G" "2026-12-1$((n + 1))" 60 400; done          # 12-12..12-14: 1-3 days back
out="$(run "$G")"
[[ "$out" == *"300 -> 400 ms (+33 %)"* ]] && ok "growth over 20 %: one line with both medians" || bad "grew: '$out'"
[[ "$(wc -l <<< "$out")" -eq 1 ]] && ok "the line is ONE line" || bad "lines: $out"

# 2. flat
F="$T/flat"
for n in 1 2 3; do day "$F" "2026-12-0$((n + 3))" 60 300; day "$F" "2026-12-1$((n + 1))" 60 310; done
[ -z "$(run "$F")" ] && ok "flat (+3 %): silent" || bad "flat: $(run "$F")"

# 3. grew by percent but under 20 ms absolute (noise)
N="$T/noise"
for n in 1 2; do day "$N" "2026-12-0$((n + 3))" 60 40; day "$N" "2026-12-1$((n + 1))" 60 55; done
[ -z "$(run "$N")" ] && ok "+37 % of 40 ms is noise: silent" || bad "noise: $(run "$N")"

# 4. a window with too few runs per day speaks of nothing
S="$T/few"
for n in 1 2 3; do day "$S" "2026-12-0$((n + 3))" 5 300; day "$S" "2026-12-1$((n + 1))" 60 400; done
[ -z "$(run "$S")" ] && ok "the old window has no day of 50 runs: silent" || bad "few: $(run "$S")"

# 5. no log, and a log with only today: silent, nothing written for a missing dir
[ -z "$(run "$T/none")" ] && [ ! -e "$T/none/.claude-state" ] && ok "no log: silent, nothing created" || bad "none"
D="$T/today"; day "$D" 2026-12-15 100 500
[ -z "$(run "$D")" ] && ok "only today's runs: no trend yet" || bad "today: $(run "$D")"

# 6. the daily summary outlives the log: the old days are gone from the log, the line still comes
R="$T/rot"
for n in 1 2 3; do day "$R" "2026-12-0$((n + 3))" 60 300; done
run "$R" > /dev/null
rm -f "$R/.claude-state/hook-timing/timing.jsonl"
for n in 1 2 3; do day "$R" "2026-12-1$((n + 1))" 60 400; done
[[ "$(run "$R")" == *"300 -> 400 ms"* ]] && ok "rotated log: the stored old days still carry the trend" || bad "rot: $(run "$R")"
[ -f "$R/.claude-state/hook-timing/daily.json" ] && ok "daily.json written" || bad "no daily.json"

# 7. a damaged summary and torn log lines do not stop the start
B="$T/bad"; day "$B" 2026-12-14 60 300
printf '{not json' > "$B/.claude-state/hook-timing/daily.json"; printf '{"t":"2026-12-14' >> "$B/.claude-state/hook-timing/timing.jsonl"
run "$B" > /dev/null; rc=$?
[ "$rc" -eq 0 ] && ok "damaged summary and torn line: exit 0" || bad "bad rc=$rc"

fixture_end
