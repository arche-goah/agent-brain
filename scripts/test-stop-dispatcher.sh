#!/usr/bin/env bash
# covers: stop-dispatcher stop-echo
# Fixture test for the stop dispatcher: does it collect several gates into ONE block,
# keep every gate's cooldown marker, and stay silent when nothing fires?
# Usage: bash scripts/test-stop-dispatcher.sh   (exit 0 = all fixtures pass)
set -u

# A path that travels INSIDE data (a JSON string, an env var read by a native process)
# is not translated by the shell — on Git Bash node would receive /d/a/... or /tmp/...
# and resolve neither. cygpath states the same path natively; elsewhere it is a no-op.
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
# The dispatcher runs only scripts under the project's core/helpers/, scripts/ or .claude/ (or its own
# core). A probe written to a temp folder would be refused, so each config gets its own copy.
inprobe() { # $1 project root, $2 probe file -> native path of the copy
  mkdir -p "$1/.claude/probes"; cp "$2" "$1/.claude/probes/$(basename "$2")"
  native "$1/.claude/probes/$(basename "$2")"
}
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
# ok/bad and every subject come from the shared fixture library: in the core repo a missing subject is a FAIL, never a
# skipped section (measured 2026-11-29: the time recorder was looked up under scripts/hooks/ only, so its two cases
# were skipped in the core on every run), and a block is the decision field, never the header text.
. "$(dirname "$0")/fixture-lib.sh"
need_subject D helpers/stop-dispatcher.cjs
need_subject CG helpers/class-gate.cjs
need_subject PG helpers/premise-gate.cjs
need_subject TG helpers/time-gate.cjs
need_subject SG helpers/stoppen-gate.cjs
need_subject CCG helpers/commitment-carrier-gate.cjs
need_subject TPL templates/rules-instance/stop-checks.json



# The check list is INSTANCE data. Outside a brain there is none, and a dispatcher
# with an empty config correctly does nothing — which would make this fixture pass by
# testing nothing. So it builds its own project root with a minimal config and points
# the dispatcher at that.
CFG="$(mktemp -d)"
mkdir -p "$CFG/.claude/rules"
{
  printf '{"header":"STOP-CHECKS ({n})","checks":['
  printf '{"label":"CLASS","marker":"CLASS-GATE","cmd":"%s","mode":"block",' "$(native "$CG")"
  # ' *' instead of a backslash class: same match, no escape to survive two layers of
  # quoting. The heredoc that used to build this JSON was the only thing in the suite
  # that needed an interpreter, and the only thing that failed on Windows.
  printf '"extract":"Touched this turn: *(.+)","template":"{1} -> class?","basename":true}'
  printf ',{"label":"PREMISE","marker":"PREMISE-GATE","cmd":"%s","mode":"block",' "$(native "$PG")"
  printf '"extract":"Rule-shaped wording: *(.+)","template":"{1} carries an action"}'
  if [ -n "$TG" ]; then
    printf ',{"label":"TIME","marker":"TIME-GATE","cmd":"%s","mode":"record","args":["--record"]}' "$(native "$TG")"
  fi
  printf ']}'
} > "$CFG/.claude/rules/stop-checks.json"
trap 'rm -rf "$T" "$CFG"' EXIT

feed() { # $1 transcript -> dispatcher output
  printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' \
    "$(native "$1")" "$(native "$CFG")" \
    | CLAUDE_PROJECT_DIR="$(native "$CFG")" node "$D" 2>/dev/null
}

# --- a turn that trips THREE gates: time + premise + class -------------------
TR="$T/three.jsonl"
printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$TR"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"That has been open since yesterday. In a conflict the one who lets go last always wins."},{"type":"tool_use","name":"Write","id":"w1","input":{"file_path":"scripts/hooks/probe-fixture.cjs","content":"x"}}]}}' >> "$TR"
OUT="$(feed "$TR")"

assert_block "three findings" "$OUT" 0
case "$OUT" in *'STOP-CHECKS'*) ok "names the combined header";; *) bad "no combined header: $OUT";; esac
n=$(printf '%s' "$OUT" | grep -o '·' | wc -l | tr -d ' ')
[ "$n" -ge 2 ] && ok "collects $n findings in one message" || bad "only $n findings"
# ZEIT is a RECORDING check since 2026-08-20: it must NOT appear in the block, and its
# findings must land in the log instead. Both halves are asserted — a recorder that
# silently records nothing looks exactly like one that had nothing to record.
case "$OUT" in *'[TIME-GATE]'*) bad "TIME-GATE blocked although it only records";; *) ok "TIME-GATE does not block";; esac
if [ -n "$TG" ]; then
  LOG="$CFG/.claude-state/time-gate.jsonl"
  grep -q '"phrase"' "$LOG" 2>/dev/null && ok "recording check wrote to its log" \
    || bad "recorder registered but nothing landed in $LOG"
fi
# Operator 2026-10-10: no codes in the lines. A gate that finds its echo by its label
# (premise-gate) declares it and its line goes out without a token; a gate that does not
# declare it (class-gate, not converted yet) keeps its token, or its cooldown would die.
case "$OUT" in *'[PREMISE-GATE]'*) bad "PREMISE line still carries its token: $OUT";;
  *'PREMISE '*) ok "PREMISE line without a token (gate reads its echo by label)";; *) bad "PREMISE finding lost: $OUT";; esac
# class-gate reads its echo by label since 2026-10-31 too: its line goes out without the token.
case "$OUT" in *'[CLASS-GATE]'*) bad "CLASS line still carries its token: $OUT";;
  *'CLASS '*) ok "CLASS line without a token (gate reads its echo by label)";; *) bad "CLASS finding lost: $OUT";; esac
lines=$(printf '%s' "$OUT" | "$PY" -c "import json,sys; print(len(json.load(sys.stdin)['reason'].splitlines()))")
[ "$lines" -le 6 ] && ok "compact ($lines lines)" || bad "not compact ($lines lines)"

# --- a clean turn: nothing fires --------------------------------------------
TR2="$T/clean.jsonl"
printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$TR2"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"Messwert 34 s steht im Log, sonst nichts offen."}]}}' >> "$TR2"
OUT2="$(feed "$TR2")"
[ -z "$OUT2" ] && ok "silent when no gate fires" || bad "fired on a clean turn: $OUT2"

# --- re-issue pass: stop_hook_active silences everything ---------------------
OUT3="$(printf '{"transcript_path":"%s","stop_hook_active":true,"cwd":"%s"}' \
  "$(native "$TR")" "$(native "$CFG")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG")" node "$D" 2>/dev/null)"
[ -z "$OUT3" ] && ok "silent on the re-issue pass" || bad "blocked twice: $OUT3"

# --- turn kind: a notification turn reaches every check as such; "skip" sits it out ---
# A probe check that always blocks and names the turn kind it was handed. Two entries:
# SKIPPER opts out of notification turns, PLAIN does not (the default).
PROBE="$T/probe.cjs"
printf '%s\n' "let d='';process.stdin.on('data',c=>d+=c);process.stdin.on('end',()=>{let k='none';try{k=JSON.parse(d).turn_kind||'none'}catch(e){}console.log(JSON.stringify({decision:'block',reason:'kind='+k}))});" > "$PROBE"
CFG2="$(mktemp -d)"
mkdir -p "$CFG2/.claude/rules"
printf '{"checks":[{"label":"SKIPPER","marker":"SKIP-PROBE","cmd":"%s","mode":"block","onNotification":"skip"},{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block"}]}' \
  "$(inprobe "$CFG2" "$PROBE")" "$(inprobe "$CFG2" "$PROBE")" > "$CFG2/.claude/rules/stop-checks.json"
