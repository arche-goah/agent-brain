#!/usr/bin/env bash
# covers: case-register
#
# Fixture for scripts/case-register.py: a throwaway brain with a carrier register, its symptom checks flipped by one
# file. Both directions on every decision: a red check is accepted and a green one refused for a todo; an effective
# case whose symptom returns falls back to open (exit 1) and a held one is rechecked; root-now is refused without its
# four-part proof and accepted with it; hand-written statuses other than retired are refused.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$HERE/fixture-lib.sh"
need_subject CR scripts/case-register.py
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }   # OS-3: a path handed to native Python as data
B="$T/brain"
mkdir -p "$B/.claude/rules" "$B/docs/maintenance" "$B/scripts"
git init -q "$B"
printf '{"allowed": ["test", "grep", "git rev-parse", "node scripts/zz-fixture-test.cjs", "node scripts/zz-other-test.cjs", "bash scripts/zz-fixture-test.sh", "git ls-files"]}\n' > "$B/.claude/rules/ledgers.json"
printf '# Carrier register\n\n## 2026-01-01 — an old entry without a status\nid: old-one\ncause: x\n' > "$B/docs/maintenance/carrier-register.md"
REG="$B/docs/maintenance/carrier-register.md"
CRR() { "$PY" "$CR" --root "$(nat "$B")" --today 2026-12-01 "$@"; }
NEW() {  # NEW id way check should-have [extra args]
  local id="$1" way="$2" chk="$3" sh="$4"; shift 4
  CRR new --id "$id" --title "title $id" --incident "what happened" --cause "A produced B" --invariant "the rule" \
    --replay "3 of 40 sessions" --way "$way" --why "the reason" --thinking "seen, level, dropped" --class "class one" \
    --check "$chk" --should-have "$sh" "$@"
}
SH="stop check X, W6: never triggered"

# --- new: the check decides
out=$(NEW t1 todo "test -f symptom-gone" "$SH"); rc=$?
[[ $rc == 0 && $out == *"registered t1"*"status way-chosen"* ]] && grep -q '^status: way-chosen' "$REG" \
  && ok "todo with a red check is registered as way-chosen" || bad "todo red: rc=$rc $out"
touch "$B/symptom-gone"
out=$(NEW t2 todo "test -f symptom-gone" "$SH"); rc=$?
[[ $rc == 1 && $out == *"green NOW"* ]] && ! grep -q '^id: t2$' "$REG" \
  && ok "todo with a green check is refused and not written" || bad "todo green: rc=$rc $out"
rm -f "$B/symptom-gone"
out=$(NEW t3 todo "rm -f x" "$SH"); rc=$?
[[ $rc == 1 && $out == *"could not run (not permitted)"* ]] && ok "a writing check is refused (not permitted)" || bad "not permitted: rc=$rc $out"
out=$(NEW t1 todo "test -f symptom-gone" "$SH"); rc=$?
[[ $rc == 1 && $out == *"stands in the register already"* ]] && ok "a duplicate id is refused" || bad "dup id: rc=$rc $out"
out=$(CRR new --id t4 --title x --incident x --cause x --invariant x --replay "3 of 4 runs" --way todo --why y \
  --thinking x --class "" --check "test -f nope" --should-have "$SH"); rc=$?
[[ $rc == 1 && $out == *"--class is empty"* ]] && ok "an empty class is refused" || bad "empty class: rc=$rc $out"

# --- new: form is normalised, unknown content refused
out=$(NEW t5 "todo - because it waits on X" "test -f nope" "stop check X, w6 never triggered"); rc=$?
[[ $rc == 0 && $out == *"-> way todo"* && $out == *"written as W6"* ]] && grep -q '^way: todo — because it waits on X · the reason$' "$REG" \
  && grep -q '^should-have: stop check X, W6 never triggered$' "$REG" \
  && ok "way with its reason is split and a loose w6 is written W6" || bad "normalise: rc=$rc $out"
