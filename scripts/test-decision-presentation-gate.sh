#!/usr/bin/env bash
# covers: decision-presentation-gate check-scope
# Fixture for helpers/decision-presentation-gate.cjs - both directions.
# The must-block case is the incident (2026-10-26, Windows instance): asked "is anything open for
# me?", the reply listed four operator decisions in prose without a question mark.
# Usage: bash scripts/test-decision-presentation-gate.sh   (exit 0 = pass)
set -u
# The mode is set by its words here (the latch before the mode-confirm answer); the confirmation: test-mode-confirm.sh.
export MODE_READING=words
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
_D="$(cd "$(dirname "$0")" && pwd)"
G="$_D/../helpers/decision-presentation-gate.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
ask()  { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{"questions":[{"question":"Remove the worktrees?"}]}}]}}\n'; }
# The closing question after an autonomous run (operator 2026-10-26: "the last question is always: continue autonomously?").
askc() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{"questions":[{"question":"Remove the worktrees?"},{"question":"Continue autonomously?"}]}}]}}\n'; }
answer() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t9","content":%s}]}}\n' "$(js "Your questions have been answered: $1. You can now continue")"; }
qcmd() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$1")"; }

B="$T/brain"; mkdir -p "$B/.claude/rules" "$B/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$B/.claude/rules/ledgers.json"
printf '%s\n' '# Questions' '' '- [ ] Remove 29 old worktrees' '  - class: decision' '' '- [ ] Write the docs' '  - class: todo' > "$B/docs/questions.md"
N="$T/none"; mkdir -p "$N/.claude/rules" "$N/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$N/.claude/rules/ledgers.json"
# Decisions that are not the operator's (circle A, C, D) never count (macOS finding on #143).
printf '%s\n' '- [ ] Write the docs' '  - class: todo' '- [x] Old decision' '  - class: decision' \
  '- [ ] Fixture id scheme' '  - class: decision' '  - circle: C' '- [ ] Their desk layout' '  - class: decision' '  - circle: D' \
  '- [ ] Router hand step' '  - class: hand-step' '  exit: later-at-system 2026-10-28 — at the router' \
  '- [ ] Stable pin' '  - class: decision' '  - circle: B' '  exit: operator-decision 2026-10-20' '  exit: other-side 2026-10-28 — field use first' \
  '- [ ] Stand joint' '  - class: decision' '  - circle: B' '  exit: operator-decision 2026-10-29' '  ask-when: thema stand' \
  '- [ ] Budget next year' '  - class: decision' '  - circle: B' '  exit: operator-decision 2026-10-29' '  ask-when: 2099-01-01' > "$N/docs/questions.md"
# The entry's last exit says who moves (2026-10-28: 22 counted, none an operator decision by its exit).
X="$T/exit"; mkdir -p "$X/.claude/rules" "$X/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$X/.claude/rules/ledgers.json"
# "Parked choice" writes its exit as a list item, the project ledgers' form (2026-11-03: such exits went unread).
printf '%s\n' '- [ ] Parked choice' '  - class: decision' '  - exit: parked 2026-10-20' '- [ ] Release now' '  - class: decision' '  exit: operator-decision 2026-10-28' '  ask-when: 2026-01-01' > "$X/docs/questions.md"   # a date reached: due (counter-case to ask-when in $N)
# A todo whose newest exit is the operator's decision counts (2026-11-18: filed `class: todo`, counted 0).
K="$T/todo-exit"; mkdir -p "$K/.claude/rules" "$K/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$K/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Guard exception for its fixture' '  class: todo' '  exit: operator-decision 2026-11-18 — proposal' > "$K/docs/questions.md"
# A question line counts whatever the exit says (macOS incident 2026-11-23: one entry held the AI's remaining work AND the
# operator's questions; its exit read ai-does-it, the count was 0, "ask me now" did not end the autonomous run).
Q="$T/question"; mkdir -p "$Q/.claude/rules" "$Q/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"],"operator_question_patterns":["QUESTION FOR THE OPERATOR"]}' > "$Q/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Collected points' '  - class: decision' '  - circle: B' '  question: wire the new check? recommendation yes' \
  '  exit: ai-does-it 2026-11-23 — the AI goes on with the rest' > "$Q/docs/questions.md"
