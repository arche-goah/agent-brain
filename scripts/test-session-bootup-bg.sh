#!/usr/bin/env bash
# covers: session-bootup-bg
# Fixture for helpers/session-bootup-bg.sh and scripts/bootup-bg-report.py (local test alpha: the start report in the
# background). Sandbox brain, a stand-in report script (BOOTUP_BG_SCRIPT) that takes two seconds.
# Must: start returns before the report is done and says it is coming; deliver before it is done says so and delivers
# nothing; deliver after it prints the report once; a compaction runs the old way at once; a session without a background
# start gets nothing. The report names the times and finds a line kind the old way had and the new report lacks.
set -u
# A fixture started from a background start report must not carry its child flag into the switch case below.
unset BOOTUP_BG_CHILD
_D="$(cd "$(dirname "$0")" && pwd)"
H="$_D/../helpers/session-bootup-bg.sh"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
fail=0; pass=0; total=0
ok()  { echo "  OK   $1"; pass=$((pass+1)); total=$((total+1)); }
bad() { echo "  FAIL $1"; fail=1; total=$((total+1)); }
mkdir -p "$T/brain" "$T/tr/s-old/tool-results"
printf '#!/usr/bin/env bash\nsleep 2\nprintf "%%s\\n" "=== BRAIN BOOTUP CHECK (x) ===" "git: branch=main uncommitted=3" "memory: 12/200 lines" "=== END BOOTUP ===" "</session-bootup>"\n' > "$T/fake-bootup.sh"
# a home of its own: the switch case runs session-bootup.sh (test-fixture-own-home.sh; its selfheal writes ~/.claude)
mkdir -p "$T/hm"; export HOME="$(native "$T/hm")" USERPROFILE="$(native "$T/hm")"
export CLAUDE_PROJECT_DIR="$(native "$T/brain")" BOOTUP_BG_SCRIPT="$T/fake-bootup.sh"
P='{"session_id":"s-new","source":"startup"}'

t0=$(date +%s); out=$(printf '%s\n' "$P" | bash "$H" start); t1=$(date +%s)
[ $((t1 - t0)) -lt 2 ] && case "$out" in *"in the background"*) true ;; *) false ;; esac \
  && ok "start returns before the report is done and says it is coming" || bad "start: $((t1 - t0)) s, '$out'"
out=$(printf '%s\n' '{"session_id":"s-new","prompt":"hi"}' | BOOTUP_BG_WAIT=0 bash "$H" deliver)
case "$out" in *"still being built"*) ok "deliver before the report is done says so" ;; *) bad "early deliver: '$out'" ;; esac
case "$out" in *"BRAIN BOOTUP"*) bad "early deliver printed a report" ;; *) ok "early deliver prints no report" ;; esac
case "$out" in *"fetch s-new"*"never ask the operator"*) ok "early deliver names the AI's own fetch, not a message from the operator" ;; *) bad "early deliver hint: '$out'" ;; esac
# fetch: the AI's own way, no operator message needed; a second session's fetch delivers once, then says delivered
printf '%s\n' '{"session_id":"s-fx","source":"startup"}' | bash "$H" start >/dev/null
out=$(BOOTUP_BG_FETCH_WAIT=10 bash "$H" fetch s-fx </dev/null)
case "$out" in *"memory: 12/200 lines"*"END BOOTUP"*) ok "fetch waits for the report and prints it" ;; *) bad "fetch: '$out'" ;; esac
out=$(printf '%s\n' '{"session_id":"s-fx","prompt":"after"}' | bash "$H" deliver)
[ -z "$out" ] && ok "  ... and the next prompt does not deliver it again" || bad "fetch then deliver twice: '$out'"
printf '%s\n' '{"session_id":"s-fy","source":"startup"}' | bash "$H" start >/dev/null
BOOTUP_BG_FETCH_WAIT=0 bash "$H" fetch s-fy </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "fetch on an unfinished report exits 1" || bad "fetch unfinished rc=$rc"
out=$(printf '%s\n' '{"session_id":"s-new","prompt":"next"}' | BOOTUP_BG_WAIT=5 bash "$H" deliver)
case "$out" in *"memory: 12/200 lines"*"END BOOTUP"*) ok "deliver after it prints the whole report" ;; *) bad "deliver: '$out'" ;; esac
out=$(printf '%s\n' '{"session_id":"s-new","prompt":"third"}' | bash "$H" deliver)
[ -z "$out" ] && ok "the report is delivered once" || bad "delivered twice: '$out'"
out=$(printf '%s\n' '{"session_id":"s-other","prompt":"hi"}' | bash "$H" deliver)
[ -z "$out" ] && ok "a session without a background start gets nothing" || bad "foreign deliver: '$out'"
out=$(printf '%s\n' '{"session_id":"s-new","source":"compact"}' | bash "$H" start)
case "$out" in *"END BOOTUP"*) ok "a compaction runs the old way at once" ;; *) bad "compact: '$out'" ;; esac
# a report whose script died on the way says so, by deliver and by fetch; a whole one carries no such line (AA-15)
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "=== BRAIN BOOTUP CHECK (x) ===" "git: branch=main"\nexit 1\n' > "$T/dead-bootup.sh"
printf '%s\n' '{"session_id":"s-dead","source":"startup"}' | BOOTUP_BG_SCRIPT="$T/dead-bootup.sh" bash "$H" start >/dev/null
out=$(printf '%s\n' '{"session_id":"s-dead","prompt":"hi"}' | BOOTUP_BG_WAIT=20 bash "$H" deliver)
case "$out" in "!! session start report INCOMPLETE"*"git: branch=main"*) ok "a report cut off on the way says so, first, and still shows what it has" ;; *) bad "dead report: '$out'" ;; esac
grep -q '"session":"s-dead".*"complete":false' "$T/brain/.claude-state/bootup-bg.jsonl" && grep -q '"session":"s-new".*"complete":true' "$T/brain/.claude-state/bootup-bg.jsonl" \
  && ok "the record says which report was whole" || bad "record complete: $(cat "$T/brain/.claude-state/bootup-bg.jsonl")"
