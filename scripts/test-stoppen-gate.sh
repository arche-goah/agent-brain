#!/usr/bin/env bash
# Fixture test for the stoppen-gate — both directions, plus the language-as-data
# contract (T3, operator order 2026-08-19): engine built-ins are English, and EVERY
# other language grips only via the instance file .claude/rules/stop-patterns.json —
# German (the full pack, written below; this file is its reference copy) and Czech
# prove it in temp cwds, and German without the file must pass, which is what shows the
# engine carries no language of its own. Negative control discipline: run after every
# stoppen-gate or pattern-data change. Usage: bash scripts/test-stoppen-gate.sh
# (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# In the core the helpers live one level up in helpers/; an instance that still carries
# its own copy under scripts/hooks/ keeps working, because the fallback is checked.
fail=0
# ok/bad, the subject and the decision come from the shared fixture library: a block is `"decision": "block"`, never
# the gate marker (measured 2026-11-29: with the decision removed, 33 of 44 block cases that read the marker stayed OK).
. "$(dirname "$0")/fixture-lib.sh"
need_subject G helpers/stoppen-gate.cjs

# OS-3: the transcript and cwd below go into a JSON field that NODE opens. A Git-Bash
# `/tmp/...` path does not resolve for a native process, so the hook would read an empty
# transcript and every must-block case would pass for the wrong reason — green, and
# measuring nothing. Same helper the other fixtures carry.
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi
}

run_case() { # $1 name, $2 assistant text (JSON string), $3 expect: block|allow, $4 cwd
  local tr="$T/$1.jsonl"
  printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
  printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$2" >> "$tr"
  local out rc
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' \
          "$(native "$tr")" "$(native "$4")" | node "$G" 2>&1)"; rc=$?
  if [ "$3" = "block" ]; then assert_block "$1" "$out" "$rc"; else assert_silent "$1" "$out" "$rc"; fi
}

# A cwd with NO instance pattern file: these cases must be carried by the built-ins
# alone, which is the whole point of moving the class fix into the core. (It used to be
# a hard-coded home path — instance data in a core fixture, and a leak-scan finding.)
CWD="$T/cwd-builtins"
mkdir -p "$CWD"

# The German pack as an instance would carry it. Moved verbatim out of the engine's
# former inline LANGUAGE_PACK_DE; an instance that relied on the inline pack copies this
# JSON to its .claude/rules/stop-patterns.json.
DE="$T/cwd-de"
mkdir -p "$DE/.claude/rules"
printf '%s\n' '{"patterns": [
  "\\bsoll ich\\b[^?\\n]{0,140}\\?",
  "\\bsollen wir\\b[^?\\n]{0,140}\\?",
  "\\bm(ö|oe)chtest du,? dass ich\\b[^?\\n]{0,140}\\?",
  "\\bwillst du,? dass ich\\b[^?\\n]{0,140}\\?",
  "\\bdarf ich\\b[^?\\n]{0,140}\\?",
  "\\bwomit (soll ich )?(weitermachen|starten|anfangen|beginnen)\\b[^?\\n]{0,60}\\?",
  "\\b(weitermachen|fortfahren)\\?",
  "\\bsag (mir )?(bitte )?bescheid\\b[^.\\n]{0,80}[.!]",
  "\\bgib (mir )?(bitte )?bescheid\\b[^.\\n]{0,80}[.!]",
  "\\bmelde dich\\b[^.\\n]{0,80}[.!]",
  "\\b(liegt|liegen) (jetzt |damit |weiterhin )?(bei|beim) (dir|euch|ihm|ihr|kollegen|dem kollegen|der workstation|workstation)\\b",
  "\\bwenn du (willst|magst|moechtest|möchtest),? (dann )?(mache|baue|nehme|schreibe) ich\\b",
  "\\bzwei wege\\b[^.\\n]{0,120}\\boder\\b[^.\\n]{0,120}[.!]"
], "announce_patterns": [
  "\\b(mache|baue|pruefe|prüfe|schreibe|lese|teste|starte) (ich )?(das |es |sie |ihn |den |die )?(jetzt|gleich|als n(ä|ae)chstes)\\b",
  "\\b(arbeite|mache) (ich )?weiter\\b",
  "\\bweiter (laut|mit|am|an der)\\b",
  "\\bals n(ä|ae)chstes (kommt|mache|baue|pruefe|prüfe|gehe)\\b"
], "announce_condition_patterns": [
  "\\b(sobald|wenn|nachdem|bis|falls)\\b"
]}' > "$DE/.claude/rules/stop-patterns.json"

