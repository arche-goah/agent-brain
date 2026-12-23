#!/usr/bin/env bash
# Fixture for scripts/ci-lint-local.sh: a synthetic workflow with a passing step, a failing
# step, a step that reads GitHub context, a `run: |` block and a `sudo` line. Both directions:
# a failing step makes the run red and prints its output; all-passing is green; context and
# --skip are listed, never run.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; sed 's/^/       /' "$T/out"; fails=$((fails+1)); }

mkdir -p "$T/repo/.github/workflows"
cat > "$T/repo/.github/workflows/ci.yml" <<'YML'
name: CI
on: [push]
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@abc # v1
      - name: passes
        run: test -f .github/workflows/ci.yml
      - name: block with sudo
        run: |
          sudo apt-get install -y nothing-here
          echo block-ran > marker-block
      - name: reads context
        env:
          BASE: ${{ github.event.before }}
        run: echo "$BASE" > marker-ctx
      - name: reads a secret
        env:
          TOKEN: ${{ secrets.SOMETHING }}
        run: echo "$TOKEN" > marker-secret
      - name: context in the command
        run: echo "${{ github.sha }}" > marker-runctx
      - name: fails on purpose
        run: |
          echo the-failure-text
          exit 3
  other:
    runs-on: ubuntu-latest
    steps:
      - name: reads stdin
        run: cat > stdin-seen
      - name: other passes
        run: echo other > marker-other
  py:
    runs-on: ubuntu-latest
    steps:
      - name: calls python3
        run: python3 -c "open('marker-py', 'w').write('ok')"
      - name: nested bash calls python3
        run: bash -c "python3 -c \"open('marker-py-nested', 'w').write('ok')\""
      - name: a non-bash program calls python3
        run: env python3 -c "open('marker-py-env', 'w').write('ok')"
      - name: needs a missing tool
        run: no-such-tool-xyz --severity=error
  broken:
    runs-on: ubuntu-latest
    steps:
      - name: runs a script whose helper is gone
        run: bash check-helper.sh
  partial:
    runs-on: ubuntu-latest
    steps:
      - name: passes but names what it did not see
        run: echo "   note: 1 untracked file(s) NOT checked — stage them and re-run before trusting this: new.py"
      - name: a test name with the same words is no note
        run: echo "  OK  count mismatch = NOT checked"
  slow:
    runs-on: ubuntu-latest
    steps:
      - name: shellcheck stands in for the slow step
        run: exit 1
      - name: a fast step next to it
        run: echo fast > marker-fast
YML

# A Windows-shaped PATH for the py job: `python3` is a stub that only prints the Store message
# and exits 9009 (OS-17), `python` is the real interpreter.
# Probe by RUNNING, not by `command -v`: on Windows `python3` exists and is the stub (OS-17), and a
# wrapper onto it would leave the tool with no working Python (measured 2026-10-21, Windows instance).
REALPY=""
for c in python3 python; do "$c" -c 'import sys' >/dev/null 2>&1 && REALPY="$(command -v "$c")" && break; done
[ -n "$REALPY" ] || { echo "test-ci-lint-local: no working python3 or python on PATH"; exit 1; }
mkdir -p "$T/winbin"
printf '#!/usr/bin/env bash\necho "Python was not found; run without arguments to install from the Microsoft Store" >&2\nexit 9009\n' >"$T/winbin/python3"
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$REALPY" >"$T/winbin/python"
chmod +x "$T/winbin/python3" "$T/winbin/python"

# ends 127 with "command not found"; the helper is named like a word of the step's own text (`bash check-helper.sh`)
printf '%s\n' 'set -e' 'check "x"' > "$T/repo/check-helper.sh"

