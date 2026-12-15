# Mechanism without locking up

> Current guideline for every rule a brain wants followed (operator 2026-12-10); the third thought of `docs/manifest.md`. Canonical here; the rules point at it:
> `rules/thinking-protocol.md` (Class Discipline, "Fewest holds"), `rules/working-rules.md` #10 (a commitment becomes a
> mechanism), `docs/content-review.md` (Cost), skill `root-cause-review`.

## Why

Two things are measured and both are true:

- **Rule text alone does not hold.** Months of shared work show it: a rule that matters and lives only as prose is
  recalled as a stimulus, not followed as a model (`rules/intelligence.md`, Knowledge Carriers). What is important
  needs a mechanism behind it.
- **Every hold adds friction.** Measured 2026-12-10 on the macOS instance: 235 core PRs in 14 days, 55 % of the merged
  ones about gates, checks or holds; 87 open with 3 ready; on the Windows instance 6 of 120 register cases had one of
  the brain's own holds as their cause, and reviews spent rounds closing bypasses of holds the same PR had added. A
  system that answers each incident with a new hold drifts toward inability to act.

The operator, 2026-12-10: "a long-term way that does not lock in too much and still makes sure our rules are really
followed - in a sensible way, not bluntly up to the point of inability to act."

An outside measurement points the same way: Anthropic's playbook "Unhobbling agent harnesses" (2026-12-08,
https://claude.dev/blog/unhobbling-agent-harnesses/) found verification rituals, a reviewer on every tool call,
mandatory delegation and instruction boosters to add cost without performance gains, and keeps required approvals, hard
limits as backstops and narrow tools that enforce a boundary - the cut of level 3 below. A brain that compares its own
holds against it keeps the comparison findable under one stable name, for example `harness-unhobbling-comparison`
(a research note plus a memory pointer; one instance kept such a note on 2026-12-13, with nine proposals).

## The three levels

Choose the lowest level that carries the rule. Go up only with a reason.

1. **Shape the path (the default).** Change or remove the part that produced the wrong behaviour so it does not arise:
   a tool that does the step right, a writer that produces the correct form, a default, ONE reader instead of several
   copies, data instead of prose. Examples: the release PR's member list comes from git (`helpers/train-members.cjs`),
   not from a typed list; the release commit's push run inherits the parent's checks instead of a second matrix.
2. **Record, then read.** Where the right behaviour cannot be built into the path, record what happens and read it
   where decisions are made: the content review, the fallback (relapse) review, the session start. A record holds
   nothing. A record nobody reads is a finding (a record silent for a week measures nothing).
3. **Hold - only for the irreversible, the externally effective and safety.** Publishing, deleting, money, hardware,
   a live show, secrets, another party's terrain. A hold names what it replaces and carries its own measurement:
   fires, true catches, marker passes (`scripts/gate-health.py`, `gate-markers.json`).

Which level each check the core ships uses today: `scripts/check-catalog.py --by-level` (generated, never kept by hand).

## Budget and sunset

- **No hold for an edge case**, and none that only closes the bypass of a hold the same change adds - first ask whether
  that hold is needed at all (what does it catch that CI or an existing hold does not?).
- **A hold mostly passed by its marker, or with no true catch in 30 days, is removed or defused - never sealed.**
  A true catch is a refusal that stayed unpassed - neither by marker nor in another form (`gate-health.py`
  column "never passed", read with `gate-health.py --rates --days 30`); a hold whose column stays 0 for 30 days
  catches nothing.
- **An alpha hold has an end date and a record**; at the end date its record decides: port, extend with a reason,
  or unwire (instance `local-machinery.json`; the evaluation reads the holds one by one - "no real catch" is a
  measurement, not an assumption).
- **Friction is a number.** Holds per session belong next to the other start-report figures, so growth shows before it
  hurts.

## How a change is judged

The content review asks (docs/content-review.md, Cost): which level does this change use, and why not a lower one?
Which existing part could carry it by a change? What does it remove? A PR that adds a hold without that answer is a
finding.
