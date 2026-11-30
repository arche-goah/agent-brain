#!/usr/bin/env python3
"""check-idiom-lint.py - four idioms that make a check green without checking, held in check code.

Weak-checks run 2026-11-29 (the operator: "make sure checks are built robustly from now on, generic and independent
of topic, area, kind of check"): the same few lines turned checks green in every area of the core. Each is
forbidden in check code unless the line (or the line right above it) carries `CHECK-OK: <reason>`:

  missing-subject-exit0  a suite or check ends with exit 0 when its subject is missing (`resolve … || { …; exit 0; }`)
                         - in the core repo a missing subject is a defect; scripts/fixture-lib.sh `need_subject`
  catch-allows           a catch / except that directly allows, passes or returns empty in a gate or a check -
                         a crash reads as "nothing found"
  or-true                `|| true` on a command in a check script - its failure can no longer reach the verdict
  block-by-name          a fixture that asserts a block by grepping the gate's NAME (`*PREMISE-GATE*) ok "… blocks"`)
                         - the name stands in hints and in an `allow` too; scripts/fixture-lib.sh `assert_block`

The sites that existed when the lint arrived stand in scripts/check-idiom-baseline.json (rule -> file -> count). A
file with more unmarked sites than main's baseline is red: no NEW site without a marker. The baseline only shrinks;
`--write` rewrites it from the tree (a raise shows in the diff and is compared with main's file anyway).

`--changed REF` judges only the files the tree changes against its merge base with REF (commits, uncommitted edits
and untracked files): a file the branch under test does not touch keeps main's state and is main's business. Found
2026-11-29 by overlay runs on other PRs: a baseline written after a rewrite reported every file the rewrite touched
as "above baseline" on every branch that does not carry it. CI passes it on a PR and in the merge queue.

  check-idiom-lint.py [--root DIR] [--main-ref REF] [--changed REF] [--write] [--list]
Exit 0 = no new site, 1 = a new unmarked site, 2 = usage / unreadable input.
"""
import argparse
import fnmatch
import json
import os
import re
import subprocess
import sys

BASELINE = "scripts/check-idiom-baseline.json"
SELF = ("scripts/check-idiom-lint.py", "scripts/test-check-idiom-lint.sh")   # they carry the idioms as data
MARKER = re.compile(r"CHECK-OK:\s*\S.{2,}")
RULES = {
    "missing-subject-exit0": {
        "globs": ["scripts/test-*.sh", "scripts/*.sh", "helpers/*.sh"],
        "rx": re.compile(r"^(?=.*(?:resolve|\[ -[fedx] |test -[fedx] |not in this layout|command -v))"
                         r".*\|\|\s*\{[^}\n]*\bexit 0\b", re.M),
    },
    "catch-allows": {
        "globs": ["helpers/*gate*.cjs", "helpers/*guard*.cjs", "helpers/*check*.cjs", "helpers/stop-*.cjs",
                  "scripts/*check*.py", "scripts/*lint*.py", "scripts/*gate*.py", "scripts/*audit*.py"],
        "rx": re.compile(r"\bcatch\s*(?:\([^)]*\))?\s*\{\s*(?:/\*[^*]*\*/\s*|//[^\n]*\n\s*)*"
                         r"(?:\}|return\b[^;\n}]*;?\s*\}|process\.exit\(\s*0\s*\)|console\.log\(\s*['\"]\{\}['\"]\s*\))"
                         r"|\bexcept\b[^:\n]*:[ \t]*(?:#[^\n]*)?\n?[ \t]*(?:pass|continue|sys\.exit\(0\)|"
                         r"return(?:[ \t]+(?:None|\[\]|\{\}|\"\"|''|0|True|False))?)[ \t]*(?:#[^\n]*)?$", re.M),
    },
    "or-true": {
        "globs": ["scripts/*.sh", "helpers/*.sh"],
        "rx": re.compile(r"\|\|\s*true\b"),
    },
    "block-by-name": {
        "globs": ["scripts/test-*.sh"],
        "rx": re.compile(r"^(?![^\n]*(?:deny|decision))[^\n]*\*[\"']?\[?[A-Z][A-Z0-9]*-[A-Z0-9-]+\]?[\"']?\*\)\s*ok\s+"
                         r"\"[^\"]*\bblock", re.M),
    },
}


def root_dir():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def files_for(root, globs):
    out = set()
    for g in globs:
        d, pat = os.path.split(g)
        p = os.path.join(root, d)
        for f in os.listdir(p) if os.path.isdir(p) else []:
            if fnmatch.fnmatch(f, pat) and os.path.isfile(os.path.join(p, f)):
                out.add(d + "/" + f)
    return sorted(out)


