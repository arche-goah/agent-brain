#!/usr/bin/env python3
"""Measured price of a deep check: median tokens per workflow run, read from this machine's own run records.

WHY (audit-audit on the Windows instance, 2026-11-10, finding AA-8; released by the core owner the same day): the
rule text and the brain-scan head named fixed prices measured once on one brain in 2026-08/10 (coherence-scan
~2.6M). On the Windows instance the same scan had grown to 2.7 -> 3.8 -> 5.7M tokens in 19 days, so every proposal
"run it, it costs about ..." quoted half the real price. The run records already hold the number; this script reads
it instead of a remembered constant.

What one run costs here: `totalTokens` of its record (<project>/<session>/workflows/wf_*.json), PLUS the tokens of
an earlier attempt when the run was resumed. A resume rewrites the record with the resumed part only (measured
2026-10-12: record 1.15M, agent transcripts 2.73M, -58 %); the agent transcripts of the earlier attempt still lie in
<project>/<session>/subagents/workflows/<runId>/ and finished before the record's `startTime`. Their usage
(input + cache creation + output, each message once) is added. Failed runs count: they spent the tokens too.

  run-price.py [--repo DIR | --project-dir DIR] [--json] [NAME ...]
  run-price.py --record NAME --tokens N [--parts K]      write the end-of-run record of a skill run (see below)

A run that is no workflow (the audit-audit skill: agents spawned by the session) leaves its record at its end:
one line in <repo>/.claude-state/run-records.jsonl (name, tokens = the sum of its agents' reported usage, parts).
The price of that name is then the median of these records, no longer the fallback (audit-audit 2026-12-14, AA-30:
the fallback said 1.4M, the run cost ~2.5-3.0M).

Model fit (AA-27): `.claude-state/agent-spawns.jsonl` (agent-model-gate) holds the class each spawn chose and the
reason it gave. The reason is read for the task kind - light (read, collect, copy, list, count, tag) or judging
(judge, verify, review, synthesize, write, audit) - and set against the class the spawn RAN on (`ran`; older rows:
the stated `model`; a full model id counts by its family): a light task on opus/fable or a session-model inherit is
`over`, a judging task on haiku or sonnet is `under` (Model Routing: judging runs on the session model; `ok` on sonnet
only where the reason says "low risk", pr-risk.json `minimum`), the rest `ok`, no kind word `unclear`; rows with a
`flaw` (Model line missing or not the call's) are counted too. Printed per agent type for the last 14 days. A
measurement for the brain-scan, no gate.

The model that RAN (audit-audit 2026-12-21, AA-29): the gate writes before the start, so an inheriting spawn is
recorded as `inherit` and names no model. The agent's own transcript does (<project>/<session>/subagents/agent-*.jsonl,
its `.meta.json` carries the call id). It is read here, at the time of the question, and never written back: by the
row's `call` id, or for rows without one by agent type plus the reason standing in the agent's prompt, and only when
every agent that matches ran on the same class. What stays unresolved is counted as `inherit` and said. A spawn asked
for one class that ran on another is fitted on the one that ran, and the difference is counted (`differs`).

The effort that RAN (operator order 2026-12-31): every assistant line of an agent's transcript names its `effort`. It
is counted per agent type (`efforts`), and against the level the call asked for (`effort` of the row; `inherit` asks
for none): `effort_differs`. An agent whose transcript names none (an older harness) is counted nowhere.

Findings per checking agent (AA-30): an agent that reviews, verifies or audits ends its report with one line
`findings: <n>` (docs/content-review.md; the gate says so when the brief does not ask for it); the sum, the price per finding and the agents without the line are printed.
The report is the agent's last text, plus the input of the tool call it ended on: on a harness with a hand-back tool the
report stands there and in no text (review of #1165: 36 of 37 agents on one machine; 414 of 460 on another).

--repo: the brain whose records to read (default: cwd); its record dir is ~/.claude/projects/<path, every
non-alphanumeric character as "-">. --project-dir names that dir directly. NAME limits the output to workflows.
No record for a workflow = the fallback price below, marked as such. Exit 0 always (a price is advice, not a gate).
"""
import argparse
import json
import re
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")  # OS-9 stderr half (#524)
except (AttributeError, ValueError):
    pass

