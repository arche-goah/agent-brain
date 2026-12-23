#!/usr/bin/env python3
"""Fixture of scripts/folder-hygiene.py: every finding in a throwaway folder, and what must not be one."""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "folder-hygiene.py"
passed = failed = 0


def check(cond, name, got=""):
    global passed, failed
    print(f"  {'OK  ' if cond else 'FAIL'} {name}{'' if cond else f' - got {got!r}'}")
    passed, failed = passed + bool(cond), failed + (not cond)


def touch(root, *names, age_h=0):
    for n in names:
        p = root / n
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("x", encoding="utf-8")
        os.utime(p, (time.time() - age_h * 3600,) * 2)


with tempfile.TemporaryDirectory() as t:
    brain, work = Path(t).resolve() / "brain", Path(t).resolve() / "work"
    cfg = brain / ".claude/rules/folder-hygiene.json"
    cfg.parent.mkdir(parents=True)

    def run(*args):
        r = subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, encoding="utf-8",
                           env={**os.environ, "CLAUDE_PROJECT_DIR": str(brain), "PYTHONIOENCODING": "utf-8"})
        rows = sorted(" ".join((k, Path(p).name)) for k, p in (ln.split(maxsplit=1) for ln in r.stdout.splitlines() if ln))
        return r.returncode, rows, r.stdout + r.stderr

    check(run()[0] == 0 and run()[1] == [], "no instance file: silent", run())

    a = work / "a"
    touch(a, "offer_v1_2026-01-01_1200.pdf", "offer_v2_2026-01-02_0900.pdf", "list_v1.xlsx", "old/list_v2.xlsx",
          "plan_V1.pdf", "plan_V2.pdf", "text-v1.md", "text-v2.md", ".DS_Store", "~$offer.xlsx", "scene.blend1",
          "bin/__pycache__/x.pyc", "view_v1_floor.jpg", "view_v4_sill.jpg", "single_v3.md")
    want = ["JUNK .DS_Store", "JUNK __pycache__", "JUNK scene.blend1", "JUNK ~$offer.xlsx", "NEWER-IN-OLD list_v1.xlsx",
            "NO-MAP a", "SUPERSEDED offer_v1_2026-01-01_1200.pdf", "SUPERSEDED plan_V1.pdf", "SUPERSEDED text-v1.md"]
    rc, rows, _ = run(str(a))
    check((rc, rows) == (1, want), "each kind is named once; two views, a single version and old/ are no finding", rows)

    b = work / "b"
    touch(b, "README.md", "run_v1.csv", "run_v2.csv", "draft_v1.md", "draft_v2.md", "tools/x_v1.py", "tools/x_v2.py")
    def write(**kw):
        cfg.write_text(json.dumps({"roots": [str(work / "b")], **kw}), encoding="utf-8")
    write()
    check(run()[1] == ["SUPERSEDED draft_v1.md", "SUPERSEDED run_v1.csv", "SUPERSEDED x_v1.py"], "the roots of the instance file", run()[1])
    write(work_folders=["tools"], keep=[{"path": f"{work}/b/run_v*.csv", "why": "a measurement series"}])
    check(run()[1] == ["SUPERSEDED draft_v1.md"], "a work folder and a kept series are left out, the draft beside it is not", run()[1])
    write(keep=[{"path": "x"}])
    check(run()[0] == 2 and "'keep' without a 'why'" in run()[2], "a kept name needs its reason", run())
    cfg.write_text("{", encoding="utf-8")
    check(run()[0] == 2 and "could not check" in run()[2], "an unreadable instance file is said", run())
    check(run(str(work / "gone"))[0] == 2, "a folder that is gone is said", run(str(work / "gone")))
    cfg.write_text(json.dumps({"roots": [f"{work}/*"]}), encoding="utf-8")
    check("NO-MAP a" in run()[1] and "SUPERSEDED draft_v1.md" in run()[1], "'<dir>/*' takes every folder as a root", run()[1])

    c = work / "c"
    touch(c, "old_v1.md", "old_v2.md", "new_v1.md", age_h=48)
    touch(c, "new_v2.md")
    check(run("--recent", "24", str(c))[1] == ["SUPERSEDED new_v1.md"], "--recent: only what a new version left behind", run("--recent", "24", str(c)))

    os.utime(a / "~$offer.xlsx", (time.time() - 48 * 3600,) * 2)   # a lock file nobody holds any more
    rc, rows, _ = run("--fix-junk", str(a))
    check(rows == [w for w in want if not w.startswith("JUNK")] and not (a / ".DS_Store").exists() and (a / "plan_V1.pdf").exists(),
          "--fix-junk deletes junk and nothing else", rows)

    # junk that cannot be deleted is a line of its own, the other findings stay (Windows review of #1244)
    e = work / "e"
    touch(e, "README.md", "run_v1.csv", "run_v2.csv", "locked/Thumbs.db", "~$open.xlsx")
    os.chmod(e / "locked" / "Thumbs.db", 0o444)   # Windows refuses the file, POSIX the folder
    os.chmod(e / "locked", 0o555)
    rc, _, said = run("--fix-junk", str(e))
    os.chmod(e / "locked", 0o755)
    os.chmod(e / "locked" / "Thumbs.db", 0o644)
    if hasattr(os, "geteuid") and os.geteuid() == 0:
        print("  SKIP root deletes everything")
    else:
        check(rc == 1 and "NOT-DELETED" in said and "Thumbs.db" in said and "SUPERSEDED" in said, "a refused deletion hides no other finding", said)
    check((e / "~$open.xlsx").exists() and "~$open.xlsx" in said, "a fresh ~$ lock file is reported, not deleted: its document may be open", said)
    # a junction (Windows) or a link back into the root is not walked
    f = work / "f"
    touch(f, "README.md", "run_v1.csv", "run_v2.csv")
    if os.name == "nt":
        import _winapi
        _winapi.CreateJunction(str(f), str(f / "loop"))
    else:
        os.symlink(f, f / "loop")
    check(run(str(f))[1] == ["SUPERSEDED run_v1.csv"], "a link back into the root repeats nothing", run(str(f))[1])
    if os.name == "nt":
        os.rmdir(f / "loop")

    # a junction that leads elsewhere is walked, once, and one that leads back from there is not (review of #1266)
    import importlib.util
    spec = importlib.util.spec_from_file_location("folder_hygiene", SCRIPT)
    fh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fh)
    g, far = work / "g", work / "far"
    touch(g, "README.md")
    touch(far, "offer_v1.pdf", "offer_v2.pdf")

    def link(target, at):
        if os.name == "nt":
            import _winapi
            _winapi.CreateJunction(str(target), str(at))
        else:
            os.symlink(target, at)
    if os.name != "nt":
        fh.junction = os.path.islink   # the stand-in: POSIX has no junction
    for target, at in ((far, g / "project"), (far, g / "same"), (g, far / "back"), (far, far / "round")):
        link(target, at)
    got = [(k, Path(p).name) for k, p in fh.scan(str(g))]
    check(got == [("SUPERSEDED", "offer_v1.pdf")], "a junction to another folder is walked once, a loop through it ends", got)
    # junk behind it lies outside the root: said, not deleted, and a target with a left-out name is not walked (second read of #1274)
    mods = work / "elsewhere" / "node_modules"
    touch(far, "scene.blend1")
    touch(mods, "Thumbs.db")
    touch(g, "desktop.ini")
    link(mods, g / "models")
    said, argv = io.StringIO(), sys.argv
    os.environ["CLAUDE_PROJECT_DIR"] = str(brain)
    sys.argv = ["folder-hygiene.py", "--fix-junk", str(g)]
    with contextlib.redirect_stdout(said):
        fh.main()
    sys.argv = argv
    check((far / "scene.blend1").exists() and "JUNK-LINKED" in said.getvalue() and "scene.blend1" in said.getvalue(),
          "--fix-junk reports junk behind a junction and leaves it", said.getvalue())
    check(not (g / "desktop.ini").exists(), "... and deletes the junk of the root itself", said.getvalue())
    check((mods / "Thumbs.db").exists() and "Thumbs.db" not in said.getvalue(), "a junction to a left-out folder is not walked", said.getvalue())
    for at in (g / "project", g / "same", g / "models", far / "back", far / "round"):
        os.rmdir(at) if os.name == "nt" else os.unlink(at)

    # overlapping roots name a file twice: deleted once is deleted
    h = work / "h"
    touch(h, "README.md", "sub/README.md", "sub/Thumbs.db")
    rc, rows, said = run("--fix-junk", str(h), str(h / "sub"))
    check((rc, rows) == (0, []) and not (h / "sub" / "Thumbs.db").exists(), "overlapping roots: no NOT-DELETED for a file just deleted", said)

print(f"RESULT {passed}/{passed + failed}")
sys.exit(1 if failed else 0)
