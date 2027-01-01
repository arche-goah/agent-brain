#!/usr/bin/env bash
# Fixture for the mode-confirm question (operator order 2026-11-25): a mode word never switches by itself - it waits for
# the answer to a question-tool question with header "mode-confirm" (helpers/autonomous-mode.cjs), the work is held until
# that question is asked (helpers/mode-confirm.cjs pre, via autonomous-gate.cjs), and a turn end with it unasked is held
# once (mode-confirm.cjs stop). Each case has its control.
# Usage: bash scripts/test-mode-confirm.sh   (exit 0 = pass)
set -u
unset MODE_READING
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
_D="$(cd "$(dirname "$0")" && pwd)"
M="$_D/../helpers/autonomous-mode.cjs"
C="$_D/../helpers/mode-confirm.cjs"
AG="$_D/../helpers/autonomous-gate.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
# confirm <id> <header> <answer> <opt1> <opt2> [opt3]: a question-tool call with the options and its answered result
confirm() {
  local id="$1" hdr="$2" ans="$3"; shift 3
  local opts=""; for o in "$@"; do opts="$opts${opts:+,}{\"label\":$(js "$o"),\"description\":\"x\"}"; done
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":"Mode?","header":"%s","multiSelect":false,"options":[%s]}]}}]}}\n' "$id" "$hdr" "$opts"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$id" "$(js "Your questions have been answered: \"Mode?\"=\"$ans\". You can now continue")"
}
rejected() {
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"a"},{"label":"b"}]}]}}]}}\n' "$1"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":true,"content":"The user doesn'"'"'t want to proceed with this tool use."}]}}\n' "$1"
}
EN="$T/en"; mkdir -p "$EN/.claude/rules"
printf '%s\n' '{"mode_confirm": true}' > "$EN/.claude/rules/autonomous-patterns.json"
mode() { local got; got="$(node "$M" "$(native "$2")" "$(native "$EN")")"; [ "$got" = "$3" ] && ok "$1: $3" || bad "$1: expected $3, got $got"; }
pend() { local got; got="$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p?p.direction:"none")' "$(native "$M")" "$(native "$2")" "$(native "$EN")")"
  [ "$got" = "$3" ] && ok "$1: pending $3" || bad "$1: expected pending $3, got $got"; }

# A typed skill (measured 2026-12-21, macOS instance: `/doctor prompt-audit`): two records, the command and the skill's text.
typed() { # <name> <arguments> <skill text> [promptId of the text]
  printf '{"type":"user","uuid":"c1","promptId":"p1","origin":{"kind":"human"},"message":{"role":"user","content":%s}}\n' "$(js "<command-message>$1</command-message>
<command-name>/$1</command-name>
<command-args>$2</command-args>")"
  printf '{"type":"user","uuid":"c2","promptId":"%s","isMeta":true,"invokedSkill":{"name":"%s"},"message":{"role":"user","content":[{"type":"text","text":%s}]}}\n' "${4:-p1}" "$1" "$(js "$3")"; }
BODY="Base directory for this skill: /x

Work through the list autonomously."
f="$T/sk1.jsonl"; { user "hello"; typed doctor prompt-audit "$BODY"; } > "$f"
pend "a typed skill's own text opens no mode question" "$f" none
f="$T/sk2.jsonl"; { user "hello"; typed doctor prompt-audit "Work through the list autonomously."; } > "$f"
pend "... nor a text without the opening line" "$f" none
# a built-in command (`/insights`, the same day): no arguments frame, a text that opens with neither line nor name
f="$T/sk2b.jsonl"; { user "hello"
  printf '{"type":"user","uuid":"c1","promptId":"p1","message":{"role":"user","content":"<command-message>insights</command-message>\\n<command-name>/insights</command-name>"}}\n'
  printf '{"type":"user","uuid":"c2","parentUuid":"c1","promptId":"p1","isMeta":true,"invokedSkill":{"name":"insights"},"message":{"role":"user","content":[{"type":"text","text":"The user just ran /insights. Suggestion: let it work through the list autonomously."}]}}\n'
} > "$f"
pend "a built-in command's text opens no mode question" "$f" none
f="$T/sk3.jsonl"; { user "hello"; typed loop "work through the list autonomously" "$BODY"; } > "$f"
pend "the arguments typed with it are the operator's words" "$f" autonomous
said() { node -e 'process.stdout.write(require(process.argv[1]).operatorMessages(process.argv[2]).map((m)=>m.s).join("|"))' "$(native "$_D/../helpers/autonomous-idle-gate.cjs")" "$(native "$1")"; }
[ "$(said "$T/sk2b.jsonl")" = "hello|/insights" ] && [ "$(said "$T/sk3.jsonl")" = "hello|/loop work through the list autonomously" ] \
  && ok "the idle gate's reader takes the command as the operator's message, not the skill's text" || bad "operatorMessages: $(said "$T/sk2b.jsonl") / $(said "$T/sk3.jsonl")"
f="$T/sk4.jsonl"; { user "hello"; typed loop "work through the list autonomously" "$BODY" p9; } > "$f"
pend "a command of another prompt is not this skill's (control)" "$f" none
f="$T/sk5.jsonl"; { user "hello"; user "work through the list autonomously"; } > "$f"
pend "the same words typed as a prompt open it (control)" "$f" autonomous

f="$T/1.jsonl"; { user "work through the list autonomously"; asst "x"; } > "$f"
mode "an on-word alone switches nothing" "$f" interactive
pend "an on-word alone leaves the question pending" "$f" autonomous
[ "$(MODE_READING=words node "$M" "$(native "$f")" "$(native "$EN")")" = autonomous ] && ok "control: the words read it as an order" || bad "control: the words no longer read the order"
f="$T/2.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "The open list" "This prompt's work" "The open list" "Stay interactive"; } > "$f"
mode "the answer naming a scope switches it on" "$f" autonomous
pend "the answer ends the wait" "$f" none
f="$T/3.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "Stay interactive" "The open list" "Stay interactive"; } > "$f"
mode "the last option (stay interactive) keeps it interactive" "$f" interactive
f="$T/4.jsonl"; { user "work through the list autonomously"; confirm c1 other "The open list" "The open list" "Stay interactive"; } > "$f"
mode "control: the same answer under another header is no mode-confirm answer" "$f" interactive
f="$T/5.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "hm, not sure" "The open list" "Stay interactive"; } > "$f"
mode "a free-text answer that orders nothing stays interactive" "$f" interactive
f="$T/6.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "The open list" "The open list" "Stay interactive"; asst "x"; user "back to normal mode"; } > "$f"
mode "an off-word in a run switches nothing by itself" "$f" autonomous
pend "the off-word leaves 'continue interactively?' pending" "$f" interactive
f="$T/7.jsonl"; { cat "$T/6.jsonl"; confirm c2 mode-confirm "Continue interactively" "Continue interactively" "Stay autonomous"; } > "$f"
mode "the answer to 'continue interactively?' ends the run" "$f" interactive
f="$T/8.jsonl"; { cat "$T/6.jsonl"; confirm c2 mode-confirm "Stay autonomous" "Continue interactively" "Stay autonomous"; } > "$f"
mode "'stay autonomous' keeps the run" "$f" autonomous
# the operator 2026-11-26: the mode the words name comes FIRST - towards interactive the old order (interactive last)
# no longer reads interactive by its position - answered with the interactive label it still ends the run
f="$T/8b.jsonl"; { cat "$T/6.jsonl"; confirm c2 mode-confirm "Continue interactively" "Stay autonomous" "Continue interactively"; } > "$f"
mode "towards interactive, the old order answered with its interactive label still ends the run (an off-word in the label)" "$f" interactive
# Windows review of #672, round two (2026-11-27), finding 2: an answer given under the old order is read by the order it
# was asked with - a run kept by "Stay autonomous" is not re-read as interactive after the update
f="$T/8c.jsonl"; { cat "$T/6.jsonl"; confirm c2 mode-confirm "Stay autonomous" "Stay autonomous" "Continue interactively"; } > "$f"
mode "towards interactive, the old order answered 'Stay autonomous' keeps the run (read by the order it was asked with)" "$f" autonomous
# Windows review of #672, round two, finding 1: the interactive slot is the one at ASK time. One call, run autonomous, no
# word waiting: an earlier answer of the same call carries an off-word, the mode-confirm question was asked with
# interactive LAST and answered with the scope option.
two() { # two <id> <answer1> <answer2> <opt1> <opt2>: one call, an ordinary question then a mode-confirm question
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":"Which PR first?","header":"PR","options":[{"label":"a"},{"label":"b"}]},{"question":"Mode?","header":"mode-confirm","options":[{"label":%s},{"label":%s}]}]}}]}}\n' "$1" "$(js "$4")" "$(js "$5")"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "Your questions have been answered: \"Which PR first?\"=\"$2\", \"Mode?\"=\"$3\". You can now continue")"
}
f="$T/8d.jsonl"; { cat "$T/2.jsonl"; asst "x"; user "go on"; two c3 "a, and back to normal mode" "Continue autonomously (the open list)" "Continue autonomously (the open list)" "Stay interactive"; } > "$f"
mode "an off-word in an earlier answer of the same call does not move the interactive slot (asked LAST, scope answered)" "$f" autonomous
f="$T/8e.jsonl"; { cat "$T/2.jsonl"; asst "x"; user "go on"; two c3 "a, and back to normal mode" "Stay interactive" "Continue autonomously (the open list)" "Stay interactive"; } > "$f"
mode "control: the same call answered 'Stay interactive' ends the run" "$f" interactive
f="$T/9.jsonl"; { user "work through the list autonomously"; rejected c1; } > "$f"
mode "a rejected mode-confirm question switches nothing" "$f" interactive
pend "a rejected mode-confirm question ends the wait" "$f" none
f="$T/10.jsonl"; { user "work through the list autonomously"; asst "x"; user "no wait - normal mode"; } > "$f"
pend "naming the mode in force cancels the wait" "$f" none
f="$T/11.jsonl"; { user "work through the list autonomously"; asst "x"; user "and also check the build"; } > "$f"
pend "a later prompt without a mode word keeps the wait" "$f" autonomous

