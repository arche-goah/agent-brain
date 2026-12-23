#!/usr/bin/env python3
"""Fixtures for recorder-report.py, both directions.

  1. a would-block entry inside the window -> `!!` line, decision due
  2. entries outside the window or not blocking -> plain line, nothing due
  3. a gate with its own log (promise-gate shape) -> that log is counted, rotated half included
  4. a recorder whose log never came into being -> "no log yet", never a crash

Usage: python3 scripts/recorder-report-test.py   (exit 0 = all fixtures pass)
"""
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):
    pass

REPORT = Path(__file__).resolve().parent / "recorder-report.py"
HELPERS = Path(__file__).resolve().parent.parent / "helpers"
fails = []


def ok(n, cond, detail=""):
    print(f"  {'ok  ' if cond else 'FAIL'}  {n}{'' if cond else ': ' + detail}")
    if not cond:
        fails.append(n)


def line_in(out, label):
    return next((l for l in out.splitlines() if label in l), "")


def jl(rows):
    return "".join(json.dumps(r) + "\n" for r in rows)


print("recorder-report")
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    (root / ".claude/rules").mkdir(parents=True)
    (root / ".claude-state").mkdir()
    (root / "core/helpers").mkdir(parents=True)
    # The report asks the brain's consumed dispatcher which checks run (`--list`); the fixture brain
    # consumes the one under test, which reads the template of ITS checkout (root/core/templates).
    for helper in ("stop-dispatcher.cjs", "turn-kind.cjs", "hook-exit.cjs"):
        shutil.copy(HELPERS / helper, root / "core/helpers" / helper)
    (root / "core/helpers/own.cjs").write_text("path.join(dir, 'own-log.jsonl')\n", encoding="utf-8")
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps({"checks": [
        {"label": "DUE", "marker": "DUE-GATE", "cmd": "core/helpers/due.cjs", "mode": "record"},
        {"label": "CALM", "marker": "CALM-GATE", "cmd": "core/helpers/calm.cjs", "mode": "record"},
        {"label": "OWN", "marker": "OWN-GATE", "cmd": "core/helpers/own.cjs", "mode": "record"},
        {"label": "NEVER", "marker": "NEVER-GATE", "cmd": "core/helpers/never.cjs", "mode": "record"},
        {"label": "BLOCKER", "marker": "B-GATE", "cmd": "core/helpers/b.cjs", "mode": "block"},
    ]}), encoding="utf-8")
    st = root / ".claude-state"
    (st / "due-gate.jsonl").write_text(jl([
        {"at": "2026-10-20T10:00:00Z", "session": "a", "would_block": True},
        {"at": "2026-10-21T10:00:00Z", "session": "b", "would_block": False}]), encoding="utf-8")
    (st / "calm-gate.jsonl").write_text(jl([
        {"at": "2026-09-01T10:00:00Z", "session": "a", "would_block": True},
        {"at": "2026-10-21T10:00:00Z", "session": "a", "would_block": False}]), encoding="utf-8")
    (st / "own-log.1.jsonl").write_text(jl([{"ts": "2026-10-19T10:00:00Z", "would_block": False}]), encoding="utf-8")
    (st / "own-log.jsonl").write_text(jl([{"ts": "2026-10-22T10:00:00Z", "would_block": False}]), encoding="utf-8")
    # 2026-11-02 (promise shape): the gate's own log AND the dispatcher's marker log both exist; the blocks
    # stand only in the marker log — read both, never one instead of the other.
    (st / "own-gate.jsonl").write_text(jl([{"at": "2026-10-22T11:00:00Z", "session": "c", "would_block": True}]),
                                       encoding="utf-8")
    # 2026-11-02 (time-gate shape): entries without a would_block field — no countable zero.
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps({"checks": json.loads(
        (root / ".claude/rules/stop-checks.json").read_text(encoding="utf-8"))["checks"] + [
        {"label": "NOFIELD", "marker": "NOFIELD-GATE", "cmd": "core/helpers/nofield.cjs", "mode": "record"},
        {"label": "PURELOG", "marker": "PURELOG", "cmd": "core/helpers/purelog.cjs", "mode": "record",
         "counts_blocks": False}]}),
        encoding="utf-8")
    (st / "nofield-gate.jsonl").write_text(jl([{"at": "2026-10-22T10:00:00Z", "session": "a", "anchored": False}]),
                                           encoding="utf-8")
    # a pure log (mode-log shape) declares counts_blocks:false — a plain line, no decision due
    (st / "purelog.jsonl").write_text(jl([{"at": "2026-10-22T10:00:00Z", "session": "a", "mode": "interactive"}]),
                                      encoding="utf-8")
    res = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14",
                          "--today", "2026-10-23"], capture_output=True, text=True, encoding="utf-8")
    out = res.stdout
    line = lambda label: next((l for l in out.splitlines() if f"{label}" in l), "")  # noqa: E731
    ok("exit 0", res.returncode == 0, res.stderr.strip()[:200])
    ok("a would-block entry in the window is a decision due",
       line("DUE:").startswith("!! ") and "2 entries" in line("DUE:") and "1 would have blocked" in line("DUE:"),
       line("DUE:"))
    ok("an entry outside the window is not counted, nothing due",
       not line("CALM:").startswith("!!") and "1 entry" in line("CALM:") and "0 would have blocked" in line("CALM:"),
       line("CALM:"))
    ok("a gate's own log AND the marker log are read, rotated half included",
       "own-log.jsonl" in line("OWN") and "own-gate.jsonl" in line("OWN") and "3 entries" in line("OWN")
       and "1 would have blocked" in line("OWN") and line("OWN").startswith("!! "), line("OWN"))
    ok("a log without a would_block field is not a zero",
       line("NOFIELD").startswith("!! ") and "NOT countable" in line("NOFIELD")
       and "would have blocked" not in line("NOFIELD"), line("NOFIELD"))
    ok("a pure log with counts_blocks:false is no decision",
       not line("PURELOG").startswith("!!") and "blocks nothing by design" in line("PURELOG"), line("PURELOG"))
    ok("a log that never came into being says so", "no log yet" in line("NEVER:"), line("NEVER:"))
    ok("a blocking check is no recorder", "BLOCKER" not in out, out)
    ok("summary counts recorders and due ones",
       "recorder report summary: 6 recorder(s), 3 with a decision due" in out, str(out.splitlines()[-1:]))

    # 2026-11-10 (Windows instance): the template's required recorders run without a line in the instance
    # file — the report counts them too; one the instance switches off with a reason stays out.
    (root / "core/templates/rules-instance").mkdir(parents=True)
    (root / "core/templates/rules-instance/stop-checks.json").write_text(json.dumps({"checks": [
        {"label": "REQ", "marker": "REQ-GATE", "cmd": "core/helpers/req.cjs", "mode": "record", "required": True},
        {"label": "OFF", "marker": "OFF-GATE", "cmd": "core/helpers/off.cjs", "mode": "record", "required": True},
        {"label": "OPT", "marker": "OPT-GATE", "cmd": "core/helpers/opt.cjs", "mode": "record"}]}), encoding="utf-8")
    cfg = json.loads((root / ".claude/rules/stop-checks.json").read_text(encoding="utf-8"))
    cfg["disabled"] = {"OFF-GATE": "switched off on purpose"}
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps(cfg), encoding="utf-8")
    (st / "req-gate.jsonl").write_text(jl([{"at": "2026-10-22T10:00:00Z", "session": "a", "would_block": True}]),
                                       encoding="utf-8")
    out = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14",
                          "--today", "2026-10-23"], capture_output=True, text=True, encoding="utf-8").stdout
    ok("a required template recorder is counted", line_in(out, "REQ:").startswith("!! "), line_in(out, "REQ:"))
    ok("a required recorder disabled with a reason and an optional one stay out",
       "OFF" not in out and "OPT" not in out, out)

    # 2026-11-14 (content review of the fix above): ONE source for "which checks run". The set the
    # report counts equals the record-mode checks of the dispatcher's own `--list` - no second merge.
    lst = subprocess.run(["node", str(root / "core/helpers/stop-dispatcher.cjs"), "--list"],
                         capture_output=True, text=True, encoding="utf-8", stdin=subprocess.DEVNULL,
                         env=dict(os.environ, CLAUDE_PROJECT_DIR=str(root))).stdout
    listed = {c.get("label") for c in json.loads(lst or '{"checks": []}')["checks"] if c.get("mode") == "record"}
    reported = {l.strip().lstrip("! ").split(":")[0].split(" (logs")[0] for l in out.splitlines()
                if l.strip() and not l.startswith("recorder report summary")}
    ok("the report's recorders are the dispatcher's record-mode checks, no more and no fewer",
       listed and listed == reported, f"dispatcher {sorted(listed)} vs report {sorted(reported)}")
    # A rule only the dispatcher knows reaches the report: here a required template check that the
    # instance file lists under ANOTHER mode stays the instance's (block), never doubled as a recorder.
    cfg["checks"].append({"label": "REQ", "marker": "REQ-GATE", "cmd": "core/helpers/req.cjs", "mode": "block"})
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps(cfg), encoding="utf-8")
    out = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14",
                          "--today", "2026-10-23"], capture_output=True, text=True, encoding="utf-8").stdout
    ok("an instance line wins over the template's required one (the dispatcher's rule)",
       "REQ:" not in out and "6 recorder(s)" in out, out)
    # No quiet zero: a dispatcher that cannot name its list (one from before `--list`) is said, loudly.
    (root / "core/helpers/stop-dispatcher.cjs").write_text("process.exit(0);\n", encoding="utf-8")
    res = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14",
                          "--today", "2026-10-23"], capture_output=True, text=True, encoding="utf-8")
    ok("a dispatcher without a list: NOT countable, never '0 recorder(s)'",
       res.returncode == 0 and line_in(res.stdout, "recorder report:").startswith("!! ")
       and "NOT countable" in res.stdout and "0 recorder(s)" not in res.stdout, res.stdout)

