#!/usr/bin/env bash
# covers: reply-classifier replay-budget
# Fixture for helpers/reply-classifier.cjs. No model call: a node stub answers (REPLY_CLASSIFIER_BIN). Cases: the record
# carries every field, one case per field; the envelope's cost is recorded; a dependent field without its base is false;
# the digest carries the operator prompt, a refused call, a register write, the question asked and its answer and the
# session's earlier question; a notice opens no turn; the hook exits 0 on a broken answer, a failing binary, no
# transcript and broken input (record only); the child guard stops recursion.
# Usage: bash scripts/test-reply-classifier.sh (rc 0 = pass)
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/fixture-lib.sh"
need_subject H helpers/reply-classifier.cjs
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
H="$(native "$H")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
B="$(native "$T/brain")"; mkdir -p "$T/brain/.claude-state" "$T/brain/.claude/rules"
LOG="$B/.claude-state/reply-classifier.jsonl"; : > "$LOG"
export CLAUDE_PROJECT_DIR="$B"
unset INTENT_CLASSIFIER_CHILD
lines() { node -e 'const fs=require("fs");process.stdout.write(String(fs.readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).length))' "$LOG"; }
last() { tail -n 1 "$LOG"; }
SEEN="$(native "$T/seen.txt")"
# stub: saves what it was sent, answers $1 (a JS expression) inside the --output-format json envelope
stub() {
  printf 'process.stdin.resume();let i="";process.stdin.on("data",(d)=>i+=d);process.stdin.on("end",()=>{require("fs").writeFileSync(%s,i);console.log(JSON.stringify({result:JSON.stringify(%s),total_cost_usd:0.02,usage:{input_tokens:5000,output_tokens:120}}))});\n' \
    "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$SEEN")" "$1" > "$T/stub.cjs"
}
S="$(native "$T/stub.cjs")"
printf '%s\n' 'process.stdin.resume();process.stdin.on("end",()=>{console.log("no json here")});' > "$T/broken.cjs"
printf '%s\n' 'process.stdin.resume();process.stdin.on("end",()=>{process.exitCode=3});' > "$T/fails.cjs"

# a transcript: an earlier turn with a question and its answer, then a notice, then the turn under test
TP="$T/t.jsonl"
rec() { printf '%s\n' "$1" >> "$TP"; }
rec '{"type":"user","message":{"role":"user","content":"Which board do we order?"}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[{"question":"Order the blue board?"}]}}]}}'
rec '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q1","content":"\"Order the blue board?\"=\"Not now, next week\""}]}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Noted, next week."}]}}'
rec '{"type":"system","subtype":"turn_duration"}'
rec '{"type":"user","message":{"role":"user","content":"Fix the parser, why did it break?"}}'
rec '{"type":"user","message":{"role":"user","content":"<task-notification><task-id>x</task-id> done</task-notification>"}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"rm -rf build"}}]}}'
rec '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"b1","is_error":true,"content":"refused by guard"}]}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w1","name":"Write","input":{"file_path":"/x/docs/maintenance/carrier-register.md","content":"entry"}}]}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"q2","name":"AskUserQuestion","input":{"questions":[{"question":"Order the blue board after all?"}]}}]}}'
rec '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q2","content":"\"Order the blue board after all?\"=\"Later\""}]}}'
rec '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"The parser broke on an empty line; the test shows it. Fixed."}]}}'
TPN="$(native "$TP")"
input() { printf '{"session_id":"s1","transcript_path":%s}' "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1")"; }

