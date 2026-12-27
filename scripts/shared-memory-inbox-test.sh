#!/usr/bin/env bash
# Fixture for the RANGE inbox of shared-memory-inbox.py: upkeep is not an arrival.
# covers: scripts/shared-memory-inbox.py
#
# Why (measured 2026-10-10 on a shared-memory repo with several parties): a tidy-up moved
# 23 old entries into topic areas, lint commits added frontmatter fields to old entries,
# and the watcher reported the touched OLD entries (dated September) as new arrivals from
# other parties — four times in one day. Both directions are checked:
#   silent:  a moved entry, a frontmatter-only edit, a pointer rewrite to a moved file —
#            also with `diff.renames=false` in the git config (the reader must not depend
#            on a user's default);
#   reports: a new file, and a body edit to an existing request.
# NEGATIVE CONTROL: pass the path of an unpatched inbox as $1 — the silent checks must FAIL
# there. Built in: the planted upkeep IS visible to the old reading (`--diff-filter=AM`
# without rename detection), so a silent pass cannot come from a range that missed them.
#
# Sandbox only (bash, git, mktemp, python). Exit 0 = all pass.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
INBOX="${1:-$HERE/shared-memory-inbox.py}"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

W="$TMP/work"
git -c init.defaultBranch=main init -q "$W"
git -C "$W" config core.autocrlf false
git -C "$W" config user.email me@local
git -C "$W" config user.name Me
mkdir -p "$W/ops" "$W/core"

entry() { # file von description body [extra frontmatter line]
  local extra=""
  [[ -n "${5:-}" ]] && extra="  $5
"
  printf -- '---\nname: %s\ndescription: "%s"\nmetadata:\n  type: project\n  von: %s\n  audience: alle\n  topic: %s\n  date: 2026-09-01\n%s---\n\n%s\n' \
    "$(basename "$1" .md)" "$3" "$2" "$(dirname "$1")" "$extra" "$4" > "$W/$1"
}
entry ops/moved-entry.md sam-laptop "MOVED-ONE an old entry" "Long text of an old entry that will move."
entry ops/old-note.md kim-win "FMONLY-ONE an old note" "A note body that stays as it is."
entry core/pointer-holder.md kim-win "POINTER-ONE names a moved file" "Context: \`ops/moved-entry.md\` holds the details."
entry ops/request-old.md sam-laptop "BODYEDIT-ONE an older request" "Please check X."
entry ops/desc-change.md kim-win "DESCOLD the first summary" "Body stays."
printf 'Old entry without frontmatter.\n' > "$W/ops/no-frontmatter.md"
git -C "$W" add -A
git -C "$W" commit -qm seed
A=$(git -C "$W" rev-parse HEAD)

# The range under test: four kinds of upkeep plus two real arrivals.
mkdir -p "$W/proj"
git -C "$W" mv ops/moved-entry.md proj/moved-entry.md
sed 's/^  topic: ops$/  topic: proj/' "$W/proj/moved-entry.md" > "$TMP/m" && cat "$TMP/m" > "$W/proj/moved-entry.md"
entry ops/old-note.md kim-win "FMONLY-ONE an old note" "A note body that stays as it is." "status: info"
entry core/pointer-holder.md kim-win "POINTER-ONE names a moved file" "Context: \`proj/moved-entry.md\` holds the details."
entry ops/request-old.md sam-laptop "BODYEDIT-ONE an older request" "Please check X.

Addendum: one more thing to check."
entry ops/new-entry.md kim-win "NEW-ONE arrived in this range" "Fresh content."
# The description is the entry's main information: a CHANGED one is content. A FIRST one,
# given to a file that had no frontmatter (what a lint pass does), is upkeep.
entry ops/desc-change.md kim-win "DESCNEW-ONE the revised summary" "Body stays."
entry ops/no-frontmatter.md kim-win "FIRSTFM-ONE frontmatter added by a lint pass" "Old entry without frontmatter."
# A generated view (`<topic>/OPEN.md`, written by shared-memory-index.py) has no `von:` and is
# not a message. Measured 2026-10-14: eight "[topic] ?: OPEN" lines after one index run.
printf '# ops — open (GENERATED, do not hand-edit)\n\n- [ ] OPENVIEW-ONE an open entry listed by the index\n' > "$W/ops/OPEN.md"
git -C "$W" add -A
git -C "$W" commit -qm range
B=$(git -C "$W" rev-parse HEAD)

