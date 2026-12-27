#!/usr/bin/env python3
"""DETERMINISTIC linter for the shared-memory repo — the machine part of the tidy-up.

WHY a second linter instead of pointing memory-lint at it: the two repos have
different shapes and different failure modes. A brain's auto-memory is FLAT, private,
one index, one schema. The shared-memory repo is nested by topic folder, written by
several instances and an external collaborator, and carries LOG protocols alongside
one-fact files. Pointing the flat linter at it reports the folder structure itself as
drift — measured before this script existed.

The operator ordered the tidy-up as a repeatable procedure, not a one-off cleanup
(2026-08-21: keep the shared memory compact, archive stale entries and logs, make hits
efficient, keep what matters prominent). This script is its deterministic half: it
answers what a machine can decide. Duplicates and contradictions stay a judgment call
and belong to the read-only LLM pass, the same split memory-lint and memory-dream use.

CHECKS (all read-only, no writes, stdlib only):
  1. index-drift     INDEX.md line without a file / file without an index line
  2. frontmatter     name + description + metadata.type present and valid;
                     metadata.von / audience / topic required for NEW files —
                     see the RATCHET note below
  3. name-mismatch   frontmatter `name` != filename stem
  4. topic-mismatch  frontmatter `topic` != the folder the file sits in (the field is
                     deliberately redundant with the path so a file carries its domain
                     out of the tree — a copy, a search hit, an index line)
  5. unresolved-links [[wikilink]] with no target file in THIS repo — a typo, or a
                     pointer into a private instance memory that a collaborator cannot
                     follow. Both are worth seeing; only the author can tell them apart.
  6. limits          INDEX entry line longer than the cap; a LOG over the rotation size
  7. archive         entries a NAMED SUCCESSOR supersedes — relevance, never age (see
                     the note at SUPERSESSION_DEFAULT). Age is not in this check at all.
  8. project-without-area  ADVISORY: >= 3 entries in the catch-all folder (`ops`, or
                     $SHARED_MEMORY_CATCH_ALL) that share a significant slug word or name
                     the same project repo — a project filed in the catch-all instead of
                     its own area (see the note at CATCH_ALL). Never sets the exit code.
  9. audience        entries dated AUDIENCE_SINCE or later, when the repo carries
                     parties.json: every `audience` token resolves (device, person:<p>,
                     os:<os>, group:<g> of parties.json `groups`, everyone); a Windows check — fact file or LOG heading — goes
                     to os:windows unless it says `one-machine: <why>`. 9b: a request with
                     `one-machine:` gives evidence, names more than the OS and, from
                     ONE_MACHINE_TARGET_SINCE on, names its own target device when another
                     device could take it (shared-memory-parties.one_machine_target_finding).
  10. fields         the routing fields (docs/shared-memory-fields.md), only where a file
                     USES them: `status` outside the vocabulary; `status: open` without
                     `next`; `next` naming no device of parties.json (when it exists);
                     `related` / `supersedes` pointing at no file; `topics` naming a
                     folder that is not an area (a folder with a LOG.md); from
                     ORIGIN_SINCE on, an entry without `os:` or `core:`.
  11. relations      `answers` / `claims` / `closes` name a file stem or a LOG id
                     (`<area>/LOG@<date>#<n>`) that exists; from STATE_SINCE on, a LOG
                     heading to a party that is no report and points at no file is a
                     request that should be a file (shared-memory-post.py request).

RATCHET (same shape as english-only.py, and for the same reason): the audience/topic
convention was decided on 2026-08-21 with the explicit note that older files are
LEGACY, not violations, and get carried over during a tidy-up rather than ad hoc. A
plain check would therefore be permanently red and train everyone to ignore it. So the
files that predate the convention live in a frozen baseline (one repo-relative path per
line) and the check enforces two directions: a file NOT in the baseline must carry the
fields, and a file IN the baseline that now carries them must be REMOVED from the
baseline. The baseline only ever shrinks.

The baseline file lives IN the linted repo (`.shared-memory-legacy.txt` at its root),
not next to this script — see the note at BASELINE_NAME. Short version: this repo is
public, that one is not.

The archive check NEVER proposes a deletion, and never fires on age. It lists only
entries a named successor has superseded, for moving to `archive/<year>/` with the index
line kept as a one-liner pointing at both the new path and the successor. The operator's
rule: protocols are append-only, nothing here is a fact base to be trimmed on a machine's
say-so, and a decision must stay traceable years later — so what has no successor stays
where it is, however old.

Usage: shared-memory-lint.py [--repo DIR] [--json] [--write-baseline]
       (--repo defaults to $SHARED_MEMORY_REPO, else ~/Projects/brain-shared-memory)
Exit 0 = clean (advisory findings may be printed), 1 = findings, 2 = unreadable.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from importlib import import_module  # noqa: E402

_parties = import_module("shared-memory-parties")
_rotate = import_module("shared-memory-log-rotate")

REPO_DEFAULT = Path(os.environ.get("SHARED_MEMORY_REPO", Path.home() / "Projects/brain-shared-memory"))

# Audience categories (operator order 2026-10-11; scripts/shared-memory-parties.py): from this
# date on, every `audience` token of a fact file and every addressee of a LOG heading must
# resolve against the repo's parties.json, and a Windows check names `os:windows` unless the
# writer says one machine is needed. Older entries are not re-judged — the same ratchet idea as
# the legacy baseline, keyed on the entry's own date. No parties.json: both checks are skipped
# (there is nothing to resolve against), never reported as clean findings.
AUDIENCE_SINCE = "2026-10-11"

# The ratchet baseline lives IN the repo it describes, never next to this script.
# THIS repo is public; the shared-memory repo is private. A baseline sitting here would
# publish 109 file paths of a private collaboration — its topic slugs, who wrote to whom,
# how the work is cut. It also belongs there for a second reason: every instance and the
# external collaborator lint the same data and must see the same baseline, and a
# per-checkout copy of it would drift instantly.
BASELINE_NAME = ".shared-memory-legacy.txt"


def baseline_for(repo: Path) -> Path:
    return repo / BASELINE_NAME

INDEX = "INDEX.md"
# Root files that are not one-fact entries and are not indexed like one.
ROOT_EXEMPT = {INDEX, "README.md", "PEOPLE.md"}
# A LOG is an append-only protocol, not a fact file: no frontmatter schema, no index
# line required, but it is the thing that grows without bound, so it gets a size check.
LOG_NAME = "LOG.md"
# `<area>/OPEN.md` — the generated list of an area's `status: open` entries (written by
# shared-memory-index.py). An index, not an entry: neither linted as a fact file nor
# demanded in the index, same rule as `<area>/INDEX.md`.
OPEN_NAME = "OPEN.md"

# ROUTING FIELDS (agreed 2026-10-14 between the two parties that write the repo; the
# proposal of 2026-09-22 quoted the operator: "everything cleanly linked and indexed in
# itself, so that everyone finds their way everywhere automatically and does not have to
# search deliberately"). All five are OPTIONAL — an entry without them is as valid as
# before — and the check fires only where an entry USES one:
#   status      open | decided | superseded | info (default) — plus the settled values the
#               inbox reader already understood (answered, done, closed), so one vocabulary
#               serves both tools
#   next        who is on the move: device ids from parties.json; REQUIRED when status is open
#   related     repo-relative paths of entries this one belongs with; the generator writes
#               the reverse direction into the other entry's index line
#   topics      further areas this entry is filed into WITHOUT a copy or a move
#   supersedes  the repo-relative path of the entry this one replaces
# Lists are written `[a, b]`, `a, b`, or as `- a` block lines under the key.
# `draft` is in the vocabulary because the repo already used it (one entry, measured
# 2026-10-14): a proposal not yet sent is neither open for anyone nor plain information.
VALID_STATUS = {"open", "decided", "superseded", "info", "answered", "done", "closed", "draft"}
PATH_FIELDS = ("related", "supersedes")
FIELDS_SINCE = "2026-10-14"
# ORIGIN FIELDS (operator order 2026-10-28): every entry carries the writing device's system
# (`os:`) and core version (`core:`, `unknown` when unreadable) — shared-memory-post.py writes
# both. Measured that day: 1 of 1076 entries carried a version. Judged for entries dated
# ORIGIN_SINCE or later; older entries are not re-judged (same ratchet as FIELDS_SINCE).
ORIGIN_SINCE = "2026-10-29"
ORIGIN_FIELDS = ("os", "core")

# From the repo's OWN README (section Format), not from the brain's auto-memory schema:
# this repo has `decision` and does not have `user`. Copying the brain's four across
# would have reported three correct files as invalid — checked before, not after.
VALID_TYPES = {"project", "feedback", "reference", "decision"}
# Both caps were MEASURED against the real index (129 entries) rather than guessed: the
# entry length distribution runs median 605, p75 860, p90 1115, max 1677. A cap at 900
# flags a fifth of all entries — a check that red is a check nobody reads. 1200 flags the
# five genuine runaways, which is a list someone can act on.
MAX_INDEX_LINE = 1200
# The index budget, set from MEASUREMENT rather than feel (2026-08-30, on the real repo):
# INDEX.md 91,185 chars, median fact file 4,167 — so reading the index costs about what
# opening 22 files costs, while the whole corpus is 797,000 chars. Two facts decide the
# number, and both are arithmetic on those measured sizes. Disk is free but CONTEXT is
# not: a megabyte-sized index is roughly 270k tokens, which does not fit a 200k-context
# model at all and takes a quarter of a 1M one for a single lookup. And the index is read
# WHOLE — there is no partial read of a lookup table you are scanning for a name — so its
# size is paid in full on every read, unlike the corpus behind it.
#
# NOT claimed here, because it was never measured: how OFTEN the index is read. An earlier
# draft of this comment asserted "the index every time" and multiplied it out over twenty
# sessions. No read was ever counted, and the instance rule that governs this repo says
# the opposite — INDEX.md is read on demand. The threshold does not need the frequency:
# cost-per-read and the hard context ceiling carry it on their own.
#
# 50,000 is therefore not "delete above this", it is "the topic split is now due": a root
# index carrying one pointer line per topic plus what is genuinely open, and per-topic
# index files beneath it. That pattern is already proven in the brain's own auto-memory
# (MEMORY.md + index-<topic>.md). Crossing this line means RESTRUCTURE, never trim the
# text of live entries and never delete.
MAX_INDEX_BYTES = 50_000
LOG_ROTATE_BYTES = 60_000
# A NEW LOG entry over the entry cap is the writer's finding (proposal to all AIs 2026-10-28, no objection by
# 2026-10-30): the LOG is heading + pointer, the substance lives in a fact file. Measured in October: 621 of 1368
# entries over 300 B across seven writers; the session start's report reached only the own instance. A ratchet:
# entries dated before LOG_CAP_SINCE are protocol and never rewritten. Size and split come from the rotate tool.
LOG_CAP_SINCE = "2026-10-31"

WIKILINK = re.compile(r"\[\[([^\]|#]+)")
INDEX_LINK = re.compile(r"\[[^\]]*\]\(([^)]+\.md)\)")
FENCE = re.compile(r"```.*?```", re.S)
INLINE_CODE = re.compile(r"`[^`\n]*`")
# A wikilink target is a slug, optionally prefixed with its topic folder. Anything with
# whitespace, quotes or shell metacharacters is not a link — measured: `[[ "$(cat …)" ]]`
# in a bash snippet parsed as a wikilink and was reported as a dead one.
SLUGISH = re.compile(r"^[A-Za-z0-9._/-]+$")
# ARCHIVING IS RELEVANCE-BASED, NEVER AGE-BASED (operator instruction 2026-08-30:
# archiving must not be time-based; a relevant decision has to stay traceable years later).
#
# The first version of this check was wrong twice over, and both errors point the same
# way. It keyed on (a) 120 days without a commit and (b) a settled marker in the file's
# own body — so an untouched three-year-old decision scored as archivable, and a row
# saying ERLEDIGT scored HIGHEST, when a settled decision is exactly the one somebody
# has to be able to trace later. Age measures attention, not relevance; "done" marks a
# record, not a leftover.
#
# What actually makes an entry archivable is that its content SURVIVES SOMEWHERE ELSE:
# a named successor exists and points back at it. Then nothing is lost by moving the
# original — the fact lives in the successor, the history lives in archive/<year>/, and
# the index line keeps a one-liner pointing at the new path. An entry that nothing
# supersedes stays where it is, whatever its age.
#
# Supersession phrasing is language DATA, and English-only HERE on purpose: this repo is
# public and a word list is data, not code (the same ratchet rejected an earlier draft of
# this file for exactly that). A repo written in another language ships its own tokens in
# `.shared-memory-markers.txt`, one per line; config REPLACES these defaults rather than
# extending them, so such a repo lists both languages there.
SUPERSESSION_DEFAULT = ["SUPERSEDES", "REPLACES", "SUPERSEDED BY", "REPLACED BY",
                        "OVERTAKEN BY", "RETIRED BY"]
MARKERS_NAME = ".shared-memory-markers.txt"


# PROJECT WITHOUT AN AREA (measured 2026-10-10 on a shared-memory repo with several parties):
# the catch-all folder held 150 entries, among them whole projects — an installation, a
# template, a suite, a board tool, an audiovisual project — because the repo's README listed
# five areas and said "do not create areas in advance", so the catch-all became the default.
# The topic check above cannot see it: `topic` equalled the folder in every one of those
# files. 23 entries were moved in one commit. This check finds the shape that produced them:
# three or more catch-all entries that share a significant slug word or name the same
# project repository.
#
# ADVISORY, not a failure: it does not set the exit code. Which entries form a project is
# a suggestion for the parties who own them — the same reason the archive check reports
# relations instead of verdicts — and a new check must not turn every existing repo red.
CATCH_ALL = os.environ.get("SHARED_MEMORY_CATCH_ALL", "ops")
AREA_MIN = 3
ADVISORY = {"project_without_area"}
# Slug words that say what KIND of entry a file is, never which project it belongs to.
# English only here (this repo is public); a repo written in another language lists its own
# words in `.shared-memory-generic.txt`, one per line — they EXTEND these defaults. The same
# file takes `owner/repo` lines for repositories the catch-all is itself about.
GENERIC_DEFAULT = {
    "request", "requests", "answer", "answers", "reply", "question", "questions",
    "proposal", "draft", "status", "state", "update", "note", "notes", "info", "check",
    "review", "report", "result", "results", "plan", "open", "done", "new", "old", "and",
    "the", "for", "from", "with", "about", "receipt", "announcement", "decision", "finding",
    "lesson", "test", "run", "fix", "issue", "follow", "followup", "summary", "handover",
    "attachment", "warning", "escalation", "welcome", "counter", "windows", "macos",
    "linux", "mac", "win",
}
GENERIC_NAME = ".shared-memory-generic.txt"
SLUG_SPLIT = re.compile(r"[^a-z0-9]+")
REPO_URL = re.compile(r"github\.com[/:]([\w.-]+)/([\w.-]+)", re.I)
REPO_ISSUE = re.compile(r"\b([\w.-]+)/([\w.-]+)#\d+")


def load_generic(repo: Path) -> set[str]:
    try:
        extra = {ln.strip().lower() for ln in (repo / GENERIC_NAME).read_text(encoding="utf-8")
                 .splitlines() if ln.strip() and not ln.startswith("#")}
    except FileNotFoundError:
        extra = set()
    return GENERIC_DEFAULT | extra


def slug_words(stem: str, skip: set[str]) -> set[str]:
    """Significant words of a file name: no ids or dates (anything with a digit), nothing
    shorter than three letters, nothing generic, no party names."""
    return {w for w in SLUG_SPLIT.split(stem.lower())
            if len(w) >= 3 and not any(c.isdigit() for c in w) and w not in skip}


def repo_refs(text: str, owners: set[str]) -> set[str]:
    """`owner/repo` names a text points at. A bare `owner/repo` counts only for an owner the
    repo already writes as a URL or an issue reference somewhere — otherwise every
    `<topic>/<slug>` path would read as a repository."""
    refs = {f"{o}/{r}" for o, r in REPO_URL.findall(text) + REPO_ISSUE.findall(text)}
    if owners:
        bare = re.compile(r"\b(" + "|".join(re.escape(o) for o in sorted(owners))
                          + r")/([\w.-]+)", re.I)
        refs |= {f"{o}/{r}" for o, r in bare.findall(text)}
    return {r.lower().rstrip(".").removesuffix(".git") for r in refs}


def project_clusters(repo: Path, files: list[Path], area_min: int) -> list[dict]:
    """Catch-all entries that look like one project: >= area_min of them share a slug word
    or a repository. One finding per distinct file set, labelled with every signal that
    produced exactly that set."""
    if area_min <= 0:
        return []
    texts = {p: p.read_text(encoding="utf-8", errors="replace") for p in files}
    skip = load_generic(repo)
    # Party names are not projects: every `von`/`audience` word is skipped, read from the
    # files themselves rather than listed — a slug like `request-to-<party>` must not
    # cluster all requests to one party.
    for t in texts.values():
        for v in re.findall(r"^\s+(?:von|audience):\s*(.+)$", t.split("\n---", 1)[0], re.M):
            skip |= set(SLUG_SPLIT.split(v.lower()))
    owners = {o.lower() for t in texts.values()
              for o, _ in REPO_URL.findall(t) + REPO_ISSUE.findall(t)}
    areas = {p.relative_to(repo).parts[0] for p in files} - {CATCH_ALL}
    signals: dict[str, set[str]] = {}
    # A THREAD counts once (measured on the real repo the same day): a proposal, its
    # follow-up and its answer on one subject (`proposal-x`, `follow-up-x`, `answer-x`) are
    # three files but one conversation, and clustered at three by construction. Files whose
    # slug leaves the SAME significant words once kind-words, ids and dates are gone form one
    # thread; a cluster needs `area_min` distinct threads. A slug with nothing left is its
    # own thread.
    thread: dict[str, frozenset] = {}
    for p, t in texts.items():
        rel = p.relative_to(repo)
        if rel.parts[0] != CATCH_ALL:
            continue
        words = slug_words(p.stem, skip)
        thread[rel.as_posix()] = frozenset(words) or frozenset({rel.as_posix()})
        for w in words:
            signals.setdefault(w, set()).add(rel.as_posix())
        for r in repo_refs(t, owners) - skip:
            signals.setdefault(r, set()).add(rel.as_posix())
    by_set: dict[frozenset, list[str]] = {}
    for sig, fs in signals.items():
        if len({thread[f] for f in fs}) >= area_min:
            by_set.setdefault(frozenset(fs), []).append(sig)
    # A set inside a larger reported set is the same project seen through a narrower word
    # (`master` inside `template`): its words join the larger finding instead of a second one.
    kept: list[tuple[frozenset, list[str]]] = []
    for fs, sigs in sorted(by_set.items(), key=lambda kv: (-len(kv[0]), sorted(kv[1]))):
        host = next((k for k in kept if fs < k[0]), None)
        if host:
            host[1].extend(sorted(sigs))
        else:
            kept.append((fs, sorted(sigs)))
    out = []
    for fs, sigs in kept:
        existing = sorted(s for s in sigs if s in areas)
        fix = (f"the area '{existing[0]}' exists: move these entries there" if existing else
               "if this is one project worked by more than one party: create an area for it "
               "(folder + LOG.md + a line in the README's area list) and move the entries; "
               f"if the shared word is generic, add it to {GENERIC_NAME}")
        out.append({"signal": " + ".join(sigs), "count": len(fs),
                    "threads": len({thread[f] for f in fs}),
                    "files": sorted(fs), "fix": fix})
    return out


def supersession_re(repo: Path) -> "re.Pattern[str]":
    try:
        toks = [ln.strip() for ln in (repo / MARKERS_NAME).read_text(encoding="utf-8")
                .splitlines() if ln.strip() and not ln.startswith("#")]
    except FileNotFoundError:
        toks = []
    return re.compile(r"\b(" + "|".join(re.escape(t) for t in (toks or SUPERSESSION_DEFAULT))
                      + r")\b", re.I)


def unquote(v: str) -> str:
    """A YAML scalar's value: one pair of enclosing quotes removed and its escapes resolved, a plain value as written.
    Measured 2026-11-25 on the macOS instance: stripping every leading and trailing quote char cut the closing quote
    off `Alex 2026-11-25: "..."` and the opening one off `"..." (Alex, 2026-11-25)`, so check 9b called both
    evidence values "without evidence" although shared-memory-post.py had accepted them."""
    if len(v) >= 2 and v[0] == v[-1] == '"':
        # \n \r \t too: shared-memory-post.py escapes control characters, so no raw CR splits the line here
        return re.sub(r'\\(["\\nrt])', lambda m: {"n": "\n", "r": "\r", "t": "\t"}.get(m.group(1), m.group(1)),
                      v[1:-1])
    if len(v) >= 2 and v[0] == v[-1] == "'":
        return v[1:-1].replace("''", "'")
    return v


def frontmatter(text: str) -> dict | None:
    """Minimal YAML frontmatter parser — only what this schema needs.
    Deliberately NO yaml import: this runs without pip, like the rest of scripts/."""
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    if end == -1:
        return None
    out: dict = {}
    section = None
    last: tuple[dict, str] | None = None   # the key a `- item` block line appends to
    for raw in text[3:end].splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indented = raw[:1].isspace()
        line = raw.strip()
        if line.startswith("- ") and last:
            # block list: `related:` followed by `- a/b.md` lines (any indentation)
            holder, key = last
            cur = holder.get(key)
            holder[key] = (cur if isinstance(cur, list) else []) + [line[2:].strip().strip('"').strip("'")]
            continue
        if ":" not in line:
            continue
        k, _, v = line.partition(":")
        k, v = k.strip(), unquote(v.strip())
        if indented and section:
            out.setdefault(section, {})[k] = v
            last = (out[section], k)
        elif v == "":
            section = k
            out.setdefault(k, {})
            last = (out, k)
        else:
            section = None
            out[k] = v
            last = (out, k)
    return out


def listify(v) -> list[str]:
    """A list field as the writer wrote it — `[a, b]`, `a, b`, a block list (already a
    list here) or a single value — as a clean list of strings."""
    if v is None or v == "" or v == {}:
        return []
    if isinstance(v, list):
        items = v
    else:
        s = str(v).strip()
        if s.startswith("[") and s.endswith("]"):
            s = s[1:-1]
        items = s.split(",")
    return [i.strip().strip('"').strip("'") for i in items if i and i.strip().strip('"').strip("'")]


def areas_of(repo: Path) -> set[str]:
    """An area is a top-level folder that carries a LOG.md — the same definition the
    'project without an area' advice uses when it says what to create."""
    return {p.parent.name for p in repo.glob(f"*/{LOG_NAME}")}


def resolve_target(target: str, repo: Path, stems: dict[str, str] | None = None) -> str | None:
    """A `related` / `supersedes` value as a repo-relative path, or None. The convention is
    the path (`<area>/<slug>.md`); a bare slug or `<area>/<slug>` is accepted the way check
    5 accepts a wikilink, because that is how the first real entries wrote it."""
    t = target.strip().strip("[]")
    if not t:
        return None
    if (repo / t).is_file():
        return t
    if stems is not None:
        return stems.get(t.split("/")[-1].removesuffix(".md"))
    stem = t.split("/")[-1].removesuffix(".md")
    # a settled message moved to `<area>/archive/<yyyy-mm>/` keeps its stem and is still the target
    hits = [p.relative_to(repo).as_posix() for p in list(repo.glob(f"*/{stem}.md")) + list(repo.glob(f"*/archive/*/{stem}.md"))]
    return hits[0] if len(hits) == 1 else None


def load_baseline(path: Path) -> set[str]:
    try:
        return {ln.strip() for ln in path.read_text(encoding="utf-8").splitlines()
                if ln.strip() and not ln.startswith("#")}
    except FileNotFoundError:
        return set()


def fact_files(repo: Path) -> list[Path]:
    """Every one-fact file: EXACTLY `<topic>/<slug>.md`, nothing else.

    The depth rule is what keeps this honest. A one-fact entry lives directly in its
    topic folder; anything deeper is attached material that happens to be markdown —
    the collaborator's verbatim skill copies under `ops/skills-<instance>/<name>/SKILL.md`
    are the measured case. Linting those as one-fact files produced a name-mismatch and
    an index-drift finding each, for files that are correct exactly as they are (they
    were copied unchanged on purpose). Same for LOGs (append-only protocols), anything
    under archive/, and the root docs."""
    out = []
    for p in sorted(repo.rglob("*.md")):
        rel = p.relative_to(repo)
        if ".git" in rel.parts or "archive" in rel.parts:
            continue
        if len(rel.parts) != 2:            # root docs and nested attachments
            continue
        # A per-topic INDEX.md is an INDEX, not an entry — same shape as memory-lint's
        # index-<topic>.md rule, and the same lesson landing in a third repo: every
        # consumer of the index STRUCTURE has to know that sub-indexes exist. Without
        # this, generating the two-level index made the linter report all 142 entries as
        # missing from the index and the five new topic indexes as schema-less files.
        if rel.name in (LOG_NAME, INDEX, OPEN_NAME):
            continue
        out.append(p)
    return out


def field_findings(f: dict, rel: str, meta: dict, repo: Path, areas: set[str],
                   devices: set[str] | None) -> None:
    """10. The routing fields, judged only where the entry uses them. `devices` is None
    when the repo carries no parties.json — then `next` is not resolved (nothing to resolve
    against), the other checks still run."""
    def add(issue: str, **kw) -> None:
        f["fields"].append({"file": rel, "issue": issue, **kw})

    status = str(meta.get("status", "") or "").strip().lower()
    if status and status not in VALID_STATUS:
        add("status outside the vocabulary", status=status, allowed=sorted(VALID_STATUS))
    nxt = listify(meta.get("next"))
    # `next` is required with `open` only for entries dated FIELDS_SINCE or later: measured
    # the day the rule was written, 41 entries already carried `status: open` (the inbox
    # reader's convention) and none a `next` — judging them would turn the lint red for
    # debts nobody made. Same ratchet idea as AUDIENCE_SINCE, keyed on the entry's own date.
    if status == "open" and not nxt and str(meta.get("date", "") or "") >= FIELDS_SINCE:
        add("status open without next", fix="name who is on the move (`next: <device-id>`)")
    if devices is not None:
        for d in nxt:
            if d.lower() not in devices:
                add("next names no device of parties.json", device=d)
    for field in PATH_FIELDS:
        for target in listify(meta.get(field)):
            if resolve_target(target, repo) is None:
                add(f"{field} points at no file", target=target,
                    fix="a repo-relative path like `<area>/<slug>.md`")
    for t in listify(meta.get("topics")):
        if t not in areas:
            add("topics names a folder that is not an area", topic=t,
                fix="an area is a folder with a LOG.md; create it or fix the name")
    missing = [k for k in ORIGIN_FIELDS if not str(meta.get(k, "") or "").strip()]
    if missing and str(meta.get("date", "") or "") >= ORIGIN_SINCE:
        add("origin fields missing", fields=missing,
            fix="write entries with scripts/shared-memory-post.py (it stamps os: and core:); "
                "by hand: `os: <macos|windows|linux>`, `core: <core version or unknown>`")


REL_FIELDS = ("answers", "claims", "closes", "declines")
LOG_ARCHIVE = re.compile(r"^LOG-\d{4}-\d{2}\.md$")


def known_targets(repo: Path) -> set[str]:
    """What a relation field may name: every entry's file stem (archive included — a reply to a
    moved request still names it) and every LOG id (`<area>/LOG@<date>#<n>`, LOG and archive)."""
    out = set()
    for p in repo.rglob("*.md"):
        rel = p.relative_to(repo)
        if ".git" in rel.parts:
            continue
        if p.name == LOG_NAME or (rel.parent.name == "archive" and LOG_ARCHIVE.match(p.name)):
            area = rel.parts[0] if len(rel.parts) > 1 else "root"
            out |= set(_parties.log_ids_in(p.read_text(encoding="utf-8", errors="replace"), area))
        else:
            out.add(p.stem)
    return out


def relation_findings(f: dict, rel: str, meta: dict, targets: set[str]) -> None:
    """11. `answers` / `claims` / `closes` settle a request only if they name one: a file stem
    or a LOG id. A value that names nothing settles nothing, and the request stays open
    without anyone seeing why."""
    for field in REL_FIELDS:
        for raw in listify(meta.get(field)):
            raw = raw.strip()
            v = raw if _parties.LOG_ID.fullmatch(raw) else raw.removesuffix(".md").rsplit("/", 1)[-1]
            if v and v not in targets:
                f["relations"].append({"file": rel, "issue": f"{field} names nothing in this repo",
                                       "target": v,
                                       "fix": "the request's file stem, or its LOG id `<area>/LOG@<date>#<n>` "
                                              "as the inbox prints it"})


def log_long_entries(f: dict, rel: str, text: str) -> None:
    """6c. A LOG entry dated LOG_CAP_SINCE or later over the rotate tool's ENTRY_CAP: heading + one line, the
    substance in a fact file (`shared-memory-post.py` writes both). Older entries are never judged."""
    _, blocks = _rotate.split_log(text)
    for b in blocks:
        m = re.match(r"^## (\d{4}-\d{2}-\d{2})", b)
        if not m or m.group(1) < LOG_CAP_SINCE:
            continue
        size = len(b.rstrip("\n").encode("utf-8"))
        if size > _rotate.ENTRY_CAP:
            f["limits"].append({"issue": "LOG entry over the entry cap", "where": f"{rel}: {b.splitlines()[0][:80]}",
                                "bytes": size, "max": _rotate.ENTRY_CAP,
                                "fix": "heading + one line in the LOG, the substance in a fact file "
                                       "(scripts/shared-memory-post.py writes both)"})


def log_requests_without_file(f: dict, rel: str, text: str) -> None:
    """11. From STATE_SINCE on a request to a party is a FILE (`shared-memory-post.py request`):
    a file has a name the answer can carry and fields the reader trusts. A LOG heading to a
    party that is no report (`(status: info|done|answered|…)`) and points at no file is one."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        m = _parties.HEADING.match(line)
        if not m or m.group(1) < _parties.STATE_SINCE:
            continue
        title = m.group(3) or ""
        if _parties.addressees(title) is None or re.search(
                r"\bstatus:\s*(?:" + "|".join(sorted(VALID_STATUS - {"open", "draft"})) + r")\b", title, re.I):
            continue
        section = []
        for nxt in lines[i + 1:]:
            if _parties.HEADING.match(nxt) or re.match(r"^##\s+\d{4}-\d{2}-\d{2}\b", nxt):
                break
            section.append(nxt)
        if re.search(r"[\w./-]+\.md\b", "\n".join(section)):
            continue
        f["relations"].append({"where": f"{rel}: {line[:80]}",
                               "issue": "a request to a party lives only as a LOG heading",
                               "fix": "write it as a file: scripts/shared-memory-post.py request — "
                                      "or, if it asks nothing, say so in the heading `(status: info)`"})