# #654 inside #672 (merged 2026-11-26): with mode_confirm ON the two readers hold together. A mode question without the
# mode-confirm header (the agent's "shall I work through it autonomously or stay interactive?") still switches by the
# answer that NAMES the mode (#654 cause 1), and an on-word in the answer to ANOTHER question opens the wait, it does
# not switch (#672).
modeq() { # modeq <id> <question> <answer>: a question-tool call without the mode-confirm header and its answer
  # (the options are real labels: since #654 bf1100f only a CHOSEN option names the mode, never free text)
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"Mode","options":[{"label":"Autonomous, go on (Recommended)"},{"label":"Stay interactive"}]}]}}]}}\n' "$1" "$(js "$2")"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "Your questions have been answered: \"$2\"=\"$3\". You can now continue")"
}
f="$T/12.jsonl"; { user "anything open for me?"; modeq q1 "Shall I work through it autonomously or stay interactive?" "Autonomous, go on (Recommended)"; } > "$f"
mode "confirm on: the answer naming the autonomous mode to the mode question switches it on (#654)" "$f" autonomous
f="$T/12b.jsonl"; { user "anything open for me?"; modeq q1 "Shall I work through it autonomously or stay interactive?" "Stay interactive"; } > "$f"
mode "control: the interactive answer keeps it interactive" "$f" interactive
f="$T/13.jsonl"; { user "status?"; modeq q2 "How shall the PRs be opened?" "work through them autonomously, one PR each"; } > "$f"
mode "confirm on: an on-word in the answer to another question switches nothing" "$f" interactive
pend "confirm on: it leaves the mode-confirm question pending" "$f" autonomous

# A session close word is no mode switch (operator 2026-11-25): it ends the run at once, nothing pending
f="$T/14.jsonl"; { cat "$T/2.jsonl"; asst "x"; user "ok, close the session"; } > "$f"
mode "a close word in a run ends it at once" "$f" interactive
pend "a close word leaves no question pending" "$f" none
DEC="$T/de"; mkdir -p "$DEC/.claude/rules"
printf '%s\n' '{"on_patterns": ["\\bautonom (durch|weiter)\\b"], "off_patterns": ["\\bnormalmodus\\b"], "close_patterns": ["\\bbeende die session\\b"], "mode_confirm": true}' > "$DEC/.claude/rules/autonomous-patterns.json"
f="$T/14d.jsonl"; { user "arbeite die liste autonom durch"; confirm c1 mode-confirm "Die Liste" "Die Liste" "Weiter interaktiv"; asst "x"; user "beende die session"; } > "$f"
[ "$(node "$M" "$(native "$f")" "$(native "$DEC")")" = interactive ] && ok "an instance close word (close_patterns) ends it at once: interactive" || bad "the instance close word did not end the run"
f="$T/14e.jsonl"; { user "arbeite die liste autonom durch"; confirm c1 mode-confirm "Die Liste" "Die Liste" "Weiter interaktiv"; asst "x"; user "normalmodus bitte"; } > "$f"
[ "$(node "$M" "$(native "$f")" "$(native "$DEC")")" = autonomous ] && ok "control: an off-word (no close word) still waits for the question" || bad "control: the off-word switched by itself"
f="$T/14f.jsonl"; { user "status?"; asst "x"; user "close the session"; asst "y"; user "work through the list autonomously"; } > "$f"
pend "control: a mode word after a close still opens the question" "$f" autonomous

