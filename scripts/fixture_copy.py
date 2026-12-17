#!/usr/bin/env python3
"""Copy core scripts into a fixture's test core together with what they import - the one copy list.

WHY (measured 2026-12-12 on the macOS instance, twice in one day): a script gained a local import, and every fixture
that copied it into a test core by a hand-kept `cp` list broke. Core PR 1022 added `request_done` / `json_file` to
open-items.py (three lists had to be found and extended before the PR); core PR 1024 added `ledger_fields` (and its
`ledger-fields.json` at the core root) to ledger-reconcile.py, and three fixtures went red with "work ledgers NOT
checked" - the list, not the code, was wrong. The fixture names only its entry points; this script follows them.

    fixture_copy.py <dest-core> <script> [<script> ...]

Each <script> is a file name in this core's scripts/. It is copied to <dest-core>/scripts/, then, transitively, every
module it imports from scripts/ (`import x`, `from x import y`, `import_module("x")`) and every JSON file it names by a
string literal that exists in scripts/ or at the core root (copied to the same place under <dest-core>). An import that
is neither in scripts/ nor importable from the standard library or the installed packages is an error (exit 2, the
script and the name said) - never a silent half copy; an import guarded by `except ImportError` is optional and skipped.
Scripts started as a subprocess (not imported) stay the fixture's own entry points. Stdlib only, run with `-I`.
"""
import ast
import importlib.util
import shutil
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
CORE = SCRIPTS.parent


def guarded(tree):
    """ids of import nodes inside a try whose handler catches ImportError / ModuleNotFoundError (optional imports)."""
    out = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Try) and any(
                h.type is not None and any(isinstance(n, ast.Name) and n.id in ("ImportError", "ModuleNotFoundError")
                                           for n in ast.walk(h.type)) for h in node.handlers):
            out.update(id(n) for stmt in node.body for n in ast.walk(stmt))
    return out


def needs(path):
    """(local imports [(name, optional, always_local)], json names) one script names."""
    tree = ast.parse(path.read_text(encoding="utf-8"), str(path))
    opt = guarded(tree)
    mods, jsons = [], set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            mods += [(a.name.split(".")[0], id(node) in opt, False) for a in node.names]
        elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
            mods.append((node.module.split(".")[0], id(node) in opt, False))
        elif (isinstance(node, ast.Call) and getattr(node.func, "id", getattr(node.func, "attr", "")) == "import_module"
              and node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str)):
            mods.append((node.args[0].value, id(node) in opt, True))
        elif isinstance(node, ast.Constant) and isinstance(node.value, str) and node.value.endswith(".json"):
            jsons.add(Path(node.value).name)
    return mods, jsons


def main(argv):
    if len(argv) < 2:
        print(__doc__.split("\n\n")[2], file=sys.stderr)
        return 2
    dest = Path(argv[0])
    todo, seen, errors = list(argv[1:]), set(), []
    while todo:
        name = todo.pop()
        if name in seen:
            continue
        seen.add(name)
        src = SCRIPTS / name
        if not src.is_file():
            errors.append(f"{name}: not in {SCRIPTS}")
            continue
        (dest / "scripts").mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest / "scripts" / name)
        mods, jsons = needs(src)
        for mod, optional, always_local in mods:
            if (SCRIPTS / f"{mod}.py").is_file():
                todo.append(f"{mod}.py")
            elif not optional and (always_local or importlib.util.find_spec(mod) is None):
                errors.append(f"{name} imports {mod}: neither in scripts/ nor importable")
        for j in jsons:
            for base, sub in ((SCRIPTS, "scripts"), (CORE, "")):
                if (base / j).is_file():
                    (dest / sub).mkdir(parents=True, exist_ok=True)
                    shutil.copy2(base / j, dest / sub / j)
    for e in errors:
        print(f"fixture_copy: {e}", file=sys.stderr)
    return 2 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
