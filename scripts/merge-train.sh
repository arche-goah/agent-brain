#!/usr/bin/env bash
# merge-train.sh <pr>... — one CI run for a stack of ready PRs instead of one run per PR.
# long-run: detached
#
# WHY (measured 2026-10-31 on the macOS instance): 21 core PRs needed a new CI run after a CI-image fix;
# GitHub ran at most a handful of jobs at a time (each run ~13 jobs, macOS and Windows among them), so
# the runs queued for over half an hour before the first one started, and a single run took ~45 min.
# The operator (translated): "do the train branch, everything else is madness - new PRs keep coming".
#
# WHAT: a branch `train/<date>-<n>` from main; every PR's BRANCH head (refs/heads/<branch>, never
# refs/pull/N/head, which lags - #128, same day) is merged in UNCHANGED with a merge commit, in the order
# given. A PR that conflicts with the train so far is left out and named. The script prints the train's
# manifest (PR -> head sha) as the PR body. Pushing the branch and opening the train PR is the caller's
# step (the push gate wants a green core-push-lint stamp for the train head first).
#
# MERGE: the train PR merges into main with a MERGE commit (not squash) - every contained PR's head is
# then reachable from main and GitHub marks that PR merged. The checks the ruleset demands run once, on
# the train PR; the OS checks by hand (macOS, Windows) are asked once, for the train head, which holds
# every contained head byte for byte plus their combination.
#
# FIXES AND THE REVIEW (2026-11-29, design agreed with the Windows instance in shared memory): once a train is built, a
# finding is fixed on the MEMBER's branch, the train is rebuilt with this script, and ONE content review is asked for at
# the new train head, naming its sha - never a re-review per member. content-review-gate CHECK 4 counts a member that
# moved after its own review only through that review (docs/content-review.md, "Merge trains").
#
# SAME HEAD (--same-head, exactly one PR; measured 2026-11-06 on the macOS instance): a single finished PR (a release
# PR) needed the OS CI that runs only on train/* branches. The head was pushed to a train branch by hand and the PR text
# written by hand - without the "## Merge train" manifest, release-preflight check 8 read it as a single PR. With
# --same-head the train branch IS the PR's head (no merge commit, so the contained head and the train head are one sha)
# and the same manifest is printed. Refused when the head is not a descendant of origin/main (rebase it first).
#
# PROBE (--probe; operator 2026-11-18, question tool: "Ja, alle drei (Recommended)" on a daily probe train): the same
# build in a throw-away worktree of DIR, removed afterwards with its branch - nothing pushed, DIR untouched. Its "Left out"
# lines name the conflicts days before a train is fixed (train 2.1.6 was rebuilt six times on the day, 2026-11-17).
#
# FREEZE (2026-12-07; operator decision 2026-12-05, translated: once the operator's OK for a scope stands, it is not
# questioned for days): from the cut on - the first real build of NAME writes the frozen manifest, see FREEZE AT THE CUT
# below (2026-12-08; an accidental cut is undone by deleting the frozen file the refusal names) - and once the train PR
# for NAME is open, its head is frozen. A rebuild that
# adds or drops a member or moves a member's head is refused (exit 3, the local branch put back) unless the latest review
# at the head is not OK (a blocking fix, recorded as class behaviour-after-review) or the caller names an exception class
# with --class/--why (helpers/release-exceptions.json). helpers/train-freeze.cjs judges; each such rebuild is a line in
# the manifest, earlier ones carried over, so the PR body counts the rounds. Measured 2026-12-03: 16 of 24 requests of
# release 2.1.8 were re-reviews after fixes or members added after the round started.
#
# REVIEWS READ AT BUILD (2026-12-07): after a real build, helpers/member-verdicts.cjs reads each member's content
# reviews once and writes them under "Reviews read at build" with the train head they were read for. content-review-gate
# falls back to that record for a member it cannot read at the merge (12-03: thirteen members "unreadable" held a merge
# that a marker then passed) - a malfunction report on stderr, no longer a hold.
#
# Usage: merge-train.sh [--repo DIR] [--name NAME] [--same-head] [--probe] [--class C --why TEXT] <pr> [<pr>...]
#        (DIR: a clone of the repo; default cwd)
# Exit 0 = train built (at least one PR in), 1 = no PR could join, 2 = could not run, 3 = refused by the freeze.
set -u
DIR="."; NAME=""; SAME=0; PROBE=0; CLASS=""; WHY=""
HELPERS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../helpers" && pwd)"
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) DIR="$2"; shift 2 ;;
    --class) CLASS="$2"; shift 2 ;;
    --why) WHY="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --same-head) SAME=1; shift ;;
    --probe) PROBE=1; shift ;;
    --) shift; break ;;
    -*) echo "merge-train: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { echo "usage: merge-train.sh [--repo DIR] [--name NAME] [--same-head] <pr>..." >&2; exit 2; }
