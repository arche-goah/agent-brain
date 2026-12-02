#!/usr/bin/env python3
"""covers: core-check

Every implemented check of scripts/core-check.py in three directions, from the design (docs/core-check-design.md
section 2): the positive case, a second different case, and a must-NOT-flag case (negative control). C0 also gets
the 502 page and the empty page: a failed or cut read is INCOMPLETE, never green. Offline: a stand-in gh runner and a
throwaway git repo for the shared memory; invented parties only (alpha = this side, beta = the collaborator).

Run: scripts/core-check-test.py    Prints RESULT n/total; exit 0 only when every case holds.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from importlib import import_module
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo
from instance_key import key_for  # noqa: E402

cc = import_module("core-check")
passed = total = 0
NOW = datetime(2026, 6, 10, 12, 0, tzinfo=timezone.utc)
CFG = cc.load_json(cc.DATA, {})


def check(cond, msg):
    global passed, total
    total += 1
    passed += bool(cond)
    print(("  ok    " if cond else "  FAIL  ") + msg)


def at(hours_ago):
    return cc.iso(NOW - timedelta(hours=hours_ago))


SOURCES_OK = [{"name": n, "ok": True, "read": 1, "expected": 1, "error": None}
              for n in ("github:repos", "github:search", "shared-memory", "ledgers")]
K_AMAC, K_AWIN, K_BWIN = key_for("alpha-mac"), key_for("alpha-win"), key_for("beta-win")


def table(rows, sources=None, self_dev="alpha-mac"):
    return {"schema": 1, "run": {"collected_at": cc.iso(NOW), "self": self_dev,
                                 "sources": SOURCES_OK if sources is None else sources},
            "parties": {"alpha": {"github": "alpha-gh"}, "beta": {"github": "beta-gh"}},
            "devices": {"alpha-mac": {"person": "alpha", "os": "macos", "last_seen": "2026-06-09"},
                        "alpha-win": {"person": "alpha", "os": "windows", "last_seen": "2026-06-09"},
                        "beta-win": {"person": "beta", "os": "windows", "last_seen": "2026-06-09"},
                        "beta-old": {"person": "beta", "os": "windows", "last_seen": "2026-05-01"}},
            "rows": rows}


def pr(repo, n, author="alpha-gh", key=K_AMAC, head_h=10, checks="SUCCESS", events=(), draft=False,
       wait=None, requests=(), is_open=True):
    return {"kind": "pr", "id": f"pr:{repo}#{n}", "repo": repo, "number": n, "url": f"u/{n}", "title": "t",
            "open": is_open, "created": at(head_h + 1), "draft": draft, "waiting_until": wait,
            "author": {"login": author, "key": key}, "head": {"oid": "a" * 40, "at": at(head_h), "checks": checks},
            "review_requests": list(requests), "events": list(events)}


def ev(login, key, hours_ago, verdict=None, typ="comment", url=None):
    return {"type": typ, "login": login, "key": key, "at": at(hours_ago), "state": None, "verdict": verdict,
            "url": url or f"c/{login}/{hours_ago}"}


def req(path, prs, nxt, von="alpha-mac", created_h=20, log_answers=()):
    return {"kind": "request", "id": f"request:{path}", "path": path, "topic": "core", "title": "t", "von": von,
            "next": list(nxt), "date": at(created_h)[:10], "created": at(created_h), "prs": list(prs),
            "log_answers": list(log_answers)}


def run(rows, **kw):
    return cc.judge(table(rows, **kw), CFG, NOW)


def c1_ids(res):
    return {r["id"] for r in res["checks"]["C1"]["rows"]}


CORE = "o/agent-brain"
SUITE = "o/some-suite"

# --------------------------------------------------------------------------------- verdict vocabulary (C1/C2 input)
print("verdict_of")
check(cc.verdict_of("**Finding (builder: author) - the gate passes an empty list**") == "finding", "finding form is a finding")
check(cc.verdict_of("**Finding (builder: author, non-blocking) - wording**") is None, "non-blocking finding form is no finding")
check(cc.verdict_of("Findings: 0. Windows OK at head abc1234") == "ok", "'Findings: 0' plus an OK is an OK, not a finding")
check(cc.verdict_of("Finding fixed at the new head.\nmacOS OK") == "ok", "'finding fixed' is no open finding")
check(cc.verdict_of("No Windows OK yet: the run is pending") is None, "'No Windows OK yet' is no verdict")
check(cc.verdict_of("will review tomorrow") is None, "'will review tomorrow' is no verdict")
check(cc.verdict_of("please approve when you can") is None, "'please approve' is no verdict")
check(cc.verdict_of("Windows FAIL at head abc1234") == "finding", "an OS FAIL is a finding")
check(cc.verdict_of("looks fine", "CHANGES_REQUESTED") == "finding", "a CHANGES_REQUESTED review is a finding")
check(cc.verdict_of("`Windows OK` is the phrase to write") is None, "an OK inside a code span is no verdict")

# --------------------------------------------------------------------------------- C0 run integrity
print("C0 run integrity")


def fake_gh(pages, probe=None, fail_first=0):
    """A gh stand-in: the repo probe, then the search pages in order; `fail_first` 502s before the first page."""
    state = {"calls": 0, "fails": fail_first}

    def runner(args):
        state["calls"] += 1
        q = next(a for a in args if a.startswith("query="))
        if "repository(owner" in q:
            return 0, json.dumps(probe or {"data": {"r0": {"nameWithOwner": CORE, "isArchived": False}}}), ""
        if "search(" in q:
            if state["fails"]:
                state["fails"] -= 1
                return 1, "", "HTTP 502: Bad Gateway"
            if pages[0] == 502:   # stays: every retry of this page fails too
                return 1, "", "gh: HTTP 502: Bad Gateway (https://api.github.com/graphql)"
            return 0, json.dumps({"data": {"search": pages.pop(0)}}), ""
        return 1, "", "unexpected call"
    return runner


def node(n):
    return {"id": f"N{n}", "number": n, "title": "t", "url": f"u/{n}", "isDraft": False, "createdAt": at(30),
            "body": "", "repository": {"nameWithOwner": CORE, "name": "agent-brain"}, "author": {"login": "alpha-gh"},
            "commits": {"nodes": [{"commit": {"oid": "b" * 40, "committedDate": at(20), "statusCheckRollup": None}}]},
            "comments": {"totalCount": 0, "pageInfo": {"hasNextPage": False}, "nodes": []},
            "reviews": {"totalCount": 0, "pageInfo": {"hasNextPage": False}, "nodes": []},
            "reviewRequests": {"nodes": []}}


def gh_table(rows, sources):
    return table(rows, sources=sources + [s for s in SOURCES_OK if s["name"] not in ("github:repos", "github:search")])


nosleep = lambda s: None  # noqa: E731
p1 = {"issueCount": 3, "pageInfo": {"hasNextPage": True, "endCursor": "c1"}, "nodes": [node(1), node(2)]}
rows, srcs = cc.collect_github([CORE], run=fake_gh([p1, 502]), page_size=2, retries=3, sleep=nosleep)
res = cc.judge(gh_table(rows, srcs), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE", "page 2 answers 502 three times: C0 INCOMPLETE")
check(any("github:search" in p and "502" in p for p in res["checks"]["C0"]["problems"]), "the 502 source is named")
check(res["verdict"] != "GREEN", "the run is never GREEN on a failed page")

empty = {"issueCount": 3, "pageInfo": {"hasNextPage": True, "endCursor": "c2"}, "nodes": []}
p1b = {"issueCount": 3, "pageInfo": {"hasNextPage": True, "endCursor": "c1"}, "nodes": [node(1), node(2)]}
rows, srcs = cc.collect_github([CORE], run=fake_gh([p1b, empty]), page_size=2, retries=3, sleep=nosleep)
res = cc.judge(gh_table(rows, srcs), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE", "an empty page with more announced: INCOMPLETE")

cut = {"issueCount": 5, "pageInfo": {"hasNextPage": False}, "nodes": [node(1), node(2)]}
rows, srcs = cc.collect_github([CORE], run=fake_gh([cut]), page_size=2, retries=3, sleep=nosleep)
res = cc.judge(gh_table(rows, srcs), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE", "a silent cut (5 announced, 2 read, no next page): INCOMPLETE")

probe = {"data": {"r0": {"nameWithOwner": CORE, "isArchived": False}, "r1": None},
         "errors": [{"type": "NOT_FOUND", "message": "Could not resolve to a Repository"}]}
whole = {"issueCount": 1, "pageInfo": {"hasNextPage": False}, "nodes": [node(1)]}
rows, srcs = cc.collect_github([CORE, "o/gone-suite"], run=fake_gh([whole], probe=probe), retries=3, sleep=nosleep)
res = cc.judge(gh_table(rows, srcs), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE"
      and any("o/gone-suite" in p for p in res["checks"]["C0"]["problems"]),
      "second case: a repo the token cannot read is INCOMPLETE and named")

zero = {"issueCount": 0, "pageInfo": {"hasNextPage": False}, "nodes": []}
rows, srcs = cc.collect_github([CORE], run=fake_gh([zero]), retries=3, sleep=nosleep)
res = cc.judge(gh_table(rows, srcs), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "GREEN" and res["verdict"] == "GREEN",
      "must NOT flag: a repo with zero open PRs and issueCount 0 is GREEN")

rows, srcs = cc.collect_github([CORE], run=fake_gh([whole], fail_first=1), retries=3, sleep=nosleep)
check(srcs[-1]["ok"] and len(rows) == 1, "must NOT flag: one transient 502, then the page - retried and whole")

res = cc.judge(table([], sources=[s for s in SOURCES_OK if s["name"] != "ledgers"]), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE" and res["checks"]["C1"]["verdict"] == "INCOMPLETE",
      "a source missing from the run: C0 INCOMPLETE, and C1 with no findings is INCOMPLETE, not GREEN")
res = cc.judge(table([], self_dev=""), CFG, NOW)
check(res["checks"]["C0"]["verdict"] == "INCOMPLETE", "no own instance id: INCOMPLETE")

# --------------------------------------------------------------------------------- C1 concrete next actor
print("C1 concrete next actor")
res = run([pr(CORE, 10)])
check("pr:o/agent-brain#10" in c1_ids(res), "own core PR, no review, no request: no carrier (RED)")
res = run([pr(SUITE, 11, author="beta-gh", key=K_BWIN, checks="FAILURE")])
r = next((x for x in res["checks"]["C1"]["rows"] if x["id"] == "pr:o/some-suite#11"), None)
check(r is not None and r["actor"] == "beta", "second case: collaborator suite PR, red CI, nobody commented - actor beta, no carrier")
res = run([pr(CORE, 12, events=[ev("beta-gh", K_BWIN, 5, "finding")])])
check(any(x["kind"] == "finding" and x["actor"] == "alpha" for x in res["checks"]["C1"]["rows"]),
      "a blocking finding on an own PR with no ledger line: finding row without a carrier, actor alpha")
res = run([pr(CORE, 13), req("core/request-a.md", ["o/agent-brain#13"], ["beta-old"])])
check("pr:o/agent-brain#13" in c1_ids(res), "a request naming only an idle device is no carrier")
res = run([req("core/request-b.md", [], ["the macOS instance"])])
check("request:core/request-b.md" in c1_ids(res), "a request whose next: names no device has no actor")
res = run([pr(CORE, 14, draft=True)])
check(not c1_ids(res), "must NOT flag: a draft PR")
res = run([pr(CORE, 15, wait="2026-07-01")])
check(not c1_ids(res), "must NOT flag: a PR with waiting-until in the future")
res = run([pr(CORE, 16), req("core/request-c.md", ["o/agent-brain#16"], ["beta-win"])])
check(not c1_ids(res), "must NOT flag: an open request lists the PR and next: names a device seen < 7 d")
res = run([pr(CORE, 17, events=[ev("alpha-gh", K_AWIN, 2, "ok")])])
check(not c1_ids(res) and res["not_judged_by_state"].get("merge-pending") == 1,
      "must NOT flag: the other instance's OK at the head - merge pending, left to C5 and counted as not judged")
check(cc.pr_refs("---\ndescription: \"reviews for #716\"\n---\nNot in the train: #14.\n| #717 | x |\n", "core",
                 {"agent-brain": CORE}, {"core": "agent-brain"}) == [f"{CORE}#716", f"{CORE}#717"],
      "a request names a PR by description or table row; a prose mention (#14) is no ask")

# --------------------------------------------------------------------------------- C2 answer reaches the asker
print("C2 answer reaches the asker")
prs = [pr(CORE, 20, events=[ev("beta-gh", K_BWIN, 5, "ok")]), pr(CORE, 21, events=[ev("beta-gh", K_BWIN, 4, "finding")])]
res = run(prs + [req("core/request-d.md", [f"{CORE}#20", f"{CORE}#21"], ["beta-win"])])
check([r["id"] for r in res["checks"]["C2"]["rows"]] == ["request:core/request-d.md"],
      "every named PR answered by the addressee (OK and a finding are both answers): RED, still open")
res = run([pr(CORE, 22, author="beta-gh", key=K_BWIN, events=[ev("alpha-gh", K_AMAC, 3, "ok")]),
           req("core/request-e.md", [f"{CORE}#22"], ["alpha-mac"], von="beta-win")])
check(len(res["checks"]["C2"]["rows"]) == 1,
      "second case: the collaborator's request answered by our hand check on the PR, left open: RED")
res = run([req("core/request-f.md", [], ["beta-win"], log_answers=[{"device": "beta-win", "date": "2026-06-10", "path": "core/LOG.md"}])])
check(len(res["checks"]["C2"]["rows"]) == 1, "an answer in the LOG by the addressee, request still open: RED")
res = run(prs[:1] + [pr(CORE, 21)] + [req("core/request-g.md", [f"{CORE}#20", f"{CORE}#21"], ["beta-win"])])
check(not res["checks"]["C2"]["rows"] and len(res["checks"]["C2"]["partly"]) == 1 and res["checks"]["C2"]["verdict"] == "AMBER",
      "one of two named PRs answered: AMBER with the unanswered one named")
for label, events, nxt in (
        ("an addressee comment 'will review tomorrow' (no verdict)", [ev("beta-gh", K_BWIN, 5, None)], ["beta-win"]),
        ("an answer older than the request", [ev("beta-gh", K_BWIN, 30, "ok")], ["beta-win"]),
        ("an OK by another instance of the asker's own login, not the addressee", [ev("alpha-gh", K_AWIN, 5, "ok")], ["beta-win"]),
        ("an OK under the addressee's login without the addressee's key", [ev("beta-gh", None, 5, "ok")], ["beta-win"])):
    res = run([pr(CORE, 23, events=events), req("core/request-h.md", [f"{CORE}#23"], nxt)])
    check(not res["checks"]["C2"]["rows"] and not res["checks"]["C2"]["partly"], f"must NOT flag: {label}")
res = run([pr(CORE, 24, events=[ev("beta-gh", K_BWIN, 5, "ok")]), pr(CORE, 25),
           req("core/request-i.md", [f"{CORE}#25"], ["beta-win"])])
check(not res["checks"]["C2"]["rows"] and not res["checks"]["C2"]["partly"], "must NOT flag: an answer on a different PR than the request names")

# --------------------------------------------------------------------------------- C4 due and escalation
print("C4 due and escalation")
res = run([pr(CORE, 30, head_h=40, events=[ev("beta-gh", K_BWIN, 30, "finding")])])
r = [x for x in res["checks"]["C4"]["rows"] if x["kind"] == "finding"]
check(len(r) == 1 and r[0]["stage"] == 1, "a blocking finding 30 h unanswered (due 24 h): stage 1")
res = run([pr(CORE, 32, head_h=10, events=[ev("beta-gh", K_BWIN, 30, "finding")])])
check(not [x for x in res["rows"] if x["kind"] == "finding"], "must NOT flag: a finding followed by a new commit is answered")
led = lambda i, days, origin="derived": {"kind": "ledger", "id": f"ledger:{i}", "path": "docs/x.md", "title": "t",  # noqa: E731
                                         "created": (NOW - timedelta(days=days)).strftime("%Y-%m-%d"), "origin": origin,
                                         "class": "todo", "exit": "ai-does-it", "exit_date": None, "prs": [], "requests": []}
res = run([led("a", 20), led("b", 60), led("c", 60, origin="operator")])
st = {x["id"]: x["stage"] for x in res["checks"]["C4"]["rows"]}
check(st == {"ledger:a": 1, "ledger:b": 3}, "second case: derived ledger todos 20 d -> stage 1, 60 d -> stage 3; an operator one has no class")
check("ledger:c" in res["checks"]["C4"]["no_due_class"], "a row without a due class is listed as such, never as in due")
waiting = dict(led("w", 60), exit="later-at-system")
res = run([waiting])
check(not res["checks"]["C4"]["rows"], "must NOT flag: an entry waiting for an event (later-at-system) is not past a time due")
res = run([req("core/request-j.md", [], ["alpha-mac"], von="beta-win", created_h=50)])
check([x["stage"] for x in res["checks"]["C4"]["rows"]] == [2], "a request to us 50 h without a reply (due 24 h): stage 2")
bad = req("core/request-k.md", [], ["alpha-mac"], von="beta-win")
bad["created"] = bad["date"] = "someday"
res = run([bad])
check(any(x.get("reason", "").startswith("no date") for x in res["checks"]["C4"]["rows"]),
      "an unparsable date is RED 'no date', never in due")
res = run([pr(CORE, 31, wait="2026-07-01", events=[ev("beta-gh", K_BWIN, 300, "finding")])])
check(not res["checks"]["C4"]["rows"], "must NOT flag: a PR waiting-until a future date")
res = run([req("core/request-l.md", [], ["beta-win"], von="beta-win", created_h=100)])
check(not res["checks"]["C4"]["rows"] and len(res["checks"]["C4"]["other_party"]) == 1,
      "must NOT flag: the other party's own move after its own last event - listed for them, not as ours")
res = run([req("core/request-m.md", [], ["beta-win"], created_h=10)])
check(not res["checks"]["C4"]["rows"], "must NOT flag: a request inside its due")

# --------------------------------------------------------------------------------- shared memory read (C0 source, C2 rows)
print("shared memory read")
tmp = Path(tempfile.mkdtemp(prefix="core-check-"))
try:
    bare, clone = tmp / "remote.git", tmp / "shared"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
    subprocess.run(["git", "clone", "-q", str(bare), str(clone)], check=True, capture_output=True)
    files = {
        "parties.json": json.dumps({"people": {"alpha": {"github": "alpha-gh", "devices": {"alpha-mac": {"os": "macos"}}},
                                               "beta": {"github": "beta-gh", "devices": {"beta-win": {"os": "windows"}}}}}),
        "devices/beta-win.json": json.dumps({"device": "beta-win", "reported": "2026-06-09"}),
        "core/request-open-one-2026-06-09.md": "---\nname: request-open-one-2026-06-09\ndescription: \"reviews for #40\"\n"
            "metadata:\n  von: alpha-mac\n  topic: core\n  date: 2026-06-09\n  status: open\n  next: beta-win\n---\n\n"
            "| PR | what |\n|---|---|\n| #41 | x |\n\nSee also #99 in prose.\n",
        "core/request-settled-2026-06-08.md": "---\nname: request-settled-2026-06-08\ndescription: \"x\"\nmetadata:\n"
            "  von: alpha-mac\n  topic: core\n  date: 2026-06-08\n  status: open\n  next: beta-win\n---\n\nbody\n",
        "core/reply-x-2026-06-09.md": "---\nname: reply-x-2026-06-09\ndescription: \"x\"\nmetadata:\n  von: beta-win\n"
            "  topic: core\n  date: 2026-06-09\n  status: answered\n  answers: request-settled-2026-06-08\n---\n\nok\n",
        "core/LOG.md": "## 2026-06-09 · beta-win — AN alpha-mac (status: info): looked at request-open-one-2026-06-09\n",
    }
    for rel, text in files.items():
        p = clone / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")
    subprocess.run(["git", "-C", str(clone), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(clone), "commit", "-q", "-m", "init"], check=True)
    subprocess.run(["git", "-C", str(clone), "push", "-q", "origin", "HEAD:main"], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(clone), "fetch", "-q", "origin"], check=True)
    names = {"agent-brain": CORE}
    rows, parties, devices, src = cc.collect_shared(str(clone), True, names, {"core": "agent-brain"})
    check(src["ok"] and src["read"] == src["expected"] == len(files), "fetched and read whole: the source is ok, counts equal")
    check([r["path"] for r in rows] == ["core/request-open-one-2026-06-09.md"], "a request settled by an answers: file is no open row")
    check(rows and rows[0]["prs"] == [f"{CORE}#40", f"{CORE}#41"], "PRs from description and table, not from prose")
    check(rows and [a["device"] for a in rows[0]["log_answers"]] == ["beta-win"], "a LOG section by the addressee naming the request is read")
    check(devices.get("beta-win", {}).get("last_seen") == "2026-06-09", "device liveness from its own report")

    def failing_fetch(repo, *a, data=None):
        return (1, b"", "fatal: unable to access remote") if a[:1] == ("fetch",) else cc.git(repo, *a, data=data)
    rows, _, _, src = cc.collect_shared(str(clone), True, names, {"core": "agent-brain"}, run_git=failing_fetch)
    check(not src["ok"] and "fetch failed" in (src["error"] or ""), "a failed fetch makes the shared memory source not ok (stale read)")
    rows, _, _, src = cc.collect_shared(str(tmp / "nowhere"), True, names, {})
    check(not src["ok"], "no clone: the source is not ok, never an empty green")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# --------------------------------------------------------------------------------- CLI: --fixture and exit codes
print("CLI")
tf = Path(tempfile.mkdtemp(prefix="core-check-cli-"))
try:
    for name, t, want in (("green", table([pr(CORE, 50, events=[ev("alpha-gh", K_AWIN, 1, "ok")])]), 0),
                          ("red", table([pr(CORE, 51)]), 1),
                          ("incomplete", table([], sources=SOURCES_OK[:2]), 2)):
        f = tf / f"{name}.json"
        f.write_text(json.dumps(t), encoding="utf-8")
        p = subprocess.run([sys.executable, str(ROOT / "scripts" / "core-check.py"), "--fixture", str(f)],
                           capture_output=True, text=True, encoding="utf-8")
        check(p.returncode == want and "not built: C3" in p.stdout, f"--fixture {name}: exit {want}, names what is not built")
    f = tf / "broken.json"
    f.write_text("{not json", encoding="utf-8")
    p = subprocess.run([sys.executable, str(ROOT / "scripts" / "core-check.py"), "--fixture", str(f)],
                       capture_output=True, text=True, encoding="utf-8")
    check(p.returncode == 2, "an unreadable table is INCOMPLETE (exit 2), never green")
finally:
    shutil.rmtree(tf, ignore_errors=True)

print(f"RESULT {passed}/{total}")
sys.exit(0 if passed == total else 1)
