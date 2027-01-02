#!/usr/bin/env bash
# Fixtures for helpers/commitment-carrier-gate.cjs — real promise shapes from 2026-10-26 (translated where
# German): a promise answered by a protocol entry must block, a promise answered by a gate must pass.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
gate="$here/../helpers/commitment-carrier-gate.cjs"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
mkdir -p "$tmp/.claude/rules"
# instance phrasing comes from data: a made-up instance word stands in for a second language
printf '{"patterns":["\\\\bhenceforth\\\\b"],"first_person":["\\\\b(I|we)\\\\b"]}\n' > "$tmp/.claude/rules/commitments.json"

turn() {   # turn <file> <user text> <assistant-json-content...>
  local f=$1; shift
  { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(node -e 'console.log(JSON.stringify(process.argv[1]))' "$1")"; shift
    for c in "$@"; do printf '{"type":"assistant","message":{"role":"assistant","content":%s}}\n' "$c"; done; } > "$f"
}
txt() { node -e 'console.log(JSON.stringify([{type:"text",text:process.argv[1]}]))' "$1"; }
wr()  { node -e 'console.log(JSON.stringify([{type:"tool_use",name:"Write",input:{file_path:process.argv[1],content:process.argv[2]}}]))' "$1" "$2"; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }   # OS-3
run() { printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$1")" "$(native "$tmp")" | node "$gate"; }
expect() {   # expect <label> block|pass <output>
  if [ "$2" = block ]; then case "$3" in *'"decision":"block"'*) echo "ok   $1";; *) echo "FAIL $1 (expected block)"; fail=1;; esac
  else case "$3" in *'"decision":"block"'*) echo "FAIL $1 (expected pass)"; fail=1;; *) echo "ok   $1";; esac; fi
}

turn "$tmp/a.jsonl" "why did you not restart?" "$(txt 'Henceforth I keep the watcher running while onPC runs.')" \
  "$(wr "$tmp/docs/maintenance/feedback-protocol.md" 'watcher runs while onPC runs')"
expect "real case: promise carried only by a feedback-protocol entry blocks" block "$(run "$tmp/a.jsonl")"

turn "$tmp/b.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" \
  "$(wr "$tmp/mcp/src/x.md" 'never open a window')"
expect "English promise with only a doc write blocks" block "$(run "$tmp/b.jsonl")"

turn "$tmp/c.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" \
  "$(wr "$tmp/core/helpers/no-window-gate.cjs" '// refuse any command that would open a window on the operator machine')"
expect "promise carried by a gate written this turn passes" pass "$(run "$tmp/c.jsonl")"

turn "$tmp/d.jsonl" "x" "$(txt 'Henceforth we keep the watcher running.')" \
  "$(wr "$tmp/.claude/rules/stop-checks.json" '{"checks":[{"label":"WATCHER keeps running"}]}')"
expect "instance-phrased promise carried by gate data (.claude/rules/*.json) passes" pass "$(run "$tmp/d.jsonl")"

turn "$tmp/e.jsonl" "x" "$(txt 'The detector will report it from now on.')"
expect "negative control: a sentence about a tool is no promise" pass "$(run "$tmp/e.jsonl")"

turn "$tmp/f.jsonl" "x" "$(txt 'The rule says "henceforth I never again", quoted.')"
expect "negative control: a quoted mention is no promise" pass "$(run "$tmp/f.jsonl")"
turn "$tmp/f2.jsonl" "x" "$(txt 'The rule says „henceforth I never again", and the note "x" stays.')"
expect "negative control: a low opening quote closed with the typed straight one is a quote" pass "$(run "$tmp/f2.jsonl")"

turn "$tmp/g.jsonl" "old turn" "$(wr "$tmp/core/helpers/no-window-gate.cjs" 'never open a window operator machine')"
printf '{"type":"user","message":{"role":"user","content":"new turn"}}\n{"type":"assistant","message":{"role":"assistant","content":%s}}\n' "$(txt 'From now on I never open a window on the operator machine.')" >> "$tmp/g.jsonl"
expect "a gate written in an EARLIER turn does not carry this turn's promise" block "$(run "$tmp/g.jsonl")"