# Built-in control: the planted upkeep is visible to the OLD reading.
OLD=$(git -C "$W" -c diff.renames=false diff --name-status --diff-filter=AM "$A" "$B")
for f in proj/moved-entry.md ops/old-note.md core/pointer-holder.md ops/no-frontmatter.md ops/OPEN.md; do
  grep -q "$f" <<<"$OLD" && pass "control: $f is in the old A/M reading" \
    || fail "control: $f not planted — a silent pass below would prove nothing"
done

check_run() { # label output
  local out="$2"
  grep -q 'NEW-ONE' <<<"$out" && pass "$1: a new file is reported" || fail "$1: new file missing: $out"
  grep -q 'BODYEDIT-ONE' <<<"$out" && pass "$1: a body edit to a request is reported" \
    || fail "$1: body edit missing: $out"
  grep -q 'MOVED-ONE' <<<"$out" && fail "$1: a moved entry reported as new" || pass "$1: moved entry silent"
  grep -q 'FMONLY-ONE' <<<"$out" && fail "$1: frontmatter-only edit reported" || pass "$1: frontmatter-only edit silent"
  grep -q 'POINTER-ONE' <<<"$out" && fail "$1: pointer rewrite reported" || pass "$1: pointer rewrite silent"
  grep -q 'DESCNEW-ONE' <<<"$out" && pass "$1: a changed description is reported" \
    || fail "$1: changed description missing: $out"
  grep -q 'FIRSTFM-ONE' <<<"$out" && fail "$1: first frontmatter on an old file reported" \
    || pass "$1: first frontmatter on an old file silent"
  grep -q 'OPENVIEW-ONE\|OPEN\.md' <<<"$out" && fail "$1: a generated OPEN.md view reported as an arrival" \
    || pass "$1: generated OPEN.md view silent"
}

check_run "default config" "$("$PY" "$INBOX" --repo "$W" --from "$A" --to "$B" --self '' --max 20 2>&1)"
check_run "diff.renames=false" "$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.renames GIT_CONFIG_VALUE_0=false \
  "$PY" "$INBOX" --repo "$W" --from "$A" --to "$B" --self '' --max 20 2>&1)"

# --senders feeds the watcher's FOUND line: sam-laptop sent the body edit, kim-win the new
# file. The moved entry (sam-laptop) and the maintained ones (kim-win) add nobody — checked by
# a range that holds ONLY upkeep.
git -C "$W" mv ops/old-note.md proj/old-note.md
entry ops/request-old.md sam-laptop "BODYEDIT-ONE an older request" "Please check X.

Addendum: one more thing to check." "status: answered"
git -C "$W" add -A
git -C "$W" commit -qm upkeep-only
C=$(git -C "$W" rev-parse HEAD)
S=$("$PY" "$INBOX" --repo "$W" --from "$B" --to "$C" --senders 2>&1)
[[ -z "$S" ]] && pass "an upkeep-only range names no sender" || fail "upkeep-only range named: $S"
U=$("$PY" "$INBOX" --repo "$W" --from "$B" --to "$C" --self '' 2>&1)
[[ -z "$U" ]] && pass "an upkeep-only range prints nothing" || fail "upkeep-only range printed: $U"

