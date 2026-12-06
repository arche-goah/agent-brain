#!/usr/bin/env bash
# Fixture test for the premise-gate — both directions.
# The gate fires only on the COMBINATION (rule-shaped sentence + an action resting
# on it), so both halves are tested alone as negative controls: a gate nobody has
# seen stay silent is as useless as one nobody has seen fire.
# Usage: bash scripts/test-premise-gate.sh   (exit 0 = all fixtures pass)
set -u

# A path that travels INSIDE data (a JSON string, an env var read by a native process)
# is not translated by the shell — on Git Bash node would receive /d/a/... or /tmp/...
# and resolve neither. cygpath states the same path natively; elsewhere it is a no-op.
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0

# The fixture brings its OWN language data. Two reasons: it must not measure whichever
# brain happens to surround it, and shipping a second language here proves the contract
# that a language is DATA — the engine keeps only English built-ins.
mkdir -p "$T/.claude/rules"
printf '%s' '{"generalisation_patterns":[' > "$T/.claude/rules/premise-patterns.json"
printf '%s' '"\\b(muss|müssen|darf|soll|wird|gilt|ist|sind|bleibt)\\s+(immer|nie|niemals|grundsätzlich|grundsaetzlich)\\b",' >> "$T/.claude/rules/premise-patterns.json"
printf '%s' '"\\b\\w+t\\s+(immer|nie|niemals)\\s+(der|die|das|ein|eine)\\b",' >> "$T/.claude/rules/premise-patterns.json"
printf '%s' '"\\b\\w+t\\s+(immer|nie|niemals)\\s+(von|selbst|mit|ohne|auf|aus)\\b",' >> "$T/.claude/rules/premise-patterns.json"
printf '%s' '"\\b\\w+t\\s+(grundsätzlich|grundsaetzlich|ausnahmslos)\\b",' >> "$T/.claude/rules/premise-patterns.json"
printf '%s' '"\\bjedes\\s+Mal\\b"],' >> "$T/.claude/rules/premise-patterns.json"
printf '%s' '"instruction_patterns":["^\\s*\\d+\\. \\*\\*"]}' >> "$T/.claude/rules/premise-patterns.json"
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# Two layouts, one fixture: inside a brain the helpers live under core/helpers, inside
# the core repo itself under helpers. A fixture that only knows one of them silently
# tests nothing in the other — so resolution is explicit, and a missing subject is
# SKIPPED loudly rather than passing quietly.
resolve() {
  for cand in "core/$1" "$1"; do
    [ -f "$cand" ] && { printf '%s' "$cand"; return 0; }
  done
  return 1
}
skip() { echo "  --  $1 (not in this layout)"; }
G="$ROOT/$(cd "$ROOT" && resolve helpers/premise-gate.cjs || resolve scripts/hooks/premise-gate.cjs)"


# $1 name, $2 assistant text (json string), $3 tool_use name or "-", $4 block|allow
run_case() {
  local tr="$T/$1.jsonl"
  printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
  if [ "$3" = "-" ]; then
    printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$2" >> "$tr"
  else
    printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s},{"type":"tool_use","name":"%s","input":{}}]}}\n' "$2" "$3" >> "$tr"
  fi
  local out
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$tr")" "$(native "$T")" | node "$G" 2>&1)"
  if [ "$4" = "block" ]; then
    case "$out" in *PREMISE-GATE*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}

# --- the real incident (2026-08-20): a rule sentence carrying a decision menu ---
run_case incident-de '"Im Konflikt gewinnt immer der, der zuletzt loslaesst."' AskUserQuestion block
run_case incident-en '"In a conflict the one who lets go last always wins."' AskUserQuestion block

# --- the combination via written files, and via an operator instruction ---
run_case rule-plus-write '"Der Fader sendet grundsaetzlich absolut, darum baue ich das so."' Write block
run_case rule-plus-instruction '"Ein Motorfader haelt nie von selbst.\n\n1. **Pult 201** hochziehen."' - block

# --- v4 (2026-12-05): a description of what was built, a report "the rule is fixed", and a hedged universal before an
# instruction (the two missed cases: "that is almost always the cable: 1. **...**")
run_case built-description '"The gate now ends with 0 every time, so I write the fixture."' Write allow
run_case rule-report '"The rule is fixed and the diff is clean."' Write allow
# round-2 review of the 2026-12-06 train: the past tense exempted a premise that draws a consequence
run_case past-premise-consequence '"This was always the cable, so I replace it."' Write block
run_case past-narration '"It was always the cable in that rig."' Write allow
run_case hedged-universal '"That is almost always the cable.\n\n1. **Swap** the cable."' - block

# --- the record carries the sentence, early enough for the dispatcher's 300-character record (2026-11-18) ---
tr="$T/sentence.jsonl"
printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s},{"type":"tool_use","name":"Write","input":{}}]}}\n' '"Vorab gelesen. Der Fader sendet grundsaetzlich absolut, darum baue ich das so."' >> "$tr"
out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$tr")" "$(native "$T")" | node "$G" 2>&1)"
reason="$(printf '%s' "$out" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).reason.slice(0,300))}catch(e){}})')"
case "$reason" in
  *'Sentence: "Der Fader sendet grundsaetzlich absolut, darum baue ich das so."'*) ok "the reason's first 300 characters carry the sentence";;
  *) bad "the sentence is missing from the first 300 characters: '${reason:0:200}'";;
