#!/usr/bin/env python3
"""pr-ball.py — whose move is each open PR, and for how long? One bootup line or silence.

WHY (measured 2026-09-15, core PRs #143/#144): a maintainer review requested changes on a
collaborator's PR; two days later nothing had moved. Both sides had a session-start line
about the ecosystem — "open PRs" named the titles, the shared-memory check named the new
commits and files — and neither said "the next move is yours". Awareness of NEWNESS was
there, awareness of an OBLIGATION was not, so the round-trip stalled with both sides
believing they were waiting on the other.

The line answers one question per PR, from the viewer's side, from GitHub's own state:
  yours  — your PR, and the newest review by someone else requested changes AFTER your
           last commit (the reviewer is waiting on you)
  yours  — your PR, and someone else reviewed or commented after your last commit and
           your last comment (a reply is waiting to be read: an OK to merge, a question)
  review — someone else's PR you are involved in (you reviewed it before, a review was
           requested from you, or its body @-mentions you), with a commit newer than your
           last review or comment (the author is waiting on you)
Every open move is named; drafts never are. Moves open --stall-hours or longer escalate
the line to `!!`.

WHY the reply case and no minimum age (measured 2026-09-22, core PRs #149/#150): a
collaborator posted "OK for merge" as a COMMENT on both, the only kind of review the
ruleset leaves them. The line knew only a CHANGES_REQUESTED review, and only after 24 h,
so the session starting four hours later was told nothing and the operator had to ask.
A move is an obligation from the moment it exists; age decides only how loud it is.

  yours  — your PR in a repo whose PRs need another instance's review (the core), open an
           hour or more, nobody else has said a word on it, and none of your own
           shared-memory texts names its number: the review was never asked for

Input: the JSON of the GraphQL query in helpers/session-bootup.sh on stdin (viewer + search
nodes). Output: nothing, or ONE line. Exit 0 always — a bootup line never blocks a start.
"""
import argparse
import json
import os
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from instance_key import device_parked, is_self, key_in, self_key  # noqa: E402
from project_dir import resolve_project_dir  # noqa: E402
import json_file  # noqa: E402  (the one reader of a brain's JSON)
from shared_answers import checked_head, own_named_numbers, own_shared_shas, sibling_keys_same_os  # noqa: E402
from merge_ready import merge_ready  # noqa: E402  (the same answer open-items.py gives)


# The PR body's own wait mark, the same form open-items.py reads (WAIT_MARK there):
# `waiting-until: YYYY-MM-DD: <why>`. Before that date the PR waits on its condition, not on us;
# on the date it is a move again. WHY (measured 2026-11-08, marketplace #90): the PR carried
# "waiting-until: 2026-11-12: merge once every device runs core v2.1.x" and open-items listed it
# under "waiting", while this line said "!! review - asked, not looked at yet, 133 h" — two
# readers of one PR, only one knew the mark, and the operator was told of a review nobody owed.
WAIT_MARK = re.compile(r"^\s*waiting-until:\s*(\d{4}-\d{2}-\d{2})\b", re.M | re.I)


def waiting(body, now):
    m = WAIT_MARK.search(body or "")
    return bool(m) and m.group(1) > now.strftime("%Y-%m-%d")


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")) if s else None


def nodes(obj, key):
    return ((obj or {}).get(key) or {}).get("nodes") or []


def login(obj):
    return ((obj or {}).get("login") or "").lower()


def is_bot(name):
    return name.endswith("[bot]") or name in ("github-actions", "dependabot")


# Repos whose every PR needs another instance's content review before a merge (rules/
# intelligence.md, Model Routing): the core. A comma list in PR_BALL_ASK_REPOS replaces it.
ASK_REPOS = frozenset(r.strip() for r in os.environ.get("PR_BALL_ASK_REPOS", "agent-brain").split(",") if r.strip())
# A request is posted in the turn the PR opens; an hour leaves room for that turn to end.
ASK_GRACE = timedelta(hours=1)


