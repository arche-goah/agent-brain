#!/usr/bin/env bash
# Fixture for scripts/reader-fixtures.sh — which fixtures a change owes (core-push-lint.sh --fast and core-merge-lint.sh
# share the rule). One throwaway repo under a path with a space, one commit per case.
# Usage: bash scripts/test-reader-fixtures.sh   (exit 0 = all cases pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# The subject must load and define its function: a sourced file that exits (a stub, a broken copy) would otherwise end
# THIS shell with its exit code - the mutation probe of train/2026-12-06-1253 kept this suite green with
# reader-fixtures.sh stubbed. A subshell loads it first and says LOADED only when the function is there.
if [ "$( ( . "$ROOT/scripts/reader-fixtures.sh" >/dev/null 2>&1; type reader_fixtures >/dev/null 2>&1 && echo LOADED ) )" != LOADED ]; then
  echo "  FAIL scripts/reader-fixtures.sh does not load or defines no reader_fixtures"; exit 1
fi
. "$ROOT/scripts/reader-fixtures.sh"
. "$ROOT/scripts/git-sandbox.sh"   # the host's global hooksPath must not judge the probe commits
T="$(mktemp -d)"
# shellcheck disable=SC2064  # expand now: the paths are fixed
trap "rm -rf \"$T\"; ${GIT_CONFIG_GLOBAL:+rm -f \"$GIT_CONFIG_GLOBAL\"}" EXIT
R="$T/probe repo"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
g() { git -C "$R" -c commit.gpgsign=false "$@" >/dev/null 2>&1; }

mkdir -p "$R/scripts" "$R/hooks"
g init -q
echo '{}' > "$R/hooks/hooks.json"
echo 'x' > "$R/scripts/gone.sh"
echo 'x' > "$R/scripts/old-name.py"
echo 'x' > "$R/hooks/my file.json"
echo 'x' > "$R/README.md"
echo 'x' > "$R/notes.MD"
echo 'cat hooks/hooks.json'     > "$R/scripts/test-hooks.sh"
echo 'bash scripts/gone.sh'     > "$R/scripts/test-gone.sh"
echo 'python3 old-name.py'      > "$R/scripts/old-reader-test.py"
echo 'cat "hooks/my file.json"' > "$R/scripts/test-space.cjs"
echo 'grep x README.md notes.MD' > "$R/scripts/test-docs.sh"
echo 'echo nothing'             > "$R/scripts/test-self.sh"
mkdir -p "$R/helpers"
echo 'x' > "$R/helpers/stop-echo.cjs"
echo 'x' > "$R/scripts/git_sandbox.py"
printf '#!/usr/bin/env bash\n# covers: stop-dispatcher stop-echo\nnode helpers/stop-dispatcher.cjs\n' > "$R/scripts/test-stop-dispatcher.sh"
printf '# covers: stop-echo-not (a longer word is no match)\n' > "$R/scripts/test-near-word.sh"
printf 'import os, git_sandbox as gs\n' > "$R/scripts/importer-test.py"
printf 'from git_sandbox import sandbox\n' > "$R/scripts/test-from-import.py"
printf 'import git_sandboxes\n' > "$R/scripts/test-other-module.py"
printf "K=\"\$(\$PY -c 'import sys; import git_sandbox as g; print(1)')\"\n" > "$R/scripts/test-inline-import.sh"
# one hop (2026-12-05, #760): release-scope.py is run by release-preflight.sh, whose fixture never names release-scope.py
echo 'x' > "$R/scripts/scope-lib.py"
echo 'python3 scripts/scope-lib.py check' > "$R/scripts/preflight-run.sh"
echo 'bash scripts/preflight-run.sh' > "$R/scripts/test-preflight-run.sh"
echo 'scope-lib.py is documented here' > "$R/helpers/NOTES.md"
echo 'other' > "$R/scripts/unrelated.sh"
echo 'bash scripts/unrelated.sh' > "$R/scripts/test-unrelated.sh"
g add -A; g commit -qm base

# $1 name, $2 expected selection (space-separated, sorted)
check() {
  local got
  got="$(reader_fixtures "$R" HEAD~1 HEAD | tr '\n' ' ' | sed 's/ $//')"
  if [ "$got" = "$2" ]; then ok "$1"; else bad "$1: got '$got', want '$2'"; fi
}