QI="$T/question-instance"; mkdir -p "$QI/.claude/rules" "$QI/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"],"operator_question_patterns":["QUESTION FOR THE OPERATOR"]}' > "$QI/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Collected points' '  - class: decision' '  - circle: B' '  QUESTION FOR THE OPERATOR (2): apply the patch?' \
  '  exit: ai-does-it 2026-11-23 — the AI goes on with the rest' > "$QI/docs/questions.md"
# The product of the two incidents (2026-11-18 class, 2026-11-23 exit): a `class: todo` entry asking under ai-does-it.
QT="$T/question-todo"; mkdir -p "$QT/.claude/rules" "$QT/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$QT/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Collected points' '  - class: todo' '  question: wire the new check? recommendation yes' \
  '  exit: ai-does-it 2026-11-23 — the AI goes on with the rest' > "$QT/docs/questions.md"
QN="$T/question-none"; mkdir -p "$QN/.claude/rules" "$QN/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$QN/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Collected points' '  - class: decision' '  - circle: B' '  the AI works through the rest, nothing to ask' \
  '  exit: ai-does-it 2026-11-23 — the AI goes on with the rest' > "$QN/docs/questions.md"
QW="$T/question-wait"; mkdir -p "$QW/.claude/rules" "$QW/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$QW/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Housing choice' '  - class: decision' '  - circle: B' '  question: which housing tray? ask when the boards are here' \
  '  exit: later-at-system 2026-11-17 — waits for the boards' > "$QW/docs/questions.md"
O="$T/circle"; mkdir -p "$O/.claude/rules" "$O/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$O/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Fixture id scheme' '  - class: decision' '  - circle: C' '- [ ] Release now' '  - class: decision' '  - circle: B' > "$O/docs/questions.md"

check() { # $1 label, $2 transcript, $3 brain dir, $4 block|allow
  local out
  out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$2")" "$(native "$3")" | CLAUDE_PROJECT_DIR="$(native "$3")" node "$(native "$G")" 2>&1)
  case "$out" in
    *'"decision":"block"'*) [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}";;
    *) [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:160}'";;
  esac
}