grep -q INCOMPLETE "$T/brain/.claude-state/bootup-bg/s-new.out" && bad "a whole report is called incomplete" || ok "a whole report carries no such line (control)"
grep -q '^printf .*</session-bootup>' "$_D/../helpers/session-bootup.sh" && ok "session-bootup.sh writes the end mark the reader looks for" || bad "end mark not written by session-bootup.sh"

grep -q '"event":"deliver","t":[0-9]*,"ready":true' "$T/brain/.claude-state/bootup-bg.jsonl" && grep -q '"ready":false' "$T/brain/.claude-state/bootup-bg.jsonl" \
  && ok "the record holds the start and both deliveries" || bad "record: $(cat "$T/brain/.claude-state/bootup-bg.jsonl")"

# the cut-off session served its cases; the measurement below reads complete ones
grep -v '"s-dead"' "$T/brain/.claude-state/bootup-bg.jsonl" > "$T/rec" && mv "$T/rec" "$T/brain/.claude-state/bootup-bg.jsonl"

# the opt-in switch in session-bootup.sh hands a START over (and only with the instance's data file)
mkdir -p "$T/brain/.claude/rules"; printf '{"enabled": true}\n' > "$T/brain/.claude/rules/bootup-background.json"
t0=$(date +%s); out=$(printf '%s\n' '{"session_id":"s-sw","source":"startup"}' | bash "$_D/../helpers/session-bootup.sh"); t1=$(date +%s)
# Thresholds hold under the parallel brain-check (2026-12-07: hand-off 3 s and a child not done after a fixed 3 s
# there, both green alone) - the hand-off stays far below a full start, the child is polled, not slept for.
[ $((t1 - t0)) -lt 10 ] && case "$out" in *"local alpha bootup-bg"*) true ;; *) false ;; esac \
  && ok "session-bootup.sh with the opt-in hands a start to the background" || bad "switch: $((t1 - t0)) s, '${out:0:200}'"
for _ in $(seq 1 60); do [ -f "$T/brain/.claude-state/bootup-bg/s-sw.done" ] && break; sleep 1; done
[ -f "$T/brain/.claude-state/bootup-bg/s-sw.done" ] && grep -q 'END BOOTUP' "$T/brain/.claude-state/bootup-bg/s-sw.out" \
  && ok "  ... and the background child runs to its end" || bad "switch child: no done/out - files: $(ls "$T/brain/.claude-state/bootup-bg" 2>&1 | tr "\n" " "); out tail: $(tail -c 400 "$T/brain/.claude-state/bootup-bg/s-sw.out" 2>&1 | tr "\n" " ")"
