#!/usr/bin/env python3
"""json-reader-lint: a helper reads its JSON files through helpers/read-rules.cjs, not with its own
`JSON.parse(fs.readFileSync(...))`.

WHY (weak-checks audit 2026-11-29, measured on copies): the own readers sat in a try/catch whose fallback is "no
rules", so a UTF-8 byte order mark or one comma too many switched an instance's rules off without a word
(mechanism-guard, live-read-gate and release-freeze-gate let through what they held before; a broken
stop-checks.json dropped every instance stop check). read-rules.cjs takes the BOM off and records a parse error,
which the stop dispatcher names at the turn end.

The readers left from before are listed with their count in scripts/json-reader-lint-allow.json. The list only
shrinks: a file over its count, or a file not on it, is a finding; a file under its count is one too (lower the
number, so the old form cannot come back unseen).
The Python side has its own twin: scripts/json_file.py with the shrink-only scripts/py-json-reader-lint.py (PR #726,
in the train when this was written). The two lists are kept apart on purpose (one per language), but a reader moved
from one language to the other lowers the count on its own side.
Usage: python3 scripts/json-reader-lint.py [--root <dir>]   exit 0 = clean, 1 = findings, 2 = the list is unreadable
"""
import json
import pathlib
import re
import sys

COMMENT = re.compile(r"/\*.*?\*/|//[^\n]*", re.S)
DIRECT = re.compile(r"JSON\.parse\(\s*fs\.readFileSync\(")
SELF = "read-rules.cjs"


def counts(root):
    out = {}
    for f in sorted((root / "helpers").glob("*.cjs")):
        if f.name == SELF:
            continue
        n = len(DIRECT.findall(COMMENT.sub("", f.read_text(encoding="utf-8"))))
        if n:
            out[f.name] = n
    return out


def main(argv):
    root = pathlib.Path(argv[argv.index("--root") + 1]) if "--root" in argv else pathlib.Path(__file__).resolve().parent.parent
    allow_file = root / "scripts" / "json-reader-lint-allow.json"
    try:
        allow = json.loads(allow_file.read_text(encoding="utf-8-sig")).get("allowed", {})
    except (OSError, ValueError) as e:
        print(f"json-reader-lint: the list {allow_file} cannot be read ({e}) - NOT checked")
        return 2
    have = counts(root)
    bad = []
    for name, n in have.items():
        a = int(allow.get(name, 0))
        if n > a:
            bad.append(f"helpers/{name}: {n} own JSON reader(s), {a} allowed - read through helpers/read-rules.cjs "
                       "(readJson / parseJsonFile)")
    for name, a in allow.items():
        n = have.get(name, 0)
        if n < int(a):
            bad.append(f"helpers/{name}: {n} own JSON reader(s) left, the list allows {a} - lower it to {n} "
                       "in scripts/json-reader-lint-allow.json (the list only shrinks)")
    for b in bad:
        print(f"JSON-READER: {b}")
    print(f"json-reader-lint: {len(bad)} finding(s), {sum(have.values())} own reader(s) left in {len(have)} file(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
