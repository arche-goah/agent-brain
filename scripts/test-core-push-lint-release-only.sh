#!/usr/bin/env bash
# covers: core-push-lint
# Fixture for the release-only path of scripts/core-push-lint.sh --fast: a release-only commit on a stamped commit owes
# no touched fixture, but the lint steps (leak scan, lint) still read it - the release text is free text (Windows
# review of #913, G1: inheriting the stamp in the push gate let a secret-shaped token in CHANGELOG.md through).
# Usage: bash scripts/test-core-push-lint-release-only.sh (exit 0 = pass)
set -u
D="$(cd "$(dirname "$0")/.." && pwd)"
S="$D/scripts/core-push-lint.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FIXTURE_ROOT="$D"; . "$D/scripts/fixture-lib.sh"
W="$T/wt"; mkdir -p "$W/scripts" "$W/helpers" "$W/.claude-plugin"
cp "$D/scripts/reader-fixtures.sh" "$W/scripts/"; cp "$D/helpers/release-only.cjs" "$W/helpers/"
# A stand-in lint: the leak scan is a grep for a secret-shaped token in the tree.
printf '%s\n' '#!/usr/bin/env bash' 'if grep -rq "AKI""A[0-9A-Z]" --exclude-dir=.git .; then echo "  FAIL leak"; echo "ci-lint-local: 0 of 1 ok"; exit 1; fi' 'echo "ci-lint-local: 1 of 1 ok"' > "$W/scripts/ci-lint-local.sh"
# A fixture that reads plugin.json: it records each run.
printf '%s\n' '#!/usr/bin/env bash' '# reads .claude-plugin/plugin.json' 'echo ran >> "$FXLOG"' > "$W/scripts/test-x.sh"
printf '{\n  "version": "1.0.0"\n}\n' > "$W/.claude-plugin/plugin.json"; echo "# log" > "$W/CHANGELOG.md"
c() { git -C "$W" -c user.name=t -c user.email=t@t "$@"; }
# The branch is named here, never by the machine's init.defaultBranch: on `main` the lint sees no train member, on
# `master` it does (2026-12-22, #1183: 10/10 on a Mac, 9/10 in the CI).
git -C "$W" init -q; git -C "$W" checkout -q -b fix/work; git -C "$W" add -A; c commit -qm base
export FXLOG="$T/fx" CORE_PUSH_LINT_STAMPS="$T/stamps" CORE_PUSH_LINT_LOCK="$T/stamps/.lock" CORE_PUSH_LINT_NAMES="$T/none.json"
export CORE_PUSH_LINT_GH=false   # no real GitHub call from a fixture; cases 7-10 put a stand-in here
mkdir -p "$T/stamps"; : > "$T/stamps/$(git -C "$W" rev-parse HEAD).fast.ok"
bump() { printf '{\n  "version": "%s"\n}\n' "$1" > "$W/.claude-plugin/plugin.json"; printf '\n## %s\n' "$1" >> "$W/CHANGELOG.md"; c commit -qam "release $1"; }
# 1 release-only on the stamped base: green, no fixture run
bump 1.0.1; : > "$FXLOG"
bash "$S" --fast "$W" > "$T/o1" 2>&1; r=$?
[ "$r" -eq 0 ] && grep -q "touched fixtures inherited" "$T/o1" && [ ! -s "$FXLOG" ] && ok "release-only on a stamped base: green, touched fixtures inherited" || bad "release-only: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o1")"
# 2 release-only with a secret-shaped token in the changelog, still on a stamped ancestor: red (the lint read it)
printf 'key %s\n' "AKI""AIOSFODNN7EXAMPLE" >> "$W/CHANGELOG.md"; c commit -qam "release text with a token"
bash "$S" --fast "$W" > "$T/o2" 2>&1; r=$?
[ "$r" -eq 1 ] && ok "a token in the release text: red, the leak scan still runs" || bad "token passed: rc=$r $(cat "$T/o2")"
# 3 control: a release-only commit with no stamped ancestor runs its touched fixtures
W2="$T/wt2"; cp -R "$W" "$W2"; git -C "$W2" reset -q --hard HEAD~2; rm -f "$T"/stamps/*.ok; W="$W2"; : > "$FXLOG"
bump 1.0.2
bash "$S" --fast "$W" > "$T/o3" 2>&1; r=$?
[ "$r" -eq 0 ] && [ -s "$FXLOG" ] && ! grep -q "inherited" "$T/o3" && ok "no stamped ancestor: the touched fixtures run (control)" || bad "control: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o3")"
# 4 the pushed tree never judges itself (Windows review of #913, G3): a commit that rewrites its own release-only.cjs to
# say yes, plus code, inherits nothing - the reader comes from the core running the lint
: > "$T/stamps/$(git -C "$W" rev-parse HEAD).fast.ok"
printf '%s\n' 'process.exit(0);' > "$W/helpers/release-only.cjs"; echo 'x' > "$W/helpers/code.cjs"; git -C "$W" add -A; c commit -qm "rewrite the reader"
bash "$S" --fast "$W" > "$T/o4" 2>&1; r=$?
[ "$r" -eq 0 ] && ! grep -q "inherited" "$T/o4" && ok "a commit rewriting its own reader inherits nothing" || bad "self-judging reader: rc=$r $(cat "$T/o4")"
# 5 a branch for train/next owes the fixtures of its own change only (2026-12-10): train/next changed plugin.json beyond
# main, the branch on top changes a doc - no touched fixture; control: with only main known, the train/next change counts
W3="$T/wt3"; mkdir -p "$W3"; cp -R "$W2/." "$W3/"; W="$W3"; rm -f "$T"/stamps/*.ok
git -C "$W" update-ref refs/remotes/origin/main HEAD
bump 1.0.3; git -C "$W" update-ref refs/remotes/origin/train/next HEAD
echo "doc" > "$W/notes.md"; git -C "$W" add notes.md; c commit -qm "doc only"
: > "$FXLOG"; bash "$S" --fast --member "$W" > "$T/o5" 2>&1; r=$?
[ "$r" -eq 0 ] && [ ! -s "$FXLOG" ] && ok "train/next branch: only its own change owes fixtures (none here)" || bad "train/next base: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o5")"
git -C "$W" update-ref -d refs/remotes/origin/train/next; rm -f "$T"/stamps/*.ok; : > "$FXLOG"
bash "$S" --fast "$W" > "$T/o6" 2>&1; r=$?
[ "$r" -eq 0 ] && [ -s "$FXLOG" ] && ok "control: with only main known, the train/next change owes its fixture" || bad "main-base control: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o6")"
# 7-10 (2026-12-15) no local stamp, but a green full CI run of the base on all three OS: inherited like a stamp.
# A stand-in gh answers `run list` with run 42 for $GH_GREEN and `run view` with $GH_JOBS green portability jobs.
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$GHLOG"' \
  'case "$*" in "run list"*"--commit $GH_GREEN"*) echo 42 ;; "run view 42"*) echo "$GH_JOBS" ;; esac' > "$T/gh"; chmod +x "$T/gh"
export CORE_PUSH_LINT_GH="$T/gh" GHLOG="$T/ghlog"
rm -f "$T"/stamps/*.ok; GH_GREEN="$(git -C "$W" rev-parse HEAD)"; export GH_GREEN
bump 1.0.4; : > "$FXLOG"; : > "$GHLOG"
GH_JOBS=3 bash "$S" --fast "$W" > "$T/o7" 2>&1; r=$?
[ "$r" -eq 0 ] && grep -q "green full CI run (42, three OS)" "$T/o7" && [ ! -s "$FXLOG" ] \
  && ok "release-only on a base with a green full CI run (three OS): fixtures inherited" || bad "green run: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o7")"
rm -f "$T"/stamps/*.ok; : > "$FXLOG"
GH_JOBS=2 bash "$S" --fast "$W" > "$T/o8" 2>&1; r=$?
[ -s "$FXLOG" ] && ! grep -q "inherited" "$T/o8" && ok "control: two of three portability jobs green - the fixtures run" || bad "two OS: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o8")"
rm -f "$T"/stamps/*.ok; : > "$FXLOG"
GH_GREEN=none GH_JOBS=3 bash "$S" --fast "$W" > "$T/o9" 2>&1; r=$?
[ -s "$FXLOG" ] && ! grep -q "inherited" "$T/o9" && ok "control: no green full run of the base - the fixtures run" || bad "no run: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o9")"
rm -f "$T"/stamps/*.ok; : > "$GHLOG"
echo 'x' > "$W/helpers/code2.cjs"; git -C "$W" add -A; c commit -qm "code"
GH_JOBS=3 bash "$S" --fast "$W" > "$T/o10" 2>&1
[ ! -s "$GHLOG" ] && ! grep -q "inherited" "$T/o10" && ok "a commit that is not release-only asks GitHub nothing" || bad "gh asked: $(cat "$GHLOG")"
# 11-14 (2027-01-02, #1365) a correction on a green commit of the branch owes the fixtures of the correction only
export CORE_PUSH_LINT_GH=false; rm -f "$T"/stamps/*.ok; git -C "$W" update-ref refs/remotes/origin/main HEAD
printf '{\n  "version": "1.0.5",\n  "x": 1\n}\n' > "$W/.claude-plugin/plugin.json"; c commit -qam "code the fixture reads"; A="$(git -C "$W" rev-parse HEAD)"
: > "$FXLOG"; bash "$S" --fast "$W" > "$T/o11" 2>&1; r=$?
[ "$r" -eq 0 ] && [ -s "$FXLOG" ] && [ -f "$T/stamps/$A.fast.ok" ] && ok "the first run of the branch owes its fixture" || bad "first run: rc=$r $(cat "$T/o11")"
echo 'y' > "$W/helpers/code2.cjs"; c commit -qam "a correction elsewhere"
: > "$FXLOG"; bash "$S" --fast "$W" > "$T/o12" 2>&1; r=$?
[ "$r" -eq 0 ] && [ ! -s "$FXLOG" ] && grep -q "since ${A:0:7}, green itself" "$T/o12" && ok "a correction no fixture reads: none runs again" || bad "correction: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o12")"
printf '{\n  "version": "1.0.5",\n  "x": 2\n}\n' > "$W/.claude-plugin/plugin.json"; c commit -qam "a correction the fixture reads"
: > "$FXLOG"; bash "$S" --fast "$W" > "$T/o13" 2>&1; r=$?
[ "$r" -eq 0 ] && [ -s "$FXLOG" ] && ok "a correction the fixture reads: it runs" || bad "read correction: rc=$r $(cat "$T/o13")"
rm -f "$T"/stamps/*.ok; : > "$T/stamps/$A.red"; echo 'z' > "$W/helpers/code2.cjs"; c commit -qam "a correction on a red commit"
: > "$FXLOG"; bash "$S" --fast "$W" > "$T/o14" 2>&1; r=$?
[ "$r" -eq 0 ] && [ -s "$FXLOG" ] && ok "control: no green commit below, the whole change owes" || bad "red below: rc=$r fx=$(wc -l < "$FXLOG") $(cat "$T/o14")"
# a green commit of the base (main itself) is no start: the change of the branch counts from the base as before
: > "$T/stamps/$(git -C "$W" rev-parse refs/remotes/origin/main).fast.ok"; rm -f "$T/stamps/$(git -C "$W" rev-parse HEAD)".*
: > "$FXLOG"; bash "$S" --fast "$W" > "$T/o15" 2>&1
[ -s "$FXLOG" ] && ! grep -q "green itself" "$T/o15" && ok "control: a stamp at the base changes nothing" || bad "base stamp: $(cat "$T/o15")"
fixture_end
