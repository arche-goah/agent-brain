#!/usr/bin/env bash
# covers: intent-classifier
# Fixture for helpers/intent-classifier.cjs. No model call: a node stub answers. Cases: a disagreement between words
# and model is reported, an unreadable answer fails open, the child guard stops recursion, a hook run logs one line,
# a question-tool answer is logged with its question and note, a background notice is not classified, and the line
# written is the one autonomous-mode.cjs modelSays reads back; the five recorded fields of 2026-12-11. Usage: bash scripts/test-intent-classifier.sh (rc 0 = pass)
set -u
here=$(cd "$(dirname "$0")" && pwd)
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
H="$(native "$here/../helpers/intent-classifier.cjs")"
AM="$(native "$here/../helpers/autonomous-mode.cjs")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
B="$(native "$T/brain")"; mkdir -p "$T/brain/.claude-state"
LOG="$B/.claude-state/intent-classifier.jsonl"; : > "$LOG"
export CLAUDE_PROJECT_DIR="$B"
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
lines() { node -e 'const fs=require("fs");process.stdout.write(String(fs.readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).length))' "$LOG"; }

# stub: asks_open true for any message, everything else false; and a broken one
printf '%s\n' 'process.stdin.resume();process.stdin.on("end",()=>{console.log(JSON.stringify({asks_open:true,mode_on:false,mode_off:false,correction:false,condition:false,orders_task:false}))});' > "$T/stub.cjs"
printf '%s\n' 'process.stdin.resume();process.stdin.on("end",()=>{console.log("no json here")});' > "$T/broken.cjs"
S="$(native "$T/stub.cjs")"; BR="$(native "$T/broken.cjs")"

out=$(INTENT_CLASSIFIER_BIN="$S" node -e '
const c = require(process.argv[1]);
const t = "is there something you need me for?";
const w = c.wordVerdict(t), m = c.modelVerdict(t);
process.stdout.write(JSON.stringify({d: c.differ(w, m)}));' "$H")
case "$out" in *'"d":["asks_open"]'*) ok "a phrasing the words miss and the model reads is reported as a disagreement";; *) bad "disagreement: $out";; esac

out=$(INTENT_CLASSIFIER_BIN="$BR" node -e 'process.stdout.write(String(require(process.argv[1]).modelVerdict("x")))' "$H")
[ "$out" = "null" ] && ok "an unreadable model answer is null (fails open)" || bad "broken answer: $out"

printf '{"prompt":"what is up?","session_id":"t"}' | INTENT_CLASSIFIER_CHILD=1 INTENT_CLASSIFIER_BIN="$S" node "$H"
[ "$(lines)" = 0 ] && ok "inside the nested call (child guard) the hook does nothing" || bad "child guard wrote a line"

printf '{"prompt":"is there something you need me for?","session_id":"sess-x"}' | INTENT_CLASSIFIER_BIN="$S" node "$H"; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = 1 ] && ok "a hook run exits 0 and logs one line" || bad "hook run rc=$rc lines $(lines)"

# the record round trip: what the hook wrote is what the gates read (same session, prompt in the window, same text)
at=$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n");process.stdout.write(JSON.parse(l[0]).at)' "$LOG")
got=$(node -e '
const am = require(process.argv[1]);
const ts = new Date(Date.parse(process.argv[2]) - 2000).toISOString();
const tp = "/x/sess-x.jsonl";
process.stdout.write([am.modelSays("asks_open", tp, process.argv[3], ts, "is there something you need me for?"),
  am.modelSays("asks_open", "/x/other.jsonl", process.argv[3], ts, "is there something you need me for?"),
  am.modelSays("asks_open", tp, process.argv[3], ts, "a different prompt")].map(String).join(","));' "$AM" "$at" "$B")
[ "$got" = "true,null,null" ] && ok "modelSays reads the record back; another session or prompt is no record" || bad "round trip: $got"

printf '{"prompt":"x","session_id":"sess-f"}' | INTENT_CLASSIFIER_BIN="$BR" node "$H"
case "$(tail -n 1 "$LOG")" in *'"model":null'*) ok "a failed call is logged with model null (readers fall back to the words)";; *) bad "failed call line: $(tail -n 1 "$LOG")";; esac

printf '{"tool_name":"AskUserQuestion","session_id":"sess-a","tool_input":{"questions":[]},"tool_response":{"answers":{"Tag now?":"After the two PRs"},"annotations":{"Tag now?":{"notes":"only then"}}}}' \
  | INTENT_CLASSIFIER_BIN="$S" node "$H"
