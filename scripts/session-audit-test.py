#!/usr/bin/env python3
"""Fixture test for scripts/session-audit.py and its relay (open-items.py, open-items-gate.cjs) — both directions.

The must-report cases are the operator's order of 2026-10-11 itself: a session killed
without the session-close skill, and a session start cancelled by its timeout, must be
loud at the next start, on every machine. The must-stay-silent cases are what would make
the check noise: a closed session, a session without a single prompt, a headless run, the
running session itself, a transcript that may still be live, anything before the window,
anything acknowledged. Synthetic transcripts only.
Usage: python3 scripts/session-audit-test.py   (exit 0 = pass)
"""
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SA = HERE / "session-audit.py"
OI = HERE / "open-items.py"
GATE = HERE.parent / "helpers" / "open-items-gate.cjs"
BOOT_CMD = 'bash "$CLAUDE_PROJECT_DIR/core/helpers/session-bootup.sh"'
fails = 0


def ok(c, name):
    global fails
    print(("  OK   " if c else "  FAIL ") + name)
    if not c:
        fails += 1


def rec(**kw):
    return json.dumps(kw)


def boot(kind="ok", source="startup", text="x\n=== END BOOTUP ===\n"):
    if kind == "cancelled":
        a = {"type": "hook_cancelled", "hookName": f"SessionStart:{source}", "hookEvent": "SessionStart",
             "command": BOOT_CMD, "durationMs": 30026, "timedOut": True}
    else:
        a = {"type": "hook_success", "hookName": f"SessionStart:{source}", "hookEvent": "SessionStart",
             "command": BOOT_CMD, "content": text, "durationMs": 9000}
    return rec(type="attachment", attachment=a, timestamp="2026-10-05T08:00:00Z", entrypoint="cli")


def user(text, ts="2026-10-05T08:01:00Z"):
    return rec(type="user", message={"role": "user", "content": text}, timestamp=ts, entrypoint="cli")


def close_skill(ts="2026-10-05T09:00:00Z"):
    return rec(type="assistant", timestamp=ts, message={"role": "assistant", "content": [
        {"type": "tool_use", "name": "Skill", "input": {"skill": "brain-core:session-close"}}]})


def write(d, sid, lines, age_h=5):
    p = d / f"{sid}.jsonl"
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    t = time.time() - age_h * 3600
    os.utime(p, (t, t))
    return p


def run(args, root, hook=None, env=None):
    e = dict(os.environ, **(env or {}))
    e.pop("CLAUDE_SESSION_ID", None)
    cmd = [sys.executable, str(SA), "--root", str(root)] + args
    if hook is not None:
        cmd += ["--hook-input", json.dumps(hook)]
    p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", env=e)
    return p.returncode, p.stdout