esac

# --- negative controls: each half alone stays silent ---
run_case rule-alone '"Im Konflikt gewinnt immer der, der zuletzt loslaesst."' - allow
run_case action-alone '"Layout gebaut, gelintet, 0 Probleme."' Write allow
run_case quoted-rule '"Alex sagte: \"das gewinnt immer der Motor\" — daher die Frage."' AskUserQuestion allow
run_case plain-observation '"Von 270 Hand-Paketen trugen 0 den Pult-Wert."' Write allow
run_case talk-about-the-rule '"Die Formulierung `immer wenn` ist genau das Muster."' Write allow

# --- narration in the perfect tense is NOT a rule (measured false-positive class:
# the first pattern set matched the bare word and blocked 17 % of all real turns) ---
run_case narration-de-never '"Der Watchdog hat den Kommentar nie gesehen, PR-Watch war nie armiert."' Write allow
run_case narration-de-measured '"Die Systemleiste habe ich nie gemessen, das bleibt offen."' Write allow
run_case narration-en-never '"The CI never ran on that branch, the only run is queued."' Write allow
run_case narration-de-immer '"Bisher wurde immer der Einzelfall gefixt, nicht die Klasse."' Write allow

# --- cooldown from the own echo by LABEL (operator 2026-10-10: no codes in the stop lines).
# Behind the dispatcher the gate gets stop_check.label and its line carries no token; the
# cooldown must still hold, and a line of ANOTHER check must not count as its own.
TRIG='{"message":{"role":"assistant","content":[{"type":"text","text":"In a conflict the one who lets go last always wins."},{"type":"tool_use","name":"AskUserQuestion","input":{}}]}}'
echo_case() { # $1 name, $2 echo text (json string), $3 block|allow
  local tr="$T/echo-$1.jsonl" out
  { printf '%s\n' '{"message":{"role":"user","content":"frage"}}' "$TRIG"
    printf '{"message":{"role":"user","content":%s}}\n' "$2"
    printf '%s\n' '{"message":{"role":"user","content":"next"}}' "$TRIG"; } > "$tr"
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s","stop_check":{"label":"PREMISE","marker":"PREMISE-GATE"}}' \
    "$(native "$tr")" "$(native "$T")" | node "$G" 2>&1)"
  if [ "$3" = block ]; then
    case "$out" in *'"echo":"label"'*) ok "$1 blocks and declares the label echo";; *) bad "$1: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows (cooldown)" || bad "$1 blocked inside its cooldown: '$out'"
  fi
}
echo_case label-echo '"Stop hook feedback:\nPREMISE — always wins carries an action"' allow
echo_case label-echo-in-a-list '"Stop hook feedback:\nSTOP-CHECKS (2)\n· CLASS   x\n· PREMISE always wins carries an action"' allow
echo_case legacy-token-echo '"Stop hook feedback:\nPREMISE — x   [PREMISE-GATE]"' allow
echo_case foreign-label-echo '"Stop hook feedback:\nCLASS — premise.cjs changed"' block

# --- a question-tool answer arrives inside the turn (turn-kind.cjs turnWindows, Windows review 2026-11-26). A premise put
# to the operator BEFORE the answer is not judged after it - the decision is made, a late hold changes nothing (replay
# 2026-11-28: 9 more holds, none still open; debt: its place is the question tool's PreToolUse). A premise AFTER the
# answer is judged, with the turn's actions from its start.
answer_case() { # $1 name, $2 prompt between (or -), $3 block|allow
  local tr="$T/answer-$1.jsonl" out
  { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"In a conflict the one who lets go last always wins."},{"type":"tool_use","id":"qa1","name":"AskUserQuestion","input":{}}]}}'
    printf '%s\n' '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"qa1","content":"The user answered: the first"}]}}'
    [ "$2" = "-" ] || printf '{"message":{"role":"user","content":"%s"}}\n' "$2"
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"Done."}]}}'; } > "$tr"
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$tr")" "$(native "$T")" | node "$G" 2>&1)"
  if [ "$3" = block ]; then
    case "$out" in *PREMISE-GATE*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}
answer_case premise-before-answer - allow
answer_case premise-before-a-new-prompt "next thing" allow
tr="$T/answer-write-before.jsonl"
{ printf '%s\n' '{"message":{"role":"user","content":"frage"}}'
  printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"x.md","content":"y"}},{"type":"tool_use","id":"qa2","name":"AskUserQuestion","input":{}}]}}'
  printf '%s\n' '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"qa2","content":"The user answered: go"}]}}'
  printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"In a conflict the one who lets go last always wins."}]}}'; } > "$tr"
out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$tr")" "$(native "$T")" | node "$G" 2>&1)"
# v4 (2026-12-05 replay of 115 single holds: a rule word anywhere plus any write anywhere was 0 of 7 sampled real):
# files written BEFORE the sentence do not rest on it - the sentence came after the work.
case "$out" in "") ok "premise after the answer, files written only before it: allows";; *) bad "earlier write still carries a later sentence: '$out'";; esac

echo
[ "$fail" -eq 0 ] && echo "premise-gate fixtures: ALL passed" || echo "FAILURE"
exit "$fail"
