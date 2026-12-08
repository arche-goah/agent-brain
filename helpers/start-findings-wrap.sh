#!/usr/bin/env bash
# start-findings-wrap.sh — the ONE entrance for a SessionStart hook's findings (core or instance).
#
# Why (operator order 2026-12-08, translated: "every reporting duty of the session start belongs to the open points;
# none may drown or wander from session to session"): only the lines of helpers/session-bootup.sh's body passed through
# scripts/start-findings.py; every other SessionStart hook printed its `!!` lines straight to the session — counted by
# nobody, handled in words, back at the next start looking new. Measured on the macOS instance the same day: instance
# hooks (a backup age, shop profiles) and the core's own session-pull printed findings that were never recorded.
#
# Usage, as the hook command:
#   bash "$CLAUDE_PROJECT_DIR/core/helpers/start-findings-wrap.sh" <source> [--stderr-findings] -- <command ...>
# The hook's stdin (the session JSON) reaches the command unchanged; its stdout is recorded under <source> (a stable,
# kebab-case name) and printed with the tracked `!!` lines replaced by the brief view; --stderr-findings also lifts
# stderr lines `[tag] !! text` (stderr of a SessionStart hook reaches nobody). Without a Python, or when recording
# fails, the command runs as it is — a finding is never lost to the wrapper.
set -u
src="${1:-}"
[ -n "$src" ] && shift
extra=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do extra+=("$1"); shift; done
[ "${1:-}" = "--" ] && shift
if [ -z "$src" ] || [ $# -eq 0 ]; then
  echo "usage: start-findings-wrap.sh <source> [--stderr-findings] -- <command ...>" >&2
  exit 2
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
if ! "$PY" -c 'import sys' >/dev/null 2>&1 || [ ! -f "$HERE/../scripts/start-findings.py" ]; then
  exec "$@"
fi
exec "$PY" "$HERE/../scripts/start-findings.py" wrap --root "${CLAUDE_PROJECT_DIR:-.}" --source "$src" "${extra[@]+"${extra[@]}"}" -- "$@"
