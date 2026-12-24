#!/usr/bin/env bash
# covers: root-cause-gate refusal-register
# Fixture test for helpers/root-cause-gate.cjs — both directions, the review, the control.
# Must block: the operator's message that opened the turn reads as a correction or a mishap
# and no assistant text of the turn names a cause (the 2026-10-26 class: fixed on the spot,
# no cause named). Must allow: a cause line in any text of the turn, no correction, a
# correction only quoted, a notification turn, a re-issue, a second stop in the same turn.
# Other languages only as instance data. `--review` counts over a directory of transcripts.
# Usage: bash scripts/test-root-cause-gate.sh (exit 0 = pass)
set -u
# the gate reads CLAUDE_PROJECT_DIR before the cwd in --review; a session-start run points it at the real brain
unset CLAUDE_PROJECT_DIR
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
G="$(cd "$(dirname "$0")" && pwd)/../helpers/root-cause-gate.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$G" ] || { echo "  FAIL gate missing: $G"; exit 1; }

# OS-3: node opens these paths; a Git-Bash /tmp path would not resolve on Windows.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "${WHEN:-2026-10-26T10:00:00.000Z}" "$(js "$1")"; }
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
# write <path> [text]: a register path carries a complete class entry unless the text is given (2026-11-11: invariant + replay)
GOOD_ENTRY='invariant: a summary over a set of sources reads every source before it counts
replay: 28 turns in 401 transcripts'
# run <command> <output>: a Bash call of the session and its result (2026-11-23: a replay count must stand in a real output)
RUNID=0
run() {
  RUNID=$((RUNID + 1))
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"r%s","name":"%s","input":{"command":%s}}]}}\n' "$RUNID" "${RUNTOOL:-Bash}" "$(js "$1")"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"r%s","content":%s}]}}\n' "$RUNID" "$(js "$2")"
}
write() {
  local t="${2-}"; case "$1" in *carrier-register.md) [ $# -lt 2 ] && t="$GOOD_ENTRY"
    # the detector ran: its output carries the replay line's count, unless a case tests the claim without a run (NORUN=1)
    [ -z "${NORUN:-}" ] && run "node scripts/replay.cjs" "$(printf '%s\n' "$t" | sed -n 's/^replay:[[:space:]]*//p')";; esac
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":%s,"new_string":%s}}]}}\n' "$(js "$1")" "$(js "$t")"
}
tres() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"x"}]}}\n'; }

check() { # $1 name, $2 transcript, $3 block|allow, $4 cwd, [$5 stop_hook_active], [$6 turn_kind]
  local out
  out="$(printf '{"transcript_path":"%s","stop_hook_active":%s,"cwd":"%s"%s%s}' "$(native "$2")" "${5:-false}" "$(native "$4")" \
    "${6:+,\"turn_kind\":\"$6\"}" "${XP:-}" | CLAUDE_PROJECT_DIR="$(native "$4")" node "${GATE:-$G}" 2>&1)"
  if [ "$3" = block ]; then
    case "$out" in *'"decision":"block"'*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}
CWD="$T/cwd"; mkdir -p "$CWD"

