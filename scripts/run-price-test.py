#!/usr/bin/env python3
"""Fixture tests for scripts/run-price.py: the median comes from the records, a resume adds its earlier attempt,
and a workflow without a record is quoted as a fallback - each with a neighbour that must not count."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "run-price.py"
fails = 0


def check(cond, name):
    global fails
    print(("  OK   " if cond else "  FAIL ") + name)
    if not cond:
        fails += 1


def record(pdir, session, run_id, name, tokens, status="completed", date="2026-11-01", start_ms=None):
    wf = pdir / session / "workflows"
    wf.mkdir(parents=True, exist_ok=True)
    rec = {"runId": run_id, "workflowName": name, "status": status, "timestamp": f"{date}T12:00:00.000Z",
           "totalTokens": tokens}
    if start_ms is not None:
        rec["startTime"] = start_ms
    (wf / f"{run_id}.json").write_text(json.dumps(rec), encoding="utf-8")


def agent(pdir, session, run_id, agent_id, usages, mtime):
    adir = pdir / session / "subagents" / "workflows" / run_id
    adir.mkdir(parents=True, exist_ok=True)
    lines = [json.dumps({"type": "assistant", "message": {"id": mid, "usage": u}}) for mid, u in usages]
    lines.append(json.dumps({"type": "user", "message": {"content": "x"}}))
    p = adir / f"agent-{agent_id}.jsonl"
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.utime(p, (mtime, mtime))


def run(*args):
    p = subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, encoding="utf-8")
    return p.returncode, p.stdout


with tempfile.TemporaryDirectory() as tmp:
    pdir = Path(tmp) / "proj"
    now = time.time()
    start_ms = int((now - 3600) * 1000)
    U = {"input_tokens": 100000, "cache_creation_input_tokens": 50000, "output_tokens": 50000,
         "cache_read_input_tokens": 9000000}

    # three scans: median of 1.0M / 2.0M / 3.0M is 2.0M; the failed one counts (it spent its tokens)
    record(pdir, "s1", "wf_a", "big-scan", 1000000, date="2026-10-01")
    record(pdir, "s2", "wf_b", "big-scan", 3000000, status="failed", date="2026-10-20")
    record(pdir, "s3", "wf_c", "big-scan", 2000000, date="2026-11-01")
    # resumed run: the record holds 500k (the resumed part); one agent finished before startTime (earlier
    # attempt, 200k without cache reads, one message duplicated) and one after (already in the record)
    record(pdir, "s4", "wf_r", "resumed-scan", 500000, start_ms=start_ms)
    agent(pdir, "s4", "wf_r", "old", [("m1", U), ("m1", U)], now - 7200)
    agent(pdir, "s4", "wf_r", "new", [("m2", U)], now - 60)
    # a record without tokens and a broken record are skipped
    record(pdir, "s5", "wf_z", "big-scan", 0)
    (pdir / "s5" / "workflows" / "wf_broken.json").write_text("{not json", encoding="utf-8")

    rc, out = run("--project-dir", str(pdir), "--json", "big-scan", "resumed-scan", "coherence-scan", "unknown-wf")
    data = json.loads(out)
    big = data["big-scan"]
    check(rc == 0, "exit 0")
    check(big["median"] == 2000000 and big["n"] == 3, "median over three records, failed one included")
    check(big["statuses"] == {"completed": 2, "failed": 1}, "statuses counted (zero-token and broken records skipped)")
    check((big["first"], big["last"]) == ("2026-10-01", "2026-11-01"), "date range from the records")
    rs = data["resumed-scan"]
    check(rs["median"] == 700000, f"resume adds the earlier attempt once, without cache reads (got {rs['median']})")
    check(rs["resumed"] == 1, "the resumed run is marked")
    check(data["coherence-scan"] == {"fallback": 2.6}, "no record: the fallback price, marked as such")
    check(data["unknown-wf"] is None, "no record and no fallback: nothing invented")

    # control: the same resumed record without startTime adds nothing (no way to tell the attempts apart)
    record(pdir, "s4", "wf_r", "resumed-scan", 500000)
    rc, out = run("--project-dir", str(pdir), "--json", "resumed-scan")
    check(json.loads(out)["resumed-scan"]["median"] == 500000, "control: without startTime no attempt is added")

    rc, out = run("--project-dir", str(pdir), "big-scan", "coherence-scan")
    check("big-scan: ~2.0M tokens per run, median of 3 run(s) on this machine (2026-10-01 .. 2026-11-01)" in out,
          "text line names median, count and date range")
    check("coherence-scan: ~2.6M tokens per run, fallback (no run record on this machine)" in out,
          "text line says fallback")

    rc, out = run("--project-dir", str(Path(tmp) / "missing"))
    check(rc == 0 and "not found" in out and "fallback" in out, "missing record dir: fallback for every known workflow")

    # AA-30: the audit-audit skill writes its record at its end; the price is then measured, no longer the fallback
    repo = Path(tmp) / "repo"
    repo.mkdir()
    miss = str(Path(tmp) / "missing")
    rc, out = run("--repo", str(repo), "--project-dir", miss, "audit-audit")
    check("audit-audit: ~1.4M tokens per run, fallback" in out, "AA-30 before: no record -> the 1.4M fallback")
    rc, _ = run("--repo", str(repo), "--record", "audit-audit", "--tokens", "2800000", "--parts", "5")
    rc2, _ = run("--repo", str(repo), "--record", "audit-audit", "--tokens", "2600000")
    rc3, _ = run("--repo", str(repo), "--record", "audit-audit")
    check(rc == 0 and rc2 == 0 and rc3 == 2, "record needs tokens (rc 2 without)")
    rc, out = run("--repo", str(repo), "--project-dir", miss, "audit-audit")
    check("audit-audit: ~2.7M tokens per run, median of 2 run(s) on this machine" in out,
          "AA-30 after: measured median of the records")

    # AA-27: model fit per agent type from agent-spawns.jsonl; a record older than 14 days does not count
    sp = repo / ".claude-state" / "agent-spawns.jsonl"
    now_iso = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
    old_iso = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(time.time() - 30 * 86400))
    rows = [("opus", "reading and collecting file names"), ("sonnet", "reading and tagging every line"),
            ("haiku", "judging whether the finding holds"), ("opus", "judging a high-risk diff"),
            ("opus", "because"), ("fable", "reading the files")]
    lines = [json.dumps({"at": now_iso, "type": "general-purpose", "model": m, "why": w}) for m, w in rows]
    lines.append(json.dumps({"at": old_iso, "type": "general-purpose", "model": "opus", "why": "reading old"}))
    sp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo), "--project-dir", miss, "--json", "audit-audit")
    f = json.loads(out)["_model_fit"]["general-purpose"]
    check(f["n"] == 6 and f["over"] == 2 and f["under"] == 1 and f["ok"] == 2 and f["unclear"] == 1,
          f"AA-27 fit counted per agent type, old record skipped (got {f})")
    rc, out = run("--repo", str(repo), "--project-dir", miss)
    check("general-purpose: 6 spawn(s)" in out and "over 2" in out, "fit column printed")
    rc, out = run("--repo", str(Path(tmp) / "repo2"), "--project-dir", miss)
    check("no agent spawns recorded" in out, "no record: said, nothing invented")

    # AA-11 (audit-audit 2026-12-21): the model classifiers' own calls are a price too
    st = Path(tmp) / "repo-classifiers" / ".claude-state"
    st.mkdir(parents=True)
    old = "2020-01-01T00:00:00Z"
    (st / "reply-classifier.jsonl").write_text("\n".join(json.dumps(r) for r in [
        {"at": now_iso, "mode": "hook", "usage": {"in": 5000, "out": 400}},
        {"at": now_iso, "mode": "hook", "usage": {"in": 7000, "out": 400}},
        {"at": now_iso, "mode": "replay", "usage": {"in": 9000000, "out": 0}},
        {"at": old, "mode": "hook", "usage": {"in": 9000000, "out": 0}}]) + "\nbroken\n", encoding="utf-8")
    (st / "classifier-replays.jsonl").write_text(
        json.dumps({"at": now_iso, "classifier": "reply", "script": "judge.cjs"}) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(st.parent), "--project-dir", miss)
    check("reply-classifier: 2 model calls in 7 days, median 6400 tokens each" in out,
          "AA-11: hook calls of 7 days with their tokens; replays, old and damaged lines stay out")
    check("classifier replays: 1 model calls in 7 days outside the live hooks: judge.cjs 1" in out, "AA-12: replays by script")
    check("intent-classifier" not in out, "a classifier without a log gets no line")

    # review of #1087: the fit is judged on the class that RAN (`ran`), not on the class the Model line states;
    # a full model id counts by its family; rows with `flaw` are counted (the field's named reader)
    repo3 = Path(tmp) / "repo3"
    (repo3 / ".claude-state").mkdir(parents=True)
    rows3 = [
        # stated haiku, ran on opus: a light task on a big class -> over (was counted haiku/ok)
        {"model": "haiku", "called": "claude-opus-5-5", "ran": "opus", "why": "collecting file names", "flaw": "says haiku"},
        # stated haiku, inherits the session model: light task on inherit -> over (was counted haiku/ok)
        {"model": "haiku", "called": "inherit", "ran": "inherit", "why": "reading the listing only", "flaw": "says haiku"},
        # neighbour that must stay ok: stated and ran agree
        {"model": "haiku", "called": "haiku", "ran": "haiku", "why": "reading the listing only"},
        # an older row without `ran`: the stated class still counts (fallback)
        {"model": "sonnet", "called": "sonnet", "why": "judging a low-risk diff"},
        # no Model line, a full model id as the call: its family bucket, not its own (was "claude-opus-5-5")
        {"model": None, "called": "claude-opus-5-5", "why": "", "flaw": "no model line"},
    ]
    (repo3 / ".claude-state" / "agent-spawns.jsonl").write_text(
        "\n".join(json.dumps({"at": now_iso, "type": "general-purpose", **r}) for r in rows3) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo3), "--project-dir", miss, "--json", "audit-audit")
    f3 = json.loads(out)["_model_fit"]["general-purpose"]
    check(f3["over"] == 2 and f3["ok"] == 2 and f3["unclear"] == 1,
          f"#1087: a disagreeing and an inherit row are fitted on the class that ran (got {f3})")
    check(f3["classes"] == {"haiku": 1, "inherit": 1, "opus": 2, "sonnet": 1},
          f"#1087: classes by the class that ran, a full model id in its family bucket (got {f3['classes']})")
    check(f3.get("flaw") == 3, f"#1087: rows with a flaw counted per agent type (got {f3.get('flaw')})")
    rc, out = run("--repo", str(repo3), "--project-dir", miss)
    check("flawed 3" in out, "#1087: the flaw count is printed in the model-fit line")
    # review of #1087 (follow-up): `ran: null` (a call word naming no class) is the call's word, never the stated class
    import importlib.util
    spec = importlib.util.spec_from_file_location("rp", Path(__file__).resolve().parent / "run-price.py")
    rp = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(rp)
    cls = ["haiku", "sonnet", "opus", "fable"]
    got = rp.run_class({"model": "haiku", "called": "gpt-x", "ran": None}, cls)
    check(got == "gpt-x", f"ran: null falls back to the call's word, not the stated class (got {got})")
    check(rp.run_class({"model": "sonnet", "called": "haiku"}, cls) == "sonnet",
          "control: a row without `ran` still reads the stated class")

    # audit-audit 2026-12-21, AA-29 + AA-30: the model that ran comes from the agent's transcript, judging on sonnet is
    # under, and a checking agent's `findings: <n>` line is counted
    repo4, pd = Path(tmp) / "repo4", Path(tmp) / "pd4"
    (repo4 / ".claude-state").mkdir(parents=True)
    sub = pd / "s4" / "subagents"
    sub.mkdir(parents=True)

    def agent(i, call, model, prompt, last, *more):
        (sub / f"agent-{i}.meta.json").write_text(json.dumps({"agentType": "general-purpose", "toolUseId": call}),
                                                  encoding="utf-8")
        recs = [{"type": "user", "message": {"content": prompt}},
                {"type": "assistant", "message": {"id": f"m{i}", "model": model, "content": [{"type": "text", "text": last}],
                                                  "usage": {"input_tokens": 50000, "output_tokens": 0}}},
                *({"type": "assistant", "message": {"id": f"t{i}", "model": model, "content": [b]}} for b in more),
                {"type": "assistant", "message": {"id": f"x{i}", "model": "<synthetic>", "content": []}}]
        (sub / f"agent-{i}.jsonl").write_text("\n".join(json.dumps(r) for r in recs) + "\n", encoding="utf-8")

    agent(1, "c1", "claude-opus-5-5", "Model: inherit - judging the diff\nGo.", "Read it.\n\n**findings: 3**")
    agent(2, "c2", "claude-sonnet-5-5", "Model: inherit - reading every file name\nGo.", "done")
    agent(3, "c3", "claude-sonnet-5-5", "Model: inherit - verify the claims here\nGo.", "my findings: 2 of them are old")
    agent(4, "c4", "claude-opus-5-5", "Model: inherit - verify the same text\nGo.", "ok")
    agent(5, "c5", "claude-haiku-5-5", "Model: inherit - verify the same text\nGo.", "ok")
    base = {"at": now_iso, "session": "s4", "type": "general-purpose", "model": "inherit", "called": "inherit",
            "ran": "inherit"}
    rows4 = [{**base, "call": "c1", "why": "judging the diff"},          # by call id: opus, ok
             {**base, "why": "reading every file name"},                 # older row, by its reason: sonnet, ok
             {**base, "call": "c3", "why": "verify the claims here"},    # sonnet judging: under
             {**base, "why": "verify the same text"},                    # two agents, two classes: stays inherit
             {**base, "call": "gone", "why": "judging the diff"}]        # a refused call: no agent, stays inherit
    (repo4 / ".claude-state" / "agent-spawns.jsonl").write_text(
        "\n".join(json.dumps(r) for r in rows4) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd), "--json", "audit-audit")
    f4 = json.loads(out)["_model_fit"]["general-purpose"]
    check(f4["classes"] == {"opus": 1, "sonnet": 2, "inherit": 2},
          f"AA-29: the class that ran is read from the transcript, an ambiguous or missing agent stays inherit (got {f4['classes']})")
    check(f4["under"] == 1 and f4["over"] == 0, f"AA-29: judging on sonnet is under, reading on sonnet is not over (got {f4})")
    check((f4["checking"], f4["counted"], f4["findings"], f4["tokens"]) == (4, 1, 3, 50000),
          f"AA-30: the findings line is counted, prose that mentions findings is not (got {f4})")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd))
    check("findings: 3 from 1 checking agent(s), 6.0 per 100k tokens; 3 checking agent(s) ended without" in out,
          "AA-30: findings, price and the agents without the line are printed")
    check("2 inherit: the model that ran is not known" in out, "AA-29: what stays unresolved is said")
    check(rp.fit("opus", "second read of two high-risk changes") == "ok" and rp.fit("opus", "reading and tagging files") == "over",
          "a second read is judging, reading files is a light task")
    check(rp.fit("sonnet", "judging the diff") == "under" and rp.fit("sonnet", "review of a low-risk diff") == "ok",
          "AA-29: judging on sonnet fits only a low-risk task")

    # review of #1165: a report handed back as the input of the final tool call; a line in an EARLIER call is no report
    def tool(name, **inp):
        return {"type": "tool_use", "id": "t", "name": name, "input": inp}

    agent(6, "c6", "claude-opus-5-5", "Go.", "Handing back.", tool("HandBack", report={"parts": ["Read it.\n\nfindings: 4"]}))
    agent(7, "c7", "claude-opus-5-5", "Go.", "x", tool("Write", content="findings: 9"), {"type": "text", "text": "done"})
    agent(8, "c8", "claude-opus-5-5", "Go.", "x", tool("HandBack", report="my findings: 2 of them are old"))
    rows5 = [{**base, "call": "c6", "why": "review of the diff", "called": "haiku", "ran": "haiku"},  # asked haiku, ran opus
             {**base, "call": "c7", "why": "review of the diff", "called": "opus", "ran": "opus"},
             {**base, "call": "c8", "why": "review of the diff"}]
    (repo4 / ".claude-state" / "agent-spawns.jsonl").write_text(
        "\n".join(json.dumps(r) for r in rows5) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd), "--json", "audit-audit")
    f5 = json.loads(out)["_model_fit"]["general-purpose"]
    check((f5["checking"], f5["counted"], f5["findings"]) == (3, 1, 4),
          f"#1165: the findings line in the final tool call is counted, one in an earlier call or in prose is not (got {f5})")
    check(f5.get("differs") == 1, f"#1165: asked haiku, ran opus is counted; inherit and the same class are not (got {f5})")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd))
    check("1 spawn(s) ran on another class than the call asked for" in out, "#1165: the difference is printed")
    gate_js = (SCRIPT.parent.parent / "helpers" / "agent-model-gate.cjs").read_text(encoding="utf-8")
    # operator order 2026-12-31: the effort that ran is read from the transcript and set against the level asked for
    def ran_at(i, level):
        p = sub / f"agent-{i}.jsonl"
        recs = [json.loads(x) for x in p.read_text(encoding="utf-8").splitlines()]
        p.write_text("\n".join(json.dumps({**r, "effort": level} if r["type"] == "assistant" else r) for r in recs) + "\n",
                     encoding="utf-8")

    check(f5["efforts"] == {} and f5["effort_differs"] == 0, f"effort: a transcript without the field counts nowhere (got {f5})")
    ran_at(6, "medium")
    ran_at(7, "xhigh")
    rows6 = [{**rows5[0], "effort": "xhigh"}, {**rows5[1], "effort": "xhigh"}, {**rows5[2], "effort": "high"}]
    (repo4 / ".claude-state" / "agent-spawns.jsonl").write_text(
        "\n".join(json.dumps(r) for r in rows6) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd))
    check("effort that ran: medium 1, xhigh 1; 1 at another level than the call asked for" in out,
          f"effort: the levels that ran and the one that differs are printed (got {out})")
    (repo4 / ".claude-state" / "agent-spawns.jsonl").write_text(
        json.dumps({**rows5[0], "effort": "inherit"}) + "\n" + json.dumps(rows5[1]) + "\n", encoding="utf-8")
    rc, out = run("--repo", str(repo4), "--project-dir", str(pd))
    check("effort that ran: medium 1, xhigh 1\n" in out, "effort: inherit and an older row ask for no level, so none differs (control)")
    words = re.search(r"const CHECKING = /(.+)/i;", gate_js)
    check(bool(words) and words.group(1) == rp.CHECKING.pattern, "#1165: gate and reader hold the same CHECKING words")

print(f"\nrun-price:{'FAIL' if fails else 'all passed'} ({fails} failure(s))")
sys.exit(1 if fails else 0)