def scan(root):
    """{rule: {file: [line numbers of unmarked sites]}}"""
    hits = {}
    for rule, spec in RULES.items():
        for rel in files_for(root, spec["globs"]):
            if rel in SELF:
                continue
            with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
                text = fh.read()
            lines = text.split("\n")
            for m in spec["rx"].finditer(text):
                ln = text.count("\n", 0, m.start())
                end = text.count("\n", 0, m.end())
                near = lines[max(0, ln - 1):end + 1]
                if any(MARKER.search(x) for x in near):
                    continue
                hits.setdefault(rule, {}).setdefault(rel, []).append(ln + 1)
    return hits


def git(root, *args):
    return subprocess.run(["git", "-C", root, "-c", "core.quotepath=off", *args], capture_output=True, text=True,
                          encoding="utf-8", errors="replace")


def changed_files(root, ref):
    """Files the tree changes against its merge base with REF, or None when that cannot be read."""
    mb = git(root, "merge-base", ref, "HEAD")
    if mb.returncode != 0:
        return None
    diff = git(root, "diff", "--name-only", "--no-renames", mb.stdout.strip())
    new = git(root, "ls-files", "--others", "--exclude-standard")
    if diff.returncode != 0 or new.returncode != 0:
        return None
    return {x for x in (diff.stdout + new.stdout).splitlines() if x}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=root_dir())
    ap.add_argument("--main-ref", default="origin/main")
    ap.add_argument("--changed", metavar="REF")
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    hits = scan(root)
    changed = None
    if a.changed and not a.write:
        changed = changed_files(root, a.changed)
        if changed is None:
            print(f"check-idiom-lint: --changed {a.changed}: no merge base with HEAD - nothing judged", file=sys.stderr)
            return 2
        hits = {r: {f: v for f, v in fs.items() if f in changed} for r, fs in hits.items()}
        hits = {r: fs for r, fs in hits.items() if fs}
    counts = {r: {f: len(v) for f, v in sorted(fs.items())} for r, fs in sorted(hits.items())}
    if a.write:
        with open(os.path.join(root, BASELINE), "w", encoding="utf-8", newline="\n") as fh:
            json.dump({"_comment": "Written by scripts/check-idiom-lint.py --write: the sites that existed when the lint "
                                   "arrived, per rule and file. Only shrinks; a new site carries CHECK-OK: <reason>.",
                       "baseline": counts}, fh, indent=1, sort_keys=True)
            fh.write("\n")
        print(f"check-idiom-lint: {BASELINE} written ({sum(sum(v.values()) for v in counts.values())} site(s))")
        return 0
    if a.list:
        for r, fs in sorted(hits.items()):
            for f, lns in fs.items():
                print(f"{r}  {f}:{','.join(map(str, lns))}")
        return 0
    base = None
    r = subprocess.run(["git", "-C", root, "show", f"{a.main_ref}:{BASELINE}"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode == 0:
        try:
            base = json.loads(r.stdout).get("baseline", {})
        except ValueError:
            print(f"check-idiom-lint: {a.main_ref}:{BASELINE} is not JSON", file=sys.stderr)
            return 2
    else:
        p = os.path.join(root, BASELINE)
        if not os.path.isfile(p):
            print(f"check-idiom-lint: no baseline ({BASELINE}) on {a.main_ref} or in the tree", file=sys.stderr)
            return 2
        with open(p, encoding="utf-8-sig") as src:
            base = json.load(src).get("baseline", {})
        print(f"  --  {a.main_ref}:{BASELINE} not readable - compared with the tree's own baseline")
    bad, shrunk = [], 0
    for rule, fs in sorted(hits.items()):
        for f, lns in sorted(fs.items()):
            known = base.get(rule, {}).get(f, 0)
            if len(lns) > known:
                bad.append(f"{rule}  {f}: {len(lns)} unmarked site(s), main's baseline {known} - lines "
                           f"{','.join(map(str, lns))}")
    for rule, fs in base.items():
        for f, n in fs.items():
            if changed is not None and f not in changed:
                continue
            if len(hits.get(rule, {}).get(f, [])) < n:
                shrunk += 1
    for b in bad:
        print(f"  FAIL {b}")
    if bad:
        print("  -> fix the idiom (scripts/fixture-lib.sh: need_subject, assert_block; a check that cannot run says so "
              "and is red), or mark the line `CHECK-OK: <why this one is right>` - docs/check-design.md")
    total = sum(len(v) for fs in hits.values() for v in fs.values())
    scope = f" (only the {len(changed)} file(s) changed against {a.changed})" if changed is not None else ""
    print(f"check-idiom-lint: {total} unmarked site(s) in check code{scope}, {len(bad)} file(s) above main's baseline"
          + (f"; {shrunk} baseline entr(ies) can shrink (--write)" if shrunk else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
