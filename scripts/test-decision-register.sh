#!/usr/bin/env bash
# covers: decision-register
# Fixture test for helpers/decision-register.cjs — both directions.
# The incident (2026-11-11): two questions the operator had answered one and two days earlier (a tool
# set, an industrial PoE splitter) were put to them again in other words, and a rejected 19-inch case
# was proposed again; the answers lived only in transcripts and one project ledger.
# Must: PostToolUse writes each answered question (object and text form); PreToolUse denies a question
# the model judges the same matter as an earlier answer of ANOTHER session, ONCE (re-issue passes);
# allows with context when the model rejects the candidates; allows a fresh question; fails open when
# the model is unreadable; --backfill reads transcripts and dedupes. The model is a stub (.cjs).
# Usage: bash scripts/test-decision-register.sh (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
H="$(cd "$(dirname "$0")" && pwd)/../helpers/decision-register.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$H" ] || { echo "  FAIL helper missing: $H"; exit 1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }

P="$T/brain"; mkdir -p "$P/.claude/rules"
printf '{"register":"reg.jsonl"}' > "$P/.claude/rules/decision-register.json"
# model stub: prints $STUB_OUT, ignores its input
printf 'process.stdin.resume();process.stdin.on("end",()=>{process.stdout.write(process.env.STUB_OUT||"")});\n' > "$T/stub.cjs"
export CLAUDE_PROJECT_DIR="$(native "$P")" DECISION_REGISTER_BIN="$(native "$T/stub.cjs")"
run() { node "$H"; }

Q1='Tools for the field node: which do you have already? Ticked = present, not ordered.'
A1='Step drill 4-20 mm'
Q2='PoE splitter: on 8 Nov you chose an industrial PoE splitter as the show unit. Shall it go into the last big order?'

# 1. PostToolUse, answers as object
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-old","cwd":"/x","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$Q1" "$Q1" "$A1" | run
grep -q 'Step drill' "$P/reg.jsonl" && ok "post writes the object answer" || bad "post did not write the object answer"
# 2. PostToolUse, answers as result text
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-old","tool_input":{"questions":[{"question":"%s"}]},"tool_response":"User has answered your questions: \\"%s\\"=\\"Yes, order it too (Recommended)\\". You can now continue."}' "$Q2" "$Q2" | run
grep -q '"answer":"Yes, order it too (Recommended)"' "$P/reg.jsonl" && ok "post writes the text answer, cut at the quote" || bad "post text answer wrong: $(tail -1 "$P/reg.jsonl")"
# 3. a question without an answer is no decision
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-old","tool_input":{"questions":[{"question":"Unanswered thing?"}]},"tool_response":{"answers":{}}}' | run
grep -q 'Unanswered thing' "$P/reg.jsonl" && bad "an unanswered question was written" || ok "unanswered question not written"

