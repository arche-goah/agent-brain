#!/usr/bin/env python3
"""repo-activity-filter.py -- turn one raw GitHub answer into event lines + a cursor line.

Called by scripts/repo-activity-watch.sh once per repo and channel, with the JSON on stdin:

  gh api repos/<o>/<r>/issues/comments?since=... | repo-activity-filter.py comments <o>/<r> <since> <self> <only>
  gh pr list --json number,title,author,createdAt,headRefName | ... open   <o>/<r> <since> <self> <only>
  gh pr list --json number,title,mergedBy,mergedAt,headRefName | ... merged <o>/<r> <since> <self> <only>
  gh run list --json workflowName,event,headBranch,status,conclusion,createdAt,updatedAt,url
                                                              | ... runs   <o>/<r> <since> <self> <only>
  gh api graphql (pull requests by updatedAt, each with its last reviews)
                                                              | ... reviews <o>/<r> <since> <self> <only>

Each call has its OWN cursor in the caller (one per repo and kind, 2026-12-03): <since> is that
kind's cursor, and the CURSOR line moves only that one. A shared cursor let a failed comments
call ride on a succeeded runs call past comments nobody had read.

Env from the caller:
  REPO_ACTIVITY_MORE=1   `comments` only: the caller stopped paging at its page cap while the
                         last page was still full. The cursor then moves only to the newest
                         creation time strictly BELOW the newest one delivered, so the next round
                         reads the rest (and the ties of that last second) - nothing skipped,
                         nothing twice. The comment endpoints are asked `sort=created&direction=asc`,
                         so every comment not yet delivered is created at or after that point.
  REPO_ACTIVITY_LIMIT=N  `merged`, `runs`, `reviews`: the newest-first list size asked for. A
                         full list whose OLDEST item is still newer than <since> has a gap behind
                         it; that is said as a WATCH-ERROR line instead of passing in silence.
  REPO_ACTIVITY_SEEN=F   `reviews` only: review URLs already said while the cursor was held; skipped.
  REPO_ACTIVITY_HOLD=1   `reviews` only: the caller's pages did not reach the cursor (page cap, empty
                         page): no CURSOR line, and the URLs said are appended to F.

WHY PYTHON AND NOT `gh --jq`: the filter is the one place a watch can look armed and be
blind, so it needs a fixture on every OS -- and a fixture can fake `gh` (it is just a
program on PATH) but cannot fake gh's built-in jq, and a standalone jq is missing on a
stock Windows workstation. Raw JSON in, lines out, testable everywhere.

Rules carried here, each one measured on the proving instance:
  * `since` is INCLUSIVE on GitHub's side, and the cursor is the newest timestamp seen --
    without the strict `>` below the newest comment re-enters every round and is reported
    forever. Repeat noise trains the reader to ignore the watcher.
  * <self> defaults to "-" (a login that cannot match): one operator's machines share ONE
    account, so an author filter swallows exactly the other own machine's contributions.
  * A MERGE is judged by `mergedBy`, never by `author`: the other party merging OUR pull
    request is the event wanted, and an author filter would drop it.
  * The CURSOR line covers every item GitHub returned, reported or filtered -- a filtered
    event is gone for good, also after the filter is lifted. That price is stated, not hidden.
  * `reviews` reports review OBJECTS: an approval or a "changes requested" carries no inline
    comment, so the comment endpoints never saw it. A COMMENTED review with an empty body is
    only the container of inline comments, which arrive as COMMENT lines already - skipped.
  * `runs` reports RED runs only (CI-RED lines) and ignores the login filters: a red check
    on a watched repo is the finding whoever pushed. Its cursor is the newest `updatedAt`
    of a COMPLETED run -- a running run stamps itself again when it ends, so it re-enters.
    A cancelled run superseded by a newer run of the same workflow on the same branch is
    GitHub's concurrency at work and stays silent; a cancelled run that is still the newest
    is reported (the 2026-10-13 case: a macOS job that never got a runner).

Output: event lines; lines that carry a branch are "<branch>\\t<text>" so the caller can
mark branches that exist in the local clone; last line "CURSOR <newest timestamp>".
"""
from __future__ import annotations

import json
import os
import sys

sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # parsed by bash (OS-9)
sys.stdin.reconfigure(encoding="utf-8")  # gh writes UTF-8; Windows would decode cp1252 (OS-23)
sys.stderr.reconfigure(encoding="utf-8")

TS = {"comments": "created_at", "open": "createdAt", "merged": "mergedAt", "runs": "updatedAt",
      "reviews": "submittedAt"}
# A review in one of these states is a verdict and is reported even without a body.
VERDICT = {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}

# Every terminal state of a workflow run that is not green. `cancelled` is in: a run whose
# macOS job never got a runner ends as cancelled, not failed (measured 2026-10-13, core PR
# #267: red for fifteen minutes, found by the operator, because the only watcher was the
# per-PR ci-watch nobody had armed for that push).
RED = {"failure", "cancelled", "timed_out", "startup_failure", "action_required"}


def login(obj) -> str:
    return (obj or {}).get("login") or "?"


