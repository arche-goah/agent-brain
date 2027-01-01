#!/usr/bin/env python3
"""Commit shas this instance named in its OWN shared-memory texts.

WHY (measured 2026-10-11, Windows instance): a check requested through the shared memory is
answered there ("Antwort: core/antwort-...md"), naming the head it measured — and the PR
thread stays silent. The two scripts that decide whose move a PR is (open-items.py,
pr-ball.py) read only PR comments and reviews, so two sibling PRs the Windows side had
checked at their heads were printed as our move in every session ("review - asked, not
looked at yet"), and a session papered over it with hand-dated waits. Our answer naming the
CURRENT head counts like a comment after the last commit; a sha of an older head does not,
because a new commit is new work. Only OWN texts count: the request that asks for the check
names the same head.

Own = fact files whose front matter says `von: <self>`, and LOG sections headed
`## <date> · <self>`; self = SHARED_MEMORY_SELF. Unset self or no clone = empty set (the old
reading holds). Stdlib only.
"""
import json
import os
import re
import sys
from importlib import import_module
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

relation_rows = import_module("shared-memory-parties").relation_rows

SHA = re.compile(r"\b[0-9a-f]{7,40}\b")


def default_repo():
    return os.environ.get("SHARED_MEMORY_REPO", str(Path.home() / "Projects" / "brain-shared-memory"))


DECLINES = re.compile(r"^\s+declines:", re.M)      # "not on this machine" names a head nobody looked at
DECLINE_FILE = re.compile(r"/decline-[\w.-]+\.md\b")


def own_shared_shas(repo=None):
    # The setting is a comma list, "<device>,<alias>,…": the device is the first token (the one
    # `von:` and LOG headings carry; device-status.py and the inbox read it the same way).
    # Measured on the macOS instance 2026-10-11: the whole string matched 0 shas, the first token 125.
    me = os.environ.get("SHARED_MEMORY_SELF", "").split(",")[0].strip()
    root = Path(repo or default_repo())
    if not me or not (root / ".git").is_dir():
        return set()
    von = re.compile(r"^\s*von:\s*" + re.escape(me) + r"\s*$", re.M)
    head = re.compile(r"^## \S+ · " + re.escape(me) + r"\b")
    found = set()
    for f in list(root.glob("*/*.md")) + list(root.glob("*/archive/*/*.md")):  # moved messages included
        try:
            text = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if f.name == "LOG.md":
            for part in re.split(r"(?m)^(?=## )", text):
                if head.match(part) and not DECLINE_FILE.search(part):
                    found.update(SHA.findall(part))
        elif text.startswith("---") and von.search(text.split("\n---", 2)[0]) and not DECLINES.search(text.split("\n---", 2)[0]):
            found.update(SHA.findall(text))
    return found


def answers(stem, path, text, me):
    """True when another party's text names the request: a LOG section under a heading that is
    not ours, or a fact file whose `von:` is not us. Our own mentions (a LOG line "asked X")
    answer nothing."""
    if stem not in text:
        return False
    if path.name == "LOG.md":
        for sec in re.split(r"(?m)^(?=## )", text):
            m = re.match(r"## \S+ · (\S+)", sec)
            if m and m.group(1) != me and stem in sec and not DECLINE_FILE.search(sec):
                return True
        return False
    front = text.split("\n---", 2)[0] if text.startswith("---") else ""
    if any(f == "declines" and stem in v for f, v in relation_rows(front)):
        return False   # "not here" is no answer: the request still waits on the others
    von = re.search(r"^\s*von:\s*(\S+)", front, re.M)
    return bool(von) and von.group(1) != me


REQ_PR = re.compile(r"([A-Za-z][\w.-]*)\s?#(\d+)((?:,?\s#\d+)*)")


