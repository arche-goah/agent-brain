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
              for n in ("github:repos", "github:search", "shared-memory", "ledgers", "os-review", "readers",
                        "stop-checks")]
K_AMAC, K_AWIN, K_BWIN = key_for("alpha-mac"), key_for("alpha-win"), key_for("beta-win")
K_BOLD = key_for("beta-old")
READER_OK = {"name": "pr-ball", "output": "", "rc": 0, "found": 0, "all_named": [],
             "probes": [{"probe": "empty input", "stdout": "PR moves NOT checked: no JSON", "rc": 0}]}
CARRIERS_OK = {"window_days": 7, "standing_watch": None,
               "checks": [{"marker": "WATCH-GATE", "label": "WATCH", "mode": "block", "template_mode": "block",
                           "reader": None, "reader_exists": False, "records": 0, "sessions": 0}]}
BETA_RESULT = {"von": "beta-win", "collected_at": cc.iso(NOW - timedelta(hours=30)), "complete": True,
               "row_ids": [], "sources": [{"name": "github:search", "read": "1", "expected": "1", "ok": True}]}


def table(rows, sources=None, self_dev="alpha-mac", results=None, readers=None, carriers=None, reconcile=None):
    return {"schema": 1, "run": {"collected_at": cc.iso(NOW), "self": self_dev,
                                 "sources": SOURCES_OK if sources is None else sources},
            "parties": {"alpha": {"github": "alpha-gh"}, "beta": {"github": "beta-gh"}},
            "devices": {"alpha-mac": {"person": "alpha", "os": "macos", "last_seen": "2026-06-09"},
                        "alpha-win": {"person": "alpha", "os": "windows", "last_seen": "2026-06-09"},
                        "beta-win": {"person": "beta", "os": "windows", "last_seen": "2026-06-09"},
                        "beta-old": {"person": "beta", "os": "windows", "last_seen": "2026-05-01"}},
            "rows": rows, "results": [BETA_RESULT] if results is None else results,
            "readers": [READER_OK] if readers is None else readers,
            "carriers": CARRIERS_OK if carriers is None else carriers,
            "reconcile": {"at": cc.iso(NOW - timedelta(hours=2)), "done_open": [], "regressed": []}
            if reconcile is None else reconcile}


def pr(repo, n, author="alpha-gh", key=K_AMAC, head_h=10, checks="SUCCESS", events=(), draft=False,
       wait=None, requests=(), is_open=True, os_ok=None, merge_state="BLOCKED"):
    return {"kind": "pr", "id": f"pr:{repo}#{n}", "repo": repo, "number": n, "url": f"u/{n}", "title": "t",
            "open": is_open, "created": at(head_h + 1), "draft": draft, "waiting_until": wait,
            "author": {"login": author, "key": key}, "head": {"oid": "a" * 40, "at": at(head_h), "checks": checks},
            "merge_state": merge_state, "os_ok": {} if os_ok is None else os_ok,
            "review_requests": list(requests), "events": list(events)}


def ev(login, key, hours_ago, verdict=None, typ="comment", url=None):
    return {"type": typ, "login": login, "key": key, "at": at(hours_ago), "state": None, "verdict": verdict,
            "url": url or f"c/{login}/{hours_ago}"}


def req(path, prs, nxt, von="alpha-mac", created_h=20, log_answers=(), audience=""):
    return {"kind": "request", "id": f"request:{path}", "path": path, "topic": "core", "title": "t", "von": von,
            "next": list(nxt), "date": at(created_h)[:10], "created": at(created_h), "prs": list(prs),
            "log_answers": list(log_answers), "audience": audience}


def run(rows, cfg=None, **kw):
    return cc.judge(table(rows, **kw), cfg or CFG, NOW)


