- **An instance's own start check arrives with its finding, and never with an old one.** New `helpers/start-check.sh`:
  `now` runs a report command at the session start in the data frame and turns its exit code into text, `start` runs a
  slow one detached, `deliver` prints each finished result once with the next message and names a check still running.
  Claude Code drops the text of a SessionStart hook that ends with 1, the code of a finding: 644 of 5730 runs between
  2026-11-29 and 2026-12-23 on the macOS instance ended that way. Nothing runs until an instance wires it.
  (test: `scripts/test-start-check.sh`)
  (level: reader; higher: writer - a report's 1 is right for CI and for scripts, only the harness reads it as a failure; debt: the detached start is not measured on a
  real Windows session, same open point as the background start report)