trap 'rm -rf "$T" "$CFG" "$CFG2"' EXIT
feed2() {
  printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$1")" "$(native "$CFG2")" \
    | CLAUDE_PROJECT_DIR="$(native "$CFG2")" node "$D" 2>/dev/null
}
NOTE='<system-reminder>\n[SYSTEM NOTIFICATION - NOT USER INPUT]\n<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>\n</system-reminder>'
TN="$T/notif.jsonl"
{ printf '%s\n' '{"message":{"role":"user","content":"frage"}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}'
  printf '{"message":{"role":"user","content":"%s"}}\n' "$NOTE"
  printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"CI green."}]}}'; } > "$TN"
OUT4="$(feed2 "$TN")"
case "$OUT4" in *'SKIP-PROBE'*) bad "skip check ran on a notification turn: $OUT4";; *) ok "onNotification:skip sits out a notification turn";; esac
case "$OUT4" in *'[PLAIN-PROBE]'*) ok "a check without the setting still runs";; *) bad "default check skipped: $OUT4";; esac
case "$OUT4" in *'kind=notification'*) ok "checks are told turn_kind=notification";; *) bad "turn_kind not handed over: $OUT4";; esac

TO="$T/oper.jsonl"
{ cat "$TN"; printf '%s\n' '{"message":{"role":"user","content":"next"}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}'; } > "$TO"
OUT5="$(feed2 "$TO")"
case "$OUT5" in *'SKIP-PROBE'*'PLAIN-PROBE'*|*'PLAIN-PROBE'*'SKIP-PROBE'*) ok "both run on an operator turn";; *) bad "operator turn lost a check: $OUT5";; esac
case "$OUT5" in *'kind=operator'*) ok "checks are told turn_kind=operator";; *) bad "operator kind missing: $OUT5";; esac

# A wired row whose file is gone says so (audit-audit 2026-11-02: the dispatcher skipped it without a word).
CFG3="$T/ghost-cfg"
mkdir -p "$CFG3/.claude/rules"
printf '{"checks":[{"label":"GHOST","marker":"GHOST-GATE","cmd":"scripts/gone-gate.cjs","mode":"block"}]}' \
  > "$CFG3/.claude/rules/stop-checks.json"
OUT6="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TO")" "$(native "$CFG3")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG3")" node "$D" 2>/dev/null)"
rm -rf "$CFG3"
case "$OUT6" in *'GHOST'*'file is missing'*) ok "a wired check with a missing file is named";;
  *) bad "missing check file passed silently: '$OUT6'";; esac

# A frame plus the operator's own words is the operator — and hook feedback after a
# notification does not turn it into an operator turn.
TM="$T/mixed.jsonl"
{ printf '%s\n' '{"message":{"role":"user","content":"frage"}}'
  printf '{"message":{"role":"user","content":"%s and please go on"}}\n' "$NOTE"
  printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}'; } > "$TM"
case "$(feed2 "$TM")" in *'kind=operator'*) ok "frame + operator words = operator";; *) bad "mixed record read as notification";; esac
TF="$T/feedback.jsonl"
{ cat "$TN"; printf '%s\n' '{"message":{"role":"user","content":"Stop hook feedback:\nx"}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"re"}]}}'; } > "$TF"
case "$(feed2 "$TF")" in *'kind=notification'*) ok "hook feedback keeps the notification kind";; *) bad "hook feedback flipped the kind";; esac
# A prompt the operator typed while the agent worked arrives as a queued command, never a user record
# (2026-11-03): after a notification it makes the turn the operator's; a peer's queued message does not.
TQ="$T/queued.jsonl"
{ cat "$TN"; printf '%s\n' '{"type":"attachment","attachment":{"type":"queued_command","prompt":"stop, do X first","origin":{"kind":"human"}}}' \
  '{"message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}'; } > "$TQ"
case "$(feed2 "$TQ")" in *'kind=operator'*) ok "a typed-ahead prompt after a notification = operator";; *) bad "queued human prompt read as notification";; esac
TP="$T/queued-peer.jsonl"
{ cat "$TN"; printf '%s\n' '{"type":"attachment","attachment":{"type":"queued_command","prompt":"from a peer","origin":{"kind":"peer"}}}'; } > "$TP"
case "$(feed2 "$TP")" in *'kind=notification'*) ok "a peer's queued message keeps the notification kind";; *) bad "peer queued message flipped the kind";; esac
TB="$T/blob.jsonl"
{ cat "$TN"; printf '%s\n' '{"type":"api-request-blob","message":{"role":"user","content":"# CLAUDE.md instructions dump"}}'; } > "$TB"
case "$(feed2 "$TB")" in *'kind=notification'*) ok "an api-request-blob is no operator turn";; *) bad "blob record read as the operator";; esac

# --- recorder logs rotate by size, one generation (both ways) -----------------
# A probe recorder that always records one row. Limit 200 bytes: a log above it is
# moved to <name>.1.jsonl and the new row starts a fresh file; a log below it is
# appended to and no older generation appears.
REC="$T/rec.cjs"
printf '%s\n' "console.log(JSON.stringify({record:[{probe:'fresh-row'}]}))" > "$REC"
CFG3="$(mktemp -d)"
mkdir -p "$CFG3/.claude/rules" "$CFG3/.claude-state"
printf '{"checks":[{"label":"REC","marker":"REC-PROBE","cmd":"%s","mode":"record"}]}' \
  "$(inprobe "$CFG3" "$REC")" > "$CFG3/.claude/rules/stop-checks.json"
trap 'rm -rf "$T" "$CFG" "$CFG2" "$CFG3"' EXIT
RLOG="$CFG3/.claude-state/rec-probe.jsonl"
feed3() {
  printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG3")" \
    | STOP_RECORD_MAX_BYTES=200 CLAUDE_PROJECT_DIR="$(native "$CFG3")" node "$D" >/dev/null 2>&1
}
printf '{"probe":"small-old-row"}\n' > "$RLOG"
feed3
if [ ! -f "$CFG3/.claude-state/rec-probe.1.jsonl" ] && grep -q small-old-row "$RLOG" && grep -q fresh-row "$RLOG"; then
  ok "a log below the limit is appended to, not rotated"
else
  bad "a log below the limit was rotated or lost a row"
fi
rm -f "$RLOG"
for _ in 1 2 3 4 5 6 7 8 9 10; do printf '{"probe":"big-old-row-padding-padding"}\n' >> "$RLOG"; done
feed3
if grep -q big-old-row "$CFG3/.claude-state/rec-probe.1.jsonl" 2>/dev/null \
   && grep -q fresh-row "$RLOG" && ! grep -q big-old-row "$RLOG"; then
  ok "a log above the limit moves to .1.jsonl and the new row starts a fresh file"
else
  bad "a log above the limit was not rotated"
fi
# keep_history (2026-12-05: MODE-LOG lost every row before 2026-11-20 after two rotations): a full log moves to a dated
# generation and no older generation is overwritten
printf '{"checks":[{"label":"REC","marker":"REC-PROBE","cmd":"%s","mode":"record","keep_history":true}]}' \
  "$(inprobe "$CFG3" "$REC")" > "$CFG3/.claude/rules/stop-checks.json"
rm -f "$RLOG" "$CFG3/.claude-state/"rec-probe.*.jsonl
for _ in 1 2 3 4 5 6 7 8 9 10; do printf '{"probe":"gen-one-padding-padding"}\n' >> "$RLOG"; done
feed3; sleep 1
for _ in 1 2 3 4 5 6 7 8 9 10; do printf '{"probe":"gen-two-padding-padding"}\n' >> "$RLOG"; done
feed3
n="$(ls "$CFG3/.claude-state/" | grep -acE '^rec-probe\.[0-9]{8}T[0-9]{6}\.jsonl$')"
if [ "$n" -ge 2 ] && grep -lq gen-one "$CFG3/.claude-state/"rec-probe.2*.jsonl && grep -lq gen-two "$CFG3/.claude-state/"rec-probe.2*.jsonl; then
  ok "keep_history: both full generations stay, dated"
else
  bad "keep_history lost a generation ($n dated files)"
