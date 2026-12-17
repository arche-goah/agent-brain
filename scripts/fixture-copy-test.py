#!/usr/bin/env python3
"""Fixtures for scripts/fixture_copy.py - the one copy list a fixture uses to build its test core.
covers: scripts/fixture_copy.py, scripts/fixture-lib.sh

Measured 2026-12-12: two PRs in one day added a local import, and six hand-kept `cp` lists went or would have gone red.
Proves, on a throwaway core: a script comes with its imports transitively (`import x`, `from x import`,
`import_module("x")`), with the JSON files it names at the core root and in scripts/; stdlib imports pass; a missing
local import fails LOUD (exit 2, the script and the name said) - also through import_module; a guarded optional import
passes; a name that is not in scripts/ is an error; nothing outside the import chain is copied.
Exit 0 = all pass."""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
fails = total = 0


def check(name, cond, detail=""):
    global fails, total
    total += 1
    print(f"  {'OK  ' if cond else 'FAIL'}  {name}" + ("" if cond else f": {detail}"))
    fails += 0 if cond else 1


with tempfile.TemporaryDirectory() as tmp:
    core = Path(tmp) / "core"
    (core / "scripts").mkdir(parents=True)
    shutil.copy2(HERE / "fixture_copy.py", core / "scripts" / "fixture_copy.py")

    def put(name, text):
        (core / "scripts" / name).write_text(text, encoding="utf-8")

    put("entry.py", "import json\nimport mid\nfrom importlib import import_module\nhy = import_module('hy-phen')\n")
    put("mid.py", "from leaf import x\n")
    put("leaf.py", "import os\nSPEC = '../spec-root.json'\nLOCAL = 'near.json'\nNOT_THERE = 'nowhere.json'\nx = 1\n")
    put("hy-phen.py", "y = 2\n")
    put("unrelated.py", "z = 3\n")
    put("near.json", "{}")
    (core / "spec-root.json").write_text("{}", encoding="utf-8")
    put("broken.py", "import mid\nimport gone_module_xyz\n")
    put("broken-im.py", "from importlib import import_module\nm = import_module('gone-hyphen')\n")
    put("optional.py", "try:\n    import gone_optional_xyz\nexcept ImportError:\n    gone_optional_xyz = None\n")

    def run(dest, *names):
        return subprocess.run([sys.executable, "-I", str(core / "scripts" / "fixture_copy.py"), str(dest), *names],
                              capture_output=True, text=True, encoding="utf-8")

    d1 = Path(tmp) / "t1"
    r = run(d1, "entry.py")
    got = sorted(p.relative_to(d1).as_posix() for p in d1.rglob("*") if p.is_file())
    want = ["scripts/entry.py", "scripts/hy-phen.py", "scripts/leaf.py", "scripts/mid.py", "scripts/near.json",
            "spec-root.json"]
    check("an entry point comes with its imports transitively and the JSON files they name, nothing else",
          r.returncode == 0 and got == want, f"rc={r.returncode} {got} {r.stderr}")

    d2 = Path(tmp) / "t2"
    r = run(d2, "broken.py")
    check("a missing local import fails loud: exit 2, the script and the name said",
          r.returncode == 2 and "broken.py imports gone_module_xyz" in r.stderr, f"rc={r.returncode} {r.stderr}")
    r = run(Path(tmp) / "t3", "broken-im.py")
    check("import_module of a name that is not in scripts/ fails loud too",
          r.returncode == 2 and "gone-hyphen" in r.stderr, f"rc={r.returncode} {r.stderr}")
    r = run(Path(tmp) / "t4", "optional.py")
    check("an import guarded by except ImportError is optional and passes", r.returncode == 0, r.stderr)
    r = run(Path(tmp) / "t5", "no-such-script.py")
    check("an entry point that is not in scripts/ is an error", r.returncode == 2 and "no-such-script.py" in r.stderr,
          f"rc={r.returncode} {r.stderr}")

    # the shell wrapper ends the suite on a failed copy instead of going on with a half test core
    sh = shutil.which("bash")
    if sh:
        lib = HERE / "fixture-lib.sh"
        shutil.copy2(lib, core / "scripts" / "fixture-lib.sh")
        script = (f'. "{(core / "scripts" / "fixture-lib.sh").as_posix()}"; rm -f "$FIXTURE_COUNT_FILE"; '
                  f'PY="{Path(sys.executable).as_posix()}"; fixture_copy_py "{(Path(tmp) / "t6").as_posix()}" broken.py; '
                  'echo AFTER')
        r = subprocess.run([sh, "-c", script], capture_output=True, text=True, encoding="utf-8")
        check("fixture_copy_py ends the suite on a failed copy (no line after it runs)",
              r.returncode != 0 and "AFTER" not in r.stdout and "FAIL fixture_copy_py" in r.stdout,
              f"rc={r.returncode} {r.stdout} {r.stderr}")
    else:
        check("bash present for the wrapper case", False, "no bash on PATH")

print(f"RESULT {total - fails}/{total}")
sys.exit(1 if fails else 0)
