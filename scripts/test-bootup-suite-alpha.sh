#!/usr/bin/env bash
# covers: session-bootup (suite alphas follow their source)
# Runs the real block of helpers/session-bootup.sh on a temp brain with stub scripts, each case with its control.
set -u
. "$(cd "$(dirname "$0")" && pwd)/fixture-lib.sh"
SRC="$(cd "$(dirname "$0")" && pwd)/../helpers/session-bootup.sh"
BLOCK="$(sed -n '/^SA_LOG=/,/^# end suite alphas/p' "$SRC")"
[ -n "$BLOCK" ] || { echo "block not found in session-bootup.sh"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/core/helpers" "$T/core/scripts" "$T/alpha/demo-suite/.git" "$T/none"
printf '%s\n' 'echo "$*" > ran; [ -z "${STUB_SAY:-}" ] || echo "$STUB_SAY" >&2' > "$T/core/scripts/suite-alpha.sh"
printf '%s\n' 'printf "%s\n" "${STUB_HOLD:--}"' > "$T/core/scripts/core-update-hold.sh"
run() { rm -f "$T/ran" "$T/.claude-state/suite-alpha-auto.log"
  (cd "$T" && env SUITE_ALPHA_HOME="$T/alpha" HERE="$T/core/helpers" "$@" bash -c "$BLOCK"); }
settled() { local i=0; while [ ! -f "$T/.claude-state/suite-alpha-auto.log" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
ran() { settled; [ "$(cat "$T/ran" 2>/dev/null)" = "all update" ]; }
quiet() { sleep 0.3; [ ! -f "$T/ran" ]; }

out=$(run); ran && [ -z "$out" ] && ok "a start updates the alphas and says nothing" || bad "start: $out"
run HOOK_INPUT='{"source": "startup"}' >/dev/null; ran && ok "source startup is a start" || bad "startup did not run"
run HOOK_INPUT='{"source": "compact"}' >/dev/null; quiet && ok "a compaction is none (control)" || bad "ran on a compaction"
run STUB_HOLD="held until 2099-01-01" >/dev/null; quiet && ok "a standing hold holds it" || bad "ran past a hold"
run SUITE_ALPHA_HOME="$T/none" >/dev/null; quiet && ok "no alpha clone, nothing runs (control)" || bad "ran without a clone"
run STUB_SAY="suite-alpha: demo has local changes - refused" >/dev/null; settled
out=$(cd "$T" && env SUITE_ALPHA_HOME="$T/none" HERE="$T/core/helpers" bash -c "$BLOCK")
case "$out" in "!! suite alpha not updated at the last start: suite-alpha: demo has local changes"*) ok "the next start names a refusal" ;; *) bad "refusal not said: $out" ;; esac
O="suite-alpha demo: /mcp needed - started before the clone moved at 18:10:01"
out=$(run IS_BG_CHILD=1 STUB_SAY="$O"); [ "$out" = "!! $O" ] && ok "a report built in the background names the older server" || bad "older server not said: $out"
out=$(run STUB_SAY="$O"); settled; [ -z "$out" ] && ok "a start in the foreground does not wait for it (control)" || bad "foreground: $out"
out=$(run IS_BG_CHILD=1); [ -z "$out" ] && ok "no older server, no line (control)" || bad "line without a finding: $out"
fixture_end
