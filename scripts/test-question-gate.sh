#!/usr/bin/env bash
# covers: question-gate close-stamp question-shape reply-language-gate
# Fixture test for helpers/question-gate.cjs — both directions, plus the CLI.
# The must-block case is the incident (2026-10-09): a proposal ended as a question, the
# operator's next prompt was about something else, and the question scrolled away.
# Must allow: a question the operator has not seen yet (the reply being ended), a settled
# question (answered/dropped/deferred), a question inside code or quotes, a plain "why?",
# a re-issue, a second stop in the same turn. German grips only as instance data.
# #269 (2026-10-11): a deferral is accepted only with words the operator wrote after the
# question in the recorded transcript (paraphrase refused, unreadable transcript refused);
# `adopt <id>` prints the operator's prompts after an orphaned question and marks it;
# `list` names that call for a question from an earlier day.
# Usage: bash scripts/test-question-gate.sh (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
G="$(cd "$(dirname "$0")" && pwd)/../helpers/question-gate.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$G" ] || { echo "  FAIL gate missing: $G"; exit 1; }

# OS-3: node opens these paths; a Git-Bash /tmp path would not resolve on Windows.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
tres() { printf '{"message":{"role":"user","content":[{"type":"tool_result","content":"x"}]}}\n'; }

check() { # $1 name, $2 transcript, $3 block|allow, $4 root, [$5 stop_hook_active]; $SID = session id
  local out
  out="$(printf '{"transcript_path":"%s","stop_hook_active":%s,"session_id":"%s"%s}' "$(native "$2")" "${5:-false}" "${SID:-}" "${XP:-}" \
    | CLAUDE_PROJECT_DIR="$(native "$4")" node "${GATE:-$G}" 2>&1)"
  if [ "$3" = block ]; then
    case "$out" in *'"decision":"block"'*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}
fresh() { rm -rf "$1"; mkdir -p "$1"; }
# The model that judges a re-raised question (repeatsKnown) is a stub: by default it calls every word hit the same matter,
# so the cases below that predate it keep their verdict; REPEATS sets its answer (wortmuster-05-frage-2026-12-11).
printf 'process.stdin.resume();process.stdin.on("end",()=>{process.stdout.write(process.env.REPEATS||JSON.stringify({repeats_known_question:[1,2,3,4,5]}))});\n' > "$T/repeats.cjs"
export QUESTION_GATE_BIN="$(native "$T/repeats.cjs")"
# a turn-end record of the reply classifier (reply-classifier.cjs): $1 root, $2 session, $3 asks_operator, $4 closing text
rcrec() { mkdir -p "$1/.claude-state"; printf '{"at":"2026-12-18T10:00:00.000Z","mode":"hook","session":"%s","model":{"asks_operator":%s},"text":%s}\n' "$2" "$3" "$(js "$4")" >> "$1/.claude-state/reply-classifier.jsonl"; }
cli() { CLAUDE_PROJECT_DIR="$(native "$1")" node "$G" "${@:2}"; }
Q="Shall I build the clock check as a PR?"

# --- the incident: question asked, operator moved on, question never settled
R="$T/r1"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; user "are your watches running?"; tres; asst "Yes, re-armed."; } > "$T/t1.jsonl"
check "question scrolled past the operator's next prompt" "$T/t1.jsonl" block "$R"

# a message typed while the agent works lands as a queued_command attachment, not a user record: it is an operator
# prompt too (measured 2026-10-29 on the macOS instance: in one long turn every operator word came this way)
queued() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$1")"; }
R="$T/r1q"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; queued "are your watches running?"; tres; asst "Yes, re-armed."; } > "$T/t1q.jsonl"
check "question scrolled past a message typed mid-turn" "$T/t1q.jsonl" block "$R"
R="$T/r1t"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":"tick","origin":{"kind":"task"}}}\n'; tres; asst "ok"; } > "$T/t1t.jsonl"
check "a queued command not typed by a human is no operator prompt" "$T/t1t.jsonl" allow "$R"

# another session's message and a timer's prompt are user records too, but not the operator's (measured 2026-12-22)
peer() { printf '{"type":"user","isMeta":true,"origin":{"kind":"peer","name":"helper"},"message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
tick() { printf '{"type":"user","isMeta":true,"promptSource":"system","queuePriority":"later","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
R="$T/r1p"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; peer "Another Claude session sent a message: the lint is green"; tres; asst "ok"; tick "go on with the list"; asst "ok"; } > "$T/t1p.jsonl"
check "a peer message and a timer prompt are no operator prompt" "$T/t1p.jsonl" allow "$R"
{ cat "$T/t1p.jsonl"; user "are your watches running?"; asst "Yes."; } > "$T/t1p2.jsonl"
check "the operator's own prompt after a peer message" "$T/t1p2.jsonl" block "$R"

# notifications between question and prompt do not hide it
R="$T/r2"; fresh "$R"
{ user "go"; asst "Done. $Q"; user "<task-notification>ci done</task-notification>"; asst "CI green."; user "next thing"; asst "ok"; } > "$T/t2.jsonl"
check "question, then notification replies, then a prompt" "$T/t2.jsonl" block "$R"

R="$T/r2b"; fresh "$R"
{ user "go"; asst "**3 items I can handle myself, shall I?**"; user "something else"; asst "ok"; } > "$T/t2b.jsonl"
check "question wrapped in bold markers" "$T/t2b.jsonl" block "$R"

# --- must allow
R="$T/r3"; fresh "$R"
{ user "go"; asst "Done. $Q"; } > "$T/t3.jsonl"
check "question in the reply being ended (not seen yet)" "$T/t3.jsonl" allow "$R"

for st in answered dropped deferred unanswered; do
  R="$T/r-$st"; fresh "$R"
  check "first run records the question ($st case)" "$T/t1.jsonl" block "$R" >/dev/null
  id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
  note=fixture; [ "$st" = deferred ] && note="are your watches running?"  # a deferral quotes the operator (#269)
  cli "$R" resolve "$id=$st:$note" >/dev/null
  check "question settled as $st" "$T/t1.jsonl" allow "$R"
done
R="$T/r-deferred"
case "$(cli "$R" list)" in *'[deferred]'*) ok "deferred question is listed for the session start";; *) bad "deferred not listed";; esac
R="$T/r-unanswered"
case "$(cli "$R" list)" in *'[unanswered]'*) ok "unanswered question is listed for the session start";; *) bad "unanswered not listed";; esac
# A listed question carries the text before it (measured 2026-10-12: a bare "Do you want it,
# and when?" stood at three session starts and no session could tell its topic).
case "$(cli "$R" list)" in *'about: Done.'*) ok "listed question names its context";; *) bad "no context line: $(cli "$R" list)";; esac
R="$T/r-noctx"; fresh "$R"
{ user "go"; asst "$Q"; user "something else"; asst "ok"; } > "$T/t-noctx.jsonl"
check "question without text before it" "$T/t-noctx.jsonl" block "$R" >/dev/null
case "$(cli "$R" list)" in *'about:'*) bad "empty context printed: $(cli "$R" list)";; *'[open]'*) ok "no text before it = no context line";; *) bad "question not recorded";; esac
# Deferred means the OPERATOR postponed it (operator decision 2026-10-10): the note must carry
# their words. Measured the same day: overlooked questions were filed as deferred.
R="$T/r-defer-bare"; fresh "$R"
check "first run records the question (bare deferred case)" "$T/t1.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
out="$(cli "$R" resolve "$id=deferred")"; rc=$?
case "$rc:$out" in [1-9]*:*"needs the operator's own words"*) ok "deferred without the operator's words is refused";;
  *) bad "bare deferred accepted (rc=$rc): $out";; esac
