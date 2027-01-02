#!/usr/bin/env bash
# covers: autonomous-idle-gate ledger-exit
# Fixture for helpers/autonomous-idle-gate.cjs - both directions.
# The must-block case is the incident (2026-10-28, macOS instance): in an autonomous run a turn woken by
# a CI notification ended on a status report while own items stayed open, a watcher still running.
# Usage: bash scripts/test-autonomous-idle-gate.sh   (exit 0 = pass)
set -u
# The mode is set by its words here (the latch before the mode-confirm answer); the confirmation: test-mode-confirm.sh.
export MODE_READING=words
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
_D="$(cd "$(dirname "$0")" && pwd)"
G="${IDLE_GATE:-$_D/../helpers/autonomous-idle-gate.cjs}"   # IDLE_GATE: run the cases against another build (negative control)
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
asst() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
tool() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"w1","name":"%s","input":{"command":"x","run_in_background":true}}]}}\n' "$1"; }
B="$T/brain"; mkdir -p "$B/.claude"
check() { # $1 label, $2 transcript, $3 block|allow, [$4 brain root]
  local out r="${4:-$B}"
  out=$(printf '{"transcript_path":"%s","cwd":"%s"%s}' "$(native "$2")" "$(native "$r")" "${SID:+,\"session_id\":\"$SID\"}" | CLAUDE_PROJECT_DIR="$(native "$r")" node "$(native "$G")" 2>&1)
  case "$out" in
    *'"decision":"block"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}";;
    *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:160}'";;
  esac
}
f="$T/1.jsonl"; { user "work through the open points autonomously"; tool Bash; user "<task-notification>CI green</task-notification>"; asst "PR 185 is green. Still with me: three items, not started."; } > "$f"
check "the incident: a notification turn ends on a status report, a watcher running" "$f" block
f="$T/2.jsonl"; { user "work through the open points autonomously"; asst "Done with A."; tool ScheduleWakeup; } > "$f"
# A wakeup alone is no continuation (measured on an instance, 2026-10-29: a 15-min wakeup while own work was doable).
check "ScheduleWakeup alone does not end the turn" "$f" block
bash_cmd() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":%s}}]}}\n' "$(js "$1")"; }
MEAS="core/scripts/open-items.py --brief"   # the gate matches the script, not the interpreter (OS-17 reads a bare interpreter name as a choice)
f="$T/3.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: item-c — needs the operator's word on the deploy"; } > "$f"
check "a BLOCKED line after measuring the list ends the turn" "$f" allow
# 2026-12-03/04 (macOS instance): an ordered item was deferred inside a bucket line, and another end line had no item
# at all; the gate accepted both. A BLOCKED line names its object: `<item> — <what restores it, who>`, the item by a handle.
f="$T/3b1.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: remaining own items — drafts need you in the conversation"; } > "$f"
check "the incident: a bucket with a reason, no handle, is no blocker" "$f" block
f="$T/3b2.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: next step is the PR, once the check reports by itself"; } > "$f"
check "the incident: a BLOCKED line without the item — restorer form" "$f" block
f="$T/3b3.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: item-c —"; } > "$f"
check "a BLOCKED line with an item but no restorer" "$f" block
f="$T/3b4.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: #812 — the owner's review, asked in the thread
BLOCKED: docs/pending-edits.md items 1-7 — the operator's yes in the dialog
BLOCKED: f1a2b3c4 - the operator's router read-out"; } > "$f"
check "a PR number, a path and a finding id each name the object (also with a plain dash)" "$f" allow
# A beta tag / pin / Windows check blocks the merge, not the building (third case on an instance, 2026-10-30).
f="$T/3w.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: follow-up PRs — the rest comes after the next beta tag"; } > "$f"
check "a BLOCKED line that waits on a beta tag is no build blocker" "$f" block
f="$T/3x.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: start-report core PR — by the operator's order only after the alpha ends, then the Windows check"; } > "$f"
check "the same wait backed by the operator's order passes" "$f" allow
# 2026-11-06: a line that QUOTES the operator passes when the quote stands in the operator's own words of the
# transcript - no name or language list (a German genitive missed the instance's name pattern twice).
f="$T/3q.jsonl"; { user "work through the open points autonomously"; user "windows goes down now, finish what you can, test tomorrow"; bash_cmd "$MEAS"; asst "BLOCKED: merge-train — the Windows test is tomorrow: „windows goes down now, finish what you can, test tomorrow“"; } > "$f"
check "a quoted wait that stands in the operator's words passes" "$f" allow
f="$T/3r.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: merge-train — the Windows test is tomorrow: „windows goes down now, finish what you can, test tomorrow“"; } > "$f"
check "the same quote the operator never wrote is held (control)" "$f" block
f="$T/3y.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: run-gate check — the PR is merged, the check turns green with the beta tag"; } > "$f"
check "work already merged, only the release waits: passes" "$f" allow
# 2027-01-01: the wait word is looked for in the REASON, never in the item's handle (an id with "windows" in it held a
# line whose work was built and committed and waited on the operator's yes).
f="$T/3n.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: path-form-windows-not-seen — the upload waits for a lint tool this machine lacks, the owner of the machine installs it"; } > "$f"
check "a wait word inside the item's id is no merge wait" "$f" allow
f="$T/3o.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: path-form-windows-not-seen — the rest comes after the next beta tag"; } > "$f"
check "the same id with a merge wait in its reason is held (control)" "$f" block
# review of #1355: the item's prose beside its handle is read too; only the handle itself is exempt
n=0; while IFS= read -r line; do n=$((n+1)); f="$T/3p$n.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "$line"; } > "$f"
  check "a merge wait in the item's prose: $line" "$f" block; done <<'LINES'
BLOCKED: #12 after the next beta tag - the maintainer
BLOCKED: #12 (waits for the pin) - the maintainer merges
BLOCKED: item-c: waits for the Windows check — nobody
BLOCKED: #12 after the next beta-tag - the maintainer
BLOCKED: #12 once the windows-check is done - nobody
LINES
n=0; while IFS= read -r line; do n=$((n+1)); f="$T/3q$n.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "$line"; } > "$f"
  check "a wait word as a handle or a topic is no merge wait: $line" "$f" allow; done <<'LINES'