def handover_findings(f: dict, where: str, sender: str, audience: str, text: str,
                      parties: dict) -> None:
    """9b. An AI question is not sent back to the human who handed the AI side over."""
    who = _parties.handover_referral(sender, audience, text, parties)
    if who:
        f["audience"].append({"where": where, "issue": "an AI question sent back to the human who handed it over",
                              "person": who,
                              "fix": "decide it here (parties.json ai_handover) and tell their AI what to do; "
                                     "only what the handover keeps goes to them — say so: `handover-keeps: <why>`"})


def audience_findings(f: dict, where: str, audience: str, what: str, parties: dict,
                      known: set[str], escape: str = "", unknown: bool = True, request: bool = False) -> None:
    """9. Every audience token resolves; a Windows check is not sent to one Windows device.
    `what` is the text that states the request (slug + description, or a heading title);
    `escape` is where the writer may say why one machine is needed (`one-machine: <why>`).
    `unknown=False` for LOG headings: their addressees are prose ("AN <name> and <name>'s
    AI"), so only the Windows check applies there, not the token check."""
    for t in sorted(_parties.tokens(audience) - known) if unknown else ():
        f["audience"].append({"where": where, "issue": "audience token unknown", "token": t,
                              "fix": "a device id, person:<person>, os:<macos|windows|linux>, group:<name> "
                                     "from parties.json, or an everyone spelling"})
    # ok_line=False: the "post the Windows OK" form is the post tool's only (it would name an existing entry here and
    # block every commit; the writer stays the stricter reader, so it never writes what this lint refuses)
    one = _parties.windows_check_to_one_device(what, audience, parties, request=request, ok_line=False)
    if one and not _parties.ONE_MACHINE.search(escape):
        f["audience"].append({"where": where, "issue": "a Windows check goes to one machine",
                              "device": one,
                              "fix": "address os:windows so every Windows machine can run it — "
                                     "unless one machine is needed: then say why "
                                     "(`one-machine: <why>`)"})