f="$T/1.jsonl"; { user "fix the parser"; asst "done"; user "anything open for me?"; asst "Four points: remove the worktrees (recommendation: yes) ..."; } > "$f"
check "the incident: asked what is open, decisions answered in prose" "$f" "$B" block
check "a todo whose newest exit is operator-decision counts" "$T/1.jsonl" "$K" block
f="$T/2.jsonl"; { user "anything open for me?"; asst "Two decisions:"; ask; } > "$f"
check "same question, answered through the question tool" "$f" "$B" allow
# An api-request-blob after the prompt repeats its text; it is no prompt (class sweep 2026-11-03).
f="$T/2b.jsonl"; { user "anything open for me?"; ask; printf '%s\n' '{"type":"api-request-blob","message":{"role":"user","content":"anything open for me?"}}'; asst "Two decisions:"; } > "$f"
check "a blob repeating the prompt does not hide the turn's question" "$f" "$B" allow
# Typed mid-turn (queued_command, turn-kind #139): the operator's word, and an AskUserQuestion of an
# EARLIER turn does not count for it.
f="$T/2q.jsonl"; { user "anything open for me?"; ask; user "now fix the parser"; asst "working"; qcmd "anything open for me?"; asst "Four points, recommendation yes each."; } > "$f"
check "the question typed mid-turn, answered in prose (an earlier turn asked)" "$f" "$B" block
f="$T/2r.jsonl"; { user "work through everything autonomously"; asst "on it"; qcmd "anything open for me?"; asst "Two decisions:"; askc; } > "$f"
check "asked mid-run: through the tool, last question continue autonomously" "$f" "$B" allow
f="$T/2s.jsonl"; { user "work through everything autonomously"; asst "on it"; user "anything open for me?"; asst "Two decisions:"; ask; } > "$f"
check "asked mid-run: through the tool, but no continue question" "$f" "$B" block
f="$T/2t.jsonl"; { user "work through everything autonomously"; asst "on it"; user "anything open for me?"; asst "Nothing open."; } > "$f"
check "asked mid-run, nothing open: the run goes on, no dialog owed (2026-11-03)" "$f" "$N" allow
f="$T/2u.jsonl"; { user "work through everything autonomously"; user "anything open for me?"; askc; answer '"Remove the worktrees?"="Yes", "Continue autonomously?"="Yes, continue"'; asst "continuing"; } > "$f"
check "after yes to continue: back in the run" "$f" "$B" allow
f="$T/2v.jsonl"; { user "work through everything autonomously"; user "anything open for me?"; askc; answer '"Remove the worktrees?"="Yes", "Continue autonomously?"="No, interactive"'; asst "ok, interactive"; } > "$f"
check "after no to continue: the questions were asked this turn" "$f" "$B" allow
# Mode confirmed interactive, then one more decision round (2026-11-28: the check asked for the mode question again).
modeq() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{"questions":[{"question":"Continue autonomously?"}]}}]}}\n'; }
f="$T/2w.jsonl"; { user "work through everything autonomously"; user "anything open for me?"; modeq; answer '"Continue autonomously?"="No, interactive"'; ask; answer '"Remove the worktrees?"="Yes"'; asst "done"; } > "$f"
check "mode answered interactive, a later decision round owes no second mode question" "$f" "$B" allow
f="$T/2x.jsonl"; { user "work through everything autonomously"; user "anything open for me?"; ask; answer '"Remove the worktrees?"="Yes"'; asst "done"; } > "$f"
check "control: the decision round without any mode question still owes it" "$f" "$B" block
f="$T/3.jsonl"; { user "work through everything autonomously"; asst "on it"; user "normal mode again - how did it go?"; asst "All done. Remove the worktrees? I recommend yes."; } > "$f"
check "first turn after an autonomous run (the off word), prose" "$f" "$B" block
f="$T/4.jsonl"; { user "work through everything autonomously"; asst "filed the question in the ledger"; } > "$f"
check "inside the autonomous run (never ask there)" "$f" "$B" allow
# The two macOS probes (#143 at 9c1515c): a status question or a mid-turn remark does not end the run.
f="$T/4s.jsonl"; { user "work through everything autonomously"; asst "on it"; user "status?"; asst "PR merged, CI running."; } > "$f"
check "a status question mid-run is not the end of the run" "$f" "$B" allow
f="$T/4r.jsonl"; { user "work through everything autonomously"; asst "on it"; qcmd "the desk is running, if you need it"; asst "noted, continuing"; } > "$f"
check "a remark typed mid-run is not the end of the run" "$f" "$B" allow
f="$T/4o.jsonl"; { user "work through everything autonomously"; asst "on it"; user "status?"; asst "x"; user "back to normal mode"; asst "All done. Release now? I recommend yes."; } > "$f"
check "the off word after a status question: first turn after the run, prose" "$f" "$B" block
f="$T/4n.jsonl"; { user "work through everything autonomously"; user "do not stop everything interactively, collect the questions"; asst "collecting"; } > "$f"
check "a negated interactive is no end of the run (macOS finding on #142)" "$f" "$B" allow
f="$T/4c.jsonl"; { user "anything open for me?"; asst "Two points, recommendation yes each."; } > "$f"
check "an operator circle next to a circle C entry" "$f" "$O" block
f="$T/5.jsonl"; { user "anything open for me?"; asst "Nothing open."; } > "$f"
check "asked, but no open decision (control)" "$f" "$N" allow
f="$T/5x.jsonl"; { user "anything open for me?"; asst "One point, recommendation yes."; } > "$f"
check "an entry whose last exit is operator-decision still counts" "$f" "$X" block
out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$f")" "$(native "$X")" | CLAUDE_PROJECT_DIR="$(native "$X")" node "$(native "$G")" 2>&1)
case "$out" in *"1 operator hand step"*) ok "a parked exit is not counted";; *) bad "parked exit counted: ${out:0:200}";; esac
f="$T/5q.jsonl"; { user "anything open for me?"; asst "Nothing open."; } > "$f"
check "a question line counts though the exit is ai-does-it" "$f" "$Q" block
check "an instance question pattern counts though the exit is ai-does-it" "$f" "$QI" block
check "a class: todo entry with a question line under ai-does-it counts (both incidents at once)" "$f" "$QT" block
check "an ai-does-it entry without a question line stays out (control)" "$f" "$QN" allow
check "a question under a wait (later-at-system) stays parked" "$f" "$QW" allow
f="$T/6.jsonl"; { user "fix the parser"; asst "done"; user "now the tests"; asst "done"; } > "$f"
check "an ordinary turn, not after autonomy, no ask (control)" "$f" "$B" allow
mkdir -p "$N/.claude-state"
printf '%s\n' '{"a1b2c3d4":{"q":"Release now?","status":"deferred"}}' > "$N/.claude-state/open-questions.json"
f="$T/7.jsonl"; { user "anything open for me?"; asst "Nothing in the ledger."; } > "$f"
check "a deferred register question counts" "$f" "$N" block
# The operator's own language arrives as instance data (the real incident was worded in German).
printf '%s\n' '{"ask_patterns":["\\bmy queue\\b"]}' > "$B/.claude/rules/open-items.json"
f="$T/8.jsonl"; { user "what is in my queue?"; asst "Four points, recommendation yes each."; } > "$f"
check "an instance ask wording through instance data" "$f" "$B" block
rm "$B/.claude/rules/open-items.json"
check "the same wording without instance data (control)" "$f" "$B" allow

