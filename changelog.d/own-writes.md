- **A close can tell its own open changes from another session's.** New `scripts/own-writes.py <repo>` splits a repo's
  open changes by the session's own record (`session-areas`) and lists the shell commands the session ran there, whose
  writes no record holds. The `session-close` skill names it where it asks whose work a neighbour repo's change is. As a
  local script 36 sessions ran it on the macOS instance, 2026-12-08 to 2026-12-22.
  (test: `scripts/own-writes-test.py`)
  (level: reader; higher: writer - a shell command's writes are not recorded by the harness; debt: those are listed to be
  read, not attributed)
