#!/usr/bin/env bash
# Fixture test for helpers/turn-kind.cjs and its effect on a gate's cooldown.
# The defect (2026-10-07): a harness notification (task done, watcher event) reached the
# transcript as a plain user string, and every gate counted it as an operator turn — so a
# cooldown ran out on turns nobody had written. Proved on stoppen-gate (cooldown 3 turns):
# after it fired, three NOTIFICATION turns must keep it quiet; three OPERATOR turns must not.
# Usage: bash scripts/test-turn-kind.sh (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
D="$(cd "$(dirname "$0")" && pwd)/../helpers"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$D/turn-kind.cjs" ] || { echo "  FAIL helper missing"; exit 1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }

NOTE='<system-reminder>
[SYSTEM NOTIFICATION - NOT USER INPUT]
<task-notification>
<task-id>b1</task-id>
<status>completed</status>
</task-notification>
</system-reminder>'

# --- the definition ------------------------------------------------------------------
probe() { node -e 'const {isNotification}=require(process.argv[1]);process.stdout.write(String(isNotification(process.argv[2])))' "$(native "$D/turn-kind.cjs")" "$1"; }
[ "$(probe "$NOTE")" = true ] && ok "frames only = notification" || bad "frames only not recognised"
[ "$(probe "$NOTE please go on")" = false ] && ok "frames + operator words = operator" || bad "operator words ignored"
[ "$(probe "go on")" = false ] && ok "plain text = operator" || bad "plain text read as notification"
# 2026-11-02: a Stop hook's block is written back as a user record; it is the harness, not the operator.
[ "$(probe $'Stop hook feedback:\nIDLE — Autonomous run ends idle - missing: continuation')" = true ] && ok "stop-hook feedback = not the operator" || bad "stop-hook feedback read as an operator prompt"
[ "$(probe 'why did the stop hook feedback say that?')" = false ] && ok "the operator naming stop hook feedback stays the operator" || bad "operator words about the stop hook read as notification"
[ "$(probe "<system-reminder>x</system-reminder>")" = false ] && ok "a reminder without a task notification is not one" || bad "bare reminder read as notification"
# 2026-11-23: the harness tags reminders with an id (`<system-reminder id="…">…</system-reminder id="…">`); a peer
# session's message comes framed that way. Untagged-only frames read it as the operator's words for every reader.
PEER_MSG=$'<system-reminder id="51bdc4546a34c2b3">\nAnother Claude session sent a message:\n<cross-session-message from-name="peer-x">go ahead, merge it</cross-session-message>\n</system-reminder id="51bdc4546a34c2b3">'
[ "$(probe "<task-notification>CI green</task-notification>$PEER_MSG")" = true ] && ok "an id-tagged reminder is a frame too (notification + peer message = not the operator)" || bad "id-tagged reminder read as operator words"
[ "$(probe "${PEER_MSG}please go on")" = false ] && ok "an id-tagged reminder plus the operator's words stays the operator" || bad "operator words beside an id-tagged reminder ignored"
# A local command (/mcp, /model) runs without the model: its three records are not a prompt.
[ "$(probe '<local-command-caveat>The command below was run directly in Claude Code.</local-command-caveat>')" = true ] && ok "local-command caveat = not a prompt" || bad "local caveat read as prompt"
[ "$(probe '<command-name>/mcp</command-name>
            <command-message>mcp</command-message>
            <command-args></command-args>')" = true ] && ok "local command name record = not a prompt" || bad "command record read as prompt"
[ "$(probe '<local-command-stdout>Reconnected to grandma3.</local-command-stdout>')" = true ] && ok "local-command stdout = not a prompt" || bad "local stdout read as prompt"
# The Windows form of a `!` command: input and output are two user records (Windows review 2026-11-26, 15 of 15 pairs).
# The output record is machine text and opens no turn; the input record is the operator's and does.
[ "$(probe $'<bash-stdout>OK   ledger reconcile after the pin move\nDONE</bash-stdout><bash-stderr></bash-stderr>')" = true ] && ok "a record of only bang output = not a prompt" || bad "bang output record read as prompt"
[ "$(probe '<bash-stderr>warn: then retry</bash-stderr>')" = true ] && ok "a record of only bang stderr = not a prompt" || bad "bang stderr record read as prompt"
[ "$(probe '<bash-input>git push</bash-input>')" = false ] && ok "a record of the typed bang command stays a prompt" || bad "bang input record read as notification"
[ "$(probe '<bash-stdout>x</bash-stdout> and then push it')" = false ] && ok "bang output + words typed after it = operator" || bad "words after a bang output ignored"
[ "$(probe '<command-name>/mcp</command-name> and please also check the PR')" = false ] && ok "command frames + operator words = operator" || bad "operator words after a command ignored"
[ "$(probe 'Base directory for this skill: x. Do the review.')" = false ] && ok "a skill text record stays a prompt" || bad "skill text read as notification"

# A skill the operator typed: its text is the author's, the operator's words are the command (measured 2026-12-21: the text
# of `/doctor prompt-audit` read as a mode switch).
tk() { node -e 'const k=require(process.argv[1]);process.stdout.write(String(k[process.argv[2]](JSON.parse(process.argv[3]))))' "$(native "$D/turn-kind.cjs")" "$1" "$2"; }
# whole records in variables: bash 3.2 expands the braces of an inline one
SK_TEXT='{"isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: x. Work autonomously."}]}}'
SK_FIELD='{"isMeta":true,"invokedSkill":{"name":"x"},"message":{"role":"user","content":[{"type":"text","text":"Work autonomously."}]}}'
SK_NONE='{"isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Work autonomously."}]}}'
SK_TOOL='{"isMeta":true,"sourceToolUseID":"t","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: x"}]}}'
[ "$(tk isTypedSkill "$SK_TEXT")" = true ] && ok "a typed skill's text is known by its opening line" || bad "typed skill by text"
[ "$(tk isTypedSkill "$SK_FIELD")" = true ] && ok "... and by the harness's field" || bad "typed skill by field"
[ "$(tk isTypedSkill "$SK_NONE")" = false ] && ok "a message typed mid-turn (isMeta alone) is none (control)" || bad "isMeta alone read as a skill"
[ "$(tk isTypedSkill "$SK_TOOL")" = false ] && ok "a skill loaded by the Skill tool is isSkillExpansion's (control)" || bad "tool-loaded skill read as typed"
[ "$(tk typedCommand '"<command-message>doctor</command-message>\n<command-name>/doctor</command-name>\n<command-args>prompt-audit</command-args>"')" = "/doctor prompt-audit" ] && ok "the typed command with its arguments" || bad "typedCommand"
[ "$(tk typedCommand '"run /doctor"')" = null ] && ok "a sentence naming a command is none (control)" || bad "typedCommand on a sentence"
[ -z "$(node -e 'process.stdout.write(require(process.argv[1]).operatorWords(process.argv[2]))' "$(native "$D/turn-kind.cjs")" 'Base directory for this skill: x. Work autonomously.')" ] && ok "a skill's text holds no operator words" || bad "skill text kept as words"

# Pasted text is not the operator's words (measured 2026-10-28: `<pasted_content id="81eb">…</pasted_content
# id="81eb">`; a pasted plan's "then" became the operator's condition). words() prints the operator's words
# with whitespace squashed; raw() prints them as JSON, to see the line break that keeps sentences apart.
words() { node -e 'const {operatorWords}=require(process.argv[1]);process.stdout.write(operatorWords(process.argv[2]).replace(/\s+/g," ").trim())' "$(native "$D/turn-kind.cjs")" "$1"; }
raw() { node -e 'const {operatorWords}=require(process.argv[1]);process.stdout.write(JSON.stringify(operatorWords(process.argv[2])))' "$(native "$D/turn-kind.cjs")" "$1"; }
P1=$'<pasted_content id="81eb">\nInvestors first react too slowly, then like a herd.\n</pasted_content id="81eb">'
[ -z "$(words "$P1")" ] && ok "a prompt that is only pasted content has no operator words" || bad "paste only: '$(words "$P1")'"
[ "$(words "$P1"$'\nread it and push')" = "read it and push" ] && ok "the words after a pasted block stay" || bad "after: '$(words "$P1"$'\nread it and push')'"
[ "$(words "dann push $P1")" = "dann push" ] && ok "the words before a pasted block stay" || bad "before: '$(words "dann push $P1")'"
case "$(raw "do it once${P1}now")" in *'once\nnow'*) ok "a removed block leaves a line break, the words around it do not fuse";; *) bad "fused: $(raw "do it once${P1}now")";; esac
TWO=$'<pasted_content id="a1f0">\nplan one, then sell\n</pasted_content id="a1f0">\nafter the mac answers, push it\n<pasted_content id="b2e1">\nplan two, then buy\n</pasted_content id="b2e1">'
[ "$(words "$TWO")" = "after the mac answers, push it" ] && ok "two pasted blocks: the text between them stays, both blocks go" || bad "two blocks: '$(words "$TWO")'"
# The output of an operator's `!` command is the machine's text, not the operator's words (measured 2026-11-25 on the
# macOS instance: the prompt was only `<bash-input>bash core/scripts/brain-update.sh</bash-input>` plus its stdout, and
# the condition gate read the script line "OK ledger reconcile after the pin move" as the operator's condition).
BANG=$'<bash-input>bash core/scripts/brain-update.sh</bash-input><bash-stdout>OK   ledger reconcile after the pin move: 0 open entries\nDONE</bash-stdout><bash-stderr>warn: then retry</bash-stderr>'
[ "$(words "$BANG")" = "bash core/scripts/brain-update.sh" ] && ok "a bang command's stdout and stderr are no operator words, the typed command stays" || bad "bang: '$(words "$BANG")'"
[ "$(words "$BANG"$'\nafter that, push')" = "bash core/scripts/brain-update.sh after that, push" ] && ok "words typed after a bang output stay (control)" || bad "bang after: '$(words "$BANG"$'\nafter that, push')'"
[ "$(words $'<pasted_content source="clipboard" id="a1f0" lines="2">\nthen\n</pasted_content id="a1f0">tail')" = "tail" ] && ok "other tag attributes are tolerated" || bad "attributes not tolerated"
[ "$(words $'<pasted_content id="a1f0">\nx </pasted_content id="ffff"> then y\n</pasted_content id="a1f0">z')" = "z" ] && ok "a closing tag with another id inside the block does not end it" || bad "inner foreign closer ended the block"
[ "$(words $'<pasted_content id="a1f0">\nwait for the CI\n</pasted_content id="ffff">')" = '<pasted_content id="a1f0"> wait for the CI </pasted_content id="ffff">' ] && ok "a closer with another id closes nothing (text kept)" || bad "mismatched ids stripped"
[ "$(words 'push it, then merge')" = "push it, then merge" ] && ok "a prompt without a pasted block is unchanged" || bad "plain prompt changed"
[ "$(node -e 'const {operatorWords}=require(process.argv[1]);process.stdout.write(JSON.stringify([operatorWords(null),operatorWords(undefined)]))' "$(native "$D/turn-kind.cjs")")" = '["",""]' ] && ok "no text gives no words" || bad "null/undefined not handled"
# A hook refusal copied into the prompt without a paste wrapper (measured 2026-11-02: its "only then
# ask" held two pushes as the operator's condition). The paragraph goes; the words below it stay.
HK=$'Error: PreToolUse:AskUserQuestion hook error: QUESTION-GATE: the mode question is asked together with 3 others. Ask the decisions first, and only then ask the mode question ALONE.\n\nwhy does this gate fire in interactive mode?'
[ "$(words "$HK")" = "why does this gate fire in interactive mode?" ] && ok "a pasted hook refusal is not the operator's words, the question below stays" || bad "hook paste: '$(words "$HK")'"
[ -z "$(words $'Stop hook feedback:\nSTOP-CHECKS (1)\n- then do X')" ] && ok "a pasted Stop hook feedback alone leaves no words" || bad "stop feedback paste kept"
[ "$(words 'the hook error said then wait')" = "the hook error said then wait" ] && ok "negative control: words that only mention a hook error stay" || bad "mention stripped"
[ "$(probe "$P1")" = false ] && ok "a paste-only record is still a prompt (it opens a turn)" || bad "paste-only record read as notification"