# Measured on one brain, 2026-08/10 (rules/intelligence.md before this script). Only a fallback: a workflow
# without a record on this machine is quoted with these, said as "fallback".
FALLBACK = {"brain-scan": 1.5, "memory-dream": 0.6, "coherence-scan": 2.6, "full-audit": 6.0, "audit-audit": 1.4}


LIGHT = re.compile(r"\b(read|reading|collect|collecting|copy|copying|list|listing|count|counting|tag|tagging|"
                   r"gather|gathering|extract|extracting|grep|search|searching|fetch|inventory|scan|scanning)\b", re.I)
JUDGE = re.compile(r"\b(judge|judging|judgment|verify|verifying|verification|review|reviewing|synthes\w+|write|"
                   r"writing|audit|auditing|adversarial|refut\w+|weigh\w*|decid\w+|design\w*)\b", re.I)
# a spawn whose result is findings (writing, designing and synthesizing judge too, but find nothing to count);
# agent-model-gate asks for the line with the same words
CHECKING = re.compile(r"\b(judge|judging|verify|verifying|verification|review|reviewing|audit|auditing|adversarial|"
                      r"refut\w+|fresh[- ]eyes|(?:deep|second)[- ]read)\b", re.I)
BIG = ("opus", "fable")
LOW_RISK = re.compile(r"\blow[- ]risk\b", re.I)
FINDINGS = re.compile(r"^[ \t>*`-]*findings[*`]*:[*`]*[ \t]*(\d+)\b", re.I | re.M)


def fit(model, why):
    """over | under | ok | unclear for one spawn: class chosen against the task kind its reason names."""
    why = re.sub(r"\b(?:deep|second)[- ]read\b", "review", why or "", flags=re.I)   # judging, though LIGHT knows "read"
    light, judge = bool(LIGHT.search(why)), bool(JUDGE.search(why))
    if light == judge:
        return "unclear"  # no kind word, or both: no verdict from a formula
    if judge:
        small = model == "haiku" or (model == "sonnet" and not LOW_RISK.search(why or ""))
        return "under" if small else "ok"
    return "over" if model in BIG or model == "inherit" else "ok"


def tiers():
    """Class names from pr-risk.json `tiers` - the one list agent-model-gate and the content-review gate read."""
    try:
        t = (json_file.load(Path(__file__).resolve().parent.parent / "pr-risk.json", {}) or {}).get("tiers")
    except json_file.Unreadable:  # CHECK-OK: same default list as agent-model-gate's fallback
        t = None
    return t or ["haiku", "sonnet", "opus", "fable"]


def class_of(word, classes):
    """A model word as its class, matched by family like agent-model-gate (`claude-opus-5-5` -> opus)."""
    w = str(word or "").lower().strip()
    if not w or w == "inherit":
        return "inherit"
    return next((c for c in classes if c in w), w)


def run_class(r, classes):
    """The class a spawn RAN on: `ran` where the row carries the field - null there (a call word that names no class,
    agent-model-gate) means the call's word, never the stated `model` (review of #1087); rows before #1087's review,
    without the field, read the stated `model`, else the call's word."""
    if "ran" in r:
        return class_of(r["ran"] or r.get("called"), classes)
    return class_of(r.get("model") or r.get("called"), classes)


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(str(b.get("text") or "") for b in content or [] if isinstance(b, dict) and b.get("type") == "text")


def strings_in(v):
    """Every string value of a tool call's input, one per line."""
    if isinstance(v, str):
        return v
    vals = v.values() if isinstance(v, dict) else v if isinstance(v, list) else ()
    return "\n".join(filter(None, map(strings_in, vals)))


