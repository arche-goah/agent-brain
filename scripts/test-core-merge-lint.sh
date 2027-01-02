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

# Two runs at once on two PRs (2026-12-15: in one shared tree they swapped each other's checkout mid-run - a false
# RED). The base is NOT in the heads, so both take the full path. The synthetic core's lint reads the tree's `mark` file,
# waits until BOTH lints have started, reads it again and names the busy mark of its own git dir; red when the tree
# changed under it. With one shared tree the later run's checkout swaps the earlier one's mark.
git init -q --bare -b main "$T/up2.git"
git clone -q "$T/up2.git" "$T/seed2" 2>/dev/null
mkdir -p "$T/seed2/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'R="$(cd "$(dirname "$0")/.." && pwd)"; m="$(cat "$R/mark")"; : > "$LINT_SYNC/$m"' \
  'busy="$(cat "$(git -C "$R" rev-parse --absolute-git-dir)"/agent-busy/* 2>/dev/null)"' \
  'i=0; while [ ! -f "$LINT_SYNC/A" ] || [ ! -f "$LINT_SYNC/B" ]; do i=$((i+1)); [ $i -gt 150 ] && break; sleep 0.2; done' \
  'sleep 1; now="$(cat "$R/mark" 2>/dev/null)"' 'echo "ci-lint-local: tree $m, at the end $now, busy: $busy"' '[ "$now" = "$m" ]' \
  > "$T/seed2/scripts/ci-lint-local.sh"
printf 'base\n' > "$T/seed2/mark"
git -C "$T/seed2" add -A; git -C "$T/seed2" commit -q -m base
for p in A B; do
  git -C "$T/seed2" checkout -q -b "feat/$p" main; printf '%s\n' "$p" > "$T/seed2/mark"
  git -C "$T/seed2" commit -q -am "pr $p"; git -C "$T/seed2" push -q origin "HEAD:refs/heads/feat/$p"
done
git -C "$T/seed2" checkout -q main; printf 'later\n' > "$T/seed2/other"; git -C "$T/seed2" add other
git -C "$T/seed2" commit -q -m "main moves on"; git -C "$T/seed2" push -q origin HEAD:main
main2="$(git -C "$T/up2.git" rev-parse main)"
git clone -q "$T/up2.git" "$T/clone2" 2>/dev/null
# a run killed hard earlier: its worktree and ref stay behind under a pid that is gone
dead="$(bash -c 'echo $$')"
mkdir -p "$T/clone2.runs"
git -C "$T/clone2" worktree add -q --detach "$T/clone2.runs/pr-9-$dead" main 2>/dev/null
git -C "$T/clone2" update-ref "refs/merge-lint/pr-9-$dead/head" main
mkdir -p "$T/sync"
L2() { PATH="$T/bin:$PATH" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone2" CORE_MERGE_LINT_STAMPS="$T/stamps2" \
  CLAUDE_PROJECT_DIR="$T" LINT_SYNC="$T/sync" GH_OUT="$2" bash "$S" "$1" > "$T/out-$1" 2>&1; echo $? > "$T/rc-$1"; }
L2 11 'feat/A|main' &
L2 12 'feat/B|main' &
wait
for c in "11 A" "12 B"; do
  set -- $c; o="$(cat "$T/out-$1")"; r="$(cat "$T/rc-$1")"; h="$(git -C "$T/up2.git" rev-parse "feat/$2")"
  if [ "$r" = 0 ] && [ -f "$T/stamps2/$h-$main2.ok" ] && case "$o" in *"tree $2, at the end $2, busy: core-merge-lint PR #$1"*) true;; *) false;; esac
  then ok "two runs at once: PR #$1 lints its own tree ($2) to the end, the busy mark names it, stamp written"
  else bad "parallel PR #$1: rc=$r out=$o"; fi
done
left="$(git -C "$T/clone2" worktree list | grep -ac '\.runs/')"; refs="$(git -C "$T/clone2" for-each-ref refs/merge-lint/ | wc -l | tr -d ' ')"
if [ "$left" = 0 ] && [ "$refs" = 0 ] && [ ! -e "$T/clone2.runs/pr-9-$dead" ]; then
  ok "no run leaves a worktree or ref behind, and the dead run's worktree and ref are gone"
else bad "leftovers: worktrees=$left refs=$refs dead dir: $(ls "$T/clone2.runs" 2>/dev/null | tr '\n' ' ')"; fi

# review of #1091: the store itself says no auto gc (the -c flags reached only the script's own git calls), and a
# worktree that cannot be made names git's reason instead of a bare exit 2
if [ "$(git -C "$T/clone2" config --get gc.auto)" = 0 ] && [ "$(git -C "$T/clone2" config --get maintenance.auto)" = false ]; then
  ok "the store's own config holds gc.auto=0 and maintenance.auto=false"
else bad "store config: gc.auto=$(git -C "$T/clone2" config --get gc.auto) maintenance.auto=$(git -C "$T/clone2" config --get maintenance.auto)"; fi
git clone -q "$T/up2.git" "$T/clone3" 2>/dev/null
mkdir -p "$T/clone3.runs"; chmod a-w "$T/clone3.runs"
o="$(PATH="$T/bin:$PATH" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone3" CORE_MERGE_LINT_STAMPS="$T/stamps3" \
  CLAUDE_PROJECT_DIR="$T" LINT_SYNC="$T/sync" GH_OUT='feat/A|main' bash "$S" 13 2>&1)"; r=$?
chmod u+w "$T/clone3.runs"
if [ -w / ]; then ok "a worktree that cannot be made (skipped: running as root, the folder stays writable)"
elif [ "$r" = 2 ] && case "$o" in *"no worktree for head"*:*[a-z]*) true;; *) false;; esac; then
  ok "a worktree that cannot be made exits 2 with git's reason"
else bad "worktree failure: rc=$r out=$o"; fi

# Another run's worktree entry read while it is being written (CI, 2026-12-23): tried again, but not for ever.
mkdir -p "$T/gitbin"
printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" $GIT_FAIL_AT "*) n="$(cat "$GIT_FAILS")"' \
  '  if [ "$n" -gt 0 ]; then echo $((n-1)) > "$GIT_FAILS"; echo "fatal: failed to read .git/worktrees/pr-1-1/commondir: Success" >&2; exit 128; fi ;; esac' \
  'exec "$REAL_GIT" "$@"' > "$T/gitbin/git"
chmod +x "$T/gitbin/git"
for c in "1 0 0 worktree add" "9 2 6 worktree add" "1 0 0 fetch" "9 2 6 fetch"; do   # failures, exit, failures left, git call
  read -r n want rest at <<<"$c"; echo "$n" > "$T/fails"
  o="$(PATH="$T/gitbin:$T/bin:$PATH" REAL_GIT="$(command -v git)" GIT_FAILS="$T/fails" GIT_FAIL_AT="$at" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone2" \
    CORE_MERGE_LINT_STAMPS="$T/stamps5" CLAUDE_PROJECT_DIR="$T" LINT_SYNC="$T/sync" GH_OUT='feat/A|main' bash "$S" 11 2>&1)"; r=$?
  case "$want:$o" in 0:*|2:*"failed to read "*commondir*) said=1 ;; *) said=0 ;; esac
  if [ "$r" = "$want" ] && [ "$(cat "$T/fails")" = "$rest" ] && [ "$said" = 1 ]; then
    ok "a half-written entry of another run, $n time(s) at '$at': exit $want, git's reason kept"
  else bad "half-written entry ${n}x at '$at': rc=$r left=$(cat "$T/fails") out=$o"; fi
done

# A step that could not run on this machine is no red (2026-12-23, a Windows machine without shellcheck: 16 steps
# passed, the verdict said RED and the one line that names the missing tool was not printed).
git init -q --bare -b main "$T/up4.git"
git clone -q "$T/up4.git" "$T/seed4" 2>/dev/null
mkdir -p "$T/seed4/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'R="$(cd "$(dirname "$0")/.." && pwd)"' 'case "$(cat "$R/mode")" in' \
  '  tool) echo "  NOT CHECKED shellcheck / shellcheck over helpers/ (not installed here: shellcheck)"' \
  '        echo "ci-lint-local: 16 step(s) passed, 1 NOT checked here (lines above)"; exit 3 ;;' \
  '  fail) echo "  FAIL lint / a step"; echo "ci-lint-local: 1 of 17 step(s) FAILED (0 skipped)"; exit 1 ;;' \
  '  steps) echo "unknown job(s): lint - jobs in the workflow: a b" >&2' \
  '         echo "ci-lint-local: could not read the steps of .github/workflows/ci.yml"; exit 2 ;;' \
  '  fail3) echo "  FAIL lint / a real failure"; echo "ci-lint-local: 1 of 2 step(s) FAILED"; exit 3 ;;' \
  '  syntax) exec bash "$R/scripts/broken.sh" ;;' \
  '  tabfail) printf "\tFAIL lint / a step\n"; echo "ci-lint-local: 1 of 2 step(s) FAILED"; exit 3 ;;' \
  '  bare3) echo "ci-lint-local: 1 step(s) passed, 1 NOT checked here"; exit 3 ;;' \
  'esac' > "$T/seed4/scripts/ci-lint-local.sh"
printf '%s\n' 'echo "  OK   lint / a step"' 'if then fi' > "$T/seed4/scripts/broken.sh"   # bash ends with 2 on it
printf 'base\n' > "$T/seed4/mode"
git -C "$T/seed4" add -A; git -C "$T/seed4" commit -q -m base; git -C "$T/seed4" push -q origin HEAD:main
for m in tool fail steps fail3 syntax tabfail bare3; do
  git -C "$T/seed4" checkout -q -b "feat/$m" main; printf '%s\n' "$m" > "$T/seed4/mode"
  git -C "$T/seed4" commit -q -am "pr $m"; git -C "$T/seed4" push -q origin "HEAD:refs/heads/feat/$m"
done
# main moves on, so the base is not in the heads and the lint really runs (as in the two-runs case above)
git -C "$T/seed4" checkout -q main; printf 'later\n' > "$T/seed4/other"; git -C "$T/seed4" add other
git -C "$T/seed4" commit -q -m "main moves on"; git -C "$T/seed4" push -q origin HEAD:main
git clone -q "$T/up4.git" "$T/clone4" 2>/dev/null
L4() { PATH="$T/bin:$PATH" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone4" CORE_MERGE_LINT_STAMPS="$T/stamps4" \
  CLAUDE_PROJECT_DIR="$T" GH_OUT="$2" bash "$S" "$1" 2>&1; }
o="$(L4 21 'feat/tool|main')"; r=$?
if [ "$r" = 2 ] && [ -z "$(ls "$T/stamps4" 2>/dev/null)" ] \
   && case "$o" in *"not installed here: shellcheck"*"core-merge-lint: NOT CHECKED PR #21"*) true;; *) false;; esac \
   && case "$o" in *"core-merge-lint: RED"*) false;; *) true;; esac; then
  ok "a step that could not run here: NOT CHECKED with the line that names the tool, exit 2, no stamp, not RED"
else bad "not checked: rc=$r out=$o"; fi
o="$(L4 22 'feat/fail|main')"; r=$?
if [ "$r" = 1 ] && case "$o" in *"FAIL lint / a step"*"core-merge-lint: RED PR #22"*) true;; *) false;; esac; then
  ok "control: a FAIL line stays RED, exit 1"
else bad "control red: rc=$r out=$o"; fi
# review of #1218: the lint's exit 2 (it could not read its own step list) is the same class - nothing was checked
o="$(L4 23 'feat/steps|main')"; r=$?
if [ "$r" = 2 ] && [ -z "$(ls "$T/stamps4" 2>/dev/null)" ] \
   && case "$o" in *"could not read the steps of"*"unknown job(s): lint"*"core-merge-lint: NOT CHECKED PR #23"*"could not read its own steps"*) true;; *) false;; esac \
   && case "$o" in *"core-merge-lint: RED"*) false;; *) true;; esac; then
  ok "a lint that could not read its steps: NOT CHECKED with its own line and the parser's reason, exit 2, no stamp, not RED"
else bad "steps unread: rc=$r out=$o"; fi
# second read of #1218: a real red must not read as "not checked". A FAIL line beats exit 3 (the lint that ran is the
# merged tree's own, its exit code is code the change controls); and bash ends with 2 on a syntax error in the lint
# script itself - that is a broken lint, a red, and its error is shown.
o="$(L4 24 'feat/fail3|main')"; r=$?
if [ "$r" = 1 ] && [ -z "$(ls "$T/stamps4" 2>/dev/null)" ] \
   && case "$o" in *"FAIL lint / a real failure"*"core-merge-lint: RED PR #24"*) true;; *) false;; esac \
   && case "$o" in *"core-merge-lint: NOT CHECKED"*) false;; *) true;; esac; then
  ok "exit 3 with a FAIL line in the output is RED, not NOT CHECKED"
else bad "fail3: rc=$r out=$o"; fi
o="$(L4 25 'feat/syntax|main')"; r=$?
if [ "$r" = 1 ] && [ -z "$(ls "$T/stamps4" 2>/dev/null)" ] \
   && case "$o" in *"syntax error"*"core-merge-lint: RED PR #25"*) true;; *) false;; esac \
   && case "$o" in *"core-merge-lint: NOT CHECKED"*) false;; *) true;; esac; then
  ok "a syntax error in the lint script (bash exit 2) is RED, with its error shown"
else bad "syntax: rc=$r out=$o"; fi
# second read of the fix: a FAIL line with a tab in front is a FAIL line, and a 3 that names no step is a broken lint
for c in "26 tabfail" "27 bare3"; do
  set -- $c; o="$(L4 "$1" "feat/$2|main")"; r=$?
  if [ "$r" = 1 ] && case "$o" in *"core-merge-lint: RED PR #$1"*) true;; *) false;; esac \
     && case "$o" in *"core-merge-lint: NOT CHECKED"*) false;; *) true;; esac; then
    ok "exit 3 without what makes it 'not checked' ($2) is RED"
  else bad "$2: rc=$r out=$o"; fi
done

# 2027-01-02 (release 2.2.1): main had moved by ONE pin line since the head left it, and the lint ran every fixture of the
# release again. A base that moved only by text, version or pin lines is judged by a clean merge alone; its lint would fail
# here, so a full run shows itself as RED.
git init -q --bare -b main "$T/up5.git"
git clone -q "$T/up5.git" "$T/seed5" 2>/dev/null
mkdir -p "$T/seed5/scripts" "$T/seed5/.claude-plugin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "FAIL lint / the full path ran"; exit 1' > "$T/seed5/scripts/ci-lint-local.sh"
printf '{\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "d": 4,\n  "ref": "v1.0.0"\n}\n' > "$T/seed5/.claude-plugin/marketplace.json"
printf 'x\n' > "$T/seed5/code"
git -C "$T/seed5" add -A; git -C "$T/seed5" commit -q -m base
git -C "$T/seed5" checkout -q -b feat/rel; printf 'y\n' > "$T/seed5/code"; git -C "$T/seed5" commit -q -am work
git -C "$T/seed5" push -q origin main feat/rel
git -C "$T/seed5" checkout -q -b feat/clash main; printf '{\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "d": 4,\n  "ref": "v3.0.0"\n}\n' > "$T/seed5/.claude-plugin/marketplace.json"
git -C "$T/seed5" commit -q -am clash; git -C "$T/seed5" push -q origin feat/clash
git -C "$T/seed5" checkout -q main
printf '{\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "d": 4,\n  "ref": "v2.0.0"\n}\n' > "$T/seed5/.claude-plugin/marketplace.json"
git -C "$T/seed5" commit -q -am "pin"; git -C "$T/seed5" push -q origin main
git clone -q "$T/up5.git" "$T/clone5" 2>/dev/null
L5() { PATH="$T/bin:$PATH" CORE_LINT_REPO=o/core CORE_MERGE_LINT_CLONE="$T/clone5" CORE_MERGE_LINT_STAMPS="$T/stamps5" \
  CLAUDE_PROJECT_DIR="$T" GH_OUT="$2|main" bash "$S" "$1" 2>&1; }
m5="$(git -C "$T/up5.git" rev-parse main)"; h5="$(git -C "$T/up5.git" rev-parse feat/rel)"
o="$(L5 31 feat/rel)"; r=$?
if [ "$r" = 0 ] && [ -f "$T/stamps5/$h5-$m5.ok" ] && case "$o" in *"moved only by text, version or pin lines"*) true;; *) false;; esac; then
  ok "the base moved by one pin line: stamped on a clean merge, no second run of the suites"
else bad "pin-only base: rc=$r out=$o"; fi
o="$(L5 32 feat/clash)"; r=$?
if [ "$r" = 1 ] && case "$o" in *"does not merge cleanly"*) true;; *) false;; esac; then
  ok "control: the same pin line changed on both sides does not merge cleanly, no stamp"
else bad "pin clash: rc=$r out=$o"; fi
printf 'z\n' > "$T/seed5/other"; git -C "$T/seed5" add other; git -C "$T/seed5" commit -q -m "code on main"; git -C "$T/seed5" push -q origin main
o="$(L5 33 feat/rel)"; r=$?
if [ "$r" = 1 ] && case "$o" in *"the full path ran"*) true;; *) false;; esac; then
  ok "control: code came to the base since - the full path runs"
else bad "code on the base: rc=$r out=$o"; fi

fixture_end
