#!/usr/bin/env python3
"""Fixtures for ledger-reconcile.py — every report class proven, plus its negative."""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
SCRIPT = os.environ.get("LEDGER_RECONCILE_SCRIPT") or str(HERE / "ledger-reconcile.py")

LEDGER = """# Orders

- [ ] **done in passing, still open** — derived (2026-10-15)
  check: test -f marker-present
  id: done-but-open

- [ ] **really open** — derived (2026-10-15)
  check: test -f marker-absent
  id: really-open

- [ ] **parked by the operator, check green** — operator (2026-11-20)
  check: test -f marker-present
  exit: parked 2026-11-23 (operator: as it is for now)
  was-exit: ai-does-it 2026-11-20
  id: parked-green

- [x] **ticked, but broke again** — derived (2026-10-10)
  check: test -f marker-absent
  id: ticked-regressed

- [x] **ticked and holds** — derived (2026-10-10)
  check: test -f marker-present
  id: ticked-holds

- [x] **closed as dropped, check red** — derived (2026-10-10)
  check: test -f marker-absent
  exit: drop 2026-10-12 (not built)
  id: closed-drop

- [x] **closed as parked, check red** — derived (2026-10-10)
  check: test -f marker-absent
  - `exit: parked 2026-10-12`
  id: closed-parked

- [x] **once dropped, then done, broke again** — derived (2026-10-10)
  check: test -f marker-absent
  was-exit: drop 2026-10-11
  exit: ai-does-it 2026-10-12
  id: revived-regressed

- [ ] **judgement only** — derived (2026-10-18)
  check: none — needs the operator's eye
  id: declared-none

- [ ] **new and no check** — derived (2026-10-20)
  id: new-no-check · class: todo · reach: brain

- [ ] **old and no check** — derived (2026-09-01)
  id: old-no-check

- [ ] **check that hangs** — derived (2026-10-15)
  check: sleep 5
  id: hangs

- [ ] **check that would write** — derived (2026-10-15)
  check: touch written-by-check
  id: writes

- [ ] **check with a redirection** — derived (2026-10-15)
  check: grep -q x marker-present > written-by-redirect
  id: redirects

- [ ] **git that is not a read** — derived (2026-10-15)
  check: test -f marker-present && git push
  id: git-push

- [ ] **fields as list items** — derived (2026-10-20)
  - id: list-form-done
  - check: test -f marker-present

- [ ] **fields as code spans in list items** — derived (2026-10-20)
  - `id: span-form-open`  `class: todo`
  - check: `test -f marker-absent`

- [ ] **list form, no check** — derived (2026-10-20)
  - id: list-form-no-check

Prose after the list.
- [ ] **entry without an id field** — derived (2026-10-21)
  check: test -f marker-present

- [ ] **inline fields, check passes** — derived (2026-10-21). id: inline-done | class: todo | check: test -f marker-present | origin: derived
- [ ] **inline none** — derived (2026-10-21). id: inline-none | class: todo | check: none - needs the operator's eye
- [ ] **inline prose, field line wins** — derived (2026-10-21). id: inline-overridden | check: `test -f x` = 1 and more prose
  check: none - the field line of its own decides
- [ ] **dot form** — derived (2026-10-21) — id: `dot-done` · class: todo · check: `test -f marker-present` · reach: project ·
"""


def run(root, *args):
    r = subprocess.run([sys.executable, SCRIPT, "--root", root, *args],
                       capture_output=True, text=True, encoding="utf-8")
    return r.returncode, r.stdout + r.stderr


# The budget cases decide by order and count, never by how fast this machine is (2026-12-22: three of them red in a
# loaded run, green alone twice). The script runs with a clock of its own: it moves only when a check runs, by the
# check's full timeout. Local checks only - the clock is not made for the network pool.
CLOCKED = """
import importlib.util, sys, time as real, types
spec = importlib.util.spec_from_file_location("lr", sys.argv[1]); lr = importlib.util.module_from_spec(spec)
sys.argv = sys.argv[1:]
spec.loader.exec_module(lr)
now = [0.0]
lr.time = types.SimpleNamespace(**{k: getattr(real, k) for k in dir(real) if not k.startswith("_")})
lr.time.monotonic = lambda: now[0]
real_check = lr.run_check
def check(cmd, root, timeout, shell):
    if cmd.startswith("sleep"):
        now[0] += timeout
        return "timeout"
    return real_check(cmd, root, 30, shell)
lr.run_check = check
sys.exit(lr.main())
"""


def run_clocked(root, *args):
    r = subprocess.run([sys.executable, "-c", CLOCKED, SCRIPT, "--root", root, *args],
                       capture_output=True, text=True, encoding="utf-8")
    return r.returncode, r.stdout + r.stderr