case "$(cli "$R" list)" in *'[open]'*) ok "refused deferral leaves the question open";; *) bad "refused deferral changed the state";; esac
# #269 gap 4: the words must stand in an operator prompt AFTER the question — a paraphrase is refused.
out="$(cli "$R" resolve "$id=deferred:later, not now")"; rc=$?
case "$rc:$out" in [1-9]*:*"not what the operator wrote"*) ok "deferred with words the operator never wrote is refused";;
  *) bad "paraphrased deferral accepted (rc=$rc): $out";; esac
R="$T/r-defer-quoted"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; user "later, not now please — first the show"; asst "Noted."; } > "$T/t-defer.jsonl"
check "first run records the question (quoted deferred case)" "$T/t-defer.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
cli "$R" resolve "$id=deferred:later, not now" >/dev/null && ok "deferred with the operator's words is accepted" \
  || bad "deferred with the operator's own words refused"
# Typed while the agent works, the words are a queued_command attachment and no user record (2026-12-22: a deferral typed
# mid-turn was refused with "0 prompt(s) read"). A peer message rides the same attachment and defers nothing.
queued_case() {   # <name> <origin kind> <ok|refused>
  local R="$T/r-queued-$1" id rc; fresh "$R"
  { user "check the PRs"; asst "Done. $Q"
    printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":"later, not now please","origin":{"kind":"%s"}}}\n' "$2"
    asst "Noted."; user "and the lights?"; asst "ok"; } > "$T/t-queued-$1.jsonl"
  check "first run records the question (queued $1)" "$T/t-queued-$1.jsonl" block "$R"
  id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
  cli "$R" resolve "$id=deferred:later, not now" >/dev/null; rc=$?
  case "$3:$rc" in ok:0|refused:[1-9]*) ok "queued words, $1: $3";; *) bad "queued words, $1: rc=$rc, expected $3";; esac
}
queued_case operator human ok
queued_case peer peer refused
# Words that only stand in PASTED text are not the operator's (turn-kind.cjs operatorWords, 2026-10-28):
# a pasted mail that says "later, not now" defers nothing. defer_case <name> <prompt after the question> <ok|refused>
defer_case() {
  local R="$T/r-defer-$1"; fresh "$R"
  { user "check the PRs"; asst "Done. $Q"; user "$2"; asst "Noted."; } > "$T/t-defer-$1.jsonl"
  check "first run records the question ($1)" "$T/t-defer-$1.jsonl" block "$R" >/dev/null
  local id; id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
  local out; out="$(cli "$R" resolve "$id=deferred:later, not now")"; local rc=$?
  if [ "$3" = ok ]; then
    [ "$rc" = 0 ] && ok "deferral $1: accepted" || bad "deferral $1 refused (rc=$rc): $out"
  else
    case "$rc:$out" in [1-9]*:*"not what the operator wrote"*) ok "deferral $1: refused";; *) bad "deferral $1 accepted (rc=$rc): $out";; esac
  fi
}
MAILP=$'<pasted_content id="81eb">\nFrom the venue: later, not now - we are still waiting for the permit.\n</pasted_content id="81eb">'
OTHERP=$'<pasted_content id="b2e1">\nsecond mail: thanks\n</pasted_content id="b2e1">'
defer_case paste-inside "$MAILP"$'\nanswer the venue' refused
defer_case paste-outside "$MAILP"$'\nlater, not now - first the venue' ok
defer_case paste-two-between "$MAILP"$'\nlater, not now\n'"$OTHERP" ok
defer_case paste-two-inside "$OTHERP"$'\nanswer both mails\n'"$MAILP" refused
# a record whose transcript is gone cannot prove a deferral
R="$T/r-defer-gone"; fresh "$R"; cp "$T/t-defer.jsonl" "$T/t-gone.jsonl"
check "first run records the question (gone transcript case)" "$T/t-gone.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
rm -f "$T/t-gone.jsonl"
out="$(cli "$R" resolve "$id=deferred:later, not now")"; rc=$?
case "$rc:$out" in [1-9]*:*"cannot be checked"*) ok "deferral without a readable transcript is refused";;
  *) bad "unverifiable deferral accepted (rc=$rc): $out";; esac
# #269 gaps 2+3: an orphan is adopted WITH what the operator said after it
R="$T/r-adopt"; fresh "$R"
{ user "check the PRs"; asst "Done. $Q"; user "way 1, build it"; asst "Building."; user "and the show?"; asst "ok"; } > "$T/t-adopt.jsonl"
check "first run records the question (adopt case)" "$T/t-adopt.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
out="$(cli "$R" adopt "$id")"
case "$out" in *'> way 1, build it'*'> and the show?'*'settle: node core/helpers/question-gate.cjs resolve'*) ok "adopt prints the operator's prompts after the question";;
  *) bad "adopt output: $out";; esac
