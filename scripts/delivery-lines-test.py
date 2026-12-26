#!/usr/bin/env python3
"""Fixtures for delivery_lines.py and `check: delivered` in ledger-reconcile.py - each line that counts beside those that must not."""
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import delivery_lines  # noqa: E402

try:
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):
    pass

total = fails = 0


def check(cond, name, got=""):
    global total, fails
    total += 1
    if not cond:
        fails += 1
    print(f"  {'OK  ' if cond else 'FAIL'} {name}" + ("" if cond else f": {got}"))


for name, body, want in (
    ("a line of its own", "## Cause\nx\n\nDelivers: a-b-1\n", {"a-b-1"}),
    ("several ids, a CRLF body", "Delivers: a-1, b-2\r\nDelivers: c.3\r\n", {"a-1", "b-2", "c.3"}),
    ("the id in running text", "this follows a-1; see Delivers: a-1 in the docs", set()),
    ("a line with prose behind the id", "Delivers: a-1 (the first half)", set()),
    ("a part", "Part-of: a-1", set()),
    ("a quoted and a listed line", "> Delivers: a-1\n- Delivers: b-2\n    Delivers: c-3", set()),
    ("a line in a code fence", "```\nDelivers: a-1\n```\nDelivers: b-2", {"b-2"}),
    ("a shorter fence inside a longer one closes nothing", "````text\n```\nDelivers: a-1\n```\n````\nDelivers: b-2", {"b-2"}),
    ("a line in a comment", "<!--\nDelivers: a-1\n-->", set()),
    ("no body", None, set()),
):
    got = delivery_lines.ids_in(body)
    check(got == want, f"ids_in: {name}", got)

ENTRY = "- [{box}] **{id}** - derived (2026-12-22)\n  id: {id}\n  check: {check}\n  exit: {exit} 2026-12-22\n\n"
ROWS = [
    ("shipped", " ", "delivered", "ai-does-it"),
    ("shipped-longer", " ", "delivered", "ai-does-it"),        # `shipped` is the start of this id
    ("only-mentioned", " ", "delivered", "ai-does-it"),
    ("in-open-pr", " ", "delivered", "in-pr"),
    ("in-closed-pr", " ", "delivered", "in-pr"),
    ("by-commit", " ", "delivered", "ai-does-it"),
    ("in-commit-text", " ", "delivered", "ai-does-it"),
    ("in-a-suite", " ", "delivered some/suite", "ai-does-it"),
    ("suite-asked-in-core", " ", "delivered", "ai-does-it"),
    ("ticked-delivered", "x", "delivered", "done"),
    ("ticked-without", "x", "delivered", "done"),
    ("ticked-dropped", "x", "delivered", "drop"),
    ("parked-delivered", " ", "delivered", "parked"),
    ("has-a-run", " ", "test -f absent && test -f absent2", "other-side"),
    ("not-the-form", " ", "delivered soon", "ai-does-it"),
]
PRS = {
    "": [{"state": "MERGED", "body": "Delivers: shipped, ticked-delivered\nDelivers: parked-delivered\nDelivers: has-a-run"},
         {"state": "MERGED", "body": "goes with only-mentioned"},
         {"state": "OPEN", "body": "Delivers: in-open-pr"}, {"state": "CLOSED", "body": "Delivers: in-closed-pr"}],
    "some/suite": [{"state": "MERGED", "body": "Delivers: in-a-suite, suite-asked-in-core"}],
}

