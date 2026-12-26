#!/usr/bin/env bash
# Fixture for helpers/reply-record.cjs through the Stop checks that read it (audit-audit 2026-12-14 AA-17, ledger
# series wortmuster-*): stoppen-gate (an announcement: `announces_undone`) and commitment-carrier-gate (a promise:
# `future_promise`). The words still trigger; the reply classifier's record of THIS reply (same session, same tail,
# written for this turn end, the same whole reply by its sha1 where the record names one) decides; no record, another
# session's record, an older record with the same tail (also one landing late), a record dated in the future, a failed
# call or an unwired log leave the words in charge. Shapes not switched keep their words whatever the record says.
# covers: helpers/reply-record.cjs helpers/stoppen-gate.cjs helpers/commitment-carrier-gate.cjs
# Usage: bash scripts/test-reply-record.sh   (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
. "$(dirname "$0")/fixture-lib.sh"
need_subject SG helpers/stoppen-gate.cjs
need_subject CG helpers/commitment-carrier-gate.cjs
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }

CWD="$T/cwd"; mkdir -p "$CWD/.claude-state"
LOG="$CWD/.claude-state/reply-classifier.jsonl"

# $1 session, $2 reply text (raw), $3 model JSON or null, $4 age in s, $5 the text the record names as its whole reply
# (default $2; "-" = no `sha1`, a record of the older writer) -> one hook record as the classifier writes it: the tail
# and the sha1 of the whole folded reply. Default age -0.9: written "after the check started", as live (the classifier
# takes >= 2.3 s; here the record is written before the three node starts that lead to the check), and not more than
# 1 s ahead of the clock. The sha1 is computed here, independent of the reader.
rec() { node -e 'const [s,t,m,a,w]=process.argv.slice(1);const r={at:new Date(Date.now()-1000*Number(a||0)).toISOString(),mode:"hook",session:s,model:JSON.parse(m),text:t.slice(-600)};if(w!=="-")r.sha1=require("crypto").createHash("sha1").update((w||t).replace(/\s+/g," ").trim()).digest("hex");process.stdout.write(JSON.stringify(r)+"\n")' "$1" "$2" "$3" "${4:--0.9}" "${5:-}" >> "$LOG"; }

# The record a case reads is written as the last step before its check: "written after the check started" is a window
# of 1 s around the check's start, and three node starts between record and check outgrew it on a cold Windows runner
# (CI run 50785307245, 2026-12-21: announce-model-no held, 1 of 3 train runs). recnext keeps the arguments, run writes them.
NEXT=; N1=; N2=; N3=; N4=; N5=
recnext() { NEXT=1; N1=$1; N2=$2; N3=$3; N4=${4:-}; N5=${5:-}; }

# $1 case, $2 gate, $3 reply text (raw), $4 expect block|allow
run() {
  local tr="$T/$1.jsonl"
  node -e 'const t=process.argv[1];console.log(JSON.stringify({message:{role:"user",content:"go"}}));console.log(JSON.stringify({message:{role:"assistant",content:[{type:"text",text:t}]}}))' "$3" > "$tr"
  local inp out rc
  inp="$(node -e 'const [tp,cwd,t]=process.argv.slice(1);console.log(JSON.stringify({transcript_path:tp,cwd,session_id:"s1",stop_hook_active:false,last_assistant_message:t}))' "$(native "$tr")" "$(native "$CWD")" "$3")"
  if [ -n "$NEXT" ]; then rec "$N1" "$N2" "$N3" "$N4" "$N5"; NEXT=; fi
  out="$(printf '%s' "$inp" | REPLY_CLASSIFIER_LOG="$(native "$LOG")" REPLY_RECORD_WAIT_MS="${W:-300}" node "$2" 2>&1)"; rc=$?
  if [ "$4" = block ]; then assert_block "$1" "$out" "$rc"; else assert_silent "$1" "$out" "$rc"; fi
}

