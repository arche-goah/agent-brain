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
# Usage: merge-train.sh [--repo DIR] [--name NAME] [--same-head] [--probe] <pr> [<pr>...]   (DIR: a clone of the repo; default cwd)
# Exit 0 = train built (at least one PR in), 1 = no PR could join, 2 = could not run.
set -u
DIR="."; NAME=""; SAME=0; PROBE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) DIR="$2"; shift 2 ;;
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
fi
# KEPT COMMITS (2026-12-06, macOS instance): a train-level fix (a commit made on the train branch itself, not on a member)
# vanished on a rebuild - `checkout -B` reset the branch to main and only the members came back; the push lint at the new
# head went red on exactly the three fixes the review had asked for. A rebuild of an existing train branch now carries its
# own non-merge commits over, in their order, after the members; one that does not apply stops the build (exit 2) and is
# named - never dropped in silence. MERGE_TRAIN_DROP_OWN=1 drops them on purpose.
own=()
if [ "$PROBE" -eq 0 ] && [ "$SAME" -eq 0 ] && git -C "$DIR" rev-parse --verify --quiet "refs/heads/$NAME" >/dev/null \
   && [ "${MERGE_TRAIN_DROP_OWN:-0}" != 1 ]; then
  while IFS= read -r c; do [ -n "$c" ] && own+=("$c"); done \
    < <(git -C "$DIR" rev-list --reverse --first-parent --no-merges "origin/main..refs/heads/$NAME" 2>/dev/null)
fi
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

kept=()
for c in "${own[@]:-}"; do
  [ -n "$c" ] || continue
  if git -C "$DIR" -c user.email=train@local -c user.name=merge-train cherry-pick --allow-empty -x "$c" >/dev/null 2>&1; then
    kept+=("$(git -C "$DIR" log -1 --format='%h %s' "$c")")
  else
    git -C "$DIR" cherry-pick --abort >/dev/null 2>&1
    echo "merge-train: the train's own commit $(git -C "$DIR" log -1 --format='%h %s' "$c") does not apply to the rebuilt train" >&2
    echo "merge-train: fix it onto its member branch, or drop the train's own commits on purpose with MERGE_TRAIN_DROP_OWN=1" >&2
    exit 2
  fi
done

if [ "$PROBE" -eq 1 ]; then echo "## Probe train (built in a throw-away worktree, nothing pushed)"; else echo "## Merge train $NAME"; fi
echo
echo "Base: main @ $(git -C "$DIR" rev-parse --short origin/main) · train head: $(git -C "$DIR" rev-parse --short HEAD)"
echo
echo "Contains (each PR's branch head, merged unchanged):"
for j in "${joined[@]:-}"; do [ -n "$j" ] && echo "- $j"; done
if [ ${#kept[@]} -gt 0 ]; then
  echo
  echo "Carried over (the train's own commits from its previous build):"
  for k in "${kept[@]:-}"; do [ -n "$k" ] && echo "- $k"; done
fi
if [ ${#left[@]} -gt 0 ]; then
  echo
  echo "Left out:"
  for l in "${left[@]}"; do echo "- $l"; done
fi
[ ${#joined[@]} -gt 0 ] || exit 1
exit 0