# Like run_case, with JSONL records of the running turn BEFORE the final text ($5).
run_case_turn() { # $1 name, $2 final text (JSON string), $3 expect, $4 cwd, $5 records
  local tr="$T/$1.jsonl"
  printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
  printf '%s\n' "$5" >> "$tr"
  printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$2" >> "$tr"
  local out rc
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' \
          "$(native "$tr")" "$(native "$4")" | node "$G" 2>&1)"; rc=$?
  if [ "$3" = "block" ]; then assert_block "$1" "$out" "$rc"; else assert_silent "$1" "$out" "$rc"; fi
}

# German via the instance file
run_case de-soll-ich '"Bericht fertig. Soll ich das jetzt umsetzen?"' block "$DE"
run_case de-womit '"Alles erledigt. Womit weitermachen?"' block "$DE"
run_case de-darf-ich '"Der Plan steht. Darf ich die Datei anlegen?"' block "$DE"
# The engine carries no German: the same sentence WITHOUT the instance file passes. This
# is the direction that fails if a language pack creeps back into the built-ins.
run_case de-no-pack '"Bericht fertig. Soll ich das jetzt umsetzen?"' allow "$CWD"
# English engine built-ins
run_case en-proceed '"The fix is ready. Should I proceed with the merge?"' block "$CWD"
run_case en-want-me '"Tests are green. Do you want me to tag the release?"' block "$CWD"
# The question shape: auxiliary + you + ?, without a first-person handback phrase
run_case en-you-shape '"Tests are green. Would you like the gate as a core PR for every brain?"' block "$CWD"
run_case en-you-bold '"**To agree:** Do you want the gate in the core?"' block "$CWD"
run_case en-you-wh '"Both fixes are ready. Which one do you want merged first?"' block "$CWD"
run_case en-you-inline '"The rule forbids endings like do you want X? at the turn end, fixed."' allow "$CWD"
# Windows content review 2026-11-26: a question after a line break or after another question was missed
run_case en-you-newline '"Tests are green\n\nWould you like the gate as a core PR?"' block "$CWD"
run_case en-you-after-question '"Ready? Do you want the merge now?"' block "$CWD"
# Windows re-review 2026-11-27: a question after a dash or a closing parenthesis, and "were you", were missed
run_case en-you-after-dash '"All green - do you want the merge now?"' block "$CWD"
run_case en-you-after-paren '"All green (both OS) Do you want the merge now?"' block "$CWD"
run_case en-you-were '"Done. Were you expecting the old head?"' block "$CWD"
run_case en-you-hyphen-word '"The well-known fix is in, nothing open."' allow "$CWD"
# English built-ins still grip with a language file present (merge, not replace)
run_case en-with-pack '"Tests are green. Do you want me to tag the release?"' block "$DE"
# Negative direction
run_case clean '"Erledigt und verifiziert, Messwert im Log. Bericht folgt unten."' allow "$DE"
run_case quoted '"Die Regel verbietet Schlussfragen wie \"soll ich weitermachen?\" am Turn-Ende."' allow "$DE"
# the TYPED German quote: „ opens, a straight " closes (invariant Q-1 of a macOS instance, 2026-12-06)
run_case quoted-typed-closer '"Die Regel verbietet Schlussfragen wie „soll ich weitermachen?\" am Turn-Ende."' allow "$DE"
run_case option-q '"Offene Frage an Alex: welcher Kanal ist gemeint?"' allow "$DE"

# Language-as-data contract: a Czech pattern in the instance file must grip
# identically — no code change, same key (T3: examples are EXAMPLES).
mkdir -p "$T/cwd-cs/.claude/rules"
printf '%s\n' '{"patterns": ["\\bm(á|a)m\\b[^?\\n]{0,140}\\?"]}' > "$T/cwd-cs/.claude/rules/stop-patterns.json"
# --- the HANDOFF shape: a stop that never asks a question ------------------------
# Measured 2026-08-31, four times in one day. Every deferral ended in a STATEMENT, so
# every question-shaped pattern above missed it, while the three-condition test said the
# work was mine. The sentences below are verbatim from that day, not invented.
run_case handoff-bescheid \
  '"Nehme ich mir; sag Bescheid, falls du schon dran bist."' block "$DE"
run_case handoff-liegt-bei \
  '"Die Klasse bleibt offen. Der Fix liegt beim Kollegen."' block "$DE"
run_case handoff-zwei-wege \
  '"Zwei Wege: umbenennen und die Gefahr ist weg, oder warten auf den Kern-Fix."' block "$DE"
run_case handoff-yours \
  '"portability-smoke green, leak-scan 0. Yours to merge or to shred."' block "$CWD"
run_case handoff-tell-me \
  '"The negative control is measured. Tell me which side takes it."' block "$CWD"
# NEGATIVE: a real operator gate, correctly STATED rather than asked, must pass. This is
# the sentence the rule wants — naming a boundary is not handing work over.
run_case gate-stated \
  '"Release bleibt gesperrt. Pin auf v1.3.25, Bedingung ist deine Unterschrift."' allow "$DE"