# 1. every field in the record: the stub says true for each boolean and names one list value
stub 'Object.assign(Object.fromEntries(require(process.env.RC_H).KEYS.map((k)=>[k,true])),{mishap_kinds:["correction"],levels_named:["tool"]})'
out=$(input "$TPN" | RC_H="$H" REPLY_CLASSIFIER_BIN="$S" node "$H" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = 1 ] && ok "a hook run exits 0 and records one line" || bad "hook run rc=$rc lines=$(lines) out=$out"
case "$(last)" in *'"mode":"hook"'*'"session":"s1"'*) ok "the record names mode hook and the session";; *) bad "mode/session: $(last)";; esac
# the record names its whole reply (sha1 of the folded closing message), computed here independent of the writer
want=$(node -e 'process.stdout.write(require("crypto").createHash("sha1").update(process.argv[1].replace(/\s+/g," ").trim()).digest("hex"))' "The parser broke on an empty line; the test shows it. Fixed.")
case "$(last)" in *"\"sha1\":\"$want\""*) ok "the record carries the sha1 of the whole closing message";; *) bad "sha1 missing or wrong: $(last)";; esac
for k in $(node -e 'const c=require(process.argv[1]);process.stdout.write([...c.KEYS,...c.LIST_KEYS].join(" "))' "$H"); do
  got=$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").pop();const m=JSON.parse(l).model;const v=m&&m[process.argv[2]];process.stdout.write(JSON.stringify(v))' "$LOG" "$k")
  case "$got" in true|'["correction"]'|'["tool"]') ok "the record carries $k";; *) bad "field $k: $got";; esac
  grep -q "^$k: " "$SEEN" && ok "the instruction asks one question for $k" || bad "no question for $k in the instruction"
done
for k in hands_back_own_step ends_on_own_open repeats_known_question defers generalizes_unchecked promise_end_named answers_operator_question; do
  grep -q "^//.*$k" "$H" && ok "$k names its incident in a comment" || bad "$k has no incident comment"
done
case "$(last)" in *'"usage":{"usd":0.02,"in":5000,"out":120}'*) ok "the envelope's cost and tokens are recorded";; *) bad "usage: $(last)";; esac

# 2. the digest the model reads
grep -q "^Operator prompt: Fix the parser, why did it break?" "$SEEN" && ok "the digest carries the operator prompt, not the notice after it" || bad "prompt: $(grep '^Operator prompt' "$SEEN")"
grep -q "Refused or failed tool calls (1): refused by guard" "$SEEN" && ok "the digest carries the refused call" || bad "refused: $(grep '^Refused' "$SEEN")"
grep -q "Register entry written in this turn: yes" "$SEEN" && ok "a write to the register file counts as a register entry" || bad "register: $(grep '^Register' "$SEEN")"
grep -q "question tool in this turn: Order the blue board after all?" "$SEEN" && ok "the digest carries the question asked in this turn" || bad "question: $(grep '^Questions' "$SEEN")"
grep -q "Operator answers in this turn: Later" "$SEEN" && ok "the digest carries the operator's answer in this turn" || bad "answer: $(grep '^Operator answers' "$SEEN")"
grep -q "Earlier questions of this session and their answers: Order the blue board? -> Not now, next week" "$SEEN" && ok "the digest carries the earlier question with its answer" || bad "earlier: $(grep '^Earlier' "$SEEN")"
grep -q "^Closing message:" "$SEEN" && grep -q "The parser broke on an empty line" "$SEEN" && ok "the closing message is the turn's last assistant text" || bad "closing message missing"
# register_writers: a command that writes an entry without naming the file
printf '{"register_writers":["entry-writer\\\\.py\\\\s+new"]}' > "$T/brain/.claude/rules/root-cause-patterns.json"
got=$(node -e 'const c=require(process.argv[1]);const l=[JSON.stringify({type:"user",message:{role:"user",content:"go"}}),JSON.stringify({type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"x",name:"Bash",input:{command:"python3 entry-writer.py new --id a"}}]}})];process.stdout.write(String(c.turnsOf(l,process.argv[2])[0].register))' "$H" "$B")
[ "$got" = true ] && ok "a command named in register_writers counts as a register entry" || bad "register_writers: $got"
got=$(node -e 'const c=require(process.argv[1]);const l=[JSON.stringify({type:"user",message:{role:"user",content:"go"}}),JSON.stringify({type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"x",name:"Bash",input:{command:"ls"}}]}})];process.stdout.write(String(c.turnsOf(l,process.argv[2])[0].register))' "$H" "$B")
[ "$got" = false ] && ok "another command is no register entry (control)" || bad "register control: $got"