# 2026-10-28: the WRITE is the promise. A rule written straight into memory with a reply that has no future
# word passed (operator: "a note … is not enough, we need mechanically binding ways of working").
ed() { node -e 'console.log(JSON.stringify([{type:"tool_use",name:"Edit",input:{file_path:process.argv[1],old_string:process.argv[2],new_string:process.argv[3]}}]))' "$1" "$2" "$3"; }
mem="$tmp/.claude/projects/p/memory"
printf '{"patterns":["\\\\bhenceforth\\\\b"],"first_person":["\\\\b(I|we)\\\\b"],"rule_words":["\\\\bforbidden\\\\b"],"carrier_words":["Held by"]}\n' > "$tmp/.claude/rules/commitments.json"
turn "$tmp/h.jsonl" "why must I flash?" "$(txt 'I add the rule there.')" \
  "$(wr "$mem/bench-flash.md" 'Who flashes: the AI, never a command block for the operator.')"
expect "real case: a rule written into memory, no mechanism this turn, blocks" block "$(run "$tmp/h.jsonl")"
mkdir -p "$tmp/core/helpers"; printf '// gate\n' > "$tmp/core/helpers/flash-gate.cjs"
turn "$tmp/i.jsonl" "x" "$(wr "$mem/bench-flash.md" 'Never hand over the flash command. Carrier: core/helpers/flash-gate.cjs')"
expect "a written rule naming an EXISTING mechanism file as its carrier passes" pass "$(run "$tmp/i.jsonl")"
turn "$tmp/j.jsonl" "x" "$(wr "$mem/bench-flash.md" 'Never hand over the flash command. Carrier: core/helpers/missing-gate.cjs')"
expect "a carrier line naming a file that does not exist blocks" block "$(run "$tmp/j.jsonl")"
turn "$tmp/k.jsonl" "x" "$(wr "$mem/bench-flash.md" 'Never hand over the flash command.')" \
  "$(wr "$tmp/core/helpers/flash-gate.cjs" '// refuse the flash command block')"
expect "a rule written together with a mechanism in the same turn passes" pass "$(run "$tmp/k.jsonl")"
turn "$tmp/l.jsonl" "x" "$(wr "$mem/MEMORY.md" '- [Bench flash](bench-flash.md) - never by the operator')"
expect "the memory index (one pointer line) is exempt" pass "$(run "$tmp/l.jsonl")"
turn "$tmp/m.jsonl" "x" "$(ed "$mem/bench-flash.md" 'Never hand over the flash command.' $'Never hand over the flash command.\nMeasured on the bench, 2026-10-28.')"
expect "an Edit that only repeats an old rule line as context passes" pass "$(run "$tmp/m.jsonl")"
# 2026-11-06: a rule line the turn wrote and then reworded counts only while the file still holds it.
mkdir -p "$mem"; printf 'Who flashes: the AI.\n' > "$mem/reworded.md"; printf 'Who flashes: the AI, never a command block.\n' > "$mem/kept.md"
turn "$tmp/m2.jsonl" "x" "$(wr "$mem/reworded.md" 'Who flashes: the AI, never a command block.')"
expect "a rule line written and then reworded (gone from the file) passes" pass "$(run "$tmp/m2.jsonl")"
turn "$tmp/m3.jsonl" "x" "$(wr "$mem/kept.md" 'Who flashes: the AI, never a command block.')"
expect "negative control: the same line still in the file blocks" block "$(run "$tmp/m3.jsonl")"
turn "$tmp/n.jsonl" "x" "$(wr "$tmp/AGENTS.md" 'Flashing by hand is forbidden for the operator.')"
expect "instance rule word (data) in a prose file blocks" block "$(run "$tmp/n.jsonl")"
turn "$tmp/o.jsonl" "x" "$(wr "$tmp/AGENTS.md" 'Flashing by hand is forbidden. Held by: core/helpers/flash-gate.cjs')"
expect "instance carrier word (data) naming an existing mechanism passes" pass "$(run "$tmp/o.jsonl")"