BLOCKED: pin-guard.cjs - the review of the other side
BLOCKED: fix/windows-paths - the review of the other side
BLOCKED: #12 after the fix of pin-guard.cjs - the owner
BLOCKED: #12 cleanup after windows-check-output-2026-12-24 - the review of the other side
BLOCKED: #105 Windows installer — the signing certificate, the owner buys it
BLOCKED: #13 (Windows path forms) — the macOS instance reviews it
BLOCKED: #37 answer to the Windows instance - its reply in the thread
BLOCKED: marketplace-entry pin 1.9.0 — the owner's word
LINES
# 2026-10-31: a measurement of an EARLIER turn stands while nothing was done since and it is fresh (31 of 86 idle
# blocks over 80 sessions were answered by re-running the same measurement after a watcher notification).
ago() { node -e 'process.stdout.write(new Date(Date.now()-Number(process.argv[1])*60000).toISOString())' "$1"; }
bash_at() { printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":"t%s","name":"Bash","input":{"command":%s}}]}}\n' "$(ago "$1")" "$1" "$(js "$2")"; }
edit_at() { printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":"e%s","name":"Edit","input":{"file_path":"x"}}]}}\n' "$(ago "$1")" "$1"; }
BL="BLOCKED: item-c — needs the operator's word on the deploy"
f="$T/3s.jsonl"; { user "work through the open points autonomously"; bash_at 5 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; asst "$BL"; } > "$f"
check "a measurement from the turn before, nothing done since, stands" "$f" allow
f="$T/3t.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; bash_at 2 "git commit -m x"; asst "$BL"; } > "$f"
check "a commit after the measurement keeps it (it adds no own item; friction report 2026-12-14)" "$f" allow
f="$T/3u.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; edit_at 2; asst "$BL"; } > "$f"
check "an edit of a code file after the measurement keeps it" "$f" allow
f="$T/3w.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; bash_at 3 "gh pr merge 12 --merge"; bash_at 2 "git push origin feat/x"; asst "$BL"; } > "$f"
check "a merge and a push after the measurement keep it" "$f" allow
ledger_edit_at() { printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":"l%s","name":"Edit","input":{"file_path":"docs/x/offene-punkte.md"}}]}}\n' "$(ago "$1")" "$1"; }
f="$T/3x.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; ledger_edit_at 2; asst "$BL"; } > "$f"
check "a BLOCKED line keeps the reading after an own ledger edit (it names a blocker, not an empty list)" "$f" allow
f="$T/3xe.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; ledger_edit_at 2; asst "LIST EMPTY: the ordered items are merged"; } > "$f"
check "a LIST EMPTY line after an own ledger edit needs a new reading (control)" "$f" block
f="$T/3z.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; bash_at 2 "gh pr create --title x --body-file b.md"; asst "$BL"; } > "$f"
check "a BLOCKED line keeps the reading after an own new PR" "$f" allow
f="$T/3ze.jsonl"; { user "work through the open points autonomously"; bash_at 6 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; bash_at 2 "gh pr create --title x --body-file b.md"; asst "POOL EMPTY: nothing left"; } > "$f"
check "a POOL EMPTY line after an own new PR needs a new reading (control)" "$f" block
f="$T/3v.jsonl"; { user "work through the open points autonomously"; bash_at 45 "$MEAS"; asst "$BL"; user "<task-notification>CI green</task-notification>"; asst "$BL"; } > "$f"
check "a measurement older than 30 minutes does not stand (control)" "$f" block
IX="$T/instx"; mkdir -p "$IX/.claude/rules"
printf '%s\n' '{"blocked_exempt_patterns": ["\\bweisung\\b"]}' > "$IX/.claude/rules/autonomous-patterns.json"
f="$T/3z.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: follow-up PRs — per Weisung after the next beta tag"; } > "$f"
check "an exempt word from instance data lets the line stand" "$f" allow "$IX"
check "the same line without the instance data is no build blocker (control)" "$f" block
f="$T/4.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "POOL EMPTY: open-items lists 0 agent items (run 18:20)"; } > "$f"
check "a POOL EMPTY line after measuring the list ends the turn" "$f" allow
f="$T/4l.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "LIST EMPTY: the three ordered items are merged (open-items 18:20)"; } > "$f"
check "a LIST EMPTY line after measuring the list ends the turn" "$f" allow
f="$T/4b.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst '`LIST EMPTY: the three ordered items are merged (open-items 18:20)`'; } > "$f"
check "the same end line set as inline code ends the turn" "$f" allow
# Class (2026-11-17): every marker-line reader in helpers/ allows the backtick among its markdown prefixes.
old_prefix=$(grep -rlF '^[ \t>*_-]*' "$(dirname "$0")/../helpers" 2>/dev/null)
if [ -z "$old_prefix" ]; then echo "  OK  no marker reader without the backtick prefix"; else echo "  FAIL marker reader without the backtick prefix: $old_prefix"; fail=1; fi
# RUNNING (2026-12-07, macOS instance): work running right now had no end form of its own, so it was written as BLOCKED
# and the operator read a false state. A RUNNING line counts like BLOCKED, but only over a background run THIS turn started.
sendmsg() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"s1","name":"SendMessage","input":{"to":"agent-1","message":"go on"}}]}}\n'; }
RUN="RUNNING: item C — the test suite runs in the background, its notification reports the end"
f="$T/run1.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; tool Bash; asst "$RUN"; } > "$f"
check "a RUNNING line over a background Bash run this turn started ends the turn" "$f" allow
f="$T/run2.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; tool Agent; asst "$RUN"; } > "$f"
check "a RUNNING line over a background agent this turn started ends the turn" "$f" allow
f="$T/run3.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; sendmsg; asst "$RUN"; } > "$f"
check "a RUNNING line over an agent this turn resumed (SendMessage) ends the turn" "$f" allow
f="$T/run4.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; tool Monitor; asst "$RUN"; } > "$f"
check "a RUNNING line over a Monitor this turn armed ends the turn" "$f" allow
f="$T/run5.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "a RUNNING line with no background start in the turn is held" "$f" block
out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$f")" "$(native "$B")" | CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$G")" 2>&1)
case "$out" in *'Missing: the background start the RUNNING line stands on'*) ok "the hold names the missing start";; *) bad "the hold does not name the missing start: ${out: -200}";; esac
# 2026-12-12 (macOS instance): the harness launched an agent in the background with no run_in_background in the call;
# its tool result said "Async agent launched successfully" and the RUNNING line was held as standing on nothing.
agent_fg() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"ag1","name":"Agent","input":{"prompt":"judge"}}]}}\n'; }
agent_res() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"ag1","content":"%s"}]}}\n' "$1"; }
f="$T/run7.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; agent_fg; agent_res "Async agent launched successfully. agentId: a1"; asst "$RUN"; } > "$f"
check "a RUNNING line over an agent the harness launched async (no run_in_background) ends the turn" "$f" allow
f="$T/run8.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; agent_fg; agent_res "the agent finished: done"; asst "$RUN"; } > "$f"
check "a RUNNING line over a foreground agent that already returned is held (control)" "$f" block
# Windows review of #1016 (2026-12-14): a result that only QUOTES the phrase armed an id no notification ever ends.
other_res() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "$2")"; }
agent_arr() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"ag1","content":[{"type":"text","text":%s}]}]}}\n' "$(js "$1")"; }
QUOTE='changelog.d/x.md:  gate now also reads the tool result: "Async agent launched" marks the start'
f="$T/run9.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; bash_cmd "grep -rn Async changelog.d"; other_res b1 "$QUOTE"; asst "$RUN"; } > "$f"
check "a RUNNING line over a Bash result that only quotes the async phrase is held (P1)" "$f" block
f="$T/run10.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; agent_fg; agent_res "Report: the harness said 'Async agent launched successfully' for the other agent."; asst "$RUN"; } > "$f"
check "a RUNNING line over a foreground agent whose report quotes the phrase is held (P2, control that quotes)" "$f" block
read_call() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"rd1","name":"Read","input":{"file_path":"/x/changelog.md"}}]}}\n'; }
f="$T/run11.jsonl"; { user "work through the open points autonomously"; read_call; other_res rd1 "Async agent launched successfully. agentId: a9"; asst "Read it."; user "go on with the list"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "a quote read by a Read call in an earlier turn does not arm a later RUNNING line (P3)" "$f" block
f="$T/run12.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; agent_fg; agent_arr "Async agent launched successfully. agentId: a1"; asst "$RUN"; } > "$f"
check "a RUNNING line over the real array-shaped async result ends the turn (P6)" "$f" allow
f="$T/run6.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; bash_cmd "bash scripts/x.sh"; asst "$RUN"; } > "$f"
check "a RUNNING line over a foreground command only is held (control)" "$f" block
# 2026-12-22: a foreground command the harness moved to the background itself (its time limit) carries no flag in the call
moved() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_mv1","content":"was moved to the background (ID: b1)"}]},"toolUseResult":{"stdout":""%s}}\n' "$1"; }
fgcall() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_mv1","name":"Bash","input":{"command":"bash scripts/x.sh"}}]}}\n'; }
f="$T/mv1.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; fgcall; moved ',"backgroundTaskId":"b1"'; asst "$RUN"; } > "$f"
check "a RUNNING line over a command the harness moved to the background ends the turn" "$f" allow
f="$T/mv2.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; fgcall; moved ''; asst "$RUN"; } > "$f"
check "a RUNNING line over a result that only says so in its text is held (control)" "$f" block
f="$T/mv3.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; fgcall; moved ',"backgroundTaskId":"b1"'; asst "$RUN"; user "<task-notification><tool-use-id>toolu_mv1</tool-use-id><status>completed</status></task-notification>"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "a moved command that reported its end carries no RUNNING line (control)" "$f" block
# joined with the run record of #1199: the end may name the task id alone
f="$T/mv4.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; fgcall; moved ',"backgroundTaskId":"b1"'; user "<task-notification><task-id>b1</task-id><status>completed</status></task-notification>"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "a moved command whose end names only its task id carries no RUNNING line (control)" "$f" block
# 2026-12-10 (macOS instance): three holds in a row while a push lint and two agents ran in the background - the turn
# after the first hold had no start of its own. A run an EARLIER turn started carries the line while it is alive.
bgrun() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_bg1","name":"Bash","input":{"command":"x","run_in_background":true}}]}}\n'; }
f="$T/run7.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; bgrun; asst "$RUN"; user "schon wieder die stop hooks. alles gut?"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "the incident: a background run an EARLIER turn started, still alive, carries a RUNNING line" "$f" allow
f="$T/run7b.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; bgrun; asst "$RUN"; user "<task-notification><tool-use-id>toolu_bg1</tool-use-id><status>completed</status></task-notification>"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "an earlier run that reported its end carries no RUNNING line (control)" "$f" block
f="$T/run8.jsonl"; { user "work through the open points autonomously"; tool Bash; asst "$RUN"; } > "$f"
check "a RUNNING line without measuring the list is held like BLOCKED (control)" "$f" block
f="$T/4m.jsonl"; { user "work through the open points autonomously"; asst "LIST EMPTY: all done"; } > "$f"
check "a LIST EMPTY line without a measurement in the turn is held" "$f" block
# 2026-10-28 (macOS instance): "BLOCKED: waiting on the watchers, the peer, the operator" while the session
# start listed 16 own items — a recollection, never read against the list.
f="$T/4b.jsonl"; { user "work through the open points autonomously"; asst "BLOCKED: waiting on the CI watchers and the operator"; } > "$f"
check "a BLOCKED line without measuring the list in this turn" "$f" block
f="$T/4c.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS"; user "<task-notification><task-id>x</task-id></task-notification>"; asst "POOL EMPTY: measured earlier"; } > "$f"
check "a measurement of an earlier turn without a known time does not count" "$f" block
# Measured on an instance: eight end lines stood on the list piped into a filter that kept only the counts.
f="$T/4e.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS | head -3"; asst "BLOCKED: item-d — the peer's merge"; } > "$f"
check "the list piped into a filter is no measurement" "$f" block
# 2026-12-15 (audit-audit package W): the whole view written to a file, then read, is the house form of a measurement.
for c in "$MEAS > /tmp/s/oi.txt 2>&1; echo rc=\$?; grep -E 'ai' /tmp/s/oi.txt" "$MEAS --owner x >/tmp/s/oi.txt"; do
  f="$T/4f.jsonl"; { user "work through the open points autonomously"; bash_cmd "$c"; asst "BLOCKED: item-d — the peer's merge"; } > "$f"
  check "the view written to a file counts: ${c:0:60}" "$f" allow
done
for c in "$MEAS 2>/dev/null | head -3" "$MEAS > /dev/null; echo done" "$MEAS 2>/tmp/s/err.txt; echo x" "$MEAS 2>&1 | tee /tmp/s/oi.txt"; do
  f="$T/4g.jsonl"; { user "work through the open points autonomously"; bash_cmd "$c"; asst "BLOCKED: item-d — the peer's merge"; } > "$f"
  check "control, no whole view in a file: ${c:0:60}" "$f" block
