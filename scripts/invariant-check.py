#!/usr/bin/env python3
"""Check an invariant register: is a closed class still closed?

A fix hits the instance the incident names. The class stays open and comes back
(measured on a proving instance 2026-08-06: five classes, up to 15 single fixes of
the same root). A register therefore stores the INVARIANT together with the search
command that spans its space — and this script runs that search again.

  invariant-check.py <register.md> [<register.md> ...]
  invariant-check.py --write <register.md> ...   # report, then rewrite drifted `known:` baselines (session close)

Exit 0 = every baseline matches, 1 = drift (new/changed/vanished hits) or a failed
search. Open classes above the build threshold are REPORTED, never failed: an open
invariant is the register's normal state, and a gate that fires on it permanently
would get disabled within the hour and take the working gates with it (measured;
this script is a REPORT — bind drift-only gates to CI, not this exit code).

Register format (Markdown, blocks starting at '## '):

    root: .                       # once at the top, relative to the register file

    ## C-1 — short title
    invariant: the sentence that spans the search space (never an anecdote)
    pattern:   ERE for grep -rnE           | OR
    check:     <external, e.g. a tool>     | when no grep covers the space
    paths:     grep arguments after the pattern (--include=/--exclude= plus paths)
    mechanizable: no|tool — <reason>       # DELIBERATELY not a grep, see below
                  [· carrier since <date>: <hand check>]   # names what enumerates it
    known:     path=N path=N               # baseline: hits per file
    instances: 3                           # REAL sites of the class (human count)
    repeat:    yes|no                      # did it come back after a fix?
    status:    open|closed                 # German offen|geschlossen also accepted
    note:      free text

`known` catches newcomers (drift); `instances` decides the build threshold:
1 site = done · 2 = fix both, no mechanism · >=3 or repeat = build a mechanism.

WHAT "closed" IS ALLOWED TO MEAN (added 2026-08-31): a register's own definition is that
closed means the search runs and finds nothing unknown — not that the matter feels
settled. So an entry that says `status: closed` while carrying neither a `pattern` nor a
`mechanizable: tool` has nothing left that could ever contradict the word: no search
re-runs, no tool re-checks. Those are listed at the end, as a report, never as a failure.
The measurement behind it: a class was closed on the strength of its CARRIER having been
built, and three prose copies of the value that carrier now owned stayed behind — going
stale the moment the carrier's value changed. A carrier does not delete the copies, it
only makes them redundant; enumerating them is a separate act, and this list is where
skipping it becomes visible.

WHY `mechanizable` exists (measured on a real register 2026-08-30): of 43 entries, 8
carried a pattern and 35 did not — and the report printed all 35 identically, as
`--  external: <check text>`. That collapses two different states into one symbol:

  * an invariant that CANNOT be mechanized, because the search term is different every
    time (B-1: "grep the load-bearing nouns of whatever rule just changed" — the word is
    in the change, not in the register), and
  * an invariant that simply has not been mechanized YET.

The first is a finished decision; the second is a backlog item. Printed the same way,
the backlog is invisible, and a register whose whole purpose is that "a class needs a
place where it stays open" quietly stops holding half its classes open. So: state the
reason: `mechanizable: no — …` for a judgement only a human can make, or
`mechanizable: tool — …` when a NAMED TOOL re-checks it instead of a grep (measured on
the same register: several entries name a bundled effect probe, a state-file report or an MCP
verb in their `check` field — those are mechanized, just not by a pattern). Both report
as deliberate. Leave the field off and the entry reports as `??` and is counted in a
closing summary: held by prose alone.
"""
import fnmatch
import os
import re
import shlex
import sys
from pathlib import Path

# Second site of OS-9 (docs/os-traps.md): scripts/brain-selftest.sh reads this output, so
# the platform must not decide its encoding or its line endings. It survives today only
# because that consumer counts ASCII-pattern LINES instead of extracting a number — the
# same unpinned stdout broke brain-check.sh on Windows. Pinned here as the pair fix, not
# as a precaution: a consumer that changes what it extracts must not have to know this.
try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # a stream that cannot be reconfigured
    pass

FIELDS = ("invariant", "pattern", "check", "paths", "known", "instances", "repeat",
          "status", "note", "mechanizable")

OPEN_STATES = ("offen", "open")