# 2026-10-28: a later text that takes the promise back clears it (the block message names that way out;
# without this the earlier sentence blocked every stop again)
turn "$tmp/p.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" "$(txt 'I take that back: it is not guaranteed until the gate is pinned.')"
expect "a promise taken back in a later text of the same turn passes" pass "$(run "$tmp/p.jsonl")"
turn "$tmp/q.jsonl" "x" "$(txt 'I take that back.')" "$(txt 'From now on I never open a window on the operator machine.')"
expect "a promise made AFTER a retraction still blocks" block "$(run "$tmp/q.jsonl")"

# 2026-10-30: the operator's answer through the question tool is an operator word. Every answer of that day came
# that way; the turn reached back past a compaction and the gate blocked every stop on an old promise (a loop).
ask() { node -e 'console.log(JSON.stringify([{type:"tool_use",id:process.argv[1],name:process.argv[2],input:{}}]))' "$1" "$2"; }
res() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"The user answered: yes, go on"}]}}\n' "$1" "$2"; }
promise="$(txt 'From now on I never open a window on the operator machine.')"
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":%s}}\n' "$1"; }
turn "$tmp/r.jsonl" "x" "$promise" "$(ask q1 AskUserQuestion)"; res q1 false >> "$tmp/r.jsonl"; asst "$(txt 'Done.')" >> "$tmp/r.jsonl"
# A question does not end the turn: no Stop runs between a question and its answer (Windows review 2026-11-26, 590 answered
# questions, 0 stops in between, probe P1), so the promise before it is judged at this turn's stop - it was judged by none.
expect "a promise before a question-tool answer is judged at the turn's own stop" block "$(run "$tmp/r.jsonl")"
turn "$tmp/s.jsonl" "x" "$promise" "$(ask b1 Bash)"; res b1 false >> "$tmp/s.jsonl"; asst "$(txt 'Done.')" >> "$tmp/s.jsonl"
expect "another tool's result that reads like an answer is no boundary" block "$(run "$tmp/s.jsonl")"
turn "$tmp/t.jsonl" "x" "$promise" "$(ask q2 AskUserQuestion)"; res q2 true >> "$tmp/t.jsonl"; asst "$(txt 'Done.')" >> "$tmp/t.jsonl"
expect "a refused question (error result) is no boundary" block "$(run "$tmp/t.jsonl")"
turn "$tmp/u.jsonl" "x" "$(ask q3 AskUserQuestion)"; res q3 false >> "$tmp/u.jsonl"; asst "$promise" >> "$tmp/u.jsonl"
expect "a promise AFTER a question-tool answer still blocks" block "$(run "$tmp/u.jsonl")"
# 2026-11-25 (macOS instance, held twice): the mechanism was written in the turn BEFORE a question; the promise came
# after the answer. The answer arrives inside the turn: it bounds which promises are new, not what the turn built.
gatew="$(wr "$tmp/core/helpers/no-window-gate.cjs" '// refuse any command that would open a window on the operator machine')"
turn "$tmp/v.jsonl" "stop measuring" "$gatew" "$(ask q4 AskUserQuestion)"; res q4 false >> "$tmp/v.jsonl"; asst "$promise" >> "$tmp/v.jsonl"
expect "a mechanism written before the question carries the promise after the answer" pass "$(run "$tmp/v.jsonl")"
tend() { printf '{"type":"system","subtype":"turn_duration","durationMs":1}\n'; }
turn "$tmp/w.jsonl" "stop measuring" "$gatew"; tend >> "$tmp/w.jsonl"
printf '{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"}}\n' >> "$tmp/w.jsonl"; asst "$promise" >> "$tmp/w.jsonl"
expect "control: a mechanism of an ENDED turn carries nothing in the next one" block "$(run "$tmp/w.jsonl")"
turn "$tmp/x.jsonl" "x" "$promise"; tend >> "$tmp/x.jsonl"
printf '{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"}}\n' >> "$tmp/x.jsonl"; asst "$(txt 'Done.')" >> "$tmp/x.jsonl"
expect "a promise of an ended turn is not judged again in a turn a notification opened" pass "$(run "$tmp/x.jsonl")"
# Windows review 2026-11-26, probe P6: no prompt and no turn end in the tail - the window falls back to the newest operator
# word like every other gate, so a mechanism before the answer does not carry a promise after it (the tail may cut a turn)
{ asst "$gatew"; asst "$(ask q5 AskUserQuestion)"; } > "$tmp/y.jsonl"; res q5 false >> "$tmp/y.jsonl"; asst "$promise" >> "$tmp/y.jsonl"
expect "no turn start in the tail: the window falls back to the newest operator word" block "$(run "$tmp/y.jsonl")"
# Probe P7, the harness contract (turn-kind.cjs isTurnEnd): the turn end is written AFTER the Stop hooks. A transcript whose
# last record is one is an ended turn - nothing in it is judged. Fixed here so a change of that contract shows.
turn "$tmp/z.jsonl" "x" "$promise"; tend >> "$tmp/z.jsonl"
expect "contract: a turn end as the last record means the turn is over (the gate passes)" pass "$(run "$tmp/z.jsonl")"
# Windows review of #676 (2026-11-28), probe F2: an offer ("if you say yes, from now on I will ...") the answer declined
# leaves nothing to carry; the same offer answered yes still needs its mechanism (turn-kind.cjs settleByAnswer).
resv() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(node -e 'console.log(JSON.stringify(process.argv[1]))' "$2")"; }
offer="$(txt 'If you say yes, from now on I will run the lint before every push.')"
turn "$tmp/f2.jsonl" "x" "$offer" "$(ask q6 AskUserQuestion)"; resv q6 'User has answered your questions: "Lint before every push?"="No, not needed". You can now continue.' >> "$tmp/f2.jsonl"; asst "$(txt 'Understood, nothing changes.')" >> "$tmp/f2.jsonl"
expect "an offer the answer declined leaves nothing to carry (F2)" pass "$(run "$tmp/f2.jsonl")"
turn "$tmp/f2y.jsonl" "x" "$offer" "$(ask q7 AskUserQuestion)"; resv q7 'User has answered your questions: "Lint before every push?"="Yes". You can now continue.' >> "$tmp/f2y.jsonl"; asst "$(txt 'Understood.')" >> "$tmp/f2y.jsonl"
expect "control: the same offer answered yes still needs its mechanism (F2)" block "$(run "$tmp/f2y.jsonl")"
turn "$tmp/f2p.jsonl" "x" "$(txt 'From now on I will run the lint before every push.')" "$(ask q8 AskUserQuestion)"; resv q8 'User has answered your questions: "Anything else?"="No". You can now continue.' >> "$tmp/f2p.jsonl"; asst "$(txt 'Done.')" >> "$tmp/f2p.jsonl"
expect "control: a plain promise is not settled by an unrelated no (F2)" block "$(run "$tmp/f2p.jsonl")"