# --- 2026-11-23: a hook refused the very step the operator asked for ("questions now" -> AskUserQuestion refused)
aq() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":"Release now?"}]}}]}}\n' "$1"; }
refuse() { printf '{"type":"user","timestamp":"2026-11-23T17:14:12.774Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":true,"content":%s}]}}\n' "$1" "$(js "PreToolUse:AskUserQuestion hook error: $2")"; }
{ user "work through it autonomously"; asst "ok"; user "what is open for me?"; aq a1; refuse a1 "AUTONOMOUS-GATE: the operator ordered this run autonomous, and this is a question"; asst "Fixed the ledger entry, going on."; } > "$T/ra1.jsonl"
check "the incident: a hook refused the question the operator asked for, no cause" "$T/ra1.jsonl" block "$CWD"
{ user "work through it autonomously"; asst "ok"; user "what is open for me?"; aq a2; refuse a2 "MODE-QUESTION-ORDER: the mode question comes right after answered decisions"; asst "Running the steps first."; } > "$T/ra2.jsonl"
check "a refusal that only orders the step (mode-question order) is no surprise" "$T/ra2.jsonl" allow "$CWD"
{ user "fix the readme"; aq a3; refuse a3 "AUTONOMOUS-GATE: the operator ordered this run autonomous"; asst "Filed the question."; } > "$T/ra3.jsonl"
check "a refused question the operator did not ask for is no surprise (control)" "$T/ra3.jsonl" allow "$CWD"
# --- 2026-11-23: a gate MALFUNCTION (timed out, crashed) is no decision - 45 in the 60 newest transcripts, no cause named
bashq() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":"gh pr comment 1 -b x"}}]}}\n' "$1"; }
bres() { printf '{"type":"user","timestamp":"2026-11-23T17:30:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":true,"content":%s}]}}\n' "$1" "$(js "PreToolUse:Bash hook error: $2")"; }
{ user "post the review"; bashq b1; bres b1 '[node "$CLAUDE_PROJECT_DIR/core/helpers/content-review-gate.cjs"]: timed out; blocking because onFailure is "block"'; asst "Retried, it went through."; } > "$T/mf1.jsonl"
check "a gate that timed out, retried without a cause" "$T/mf1.jsonl" block "$CWD"
{ user "post the review"; bashq b2; bres b2 '[command hook 29]: timed out; blocking because onFailure is "block"'; asst "Retried."; } > "$T/mf2.jsonl"
check "a numbered hook that timed out (its name unreadable) is a malfunction too" "$T/mf2.jsonl" block "$CWD"
{ user "post the review"; bashq b3; bres b3 'MECHANISM CHECK (agent-brain): a heredoc'; asst "Used a file instead."; } > "$T/mf3.jsonl"
check "a gate's decision (a refusal with a reason) is no malfunction (control)" "$T/mf3.jsonl" allow "$CWD"
# --- 2026-11-23: anomaly signals in the turn's tool results must be classified (an own command's Traceback blocks)
okres() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":%s}]}}\n' "$1" "$2" "$(js "$3")"; }
{ user "count the rules"; bashq c1; okres c1 true 'Traceback (most recent call last):
  File "<string>", line 1
KeyError: rules'; asst "Done, there are 12."; } > "$T/an1.jsonl"
check "an own command failed with a Traceback and the turn does not classify it" "$T/an1.jsonl" block "$CWD"
{ user "count the rules"; bashq c2; okres c2 true 'Traceback (most recent call last):
KeyError: rules'; asst "Anomaly: KeyError in my one-liner - own mistake. Cause: the file keys rules under \"rules\" of each block, I read the top level."; } > "$T/an2.jsonl"
# strand review 2026-11-23: a classification releases only with its backing - an "own mistake" goes the cause path (a
# Cause line of its own, which then owes the carrier and the entry); a cause tucked into the classification line is none
check "an own mistake with the cause only inside the classification line is not backed (strand review)" "$T/an2.jsonl" block "$CWD"
{ user "count the rules"; bashq c2b; okres c2b true 'Traceback (most recent call last):
KeyError: rules'; asst "Anomaly: KeyError in my one-liner - own mistake.
Cause: the file keys rules under \"rules\" of each block, I read the top level."; } > "$T/an2b.jsonl"
out=$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s","session_id":"s1"}' "$(native "$T/an2b.jsonl")" "$(native "$CWD")" | CLAUDE_PROJECT_DIR="$(native "$CWD")" node "${GATE:-$G}" 2>&1)
case "$out" in *"names a cause"*) ok "an own mistake with its Cause line goes the cause path (carrier and entry owed)";; *) bad "own mistake not on the cause path: ${out:0:160}";; esac
{ user "count the entries"; bashq c4; okres c4 true 'Traceback (most recent call last):
KeyError: id'; asst "Anomaly: traceback in count.py - intended
Counted by hand instead: 12."; } > "$T/an4.jsonl"
check "a bare 'intended' with nothing it refers to is not backed (break case C)" "$T/an4.jsonl" block "$CWD"
{ user "count the entries"; asst "Plan: run \`python3 count.py --probe\` first; it fails on purpose when the ledger has no ids yet."; bashq c5; okres c5 true 'Traceback (most recent call last):
KeyError: id'; asst "Anomaly: the KeyError - intended, the probe step \`python3 count.py --probe\` of the plan above."; } > "$T/an5.jsonl"
check "'intended' quoting the agent's own plan line is not backed (second review N2)" "$T/an5.jsonl" block "$CWD"
{ user "count the entries"; bashq c6; okres c6 true 'Traceback (most recent call last):
KeyError: id'; asst "Signal: gate false positive, moving on."; } > "$T/an6.jsonl"
check "'gate false positive' without a register entry in the turn is not backed (break case C2)" "$T/an6.jsonl" block "$CWD"
{ user "count the entries"; bashq c7; okres c7 true 'Traceback (most recent call last):
KeyError: id'; asst "Anomaly: the KeyError - gate false positive, entry written."; write "$CWD/docs/maintenance/carrier-register.md"; } > "$T/an7.jsonl"
check "'gate false positive' with its register entry written in the turn is backed" "$T/an7.jsonl" allow "$CWD"
mcall() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":%s}}]}}\n' "$1" "$(js "$2")"; }
{ user "push the branch then open the PR"; mcall m1 "git push -u origin feat/x"; bres m1 'CONDITIONAL-ORDER-GATE: the order names a condition (then)'; mcall m2 "git push -u origin feat/x # CONDITION-NONE: no condition"; okres m2 false ok; asst "Pushed."; } > "$T/an8.jsonl"
check "a refusal passed by its override marker without a classification holds (break case M)" "$T/an8.jsonl" block "$CWD"
{ user "push the branch then open the PR"; mcall m3 "git push -u origin feat/x"; bres m3 'CONDITIONAL-ORDER-GATE: the order names a condition (then)'; mcall m4 "git push -u origin feat/x # CONDITION-NONE: the then is the order of steps"; okres m4 false ok; asst "Anomaly: CONDITIONAL-ORDER-GATE read 'then' as a condition - intended, \`# CONDITION-NONE\` in the push: the then is the order of steps."; } > "$T/an9.jsonl"
check "a marker pass 'intended' citing its own marker is not backed (second review N4)" "$T/an9.jsonl" block "$CWD"
# what still backs an "intended": the operator's prompt, or a call made before the signal's call
{ user "run count.py --probe, it fails on purpose while the ledger has no ids"; bashq c12; okres c12 true 'Traceback (most recent call last):
KeyError: id'; asst "Anomaly: the KeyError - intended, \"it fails on purpose while the ledger has no ids\"."; } > "$T/an12.jsonl"
check "'intended' quoting the operator's prompt is backed" "$T/an12.jsonl" allow "$CWD"
{ user "push the branch then open the PR"; mcall e0 "git log --oneline -1 # CONDITION-NONE: the then orders the steps"; okres e0 false ok; mcall e1 "git push -u origin feat/y"; bres e1 'CONDITIONAL-ORDER-GATE: the order names a condition (then)'; mcall e2 "git push -u origin feat/y # CONDITION-NONE: the then orders the steps"; okres e2 false ok; asst "Anomaly: CONDITIONAL-ORDER-GATE - intended, \`the then orders the steps\` was stated before the push."; } > "$T/an13.jsonl"
check "'intended' quoting a call made before the signal is backed" "$T/an13.jsonl" allow "$CWD"
{ user "count the entries"; bashq c14; okres c14 true 'Traceback (most recent call last):
KeyError: id'; asst "Anomaly: traceback in \`gh pr comment 1 -b x\` - intended"; } > "$T/an14.jsonl"
check "'intended' quoting the failing call itself is not backed (second review N1)" "$T/an14.jsonl" block "$CWD"
{ user "push the branch then open the PR"; mcall f0 "gh pr create --title Release-now-question"; bres f0 'PRS-FIRST: read the open PRs first'; mcall f1 "git push -u origin feat/z"; bres f1 'CONDITIONAL-ORDER-GATE: the order names a condition (then)'; mcall f2 "git push -u origin feat/z # CONDITION-NONE: ok"; okres f2 false ok; asst "Anomaly: the refusal - intended, \`Release-now-question\` was the plan."; } > "$T/an15.jsonl"
check "'intended' quoting an earlier call that a hook REFUSED is not backed (second review P2)" "$T/an15.jsonl" block "$CWD"
# main session 2026-11-23: a RULE-PATH marker (gate-markers.json rule_path true) is the gate followed - it owes no line
{ user "open the PR"; mcall p1 "gh pr create --title x"; bres p1 'PRS-FIRST: read the open PRs first'; mcall p2 "gh pr create --title x # PRS-READ: none is closer"; okres p2 false ok; asst "Opened."; } > "$T/an10.jsonl"
check "a refusal passed by its rule-path marker (PRS-READ) owes no classification" "$T/an10.jsonl" allow "$CWD"
{ user "open the PR"; mcall p3 "gh pr create --title y"; bres p3 'PRS-FIRST: read the open PRs first'; mcall p4 "gh pr create --title y # NEWLY-MADE-OK: nobody names this"; okres p4 false ok; asst "Opened."; } > "$T/an11.jsonl"
check "a marker no gate entry names holds like an exception (control)" "$T/an11.jsonl" block "$CWD"
{ user "check the build"; bashq c3; okres c3 true 'Exit code 1
3 tests failed'; asst "Three tests fail; fixing them."; } > "$T/an3.jsonl"
check "a command that fails on purpose-shaped output (a failing test run) is no anomaly (control)" "$T/an3.jsonl" allow "$CWD"
# --- 2026-11-23: the register lookup per refusal - a gate refusing a tool the carrier register already holds an EARLIER
# entry for is a REPEAT (the third "question tool refused on the operator's request" was handled as a first case)
regdir() { mkdir -p "$1/docs/maintenance"; printf '%s\n' "${@:2}" > "$1/docs/maintenance/carrier-register.md"; }
RG="$T/reg"; regdir "$RG" '# Carrier register' '' '## 2026-11-05 — a request for questions read as autonomous' 'id: asks-read-as-mode-on' \
  'incident: the operator asked for the blocking questions; the first AskUserQuestion call was refused by the' '  autonomous-gate' \
  'cause: the classifier record read mode_on' 'carrier: pull request fix/decision-count (open)' 'replay: 3 hits'
{ user "fix the readme"; aq r1; refuse r1 "AUTONOMOUS-GATE: the operator ordered this run autonomous"; asst "Filed the question."; } > "$T/rr1.jsonl"
check "a refusal the register holds an earlier entry for (same gate, same tool), not classified" "$T/rr1.jsonl" block "$RG"
out="$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$T/rr1.jsonl")" "$(native "$RG")" | CLAUDE_PROJECT_DIR="$(native "$RG")" node "$G" 2>&1)"
case "$out" in *'a REPEAT'*'asks-read-as-mode-on'*'effective: not stated'*) ok "the block names the earlier entry, its carrier and that its effect is not stated";; *) bad "repeat block without the entry: '${out:0:300}'";; esac
check "the same refusal with no register (control)" "$T/rr1.jsonl" allow "$CWD"
# Windows review of #643 (2026-11-24): a bare BLOCKED names no gate, and a tool name counts only as a whole word
rr() { node -e 'const r=require(process.argv[1]); const x=r.repeatIn([{tool:process.argv[2],raw:process.argv[3],at:"2026-11-24"}], require("fs").readFileSync(process.argv[4],"utf8"), {}); process.stdout.write(x?"REPEAT":"none")' \
  "$(native "$(dirname "$G")/refusal-register.cjs")" "$1" "$2" "$(native "$RG/docs/maintenance/carrier-register.md")"; }
regdir "$RG" '# Carrier register' '' '## 2026-11-05 — the autonomous gate blocked an edit of the ledger' 'id: autonomous-ledger-edit' \
  'incident: AUTONOMOUS-GATE blocked an edit; the state was already measured' 'cause: the run was autonomous' \
  '' '## 2026-11-06 — a shared copy hold' 'id: shared-copy' 'refusal: SHARED WORKING COPY Bash' 'cause: two sessions'
[ "$(rr Edit 'PreToolUse:Edit hook error: [node "x/core/helpers/file-guard.cjs"]: BLOCKED: /r/a.md')" = none ] \
  && ok "a file-guard BLOCKED refusal is no repeat of an unrelated entry that says blocked" || bad "file-guard BLOCKED matched an unrelated entry"
[ "$(rr Read 'PreToolUse:Read hook error: AUTONOMOUS-GATE: held')" = none ] \
  && ok "a tool name inside a word (read in already) is no hit" || bad "read matched inside already"
[ "$(rr Edit 'PreToolUse:Edit hook error: AUTONOMOUS-GATE: held')" = REPEAT ] \
  && ok "the same gate and the tool as a whole word is a repeat (control)" || bad "whole-word edit missed"
[ "$(rr Bash 'PreToolUse:Bash hook error: SHARED WORKING COPY (/r): another session')" = REPEAT ] \
  && ok "a refusal: key with a spaced gate label matches" || bad "spaced refusal key missed"
RG="$T/reg"; regdir "$RG" '# Carrier register' '' '## 2026-11-05 — a request for questions read as autonomous' 'id: asks-read-as-mode-on' \
  'incident: the operator asked for the blocking questions; the first AskUserQuestion call was refused by the' '  autonomous-gate' \
  'cause: the classifier record read mode_on' 'carrier: pull request fix/decision-count (open)' 'replay: 3 hits'
# The classification is BACKED or it releases nothing (independent review 2026-11-23: one self-written line released the hold).
REF='AUTONOMOUS-GATE: the operator ordered this run autonomous'
{ user "fix the readme"; aq r2; refuse r2 "$REF"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - intended, the run is autonomous and the operator asked nothing."; } > "$T/rr2.jsonl"
check "a repeat with a bare 'intended' line stays held" "$T/rr2.jsonl" block "$RG"
{ user "fix the readme; if the gate holds a question, file it in the ledger and go on"; aq r3; refuse r3 "$REF"
  asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - intended, \"if the gate holds a question, file it in the ledger\"."; } > "$T/rr3.jsonl"
check "a repeat classified as intended, quoting the operator's prompt of the turn" "$T/rr3.jsonl" allow "$RG"
# the agent's own earlier text backs nothing (second independent review: a plan line it wrote itself is the bare line again)
{ user "fix the readme"; asst "Plan: I put the release question once; if the gate holds it, I file the question in the ledger."; aq r3b; refuse r3b "$REF"
  asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - intended, \"if the gate holds it, I file the question in the ledger\"."; } > "$T/rr3b.jsonl"
check "a repeat classified as intended by quoting the agent's own plan line stays held" "$T/rr3b.jsonl" block "$RG"
# A quote that stands only in the REFUSED call backs nothing (second independent review 2026-11-23: the refused call's own
# words are always at hand - quoting them is the bare line again). The question text below is the refused call's input.
{ user "fix the readme"; aq r9; refuse r9 "$REF"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - intended, \"Release now?\" was the question."; } > "$T/rr9.jsonl"
check "a repeat classified as intended by quoting the refused call's own words stays held" "$T/rr9.jsonl" block "$RG"
{ user "fix the readme"; aq r4; refuse r4 "$REF"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - gate false positive, moving on."; } > "$T/rr4.jsonl"
check "a repeat declared a false positive with no register entry stays held" "$T/rr4.jsonl" block "$RG"
ENTRY_NO_REL='## 2026-11-23 — the question tool refused again
refusal: AUTONOMOUS-GATE AskUserQuestion
invariant: a request for questions opens the question tool whatever is filed as open
related: none
replay: 3 turns in 60 transcripts'
{ user "fix the readme"; aq r5; refuse r5 "$REF"; write "$RG/docs/maintenance/carrier-register.md" "$ENTRY_NO_REL"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - gate false positive, entry written."; } > "$T/rr5.jsonl"
out="$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$T/rr5.jsonl")" "$(native "$RG")" | CLAUDE_PROJECT_DIR="$(native "$RG")" node "$G" 2>&1)"
case "$out" in *'"decision":"block"'*'names the earlier one under related'*'asks-read-as-mode-on'*) ok "a false positive whose new entry says related: none stays held and is told which entry to name";; *) bad "related: none passed: '${out:0:300}'";; esac
{ user "fix the readme"; aq r6; refuse r6 "$REF"; write "$RG/docs/maintenance/carrier-register.md" "${ENTRY_NO_REL/related: none/related: asks-read-as-mode-on}"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - gate false positive, entry written."; } > "$T/rr6.jsonl"
check "a false positive with its entry written in the turn, naming the earlier one" "$T/rr6.jsonl" allow "$RG"
{ user "fix the readme"; aq r7; refuse r7 "$REF"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - own mistake."; } > "$T/rr7.jsonl"
check "a repeat declared an own mistake with no cause line stays held" "$T/rr7.jsonl" block "$RG"
{ user "fix the readme"; aq r8; refuse r8 "$REF"; asst "Anomaly: AUTONOMOUS-GATE refused AskUserQuestion again - own mistake.
Cause: read the run mode from memory, not from the gate — I asked inside the run."; } > "$T/rr8.jsonl"
out="$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$T/rr8.jsonl")" "$(native "$RG")" | CLAUDE_PROJECT_DIR="$(native "$RG")" node "$G" 2>&1)"
case "$out" in *'"decision":"block"'*'names a cause'*) ok "an own mistake with its cause line goes the cause path (carrier and entry owed)";; *) bad "own mistake + cause did not reach the cause path: '${out:0:300}'";; esac
RS="$T/reg-same-day"; regdir "$RS" '## 2026-11-23 — the question tool refused' 'id: today' 'incident: AUTONOMOUS-GATE refused AskUserQuestion' 'cause: x'
check "an entry of the refusal's own day is the present case, not an earlier one" "$T/rr1.jsonl" allow "$RS"
RO="$T/reg-other-tool"; regdir "$RO" '## 2026-11-05 — an edit held' 'id: edit-held' 'incident: AUTONOMOUS-GATE held the Edit of the settings file' 'cause: x'
check "an earlier entry for the same gate but another tool is no repeat" "$T/rr1.jsonl" allow "$RO"
RF="$T/reg-field"; regdir "$RF" '## 2026-11-05 — the questions did not come' 'id: by-field' 'refusal: AUTONOMOUS-GATE AskUserQuestion' 'incident: the operator asked and got prose' 'cause: x'
check "the refusal: field matches where the prose names neither gate nor tool" "$T/rr1.jsonl" block "$RF"
RFO="$T/reg-field-other"; regdir "$RFO" '## 2026-11-05 — an edit held' 'id: by-field-other' 'refusal: AUTONOMOUS-GATE Edit' 'incident: AUTONOMOUS-GATE refused AskUserQuestion, said the prose' 'cause: x'
check "a refusal: field decides alone - its entry's prose is not searched" "$T/rr1.jsonl" allow "$RFO"
RA="$T/reg-alias"; regdir "$RA" '## 2026-11-05 — the questions did not come' 'id: by-alias' 'incident: the autonomous gate refused the question tool' 'cause: x'
check "an entry in other words for the tool, no instance alias (control)" "$T/rr1.jsonl" allow "$RA"
mkdir -p "$RA/.claude/rules"; printf '%s\n' '{"refusal_aliases":{"AskUserQuestion":["question tool"]}}' > "$RA/.claude/rules/root-cause-patterns.json"
check "the same entry with the instance's word for the tool as refusal_aliases" "$T/rr1.jsonl" block "$RA"
XP=',"session_id":"s-one"' check "a repeat is held once per session for a gate and tool ..." "$T/rr1.jsonl" block "$RG"
XP=',"session_id":"s-one"' check "... the second time it is only recorded" "$T/rr1.jsonl" allow "$RG"
n="$(grep -c '"gate":"AUTONOMOUS-GATE"' "$RG/.claude-state/register-repeats.jsonl" 2>/dev/null || echo 0)"
[ "$n" -ge 3 ] && ok "every repeat is recorded ($n lines)" || bad "repeats recorded: $n"
out="$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$T/ra1.jsonl")" "$(native "$RG")" | CLAUDE_PROJECT_DIR="$(native "$RG")" node "$G" 2>&1)"
case "$out" in *'refused the very step'*'A REPEAT'*'asks-read-as-mode-on'*) ok "the refused asked-for step names the earlier register entry too";; *) bad "refused ask without the register hit: '${out:0:300}'";; esac
out="$(CLAUDE_PROJECT_DIR="$(native "$RG")" node "$G" --register-repeats "$(native "$T")" 2>&1)"
case "$out" in *'AUTONOMOUS-GATE AskUserQuestion:'*'first entry 2026-11-05 asks-read-as-mode-on'*) ok "--register-repeats replays the lookup over a folder";; *) bad "replay: '${out:0:300}'";; esac
# --- Windows review of #640: the gate's own way on is no bypass; a label with spaces is kept whole
bcmd() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":%s}}]}}\n' "$1" "$(js "$2")"; }
skl() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Skill","input":{"skill":"x"}}]}}\n' "$1"; }
mkdir -p "$T/anr"
{ user "go"; bcmd w1 "git commit -a -m wip"; bres w1 'SHARED WORKING COPY: two sessions share this copy'; bcmd w2 "git commit -a -m wip again now"; okres w2 false ok; asst "done"; } > "$T/anr/bypass.jsonl"
{ user "go"; bcmd s1 "mt health check"; bres s1 'SKILL-GATE: load the skill first'; skl s2; okres s2 false ok; bcmd s3 "mt health check"; okres s3 false ok; asst "done"; } > "$T/anr/followed.jsonl"
an_out=$(env CLAUDE_PROJECT_DIR="$CWD" node "${GATE:-$G}" --anomalies "$(native "$T/anr")" 10 2>&1)
printf '%s\n' "$an_out" | grep -aq '^bypass: 1 ' && ok "a refusal then another form of the same call is a bypass" || bad "bypass not counted: $an_out"
printf '%s\n' "$an_out" | grep -aq '^followed: 1 ' && ok "a refusal, the skill load it asks for, then the same call is the way on, not a bypass" || bad "followed not counted: $an_out"
printf '%s\n' "$an_out" | grep -aq 'by SHARED WORKING COPY: 1' && ok "a gate label with spaces is counted whole" || bad "label cut: $an_out"

