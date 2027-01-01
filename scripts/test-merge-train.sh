#!/usr/bin/env bash
# Fixture for scripts/merge-train.sh: a bare origin with main and three PR branches (two clean, one that
# conflicts with the first), a stub gh that maps PR numbers to branches. Both directions.
# covers: merge-train member-verdicts train-freeze
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts/merge-train.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# after the trap: the sandbox chains its own clean-up onto it
. "$ROOT/scripts/git-sandbox.sh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
g() { git -c user.email=t@t -c user.name=t "$@" >/dev/null 2>&1; }

g init --bare -b main "$T/origin.git"
g clone "$T/origin.git" "$T/seed"
printf 'a\n' > "$T/seed/f.txt"; g -C "$T/seed" add f.txt; g -C "$T/seed" commit -m base; g -C "$T/seed" push origin HEAD:main
g -C "$T/seed" checkout -b feat/one; printf 'one\n' > "$T/seed/one.txt"; g -C "$T/seed" add one.txt; g -C "$T/seed" commit -m one; g -C "$T/seed" push origin feat/one
g -C "$T/seed" checkout main; g -C "$T/seed" checkout -b feat/two; printf 'two\n' > "$T/seed/two.txt"; g -C "$T/seed" add two.txt; g -C "$T/seed" commit -m two; g -C "$T/seed" push origin feat/two
g -C "$T/seed" checkout main; g -C "$T/seed" checkout -b feat/clash; printf 'clash\n' > "$T/seed/one.txt"; g -C "$T/seed" add one.txt; g -C "$T/seed" commit -m clash; g -C "$T/seed" push origin feat/clash
TWO_HEAD="$(git -C "$T/seed" rev-parse feat/two)"

# a working clone whose origin URL looks like github (the script reads owner/repo from it)
g clone "$T/origin.git" "$T/work"
git -C "$T/work" remote set-url origin "https://github.com/o/r.git"
git -C "$T/work" config "url.$(native "$T")/origin.git.insteadOf" "https://github.com/o/r.git"

stub="$T/gh"
cat > "$stub" <<'EOF'
#!/bin/sh
case "$3" in 1) echo feat/one ;; 2) echo feat/two ;; 3) echo feat/clash ;; *) exit 1 ;; esac
EOF
chmod +x "$stub"
# member-verdicts.cjs reads the members through content-review-gate's seam: a node stand-in for gh, never the network.
# PR 2 carries a content review by another instance that signs its head; every other PR has none.
ONE0="$(git -C "$T/seed" rev-parse feat/one)"
printf '%s\n' 'const fs = require("fs"); const n = process.argv[4]; const f = process.env.MT_REVIEWS + "/rev-" + n + ".json";' \
  'process.stdout.write(fs.existsSync(f) ? fs.readFileSync(f, "utf8") : JSON.stringify({ body: "", comments: [], reviews: [], headRefOid: "" }));' > "$T/gh-reviews.js"
mkdir -p "$T/reviews"
node -e '
const ans = "y".repeat(30);
require("fs").writeFileSync(process.argv[2], JSON.stringify({ body: "Risk: low - fixture <!-- instance-key: 1111111111 -->", headRefOid: process.argv[1], files: [], reviews: [],
  comments: [{ createdAt: "2026-12-07T09:00:00Z", body: `Content review at ${process.argv[1]}\nFit: fit ${ans}\nDesign: design ${ans}\nCost: cost ${ans}\nGaps: gaps ${ans}\nModel: claude-opus-5-5\n<!-- instance-key: 2222222222 -->` }] }));
' -- "$TWO_HEAD" "$T/reviews/rev-2.json"
CONTENT_REVIEW_GATE_GH="$(native "$T/gh-reviews.js")"; MT_REVIEWS="$(native "$T/reviews")"; export CONTENT_REVIEW_GATE_GH MT_REVIEWS

