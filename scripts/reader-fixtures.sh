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