grep -q '"adopted"' "$R/.claude-state/open-questions.json" && ok "adopt marks the record" || bad "adopt left no mark"
# a question asked on an earlier day is listed as an orphan with the adopt call
node -e '
const fs=require("fs");const p=process.argv[1];const s=JSON.parse(fs.readFileSync(p,"utf8"));
for (const k in s) s[k].asked="2020-01-01T00:00:00.000Z";fs.writeFileSync(p,JSON.stringify(s));' "$R/.claude-state/open-questions.json"
case "$(cli "$R" list)" in *"orphan — settle from evidence: node core/helpers/question-gate.cjs adopt $id"*) ok "an old open question is listed as an orphan with its adopt call";;
  *) bad "orphan hint missing: $(cli "$R" list)";; esac
R="$T/r-answered"
[ -z "$(cli "$R" list)" ] && ok "answered question is not listed" || bad "answered still listed"
case "$(cli "$R" resolve deadbeef=answered)" in *unknown*) ok "unknown id is refused";; *) bad "unknown id accepted";; esac

R="$T/r4"; fresh "$R"
{ user "go"; asst 'Run `should I do it?` in the shell. He asked "shall I go?" there.'; user "next"; asst "ok"; } > "$T/t4.jsonl"
check "question only inside code and quotes" "$T/t4.jsonl" allow "$R"
{ user "go"; asst "Why did it fail? The lock was stale."; user "next"; asst "ok"; } > "$T/t5.jsonl"
check "a plain why-question is not a proposal" "$T/t5.jsonl" allow "$R"
# One question shape with stoppen-gate.cjs (helpers/question-shape.cjs): the Windows content review 2026-11-26
# measured "Could you live with the old head?" held at the turn end but never recorded here.
R="$T/r5s"; fresh "$R"
{ user "go"; asst "Both heads are green. Could you live with the old head?"; user "next"; asst "ok"; } > "$T/t5s.jsonl"
check "question by shape (auxiliary + you) is recorded" "$T/t5s.jsonl" block "$R"
R="$T/r5w"; fresh "$R"
{ user "go"; asst "Two logs exist. Why do you see two logs? Because the rotation ran twice."; user "next"; asst "ok"; } > "$T/t5w.jsonl"
check "debt, named: a self-answered why-do-you question is recorded too, as at the turn end" "$T/t5w.jsonl" block "$R"

R="$T/r6"; fresh "$R"
check "re-issue (stop_hook_active)" "$T/t1.jsonl" allow "$R" true
{ cat "$T/t1.jsonl"; user "Stop hook feedback: QUESTION-GATE: ..."; asst "settling it"; } > "$T/t6.jsonl"
check "second stop in the same turn" "$T/t6.jsonl" allow "$R"
# Own echo by LABEL (operator 2026-10-10: no codes in the stop lines): behind the dispatcher the
# gate gets stop_check.label and its line carries no token; another check's line is not its own.
XP=',"stop_check":{"label":"QUESTION","marker":"QUESTION-GATE"}'
R="$T/r6l"; fresh "$R"
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
QUESTION — 1 question(s) still open"; asst "settling it"; } > "$T/t6l.jsonl"
check "second stop in the same turn, echo by label" "$T/t6l.jsonl" allow "$R"
R="$T/r6f"; fresh "$R"
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
CLASS — gate.cjs changed"; asst "ok"; } > "$T/t6f.jsonl"
check "another check's line is not its own echo" "$T/t6f.jsonl" block "$R"
XP=''

# --- German only as instance data
R="$T/r7"; fresh "$R"
{ user "los"; asst "Fertig. Soll ich den Uhr-Check als PR bauen?"; user "laufen die watches?"; asst "ja"; } > "$T/t7.jsonl"
check "German question without instance data" "$T/t7.jsonl" allow "$R"
fresh "$R"; mkdir -p "$R/.claude/rules"; printf '{"question_patterns":["\\\\bsoll ich\\\\b"]}\n' > "$R/.claude/rules/open-questions.json"
check "German question with instance data" "$T/t7.jsonl" block "$R"

# --- the close turn (coherence scan 2026-10-15, P1-2): an open question is carried to the next
# session as an open end of the close's session-log entry, not asked again while the operator
# leaves. A close stamp of this session and turn passes a question listed by id or sentence;
# a stamp without the listing, another session's stamp, or no stamp still block.
tool() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":%s}}]}}\n' "$(js "$1")"; }
CLOSE_LINE="- 2026-10-15 10:00:00 | main | close"
stamp() { # $1 root, $2 stamp session id, $3 open-end line of this close's entry (may be empty)
  mkdir -p "$1/.claude-state" "$1/docs/maintenance"
  printf '%s\n%s\n' "$2" "$CLOSE_LINE" > "$1/.claude-state/session-close.stamp"
  { echo "$CLOSE_LINE"; echo "  topic: fixture close"; [ -n "$3" ] && printf '%s\n' "$3"; } > "$1/docs/maintenance/session-log.md"
}
{ user "check the PRs"; asst "Done. $Q"; user "close the session"
  tool "bash core/helpers/session-closing.sh --pre-commit --session S1"; tres; asst "Persisted - you can shut down."; } > "$T/qc1.jsonl"
SID=S1
R="$T/rc"; fresh "$R"
check "close turn, no stamp: the open question still blocks" "$T/qc1.jsonl" block "$R"
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
stamp "$R" S1 "  open end: question $id (clock check as a PR) - ask at the next start"
check "close stamp + question listed by id" "$T/qc1.jsonl" allow "$R"
case "$(cli "$R" list)" in *'[open]'*) ok "a listed question stays open for the next session start";; *) bad "listed question was closed";; esac
stamp "$R" S1 "  open end: operator question \"$Q\""
check "close stamp + question listed by its sentence" "$T/qc1.jsonl" allow "$R"
stamp "$R" S1 ""
check "close stamp without the listing" "$T/qc1.jsonl" block "$R"
stamp "$R" OTHER "  open end: question $id"
check "close stamp of another session" "$T/qc1.jsonl" block "$R"
{ user "check the PRs"; asst "Done. $Q"; user "close the session"; asst "Persisted - you can shut down."; } > "$T/qc2.jsonl"
stamp "$R" S1 "  open end: question $id"
check "close stamp, but this turn never ran the close" "$T/qc2.jsonl" block "$R"
SID=""