rm -f "$T/brain/.claude/rules/bootup-background.json"

# the report: times from the transcript, the old way's line kinds against the new report
st=$(sed -n 's/.*"session":"s-new","event":"start","t":\([0-9]*\).*/\1/p' "$T/brain/.claude-state/bootup-bg.jsonl" | head -1)
q=$("$PY" -c 'import datetime,sys;print(datetime.datetime.fromtimestamp(int(sys.argv[1])+9,datetime.timezone.utc).isoformat().replace("+00:00","Z"))' "$st")
p=$("$PY" -c 'import datetime,sys;print(datetime.datetime.fromtimestamp(int(sys.argv[1])+5,datetime.timezone.utc).isoformat().replace("+00:00","Z"))' "$st")
printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{}}]}}\n' "$p" "$q" > "$T/tr/s-new.jsonl"
printf '%s\n' "=== BRAIN BOOTUP CHECK (y) ===" "git: branch=main uncommitted=7" "memory: 99/200 lines" "=== END BOOTUP ===" > "$T/tr/s-old/tool-results/hook-1.txt"
out=$("$PY" "$_D/bootup-bg-report.py" --root "$(native "$T/brain")" --transcripts "$(native "$T/tr")"); rc=$?
[ "$rc" = 0 ] && case "$out" in *"start->question 9"*"prompt->question 4"*"delivered True"*"complete True"*"missing vs old: 0"*) true ;; *) false ;; esac \
  && ok "report: times from the transcript, complete, nothing missing against the old way (counts differ)" || bad "report rc=$rc: '$out'"
printf '%s\n' "=== BRAIN BOOTUP CHECK (y) ===" "git: branch=main uncommitted=7" "memory: 99/200 lines" "shared-memory: nothing new" "=== END BOOTUP ===" > "$T/tr/s-old/tool-results/hook-1.txt"
out=$("$PY" "$_D/bootup-bg-report.py" --root "$(native "$T/brain")" --transcripts "$(native "$T/tr")"); rc=$?
[ "$rc" = 1 ] && case "$out" in *"missing vs old: 1"*"shared-memory: nothing new"*) true ;; *) false ;; esac \
  && ok "report: a line kind the old way had and the new report lacks is named, exit 1" || bad "missing kind rc=$rc: '$out'"
out=$("$PY" "$_D/bootup-bg-report.py" --root "$(native "$T/nobrain")" --transcripts "$(native "$T/tr")"); rc=$?
[ "$rc" = 2 ] && case "$out" in *"NOT measured"*) true ;; *) false ;; esac && ok "report: no record is NOT measured (2)" || bad "no record rc=$rc: '$out'"

# writer and reader share one wording: every "being built in the background" line the alpha prints must match the
# regex open-items-gate.cjs reads it with, so a reworded printf cannot silently disable the gate's start exemption
# (review of #880)
_H="$(native "$_D/../helpers")"
out=$(grep -o '"-> Claude: [^"]*background[^"]*"' "$_D/../helpers/session-bootup-bg.sh" | tr -d '"' | tr -d '\r' \
  | node -e "const g=require('$_H/open-items-gate.cjs');let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const l=s.split('\n').filter(Boolean);const miss=l.filter(x=>!g.BOOT_PENDING.test(x));console.log(l.length+' '+miss.length)})")
[ "${out%% *}" -ge 2 ] && [ "${out##* }" = 0 ] && ok "writer lines match the gate's reader regex ($out)" || bad "writer/reader wording drift: '$out'"
node -e "const g=require('$_H/open-items-gate.cjs');process.exit(g.BOOTUP_BG.test('bash core/helpers/session-bootup-bg.sh deliver')?0:1)" \
  && ok "the gate recognises the deliver hook by the script name" || bad "BOOTUP_BG does not match the deliver hook command"

echo "RESULT $pass/$total"
[ "$fail" = 0 ] && echo "session-bootup-bg: all cases pass" || { echo "session-bootup-bg: FAILURES"; exit 1; }