# pre / stop (state file under the fixture's .claude-state)
hook() { # $1 tool, $2 transcript, $3 session, [$4 tool_input json]
  local ti="${4:-}"; [ -n "$ti" ] || ti='{}'
  printf '{"tool_name":"%s","transcript_path":%s,"session_id":"%s","cwd":%s,"tool_input":%s}' "$1" "$(js "$(native "$2")")" "$3" "$(js "$(native "$EN")")" "$ti"
}
pre() { CLAUDE_PROJECT_DIR="$(native "$EN")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{const x=require(process.argv[1]).pre(JSON.parse(r));process.stdout.write(x?"held":"pass")})' "$(native "$C")"; }
f="$T/1.jsonl"
[ "$(hook Edit "$f" s1 | pre)" = held ] && ok "pre: an edit is held while the question is pending" || bad "pre: the edit passed"
[ "$(hook Edit "$f" s1 | pre)" = held ] && ok "pre: and held again (no free pass)" || bad "pre: the second edit passed"
[ "$(hook Read "$f" s1 | pre)" = pass ] && ok "pre: a read passes" || bad "pre: a read was held"
Q='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"a"},{"label":"Stay interactive"}]}]}'
[ "$(hook AskUserQuestion "$f" s1 "$Q" | pre)" = pass ] && ok "pre: the mode-confirm question passes" || bad "pre: the question was held"
Q1='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"a"}]}]}'
[ "$(hook AskUserQuestion "$f" s1 "$Q1" | pre)" = held ] && ok "pre: a mode-confirm question with one option is held" || bad "pre: one option passed"
# every mode switch takes the mode-confirm form, also "continue autonomously?" at the end of a dialog (2026-11-25)
QL='{"questions":[{"question":"Continue autonomously?","header":"Mode","options":[{"label":"Yes"},{"label":"No"}]}]}'
[ "$(hook AskUserQuestion "$T/2.jsonl" s9 "$QL" | pre)" = held ] && ok "pre: the old-form mode question is held" || bad "pre: the old-form mode question passed"
QH='{"questions":[{"question":"Continue autonomously?","header":"mode-confirm","options":[{"label":"Yes, the open list"},{"label":"Continue interactively"}]}]}'
[ "$(hook AskUserQuestion "$T/2.jsonl" s9 "$QH" | pre)" = pass ] && ok "pre: control - the same question as mode-confirm passes" || bad "pre: the mode-confirm form was held"
QO='{"questions":[{"question":"Release now?","header":"release","options":[{"label":"Yes"},{"label":"No"}]}]}'
[ "$(hook AskUserQuestion "$T/2.jsonl" s9 "$QO" | pre)" = pass ] && ok "pre: control - a question that is no mode question passes" || bad "pre: another question was held"
# The dialog (operator 2026-11-25): all questions and dialogs come, the mode stands, the closing mode-confirm decides.
wmode() { local got; got="$(node "$M" "$(native "$2")" "$(native "$EN")" --window)"; [ "$got" = "$3" ] && ok "$1: $3" || bad "$1: expected $3, got $got"; }
f="$T/12a.jsonl"; { cat "$T/2.jsonl"; asst "x"; user "anything open for me?"; confirm q1 release "Yes" "Yes" "No"; confirm q2 budget "No" "Yes" "No"; confirm q3 device "Later" "Now" "Later"; } > "$f"
wmode "a dialog: three answered questions leave the run and its window standing" "$f" window
f="$T/12.jsonl"; { cat "$T/12a.jsonl"; confirm c3 mode-confirm "Yes, the open list" "Yes, the open list" "Continue interactively"; } > "$f"
wmode "the closing mode-confirm answer 'autonomous' keeps the run, the window ends" "$f" autonomous
f="$T/12b.jsonl"; { cat "$T/12a.jsonl"; confirm c3 mode-confirm "Continue interactively" "Yes, the open list" "Continue interactively"; } > "$f"
wmode "the closing mode-confirm answer 'interactive' ends the run" "$f" interactive
f="$T/12c.jsonl"; { cat "$T/12a.jsonl"; asst "done"; peer() { printf '{"type":"user","origin":{"kind":"peer"},"message":{"role":"user","content":%s}}\n' "$(js "$1")"; }; peer "the build is done"; } > "$f"
wmode "control: a turn the operator did not open closes the window, the run stays" "$f" autonomous
grep -q 'mode-confirm' "$_D/../helpers/mode-owed.cjs" && ok "mode-owed: its holds name the mode-confirm form" || bad "mode-owed: no mode-confirm in its holds"
f="$T/2.jsonl"
[ "$(hook Edit "$f" s2 | pre)" = pass ] && ok "pre: control - after the answer the edit passes" || bad "pre: held after the answer"
# the cache: the transcript grows by an assistant record only - the pending state is reused; an answer moves it
g="$T/grow.jsonl"; cp "$T/1.jsonl" "$g"
hook Edit "$g" s3 | pre >/dev/null; asst "more work" >> "$g"
[ "$(hook Edit "$g" s3 | pre)" = held ] && ok "pre: cache - an assistant record keeps the hold" || bad "pre: cache lost the hold"
confirm c1 mode-confirm "The open list" "The open list" "Stay interactive" >> "$g"
[ "$(hook Edit "$g" s3 | pre)" = pass ] && ok "pre: cache - an appended answer releases it" || bad "pre: cache kept a stale hold"
# Windows review of #672 (2026-11-25), finding 1: a half-written answer line must not leave a stale hold
g="$T/half.jsonl"; cp "$T/1.jsonl" "$g"; confirm c1 mode-confirm "The open list" "The open list" "Stay interactive" > "$T/ans.txt"
hook Edit "$g" s11 | pre >/dev/null
head -n 1 "$T/ans.txt" >> "$g"; tail -n 1 "$T/ans.txt" | head -c 60 | tr -d '\n' >> "$g"
[ "$(hook Edit "$g" s11 | pre)" = held ] && ok "pre: a half-written answer line holds (not yet an answer)" || bad "pre: passed on half a line"
tail -n 1 "$T/ans.txt" | tail -c +61 >> "$g"
[ "$(hook Edit "$g" s11 | pre)" = pass ] && ok "pre: once the line is complete the hold is gone (no stale hold)" || bad "pre: stale hold after the line completed"
# finding 2: a free-text yes is no order
f="$T/13.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "yes, stay interactive" "The open list" "Continue interactively"; } > "$f"
mode "free text 'yes, stay interactive' stays interactive" "$f" interactive
f="$T/13b.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "Stay interactive please" "The open list" "Stay interactive"; } > "$f"
mode "free text naming the last option stays interactive" "$f" interactive
f="$T/13c.jsonl"; { user "work through the list autonomously"; confirm c1 mode-confirm "only the list, work through it autonomously" "The open list" "Continue interactively"; } > "$f"
mode "control: a free-text order switches on" "$f" autonomous
# 2026-12-10 (macOS instance; operator: "ja auch die antwort auf ask-fragen muss der klassifizierer lesen"): a FREE-TEXT
# answer to a mode-confirm question is read by the classifier's record of that answer; the word rule is the fallback.
# The exact pair (translated): "continue autonomously", then a scope with no on-word - its record said mode_on, the words kept interactive.
IC="$T/ic"; mkdir -p "$IC/.claude/rules" "$IC/.claude-state"; cp "$EN/.claude/rules/autonomous-patterns.json" "$IC/.claude/rules/"
QC="What shall I carry on with autonomously?"
tconfirm() { # <session-file> <ts> <answer>: the 2026-12-10 question, answered at ts
  printf '{"type":"user","timestamp":"2026-12-10T14:20:12Z","message":{"role":"user","content":"continue autonomously"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"k1","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"mode-confirm","multiSelect":false,"options":[{"label":"Collaboration watch + release (Recommended)"},{"label":"Collaboration watch only"},{"label":"Stay interactive"}]}]}}]}}\n' "$(js "$QC")"
  printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"k1","content":%s}]}}\n' "$2" "$(js "Your questions have been answered: \"$QC\"=\"$3\". You can now continue")"
}
arec() { printf '{"at":"%s","session":"%s","mode":"answer","model":{"asks_open":false,"mode_change":%s,"mode_on":%s,"mode_off":%s},"prompt":%s}\n' "$1" "$2" "$3" "$4" "$5" "$(js "Question: $QC")"; }
f="$T/mc1.jsonl"; tconfirm "$f" 2026-12-10T14:26:19Z "from now on only the main session's orders. only the main session does the watch" > "$f"
arec 2026-12-10T14:26:26Z mc1 true true false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = autonomous ] && ok "the 2026-12-10 pair ends autonomous (record decides)" || bad "the 2026-12-10 pair: expected autonomous, got $got"
got="$(node "$M" "$(native "$f")" "$(native "$EN")")"; [ "$got" = interactive ] && ok "the same answer without a record: the words decide as before (interactive)" || bad "no record: expected interactive, got $got"
f="$T/mc2.jsonl"; tconfirm "$f" 2026-12-10T14:26:19Z "hm, not sure" > "$f"
arec 2026-12-10T14:26:26Z mc2 false false false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = interactive ] && ok "free text the record reads as no order stays interactive (control)" || bad "hesitation: expected interactive, got $got"
f="$T/mc3.jsonl"; tconfirm "$f" 2026-12-10T14:26:19Z "rather stay interactive" > "$f"
arec 2026-12-10T14:26:26Z mc3 true true false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = interactive ] && ok "free text naming interactive stays interactive even against a mode_on record (control)" || bad "rather stay interactive: expected interactive, got $got"
f="$T/mc4.jsonl"; tconfirm "$f" 2026-12-10T14:26:19Z "Stay interactive" > "$f"
arec 2026-12-10T14:26:26Z mc4 true true false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = interactive ] && ok "the chosen interactive option is read by position, not by a record (control)" || bad "option: expected interactive, got $got"
f="$T/mc5.jsonl"; tconfirm "$f" 2026-12-10T14:26:19Z "only the main session's orders" > "$f"
arec 2026-12-10T14:26:26Z mc5 false false false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = interactive ] && ok "a record that says no change keeps interactive (the record decides both ways)" || bad "record no: expected interactive, got $got"
# Release review 2.1.13 (Windows instance, finding on #949): an OLDER answer's record switched a later free-text answer on.
# An `answer` record keeps the QUESTION as its prompt, intentFor reaches 30 min back, and the classifier is async - in the
# window where the answer's own record is not written yet, round 1's record (18.5 min old) was taken for round 3's
# hesitation. Three rounds of the same question; only round 1 has a record; round 3 must stay interactive (its words).
f="$T/mc6.jsonl"; {
  tconfirm "$f" 2026-12-10T14:26:19Z "from now on only the main session's orders. only the main session does the watch"
  printf '{"type":"user","timestamp":"2026-12-10T14:30:00Z","message":{"role":"user","content":"stop, continue interactively"}}\n'
  printf '{"type":"user","timestamp":"2026-12-10T14:40:00Z","message":{"role":"user","content":"continue autonomously"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"k2","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"mode-confirm","multiSelect":false,"options":[{"label":"Collaboration watch + release (Recommended)"},{"label":"Collaboration watch only"},{"label":"Stay interactive"}]}]}}]}}\n' "$(js "$QC")"
  printf '{"type":"user","timestamp":"2026-12-10T14:45:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"k2","content":%s}]}}\n' "$(js "Your questions have been answered: \"$QC\"=\"hm, wait a moment\". You can now continue")"
} > "$f"
arec 2026-12-10T14:26:26Z mc6 true true false > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$f")" "$(native "$IC")")"; [ "$got" = interactive ] && ok "a free-text answer without a record of its own is not switched on by an older answer's record" || bad "round 3 on round 1's record: expected interactive, got $got"
# the control: the same round-3 answer WITH its own record (written 7 s after it) is read by it, as in the 2026-12-10 pair
{ cat "$f"; } > "$T/mc7.jsonl"
{ arec 2026-12-10T14:26:26Z mc7 true true false; arec 2026-12-10T14:45:07Z mc7 true true false; } > "$IC/.claude-state/intent-classifier.jsonl"
got="$(node "$M" "$(native "$T/mc7.jsonl")" "$(native "$IC")")"; [ "$got" = autonomous ] && ok "control: its own record (7 s later) still decides" || bad "own record: expected autonomous, got $got"
# 2026-12-17, macOS instance: a mode word in the SECOND answer of a dialog, no order - its record lands seconds after it
two17() {
  printf '{"type":"user","timestamp":"2026-12-17T20:00:00Z","message":{"role":"user","content":"go on"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"d1","name":"AskUserQuestion","input":{"questions":[{"question":"Delete the old folder?","header":"a","options":[{"label":"Yes"},{"label":"No"}]},{"question":"Keep the context check?","header":"b","options":[{"label":"Yes"},{"label":"No"}]}]}}]}}\n'
  printf '{"type":"user","timestamp":"2026-12-17T20:01:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"d1","content":%s}]}}\n' "$(js 'Your questions have been answered: "Delete the old folder?"="Yes", "Keep the context check?"="keep it; work on autonomously is what I say when I want it". You can now continue')"
}
rec17() { printf '{"at":"2026-12-17T20:01:04Z","session":"d17","mode":"answer","model":{"mode_change":%s,"mode_on":%s,"mode_off":false},"prompt":%s}\n' "$2" "$2" "$(js "Question: $1")"; }
held17() { printf '{"tool_name":"Bash","transcript_path":%s,"session_id":"d17","cwd":%s}' "$(js "$(native "$T/d17.jsonl")")" "$(js "$(native "$IC")")" \
  | CLAUDE_PROJECT_DIR="$(native "$IC")" node -e 'let d="";process.stdin.on("data",(c)=>{d+=c});process.stdin.on("end",()=>process.stdout.write(require(process.argv[1]).pre(JSON.parse(d))?"held":"free"))' "$(native "$C")"; }
