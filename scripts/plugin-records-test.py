#!/usr/bin/env python3
"""Fixture for plugin_records.own_record: the record that applies to THIS brain.

The measured case (2026-10-18, a Mac mini): the first record was another project's 1.3.41,
the user record was 2.0.0 — device-status read the first one and reported the wrong version.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from plugin_records import own_record  # noqa: E402

fails = 0


def check(cond, msg):
    global fails
    print(("  ok    " if cond else "  FAIL  ") + msg)
    fails += 0 if cond else 1


with tempfile.TemporaryDirectory() as t:
    this, other = os.path.join(t, "this-brain"), os.path.join(t, "other-project")
    os.makedirs(this); os.makedirs(other)
    measured = [{"scope": "project", "projectPath": other, "version": "1.3.41"},
                {"scope": "user", "version": "2.0.0"}]
    check(own_record(measured, this)["version"] == "2.0.0",
          "another project's record first: the user record is this brain's")
    mine = measured + [{"scope": "local", "projectPath": this, "version": "2.0.1"}]
    check(own_record(mine, this)["version"] == "2.0.1", "this brain's own project record wins over the user record")
    check(own_record([{"scope": "project", "projectPath": other, "version": "1.3.41"}], this) is None,
          "only another project's record: nothing applies here")
    check(own_record([], this) is None, "no record: None")
    # NEGATIVE CONTROL: what the old reader did with the measured list.
    check(measured[0]["version"] == "1.3.41", "control: rec[0] of the measured list is the stranger's 1.3.41")

CORE = Path(__file__).resolve().parent.parent


def out(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", **kw)
    return (r.stdout or "") + (r.stderr or "")


# The node side answers the same four questions the same way.
NODE = """const { ownRecord } = require(process.argv[1]); const [cases, root] = JSON.parse(process.argv[2]);
console.log(JSON.stringify(cases.map((c) => (ownRecord(c, root) || {}).version || null)));"""
with tempfile.TemporaryDirectory() as t:
    this, other = os.path.join(t, "this-brain"), os.path.join(t, "other-project")
    os.makedirs(this); os.makedirs(other)
    theirs, user = {"projectPath": other, "version": "1"}, {"scope": "user", "version": "2"}
    mine = {"projectPath": this, "version": "3"}
    main = os.path.join(t, "this-brain")
    tree = os.path.join(t, "tree")
    os.makedirs(tree); os.makedirs(os.path.join(main, ".git", "worktrees", "tree"))
    Path(tree, ".git").write_text(f"gitdir: {Path(main).as_posix()}/.git/worktrees/tree\n", encoding="utf-8")
    gone = {"projectPath": this, "version": "4", "installPath": os.path.join(t, "gone")}
    local = {"projectPath": this, "version": "5", "scope": "local"}
    cases = [[theirs, user], [theirs, user, mine], [theirs], []]
    more = [[gone, user], [gone], [mine, local], [{"projectPath": 5, "version": "9"}, user]]
    node = out(["node", "-e", NODE, str(CORE / "helpers" / "plugin-records.cjs"), json.dumps([cases, this])]).strip()
    py = [(own_record(c, this) or {}).get("version") for c in cases]
    check(node == json.dumps(py, separators=(",", ":")) and py == ["2", "3", None, None],
          f"node and python name the same record: {node}")

    def both(some, root):
        n = json.loads(out(["node", "-e", NODE, str(CORE / "helpers" / "plugin-records.cjs"), json.dumps([some, root])]))
        return n, [(own_record(c, root) or {}).get("version") for c in some]

    n, p = both(more, this)
    check(n == p == ["2", "4", "5", "2"], "a folder that is gone gives way to the user record, alone it is still named; "
          f"local before project; a record of another shape is none: {n} {p}")
    n, p = both([[theirs, mine], [theirs, user, mine], [theirs]], tree)
    check(n == p == ["3", "3", None], f"a worktree has the records of its main checkout, no other project's: {n} {p}")

# A reader that shows what it read: another project's record first, this brain's second, both installs on disk.
with tempfile.TemporaryDirectory() as t:
    brain, cfg = Path(t) / "brain", Path(t) / "cfg"
    records = []
    for name, extra in (("theirs", {"scope": "project", "projectPath": str(Path(t) / "other")}), ("ours", {"scope": "user"})):
        ip = Path(t) / name
        (ip / "hooks").mkdir(parents=True)
        (ip / "hooks" / "hooks.json").write_text(json.dumps({"hooks": {"Stop": [{"hooks": [
            {"type": "command", "command": f"node {name}-hook.cjs"}]}]}}), encoding="utf-8")
        (ip / "output-styles").mkdir()
        (ip / "output-styles" / "caveman.md").write_text("---\nforce-for-plugin: true\n---\n", encoding="utf-8")
        records.append({**extra, "installPath": ip.as_posix(), "version": name})
    (cfg / "plugins").mkdir(parents=True)
    (cfg / "plugins" / "installed_plugins.json").write_text(json.dumps({"plugins": {"p@m": records}}), encoding="utf-8")
    (brain / ".claude").mkdir(parents=True)
    (brain / ".claude" / "settings.json").write_text('{"enabledPlugins": {"p@m": true}}', encoding="utf-8")
    env = {**os.environ, "CLAUDE_CONFIG_DIR": cfg.as_posix(), "CLAUDE_PROJECT_DIR": brain.as_posix()}
    armed = out([sys.executable, str(CORE / "scripts" / "caveman-armed.py")], cwd=brain, env=env)
    check("plugin p@m ours" in armed, f"caveman-armed reads this brain's install: {armed.strip()}")
    sys.path.insert(0, str(CORE / "scripts"))
    import importlib.util
    for mod, call in (("autonomy-diagnose.py", lambda m: "\n".join(m.hooks(
                          str(brain), str(cfg), [(str(brain / ".claude" / "settings.json"), "project")]))),
                      ("hook-coverage.py", lambda m: str(m.plugin_install(str(brain), str(cfg), "p@m")))):
        spec = importlib.util.spec_from_file_location(mod[:-3].replace("-", "_"), CORE / "scripts" / mod)
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
        got = call(m)
        check("ours" in got and "theirs" not in got, f"{mod} reads this brain's install only")

# The class: a file that opens the list picks its record through the one reader. The exceptions say why.
KNOWN = {
    "workflows/brain-scan.js": "names the file in a prompt, reads nothing",
}
ALSO = {"scripts/brain-update.sh": 2}   # recorded_sha, cached_version: every scope of this brain on purpose, a stale one must show
for f in sorted([*CORE.glob("helpers/*"), *CORE.glob("scripts/*"), *CORE.glob("workflows/*")]):
    rel = f.relative_to(CORE).as_posix()
    if f.suffix not in (".py", ".cjs", ".js", ".sh") or "test" in f.name or f.name in ("portability-smoke.sh", "plugin_records.py"):
        continue
    text = f.read_text(encoding="utf-8", errors="replace")
    # per place, not per file: a second read in a file that uses the reader once passed unseen (review of #1230)
    reads = len(re.findall(r"^(?!\s*(?:#|//|\*)).*installed_plugins\.json", text, re.M))
    if reads and rel not in KNOWN:
        calls = len(re.findall(r"\bown_?[rR]ecord\(", text))
        check(calls >= reads - ALSO.get(rel, 0), f"{rel} picks the record through the one reader ({reads} read(s), {calls} call(s))")

print(f"plugin-records-test: {'all passed' if not fails else str(fails) + ' FAILED'}")
sys.exit(1 if fails else 0)
