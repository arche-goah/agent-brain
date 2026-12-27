#!/usr/bin/env python3
"""pending-clauses — find rule text that waits for a core state the pin already reached.

WHY: instance rules are full of conditions on the core — "once the pin carries it",
"until core PR #203 lands", "from core PR #162". They are true when written and turn
silently false when the pin moves: measured on the proving brain 2026-10-09, five such
clauses (an open order, a "not yet delivered" check, a "not active yet" bootup check, a
"from PR #203" end condition) all described states that core v1.4.0 had already ended, and
a session following them would reopen finished work or ignore a live check. Nothing
re-reads a rule when the pin moves, so the update is where the question has to be asked.

What it does: reads the instance's always-loaded rule text (CLAUDE.md, .claude/rules/**),
finds lines that match a pending-clause pattern, and for every `#<n>` on such a line asks
the CONSUMED core checkout (`core/`, the pinned state) whether a commit that brought it in is
in its history — a squash merge, a merge, or a train line (`pr_in_pin`). In the pin = STALE,
the clause describes the past. A pending line without a PR number is listed for a reading.
Reports only, never edits: the wording of a rule is the instance's.

Second kind (2026-10-31): a condition on a DATE — "until 2026-10-24", `"until": "2026-10-24"`,
"expires 2026-11-07". Measured on an instance's coherence scan 2026-10-25: a waiting line past its
date stood in a rule file, read as current. A date word followed by an ISO date before today is
EXPIRED. Files that carry their own dated reader are left to it (local-machinery.json — alpha
expiry in `local-machinery.py`; open-items.json — waiting lines in `open-items.py`); an instance adds its own
such files as `"own_date_readers": ["<path under .claude/rules>", ...]` in its pending-clauses.json (a bare
name = a file at the top of .claude/rules); the report names what it left out, a name that matches no file is warned.

Patterns: English built in; other languages are instance data in
`.claude/rules/pending-clauses.json` ({"patterns": ["<regex>", ...], "date_words": ["<regex>", ...]},
template shipped).

Usage: pending-clauses.py [--repo <instance root>] [--core <core checkout>]
Output: nothing when no pending clause is found; otherwise one line per clause and a
summary. Exit 0 always (a report, not a gate); 2 = unusable arguments.
"""
import argparse
import datetime
import json
import re
import subprocess
import sys
from pathlib import Path

BUILTIN = [
    r"\bonce (?:the )?(?:core )?pin\b",
    r"\b(?:until|after|before) the (?:core )?pin\b",
    r"\bpending (?:core )?PR\b",
    r"\b(?:from|since|after|until) (?:core )?PR #\d+",
    r"\bPR #\d+ (?:lands|is merged|is pinned|ships)\b",
]


# Only FORWARD forms: a bare "until <date>" in prose is mostly history ("the value that stood here until
# 2026-10-27 …"; measured on the macOS instance 2026-10-31: all three bare hits were such narration).
DATE_WORDS = [r"\"(?:until|expires|expiry|due|waiting_until)\"", r"\bwaiting-until\b",
              r"\b(?:valid|runs?|alpha|holds?|waits?|stays?|active|deferred|parked|open) until\b",
              r"\bexpires?\b", r"\bexpiry\b", r"\bdue (?:on|by)\b", r"\bdrop (?:it |this )?(?:on|after|by)\b"]
# Files whose dates another reader measures already (see the docstring).
OWN_DATE_READER = {"local-machinery.json", "open-items.json"}


def instance_data(repo):
    f = repo / ".claude" / "rules" / "pending-clauses.json"
    if f.is_file():
        try:
            d = json.loads(f.read_text(encoding="utf-8"))
            return d if isinstance(d, dict) else {}
        except (OSError, ValueError) as e:
            print(f"pending-clauses: {f} unreadable ({e}) — built-in patterns only", file=sys.stderr)
    return {}


def instance_list(repo, key):
    """One reader for every instance list: a missing key, null or another type is an empty list, never a traceback
    (review of #700, 2026-11-28: `"own_date_readers": null` crashed the report and brain-update said nothing)."""
    v = instance_data(repo).get(key)
    return [x for x in v if isinstance(x, str)] if isinstance(v, list) else []


def load_patterns(repo):
    pats = list(BUILTIN) + instance_list(repo, "patterns")
    return [re.compile(p, re.IGNORECASE) for p in pats]


def load_date_pattern(repo):
    words = DATE_WORDS + instance_list(repo, "date_words")
    # the word, then (within a few characters: quotes, a colon, "on") an ISO date
    return re.compile(r"(?:" + "|".join(words) + r")[\"':\s]{0,6}(?:on\s+)?(\d{4}-\d{2}-\d{2})", re.IGNORECASE)


def rule_files(repo):
    out = []
    if (repo / "CLAUDE.md").is_file():
        out.append(repo / "CLAUDE.md")
    rules = repo / ".claude" / "rules"
    if rules.is_dir():
        # pending-clauses.json holds the patterns themselves: reading it would match itself.
        out += sorted(p for p in rules.rglob("*") if p.suffix in (".md", ".json")
                      and p.name != "pending-clauses.json")
    return out