def pushes(items: list, repo: str, self_login: str, only_set: set) -> None:
    """New commits on a PR that was already open. Measured 2026-11-01 on the macOS instance: a
    collaborator's AI pushed a commit to an open PR (the public marketplace pins) and the watch
    said nothing - `open` keys on `createdAt`, which a push does not move; the operator reported
    it by hand. The heads of the open PRs are kept in $REPO_ACTIVITY_HEADS (a JSON file the
    caller owns); a PR seen for the first time is stored, not reported, so arming the watch
    floods nothing. The PR's author is the filter (who pushed is not in the list answer)."""
    path = os.environ.get("REPO_ACTIVITY_HEADS")
    if not path:
        return
    try:
        with open(path, encoding="utf-8") as f:
            heads = json.load(f)
    except (OSError, ValueError):
        heads = {}
    for it in items:
        oid = it.get("headRefOid")
        if not oid:
            continue
        k = f"{repo}#{it.get('number')}"
        old = heads.get(k)
        # A draft turned ready is the author's "done" - the event a merger waits for, and it moves no
        # `createdAt` either (same class as the push, swept 2026-11-01). Kept as "<oid> draft".
        draft = bool(it.get("isDraft"))
        heads[k] = oid + (" draft" if draft else "")
        who = login(it.get("author"))
        if not old or who == self_login or (only_set and who not in only_set):
            continue
        old_oid, was_draft = old.split(" ")[0], old.endswith(" draft")
        if old_oid != oid:
            print(f"{it.get('headRefName', '')}\tPUSH {repo} #{it.get('number')}: {it.get('title', '')} "
                  f"(new head {oid[:7]}, was {old_oid[:7]}; PR by {who})")
        if was_draft and not draft:
            print(f"{it.get('headRefName', '')}\tREADY {repo} #{it.get('number')}: {it.get('title', '')} "
                  f"(draft marked ready for review; PR by {who})")
    try:
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(heads, f, indent=0, sort_keys=True)
    except OSError:
        print(f"WATCH-ERROR: cannot write the PR heads to {path} - new commits on open PRs are NOT reported")


def superseded(run: dict, runs: list) -> bool:
    """A red run is noise when a NEWER run of the same workflow and EVENT on the same branch exists (a push run does
    not answer a red hand-started full run - the #935 review):
    GitHub's concurrency cancels the older push's run on purpose (two merges a minute apart),
    and a failure of an older head is answered by the run of the newer one. A red run that is
    still the newest on its branch is the real thing — nobody re-ran it, the branch sits red."""
    return any(o is not run
               and o.get("workflowName") == run.get("workflowName")
               and o.get("headBranch") == run.get("headBranch")
               and o.get("event") == run.get("event")
               and (o.get("createdAt") or "") > (run.get("createdAt") or "")
               for o in runs)


def red_runs(items: list, repo: str, since: str) -> None:
    """One line per red run newer than the cursor. No login filter here on purpose: a red
    run on a watched repo concerns whoever watches it, whichever account pushed."""
    for it in items:
        if (it.get("updatedAt") or "") <= since or it.get("status") != "completed":
            continue
        concl = it.get("conclusion") or ""
        # Any red run, not only a cancelled one, is old news once a newer run of the same workflow stands on its
        # branch: that newer run speaks for the head and reports itself if red. Measured 2026-11-10 (heavy-metal
        # #124): the failed run of the OLD head 076f1e8 was reported after the push to 08239f8, whose run passed,
        # in two sessions at once.
        if concl not in RED or superseded(it, items):
            continue
        br = it.get("headBranch") or ""
        print(f"{br}\tCI-RED {repo} {it.get('workflowName', '?')} on {br} "
              f"({it.get('event', '?')}, {concl}) {it.get('url', '')}")


def documents(raw: str) -> list:
    """Every JSON document in `raw`: the caller concatenates the pages of one paged call."""
    dec, i, out = json.JSONDecoder(), 0, []
    while i < len(raw):
        if raw[i].isspace():
            i += 1
            continue
        obj, i = dec.raw_decode(raw, i)
        out.append(obj)
    return out


def review_items(docs: list, repo: str, since: str, limit: int) -> list:
    """Flatten the GraphQL answer (one document per page, the caller pages down to the cursor and says
    a cut at its page cap) to one dict per review; a PR that moved up between two page calls comes
    twice and counts once. REPO_ACTIVITY_LIMIT still says a single unpaged answer that is cut."""
    items, seen = [], set()
    prs_all = [pr for doc in docs for pr in doc["data"]["repository"]["pullRequests"]["nodes"]]
    if limit and len(prs_all) >= limit and min(p.get("updatedAt") or "" for p in prs_all) > since:
        print(f"WATCH-ERROR {repo} reviews: all {len(prs_all)} pull requests asked for changed since {since} - "
              f"reviews on older-changed ones are NOT read")
    for pr in prs_all:
        if pr.get("number") in seen:
            continue
        seen.add(pr.get("number"))
        conn = pr.get("reviews") or {}
        nodes = [r for r in conn.get("nodes") or [] if r]
        stamps = [r.get("submittedAt") or "" for r in nodes]
        if (conn.get("totalCount") or 0) > len(nodes) and stamps and min(stamps) > since:
            print(f"WATCH-ERROR {repo} reviews: #{pr.get('number')} has more reviews since {since} "
                  f"than the {len(nodes)} read - the older ones are NOT read")
        items += nodes
    return items


