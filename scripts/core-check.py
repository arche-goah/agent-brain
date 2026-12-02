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

STAGE 1 builds C0 (run integrity), C1 (concrete next actor), C2 (an answer reaches the asker's state) and
C4 (due and escalation). C3, C5-C8 are not built; the judge says so in every result, so a stage-1 GREEN
is never read as the whole design's green.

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
  core-check.py --fixture <table.json>      judge a given table offline (no network, no brain)
Stdlib only.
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

DATA = HERE.parent / "core-check.json"
REQUIRED_SOURCES = ("github:repos", "github:search", "shared-memory", "ledgers")
NOT_BUILT = ("C3", "C5", "C6", "C7", "C8")
RANK = {"GREEN": 0, "AMBER": 1, "INCOMPLETE": 2, "RED": 3}


def load_json(path, default=None):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def ts(s):
    """An aware datetime from an ISO time or a bare date (00:00 UTC), None when unparsable."""
    if not s or not isinstance(s, str):
        return None
    try:
        d = datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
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
PR_FIELDS = f"""id number title url isDraft createdAt body repository {{ nameWithOwner name }} {AUTHOR}
  commits(last: 1) {{ nodes {{ commit {{ oid committedDate statusCheckRollup {{ state }} }} }} }}
  comments(first: 100) {{ totalCount pageInfo {{ hasNextPage endCursor }} nodes {{ {EVENT_COMMENT} }} }}
  reviews(first: 100) {{ totalCount pageInfo {{ hasNextPage endCursor }} nodes {{ {EVENT_REVIEW} }} }}
  reviewRequests(first: 20) {{ nodes {{ requestedReviewer {{ ... on User {{ login }} }} }} }}"""
SEARCH = ("query($q: String!, $first: Int!, $after: String) { search(query: $q, type: ISSUE, first: $first, "
          "after: $after) { issueCount pageInfo { hasNextPage endCursor } nodes { ... on PullRequest { "
          + PR_FIELDS + " } } } }")
CONN_PAGE = ("query($id: ID!, $after: String) { node(id: $id) { ... on PullRequest { %s(first: 100, after: $after) "
             "{ totalCount pageInfo { hasNextPage endCursor } nodes { %s } } } } }")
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
            "review_requests": sorted({((n or {}).get("requestedReviewer") or {}).get("login", "").lower()
                                       for n in ((pr.get("reviewRequests") or {}).get("nodes") or [])} - {""}),
            "events": sorted(events, key=lambda e: e["at"] or "")}


def collect_github(repos, run=gh_runner, page_size=25, retries=3, sleep=time.sleep):
    """(rows, sources). Repos are `owner/name`. Every repo is probed first: a search silently leaves out a
    repo the token cannot read, so an unreadable repo would otherwise look like 'no open PRs' (W5)."""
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
# collect — shared memory (read at origin/main after a fetch: never a cache older than the run, W7)
# ---------------------------------------------------------------------------------------------------------
LOG_SECTION = re.compile(r"^## (\d{4}-\d{2}-\d{2}) · (\S+)", re.M)
REPO_REF = re.compile(r"(?<![\w/.-])([A-Za-z][\w.-]*)\s?#(\d+)((?:\s*,?\s*#\d+)*)")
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
    default = repos_by_name.get((topic_repos.get(topic) or "").lower())
    if default:
        head, _, body = text.partition("\n---")
        desc = " ".join(re.findall(r"^description:\s*(.*)$", head, re.M))
        table = "\n".join(l for l in body.splitlines() if l.lstrip().startswith("|"))
        for n in BARE_REF.findall(desc + "\n" + table):
            out.add(f"{default}#{n}")
    return sorted(out)


def collect_shared(repo, fetch, repos_by_name, topic_repos, run_git=git):
    """(request rows, parties, devices, source). Requests = status open, not settled by an
    `answers:`/`closes:` (file or LOG), and either a `next:` or a request- name (the OPEN.md population)."""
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
        exits = oi.ANY_EXIT.findall(body)
        last = oi.newest_exit(exits)
        rows.append({"kind": "ledger", "id": it["id"], "path": it.get("scope"), "title": it.get("text"),
                     "created": it.get("date"), "origin": it.get("who"), "class": it.get("lclass"),
                     "exit": last[0] if last else "", "exit_date": last[1] if last else None,
                     "prs": pr_refs(body, "", repos_by_name, topic_repos),
                     "requests": sorted(set(re.findall(r"\b(request-[\w.-]+?)(?:\.md)?\b", body)))})
    read = expected - len(unread)
    return rows, {"name": "ledgers", "ok": not unread, "read": read, "expected": expected,
                  "error": "; ".join(unread) or None}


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
    pr_rows, gh_sources = collect_github(repos, page_size=int(cfg.get("page_size") or 25), retries=retries)
    sources += gh_sources
    sm_repo = os.path.expanduser((watch.get("shared_memory") or {}).get("repo") or "")
    if sm_repo:
        req_rows, parties, devices, sm_src = collect_shared(sm_repo, not args.no_fetch, repos_by_name, topic_repos)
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
    table = {"schema": 1, "run": {"collected_at": iso(now), "self": me, "repos": repos, "sources": sources},
             "parties": parties, "devices": devices, "rows": pr_rows + req_rows + led_rows}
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
                  "last_event_by": {"party": last_by[0], "device": last_by[1]}}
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
                        "carrier_missing": why, "due_class": None, "since": iso(head_at)})
            continue
        repo_name = (r.get("repo") or "").split("/")[-1].lower()
        ok_at_head = any(e.get("verdict") == "ok" and other_instance(w, e, author)
                         and head_at and ts(e["at"]) >= head_at for e in events)
        if repo_name in w.review_repos and not ok_at_head:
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
                    "not_judged_by": "C5 (not built)", "actor": ap})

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
        due = "derived_ledger_todo" if (l.get("origin") == "derived" and (l.get("class") or "todo") == "todo"
                                        and ex not in ("parked", "operator-decision", "other-side")
                                        # an exit that waits for an event, not a time (`later-at-system`, `later`): its due
                                        # is that event, which C5 re-measures (first real run: 75 false past-due rows)
                                        and not ex.startswith("later")) else None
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
    flagged, theirs, no_class = [], [], []
    for r in derived:
        if not r.get("judged") or r.get("state") in ("parked", "replied"):
            continue
        cls = r.get("due_class")
        if not cls or cls not in due:
            no_class.append(r["id"])
            continue
        h = age_h(r.get("since"), now)
        if h is None:
            flagged.append({**r, "stage": None, "reason": "no date - cannot be in due"})
            continue
        ratio = h / float(due[cls])
        stage = 3 if ratio >= 4 else 2 if ratio >= 2 else 1 if ratio >= 1 else 0
        if stage == 0:
            continue
        row = {**r, "stage": stage, "age_h": h, "due_h": due[cls]}
        by = (r.get("last_event_by") or {}).get("party")
        if by and by == r.get("actor") and by != world.self_party:
            theirs.append(row)   # their move after their own last event: reported to them, not ours
        else:
            flagged.append(row)
    return flagged, theirs, no_class


