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
ST="$T/brain/.claude-state/mode-owed/s1.json"
ev() { # $1 tool, $2 extra json fields -> hook input on stdin of $3 (script) with arg $4
  printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","tool_name":"%s"%s}' "$TP" "$B" "$1" "${2:-}"; }
Q='"tool_use_id":"q1","tool_input":{"questions":[{"question":"Which shop for the filament?","options":[]}]}'
QM='"tool_use_id":"q2","tool_input":{"questions":[{"question":"Continue autonomously?","options":[]}]}'

ev AskUserQuestion ",$Q" | node "$MO" post
grep -q '"owed":true' "$ST" 2>/dev/null && ok "an answered round in a dialog the operator opened owes the mode question" || bad "debt not recorded"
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
[ -e "$ST" ] && bad "the mode question did not clear the debt" || ok "asking the mode question clears the debt"
# a newer operator prompt ends the debt: the work it orders is not held
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
held=0; for i in 1 2 3; do out=$(ev Bash ",\"tool_input\":{\"command\":\"n$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "a newer operator prompt ends the debt" || bad "held $held after a newer prompt"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
[ -z "$out" ] && ok "a newer plain prompt answered without a call owes nothing at the turn end" || bad "turn end held after a newer prompt: $out"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
# a debt left from an earlier prompt is not renewed by an ordinary question of a newer one
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "fix the readme" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$ST" && bad "an ordinary question renewed the old debt" || ok "an ordinary question of a newer prompt does not renew the old debt"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
# the newer prompt asks again what is open: its lookups are not held, and with nothing more open the turn still owes the question
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"; user "what is open for me?" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
held=0; for i in 1 2 3; do out=$(ev Bash ",\"tool_input\":{\"command\":\"look$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "asked again what is open: the lookups are not held" || bad "asked again: $held lookups held"
out=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop)
case "$out" in *MODE-OWED*) ok "asked again, nothing more open: the turn end still owes the mode question";; *) bad "the closing mode question was lost: '$out'";; esac
ev AskUserQuestion ",$Q" | node "$MO" post; grep -qs '"owed":true' "$ST" && ok "its answers owe the mode question anew" || bad "the second dialog owes nothing"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
# "stay interactive" answered: one more question in the same turn owes no second mode question
cp "$T/t.jsonl" "$T/keep.jsonl"
node -e 'const q="Continue autonomously?",t="2026-11-23T10:0";const a={type:"assistant",timestamp:t+"6:00Z",message:{role:"assistant",content:[{type:"tool_use",id:"m1",name:"AskUserQuestion",input:{questions:[{question:q,header:"mode-confirm",options:[{label:"Go on autonomously"},{label:"Stay interactive"}]}]}}]}};const u={type:"user",timestamp:t+"7:00Z",toolUseResult:{answers:{[q]:"Stay interactive"}},message:{role:"user",content:[{type:"tool_result",tool_use_id:"m1",content:"Your questions have been answered: \""+q+"\"=\"Stay interactive\"."}]}};console.log(JSON.stringify(a)+"\n"+JSON.stringify(u))' >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$ST" && bad "owed again after 'stay interactive'" || ok "after 'stay interactive' nothing is owed"
rm -rf "$T/brain/.claude-state/mode-owed"; user "what is open for me?" 2026-11-23T10:08:00Z >> "$T/t.jsonl"
ev AskUserQuestion ",$Q" | node "$MO" post
grep -qs '"owed":true' "$ST" && bad "the next prompt owed it after 'stay interactive'" || ok "... nor does the next prompt that asks what is open"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
# a background task that wakes the run: nobody is there to answer, its calls are not held; an event inside the asking turn changes nothing
ev AskUserQuestion ",$Q" | node "$MO" post
cp "$T/t.jsonl" "$T/keep.jsonl"
work() { held=0; for i in 1 2 3 4; do out=$(ev Bash ",\"tool_input\":{\"command\":\"$1$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done; }
N='<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>'
printf '{"type":"attachment","timestamp":"2026-11-23T10:06:00Z","attachment":{"type":"queued_command","commandMode":"task-notification","prompt":"%s","origin":{"kind":"task-notification"}}}\n' "$N" >> "$T/t.jsonl"
work in; [ "$held" = 3 ] && ok "an event inside the asking turn leaves the hold" || bad "event inside the turn: $held of 4 held, expected 3"
rm -rf "$T/brain/.claude-state/mode-owed"; ev AskUserQuestion ",$Q" | node "$MO" post
printf '{"type":"user","timestamp":"2026-11-23T10:07:00Z","origin":{"kind":"task-notification"},"message":{"role":"user","content":"%s"}}\n' "$N" >> "$T/t.jsonl"
work wake; [ "$held" = 0 ] && ok "a turn a background task opened is not held" || bad "background turn: $held of 4 held"
[ -e "$ST" ] && ok "... and the debt stays for the next prompt" || bad "the background turn dropped the debt"
turn_end() { printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","stop_hook_active":false}' "$TP" "$B" | node "$MO" stop; }
out=$(turn_end); [ -z "$out" ] && ok "... nor is its turn end held" || bad "turn end of a background turn held: $out"
mv "$T/keep.jsonl" "$T/t.jsonl"; rm -rf "$T/brain/.claude-state/mode-owed"
# a transcript that cannot be read: the calls run on, the turn end still asks once (Windows second look at #1360)
ev AskUserQuestion ",$Q" | node "$MO" post; keep="$TP"; TP="$keep.gone"
held=0; for i in 1 2 3; do out=$(ev Bash ",\"tool_input\":{\"command\":\"blind$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "an unreadable transcript holds no call" || bad "unreadable transcript: $held calls held"
out=$(turn_end); case "$out" in *MODE-OWED*) ok "... and the turn end still asks";; *) bad "unreadable transcript: the turn end asks nothing";; esac
TP="$keep"; rm -rf "$T/brain/.claude-state/mode-owed"
# eight calls of one message run their hooks at the same time: each held one passes when it is re-issued
ev AskUserQuestion ",$Q" | node "$MO" post; ev Bash ',"tool_input":{"command":"free"}' | node "$AG" > /dev/null
for i in 1 2 3 4 5 6 7 8; do ev Bash ",\"tool_input\":{\"command\":\"par$i\"}" | node "$AG" > "$T/par$i" & done; wait
n=$(grep -l MODE-OWED "$T"/par[1-8] | wc -l | tr -d ' '); work par; for i in 5 6 7 8; do out=$(ev Bash ",\"tool_input\":{\"command\":\"par$i\"}" | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$n" = 8 ] && [ "$held" = 0 ] && ok "eight calls held at the same time all pass when re-issued" || bad "parallel: $n of 8 held, $held held again"
# a second answered round starts anew: one free call, and what round 1 held is held again
ev AskUserQuestion ",$Q" | node "$MO" post; out=$(ev Bash ',"tool_input":{"command":"free2"}' | node "$AG"); out2=$(ev Bash ',"tool_input":{"command":"par1"}' | node "$AG")
case "$out|$out2" in *MODE-OWED*"|"*) bad "the second round has no free call";; *"|"*MODE-OWED*) ok "a second round has its free call and holds round 1's calls again";; *) bad "a call held in round 1 passes in round 2";; esac
# the turn end was held once, the operator asks again, nothing more is open: the question is owed again, once
out=$(turn_end); case "$out" in *MODE-OWED*) ;; *) bad "control: the first turn end is not held";; esac
cp "$T/t.jsonl" "$T/keep.jsonl"; user "anything else open for me?" 2099-01-01T00:00:00Z >> "$T/t.jsonl"
out=$(turn_end); case "$out" in *MODE-OWED*) ok "asked again after a held turn end: the question is owed again";; *) bad "asked again after a held turn end: lost";; esac
mv "$T/keep.jsonl" "$T/t.jsonl"
# another session's debt is not touched
ev Bash ',"tool_input":{"command":"other"}' | sed 's/"session_id":"s1"/"session_id":"s9"/' | node "$AG" > /dev/null; ev AskUserQuestion ",$QM" | sed 's/"session_id":"s1"/"session_id":"s9"/' | node "$MO" post
[ -e "$ST" ] && ok "a second session's mode question leaves this one's debt" || bad "a second session cleared this one's debt"
held=0; for x in Skill ExitPlanMode; do out=$(ev $x ',"tool_input":{}' | node "$AG"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "a skill and the plan dialog pass" || bad "$held of Skill, ExitPlanMode held"
rm -rf "$T/brain/.claude-state/mode-owed"
# a dialog the operator did not open: no "what is open" prompt
user "fix the readme" 2026-11-23T11:00:00Z > "$T/t2.jsonl"
printf '{"session_id":"s2","transcript_path":"%s","cwd":"%s","tool_name":"AskUserQuestion",%s}' "$(native "$T/t2.jsonl")" "$B" "$Q" | node "$MO" post
[ -e "$T/brain/.claude-state/mode-owed/s2.json" ] && bad "a round outside an opened dialog owed the mode question" || ok "no opened dialog, nothing owed"
# Negative control: autonomous-gate without the mode-owed call does not hold (the incident: 40 work calls ran on)
sed '/mode-owed.cjs/d' "$_D/../helpers/autonomous-gate.cjs" > "$T/brain/ag-mutant.cjs"; cp "$_D/../helpers/"*.cjs "$T/brain/" 2>/dev/null; cp "$T/brain/ag-mutant.cjs" "$T/brain/autonomous-gate.cjs"
cp "$_D/../session-areas.json" "$T/" 2>/dev/null || true
ev AskUserQuestion ",$Q" | node "$MO" post
held=0; for t in Bash Bash Bash Bash Bash; do out=$(ev "$t" ',"tool_input":{"command":"x"}' | node "$(native "$T/brain/autonomous-gate.cjs")"); case "$out" in *MODE-OWED*) held=$((held+1));; esac; done
[ "$held" = 0 ] && ok "control: without the call the work runs on unheld (the incident)" || bad "control held $held"
[ "$fail" = 0 ] && echo "test-mode-owed: all checks passed" || { echo "test-mode-owed: FAILED"; exit 1; }
