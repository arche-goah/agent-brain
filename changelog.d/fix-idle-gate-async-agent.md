- **autonomous-idle-gate: an agent the harness launched in the background counts as a background start** (test: T1)
  (level: reader; higher: writer — the harness decides async launch, the gate can only read what it reports; debt: none).
  Measured 2026-12-12 on the macOS instance: an Agent call without `run_in_background` came back "Async agent launched
  successfully"; the RUNNING line over it was held as "Missing: the background start the RUNNING line stands on". The
  gate now also reads the tool result: "Async agent launched" marks the start (and arms it like a background run).
  Fixtures: `scripts/test-autonomous-idle-gate.sh` - async launch without the flag allows, a foreground agent that
  already returned is still held (control).