# 2026-11-06 (macOS instance, held three times): the sentence names the mechanism file written this turn, but prose and
# code share no word (another language) - the file name carries it; a write to another mechanism file does not.
turn "$tmp/n1.jsonl" "x" "$(txt 'Henceforth I build quorvlast into the open-items-gate, so its blenvor names the plimfiles.')" \
  "$(wr "$tmp/core/helpers/open-items-gate.cjs" '// seen-file, per key: waiting-map yes|no')"
expect "a sentence naming the mechanism file written this turn passes" pass "$(run "$tmp/n1.jsonl")"
turn "$tmp/n2.jsonl" "x" "$(txt 'Henceforth I build quorvlast into the open-items-gate, so its blenvor names the plimfiles.')" \
  "$(wr "$tmp/core/helpers/unrelated-thing-gate.cjs" '// seen-file, per key: waiting-map yes|no')"
expect "negative control: another mechanism file does not carry it" block "$(run "$tmp/n2.jsonl")"


# 2026-12-03 (Windows instance, three stops in a row): a mechanism written through the SHELL counted as no write; a project
# folder in the operator's language was no mechanism path; the block named no retraction sentence the gate accepts.
sh_() { node -e 'console.log(JSON.stringify([{type:"tool_use",name:"Bash",input:{command:process.argv[1]}}]))' "$1"; }
turn "$tmp/s1.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" \
  "$(sh_ "printf '%s' '// refuse any command that would open a window on the operator machine' > $tmp/core/helpers/no-window-gate2.cjs")"
