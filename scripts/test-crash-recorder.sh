#!/usr/bin/env bash
# covers: crash-recorder reader-fixtures
# A gate that crashes while a suite runs turns the suite red, whatever the suite says (scripts/crash-recorder.cjs, fixture_one).
# Usage: bash scripts/test-crash-recorder.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
. "$_D/fixture-lib.sh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
R="$TMP/a tree"; mkdir -p "$R/scripts" "$R/helpers/lib" "$R/other"   # a blank in the path, as a Windows profile name has
cp "$_D/reader-fixtures.sh" "$_D/crash-recorder.cjs" "$R/scripts/"
printf 'JSON.parse("{}");\nmissing(1);\n' > "$R/helpers/broken-gate.cjs"
printf 'require("./gone.cjs");\n' > "$R/helpers/lost-gate.cjs"
printf 'Promise.reject(new Error("later"));\n' > "$R/helpers/late-gate.cjs"
printf 'process.stdout.write("fine");\n' > "$R/helpers/good-gate.cjs"
printf 'throw new Error("probe: crash inside the gate");\n' > "$R/helpers/probed-gate.cjs"
printf 'console.log("no"); process.exit(1);\n' > "$R/helpers/refusing-gate.cjs"
cp "$R/helpers/broken-gate.cjs" "$R/other/crash.cjs"
suite() { # $1 name, $2 program below the tree, $3 exit code of the suite itself
  printf 'out=$(node "%s" 2>/dev/null); [ -z "$out" ] && echo "  OK  allows"\nexit %s\n' "$2" "$3" > "$R/scripts/test-$1.sh"
}
run() { # $1 name: runs the suite through fixture_one; rc and the log
  ( cd "$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/$1.log" bash "scripts/test-$1.sh" ); rc=$?; log="$(cat "$TMP/$1.log")"
}
suite broken helpers/broken-gate.cjs 0; run broken
[ "$rc" = 1 ] && ok "a crash turns a green suite red" || bad "crash: rc $rc: $log"
case "$log" in *"FAIL"*"helpers/broken-gate.cjs: missing is not defined (broken-gate.cjs:2)"*) ok "  ... and names the gate and its line";; *) bad "crash not named: $log";; esac
suite lost helpers/lost-gate.cjs 0; run lost
case "$rc:$log" in 1:*"helpers/lost-gate.cjs: Cannot find module"*) ok "a gate that does not load is a crash";; *) bad "lost module: rc $rc: $log";; esac
suite late helpers/late-gate.cjs 0; run late
[ "$rc" = 1 ] && ok "a rejected promise nobody catches is a crash" || bad "rejection: rc $rc: $log"
suite good helpers/good-gate.cjs 0; run good
[ "$rc" = 0 ] && ok "control: a gate that answers" || bad "good gate: rc $rc: $log"
suite refusing helpers/refusing-gate.cjs 0; run refusing
[ "$rc" = 0 ] && ok "control: a gate that leaves with 1 by itself" || bad "refusing gate: rc $rc: $log"
suite probed helpers/probed-gate.cjs 0; run probed
[ "$rc" = 0 ] && ok "control: a crash the suite throws on purpose (probe:)" || bad "probe: rc $rc: $log"
suite other other/crash.cjs 0; run other
[ "$rc" = 0 ] && ok "control: a crash outside helpers/ of the tree" || bad "outside: rc $rc: $log"
suite red helpers/good-gate.cjs 3; run red
[ "$rc" = 3 ] && ok "control: a red suite keeps its own exit code" || bad "red suite: rc $rc"
# Windows: the tree reached by its 8.3 short name, the gate started relative to it (review of #1285)
short="$(command -v cygpath >/dev/null 2>&1 && cygpath -u "$(cygpath -ms "$R")")"
if [ -n "$short" ] && [ "$short" != "$R" ]; then
  long="$R"; R="$short"; run broken; R="$long"
  [ "$rc" = 1 ] && ok "a crash in a tree reached by its short name" || bad "short name: rc $rc: $log"