# Windows review of #693 (2026-11-26): the dispatcher touches the log on every clean run, so the mtime is the
# last run. A log touched today and one last touched in 2020 must not print the same line.
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    (root / ".claude/rules").mkdir(parents=True)
    (root / ".claude-state").mkdir()
    (root / "core/helpers").mkdir(parents=True)
    for helper in ("stop-dispatcher.cjs", "turn-kind.cjs", "hook-exit.cjs"):
        shutil.copy(HELPERS / helper, root / "core/helpers" / helper)
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps({"checks": [
        {"label": "FRESH", "marker": "FRESH-GATE", "cmd": "core/helpers/fresh.cjs", "mode": "record"},
        {"label": "STALE", "marker": "STALE-GATE", "cmd": "core/helpers/stale.cjs", "mode": "record"},
        {"label": "NEVER", "marker": "NEVER-GATE", "cmd": "core/helpers/never.cjs", "mode": "record"},
    ]}), encoding="utf-8")
    st = root / ".claude-state"
    (st / "fresh-gate.jsonl").write_text("", encoding="utf-8")
    (st / "stale-gate.jsonl").write_text("", encoding="utf-8")
    old = 1577836800  # 2020-01-01T00:00:00Z
    os.utime(st / "stale-gate.jsonl", (old, old))
    today = datetime.date.today().isoformat()
    out = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14", "--today", today],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("an empty log written today: 0 entries, its last run named, nothing due",
       not line_in(out, "FRESH:").startswith("!!") and "0 entries" in line_in(out, "FRESH:")
       and f"last run {today}" in line_in(out, "FRESH:"), line_in(out, "FRESH:"))
    ok("a log last written before the window is a decision due, with its date",
       line_in(out, "STALE:").startswith("!! ") and "last written 2020-01-0" in line_in(out, "STALE:"),
       line_in(out, "STALE:"))
    ok("no log says the recorder never ran clean, not 'never fired'",
       "never ran clean" in line_in(out, "NEVER:") and "never fired" not in out, line_in(out, "NEVER:"))
    ok("summary counts the stale log as due", "3 recorder(s), 1 with a decision due" in out, out)

