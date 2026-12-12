#!/usr/bin/env python3
"""Fixtures for a request's `done:` condition (scripts/request_done.py) and its readers.
covers: scripts/request_done.py, scripts/shared-memory-index.py, scripts/open-items.py, scripts/shared-memory-post.py

Measured 2026-12-12 on a Windows instance: 17+ requests stood open at every session start after the PR they asked
for had merged or the release had been tagged, because only a reply closed a request. Proves, on a fixture answer
(REQUEST_DONE_FIXTURE) so no network is touched:
  merged / tag present  -> done, with evidence; the index leaves it out of OPEN.md, open-items lists it as settled
  open / closed / absent -> open, the request stays
  unreadable (no answer, unknown form, no repo) -> NOT done, the request stays and says it could not be read
  the post tool writes the field quoted and refuses a form the readers cannot measure.
Exit 0 = all pass."""
import atexit
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo
import request_done as rd  # noqa: E402

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
fails = total = 0


def check(name, cond, detail=""):
    global fails, total
    total += 1
    print(f"  {'ok  ' if cond else 'FAIL'}  {name}" + ("" if cond else f": {detail}"))
    fails += 0 if cond else 1


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tmp = Path(tempfile.mkdtemp())
atexit.register(shutil.rmtree, tmp, True)
fx = tmp / "fixture.json"
fx.write_text(json.dumps({"default_repo": "o/core", "pr o/core#1": "MERGED", "pr o/core#2": "OPEN",
                          "pr o/core#3": "CLOSED", "pr o/suite#7": "MERGED",
                          "tag o/core@v1.0.0": "present", "tag o/core@v9.0.0": "absent"}), encoding="utf-8")
os.environ["REQUEST_DONE_FIXTURE"] = str(fx)

# 1. the module
cases = [("pr #1 merged", "done"), ("pr 1 merged", "done"), ("pr o/suite#7 merged", "done"), ("tag v1.0.0", "done"),
         ("tag o/core@v1.0.0", "done"), ("pr #2 merged", "open"), ("pr #3 merged", "open"), ("tag v9.0.0", "open"),
         ("pr #99 merged", "unreadable"), ("shipped soon", "unreadable")]
for cond, want in cases:
    got = rd.check(cond)
    check(f"'{cond}' reads {want}", got and got[0] == want, str(got))
got = rd.check(["pr #1 merged", "tag v9.0.0"])
check("a list is done only when every condition is: merged + absent tag = open", got[0] == "open", str(got))
got = rd.check(["pr #1 merged", "pr #99 merged"])
check("unreadable beats open and done: one unreadable condition keeps the request open", got[0] == "unreadable", str(got))
check("no field = no check", rd.check(None) is None and rd.check([]) is None and rd.check("") is None)
check("the evidence names what was read", rd.check("pr #1 merged") == ("done", "pr o/core#1 merged"), str(rd.check("pr #1 merged")))
fx.write_text(json.dumps({"pr o/core#1": "MERGED"}), encoding="utf-8")
got = rd.check("pr #1 merged")
check("no default repo readable: a bare number is unreadable, not done", got[0] == "unreadable", str(got))
fx.write_text(json.dumps({"default_repo": "o/core", "pr o/core#1": "MERGED", "pr o/core#2": "OPEN"}), encoding="utf-8")

