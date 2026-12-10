#!/usr/bin/env python3
"""fixture-counts.py - every suite's `RESULT <pass>/<total>` against the counts main holds.

CI used to read only each suite's exit code: a suite that ended before its cases (a skip, a module that exits while it
is loaded, an early `exit 0`) was green, and nothing compared how many cases ran (weak-checks run 2026-11-29). The CI
loop now writes each suite's output to a log; this script reads the logs and holds the run when

  * a suite main counts (`counts`) prints no RESULT line, or fewer cases than main counts for it - unless the
    head's file names the suite under `lowered` with a reason (a deliberate drop is said, never silent);
  * a suite prints RESULT with pass < total;
  * a NEW suite (neither counted nor `legacy` on main) prints no RESULT line - new suites use scripts/fixture-lib.sh;
  * the head's `legacy` list names a suite main's does not (the list of suites still without a RESULT line only
    shrinks).

Counts are a floor: an int for every OS, or {"Linux": n, "macOS": n, "Windows": n} where an OS runs other cases.
An OS without a number is reported, not compared.

  fixture-counts.py --logs DIR --os OS [--main-ref REF]   compare (DIR holds <suite>.log; OS = runner.os)
  fixture-counts.py --logs DIR --os OS --write            raise the head's counts to what the logs show
  fixture-counts.py --selftests [--root DIR]              list the `--selftest` entry points CI runs
  fixture-counts.py --suites [--shard I/N] [--root DIR]   list the fixture suites CI runs (shard I of N)
  fixture-counts.py --logs DIR --os OS --shard I/N        compare one shard: only its own suites must have a log

Shards (2026-12-10): the CI fixture step runs on macOS and Windows in N parallel jobs - on Windows all suites in one
job took 55 min (run 48425271344). The split is round robin over the discovered list (the CI's three naming shapes per
language: shell, then Python, then node, each sorted): deterministic, one source for the CI loop and this comparison.
A suite main counts that the head no longer has belongs to shard 1, so its missing log is still red exactly once.
Exit 0 = all held, 1 = a suite fell short, 2 = usage / unreadable input.
"""
import argparse
import fnmatch
import json
import os
import re
import subprocess
import sys

COUNTS = "scripts/fixture-counts.json"
RESULT_RX = re.compile(r"^RESULT (\d+)/(\d+)", re.M)
SELFTEST_RX = {
    ".cjs": re.compile(r"""argv[^\n]*['"]--selftest['"]|['"]--selftest['"][^\n]*argv"""),
    ".py": re.compile(r"""['"]--selftest['"]\s*(in|==)\s*sys\.argv|sys\.argv[^\n]*['"]--selftest['"]"""),
    ".sh": re.compile(r"""\$\{?1[:-]*\}?"?\s*=\s*"?--selftest|^\s*--selftest\)""", re.M),
}


def root_dir():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def read_json(text, where):
    try:
        return json.loads(text)
    except ValueError as e:
        print(f"fixture-counts: {where} is not JSON: {e}", file=sys.stderr)
        sys.exit(2)


