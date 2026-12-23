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
  block-by-name          a fixture that asserts a block by grepping the gate's NAME (`*PREMISE-GATE*) ok "… blocks"`,
                         `grep -q PREMISE-GATE <<<"$out" && ok "… blocks"`) - the name stands in hints and in an
                         `allow` too; scripts/fixture-lib.sh `assert_block`

Check code is chosen by ROLE, not by name, for catch-allows: the files named like a check (gate, guard, check, lint,
audit, stop-) are the seed; added are the files a wiring file starts (the hook table, the CI workflows, the local
lint, the session start, the stop checks) and every file those load into their own process (`require('./x')`,
`import x`, a loader call naming `x.py`). A judge or a rules reader that a gate imports decides with the gate - found
2026-11-30: the same `catch (e) { return true; }` was reported in a file named *gate* and passed in the merge gates'
judge, the one rules reader and the ledger check, whose names match no glob.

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
import io
import json
import os
import re
import subprocess
import sys
import tokenize

BASELINE = "scripts/check-idiom-baseline.json"
SELF = ("scripts/check-idiom-lint.py", "scripts/test-check-idiom-lint.sh")   # they carry the idioms as data
MARKER = re.compile(r"CHECK-OK:\s*\S.{2,}")
_NAME = r"[A-Z][A-Z0-9]*-[A-Z0-9-]+"   # a gate's name as it stands in its output: PREMISE-GATE, CLASS-FIRST
RULES = {
    "missing-subject-exit0": {
        "globs": ["scripts/test-*.sh", "scripts/*.sh", "helpers/*.sh"],
        "rx": re.compile(r"^(?=.*(?:resolve|\[ -[fedx] |test -[fedx] |not in this layout|command -v))"
                         r".*\|\|\s*\{[^}\n]*\bexit 0\b", re.M),
    },
    "catch-allows": {
        "by_role": True,   # the globs are the seed; role_files() adds what is wired and what those load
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
        # two spellings of "the name is in the output -> ok ... block": a case arm, and a test in front of `&& ok`
        "rx": re.compile(r"^(?![^\n]*(?:deny|decision))[^\n]*(?:\*[\"']?\[?" + _NAME + r"\]?[\"']?\*\)\s*"
                         r"|(?:grep|==|=~)[^\n]*" + _NAME + r"[^\n]*&&\s*)ok\s+\"[^\"]*\bblock", re.M),
    },
}
# check code by role (rule catch-allows): the files a wiring file starts, and what check code loads in-process
WIRING = ("hooks/hooks.json", "hooks/pretool-gates.json", ".github/workflows/*.yml", "scripts/ci-lint-local.sh", "helpers/session-bootup.sh",
          "templates/rules-instance/stop-checks.json")
CODE_DIRS = ("helpers", "scripts")
CODE_EXT = (".cjs", ".js", ".py")
JS_REQUIRE = re.compile(r"require\(\s*['\"](\.{1,2}/[^'\"]+)['\"]\s*\)")
PY_LOADER = re.compile(r"spec_from_file_location|SourceFileLoader|import_module|exec_module")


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


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
        return fh.read()


def code_files(root):
    out = []
    for d in CODE_DIRS:
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            if f.endswith(CODE_EXT) and os.path.isfile(os.path.join(p, f)):
                out.append(d + "/" + f)
    return out


def no_comments(text):
    """Python text without its comments: a file named in one is not loaded (2026-12-22: one mention made a file check code)."""
    try:
        for t in reversed([t for t in tokenize.generate_tokens(io.StringIO(text).readline) if t.type == tokenize.COMMENT]):
            lines = io.StringIO(text).readlines()   # the tokenizer's lines: splitlines() also breaks at a form feed
            row, col = t.start[0] - 1, t.start[1]
            lines[row] = lines[row][:col] + lines[row][col + len(t.string):]
            text = "".join(lines)
    except (tokenize.TokenError, SyntaxError):
        pass  # CHECK-OK: unreadable Python keeps its comments, so the file set is wider, never narrower
    return text


def imports(rel, text, by_base):
    """The code files `rel` loads into its own process: require('./x'), import x, a loader call naming x.py."""
    out = set()
    d = os.path.dirname(rel)
    if rel.endswith(".py"):
        text = no_comments(text)
        loader = bool(PY_LOADER.search(text))
        for base, target in by_base.items():
            if not base.endswith(".py") or target == rel:
                continue
            stem = base[:-3]
            if stem.isidentifier() and re.search(r"^\s*(?:import|from)\s+" + re.escape(stem) + r"\b", text, re.M):
                out.add(target)
            elif loader and re.search(r"(?<![\w.-])" + re.escape(base) + r"(?![\w-])", text):
                out.add(target)
    else:
        for m in JS_REQUIRE.finditer(text):
            want = os.path.normpath(os.path.join(d, m.group(1))).replace(os.sep, "/")
            for cand in (want, want + ".cjs", want + ".js"):
                if cand in by_base.values():
                    out.add(cand)
    return out


def role_files(root, named):
    """Check code by ROLE: the files named like a check, the ones a wiring file starts (hook table, CI workflow,
    local lint, session start), and everything those load into their own process - a judge or a reader a gate
    imports decides with the gate, whatever its name."""
    files = code_files(root)
    by_base = {os.path.basename(f): f for f in files}
    texts = {}
    wiring = ""
    for g in WIRING:
        d, pat = os.path.split(g)
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            if fnmatch.fnmatch(f, pat) and os.path.isfile(os.path.join(p, f)):
                wiring += read(root, (d + "/" if d else "") + f) + "\n"
    role = set(named)
    for base, f in by_base.items():
        if re.search(r"(?<![\w.-])" + re.escape(base) + r"(?![\w-])", wiring):
            role.add(f)
    todo = sorted(role)
    while todo:
        f = todo.pop()
        if f not in by_base.values():
            continue
        if f not in texts:
            texts[f] = read(root, f)
        for g in imports(f, texts[f], by_base):
            if g not in role:
                role.add(g)
                todo.append(g)
    return sorted(f for f in role if f in by_base.values())


def scan(root):
    """{rule: {file: [line numbers of unmarked sites]}}"""
    hits = {}
    for rule, spec in RULES.items():
        rels = files_for(root, spec["globs"])
        if spec.get("by_role"):
            rels = role_files(root, rels)
        for rel in rels:
            if rel in SELF:
                continue
            text = read(root, rel)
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
        if git(root, "rev-parse", "--verify", "--quiet", a.main_ref + "^{commit}").returncode != 0:
            print(f"check-idiom-lint: --main-ref {a.main_ref} is no commit here - nothing judged (a ref that cannot "
                  f"be read is never 'main has no baseline')", file=sys.stderr)
            return 2
        p = os.path.join(root, BASELINE)
        if not os.path.isfile(p):
            print(f"check-idiom-lint: no baseline ({BASELINE}) on {a.main_ref} or in the tree", file=sys.stderr)
            return 2
        with open(p, encoding="utf-8-sig") as src:
            base = json.load(src).get("baseline", {})
        print(f"  --  FIRST ARRIVAL: {a.main_ref} carries no {BASELINE} - compared with the tree's own baseline, so "
              f"the branch under test sets its own counts; closed by the merge that brings the file there")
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