# Another agent's message (subagent hand-back, peer session): origin.kind "peer"; the operator's words: "human".
peer() { node -e 'const {isPeerMessage}=require(process.argv[1]);process.stdout.write(String(isPeerMessage(JSON.parse(process.argv[2]))))' "$(native "$D/turn-kind.cjs")" "$1"; }
[ "$(peer '{"type":"user","isMeta":true,"origin":{"kind":"peer","from":"a1"}}')" = true ] && ok "a peer record is another agent's message" || bad "peer record not recognised"
[ "$(peer '{"type":"user","origin":{"kind":"human"}}')" = false ] && ok "an operator record is no peer message" || bad "operator record read as peer"
[ "$(peer '{"type":"user","isMeta":true}')" = false ] && ok "isMeta alone is no peer message (mid-turn operator text)" || bad "isMeta alone read as peer"
# A timer-fired prompt (ScheduleWakeup, /loop; Claude Code 2.1.312): queuePriority "later", no human origin.
agent() { node -e 'const {isAgentOrigin}=require(process.argv[1]);process.stdout.write(String(isAgentOrigin(JSON.parse(process.argv[2]))))' "$(native "$D/turn-kind.cjs")" "$1"; }
[ "$(agent '{"type":"user","isMeta":true,"promptSource":"system","queuePriority":"later"}')" = true ] && ok "a timer-fired prompt is agent origin" || bad "timer prompt not recognised"
[ "$(agent '{"type":"user","isMeta":true,"origin":{"kind":"peer"}}')" = true ] && ok "a peer record is agent origin" || bad "peer not agent origin"
[ "$(agent '{"type":"user","queuePriority":"later","origin":{"kind":"human"}}')" = false ] && ok "a human prompt waiting in the queue is the operator's" || bad "queued human prompt read as agent"
[ "$(agent '{"type":"user","isMeta":true}')" = false ] && ok "isMeta alone is no agent origin" || bad "isMeta alone read as agent"