out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --name train/test 1 2 3 9 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "a train with at least one PR exits 0" || bad "rc=$rc: $out"
# REVIEWS READ AT BUILD (2026-12-07): the manifest carries each member's review as read now, for this train head
TEST_HEAD="$(git -C "$T/work" rev-parse train/test)"
printf '%s' "$out" | grep -aq -- "Reviews read at build (train head $TEST_HEAD):" && ok "the manifest names the train head its review record was read for" || bad "no review record header: $out"
printf '%s' "$out" | grep -aq -- "- review #2 $TWO_HEAD ok by 2222222222" && ok "a member reviewed at its head is recorded ok with the reviewer's key" || bad "PR 2 review not recorded: $out"
printf '%s' "$out" | grep -aq -- "- review #1 $ONE0 open" && ok "a member without a review at its head is recorded open (control)" || bad "PR 1 open line missing: $out"
printf '%s' "$out" | grep -aq -- "- review #3 " && bad "a left-out PR got a review line" || ok "a left-out PR gets no review line"
printf '%s' "$out" | grep -aq -- "- #1 feat/one" && ok "PR 1 joins" || bad "PR 1 missing: $out"
printf '%s' "$out" | grep -aq -- "- #2 feat/two $TWO_HEAD" && ok "PR 2 joins with its exact branch head" || bad "PR 2 head missing: $out"
printf '%s' "$out" | grep -aq -- "#3 (conflicts with the train so far)" && ok "a PR conflicting with the train is left out and named" || bad "clash not named: $out"
printf '%s' "$out" | grep -aq -- "#9 (not an open same-repo PR)" && ok "an unknown PR is left out and named" || bad "unknown PR not named: $out"
git -C "$T/work" merge-base --is-ancestor "$TWO_HEAD" train/test && ok "the train holds PR 2's head unchanged (reachable)" || bad "PR 2 head not in the train"
[ -z "$(git -C "$T/work" status --porcelain)" ] && ok "no merge left half-done" || bad "working tree dirty after a left-out PR"
# --probe (2026-11-18): the same build in a throw-away worktree; conflicts named, the clone left as it was.
before_head="$(git -C "$T/work" rev-parse HEAD)"; before_br="$(git -C "$T/work" branch --format='%(refname:short)' | sort | tr '\n' ' ')"
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --probe 1 2 3 2>&1)"; rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -aq -- "## Probe train" && printf '%s' "$out" | grep -aq -- "#3 (conflicts with the train so far)" \
  && ok "--probe names the conflict" || bad "probe rc=$rc: $out"
[ "$(git -C "$T/work" rev-parse HEAD)" = "$before_head" ] && [ "$(git -C "$T/work" branch --format='%(refname:short)' | sort | tr '\n' ' ')" = "$before_br" ] \
  && [ "$(git -C "$T/work" worktree list | wc -l | tr -d ' ')" = 1 ] && ok "--probe leaves the clone as it was (HEAD, branches, no worktree)" \
  || bad "probe left traces: $(git -C "$T/work" branch --format='%(refname:short)' | tr '\n' ' ') / $(git -C "$T/work" worktree list)"
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --name train/none 9 2>&1)"; rc=$?
[ $rc -eq 1 ] && ok "a train no PR could join exits 1 (negative control)" || bad "rc=$rc for an empty train"

# MERGE_TRAIN_PRECHECK: a PR the instance's check refuses stays out, named with the check's first line (2026-11-03).
pre="$T/precheck"
printf '%s\n' '#!/bin/sh' 'case "$2" in 2) echo "needs pin-review"; exit 1 ;; *) exit 0 ;; esac' > "$pre"; chmod +x "$pre"
out="$(MERGE_TRAIN_GH="$stub" MERGE_TRAIN_PRECHECK="$pre" bash "$S" --repo "$T/work" --name train/pre 1 2 2>&1)"; rc=$?
printf '%s' "$out" | grep -aq -- "#2 (precheck: needs pin-review)" && ok "a PR the precheck refuses is left out with its reason" || bad "precheck refusal not named: $out"
printf '%s' "$out" | grep -aq -- "- #1 feat/one" && ok "  ... and a PR it passes joins (control)" || bad "PR 1 missing with precheck: $out"

# --same-head (2026-11-06): one finished PR, the train branch IS its head, the manifest is printed.
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --name train/same --same-head 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && [ "$(git -C "$T/work" rev-parse train/same)" = "$TWO_HEAD" ] && ok "--same-head: the train branch is the PR's head, no merge commit" || bad "same-head rc=$rc: $out"
printf '%s' "$out" | grep -aq -- "## Merge train train/same" && printf '%s' "$out" | grep -aq -- "- #2 feat/two $TWO_HEAD" && ok "--same-head prints the manifest" || bad "same-head manifest: $out"
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --name train/same2 --same-head 1 2 2>&1)"; rc=$?
[ $rc -eq 2 ] && ok "--same-head with two PRs is refused (negative control)" || bad "same-head two PRs rc=$rc: $out"
g -C "$T/seed" checkout main; printf 'b\n' > "$T/seed/f.txt"; g -C "$T/seed" commit -am main2; g -C "$T/seed" push origin HEAD:main
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/work" --name train/same3 --same-head 2 2>&1)"; rc=$?
[ $rc -eq 1 ] && printf '%s' "$out" | grep -aq -- "not a descendant of main" && ok "--same-head on a head behind main is left out (negative control)" || bad "same-head behind rc=$rc: $out"

