# fixture-lib.sh — sourced by a shell fixture suite: one way to find the subject, read a decision and report a count.
# Usage, near the top of a suite (after ROOT is set):   . "$(dirname "$0")/fixture-lib.sh"
#   need_subject VAR helpers/x-gate.cjs        -> VAR = the resolved path, or the suite ends (see 1.)
#   assert_block "case" "$out" "$rc"           -> OK when the output carries a BLOCK decision, else FAIL
#   assert_allow "case" "$out" "$rc"           -> OK when it carries none and the gate exited 0
#   assert_silent "case" "$out" "$rc"          -> assert_allow, and no output at all
#   ok "case" / bad "case: why"                -> a case the suite decides itself
#   fixture_end                                -> prints `RESULT <pass>/<total>`, exits 0 only when every case passed
#   fixture_copy_py DEST_CORE script.py ...    -> copies core scripts with their local imports and JSON files into a
#                                                 test core (fixture_copy.py); a missing import ends the suite
#
# WHY (weak-checks run 2026-11-29; the operator: "make sure checks are built robustly from now on"), measured by
# mutation on the core: nine suites ended green with their gate DELETED (`resolve … || { echo "not in this layout";
# exit 0; }`), eight suites read a block from the gate's NAME in the output while the gate had stopped deciding
# (`decision: 'block'` removed, `deny` turned into `allow`), and CI read only the exit code, so a suite that ended
# before its cases was green. The helpers close those three ways once, for every suite that uses them.
#
# 1. A missing subject in the core repo is a defect (a rename, a move), never "another layout": need_subject FAILS
#    there. Only outside the core repo (a suite copied into an instance) it skips, naming the reason.
# 2. A block is the DECISION: exit code 2, `"decision": "block"`, or `"permissionDecision": "deny"|"ask"` as a JSON
#    field (an escaped quote inside a reason string does not count). A gate's name in the text is no decision.
# 3. Every case counts into a file, so a case inside a subshell or a pipe still counts; fixture_end refuses a suite
#    with zero cases and prints the line CI compares with main (scripts/fixture-counts.json).

# A temp folder in drive form (C:/...) splits a PATH entry at its colon: the stand-in in front of PATH was skipped and the
# real `gh` answered (Windows review of #1288). Source this file BEFORE the suite's mktemp.
case "${TMPDIR:-}" in [A-Za-z]:*) command -v cygpath >/dev/null 2>&1 && TMPDIR="$(cygpath -u "$TMPDIR")" && export TMPDIR;; esac

FIXTURE_ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[1]:-$0}")/.." && pwd)}"
FIXTURE_COUNT_FILE="$(mktemp "${TMPDIR:-/tmp}/fixture-count-XXXXXX")"
fail=0

ok()  { echo "  OK  $1"; printf 'P\n' >> "$FIXTURE_COUNT_FILE"; }
bad() { echo "  FAIL $1"; printf 'F\n' >> "$FIXTURE_COUNT_FILE"; fail=1; }

# The core repo carries its contract at the root; an instance brain carries it under core/.
fixture_core_layout() { [ -f "$FIXTURE_ROOT/core-contract.json" ] && [ -f "$FIXTURE_ROOT/CONVENTIONS.md" ]; }

# fixture_find relpath : prints the resolved path (core/<p> first, then <p>, then <p> without a leading core/).
fixture_find() {
  local cand
  for cand in "core/$1" "$1" "${1#core/}"; do
    if [ -f "$FIXTURE_ROOT/$cand" ]; then printf '%s' "$FIXTURE_ROOT/$cand"; return 0; fi
  done
  return 1
}

# fixture_missing case relpath : one case whose subject is absent - FAIL in the core repo, a named skip elsewhere.
fixture_missing() {
  if fixture_core_layout; then
    bad "$1: $2 is missing - in the core repo that is a defect (renamed or moved?), not another layout"
  else
    echo "  --  SKIP $1: $2 is not in this layout (an instance copy of the suite)"
  fi
}