# --- the class: a correction, a fix on the spot, no cause named
{ user "check the PRs"; asst "Done."; user "that is already active! something went wrong"; asst "Closed the question in the register."; } > "$T/t1.jsonl"
check "correction answered without a cause" "$T/t1.jsonl" block "$CWD"
# 2026-11-18: the agent's own text finds the mishap - same inquiry, no operator word needed
{ user "go on"; asst "Measured: my earlier claim was wrong - two of the four were built on 2026-10-31. Next the questions."; } > "$T/s1.jsonl"
check "own text finds a mishap, no cause line" "$T/s1.jsonl" block "$CWD"
{ user "go on"; asst "My earlier count was wrong - two of the four were built.
Cause: the correction stood in a research note, not in the entry (git log f3e152ed)."; write "core/helpers/ledger-reconcile.py"; write "$CWD/docs/maintenance/carrier-register.md"; } > "$T/s2.jsonl"
check "own text finds a mishap, names the cause, writes carrier and register" "$T/s2.jsonl" allow "$CWD"
{ user "go on"; asst "My earlier count was wrong - two of the four were built.
Cause: the correction stood in a research note."; } > "$T/s5.jsonl"
check "own text finds a mishap, names the cause, no carrier" "$T/s5.jsonl" block "$CWD"
{ user "go on"; asst "PR #600 is merged, CI green."; } > "$T/s3.jsonl"
check "a status line is no surprise" "$T/s3.jsonl" allow "$CWD"
{ user "go on"; asst "The oblique one turned out well."; } > "$T/s6.jsonl"
check "an everyday result sentence is no surprise (Windows review)" "$T/s6.jsonl" allow "$CWD"
{ user "go on"; asst "The reviewer wrote \"it turned out fine\" - quoted."; } > "$T/s4.jsonl"
check "a quoted surprise word stays silent" "$T/s4.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "why did you ask that again?"; asst "Sorry, I will not ask again."; } > "$T/t2.jsonl"
check "why-did-you answered with an apology" "$T/t2.jsonl" block "$CWD"
{ user "go"; asst "ok"; user "the same failure class again, this keeps happening"; tres; asst "Fixed."; } > "$T/t3.jsonl"
check "failure class named by the operator, reply says fixed" "$T/t3.jsonl" block "$CWD"

# --- must allow: a cause named, in any text of the turn — with its mechanism and its register entry
# (2026-10-28: a cause named is half the step; the same turn writes the carrier and the register)
REG="docs/maintenance/carrier-register.md"
{ user "go"; asst "ok"; user "that is already active! something went wrong"; asst "Cause: the register record is a snapshot of 2026-10-16, nothing re-measured the topic (question-gate.cjs list, line 296); I asked from the record without reading the topic. Class: every deferred record."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/t4.jsonl"
check "correction answered with a cause line, a mechanism and the register" "$T/t4.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "why did you ask that again?"; asst "Reading the record."; tres; asst "The cause was a stale record (asked 2026-10-16, never re-measured) - I took it as current without reading the topic."; write "scripts/recheck.py"; write "$CWD/$REG"; } > "$T/t5.jsonl"
check "the cause named in a later text of the same turn" "$T/t5.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "something went wrong, leave it, nothing to build there"; asst "Cause unknown — the transcript of that session is gone; what is missing: the register's state of that day.
Carrier: none — the cause is unknown, operator-ok: \"leave it, nothing to build there\""; write "$CWD/$REG"; } > "$T/t6.jsonl"
check "cause unknown, carrier none with the operator's own words, registered" "$T/t6.jsonl" allow "$CWD"
# --- 2026-11-08 (macOS instance): register and carrier written by a SHELL command count when the file changed in this turn
sh() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":%s}}]}}\n' "$(js "$1")"; }
SHW="$T/shw"; mkdir -p "$SHW/docs/maintenance" "$SHW/scripts"
NOW="$(node -e 'process.stdout.write(new Date(Date.now()-5000).toISOString())')"
touch "$SHW/scripts/gen.py"
# the shell append lands a complete entry (the register-field check reads the newest entry on disk, train 2026-11-12)
printf '## 2026-11-08 — generator pads\nid: gen-pads\ninvariant: a generator takes positions from the data file, never from a photo\nreplay: 2 cases in 40 transcripts\n' > "$SHW/$REG"
{ WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $REG"; } > "$T/t7.jsonl"
check "register and carrier written by shell commands, changed in this turn" "$T/t7.jsonl" allow "$SHW"
{ WHEN="2099-01-01T00:00:00.000Z" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $REG"; } > "$T/t8.jsonl"
check "the same files named but unchanged since the turn began (negative control)" "$T/t8.jsonl" block "$SHW"
{ WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; sh "python3 /x/fix.py scripts/gen.py"; } > "$T/t9.jsonl"
check "shell-written carrier, no register entry" "$T/t9.jsonl" block "$SHW"
# --- Windows review 2026-11-12 (OS-19): the register named by an ABSOLUTE path - quoted with a space (native form on
# Windows), the drive form C:/... and the Git Bash form /c/... (only where cygpath exists: node elsewhere has no drives)
SPC="$T/sh w"; mkdir -p "$SPC/docs/maintenance" "$SPC/scripts"; touch "$SPC/scripts/gen.py"; cp "$SHW/$REG" "$SPC/$REG"
{ WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> \"$(native "$SPC")/$REG\""; } > "$T/t9a.jsonl"
check "register written by an absolute quoted path with a space" "$T/t9a.jsonl" allow "$SPC"
# portability windows-latest, train #510: the runner's temp folder is an 8.3 name (`RUNNER~1`, OS-8) - a `~` inside a
# segment ended the match. Measured on every OS with a folder named that way.
TLD="$T/RUN~1"; mkdir -p "$TLD/docs/maintenance" "$TLD/scripts"; touch "$TLD/scripts/gen.py"; cp "$SHW/$REG" "$TLD/$REG"
{ WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $(native "$TLD")/$REG"; } > "$T/t9d.jsonl"
check "register written by a path with an 8.3 short segment (RUN~1)" "$T/t9d.jsonl" allow "$TLD"
if command -v cygpath >/dev/null 2>&1; then
  M="$(cygpath -m "$SHW")"; U="/$(printf %s "${M:0:1}" | tr 'A-Z' 'a-z')${M:2}"
  { WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $M/$REG"; } > "$T/t9b.jsonl"
  check "register written by its drive path (cygpath -m form)" "$T/t9b.jsonl" allow "$SHW"
  { WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $U/$REG"; } > "$T/t9c.jsonl"
  check "register written by its Git Bash path (/c/... form)" "$T/t9c.jsonl" allow "$SHW"
else
  echo "  --  register written by its drive path and its /c/... path (Windows only: no cygpath here)"
fi

# --- 2026-11-08 (operator, question tool): a project repo names its own carriers in .claude/rules/carrier-paths.json
PRJ="$T/prj"; mkdir -p "$PRJ/.git" "$PRJ/.claude/rules" "$PRJ/docs/bench/layout" "$PRJ/.claude/skills/bench-run"
printf '%s\n' '{"carrier_paths": ["docs/bench/layout/*.py", ".claude/skills/*/SKILL.md"]}' > "$PRJ/.claude/rules/carrier-paths.json"
{ user "go"; asst "Cause: the generator took the pad positions from the photo."; write "$PRJ/docs/bench/layout/gen.py"; write "$CWD/$REG"; } > "$T/t10.jsonl"
check "a generator the project lists as a carrier counts" "$T/t10.jsonl" allow "$CWD"
{ user "go"; asst "Cause: the bench run read only the state file."; write "$PRJ/.claude/skills/bench-run/SKILL.md"; write "$CWD/$REG"; } > "$T/t11.jsonl"
check "a listed SKILL.md counts although it is .md" "$T/t11.jsonl" allow "$CWD"
{ user "go"; asst "Cause: the generator took the pad positions from the photo."; write "$PRJ/docs/notes.py"; write "$CWD/$REG"; } > "$T/t12.jsonl"
check "a project file outside the listed globs is no carrier (control)" "$T/t12.jsonl" block "$CWD"
NOP="$T/nop"; mkdir -p "$NOP/.git" "$NOP/docs/bench/layout"
{ user "go"; asst "Cause: the generator took the pad positions from the photo."; write "$NOP/docs/bench/layout/gen.py"; write "$CWD/$REG"; } > "$T/t13.jsonl"
check "the same path in a repo without carrier-paths.json is no carrier (control)" "$T/t13.jsonl" block "$CWD"

# --- must block: the instance fixed, the tool left as it was
{ user "go"; asst "Re-posted the request to the right group."; asst "Cause: the post tool does not check the audience."; } > "$T/t20.jsonl"
check "a self-found cause, no correction, no mechanism (the 2026-10-28 class)" "$T/t20.jsonl" block "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience."; write "scripts/post.py"; } > "$T/t21.jsonl"
check "cause and mechanism, but no register entry" "$T/t21.jsonl" block "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience."; write "$CWD/$REG"; } > "$T/t22.jsonl"
check "cause and register, but neither mechanism nor a carrier-none line" "$T/t22.jsonl" block "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience."; write ".claude/rules/working-rules.md"; write "$CWD/$REG"; } > "$T/t23.jsonl"
check "a rule written as prose (.md) is no mechanism" "$T/t23.jsonl" block "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience.
Carrier: none — the harness owns that path and offers no hook"; write "$CWD/$REG"; } > "$T/t24.jsonl"
check "carrier none with a reason but no operator words (the 2026-11-02 class)" "$T/t24.jsonl" block "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience.
Carrier: none — harness path, operator-ok: \"fine, just do it\""; write "$CWD/$REG"; } > "$T/t25.jsonl"
check "carrier none with an operator quote the operator never wrote" "$T/t25.jsonl" block "$CWD"
{ user "the harness owns that path, no hook there"; asst "Cause: the post tool does not check the audience.
Carrier: none — harness path, operator-ok: \"the harness owns that path\""; write "$CWD/$REG"; } > "$T/t26.jsonl"
check "carrier none with the operator's real words" "$T/t26.jsonl" allow "$CWD"
# --- must allow: no correction
{ user "go"; asst "ok"; user "and the show?"; asst "Fixed."; } > "$T/t7.jsonl"
check "no correction in the prompt" "$T/t7.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user 'he wrote "something went wrong" in the ticket, please read it'; asst "Read it."; } > "$T/t8.jsonl"
check "a correction only quoted" "$T/t8.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "why is the fan loud?"; asst "The fan curve."; } > "$T/t9.jsonl"
check "a why-question about the work, not about the agent" "$T/t9.jsonl" allow "$CWD"
# --- pasted text is not the operator's correction (turn-kind.cjs operatorWords, measured 2026-10-28):
# a pasted e-mail or log that says "why did you" / "something went wrong" opens no inquiry
MAIL=$'<pasted_content id="81eb">\nHi, why did you cancel the booking? Something went wrong on our side.\n</pasted_content id="81eb">'
{ user "go"; asst "ok"; user "$MAIL"$'\nplease draft a reply'; asst "Drafted."; } > "$T/t9a.jsonl"
check "a correction only inside a pasted block (a)" "$T/t9a.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "$MAIL"; asst "Read it."; } > "$T/t9b.jsonl"
check "a prompt that is only a paste" "$T/t9b.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "$MAIL"$'\nsomething went wrong with your last draft'; asst "Redrafted."; } > "$T/t9c.jsonl"
check "the correction outside the pasted block (b)" "$T/t9c.jsonl" block "$CWD"
P1=$'<pasted_content id="a1f0">\nlog one: fatal error\n</pasted_content id="a1f0">\n'
P2=$'\n<pasted_content id="b2e1">\nlog two: why did you restart?\n</pasted_content id="b2e1">'
{ user "go"; asst "ok"; user "${P1}compare these two logs${P2}"; asst "Compared."; } > "$T/t9d.jsonl"
check "two pasted blocks, plain words between them (c)" "$T/t9d.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "${P1}why did you skip the second one?${P2}"; asst "Reading it now."; } > "$T/t9e.jsonl"
check "two pasted blocks, the correction between them (c)" "$T/t9e.jsonl" block "$CWD"
# --- turn mechanics
{ user "go"; asst "ok"; user "something went wrong"; asst "Looking."; user "<task-notification>ci done</task-notification>"; asst "CI green."; } > "$T/t10.jsonl"
check "a notification turn after the correction (dispatcher says notification)" "$T/t10.jsonl" allow "$CWD" false notification
check "the correction turn itself, turn kind operator" "$T/t1.jsonl" block "$CWD" false operator
check "re-issue (stop_hook_active)" "$T/t1.jsonl" allow "$CWD" true
{ cat "$T/t1.jsonl"; user "Stop hook feedback: ROOT-CAUSE-GATE: ..."; asst "still looking"; } > "$T/t11.jsonl"
check "second stop in the same turn" "$T/t11.jsonl" allow "$CWD"
XP=',"stop_check":{"label":"CAUSE","marker":"ROOT-CAUSE-GATE"}'
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
CAUSE — reads as a correction"; asst "still looking"; } > "$T/t12.jsonl"
check "second stop in the same turn, echo by label" "$T/t12.jsonl" allow "$CWD"
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
CLASS — gate.cjs changed"; asst "ok"; } > "$T/t13.jsonl"
check "another check's line is not its own echo" "$T/t13.jsonl" block "$CWD"
XP=''
# --- 2026-11-11: held for a MISSING cause, the re-issued reply names the cause - the carrier is still owed (one more block)
{ cat "$T/t1.jsonl"; user "Stop hook feedback: ROOT-CAUSE-GATE: reads as a correction"; asst "Cause: the summary read a subset of the shopping folder (overview file never opened)."; } > "$T/t14.jsonl"
check "cause named only after the cause block, no mechanism (the 2026-11-11 class)" "$T/t14.jsonl" block "$CWD"
{ cat "$T/t14.jsonl"; user "Stop hook feedback: ROOT-CAUSE-GATE: names a cause - no mechanism written"; asst "Building it next."; } > "$T/t15.jsonl"
check "second block already given in the turn (at most two)" "$T/t15.jsonl" allow "$CWD"
{ cat "$T/t1.jsonl"; user "Stop hook feedback: ROOT-CAUSE-GATE: reads as a correction"; asst "Cause: the summary read a subset of the shopping folder."; write "scripts/sources.cjs"; write "$CWD/$REG"; } > "$T/t16.jsonl"
check "cause after the cause block, with mechanism and register" "$T/t16.jsonl" allow "$CWD"
{ user "go"; asst "Cause: the post tool does not check the audience."; user "Stop hook feedback: ROOT-CAUSE-GATE: names a cause - no mechanism written"; asst "ok"; } > "$T/t17.jsonl"
check "the first block was already the carrier block (cause before it): re-issue passes" "$T/t17.jsonl" allow "$CWD"
# --- 2026-11-11: the register entry is a CLASS entry - invariant without the instance's names, replay with a count
C="Cause: the summary read a subset of the source folder."
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "cause: subset read
replay: 3 hits"; } > "$T/t30.jsonl"
check "register entry without invariant" "$T/t30.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: pending - later"; } > "$T/t31.jsonl"
check "register entry with replay pending" "$T/t31.jsonl" block "$CWD"
# Windows review of #491: a date is no count; a core rule number is no instance name
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 2026-11-11, not run yet"; } > "$T/t31b.jsonl"
check "register entry whose replay is only a date" "$T/t31b.jsonl" block "$CWD"
# second Windows review: a digit that counts nothing is no count either
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: not run, waits for the v2.1.5 pin"; } > "$T/t31d.jsonl"
check "register entry whose replay names only a version" "$T/t31d.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: after 3 sessions"; } > "$T/t31e.jsonl"
check "register entry whose replay names a time span" "$T/t31e.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 12 of 40 transcripts"; } > "$T/t31f.jsonl"
check "register entry whose replay is n of m" "$T/t31f.jsonl" allow "$CWD"
# 2026-11-11 train-head review: real register lines count anything as "<n> <noun>", not only a fixed word list.
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 4 own drafts, 3 with the id"; } > "$T/t31g.jsonl"
check "register entry whose replay counts its own nouns" "$T/t31g.jsonl" allow "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 60 echoes, 47 blocks, 0 changed"; } > "$T/t31h.jsonl"
check "register entry whose replay lists several counts" "$T/t31h.jsonl" allow "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 1 (this case)"; } > "$T/t31i.jsonl"
check "register entry whose replay is a bare number (control)" "$T/t31i.jsonl" block "$CWD"
# 2026-11-23 (macOS instance, operator: "wenn ich auf einen fehler hinweise … musst du … generische fixes testen"; measured: 26 of
# 466 register replays counted only the incident's own session, 4 of them that day, all passed): a replay whose only scope is
# the incident's own session or the case itself is no replay over the history.
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: this session: 1 hit (this one)"; } > "$T/t31j.jsonl"
check "register entry whose replay counts only its own session" "$T/t31j.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: 2 hits (this case and one more) in the current transcript"; } > "$T/t31k.jsonl"
check "register entry whose replay scope is the current transcript" "$T/t31k.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: this session 1 hit; 7 hits in 60 earlier transcripts"; } > "$T/t31l.jsonl"
check "own session plus a wider scope with its count" "$T/t31l.jsonl" allow "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: none - the detector needs records that start today - recheck 2026-12-07"; } > "$T/t31m.jsonl"
check "a replay that cannot run yet, with reason and recheck (control)" "$T/t31m.jsonl" allow "$CWD"
# 2026-11-23, independent review of the strand: "the gate accepts the agent's claim that a replay ran" - a count must stand in
# the output of a command or an agent of the session, a printed text is no measurement.
E="invariant: a summary reads every source before it counts"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 0 hits in 60 transcripts"; } > "$T/t31n.jsonl"
check "a replay count no command printed (the review's case G)" "$T/t31n.jsonl" block "$CWD"
{ user "go"; asst "$C"; run "echo '0 hits in 60 transcripts'" "0 hits in 60 transcripts"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 0 hits in 60 transcripts"; } > "$T/t31o.jsonl"
check "a replay count only an echo printed" "$T/t31o.jsonl" block "$CWD"
{ user "go"; asst "$C"; run "node scripts/replay.cjs" "3 hits in 60 transcripts"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 7 hits in 60 transcripts"; } > "$T/t31p.jsonl"
check "a replay count that differs from what the run printed" "$T/t31p.jsonl" block "$CWD"
{ user "go"; asst "$C"; run "node scripts/replay.cjs --history" "scanned 60 transcripts: 7 hits"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 7 hits in 60 transcripts"; } > "$T/t31q.jsonl"
check "a replay count the run printed (control)" "$T/t31q.jsonl" allow "$CWD"
{ user "go"; asst "$C"; RUNTOOL=Agent run "count the hits over the history" "Result: 7 hits in 60 transcripts"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 7 hits in 60 transcripts"; } > "$T/t31r.jsonl"
check "a replay count an agent of the session reported (control)" "$T/t31r.jsonl" allow "$CWD"
# Windows review of #641 (2026-11-24, probe R5): PowerShell is the primary shell there; its run measures like Bash.
{ user "go"; asst "$C"; RUNTOOL=PowerShell run "node helpers/root-cause-gate.cjs --review 60" "scanned 60 transcripts: 7 hits"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 7 hits in 60 transcripts"; } > "$T/t31t.jsonl"
check "a replay count a PowerShell run printed" "$T/t31t.jsonl" allow "$CWD"
{ user "go"; asst "$C"; RUNTOOL=PowerShell run "Write-Output '7 hits in 60 transcripts'" "7 hits in 60 transcripts"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: 7 hits in 60 transcripts"; } > "$T/t31u.jsonl"
check "a replay count only a PowerShell Write-Output printed" "$T/t31u.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; NORUN=1 write "$CWD/$REG" "$E
replay: none - the detector needs records that start today - recheck 2026-12-07"; } > "$T/t31s.jsonl"
check "none with recheck needs no run (control)" "$T/t31s.jsonl" allow "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: a promise binds only with a mechanism (Working Rule #10)
replay: 6 turns"; } > "$T/t31c.jsonl"
check "invariant citing a core rule number" "$T/t31c.jsonl" allow "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: the shopping overview must list docs/business/list.md
replay: 4 hits"; } > "$T/t32.jsonl"
check "invariant names a path (the instance, not the rule)" "$T/t32.jsonl" block "$CWD"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$CWD/$REG" "invariant: PR #472 must not repeat the missing-carrier slip
replay: 4 hits"; } > "$T/t33.jsonl"
check "invariant names a PR number" "$T/t33.jsonl" block "$CWD"
# --- 2026-11-16 root-cause review: an entry is judged whenever the register is written, not only in a cause turn
{ user "go"; asst "Register entry added."; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: pending - after the pin"; } > "$T/t40.jsonl"
check "register written without a cause line, replay pending" "$T/t40.jsonl" block "$CWD"
{ user "go"; asst "Register entry added."; write "$CWD/$REG"; } > "$T/t41.jsonl"
check "register written without a cause line, complete entry" "$T/t41.jsonl" allow "$CWD"
{ user "go"; asst "Register entry added."; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: none - single case, no instrument reads it yet - recheck 2026-12-01"; } > "$T/t42.jsonl"
check "replay none with reason and recheck date" "$T/t42.jsonl" allow "$CWD"
{ user "go"; asst "Register entry added."; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: none - later"; } > "$T/t43.jsonl"
check "replay none without a recheck date" "$T/t43.jsonl" block "$CWD"
{ user "go"; asst "Register entry added."; write "$CWD/$REG" "invariant: a summary reads every source before it counts
replay: none - looked once on 2025-01-01"; } > "$T/t43b.jsonl"
check "replay none with a date but no recheck word (Windows review 2026-11-17)" "$T/t43b.jsonl" block "$CWD"
{ user "go"; asst "Done."; write "docs/notes.md" "x"; } > "$T/t44.jsonl"
check "no register write, no cause (control)" "$T/t44.jsonl" allow "$CWD"
mkdir -p "$T/cwdf/.claude/rules"; printf '{"invariant_forbidden":["\\\\bwaveshare\\\\b"]}' > "$T/cwdf/.claude/rules/root-cause-patterns.json"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$T/cwdf/$REG" "invariant: a waveshare splitter decision reaches the purchase list
replay: 4 hits"; } > "$T/t34.jsonl"
check "invariant uses an instance proper noun (instance data)" "$T/t34.jsonl" block "$T/cwdf"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$T/cwdf/$REG" "invariant: a decision taken in a question reaches its single home in the same session
replay: 18 hits in 13 sessions"; } > "$T/t35.jsonl"
check "domain-free invariant with a replay count" "$T/t35.jsonl" allow "$T/cwdf"
# written without text in the transcript (shell append): the newest entry on disk is judged
mkdir -p "$T/disk/docs/maintenance"; printf '## old\ninvariant: an older rule said once\nreplay: 2\n\n## new\ncause: x\n' > "$T/disk/$REG"
{ user "go"; asst "$C"; run "node scripts/replay.cjs" "5 turns"; write "scripts/sources.cjs"; write "$T/disk/$REG" ""; } > "$T/t36.jsonl"
check "entry on disk: the newest one lacks the invariant (an older one has it)" "$T/t36.jsonl" block "$T/disk"
printf '## new\ninvariant: a summary reads every source before it counts\nreplay: 5 turns\n' >> "$T/disk/$REG"
check "entry on disk: the newest one is complete" "$T/t36.jsonl" allow "$T/disk"
# a register without `## ` headings: the last block is judged, not the whole file (Windows review of #491, finding 3)
mkdir -p "$T/disk2/docs/maintenance"; printf 'invariant: an older rule said once\nreplay: 2 hits\n\ncause: x\n' > "$T/disk2/$REG"
check "entry on disk without headings: the last block lacks the invariant" "$T/t36.jsonl" block "$T/disk2"
# an edit that completes an entry of an earlier turn is judged with the entry it lands in (same review, finding 4)
mkdir -p "$T/disk3/docs/maintenance"; printf '## e1\ninvariant: a summary reads every source before it counts\nreplay: 7 turns in 40 transcripts\n\n## e2\ncause: y\n' > "$T/disk3/$REG"
{ user "go"; asst "$C"; write "scripts/sources.cjs"; write "$T/disk3/$REG" "replay: 7 turns in 40 transcripts"; } > "$T/t37.jsonl"
check "edit adds the replay line to an entry whose invariant stands" "$T/t37.jsonl" allow "$T/disk3"
printf '## e1\ncause: z\nreplay: 7 turns in 40 transcripts\n' > "$T/disk3/$REG"
check "edit adds the replay line to an entry without invariant" "$T/t37.jsonl" block "$T/disk3"

# --- other languages only as instance data (the German lines here are DATA an instance carries)
DE="$T/cwd-de"; mkdir -p "$DE/.claude/rules"
printf '%s\n' '{"correction_patterns": ["\\bschief ?gelaufen\\b", "\\bist doch schon\\b"], "cause_patterns": ["^[ \\t>*_-]*ursache\\b[^\\n]{0,24}:"], "own_cause_patterns": ["\\b(ich|habe ich)\\b[^\\n]{0,60}\\b(ohne|statt)\\b"]}' > "$DE/.claude/rules/root-cause-patterns.json"
{ user "los"; asst "ok"; user "ist doch schon aktiv! da ist was schief gelaufen"; asst "Frage im Register geschlossen."; } > "$T/t14.jsonl"
check "German correction without instance data" "$T/t14.jsonl" allow "$CWD"
check "German correction with instance data, no cause" "$T/t14.jsonl" block "$DE"
{ user "los"; asst "ok"; user "ist doch schon aktiv! da ist was schief gelaufen"; asst "Ursache: der Eintrag ist ein Schnappschuss vom 16.10., ich habe ihn gefragt, ohne das Thema zu lesen."; write "core/helpers/question-gate.cjs"; write "$DE/$REG"; } > "$T/t15.jsonl"
check "German correction with a German cause line" "$T/t15.jsonl" allow "$DE"
# --- 2026-12-09: a cause line that ANSWERS the operator's own question is no finding about our work (Windows instance,
# 2026-12-05: "why does the game stutter on battery" answered with "Cause not measured: ..." was held for a mechanism and a
# register entry; design by object from the macOS instance, shared memory core/reply-899-after-the-tag-root-cause-by-object)
DQ="$T/cwd-dq"; mkdir -p "$DQ/.claude/rules"
printf '%s\n' '{"cause_patterns": ["^[ \\t>*_-]*ursache\\b[^\\n]{0,24}:"], "question_patterns": ["\\b(warum|wieso|weshalb|woran liegt)\\b"], "own_action_patterns": ["\\b(ich|wir|mein\\w*|unser\\w*)\\b"], "stopword_patterns": ["^(?:offen|ursache|sobald|warum|wieso)$"]}' > "$DQ/.claude/rules/root-cause-patterns.json"
{ user "warum ruckelt das spiel im akku"; asst "Ursache offen: Windows drosselt die CPU am Akku, sobald das Netzteil fehlt."; } > "$T/aq1.jsonl"
check "the operator asked why; the cause line answers his question (the 2026-12-05 case)" "$T/aq1.jsonl" allow "$DQ"
{ user "warum ruckelt das spiel im akku"; asst "Ursache: ich habe vorhin den Energiesparplan auf Akku gestellt, dann das Spiel gestartet."; } > "$T/aq2.jsonl"
check "the same question, the cause names an own action: a finding" "$T/aq2.jsonl" block "$DQ"
{ user "los"; asst "Ursache: Windows drosselt die CPU am Akku, sobald das Netzteil fehlt."; } > "$T/aq3.jsonl"
check "the same cause line with no question of the operator: a finding (2026-10-28 class)" "$T/aq3.jsonl" block "$DQ"
{ user "warum ist der luefter so laut"; asst "Ursache offen: Windows drosselt die CPU am Akku, sobald das Netzteil fehlt."; } > "$T/aq4.jsonl"
check "a question about something else than the cause line explains: a finding" "$T/aq4.jsonl" block "$DQ"
{ user "why does the game stutter on battery?"; asst "Cause not measured: Windows throttles the CPU on battery when the charger is unplugged."; } > "$T/aq5.jsonl"
check "the English question answered by its cause line (built-ins)" "$T/aq5.jsonl" allow "$CWD"
{ user "why does the commit hang?"; asst "Cause: helpers/file-guard.cjs holds the commit while the tree is busy."; } > "$T/aq6.jsonl"
check "a question answered by a cause that names a brain tool: a finding" "$T/aq6.jsonl" block "$CWD"
{ user "why did you restart the server? something went wrong"; asst "Cause: the server restarts when its config changes."; } > "$T/aq7.jsonl"
check "a correction phrased as a question stays a finding (no own action named)" "$T/aq7.jsonl" block "$CWD"
{ user "what is on battery? why does the game stutter"; asst "My earlier count was wrong.
Cause not measured: Windows throttles the CPU on battery."; } > "$T/aq8.jsonl"
check "an answered question in a turn whose own text finds a mishap: a finding" "$T/aq8.jsonl" block "$CWD"
# content review of #908 (macOS instance, 2026-12-09): ten probes; six passed on the first head that main held - each a
# why-question answered by an impersonal or passive cause about OUR work, or a "?" inside a URL. P1-P10 as written there
# (P5, P6, P8 and P10 were described, not quoted: rebuilt to the description).
DQ2="$T/cwd-dq2"; mkdir -p "$DQ2/.claude/rules"
printf '%s\n' '{"cause_patterns": ["^[ \\t>*_-]*ursache\\b[^\\n]{0,24}:"], "question_patterns": ["\\b(warum|wieso|weshalb|woran liegt)\\b"], "own_action_patterns": ["\\b(ich|wir|mein\\w*|unser\\w*|skript\\w*|einstellung\\w*)\\b"], "stopword_patterns": ["^(?:offen|ursache|sobald|warum|wieso|seit)$"]}' > "$DQ2/.claude/rules/root-cause-patterns.json"
# P1 and P3 since 2026-12-10 (second review): "of ours" is measured - the session made the commit / the merge in an earlier turn
{ user "close the dispatcher bracket"; bcmd p1c "git commit -am 'dispatcher: close the bracket'"; asst "done"
  user "why does the build fail?"; asst "Cause: the build fails because commit 4f2a1c9 dropped a bracket in the dispatcher."; } > "$T/rp1.jsonl"
check "P1 a cause about a commit of ours (the session committed it) stays a finding" "$T/rp1.jsonl" block "$CWD"
{ user "why does the dispatcher deny every call?"; asst "Cause: pretool-dispatcher denies every call since its matcher list became empty."; } > "$T/rp2.jsonl"
check "P2 a bare tool name of ours stays a finding" "$T/rp2.jsonl" block "$CWD"
{ user "merge the feature and tag it"; bcmd p3c "git merge feat/x && git tag v2.1.0"; asst "merged"
  user "why is the release tag missing?"; asst "Cause: the release tag was never pushed after the merge."; } > "$T/rp3.jsonl"
check "P3 a passive own omission (the session merged and tagged) stays a finding" "$T/rp3.jsonl" block "$CWD"
{ user "see https://x.test/a?b=1 - the lint is red"; asst "Cause: the lint is red because a fixture name changed."; } > "$T/rp4.jsonl"
check "P4 a ? inside a URL asks nothing" "$T/rp4.jsonl" block "$CWD"
{ user "why does the game stutter? The battery is at 20 percent."; asst "Cause not measured: Windows throttles the CPU on battery."; } > "$T/rp5.jsonl"
check "P5 the shared word stands outside the question sentence" "$T/rp5.jsonl" block "$CWD"
{ user "warum ruckelt das spiel im akku?"; asst "Ursache offen: Windows drosselt die CPU am Akku, sobald das Netzteil fehlt."; } > "$T/rp6.jsonl"
check "P6 an instance with cause_patterns only (no own-action words) gets no pass" "$T/rp6.jsonl" block "$DE"
{ user "warum ist der export leer"; asst "Ursache: der Export ist leer, seit der Filter im Skript falsch gesetzt ist."; } > "$T/rp7.jsonl"
check "P7 a German passive cause about our script stays a finding (instance artefact words)" "$T/rp7.jsonl" block "$DQ2"
{ user "why is the fan loud?"; asst "Cause: the agent configured the fan curve to silent."; } > "$T/rp8.jsonl"
check "P8 the agent named as actor stays a finding" "$T/rp8.jsonl" block "$CWD"
{ user "why does the game stutter on battery?"; asst "Cause not measured: Windows throttles the CPU on battery when the charger is unplugged.
Cause: the battery profile set earlier in this run caps the game at 30 fps."; } > "$T/rp9.jsonl"
check "P9 a second cause line about an own setting of this run stays a finding" "$T/rp9.jsonl" block "$CWD"
check "P10 the battery question answered by its cause line passes" "$T/aq5.jsonl" allow "$CWD"
{ user "why does the export come out empty?"; write "$CWD/src/export_filter.txt" "x"; asst "Cause: the export filter drops every row without a date (export_filter)."; } > "$T/rp11.jsonl"
check "a cause naming a file this turn wrote (without its extension) stays a finding" "$T/rp11.jsonl" block "$CWD"
{ user "why does the game stutter on battery?"; asst "Cause not measured: Windows throttles the CPU on battery (see https://x.test/power?id=1)."; } > "$T/rp12.jsonl"
check "a ? inside a URL of the answer does not undo a real question (control)" "$T/rp12.jsonl" allow "$CWD"
{ user "warum ruckelt das spiel im akku?"; asst "Ursache: ich habe vorhin den Energiesparplan auf Akku gestellt."; } > "$T/aq9.jsonl"
check "an instance with own cause words but no own-action words gets no pass (its first person is invisible)" "$T/aq9.jsonl" block "$DE"
# second content review of #908 (macOS instance, 2026-12-10): the impersonal "why is X empty/broken/black?" answered by our
# own earlier change passed every word list. "Our work" is now what the SESSION touched - written paths, commands, MCP
# inputs, this turn and earlier ones: each probe is held once the session acted on the object its cause line names.
mcpc() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"%s","input":{"code":%s}}]}}\n' "$1" "$2" "$(js "$3")"; }
{ user "export the renders as jpg"; bcmd q1 "sed -i 's/png/jpg/' config/export-filter.ini"; asst "set"
  user "why is the output folder empty now?"; asst "Cause: the output folder is empty because the export filter was set to the wrong extension."; } > "$T/tq1.jsonl"
check "probe 1: empty output folder, the cause names the export filter the session changed (a command)" "$T/tq1.jsonl" block "$CWD"
{ user "move the css"; write "site/stylesheet.css" "body{}"; asst "moved"
  user "why does the page look broken?"; asst "Cause: the page looks broken because the stylesheet link points at the old folder."; } > "$T/tq2.jsonl"
check "probe 2: broken page, the cause names the stylesheet the session wrote (an earlier turn)" "$T/tq2.jsonl" block "$CWD"
{ user "frame the facade"; mcpc q3 mcp__blender__execute_blender_code "bpy.data.objects['Camera'].location = (0, 2, 1)"; asst "placed"
  user "why is the render black?"; asst "Cause: the render is black because the camera was placed inside the wall."; } > "$T/tq3.jsonl"
check "probe 3: black render, the cause names the camera the session moved (an MCP call)" "$T/tq3.jsonl" block "$CWD"
{ user "update the stylesheet"; write "site/stylesheet.css" "body{}"; asst "updated"
  user "why does the projector flicker?"; asst "Cause not measured: the projector flickers because its refresh runs at 50 Hz against the 60 Hz mains."; } > "$T/tq4.jsonl"
check "control: projector flicker with an outside 50/60 Hz cause, the session touched something else" "$T/tq4.jsonl" allow "$CWD"
{ user "why is the output folder empty now?"; asst "Cause: the output folder is empty because the export filter was set to the wrong extension."; } > "$T/tq5.jsonl"
check "control: the same cause line in a session that touched nothing it names (an outside cause by measurement)" "$T/tq5.jsonl" allow "$CWD"
# --- 2026-12-02 (macOS instance, 85 transcripts / 21 days: 5 of 5): a correction about the agent's conduct answered with a
# technical cause only - the line says why a check did not stop the agent, never why the agent did it
{ user "go"; asst "ok"; user "why did you add one file to the allow list? that is superficial, something went wrong"; asst "Cause: docs/business is a symlink to a repo outside the allowed folders, so every edit there asks."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/oc1.jsonl"
check "a correction answered with a technical cause only (the 2026-12-02 case)" "$T/oc1.jsonl" block "$CWD"
{ user "go"; asst "ok"; user "why did you add one file to the allow list? that is superficial, something went wrong"; asst "Cause: docs/business is a symlink to a repo outside the allowed folders.
I took the commit error as an obstacle and worked around it without reading it."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/oc2.jsonl"
check "the same with the agent's own conduct after the cause line" "$T/oc2.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "why did you ask that again?"; asst "Cause unknown - the record of that day is gone."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/oc3.jsonl"
check "a correction answered with cause unknown owes no conduct" "$T/oc3.jsonl" allow "$CWD"
# --- 2026-12-10 (Windows instance): a typed /goal leaves a command-frame record and its expansion as an isMeta record;
# the order text was judged as a correction. Neither is the operator correcting.
cmdrec() { printf '{"type":"user","timestamp":"2026-12-10T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "<command-message>$1</command-message>
<command-name>/$1</command-name>
<command-args>$2</command-args>")"; }
metarec() { printf '{"type":"user","isMeta":true,"timestamp":"2026-12-10T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
{ user "go"; asst "ok"; cmdrec goal "finish the release"; metarec "Goal: finish the release. Why did you not finish it yet? Something went wrong before - keep going until it is done."; asst "Working on the release."; } > "$T/sl1.jsonl"
check "an isMeta /goal expansion with correction words is no correction (the 2026-12-10 case)" "$T/sl1.jsonl" allow "$CWD"
{ user "go"; asst "ok"; cmdrec goal "why did you not finish? something went wrong"; asst "Working on it."; } > "$T/sl2.jsonl"
check "a turn opened by a typed slash command is not judged as a correction" "$T/sl2.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "Why did you not finish it yet? Something went wrong before - keep going until it is done."; asst "Working on the release."; } > "$T/sl3.jsonl"
check "the same words typed by the operator still read as a correction (control)" "$T/sl3.jsonl" block "$CWD"
{ user "go"; asst "ok"; user "why did you ask that again?"; asst "Why it did not work: the record was a snapshot of 2026-10-16 - I asked from it without reading the topic."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/sl4.jsonl"
check "a reply 'why it did not work: ...' counts as a named cause" "$T/sl4.jsonl" allow "$CWD"
{ user "go"; asst "ok"; user "why did you ask that again?"; asst "What was wrong: I asked from the record without reading the topic."; write "core/helpers/question-gate.cjs"; write "$CWD/$REG"; } > "$T/sl5.jsonl"
check "a reply 'what was wrong: ...' counts as a named cause" "$T/sl5.jsonl" allow "$CWD"
{ WHEN="$NOW" user "go"; asst "Cause: the generator took the pad positions from the photo."; run "node scripts/replay.cjs" "2 cases in 40 transcripts"; sh "python3 /x/fix.py scripts/gen.py"; sh "cat /x/e.md >> $REG"; } > "$T/oc4.jsonl"
check "a cause without a correction owes no conduct (negative control)" "$T/oc4.jsonl" allow "$SHW"
# --- 2026-12-02: an access error whose text names the cause, worked around without saying it
{ user "commit the stock list"; bashq s1; okres s1 true "fatal: pathspec 'docs/business/lager/bestand.csv' is beyond a symbolic link"; asst "Committed in the business repo instead."; } > "$T/sl1.jsonl"
check "a commit through a symlinked folder done elsewhere, unclassified" "$T/sl1.jsonl" block "$CWD"
{ user "start the probe"; bashq s2; okres s2 true "OSError: [Errno 48] Address already in use"; asst "Bound to 9001 instead."; } > "$T/sl2.jsonl"
check "a port that would not bind moved silently" "$T/sl2.jsonl" block "$CWD"
{ user "commit the stock list"; bashq s3; okres s3 true "fatal: pathspec 'x' did not match any file(s) known to git"; asst "Wrong file name, fixed."; } > "$T/sl3.jsonl"
check "a plain pathspec typo is no access signal (negative control)" "$T/sl3.jsonl" allow "$CWD"

# --- the review: counts over a directory of transcripts, carrier = a mechanism file written
# within five turns
RD="$T/review"; mkdir -p "$RD"
{ WHEN=2026-10-01T10:00:00.000Z user "go"; asst "ok"; WHEN=2026-10-01T11:00:00.000Z user "something went wrong"; asst "Fixed."; WHEN=2026-10-01T12:00:00.000Z user "next"; write "core/helpers/some-gate.cjs"; asst "built"; } > "$RD/a.jsonl"
{ WHEN=2026-10-02T10:00:00.000Z user "why did you stop?"; asst "Cause: the watcher had no deadline (loop-watchdog.sh line 40)."; WHEN=2026-10-02T11:00:00.000Z user "ok"; asst "done"; } > "$RD/b.jsonl"
{ WHEN=2026-09-30T10:00:00.000Z user "that is wrong"; asst "Changed the value."; } > "$RD/c.jsonl"
out="$(cd "$CWD" && node "$G" --review 10 --dir "$(native "$RD")" 2>&1)"
case "$out" in *'transcripts 3 · operator turns 6 · corrections 3 · reply named a cause 1 (33 %) · a mechanism file written within 5 turns 1 (33 %)'*) ok "review counts corrections, causes and carriers";;
  *) bad "review counts: $out";; esac
case "$out" in *'| 2026-09 | 1 | 0 | 0 |'*'| 2026-10 | 2 | 1 | 1 |'*) ok "review tallies per month";; *) bad "review months: $out";; esac
case "$out" in *'(no mechanism within 5 turns): "that is wrong"'*'(mechanism written later): "something went wrong"'*) ok "review lists the corrections without a cause, oldest first";; *) bad "review list: $out";; esac
out="$(cd "$CWD" && node "$G" --review 10 --since 2026-10-02 --dir "$(native "$RD")" 2>&1)"
case "$out" in *'corrections 1 ·'*) ok "review --since cuts older turns";; *) bad "review since: $out";; esac
# 2026-11-02: a headless classifier call's transcript (entrypoint sdk-cli) is no session and adds no correction.
printf '{"type":"user","entrypoint":"sdk-cli","timestamp":"2026-10-03T10:00:00.000Z","message":{"role":"user","content":"something went wrong"}}\n' > "$RD/headless.jsonl"
out="$(cd "$CWD" && node "$G" --review 10 --dir "$(native "$RD")" 2>&1)"
case "$out" in *'transcripts 3 · operator turns 6 · corrections 3 ·'*) ok "a headless classifier transcript is left out";; *) bad "headless counted: $out";; esac
rm -f "$RD/headless.jsonl"
# 2026-11-02 (audit-audit): the register says who found each mishap; the review counts it.
mkdir -p "$CWD/docs/maintenance"
printf '%s\n' '# reg' '## a' 'found-by: operator' 'should-have: brain-scan' 'replay: 1' '## b' 'found-by: recorder-report' 'replay: 1' '## c' 'replay: 1' > "$CWD/$REG"
out="$(cd "$CWD" && node "$G" --review 10 --dir "$(native "$RD")" 2>&1)"
case "$out" in *'found-by named 2, of them by a check 1'*) ok "review counts who found the register entries";; *) bad "found-by: $out";; esac
# without --dir the transcripts are found where Claude Code keeps them: every non-alphanumeric
# character of the project path becomes '-' (a dot here; the drive colon on Windows)
PROJ="$T/my.brain"; mkdir -p "$PROJ"
SLUG="$(node -e 'process.stdout.write(require("path").resolve(process.argv[1]).replace(/[^A-Za-z0-9]/g,"-"))' "$(native "$PROJ")")"
mkdir -p "$T/fakehome/.claude/projects/$SLUG"; cp "$RD/a.jsonl" "$T/fakehome/.claude/projects/$SLUG/"
out="$(cd "$PROJ" && HOME="$(native "$T/fakehome")" USERPROFILE="$(native "$T/fakehome")" CLAUDE_PROJECT_DIR="$(native "$PROJ")" node "$G" --review 10 2>&1)"
case "$out" in *'transcripts 1 ·'*) ok "review finds the project's transcripts by the minted folder name";; *) bad "review default dir: $out";; esac
# 2026-12-09: the review counts and lists the turns the answer rule releases, so they can be judged by hand
RQ="$T/review-answer"; mkdir -p "$RQ"; cp "$T/aq5.jsonl" "$T/t20.jsonl" "$RQ/"
out="$(cd "$CWD" && node "$G" --review 10 --dir "$(native "$RQ")" 2>&1)"
case "$out" in *'without a mechanism write in the same turn 2 (100 %), of them answering the operator'"'"'s own question 1'*'stutter on battery?" -> "Cause not measured'*) ok "review counts and lists the answers to the operator's question";;
  *) bad "review answer count: ${out:0:400}";; esac