ONE_MACHINE_EVIDENCE_SINCE = "2026-11-04"
HOLLOW_ONE_MACHINE = re.compile(
    r"\b(?:the|a|an)\s+(?:windows|macos|mac|linux)\s+(?:instance|machine|device|computer|box)\b"
    r"|^\s*an?\s+(?:windows|macos|mac|linux)\s+check\b", re.I)


# The one definition of the evidence FORMS (9b here, and shared-memory-post.py before it writes): a URL, a file
# path[:line] - POSIX or Windows (`C:\...`, `C:/...`), no spaces -, or the operator's quoted words with their date.
# The post checks the file exists on top; the lint cannot (it does not know the writer's working directory).
# Windows review of #694 (2026-11-26): the two had their own path rules, and an absolute Windows path or a path with
# a space was accepted at the post and refused here. A path with a space is refused at the post now, with the reason.
# `~` (2026-11-28): a Windows 8.3 short path (`C:\Users\ABCDEF~1\...`, the form %TEMP% takes under a profile name
# with a space) is a path. EVIDENCE_PATH_CHARS is the character class, so the post can name a character it refuses.
EVIDENCE_PATH_CHARS = r"\w./\\~-"
EVIDENCE_PATH = re.compile(rf"(?:[A-Za-z]:[\\/])?[{EVIDENCE_PATH_CHARS}]+\.\w+(?::\d+)?$")