out=$(NEW t6 todo "test -f nope" "stop check X, W99: no such class"); rc=$?
[[ $rc == 1 && $out == *"W99"*"does not define"* ]] && ok "a weakness class the core page does not define is refused" || bad "W99: rc=$rc $out"
out=$(NEW t6r todo "test -f nope" "merge gate X, R2: asked for the same proof again"); rc=$?
[[ $rc == 0 ]] && grep -q '^should-have: merge gate X, R2: asked' "$REG" && ok "a false-red class is taken as a class" || bad "R2: rc=$rc $out"
out=$(NEW t6s todo "test -f nope" "merge gate X, R99: no such class"); rc=$?
[[ $rc == 1 && $out == *"R99"*"does not define"* ]] && ok "a false-red class the core page does not define is refused" || bad "R99: rc=$rc $out"
out=$(NEW t6t todo "test -f nope" "merge gate X, r 2: asked for the same proof again"); rc=$?
[[ $rc == 0 ]] && grep -q '^should-have: merge gate X, R2: asked for the same proof again$' "$REG" && ok "a loose r 2 is written R2" || bad "r 2: rc=$rc $out"
out=$(NEW t6u todo "test -f nope" "rack check in rack R99, W6: never triggered"); rc=$?
[[ $rc == 0 && $out == *"R99 is no class"* ]] && ok "another R number beside a known class is a word, and the note says so" || bad "rack R99: rc=$rc $out"
out=$(NEW t7 todo "test -f nope" "stop check X without a class"); rc=$?
[[ $rc == 1 && $out == *"weakness class"* ]] && ok "a should-have without a class is refused" || bad "no class: rc=$rc $out"
out=$(CRR new --id t8 --title x --incident x --cause x --invariant x --replay "looked at it" --way agent --why y \
  --thinking x --class c --check "test -f nope" --should-have "$SH"); rc=$?
[[ $rc == 0 && $out == *"replay carries no count"* ]] && grep -q '^replay: none - not counted (given: looked at it) - recheck 2026-12-15$' "$REG" \
  && ok "a count-less replay is written as none - not counted - recheck" || bad "replay: rc=$rc $out"
out=$(NEW w1 "nothing for an agent here" "test -f nope" "$SH"); rc=$?
[[ $rc == 1 && $out == *"names none of them"* ]] && ok "a negated way names no way" || bad "negated way: rc=$rc $out"
out=$(NEW w2 "not fixable here - named limit" "test -f nope" "$SH"); rc=$?
[[ $rc == 0 && $out == *"-> way limit"* ]] && ok "a negation in another clause leaves the way" || bad "other clause: rc=$rc $out"
out=$(NEW t9 todo "audit: how often a later audit finds the behaviour in a session" "$SH"); rc=$?
[[ $rc == 0 && $out == *"check audit"* ]] && ok "an audit: check is accepted without running" || bad "audit: rc=$rc $out"

# --- new: root-now needs its four-part proof
out=$(NEW r1 root-now "test -f fixed" "$SH"); rc=$?
[[ $rc == 1 && $out == *"(1) --carrier names no existing FILE"* ]] && ok "root-now without a carrier file is refused" || bad "r1: rc=$rc $out"
printf '// gate\n' > "$B/scripts/zz-fixture-gate.cjs"
printf "require('./zz-fixture-gate.cjs')\n" > "$B/scripts/zz-fixture-test.cjs"
printf '// another suite\n' > "$B/scripts/zz-other-test.cjs"
# audit-audit 2026-12-21 AA-7: an empty gate named only in a note, an unrelated test and "1 of 1" read as proven
printf '{"_note":"scripts/zz-fixture-gate.cjs was removed","hooks":{}}\n' > "$B/.claude/settings.json"
out=$(NEW n1 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs"); rc=$?
[[ $rc == 1 && $out == *"(2)"*"never triggered"* ]] && ok "root-now with a carrier named only in a note is refused" || bad "n1: rc=$rc $out"
out=$(NEW r2 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs"); rc=$?
[[ $rc == 1 && $out == *"(2)"*"never triggered"* ]] && ok "root-now with an unwired carrier is refused" || bad "r2: rc=$rc $out"
# Windows CI 2026-12-21: brain on C:, core on D: - relpath raises ValueError, root-now died with a traceback. The tool runs
# as a process here (sitecustomize patches relpath before main), so mutation-probe.py can invert its answer.
mkdir -p "$T/two"
printf 'import os.path\ndef two_drives(*a): raise ValueError("path is on mount C:, start on mount D:")\nos.path.relpath = two_drives\n' > "$T/two/sitecustomize.py"
TWO() { PYTHONPATH="$(nat "$T/two")" "$@"; }
out=$(TWO NEW r2 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs" 2>&1); rc=$?
[[ $rc == 1 && $out == *"(2)"*"never triggered"* && $out != *Traceback* ]] && ok "brain and core on two drives: judged, no traceback" || bad "two drives: rc=$rc $out"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"node scripts/zz-fixture-gate.cjs"}]}]}}\n' > "$B/.claude/settings.json"
out=$(NEW r3 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "test -f scripts/zz-fixture-gate.cjs"); rc=$?
[[ $rc == 1 && $out == *"(3)"*"probe"* ]] && ok "root-now with a probe as carrier-test is refused" || bad "r3: rc=$rc $out"
out=$(CRR new --id r4 --title x --incident x --cause x --invariant x --replay "0 of 40 sessions" --way root-now --why y \
  --thinking x --class c --check "test -f fixed" --should-have "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs"); rc=$?