fi
rm -f "$CFG3/.claude-state/"rec-probe.2*.jsonl
printf '{"checks":[{"label":"REC","marker":"REC-PROBE","cmd":"%s","mode":"record"}]}' \
  "$(inprobe "$CFG3" "$REC")" > "$CFG3/.claude/rules/stop-checks.json"
# A recorder that ran and found nothing leaves its file, empty, with a fresh mtime (2026-11-26: two record-mode
# gates ran for days with no file at all - "idle" and "dead" looked the same)
printf '%s\n' "console.log(JSON.stringify({}))" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
rm -f "$RLOG" "$CFG3/.claude-state/rec-probe.1.jsonl"
feed3
if [ -f "$RLOG" ] && [ ! -s "$RLOG" ]; then ok "a recorder with nothing to record leaves an empty file (it ran)"
else bad "a recorder with nothing to record left no file"; fi
printf '{"probe":"kept"}\n' > "$RLOG"; touch -t 202001010000 "$RLOG"
feed3
if grep -q kept "$RLOG" && [ "$(find "$RLOG" -newermt 2021-01-01 2>/dev/null)" ]; then ok "an empty run keeps the rows and moves the mtime"
else bad "an empty run lost rows or left the mtime"; fi
# Only a CLEAN run leaves the trace (Windows review of #693): output that is no JSON, or a block without a
# reason, is no clean run - the file stays absent and the recorder reads as stale, not as idle and healthy.
printf '%s\n' "console.log('not json at all')" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
rm -f "$RLOG"; feed3
if [ ! -f "$RLOG" ]; then ok "unparseable output is no clean run (no file)"
else bad "unparseable output left the empty-run file"; fi
printf '%s\n' "console.log(JSON.stringify({decision:'block'}))" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
rm -f "$RLOG"; feed3
if [ ! -f "$RLOG" ]; then ok "a block without a reason is no clean run (no file)"
else bad "a block without a reason left the empty-run file"; fi
printf '%s\n' "" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
rm -f "$RLOG"; feed3
if [ -f "$RLOG" ] && [ ! -s "$RLOG" ]; then ok "a recorder that prints nothing ran clean (empty file)"
else bad "a recorder that prints nothing left no file"; fi
# A marker that is no plain file name records nothing - neither a hit nor an empty run climbs out of .claude-state
printf '%s\n' "console.log(JSON.stringify({}))" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
cp "$CFG3/.claude/rules/stop-checks.json" "$T/stop-checks.keep"
printf '{"checks":[{"label":"ESC","marker":"../../escaped","cmd":"%s","mode":"record"}]}' \
  "$(inprobe "$CFG3" "$REC")" > "$CFG3/.claude/rules/stop-checks.json"
feed3
printf '%s\n' "console.log(JSON.stringify({record:[{probe:'hit'}]}))" > "$REC"; inprobe "$CFG3" "$REC" >/dev/null
feed3
if [ -z "$(find "$CFG3" "$(dirname "$CFG3")" -maxdepth 2 -name 'escaped.jsonl' 2>/dev/null)" ]; then
  ok "a marker with a path in it writes no log outside .claude-state"
else bad "a marker with a path in it wrote outside .claude-state"; rm -f "$(dirname "$CFG3")/escaped.jsonl"; fi
# ... and says so (Windows review 2026-11-28: the refusal was silent); a marker with a non-ASCII letter or a space
# is a plain file name and keeps recording, as it did before the marker rule.
EOUT="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG3")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG3")" node "$D" 2>/dev/null)"
case "$EOUT" in *'ESC'*'is no plain file name'*) ok "a refused marker is named, not silent";;
  *) bad "a refused marker passed silently: '$EOUT'";; esac
for M in "NAÏVE-CHECK" "OPEN POINTS"; do
  printf '{"checks":[{"label":"WIDE","marker":"%s","cmd":"%s","mode":"record"}]}' \
    "$M" "$(inprobe "$CFG3" "$REC")" > "$CFG3/.claude/rules/stop-checks.json"
  ML="$CFG3/.claude-state/$(printf '%s' "$M" | node -e 'process.stdin.on("data",d=>process.stdout.write(String(d).toLowerCase()))').jsonl"
  rm -f "$ML"; feed3
  if grep -q '"probe":"hit"' "$ML" 2>/dev/null; then ok "marker '$M' records its hit"
  else bad "marker '$M' recorded nothing"; fi
done
cp "$T/stop-checks.keep" "$CFG3/.claude/rules/stop-checks.json"

# --- a gate without --record in a recorder slot: its block is recorded, never shown ---
# premise-gate has no record mode; until 2026-10-23 its block was dropped in a record slot
# and the log never came into being. Both halves: it lands in the log, and it does not block.
BLK="$T/blk.cjs"
printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'probe premise'}))" > "$BLK"
printf '{"checks":[{"label":"BLK","marker":"BLK-PROBE","cmd":"%s","mode":"record"}]}' \
  "$(inprobe "$CFG3" "$BLK")" > "$CFG3/.claude/rules/stop-checks.json"
BOUT="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG3")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG3")" node "$D" 2>/dev/null)"
case "$BOUT" in *'probe premise'*) bad "a block in a record slot reached the turn";; *) ok "a block in a record slot does not block";; esac
grep -q '"would_block":true' "$CFG3/.claude-state/blk-probe.jsonl" 2>/dev/null \
  && ok "a block in a record slot lands in the log as would_block" \
  || bad "a block in a record slot was dropped — the recorder records nothing"

# --- a BLOCKING check leaves the same trace (audit of the checks 2026-11-30): before, only record rows wrote a
# log, and for a blocking check the transcript was the one proof that it ran or held a turn ---
BLOG="$CFG3/.claude-state/blk-live.runs.jsonl"   # a blocking check traces to <marker>.runs.jsonl (review of #730)
OWNLOG="$CFG3/.claude-state/blk-live.jsonl"       # the name a blocking gate may own for its own log
blockcfg() { printf '{"checks":[{"label":"LIVE","marker":"%s","cmd":"%s"}]}' "$1" "$(inprobe "$CFG3" "$BLK")" > "$CFG3/.claude/rules/stop-checks.json"; }
blockrun() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG3")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG3")" node "$D" 2>/dev/null; }
blockcfg BLK-LIVE; rm -f "$BLOG"
BOUT="$(blockrun)"
case "$BOUT" in *'"decision":"block"'*'probe premise'*) ok "control: a blocking check still blocks";; *) bad "the blocking check did not block: '$BOUT'";; esac
if grep -q '"blocked":true' "$BLOG" 2>/dev/null && grep -q '"reason":"probe premise"' "$BLOG" && grep -q '"check":"BLK-LIVE"' "$BLOG"; then
  ok "a block of a blocking check lands in its log as blocked, with the reason"
else bad "a blocking check blocked and wrote no log row: $(cat "$BLOG" 2>&1)"; fi
grep -q '"would_block"' "$BLOG" 2>/dev/null && bad "a real block was logged as would_block" || ok "a real block is not logged as would_block"
[ ! -e "$OWNLOG" ] && ok "the gate's own log name stays untouched: one block, one row (Windows review of #730)" || bad "the dispatcher wrote into <marker>.jsonl, the name a gate owns: $(cat "$OWNLOG")"
printf '%s\n' "console.log(JSON.stringify({}))" > "$BLK"; inprobe "$CFG3" "$BLK" >/dev/null
rm -f "$BLOG"; BOUT="$(blockrun)"
if [ -z "$BOUT" ] && [ -f "$BLOG" ] && [ ! -s "$BLOG" ]; then ok "a blocking check that ran clean leaves an empty file (it ran)"
else bad "a clean blocking run left no trace, or blocked: '$BOUT'"; fi
printf '%s\n' "console.log('not json at all')" > "$BLK"; inprobe "$CFG3" "$BLK" >/dev/null
rm -f "$BLOG"; blockrun >/dev/null
[ ! -f "$BLOG" ] && ok "a blocking check with unparseable output leaves no clean-run trace" || bad "unparseable output of a blocking check left the clean-run file"
printf '%s\n' "process.exit(3)" > "$BLK"; inprobe "$CFG3" "$BLK" >/dev/null
rm -f "$BLOG"; blockrun >/dev/null
[ ! -f "$BLOG" ] && ok "a blocking check that crashed leaves no clean-run trace" || bad "a crashed blocking check left the clean-run file"
printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'probe premise'}))" > "$BLK"; inprobe "$CFG3" "$BLK" >/dev/null
blockcfg "../../escaped"
BOUT="$(blockrun)"
case "$BOUT" in *'"decision":"block"'*'probe premise'*) ok "a blocking check whose marker is no file name still blocks (the log is the lesser thing)";;
  *) bad "a marker that is no file name stopped a blocking check: '$BOUT'";; esac