# A brain's live core/ checkout (2026-12-06, macOS instance: a real build switched the running alpha to the train branch).
g init -b main "$T/brain"; g -C "$T/brain" commit --allow-empty -m init
g -C "$T/brain" -c protocol.file.allow=always submodule add "$T/origin.git" core
git -C "$T/brain/core" remote set-url origin "https://github.com/o/r.git"
git -C "$T/brain/core" config "url.$(native "$T")/origin.git.insteadOf" "https://github.com/o/r.git"
before="$(git -C "$T/brain/core" rev-parse HEAD)"
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/brain/core" --name train/live 1 2>&1)"; rc=$?
[ $rc -eq 2 ] && printf '%s' "$out" | grep -aq "live core/ checkout" && [ "$(git -C "$T/brain/core" rev-parse HEAD)" = "$before" ] \
  && ok "a brain's live core/ checkout is refused and left as it was" || bad "live checkout rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$stub" bash "$S" --repo "$T/brain/core" --probe 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "--probe from the live checkout still runs (its own throw-away worktree, control)" || bad "probe from live rc=$rc: $out"

# FREEZE (2026-12-07): once the train PR is open, a rebuild that changes members or heads needs a blocking review at the
# head or a named exception class. The stub answers `pr list --head train/frozen` with PR 77 once $T/open77 exists.
g -C "$T/work" checkout --quiet --detach
fstub="$T/gh-freeze"
cat > "$fstub" <<EOF
#!/bin/sh
if [ "\$2" = list ]; then
  for a in "\$@"; do [ "\$a" = train/frozen ] && [ -f "$T/open77" ] && { echo 77; exit 0; }; done
  exit 0
fi
[ "\$2" = view ] && [ "\$3" = 77 ] && { cat "$T/pr77.json"; exit 0; }
exec "$stub" "\$@"
EOF
chmod +x "$fstub"
ONE_HEAD="$(git -C "$T/seed" rev-parse feat/one)"
# pr77 <member lines> [<verdict>] [<extra body line>]: the train PR as gh returns it; a review signing $FHEAD when a verdict is given
pr77() {
  node -e '
const [members, verdict, extra, head, file] = process.argv.slice(1);
const ans = "x".repeat(30);
const c = verdict ? [{ createdAt: "2026-12-07T10:00:00Z", body: `Fit: fit ${ans}\nDesign: design ${ans}\nCost: cost ${ans}\nGaps: gaps ${ans}\nModel: claude-opus\nVerdict: ${verdict} at ${head}\n<!-- instance-key: abcdef1234 -->` }] : [];
require("fs").writeFileSync(file, JSON.stringify({ body: "## Merge train train/frozen\n\nContains:\n" + members + (extra ? "\n\nRounds after the review request:\n" + extra : ""), headRefOid: head, comments: c, reviews: [] }));
' -- "$1" "${2:-}" "${3:-}" "$FHEAD" "$T/pr77.json"
}
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "freeze: no open train PR - the train builds as before (control)" || bad "first build rc=$rc: $out"
FHEAD="$(git -C "$T/work" rev-parse train/frozen)"; : > "$T/open77"
pr77 "- #1 feat/one $ONE_HEAD"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2 2>&1)"; rc=$?
[ $rc -eq 3 ] && printf '%s' "$out" | grep -aq "new #2" && ok "freeze: a member added after the review request is refused (exit 3, named)" || bad "added member rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && ! printf '%s' "$out" | grep -aq "Rounds after" && ok "freeze: the same members at the same heads rebuild freely (control)" || bad "unchanged rebuild rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen --class bogus --why x 1 2 2>&1)"; rc=$?
[ $rc -eq 3 ] && printf '%s' "$out" | grep -aq "not an exception class" && ok "freeze: an unknown class is refused" || bad "bogus class rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen --class operator-word 1 2 2>&1)"; rc=$?
[ $rc -eq 3 ] && printf '%s' "$out" | grep -aq "needs --why" && ok "freeze: a class without --why is refused" || bad "class without why rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen --class operator-word --why 'ordered in 2026-12-07' 1 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -aq -- "- Rebuilt after the review request at ${FHEAD:0:7} (class: operator-word): new #2 - ordered in" \
  && ok "freeze: a named class lets the rebuild through and records it in the manifest" || bad "class rebuild rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen --class unclassified --why 'no class fits' 1 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -aq "class: unclassified - a finding" && ok "freeze: unclassified is allowed and named a finding (never refused for budget)" || bad "unclassified rc=$rc: $out"
