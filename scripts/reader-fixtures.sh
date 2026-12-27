#!/usr/bin/env bash
# reader-fixtures.sh — sourced: `reader_fixtures <repo-dir> <git diff range…>` prints, one per line and relative to the
# repo, the fixtures a change owes: every changed fixture that still exists, and every fixture whose text names the base
# name of a changed path - its readers. ONE rule for both callers, core-push-lint.sh --fast and core-merge-lint.sh
# (review of agent-brain #684, 2026-11-26, Windows: the two scripts carried two copies that differed in four ways - stem
# vs base name, deletes read or not, docs skipped or not, `*-test.cjs` globbed or not).
#   - The paths of a change are read with --name-status: a deleted file and the OLD name of a rename count too - the
#     readers of a file that is gone are the ones that break most surely (the review's probes e and f).
#   - The match is the base name as a fixed string, not the stem: measured 2026-11-28 over the tree, the stem matched 765
#     more (file, fixture) pairs than the base name, led by plain words (`helpers` 125, `checks` 114, `config` 72,
#     `hooks` 41); the base name found the 15 pairs a stem under 4 characters had to skip (`ci.yml`).
#   - Two readers name no base name and are found by the stem as a whole word (Windows re-review 2026-11-28: the merge
#     lint lost 7 declared pairs, `git_sandbox.py` went from 14 fixtures to 1): a fixture whose `covers:` line lists the
#     stem (the line pre-commit's covers_check and brain-selftest.sh read), and, for a `.py` file, a fixture that imports
#     the module (`import <stem>`, `from <stem> import`).
#   - Docs (.md/.txt, any case) pull no readers: they name everything; their readers are the lint steps.
#   - One hop further: a fixture that names a CALLER of the changed file (a script under scripts/, helpers/ or hooks/
#     whose text names the base name) is a reader too. Measured 2026-12-05 on agent-brain #760: a change to
#     scripts/release-scope.py alone did not pick scripts/release-preflight-test.sh, which runs release-preflight.sh,
#     which runs release-scope.py - the transitive reader this rule named as its limit until then. Price, measured the
#     same day over origin/main (235 fixtures): release-scope.py 1 -> 16 fixtures, leak-scan.py 6 -> 37, stop-echo.cjs
#     1 -> 34, hook-exit.cjs 2 -> 57 - a library many helpers require now runs the fixtures of those helpers.
# Limits, named: a reader that builds the file name at run time, and a reader two hops away (a fixture of a caller of a
# caller) are not found; a base name several files share (hooks.json, settings.json) over-selects.

# Every suite the runner starts puts its stand-ins in front of PATH; a temp folder in drive form (C:/...) splits that entry
# at its colon and the real tool answers (Windows review of #1288). Same line as in fixture-lib.sh, for the suites without it.
case "${TMPDIR:-}" in [A-Za-z]:*) command -v cygpath >/dev/null 2>&1 && TMPDIR="$(cygpath -u "$TMPDIR")" && export TMPDIR;; esac