[ -z "$(find "$CFG3" "$(dirname "$CFG3")" -maxdepth 2 -name 'escaped.jsonl' 2>/dev/null)" ] \
  && ok "... and writes no log outside .claude-state" || { bad "a blocking check's marker wrote outside .claude-state"; rm -f "$(dirname "$CFG3")/escaped.jsonl"; }

# --- re-issue pass: only a check that opts in runs (onReissue), a loud let-through is forwarded ---
# stoppen-gate since 2026-10-15: an operator decision re-issued as closing prose instead of
# through the question tool must not pass by repetition — so the re-issue has to reach it.
CFG4="$(mktemp -d)"
mkdir -p "$CFG4/.claude/rules"
LOUD="$T/loud.cjs"
printf '%s\n' "console.log(JSON.stringify({systemMessage:'let through loudly'}))" > "$LOUD"
trap 'rm -rf "$T" "$CFG" "$CFG2" "$CFG3" "$CFG4"' EXIT
feed4() { # $1 transcript, $2 stop_hook_active
  printf '{"transcript_path":"%s","stop_hook_active":%s,"cwd":"%s"}' "$(native "$1")" "$2" "$(native "$CFG4")" \
    | CLAUDE_PROJECT_DIR="$(native "$CFG4")" node "$D" 2>/dev/null
}
printf '{"checks":[{"label":"REISSUE","marker":"REISSUE-PROBE","cmd":"%s","mode":"block","onReissue":"run"},{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block"}]}' \
  "$(inprobe "$CFG4" "$PROBE")" "$(inprobe "$CFG4" "$PROBE")" > "$CFG4/.claude/rules/stop-checks.json"
OUT6="$(feed4 "$TR2" true)"
case "$OUT6" in *'[REISSUE-PROBE]'*) ok "an opted-in check runs on the re-issue pass";; *) bad "opted-in check silent on re-issue: $OUT6";; esac
case "$OUT6" in *'PLAIN-PROBE'*) bad "a check without onReissue ran on the re-issue pass: $OUT6";; *) ok "a check without onReissue stays silent on the re-issue pass";; esac
printf '{"checks":[{"label":"LOUD","marker":"LOUD-PROBE","cmd":"%s","mode":"block"}]}' \
  "$(inprobe "$CFG4" "$LOUD")" > "$CFG4/.claude/rules/stop-checks.json"
OUT7="$(feed4 "$TR2" false)"
case "$OUT7" in *'"decision"'*) bad "a let-through turned into a block: $OUT7";;
  *'[LOUD-PROBE]'*) bad "a let-through carries a token: $OUT7";;
  *'LOUD — let through loudly'*) ok "a check's systemMessage reaches the operator without a block, named by its label";;
  *) bad "systemMessage swallowed: $OUT7";; esac
# End to end with the real stoppen-gate and the template's entry: the prose decision question
# re-issued after the gate's own block blocks again, in full; without onReissue it passes.
if [ -n "$SG" ]; then
  TQ="$T/reissue.jsonl"
  { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"The fix is ready. Should I proceed with the merge?"}]}}'
    printf '%s\n' '{"message":{"role":"user","content":"Stop hook feedback:\nCLOSING QUESTION — Closing question - ask it through the question tool   [STOPPEN-GATE]"}}'
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"The fix is ready. Should I proceed with the merge?"}]}}'; } > "$TQ"
  sgcfg() { # $1 extra key ("" or ,"onReissue":"run")
    printf '{"checks":[{"label":"CLOSING QUESTION","marker":"STOPPEN-GATE","cmd":"%s","mode":"block","extract":"Closing question in this reply: *(.+)","template":"Closing question {1}"%s}]}' \
      "$(native "$SG")" "$1" > "$CFG4/.claude/rules/stop-checks.json"
  }
  sgcfg ',"onReissue":"run"'
  OUT8="$(feed4 "$TQ" true)"
  case "$OUT8" in *'[STOPPEN-GATE]'*) bad "stoppen line still carries its token: $OUT8";;
    *'"decision":"block"'*'question tool'*) ok "stoppen-gate judges its own re-issue behind the dispatcher, reason in full";;
    *) bad "stoppen-gate re-issue not judged: $OUT8";; esac
  # The same re-issue after an echo WITHOUT the token (the form the dispatcher writes now):
  # the gate has to recognise its own line by the label the dispatcher handed it.
  TQL="$T/reissue-label.jsonl"
  { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"The fix is ready. Should I proceed with the merge?"}]}}'
    printf '%s\n' '{"message":{"role":"user","content":"Stop hook feedback:\nCLOSING QUESTION — Closing question - ask it through the question tool"}}'
    printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"The fix is ready. Should I proceed with the merge?"}]}}'; } > "$TQL"
  sgcfg ',"onReissue":"run"'
  case "$(feed4 "$TQL" true)" in *'"decision":"block"'*'question tool'*) ok "stoppen-gate finds its token-free echo by the label it was handed";;
    *) bad "token-free echo not recognised: $(feed4 "$TQL" true)";; esac
  sgcfg ''
  OUT9="$(feed4 "$TQ" true)"
  [ -z "$OUT9" ] && ok "without onReissue the re-issue passes as before" || bad "re-issue judged without opt-in: $OUT9"
fi