def session_agents(project_dir, session, classes):
    """Every agent the session spawned: [{call, type, cls, prompt, last, path}], read from its own transcript."""
    out = []
    for meta in sorted((Path(project_dir) / session / "subagents").glob("agent-*.meta.json")):
        path = meta.with_name(meta.name[:-len(".meta.json")] + ".jsonl")
        try:
            m = json_file.load(meta, {})
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except (OSError, ValueError, json_file.Unreadable):  # CHECK-OK: an agent without a readable record leaves its row unresolved, counted
            continue
        prompt, last, call, models, efforts = "", "", "", {}, {}
        for ln in lines:
            try:
                r = json.loads(ln)
            except ValueError:  # CHECK-OK: a cut-off transcript line, the other lines still name the model
                continue
            msg = r.get("message") if isinstance(r, dict) else None
            if not isinstance(msg, dict):
                continue
            if r.get("type") == "user" and not prompt:
                prompt = text_of(msg.get("content"))
            elif r.get("type") == "assistant":
                content = msg.get("content")
                last = text_of(content) or last
                if content:  # only the call the agent ENDED on is its report; an earlier one is work
                    end = content[-1] if isinstance(content, list) and isinstance(content[-1], dict) else {}
                    call = strings_in(end.get("input")) if end.get("type") == "tool_use" else ""
                c = class_of(msg.get("model"), classes)
                if c in classes:  # "<synthetic>" is a harness message, no model
                    models[c] = models.get(c, 0) + 1
                    if isinstance(r.get("effort"), str):
                        efforts[r["effort"]] = efforts.get(r["effort"], 0) + 1
        out.append({"call": m.get("toolUseId"), "type": m.get("agentType"), "prompt": prompt, "last": f"{last}\n{call}",
                    "cls": max(models, key=models.get) if models else None,
                    "effort": max(efforts, key=efforts.get) if efforts else None, "path": path})
    return out


def agents_for(r, agents):
    """The agents a row can mean: the one with its call id, else (older rows) same type and its reason in the prompt."""
    if r.get("call"):
        return [a for a in agents if a["call"] == r["call"]]
    why = str(r.get("why") or "")
    return [a for a in agents if len(why) >= 12 and a["type"] == r.get("type") and why in a["prompt"]]


def spawn_fit(repo, days=14, now=None, project_dir=None):
    """{agent type: {n, over, under, ok, unclear, classes, checking, ...}} over the last `days` of agent-spawns.jsonl."""
    f = Path(repo) / ".claude-state" / "agent-spawns.jsonl"
    cut = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime((now or time.time()) - days * 86400))
    out, classes, seen, counted = {}, tiers(), {}, set()
    try:
        lines = f.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:  # CHECK-OK: no record file = "no agent spawns recorded" is printed, nothing invented
        return out
    for ln in lines:
        try:
            r = json.loads(ln)
        except ValueError:  # CHECK-OK: a damaged line of an advisory record log is skipped, the counts printed show what was read
            continue
        if not isinstance(r, dict) or str(r.get("at") or "") < cut:
            continue
        t = out.setdefault(str(r.get("type") or "?"),
                           {"n": 0, "over": 0, "under": 0, "ok": 0, "unclear": 0, "flaw": 0, "classes": {},
                            "differs": 0, "efforts": {}, "effort_differs": 0, "checking": 0, "counted": 0, "findings": 0, "tokens": 0})
        c, s = run_class(r, classes), str(r.get("session") or "")
        if project_dir and s and s not in seen:
            seen[s] = session_agents(project_dir, s, classes)
        mine = agents_for(r, seen.get(s, []))
        ran = {a["cls"] for a in mine if a["cls"]}
        if len(ran) == 1:
            asked, c = c, ran.pop()
            t["differs"] += 1 if asked not in ("inherit", c) else 0
        levels = {a["effort"] for a in mine if a["effort"]}
        if len(levels) == 1:
            level = levels.pop()
            t["efforts"][level] = t["efforts"].get(level, 0) + 1
            t["effort_differs"] += 1 if r.get("effort") not in (None, "inherit", level) else 0
        if CHECKING.search(r.get("why") or ""):
            for a in mine:
                if a["path"] in counted:
                    continue
                counted.add(a["path"])
                t["checking"] += 1
                hit = FINDINGS.findall(a["last"])
                if hit:
                    t["counted"] += 1
                    t["findings"] += int(hit[-1])
                    t["tokens"] += transcript_tokens(a["path"])
        t["n"] += 1
        t[fit(c, r.get("why"))] += 1
        t["flaw"] += 1 if r.get("flaw") else 0
        t["classes"][c] = t["classes"].get(c, 0) + 1
    return out