echo '{"a":1}' > "$R/hooks/hooks.json"; g commit -qam c1
check changed-reader 'scripts/test-hooks.sh'
g rm -q scripts/gone.sh; g commit -qm c2
check deleted-file-pulls-reader 'scripts/test-gone.sh'
g mv scripts/old-name.py scripts/new-name.py; g commit -qm c3
check renamed-old-name-pulls-reader 'scripts/old-reader-test.py'
echo y > "$R/hooks/my file.json"; g commit -qam c4
check space-in-name 'scripts/test-space.cjs'
echo y > "$R/README.md"; echo y > "$R/notes.MD"; g commit -qam c5
check docs-any-case-pull-nothing ''
echo 'echo changed' > "$R/scripts/test-self.sh"; g commit -qam c6
check changed-fixture-runs-itself 'scripts/test-self.sh'
g rm -q scripts/test-self.sh; g commit -qm c7
check deleted-fixture-not-run ''
# Windows re-review 2026-11-28: a reader DECLARED in a `# covers:` line, or a Python fixture that IMPORTS the module,
# names no base name - the stem match of the old merge lint had them
echo y > "$R/helpers/stop-echo.cjs"; g commit -qam c8
check covers-line-pulls-reader 'scripts/test-stop-dispatcher.sh'
echo y > "$R/scripts/git_sandbox.py"; g commit -qam c9
check python-import-pulls-reader 'scripts/importer-test.py scripts/test-from-import.py scripts/test-inline-import.sh'
# the caller's fixture comes along; a doc naming the file and an unrelated fixture do not
echo y > "$R/scripts/scope-lib.py"; g commit -qam c10
check caller-fixture-one-hop 'scripts/test-preflight-run.sh'

# fixtures_run (2026-12-15): side by side, a log per fixture, the failed ones named, no stdin for a fixture.
F="$T/fx dir"; L="$T/logs"; mkdir -p "$F" "$L"
for i in 1 2 3; do printf 'sleep 2; echo ran %s\n' "$i" > "$F/test-s$i.sh"; done
printf 'echo red; exit 1\n' > "$F/test-red.sh"
printf 'if read -r x; then echo "read stdin: $x"; exit 1; fi; echo no stdin\n' > "$F/test-stdin.sh"
list() { printf '%s\n' test-s1.sh test-s2.sh test-s3.sh test-red.sh test-stdin.sh; }
s=$(date +%s); list | CORE_LINT_FIXTURE_JOBS=4 fixtures_run "$F" "$L"; e=$(( $(date +%s) - s ))
[ "$e" -lt 5 ] && ok "fixtures_run: three 2 s fixtures four at a time end in under 5 s ($e s)" || bad "four at a time took $e s"
[ "$(cat "$L/.failed")" = "test-red.sh" ] && ok "fixtures_run: only the red fixture is named failed" || bad "failed: $(cat "$L/.failed")"
grep -q "ran 2" "$L/test-s2.sh.log" && grep -q red "$L/test-red.sh.log" && ok "fixtures_run: one log per fixture, named <base>.log" || bad "logs: $(ls "$L")"
grep -q "no stdin" "$L/test-stdin.sh.log" && ok "fixtures_run: a fixture reads no stdin" || bad "stdin: $(cat "$L/test-stdin.sh.log")"
s=$(date +%s); list | CORE_LINT_FIXTURE_JOBS=1 fixtures_run "$F" "$L"; e=$(( $(date +%s) - s ))
[ "$e" -ge 6 ] && ok "fixtures_run: CORE_LINT_FIXTURE_JOBS=1 runs them one after the other ($e s)" || bad "jobs=1 took $e s"
: | fixtures_run "$F" "$L"
[ ! -s "$L/.failed" ] && ok "fixtures_run: an empty list runs nothing and fails nothing" || bad "empty list: $(cat "$L/.failed")"
[ "$(CORE_LINT_FIXTURE_JOBS=x fixture_jobs)" = 1 ] && [ "$(CORE_LINT_FIXTURE_JOBS=3 fixture_jobs)" = 3 ] \
  && ok "fixture_jobs: a bad value is 1, a number is kept" || bad "fixture_jobs"

if [ "$fail" -eq 0 ]; then echo "reader-fixtures fixtures: ALL passed"; exit 0; fi
echo "reader-fixtures fixtures: FAILED"; exit 1