def own_open_requests(repo=None):
    """{"<repo>#N": (next, date)} for our own open requests (frontmatter `von:` = this device,
    `status: open`) whose description names PRs as `<repo>#N` (more numbers may follow: `#N #M`).
    Measured on the macOS instance 2026-11-03: own PRs waiting on a Windows check we had asked
    for printed as our move; the request said who moves, the PR list never read it."""
    me = os.environ.get("SHARED_MEMORY_SELF", "").split(",")[0].strip()
    root = Path(repo or default_repo())
    if not me or not (root / ".git").is_dir():
        return {}
    texts = {}
    for f in list(root.glob("*/*.md")) + list(root.glob("*/archive/*/*.md")):  # moved messages included
        try:
            texts[f] = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
    # The ids nobody posts with any more. `next` of a group request names them too, and none of those ever declines (review of #1321).
    parties = json_file.load(root / "parties.json", missing={}, notes=[])   # unreadable: every name counts, the stricter reading
    people = parties.get("people") if isinstance(parties, dict) else None
    retired = {i for p in (people.values() if isinstance(people, dict) else []) if isinstance(p, dict)
               for i in (p.get("legacy_ids") or [])}
    out = {}
    for f, text in texts.items():
        if not text.startswith("---"):
            continue
        front = text.split("\n---", 2)[0]
        field = lambda k: (re.search(rf"^\s*{k}:\s*(.*?)\s*$", front, re.M) or [None, ""])[1].strip("\"'")
        if field("von") != me or field("status") != "open":
            continue
        # Answered the way the addressee's inbox reads it (shared-memory-inbox.py open_items): any
        # other file naming the request. A status left on `open` after the answer is common
        # (measured 2026-11-03: ~180 own requests on `open`, most answered or merged long ago).
        # Wrong only in the safe direction: a mention that is no answer hands the PR back to us.
        if any(answers(f.stem, g, t, me) for g, t in texts.items() if g != f and g.name != "INDEX.md"):
            continue
        # Everyone who was to move said "not here": the request is the asker's move again.
        asked = {x.strip() for x in field("next").strip("[]").split(",") if x.strip()}
        asked = asked - retired or asked
        said_no = {m.group(1) for g, t in texts.items() if t.startswith("---") for fr in [t.split("\n---", 2)[0]]
                   if any(k == "declines" and f.stem in v for k, v in relation_rows(fr))
                   for m in [re.search(r"^\s*von:\s*(\S+)", fr, re.M)] if m}
        if asked and asked <= said_no:
            continue
        for name, first, more in REQ_PR.findall(field("description")):
            for n in [first] + re.findall(r"\d+", more):
                out[f"{name.rsplit('/', 1)[-1]}#{n}"] = (field("next") or "?", field("date"))
        # A request in an area whose repo is known names its PRs the way people write them - `#862`, `PRs 862-867`,
        # `core 832` - in the description AND the body (2026-12-08, measured on the macOS instance: two open content-
        # review requests to the other party named eight core PRs only so, and open-items listed every one of them as
        # our move, "review or merge is agent work"). Same mention rule as own_named_numbers (pr-ball.py).
        area = f.parent.parent.parent.name if f.parent.parent.name == "archive" else f.parent.name
        if area in AREA_REPO:
            # Body = everything after the closing front-matter line; a horizontal rule in the body keeps the rest.
            said = field("description") + "\n" + text.split("\n---", 1)[-1]
            for m in _pr_numbers(area).finditer(said):
                # `grandma3-suite #260`, `org/repo#5`, `issue #930`: a number behind another repo's name or behind
                # "issue" is no core PR (Windows review 2026-12-08: a wrong hit hides own work as "waiting").
                before = re.search(r"([\w./-]+)\s*$", said[max(0, m.start() - 80):m.start()])
                word = before.group(1).lower() if before else ""
                if re.fullmatch(r"issues?", word) or (re.search(r"[a-z]", word) and re.search(r"[-/]", word)
                                                         and not word.endswith("agent-brain")):
                    continue
                a_, b_ = m.groups()
                lo, hi = int(a_), int(b_ or a_)
                for n in (range(lo, hi + 1) if 0 <= hi - lo <= 50 else (lo, hi)):
                    out.setdefault(f"{AREA_REPO[area]}#{n}", (field("next") or "?", field("date")))
    return out