# A status line is prose, not an enum: registers in the wild carry "open (R-14)",
# "closed for the process case, the class stays open", "OPEN AGAIN since ...", and the
# same shapes in the register's own language. Matching the field
# EXACTLY against OPEN_STATES therefore recognised only the handful of entries whose
# status is the bare word — measured on a real register: 9 of 45. The other 36 silently
# lost their build-threshold verdict, which is the one line that says whether a mechanism
# is due. Match the WORD anywhere in the status instead, and read the two states
# separately: a status can say both ("closed for X, the class stays open").
_OPEN_RE = re.compile(r"\b(offen|open)\b", re.I)
_CLOSED_RE = re.compile(r"\b(geschlossen|closed)\b", re.I)


def says_open(status):
    return bool(_OPEN_RE.search(status or ""))


def says_closed(status):
    return bool(_CLOSED_RE.search(status or ""))


SKIP_DIRS = {".git", "__pycache__", "node_modules", ".venv"}


def parse(path):
    text = path.read_text(encoding="utf-8")
    m = re.search(r"^root:\s*(.*)$", text, re.M)
    root = m.group(1).strip() if m else "."
    blocks, cur = [], None
    for line in text.splitlines():
        if line.startswith("## "):
            cur = {"id": line[3:].strip()}
            blocks.append(cur)
            continue
        m = re.match(r"^(%s):\s*(.*)$" % "|".join(FIELDS), line.strip())
        if m and cur is not None:
            # `known` may span lines, one `path=N` each: one long line was rewritten by every PR
            # that added a fixture, and parallel PRs conflicted on it (measured 2026-10-28 on the
            # macOS instance: four PRs in one day). Both forms read the same.
            if m.group(1) == "known" and cur.get("known"):
                cur["known"] += " " + m.group(2).strip()
            else:
                cur[m.group(1)] = m.group(2).strip()
    return root, blocks


def counts(root, pattern, paths):
    """Matching LINES per file (grep -c semantics), pure Python.

    The first version shelled out to `grep -rcE` — a Windows mine: the tool name
    in PATH is an assumption, not a promise, and core scripts run on three OSes.
    `paths` keeps the grep argument shape (`--include=GLOB` and `--exclude=GLOB`
    filters, everything
    else is a path) so existing registers stay valid unchanged.
    """
    rx = re.compile(pattern)
    includes, excludes, targets = [], [], []
    for tok in shlex.split(paths or "."):
        if tok.startswith("--include="):
            includes.append(tok[len("--include="):])
        elif tok.startswith("--exclude="):
            excludes.append(tok[len("--exclude="):])
        else:
            targets.append(tok)

    def wanted(name):
        # --exclude belongs to the documented grep argument shape; without it a class
        # whose space is production code ONLY cannot be stated at all, because the
        # fixtures exercising the same pattern drown the baseline. Unsupported, the
        # token fell through to targets and the search died with "path not found".
        if any(fnmatch.fnmatch(name, g) for g in excludes):
            return False
        return not includes or any(fnmatch.fnmatch(name, g) for g in includes)

    def count_file(p):
        try:
            text = p.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            return 0
        return sum(1 for line in text.splitlines() if rx.search(line))

    out = {}
    rootp = Path(root)
    read = 0
    for target in targets or ["."]:
        tp = (rootp / target).resolve()
        files = []
        if tp.is_file():
            files = [tp]
        elif tp.is_dir():
            for dirpath, dirnames, filenames in os.walk(tp):
                dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
                files.extend(Path(dirpath) / f for f in filenames if wanted(f))
        else:
            raise RuntimeError(f"path not found: {target}")
        read += len(files)
        for p in files:
            n = count_file(p)
            if n > 0:
                out[p.relative_to(rootp.resolve()).as_posix()] = n
    # A search that read no file measured nothing: "0 hits" there is no green (weak-checks audit 2026-11-29: a
    # paths filter with a typo, --include=*.bash, read 0 files and reported ok while a real hit stood in a .sh file).
    if read == 0:
        raise RuntimeError("search spans nothing: the paths/--include filter matched 0 files")
    return out


def baseline(spec):
    out = {}
    for tok in (spec or "").split():
        f, _, n = tok.rpartition("=")
        if f and n.isdigit():
            out[f] = int(n)
    return out


# A class that no grep can span is still carried when a NAMED hand check enumerates it on
# every pass — typically a checklist point of the periodic scan. `mechanizable: no — <why>
# · carrier since <date>: <point>` says so; the register's own language counts too (the
# status field already accepts it). Without this the build threshold kept printing
# "MECHANISM due" for such classes (measured on a real register: 17 of them, reported as
# missing mechanisms run after run, although their carrier had been written in).
# (the umlaut spelled by code point: this repo's English-only ratchet reads raw umlauts)
_CARRIER_RE = re.compile(r"\b(?:carrier|tr(?:ae|" + chr(0xE4) + r")ger)\s+(?:since|seit)\b[^:]*:\s*(\S.*)$",
                         re.I)


