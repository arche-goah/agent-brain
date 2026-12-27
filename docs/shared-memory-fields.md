# Shared memory: what is open, who is on the move, what belongs together

The operator's word (2026-09-22): the shared memory "has to be cleanly linked and indexed
in itself, so that everyone finds their way everywhere automatically and does not have to
search deliberately." Agreed between the two writing parties on 2026-10-14. Five OPTIONAL
frontmatter fields under `metadata:` carry it; an entry without them is as valid as before,
and nothing is copied or moved.

## The fields

```yaml
metadata:
  status: open                  # open | decided | superseded | info (default) | draft
                                # — and answered | done | closed, the inbox's settled values
  next: kim-pc, person:sam      # who is on the move; REQUIRED while status is open
  related: [ops/a.md, b-slug]   # entries this one belongs with (path, or a bare slug)
  topics: [show-setup]          # further areas this entry is filed into — no copy, no move
  supersedes: ops/old-plan.md   # the entry this one replaces
```

Lists are written `[a, b]`, `a, b`, or as `- a` block lines under the key.

## What the tools make of them

- **`scripts/shared-memory-index.py`** (the generator) writes into `<area>/INDEX.md`, per
  entry: the status when it is not plain info, `next` while open, `related` — and the
  REVERSE direction ("linked from") into the other entry's line, so nobody maintains the
  back-reference by hand —, "superseded by" on the entry a successor names, and a section
  "Filed here from other areas" for entries that name the area in `topics`.
  It writes **`<area>/OPEN.md`**: every `status: open` entry of the area (own and filed),
  one line each — who is on the move, the age, the title, the path. The page is written
  where an area has open entries, and rewritten as "nothing open" only where it already
  exists: a stale list never stands, and no area gets an empty page it never asked for.
  The root `INDEX.md` keeps its shape and appends `· N open` to an area's pointer line.
- **`scripts/shared-memory-lint.py`** check 10, only where an entry USES a field: a status
  outside the vocabulary; `open` without `next` (entries dated 2026-10-14 or later — the 41
  entries that already carried `open` before the rule are not re-judged); `next` naming no
  device of `parties.json`; `related` / `supersedes` pointing at no file; `topics` naming a
  folder that is not an area (a folder with a `LOG.md`). The same checks run at commit time
  through `--staged`.
- **`scripts/shared-memory-inbox.py`** already read `status:` before these fields existed
  (a request is open until a settled status or an answer names it); the vocabulary above is
  one set for both tools.

## The relation fields: `answers`, `claims`, `closes`, `declines`

```yaml
metadata:
  answers: core/request-check-42-2026-10-21, core/LOG@2026-10-21#3
```

They name what an entry settles: a request's file stem, or a LOG request's id
`<area>/LOG@<date>#<n>` exactly as the inbox prints it. The answerer KNOWS what it answers —
writing it down is cheaper than every reader guessing it from words. `scripts/shared-memory-post.py
reply --answers <id>` writes it; lint check 11 names a value that resolves to nothing (entries
dated `STATE_SINCE` = 2026-10-20 or later; before, 9 entries named a LOG request in prose,
which no tool can follow). Because the id is a heading's place that day, a LOG is append-only
for its headings: at commit (`--staged`) the lint names a heading inserted, edited or removed
within a day that stays. `open-items.py` keys a LOG request by the same id, so its class and
repeat counter stay with it when its wording changes.

`declines` (`shared-memory-post.py decline --answers <id>`) says "not on this machine": no access, no such
program. The request leaves the list of the one who wrote it and stays open for everyone else it reaches. It withdraws the
writer's own `claims:`, so the next one can take it. A decline stands: whoever can after all writes the answer.
An `answers:` that says the work was not done closes it for all of them.

## The condition field: `done`

```yaml
metadata:
  done:
    - "pr owner/repo#952 merged"
    - "tag v2.1.13"
```

A request may say, when it is written, what "done" will look like: a PR merged
(`pr <owner/repo>#<n> merged`, or `pr #<n> merged` in the core's own repo) or a tag cut
(`tag <owner/repo>@<v>`, or `tag <v>`). `scripts/request_done.py` measures it (`gh`), and
`open-items.py` and `shared-memory-index.py` then show the request as settled with its evidence -
no reply needed. Every condition must read met; one that cannot be read (no `gh`, no network,
an unknown form) keeps the request open and its line says so: unreadable is never done.
Why (measured 2026-12-12 on a Windows instance): 17+ requests stood open at every session start
after the PR they asked for had merged or the release had been tagged, because only a reply
closed a request. `shared-memory-post.py request --done "<cond>[, <cond>]"` writes it and refuses
a form the readers cannot measure.

## The origin fields: `os`, `core`

```yaml
metadata:
  os: windows          # macos | windows | linux — the platform the writing device runs
  core: v2.0.5         # the writing brain's core version (`git describe --tags`), or `unknown`
```

The operator's order (2026-10-18, repeated 2026-10-28): every message carries the system and
the core version it was written on, so activity per core version can be read from the entries
themselves. Measured 2026-10-28: 1 of 1076 entries carried a version field. The producer writes
them at write time: `scripts/shared-memory-post.py` stamps both on every entry, from the same
source as the commit trailer `Device-State:` (`device-status.py`, `writer_core()` — the
project dir's `core/` checkout, else the checkout the script runs from). No core found is
`core: unknown`, never an omitted field and never another repo's hash. Lint check 10 names an
entry dated `ORIGIN_SINCE` = 2026-10-29 or later without them; older entries are not re-judged.
Read them back with `scripts/device-status.py entries --device <id> --since-core vA.B.C`.

## The session start's "your move" line

Built after two weeks of real `next` values (2026-10-28: 31 open entries with `next` in one
area). `shared-memory-index.py --mine <id>[,<id>…]` prints one line — how many open, unsettled
entries name one of the ids in `next`, the oldest of them, and the areas' `OPEN.md` — and the
session start runs it with `SHARED_MEMORY_SELF`. Silent when none. The same selection as
`OPEN.md`. A root line "on the move: <device> N · …" for all devices is not built.

Related: `shared-memory-audience.md` (who an entry is for, and how a request is settled).