# 2026-12-05 (operator decision 2026-12-04, macOS instance): a decision on record silences the report until its
# date; past the date it is due again. Both directions, and a decision without a date counts as none.
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    (root / ".claude/rules").mkdir(parents=True)
    (root / ".claude-state").mkdir()
    (root / "core/helpers").mkdir(parents=True)
    for helper in ("stop-dispatcher.cjs", "turn-kind.cjs", "hook-exit.cjs"):
        shutil.copy(HELPERS / helper, root / "core/helpers" / helper)
    dec = {"on": "2026-12-04", "state": "keep recording", "until": "2026-12-31", "why": "sample 1 of 8"}
    (root / ".claude/rules/stop-checks.json").write_text(json.dumps({"checks": [
        {"label": "KEPT", "marker": "KEPT-GATE", "cmd": "core/helpers/k.cjs", "mode": "record", "decided": dec},
        {"label": "LAPSED", "marker": "LAPSED-GATE", "cmd": "core/helpers/l.cjs", "mode": "record",
         "decided": dict(dec, until="2026-12-10")},
        {"label": "NODATE", "marker": "NODATE-GATE", "cmd": "core/helpers/n.cjs", "mode": "record",
         "decided": {"on": "2026-12-04", "state": "keep recording"}},
        {"label": "BLIND", "marker": "BLIND-GATE", "cmd": "core/helpers/b.cjs", "mode": "record", "decided": dec},
        {"label": "BLINDLAPSED", "marker": "BLINDLAPSED-GATE", "cmd": "core/helpers/c.cjs", "mode": "record",
         "decided": dict(dec, until="2026-12-10")},
    ]}), encoding="utf-8")
    st = root / ".claude-state"
    for m in ("kept-gate", "lapsed-gate", "nodate-gate"):
        (st / f"{m}.jsonl").write_text(jl([{"at": "2026-12-14T10:00:00Z", "session": "a", "would_block": True}]),
                                       encoding="utf-8")
    for m in ("blind-gate", "blindlapsed-gate"):   # entries without a would_block field
        (st / f"{m}.jsonl").write_text(jl([{"at": "2026-12-14T10:00:00Z", "session": "a"}]), encoding="utf-8")
    out = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14", "--today", "2026-12-15"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("a decision on record quiets a log without would_block too, and the line still says it cannot count",
       not line_in(out, "BLIND:").startswith("!!") and "NOT countable" in line_in(out, "BLIND:")
       and "next look 2026-12-31" in line_in(out, "BLIND:"), line_in(out, "BLIND:"))
    ok("past its date it is due again", line_in(out, "BLINDLAPSED:").startswith("!! ")
       and "expired 2026-12-10" in line_in(out, "BLINDLAPSED:"), line_in(out, "BLINDLAPSED:"))
    ok("a decision on record before its date: plain line, named, nothing due",
       not line_in(out, "KEPT:").startswith("!!") and "decided 2026-12-04: keep recording, next look 2026-12-31"
       in line_in(out, "KEPT:"), line_in(out, "KEPT:"))
    ok("a decision past its date is due again, with the date",
       line_in(out, "LAPSED:").startswith("!! ") and "expired 2026-12-10: decide again" in line_in(out, "LAPSED:"),
       line_in(out, "LAPSED:"))
    ok("a decision without a date counts as none", line_in(out, "NODATE:").startswith("!! ")
       and "decide: block" in line_in(out, "NODATE:"), line_in(out, "NODATE:"))
    # an `until` that is no YYYY-MM-DD date is no decision, and is said (review of #1258)
    cfg = root / ".claude/rules/stop-checks.json"
    good = cfg.read_text(encoding="utf-8")
    for odd in ("31.12.2026", "2026/12/31", 20271231, "2026-12-31T10:00", "2026-13-45"):
        cfg.write_text(json.dumps({"checks": [
            {"label": lab, "marker": f"{lab}-GATE", "cmd": f"core/helpers/{lab[0].lower()}.cjs", "mode": "record",
             "decided": dict(dec, until=odd)} for lab in ("KEPT", "BLIND")]}), encoding="utf-8")
        res = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14", "--today", "2026-12-15"],
                             capture_output=True, text=True, encoding="utf-8")
        ok(f"until {odd!r} is no decision: both logs are due and the odd date is named",
           res.returncode == 0 and "2 with a decision due" in res.stdout and res.stdout.count("no date as YYYY-MM-DD") == 2,
           res.stdout + res.stderr)
    cfg.write_text(json.dumps({"checks": [{"label": "KEPT", "marker": "KEPT-GATE", "cmd": "core/helpers/k.cjs", "mode": "record",
                                           "decided": {k: v for k, v in dec.items() if k != "on"}}]}), encoding="utf-8")
    res = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14", "--today", "2026-12-15"],
                         capture_output=True, text=True, encoding="utf-8")
    ok("a real until without `on` is named for what is missing, not as an odd date",
       "not when it was taken" in res.stdout and "no date as" not in res.stdout, res.stdout + res.stderr)
    for bad_on, says in (("yesterday", "no day"), ("2027-01-01", "a day after that")):
        cfg.write_text(json.dumps({"checks": [{"label": "KEPT", "marker": "KEPT-GATE", "cmd": "core/helpers/k.cjs",
                                               "mode": "record", "decided": dict(dec, on=bad_on)}]}), encoding="utf-8")
        res = subprocess.run([sys.executable, str(REPORT), "--root", str(root), "--days", "14", "--today", "2026-12-15"],
                             capture_output=True, text=True, encoding="utf-8")
        ok(f"`on` {bad_on!r} is no decision, and the line says why",
           says in res.stdout and "1 with a decision due" in res.stdout, res.stdout + res.stderr)
    cfg.write_text(good, encoding="utf-8")
    ok("summary counts the lapsed and the undated one", "5 recorder(s), 3 with a decision due" in out, out)

if fails:
    print(f"recorder-report-test: {len(fails)} FAILURE(S)")
    sys.exit(1)
print("recorder-report-test: all 30 fixtures passed")
