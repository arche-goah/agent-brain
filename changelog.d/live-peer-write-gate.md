- **Two sessions do not build in one live tool at the same time.** New gate `helpers/live-peer-write-gate.cjs`: a writing
  MCP call is held while another live session of this machine wrote to the same server within 30 minutes, and released
  by a message of that session. Which calls write is instance data (`.claude/rules/live-peer-write.json`); without that
  file nothing is held. Local alpha on the macOS instance 2026-12-04 to 2026-12-23: 11 holds on three days, eight
  of them after a real write of the other session; three counted a call that a gate had refused as a write, which it no longer does.
  (test: `scripts/test-live-peer-write-gate.cjs`)
  (level: reader; higher: design - a live program has one scene and no owner field a tool could check; debt: a person who
  works in the tool by hand, a sub-agent and another machine are not seen)