def fit_lines(fits):
    if not fits:
        return ["model fit: no agent spawns recorded in the last 14 days"]
    rows = ["model fit (last 14 days, class chosen against the task kind the reason names):"]
    for t, v in sorted(fits.items()):
        cl = ", ".join(f"{k} {n}" for k, n in sorted(v["classes"].items()))
        rows.append(f"  {t}: {v['n']} spawn(s) [{cl}] - ok {v['ok']}, over {v['over']} (light task on a big class), "
                    f"under {v['under']} (judging on a small class), unclear {v['unclear']}, "
                    f"flawed {v['flaw']} (Model line missing or not the call's)")
        if v["classes"].get("inherit"):
            rows.append(f"    {v['classes']['inherit']} inherit: the model that ran is not known (no transcript names it)")
        if v["differs"]:
            rows.append(f"    {v['differs']} spawn(s) ran on another class than the call asked for")
        if v["efforts"]:
            other = f"; {v['effort_differs']} at another level than the call asked for" if v["effort_differs"] else ""
            rows.append("    effort that ran: " + ", ".join(f"{k} {n}" for k, n in sorted(v["efforts"].items())) + other)
        if v["checking"]:
            price = f", {v['findings'] / v['tokens'] * 1e5:.1f} per 100k tokens" if v["tokens"] else ""
            rows.append(f"    findings: {v['findings']} from {v['counted']} checking agent(s){price}; "
                        f"{v['checking'] - v['counted']} checking agent(s) ended without a `findings: <n>` line")
    return rows


def record_dir(repo):
    return Path.home() / ".claude" / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(Path(repo).resolve()))


def transcript_tokens(path):
    """input + cache creation + output of every assistant message in one agent transcript, each message id once."""
    seen, n = set(), 0
    try:
        fh = path.open(encoding="utf-8", errors="replace")
    except OSError:
        return 0
    with fh:
        for line in fh:
            if '"usage"' not in line:
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            m = r.get("message") or {}
            u = m.get("usage")
            if r.get("type") != "assistant" or not isinstance(u, dict) or m.get("id") in seen:
                continue
            seen.add(m.get("id"))
            n += sum(int(u.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "output_tokens"))
    return n


def earlier_attempt(session_dir, run_id, start_ms):
    """Tokens of the agents that finished before the record's start: the attempt a resume replaced."""
    if not start_ms:
        return 0
    adir = session_dir / "subagents" / "workflows" / run_id
    total = 0
    for a in sorted(adir.glob("agent-*.jsonl")):
        try:
            if a.stat().st_mtime * 1000 < start_ms:
                total += transcript_tokens(a)
        except OSError:
            continue
    return total


def runs(project_dir):
    """Every run record of the project dir: [{name, status, date, tokens, resumed_add}]."""
    out = []
    for rec_path in sorted(Path(project_dir).glob("*/workflows/wf_*.json")):
        try:
            rec = json.loads(rec_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        name, tokens = rec.get("workflowName"), rec.get("totalTokens")
        if not name or not isinstance(tokens, (int, float)) or tokens <= 0:
            continue
        add = earlier_attempt(rec_path.parent.parent, str(rec.get("runId") or rec_path.stem), rec.get("startTime"))
        out.append({"name": name, "status": rec.get("status"), "date": str(rec.get("timestamp") or "")[:10],
                    "tokens": int(tokens) + add, "resumed_add": add})
    return out


def own_records(repo):
    """Records a skill run wrote at its end (`--record`): [{name, status, date, tokens, resumed_add}]."""
    out = []
    try:
        lines = (Path(repo) / ".claude-state" / "run-records.jsonl").read_text(encoding="utf-8").splitlines()
    except OSError:  # CHECK-OK: no record file = no own records, the fallback price is said as such
        return out
    for ln in lines:
        try:
            r = json.loads(ln)
        except ValueError:  # CHECK-OK: same, a damaged record line is skipped and the median names its run count
            continue
        if isinstance(r, dict) and r.get("name") and isinstance(r.get("tokens"), int) and r["tokens"] > 0:
            out.append({"name": r["name"], "status": r.get("status") or "completed", "date": str(r.get("at") or "")[:10],
                        "tokens": r["tokens"], "resumed_add": 0})
    return out


def prices(project_dir, extra=()):
    """{name: {median, n, first, last, resumed, statuses}} over every record of the dir plus the skill-run records."""
    by = {}
    for r in list(runs(project_dir)) + list(extra):
        by.setdefault(r["name"], []).append(r)
    res = {}
    for name, rs in by.items():
        dates = sorted(r["date"] for r in rs if r["date"])
        st = {}
        for r in rs:
            st[r["status"]] = st.get(r["status"], 0) + 1
        res[name] = {"median": int(statistics.median(r["tokens"] for r in rs)), "n": len(rs),
                     "first": dates[0] if dates else "", "last": dates[-1] if dates else "",
                     "resumed": sum(1 for r in rs if r["resumed_add"]), "statuses": st}
    return res


def classifier_lines(repo, days=7, now=None):
    """Runs and tokens of the model classifiers beside the session, from their own logs (audit-audit 2026-12-21, AA-11)."""
    since = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime((now or time.time()) - days * 86400))
    out = []
    for name, log in (("reply-classifier", "reply-classifier.jsonl"), ("intent-classifier", "intent-classifier.jsonl"),
                      ("classifier replays", "classifier-replays.jsonl")):
        rows = []
        try:
            with (Path(repo) / ".claude-state" / log).open(encoding="utf-8", errors="replace") as fh:
                for ln in fh:
                    try:
                        r = json.loads(ln)
                    except ValueError:  # CHECK-OK: a damaged log line is skipped, the run count shows what was read
                        continue
                    if isinstance(r, dict) and str(r.get("at", "")) >= since and r.get("mode") != "replay":
                        rows.append(r)
        except OSError:  # CHECK-OK: a brain without this log runs no such classifier; no line is the answer
            continue
        if not rows:
            continue
        line = f"{name}: {len(rows)} model calls in {days} days"
        used = [u.get("in", 0) + u.get("out", 0) for u in (r.get("usage") for r in rows) if isinstance(u, dict)]
        if used:
            line += f", median {int(statistics.median(used))} tokens each, {millions(sum(used))} together"
        elif name == "classifier replays":
            by = {}
            for r in rows:
                by[r.get("script")] = by.get(r.get("script"), 0) + 1
            line += " outside the live hooks: " + ", ".join(f"{k} {v}" for k, v in sorted(by.items(), key=lambda x: -x[1])[:5])
        else:
            line += ", tokens not recorded"
        out.append(line)
    return out