out="$(cd "$CWD" && node "$G" --review 10 --dir "$T/nowhere" 2>&1)"
case "$out" in *'no transcripts under'*) ok "review without transcripts says so";; *) bad "review nowhere: $out";; esac

# --- negative control
printf 'process.stdin.resume();process.stdin.on("end",()=>process.exit(0));\n' > "$T/stub.cjs"
before=$fail; fail=0
for c in t1 t2 t3; do GATE="$T/stub.cjs" check "stub on $c" "$T/$c.jsonl" block "$CWD" >/dev/null; done
caught=$fail; fail=$before
[ "$caught" = 1 ] && ok "always-allow stub fails the must-block cases" || bad "negative control: stub passed"

# --- the prompt classifier's record opens the inquiry when the words miss (2026-10-30, macOS instance)
IC="$T/intent"; mkdir -p "$IC/.claude-state"
WHEN=2026-10-30T18:13:30.000Z
{ user "go"; asst "ok"; user "find the cause and fix it at the root, now"; asst "Done."; } > "$T/sess-rc.jsonl"
check "words miss, no classifier record: allows (control)" "$T/sess-rc.jsonl" allow "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"sess-rc","mode":"hook","model":{"asks_open":false,"mode_on":false,"mode_off":false,"correction":true}}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "classifier reads correction=true: the inquiry opens" "$T/sess-rc.jsonl" block "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"other","mode":"hook","model":{"correction":true}}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "a record of another session does not count" "$T/sess-rc.jsonl" allow "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"sess-rc","mode":"hook","model":{"correction":false}}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "classifier reads no correction: allows" "$T/sess-rc.jsonl" allow "$IC"
# 2026-11-18 (operator decision): the record decides both ways - a word hit the model reads as no correction passes
{ user "go"; asst "ok"; user "that is already active! something went wrong"; asst "Done."; } > "$T/sess-rw.jsonl"
: > "$IC/.claude-state/intent-classifier.jsonl"
check "words hit, no record: blocks (control)" "$T/sess-rw.jsonl" block "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"sess-rw","mode":"hook","model":{"correction":false}}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "words hit, the record reads no correction: allows" "$T/sess-rw.jsonl" allow "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"sess-rw","mode":"hook","model":null}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "a failed classifier call falls back to the words: blocks" "$T/sess-rw.jsonl" block "$IC"
printf '{"at":"2026-10-30T18:13:35.000Z","session":"sess-rw","mode":"hook","prompt":"something else entirely","model":{"correction":false}}\n' > "$IC/.claude-state/intent-classifier.jsonl"
check "a record of another prompt does not count: blocks" "$T/sess-rw.jsonl" block "$IC"
unset WHEN

