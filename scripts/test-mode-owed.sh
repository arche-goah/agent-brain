#!/usr/bin/env bash
# covers: mode-owed autonomous-gate
# Fixture for helpers/mode-owed.cjs (2026-11-23: an operator asked what was open in an autonomous run; three question
# rounds, about 40 work calls between them, the mode question never asked).
# Must hold: after an answered round in a dialog the operator opened, every non-reading call from the 2nd on (through
# autonomous-gate, no extra process), until the mode question is asked; a turn end with the mode question owed is held once.
# Must pass: the question tool and reads, the first call, the identical re-issue, a call that opens a dialog of its own, a
# sub-agent, all work after a newer operator prompt; a mode question clears the debt, a round answered in a dialog the
# operator did NOT open (no "what is open" prompt) owes nothing.
# Usage: bash scripts/test-mode-owed.sh   (exit 0 = pass)
set -u
# The mode is set by its words here (the latch before the mode-confirm answer); the confirmation: test-mode-confirm.sh.
export MODE_READING=words
_D="$(cd "$(dirname "$0")" && pwd)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
MO="$(native "$_D/../helpers/mode-owed.cjs")"
AG="$(native "$_D/../helpers/autonomous-gate.cjs")"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$2" "$(js "$1")"; }
B="$(native "$T/brain")"; mkdir -p "$T/brain/.claude"
export CLAUDE_PROJECT_DIR="$B" HOME="$(native "$T/home")" USERPROFILE="$(native "$T/home")"
TP="$(native "$T/t.jsonl")"
{ user "work through them on your own, autonomously" 2026-11-23T10:00:00Z; user "what is open for me?" 2026-11-23T10:05:00Z; } > "$T/t.jsonl"
ev() { # $1 tool, $2 extra json fields -> hook input on stdin of $3 (script) with arg $4
  printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","tool_name":"%s"%s}' "$TP" "$B" "$1" "${2:-}"; }
Q='"tool_use_id":"q1","tool_input":{"questions":[{"question":"Which shop for the filament?","options":[]}]}'
QM='"tool_use_id":"q2","tool_input":{"questions":[{"question":"Continue autonomously?","options":[]}]}'

ev AskUserQuestion ",$Q" | node "$MO" post
grep -q '"owed":true' "$T/brain/.claude-state/mode-owed.json" 2>/dev/null && ok "an answered round in a dialog the operator opened owes the mode question" || bad "debt not recorded"
held=""; i=0; for t in Read Grep Bash Edit Bash Write; do i=$((i+1)); out=$(ev "$t" ",\"tool_input\":{\"command\":\"x$i\",\"file_path\":\"/x$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held="$held $t";; esac; done
[ "$held" = " Edit Bash Write" ] && ok "reads pass uncounted, the first other call passes, every further one is held" || bad "holds:$held"
out=$(ev Write ',"tool_input":{"command":"x6","file_path":"/x6"}' | node "$AG"); case "$out" in *MODE-OWED*) bad "the identical re-issue was held";; *) ok "the identical re-issue passes";; esac
held=0; for r in 1 2; do for m in 1 2; do out=$(ev Bash ",\"tool_input\":{\"command\":\"gh pr view $m\",\"description\":\"round $r\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done; done
[ "$held" = 2 ] && ok "two held calls re-issued together both pass, with another description too" || bad "two calls re-issued together: $held holds of 4, expected 2"
out=$(ev Edit ",\"tool_input\":{\"file_path\":\"$B/.claude/rules/autonomous-patterns.json\"}" | node "$AG"); case "$out" in *MODE-OWED*) bad "an edit of the gate's own words, open only in this turn, was held";; *) ok "an edit of the gate's own words passes in this turn";; esac
out=$(ev Bash ',"tool_input":{"command":"y"}' | node "$AG"); case "$out" in *MODE-OWED*) ok "the next call after a re-issue is held again";; *) bad "a re-issue opened the rest of the round (the incident of 2027-01-01)";; esac
out=$(ev Edit ",\"tool_input\":{\"file_path\":\"$B/.claude/settings.json\"}" | node "$AG"); case "$out" in *MODE-OWED*) bad "a step that opens a dialog was held";; *) ok "a step that opens a dialog of its own passes";; esac
out=$(ev Bash ',"agent_id":"a1","tool_input":{"command":"z"}' | node "$AG"); case "$out" in *MODE-OWED*) bad "a sub-agent was held";; *) ok "a sub-agent is not held";; esac
out=$(ev AskUserQuestion ",$Q" | node "$AG"); case "$out" in *MODE-OWED*) bad "the question tool was held";; *) ok "the question tool passes";; esac
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
case "$out" in *MODE-OWED*) ok "a turn end with the mode question owed is held";; *) bad "turn end not held: '$out'";; esac
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
[ -z "$out" ] && ok "the turn end is held once per round" || bad "turn end held twice"
ev AskUserQuestion ",$QM" | node "$MO" post
grep -q '"s1"' "$T/brain/.claude-state/mode-owed.json" && bad "the mode question did not clear the debt" || ok "asking the mode question clears the debt"
# a newer operator prompt ends the debt: the work it orders is not held
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
held=0; for i in 1 2 3; do out=$(ev Bash ",\"tool_input\":{\"command\":\"n$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "a newer operator prompt ends the debt" || bad "held $held after a newer prompt"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -f "$T/brain/.claude-state/mode-owed.json"
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
[ -z "$out" ] && ok "a newer plain prompt answered without a call owes nothing at the turn end" || bad "turn end held after a newer prompt: $out"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -f "$T/brain/.claude-state/mode-owed.json"
# a debt left from an earlier prompt is not renewed by an ordinary question of a newer one
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$T/brain/.claude-state/mode-owed.json" && bad "an ordinary question renewed the old debt" || ok "an ordinary question of a newer prompt does not renew the old debt"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -f "$T/brain/.claude-state/mode-owed.json"
# the newer prompt asks again what is open: its lookups are not held, and with nothing more open the turn still owes the question
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "what is open for me?" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
held=0; for i in 1 2 3; do out=$(ev Bash ",\"tool_input\":{\"command\":\"look$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "asked again what is open: the lookups are not held" || bad "asked again: $held lookups held"
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
case "$out" in *MODE-OWED*) ok "asked again, nothing more open: the turn end still owes the mode question";; *) bad "the closing mode question was lost: '$out'";; esac
ev AskUserQuestion ",$Q" | node "$MO" post; grep -qs '"owed":true' "$T/brain/.claude-state/mode-owed.json" && ok "its answers owe the mode question anew" || bad "the second dialog owes nothing"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -f "$T/brain/.claude-state/mode-owed.json"
# "stay interactive" answered: one more question in the same turn owes no second mode question
cp "$T/t.jsonl" "$T/keep.jsonl"
node -e 'const q="Continue autonomously?",t="2026-11-23T10:0";const a={type:"assistant",timestamp:t+"6:00Z",message:{role:"assistant",content:[{type:"tool_use",id:"m1",name:"AskUserQuestion",input:{questions:[{question:q,header:"mode-confirm",options:[{label:"Go on autonomously"},{label:"Stay interactive"}]}]}}]}};const u={type:"user",timestamp:t+"7:00Z",toolUseResult:{answers:{[q]:"Stay interactive"}},message:{role:"user",content:[{type:"tool_result",tool_use_id:"m1",content:"Your questions have been answered: \""+q+"\"=\"Stay interactive\"."}]}};console.log(JSON.stringify(a)+"\n"+JSON.stringify(u))' >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$T/brain/.claude-state/mode-owed.json" && bad "owed again after 'stay interactive'" || ok "after 'stay interactive' nothing is owed"
rm -f "$T/brain/.claude-state/mode-owed.json"; user "what is open for me?" 2026-11-23T10:08:00Z >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$T/brain/.claude-state/mode-owed.json" && bad "the next prompt owed it after 'stay interactive'" || ok "... nor does the next prompt that asks what is open"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -f "$T/brain/.claude-state/mode-owed.json"
# a dialog the operator did not open: no "what is open" prompt
user "fix the readme" 2026-11-23T11:00:00Z > "$T/t2.jsonl"
printf '{"session_id":"s2","transcript_path":"%s","cwd":"%s","tool_name":"AskUserQuestion",%s}' "$(native "$T/t2.jsonl")" "$B" "$Q" | node "$MO" post
grep -qs '"s2"' "$T/brain/.claude-state/mode-owed.json" && bad "a round outside an opened dialog owed the mode question" || ok "no opened dialog, nothing owed"
# Negative control: autonomous-gate without the mode-owed call does not hold (the incident: 40 work calls ran on)
sed '/mode-owed.cjs/d' "$_D/../helpers/autonomous-gate.cjs" > "$T/brain/ag-mutant.cjs"; cp "$_D/../helpers/"*.cjs "$T/brain/" 2>/dev/null; cp "$T/brain/ag-mutant.cjs" "$T/brain/autonomous-gate.cjs"
cp "$_D/../session-areas.json" "$T/" 2>/dev/null || true
ev AskUserQuestion ",$Q" | node "$MO" post
held=0; for t in Bash Bash Bash Bash Bash; do out=$(ev "$t" ',"tool_input":{"command":"x"}' | node "$(native "$T/brain/autonomous-gate.cjs")"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "control: without the call the work runs on unheld (the incident)" || bad "control held $held"
[ "$fail" = 0 ] && echo "test-mode-owed: all checks passed" || { echo "test-mode-owed: FAILED"; exit 1; }