# The proposed-class semantics (measured, never red) stay under test with a config that still proposes them; the
# shipped config holds the operator's decision of 2026-12-05 (red_check 24 h, own_ledger_row 168 h decided).
_DECIDED = ("red_check", "own_ledger_row")
CFG_PROP = dict(CFG, due_hours={k: v for k, v in (CFG.get("due_hours") or {}).items() if k not in _DECIDED},
                due_hours_proposed={"red_check": 24, "own_ledger_row": 168})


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
res = run([led("a", 20), led("b", 60), led("c", 60, origin="operator")], cfg=CFG_PROP)
st = {x["id"]: x["stage"] for x in res["checks"]["C4"]["rows"]}
check(st == {"ledger:a": 1, "ledger:b": 3}, "second case: derived ledger todos 20 d -> stage 1, 60 d -> stage 3; an operator one is not red")
prop = {x["id"]: x for x in res["checks"]["C4"]["past_proposed_due"]}
check("ledger:c" in prop and prop["ledger:c"]["due_class"] == "own_ledger_row" and prop["ledger:c"]["stage"] == 3,
      "an operator ledger todo 60 d is measured against the PROPOSED 7 d class: listed, stage 3, never red")
res = run([led("d", 3, origin="operator")], cfg=CFG_PROP)
check(not res["checks"]["C4"]["past_proposed_due"], "must NOT flag: an operator ledger todo 3 d is inside the proposed 7 d")
res = run([pr(CORE, 33, checks="FAILURE", head_h=30)], cfg=CFG_PROP)
prop = [x for x in res["checks"]["C4"]["past_proposed_due"] if x["due_class"] == "red_check"]
check(len(prop) == 1 and not res["checks"]["C4"]["rows"], "a red check 30 h at an open head: past the proposed 24 h, listed, not red")
cfg_no = dict(CFG_PROP, due_hours_proposed={})
res = cc.judge(table([pr(CORE, 34, checks="FAILURE", head_h=30)]), cfg_no, NOW)
check(any(i == "pr:o/agent-brain#34" for i in res["checks"]["C4"]["no_due_class"]),
      "without the proposed class a red check has no due class and is listed as such, never as in due")
# 2026-12-06: the shipped config holds the decision - a red check 30 h and an operator ledger todo 8 d are past due (red)
res = run([pr(CORE, 35, checks="FAILURE", head_h=30), led("e", 8, origin="operator")])
cls = sorted(x["due_class"] for x in res["checks"]["C4"]["rows"])
check(cls == ["own_ledger_row", "red_check"] and not res["checks"]["C4"]["past_proposed_due"],
      "shipped config: a red check 30 h and an operator ledger todo 8 d are past their decided due (24 h, 7 d)")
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

# --------------------------------------------------------------------------------- C3 obligations survive their owner
print("C3 obligations survive their owner")


def c3(res):
    return {r["id"] for r in res["checks"]["C3"]["rows"]}, {r["id"] for r in res["checks"]["C3"]["partly"]}


def ledx(i, exit_kind, text):
    return {"kind": "ledger", "id": f"ledger:{i}", "path": "docs/x.md", "title": "t", "created": "2026-06-08",
            "origin": "derived", "class": "todo", "exit": exit_kind, "exit_date": "2026-06-08",
            "exit_text": text, "prs": [], "requests": []}


small = dict(pr(CORE, 60), base="train/next", risk="medium")
check("pr:" + CORE + "#60" not in {x["id"] for x in run([small])["checks"]["C1"]["rows"]},
      "must NOT flag: a medium PR into the rolling branch waits for CI, not for a review")
for label, extra in (("high risk", {"risk": "high"}), ("no Risk line", {"risk": ""}), ("into main", {"base": "main"})):
    check("pr:" + CORE + "#60" in {x["id"] for x in run([dict(small, **extra)])["checks"]["C1"]["rows"]},
          f"control: {label} without a request is still flagged")
with tempfile.TemporaryDirectory(prefix="core-check-own-") as own_root:
    own_rules = Path(own_root) / ".claude" / "rules"
    own_rules.mkdir(parents=True)
    check(cc.instance_config(own_root, CFG) == {}, "no instance file: the core's words only")
    (own_rules / "core-check.json").write_text(json.dumps({"_comment": "x", "session_owner_patterns": ["\\ban die \\S+-Sitzung\\b"]}), encoding="utf-8")
    t = table([ledx("s9", "other-side", "- goes an die Druck-Sitzung")])
    check("ledger:s9" not in {x["id"] for x in cc.judge(t, CFG, NOW)["checks"]["C3"]["rows"]}, "control: without the instance's words it is not seen")
    t["config"] = cc.instance_config(own_root, CFG)
    check("ledger:s9" in {x["id"] for x in cc.judge(t, {**CFG, **t["config"]}, NOW)["checks"]["C3"]["rows"]}
          and len(t["config"]["session_owner_patterns"]) == len(CFG["session_owner_patterns"]) + 1,
          "the instance's words are added to the core's")
