#!/usr/bin/env bash
# covers: instrument-watch
#
# Fixture for scripts/instrument-watch.py: an instrument for an unexplained failure is owed while its
# cause stays open (operator order 2026-10-29). Both directions, process list through the fixture seam.
# Usage: bash scripts/test-instrument-watch.sh   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

mkdir -p "$T/b/.claude/rules" "$T/b/docs"
printf '{"ledgers":["docs/ledger.md"]}' > "$T/b/.claude/rules/ledgers.json"
printf '{"instruments":[{"id":"app-exit-watch","match":"app-watch.sh","cause":"app-exit","start":"bash scripts/app-watch.sh (detached)"}]}' \
  > "$T/b/.claude/rules/instruments.json"
ledger() { printf -- '- [%s] **the app quits without a trace**\n  id: app-exit\n  class: todo\n' "$1" > "$T/b/docs/ledger.md"; }
run() { "$PY" "$HERE/instrument-watch.py" --repo "$(native "$T/b")" --ps-output "$(native "$T/ps.txt")"; }

ledger " "; printf 'bash scripts/other.sh\n' > "$T/ps.txt"
out=$(run); grep -q "^!! instrument 'app-exit-watch' is not running, its cause 'app-exit' is still open" <<< "$out" \
  && ok "open cause, instrument not running: reported with its start command" || bad "not running: '$out'"
printf 'bash scripts/app-watch.sh\n' > "$T/ps.txt"
out=$(run); [[ -z "$out" ]] && ok "open cause, instrument running: silent" || bad "running: '$out'"
ledger "x"; printf 'bash scripts/other.sh\n' > "$T/ps.txt"
out=$(run); [[ -z "$out" ]] && ok "cause explained (ticked): the instrument is no longer owed" || bad "ticked: '$out'"
# the field form on the entry line itself (2026-11-10, ledger-fields.json): the cause is found, not "in no ledger"
printf -- '- [ ] **the app quits without a trace** | id: app-exit | class: todo\n' > "$T/b/docs/ledger.md"; printf 'bash scripts/other.sh\n' > "$T/ps.txt"
out=$(run); grep -q "its cause 'app-exit' is still open" <<< "$out" && ok "an id on the entry line counts (field form)" || bad "field form: '$out'"
printf -- '- [ ] **something else**\n  id: other\n' > "$T/b/docs/ledger.md"
out=$(run); grep -q "its cause 'app-exit' stands in no registered ledger" <<< "$out" && ok "cause in no ledger: stale instrument named" || bad "stale: '$out'"
# weak-checks run 2026-11-29: only a reader of the instrument's log runs - that is not the instrument; an empty
# match would count every process
ledger " "; printf 'tail -f /tmp/logs/app-watch.sh.log\n' > "$T/ps.txt"
out=$(run); grep -q "is not running" <<< "$out" && ok "a process that only names the instrument later (tail -f its log) is not it" || bad "tail counted: '$out'"
# Windows review of #869 (2026-12-08): the program's script is found through the interpreter's options and wrappers,
# wherever it stands on the line; a reader of the instrument's files is never it. Match `app-watch`.
printf '{"instruments":[{"id":"app-exit-watch","match":"app-watch","cause":"app-exit","start":"x"}]}' > "$T/b/.claude/rules/instruments.json"
psform() { # $1 expected running|not, $2 the process line
  printf '%s\n' "$2" > "$T/ps.txt"; out=$(run)
  if [[ "$1" == running ]]; then [[ -z "$out" ]] && ok "running: $2" || bad "should run: $2 -> '$out'"
  else grep -q "is not running" <<< "$out" && ok "not running: $2" || bad "should not run: $2 -> '$out'"; fi
}
psform running '"C:\Program Files\Python311\python.exe" C:\tools\app-watch.py'
psform running 'C:\Python311\python.exe -u C:\tools\app-watch.py'
psform running 'bash -c scripts/app-watch.sh'
psform running 'node -r ./x.cjs scripts/app-watch.js'
psform running 'caffeinate -i bash scripts/app-watch.sh'
psform running '/bin/bash scripts/app-watch.sh'
psform running '/opt/homebrew/bin/python3.12 -X utf8 -m app-watch'
psform running 'nohup env X=1 python3.11 scripts/app-watch.py --interval 5'
psform running './app-watch'
psform running 'bash -e scripts/app-watch.sh'
psform running 'sudo -u op python3 scripts/app-watch.py'
psform running 'pwsh -NoProfile -File C:\tools\app-watch.ps1'
psform not 'python3 -c import app_watch'
psform not 'tail -f /tmp/app-watch.log'
psform not 'less /tmp/logs/app-watch.log'
psform not 'grep -n app-watch scripts/x.sh'
psform not 'python3 scripts/analyse.py /tmp/app-watch.log'
psform not 'bash scripts/other.sh app-watch'
psform not 'node -r ./app-watch-hook.cjs scripts/other.js'
printf '{"instruments":[{"id":"app-exit-watch","match":"","cause":"app-exit","start":"x"}]}' > "$T/b/.claude/rules/instruments.json"
printf 'bash scripts/anything.sh\n' > "$T/ps.txt"
out=$(run); grep -q "names no \`match\`" <<< "$out" && ok "an empty match is named, never green" || bad "empty match: '$out'"
rm -f "$T/b/.claude/rules/instruments.json"
out=$(run); [[ -z "$out" ]] && ok "no instruments declared: silent" || bad "none: '$out'"

(( fail )) && { echo "test-instrument-watch: FAILED"; exit 1; }
echo "test-instrument-watch: all checks passed"