expect "promise carried by a gate written through a shell redirection passes" pass "$(run "$tmp/s1.jsonl")"
turn "$tmp/s2.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" \
  "$(sh_ "cat $tmp/core/helpers/no-window-gate.cjs")"
expect "a shell READ of a mechanism file carries nothing (control)" block "$(run "$tmp/s2.jsonl")"
turn "$tmp/s3.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" \
  "$(wr "$tmp/projekt/skripte/window-guard.py" '# refuse any command that would open a window on the operator machine')"
expect "a project folder outside MECH is no mechanism without instance data (control)" block "$(run "$tmp/s3.jsonl")"
mkdir -p "$tmp/.claude/rules"
if [ -f "$tmp/.claude/rules/commitments.json" ]; then cp "$tmp/.claude/rules/commitments.json" "$tmp/cj.bak"; fi
printf '{"mechanism_paths": ["/skripte/[^/]+\\\\.py$"]}\n' > "$tmp/.claude/rules/commitments.json"
expect "... with commitments.json mechanism_paths it carries the promise" pass "$(run "$tmp/s3.jsonl")"
if [ -f "$tmp/cj.bak" ]; then mv "$tmp/cj.bak" "$tmp/.claude/rules/commitments.json"; else rm -f "$tmp/.claude/rules/commitments.json"; fi
out="$(run "$tmp/s2.jsonl")"
case "$out" in *'I take that back - it is not guaranteed.'*) echo "  OK  the block names an accepted retraction sentence";; *) echo "  FAIL the block names no accepted retraction sentence"; fail=1;; esac
turn "$tmp/s4.jsonl" "x" "$(txt 'From now on I never open a window on the operator machine.')" "$(txt 'I take that back - it is not guaranteed.')"
expect "the sentence the block names is read as a retraction" pass "$(run "$tmp/s4.jsonl")"
# 2026-12-05: a promise bounded by this session or run is no lasting promise (a test-run sentence was held), and an
# unbounded one stays held (control); an instance adds its language as data.
turn "$tmp/u1.jsonl" "x" "$(txt 'For the rest of this session I no longer report such attempts one by one.')"
expect "a promise bounded by this session passes" pass "$(run "$tmp/u1.jsonl")"
turn "$tmp/u2.jsonl" "x" "$(txt 'From now on I no longer report such attempts one by one.')"
expect "the same promise without the bound blocks (control)" block "$(run "$tmp/u2.jsonl")"
cp "$tmp/.claude/rules/commitments.json" "$tmp/cj2.bak"
printf '{"patterns":["\\\\bhenceforth\\\\b"],"first_person":["\\\\b(I|we)\\\\b"],"session_scope_patterns":["\\\\bzzsessionzz\\\\b"]}\n' > "$tmp/.claude/rules/commitments.json"
turn "$tmp/u3.jsonl" "x" "$(txt 'Henceforth zzsessionzz I keep the watcher running.')"
expect "an instance session bound (data) passes" pass "$(run "$tmp/u3.jsonl")"
mv "$tmp/cj2.bak" "$tmp/.claude/rules/commitments.json"
# 2026-12-07 (macOS instance, three holds in one session): the promise stood only in a reply a Stop check had held; the
# re-issued reply dropped it, and the gate quoted it again from the held draft of the same turn.
hold() { printf '{"type":"user","message":{"role":"user","content":"Stop hook feedback:\\nEMPTY PROMISE - x"}}\n'; }
turn "$tmp/h1.jsonl" "why did you stop?" "$promise"; hold >> "$tmp/h1.jsonl"; asst "$(txt 'The released items now carry your word in the ledger.')" >> "$tmp/h1.jsonl"
expect "a promise only in the held draft is not quoted against the rewritten reply" pass "$(run "$tmp/h1.jsonl")"
turn "$tmp/h2.jsonl" "why did you stop?" "$promise"; hold >> "$tmp/h2.jsonl"; asst "$promise" >> "$tmp/h2.jsonl"
expect "control: the re-issue that repeats the promise still blocks" block "$(run "$tmp/h2.jsonl")"
turn "$tmp/h3.jsonl" "why did you stop?" "$gatew" "$(txt 'Done.')"; hold >> "$tmp/h3.jsonl"; asst "$promise" >> "$tmp/h3.jsonl"
expect "a mechanism written before the hold still carries the re-issued promise" pass "$(run "$tmp/h3.jsonl")"
# Windows review of #871 (P1/P4): an UNRELATED check's hold answered by a fragment does not erase the promise the
# operator already read - only this gate's own hold replaces the draft
other() { printf '{"type":"user","message":{"role":"user","content":"Stop hook feedback:\\nCAUSE - name the cause"}}\n'; }
turn "$tmp/h4.jsonl" "why did you stop?" "$promise"; other >> "$tmp/h4.jsonl"; asst "$(txt 'Cause: missing path.')" >> "$tmp/h4.jsonl"
expect "another check's hold answered by a fragment: the promise still blocks" block "$(run "$tmp/h4.jsonl")"
turn "$tmp/h5.jsonl" "why did you stop?" "$(txt 'Draft one.')" ; other >> "$tmp/h5.jsonl"; asst "$promise" >> "$tmp/h5.jsonl"; other >> "$tmp/h5.jsonl"; asst "$(txt 'Fixed.')" >> "$tmp/h5.jsonl"
expect "a promise in a middle draft between two unrelated holds still blocks" block "$(run "$tmp/h5.jsonl")"