two17 > "$T/d17.jsonl"; rm -f "$IC/.claude-state/mode-confirm.json"
rec17 "Delete the old folder?" false > "$IC/.claude-state/intent-classifier.jsonl"
[ "$(held17)" = held ] && ok "a mode word in a later answer without its record: the words hold" || bad "later answer, no record: not held"
rec17 "Keep the context check?" false >> "$IC/.claude-state/intent-classifier.jsonl"
[ "$(held17)" = free ] && ok "its record lands and reads no mode change: the hold ends without a new prompt" || bad "later answer, its record says no: still held"
rm -f "$IC/.claude-state/mode-confirm.json"
{ rec17 "Delete the old folder?" false; rec17 "Keep the context check?" true; } > "$IC/.claude-state/intent-classifier.jsonl"
[ "$(held17)" = held ] && ok "control: its record reads an order - the question is asked" || bad "later answer, its record says yes: not held"
# finding 3: a misordered option list is held at ask time
QM='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"Stay interactive"},{"label":"The open list"}]}]}'
[ "$(hook AskUserQuestion "$T/1.jsonl" s12 "$QM" | pre)" = held ] && ok "pre: the interactive option first is held" || bad "pre: a misordered list passed"
QM2='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"Stay autonomous"},{"label":"Continue interactively"}]}]}'
[ "$(hook AskUserQuestion "$T/6.jsonl" s12 "$QM2" | pre)" = held ] && ok "pre: towards interactive, the interactive option last is held" || bad "pre: interactive last passed"
QM3='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"Continue interactively"},{"label":"Stay autonomous"}]}]}'
[ "$(hook AskUserQuestion "$T/6.jsonl" s12 "$QM3" | pre)" = pass ] && ok "pre: control - towards interactive, the interactive option first passes" || bad "pre: the right order was held"
# through the gate itself
out="$(hook Edit "$T/1.jsonl" s4 | CLAUDE_PROJECT_DIR="$(native "$EN")" node "$AG")"
[[ "$out" == *MODE-CONFIRM* && "$out" == *"no extra rights"* ]] && ok "gate: the hold names the question and the explanation" || bad "gate: no MODE-CONFIRM hold: $out"
f="$T/6.jsonl"; out="$(hook AskUserQuestion "$f" s5 "$QM3" | CLAUDE_PROJECT_DIR="$(native "$EN")" node "$AG")"
[ -z "$out" ] && ok "gate: in an autonomous run the mode-confirm question is not refused" || bad "gate: refused it: $out"
Q2='{"questions":[{"question":"Release now?","header":"release","options":[{"label":"a"},{"label":"b"}]}]}'
out="$(hook AskUserQuestion "$T/2.jsonl" s6 "$Q2" | CLAUDE_PROJECT_DIR="$(native "$EN")" node "$AG")"
[[ "$out" == *AUTONOMOUS-GATE* ]] && ok "gate: control - another question in the run is still refused" || bad "gate: another question passed: $out"
# stop
st() { printf '{"transcript_path":%s,"session_id":"%s","cwd":%s}' "$(js "$(native "$1")")" "$2" "$(js "$(native "$EN")")" | CLAUDE_PROJECT_DIR="$(native "$EN")" node "$C" stop; }
[ -n "$(st "$T/1.jsonl" s7)" ] && ok "stop: a turn end with the question unasked is held" || bad "stop: not held"
[ -z "$(st "$T/1.jsonl" s7)" ] && ok "stop: once per mode word" || bad "stop: held twice"
[ -z "$(st "$T/2.jsonl" s8)" ] && ok "stop: control - answered, no hold" || bad "stop: held after the answer"

# Two incidents of 2026-11-25 (macOS instance, one session, the operator's own words and the options as asked), with an
# instance's own on/off words. Both read wrong on origin/main (checked with its helpers in a separate folder).
DE="$T/de2"; mkdir -p "$DE/.claude/rules"
printf '%s\n' '{"on_patterns": ["\\bautonom\\b"], "off_patterns": ["\\binteraktiv\\b"], "mode_confirm": true}' > "$DE/.claude/rules/autonomous-patterns.json"
dmode() { local got; got="$(node "$M" "$(native "$2")" "$(native "$DE")")"; [ "$got" = "$3" ] && ok "$1: $3" || bad "$1: expected $3, got $got"; }
dpend() { local got; got="$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p?p.direction:"none")' "$(native "$M")" "$(native "$2")" "$(native "$DE")")"
  [ "$got" = "$3" ] && ok "$1: pending $3" || bad "$1: expected pending $3, got $got"; }
