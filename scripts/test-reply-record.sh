#!/usr/bin/env bash
# Fixture for helpers/reply-record.cjs through the three Stop checks that read it (audit-audit 2026-12-14, AA-17):
# stoppen-gate (announcement, closing question), commitment-carrier-gate (future promise), premise-gate (unchecked
# generalisation). The words still trigger; the reply classifier's record of THIS reply (same session, same tail)
# decides; no record, another session's record, a failed call or an unwired log leave the words in charge.
# covers: helpers/reply-record.cjs helpers/stoppen-gate.cjs helpers/commitment-carrier-gate.cjs helpers/premise-gate.cjs
# Usage: bash scripts/test-reply-record.sh   (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
. "$(dirname "$0")/fixture-lib.sh"
need_subject SG helpers/stoppen-gate.cjs
need_subject CG helpers/commitment-carrier-gate.cjs
need_subject PG helpers/premise-gate.cjs
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }

CWD="$T/cwd"; mkdir -p "$CWD/.claude-state"
LOG="$CWD/.claude-state/reply-classifier.jsonl"

# $1 session, $2 reply text (raw), $3 model JSON or null -> one hook record, as reply-classifier.cjs writes it
rec() { node -e 'const [s,t,m]=process.argv.slice(1);process.stdout.write(JSON.stringify({at:new Date().toISOString(),mode:"hook",session:s,model:JSON.parse(m),text:t.slice(-600)})+"\n")' "$1" "$2" "$3" >> "$LOG"; }

# $1 case, $2 gate, $3 reply text (raw), $4 expect block|allow, $5 session (default s1)
run() {
  local tr="$T/$1.jsonl" sid="${5:-s1}"
  node -e 'const t=process.argv[1];console.log(JSON.stringify({message:{role:"user",content:"go"}}));console.log(JSON.stringify({message:{role:"assistant",content:[{type:"text",text:t}]}}))' "$3" > "$tr"
  local inp out rc
  inp="$(node -e 'const [tp,cwd,t]=process.argv.slice(1);console.log(JSON.stringify({transcript_path:tp,cwd,session_id:"s1",stop_hook_active:false,last_assistant_message:t}))' "$(native "$tr")" "$(native "$CWD")" "$3")"
  out="$(printf '%s' "$inp" | REPLY_CLASSIFIER_LOG="$(native "$LOG")" REPLY_RECORD_WAIT_MS="${W:-300}" node "$2" 2>&1)"; rc=$?
  if [ "$4" = block ]; then assert_block "$1" "$out" "$rc"; else assert_silent "$1" "$out" "$rc"; fi
}

A='Checked the logs. I will build the parser next.'
: > "$LOG"
run announce-no-record "$SG" "$A" block                                    # the words decide without a record
rec s1 "$A" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false}'
run announce-model-no "$SG" "$A" allow                                     # RED before: the words held it
rec s1 "$A x" '{"announces_undone":true,"waits_on_named":false,"asks_operator":false}'
run announce-model-yes "$SG" "$A x" block
rec s1 "$A y" '{"announces_undone":true,"waits_on_named":true,"asks_operator":false}'
run announce-waits-named "$SG" "$A y" allow                                # RED before
rec s2 "$A z" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false}'
run announce-other-session "$SG" "$A z" block                              # another session's record decides nothing
rec s1 "$A w" null
run announce-failed-call "$SG" "$A w" block                                # model null: the words

Q='Report is done. Shall I merge it into main?'
run question-no-record "$SG" "Then: $Q" block
rec s1 "$Q" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false}'
run question-model-no "$SG" "$Q" allow                                     # RED before
rec s1 "Also: $Q" '{"announces_undone":false,"waits_on_named":false,"asks_operator":true}'
run question-model-yes "$SG" "Also: $Q" block

O='Done with the bench. I still need to update the ledger and post the note.'
run own-no-record "$SG" "$O" block
rec s1 "$O" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false,"ends_on_own_open":false}'
run own-model-no "$SG" "$O" allow                                          # RED before
rec s1 "Also: $O" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false,"ends_on_own_open":true}'
run own-model-yes "$SG" "Also: $O" block

P='From now on I will always run the lint before every push.'
run promise-no-record "$CG" "$P" block
rec s1 "$P" '{"future_promise":false}'
run promise-model-no "$CG" "$P" allow                                      # RED before
rec s1 "$P x" '{"future_promise":true}'
run promise-model-yes "$CG" "$P x" block

G='That is almost always the cable.

1. **Swap** the cable.'
run premise-no-record "$PG" "$G" block
rec s1 "$G" '{"generalizes_unchecked":false}'
run premise-model-no "$PG" "$G" allow                                      # RED before
rec s1 "$G x" '{"generalizes_unchecked":true}'
run premise-model-yes "$PG" "$G x" block

# the record arrives after the check started (the classifier is async): the check waits for it
L='All green. I will tag the release next.'
( sleep 1; rec s1 "$L" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false}' ) &
W=4000 run late-record-waited "$SG" "$L" allow                             # RED before
wait

# an unwired log (not written for a week) is not waited for: the words decide at once
U='Fine. I will run the replay next.'
rec s1 "$U" '{"announces_undone":false,"waits_on_named":false,"asks_operator":false}'
touch -t 202001010000 "$LOG"
run unwired-log "$SG" "$U" block

echo
fixture_end
