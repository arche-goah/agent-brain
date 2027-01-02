# Content review — how a change is built and how it fits the whole

A function check (fixtures green) and an OS check (green on macOS and Windows) say that a change WORKS.
They do not say that it is the RIGHT change. That second question used to wait for the coherence scan and
the full audit, which then found the same kinds of defects in bulk: two copies of one rule, a new gate
next to an existing one that already covered half of it, a reader fixed where the writer was wrong.
Operator order 2026-11-10: ask it in small portions, on every PR, on every side.

`helpers/content-review-gate.cjs` holds an approval (`gh pr review --approve`) and a merge (`gh pr merge`)
until a review carries the four lines below, each with a real answer. A merge needs that review from an
instance other than the author's. An OS review posted as a comment on another instance's PR is held at
posting until it carries them too, plus `Model:` — each on a line of its own; a summary like
`fit: yes, design: partly, cost: low` is not counted (agent-brain #473, 2026-11-12).

```
Fit:    <answer>
Design: <answer>
Cost:   <answer>
Gaps:   <answer>
```

An agent that does the reading for a review — or any other check: a verification, an audit part, fresh eyes — ends its
report with one line `findings: <n>` (0 is a count). `scripts/run-price.py` reads it from the agent's transcript and
prints findings per 100k tokens; `helpers/agent-model-gate.cjs` says so when a brief does not ask for it.

## Fit — does it belong, and does it already exist?

- What already does this, or part of it — a rule, a gate, a script, a skill, a data file? Search, do not
  recall (`grep` the helper names, the rule text, `helpers/README.md`).
- Is the change a duplicate, an extension or a contradiction of that? A duplicate is a finding.
- Is it in the right place: core (every brain), a suite (one tool domain), or one instance only?
- Which rule text names the behaviour, and does the change keep rule and mechanism in step?

## Design — the right object, at the right level?

- Is it fixed where the defect arises (writer, design) or where it shows (symptom, reader)? The changelog
  fragment's `level:` says it; is that honest?
- Does it copy a rule another file already carries (a second reader, a second regex, the same logic in
  another language)? Two copies drift; name the one source instead.
- Is there a simpler way — data instead of code, an existing seam, fewer lines?
- What does it couple to what? A new read of another tool's file is a contract; is it written down?

## Cost — what does it cost, what does it weaken?

- How often does it run (every tool call, every turn end, session start, on demand)?
- What does it add to always-loaded context, to a run's tokens, to a session's wait?
- A new gate: what is its frequency design, its escape, and which existing check does it weaken or make
  ritual (a gate that fires on every hit with no quiet period trains people to override it)?
- A new hold at all (operator 2026-12-10, `rules/thinking-protocol.md` "Fewest holds")? Which existing part could
  carry it by a change, and what does the PR remove? A hold for an edge case, or one that closes the bypass of a hold
  the same PR adds, is a finding unless the review shows the hold is needed at all: what does it catch that CI or an
  existing hold does not (proposal of the Windows instance, 2026-12-09)? The levels and the hold budget: `docs/mechanism-without-locking.md`.

## Gaps — what did you try in order to break it?

Operator order 2026-11-15: the reviewer probes the change for gaps on purpose, as part of the review, not only
when asked. Fit, Design and Cost ask whether a change is the RIGHT one; this asks whether it HOLDS. Measured
that day on agent-brain #533: fixtures green on Windows and macOS, and twelve write forms of a pin rule probed by
hand — six newly passed what main had held. The fixtures had been added in one direction only.

- Feed it the inputs its fixtures do not hold: the other direction (a rule that now lets reads pass — do the
  writes still block?), edge cases (empty, zero, a still file, a path with a space, the other OS's form), and
  the bypasses a reader of the pattern would try.
- List first every place where the change makes the checked thing answer LESS strictly than the base — each
  release path, read from the diff, not from the PR text — and feed each one on its own. In a delta review the
  list is that of the whole PR, not of the delta: a fix of one release leaves the others as they were. (Measured
  2026-12-23 on #1283 and #1287: two approvals of the Windows instance were overturned by the builder's second
  read within the hour — control words, an inline-script boundary, a `-c` text. Each lay on a release path the
  review's rows had not aimed at: they had followed the seam the builder named.)
- A reader that now CAN read what it could not read before is a release path of its own: "cannot read" usually
  sends the text to a wider second path (the whole command scanned, a pattern over the raw line, a plain hold),
  and that path is gone for every text the reader now takes. Name what the cannot-read answer triggered, and feed
  the inputs only that path catches — not the ones the reader holds by itself. (Measured 2026-12-25 on #1291: the
  Windows instance approved a head where two signs inside a word no longer ended the reading; its rows for that
  place were all forms the word reader held, and the builder's deep read found four pushes that only the pattern
  for an unreadable text had seen: two inside a substitution, one between two here-strings, one behind a star
  with a sign.)
- Run the same probes against `main`: what the change newly lets through is a regression, what passed before
  too is an old gap — say both apart.
- A claim in the body marked "not verified" is the first thing to verify where your machine can.
- The answer names what was tried and what came out. "Docs only, nothing runs differently" is an answer for a
  PR with no behaviour; "looks fine" is not.

A review posted before 2026-11-16 counts without the `Gaps:` line (`GAPS_FROM` in the gate), so open PRs keep
the reviews they have.

The merge also reads the review's conclusion: its LAST `Verdict:` line outside code fences (CommonMark rules; a fence
left open to the end is read anyway) and `>` quotes (so end the review with it; a quoted earlier verdict or a probe input listed above it is not read). A verdict that
opens with not OK, changes needed / requested / required, request(ed) changes or blocked holds the merge (the two words joined by a space, a hyphen or an underscore). Per
instance key the latest review counts; across keys the newer side wins — a negative verdict newer than every
counting OK holds, an OK posted after it lifts it. A review with no `Verdict:` line counts as before.

An answer may be short; it may not be empty. "Nothing found" is an answer when it names where you looked.

## One writer — post every review through `scripts/review-post.py`

Operator order 2026-12-11: the FORM of a review must not hold a merge whose content review is there — safely, opening
no hole. The prose readers above judged wording; measured that night: three clean reviews held (a PR number read as a
finding count, "our two findings" read as open, a Cost line under 25 characters) and two requests passed as an OK
(#970, #979). So the form is checked once, when the review is WRITTEN:

```
python3 scripts/review-post.py <owner/repo> <pr> --head <the head sha you read> --kind content|os|content+os|release|deep \
  --verdict approve|changes-requested --model <the model it ran on> --details-file <what you read and ran> \
  [--os macOS|Windows|Linux] [--fit … --design … --cost … --gaps …] \
  [--finding <builder> blocking|non-blocking <what>]… [--member <n> approve|changes-requested <reason>]…
```

The label texts, findings and member lines may come from a JSON file instead: `--texts-file <json>` (its keys are in
the script's usage). Take that form whenever a text quotes commands: on Windows the antivirus reads a process's
command line, and it refused to start the writer over a finding that quoted the forms a gate had been probed with
(`docs/os-traps.md` OS-27).

A review starts with its claim, `python3 scripts/review-post.py <owner/repo> <pr> --head <sha> --claim`: two sessions of
one device get the same request and share one key, and by the key the later verdict counts (2027-01-01, #1339: the second
came after the merge, against the first). The writer refuses a second verdict of this instance at the same head and
names the first; `--replaces <its url>` is the deliberate one. A merged PR is said, not refused (rolling review).

It refuses, with the fix, every form a reader would not count: a missing or thin label (the gate's own `missing()`),
a model of no known family, a finding without a builder, a member reason under 10 characters, an approve over a
blocking finding, no instance key, a content review of your own PR - and a `--head` that is not the PR's head any
more: the verdict names the head that was READ, so a PR that moved between the read and the post is refused with the
command that shows what came in (2026-12-22: 3 of 72 reviews of one run had named a head nobody had read, a merge of
the base had landed in between). It writes the body next to the
details file and prints the `gh pr comment … --body-file …` line; you run that line (the text guards read only the
command the tool runs). The body carries the usual lines for older readers, then ONE review block, then the key:

```
<!-- review: kind=content verdict=approve head=<40 hex> model=<id> os=- findings=0 members=- -->
<!-- instance-key: <key> -->
```

What the readers trust (`helpers/review-block.cjs`, shared by content-review-gate, os-review and merge-request-gate):
a block counts ONLY when it is the one block of its comment, at that place, every field well formed, by an instance
OTHER than the PR author (the key in the PR body), at the PR's CURRENT head (the full sha), and POSTED BY THE LOGIN THAT
OWNS ITS KEY: the comment's GitHub login is a party of the shared memory's `parties.json` and the block's key is one of
that login's instance keys (two machines of one person share a login and have two keys; both count); an `os=X` block
counts only when the device behind its key runs X (`devices.<id>.os`; a legacy id has no OS and carries no OS
verdict). The key alone is
typed text — on a public repo anyone could copy it (Windows review of #984). Without a readable `parties.json` (a fresh
brain, CI) the floor is: the comment's author association is OWNER, MEMBER or COLLABORATOR and its login is not the PR
author's, and the OS of a block is not bound - both said once on stderr. Then its fields decide
alone — verdict, model, blocking findings (`findings=0` holds nothing, `>0` holds), the OS OK (`os=` with approve),
the member verdicts of a release review — and no word of the prose around it is read. Two blocks, a malformed field,
the author's own block or an older head: the block is unread and the comment is read by the prose path, as before.
An own OS check on your own PR still counts through its `os-review:` line (`--kind os` writes it, as
`scripts/post-os-ok.sh` does).

`review_block_from` in `pr-risk.json` is `null`: both paths count. Once every instance posts through the writer, a
one-line PR sets it to a date; from then on a comment posted on or after it counts as an OK only through its block —
its prose still HOLDS (a negative verdict, a finding), it no longer passes.

## Merge trains — one review at the train head

**In a suite, by risk** (operator 2026-12-27, translated: "no unnecessary extra rounds, ever" - "the only exception are risky
features, as in the core: they get one extra review"). Low and medium: one side builds, the other reviews, then in. The
builder's test IS the check of its system: `scripts/pr-form.cjs body --ran "<what ran, its result>"` writes it as the line
the merge gate counts, so nobody asks for it after the review; after a new head `scripts/review-post.py --kind os`. High:
after the other side's review and its fixes, a fresh agent of the building side reads the change in depth and posts it with
`--kind deep`; `helpers/merge-request-gate.cjs` holds the merge until it stands at the head. Text, data and release-only
changes owe none.

**The release path `train/next` (operator, translated - 2026-12-08: "a review of the whole train by the second side"; 2026-12-10:
"no loose features, the review traceable").** A PR into `train/next` goes in by its risk. The gates let every one through on its automatic
PR CI — no local lint (a member owes no stamp), no content review of its own, no merge lint (the merged tree is the head the PR CI judged), no hand OS check at its head (`merge-request-gate.cjs`).
This is the ONE place for what a member needs before it goes in; the skills, the rules and an instance's own release
rules point here:

- **`Risk: low` or `medium`:** green PR CI, then in. The other side reads it afterwards, rolling (below).
- **`Risk: high`:** the other side's content review comes FIRST, at the member's head, and its findings are fixed; then
  the builder's side has a fresh agent read it in depth, in this order and never the other way round (operator
  2026-12-13, 2026-12-15: "only high risk in the core needs a renewed review, also by the builder"). Then in. The deep read leaves a trace: a
  comment on the PR written with `scripts/review-post.py --kind deep` (head sha, model, what it found; it never counts as the
  other side's content review). The risk is the higher of the `Risk:` line and
  the files' floor (`pr-risk.json`); `scripts/release-scope.py queue` prints no merge command for a high one.
- No merge over an open finding, at any risk.

No gate holds a high-risk member at the door of `train/next`: a member without a counting review by another instance
holds the release merge (below), so an early merge costs a late fix, it does not reach main unread.

Before the cut, ONE content review by the other instance judges the `train/next` head, and ONE full 3-OS run
proves it. Findings from that round are fixed as PRs into `train/next` and re-checked only in their delta. A red push
run on `train/next` is narrowed by bisecting the merges since the last green head. The
release PR `train/next -> main` (a `## Merge train` manifest) is where the gate demands it: one content review by an
instance other than the release PR's author that signs the current `train/next` head sha (the sha reading below),
on a model the risk allows, with a `Verdict:` that is not negative, and one line per manifest member:

```
- #<n>: approve - <reason, 10+ characters>
- #<n>: changes-requested - <what holds it>
```

The newest such review decides. A member with `changes-requested` holds the release merge. **Rolling** (operator
2026-12-10, "Rollend + Kopf-Delta (Recommended)"): the other side reviews each member as it lands on `train/next`;
a member without a line in the head review is covered by its OWN review by an instance other than its author that
names the head it was merged with (a counting review: the four lines, a model the risk allows, not negative). A
member with neither holds. A member held by `changes-requested` also counts when the same side later approved its
follow-up in this release: the follow-up's body opens a line with `Follow-up to #<n>` (a hold with one blocking
finding), or the approve carries the line `#<n>: approve - <reason>` (more than one, or no count). The conditions stand
at `answeredBy()` in `helpers/content-review-gate.cjs`. A review at the head is one way, not a duty (operator 2026-12-11): when there is one it
judges the whole and the delta since the members' own reviews (late fixes, merges with changes of their own); when
there is none, the release commit must be release-only (`helpers/release-only.cjs`: text and version) and every
merge with changes of its own is named by a review, or the merge holds. The reviewer may be a member's author: one review round of the
whole train, by the side that did not cut it, is the operator's picture. The rest of this section is the older
train form (a train branch built by `merge-train.sh`) and holds for it unchanged.

A merge train (`scripts/merge-train.sh`, body opening with `## Merge train`) is checked per member, and one review
round covers the whole train (operator 2026-12-08, translated: "a review of the whole train by the second side ... at best only one
review round"). A member counts at its own head when one of its counting reviews names its head sha. A member
that moved after its review (a fix pushed after the review, also for a non-blocking finding) and a member with no
review of its own are both covered by ONE review on the train PR instead of a review in their own thread, when that
review:

- is a content review (the four lines and `Model:`) by an instance other than the member's author, on a model the
  member's risk allows;
- names the CURRENT train head sha, 7 to 40 hex — resolved among the commits of the train branch; a prefix that
  matches more than one of them is not read;
- ends with a `Verdict:` line that is not negative (the reading above), and no review at the same head by another
  key is NEWER and negative — across keys the newer side wins, as for a single PR; a positive one posted after the
  negative one lifts it;
- and the member's head is an ancestor of that train head (`git merge-base --is-ancestor`).

Which sha a review signs, for a member's own head and for the train head alike: the first sha on its `Verdict:`
line; else the first sha on each head line ("Train head reviewed: <sha>", "Reviewed at <sha>", "Content review at
<sha>"); else every sha in its prose — never one inside a fenced code block or a `>` quote, nor one on a line that
says it was not read ("moved to <sha> since, which I have not read"). Write the sha you read on the head line or the
`Verdict:` line.

Limit: a member whose body carries no instance key has no known author, so a train-head review by its real author
counts for it — the same limit the single-PR reading has, and only for a member that moved after a review of its own.
A keyless member with NO review of its own is not covered by the train-head review and stays held: its author is
unknown, so that review may be its own. Every PR body the core's tools write carries the key.

The gate reads the train branch in the clone the merge is called from, so merge from a clone that has fetched it. A
sha, never a clock: a rebased or cherry-picked fix keeps an old author date, and machine clocks differ. A train
rebuilt after the review has a new head, so the review no longer counts and the deny names the moved members.

The procedure that follows from it: once a train is built, findings are fixed on the MEMBER branches, the train is
rebuilt, and one review is asked for at the new train head — never one per member. A single PR outside a train is
read as before. Design agreed between the macOS and the Windows instance in shared memory
(`core/reply-train-head-review-design-yes-but-name-the-train-he-2026-11-29`).

From the cut on, a train is frozen (`helpers/train-freeze.cjs`, called by `merge-train.sh`): the first real build
of a train name is the cut and writes the frozen manifest, before the train PR exists (`--probe` builds freeze
nothing; an accidental cut is undone by deleting the frozen file the refusal names). A rebuild that adds a member
or moves a head needs a review at the head whose `Verdict:` is not OK (a blocking fix) or a named
exception class (`--class`/`--why`, `helpers/release-exceptions.json`). A fix for a non-blocking finding rides the
next train.

Reviews read at build: `merge-train.sh` writes each member's review state as read when the train was built, under
`Reviews read at build (train head <sha>):` (`helpers/member-verdicts.cjs`). At the merge every member is still
read live and judged as above; only a member the gate cannot read in its time budget counts on an `ok` line of that
record - and only when the record names the train PR's current head and the member's manifest sha. That is said on
stderr as a malfunction; it is no longer a hold that needs a marker. An `open` or `unread` line, a record for an
older head, or no record keeps the hold.

## Risk — and the model that may build and review it

Operator order 2026-11-10: a PR is judged by reach, complexity and risk, and that sets the intelligence
that builds it and the one that reviews it — nothing critical is built or reviewed with a smaller model;
a bigger model on a small change is allowed, only wasteful.

Every PR body carries `Risk: low|medium|high — <why>`:

- **high** — a wrong change can do something outward or irreversible: a gate on public text, merge, push,
  release, deletion, secrets or a live system, a reader those gates share, the hook wiring, the contract, the
  release and update chain.
- **medium** — a gate or rule text whose effect stays inside the session (turn end, wording, bookkeeping), a
  script's or helper's logic, a workflow, a skill: wrong output in one place, caught by a fixture or a later check.
- **low** — docs, changelog, data rows, a fixture case: nothing runs differently.

The changed files set a floor the author cannot declare below (`pr-risk.json`, `floors`); the reviewer may
raise the risk in the review. **An author who declares `high` above that floor names the harm** (operator
2026-12-20): a line `High because: <what goes wrong outward or cannot be undone>`, written by
`scripts/pr-form.cjs --high-because`, which refuses a high without it. The author often knows more than the file
list; the reviewer reads the line and says when it names no such harm. Risk follows the effect, not the file name: `inward` lists the gates and rule
texts the high floor skips; a gate not listed there is high, so a new one is high until someone decides. `pr-risk.json` `minimum` sets per risk the least model for the build and for
the review. The model is MEASURED from the session transcript, never taken from a claim: at the first
`git commit` in the core, at `gh pr create`, and at the approval, whose `Model:` line must name the model
the review ran on. Models are matched by family (`tiers`: haiku < sonnet < opus < fable), never by version,
so a newer version of a family counts at once; a new family is one entry in `tiers` — until it is there, that
model counts as not measured (said on stderr, nothing checked), never as the smallest. Synthetic transcript
entries (`"model":"<synthetic>"`) are skipped; the last model of a known family counts.

**The effort follows the risk too** (operator order 2026-12-31): `pr-risk.json` `effort` names per risk the reasoning
effort for the build and for the review - a low-risk review at `medium`, a medium one at `high`, a high one and its deep
read at `xhigh`. An agent is started with it (the Agent call's `effort` parameter, the same level on the brief's
`Model:` line, and the brief names the PR's `Risk:`); `helpers/agent-model-gate.cjs` notes a review brief that asks for
less. A session cannot raise its own effort: where the table asks for more than the session runs at, an agent reads
and the session posts. Nothing holds on it; `scripts/run-price.py` prints the effort that ran. Before that day nobody
had chosen: of 1124 agents on one machine, 1123 had run at `medium`, high-risk reviews included.

**When the session's model is below the minimum,** the session says so and hands the work on — it does not
ask the operator which way, it decides by the work:

- an **agent** on that model (Agent tool, `model: "<family>"`) when the build or review is self-contained:
  one PR, a brief with goal, files and fixture; the agent builds and commits, the session opens the PR;
- a **session** on that model when the work needs the operator (questions, decisions), a live system, or
  many steps over time. A parallel session on that model takes it by SendMessage with the brief; if none
  runs, the closing message asks the operator to start one.