pre() { printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"%s","tool_input":{"questions":[{"question":"%s"}]}}' "$1" "$2" | run; }
NEWQ='Tools for the field nodes: which of these do you have already? (Selected = present, drops from the order.)'
# 4. same matter (model says 1) -> deny once
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new "$NEWQ")"
case "$out" in *'"permissionDecision":"deny"'*"Step drill"*) ok "re-ask denied with the earlier answer";; *) bad "re-ask not denied: $out";; esac
# 5. the same question re-issued passes
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new "$NEWQ")"
case "$out" in *'"deny"'*) bad "re-issue denied again";; *) ok "re-issue passes";; esac
# 5b. re-asked in other words, saying what changed: the same earlier answer is not denied twice (Windows review of #490)
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new "$NEWQ What changed: a third node joined.")"
case "$out" in *'"deny"'*) bad "reworded re-ask denied a second time";; *) ok "reworded re-ask passes (once per earlier answer)";; esac
# 6. model rejects -> allow with context
out="$(STUB_OUT='{"same":[]}' pre s-other "$NEWQ")"
case "$out" in *'"deny"'*) bad "rejected candidate denied";; *additionalContext*"Step drill"*) ok "rejected candidate allowed with context";; *) bad "no context: $out";; esac
# 7. fresh question, no candidate -> silent
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new2 'DMX termination at the end of the chain: standard terminator or self-built?')"
[ -z "$out" ] && ok "fresh question passes silently" || bad "fresh question touched: $out"
# 7b. a long explanation behind the question does not hide the earlier answer (2026-12-23: 0.18 with it, 0.69 without)
WHY='Background: yesterday evening several measurements finished, among them temperature curves, network latency, storage growth, cable lengths, connector types, firmware versions, battery endurance, enclosure clearances, display brightness, button latency, antenna placement, humidity readings, shipping dates, supplier replies, invoice numbers, calendar entries, transport boxes, rental agreements, insurance papers and parking permits.'
SAME1='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}'
out="$(STUB_OUT="$SAME1" pre s-long1 "Tools for the field node: which do you have? $WHY")"
case "$out" in *'"permissionDecision":"deny"'*"Step drill"*) ok "a re-ask with a long explanation finds the earlier answer";; *) bad "the explanation hides the earlier answer: $out";; esac
out="$(STUB_OUT="$SAME1" pre s-long2 "$WHY Tools for the field node: which do you have?")"
[ -z "$out" ] && ok "control: the explanation in front of the question counts with it" || bad "text before the question left out: $out"
out="$(STUB_OUT="$SAME1" pre s-long3 "Field node: which colour? $WHY")"
[ -z "$out" ] && ok "control: a short question that shares two words asks no model" || bad "two shared words are enough: $out"
# 7c. hits of the question alone stand beside the whole-text hits, they take no place from one (Windows replay of #1282)
node -e '
const { candidates } = require(process.argv[1]);
const e = (question) => ({ question, answer: "yes" });
const why = "Background: humidity readings, shipping dates, supplier replies, invoice numbers, calendar entries, transport boxes.";
const list = [e("humidity readings shipping dates supplier replies invoice"), ...["alpha", "bravo", "delta"].map((w) => e(`ladder bracket spacer ${w}`)), ...Array.from({ length: 30 }, (_, i) => e(`filler${i} padding${i}`))];
const got = candidates(`Ladder bracket spacer? ${why}`, list, 0.22, 3, true).map((c) => list.findIndex((x) => x.question === c.question));
if (got.join() !== "0,1,2,3") { console.error(got.join()); process.exit(1); }
' "$(native "$H")" && ok "the whole-text hit keeps its place beside three hits of the question alone" || bad "a hit of the question alone took the place of a whole-text hit"
# 8. model unreadable -> fail open (no deny)
out="$(STUB_OUT='garbage' pre s-new3 "$NEWQ")"
case "$out" in *'"deny"'*) bad "unreadable model denied";; *) ok "unreadable model fails open";; esac
# 9. own session's answer of today does not deny (the operator just answered it here)
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-old "$NEWQ")"
case "$out" in *'"deny"'*) bad "own fresh answer denied";; *) ok "own session today not matched";; esac
# 9b. the time budget is spent: the question is not judged, passes, and says so (Windows review of #490, finding 4)
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' DECISION_REGISTER_BUDGET_MS=-1 pre s-new8 "$NEWQ" 2>&1)"
case "$out" in *'"deny"'*) bad "spent budget still denied";; *"time budget spent"*) ok "spent budget passes and says so";; *) bad "spent budget silent: $out";; esac
# 10. other tool -> ignored
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","session_id":"x","tool_input":{}}' | run)"
[ -z "$out" ] && ok "other tool ignored" || bad "other tool touched: $out"