# A template check marked required runs in a brain whose instance file lacks it (2026-10-26:
# a check added to the template later otherwise ships and runs nowhere).
if [ -n "$CCG" ] && [ -n "$TPL" ]; then
  P="$T/req-brain"; mkdir -p "$P/.claude/rules"; ln -s "$ROOT" "$P/core"
  printf '%s\n' '{"checks":[]}' > "$P/.claude/rules/stop-checks.json"
  TR="$T/req.jsonl"
  { printf '%s\n' '{"type":"user","message":{"role":"user","content":"why did you not restart it?"}}'
    printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"From now on I keep the watcher running while the desk runs."}]}}'; } > "$TR"
  feedreq() { printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$TR")" "$(native "$P")" | CLAUDE_PROJECT_DIR="$P" node "$D"; }
  case "$(feedreq)" in *'"decision":"block"'*) ok "a required template check runs although the instance file does not list it";;
    *) bad "required template check did not run: $(feedreq)";; esac
  printf '%s\n' '{"checks":[],"disabled":{"COMMITMENT-CARRIER-GATE":"test brain, operator 2026-10-26"}}' > "$P/.claude/rules/stop-checks.json"
  [ -z "$(feedreq)" ] && ok "disabled by name with a reason: the required check stays off" || bad "disabled check still ran: $(feedreq)"
  printf '%s\n' '{"checks":[],"disabled":{"COMMITMENT-CARRIER-GATE":""}}' > "$P/.claude/rules/stop-checks.json"
  case "$(feedreq)" in *'"decision":"block"'*) ok "disabled WITHOUT a reason does not switch it off";;
    *) bad "an empty reason switched the required check off";; esac
  # `--list` (2026-11-14): the effective list for a reader - instance checks plus the template's
  # required ones, a disabled one left out - printed without reading stdin (stdin is closed here).
  lst() { CLAUDE_PROJECT_DIR="$P" node "$D" --list < /dev/null; }
  has() { # has <list json> <instance|template|config|absent>
    "$PY" -c 'import json,sys
d=json.loads(sys.argv[1]); m={c["marker"]:c for c in d["checks"]}; req=m.get("COMMITMENT-CARRIER-GATE")
tests={"instance": "OWN-PROBE" in m and "fromTemplate" not in m.get("OWN-PROBE", {}),
       "template": bool(req) and req.get("fromTemplate") is True,
       "config": str(d.get("config", "")).endswith(".claude/rules/stop-checks.json"),
       "absent": req is None}
sys.exit(0 if tests[sys.argv[2]] else 1)' "$1" "$2"; }
  printf '%s\n' '{"checks":[{"label":"OWN","marker":"OWN-PROBE","cmd":"x.cjs","mode":"record"}]}' > "$P/.claude/rules/stop-checks.json"
  L="$(lst)"
  has "$L" instance && ok "--list names an instance check" || bad "--list misses the instance check: ${L:0:200}"
  has "$L" template && ok "--list names a required template check the instance lacks, marked fromTemplate" || bad "--list misses the required template check: ${L:0:200}"
  has "$L" config && ok "--list names the config file it read" || bad "--list names no config: ${L:0:200}"
  printf '%s\n' '{"checks":[],"disabled":{"COMMITMENT-CARRIER-GATE":"test brain"}}' > "$P/.claude/rules/stop-checks.json"
  L="$(lst)"
  has "$L" absent && ok "--list leaves out a required check disabled with a reason" || bad "--list still names the disabled check: ${L:0:200}"
fi

# The template's open-items line names the branch that fired (2026-10-28: a fixed sentence read
# "missing from the first reply" for the close-report branch). A stand-in gate prints that reason.
if [ -n "$TPL" ]; then
  P="$T/oi-brain"; mkdir -p "$P/.claude/rules"
  printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'The close report leaves out what the session start lists as ours and is still open — the operator shuts down on this answer. Missing: core#7'}))" > "$T/oi-gate.cjs"
  node -e 'const fs=require("fs");const c=JSON.parse(fs.readFileSync(process.argv[1],"utf8")).checks.find(x=>x.marker==="OPEN-ITEMS-GATE");c.cmd=process.argv[2];fs.writeFileSync(process.argv[3],JSON.stringify({checks:[c]}))' \
    "$(native "$ROOT/templates/rules-instance/stop-checks.json")" "$(inprobe "$P" "$T/oi-gate.cjs")" "$(native "$P/.claude/rules/stop-checks.json")"
  TR="$T/oi.jsonl"; printf '%s\n' '{"type":"user","message":{"role":"user","content":"close"}}' > "$TR"
  OI=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$TR")" "$(native "$P")" | CLAUDE_PROJECT_DIR="$P" node "$D")
  case "$OI" in *"The close report leaves out"*"missing: core#7"*) ok "open-items line names the branch and what is missing";;
    *) bad "open-items line: $OI";; esac
  case "$OI" in *"first reply"*) bad "open-items line still says first reply: $OI";; *) ok "no first-reply wording on a close-report block";; esac
  # The idle check's template line matches every "Missing:" branch of the gate (2026-10-31: the
  # gate grew "own-items measurement"; the template matched only "continuation" and the full text went out).
  printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'AUTONOMOUS-IDLE: this turn ends on a BLOCKED line, but the list behind it was not measured in this turn. Missing: own-items measurement'}))" > "$T/idle-gate.cjs"
  node -e 'const fs=require("fs");const c=JSON.parse(fs.readFileSync(process.argv[1],"utf8")).checks.find(x=>x.marker==="AUTONOMOUS-IDLE");c.cmd=process.argv[2];fs.writeFileSync(process.argv[3],JSON.stringify({checks:[c]}))' \
    "$(native "$ROOT/templates/rules-instance/stop-checks.json")" "$(inprobe "$P" "$T/idle-gate.cjs")" "$(native "$P/.claude/rules/stop-checks.json")"
  ID=$(printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$TR")" "$(native "$P")" | CLAUDE_PROJECT_DIR="$P" node "$D")
  case "$ID" in *"missing: own-items measurement"*) ok "idle line names the missing branch in one short line";;
    *) bad "idle line: $ID";; esac
  case "$ID" in *"not measured in this turn"*) bad "idle line still carries the full text: $ID";; *) ok "idle line without the gate's full text";; esac
fi

# --- one short line per finding, the cut text in a detail file (2026-10-31) -----------------
# A gate text of several sentences whose template does not match (the gate's wording moved on)
# used to go out in full. Now: the first sentence, cut; the full text in .claude-state/stop-detail.txt.
CFG5="$T/cfg5"; mkdir -p "$CFG5/.claude/rules"
LONG="$T/long.cjs"
printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'AUTONOMOUS-IDLE: this turn ends on a BLOCKED line, but the list behind it was not measured. Run the own-items measurement now, do what it lists.\nMissing: own-items measurement'}))" > "$LONG"
feed5() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG5")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG5")" node "$D" 2>/dev/null; }
printf '{"header":"","checks":[{"label":"IDLE","marker":"IDLE-PROBE","cmd":"%s","mode":"block","extract":"Missing: continuation","template":"never matches"},{"label":"SECOND","marker":"SECOND-PROBE","cmd":"%s","mode":"block","short":"own items not measured"}]}' \
  "$(inprobe "$CFG5" "$LONG")" "$(inprobe "$CFG5" "$LONG")" > "$CFG5/.claude/rules/stop-checks.json"
OUT10="$(feed5)"
case "$OUT10" in *'Run the own-items'*) bad "a cut line still carries the gate's full text: $OUT10";; *) ok "a template that no longer matches cuts to the first sentence";; esac
case "$OUT10" in *'IDLE'*'this turn ends on a BLOCKED line'*) ok "the first sentence stays (the finding is not swallowed)";; *) bad "first sentence lost: $OUT10";; esac
case "$OUT10" in *'SECOND'*'own items not measured'*) ok "a fixed short line replaces the text";; *) bad "short line not used: $OUT10";; esac
case "$OUT10" in *'Details: .claude-state/stop-detail.txt'*) ok "the reply names the detail file once";; *) bad "no detail pointer: $OUT10";; esac
grep -q 'Run the own-items measurement now' "$CFG5/.claude-state/stop-detail.txt" 2>/dev/null \
  && ok "the detail file holds the full text" || bad "detail file lacks the full text"
case "$OUT10" in *'"reason":"\n'*|*'"reason":"·'*) ok "an empty header prints no header line";; *'STOP-CHECKS'*) bad "empty header still printed";; *) bad "unexpected shape: $OUT10";; esac
case "$OUT10" in *'"reason":"\n'*) bad "an empty header left an empty first line: $OUT10";; *) ok "no empty first line";; esac
# re-issue line (2026-11-29): every block ends saying the whole closing message comes again; a brain words it, "" = off
case "$OUT10" in *'Re-issue the whole closing message'*) ok "a block ends with the default re-issue line";; *) bad "no re-issue line: $OUT10";; esac
case "$OUT10" in *'\n— Re-issue the whole'*) ok "the re-issue line carries the fixed lead";; *) bad "no fixed lead before the re-issue line: $OUT10";; esac
for off in '""' '"  "' false null 0; do
  printf '{"header":"","reissueLine":%s,"checks":[{"label":"SECOND","marker":"SECOND-PROBE","cmd":"%s","mode":"block","short":"own items not measured"}]}' \
    "$off" "$(inprobe "$CFG5" "$LONG")" > "$CFG5/.claude/rules/stop-checks.json"
  OUT10B="$(feed5)"
  case "$OUT10B" in *'Re-issue'*) bad "reissueLine $off did not turn the line off: $OUT10B";; *'own items not measured'*) ok "reissueLine $off turns the line off";; *) bad "unexpected shape: $OUT10B";; esac
done
printf '{"header":"","reissueLine":"Ganze Nachricht neu.","checks":[{"label":"SECOND","marker":"SECOND-PROBE","cmd":"%s","mode":"block","short":"own items not measured"}]}' \
  "$(inprobe "$CFG5" "$LONG")" > "$CFG5/.claude/rules/stop-checks.json"