run_case report-plain \
  '"brain-check: 22 Fixtures gruen, 0 ohne Wirkungsnachweis, 0 ohne Ausloeser."' allow "$DE"

# --- the ANNOUNCEMENT shape: the turn ends on "doing it now" and nothing runs ---------
# Measured 2026-10-11, the German sentences are verbatim from that session.
BG='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_bg1","name":"Bash","input":{"command":"x","run_in_background":true}}]}}'
END='{"message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_bg1</tool-use-id>\n<status>completed</status>\n</task-notification>"}}'
MON='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_m1","name":"Monitor","input":{"command":"x"}}]}}'
WAKE='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_w1","name":"ScheduleWakeup","input":{"delaySeconds":600}}]}}'
PSBG='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_ps1","name":"PowerShell","input":{"command":"x","run_in_background":true}}]}}'

FG='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_f1","name":"Bash","input":{"command":"x"}}]}}'
run_case en-announce '"Tests are green. Next, I will write the Windows request."' block "$CWD"
run_case en-announce-now '"The fixture passes. Doing that now."' block "$CWD"
run_case de-announce-mache '"Gate gefixt. Mache das jetzt, dann die Windows-Pruefbitte."' block "$DE"
run_case de-announce-weiter '"Beide Hinweise geklaert. Arbeite weiter am Handoff."' block "$DE"
run_case de-announce-laut '"Bis dahin weiter laut Handoff: Gate-Test und Guard-Check."' block "$DE"
run_case de-announce-no-pack '"Beide Hinweise geklaert. Arbeite weiter am Handoff."' allow "$CWD"
# A foreground tool call earlier in the turn does not make the closing announcement true.
run_case_turn de-announce-after-fg '"Gemessen. Als Naechstes kommt die Memory-Sicherung."' block "$DE" "$FG"
# An announcement EARLY in a long status reply ends the turn just the same (measured 2026-10-26: the
# 400-character tail missed "I build it next" in item 1 of 4 and the autonomous run stood still).
LONG_TAIL="$(printf 'Item two waits for the Windows check of the other machine, requested in the shared memory. %.0s' 1 2 3 4 5 6 7 8)"
run_case en-announce-early "\"1. The lock for watch-pr is due, I will build it next. 2. $LONG_TAIL\"" block "$CWD"
# NEGATIVE: a running waiter is what the announcement waits for.
run_case_turn waiter-bash-live '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$BG"
# an expired Monitor is reported by its task id alone (review of #1200)
MONRES='{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_m1","content":"Monitor started (task bm1, expires in 30m unless the source ends first)."}]}}'
EXPIRED='{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>TASK</task-id>\n<summary>Monitor event: x</summary>\n<event>[Monitor expired after 30m with 8 events delivered. Re-arm it if you still need the watch.]</event>\n</task-notification>"}'
run_case_turn waiter-monitor-expired '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$MON
$MONRES
${EXPIRED/TASK/bm1}"
run_case_turn waiter-monitor-quotes-the-notice '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$MON
$MONRES
$(printf '%s' "${EXPIRED/TASK/bm1}" | sed 's/<event>/<event>COMMENT: /')"
run_case_turn waiter-monitor-long-description '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$MON
$MONRES
$(printf '%s' "${EXPIRED/TASK/bm1}" | sed "s/event: x/event: $(printf 'x%.0s' $(seq 1200))/")"
run_case_turn waiter-other-monitor-expired '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$MON
$MONRES
${EXPIRED/TASK/bm2}"
# PowerShell is a shell too (2026-11-24): its background run is a waiter like Bash's.
run_case_turn waiter-powershell-live '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$PSBG"
run_case_turn waiter-monitor-live '"Watcher scharf. Once it reports, I will read the answer."' allow "$CWD" "$MON"
run_case_turn waiter-wakeup '"Wakeup gesetzt. Arbeite weiter, sobald er feuert."' allow "$DE" "$WAKE"
# A foreground command the harness moved to the background itself carries no flag; its result record says so.
FGMOVED="$FG
"'{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_f1","content":"Command did not complete within its 30s timeout and was moved to the background (ID: b1)."}]},"toolUseResult":{"stdout":"","backgroundTaskId":"b1"}}'
FGQUOTED="$FG
"'{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_f1","content":"log: was moved to the background (ID: b1), backgroundTaskId b1"}]},"toolUseResult":{"stdout":"backgroundTaskId"}}'
run_case_turn waiter-moved-by-harness '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$FGMOVED"
run_case_turn moved-only-quoted '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$FGQUOTED"
run_case_turn moved-and-ended '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$FGMOVED
${END/toolu_bg1/toolu_f1}"
# The harness writes most ends as an attachment or a queue-operation record, and a TaskStop may bring none (deep review of #1200).
NOTE='<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_f1</tool-use-id>\n<status>completed</status>\n</task-notification>'
stopped() { printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_s1","name":"TaskStop","input":{"task_id":"'"$1"'"}}]}}' \
  '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_s1","is_error":'"$2"',"content":"TaskStop b1"}]}}'; }
