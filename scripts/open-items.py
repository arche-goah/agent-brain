#!/usr/bin/env python3
"""Open items: every unhandled point that concerns this instance — sorted by WHO must act,
LOUDER with every repeat.

WHY (operator correction 2026-10-07, proving brain): the session start listed nine open
shared-memory requests to this instance and six open PRs — and the first reply of the
session relayed none of them ("nine older requests, nothing new since the last start").
The data side had been fixed two days earlier (the open-request list ignores the cursor,
"seen is not done"); the relay side never was. The operator's rule, in English: every
unhandled point that concerns us MUST be reported; if there is truly nothing, say so; a
point an earlier session already reported that is still open keeps being reported —
attention has to rise with every repeat, not fall.

Refined the same day: a wall of open points at session start intimidates, and a session
usually starts for another reason. So the first reply SPLITS them by who has to act:
  * `ai`    — the agent can answer or handle it itself (its own circle: one AI alone, or
              the AIs of several sides). The reply gives the count and asks ONCE whether to
              go ahead — without that OK the agent starts none of it.
  * `human` — it needs the operator directly. Up to three: one short bullet each (what it
              is about, who needs what). More than three: the count, and an offer to list.
  * `standing` — an `ai` (or unclassified) item of a CLASS the operator approved once for
              good (full-audit 2026-10-15 on the Windows instance: an instance carried "requests
              addressed to this machine are handled without asking", and the first reply asked
              anyway, because the core knew no such class). The class and the operator's words
              live in instance data `.claude/rules/open-items-standing.json`; the first reply
              reports these, no question; outward steps start in the second turn. An entry without the operator's
              quoted words and a date is refused with a line — the agent cannot grant itself one.

This script is the ONE list of open points at session start:
  * open shared-memory requests addressed to this instance (shared-memory-inbox --open,
    no cursor, no age window) — in the default shared memory and in every further channel the
    instance is a member of (scripts/shared_channels.py; such an item's id and ref start with
    `<label>:`) — and every open PR under the ecosystem owner (`--owner`; without it the
    owner scripts/eco_owner.py names, the same one the session start passes);
  * per item a class — automatic where the data says it (`circle:` A/C = ai, B/D/E/F =
    human; a request addressed to a human by name = human; a PR = ai), otherwise the
    agent classifies it ONCE (`--classify`), kept per machine in
    .claude-state/open-items-class.json; an item nobody classified is printed as `?` and
    the Stop gate blocks the first reply until it is classified;
  * per item, how many sessions already reported it and since when — a per-machine
    counter in .claude-state/open-items-seen.json, keyed by session id, so a resume or a
    compaction of the same session never counts twice. A session counts only once its
    transcript shows the list reached a human (bootup block, then a real prompt); a hand
    run never counts;
  * items whose move is NOT ours print as `[...|wait]`, quietly, and do not count up: a PR
    we reviewed or commented on after its last commit (or checked at its current head and
    answered in the shared memory, shared_answers.py), a PR in a repo that the shared
    memory's repo-owners.json or instance data (`owners`, the override) gives to someone else
    (repo -> login, or repo -> a device id of the shared memory's parties.json when
    the merger is ANOTHER INSTANCE behind our own login) when no review
    was asked of us, our own PR in such a repo unless someone else spoke after its last
    commit, and any
    item with a dated wait (`waiting`: id -> {until, why} in instance data, or a line
    `waiting-until: YYYY-MM-DD: <why>` in a PR body). On its date it is due, after it louder;
  * a REQUEST from another side in a parked domain is not parked away — parked means not
    worked on, never unanswered; it is listed with how to answer (receipt, state, when);
  * a source that could not be read says so — it never reads as "nothing open";
  * no owner at all (`--owner ""`: eco_owner.py found none — no gh, not logged in, offline
    with no earlier answer) is no failed read: one neutral line says the PRs were not looked
    for and how to name the owner; never a red NOT checked line nothing could clear, never
    "nothing open" (fresh-brain trial 2026-10-31);
  * "nothing open" is said explicitly when both sources were read and nothing is open.
helpers/open-items-gate.cjs (Stop) then checks the first reply against this list.

Items that vanish (answered, merged, closed) take their counter and class with them.
Instance data `.claude/rules/open-items.json`: "parked" (regexes on request topic / PR
repo — parked domains stay on one line, never dropped; an entry may instead be
{"match", "wake_on", "since"}: when a wake_on party — GitHub login or shared-memory `von`
id — moves in that domain after `since`, one operator item asks whether to unpark) and
"humans" (names a request can address the operator by, e.g. "an <name>"), and "pr_owners"
(further GitHub accounts or orgs whose open PRs are listed next to --owner's, e.g. the
operator's personal account when --owner is the org; PR ids stay `<repo>#<n>`, so two
listed owners with a repo of the same name share one id). "devices" adds parked entries
for one machine only: {"<SHARED_MEMORY_SELF id>": {"parked": [...]}}.

Usage:
  open-items.py [--owner <org>] [--hook-input '<SessionStart JSON>'] [--repo <shared-memory>]
  open-items.py --classify '<id>=ai|human[:why]' [...]      (id: as in the hint line, or its file name)
Stdlib only; runs under `python3` or `python` (Windows python.org installer).
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from instance_key import device_parked, is_self, key_for, key_in, self_key  # noqa: E402
from project_dir import resolve_project_dir  # noqa: E402
from shared_answers import checked_head, default_repo, own_open_requests, own_shared_shas, sibling_keys_same_os  # noqa: E402
import shared_channels  # noqa: E402
from merge_ready import merge_ready  # noqa: E402  (one answer for open-items and pr-ball)
import request_done  # noqa: E402  (a request's `done:` condition, measured)
from importlib import import_module  # noqa: E402
_lint = import_module("shared-memory-lint")  # the one frontmatter parser of the shared memory
_parties = import_module("shared-memory-parties")  # the one reader of an addressee
OPTIONAL = re.compile(r"^optional: (.+?); unclaimed - (take it if you can and want)\s+—")
LINE = re.compile(r"^\s*-\s+(\d{4}-\d{2}-\d{2})\s+\[([^\]]+)\]\s+([^:]+):\s+(.*?)\s*"
                  r"\(([^()]+\.md|(?:[\w.-]+/)?LOG@\d{4}-\d{2}-\d{2}#\d+)\)\s*$")
# The inbox defaults to a 30-day window. An open request does not stop being open because
# it is old — measured 2026-10-07: a 32-day-old request to this instance fell out of the
# start list silently. Age is what the counter shows, not a reason to drop the item.
NO_WINDOW = "36500"
CIRCLE = re.compile(r"^\s+circle:\s*([A-Fa-f])\b", re.M)
AI_CIRCLES = {"A", "C"}  # one AI alone · the AIs of several sides — everything else has a human in it


# A short cache for GitHub calls (`gh ...`) in the brain's .claude-state. Measured 2026-11-16 on the macOS instance:
# the Stop check of an autonomous run asks for a fresh list at every turn end, one session ran this script more than
# twenty times in an hour, and the account's GitHub budget fell to 22 % - the collaboration watch slowed down for
# everyone. The same search minutes apart gives the same answer. `--fresh` (or OPEN_ITEMS_GH_CACHE_TTL=0) asks GitHub
# again; only a successful answer is kept, so a failed read is never served as a list.
GH_CACHE = {"file": None, "ttl": 300}
GH_CACHE_LOCK = threading.Lock()   # main() reads GitHub on several threads; one cache file, read and written whole


def cache_ttl(ttl, fresh, hook_input):
    """A long TTL is for the start alone, which hands over its hook record. A hand run is somebody measuring now: with a day
    set, a turn end still listed four merged PRs as open an hour later (2027-01-02, macOS instance)."""
    return 0 if fresh else ttl if hook_input.strip() else min(ttl, 300)


def run(cmd, cwd=None, timeout=25):
    cached = GH_CACHE["file"] and cmd and cmd[0] == "gh"     # --fresh still writes: the next run reads the new answer
    if cached:
        key = json.dumps([cmd, str(cwd or "")])
        with GH_CACHE_LOCK:
            hit = load_json(GH_CACHE["file"], {}).get(key)
        if hit and 0 <= time.time() - hit.get("at", 0) < GH_CACHE["ttl"]:
            GH_CACHE["oldest"] = min(GH_CACHE.get("oldest") or hit.get("at", 0), hit.get("at", 0))
            return 0, hit.get("out", "")
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=timeout, cwd=cwd)
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, str(e)
    if cached and p.returncode == 0:
        with GH_CACHE_LOCK:   # read again: another thread may have written its own answer meanwhile
            data = load_json(GH_CACHE["file"], {})
            data[key] = {"at": time.time(), "out": p.stdout}  # ponytail: keys never expire from the file, few searches
            save_json(GH_CACHE["file"], data)
    return p.returncode, p.stdout


def topic_tag(item):
    """` · topic: <x>` for a ledger entry in docs/<x>/ - the domain the entry belongs to. Measured 2026-12-05 on the
    macOS instance: the main core session split its open items to a core helper session by this list, which named no
    topic; project entries (a hardware bench, an artwork's preview) went to the core helper, and the operator stopped
    it. The line's head stays `[ledger|cls]` (open-items-gate parses it); the tag goes last."""
    if item.get("kind") != "ledger":
        return ""
    m = re.match(r"docs/([^/]+)/", (item.get("scope") or "").replace("\\", "/"))
    return f" · topic: {m.group(1)}" if m else ""


def load_json(path, default):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def save_json(path, data):
    """True on success. OS-2: pinned line ending, so the file reads the same everywhere."""
    try:
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(data, f, indent=1, ensure_ascii=False)
        return True
    except OSError:
        return False


def requests(repo, label=""):
    """[] = read and empty, None = could not read. Not cloned = not taking part = [] — for the
    default shared memory. A further channel (`label`, scripts/shared_channels.py) was declared
    by the instance, so its missing clone is a failed read; its ids carry `<label>:` so the
    same area and LOG position in two repos never share a class or a counter."""
    if not (Path(repo) / ".git").is_dir():
        return None if label else []
    rc, out = run([sys.executable, str(HERE / "shared-memory-inbox.py"), "--open", "--repo", repo,
                   "--days", NO_WINDOW, "--max", "100000"])
    if rc != 0:
        return None
    # The inbox's own count is the measurement; the parsed lines must match it. "not checked"
    # (no SHARED_MEMORY_SELF), a capped list, or a line the parser misses all end here as a
    # failed read — never as "nothing open".
    m = re.search(r"open requests to this instance: (\d+)", out)
    if not m:
        return None
    expected = int(m.group(1))
    items, unparsed = [], 0
    for line in out.splitlines():
        if not line.lstrip().startswith("- "):
            continue
        m = LINE.match(line)
        if not m:
            unparsed += 1
            continue
        date, topic, von, text, rel = m.groups()
        # A LOG-only request has no file; the inbox prints its derived id (`<area>/LOG@<date>#<n>`),
        # which is its key for the class and the counter. It used to be date + sender + the first
        # 40 characters of its words — the root of 15 fixes in 7 days (collisions, cuts at a
        # blank, a second entry inheriting the first one's class).
        is_log = "LOG@" in rel
        key = f"{label}:{rel}" if label else rel
        items.append({"id": key, "kind": "request",
                      "date": date, "who": von.strip(), "text": text[:100], "scope": topic,
                      "ref": key, "file": "" if is_log else rel, "repo": repo})
        # A request we are not asked first for, or one to everyone (shared-memory-parties.py
        # priority): listed, but as a hint — information, not a duty (operator 2026-10-13).
        q = OPTIONAL.match(text)
        if q:
            items[-1]["waiting_on"] = (q.group(1), q.group(2))
    # An inbox line this parser cannot read must not vanish — the exact defect this list
    # exists to stop. It reports itself as a failed read instead.
    return None if unparsed or len(items) != expected else items


# One GraphQL search instead of `gh search prs`: the list needs to know whose move it is,
# and only reviews, review requests, comments and the last commit date say that.
# Paged: measured 2026-11-03 on the macOS instance, 59 open PRs against `first: 50` - the nine
# beyond the page fell off silently, and two ledger entries carried by an open suite PR printed
# as "its in-pr exit names no open PR any more" in 17 and 21 sessions.
PR_QUERY = """query($q: String!, $after: String) { viewer { login }
  search(query: $q, type: ISSUE, first: 50, after: $after) { issueCount
  pageInfo { hasNextPage endCursor } nodes { ... on PullRequest {
    number title isDraft mergeStateStatus createdAt body headRefName author { login } repository { name }
    reviewRequests(first: 20) { nodes { requestedReviewer { ... on User { login } } } }
    latestReviews(first: 20) { nodes { author { login } submittedAt body } }
    commits(last: 1) { nodes { commit { oid committedDate } } }
    comments(last: 20) { nodes { author { login } createdAt body } } } } } }"""
ISSUE_QUERY = """query($q: String!, $after: String) { viewer { login }
  search(query: $q, type: ISSUE, first: 50, after: $after) { issueCount pageInfo { hasNextPage endCursor } nodes { ... on Issue {
    number title createdAt body author { login } repository { name }
    comments(last: 1) { nodes { author { login } createdAt body } } } } } }"""
# What makes a last word an ask of us (English built-in; the issue thread is a repo text, English by rule).
ISSUE_ASK = re.compile(r"\b(?:waits? for (?:an? )?(?:ok|review|answer)|from your side|please (?:check|review|confirm|answer)"
                       r"|your (?:ok|review|word)|can you|could you)\b", re.I)
WAIT_MARK = re.compile(r"^\s*waiting-until:\s*(\d{4}-\d{2}-\d{2})\s*:?\s*(.*)$", re.M | re.I)

def owner_party(value, repo=None):
    """(login, instance key) of an `owners` value. A device id of the shared memory's
    parties.json names an INSTANCE: its person's GitHub login plus key_for(device). Anything
    else is a login, with no key. Measured 2026-11-02: the core is merged by the operator's
    macOS instance, which posts under the same login as the Windows one - a login-only owner
    could not say so, every own core PR with both OS checks and green CI was listed as "still
    ours", and 11 hand-written `waiting` entries ("core merge is <macOS instance>'s") had
    patched it one PR at a time."""
    if not value:
        return "", ""
    try:
        parties = json.loads((Path(repo or default_repo()) / "parties.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        parties = {}
    for person in (parties.get("people") or {}).values():
        if value in ((person or {}).get("devices") or {}) and (person or {}).get("github"):
            return person["github"], key_for(value)
    return value, ""


def shared_owners(repo):
    """repo -> owner from the shared memory's repo-owners.json, written once for every brain:
    {"repos": {"<repo>": {"owner": "<device id or login>", "source": "<quote with date, or
    path>"}}}. An entry without its source is skipped: who merges is a decision, and a
    decision nobody can point to is not read as one. The instance's `owners` overrides an
    entry (agreed 2026-11-02 between the two instances of one operator in the shared memory).
    Measured before: the fact stood as prose in the shared memory and each brain copied it
    into its own `owners` - one brain missed a suite's owner change and listed that owner's
    PRs as its own work in three sessions (2026-10-10)."""
    if not repo:
        return {}
    try:
        data = json.loads((Path(repo) / "repo-owners.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    out = {}
    for name, entry in ((data or {}).get("repos") or {}).items():
        if isinstance(entry, dict) and entry.get("owner") and entry.get("source"):
            out[name] = entry["owner"]
    return out


def ball(p, me, owners, shared_shas=frozenset(), same_os=frozenset(), parties_repo=None):
    """Whose move a PR is. None = ours. Otherwise (party, reason): for another's PR we wait on
    its author — we reviewed or commented after its last commit, or the repo belongs to
    someone else (instance data `owners`) and nobody asked us for a review; for our own PR in
    such a repo we wait on the owner. Measured 2026-10-09: two PRs we had approved were
    printed as "nothing done yet" in every session after."""
    author = (p.get("author") or {}).get("login", "")
    if not me:
        return None
    # One login can carry several instances (instance_key.py): a text is ours only with our
    # login AND no foreign instance key. A sibling instance's PR is a hand-over to us.
    my_key = self_key()

    def ours(node):
        return is_self((node.get("author") or {}).get("login", ""), me, node.get("body"), my_key)

    head = ((p.get("commits") or {}).get("nodes") or [{}])[-1].get("commit", {})
    last, oid = head.get("committedDate", ""), (head.get("oid") or "").lower()
    # Our answer in the shared memory naming THIS head counts like a comment after the last
    # commit (see own_shared_shas). A sha of an older head does not: a new commit is new work.
    checked = checked_head(oid, shared_shas)
    owner = owners.get(p["repository"]["name"])
    owner_login, owner_key = owner_party(owner, parties_repo)
    # Another party merges: another login, or another instance behind our login.
    owner_other = bool(owner_login) and (owner_login.lower() != me.lower()
                                         or bool(owner_key and my_key and owner_key != my_key))
    reviews = (p.get("latestReviews") or {}).get("nodes", [])
    comments = (p.get("comments") or {}).get("nodes", [])
    touched = [r.get("submittedAt") or "" for r in reviews if ours(r)]
    touched += [c.get("createdAt") or "" for c in comments if ours(c)]
    # A sibling of our OS looked at this head (its key in the text): that look stands for
    # ours, as in pr-ball.py — measured 2026-10-22 on the operator's second macOS instance,
    # which listed all 13 PRs of the first one as our move until it touched each itself; and
    # for a PR of ANOTHER login that asked us for a review alike (Windows finding on #122).
    touched += [n.get("submittedAt") or n.get("createdAt") or "" for n in reviews + comments
                if (n.get("author") or {}).get("login", "") == me
                and key_in(n.get("body") or "") in same_os]
    if author == me and not ours(p):
        # A sibling instance's PR (same login, another key): ours to look at, whatever repo
        # it sits in — the sibling asked us, not the repo's owner. Our own look after its
        # last commit hands the move back to the sibling.
        if last and any(t > last for t in touched):
            return author, "we reviewed or commented after the sibling instance's last commit"
        if checked:
            return author, "our check of this head is in the shared memory"
        return None
    if author == me:
        # Our own PR in a repo someone else merges waits on that owner — unless someone else
        # reviewed or commented after our last commit and our last comment: that is ours to
        # answer. Measured
        # 2026-10-10: two green own PRs in a suite owned by another party were printed as
        # "nothing done yet" in three sessions, because this check ran only for others' PRs.
        if owner_other:
            theirs = [r.get("submittedAt") or "" for r in reviews if not ours(r)]
            theirs += [c.get("createdAt") or "" for c in comments if not ours(c)]
            # Same rule as pr-ball.py: our own reply after theirs hands the move back.
            seen = [last] + [c.get("createdAt") or "" for c in comments if ours(c)]
            if not (theirs and max(theirs) > max(seen)):
                return owner, f"{p['repository']['name']} is {owner}'s to merge, our own PR waits on that"
        return None
    # Ready to merge (both OS OKs at the head, merge state CLEAN): whoever comes first merges, so the move
    # is ours - unless another instance behind OUR login is the repo's merger (the core case), whose
    # move it stays. A merger of another login does not hold it: its word is for the stable pin.
    sibling_merger = bool(owner_key and my_key and owner_key != my_key
                          and owner_login and owner_login.lower() == me.lower())
    if not sibling_merger and merge_ready(p, oid):
        p["_merge_ready"] = True
        return None
    if last and any(t > last for t in touched):
        return author, "we reviewed or commented after the last commit"
    if checked:
        return author, "our check of this head is in the shared memory"
    asked = any(((n.get("requestedReviewer") or {}).get("login")) == me
                for n in (p.get("reviewRequests") or {}).get("nodes", []))
    # Login only here: a review asked of our login is asked of every instance behind it.
    if owner_login and owner_login.lower() != me.lower() and not asked:
        return author, f"{p['repository']['name']} is {owner}'s to merge and no review was asked of us"
    return None


def pr_search(owner, extra=()):
    """One search over every owner: GitHub ORs repeated `user:` qualifiers (measured
    2026-10-14: `user:a` 10 + `user:b` 2 = `user:a user:b` 12). `extra` is instance data
    (`pr_owners`): an operator whose repos sit under a second account (a personal one next
    to the org) never saw a PR there at session start (measured the same day). `archived:false`: a PR in an
    archived repo is read-only - nobody can comment, move or close it, so it stood in every start report for good
    (measured 2026-10-24: 10 open PRs, one in an archive; with the qualifier 9)."""
    names = [owner] + [o for o in extra if o and o.lower() != owner.lower()]
    return " ".join(f"user:{o}" for o in names) + " is:pr is:open archived:false"


def issues(owner, extra=()):
    """Open issues of the watched owners whose LAST word comes from another instance and asks us.

    Measured 2026-11-09: content-toolsuite#58 - a collaborator's AI wrote "this ... waits for an OK from your side" on
    2026-10-26, and for two weeks no session start named it: this reader read PRs, ledgers and the shared memory, no
    issue threads; only the collaboration watch saw it when a new comment came. A last word by this instance (login
    AND key) is no ask; a word without an ask phrase is a note. Unreadable search = None (said like a failed read)."""
    if not owner:
        return None
    q = pr_search(owner, extra).replace(" is:pr ", " is:issue ")
    # fixture hook: saved GraphQL answers, one file per page, joined by os.pathsep (same as the PR search)
    fixtures = [f for f in os.environ.get("OPEN_ITEMS_ISSUE_FIXTURE", "").split(os.pathsep) if f]
    if not fixtures and os.environ.get("OPEN_ITEMS_PR_FIXTURE"):
        return []  # a fixture run that gives no issue answer asks no network: no issues
    me, rows, after, total = "", [], None, 0
    for page in range(20):
        if fixtures:
            f = fixtures[page] if page < len(fixtures) else ""
            rc, out = (0, Path(f).read_text(encoding="utf-8")) if f and Path(f).is_file() else (1, "")
        else:
            cmd = ["gh", "api", "graphql", "-f", f"query={ISSUE_QUERY}", "-F", f"q={q}"]
            rc, out = run(cmd + (["-f", f"after={after}"] if after else []))
        if rc != 0:
            return None
        try:
            data = json.loads(out or "{}")["data"]
            me = (data.get("viewer") or {}).get("login", "")
            rows += data["search"]["nodes"]
            total = data["search"].get("issueCount", 0)
            info = data["search"].get("pageInfo") or {}
        except (ValueError, KeyError, TypeError):
            return None
        if not info.get("hasNextPage"):
            break
        after = info.get("endCursor")
    # A cut list is no list (measured on the porting machine: 52 open issues, one page holds 50).
    if len(rows) < total:
        return None
    mine = self_key()
    items = []
    for i in rows:
        if not i.get("number"):
            continue
        last = ((i.get("comments") or {}).get("nodes") or [None])[-1] or {
            "author": i.get("author"), "body": i.get("body"), "createdAt": i.get("createdAt")}
        who = (last.get("author") or {}).get("login", "?")
        body = last.get("body") or ""
        if is_self(who, me, body, mine) or not ISSUE_ASK.search(body):
            continue
        ref = f"{i['repository']['name']}#{i['number']}"
        items.append({"id": ref, "kind": "issue", "date": (last.get("createdAt") or i["createdAt"])[:10], "who": who,
                      "text": i["title"][:100], "scope": i["repository"]["name"], "ref": ref,
                      "waiting_on": None, "until": None, "events": [], "ours": ""})
    return items


def prs(owner, owners, repos=(None,), extra=()):
    # No owner = the source was never asked. Measured 2026-10-09: a run without --owner said
    # "nothing open (requests and PRs both read)" while twelve PRs were open.
    if not owner:
        return None
    q = pr_search(owner, extra)
    if os.environ.get("OPEN_ITEMS_SHOW_PR_SEARCH"):  # fixture hook: which search was asked
        print(f"pr-search: {q}", file=sys.stderr)
    # fixture hook: saved GraphQL answers, one file per page, joined by os.pathsep
    fixtures = [f for f in os.environ.get("OPEN_ITEMS_PR_FIXTURE", "").split(os.pathsep) if f]
    me, rows, after, total = "", [], None, 0
    for page in range(20):  # 20 x 50 PRs; a search beyond that is no start report any more
        if fixtures:
            f = fixtures[page] if page < len(fixtures) else ""
            rc, out = (0, Path(f).read_text(encoding="utf-8")) if f and Path(f).is_file() else (1, "")
        else:
            cmd = ["gh", "api", "graphql", "-f", f"query={PR_QUERY}", "-F", f"q={q}"]
            rc, out = run(cmd + (["-f", f"after={after}"] if after else []))
        if rc != 0:
            return None
        try:
            data = json.loads(out or "{}")["data"]
            me = (data.get("viewer") or {}).get("login", "")
            rows += data["search"]["nodes"]
            total = data["search"].get("issueCount", 0)
            info = data["search"].get("pageInfo") or {}
        except (ValueError, KeyError, TypeError):
            return None
        if not info.get("hasNextPage"):
            break
        after = info.get("endCursor")
    # A cut list is no list: fewer rows than the search counted = the source was not read whole.
    if len(rows) < total:
        return None
    items = []
    # A check answered in any channel we read counts (a device channel carries such answers too).
    shas = set().union(*(own_shared_shas(r) for r in repos))
    same_os = set().union(*(sibling_keys_same_os(repo=r) for r in repos))
    asked = {}
    for r in repos:
        asked.update(own_open_requests(r))
    yesterday = (datetime.date.today() - datetime.timedelta(days=1)).isoformat()
    for p in rows:
        if not p.get("number"):
            continue
        ref = f"{p['repository']['name']}#{p['number']}"
        m = WAIT_MARK.search(p.get("body") or "")
        author = (p.get("author") or {}).get("login", "?")
        # parties.json lives in the first channel, the shared memory itself.
        waiting, note = ball(p, me, owners, shas, same_os, repos[0]), ""
        if p.get("_merge_ready"):
            note = "macOS and Windows OK at the head, merge state CLEAN: merge it, whoever comes first (CI first)"
        if waiting is None and ref in asked:
            # Our own open request names this PR: its addressee moves - for one day. After that the
            # PR is ours again with the reminder (operator rule 2026-10-21: no answer within a day =
            # a request by name to the machine, or a hand step for the operator).
            who, when = asked[ref]
            if when >= yesterday:
                waiting = (who, f"our check request of {when} is open")
            else:
                note = f"our check request of {when} to {who} has no answer - ask that machine by name"
        # The shown date is when the PR was OPENED — last activity would reset its age.
        items.append({"id": ref, "kind": "PR", "date": p["createdAt"][:10], "who": author, "branch": p.get("headRefName", ""),
                      "text": p["title"][:100] + (" (draft)" if p.get("isDraft") else ""),
                      "scope": p["repository"]["name"], "ref": ref,
                      "waiting_on": waiting, "pr_note": note,
                      "until": (m.group(1), m.group(2).strip()) if m else None,
                      "events": pr_events(p),
                      # Our own last move (commit, comment, review) — "nothing done yet" is a claim
                      # and needs it. Measured 2026-10-12: an own alpha PR with commits and comments
                      # on the same day was printed as "nothing done yet" in 17 sessions.
                      "ours": max((w for who, w in pr_events(p) if who == me and w != p.get("createdAt")),
                                  default="")})
    return items


def pr_events(p):
    """(login, ISO date) of every move the PR data shows: opened, last commit (by its author),
    comments, reviews. Only the wake-up check reads it."""
    author = (p.get("author") or {}).get("login", "")
    last = ((p.get("commits") or {}).get("nodes") or [{}])[-1].get("commit", {}).get("committedDate", "")
    ev = [(author, p.get("createdAt", "")), (author, last)]
    for c in (p.get("comments") or {}).get("nodes") or []:
        ev.append(((c.get("author") or {}).get("login", ""), c.get("createdAt", "")))
    for r in (p.get("latestReviews") or {}).get("nodes") or []:
        ev.append(((r.get("author") or {}).get("login", ""), r.get("submittedAt", "")))
    return [(who, when) for who, when in ev if who and when]


# Parked domains (operator order 2026-10-11). A domain is often parked because ANOTHER party
# paused it; when that party moves again, nothing said so — its new PRs were filed on the
# parked line like every other. An entry in `parked` may therefore be an object:
#   {"match": "<regex>", "wake_on": ["<login or von id>", ...], "since": "YYYY-MM-DD"}
# and a plain string stays a plain parked regex. New activity of a wake_on party AFTER `since`
# in the parked domain becomes one operator item. Keeping it parked = move `since` forward.
def parked_rules(cfg):
    rules = []
    for e in cfg.get("parked", []):
        if isinstance(e, str):
            rules.append((re.compile(e, re.I), None, e))
        elif isinstance(e, dict) and e.get("match"):
            wake = None
            if e.get("wake_on") and e.get("since"):
                wake = {"who": {str(w).lower() for w in e["wake_on"]}, "since": str(e["since"])}
            rules.append((re.compile(e["match"], re.I), wake, str(e.get("name") or e["match"])))
    return rules


# Per device (2026-12-11): one brain can run on machines with different roles (a lighting desk
# and a content machine). `devices: {"<SHARED_MEMORY_SELF id>": {"parked": ["<regex>", ...]}}`
# parks those domains on that machine only (instance_key.device_parked, shared with pr-ball.py).
# Unlike a brain-wide park, a REQUEST there stays parked too: the brain's other machine answers
# it. Measured 2026-12-11: a content machine's start listed the desk machine's grandMA3 ledger
# entries, PR and hardware requests as its own work, and the agent began a grandMA3 check there
# until the operator stopped it.


FM_FIELD = re.compile(r"^[^:]+:([^:]+):\s+(von|date):\s*(.+?)\s*$")
LOG_HEAD = re.compile(r"^[^:]+:[^:]+:## (\d{4}-\d{2}-\d{2}) · ([^\s—]+)")


def wake_items(rules, prs_list, repo):
    """One operator item per parked domain whose wake_on party moved after `since`.
    Sources: the PR events already fetched, plus two git calls on the shared-memory repo
    (fact-file frontmatter `von:`/`date:` and LOG headings in the parked topic folders)."""
    rules = [r for r in rules if r[1]]
    if not rules:
        return []
    dirs, fm, heads = [], {}, []
    if (Path(repo) / ".git").exists():
        rc, out = run(["git", "-C", repo, "ls-tree", "-d", "--name-only", "origin/main"])
        dirs = out.split() if rc == 0 else []
        hit = [d for d in dirs if any(rx.search(d) for rx, _, _ in rules)]
        if hit:
            rc, out = run(["git", "-C", repo, "grep", "-E", "-e", r"^[[:space:]]+(von|date):",
                           "origin/main", "--", *[f"{d}/*.md" for d in hit]])
            for line in (out.splitlines() if rc == 0 else []):
                m = FM_FIELD.match(line)
                if m:
                    fm.setdefault(m.group(1), {}).setdefault(m.group(2), m.group(3).strip("\"'"))
            rc, out = run(["git", "-C", repo, "grep", "-E", r"^## [0-9]{4}-[0-9]{2}-[0-9]{2} · ",
                           "origin/main", "--", *[f"{d}/LOG.md" for d in hit]])
            heads = [(line.split(":")[1], *LOG_HEAD.match(line).groups())
                     for line in (out.splitlines() if rc == 0 else []) if LOG_HEAD.match(line)]
    items = []
    for rx, wake, label in rules:
        seen = []  # (date, party, what)
        for it in prs_list or []:
            if rx.search(it["scope"]):
                for who, when in it.get("events", []):
                    if who.lower() in wake["who"] and when[:10] > wake["since"]:
                        seen.append((when[:10], who, f"PR {it['ref']}"))
        for path, f in fm.items():
            if rx.search(path.split("/")[0]) and f.get("von", "").lower() in wake["who"] \
                    and f.get("date", "")[:10] > wake["since"]:
                seen.append((f["date"][:10], f["von"], f"shared memory {path}"))
        for path, date, sender in heads:
            if rx.search(path.split("/")[0]) and sender.lower() in wake["who"] and date > wake["since"]:
                seen.append((date, sender, f"LOG heading in {path}"))
        if seen:
            date, who, what = max(seen)
            items.append({"id": f"wake:{label}", "kind": "wake", "date": date, "who": who,
                          "text": f"parked domain {label}: {who} is active again ({what}, {len(seen)} move(s) "
                                  f"since {wake['since']}) - ask the operator whether to unpark",
                          "scope": "", "ref": label, "file": ""})
    return items


# The `why` reaches a human through the first reply, so it says what the circle MEANS, not
# its letter (operator 2026-10-08/09: no priority, ledger or circle codes towards humans).
CIRCLE_WORDS = {"A": "the AI handles it alone", "B": "needs the operator's own decision",
                "C": "the AIs settle it among themselves", "D": "needs one person's word",
                "E": "needs several people", "F": "a matter between people"}


def front(it, repo):
    """The frontmatter of a request's file at origin/main ('' without a file), read once — in the
    repo of the channel the item came from."""
    if "front" not in it:
        repo = it.get("repo") or repo
        rc, blob = run(["git", "-C", repo, "show", f"origin/main:{it['file']}"]) if it.get("file") else (1, "")
        it["front"] = blob.split("\n---", 1)[0] if rc == 0 else ""
    return it["front"]


def question_rx(root):
    """A `question:` field line, or the instance's operator_question_patterns (.claude/rules/ledgers.json).
    Read from the BRAIN root, as its twin helpers/decision-presentation-gate.cjs does: reading the
    channel repo made the start report say "human 0" where the gate said 1 (Windows review of #638/#642,
    2026-11-24). A pattern JavaScript cannot compile (an inline flag group like `(?i)`) is dropped here
    too, so both readers count the same entries; joined unwrapped it crashed this script (rc=1)."""
    cfg = load_json(Path(root or ".") / ".claude" / "rules" / "ledgers.json", None) or {}
    pats = [r"^\s*(?:[-*]\s+)?question:\s*\S"]
    for p in cfg.get("operator_question_patterns") or []:
        if not isinstance(p, str) or re.match(r"\(\?[aiLmsux]+\)", p):
            continue
        try:
            re.compile(p)
            pats.append(p)
        except re.error:
            pass
    return re.compile("|".join(f"(?:{p})" for p in pats), re.M)


def auto_class(it, repo, human_rx, root=None):
    """(class, why) from the data alone, or (None, '') when the data does not say."""
    if it["kind"] == "PR":
        return "ai", it.get("pr_note") or "pull request: review or merge is agent work"
    if it["kind"] == "issue":
        return "ai", "issue: another instance asks us in its last word - answering is agent work"
    if it["kind"] == "session":
        return "ai", "the transcript holds the cause; the agent reads it and says it, the operator knows no more"
    if it["kind"] == "ledger":
        # A question to the operator is its own line and wins over the exit (macOS incident 2026-11-23: one
        # entry held the AI's work AND the operator's questions, exit ai-does-it, the start report said
        # "human 0"); the same reader as helpers/decision-presentation-gate.cjs questionRx.
        # Only over the agent's own exits (ai-does-it, in-pr); a wait (later-at-system, other-side, parked) keeps parking it.
        if it.get("exit") in ("ai-does-it", "in-pr") and question_rx(root).search(it.get("body") or ""):
            return "human", "an open question to the operator (question line)"
        # The sorted exit says who moves (skill backlog-catch-up); `class: decision` alone does not
        # — measured 2026-10-28: 9 of 11 "human" ledger rows were no operator decision.
        if it.get("exit") == "operator-decision":
            return "human", "an operator decision (ledger exit)"
        if it.get("exit") == "ai-does-it":
            return "ai", it.get("pr_note") or "the agent's own work (ledger exit)"
        if it.get("exit") == "in-pr":  # carried_by_pr found no open PR in the exit line
            return "ai", it.get("pr_note") or "its in-pr exit names no open PR any more — tick it or name what is left"
        # An exit outside the skill's vocabulary read as untouched agent work: measured 2026-10-28,
        # `waits-on-others`, `deferred`, `ask-operator` on open entries of one brain.
        if it.get("exit") in ("done-already", "drop"):
            return "ai", f"its exit says {it['exit']} but the box is open — tick it with the evidence"
        if it.get("exit") and it["exit"] not in EXITS:
            return "ai", f"unknown exit '{it['exit']}' — write one of {', '.join(sorted(EXITS))} (skill backlog-catch-up)"
        # `class: decision` without an exit is unsorted like any other entry: the field names the
        # kind of item, never who moves (the comment above). Measured 2026-11-06 on the macOS
        # instance: both remaining "a decision in the ledger" rows were already decided by the
        # operator (a dated decision in the entry's text, a deferral in the operator's words) and printed
        # as "needs you" in every start report. Sorting is the agent's move.
        if it.get("lclass") == "decision" and not it.get("exit"):
            return "ai", "a decision without an exit line — sort it: decided (tick it, or ai-does-it) or the operator's (operator-decision)"
        # No exit = never sorted: who moves next is unknown, not "ours". Measured 2026-11-03: three
        # entries whose rest was the operator's hand at a bench printed as plain agent work for 8-11
        # sessions. Sorting is the agent's move, and the line says that, not more.
        if not it.get("exit"):
            return "ai", "no exit line yet — sort it: who moves next (skill backlog-catch-up)"
        return "ai", "ledger work item"
    if it.get("file"):
        m = CIRCLE.search(front(it, repo))
        if m:
            c = m.group(1).upper()
            return ("ai" if c in AI_CIRCLES else "human"), CIRCLE_WORDS[c]
    if human_rx and human_rx.search(it["text"]):
        return "human", "addressed to a person"
    return None, ""


# Standing approvals (full-audit 2026-10-15, Windows instance): a class of items the operator
# approved once for good. Instance data `.claude/rules/open-items-standing.json`, "classes":
#   {"name", "kind": "request"|"PR"|"ledger", "scope": regex on topic folder / repo / ledger path,
#    "audience": [tokens, one of which the request's audience must name], "title": regex on the
#    item text, "excludes": [regexes on the item text that keep an item out],
#    "granted": "\"<words>\" <date>"}
# `granted` must quote the operator and carry the date — the shapes mechanism-guard.cjs accepts
# for needs_operator_word. Without them the entry is refused, never silently applied.
# `ledger` (measured 2026-11-02, macOS instance): an operator approval of ALL own items (2026-10-26)
# reached requests and PRs only; the brain's own ledger entries were asked "shall I?" at every start,
# the go never named them, and 13 entries whose work had shipped in the pin stayed open for up to 17
# sessions. Only `ai`/unclassified ledger items can become standing; an operator-decision exit stays
# `human`, exactly as for the other kinds.
STANDING_KINDS = ("request", "PR", "ledger")
QUOTE = re.compile(r'"[^"\n]{3,}"|„[^“”"\n]{3,}[“”"]|“[^”\n]{3,}”')
DAY = re.compile(r"\b20\d{2}-\d{2}-\d{2}\b")
AUDIENCE = re.compile(r"^\s+audience:\s*(.+?)\s*$", re.M)


def standing_classes(root):
    """(classes, refusal lines) from the instance file; no file = no standing classes."""
    data = load_json(root / ".claude" / "rules" / "open-items-standing.json", {})
    classes, refused = [], []
    for e in (data.get("classes") or []) if isinstance(data, dict) else []:
        if not isinstance(e, dict):
            continue
        name, granted = str(e.get("name") or "unnamed"), str(e.get("granted") or "")
        if not (QUOTE.search(granted) and DAY.search(granted)):
            refused.append(f"standing approval '{name}' refused — \"granted\" must quote the operator's "
                           "words and the date they were said (\"...\" YYYY-MM-DD); its items are asked as before")
            continue
        if e.get("kind") not in STANDING_KINDS:
            refused.append(f"standing approval '{name}' refused — \"kind\" must be one of {', '.join(STANDING_KINDS)}")
            continue
        try:
            scope, title = (re.compile(e[k], re.I) if e.get(k) else None for k in ("scope", "title"))
            excludes = [re.compile(x, re.I) for x in e.get("excludes") or []]
        except re.error as err:
            refused.append(f"standing approval '{name}' refused — broken regex ({err})")
            continue
        classes.append({"name": name, "kind": e["kind"], "scope": scope, "title": title, "excludes": excludes,
                        "audience": {str(t).lower() for t in e.get("audience") or []},
                        "granted": DAY.search(granted).group(0)})
        # A standing approval is reviewed routinely (operator order 2026-10-29): it keeps applying, but
        # after REVIEW_DAYS without a fresh `reviewed` date the start report names it once per start.
        stamp = str(e.get("reviewed") or DAY.search(granted).group(0))
        today = datetime.date.fromisoformat(os.environ.get("OPEN_ITEMS_TODAY") or datetime.date.today().isoformat())
        if stamp < (today - datetime.timedelta(days=90)).isoformat():
            refused.append(f"standing approval '{name}' due for review (granted {DAY.search(granted).group(0)}, "
                           f"reviewed {e.get('reviewed') or 'never'}) — still applies; ask the operator whether "
                           "the class still fits, then set \"reviewed\": \"<today>\"")
    return classes, refused


def audience(it, repo):
    """Audience tokens of a request: its file's `audience:` field, or the `AN <who>:` of a LOG
    heading. A PR has none. One reader for both (shared-memory-parties.py): the copy that stood here
    knew no `group:`."""
    if it["kind"] != "request":
        return set()
    if it.get("file"):
        m = AUDIENCE.search(front(it, repo))
        return _parties.tokens(m.group(1)) if m else set()
    text = re.sub(r"^optional: .*?—\s*", "", it["text"])
    return _parties.tokens(_parties.addressees(text) or "")


def standing_match(it, classes, repo):
    for c in classes:
        if c["kind"] != it["kind"] or (c["scope"] and not c["scope"].search(it["scope"])):
            continue
        if (c["title"] and not c["title"].search(it["text"])) or any(x.search(it["text"]) for x in c["excludes"]):
            continue
        if c["audience"] and not (audience(it, repo) & c["audience"]):
            continue
        return c
    return None


NOT_A_PROMPT = re.compile(r"^\s*(Stop hook feedback|<task-notification|<system-reminder|<local-command|<command-)")


HEAD_RX = re.compile(r"open for us(?:: \d| \u2014| \\u2014)")


def reached_a_human(transcript):
    """True when this session's transcript shows the open-items block at its start AND a
    human prompt after it — i.e. the list was really put in front of someone. Measured
    2026-10-09: a session without any transcript and hand runs of the bootup inside a
    development session had inflated every counter by two."""
    try:
        if not transcript.is_file():
            return False
        shown = False
        with open(transcript, encoding="utf-8", errors="replace") as f:
            for line in f:
                if not shown:
                    # both head forms: `open for us: N` (before 2026-12-12) and `open for us —` (the dash also as the
                    # JSON escape \u2014) - the new form alone left every counter at 1 (review of #1028)
                    shown = '"SessionStart' in line and HEAD_RX.search(line) is not None
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                msg = d.get("message") or {}
                if msg.get("role") != "user" or d.get("isMeta"):
                    continue
                c = msg.get("content")
                if isinstance(c, list):
                    if any(b.get("type") == "tool_result" for b in c if isinstance(b, dict)):
                        continue
                    c = "\n".join(b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text")
                if isinstance(c, str) and c.strip() and not NOT_A_PROMPT.match(c):
                    return True
    except OSError:
        return False
    return False


def sessions(root, hook_input):
    """Past sessions that ended without session-close, and failed session starts
    (scripts/session-audit.py — operator order 2026-10-11: loud, for everyone). Always class
    `human`; they leave the list only by `session-audit.py --ack`. None = could not read."""
    script = HERE / "session-audit.py"
    if not script.is_file():
        return []
    rc, out = run([sys.executable, str(script), "--json", "--root", str(root), "--hook-input", hook_input])
    if rc != 0:
        return None
    try:
        found = json.loads(out.strip().splitlines()[-1] if out.strip() else "[]")
    except (ValueError, IndexError):
        return None
    return [{"id": f["id"], "kind": "session", "date": f["when"][:10], "who": "this machine",
             "text": f["text"][:100], "scope": "session", "ref": f"session/{f['sid'][:8]}"} for f in found]


# Work ledgers (rules/working-rules.md "Project Work Ledgers"): the open entries of the files the
# instance registered in .claude/rules/ledgers.json — the registry ledger-reconcile.py reads, with
# its entry parser. Measured 2026-10-25 on a Windows brain: the list said "open for us: 3" (PRs and
# requests), the first reply said nothing else was open, and ordered points sat in the brain's own
# ledgers — a list that calls itself THE list had read two of its three sources.
LEDGER_FIELD = re.compile(r"\b(id|class|origin):\s*`?([\w.:/-]+)")
LEDGER_EXIT = re.compile(r"\bexit:\s*(other-side|parked|later-at-system)\s+(\d{4}-\d{2}-\d{2})")
# A field line may stand as its own list item under the entry (`  - exit: ...`), the form the
# project ledgers write. Measured 2026-11-03 on the Windows instance: ten entries with `  - exit:
# other-side|parked ...` were listed as untouched agent work in three sessions, their exit unread.
FIELD_LINE = r"^\s*(?:[-*]\s+)?"
# Every exit line of the skill's table; the LAST one in an entry is its current state.
ANY_EXIT = re.compile(FIELD_LINE + r"exit:\s*([\w-]+)\s+(\d{4}-\d{2}-\d{2})", re.M)
# `ask-when: <date>` or `ask-when: thema|topic <regex>` (operator decision 2026-10-29 on the macOS
# instance, "questions at the right time"; decision-presentation-gate reads it the same way): a date
# still ahead or a topic is not due at the session start. Measured 2026-10-30: nine entries with a
# topic trigger printed every session, seven of them as "needs you".
ASK_WHEN = re.compile(FIELD_LINE + r"ask-when:\s*(.+?)\s*$", re.M)
# `operator-only: deferred` - the operator put the topic off in their own words: it returns on their word, not at every
# session start (rules/intelligence.md, "a point the operator deferred is said once per session - and only the operator
# defers"). Measured 2026-11-18 on the macOS instance: an entry whose operator had said "all fine, leave it", recorded
# as operator-decision + `operator-only: deferred` without an ask-when line, printed as "needs you" in 30 session starts;
# no reader knew the field, and the next session asked it again and nearly built the fix nobody wanted.
DEFERRED = re.compile(FIELD_LINE + r"operator-only:\s*deferred\b", re.M)
# `record-read: <date> ...` - the agent read the record of a green-from-birth operator decision and the answer is not in
# it (Windows review 2026-11-17, #570: without it a weak check kept a real decision away from the operator for good).
RECORD_READ = re.compile(FIELD_LINE + r"record-read:\s*\d{4}-\d{2}-\d{2}\b", re.M)
# The exits of skill backlog-catch-up, step 3.
EXITS ={"done-already", "ai-does-it", "in-pr", "other-side", "parked", "later-at-system", "drop", "operator-decision"}


def newest_exit(exits):
    """The exit that says who moves now, from (kind, date[, ...]) tuples in text order: the newest
    date wins, on the same date the later one in the text. None for no exits."""
    return max(enumerate(exits), key=lambda ie: (ie[1][1], ie[0]))[1] if exits else None


def blame_times(root, rel):
    """{line number: (author time, committer time, line text)} of a tracked file, {} when git
    cannot say. Measured 2026-10-28 on the macOS instance: a ledger entry's shown date was the
    first date anywhere in its text (28 of 95 wrong, e.g. a checklist's 2026-01-01 on an entry
    written 2026-09-21, a deadline 2026-11-10 shown as its age), and "nothing done yet" was
    printed for 81 entries without any measurement (8 false). The file's own history says both."""
    rc, out = run(["git", "-C", str(root), "blame", "--line-porcelain", "--", rel])
    if rc != 0:
        return {}
    times, n, a, c = {}, 0, 0, 0
    for line in out.splitlines():
        if re.match(r"^[0-9a-f]{40} \d+ (\d+)", line):
            n = int(line.split()[2])
        elif line.startswith("author-time "):
            a = int(line.split()[1])
        elif line.startswith("committer-time "):
            c = int(line.split()[1])
        elif line.startswith("\t"):
            times[n] = (a, c, line[1:])
    return times


def day(ts):
    return datetime.datetime.fromtimestamp(ts).strftime("%Y-%m-%d") if ts else ""


def ledgers(root):
    """(items, unread lines); items None when the registry is missing or unreadable."""
    cfg = load_json(root / ".claude" / "rules" / "ledgers.json", None)
    if not isinstance(cfg, dict):
        return None, []
    try:
        import importlib.util
        spec = importlib.util.spec_from_file_location("ledger_reconcile", HERE / "ledger-reconcile.py")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    except (OSError, ImportError, AttributeError):
        return None, []
    items, unread = [], []
    # ledger-reconcile's DONE-OPEN result (audit-audit 2026-11-02, package D: entries whose work shipped in a new pin
    # stayed listed as open own work for up to 17 sessions). It counts only while it is fresher than the ledger file:
    # line numbers and checkboxes of an edited ledger are the reconcile's no longer.
    green = load_json(root / ".claude-state" / "ledger-reconcile.json", None)
    green_at = green.get("at") if isinstance(green, dict) and isinstance(green.get("at"), (int, float)) else None
    green_rows = green.get("done_open") if green_at is not None and isinstance(green.get("done_open"), list) else []
    unproven_rows = green.get("unproven") if green_at is not None and isinstance(green.get("unproven"), list) else []
    # The ledgers are blamed side by side (2026-12-15, macOS instance: 32 ledgers blamed one after the other took
    # 5.8 s of a 15 s run, 3.0 s side by side - 2.6 s of it is one 13 870-line ledger, whose cost is git walking its
    # history, so blaming only the open entries' lines with -L saved nothing).
    from concurrent.futures import ThreadPoolExecutor
    rels = cfg.get("ledgers") or []
    with ThreadPoolExecutor(8) as pool:
        blames = dict(zip(rels, pool.map(lambda r: blame_times(root, r), rels)))
    for rel in rels:
        try:
            text = (root / rel).read_text(encoding="utf-8")
            fresh = green_at is not None and green_at > os.path.getmtime(root / rel)
        except OSError:
            unread.append(f"{rel} (file not found)")
            continue
        ticks = {r.get("line") for r in green_rows if fresh and isinstance(r, dict) and r.get("ledger") == rel}
        greens = {r.get("line") for r in unproven_rows if fresh and isinstance(r, dict) and r.get("ledger") == rel}
        found = list(mod.entries(text))
        # Entries that are not `- [ ]` / `- [x]` lines read as an empty ledger — the same silence.
        if not found and re.search(r"^[\s>*-]*`?id:", text, re.M):
            unread.append(f"{rel} (id: fields but no '- [ ]' entries, so the reader sees none)")
            continue
        blame = blames[rel]
        for e in found:
            f = {}
            for k, v in LEDGER_FIELD.findall(e["text"]):
                f.setdefault(k, v.rstrip(".:"))
            if e["done"] or f.get("class") == "lesson":
                continue
            # Without an `id:` the key is the title, never the line number: a line inserted above
            # renumbered the entry and reset its repeat counter to "first report" (measured
            # 2026-10-28, nine entries of one ledger).
            slug = re.sub(r"[^a-z0-9]+", "-", re.sub(r"[*`]", "", e["title"]).lower()).strip("-")[:60]
            ident = f.get("id") or f"{rel}#{slug}"
            d, m = mod.DATE.search(e["text"]), WAIT_MARK.search(e["text"])
            # The backlog-catch-up exits that put the move elsewhere (skill backlog-catch-up, step 4):
            # listed quietly as waiting, never as the agent's open work. The NEWEST exit counts (by its
            # date; same date: the later one in the text), never the last one in the text — writers put
            # a new exit at the top as often as at the bottom. Measured 2026-11-06 on the macOS instance:
            # an entry with nine exits printed "an operator decision" (2026-11-04, last in the text) in
            # 34 sessions while its newest exit (2026-11-05) put the move on another side.
            exits = ANY_EXIT.findall(e["text"])
            last = newest_exit(exits)
            x = last if last and LEDGER_EXIT.search(f"exit: {last[0]} {last[1]}") else None
            until = (m.group(1), m.group(2).strip()) if m else None
            topic = None
            aw = ASK_WHEN.search(e["text"])
            if aw:
                ad = re.match(r"(\d{4}-\d{2}-\d{2})\b", aw.group(1))
                if ad:
                    until = until or (ad.group(1), "ask-when")
                else:
                    topic = aw.group(1)
            rows =[blame[k] for k in range(e["line"], e["line"] + e["text"].count("\n") + 1) if k in blame]
            # Created = the entry's oldest line; the last own move = its newest line that is not an
            # exit line (sorting an entry is no work on it).
            created = day(min(r[0] for r in rows)) if rows else ""
            moved = [r[1] for r in rows if not ANY_EXIT.match(r[2])]
            item = {"id": f"ledger:{ident}", "kind": "ledger",
                    "date": created or (d.group(1) if d else ""),
                    "who": f.get("origin", "ledger"), "text": re.sub(r"[*`]", "", e["title"])[:100],
                    "scope": rel, "ref": ident, "lclass": f.get("class", ""),
                    "exit": last[0] if last else "", "body": e["text"],
                    "until": until,
                    "waiting_on": (f"the ledger exit {x[0]}", f"since {x[1]}") if x
                    else ("its trigger", f"ask-when {topic}") if topic
                    else ("the operator's word", "deferred by the operator") if DEFERRED.search(e["text"]) else None}
            if rows:
                item["ours"] = datetime.datetime.fromtimestamp(max(moved)).isoformat() if moved else ""
            if e["line"] in ticks:
                item["tick"] = True
            if e["line"] in greens:
                item["green_unproven"] = True
            items.append(item)
    return items, unread


# `<owner>/<repo>#N`, `<repo>#N` or a bare `#N` in an `exit: in-pr` line. Measured 2026-10-30 on
# the macOS instance: the full form matched nothing (the lookbehind refused the repo after `/`),
# seven entries carried by an open PR printed as "its in-pr exit names no open PR any more".
PR_MENTION = re.compile(r"(?<![\w/#])(?:[\w.-]+/)?([\w.-]+)?#(\d+)\b")


def stale_for(ledger_items, pr_items):
    """True when an in-pr exit names a PR the cached list cannot know yet: its number is above every number in the
    list (of that PR's repo, when the exit names one), or the cache answer is not newer than that exit's date (a cache
    written on the exit's own day cannot know a PR opened later that day)."""
    per_repo = {}
    for p in pr_items:
        if "#" in p.get("ref", ""):
            repo, n = p["ref"].rsplit("#", 1)
            per_repo.setdefault(repo.rsplit("/", 1)[-1], set()).add(int(n))
    every = set().union(*per_repo.values()) if per_repo else set()
    oldest = GH_CACHE.get("oldest")
    for it in ledger_items:
        if it.get("exit") != "in-pr":
            continue
        for line in re.findall(FIELD_LINE + r"exit:.*$", it.get("body", ""), re.M):
            date = (re.search(r"\d{4}-\d{2}-\d{2}", line) or [""])[0]
            for repo, n in PR_MENTION.findall(line):
                # numbers per repo (Windows review of #882): agent-brain#860 says nothing about some-suite#860
                nums = per_repo.get(repo, set()) if repo else every
                if int(n) > max(nums, default=0):
                    return True
                if oldest and date and datetime.date.fromtimestamp(oldest).isoformat() <= date and int(n) not in nums:
                    return True
    return False


FULL_PR = re.compile(r"(?<![\w/.-])([\w.-]+/[\w.-]+)#(\d+)\b")


def _pr_state(repo, n):
    """OPEN / MERGED / CLOSED of one PR read directly, "" when it cannot be read (never counted as open).
    OPEN_ITEMS_PR_STATE_FIXTURE (a JSON file {"owner/repo#N": "OPEN"}) answers for fixtures."""
    fx = os.environ.get("OPEN_ITEMS_PR_STATE_FIXTURE")
    if fx:
        return str(load_json(fx, {}).get(f"{repo}#{n}", ""))
    rc, out = run(["gh", "pr", "view", str(n), "-R", repo, "--json", "state", "--jq", ".state"])
    return out.strip() if rc == 0 else ""


def carried_by_pr(ledger_items, pr_items, pr_state=None):
    """An entry whose exit is `in-pr` waits on the open PR its exit line names. Measured
    2026-10-28 on the macOS instance: four entries whose whole remaining work was an open core PR
    printed as the agent's open work with "nothing done yet", next to the same PR in the list.
    Reading any PR number in the entry's text would have hidden two more entries that have work
    beyond their PR, so the writer says it (skill backlog-catch-up), the reader only measures
    whether that PR is still open. A bare `#N` counts only when exactly one open PR has that
    number; with none open the entry is the agent's again — tick it or name what is left."""
    by_num, by_branch = {}, {}
    for p in pr_items:
        by_num.setdefault(p["ref"].rsplit("#", 1)[1], []).append(p["ref"])
        if p.get("branch"):
            by_branch[p["branch"]] = p["ref"]
    for it in ledger_items:
        if it.get("exit") not in ("in-pr", "ai-does-it"):
            continue
        # The newest exit WITH its continuation lines (measured 2026-11-03: an exit naming its PR on the
        # second line read as "no open PR"), plus the check line, which often names the PR's branch.
        blocks = re.findall(FIELD_LINE + r"exit:.*(?:\n(?![\s>*-]*(?:[\w-]+:\s|- \[)).*)*", it.get("body", ""), re.M)
        dated = [(b, (re.search(r"\d{4}-\d{2}-\d{2}", b) or [""])[0]) for b in blocks]
        block = newest_exit(dated)[0] if dated else ""
        text = block + "\n" + "\n".join(re.findall(FIELD_LINE + r"check:.*$", it.get("body", ""), re.M))
        hits, named = set(), bool(PR_MENTION.search(block))
        for repo, n in PR_MENTION.findall(text):
            refs = [r for r in by_num.get(n, []) if not repo or r == f"{repo}#{n}"]
            if len(refs) == 1:
                hits.add(refs[0])
        hits.update(ref for branch, ref in by_branch.items() if re.search(rf"(?<![\w/.-]){re.escape(branch)}(?![\w/.-])", text))
        named = named or bool(hits)
        if it["exit"] == "in-pr" and hits:
            it["waiting_on"] = ("the open PR " + ", ".join(sorted(hits)),
                                "the PR carries this entry; it is listed again once the PR closes")
        elif it["exit"] == "in-pr" and not named:
            # Measured 2026-11-03: "in-pr" with no PR reference read as "no open PR any more".
            it["pr_note"] = "its in-pr exit names no PR at all — add the PR reference (owner/repo#N)"
        elif it["exit"] == "in-pr":
            # Measured 2026-12-05 on the macOS instance: three entries in-pr agent-brain#758 read as "names no open PR
            # any more" right after the PR was opened - the search list (cached, indexed with a lag) did not hold it
            # yet. A named PR missing from the list is read directly before it is called closed.
            live = sorted(f"{o}#{n}" for o, n in FULL_PR.findall(block) if (pr_state or _pr_state)(o, n) == "OPEN")
            if live:
                it["waiting_on"] = ("the open PR " + ", ".join(live),
                                    "the PR carries this entry; it is listed again once the PR closes")
        elif it["exit"] == "ai-does-it" and hits:
            # Measured 2026-11-03: seven entries carried by open PRs printed as the agent's open work
            # because the exit was never moved when the PR opened. The writer decides; the reader says it.
            it["pr_note"] = (f"its exit says ai-does-it, but {', '.join(sorted(hits))} is open — "
                             "write in-pr if the PR carries the rest")
        elif it["exit"] == "ai-does-it" and blocks:
            # Measured 2026-11-06 on the macOS instance (operator decision the same day): an entry whose
            # exit named its PR stood as "ours, nothing done" for 18 sessions after that PR was merged and
            # pinned; a replay over all ledgers found four such entries, two really stale. A repo-qualified
            # reference in the exit block that is not among the open PRs is closed or merged: say it.
            gone = sorted({f"{repo}#{n}" for repo, n in PR_MENTION.findall(blocks[-1]) if repo})
            if gone:
                it["pr_note"] = (f"its exit names {', '.join(gone)}, none of them open any more — "
                                 "tick it or name what is left")


def done_checked(items):
    """Split off the requests whose own `done:` condition reads met (request_done.py): settled by their
    evidence, never work. Measured 2026-12-12 on a Windows instance: 17+ requests printed as work at every
    start after the PR they asked for had merged or the release had been tagged. A condition that cannot be
    read keeps the request open and says so in its line - unreadable is not done."""
    done = []
    for it in items:
        if it.get("kind") != "request" or not it.get("file"):
            continue
        try:
            fm = _lint.frontmatter((Path(it["repo"]) / it["file"]).read_text(encoding="utf-8", errors="replace")) or {}
        except OSError:  # CHECK-OK: an unreadable request file reads as no condition, so the request stays open
            continue
        meta = fm.get("metadata") if isinstance(fm.get("metadata"), dict) else {}
        res = request_done.check(_lint.listify(meta.get("done")))
        if not res:
            continue
        if res[0] == request_done.DONE:
            it["evidence"] = res[1]
            done.append(it)
        else:
            it["text"] += f" [done-check {res[0]}: {res[1]}]"
    gone = {id(i) for i in done}
    return [i for i in items if id(i) not in gone], done


def lookup(store, it):
    """The agent's own class wins; it is keyed by the printed id, or — for an entry with its
    own FILE — by the file name. A LOG entry matches by its full id (`<area>/LOG@<date>#<n>`):
    one id names one entry for good, so a class never passes to another entry."""
    if it.get("file"):
        return store.get(it["id"]) or store.get(it["ref"].rsplit("/", 1)[-1])
    return store.get(it["id"])


PR_ID = re.compile(r"^[\w.-]+#\d+$")


def channel_requests(chans):
    """(channel, requests) per channel; the default shared memory carries no label."""
    return [(c, requests(c["repo"], "" if c["default"] else c["label"])) for c in chans]


def classify(args, cls_file, chans, seen_file=None):
    """Store the agent's class per id. A request id that matches no open request is refused:
    measured 2026-10-10, two calls with the printed short ref of a LOG entry said
    "classified" and the item stayed '?'. PR ids are not checked (that needs the PR search).
    An id the session start LISTED is accepted although it closed since: the Stop gate judges the
    first reply against that start block, so a `?` item answered mid-session could never be
    classified and the first reply stayed blocked (measured twice 2026-10-12, Windows instance;
    the only way out was a hand edit of the class file). The start's list is the counter file."""
    store = load_json(cls_file, {})
    today = datetime.date.today().isoformat()
    reads = [r for _, r in channel_requests(chans)]
    req = None if any(r is None for r in reads) else [i for r in reads for i in r]
    listed = set((load_json(seen_file, {}).get("items") or {}).keys()) if seen_file else set()
    known = None if req is None else ({i["id"] for i in req} | listed
                                      | {i["ref"].rsplit("/", 1)[-1] for i in req if i.get("file")})
    specs = []
    for spec in args:
        key, _, rest = spec.partition("=")
        cls, _, why = rest.partition(":")
        key = key.strip()
        if not key or cls not in ("ai", "human"):
            print(f"!! bad --classify '{spec}' — expected '<id>=ai|human[:why]'")
            return 2
        if not PR_ID.match(key) and not key.startswith("ledger:"):
            if known is None:
                print(f"!! requests NOT readable - '{key}' saved unchecked")
            elif key not in known:
                near = [i["id"] for i in req if key in i["id"]] or [i["id"] for i in req]
                print(f"!! --classify '{key}' matches no open request - nothing saved. Exact ids:")
                for n in near[:10]:
                    print(f"   {n}")
                return 2
        specs.append((key, cls, why))
    for key, cls, why in specs:
        store[key] = {"class": cls, "why": why.strip() or "agent's judgement", "at": today}
        print(f"classified: {key} = {cls}")
    if not save_json(cls_file, store):
        print(f"!! class NOT saved ({cls_file})")
        return 1
    return 0


def line_of(i):
    """The printed line of one open item. The state file keeps it too: a project session shows all of its own items, not only
    those among the N oldest (helpers/project-start.cjs)."""
    if i["n"] > 1 and i.get("ours", "")[:10] >= i["first"]:
        age = f"!! reported in {i['n']} sessions since {i['first']}, last own move {i['ours'][:10]} — still ours"
    elif i["n"] > 1 and "ours" in i:
        age = f"!! reported in {i['n']} sessions since {i['first']}, nothing done yet"
    elif i["n"] > 1:
        # No own move is measured for this source — "nothing done yet" would be a claim.
        age = f"!! reported in {i['n']} sessions since {i['first']}, still open (own moves not measured here)"
    else:
        age = "first report"
    # A date marker is a claim about the work, the work's record is the measurement: a
    # passed date says the marker went stale OR the work is missing, never which one.
    if i["overdue"].startswith("due today"):
        age = f"!! {i['overdue']} — do it, then move or drop the waiting-until line; " + age
    elif i["overdue"]:
        age = (f"!! {i['overdue']} — that date has passed: read the work's own record before calling it "
               "undone, then move or drop the waiting-until line; " + age)
    why = f" ({i['why']})" if i["why"] else ""
    return (f"- [{i['kind']}|{i['cls']}] {i['date']} {i['ref']} — {i['who']}: {i['text']} — {age}{why}{topic_tag(i)}")


def main():
    ap = argparse.ArgumentParser()
    # None = not given (a hand run): ask eco_owner.py. "" = given empty: eco_owner.py found none.
    ap.add_argument("--owner", default=None)
    ap.add_argument("--hook-input", default="")
    ap.add_argument("--repo", default=default_repo())
    ap.add_argument("--root", default=resolve_project_dir(HERE))
    # extend: the hint prints one --classify per item; with the default action only the last one counted.
    ap.add_argument("--classify", nargs="+", action="extend", metavar="ID=ai|human[:why]")
    ap.add_argument("--top", type=int, default=0, help="show only the N oldest items per side (own / operator); 0 = all")
    ap.add_argument("--fresh", action="store_true", help="ask GitHub again, ignore the short cache")
    a = ap.parse_args()
    # --owner is a GitHub account, not the item side the output prints as [..|ai] / [..|human]. Measured 2026-11-03
    # on the macOS instance: a hand run with `--owner ai` searched the foreign account "ai", listed 26 of its PRs as
    # ours and called 30 in-pr exits stale - read as a list of false reports before the call was found.
    if (a.owner or "").lower() in ("ai", "human", "operator", "standing"):
        ap.error(f"--owner {a.owner}: this is a GitHub account (default: the ecosystem's owner), not the item side; "
                 "leave it out for this brain")
    # OS-9: the bootup and the Stop gate parse this output, and the item texts carry the
    # authors' umlauts and dashes. Unpinned, Windows writes the ANSI codepage.
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")

    root = Path(a.root)
    state_dir = root / ".claude-state"
    seen_file, cls_file = state_dir / "open-items-seen.json", state_dir / "open-items-class.json"
    GH_CACHE["file"] = state_dir / "open-items-gh-cache.json"
    # A typo in the env (`5m`) must not blank the list with a ValueError (Windows review 2026-11-17, #555): default, said once.
    try:
        ttl = int(os.environ.get("OPEN_ITEMS_GH_CACHE_TTL", "300") or 0)
    except ValueError:
        print("open-items: OPEN_ITEMS_GH_CACHE_TTL is not a whole number of seconds - using 300", file=sys.stderr)
        ttl = 300
    GH_CACHE["ttl"] = cache_ttl(ttl, a.fresh, a.hook_input)
    # The default shared memory, then every further channel this instance is a member of
    # (scripts/shared_channels.py). A broken channel file reads the default alone and says so.
    try:
        chans, chan_error = shared_channels.member_channels(root, a.repo), ""
    except ValueError as e:
        chans, chan_error = [shared_channels.default_channel(a.repo)], str(e)
    if a.classify:
        return classify(a.classify, cls_file, chans, seen_file)

    hook = {}
    if a.hook_input.strip():
        try:
            hook = json.loads(a.hook_input)
        except ValueError:
            pass
    now = datetime.datetime.now()
    # No session id = a hand run: it is shown, but it never counts as a report.
    sid = hook.get("session_id") or ""
    tdir = Path(hook["transcript_path"]).parent if hook.get("transcript_path") else None
    cfg = load_json(root / ".claude" / "rules" / "open-items.json", {})
    try:
        rules = parked_rules(cfg)
        parked_rx = [rx for rx, _, _ in rules]
        names =[re.escape(n) for n in cfg.get("humans", [])]
        # "an <name>" / "to <name>", but not a machine id built from the name (name-macos).
        human_rx = re.compile(r"\b(an|to|for)\s+(" + "|".join(names) + r")\b(?![-\w])") if names else None
    except re.error:
        rules, parked_rx, human_rx = [], [], None
    # Its own try (content review of #1000): one broken pattern for one machine must neither empty
    # the brain-wide parks and the human addressing above nor park nothing in silence.
    try:
        device_rx = device_parked(cfg)
    except re.error as e:
        print(f"!! device park NOT applied: a pattern in open-items.json devices does not compile ({e})")
        device_rx = []

    seen = load_json(seen_file, {})
    old = seen.get("items", {})
    confirmed = set(seen.get("confirmed", []))
    store = load_json(cls_file, {})
    waits = cfg.get("waiting") or {}  # instance data: {"<id>": {"until": "YYYY-MM-DD", "why": "..."}}
    standing, refused = standing_classes(root)

    known = {}

    def counts(s):
        """A session counts as a report only once its transcript shows the list reached a human.
        The running session counts now — it is the one reporting."""
        if s == sid or s in confirmed:
            return True
        # One read per session and run, a "no" included: asked per item, 67 unconfirmed transcripts were read again for
        # every item, 50 of the 56 s of this run (2026-12-20, macOS instance).
        if s not in known:
            # a report built in the background is not in the SessionStart record: session-bootup-bg.sh marks its delivery,
            # which comes with or after the first prompt (2026-12-20: 59 of 67 uncounted sessions carried the marker)
            known[s] = ((root / ".claude-state" / "bootup-bg" / f"{s}.delivered").is_file()
                        or tdir is not None and reached_a_human(tdir / f"{s}.jsonl"))
            if known[s]:
                confirmed.add(s)
        return known[s]

    owner = a.owner
    if owner is None:  # a hand run asks the resolver the session start asked
        import eco_owner
        owner = eco_owner.resolve(root, sid)[0]
    # Owners written once in the shared memory, the instance's own map on top (an override).
    owners = {**shared_owners(chans[0]["repo"] if chans else None), **(cfg.get("owners") or {})}
    # The four reads side by side (2026-12-15, macOS instance: one after the other they took 13 of a 15 s fresh run -
    # PRs 3.9 s, issues 2.8 s, ledger blames 3.0 s, requests 0.9 s - and the session start's open-items part 20-98 s).
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(4) as pool:
        f_reads = pool.submit(channel_requests, chans)
        f_pr = pool.submit(prs, owner, owners, [c["repo"] for c in chans], cfg.get("pr_owners") or [])
        f_iss = pool.submit(issues, owner, cfg.get("pr_owners") or [])
        f_led = pool.submit(ledgers, root)
        reads, pr, iss, (led, led_unread) = f_reads.result(), f_pr.result(), f_iss.result(), f_led.result()
    req = reads[0][1]
    ses = sessions(root, a.hook_input)
    if pr is not None and stale_for(led or [], pr):
        # STALE CACHE (2026-12-08, macOS instance: entries pointing at #866/#867 read "its in-pr exit names no open PR any
        # more" from a cache written at 08:39, before those PRs existed - the instance runs with a day-long TTL): a PR
        # number above every number in the cached list, or a cache older than the entry's exit date, is read fresh
        # before it is called gone.
        ttl, GH_CACHE["ttl"] = GH_CACHE["ttl"], 0
        pr = prs(owner, owners, [c["repo"] for c in chans], cfg.get("pr_owners") or []) or pr
        GH_CACHE["ttl"] = ttl
    carried_by_pr(led or [], pr or [])
    # No owner is no failed read (nothing a re-run could fix): it gets its own neutral line below.
    # pr stays None, so the PR counters are kept as for an unread source.
    failed = [name for name, v in ([("shared-memory requests" + ("" if c["default"] else f" [{c['label']}]"), r)
                                    for c, r in reads]
                                   + ([("PR search", pr), ("issue search", iss)] if owner else [])
                                   + [("session audit", ses),
                                      ("work ledgers (no readable .claude/rules/ledgers.json)", led)]) if v is None]
    if chan_error:
        failed.append(f"shared-memory channels ({chan_error})")
    failed += [f"ledger {u}" for u in led_unread]
    items = ([i for _, r in reads for i in r or []] + (pr or []) + (iss or []) + (ses or []) + (led or [])
             + wake_items(rules, pr, a.repo))
    items, settled_req = done_checked(items)

    today = now.date().isoformat()
    keep = {}
    for it in items:
        rec = old.get(it["id"]) or {"first": today, "sessions": []}
        rec.pop("text", None)  # a text fingerprint guarded reused LOG ids; the ids are stable now
        w = lookup(waits, it)  # same rule as the class: a LOG entry matches by its full id only
        until = (str(w.get("until", "")), str(w.get("why", ""))) if isinstance(w, dict) else it.get("until")
        it["wait"] = None
        if it.get("waiting_on"):
            it["wait"] = "waiting on {}: {}".format(*it["waiting_on"])
        # The marker's date is the day the work is DUE, so on that day the item is ours again.
        # Quiet through its own date, it surfaced only the morning after, when the sessions of
        # the due day had already done the work and closed without moving the marker (measured
        # 2026-10-15: a measurement done on its date read as missing the next morning).
        elif until and until[0] > today:
            it["wait"] = f"waiting until {until[0]}" + (f": {until[1]}" if until[1] else "")
        why_w = f" ({until[1]})" if until and until[1] else ""
        it["overdue"] = ("" if not until or until[0] > today else
                         f"due today{why_w}" if until[0] == today else f"waited until {until[0]}{why_w}")
        # A wait is not a report: the counter only runs while the move is ours.
        if not it["wait"] and sid and sid not in rec["sessions"]:
            rec["sessions"] = (rec["sessions"] + [sid])[-50:]
        # The latest run's wait, for open-items-gate: a reply may call an item someone else's
        # move only when a run on record says so.
        rec["wait"] = it["wait"]
        keep[it["id"]] = rec
        it["first"], it["n"] = rec["first"], sum(1 for s in rec["sessions"] if counts(s))
        it["parked"] = any(r.search(it["scope"]) for r in parked_rx)
        own = lookup(store, it)
        # A ledger exit is newer than a stored class: it was set by measuring the entry.
        if own and it.get("exit") in ("ai-does-it", "operator-decision"):
            own = None
        it["cls"], it["why"] = (own["class"], own.get("why", "")) if own else auto_class(it, a.repo, human_rx, root)
        it["cls"] = it["cls"] or "?"
        # An operator decision whose check was green from its first run: the answer may already be applied
        # (measured 2026-11-17 on the macOS instance: an entry the operator had decided the day before, its
        # paragraph in place and its check green, stood as "needs you" in the start report — reconcile had
        # named it "negative control missing", and nobody read that against the entry). Reading the record
        # and ticking or sharpening the check is the agent's move; only then may it go to the operator.
        # The way back (Windows review 2026-11-17, #570): a green-from-birth check proves the check weak, not the
        # decision made. The agent that read the record and found the answer NOT in writes `record-read: <date> ...`
        # into the entry; from then on it is the operator's again, marked so.
        if it.get("green_unproven") and it["cls"] == "human":
            if RECORD_READ.search(it.get("body") or ""):
                it["why"] = "an operator decision (record read, answer not in; its check is weak - sharpen it)"
            else:
                it["cls"], it["why"] = "ai", ("its check is green although the box is open - read the record: the answer "
                                              "may be in, tick it with the evidence; if it is not, write `record-read: "
                                              "<date> answer not in` and it returns to the operator")
        # Parked means not WORKED ON, never unanswered: a request from another side in a parked
        # domain still gets an answer (receipt, state, when it resumes). Measured: one such
        # question lay 30 days on the parked line.
        if it["parked"] and it["kind"] == "request":
            it["parked"] = False
            it["cls"] = "ai" if it["cls"] == "?" else it["cls"]
            it["why"] = "parked domain — answer anyway: receipt, state, when it resumes"
        if any(r.search(it["scope"]) for r in device_rx) and it["kind"] != "wake":
            it["parked"] = True   # this machine's role excludes the domain; another machine of the brain owns it
        if it["kind"] == "wake":   # unparking is the operator's call, never the agent's
            it["parked"], it["cls"], it["why"] = False, "human", "the party that paused it moved again"
        # A standing approval covers what the agent may do anyway (ai) or what nobody classified
        # yet — never an item the data gives to a person (circle, addressee, the agent's own class).
        c = standing_match(it, standing, a.repo) if it["cls"] in ("ai", "?") and not it["parked"] else None
        if c:
            it["cls"], it["why"] = "standing", f"standing approval '{c['name']}', granted {c['granted']}"
        if it["wait"]:
            it["cls"] = "wait"
        # Its check is green and the result is fresher than the ledger: the work is done, the box is not. Listed
        # once as "tick it", never as open work (audit-audit 2026-11-02, package D).
        if it.get("tick"):
            it["cls"] = "tick"
        rec.pop("open", None)
        if not it["wait"] and not it["parked"] and it["cls"] != "tick":
            rec["open"] = {"kind": it["kind"], "scope": it["scope"], "cls": it["cls"], "text": it["text"], "line": line_of(it)}
    # A source that failed keeps its old counters — a failed read is not "handled". A further
    # channel's ids carry `<label>:`; with the channel file unreadable, every such id is kept.
    labels = tuple(f"{c['label']}:" for c in chans[1:])
    lost = tuple(f"{c['label']}:" for c, r in reads[1:] if r is None)
    for k, v in old.items():
        is_ses = k.startswith(("start:", "end:"))
        # A ledger key carries ':' and, without an id:, a '#' (`ledger:<file>#<slug>`): it is neither a
        # channel id nor a PR (found 2026-10-28 by the parallel session reading #164).
        is_led = k.startswith("ledger:")
        chan = ":" in k and not is_led and not k.startswith(("start:", "end:", "wake:"))
        if k not in keep and ((req is None and "#" not in k and not is_ses and not is_led and not k.startswith(labels))
                              or k.startswith(lost) or (chan_error and chan)
                              or (pr is None and "#" in k and not is_led) or (ses is None and is_ses)
                              or ((led is None or led_unread) and k.startswith("ledger:"))):
            keep[k] = v
    # Only the bootup (a real session id) writes the counter. Measured 2026-10-09: a hand run
    # with a skipped PR source rewrote the file and dropped every item's history.
    saved = save_json(seen_file, {"items": keep, "confirmed": sorted(confirmed)[-300:],
                                  "last_run": now.isoformat(timespec="seconds")}) if sid else True

    # Standing items form their own group at the end of the active list.
    tick = [i for i in items if i["cls"] == "tick"]
    items = [i for i in items if i["cls"] != "tick"]
    active = sorted((i for i in items if not i["parked"] and i["cls"] != "wait"),
                    key=lambda i: (i["cls"] == "standing", -i["n"], i["date"]))
    waiting = [i for i in items if not i["parked"] and i["cls"] == "wait"]
    parked = [i for i in items if i["parked"]]
    # The head line names its OBJECTS, never one total (operator decision 2026-12-12, question tool, "Wie das Dashboard"):
    # a total over PRs, requests, ledger entries and session ends was relayed into replies turn after turn (96, 100, 99
    # "for us", +330 waiting) while the operator's dashboard counted 54 changes - one word, two objects, and the operator
    # could not tell them apart. Changes (PRs) are counted by whose move they wait on, the way the dashboard filters them;
    # tasks are named, and only those the operator acts on; the AI's own items are the list below, no count to relay.
    changes = [i for i in items if not i["parked"] and i["kind"] == "PR"]
    # an unclassified PR is nobody's move yet (review of #1028): its own word, never folded into "ours"
    moves = [("ours", sum(1 for i in changes if i["cls"] in ("ai", "standing"))),
             ("the operator's", sum(1 for i in changes if i["cls"] == "human")),
             ("others'", sum(1 for i in changes if i["cls"] == "wait")),
             ("not yet classified", sum(1 for i in changes if i["cls"] == "?"))]
    mine = [i for i in active if i["cls"] == "human" and i["kind"] != "PR"]
    print("open for us — changes (PRs) by whose move: " + (" · ".join(f"{w} {n}" for w, n in moves if n) or "none")
          # named by what they are about, never by a file name or a session id (review of #1028)
          + "; tasks for the operator: " + (", ".join(re.sub(r"\s+", " ", i["text"]).strip()[:50] or i["ref"] for i in mine[:5])
                                             + (f" (+{len(mine) - 5} more below)" if len(mine) > 5 else "") if mine else "none")
          + "; own work: the list below (no total for the operator)")
    if os.environ.get("OPEN_ITEMS_COUNTS") == "1":   # fixture seam: the per-class counts the head line carried before
        count = {c: sum(1 for i in active if i["cls"] == c) for c in ("ai", "human", "?", "standing")}
        print(f"counts (fixture seam): open for us: {len(active)} — ai {count['ai']} · human {count['human']} · unclassified {count['?']}"
              + (f" · standing {count['standing']}" if count["standing"] else "")
              + (f" (+{len(waiting)} waiting on others or a date)" if waiting else "")
              + (f" (+{len(parked)} parked)" if parked else ""))
    if tick:
        shown = ", ".join(i["ref"] for i in tick[:8]) + (f" (+{len(tick) - 8} more)" if len(tick) > 8 else "")
        print(f"check green — tick it: {len(tick)} ledger entr(y/ies) whose check passes "
              f"(ledger-reconcile, fresher than the ledger): {shown}")
    if settled_req:
        print(f"done-check met - settled, no work: {len(settled_req)} request(s) whose own `done:` condition reads met: "
              + "; ".join(f"{i['ref']} ({i['evidence']})" for i in settled_req))
    for line in refused:
        print(f"!! open for us: {line}")
    if not saved:
        print(f"!! open for us: repeat counter NOT saved ({seen_file}) — repeats will not get louder")
    for name in failed:
        print(f"!! open for us: {name} NOT checked — this is not 'nothing open'; re-run core/scripts/open-items.py")
    if ses:
        n_end = sum(1 for i in ses if i["id"].startswith("end:"))
        n_start = len(ses) - n_end
        print("!! open for us: "
              + " · ".join(([f"{n_end} past session(s) ended without session-close"] if n_end else [])
                           + ([f"{n_start} session start(s) failed"] if n_start else []))
              + " — clear each before the first reply: read its transcript (session-audit.py --details),"
              + " say the cause and whether work was lost as measured, never ask the operator;"
              + " then core/scripts/session-audit.py --ack <id>")
    if not items and not failed and owner:
        print("- nothing open (requests, PRs and work ledgers read)")
    # Standing PRs need no topic words (the gate names them by number); above a handful they
    # share one line like the waiting ones (measured 2026-10-28: 16 such lines, 4.2 of 20 KB of
    # the session start). A dated one keeps its own line for its date warning.
    collapse = int(os.environ.get("OPEN_ITEMS_WAIT_COLLAPSE", "5") or 5)
    fold = [i for i in active if i["cls"] == "standing" and i["kind"] == "PR" and not i["overdue"]]
    if len(fold) <= collapse:
        fold = []
    # --top N (operator 2026-11-03, question tool: "counts + top 5"): the session start shows the N oldest items per side
    # (own / for the operator); the head line (objects, no total since 2026-12-12) stays whole and the rest is one command away. Measured the same
    # day: the start output was 17.9 KB with the list at 10.3 KB, and Claude Code cuts hook output past 10 000 characters
    # without a sign. Unclassified items always print — they must be classified.
    # The standing group is a side too (audit-audit 2026-12-14 AA-22): --top 5 cut own and operator items while 42 standing
    # lines (13 KB) filled the start to its 32 KiB cut. Folded standing PRs keep their one line.
    hidden = {"ai": [], "human": [], "standing": []}
    if a.top:
        for side in hidden:
            mine = sorted((i for i in active if i["cls"] == side and i not in fold),
                          key=lambda i: (i["first"] or i["date"] or ""))
            hidden[side] = mine[a.top:]
    skip = {id(i) for side in hidden.values() for i in side}
    group = False
    for i in active:
        if id(i) in skip:
            continue
        if i["cls"] == "standing" and not group:
            group = True
            # what start-report-gate.cjs lets through: the old "handle these, then report" ordered a merge it denies
            print("- standing approval — no question needed: report these as under way; merge, push and post only "
                  "from the second turn, unless the first message orders the work:")
        if i in fold:
            continue
        print(line_of(i))
    if skip:
        print(f"- [more] {len(hidden['ai'])} more own, {len(hidden['human'])} more for the operator and "
              f"{len(hidden['standing'])} more under a standing approval (newer than the ones above) - "
              f"full list: core/scripts/open-items.py --owner {owner}"
              # a hidden repeat still gets louder (reporting duty), as the folded PR line does
              + (f" — !! {len(rep)} of them reported in {max(rep)} sessions at most"
                 if (rep := [i["n"] for side in hidden.values() for i in side if i["n"] > 1]) else ""))
    if fold:
        rep = [i["n"] for i in fold if i["n"] > 1]
        print(f"- [PR-standing] {len(fold)} PRs: " + ", ".join(i["ref"] for i in fold)
              + (f" — !! {len(rep)} of them reported in {max(rep)} sessions at most" if rep else " — first report"))
    # Waiting items need no relay; above a handful, one line keeps the start readable
    # (Windows check 2026-10-09: 20 own PRs waiting on that very check filled 20 lines).
    if len(waiting) > collapse:
        print(f"- [wait] {len(waiting)} waiting on others or a date: "
              + ", ".join(i["ref"].rsplit("/", 1)[-1] for i in waiting[:12])
              + (f" (+{len(waiting) - 12})" if len(waiting) > 12 else ""))
    else:
        for i in waiting:
            print(f"- [{i['kind']}|wait] {i['date']} {i['ref']} — {i['who']}: {i['text']} — {i['wait']}")
    if parked:
        print(f"- [parked] {', '.join(i['ref'].rsplit('/', 1)[-1] for i in parked)}")
    if any(i["cls"] == "?" for i in active):
        # No angle brackets in these hints: the session start escapes < and > to protect its
        # own wrapper, so '<id>' reached the operator as '&lt;id&gt;' (measured 2026-10-11).
        print("!! open for us: classify every '?' item once — core/scripts/open-items.py --classify 'ID=ai|human:WHY'")
        # The exact id --classify takes (a file request also answers to its file name).
        for i in active:
            if i["cls"] == "?":
                print(f"   --classify '{i['id']}=ai|human:WHY'")
    if not owner:
        # Last, not among the `- ` lines: open-items-gate.cjs reads the block up to the first
        # line of another shape, and a neutral note is nothing a reply has to carry.
        print('note: open PRs not looked for — no GitHub owner is known for this brain (no "owner" in '
              "config/ecosystem.json, and gh named no login). To list them, set \"owner\" there to the "
              "GitHub org or account whose PRs are yours")
    return 0


if __name__ == "__main__":
    sys.exit(main())