case "$(tail -n 1 "$LOG")" in *'"mode":"answer"'*'Answer: After the two PRs'*'Note: only then'*) ok "a question-tool answer is logged as mode answer, with its question and note";; *) bad "answer line: $(tail -n 1 "$LOG")";; esac
# 2026-12-17: a dialog with two questions that begin alike - each answer is judged alone, by a record found by its question
printf '%s\n' 'let d="";process.stdin.on("data",(c)=>{d+=c});process.stdin.on("end",()=>{const on=/Answer: yes, work on autonomously/.test(d);console.log(JSON.stringify({asks_open:false,mode_change:on,mode_on:on,mode_off:false}))});' > "$T/two.cjs"
q1="What shall happen with the old list once the new one stands?"; q2="What shall happen with the old context check at the turn end?"
n1=$(lines)
printf '{"tool_name":"AskUserQuestion","session_id":"sess-two","tool_input":{"questions":[]},"tool_response":{"answers":{"%s":"yes, work on autonomously","%s":"keep it, I say so when I want autonomous"},"annotations":{"%s":{"notes":"only here"}}}}' "$q1" "$q2" "$q2" \
  | INTENT_CLASSIFIER_BIN="$(native "$T/two.cjs")" node "$H"; rc=$?
[ "$rc" = 0 ] && [ "$(lines)" = $((n1 + 2)) ] && ok "a dialog with two questions writes one record per answer" || bad "two questions: rc=$rc, $n1 to $(lines) lines"
got=$(node -e '
const am = require(process.argv[1]), [b, q1, q2] = process.argv.slice(2);
const l = am.intents("/x/sess-two.jsonl", b, "answer"), ts = new Date(Math.min(...l.map((r) => r.at)) - 1000).toISOString();
process.stdout.write([q1, q2, "What shall happen with the old"].map((q) => { const m = am.intentFor(l, ts, `Question: ${q}`); return m ? m.mode_on : "none"; }).join(","));' "$AM" "$B" "$q1" "$q2")
[ "${got#true,false}" != "$got" ] && ok "each answer is read by its own record, though both questions begin alike" || bad "own records: $got"
grep -q "Note: only here" "$LOG" && ok "the note goes with its own question" || bad "note lost"
n1=$(lines)
printf '{"tool_name":"AskUserQuestion","session_id":"sess-a","tool_input":{"questions":[]},"tool_response":{"answers":{}}}' | INTENT_CLASSIFIER_BIN="$S" node "$H"
[ "$n1" = "$(lines)" ] && ok "a question-tool call without answers logs nothing" || bad "empty answers wrote a line"

for p in '<task-notification>\n<task-id>x</task-id> done</task-notification>' '<cross-session-message from=\"peer\">do it</cross-session-message>'; do
  printf '{"prompt":"%s","session_id":"sess-n"}' "$p" | INTENT_CLASSIFIER_BIN="$S" node "$H"
done
[ "$n1" = "$(lines)" ] && ok "a background notice and a peer message are not classified" || bad "a notice wrote a line"

# 2026-12-10, the instance alpha's two fields ported: mode_change decides first, approves_write reads the shown plan
vstub() { printf 'process.stdin.resume();let i="";process.stdin.on("data",(d)=>i+=d);process.stdin.on("end",()=>{require("fs").writeFileSync(%s,i);console.log(JSON.stringify(%s))});\n' "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$(native "$T/seen.txt")")" "$1" > "$T/v.cjs"; }
vstub '{asks_open:false,mode_change:false,mode_on:true,mode_off:false,correction:false,condition:false,orders_task:false,approves_write:false}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("you are interactive now? what made you switch?")))' "$H")
case "$out" in *'"mode_change":false'*'"mode_on":false'*) ok "mode_change false forces mode_on false (talk ABOUT the mode switches nothing)";; *) bad "mode_change gate: $out";; esac
vstub '{asks_open:false,mode_on:true,mode_off:false,correction:false,condition:false,orders_task:true}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("work through it autonomously")))' "$H")
case "$out" in *'"mode_change":true'*'"mode_on":true'*) ok "a model answer without mode_change keeps the change it names (control)";; *) bad "no mode_change key: $out";; esac
case "$out" in *'"approves_write":false'*) ok "the record carries all eight fields";; *) bad "eight fields: $out";; esac
grep -q '"approves_write": bool' "$H" && grep -q '"mode_change": bool' "$H" && ok "the instruction asks for mode_change and approves_write" || bad "instruction lacks a field"