run() { CI_LINT_ROOT="$T/repo" bash "$HERE/ci-lint-local.sh" "$@" >"$T/out" 2>&1; }
# A git checkout with an origin/main ref, so the local stand-ins for BASE/HEAD resolve.
git -C "$T/repo" init -q && git -C "$T/repo" -c user.name=t -c user.email=t@t add -A \
  && git -C "$T/repo" -c user.name=t -c user.email=t@t commit -qm init \
  && git -C "$T/repo" update-ref refs/remotes/origin/main HEAD
cat > "$T/repo/.gitignore" <<'IGN'
marker-*
stdin-seen
IGN

echo "ci-lint-local"
run lint; rc=$?
[ "$rc" = 1 ] && ok "a failing step makes the run red (rc 1)" || bad "a failing step makes the run red (rc $rc)"
grep -q "the-failure-text" "$T/out" && ok "the failing step's output is printed" || bad "the failing step's output is printed"
grep -q "OK   lint / passes" "$T/out" && ok "a passing step is OK" || bad "a passing step is OK"
[ -f "$T/repo/marker-block" ] && ok "a run: | block runs, its sudo line dropped" || bad "a run: | block runs, its sudo line dropped"
grep -q "OK   lint / reads context (GitHub context set locally: BASE)" "$T/out" \
  && [ "$(cat "$T/repo/marker-ctx" 2>/dev/null)" = "$(git -C "$T/repo" rev-parse HEAD)" ] \
  && ok "context only in env: runs with the local stand-in (BASE = merge-base with origin/main)" \
  || bad "context only in env: runs with the local stand-in (BASE = merge-base with origin/main)"
grep -q "NOT CHECKED lint / reads a secret (reads GitHub context (TOKEN has no local value))" "$T/out" && [ ! -f "$T/repo/marker-secret" ] \
  && ok "an env variable without a stand-in: the step is named NOT CHECKED, not run" || bad "an env variable without a stand-in: the step is named NOT CHECKED, not run"
grep -q "NOT CHECKED lint / context in the command (reads GitHub context)" "$T/out" && [ ! -f "$T/repo/marker-runctx" ] \
  && ok "context in the command itself is named NOT CHECKED, not run" || bad "context in the command itself is named NOT CHECKED, not run"

rm -f "$T/repo/marker-"*
run --skip "on purpose" --skip "reads a secret" --skip "context in the command" lint; rc=$?
[ "$rc" = 0 ] && ok "--skip leaves the failing step out: green (rc 0)" || bad "--skip leaves the failing step out: green (rc $rc)"
grep -q "SKIP lint / fails on purpose (--skip on purpose)" "$T/out" && ok "--skip is named" || bad "--skip is named"

run other; rc=$?
[ "$rc" = 0 ] && [ -f "$T/repo/marker-other" ] && ok "a named job runs, the others do not" || bad "a named job runs, the others do not"
[ -f "$T/repo/stdin-seen" ] && [ ! -s "$T/repo/stdin-seen" ] && grep -q "OK   other / other passes" "$T/out" \
  && ok "a step that reads stdin gets nothing and the next step still runs" || bad "a step that reads stdin gets nothing and the next step still runs"
grep -q "lint /" "$T/out" && bad "job filter leaked lint steps" || ok "job filter leaks nothing"

PATH="$T/winbin:$PATH" run py; rc=$?
[ -f "$T/repo/marker-py" ] && ok "python3 = Store stub: the step's python3 reaches the working interpreter" \
  || bad "python3 = Store stub: the step's python3 reaches the working interpreter"
[ -f "$T/repo/marker-py-nested" ] && ok "python3 = Store stub: a nested bash in the step gets it too" \
  || bad "python3 = Store stub: a nested bash in the step gets it too"
[ -f "$T/repo/marker-py-env" ] && ok "python3 = Store stub: a non-bash program (env) that starts python3 gets it too" \
  || bad "python3 = Store stub: a non-bash program (env) that starts python3 gets it too"
grep -q "NOT CHECKED py / needs a missing tool (not installed here: no-such-tool-xyz" "$T/out" \
  && ok "a missing tool is named NOT CHECKED with its name, not FAIL" || bad "a missing tool is named NOT CHECKED with its name, not FAIL"