def main():
    tmp = Path(tempfile.mkdtemp())
    try:
        root = tmp / "brain"; root.mkdir()
        tdir = tmp / "transcripts"; tdir.mkdir()
        write(tdir, "aaaa0001-closed", [boot(), user("work"), close_skill()])
        write(tdir, "aaaa0002-killed", [boot(), user("work"), user("more", "2026-10-05T10:00:00Z")])
        write(tdir, "aaaa0003-empty", [boot()])
        write(tdir, "aaaa0004-headless", [boot().replace('"cli"', '"sdk-cli"'),
                                          user("scan").replace('"cli"', '"sdk-cli"')])
        write(tdir, "aaaa0005-cancelled", [boot("cancelled"), user("work"), close_skill()])
        write(tdir, "aaaa0006-incomplete", [boot(text="x\n!! session-bootup aborted early"), user("w"), close_skill()])
        write(tdir, "aaaa0007-live", [boot(), user("still typing")], age_h=0)
        write(tdir, "aaaa0008-current", [boot(), user("me")])
        write(tdir, "aaaa0009-old", [boot("cancelled"), user("w")], age_h=24 * 30)
        write(tdir, "aaaa0010-compact", [boot(), user("w"), boot("cancelled", source="compact"), user("more"),
                                         close_skill()])
        # a space in the saved path (Windows home "C:\Users\First Last") must not cut it (2026-10-19)
        full, cut = tmp / "home with space" / "boot-full.txt", tmp / "boot-cut.txt"
        full.parent.mkdir()
        full.write_text("x\n=== END BOOTUP ===\n", encoding="utf-8")
        cut.write_text("x\n!! session-bootup aborted early", encoding="utf-8")
        preview = "<persisted-output>\nOutput too large (10.1KB). Full output saved to: {}\n\nPreview (first 2KB):\nx\n...\n</persisted-output>"
        write(tdir, "aaaa0010-persisted", [boot(text=preview.format(full)), user("w"), close_skill()])
        # the incomplete start of aaaa0006 again, its output saved to a file: still reported
        write(tdir, "aaaa0006-incomplete", [boot(text=preview.format(cut)), user("w"), close_skill()])
        # a start that ran through but hit the bootup's own 32 KiB cap (2026-10-14): not a failure
        capped = tmp / "boot-capped.txt"
        capped.write_text("x\n   --classify 'a=ai|h\n[... truncated at 32 KiB]", encoding="utf-8")
        write(tdir, "aaaa0011-capped", [boot(text=preview.format(capped)), user("w"), close_skill()])
        # a background start is handed off and delivered with a prompt (2026-12-07)
        handoff = "-> Claude: the session start report is being built in the background."
        deliver = rec(type="attachment", timestamp="2026-10-05T08:01:00Z", entrypoint="cli", attachment={
            "type": "hook_success", "hookEvent": "UserPromptSubmit",
            "command": 'bash "$CLAUDE_PROJECT_DIR/core/helpers/session-bootup-bg.sh" deliver',
            "content": "x\n=== END BOOTUP ===\n"})
        write(tdir, "aaaa0012-bg-delivered", [boot(text=handoff), user("w"), deliver, close_skill()])
        lost_dir = tmp / "bg-lost"; lost_dir.mkdir()   # judged alone: the run's finding counts stay as they are
        write(lost_dir, "aaaa0013-bg-lost", [boot(text=handoff), user("w"), close_skill()])
        write(lost_dir, "aaaa0015-bg-one-shot", [boot(text=handoff).replace('"cli"', '"sdk-cli"'), user("w").replace('"cli"', '"sdk-cli"')])
        # ... or the AI fetched it: only the helper's delivery marker says so (2026-12-20)
        write(tdir, "aaaa0014-bg-fetched", [boot(text=handoff), user("w"), close_skill()])
        marks = root / ".claude-state" / "bootup-bg"; marks.mkdir(parents=True)
        (marks / "aaaa0014-bg-fetched.delivered").touch()
        hook = {"session_id": "aaaa0008-current", "transcript_path": str(tdir / "aaaa0008-current.jsonl")}

        rc, out = run(["--json"], root, hook)
        found = {f["id"] for f in json.loads(out.strip().splitlines()[-1])}
        ok(rc == 0, "runs (exit 0)")
        ok("end:aaaa0002-killed" in found, "a killed session is reported")
        ok("start:aaaa0005-cancelled" in found, "a cancelled session start is reported (even when the session was closed)")
        ok("start:aaaa0010-compact" not in found, "a bootup re-run after a context compaction that times out is not a failed start")
        ok("start:aaaa0006-incomplete" in found, "an incomplete session start is reported")
        ok(not any("aaaa0010" in f for f in found), "a complete start whose output was saved to a file stays silent")
        ok(not any("aaaa0011" in f for f in found), "a start cut by the 32 KiB cap without an abort note stays silent")
        ok(not any("aaaa0012" in f for f in found), "a background start delivered with the first prompt stays silent")
        ok(not any("aaaa0014" in f for f in found), "a background start the AI fetched stays silent")
        spec = importlib.util.spec_from_file_location("sa", str(SA))
        sa = importlib.util.module_from_spec(spec); spec.loader.exec_module(sa)
        lost = sa.judge(str(lost_dir / "aaaa0013-bg-lost.jsonl"))["start"]["state"]
        ok(lost == "incomplete", f"a background start never delivered though a prompt came is incomplete (got {lost})")
        said = sa.findings([("aaaa0013", sa.judge(str(lost_dir / "aaaa0013-bg-lost.jsonl")))])[0]["text"]
        ok("never reached the session" in said and "aborted partway" not in said, f"  ... and is said as what it is, not as a script that aborted ({said})")
        shot = sa.judge(str(lost_dir / "aaaa0015-bg-one-shot.jsonl"))["start"]["state"]
        ok(shot == "ok", f"a one-shot run that never read its background report lost nothing (got {shot})")
        unmarked = dict(sa.scan(lost_dir, {}, "", None, delivered=marks)[0])["aaaa0013-bg-lost"]["start"]["state"]
        ok(unmarked == "incomplete", f"without its delivery marker it stays incomplete in the scan (control, got {unmarked})")
        ok(not any("aaaa0001" in f for f in found), "a closed session stays silent (negative control)")
        ok(not any("aaaa0003" in f for f in found), "a session without a prompt stays silent")
        ok(not any("aaaa0004" in f for f in found), "a headless run is not 'ended without close'")
        ok(not any("aaaa0007" in f for f in found), "a transcript touched minutes ago is left for later")
        ok(not any("aaaa0008" in f for f in found), "the running session is skipped")
        ok(not any("aaaa0009" in f for f in found), "a session before the window is not reported")
        ok(len(found) == 3, f"exactly three findings (got {len(found)})")

        rc, out = run([], root, hook)
        ok(out.startswith("!! session audit: 1 session(s) ended without session-close · 2 session start(s) failed"),
           "the bootup summary is its own loud line")

        # 2026-10-31: an idle session the harness still runs is not "ended" — the registry
        # ~/.claude/sessions/<pid>.json names it; a dead pid there does not hide a killed one.
        root2, tdir2, reg = tmp / "brain2", tmp / "transcripts2", tmp / "registry"
        for d in (root2, tdir2, reg):
            d.mkdir()
        write(tdir2, "bbbb0001-idle-running", [boot(), user("helper, stand by")])
        write(tdir2, "bbbb0002-dead-pid", [boot(), user("work")])
        write(tdir2, "bbbb0003-current", [boot(), user("me")])
        (reg / "1.json").write_text(json.dumps({"pid": os.getpid(), "sessionId": "bbbb0001-idle-running"}), encoding="utf-8")
        (reg / "2.json").write_text(json.dumps({"pid": 2 ** 22 + 7, "sessionId": "bbbb0002-dead-pid"}), encoding="utf-8")
        (reg / "3.json").write_text("not json", encoding="utf-8")
        hook2 = {"session_id": "bbbb0003-current", "transcript_path": str(tdir2 / "bbbb0003-current.jsonl")}
        rc, out = run(["--json"], root2, hook2, env={"SESSION_AUDIT_REGISTRY": str(reg)})
        found2 = {f["id"] for f in json.loads(out.strip().splitlines()[-1])}
        ok("end:bbbb0001-idle-running" not in found2, "an idle session the harness registry runs (live pid) is not reported")
        ok("end:bbbb0002-dead-pid" in found2, "a registry entry with a dead pid does not hide an ended session")
        ok(len(found2) == 1, f"registry pass: exactly one finding (got {len(found2)})")

        # The relay: open-items lists them as agent items (the transcript holds the cause), the gate makes the first reply name them.
        rc2 = subprocess.run([sys.executable, str(OI), "--root", str(root), "--repo", str(tmp / "no-shared"),
                              "--hook-input", json.dumps(hook)], capture_output=True, text=True, encoding="utf-8")
        oi = rc2.stdout
        lines = [l for l in oi.splitlines() if l.startswith("- [session|ai]")]
        ok(len(lines) == 3, f"open-items lists the three as agent items (got {len(lines)})")
        ok("!! open for us: 1 past session(s) ended without session-close · 2 session start(s) failed" in oi,
           "open-items prints the loud summary")

        if shutil.which("node"):
            block = "open for us: 3 — ai 3 · human 0 · unclassified 0\n" + "\n".join(lines) + "\n=== END BOOTUP ==="
            tp = tdir.parent / "gate.jsonl"

            def gate(reply):
                tp.write_text("\n".join([boot(text=block), user("hi"),
                                         rec(message={"role": "assistant", "content": [{"type": "text", "text": reply}]})]) + "\n",
                              encoding="utf-8")
                p = subprocess.run(["node", str(GATE)], input=json.dumps({"transcript_path": str(tp), "cwd": str(root)}),
                                   capture_output=True, text=True, encoding="utf-8")
                return p.stdout
            ok('"decision":"block"' in gate("All fine, nothing to report."), "the gate blocks a first reply that names none")
            dates = sorted({l.split()[2] for l in lines})
            named = "Cleared from the transcripts: " + "; ".join(f"{d} hook timeout, session closed" for d in dates) + "."
            ok(gate(named).strip() == "", "the gate lets a reply through that names each by its date, without asking anyone")
        else:
            print("  SKIP gate cases: node not found")

        # Ack: a hand run lists nothing (no session id), so `--ack listed` clears nothing.
        run([], root, None)
        st = json.loads((root / ".claude-state" / "session-audit.json").read_text(encoding="utf-8"))
        ok(len(st.get("listed", [])) == 3, "the bootup run (with a session id) recorded what it listed")
        run(["--ack", "listed"], root)
        rc, out = run(["--json"], root, hook)
        ok(json.loads(out.strip().splitlines()[-1]) == [], "the close's --ack listed clears what the start listed")

        # A new kill after the ack is loud again.
        write(tdir, "aaaa0010-killed2", [boot(), user("x")])
        rc, out = run(["--json"], root, hook)
        ok([f["id"] for f in json.loads(out.strip().splitlines()[-1])] == ["end:aaaa0010-killed2"],
           "a new finding after the ack is reported (and only it)")

        # Dry run writes nothing.
        before = (root / ".claude-state" / "session-audit.json").read_text(encoding="utf-8")
        rc, out = run(["--dry-run", "--all", "--dir", str(tdir)], root)
        after = (root / ".claude-state" / "session-audit.json").read_text(encoding="utf-8")
        ok(rc == 0 and before == after and json.loads(out)["sessions"] >= 9, "--dry-run --all counts and writes no state")

        # a run stopped at its caller's time limit keeps what it has read, and the acknowledged ids (2027-01-01)
        cut = tmp / "cut-brain"; (cut / ".claude-state").mkdir(parents=True)
        cut_state = cut / ".claude-state" / "session-audit.json"
        cut_state.write_text(json.dumps({"acked": {"end:x": "2026-10-05"}}), encoding="utf-8")
        probe = ("import importlib.util,os,sys\n"
                 "sp=importlib.util.spec_from_file_location('sa',sys.argv[1]);m=importlib.util.module_from_spec(sp);sp.loader.exec_module(m)\n"
                 "real=m.judge;n=[0]\n"
                 "def judge(p):\n"
                 "    n[0]+=1\n"
                 "    if n[0]==4: os._exit(9)\n"
                 "    return real(p)\n"
                 "m.judge=judge;sys.argv=['x','--root',sys.argv[2],'--dir',sys.argv[3]];m.main()\n")
        for wait, want in (("0.000001", 3), ("3600", 0)):
            p = subprocess.run([sys.executable, "-c", probe, str(SA), str(cut), str(tdir)], capture_output=True,
                               env=dict(os.environ, SESSION_AUDIT_KEEP_S=wait))
            st = json.loads(cut_state.read_text(encoding="utf-8"))
            ok(p.returncode == 9 and len(st.get("cache", {})) == want and st["acked"] == {"end:x": "2026-10-05"},
               f"cut off at the fourth transcript, kept every {wait} s: {want} verdict(s) and the acknowledged ids stay")
            cut_state.write_text(json.dumps({"acked": {"end:x": "2026-10-05"}}), encoding="utf-8")

        # Windows refuses the move while another program reads the file: tried again, and nothing stays behind when it holds on
        spec = importlib.util.spec_from_file_location("sa_save", str(SA))
        sv = importlib.util.module_from_spec(spec); spec.loader.exec_module(sv)
        real, target = os.replace, tmp / "held" / "s.json"
        for refused, want in ((2, True), (99, False)):
            n = [0]
            def held(src, dst):
                n[0] += 1
                if n[0] <= refused:
                    raise PermissionError("in use")
                real(src, dst)
            sv.os.replace = held
            try:
                got = sv.save_json(str(target), {"n": refused})
            finally:
                sv.os.replace = real
            ok(got is want and json.loads(target.read_text(encoding="utf-8")) == {"n": 2} and [x.name for x in target.parent.iterdir()] == ["s.json"],
               f"a state file held {refused} time(s): {'saved' if want else 'not saved, the old one stays'}, no .tmp left")

        rc, out = run(["--dir", str(tmp / "missing")], root, {"session_id": "x"})
        ok(rc == 2 and "NOT checked" in out, "a missing transcript dir says NOT checked, never 'nothing'")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("session-audit:", "all checks passed" if not fails else f"{fails} check(s) FAILED")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
