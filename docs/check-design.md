# Check design — the contract every check meets

A check is anything that gives a verdict someone relies on: a gate or hook (lets through or holds), a lint, check or
audit script (green or red), a fixture suite or a self-test (passed or not), a CI step, a stamp, a watcher that reports
"green". The contract below holds for every one of them, whatever its topic.

Why it exists (weak-checks run 2026-11-29; the operator: "make sure checks are built robustly from now on, generic and
independent of topic, area, kind of check"): across the whole core the checks were mostly well thought out and thin in
the same three places — green on an error or a missing input, reading a form (a name, a word, a marker) instead of the
decision or the result, and tests that do not notice when the checked thing is broken. Mutation by hand: of 204 broken
gates, 35 stayed green; nine suites were green with their gate deleted.

## The question every check answers first

**Which input or state makes it green although what it protects is wrong?** If such an example is cheap, the check is
weak. A check ships only together with the case that shows it red.

The second question: **which input makes it red although nothing is wrong?** (false red, R1-R8 in
`docs/check-weakness-classes.md`). It ships with the nearest harmless input as a must-pass case too.

## Design rules (W1-W10)

The same ten classes as questions to an EXISTING check, and the form a finding takes: `docs/check-weakness-classes.md`.

| Class (names: `docs/check-weakness-classes.md`, the one list) | Build it so | Not so |
|---|---|---|
| W1 existence instead of content | the check reads what the file, field or marker SAYS and compares it with what must be true | `test -f`, `grep -q <word>` as the verdict |
| W2 form instead of result | it measures the outcome it protects: the gate blocks, the command ran and succeeded, the value is right | "the field is set", "the heading is there" |
| W3 no counter-case | the fixture has a case that goes red when the protected thing is missing or broken - for every pattern, marker and threshold, the near miss that must still be held (`#` instead of `# MECHANISM-OK:`, a short answer instead of an empty one) | only cases that pass |
| W4 self-report | it reads the thing itself, never the label, stamp or report the checked party writes about itself; a marker or a quote is checked against its source | "the PR says reviewed", a marker opens the gate on its own |
| W5 silent on error | a crash, a timeout, a missing or unreadable input is RED or a named "could not check" - never green. In the core repo a missing subject is a defect | `catch {}` then allow, `\|\| true` on the deciding command, `exit 0` when the subject is missing |
| W6 not triggered | something runs it: a hook entry, a CI step, a caller; a `--selftest` has a runner | a self-test nobody calls |
| W7 stale data | a cache, snapshot or stamp carries its proof of freshness (time, head SHA, counter) and is refused without it | a stamp from an old head |
| W8 loose pattern | the pattern matches the decision, not a substring; it is tried against bait (a quote, a code block, a comment, upper/lower case) and against the spellings it must catch (CRLF, BOM, a Windows path) | a gate's name in the output read as its block |
| W9 the run instead of the result | the verdict reads the RESULT of what ran (its decision, its count, its closing line), never only its exit code or that it started | `grep PASS log`, the exit code of a process that loads the subject |
| W10 a sample instead of the whole | every element that counts is checked; a window or a `head` is said as such | the first match, the first 20000 characters |

## What a report's exit code says

A script whose output is a report (a check at the session start, a lint, an audit) says its state with three codes, so
that a caller never has to guess whether a 1 is a finding or a crash (measured 2026-12-14: two start checks ended with
1 in 81 of 111 starts, and nothing said which of the two it was):

| Code | Meaning | What the caller shows |
|---|---|---|
| 0 | checked, nothing to report | nothing |
| 1 | checked, findings are printed | the findings; the code itself is no news |
| 2 or more | could not check (missing input, no network, a timeout, a crash) | "could not check", with the reason |

An uncaught Python exception ends with 1, the code of a finding: a report catches it at its entry point and ends with 2,
and a caller that sees a traceback under a 1 reads it as "could not check". This is about reports. A script that answers a
yes/no question (0 = yes, 1 = no, 2 = unreadable) says so in its header. A hook answers in the
harness's own terms (exit 2 blocks), so a report at the session start runs behind `helpers/start-check.sh`, which turns
these codes into text and ends with 0; any other end drops the text.

## Mechanical guarantees (CI)

1. **Mutation probe** (`scripts/mutation-probe.py`, CI job `mutation-probe`): for every subject a fixture covers
   (`# covers:` header, else the suite's name), the subject is replaced by an always-allow stub, deleted, and run with
   its decision inverted at the output (a block comes out as silence, an allow as a block); the covering suite must go
   red each time. A survivor is a suite that does not test its subject. The stub also loads in-process (every export
   a function that returns nothing), so a suite that `require`s or imports its subject is measured on what its cases
   read; the inverted mutant needs the subject run as a process and is listed as "invert n/a" otherwise. Fast mode
   for one subject: `python3 scripts/mutation-probe.py --gate <name>`; an instance probes its own folders with
   `--dirs helpers,scripts,<folder>`. A survivor that is accepted for now stands in `scripts/mutation-probe.json`
   with `reason`, `until` (the day the debt is due) and `ref` (where it is tracked); an entry missing one of the
   three, or past its day, declares nothing, and CI holds an entry main does not carry (`--main-ref`): the list only
   shrinks.
   Beside it runs the **gate floor** (`scripts/gate-floor.cjs`, same job): a changed gate and its version on the base get
   the same random commands, and a hold the new one lost is red. A setting renamed in a gate and in its `env` there cannot
   get green in one PR, for the base reads the old name: first the gate reads both names, a second PR drops the old one. The probe cannot see this - a finer rule that takes one
   form away leaves the gate working and its suite green (ten such losses in #1287 and #1291). Run it at the start of
   a change to a gate, not at the end. A gate joins by its entry in `scripts/gate-floor-worlds.cjs`; what may be let
   go on purpose stands there under `free` with the reason; a pattern that fits every command or an entry without a reason is refused, one the base's list has already lets nothing go, a line is let go only when each lost call fits and the base holds none of the others, and what was let go is printed. A gate that crashes on the base needs such an entry for the form too: the base says nothing there.
2. **Idiom lint** (`scripts/check-idiom-lint.py`, CI lint job): in check code, four idioms need `CHECK-OK: <reason>` on
   the line or the line above - `exit 0` on a missing subject, a catch/except that allows or returns empty, `|| true`,
   a block asserted by the gate's name. The sites that existed when the lint arrived are its baseline
   (`scripts/check-idiom-baseline.json`), which only shrinks. On a PR CI judges only the files the PR changes
   (`--changed <base>`), so a file the branch does not touch is never red for a baseline another branch rewrote; the full run on
   `train/next` and a tag judge all files.
3. **Counts against main** (`scripts/fixture-counts.py`, the fixture step of CI): every suite prints
   `RESULT <pass>/<total>`; a suite main counts that prints no line, or fewer cases than main counts, is red, and a new
   suite without the line is red. A deliberate drop is said under `lowered` with its reason. The same step finds every
   `--selftest` entry point and runs it.

## How to build a shell fixture

```bash
. "$(dirname "$0")/fixture-lib.sh"        # ok/bad, need_subject, assert_block/allow/silent, fixture_adopt, fixture_end
need_subject G helpers/my-gate.cjs         # FAIL in the core repo when missing, a named skip only in an instance copy
out=$(printf '%s' "$payload" | node "$G" 2>&1); rc=$?
assert_block "the incident" "$out" "$rc"   # exit 2, "decision":"block" or "permissionDecision":"deny"|"ask"
assert_silent "the control" "$out2" "$rc2"
fixture_end                                # RESULT <pass>/<total>; zero cases is red
```

A pattern table (ids, rules) is driven by a loop over the table the gate itself exports, so a new entry without a
case is red (`scripts/test-guards.sh`, secret-guard). Each case asserts that its own entry decided, not an earlier one.
