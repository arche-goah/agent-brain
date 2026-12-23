- **The collaboration watch can leave out a session's own events and hold what can wait.** With a `wake_filter` in
  `collab-watch.json`, `scripts/collab-watch.sh` puts its output through the new `scripts/collab-watch-wake.cjs`: own
  comments, PRs and pushes (by instance key and reflog) are left out, merges and pushes of others wait up to `hold_s`
  and are told together, comments, shared memory, red CI and errors wake at once. `events.log` keeps every line, a
  failed lookup passes its line, and without the block nothing changes. Measured as a local alpha 2026-12-12 to
  2026-12-23: of 3452 events 1996 did not wake; before it, watch notifications were the largest single source of
  wake-ups (1778 in 7 days).
  (test: `scripts/test-collab-watch-wake.cjs`, `scripts/test-collab-watch-follow.sh` case 7b)
  (level: design; higher: none - this is where the lines reach the session; debt: an instance fills in `clone_roots`
  itself, an empty list only means that its own pushes are held instead of left out)