def pr_in_pin(core, n, cache):
    """The commit that brought PR n in, from every form a merged PR leaves in the history (measured 2026-11-29: 0 of the
    last 400 core subjects end in the squash form `(#N)`): `train: #N <branch> @ sha`, `train: merge #N @ sha`,
    `Merge #N <branch> into the train`, `Merge pull request #N from ...` - in the SUBJECT, a body may talk about an open one."""
    if None not in cache:
        try:
            r = subprocess.run(["git", "-C", str(core), "log", "--format=%h%x1f%s%x1f%b%x1e", "HEAD"],
                               capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=20)
            cache[None] = [c.strip("\n").split("\x1f") for c in r.stdout.split("\x1e") if c.count("\x1f") == 2]
        except (OSError, subprocess.SubprocessError):
            cache[None] = []
    if n not in cache:
        form = re.compile(rf"(?:train: (?:merge )?|Merge (?:pull request )?)#{n}\b")
        cache[n] = next((h for h, s, b in cache[None] if form.match(s) or f"(#{n})" in s or f"(#{n})" in b), None)
    return cache[n]


def main():
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # OS-9: callers parse this
    sys.stderr.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--repo", default=".")
    ap.add_argument("--core", default=None)
    ap.add_argument("--today", default=None, help="YYYY-MM-DD instead of the clock (fixtures)")
    a = ap.parse_args()
    repo = Path(a.repo).resolve()
    core = Path(a.core).resolve() if a.core else repo / "core"
    if not (core / ".git").exists():
        print(f"pending-clauses: no core checkout at {core} — nothing measured", file=sys.stderr)
        return 0
    try:
        tag = subprocess.run(["git", "-C", str(core), "describe", "--tags", "--always"],
                             capture_output=True, text=True, encoding="utf-8", timeout=20).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        tag = "?"
    pats = load_patterns(repo)
    datep = load_date_pattern(repo)
    today = a.today or datetime.date.today().isoformat()
    # an instance names its own files whose dates a gate of its own already reads (e.g. a gate that skips an entry past
    # its "until" and keeps it as replay data): listing those as EXPIRED at every start was noise, measured 2026-11-28
    # An entry with a "/" is a path under .claude/rules, otherwise a file name there at the top level - a same-named file
    # in a subfolder is still read (review of #700: `sub/waits.json` dropped out too). Left-out files are named.
    own = set(instance_list(repo, "own_date_readers"))
    rules = repo / ".claude" / "rules"
    files = rule_files(repo)
    under = {f: f.relative_to(rules).as_posix() for f in files if f.is_relative_to(rules)}
    left_to_reader = lambda f: f.name in OWN_DATE_READER or under.get(f) in own   # noqa: E731
    # both warnings on stdout: brain-update.sh drops stderr, so a warning there never reached its one caller (review of
    # #700, Windows instance 2026-11-28)
    raw = instance_data(repo).get("own_date_readers")
    if raw is not None and not isinstance(raw, list):
        print(f"pending-clauses: own_date_readers is not a list ({type(raw).__name__}) - nothing left out")
    for n in sorted(own - set(under.values())):
        print(f"pending-clauses: own_date_readers names {n!r}, no such file under .claude/rules - nothing left out")
    cache, stale, unread, expired, left = {}, [], [], [], []
    for f in files:
        try:
            lines = f.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        rel = f.relative_to(repo).as_posix()
        mine = left_to_reader(f)
        if mine and f.name not in OWN_DATE_READER:
            left.append(under[f])
        for i, line in enumerate(lines, 1):
            if not mine:
                past = sorted({d for d in datep.findall(line) if d < today})
                if past:
                    expired.append(f"  EXPIRED {rel}:{i} — condition date {', '.join(past)} is past: {line.strip()[:110]}")
            if not any(p.search(line) for p in pats):
                continue
            prs = [int(x) for x in re.findall(r"#(\d{1,6})\b", line)]
            hits = [(n, pr_in_pin(core, n, cache)) for n in prs]
            done = [f"#{n} ({c})" for n, c in hits if c]
            snippet = line.strip()[:110]
            if done:
                stale.append(f"  STALE {rel}:{i} — {', '.join(done)} already in the pinned core: {snippet}")
            elif not prs:
                unread.append(f"  READ  {rel}:{i} — pending clause without a PR number: {snippet}")
            else:
                # Not found is NOT "still open": a PR that reached the core through a
                # candidate/integration branch leaves no "(#n)" subject (measured
                # 2026-10-09: #162 and #203 were in v1.4.0 and invisible to the lookup).
                # A silent drop here would hide exactly the clauses this tool exists for.
                unread.append(f"  READ  {rel}:{i} — {', '.join('#' + str(n) for n in prs)} not provably in the "
                              f"pin (open, or merged via a candidate branch): {snippet}")
    if not stale and not unread and not expired:
        return 0
    print(f"pending clauses against the pinned core ({tag}) and today ({today}):")
    for l in expired + stale + unread:
        print(l)
    if left:
        print(f"  left to their own reader (own_date_readers): {', '.join(sorted(left))}")
    print(f"pending-clauses: {len(expired)} expired, {len(stale)} stale, {len(unread)} to read — turn each into the "
          f"measured state or drop the condition (the rule's wording is the instance's)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