names = {"agent-brain": CORE}
check(cc.pr_refs(f"- {CORE}#41 at abc, https://github.com/{CORE}/pull/42 and agent-brain#43", "", names, {})
      == [f"{CORE}#41", f"{CORE}#42", f"{CORE}#43"], "PR references: owner/repo#N, the URL and repo#N")
check(cc.pr_refs("other/thing#44 and x/y/agent-brain#45", "", names, {}) == [], "must NOT read: another repo, a deeper path")
res = run([req("core/request-n.md", [], ["beta-old"], created_h=5)])
check(c3(res)[0] == {"request:core/request-n.md"} and res["checks"]["C3"]["verdict"] == "RED",
      "a request whose every addressee is idle > 7 d, no person: audience: RED")
res = run([ledx("s1", "ai-does-it", "- session 2f or its successor fixes the findings")])
check(c3(res)[0] == {"ledger:s1"}, "second case: a ledger exit owned by one session ('session 2f or its successor'): RED")
res = run([ledx("s2", "other-side", "- this session checks it afterwards")])
check(c3(res)[0] == {"ledger:s2"}, "a ledger exit owned by 'this session': RED")
res = run([req("core/request-o.md", [], ["beta-win", "beta-old"], created_h=5)])
check(c3(res) == (set(), {"request:core/request-o.md"}) and res["checks"]["C3"]["verdict"] == "AMBER",
      "part of next: idle, no person: audience: AMBER")
res = run([req("core/request-p.md", [], ["beta-win", "beta-old"], created_h=5, audience="person:beta")])
check(c3(res) == (set(), set()), "must NOT flag: one addressee live and audience person:<p> of that party")
res = run([req("core/request-q.md", [], ["beta-old"], created_h=5, audience="person:beta, alpha-mac")])
check(c3(res) == (set(), set()), "must NOT flag: the only addressee idle, but person:beta has a live device")
for label, row in (("'the next session' is party-level", ledx("n1", "ai-does-it", "- the next session builds it")),
                   ("a session owner with a device fallback", ledx("n2", "ai-does-it", "- session 2f, else alpha-mac")),
                   ("a session owner with 'the macOS instance'", ledx("n3", "ai-does-it", "- session 2f, then the macOS instance")),
                   ("a closed entry", ledx("n4", "done", "- session 2f did it")),
                   ("'session 2026-11-23' is a date, not a session", ledx("n5", "ai-does-it", "- planned in the session 2026-11-23"))):
    res = run([row])
    check(not c3(res)[0], f"must NOT flag: {label}")

# --------------------------------------------------------------------------------- C5 asserted states re-measured
print("C5 asserted states re-measured")


def c5(res):
    return res["checks"]["C5"]


res = run([pr(CORE, 70, os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [], "any": [K_AMAC]}})])
r = c5(res)["rows"]
check(len(r) == 1 and r[0]["reason"].startswith("met except one step: macOS hand check") and r[0]["actor"] == "alpha",
      "train shape: CI green, Windows OK at head, own macOS OK at an older head: RED 'met except own step' (one row)")
member = pr(CORE, 72, os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [], "any": [K_AMAC]}})
train = dict(pr(CORE, 79, os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [], "any": [K_AMAC]}}),
             train_members=[72])
res = run([member, train])
ids = [x["id"] for x in c5(res)["rows"]]
check(f"pr:{CORE}#72" not in ids and f"pr:{CORE}#79" in ids,
      "a merge-train member is judged at the train head, never as its own 'met except' (first real run: false rows)")
res = run([pr(CORE, 73, os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [], "any": [K_AMAC]}}), train])
check(f"pr:{CORE}#73" in [x["id"] for x in c5(res)["rows"]], "control: a PR the train does not name is still judged on its own")
res = run([pr(SUITE, 71, merge_state="CLEAN", os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]},
                                                      "macOS": {"head": [K_AMAC], "any": [K_AMAC]}})])
