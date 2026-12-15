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
`json.loads(open(..., encoding="utf-8").read())`. Only these literal forms: `Path.open`, an `open` outside `with`, a
reader held in a variable or `from json import load` are not seen, so the counted list is not every plain reader.
`utf-8-sig` passes. Fixture files (`*-test.py`, `test-*.py`) are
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


def writes(call):
    """True for an open call whose mode only writes (w, a or x without +): no reader, whatever its encoding. A `+`
    mode reads too (`r+`, `w+`): its json.load is a reader (Windows review of #726, 2026-12-02)."""
    mode = next((k.value for k in call.keywords if k.arg == "mode"), None)
    if mode is None and isinstance(call.func, ast.Name) and call.func.id == "open" and len(call.args) >= 2:
        mode = call.args[1]
    return isinstance(mode, ast.Constant) and isinstance(mode.value, str) and any(c in mode.value for c in "wax") and "+" not in mode.value


def sites(src, name="<src>"):
    """Line numbers of every own JSON reader in `src`.

    A handle is bound by ITS `with` block: `json.load(fh)` counts when the innermost `with ... as fh` around the call
    opens plain utf-8 for reading. Found 2026-11-30 on the train head: a utf-8 WRITE handle named `fh` in its
    own `with` block anywhere in a file turned a later `json.load(fh)` of a utf-8-sig handle of the same
    name into a finding - the names were collected per file."""
    out = []

    def walk(node, bound):
        if isinstance(node, (ast.With, ast.AsyncWith)):
            inner = dict(bound)
            for it in node.items:
                walk(it.context_expr, bound)
                if isinstance(it.optional_vars, ast.Name):
                    c = it.context_expr
                    inner[it.optional_vars.id] = plain_utf8(c) and not writes(c)
            for child in node.body:
                walk(child, inner)
            return
        if isinstance(node, ast.Call) and node.args:
            a = node.args[0]
            if is_json(node, "load") and ((plain_utf8(a) and not writes(a))
                                           or (isinstance(a, ast.Name) and bound.get(a.id))):
                out.append(node.lineno)
            elif is_json(node, "loads"):
                if plain_utf8(a):
                    out.append(node.lineno)
                elif (isinstance(a, ast.Call) and isinstance(a.func, ast.Attribute) and a.func.attr == "read"
                      and plain_utf8(a.func.value)):
                    out.append(node.lineno)
        for child in ast.iter_child_nodes(node):
            walk(child, bound)

    walk(ast.parse(src, name), {})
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