# 1) an on-word, then the mode-confirm answer is a listed option that does not repeat the word: the run is on
f="$T/i1.jsonl"; { user "weiter autonom"; confirm i1 mode-confirm "Watch + PRs + eigene Punkte (Recommended)" "Watch + PRs + eigene Punkte (Recommended)" "Nur Watch + PRs" "weiter interaktiv"; } > "$f"
dmode "incident 1: a listed scope option without the on-word switches the run on" "$f" autonomous
f="$T/i1c.jsonl"; { user "weiter autonom"; confirm i1 mode-confirm "weiter interaktiv" "Watch + PRs + eigene Punkte (Recommended)" "Nur Watch + PRs" "weiter interaktiv"; } > "$f"
dmode "incident 1, control: the last option keeps it interactive" "$f" interactive
# 2) interactive again after a confirmed switch back, then an on-word: nothing switches, and the mode-confirm question
# is let through (the old reading switched at once, then AUTONOMOUS-GATE refused the very question that confirms it)
f="$T/i2.jsonl"; { cat "$T/i1.jsonl"; asst "x"; user "noch mal interaktiv bitte"; confirm i2 mode-confirm "weiter interaktiv" "weiter interaktiv" "autonom bleiben"; asst "x"; user "noch mal test: ab jetzt bitte autonom"; } > "$f"
dmode "incident 2: back to interactive by the confirmed answer" "$T/i2.jsonl" interactive
dpend "incident 2: the on-word waits for its question" "$f" autonomous
[ "$(MODE_READING=words node "$M" "$(native "$f")" "$(native "$DE")")" = autonomous ] && ok "incident 2, control: the word reading switches at once" || bad "incident 2, control: the word reading did not switch"
QI='{"questions":[{"question":"Mode?","header":"mode-confirm","options":[{"label":"autonom: Watch + PRs + eigene Punkte (Recommended)"},{"label":"autonom: nur Watch + PRs"},{"label":"weiter interaktiv"}]}]}'
out="$(hook AskUserQuestion "$f" s20 "$QI" | CLAUDE_PROJECT_DIR="$(native "$DE")" node "$AG")"
[ -z "$out" ] && ok "incident 2: the mode-confirm question passes the gate" || bad "incident 2: the gate refused it: $out"
out="$(hook Edit "$f" s20 | CLAUDE_PROJECT_DIR="$(native "$DE")" node "$AG")"
[[ "$out" == *MODE-CONFIRM* ]] && ok "incident 2, control: an edit is held until it is asked" || bad "incident 2, control: the edit passed: $out"
# The answer is found by the question as asked: a `"` inside the question (the operator quoted) read as REJECTED before,
# and the run stayed autonomous (measured 2026-11-25 on the same session, when the reader re-read its history).
qq() { # a mode-confirm question whose text quotes the operator, answered with the first option (towards interactive)
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"mode-confirm","options":[{"label":"weiter interaktiv"},{"label":"autonom bleiben"}]}]}}]}}\n' "$1" "$(js 'Weiter interaktiv? Zu deinem "was soll das?": was hat gestoert?')"
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js 'Your questions have been answered: "Weiter interaktiv? Zu deinem "was soll das?": was hat gestoert?"="weiter interaktiv". You can now continue')"
}
f="$T/q1.jsonl"; { cat "$T/i1.jsonl"; asst "x"; user "noch mal interaktiv bitte"; qq q1; } > "$f"
dmode "a quote in the question: its answer still decides" "$f" interactive
dpend "a quote in the question: the wait ends" "$f" none

