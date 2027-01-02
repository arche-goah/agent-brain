#!/usr/bin/env python3
"""core-check.py — the weekly core check: every open obligation across GitHub, the shared memory and
the instance's ledgers, read whole, judged by checks that are pure functions over one table.

WHY (operator order 2026-12-03, design docs/core-check-design.md): in one evening 26 review comments of
the Windows instance sat unread for ~4.5 h, eight PRs were never asked for review, findings were owned by
a closed session and answered requests stayed `open`. Every reader that existed was start-time,
own-addressed, capped or silent on error, and the one carrier of "a standing watch lives" was in record
mode with no reader of its record. The operator: "a weekly core check ... dense and safe ... not again a
holey test that lets everything through", "generic, not superficial and not overfitted to the current
case". So the population is every open item of every kind, in every watched repo, for both parties.

Built: C0 (run integrity), C1 (concrete next actor), C2 (an answer reaches the asker's state), C3 (an
obligation survives its owner), C4 (due and escalation), C5 (asserted states re-measured), C6 (readers saw
what was delivered), C7 (every duty has a live carrier), C8 (both parties ran, readings agree). Parts not
built are listed in NOT_BUILT and named in every result, so a GREEN is never read as more than it covers.

Two steps, both on the same table:
  collect  reads the sources and writes RAW rows (facts: PR events with their verdict, open requests,
           ledger entries) plus one count per source, read vs expected. A source that failed or was cut is
           recorded as such; nothing is dropped silently (W5, W10).
  judge    derives each row's actor and carrier, due class and stage, and runs the checks. Derivation
           lives HERE, not in collect, so a fixture table of raw facts tests the derivation too (a table
           with pre-made answers would test nothing, W3).
Verdict per check: GREEN (population read whole, nothing found), AMBER (partial finding), RED (finding),
INCOMPLETE (a source failed or was cut and nothing red was found — never green). Exit 0 GREEN, 1 any
RED/AMBER, 2 INCOMPLETE, 3 usage.

Usage:
  core-check.py collect [--root <brain>] [--out <file>] [--core-repo <owner/name>] [--no-fetch]
  core-check.py judge   [--root <brain>] [--table <file>] [--now <ISO>] [--json <result file>]
  core-check.py result  <path> [--root <brain>] [--table <file>] [--now <ISO>]
                        writes the run's result file (design section 4) to <path>, nowhere else
  core-check.py run     [--root <brain>]
                        the whole run: collect, judge, and the result file in the shared-memory clone; names the one
                        path to commit. Reads only, everywhere else.
  core-check.py due     <shared-memory clone> [--now <ISO>] [--start]
                        the session-start line (design section 5); never silent, exit 0. With --start (the session
                        start): prints nothing while a run is not due or this party runs no core check, else the
                        line with the command
  core-check.py --fixture <table.json>      judge a given table offline (no network, no brain)
Stdlib only (node runs the one OS-review reader and the stop dispatcher's list at collect time).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from importlib import import_module
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from instance_key import key_for, key_in, self_id  # noqa: E402
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

DATA = HERE.parent / "core-check.json"
REQUIRED_SOURCES = ("github:repos", "github:search", "shared-memory", "ledgers")
NOT_BUILT = ("C6 open-items and inbox replay (only the session-start PR line is replayed)",
             "C7 watch gap (needs the watch heartbeat, design section 7 P2)",
             "C5 CHANGELOG/pin vs tag and register 'fixed' vs its check")
RANK = {"GREEN": 0, "AMBER": 1, "INCOMPLETE": 2, "RED": 3}


def load_json(path, default=None):
    """`default` when the file is absent; a present file that is no readable JSON is named on stderr, then `default`."""
    notes = []
    value = json_file.load(path, default, notes=notes)
    for n in notes:
        print(f"core-check: {n}", file=sys.stderr)
    return value


def ts(s):
    """An aware datetime from an ISO time or a bare date (00:00 UTC), None when unparsable."""
    if not s or not isinstance(s, str):
        return None
    try:
        d = datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:  # CHECK-OK: ts() documents None for an unparsable time; callers skip such an event (events without a readable time cannot be ordered)
        return None
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def iso(d):
    return d.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") if d else None


# ---------------------------------------------------------------------------------------------------------
# Verdict of a GitHub text — the vocabulary of helpers/merge-request-gate.cjs and helpers/os-review.cjs,
# ported. "finding" = a blocking finding; "ok" = a verdict that clears; None = no verdict ("will review
# tomorrow", "seen"). A text with both is a finding: an OK beside an open finding clears nothing.
# ---------------------------------------------------------------------------------------------------------
FINDING_FORM = re.compile(r"\*\*finding \(builder(?![^)\n]*non-blocking)", re.I)
OS_FAIL = re.compile(r"\b(?:windows|macos|linux)(?:\s+(?:hand\s+)?(?:check|review|test)s?)?[\s:*_-]*(?:fail(?:ed|s)?|not ok)\b", re.I)
BEFORE_MERGE = re.compile(r"recommended before merge(?!, not blocking)", re.I)
# A line that starts with "finding"/"FAIL" (merge-request-gate FINDING_RX) — but not "Findings: 0", "finding
# fixed", "no finding", "non-blocking" (the false holds of 2026-12-02 were exactly these shapes).
FINDING_LINE = re.compile(r"^\s*(?:[-*>]\s*)*(?:\*\*)?(?:finding|FAIL)\b(?!s)(?![^\n]*\b(?:fixed|closed|resolved|none|non-blocking|no longer)\b)(?!\s*[:=]?\s*0\b)", re.I | re.M)
OK_STATEMENT = re.compile(
    r"\b(?:macos|windows|linux)(?:\s+\d+)?[\s*:_,-]*(?:(?:hand\s+)?(?:check|review|test)s?[\s*:_-]*)?(?:ok|pass(?:es|ed)?|green)\b"
    r"|\bok (?:at|for) (?:the )?(?:head|merge)\b|\blgtm\b", re.I)
NOT_OK = re.compile(r"\b(?:no|not)\s+[*_]*(?:macos|windows|linux)?[*_]*\s*(?:hand\s+)?(?:ok|pass)\b"
                    r"|\b(?:ok|approve)\s+(?:once|when|if|after|as soon as)\b", re.I)
REVIEW_FORM = re.compile(r"<!--\s*os-review:([^>]*)-->", re.I)
CODE = re.compile(r"```.*?```|`[^`\n]*`", re.S)


def verdict_of(text, state=None):
    state = (state or "").upper()
    body = CODE.sub(" ", text or "")
    forms = [dict(f.split("=", 1) for f in m.group(1).split() if "=" in f) for m in REVIEW_FORM.finditer(body)]
    if state == "CHANGES_REQUESTED" or FINDING_FORM.search(body) or OS_FAIL.search(body) \
            or BEFORE_MERGE.search(body) or FINDING_LINE.search(body) \
            or any(f.get("verdict", "").lower() == "fail" for f in forms):
        return "finding"
    if state == "APPROVED" or any(f.get("verdict", "").lower() == "ok" for f in forms):
        return "ok"
    if OK_STATEMENT.search(NOT_OK.sub(" ", body)):
        return "ok"
    return None


# ---------------------------------------------------------------------------------------------------------
# collect — GitHub
# ---------------------------------------------------------------------------------------------------------
def gh_runner(args):
    p = subprocess.run(["gh", *args], capture_output=True, text=True, encoding="utf-8", errors="replace",
                       stdin=subprocess.DEVNULL, timeout=120)
    return p.returncode, p.stdout, p.stderr


def gh_json(args, run=gh_runner, retries=3, sleep=time.sleep):
    """(data, error). Retried with backoff; a call that keeps failing is an error string, never an empty
    result (W5: the bootup's 502 was silence). GraphQL partial data with errors comes back as data plus
    the error text, so the caller decides which nulls are failures."""
    err = ""
    for attempt in range(retries):
        try:
            rc, out, stderr = run(args)
        except (OSError, subprocess.TimeoutExpired) as e:
            rc, out, stderr = 1, "", str(e)
        try:
            data = json.loads(out) if out and out.strip() else None
        except ValueError:
            data = None
        if rc == 0 and isinstance(data, dict) and not data.get("errors"):
            return data, None
        err = (stderr or "").strip().splitlines()[-1:] or [f"rc {rc}"]
        err = err[0][:200]
        if isinstance(data, dict) and data.get("errors"):
            msgs = "; ".join(str(e.get("message", ""))[:120] for e in data["errors"][:3])
            err = msgs or err
            if data.get("data") is not None and all(e.get("type") == "NOT_FOUND" for e in data["errors"]):
                return data, err   # partial: the caller reads which alias was not found
        if attempt < retries - 1:
            sleep(2 ** (attempt + 1))
    return None, err or "no output"


AUTHOR = "author { login }"
EVENT_COMMENT = f"{AUTHOR} createdAt body url"
EVENT_REVIEW = f"{AUTHOR} state submittedAt body url"
PR_FIELDS = f"""id number title url isDraft createdAt body baseRefName mergeStateStatus repository {{ nameWithOwner name }} {AUTHOR}
  commits(last: 1) {{ nodes {{ commit {{ oid committedDate statusCheckRollup {{ state }} }} }} }}
  comments(first: 100) {{ totalCount pageInfo {{ hasNextPage endCursor }} nodes {{ {EVENT_COMMENT} }} }}
  reviews(first: 100) {{ totalCount pageInfo {{ hasNextPage endCursor }} nodes {{ {EVENT_REVIEW} }} }}
  reviewRequests(first: 20) {{ nodes {{ requestedReviewer {{ ... on User {{ login }} }} }} }}"""
SEARCH = ("query($q: String!, $first: Int!, $after: String) { viewer { login } search(query: $q, type: ISSUE, first: $first, "
          "after: $after) { issueCount pageInfo { hasNextPage endCursor } nodes { ... on PullRequest { "
          + PR_FIELDS + " } } } }")
CONN_PAGE = ("query($id: ID!, $after: String) { node(id: $id) { ... on PullRequest { %s(first: 100, after: $after) "
             "{ totalCount pageInfo { hasNextPage endCursor } nodes { %s } } } } }")
RISK_LINE = re.compile(r"^Risk:\s*(low|medium|high)\b", re.I | re.M)
WAIT_MARK = re.compile(r"^\s*waiting-until:\s*(\d{4}-\d{2}-\d{2})\b", re.M | re.I)


def gql(query, run, retries, sleep, **variables):
    args = ["api", "graphql", "-f", f"query={query}"]
    for k, v in variables.items():
        if v is None:
            continue
        args += ["-F" if isinstance(v, int) else "-f", f"{k}={v}"]
    return gh_json(args, run, retries, sleep)


def full_connection(pr, name, fields, run, retries, sleep):
    """Every node of a PR's comments/reviews, paged; (nodes, error)."""
    conn = pr.get(name) or {}
    nodes = list(conn.get("nodes") or [])
    page = conn.get("pageInfo") or {}
    while page.get("hasNextPage"):
        data, err = gql(CONN_PAGE % (name, fields), run, retries, sleep, id=pr.get("id"), after=page.get("endCursor"))
        got = (((data or {}).get("data") or {}).get("node") or {}).get(name) if data else None
        if err or not got:
            return nodes, f"{name} page after {len(nodes)}: {err or 'empty page'}"
        if not got.get("nodes"):
            return nodes, f"{name} page after {len(nodes)}: empty page with more announced"
        nodes += got["nodes"]
        page = got.get("pageInfo") or {}
    total = conn.get("totalCount")
    if isinstance(total, int) and total != len(nodes):
        return nodes, f"{name}: read {len(nodes)} of {total}"
    return nodes, None


def pr_row(pr, run, retries, sleep, problems):
    """A raw PR row: facts only. Comment and review bodies are reduced to who, when, key and verdict."""
    repo = (pr.get("repository") or {}).get("nameWithOwner", "?")
    name = f"{repo}#{pr.get('number')}"
    events = []
    for conn, fields, kind in (("comments", EVENT_COMMENT, "comment"), ("reviews", EVENT_REVIEW, "review")):
        nodes, err = full_connection(pr, conn, fields, run, retries, sleep)
        if err:
            problems.append(f"{name} {err}")
        pr[conn] = {**(pr.get(conn) or {}), "nodes": nodes}   # the whole thread, for the reader replay (C6)
        for n in nodes:
            if not n:
                continue
            events.append({"type": kind, "login": ((n.get("author") or {}).get("login") or "").lower(),
                           "key": key_in(n.get("body")), "at": n.get("createdAt") or n.get("submittedAt"),
                           "state": n.get("state"), "verdict": verdict_of(n.get("body"), n.get("state")),
                           "url": n.get("url")})
    commit = (((pr.get("commits") or {}).get("nodes") or [{}])[-1] or {}).get("commit") or {}
    wait = WAIT_MARK.search(pr.get("body") or "")
    return {"kind": "pr", "id": f"pr:{name}", "repo": repo, "number": pr.get("number"), "url": pr.get("url"),
            "title": (pr.get("title") or "")[:120], "open": True, "created": pr.get("createdAt"),
            "draft": bool(pr.get("isDraft")), "waiting_until": wait.group(1) if wait else None,
            "author": {"login": ((pr.get("author") or {}).get("login") or "").lower(), "key": key_in(pr.get("body"))},
            "head": {"oid": commit.get("oid"), "at": commit.get("committedDate"),
                     "checks": (commit.get("statusCheckRollup") or {}).get("state")},
            "merge_state": pr.get("mergeStateStatus"),
            # a merge train names its members as `- #N <branch> <sha>` lines; their OS checks happen at the train head
            "base": pr.get("baseRefName"), "risk": (RISK_LINE.findall(pr.get("body") or "") or [""])[0].lower(),
            "train_members": sorted({int(m) for m in TRAIN_MEMBER.findall(pr.get("body") or "")}),
            "review_requests": sorted({((n or {}).get("requestedReviewer") or {}).get("login", "").lower()
                                       for n in ((pr.get("reviewRequests") or {}).get("nodes") or [])} - {""}),
            "events": sorted(events, key=lambda e: e["at"] or "")}


TRAIN_MEMBER = re.compile(r"^- #(\d+) \S+ [0-9a-f]{7,40}\s*$", re.M)


def collect_github(repos, run=gh_runner, page_size=25, retries=3, sleep=time.sleep, extra=None):
    """(rows, sources). Repos are `owner/name`. Every repo is probed first: a search silently leaves out a
    repo the token cannot read, so an unreadable repo would otherwise look like 'no open PRs' (W5).
    `extra` (a dict) receives the raw PR nodes with their whole threads and the viewer login: the reader
    replay (C6) and the OS-review read (C5) work on them."""
    extra = {} if extra is None else extra
    sources, rows = [], []
    owners = []
    for i, r in enumerate(repos):
        o, n = r.split("/", 1)
        owners.append(f'r{i}: repository(owner: "{o}", name: "{n}") {{ nameWithOwner isArchived }}')
    data, err = gql("query { " + " ".join(owners) + " }", run, retries, sleep)
    live, unreadable = [], []
    got = ((data or {}).get("data") or {}) if data else {}
    for i, r in enumerate(repos):
        node = got.get(f"r{i}")
        if not node:
            unreadable.append(r)
        elif not node.get("isArchived"):
            live.append(r)
    sources.append({"name": "github:repos", "ok": not unreadable and data is not None, "read": len(repos) - len(unreadable),
                    "expected": len(repos), "error": (f"unreadable: {', '.join(unreadable)}" if unreadable else None) or
                    (err if data is None else None)})
    if not live:
        sources.append({"name": "github:search", "ok": data is not None, "read": 0, "expected": 0,
                        "error": None if data is not None else "no readable repo"})
        return rows, sources
    q = "is:pr is:open archived:false " + " ".join(f"repo:{r}" for r in live)
    nodes, after, expected, problems, search_err = [], None, None, [], None
    while True:
        data, err = gql(SEARCH, run, retries, sleep, q=q, first=page_size, after=after)
        search = (((data or {}).get("data") or {}).get("search")) if data else None
        if err or search is None:
            search_err = f"page after {len(nodes)}: {err or 'no search in answer'}"
            break
        expected = search.get("issueCount") if expected is None else expected
        extra.setdefault("viewer", ((data.get("data") or {}).get("viewer") or {}).get("login"))
        page = search.get("nodes") or []
        info = search.get("pageInfo") or {}
        if not page and info.get("hasNextPage"):
            search_err = f"page after {len(nodes)}: empty page with more announced"
            break
        nodes += page
        if not info.get("hasNextPage"):
            break
        after = info.get("endCursor")
    for pr in nodes:
        if pr and pr.get("number") is not None:
            rows.append(pr_row(pr, run, retries, sleep, problems))
            extra.setdefault("nodes", []).append(pr)
    extra["issue_count"] = expected
    read = len(rows)
    ok = search_err is None and expected is not None and read == expected and not problems
    error = "; ".join(x for x in [search_err] + problems if x) or (None if ok else f"read {read} of {expected}")
    sources.append({"name": "github:search", "ok": ok, "read": read, "expected": expected, "error": error})
    return rows, sources


def collect_named_prs(refs, run=gh_runner, retries=3, sleep=time.sleep):
    """Rows for PRs that open requests name but the open search did not return (merged or closed ones):
    C2 needs their comments. A ref that does not exist is counted, not a failure."""
    rows, problems, missing = [], [], []
    refs = sorted(refs)
    for start in range(0, len(refs), 10):
        chunk = refs[start:start + 10]
        parts = []
        for i, ref in enumerate(chunk):
            repo, num = ref.rsplit("#", 1)
            o, n = repo.split("/", 1)
            parts.append(f'p{i}: repository(owner: "{o}", name: "{n}") {{ pullRequest(number: {int(num)}) {{ {PR_FIELDS} state }} }}')
        data, err = gql("query { " + " ".join(parts) + " }", run, retries, sleep)
        if data is None:
            problems.append(f"{', '.join(chunk)}: {err}")
            continue
        got = data.get("data") or {}
        for i, ref in enumerate(chunk):
            pr = (got.get(f"p{i}") or {}).get("pullRequest")
            if not pr:
                missing.append(ref)
                continue
            row = pr_row(pr, run, retries, sleep, problems)
            row["open"] = pr.get("state") == "OPEN"
            rows.append(row)
    src = {"name": "github:named-prs", "ok": not problems, "read": len(rows) + len(missing), "expected": len(refs),
           "error": "; ".join(problems) or None, "missing": missing}
    return rows, src


# ---------------------------------------------------------------------------------------------------------
# collect — OS hand reviews (C5), read by THE one reader helpers/os-review.cjs (merge gate, release
# preflight, merge_ready.py use it): a second Python reader would let two readers disagree on one thread,
# the defect os-review.cjs was written for (2026-11-06). One node process for the whole run.
# ---------------------------------------------------------------------------------------------------------
OS_REVIEW = HERE.parent / "helpers" / "os-review.cjs"
OS_REVIEW_JS = (
    "const r = require(process.argv[1]); const oses = JSON.parse(process.argv[2]); let d = '';"
    "process.stdin.setEncoding('utf8'); process.stdin.on('data', (c) => { d += c; });"
    "process.stdin.on('end', () => { const out = {};"
    " for (const p of JSON.parse(d)) { const o = {};"
    "  for (const os of oses) { const head = [], any = [];"
    "   for (const t of p.texts) { const k = r.handReview(t, os); if (!k) continue; any.push(k);"
    "    if (p.head && r.handReview(t, os, { head: p.head.slice(0, 7) })) head.push(k); }"
    "   o[os] = { head: [...new Set(head)], any: [...new Set(any)] }; }"
    "  out[p.ref] = o; }"
    " process.stdout.write(JSON.stringify(out)); });")


def collect_os_reviews(pr_nodes, oses, reader=OS_REVIEW):
    """({ref: {os: {head: [keys], any: [keys]}}}, source). `head` = instance keys whose hand review says
    OK at the PR's current head, `any` = at any head. A reader that cannot run is a failed source (C5
    then says INCOMPLETE), never 'no OK anywhere'."""
    items = []
    for pr in pr_nodes:
        repo = (pr.get("repository") or {}).get("nameWithOwner", "?")
        commit = (((pr.get("commits") or {}).get("nodes") or [{}])[-1] or {}).get("commit") or {}
        texts = [pr.get("body") or ""] + [(n or {}).get("body") or "" for c in ("comments", "reviews")
                                          for n in ((pr.get(c) or {}).get("nodes") or [])]
        items.append({"ref": f"{repo}#{pr.get('number')}", "head": commit.get("oid") or "",
                      "texts": [t for t in texts if t]})
    src = {"name": "os-review", "ok": False, "read": 0, "expected": len(items), "error": None}
    if not items:
        src.update(ok=True)
        return {}, src
    try:
        p = subprocess.run(["node", "-e", OS_REVIEW_JS, str(reader), json.dumps(list(oses))],
                           input=json.dumps(items), capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=120)
        out = json.loads(p.stdout) if p.returncode == 0 else None
    except (OSError, subprocess.SubprocessError, ValueError) as e:
        p, out = None, None
        src["error"] = f"os-review reader did not run: {type(e).__name__}"
    if not isinstance(out, dict):
        src["error"] = src["error"] or f"os-review reader failed: {((p.stderr if p else '') or '').strip()[-160:]}"
        return {}, src
    src.update(ok=len(out) == len(items), read=len(out))
    if not src["ok"]:
        src["error"] = f"read {len(out)} of {len(items)}"
    return out, src


# ---------------------------------------------------------------------------------------------------------
# collect — shared memory (read at origin/main after a fetch: never a cache older than the run, W7)
# ---------------------------------------------------------------------------------------------------------
LOG_SECTION = re.compile(r"^## (\d{4}-\d{2}-\d{2}) · (\S+)", re.M)
# `<repo>#N`, `<owner>/<repo>#N` or the PR's URL (first real run, 2026-12-23: the two full forms were not read, so a
# request that named five PRs in full counted as naming none)
REPO_REF = re.compile(r"(?<![\w/.-])(?:[\w-]+/)?([A-Za-z][\w.-]*)\s?#(\d+)((?:\s*,?\s*#\d+)*)")
URL_REF = re.compile(r"github\.com/[\w-]+/([\w.-]+)/pull/(\d+)")
BARE_REF = re.compile(r"(?<![\w/&])#(\d{1,6})\b")


def git(repo, *args, data=None):
    p = subprocess.run(["git", "-C", str(repo), "-c", "core.quotepath=off", *args], capture_output=True,
                       input=data, timeout=120)
    return p.returncode, p.stdout, p.stderr.decode("utf-8", "replace")


def blobs(repo, ref, want):
    """(texts by path, names listed). One ls-tree, one cat-file --batch."""
    rc, out, err = git(repo, "ls-tree", "-r", "--name-only", ref)
    if rc != 0:
        return None, err.strip()[:200]
    names = [n for n in out.decode("utf-8", "replace").splitlines() if want(n)]
    rc, raw, err = git(repo, "cat-file", "--batch", data="".join(f"{ref}:{n}\n" for n in names).encode("utf-8"))
    if rc != 0:
        return None, err.strip()[:200]
    texts, pos = {}, 0
    for n in names:
        nl = raw.index(b"\n", pos)
        head = raw[pos:nl].split()
        pos = nl + 1
        if len(head) < 3 or head[1] != b"blob":
            continue
        size = int(head[2])
        texts[n] = raw[pos:pos + size].decode("utf-8", "replace")
        pos += size + 1
    return texts, len(names)


def pr_refs(text, topic, repos_by_name, topic_repos):
    """`<owner/repo>#N` the text names: `<repo>#N` (more `#M` may follow) for a watched repo name, and in a
    topic with a default repo (`core` -> the core) the bare `#N` of the description and of table rows only —
    prose mentions are no request (the masking of 2026-12-02: own notes counted as asks, W8)."""
    out = set()
    for name, first, more in REPO_REF.findall(text):
        full = repos_by_name.get(name.lower())
        if full:
            for n in [first] + re.findall(r"\d+", more):
                out.add(f"{full}#{n}")
    for name, n in URL_REF.findall(text):
        if repos_by_name.get(name.lower()):
            out.add(f"{repos_by_name[name.lower()]}#{n}")
    default = repos_by_name.get((topic_repos.get(topic) or "").lower())
    if default:
        head, _, body = text.partition("\n---")
        desc = " ".join(re.findall(r"^description:\s*(.*)$", head, re.M))
        table = "\n".join(l for l in body.splitlines() if l.lstrip().startswith("|"))
        for n in BARE_REF.findall(desc + "\n" + table):
            out.add(f"{default}#{n}")
    return sorted(out)


def contributors(parties_json):
    """The parties that run the core check: the `person:` members of the group `core-contributors` in parties.json
    (operator 2026-12-03: "at the core contributors"). No such group = [] = every party, as before the group existed."""
    group = ((parties_json or {}).get("groups") or {}).get("core-contributors") or []
    return sorted(m.split(":", 1)[1] for m in group if isinstance(m, str) and m.startswith("person:"))


def collect_shared(repo, fetch, repos_by_name, topic_repos, run_git=git, extra=None, result_folder="core/core-check"):
    """(request rows, parties, devices, source). Requests = status open, not settled by an
    `answers:`/`closes:` (file or LOG), and either a `next:` or a request- name (the OPEN.md population).
    `extra` (a dict) receives `results`: every core-check result file under `result_folder` (C8)."""
    extra = {} if extra is None else extra
    smi = import_module("shared-memory-index")
    src = {"name": "shared-memory", "ok": False, "read": 0, "expected": None, "error": None, "fresh": False}
    if not (Path(repo) / ".git").exists():
        src["error"] = f"no clone at {repo}"
        return [], {}, {}, src
    if fetch:
        for attempt in range(3):
            rc, _, err = run_git(repo, "fetch", "-q", "origin")
            if rc == 0:
                src["fresh"] = True
                break
            src["error"] = f"fetch failed: {err.strip()[:160]}"
    else:
        src["error"] = "not fetched in this run (--no-fetch): origin/main may be older than the run"
    texts, listed = blobs(repo, "origin/main", lambda n: n.endswith(".md") or n.endswith(".json"))
    if texts is None:
        src["error"] = f"read at origin/main failed: {listed}"
        return [], {}, {}, src
    src["read"], src["expected"] = len(texts), listed

    def parsed(name):
        try:
            return json.loads(texts.get(name) or "{}")
        except ValueError:
            src["read"] -= 1   # a file that does not parse was not read (counted, so C0 says it)
            return {}
    parties = parsed("parties.json").get("people") or {}
    extra["contributors"] = contributors(parsed("parties.json"))
    added = {}
    rc, out, _ = run_git(repo, "log", "--format=@%cI", "--name-only", "--diff-filter=A", "origin/main", "--", "*.md")
    stamp = None
    for line in out.decode("utf-8", "replace").splitlines():
        if line.startswith("@"):
            stamp = line[1:]
        elif line and stamp:
            added[line] = stamp   # oldest last: the first add wins below by overwrite order
    root = Path(repo)
    entries, logs = [], []
    extra["results"] = [dict(parse_result(t), path=rel) for rel, t in sorted(texts.items())
                        if rel.startswith(result_folder.rstrip("/") + "/") and rel.endswith(".md")]
    for rel, text in texts.items():
        p = Path(rel)
        if p.name == smi.LOG_NAME:
            logs.append((rel, text))
            continue
        if not rel.endswith(".md") or p.name in (smi.INDEX_NAME, smi.OPEN_NAME) or \
                (len(p.parts) != 2 and not smi.archived_month(p)):
            continue
        e = smi.read_entry(root / rel, root, text=text)
        e["text"] = text
        entries.append(e)
    settled = smi.settled_stems(entries, [t for _, t in logs])
    last_post = {}
    for e in entries:
        if e["von"] and e["date"]:
            last_post[e["von"]] = max(last_post.get(e["von"], ""), e["date"])
    devices = {}
    for person, info in parties.items():
        for dev in (info.get("devices") or {}):
            rep = parsed(f"devices/{dev}.json")
            seen = [d for d in (rep.get("reported"), (rep.get("activity") or {}).get("last_post"), last_post.get(dev)) if d]
            devices[dev] = {"person": person, "os": ((info.get("devices") or {}).get(dev) or {}).get("os"),
                            "last_seen": max(seen) if seen else None}
    rows = []
    for e in entries:
        stem = Path(e["path"]).stem
        if e["status"] != "open" or stem in settled or e["archived"]:
            continue
        if not e["next"] and not stem.startswith("request-"):
            continue
        answers = []
        for rel, text in logs:
            for sec in re.split(r"(?m)^(?=## )", text):
                m = LOG_SECTION.match(sec)
                if m and m.group(2) != e["von"] and stem in sec:
                    answers.append({"device": m.group(2), "date": m.group(1), "path": rel})
        rows.append({"kind": "request", "id": f"request:{e['path']}", "path": e["path"], "topic": e["topic"],
                     "title": (e["desc"] or e["name"])[:120], "von": e["von"], "next": e["next"],
                     "audience": e.get("audience") or "",
                     "date": e["date"], "created": added.get(e["path"]) or e["date"],
                     "prs": pr_refs(e["text"], e["topic"], repos_by_name, topic_repos), "log_answers": answers})
    src["ok"] = src["fresh"] and src["read"] == src["expected"]
    if src["ok"]:
        src["error"] = None
    elif src["read"] != src["expected"] and not src["error"]:
        src["error"] = f"read {src['read']} of {src['expected']} files"
    return rows, parties, devices, src


# ---------------------------------------------------------------------------------------------------------
# collect — the instance's registered ledgers (the reader open-items.py uses, one parser for both)
# ---------------------------------------------------------------------------------------------------------
def collect_ledgers(root, repos_by_name, topic_repos):
    cfg = load_json(Path(root) / ".claude" / "rules" / "ledgers.json")
    if not isinstance(cfg, dict):
        return [], {"name": "ledgers", "ok": False, "read": 0, "expected": None,
                    "error": "no readable .claude/rules/ledgers.json"}
    expected = len(cfg.get("ledgers") or [])
    oi = import_module("open-items")
    items, unread = oi.ledgers(Path(root))
    if items is None:
        return [], {"name": "ledgers", "ok": False, "read": 0, "expected": expected, "error": "ledger reader failed"}
    rows = []
    for it in items:
        if it.get("exit") in ("drop", "done-already") or it.get("tick"):
            continue
        body = it.get("body") or ""
        # (kind, date, the rest of the exit line): the rest names who carries it (C3)
        exits = [(m.group(1), m.group(2), body[m.end():].split("\n", 1)[0].strip())
                 for m in oi.ANY_EXIT.finditer(body)]
        last = oi.newest_exit(exits)
        rows.append({"kind": "ledger", "id": it["id"], "path": it.get("scope"), "title": it.get("text"),
                     "created": it.get("date"), "origin": it.get("who"), "class": it.get("lclass"),
                     "exit": last[0] if last else "", "exit_date": last[1] if last else None,
                     "exit_text": last[2][:300] if last else "",
                     "prs": pr_refs(body, "", repos_by_name, topic_repos),
                     "requests": sorted(set(re.findall(r"\b(request-[\w.-]+?)(?:\.md)?\b", body)))})
    read = expected - len(unread)
    return rows, {"name": "ledgers", "ok": not unread, "read": read, "expected": expected,
                  "error": "; ".join(unread) or None}


def collect_reconcile(root):
    """The checkbox re-measured: ledger-reconcile's last machine result (`.claude-state/ledger-reconcile.json`,
    written by the run the session start starts). Its age travels with it; the judge decides freshness."""
    data = load_json(Path(root) / ".claude-state" / "ledger-reconcile.json")
    if not isinstance(data, dict) or not isinstance(data.get("at"), (int, float)):
        return None
    return {"at": iso(datetime.fromtimestamp(data["at"], timezone.utc)),
            "done_open": [d.get("id") if isinstance(d, dict) else d for d in data.get("done_open") or []],
            "regressed": list(data["regressed"]) if isinstance(data.get("regressed"), list) else None}


# ---------------------------------------------------------------------------------------------------------
# collect — duty carriers (C7): the stop checks this brain runs, the mode the core ships for each, and how
# many records a record-mode check wrote in the window. The list is asked of the dispatcher (--list), the
# one place that merges the instance file with the template's required checks (recorder-report.py does
# the same).
# ---------------------------------------------------------------------------------------------------------
def record_counts(path, since):
    """(records in the window, sessions). A missing log is 0 records; a log that exists and cannot be read
    is (None, 0) - unknown, which the judge reports, never 0 (W5). A line that does not parse still is a
    record (counted, no session): dropping it could turn a written duty into 'no records'."""
    n, sessions = 0, set()
    for f in (path, path.with_name(path.name.replace(".jsonl", ".1.jsonl"))):
        try:
            with open(f, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if not line.strip():
                        continue
                    try:
                        e = json.loads(line)
                    except ValueError:
                        n += 1
                        continue
                    at = ts(e.get("at")) if isinstance(e, dict) else None
                    if at is None or at >= since:
                        n += 1
                        sessions.add(e.get("session") if isinstance(e, dict) else None)
        except FileNotFoundError:  # CHECK-OK: the rotated .1.jsonl is often absent; other OSErrors are handled below
            continue
        except OSError:
            return None, 0
    return n, len(sessions - {None})


def collect_carriers(root, now, window_days=7):
    root = Path(root)
    src = {"name": "stop-checks", "ok": False, "read": 0, "expected": None, "error": None}
    disp = next((p for p in (root / "core" / "helpers" / "stop-dispatcher.cjs",
                             HERE.parent / "helpers" / "stop-dispatcher.cjs") if p.is_file()), None)
    if disp is None:
        src["error"] = "stop-dispatcher.cjs not found"
        return None, src
    template = load_json(disp.parent.parent / "templates" / "rules-instance" / "stop-checks.json")
    try:
        p = subprocess.run(["node", str(disp), "--list"], capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=30, stdin=subprocess.DEVNULL,
                           env=dict(os.environ, CLAUDE_PROJECT_DIR=str(root)))
        listed = json.loads(p.stdout).get("checks") if p.returncode == 0 else None
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError) as e:
        listed = None
        src["error"] = f"dispatcher --list did not run: {type(e).__name__}"
    if not isinstance(listed, list) or not isinstance(template, dict):
        src["error"] = src["error"] or ("dispatcher --list gave no check list" if not isinstance(listed, list)
                                        else "core template stop-checks.json not readable")
        return None, src
    tmodes = {c.get("marker"): c.get("mode", "block") for c in template.get("checks") or [] if isinstance(c, dict)}
    since = now - timedelta(days=window_days)
    checks = []
    for c in listed:
        if not isinstance(c, dict) or not c.get("marker"):
            continue
        n, s = record_counts(root / ".claude-state" / f"{c['marker'].lower()}.jsonl", since)
        reader = c.get("reader")
        checks.append({"marker": c["marker"], "label": c.get("label") or c["marker"], "mode": c.get("mode", "block"),
                       "template_mode": tmodes.get(c["marker"]), "reader": reader,
                       "reader_exists": bool(reader) and (root / reader).is_file(),
                       "records": n, "sessions": s})
    watch = load_json(root / ".claude" / "rules" / "collab-watch.json", {}) or {}
    src.update(ok=True, read=len(checks), expected=len(listed))
    return {"window_days": window_days, "checks": checks,
            "standing_watch": watch.get("standing_watch") if isinstance(watch, dict) else None}, src


# ---------------------------------------------------------------------------------------------------------
# collect — reader replay (C6): the session-start PR line (scripts/pr-ball.py) run on THIS run's PR nodes,
# plus its full move list (its own moves()), plus injected errors. What a session was shown is compared
# with what was there.
# ---------------------------------------------------------------------------------------------------------
READER_PROBES = (("empty input", ""), ("not JSON", "{not json"),
                 ("GraphQL error answer", json.dumps({"data": None, "errors": [{"message": "HTTP 502"}]})))


def collect_readers(nodes, viewer, issue_count, now, script=HERE / "pr-ball.py"):
    src = {"name": "readers", "ok": False, "read": 0, "expected": 1, "error": None}
    if not script.is_file():
        src["error"] = f"{script.name} not found"
        return None, src
    data = {"data": {"viewer": {"login": viewer}, "search": {"issueCount": issue_count, "nodes": nodes}}}

    def run_reader(stdin):
        p = subprocess.run([sys.executable, str(script), "--now", iso(now)], input=stdin, capture_output=True,
                           text=True, encoding="utf-8", errors="replace", timeout=300)
        return {"rc": p.returncode, "stdout": p.stdout.strip()[-2000:]}
    try:
        line = run_reader(json.dumps(data))
        probes = [{"probe": name, **run_reader(text)} for name, text in READER_PROBES]
        pb = import_module("pr-ball")
        sa = import_module("shared_answers")
        found = pb.moves(data, now, import_module("instance_key").self_key(), sa.own_shared_shas(),
                         sa.own_named_numbers())
    except (OSError, subprocess.SubprocessError, ImportError) as e:
        src["error"] = f"pr-ball replay failed: {type(e).__name__}: {e}"[:200]
        return None, src
    all_named = [t.split(" ", 1)[0] for _, t in found]
    src.update(ok=bool(viewer), read=1, error=None if viewer else "no viewer login in the search answer")
    return [{"name": "pr-ball", "output": line["stdout"], "rc": line["rc"], "probes": probes,
             "found": len(found), "all_named": all_named}], src


def instance_config(root, cfg):
    """The instance's own words: .claude/rules/core-check.json, its lists added to the core's, other keys replacing them.
    core-check.json promised that place from the start; until 2026-12-23 nothing read it."""
    own = load_json(Path(root) / ".claude" / "rules" / "core-check.json", {})
    own = own if isinstance(own, dict) else {}
    return {k: (cfg.get(k) or []) + v if isinstance(v, list) and isinstance(cfg.get(k) or [], list) else v
            for k, v in own.items() if not k.startswith("_")}


def collect(args):
    root = Path(args.root)
    cfg = load_json(DATA, {})
    watch = load_json(root / ".claude" / "rules" / "collab-watch.json", {}) or {}
    core = args.core_repo
    if not core:
        owner, _ = import_module("eco_owner").resolve(root)
        core = f"{owner}/{cfg.get('core_repo_name', 'agent-brain')}" if owner else None
    repos = ([core] if core else []) + [r for w in (watch.get("repo_watches") or []) for r in (w.get("repos") or [])]
    repos = list(dict.fromkeys(r for r in repos if r and "/" in r))
    repos_by_name = {r.split("/", 1)[1].lower(): r for r in repos}
    topic_repos = cfg.get("topic_repos") or {}
    retries = int(cfg.get("retries") or 3)
    now = datetime.now(timezone.utc)
    me = self_id()
    sources = []
    if not core:
        sources.append({"name": "core-repo", "ok": False, "read": 0, "expected": 1,
                        "error": "no owner for the core repo (config/ecosystem.json or --core-repo)"})
    gh_extra = {}
    pr_rows, gh_sources = collect_github(repos, page_size=int(cfg.get("page_size") or 25), retries=retries,
                                         extra=gh_extra)
    sources += gh_sources
    os_ok, os_src = collect_os_reviews(gh_extra.get("nodes") or [], cfg.get("required_os") or ["macOS", "Windows"])
    sources.append(os_src)
    if os_src["ok"]:
        for r in pr_rows:
            r["os_ok"] = os_ok.get(r["id"][3:], {})
    readers, rd_src = collect_readers(gh_extra.get("nodes") or [], gh_extra.get("viewer"),
                                      gh_extra.get("issue_count"), now)
    sources.append(rd_src)
    carriers, cr_src = collect_carriers(root, now)
    sources.append(cr_src)
    sm_repo = os.path.expanduser((watch.get("shared_memory") or {}).get("repo") or "")
    sm_extra = {}
    if sm_repo:
        req_rows, parties, devices, sm_src = collect_shared(sm_repo, not args.no_fetch, repos_by_name, topic_repos,
                                                            extra=sm_extra,
                                                            result_folder=cfg.get("result_folder") or "core/core-check")
    else:
        req_rows, parties, devices = [], {}, {}
        sm_src = {"name": "shared-memory", "ok": False, "read": 0, "expected": None,
                  "error": "collab-watch.json names no shared_memory.repo"}
    sources.append(sm_src)
    led_rows, led_src = collect_ledgers(root, repos_by_name, topic_repos)
    sources.append(led_src)
    have = {r["id"][3:] for r in pr_rows}
    named = {p for r in req_rows for p in r["prs"]} - have
    if named:
        more, src = collect_named_prs(named, retries=retries)
        pr_rows += more
        sources.append(src)
    table = {"schema": 1, "config": instance_config(root, cfg), "run": {"collected_at": iso(now), "self": me, "repos": repos, "sources": sources},
             "parties": parties, "devices": devices, "rows": pr_rows + req_rows + led_rows,
             "contributors": sm_extra.get("contributors") or [], "results": sm_extra.get("results"), "readers": readers, "carriers": carriers,
             "reconcile": collect_reconcile(root)}
    out = Path(args.out or root / ".claude-state" / "core-check" / "obligations.json")
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(table, f, indent=1)
    print(f"core-check collect: {len(table['rows'])} rows -> {out}")
    for s in sources:
        print(f"  {s['name']}: read {s.get('read')} of {s.get('expected')}" + (f" - {s['error']}" if s.get("error") else ""))
    return 0


# ---------------------------------------------------------------------------------------------------------
# judge — derivation (who moves next, through which carrier, since when) and the checks
# ---------------------------------------------------------------------------------------------------------
class World:
    """Party resolution over the table: login -> person, device -> person, key -> device, liveness."""

    def __init__(self, table, cfg, now):
        self.now, self.cfg = now, cfg
        self.devices = table.get("devices") or {}
        self.login_party = {(v.get("github") or "").lower(): p for p, v in (table.get("parties") or {}).items()}
        self.key_device = {key_for(d): d for d in self.devices}
        me = (table.get("run") or {}).get("self") or ""
        self.self_device = me
        self.self_party = (self.devices.get(me) or {}).get("person")
        self.idle = timedelta(days=int(cfg.get("device_idle_days") or 7))
        self.review_repos = {r.lower() for r in cfg.get("review_required_repos") or []}

    def party_of_login(self, login):
        return self.login_party.get((login or "").lower()) or (f"login:{login}" if login else None)

    def inst(self, login, key):
        return (self.party_of_login(login), self.key_device.get(key) if key else None)

    def live(self, dev):
        seen = ts((self.devices.get(dev) or {}).get("last_seen"))
        return bool(seen) and self.now - seen <= self.idle

    def resolve(self, tokens):
        """Device ids an addressee list names: a device id, person:<p>, os:<os>. Unknown words resolve to nothing."""
        out = []
        for t in tokens or []:
            t = t.strip().lower()
            if t in self.devices:
                out.append(t)
            elif t.startswith("person:"):
                out += [d for d, v in self.devices.items() if v.get("person") == t[7:]]
            elif t.startswith("os:"):
                out += [d for d, v in self.devices.items() if (v.get("os") or "") == t[3:]]
        return list(dict.fromkeys(out))

    def person(self, dev):
        return (self.devices.get(dev) or {}).get("person")


def other_instance(world, ev, author):
    """Another instance than the PR's author: another party, or the same login under another key."""
    ep, ap = world.party_of_login(ev["login"]), world.party_of_login(author["login"])
    if ep != ap:
        return True
    return bool(ev.get("key") and author.get("key") and ev["key"] != author["key"])


def derive(table, cfg, now):
    """The derived rows: each with actor, carrier, state, due class and since."""
    w = World(table, cfg, now)
    rows = table.get("rows") or []
    requests = [r for r in rows if r.get("kind") == "request"]
    ledgers = [r for r in rows if r.get("kind") == "ledger"]
    out = []

    def request_carriers(ref):
        found = []
        for q in requests:
            if ref in (q.get("prs") or []):
                devs = w.resolve(q.get("next"))
                found.append({"type": "request", "ref": q["path"], "devices": devs,
                              "live": [d for d in devs if w.live(d)]})
        return found

    def ledger_carrier(ref):
        for l in ledgers:
            if ref in (l.get("prs") or []):
                return {"type": "ledger", "ref": l["id"]}
        return None

    def carrier_for(party, ref):
        """A carrier the given party's next session reads, for this PR."""
        if party and party == w.self_party:
            c = ledger_carrier(ref)
            if c:
                return c, None
        reqs = [c for c in request_carriers(ref) if any(w.person(d) == party for d in c["devices"])]
        live = [c for c in reqs if c["live"]]
        if live:
            return live[0], None
        if reqs:
            return None, f"request {reqs[0]['ref']} names only idle devices of that party"
        return None, "no ledger entry or open request names it"

    for r in rows:
        if r.get("kind") != "pr" or not r.get("open", True):
            continue
        ref = r["id"][3:]
        base = {"id": r["id"], "kind": "pr", "ref": ref, "url": r.get("url"), "title": r.get("title")}
        author = r.get("author") or {}
        ap = w.party_of_login(author.get("login"))
        head = r.get("head") or {}
        head_at = ts(head.get("at")) or ts(r.get("created"))
        events = [e for e in r.get("events") or [] if ts(e.get("at"))]
        last = max(events, key=lambda e: e["at"]) if events else None
        last_by = (w.inst(last["login"], last.get("key")) if last and (not head_at or ts(last["at"]) > head_at)
                   else (ap, w.key_device.get(author.get("key"))))
        common = {**base, "last_event": iso(max([head_at] + [ts(e["at"]) for e in events if e]) if head_at else None),
                  "last_event_by": {"party": last_by[0], "device": last_by[1]}, "author_party": ap}
        if r.get("draft"):
            out.append({**common, "state": "draft", "judged": False})
            continue
        if r.get("waiting_until") and r["waiting_until"] > now.strftime("%Y-%m-%d"):
            out.append({**common, "state": "waiting-until", "judged": False, "until": r["waiting_until"]})
            continue
        # open blocking findings by another instance: answered by an author comment or a new commit after them
        open_findings = []
        for e in events:
            if e.get("verdict") != "finding" or not other_instance(w, e, author):
                continue
            at = ts(e["at"])
            answered = (head_at and head_at > at) or any(
                ts(x["at"]) > at and not other_instance(w, x, author) for x in events)
            if not answered:
                open_findings.append(e)
        for e in open_findings:
            c, why = carrier_for(ap, ref)
            out.append({"id": f"finding:{ref}:{e.get('url') or e['at']}", "kind": "finding", "ref": ref,
                        "url": e.get("url"), "title": f"blocking finding on {ref}", "state": "finding-open",
                        "author_party": ap,
                        "judged": True, "actor": ap, "carrier": c, "carrier_missing": why,
                        "last_event": e["at"], "last_event_by": {"party": w.party_of_login(e["login"]),
                                                                  "device": w.key_device.get(e.get("key"))},
                        "due_class": "blocking_finding", "since": e["at"]})
        if open_findings:
            out.append({**common, "state": "finding-open", "judged": False, "covered_by": "finding rows"})
            continue
        if (head.get("checks") or "").upper() in ("FAILURE", "ERROR"):
            c, why = carrier_for(ap, ref)
            out.append({**common, "state": "red-check", "judged": True, "actor": ap, "carrier": c,
                        "carrier_missing": why, "due_class": "red_check", "since": iso(head_at)})
            continue
        repo_name = (r.get("repo") or "").split("/")[-1].lower()
        ok_at_head = any(e.get("verdict") == "ok" and other_instance(w, e, author)
                         and head_at and ts(e["at"]) >= head_at for e in events)
        # low and medium go into the rolling branch on green CI, without a review before (docs/content-review.md)
        on_green = r.get("base") == w.cfg.get("rolling_branch") and r.get("risk") in ("low", "medium")
        if repo_name in w.review_repos and not ok_at_head and not on_green:
            reqs = request_carriers(ref)
            live = [c for c in reqs if c["live"]]
            asked = [w.party_of_login(x) for x in r.get("review_requests") or []]
            if live:
                c = live[0]
                actor, why = w.person(c["live"][0]), None
                asked_at = ts(next(q.get("created") for q in requests if q["path"] == c["ref"]))
                since = max(d for d in (head_at, asked_at) if d) if (head_at or asked_at) else None
            elif asked:
                c, actor, why, since = {"type": "review-request", "ref": r.get("review_requests")[0]}, asked[0], None, head_at
            else:
                c, actor, since = None, None, head_at
                why = (f"request {reqs[0]['ref']} names only idle devices" if reqs
                       else "no open request names it and no review is requested on GitHub")
            out.append({**common, "state": "review-missing", "judged": True, "actor": actor, "carrier": c,
                        "carrier_missing": why, "due_class": "review_request", "since": iso(since)})
            continue
        out.append({**common, "state": "merge-pending" if ok_at_head else "author-merge", "judged": False,
                    "judged_by": "C5", "actor": ap})

    for q in requests:
        devs = w.resolve(q.get("next"))
        live = [d for d in devs if w.live(d)]
        parties = sorted({w.person(d) for d in devs if w.person(d)})
        if not q.get("next"):
            why = "no next: - nobody is named to move"
        elif not devs:
            why = f"next: {', '.join(q['next'])} resolves to no known device"
        elif not live:
            why = f"every addressee idle > {w.idle.days} d: {', '.join(devs)}"
        else:
            why = None
        replied = any(a["device"] in devs for a in q.get("log_answers") or [])
        out.append({"id": q["id"], "kind": "request", "ref": q["path"], "title": q.get("title"), "judged": True,
                    "state": "replied" if replied else "open", "actor": parties[0] if len(parties) == 1 else
                    (" / ".join(parties) or None), "carrier": None if why else {"type": "request", "ref": q["path"]},
                    "carrier_missing": why, "last_event": q.get("created"),
                    "last_event_by": {"party": w.person(q.get("von")), "device": q.get("von")},
                    "due_class": None if replied else "incoming_request", "since": q.get("created") or q.get("date")})

    open_requests = {Path(q["path"]).stem for q in requests}
    for l in ledgers:
        ex = l.get("exit") or ""
        c, why, actor = {"type": "ledger", "ref": l["id"]}, None, w.self_party
        if ex == "other-side":
            named = [s for s in l.get("requests") or [] if s in open_requests]
            actor = "the other side"
            if named:
                c = {"type": "request", "ref": named[0]}
            else:
                c, why = None, "exit other-side, but no open request to the other side names this entry"
        timed = ((l.get("class") or "todo") == "todo" and ex not in ("parked", "operator-decision", "other-side")
                 # an exit that waits for an event, not a time (`later-at-system`, `later`): its due
                 # is that event, which C5 re-measures (first real run: 75 false past-due rows)
                 and not ex.startswith("later"))
        # own_ledger_row: a PROPOSED class (core-check.json due_hours_proposed) - measured, never red until decided
        due = ("derived_ledger_todo" if l.get("origin") == "derived" else "own_ledger_row") if timed else None
        out.append({"id": l["id"], "kind": "ledger", "ref": l.get("path"), "title": l.get("title"), "judged": True,
                    "state": ex or "open", "actor": actor, "carrier": c, "carrier_missing": why,
                    "last_event": l.get("exit_date") or l.get("created"),
                    "last_event_by": {"party": w.self_party, "device": w.self_device},
                    "due_class": due, "since": l.get("created")})
    return out, w


def check_c0(table):
    sources = {s.get("name"): s for s in (table.get("run") or {}).get("sources") or []}
    bad = []
    for name in REQUIRED_SOURCES:
        if name not in sources:
            bad.append(f"{name}: not read in this run")
    for name, s in sources.items():
        if not s.get("ok"):
            bad.append(f"{name}: {s.get('error') or 'failed'}")
        elif s.get("expected") is None or s.get("read") != s.get("expected"):
            bad.append(f"{name}: read {s.get('read')} of {s.get('expected')}")
    if not (table.get("run") or {}).get("self"):
        bad.append("self: no instance id (SHARED_MEMORY_SELF unset) - own rows cannot be told apart")
    return ("INCOMPLETE" if bad else "GREEN"), bad


def age_h(since, now):
    d = ts(since)
    return None if d is None else (now - d).total_seconds() / 3600


def check_c1(derived, now):
    red = []
    for r in derived:
        if r.get("judged") and not r.get("carrier"):
            h = age_h(r.get("since") or r.get("last_event"), now)
            red.append({**r, "reason": r.get("carrier_missing") or "no carrier", "age_h": h})
    return red


def check_c2(table, world, now):
    """Requests whose addressee already answered (LOG section, or a verdict on GitHub by the addressee's
    login AND key, at or after the request) and that still stand open."""
    prs = {r["id"][3:]: r for r in table.get("rows") or [] if r.get("kind") == "pr"}
    red, amber, unjudged = [], [], []
    for q in (r for r in table.get("rows") or [] if r.get("kind") == "request"):
        devs = world.resolve(q.get("next"))
        keys = {key_for(d): d for d in devs}
        asked_at = ts(q.get("created")) or ts(q.get("date"))
        log = [a for a in q.get("log_answers") or [] if a["device"] in devs]
        if log:
            red.append({"id": q["id"], "kind": "request", "reason": "answered in the LOG by "
                        + ", ".join(sorted({a['device'] for a in log})) + ", still open", "answers": log})
            continue
        if not q.get("prs"):
            continue
        answered, missing = {}, []
        for ref in q["prs"]:
            pr = prs.get(ref)
            if pr is None:
                unjudged.append(f"{q['id']}: {ref} not read")
                missing.append(ref)
                continue
            hit = [e for e in pr.get("events") or [] if e.get("key") in keys
                   and world.party_of_login(e["login"]) == world.person(keys[e["key"]])
                   and e.get("verdict") in ("ok", "finding") and asked_at and ts(e["at"]) and ts(e["at"]) >= asked_at]
            if hit:
                answered[ref] = hit[-1].get("url") or hit[-1]["at"]
            else:
                missing.append(ref)
        if answered and not missing:
            red.append({"id": q["id"], "kind": "request", "reason": "every named PR answered by the addressee, still open",
                        "answers": answered})
        elif answered:
            amber.append({"id": q["id"], "kind": "request", "reason": f"partly answered; unanswered: {', '.join(missing)}",
                          "answers": answered})
    return red, amber, unjudged


def check_c4(derived, world, cfg, now):
    due = cfg.get("due_hours") or {}
    proposed_due = {k: v for k, v in (cfg.get("due_hours_proposed") or {}).items() if k not in due}
    flagged, theirs, no_class, proposed = [], [], [], []
    for r in derived:
        if not r.get("judged") or r.get("state") in ("parked", "replied"):
            continue
        cls = r.get("due_class")
        if not cls or (cls not in due and cls not in proposed_due):
            no_class.append(r["id"])
            continue
        hours = due.get(cls) or proposed_due[cls]
        h = age_h(r.get("since"), now)
        if h is None:
            (proposed if cls in proposed_due else flagged).append({**r, "stage": None, "reason": "no date - cannot be in due"})
            continue
        ratio = h / float(hours)
        stage = 3 if ratio >= 4 else 2 if ratio >= 2 else 1 if ratio >= 1 else 0
        if stage == 0:
            continue
        row = {**r, "stage": stage, "age_h": h, "due_h": hours}
        by = (r.get("last_event_by") or {}).get("party")
        if cls in proposed_due:
            proposed.append(row)   # past a due class the operator has not decided: measured, never red
        elif by and by == r.get("actor") and by != world.self_party:
            theirs.append(row)   # their move after their own last event: reported to them, not ours
        else:
            flagged.append(row)
    return flagged, theirs, no_class, proposed


CLOSED_EXITS = ("done", "done-already", "drop")


def check_c3(table, world, cfg):
    """Obligations survive their owner. A request is carried while one addressee is live, or while its
    `audience` names the party (`person:<p>`) and that party has a live device (a session of any of its
    devices reads it). A ledger entry is carried when its current exit names no single session as owner,
    or names one together with a party-level fallback (a device, a person, 'the <os> instance')."""
    red, amber = [], []
    rows = table.get("rows") or []
    for q in (r for r in rows if r.get("kind") == "request"):
        devs = world.resolve(q.get("next"))
        if not devs:
            continue   # nobody named at all: C1's row, not an owner that went away
        idle = [d for d in devs if not world.live(d)]
        if not idle:
            continue
        audience = {t[7:] for t in re.split(r"[,\s]+", (q.get("audience") or "").lower()) if t.startswith("person:")}
        named_parties = {world.person(d) for d in devs}
        fallback = [p for p in named_parties & audience
                    if any(world.live(d) for d, v in world.devices.items() if v.get("person") == p)]
        if fallback:
            continue
        row = {"id": q["id"], "kind": "request", "ref": q.get("path"), "idle": idle,
               "actor": " / ".join(sorted(p for p in named_parties if p)) or None}
        if len(idle) == len(devs):
            red.append({**row, "reason": f"every addressee idle > {world.idle.days} d ({', '.join(idle)}) and no "
                                         "person: audience of a live party - re-address it"})
        else:
            amber.append({**row, "reason": f"part of next: idle > {world.idle.days} d: {', '.join(idle)}"})
    session_rx = [re.compile(p, re.I) for p in cfg.get("session_owner_patterns") or []]
    fallback_rx = [re.compile(p, re.I) for p in cfg.get("party_fallback_patterns") or []]
    words = [re.compile(r"(?<![\w-])" + re.escape(w) + r"(?![\w-])", re.I)
             for w in list(world.devices) + sorted({v.get("person") for v in world.devices.values() if v.get("person")})]
    for l in (r for r in rows if r.get("kind") == "ledger"):
        text = l.get("exit_text") or ""
        if (l.get("exit") or "") in CLOSED_EXITS or not text:
            continue
        hit = next((m.group(0) for rx in session_rx for m in [rx.search(text)] if m), None)
        if not hit or any(rx.search(text) for rx in fallback_rx + words):
            continue
        red.append({"id": l["id"], "kind": "ledger", "ref": l.get("path"), "actor": world.self_party,
                    "reason": f"owner is one session ('{hit}'), no party fallback - rewrite the owner to the party"})
    return red, amber


def check_c5(table, derived, world, cfg, now):
    """Asserted states re-measured. Per open PR: the merge conditions (CI green at the head, an OS hand
    review OK AT THE HEAD per required OS - read by helpers/os-review.cjs at collect time -, merge state
    CLEAN, then the merge itself), each with the party that owns it. RED when exactly one condition is
    missing and the viewer's party owns it ('met except own step'), and when the viewer's party gave an OK
    that names an older head ('stale OK'). Per ledger: ledger-reconcile's re-measured checkbox."""
    oses = cfg.get("required_os") or ["macOS", "Windows"]
    any_merge = {r.lower() for r in cfg.get("merge_any_party_repos") or []}
    me = world.self_party
    red, theirs, unjudged = [], [], []
    by_id = {r["id"]: r for r in derived}
    prs = [x for x in table.get("rows") or [] if x.get("kind") == "pr" and x.get("open", True)]
    # a member of an open merge train is checked at the train head (one hand check per OS counts for every member):
    # its own OS conditions are the train's, never a 'missing' of the member (first real run: train members read
    # as 'met except own step: macOS hand check')
    in_train = {f"{t.get('repo')}#{n}": t["id"] for t in prs for n in t.get("train_members") or []}
    for r in prs:
        d = by_id.get(r["id"]) or {}
        if d.get("state") in ("draft", "waiting-until"):
            continue
        if r["id"][3:] in in_train:
            unjudged.append(f"{r['id']}: a member of {in_train[r['id'][3:]]} - judged at the train head")
            continue
        checks = (r.get("head") or {}).get("checks")
        if (checks or "").upper() in ("FAILURE", "ERROR"):
            continue   # not met: C1/C4 carry the red check, nothing here is 'met except'
        os_ok = r.get("os_ok")
        if not isinstance(os_ok, dict):
            unjudged.append(f"{r['id']}: OS reviews not read")
            continue
        head7 = ((r.get("head") or {}).get("oid") or "")[:7]
        ap = world.party_of_login((r.get("author") or {}).get("login"))
        base = {"id": r["id"], "kind": "pr", "ref": r["id"][3:], "url": r.get("url"), "head": head7}
        missing, stale = [], {}
        if (checks or "").upper() != "SUCCESS":
            missing.append((f"CI at the head ({checks or 'no check rollup'})", set()))
        for os_name in oses:
            o = os_ok.get(os_name) or {}
            if o.get("head"):
                continue
            givers = {world.person(world.key_device.get(k)) for k in o.get("any") or []} - {None}
            if givers:
                stale[os_name] = givers
            owners = givers or {v.get("person") for d2, v in world.devices.items()
                                if (v.get("os") or "").lower() == os_name.lower() and world.live(d2)}
            missing.append((f"{os_name} hand check at {head7}", owners))
        if not missing and (r.get("merge_state") or "").upper() != "CLEAN":
            missing.append((f"merge state {r.get('merge_state') or 'unknown'}", {ap}))
        if not missing:
            owners = {ap} | ({me} if (r.get("repo") or "").split("/")[-1].lower() in any_merge else set())
            missing.append(("the merge", owners))
        covered = set()
        if len(missing) == 1 and missing[0][1]:
            step, owners = missing[0]
            row = {**base, "actor": " / ".join(sorted(p for p in owners if p)), "step": step,
                   "reason": f"met except one step: {step}"}
            (red if me in owners else theirs).append(row)
            covered = {o for o in stale if step.startswith(o)}
        for os_name, givers in stale.items():
            if os_name in covered:
                continue
            row = {**base, "actor": " / ".join(sorted(givers)),
                   "reason": f"stale OK: the {os_name} OK names an older head, not {head7}"}
            (red if me in givers else theirs).append(row)
    rec = table.get("reconcile")
    max_age = float(cfg.get("reconcile_max_age_hours") or 26)
    run_at = ts((table.get("run") or {}).get("collected_at")) or now
    if not isinstance(rec, dict) or not ts(rec.get("at")):
        unjudged.append("ledger checkboxes: no ledger-reconcile result")
    elif (run_at - ts(rec["at"])).total_seconds() / 3600 > max_age:
        unjudged.append(f"ledger checkboxes: ledger-reconcile result of {rec['at']}, older than {max_age:g} h")
    else:
        for i in rec.get("done_open") or []:
            red.append({"id": f"ledger:{i}", "kind": "ledger", "actor": me, "reason": "open in the ledger, its check passes"})
        if rec.get("regressed") is None:
            unjudged.append("ledger checkboxes: the reconcile result carries no 'regressed' list (older writer)")
        for i in rec.get("regressed") or []:
            red.append({"id": f"ledger:{i}", "kind": "ledger", "actor": me, "reason": "ticked in the ledger, its check fails"})
    return red, theirs, unjudged


# the PR line, with or without a count in brackets before the colon ("PR waiting on you (6 of 33): ...")
PRB_LINE = re.compile(r"PR waiting on you(?:\s*\([^)]*\))?:\s*(.*)$", re.M)
CUT_COUNT = re.compile(r"\b\d+\s+of\s+\d+\b")


def check_c6(table, derived, world):
    """Readers saw what was delivered: the reader's printed line against its own full list (a cut must say
    'k of n'), against the rows this run assigns to the viewer, and its answer to injected errors."""
    readers = table.get("readers")
    if not isinstance(readers, list) or not readers:
        return [], ["readers not replayed in this run"]   # an empty replay judged nothing (W5)
    me = world.self_party
    due = set()
    for d in derived:
        if d.get("kind") not in ("pr", "finding") or not d.get("judged"):
            continue
        ours = d.get("actor") == me or (d.get("state") == "review-missing" and not d.get("carrier")
                                         and d.get("author_party") == me)
        if ours:
            due.add(d["ref"].split("/", 1)[-1])   # the reader names `<repo>#<n>`
    red = []
    for rd in readers:
        name = rd.get("name")
        for p in rd.get("probes") or []:
            if not (p.get("stdout") or "").strip():
                red.append({"id": f"reader:{name}", "kind": "reader", "actor": "core",
                            "reason": f"silent on an injected error ({p.get('probe')}): exit {p.get('rc')}, no line"})
        out = rd.get("output") or ""
        m = PRB_LINE.search(out)
        named = [t.strip().split(" ", 1)[0] for t in m.group(1).split(" | ")] if m else []
        found = int(rd.get("found") or 0)
        if found > len(named) and not (m and CUT_COUNT.search(m.group(0))):
            red.append({"id": f"reader:{name}", "kind": "reader", "actor": "core",
                        "reason": f"names {len(named)} of its own {found} moves and prints no count"})
        missed = sorted(due - set(rd.get("all_named") or []))
        if missed:
            red.append({"id": f"reader:{name}", "kind": "reader", "actor": "core",
                        "reason": f"misses {len(missed)} of {len(due)} rows due to the viewer: {', '.join(missed)}"})
    return red, []


def check_c7(table, world):
    """Every duty has a live carrier: a check the core ships as `block` but this brain runs as `record` is a
    duty whose only carrier is a log - with records in the window it needs a named reader that exists.
    A template recorder is read by recorder-report.py (brain-scan) and is no finding. And a brain that
    declared its standing watch off while open requests name its device has no carrier for answering."""
    car = table.get("carriers")
    if not isinstance(car, dict) or not car.get("checks"):
        return [], ["duty carriers not read in this run (no stop check listed)"]
    red, unjudged = [], []
    for c in car.get("checks") or []:
        if c.get("mode") != "record" or c.get("template_mode") != "block":
            continue
        if c.get("records") is None:
            unjudged.append(f"{c.get('label')}: record log not readable")
            continue
        if not c["records"]:
            continue
        if c.get("reader") and c.get("reader_exists"):
            continue
        why = f"reader {c['reader']} not found" if c.get("reader") else "no reader named"
        red.append({"id": f"carrier:{c['marker']}", "kind": "carrier", "actor": world.self_party,
                    "reason": f"record-mode duty unread: {c.get('label')} ships as block, runs as record, "
                              f"{c['records']} record(s) in {car.get('window_days')} d from {c.get('sessions')} "
                              f"session(s), {why}"})
    sw = car.get("standing_watch")
    if isinstance(sw, str) and sw.strip().lower().startswith("off"):
        mine = [q["path"] for q in table.get("rows") or []
                if q.get("kind") == "request" and world.self_device in world.resolve(q.get("next"))]
        if mine:
            red.append({"id": "carrier:standing-watch", "kind": "carrier", "actor": world.self_party,
                        "reason": f"standing watch declared off ({sw.strip()[:80]}) while {len(mine)} open "
                                  f"request(s) name this device: {', '.join(mine)}"})
    return red, unjudged


def check_c8(table, derived, world, cfg, now, c0):
    """Both parties ran the check, and their readings agree. A result counts when it is complete (C0 GREEN)
    and carries per-source counts, and is younger than result_max_age_days. This run counts for its own
    party when its C0 is GREEN. A row this run assigns to another party must appear in that party's newest
    complete result, unless it began or changed after that result was collected."""
    results = table.get("results")
    if not isinstance(results, list):
        return [], ["result files not read in this run"]
    max_age = timedelta(days=float(cfg.get("result_max_age_days") or 8))
    # Only who runs it owes a run (first real run, 2026-12-23: a party that uses the core without building it was red).
    parties = table.get("contributors") or sorted({v.get("person") for v in world.devices.values() if v.get("person")})
    red = []
    newest = {}
    for res in results:
        p = world.person(res.get("von"))
        at = ts(res.get("collected_at"))
        if p and at and res.get("complete") and (p not in newest or at > ts(newest[p]["collected_at"])):
            newest[p] = res
    for p in parties:
        if p == world.self_party and c0 == "GREEN":
            continue
        res = newest.get(p)
        if res is None or now - ts(res["collected_at"]) > max_age:
            last = f"newest complete run {res['collected_at']}" if res else "no complete run on record"
            red.append({"id": f"party:{p}", "kind": "party", "actor": p,
                        "reason": f"no complete core check within {max_age.days} d ({last})"})
    for p, res in newest.items():
        if p == world.self_party:
            continue
        at = ts(res["collected_at"])
        seen = set(res.get("row_ids") or [])
        for d in derived:
            if d.get("actor") != p or not d.get("judged") or d.get("kind") not in RESULT_KINDS:
                continue
            began, changed = ts(d.get("since")), ts(d.get("last_event"))
            if (began and began > at) or (changed and changed > at) or d["id"] in seen:
                continue
            red.append({"id": d["id"], "kind": d.get("kind"), "actor": p,
                        "reason": f"reading differs: this run assigns it to {p}, their run of {res['collected_at']} "
                                  "does not list it (a reader defect on one side)"})
    return red, []


def judge(table, cfg, now):
    c0, c0_bad = check_c0(table)
    derived, world = derive(table, cfg, now)
    c1 = check_c1(derived, now)
    c2_red, c2_amber, c2_unjudged = check_c2(table, world, now)
    c3_red, c3_amber = check_c3(table, world, cfg)
    c4, c4_theirs, c4_none, c4_proposed = check_c4(derived, world, cfg, now)
    c5_red, c5_theirs, c5_unjudged = check_c5(table, derived, world, cfg, now)
    c6_red, c6_unjudged = check_c6(table, derived, world)
    c7_red, c7_unjudged = check_c7(table, world)
    c8_red, c8_unjudged = check_c8(table, derived, world, cfg, now, c0)

    def verdict(red, amber=(), unjudged=()):
        v = "RED" if red else "AMBER" if amber else "GREEN"
        # a part the check could not read is never green (W5)
        return "INCOMPLETE" if v == "GREEN" and (c0 != "GREEN" or unjudged) else v

    checks = {"C0": {"verdict": c0, "problems": c0_bad},
              "C1": {"verdict": verdict(c1), "rows": c1},
              "C2": {"verdict": verdict(c2_red, c2_amber), "rows": c2_red, "partly": c2_amber, "unjudged": c2_unjudged},
              "C3": {"verdict": verdict(c3_red, c3_amber), "rows": c3_red, "partly": c3_amber},
              "C4": {"verdict": verdict(c4), "rows": c4, "other_party": c4_theirs, "no_due_class": c4_none,
                     "past_proposed_due": c4_proposed},
              "C5": {"verdict": verdict(c5_red, (), c5_unjudged), "rows": c5_red, "other_party": c5_theirs,
                     "unjudged": c5_unjudged},
              "C6": {"verdict": verdict(c6_red, (), c6_unjudged), "rows": c6_red, "unjudged": c6_unjudged},
              "C7": {"verdict": verdict(c7_red, (), c7_unjudged), "rows": c7_red, "unjudged": c7_unjudged},
              "C8": {"verdict": verdict(c8_red, (), c8_unjudged), "rows": c8_red, "unjudged": c8_unjudged}}
    worst = max((c["verdict"] for c in checks.values()), key=RANK.get)
    unjudged = {}
    for r in derived:
        if not r.get("judged"):
            unjudged[r["state"]] = unjudged.get(r["state"], 0) + 1
    run = table.get("run") or {}
    return {"judged_at": iso(now), "collected_at": run.get("collected_at"), "self": run.get("self"),
            "self_party": world.self_party, "verdict": worst, "checks": checks, "not_built": list(NOT_BUILT),
            "sources": run.get("sources") or [], "parties": sorted({v.get("person") for v in world.devices.values()
                                                                   if v.get("person")}),
            "rows": derived, "not_judged_by_state": unjudged}


LABELS = (("C1", "concrete next actor"), ("C2", "answer reaches the asker"), ("C3", "obligation survives its owner"),
          ("C4", "due and escalation"), ("C5", "asserted states re-measured"), ("C6", "readers saw what was delivered"),
          ("C7", "every duty has a live carrier"), ("C8", "both parties ran, readings agree"))


def render(res):
    out = [f"core check - collected {res['collected_at']}, judged {res['judged_at']} - verdict {res['verdict']}"]
    c = res["checks"]
    out.append(f"C0 run integrity: {c['C0']['verdict']}")
    out += [f"  - {p}" for p in c["C0"]["problems"]]
    for name, label in LABELS:
        rows = c[name]["rows"]
        out.append(f"{name} {label}: {c[name]['verdict']} - {len(rows)} finding(s)")
        for r in rows:   # every row, no cut (W10)
            age = f", {int(r['age_h'])} h" if r.get("age_h") is not None else ""
            stage = f", stage {r['stage']}" if "stage" in r else ""
            actor = f", actor {r.get('actor') or 'none'}" if "actor" in r else ""
            out.append(f"  - {r['id']} ({r.get('kind')}{actor}{age}{stage}): {r.get('reason') or r.get('state')}")
        for r in c[name].get("partly") or []:
            out.append(f"  ~ {r['id']}: {r['reason']}")
        for u in c[name].get("unjudged") or []:
            out.append(f"  ? not judged: {u}")
        if c[name].get("other_party"):
            out.append(f"  for the other party's run: {len(c[name]['other_party'])}")
            out += [f"  . {r['id']} ({r.get('actor')}{', stage ' + str(r['stage']) if 'stage' in r else ''}): "
                    f"{r.get('reason') or r.get('state')}" for r in c[name]["other_party"]]
    if c["C4"]["past_proposed_due"]:
        out.append(f"C4 past a PROPOSED due class (not decided, not counted): {len(c['C4']['past_proposed_due'])}")
        out += [f"  . {r['id']} ({r.get('due_class')}, {int(r['age_h']) if r.get('age_h') is not None else '?'} h, "
                f"stage {r.get('stage')})" for r in c["C4"]["past_proposed_due"]]
    if c["C4"]["no_due_class"]:
        out.append(f"C4 rows without a due class (data gap, not in due): {len(c['C4']['no_due_class'])}")
    if res["not_judged_by_state"]:
        out.append("not judged by C1/C4 (C5 reads merge states): "
                   + ", ".join(f"{k} {v}" for k, v in sorted(res["not_judged_by_state"].items())))
    out.append("not built: " + "; ".join(res["not_built"]))
    return "\n".join(out)


# ---------------------------------------------------------------------------------------------------------
# result — the run's fact file for the shared memory (design section 4). Written to the path the caller
# gives, nowhere else. Ledger rows stay private: only their count leaves the brain.
# ---------------------------------------------------------------------------------------------------------
RESULT_KINDS = ("pr", "finding", "request")
CELL_SPLIT = re.compile(r"(?<!\\)\|")


def cell(v):
    return str("" if v is None else v).replace("|", "\\|").replace("\n", " ")


def result_text(res, name):
    date = (res.get("collected_at") or res["judged_at"])[:10]
    c = res["checks"]
    srcs = "; ".join(f"{s.get('name')} {s.get('read')}/{s.get('expected')} {'ok' if s.get('ok') else 'FAILED'}"
                     for s in res["sources"])
    audience = ", ".join(f"person:{p}" for p in res["parties"]) or "all"
    lines = ["---", f"name: {name}",
             f"description: \"Weekly core check of {res.get('self') or 'an unnamed instance'}, collected "
             f"{res.get('collected_at')}: verdict {res['verdict']}, run integrity {c['C0']['verdict']}\"",
             "metadata:", "  type: project", f"  von: {res.get('self') or ''}", f"  audience: {audience}",
             "  topic: core", f"  date: {date}", "  status: answered", f"  collected_at: {res.get('collected_at')}",
             f"  judged_at: {res['judged_at']}", f"  verdict: {res['verdict']}", f"  c0: {c['C0']['verdict']}",
             f"  sources: \"{srcs}\"", "---", "",
             f"# Core check {date} - {res.get('self')}", "",
             "A report, never a request: rows for another party reach it as one request file, own rows as "
             "ledger entries of the running brain (design `docs/core-check-design.md` section 4).", "",
             "## Sources (read of expected)", "", "| source | read | expected | ok | error |", "|---|---|---|---|---|"]
    lines += [f"| {cell(s.get('name'))} | {cell(s.get('read'))} | {cell(s.get('expected'))} | "
              f"{'yes' if s.get('ok') else 'no'} | {cell(s.get('error'))} |" for s in res["sources"]]
    lines += ["", "## Verdict per check", "", "| check | verdict | findings |", "|---|---|---|",
              f"| C0 run integrity | {c['C0']['verdict']} | {len(c['C0']['problems'])} |"]
    lines += [f"| {n} {label} | {c[n]['verdict']} | {len(c[n]['rows'])} |" for n, label in LABELS]
    lines += ["", "## Findings", ""]
    private = 0
    for n, label in [("C0", "run integrity")] + list(LABELS):
        items = c[n].get("problems") if n == "C0" else c[n]["rows"] + (c[n].get("partly") or [])
        for r in items or []:
            if isinstance(r, str):
                lines.append(f"- {n}: {r}")
            elif r.get("kind") == "ledger":
                private += 1
            else:
                lines.append(f"- {n} {r['id']} (actor {r.get('actor') or 'none'}"
                             f"{', stage ' + str(r['stage']) if r.get('stage') is not None else ''}): "
                             f"{r.get('reason') or r.get('state')}")
        for u in c[n].get("unjudged") or []:
            lines.append(f"- {n} not judged: {u}")
    if private:
        lines.append(f"- ledger findings of the running brain: {private} (private, ids not posted)")
    rows = [r for r in res["rows"] if r.get("judged") and r.get("kind") in RESULT_KINDS]
    ledger_n = sum(1 for r in res["rows"] if r.get("kind") == "ledger")
    lines += ["", f"## Rows ({len(rows)} judged; {ledger_n} ledger rows counted, not listed)", "",
              "| id | kind | actor | carrier | since | last event | state |", "|---|---|---|---|---|---|---|"]
    lines += [f"| {cell(r['id'])} | {cell(r.get('kind'))} | {cell(r.get('actor'))} | "
              f"{cell((r.get('carrier') or {}).get('ref') or 'none')} | {cell(r.get('since'))} | "
              f"{cell(r.get('last_event'))} | {cell(r.get('state'))} |" for r in rows]
    lines += ["", "## Not built", ""] + [f"- {x}" for x in res["not_built"]] + [""]
    return "\n".join(lines)


def front_matter(text):
    fields = {}
    if not text.startswith("---"):
        return fields
    for line in text.split("\n---", 1)[0].splitlines()[1:]:
        m = re.match(r"^\s*([\w-]+):\s*(.*?)\s*$", line)
        if m and m.group(2):
            fields[m.group(1)] = m.group(2).strip('"')
    return fields


SOURCE_ITEM = re.compile(r"^(\S+) (\S+)/(\S+) (ok|FAILED)$")


def parse_result(text):
    """A result file read back: who, when, verdicts, sources, row ids. `complete` only when its C0 is GREEN
    AND it carries per-source counts that all read whole - a result without counts is refused (W4)."""
    f = front_matter(text or "")
    sources = []
    for item in (f.get("sources") or "").split("; "):
        m = SOURCE_ITEM.match(item.strip())
        if m:
            sources.append({"name": m.group(1), "read": m.group(2), "expected": m.group(3), "ok": m.group(4) == "ok"})
    whole = bool(sources) and all(s["ok"] and s["read"] == s["expected"] for s in sources)
    row_ids, in_rows = [], False
    for line in (text or "").splitlines():
        if line.startswith("## "):
            in_rows = line.startswith("## Rows")
            continue
        if in_rows and line.startswith("| ") and not line.startswith("| id |"):
            first = CELL_SPLIT.split(line)[1].strip().replace("\\|", "|")
            if first and not set(first) <= {"-"}:
                row_ids.append(first)
    return {"von": f.get("von"), "collected_at": f.get("collected_at"), "date": f.get("date"),
            "verdict": f.get("verdict"), "c0": f.get("c0"), "sources": sources,
            "failed_sources": [s["name"] for s in sources if not (s["ok"] and s["read"] == s["expected"])],
            "complete": f.get("c0") == "GREEN" and whole, "row_ids": row_ids}


def do_result(path, table_path, now_arg):
    table = load_json(table_path)
    if not isinstance(table, dict):
        print(f"core-check: table not readable: {table_path} - no result written")
        return 2
    now = ts(now_arg) if now_arg else ts((table.get("run") or {}).get("collected_at")) or datetime.now(timezone.utc)
    cfg = {**(load_json(DATA, {}) or {}), **(table.get("config") or {})}
    res = judge(table, cfg, now)
    out = Path(path)
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write(result_text(res, out.stem))
    print(f"core-check result: verdict {res['verdict']} -> {out}")
    return {"GREEN": 0, "AMBER": 1, "RED": 1, "INCOMPLETE": 2}[res["verdict"]]


# ---------------------------------------------------------------------------------------------------------
# due — the session-start line (design section 5): from the party's newest result in the shared memory
# (the artifact, not a local stamp). Always one line; exit 0 (a start line never blocks a start).
# ---------------------------------------------------------------------------------------------------------
def due_line(shared, now, me, cfg):
    root = Path(shared)
    parties = load_json(root / "parties.json")
    if not me:
        return "core check NOT checked: no instance id (SHARED_MEMORY_SELF unset) - own results cannot be told apart"
    if not isinstance(parties, dict) or not isinstance(parties.get("people"), dict):
        return f"core check NOT checked: shared memory not readable at {root} (no parties.json)"
    party = next((p for p, v in parties["people"].items() if me in ((v or {}).get("devices") or {})), None)
    if party is None:
        return f"core check NOT checked: {me} is no device of any party in parties.json"
    own_devices = set((parties["people"][party] or {}).get("devices") or {})
    folder = root / (cfg.get("result_folder") or "core/core-check")
    results, refused = [], 0
    if folder.exists():
        try:
            files = sorted(folder.glob("*.md"))
        except OSError as e:
            return f"core check NOT checked: {folder} not readable ({type(e).__name__})"
        for p in files:
            try:
                r = parse_result(p.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError) as e:
                return f"core check NOT checked: {p.name} not readable ({type(e).__name__})"
            if r.get("von") not in own_devices:
                continue
            if not ts(r.get("collected_at")) or not r["sources"]:
                refused += 1   # no run time or no per-source counts: not a result (W4)
                continue
            results.append(r)
    note = f"; {refused} own result file(s) refused: no run time or per-source counts" if refused else ""
    if not results:
        return f"core check due (no complete run on record){note}"
    newest = max(results, key=lambda r: ts(r["collected_at"]))
    if not newest["complete"]:
        why = ", ".join(newest["failed_sources"]) or f"run integrity {newest.get('c0') or 'unknown'}"
        return f"core check last run INCOMPLETE: {why} (run of {newest['collected_at']}){note}"
    days = int((now - ts(newest["collected_at"])).total_seconds() // 86400)
    due_d, over_d = int(cfg.get("due_days") or 7), int(cfg.get("overdue_days") or 10)
    if days >= over_d:
        return f"core check OVERDUE (last complete run {days} d ago, due after {due_d} d){note}"
    if days >= due_d:
        return f"core check due (last complete run {days} d ago){note}"
    return f"core check not due (last complete run {days} d ago, due in {due_d - days} d){note}"


def do_judge(table_path, now_arg, json_out):
    table = load_json(table_path)
    if not isinstance(table, dict):
        print(f"core-check: table not readable: {table_path}")
        return 2   # an unreadable table is INCOMPLETE, never green
    now = ts(now_arg) if now_arg else ts((table.get("run") or {}).get("collected_at")) or datetime.now(timezone.utc)
    cfg = {**(load_json(DATA, {}) or {}), **(table.get("config") or {})}
    res = judge(table, cfg, now)
    print(render(res))
    if json_out:
        Path(json_out).parent.mkdir(parents=True, exist_ok=True)
        with open(json_out, "w", encoding="utf-8", newline="\n") as f:
            json.dump(res, f, indent=1)
    return {"GREEN": 0, "AMBER": 1, "RED": 1, "INCOMPLETE": 2}[res["verdict"]]


def works_on_core(shared, me):
    """True when the party of this device runs the core check: in the shared memory, and in its group of core contributors
    where there is one."""
    pj = load_json(Path(shared) / "parties.json")
    pj = pj if isinstance(pj, dict) else {}
    party = next((p for p, v in (pj.get("people") or {}).items() if me in ((v or {}).get("devices") or {})), None)
    return party is not None and (not contributors(pj) or party in contributors(pj))


def start_line(shared, now, me, cfg):
    """What the session start prints: '' while nothing is to do, else the due line with the command."""
    line = due_line(shared, now, me, cfg)
    if line.startswith("core check not due"):
        return ""
    if not works_on_core(shared, me):
        return ""   # a brain outside the shared memory, or a party that runs no core check: nothing to run
    return (f"!! {line} - a read-only run of about 15 s, agreed by both sides: "
            f"python3 core/scripts/core-check.py run (or `python`)")


def do_run(root):
    """collect + judge + the result file under the shared memory's result folder; the committing stays the caller's."""
    rc = collect(argparse.Namespace(root=root, out=None, core_repo=None, no_fetch=False))
    if rc:
        return rc
    table = Path(root) / ".claude-state" / "core-check" / "obligations.json"
    watch = load_json(Path(root) / ".claude" / "rules" / "collab-watch.json", {}) or {}
    repo = os.path.expanduser((watch.get("shared_memory") or {}).get("repo") or "")
    rc = do_judge(table, None, None)
    if not repo or not (Path(repo) / ".git").exists() or not self_id():
        print("core-check run: no result file written - no shared-memory clone or no instance id")
        return 2
    folder = (load_json(DATA, {}) or {}).get("result_folder") or "core/core-check"
    day = ((load_json(table) or {}).get("run") or {}).get("collected_at", "")[:10]
    rel = f"{folder}/core-check-{day}-{self_id()}.md"
    do_result(Path(repo) / rel, table, None)
    print(f"commit this path in {repo}: {rel}")
    return rc


def main(argv=None):
    for s in (sys.stdout, sys.stderr):
        s.reconfigure(encoding="utf-8")   # OS-23: never the console code page
    ap = argparse.ArgumentParser(description="weekly core check (C0-C8)")
    ap.add_argument("--fixture", help="judge this table offline")
    sub = ap.add_subparsers(dest="cmd")
    default_root = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    c = sub.add_parser("collect")
    c.add_argument("--root", default=default_root)
    c.add_argument("--out")
    c.add_argument("--core-repo")
    c.add_argument("--no-fetch", action="store_true")
    j = sub.add_parser("judge")
    j.add_argument("--root", default=default_root)
    j.add_argument("--table")
    j.add_argument("--now")
    j.add_argument("--json")
    r = sub.add_parser("result")
    r.add_argument("path")
    r.add_argument("--root", default=default_root)
    r.add_argument("--table")
    r.add_argument("--now")
    w = sub.add_parser("contributor", help="exit 0 when this device's party works on the core, 1 when not, 2 when the shared memory cannot be read")
    w.add_argument("shared")
    d = sub.add_parser("due")
    d.add_argument("shared")
    d.add_argument("--now")
    d.add_argument("--start", action="store_true")
    sub.add_parser("run").add_argument("--root", default=default_root)
    a = ap.parse_args(argv)
    if a.fixture:
        return do_judge(a.fixture, None, None)
    if a.cmd == "collect":
        return collect(a)
    table_default = lambda: Path(a.root) / ".claude-state" / "core-check" / "obligations.json"  # noqa: E731
    if a.cmd == "judge":
        return do_judge(a.table or table_default(), a.now, a.json)
    if a.cmd == "result":
        return do_result(a.path, a.table or table_default(), a.now)
    if a.cmd == "run":
        return do_run(a.root)
    if a.cmd == "contributor":
        shared = os.path.expanduser(a.shared)
        pj = Path(shared) / "parties.json"
        if not Path(shared).is_dir() or (pj.exists() and not isinstance(load_json(pj), dict)):
            return 2   # not read is not "no" (deep read of #1365); a shared memory without the file names no party
        return 0 if works_on_core(shared, self_id()) else 1
    if a.cmd == "due":
        now = ts(a.now) if a.now else datetime.now(timezone.utc)
        line = (start_line if a.start else due_line)(os.path.expanduser(a.shared), now, self_id(), load_json(DATA, {}) or {})
        if line:
            print(line)
        return 0
    ap.print_help()
    return 3


if __name__ == "__main__":
    sys.exit(main())