reader_fixtures() {
  local dir="$1"; shift
  local fx='^scripts/(test-[^/]*\.(sh|py|cjs)|[^/]*-test\.(sh|py|cjs))$' a b f base stem covers
  # fixture<TAB>token for the first `covers:` line of each fixture (`#`, `//` or `"""` before it; a "(...)" note ends it)
  covers="$(cd "$dir" && awk 'FNR == 1 { seen = 0 }
    !seen && match($0, /^[[:space:]]*(#|\/\/|""")?[[:space:]]*covers:/) {
      s = substr($0, RLENGTH + 1); sub(/\(.*/, "", s); n = split(s, t, /[[:space:],]+/)
      for (i = 1; i <= n; i++) if (t[i] != "") print FILENAME "\t" t[i]
      seen = 1 }' scripts/test-*.sh scripts/test-*.py scripts/test-*.cjs \
    scripts/*-test.sh scripts/*-test.py scripts/*-test.cjs 2>/dev/null)"
  git -C "$dir" -c core.quotepath=off diff --name-status -M "$@" | while IFS=$'\t' read -r _ a b; do
    for f in "$a" "$b"; do
      [ -n "$f" ] || continue
      if printf '%s\n' "$f" | grep -aqE "$fx"; then
        [ -f "$dir/$f" ] && printf '%s\n' "$f"
        continue
      fi
      base="${f##*/}"
      case "$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')" in *.md|*.txt) continue ;; esac
      (cd "$dir" && grep -alF -- "$base" scripts/test-*.sh scripts/test-*.py scripts/test-*.cjs \
        scripts/*-test.sh scripts/*-test.py scripts/*-test.cjs 2>/dev/null)
      stem="${base%.*}"
      [ -n "$covers" ] && printf '%s\n' "$covers" | awk -F'\t' -v s="$stem" '$2 == s { print $1 }'
      # one hop: the fixtures of every caller (a non-fixture, non-doc script that names the changed base name)
      (cd "$dir" && grep -rlF -- "$base" scripts helpers hooks 2>/dev/null) | while IFS= read -r c; do
        [ "$c" != "$f" ] || continue
        printf '%s\n' "$c" | grep -aqE "$fx" && continue
        case "$(printf '%s' "$c" | tr '[:upper:]' '[:lower:]')" in *.md|*.txt) continue ;; esac
        cb="${c##*/}"
        (cd "$dir" && grep -alF -- "$cb" scripts/test-*.sh scripts/test-*.py scripts/test-*.cjs \
          scripts/*-test.sh scripts/*-test.py scripts/*-test.cjs 2>/dev/null)
        [ -n "$covers" ] && printf '%s\n' "$covers" | awk -F'\t' -v s="${cb%.*}" '$2 == s { print $1 }'
      done
      case "$base" in
        *.py) printf '%s' "$stem" | grep -aqE '^[A-Za-z_][A-Za-z0-9_]*$' || continue
          # also an inline `python3 -c '...; import <stem>'` in a shell fixture
          (cd "$dir" && grep -alE "(^|[;'\"[:space:]])(import[[:space:]]+([A-Za-z0-9_.]+[[:space:]]*(as[[:space:]]+[A-Za-z0-9_]+[[:space:]]*)?,[[:space:]]*)*${stem}([[:space:],;'\"]|$)|from[[:space:]]+${stem}[[:space:]]+import)" \
            scripts/test-*.sh scripts/test-*.py scripts/test-*.cjs scripts/*-test.sh scripts/*-test.py scripts/*-test.cjs 2>/dev/null) ;;
      esac
    done
  done | sort -u
}

# fixture_jobs: how many fixtures run side by side - CORE_LINT_FIXTURE_JOBS, else the core count capped at 4; 1 = one
# after the other as before. Measured 2026-12-15 on a macOS instance (10 cores): the 76 touched fixtures of one branch
# took 986 s one after the other and 289 s four at a time, no fixture changed its verdict (n=1; Windows not measured).
fixture_jobs() {
  local n="${CORE_LINT_FIXTURE_JOBS:-}"
  if [ -z "$n" ]; then
    n="${NUMBER_OF_PROCESSORS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"
    [ "$n" -gt 4 ] 2>/dev/null && n=4
  fi
  case "$n" in ''|*[!0-9]*|0) n=1 ;; esac
  printf '%s' "$n"
}

# lint_not_checked <exit code of ci-lint-local.sh> <its output>: prints WHY the run is "not checked" and returns 0 - or
# returns 1: a red. ONE reading for both callers (second read of agent-brain#1218: the two scripts had read the same
# result in two ways - the merge lint took the branch with a FAIL line right above it - and both explained every exit 2
# as an unread step list, although bash ends with 2 on a syntax error in the lint script itself).
#   3 = every step that could run passed, one could not run on this machine;
#   2 = not checked ONLY with the lint's own line "could not read the steps of": any other 2 is a broken lint, a red.
# A FAIL line anywhere in the output is a red, whatever the exit code says: the lint that ran is the merged tree's own,
# so its exit code is code the change under test controls.
lint_not_checked() {
  printf '%s\n' "$2" | grep -aqE '^[[:space:]]*FAIL' && return 1
  case "$1" in
    3) printf '%s\n' "$2" | grep -aqE '^[[:space:]]*NOT CHECKED' || return 1   # a 3 that names no step is a broken lint
       echo "a step could not run on this machine (the NOT CHECKED line names the tool to install); nothing failed" ;;
    2) printf '%s\n' "$2" | grep -aq 'ci-lint-local: could not read the steps of' || return 1
       echo "the lint could not read its own steps (the lines above say why); nothing was checked" ;;
    *) return 1 ;;
  esac
}

# lint_tail <output of ci-lint-local.sh>: the last lines the callers' filter does not show - the parser's reason for an
# unread step list, or the error of a lint script that broke. Without them such a run has no visible cause.
lint_tail() {
  printf '%s\n' "$1" | grep -av '^ *$' | grep -avE '^ *(FAIL|NOT CHECKED|OK|SKIP) |ci-lint-local:' | tail -n 5 | sed 's/^/      | /'
}

# fixture_one <log> <command...>: runs ONE suite, its output in <log>, and returns its exit code - or 1 when a gate out of
# helpers/ crashed meanwhile (crash-recorder.cjs says why and what is left out). The CI step and fixtures_run below run
# every suite through it. Not through it: a suite started by hand, brain-selftest.sh, the os-trap checks of the push lint. A
# Python check that crashes is not seen.
# The tree under test is the one the suite's file lies in (the first word behind the interpreter that is a file, not the
# last: a suite can take a file of another tree as its argument): a brain's lint runs the suites of a worktree with its own
# copy of this runner (review of #1285: every crash there counted as outside the tree).
FX_RECORDER="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/crash-recorder.cjs"
fixture_one() {
  local log="$1" rc=0 crash rec tree="" a note="" blind=""; shift
  crash="$log.crash"; rec="$FX_RECORDER"; { : > "$crash"; } 2>/dev/null || blind=1
  case "$crash" in /*|?:[/\\]*) ;; *) crash="$PWD/$crash" ;; esac   # a suite changes its folder
  for a in "${@:2}" "$1"; do [ -f "$a" ] && { tree="$(CDPATH= cd "$(dirname "$a")/.." && pwd)"; break; }; done
  if [ ! -d "$tree/helpers" ]; then
    note="  note: no helpers/ in the tree of this suite (${tree:-no file in the call}); only a crash in the runner's own tree is seen"
    tree="$(dirname "$(dirname "$rec")")"
  fi
  if command -v cygpath >/dev/null 2>&1; then crash="$(cygpath -m "$crash")"; rec="$(cygpath -m "$rec")"; tree="$(cygpath -m "$tree")"; fi   # node reads them
  NODE_OPTIONS="${NODE_OPTIONS:+$NODE_OPTIONS }--require \"$rec\"" GATE_CRASH_LOG="$crash" GATE_CRASH_TREE="$tree" "$@" > "$log" 2>&1 </dev/null || rc=$?
  [ -z "$note" ] || printf '%s\n' "$note" >> "$log"
  if [ -n "$blind" ]; then
    echo "  FAIL the crash file $crash cannot be written: a gate that crashed in this suite would not be seen" >> "$log"
    [ "$rc" != 0 ] || rc=1
  elif [ -s "$crash" ]; then
    { echo "  FAIL a gate crashed while this suite ran; a crash gives no answer, and a suite can read that as 'allow':"; sort -u "$crash" | sed 's/^/       /'; } >> "$log"
    [ "$rc" != 0 ] || rc=1
  fi
  rm -f "$crash"
  return "$rc"
}

# fixtures_run <cwd> <logdir>: runs every fixture path read from stdin (one per line) in <cwd>, fixture_jobs() at a
# time; each output goes to <logdir>/<base name>.log (fixture-counts.py reads them), each failed path is appended to
# <logdir>/.failed. xargs -P, not `wait -n`: macOS ships bash 3.2. A fixture reads no stdin (the serial loop handed it
# the list's pipe).
fixtures_run() {
  : > "$2/.failed"
  local py="${PY:-python3}"
  "$py" -c 'import sys' >/dev/null 2>&1 || py=python   # OS-17: python3 can be the Windows Store stub
  export FX_RECORDER; export -f fixture_one
  grep -av '^$' | tr '\n' '\0' | FX_CWD="$1" FX_LOGS="$2" FX_PY="$py" xargs -0 -P "$(fixture_jobs)" -n 1 bash -c '
    f="$1"; [ -n "$f" ] || exit 0
    cd "$FX_CWD" || { echo "$f" >> "$FX_LOGS/.failed"; exit 0; }
    case "$f" in *.py) set -- "$FX_PY" "$f" ;; *.cjs) set -- node "$f" ;; *) set -- bash "$f" ;; esac
    fixture_one "$FX_LOGS/$(basename "$f").log" "$@" \
      || echo "$f" >> "$FX_LOGS/.failed"
    exit 0' _
}