# 2026-12-26 (Windows instance, three holds in a row): a `sed -i` that REMOVES a rule from memory names the rule word in
# its search pattern; the command text was read as the added line, and a `~` path could not be opened to check.
wmem=$(native "$mem")   # node on Windows cannot open /tmp/...
printf 'One list for all types, a separate entry is gone.\nneeds its exact profile, never a generic symbol.\n' > "$mem/sh.md"
turn "$tmp/t1.jsonl" "x" "$(txt 'Done.')" "$(sh_ "sed -i 's/one list, never a separate entry/one list/' $wmem/sh.md")"
expect "a sed that removes a rule line passes, an older rule line in the file is no new one" pass "$(run "$tmp/t1.jsonl")"
printf 'The watcher runs, never stop it by hand.\n' > "$mem/sh2.md"
turn "$tmp/t2.jsonl" "x" "$(txt 'Done.')" "$(sh_ "echo 'The watcher runs, never stop it by hand.' >> $wmem/sh2.md")"
expect "a rule written into memory by a shell redirection blocks (control)" block "$(run "$tmp/t2.jsonl")"
turn "$tmp/t3.jsonl" "x" "$(txt 'Done.')" "$(sh_ "sed -i 's/runs\\./runs, never stop it by hand./' $wmem/sh2.md")"
expect "a rule written into memory by a sed replacement blocks (control)" block "$(run "$tmp/t3.jsonl")"
turn "$tmp/t4.jsonl" "x" "$(txt 'Done.')" "$(sh_ "echo 'never stop it by hand' >> $wmem/not-there.md")"
expect "an unreadable target keeps the hit (control)" block "$(run "$tmp/t4.jsonl")"
mkdir -p "$tmp/hm/.claude/projects/p/memory"; cp "$mem/sh.md" "$tmp/hm/.claude/projects/p/memory/sh.md"
turn "$tmp/t5.jsonl" "x" "$(txt 'Done.')" "$(sh_ "sed -i 's/one list, never a separate entry/one list/' ~/.claude/projects/p/memory/sh.md")"
expect "the same removal through a ~ path passes" pass "$(HOME="$(native "$tmp/hm")" USERPROFILE="$(native "$tmp/hm")" run "$tmp/t5.jsonl")"
turn "$tmp/t6.jsonl" "x" "$(txt 'Done.')" "$(sh_ "sed -i 's/one list, never a separate entry/one list/' \$HOME/.claude/projects/p/memory/sh.md")"
expect "the same removal through a \$HOME path passes" pass "$(HOME="$(native "$tmp/hm")" USERPROFILE="$(native "$tmp/hm")" run "$tmp/t6.jsonl")"

