#!/usr/bin/env python3
"""Fixture test: a session-start reporting duty is an open point, never only a report (scripts/start-findings.py,
scripts/open-items.py, helpers/start-findings-wrap.sh).

The order (operator 2026-12-08, translated): "reporting duties of the session start must not only be reported and left;
every reporting duty belongs to the open points; they must not drown or wander from session to session, always only
reported; a red self-test is a need to act, not to report". Measured the same day on the macOS instance: a self-test
finding back 19 times after a prose "handled", a deadline 18 times. Cases, on the SHAPE of that state (the keys a real
state file holds, including the legacy `last_handled` and `reopened` of prose marks):
  1. prose alone is refused for a defect; machine evidence is taken; a check that does not pass is refused
  2. evidence handled + still printed at the next start = a failed fix, the evidence named
  3. a defect seen on 3+ days, or with a failed fix, is an open item in open-items.py (owner ai), with its age;
     a handled claim not yet judged is not
  4. a state (a second session, a deadline ahead) is never handled, is shown with its age and what ends it, never an item
  5. from two failed fixes on, only a root-cause entry (register:) is taken
  6. the wrapper: another hook's lines are recorded under their source, closed only by their own source, stderr lifted
  7. a wrapped command that fails or cannot start leaves a kept finding of its source, never silence, and closes none
     of the source's earlier findings (the `bash <script>` form and the PATH order: scripts/test-start-findings-wrap.sh)
Run against another tree for the red side: START_FINDINGS_SCRIPTS=<dir with start-findings.py, open-items.py ...>.
A real state file can be replayed (copied, never edited): START_FINDINGS_LIVE=<path to .claude-state/start-findings.json>.
Usage: python3 scripts/start-findings-duties-test.py (exit 0 = pass)
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(os.environ.get("START_FINDINGS_SCRIPTS") or Path(__file__).resolve().parent)
fails = 0


def ok(cond, name):
    global fails
    print(f"  {'OK ' if cond else 'FAIL'} {name}")
    if not cond:
        fails += 1


def run(root, args, body="", day="2026-12-08", env=None):
    e = dict(os.environ)
    e.pop("BOOTUP_FULL_FINDINGS", None)
    e["START_FINDINGS_TODAY"] = day
    e.update(env or {})
    p = subprocess.run([sys.executable, str(root / "core" / "scripts" / "start-findings.py"), "--root", str(root), *args],
                       input=body, capture_output=True, text=True, encoding="utf-8", env=e)
    return p.returncode, p.stdout, p.stderr


def record(root, session, body, day, source=None):
    args = ["record", "--hook-input", json.dumps({"session_id": session})] + (["--source", source] if source else [])
    return run(root, args, body, day)


def state(root):
    return json.loads((root / ".claude-state" / "start-findings.json").read_text(encoding="utf-8"))


def open_items(root):
    p = subprocess.run([sys.executable, str(root / "core" / "scripts" / "open-items.py"), "--owner", "", "--repo",
                        str(root / "nomem"), "--root", str(root), "--hook-input", "{}"],
                       capture_output=True, text=True, encoding="utf-8",
                       env={**os.environ, "CLAUDE_PROJECT_DIR": str(root), "OPEN_ITEMS_GH_CACHE_TTL": "0"})
    return p.stdout + p.stderr


# The live state's shape (keys of the macOS instance's file, 2026-12-08), texts made generic: a self-test finding
# marked handled in prose and back 19 times, a deadline ahead, a second session, a 13-alpha line.
SELFTEST = "brain-check: needs a look"
DEADLINE = "deadline 2026-12-10 in 2 d (a lab watcher: week 4) — docs/business/deadlines.md"
SESSIONS = "3 sessions in /brain — follow the collision rules: commit after every block, NEVER force-push, hand off via a memory note"
ALPHAS = "local machinery: 13 alpha(s) past their date, still wired: a.cjs (until 2026-12-07), b.cjs (until 2026-12-07) — merge, extend with a reason, or unwire"


def shaped(sf):
    def e(text, days, sessions, reopened, last_how):
        k = sf.fid("!! " + text)
        return k, {"id": k, "first_seen": "2026-11-17T18:31:50Z", "sessions_seen": sessions, "text": text, "owner": "ai",
                   "days_seen": days, "last_day": "2026-12-07", "last_seen": "2026-12-07T07:39:10Z", "detail": [],
                   "reopened": reopened, "last_handled": {"handled_at": "2026-12-06T20:14:44Z", "handled_by": "ai",
                                                          "handled_how": last_how, "handled_session": "old-session"}}
    out = {}
    for t, d, s, r, h in ((SELFTEST, 18, 114, 19, "decided the friction candidate"), (DEADLINE, 17, 116, 18, "checked"),
                          (SESSIONS, 10, 61, 13, "the other one is a topic session"), (ALPHAS, 14, 66, 3, "dates moved")):
        k, v = e(t, d, s, r, h)
        out[k] = v
    return {"findings": out, "last_session": "old-session"}


def tree(tmp):
    root = Path(tmp) / "brain"
    (root / "core" / "scripts").mkdir(parents=True)
    (root / ".claude" / "rules").mkdir(parents=True)
    (root / ".claude-state").mkdir(parents=True)
    (root / "nomem" / ".git").mkdir(parents=True)
    for f in ("start-findings.py", "start-findings-kinds.json", "open-items.py", "instance_key.py", "project_dir.py",
              "shared_answers.py", "shared_channels.py", "ledger-reconcile.py", "eco_owner.py", "merge_ready.py"):
        if (HERE / f).is_file():
            shutil.copy(HERE / f, root / "core" / "scripts" / f)
    (root / ".claude" / "rules" / "ledgers.json").write_text('{"ledgers": []}\n', encoding="utf-8")
    return root


def body(*lines):
    return "\n".join(["=== BOOTUP ===", *(f"!! {l}" for l in lines), "=== END BOOTUP ==="]) + "\n"


def main():
    import importlib.util
    with tempfile.TemporaryDirectory() as tmp:
        root = tree(tmp)
        spec = importlib.util.spec_from_file_location("sf", root / "core" / "scripts" / "start-findings.py")
        sf = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sf)
        live = os.environ.get("START_FINDINGS_LIVE")
        sp = root / ".claude-state" / "start-findings.json"
        if live:
            shutil.copy(live, sp)  # a copy: the live file is never touched
            print(f"  (replaying a copy of {live})")
        else:
            sp.write_text(json.dumps(shaped(sf), indent=1) + "\n", encoding="utf-8")
        k_self, k_dead, k_ses = sf.fid("!! " + SELFTEST), sf.fid("!! " + DEADLINE), sf.fid("!! " + SESSIONS)
        k_alpha = sf.fid("!! " + ALPHAS)

        if not live:
            oi = open_items(root)
            ok(f"finding/{k_self}" in oi and f"finding/{k_ses}" not in oi,
               "4. an entry an older script wrote (no kind yet) is judged by its text: the state is no item")

        # The start of today prints all four again.
        _, out, _ = record(root, "s-today", body(SELFTEST, DEADLINE, SESSIONS, ALPHAS), "2026-12-08")
        st = state(root)["findings"]
        ok(st[k_dead].get("kind") == "state" and st[k_ses].get("kind") == "state", "4. a deadline ahead and a second session are states")
        ok(st[k_self].get("kind") == "defect" and st[k_alpha].get("kind") == "defect", "   a red self-test and 13 expired alphas are defects")
        ok(f"[finding-state] {k_dead} since 20" in out and " days): " in out and "ends when:" in out,
           "4. a state is shown with its age and the action that ends it")
        ok(f"[finding|loud] {k_self}" in out and "[open item]" in out, "3. the self-test defect, seen on 19 days, is shown as an open item")

        # 1. prose alone is refused
        rc, _, err = run(root, ["handled", k_self, "--how", "decided the friction candidate"])
        ok(rc != 0 and "prose alone is refused" in err, "1. prose alone is refused for a defect")
        rc, _, err = run(root, ["handled", k_dead, "--evidence", "register:x-1"])
        ok(rc != 0 and "is a state" in err, "4. a state is never handled, even with evidence")
        rc, _, err = run(root, ["handled", k_self, "--evidence", "pr:not a pr"])
        ok(rc != 0 and "not a valid pr" in err, "1. evidence that is no machine reference is refused")
        rc, _, err = run(root, ["handled", k_self, "--evidence", "check:rm -rf x"])
        ok(rc != 0 and "allow list" in err, "1. a check that could write is refused")

        # 3. open items: the escalated defects, owner ai, with age; no state
        oi = open_items(root)
        ok(f"finding/{k_self}" in oi and "[finding|ai]" in oi, "3. the defect seen on 3+ days is an open item of open-items.py (owner ai)")
        ok(f"finding/{k_dead}" not in oi and f"finding/{k_ses}" not in oi, "4. a state is never an open item")
        ok(f"seen on {state(root)['findings'][k_self]['days_seen']} days" in oi, "3. the item carries its age")

        rc, _, err = run(root, ["handled", k_self, "--evidence", "pr:example/core#1", "--how", "the check keyed per failing test"])
        ok(rc == 0, "1. machine evidence is taken")
        oi = open_items(root)
        ok(f"finding/{k_self}" not in oi, "3. a claim the next start has not judged yet is no open item")

        # 2. the next start still prints it: the fix failed
        _, out, _ = record(root, "s-next", body(SELFTEST, DEADLINE, ALPHAS), "2026-12-09")
        e = state(root)["findings"][k_self]
        ok(e.get("failed_fixes") == 1 and e["failed"][-1]["evidence"] == ["pr:example/core#1"],
           "2. evidence handled + still printed at the next start = a failed fix, the evidence named")
        ok("1 failed fix(es), last evidence pr:example/core#1" in out, "2. the brief view names the failed fix and its evidence")
        oi = open_items(root)
        ok(f"finding/{k_self}" in oi and "1 failed fix(es)" in oi, "3. a failed fix is an open item again, naming it")
        ok(state(root)["findings"][k_ses].get("closed_at"), "   a state that ended (the second session left) is closed")

        # 5. two failed fixes: only a root-cause entry
        run(root, ["handled", k_self, "--evidence", "pr:example/core#2"])
        record(root, "s-third", body(SELFTEST), "2026-12-10")
        rc, _, err = run(root, ["handled", k_self, "--evidence", "pr:example/core#3"])
        ok(rc != 0 and "register:" in err, "5. after two failed fixes a claim without a root-cause entry is refused")
        rc, _, _ = run(root, ["handled", k_self, "--evidence", "register:rc-selftest", "--evidence", "pr:example/core#3"])
        ok(rc == 0, "5. with the root-cause entry it is taken")

        # 6. the wrapper: another hook's findings under their source
        OTHER = "backup: the newest backup is 9 days old"
        _, out, _ = record(root, "s-third", body(OTHER), "2026-12-10", source="instance-backup")
        k_other = sf.fid("!! " + OTHER)
        e = state(root)["findings"].get(k_other) or {}
        ok(e.get("source") == "instance-backup", "6. a further hook's line is recorded under its source")
        ok(not state(root)["findings"][k_self].get("closed_at"), "6. a further hook closes none of the bootup's findings")
        record(root, "s-fourth", body(SELFTEST), "2026-12-11")
        ok(not state(root)["findings"].get(k_other, {"closed_at": "missing"}).get("closed_at"), "6. the bootup closes none of another source's findings")
        record(root, "s-fourth", "nothing to report\n", "2026-12-11", source="instance-backup")
        ok(state(root)["findings"].get(k_other, {}).get("closed_at"), "6. its own source closes it when it no longer prints it")

        hook = root / "hook.py"
        hook.write_text("import sys\nsys.stdin.read()\nprint('!! shop: 2 profiles without a price check')\n"
                        "sys.stderr.write('[memory-sync] !! 3 file(s) look deleted elsewhere\\n')\n", encoding="utf-8")
        p = subprocess.run([sys.executable, str(root / "core" / "scripts" / "start-findings.py"), "wrap", "--root",
                            str(root), "--source", "instance-shop", "--stderr-findings", "--", sys.executable, str(hook)],
                           input=json.dumps({"session_id": "s-fourth"}), capture_output=True, text=True, encoding="utf-8",
                           env={**os.environ, "START_FINDINGS_TODAY": "2026-12-11"})
        texts = [x.get("text") for x in state(root)["findings"].values() if x.get("source") == "instance-shop"]
        ok(p.returncode == 0 and "shop: 2 profiles without a price check" in texts, "6. wrap records the command's stdout under --source")
        ok("memory-sync: 3 file(s) look deleted elsewhere" in texts, "6. --stderr-findings lifts `[tag] !!` lines from stderr")
        ok("session-start findings of instance-shop: 2" in p.stdout, "6. wrap prints the brief view in place of the lines")

        # 7. a wrapped command that fails (Windows review: the hook never ran and its failure was silent). The
        # `bash <script>` form and the PATH-order resolution are proven where bash calls bash
        # (scripts/test-start-findings-wrap.sh, os-traps OS-14): here the interpreter itself is the command.
        def wrap(source, cmd, session, day):
            return subprocess.run([sys.executable, str(root / "core" / "scripts" / "start-findings.py"), "wrap", "--root",
                                   str(root), "--source", source, "--", *cmd],
                                  input=json.dumps({"session_id": session}), capture_output=True, text=True,
                                  encoding="utf-8", env={**os.environ, "START_FINDINGS_TODAY": day})

        def of(source):
            return {x.get("text"): x for x in state(root)["findings"].values() if x.get("source") == source}

        good = root / "good.py"
        good.write_text("import sys\nsys.stdin.read()\nprint('!! pyhook: 1 item to look at')\n", encoding="utf-8")
        bad = root / "bad.py"
        bad.write_text("import sys\nsys.stdin.read()\nsys.stderr.write('no network\\n')\nsys.exit(3)\n", encoding="utf-8")
        wrap("instance-py", [sys.executable, str(good)], "s-fifth", "2026-12-12")
        p = wrap("instance-py", [sys.executable, str(bad)], "s-sixth", "2026-12-13")
        fails_of = [t for t in of("instance-py") if "the hook command failed" in (t or "")]
        ok(p.returncode == 0 and bool(fails_of), "7. a failing wrapped command leaves a finding under its source (rc 0, so it reaches the session)")
        ok(bool(fails_of) and "session-start findings of instance-py" in p.stdout and "the hook command failed" in p.stdout,
           "7. the failure is printed in full beside the brief view")
        e = of("instance-py").get(fails_of[0]) if fails_of else {}
        ok(any("exit 3" in d for d in e.get("detail", [])) and any("no network" in d for d in e.get("detail", [])),
           "7. the failure names the exit code and the last stderr line")
        ok(not of("instance-py")["pyhook: 1 item to look at"].get("closed_at"),
           "7. a failed run closes none of the source's earlier findings")
        wrap("instance-py", [sys.executable, str(good)], "s-seventh", "2026-12-14")
        ok(bool(fails_of) and bool(of("instance-py")[fails_of[0]].get("closed_at")),
           "7. the next good run closes the failure finding")
        p = wrap("instance-gone", ["no-such-program-xyz"], "s-seventh", "2026-12-14")
        ok(p.returncode == 0 and any("the hook command failed" in (t or "") for t in of("instance-gone")),
           "7. a command that cannot start leaves a finding too")

    print("start-findings duties: " + ("all cases pass" if not fails else f"{fails} FAILURES"))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