r = c5(res)["rows"]
check(len(r) == 1 and "the merge" in r[0]["reason"], "second case: own suite PR, both OKs at head, CLEAN: RED, the merge is ours")
res = run([pr(CORE, 72, author="beta-gh", key=K_BWIN, merge_state="CLEAN",
              os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [K_AMAC], "any": [K_AMAC]}})])
check(len(c5(res)["rows"]) == 1, "the other party's core PR with both OKs at head and CLEAN: whoever comes first merges - ours too")
res = run([pr(CORE, 73, os_ok={"Windows": {"head": [], "any": [K_AWIN]}, "macOS": {"head": [], "any": []}})])
r = c5(res)["rows"]
check(len(r) == 1 and r[0]["reason"].startswith("stale OK: the Windows OK"), "an own OK naming an older head, two steps open: RED 'stale OK'")
res = run([pr(CORE, 74, os_ok={"macOS": {"head": [K_AMAC], "any": [K_AMAC]}, "Windows": {"head": [], "any": [K_BWIN]}})])
check(not c5(res)["rows"] and len(c5(res)["other_party"]) == 1 and c5(res)["other_party"][0]["actor"] == "beta",
      "must NOT flag: the other party's Windows OK names an older head - their move, listed for them")
res = run([pr(CORE, 75, checks="FAILURE", merge_state="CLEAN",
              os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]}, "macOS": {"head": [K_AMAC], "any": [K_AMAC]}})])
check(not c5(res)["rows"] and not c5(res)["other_party"], "must NOT flag: a PR with failing required checks is not 'met'")
res = run([pr(CORE, 76, checks="PENDING", os_ok={"Windows": {"head": [K_BWIN], "any": [K_BWIN]},
                                                "macOS": {"head": [K_AMAC], "any": [K_AMAC]}})])
check(not c5(res)["rows"], "must NOT flag: CI still running - the missing step has no party")
nos = pr(CORE, 77)
nos["os_ok"] = None
res = run([nos])
check(c5(res)["verdict"] == "INCOMPLETE" and c5(res)["unjudged"], "OS reviews not read: C5 INCOMPLETE, never green")
res = run([], reconcile={"at": cc.iso(NOW - timedelta(hours=1)), "done_open": ["ent-a"], "regressed": ["ent-b"]})
check({x["reason"] for x in c5(res)["rows"]} == {"open in the ledger, its check passes", "ticked in the ledger, its check fails"},
      "ledger: an open entry whose check passes and a ticked one whose check fails are both RED")
res = run([], reconcile={"at": cc.iso(NOW - timedelta(hours=50)), "done_open": ["ent-a"], "regressed": []})
check(c5(res)["verdict"] == "INCOMPLETE" and not c5(res)["rows"], "a ledger-reconcile result older than 26 h is not read as a measurement: INCOMPLETE")
res = run([], reconcile={"at": cc.iso(NOW - timedelta(hours=1)), "done_open": [], "regressed": None})
check(c5(res)["verdict"] == "INCOMPLETE", "a reconcile result without its 'regressed' list (older writer): INCOMPLETE")
res = run([])
check(c5(res)["verdict"] == "GREEN", "must NOT flag: a fresh reconcile result with nothing to tick and no PR")

# --------------------------------------------------------------------------------- C6 readers saw what was delivered
print("C6 readers saw what was delivered")
cut = dict(READER_OK, found=33, all_named=[f"agent-brain#{i}" for i in range(33)],
           output="PR waiting on you: " + " | ".join(f"agent-brain#{i} yours - reply, 102 h" for i in range(6)))
res = run([], readers=[cut])
check(any("names 6 of its own 33" in x["reason"] for x in res["checks"]["C6"]["rows"]),
      "the PR line names 6 of its own 33 moves and prints no count: RED")
silent = dict(READER_OK, probes=[{"probe": "empty input", "stdout": "", "rc": 0}])
res = run([], readers=[silent])
check(any("silent on an injected error" in x["reason"] for x in res["checks"]["C6"]["rows"]),
      "second case: a reader that prints nothing on an injected error: RED")