case "$(feed5)" in *'Ganze Nachricht neu.'*) ok "a brain words the re-issue line";; *) bad "own re-issue wording not used";; esac
# A UTF-8 BOM (PowerShell 5.1 Out-File) made the whole config unreadable: nothing blocked, silently.
printf '\xef\xbb\xbf{"header":"","checks":[{"label":"SECOND","marker":"SECOND-PROBE","cmd":"%s","mode":"block","short":"own items not measured"}]}' \
  "$(inprobe "$CFG5" "$LONG")" > "$CFG5/.claude/rules/stop-checks.json"
case "$(feed5)" in *'"decision":"block"'*) ok "a stop-checks.json with a BOM is read";; *) bad "a BOM drops the config";; esac

# --- loop brake (2026-10-31): the third block in a row of one check lets the turn end -------------
# Measured: 27 runs of >= 3 consecutive blocks of one check, the longest 33. A check that judges text
# the new reply cannot change has no exit; the dispatcher ends the loop loudly instead.
CFG6="$T/cfg6"; mkdir -p "$CFG6/.claude/rules"
printf '{"checks":[{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block"}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
fb() { printf '{"message":{"role":"user","content":"Stop hook feedback:\\nPLAIN — kind=operator   [PLAIN-PROBE]"}}\n'; }
said() { printf '{"message":{"role":"assistant","content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
feed6() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$1")" "$(native "$CFG6")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG6")" node "$D" 2>/dev/null; }
L1="$T/loop1.jsonl"; { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'; said a; fb; said b; } > "$L1"
case "$(feed6 "$L1")" in *'"decision":"block"'*) ok "a second block in a row still blocks";; *) bad "braked too early: $(feed6 "$L1")";; esac
L2="$T/loop2.jsonl"; { cat "$L1"; fb; said c; } > "$L2"
OUT11="$(feed6 "$L2")"
case "$OUT11" in *'"decision"'*) bad "the third block in a row still blocks: $OUT11";;
  *'PLAIN'*'loop brake'*) ok "the third block in a row ends the turn with a loud line";; *) bad "loop brake silent: $OUT11";; esac
grep -q '"marker":"PLAIN-PROBE"' "$CFG6/.claude-state/stop-loops.jsonl" 2>/dev/null && ok "the loop is recorded" || bad "loop not recorded"
L3="$T/loop3.jsonl"; { cat "$L2"; printf '%s\n' '{"message":{"role":"user","content":"weiter"}}'; said d; } > "$L3"
case "$(feed6 "$L3")" in *'"decision":"block"'*) ok "an operator prompt resets the count";; *) bad "count not reset by a prompt";; esac
L4="$T/loop4.jsonl"; { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'; said a; fb; said b
  printf '%s\n' '{"message":{"role":"user","content":"Stop hook feedback:\nOTHER — x   [OTHER-PROBE]"}}'; said c; fb; said d; } > "$L4"
case "$(feed6 "$L4")" in *'"decision":"block"'*) ok "a feedback without the check breaks its streak";; *) bad "streak not broken by another check's feedback";; esac
# The REAL echo (2026-11-29): the feedback record the harness writes back carries the re-issue line too.
realfb() { # $1 dispatcher output -> the feedback record built from its reason
  printf '%s' "$1" | node -e 'let s="";process.stdin.on("data",(c)=>{s+=c;}).on("end",()=>{const r=JSON.parse(s).reason;process.stdout.write(JSON.stringify({message:{role:"user",content:"Stop hook feedback:\n"+r}})+"\n");})'
}
R0="$T/loopr0.jsonl"; { printf '%s\n' '{"message":{"role":"user","content":"frage"}}'; said a; } > "$R0"
FIRST6="$(feed6 "$R0")"
case "$FIRST6" in *'Re-issue the whole closing message'*) ok "the loop fixture's block carries the re-issue line";; *) bad "no re-issue line in the loop fixture: $FIRST6";; esac
R1="$T/loopr1.jsonl"; { cat "$R0"; realfb "$FIRST6"; said b; } > "$R1"
case "$(feed6 "$R1")" in *'"decision":"block"'*) ok "with the real two-line echo a second block still blocks";; *) bad "real echo: braked too early";; esac
R2="$T/loopr2.jsonl"; { cat "$R1"; realfb "$FIRST6"; said c; } > "$R2"
case "$(feed6 "$R2")" in *'"decision"'*) bad "real echo: the third block still blocks";;
  *'PLAIN'*'loop brake'*) ok "with the real two-line echo the third block ends the turn";; *) bad "real echo: loop brake silent";; esac
# A check's own loopLimit (2026-12-04): with loopLimit 4 the third block in a row still blocks, the fifth brakes; a value
# below the default is ignored.
printf '{"checks":[{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block","loopLimit":4}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
case "$(feed6 "$L2")" in *'"decision":"block"'*) ok "loopLimit 4: the third block in a row still blocks";; *) bad "loopLimit 4 braked at the third block";; esac
L5="$T/loop5.jsonl"; { cat "$L2"; fb; said d; fb; said e; } > "$L5"
case "$(feed6 "$L5")" in *'"decision"'*) bad "loopLimit 4: the fifth block still blocks";; *'loop brake'*) ok "loopLimit 4: the fifth block brakes";; *) bad "loopLimit 4: fifth block silent";; esac
printf '{"checks":[{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block","loopLimit":1}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
case "$(feed6 "$L1")" in *'"decision":"block"'*) ok "loopLimit below the default is ignored (the second block still blocks)";; *) bad "loopLimit 1 lowered the brake";; esac
printf '{"checks":[{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block"}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
# A re-issue wording that starts with another check's label is not read as that check's echo.
printf '{"reissueLine":"OTHER message again","checks":[{"label":"PLAIN","marker":"PLAIN-PROBE","cmd":"%s","mode":"block"}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
FIRST6B="$(feed6 "$R0")"
printf '{"reissueLine":"OTHER message again","checks":[{"label":"OTHER","marker":"OTHER-PROBE","cmd":"%s","mode":"block"}]}' "$(inprobe "$CFG6" "$PROBE")" > "$CFG6/.claude/rules/stop-checks.json"
R3="$T/loopr3.jsonl"; { cat "$R0"; realfb "$FIRST6B"; said b; realfb "$FIRST6B"; said c; } > "$R3"
case "$(feed6 "$R3")" in *'"decision":"block"'*) ok "a re-issue line starting with a label does not count as that check's echo";;
  *) bad "a re-issue line starting with OTHER braked OTHER: $(feed6 "$R3")";; esac