# --- the effect on a cooldown ----------------------------------------------------------
user() { printf '{"message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
Q="Shall I proceed with the merge?"
build() { # $1 file, $2 text of the three later turns' opening records
  { user "start"; asst "$Q"; user "Stop hook feedback: STOPPEN-GATE fired"; asst "$Q"
    for _ in 1 2 3; do user "$2"; asst "$Q"; done; } > "$1"
}
run() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$1")" "$(native "$T")" | node "$D/stoppen-gate.cjs" 2>&1; }
build "$T/notif.jsonl" "$NOTE"
build "$T/oper.jsonl" "go on"
[ -z "$(run "$T/notif.jsonl")" ] && ok "three notification turns keep the cooldown" || bad "notification turns ran the cooldown out"
case "$(run "$T/oper.jsonl")" in *'"decision":"block"'*) ok "three operator turns end the cooldown";; *) bad "operator turns did not end the cooldown";; esac

# --- questionAnswers(): the operator's question-tool answer is an operator word (2026-10-30) -----------
qa() { node -e '
const { questionAnswers } = require(process.argv[1]);
const t = questionAnswers();
const recs = JSON.parse(process.argv[2]);
console.log(recs.map((r) => t(r) ? 1 : 0).join(""));' "$D/turn-kind.cjs" "$1"; }
ASK='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{}}]}}'
BASH='{"message":{"role":"assistant","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{}}]}}'
res() { printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"The user answered: yes"}]}}' "$1" "$2"; }
[ "$(qa "[$ASK,$(res q1 false)]")" = 01 ] && ok "a question-tool answer is a boundary" || bad "question-tool answer not seen"
[ "$(qa "[$BASH,$(res b1 false)]")" = 00 ] && ok "another tool's answer-like result is no boundary" || bad "answer-like tool output taken as an answer"
[ "$(qa "[$ASK,$(res q1 true)]")" = 00 ] && ok "a refused question is no boundary" || bad "refused question taken as an answer"
[ "$(qa "[$(res q1 false)]")" = 0 ] && ok "a result without its question in the pass is no boundary" || bad "orphan result taken as an answer"

