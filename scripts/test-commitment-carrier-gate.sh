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
expect "a promise before a question-tool answer belongs to the previous turn" pass "$(run "$tmp/r.jsonl")"
turn "$tmp/s.jsonl" "x" "$promise" "$(ask b1 Bash)"; res b1 false >> "$tmp/s.jsonl"; asst "$(txt 'Done.')" >> "$tmp/s.jsonl"
expect "another tool's result that reads like an answer is no boundary" block "$(run "$tmp/s.jsonl")"
turn "$tmp/t.jsonl" "x" "$promise" "$(ask q2 AskUserQuestion)"; res q2 true >> "$tmp/t.jsonl"; asst "$(txt 'Done.')" >> "$tmp/t.jsonl"
expect "a refused question (error result) is no boundary" block "$(run "$tmp/t.jsonl")"
turn "$tmp/u.jsonl" "x" "$(ask q3 AskUserQuestion)"; res q3 false >> "$tmp/u.jsonl"; asst "$promise" >> "$tmp/u.jsonl"
expect "a promise AFTER a question-tool answer still blocks" block "$(run "$tmp/u.jsonl")"

# 2026-11-06 (macOS instance, held three times): the sentence names the mechanism file written this turn, but prose and
# code share no word (another language) - the file name carries it; a write to another mechanism file does not.
turn "$tmp/n1.jsonl" "x" "$(txt 'Henceforth I build quorvlast into the open-items-gate, so its blenvor names the plimfiles.')" \
  "$(wr "$tmp/core/helpers/open-items-gate.cjs" '// seen-file, per key: waiting-map yes|no')"
expect "a sentence naming the mechanism file written this turn passes" pass "$(run "$tmp/n1.jsonl")"
turn "$tmp/n2.jsonl" "x" "$(txt 'Henceforth I build quorvlast into the open-items-gate, so its blenvor names the plimfiles.')" \
  "$(wr "$tmp/core/helpers/unrelated-thing-gate.cjs" '// seen-file, per key: waiting-map yes|no')"
expect "negative control: another mechanism file does not carry it" block "$(run "$tmp/n2.jsonl")"

# 2026-11-29 (macOS instance, held twice; translated, the instance phrasing stands in as "henceforth"): a take-back
# that QUOTED the old promise in a form no retract pattern knew ("Retracted: … „…“ … that does not hold"). The quote
# was stripped, but the original sentence stood. A later text that quotes a held promise takes it up; quotes are read
# by the one stripper (helpers/quoted-text.cjs).
held="$(txt 'The brief holds for every agent I start henceforth.')"
turn "$tmp/z1.jsonl" "x" "$held" \
  "$(txt 'Retracted: I had written the brief holds „for every agent I start henceforth“. No mechanism carries that, it does not hold.')"
expect "real case: a take-back quoting the held promise clears it" pass "$(run "$tmp/z1.jsonl")"
turn "$tmp/z2.jsonl" "x" "$(txt 'Tell me the place, then I file the project there henceforth.')" \
  "$(txt 'My sentence just now, that I would „henceforth file things there“, does not stand. Where should the project live?')"
expect "real case: a take-back quoting a paraphrase of the held promise clears it" pass "$(run "$tmp/z2.jsonl")"
turn "$tmp/z3.jsonl" "x" "$(txt 'From now on I always run the full lint.')" \
  "$(txt 'Retracted: my line “from now on I always run the full lint” has no carrier yet.')"
expect "an English take-back in curly quotes is no new promise" pass "$(run "$tmp/z3.jsonl")"
# Windows review of #725 (2026-12-02): an unrelated quote cleared a held promise through function words.
heldlog="$(txt 'From now on I will check the logs with this script before every merge.')"
turn "$tmp/z4.jsonl" "x" "$heldlog" "$(txt 'The style guide says "from now on, use this with care" and that is all.')"
expect "an unrelated quote sharing only function words (this, with) clears nothing (P1)" block "$(run "$tmp/z4.jsonl")"
turn "$tmp/z5.jsonl" "x" "$heldlog" "$(txt 'See "from now on I will" in the docs.')"
expect "a quote of only the phrase and the first person (I will) clears nothing (P7)" block "$(run "$tmp/z5.jsonl")"
turn "$tmp/z6.jsonl" "x" "$heldlog" "$(txt 'Retracted: "from now on I will check the logs with this script" has no carrier.')"
expect "control: a quote of the promise's own content words still takes it back" pass "$(run "$tmp/z6.jsonl")"
turn "$tmp/z4.jsonl" "x" "$(txt 'The protocol still says »henceforth I check this every time«, the line is old.')"
expect "a mention in »…« is no promise" pass "$(run "$tmp/z4.jsonl")"
turn "$tmp/z5.jsonl" "x" "$(txt 'The old wording was „Henceforth I check every entry. Always.“ and it is replaced.')"
expect "a quote with a full stop inside stays one quote" pass "$(run "$tmp/z5.jsonl")"
turn "$tmp/z6.jsonl" "x" "$(txt 'Henceforth I read every ledger entry in full.')"
expect "negative control: a new unquoted promise without a carrier blocks" block "$(run "$tmp/z6.jsonl")"
turn "$tmp/z7.jsonl" "x" "$held" "$(txt 'The guide says „henceforth always green“, that is another rule.')"
expect "negative control: a quote of ANOTHER promise phrase does not clear the held one" block "$(run "$tmp/z7.jsonl")"
turn "$tmp/z8.jsonl" "x" "$held" \
  "$(txt 'I had written „for every agent I start henceforth“. Henceforth I check every brief by hand instead.')"
expect "negative control: a new bare promise next to the quote still blocks" block "$(run "$tmp/z8.jsonl")"
turn "$tmp/z9.jsonl" "x" "$(txt 'I take that back. From now on I never open a window on the operator machine.')"
expect "negative control: a promise AFTER a take-back sentence in the same text still blocks" block "$(run "$tmp/z9.jsonl")"

[ $fail -eq 0 ] && echo "test-commitment-carrier-gate: all passed" || echo "test-commitment-carrier-gate: FAILED"
exit $fail