res = run([pr(CORE, 60)], readers=[READER_OK])
check(any("misses 1 of 1" in x["reason"] and "agent-brain#60" in x["reason"] for x in res["checks"]["C6"]["rows"]),
      "an own PR with no review asked, not in the reader's list: RED 'misses'")
counted = dict(READER_OK, found=12, all_named=["agent-brain#60"],
               output="PR waiting on you (6 of 12): " + " | ".join(f"agent-brain#{60 + i} x, 3 h" for i in range(6)))
res = run([pr(CORE, 60)], readers=[counted])
check(not res["checks"]["C6"]["rows"] and res["checks"]["C6"]["verdict"] == "GREEN",
      "must NOT flag: a capped reader that prints '6 of 12' and lists every row due to the viewer")
res = run([], readers=[])
check(res["checks"]["C6"]["verdict"] == "INCOMPLETE", "no reader replayed: INCOMPLETE, never green")

# --------------------------------------------------------------------------------- C7 every duty has a live carrier
print("C7 every duty has a live carrier")


def carriers(*checks, standing=None):
    return {"window_days": 7, "standing_watch": standing, "checks": [dict(CARRIERS_OK["checks"][0], **c) for c in checks]}


res = run([], carriers=carriers({"mode": "record", "records": 245, "sessions": 6}))
r = res["checks"]["C7"]["rows"]
check(len(r) == 1 and "record-mode duty unread" in r[0]["reason"] and "245" in r[0]["reason"],
      "a block check switched to record with 245 records and no reader: RED")
res = run([req("core/request-r.md", [], ["alpha-mac"], von="beta-win")], carriers=carriers({}, standing="off: travelling"))
check(any(x["id"] == "carrier:standing-watch" for x in res["checks"]["C7"]["rows"]),
      "second case: standing watch declared off while an open request names this device: RED")
res = run([], carriers=carriers({"mode": "record", "records": 3, "reader": "scripts/x.py", "reader_exists": False}))
check(len(res["checks"]["C7"]["rows"]) == 1, "a named reader that does not exist carries nothing: RED")
for label, c in (("a record-mode check with 0 records", {"mode": "record", "records": 0}),
                 ("a check the core itself ships as record (recorder-report reads it)",
                  {"mode": "record", "template_mode": "record", "records": 40}),
                 ("a record-mode check whose named reader exists", {"mode": "record", "records": 9,
                                                                   "reader": "scripts/x.py", "reader_exists": True})):
    res = run([], carriers=carriers(c))
    check(not res["checks"]["C7"]["rows"], f"must NOT flag: {label}")
res = run([], carriers=carriers({}, standing="off: travelling"))
check(not res["checks"]["C7"]["rows"], "must NOT flag: standing watch off with no open request naming this device")
res = run([], carriers={"window_days": 7, "checks": [], "standing_watch": None})
check(res["checks"]["C7"]["verdict"] == "INCOMPLETE", "no stop check listed: INCOMPLETE, never green")
res = run([], carriers=carriers({"mode": "record", "records": None}))
check(res["checks"]["C7"]["verdict"] == "INCOMPLETE", "a record log that exists and cannot be read: INCOMPLETE, never 0 records")
tc = Path(tempfile.mkdtemp(prefix="core-check-rec-"))
try:
    log = tc / "watch-gate.jsonl"
    log.write_text(json.dumps({"at": at(5), "session": "s1"}) + "\n" + json.dumps({"at": at(24 * 9), "session": "s0"})
                   + "\n{broken\n", encoding="utf-8")
    (tc / "watch-gate.1.jsonl").write_text(json.dumps({"at": at(30), "session": "s2"}) + "\n", encoding="utf-8")
    check(cc.record_counts(log, NOW - timedelta(days=7)) == (3, 2),
          "record count: both generations, the window applied, a broken line still counted as a record")
    check(cc.record_counts(tc / "none.jsonl", NOW - timedelta(days=7)) == (0, 0), "a missing record log is 0 records")
finally:
    shutil.rmtree(tc, ignore_errors=True)