def judge(table, cfg, now):
    c0, c0_bad = check_c0(table)
    derived, world = derive(table, cfg, now)
    c1 = check_c1(derived, now)
    c2_red, c2_amber, c2_unjudged = check_c2(table, world, now)
    c4, c4_theirs, c4_none = check_c4(derived, world, cfg, now)

    def verdict(red, amber=()):
        v = "RED" if red else "AMBER" if amber else "GREEN"
        return "INCOMPLETE" if v == "GREEN" and c0 != "GREEN" else v

    checks = {"C0": {"verdict": c0, "problems": c0_bad},
              "C1": {"verdict": verdict(c1), "rows": c1},
              "C2": {"verdict": verdict(c2_red, c2_amber), "rows": c2_red, "partly": c2_amber, "unjudged": c2_unjudged},
              "C4": {"verdict": verdict(c4), "rows": c4, "other_party": c4_theirs, "no_due_class": c4_none}}
    worst = max((c["verdict"] for c in checks.values()), key=RANK.get)
    unjudged = {}
    for r in derived:
        if not r.get("judged"):
            unjudged[r["state"]] = unjudged.get(r["state"], 0) + 1
    return {"judged_at": iso(now), "collected_at": (table.get("run") or {}).get("collected_at"), "verdict": worst,
            "checks": checks, "not_built": list(NOT_BUILT), "rows": derived, "not_judged_by_state": unjudged}


def render(res):
    out = [f"core check - collected {res['collected_at']}, judged {res['judged_at']} - verdict {res['verdict']}"]
    c = res["checks"]
    out.append(f"C0 run integrity: {c['C0']['verdict']}")
    out += [f"  - {p}" for p in c["C0"]["problems"]]
    for name, label in (("C1", "concrete next actor"), ("C2", "answer reaches the asker"), ("C4", "due and escalation")):
        rows = c[name]["rows"]
        out.append(f"{name} {label}: {c[name]['verdict']} - {len(rows)} finding(s)")
        for r in rows:   # every row, no cut (W10)
            age = f", {int(r['age_h'])} h" if r.get("age_h") is not None else ""
            stage = f", stage {r['stage']}" if "stage" in r else ""
            actor = f", actor {r.get('actor') or 'none'}" if "actor" in r else ""
            out.append(f"  - {r['id']} ({r.get('kind')}{actor}{age}{stage}): {r.get('reason') or r.get('state')}")
    for r in c["C2"]["partly"]:
        out.append(f"  ~ {r['id']}: {r['reason']}")
    if c["C2"]["unjudged"]:
        out.append(f"C2 unjudged (named PR not read): {len(c['C2']['unjudged'])}")
    if c["C4"]["other_party"]:
        out.append(f"C4 past due on the other party's own move (for their run): {len(c['C4']['other_party'])}")
        out += [f"  . {r['id']} ({r.get('actor')}, stage {r['stage']})" for r in c["C4"]["other_party"]]
    if c["C4"]["no_due_class"]:
        out.append(f"C4 rows without a due class (data gap, not in due): {len(c['C4']['no_due_class'])}")
    if res["not_judged_by_state"]:
        out.append("not judged in stage 1: " + ", ".join(f"{k} {v}" for k, v in sorted(res["not_judged_by_state"].items())))
    out.append("not built: " + " ".join(res["not_built"]) + " - a GREEN here covers C0-C2 and C4 only")
    return "\n".join(out)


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


def main(argv=None):
    for s in (sys.stdout, sys.stderr):
        s.reconfigure(encoding="utf-8")   # OS-23: never the console code page
    ap = argparse.ArgumentParser(description="weekly core check (stage 1: C0 C1 C2 C4)")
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
    a = ap.parse_args(argv)
    if a.fixture:
        return do_judge(a.fixture, None, None)
    if a.cmd == "collect":
        return collect(a)
    if a.cmd == "judge":
        return do_judge(a.table or Path(a.root) / ".claude-state" / "core-check" / "obligations.json", a.now, a.json)
    ap.print_help()
    return 3


if __name__ == "__main__":
    sys.exit(main())
