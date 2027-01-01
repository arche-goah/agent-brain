#!/usr/bin/env python3
"""Fixture test for scripts/start-findings.py — both directions.

The order (operator 2026-11-12, translated): every session-start finding gets a stable id, an owner and a counter;
the start shows one count line, up to three operator items and the loud ones; nothing is lost. Cases: the id holds
across a changed count/date/sha and differs between findings; one count per session (a resume of the same session
adds none); loud after N; closed when a start no longer prints it, reopened when it returns; "handled" holds within
its session and is cleared when the finding is back at a later start; operator owner by pattern, cap of three; the
body keeps the open-items block and the proof lines; BOOTUP_FULL_FINDINGS=1 keeps every line; a hand run (no
session id) writes no state.
Usage: python3 scripts/start-findings-test.py (exit 0 = pass)
"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "start-findings.py"
sys.path.insert(0, str(HERE))
fails = 0


def ok(cond, name):
    global fails
    print(f"  {'OK ' if cond else 'FAIL'} {name}")
    if not cond:
        fails += 1


def run(root, args, body="", env=None):
    e = dict(os.environ)
    e.pop("BOOTUP_FULL_FINDINGS", None)
    e.update(env or {})
    p = subprocess.run([sys.executable, str(SCRIPT), "--root", str(root), *args], input=body,
                       capture_output=True, text=True, encoding="utf-8", env=e)
    return p.returncode, p.stdout


# one local date per session id: s1 and s1b share a day, the others each get their own
DAYS = {"s1": "2026-11-01", "s1b": "2026-11-01", "s2": "2026-11-02", "s3": "2026-11-03", "s4": "2026-11-04",
        "s5": "2026-11-05", "s6": "2026-11-06", "s7": "2026-11-07", "s8": "2026-11-08"}


def record(root, session, body, env=None):
    hi = json.dumps({"session_id": session}) if session else ""
    e = {"START_FINDINGS_TODAY": DAYS.get(session, "2026-11-01")}
    e.update(env or {})
    return run(root, ["record", "--hook-input", hi], body, e)[1]


def state(root):
    p = root / ".claude-state" / "start-findings.json"
    return json.loads(p.read_text(encoding="utf-8")) if p.exists() else None


import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location("sf", SCRIPT)
sf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sf)

# 1 stable id
a = sf.fid("!! hook coverage: 3 rules missing since 2026-11-01 (pin 1a2b3c4d)")
b = sf.fid("!! hook coverage: 12 rules missing since 2026-11-10 (pin 9f8e7d6c)")
c = sf.fid("!! broken skill symlinks: foo")
ok(a == b, "same finding keeps its id across a changed count, date and sha")
ok(a != c, "a different finding gets a different id")
ok(sf.fid("!! skills added to the table") == sf.fid("!! skills added to the table"), "a hex-looking word without a digit stays text")
# a line that ends in a list is keyed by its head: the list may change, the finding stays one
ok(sf.fid("!! ledger: 2 open entries without a check line: a, b") == sf.fid("!! ledger: 2 open entries without a check line: a, c"),
   "a list after the last ': ' that changed keeps the id")
ok(sf.fid("!! PR waiting on you: x | y") == sf.fid("!! PR waiting on you: z"), "a ' | ' list and a single item keep the id")
ok(sf.fid("!! ledger: 24 check(s) refused, not run: a, b") != sf.fid("!! ledger: 2 open entries without a check line: a, b"),
   "two different heads stay two ids")
ok(sf.fid("!! hook coverage: 3 rules missing — fill it") != sf.fid("!! hook coverage: 3 tools missing — fill it"),
   "a tail that is prose, not a list, still counts in the id")

AI1 = "!! hook coverage: 3 rules missing — fill the data file"
OP1 = "!! update available: v2.1.6 — ask the operator, then run brain-update.sh"
BLOCK = "open for us: 0 — ai 0 · human 0 · unclassified 0\n- nothing open (requests, PRs and work ledgers read)"
PROOF = "!! session start took 25 s of its 30 s limit — slowest: x 9 s"


def body(*lines):
    return "git: clean\n" + "\n".join(lines) + "\n" + BLOCK + "\n=== END BOOTUP ==="


with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    (root / ".claude" / "rules").mkdir(parents=True)
    (root / ".claude" / "rules" / "start-findings.json").write_text(json.dumps({"loud_after_days": 3}), encoding="utf-8")

    # 8 hand run: no state
    out = record(root, "", body(AI1))
    ok(state(root) is None, "a hand run (no session id) writes no state")
    ok(out == body(AI1), "a hand run prints every line unchanged")

    out = record(root, "s1", body(AI1 + "\n    detail line", OP1))
    st = state(root)
    k_ai, k_op = sf.fid(AI1), sf.fid(OP1)
    ok(st["findings"][k_ai]["sessions_seen"] == 1, "first start counts 1")
    ok(st["findings"][k_ai]["owner"] == "ai" and st["findings"][k_op]["owner"] == "operator", "owner: ai by default, operator by pattern")
    ok(st["findings"][k_ai]["detail"] == ["detail line"], "the indented sub-line is kept as detail")
    ok("!! session-start findings: 2 " in out, "the brief count line is printed")
    ok(f"[finding|operator] {k_op}" in out, "the operator item is shown")
    ok(AI1 not in out and "detail line" not in out, "an ai finding below the loud mark leaves the body (tracked)")
    ok(BLOCK in out and "=== END BOOTUP ===" in out and "git: clean" in out, "every other line of the body stays")

    record(root, "s1", body(AI1.replace("3", "4"), OP1))
    ok(state(root)["findings"][k_ai]["sessions_seen"] == 1, "a resume of the same session counts nothing")
    record(root, "s1", body(AI1, OP1))  # the mark below is taken on this content (a count is content since the review)

    rc, _ = run(root, ["handled", k_ai, "--how", "filled the data file"])
    ok(rc == 0 and state(root)["findings"][k_ai].get("handled_at"), "handled marks the entry")
    record(root, "s1", body(AI1, OP1))
    ok(state(root)["findings"][k_ai].get("handled_at"), "handled holds within its own session")
    rc, _ = run(root, ["handled", "deadbeef", "--how", "x"])
    ok(rc == 1, "an unknown id is refused")

    out = record(root, "s1b", body(AI1, OP1))
    e = state(root)["findings"][k_ai]
    ok(e["sessions_seen"] == 2 and e["days_seen"] == 1, "a second session on the same day counts a session, not a day")
    # 2026-12-05: the same measured content at a later start is no new finding - the mark stays (it was reopened at
    # every start of any session before, measured: 36e8a9eb six times in one day)
    ok(e.get("handled_at") and not e.get("reopened"), "handled, back unchanged at a later start: stays handled")
    out = record(root, "s1c", body(AI1 + "\n    a new item in it", OP1))
    e = state(root)["findings"][k_ai]
    ok(not e.get("handled_at") and e.get("reopened") == 1, "handled, back with changed content: reopened, handled cleared")

    out = record(root, "s2", body(AI1, OP1))
    e = state(root)["findings"][k_ai]
    ok(e["sessions_seen"] == 4 and e["days_seen"] == 2, "a new day counts a day")
    ok("[finding|loud]" not in out, "two days are below the loud mark (data: 3 days)")

    out = record(root, "s3", body(AI1, OP1, PROOF))
    ok(f"[finding|loud] {k_ai} seen on 3 days (5 sessions), not handled:" in out, "loud after N (data: 3) days")
    ok(f"[finding|operator+loud] {k_op}" in out, "an operator item that is loud carries both tags")
    ok(PROOF in out, "the proof line session-audit reads stays verbatim")
    ok("!! session-start findings: 3 " in out, "the proof line is counted too")

    out = record(root, "s4", body(OP1))
    e = state(root)["findings"][k_ai]
    ok(e.get("closed_at"), "a finding the start no longer prints is closed")
    ok(k_ai not in out, "a closed finding is not in the brief")
    record(root, "s5", body(AI1, OP1))
    e = state(root)["findings"][k_ai]
    ok(not e.get("closed_at") and e["sessions_seen"] == 6 and e["days_seen"] == 4, "a closed finding that returns is reopened and counts on")

    out = record(root, "s6", body(AI1, OP1), env={"BOOTUP_FULL_FINDINGS": "1"})
    ok(AI1 in out and "session-start findings:" not in out, "BOOTUP_FULL_FINDINGS=1 keeps every line")
    _, lst = run(root, ["list"])
    ok(AI1[3:] in lst and k_op in lst, "list prints every open finding in full")

    ops = [f"!! check {n}: something — ask the operator" for n in ("alpha", "beta", "gamma", "delta", "epsilon")]
    out = record(root, "s7", body(*ops))
    ok(out.count("[finding|operator] ") == 4 and "2 more need the operator" in out, "at most three operator items, the rest offered")

    out = record(root, "s8", "git: clean\n" + BLOCK + "\n=== END BOOTUP ===")
    ok("session-start findings" not in out, "no finding: no brief line (a clean check is silence)")

with tempfile.TemporaryDirectory() as td:
    # the brief subcommand and --brief agree
    root = Path(td)
    record(root, "x1", body(OP1))
    _, b1 = run(root, ["brief"])
    _, b2 = run(root, ["--brief"])
    ok(b1 == b2 and "session-start findings: 1" in b1, "--brief prints the brief view of the state")

with tempfile.TemporaryDirectory() as td:
    # two sessions marking findings at once (2026-12-05: a shared ".tmp" name broke one of two runs and lost its
    # change): every run ends 0 and every mark is kept
    root = Path(td)
    words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel"]  # numbers fold into one id
    record(root, "c1", body(*[f"!! [finding] concurrency case {w} needs a look" for w in words]))
    ids = sorted(state(root)["findings"])
    procs = [subprocess.Popen([sys.executable, str(SCRIPT), "--root", str(root), "handled", i, "--how", "parallel"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) for i in ids]
    rcs = [p.wait() for p in procs]
    marked = [i for i in ids if state(root)["findings"][i].get("handled_at")]
    ok(len(ids) == 8 and rcs == [0] * 8 and len(marked) == 8, "parallel handled runs: all end 0, every mark kept")
    ok(not (root / ".claude-state" / "start-findings.lock").exists(), "the lock is gone after the runs")
    lock = root / ".claude-state" / "start-findings.lock"
    lock.write_text("", encoding="utf-8")
    os.utime(lock, (0, 0))
    rc, _ = run(root, ["handled", ids[0], "--how", "after a crashed holder"])
    ok(rc == 0 and not lock.exists(), "a stale lock (crashed holder) is taken over")

with tempfile.TemporaryDirectory() as td:
    # two findings that share an id (they differ only in a one-word tail or a number) both stay visible
    root = Path(td)
    record(root, "x1", body("!! selftest: red fixture: test-secret-guard.sh\n!! selftest: red fixture: test-network-drive-gate.sh"))
    _, lst = run(root, ["list"])
    ok("test-secret-guard.sh" in lst and "test-network-drive-gate.sh" in lst, "a second finding with the same id is kept, not dropped")

with tempfile.TemporaryDirectory() as td:
    # review of #729: the operator's line of a shared id makes the finding theirs, and the brief shows both lines
    root = Path(td)
    record(root, "x1", body("!! pending items: alpha-one, beta-two", "!! pending items: needs the operator, gamma-three"))
    _, b = run(root, ["brief"])
    ok("[finding|operator]" in b and "also:" in b and "alpha-one" in b and "gamma-three" in b,
       "an operator line sharing an id: the finding is the operator's and the brief carries both lines")

with tempfile.TemporaryDirectory() as td:
    # review of #729: the second line's indented sub-lines are kept like its text
    root = Path(td)
    record(root, "x1", body("!! selftest: red fixture: a.sh\n  detail of a", "!! selftest: red fixture: b.sh\n  detail of b"))
    _, lst = run(root, ["list"])
    ok("detail of a" in lst and "detail of b" in lst, "a second finding with the same id keeps its sub-lines too")

with tempfile.TemporaryDirectory() as td:
    # waiting (2026-12-05): a finding that waits on another party leaves the open count, has its own list, and is open
    # again when its date passes or its measured content changes
    root = Path(td)
    record(root, "s1", body(AI1, OP1))
    k_ai = sf.fid(AI1)
    rc, _ = run(root, ["wait", k_ai, "--on", "main-session", "--why", "its ledger entries", "--until", "2026-11-03"])
    e = state(root)["findings"][k_ai]
    ok(rc == 0 and sf.state_of(e, "2026-11-01") == "waiting", "wait: the finding waits")
    _, wl = run(root, ["waiting"], env={"START_FINDINGS_TODAY": "2026-11-01"})
    ok("waiting on main-session:" in wl and k_ai in wl, "waiting: its own list, grouped by whom it waits on")
    out = record(root, "s2", body(AI1, OP1))
    e = state(root)["findings"][k_ai]
    ok(sf.state_of(e, "2026-11-02") == "waiting" and "1 waiting" in out, "a later start with the same content keeps the wait")
    record(root, "s4", body(AI1, OP1))
    e = state(root)["findings"][k_ai]
    ok(not e.get("waiting") and e.get("wait_ended", {}).get("why") == "its date passed", "the wait ends when its date passed")
    run(root, ["wait", k_ai, "--on", "operator", "--why", "his hand step"])
    record(root, "s5", body(AI1 + "\n    a new item", OP1))
    e = state(root)["findings"][k_ai]
    ok(not e.get("waiting") and e.get("wait_ended", {}).get("why") == "the measured content changed", "the wait ends when the content changes")
    rc, _ = run(root, ["wait", k_ai, "--on", "x", "--why", "y", "--until", "soon"])
    ok(rc == 2, "--until takes a date only")
    # Windows review of this PR: an empty party or reason and an impossible date were accepted
    for args, name in ((["--on", "", "--why", "y"], "an empty --on"), (["--on", "x", "--why", "  "], "a blank --why"),
                       (["--on", "x", "--why", "y", "--until", "2026-99-99"], "--until 2026-99-99"),
                       (["--on", "x", "--why", "y", "--until", "2026-02-30"], "--until 2026-02-30")):
        rc, _ = run(root, ["wait", k_ai, *args])
        ok(rc == 2, f"wait refuses {name}")

with tempfile.TemporaryDirectory() as td:
    # Windows review of this PR: the fingerprint replaced every number, so a handled finding whose COUNT grew stayed
    # done. A count is content; an age (days, hours, minutes) is not.
    root = Path(td)
    CNT = "!! local machinery: 1 alpha past its date"
    AGE = "!! brain-scan: last run 15 days ago"
    record(root, "s1", body(CNT, AGE))
    k_cnt, k_age = sf.fid(CNT), sf.fid(AGE)
    run(root, ["handled", k_cnt, "--how", "extended"])
    run(root, ["handled", k_age, "--how", "asked"])
    record(root, "s2", body(CNT.replace("1 alpha", "3 alpha"), AGE.replace("15 days", "16 days")))
    st = state(root)["findings"]
    ok(not st[k_cnt].get("handled_at") and st[k_cnt].get("reopened") == 1, "handled, back with a grown count: reopened")
    ok(st[k_age].get("handled_at") and not st[k_age].get("reopened"), "handled, back with a grown age only: stays handled")
    # 2026-12-15: the same content on a LATER day is a fix that did not hold - reopened; the day of the mark keeps it
    run(root, ["handled", k_age, "--how", "asked"], env={"START_FINDINGS_TODAY": DAYS["s2"]})
    record(root, "s3", body(CNT, AGE))
    ok(state(root)["findings"][k_age].get("handled_at"),
       "handled, the first start of the next day prints the result from before the fix: stays handled")
    record(root, "s3b", body(CNT, AGE), env={"START_FINDINGS_TODAY": DAYS["s3"]})
    st = state(root)["findings"]
    ok(not st[k_age].get("handled_at") and st[k_age].get("reopened") == 1,
       "handled, back unchanged on a later day: reopened (the fix did not hold)")
    run(root, ["handled", k_age, "--how", "again"], env={"START_FINDINGS_TODAY": DAYS["s3"]})
    record(root, "s3x", body(CNT, AGE), env={"START_FINDINGS_TODAY": DAYS["s3"]})
    ok(state(root)["findings"][k_age].get("handled_at"), "handled, back unchanged on the day of the mark: stays handled")
    # `list` reads, never records: a handled finding listed on a later day stays handled (only a start re-measures)
    run(root, ["list", "--all"], env={"START_FINDINGS_TODAY": DAYS["s5"]})
    ok(state(root)["findings"][k_age].get("handled_at"), "handled, then listed on a later day: stays handled")
    record(root, "s4", body(CNT))
    ok(state(root)["findings"][k_age].get("closed_at") and state(root)["findings"][k_age].get("handled_at"),
       "handled, then no longer printed: closed and done")
    # a finding that counts a window of history keeps its unchanged count until the window has passed
    WIN = "!! gate-health: x-gate timed out 4x in 3 session(s) (last 14 days) - measure why"
    record(root, "s5", body(WIN))
    k_win = sf.fid(WIN)
    run(root, ["handled", k_win, "--how", "fixed the gate"], env={"START_FINDINGS_TODAY": DAYS["s5"]})
    record(root, "s6", body(WIN))
    ok(state(root)["findings"][k_win].get("handled_at"), "window finding, unchanged on a later day inside its window: stays handled")
    run(root, ["handled", k_win, "--how", "fixed"], env={"START_FINDINGS_TODAY": DAYS["s6"]})
    record(root, "s6b", body(CNT), env={"START_FINDINGS_TODAY": DAYS["s6"]})
    record(root, "s6c", body(WIN), env={"START_FINDINGS_TODAY": DAYS["s6"]})
    ok(not state(root)["findings"][k_win].get("handled_at"), "window finding, gone and back inside its window: reopened")
    run(root, ["handled", k_win, "--how", "fixed"], env={"START_FINDINGS_TODAY": DAYS["s6"]})
    record(root, "s6d", body(WIN), env={"START_FINDINGS_TODAY": DAYS["s6"]})
    record(root, "s7", body(WIN), env={"START_FINDINGS_TODAY": "2026-11-25"})
    ok(not state(root)["findings"][k_win].get("handled_at"), "window finding, unchanged after its window: reopened")
    # every form gate-health prints its window in (Windows review of #1058: the Stop-check form had none)
    for form, want in (("held 12 turn ends of one session (ab12cd34, last 14 days) - a hold", "2026-11-15"),
                       ("held 12 turn ends of one session (ab12cd34, and 2 more session(s) above 5, last 14 days) - a", "2026-11-15"),
                       ("5 of 6 refusals (last 0.5 days) - a gate", "2026-11-02"), ("brain-scan: last 14 days", "")):
        ok(sf.window_end(form, "2026-11-01") == want, f"window read from: {form[:60]}")
    if hasattr(time, "tzset"):   # an old mark's UTC stamp is read as the local day (no tzset on Windows)
        tz = os.environ.get("TZ")
        for zone, want in (("UTC-2", "2026-11-02"), ("UTC", "2026-11-01"), ("UTC+2", "2026-11-01")):
            os.environ["TZ"] = zone
            time.tzset()
            ok(sf.local_day("2026-11-01T23:30:00Z") == want, f"old mark's UTC stamp in zone {zone} is {want}")
        os.environ.pop("TZ") if tz is None else os.environ.update(TZ=tz)
        time.tzset()
    ok(sf.local_day("") == "", "no stamp, no day")
    ok(sf.window_end("x (last 14 days)", "yesterday") == sf.window_end("x (last 99999999999 days)", "2026-11-01") == "",
       "a mark that is no date, a window past the calendar: no window, no abort")
    ok(sf.fingerprint("!! x: 2 rules missing", []) != sf.fingerprint("!! x: 3 rules missing", []), "a count is part of the fingerprint")
    ran = "    (ledger reconcile: result of 2026-12-27 09:14; the next run is measuring in the background)"
    since = "    (%d commit(s) since that result - an entry above may be ticked already; the background run re-measures)"
    ok(sf.fingerprint("!! x: a", [ran]) == sf.fingerprint("!! x: a", [ran, since % 1]) == sf.fingerprint("!! x: a", [ran, since % 2]),
       "the note about the run a result comes from is no content")
    ok(sf.fingerprint("!! x: a", [ran, "    b"]) != sf.fingerprint("!! x: a", [ran, "    c"]), "a sub-line beside that note still counts")
    ok(sf.fingerprint("!! x: 3 h old, 2 d since, 40 min", []) == sf.fingerprint("!! x: 5 h old, 9 d since, 41 min", []),
       "an age in hours, days or minutes is not")

# audit-audit 2026-12-21, AA-14: a heading, a queue and a state had one id each and never ended
HEAD = "!! brain-check: needs a look\n   (reused: this is the previous result, measured 41m ago)\n"
RED = "  !!  test-instance-selftests FAILED\n        FAIL mutation-probe:   NOT MEASURED  scripts/test-%s.cjs: red without a mutant (rc=1)\n"
QUEUE = "!! PR waiting on you: o/r#7 yours - reply, 52 h | o/r#8 yours - reply, 3 h\n"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    record(root, "s1", HEAD + RED % "one" + "instance self-tests: FAILURE\n")
    ids = {k: e["text"] for k, e in state(root)["findings"].items()}
    one = next(iter(ids))
    ok(len(ids) == 1 and "scripts/test-one.cjs" in ids[one], f"a failing check is a finding that names its script: {ids}")
    run(root, ["handled", one, "--how", "fixed"])
    record(root, "s2", HEAD + RED % "two")
    fs = state(root)["findings"]
    two = [k for k in fs if k != one]
    ok(fs[one].get("closed_at") and not fs[one].get("reopened"), "its cause gone, the finding ends although another check is red")
    ok(len(two) == 1 and fs[two[0]]["days_seen"] == 1, "the new red is a new finding of its own age")
    record(root, "s3", HEAD + RED % "one" + "  !!  hook-coverage reports 2 real gap(s):\n        x is not wired\n")
    fs = state(root)["findings"]
    ok(fs[one].get("reopened") == 1, "the same cause back is the same finding, reopened")
    ok(any("hook-coverage" in e["text"] and not e.get("closed_at") for e in fs.values()), "a second check beside it is a second finding")
    out = record(root, "s4", HEAD + "  !!  test-a FAILED\n        FAIL one\n        FAIL two\n  !!  test-b FAILED\n")
    ok("needs a look" not in out and "session-start findings: 3 " in out, f"the heading is replaced by its causes: {out[:200]}")
    out = record(root, "s5", QUEUE + "note: 5 sessions in /x\n" + "!! hook coverage: 3 rules missing\n")
    ok(QUEUE.strip() in out and "note: 5 sessions in /x" in out and "session-start findings: 1 " in out,
       f"a queue and a state are printed as they are and tracked nowhere: {out[:300]}")
    ok(not any("PR waiting" in e["text"] for e in state(root)["findings"].values()), "the queue of PRs has no id")
    record(root, "s6", "!! brain-check: needs a look\n   full run: bash x\n")
    ok(any(e["text"] == "brain-check: needs a look" and not e.get("closed_at") for e in state(root)["findings"].values()),
       "a heading that names no check stays a finding: nothing is lost")

print("start-findings: all cases pass" if not fails else f"start-findings: {fails} FAILURES")
sys.exit(1 if fails else 0)