# --- path check (2026-11-16): a row naming a script outside the allowed folders does not run ---
# Whoever can write stop-checks.json could otherwise run any file at every turn end.
CFG7="$T/cfg7"; mkdir -p "$CFG7/.claude/rules"
printf '{"checks":[{"label":"OUTSIDE","marker":"OUTSIDE-PROBE","cmd":"%s","mode":"block"}]}' "$(native "$PROBE")" > "$CFG7/.claude/rules/stop-checks.json"
feed7() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$(native "$CFG7")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG7")" node "$D" 2>/dev/null; }
OUT12="$(feed7)"
case "$OUT12" in *'kind='*) bad "a script outside the allowed folders ran: $OUT12";; *) ok "a script outside the allowed folders does not run";; esac
case "$OUT12" in *'OUTSIDE'*'outside the allowed folders'*) ok "the refusal is named in one line";; *) bad "refusal not named: $OUT12";; esac
mkdir -p "$CFG7/scripts"; cp "$PROBE" "$CFG7/scripts/probe.cjs"
printf '{"checks":[{"label":"CLIMB","marker":"CLIMB-PROBE","cmd":"scripts/../../../%s/probe.cjs","mode":"block"}]}' "$(basename "$T")" > "$CFG7/.claude/rules/stop-checks.json"
case "$(feed7)" in *'kind='*) bad "a .. path climbed out and ran";; *'outside the allowed folders'*) ok "a .. path cannot climb out";; *) bad "climb case: $(feed7)";; esac
printf '{"checks":[{"label":"INSIDE","marker":"INSIDE-PROBE","cmd":"scripts/probe.cjs","mode":"block"}]}' > "$CFG7/.claude/rules/stop-checks.json"
case "$(feed7)" in *'kind='*) ok "a script under scripts/ runs";; *) bad "an allowed script was refused: $(feed7)";; esac
# The same project reached through a symlink (2026-12-04, macOS instance: a shell in a symlinked project path refused
# every check). The row names the script by its real path, the project dir is the link. Skipped where ln -s cannot link.
LNK="$T/cfg7-link"
if ln -s "$CFG7" "$LNK" 2>/dev/null && [ -L "$LNK" ]; then
  printf '{"checks":[{"label":"VIALINK","marker":"VIALINK-PROBE","cmd":"%s","mode":"block"}]}' "$(native "$CFG7/scripts/probe.cjs")" > "$CFG7/.claude/rules/stop-checks.json"
  OUT13="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$LNK" | CLAUDE_PROJECT_DIR="$LNK" node "$D" 2>/dev/null)"
  case "$OUT13" in *'kind='*) ok "a project reached through a symlink runs its own script";; *) bad "symlinked project refused its own script: $OUT13";; esac
  printf '{"checks":[{"label":"OUTSIDE","marker":"OUTSIDE-PROBE","cmd":"%s","mode":"block"}]}' "$(native "$PROBE")" > "$CFG7/.claude/rules/stop-checks.json"
  OUT14="$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$TR2")" "$LNK" | CLAUDE_PROJECT_DIR="$LNK" node "$D" 2>/dev/null)"
  case "$OUT14" in *'kind='*) bad "through a symlink, a script outside the allowed folders ran: $OUT14";; *) ok "through a symlink, a script outside still does not run (control)";; esac
else
  ok "symlink cases skipped (ln -s cannot link here)"
fi

# --- SubagentStop (2026-12-05): only rows marked "subagent": true run, on the AGENT's transcript, as recorders ---
CFG8="$T/cfg8"; mkdir -p "$CFG8/.claude/rules" "$CFG8/.claude-state"
printf '{"checks":[{"label":"SUBROW","marker":"SUB-PROBE","cmd":"%s","mode":"block","subagent":true},{"label":"MAINROW","marker":"MAIN-PROBE","cmd":"%s","mode":"block"}]}' \
  "$(inprobe "$CFG8" "$PROBE")" "$(inprobe "$CFG8" "$PROBE")" > "$CFG8/.claude/rules/stop-checks.json"
AGT="$T/agent.jsonl"; printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"done"}]}}' > "$AGT"
feed8() { printf '{"hook_event_name":"%s","transcript_path":"%s","agent_transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$1" "$(native "$TR")" "$(native "$AGT")" "$(native "$CFG8")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG8")" node "$D" 2>/dev/null; }
OUT8="$(feed8 SubagentStop)"
case "$OUT8" in *'"decision":"block"'*) bad "a subagent stop blocked (rows run as recorders there): $OUT8";; *) ok "a subagent stop does not block";; esac
case "$(cat "$CFG8/.claude-state/sub-probe.jsonl" 2>/dev/null)" in *'would_block'*) ok "the subagent row ran and recorded";; *) bad "the subagent row did not record";; esac
[ -f "$CFG8/.claude-state/main-probe.jsonl" ] && bad "a row without subagent:true ran on a subagent stop" || ok "a row without subagent:true sits a subagent stop out"
case "$(feed8 Stop)" in *'MAINROW'*) ok "the main Stop still runs every row (control)";; *) bad "main Stop lost its rows";; esac
# An agent that reports through the SubagentHandback tool (Claude Code v2.1.271+, measured 2026-12-06 on a macOS
# instance: 2 of 2 agent transcripts carried their report only there, the last text block was closing text or empty):
# the rows must read the REPORT, not the closing text.
SEEN="$T/seen-probe.cjs"
printf '%s\n' "const fs=require('fs');let d='';process.stdin.on('data',c=>d+=c);process.stdin.on('end',()=>{const i=JSON.parse(d);let last='';for(const l of fs.readFileSync(i.transcript_path,'utf8').split('\n')){if(!l)continue;const r=JSON.parse(l);const c=(r.message||{}).content;if(r.message&&r.message.role==='assistant'&&Array.isArray(c))for(const b of c)if(b.type==='text')last=b.text;}fs.writeFileSync(process.env.CLAUDE_PROJECT_DIR+'/.claude-state/seen.txt',last);});" > "$SEEN"
printf '{"checks":[{"label":"SEENROW","marker":"SEEN-PROBE","cmd":"%s","mode":"record","subagent":true}]}' "$(inprobe "$CFG8" "$SEEN")" > "$CFG8/.claude/rules/stop-checks.json"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"h1","name":"SubagentHandback","input":{"message":"REPORT: 12 of 12 measured"}}]}}' \
  '{"message":{"role":"assistant","content":[{"type":"text","text":"closing words"}]}}' > "$AGT"
feed8 SubagentStop > /dev/null
case "$(cat "$CFG8/.claude-state/seen.txt" 2>/dev/null)" in *'REPORT: 12 of 12 measured'*) ok "a handed-back report is what the agent rows read";; *) bad "the rows read the closing text, not the handed-back report: $(cat "$CFG8/.claude-state/seen.txt" 2>/dev/null)";; esac
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"plain final text"}]}}' > "$AGT"
feed8 SubagentStop > /dev/null
case "$(cat "$CFG8/.claude-state/seen.txt" 2>/dev/null)" in 'plain final text') ok "an agent without a handback is read as it stands (control)";; *) bad "plain agent transcript changed: $(cat "$CFG8/.claude-state/seen.txt" 2>/dev/null)";; esac
rm -rf "$CFG8"

# --- scope (2026-12-05, operator: gates only where they are needed) - both directions ------------
# A probe that always blocks, declared with a scope: it runs only where the session used its tools or wrote in its
# paths; no scope, an unreadable scope or no evidence-reading possible = it runs.
CFG8="$T/cfg8"; mkdir -p "$CFG8/.claude/rules" "$CFG8/werk"
SPROBE="$T/scope-probe.cjs"
printf '%s\n' "console.log(JSON.stringify({decision:'block',reason:'scope probe fired'}))" > "$SPROBE"
SP="$(inprobe "$CFG8" "$SPROBE")"
scfg() { printf '{"checks":[{"label":"SCOPED","marker":"SCOPED-PROBE","cmd":"%s","mode":"block","scope":%s}]}' "$SP" "$1" > "$CFG8/.claude/rules/stop-checks.json"; }
feed8() { printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$1")" "$(native "$CFG8")" \
  | CLAUDE_PROJECT_DIR="$(native "$CFG8")" node "$D" 2>/dev/null; }