g -C "$T/seed" checkout feat/one; printf 'one fixed\n' > "$T/seed/one.txt"; g -C "$T/seed" commit -am fix; g -C "$T/seed" push origin feat/one
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2>&1)"; rc=$?
[ $rc -eq 3 ] && printf '%s' "$out" | grep -aq "moved #1" && ok "freeze: a member's moved head without a blocking review is refused (a non-blocking fix waits)" || bad "moved head rc=$rc: $out"
pr77 "- #1 feat/one $ONE_HEAD" "OK"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2>&1)"; rc=$?
[ $rc -eq 3 ] && ok "freeze: a positive review at the head does not open it (control)" || bad "positive review rc=$rc: $out"
pr77 "- #1 feat/one $ONE_HEAD" "not OK" "- Rebuilt after the review request at 1111111 (class: ci-red): moved #1 - rerun"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -aq "class: behaviour-after-review): moved #1" && printf '%s' "$out" | grep -aq "(class: ci-red): moved #1 - rerun" \
  && ok "freeze: a blocking review at the head lets the fix move without a flag; earlier rounds are carried over" || bad "blocking rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/frozen 1 2 2>&1)"; rc=$?
[ $rc -eq 3 ] && ok "freeze: a blocking review does not let a NEW member in (negative control)" || bad "blocking + new rc=$rc: $out"
rm -f "$T/open77"

# FREEZE AT THE CUT (2026-12-08): the first real build of a name freezes it - before any train PR is open, a rebuild
# that adds a member is refused; the same members rebuild freely; a named class passes and moves the frozen state on.
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/cut 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "cut: the first build of a name passes and freezes it" || bad "cut first build rc=$rc: $out"
fz="$(cd "$T/work" && cd "$(git rev-parse --git-common-dir)" && pwd)/train-freeze/train%2Fcut.json"
[ -f "$fz" ] && ok "cut: the frozen manifest is written to the clone's git dir" || bad "no freeze file at $fz"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/cut 1 2 2>&1)"; rc=$?
[ $rc -eq 3 ] && printf '%s' "$out" | grep -aq "new #2" && ok "cut: a member added after the cut is refused before any PR is open" || bad "cut added member rc=$rc: $out"
# the refusal names the undo of an accidental cut: the frozen file's path (Windows review of #878, gap 2)
printf '%s' "$out" | grep -aqF "train-freeze/train%2Fcut.json" && printf '%s' "$out" | grep -aq "accidental cut" \
  && ok "cut: the refusal names the frozen file and how to undo an accidental cut" || bad "cut refusal names no undo: $out"
# the name mapping is collision-free: train/a_b and train_a/b freeze into two files (gap 1)
MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/a_b 1 >/dev/null 2>&1
MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train_a/b 1 2 >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ok "cut: train_a/b is not judged against the freeze of train/a_b" || bad "name collision: train_a/b rc=$rc"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/cut 1 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "cut: the same members rebuild freely (control)" || bad "cut unchanged rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/cut --class operator-word --why 'ordered in 2026-12-08' 1 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -aq "(class: operator-word): new #2" && ok "cut: a named class lets the member in and records it" || bad "cut class rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --name train/cut 1 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "cut: after the allowed rebuild, its members are the frozen state" || bad "cut after class rc=$rc: $out"
out="$(MERGE_TRAIN_GH="$fstub" bash "$S" --repo "$T/work" --probe 1 2 2>&1)"; rc=$?
[ $rc -eq 0 ] && ok "cut: a probe build freezes nothing and is never refused (control)" || bad "probe rc=$rc: $out"

[ $fail -eq 0 ] && echo "merge-train: all cases pass" || { echo "merge-train: FAILURE"; exit 1; }
