#!/usr/bin/env bash
# covers: close-release-position-gate
# Fixtures for helpers/close-release-position-gate.cjs - both directions. The must-block case is the incident
# (2026-12-03): after a re-issue the correction sentence led and the release slid into line two.
# Usage: bash scripts/test-close-release-position-gate.sh   (exit 0 = pass)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
gate="$here/../helpers/close-release-position-gate.cjs"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; n=0
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }   # OS-3
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
mkdir -p "$T/brain/.claude/rules"
printf '{"release_patterns":["\\\\bdu kannst (jetzt )?(runterfahren|herunterfahren)\\\\b"]}\n' > "$T/brain/.claude/rules/close-loss.json"
case_() { # case_ <label> block|allow <reply text>
  n=$((n+1))
  { printf '{"type":"user","message":{"role":"user","content":"close the session"}}\n'
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$3")"; } > "$T/t.jsonl"
  out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$T/t.jsonl")" "$(native "$T/brain")" | node "$(native "$gate")")
  case "$out" in
    *'"decision":"block"'*) [ "$2" = block ] && echo "  OK  $1" || { echo "  FAIL $1 (blocked: ${out:0:160})"; fail=$((fail+1)); } ;;
    *) [ "$2" = allow ] && echo "  OK  $1" || { echo "  FAIL $1 (did not block)"; fail=$((fail+1)); } ;;
  esac
}
NL=$'\n'
case_ 'release as first line passes'               allow "You can shut down.${NL}${NL}All pushed.${NL}Log written."
case_ 'release as last line passes'                allow "All pushed.${NL}Log written.${NL}${NL}You can shut down."
case_ 'release buried in line two blocks (2026-12-03)' block "Fixed: path added.${NL}You can shut down, all is stored.${NL}Log written."
case_ 'instance phrase buried blocks'              block "Stand.${NL}- a${NL}Du kannst runterfahren.${NL}- c"
case_ 'instance phrase as last line passes'        allow "Stand.${NL}- a${NL}Du kannst runterfahren."
case_ 'no release phrase: not this check'          allow "Not yet, because the push is missing.${NL}Details.${NL}More."
case_ 'single-line reply passes'                   allow "You can shut down."
case_ 'quoted release in a report passes'          allow "State.${NL}New check: holds when \"you can shut down\" is buried.${NL}End."
case_ 'backticked release passes'                  allow "State.${NL}The phrase \`you can shut down\` is read.${NL}End."
case_ 'a real release next to a quote still blocks' block "State.${NL}You can shut down, \"all\" is stored.${NL}End."
n=$((n+1)); out=$(printf 'not json' | node "$(native "$gate")")
[ -z "$out" ] && echo "  OK  broken input fails open" || { echo "  FAIL broken input held"; fail=$((fail+1)); }
echo "RESULT $((n-fail))/$n"
[ "$fail" -eq 0 ]