TRN="$T/no-td.jsonl"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"talking about TouchDesigner only"},{"type":"tool_use","name":"Read","id":"r1","input":{"file_path":"notes.md"}}]}}' > "$TRN"
TRY="$T/td.jsonl"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"mcp__touchdesigner__execute_python_script","id":"t1","input":{"script":"x"}}]}}' > "$TRY"
TRP="$T/werk.jsonl"
printf '{"cwd":"%s","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"%s/werk/a.md"}}]}}\n' "$(native "$CFG8")" "$(native "$CFG8")" > "$TRP"
scfg '{"tools":"mcp__touchdesigner.*"}'
[ -z "$(feed8 "$TRN")" ] && ok "scope: no tool of the domain, only words about it - the check sits out" || bad "scope: fired without evidence"
case "$(feed8 "$TRY")" in *'scope probe fired'*) ok "scope: a tool of the domain was used - the check runs";; *) bad "scope: evidence ignored";; esac
scfg '{"paths":["werk"]}'
case "$(feed8 "$TRP")" in *'scope probe fired'*) ok "scope: a write into the domain path - the check runs";; *) bad "scope: path write ignored";; esac
[ -z "$(feed8 "$TRN")" ] && ok "scope: no write into the domain path - the check sits out" || bad "scope: path scope fired without a write"
scfg '{"tools":"(unclosed"}'
case "$(feed8 "$TRN")" in *'scope probe fired'*) ok "scope: an unreadable scope runs the check (in doubt it runs)";; *) bad "scope: a broken scope switched the check off";; esac
scfg '"not an object"'
case "$(feed8 "$TRN")" in *'scope probe fired'*) ok "scope: a scope of the wrong type runs the check";; *) bad "scope: wrong type switched it off";; esac
# Windows review of this PR: an empty or non-string `tools` sat out against "wrong type runs"
scfg '{"tools":""}'
case "$(feed8 "$TRN")" in *'scope probe fired'*) ok "scope: an empty tools value runs the check";; *) bad "scope: an empty tools value switched it off";; esac
scfg '{"tools":5}'
case "$(feed8 "$TRN")" in *'scope probe fired'*) ok "scope: a non-string tools value runs the check";; *) bad "scope: a numeric tools value switched it off";; esac
# Windows review: a write made only by a sub-agent (its own transcript under <session>/subagents/) is evidence too
TRS="$T/sub.jsonl"; mkdir -p "$T/sub/subagents"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Agent","id":"a1","input":{"prompt":"edit it"}}]}}' > "$TRS"
printf '{"cwd":"%s","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e2","input":{"file_path":"%s/werk/b.md"}}]}}\n' "$(native "$CFG8")" "$(native "$CFG8")" > "$T/sub/subagents/agent-x.jsonl"
scfg '{"paths":["werk"]}'
case "$(feed8 "$TRS")" in *'scope probe fired'*) ok "scope: a write by a sub-agent into the domain path - the check runs";; *) bad "scope: a sub-agent's write was not read";; esac
# Windows review: the folder test folded no case, so a lower-case drive letter or a Git Bash /d/... path sat out.
# The path rule is one function (check-scope.cjs pathInside), the dispatcher's allowed-folder test uses it too;
# its win32 branch is tested here on every OS, the end-to-end form below where the root has a drive letter.
CS="$(native "$(dirname "$D")/check-scope.cjs")"
pin() { node -e 'const {pathInside}=require(process.argv[1]);process.stdout.write(String(pathInside(process.argv[2],process.argv[3],process.argv[4])))' "$CS" "$@"; }
[ "$(pin 'd:/Brain/werk/a.md' 'D:/Brain/werk' win32)" = true ] && ok "pathInside win32: a lower-case drive letter is inside" || bad "pathInside win32: lower-case drive letter"
[ "$(pin 'D:/BRAIN/WERK/a.md' 'D:/Brain/werk' win32)" = true ] && ok "pathInside win32: an upper-cased path is inside" || bad "pathInside win32: upper-cased path"
[ "$(pin '/d/Brain/werk/a.md' 'D:/Brain/werk' win32)" = true ] && ok "pathInside win32: a Git Bash /d/... path is inside" || bad "pathInside win32: Git Bash form"
[ "$(pin 'D:\Brain\werk\a.md' 'D:/Brain/werk' win32)" = true ] && ok "pathInside win32: a backslash path is inside" || bad "pathInside win32: backslash form"
[ "$(pin 'D:/Brain/werkstatt/a.md' 'D:/Brain/werk' win32)" = false ] && ok "pathInside win32: a sibling with the same prefix is outside" || bad "pathInside win32: prefix sibling counted inside"
[ "$(pin '/x/Werk/a.md' '/x/werk' linux)" = false ] && ok "pathInside posix: case still counts (control)" || bad "pathInside posix: folded case"
[ "$(pin '/d/x/a.md' '/d/x' linux)" = true ] && ok "pathInside posix: /d/... is a plain path there (control)" || bad "pathInside posix: /d/ rewritten"
NR="$(native "$CFG8")"
case "$NR" in [A-Za-z]:*)
  LOW="$(printf %s "${NR:0:1}" | tr 'A-Z' 'a-z')${NR:1}"
  printf '{"cwd":"%s","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e3","input":{"file_path":"%s/werk/c.md"}}]}}\n' "$LOW" "$LOW" > "$T/low.jsonl"
  case "$(feed8 "$T/low.jsonl")" in *'scope probe fired'*) ok "scope: a write with a lower-case drive letter runs the check";; *) bad "scope: lower-case drive letter sat out";; esac;;
esac
rm -rf "$CFG8"

# time per check: start and end in the hook-timing log, a check killed at its limit is a timeout without an end
CFG9="$(mktemp -d)"; mkdir -p "$CFG9/.claude/rules" "$CFG9/scripts"
printf 'process.stdin.resume();process.stdin.on("end",()=>console.log("{}"));\n' > "$CFG9/scripts/quick.cjs"
printf 'setTimeout(()=>console.log("{}"),20000);\n' > "$CFG9/scripts/stuck.cjs"
printf '{"checks":[{"label":"Q","marker":"QUICK","cmd":"scripts/quick.cjs"},{"label":"S","marker":"STUCK","cmd":"scripts/stuck.cjs"}]}\n' > "$CFG9/.claude/rules/stop-checks.json"
TL="$CFG9/.claude-state/hook-timing/timing.jsonl"
feed9() { printf '{"hook_event_name":"Stop"}' | CLAUDE_PROJECT_DIR="$(native "$CFG9")" STOP_CHECK_LIMIT_MS=1500 BRAIN_HOOK_TIMING="${1:-1}" node "$D"; }
CLAUDE_PROJECT_DIR="$(native "$CFG9")" node "$D" --list </dev/null >/dev/null; [ ! -e "$TL" ] && ok "timing: --list only reads, no line" || bad "timing: --list wrote $(cat "$TL")"
feed9 0 >/dev/null; [ ! -e "$TL" ] && ok "timing: switched off, nothing is written" || bad "timing: written although off"
feed9 >/dev/null
grep -q '"hook":"quick.cjs","ev":"end","ms":[0-9]*,"code":0,"via":"stop-dispatcher.cjs"' "$TL" && ok "timing: a check's end carries its time" || bad "timing end: $(cat "$TL" 2>&1)"
grep -q '"hook":"stuck.cjs","ev":"timeout","ms":1[0-9]*' "$TL" && ok "timing: a killed check is a timeout" || bad "timing timeout: $(cat "$TL" 2>&1)"
grep -q '"hook":"stuck.cjs","ev":"end"' "$TL" && bad "timing: a killed check has an end" || ok "timing: ... and has no end"
case "$(node "$(native "$(dirname "$D")/../hooks/hook-timing.cjs")" --report "$(native "$TL")")" in *"stuck.cjs: runs 1, unfinished 1"*) ok "timing: the report counts it unfinished";; *) bad "timing report";; esac
# the limit is read from every real turn end's environment too: a value outside 1000..10000 is no limit (review of #1235)
printf 'setTimeout(()=>console.log(JSON.stringify({decision:"block",reason:"SLOWHOLD x"})),400);\n' > "$CFG9/scripts/quick.cjs"
printf '{"checks":[{"label":"Q","marker":"SLOWHOLD","cmd":"scripts/quick.cjs"}]}\n' > "$CFG9/.claude/rules/stop-checks.json"
lost=""
for v in 1 100 999 -1 1.5 0 word 10001 999999999999; do
  case "$(printf '{"hook_event_name":"Stop"}' | CLAUDE_PROJECT_DIR="$(native "$CFG9")" STOP_CHECK_LIMIT_MS="$v" BRAIN_HOOK_TIMING=0 node "$D" 2>&1)" in *'"decision":"block"'*) ;; *) lost="$lost $v";; esac
done
[ -z "$lost" ] && ok "limit: a stray value switches no check off" || bad "limit: the check was lost with$lost"
rm -rf "$CFG9"

echo
fixture_end
