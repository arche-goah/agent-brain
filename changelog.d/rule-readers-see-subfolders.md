- **Readers of the always-loaded text see the subfolders of `.claude/rules/` too** (test: T1)
  (level: reader; higher: writer — one shared list of loaded files for all readers is the larger change, not built here;
  debt: seven readers still build the list each on their own). The harness loads the `.md` files below `.claude/rules/`,
  subfolders included (seen 2026-12-22: two generated files in a subfolder stood in a new session's loaded instructions),
  but `always-loaded.py`, `dead-carriers.py`, `state-prose-lint.py`, `memory-lint.py`, `commitments.py`,
  `brain-scan-prep.py` and `effect-check.sh` read the top level only. A brain that moved rule text into a subfolder was
  told it had saved the bytes (measured: 17.5 KB) and lost those checks on the moved text (13 carriers unread).
  `effect-check.sh` reads one level down (bash 3.2 has no `**`). `local-machinery.py` keeps the top level on purpose: it
  asks where a brain's own rule sections belong.
