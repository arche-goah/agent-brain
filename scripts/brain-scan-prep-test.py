#!/usr/bin/env python3
"""Fixture tests for scripts/brain-scan-prep.py — every rule has a case that MUST fire and a
neighbour that must stay silent (a check tested only against its trigger is a check that
might fire on everything).

Covered: the return channel (vanished / still-open / done / dropped / decided, legacy report
without index, today's own report not counted), the third-recurrence decision, the four
deep-check triggers with their thresholds (5 vs 4 new rules, memory index near the limit,
rebuild-ahead, a finding back a third time), "not available" reported once on an old core,
and the mapping of machine-check output into findings.
"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PREP = str(Path(__file__).resolve().parent / "brain-scan-prep.py")
fails = 0


def check(cond, name):
    global fails
    print(("  OK   " if cond else "  FAIL ") + name)
    if not cond:
        fails += 1


def write(p, text):
    p = Path(p)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text, encoding="utf-8")


def report(repo, date, keys):
    """keys: [(key, exit)] -> a report with a finding index."""
    lines = [f"# Brain-Scan Report — {date}", "", "## Finding index", ""]
    lines += [f"- key: {k} | severity: P2 | exit: {e} | title: finding {k}" for k, e in keys]
    write(Path(repo) / f"docs/research/brain-scan/scan-{date}.md", "\n".join(lines) + "\n")


def orders(repo, body):
    write(Path(repo) / "docs/maintenance/brain-scan-auftraege.md",
          "# Orders\n\n## Open (ordered)\n\n## Proposed (derived)\n\n" + body + "\n## Done\n\n")


def run(repo, *extra, core=None, mem=None):
    out = Path(repo) / "_out"
    args = [sys.executable, PREP, "--repo", str(repo), "--out", str(out), "--today", "2026-10-09",
            "--memory-dir", str(mem or Path(repo) / "_mem")]
    if core:
        args += ["--core", str(core)]
    p = subprocess.run(args + list(extra), capture_output=True, text=True, encoding="utf-8")
    last = p.stdout.strip().splitlines()[-1] if p.stdout.strip() else "{}"
    summ = json.loads(last).get("brain_scan_prep", {})
    rc = json.loads((out / "return-channel.json").read_text(encoding="utf-8"))
    mach = json.loads((out / "scan-machine.json").read_text(encoding="utf-8"))
    head = (out / "report-machine.md").read_text(encoding="utf-8")
    return p.returncode, summ, rc, mach, head


def state(rc, key):
    return {r["key"]: r["state"] for r in rc["earlier"]}.get(key)


def deep(summ, check_name):
    return [l for l in summ.get("deep_check", []) if l.startswith(f"deep check suggested: {check_name} — ")]


with tempfile.TemporaryDirectory() as d:
    # ── return channel ──────────────────────────────────────────────────────
    r = Path(d) / "rc"
    report(r, "2026-10-01", [("gone", "ai-does-it"), ("tracked", "ai-does-it"), ("fixed", "ai-does-it"),
                             ("dropme", "drop"), ("settled", "operator-decision"), ("already", "done-already")])
    report(r, "2026-10-09", [("gone", "ai-does-it")])  # today's own report: never "previous"
    orders(r, "- [ ] **tracked**\n  id: tracked\n\n- [x] **fixed**\n  id: fixed\n  check: test -f x\n\n"
              "- [ ] **settled**\n  id: settled\n  decided 2026-10-05: accepted as is\n")
    code, summ, rc, mach, head = run(r, "--skip-machine")
    check(code == 0, "exit 0")
    check(rc["previous_report"].endswith("scan-2026-10-01.md"), "today's own report is not the previous one")
    check(state(rc, "gone") == "vanished", "a finding in the report and nowhere else is VANISHED")
    check(state(rc, "tracked") == "still-open", "a finding with an open order entry is still-open, not vanished")
    check(state(rc, "fixed") == "done", "a checked order entry is done")
    check(state(rc, "already") == "done", "exit done-already is done")
    check(state(rc, "dropme") == "dropped", "exit drop is dropped")
    check(state(rc, "settled") == "decided", "a decided marker on the entry is decided")
    check(summ.get("states", {}).get("vanished") == 1, "summary counts the vanished one")
    check("vanished: `gone`" in head, "report head lists the vanished finding")

    # instance marker data (other languages): a German drop marker
    write(r / ".claude/rules/brain-scan-prep.json", json.dumps({"dropped": [r"\bgestrichen\b"]}))
    orders(r, "- [ ] **tracked**\n  id: tracked\n  gestrichen 2026-10-06\n")
    _, _, rc, _, _ = run(r, "--skip-machine")
    check(state(rc, "tracked") == "dropped", "an instance marker (data, not code) marks dropped")

    # the field form: id inside the entry line, not on a line of its own
    orders(r, "- [ ] **tracked** - text | id: tracked | class: todo | origin: operator\n\n"
              "- [x] **fixed** - text | id: fixed | class: todo\n  check: test -f x\n\n"
              "- [ ] **valid** - a word ending in id: notakey\n")
    _, _, rc, _, _ = run(r, "--skip-machine")
    check(state(rc, "tracked") == "still-open", "an id mid-line (field form) is found, not vanished")
    check(state(rc, "fixed") == "done", "a checked entry with a mid-line id is done")
    check(state(rc, "gone") == "vanished", "a word ending in 'id:' is no id")

    # legacy report without index
    lg = Path(d) / "legacy"
    write(lg / "docs/research/brain-scan/scan-2026-10-01.md", "# old\n\n1. **[P1] something**\n")
    _, summ, rc, _, head = run(lg, "--skip-machine")
    check(rc["previous_has_index"] is False and rc["earlier"] == [], "a legacy report without index yields no rows")
    check("has no finding index" in head, "legacy report says once that tracing starts now")

    # ── third recurrence -> decision ────────────────────────────────────────
    t = Path(d) / "third"
    report(t, "2026-09-24", [("again", "ai-does-it")])
    report(t, "2026-10-01", [("again", "ai-does-it"), ("once", "ai-does-it")])
    orders(t, "- [ ] **again**\n  id: again\n\n- [ ] **once**\n  id: once\n")
    _, summ, rc, _, _ = run(t, "--skip-machine")
    check("again" in summ.get("decision_due", []), "seen in two earlier reports, unfixed: decision-due (this run = third time)")
    check("once" not in summ.get("decision_due", []), "seen once: not decision-due")
    check(not deep(summ, "coherence-scan"), "two appearances do not yet suggest a deep check")
    report(t, "2026-10-05", [("again", "ai-does-it")])
    _, summ, _, _, _ = run(t, "--skip-machine")
    check(any("came back a third time" in l for l in deep(summ, "coherence-scan")),
          "three appearances without a fix suggest a coherence-scan")
    # 2026-11-02 (audit-audit): a tick without a check line is a claim — the recurrer stays a decision
    orders(t, "- [x] **again**\n  id: again\n")
    _, summ, rc2, _, _ = run(t, "--skip-machine")
    check("again" in summ.get("decision_due", []) and state(rc2, "again") == "done-unproven",
          "a recurrer ticked without a check stays decision-due (done-unproven)")
    orders(t, "- [x] **again**\n  id: again\n  check: test -f fixed-file\n")
    _, summ, _, _, _ = run(t, "--skip-machine")
    check("again" not in summ.get("decision_due", []), "a fixed recurrer with its check is no decision")

    # ── deep check: new dated rules, 5 fires, 4 stays silent ────────────────
    for n, expect in ((5, True), (4, False)):
        c = Path(d) / f"rules{n}"
        write(c / "docs/research/coherence-scan/register-2026-09-18.md", "# register\n")
        write(c / "CLAUDE.md", "- old rule (2026-09-01)\n")
        write(c / ".claude/rules/feedback.md",
              "".join(f"- rule {i} (operator 2026-10-0{i + 1})\n" for i in range(n)) + "- older (2026-09-10)\n")
        _, summ, _, _, head = run(c, "--skip-machine")
        got = deep(summ, "coherence-scan")
        check(bool(got) == expect, f"{n} new dated rules: deep-check line {'present' if expect else 'absent'}")
        if expect:
            check("~2.6M tokens per run" in got[0] and "(2026-09-18)" in got[0], "the line names why and the measured price")
            check(got[0] in head, "the line reaches the report head verbatim")

    # 2026-11-02 (operator decision): under 14 days the trigger suggests the PARTIAL run, never a full one
    import datetime as _dt
    recent = (_dt.date.today() - _dt.timedelta(days=3)).isoformat()
    p = Path(d) / "partial"
    write(p / f"docs/research/coherence-scan/register-{recent}.md", "# register\n")
    write(p / ".claude/rules/feedback.md", "".join(f"- rule {i} (operator {_dt.date.today().isoformat()})\n" for i in range(6)))
    _, summ, _, _, _ = run(p, "--skip-machine")
    lines = [l for l in summ.get("deep_check", []) if "coherence-scan" in l]
    check(len(lines) == 1 and "coherence-scan PARTIAL" in lines[0] and f'since: "{recent}"' in lines[0],
          "a coherence trigger 3 days after the last register suggests the partial run")

    # a register in the pre-rename folder kohaerenz-scan/ counts as the last register
    k = Path(d) / "legacy-register"
    write(k / "docs/research/kohaerenz-scan/register-2026-09-18.md", "# register\n")
    write(k / ".claude/rules/feedback.md",
          "".join(f"- rule {i} (operator 2026-10-0{i + 1})\n" for i in range(5)) + "- older (2026-09-10)\n")
    _, summ, _, _, _ = run(k, "--skip-machine")
    got = deep(summ, "coherence-scan")
    check(bool(got) and "(2026-09-18)" in got[0] and "5 new dated" in got[0],
          "a register under kohaerenz-scan/ is found: counts only the 5 newer lines, names its date")

    # memory index near the limit
    m = Path(d) / "mem"
    write(m / "_mem/MEMORY.md", "- x\n" * 185)
    _, summ, _, _, _ = run(m, "--skip-machine")
    check(bool(deep(summ, "memory-dream")), "memory index at 185/200 lines suggests memory-dream")
    write(m / "_mem/MEMORY.md", "- x\n" * 100)
    _, summ, _, _, _ = run(m, "--skip-machine")
    check(not deep(summ, "memory-dream"), "memory index at 100/200 lines stays silent")

    # rebuild ahead
    b = Path(d) / "rebuild"
    orders(b, "- [ ] **split the core** rebuild-ahead\n  id: split\n")
    _, summ, _, _, _ = run(b, "--skip-machine")
    check(bool(deep(summ, "full-audit")), "an open rebuild-ahead entry suggests full-audit")
    orders(b, "- [x] **split the core** rebuild-ahead\n  id: split\n")
    _, summ, _, _, _ = run(b, "--skip-machine")
    check(not deep(summ, "full-audit"), "a finished rebuild stays silent")

    # ── machine checks ──────────────────────────────────────────────────────
    old = Path(d) / "oldcore"
    (old / "scripts").mkdir(parents=True)
    _, summ, _, mach, _ = run(b, core=old)
    na = [f for f in mach["findings"] if f["title"].startswith("not available in this core checkout")]
    check(len(na) == 1 and all(n in na[0]["title"] for n in ("local-machinery.py", "commitments.py", "carrier-audit.py", "brain-selftest.sh")),
          "an old core: ONE 'not available' line naming the missing scripts")

    stub = Path(d) / "stubcore"
    write(stub / "scripts/local-machinery.py",
          "print('!! shadow: scripts/x.py has the name of a core script')\nprint('local machinery summary: shadow=1')\n")
    write(stub / "scripts/commitments.py",
          "print('loose commitment: from now on I do X')\nprint('commitments summary: found=1 carried=0 loose=1')\n")
    write(stub / "scripts/carrier-audit.py",
          "print('lesson without carrier: 2026-10-25 - a correction without a mechanism')\n"
          "print('lesson-carriers summary: entries=1 carried=0 loose=1')\n")
    write(stub / "scripts/state-prose-lint.py",
          "print('state in prose: .claude/rules/x.md:3 says until 2026-01-01, which has passed')\n"
          "print('state-prose summary: lines=1 expired=1 drift=0')\n")
    write(stub / "scripts/dead-carriers.py",
          "print('dead carrier: CLAUDE.md:4 names scripts/gone.sh')\n"
          "print('dead-carriers summary: 3 named, 1 missing')\n")
    write(stub / "scripts/fork-drift.py",
          "print('!! fork pal/core branch fix/lost (no PR, last commit 2026-09-01): 1 commit(s) not in the core')\n"
          "print('fork drift summary: 1 fork(s) of org/core, 1 finding(s)')\n")
    write(stub / "scripts/decision-review.py",
          "print('decision-review: 3 session(s) in 7 day(s), 1.0 MB read in 0.1 s')\n"
          "print('  asked the human 4 time(s) (1.33 per session): needed 3, needless 1; needless referral 0')\n"
          "print('candidates (a hint, not a verdict; confirm or reject in the brain-scan):')\n"
          "print('  ab12cd34 unneeded  s1:5  Shall I commit?')\n"
          "print(\"PROPOSAL: add a line for 'git push' to the operator-only list (confirmed: a, b)\")\n")
    write(stub / "scripts/recorder-report.py",
          "print('!! PREMISE: 3 entries in 14 days, 2 session(s), 3 would have blocked - decide: block, keep recording, or unwire')\n"
          "print('recorder report summary: 1 recorder(s), 1 with a decision due')\n")
    write(stub / "scripts/brain-selftest.sh", "echo '  !!  fixture x failed'\necho 'SELF-TEST: FAILURE'\nexit 1\n")
    # 2026-11-02 (audit-audit): the root-cause review count runs in the scan and names the review as due.
    write(stub / "helpers/root-cause-gate.cjs",
          "console.log('transcripts 9 · operator turns 90 · corrections 3 · reply named a cause 1 (33 %) · a mechanism "
          "file written within 5 turns 1 (33 %) · turns naming a cause 20, without a mechanism write in the same turn 4 (20 %)')\n")
    write(stub / "scripts/effect-check.sh", "echo 'ROT  E3  Hook Targets — 1 missing'\necho 'OK   E1  Style — ok'\n"
                                            "echo 'WARN E6  Loose Commitments — 1'\nexit 1\n")
    write(stub / "scripts/invariant-check.py", "import sys\nprint('  !!  C-1\\n      NEW site: a.sh (2 hits)')\n"
                                               "print('      -> MECHANISM due (>=3 sites or repeat after a fix)')\nsys.exit(1)\n")
    write(b / "docs/maintenance/invariants.md", "root: .\n")
    # 2026-11-02 (audit-audit): a log no second file names is a finding; one a reader names, or a recorder's, is not.
    write(b / ".claude-state/orphan-gate.jsonl", '{"at": "x"}\n')
    write(b / ".claude-state/read-gate.jsonl", '{"at": "x"}\n')
    write(b / "scripts/read-gate-writer.cjs", "// writes read-gate.jsonl\n")
    write(b / "scripts/read-gate-reader.py", "# reads read-gate.jsonl\n")
    write(b / ".claude-state/some-gate.runs.jsonl", '{"at": "x"}\n')   # a run trace: read by a built name
    write(b / ".claude-state/gone-gate.jsonl", '{"at": "x"}\n')
    os.utime(b / ".claude-state/gone-gate.jsonl", (time.time() - 8 * 86400,) * 2)
    _, summ, _, mach, _ = run(b, core=stub)
    T = {f["title"]: f["severity"] for f in mach["findings"]}
    check(any(t.startswith("log without a reader: .claude-state/orphan-gate.jsonl") for t in T),
          "a log nobody but its writer names is a finding")
    check(not any("read-gate.jsonl" in t for t in T), "a log with a second file naming it is read")
    check(not any("some-gate.runs.jsonl" in t for t in T), "a run trace has its reader")
    check(any("nobody has written for 7 days" in t and "gone-gate.jsonl" in t for t, v in T.items() if v == "INFO")
          and not any("log without a reader: .claude-state/gone-gate" in t for t in T), "a leftover is counted, not asked about")
    has = lambda sev, part: any(s == sev and part in t for t, s in T.items())
    check(has("P1", "local-machinery: !! shadow"), "a loud local-machinery line is a P1 finding")
    check(has("P2", "commitments: loose commitment"), "a loose commitment is a P2 finding")
    check(has("P2", "lesson-carriers: lesson without carrier"), "a lesson without a carrier is a P2 finding")
    check(has("P2", "state-prose: state in prose:"), "an expired state in rule prose is a P2 finding")
    check(has("P1", "brain-selftest failed: !!  fixture x failed"), "a failing self-test is P1 with its line")
    check(has("P1", "effect-check E3") and has("OK", "effect-check E1"), "effect-check ROT -> P1, OK lines summarised")
    check(not any("E6" in t for t in T), "effect-check E6 is not doubled when commitments ran directly")
    check(has("P1", "invariant register drift") and has("P2", "MECHANISM due"), "register drift P1, mechanism due P2")
    check(has("P2", "fork-drift: !! fork pal/core branch fix/lost"), "unlanded fork work is a P2 finding")
    check(has("INFO", "needless 1") and has("INFO", "1 candidate(s)"), "decision-review: numbers and candidates are INFO")
    check(has("P2", "decision-review: add a line for 'git push'"), "decision-review: a proposal is a P2 finding")
    check(has("P2", "recorder-report: !! PREMISE"), "a recorder with would-block entries is a P2 decision")
    check(has("P2", "dead-carriers: dead carrier: CLAUDE.md:4 names scripts/gone.sh"), "a dead carrier is a P2 finding")
    check(has("P2", "root-cause review due: 3 correction(s) since the last scan, 2 without a cause in the reply, 4 turn(s)"),
          "the root-cause review is named due with its counts")
    check(not any(t.startswith("not available") for t in T), "a complete core reports nothing as unavailable")
    check(summ.get("machine_p1") == sum(1 for s in T.values() if s == "P1"), "summary P1 count = file P1 count")

    crashcore = Path(d) / "crashcore"
    write(crashcore / "scripts/brain-selftest.sh", "echo 'bash: line 3: unbound variable'\nexit 2\n")
    _, _, _, mach, _ = run(b, core=crashcore)
    check(any("brain-selftest.sh did not complete (rc=2)" in f["title"] for f in mach["findings"]),
          "a crashed check reads as a crash, not as a finding about the brain")

    offline = Path(d) / "offlinecore"
    write(offline / "scripts/fork-drift.py",
          "import sys\nprint('fork drift summary: NOT checked - GitHub could not be read')\nsys.exit(2)\n")
    _, _, _, mach, _ = run(b, core=offline)
    fd = [f for f in mach["findings"] if f["title"].startswith("fork-drift")]
    check(len(fd) == 1 and fd[0]["severity"] == "P2" and "NOT checked" in fd[0]["title"]
          and "did not complete" not in fd[0]["title"],
          "fork-drift without GitHub reads as 'not checked', not as a crash and not as 'no drift'")

with tempfile.TemporaryDirectory() as d:
    # ── suppression list (audit-audit 2026-11-10, AA-16): held back with reason + expiry, never silently ─
    s = Path(d) / "supp"
    report(s, "2026-09-20", [("held", "ai-does-it"), ("free", "ai-does-it")])
    report(s, "2026-10-01", [("held", "ai-does-it"), ("free", "ai-does-it")])
    empty_core = Path(d) / "emptycore"
    empty_core.mkdir()
    _, summ, rc, mach, _ = run(s, core=empty_core)
    check("held" in summ.get("decision_due", []) and state(rc, "held") == "vanished",
          "control: without an entry the twice-seen key is decision-due")
    check(any(f["title"].startswith("not available") for f in mach["findings"]),
          "control: without an entry the machine finding stands")

    def supp(entries):
        write(s / ".claude/rules/suppressed-findings.json", json.dumps({"entries": entries}))

    ok = {"reason": "INFO the scan regenerates every run", "expires": "2026-12-31", "by": "operator 2026-10-05"}
    supp([dict(ok, key="held"), dict(ok, pattern="not AVAILABLE in this core")])
    _, summ, rc, mach, head = run(s, core=empty_core)
    check(state(rc, "held") == "suppressed" and "held" not in summ.get("decision_due", []),
          "an earlier key on the list reads suppressed and is no decision")
    check("free" in summ.get("decision_due", []), "a key not on the list stays decision-due")
    check(not any(f["title"].startswith("not available") for f in mach["findings"]) and summ.get("suppressed") == 1,
          "a machine finding matching a pattern is held back and counted")
    check("1 machine finding(s) suppressed, 1 earlier key(s) suppressed (held)" in head,
          "the report head says how many were suppressed")
    act = json.loads((s / "_out/suppressed.json").read_text(encoding="utf-8"))["active"]
    check(len(act) == 2 and summ.get("suppress_active") == 2, "the active list reaches the scan agents' file")

    supp([dict(ok, key="held", expires="2026-10-08"), {"pattern": "not available", "expires": "2026-12-31", "by": "x"},
          dict(ok, key="free", by="")])
    _, summ, rc, mach, _ = run(s, core=empty_core)
    probs = [f["title"] for f in mach["findings"] if f["title"].startswith("suppressed-findings:")]
    check(state(rc, "held") != "suppressed" and "held" in summ.get("decision_due", []),
          "an expired entry suppresses nothing")
    check(any("expired on 2026-10-08" in p for p in probs), "an expired entry is itself a finding")
    check(any("has no reason" in p for p in probs) and any(f["title"].startswith("not available") for f in mach["findings"]),
          "a reason-less entry is a finding and holds nothing back")
    check(any("names no one who decided it" in p for p in probs), "an entry without a decider is a finding")
    check(all(f["severity"] == "P2" for f in mach["findings"] if f["title"].startswith("suppressed-findings:")),
          "entry problems are P2")
    write(s / ".claude/rules/suppressed-findings.json", "{broken")
    _, _, _, mach, _ = run(s, core=empty_core)
    check(any("unreadable" in f["title"] for f in mach["findings"]), "a broken list is reported, not ignored")

    # ── price from this machine's run records (AA-8) ─────────────────────────
    c = Path(d) / "price"
    write(c / "docs/research/coherence-scan/register-2026-09-18.md", "# register\n")
    write(c / ".claude/rules/feedback.md", "".join(f"- rule {i} (operator 2026-10-0{i + 1})\n" for i in range(5)))
    runs = Path(d) / "runs"
    write(runs / "s1/workflows/wf_x.json", json.dumps(
        {"runId": "wf_x", "workflowName": "coherence-scan", "status": "completed",
         "timestamp": "2026-10-05T10:00:00Z", "totalTokens": 4000000}))
    _, summ, _, _, _ = run(c, "--skip-machine", "--runs-dir", str(runs))
    got = deep(summ, "coherence-scan")
    check(bool(got) and "~4.0M tokens per run, median of 1 run(s) on this machine" in got[0],
          "the deep-check price is the median of the local run records")
    check(bool(got) and "(brain-scan ~1.5M tokens)" in got[0], "a workflow without a record keeps the fallback")

    # ── new holds without class/level/replaces are counted (AA-31) ───────────
    import importlib.util
    spec = importlib.util.spec_from_file_location("bsp", PREP)
    bsp = importlib.util.module_from_spec(spec)
    sys.path.insert(0, str(Path(PREP).parent))
    spec.loader.exec_module(bsp)
    h = Path(d) / "holds"
    h.mkdir()
    genv = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t",
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}

    def commit(day, checks):
        write(h / ".claude/rules/stop-checks.json", json.dumps({"checks": checks}))
        e = {**genv, "GIT_AUTHOR_DATE": f"{day}T12:00:00", "GIT_COMMITTER_DATE": f"{day}T12:00:00"}
        subprocess.run(["git", "init", "-q"], cwd=h, env=e)
        subprocess.run(["git", "add", "-A"], cwd=h, env=e)
        subprocess.run(["git", "commit", "-q", "-m", day], cwd=h, env=e)
    full = {"class": "U", "level": "hold", "replaces": "nothing"}
    commit("2026-09-01", [{"label": "OLD", "marker": "OLD-G", "mode": "block"}, {"label": "REC", "marker": "REC-G", "mode": "record"}])
    commit("2026-10-05", [{"label": "OLD", "marker": "OLD-G", "mode": "block"}, {"label": "REC", "marker": "REC-G", "mode": "block"},
                          {"label": "NEWBARE", "marker": "NB", "mode": "block"},
                          {"label": "NEWFULL", "marker": "NF", "mode": "block", "hold": full},
                          {"label": "NEWREC", "marker": "NR", "mode": "record"}])
    got = bsp.new_holds(h, "2026-10-01")
    check(len(got) == 1 and "2 of 3" in got[0]["title"] and "NEWBARE" in got[0]["title"] and "REC," in got[0]["title"] + ",",
          "a Stop check that blocks since the last scan and names no class/level/replaces is counted")
    check("NEWFULL" not in got[0]["title"].split(":", 1)[1].split(" - ")[0] and "OLD" not in got[0]["title"].split(":", 1)[1].split(" - ")[0],
          "a row with the hold object and a check that already blocked stay silent")
    check(bsp.new_holds(h, "2026-10-06") == [], "nothing new since a later scan is silent")
    commit("2026-10-10", [{"label": "OLD", "marker": "OLD-G", "mode": "block"}, {"label": "REC", "marker": "REC-G", "mode": "block"},
                          {"label": "NEWBARE", "marker": "NB", "mode": "block"},
                          {"label": "NEWFULL", "marker": "NF", "mode": "block", "hold": full},
                          {"label": "NEWREC", "marker": "NR", "mode": "record"},
                          {"label": "NOMODE", "marker": "NM"},
                          {"cmd": "scripts/hooks/anon-gate.cjs", "mode": "block"}])
    try:
        got = bsp.new_holds(h, "2026-10-06")
    except Exception as e:  # CHECK-OK: the crash itself is the red case, reported as a failed check
        got = [{"title": f"raised {type(e).__name__}: {e}"}]
    check(len(got) == 1 and "NOMODE" in got[0]["title"],
          "a row without mode blocks in the dispatcher and is counted like a block row")
    check(len(got) == 1 and "scripts/hooks/anon-gate.cjs" in got[0]["title"] and "2 of 2" in got[0]["title"],
          "a block row without label and marker is named by its cmd and stops nothing")
    # a row with no label, marker or cmd cannot run in the dispatcher: dropped, never keyed by its position
    # (review of #1078: a row inserted before two bare rows made one look new as `row 5`)
    base = [{"label": "OLD", "marker": "OLD-G", "mode": "block"}, {"mode": "block"}, {"mode": "block"}]
    commit("2026-10-15", base)
    commit("2026-10-20", [base[0], {"label": "LATEREC", "marker": "LR", "mode": "record"}] + base[1:])
    got = bsp.new_holds(h, "2026-10-16")
    check(got == [], "a row inserted before bare rows makes none of them look new")
    commit("2026-10-25", base + [{"mode": "block"}, {"mode": None}])
    got = bsp.new_holds(h, "2026-10-21")
    check(got == [], "a new row with no label, marker or cmd is not counted")

    # review of #1087: the model-fit record is read by the scan, one line
    mf = Path(d) / "mf"
    (mf / ".claude-state").mkdir(parents=True)
    nowi = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
    rows = [{"at": nowi, "type": "Explore", "model": "haiku", "called": "claude-opus-5-5", "ran": "opus",
             "why": "collecting file names", "flaw": "says haiku"},
            {"at": nowi, "type": "Explore", "model": "haiku", "called": "haiku", "ran": "haiku", "why": "reading the listing"}]
    (mf / ".claude-state" / "agent-spawns.jsonl").write_text("\n".join(json.dumps(r) for r in rows) + "\n", encoding="utf-8")
    got = bsp.model_fit(mf)
    check(len(got) == 1 and got[0]["severity"] == "P2" and "1 spawn(s) over" in got[0]["title"] and "1 with a missing" in got[0]["title"],
          "the scan names spawns over their class and with a flawed Model line, one line")
    (mf / ".claude-state" / "agent-spawns.jsonl").write_text(json.dumps(rows[1]) + "\n", encoding="utf-8")
    got = bsp.model_fit(mf)
    check(len(got) == 1 and got[0]["severity"] == "INFO", "control: fitting spawns only give a note")
    check(bsp.model_fit(Path(d) / "nothing-here") == [], "no record: no line")

    # 2026-12-22: sections an instance added (7c, 7d) were skipped without a word
    wf = "// SECTION_EXECUTORS: 0=machine 7=sota 8=shared-memory\n"
    cl = ("## 0. State\n## 5b. Shared memory (repo)\n## 7. SOTA\n## 7b. Invariant register\n"
          "## 7c. Case register\n## 12. Own section\n## Deep check\n")
    check(bsp.extra_sections(cl, wf) == ["7c. Case register", "12. Own section"],
          "sections without an executor are named; numbered, titled and unnumbered ones that have one are not")
    check(bsp.extra_sections("## 7. SOTA\n", wf) == [], "control: a checklist with the core's sections names none")
    check(len(bsp.extra_sections("## 7. SOTA\n", "no executor line")) == 1, "an unreadable executor list covers nothing")

print(f"brain-scan-prep-test: {'all checks passed' if not fails else f'{fails} FAILED'}")
sys.exit(1 if fails else 0)