# An asking prompt that also orders the run, outside a run (macOS instance 2026-11-28, typed mid-turn, the operator's
# language translated): the classifier read asks_open and no mode change, so neither a window nor a pending question
# came, and the work ran on without the questions. The on-word opens the mode-confirm question; the answer decides.
AQ="$T/aq"; mkdir -p "$AQ/.claude/rules" "$AQ/.claude-state"
printf '%s\n' '{"mode_confirm": true}' > "$AQ/.claude/rules/autonomous-patterns.json"
tuser() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$1" "$(js "$2")"; }
tqueued() { printf '{"type":"attachment","timestamp":"%s","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$1" "$(js "$2")"; }
arec() { printf '{"at":"%s","session":"%s","mode":"hook","model":{"asks_open":true,"mode_change":false,"mode_on":false,"mode_off":false,"correction":false}}\n' "$1" "$2"; }
apend() { local got; got="$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p?p.direction:"none")' "$(native "$M")" "$(native "$2")" "$(native "$AQ")")"
  [ "$got" = "$3" ] && ok "$1: pending $3" || bad "$1: expected pending $3, got $got"; }
AQT='continue autonomously, unless there are questions that need me - then bring them'
f="$T/aq1.jsonl"; { tuser 2026-11-28T14:00:00Z "fix the parser"; asst "x"; tqueued 2026-11-28T14:29:09Z "$AQT"; } > "$f"
arec 2026-11-28T14:29:12Z aq1 > "$AQ/.claude-state/intent-classifier.jsonl"
apend "incident 2026-11-28: an asking prompt with an on-word, typed mid-turn, opens the question" "$f" autonomous
f="$T/aq2.jsonl"; { tuser 2026-11-28T14:00:00Z "fix the parser"; asst "x"; tuser 2026-11-28T14:29:09Z "$AQT"; } > "$f"
arec 2026-11-28T14:29:12Z aq2 > "$AQ/.claude-state/intent-classifier.jsonl"
apend "the same as a prompt of its own" "$f" autonomous
# Windows review of #672 (2026-11-28): the branch is decided by words alone, so a remark ABOUT the mode that asks for
# the open points opens it too. It therefore holds no call - only the turn end, once: the question still comes, a
# misread costs one dialog, never a held turn.
ahook() { printf '{"tool_name":"%s","transcript_path":%s,"session_id":"%s","cwd":%s,"tool_input":{}}' "$1" "$(js "$(native "$2")")" "$3" "$(js "$(native "$AQ")")"; }
apre() { CLAUDE_PROJECT_DIR="$(native "$AQ")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{const x=require(process.argv[1]).pre(JSON.parse(r));process.stdout.write(x?"held":"pass")})' "$(native "$C")"; }
ast() { printf '{"transcript_path":%s,"session_id":"%s","cwd":%s}' "$(js "$(native "$1")")" "$2" "$(js "$(native "$AQ")")" | CLAUDE_PROJECT_DIR="$(native "$AQ")" node "$C" stop; }
[ "$(ahook Edit "$f" aq2 | apre)" = pass ] && ok "asking prompt with an on-word: an edit is not held (turn end only)" || bad "asking prompt with an on-word: the edit was held"
[ -n "$(ast "$f" aq2)" ] && ok "asking prompt with an on-word: the turn end is held for the question" || bad "asking prompt with an on-word: the turn end passed"
[ -z "$(ast "$f" aq2)" ] && ok "asking prompt with an on-word: the turn end is held once" || bad "asking prompt with an on-word: held twice"
f="$T/aq5.jsonl"; { tuser 2026-11-28T14:00:00Z "fix the parser"; asst "x"; tuser 2026-11-28T14:29:09Z "you worked autonomously although I never ordered that. what is open for me?"; } > "$f"
arec 2026-11-28T14:29:12Z aq5 > "$AQ/.claude-state/intent-classifier.jsonl"
apend "a remark about the mode that asks for the open points opens the question too (words alone)" "$f" autonomous
[ "$(ahook Bash "$f" aq5 | apre)" = pass ] && ok "the remark about the mode holds no call" || bad "the remark about the mode held a call"
f="$T/aq3.jsonl"; { tuser 2026-11-28T14:00:00Z "fix the parser"; asst "x"; tqueued 2026-11-28T14:29:09Z "are there questions that need me? then bring them"; } > "$f"
arec 2026-11-28T14:29:12Z aq3 > "$AQ/.claude-state/intent-classifier.jsonl"
apend "control: an asking prompt without an on-word opens nothing" "$f" none
f="$T/aq4.jsonl"; { tuser 2026-11-28T14:00:00Z "fix the parser"; asst "x"; tqueued 2026-11-28T14:29:09Z "$AQT"; confirm a4 mode-confirm "This prompt's work" "This prompt's work" "Stay interactive"; } > "$f"
arec 2026-11-28T14:29:12Z aq4 > "$AQ/.claude-state/intent-classifier.jsonl"
apend "the answer ends the wait" "$f" none
[ "$(node "$M" "$(native "$f")" "$(native "$AQ")")" = autonomous ] && ok "the answer naming a scope switches it on" || bad "the answer did not switch"

# The instance switch `mode_confirm` (operator 2026-11-25: "provide both options"): missing or false = the direct
# switch of before - a brain that sets nothing sees no change. The close words and the ask window hold in both settings.
OFF="$T/off"; mkdir -p "$OFF/.claude/rules"
printf '%s\n' '{"on_patterns": ["\\bautonom\\b"], "off_patterns": ["\\binteraktiv\\b"]}' > "$OFF/.claude/rules/autonomous-patterns.json"
omode() { local got; got="$(node "$M" "$(native "$2")" "$(native "$OFF")")"; [ "$got" = "$3" ] && ok "$1: $3" || bad "$1: expected $3, got $got"; }
omode "switch off: an on-word switches at once" "$T/1.jsonl" autonomous
omode "switch off: incident 2's on-word switches at once" "$T/i2.jsonl" autonomous
[ "$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p?"yes":"none")' "$(native "$M")" "$(native "$T/1.jsonl")" "$(native "$OFF")")" = none ] && ok "switch off: nothing waits" || bad "switch off: a confirmation waits"
[ "$(hook Edit "$T/1.jsonl" s30 | CLAUDE_PROJECT_DIR="$(native "$OFF")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{const x=require(process.argv[1]).pre(JSON.parse(r));process.stdout.write(x?"held":"pass")})' "$(native "$C")")" = pass ] && ok "switch off: an edit is not held" || bad "switch off: an edit was held"
[ "$(hook AskUserQuestion "$T/2.jsonl" s30 "$QL" | CLAUDE_PROJECT_DIR="$(native "$OFF")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{const x=require(process.argv[1]).pre(JSON.parse(r));process.stdout.write(x?"held":"pass")})' "$(native "$C")")" = pass ] && ok "switch off: the old-form mode question passes" || bad "switch off: the old form was held"
[ -z "$(printf '{"transcript_path":%s,"session_id":"s31","cwd":%s}' "$(js "$(native "$T/1.jsonl")")" "$(js "$(native "$OFF")")" | CLAUDE_PROJECT_DIR="$(native "$OFF")" node "$C" stop)" ] && ok "switch off: the turn end is not held" || bad "switch off: the turn end was held"
f="$T/o1.jsonl"; { user "weiter autonom"; asst "x"; user "close the session"; } > "$f"
omode "switch off: a close word still ends the run at once" "$f" interactive
f="$T/o2.jsonl"; { cat "$T/12a.jsonl"; } > "$f"
[ "$(node "$M" "$(native "$f")" "$(native "$OFF")" --window)" = "$(node "$M" "$(native "$f")" "$(native "$EN")" --window)" ] && ok "switch off: the ask window reads as with the switch on" || bad "switch off: the ask window differs"

# An absence WITH an order switches at once, without the mode-confirm question (operator decision 2026-12-17, question
# tool: "Yes, start directly (Recommended)") - the operator who has left never answers it. The classifier's record decides
# (autonomous-mode.cjs awayOrder: absent + orders_task + mode_change + mode_on); no word list reads an absence.
AW="$T/aw"; mkdir -p "$AW/.claude/rules" "$AW/.claude-state"; cp "$EN/.claude/rules/autonomous-patterns.json" "$AW/.claude/rules/"
tuser() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$1" "$(js "$2")"; }
# prec <session> <at> <prompt> <mode_change> <mode_on> <absent> <orders_task>: the classifier's record of a prompt
prec() { printf '{"at":"%s","session":"%s","mode":"hook","model":{"asks_open":false,"mode_change":%s,"mode_on":%s,"mode_off":false,"orders_task":%s,"absent":%s},"prompt":%s}\n' "$2" "$1" "$4" "$5" "$7" "$6" "$(js "$3")"; }
amode() { local got; got="$(node "$M" "$(native "$2")" "$(native "$AW")")"; [ "$got" = "$3" ] && ok "$1: $3" || bad "$1: expected $3, got $got"; }
apend() { local got; got="$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p?p.direction:"none")' "$(native "$M")" "$(native "$2")" "$(native "$AW")")"
  [ "$got" = "$3" ] && ok "$1: pending $3" || bad "$1: expected pending $3, got $got"; }
P1="I'm away now, work through the open list"
tuser 2026-12-17T22:00:00Z "$P1" > "$T/aw1.jsonl"
prec aw1 2026-12-17T22:00:03Z "$P1" true true true true > "$AW/.claude-state/intent-classifier.jsonl"
amode "an absence with an order switches at once" "$T/aw1.jsonl" autonomous
apend "an absence with an order leaves no question waiting" "$T/aw1.jsonl" none
cp "$T/aw1.jsonl" "$T/aw1b.jsonl"
apend "control: the same words without a record of their own open the question" "$T/aw1b.jsonl" autonomous
P2="I'm away"
tuser 2026-12-17T22:10:00Z "$P2" > "$T/aw2.jsonl"
prec aw2 2026-12-17T22:10:03Z "$P2" true true true false > "$AW/.claude-state/intent-classifier.jsonl"
amode "an absence alone switches nothing, even read as a mode order" "$T/aw2.jsonl" interactive
apend "an absence alone keeps today's question" "$T/aw2.jsonl" autonomous
P3="if I want autonomous, I will say so"
tuser 2026-12-17T21:08:30Z "$P3" > "$T/aw3.jsonl"
prec aw3 2026-12-17T21:08:36Z "$P3" false false false false > "$AW/.claude-state/intent-classifier.jsonl"
amode "the 2026-12-17 sentence about autonomy switches nothing" "$T/aw3.jsonl" interactive
apend "the 2026-12-17 sentence opens no question" "$T/aw3.jsonl" none
prec aw3 2026-12-17T21:08:36Z "$P3" false true true true > "$AW/.claude-state/intent-classifier.jsonl"
amode "the 2026-12-17 sentence: a record that reads no mode change wins over absent/orders_task" "$T/aw3.jsonl" interactive
P4="work through the open list autonomously"
tuser 2026-12-17T22:20:00Z "$P4" > "$T/aw4.jsonl"
prec aw4 2026-12-17T22:20:03Z "$P4" true true false true > "$AW/.claude-state/intent-classifier.jsonl"
amode "an order without an absence switches nothing by itself" "$T/aw4.jsonl" interactive
apend "an order without an absence opens the question" "$T/aw4.jsonl" autonomous
# an answer to another question that says the operator leaves and orders the work
QA="Which item first?"
# qrec <question> <answer>: the prompt a classifier record of an answer keeps (intent-classifier.cjs answerTexts, 160 characters)
qrec() { node -e 'process.stdout.write(JSON.stringify(`Question: ${process.argv[1]}\nAnswer: ${process.argv[2]}`.slice(0,160)))' "$1" "$2"; }
{ tuser 2026-12-17T22:30:00Z "go on"
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w1","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"order","options":[{"label":"a"},{"label":"b"}]}]}}]}}\n' "$(js "$QA")"
  printf '{"type":"user","timestamp":"2026-12-17T22:31:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"w1","content":%s}]}}\n' "$(js "Your questions have been answered: \"$QA\"=\"a; going to bed now, work the rest of the list autonomously\". You can now continue")"
} > "$T/aw5.jsonl"
printf '{"at":"2026-12-17T22:31:03Z","session":"aw5","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":true},"prompt":%s}\n' "$(qrec "$QA" "a; going to bed now, work the rest of the list autonomously")" > "$AW/.claude-state/intent-classifier.jsonl"
amode "an answer with an absence and an order switches at once" "$T/aw5.jsonl" autonomous
printf '{"at":"2026-12-17T22:31:03Z","session":"aw5","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":false},"prompt":%s}\n' "$(qrec "$QA" "a; going to bed now, work the rest of the list autonomously")" > "$AW/.claude-state/intent-classifier.jsonl"
amode "control: the same answer without an absence only opens the question" "$T/aw5.jsonl" interactive
# words that ask for the opposite win over the record, and a paste beside the words keeps the question (second review of #1118)
P5="I'm away now, work through the open list, but back to normal mode"
tuser 2026-12-17T22:40:00Z "$P5" > "$T/aw10.jsonl"
prec aw10 2026-12-17T22:40:03Z "$P5" true true true true > "$AW/.claude-state/intent-classifier.jsonl"
amode "an off-word beside an absence with an order switches nothing" "$T/aw10.jsonl" interactive
{ printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w2","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"order","options":[{"label":"The list"},{"label":"Stay interactive"}]}]}}]}}\n' "$(js "$QA")"
  printf '{"type":"user","timestamp":"2026-12-17T22:41:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"w2","content":%s}]}}\n' "$(js "Your questions have been answered: \"$QA\"=\"Stay interactive\". You can now continue")"
} > "$T/aw11.jsonl"
printf '{"at":"2026-12-17T22:41:03Z","session":"aw11","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":true},"prompt":%s}\n' "$(qrec "$QA" "Stay interactive")" > "$AW/.claude-state/intent-classifier.jsonl"
amode "the chosen option 'Stay interactive' stays interactive against an absence record" "$T/aw11.jsonl" interactive
P6="$(printf '%s\n<pasted_content id="1">\nnotes of another day\n</pasted_content id="1">' "$P1")"
tuser 2026-12-17T22:50:00Z "$P6" > "$T/aw12.jsonl"
prec aw12 2026-12-17T22:50:03Z "$P6" true true true true > "$AW/.claude-state/intent-classifier.jsonl"
amode "an absence with an order beside a paste does not switch by itself" "$T/aw12.jsonl" interactive
apend "... it opens the question" "$T/aw12.jsonl" autonomous
# ... and the same guards stand in an ANSWER (third review of #1118): red with the helper of 8312766e
awans() { # <session> <answer>: an answer to QA whose own record reads an absence with an order
  { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w3","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"order","options":[{"label":"a"},{"label":"b"}]}]}}]}}\n' "$(js "$QA")"
    printf '{"type":"user","timestamp":"2026-12-17T22:52:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"w3","content":%s}]}}\n' "$(js "Your questions have been answered: \"$QA\"=\"$2\". You can now continue")"
  } > "$T/$1.jsonl"
  awrec "$1" "$2"; }
