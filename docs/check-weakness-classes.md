# Check weakness classes (W1-W10, R1-R8) — how a weak check is found and reported

`docs/check-design.md` says how a check is BUILT. This page is its other half: how an existing check is JUDGED — by
an audit, a review, or the session that is about to trust it. Both use the same ten classes for a check that is green
although something is wrong (W1-W10); the eight for the opposite, a check that is red although nothing is wrong
(false red, R1-R8), stand below them.

Why it exists (weak-checks run 2026-11-29, ordered by the operator: "there are surely countless checks that do not
check cleanly but only stroke the surface … make sure checks are built robustly from now on, generic and independent
of topic, area, kind of check"): the occasion was a register that took "fixed at the root" for granted as soon as a
file existed. The same class already stood in that register with 41 cases — "the check measures form, not the outcome
it should protect". The audit of the checks two days later (2026-11-30) used the classes below on the checks
themselves and found them again in the new guarantees.

## What counts as a check

Anything that gives a verdict someone relies on: a gate or hook (lets through or holds), a lint, check or audit script
(green or red), a fixture or a self-test (passed or not), a CI step, a `check:` line in a ledger, a stamp (an `.ok`
file, a review stamp), a watcher that reports "green".

## The one question

**Which input or state makes it green although what it protects is wrong?** If such an example is cheap, the check
is weak. Each class is that question asked from one side.

| Class | Name | The question to the check | Typical sign |
|---|---|---|---|
| W1 | existence instead of content | Does it only see that a file, a field, a line or a marker is THERE, not that its content is right? | `test -f`, `grep -q <word>` as the verdict |
| W2 | form instead of result | Does it read the shape (field set, pattern matches, heading present) while the goal is a result (it runs, it blocks, the value is right)? | "the field is set", a `check:` that greps a function's name |
| W3 | no counter-case | Is there no case that shows it RED when the protected thing is missing? | a fixture with passing cases only; a gate never seen blocking |
| W4 | self-report | Does it believe a statement, a label, a stamp or a report the checked party writes about itself? | "the PR says reviewed"; a marker that opens the gate; a list of accepted exceptions kept by the branch under test |
| W5 | silent on error | Does it turn green on an error, a timeout, a missing or unreadable input without saying so? | `catch {}` then allow, `\|\| true`, an empty list read as "nothing found" |
| W6 | not triggered | Is it built, but reached by no hook, no CI step, no caller? | a `--selftest` nobody runs; a script no file names |
| W7 | stale data | Does it read a cache, a snapshot or a stamp without a proof of freshness (time, head SHA, counter)? | a stamp from an older head |
| W8 | loose pattern | Does its pattern also match bait (a substring, another case, a quote, a code block, a comment), or miss a nearby spelling (CRLF, BOM, a Windows path)? | a gate's name in the output read as its block; check code chosen by file NAME |
| W9 | the run instead of the result | Does it count that a test or step exists or ran, instead of reading its result? | `grep PASS log`; the exit code of a pipe; a suite that ends 0 when its subject exits while loading |
| W10 | a sample instead of the whole | Does it look at the first match, a `head -n`, a window, a part, where every element counts? | the first 20000 characters; one mutant kind for a whole class |

## False red: the opposite question

**Which input or state makes it red although what it protects is proven, unchanged or not touched?** W1-W10 cannot find
this, by construction: each asks for a wrong green. It is asked of every check, not only of gates: a lint, a self-test
and a line in the session start cost the same when they are red for nothing, and a red that is mostly wrong is soon
read past, the true one included.

Measured on the macOS instance (30 days to 2026-12-14, 148 transcripts): 3258 refusals before a tool call and 1922 held
turn ends; in several of the checks that hold most, the larger part was false red.

| Class | Name | The question to the check | Measured case |
|---|---|---|---|
| R1 | bound to an identifier instead of the content | Does the proof hang on a SHA, a commit title, a line count or a file name, so that it is lost when only that changes? | an OS review lost at a merge of the base, because the commit title had another wording |
| R2 | the same proof asked for again | Does it ask for a proof it has, although the input did not change? | a second review for a release-only commit |
| R3 | a step the machine could do itself | Does it hold for a line or a command whose result it could compute or write? | an idle check that wanted the open items printed by a command of their own; a missing `Risk:` line |
| R4 | a word instead of the meaning | Does a word, a path or a sentence form trigger it where the meaning is harmless (a quote, a negation, a file name)? | "after that" in a sentence about a running watcher read as an unkept promise |
| R5 | the wrong target | Does it read the target wrongly: one's own scratch file as a shared one, a private repo as public, the same file as the same hunk? | an overlap check on file names: 24 of 27 holds had no hunk in common |
| R6 | a named way out not accepted | Does it hold an answer that already takes a way out the rules name? | 382 of 539 held turn ends already carried `BLOCKED:`, `RUNNING:` or the like |
| R7 | red in the state of rest | Does it stay red when its reason is over, or report a state in which nothing is to be done? | a tool suite's check that held 83 turn ends after the work on that tool had ended |
| R8 | its own failure read as a verdict | Does it hold, or report a finding, when it timed out, crashed or could not read its input? | a timeout that held the turn like a refusal |

A finding has the row of the next section with a **hold example** in place of the pass-through example: the concrete
input that was held or reported, and why nothing was wrong. `measured` = a real hold from a transcript or a log, or the
example run and seen red. The fix narrows the check to the case it protects, or shapes the path so that the hold does
not arise (`docs/mechanism-without-locking.md`); taking the check away is a finding of its own and needs the proof that
it protects nothing. The held input becomes a must-pass case in the check's own suite.

R8 and W5 are one failure from two sides: a check that could not check is neither green nor red, it says so
(`docs/check-design.md`, "What a report's exit code says"). For gates the way from a refusal to its classification is
`docs/gate-errs.md`; `scripts/gate-health.py` counts the holds.

## What a finding carries

One row per finding, nothing else counts as one:

`file:line` · class(es) · **pass-through example** (the concrete input or state that turns it green wrongly) ·
**state** (`measured` = the example was run and seen green; `derived` = read from the code, not run) · severity
(high: it protects security, data, a release, a live system or the operator's trust; medium; low) · fix (one line) ·
**class fix** (where the same weakness sits in several places: the one place that closes it for all).

No finding without a pass-through example. "Could be weak" without one is no finding. Cheap to measure means measure:
a fixture input, a stdin JSON for a gate, a temporary folder — never against a live system, never over the network,
never writing outside the own scratch folder.

## How the classes are held mechanically

| Held by | Classes | Where |
|---|---|---|
| mutation probe - the covering suite must go red when its subject is stubbed, deleted or inverted | W3, W9 | `scripts/mutation-probe.py`, CI job `mutation-probe` |
| idiom lint - four idioms in check code need a stated reason | W5, W8 | `scripts/check-idiom-lint.py` |
| `RESULT <pass>/<total>` counted against main | W9, W10 | `scripts/fixture-counts.py` |
| a ledger `check:` made of word probes is no proof of delivery | W1, W2 | `scripts/ledger-reconcile.py` (FORM-ONLY, `--form-report`) |
| every script and helper stands in the catalog with what names it | W6 | `scripts/check-catalog.py` ("nothing in the core names it") |
| a declared exception carries a reason, a due date and a reference, and only shrinks against main | W4 | `scripts/mutation-probe.json`, `scripts/check-idiom-baseline.json` |

W7 and the rest of W4 have no general carrier: a stamp or a marker is checked where it is read (the gate that reads
it names the head or the source it must match).

Each carrier is itself a check and has its own known gaps (Windows review of this document, 2026-12-02): the FORM-ONLY
reader missed `git show <rev>:<path>`, `git rev-parse --verify <rev>:<path>` and `gh pr view --json title` (fixed in
#731); a declared survivor in `mutation-probe.json` accepted any date shape and a due day moved later than main's (fixed
in #722). A carrier named here is a floor, not a proof: the mutation probe reads each of them like any other check.

## When to use it

- Before a check is trusted for a decision (a merge, a tick in a ledger, "green"): ask the one question of it.
- In a review of a new gate, lint or fixture: the reviewer feeds it the pass-through example of each class that
  applies and says what came out (`docs/content-review.md`, `Gaps:`).
- In an audit of the checks (skill `audit-audit`): every finding is a row of the form above.
- When a mishap is registered: name the check that should have caught it (or that held for nothing) and its class — a class that keeps coming
  back wants a mechanical carrier in the table above, not one more case.