else echo "  (no 8.3 short name here: that case runs on Windows)"; fi
# a fixture line of its own keeps the runner's value
own="$(grep -naE '(^|[^A-Z_$])NODE_OPTIONS=|unset [^#]*NODE_OPTIONS|env -u *NODE_OPTIONS' $(find "$_D" -maxdepth 1 -name '*test*.sh') | grep -avE ':[[:space:]]*#|NODE_OPTIONS="?\$\{?NODE_OPTIONS|test-crash-recorder\.sh:')"
[ -z "$own" ] && ok "no suite replaces NODE_OPTIONS, the recorder stays loaded" || bad "NODE_OPTIONS replaced: $own"
[ -z "$(find "$TMP" -name '*.log.crash')" ] && ok "no crash file is left behind" || bad "a crash file is left behind"
# the runner the lints use
mkdir -p "$TMP/logs"
( cd "$R" && . scripts/reader-fixtures.sh && printf 'scripts/test-good.sh\nscripts/test-broken.sh\n' | fixtures_run "$R" "$TMP/logs" )
[ "$(cat "$TMP/logs/.failed")" = scripts/test-broken.sh ] && ok "fixtures_run lists the suite with the crash, and only it" || bad "fixtures_run: $(cat "$TMP/logs/.failed")"
# the brain's copy of the runner on another tree, as the push and merge lints call it: absolute paths, another folder
B="$TMP/brain copy"; mkdir -p "$B/scripts" "$B/helpers"; cp "$R/scripts/reader-fixtures.sh" "$R/scripts/crash-recorder.cjs" "$B/scripts/"
( cd "$TMP" && . "$B/scripts/reader-fixtures.sh" && printf '%s\n' "$R/scripts/test-good.sh" "$R/scripts/test-abs.sh" > "$TMP/list"
  printf 'node "%s" 2>/dev/null; exit 0\n' "$(native "$R/helpers/broken-gate.cjs")" > "$R/scripts/test-abs.sh"
  fixtures_run "$TMP" "$TMP/logs" < "$TMP/list" )
[ "$(cat "$TMP/logs/.failed")" = "$R/scripts/test-abs.sh" ] && ok "a runner out of another tree sees the crash too" || bad "two trees: '$(cat "$TMP/logs/.failed")' $(cat "$TMP/logs/test-abs.sh.log")"
( cd "$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/self.log" node helpers/late-gate.cjs --selftest )
grep -q 'FAIL a gate crashed' "$TMP/self.log" && ok "a word behind the file (--selftest) does not hide the tree" || bad "--selftest: $(cat "$TMP/self.log")"
# the suite changes its folder before the gate runs: a crash path left relative would point into that folder
printf 'cd "%s" && node "%s" 2>/dev/null; exit 0\n' "$TMP/logs" "$(native "$R/helpers/broken-gate.cjs")" > "$R/scripts/test-moves.sh"
( cd "$R" && . scripts/reader-fixtures.sh && fixture_one rel.log bash scripts/test-moves.sh ); rc=$?
[ "$rc" = 1 ] && [ ! -e "$R/rel.log.crash" ] && ok "a relative log path keeps the crash" || bad "relative log: rc $rc"
if command -v cygpath >/dev/null 2>&1; then echo "  (a colon in a file name: that case does not run on Windows)"; else
  ( cd "$R" && . scripts/reader-fixtures.sh && fixture_one a:b.log bash scripts/test-moves.sh ); rc=$?
  [ "$rc" = 1 ] && ok "a relative log path with a colon is no drive path" || bad "colon log: rc $rc"
fi
( cd "$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/arg.log" bash scripts/test-broken.sh "$B/scripts/crash-recorder.cjs" ); rc=$?
[ "$rc" = 1 ] && ok "a file of another tree behind the suite does not move the tree" || bad "trailing file: rc $rc"
( cd "$R" && export CDPATH="$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/cdpath.log" bash scripts/test-broken.sh ); rc=$?
[ "$rc" = 1 ] && grep -q 'helpers/broken-gate.cjs: missing' "$TMP/cdpath.log" && ! grep -q 'note: no helpers/' "$TMP/cdpath.log" \
  && ok "a caller's CDPATH does not hide the tree" || bad "CDPATH: rc $rc: $(cat "$TMP/cdpath.log")"
mkdir -p "$TMP/linked/scripts" "$TMP/bare/scripts"; ln -s "$R/helpers" "$TMP/linked/helpers"   # Git Bash copies instead: a plain folder there
cp "$R/scripts/test-broken.sh" "$TMP/linked/scripts/"; cp "$R/scripts/test-good.sh" "$TMP/bare/scripts/"
( cd "$TMP/linked" && . "$R/scripts/reader-fixtures.sh" && fixture_one "$TMP/linked.log" bash scripts/test-broken.sh ); rc=$?
[ "$rc" = 1 ] && ok "helpers/ as a link is read as the folder it names" || bad "linked helpers: rc $rc"
( cd "$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/bare.log" bash "$TMP/bare/scripts/test-good.sh" ); rc=$?
[ "$rc" = 0 ] && grep -q 'note: no helpers/ in the tree' "$TMP/bare.log" && ok "a tree without helpers/ is said in the log, and stays green" || bad "bare tree: rc $rc: $(cat "$TMP/bare.log")"
grep -q 'note: no helpers/' "$TMP/good.log" && bad "the note stands in a normal run" || ok "control: no such note in a normal run"
mkdir "$TMP/shut.log.crash"   # a folder in its place: not writable for root and on Windows either
( cd "$R" && . scripts/reader-fixtures.sh && fixture_one "$TMP/shut.log" bash scripts/test-good.sh ) 2>/dev/null; rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL the crash file .* cannot be written' "$TMP/shut.log" && ok "a crash file that cannot be written turns the run red" || bad "unwritable crash file: rc $rc"
W="$_D/../.github/workflows/ci.yml"
[ ! -f "$W" ] || { grep -q 'fixture_one "\$dir/\$name.log"' "$W" && ok "the CI step runs its suites the same way" || bad "the CI step does not use fixture_one"; }
fixture_end