run_case_turn moved-ended-attachment '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$FGMOVED
{\"type\":\"attachment\",\"attachment\":{\"type\":\"queued_command\",\"prompt\":\"$NOTE\"}}"
run_case_turn moved-ended-queue '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$FGMOVED
{\"type\":\"queue-operation\",\"operation\":\"enqueue\",\"content\":\"$NOTE\"}"
run_case_turn moved-ended-taskstop '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' block "$DE" "$FGMOVED
$(stopped b1 false)"
run_case_turn moved-other-task-stopped '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$FGMOVED
$(stopped b2 false)"
run_case_turn moved-stop-refused '"CI laeuft. Mache das jetzt, sobald sie gruen ist."' allow "$DE" "$FGMOVED
$(stopped b1 true)"
# A Workflow always runs in the background; an Agent counts only when started in the
# background (review finding from the Windows instance).
WF='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_wf1","name":"Workflow","input":{"name":"x"}}]}}'
AGBG='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_a1","name":"Agent","input":{"prompt":"x","run_in_background":true}}]}}'
AGFG='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_a2","name":"Agent","input":{"prompt":"x"}}]}}'
run_case_turn waiter-workflow-live '"Scan laeuft. Once it is done, I will read its report."' allow "$CWD" "$WF"
run_case_turn waiter-agent-bg-live '"Agent laeuft. Once it is done, I will read its report."' allow "$CWD" "$AGBG"
run_case_turn agent-fg-no-waiter '"Agent fertig. Next, I will read its report."' block "$CWD" "$AGFG"
# The real flag arrives as the STRING "true" on 2.1.295 (measured, 5 of 6 Agent calls) ...
AGSTR='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_a3","name":"Agent","input":{"prompt":"x","run_in_background":"true"}}]}}'
run_case_turn waiter-agent-bg-string-live '"Agent laeuft. Once it is done, I will read its report."' allow "$CWD" "$AGSTR"
# ... and since 2.1.296 there is no flag at all: the launch RESULT says the agent runs async.
AGASYNC="$AGFG
"'{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_a2","content":[{"type":"text","text":"Async agent launched successfully. The agent is working in the background."}]}]}}'
run_case_turn waiter-agent-async-result-live '"Agent laeuft. Once it is done, I will read its report."' allow "$CWD" "$AGASYNC"
# NEGATIVE: a sync Agent returns its report as the tool result — foreground, no waiter.
AGSYNC="$AGFG
"'{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_a2","content":[{"type":"text","text":"Report: three files checked, all clean."}]}]}}'
run_case_turn agent-sync-result-no-waiter '"Agent fertig. Next, I will read its report."' block "$CWD" "$AGSYNC"
# A running waiter excuses only an announcement that says it waits for it (measured
# 2026-10-18: "the review — I do that next" passed because unrelated watchers were running).
run_case_turn waiter-unrelated-de '"Fuer #6 bittet er um ein Review, das mache ich als Naechstes."' block "$DE" "$MON"
run_case_turn waiter-unrelated-en '"Watcher armed. Next, I will review PR 6."' block "$CWD" "$MON"
run_case_turn waiter-unrelated-wakeup '"Wakeup gesetzt. Arbeite weiter in zehn Minuten."' block "$DE" "$WAKE"
# A named RUNNING line next to a live waiter says what is waited for (2026-12-13 finding: 67 of 163 holds
# were such announcements, passed only by reworded re-issues); without a live waiter it excuses nothing.
run_case_turn waiter-running-line '"Watcher armed. Next, I will review PR 6.\nRUNNING: collab-watch - the review follows its event"' allow "$CWD" "$MON"
run_case_turn waiter-running-line-bold '"Mache das als Naechstes.\n**RUNNING:** CI auf #6 - danach Merge"' allow "$DE" "$MON"
run_case_turn running-line-no-waiter '"Next, I will review PR 6.\nRUNNING: collab-watch"' block "$CWD" "$FG"
run_case_turn running-word-midline '"Watcher armed. Next, I will review PR 6, the RUNNING: state is fine."' block "$CWD" "$MON"
# ...but a waiter that already reported its end waits for nothing.
run_case_turn waiter-ended '"CI gruen. Arbeite weiter am Handoff."' block "$DE" "$BG
$END"
run_case de-done '"Erledigt und committet, Test gruen."' allow "$DE"
run_case announce-quoted '"Die Regel trifft Saetze wie \"arbeite weiter am Handoff\" am Zugende."' allow "$DE"