# --------------------------------------------------------------------------------- C8 both parties ran, readings agree
print("C8 both parties ran, readings agree")
res = run([], results=[])
r = res["checks"]["C8"]["rows"]
check([x["id"] for x in r] == ["party:beta"], "no result of the other party: RED 'no run' (this run counts for its own party)")
res = run([], results=[dict(BETA_RESULT, collected_at=cc.iso(NOW - timedelta(days=10)))])
check([x["id"] for x in res["checks"]["C8"]["rows"]] == ["party:beta"], "the other party's newest complete run is 10 d old: RED")
res = run([], results=[dict(BETA_RESULT, complete=False)])
check([x["id"] for x in res["checks"]["C8"]["rows"]] == ["party:beta"], "an incomplete result counts as no run")
res = run([req("core/request-s.md", [], ["beta-win"], created_h=40)])
check([x["id"] for x in res["checks"]["C8"]["rows"]] == ["request:core/request-s.md"],
      "second case: a row this run assigns to beta, older than beta's run, missing from it: RED 'reading differs'")
res = run([req("core/request-s.md", [], ["beta-win"], created_h=20)])
check(not res["checks"]["C8"]["rows"], "must NOT flag: the row began after the other party's run")
res = run([req("core/request-s.md", [], ["beta-win"], created_h=40)],
          results=[dict(BETA_RESULT, row_ids=["request:core/request-s.md"])])
check(not res["checks"]["C8"]["rows"], "must NOT flag: the other party's run lists the row")
t = table([], results=[])
t["contributors"] = ["alpha"]
check(not cc.judge(t, CFG, NOW)["checks"]["C8"]["rows"], "must NOT flag: a party outside core-contributors owes no run")
t["contributors"] = ["alpha", "beta"]
check([x["id"] for x in cc.judge(t, CFG, NOW)["checks"]["C8"]["rows"]] == ["party:beta"], "a contributor without a run: RED")
res = run([], self_dev="alpha-mac", sources=SOURCES_OK[:3], results=[BETA_RESULT])
check(any(x["id"] == "party:alpha" for x in res["checks"]["C8"]["rows"]),
      "this run is incomplete and the own party has no complete result: own party RED too")

# --------------------------------------------------------------------------------- result file (design section 4)
print("result file")
tr = Path(tempfile.mkdtemp(prefix="core-check-result-"))
try:
    t = table([pr(CORE, 80), req("core/request-t.md", [], ["beta-win"], created_h=5),
               ledx("private-slug-xyz", "ai-does-it", "- session 2f fixes it")])
    tf_path = tr / "obligations.json"
    tf_path.write_text(json.dumps(t), encoding="utf-8")
    outdir = tr / "out"
    rc = cc.do_result(str(outdir / "2026-06-10-alpha-mac.md"), str(tf_path), None)
    files = sorted(p.name for p in outdir.iterdir())
    check(files == ["2026-06-10-alpha-mac.md"], "result writes exactly the one file at the given path")
    text = (outdir / files[0]).read_text(encoding="utf-8")
    parsed = cc.parse_result(text)
    check(parsed["von"] == "alpha-mac" and parsed["complete"] and parsed["c0"] == "GREEN" and rc == 1,
          "the result reads back: author, complete (C0 GREEN with per-source counts), the run's exit code")
    check({"pr:o/agent-brain#80", "request:core/request-t.md"} <= set(parsed["row_ids"]),
          "the row table carries the judged PR and request rows (C8 compares them)")
    check("private-slug-xyz" not in text and "ledger findings of the running brain: 1" in text,
          "ledger rows leave the brain only as a count, never with their id")
    check("status: answered" in text and "audience: person:alpha, person:beta" in text,
          "front matter: a report (status answered) for every party")
    bad = cc.parse_result(text.replace("  sources:", "  ignored:"))
    check(not bad["complete"], "a result without per-source counts is refused as complete")
    inc = cc.parse_result(text.replace("ledgers 1/1 ok", "ledgers 0/1 FAILED"))
    check(not inc["complete"] and inc["failed_sources"] == ["ledgers"], "a failed source makes the result incomplete, named")
finally:
    shutil.rmtree(tr, ignore_errors=True)

