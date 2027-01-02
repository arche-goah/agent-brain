#!/usr/bin/env bash
# core-push-lint.sh [--fast] [--member] <worktree> — the core's CI lint (ci-lint-local.sh) on a core branch worktree, BEFORE its
# push. Green stamps that worktree's HEAD (<brain>/.claude-state/core-push-lint/<sha>.ok, or <sha>.fast.ok); the push
# gate in helpers/core-merge-lint-gate.cjs reads it. A new commit makes the stamp stale.
# long-run: detached
#
# WHY (ported 2026-11-17 from an instance alpha, in use since 2026-10-30): pushed on fixtures alone, the CI lint went
# red minutes later — 2026-10-21 twice, three runs on 2026-10-26, 2026-10-30 (a changelog fragment without its higher
# level). ci-lint-local.sh existed; nothing ran it before a push.
#
# --fast (2026-10-31): the lint jobs without the fixture suites, plus only the fixtures the branch touches, in seconds;
# stamps `<sha>.fast.ok`, which the push gate accepts. The full suites run once, at a merge train's head (merge-train.sh)
# and in the CI on every OS — a full local run per branch queued ten branches for ~2 h on 2026-11-11
# (mechanism-rules.json row: a full run outside a train head is held).
# Run it detached (Working Rule #13); exit 0 = green and stamped, 1 = red, 2 = could not run, 3 = not linted: a member
# of the release branch owes no stamp (`releaseMember` in the push gate, operator 2026-12-10), its PR CI is its check.
# The commit scan below still runs for it. --member lints it anyway, --to <branch> says where the push goes when that is not
# the branch of the checkout: a push to main or the release branch owes the stamp whatever the local branch is called. Until 2026-12-22 only the push itself said so:
# six member branches of three sessions stood in this queue for a stamp nobody asks, one run for over 23 minutes.
# A stamp counts for its commit, whatever target it was linted for: --to decides only whether a member owes one, the lint
# itself reads the same files against the same base with or without it. It has no age limit either: the commit does not
# change. Both are written into the stamp and said when it is reused (Windows review of #1286), so the reader can judge.
# A red with FAIL lines (or a watch-listed identity) leaves <sha>.red, which the push gate reads for a train member;
# a run that could not check (a missing tool, NOT CHECKED) leaves none - there is nothing to fix in the branch; its
# verdict line says NOT CHECKED and it exits 2, with the line that names the tool (until 2026-12-23: RED, exit 1).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/project-dir.sh"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
FAST=0; MEMBER=0; TO=""
while :; do case "${1:-}" in --fast) FAST=1; shift ;; --member) MEMBER=1; shift ;; --to) TO="${2:?--to needs a branch}"; TO="${TO#+}"; TO="${TO#refs/remotes/}"; TO="${TO#origin/}"; shift 2 ;; *) break ;; esac; done
DIR="${1:-}"
[ -n "$DIR" ] && [ -f "$DIR/scripts/ci-lint-local.sh" ] || { echo "usage: core-push-lint.sh [--fast] [--member] [--to <branch>] <core-worktree>" >&2; exit 2; }
ROOT="$(resolve_project_dir "$HERE")"
STAMPS="${CORE_PUSH_LINT_STAMPS:-$ROOT/.claude-state/core-push-lint}"
mkdir -p "$STAMPS"
head="$(git -C "$DIR" rev-parse HEAD)" || exit 2
[ -z "$(git -C "$DIR" status --porcelain --untracked-files=no)" ] || { echo "core-push-lint: uncommitted changes in $DIR — commit first, the stamp names a commit"; exit 2; }
# One run per machine at a time (2026-11-02, measured: load 57, eleven parallel runs from three sessions, 5-15 min each
# instead of ~15 s — every run slowed every other). A commit already stamped is not linted again.
linted_for="linted for ${TO:-the target of a plain push (no --to)}, $(date -u +%Y-%m-%dT%H:%MZ)"
# What a stamp says, and how old its file is; one from before 2026-12-26 names no target.
stamp_said() {
  local said age
  said="$(cat "$1")"; case "$said" in *"linted for "*) ;; *) said="${said:+$said; }target not recorded" ;; esac
  age="$("$PY" -c 'import os, sys, time; h = int((time.time() - os.path.getmtime(sys.argv[1])) // 3600); print("%d h" % h if h < 48 else "%d days" % (h // 24))' "$1" 2>/dev/null | tr -d '\r')"
  printf '%s; stamp is %s old' "$said" "${age:-an unknown time}"
}
want="$STAMPS/$head.ok"; [ "$FAST" -eq 1 ] && want="$STAMPS/$head.fast.ok"
if [ -f "$STAMPS/$head.ok" ] || [ -f "$want" ]; then
  echo "core-push-lint: GREEN ${head:0:7} — already stamped ($(if [ -f "$STAMPS/$head.ok" ]; then stamp_said "$STAMPS/$head.ok"; else stamp_said "$want"; fi))"
  exit 0
