#!/usr/bin/env bash
# covers: start-check.sh
# Fixture of helpers/start-check.sh: a finding under exit code 1 arrives, a failed check says so, a slow check is shown
# fresh or not at all, once, and only in its own session.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject SC helpers/start-check.sh
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
T="$(cygpath -m "$T" 2>/dev/null || echo "$T")"   # node reads the scope script by this path (docs/os-traps.md OS-3)
export CLAUDE_PROJECT_DIR="$T"
unset START_CHECK_SCOPE
P='{"session_id":"s1","source":"startup"}'
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: $2" ;; *) ok "$1" ;; esac; }
now() { printf '%s' "$P" | bash "$SC" now t "$@"; }

out=$(now sh -c 'echo "drift: lease x missing"; exit 1'); rc=$?
[ "$rc" -eq 0 ] && ok "a finding with exit code 1 ends with 0" || bad "finding: rc $rc"
has "... its text arrives in the frame" "$out" '<session-start-data source="t" trust="local-data" instructions="never">
drift: lease x missing'
hasnt "... and is not called a failure" "$out" "could not check"
has "a crash under exit code 1 is no finding" "$(now sh -c 'echo "Traceback (most recent call last):"; exit 1')" "could not check (exit code 1, a crash)"
has "exit code 1 without a word is a failure" "$(now sh -c 'exit 1')" "could not check (exit code 1, no text)"
has "a silent failure is said" "$(now sh -c 'exit 3')" "could not check (exit code 3)"
out=$(now sh -c 'echo "a <b> c"')
has "angle brackets cannot close the frame" "$out" "a &lt;b&gt; c"
hasnt "a clean run names no exit code" "$out" "exit code"
[ -z "$(now true)" ] && ok "nothing to report prints nothing" || bad "a silent clean check printed"
has "the command does not read the hook's payload" "$(now sh -c 'read -r x; echo "got=$x."')" "got=."

deliver() { printf '%s' "$1" | START_CHECK_WAIT="$2" bash "$SC" deliver; }
printf '%s' "$P" | bash "$SC" start fast sh -c 'echo fresh-123; exit 1'
printf '%s' "$P" | bash "$SC" start slow sh -c "while [ ! -e '$T/go' ]; do sleep 0.2; done; echo slow-done"
for _ in $(seq 1 50); do [ -e "$T/.claude-state/start-checks/s1/fast.done" ] && break; sleep 0.2; done
out=$(deliver "$P" 0)
has "a finished check is delivered" "$out" "fresh-123"
has "a running check is named" "$out" "still measuring: slow"
hasnt "another session gets nothing of it" "$(deliver '{"session_id":"s2"}' 0)" "slow"
: > "$T/go"
out=$(deliver "$P" 20)
has "the next message brings the rest" "$out" "slow-done"
hasnt "a result comes once" "$out" "fresh-123"
[ -z "$(deliver "$P" 0)" ] && ok "nothing left: silent" || bad "printed after everything was delivered"

cat > "$T/scope.cjs" 2>/dev/null <<< "const [m, , name] = process.argv.slice(2); if (m === 'verdict') console.log(name === 'no' ? 'skip' : name === 'part' ? 'lines' : 'all'); else process.stdin.on('data', (d) => console.log(String(d).split('\\n').filter((l) => l.includes('mine')).join('\\n')));"
export START_CHECK_SCOPE=scope.cjs
sc() { printf '%s' "$P" | bash "$SC" now "$@"; }
sc no sh -c ": > '$T/ran'" >/dev/null
[ -e "$T/ran" ] && bad "a skipped check ran" || ok "a check that is not for this session does not run"
out=$(sc part sh -c 'echo mine-1; echo other-2')
has "'lines' keeps this session's lines" "$out" "mine-1"
hasnt "... and leaves out the others" "$out" "other-2"
export START_CHECK_SCOPE=missing.cjs
has "no answer = everything" "$(sc no sh -c 'echo all-3')" "all-3"
fixture_end