run_case cs-mam '"Hotovo. Mám to teď nasadit?"' block "$T/cwd-cs"
run_case cs-clean '"Hotovo a ověřeno, výsledek je v logu."' allow "$T/cwd-cs"

# --- an operator DECISION goes through the question tool, not closing prose ---------------
# Operator order 2026-10-15 (Windows instance): after a report ended on a prose list of things
# that needed his word, he asked for "a clean question"; once three decisions came to him
# through AskUserQuestion he ordered that form for every operator decision. A re-issue of the
# prose question no longer passes by repetition; after two blocks in one turn it is let
# through LOUDLY (systemMessage), so a stuck session is never locked.
run_gate() { # $1 name, $2 final text (JSON), $3 block|allow|loud, $4 cwd, $5 records, $6 stop_hook_active, $7 must appear
  local tr="$T/$1.jsonl"
  printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
  [ -n "$5" ] && printf '%s\n' "$5" >> "$tr"
  printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$2" >> "$tr"
  local out rc
  out="$(printf '{"transcript_path":"%s","stop_hook_active":%s,"cwd":"%s"%s}' \
          "$(native "$tr")" "$6" "$(native "$4")" "${XP:-}" | node "$G" 2>&1)"; rc=$?
  case "$3" in
    block) [ "$(fixture_decision "$out" "$rc")" = block ] || { bad "$1 did not block: '$out'"; return; } ;;
    loud)  case "$out" in *'"decision"'*|'') bad "$1 not a loud let-through: '$out'"; return;; *systemMessage*) ;; *) bad "$1 no systemMessage: '$out'"; return;; esac ;;
    allow) [ -z "$out" ] || { bad "$1 blocked wrongly: '$out'"; return; } ;;
  esac
  if [ -n "${7:-}" ]; then
    case "$out" in *"$7"*) ;; *) bad "$1: output lacks '$7': '$out'"; return;; esac
  fi
  case "$3" in block) ok "$1 blocks";; loud) ok "$1 lets through loudly";; allow) ok "$1 allows";; esac
}
DQ='"The fix is ready. Should I proceed with the merge?"'
ASKQ='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_q1","name":"AskUserQuestion","input":{"questions":[{"question":"Merge the fix now?","options":[{"label":"Merge now (Recommended)"},{"label":"Wait"}]}]}}]}}
{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_q1","content":"User answered: Merge now"}]}}'
PRIOR='{"message":{"role":"assistant","content":[{"type":"text","text":"The fix is ready. Should I proceed with the merge?"}]}}'
ECHO_OWN='{"message":{"role":"user","content":"Stop hook feedback:\nCLOSING QUESTION — Closing question \"Should I proceed with the merge?\" - if only the operator can decide it, ask it through the question tool   [STOPPEN-GATE]"}}'
ECHO_OTHER='{"message":{"role":"user","content":"Stop hook feedback:\nCLASS — gate.cjs changed - does the same defect exist anywhere else?   [CLASS-GATE]"}}'
ONE_BLOCK="$PRIOR
$ECHO_OWN"
TWO_BLOCKS="$PRIOR
$ECHO_OWN
$PRIOR
$ECHO_OWN"
# planted: the prose decision question blocks and names the tool
run_gate ask-prose-no-tool "$DQ" block "$CWD" "" false "question tool (AskUserQuestion)"
# A question asked EARLY in the turn (answered) does not excuse a closing prose question (operator order
# 2026-10-29; before, any question-tool call anywhere in the turn passed whatever closing prose followed).
run_gate ask-early-then-prose "$DQ" block "$CWD" "$ASKQ" false "question tool (AskUserQuestion)"
# the question as the turn's END - text first, then the tool call, nothing after it - passes
tr="$T/ask-last.jsonl"
printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$tr"
printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s},{"type":"tool_use","id":"toolu_q9","name":"AskUserQuestion","input":{"questions":[]}}]}}\n' "$DQ" >> "$tr"
out="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$tr")" "$(native "$CWD")" | node "$G" 2>&1)"
[ -z "$out" ] && ok "ask-as-last-step allows" || bad "ask-as-last-step blocked wrongly: '$out'"
# A named hand step: the handoff ("let me know when ...") passes; a closing question in the same reply still blocks.
run_gate hand-step-handoff '"Your hand: plug the controller back in. Let me know when it is in."' allow "$CWD" "" false
run_gate hand-step-command-block '"Run this on the desk machine:\n```\nsudo reboot\n```\nLet me know when it is back."' allow "$CWD" "" false
run_gate hand-step-with-question '"Your hand: plug the controller in. Shall I merge the fix afterwards?"' block "$CWD" "" false
# A handoff bound to an event waits for it; one that asks for a yes or a choice hands the decision back (2026-12-29).
run_gate handoff-on-event '"The counters are at zero. Let me know when it is plugged in."' allow "$CWD" "" false
run_gate handoff-on-event-negated '"I took the new values over. If that is wrong, let me know."' allow "$CWD" "" false
run_gate handoff-event-permission '"The fix is ready. Let me know if I should merge it."' block "$CWD" "" false
run_gate handoff-event-choice '"Both are built. When you have looked, tell me which one goes in."' block "$CWD" "" false
# Windows review of #1339: a word of consent, or the agent's own next step, makes it a decision, event word or not.
run_gate handoff-consent-ok "\"The fix is ready. Let me know if it's OK to merge.\"" block "$CWD" "" false
run_gate handoff-consent-youd-like "\"The fix is ready. Let me know if you'd like the merge.\"" block "$CWD" "" false
run_gate handoff-consent-works '"The fix is ready. Let me know if that works for you and I merge it."' block "$CWD" "" false
run_gate handoff-own-next-step '"The fix is ready. Let me know before I merge it."' block "$CWD" "" false
run_gate handoff-consent-approve '"The fix is ready. Let me know when you approve the merge."' block "$CWD" "" false
run_gate handoff-consent-happy '"Both are built. Let me know if you are happy with the first."' block "$CWD" "" false
run_gate handoff-event-you-did '"The counters are at zero. Let me know when you have plugged it in."' allow "$CWD" "" false
run_gate handoff-no-event '"Both are built. Let me know."' block "$CWD" "" false
run_gate handoff-event-question '"The counters are at zero. Shall I merge it when it is plugged in?"' block "$CWD" "" false
# A step in an order, behind a step someone else takes and the reply names; behind nothing it is an announcement.
run_gate after-hand-step '"HAND STEP: plug the controller in\nAfter that I will now read the counters."' allow "$CWD" "" false
run_gate after-blocked '"BLOCKED: merge of #6 - the review of the other side\nAfter that I will continue with #7."' allow "$CWD" "" false
run_gate after-nothing '"The lint is green. After that I will continue with the push."' block "$CWD" "" false
# a quoted test output is no step of someone else; a hand step with its command block is
run_gate after-quoted-output '"The test output:\n```\n12 passed\n```\nAfter that I will continue with the push."' block "$CWD" "" false
run_gate after-hand-step-block '"HAND STEP: run this on the desk machine\n```\nsudo reboot\n```\nAfter that I will now read the counters."' allow "$CWD" "" false
run_gate no-order-beside-blocked '"BLOCKED: merge of #6 - the review of the other side\nI will continue with #7."' block "$CWD" "" false
run_gate order-behind-own-step '"BLOCKED: merge of #6 - the review of the other side\nI will continue with #7 and then push it."' block "$CWD" "" false
run_gate order-behind-nothing '"BLOCKED: none\nThe lint is green. After that I will continue with the push."' block "$CWD" "" false
run_gate order-other-step-named '"BLOCKED: #6 - the review of the other side\n#7 is built. After that I will continue with the push."' block "$CWD" "" false
run_gate order-blocked-bold-none '"**BLOCKED:** none\nAfter that I will continue with the push."' block "$CWD" "" false
run_gate order-hand-step-none '"HAND STEP: NONE\nAfter that I will continue with the push."' block "$CWD" "" false
run_gate order-right-behind-step '"BLOCKED: #6 - the review of the other side\nAfter that I will continue with #7."' allow "$CWD" "" false
run_gate handoff-once-approved '"The branch is ready. Let me know once it is approved."' block "$CWD" "" false
run_gate handoff-made-up-mind '"The branch is ready. Let me know when you have made up your mind."' block "$CWD" "" false
run_gate order-no-hand-step '"No hand step is open. Then I will now merge the branch."' block "$CWD" "" false
run_gate handoff-own-step-behind '"The branch is ready. Let me know when it looks good."' block "$CWD" "" false
run_gate handoff-when-to '"The branch is ready. Let me know when to merge it."' block "$CWD" "" false
run_gate handoff-before-merge '"The branch is ready. Let me know before the merge."' block "$CWD" "" false
run_gate handoff-can-be '"The branch is ready. Let me know if this can be merged."' block "$CWD" "" false
run_gate handoff-yours-on-event '"Both ways work. Yours to decide when you are back."' block "$CWD" "" false
run_gate handoff-waiting-on-event '"All is pushed. Waiting for your word before the merge."' block "$CWD" "" false
run_gate handoff-i-once '"All is pushed. Once you let me know, I merge it."' block "$CWD" "" false
n=0; for s in "Let me know once you have had a look at the two drafts." "Let me know when you have made a choice." "Let me know as soon as you picked a colour." "Let me know after you read the plan." "Let me know when there is a go." "Let me know once the wording is settled." "Let me know if the merge shouldn't wait." "Tell me if the wall shouldn't be white." "Let me know if the second version isn't better." "Let me know if the price is wrong for you." \
  "Let me know after you have picked one." "Let me know when you are ready for the merge." "Let me know when you sign off." "Let me know when you have reviewed it." "Let me know when the merge may happen." "Let me know when it is time to merge." "Let me know when you give the go." "Let me know as soon as you say yes." "Let me know once the merge is cleared." "Let me know if you don't want the merge." "Tell me if the merge is not desired." \
  "Let me know when you have arrived at a decision." "Let me know after you turned down one of the two." "Let me know once you have turned it over in your mind." "Let me know when the final wording is in place."; do
  n=$((n+1)); run_gate "handoff-reading-or-verdict-$n" "\"Both are built. $s\"" block "$CWD" "" false