fi
# The commits themselves, with the brain's watch list (2026-11-04, measured: two PRs from a fresh clone went red in the
# CI step "leak scan (commits)" — the clone committed under the global git identity; the local scan had no list and
# said 0 findings, the CI reads its secret list). Red = no stamp, before the long lint even starts.
NAMES="${CORE_PUSH_LINT_NAMES:-$ROOT/.claude/rules/leak-names.json}"
# The tree scan inside ci-lint-local.sh (step leaks) reads the same list from the environment.
if [ -f "$NAMES" ]; then LEAK_NAMES_JSON="$(cat "$NAMES")"; export LEAK_NAMES_JSON; fi
if [ -f "$NAMES" ] && git -C "$DIR" rev-parse --verify -q origin/main >/dev/null; then
  cscan="$(cd "$DIR" && "$PY" scripts/leak-scan.py --no-tree --commits origin/main..HEAD 2>&1)"; crc=$?
  if [ "$crc" -ne 0 ]; then
    printf '%s\n' "$cscan"
    echo "core-push-lint: RED ${head:0:7} — a commit to be pushed carries a watch-listed name or address (author, committer or message); set the clone's identity (git config user.name/user.email, the core convention) and re-create the commit"
    echo "identity: watch-listed name or address" > "$STAMPS/$head.red"   # the push gate holds a member push on it
    exit 1
  fi
fi
# The gate that would ask for the stamp says whether it does (one reader); no node, no answer = lint as before.
# A head marked red is linted: the push gate refuses it until a green run stamps it, so "push it" would be a loop.
if [ "$MEMBER" -eq 0 ] && [ ! -f "$STAMPS/$head.red" ] && node -e 'process.exit(require(require("path").resolve(process.argv[1])).releaseMember(process.argv[2], process.argv[3], process.argv[4]) ? 0 : 1)' \
    "$HERE/../helpers/core-merge-lint-gate.cjs" "$DIR" "$head" "${TO:+origin HEAD:$TO}" 2>/dev/null; then
  echo "core-push-lint: NOT LINTED ${head:0:7} — built on the release branch, it owes no stamp: push it, its PR CI is its check (--member lints it anyway; a push to ANOTHER branch, main or the release branch, owes one: --to <branch>)"
  exit 3
fi
# A full run is keyed by the TREE too (2026-12-07; release review 2026-12-03, runs to delete): a train rebuilt with the
# same members on the same main, a merge commit or a same-head release head is a new commit with the tree a full run
# already read - every file the lint reads is identical, so it inherits that stamp (the commits' own metadata was
# scanned just above). A fast stamp is never inherited: its touched-fixture list depends on the base, not the tree.
tree="$(git -C "$DIR" rev-parse 'HEAD^{tree}')" || exit 2
if [ "$FAST" -eq 0 ] && [ -f "$STAMPS/tree-$tree.ok" ]; then
  printf 'inherited by tree %s from %s\n' "${tree:0:7}" "$(cat "$STAMPS/tree-$tree.ok")" > "$STAMPS/$head.ok"
  echo "core-push-lint: GREEN ${head:0:7} — same tree as a full run already green ($(stamp_said "$STAMPS/tree-$tree.ok"))"
  exit 0