# A hand step counts like a decision (operator 2026-10-26, macOS instance, clarified through the question
# tool: at the end of a run every hand step and decision goes through the tool, never prose).
H="$T/hand"; mkdir -p "$H/.claude/rules" "$H/docs"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$H/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Update the office router tonight' '  - class: hand-step' '  - circle: B' > "$H/docs/questions.md"
f="$T/h1.jsonl"; { user "anything open for me?"; asst "One thing: update the router tonight."; } > "$f"
check "an open hand step answered in prose" "$f" "$H" block
f="$T/h2.jsonl"; { user "anything open for me?"; asst "One hand step:"; ask; } > "$f"
check "the same hand step through the question tool" "$f" "$H" allow
# The close turn (measured 2026-11-02, macOS instance, the operator: the mode question is needless there):
# a close stamp of this session and turn drops "continue autonomously?"; hand steps stay demanded.
C="$T/close"; mkdir -p "$C/.claude/rules" "$C/docs/maintenance" "$C/.claude-state"
printf '%s\n' '{"ledgers":["docs/questions.md"]}' > "$C/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Write the docs' '  - class: todo' > "$C/docs/questions.md"
printf '%s\n' '# Session log' '- 2026-11-02 17:27:36 | main | close | x' '  open end: something - awaited' > "$C/docs/maintenance/session-log.md"
printf '%s\n' 's1' '- 2026-11-02 17:27:36 | main | close | x' > "$C/.claude-state/session-close.stamp"
tsuser() { printf '{"type":"user","timestamp":"2020-01-01T00:00:00Z","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
pre() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"bash core/helpers/session-closing.sh --pre-commit"}}]}}\n'; }
checks() { # $1 label, $2 transcript, $3 brain, $4 block|allow, $5 session id
  local out
  out=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"%s"}' "$(native "$2")" "$(native "$3")" "$5" | CLAUDE_PROJECT_DIR="$(native "$3")" node "$(native "$G")" 2>&1)
  case "$out" in
    *'"decision":"block"'*) [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}";;
    *) [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:160}'";;
  esac
}
f="$T/c1.jsonl"; { user "work through everything autonomously"; asst "on it"; tsuser "normal mode again, close the session"; pre; asst "Closed. You can shut down."; } > "$f"
checks "the close turn after an autonomous run: no mode question" "$f" "$C" allow s1
checks "the same close, the stamp names another session" "$f" "$C" block s2
f="$T/c2.jsonl"; { user "work through everything autonomously"; asst "on it"; tsuser "normal mode again, close the session"; asst "Closed. You can shut down."; } > "$f"
checks "the same reply without the close in this turn" "$f" "$C" block s1
cp "$H/docs/questions.md" "$C/docs/questions.md"
checks "a close does not pass an open hand step" "$T/c1.jsonl" "$C" block s1