awrec() { printf '{"at":"2026-12-17T22:52:03Z","session":"%s","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":true},"prompt":%s}\n' "$1" "$(qrec "$QA" "$2")" > "$AW/.claude-state/intent-classifier.jsonl"; }
awans aw14 "a <pasted_content id=\"1\">I'm away now, work the list</pasted_content id=\"1\">"
amode "a paste inside an answer does not switch by itself" "$T/aw14.jsonl" interactive
awans aw15 "a; I'm away, work the rest. Close the session"
amode "a close word inside an answer wins over the absence" "$T/aw15.jsonl" interactive
awans aw16 "a; I'm away, work the rest of the list"
amode "control: the same answer without them switches" "$T/aw16.jsonl" autonomous
# one call, two answers: the answered mode-confirm question decides for the call, in either order
awtwo() { # <session> <first question json> <second question json> <answers text>
  { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w4","name":"AskUserQuestion","input":{"questions":[%s,%s]}}]}}\n' "$2" "$3"
    printf '{"type":"user","timestamp":"2026-12-17T22:52:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"w4","content":%s}]}}\n' "$(js "Your questions have been answered: $4. You can now continue")"
  } > "$T/$1.jsonl"
  awrec "$1" "a; I'm away, work on"; }
JM='{"question":"Mode?","header":"mode-confirm","options":[{"label":"The open list"},{"label":"Stay interactive"}]}'
JQ="{\"question\":$(js "$QA"),\"header\":\"order\",\"options\":[{\"label\":\"a\"},{\"label\":\"b\"}]}"
awtwo aw17 "$JM" "$JQ" "\"Mode?\"=\"Stay interactive\", \"$QA\"=\"a; I'm away, work on\""
amode "'Stay interactive' decides for its call against a later answer" "$T/aw17.jsonl" interactive
awtwo aw18 "$JQ" "$JM" "\"$QA\"=\"a; I'm away, work on\", \"Mode?\"=\"Stay interactive\""
amode "... and against an earlier one" "$T/aw18.jsonl" interactive
# the mode answered in a call leaves no second question waiting, in either order (review of #1118, finding 2)
apend "... and leaves no question waiting, mode answer first" "$T/aw17.jsonl" none
apend "... and leaves no question waiting, mode answer last" "$T/aw18.jsonl" none
# finding 1: an answer is read whole, behind a quoted word and a full stop too
QQ="a; I'm away, work the \"open list\". Close the session"
awans aw19 "$(printf '%s' "$QQ")"
amode "a close word behind a quoted word and a full stop is read (text)" "$T/aw19.jsonl" interactive
awans aw20 "a; I'm away, work the \"open list\". Then the rest"
amode "control: the same answer without the close word switches" "$T/aw20.jsonl" autonomous
# the harness's own field wins over the text: here the text is cut, the field is whole
awfield() { # <session> <answer> [note]
  { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w5","name":"AskUserQuestion","input":{"questions":[%s]}}]}}\n' "$JQ"
    node -e 'const [q,a,n]=process.argv.slice(1);process.stdout.write(JSON.stringify({type:"user",timestamp:"2026-12-17T22:52:00Z",message:{role:"user",content:[{type:"tool_result",tool_use_id:"w5",content:`The user answered: "${q}"="a". Read the answers carefully.`}]},toolUseResult:{answers:{[q]:a},annotations:n?{[q]:{notes:n}}:{}}})+"\n")' "$QA" "$2" "${3:-}"
  } > "$T/$1.jsonl"
  if [ -n "${3:-}" ]; then awrec "$1" "$(printf '%s\nNote: %s' "$2" "$3")"; else awrec "$1" "$2"; fi; }
awfield aw21 "a; I'm away, work the rest"
amode "an answer is read from the harness's field" "$T/aw21.jsonl" autonomous
awfield aw22 "a" "I'm away, work the rest"
amode "... with its note" "$T/aw22.jsonl" autonomous
awfield aw23 "a; I'm away, work the rest" "but close the session"
amode "... and a close word in the note counts" "$T/aw23.jsonl" interactive
# finding 3: "Stay interactive" under a question without the header, in the same call
JS='{"question":"How to go on?","header":"next","options":[{"label":"The open list"},{"label":"Stay interactive"}]}'
awtwo aw24 "$JS" "$JQ" "\"How to go on?\"=\"Stay interactive\", \"$QA\"=\"a; I'm away, work on\""
amode "'Stay interactive' under another question of the call holds against a later absence" "$T/aw24.jsonl" interactive
awtwo aw25 "$JS" "$JQ" "\"How to go on?\"=\"The open list\", \"$QA\"=\"a; I'm away, work on\""
amode "control: another option there leaves the absence standing" "$T/aw25.jsonl" autonomous
# finding 4: a question that begins like its neighbour does not take the neighbour's record
QB="$QA And how?"
JB="{\"question\":$(js "$QB"),\"header\":\"how\",\"options\":[{\"label\":\"a\"},{\"label\":\"b\"}]}"
awtwo aw26 "$JB" "$JQ" "\"$QB\"=\"a; I'm away, work on\", \"$QA\"=\"b\""
amode "a record of the shorter question does not switch the longer one's answer" "$T/aw26.jsonl" interactive
LQ="$(printf '%0170d' 0)"
JL1="{\"question\":\"${LQ}1\",\"header\":\"x\",\"options\":[{\"label\":\"a\"},{\"label\":\"b\"}]}"
JL2="{\"question\":\"${LQ}2\",\"header\":\"y\",\"options\":[{\"label\":\"a\"},{\"label\":\"b\"}]}"
awtwo aw27 "$JL1" "$JL2" "\"${LQ}1\"=\"a\", \"${LQ}2\"=\"a; I'm away, work on\""
printf '{"at":"2026-12-17T22:52:03Z","session":"aw27","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":true},"prompt":%s}\n' "$(qrec "${LQ}1" "a")" > "$AW/.claude-state/intent-classifier.jsonl"
amode "two answers whose records look the same: neither switches" "$T/aw27.jsonl" interactive
# presence words outrank the record; a negated ask is none (review of #1142). Every record here reads an absence with an order.
# pcase <session> <prompt> <mode> <pending> <name>
pcase() { tuser 2026-12-17T23:40:00Z "$2" > "$T/$1.jsonl"
  prec "$1" 2026-12-17T23:40:03Z "$2" true true true true > "$AW/.claude-state/intent-classifier.jsonl"
  amode "$5" "$T/$1.jsonl" "$3"; apend "$5" "$T/$1.jsonl" "$4"; }