# --- a correction typed mid-turn (queued_command attachment, 2026-10-29 / 2026-11-02, macOS instance)
qcmd() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$1")"; }
qpeer() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"peer"}}}\n' "$(js "$1")"; }
{ user "work through the list"; asst "on it"; qcmd "that is already active! something went wrong"; asst "Closed the question in the register."; } > "$T/q1.jsonl"
check "a correction typed mid-turn, answered without a cause" "$T/q1.jsonl" block "$CWD"
{ user "work through the list"; asst "on it"; qcmd "that is already active! something went wrong"; asst "Cause unknown — the transcript of that session is gone; what is missing: the register's state of that day.
Carrier: none — the cause is unknown, nothing to build until it is measured, operator-ok: \"that is already active! something went wrong\""; write "$CWD/$REG"; } > "$T/q2.jsonl"
check "a mid-turn correction answered with a cause line" "$T/q2.jsonl" allow "$CWD"
{ user "work through the list"; asst "on it"; qpeer "that is already active! something went wrong"; asst "noted"; } > "$T/q3.jsonl"
check "negative control: the same words from a peer session are no operator correction" "$T/q3.jsonl" allow "$CWD"
# --- a correction typed mid-turn and FOLLOWED by another typed message (2026-11-04, macOS instance: 18 of 33 correction
# segments in 80 transcripts were not the last of their turn and the gate judged the last only; 4 got no cause at all)
{ user "work through the list"; asst "on it"; qcmd "that is already active! something went wrong"; asst "On it."; qcmd "and note the log path for later"; asst "Noted."; } > "$T/q4.jsonl"
check "a mid-turn correction followed by another message, answered without a cause" "$T/q4.jsonl" block "$CWD"
{ user "work through the list"; asst "on it"; qcmd "that is already active! something went wrong"; asst "On it."; qcmd "and note the log path for later"; asst "Cause unknown — the transcript of that session is gone; what is missing: the register's state of that day.
Carrier: none — the cause is unknown, nothing to build until it is measured, operator-ok: \"that is already active! something went wrong\""; write "$CWD/$REG"; } > "$T/q5.jsonl"
check "the cause named after the later message answers the earlier correction" "$T/q5.jsonl" allow "$CWD"
# --- a correction given as a question-tool answer (2026-12-05, macOS instance: of 22 reproach-shaped answers since
# 2026-11-04 none was judged - the gate read typed prompts and mid-turn messages only)
ans() { printf '{"type":"user","timestamp":"2026-10-26T10:05:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "User has answered your questions: \"Release now?\"=\"$2\". You can now continue.")"; }
{ user "work through the list"; asst "on it"; aq a1; ans a1 "why did you wait with it? something went wrong"; asst "Released."; } > "$T/qa1.jsonl"
check "a correction given as a question-tool answer, answered without a cause" "$T/qa1.jsonl" block "$CWD"
{ user "work through the list"; asst "on it"; aq a1; ans a1 "why did you wait with it? something went wrong"; asst "Cause unknown — the transcript of that session is gone; what is missing: the register's state of that day.
Carrier: none — the cause is unknown, nothing to build until it is measured, operator-ok: \"why did you wait with it? something went wrong\""; write "$CWD/$REG"; } > "$T/qa2.jsonl"
check "  ... answered with a cause line after the answer" "$T/qa2.jsonl" allow "$CWD"
{ user "work through the list"; asst "on it"; aq a1; ans a1 "Yes, release now (Recommended)"; asst "Released."; } > "$T/qa3.jsonl"
check "negative control: a plain choice in the question tool is no correction" "$T/qa3.jsonl" allow "$CWD"
{ user "work through the list"; asst "on it"; refuse a1 "held"; asst "Released."; } > "$T/qa4.jsonl"
check "negative control: a refused question (error result) carries no operator words" "$T/qa4.jsonl" allow "$CWD"
# the classifier's answer record of THIS question decides, not the nearest other one (measured 2026-12-05: two answers a
# minute apart, the first record was the other question's)
{ user "work through the list"; asst "on it"; aq a1; ans a1 "hmm, the other way"; asst "Released."; } > "$T/qa5.jsonl"
printf '%s\n' '{"at":"2026-10-26T10:04:59.000Z","mode":"answer","session":"qa5","model":{"correction":false},"prompt":"Question: Something else entirely?"}' \
  '{"at":"2026-10-26T10:05:30.000Z","mode":"answer","session":"qa5","model":{"correction":true},"prompt":"Question: Release now?"}' > "$T/ic5.jsonl"
INTENT_CLASSIFIER_LOG="$(native "$T/ic5.jsonl")" check "the record naming this question reads it as a correction (no word hit)" "$T/qa5.jsonl" block "$CWD"
{ user "work through the list"; asst "on it"; aq a1; ans a1 "why did you wait with it? something went wrong"; asst "Released."; } > "$T/qa6.jsonl"
printf '%s\n' '{"at":"2026-10-26T10:05:02.000Z","mode":"answer","session":"qa6","model":{"correction":false},"prompt":"Question: Release now?"}' > "$T/ic6.jsonl"
INTENT_CLASSIFIER_LOG="$(native "$T/ic6.jsonl")" check "  ... and its no beats a word hit (the model decides, operator 2026-11-18)" "$T/qa6.jsonl" allow "$CWD"
{ user "work through the list"; asst "on it"; aq a1; ans a1 "Yes, release now (Recommended)"; asst "Released."; } > "$T/qa7.jsonl"
printf '%s\n' '{"at":"2026-10-26T10:05:01.000Z","mode":"answer","session":"qa7","model":{"correction":true},"prompt":"Question: Something else?"}' > "$T/ic7.jsonl"
INTENT_CLASSIFIER_LOG="$(native "$T/ic7.jsonl")" check "picking the recommended option is no correction, even next to a sibling's correction record" "$T/qa7.jsonl" allow "$CWD"

# --- --pre (PreToolUse): in a correction turn the class comes before the instance (operator 2026-11-03: "or once again
# only the instance fixed afterwards instead of the class?"). The day's case: the first edit went to the model script.
pre() { # $1 name, $2 transcript, $3 target file, $4 deny|allow
  local out
  out="$(printf '{"transcript_path":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":%s}}' "$(native "$2")" "$(native "$CWD")" \
    "$(js "$3")" | CLAUDE_PROJECT_DIR="$(native "$CWD")" node "$G" --pre 2>&1)"
  if [ "$4" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*) ok "$1 denies";; *) bad "$1 did not deny: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 denied wrongly: '$out'"
  fi
}
{ user "go"; asst "ok"; user "why did you build it like that? the card falls out, something went wrong"; asst "Cause: the lip was measured at one ray."; } > "$T/p1.jsonl"
pre "correction turn, first edit to the model (the 2026-11-03 case)" "$T/p1.jsonl" "models/card-holder/card_holder.py" deny
pre "the carrier itself (tools/) passes" "$T/p1.jsonl" "tools/print_gates.py" allow
pre "a ledger or register (.md) passes" "$T/p1.jsonl" "docs/maintenance/carrier-register.md" allow
# A throwaway script in the temp area is no instance file (2026-11-28: a scratchpad reader script was held).
TMPN="$(node -e 'process.stdout.write(require("os").tmpdir())')"
pre "a throwaway script in the temp area passes" "$T/p1.jsonl" "$TMPN/session-x/scratchpad/count-lines.py" allow
pre "control: the same script name in the project still holds" "$T/p1.jsonl" "scratchpad/count-lines.py" deny
# Windows review of #710: a project worktree under the scratchpad is real work, not a throwaway - only a path outside a
# git work tree is exempt
git init -q "$T/wt" && mkdir -p "$T/wt/models"
pre "a project worktree in the temp area still holds" "$T/p1.jsonl" "$(native "$T")/wt/models/card_holder.py" deny
{ user "go"; asst "ok"; user "why did you build it like that? something went wrong"; write "tools/print_gates.py"; } > "$T/p2.jsonl"
pre "a carrier already written this turn frees the instance edit" "$T/p2.jsonl" "models/card-holder/card_holder.py" allow
{ user "go"; asst "ok"; user "why did you build it like that? something went wrong"; asst "Carrier: none - a one-off typo in a label, no tool produced it"; } > "$T/p3.jsonl"
pre "Carrier: none with a reason frees it" "$T/p3.jsonl" "models/card-holder/card_holder.py" allow
# 2026-12-15: text before a tool call may stand in no transcript record; the escape is read from the held call too
pre_in() { # $1 name, $2 transcript, $3 tool_input json, $4 deny|allow, [$5 tool name, default Edit]
  local out
  out="$(printf '{"transcript_path":"%s","cwd":"%s","tool_name":"%s","tool_input":%s}' "$(native "$2")" "$(native "$CWD")" "${5:-Edit}" "$3" \
    | CLAUDE_PROJECT_DIR="$(native "$CWD")" node "$G" --pre 2>&1)"
  if [ "$4" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*) ok "$1 denies";; *) bad "$1 did not deny: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 denied wrongly: '$out'"
  fi
}
pre_in "a Carrier: none comment in the held edit's own content frees it" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","new_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2"}' allow
pre_in "control: the same words outside a comment line still hold" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","new_string":"Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2"}' deny
pre_in "control: an edit without the line still holds" "$T/p1.jsonl" '{"file_path":"models/card_holder.py","new_string":"LIP = 2"}' deny
# review of #1082: other comment leads, CRLF, and only lines the call ADDS (a comment persists in the file)
pre_in "a // comment line frees it" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.js","new_string":"// Carrier: none - a one-off typo in a label, no tool produced it\nconst LIP = 2;"}' allow
pre_in "an <!-- --> comment line frees it" "$T/p1.jsonl" \
  '{"file_path":"site/card.html","new_string":"<!-- Carrier: none - a one-off typo in a label, no tool produced it -->\n<p>2</p>"}' allow