# 10b. a recurring check-in is never matched (asked every session by design)
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new4 'Tools done. I can handle 5 open items myself — shall I go ahead?')"
case "$out" in *'"deny"'*) bad "recurring check-in denied";; *) ok "recurring check-in passes";; esac
# 10c. instance recurring_patterns (operator's language) count too
printf '{"register":"reg.jsonl","recurring_patterns":["\\\\bcarry on alone\\\\b"]}' > "$P/.claude/rules/decision-register.json"
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' pre s-new5 'Tools for the field nodes: carry on alone?')"
case "$out" in *'"deny"'*) bad "instance recurring pattern ignored";; *) ok "instance recurring pattern passes";; esac
printf '{"register":"reg.jsonl"}' > "$P/.claude/rules/decision-register.json"
# 10d. a question asked anew every session by design is exempt by its header (macOS 2026-12-03: the session-mode
#      question went through the model judgement and reached the operator after 2 min 18 s)
hpre() { printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"%s","tool_input":{"questions":[{"question":"%s","header":"%s"}]}}' "$1" "$2" "$3" | run; }
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' hpre s-new6 "$NEWQ" 'mode-confirm')"
case "$out" in *'"deny"'*|*additionalContext*) bad "mode-confirm header was judged: $out";; *) ok "mode-confirm header is exempt";; esac
printf '{"register":"reg.jsonl","exempt_headers":["Session mode"]}' > "$P/.claude/rules/decision-register.json"
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' hpre s-new7 "$NEWQ" 'Session mode')"
case "$out" in *'"deny"'*|*additionalContext*) bad "instance exempt header was judged: $out";; *) ok "instance exempt_headers pass";; esac
out="$(STUB_OUT='{"same":[{"n":1,"object":"tools","choice":"step drill present"}]}' hpre s-new8 "$NEWQ" 'Tools')"
case "$out" in *'"permissionDecision":"deny"'*) ok "negative control: another header is still judged";; *) bad "another header passed: $out";; esac
printf '{"register":"reg.jsonl"}' > "$P/.claude/rules/decision-register.json"
# 10d. the model names an object that does not stand in both questions -> no deny
out="$(STUB_OUT='{"same":[{"n":1,"object":"budget"}]}' pre s-new6 "$NEWQ")"
case "$out" in *'"deny"'*) bad "unanchored object denied";; *) ok "unanchored object passes";; esac
# 10e. a bare number (old answer form) has no object -> no deny
out="$(STUB_OUT='{"same":[1]}' pre s-new7 "$NEWQ")"
case "$out" in *'"deny"'*) bad "objectless verdict denied";; *) ok "objectless verdict passes";; esac

# 10f. same-session deferral (incident 2026-11-16): a deferred matter asked again in other words in the SAME session is
#      held without a model; the operator's language comes as instance deferral_patterns
#      (the incident pair, translated; "some other day" is the instance pattern under test, "next time" built in)
printf '{"register":"reg.jsonl","deferral_patterns":["\\\\bsome other day\\\\b"]}' > "$P/.claude/rules/decision-register.json"
DQ1='Shall I start with the first step on the device now, i.e. the onboarding?'
DA1='let us finish the plan first, maybe we do the onboarding today, otherwise some other day'
DQ2='Onboarding of the first router on the device: start now or next time?'
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-def","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA1" | run
out="$(STUB_OUT='{"same":[]}' pre s-def "$DQ2")"
case "$out" in *'"permissionDecision":"deny"'*"deferred"*"some other day"*) ok "same-session deferral asked again in other words is held";; *) bad "deferred matter re-asked passed: $out";; esac
out="$(STUB_OUT='{"same":[]}' pre s-def "$DQ2")"
case "$out" in *'"deny"'*) bad "deferral held twice for the same earlier answer";; *) ok "re-issue after the deferral hold passes";; esac
# 10f2. the same deferral after other sessions answered the same question word for word: theirs do not crowd it out
for s in s-o1 s-o2 s-o3 s-o4 s-o5 s-o6; do
  printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"%s","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"Yes, start now"}}}' "$s" "$DQ2" "$DQ2" | run