def moves(data, now, my_key="", shared_shas=frozenset(), asked=frozenset(), ask_repos=ASK_REPOS):
    me = login((data.get("data") or {}).get("viewer"))
    if not me:
        return []
    same_os = sibling_keys_same_os() if my_key else set()

    # "Mine" is login AND instance key: one login can carry several instances (the operator's
    # other machine), and a node with another instance's key is THEIR move, not ours.
    def mine(node, text_field="body"):
        return is_self(login(node.get("author")), me, node.get(text_field), my_key)

    def other(node):
        who = login(node.get("author"))
        return bool(who) and not mine(node)

    out = []
    for pr in nodes((data.get("data") or {}), "search"):
        if not pr or pr.get("isDraft") or waiting(pr.get("body"), now):
            continue
        repo = (pr.get("repository") or {}).get("name", "?")
        name = f'{repo}#{pr.get("number")}'
        commits = nodes(pr, "commits")
        head = (commits[-1] if commits else {}).get("commit") or {}
        last_commit = ts(head.get("committedDate"))
        reviews = [r for r in nodes(pr, "reviews") if r and r.get("submittedAt")]
        since, kind = None, None
        if mine(pr):
            others = sorted((r for r in reviews if other(r)), key=lambda r: ts(r["submittedAt"]))
            if others and others[-1].get("state") == "CHANGES_REQUESTED":
                at = ts(others[-1]["submittedAt"])
                if last_commit is None or at > last_commit:
                    since, kind = at, "yours - changes requested"
            if since is None:
                comments = [c for c in nodes(pr, "comments") if c and c.get("createdAt")]
                theirs = [ts(r["submittedAt"]) for r in others] + [
                    ts(c["createdAt"]) for c in comments
                    if other(c) and not is_bot(login(c.get("author")))]
                seen = [t for t in [last_commit] + [ts(c["createdAt"]) for c in comments
                                                    if mine(c)] if t]
                if theirs and (not seen or max(theirs) > max(seen)):
                    since, kind = max(theirs), "yours - reply since your last commit"
                # Nobody else has said a word, and no own shared-memory text names the PR: the
                # review it needs was never asked for (measured 2026-11-17: eight own core PRs
                # sat ~5 h as "standing" with the review only as a session-log `open end:` line).
                created = ts(pr.get("createdAt")) or last_commit
                if (since is None and not theirs and repo in ask_repos
                        and pr.get("number") not in asked and created
                        and now - created >= ASK_GRACE):
                    since, kind = created, "yours - no review asked"
        elif login(pr.get("author")) != me and merge_ready(pr, head.get("oid"), review_key="reviews"):
            # Another login's PR with macOS and Windows OK at its head, merge state CLEAN: whoever comes
            # first merges (collab-watch step 4) - a move, not silence (measured 2026-11-13: a
            # suite PR with both OKs at one head stood unnamed for 19 days, see merge_ready.py).
            since, kind = last_commit, "merge - macOS and Windows OK at the head, merge state CLEAN"
        else:
            my_reviews = [ts(r["submittedAt"]) for r in reviews if mine(r)]
            touched = my_reviews + [ts(c.get("createdAt")) for c in nodes(pr, "comments")
                                    if c and mine(c) and c.get("createdAt")]
            # A sibling of our OS looked at it (its key in the text): that look stands for ours.
            def same_os_look(node):
                return login(node.get("author")) == me and key_in(node.get("body") or "") in same_os
            touched += [ts(r["submittedAt"]) for r in reviews if same_os_look(r)]
            touched += [ts(c.get("createdAt")) for c in nodes(pr, "comments")
                        if c and c.get("createdAt") and same_os_look(c)]
            requested = any(login(n.get("requestedReviewer")) == me for n in nodes(pr, "reviewRequests") if n)
            mentioned = f"@{me}" in (pr.get("body") or "").lower()
            # Another instance under OUR login opened it: that is a hand-over between the
            # operator's machines, so it is our move just like a review request (measured
            # 2026-10-11: the other machine's test fix waited for a second OK nobody was shown).
            sibling = login(pr.get("author")) == me
            # Our answer naming THIS head in the shared memory is our look at it
            # (shared_answers.py) — the request asked for the answer there, not on the PR.
            if checked_head(head.get("oid"), shared_shas):
                continue
            if (my_reviews or requested or mentioned or sibling) and last_commit is not None:
                last_touch = max(touched) if touched else None
                if last_touch is None or last_commit > last_touch:
                    since, kind = last_commit, "review - new commits since your last look" if last_touch else "review - asked, not looked at yet"
        if since is None:
            continue
        hours = (now - since).total_seconds() / 3600
        out.append((hours, f"{name} {kind}, {int(hours)} h"))
    return sorted(out, reverse=True)