fi
LOCK="${CORE_PUSH_LINT_LOCK:-$STAMPS/.lock}"
# First come, first served (2026-12-08, measured: 16 runs from three sessions queued on the lock, the oldest 1:59 h; the
# lock was taken by whichever waiter polled first, so arrival order meant nothing). Every run draws a ticket - a file
# named by its arrival time in ns and its pid - in "$LOCK.queue"; only the oldest LIVE ticket may take the lock.
# A ticket whose pid is gone is removed by whoever sees it, so a killed run never blocks the queue.
QUEUE="$LOCK.queue"
"$PY" -c 'import os, sys; os.makedirs(sys.argv[1], exist_ok=True)' "$QUEUE"   # not the mkdir tool (OS-26)
ticket="$QUEUE/$("$PY" -c 'import time; print("%020d" % time.time_ns())')-$$"
printf '%s\n' "$(basename "$DIR") ${head:0:7}" > "$ticket"
trap 'rm -f "$ticket"' EXIT
# Prints "<position> <count> <first ticket>" over the live tickets, dead ones removed on the way.
queue_state() {
  local pos=0 n=0 first="" t p
  for t in "$QUEUE"/*; do
    [ -f "$t" ] || continue
    p="${t##*-}"
    if ! kill -0 "$p" 2>/dev/null; then rm -f "$t"; continue; fi
    n=$((n + 1)); [ -z "$first" ] && first="$t"
    [ "$t" = "$ticket" ] && pos=$n
  done
  echo "$pos $n $first"
}
waited=0
while :; do
  read -r pos count first < <(queue_state)
  if [ "$pos" -eq 1 ] && "$PY" -c 'import os, sys; os.mkdir(sys.argv[1])' "$LOCK" 2>/dev/null; then break; fi
  # A lock whose owner died is taken over (its pid file names a process that is gone).
  owner="$(cat "$LOCK/pid" 2>/dev/null)"
  if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then rm -rf "$LOCK"; continue; fi
  if [ "$waited" -eq 0 ]; then
    ahead="$(cat "$first" 2>/dev/null)"
    echo "core-push-lint: queued at position $pos of $count, first in line: pid ${first##*-} (${ahead:-?}); running now: pid ${owner:-none} (one run per machine)"
  fi
  waited=$((waited + 1)); sleep "${CORE_PUSH_LINT_POLL:-5}"
  # Waiting for another run of the same commit: its stamp ends the wait.
  if [ -f "$want" ]; then echo "core-push-lint: GREEN ${head:0:7} — stamped by the run ahead"; exit 0; fi
done
echo $$ > "$LOCK/pid"
# The tree is busy while the lint reads it: the guard holds a branch switch or reset there meanwhile (2026-11-23).
. "$HERE/busy-tree.sh"
trap 'rm -f "$ticket"; rm -rf "$LOCK"; busy_tree_clear' EXIT
busy_tree_mark "$DIR" "core-push-lint ${head:0:7}"
# The stamp names the commit read at the start, the lint reads the files at run time (2026-11-03, measured: a run queued
# 20 min while two commits landed in its worktree — it would have stamped the old sha for the new files).
moved() { [ "$(git -C "$DIR" rev-parse HEAD)" != "$head" ] || [ -n "$(git -C "$DIR" status --porcelain --untracked-files=no)" ]; }
if moved; then echo "core-push-lint: HEAD of $DIR moved while queued (was ${head:0:7}) — run again for the new commit"; exit 2; fi
# Asked again with the lock in hand: another run may have stamped this commit between the first look and here
if [ -f "$want" ]; then echo "core-push-lint: GREEN ${head:0:7} — stamped by the run ahead"; exit 0; fi
# The fixtures a fast run owes: every changed fixture, and every fixture that names a changed file - its readers.
# Measured 2026-11-26 on the macOS instance: a change to hooks/hooks.json ran no fixture (none of the 8 suites that read
# it was in the diff); the stamp said GREEN and CI python-floor went red in check-catalog-test. The rule lives in ONE
# place, shared with core-merge-lint.sh (scripts/reader-fixtures.sh).
. "$HERE/reader-fixtures.sh"
if [ "$FAST" -eq 1 ]; then
  out="$(cd "$DIR" && bash scripts/ci-lint-local.sh leaks lint shellcheck 2>&1)"; rc=$?
  summary="$(printf '%s\n' "$out" | grep -a 'ci-lint-local:' | tail -1)"
  base="$(git -C "$DIR" merge-base HEAD origin/main 2>/dev/null)"
  # A branch for train/next owes the fixtures of ITS change, not of everything train/next carries beyond main: the
  # nearer of the two bases counts (2026-12-10, measured on the macOS instance: one-file fixes for train/next ran 39-41
  # touched fixtures each, the queue held 29 runs; the PR CI and train/next's push matrix run the rest anyway).
  tn="$(git -C "$DIR" merge-base HEAD origin/train/next 2>/dev/null)"
  if [ -n "$tn" ] && { [ -z "$base" ] || git -C "$DIR" merge-base --is-ancestor "$base" "$tn" 2>/dev/null; }; then base="$tn"; fi
  # A correction on a commit of this branch that is stamped green owes the fixtures of the CORRECTION: what the commits
  # below it touched ran there, and a suite that reads none of the files changed since cannot end otherwise (2027-01-02, #1365:
  # a few lines after each review ran the same 176 suites again, three times, about 10 min each). Nearest such stamp counts.
  from=""; far=""
  for s in $(find "$STAMPS" -maxdepth 1 -mtime -2 -name '*.ok' 2>/dev/null | sed -nE 's#.*/([0-9a-f]{40})(\.fast)?\.ok$#\1#p' | sort -u); do
    [ -n "$base" ] && [ "$s" != "$head" ] && git -C "$DIR" merge-base --is-ancestor "$base" "$s" 2>/dev/null \
      && git -C "$DIR" merge-base --is-ancestor "$s" HEAD 2>/dev/null || continue
    d="$(git -C "$DIR" rev-list --count "$s..HEAD")"
    if [ -z "$far" ] || [ "$d" -lt "$far" ]; then from="$s"; far="$d"; fi
  done
  [ -n "$from" ] && [ "$from" != "$base" ] && base="$from" || from=""
  # A release-only commit (helpers/release-only.cjs) on a commit stamped in the last two days owes no touched fixture:
  # its diff is changelog text and a version line, no reader of code (2026-12-09, release 2.1.10: the wagon on a stamped
  # train head cost ~15 min of fixtures for identical code). The leak scan, lint and commit scan above still run - the
  # release text is free text (Windows review of #913: inheriting in the push gate skipped them).
  inh=""
  for s in $(find "$STAMPS" -maxdepth 1 -mtime -2 -name '*.ok' 2>/dev/null | sed -nE 's#.*/([0-9a-f]{40})(\.fast)?\.ok$#\1#p' | sort -u); do
    git -C "$DIR" merge-base --is-ancestor "$s" HEAD 2>/dev/null || continue
    # the consumed core judges, never the pushed tree (Windows review of #913, G3: a branch rewriting the reader judged itself)
    node "$HERE/../helpers/release-only.cjs" "$DIR" "$s" HEAD >/dev/null 2>&1 && { inh="$s"; break; }
  done
  # No local stamp, but a green FULL CI run on the base counts the same (2026-12-15, macOS instance: the 2.1.15 wagon
  # 357662d on 376a08a9 ran 59 fixtures for 15 min although run 49311197496 had all three portability jobs green on
  # 376a08a9). Read as release.sh's wagon reads it: a workflow_dispatch CI run of that commit, status success, all three
  # portability jobs success. Only an ancestor the release-only reader already accepts is asked, so a normal branch
  # costs no network call. CORE_PUSH_LINT_GH: the gh to call (fixture seam).
  inh_ci=""
  if [ -z "$inh" ]; then
    for s in $(git -C "$DIR" rev-list --first-parent --max-count=5 HEAD~1 2>/dev/null); do
      node "$HERE/../helpers/release-only.cjs" "$DIR" "$s" HEAD >/dev/null 2>&1 || continue
      run=$(cd "$DIR" && "${CORE_PUSH_LINT_GH:-gh}" run list --workflow CI --event workflow_dispatch --commit "$s" --status success \
        --json databaseId -q '.[0].databaseId' 2>/dev/null)
      [ -n "$run" ] || continue
      ran=$(cd "$DIR" && "${CORE_PUSH_LINT_GH:-gh}" run view "$run" --json jobs \
        -q '[.jobs[] | select((.name == "portability (ubuntu-latest)" or .name == "portability (macos-latest)" or .name == "portability (windows-latest)") and .conclusion == "success")] | length' 2>/dev/null)
      [ "${ran:-0}" -ge 3 ] 2>/dev/null && { inh="$s"; inh_ci="$run"; break; }
    done
  fi
  n=0
  # Each touched suite's output is kept as the CI fixture step keeps it, and the CI's count comparison runs on them
  # (2026-12-08, agent-brain#876: a new suite without its RESULT line was GREEN here and red in CI - the comparison
  # ran only there). Suites that did not run are not judged (--partial).
  FLOGS="$(mktemp -d)"
  if [ -z "$inh" ]; then
    reader_fixtures "$DIR" "${base:-HEAD~1}" HEAD > "$FLOGS/.list"
    n=$(grep -ac . "$FLOGS/.list")
    fixtures_run "$DIR" "$FLOGS" < "$FLOGS/.list"   # side by side, fixture_jobs() at a time (reader-fixtures.sh)
    while IFS= read -r f; do
      [ -n "$f" ] && { rc=1; out="$out
  FAIL touched fixture $f"
        [ -f "$FLOGS/$(basename "$f").log" ] && out="$out
$(tail -n 8 "$FLOGS/$(basename "$f").log" | sed 's/^/      | /')"; }
    done < <(sort "$FLOGS/.failed")
  fi
  if [ "$n" -gt 0 ] && [ -f "$DIR/scripts/fixture-counts.py" ]; then
    case "$(uname -s)" in Darwin) fos=macOS ;; Linux) fos=Linux ;; *) fos=Windows ;; esac
    if ! fc="$(cd "$DIR" && "$PY" scripts/fixture-counts.py --logs "$FLOGS" --os "$fos" --main-ref origin/main --partial 2>&1)"; then
      rc=1; out="$out
