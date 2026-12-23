#!/usr/bin/env bash
# Fixture for helpers/autonomous-mode.cjs and the stoppen-gate's autonomous branch.
# The reader: only the operator's NEWEST prompt decides; frames, notifications, hook echoes,
# loaded skill text and request blobs never switch the mode; the operator's language is
# instance data. The gate: in autonomous mode a closing decision question is filed, not asked
# through the tool — a "⚙ autonomous:" line passes there and ONLY there.
# Usage: bash scripts/test-autonomous-mode.sh   (exit 0 = pass)
set -u
# These cases test how the WORDS are read (the latch before the mode-confirm answer, autonomous-mode.cjs CONFIRM_HEADER);
# the confirmation itself: scripts/test-mode-confirm.sh.
export MODE_READING=words
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
_D="$(cd "$(dirname "$0")" && pwd)"
M="$_D/../helpers/autonomous-mode.cjs"
G="$_D/../helpers/stoppen-gate.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
skill() { printf '{"type":"user","isMeta":true,"sourceToolUseID":"t1","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
blob() { printf '{"type":"api-request-blob","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }

EN="$T/en"; mkdir -p "$EN"
DE="$T/de"; mkdir -p "$DE/.claude/rules"
printf '%s\n' '{"on_patterns": ["\\bautonom"], "off_patterns": ["\\bnormalmodus\\b"]}' > "$DE/.claude/rules/autonomous-patterns.json"
# "What is open?" leaves the run only when something IS open for the operator (operator 2026-11-03, translated:
# "either the questions, or stay autonomous"). open_q seeds one unanswered question in a fixture dir; NONE stays empty.
open_q() { mkdir -p "$1/.claude-state"; printf '%s\n' '{"q1": {"q": "Release now?", "status": "unanswered"}}' > "$1/.claude-state/open-questions.json"; }
open_q "$EN"; open_q "$DE"
NONE="$T/none"; mkdir -p "$NONE"

mode() { # $1 name, $2 transcript, $3 cwd, $4 expected autonomous|interactive|window (autonomous, the asking prompt's turn open)
  local got; got="$(node "$M" "$(native "$2")" "$(native "$3")" --window)"
  [ "$got" = "$4" ] && ok "$1: $4" || bad "$1: expected $4, got $got"
}

f="$T/1.jsonl"; { user "work through the list autonomously"; asst "on it"; } > "$f"
mode "an autonomous order" "$f" "$EN" autonomous
f="$T/2.jsonl"; { user "work through the list autonomously"; asst "x"; user "how is it going?"; } > "$f"
mode "a status question keeps it (latch, macOS finding on #143)" "$f" "$EN" autonomous
qcmd() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$1")"; }
f="$T/2q.jsonl"; { user "work through the list autonomously"; asst "x"; qcmd "the desk is running, if you need it"; } > "$f"
mode "a remark typed mid-turn keeps it" "$f" "$EN" autonomous
# A timer-fired prompt (ScheduleWakeup, /loop) is not the operator's word (measured 2026-10-28, Claude
# Code 2.1.312: isMeta, promptSource "system", queuePriority "later"). Control: the same text typed.
tick() { printf '{"type":"user","isMeta":true,"promptSource":"system","queuePriority":"later","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
f="$T/2w.jsonl"; { user "autonomous, please"; asst "x"; user "back to normal mode"; asst "y"; tick "# Autonomous loop check  You're being invoked on a timer"; } > "$f"
mode "a timer-fired prompt does not switch it on" "$f" "$EN" interactive
f="$T/2x.jsonl"; { user "autonomous, please"; asst "x"; tick "back to normal mode"; } > "$f"
mode "a timer-fired prompt does not switch it off" "$f" "$EN" autonomous
f="$T/2y.jsonl"; { user "back to normal mode"; asst "y"; user "# Autonomous loop check"; } > "$f"
mode "the same words typed by the operator switch it (control)" "$f" "$EN" autonomous
f="$T/3.jsonl"; { user "autonomous, please"; asst "x"; user "status?"; asst "y"; user "back to normal mode"; } > "$f"
mode "an off word ends it" "$f" "$EN" interactive
# Asking what is open opens a WINDOW (2026-11-23): the run is still autonomous, and in that prompt's own turn the
# question tool and the dialogs pass (autonomous-gate). Since 2026-11-25 an answered question there ends nothing - the
# closing mode-confirm answer decides (before: the first answered question ended the run); a turn that asks nothing
# leaves it autonomous. No count of what is filed as open decides - three incidents on the macOS instance (2026-11-05,
# -18, -23) each failed on one more input form of that count, and the question tool was refused on the operator's request.
f="$T/3b.jsonl"; { user "autonomous, please"; asst "x"; user "anything open for me?"; } > "$f"
mode "asking what is open opens the window, something filed as open" "$f" "$EN" window
mode "asking what is open opens the window, nothing filed as open (no count decides)" "$f" "$NONE" window
f="$T/3i.jsonl"; { user "autonomous, please"; asst "x"; user "anything open for me?"; asst "y"; user "anything open for me now?"; } > "$f"
mode "a second ask opens its own window" "$f" "$NONE" window
f="$T/3w1.jsonl"; { user "autonomous, please"; asst "x"; user "anything open for me?"; asst "Nothing open."; tick "# Autonomous loop check  You're being invoked on a timer"; } > "$f"
mode "a turn that asked nothing: the timer turn after it is back in the run, the window is closed" "$f" "$EN" autonomous
peer() { printf '{"type":"user","origin":{"kind":"peer"},"message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
f="$T/3w2.jsonl"; { user "autonomous, please"; asst "x"; user "anything open for me?"; asst "Nothing open."; peer "the build is done"; } > "$f"
mode "a peer's message after the asking turn closes the window" "$f" "$EN" autonomous
f="$T/3w3.jsonl"; { user "autonomous, please"; asst "x"; user "anything open for me?"; asst "Nothing open."; user "how is it going?"; } > "$f"
mode "a later prompt that asks nothing closes the window, the run goes on" "$f" "$EN" autonomous
f="$T/3w4.jsonl"; { user "status?"; asst "x"; user "anything open for me?"; } > "$f"
mode "an ask outside a run opens no window (control)" "$f" "$EN" interactive
# 2026-11-06 (operator: closing the session IS a mode change; the end-of-session loop had come back several times):
# a close stamp of THIS session written after the order ends the run; another session's stamp does not; a new order
# after the close switches it on again.
userAt() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$1" "$(js "$2")"; }
CL="$T/close"; mkdir -p "$CL/.claude-state"
f="$T/sess-a.jsonl"; { userAt "2026-01-01T10:00:00Z" "work through the list autonomously"; asst "x"; } > "$f"
mode "precondition: the order holds without a close stamp" "$f" "$CL" autonomous
printf 'sess-a\n- 2026-01-01 10:30:00 | main | close\n' > "$CL/.claude-state/session-close.stamp"
mode "a close stamp of this session after the order ends the run" "$f" "$CL" interactive
printf 'sess-other\n- x\n' > "$CL/.claude-state/session-close.stamp"
mode "another session's close stamp changes nothing (control)" "$f" "$CL" autonomous
printf 'sess-b\n- x\n' > "$CL/.claude-state/session-close.stamp"
f="$T/sess-b.jsonl"; { userAt "2026-01-01T10:00:00Z" "autonomous, please"; asst "x"; userAt "2099-01-01T10:00:00Z" "work through the list autonomously"; } > "$f"
mode "a new order after the close switches it on again" "$f" "$CL" autonomous
f="$T/3e.jsonl"; { user "autonomous, please"; asst "x"; qcmd "anything open for me?"; } > "$f"
mode "asking mid-turn ends it" "$f" "$EN" window
# The answer to "continue autonomously?" arrives as a tool result.
# A real answer is the result of an AskUserQuestion call (its tool_use comes first, same id).
answer() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t9","name":"AskUserQuestion","input":{"questions":[]}}]}}\n'
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t9","content":%s}]}}\n' "$(js "Your questions have been answered: $1. You can now continue")"; }
# The same text as the result of a Read (2026-10-28: a fixture read ended the run) is no answer.
readres() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"r1","name":"Read","input":{"file_path":"x"}}]}}\n'
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"r1","content":%s}]}}\n' "$(js "Your questions have been answered: $1. You can now continue")"; }
f="$T/3f.jsonl"; { user "autonomous, please"; user "anything open for me?"; answer '"Continue autonomously?"="Yes, continue (Recommended)"'; } > "$f"
mode "yes to continue autonomously sets it again" "$f" "$EN" autonomous
f="$T/3g.jsonl"; { user "autonomous, please"; user "anything open for me?"; answer '"Continue autonomously?"="No, interactive"'; } > "$f"
mode "no to continue autonomously keeps it off" "$f" "$EN" interactive
f="$T/3h.jsonl"; { user "autonomous, please"; user "anything open for me?"; answer '"Release now?"="Yes"'; } > "$f"
# Since 2026-11-25 (operator, question tool) an answered question in the window ends nothing: all questions and dialogs
# come, then the closing mode-confirm question decides (test-mode-confirm.sh). Before, the core implementation of
# 2026-11-23 ended the run here (expected: interactive).
mode "yes to another question sets nothing - the run and its window stand" "$f" "$EN" window
mode "a question answered in the window ends nothing - nothing filed as open, no count" "$f" "$NONE" window
# An order inside the answer to another question counts like a prompt (macOS instance 2026-10-30).
f="$T/3k.jsonl"; { user "status?"; answer '"Shall I handle the 42 items?"="yes, work through them autonomously. document false reports"'; } > "$f"
mode "an autonomous order inside an answer to another question sets it" "$f" "$EN" autonomous
# The second wording of the answer record ("The user answered: …", 58 of 514 transcripts on the macOS instance).
answer2() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t8","name":"AskUserQuestion","input":{"questions":[]}}]}}\n'
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t8","content":%s}]}}\n' "$(js "The user answered: $1. Read the answers carefully")"; }
f="$T/3m.jsonl"; { user "status?"; answer2 '"Shall I handle the 42 items?"="yes, work through them autonomously"'; } > "$f"
mode "the 'The user answered:' wording counts as an answer too" "$f" "$EN" autonomous
f="$T/3l.jsonl"; { user "autonomous, please"; answer '"Shall I run the scan?"="no, back to normal mode"'; } > "$f"
mode "an off word inside an answer to another question ends it" "$f" "$EN" interactive
f="$T/3n.jsonl"; { user "autonomous, please"; user "anything open for me?"; answer '"The autonomous gate held the settings edit back; the patch is in a file. Shall I apply it now?"="Yes, apply it now"'; } > "$f"
mode "an on-word outside the question sentence makes no mode question (2026-10-31) - the window stands (2026-11-25)" "$f" "$EN" window
f="$T/3o.jsonl"; { user "anything open for me?"; answer '"Patch applied. Continue autonomously?"="Yes"'; } > "$f"
mode "the on-word in the question sentence still is the mode question (control)" "$f" "$EN" autonomous
f="$T/3i.jsonl"; { user "fix the parser"; answer '"Continue autonomously?"="Yes"'; user "status?"; } > "$f"
mode "after the yes a status question keeps it" "$f" "$EN" autonomous
f="$T/3r.jsonl"; { user "autonomous, please"; asst "x"; readres '"Continue autonomously?"="No, interactive"'; } > "$f"
mode "a Read result carrying the answer marker is no answer (the 2026-10-28 incident)" "$f" "$EN" autonomous
# The operator's complaints carry the word "interactive" and mean the opposite (macOS finding on #142).
f="$T/3d.jsonl"; { user "autonomous, please"; asst "x"; user "you stopped interactively again, that blocks everything"; } > "$f"
mode "complaining about an interactive stop keeps it" "$f" "$EN" autonomous
f="$T/3j.jsonl"; { user "work through everything autonomously"; user "do not stop everything interactively, collect the questions"; } > "$f"
mode "a negated interactive keeps it" "$f" "$EN" autonomous
f="$T/3c.jsonl"; { user "autonomous, please"; asst "x"; user "normal mode"; asst "y"; user "status?"; } > "$f"
mode "after the off word a plain prompt stays interactive" "$f" "$EN" interactive
f="$T/4.jsonl"; { user "work through the list autonomously"; asst "x"; user "<task-notification>watcher fired</task-notification>"; user "Stop hook feedback: STOP-CHECKS"; } > "$f"
mode "notifications and hook echoes keep it" "$f" "$EN" autonomous
f="$T/5.jsonl"; { user "<system-reminder>rules: an autonomous run never asks</system-reminder>fix the parser"; } > "$f"
mode "the word inside instruction frames does not count" "$f" "$EN" interactive
f="$T/6.jsonl"; { user "fix the parser"; skill "Autonomous run skill: work autonomously"; blob "autonomous everything"; } > "$f"
mode "skill text and request blobs are no prompt" "$f" "$EN" interactive
f="$T/7.jsonl"; { user "alles offene autonom abarbeiten"; } > "$f"
mode "the operator's language from instance data" "$f" "$DE" autonomous
mode "the same German prompt without the data file (discriminator)" "$f" "$EN" interactive
printf '%s\n' '{"on_patterns": ["\\bautonom"], "off_patterns": ["\\bnormalmodus\\b"], "yes_patterns": ["^\\s*ja\\b"]}' > "$DE/.claude/rules/autonomous-patterns.json"
printf '%s\n' '{"ask_patterns": ["\\birgendwas\\b[^?\\n]{0,30}\\boffen\\b"]}' > "$DE/.claude/rules/open-items.json"
f="$T/7b.jsonl"; { user "weiter autonom"; user "irgendwas offen?"; } > "$f"
mode "the operator's ask wording from instance data ends it" "$f" "$DE" window
f="$T/7c.jsonl"; { user "weiter autonom"; user "irgendwas offen?"; answer '"Weiter autonom?"="Ja, weiter autonom"'; } > "$f"
mode "the operator's yes from instance data sets it again" "$f" "$DE" autonomous
got="$(node -e 'process.stdout.write(String(require(process.argv[1]).autonomousMode(process.argv[2], process.argv[3])))' "$(native "$M")" "$(native "$T/none.jsonl")" "$(native "$EN")")"
[ "$got" = false ] && ok "a gate reading a missing transcript gets interactive" || bad "missing transcript in the reader: $got"
# Pasted text is not the operator's word (turn-kind.cjs operatorWords, measured 2026-10-28): an ON, OFF or
# ASK word inside <pasted_content id="…">…</pasted_content id="…"> switches nothing; outside it, it does.
PA=$'<pasted_content id="81eb">\nThe agent then works autonomously through the backlog.\n</pasted_content id="81eb">'
f="$T/8a.jsonl"; { user "$PA"$'\nsummarise this article'; } > "$f"
mode "an on word only inside a pasted block (a)" "$f" "$EN" interactive
f="$T/8b.jsonl"; { user "$PA"$'\nwork through the list autonomously'; } > "$f"
mode "the on word outside the pasted block (b)" "$f" "$EN" autonomous
PB1=$'<pasted_content id="a1f0">\nis anything still open for me?\n</pasted_content id="a1f0">\n'
PB2=$'\n<pasted_content id="b2e1">\nback to normal mode\n</pasted_content id="b2e1">'
f="$T/8c.jsonl"; { user "work through the list autonomously"; asst "x"; user "${PB1}look at these two tickets${PB2}"; } > "$f"
mode "ask and off words only inside two pasted blocks keep the run (c)" "$f" "$EN" autonomous
f="$T/8d.jsonl"; { user "fix the parser"; asst "x"; user "${PB1}autonomous, please${PB2}"; } > "$f"
mode "the on word between two pasted blocks (c)" "$f" "$EN" autonomous
f="$T/8e.jsonl"; { user "work through the list autonomously"; asst "x"; qcmd "${PB1}"; } > "$f"
mode "a pasted ask typed mid-turn keeps the run" "$f" "$EN" autonomous
# The word inside a question mentions the mode, it does not order it (macOS finding 2026-10-27).
f="$T/9a.jsonl"; { user "fix the parser"; user "did I not get the continue autonomously question? why?"; } > "$f"
mode "the word in a question sets nothing" "$f" "$EN" interactive
f="$T/9b.jsonl"; { user "why did it stop? carry on autonomously."; } > "$f"
mode "an order after a question in the same message sets it" "$f" "$EN" autonomous