# need_subject VAR relpath : resolves relpath into VAR, or ends the suite (FAIL in the core repo, skip elsewhere).
need_subject() {
  local var="$1" rel="$2" found
  if found=$(fixture_find "$rel"); then printf -v "$var" '%s' "$found"; return 0; fi
  if fixture_core_layout; then
    bad "subject $rel is missing - in the core repo that is a defect (renamed or moved?), not another layout"
    fixture_end
  fi
  echo "  --  SKIP $rel is not in this layout (no core-contract.json at $FIXTURE_ROOT: an instance copy of the suite)"
  echo "RESULT 0/0 skipped: $rel not in this layout"
  rm -f "$FIXTURE_COUNT_FILE"
  exit 0
}

# fixture_decision OUT RC : prints block | allow | error, read from the decision, never from a name.
fixture_decision() {
  local out="$1" rc="$2"
  if [ "$rc" = 2 ]; then echo block; return; fi
  if printf '%s' "$out" | grep -aEq '(^|[^\\])"decision"[[:space:]]*:[[:space:]]*"block"' \
     || printf '%s' "$out" | grep -aEq '(^|[^\\])"permissionDecision"[[:space:]]*:[[:space:]]*"(deny|ask)"'; then
    echo block; return
  fi
  if [ "$rc" != 0 ]; then echo error; return; fi
  echo allow
}

assert_block() {
  local d; d=$(fixture_decision "$2" "$3")
  if [ "$d" = block ]; then ok "$1 blocks"; else bad "$1 did not block (decision: $d, rc=$3): '${2:0:300}'"; fi
}
assert_allow() {
  local d; d=$(fixture_decision "$2" "$3")
  if [ "$d" = allow ]; then ok "$1 allows"; else bad "$1 should allow (decision: $d, rc=$3): '${2:0:300}'"; fi
}
assert_silent() {
  local d; d=$(fixture_decision "$2" "$3")
  if [ "$d" = allow ] && [ -z "$2" ]; then ok "$1 allows silently"; else bad "$1 should allow silently (decision: $d, rc=$3): '${2:0:300}'"; fi
}

# fixture_adopt OUT RC LASTLINE : a suite that wraps another fixture (a .cjs, a .py) counts that fixture's OK/FAIL lines
# as its own cases and passes only when the wrapped fixture exited 0 AND printed its closing line (measured 2026-11-29:
# a subject that exits while it is loaded ended the wrapped fixture with 0 and no line at all - green).
fixture_adopt() {
  local out="$1" rc="$2" last="$3" n
  printf '%s\n' "$out"
  n=$(printf '%s\n' "$out" | grep -acE '^[[:space:]]*OK[[:space:]]'); for ((; n > 0; n--)); do printf 'P\n' >> "$FIXTURE_COUNT_FILE"; done
  n=$(printf '%s\n' "$out" | grep -acE '^[[:space:]]*FAIL[[:space:]]'); for ((; n > 0; n--)); do printf 'F\n' >> "$FIXTURE_COUNT_FILE"; fail=1; done
  if [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -aqF -- "$last"; then ok "the wrapped fixture ran to its closing line"
  else bad "the wrapped fixture ended with rc=$rc without its closing line '$last'"; fi
}

fixture_end() {
  local pass total
  pass=$(grep -c '^P$' "$FIXTURE_COUNT_FILE" 2>/dev/null); pass=${pass:-0}
  total=$(grep -c '' "$FIXTURE_COUNT_FILE" 2>/dev/null); total=${total:-0}
  rm -f "$FIXTURE_COUNT_FILE"
  echo "RESULT $pass/$total"
  [ "$total" -gt 0 ] || { echo "FAILURE: no case ran"; exit 1; }
  [ "$pass" -eq "$total" ] || { echo "FAILURE"; exit 1; }
  exit 0
}

# fixture_copy_py DEST_CORE script.py ... : the one copy list (scripts/fixture_copy.py). A suite names only the scripts it
# runs; their imports from scripts/ and the JSON files they name follow by themselves (measured 2026-12-12: two PRs
# in one day added an import and six hand-kept `cp` lists went or would have gone red). A missing import ends the suite.
fixture_copy_py() {
  "${PY:-python3}" -I "$(dirname "${BASH_SOURCE[0]}")/fixture_copy.py" "$@" \
    || { echo "  FAIL fixture_copy_py $*: the test core could not be built"; exit 1; }
}