# --- a recorded question is measured before it is asked again (2026-10-26): the question tool
# call that raises a deferred, unanswered or orphaned record is refused until the record carries
# a fresh `recheck` stamp or is settled. The incident: a question postponed ten days earlier was
# re-asked word for word from the record while the device already carried the answer.
ask() { # $1 name, $2 question text, $3 deny|allow, $4 root; $SID = session id
  local out
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"%s","tool_input":{"questions":[{"question":%s,"header":"h","options":[{"label":"yes","description":"go"},{"label":"no","description":"later"}]}]}}' "${SID:-}" "$(js "$2")" \
    | CLAUDE_PROJECT_DIR="$(native "$4")" node "${GATE:-$G}" 2>&1)"
  if [ "$3" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*) ok "$1 is refused";; *) bad "$1 was not refused: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 passes" || bad "$1 refused wrongly: '$out'"
  fi
}
R="$T/r-reask"; fresh "$R"
{ user "check the PRs"; asst "Checked the clock drift ledger entry and the launchd schedule. $Q"; user "later, not now please — first the show"; asst "Noted."; } > "$T/t-reask.jsonl"
check "first run records the question (re-ask case)" "$T/t-reask.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
cli "$R" resolve "$id=deferred:later, not now" >/dev/null
case "$(cli "$R" list)" in *"measure its topic: node core/helpers/question-gate.cjs recheck $id="*) ok "a deferred record is listed with its recheck call";;
  *) bad "no recheck call for the deferred record: $(cli "$R" list)";; esac
ask "the deferred question, same sentence" "Clock check (deferred since Monday): $Q" deny "$R"
# the match thresholds come from a replay over the history (header of raisesAgain): most of the
# record's content words, sentence and context together, and only when there are enough of them
ask "the deferred question, paraphrased from the record and its context" "Shall we build the clock drift check now — the ledger entry and the launchd schedule say it is due?" deny "$R"
ask "a question sharing only the recurring words" "Shall I build the PR list check first?" allow "$R"
ask "an unrelated question" "Shall I order the spare cable for the stage switch?" allow "$R"
R="$T/r-reask-bare"; fresh "$R"
{ user "go"; asst "Shall I?"; user "something else"; asst "ok"; } > "$T/t-bare.jsonl"
mkdir -p "$R/.claude/rules"; printf '{"question_patterns":["^shall i\\\\?$"]}\n' > "$R/.claude/rules/open-questions.json"
check "first run records the bare question" "$T/t-bare.jsonl" block "$R" >/dev/null
bid="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
[ -n "$bid" ] && cli "$R" resolve "$bid=unanswered:fixture" >/dev/null
ask "a recorded bare 'shall I?' is inside every question and matches none" "Shall I order the spare cable for the stage switch?" allow "$R"
R="$T/r-reask"
out="$(cli "$R" recheck "$id=")"; rc=$?
case "$rc:$out" in [1-9]*:*"needs the measurement in words"*) ok "a bare recheck stamp is refused";; *) bad "bare recheck accepted (rc=$rc): $out";; esac
ask "still refused after the refused stamp" "Clock check: $Q" deny "$R"
cli "$R" recheck "$id=ledger clock-check still open, no PR on GitHub, measured now" >/dev/null && ok "recheck with the measurement is accepted" || bad "recheck refused"
ask "the same question after a fresh recheck" "Clock check: $Q" allow "$R"
node -e '
const fs=require("fs");const p=process.argv[1];const s=JSON.parse(fs.readFileSync(p,"utf8"));
for (const k in s) s[k].rechecked="2020-01-01T00:00:00.000Z";fs.writeFileSync(p,JSON.stringify(s));' "$R/.claude-state/open-questions.json"
ask "the same question with a stale recheck" "Clock check: $Q" deny "$R"
cli "$R" resolve "$id=answered:the PR exists since Tuesday" >/dev/null
ask "the same question once the record is settled" "Clock check: $Q" allow "$R"
# an unanswered record and an orphan (open, earlier day) are measured before a re-ask as well;
# an open question of this session and day passes — the operator has not seen it yet
R="$T/r-reask2"; fresh "$R"
check "first run records the question (unanswered re-ask case)" "$T/t1.jsonl" block "$R" >/dev/null
id="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
SID=S9 ask "an open question of this session and day" "$Q" allow "$R"
cli "$R" resolve "$id=unanswered:fixture" >/dev/null
ask "an unanswered question asked again without a measurement" "$Q" deny "$R"
R="$T/r-reask3"; fresh "$R"
check "first run records the question (orphan re-ask case)" "$T/t1.jsonl" block "$R" >/dev/null
node -e '
const fs=require("fs");const p=process.argv[1];const s=JSON.parse(fs.readFileSync(p,"utf8"));
for (const k in s) s[k].asked="2020-01-01T00:00:00.000Z";fs.writeFileSync(p,JSON.stringify(s));' "$R/.claude-state/open-questions.json"
ask "an orphan (open, earlier day) asked again without adopting it" "$Q" deny "$R"
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo hi"}}' | CLAUDE_PROJECT_DIR="$(native "$R")" node "$G" 2>&1)"
[ -z "$out" ] && ok "a Bash call passes the question hook" || bad "Bash call judged: $out"