pre_in "a # comment line in CRLF content frees it" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","new_string":"# Carrier: none - a one-off typo in a label, no tool produced it\r\nLIP = 2\r\n"}' allow
pre_in "control: a comment line kept from old_string frees nothing" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","old_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 1","new_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2"}' deny
pre_in "control: a MultiEdit comment line kept from its old_string frees nothing" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","edits":[{"old_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 1","new_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2"}]}' deny MultiEdit
# 2026-12-21 (macOS instance, a suite worktree): the hold says "remove it with the next edit", and the edit that removes
# exactly the escape line was held again - it adds no comment, so nothing freed it. Removing the escape alone passes.
pre_in "an edit that only removes the escape comment passes" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","old_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2","new_string":"LIP = 2"}' allow
pre_in "control: removing the escape AND changing code still holds" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","old_string":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2","new_string":"LIP = 3"}' deny
pre_in "control: removing another comment line still holds" "$T/p1.jsonl" \
  '{"file_path":"models/card_holder.py","old_string":"# tab width\nLIP = 2","new_string":"LIP = 2"}' deny
# Review of #1149: one reader of the comment lead for the line added and the line removed. Two copies had already drifted:
# the reason below counts when it is added, but its removal was held.
SHORT='<!-- Carrier: none - typo -->'
pre_in "a short html escape frees the edit that adds it" "$T/p1.jsonl" \
  '{"file_path":"site/card.html","old_string":"<p>1</p>","new_string":"'"$SHORT"'\n<p>2</p>"}' allow