M_NO='{"announces_undone":false,"waits_on_named":false,"asks_operator":false,"ends_on_own_open":false,"future_promise":false}'
A='Checked the logs. I will build the parser next.'
: > "$LOG"
run announce-no-record "$SG" "$A" block                                    # the words decide without a record
recnext s1 "$A" "$M_NO"
run announce-model-no "$SG" "$A" allow                                     # RED before: the words held it
recnext s1 "1. $A" '{"announces_undone":true,"waits_on_named":false}'
run announce-model-yes "$SG" "1. $A" block
# the model's own wait reading does not release: replayed, it read a wait from other lines in real catches
recnext s1 "2. $A" '{"announces_undone":true,"waits_on_named":true}'
run announce-model-wait-not-enough "$SG" "2. $A" block
recnext s2 "3. $A" "$M_NO"
run announce-other-session "$SG" "3. $A" block                             # another session's record decides nothing
recnext s1 "4. $A" null
run announce-failed-call "$SG" "4. $A" block                               # model null: the words
recnext s1 "5. $A" "$M_NO" 120
run announce-older-same-tail "$SG" "5. $A" block                           # an older reply's record never decides
# an older reply's record that lands AFTER this check started (the async classifier was late) with the same tail: the
# new reply puts a real announcement in front of it; the record's sha1 names the other reply, so it decides nothing
X="Checked the bench log end to end. $(printf 'Every channel reported its frame on time and the counters stayed flat across the run. %.0s' 1 2 3 4)"
recnext s1 "$X" "$M_NO"
run late-other-reply-same-tail "$SG" "I will build the parser next. $X" block   # RED before: the late record released it
# a record of a writer older than v2.1.16 (no sha1) decides nothing: the words do
recnext s1 "6. $A" "$M_NO" -0.9 -
run legacy-record-no-sha1 "$SG" "6. $A" block
# a record dated in the future (a wrong clock, a hand-written line) never decides
recnext s1 "7. $A" "$M_NO" -86400
run future-dated-record "$SG" "7. $A" block                                # RED before: it matched every later reply

# shapes not switched keep their words, whatever the record says
Q='Report is done. Shall I merge it into main?'
recnext s1 "$Q" "$M_NO"
run question-not-switched "$SG" "$Q" block
O='Done with the bench. I still need to update the ledger and post the note.'
recnext s1 "$O" "$M_NO"
run own-open-not-switched "$SG" "$O" block

P='From now on I will always run the lint before every push.'
run promise-no-record "$CG" "$P" block
recnext s1 "$P" "$M_NO"
run promise-model-no "$CG" "$P" allow                                      # RED before
recnext s1 "1. $P" '{"future_promise":true}'
run promise-model-yes "$CG" "1. $P" block

# the record arrives after the check started (the classifier is async): the check waits for it
L='All green. I will tag the release next.'
( sleep 1; rec s1 "$L" "$M_NO" ) &
W=4000 run late-record-waited "$SG" "$L" allow                             # RED before
wait

# an unwired log (not written for a week) is not waited for: the words decide at once
U='Fine. I will run the replay next.'
rec s1 "$U" "$M_NO"
# earlierReadings (question-gate, wortmuster-05-frage-2026-12-11): an EARLIER reply's record - the first one written
# after that reply ended, not a later re-issue with the same tail; no wait.
E="Earlier reply. Is the year right?"
rec sess-e "$E" '{"asks_operator":true}' 600
rec sess-e "$E" '{"asks_operator":false}' 60
er() { node -e 'const [h,c,s,t,end]=process.argv.slice(1);const m=require(h).earlierReadings(c,s,"asks_operator")(t,end||undefined);process.stdout.write(String(m&&m.asks_operator))' "$(native "$ROOT/helpers/reply-record.cjs")" "$(native "$CWD")" "$@"; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ "$(er sess-e "$E" "$(node -e 'process.stdout.write(new Date(Date.now()-700000).toISOString())')")" = true ] && ok "earlier reply: the first record after it ended" || bad "earlier reply read the wrong record"
[ "$(er sess-e "$E")" = false ] && ok "earlier reply without its end time: the newest record" || bad "newest record not read"
[ "$(er other "$E")" = null ] && ok "earlier reply of another session: no reading" || bad "another session's record read"
touch -t 202001010000 "$LOG"
run unwired-log "$SG" "$U" block

echo
fixture_end