def hand_carrier(b):
    m = _CARRIER_RE.search(b.get("mechanizable", "") or "")
    return m.group(1).strip() if m else ""


_TOOL_PATH_RE = re.compile(r"(?:^|[\s`(])(~?[\w./-]+\.(?:sh|py|cjs|js|mjs))\b")


def tool_carrier(b, rootp):
    """`mechanizable: tool — <path> …`: the named tool file, and whether it exists under the register's root.

    Returns (path, exists) or ("", False) when no file is named. A tool named by a verb only (an MCP call, "the
    statefile-readers report") has no file to measure and stays as before. Measured 2026-12-06 on the macOS instance:
    17 classes said "MECHANISM due" although 11 of them named a tool file that exists - only a `carrier since` line
    counted, so the register asked for a build that was already there.
    """
    why = (b.get("mechanizable", "") or "").strip()
    if not why.lower().startswith("tool") or rootp is None:
        return "", False
    # The tool line often names the tool in prose and the runnable file in `check:` - read both, the tool line first.
    m = _TOOL_PATH_RE.search(why) or _TOOL_PATH_RE.search(b.get("check", "") or "")
    if not m:
        return "", False
    rel = m.group(1)
    root = Path(rootp)
    # A bare script name lives in the instance's scripts/ or the core's scripts/ (`core/scripts/` in a brain).
    tries = [Path(rel).expanduser()] if rel.startswith("~") else [root / rel]
    if "/" not in rel:
        tries += [root / "scripts" / rel, root / "core" / "scripts" / rel]
    return rel, any(c.is_file() for c in tries)


def verdict(b, rootp=None):
    """Build threshold — the search is mandatory, the build is not.

    `instances` is written by hand and is prose as often as it is a number
    ("2 checked, 1 turned out to be miswired"). Read the FIRST integer in it rather than
    the whole field: int() on the whole thing raised ValueError, and the crash stayed
    invisible for as long as the status match was exact — those entries never reached
    this line. Two defects that hid each other; the wider status match uncovered this one.
    """
    m = re.search(r"\d+", b.get("instances", "") or "")
    n = int(m.group()) if m else 1
    carrier = hand_carrier(b)
    if carrier and not b.get("pattern"):
        return f"carried by a hand check: {carrier} — no build due"
    tool, present = tool_carrier(b, rootp) if not b.get("pattern") else ("", False)
    if tool and present:
        return f"carried by a tool: {tool} (file present; its effect is not measured here) — no build due"
    if tool:
        return f"MECHANISM due - the named tool {tool} is not there (under {rootp})"
    if b.get("repeat", "no") == "yes" or n >= 3:
        return "MECHANISM due (>=3 sites or repeat after a fix)"
    if n == 2:
        return "fix both sites, no shared mechanism"
    return "single case — no build"


def write_baselines(regp, current):
    """Rewrite the `known:` lines of the pattern blocks in `current` ({block id: {file: n}}) to today's counts.

    The style of a block is kept: one `known:` line per file when it had more than one, else one line. A block
    without a `known:` line gets it after its `pattern:` line. Every other line stays byte-identical.
    """
    text = regp.read_text(encoding="utf-8")
    lines = text.splitlines()
    multi, cur = {}, None
    for line in lines:   # which blocks use the one-file-per-line form
        if line.startswith("## "):
            cur = line[3:].strip()
        elif cur in current and line.strip().startswith("known:"):
            multi[cur] = multi.get(cur, 0) + 1

    def fresh(bid):
        items = [f"{f}={n}" for f, n in sorted(current[bid].items())]
        if not items:
            return ["known:"]
        return [f"known: {i}" for i in items] if multi.get(bid, 0) > 1 else ["known: " + " ".join(items)]

    out, cur, placed = [], None, set()
    for line in lines:
        if line.startswith("## "):
            cur = line[3:].strip()
            out.append(line)
            continue
        if cur in current and line.strip().startswith("known:"):
            if cur not in placed:
                out.extend(fresh(cur))
                placed.add(cur)
            continue
        out.append(line)
        if cur in current and cur not in placed and not multi.get(cur) and line.strip().startswith("pattern:"):
            out.extend(fresh(cur))
            placed.add(cur)
    # The register is git-tracked: LF pinned (OS-2), through open() because the newline argument of the Path
    # helper is 3.10+ (OS-13).
    with open(regp, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(out) + ("\n" if text.endswith("\n") else ""))


