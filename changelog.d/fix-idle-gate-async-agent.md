- **autonomous-idle-gate: an agent the harness launched in the background counts as a background start** (test: T1)
  (level: reader; higher: writer — the harness decides async launch, the gate can only read what it reports; debt: the
  match rests on the harness's wording at the start of the result; a reworded result falls back to the old hold).
  Measured 2026-12-12 on the macOS instance: an Agent call without `run_in_background` came back "Async agent launched
  successfully"; the RUNNING line over it was held as "Missing: the background start the RUNNING line stands on". The
  gate now also reads the tool result of an Agent call: when its first text STARTS with "Async agent launched", that
  marks the start (and arms it like a background run). A result of any other tool, or an agent report that only
  quotes the phrase, arms nothing (Windows review: such a quote armed an id no notification ever ends).
  Fixtures: `scripts/test-autonomous-idle-gate.sh` - async launch without the flag allows (string and array shape); a
  foreground agent that returned, a Bash result quoting the phrase, an agent report quoting it, and a quote read in an
  earlier turn are all still held (controls; the three quote cases fail on the previous head).