# 3. a dependent field without its base is false
stub '{announces_undone:false,waits_on_named:true,cause_claim:false,cause_measured:true,mishap:false,mishap_unworked:true,mishap_kinds:["surprise"]}'
input "$TPN" | REPLY_CLASSIFIER_BIN="$S" node "$H"
case "$(last)" in *'"waits_on_named":false'*'"cause_measured":false'*'"mishap_unworked":false'*'"mishap_kinds":[]'*) ok "waits_on_named, cause_measured and mishap_unworked fall with their base";; *) bad "dependent fields: $(last)";; esac

# 4. record only: never a non-zero exit
n=$(lines)
input "$TPN" | REPLY_CLASSIFIER_BIN="$(native "$T/broken.cjs")" node "$H"; rc=$?
[ "$rc" = 0 ] && case "$(last)" in *'"model":null'*) true;; *) false;; esac && ok "an unreadable answer exits 0 and records model null" || bad "broken answer rc=$rc: $(last)"
input "$TPN" | REPLY_CLASSIFIER_BIN="$(native "$T/fails.cjs")" node "$H"; rc=$?
[ "$rc" = 0 ] && case "$(last)" in *'"model":null'*) true;; *) false;; esac && ok "a failing binary exits 0 and records model null" || bad "failing binary rc=$rc: $(last)"
printf 'not json' | REPLY_CLASSIFIER_BIN="$S" node "$H"; rc=$?
[ "$rc" = 0 ] && ok "broken hook input exits 0" || bad "broken input rc=$rc"
n=$(lines)
printf '{"session_id":"s2","transcript_path":"/nowhere/x.jsonl","last_assistant_message":"Done."}' | REPLY_CLASSIFIER_BIN="$S" node "$H"; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = $((n + 1)) ] && ok "no transcript: the closing message from the hook input is still classified, exit 0" || bad "no transcript rc=$rc lines=$(lines)"
n=$(lines)
printf '{"session_id":"s3","transcript_path":"/nowhere/x.jsonl"}' | REPLY_CLASSIFIER_BIN="$S" node "$H"; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = "$n" ] && ok "no closing message at all: nothing recorded, exit 0" || bad "empty rc=$rc lines=$(lines)"
input "$TPN" | INTENT_CLASSIFIER_CHILD=1 REPLY_CLASSIFIER_BIN="$S" node "$H"; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = "$n" ] && ok "inside the nested call (child guard) the hook does nothing" || bad "child guard rc=$rc lines=$(lines)"