def millions(n):
    return f"~{n / 1e6:.1f}M"


def price_line(name, p):
    """One line per workflow, the form the rule and the brain-scan head quote."""
    if p:
        extra = f", {p['resumed']} resumed (earlier attempt added)" if p["resumed"] else ""
        return (f"{name}: {millions(p['median'])} tokens per run, median of {p['n']} run(s) on this machine "
                f"({p['first']} .. {p['last']}{extra})")
    if name in FALLBACK:
        return f"{name}: ~{FALLBACK[name]}M tokens per run, fallback (no run record on this machine)"
    return f"{name}: no run record on this machine and no fallback price"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", default=".")
    ap.add_argument("--project-dir")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--record", metavar="NAME")
    ap.add_argument("--tokens", type=int)
    ap.add_argument("--parts", type=int)
    ap.add_argument("names", nargs="*")
    a = ap.parse_args(argv)
    if a.record:
        if not a.tokens or a.tokens <= 0:
            print("--record needs --tokens N (the sum of the run's agents' reported usage)", file=sys.stderr)
            return 2
        d = Path(a.repo) / ".claude-state"
        d.mkdir(parents=True, exist_ok=True)
        with (d / "run-records.jsonl").open("a", encoding="utf-8") as fh:
            fh.write(json.dumps({"at": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime()), "name": a.record,
                                 "tokens": a.tokens, "parts": a.parts, "status": "completed"}) + "\n")
        print(f"recorded {a.record}: {a.tokens} tokens")
        return 0
    pdir = Path(a.project_dir) if a.project_dir else record_dir(a.repo)
    ps = prices(pdir if pdir.is_dir() else Path("/nonexistent-run-records"), own_records(a.repo))
    fits = spawn_fit(a.repo, project_dir=pdir)
    names = a.names or sorted(set(FALLBACK) | set(ps))
    if a.json:
        out = {n: ps.get(n) or ({"fallback": FALLBACK[n]} if n in FALLBACK else None) for n in names}
        out["_model_fit"] = fits
        print(json.dumps(out, ensure_ascii=False))
        return 0
    print(f"run records: {pdir} ({'read' if pdir.is_dir() else 'not found'}, {time.strftime('%Y-%m-%d')})")
    for n in names:
        print(price_line(n, ps.get(n)))
    for ln in fit_lines(fits) + ([] if a.names else classifier_lines(a.repo)):
        print(ln)
    return 0


if __name__ == "__main__":
    sys.exit(main())