def main_counts(root, ref):
    r = subprocess.run(["git", "-C", root, "show", f"{ref}:{COUNTS}"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        return None
    return read_json(r.stdout, f"{ref}:{COUNTS}")


def floor_for(entry, os_name):
    if isinstance(entry, int):
        return entry
    if isinstance(entry, dict):
        return entry.get(os_name)
    return None


def selftests(root):
    found = []
    for d in ("helpers", "scripts"):
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            ext = os.path.splitext(f)[1]
            rx = SELFTEST_RX.get(ext)
            if not rx or f == "fixture-counts.py":
                continue
            with open(os.path.join(p, f), encoding="utf-8", errors="replace") as fh:
                if rx.search(fh.read()):
                    found.append(f"{d}/{f}")
    return found


SUITE_GLOBS = (("test-*.sh", "*-test.sh"), ("*-test.py", "test-*.py"), ("test-*.cjs", "*-test.cjs"))


def suites(root):
    """The fixture suites the CI loop runs, in its order: shell, Python, node; each language sorted, each file once."""
    p = os.path.join(root, "scripts")
    names = sorted(os.listdir(p)) if os.path.isdir(p) else []
    out = []
    for globs in SUITE_GLOBS:
        out += [f"scripts/{f}" for f in names if any(fnmatch.fnmatchcase(f, g) for g in globs)]
    return out


def parse_shard(text):
    m = re.fullmatch(r"(\d+)/(\d+)", text or "")
    if not m or not 1 <= int(m.group(1)) <= int(m.group(2)):
        return None
    return int(m.group(1)), int(m.group(2))


def shard_of(name, listed, n):
    """Shard (1-based) of a suite by its base name; a name the head does not list is shard 1."""
    return listed.index(name) % n + 1 if name in listed else 1


def results(logs):
    out = {}
    for f in sorted(os.listdir(logs)):
        if not f.endswith(".log"):
            continue
        with open(os.path.join(logs, f), encoding="utf-8", errors="replace") as fh:
            m = RESULT_RX.findall(fh.read())
        out[f[:-4]] = (int(m[-1][0]), int(m[-1][1])) if m else None
    return out


def main(argv=None):
    # the lists this prints are read by shell loops; on Windows Python writes CRLF and a name then ends in \r (Windows
    # review of #935, B1: test-fixture-counts.sh 20/22 there; the same cause had made 1 of 2 selftests run) - fix it here,
    # at the producer, for every reader
    try:
        sys.stdout.reconfigure(newline="\n")
        sys.stderr.reconfigure(encoding="utf-8")
    except (AttributeError, ValueError):  # CHECK-OK: a stream without reconfigure (a test double) keeps its own newline
        pass
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--logs")
    ap.add_argument("--os", dest="os_name")
    ap.add_argument("--main-ref", default="origin/main")
    ap.add_argument("--root", default=root_dir())
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--selftests", action="store_true")
    # --partial (2026-12-08): only the suites with a log are judged - the local fast push lint runs the touched suites
    # alone, and "counted on main, but no log" would name every suite it did not run.
    ap.add_argument("--partial", action="store_true")
    ap.add_argument("--suites", action="store_true")
    ap.add_argument("--shard", default="1/1")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    shard = parse_shard(a.shard)
    if shard is None:
        print(f"fixture-counts: --shard wants I/N with 1 <= I <= N, got {a.shard!r}", file=sys.stderr)
        return 2
    listed = [os.path.basename(f) for f in suites(root)]
    if a.suites:
        for f in suites(root):
            if shard_of(os.path.basename(f), listed, shard[1]) == shard[0]:
                print(f)
        return 0
    if a.selftests:
        for f in selftests(root):
            print(f)
        return 0
    if not a.logs or not a.os_name or not os.path.isdir(a.logs):
        ap.print_usage(sys.stderr)
        return 2
    head_path = os.path.join(root, COUNTS)
    with open(head_path, encoding="utf-8") as fh:
        head = read_json(fh.read(), COUNTS)
    main = main_counts(root, a.main_ref)
    if main is None:
        print(f"  --  {a.main_ref}:{COUNTS} not readable - compared with the head's own file (first run of the ratchet)")
        main = head
    got = results(a.logs)
    if not got:
        print(f"fixture-counts: no suite log in {a.logs} - the loop wrote nothing", file=sys.stderr)
        return 2
    if a.write:
        counts = head.setdefault("counts", {})
        for suite, res in got.items():
            if res is None:
                continue
            cur = counts.get(suite)
            if isinstance(cur, dict):
                cur[a.os_name] = max(res[1], cur.get(a.os_name) or 0)
            else:
                counts[suite] = max(res[1], cur or 0)
        head["legacy"] = sorted(s for s in head.get("legacy", []) if got.get(s) is None and s not in counts)
        with open(head_path, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(head, fh, indent=1, sort_keys=True)
            fh.write("\n")
        print(f"fixture-counts: {COUNTS} written for {a.os_name}")
        return 0
    m_counts, m_legacy = main.get("counts", {}), set(main.get("legacy", []))
    lowered = {k: v for k, v in head.get("lowered", {}).items() if str(v).strip()}
    bad = []
    for suite in sorted(set(head.get("legacy", [])) - m_legacy):
        bad.append(f"{suite}: added to `legacy` - that list only shrinks; a suite prints RESULT through fixture-lib.sh")
    uncompared = 0
    for suite, res in sorted(got.items()):
        floor = floor_for(m_counts.get(suite), a.os_name) if suite in m_counts else None
        if res is None:
            if suite in m_counts:
                bad.append(f"{suite}: main counts {m_counts[suite]} case(s), this run printed no RESULT line")
            elif suite not in m_legacy:
                bad.append(f"{suite}: a new suite without a RESULT line - source scripts/fixture-lib.sh and end with fixture_end")
            continue
        p, t = res
        if p < t:
            bad.append(f"{suite}: RESULT {p}/{t}")
        if suite in m_counts and floor is None:
            uncompared += 1
        elif floor is not None and t < floor:
            if suite in lowered:
                print(f"  lowered  {suite}: {t} < {floor} on {a.os_name} - {lowered[suite]}")
            else:
                bad.append(f"{suite}: {t} case(s) on {a.os_name}, main counts {floor} - fewer cases ran "
                           f"(a deliberate drop goes under `lowered` with its reason)")
    for suite in sorted(m_counts):
        if shard_of(suite, listed, shard[1]) != shard[0]:
            continue  # another shard's job runs it and holds its log
        if not a.partial and suite not in got and floor_for(m_counts[suite], a.os_name) is not None:
            bad.append(f"{suite}: counted on main, but no log - the suite did not run")
    for b in bad:
        print(f"  FAIL {b}")
    n_res = sum(1 for r in got.values() if r)
    print(f"fixture-counts: {len(got)} suite log(s) on {a.os_name} (shard {shard[0]}/{shard[1]}), {n_res} with a RESULT line, "
          f"{len(got) - n_res} without ({len(m_legacy)} on the legacy list of main), {uncompared} without a floor "
          f"for this OS; {len(bad)} shortfall(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