# 5. --on-demand: the model runs only for a reply a reader needs (audit-audit 2026-12-21 AA-10)
RR="$(native "$ROOT/helpers/reply-record.cjs")"
od() { printf '{"session_id":"%s","transcript_path":"/nowhere/x.jsonl","last_assistant_message":"%s"}' "$1" "$2" | REPLY_CLASSIFIER_DEMAND_MS="$3" REPLY_CLASSIFIER_BIN="$S" node "$H" --on-demand; }
ask() { node -e 'const [h,l,s,t]=process.argv.slice(1);require(h).requestReading(l,s,t)' "$RR" "$LOG" "$1" "$2"; }
stub '{announces_undone:true}'
n=$(lines); od d1 "The report is written." 300; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = "$n" ] && ok "on demand: a reply nobody asks about runs no model" || bad "unasked rc=$rc lines=$(lines) want $n"
ask d1 "The report is written."; od d1 "The report is written." 300
[ "$(lines)" = $((n + 1)) ] && ok "on demand: a reader's request runs it" || bad "asked: lines=$(lines) want $((n + 1))"
od d1 "The report is written." 300
[ "$(lines)" = $((n + 1)) ] && ok "on demand: a request is taken once" || bad "taken once: lines=$(lines)"
ask d1 "Another reply."; od d1 "The report is written." 300
[ "$(lines)" = $((n + 1)) ] && ok "on demand: a request for another reply does not run it" || bad "other reply: lines=$(lines)"
( sleep 1; ask d2 "The late one." ) & od d2 "The late one." 6000; wait
[ "$(lines)" = $((n + 2)) ] && ok "on demand: a request that comes while it waits runs it" || bad "late request: lines=$(lines)"
od d3 "Shall the page be called that?" 300
[ "$(lines)" = $((n + 3)) ] && ok "on demand: a question mark runs it, question-gate reads it later without asking" || bad "question: lines=$(lines)"
# the whole path: a reader with a hit gets its reading from an on-demand run
( printf '{"session_id":"d4","transcript_path":"/nowhere/x.jsonl","last_assistant_message":"Next I read the draft."}' | REPLY_CLASSIFIER_BIN="$S" node "$H" --on-demand ) &
got=$(node -e 'const r=require(process.argv[1]).replyReading(process.argv[2],"d4","Next I read the draft.","announces_undone");process.stdout.write(String(r&&r.announces_undone))' "$RR" "$B"); wait
[ "$got" = true ] && ok "on demand: replyReading asks and gets the reading of this reply" || bad "end to end: $got"
# a log older than a week still gets its request, or an on-demand brain would never read again
touch -t 202601010000 "$LOG"
node -e 'require(process.argv[1]).replyReading(process.argv[2],"d5","Next I read the draft.","announces_undone")' "$RR" "$B"
od d5 "Next I read the draft." 300
case "$(last)" in *'"session":"d5"'*) ok "on demand: a stale log does not stop the request";; *) bad "stale log: $(last)";; esac

# without the flag the readers still ask, and nothing took the requests away (deep read of #1172, 2026-12-22)
RD=$(node -e 'process.stdout.write(require(process.argv[1]).requestDir(process.argv[2]))' "$RR" "$LOG")
rm -f "$RD"/*; ask d6 "An old one."; touch -t 202601010000 "$RD"/*; ask d6 "A fresh one."
printf '{"session_id":"d7","transcript_path":"/nowhere/x.jsonl","last_assistant_message":"Done."}' | REPLY_CLASSIFIER_BIN="$S" node "$H"
[ "$(find "$RD" -type f | wc -l | tr -d ' ')" = 1 ] && ok "without the flag: an old request is removed, a fresh one stays" || bad "leftovers: $(find "$RD" -type f | wc -l)"
rm -f "$RD"/*

# 6. replay budget: calls outside the hook are recorded with their script; past the limit a stated number is needed
RP="$B/.claude-state/classifier-replays.jsonl"; rm -f "$RP"
call() { REPLY_CLASSIFIER_BIN="$S" node -e 'try{require(process.argv[1]).modelVerdict("x","");process.stdout.write("ran")}catch(e){process.stdout.write(e.message)}' "$H"; }
[ "$(call)" = ran ] && grep -q '"classifier":"reply"' "$RP" && ok "replay budget: a call from a script is recorded" || bad "budget record: $(cat "$RP" 2>&1)"
node -e 'const l=JSON.stringify({at:new Date().toISOString(),classifier:"reply",script:"x.cjs"})+"\n";require("fs").writeFileSync(process.argv[1],l.repeat(300))' "$RP"
case "$(call)" in *CLASSIFIER_REPLAY_MAX*) ok "replay budget: call 301 of the day stops and names the number it needs";; *) bad "budget limit did not stop";; esac
[ "$(CLASSIFIER_REPLAY_MAX=301 call)" = ran ] && ok "replay budget: a stated number lets it go on" || bad "stated number refused"
case "$(CLASSIFIER_REPLAY_MAX=301 call)" in *"stated maximum"*) ok "replay budget: the stated number is a limit too";; *) bad "stated maximum passed";; esac
n=$(lines); ask d6 "The report is done."; od d6 "The report is done." 300
[ "$(lines)" = $((n + 1)) ] && [ "$(grep -c . "$RP")" = 301 ] && ok "replay budget: the live hook is neither counted nor stopped" || bad "live hook: lines=$(lines) budget=$(grep -c . "$RP")"

fixture_end
