#!/usr/bin/env python3
"""mutation-probe.py - does each fixture suite notice when the check it covers is broken?

For every subject a suite covers (its `# covers:` / `// covers:` header, else the suite's own name: test-<x>.sh,
<x>-test.py, ...), the probe makes two mutants in a private copy of the repo and runs the covering suite against each:

  stub    the subject replaced by a stub that exits 0 and prints nothing - "always allow" for a hook, "all green" for a
          check script; language-aware by extension (.cjs/.js node, .py python, .sh bash)
  delete  the subject removed

A suite that stays GREEN under a mutant does not test its subject: that is a finding with a ready pass-through example.
Before the mutants, each suite runs once unmutated; a suite that is red there cannot measure anything and is reported
as NOT MEASURED, which is red too ("not run" is never green).

Why (weak-checks run 2026-11-29; the operator: "make sure checks are built robustly from now on, generic and
independent of topic, area, kind of check"): 204 mutants by hand, 35 stayed green - nine suites with their gate
deleted, seven with the gate's decision removed. The probe measures that for every check, without knowing its topic.

Usage:
  mutation-probe.py [--root DIR] [--gate NAME | --suite FILE | --changed REF] [--jobs N] [--timeout S] [--json OUT]
                    [--list]
    --gate NAME   fast mode: only the subjects named NAME (basename without extension) and their suites
    --suite FILE  only the pairs of this suite (path relative to the root, or its basename)
    --changed REF only the pairs whose subject or suite changed since REF (`git diff REF...HEAD`) - the PR mode
    --list        print the pairs and exit
Exit 0 = every mutant was killed (or its survival is declared with a reason in scripts/mutation-probe.json),
1 = a mutant survived or a suite could not be measured, 2 = usage error / nothing to probe.
Declared survivors: scripts/mutation-probe.json {"accepted": [{"subject", "suite", "mutant", "reason"}]} - a reason
is required, an entry without one counts as not declared. Runs on Linux and macOS (bash from Python on Windows is
WSL's, docs/os-traps.md OS-14).
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

SUITE_GLOBS = (r"test-.*\.sh", r".*-test\.sh", r".*-test\.py", r"test-.*\.py", r"test-.*\.cjs", r".*-test\.cjs")
SUBJECT_DIRS = ("helpers", "scripts")
SUBJECT_EXT = (".cjs", ".js", ".py", ".sh")
STUBS = {
    ".cjs": "#!/usr/bin/env node\nprocess.exit(0);\n",
    ".js": "#!/usr/bin/env node\nprocess.exit(0);\n",
    ".py": "#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n",
    ".sh": "#!/usr/bin/env bash\nexit 0\n",
}
RESULT_RX = re.compile(r"^RESULT (\d+)/(\d+)", re.M)
COVERS_RX = re.compile(r"^(?:#|//) covers:(.*)$", re.M)


def is_suite(name):
    return any(re.fullmatch(g, name) for g in SUITE_GLOBS)


def discover(root):
    """[(subject_rel, suite_rel)] - every pair a suite declares, and the name fallback."""
    subjects = {}
    for d in SUBJECT_DIRS:
        p = os.path.join(root, d)
        if not os.path.isdir(p):
            continue
        for f in sorted(os.listdir(p)):
            stem, ext = os.path.splitext(f)
            if ext in SUBJECT_EXT and not is_suite(f) and os.path.isfile(os.path.join(p, f)):
                subjects.setdefault(stem, []).append(d + "/" + f)
    pairs = []
    sdir = os.path.join(root, "scripts")
    for f in sorted(os.listdir(sdir)) if os.path.isdir(sdir) else []:
        if not is_suite(f):
            continue
        with open(os.path.join(sdir, f), encoding="utf-8", errors="replace") as fh:
            head = fh.read(4000)
        m = COVERS_RX.search(head)
        names = [os.path.splitext(n)[0] for n in re.split(r"[\s,]+", m.group(1).strip())] if m else []
        names = [n for n in names if n]
        if not names:
            names = [re.sub(r"^test-|-test$", "", os.path.splitext(f)[0])]
        for n in names:
            for subj in subjects.get(n, []):
                if subj != "scripts/" + f:
                    pairs.append((subj, "scripts/" + f))
    return sorted(set(pairs))


def runner(suite):
    ext = os.path.splitext(suite)[1]
    if ext == ".sh":
        return [shutil.which("bash") or "bash", suite]
    if ext == ".py":
        return [sys.executable, suite]
    return [shutil.which("node") or "node", suite]


def run_suite(cwd, suite, timeout):
    t0 = time.time()
    env = dict(os.environ, MUTATION_PROBE="1")
    try:
        r = subprocess.run(runner(suite), cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           encoding="utf-8", errors="replace", timeout=timeout, env=env)
        rc, out = r.returncode, (r.stdout or "") + (r.stderr or "")
    except subprocess.TimeoutExpired as e:
        rc, out = "timeout", str(e.stdout or "")
    res = RESULT_RX.findall(out)
    return rc, out, (res[-1] if res else None), round(time.time() - t0, 1)


def load_accepted(root):
    p = os.path.join(root, "scripts", "mutation-probe.json")
    if not os.path.isfile(p):
        return {}
    with open(p, encoding="utf-8-sig") as src:
        data = json.load(src)
    acc = {}
    for e in data.get("accepted", []):
        if str(e.get("reason", "")).strip():
            acc[(e.get("subject"), e.get("suite"), e.get("mutant"))] = e["reason"].strip()
    return acc


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument("--gate")
    ap.add_argument("--suite")
    ap.add_argument("--changed")
    ap.add_argument("--jobs", type=int, default=max(1, min(4, (os.cpu_count() or 2))))
    ap.add_argument("--timeout", type=int, default=600)
    ap.add_argument("--json")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    if os.name == "nt":
        print("mutation-probe: not on Windows - bash started from Python there is WSL's (docs/os-traps.md OS-14); "
              "the CI job runs on Linux", file=sys.stderr)
        return 2
    pairs = discover(root)
    if a.gate:
        pairs = [p for p in pairs if os.path.splitext(os.path.basename(p[0]))[0] == a.gate]
    if a.suite:
        pairs = [p for p in pairs if p[1] == a.suite or os.path.basename(p[1]) == os.path.basename(a.suite)]
    if a.changed:
        r = subprocess.run(["git", "-C", root, "diff", "--name-only", f"{a.changed}...HEAD"], capture_output=True,
                           text=True, encoding="utf-8", errors="replace")
        if r.returncode != 0:
            print(f"mutation-probe: git diff {a.changed}...HEAD failed: {r.stderr.strip()}", file=sys.stderr)
            return 2
        changed = set(r.stdout.split())
        pairs = [p for p in pairs if p[0] in changed or p[1] in changed]
        if not pairs:
            print(f"mutation-probe: no covered subject or suite changed since {a.changed} - nothing to probe")
            return 0
    if not pairs:
        print("mutation-probe: nothing to probe (no suite covers that subject)" if (a.gate or a.suite)
              else "mutation-probe: no pair discovered - the discovery is broken", file=sys.stderr)
        return 2
    if a.list:
        for s, t in pairs:
            print(f"{s} <- {t}")
        print(f"{len(pairs)} pair(s)")
        return 0
    accepted = load_accepted(root)
    t_start = time.time()
    suites = sorted({t for _, t in pairs})
    jobs = [("base", None, t) for t in suites] + [(m, s, t) for s, t in pairs for m in ("stub", "delete")]
    work = tempfile.mkdtemp(prefix="mutation-probe-")
    copies = []
    try:
        n = max(1, min(a.jobs, len(jobs)))
        for i in range(n):
            c = os.path.join(work, f"w{i}")
            shutil.copytree(root, c, symlinks=True, ignore=shutil.ignore_patterns("node_modules", "__pycache__"))
            copies.append(c)
        free = list(copies)
        import threading
        lock = threading.Lock()

        def take():
            with lock:
                return free.pop()

        def give(c):
            with lock:
                free.append(c)

        def one(job):
            mutant, subj, suite = job
            c = take()
            try:
                saved = None
                if subj:
                    p = os.path.join(c, subj)
                    with open(p, "rb") as fh:
                        saved = fh.read()
                    mode = os.stat(p).st_mode
                    if mutant == "delete":
                        os.remove(p)
                    else:
                        with open(p, "w", encoding="utf-8", newline="\n") as fh:
                            fh.write(STUBS[os.path.splitext(subj)[1]])
                try:
                    rc, out, res, secs = run_suite(c, suite, a.timeout)
                finally:
                    if subj:
                        with open(p, "wb") as fh:
                            fh.write(saved)
                        os.chmod(p, mode)
                return {"mutant": mutant, "subject": subj, "suite": suite, "rc": rc, "result": res, "secs": secs,
                        "tail": out.strip().splitlines()[-3:] if out.strip() else []}
            finally:
                give(c)

        # base runs first: a suite red without a mutant cannot measure one
        with ThreadPoolExecutor(n) as ex:
            base = list(ex.map(one, [j for j in jobs if j[0] == "base"]))
        base_red = {b["suite"] for b in base if b["rc"] != 0}
        with ThreadPoolExecutor(n) as ex:
            rows = list(ex.map(one, [j for j in jobs if j[0] != "base" and j[2] not in base_red]))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    survivors, declared, killed = [], [], 0
    for r in rows:
        if r["rc"] == 0:
            key = (r["subject"], r["suite"], r["mutant"])
            (declared if key in accepted else survivors).append(r)
        else:
            killed += 1
    for b in base:
        if b["suite"] in base_red:
            print(f"  NOT MEASURED  {b['suite']}: red without a mutant (rc={b['rc']}) - {' | '.join(b['tail'])[:200]}")
    for r in survivors:
        res = f", RESULT {r['result'][0]}/{r['result'][1]}" if r["result"] else ""
        print(f"  SURVIVED  {r['mutant']:6} {r['subject']} <- {r['suite']} (rc=0{res})")
    for r in declared:
        print(f"  declared  {r['mutant']:6} {r['subject']} <- {r['suite']}: {accepted[(r['subject'], r['suite'], r['mutant'])]}")
    secs = round(time.time() - t_start, 1)
    print(f"mutation-probe: {len(pairs)} pair(s), {len(rows)} mutant(s): {killed} killed, {len(survivors)} survived, "
          f"{len(declared)} declared, {len(base_red)} suite(s) not measured; {secs} s with {n} job(s)")
    if a.json:
        with open(a.json, "w", encoding="utf-8", newline="\n") as fh:
            json.dump({"pairs": len(pairs), "seconds": secs, "jobs": n, "base": base, "rows": rows}, fh, indent=1)
    return 1 if survivors or base_red else 0


if __name__ == "__main__":
    sys.exit(main())