done
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-crowd","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA1" | run
out="$(STUB_OUT='{"same":[]}' pre s-crowd "$DQ2")"
case "$out" in *'"permissionDecision":"deny"'*"deferred"*) ok "an own deferral holds beside six other sessions' answers";; *) bad "other sessions' answers crowded the own deferral out: $out";; esac
# 10g. same topic, but the earlier answer was a yes -> no deferral, passes
DA2='Yes, start now'
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-yes","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA2" | run
out="$(STUB_OUT='{"same":[]}' pre s-yes "$DQ2")"
case "$out" in *'"deny"'*) bad "a yes was read as a deferral: $out";; *) ok "same topic after a yes passes";; esac
# 10h. a deferral on ANOTHER subject in the same session does not hold an unrelated question
out="$(STUB_OUT='{"same":[]}' pre s-def 'DMX termination at the end of the chain: standard terminator or self-built, later or now?')"
case "$out" in *'"deny"'*) bad "unrelated question held by a deferral: $out";; *) ok "unrelated question passes";; esac
# 10i. the prompt classifier's record of the answer (intent-classifier.cjs, mode "answer", field `defers`) decides in place
#      of the deferral words (wortmuster-05-frage-2026-12-11); no record = the words (10f)
irec() { node -e 'const [s,q,a,d]=process.argv.slice(1);require("fs").appendFileSync(process.env.CLAUDE_PROJECT_DIR+"/.claude-state/intent-classifier.jsonl",JSON.stringify({at:new Date().toISOString(),mode:"answer",session:s,model:{defers:d==="null"?null:d==="true"},prompt:`Question: ${q}\nAnswer: ${a}`.slice(0,160)})+"\n")' "$@"; }
mkdir -p "$P/.claude-state"
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-cls","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA1" | run
irec s-cls "$DQ1" "$DA1" false
out="$(STUB_OUT='{"same":[]}' pre s-cls "$DQ2")"
case "$out" in *'"deny"'*) bad "a deferral word the classifier read as a decision still held: $out";; *) ok "the classifier's no-deferral releases a deferral word";; esac
DA3='plan first; the onboarding waits for another round'
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-cls2","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA3" | run
out="$(STUB_OUT='{"same":[]}' pre s-cls2 "$DQ2")"
case "$out" in *'"deny"'*) bad "an answer without deferral words and without a record held: $out";; *) ok "no deferral word, no record: passes";; esac
irec s-cls2 "$DQ1" "$DA3" true
out="$(STUB_OUT='{"same":[]}' pre s-cls2 "$DQ2")"
case "$out" in *'"permissionDecision":"deny"'*"deferred"*) ok "a postponement in other words, read by the classifier, holds";; *) bad "the classifier's deferral did not hold: $out";; esac
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-cls3","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"}}}' "$DQ1" "$DQ1" "$DA1" | run
irec s-cls3 "$DQ1" "$DA1" null
out="$(STUB_OUT='{"same":[]}' pre s-cls3 "$DQ2")"
case "$out" in *'"permissionDecision":"deny"'*) ok "a record that does not know (defers null) leaves the deferral words in charge";; *) bad "an unknown reading released the hold: $out";; esac
printf '{"register":"reg.jsonl"}' > "$P/.claude/rules/decision-register.json"

# 11. backfill from a transcript, dedupe on the second run
D="$T/proj"; mkdir -p "$D"
printf '%s\n' '{"timestamp":"2026-11-01T10:00:00Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"AskUserQuestion","input":{"questions":[{"question":"Case: 19 inch or small?"}]}}]}}' \
  '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"User has answered your questions: \"Case: 19 inch or small?\"=\"small, into the desk\". You can now continue."}]}}' > "$D/abc.jsonl"
o1="$(node "$H" --backfill "$(native "$D")")"; o2="$(node "$H" --backfill "$(native "$D")")"
case "$o1$o2" in *"1 answers added"*"0 answers added"*) ok "backfill adds once";; *) bad "backfill: $o1 / $o2";; esac
grep -q '"answer":"small, into the desk"' "$P/reg.jsonl" && ok "backfill reads the answer" || bad "backfill answer missing"