pre_in "  ... and the edit that only removes it passes too" "$T/p1.jsonl" \
  '{"file_path":"site/card.html","old_string":"'"$SHORT"'\n<p>2</p>","new_string":"<p>2</p>"}' allow
pre_in "control: removing an html comment that is no escape still holds" "$T/p1.jsonl" \
  '{"file_path":"site/card.html","old_string":"<!-- tab width -->\n<p>2</p>","new_string":"<p>2</p>"}' deny
# CodeQL reads a regex with the html comment opener among its alternatives as an html filter (release 2.1.16)
grep -nE '<!--\||\|<!--' "$G" >/dev/null && bad "a regex of the gate lists the html comment opener" || ok "no regex of the gate lists the html comment opener"
mkdir -p "$CWD/models"
printf '# Carrier: none - a one-off typo in a label, no tool produced it\r\nLIP = 1\r\n' > "$CWD/models/stale_holder.py"
pre_in "control: a full Write keeping an earlier turn's comment (on disk, CRLF) frees nothing" "$T/p1.jsonl" \
  '{"file_path":"models/stale_holder.py","content":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2\n"}' deny Write
pre_in "a full Write adding the comment to a file without it frees it" "$T/p1.jsonl" \
  '{"file_path":"models/new_holder.py","content":"# Carrier: none - a one-off typo in a label, no tool produced it\nLIP = 2\n"}' allow Write