# --------------------------------------------------------------------------------- due line (design section 5)
print("due line")
td = Path(tempfile.mkdtemp(prefix="core-check-due-"))
try:
    parties_json = {"people": {"alpha": {"devices": {"alpha-mac": {}, "alpha-win": {}}}, "beta": {"devices": {"beta-win": {}}}}}
    (td / "parties.json").write_text(json.dumps(parties_json), encoding="utf-8")
    dcfg = cc.load_json(cc.DATA, {})
    folder = td / "core" / "core-check"

    def write_result(name, von, days, sources="github:search 4/4 ok; ledgers 2/2 ok", c0="GREEN"):
        folder.mkdir(parents=True, exist_ok=True)
        when = cc.iso(NOW - timedelta(days=days))
        (folder / name).write_text(f"---\nname: {name[:-3]}\nmetadata:\n  von: {von}\n  collected_at: {when}\n"
                                   f"  c0: {c0}\n  sources: \"{sources}\"\n---\n\nbody\n", encoding="utf-8")

    line = cc.due_line(td, NOW, "alpha-mac", dcfg)
    check(line.startswith("core check due (no complete run on record)"), "no result file: DUE, never silent")
    write_result("b.md", "beta-win", 1)
    check(cc.due_line(td, NOW, "alpha-mac", dcfg).startswith("core check due (no complete run"),
          "only the other party's result: still DUE for this party")
    write_result("a1.md", "alpha-win", 8)
    check(cc.due_line(td, NOW, "alpha-mac", dcfg) == "core check due (last complete run 8 d ago)",
          "the party's last complete run 8 d ago (from its other device): due")
    write_result("a1.md", "alpha-win", 12)
    check(cc.due_line(td, NOW, "alpha-mac", dcfg).startswith("core check OVERDUE (last complete run 12 d ago"), "12 d: OVERDUE")
    write_result("a2.md", "alpha-mac", 3)
    check(cc.due_line(td, NOW, "alpha-mac", dcfg).startswith("core check not due (last complete run 3 d ago"),
          "must NOT say due: a complete run 3 d ago (and the line still speaks)")
    write_result("a3.md", "alpha-mac", 1, sources="github:search 2/4 FAILED; ledgers 2/2 ok", c0="INCOMPLETE")
    check(cc.due_line(td, NOW, "alpha-mac", dcfg).startswith("core check last run INCOMPLETE: github:search"),
          "the newest own run is incomplete: INCOMPLETE with its source")
    (folder / "a3.md").unlink()
    write_result("a4.md", "alpha-mac", 0, sources="")
    line = cc.due_line(td, NOW, "alpha-mac", dcfg)
    check(line.startswith("core check not due (last complete run 3 d ago") and "1 own result file(s) refused" in line,
          "a result without per-source counts is refused and said, never counted")
    check(cc.due_line(td / "nowhere", NOW, "alpha-mac", dcfg).startswith("core check NOT checked: shared memory not readable"),
          "shared memory unreadable: NOT checked, with why")
    check(cc.due_line(td, NOW, "", dcfg).startswith("core check NOT checked: no instance id"), "no instance id: NOT checked")
    # --start: what the session start prints
    check(cc.start_line(td, NOW, "alpha-mac", dcfg) == "", "start: silent while no run is due")
    check(cc.start_line(td, NOW, "beta-win", dcfg) == "", "start: the other party's run 1 d ago, silent there too")
    (folder / "b.md").unlink()
    line = cc.start_line(td, NOW, "beta-win", dcfg)
    check(line.startswith("!! core check due") and "core-check.py run" in line, "start: due names the one command")
    check(cc.main(["contributor", str(td / "not-there")]) == 2, "contributor: a shared memory that cannot be read is no 'no'")
    (td / "bare").mkdir()
    check(cc.main(["contributor", str(td / "bare")]) == 1, "contributor: a shared memory without parties.json names no party, and is no finding")
    (td / "bare" / "parties.json").write_text("{broken", encoding="utf-8")
    check(cc.main(["contributor", str(td / "bare")]) == 2, "contributor: a broken parties.json is not read")
    (td / "parties.json").write_text(json.dumps(dict(parties_json, groups={"core-contributors": ["person:alpha"]})), encoding="utf-8")
    check(cc.start_line(td, NOW, "beta-win", dcfg) == "", "start: silent for a party outside core-contributors")
    check(cc.start_line(td, NOW + timedelta(days=9), "alpha-mac", dcfg).startswith("!! core check OVERDUE"), "start: a contributor's overdue run is said")
    check(cc.start_line(td, NOW, "nobody", dcfg) == "" and cc.start_line(td / "nowhere", NOW, "alpha-mac", dcfg) == "",
          "start: silent for a brain outside the shared memory")
    check([cc.works_on_core(td, m) for m in ("alpha-mac", "beta-win", "nobody", "")] == [True, False, False, False],
          "contributor: the group decides, an unknown or empty device is none")
    p = subprocess.run([sys.executable, str(ROOT / "scripts" / "core-check.py"), "due", str(td / "nowhere")],
                       capture_output=True, text=True, encoding="utf-8", env=dict(os.environ, SHARED_MEMORY_SELF="alpha-mac"))
    check(p.returncode == 0 and p.stdout.strip().startswith("core check NOT checked"), "CLI due: one line, exit 0")
