#!/usr/bin/env bash
# covers: open-end-check, session-bootup
# Fixture: scripts/open-end-check.py names an open end whose `· check:` passes as DONE, stays silent for one that still
# holds and for one without a check, names a check off the allow list as not checkable, and ignores ends older than
# --days. Runs the REAL script on a throwaway brain folder.
# Usage: bash scripts/test-open-end-check.sh   (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/fixture-lib.sh"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/docs/maintenance"
: > "$T/done-marker"
cat > "$T/docs/maintenance/session-log.md" <<'LOG'
- 2026-12-01 08:00:00 | main | close
  open end: ancient restart · check: test -f done-marker
- 2026-12-11 07:46:33 | main | close
  open end: restart for plugin 2.1.13 (operator) · check: test -f done-marker
  open end: device sync still owed · check: test -f never-there
  open end: arche-goah/agent-brain #981 — CI and review
  open end: writes a file · check: touch x
LOG
out=$("$PY" "$HERE/open-end-check.py" --root "$(native "$T")" --today 2026-12-11)
rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc"
case "$out" in *"DONE by its check"*"restart for plugin 2.1.13"*) ok "passing check: named DONE";; *) bad "passing check not named: '$out'";; esac
case "$out" in *"device sync still owed"*) bad "end that still holds printed: '$out'";; *) ok "end that still holds: silent";; esac
case "$out" in *"#981"*) bad "end without a check printed: '$out'";; *) ok "end without a check: silent";; esac
case "$out" in *"not checkable"*"writes a file"*) ok "writing check: not checkable";; *) bad "writing check not named: '$out'";; esac
[ -e "$T/x" ] && bad "writing check ran" || ok "writing check did not run"
case "$out" in *"ancient restart"*) bad "end older than --days printed";; *) ok "end older than --days: ignored";; esac
# audit-audit 2026-12-14 AA-22: done ends share one line (19 lines, 2.7 KB of the start report before)
printf '%s\n' "  open end: second done end · check: test -f done-marker" >> "$T/docs/maintenance/session-log.md"
out=$("$PY" "$HERE/open-end-check.py" --root "$(native "$T")" --today 2026-12-11)
[ "$(grep -c "DONE by its check" <<<"$out")" = 1 ] && case "$out" in *"restart for plugin 2.1.13"*"second done end"*) true;; *) false;; esac \
  && ok "two done ends: one line naming both" || bad "done ends not on one line: '$out'"
# release review 2.1.14 (#982): a total budget - an exhausted one runs no further check and says how many were left
out=$("$PY" "$HERE/open-end-check.py" --root "$(native "$T")" --today 2026-12-11 --budget 0); rc=$?
[ "$rc" -eq 0 ] && ok "budget 0: exit 0" || bad "budget 0: exit $rc"
case "$out" in *"stopped after the 0 s budget"*"not checked"*) ok "exhausted budget: said, with the count";; *) bad "exhausted budget not said: '$out'";; esac
case "$out" in *"DONE by its check"*) bad "a check ran after the budget: '$out'";; *) ok "exhausted budget: no check ran";; esac
# the REAL wiring in helpers/session-bootup.sh, cut out and run with the bootup's own variables
sed -n '/^# Open ends of recent closes/,/^fi$/p' "$HERE/../helpers/session-bootup.sh" > "$T/block.sh"
if [ -s "$T/block.sh" ]; then
  printf '%s\n' "- $(date +%Y-%m-%d) 07:46:33 | main | close" "  open end: fresh restart · check: test -f done-marker" >> "$T/docs/maintenance/session-log.md"
  out=$(HERE="$HERE/../helpers" R="$(native "$T")" PY="$PY" bash -c ". \"$T/block.sh\"")
  case "$out" in *"DONE by its check"*"fresh restart"*) ok "bootup wiring: names a done end";; *) bad "bootup wiring did not name the done end: '$out'";; esac
else
  bad "open-end block not found in session-bootup.sh"
fi
rm -f "$T/docs/maintenance/session-log.md"
out=$("$PY" "$HERE/open-end-check.py" --root "$(native "$T")" --today 2026-12-11)
[ -z "$out" ] && ok "no session log: silent" || bad "no session log printed '$out'"
fixture_end