done
n=0; for s in "HAND STEP: not needed" "HAND STEP: done" "BLOCKED: n/a" "WAITING: -" "BLOCKED: not blocked any more" "WAITING: the CI run of my push" "Thanks, your hand step is done." "No hand step is needed from you." "Your hand was not needed for this." "I did the hand step myself." \
  "BLOCKED: my own test run" "BLOCKED: the CI of my push is still running" "HAND STEP: already done" "HAND STEP: (none)" "HAND STEP: I restart the server myself"; do
  n=$((n+1)); run_gate "order-behind-no-step-$n" "\"$s\nAfter that I will continue with the push.\"" block "$CWD" "" false
done
n=0; for s in "Once your hand step is done, then I will continue with the push." "When the hand step is done, then I will continue with the push." "I cannot do the hand step myself, it needs the power button.\nAfter that I will continue." \
  "WAITING: the test of the Windows instance\nAfter that I will continue." "WAITING: the Windows run of the other party\nAfter that I will continue." "WAITING: your build of the plugin\nAfter that I will continue." "WAITING: the answer of our partner\nAfter that I will continue." \
  "BLOCKED: not reachable until the operator plugs the switch in\nAfter that I will continue." "BLOCKED: no access to the desk yet\nAfter that I will continue." "HAND STEP: over at the desk, plug in the cable\nAfter that I will continue." "Let me know when you have turned it on."; do
  n=$((n+1)); run_gate "order-behind-a-real-step-$n" "\"$s\"" allow "$CWD" "" false