done
# 2026-11-08 (operator, question tool): a measured BLOCKED list stands until the list or a blocker changes.
NOWTS="$(node -e 'process.stdout.write(new Date(Date.now()-60000).toISOString())')"
tsbash() { printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":"b2","name":"Bash","input":{"command":%s}}]}}\n' "$NOWTS" "$(js "$1")"; }
f="$T/4s.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; user "<task-notification>PR 12 comment by a peer</task-notification>"; asst "Noted, the list is unchanged."; } > "$f"
check "the turn before ended on a measured BLOCKED list, nothing changed since: it stands" "$f" allow
# Windows review 2026-11-12: with two quiet events the "Noted" turn in between must not hide the list that still stands.
f="$T/4v.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; user "<task-notification>PR 12 comment by a peer</task-notification>"; asst "Noted, the list is unchanged."; user "<task-notification>PR 13 comment by a peer</task-notification>"; asst "Noted, the list is unchanged."; } > "$f"
check "two quiet events after a measured BLOCKED list: it still stands" "$f" allow
# 2027-01-01: the note for a background turn reads from this record how long the end lines stand (inbox-hint.cjs).
E="$T/ends"; mkdir -p "$E/.claude-state"
ends() { printf '{"session_id":"s-ends","transcript_path":"%s","cwd":"%s"}' "$(native "$1")" "$(native "$E")" | CLAUDE_PROJECT_DIR="$(native "$E")" LOOP_WATCHDOG_AUTO=0 node "$(native "$G")" > /dev/null 2>&1
  node -e 'let v;try{v=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))["s-ends"]}catch(e){}process.stdout.write(v?String(Math.round((v-Date.now())/60000)):"none")' "$(native "$E/.claude-state/idle-ends.json")"; }
f="$T/4r.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "Working on item C."; } > "$f"
v="$(ends "$f")"; [ "$v" = none ] && ok "ends record: a held turn without an end line records nothing" || bad "ends record after a held turn: $v"
v="$(ends "$T/4s.jsonl")"; [ "$v" = none ] && ok "ends record: a quiet turn adds none of its own" || bad "ends record after a quiet turn: $v"
f="$T/4r.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; } > "$f"
v="$(ends "$f")"; case "$v" in 28|29) ok "ends record: measured end lines stand 30 minutes from their reading";; *) bad "ends record after measured end lines: $v";; esac
v="$(ends "$T/4s.jsonl")"; case "$v" in 28|29) ok "ends record: a quiet turn leaves it";; *) bad "ends record after a quiet turn on top: $v";; esac
f="$T/4r.jsonl"; { user "fix the parser"; asst "Done, tests green."; } > "$f"
v="$(ends "$f")"; [ "$v" = none ] && ok "ends record: no own work open, the record goes" || bad "ends record with no own work: $v"
f="$T/4t.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; user "<task-notification>PR 12 comment by a peer</task-notification>"; tsbash "git commit -m 'x' -- a.md"; asst "Committed a fix."; } > "$f"
check "a commit since the measured list adds no own item: the list still stands (friction report 2026-12-14)" "$f" allow
f="$T/4u.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; user "<task-notification>PR 12 comment by a peer</task-notification>"; tsbash "gh pr create --title x --body-file b.md"; asst "Opened a PR."; } > "$f"
check "a new PR since the measured list: the list is asked again" "$f" block
for l in "BLOCKED: item-c — the operator's word on the deploy|allow" "LIST EMPTY: the ordered items are merged|block"; do
  f="$T/4w.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; tsbash "gh pr create --title x --body-file b.md"; asst "${l%|*}"; user "<task-notification>PR 12 comment by a peer</task-notification>"; asst "Noted, the list is unchanged."; } > "$f"
  check "a new PR before the line, a quiet event after it: ${l%%:*}" "$f" "${l##*|}"
done
f="$T/4wb.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "BLOCKED: item-c — the operator's word on the deploy"; tsbash "gh pr create --title x --body-file b.md"; user "<task-notification>PR 12 comment by a peer</task-notification>"; asst "Noted, the list is unchanged."; } > "$f"
check "a new PR behind the line in its own turn: the list is asked again" "$f" block
f="$T/4u.jsonl"; { user "work through the open points autonomously"; tsbash "$MEAS"; asst "Working on item C."; user "<task-notification>PR 12 comment by a peer</task-notification>"; asst "Noted."; } > "$f"
check "the turn before ended without an end line: nothing stands" "$f" block
IN="$T/inst"; mkdir -p "$IN/.claude/rules"
printf '%s\n' '{"own_items_commands": ["offene-punkte\\.py"]}' > "$IN/.claude/rules/autonomous-patterns.json"
f="$T/4d.jsonl"; { user "work through the open points autonomously"; bash_cmd "scripts/offene-punkte.py --liste"; asst "BLOCKED: item-d — the peer's merge"; } > "$f"
check "the instance's own measuring command counts (data)" "$f" allow "$IN"
check "the same command without the instance data does not count (control)" "$f" block
f="$T/5.jsonl"; { user "fix the parser"; asst "Done, tests green."; } > "$f"
check "outside the autonomous mode it is silent" "$f" allow
f="$T/6.jsonl"; { user "work through the open points autonomously"; asst "x"; user "back to normal mode"; asst "Here is the summary."; } > "$f"
check "after the off word it is silent" "$f" allow
out=$(printf '{"transcript_path":"%s","cwd":"%s","stop_hook_active":true}' "$(native "$T/1.jsonl")" "$(native "$B")" | CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$G")" 2>&1)
case "$out" in *'"block"'*) ok "a re-issue (stop_hook_active) without an end line is judged and blocks";; *) bad "re-issue passed: $out";; esac
f="$T/7.jsonl"; { user "work through the open points autonomously"; asst "The word BLOCKED: in the middle of a sentence is no end line, nor is it here."; } > "$f"
check "BLOCKED only counts as its own line" "$f" block

# The session close ends the run (2026-10-31 and 2026-11-01, macOS instance: "Missing: continuation" after a
# successful session-close). A close stamp written in THIS turn by session-closing.sh --pre-commit passes.
C="$T/closed"; mkdir -p "$C/.claude" "$C/.claude-state" "$C/docs/maintenance"
tsuser() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$1" "$(js "$2")"; }
precommit() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"c1","name":"Bash","input":{"command":"bash core/helpers/session-closing.sh --pre-commit sess-x"}}]}}\n'; }
printf -- '- 2026-11-01 close of sess-x\n  open end: arche-goah/agent-brain #267 - windows check\n' > "$C/docs/maintenance/session-log.md"
printf 'sess-x\n- 2026-11-01 close of sess-x\n' > "$C/.claude-state/session-close.stamp"
f="$T/close1.jsonl"; { user "work through the open points autonomously"; tsuser "2000-01-01T00:00:00Z" "close the session"; precommit; asst "Session closed. You can shut down."; } > "$f"
check "a session close with this turn's stamp ends the run" "$f" allow "$C"
# Since 2026-11-25 a close word itself ends the run (autonomous-mode.cjs BUILTIN_CLOSE: "closing always closes"); the two
# controls below therefore run on a prompt that is no close word - what they test is that the STAMP, not a text, closes.
f="$T/close2.jsonl"; { user "work through the open points autonomously"; tsuser "2000-01-01T00:00:00Z" "go on with the list"; asst "Session closed. You can shut down."; } > "$f"
check "a closing text without the pre-commit call is no close (control)" "$f" block "$C"
rm "$C/.claude-state/session-close.stamp"
f="$T/close3.jsonl"; { user "work through the open points autonomously"; tsuser "2000-01-01T00:00:00Z" "go on with the list"; precommit; asst "Session closed."; } > "$f"
check "the pre-commit call without a stamp file is no close (control)" "$f" block "$C"