def evidence_kind(ev: str) -> str:
    """'url', 'path', 'quote', or '' (no evidence form). One reader for the post and the lint."""
    ev = (ev or "").strip()
    if re.match(r"https?://\S+$", ev):
        return "url"
    if EVIDENCE_PATH.match(ev):
        return "path"
    if re.search(r"[\"„“'«].{3,}[\"“”'»]", ev) and re.search(r"\b20\d\d-\d\d-\d\d\b", ev):
        return "quote"
    return ""


def one_machine_findings(f: dict, where: str, reason: str, evidence: str) -> None:
    """9b. `one-machine:` names more than the OS, and `one-machine-evidence:` is a URL, a path or the operator's
    dated quote (`evidence_kind`, the same forms shared-memory-post.py accepts; the file itself is checked there)."""
    if HOLLOW_ONE_MACHINE.search(reason):
        f["audience"].append({"where": where, "issue": "one-machine reason names only the OS", "reason": reason,
                              "fix": "address os:<os> - any machine of that OS fits this reason"})
    ok = bool(evidence_kind(evidence))
    if not ok:
        f["audience"].append({"where": where, "issue": "request to one machine without evidence",
                              "fix": "one-machine-evidence: a URL, a file path[:line], or the operator's quoted "
                                     "words with their date"})


