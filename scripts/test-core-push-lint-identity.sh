#!/usr/bin/env bash
# Fixture: core-push-lint.sh refuses a commit whose author carries a watch-listed name, before the long lint;
# a commit under the neutral identity passes that step (and then meets the lint, which this fixture stubs).
# Why (2026-11-04): two core PRs from a fresh scratch clone went red in the CI step "leak scan (commits)" — the
# clone committed under the global git identity; the local scan had no watch list and said 0 findings.
# Ported 2026-11-17 from the instance where the script ran as an alpha (the script came with #565, its fixture did not).
# Usage: bash scripts/test-core-push-lint-identity.sh   (exit 0 = both cases pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
# a fake core repo: origin/main + one commit; leak-scan.py and a stub ci-lint-local.sh copied from the real core
mkdir -p "$T/repo/scripts" "$T/stamps"
cp "$HERE/leak-scan.py" "$T/repo/scripts/leak-scan.py"
printf '#!/usr/bin/env bash\necho "ci-lint-local: all 0 step(s) passed (stub)"\n' > "$T/repo/scripts/ci-lint-local.sh"
git -C "$T/repo" init -q -b main
git -C "$T/repo" -c user.name=arche-goah -c user.email=151987871+arche-goah@users.noreply.github.com add -A
git -C "$T/repo" -c user.name=arche-goah -c user.email=151987871+arche-goah@users.noreply.github.com commit -q -m "base"
git -C "$T/repo" update-ref refs/remotes/origin/main HEAD
printf '{"names": ["Watched Person"], "instances": []}\n' > "$T/names.json"
run() { # name, author name, expect RED|GREEN, [stub body of ci-lint-local.sh for this case]
  git -C "$T/repo" reset -q --hard refs/remotes/origin/main      # each case: one commit on top of origin/main
  [ -n "${4:-}" ] && printf '#!/usr/bin/env bash\n%s\n' "$4" > "$T/repo/scripts/ci-lint-local.sh"
  echo "$1" >> "$T/repo/file.txt"                                # a commit of its own per case (no stamp reused)
  git -C "$T/repo" -c "user.name=$2" -c user.email=151987871+arche-goah@users.noreply.github.com add -A
  git -C "$T/repo" -c "user.name=$2" -c user.email=151987871+arche-goah@users.noreply.github.com commit -q -m "change"
  local out; out="$(CORE_PUSH_LINT_STAMPS="$T/stamps" CORE_PUSH_LINT_LOCK="$T/stamps/.lock" CORE_PUSH_LINT_NAMES="$T/names.json" bash "$HERE/core-push-lint.sh" --fast "$T/repo" 2>&1)"
  LAST_OUT="$out"
  case "$out" in *"core-push-lint: $3"*) echo "  OK  $1";; *) echo "  FAIL $1 (got: ${out:0:200})"; fail=1;; esac
}
run "author carries a watch-listed name -> RED before the lint" "Watched Person" RED
# 2026-12-12: a red head is written down, so the push gate can hold a train member that was measured red
[ -f "$T/stamps/$(git -C "$T/repo" rev-parse HEAD).red" ] && echo "  OK  the red head leaves <sha>.red for the push gate" \
  || { echo "  FAIL the red head left no <sha>.red"; fail=1; }
run "neutral identity -> passes the commit scan (stub lint GREEN)" "arche-goah" GREEN
# content review of #1029: only FAIL lines leave .red - a lint that could not check (exit 3, NOT CHECKED) or a red
# without FAIL lines leaves none, so the push gate does not hold a member push for something nobody can fix
noredcase() { # name, stub body, [the verdict word, default RED]
  run "$1" "arche-goah" "${3:-RED}" "$2"
  [ ! -f "$T/stamps/$(git -C "$T/repo" rev-parse HEAD).red" ] && echo "  OK  $1: no .red" \
    || { echo "  FAIL $1: left a .red"; fail=1; }
}
# 2026-12-23: a step that could not run here is said as NOT CHECKED, with the line that names the tool - it read RED,
# and that line was left out (a Windows machine without shellcheck; 16 steps had passed)
noredcase "a lint that could not check (exit 3) is NOT CHECKED, not RED" \
  'echo "  NOT CHECKED shellcheck / shellcheck (not installed here: shellcheck)"; echo "ci-lint-local: 1 step NOT CHECKED (tool missing)"; exit 3' "NOT CHECKED"
case "$LAST_OUT" in *"not installed here: shellcheck"*) echo "  OK  ... and the line that names the missing tool is printed";;
  *) echo "  FAIL the NOT CHECKED line is not printed (got: ${LAST_OUT:0:200})"; fail=1;; esac
case "$LAST_OUT" in *"core-push-lint: RED"*) echo "  FAIL a run that could not check still says RED"; fail=1;; *) echo "  OK  ... and nothing says RED";; esac
# review of #1218: the lint's exit 2 (its step list could not be read) is the same class
noredcase "a lint that could not read its steps (exit 2) is NOT CHECKED, not RED" \
  'echo "ci-lint-local: could not read the steps of .github/workflows/ci.yml"; exit 2' "NOT CHECKED"
case "$LAST_OUT" in *"could not read the steps of"*"could not read its own steps"*) echo "  OK  ... and the lint's own line and the reason are printed";;
  *) echo "  FAIL the reason is not printed (got: ${LAST_OUT:0:200})"; fail=1;; esac
# second read of #1218: a real red must not read as "not checked" - a FAIL line beats exit 3, and bash's own exit 2 on a
# syntax error in the lint script is a broken lint, shown with its error
run "exit 3 with a FAIL line is RED" "arche-goah" RED 'echo "  FAIL lint / a real failure"; echo "ci-lint-local: 1 of 2 step(s) FAILED"; exit 3'
[ -f "$T/stamps/$(git -C "$T/repo" rev-parse HEAD).red" ] && echo "  OK  ... and it leaves .red" || { echo "  FAIL exit 3 with a FAIL line left no .red"; fail=1; }
noredcase "a syntax error in the lint script (bash exit 2) is RED" 'echo "  OK   lint / a step"
if then fi'
case "$LAST_OUT" in *"syntax error"*) echo "  OK  ... and its error is shown";; *) echo "  FAIL the syntax error is not shown (got: ${LAST_OUT:0:200})"; fail=1;; esac
case "$LAST_OUT" in *"core-push-lint: NOT CHECKED"*) echo "  FAIL a broken lint script reads as NOT CHECKED"; fail=1;; *) echo "  OK  ... and nothing says NOT CHECKED";; esac
# second read of the fix: a 3 that names no step it could not check is a broken lint, a red
noredcase "exit 3 without a NOT CHECKED line is RED" 'echo "ci-lint-local: 1 step(s) passed, 1 NOT checked here"; exit 3'
noredcase "a red without FAIL lines" 'echo "ci-lint-local: aborted"; exit 1'
run "a red with a FAIL line" "arche-goah" RED 'echo "  FAIL lint / something"; echo "ci-lint-local: 1 of 1 step(s) FAILED"; exit 1'
[ -f "$T/stamps/$(git -C "$T/repo" rev-parse HEAD).red" ] && echo "  OK  a red with a FAIL line leaves .red" \
  || { echo "  FAIL a red with a FAIL line left no .red"; fail=1; }
[ "$fail" = 0 ] && echo "core-push-lint-identity: all cases pass" || { echo "core-push-lint-identity: FAILURES"; exit 1; }