finally:
    shutil.rmtree(td, ignore_errors=True)

# --------------------------------------------------------------------------------- collect: OS reviews through the one reader, reader replay
print("collect: OS reviews and reader replay")
mk = lambda k: f"<!-- instance-key: {k} -->"  # noqa: E731
nodes_os = [dict(node(90), commits={"nodes": [{"commit": {"oid": "a" * 40, "committedDate": at(5)}}]},
                 comments={"nodes": [{"body": f"macOS OK at head aaaaaaa {mk(K_AMAC)}"},
                                     {"body": f"Windows OK at head bbbbbbb {mk(K_BWIN)}"},
                                     {"body": f"Windows OK at head aaaaaaa, no key marker"}]})]
got, src = cc.collect_os_reviews(nodes_os, ["macOS", "Windows"])
check(src["ok"] and got.get(f"{CORE}#90", {}).get("macOS", {}).get("head") == [K_AMAC],
      "os-review: a keyed macOS OK naming the head counts at the head")
check(got.get(f"{CORE}#90", {}).get("Windows") == {"head": [], "any": [K_BWIN]},
      "os-review: a Windows OK naming another head counts only as 'any'; an OK without key marker not at all")
got, src = cc.collect_os_reviews(nodes_os, ["macOS"], reader=ROOT / "helpers" / "no-such-reader.cjs")
check(not src["ok"] and not got, "os-review: a reader that cannot run is a failed source, never 'no OK'")
os.environ["SHARED_MEMORY_REPO"] = str(Path(tempfile.gettempdir()) / "core-check-no-shared-memory")
own = [dict(node(100 + i), createdAt=at(30)) for i in range(8)]
readers_out, src = cc.collect_readers(own, "alpha-gh", 8, NOW)
check(src["ok"] and readers_out and readers_out[0]["found"] == 8 and len(readers_out[0]["all_named"]) == 8,
      "reader replay: the PR line's own full list is read (8 moves), not only what it printed")
check(len(readers_out[0]["probes"]) == 3, "reader replay: three injected errors are run")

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
                          ("incomplete", table([], sources=SOURCES_OK[:2],
                                               results=[BETA_RESULT, dict(BETA_RESULT, von="alpha-mac")]), 2)):
        f = tf / f"{name}.json"
        f.write_text(json.dumps(t), encoding="utf-8")
        p = subprocess.run([sys.executable, str(ROOT / "scripts" / "core-check.py"), "--fixture", str(f)],
                           capture_output=True, text=True, encoding="utf-8")
        check(p.returncode == want and "not built: C6 open-items" in p.stdout,
              f"--fixture {name}: exit {want}, names what is not built")
    f = tf / "broken.json"
    f.write_text("{not json", encoding="utf-8")
    p = subprocess.run([sys.executable, str(ROOT / "scripts" / "core-check.py"), "--fixture", str(f)],
                       capture_output=True, text=True, encoding="utf-8")
    check(p.returncode == 2, "an unreadable table is INCOMPLETE (exit 2), never green")
finally:
    shutil.rmtree(tf, ignore_errors=True)

print(f"RESULT {passed}/{total}")
sys.exit(0 if passed == total else 1)