$(printf '%s\n' "$fc" | grep -a 'FAIL' | sed 's/^ */  FAIL fixture-counts: /; s/FAIL fixture-counts: FAIL /FAIL fixture-counts: /')"
    fi
  fi
  rm -rf "$FLOGS"
  # Three cheap CI steps the fast path left out (measured 2026-12-08 against ci.yml, each well under a second): the
  # contract job (suite-check against itself), the workflow module parse of the release-tag job, and the `--selftest`
  # entry points CI runs - only those the branch changed. python-floor and the portability smoke stay with CI.
  extra=0
  if [ -f "$DIR/scripts/suite-check.py" ]; then
    extra=$((extra + 1))
    (cd "$DIR" && "$PY" scripts/suite-check.py . >/dev/null 2>&1) || { rc=1; out="$out
  FAIL contract / suite-check against itself"; }
  fi
  if [ -f "$DIR/scripts/workflow-parse-check.sh" ]; then
    extra=$((extra + 1))
    (cd "$DIR" && bash scripts/workflow-parse-check.sh >/dev/null 2>&1) || { rc=1; out="$out
  FAIL release-tag / workflows parse"; }
  fi
  if [ -f "$DIR/scripts/fixture-counts.py" ]; then
    changed="$(git -C "$DIR" diff --name-only "${base:-HEAD~1}" HEAD 2>/dev/null)"
    while IFS= read -r f; do
      # Windows Python prints CRLF: an `f` ending in \r never matched the changed list, so no selftest ran there
      # (Windows review of agent-brain#884). fixture-counts.py pins LF too; the strip holds for any other reader.
      f=${f%$'\r'}
      [ -n "$f" ] && printf '%s\n' "$changed" | grep -aqxF "$f" || continue
      extra=$((extra + 1))
      case "$f" in *.py) (cd "$DIR" && "$PY" "$f" --selftest >/dev/null 2>&1) ;; *.cjs) (cd "$DIR" && node "$f" --selftest >/dev/null 2>&1) ;; *) (cd "$DIR" && bash "$f" --selftest >/dev/null 2>&1) ;; esac
      [ $? -eq 0 ] || { rc=1; out="$out
  FAIL selftest $f"; }
    done < <(cd "$DIR" && "$PY" scripts/fixture-counts.py --selftests 2>/dev/null)
  fi
  # The OS-trap register's mechanized checks read the WHOLE tree (every shell file, every .py), so no changed file names
  # them and the reader-fixture rule never picks them; they run every time, each about a second on macOS (measured 2026-12-08;
  # on Windows 12.4 s, 41.2 s and 1.5 s, an upper bound under parallel load - Windows review of agent-brain#884).
  # agent-brain#885: a new suite chose python3 without its run probe, the push lint stamped GREEN, CI went red on
  # scripts/test-python-probe.sh. The list is the register's own `check:` lines - one source.
  # A `check:` naming a script in another form is not run here, and says so (never skipped in silence).
  if [ -f "$DIR/docs/os-traps.md" ]; then
    notrun=""
    while IFS= read -r f; do
      f=${f%$'\r'}
      [ -n "$f" ] || continue
      case "$f" in
        scripts/test-*.sh|scripts/*-test.py) ;;
        *) case " $notrun " in *" $f "*) ;; *) notrun="${notrun:+$notrun }$f" ;; esac; continue ;;
      esac
      [ -f "$DIR/$f" ] || { notrun="${notrun:+$notrun }$f(missing)"; continue; }
      extra=$((extra + 1))
      case "$f" in *.py) (cd "$DIR" && "$PY" "$f" >/dev/null 2>&1) ;; *) (cd "$DIR" && bash "$f" >/dev/null 2>&1) ;; esac
      [ $? -eq 0 ] || { rc=1; out="$out
  FAIL os-trap check $f"; }
    done < <(grep -aE '^check:' "$DIR/docs/os-traps.md" | grep -aoE 'scripts/[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.[a-z]+' | sort -u)
    [ -z "$notrun" ] || echo "core-push-lint: note - os-trap check(s) not run by --fast (not a scripts/test-*.sh or scripts/*-test.py, or missing): $notrun"
  fi
  if [ -n "$inh_ci" ]; then summary="$summary; release-only on ${inh:0:7} with a green full CI run ($inh_ci, three OS), touched fixtures inherited"
  elif [ -n "$inh" ]; then summary="$summary; release-only on stamped ${inh:0:7}, touched fixtures inherited"
  else summary="$summary; $n touched fixture(s)${from:+ since ${from:0:7}, green itself}"; [ "$base" = "$(git -C "$DIR" rev-parse HEAD)" ] && summary="$summary (base = HEAD: the head is already in train/next or main, 0 owed)"; fi
  summary="$summary, $extra contract/workflow/selftest/os-trap check(s)"
  stamp="$STAMPS/$head.fast.ok"
else
  # The fixture suites (job portability) run too: 2026-10-30 a branch stamped green on leaks/lint/shellcheck went red
  # in CI in a fixture (its copy list missed a new import).
  # The CI fixture-suites step reads matrix.os and cannot run here; skipped by name (not counted as NOT CHECKED): the
  # portability smoke step of the same job runs the suites through its own loop.
  out="$(cd "$DIR" && bash scripts/ci-lint-local.sh --skip "fixture suites (discovered" leaks lint shellcheck portability 2>&1)"; rc=$?
  summary="$(printf '%s\n' "$out" | grep -a 'ci-lint-local:' | tail -1)"
  stamp="$STAMPS/$head.ok"
fi
if moved; then echo "core-push-lint: HEAD of $DIR moved during the run (was ${head:0:7}) — no stamp, run again"; exit 2; fi
if [ "$rc" -eq 0 ]; then
  printf '%s; %s\n' "$summary" "$linted_for" > "$stamp"
  [ "$FAST" -eq 1 ] || printf '%s %s; %s\n' "${head:0:7}" "$summary" "$linted_for" > "$STAMPS/tree-$tree.ok"
  echo "core-push-lint: GREEN ${head:0:7} — $summary"
  exit 0
fi
printf '%s\n' "$out" | grep -aE '^ *FAIL|^ *NOT CHECKED|^      \| |ci-lint-local:'
# A measured red is written down (2026-12-12): a train member owes no stamp, so without this record the push gate could
# not tell "not linted" from "linted red", and a red head read in the same call as its push went out.
# Only FAIL lines are a measured red (content review of #1029, 2026-12-12: a stub exiting 3 - a missing tool, NOT
# CHECKED - left a .red, and the gate then held a member push with "fix it" when there was nothing to fix).
fails="$(printf '%s\n' "$out" | grep -aE '^ *FAIL')"
[ -n "$fails" ] && printf '%s\n' "$fails" > "$STAMPS/$head.red"
# The same case said as what it is (2026-12-23): a step that could not run here and no FAIL line is NOT CHECKED, exit 2
# (could not run) - before, it read RED with the line naming the tool left out. What counts is read in ONE place,
# lint_not_checked() in reader-fixtures.sh, for this script and core-merge-lint.sh.
if why="$(lint_not_checked "$rc" "$out")"; then
  [ "$rc" -eq 2 ] && lint_tail "$out"
  echo "core-push-lint: NOT CHECKED ${head:0:7} - no stamp: $why"
  exit 2
fi
# a red without a FAIL line: the lint script itself broke - show its last lines, or the red has no visible cause
[ -n "$fails" ] || lint_tail "$out"
echo "core-push-lint: RED ${head:0:7}"
exit 1