with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp) / "brain"
    (root / ".claude" / "rules").mkdir(parents=True)
    (root / ".claude" / "rules" / "ledgers.json").write_text(json.dumps({"ledgers": ["l.md"]}), encoding="utf-8")
    (root / "l.md").write_text("".join(ENTRY.format(id=i, box=b, check=c, exit=x) for i, b, c, x in ROWS), encoding="utf-8")
    prs = pathlib.Path(tmp) / "prs.json"

    def git(*a):
        subprocess.run(["git", "-C", str(root), "-c", "user.name=f", "-c", "user.email=f@f", *a], check=True, capture_output=True)

    git("init", "-q")
    git("add", "-A")
    git("commit", "-q", "-m", "one", "-m", "Delivers: in-commit-text\nis what a later commit says.", "-m", "Co-Authored-By: X <x@x>")
    git("commit", "-q", "--allow-empty", "-m", "two", "-m", "Delivers: by-commit\nCo-Authored-By: X <x@x>")

    def run(data, *args):
        prs.write_text(json.dumps(data), encoding="utf-8")
        r = subprocess.run([sys.executable, str(HERE / "ledger-reconcile.py"), "--root", str(root), *args], capture_output=True,
                           text=True, encoding="utf-8", env={**os.environ, "LEDGER_RECONCILE_DELIVERY": str(prs)})
        return r.returncode, r.stdout + r.stderr

    def line(out, words):
        return next((ln for ln in out.splitlines() if words in ln), "")

    rc, out = run(PRS, "--strict")
    said = line(out, "merged work says it delivers")
    names = {w.strip() for w in said.split("`): ")[-1].split(" - ")[0].split(",")}
    check(names == {"shipped", "by-commit", "in-a-suite"}, "exactly the entries a merged PR, a trailer or the named repo delivers", said)
    check(rc == 1, "--strict: a delivered open entry is a finding", rc)
    check("ticked-without" in line(out, "vouches for") and "whose check fails" not in out,
          "a ticked entry nothing delivers is named, not called gone back", out)
    check("ticked-delivered" not in out and "ticked-dropped" not in out, "a delivered ticked one and a dropped one are not", out)
    check("refused" in line(out, "not-the-form"), "`delivered soon` is no form of the check", out)
    check("could not be read" not in out, "everything read: no unreadable line", out)
    done = {d["id"]: d.get("where") for d in json.loads((root / ".claude-state" / "ledger-reconcile.json").read_text(encoding="utf-8"))["done_open"]}
    check(set(done) == {"shipped", "by-commit", "in-a-suite"} and all("effect not measured" in w for w in done.values()),
          "the start list gets them, with what the line does not prove", done)

    # A ledger edited while the checks run: the result's line numbers are those of the old text.
    slow = json.loads((root / ".claude" / "rules" / "ledgers.json").read_text(encoding="utf-8"))
    (root / ".claude" / "rules" / "ledgers.json").write_text(json.dumps({**slow, "allowed": ["test", "sleep"]}), encoding="utf-8")
    text = (root / "l.md").read_text(encoding="utf-8")
    (root / "l.md").write_text(text + ENTRY.format(id="slow", box=" ", check="sleep 2 && test -f absent", exit="other-side"), encoding="utf-8")
    p = subprocess.Popen([sys.executable, str(HERE / "ledger-reconcile.py"), "--root", str(root)], stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, env={**os.environ, "LEDGER_RECONCILE_DELIVERY": str(prs)})
    time.sleep(1.2)
    (root / "l.md").write_text("an inserted line\n\n" + text, encoding="utf-8")
    p.wait()
    at = json.loads((root / ".claude-state" / "ledger-reconcile.json").read_text(encoding="utf-8"))["at"]
    check(at < (root / "l.md").stat().st_mtime, "a ledger edited while the checks run is newer than the result", at)

    rc, out = run({"": None, "some/suite": PRS["some/suite"]})
    check("the pinned core" in line(out, "could not be read"), "network gone: said once, by repo", out)
    check("ticked-without" not in out and "shipped" not in line(out, "merged work"), "... and no entry is judged open or done by it", out)
    check("in-a-suite" in line(out, "merged work") and "by-commit" in line(out, "merged work"), "... what was read still counts", out)

    ids = "shipped,only-mentioned,in-open-pr,by-commit,in-a-suite,has-a-run"
    rc, out = run(PRS, "--ids", ids)
    got = json.loads(out)
    check(got == {"shipped": "pass", "only-mentioned": "fail", "in-open-pr": "fail", "by-commit": "pass", "in-a-suite": "pass",
                  "has-a-run": "fail"}, "--ids judges the same way; an entry with a run keeps its run", got)
    rc, out = run({"": None}, "--ids", "shipped,by-commit")
    check(json.loads(out) == {"shipped": "error", "by-commit": "pass"}, "--ids: not measurable is neither pass nor fail", out)
    rc, out = run(PRS, "--form-report")
    check("shipped" not in out and "not-the-form" in out, "--form-report: `delivered` is no word probe", out)

    # The second witness of a ticked entry: its exit names merged PRs of the pinned core (2026-12-23).
    core = root / "core"
    core.mkdir()

    def core_git(*a):
        subprocess.run(["git", "-C", str(core), "-c", "user.name=f", "-c", "user.email=f@f", *a], check=True, capture_output=True)

    core_git("init", "-q")
    core_git("remote", "add", "origin", "https://example.invalid/org/the-core.git")
    core_git("commit", "-q", "--allow-empty", "-m", "Merge pull request #7 from org/fix/a")
    core_git("commit", "-q", "--allow-empty", "-m", "fix: squashed (#8)")
    core_git("update-ref", "refs/remotes/origin/train/next", "HEAD")
    core_git("commit", "-q", "--allow-empty", "-m", "Merge pull request #10 from org/fix/only-local")
    exits = {
        "x-merged": ("x", "done 2026-12-23 - the-core#7 in train/next"),
        "x-two": ("x", "done 2026-12-23 - the-core#7 and the-core#8 - was: in-pr 2026-12-20 - the-core#9"),
        "x-one-open": ("x", "done 2026-12-23 - the-core#7 and the-core#9"),
        "x-former": ("x", "done 2026-12-23 - by hand - was: in-pr 2026-12-20 - the-core#7"),
        "x-other-repo": ("x", "done 2026-12-23 - a-suite#7"),
        "x-local": ("x", "done 2026-12-23 - the-core#10"),
        "x-no-done": ("x", "in-pr 2026-12-23 - the-core#7"),
        "x-open": (" ", "in-pr 2026-12-23 - the-core#7"),
    }
    (root / "l.md").write_text("".join(ENTRY.format(id=i, box=b, check="delivered", exit=x) for i, (b, x) in exits.items()),
                               encoding="utf-8")
    want = {i: "pass" if i in ("x-merged", "x-two") else "fail" for i in exits}
    rc, out = run(PRS, "--ids", ",".join(exits))
    check(json.loads(out) == want, "ticked + `exit: done` + every named core PR merged = delivered; nothing else is", out)
    rc, out = run(PRS)
    said = line(out, "vouches for")
    check(all((i in said) == (r == "fail" and i != "x-open") for i, r in want.items()), "... the start names exactly the rest", out)

    delivery_lines.LIMIT = 1
    os.environ["LEDGER_RECONCILE_DELIVERY"] = str(prs)
    d = delivery_lines.Deliveries(root, None)
    prs.write_text(json.dumps({"": [{"state": "MERGED", "body": "Delivers: a-1"}]}), encoding="utf-8")
    d.read([""], 20)
    check(d.verdict("a-1", "") == "pass" and d.verdict("b-2", "") == "error", "a full answer proves no absence")

print(f"RESULT {total - fails}/{total}")
sys.exit(1 if fails else 0)