# --- stoppen-gate: which way it demands, and the line that passes only in the mode
gate() { # $1 name, $2 transcript, $3 block|allow, $4 expected text in the reason (block)
  local out; out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' \
    "$(native "$2")" "$(native "$EN")" | node "$G" 2>&1)"
  if [ "$3" = block ]; then
    case "$out" in *"$4"*) ok "$1 blocks ($4)";; *) bad "$1: expected a block with '$4', got '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}
Q="The fix is ready. Should I proceed with the merge?"
f="$T/g1.jsonl"; { user "work through the list autonomously"; asst "$Q"; } > "$f"
gate "autonomous closing question: file it, not the tool" "$f" block "question ledger"
f="$T/g2.jsonl"; { user "work through the list autonomously"; asst "⚙ autonomous: filed in docs/questions.md
$Q"; } > "$f"
gate "autonomous line in the mode" "$f" allow
f="$T/g3.jsonl"; { user "status?"; asst "⚙ autonomous: filed in docs/questions.md
$Q"; } > "$f"
gate "the same line outside the mode is no way out" "$f" block "AskUserQuestion"
f="$T/g4.jsonl"; { user "status?"; asst "$Q"; } > "$f"
gate "interactive closing question still asks for the tool" "$f" block "AskUserQuestion"

# A prompt classifier's record (.claude-state/intent-classifier.jsonl) decides in the SAFE direction
# (measured 2026-10-28, macOS instance: "you need something?" and "give me interactive questions", in
# the operator's language, were asks
# for what is open; the words missed both, the model read both right). Matched by session + time.
IC="$T/int"; mkdir -p "$IC/.claude-state"; open_q "$IC"
tuser() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$1" "$(js "$2")"; }
irec() { printf '{"at":"%s","session":"%s","mode":"hook","model":{"asks_open":%s,"mode_on":%s,"mode_off":false,"correction":false}}\n' "$1" "$2" "$3" "$4"; }
f="$T/sess-a.jsonl"; { tuser 2026-10-28T20:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-10-28T21:29:00Z "you need something?"; } > "$f"
irec 2026-10-28T21:29:05Z sess-a true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "the classifier reads an ask the words miss: the mode ends" "$f" "$IC" window
mode "without the classifier record the words alone keep it (control)" "$f" "$EN" autonomous
irec 2026-10-28T21:29:05Z other-session true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "a record of another session does not count" "$f" "$IC" autonomous
irec 2026-10-28T21:35:00Z sess-a true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "a record far after the prompt does not count" "$f" "$IC" autonomous
f="$T/sess-b.jsonl"; { tuser 2026-10-28T21:00:00Z "fix the parser"; } > "$f"
irec 2026-10-28T21:00:03Z sess-b false true > "$IC/.claude-state/intent-classifier.jsonl"
mode "a matched record decides: the model's mode_on switches it on (operator 2026-10-28/11-01, semantic not word logic)" "$f" "$IC" autonomous
f="$T/sess-c.jsonl"; { tuser 2026-10-31T15:40:00Z "work through all open points, everything you can do yourself, handle it autonomously"; } > "$f"
irec 2026-10-31T15:40:05Z sess-c true true > "$IC/.claude-state/intent-classifier.jsonl"
mode "the model's asks_open does not cancel an autonomous order in the same prompt" "$f" "$IC" autonomous
f="$T/sess-d.jsonl"; { tuser 2026-10-31T15:40:00Z "work through the list autonomously"; asst "x"; tuser 2026-10-31T16:40:00Z "anything for me?"; } > "$f"
irec 2026-10-31T16:40:05Z sess-d true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "an ask without an order still ends the run (control)" "$f" "$IC" window

# The record of THIS prompt (2026-11-01, macOS instance): a notification's record 1.6 s before the
# operator's own record was the first in the window, and the operator's ask was read as "nothing".
irecp() { printf '{"at":"%s","session":"%s","mode":"hook","prompt":%s,"model":{"asks_open":%s,"mode_on":false,"mode_off":false,"correction":false}}\n' "$1" "$2" "$(js "$3")" "$4"; }
f="$T/sess-e.jsonl"; { tuser 2026-11-01T07:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-11-01T07:53:40Z "please lay the open questions before me"; } > "$f"
{ irecp 2026-11-01T07:53:42Z sess-e "<task-notification> a build finished" false; irecp 2026-11-01T07:53:44Z sess-e "please lay the open questions before me" true; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "the operator's own record wins over a notification's record in the window" "$f" "$IC" window
{ irecp 2026-11-01T07:53:42Z sess-e "<task-notification> a build finished" true; irecp 2026-11-01T07:53:44Z sess-e "please lay the open questions before me" false; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "a notification's ask does not end the run (control)" "$f" "$IC" autonomous
irec 2026-11-01T07:53:43Z sess-e true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "a record without a prompt field still matches by time" "$f" "$IC" window

# The record decides over the words (2026-11-01, three measured prompts of one session).
irecf() { printf '{"at":"%s","session":"%s","mode":"hook","prompt":%s,"model":{"asks_open":%s,"mode_on":%s,"mode_off":false,"correction":false}}\n' "$1" "$2" "$(js "$3")" "$4" "$5"; }
f="$T/sess-f.jsonl"; { tuser 2026-11-01T06:31:00Z "status?"; asst "x"; tuser 2026-11-01T06:44:20Z "you switched to interactive, right? I thought it was autonomous."; } > "$f"
{ irecf 2026-11-01T06:31:02Z sess-f "status?" false false; irecf 2026-11-01T06:44:26Z sess-f "you switched to interactive, right? I thought it was autonomous." false false; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "the words see 'autonomous', the model sees no order: the model decides" "$f" "$IC" interactive
mode "without a record the words decide (control: the belief reads as an order)" "$f" "$EN" autonomous
f="$T/sess-g.jsonl"; { tuser 2026-11-01T07:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-11-01T07:53:40Z "go on, give me what you have collected"; } > "$f"
{ irecf 2026-11-01T07:00:02Z sess-g "work through the list autonomously" false true; irecf 2026-11-01T07:53:44Z sess-g "go on, give me what you have collected" true false; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "the model reads an ask the words miss: the run ends" "$f" "$IC" window
printf '%s\n' '{"at":"2026-11-01T07:53:44Z","session":"sess-g","mode":"hook","prompt":"go on, give me what you have collected","model":{}}' > "$IC/.claude-state/intent-classifier.jsonl"
mode "a record without readable fields falls back to the words" "$f" "$IC" autonomous

# A record written BEFORE the prompt's transcript record (2026-11-18, macOS instance): typed while the agent worked,
# classified at submit (06:39:22), written to the transcript when the next turn began (06:39:31).
ireco() { printf '{"at":"%s","session":"%s","mode":"hook","prompt":%s,"model":{"asks_open":false,"mode_on":false,"mode_off":%s,"correction":true}}\n' "$1" "$2" "$(js "$3")" "$4"; }
f="$T/sess-h.jsonl"; { tuser 2026-11-18T06:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-11-18T06:39:31Z "switch back to interactive now, autonomous was never wanted"; } > "$f"
ireco 2026-11-18T06:39:22Z sess-h "switch back to interactive now, autonomous was never wanted" true > "$IC/.claude-state/intent-classifier.jsonl"
mode "a record written before the prompt's transcript record, same text, still decides" "$f" "$IC" interactive
ireco 2026-11-18T06:39:22Z sess-h "something else entirely" true > "$IC/.claude-state/intent-classifier.jsonl"
mode "an earlier record of another text does not count (control)" "$f" "$IC" autonomous

# initial_mode: a brain whose operator wants every session autonomous until asked (measured
# 2026-11-01, macOS instance: a start prompt "status?" with no on-word left the session interactive,
# and a mid-run question reached the operator who believed the run autonomous).
AU="$T/au"; mkdir -p "$AU/.claude/rules"; open_q "$AU"
# (the brain names its own way out; without one the start guard below refuses the autonomous start)
printf '%s\n' '{"initial_mode": "autonomous", "off_patterns": ["\\bweiter interaktiv\\b"]}' > "$AU/.claude/rules/autonomous-patterns.json"
f="$T/init1.jsonl"; { user "status?"; asst "x"; } > "$f"
mode "initial_mode autonomous: a start prompt without an on-word keeps it" "$f" "$AU" autonomous
mode "without initial_mode the same transcript is interactive (control)" "$f" "$EN" interactive
f="$T/init0.jsonl"; : > "$f"
mode "initial_mode autonomous: an empty transcript is autonomous" "$f" "$AU" autonomous
mode "default: an empty transcript is interactive (control)" "$f" "$EN" interactive
f="$T/init2.jsonl"; { user "status?"; asst "x"; user "anything open for me?"; } > "$f"
mode "initial_mode autonomous: asking what is open still ends it" "$f" "$AU" window
f="$T/init3.jsonl"; { user "status?"; asst "x"; user "back to normal mode"; } > "$f"
mode "initial_mode autonomous: an off word still ends it" "$f" "$AU" interactive
f="$T/init4.jsonl"; { user "anything open for me?"; asst "x"; user "fine, autonomous again"; } > "$f"
mode "initial_mode autonomous: an on word sets it again after an ask" "$f" "$AU" autonomous
printf '%s\n' '{"initial_mode": "interactive"}' > "$AU/.claude/rules/autonomous-patterns.json"
f="$T/init1.jsonl"
mode "initial_mode interactive: same as the default" "$f" "$AU" interactive

# Start guard (operator 2026-11-02): initial_mode autonomous with no way out in the operator's language
# (no own off/ask words, no classifier records) starts interactive, and initialState says why.
NG="$T/noguard"; mkdir -p "$NG/.claude/rules"; open_q "$NG"
printf '%s\n' '{"initial_mode": "autonomous"}' > "$NG/.claude/rules/autonomous-patterns.json"
f="$T/init0.jsonl"
mode "start guard: autonomous wanted, no way out - starts interactive" "$f" "$NG" interactive
why="$(node -e 'const s=require(process.argv[1]).initialState(process.argv[2]); process.stdout.write(s.wanted && !s.granted ? s.why : "")' "$(native "$_D/../helpers/autonomous-mode.cjs")" "$(native "$NG")")"
[ -n "$why" ] && ok "start guard: initialState names why" || bad "start guard: no reason given"
mkdir -p "$NG/.claude-state"; printf '%s\n' '{"at":"x"}' > "$NG/.claude-state/intent-classifier.jsonl"
mode "start guard: classifier records are a way out - starts autonomous" "$f" "$NG" autonomous

# Short mode words, the same in every language (operator 2026-11-02): "auto mode" on, "ask mode" off.
f="$T/sw1.jsonl"; { user "auto mode"; asst "x"; } > "$f"
mode "short word: 'auto mode' alone starts the run" "$f" "$EN" autonomous
f="$T/sw2.jsonl"; { user "Auto-Modus, bitte"; asst "x"; } > "$f"
mode "short word: 'Auto-Modus' at the start starts it too" "$f" "$EN" autonomous
f="$T/sw3.jsonl"; { user "ist auto mode gerade aktiv?"; asst "x"; } > "$f"
mode "short word: a question about auto mode starts nothing" "$f" "$EN" interactive
f="$T/sw4.jsonl"; { user "the auto mode classifier refused that command"; asst "x"; } > "$f"
mode "short word: 'auto mode' mid-sentence (the permission mode) starts nothing" "$f" "$EN" interactive
f="$T/sw5.jsonl"; { user "auto mode"; asst "x"; user "ask mode"; } > "$f"
mode "short word: 'ask mode' ends the run" "$f" "$EN" interactive
f="$T/sw6.jsonl"; { user "auto mode"; asst "x"; user "ok"; } > "$f"
mode "short word: a later plain prompt keeps it (control)" "$f" "$EN" autonomous

# 2026-11-24, macOS instance: the answer that NAMES the mode. The agent asked "work through it autonomously or stay
# interactive?" with options named after the modes; the chosen "Autonomous, go on" carried no yes-word, was read as a
# no, and an edit behind an ask rule went to the harness dialog in a run the operator believed autonomous (376 minutes).
# An answered question whose options are known: the AskUserQuestion input carries the labels, as in a real transcript.
# $1 tool id, $2 timestamp ("" = none), $3 question, $4 JSON array of option labels, $5 the answer, $6 "multi" = multiSelect
oanswer() { node -e 'const [id, ts, q, l, a, m] = process.argv.slice(1);
  const options = JSON.parse(l).map((label) => ({ label, description: "" }));
  console.log(JSON.stringify({ type: "assistant", message: { role: "assistant", content: [{ type: "tool_use", id, name: "AskUserQuestion", input: { questions: [{ question: q, header: "Mode", options, multiSelect: m === "multi" }] } }] } }));
  const u = { type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: `Your questions have been answered: "${q}"="${a}". You can now continue` }] } };
  if (ts) u.timestamp = ts;
  console.log(JSON.stringify(u));' "$@"; }
MQ="Shall I work through it autonomously or stay interactive?"
f="$T/ma1.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous, go on (Recommended)", "Stay interactive"]' "Autonomous, go on (Recommended)"; } > "$f"
mode "an answer to the mode question that names the autonomous mode switches it on" "$f" "$EN" autonomous
f="$T/ma1n.jsonl"; { user "anything open for me?"; answer "\"$MQ\"=\"Autonomous, go on (Recommended)\""; } > "$f"
mode "the same answer with no option labels known: no chosen option, the head rule does not apply" "$f" "$EN" interactive
# Free text typed through "Other" is no option (review of #654, Windows instance 2026-11-27): both switched the run on.
f="$T/ma1f.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous (Recommended)", "Stay interactive"]' "autonomous is too risky today, stay here"; } > "$f"
mode "free text that starts with the on-word is no chosen option" "$f" "$EN" interactive
f="$T/ma1g.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous (Recommended)", "Stay interactive"]' "Autonomously? not yet, ask me first"; } > "$f"
mode "free text with a questioning on-word is no chosen option" "$f" "$EN" interactive
f="$T/ma1h.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous (Recommended)", "Stay interactive"]' "Autonomous (Recommended)"; } > "$f"
mode "the chosen option itself still switches it on (control)" "$f" "$EN" autonomous
f="$T/ma1i.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Interactive (Recommended)", "Autonomous"]' "Interactive (Recommended)"; } > "$f"
mode "the option naming the other mode keeps it off (control)" "$f" "$EN" interactive
# Round three (review of #654, Windows instance 2026-11-28): label + ", " at a SINGLE-select question is free text.
f="$T/ma1j.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous", "Stay interactive"]' "Autonomous, but not today"; } > "$f"
mode "single-select: a label followed by a comma and more text is free text" "$f" "$EN" interactive
f="$T/ma1k.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous (Recommended)", "Stay interactive"]' "Autonomous (Recommended), no wait - stay here"; } > "$f"
mode "single-select: the recommended label plus a comma and a change of mind is free text" "$f" "$EN" interactive
f="$T/ma1l.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Push PRs on your own", "Autonomous", "Stay interactive"]' "Push PRs on your own, Autonomous" multi; } > "$f"
mode "multi-select: the mode option chosen second switches it on" "$f" "$EN" autonomous
f="$T/ma1m.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Push PRs on your own", "Autonomous", "Stay interactive"]' "Autonomous, but not today" multi; } > "$f"
mode "multi-select: a comma part that is no label makes it free text (control)" "$f" "$EN" interactive
f="$T/ma1o.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Autonomous", "Stay interactive"]' "Autonomous, Stay interactive" multi; } > "$f"
mode "multi-select: the mode option and its alternative chosen together stay interactive" "$f" "$EN" interactive
f="$T/ma1p.jsonl"; { user "anything open for me?"; oanswer t6 "" "$MQ" '["Push PRs on your own", "Autonomous", "Stay interactive"]' "Push PRs on your own, Autonomous" multi; } > "$f"
mode "multi-select: a non-mode option beside the mode option still switches it on (control)" "$f" "$EN" autonomous
f="$T/ma2.jsonl"; { user "autonomous, please"; user "anything open for me?"; answer '"Shall I work through it autonomously or stay in ask mode?"="Ask mode"'; } > "$f"
mode "an answer that names the other mode keeps it off" "$f" "$EN" interactive
f="$T/ma3.jsonl"; { user "anything open for me?"; answer '"Continue autonomously?"="No, not autonomously"'; } > "$f"
mode "a leading no wins over the on-word it carries" "$f" "$EN" interactive
f="$T/ma4.jsonl"; { user "anything open for me?"; answer '"Continue autonomously?"="Later"'; } > "$f"
mode "an answer that says neither stays on the safe side (control)" "$f" "$EN" interactive
# The classifier's record of an ANSWER decides, the words are the fallback (the same evening: an answer about how the
# AI may open pull requests on its own carried an on-word and switched the run on - words on, model not).
tanswer() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t7","name":"AskUserQuestion","input":{"questions":[]}}]}}\n'
  printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t7","content":%s}]}}\n' "$1" "$(js "Your questions have been answered: $2. You can now continue")"; }