# A LOG heading that names the SESSION after the sender (`<von> (<session>) — AN <x>: <title>`)
# is a message like any other. Measured 2026-10-11: it matched no heading shape and was dropped
# silently, even unfiltered. NEGATIVE CONTROL: the unpatched reader must FAIL these two.
printf '\n## 2026-10-11 · sam-laptop (docs-session) — AN kim-win: QUALIFIED-ONE reply from a second session\nBody.\n' >> "$W/ops/LOG.md"
git -C "$W" add -A
git -C "$W" commit -qm qualified-heading
D=$(git -C "$W" rev-parse HEAD)
Q=$("$PY" "$INBOX" --repo "$W" --from "$C" --to "$D" --self '' 2>&1)
grep -q 'QUALIFIED-ONE' <<<"$Q" && pass "a heading with a session after the sender is reported" \
  || fail "qualified heading dropped: $Q"
Q=$("$PY" "$INBOX" --repo "$W" --from "$C" --to "$D" --self kim-win 2>&1)
grep -q 'QUALIFIED-ONE' <<<"$Q" && pass "the same heading reaches its addressee (--self kim-win)" \
  || fail "qualified heading missed its addressee: $Q"

# A heading of a shape nobody has seen yet is printed as UNPARSED, never dropped — filtered or not.
printf '\n## 2026-10-11 sam-laptop: [a shape no pattern knows] NEWSHAPE-ONE\nBody.\n' >> "$W/ops/LOG.md"
git -C "$W" add -A
git -C "$W" commit -qm unknown-shape
E=$(git -C "$W" rev-parse HEAD)
for who in '' kim-win; do
  Q=$("$PY" "$INBOX" --repo "$W" --from "$D" --to "$E" --self "$who" 2>&1)
  grep -q 'UNPARSED LOG HEADING' <<<"$Q" && pass "an unknown heading shape is reported as unparsed (--self '$who')" \
    || fail "unknown heading shape dropped (--self '$who'): $Q"
done

# A message is shown WHOLE: the full heading and the entry line below it, never cut (operator
# decision 2026-10-18). Measured that day: a 230-character heading arrived cut at its dash —
# "... lock not set here" — and the reason behind the dash ("old branches deleted, the lock would
# block the PR path") was gone; the receiver acted on the stump. NEGATIVE CONTROL: the reader
# before this fix, passed as $1, must FAIL both checks.
LONG_HEAD='WHOLE-ONE building the gate fix for the question tool and the stop check that reads it; the push lock in core is not set here on purpose'
printf '\n## 2026-10-18 · sam-laptop — AN kim-win (status: info): %s — TAILCLAUSE old branches deleted on the owner'"'"'s word, a lock would block the worktree path for core PRs\nBODYLINE measured: 59 old branches and 20 worktrees removed, only HEAD left.\n' "$LONG_HEAD" >> "$W/ops/LOG.md"
git -C "$W" add -A
git -C "$W" commit -qm long-heading
E2=$(git -C "$W" rev-parse HEAD)
Q=$("$PY" "$INBOX" --repo "$W" --from "$E" --to "$E2" --self kim-win 2>&1)
grep -q 'TAILCLAUSE' <<<"$Q" && pass "a long heading arrives whole, the clause after the dash included" \
  || fail "long heading cut before its reason: $Q"
grep -q 'BODYLINE' <<<"$Q" && pass "the entry line below the heading is shown with it" \
  || fail "entry body missing: $Q"
E=$E2

# The section splitter must not absorb it either: an unknown dated heading ENDS the section above
# it. Absorbed, its text read as a second message of the sender of the entry before it.
# The reader path goes in the ENVIRONMENT, never as argv of `python -` (OS-6: a file argument with a
# shebang is executed instead of the stdin program on a Windows python3).
SEC=$(INBOX_PATH="$INBOX" "$PY" - <<'PYEOF'
import importlib.util, os
spec = importlib.util.spec_from_file_location("inbox", os.environ["INBOX_PATH"])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
text = ("## 2026-10-11 · sam-laptop — AN kim-win: first\nA.\n\n"
        "## 2026-10-11 kim-win: [unknown shape]\nB.\n")
print(",".join(s for s, _ in m.log_section_senders(text)))
PYEOF
)
[[ "$SEC" == "sam-laptop,?" ]] && pass "an unknown heading ends the section above it (senders: $SEC)" \
  || fail "unknown heading absorbed into the previous section (senders: $SEC)"