# INTERACTIVE, released work (operator decision 2026-11-02, macOS instance): an interactive turn closed on "Next:
# package A ..." while the operator had released that plan in the session. Released = an open ledger entry with
# exit ai-does-it and `released: "<words>"`, the words in the operator's own messages of this transcript.
R="$T/rel"; mkdir -p "$R/.claude/rules" "$R/docs"
printf '%s\n' '{"ledgers": ["docs/ledger.md"]}' > "$R/.claude/rules/ledgers.json"
cat_ledger() { # $1 = exit line of entry A, $2 = exit line of entry B
  printf -- '- [ ] Package A\n  id: pkg-a\n  class: todo\n  %s\n- [ ] Package B\n  id: pkg-b\n  class: todo\n  %s\n- [x] Package Z\n  id: pkg-z\n  exit: ai-does-it 2026-11-02 — released: "go ahead with the plan"\n' "$1" "$2" > "$R/docs/ledger.md"
}
REL='exit: ai-does-it 2026-11-02 — released: "go ahead with the plan"'
cat_ledger "$REL" "exit: other-side 2026-11-02"
ask() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[{"question":"Which first?"}]}}]}}\n'; }
answer() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q1","content":%s}]}}\n' "$(js "The user answered: \"Which first?\"=\"$1\"")"; }
queued() { printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$1")"; }
f="$T/i1.jsonl"; { user "go ahead with the plan"; asst "Package Z is done. Next: package A."; } > "$f"
check "interactive: released and open, the turn ends on an announcement (the 2026-11-02 class)" "$f" block "$R"
f="$T/i2.jsonl"; { user "go ahead with the plan"; asst "Package Z is done."; ask; } > "$f"
check "interactive: a question-tool call in the turn ends it" "$f" allow "$R"
f="$T/i3.jsonl"; { user "go ahead with the plan"; asst "Done with Z.
HAND STEP: plug the desk into port 4, then say go"; } > "$f"
check "interactive: a HAND STEP line ends it" "$f" allow "$R"
f="$T/i4.jsonl"; { user "please continue"; asst "Next: package A."; } > "$f"
check "interactive: a quote the operator never wrote releases nothing" "$f" allow "$R"
f="$T/i5.jsonl"; { user "x"; queued "ok, go ahead with the plan"; asst "Next: package A."; } > "$f"
check "interactive: the words typed mid-turn release" "$f" block "$R"
f="$T/i6.jsonl"; { user "which package first?"; ask; answer "go ahead with the plan"; asst "Next: package A."; } > "$f"
check "interactive: the words in a question-tool answer release" "$f" block "$R"
f="$T/i7.jsonl"; { user "go ahead with the plan"; asst "Next: package A."; } > "$f"
out=$(printf '{"transcript_path":"%s","cwd":"%s","stop_hook_active":true}' "$(native "$f")" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$(native "$G")" 2>&1)
case "$out" in *'"block"'*) ok "interactive: the re-issue is judged too, one law for both modes (superseded 2026-11-18: held once)";; *) bad "interactive re-issue passed: ${out:0:160}";; esac
f="$T/i8.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the peer's merge of the shared carrier"; } > "$f"
check "interactive: every released entry named BLOCKED after measuring" "$f" allow "$R"
f="$T/i9.jsonl"; { user "go ahead with the plan"; asst "BLOCKED: pkg-a — the peer's merge"; } > "$f"
check "interactive: the BLOCKED line without measuring the list (control)" "$f" block "$R"
# One turn-end law for both modes (operator 2026-11-18): the build-now rule for pin/tag/Windows waits holds
# interactively too. A HAND STEP line in an autonomous run is judged like BLOCKED (coherence register 2026-12-17: it
# passed with ordered work open and unnamed): the list measured, the other own items named; interactive as before.
f="$T/i9p.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — waits for the next beta tag"; } > "$f"
check "interactive: a BLOCKED line that waits on a beta tag is no build blocker (one law)" "$f" block "$R"
f="$T/i9h.jsonl"; { user "work through everything autonomously"; asst "Done with Z.
HAND STEP: plug the desk into port 4, then say go"; } > "$f"
check "autonomous: a HAND STEP line without measuring the list" "$f" block "$R"
f="$T/i9m.jsonl"; { user "work through everything autonomously"; bash_cmd "$MEAS"; asst "Done with Z.
HAND STEP: plug the desk into port 4, then say go"; } > "$f"
check "autonomous: a HAND STEP line after measuring, nothing else open" "$f" allow "$R"
f="$T/i9n.jsonl"; { user "go ahead with the plan, autonomously"; bash_cmd "$MEAS"; asst "HAND STEP: plug the desk into port 4, then say go"; } > "$f"
check "autonomous: a HAND STEP line with a released entry open and unnamed" "$f" block "$R"
f="$T/i9o.jsonl"; { user "go ahead with the plan, autonomously"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the desk on port 4, the operator's hand
HAND STEP: plug the desk into port 4, then say go"; } > "$f"
check "autonomous: the same with the entry named BLOCKED" "$f" allow "$R"
f="$T/i9q.jsonl"; { user "work through everything autonomously"; asst "Which first?"; ask; } > "$f"
check "autonomous: a question-tool call is no end (the one difference: autonomous collects)" "$f" block "$R"
# Own start findings (2026-11-18, macOS instance): every released entry BLOCKED is no idle end while the session start
# tracks findings for the AI; a handled call, or each finding named BLOCKED, ends it; operator-owned ones do not count.
mkdir -p "$R/.claude-state"
# interactive: they count only once the operator released them (operator 2026-11-18: "Nur autonom oder freigegeben")
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"local machinery: 1 alpha past its date","sessions_seen":3},"f9e8d7c6":{"id":"f9e8d7c6","owner":"operator","text":"settings line","sessions_seen":2},"f0000001":{"id":"f0000001","owner":"ai","text":"old","handled_at":"2026-11-17"}}}' > "$R/.claude-state/start-findings.json"
f="$T/i8a.jsonl"; { user "how late does the switch run?"; asst "It runs until 18:00."; } > "$f"
check "interactive, findings not released: a plain answer ends the turn (Windows review of #597)" "$f" allow "$R"
f="$T/i8r.jsonl"; { user "go ahead with the plan"; asst "Started."; } > "$f"
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"x"}},"released":{"words":"words never said"}}' > "$R/.claude-state/start-findings.json"
check "interactive: a release whose words the operator never said does not count" "$T/i8a.jsonl" allow "$R"
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"local machinery: 1 alpha past its date","sessions_seen":3},"f9e8d7c6":{"id":"f9e8d7c6","owner":"operator","text":"settings line","sessions_seen":2},"f0000001":{"id":"f0000001","owner":"ai","text":"old","handled_at":"2026-11-17"}},"released":{"words":"go ahead with the plan"}}' > "$R/.claude-state/start-findings.json"
f="$T/i8b.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the peer's merge of the shared carrier"; } > "$f"
check "interactive: released BLOCKED, an own start finding open (the 2026-11-18 class)" "$f" block "$R"
f="$T/i8c.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; bash_cmd 'python3 core/scripts/start-findings.py handled f1a2b3c4 --how "unwired"'; asst "BLOCKED: pkg-a — the peer's merge"; } > "$f"
check "interactive: released BLOCKED, a start finding handled in the turn" "$f" allow "$R"
f="$T/i8d.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the peer's merge
BLOCKED: f1a2b3c4 — waits on the owner of the shared carrier"; } > "$f"
check "interactive: released BLOCKED, the own finding named BLOCKED too" "$f" allow "$R"
# A parallel start moves last_session; the release still belongs to the transcript whose operator said its words
# (2026-12-06, macOS instance: the main session ended on a watcher while its released findings were open).
saved_sf=$(cat "$R/.claude-state/start-findings.json")
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"x"}},"released":{"words":"carry on with your items","session":"s-main"},"last_session":"s-topic"}' > "$R/.claude-state/start-findings.json"
f="$T/i8p.jsonl"; { user "carry on with your items"; asst "PR is open, the CI watcher runs. Next: the gate fix."; } > "$f"
check "interactive: a release said in this transcript holds after a parallel start moved last_session" "$f" block "$R"
f="$T/i8q.jsonl"; { user "how late does the switch run?"; asst "It runs until 18:00."; } > "$f"
check "interactive: the same release, words not said in this transcript (control)" "$f" allow "$R"
# The release read from the transcript (2026-12-06): the start offer "shall I …?" answered with a go-ahead releases
# the own findings even when nobody recorded it; an unrelated reply does not.
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"x"}}}' > "$R/.claude-state/start-findings.json"
f="$T/i8s.jsonl"; { asst "State is clean. 3 items I can handle - shall I start on them?"; user "do them all"; asst "PR is open, the CI watcher runs."; } > "$f"
check "interactive: the start offer answered with a go-ahead releases the own findings" "$f" block "$R"
f="$T/i8t.jsonl"; { asst "State is clean. 3 items I can handle - shall I start on them?"; user "how late does the switch run?"; asst "It runs until 18:00."; } > "$f"
check "interactive: the start offer answered with something else releases nothing (control)" "$f" allow "$R"
printf '%s\n' "$saved_sf" > "$R/.claude-state/start-findings.json"
# A HAND STEP closes the turn only after the independent work (2026-11-18: three hand-step ends with eleven own findings open).
f="$T/i8h.jsonl"; { user "go ahead with the plan"; asst "HAND STEP: read the router log and send me the output"; } > "$f"
check "a HAND STEP with an own start finding open is no end (the 2026-11-18 class)" "$f" block "$R"
f="$T/i8i.jsonl"; { user "go ahead with the plan"; bash_cmd 'python3 core/scripts/start-findings.py handled f1a2b3c4 --how "unwired"'; asst "HAND STEP: read the router log"; } > "$f"
check "a HAND STEP after handling a start finding in the turn ends it" "$f" allow "$R"
f="$T/i8j.jsonl"; { user "go ahead with the plan"; asst "BLOCKED: f1a2b3c4 — waits on the operator's router read-out
HAND STEP: read the router log"; } > "$f"
check "a HAND STEP with every own finding named BLOCKED ends it" "$f" allow "$R"
f="$T/i8k.jsonl"; { user "go ahead with the plan"; tool Agent; asst "RUNNING: f1a2b3c4 — a background agent builds the fix, its notification reports the end
HAND STEP: read the router log"; } > "$f"
check "a HAND STEP with the own finding named RUNNING over a run this turn started ends it" "$f" allow "$R"
f="$T/i8l.jsonl"; { user "go ahead with the plan"; asst "RUNNING: f1a2b3c4 — a background agent builds the fix
HAND STEP: read the router log"; } > "$f"
check "the same RUNNING line with no start in the turn names nothing (control)" "$f" block "$R"
# 2026-12-05: one handled call ended the whole check, whatever else was open; now only the ids it names leave
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"one"},"f5a6b7c8":{"id":"f5a6b7c8","owner":"ai","text":"two"}},"released":{"words":"go ahead with the plan"}}' > "$R/.claude-state/start-findings.json"
check "one finding handled in the turn, a second own finding open: still held (the loophole)" "$T/i8c.jsonl" block "$R"
f="$T/i8w.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; bash_cmd 'python3 core/scripts/start-findings.py handled f1a2b3c4 --how "unwired"'; bash_cmd 'python3 core/scripts/start-findings.py wait f5a6b7c8 --on operator --why "his router read-out"'; asst "BLOCKED: pkg-a — the peer's merge"; } > "$f"
check "each own finding handled or set waiting in the turn: ends" "$f" allow "$R"
# 2026-12-05: a waiting finding (start-findings.py wait) is not workable now - it does not hold, its date ends the wait
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"one","waiting":{"on":"main-session","why":"its entries","until":"2999-01-01"}}},"released":{"words":"go ahead with the plan"}}' > "$R/.claude-state/start-findings.json"
check "a waiting own finding does not hold (it was re-issued as BLOCKED at every turn end)" "$T/i8b.jsonl" allow "$R"
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"one","waiting":{"on":"operator","why":"x","until":"2000-01-01"}}},"released":{"words":"go ahead with the plan"}}' > "$R/.claude-state/start-findings.json"
check "a wait whose date passed counts again" "$T/i8b.jsonl" block "$R"
# Windows review of this PR: the gate compared the wait's date with the UTC date, start-findings.py with the local one.
# One of UTC+14 / UTC-12 always has a local date other than UTC's; on it the gate must judge like the producer.
utcday=$(node -e 'process.stdout.write(new Date().toISOString().slice(0,10))')
tzday=""; for z in Etc/GMT-14 Etc/GMT+12; do
  d=$(TZ=$z node -e 'const n=new Date();process.stdout.write(n.getFullYear()+"-"+String(n.getMonth()+1).padStart(2,"0")+"-"+String(n.getDate()).padStart(2,"0"))')
  [ "$d" != "$utcday" ] && { tzday=$d; tz=$z; break; }