def main(argv):
    bad = failed = 0
    unmechanized = []
    asserted_closed = []
    # --write: after the report, the drifted baselines are rewritten to today's counts. The session close runs it
    # (operator decision 2026-11-16: an instance register drifted for the third time, 294 lines; measured the same
    # day, about two thirds of them were new fixture files of the pinned core matching an instance class). The
    # report above IS the reading; the close keeps its lines in the session log, and drift never piles up past
    # one session again.
    write = "--write" in argv
    argv = [a for a in argv if a != "--write"]
    for reg in argv or ["docs/maintenance/invariants.md"]:
        regp = Path(reg).resolve()
        root, blocks = parse(regp)
        rewrite = {}
        rootp = (regp.parent / root).resolve()
        print(f"\n=== {regp.name}  (root: {rootp}) ===")
        for b in blocks:
            head = f"{b['id']}  [{b.get('status', '?')}]"
            if not b.get("pattern"):
                why = b.get("mechanizable", "").strip()
                kind = why.split(None, 1)[0].lower().rstrip(":—-") if why else ""
                if kind in ("no", "tool"):
                    label = ("external by decision" if kind == "no"
                             else "mechanized by a tool")
                    print(f"  --  {head}\n      {label}: {why}")
                else:
                    # No pattern AND no stated reason: a backlog item, not a decision.
                    unmechanized.append(b["id"])
                    print(f"  ??  {head}\n      no pattern and no reason — mechanize it, "
                          f"or record `mechanizable: no — <why>`")
                print(f"      check: {b.get('check', '(no check on file)')}")
                if says_open(b.get("status", "")):
                    print(f"      -> {verdict(b, rootp)}")
                if says_closed(b.get("status", "")) and kind != "tool":
                    # Closed, and nothing here could ever re-open it: no pattern to re-run
                    # and no tool named. That is a verdict, not a measurement.
                    asserted_closed.append((b["id"], says_open(b.get("status", ""))))
                continue
            try:
                now = counts(rootp, b["pattern"], b.get("paths"))
            except (RuntimeError, FileNotFoundError) as e:
                print(f"  !!  {head}\n      search failed: {e}")
                bad = failed = 1
                continue
            was = baseline(b.get("known"))
            new = {f: n for f, n in now.items() if f not in was}
            grew = {f: (was[f], n) for f, n in now.items() if f in was and n != was[f]}
            gone = [f for f in was if f not in now]
            if new or grew or gone:
                bad = 1
                rewrite[b["id"]] = now
                print(f"  !!  {head}")
                for f, n in new.items():
                    print(f"      NEW site: {f} ({n} hits) — the class is growing")
                for f, (o, n) in grew.items():
                    print(f"      drift: {f} {o} -> {n} hits")
                for f in gone:
                    print(f"      vanished: {f} — update the baseline")
            else:
                print(f"  ok  {head}  ({sum(now.values())} hits in {len(now)} files)")
            if says_open(b.get("status", "")):
                print(f"      -> {verdict(b, rootp)}")
        if write and rewrite:
            write_baselines(regp, rewrite)
            print(f"\n  baseline written: {len(rewrite)} block(s) of {regp.name} now hold today's counts "
                  f"(the drift above is absorbed - keep these lines in the session log)")

    if unmechanized:
        # Printed as a count, because a backlog buried in per-entry lines is a backlog
        # nobody reads — the same reason this distinction was introduced at all.
        print(f"\n  {len(unmechanized)} invariant(s) with neither a pattern nor a stated "
              f"reason — they are held by prose alone:")
        for i in unmechanized:
            print(f"    ?? {i}")

    if asserted_closed:
        # The register's own definition: "closed" means the search runs and finds nothing
        # unknown — not that it feels settled. An entry that is closed while carrying
        # neither a pattern nor a named tool has no instrument that could ever re-open it,
        # so nothing will contradict the word "closed" again. Measured on a real register
        # 2026-08-31: a class was closed on the strength of its CARRIER being built, while
        # three prose copies of the value the carrier now owned stayed behind and went
        # stale the moment the carrier's value changed. The carrier does not delete the
        # copies; it only makes them redundant. Enumerating them is a separate act, and
        # this list is where the omission becomes visible.
        full = [i for i, also_open in asserted_closed if not also_open]
        print(f"\n  {len(asserted_closed)} closed invariant(s) with no instrument that "
              f"could re-open them ({len(full)} closed outright):")
        for i, also_open in asserted_closed:
            print(f"    -- {i}{'' if not also_open else '  (partly still open)'}")
        print("     Either give them a `pattern`/tool, or say in `status` that the close "
              "is a judgement with no instrument — so the next reader knows which it is.")
    # With --write the absorbed drift is no failure any more; a search that could not run still is.
    return failed if write else bad


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