# The shared-memory area whose PR numbers name one repo (the core's area is `core`, see own_named_numbers).
AREA_REPO = {"core": "agent-brain"}


def _pr_numbers(area):
    """PR-shaped mentions only: `#N`, `PR N` / `PRs N-M`, `<area> N` / `<area> N-M` (in a file name
    `<area>-N-M`). A bare number is no mention: measured 2026-11-17 by the Windows instance, a
    plain number match over one device's own files covered 61 % of the numbers 400-700 (counts like
    "580 real prompts", digit groups, an OSC address range) and would have silenced 4 of the next
    30 core PRs."""
    a = re.escape(area)
    return re.compile(rf"(?:#|\bPRs?\s+|(?<![\w.]){a}[\s-])(\d{{2,6}})(?:\s*-\s*(\d{{2,6}}))?(?![\d.])", re.I)


def own_named_numbers(repo=None, area=None):
    """The PR numbers our own REQUEST files (front matter `von: <self>`, name `request-*`) under the area folder of the
    review repo name PR-shaped — in the file name, front matter or body — a range `561-568`
    expanded (span up to 50). pr-ball.py reads it as "a review of PR N was asked for". The area is
    the shared-memory topic of the repo (`core` for the core, PR_BALL_ASK_AREA replaces it):
    numbers in other topics belong to other repos. Unset self or no clone = empty set."""
    me = os.environ.get("SHARED_MEMORY_SELF", "").split(",")[0].strip()
    root = Path(repo or default_repo())
    area = area or os.environ.get("PR_BALL_ASK_AREA", "core")
    if not me or not (root / ".git").is_dir():
        return set()
    von = re.compile(r"^\s*von:\s*" + re.escape(me) + r"\s*$", re.M)
    rx = _pr_numbers(area)
    found = set()
    for f in list((root / area).glob("*.md")) + list((root / area).glob("archive/*/*.md")):
        try:
            text = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if f.name == "LOG.md" or not (text.startswith("---") and von.search(text.split("\n---", 2)[0])):
            continue
        # A review is "asked" by a REQUEST, never by a mention in a note or a reply (design review of the weekly core
        # check, 2026-12-03: own notes naming #716, #723, #724 hid that no review had ever been asked for them).
        if not f.stem.startswith("request-"):
            continue
        for a, b in rx.findall(f.stem + "\n" + text):
            lo, hi = int(a), int(b or a)
            found.update(range(lo, hi + 1) if 0 <= hi - lo <= 50 else {lo, hi})
    return found


def checked_head(oid, shas):
    """True when one of our shas is a prefix of this head's full oid."""
    oid = (oid or "").lower()
    return bool(oid) and any(oid.startswith(s) for s in shas)


def sibling_keys_same_os(me_id="", repo=None):
    """Instance keys of the OTHER devices of our person that run our OS (parties.json in the
    shared memory). A look by one of them at a PR's head is a look for all of that OS: the
    check a PR asks for is per OS, not per machine — measured 2026-10-22 on the operator's
    second macOS instance, which listed every PR of the first one as "asked, not looked at
    yet" (13 at once) although that machine had reviewed them at the head. Empty set without
    SHARED_MEMORY_SELF, without parties.json, or when our device is not listed. Shared by
    pr-ball.py and open-items.py, which must agree on whose move a PR is."""
    from instance_key import key_for
    me_id = (me_id or os.environ.get("SHARED_MEMORY_SELF", "")).split(",")[0].strip()
    if not me_id:
        return set()
    try:
        parties = json.loads((Path(repo or default_repo()) / "parties.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return set()
    for person in (parties.get("people") or {}).values():
        devices = (person or {}).get("devices") or {}
        if me_id in devices:
            my_os = (devices.get(me_id) or {}).get("os")
            return {key_for(d) for d, v in devices.items()
                    if d != me_id and my_os and (v or {}).get("os") == my_os}
    return set()