arec() { printf '{"at":"%s","session":"%s","mode":"answer","model":{"asks_open":false,"mode_change":%s,"mode_on":%s,"mode_off":false},"prompt":%s}\n' "$1" "$2" "$3" "$4" "$(js "Question: $5")"; }
f="$T/sess-e.jsonl"; { tuser 2026-11-23T21:00:00Z "status?"; tanswer 2026-11-23T21:45:26Z '"May the AI open pull requests for root-cause fixes without asking?"="building and opening autonomously, with clear rules"'; } > "$f"
arec 2026-11-23T21:45:29Z sess-e false false "May the AI open pull requests for root-cause fixes without asking?" > "$IC/.claude-state/intent-classifier.jsonl"
mode "an on-word in an answer to another question: the model's record says no mode order" "$f" "$IC" interactive
mode "the same answer without a record: the words decide as before (control)" "$f" "$EN" autonomous
f="$T/sess-f.jsonl"; { tuser 2026-11-23T23:00:00Z "status?"; tanswer 2026-11-23T23:07:37Z '"Shall I work it off on my own or stay with you?"="On my own (Recommended)"'; } > "$f"
arec 2026-11-23T23:07:39Z sess-f true true "Shall I work it off on my own or stay with you?" > "$IC/.claude-state/intent-classifier.jsonl"
mode "model on, words not: the model alone never switches on (decision 2026-11-17)" "$f" "$IC" interactive
# The classifier decides FIRST whether a change is intended at all (operator 2026-11-24): talk ABOUT the mode switches nothing.
crec() { printf '{"at":"%s","session":"%s","mode":"hook","model":{"asks_open":false,"mode_change":%s,"mode_on":%s,"mode_off":%s,"correction":false}}\n' "$1" "$2" "$3" "$4" "$5"; }
f="$T/sess-g.jsonl"; { tuser 2026-11-24T05:28:39Z "you are in interactive mode now? it was autonomous, what made you switch?"; } > "$f"
crec 2026-11-24T05:28:43Z sess-g false true false > "$IC/.claude-state/intent-classifier.jsonl"
mode "a question about the mode: no change intended, mode_on is not applied" "$f" "$IC" interactive
f="$T/sess-h.jsonl"; { tuser 2026-11-24T05:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-11-24T05:31:46Z "the mode has not been autonomous since then, analyse that properly"; } > "$f"
{ crec 2026-11-24T05:00:03Z sess-h true true false; crec 2026-11-24T05:31:49Z sess-h false false true; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "a report about the mode: no change intended, mode_off is not applied" "$f" "$IC" autonomous
f="$T/sess-i.jsonl"; { tuser 2026-11-24T05:00:00Z "work through the list autonomously"; asst "x"; tuser 2026-11-24T05:40:00Z "continue interactively"; } > "$f"
{ crec 2026-11-24T05:00:03Z sess-i true true false; crec 2026-11-24T05:40:03Z sess-i true false true; } > "$IC/.claude-state/intent-classifier.jsonl"
mode "an intended change is applied (control)" "$f" "$IC" interactive
# --why / --trace: the value comes with its history; the bare call stays one word.
got="$(node "$M" "$(native "$T/sess-i.jsonl")" "$(native "$IC")" --trace)"
[ "$(printf '%s\n' "$got" | wc -l | tr -d ' ')" = 3 ] && printf '%s' "$got" | grep -aq 'T05:40:00Z -> interactive by the operator.s prompt (read by model): "continue interactively"' \
  && ok "--trace lists both switches with time, reader and text" || bad "--trace: $got"
got="$(node "$M" "$(native "$T/sess-i.jsonl")" "$(native "$IC")" --why)"
printf '%s' "$got" | grep -aq '^last switch: .* -> interactive .* (2 switch(es) in this session' && ok "--why names the last switch and the count" || bad "--why: $got"

# A matched answer record that does not read mode_on vetoes the words' on at the mode question (review of #654, Windows
# instance 2026-11-27: "Autonomous (Recommended)" with a record mode_on:false read autonomous). Cwd with a space.
ICS="$T/int sp"; mkdir -p "$ICS/.claude-state"
f="$T/sess-j.jsonl"; { tuser 2026-11-27T10:00:00Z "status?"; oanswer t5 2026-11-27T10:05:00Z "$MQ" '["Autonomous (Recommended)", "Stay interactive"]' "Autonomous (Recommended)"; } > "$f"
arec 2026-11-27T10:05:02Z sess-j false false "$MQ" > "$ICS/.claude-state/intent-classifier.jsonl"
mode "mode question, option names autonomous, record mode_change:false mode_on:false: no switch on" "$f" "$ICS" interactive
arec 2026-11-27T10:05:02Z sess-j true false "$MQ" > "$ICS/.claude-state/intent-classifier.jsonl"
mode "mode question, option names autonomous, record mode_change:true mode_on:false: no switch on" "$f" "$ICS" interactive
arec 2026-11-27T10:05:02Z sess-j true true "$MQ" > "$ICS/.claude-state/intent-classifier.jsonl"
mode "model and words agree on on: it switches on (control)" "$f" "$ICS" autonomous
: > "$ICS/.claude-state/intent-classifier.jsonl"
mode "no record: the chosen option decides (control)" "$f" "$ICS" autonomous

# --why ends with the value it explains (review of #654, Windows instance 2026-11-27): this session's close stamp
# after the order is a switch of its own; the bare value and the last switch agree.
CL2="$T/close2"; mkdir -p "$CL2/.claude-state"
f="$T/sess-k.jsonl"; { userAt "2026-01-01T10:00:00Z" "work through the list autonomously"; asst "x"; } > "$f"
printf 'sess-k\n- close\n' > "$CL2/.claude-state/session-close.stamp"
got="$(node "$M" "$(native "$f")" "$(native "$CL2")" --why)"
[ "$(printf '%s\n' "$got" | head -1)" = interactive ] && printf '%s' "$got" | grep -aq "^last switch: .* -> interactive by this session's close (read by close stamp)" \
  && ok "--why after the close: the close is the last switch, same verdict as the value" || bad "--why after close: $got"
got="$(node "$M" "$(native "$f")" "$(native "$CL2")" --trace)"
case "$(printf '%s\n' "$got" | tail -1)" in *" -> interactive by this session's close "*) ok "--trace after the close ends with the close";; *) bad "--trace after close: $got";; esac
# The ask window: since #672 a question answered in the asking turn leaves the mode standing (operator 2026-11-25: all
# questions first, then the closing mode question decides); --why must end with the value either way (#654's case,
# adapted when #654's head bf1100f was merged into #672).
f="$T/aw1.jsonl"; { userAt "2026-01-01T10:00:00Z" "autonomous, please"; userAt "2026-01-01T10:10:00Z" "anything open for me?"; answer '"Release now?"="Yes"'; } > "$f"
got="$(node "$M" "$(native "$f")" "$(native "$NONE")" --why)"
[ "$(printf '%s\n' "$got" | head -1)" = autonomous ] && printf '%s' "$got" | grep -aq '^last switch: .* -> autonomous ' \
  && ok "--why after a question answered in the ask window ends like the value (the mode stands, #672)" || bad "--why ask window: $got"