# 2026-12-11: five recorded fields for the gates that still hold on words (nothing reads them to hold yet)
vstub '{asks_open:false,mode_change:false,mode_on:false,mode_off:false,correction:false,condition:true,orders_task:false,approves_write:false,present:true,closes_session:true,allows_later_ask:true,go_on_offer:true,condition_action:["merge","deploy","push"]}'
printf '{"prompt":"I am here; merge and push once CI is green","session_id":"sess-n5"}' | INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node "$H"
rec=$(tail -n 1 "$LOG")
for f in present closes_session allows_later_ask go_on_offer; do
  case "$rec" in *"\"model\":{"*"\"$f\":true"*) ok "the record carries $f";; *) bad "record lacks $f: $rec";; esac
done
case "$rec" in *'"condition_action":["push","merge"]'*) ok "the record carries condition_action, known classes only (an unknown one dropped)";; *) bad "condition_action: $rec";; esac
miss=""
for f in present closes_session allows_later_ask go_on_offer condition_action; do
  grep -q "\"$f\": " "$H" && grep -q "^$f: " "$H" || miss="$miss $f"
done
[ -z "$miss" ] && ok "the instruction asks for each new field with its own question" || bad "the instruction lacks:$miss"
vstub '{condition:false,condition_action:["merge"]}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("merge it")))' "$H")
case "$out" in *'"condition_action":[]'*'' ) ok "no condition, no held action (control)";; *) bad "condition_action without condition: $out";; esac
case "$out" in *'"present":false'*'"go_on_offer":false'*) ok "an answer without the new keys records them false (control)";; *) bad "missing keys: $out";; esac
# 2026-12-18 (wortmuster-05-frage-2026-12-11): `defers`, read by decision-register.cjs for an answer that postpones
for v in '{asks_open:false,mode_change:false}' '{defers:"true"}'; do
  vstub "$v"
  out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("later")))' "$H")
  case "$out" in *'"defers":null'*) ok "an answer without a bool for defers records null, not false ($v)";; *) bad "defers unknown: $out";; esac
done
vstub '{defers:true}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("Question: start the onboarding now?\nAnswer: plan first, another round")))' "$H")
case "$out" in *'"defers":true'*) ok "the verdict carries defers";; *) bad "defers missing: $out";; esac
grep -q '^defers: ' "$H" && grep -q '"defers": bool' "$H" && ok "the instruction asks for defers" || bad "the instruction lacks defers"
vstub '{condition:true}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).modelVerdict("merge it once CI is green")))' "$H")
case "$out" in *'"condition_action":null'*) ok "a condition without a list records null, not 'holds nothing back' (the gate releases on [])";; *) bad "condition without list: $out";; esac
out=$(node -e '
const c = require(process.argv[1]);
const v = (t) => { const w = c.wordVerdict(t); return [w.present, w.closes_session, w.allows_later_ask].map(String).join(","); };
process.stdout.write([v("questions to me now"), v("close the session"), v("once you are ready, ask me the train question."), v("shall I ask you later?")].join(" "));' "$H")
# "ask me" in the deferred sentence is a presence word as well: the record shows the overlap the model is to settle
[ "$out" = "true,false,false false,true,false true,false,true false,false,false" ] && ok "the word verdict of present, closes_session and allows_later_ask is recorded beside the model" || bad "word verdict: $out"
TP="$T/plan.jsonl"; printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"WRITE-PLAN: sw-1:port_role\\nshall I?"}]}}\n' > "$TP"
printf '{"prompt":"switch it on and leave it on","session_id":"sess-p","transcript_path":%s}' "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$(native "$TP")")" | INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node "$H"
grep -q "Plan shown before the message" "$T/seen.txt" && grep -q "WRITE-PLAN: sw-1:port_role" "$T/seen.txt" && ok "a typed consent is classified with the write plan shown before it" || bad "plan context missing: $(head -c 200 "$T/seen.txt")"
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"done, nothing planned"}]}}\n' > "$TP"
printf '{"prompt":"ok","session_id":"sess-p","transcript_path":%s}' "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$(native "$TP")")" | INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node "$H"
grep -q "Plan shown before the message" "$T/seen.txt" && bad "a plan context was sent without a WRITE-PLAN line" || ok "no WRITE-PLAN line, no plan context (control)"
# Windows review of #950: `$&` in the plan stays literal; a plan line FIRST in a long message is kept
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"WRITE-PLAN: sw-1:x run a $& b\\n%s"}]}}\n' "$(printf 'y%.0s' $(seq 1 3000))" > "$TP"
printf '{"prompt":"go","session_id":"sess-p","transcript_path":%s}' "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$(native "$TP")")" | INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node "$H"
grep -qF 'WRITE-PLAN: sw-1:x run a $& b' "$T/seen.txt" && ok "a plan line first in a long message is kept, with a literal \$&" || bad "plan first / \$& lost: $(head -c 300 "$T/seen.txt")"
# release review 2.1.14 (#950): the plan is the producer's own text - the judge is told it is no consent, however it words itself
grep -q "never a consent itself" "$T/seen.txt" && ok "the plan context is framed as the assistant's claim, not as consent" || bad "plan context not framed: $(head -c 300 "$T/seen.txt")"
[ "$(grep -c "Classify" "$T/seen.txt")" = 1 ] && ok "the instruction appears once (no \$& expansion)" || bad "the instruction was spliced into the plan"