[[ $rc == 1 && $out == *"(4)"* ]] && ok "root-now with a zero replay count is refused" || bad "r4: rc=$rc $out"
# review of #1148: a git form probe passed as a fixture while a real shell fixture could not
out=$(NEW n5 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "git ls-files --error-unmatch scripts/zz-fixture-gate.cjs"); rc=$?
[[ $rc == 1 && $out == *"(3)"*"probe"* ]] && ok "root-now with git ls-files as its test is refused" || bad "n5: rc=$rc $out"
printf 'node scripts/zz-fixture-gate.cjs\n' > "$B/scripts/zz-fixture-test.sh"
out=$(NEW n6 root-now "test -f nope" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "bash scripts/zz-fixture-test.sh"); rc=$?
[[ $rc == 0 && $out == *"status built"* ]] && ok "root-now with a shell fixture the brain allows is built" || bad "n6: rc=$rc $out"
out=$(NEW r5 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs"); rc=$?
[[ $rc == 0 && $out == *"status built"* ]] && ok "root-now with its proof and a red check is built" || bad "r5: rc=$rc $out"

out=$(NEW n2 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-other-test.cjs"); rc=$?
[[ $rc == 1 && $out == *"(3)"*"another mechanism"* ]] && ok "root-now with another mechanism's fixture is refused" || bad "n2: rc=$rc $out"
out=$(NEW n3 root-now "test -f fixed" "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "git status"); rc=$?
[[ $rc == 1 && $out == *"(3)"*"probe"* ]] && ok "root-now with git status as its test is refused" || bad "n3: rc=$rc $out"
out=$(CRR new --id n4 --title x --incident x --cause x --invariant x --replay "1 of 1" --way root-now --why y \
  --thinking x --class c --check "test -f fixed" --should-have "$SH" --carrier scripts/zz-fixture-gate.cjs --carrier-test "node scripts/zz-fixture-test.cjs"); rc=$?
[[ $rc == 1 && $out == *"(4)"* ]] && ok "root-now replayed over the incident alone is refused" || bad "n4: rc=$rc $out"

# --- check: built -> effective, effective + red -> open (exit 1), todo green is never effective
touch "$B/fixed" "$B/symptom-gone"
out=$(CRR check --all); rc=$?
[[ $rc == 0 && $out == *"effective: r5: built -> effective"* ]] && grep -q '^status: effective 2026-12-01$' "$REG" \
  && ok "check: a built root-now case with a green check becomes effective" || bad "check effective: rc=$rc $out"
[[ $out == *"not measured: t1 (way todo, check green"* ]] && grep -A12 '^id: t1$' "$REG" | grep -q '^status: way-chosen$' \
  && ok "check: a todo whose check turned green is named, never flipped to effective" || bad "todo green: $out"
[[ $out == *"wait for an audit's count (1): t9"* ]] && ok "check: an audit: case waits for the audit" || bad "audit wait: $out"
out=$("$PY" "$CR" --root "$(nat "$B")" --today 2026-12-20 check --id r5); rc=$?
[[ $rc == 0 ]] && grep -q '^status: effective 2026-12-01 · rechecked 2026-12-20$' "$REG" && ok "check: a held effective case is rechecked" || bad "recheck: rc=$rc $out"
rm -f "$B/fixed"
out=$(CRR check --id r5); rc=$?
[[ $rc == 1 && $out == *"!! a case marked effective shows its symptom again: r5"* ]] && grep -q '^status: open — recheck failed 2026-12-01' "$REG" \
  && ok "check: an effective case whose symptom returns falls back to open, exit 1" || bad "fall back: rc=$rc $out"
before=$(cat "$REG")
out=$(CRR check); rc=$?
[[ "$(cat "$REG")" == "$before" ]] && ok "check without --all skips entries whose recheck is not due" || bad "not due changed the register: $out"

# --- set
out=$(CRR set --id t8 --field status --value "effective"); rc=$?
[[ $rc == 1 && $out == *"only to \`retired"* ]] && ok "set: a measured status cannot be written by hand" || bad "set effective: rc=$rc $out"
out=$(CRR set --id t8 --field status --value "retired - the carrier was removed on a decision"); rc=$?
[[ $rc == 0 ]] && grep -q '^status: retired 2026-12-01 — the carrier was removed on a decision$' "$REG" \
  && grep -q '^was-status: way-chosen$' "$REG" && ok "set: retired with a reason, old status kept as was-status" || bad "retire: rc=$rc $out"
out=$(CRR check --id t8); [[ $out == *"0 run"* ]] && ok "check: a retired case is not run" || bad "retired run: $out"
out=$(CRR set --id t5 --field check --value "test -f symptom-gone"); rc=$?
[[ $rc == 0 && $out == *"resolved"* ]] && grep -A20 '^id: t5$' "$REG" | grep -q '^status: resolved 2026-12-01 — symptom check green, root not proven$' \
  && ok "set: a green check on a todo case makes it resolved, not effective" || bad "set check: rc=$rc $out"
out=$(CRR set --id t5 --field should-have --value "W42 something"); rc=$?
[[ $rc == 1 ]] && ok "set: should-have goes through the same class test" || bad "set sh: rc=$rc $out"
out=$(CRR set --id nope --field related --value x); rc=$?
[[ $rc == 1 && $out == *"no case nope"* ]] && ok "set: an unknown id is refused" || bad "set unknown: rc=$rc $out"

# --- list
out=$(CRR list); rc=$?
[[ $rc == 1 && $out == *"1 older entries unjudged"* && $out == *"!! fell back after 'effective': r5"* ]] \
  && ok "list: unjudged entries counted, a fallen case named, exit 1" || bad "list: rc=$rc $out"
printf 'status: way-chosen\n' >> "$REG"
out=$(CRR list); [[ $out == *"carry a field twice"*"r5 (status)"* ]] && ok "list: a field written twice is named" || bad "list dup: $out"

# --- audit: a later audit's count
RD=docs/maintenance/case-audit-runs
mkdir -p "$B/$RD"
for r in r1 r2 r3 r4; do echo "judged t9: ..." > "$B/$RD/$r.md"; done
echo "judged t9-other only" > "$B/$RD/other.md"
echo "t9" > "$B/README.md"
AUD() { local d="$1"; shift; "$PY" "$CR" --root "$(nat "$B")" --today "$d" audit "$@"; }
before=$(cat "$REG")
out=$(AUD 2026-12-02 --id t9 --count 0 --of "1 turn" --run README.md); rc=$?
[[ $rc == 1 && $out == *"no audit run"* && "$(cat "$REG")" == "$before" ]] && ok "audit: a file outside the runs folder is refused, nothing written" || bad "audit outside: rc=$rc $out"
out=$(AUD 2026-12-02 --id t9 --count 0 --of "1 turn" --run "$RD/other.md"); rc=$?
[[ $rc == 1 && $out == *"does not name t9"* && "$(cat "$REG")" == "$before" ]] && ok "audit: a run that names only t9-other is refused for t9" || bad "audit unnamed: rc=$rc $out"
out=$(AUD 2026-12-02 --id t9 --count 0 --of "$(printf '1 turn\nid: injected')" --run "$RD/r1.md"); rc=$?
[[ $rc == 1 && "$(cat "$REG")" == "$before" ]] && ok "audit: a line break in --of is refused, nothing written" || bad "a line break in --of was written: $out"
out=$(AUD 2026-12-02 --id t9 --count 0 --of "1 turn" --run "$RD/none.md"); rc=$?
[[ $rc == 1 && $out == *"cannot be read"* ]] && ok "audit: a missing report is refused" || bad "audit missing: rc=$rc $out"
out=$(AUD 2026-12-02 --id r5 --count 0 --of "1 turn" --run "$RD/r1.md"); rc=$?
[[ $rc == 1 && $out == *"measured by a command"* ]] && ok "audit: a case with a command check takes no count" || bad "audit command: rc=$rc $out"
out=$(AUD 2026-12-02 --id t9 --count 0 --of "session z" --run "$RD/r1.md"); rc=$?
[[ $rc == 0 && $out == "t9: effective 2026-12-02 (audit: 0 of session z)" ]] && ok "audit: no hit makes the case effective" || bad "audit zero: rc=$rc $out"
out=$(AUD 2026-12-03 --id t9 --count 2 --of "session a" --run "$RD/r2.md"); rc=$?
[[ $rc == 1 && $out == *"open — audit found 2 of session z + session a since 2026-11-19 (was effective 2026-12-02"* ]] \
  && ok "audit: a hit opens an effective case, exit 1" || bad "audit hit: rc=$rc $out"
out=$(AUD 2026-12-03 --id t9 --count 1 --of "session a" --run "$RD/r2.md")
[[ $out == *"found 1 of session z + session a "* && "$(grep '^audit-log:' "$REG" | grep -o 'r2.md' | wc -l | tr -d ' ')" == 1 ]] \
  && ok "audit: the same run again replaces only its own count" || bad "audit same run: $out"
out=$(AUD 2026-12-04 --id t9 --count 0 --of "1 turn" --run "$RD/r3.md"); rc=$?
[[ $rc == 0 && $out == *"open — audit found 1 of"* ]] && ok "audit: yesterday's hit is not erased by a zero run today" || bad "audit window: rc=$rc $out"
out=$(AUD 2026-12-25 --id t9 --count 0 --of "session d" --run "$RD/r4.md"); rc=$?
[[ $rc == 0 && $out == "t9: effective 2026-12-25 (audit: 0 of session d)" && "$(grep -c '^audit-log:.*r1.md.*r2.md.*r3.md.*r4.md' "$REG")" == 1 ]] \
  && ok "audit: hits older than the window no longer count, their record stays" || bad "audit old: rc=$rc $out"

# --- dup: one case under two ids
out=$(CRR dup --id t7x --of t9); rc=$?
[[ $rc == 1 && $out == *"both ids must stand"* ]] && ok "dup: an unknown id is refused" || bad "dup unknown: rc=$rc $out"
out=$(CRR dup --id t1 --of t9); rc=$?
[[ $rc == 0 ]] && grep -A14 '^id: t1$' "$REG" | grep -q '^status: duplicate of t9 2026-12-01$' && grep -q '^related: t9$' "$REG" && grep -q '^related: t1$' "$REG" \
  && grep -A1 '^related: t9$' "$REG" | tail -1 | grep -qv '^## ' \
  && ok "dup: the twin is marked, both name each other" || bad "dup: rc=$rc $out"
out=$(CRR dup --id t9 --of t1); rc=$?
[[ $rc == 1 && $out == *"itself a duplicate"* ]] && ok "dup: no circle of duplicates" || bad "dup circle: rc=$rc $out"

# --- apply: a decision file goes through the tests of set
rm -f "$B/symptom-gone"
NEW a1 todo "test -f nope" "$SH" > /dev/null; NEW a2 todo "test -f nope" "$SH" > /dev/null
printf 'id\taction\twhy\na1\tcommand: test -f symptom-gone\tmeasures the symptom\na2\tretired: the part was removed on a decision\tremoved\na1\tcommand: rm -f x\twrites\na2\tretired: short\tw\na1\tcommand: test -f nope\t\na1\tdrop: x\ty\n' > "$T/dec.tsv"
before=$(cat "$REG")
out=$(CRR apply "$(nat "$T/dec.tsv")"); rc=$?
[[ $rc == 1 && $out == *"6 line(s) · 2 would be set, nothing written (--write) · 4 refused"* && "$(cat "$REG")" == "$before" ]] \
  && ok "apply: without --write the register stays, refusals are named" || bad "apply dry: rc=$rc $out"
out=$(CRR apply "$(nat "$T/dec.tsv")" --write)
[[ $out == *"2 set · 4 refused"* ]] && grep -A14 '^id: a1$' "$REG" | grep -q '^check: test -f symptom-gone$' \
  && grep -A14 '^id: a2$' "$REG" | grep -q '^status: retired 2026-12-01 — the part was removed on a decision$' \
  && ok "apply: --write sets what passes" || bad "apply write: $out"

# --- list: sessions a check would have held, without an entry
mkdir -p "$B/.claude-state"
printf '%s\n' '{"at":"2026-11-28T10:00:00Z","session":"aaaaaaaa-1","would_block":true}' '{"at":"2026-11-28T10:00:00Z","session":"bbbbbbbb-1","would_block":false}' \
  '{"at":"2026-11-10T10:00:00Z","session":"cccccccc-1","would_block":true}' '{"at":"2026-12-01T10:00:00Z","session":"dddddddd-1","would_block":true}' 'no json' \
  > "$B/.claude-state/root-cause-gate.jsonl"
out=$(CRR list)
[[ $out == *"1 session(s) of the last 7 days"*"aaaaaaaa"* && $out != *bbbbbbbb* && $out != *cccccccc* && $out != *dddddddd* ]] \
  && ok "list: only held sessions of the last 7 days without an entry are named" || bad "list holds: $out"
printf '%s\n' '{"at":"2026-11-28T10:00:00Z","session":"eeeeeeee-1","would_block":true,"reason":"ROOT-CAUSE-GATE: this turn names a cause - no mechanism written"}' \
  '{"at":"2026-11-28T10:00:00Z","session":"ffffffff-1","would_block":true,"reason":"ROOT-CAUSE-GATE: an operator message in this turn reads as a correction. The reply names no cause."}' \
  >> "$B/.claude-state/root-cause-gate.jsonl"
out=$(CRR list)
[[ $out == *"2 session(s) of the last 7 days"*"eeeeeeee"* && $out != *ffffffff* ]] \
  && ok "list: a named cause counts, a remark answered without a cause does not" || bad "list named cause: $out"
printf '\n## note\nid: h1\nincident: sessions aaaaaaaa, eeeeeeee\n' >> "$REG"
out=$(CRR list); [[ $out != *"session(s) of the last 7 days"* ]] && ok "list: an entry that names the session settles it" || bad "list settled: $out"

named="$(sed -n 's/^NAMED_CAUSE = "\(.*\)"$/\1/p' "$HERE/case-register.py")"
[[ -n $named ]] && grep -qF "$named" "$HERE/../helpers/root-cause-gate.cjs" \
  && ok "list: root-cause-gate.cjs still writes the words the list looks for" || bad "the words of a named cause moved: $named"

# --- one id on two entries, several cases under one heading (review of #1148)
B2="$T/twins"; REG2="$B2/docs/maintenance/carrier-register.md"
mkdir -p "$B2/.claude/rules" "$B2/docs/maintenance/case-audit-runs"
CR2() { "$PY" "$CR" --root "$(nat "$B2")" --today 2026-12-01 "$@"; }
printf '{"allowed": ["test", "node edit.cjs"]}\n' > "$B2/.claude/rules/ledgers.json"
ENTRY() { printf '## 2026-01-01 — %s\nid: %s\nway: root-now — x\ncheck: %s\nstatus: built\nrecheck: 2026-01-15\n\n' "$1" "$2" "$3"; }
{ printf '# Carrier register\n\n'; ENTRY first tw "test -f fixed"; printf '## 2026-01-02 — second\nid: tw\ncause: the other one\n\n'
  printf '## 2026-01-03 — by hand\nid: h1\ncause: one\nid: h2\ncause: two\nid: h3\ncause: three\n\n'; ENTRY other solo "audit: counted later"; } > "$REG2"
touch "$B2/fixed"; echo "judged tw h2" > "$B2/docs/maintenance/case-audit-runs/r.md"
out=$(CR2 list)
[[ $out == *"1 id(s) stand on more than one entry: tw (2 entries)"* ]] && ok "list: an id on two entries is named" || bad "list twice: $out"
[[ $out == *"3 ids under '2026-01-03 — by hand'"*"split them"* && $out != *"merge them"* && $out == *"4 older entries unjudged"* ]] \
  && ok "list: cases under one heading are counted by id, to split" || bad "list crowded: $out"
out=$(CR2 check --all); now=$(cat "$REG2")
[[ $now == *"status: effective 2026-12-01"* && $now == *"— second"$'\n'"id: tw"$'\n'"cause: the other one"* ]] \
  && ok "check: the twin of a changed entry keeps its text" || bad "check twin: $out / $now"
before=$(cat "$REG2"); printf 'tw\tretired: the part was removed on a decision\tremoved\n' > "$T/tw.tsv"
n=0
REFUSED() { out=$(CR2 "$@"); rc=$?
  [[ $rc == 1 && ( $out == *"stands on 2 entries"* || $out == *"under one heading with 2 other"* ) && "$(cat "$REG2")" == "$before" ]] && n=$((n+1)) || echo "     $*: rc=$rc $out"; }
REFUSED set --id tw --field cause --value x
REFUSED set --id h2 --field cause --value x
REFUSED dup --id solo --of tw
REFUSED dup --id h2 --of solo
REFUSED audit --id tw --count 0 --of turns --run docs/maintenance/case-audit-runs/r.md
REFUSED apply "$(nat "$T/tw.tsv")" --write
[[ $n == 6 ]] && ok "set, dup, audit and apply refuse an id that means more than one case" || bad "ambiguous id: $n of 6 refused"
# the check itself plays the second writer: it changes entry e1 and appends one after e2, the last entry
printf '%s\n' "const fs = require('fs'), f = 'docs/maintenance/carrier-register.md', t = fs.readFileSync(f, 'utf8');" \
  "if (!t.includes('id: late')) fs.writeFileSync(f, t.replace('id: e1', 'id: e1\nnote: added') + '\n## x\nid: late\n');" > "$B2/edit.cjs"
{ printf '# Carrier register\n\n'; ENTRY one e1 "node edit.cjs"; ENTRY two e2 "test -f fixed"; } > "$REG2"
printf '%s\n' "$(cat "$REG2")" > "$REG2.x"; mv "$REG2.x" "$REG2"
out=$(CR2 check --all); now=$(cat "$REG2")
[[ $now == *"note: added"* && $now == *"id: late"* && $now == *"id: e2"*"status: effective 2026-12-01"* && $out == *"not written"*": e1 - run check again"* ]] \
  && ok "check: an entry another writer changed meanwhile keeps that change and is named" || bad "check meanwhile: $out / $now"

# --- the register path is instance data; no register is exit 2
mkdir -p "$B/docs/other"; printf '# r\n' > "$B/docs/other/reg.md"
printf '{"carrier_register": "docs/other/reg.md"}\n' > "$B/.claude/rules/root-cause-patterns.json"
out=$(NEW p1 todo "test -f nope" "$SH"); rc=$?
[[ $rc == 0 ]] && grep -q '^id: p1$' "$B/docs/other/reg.md" && ! grep -q '^id: p1$' "$REG" \
  && ok "the register path comes from root-cause-patterns.json" || bad "path: rc=$rc $out"
printf '{"carrier_register": "%s"}\n' "$(nat "$B/docs/other/reg.md")" > "$B/.claude/rules/root-cause-patterns.json"
out=$(TWO CRR list 2>&1); rc=$?
[[ $rc == 0 && $out == *"1 cases with a status"*"docs/other/reg.md)"* ]] && ok "list: a register on another drive is read, its path said in full" || bad "register on another drive: rc=$rc $out"
rm -f "$B/docs/other/reg.md"
out=$(CRR list 2>&1); rc=$?
[[ $rc == 2 && $out == *"no register file"* ]] && ok "no register file: exit 2, said" || bad "no register: rc=$rc $out"

fixture_end