# --- the mode question is asked alone (2026-10-26): bundled with decisions, the steps those
# decisions need opened their dialogs in the run that was autonomous again
ask2() { # $1 name, $2 first question, $3 second question, $4 deny|allow, $5 root
  local out
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":%s,"header":"a","options":[{"label":"yes","description":"y"},{"label":"no","description":"n"}]},{"question":%s,"header":"b","options":[{"label":"yes","description":"y"},{"label":"no","description":"n"}]}]}}' "$(js "$2")" "$(js "$3")" \
    | CLAUDE_PROJECT_DIR="$(native "$5")" node "${GATE:-$G}" 2>&1)"
  if [ "$4" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*'mode question'*) ok "$1 is refused";; *) bad "$1 was not refused: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 passes" || bad "$1 refused wrongly: '$out'"
  fi
}
R="$T/r-mode"; fresh "$R"
ask2 "a decision bundled with 'continue autonomously?'" "Change the rule file now?" "Continue autonomously?" deny "$R"
ask2 "two decisions without a mode question" "Change the rule file now?" "Merge PR 5 now?" allow "$R"
# 2026-12-03 (macOS instance): a mode question in free wording ("Keep going on the list?") with the mode-confirm header,
# bundled with decisions, passed - no on-word sentence matched. The header alone makes it the mode question.
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Change the rule file now?","header":"a","options":[{"label":"yes","description":"y"},{"label":"no","description":"n"}]},{"question":"Keep going on the list?","header":"mode-confirm","options":[{"label":"yes","description":"y"},{"label":"stay interactive","description":"n"}]}]}}' \
  | CLAUDE_PROJECT_DIR="$(native "$R")" node "${GATE:-$G}" 2>&1)"
case "$out" in *'"permissionDecision":"deny"'*'mode question'*) ok "a mode-confirm header bundled with a decision is refused, in any wording";; *) bad "a mode-confirm header bundled with a decision passed: '$out'";; esac
ask2 "a question ABOUT autonomy that is not the last one" "How autonomous should the loop be at the desk?" "Merge PR 5 now?" allow "$R"
ask "'continue autonomously?' asked alone" "Continue autonomously?" allow "$R"
ask2 "a last decision that only mentions the autonomous gate in its context (2026-10-31)" "Merge PR 5 now?" "The autonomous gate held the edit back; the patch is in a file. Shall I apply it now?" allow "$R"
# --- the same across calls (2026-10-31): two question calls in ONE message, read by message id
qcall() { # $1 message id, $2 tool_use id, $3 question
  printf '{"type":"assistant","message":{"id":"%s","role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"h","options":[]}]}}]}}\n' "$1" "$2" "$(js "$3")"; }
askp() { # $1 name, $2 transcript, $3 tool_use id of this call, $4 its question, $5 deny|allow, $6 root
  local out
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","transcript_path":%s,"tool_use_id":"%s","tool_input":{"questions":[{"question":%s,"header":"a","options":[{"label":"yes","description":"y"},{"label":"no","description":"n"}]}]}}' "$(js "$(native "$2")")" "$3" "$(js "$4")" \
    | CLAUDE_PROJECT_DIR="$(native "$6")" node "${GATE:-$G}" 2>&1)"
  if [ "$5" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*'mode question'*) ok "$1 is refused";; *) bad "$1 was not refused: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 passes" || bad "$1 refused wrongly: '$out'"
  fi
}
f="$T/par.jsonl"; { qcall m1 t1 "Put the five write tools on ask?"; qcall m1 t2 "Continue autonomously?"; } > "$f"
askp "the mode question in a parallel call next to a decision (the 2026-10-31 incident)" "$f" t2 "Continue autonomously?" deny "$R"
askp "the decision call next to a parallel mode question" "$f" t1 "Put the five write tools on ask?" deny "$R"
f="$T/seq.jsonl"; { qcall m1 t1 "Put the five write tools on ask?"; tres; qcall m2 t2 "Continue autonomously?"; } > "$f"
askp "the mode question as its own later call (control)" "$f" t2 "Continue autonomously?" allow "$R"
# 2026-11-18: alone, but right after the ANSWERS of the decision call with no step between - held once, then passes
ares() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":"answered"}]}}\n' "$1"; }
bcall() { printf '{"type":"assistant","message":{"id":"%s","role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Edit","input":{}}]}}\n' "$1" "$2"; }
f="$T/ans.jsonl"; { qcall m1 t1 "Apply the settings patch?"; ares t1; qcall m2 t2 "Continue autonomously?"; } > "$f"
askp "the mode question right after the answers, no step between (the 2026-11-18 incident)" "$f" t2 "Continue autonomously?" deny "$R"
askp "the same mode question again (no step was needed)" "$f" t2 "Continue autonomously?" allow "$R"
f="$T/ans2.jsonl"; { qcall m1 t1 "Apply the settings patch?"; ares t1; bcall m2 e1; ares e1; qcall m3 t3 "Continue autonomously?"; } > "$f"
askp "the mode question after the answers and a step" "$f" t3 "Continue autonomously?" allow "$R"
# Windows review 2026-11-18, the measured sequence in a fresh root: held, then asked again after a step (passes by the
# early return, the state stays `held`), then a NEW round of answers with no step - must be held again, was passed
R2="$T/r-mode2"; fresh "$R2"
f="$T/r1.jsonl"; { qcall m1 t1 "Apply the settings patch?"; ares t1; qcall m2 t2 "Continue autonomously?"; } > "$f"
askp "round 1: right after the answers" "$f" t2 "Continue autonomously?" deny "$R2"
f="$T/r2.jsonl"; { qcall m1 t1 "Apply the settings patch?"; ares t1; bcall m2 e1; ares e1; qcall m3 t3 "Continue autonomously?"; } > "$f"
askp "round 1: after the step" "$f" t3 "Continue autonomously?" allow "$R2"
f="$T/r3.jsonl"; { qcall m1 t1 "Apply the settings patch?"; ares t1; bcall m2 e1; ares e1; qcall m3 t3 "Continue autonomously?"; ares t3; qcall m4 t4 "Merge PR 5?"; ares t4; qcall m5 t5 "Continue autonomously?"; } > "$f"
askp "round 2: right after new answers is held again" "$f" t5 "Continue autonomously?" deny "$R2"
f="$T/par2.jsonl"; { qcall m1 t1 "Put the five write tools on ask?"; qcall m1 t2 "Merge PR 5 now?"; } > "$f"
askp "two parallel decisions without a mode question" "$f" t2 "Merge PR 5 now?" allow "$R"
askp "a call not yet in the transcript fails open" "$f" t9 "Continue autonomously?" allow "$R"
mkdir -p "$R/.claude/rules"; printf '{"on_patterns":["\\\\bcarry on alone\\\\b"]}\n' > "$R/.claude/rules/autonomous-patterns.json"
ask2 "the instance's mode words count too" "Switch the rule now?" "Carry on alone?" deny "$R"