# 2026-11-23, macOS instance: `autonomous-mode.cjs status` printed the start state as if measured.
mkdir -p "$T/a-folder.jsonl"   # a folder of that name is no transcript (review of #1255)
for miss in status "$(native "$T/not-there.jsonl")" "$(native "$T/a-folder.jsonl")" ""; do
  got="$(node "$M" "$miss" "$(native "$NONE")" 2>&1)"; rc=$?
  { [ "$rc" = 2 ] && printf '%s' "$got" | grep -aq 'not measured' && ! printf '%s\n' "$got" | grep -aqxE 'autonomous|interactive'; } \
    && ok "no transcript at '${miss##*/}': no verdict, exit 2" || bad "missing transcript '$miss': rc=$rc $got"
done

# Release review 2.1.13 (Windows instance, finding on #728): a presence word ("I'm back", "ask me now") cancelled the off-word of
# the SAME prompt, so the operator's switch OFF was dropped and the run stayed autonomous. Presence opens the window and
# switches nothing ON - it never cancels an off. Each case is the order, then the second prompt.
f="$T/pr1.jsonl"; { user "work through the open points autonomously"; user "stop the autonomous mode, normal mode again"; } > "$f"
mode "control: an off-word alone ends the run" "$f" "$NONE" interactive
f="$T/pr2.jsonl"; { user "work through the open points autonomously"; user "I'm back, stop the autonomous mode, normal mode again"; } > "$f"
mode "a presence word does not cancel the off-word of the same prompt" "$f" "$NONE" interactive
f="$T/pr3.jsonl"; { user "work through the open points autonomously"; user "ask me now - stop the autonomous mode"; } > "$f"
mode "'ask me now' next to an off-word still ends the run" "$f" "$NONE" interactive
f="$T/pr4.jsonl"; { user "work through the open points autonomously"; user "I'm back"; } > "$f"
mode "control: a presence word alone switches nothing off (the run stays, its window opens)" "$f" "$NONE" window

