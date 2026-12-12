- **The release path needs no MECHANISM-OK and no PRS-READ marker where the gate can measure what it asks for.** (test: T1) (level: reader; higher: writer — release.sh could open the wagon and the changelog fold itself, but that moves the core-push-lint stamp out of the hook's sight, a weaker hold; debt: an instance rule that holds `gh pr merge` sets `own_pr: true` itself, and a start in a fresh session still needs one read of the open PRs before it)
  Measured on the release 2.1.14 probe run of the operator's instance: 5 MECHANISM-OK and 4 PRS-READ markers. Per marker:
  three merges (#992 #993 #994) were held by an instance rule "a PR belongs to its author" although the merging
  instance had opened all three - the guard could not tell its own PR from another's; two pushes onto `train/next`
  carried a MECHANISM-OK that no rule needed (the guard passes them unmarked, measured); three of four branch starts
  came right after the session's own `gh pr list -R` / `pr-diff-search.py -R` of that repo (10 s, 2 min, 54 min
  before) - the gate asked for a reading it could not see. Changes: `helpers/mechanism-guard.cjs` reads a new rule
  field `own_pr: true` - a merge passes when the PR body carries this instance's key (merge-request-gate's reader;
  unreadable or no key = the rule holds; CI, OS checks, open findings and the other instance's content review stay
  with merge-request-gate and content-review-gate on the same call); a marker on a command no rule held is named as
  unneeded (context, no hold). `helpers/pr-overlap-gate.cjs` (PRS-FIRST) passes a branch start when the session's
  transcript shows a read of that repo's open PRs within the last hour (`gh pr list -R <repo>` or
  `pr-diff-search.py -R <repo>`; a marker comment naming the search, a request blob or another repo do not count);
  the marker stays for a read outside the transcript. Replay: 4 release cases - 3 pass unmarked, the fourth (a fresh
  session) is named once and passes after the read; over 30 days of this machine's transcripts 425 of 561 PRS-READ
  markers followed such a read within 60 min (any repo - an upper bound). Fixtures: `scripts/test-guards.sh`
  (own_pr five cases, the unneeded-marker note two), `scripts/test-pr-overlap-gate.sh` (eight read cases).
