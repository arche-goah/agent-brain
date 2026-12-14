#!/usr/bin/env bash
# covers: core-merge-lint
# Fixture for scripts/core-merge-lint.sh: the merged state is the PR head with its BASE branch merged in, and the stamp
# names that base's head (<head>-<base sha>.ok) - main for a PR into main, train/next for a release member. Only the
# fast path runs here (the base already in the head: stamp without a lint run). Local bare repo as the clone's origin
# (CORE_MERGE_LINT_CLONE), gh is a stub on PATH (GH_OUT = its `pr view` answer "<head branch>|<base>", GH_RC its exit).
# Usage: bash scripts/test-core-merge-lint.sh (exit 0 = pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject S scripts/core-merge-lint.sh
. "$(dirname "$0")/git-sandbox.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

git init -q --bare -b main "$T/up.git"
git clone -q "$T/up.git" "$T/seed" 2>/dev/null
git -C "$T/seed" commit -q --allow-empty -m base
git -C "$T/seed" push -q origin HEAD:main
git -C "$T/seed" commit -q --allow-empty -m "train member"
git -C "$T/seed" push -q origin HEAD:refs/heads/train/next
git -C "$T/seed" commit -q --allow-empty -m "pr work"
git -C "$T/seed" push -q origin HEAD:refs/heads/feat/x HEAD:refs/pull/7/head
main="$(git -C "$T/up.git" rev-parse main)"
train="$(git -C "$T/up.git" rev-parse train/next)"
head="$(git -C "$T/up.git" rev-parse feat/x)"
git clone -q "$T/up.git" "$T/clone" 2>/dev/null

mkdir -p "$T/bin"
# a query that does not ask for the base gets the head branch alone (a fork: nothing), as gh would answer it
printf '%s\n' '#!/usr/bin/env bash' 'o="${GH_OUT:-}"; case "$*" in *baseRefName*) ;; *) o="${o%%|*}" ;; esac' \
  '[ "$1 $2" = "pr view" ] && [ -n "$o" ] && printf "%s\n" "$o"' 'exit "${GH_RC:-0}"' > "$T/bin/gh"
chmod +x "$T/bin/gh"
L() { PATH="$T/bin:$PATH" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone" CORE_MERGE_LINT_STAMPS="$T/stamps" \
  CLAUDE_PROJECT_DIR="$T" bash "$S" 7 2>&1; }

out="$(GH_OUT='feat/x|train/next' L)"; rc=$?
if [ "$rc" = 0 ] && [ -f "$T/stamps/$head-$train.ok" ] && [ ! -f "$T/stamps/$head-$main.ok" ]; then
  ok "a PR into train/next: stamp for head + train/next's head, none for main"
else bad "train/next base: rc=$rc stamps=$(ls "$T/stamps" 2>/dev/null | tr '\n' ' ') out=$out"; fi
case "$out" in *"+ train/next ${train:0:7}"*) ok "the GREEN line names the base it merged";; *) bad "line: $out";; esac

rm -rf "$T/stamps"
out="$(GH_OUT='|train/next' L)"; rc=$?
if [ "$rc" = 0 ] && [ -f "$T/stamps/$head-$train.ok" ]; then ok "a fork PR (no head branch): the pull ref, still on its base"
else bad "fork PR: rc=$rc stamps=$(ls "$T/stamps" 2>/dev/null | tr '\n' ' ') out=$out"; fi

rm -rf "$T/stamps"
out="$(GH_OUT='feat/x|main' L)"; rc=$?
if [ "$rc" = 0 ] && [ -f "$T/stamps/$head-$main.ok" ] && [ ! -f "$T/stamps/$head-$train.ok" ]; then
  ok "negative control: a PR into main keeps the head + main stamp the merge gate reads"
else bad "main base: rc=$rc out=$out"; fi

rm -rf "$T/stamps"
out="$(GH_RC=1 L)"; rc=$?
if [ "$rc" = 0 ] && [ -f "$T/stamps/$head-$main.ok" ]; then ok "an unreadable base keeps the old reading: main"
else bad "gh unreadable: rc=$rc out=$out"; fi

fixture_end