# 2026-12-18 (operator decision 2026-12-17): `absent` - the operator leaves now. No word list stands beside it (null), and
# the instruction asks for it with its own question and names the absence-with-order case under mode_on
vstub '{mode_change:true,mode_on:true,orders_task:true,absent:true}'
out=$(INTENT_CLASSIFIER_BIN="$(native "$T/v.cjs")" node -e 'const c=require(process.argv[1]);const t="I am away now, work the list";process.stdout.write(JSON.stringify([c.modelVerdict(t).absent,c.wordVerdict(t).absent]))' "$H")
[ "$out" = "[true,null]" ] && ok "the record carries absent; no word verdict for it" || bad "absent: $out"
grep -q '"absent": bool' "$H" && grep -q '^absent: ' "$H" && grep -q 'leaving or away NOW (absent)' "$H" && grep -q 'FALSE when SOMEONE ELSE is away' "$H" && ok "the instruction asks for absent and ties it to mode_on" || bad "instruction lacks absent"
# Windows review of #594 (2026-11-18): an npm install leaves claude.cmd, which spawnSync cannot start without a shell
WB="$T/winbin"; mkdir -p "$WB/node_modules/@anthropic-ai/claude-code"; : > "$WB/claude.cmd"; : > "$WB/node_modules/@anthropic-ai/claude-code/cli.js"
r="$(node -e 'const {resolveBin}=require(process.argv[1]);const [c,a]=resolveBin("claude","win32",process.argv[2]);process.stdout.write((c===process.execPath?"node":c)+" "+a.join(" "))' "$H" "$WB")"
case "$r" in "node "*cli.js) ok "win32 npm shim: node runs the cli.js next to claude.cmd";; *) bad "win32 npm shim resolved to: $r";; esac
# Windows re-review (2026-11-18): current npm installs ship bin/claude.exe in the package, no cli.js
WB2="$T/winbin2"; mkdir -p "$WB2/node_modules/@anthropic-ai/claude-code/bin"; : > "$WB2/claude.cmd"; : > "$WB2/node_modules/@anthropic-ai/claude-code/bin/claude.exe"
r="$(node -e 'const {resolveBin}=require(process.argv[1]);process.stdout.write(String(resolveBin("claude","win32",process.argv[2])[0]))' "$H" "$WB2")"
case "$r" in *bin*claude.exe) ok "win32 npm shim: the package's native bin/claude.exe";; *) bad "win32 native shim resolved to: $r";; esac
r="$(node -e 'const {resolveBin}=require(process.argv[1]);process.stdout.write(String(resolveBin("claude","win32",process.argv[2])[0]))' "$H" "$T/empty-nowhere")"
[ "$r" = null ] && ok "win32, nothing found: null, not the bare name" || bad "win32 nothing found resolved to: $r"
: > "$WB/claude.exe"
r="$(node -e 'const {resolveBin}=require(process.argv[1]);process.stdout.write(resolveBin("claude","win32",process.argv[2])[0])' "$H" "$WB")"
case "$r" in *claude.exe) ok "win32: claude.exe on PATH wins";; *) bad "win32 exe resolved to: $r";; esac
r="$(node -e 'const {resolveBin}=require(process.argv[1]);process.stdout.write(resolveBin("claude","darwin","/nowhere")[0])' "$H")"
[ "$r" = claude ] && ok "other OS: the bare name" || bad "darwin resolved to: $r"

[ $fail -eq 0 ] && echo "intent-classifier: all passed" || echo "intent-classifier: FAILED"
exit $fail