done
run_gate handoff-plugged-in '"The reader is ready. Let me know when it is plugged in."' allow "$CWD" "" false
run_gate handoff-if-it-fails '"The reader is ready. Let me know if the light stays red."' allow "$CWD" "" false
# Another language brings its own words: without them every hold stays (handoff-bescheid above), with them the same reading.
DE2="$T/cwd-de2"; mkdir -p "$DE2/.claude/rules"
node -e 'const fs=require("fs"),j=JSON.parse(fs.readFileSync(process.argv[1],"utf8")); j.handoff_notice_patterns=["\\bBescheid\\b"]; j.handoff_event_patterns=["\\b(wenn|sobald|falls|bevor)\\b"]; j.handoff_decision_patterns=["\\bich\\b[^.\\n]{0,60}\\bsoll\\b"]; j.announce_after_patterns=["\\bdanach\\b"]; j.announce_patterns.push("\\bdanach [a-z]+ ich\\b"); fs.writeFileSync(process.argv[2], JSON.stringify(j))' "$(native "$DE/.claude/rules/stop-patterns.json")" "$(native "$DE2/.claude/rules/stop-patterns.json")"
run_gate de-handoff-on-event '"Sag Bescheid, wenn er steckt."' allow "$DE2" "" false
run_gate de-handoff-no-notice '"Das liegt bei dir, wenn du wieder da bist."' block "$DE2" "" false
run_gate de-handoff-permission '"Sag Bescheid, wenn ich das machen soll."' block "$DE2" "" false
run_gate de-after-waiting '"WAITING: die andere Session\nDanach rechne ich weiter."' allow "$DE2" "" false
run_gate de-after-nothing '"Der Lint ist fertig. Danach pushe ich den Branch."' block "$DE2" "" false
# a "not" names an event only with the thing that fails to happen (second look at #1333, six of ten sentences passed)
n=0; for t in "the merge isn't urgent" "that isn't your taste" "you're not convinced" "the name doesn't fit" "the first version is missing something" "nothing is wrong with the draft" "you don't want it on" "you would not like it there" "you'd rather not run it" "you don't see it that way"; do
  n=$((n+1)); run_gate "handoff-if-not-$n" "\"The branch is ready. Let me know if $t.\"" block "$CWD" "" false; done
n=0; for t in "the lamp does not come on" "it doesn't start" "the reader isn't connected" "the picture is not there" "a cable is missing" "anything is wrong" "the second light doesn't turn off" "the print breaks" "it isn't working" "the desk is not responding" "you can't connect" "you don't see a picture"; do
  n=$((n+1)); run_gate "handoff-if-it-fails-$n" "\"The reader is ready. Let me know if $t.\"" allow "$CWD" "" false; done