# A request the same range already answers is not shown open. Measured 2026-10-26: a start
# listed four counter-check requests "(status: open)" that were answered the evening before —
# the range line printed the state the sender WROTE, the open list (`--open`) said 1. Both
# directions: the answered request reads settled, the unanswered one stays open. NEGATIVE
# CONTROL: the reader before this fix, passed as $1, must FAIL the first check.
req() { # file title
  printf -- '---\nname: %s\ndescription: "%s"\nmetadata:\n  type: project\n  von: sam-laptop\n  audience: kim-win\n  topic: ops\n  date: 2026-10-26\n  status: open\n  next: kim-win\n---\n\nPlease check.\n' \
    "$(basename "$1" .md)" "$2" > "$W/$1"
  printf '\n## 2026-10-26 · sam-laptop — AN kim-win (status: open): %s\n%s\n' "$2" "$1" >> "$W/ops/LOG.md"
}
req ops/request-settled-one-2026-10-26.md "SETTLED-ONE please counter-check"
req ops/request-still-open-2026-10-26.md "STILLOPEN-ONE please counter-check"
printf -- '---\nname: reply-settled-one-2026-10-26\ndescription: "checked, merged"\nmetadata:\n  type: project\n  von: kim-win\n  audience: sam-laptop\n  topic: ops\n  date: 2026-10-26\n  status: answered\n  answers: ops/request-settled-one-2026-10-26.md\n---\n\nGreen.\n' \
  > "$W/ops/reply-settled-one-2026-10-26.md"
git -C "$W" add -A
git -C "$W" commit -qm answered-in-range
F=$(git -C "$W" rev-parse HEAD)
Q=$("$PY" "$INBOX" --repo "$W" --from "$E" --to "$F" --self kim-win 2>&1)
SETTLED=$(grep -a 'SETTLED-ONE' <<<"$Q")
STILL=$(grep -a 'STILLOPEN-ONE' <<<"$Q")
[[ "$SETTLED" == *"status: open"* ]] && fail "a request answered in the same range is shown open: $Q" \
  || { [[ "$SETTLED" == *"settled since"* ]] \
         && pass "a request answered in the same range reads settled" || fail "answered request missing: $Q"; }
[[ "$STILL" == *"status: open"* ]] && pass "an unanswered request stays open" \
  || fail "unanswered request not shown open: $Q"

# --- a request to a GROUP reaches its members (measured 2026-12-27 on a Windows instance): the colon of `group:` was
# read as the end of the addressees, so "AN group:reviewers (status: open): ..." was addressed to "group" and no
# member's range line showed it. Three review requests in one evening passed a running watch in silence.
printf '%s\n' '{"people":{"kim":{"devices":{"kim-win":{"os":"windows"}}},"sam":{"devices":{"sam-laptop":{"os":"macos"}}},"lee":{"devices":{"lee-pc":{"os":"linux"}}}},"groups":{"reviewers":["person:kim"]}}' > "$W/parties.json"
printf '\n## 2026-10-27 · sam-laptop — AN group:reviewers (status: open): GROUP-ONE please review\n' >> "$W/ops/LOG.md"
git -C "$W" add -A
git -C "$W" commit -qm to-a-group
G=$(git -C "$W" rev-parse HEAD)
Q=$("$PY" "$INBOX" --repo "$W" --from "$F" --to "$G" --self kim-win 2>&1)
[[ "$Q" == *"GROUP-ONE"* ]] && pass "a request to a group reaches its member" || fail "group request missing: $Q"
Q=$("$PY" "$INBOX" --repo "$W" --from "$F" --to "$G" --self lee-pc 2>&1)
[[ "$Q" != *"GROUP-ONE"* ]] && pass "  ... and nobody outside it" || fail "group request shown to a non-member: $Q"

exit $FAIL