# 2026-12-26 (macOS instance, one closing message held six times): the text of a probe script is no write into memory
nl=$'\n'; body="echo 'never stop it by hand' >> $wmem/not-there.md"
turn "$tmp/u1.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat > /tmp/p.cjs <<'E'$nl$body${nl}E${nl}node /tmp/p.cjs")"
expect "a memory path in the text of a script written by a heredoc passes" pass "$(run "$tmp/u1.jsonl")"
turn "$tmp/u2.jsonl" "x" "$(txt 'Done.')" "$(sh_ "bash <<'E'$nl$body${nl}E")"
expect "a heredoc fed to a shell still blocks (control)" block "$(run "$tmp/u2.jsonl")"
turn "$tmp/u3.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat > /tmp/p.sh <<'E'$nl$body${nl}E${nl}bash /tmp/p.sh")"
expect "a script written by a heredoc and run in the same command still blocks (control)" block "$(run "$tmp/u3.jsonl")"
turn "$tmp/u4.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat >> $wmem/not-there.md <<'E'${nl}never stop it by hand${nl}E")"
expect "a rule written into memory by a heredoc still blocks (control)" block "$(run "$tmp/u4.jsonl")"
turn "$tmp/u5.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat <<'E' | bash$nl$body${nl}E")"
expect "a heredoc piped into a shell still blocks (control)" block "$(run "$tmp/u5.jsonl")"
# Windows review of #1306: CRLF line ends, a file started by its own path, eval
cr=$'\r'
turn "$tmp/u6.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat > /tmp/p.cjs <<'E'$cr$nl$body$cr${nl}E$cr${nl}node /tmp/p.cjs")"
expect "the same text with CRLF line ends passes" pass "$(run "$tmp/u6.jsonl")"
turn "$tmp/u7.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat > /tmp/p.sh <<'E'$nl$body${nl}E${nl}/tmp/p.sh")"
expect "a written file started by its own path still blocks (control)" block "$(run "$tmp/u7.jsonl")"
turn "$tmp/u8.jsonl" "x" "$(txt 'Done.')" "$(sh_ "cat > /tmp/p.sh <<'E'$nl$body${nl}E${nl}eval \"\$(cat /tmp/p.sh)\"")"
expect "a written file read by eval still blocks (control)" block "$(run "$tmp/u8.jsonl")"

[ $fail -eq 0 ] && echo "test-commitment-carrier-gate: all passed" || echo "test-commitment-carrier-gate: FAILED"
exit $fail