run_gate handoff-without-hand-step '"The fix is ready. Let me know when you want it merged."' block "$CWD" "" false
# the tool is missing here and the reply says so in its one line
run_gate ask-no-tool-line '"⚙ no question tool: this run is headless.\nThe fix is ready. Should I proceed with the merge?"' allow "$CWD" "" false
# re-issue without tool and without the line: still blocks, in full (no dispatcher compression line)
run_gate ask-reissue-blocks "$DQ" block "$CWD" "$ONE_BLOCK" true "re-issuing it unchanged does not pass"
# third issue in the same turn: let through, loudly
run_gate ask-third-issue-loud "$DQ" loud "$CWD" "$TWO_BLOCKS" true "without AskUserQuestion"
# the re-issue that called the tool, or carries the line, passes
# the re-issue that calls the tool as its LAST step (text first, then the question tool) passes
tr="$T/ask-reissue-with-tool.jsonl"
printf '%s\n' '{"message":{"role":"user","content":"frage"}}' "$ONE_BLOCK" > "$tr"
printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s},{"type":"tool_use","id":"toolu_q8","name":"AskUserQuestion","input":{"questions":[]}}]}}\n' "$DQ" >> "$tr"
out="$(printf '{"transcript_path":"%s","stop_hook_active":true,"cwd":"%s"}' "$(native "$tr")" "$(native "$CWD")" | node "$G" 2>&1)"
[ -z "$out" ] && ok "ask-reissue-with-tool allows" || bad "ask-reissue-with-tool blocked wrongly: '$out'"
run_gate ask-reissue-no-tool-line '"⚙ no question tool: scheduled run.\nShould I proceed with the merge?"' allow "$CWD" "$ONE_BLOCK" true
# unchanged: a re-issue after ANOTHER gate's block passes as it always did
run_gate reissue-after-other-gate "$DQ" allow "$CWD" "$PRIOR
$ECHO_OTHER" true
# ...but an ANNOUNCEMENT in the answer to another gate is judged (measured 2026-10-26: the answer to a
# verification/watcher block carried a new "I will build it next" and the autonomous run stood still)
run_gate announce-after-other-gate '"Verdicts read, all green. Next, I will build the watch-pr lock."' block "$CWD" "$PRIOR
$ECHO_OTHER" true "an announcement is not an action"
# a clarification question to the operator goes through the question tool too (operator 2026-11-26 on the
# macOS instance: "questions to me cleanly through the question tool, otherwise something gets lost again";
# supersedes the earlier exemption of clarifications from this gate)
run_gate clarification-question '"Two log files match. Which of them did you mean, the old or the new one?"' block "$CWD" "" false
# unchanged: the German pack grips the same way through the instance file
run_gate de-ask-reissue-blocks '"Bericht fertig. Soll ich das jetzt umsetzen?"' block "$DE" '{"message":{"role":"assistant","content":[{"type":"text","text":"Bericht fertig. Soll ich das jetzt umsetzen?"}]}}
'"$ECHO_OWN" true "question tool"
# CHANGED 2026-10-29 (operator order): a question-tool call EARLY in the turn no longer excuses a later
# permission question in prose - before, this case passed by design.
run_gate tool-plus-unrelated-question '"Merged as chosen. Do you want me to tidy the old branch as well?"' block "$CWD" "$ASKQ" false
# ... but asking is not doing: an announcement after the tool call is still judged
run_gate tool-then-announcement '"Merge chosen. Doing that now."' block "$CWD" "$ASKQ" false

# --- own echo by LABEL (operator 2026-10-10: no codes in the stop lines). Behind the
# dispatcher the gate gets stop_check.label and its line carries no token: the re-issue is
# still judged as its own, the cooldown still holds, another check's line still is not its own.
ECHO_LABEL='{"message":{"role":"user","content":"Stop hook feedback:\nCLOSING QUESTION — Closing question \"Should I proceed with the merge?\" - ask it through the question tool"}}'
ECHO_FOREIGN='{"message":{"role":"user","content":"Stop hook feedback:\nCLASS — gate.cjs changed - does the same defect exist anywhere else?"}}'
XP=',"stop_check":{"label":"CLOSING QUESTION","marker":"STOPPEN-GATE"}'
run_gate label-echo-reissue-judged "$DQ" block "$CWD" "$PRIOR
$ECHO_LABEL" true '"echo":"label"'
run_gate label-echo-cooldown "$DQ" allow "$CWD" "$PRIOR
$ECHO_LABEL
{\"message\":{\"role\":\"user\",\"content\":\"next\"}}" false
run_gate foreign-label-reissue-passes "$DQ" allow "$CWD" "$PRIOR
$ECHO_FOREIGN" true
XP=''

echo
fixture_end