# weak-checks audit 2026-11-29: this used to be rc 0 "all passed" - a step that did not run is not green.
[ "$rc" = 3 ] && ok "a missing tool keeps the run from green (rc 3, not checked)" || bad "a missing tool keeps the run from green (rc $rc, want 3)"
grep -q "NOT checked here" "$T/out" && ! grep -q "all .* step(s) passed" "$T/out" \
  && ok "the summary says NOT checked, never all passed" || bad "the summary says NOT checked, never all passed"
# second read of agent-brain#1218: "command not found" is a missing TOOL only when the step itself calls that name. A
# script the step runs that calls a helper the change removed ends 127 with the same words - a red, as in CI. Told
# apart by the file bash names in front of the message, not by the name being a word of the step's text: here the
# removed helper is `check`, a part of the script's own name.
run broken; rc=$?
[ "$rc" = 1 ] && grep -q "FAIL broken / runs a script whose helper is gone" "$T/out" && ! grep -q "NOT CHECKED broken" "$T/out" \
  && ok "a missing name the step does not call itself is FAIL (rc 1), not NOT CHECKED" \
  || bad "a missing name inside a script the step runs: rc $rc, $(grep -m1 'broken /' "$T/out")"

# A step that passes but says it did NOT check something (2026-10-28: an unstaged new file with
# German words passed here and went red in CI) is shown and keeps the run from reading green.
run partial; rc=$?
grep -q "untracked file(s) NOT checked" "$T/out" && ok "a step's NOT-checked note is printed under its OK" || bad "a step's NOT-checked note is printed under its OK"
[ "$rc" = 1 ] && grep -q "ci-lint-local: 1 step(s) passed but did NOT check everything" "$T/out" && ok "a NOT-checked note makes the run not green (rc 1), a test name with the words does not count" || bad "a NOT-checked note makes the run not green (rc $rc)"
# --commit (2026-11-12): the pre-commit's mode. A step over the commit threshold (COMMIT_SLOW) is listed, not run; the
# rest runs; a NOT-checked note is shown but leaves the run green, since untracked files are normal at commit time.
run --commit slow; rc=$?
[ "$rc" = 0 ] && grep -q "SKIP slow / shellcheck stands in for the slow step (--commit: slower than" "$T/out" && [ -f "$T/repo/marker-fast" ] \
  && ok "--commit leaves the slow step out, named, and runs the fast one" || bad "--commit leaves the slow step out (rc $rc)"
run slow; rc=$?
[ "$rc" = 1 ] && ok "  ... without --commit the same step runs and is red (rc 1)" || bad "without --commit the slow step runs (rc $rc)"
run --commit partial; rc=$?
[ "$rc" = 0 ] && grep -q "untracked file(s) NOT checked" "$T/out" \
  && ok "--commit prints a NOT-checked note and stays green" || bad "--commit and a NOT-checked note (rc $rc)"
rm -f "$T/repo/marker-py"
# BASH_ENV cleared: when this fixture itself runs under ci-lint-local (its fixture-suite step), the
# outer run's prelude would put its own python3 first and the control would not see the stub.
PATH="$T/winbin:$PATH" run --skip nested --skip missing py >/dev/null; CI_LINT_ROOT="$T/repo" BASH_ENV= PATH="$T/winbin:$PATH" bash -c 'python3 -c 1' >/dev/null 2>&1 \
  && bad "control: the planted stub is not a stub" || ok "control: the planted python3 really is a stub outside the tool"

run nosuchjob; rc=$?
[ "$rc" = 2 ] && grep -q "unknown job" "$T/out" && ok "an unknown job is rc 2 and named" || bad "an unknown job is rc 2 and named (rc $rc)"

echo
if [ "$fails" -eq 0 ]; then echo "test-ci-lint-local: all checks passed"; exit 0; fi
echo "test-ci-lint-local: $fails check(s) FAILED"; exit 1