# --- negative control
printf 'process.stdin.resume();process.stdin.on("end",()=>process.exit(0));\n' > "$T/stub.cjs"
before=$fail; fail=0
for c in t1 t2; do R="$T/stub-$c"; fresh "$R"; GATE="$T/stub.cjs" check "stub on $c" "$T/$c.jsonl" block "$R" >/dev/null; done
R="$T/r-reask3"; GATE="$T/stub.cjs" ask "stub on the orphan re-ask" "$Q" deny "$R" >/dev/null
caught=$fail; fail=$before
[ "$caught" = 1 ] && ok "always-allow stub fails the must-block cases" || bad "negative control: stub passed"

# 2026-10-31: a question that names a ledger entry runs its check first; green = done, not a question.
# The incident: points from an older report went to the operator while their checks were already green.
if command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
  R="$T/r-ledger"; fresh "$R"; mkdir -p "$R/.claude/rules" "$R/docs"
  printf '{"ledgers": ["docs/list.md"]}\n' > "$R/.claude/rules/ledgers.json"
  printf '%s\n' '# list' '' '- [ ] **The thing is built**' '  id: built-thing-here' '  check: test -f built.txt' '' \
    '- [ ] **The other thing is still to do**' '  id: still-open-thing' '  check: test -f missing.txt' '' \
    '- [x] **KS-9 (P1) A finding closed long ago**' '  check: none - built' '' \
    '- [ ] **KS-8 (P1) A finding still open**' '  check: none - waits' '' \
    '- [x] **KS-7 (P1) Ticked, but its check fails**' '  check: test -f missing.txt' > "$R/docs/list.md"
  : > "$R/built.txt"
  ask "a question about a ledger item whose check passes" "Shall I build built-thing-here now?" deny "$R"
  ask "a question about a ledger item whose check fails" "Shall I build still-open-thing now?" allow "$R"
  ask "a slug that is no ledger id" "Shall I rename some-other-slug-here?" allow "$R"
  # 2026-11-18: a title code of a TICKED entry (check none) is done too; an open one is a question
  ask "a question naming the code of a ticked entry" "Shall I build the four functions (KS-9, KS-8)?" deny "$R"
  ask "a question naming only an open code" "Shall I build KS-8 now?" allow "$R"
  ask "a ticked entry whose check fails is open again (Windows review)" "Shall I reopen KS-7?" allow "$R"
  rm -f "$R/built.txt"
  ask "the same item once its check fails (control)" "Shall I build built-thing-here now?" allow "$R"
else
  echo "  SKIP ledger-check cases: no python interpreter"
fi


# 2026-12-03 (outside review of the autonomous refusal): a question reached the ledger only by the regex of a reply
# sentence, and only from the LAST text block of a turn. `add` records it directly; every text block of a turn counts.
R="$T/add"; fresh "$R"
out="$(cli "$R" add "Release now?" --about "PR 748, recommend yes")"
case "$out" in *' open: Release now?'*) ok "add records a question the sentence patterns miss";; *) bad "add did not record: $out";; esac
case "$(cli "$R" list)" in *'Release now?'*) ok "the added question is listed";; *) bad "added question not listed";; esac
out2="$(cli "$R" add "Release now?")"
[ "$(printf '%s' "$out" | cut -c1-8)" = "$(printf '%s' "$out2" | cut -c1-8)" ] && ok "adding the same question twice keeps one record" || bad "a second add made a new id"
cli "$R" add >/dev/null 2>&1; [ $? = 2 ] && ok "add without a question is refused" || bad "add without a question passed"
R="$T/midturn"; fresh "$R"; TP="$R/t.jsonl"
{ user "work through the list"
  printf '{"message":{"role":"assistant","content":[{"type":"text","text":"Shall I merge the PR now?"},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}\n'
  tres
  asst "Weiter mit dem naechsten Punkt."; } > "$TP"
check "a question written between tool calls" "$TP" allow "$R" >/dev/null
case "$(cli "$R" list)" in *'Shall I merge the PR now?'*) ok "a question in an earlier text block of the turn is recorded";; *) bad "a mid-turn question was not recorded";; esac