def newest_first_gap(items: list, key: str, repo: str, mode: str, since: str, limit: int) -> None:
    """A newest-first list that came back full and reaches nowhere near the cursor has a hole."""
    stamps = [it.get(key) or "" for it in items]
    if limit and len(items) >= limit and min(stamps) > since:
        print(f"WATCH-ERROR {repo} {mode}: all {len(items)} asked for are newer than {since} - "
              f"older ones down to the cursor are NOT read")


def main(argv: list) -> int:
    if len(argv) != 6 or argv[1] not in TS:
        print("usage: repo-activity-filter.py <comments|open|merged|runs|reviews> <owner/repo> <since> <self> <only>",
              file=sys.stderr)
        return 64
    mode, repo, since, self_login, only = argv[1:]
    only_set = set(only.split()) - {"-"}
    try:
        limit = int(os.environ.get("REPO_ACTIVITY_LIMIT") or 0)
    except ValueError:
        limit = 0
    raw = sys.stdin.read().strip()
    if not raw:
        return 0  # gh failed or answered nothing; the caller says a failed call
    try:
        docs = documents(raw)
        if mode == "reviews":
            items = review_items(docs, repo, since, limit)
        else:
            if not all(isinstance(d, list) for d in docs):
                raise ValueError("not a list")
            items = [it for d in docs for it in d]
    except (ValueError, KeyError, TypeError):
        print(f"WATCH-ERROR {repo} {mode}: unreadable answer - its cursor stays")
        return 0

    key = TS[mode]
    if mode in ("merged", "runs"):
        newest_first_gap(items, key, repo, mode, since, limit)
    if mode == "comments":
        # Pages of one round can overlap by one when a comment starts to match `since` between two page
        # calls (an edit shifts the ascending offsets); the same comment twice is the same event once.
        seen, uniq = set(), []
        for it in items:
            ident = it.get("id") or it.get("html_url")
            if ident is None or ident not in seen:
                seen.add(ident)
                uniq.append(it)
        items = uniq
    cutoff = ""
    if mode == "comments" and os.environ.get("REPO_ACTIVITY_MORE") == "1":
        cutoff = max((it.get(key) or "" for it in items), default="")
        items = [it for it in items if (it.get(key) or "") < cutoff]
        if not any((it.get(key) or "") > since for it in items):
            print(f"WATCH-ERROR {repo} comments: every page up to the cap holds nothing newer to move to "
                  f"(edited old comments or one second's burst) - raise WATCH_MAX_PAGES; cursor stays at {since}")
            return 0
    if mode == "open":
        pushes(items, repo, self_login, only_set)
    if mode == "runs":
        red_runs(items, repo, since)
        items = [it for it in items if it.get("status") == "completed"]  # a running run moves its stamp again
    seen_file = os.environ.get("REPO_ACTIVITY_SEEN") if mode == "reviews" else None
    hold = mode == "reviews" and os.environ.get("REPO_ACTIVITY_HOLD") == "1"
    seen = set()
    if seen_file and os.path.exists(seen_file):
        with open(seen_file, encoding="utf-8") as fh:
            seen = {ln.strip() for ln in fh if ln.strip()}
    said = []
    for it in items:
        ts = it.get(key) or ""
        if ts <= since or mode == "runs":
            continue
        if mode == "reviews":
            url = it.get("url") or ""
            if url in seen:
                continue  # said in an earlier round that held the cursor
            seen.add(url)
            said.append(url)
        if mode == "comments":
            who = login(it.get("user"))
        elif mode in ("open", "reviews"):
            who = login(it.get("author"))
        else:
            who = login(it.get("mergedBy"))
        if who == self_login or (only_set and who not in only_set):
            continue
        body = " ".join((it.get("body") or "").split())[:160]
        if mode == "comments":
            print(f"COMMENT {repo} {it.get('html_url', '')} [{who}] {ts} :: {body}")
        elif mode == "reviews":
            state = it.get("state") or "?"
            if state in VERDICT or body:
                print(f"REVIEW {repo} {it.get('url', '')} [{who}] {ts} :: {state} {body}".rstrip())
        elif mode == "open":
            print(f"{it.get('headRefName', '')}\tPR {repo} #{it.get('number')}: {it.get('title', '')} ({who})")
        else:
            print(f"{it.get('headRefName', '')}\tMERGED {repo} #{it.get('number')}: "
                  f"{it.get('title', '')} (merged by {who})")

    if hold:
        # The caller's pages did not reach the cursor: what lies behind them may be older than every
        # review read here, so the cursor stays and what was said is remembered instead.
        if seen_file and said:
            with open(seen_file, "a", encoding="utf-8") as fh:
                fh.write("".join(u + "\n" for u in said))
        return 0
    newest = max((it.get(key) or "" for it in items), default="")
    if newest:
        print(f"CURSOR {newest}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
