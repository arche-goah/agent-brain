#!/usr/bin/env bash
# core-merge-lint.sh <pr> — the core's CI lint on the state a merge would CREATE: the PR head with
# today's state of its BASE branch merged in (main, or train/next for a release member), in a throwaway
# checkout. Green writes a stamp the merge gate and the release queue read
# (<brain>/.claude-state/core-merge-lint/<head>-<base sha>.ok); a moved head or base makes the stamp stale.
# The base is the PR's baseRefName since 2026-12-11 (before: always main - a PR into train/next got a stamp
# for a state it would never merge into, and "the base moved since the stamp" could not be read).
# long-run: detached
#
# WHY (ported 2026-11-17 from an instance alpha, in use since 2026-10-28 in 129 sessions): the core
# ruleset does not demand "branch up to date" (a merge queue is not available to a personal account, and
# the up-to-date rule cost one CI run and one hand OS check per PR per merge). What that rule caught — CI
# green against an old main, red against today's (2026-10-27, English ratchet) — this lint catches: the
# lint jobs of ci-lint-local.sh plus every fixture that names a file the PR touches, on the merged tree
# (2026-10-28: two PRs green apart, red together, caught here before the merge). Measured duration: 2 to
# 10 min. Gate: helpers/core-merge-lint-gate.cjs.
#
# The repo is the origin of the core checkout this script lives in (in a brain: its core/ submodule);
# CORE_LINT_REPO=<owner/name> overrides. Clone cache: CORE_MERGE_LINT_CLONE (default
# ~/.cache/agent-brain/core-merge-lint). Leak watch list: <brain>/.claude/rules/leak-names.json.
# Run it detached (Working Rule #13); exit 0 = green and stamped, 1 = red, 2 = could not run - also when a lint step
# could not run on this machine (a tool not installed): the verdict line then says NOT CHECKED, never RED, no stamp.
#
# One tree per run (2026-12-15, measured on the macOS instance): every run used to check out its merged state in the
# ONE shared clone (`checkout --force` + `clean`, no lock). Runs started side by side swapped each other's tree
# mid-run - the clone's reflog showed 3 overlapping pairs in 8 runs, one false RED and several GREENs read on a tree
# that was not the PR's. The only way around it (a clone per run via CORE_MERGE_LINT_CLONE) stood in a guard text.
# Now the clone is an object store only: each run fetches into refs of its own (refs/merge-lint/<run>/) and lints in
# a worktree of its own, <clone>.runs/pr-<pr>-<pid>, removed when the run ends. Parallel runs, two on the same PR
# included, share objects and nothing else; a run killed hard leaves a worktree whose pid is gone, and the next run
# removes it. CORE_MERGE_LINT_CLONE still names the store.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/project-dir.sh"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
PR="${1:-}"; [[ "$PR" =~ ^[0-9]+$ ]] || { echo "usage: core-merge-lint.sh <pr-number>" >&2; exit 2; }
REPO="${CORE_LINT_REPO:-$(git -C "$HERE/.." config --get remote.origin.url 2>/dev/null | sed -E 's#\.git$##; s#^.*[:/]([^/:]+/[^/:]+)$#\1#')}"
case "$REPO" in */*) ;; *) echo "core-merge-lint: no core repo (origin of $HERE/.. unreadable; set CORE_LINT_REPO)" >&2; exit 2 ;; esac
ROOT="$(resolve_project_dir "$HERE")"
CLONE="${CORE_MERGE_LINT_CLONE:-$HOME/.cache/agent-brain/core-merge-lint}"
STAMPS="${CORE_MERGE_LINT_STAMPS:-$ROOT/.claude-state/core-merge-lint}"
RUNS="$CLONE.runs"; RUN="pr-$PR-$$"; WT="$RUNS/$RUN"
mkdir -p "$STAMPS" "$RUNS"
# Two first runs at once must not clone into one path: clone aside, then rename (the rename system call fails on a
# directory another run filled meanwhile - its clone serves; never `mv`, which would move the clone INTO it).
if [ ! -d "$CLONE/.git" ]; then
  git clone --quiet --no-checkout "https://github.com/$REPO" "$CLONE.new-$$" || { rm -rf "$CLONE.new-$$"; exit 2; }
  # an empty store folder (a run killed before its clone landed) would fail the rename on Windows, where it does not
  # replace an existing folder; rmdir removes only an empty one (review of #1091)
  rmdir "$CLONE" 2>/dev/null
  "$PY" -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$CLONE.new-$$" "$CLONE" 2>/dev/null || rm -rf "$CLONE.new-$$"
  [ -d "$CLONE/.git" ] || exit 2
fi
G() { git -C "$CLONE" -c gc.auto=0 -c maintenance.auto=false "$@"; }   # no auto gc under a parallel run's objects
# Two runs at once: fetch and worktree add read every other run's worktree entry and give up on one that is just being
# written ("failed to read .git/worktrees/<other>/commondir: Success", CI 2026-12-23). It is whole a moment later, so
# that one message is tried again, three tries in all; git's reason stays in $gerr. LC_ALL=C: the message is matched.
G_retry() {
  local try
  for try in 1 2 3; do
    gerr="$(LC_ALL=C G "$@" 2>&1)" && return 0
    gerr="${gerr:-git gave no reason}"
    case "$gerr" in *"failed to read "*commondir*) [ "$try" = 3 ] || sleep 1 ;; *) return 1 ;; esac
  done
  return 1
}
# ... and none from a git call this script does not make itself (a run's worktree, a hand call into the store): the
# store's own config says it once (review of #1091: the -c flags reached only G's calls)
[ "$(git -C "$CLONE" config --get gc.auto)" = 0 ] || git -C "$CLONE" config gc.auto 0
[ "$(git -C "$CLONE" config --get maintenance.auto)" = false ] || git -C "$CLONE" config maintenance.auto false
# A run's leftovers: its worktree and its refs. Removed at its own end, and for any run whose pid is gone (killed hard).
# The pid is read in THIS shell's namespace: Git Bash, MSYS2 and WSL with one HOME share a store but not their pids, so
# a run of another of them reads as gone and is swept - give each its own CORE_MERGE_LINT_CLONE (review of #1091).
drop_run() {
  local r
  G worktree remove --force "$RUNS/$1" >/dev/null 2>&1 || rm -rf "${RUNS:?}/$1"
  for r in $(G for-each-ref --format='%(refname)' "refs/merge-lint/$1/"); do G update-ref -d "$r"; done
}
for d in $( (ls "$RUNS"; G for-each-ref --format='%(refname)' refs/merge-lint/ | cut -d/ -f3) 2>/dev/null | sort -u); do
  pid="${d##*-}"
  case "$pid" in ''|*[!0-9]*) continue ;; esac
  kill -0 "$pid" 2>/dev/null || drop_run "$d"
done
G worktree prune
. "$HERE/busy-tree.sh"
trap 'busy_tree_clear; drop_run "$RUN"' EXIT
# The PR's head is its BRANCH, not refs/pull/N/head: measured 2026-10-31 (#128) GitHub's pull ref stood
# one push behind the branch and headRefOid — the lint judged a stale head. The branch name comes from the
# API (a name does not go stale); a fork PR (no branch here) falls back to the pull ref.
IFS="|" read -r branch base < <(gh pr view "$PR" -R "$REPO" --json headRefName,isCrossRepository,baseRefName \
  -q '[(if .isCrossRepository then "" else .headRefName end), .baseRefName] | join("|")' 2>/dev/null)
base="${base:-main}"   # an unreadable base keeps the old reading: main
src="${branch:+refs/heads/$branch}"; src="${src:-pull/$PR/head}"
# Into the run's own refs: two runs never take one ref lock. FETCH_HEAD is one file for all runs - not written.
G_retry fetch --quiet --no-write-fetch-head origin "+refs/heads/$base:refs/merge-lint/$RUN/base" "+$src:refs/merge-lint/$RUN/head" \
  || { echo "core-merge-lint: PR #$PR - nothing fetched: $gerr" >&2; exit 2; }
head="$(G rev-parse "refs/merge-lint/$RUN/head")"
basesha="$(G rev-parse "refs/merge-lint/$RUN/base")"
# ci-lint-local.sh reads origin/main (its PR-view stand-ins); a lost race on this one shared ref only skips the update.
G update-ref "refs/remotes/origin/$base" "$basesha" 2>/dev/null || true   # CHECK-OK: a convenience ref; the verdict reads the run's own refs
# the base is in the head: the merge creates nothing new — the merged tree IS the head's (measured 2026-11-01: a
# train's merge commit and its head shared one tree), and the CI at the head judged exactly it.
if G merge-base --is-ancestor "$basesha" "$head"; then
  printf '%s\n' "$base ${basesha:0:7} is in head ${head:0:7}: merged state = head, CI at the head counts" > "$STAMPS/$head-$basesha.ok"
  echo "core-merge-lint: GREEN PR #$PR head ${head:0:7} + $base ${basesha:0:7} — $base is in the head, the merged state is the head (CI at the head counts)"
  exit 0
fi
# The base moved only by text, the version line or a pin ref since the head left it (helpers/release-only.cjs, the one
# reader): no code the head's CI has not judged, so a clean merge is all there is to check. Measured 2027-01-02 on
# release 2.2.1: main had moved by one pin line, and this lint ran the fixtures of all 82 members once more. Two bases
# (a criss-cross) or an unreadable range take the full path.
mb="$(G merge-base --all "$basesha" "$head" 2>/dev/null)"
if [ "$(printf '%s\n' "$mb" | grep -ac .)" = 1 ]; then
  if command -v cygpath >/dev/null 2>&1; then HN="$(cygpath -m "$HERE")"; CN="$(cygpath -m "$CLONE")"; else HN="$HERE"; CN="$CLONE"; fi   # node reads no Git Bash path (OS-19)
  if why="$(node "$HN/../helpers/release-only.cjs" "$CN" "$mb" "$basesha" 2>/dev/null)" && G merge-tree --write-tree "$head" "$basesha" >/dev/null 2>&1; then
    printf '%s\n' "$base ${basesha:0:7} moved since ${mb:0:7} by $why; merges cleanly, CI at the head counts" > "$STAMPS/$head-$basesha.ok"
    echo "core-merge-lint: GREEN PR #$PR head ${head:0:7} + $base ${basesha:0:7} — $base moved only by text, version or pin lines and merges cleanly (CI at the head counts)"
    exit 0
  fi
fi
# git's own reason is kept: a bare exit 2 said nothing about a locked index, a full disk or a stale path (review of #1091)
if ! G_retry worktree add --quiet --detach "$WT" "$head"; then
  echo "core-merge-lint: PR #$PR - no worktree for head ${head:0:7}: $gerr" >&2; exit 2
fi
busy_tree_mark "$WT" "core-merge-lint PR #$PR"   # the mark sits in this worktree's own git dir: it names this tree
# The merged state's leak scan with the brain's watch list (2026-11-04: a local scan without the list said 0
# findings where the CI, reading its secret list, went red).
NAMES="${CORE_PUSH_LINT_NAMES:-$ROOT/.claude/rules/leak-names.json}"
if [ -f "$NAMES" ]; then LEAK_NAMES_JSON="$(cat "$NAMES")"; export LEAK_NAMES_JSON; fi
if ! git -C "$WT" -c gc.auto=0 -c maintenance.auto=false -c user.email=lint@local -c user.name=lint \
    merge --quiet --no-edit "$basesha" >/dev/null 2>&1; then
  echo "core-merge-lint: PR #$PR head ${head:0:7} does not merge cleanly with $base ${basesha:0:7}"; exit 1
fi
out="$(bash "$WT/scripts/ci-lint-local.sh" 2>&1)"; rc=$?; lint_rc=$rc
summary="$(printf '%s\n' "$out" | grep -a 'ci-lint-local:' | tail -1)"

# The neighbours' fixtures on the merged state: ci-lint-local runs the lint jobs only; the fixtures live in the
# portability job. Every fixture that names a file the PR touches (or is touched itself) runs here.
# One rule with core-push-lint.sh --fast (scripts/reader-fixtures.sh): the base name, deletes and the old name of a
# rename included (until 2026-11-28 a stem match of its own here, floor 4 characters).
. "$HERE/reader-fixtures.sh"
fixtures=()
while IFS= read -r f; do
  [ -n "$f" ] && fixtures+=("$WT/$f")
done < <(reader_fixtures "$WT" "$basesha...$head")
fx_fail=0; fx_n=0
# line by line (the clone path can hold a space - a Windows profile name, OS-10), side by side as in core-push-lint.sh
MLOGS="$(mktemp -d)"
printf '%s\n' "${fixtures[@]:-}" | sort -u | grep -av '^$' > "$MLOGS/.list"
fx_n=$(grep -ac . "$MLOGS/.list")
fixtures_run "$PWD" "$MLOGS" < "$MLOGS/.list"
while IFS= read -r t; do
  [ -n "$t" ] || continue
  fx_fail=$((fx_fail + 1)); echo "  FAIL fixture on the merged state: scripts/$(basename "$t")"
  # the log is removed below: its tail is the only trace of WHY (until 2026-12-15 the file name alone)
  [ -f "$MLOGS/$(basename "$t").log" ] && tail -n 8 "$MLOGS/$(basename "$t").log" | sed 's/^/      | /'
done < <(sort "$MLOGS/.failed")
rm -rf "$MLOGS"
[ "$fx_fail" -eq 0 ] || rc=1
summary="$summary; $fx_n neighbour fixture(s), $fx_fail failed"
if [ "$rc" -eq 0 ]; then
  printf '%s\n' "$summary" > "$STAMPS/$head-$basesha.ok"
  echo "core-merge-lint: GREEN PR #$PR head ${head:0:7} + $base ${basesha:0:7} — $summary"
  exit 0
fi
printf '%s\n' "$out" | grep -aE '^ *FAIL|^ *NOT CHECKED|ci-lint-local:'
# A step that could not run on this machine is no red: nothing in the PR is to fix, the machine lacks a tool. Measured
# 2026-12-23 on a Windows machine without shellcheck: 16 steps passed, the verdict said RED, and the one line naming
# the tool was not printed (another machine recorded on 2026-12-09 that core-push-lint.sh could not turn green there
# until shellcheck was installed). What counts as "not checked" is read in ONE place, lint_not_checked() in
# reader-fixtures.sh, for this script and core-push-lint.sh: never with a FAIL line in the output, and the lint's exit 2
# only with its own line about an unread step list. A failed fixture above has set rc to 1.
if why="$(lint_not_checked "$rc" "$out")"; then
  [ "$rc" -eq 2 ] && lint_tail "$out"
  echo "core-merge-lint: NOT CHECKED PR #$PR head ${head:0:7} + $base ${basesha:0:7} - no stamp: $why"
  exit 2
fi
# A red of the lint without a FAIL line: the lint script itself broke (bash ends with 2 on a syntax error) - show its
# last lines, or the red has no visible cause.
case "$lint_rc" in 0|3) ;; *) printf '%s\n' "$out" | grep -aqE '^ *FAIL' || lint_tail "$out" ;; esac
echo "core-merge-lint: RED PR #$PR head ${head:0:7} + $base ${basesha:0:7}"
exit 1