# Every phrase the skills advertise, read by the patterns the core ships (coherence register 2026-12-17: the skill
# called a word the switch that only opens the mode-confirm question, and duration orders switch nothing at all). The
# phrases are taken from the skill texts, so a new one is read too. An order phrase that switches nothing must stand in
# the skill's "switches nothing (...)" list and nowhere else; a close phrase ends the run without a question.
CF="$T/cf"; mkdir -p "$CF/.claude/rules"; printf '%s\n' '{"mode_confirm": true}' > "$CF/.claude/rules/autonomous-patterns.json"
node -e '
const fs = require("fs"); const [helper, skills, tmp, cf, none] = process.argv.slice(1); const M = require(helper);
const out = (good, s) => console.log((good ? "ok\t" : "bad\t") + s);
const fold = (s) => s.replace(/\s+/g, " ");
const quoted = (s) => [...String(s).matchAll(/"([^"]+)"/g)].map((m) => m[1]);
const skill = (n) => fs.readFileSync(`${skills}/${n}/SKILL.md`, "utf8");
const desc = (t) => t.match(/^description: (.*)$/m)[1];
const read = (prompts, cwd) => {
  const f = `${tmp}/phrase.jsonl`;
  fs.writeFileSync(f, prompts.map((p) => JSON.stringify({ type: "user", message: { role: "user", content: p } })).join("\n") + "\n");
  return { auto: M.autonomousMode(f, cwd), pending: M.confirmPending(f, cwd) };
};
delete process.env.MODE_READING;
const run = skill("autonomous-run");
const orders = [...desc(run).matchAll(/" \/ "([^"]+)"/g)].map((m) => m[1]);
const words = quoted((run.match(/\*\*List run\*\*[^(]*\(([^)]*)\)/) || [])[1]);
const silent = quoted(fold((run.match(/switches nothing \(([^)]*)\)/) || [])[1] || ""));
out(orders.length >= 3 && words.length >= 3, `${orders.length} order phrases and ${words.length} list-run words read from the skill`);
for (const p of [...orders, ...words]) {
  const on = read([p], none).auto;
  if (!on) { out(silent.includes(p), `order phrase that switches nothing is named so in the skill: ${p}`); continue; }
  const c = read([p], cf);
  out(!c.auto && c.pending && c.pending.direction === "autonomous", `switches, and with mode_confirm only opens the question: ${p}`);
}
for (const p of silent) out(orders.includes(p) && !read([p], none).auto, `named as switching nothing, and it does not: ${p}`);
for (const p of words) out(read([p], none).auto, `list-run word switches with the core patterns alone: ${p}`);
out(/mode_confirm/.test(run) && /on_patterns/.test(run), "the run skill names mode_confirm and the instance patterns");
const close = skill("session-close"); const [other, english] = desc(close).split("English equivalents");
const ends = (p) => !read(["work through the list autonomously", p], none).auto && !read(["work through the list autonomously", p], cf).pending;
const eng = quoted(english);
out(eng.length >= 6, `${eng.length} English close phrases read from the skill`);
for (const p of eng) out(ends(p), `close phrase ends the run without a question: ${p}`);
const left = quoted(other).filter((p) => !ends(p));
out(left.length > 0 && /`close_patterns`/.test(close), `${left.length} close phrases need instance data, and the close skill names close_patterns`);
' "$(native "$M")" "$(native "${SKILLS_DIR:-$_D/../skills}")" "$(native "$T")" "$(native "$CF")" "$(native "$NONE")" > "$T/phrases.txt" 2>&1 || bad "phrase reader: $(tail -3 "$T/phrases.txt")"
while IFS="$(printf '\t')" read -r verdict what; do
  case "$verdict" in ok) ok "$what";; bad) bad "$what";; esac
done < "$T/phrases.txt"
[ -s "$T/phrases.txt" ] || bad "no phrase was read"

echo
[ "$fail" -eq 0 ] && echo "autonomous-mode fixtures: ALL passed" || { echo "autonomous-mode fixtures: FAILURE"; exit 1; }