P9="ask me nothing, I'm away now, work through the open list"
pcase aw28 "$P9" autonomous none "'ask me nothing, I'm away, work the list' starts the run"
pcase aw29 "don't ask me anything, I'm away, work the list" autonomous none "'don't ask me anything' starts the run"
pcase aw30 "don’t ask me anything, I'm away, work the list" autonomous none "... with a curly apostrophe"
pcase aw31 "I'm away, work the list and do not ask me" autonomous none "'do not ask me' starts the run"
pcase aw32 "I'm away, work the list, never ask me" autonomous none "'never ask me' starts the run"
pcase aw33 "I'm back. Work through the open list" interactive none "control: 'I'm back' stands against the record"
pcase aw34 "ask me before you start; I'm away 10 min, then work the list" interactive autonomous "'ask me before you start' stands against the record"
pcase aw35 "questions to me now; after that I'm away, work the list" interactive autonomous "'questions to me now' stands against the record"
pcase aw36 "I'm back, stop the autonomous mode" interactive none "'I'm back, stop the autonomous mode' leaves no question"
pcase aw37 "I'm back, don't ask me anything, work the list" interactive none "a presence word beside a negated ask stands"
pcase aw38 "don't ask me later, ask me now; I'm away soon" interactive autonomous "an ask beside a negated ask stands"
P10="don't ask me anything, work through the open list"
tuser 2026-12-17T23:40:00Z "$P10" > "$T/aw39.jsonl"
prec aw39 2026-12-17T23:40:03Z "$P10" true true false true > "$AW/.claude-state/intent-classifier.jsonl"
amode "control: a negated ask without an absence switches nothing by itself" "$T/aw39.jsonl" interactive
apend "a negated ask without an absence opens the question" "$T/aw39.jsonl" autonomous
cp "$AW/.claude/rules/autonomous-patterns.json" "$T/aw-patterns.json"
printf '%s\n' '{"mode_confirm": true, "present_patterns": ["\\breporting in\\b"]}' > "$AW/.claude/rules/autonomous-patterns.json"
pcase aw40 "reporting in, don't ask me anything, work the list" interactive none "an instance's own presence word stands against the record"
cp "$T/aw-patterns.json" "$AW/.claude/rules/autonomous-patterns.json"
# an earlier prompt's loose match is not this prompt's record: the hold still says the record is not read yet
{ tuser 2026-12-17T22:55:00Z "I'm away now, work the list"; tuser 2026-12-17T22:56:00Z "I'm away now"; } > "$T/aw13.jsonl"
prec aw13 2026-12-17T22:55:03Z "I'm away now, work the list" true true false false > "$AW/.claude-state/intent-classifier.jsonl"
[ "$(node -e 'const p=require(process.argv[1]).confirmPending(process.argv[2],process.argv[3]);process.stdout.write(p&&p.unread?"unread":"read")' "$(native "$M")" "$(native "$T/aw13.jsonl")" "$(native "$AW")")" = unread ] && ok "an earlier prompt's record does not count as this prompt's: still unread" || bad "an earlier prompt's record was taken as this prompt's own"
# a record of an EARLIER prompt never switches this one (Windows review of #1118): the own record is missing or failed
P8="I'm away now, work the list"; P8B="I'm away now"
{ tuser 2026-12-17T23:00:00Z "$P8"; tuser 2026-12-17T23:03:00Z "close the session"; tuser 2026-12-17T23:10:00Z "$P8B"; } > "$T/aw8.jsonl"
prec aw8 2026-12-17T23:00:03Z "$P8" true true true true > "$AW/.claude-state/intent-classifier.jsonl"
printf '{"at":"2026-12-17T23:03:03Z","session":"aw8","mode":"hook","model":{"closes_session":true,"mode_change":true,"mode_on":false,"mode_off":true},"prompt":"close the session"}\n' >> "$AW/.claude-state/intent-classifier.jsonl"
amode "an earlier prompt's order does not switch a later absence without a record of its own" "$T/aw8.jsonl" interactive
printf '{"at":"2026-12-17T23:10:03Z","session":"aw8","mode":"hook","model":null,"prompt":%s}\n' "$(js "$P8B")" >> "$AW/.claude-state/intent-classifier.jsonl"
amode "... nor one whose own classifier call failed" "$T/aw8.jsonl" interactive
ask8() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":%s,"header":"order","options":[{"label":"a"},{"label":"b"}]}]}}]}}\n' "$1" "$(js "$QA")"
  printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$2" "$1" "$(js "Your questions have been answered: \"$QA\"=\"$3\". You can now continue")"; }
{ ask8 x1 2026-12-17T23:20:00Z "a; I'm away, work the list"; tuser 2026-12-17T23:23:00Z "close the session"; ask8 x2 2026-12-17T23:30:00Z "b"; } > "$T/aw9.jsonl"
printf '{"at":"2026-12-17T23:20:03Z","session":"aw9","mode":"answer","model":{"asks_open":false,"mode_change":true,"mode_on":true,"mode_off":false,"orders_task":true,"absent":true},"prompt":%s}\n' "$(qrec "$QA" "a; I'm away, work the list")" > "$AW/.claude-state/intent-classifier.jsonl"
printf '{"at":"2026-12-17T23:23:03Z","session":"aw9","mode":"hook","model":{"closes_session":true,"mode_change":true,"mode_on":false,"mode_off":true},"prompt":"close the session"}\n' >> "$AW/.claude-state/intent-classifier.jsonl"
amode "an earlier answer's order does not switch a later answer to the same question" "$T/aw9.jsonl" interactive
# the hold waits for the record: the agent's first call comes before the classifier has written it
apre() { printf '{"tool_name":"Bash","transcript_path":%s,"session_id":"%s","cwd":%s,"tool_input":{}}' "$(js "$(native "$1")")" "$2" "$(js "$(native "$AW")")" \
  | CLAUDE_PROJECT_DIR="$(native "$AW")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{const x=require(process.argv[1]).pre(JSON.parse(r));process.stdout.write(x?(/not read these words yet/.test(x)?"held-unread":"held"):"pass")})' "$(native "$C")"; }
NOW="$(node -e 'process.stdout.write(new Date(Date.now()-1000).toISOString())')"
tuser "$NOW" "$P1" > "$T/aw6.jsonl"
printf '%s\n' '{"at":"2026-12-01T00:00:00Z","session":"other","mode":"hook","model":{},"prompt":"x"}' > "$AW/.claude-state/intent-classifier.jsonl"
rm -f "$AW/.claude-state/mode-confirm.json"
LATER="$(node -e 'process.stdout.write(new Date(Date.now()+1500).toISOString())')"
( sleep 1; prec aw6 "$LATER" "$P1" true true true true >> "$AW/.claude-state/intent-classifier.jsonl" ) &
[ "$(apre "$T/aw6.jsonl" s-aw6)" = pass ] && ok "pre: a call before the record waits for it, and the absence with an order passes" || bad "pre: the call before the record was held"
wait
tuser "$NOW" "$P1" > "$T/aw7.jsonl"; rm -f "$AW/.claude-state/mode-confirm.json"
[ "$(MODE_CONFIRM_RECORD_WAIT_MS=600 apre "$T/aw7.jsonl" s-aw7)" = held-unread ] && ok "pre: no record within the wait - held, and the hold says the record is not read yet" || bad "pre: no record: not held with the unread note"

# a sub-agent's call carries the parent's transcript plus agent_id: it cannot ask, so it is not held; the parent still is
asub() { printf '{"tool_name":"%s","agent_id":"a1b2","transcript_path":%s,"session_id":"s-aw7","cwd":%s,"tool_input":{}}' "$1" "$(js "$(native "$T/aw7.jsonl")")" "$(js "$(native "$AW")")" \
  | CLAUDE_PROJECT_DIR="$(native "$AW")" node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>process.stdout.write(require(process.argv[1]).pre(JSON.parse(r))?"held":"pass"))' "$(native "$C")"; }
[ "$(asub Bash)$(asub SubagentHandback)" = passpass ] && ok "pre: a sub-agent is not held on the parent's mode word" || bad "pre: a sub-agent was held"
[ "$(MODE_CONFIRM_RECORD_WAIT_MS=1 apre "$T/aw7.jsonl" s-aw7)" != pass ] && ok "pre: the parent itself still is" || bad "pre: the parent passed"

echo
[ "$fail" -eq 0 ] && echo "mode-confirm fixtures: ALL passed" || { echo "mode-confirm fixtures: FAILURE"; exit 1; }