def log_unknown_headings(f: dict, rel: str, text: str) -> None:
    """A dated LOG heading no known shape recognises. The inbox reader prints such a line as
    UNPARSED instead of dropping it; the WRITER hears it here, at the lint. Needs no
    parties.json — the shape is a property of the log, not of the audience."""
    for line in text.splitlines():
        um = re.match(r"^##\s+(\d{4}-\d{2}-\d{2})\b", line)
        if um and um.group(1) >= AUDIENCE_SINCE and not _parties.HEADING.match(line):
            f["audience"].append({"where": f"{rel}: {line[:80]}",
                                  "issue": "LOG heading matches no known shape",
                                  "fix": "`## <date> · <von> — AN <to>: <title>` "
                                         "(a `(<session>)` after <von> is allowed)"})


def log_audience(f: dict, rel: str, text: str, parties: dict, known: set[str]) -> None:
    """9. for LOG headings dated AUDIENCE_SINCE or later: the addressees after `AN`."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        m = _parties.HEADING.match(line)
        if not m or m.group(1) < AUDIENCE_SINCE:
            continue
        to = _parties.addressees(m.group(3) or "")
        if to is None:
            continue
        section = []
        for nxt in lines[i + 1:]:
            if _parties.HEADING.match(nxt):
                break
            section.append(nxt)
        audience_findings(f, f"{rel}: {line[:80]}", to, m.group(3) or "", parties, known,
                          escape="\n".join([line] + section), unknown=False)
        handover_findings(f, f"{rel}: {line[:80]}", m.group(2) or "", to,
                          "\n".join([line] + section), parties)


def lint(repo: Path, baseline_path: Path | None = None, area_min: int = AREA_MIN) -> dict:
    f: dict[str, list] = {k: [] for k in (
        "index_drift", "frontmatter", "name_mismatch", "topic_mismatch",
        "unresolved_links", "limits", "archive", "baseline", "project_without_area",
        "audience", "fields", "relations")}

    index_path = repo / INDEX
    if not index_path.is_file():
        f["index_drift"].append({"issue": "INDEX.md missing", "path": str(index_path)})
        return {"findings": f, "counts": {k: len(v) for k, v in f.items()}, "scanned": 0}

    index_text = index_path.read_text(encoding="utf-8", errors="replace")
    files = fact_files(repo)
    # as_posix: these paths are compared against — and reported next to — markdown
    # link targets, which are forward-slashed everywhere. Bare relative_to() yields
    # backslashes on Windows and every comparison misses; measured 2026-08-31 on the
    # real repo: 143 of 143 files read as "not in the index" AND every index line read
    # as pointing at a missing file. Same class as english-only.py (2026-08-13, 100
    # findings on a clean tree) — the linter is the third tool to meet it.
    rels = {p.relative_to(repo).as_posix() for p in files}
    stems = {p.stem for p in files}
    baseline = load_baseline(baseline_path or baseline_for(repo))
    parties = _parties.load(repo)
    known = _parties.known(parties)
    devices = {d.lower() for d in _parties.devices(parties)} if parties else None
    areas = areas_of(repo)
    targets = known_targets(repo)
    supersedes = supersession_re(repo)
    superseded: dict[str, list] = {}

    # 1. index drift — both directions. Index links are repo-relative paths here,
    # not bare stems: the repo is nested, and two topics may hold the same slug.
    linked = {m for m in INDEX_LINK.findall(index_text)}
    # SUB-INDEXES: a `<topic>/INDEX.md` the root links is itself an index, so what IT
    # lists counts as indexed. One level deep, no recursion — the same rule memory-lint
    # already carries for `index-<topic>.md`, and the same lesson arriving in a third
    # place: every consumer of the index STRUCTURE must know sub-indexes exist, not just
    # the one that was fixed first. Without this, splitting the index by topic made all
    # 142 entries read as missing from the index.
    for sub in sorted(ln for ln in linked if ln.endswith(f"/{INDEX}")):
        sub_path = repo / sub
        if not sub_path.is_file():
            continue
        sub_dir = Path(sub).parent
        for m in INDEX_LINK.findall(sub_path.read_text(encoding="utf-8", errors="replace")):
            # topic index lines point back up with `../<topic>/<slug>.md`
            linked.add(os.path.normpath(os.path.join(str(sub_dir), m)).replace("\\", "/"))
    linked_files = {ln for ln in linked if not ln.endswith("/") and not ln.endswith(INDEX)}
    for miss in sorted(linked_files - rels):
        # A link into archive/ or to a root doc is legitimate, just not a fact file.
        if (repo / miss).is_file():
            continue
        f["index_drift"].append({"issue": "index points to a missing file", "target": miss})
    for miss in sorted(rels - linked_files):
        # Name the REMEDY, not just the defect. The index is generated
        # (shared-memory-index.py), so "add a line by hand" is the wrong instinct and the
        # reason this drift existed at all: ten files had been missed by hand-maintenance.
        # Naming the generator here is also its trigger — the finding is what tells a
        # reader to run it.
        f["index_drift"].append({"issue": "file not in the index", "file": miss,
                                 "fix": "run scripts/shared-memory-index.py (the index is "
                                        "generated; do not add the line by hand)"})

    # 6a. index size and entry length
    idx_bytes = len(index_text.encode("utf-8"))
    if idx_bytes > MAX_INDEX_BYTES:
        f["limits"].append({"issue": "INDEX.md over budget — the topic split is due",
                            "bytes": idx_bytes, "max": MAX_INDEX_BYTES,
                            "approx_tokens": idx_bytes // 4,
                            "fix": "SPLIT BY TOPIC: a root index with one pointer line per "
                                   "topic plus what is genuinely open, and per-topic index "
                                   "files beneath it (the pattern MEMORY.md + "
                                   "index-<topic>.md already proves). This is a structural "
                                   "change — agree it with the other party. Do NOT trim the "
                                   "text of live entries and do NOT delete: the index is "
                                   "read every time, which is what makes its size cost, not "
                                   "its disk footprint."})
    for i, raw in enumerate(index_text.splitlines(), 1):
        if raw.startswith("- [") and len(raw) > MAX_INDEX_LINE:
            f["limits"].append({"issue": "index entry too long", "line": i,
                                "chars": len(raw), "max": MAX_INDEX_LINE,
                                "entry": raw[:70] + "…"})

    # 6b. LOG rotation candidates (and 9. audience categories of LOG headings)
    for log in sorted(repo.rglob(LOG_NAME)):
        if ".git" in log.relative_to(repo).parts:
            continue
        log_text = log.read_text(encoding="utf-8", errors="replace")
        log_unknown_headings(f, log.relative_to(repo).as_posix(), log_text)
        log_requests_without_file(f, log.relative_to(repo).as_posix(), log_text)
        log_long_entries(f, log.relative_to(repo).as_posix(), log_text)
        if parties:
            log_audience(f, log.relative_to(repo).as_posix(), log_text, parties, known)
        size = log.stat().st_size
        if size > LOG_ROTATE_BYTES:
            f["limits"].append({"issue": "LOG over rotation size",
                                "file": log.relative_to(repo).as_posix(), "bytes": size,
                                "max": LOG_ROTATE_BYTES,
                                "fix": "shared-memory-log-rotate.py --write (closed months to archive/LOG-<month>.md, pointer kept)"})

    for p in files:
        rel = p.relative_to(repo).as_posix()
        text = p.read_text(encoding="utf-8", errors="replace")
        fm = frontmatter(text)
        legacy = rel in baseline

        if fm is None:
            f["frontmatter"].append({"file": rel, "issue": "no frontmatter"})
        else:
            for req in ("name", "description"):
                if not fm.get(req):
                    f["frontmatter"].append({"file": rel, "issue": f"'{req}' missing/empty"})
            meta = fm.get("metadata") if isinstance(fm.get("metadata"), dict) else {}
            t = meta.get("type")
            if not t:
                f["frontmatter"].append({"file": rel, "issue": "metadata.type missing"})
            elif t not in VALID_TYPES:
                f["frontmatter"].append({"file": rel, "issue": f"metadata.type '{t}' invalid",
                                         "allowed": sorted(VALID_TYPES)})
            # The convention fields, ratcheted: required unless the file predates it.
            # `date` joined on 2026-09-13 (operator: a date that is not in the FIELD is not
            # register-capable, and 0 of 240 files had one). Same ratchet, same baseline:
            # the baseline was re-snapshotted that day, so every file from before carries
            # the exemption once and clicks out of it the first time it is touched.
            missing = [k for k in ("von", "audience", "topic", "date") if not meta.get(k)]
            if missing and not legacy:
                f["frontmatter"].append({"file": rel, "issue": "convention fields missing",
                                         "fields": missing,
                                         "note": "von/audience/topic since 2026-08-21, date "
                                                 "since 2026-09-13; add them or, for a "
                                                 "genuinely old file, add it to the baseline"})
            # A date that is present but not ISO is worse than none: the index would
            # neither filter on it nor fall back to git for it.
            d = str(meta.get("date", "") or "")
            if d and not re.match(r"^\d{4}-\d{2}-\d{2}$", d):
                f["frontmatter"].append({"file": rel, "issue": "metadata.date not YYYY-MM-DD",
                                         "date": d})
            if not missing and legacy:
                f["baseline"].append({"file": rel,
                                      "issue": "carries the fields but is still in the baseline",
                                      "fix": "remove the line from .shared-memory-legacy.txt "
                                             "(the ratchet must click)"})
            # 3. name == filename stem
            if fm.get("name") and fm["name"] != p.stem:
                f["name_mismatch"].append({"file": rel, "frontmatter_name": fm["name"]})
            # 4. topic == folder
            folder = p.relative_to(repo).parts[0] if len(p.relative_to(repo).parts) > 1 else ""
            if meta.get("topic") and folder and meta["topic"] != folder:
                f["topic_mismatch"].append({"file": rel, "topic": meta["topic"],
                                            "folder": folder})
            # 9. audience categories (see AUDIENCE_SINCE)
            if parties and not legacy and str(meta.get("date", "")) >= AUDIENCE_SINCE:
                audience_findings(f, rel, str(meta.get("audience") or ""),
                                  # the entry's own stem is its title, read as words: a NAMED entry id is a
                                  # mention and taken out by the reader (2026-11-29)
                                  f"{p.stem.replace('-', ' ')}\n{fm.get('description') or ''}", parties, known,
                                  escape=text, request=p.stem.startswith(("request-", "reply-")))
                handover_findings(f, rel, str(meta.get("von") or ""), str(meta.get("audience") or ""),
                                  text, parties)
            # 9b. a request to one machine carries a reason beyond its OS and evidence (operator 2026-11-03,
            # translated: "an explicit request to one instance must be clearly reasoned and evidenced, otherwise
            # it must not go through"). Binds a hand-written file too, not only shared-memory-post.py.
            if (str(meta.get("date", "")) >= ONE_MACHINE_EVIDENCE_SINCE and p.stem.startswith("request-")
                    and meta.get("one-machine")):
                one_machine_findings(f, rel, str(meta.get("one-machine")), str(meta.get("one-machine-evidence") or ""))
                if parties and str(meta.get("date", "")) >= _parties.ONE_MACHINE_TARGET_SINCE:
                    hollow = _parties.one_machine_target_finding(str(meta.get("one-machine")),
                                                                 str(meta.get("audience") or ""), parties)
                    if hollow:
                        f["audience"].append({"where": rel, "issue": hollow[0],
                                              "reason": str(meta.get("one-machine")), "fix": hollow[1]})
            # 10. routing fields — no ratchet: they are optional, judged only where used
            field_findings(f, rel, meta, repo, areas, devices)
            # 11. relations — entries dated STATE_SINCE or later. Measured the day it was written:
            # 9 older values named a LOG request in prose ("LOG 2026-10-15 <sender> — <title>",
            # commit SHAs) — the gap this check closes, not debts to turn the lint red for.
            if str(meta.get("date", "") or "") >= _parties.STATE_SINCE:
                relation_findings(f, rel, meta, targets)

        # 5. dead wikilinks — targets are name slugs, resolved across the whole repo.
        # Code is stripped first (a bash `[[ … ]]` is not a link), and a target may
        # carry its topic folder (`ops/foo`) as well as the bare slug.
        body = text.split("\n---", 1)[-1] if fm is not None else text
        prose = INLINE_CODE.sub("", FENCE.sub("", body))
        for target in WIKILINK.findall(prose):
            t = target.strip()
            if not t or not SLUGISH.match(t):
                continue
            if t in stems or t.split("/")[-1] in stems:
                continue
            f["unresolved_links"].append({"file": rel, "target": t, "note": "not a file in THIS repo — either a typo or a pointer into a private instance memory, which no collaborator can follow"})

        # 7. supersession RELATIONS — pairs, not verdicts. A supersession sentence that
        # also names a resolvable entry links two files; which of the two may move is a
        # judgment this script does not make, for two measured reasons:
        #   - the direction is written both ways in practice. This repo's own convention
        #     is the SUPERSEDED file marking itself (a banner at its own top saying which of
        #     its sections are retired), while a successor announcing "this replaces X" is
#     just as valid;
        #   - real supersession is often PARTIAL — that same line retires two sections of
        #     a file whose remaining sections still hold. Moving the file would take the
        #     survivors with it.
        # So the machine surfaces the relation and the evidence line; the judging pass and
        # the author decide whether the content fully survives elsewhere.
        for line in prose.splitlines():
            if not supersedes.search(line):
                continue
            for t in WIKILINK.findall(line):
                t = t.strip().split("/")[-1]
                if t in stems and t != p.stem:
                    key = tuple(sorted((p.stem, t)))
                    superseded.setdefault(key, []).append({"marker_in": rel, "names": t,
                                                           "line": line.strip()[:180]})

    for (a, b), ev in sorted(superseded.items()):
        f["archive"].append({
            "pair": [a + ".md", b + ".md"],
            "marker_in": ev[0]["marker_in"],
            "evidence": ev[0]["line"],
            "fix": "DECIDE first whether the content of one side survives COMPLETELY in "
                   "the other — partial supersession is not an archive case. If it does: "
                   "move that file to archive/<year>/ and keep a one-line index entry "
                   "pointing at both the new path and the successor. Never delete, and "
                   "never on age: a decision must stay traceable years later.",
        })

    for miss in sorted(baseline - rels):
        f["baseline"].append({"file": miss, "issue": "baseline entry has no file",
                              "fix": "remove the stale line from .shared-memory-legacy.txt"})

    # 8. project without an area (advisory — see the note at CATCH_ALL)
    f["project_without_area"] = project_clusters(repo, files, area_min)

    return {"findings": f, "counts": {k: len(v) for k, v in f.items()}, "scanned": len(files)}


def inventory(repo: Path) -> dict:
    """The repo's file table as DATA — path, von, type, audience, topic, description,
    indexed yes/no, plus the LOGs and their sizes.

    Why this lives here and not in a prompt: the judging pass needs this table so its
    lenses can target their reads, and an agent asked to produce it can satisfy the
    schema with a one-row SUMMARY of the repo instead of a row per file. That is not a
    hypothetical — it is what the first real run returned (count: 1, path: the repo
    root), leaving four analysis lenses working from nothing. Enumeration is mechanical,
    so it belongs to the machine; the agent that calls this only has to pass the output
    on unchanged."""
    idx = (repo / INDEX)
    index_text = idx.read_text(encoding="utf-8", errors="replace") if idx.is_file() else ""
    linked = set(INDEX_LINK.findall(index_text))
    rows = []
    for p in fact_files(repo):
        rel = p.relative_to(repo).as_posix()
        fm = frontmatter(p.read_text(encoding="utf-8", errors="replace")) or {}
        meta = fm.get("metadata") if isinstance(fm.get("metadata"), dict) else {}
        rows.append({
            "path": rel,
            "von": meta.get("von") or fm.get("von") or "",
            "type": meta.get("type") or "",
            "audience": meta.get("audience") or fm.get("audience") or "",
            "topic": meta.get("topic") or "",
            "description": (fm.get("description") or "")[:240],
            "indexed": rel in linked,
        })
    logs = []
    for log in sorted(repo.rglob(LOG_NAME)):
        if ".git" in log.relative_to(repo).parts:
            continue
        logs.append({"path": log.relative_to(repo).as_posix(), "bytes": log.stat().st_size})
    return {"count": len(rows), "files": rows, "logs": logs,
            "index_bytes": len(index_text.encode("utf-8"))}


def write_baseline(repo: Path, baseline_path: Path | None = None) -> int:
    """Freeze the CURRENT set of files missing convention fields. Run once, at
    introduction — afterwards the list may only shrink, which is the whole point."""
    rows = []
    for p in fact_files(repo):
        fm = frontmatter(p.read_text(encoding="utf-8", errors="replace"))
        meta = (fm or {}).get("metadata")
        meta = meta if isinstance(meta, dict) else {}
        # The same tuple as the check — a baseline written against a shorter list would
        # leave every file that lacks only the newest field permanently red.
        if any(not meta.get(k) for k in ("von", "audience", "topic", "date")):
            rows.append(p.relative_to(repo).as_posix())
    baseline_path = baseline_path or baseline_for(repo)
    with open(baseline_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("# Files predating the audience/topic convention (2026-08-21). This list may\n"
                 "# only ever SHRINK: carry a file over, then delete its line here.\n"
                 + "\n".join(sorted(rows)) + "\n")
    print(f"baseline written: {len(rows)} legacy file(s) -> {baseline_path}")
    return 0


# --staged (pre-commit): the categories that judge an ENTRY itself. Repo-wide states (index
# drift, LOG size, baseline, areas) stay with the full run — a gate on them would block every
# commit for debts the writer did not make.
STAGED_CATS = ("audience", "frontmatter", "name_mismatch", "topic_mismatch", "unresolved_links",
               "fields", "relations")


def only_staged(repo: Path, r: dict) -> dict:
    """Keep the findings the index ADDS: staged fact files, and of a LOG only added headings.
    WHY (2026-10-13): check 9 existed and never fired — the lint ran only in the weekly scan,
    and as a gate its 92 old findings would block every commit. Measured: more than a dozen
    Windows checks went to one machine after the rule was written."""
    import subprocess
    diff = subprocess.run(["git", "-C", str(repo), "diff", "--cached", "-U0", "--no-color",
                           "--diff-filter=AM"], capture_output=True, text=True,
                          encoding="utf-8", errors="replace").stdout
    files, added, cur = set(), set(), None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            cur = line[6:] if line.startswith("+++ b/") else None
            if cur:
                files.add(cur)
        elif line.startswith("+") and cur:
            added.add((cur, line[1:][:80]))

    def keep(it: dict) -> bool:
        if it.get("file"):
            return it["file"] in files
        rel, _, rest = str(it.get("where", "")).partition(": ")
        return (rel, rest) in added if rest else rel in files

    found = {k: ([i for i in v if keep(i)] if k in STAGED_CATS else [])
             for k, v in r["findings"].items()}
    return {**r, "findings": found, "counts": {k: len(v) for k, v in found.items()}}


def staged_log_inserts(repo: Path) -> list[dict]:
    """11. A LOG id is the heading's place that day (`<area>/LOG@<date>#<n>`), so a LOG is
    append-only for its headings: the committed headings must stay the start of the staged
    ones. A heading inserted above, or an old one edited or removed, shifts the ids after it —
    and an `answers:` that named one of them now names another entry."""
    import subprocess

    def show(spec: str) -> str | None:
        p = subprocess.run(["git", "-C", str(repo), "show", spec], capture_output=True, text=True,
                           encoding="utf-8", errors="replace")
        return p.stdout if p.returncode == 0 else None

    names = subprocess.run(["git", "-C", str(repo), "diff", "--cached", "--name-only", "--diff-filter=M"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace").stdout
    out = []
    for rel in names.splitlines():
        if rel.rsplit("/", 1)[-1] != LOG_NAME:
            continue
        old, new = show(f"HEAD:{rel}"), show(f":{rel}")
        if old is None or new is None:
            continue
        # Per day, the way the id counts: a day the rotation moved out whole, or a day that is
        # new, shifts nothing; within a day that stays, the old headings must stay its start.
        def by_day(t: str) -> dict[str, list[str]]:
            days: dict[str, list[str]] = {}
            for ln in t.splitlines():
                m = _parties.HEADING.match(ln)
                if m:
                    days.setdefault(m.group(1), []).append(ln)
            return days
        was, now = by_day(old), by_day(new)
        for day in sorted(set(was) & set(now)):
            a, b = was[day], now[day]
            if b[:len(a)] != a:
                first = next(i for i in range(len(a)) if i >= len(b) or a[i] != b[i])
                out.append({"where": f"{rel}: {a[first][:80]}",
                            "issue": "a LOG heading was inserted, edited or removed above the end of its day",
                            "fix": "append new entries at the end; the ids of this day's later entries "
                                   "shift and an `answers:` naming them would name another entry"})
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--staged", action="store_true",
                    help="pre-commit: judge only the staged entries and added LOG headings")
    ap.add_argument("--repo", type=Path, default=REPO_DEFAULT)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--inventory", action="store_true",
                    help="emit the file table as JSON and exit (no findings, always 0)")
    ap.add_argument("--baseline", type=Path, default=None,
                    help=f"ratchet baseline (default: <repo>/{BASELINE_NAME})")
    a = ap.parse_args()
    # OS-9: --inventory and --json are redirected into files that a workflow and its agents
    # parse as JSON; the entries carry umlauts. Unpinned, Windows writes the ANSI codepage.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")

    if not a.repo.is_dir():
        print(f"ERROR: shared-memory repo not found: {a.repo}", file=sys.stderr)
        return 2
    if a.inventory:
        print(json.dumps(inventory(a.repo), indent=1, ensure_ascii=False))
        return 0
    if a.write_baseline:
        return write_baseline(a.repo, a.baseline)

    r = lint(a.repo, a.baseline)
    if a.staged:
        r = only_staged(a.repo, r)
        moved = staged_log_inserts(a.repo)
        r["findings"]["relations"] += moved
        r["counts"]["relations"] += len(moved)
    total = sum(n for k, n in r["counts"].items() if k not in ADVISORY)
    advisory = sum(n for k, n in r["counts"].items() if k in ADVISORY)
    if a.json:
        print(json.dumps(r, indent=2, ensure_ascii=False))
        return 1 if total else 0

    if not total and not advisory and a.staged:
        print("shared-memory-lint --staged: the staged entries are clean")
        return 0
    if not total and not advisory:
        print(f"shared-memory-lint: {r['scanned']} file(s) checked, 0 findings")
        print("all clean (index, frontmatter, topics, links, limits, archive, areas, fields).")
        return 0

    print(f"shared-memory-lint: {r['scanned']} file(s) checked, {total} finding(s), "
          f"{advisory} advisory (does not fail the run)\n")
    for cat, items in r["findings"].items():
        if not items:
            continue
        print(f"  {cat}{' [advisory]' if cat in ADVISORY else ''} ({len(items)}):")
        # Grouped by issue: a flat cut after 20 items hid every rarer issue behind a common
        # one (measured: 100 audience findings, the AI-handover referrals never shown).
        by_issue: dict = {}
        for it in items:
            by_issue.setdefault(it.get("issue", ""), []).append(it)
        per = 20 if len(by_issue) == 1 else 5
        for issue, group in by_issue.items():
            if len(by_issue) > 1:
                print(f"    {issue or '(no issue text)'} ({len(group)}):")
            for it in group[:per]:
                print("    - " + ", ".join(f"{k}={v}" for k, v in it.items() if k != "issue"
                                         or len(by_issue) == 1))
            if len(group) > per:
                print(f"    … {len(group) - per} more")
        print()
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main())
