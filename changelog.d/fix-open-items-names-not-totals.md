- **Open items reach the operator by object and name, never as a total.** (test: T1) (level: writer; higher: design — one shared reader of "what is open" for the dashboard and the session start, not built: the dashboard is instance code and its wait reasons map onto open-items' classes without it; debt: the instance's own summary lines (its ledger aggregator) still print bucket totals until the instance reshapes them)
  Operator decision 2026-12-12 (question tool, "Like the dashboard"): changes are counted by whose move they wait on,
  list tasks only by name and only where the operator acts, never a total of the open items. Measured the same
  evening on the macOS instance: ten closing messages carried "96 / 100 / 99 for us, +330 waiting" while the
  operator's dashboard counted 54 changes - one word, two objects. Sources, measured: the head line of
  `scripts/open-items.py` (`open for us: N — ai · human · unclassified`), the three count demands of
  `helpers/open-items-gate.cjs` (own, standing and operator items had to be said as numbers in the first reply),
  the bootup hint ("Counts as digits") and `rules/intelligence.md` Session Start slot 4. Changes: the head line now
  reads `open for us — changes (PRs) by whose move: ours n · the operator's n · others' n; tasks for the operator:
  <names>; own work: the list below (no total for the operator)`; the gate demands no count (the operator items
  named, the one question and "standing items handled" stay) and reads both head forms; slot 4, the paragraph and
  the hint say names, not counts. `OPEN_ITEMS_COUNTS=1` prints the old per-class counts as a fixture seam only.
  Fixtures: `scripts/test-open-items.sh` (+3: head line names objects, no total line, no counts without the seam),
  `scripts/test-open-items-gate.sh` (two count cases inverted, +4: no number passes with names, an unnamed operator
  item still blocks, the new head form read both ways), `scripts/test-shared-memory-channels.sh` on the seam.