# Second review 2026-12-03: an `add` record must hold a later turn of its session and be deferrable by the operator's words.
R="$T/addheld"; fresh "$R"; mkdir -p "$T/cfgq/projects/p"; SIDQ="aaaaaaaa-1111-2222-3333-444444444444"; TQ="$T/cfgq/projects/p/$SIDQ.jsonl"
user "work through the list" > "$TQ"
CLAUDE_CONFIG_DIR="$(native "$T/cfgq")" CLAUDE_CODE_SESSION_ID="$SIDQ" cli "$R" add "Release now?" --about "tag 2.1.8" >/dev/null
sleep 1
{ printf '{"timestamp":"%s","message":{"role":"user","content":"later, not now"}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"; asst "ok"; } >> "$TQ"
SID="$SIDQ" check "an added question of this session holds after the operator's next prompt" "$TQ" block "$R"
idq="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) Release now?.*/\1/p')"
case "$(cli "$R" resolve "$idq=deferred:later, not now")" in *'-> deferred'*) ok "an added question can be deferred with the operator's words";; *) bad "an added question could not be deferred";; esac
# An autonomous run may not ask: a ledger question quoted word for word in its closing message holds no turn end and stays
# open (2026-12-27). Unquoted, half quoted, or outside an autonomous run it holds as before.
autoq() { # $1 name, $2 the operator's newest prompt, $3 closing message, $4 want, $6 the question
  local ask="${6:-Release 2.1.8 as a beta?}" r="$T/autoq-$1" id="bbbbbbbb-1111-2222-3333-44444444444$1" t; fresh "$r"; t="$T/cfgq/projects/p/$id.jsonl"
  user "work autonomously" > "$t"
  CLAUDE_CONFIG_DIR="$(native "$T/cfgq")" CLAUDE_CODE_SESSION_ID="$id" cli "$r" add "$ask" >/dev/null
  sleep 1
  { printf '{"timestamp":"%s","message":{"role":"user","content":%s}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" "$(js "$2")"; asst "$3"; } >> "$t"
  SID="$id" check "autonomous run, $5" "$t" "$4" "$r"
  case "$(cli "$r" list)" in *"${ask:0:200}"*) ok "the question stays open ($5)";; *) bad "the question left the ledger ($5)";; esac
}
autoq 1 "go on with the docs" "Docs done. For you: Release 2.1.8 as a beta?" allow "question quoted in the closing message"
autoq 2 "go on with the docs" "Docs done." block "question not named"
autoq 3 "go on with the docs" "Docs done. One question about the release is open." block "question only mentioned"
autoq 4 "stop autonomous mode" "Docs done. For you: Release 2.1.8 as a beta?" block "run ended by the operator"
autoq 5 "go on with the docs" "Docs done. Ich arbeite weiter am Test. Token?" block "a short question inside other words" "Weiter?"
autoq 7 "go on with the docs" "Docs done. Ich arbeite weiter am Test." block "a short question without its mark is no quote" "Weiter"
autoq 6 "go on with the docs" "$(printf 'Docs done.\n> Release **2.1.8** as\n> a `beta`?')" allow "question with bold, code and quote marks"
longq="Shall the release wait until the other side has read $(printf 'every single change of the train %s, ' 1 2 3 4 5 6)and said so?"
autoq 8 "go on with the docs" "Docs done. $longq" allow "a question longer than the record keeps" "$longq"
# --- the classifier readings (wortmuster-05-frage-2026-12-11, replay 2026-12-18 in the gate's comments)
# Stop: a question the words miss ("Is the year right?" - no pattern) is a question when the reply classifier read the
# closing message as asking the operator; its "no question" never removes a word hit (the replay's one disagreement was
# the model's miss); a record of another session, or none, leaves the words alone.
C1="Title taken from the speaker text. The year 2026 I derived from the board name. Is the year right?"
{ user "write the page"; asst "$C1"; user "now the images"; asst "ok"; } > "$T/tc1.jsonl"
R="$T/r-cls1"; fresh "$R"; rcrec "$R" sess-c true "$C1"
SID=sess-c check "a question the words miss, read as one by the reply classifier" "$T/tc1.jsonl" block "$R"
R="$T/r-cls2"; fresh "$R"; rcrec "$R" sess-c false "$C1"
SID=sess-c check "the same reply read as no question" "$T/tc1.jsonl" allow "$R"
R="$T/r-cls3"; fresh "$R"; rcrec "$R" other-session true "$C1"
SID=sess-c check "a record of another session decides nothing" "$T/tc1.jsonl" allow "$R"
R="$T/r-cls4"; fresh "$R"; rcrec "$R" sess-c false "Done. $Q"
SID=sess-c check "a word hit stays a question although the record says none" "$T/t1.jsonl" block "$R"
R="$T/r-cls6"; fresh "$R"; rcrec "$R" sess-c true "$C1"
LT="$(node -e 'process.stdout.write("Text between two tool calls of the same turn. ".repeat(10))')"
{ user "write the page"; asst "$LT"; tres; asst "$C1"; user "next thing"; asst "ok"; } > "$T/tc6.jsonl"
SID=sess-c check "the same question after a long text between tool calls of its turn" "$T/tc6.jsonl" block "$R"
# a closing message stored as ONE record with two text blocks: the classifier read both, joined
R="$T/r-cls7"; fresh "$R"; rcrec "$R" sess-c true "$C1
Both pages are saved."
{ user "write the page"
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s},{"type":"text","text":"Both pages are saved."}]}}\n' "$(js "$C1")"
  user "now the images"; asst "ok"; } > "$T/tc7.jsonl"
SID=sess-c check "a closing message of two text blocks in one record is read whole" "$T/tc7.jsonl" block "$R"
R="$T/r-cls5"; fresh "$R"
SID=sess-c check "no record at all: the words alone (no hit here)" "$T/tc1.jsonl" allow "$R"
SID=""
# PreToolUse: a record hit by shared words alone goes to the model; its "not the same" releases it, no verdict keeps the
# hold, and the record's own sentence inside the new question holds without asking it.
R="$T/r-rep"; fresh "$R"
{ user "check the PRs"; asst "Checked the clock drift ledger entry and the launchd schedule. $Q"; user "later, not now please — first the show"; asst "Noted."; } > "$T/t-rep.jsonl"
check "first run records the question (judge case)" "$T/t-rep.jsonl" block "$R" >/dev/null
rid="$(cli "$R" list | sed -n 's/^- \[open\] [0-9-]* \([0-9a-f]\{8\}\) .*/\1/p')"
cli "$R" resolve "$rid=deferred:later, not now" >/dev/null
P2="Shall we build the clock drift check now — the ledger entry and the launchd schedule say it is due?"
REPEATS='{"repeats_known_question":[]}' ask "shared words, the model reads another matter" "$P2" allow "$R"
REPEATS='{"repeats_known_question":[1]}' ask "shared words, the model reads the same matter" "$P2" deny "$R"
REPEATS='not json' ask "shared words, no verdict from the model" "$P2" deny "$R"
REPEATS='{"repeats_known_question":[9]}' ask "shared words, an index naming no earlier question is no verdict" "$P2" deny "$R"
QUESTION_GATE_BIN="$T/no-such-binary" ask "shared words, no model binary" "$P2" deny "$R"
# What the judge is shown (second review of #1121): the text the words matched, so a re-ask late in a long call or in an
# option's description is in it. This stub says "same" only when the NEW part names the matter.
printf 'let s="";process.stdin.on("data",(d)=>s+=d);process.stdin.on("end",()=>{const n=s.slice(s.indexOf("NEW: "),s.indexOf("EARLIER 1 "));process.stdout.write(JSON.stringify({repeats_known_question:/clock drift/.test(n)?[1]:[]}))});\n' > "$T/reads.cjs"
askraw() { # $1 name, $2 questions as JSON, $3 deny|allow
  local out
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"","tool_input":{"questions":%s}}' "$2" \
    | CLAUDE_PROJECT_DIR="$(native "$R")" QUESTION_GATE_BIN="$(native "$T/reads.cjs")" node "$G" 2>&1)"
  case "$3 $out" in "deny "*'"permissionDecision":"deny"'*|"allow ") ok "$1";; *) bad "$1: '${out:0:200}'";; esac
}
LONG="$(node -e 'process.stdout.write("Which colour suits the poster wall in the hall? ".repeat(12))')"
askraw "a re-ask as the fourth question of a long call is judged on its own text" \
  "[{\"question\":\"$LONG\"},{\"question\":\"$LONG 2\"},{\"question\":\"$LONG 3\"},{\"question\":$(js "$P2")}]" deny