# 2. the index
smi = load("smi", "shared-memory-index.py")
repo = tmp / "repo"
(repo / "core").mkdir(parents=True)
(repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")


def put(name, done):
    (repo / "core" / f"{name}.md").write_text(
        f"---\nname: {name}\ndescription: \"A request.\"\nmetadata:\n  type: project\n  von: kim-pc\n  audience: alex-mac\n"
        f"  topic: core\n  date: 2026-12-10\n  status: open\n  next: alex-mac\n{done}---\n\nBody.\n", encoding="utf-8")


put("request-merged-2026-12-10", "  done:\n    - \"pr #1 merged\"\n")
put("request-waiting-2026-12-10", "  done: \"pr #2 merged\"\n")
put("request-unreadable-2026-12-10", "  done: \"pr #99 merged\"\n")
put("request-plain-2026-12-10", "")
_, topics, _, opens = smi.build(repo, today="2026-12-12")
page = opens.get("core", "")
check("index: a request whose condition reads met is not in OPEN.md", "request-merged" not in page, page)
check("index: an open condition and an unreadable one stay in OPEN.md, next to a request without the field",
      all(n in page for n in ("request-waiting", "request-unreadable", "request-plain")), page)
line = next((ln for ln in topics["core"].splitlines() if "(../core/request-merged-2026-12-10.md)" in ln), "")
check("index: the settled line carries its evidence", "done: pr o/core#1 merged" in line and "next:" not in line, line)
line = next((ln for ln in topics["core"].splitlines() if "(../core/request-unreadable-2026-12-10.md)" in ln), "")
check("index: the unreadable line says the check could not be read", "done-check unreadable" in line, line)
buf = __import__("io").StringIO()
with __import__("contextlib").redirect_stdout(buf):
    smi.mine(repo, ["alex-mac"])
check("index: 'your move' counts the two open requests and the plain one, not the settled one",
      "3 open entries" in buf.getvalue(), buf.getvalue())

# 3. open-items
oi = load("oi", "open-items.py")
items = [{"kind": "request", "file": f"core/{n}.md", "repo": str(repo), "ref": f"core/{n}.md", "text": "t"}
         for n in ("request-merged-2026-12-10", "request-waiting-2026-12-10", "request-unreadable-2026-12-10",
                   "request-plain-2026-12-10")] + [{"kind": "PR", "ref": "o/core#5", "text": "pr"}]
left, done = oi.done_checked(items)
check("open-items: only the met request is split off as settled, with its evidence",
      [i["ref"] for i in done] == ["core/request-merged-2026-12-10.md"] and done[0]["evidence"] == "pr o/core#1 merged",
      str(done))
check("open-items: the rest stays, the PR untouched", len(left) == 4 and left[-1]["kind"] == "PR", str(left))
unread = next(i for i in left if "unreadable" in i["ref"])
check("open-items: an unreadable condition stays open and says so", "[done-check unreadable:" in unread["text"], unread["text"])

# 4. the post tool
post_repo = tmp / "post"
(post_repo / "core").mkdir(parents=True)
for c in (["init", "-q"], ["config", "user.email", "t@t"], ["config", "user.name", "t"]):
    subprocess.run(["git", "-C", str(post_repo), *c], capture_output=True)
(post_repo / "core" / "LOG.md").write_text("# Log\n", encoding="utf-8")
(post_repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
(post_repo / "parties.json").write_text(json.dumps({"people": {
    "kim": {"github": "k", "devices": {"kim-pc": {"os": "windows"}}},
    "alex": {"github": "a", "devices": {"alex-mac": {"os": "macos"}}}}}), encoding="utf-8")
env = {**os.environ, "SHARED_MEMORY_SELF": "kim-pc", "CLAUDE_PROJECT_DIR": str(tmp), "DEVICE_STATUS_CORE": str(tmp)}


def post(*args):
    return subprocess.run([sys.executable, str(HERE / "shared-memory-post.py"), *args, "--repo", str(post_repo),
                           "--date", "2026-12-12"], capture_output=True, text=True, encoding="utf-8", env=env)


r = post("request", "--area", "core", "--to", "alex-mac", "--title", "Bring the fix onto the train",
         "--body", "Please.", "--done", "pr #1 merged, tag v1.0.0")
f = post_repo / "core" / "request-bring-the-fix-onto-the-train-2026-12-12.md"
text = f.read_text(encoding="utf-8") if f.is_file() else ""
check("post: --done writes the field quoted, one condition per line",
      r.returncode == 0 and '  done:\n    - "pr #1 merged"\n    - "tag v1.0.0"\n' in text, r.stdout + r.stderr + text)
fm = load("sml", "shared-memory-lint.py").frontmatter(text) or {}
check("post: the field reads back as both conditions", rd.conditions((fm.get("metadata") or {}).get("done"))
      == ["pr #1 merged", "tag v1.0.0"], str(fm))
r = post("request", "--area", "core", "--to", "alex-mac", "--title", "Another one", "--done", "when it is shipped")
check("post: a form the readers cannot measure is refused", r.returncode == 2 and "no form the readers measure" in r.stdout + r.stderr,
      r.stdout + r.stderr)
r = post("note", "--area", "core", "--to", "alex-mac", "--title", "A note", "--done", "pr #1 merged")
check("post: --done on a note is refused", r.returncode == 2, r.stdout + r.stderr)

print(f"RESULT {total - fails}/{total}")
sys.exit(1 if fails else 0)
