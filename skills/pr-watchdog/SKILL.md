---
name: pr-watchdog
description: Maintainer release chain AFTER a merge in the core or in a suite the brain maintains - version bump, CHANGELOG, tag, marketplace pin, pin check, race guard against a second instance. Use when a merged state is to be shipped ("cut a release", "tag it", "move the pin", German "release schneiden", "taggen", "pin nachziehen") AND the instance's release rules allow it. NOT for watching or handling incoming PRs - that is collab-watch; NOT for re-measuring a collaborator's hardware claims - that is pr-live-verify.
---

# Release chain after a merge (maintainer part)

`collab-watch` discovers PRs, reviews and merges them by the repo's ownership rules.
This skill starts where that ends: a merged state that is to reach the brains. A release
is the race-prone step — every brain watching the repo sees the same merges — and it is
finished only when the marketplace pin names the new tag, not when the tag is pushed.

## When

A merged state is to be shipped AND the instance's release rules allow this release:
- a stable core release or a stable pin follows the instance's operator-only list
  (`.claude/rules/operator-only.json`): the operator's word - or, where that list lets the
  stable pin run on criteria, those criteria measured green. This holds for a repo this instance
  owns; the core's stable tag and pin stay with its code owner, a suite's with its lead (`AGENTS.md` #12). The pin guard then takes the
  dated decision as a record (`path:line`); never put a general quote in its marker;
- a beta tag and a suite release follow the rules the instance states for them
  (who may cut, when a strand is ripe, which checks per OS).

Whether a suite has anything to release: `python3 core/scripts/suite-release-due.py <suite clone>` (exit 0 = due) -
read from what changed since the newest tag, never from how long ago that was; it proposes, the release rules decide.

Without that release: prepare everything below up to the tag, present it, and stop.

## Where the repos come from

No repo name is written into this skill. The marketplace is the brain's FIRST marketplace
(`extraKnownMarketplaces` in `.claude/settings.json`, then the user settings — the same
resolution as `scripts/eco_owner.py`); the plugin and its source repo come from that
marketplace's `marketplace.json`; the brain's working copy of the marketplace repo is
where its `scripts/pin-check.sh` runs. If the brain names no marketplace, the chain ends
at the tag and says so.

## Release chain

0. **Scope first, the moment a pin is acutely due — never earlier** (why: Evidence,
   2026-11-06 and 2026-11-12). Until then there is NO scope: the train collects, every
   mature item rides along by default, no member list, no exclusion. When the pin/tag is
   due: `python3 core/scripts/release-scope.py open X.Y.Z --operator-word '"<the operator's
   words naming this release>" <YYYY-MM-DD>'` in the brain (refused without it), then `add` every PR,
   branch and ledger id this release carries and `exclude <item> "<reason>"` what it
   deliberately leaves out — what stays out is the operator's call: ask with the list, then
   `RELEASE_SCOPE_EXCLUDE_OK='"<their words>" <YYYY-MM-DD>'` (the tool refuses without it). While the scope is open, `helpers/release-freeze-gate.cjs`
   holds new core branches outside it. Run `release-scope.py check --core-clone <clone>
   --version X.Y.Z` BEFORE the OS hand-check request goes out and again before the tag
   (release preflight check 11 runs it with `RELEASE_SCOPE_BRAIN=<brain root>`); exit 1
   names each open item of this instance that is neither in nor out. `close` after the
   pin (step 3) ends the freeze.
1. **Race guard before the cut** (why: Evidence, 2026-08-10). `git fetch --tags` and
   `git tag -l vX.Y.Z` in the plugin repo — when the tag exists, the release happened.
   When a release PR (`chore: release` / a `release/*` or `train/release-*` branch) is already open, comment
   THERE instead of opening a second one. The loser of a race closes its duplicate with
   a comment naming the tag, the pin and the time — never with a force push.
2. **In the core: `scripts/release.sh wagon X.Y.Z` writes it, `release.sh tag X.Y.Z` follows the merge** (why: Evidence, 2026-12-09) - the prose below is what the script does, suites follow it by hand.
   **The core train is the fixed branch `train/next`** (since 2.1.11): every core PR targets
   it and is merged with `--merge` by its risk (`docs/content-review.md`, "Merge trains"); the cut
   builds nothing anew, it adds the release commit to `train/next` and merges it to main.
   **Version bump, CHANGELOG header and the beta pin in ONE release commit, as the last
   member of the train, before its one review round** (why: Evidence, 2026-12-05): where
   the marketplace lives in the same repo, the release commit also moves the beta channel's
   `ref` to the new tag. The train head then carries everything that ships; its one
   review round and the one full run on all three systems cover it - the release commit is never
   tested a second time, by hand or by lint; `scripts/release-preflight.sh vX.Y.Z` green
   (check 1b: the pin names the tag); after the OK come only the merge and the tag, in one
   step - no second PR, no second review round, no second question to the operator.
3. **No pin PR anywhere: version, tag and pin are one step** (why: Evidence, 2026-12-05 and
   2026-08-14): where the marketplace lives in ANOTHER repo (a suite's pin in a shared
   marketplace), the pin commit is written with the release, in the same run as the merge
   and the tag - the release's one review round covers it, no pin PR and no second review.
   A pin that has not moved when the tag is pushed is the release not finished, never a
   follow-up for later. Where the marketplace repo only takes changes by PR, the pin PR
   changes the `"ref"` line and nothing else: `helpers/release-only.cjs` then reads it as
   release-only and the merge gate asks no review of it. A rewritten channel description in
   the same PR makes it a reviewed change - and a request for a second review round of code
   both sides already checked (why: Evidence, 2026-12-15).
4. **Mechanical proof, not a word:** in the core `release.sh tag` runs it; elsewhere run `scripts/pin-check.sh` of the marketplace repo
   AFTER every tag; it reports per plugin whether the pin equals the newest tag. The
   release is done when the check is green for the plugin, not when the tag is pushed.
5. **Bring the instance along:** in the core `release.sh tag` runs `core/scripts/brain-update.sh`
   of the releasing brain after the green pin check, unless a standing hold of that brain applies
   (`scripts/core-update-hold.sh`, a show day; then it says so and the update waits for the
   operator), and reads the brain's committed pin back against the tag; elsewhere run it by hand
   and measure its effect check green. Only then tell the operator to restart.

## Evidence

- 2026-12-15: a suite patch release whose six members were each built by one side and
  checked by the other was tagged; its pin PR also rewrote the channel description, so the
  merge gate asked a content review by another instance, a review request went out for a
  version line, and the operator asked what was still unchecked. Nothing was: the pin PR
  carried one line too many. Step 3 names the one line since.
- 2026-12-05: from the train head's Windows + macOS review to the merged pin took 1.9 h (2.1.4)
  and 1.5 h (2.1.5), with the pin inside the release commit, then 3.1 h, 18.9 h and more than
  54 h (2.1.6 to 2.1.8), with the pin and the release commit as PRs after the train, each with
  its own CI round, its own hand checks and its own operator question. The operator, translated: "why
  were pin and release planned as rounds of their own, with another extra review?" Step 3 had been
  written when the marketplace was its own repo and was never folded into step 2 after the
  marketplace moved into the core; every release repaired single holds and kept the extra rounds.

- 2026-08-10: two brains saw the same merges and each opened a release PR for the same
  version (#44 vs #45 of the core's earlier history); the race guard in step 1 exists
  since.
- 2026-08-14: a suite was tagged v1.1.9 while its marketplace pin stayed at v1.1.7; a
  parallel Windows session pulled the old state live. Since then the pin is step 3 and
  `pin-check.sh` its proof.
- 2026-11-06: for beta 2.1.4 sixteen PRs each got their own lint and CI, the train was
  rebuilt three times, and it was closed (Windows hand check requested) while the same
  instance still had two own branches in work and two operator-released items unbuilt;
  the operator found them afterwards. Since then step 0 writes the scope down first.
- 2026-11-12: a scope for 2.1.6 was opened right after a train merge with no pin due; from
  then on everything not added was out, leaving it out needed the operator's word and the
  freeze gate held new core branches — the train was closed days before its release. The
  operator: "As long as no pin is acutely due, the train is collected." Since then `open`
  takes the operator's word naming the release, and a scope without it holds nothing.
- 2026-12-03: release 2.1.8 sat on train #711, content-reviewed and hand-checked at af975e7d;
  the release head changed only CHANGELOG.md, changelog.d/ and the version line. The chain
  still planned a full lint and a second review and Windows check of it - a round between two
  machines for identical code, stopped only by the operator's question. Since then the
  release-only helper decides, before any request goes out.
- 2026-11-02: this skill lived in an instance-only plugin (as a local deviation from the
  one-system rule); the operator moved it into the core ("these should be core skills").
- 2026-12-09: release 2.1.9 (a version line and a changelog) hit 16 holds; the release PR on its own
  branch and the separate pin PR got no macOS/Windows CI the ruleset demands, and the pin PR
  was admin-merged. Since then the core release rides as a wagon on the train (`release.sh`).