def main():
    fails = 0

    def ok(cond, label, out=""):
        nonlocal fails
        if cond:
            print(f"  OK   {label}")
        else:
            fails += 1
            print(f"  FAIL {label}")
            if out:
                print("       " + out.replace("\n", "\n       "))

    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "marker-present").write_text("", encoding="utf-8")
        (R / "docs").mkdir()
        (R / "docs" / "orders.md").write_text(LEDGER, encoding="utf-8")
        (R / ".claude" / "rules").mkdir(parents=True)
        cfg = R / ".claude" / "rules" / "ledgers.json"

        rc, out = run(root)
        ok("no ledgers registered" in out and rc == 0, "no config: says nothing is registered, exit 0", out)
        rc, out = run(root, "--brief")
        ok(out.strip() == "" and rc == 0, "no config, --brief: silent", out)

        allowed = ["test", "sleep"]   # sleep only so the fixture can provoke a timeout
        json.dump({"ledgers": ["docs/orders.md"], "ratchet_since": "2026-10-19", "timeout_s": 1,
                   "budget_s": 30, "allowed": allowed},
                  open(cfg, "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        done_line = next((l for l in out.splitlines() if "done but still open" in l), "")
        ok("done-but-open" in done_line, "open entry whose check passes = DONE-OPEN", out)
        ok("really-open" not in out, "open entry whose check fails is not reported", out)
        ok("parked-green" not in done_line, "an entry the operator parked is not DONE-OPEN while its check passes", out)
        ok("docs/orders.md:" in done_line, "an entry without an id is named by file:line", out)
        reg = next((l for l in out.splitlines() if "whose check fails" in l), "")
        ok("ticked-regressed" in reg and "ticked-holds" not in reg, "ticked entry whose check fails = REGRESSED, the holding one not", out)
        ok("closed-drop" not in reg and "closed-parked" not in reg,
           "a ticked entry whose current exit is drop or parked claims no delivery: not REGRESSED", out)
        ok("revived-regressed" in reg, "an older drop (was-exit) does not excuse the current exit: REGRESSED", out)
        ok("declared-none" not in out, "`check: none — <why>` is a declaration, never reported", out)
        nc = next((l for l in out.splitlines() if "without a `check:`" in l), "")
        ok("new-no-check" in nc and "old-no-check" not in nc, "ratchet: only open entries dated on/after ratchet_since", out)
        ok("class: todo" not in nc, "fields kept on one line: the id is its first word", out)
        # list-item fields (measured 2026-10-26: 20 of 20 "without a check" entries were in that form)
        ok("list-form-done" in done_line, "`  - check:` in list form is read and run", out)
        ok("span-form-open" not in out, "a code-span field and a code-span check are read (check fails, not reported)", out)
        ok("list-form-no-check" in nc, "a list-form entry without a check is named by its id", out)
        # inline fields on the entry line (measured 2026-11-02: 23 entries in that form read as "without a check")
        ok("inline-done" in done_line, "an inline `| check: ... |` is read and run, ending before the next field", out)
        ok("inline-none" not in out, "an inline `check: none - <why>` is a declaration", out)
        ok("inline-overridden" not in out, "a check field line of its own outranks an inline check", out)
        ok("dot-done" in done_line and "dot-done`" not in out, "the middle-dot form: id and check end at ` · ` and their backtick", out)
        br = next((l for l in out.splitlines() if "could not give an answer" in l), "")
        ok("hangs (timeout)" in br, "a check that times out is reported as such", out)
        ok("hangs" not in done_line, "a timed-out check is never counted as done", out)
        rf = next((l for l in out.splitlines() if "refused, not run" in l), "")
        ok("writes" in rf and not (R / "written-by-check").exists(),
           "`touch x` is refused and never runs (the file does not appear)", out)
        ok("redirects" in rf and not (R / "written-by-redirect").exists(),
           "a redirection is refused and never runs", out)
        ok("git-push" in rf, "a part after && that is not on the list (git push) refuses the whole check", out)

        # budget: two hanging checks against a 1.5 s budget -> the second is not reached
        two = LEDGER.split("Prose after the list.")[0] + (
            "\n- [ ] **second hang** — derived (2026-10-15)\n  check: sleep 5\n  id: hangs-too\n")
        (R / "docs" / "orders.md").write_text(two, encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 1, "budget_s": 1.5, "allowed": allowed},
                  open(cfg, "w", encoding="utf-8"))
        (R / ".claude-state" / "ledger-reconcile-ran.json").unlink(missing_ok=True)   # no record: ledger order
        rc, out = run_clocked(root, "--brief")
        nr = next((l for l in out.splitlines() if "not reached within" in l), "")
        ok("hangs-too" in nr, "budget: a check the budget does not reach is named as not run", out)
        ok("hangs-too" not in next((l for l in out.splitlines() if "done but still open" in l), ""),
           "budget: a check not run is never counted as done", out)
        # rolling (2026-12-12): the next start runs the longest-unchecked first, so the cut tail comes round
        rc, out = run_clocked(root, "--brief")
        # read who RAN (the timeout line), not who was not reached: that list is cut at eight names, and a ledger
        # fixture that grows (#1001 added three entries) pushed "hangs" into "(+1 more)" - red on train/next 2026-12-13
        ran2 = next((l for l in out.splitlines() if "could not give an answer" in l), "")
        names = set(re.findall(r"[\w-]+", ran2.split(":", 1)[-1].split(" - ")[0]))
        ok("hangs-too" in names and "hangs" not in names,
           "rolling: the check the last run did not reach runs first, the one it ran waits", out)
        # overdue only (2026-12-15): "hangs" ran one run ago, so its cut now is the rolling design, not a finding.
        # Every fixture check ran on the first run (never run = overdue, so a ticked one sorts with the open ones).
        ok("not reached within" not in out, "rolling: a check cut this time but run recently is not named", out)
        rp = R / ".claude-state" / "ledger-reconcile-ran.json"
        rec = json.loads(rp.read_text(encoding="utf-8"))
        rp.write_text(json.dumps({k: v - 4 * 86400 for k, v in rec.items()}), encoding="utf-8")
        rc, out = run_clocked(root, "--brief")
        nr = next((l for l in out.splitlines() if "not reached within" in l), "")
        ok(re.search(r"\bhangs\b", nr) is not None,
           "overdue: a check cut again whose last run is four days old is named", out)
        # AA-28 (audit-audit 2026-12-14): open entries first, a ticked entry's check rests 24 h after its last run
        mixed = ("# t\n\n- [x] **ticked hang** - derived (2026-10-15)\n  check: sleep 5\n  id: t-hang\n\n"
                 "- [ ] **open hang** - derived (2026-10-15)\n  check: sleep 5\n  id: o-hang\n")
        (R / "docs" / "orders.md").write_text(mixed, encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 1, "budget_s": 1.5, "allowed": allowed},
                  open(cfg, "w", encoding="utf-8"))
        rp = R / ".claude-state" / "ledger-reconcile-ran.json"
        # the ticked check last ran two days ago (its rest is over, it is not overdue), the open one never ran
        rp.write_text(json.dumps({"t-hang\x1fsleep 5": int(time.time()) - 2 * 86400}), encoding="utf-8")
        rc, out = run_clocked(root, "--brief")
        ran3 = next((l for l in out.splitlines() if "could not give an answer" in l), "")
        ok("o-hang" in ran3 and "t-hang" not in ran3, "AA-28: with the budget for one check the open entry runs first, the ticked one waits", out)
        rec = json.loads(rp.read_text(encoding="utf-8"))
        rec["t-hang\x1fsleep 5"] = int(time.time())
        rp.write_text(json.dumps(rec), encoding="utf-8")
        rc, out = run_clocked(root, "--brief")
        ok("t-hang" not in out, "AA-28: a ticked check run just now rests - neither run nor named as not reached", out)
        rec["t-hang\x1fsleep 5"] = int(time.time()) - 2 * 86400
        rp.write_text(json.dumps(rec), encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 1, "budget_s": 30, "allowed": allowed},
                  open(cfg, "w", encoding="utf-8"))
        rc, out = run_clocked(root, "--brief")
        ok("t-hang" in out, "AA-28: a ticked check last run two days ago is checked again", out)

        # Review of #1085. (1) a ticked check found red does not rest: the regression is named on the next run too
        reg_ledger = "# t\n\n- [x] **ticked, red** - derived (2026-10-15)\n  check: test -f marker-absent\n  id: t-red\n"
        (R / "docs" / "orders.md").write_text(reg_ledger, encoding="utf-8")
        rp.unlink(missing_ok=True)
        res_json = R / ".claude-state" / "ledger-reconcile.json"
        for n in (1, 2):
            rc, out = run_clocked(root, "--brief")
            reg = next((l for l in out.splitlines() if "whose check fails" in l), "")
            ok("t-red" in reg and "t-red" in json.loads(res_json.read_text(encoding="utf-8"))["regressed"],
               f"review #1085: a regressed ticked check stays named on run {n} (brief and `regressed`)", out)
        # (2) a stamp in the future does not rest the check; (5) a stamp that is no number does not crash the run
        (R / "docs" / "orders.md").write_text(mixed, encoding="utf-8")
        for bad, what in ((int(time.time()) + 3600, "a stamp an hour in the future"), ("yesterday", "a stamp that is no number")):
            rp.write_text(json.dumps({"t-hang\x1fsleep 5": bad, "o-hang\x1fsleep 5": int(time.time())}), encoding="utf-8")
            rc, out = run_clocked(root, "--brief")
            ok(rc == 0 and "t-hang" in next((l for l in out.splitlines() if "could not give an answer" in l), ""),
               f"review #1085: {what} counts as never run - the ticked check runs", out)
        # (3) a ticked check overdue sorts with the open ones: open checks above the budget do not starve it
        json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 1, "budget_s": 1.5, "allowed": allowed},
                  open(cfg, "w", encoding="utf-8"))
        rp.write_text(json.dumps({"t-hang\x1fsleep 5": int(time.time()) - 4 * 86400,
                                  "o-hang\x1fsleep 5": int(time.time()) - 60}), encoding="utf-8")
        rc, out = run_clocked(root, "--brief")
        ran4 = next((l for l in out.splitlines() if "could not give an answer" in l), "")
        ok("t-hang" in ran4 and "o-hang" not in ran4,
           "review #1085: a ticked check four days unrun goes before an open one run a minute ago", out)
        (R / "docs" / "orders.md").write_text(LEDGER, encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"], "ratchet_since": "2026-10-19", "timeout_s": 1,
                   "budget_s": 30, "allowed": allowed}, open(cfg, "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        ok(rc == 0, "--brief without --strict exits 0", out)
        rc, _ = run(root, "--strict")
        ok(rc == 1, "--strict exits 1 while DONE-OPEN or REGRESSED exist")
        rc, out = run(root, "--brief", "--shell", str(R / "no-such-shell"))
        ok("done but still open" not in out and "done-but-open (error)" in out,
           "no usable shell: checks are unanswered, never done", out)

        clean = LEDGER.split("Prose after the list.")[0]
        clean = "\n\n".join(b for b in clean.split("\n\n")
                            if "done-but-open" not in b and "ticked-regressed" not in b and "revived-regressed" not in b
                            and "new-no-check" not in b and "hangs" not in b
                            and "writes" not in b and "redirects" not in b and "git-push" not in b
                            and "list-form-" not in b)
        (R / "docs" / "orders.md").write_text(clean, encoding="utf-8")
        rc, out = run(root, "--brief")
        ok(out.strip() == "", "clean ledger, --brief: silent", out)
        rc, out = run(root)
        ok("every check agrees" in out, "clean ledger, full form: says so", out)
        rc, _ = run(root, "--strict")
        ok(rc == 0, "--strict exits 0 when clean")

        # --cached: the session start's mode — previous result now, next run in the background
        (R / "docs" / "orders.md").write_text(LEDGER.split("- [ ] **check that hangs**")[0], encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"]}, open(cfg, "w", encoding="utf-8"))
        t0 = time.monotonic()
        rc, out = run(root, "--cached")
        ok(out.strip() == "" and rc == 0, "--cached, first start: silent (no earlier result)", out)
        ok(time.monotonic() - t0 < 5, "--cached returns without waiting for the checks")
        brief = R / ".claude-state" / "ledger-reconcile.brief"
        for _ in range(200):
            if brief.exists():
                break
            time.sleep(0.1)
        waited = time.monotonic() - t0
        ok(brief.exists() and "done-but-open" in brief.read_text(encoding="utf-8"),
           "--cached: the background run writes its brief result")
        # A few fast checks must not take seconds in the background — on Windows each check of a
        # console-less parent used to open a new console (~3 s per check, measured 2026-10-19).
        ok(waited < 5, f"--cached: the background result is there within 5 s ({waited:.1f} s)")
        before = brief.stat().st_ino
        rc, out = run(root, "--cached")
        ok("done-but-open" in out and "result of" in out, "--cached, next start: shows that result with its time", out)
        # That call started another background run; it replaces the brief (os.replace = new inode).
        # Empty the brief only after it landed, else it lands after us and the next check reads it.
        for _ in range(200):
            if brief.exists() and brief.stat().st_ino != before:
                break
            time.sleep(0.05)
        brief.write_text("", encoding="utf-8")
        rc, out = run(root, "--cached")
        ok(out.strip() == "", "--cached after a clean run: silent", out)
        for _ in range(100):
            if brief.read_text(encoding="utf-8").strip():
                break
            time.sleep(0.1)

        # a RELATIVE --root under --cached (Windows review 2026-10-19: the child got cwd=root AND
        # the relative root, resolved it twice and wrote nothing)
        brief.unlink()
        subprocess.run([sys.executable, SCRIPT, "--root", R.name, "--cached"], cwd=str(R.parent),
                       capture_output=True, text=True, encoding="utf-8")
        for _ in range(200):
            if brief.exists():
                break
            time.sleep(0.1)
        ok(brief.exists(), "--cached with a relative --root: the background run writes its result")

        # a reused result older than a commit says so (2026-10-28: three entries reported done but
        # open from a 22:23 run had been ticked after it)
        with tempfile.TemporaryDirectory() as gd:
            G = pathlib.Path(gd)
            (G / ".claude-state").mkdir()
            (G / ".claude-state" / "ledger-reconcile.brief").write_text("!! ledger: 1 entr(y/ies) done but still open: x\n", encoding="utf-8")
            st = G / ".claude-state" / "ledger-reconcile.stamp"
            st.write_text("2026-10-28 12:00\n", encoding="utf-8")
            os.utime(st, (time.time() - 100, time.time() - 100))
            subprocess.run(["git", "-C", gd, "init", "-q"], check=True)
            (G / "f").write_text("x", encoding="utf-8")
            subprocess.run(["git", "-C", gd, "add", "f"], check=True)
            subprocess.run(["git", "-C", gd, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "tick"], check=True)
            rc, out = run(gd, "--cached")
            ok("1 commit(s) since that result" in out, "--cached: a commit after the result is named", out)
            os.utime(st, (time.time() + 100, time.time() + 100))
            (G / ".claude-state" / "ledger-reconcile.brief").write_text("!! ledger: 1 entr(y/ies) done but still open: x\n", encoding="utf-8")
            rc, out = run(gd, "--cached")
            ok("since that result" not in out, "--cached: no note when nothing is newer", out)
            time.sleep(1)  # let the background run end before the directory goes

        # the default allow list (no "allowed" in the config)
        (R / "docs" / "orders.md").write_text(
            "- [ ] **reads** — derived (2026-10-15)\n  check: grep -q . marker-present || test -f marker-present\n  id: default-read\n\n"
            "- [ ] **writes** — derived (2026-10-15)\n  check: touch written-by-default\n  id: default-write\n\n"
            "- [ ] **find deletes** — derived (2026-10-15)\n  check: find . -name victim -delete\n  id: bypass-find\n\n"
            "- [ ] **single amp** — derived (2026-10-15)\n  check: test -f victim & rm -f victim\n  id: bypass-amp\n\n"
            "- [ ] **process substitution** — derived (2026-10-15)\n  check: diff <(rm -f victim) marker-present\n  id: bypass-procsub\n",
            encoding="utf-8")
        (R / "victim").write_text("keep me", encoding="utf-8")
        json.dump({"ledgers": ["docs/orders.md"]}, open(cfg, "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        # it ran and passed; new in a root that already has a memory, so it is reported as unproven
        ok("default-read" in out and ("done but still open" in out or "negative control missing" in out),
           "default list: grep/test run", out)
        ok("default-write" in next((l for l in out.splitlines() if "refused" in l), "")
           and not (R / "written-by-default").exists(), "default list: touch is refused", out)
        refl = next((l for l in out.splitlines() if "refused" in l), "")
        ok(all(i in refl for i in ("bypass-find", "bypass-amp", "bypass-procsub")) and (R / "victim").exists(),
           "default list: find -delete, a single & and <(...) are refused, the file they target still exists", out)

        json.dump({"ledgers": ["docs/gone.md"]}, open(cfg, "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        ok("not found" in out and "docs/gone.md" in out, "a registered ledger that is missing is named", out)

    # The allow list against known bypasses (review of this PR, 2026-10-19: the first list let
    # the four writers below through). The shell grammar is closed, so these are refused by
    # shape, not by name; the reading forms stay allowed.
    import importlib.util
    spec = importlib.util.spec_from_file_location("lr", SCRIPT)
    lr = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lr)
    # Windows review of #734 (2026-12-02): the one PR list is bounded by what is left of the run's budget
    lr._DEADLINE[:] = [time.monotonic() - 1]
    t0 = time.monotonic()
    res = lr.pr_list(tempfile.gettempdir(), 5)
    ok(res is None and time.monotonic() - t0 < 1, "pr_list with no budget left reads nothing and waits for nothing", str(res))
    lr._DEADLINE[:] = []
    for cmd in ["find . -name x -delete", "find . -name x -exec rm {} ;", "find . -exec rm {} +",
                "test -f a & rm -f b", "diff <(rm -f b) a", "git diff --output=out.txt",
                "git log --output out.txt", "git grep -Ovi x", "test -f a; rm -f b",
                "grep x a > b", "cat $(rm -f b)", "cat `rm -f b`", "test -f a\nrm -f b",
                "git -c core.pager=rm log", "git push", "touch x",
                "gh pr view 5 --web", "gh pr view 5 -w", "gh pr merge 5", "gh pr comment 5 -b x",
                "git -C core push", "git -C core -c core.pager=rm log",
                "gh pr view 95 --repo o/r --json state", "test -f a && gh pr view 5 --json state",
                "grep -q x a#; rm -f b"]:
        ok(not lr.permitted(cmd, lr.ALLOWED), f"refused: {cmd!r}")
    for cmd in ["grep -q x file", "test -f a && git log -1 --format=%H", "git log --oneline | grep -q fix",
                "! grep -q draft notes.md", "ls docs || test -d docs", "git diff --quiet HEAD -- a.md",
                "gh pr view 437 -R o/r --json state --jq .state | grep -q MERGED",
                "git -C core merge-base --is-ancestor cc8dfc3 HEAD", "git -C core log -1",
                # 2026-12-07: a trailing comment with ( or ; never runs, it does not decide
                "git -C core merge-base --is-ancestor cc8dfc3 HEAD   # built commit (helper branch); see #843",
                "grep -q \"a # b\" notes.md"]:
        ok(lr.permitted(cmd, lr.ALLOWED), f"allowed: {cmd!r}")

    # Negative control (operator 2026-10-28): a check green the first time it is seen on an open
    # entry never showed it can be red — measured that day: two checks grepped a word that stood in
    # the file before the work. Such an entry is UNPROVEN, not done. A brain's first run is a
    # baseline (old checks are not judged); a check seen red once and green later is DONE-OPEN.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "here").write_text("", encoding="utf-8")
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        json.dump({"ledgers": ["docs/l.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        led = R / "docs" / "l.md"
        old = "- [ ] **old** — derived (2026-10-01)\n  id: old-green\n  check: test -f here\n"
        led.write_text(old, encoding="utf-8")
        rc, out = run(root, "--brief")
        ok("old-green" in next((l for l in out.splitlines() if "done but still open" in l), ""),
           "first run = baseline: an old green check stays DONE-OPEN", out)
        ok((R / ".claude-state" / "ledger-reconcile-seen.json").is_file(), "first run writes the memory")
        new = old + ("- [ ] **weak** — derived (2026-10-28)\n  id: weak-check\n  check: test -f here\n"
                     "- [ ] **real** — derived (2026-10-28)\n  id: real-work\n  check: test -f built\n")
        led.write_text(new, encoding="utf-8")
        rc, out = run(root, "--brief")
        un = next((l for l in out.splitlines() if "negative control missing" in l), "")
        do = next((l for l in out.splitlines() if "done but still open" in l), "")
        ok("weak-check" in un and "weak-check" not in do, "a new check green at once = UNPROVEN, not done", out)
        ok("old-green" in do and "old-green" not in un, "the baseline entry is not re-judged on later runs", out)
        ok("real-work" not in out, "a new check that is red is not reported", out)
        (R / "built").write_text("", encoding="utf-8")
        rc, out = run(root, "--brief")
        do = next((l for l in out.splitlines() if "done but still open" in l), "")
        ok("real-work" in do, "seen red once, green now = DONE-OPEN (the work happened)", out)
        # The same result machine-readably for open-items.py (audit-audit 2026-11-02, package D): DONE-OPEN only.
        try:
            res = json.loads((R / ".claude-state" / "ledger-reconcile.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            res = {}
        ids = {d.get("id") for d in res.get("done_open", [])}
        ok(isinstance(res.get("at"), (int, float)) and {"real-work", "old-green"} <= ids,
           "the DONE-OPEN entries are written to ledger-reconcile.json with the run's time", json.dumps(res))
        ok("weak-check" not in ids, "an UNPROVEN entry is not written as DONE-OPEN", json.dumps(res))
        ok(res.get("regressed") == [], "no ticked entry fails: 'regressed' is written, and empty", json.dumps(res))
        row = next((d for d in res.get("done_open", []) if d.get("id") == "real-work"), {})
        ok(row.get("ledger") == "docs/l.md" and isinstance(row.get("line"), int),
           "each row names its ledger and entry line", json.dumps(row))
        led.write_text(new.replace("id: weak-check\n  check: test -f here", "id: weak-check\n  check: test -f later"),
                       encoding="utf-8")
        rc, out = run(root, "--brief")
        ok("weak-check" not in out, "a sharpened check is seen anew (red now, not reported)", out)
        rc, out = run(root, "--brief", "--ledger", "docs/l.md")
        ok("negative control missing" not in out, "a hand run with --ledger keeps no memory and judges nothing new", out)

    # A negative control named in the entry (2026-12-05, macOS instance: it stood in prose, only a changed check text
    # counted). `negative-control: <sha>` - the reader runs the check against that commit's tree itself.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        g = lambda *a: subprocess.run(["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", *a],  # noqa: E731
                                      capture_output=True, text=True)
        g("init", "-q")
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        json.dump({"ledgers": ["docs/l.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        (R / "docs" / "l.md").write_text("- [ ] **seed** — derived (2026-12-01)\n  id: seed\n  check: test -f always\n",
                                         encoding="utf-8")
        (R / "always").write_text("", encoding="utf-8")
        g("add", "-A")
        g("commit", "-q", "-m", "before")
        before = g("rev-parse", "HEAD").stdout.strip()
        run(root, "--brief")   # first run = baseline
        (R / "built").write_text("", encoding="utf-8")
        led = ("- [ ] **a** — derived (2026-12-05)\n  id: nc-red\n  check: test -f built\n"
               f"  negative-control: {before[:9]}\n"
               "- [ ] **b** — derived (2026-12-05)\n  id: nc-green\n  check: test -f always\n"
               f"  negative-control: {before[:9]}\n"
               "- [ ] **c** — derived (2026-12-05)\n  id: nc-unknown\n  check: test -f built\n"
               "  negative-control: 0000000deadbeef\n")
        (R / "docs" / "l.md").write_text(led, encoding="utf-8")
        rc, out = run(root, "--brief")
        un = next((l for l in out.splitlines() if "negative control missing" in l), "")
        do = next((l for l in out.splitlines() if "done but still open" in l), "")
        ok("nc-red" in do and "nc-red" not in un, "a check red at the named commit is proven: DONE-OPEN", out)
        ok("nc-green" in un, "a check green at the named commit stays UNPROVEN (the control proves nothing)", out)
        ok("nc-unknown" in un, "an unreadable commit stays UNPROVEN", out)
        ok(g("diff", "--cached", "--name-only").stdout == "" and len(g("worktree", "list").stdout.splitlines()) == 1,
           "the control touches no index and adds no worktree", g("worktree", "list").stdout)

    # PIN-MET (operator 2026-11-02): an open `check: none` entry waiting for "the pin that carries
    # #N" is named once every named PR is in the pinned core — measured that day, four such PRs were
    # in the pin and none of five entries moved. Both directions: a PR outside the pin, another
    # repo's #N, no pin word, a ticked entry and an unreadable PR keep the entry silent.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        P = R / "core"
        P.mkdir()
        g = ["git", "-C", str(P), "-c", "user.email=t@t", "-c", "user.name=t"]
        subprocess.run(g[:3] + ["init", "-q", "-b", "main"], check=True)
        (P / "a").write_text("a", encoding="utf-8")
        subprocess.run(g[:3] + ["add", "a"], check=True)
        subprocess.run(g + ["commit", "-qm", "in pin"], check=True)
        inside = subprocess.run(g[:3] + ["rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        subprocess.run(g[:3] + ["checkout", "-qb", "side"], check=True)
        (P / "b").write_text("b", encoding="utf-8")
        subprocess.run(g[:3] + ["add", "b"], check=True)
        subprocess.run(g + ["commit", "-qm", "outside"], check=True)
        outside = subprocess.run(g[:3] + ["rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        subprocess.run(g[:3] + ["checkout", "-q", "main"], check=True)
        shas = R / "shas.json"
        shas.write_text(json.dumps({"1": ["0" * 40, inside], "2": [outside]}), encoding="utf-8")
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        json.dump({"ledgers": ["docs/l.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        (R / "docs" / "l.md").write_text(
            "- [ ] **waits** — derived (2026-11-02)\n  id: waits-met\n  check: none — waits for the pin that carries #1\n\n"
            "- [ ] **two** — derived (2026-11-02)\n  id: one-outside\n  check: none — after the Pin with agent-brain#1 and #2\n\n"
            "- [ ] **other repo** — derived (2026-11-02)\n  id: other-repo\n  check: none — pin carries grandma3-suite#1\n\n"
            "- [ ] **other repo spaced** — derived (2026-11-18)\n  id: other-repo-spaced\n  check: none — Pin-Lage per heavy-metal #1\n\n"
            "- [ ] **follow-up word** — derived (2026-11-18)\n  id: follow-up-word\n  check: none — waits for the pin that carries the follow-up #1\n\n"
            "- [ ] **the repo named elsewhere** — derived (2026-11-18)\n  id: repo-elsewhere\n  check: none — see heavy-metal#9 and arche-goah/heavy-metal\n\n"
            "- [ ] **no anchor word** — derived (2026-11-02)\n  id: no-pin-word\n  check: none — see #1\n\n"
            "- [ ] **unreadable** — derived (2026-11-02)\n  id: unreadable\n  check: none — the pin with #9\n\n"
            "- [x] **ticked** — derived (2026-11-02)\n  id: ticked-pin\n  check: none — the pin with #1\n\n"
            "- [ ] **looked at** — derived (2026-11-02)\n  id: looked-at\n  check: none — the pin with #1\n"
            "  exit: other-side 2099-01-01 — set to its real state after the pin moved\n",
            encoding="utf-8")
        env = dict(os.environ, LEDGER_RECONCILE_PR_SHAS=str(shas))
        r = subprocess.run([sys.executable, SCRIPT, "--root", root, "--brief"], env=env,
                           capture_output=True, text=True, encoding="utf-8")
        out = r.stdout + r.stderr
        pm = next((l for l in out.splitlines() if "waiting for a pin" in l), "")
        ok("waits-met" in pm, "PIN-MET: every named PR is in the pin (head or merge commit an ancestor)", out)
        ok("follow-up-word" in pm, "PIN-MET: a hyphenated word before #N is no repo name (the follow-up #1)", out)
        for i, why in (("one-outside", "one PR outside the pin"), ("other-repo", "another repo's #N"), ("other-repo-spaced", "another repo's name, a space, then #N"),
                       ("no-pin-word", "no word pin"), ("unreadable", "an unreadable PR"),
                       ("ticked-pin", "a ticked entry"),
                       ("looked-at", "an exit dated on or after the pin's commit")):
            ok(i not in out, f"PIN-MET negative: {why} keeps the entry silent", out)
        (R / ".claude" / "rules" / "ledgers.json").write_text(
            json.dumps({"ledgers": ["docs/l.md"], "allowed": ["test"], "pin_repo": "nowhere"}), encoding="utf-8")
        r = subprocess.run([sys.executable, SCRIPT, "--root", root, "--brief"], env=env,
                           capture_output=True, text=True, encoding="utf-8")
        ok("waiting for a pin" not in r.stdout, "PIN-MET: no pin checkout, nothing measured", r.stdout)

    # PARKED (2026-11-02, agreed between the instances): an open `check: none` entry that holds a
    # command in backticks is named; a reason with a path or a name in backticks, a ticked entry and
    # a plain reason stay silent.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        json.dump({"ledgers": ["docs/l.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        (R / "docs" / "l.md").write_text(
            "- [ ] **parked** - derived (2026-11-02)\n  id: parked-grep\n  check: none - `grep -c Monitor core/x.cjs` > 0\n\n"
            "- [ ] **parked test** - derived (2026-11-02)\n  id: parked-test\n  check: none - `test -s core/y.md` once merged\n\n"
            "- [ ] **path only** - derived (2026-11-02)\n  id: path-reason\n  check: none - the text in `core/x.md` needs a reader, see `#315`\n\n"
            "- [ ] **plain reason** - derived (2026-11-02)\n  id: plain-reason\n  check: none - the operator decides\n\n"
            "- [x] **ticked** - derived (2026-11-02)\n  id: ticked-parked\n  check: none - `grep -c x core/z.md` = 1\n",
            encoding="utf-8")
        rc, out = run(root, "--ledger", "docs/l.md")
        pk = next((l for l in out.splitlines() if "park a command" in l), "")
        ok("parked-grep" in pk and "parked-test" in pk and pk.startswith("!! ledger: 2 "),
           "PARKED: two open entries with a command behind none are named", out)
        for i, why in (("path-reason", "a path and a PR number in backticks"), ("plain-reason", "a plain reason"),
                       ("ticked-parked", "a ticked entry")):
            ok(i not in pk, f"PARKED negative: {why} stays silent", out)

    # 2026-11-06 (operator, "Ja, Konvention + Lint + Migration"): one current exit per open entry.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        (R / "docs" / "x.md").write_text(
            "# x\n\n- [ ] **two exits** — derived (2026-11-06)\n  id: two-exits\n  check: none - x\n"
            "  exit: ai-does-it 2026-11-05 — old\n  exit: other-side 2026-11-06 — new\n\n"
            "- [ ] **one exit, history kept** — derived (2026-11-06)\n  id: one-exit\n  check: none - x\n"
            "  was-exit: ai-does-it 2026-11-05 — old\n  exit: other-side 2026-11-06 — new\n\n"
            "- [x] **done with two exits** — derived (2026-11-06)\n  id: done-two\n  check: none - x\n"
            "  exit: ai-does-it 2026-11-05\n  exit: done-already 2026-11-06\n", encoding="utf-8")
        json.dump({"ledgers": ["docs/x.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        me = next((l for l in out.splitlines() if "more than one current `exit:`" in l), "")
        ok("two-exits" in me, "an open entry with two exit lines is named", out)
        ok("one-exit" not in me, "negative control: one exit plus was-exit history stays silent", out)
        ok("done-two" not in me, "negative control: a ticked entry is not named", out)

    # 2026-11-08 (macOS instance): own work or a PR behind `check: none` is reported open after it shipped.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        (R / "docs" / "o.md").write_text(
            "- [ ] **own work** — derived (2026-11-08)\n  id: own-none\n  check: none - core PR\n"
            "  exit: ai-does-it 2026-11-08 — build it\n\n"
            "- [ ] **in a PR** — derived (2026-11-08)\n  id: pr-none\n  check: none - waits\n"
            "  was-exit: ai-does-it 2026-11-07\n  exit: in-pr 2026-11-08 o/r#5\n\n"
            "- [ ] **operator decides** — derived (2026-11-08)\n  id: op-none\n  check: none - a decision\n"
            "  was-exit: ai-does-it 2026-11-07\n  exit: operator-decision 2026-11-08\n\n"
            "- [ ] **own work with a check** — derived (2026-11-08)\n  id: own-check\n  check: test -f nothing-here\n"
            "  exit: ai-does-it 2026-11-08\n\n"
            "- [x] **ticked own work** — derived (2026-11-08)\n  id: own-done\n  check: none - x\n"
            "  exit: ai-does-it 2026-11-08\n", encoding="utf-8")
        json.dump({"ledgers": ["docs/o.md"], "allowed": ["test"]},
                  open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        rc, out = run(root, "--brief")
        ou = next((l for l in out.splitlines() if "AI's own work or a PR" in l), "")
        ok("own-none" in ou and "pr-none" in ou and ou.startswith("!! ledger: 2 "),
           "OWN-UNCHECKED: ai-does-it and in-pr behind check none are named", out)
        for i, why in (("op-none", "an operator decision (its history said ai-does-it)"),
                       ("own-check", "own work with a real check"), ("own-done", "a ticked entry")):
            ok(i not in ou, f"OWN-UNCHECKED negative: {why} stays silent", out)

    # MERGED-MAIN (2026-11-12, macOS instance): a check reading `core/` is red on the pin while the work is merged
    # on core main (a train merge, not pinned). Merged work is done in the core (operator, same day): it is named
    # as such, never as waiting; red on main as well stays red; the submodule's checkout never moves.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        g = lambda d, *a: subprocess.run(["git", "-C", str(d), "-c", "user.email=t@t", "-c", "user.name=t", *a],
                                         check=True, capture_output=True, text=True).stdout.strip()
        O, W, P = R / "origin.git", R / "work", R / "core"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(O)], check=True)
        subprocess.run(["git", "clone", "-q", str(O), str(W)], check=True, capture_output=True)
        (W / "base.md").write_text("base\n", encoding="utf-8")
        g(W, "add", "base.md")
        g(W, "commit", "-q", "--no-verify", "-m", "base")
        g(W, "push", "-q", "--no-verify", "origin", "HEAD:main")
        subprocess.run(["git", "clone", "-q", str(O), str(P)], check=True, capture_output=True)
        pinned = g(P, "rev-parse", "HEAD")
        (W / "feature.md").write_text("new-flag\n", encoding="utf-8")
        g(W, "add", "feature.md")
        g(W, "commit", "-q", "--no-verify", "-m", "merged on main")
        g(W, "push", "-q", "--no-verify", "origin", "HEAD:main")
        merged = g(W, "rev-parse", "HEAD")
        (R / "elsewhere").mkdir()
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        json.dump({"ledgers": ["docs/m.md"]}, open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8"))
        (R / "docs" / "m.md").write_text(
            "- [ ] **merged, not pinned** — derived (2026-11-12)\n  id: on-main\n  check: grep -q new-flag core/feature.md\n\n"
            f"- [ ] **ancestor on main** — derived (2026-11-12)\n  id: on-main-git\n  check: git -C core merge-base --is-ancestor {merged} HEAD\n\n"
            "- [ ] **not built anywhere** — derived (2026-11-12)\n  id: nowhere\n  check: test -f core/never-built\n\n"
            "- [ ] **not the core** — derived (2026-11-12)\n  id: not-core\n  check: test -f elsewhere/feature.md\n\n"
            "- [x] **ticked, merged on main** — derived (2026-11-12)\n  id: ticked-on-main\n  check: grep -q new-flag core/feature.md\n\n"
            "- [x] **ticked, gone everywhere** — derived (2026-11-12)\n  id: ticked-nowhere\n  check: test -f core/never-built\n",
            encoding="utf-8")
        rc, out = run(root, "--brief")
        mm = next((l for l in out.splitlines() if "merged in core main, not pinned" in l), "")
        reg = next((l for l in out.splitlines() if "whose check fails" in l), "")
        ok("on-main" in mm and "on-main-git" in mm and mm.startswith("!! ledger: 2 "),
           "MERGED-MAIN: red on the pin, green on core main (a file check and a git -C core check)", out)
        ok("nowhere" not in mm and "not-core" not in mm, "MERGED-MAIN negative: red on main too / not a core check stays out", out)
        ok("waiting" not in mm and "on-main" not in next((l for l in out.splitlines() if "done but still open" in l), ""),
           "MERGED-MAIN is its own state, neither DONE-OPEN nor waiting", out)
        ok("ticked-nowhere" in reg and "ticked-on-main" not in reg,
           "a ticked entry green on main is not REGRESSED; red on main too still is", out)
        ok(g(P, "rev-parse", "HEAD") == pinned, "the submodule's checkout did not move")
        ok(len(g(P, "worktree", "list").splitlines()) == 1
           and not list((R / ".claude-state").glob("ledger-reconcile-main-*")), "the temporary worktree is removed")
        res = json.loads((R / ".claude-state" / "ledger-reconcile.json").read_text(encoding="utf-8"))
        ok({"on-main", "on-main-git"} <= {d.get("id") for d in res.get("done_open", [])},
           "MERGED-MAIN rows reach ledger-reconcile.json for open-items (tick it)", json.dumps(res))
        ok(res.get("regressed") == ["ticked-nowhere"],
           "REGRESSED rows reach ledger-reconcile.json for the core check (C5); a ticked entry green on main does not",
           json.dumps(res))
        # Leftovers of an earlier run are swept (review 2026-11-13, Windows instance): a killed run's registered
        # worktree and a locked close's plain folder go; a live, young run's folder stays (negative control).
        dead = subprocess.Popen([sys.executable, "-c", ""])
        dead.wait()
        st = R / ".claude-state"
        killed = st / f"ledger-reconcile-main-{dead.pid}"
        g(P, "worktree", "add", "-q", "--detach", str(killed), "HEAD")
        locked = st / "ledger-reconcile-main-999999"
        locked.mkdir()
        (locked / "held.txt").write_text("x\n", encoding="utf-8")
        live = st / f"ledger-reconcile-main-{os.getpid()}"
        live.mkdir()
        old = time.time() - 7200
        os.utime(killed, (old, old))
        os.utime(locked, (old, old))
        ok(len(g(P, "worktree", "list").splitlines()) == 2, "sweep setup: a leftover worktree is registered")
        rc, out = run(root, "--brief")
        ok(len(g(P, "worktree", "list").splitlines()) == 1 and not killed.exists() and not locked.exists(),
           "a killed run's worktree and a locked close's folder are swept", g(P, "worktree", "list"))
        ok(live.exists(), "sweep negative: a live, young run's folder stays")
        shutil.rmtree(live, ignore_errors=True)
        # Once the pin carries it, the same entry is DONE-OPEN (it was red before: seen memory, not UNPROVEN).
        g(P, "pull", "-q", "--ff-only", "origin", "main")
        rc, out = run(root, "--brief")
        ok("merged in core main" not in out and "on-main" in next((l for l in out.splitlines() if "done but still open" in l), ""),
           "after the pin moved: DONE-OPEN, no longer MERGED-MAIN", out)
        # core/ on the train, ahead of main (2026-12-22): a text to be removed came with the train, so main lacks it.
        (P / "late.md").write_text("late-sentence\n", encoding="utf-8")
        g(P, "add", "late.md")
        g(P, "commit", "-q", "--no-verify", "-m", "only on the train")
        (R / "docs" / "m.md").write_text(
            "- [ ] **take the sentence out** - derived (2026-12-22)\n  id: late-out\n  check: ! grep -q late-sentence core/late.md\n",
            encoding="utf-8")
        rc, out = run(root, "--brief")
        ok("late-out" not in out, "MERGED-MAIN negative: main holds nothing beyond core/, green there is an older state", out)

    # OS-18: the Windows launch of the --cached background run is windowless (CREATE_NO_WINDOW), never
    # console-less (the detach flag) - there every gh/git child opened a terminal window (2026-11-25).
    # The detach flag is built from two parts so this fixture is no site of the OS-18 search itself.
    src = pathlib.Path(SCRIPT).read_text(encoding="utf-8")
    launch = next((l for l in src.splitlines() if 'kw["creationflags"] =' in l and "0x00000200" in l), "")
    detach = "0x0000000" + "8"
    ok("0x08000000" in launch and detach not in launch,
       "background run on Windows starts with CREATE_NO_WINDOW, not the detach flag", launch)

    # FORM-ONLY (audit of the checks 2026-11-30): a word or file probe is no proof of delivery for an entry whose
    # exit says the delivery is the AI's own work or a PR. Open: named, not run, never DONE-OPEN. Ticked: counted by
    # --form-report. Controls both ways: the same probe on an entry that claims no delivery, a run, a merge, form-ok.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "marker-present").write_text("x\n", encoding="utf-8")
        (R / "run-check.sh").write_text("exit 0\n", encoding="utf-8")
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        (R / "docs" / "orders.md").write_text("""# Orders
- [ ] **gate built** (2026-11-30)
  id: form-open-own
  exit: ai-does-it 2026-11-30
  check: test -f marker-present && grep -q x marker-present

- [ ] **gate built, probe is red** (2026-11-30)
  id: form-open-red
  exit: in-pr 2026-11-30
  check: test -f marker-absent

- [ ] **gate built, asked of git** (2026-11-30)
  id: form-open-git
  exit: ai-does-it 2026-11-30
  check: git -C core grep -q word origin/main -- helpers/x.cjs

- [ ] **rule line written** (2026-11-30)
  id: form-ok-declared
  exit: ai-does-it 2026-11-30
  form-ok: the delivery is this one rule line, nothing runs
  check: test -f marker-present

- [ ] **form-ok without a reason** (2026-11-30)
  id: form-ok-empty
  exit: ai-does-it 2026-11-30
  form-ok:
  check: test -f marker-present

- [ ] **waits for a device** (2026-11-30)
  id: form-open-later
  exit: later-at-system 2026-11-30
  check: test -f marker-present

- [ ] **proved by a run** (2026-11-30)
  id: run-open-own
  exit: ai-does-it 2026-11-30
  check: test -f marker-present && bash run-check.sh

- [ ] **proved by the merge** (2026-11-30)
  id: merge-open-own
  exit: in-pr 2026-11-30
  check: git merge-base --is-ancestor HEAD HEAD

- [x] **ticked on a word** (2026-11-30)
  id: form-ticked-own
  exit: ai-does-it 2026-11-30
  check: test -f marker-present

- [x] **ticked as done already, on a word** (2026-11-30)
  id: form-ticked-done-already
  exit: done-already 2026-11-30
  check: grep -q x marker-absent

- [x] **ticked without an exit line, on a word** (2026-11-30)
  id: form-ticked-no-exit
  check: ls marker-present

- [x] **dropped** (2026-11-30)
  id: form-ticked-drop
  exit: drop 2026-11-30 superseded
  check: test -f marker-present

- [x] **ticked, the text is the delivery** (2026-11-30)
  id: form-ticked-ok
  exit: done-already 2026-11-30
  form-ok: a document, read by people
  check: test -f marker-present

- [x] **ticked on a run** (2026-11-30)
  id: run-ticked
  exit: ai-does-it 2026-11-30
  check: test -f marker-present && bash run-check.sh
""", encoding="utf-8")
        with open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8", newline="\n") as fh:
            json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 2, "budget_s": 30,
                       "allowed": ["test", "grep", "ls", "sleep", "git grep", "git merge-base", "bash"]}, fh)
        subprocess.run(["git", "init", "-q", root], capture_output=True)
        subprocess.run(["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q",
                        "--allow-empty", "-m", "c"], capture_output=True)
        rc, out = run(root, "--brief")
        fo = next((l for l in out.splitlines() if "only a word or file" in l), "")
        do = next((l for l in out.splitlines() if "done but still open" in l), "")
        up = next((l for l in out.splitlines() if "green from its first run" in l), "")
        ok("form-open-own" in fo and "form-open-red" in fo and "form-open-git" in fo,
           "FORM-ONLY: an open own-work entry on test/grep/git grep alone is named", out)
        ok("form-open-own" not in do and "form-open-own" not in up,
           "FORM-ONLY: its green probe is neither DONE-OPEN nor UNPROVEN - it is no proof", out)
        ok("form-ok-empty" in fo, "FORM-ONLY: `form-ok:` without a reason declares nothing", out)
        ok("form-ok-declared" not in fo, "FORM-ONLY control: `form-ok: <why>` lets the probe count", out)
        ok("form-open-later" not in fo, "FORM-ONLY control: an entry whose exit claims no delivery keeps its probe", out)
        ok("run-open-own" not in fo and "merge-open-own" not in fo,
           "FORM-ONLY control: a check with a run in it, and the merge, are proofs", out)
        ok("form-ticked" not in fo, "FORM-ONLY names open entries only - ticked ones are the report's", out)
        # Windows review of #731 (2026-12-02): three more word-or-file probes passed as proof of delivery
        import importlib.util
        spec = importlib.util.spec_from_file_location("lr", SCRIPT)
        lr = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lr)
        for cmd in ("git show HEAD:docs/x.md | grep -q word", "git rev-parse --verify HEAD:docs/x.md",
                    "gh pr view 5 --json title | grep -q word", "gh pr view 5 --json title,body | grep -q x"):
            ok(lr.form_only(cmd), f"form_only: `{cmd}` is a word-or-file probe")
        # audit-audit 2026-12-14 AA-2: the list is positive - any head that runs no program from a file is a form
        for cmd in ("rg -q word x.cjs", "echo done", "true", "sed -n 1p x.cjs", "find scripts -name x.cjs",
                    "jq -e .fixed state.json", "test -f a && sleep 0", "python3 -c 'print(1)'", "node -e 1",
                    "bash -c 'grep -q x y'", "curl -s https://example.org | grep -q x",
                    # Windows review of #1069: a clustered or later inline flag is still inline text
                    "bash -lc 'grep -q x y'", "sh -ec 'true'", "python3 -I -c 'print(1)'", "pwsh -Command Get-Date",
                    "node -pe 1", "powershell -c 'x'",
                    # review of #1069 (follow-up): an option's argument no longer ends the scan; python clusters with
                    # c; PowerShell 5.1 runs a positional argument and accepts prefixes; ruby -e, deno eval; a remote
                    # check is read like a local one
                    "python3 -X utf8 -c 'print(1)'", "python3 -W ignore -c 'print(1)'", "bash -o pipefail -c 'true'",
                    "python3 -Ic 'print(1)'", "python -Sc 'print(1)'", "node -r dotenv/config -e 1",
                    "powershell Get-Date", "powershell -Comm Get-Date", "powershell -e ZQBjAGgAbwA=",
                    "powershell -ExecutionPolicy Bypass -Command Get-Date", "pwsh -co Get-Date", "pwsh -enc ZQBjAGgAbwA=",
                    "ruby -e 'puts 1'", "deno eval 'console.log(1)'", "ssh host 'grep -q x y'",
                    "/usr/bin/grep -q x y", "sudo -u root grep -q x y",
                    # review of #1095: a relative path to a document is no program; a quoted spaced program path
                    "grep -q x docs/x.md", "docs/x.md", "./README.md", '"C:\\Program Files\\nodejs\\node.exe" -e 1',
                    # review of #1095 at 680de967: an interpreter by relative path keeps its inline flag; --test after
                    # inline text is that program's argv
                    ".venv/bin/python -c 1", "./node_modules/.bin/node -e 1", "node -e 1 --test",
                    # audit-audit 2026-12-21 AA-6: a mention in a PR's text, a git call that always exits 0, a JSON parse
                    "gh pr list -R o/r --limit 100 --state merged --search '\"my-id\" in:body' --json number --jq length | grep -qvx 0",
                    "gh pr list --limit 100 --search 'my-id in:title' --json number", "grep -q x y.cjs && git status",
                    "git -C core status --porcelain", "python3 -m json.tool state.json"):
            ok(lr.form_only(cmd), f"form_only (positive list): `{cmd}` runs nothing from a file")
        for cmd in ("bash scripts/test-x.sh", "python3 scripts/x.py --check", "X=1 node helpers/x.cjs --check",
                    "timeout 30 bash run.sh", "test -f a && python3 check.py",
                    # Windows review of #1069: a script executed directly, an interpreter by path or .exe, -File
                    "./x.sh", "scripts/x.sh", "core/scripts/x.py --check", "python.exe scripts/x.py",
                    "bash.exe scripts/x.sh", "C:\\Python\\python.exe x.py", "powershell -File x.ps1",
                    "python3 -I scripts/x.py",
                    # review of #1069 (follow-up): wrappers with options, sudo, a path without an extension, bare
                    # pytest/make, ruby/deno, pwsh's positional file, a remote run, -m is a module run
                    "timeout -s KILL 30 bash run.sh", "env -i bash run.sh", "sudo -u ci python3 scripts/x.py",
                    "nice -n 5 make check", "./scripts/brain-selftest", "scripts/run --all", "pytest", "make",
                    "ruby scripts/x.rb", "deno run scripts/x.ts", "pwsh scripts/x.ps1",
                    "ssh -p 22 host bash scripts/x.sh", "python3 -X utf8 scripts/x.py", "python3 -m pytest",
                    # review of #1095: PowerShell's positional script path and two-letter aliases; python's attached
                    # option arguments; wrappers by path and clusters; ssh -e and --; node --test
                    "powershell ./x.ps1", "powershell -ep Bypass -File x.ps1", "powershell -w hidden -File x.ps1",
                    "python -mcompileall scripts", "python3 -Wdefault::ResourceWarning x.py",
                    "python -Wignore::DeprecationWarning x.py", "python -Xpycache_prefix=/tmp x.py",
                    "/usr/bin/env bash x.sh", "/usr/bin/timeout 30 bash x.sh", "sudo -iu ci bash x.sh",
                    "ssh -e none host bash x.sh", "ssh host -- bash x.sh", "node --test",
                    '"C:\\Program Files\\nodejs\\node.exe" scripts/x.cjs',
                    # review of #1095 at 680de967: the same interpreters with a script stay runs
                    ".venv/bin/python scripts/x.py", "./node_modules/.bin/node scripts/x.cjs", "node --test --watch",
                    # audit-audit 2026-12-21 AA-6: the answer of a running service
                    "curl -s -o /dev/null -w '%{http_code}' https://example.org/x | grep -qx 200"):
            ok(not lr.form_only(cmd), f"form_only control: `{cmd}` runs a program from a file")
        ok(not lr.form_ok({"fields": {"form-ok": "ja!"}}) and lr.form_ok({"fields": {"form-ok": "the rule line is the delivery"}}),
           "form-ok: three characters declare nothing, a reason does")
        for cmd in ("gh pr view 5 --json state | grep -q MERGED", "gh pr list --limit 100 --state open --json number --jq length | grep -qx 0",
                    "git show HEAD --stat", "git merge-base --is-ancestor a b"):
            ok(not lr.form_only(cmd), f"form_only control: `{cmd}` reads a merge, a commit or an ancestry - no form probe")
        rc, out = run(root, "--ids", "form-open-own,run-open-own,form-ok-declared")
        res = json.loads(out)
        ok(res == {"form-open-own": "form-only", "run-open-own": "pass", "form-ok-declared": "pass"},
           "--ids: a form-only proof is 'form-only', never 'pass'", out)
        rc, out = run(root, "--form-report")
        t = [l for l in out.splitlines() if l.startswith("  ticked")]
        ok(rc == 1 and len(t) == 3 and all(any(i in l for l in t) for i in
                                           ("form-ticked-own", "form-ticked-done-already", "form-ticked-no-exit")),
           "--form-report: three ticked entries that claim a delivery stand on a probe - exit 1", out)
        ok(not any(i in out for i in ("form-ticked-drop", "form-ticked-ok", "run-ticked")),
           "--form-report control: a dropped entry, a form-ok one and a run are not counted", out)
        ok("3 ticked" in out and "4 open" in out and "2 more declare `form-ok`" in out,
           "--form-report: the closing line counts ticked, open and declared", out)
        text = (R / "docs" / "orders.md").read_text(encoding="utf-8")
        for i in ("form-ticked-own", "form-ticked-done-already", "form-ticked-no-exit"):
            text = text.replace(f"  id: {i}\n", f"  id: {i}\n  form-ok: fixture, declared on purpose\n")
        (R / "docs" / "orders.md").write_text(text, encoding="utf-8")
        rc, out = run(root, "--form-report")
        ok(rc == 0 and "0 ticked" in out, "--form-report: with every ticked one declared or proved it is 0 - exit 0", out)
        os.remove(R / ".claude" / "rules" / "ledgers.json")
        rc, out = run(root, "--form-report")
        ok(rc == 2 and "NOT counted" in out, "--form-report without registered ledgers is 'not counted', never 0", out)

    # The network never costs a local check its run (audit of the checks 2026-11-30: 60 `gh` checks and 58 pin
    # lookups, one after the other, used up the budget and 105 checks - most of them local - were "not reached").
    # A fake `gh` that takes a second: six network checks stand BEFORE one local check, the budget fits three in a row.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "marker-present").write_text("", encoding="utf-8")
        (R / "docs").mkdir()
        (R / "bin").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        with open(R / "bin" / "gh", "w", encoding="utf-8", newline="\n") as fh:
            fh.write('#!/bin/sh\necho "$*" >> "$GH_LOG"\ncase "$1 $2" in\n  "pr list") cat "$GH_LIST";;\n'
                     '  "pr view") sleep 1; echo \'{"state":"MERGED"}\';;\nesac\n')
        os.chmod(R / "bin" / "gh", 0o755)
        net = "".join(f"- [ ] **merged {i}** (2026-11-30)\n  id: net-{i}\n  check: gh pr view {i} --json state | grep -q MERGED\n\n"
                      for i in range(1, 7))
        (R / "docs" / "orders.md").write_text(
            net + "- [ ] **local** (2026-11-30)\n  id: local-behind\n  check: test -f marker-present\n", encoding="utf-8")
        with open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8", newline="\n") as fh:
            json.dump({"ledgers": ["docs/orders.md"], "timeout_s": 2, "budget_s": 5,
                       "allowed": ["test", "grep", "gh pr view"]}, fh)
        env = dict(os.environ, PATH=str(R / "bin") + os.pathsep + os.environ.get("PATH", ""), GH_LOG=str(R / "gh.log"))
        r = subprocess.run([sys.executable, SCRIPT, "--root", root, "--brief"], env=env,
                           capture_output=True, text=True, encoding="utf-8")
        out = r.stdout + r.stderr
        do = next((l for l in out.splitlines() if "done but still open" in l), "")
        ok("local-behind" in do, "a local check behind six network checks is reached - local checks run first", out)
        ok("not reached" not in out, "the six network checks run several at a time and all fit the budget", out)
        ok("7 entr" in do, "all seven verdicts are judged (six network, one local)", out)
        calls = (R / "gh.log").read_text(encoding="utf-8").splitlines() if (R / "gh.log").exists() else []
        ok(len(calls) == 6, "each network check ran once", "\n".join(calls))

    # The pin lookups read the PR list ONCE per run instead of one `gh pr view` per PR. POSIX only: the lookup starts
    # `gh` from Python, and a shell script is no program Windows can start that way (the list call itself is the same
    # on every OS; the Windows job runs every other case of this suite).
    if os.name == "nt":
        print("  --   pin lookups through one PR list: not run on Windows (the fake gh is a shell script)")
    else:
        with tempfile.TemporaryDirectory() as root:
            R = pathlib.Path(root)
            P = R / "core"
            P.mkdir()
            g = ["git", "-C", str(P), "-c", "user.email=t@t", "-c", "user.name=t"]
            subprocess.run(g[:3] + ["init", "-q", "-b", "main"], check=True)
            (P / "a").write_text("a", encoding="utf-8")
            subprocess.run(g[:3] + ["add", "a"], check=True)
            subprocess.run(g + ["commit", "-qm", "in pin"], check=True)
            inside = subprocess.run(g[:3] + ["rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
            (R / "docs").mkdir()
            (R / "bin").mkdir()
            (R / ".claude" / "rules").mkdir(parents=True)
            with open(R / "bin" / "gh", "w", encoding="utf-8", newline="\n") as fh:
                fh.write('#!/bin/sh\necho "$*" >> "$GH_LOG"\ncase "$1 $2" in\n  "pr list") cat "$GH_LIST";;\n'
                         '  "pr view") echo \'{"headRefOid":"' + "0" * 40 + '","mergeCommit":null}\';;\nesac\n')
            os.chmod(R / "bin" / "gh", 0o755)
            with open(R / "list.json", "w", encoding="utf-8", newline="\n") as fh:
                json.dump([{"number": 1, "headRefOid": inside, "mergeCommit": None},
                           {"number": 2, "headRefOid": "1" * 40, "mergeCommit": None},
                           {"number": 3, "headRefOid": "2" * 40, "mergeCommit": {"oid": inside}}], fh)
            with open(R / ".claude" / "rules" / "ledgers.json", "w", encoding="utf-8", newline="\n") as fh:
                json.dump({"ledgers": ["docs/l.md"], "allowed": ["test"]}, fh)
            (R / "docs" / "l.md").write_text(
                "- [ ] **one** (2026-11-02)\n  id: list-met-head\n  check: none — waits for the pin that carries #1\n\n"
                "- [ ] **three** (2026-11-02)\n  id: list-met-merge\n  check: none — waits for the pin that carries #3\n\n"
                "- [ ] **two** (2026-11-02)\n  id: list-one-outside\n  check: none — after the Pin with agent-brain#1 and #2\n\n"
                "- [ ] **nine** (2026-11-02)\n  id: list-not-listed\n  check: none — the pin with #9\n", encoding="utf-8")
            env = dict(os.environ, PATH=str(R / "bin") + os.pathsep + os.environ.get("PATH", ""),
                       GH_LOG=str(R / "gh.log"), GH_LIST=str(R / "list.json"))
            env.pop("LEDGER_RECONCILE_PR_SHAS", None)
            r = subprocess.run([sys.executable, SCRIPT, "--root", root, "--brief"], env=env,
                               capture_output=True, text=True, encoding="utf-8")
            out = r.stdout + r.stderr
            pm = next((l for l in out.splitlines() if "waiting for a pin" in l), "")
            ok("list-met-head" in pm and "list-met-merge" in pm,
               "pin lookups: a PR's head or merge commit from the ONE list call counts", out)
            ok("list-one-outside" not in pm and "list-not-listed" not in pm,
               "pin lookups control: a PR outside the pin, and one the list does not carry, keep the entry silent", out)
            calls = (R / "gh.log").read_text(encoding="utf-8").splitlines() if (R / "gh.log").exists() else []
            ok(sum(c.startswith("pr list") for c in calls) == 1, "pin lookups: the PR list is read once per run", "\n".join(calls))
            ok([c for c in calls if c.startswith("pr view")] == ["pr view 9 --json headRefOid,mergeCommit"],
               "pin lookups: only the PR the list does not carry is asked for by itself", "\n".join(calls))

    # A bold id (`**id: x**` on the entry line) and a hand run with --ledger (2026-12-12, macOS instance): the bold
    # entry carried no id, so --ids found nothing; --ledger skipped ledgers.json and judged by the core default list,
    # naming a check "refused" that the brain allows. `sleep 0` is outside the core default, inside this config.
    with tempfile.TemporaryDirectory() as root:
        R = pathlib.Path(root)
        (R / "docs").mkdir()
        (R / ".claude" / "rules").mkdir(parents=True)
        (R / ".claude" / "rules" / "ledgers.json").write_text(
            json.dumps({"ledgers": ["docs/l.md"], "allowed": ["test", "sleep"]}), encoding="utf-8")
        (R / "docs" / "l.md").write_text(
            "- [ ] **id: bold-one** (live 2026-12-10) · class: todo · reach: project\n  check: sleep 0\n\n"
            "- [ ] **plain** (2026-12-12)\n  id: plain-two\n  check: test -f nowhere\n", encoding="utf-8")
        rc, out = run(root, "--ids", "bold-one,plain-two")
        got = json.loads(out.strip() or "{}")
        ok(got.get("bold-one") == "pass", "bold id: --ids finds an entry whose id stands as **id: x**", out)
        ok(got.get("plain-two") == "fail", "bold id control: a plain id line still reads, its red check stays red", out)
        rc, out = run(root, "--ledger", "docs/l.md")
        ok("refused" not in out, "--ledger: the brain's ledgers.json `allowed` still applies to a hand run", out)
        (R / ".claude" / "rules" / "ledgers.json").write_text(
            json.dumps({"ledgers": ["docs/l.md"], "allowed": ["test"]}), encoding="utf-8")
        rc, out = run(root, "--ledger", "docs/l.md")
        ok("refused" in out, "--ledger control: a command the config does not allow is still refused", out)

    print()
    if fails:
        print(f"ledger-reconcile-test: {fails} FAILURE(S)")
        return 1
    print("ledger-reconcile-test: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