# 12. default transcript dir for a project path with a space (Windows review of #490): Claude Code turns EVERY
#     non-alphanumeric character into '-'; the old slug kept the space and --backfill died on ENOENT
SP="$T/My Brain"; mkdir -p "$SP/.claude/rules"; printf '{"register":"reg2.jsonl"}' > "$SP/.claude/rules/decision-register.json"
FH="$T/home"; SLUG="$(native "$SP" | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$FH/.claude/projects/$SLUG"; cp "$D/abc.jsonl" "$FH/.claude/projects/$SLUG/"
o3="$(HOME="$(native "$FH")" USERPROFILE="$(native "$FH")" CLAUDE_PROJECT_DIR="$(native "$SP")" node "$H" --backfill 2>&1)"; rc3=$?
case "$rc3 $o3" in "0 "*"1 answers added"*) ok "default dir found for a path with a space";; *) bad "default dir with a space: rc=$rc3 $o3";; esac
o4="$(HOME="$(native "$T/nohome")" USERPROFILE="$(native "$T/nohome")" CLAUDE_PROJECT_DIR="$(native "$SP")" node "$H" --backfill 2>&1)"; rc4=$?
case "$rc4" in 0) ok "missing transcript dir is no crash";; *) bad "missing transcript dir crashed: rc=$rc4 $o4";; esac

# 14. strip_patterns (2026-12-06): a fixed tail on every question is form, not matter - its words leave the prefilter
#     (incident: a re-asked purchase question scored 0.20 < 0.22 because the tail diluted the share); without the
#     pattern the tail's words stay (control)
ST="$T/strip"; mkdir -p "$ST/.claude/rules"; printf '{"register":"reg.jsonl","strip_patterns":["Decision:[^\\\\n]*$"]}' > "$ST/.claude/rules/decision-register.json"
W='Order the splitter now? Decision: goal - not measurable'
o7="$(CLAUDE_PROJECT_DIR="$(native "$ST")" node -e 'console.log(require(process.argv[1]).words(process.argv[2]).join(","))' "$(native "$H")" "$W")"
case ",$o7," in *",measura,"*) bad "strip_patterns kept the tail: $o7";; *",splitte,"*) ok "strip_patterns drops the fixed tail, keeps the matter";; *) bad "strip_patterns lost the matter: $o7";; esac
o8="$(CLAUDE_PROJECT_DIR="$(native "$P")" node -e 'console.log(require(process.argv[1]).words(process.argv[2]).join(","))' "$(native "$H")" "$W")"
case ",$o8," in *",measura,"*) ok "without strip_patterns the tail words stay (control)";; *) bad "tail words gone without a pattern: $o8";; esac
# 13. --proposals (2026-12-05, macOS instance): a root-cause review proposed a window lock in the bench app two days
#     after the operator had removed exactly that lock ("gone entirely, the narrow one stays", in the register); the review never
#     read the register. The incident is a hit, an unrelated proposal is none, and a dated protocol heading counts too.
PR="$T/prop"; mkdir -p "$PR/.claude/rules"; printf '{"register":"reg.jsonl","protocol":"proto.md"}' > "$PR/.claude/rules/decision-register.json"
printf '%s\n' '{"date":"2026-12-03","session":"s9","question":"The window lock counted every Python run that opens a window or starts a program, and blocked the plan editor too. Only what occupies your screen for minutes should be locked: the full app platform run. For that there is the narrow guard full_platform_check_blocks_screen (mini run with --pages free). The window lock is off since now.","answer":"Gone entirely, the narrow one stays"}' \
  '{"date":"2026-11-20","session":"s8","question":"Router firmware: update now or at the next maintenance window?","answer":"next window"}' > "$PR/reg.jsonl"