[ "$SAME" -eq 0 ] || [ $# -eq 1 ] || { echo "merge-train: --same-head takes exactly one PR" >&2; exit 2; }
GH="${MERGE_TRAIN_GH:-gh}"
slug="$(git -C "$DIR" remote get-url origin 2>/dev/null | sed -E 's#(\.git)?$##; s#^.*github\.com[:/]##')"
[ -n "$slug" ] || { echo "merge-train: $DIR has no github origin" >&2; exit 2; }
git -C "$DIR" fetch --quiet origin main || exit 2
NAME="${NAME:-train/$(date +%Y-%m-%d)-$(date +%H%M)}"
if [ "$PROBE" -eq 1 ]; then
  NAME="probe/train-$(date +%Y%m%d-%H%M%S)-$$"
  SRC="$DIR"; WT="$(mktemp -d)/probe"
  git -C "$SRC" worktree add --quiet --detach "$WT" origin/main || exit 2
  # shellcheck disable=SC2064
  trap "git -C '$SRC' worktree remove --force '$WT' >/dev/null 2>&1; git -C '$SRC' branch -D '$NAME' >/dev/null 2>&1; git -C '$SRC' worktree prune >/dev/null 2>&1" EXIT
  DIR="$WT"
else
  # A real build checks the train branch out IN DIR. Measured 2026-12-06 on the macOS instance: DIR was a brain's live
  # core/ submodule (a running alpha) - the build switched it to the train branch mid-session. A checkout that is the
  # submodule of a brain is refused; a worktree of it (no superproject) or a clone is the place.
  if [ -n "$(git -C "$DIR" rev-parse --show-superproject-working-tree 2>/dev/null)" ]; then
    echo "merge-train: $DIR is a brain's live core/ checkout - build in a worktree of it:" >&2
    echo "  git -C $DIR worktree add --detach <scratch>/train-wt origin/main, then --repo <scratch>/train-wt" >&2
    exit 2
  fi
fi
# The freeze: an open train PR for NAME means its head was asked for review (see FREEZE above).
FROZEN=""
if [ "$PROBE" -eq 0 ]; then
  trainpr="$("$GH" pr list -R "$slug" --head "$NAME" --state open --json number -q '.[0].number' 2>/dev/null)"
  if [ -n "$trainpr" ]; then
    FROZEN="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f '$FROZEN'" EXIT
    "$GH" pr view "$trainpr" -R "$slug" --json author,body,headRefOid,comments,reviews > "$FROZEN" 2>/dev/null \
      || { echo "merge-train: the open train PR #$trainpr for $NAME could not be read - the freeze cannot be judged" >&2; exit 2; }
  fi
fi
# FREEZE AT THE CUT (2026-12-08, operator's release model, translated: "my word is needed for the train scope, the cut,
# the start; from then on ... one review round of the whole train"): the first real build of a train name IS the cut -
# it writes the frozen manifest into the clone's common git dir (shared by its worktrees, never pushed). From then on a
# rebuild is judged against that file even before the train PR is open; an open train PR (it carries the reviews) wins.
# Before, the freeze began only with the PR, so members and fixes slid in between cut and request.
# UNDO an accidental cut (a real build where --probe was meant): delete <common git dir>/train-freeze/<NAME, '/' as
# %2F>.json - the exit-3 refusal prints the path. With the train PR open, the PR is the freeze and deleting changes nothing.
FREEZE_DIR="$(cd "$DIR" && cd "$(git rev-parse --git-common-dir)" && pwd)/train-freeze"
# the name is percent-encoded ('%' and '/' only), so two train names never share one file (train/a_b vs train_a/b)
FREEZE_FILE="$FREEZE_DIR/$(printf '%s' "$NAME" | sed -e 's/%/%25/g' -e 's,/,%2F,g').json"
if [ -z "$FROZEN" ] && [ "$PROBE" -eq 0 ] && [ -f "$FREEZE_FILE" ]; then FROZEN="$FREEZE_FILE"; fi
git -C "$DIR" checkout --quiet -B "$NAME" origin/main || exit 2

joined=(); left=()
for pr in "$@"; do
  branch="$("$GH" pr view "$pr" -R "$slug" --json headRefName,isCrossRepository,state \
            -q 'select(.state=="OPEN" and (.isCrossRepository|not)) | .headRefName' 2>/dev/null)"
  if [ -z "$branch" ]; then left+=("#$pr (not an open same-repo PR)"); continue; fi
  # MERGE_TRAIN_PRECHECK (2026-11-03, macOS instance): a train ran ~57 min and was held at the merge because one PR
  # needed a by-hand pin review the train cannot give. The instance names a command that judges one PR
  # (`<cmd> <owner/repo> <n>`); a non-zero exit leaves the PR out, its first output line is the reason.
  if [ -n "${MERGE_TRAIN_PRECHECK:-}" ]; then
    why="$($MERGE_TRAIN_PRECHECK "$slug" "$pr" 2>&1)"
    if [ $? -ne 0 ]; then left+=("#$pr (precheck: $(printf '%s' "$why" | head -n1))"); continue; fi
  fi
  if ! git -C "$DIR" fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/train-src-$pr"; then
    left+=("#$pr (branch $branch not fetched)"); continue
  fi
  head="$(git -C "$DIR" rev-parse "refs/remotes/origin/train-src-$pr")"
  if [ "$SAME" -eq 1 ]; then
    if git -C "$DIR" merge-base --is-ancestor origin/main "$head"; then
      git -C "$DIR" checkout --quiet -B "$NAME" "$head" || exit 2
      joined+=("#$pr $branch ${head}")
    else
      left+=("#$pr (--same-head: its head is not a descendant of main - rebase it first)")
    fi
    continue
  fi
  if git -C "$DIR" -c user.email=train@local -c user.name=merge-train merge --quiet --no-ff \
       -m "train: #$pr $branch @ ${head:0:7}" "$head" >/dev/null 2>&1; then
    joined+=("#$pr $branch ${head}")
  else
    git -C "$DIR" merge --abort >/dev/null 2>&1
    left+=("#$pr (conflicts with the train so far)")
  fi
done

record=""
if [ -n "$FROZEN" ]; then
  args=(); for j in "${joined[@]:-}"; do [ -n "$j" ] && args+=("$(printf '%s' "$j" | awk '{print $1" "$3}')"); done
  record="$(node "$HELPERS/train-freeze.cjs" --pr-json "$FROZEN" ${CLASS:+--class "$CLASS"} ${WHY:+--why "$WHY"} -- "${args[@]:-}")"; frc=$?
  if [ "$frc" -ne 0 ]; then
    # put the local branch back where the remote train is; nothing was pushed
    if git -C "$DIR" fetch --quiet origin "+refs/heads/$NAME:refs/remotes/origin/$NAME" 2>/dev/null; then
      git -C "$DIR" checkout --quiet -B "$NAME" "origin/$NAME"
    fi
    if [ "$frc" -eq 1 ] && [ "$FROZEN" = "$FREEZE_FILE" ]; then
      echo "merge-train: $NAME is frozen at its cut ($FREEZE_FILE; no train PR is open yet). An accidental cut (a real build where --probe was meant) is undone by deleting that file, then building again." >&2
    fi
    [ "$frc" -eq 1 ] && exit 3 || exit 2
  fi
fi
verdicts=""
if [ "$PROBE" -eq 0 ] && [ ${#joined[@]} -gt 0 ]; then
  vargs=(); for j in "${joined[@]:-}"; do [ -n "$j" ] && vargs+=("$(printf '%s' "$j" | awk '{print substr($1,2)":"$3}')"); done
  verdicts="$(node "$HELPERS/member-verdicts.cjs" "$slug" "$(git -C "$DIR" rev-parse HEAD)" "${vargs[@]:-}" 2>&1)" \
    || verdicts="Reviews read at build: not read ($(printf '%s' "$verdicts" | head -n1))"
fi

if [ "$PROBE" -eq 1 ]; then echo "## Probe train (built in a throw-away worktree, nothing pushed)"; else echo "## Merge train $NAME"; fi
echo
echo "Base: main @ $(git -C "$DIR" rev-parse --short origin/main) · train head: $(git -C "$DIR" rev-parse --short HEAD)"
echo
echo "Contains (each PR's branch head, merged unchanged):"
for j in "${joined[@]:-}"; do [ -n "$j" ] && echo "- $j"; done
if [ ${#left[@]} -gt 0 ]; then
  echo
  echo "Left out:"
  for l in "${left[@]}"; do echo "- $l"; done
fi
if [ -n "$record" ]; then echo; echo "Rounds after the review request:"; printf '%s\n' "$record"; fi
if [ -n "$verdicts" ]; then echo; printf '%s\n' "$verdicts"; fi
[ ${#joined[@]} -gt 0 ] || exit 1
# the cut (first real build) and every allowed rebuild write the frozen state the next rebuild is judged against
if [ "$PROBE" -eq 0 ]; then
  mkdir -p "$FREEZE_DIR"
  printf '%s\n' "${joined[@]:-}" | sed 's/^/- /' | node -e '
let d = ""; process.stdin.on("data", (c) => (d += c)); process.stdin.on("end", () => {
  const rec = (process.argv[2] || "").trim();
  const body = "## Merge train " + process.argv[1] + " (frozen at the cut)\n\nContains:\n" + d + (rec ? "\n" + rec + "\n" : "");
  process.stdout.write(JSON.stringify({ body, headRefOid: process.argv[3], comments: [], reviews: [] }) + "\n");
});' "$NAME" "$record" "$(git -C "$DIR" rev-parse HEAD)" > "$FREEZE_FILE.tmp" && mv "$FREEZE_FILE.tmp" "$FREEZE_FILE"
fi
exit 0
