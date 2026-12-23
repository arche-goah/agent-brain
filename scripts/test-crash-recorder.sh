#!/usr/bin/env bash
# covers: crash-recorder reader-fixtures
# A gate that crashes while a suite runs turns the suite red, whatever the suite says (scripts/crash-recorder.cjs, fixture_one).
# Usage: bash scripts/test-crash-recorder.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
. "$_D/fixture-lib.sh"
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
own="$(grep -naE '(^|[[:space:];])NODE_OPTIONS="' "$_D"/test-*.sh | grep -avF 'NODE_OPTIONS="${NODE_OPTIONS:+')"
[ -z "$own" ] && ok "no suite replaces NODE_OPTIONS, the recorder stays loaded" || bad "NODE_OPTIONS replaced: $own"
[ -z "$(find "$TMP" -name '*.log.crash')" ] && ok "no crash file is left behind" || bad "a crash file is left behind"
# the runner the lints use
mkdir -p "$TMP/logs"
( cd "$R" && . scripts/reader-fixtures.sh && printf 'scripts/test-good.sh\nscripts/test-broken.sh\n' | fixtures_run "$R" "$TMP/logs" )
[ "$(cat "$TMP/logs/.failed")" = scripts/test-broken.sh ] && ok "fixtures_run lists the suite with the crash, and only it" || bad "fixtures_run: $(cat "$TMP/logs/.failed")"
W="$_D/../.github/workflows/ci.yml"
[ ! -f "$W" ] || { grep -q 'fixture_one "\$dir/\$name.log"' "$W" && ok "the CI step runs its suites the same way" || bad "the CI step does not use fixture_one"; }
fixture_end