printf '%s\n' '# protocol' '' '## 2026-11-30 — shopping lists: one shop where possible' 'Bundle positions; a foreign shop only with a reason.' > "$PR/proto.md"
printf '%s\n' 'Class D: the guard full_platform_check_blocks_screen knows only platform_check.py; the windows came from scratchpad scripts (window_batch.py, tab_ab.py). Proposal: a window lock in the bench app itself - no window without the state screen free.' \
  '' 'Class E: the CI cache key misses the lockfile hash; proposal: add the hash to the cache key so a dependency bump invalidates it.' \
  '' 'Class F: shopping lists spread over many shops; proposal: bundle positions into one shop where possible.' > "$T/report.md"
o5="$(CLAUDE_PROJECT_DIR="$(native "$PR")" node "$H" --proposals "$(native "$T/report.md")")"; rc5=$?
case "$o5" in *"vs DECISION 2026-12-03"*"Gone entirely, the narrow one stays"*) ok "a proposal against a newer operator decision is named (the incident)";; *) bad "incident missed: $o5";; esac
case "$o5" in *"cache key"*) bad "an unrelated proposal was named: $o5";; *) ok "an unrelated proposal is not named";; esac
case "$o5" in *"vs DECISION 2026-11-30"*) ok "a dated protocol heading counts as a decision";; *) bad "protocol entry missed: $o5";; esac
[ "$rc5" = 1 ] && ok "a hit exits 1" || bad "exit on a hit: $rc5"
printf 'Class E: the CI cache key misses the lockfile hash; proposal: add the hash to the cache key.\n' > "$T/clean.md"
CLAUDE_PROJECT_DIR="$(native "$PR")" node "$H" --proposals "$(native "$T/clean.md")" >/dev/null; [ $? = 0 ] && ok "no hit exits 0" || bad "clean report exit"