askraw "a re-ask that stands only in the option descriptions is shown to the judge" \
  "[{\"question\":\"What next?\",\"options\":[{\"label\":\"A\",\"description\":$(js "$P2")},{\"label\":\"B\",\"description\":\"nothing\"}]}]" deny
askraw "a text too long for the judge is no verdict" \
  "[{\"question\":$(js "$P2 $(node -e 'process.stdout.write("x ".repeat(6500))')")}]" deny
REPEATS='{"repeats_known_question":[]}' ask "a text too long for the judge keeps the hold, whatever the model would say" \
  "$P2 $(node -e 'process.stdout.write("x ".repeat(6500))')" deny "$R"
QUESTION_GATE_JUDGE_MS=abc REPEATS='{"repeats_known_question":[1]}' ask "a mistyped judge time is the default, not a crash" "$P2" deny "$R"
P3="Shall we build the drift check for the clock now — the ledger entry and the launchd schedule say it is due?"
askraw "two questions that hit one record: the judge sees both texts" "[{\"question\":$(js "$P3")},{\"question\":$(js "$P2")}]" deny
askraw "the record's own sentence in a second question holds, whatever the model says" \
  "[{\"question\":$(js "$P3")},{\"question\":$(js "Deferred since Monday: $Q")}]" deny
# a judge that ignores the stop signal ends with the call all the same, inside the row's 10 s
printf 'process.on("SIGTERM",()=>{});setTimeout(()=>{},30000);\n' > "$T/deaf.cjs"
t0=$(date +%s); QUESTION_GATE_JUDGE_MS=1000 QUESTION_GATE_BIN="$(native "$T/deaf.cjs")" ask "shared words, a judge that hangs and ignores the stop signal" "$P2" deny "$R"
[ $(( $(date +%s) - t0 )) -lt 8 ] && ok "the hanging judge is ended at its bound" || bad "the hanging judge ran $(( $(date +%s) - t0 )) s"
REPEATS='{"repeats_known_question":[]}' ask "the record's own sentence, whatever the model says" "Clock check (deferred since Monday): $Q" deny "$R"

# --- the question in the operator's language (2026-12-21, macOS instance: a decision went out in English, the operator
# asked for their own language). The reader, word lists and config are reply-language-gate.cjs's; a made-up declared
# language "zz" stands in for the instance's words, as in that gate's selftest (the core ships English only).
ZZW='["kaz","lom","miv","nup","pek","riv","tov","wex","yul","zon"]'
langroot() { fresh "$1"; [ -n "${2:-}" ] && { mkdir -p "$1/.claude/rules"; printf '%s\n' "$2" > "$1/.claude/rules/reply-language.json"; }; }
asklang() { # $1 name, $2 question, $3 deny|allow, $4 root
  local out
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"","tool_input":{"questions":[{"question":%s,"header":"Kalibrierung","options":[{"label":"kaz lom","description":"miv nup pek"},{"label":"riv tov","description":"wex yul zon"}]}]}}' "$(js "$2")" \
    | CLAUDE_PROJECT_DIR="$(native "$4")" node "$G" 2>&1)"
  if [ "$3" = deny ]; then
    case "$out" in *'"permissionDecision":"deny"'*'question is English'*'declares'*'zz'*) ok "$1 is refused";; *) bad "$1 was not refused: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 passes" || bad "$1 was refused wrongly: '$out'"
  fi
}
EQ="Measurement on the desk: it ignores the brightness calibration in the fixture file, but it does use the colour values. Should we keep the correction in the file, or move it to the patch where all the other offsets are, before the next show?"
ZQ="kaz lom miv nup pek riv tov wex yul zon kaz lom - miv nup pek riv tov?"
R="$T/rl-zz"; langroot "$R" "{\"language\":\"zz\",\"words\":$ZZW}"
asklang "an English question to an operator whose instance declares zz" "$EQ" deny "$R"
asklang "a question in the declared language" "$ZQ" allow "$R"
asklang "the declared language with English code, paths, PR numbers and tool names" \
  "$ZQ \`if the file is there then it should be read and the value of it is used\` /core/helpers/the/and/with/from.cjs #1151 AskUserQuestion TouchDesigner \"the and with from this that which is are\" kaz lom?" allow "$R"
# Review of #1152: an English draft offered as an option passes in double quotes; the refusal names that way, not only backticks
asklang "the declared language around an English draft in double quotes" "$ZQ \"$(printf %s "$EQ" | cut -c1-190)\"" allow "$R"
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","session_id":"","tool_input":{"questions":[{"question":%s}]}}' "$(js "$EQ")" \
  | CLAUDE_PROJECT_DIR="$(native "$R")" node "$G" 2>&1)"
case "$out" in *'"permissionDecision":"deny"'*'double quotes'*) ok "the refusal names double quotes for an ordered English text";; *) bad "the refusal names no way for an ordered English text: '$out'";; esac
R="$T/rl-none"; langroot "$R"
asklang "no declared language (another instance): an English question" "$EQ" allow "$R"
R="$T/rl-en"; langroot "$R" '{"language":"en","words":["the"]}'
asklang "English declared: an English question" "$EQ" allow "$R"

[ "$fail" = 0 ] && echo "question-gate: all checks passed" || echo "question-gate: FAILURES"
exit "$fail"