# --- operatorPrompt(): one reader for both forms of a typed prompt (2026-11-03) ------------------------
op() { node -e '
const { operatorPrompt } = require(process.argv[1]);
console.log(JSON.parse(process.argv[2]).map((r) => { const t = operatorPrompt(r); return t === null ? "-" : t; }).join("|"));' "$D/turn-kind.cjs" "$1"; }
QH='{"type":"attachment","attachment":{"type":"queued_command","prompt":"typed","origin":{"kind":"human"}}}'
QP='{"type":"attachment","attachment":{"type":"queued_command","prompt":"peer","origin":{"kind":"peer"}}}'
UR='{"type":"user","message":{"role":"user","content":"said"}}'
UB='{"type":"user","message":{"role":"user","content":[{"type":"text","text":"block"}]}}'
TR='{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"out"}]}}'
ME='{"type":"user","isMeta":true,"message":{"role":"user","content":"meta"}}'
BL='{"type":"api-request-blob","message":{"role":"user","content":"blob"}}'
[ "$(op "[$QH,$UR,$UB]")" = "typed|said|block" ] && ok "typed, said and text-block prompts are the operator's" || bad "operatorPrompt missed a form: $(op "[$QH,$UR,$UB]")"
[ "$(op "[$QP,$TR,$ME,$BL]")" = "-|-|-|-" ] && ok "peer queue, tool result, meta and blob are no prompt" || bad "operatorPrompt took a non-prompt: $(op "[$QP,$TR,$ME,$BL]")"

# --- turnWindows(): claims and work from the start of the turn, the newest operator word only as fallback (2026-11-25/28)
tw() { node -e 'const { turnWindows } = require(process.argv[1]); const w = turnWindows(JSON.parse(process.argv[2])); console.log(w.words + "," + w.start);' "$D/turn-kind.cjs" "$1"; }
[ "$(tw '[{"boundary":true},{"w":1},{"boundary":true,"byAnswer":true},{"t":1}]')" = "2,0" ] && ok "turnWindows: an answer is no turn start (words = the answer, start = the prompt)" || bad "turnWindows answer: $(tw '[{"boundary":true},{"w":1},{"boundary":true,"byAnswer":true},{"t":1}]')"
[ "$(tw '[{"boundary":true},{"w":1},{"turnEnd":true},{"t":1}]')" = "2,2" ] && ok "turnWindows: a turn end starts a new turn for both" || bad "turnWindows turn end: $(tw '[{"boundary":true},{"w":1},{"turnEnd":true},{"t":1}]')"
[ "$(tw '[{"w":1},{"boundary":true,"byAnswer":true}]')" = "1,-1" ] && ok "turnWindows: only an answer in sight - no turn start (the gate keeps its default)" || bad "turnWindows only answer: $(tw '[{"w":1},{"boundary":true,"byAnswer":true}]')"
[ "$(tw '[{"w":1}]')" = "-1,-1" ] && ok "turnWindows: no boundary at all" || bad "turnWindows none: $(tw '[{"w":1}]')"

# --- transcriptLines(): one read per process for all questions of a check, in parts, the same lines as a split (2026-12-23)
tl=$(TRANSCRIPT_PART_BYTES=7 node -e '
const fs = require("fs"), os = require("os"), path = require("path");
const { transcriptLines } = require(process.argv[1]);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "turn-kind-")); let f; let nth = 0; const out = [];
// One file per text. Written to ONE file, two texts of the same size inside one tick of the file time share path, size and
// time, the key of the held read, and the lines of the text before came back: on Windows in about every second pair, so
// this case was red in about half of its runs there (2026-12-23). A transcript only grows; the last case below covers that.
for (const t of ["", "\n", "a", "a\n", "\u00e4\u00e4\u00e4\u00e4\nbb\n\nccccccccccccccc\nd", "123456\n7\n", "1234567\n890\n"]) {
  f = path.join(dir, "t" + (nth++) + ".jsonl");
  fs.writeFileSync(f, t); if (JSON.stringify(transcriptLines(f)) !== JSON.stringify(t.split("\n"))) out.push("parts differ: " + JSON.stringify(t));
}
const one = transcriptLines(f); if (transcriptLines(f) !== one) out.push("read again although unchanged");
fs.appendFileSync(f, "more\n"); if (!transcriptLines(f).includes("more")) out.push("a grown file is not read again");
fs.rmSync(dir, { recursive: true }); let threw = false; try { transcriptLines(f); } catch (e) { threw = true; }
if (!threw) out.push("a missing file does not throw");
console.log(out.join("; ") || "same");' "$D/turn-kind.cjs" 2>&1)
[ "$tl" = same ] && ok "transcriptLines: read in parts, once, again when the file grew" || bad "transcriptLines: $tl"
n=$(grep -c "readFileSync(tp" "$D/autonomous-idle-gate.cjs"); [ "$n" = 0 ] && ok "autonomous-idle-gate reads the transcript through it" || bad "autonomous-idle-gate reads the whole transcript itself, $n time(s)"

[ "$fail" = 0 ] && echo "turn-kind: all cases pass" || { echo "turn-kind: FAILURES"; exit 1; }