done
if [ -n "$tzday" ]; then
  # until = the earlier of the two dates: ended by the later one, still waiting by the earlier one
  if [[ "$tzday" > "$utcday" ]]; then until=$utcday; want=block; else until=$tzday; want=allow; fi
  printf '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"one","waiting":{"on":"operator","why":"x","until":"%s"}}},"released":{"words":"go ahead with the plan"}}\n' "$until" > "$R/.claude-state/start-findings.json"
  TZ=$tz check "a wait's end is judged on the local date like start-findings.py ($tz, local $tzday, UTC $utcday)" "$T/i8b.jsonl" "$want" "$R"
else
  echo "  SKIP local-date case: this node ignores TZ"
fi
printf '%s\n' '{"findings":{"f9e8d7c6":{"id":"f9e8d7c6","owner":"operator","text":"settings line"}}}' > "$R/.claude-state/start-findings.json"
check "interactive: released BLOCKED, only operator findings open" "$T/i8b.jsonl" allow "$R"
rm -f "$R/.claude-state/start-findings.json"
cat_ledger "$REL" "$REL"
f="$T/i10.jsonl"; { user "go ahead with the plan"; tool Bash; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the CI watcher runs, continue when PR 12 is green"; } > "$f"
check "interactive: a waiter with its condition covers its item only, another released item open" "$f" block "$R"
f="$T/i11.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — CI watcher, PR 12 green
BLOCKED: pkg-b — the operator's word on the deploy"; } > "$f"
check "interactive: both released items named BLOCKED" "$f" allow "$R"
f="$T/i11r.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; tool Bash; asst "RUNNING: pkg-a — its test suite runs in the background, the notification reports the end
BLOCKED: pkg-b — the operator's word on the deploy"; } > "$f"
check "interactive: a released item named RUNNING over a run this turn started, the other BLOCKED" "$f" allow "$R"
f="$T/i11s.jsonl"; { user "go ahead with the plan"; bash_cmd "$MEAS"; asst "RUNNING: pkg-a — its test suite runs in the background
BLOCKED: pkg-b — the operator's word on the deploy"; } > "$f"
check "interactive: the same RUNNING line with no start in the turn does not name pkg-a (control)" "$f" block "$R"
# LIST FILE (operator 2026-12-12, question tool, "Zusammenfassung bauen (Recommended)"): a closing message carried about
# 90 ids to pass this gate. The record carries the ids, the reply one line `BLOCKED: <absolute path> (<count>) — <restorer>`;
# the file counts only when written in this turn and holding exactly <count> ids, under the same conditions as a named id.
tuser() { printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":%s}}\n' "$(ago 1)" "$(js "$1")"; }
LF="$T/list-ok.txt"; printf 'pkg-a\npkg-b\n' > "$LF"; LFN="$(native "$LF")"
f="$T/l1.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $LFN (2) — the operator's word on the deploy"; } > "$f"
check "list: every released id in a fresh list file named by one BLOCKED line" "$f" allow "$R"
LH="$T/list-half.txt"; printf 'pkg-a\n' > "$LH"
f="$T/l2.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $(native "$LH") (1) — the operator's word on the deploy"; } > "$f"
check "list: a released id missing from the file (control)" "$f" block "$R"
f="$T/l3.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $(native "$T/no-such-list.txt") (2) — the operator's word on the deploy"; } > "$f"
check "list: a missing list file (control)" "$f" block "$R"
LS="$T/list-stale.txt"; printf 'pkg-a\npkg-b\n' > "$LS"; node -e 'const t=(Date.now()-7200000)/1000;require("fs").utimesSync(process.argv[1],t,t)' "$(native "$LS")"
f="$T/l4.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $(native "$LS") (2) — the operator's word on the deploy"; } > "$f"
check "list: a list file written before the turn (control)" "$f" block "$R"
out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$f")" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$(native "$G")" 2>&1)
case "$out" in *'Missing: a fresh list file'*) ok "list: the hold names the stale list";; *) bad "list: the stale hold names nothing: ${out: -200}";; esac
f="$T/l5.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $LFN (3) — the operator's word on the deploy"; } > "$f"
check "list: a count that does not match the file (control)" "$f" block "$R"
f="$T/l6.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "RUNNING: $LFN (2) — the suite runs in the background"; } > "$f"
check "list: a RUNNING list line with no live background run (control)" "$f" block "$R"
f="$T/l7.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; tool Bash; asst "RUNNING: $LFN (2) — the suite runs in the background, its notification reports the end"; } > "$f"
check "list: a RUNNING list line over a run this turn started" "$f" allow "$R"
f="$T/l8.jsonl"; { tuser "go ahead with the plan"; asst "BLOCKED: $LFN (2) — the operator's word on the deploy"; } > "$f"
check "list: a list line without measuring the list (control)" "$f" block "$R"
# The hold writes the list itself and names the line: no extra command, and the round trip passes.
rm -f "$R/.claude-state/idle-list-s-list.txt"
f="$T/l9.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "Next: package A."; } > "$f"
out=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"s-list"}' "$(native "$f")" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$(native "$G")" 2>&1)
WL="$R/.claude-state/idle-list-s-list.txt"
case "$out" in *'"block"'*'idle-list-s-list.txt` (2)'*) ok "list: the hold writes the list and names the one line";; *) bad "list: the hold names no list: ${out: -240}";; esac
[ "$(sort "$WL" 2>/dev/null | tr -d '\r' | tr '\n' ' ')" = "pkg-a pkg-b " ] && ok "list: the written list holds the released ids" || bad "list: written list: $(cat "$WL" 2>&1)"
f="$T/l10.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $(native "$WL") (2) — the operator's word on the deploy"; } > "$f"
check "list: the line the hold named passes" "$f" allow "$R"
# ... and still passes in a LATER turn (macOS instance 2026-12-14: a watcher notification opened a new turn, "Missing: a
# fresh list file", and the brain denies the agent writes under .claude-state): the gate's own session list is exempt from
# "written in this turn"; any other list is not (l4), and a list missing an open id still holds (l2).
node -e 'const t=(Date.now()-7200000)/1000;require("fs").utimesSync(process.argv[1],t,t)' "$(native "$WL")"
own_check() { # $1 label, $2 transcript, $3 block|allow, $4 session
  local out; out=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"%s"}' "$(native "$2")" "$(native "$R")" "$4" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$(native "$G")" 2>&1)
  case "$out" in *'"decision":"block"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}";;
    *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:160}'";; esac
}
own_check "list: the gate's own session list, written before this turn, still names its ids" "$f" allow s-list
own_check "list: the same file read by another session counts as stale (control)" "$f" block s-other
# Windows review of #1008 (2026-12-14): on a brain root with a space the hold offered a line it could not read back
# (P1), and an incidental `<abs path> (<n>)` in a line whose ids were all named held a valid end (P2).
RS="$T/My Brain"; rm -rf "$RS"; cp -R "$R" "$RS"; rm -f "$RS/.claude-state/idle-list-s-sp.txt" "$RS/.claude-state/start-findings.json"
f="$T/l9s.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "Next: package A."; } > "$f"
out=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"s-sp"}' "$(native "$f")" "$(native "$RS")" | CLAUDE_PROJECT_DIR="$(native "$RS")" node "$(native "$G")" 2>&1)
WLS="$(native "$RS/.claude-state/idle-list-s-sp.txt")"
# The offered path is read from the parsed reason, not the raw JSON: on Windows the gate builds it with path.join
# (backslashes, escaped in JSON) while native gives the cygpath -m form (Windows delta review of #1008, 2026-12-14).
OFP=$(printf %s "$out" | node -e 'let s="";process.stdin.on("data",(d)=>s+=d).on("end",()=>{let r="";try{r=JSON.parse(s).reason||""}catch(e){}const m=r.match(/BLOCKED: `([^`]+)` \(2\)/);process.stdout.write(m?m[1]:"")})')
case "$out" in *'"block"'*) [ -n "$OFP" ] && [ "${OFP//\\//}" = "${WLS//\\//}" ] && ok "list: on a root with a space the hold offers the path in backticks" || bad "list: the space-root hold offers no backticked line: '$OFP' vs '$WLS' ${out: -240}";; *) bad "list: the space-root hold did not block: ${out: -240}";; esac
f="$T/l10s.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: \`$OFP\` (2) — the operator's word on the deploy"; } > "$f"
check "list: the line the hold offered on a root with a space passes (P1)" "$f" allow "$RS"
f="$T/l10u.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $WLS (2) — the operator's word on the deploy"; } > "$f"
check "list: the same path with a space, not in backticks, is no list (control)" "$f" block "$RS"
f="$T/l14.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the deploy log /var/log/deploy.txt (3) shows the failure, the operator's word on the retry
BLOCKED: pkg-b — the operator's word on the deploy"; } > "$f"
check "list: an incidental path with a count after the item is prose, the ids named directly pass (P2)" "$f" allow "$R"
f="$T/l15.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: pkg-a — the deploy log /var/log/deploy.txt (3) shows the failure, the operator's word on the retry"; } > "$f"
check "list: the same incidental path does not name pkg-b (control)" "$f" block "$R"
# The same for the own start findings, released.
printf '%s\n' '{"findings":{"f1a2b3c4":{"id":"f1a2b3c4","owner":"ai","text":"one"},"f5a6b7c8":{"id":"f5a6b7c8","owner":"ai","text":"two"}},"released":{"words":"go ahead with the plan"}}' > "$R/.claude-state/start-findings.json"
LO="$T/list-own.txt"; printf 'pkg-a\npkg-b\nf1a2b3c4\nf5a6b7c8\n' > "$LO"
f="$T/l11.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $(native "$LO") (4) — the operator's word on the deploy"; } > "$f"
check "list: released ids and own start findings in one list" "$f" allow "$R"
f="$T/l12.jsonl"; { tuser "go ahead with the plan"; bash_cmd "$MEAS"; asst "BLOCKED: $LFN (2) — the operator's word on the deploy"; } > "$f"
check "list: an own start finding missing from the list (control)" "$f" block "$R"
f="$T/l13.jsonl"; { tuser "go ahead with the plan"; asst "HAND STEP: read the router log
BLOCKED: $(native "$LO") (4) — the operator's word on the deploy"; } > "$f"
check "list: a HAND STEP with the own findings in a list" "$f" allow "$R"
rm -f "$R/.claude-state/start-findings.json"
# A release the operator left for a new topic is superseded (evaluation 2026-11-10: 28 of 36 interactive blocks in
# one session, all on a release given hours before the operator moved on).
f="$T/i11b.jsonl"; { user "go ahead with the plan"; asst "On it."; user "the capacitive sensor stays on a new rest value, look at that"; asst "Next: package A."; } > "$f"
check "interactive: a later message on another topic supersedes the release" "$f" allow "$R"
f="$T/i11c.jsonl"; { user "go ahead with the plan"; asst "On it."; user "ok"; asst "Next: package A."; } > "$f"
check "interactive: a short reply does not supersede it" "$f" block "$R"
f="$T/i11d.jsonl"; { user "go ahead with the plan"; asst "On it."; user "pkg-a first, then the rest please"; asst "Next: package A."; } > "$f"
check "interactive: a later message naming the entry keeps it released" "$f" block "$R"
f="$T/i11e.jsonl"; { user "look at the sensor first"; user "now go ahead with the plan"; asst "Next: package A."; } > "$f"
check "interactive: an earlier other topic does not supersede a later release" "$f" block "$R"
# Windows review of #480: a question-tool answer (79 of 80 messages were >= 12 characters, the suffix " (recommended)"
# alone is 14) and a bare continuation prompt are no new topic; a typed new topic still is.
f="$T/i11f.jsonl"; { user "go ahead with the plan"; ask; answer "Yes, merge it (Recommended)"; asst "Merged."; user "ok"; asst "Next: package A."; } > "$f"
check "interactive: a question-tool answer does not supersede the release" "$f" block "$R"
f="$T/i11g.jsonl"; { user "go ahead with the plan"; asst "On it."; user "please continue"; asst "Next: package A."; } > "$f"
check "interactive: a continuation prompt does not supersede the release" "$f" block "$R"
f="$T/i11h.jsonl"; { user "go ahead with the plan"; asst "On it."; user "ok (Recommended)"; asst "Next: package A."; } > "$f"
check "interactive: a short reply with the harness suffix does not supersede it" "$f" block "$R"
f="$T/i11i.jsonl"; { user "go ahead with the plan"; ask; answer "Yes (Recommended)"; asst "Merged."; user "what is still open for me on the website?"; asst "Next: package A."; } > "$f"
check "interactive: a typed new topic after an answer still supersedes" "$f" allow "$R"
cat_ledger "exit: other-side 2026-11-02 — released: \"go ahead with the plan\"" "exit: parked 2026-11-02"
f="$T/i12.jsonl"; { user "go ahead with the plan"; asst "Next: package A."; } > "$f"
check "interactive: a released clause under another exit is no release" "$f" allow "$R"
f="$T/i13.jsonl"; { user "go ahead with the plan"; asst "Next: package A."; } > "$f"
check "interactive: no ledger registry, no released entry" "$f" allow
# WORK-THROUGH ORDERS (2026-12-07, macOS instance): the operator answered the offer to work the own items ("only core
# things, ...") and nothing wrote `released:`; three turns ended on a list of own doable items. The answer to an offer
# (question tool, or a typed reply to an offer text) now releases the ai-does-it entries of its part.
WT="$T/wt"; mkdir -p "$WT/.claude/rules" "$WT/docs"
printf '%s\n' '{"ledgers": ["docs/ledger.md"]}' > "$WT/.claude/rules/ledgers.json"
printf -- '- [ ] Gate fix\n  id: core-a\n  reach: shared (core)\n  exit: ai-does-it 2026-12-07 — main session\n- [ ] Viewer review\n  id: tool-b\n  reach: tool suite\n  exit: ai-does-it 2026-12-07 — topic session\n- [ ] Peer carrier\n  id: peer-c\n  exit: other-side 2026-12-07\n' > "$WT/docs/ledger.md"
askq() { # $1 id, $2 question, $3 first option label
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"AskUserQuestion","input":{"questions":[{"question":%s,"options":[{"label":%s},{"label":"Not now"}]}]}}]}}\n' "$1" "$(js "$2")" "$(js "$3")"; }
ansq() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "The user answered: \"$2\"=\"$3\". Read the answers carefully.")"; }
OQ="2 own open points: the gate fix and the viewer review. Shall I work through them?"
f="$T/wt1.jsonl"; { user "status?"; askq q7 "$OQ" "Yes, work through them (Recommended)"; ansq q7 "$OQ" "Yes, work through them (Recommended)"; asst "Next: core-a, then tool-b."; } > "$f"
check "work-through: the offer answered yes in the question tool, the turn ends on a next list (the 2026-12-07 class)" "$f" block "$WT"
f="$T/wt2.jsonl"; { user "status?"; askq q7 "$OQ" "Yes, work through them (Recommended)"; ansq q7 "$OQ" "Yes, work through them (Recommended)"; bash_cmd "$MEAS"; asst "BLOCKED: core-a — the peer's merge"; } > "$f"
check "work-through: an unscoped yes releases every own entry, one named BLOCKED is not enough" "$f" block "$WT"
f="$T/wt3.jsonl"; { user "status?"; askq q7 "$OQ" "Yes, work through them (Recommended)"; ansq q7 "$OQ" "only core items, the viewer gets its own session"; asst "Next: core-a."; } > "$f"
check "work-through: a scoped answer (only core) releases the core entry" "$f" block "$WT"
f="$T/wt4.jsonl"; { user "status?"; askq q7 "$OQ" "Yes, work through them (Recommended)"; ansq q7 "$OQ" "only core items, the viewer gets its own session"; bash_cmd "$MEAS"; asst "BLOCKED: core-a — the peer's merge"; } > "$f"
check "work-through: the scope leaves the other entry out, core named BLOCKED ends the turn (control)" "$f" allow "$WT"
f="$T/wt5.jsonl"; { asst "State is clean. 2 items are mine - shall I work through them?"; user "go ahead"; asst "PR is open. Next: core-a."; } > "$f"
check "work-through: a typed go-ahead to an offer text releases" "$f" block "$WT"
f="$T/wt6.jsonl"; { user "status?"; askq q7 "$OQ" "Yes, work through them (Recommended)"; ansq q7 "$OQ" "Not now"; asst "Ok, they stay open. Next time: core-a."; } > "$f"
check "work-through: the offer declined releases nothing (control)" "$f" allow "$WT"
f="$T/wt7.jsonl"; { user "go ahead"; asst "Next: core-a."; } > "$f"
check "work-through: a go-ahead with no offer before it releases nothing (control)" "$f" allow "$WT"
f="$T/wt8.jsonl"; { user "status?"; askq q7 "Which colour for the label?" "Blue"; ansq q7 "Which colour for the label?" "go ahead with blue"; asst "Next: core-a."; } > "$f"
check "work-through: a go-ahead to a question that offers no own work releases nothing (control)" "$f" allow "$WT"
f="$T/wt9.jsonl"; { asst "2 items are mine - shall I work through them?"; user "go ahead"; asst "On it."; user "the capacitive sensor stays on a new rest value, look at that"; asst "Next: core-a."; } > "$f"
check "work-through: a later message on another topic supersedes the order (control)" "$f" allow "$WT"
# The measured shape (2026-12-07): the question text carries no offer, its first option is a go-ahead, and the answer is
# free text that names a part. The instance's own words come as data (open-items.json `scope_patterns`); a neutral
# word stands in for the instance's language here, the core repo being English-only.
printf '%s\n' '{"scope_patterns": ["^\\s*merely\\s+(?=\\S)"]}' > "$WT/.claude/rules/open-items.json"
GQ="31 own open points, in this order: the gate fix, the viewer review, the rest. Is this the goal of the session?"
GA="merely core things, the viewer and the modeller are tool suite work, they get a session of their own"
f="$T/wt10.jsonl"; { user "status?"; askq q8 "$GQ" "Yes, work through all of them (Recommended)"; ansq q8 "$GQ" "$GA"; asst "Next: core-a."; } > "$f"
check "work-through: the measured shape, the scope word from instance data, releases the core entry" "$f" block "$WT"
f="$T/wt11.jsonl"; { user "status?"; askq q8 "$GQ" "Yes, work through all of them (Recommended)"; ansq q8 "$GQ" "$GA"; bash_cmd "$MEAS"; asst "BLOCKED: core-a — the peer's merge"; } > "$f"
check "work-through: the same, the tool-suite entry left out of the scope (control)" "$f" allow "$WT"
# A yes to one step is no work-through order (2026-12-10, macOS instance: a yes to "shall I enter this line?" and to
# "shall I wire these three fixes?" each released every own entry; seven held turn ends in a row).
f="$T/wt12.jsonl"; { user "status?"; askq q9 "Shall I enter the option line in the shell profile?" "Yes, enter it (Recommended)"; ansq q9 "Shall I enter the option line in the shell profile?" "Yes, enter it (Recommended)"; asst "Done. Next: core-a."; } > "$f"
check "work-through: a yes to one named step releases no list (control)" "$f" allow "$WT"
f="$T/wt13.jsonl"; { asst "Only the three measured fixes. Shall I wire them one by one?"; user "yes, as said several times"; asst "Wired. Next: core-a."; } > "$f"
check "work-through: a typed yes to an offer of a few named fixes releases no list (control)" "$f" allow "$WT"
printf -- '- [ ] Release cut\n  id: release-cut-now\n  exit: ai-does-it 2026-12-10 — main session\n' >> "$WT/docs/ledger.md"
f="$T/wt14.jsonl"; { asst "The release-cut-now entry is ready. Shall I do it?"; user "yes"; asst "Next: core-a."; } > "$f"
check "work-through: a yes to an offer naming an entry by id releases that entry" "$f" block "$WT"
# The loop watchdog follows the mode (2026-11-03: a list run worked over an hour unarmed). No turn is held for it.
W="$T/wd"; mkdir -p "$W/.claude"
# One state per session (2026-12-17): wdst reads whatever is armed, so a wrong arm shows whatever its file is called.
wdst() { local f; for f in "$W"/.claude-state/loop-watchdog*.state; do [ -f "$f" ] && sed -n 1p "$f"; done; }
export SID=s-one
f="$T/wd1.jsonl"; { user "work through the open points autonomously"; asst "Done with A."; tool ScheduleWakeup; } > "$f"
check "autonomous turn end (watchdog case)" "$f" block "$W" >/dev/null
[ "$(wdst)" = "auto-autonomous-run" ] && ok "an autonomous turn end arms the watchdog when nothing is armed" || bad "not armed: '$(wdst)'"
f="$T/wd2.jsonl"; { user "hello, what is the state?"; asst "Here is the state."; } > "$f"
SID=s-two check "interactive turn end of another session" "$f" allow "$W" >/dev/null
[ "$(wdst)" = "auto-autonomous-run" ] && ok "another session's interactive turn end leaves the guard armed" || bad "another session disarmed it: '$(wdst)'"
check "interactive turn end (watchdog case)" "$f" allow "$W" >/dev/null
[ -z "$(wdst)" ] && ok "back in interactive mode the self-armed watchdog is disarmed" || bad "still armed: '$(wdst)'"
mkdir -p "$W/.claude-state"; printf '%s\n' "night-run" 30 0 0 0 0 > "$W/.claude-state/loop-watchdog.state"
check "interactive turn end, hand-armed run" "$f" allow "$W" >/dev/null
[ "$(wdst)" = "night-run" ] && ok "a watchdog armed by hand is left alone (control)" || bad "hand-armed changed: '$(wdst)'"
SID=s-two check "autonomous turn end beside an un-keyed state" "$T/wd1.jsonl" block "$W" >/dev/null
[ "$(sed -n 3p "$W/.claude-state/loop-watchdog.state")" = 0 ] && ok "an autonomous turn end beats no state but its own" || bad "another state was beaten"
rm -rf "$W/.claude-state"
# A clean end is no life sign (coherence register 2026-12-17: the Stop of a BLOCKED end armed the guard it had just
# disarmed, which then reports the session as dead). $1 label, $2 transcript, $3 gate verdict, $4 armed|none after.
wdcase() {
  check "$1" "$2" "$3" "$W" | grep -a FAIL && fail=1
  local want=""; [ "$4" = armed ] && want=auto-autonomous-run
  [ "$(wdst)" = "$want" ] && ok "watchdog: $1 - $4 after it" || bad "watchdog: $1 - expected $4, got '$(wdst)'"
}
WDB="core/scripts/loop-watchdog.sh disarm --blocked \"the bridge - a reconnect\""
AUTO="work through the open points autonomously"
f="$T/wd3.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; bash_cmd "$WDB"; asst "$BL"; } > "$f"
wdcase "BLOCKED after disarm --blocked (the incident)" "$f" allow none
f="$T/wd3u.jsonl"; { user "$AUTO"; bash_cmd "$WDB"; asst "$BL"; } > "$f"
wdcase "the same end held as unmeasured" "$f" block none
f="$T/wd3q.jsonl"; { user "$AUTO"; bash_at 5 "$MEAS"; bash_at 4 "$WDB"; asst "$BL"; user "<task-notification>CI green</task-notification>"; asst "Noted."; } > "$f"
wdcase "a quiet turn while that end stands" "$f" allow none
wdcase "a later turn that works" "$T/wd1.jsonl" block armed
f="$T/wd4.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; asst "$BL"; } > "$f"
wdcase "an accepted BLOCKED end without the disarm call" "$f" allow none
f="$T/wd5.jsonl"; { user "$AUTO"; bash_cmd "core/scripts/loop-watchdog.sh disarm --session s-dead"; asst "Cleared the old alarm."; } > "$f"
wdcase "a turn that cleared another session's leftover and works on" "$f" block armed
rm -rf "$W/.claude-state"
f="$T/wd6.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; tool Bash; asst "RUNNING: item-c — the suite runs in the background, its notification reports the end"; } > "$f"
wdcase "a RUNNING line, the run goes on" "$f" allow armed
# 2026-12-22 (macOS instance): a RUNNING line over a watcher alone armed the guard; the session waited for others, stayed
# quiet, and was reported as dead. Watchers arm nothing and end a guard this gate armed; work beside them arms on.
start() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"%s","input":{"command":%s%s}}]}}\n' "$1" "$2" "$(js "$3")" "$4"; }
res() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s%s}]}}\n' "$1" "$(js "$2")" "${3:-}"; }
BG=',"run_in_background":true'
RW="RUNNING: item-c — the watch on the peers, its events report"
f="$T/wd7.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_w1 Monitor "COLLAB_WATCH_SHOW=x bash scripts/collab-watch.sh" ""; asst "$RW"; } > "$f"
wdcase "a RUNNING line over the collaboration watch ends the armed guard (the incident)" "$f" allow none
wdcase "the same with nothing armed" "$f" allow none
f="$T/wd8.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_w2 Bash "bash core/scripts/ci-watch.sh pr o/r 7" "$BG"; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a CI watch in the background" "$f" allow none
f="$T/wd8b.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_w2 Bash "env -C /w bash core/scripts/ci-watch.sh pr o/r 7" "$BG"; asst "$RW"; } > "$f"
wdcase "  ... behind env -C <dir>: the folder is no program" "$f" allow none
f="$T/wd9.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_w3 Monitor "tail -f log" ',"persistent":true'; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a persistent Monitor" "$f" allow none
f="$T/wd10.jsonl"; { user "$AUTO"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; asst "Go."; user "go on"; bash_cmd "$MEAS"; start toolu_w1 Monitor "bash scripts/collab-watch.sh" ""; asst "$RW"; } > "$f"
wdcase "a watch beside a suite an earlier turn started" "$f" allow armed
rm -rf "$W/.claude-state"
stopped() { user "$AUTO"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; start toolu_s1 TaskStop "" ",\"task_id\":\"$1\""; res toolu_s1 "Stopped" "${2:-}"; bash_cmd "$MEAS"; start toolu_w1 Monitor "bash scripts/collab-watch.sh" ""; asst "$RW"; }
f="$T/wd11.jsonl"; stopped bxy12z > "$f"
wdcase "a watch after the suite was stopped (it sends no notification)" "$f" allow none
f="$T/wd12.jsonl"; stopped bother > "$f"
wdcase "a watch after ANOTHER run was stopped" "$f" allow armed
rm -rf "$W/.claude-state"
f="$T/wd13.jsonl"; stopped bxy12z ',"is_error":true' > "$f"
wdcase "a watch after the stop failed" "$f" allow armed
rm -rf "$W/.claude-state"
f="$T/wd14.jsonl"; { user "$AUTO"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "refused by a hook" ',"is_error":true'; bash_cmd "$MEAS"; start toolu_w1 Monitor "bash scripts/collab-watch.sh" ""; asst "$RW"; } > "$f"
wdcase "a watch after a background start that was refused" "$f" allow none
f="$T/wd15.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_m1 SendMessage "" ',"to":"peer"'; res toolu_m1 '{"success":true,"message":"sent → uds:/tmp/x.sock; in that session'"'"'s inbox"}'; start toolu_w1 Monitor "bash scripts/collab-watch.sh" ""; asst "$RW"; } > "$f"
wdcase "a watch after a message to another session" "$f" allow none
f="$T/wd16.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_m1 SendMessage "" ',"to":"agent-1"'; res toolu_m1 '{"success":true,"message":"Resuming agent a1","resumedAgentId":"a1"}'; asst "$RW"; } > "$f"
wdcase "an agent this turn resumed" "$f" allow armed
rm -rf "$W/.claude-state"
# 2026-12-22, review of #1187: the start itself carried the RUNNING line, also when it was refused or stopped in the same
# turn - accepted over nothing, and the guard was not armed either. Held now, and a held turn end arms the guard.
f="$T/wd17.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "refused by a hook" ',"is_error":true'; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a start refused in this turn" "$f" block armed
rm -rf "$W/.claude-state"
f="$T/wd18.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; start toolu_s1 TaskStop "" ',"task_id":"bxy12z"'; res toolu_s1 "Stopped"; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a start stopped in this turn" "$f" block armed
rm -rf "$W/.claude-state"
note() { user "<task-notification><task-id>$1</task-id>${2:+<tool-use-id>$2</tool-use-id>}<status>completed</status></task-notification>"; }
queued() { printf '{"type":"attachment","attachment":{"type":"queued_command","commandMode":"task-notification","prompt":%s}}\n' "$(js "<task-notification><task-id>$1</task-id><tool-use-id>$2</tool-use-id><status>completed</status></task-notification>")"; }
f="$T/wd19.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; queued bxy12z toolu_b1; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a start that reported its end before the line" "$f" block armed
rm -rf "$W/.claude-state"
f="$T/wd20.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; asst "$RW"; note bxy12z toolu_b1; } > "$f"
check "  ... that reports its end after the line, before the Stop check (control)" "$f" allow "$W"
f="$T/wd21.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "refused by a hook" ',"is_error":true'; start toolu_b2 Bash "bash suite.sh" "$BG"; res toolu_b2 "Command running in background with ID: bxy34z."; asst "$RW"; } > "$f"
wdcase "a refused start and its repeat that runs (control)" "$f" allow armed
rm -rf "$W/.claude-state"
f="$T/wd22.jsonl"; { user "$AUTO"; bash_cmd "$MEAS"; start toolu_m1 SendMessage "" ',"to":"peer"'; res toolu_m1 '{"success":true,"message":"sent → uds:/tmp/x.sock"}'; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a message to another session only" "$f" block armed
rm -rf "$W/.claude-state"
# an agent resumed in an EARLIER turn works on until its notification, which may name it by its task id alone
resumed() { user "$AUTO"; start toolu_m1 SendMessage "" ',"to":"agent-1"'; res toolu_m1 '{"success":true,"message":"Resuming agent a1","resumedAgentId":"a1b2c3"}'; asst "Go."; "$@"; user "go on"; bash_cmd "$MEAS"; start toolu_w1 Monitor "bash scripts/collab-watch.sh" ""; asst "$RW"; }
f="$T/wd23.jsonl"; resumed true > "$f"
wdcase "a watch beside an agent an earlier turn resumed" "$f" allow armed
f="$T/wd24.jsonl"; resumed note a1b2c3 > "$f"
wdcase "  ... that has reported its end by its task id (control)" "$f" allow none
# a workflow always runs in the background; a RUNNING line over it stood only on whatever else the session had started
# (replay of 700 real RUNNING lines for this fix: six over a live workflow and a message to another session)
f="$T/wd28.jsonl"; { user "$AUTO"; start toolu_f1 Workflow "" ',"scriptPath":"/x/scan.js"'; res toolu_f1 "Workflow launched in background. Task ID: wtf1"; asst "Go."; user "go on"; bash_cmd "$MEAS"; asst "$RW"; } > "$f"
wdcase "a RUNNING line over a workflow" "$f" allow armed
rm -rf "$W/.claude-state"
# work chained with a watcher is work; what only frames the watcher is not; a backslash path names the watcher too
chain() { user "$AUTO"; bash_cmd "$MEAS"; start toolu_w2 Bash "$1" "$BG"; asst "$RW"; }
f="$T/wd25.jsonl"; chain "bash build.sh && bash core/scripts/ci-watch.sh pr o/r 7" > "$f"
wdcase "a build chained before the CI watch" "$f" allow armed
# review of #1199: a list of runners missed every other program
L="$(printf "time%s" out)"   # split: the lint for a real call of it reads this file
for c in "./build-all" "pytest -q" "dotnet test" "go test ./..." "$L 600 cmake --build out"; do
  f="$T/wd25b.jsonl"; chain "$c && bash core/scripts/ci-watch.sh pr o/r 7" > "$f"
  wdcase "'$c' chained before the CI watch" "$f" allow armed
done
f="$T/wd25c.jsonl"; chain "cd /x && git push -q; until ! pgrep -f build; do sleep 5; done; nice -n 19 bash core/scripts/ci-watch.sh pr o/r 7 | node -e 1" > "$f"
wdcase "a push, a wait loop, a lowered priority and a filter around the CI watch are no work (control)" "$f" allow none
f="$T/wd26.jsonl"; chain 'cd /x && CI_WATCH_SHA=abc bash "core/scripts/ci-watch.sh" pr o/r 7 > /x/ci.txt 2>&1; echo rc=$? >> /x/ci.txt; tail -1 /x/ci.txt | node -e "1"' > "$f"
wdcase "  ... a CI watch with its frame only (control)" "$f" allow none
f="$T/wd27.jsonl"; chain 'bash core\scripts\ci-watch.sh pr o/r 7' > "$f"
wdcase "a CI watch named by a backslash path" "$f" allow none
rm -rf "$W/.claude-state"
f="$T/run13.jsonl"; { user "$AUTO"; start toolu_b1 Bash "bash suite.sh" "$BG"; res toolu_b1 "Command running in background with ID: bxy12z."; asst "Go."; user "go on"; start toolu_s1 TaskStop "" ',"task_id":"bxy12z"'; res toolu_s1 "Stopped"; bash_cmd "$MEAS"; asst "$RUN"; } > "$f"
check "a RUNNING line over an earlier run that was stopped is held" "$f" block "$W"
rm -rf "$W/.claude-state"
mkdir -p "$W/.claude-state"; rm -f "$W"/.claude-state/loop-watchdog*; printf '%s\n' "night-run" 30 0 0 0 0 > "$W/.claude-state/loop-watchdog.s-one.state"
check "BLOCKED end of a hand-armed run" "$T/wd4.jsonl" allow "$W" >/dev/null
[ "$(wdst)" = "night-run" ] && ok "a guard armed by hand is not ended by the gate at a BLOCKED end (control)" || bad "hand-armed: '$(wdst)'"
rm -rf "$W/.claude-state"
LOOP_WATCHDOG_AUTO=0 check "switch off" "$T/wd1.jsonl" block "$W" >/dev/null
[ -z "$(wdst)" ] && ok "LOOP_WATCHDOG_AUTO=0 arms nothing (control)" || bad "armed although switched off"
unset SID
# A watcher event that reports only this instance's own doing ends the turn without a continuation (operator decision
# 2026-11-05 after measuring the holds by kind of turn); a peer's event still needs one.
K="$(node -e 'console.log(require(process.argv[1]).keyFor("mac"))' "$(native "$_D/../helpers/instance-key-gate.cjs")")"
ev() { user "<task-notification><task-id>m1</task-id><event>$1</event></task-notification>"; }
f="$T/own1.jsonl"; { user "work through the open points autonomously"; ev "MERGED o/r #15: release (merged by me) — branch is LOCAL in this machine's clone: made on this machine"; asst "Merged, as planned."; } > "$f"
SHARED_MEMORY_SELF=mac check "own merge event, short acknowledgement" "$f" allow
f="$T/own2.jsonl"; { user "work through the open points autonomously"; ev "COMMENT o/r https://x/pull/8#c [me] :: <!-- instance-key: $K --> macOS OK at abc"; asst "My own comment."; } > "$f"
SHARED_MEMORY_SELF=mac check "own comment (own instance key)" "$f" allow
f="$T/own3.jsonl"; { user "work through the open points autonomously"; ev "[Monitor expired after 30m with 7 events delivered. Re-arm it if you still need the watch.]"; asst "Watch expired."; } > "$f"
SHARED_MEMORY_SELF=mac check "watcher state line" "$f" allow
f="$T/peer1.jsonl"; { user "work through the open points autonomously"; ev "COMMENT o/r https://x/pull/8#c [peer] :: <!-- instance-key: 0123456789 --> please change X"; asst "Noted."; } > "$f"
SHARED_MEMORY_SELF=mac check "a peer's comment still needs its continuation" "$f" block
f="$T/peer2.jsonl"; { user "work through the open points autonomously"; ev "SESSIONS: changed
PR o/r #20: fix (peer) — opened on another machine"; asst "Noted."; } > "$f"
SHARED_MEMORY_SELF=mac check "own state line plus a peer's PR still blocks" "$f" block

# The piped view is no measurement, and the refusal's `Missing:` value - the only part the stop dispatcher
# shows - names the form (measured 2026-11-07 on the Windows instance: four blocks in a row on `| head`).
f="$T/pipe.jsonl"; { user "work through the open points autonomously"; bash_cmd "$MEAS | head -40"; asst "BLOCKED: item-c — needs the operator's word on the deploy"; } > "$f"
check "a BLOCKED line after a piped view still blocks" "$f" block
out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$f")" "$(native "$B")" | CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$G")" 2>&1)
case "$out" in *'Missing: own-items measurement (open-items.py as a command of its own, no pipe after it)'*) ok "the Missing value names the form without a pipe";; *) bad "the Missing value does not name the form: ${out: -200}";; esac
f="$T/2.jsonl"
out=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$f")" "$(native "$B")" | CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$G")" 2>&1)
case "$out" in *'Missing: continuation (the next item now, or a BLOCKED / RUNNING / POOL EMPTY / LIST EMPTY line after measuring the list)'*) ok "the continuation Missing value names the end forms";; *) bad "the continuation Missing value names no end form: ${out: -200}";; esac

echo
[ "$fail" -eq 0 ] && echo "autonomous-idle-gate: all cases pass" || echo "autonomous-idle-gate: FAILURES"
exit "$fail"