def pages(raw):
    """One answer from `gh api graphql --paginate`: the pages arrive as JSON objects one after the other. Their search
    nodes are joined into the first page; one object (the old single-page call, a fixture) is read as it stands.
    Measured 2026-12-06 on a macOS instance: the start's one page of 100 read 100 of 109 open PRs."""
    dec, i, docs = json.JSONDecoder(), 0, []
    while True:
        while i < len(raw) and raw[i].isspace():
            i += 1
        if i >= len(raw):
            break
        doc, i = dec.raw_decode(raw, i)
        docs.append(doc)
    if not docs:
        raise ValueError("no JSON")
    first = docs[0]
    search = ((first.get("data") or {}).get("search") if isinstance(first, dict) else None)
    if isinstance(search, dict):
        for d in docs[1:]:
            more = ((d.get("data") or {}).get("search") or {}) if isinstance(d, dict) else {}
            search.setdefault("nodes", []).extend(more.get("nodes") or [])
    return first


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--now", help="ISO time, default: now (for fixtures)")
    ap.add_argument("--stall-hours", type=float, default=24)
    a = ap.parse_args()
    now = ts(a.now) if a.now else datetime.now(timezone.utc)
    sys.stdin.reconfigure(encoding="utf-8")  # gh writes UTF-8; Windows would decode cp1252 (OS-23)
    # A failed or empty gh answer is said, never silence: silence reads as "nothing waits on you" (design review
    # 2026-12-03: the bootup's PR query answered HTTP 502 on 2 of 3 tries and the start said nothing).
    raw = sys.stdin.read()
    try:
        data = pages(raw)
    except ValueError:
        print("!! PR moves NOT checked: gh gave no readable answer (offline, a 5xx, or a timeout) - rerun the start or "
              "`python scripts/pr-ball.py` with the bootup's query")
        return 0
    if not isinstance(data, dict) or data.get("errors") or not ((data.get("data") or {}).get("search")):
        err = (data.get("errors") or [{}])[0].get("message", "no search in the answer") if isinstance(data, dict) else "no object"
        print(f"!! PR moves NOT checked: {str(err)[:120]}")
        return 0
    found = moves(data, now, self_key(), own_shared_shas(), own_named_numbers())
    # A repo parked for THIS machine (open-items.json devices.<self>.parked) belongs to another machine of the
    # brain: its moves are that machine's (2026-12-11: a content machine's start named a grandMA3-suite PR as waiting).
    notes = []
    cfg = json_file.load(Path(resolve_project_dir()) / ".claude" / "rules" / "open-items.json", {}, notes=notes)
    for n in notes:
        print(f"!! device park NOT read: {n}")
    try:
        dev_rx = device_parked(cfg)
    except re.error as e:
        print(f"!! device park NOT applied: a pattern in open-items.json devices does not compile ({e})")
        dev_rx = []
    found = [f for f in found if not any(r.search(f[1].split(" ", 1)[0]) for r in dev_rx)]
    # A cut search is said, never read as the whole list (measured 2026-11-03: 59 open PRs
    # against a page of 40 — the rest fell off silently).
    search = (data.get("data") or {}).get("search") or {}
    total, read = search.get("issueCount") or 0, len(search.get("nodes") or [])
    if total > read:
        print(f"!! PR search cut: {read} of {total} open PRs read - the PR line below covers only those")
    if found:
        # ASCII only: Python prints through the console code page on Windows, and a dash
        # or middle dot arrived there as a replacement character (Windows runner, 2026-09-15).
        loud = "!! " if found[0][0] >= a.stall_hours else ""
        # a cut list says how much it cut (design review 2026-12-03: 33 moves, 6 printed, no count)
        cut = f" ({min(6, len(found))} of {len(found)}, oldest first - the rest: `python scripts/open-items.py`)" \
            if len(found) > 6 else ""
        print(loud + f"PR waiting on you{cut}: " + " | ".join(text for _, text in found[:6]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
