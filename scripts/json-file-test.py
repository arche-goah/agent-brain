#!/usr/bin/env python3
"""covers: json_file hook-coverage template-drift py-json-reader-lint

Fixtures for scripts/json_file.py (the one JSON reader of the core's Python scripts), the two readers of a brain's
stop-checks.json it was measured on, and the shrink-only lint scripts/py-json-reader-lint.py.

The measured incident (weak-checks audit 2026-11-29): a stop-checks.json with a UTF-8 byte order mark - what Windows
PowerShell 5.1 writes with `Out-File -Encoding utf8` - was read as absent. hook-coverage.py then said nothing about a
registered check the core does not ship (exit 0, silent), template-drift.py named no stop check the brain lacks. Each
fault case asserts the DECISION (the finding line and the exit code), beside its control: the same brain with a plain
file must decide the same way, a missing file must stay as quiet as before, and a broken file must be named.
rc 0 = all pass.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
CORE = HERE.parent
for need in ("json_file.py", "hook-coverage.py", "template-drift.py", "py-json-reader-lint.py"):
    if not (HERE / need).is_file():
        print(f"FAIL scripts/{need} is missing - this suite has no subject")
        sys.exit(1)
sys.path.insert(0, str(HERE))
import json_file  # noqa: E402

BOM = b"\xef\xbb\xbf"
n = p = 0


def check(name, ok, detail=""):
    global n, p
    n += 1
    p += bool(ok)
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f" :: {detail}"))


T = Path(tempfile.mkdtemp())

# --- the reader ------------------------------------------------------------------------------------------------
(T / "plain.json").write_bytes(b'{"a": 1}')
(T / "bom.json").write_bytes(BOM + b'{"a": 1}')
(T / "u16.json").write_bytes(b"\xff\xfe" + '{"a": 1}'.encode("utf-16-le"))
(T / "comma.json").write_bytes(b'{"a": 1,}')
(T / "latin.json").write_bytes(b'{"a": "\xe9"}')
(T / "dir.json").mkdir()
check("reader: plain file", json_file.load(T / "plain.json") == {"a": 1})
check("reader: a UTF-8 BOM is no error", json_file.load(T / "bom.json") == {"a": 1})
check("reader: UTF-16 LE with BOM is decoded", json_file.load(T / "u16.json") == {"a": 1})
check("reader: a missing file is the caller's default", json_file.load(T / "none.json", {"d": 1}) == {"d": 1})
check("reader: a path through a file is missing, not broken", json_file.load(T / "plain.json" / "x.json", 7) == 7)
for name, why in (("comma.json", "not valid JSON"), ("latin.json", "not UTF-8"), ("dir.json", "")):
    try:
        json_file.load(T / name, {})
        check(f"reader: {name} raises Unreadable", False, "returned a value")
    except json_file.Unreadable as e:
        check(f"reader: {name} raises Unreadable naming the file", name in str(e) and why in str(e), str(e))
check("reader: Unreadable is no ValueError (an old except clause does not swallow it)",
      not issubclass(json_file.Unreadable, ValueError))
notes = []
check("reader: with notes, a broken file returns the default", json_file.load(T / "comma.json", {}, notes) == {})
check("reader: with notes, one line names the file and the fallback",
      len(notes) == 1 and "comma.json" in notes[0] and "read as if it were absent" in notes[0], notes)
notes = []
json_file.load(T / "none.json", {}, notes)
json_file.load(T / "bom.json", {}, notes)
check("reader: a missing or BOM file adds no note", notes == [], notes)


# --- hook-coverage: a stop check registered in a BOM'd stop-checks.json, which the core does not ship ----------
def make_brain(b):
    for sub in ("core/templates", "core/helpers", "core/hooks", ".claude/rules"):
        (b / sub).mkdir(parents=True, exist_ok=True)
    shutil.copy(CORE / "templates" / "settings.json", b / "core" / "templates")
    # the whole hooks/ folder, as a consumed core ships it: hooks.json names a preload there (`node -r
    # core/hooks/operator-lead.cjs`, #683) - with hooks.json alone hook-coverage reports every event as broken
    for h in (CORE / "hooks").iterdir():
        if h.is_file():
            shutil.copy(h, b / "core" / "hooks")
    for h in (CORE / "helpers").iterdir():
        if h.suffix in (".cjs", ".sh") and h.is_file():
            shutil.copy(h, b / "core" / "helpers")
    rules = b / ".claude" / "rules"
    (rules / "leak-names.json").write_text('{"names": ["placeholder"], "instances": []}\n', encoding="utf-8")
    (rules / "live-read.json").write_text('{"domains": [], "inert_ok": "fixture brain"}\n', encoding="utf-8")
    (rules / "live-watchdog.json").write_text('{"suites": [], "inert_ok": "fixture brain"}\n', encoding="utf-8")
    shutil.copy(CORE / "templates" / "settings.json", b / ".claude" / "settings.json")


cfg, cache = T / "cfg", T / "cache"
(cfg / "plugins").mkdir(parents=True)
(cache / ".claude-plugin").mkdir(parents=True)
(cache / "hooks").mkdir()
(cache / ".claude-plugin" / "plugin.json").write_text('{"name": "brain-core", "version": "9.9.9"}', encoding="utf-8")
shutil.copy(CORE / "hooks" / "hooks.json", cache / "hooks")
(cfg / "plugins" / "installed_plugins.json").write_text(json.dumps({"plugins": {"brain-core-next@fixture": [
    {"scope": "user", "installPath": str(cache), "version": "9.9.9"}]}}), encoding="utf-8")
(cfg / "settings.json").write_text('{"enabledPlugins": {"brain-core-next@fixture": true}}', encoding="utf-8")
ENV = dict(os.environ, CLAUDE_CONFIG_DIR=str(cfg), PYTHONIOENCODING="utf-8")
GONE = json.dumps({"checks": [{"marker": "GONE-GATE", "cmd": "core/helpers/gone-gate.cjs"}]}).encode("utf-8")
SHIPS_NOT = "gone-gate.cjs is registered in .claude/rules/stop-checks.json but the consumed core does not ship it"


def hc(stop_bytes):
    b = T / f"hc{n}"
    make_brain(b)
    if stop_bytes is not None:
        (b / ".claude" / "rules" / "stop-checks.json").write_bytes(stop_bytes)
    r = subprocess.run([sys.executable, str(HERE / "hook-coverage.py"), str(b)], capture_output=True, text=True,
                       encoding="utf-8", env=ENV)
    return r.returncode, r.stdout + r.stderr


rc, out = hc(None)
check("hook-coverage control: no stop-checks.json is the quiet state (exit 0)", rc == 0 and out.strip() == "", out)
rc, out = hc(GONE)
check("hook-coverage control: a plain file names the check the core does not ship (exit 1)",
      rc == 1 and SHIPS_NOT in out, f"rc={rc} {out}")
rc, out = hc(BOM + GONE)
check("hook-coverage: a BOM'd stop-checks.json names the same check (exit 1)", rc == 1 and SHIPS_NOT in out,
      f"rc={rc} {out}")
rc, out = hc(b'{"checks": [],}')
check("hook-coverage: a broken stop-checks.json is named, not read as absent (exit 1)",
      rc == 1 and "unreadable:" in out and "stop-checks.json" in out and "not valid JSON" in out, f"rc={rc} {out}")


# --- template-drift: a stop check of the template the brain's BOM'd file lacks -----------------------------------
NOTE = "check(s) of core/templates/rules-instance/stop-checks.json are not in this brain's"


def td(stop_bytes):
    b = T / f"td{n}"
    (b / ".claude" / "rules").mkdir(parents=True)
    shutil.copy(CORE / "templates" / "settings.json", b / ".claude" / "settings.json")
    if stop_bytes is not None:
        (b / ".claude" / "rules" / "stop-checks.json").write_bytes(stop_bytes)
    r = subprocess.run([sys.executable, str(HERE / "template-drift.py"), "--repo", str(b), "--org", "fixture-org"],
                       capture_output=True, text=True, encoding="utf-8", env=ENV)
    return r.returncode, r.stdout + r.stderr


EMPTY = b'{"checks": []}'
rc, out = td(EMPTY)
check("template-drift control: a plain file without the template's checks is noted", rc == 0 and NOTE in out, out)
rc, out = td(BOM + EMPTY)
check("template-drift: a BOM'd file is read, its missing checks noted", rc == 0 and NOTE in out, out)
rc, out = td(None)
check("template-drift control: no file stays without a note (the dispatcher runs the template)",
      rc == 0 and NOTE not in out and "unreadable" not in out, out)
rc, out = td(b'{"checks": [')
check("template-drift: a broken file is named", rc == 0 and "!! settings: unreadable:" in out and "stop-checks.json" in out,
      out)


# --- the lint, both ways ------------------------------------------------------------------------------------------
def lint(files, allowed):
    root = T / f"lint{n}"
    (root / "scripts").mkdir(parents=True)
    for name, src in files.items():
        (root / "scripts" / name).write_text(src, encoding="utf-8")
    (root / "scripts" / "py-json-reader-lint-allow.json").write_text(json.dumps({"allowed": allowed}), encoding="utf-8")
    r = subprocess.run([sys.executable, str(HERE / "py-json-reader-lint.py"), "--root", str(root)],
                       capture_output=True, text=True, encoding="utf-8")
    return r.returncode, r.stdout


OWN = ('import json\nfrom pathlib import Path\nwith open("a.json", encoding="utf-8") as f:\n    a = json.load(f)\n'
       'b = json.loads(Path("b.json").read_text(\n    encoding="utf-8"))\nc = json.load(open("c.json", encoding="utf8"))\n')
SIG = 'import json\nfrom pathlib import Path\nb = json.loads(Path("b.json").read_text(encoding="utf-8-sig"))\n'
rc, out = lint({"x.py": OWN}, {})
check("lint: three own readers in a new file are findings (exit 1)", rc == 1 and "x.py: 3 own JSON reader" in out, out)
rc, out = lint({"x.py": OWN}, {"x.py": 3})
check("lint control: the same file at its listed count is clean (exit 0)", rc == 0, out)
rc, out = lint({"x.py": SIG}, {"x.py": 3})
check("lint: a file under its count must lower the list (exit 1)", rc == 1 and "lower it to 0" in out, out)
rc, out = lint({"x.py": SIG, "x-test.py": OWN}, {})
check("lint: utf-8-sig and fixture files are not counted (exit 0)", rc == 0, out)
# a handle belongs to ITS with block (train head 2026-11-30): a write handle of the same name is no reader
COLLIDE = ('import json\nwith open("out.json", "w", encoding="utf-8") as fh:\n    json.dump({}, fh)\n'
           'with open("in.json", encoding="utf-8-sig") as fh:\n    a = json.load(fh)\n')
rc, out = lint({"x.py": COLLIDE}, {})
check("lint: a utf-8 WRITE handle does not turn a utf-8-sig reader of the same name into a finding (exit 0)",
      rc == 0 and "0 own reader(s)" in out, out)
TWO = ('import json\nwith open("a.json", encoding="utf-8") as fh:\n    a = json.load(fh)\n'
       'with open("b.json", encoding="utf-8-sig") as fh:\n    b = json.load(fh)\n')
rc, out = lint({"x.py": TWO}, {})
check("lint control: of two readers named alike, the plain utf-8 one alone counts (1 site)",
      rc == 1 and "x.py: 1 own JSON reader" in out, out)
NEST = ('import json\nwith open("b.json", encoding="utf-8-sig") as fh:\n    with open("a.json", encoding="utf-8") as fh:\n'
        '        a = json.load(fh)\n    b = json.load(fh)\n')
rc, out = lint({"x.py": NEST}, {})
check("lint: the innermost with binds the name - the nested plain reader counts, the outer utf-8-sig one does not",
      rc == 1 and "x.py: 1 own JSON reader" in out, out)
RPLUS = 'import json\nwith open("a.json", "r+", encoding="utf-8") as fh:\n    a = json.load(fh)\n'
rc, out = lint({"x.py": RPLUS}, {})
check("lint: an r+ handle reads - its plain utf-8 json.load is a finding (Windows review of #726, 2026-12-02)",
      rc == 1 and "x.py: 1 own JSON reader" in out, out)
rc, out = subprocess.run([sys.executable, str(HERE / "py-json-reader-lint.py")], capture_output=True, text=True,
                         encoding="utf-8").returncode, ""
check("lint: the core's own tree is at its list", rc == 0)

shutil.rmtree(T, ignore_errors=True)
print(f"RESULT {p}/{n}")
sys.exit(0 if p == n else 1)
