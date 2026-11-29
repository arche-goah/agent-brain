#!/usr/bin/env python3
"""py-json-reader-lint: a core Python script reads a JSON file through scripts/json_file.py, not with its own
`json.load(open(p, encoding="utf-8"))` or `json.loads(p.read_text(encoding="utf-8"))`.

WHY (weak-checks audit 2026-11-29, measured on copies): plain `utf-8` fails on a UTF-8 byte order mark (what Windows
PowerShell 5.1 writes with `Out-File -Encoding utf8`), and the readers sat in a try/except whose fallback is "no
file" - a BOM'd or slightly broken stop-checks.json was reported as absent by hook-coverage.py and template-drift.py.
json_file.load() takes the BOM off and names a broken file. The Python half of scripts/json-reader-lint.py (the
helpers' own JSON readers, helpers/read-rules.cjs).

What counts (read from the AST, so a call split over lines counts): `json.load(open(..., encoding="utf-8"))`,
`json.load(f)` inside `with open(..., encoding="utf-8") as f`, and `json.loads(<x>.read_text(encoding="utf-8"))` or
`json.loads(open(..., encoding="utf-8").read())`. `utf-8-sig` passes. Fixture files (`*-test.py`, `test-*.py`) are
not counted: they read what they wrote themselves.

The readers left from before are listed with their count in scripts/py-json-reader-lint-allow.json. The list only
shrinks: a file over its count, or a file not on it, is a finding; a file under its count is one too (lower the
number, so the old form cannot come back unseen).
Usage: python3 scripts/py-json-reader-lint.py [--root <dir>]   exit 0 = clean, 1 = findings, 2 = the list is unreadable
"""
import ast
import pathlib
import sys

SELF = "json_file.py"


def plain_utf8(call):
    """True for open(..., encoding="utf-8") / x.read_text(encoding="utf-8") (also positional), not utf-8-sig."""
    if not isinstance(call, ast.Call):
        return False
    enc = next((k.value for k in call.keywords if k.arg == "encoding"), None)
    f = call.func
    if enc is None:
        if isinstance(f, ast.Name) and f.id == "open" and len(call.args) >= 4:
            enc = call.args[3]
        elif isinstance(f, ast.Attribute) and f.attr == "read_text" and call.args:
            enc = call.args[0]
    if not (isinstance(enc, ast.Constant) and isinstance(enc.value, str)):
        return False
    if enc.value.lower().replace("_", "-") not in ("utf-8", "utf8"):
        return False
    return (isinstance(f, ast.Name) and f.id == "open") or (isinstance(f, ast.Attribute) and f.attr == "read_text")


def is_json(call, name):
    f = call.func
    return isinstance(f, ast.Attribute) and f.attr == name and isinstance(f.value, ast.Name) and f.value.id == "json"


def sites(src, name="<src>"):
    """Line numbers of every own JSON reader in `src`."""
    tree = ast.parse(src, name)
    handles = set()  # names bound by `with open(..., encoding="utf-8") as <name>`
    for n in ast.walk(tree):
        if isinstance(n, (ast.With, ast.AsyncWith)):
            for it in n.items:
                if plain_utf8(it.context_expr) and isinstance(it.optional_vars, ast.Name):
                    handles.add(it.optional_vars.id)
    out = []
    for n in ast.walk(tree):
        if not (isinstance(n, ast.Call) and n.args):
            continue
        a = n.args[0]
        if is_json(n, "load") and (plain_utf8(a) or (isinstance(a, ast.Name) and a.id in handles)):
            out.append(n.lineno)
        elif is_json(n, "loads"):
            if plain_utf8(a):
                out.append(n.lineno)
            elif (isinstance(a, ast.Call) and isinstance(a.func, ast.Attribute) and a.func.attr == "read"
                  and plain_utf8(a.func.value)):
                out.append(n.lineno)
    return sorted(out)


def counts(root):
    out = {}
    for f in sorted((root / "scripts").glob("*.py")):
        if f.name == SELF or f.name.endswith("-test.py") or f.name.startswith("test-"):
            continue
        n = len(sites(f.read_text(encoding="utf-8"), str(f)))
        if n:
            out[f.name] = n
    return out


def main(argv):
    root = pathlib.Path(argv[argv.index("--root") + 1]) if "--root" in argv else pathlib.Path(__file__).resolve().parent.parent
    allow_file = root / "scripts" / "py-json-reader-lint-allow.json"
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    import json_file
    try:
        allow = json_file.load(allow_file, missing={}).get("allowed", {})
    except (json_file.Unreadable, AttributeError) as e:
        print(f"py-json-reader-lint: the list {allow_file} cannot be read ({e}) - NOT checked")
        return 2
    have = counts(root)
    bad = []
    for name, n in have.items():
        a = int(allow.get(name, 0))
        if n > a:
            bad.append(f"scripts/{name}: {n} own JSON reader(s) with plain utf-8, {a} allowed - read through "
                       "scripts/json_file.py (json_file.load)")
    for name, a in allow.items():
        n = have.get(name, 0)
        if n < int(a):
            bad.append(f"scripts/{name}: {n} own JSON reader(s) left, the list allows {a} - lower it to {n} "
                       "in scripts/py-json-reader-lint-allow.json (the list only shrinks)")
    for b in bad:
        print(f"PY-JSON-READER: {b}")
    print(f"py-json-reader-lint: {len(bad)} finding(s), {sum(have.values())} own reader(s) left in {len(have)} file(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