# train review 2026-11-23: a PURE deferred window (an order that pre-authorizes a later question) is no asking prompt;
# with a decision filed as open, the order's own turn and the timer turn after it were held. A prompt that asks what
# is open AND defers still owes the answer.
DEFER="continue autonomously; as soon as you are ready for the train build, switch back to interactive on your own and put the train-build question to me"
tick() { printf '{"type":"user","isMeta":true,"promptSource":"system","queuePriority":"later","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
tend() { printf '%s\n' '{"type":"system","subtype":"turn_duration","durationMs":1000}'; }
{ user "work through the open points autonomously"; user "$DEFER"; asst "Working on the review."; } > "$T/dfr1.jsonl"
check "the deferred order's own turn owes no decisions" "$T/dfr1.jsonl" "$B" allow
{ user "work through the open points autonomously"; user "$DEFER"; asst "Working."; tend; tick "# Autonomous loop check"; asst "Still working."; } > "$T/dfr2.jsonl"
check "a timer turn inside the deferred window owes no decisions" "$T/dfr2.jsonl" "$B" allow
{ user "work through the open points autonomously"; user "what is open for me? and once you are ready for the train build, put the train-build question to me"; asst "Two decisions are open: the worktrees and the release."; } > "$T/dfr3.jsonl"
check "a prompt that asks what is open AND defers still owes the question tool" "$T/dfr3.jsonl" "$B" block
# A topic session counts only the ledgers inside the paths it claimed (2026-12-21, macOS instance: asked "did you need
# anything else in TD?" in a light-installation session, the check demanded three website decisions from another topic's
# ledger; the operator: "is that your topic?"). A session without claims still sees every ledger.
TS="$T/topic"; mkdir -p "$TS/.claude/rules" "$TS/docs/web" "$TS/docs/light" "$TS/.claude-state/session-areas"
printf '%s\n' '{"ledgers":["docs/web/open.md","docs/light/open.md"]}' > "$TS/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] Phone layout of the start page' '  - class: decision' '  - circle: B' > "$TS/docs/web/open.md"
printf '%s\n' '- [ ] Tune the fade' '  - class: todo' > "$TS/docs/light/open.md"
claim() { printf '{"id":"%s","areas":{},"claims":[{"path":"%s","note":"topic"}],"told":[]}' "$1" "$(native "$2")" > "$TS/.claude-state/session-areas/$1.json"; }
claim s-light "$TS/docs/light"; claim s-web "$TS/docs/web"
checks() { # $1 label, $2 transcript, $3 session id, $4 block|allow
  local out
  out=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"%s"}' "$(native "$2")" "$(native "$TS")" "$3" | CLAUDE_PROJECT_DIR="$(native "$TS")" node "$(native "$G")" 2>&1)
  case "$out" in
    *'"decision":"block"'*) [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}";;
    *) [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:160}'";;
  esac
}
f="$T/topic.jsonl"; { user "fade done"; asst "done"; user "anything open for me?"; asst "Nothing for the light."; } > "$f"
checks "a topic session: another topic's decision does not count" "$f" s-light allow
checks "the topic session that claimed that ledger still owes it (control)" "$f" s-web block
checks "a session without claims still sees every ledger (control)" "$f" s-none block
# Review of #1147: claims that cover no registered ledger name no topic of this brain - a project repo outside it, or a
# few files inside it (measured 2026-12-22: a live session claimed three hook files) - and counted no ledger at all.
mkdir -p "$T/project"; claim s-outside "$T/project"; claim s-files "$TS/scripts/x-gate.cjs"; claim s-below "$TS/docs/web/drafts"
checks "claims that all lie outside the brain leave every ledger counted" "$f" s-outside block
checks "a claim on files inside the brain without a ledger leaves every ledger counted" "$f" s-files block
checks "a claim on a folder below the ledger leaves every ledger counted" "$f" s-below block
# ... and on win32 the comparison ignores the case (a lower-case drive letter); the platform is forced, the folders are real
count() { node -e 'Object.defineProperty(process, "platform", { value: process.argv[4] });
  process.stdout.write(String(require(process.argv[1]).ledgerDecisions(process.argv[2], process.argv[3]).length))' "$(native "$G")" "$(native "$TS")" "$1" "$2"; }
claim s-LIGHT "$TS/DOCS/LIGHT"
[ "$(count s-LIGHT win32)" = 0 ] && ok "win32: a claim in another case still names its topic" || bad "win32: a claim in another case read as no topic ($(count s-LIGHT win32))"
claim s-WEB "$TS/DOCS/WEB"
[ "$(count s-WEB win32)" = 1 ] && ok "win32: the topic's own decision counts under a claim in another case" || bad "win32: the topic's own decision is lost ($(count s-WEB win32))"
[ "$fail" = 0 ] && echo "decision-presentation-gate: all cases pass" || { echo "decision-presentation-gate: FAILURES"; exit 1; }