# 2026-12-21 (macOS instance, a suite worktree): the MCP server's own source (mcp/src/*.ts) of a tool suite was held as an
# instance file - the folder list knows no mcp/, and no suite ships a carrier-paths.json. A repo whose git top carries a
# plugin manifest is a tool repo: its code is the carrier by construction; a carrier-paths.json still decides where present.
PLG="$T/plg"; git init -q "$PLG" && mkdir -p "$PLG/.claude-plugin" "$PLG/mcp/src"
printf '%s\n' '{"name": "demo-suite"}' > "$PLG/.claude-plugin/plugin.json"
pre "the MCP source of a plugin repo is the carrier" "$T/p1.jsonl" "$(native "$PLG")/mcp/src/x.ts" allow
NPL="$T/npl"; git init -q "$NPL" && mkdir -p "$NPL/mcp/src"
pre "control: the same file in a repo without a plugin manifest still holds" "$T/p1.jsonl" "$(native "$NPL")/mcp/src/x.ts" deny
PLC="$T/plc"; git init -q "$PLC" && mkdir -p "$PLC/.claude-plugin" "$PLC/.claude/rules" "$PLC/mcp/src"
printf '%s\n' '{"name": "demo-suite"}' > "$PLC/.claude-plugin/plugin.json"
printf '%s\n' '{"carrier_paths": ["lib/**"]}' > "$PLC/.claude/rules/carrier-paths.json"
pre "control: a plugin repo whose carrier-paths.json lists only lib/** holds mcp/src" "$T/p1.jsonl" "$(native "$PLC")/mcp/src/x.ts" deny
PLD="$T/pld"; git init -q "$PLD" && mkdir -p "$PLD/.claude-plugin/plugin.json" "$PLD/mcp/src"
pre "control: a plugin.json that is no file (an empty folder of that name) makes no plugin repo" "$T/p1.jsonl" "$(native "$PLD")/mcp/src/x.ts" deny
# Review of #1153: a leading UTF-8 BOM (some Windows editors and shells write one) is no broken file
PLB="$T/plb"; git init -q "$PLB" && mkdir -p "$PLB/.claude-plugin" "$PLB/mcp/src"
printf '\357\273\277%s\n' '{"name": "demo-suite"}' > "$PLB/.claude-plugin/plugin.json"
pre "a plugin manifest with a BOM still makes a plugin repo" "$T/p1.jsonl" "$(native "$PLB")/mcp/src/x.ts" allow
printf '%s\n' '{"name": "demo-suite"}' > "$PLB/.claude-plugin/plugin.json"   # a clean manifest: only the list has the BOM
mkdir -p "$PLB/.claude/rules"; printf '\357\273\277%s\n' '{"carrier_paths": ["lib/*.ts"]}' > "$PLB/.claude/rules/carrier-paths.json"
pre "a carrier-paths.json with a BOM still decides: mcp/src holds" "$T/p1.jsonl" "$(native "$PLB")/mcp/src/x.ts" deny
pre "  ... and its own lib/ passes (control)" "$T/p1.jsonl" "$(native "$PLB")/lib/x.ts" allow
# Review of #1153: a relative write belongs to the session's cwd, wherever the hook process or the review stands
{ user "go"; asst "Cause: the lip was measured at one ray."; write "models/card_holder.py"; write "$CWD/$REG"; } > "$T/t15.jsonl"
( cd "$PLG" && check "Stop check: a relative write is no carrier because the hook runs in a plugin repo" "$T/t15.jsonl" block "$CWD"; exit "$fail" ) || fail=1
RB="$T/review-base"; mkdir -p "$RB"
{ WHEN=2026-10-01T10:00:00.000Z user "something went wrong"; asst "Cause: the lip was measured at one ray."; write "models/card_holder.py"; } > "$RB/a.jsonl"
out="$(cd "$PLG" && CLAUDE_PROJECT_DIR="$(native "$CWD")" node "$G" --review 10 --dir "$(native "$RB")" 2>&1)"
case "$out" in *'within 5 turns 0 (0 %)'*'without a mechanism write in the same turn 1 (100 %)'*) ok "review: a relative write is no carrier because the review runs in a plugin repo";;
  *) bad "review base: ${out:0:300}";; esac
{ user "go"; asst "Cause: the save tool did not mark the show unsaved."; write "$PLG/mcp/src/unsaved.ts"; write "$CWD/$REG"; } > "$T/t14.jsonl"
check "Stop check: a plugin repo's source counts as the mechanism write" "$T/t14.jsonl" allow "$CWD"
{ user "make the tab narrower"; asst "ok"; } > "$T/p4.jsonl"
pre "negative control: an order, no correction" "$T/p4.jsonl" "models/card-holder/card_holder.py" allow
# 2026-12-13: a sub-agent's call carries the PARENT's transcript_path plus agent_id; its turn is its own file. The parent's
# correction must not hold the agent's edit, the agent's own correction still does.
pre_agent() { # $1 name, $2 parent transcript, $3 agent id, $4 target, $5 deny|allow
  local out
  out="$(printf '{"transcript_path":"%s","agent_id":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":%s}}' "$(native "$2")" "$3" \
    "$(native "$CWD")" "$(js "$4")" | CLAUDE_PROJECT_DIR="$(native "$CWD")" node "$G" --pre 2>&1)"
  if [ "$5" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*) ok "$1 denies";; *) bad "$1 did not deny: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 denied wrongly: '$out'"
  fi
}
mkdir -p "$T/p1/subagents"
{ user "fix the two review findings on the suite PR"; asst "reading the review"; } > "$T/p1/subagents/agent-a1.jsonl"
pre_agent "a sub-agent's edit under a parent's correction passes (its own turn has none)" "$T/p1.jsonl" a1 "mcp/server.py" allow
{ user "fix it"; asst "ok"; user "why did you build it like that? something went wrong"; } > "$T/p1/subagents/agent-a2.jsonl"
pre_agent "control: the sub-agent's own correction still holds" "$T/p1.jsonl" a2 "mcp/server.py" deny
pre_agent "no agent transcript: not measured, never the parent's" "$T/p1.jsonl" a3 "mcp/server.py" allow

# --- wortmuster-03 (2026-12-18): the reply classifier's record of THIS closing reply (helpers/reply-record.cjs) releases
# a cause-line or self-surprise word hit when it reads no mishap; the words trigger and decide without a record. A
# correction turn and a register entry's gaps keep their hold whatever the record says.
RL="$T/rc-reply.jsonl"; : > "$RL"
# rrec <session> <closing reply> <model JSON>: one hook record as reply-classifier.cjs writes it (tail + sha1)
rrec() { node -e 'const [s,t,m]=process.argv.slice(1);const r={at:new Date(Date.now()+900).toISOString(),mode:"hook",session:s,model:JSON.parse(m),text:t.slice(-600),sha1:require("crypto").createHash("sha1").update(t.replace(/\s+/g," ").trim()).digest("hex")};process.stdout.write(JSON.stringify(r)+"\n")' "$1" "$2" "$3" >> "$RL"; }
rcheck() { # $1 name, $2 transcript, $3 block|allow
  local out
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$2")" "$(native "$CWD")" \
    | CLAUDE_PROJECT_DIR="$(native "$CWD")" REPLY_CLASSIFIER_LOG="$(native "$RL")" REPLY_RECORD_WAIT_MS=300 node "${GATE:-$G}" 2>&1)"
  if [ "$3" = block ]; then case "$out" in *'"decision":"block"'*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"; fi
}
NO='{"mishap":false,"mishap_unworked":false,"mishap_kinds":[],"cause_claim":true}'
YES='{"mishap":true,"mishap_unworked":true,"mishap_kinds":["own_mistake"],"cause_claim":true}'
ST='onPC is off. It quit three times today; the cause is not measured yet.'
{ user "status?"; asst "$ST"; } > "$T/wm1.jsonl"
rcheck "a status cause line, no record: the words hold" "$T/wm1.jsonl" block
rrec wm2 "$ST" "$NO"; cp "$T/wm1.jsonl" "$T/wm2.jsonl"
rcheck "a status cause line the record reads as no mishap passes" "$T/wm2.jsonl" allow
rrec wm3 "$ST" "$YES"; cp "$T/wm1.jsonl" "$T/wm3.jsonl"
rcheck "a status cause line the record reads as a mishap holds" "$T/wm3.jsonl" block
rrec wm4 "$ST" null; cp "$T/wm1.jsonl" "$T/wm4.jsonl"
rcheck "a failed classifier call leaves the words in charge" "$T/wm4.jsonl" block
rrec other "$ST" "$NO"; cp "$T/wm1.jsonl" "$T/wm5.jsonl"
rcheck "another session's record decides nothing" "$T/wm5.jsonl" block
{ user "status?"; asst "$ST"; NORUN=1 write "$CWD/docs/maintenance/carrier-register.md" "incident: onPC quit"; } > "$T/wm6.jsonl"
rrec wm6 "$ST" "$NO"
rcheck "no mishap, but a register entry written with gaps stays held for its gaps" "$T/wm6.jsonl" block
{ user "status?"; asst "$ST"; write "core/helpers/onpc-watch.cjs"; } > "$T/wm12.jsonl"
rrec wm12 "$ST" "$NO"
rcheck "no mishap read, but the turn wrote a mechanism: its cause is ours, the entry stays owed" "$T/wm12.jsonl" block
# Windows review of #1119: the record reads only the closing text - a Traceback or a hook timeout of the turn still holds
{ user "status?"; bashq x1; okres x1 true 'Traceback (most recent call last):
  File "count.py", line 3, in <module>
KeyError: rules'; asst "$ST"; } > "$T/wm13.jsonl"
rrec wm13 "$ST" "$NO"
rcheck "a released cause line does not release the turn's own Traceback" "$T/wm13.jsonl" block
{ user "status?"; bashq x2; bres x2 '[command hook 29]: timed out; blocking because onFailure is "block"'; asst "$ST"; } > "$T/wm14.jsonl"
rrec wm14 "$ST" "$NO"
rcheck "a released cause line does not release a hook that timed out" "$T/wm14.jsonl" block
SS='The vendor page I quoted turned out to be stale - the part is discontinued.'
{ user "check the parts list"; asst "$SS"; } > "$T/wm7.jsonl"
rcheck "a self-surprise sentence, no record: the words hold" "$T/wm7.jsonl" block
rrec wm8 "$SS" "$NO"; cp "$T/wm7.jsonl" "$T/wm8.jsonl"
rcheck "a self-surprise sentence the record reads as no mishap passes" "$T/wm8.jsonl" allow
rrec wm9 "$SS" "$YES"; cp "$T/wm7.jsonl" "$T/wm9.jsonl"
rcheck "a self-surprise sentence the record reads as a mishap holds" "$T/wm9.jsonl" block
LONG2="$(printf 'Every listed part was rechecked against the order sheet and the counts stayed the same. %.0s' $(seq 1 80)) $SS"
{ user "check the parts list"; asst "$LONG2"; } > "$T/wm10.jsonl"
rrec wm10 "$LONG2" "$NO"
rcheck "a hit beyond the part the classifier read keeps the words" "$T/wm10.jsonl" block
CR='Cause: the page was stale.'
{ user "go"; asst "ok"; user "why did you quote the old page? that was wrong"; asst "$CR"; } > "$T/wm11.jsonl"
rrec wm11 "$CR" "$NO"
rcheck "a correction turn keeps its hold whatever the record says" "$T/wm11.jsonl" block

# scope "correction" (2026-12-22): an instance judges only turns that hold an operator correction
SC="$T/scope"; mkdir -p "$SC/.claude/rules"
{ user "status?"; asst "Cause: the page was stale."; } > "$T/sc1.jsonl"
{ user "go"; asst "ok"; user "why did you quote the old page? that was wrong"; asst "The page is replaced."; } > "$T/sc2.jsonl"
{ user "go"; asst "ok"; user "why did you quote the old page? that was wrong"; asst "Cause: the page was stale."; } > "$T/sc3.jsonl"
check "no scope: a cause line without a correction (control)" "$T/sc1.jsonl" block "$SC"
printf '{"scope": "correction"}\n' > "$SC/.claude/rules/root-cause-patterns.json"
check "scope correction: a cause line without a correction" "$T/sc1.jsonl" allow "$SC"
check "scope correction: a correction without a cause" "$T/sc2.jsonl" block "$SC"
check "scope correction: a correction whose cause names no own conduct" "$T/sc3.jsonl" block "$SC"

[ "$fail" = 0 ] && echo "root-cause-gate: all checks passed" || echo "root-cause-gate: FAILURES"
exit "$fail"