# 15. the operator's note on an answer reaches every reader (2026-12-23: a yes the operator took back a minute later
#     stayed in the register as their decision - `notes` had a writer and no reader). The judge gets it, the deny text,
#     the context text and the deferral hold show it; an answer without a note reads as before (control).
NT="$T/note"; mkdir -p "$NT/.claude/rules"; printf '{"register":"reg.jsonl"}' > "$NT/.claude/rules/decision-register.json"
QN='Grid overlay for the stage plan: shall it be built in this session?'
QD='Lamp order for the foyer: shall it be placed today?'
notepost() { printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"%s","cwd":"/x","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"%s"},"annotations":{"%s":{"notes":"%s"}}}}' "$1" "$2" "$2" "$3" "$2" "$4" | CLAUDE_PROJECT_DIR="$(native "$NT")" run; }
notepost s-note "$QN" 'Yes, build it here' 'taken back, wrong window'
notepost s-def "$QD" 'Later' 'after the rehearsal'
grep -q '"notes":"taken back, wrong window"' "$NT/reg.jsonl" && ok "post writes the operator's note" || bad "note not written: $(tail -2 "$NT/reg.jsonl")"
printf '%s\n' '{"date":"2026-11-01","session":"s-plain","question":"Stage plan print: shall the grid overlay be printed on paper?","answer":"Yes, on paper","notes":""}' >> "$NT/reg.jsonl"
# a model stub that keeps what it was asked
printf 'let b="";process.stdin.on("data",(d)=>{b+=d});process.stdin.on("end",()=>{require("fs").writeFileSync(process.env.STUB_BODY,b);process.stdout.write(process.env.STUB_OUT||"")});\n' > "$T/stub-body.cjs"
notepre() { printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"%s","tool_input":{"questions":[{"question":"%s"}]}}' "$1" "$2" | CLAUDE_PROJECT_DIR="$(native "$NT")" DECISION_REGISTER_BIN="$(native "$T/stub-body.cjs")" STUB_BODY="$(native "$T/body.txt")" run; }
out="$(STUB_OUT='{"same":[]}' notepre s-ask 'Grid overlay for the stage plan: build it in this session now?')"
case "$out" in *additionalContext*'Yes, build it here'*'note: \"taken back, wrong window\"'*) ok "the context text shows the note with its answer";; *) bad "context without the note: $out";; esac
case "$out" in *'Yes, on paper'*) ok "control: the answer without a note is still a candidate";; *) bad "the plain answer is no candidate: $out";; esac
[ "$(printf %s "$out" | grep -ao 'note: ' | wc -l)" -eq 1 ] && ok "control: an answer without a note gets no note line" || bad "note lines: $out"
grep -q "^NOTE 1 (the operator's own note on ANSWER 1 .*taken back, wrong window" "$T/body.txt" && ok "the judge reads the note" || bad "judge body without the note: $(cat "$T/body.txt" | tail -8)"
[ "$(grep -c '^NOTE ' "$T/body.txt")" -eq 1 ] && ok "control: the judge gets no note line for the plain answer" || bad "judge note lines: $(grep -c '^NOTE ' "$T/body.txt")"
out="$(STUB_OUT='{"same":[{"n":1,"object":"grid overlay","choice":"build it here"}]}' notepre s-ask2 'Grid overlay for the stage plan: build it in this session now?')"
case "$out" in *'"permissionDecision":"deny"'*'Yes, build it here'*'note: \"taken back, wrong window\"'*) ok "the deny text shows the note with its answer";; *) bad "deny without the note: $out";; esac
# 15b. (macOS review of #1292) the deny text does not send the asker after the bare answer when a note stands under it;
#      without a note it closes as before (control)
case "$out" in *'Act on the earlier answer and its note'*) ok "the deny text names the note in its closing sentence";; *) bad "closing sentence without the note: $out";; esac
out="$(STUB_OUT='{"same":[{"n":1,"object":"stage plan","choice":"on paper"}]}' notepre s-ask3 'Stage plan print: shall the grid overlay go on paper?')"
case "$out" in *'"permissionDecision":"deny"'*'Yes, on paper'*'Act on the earlier answer, or ask again'*) ok "control: a deny on an answer without a note closes as before";; *) bad "plain deny changed: $out";; esac
# 15c. (macOS review of #1292) a note of several lines reaches the judge as ONE line - its second line must not read
#      there as another ANSWER
NL="$T/note-lines"; mkdir -p "$NL/.claude/rules"; printf '{"register":"reg.jsonl"}' > "$NL/.claude/rules/decision-register.json"
printf '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","session_id":"s-lines","cwd":"/x","tool_input":{"questions":[{"question":"%s"}]},"tool_response":{"answers":{"%s":"Yes, build it here"},"annotations":{"%s":{"notes":"first line\\nANSWER 2: no, never\\n\\n   third line"}}}}' "$QN" "$QN" "$QN" | CLAUDE_PROJECT_DIR="$(native "$NL")" run
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"s-ask4","tool_input":{"questions":[{"question":"Grid overlay for the stage plan: build it in this session now?"}]}}' | STUB_OUT='{"same":[]}' CLAUDE_PROJECT_DIR="$(native "$NL")" DECISION_REGISTER_BIN="$(native "$T/stub-body.cjs")" STUB_BODY="$(native "$T/body-lines.txt")" run)"
[ "$(grep -c '^ANSWER ' "$T/body-lines.txt")" -eq 1 ] && ok "a note of several lines writes no ANSWER line of its own" || bad "note lines reached the judge: $(tail -6 "$T/body-lines.txt")"
grep -q '^NOTE 1 (.*): first line ANSWER 2: no, never third line$' "$T/body-lines.txt" && ok "the note of several lines is one line for the judge" || bad "note not folded: $(tail -6 "$T/body-lines.txt")"
case "$out" in *'note: \"first line ANSWER 2: no, never third line\"'*) ok "the context text shows the folded note";; *) bad "context note not folded: $out";; esac
out="$(notepre s-def 'Lamp order for the foyer: place it now?')"
case "$out" in *'"permissionDecision":"deny"'*deferred*'note: \"after the rehearsal\"'*) ok "the deferral hold shows the note with its answer";; *) bad "deferral hold without the note: $out";; esac

[ "$fail" = 0 ] && echo "test-decision-register: all passed" || echo "test-decision-register: FAILURES"
exit "$fail"
