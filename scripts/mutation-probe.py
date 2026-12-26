#!/usr/bin/env python3
"""mutation-probe.py - does each fixture suite notice when the check it covers is broken?

For every subject a suite covers (its `# covers:` / `// covers:` header, else the suite's own name: test-<x>.sh,
<x>-test.py, ...), the probe makes three mutants in a private copy of the repo and runs the covering suite against
each:

  stub    the subject replaced by an always-allow stub, language-aware by extension: run as a process it exits 0
          and prints nothing ("always allow" for a hook, "all green" for a check script); loaded in-process
          (require / exec_module) it loads and every export is a function that returns nothing - so a suite that
          loads its subject is measured on what its cases read, not on whether it has a closing line
  delete  the subject removed
  invert  the subject's decision inverted at its output: the original runs behind a wrapper, a block (non-zero
          exit, "decision":"block", "permissionDecision":"deny"|"ask") comes out as silence with exit 0, an allow
          comes out as a block with exit 1. A suite green here does not read the decision. Only for suites that
          run the subject as a process: one that loads it in-process is listed as "invert n/a" (the wrapper
          cannot invert a function call), never counted as killed.

A suite that stays GREEN under a mutant does not test its subject: that is a finding with a ready pass-through example.
Before the mutants, each suite runs once unmutated; a suite that is red there cannot measure anything and is reported
as NOT MEASURED, which is red too ("not run" is never green).

Why (weak-checks run 2026-11-29; the operator: "make sure checks are built robustly from now on, generic and
independent of topic, area, kind of check"): 204 mutants by hand, 35 stayed green - nine suites with their gate
deleted, seven with the gate's decision removed. The probe measures that for every check, without knowing its topic.

Usage:
  mutation-probe.py [--root DIR] [--dirs D1,D2] [--gate NAME | --suite FILE | --changed REF] [--main-ref REF]
                    [--jobs N] [--timeout S] [--json OUT] [--list]
    --dirs LIST   the folders (relative to the root, comma-separated) searched for subjects AND suites; default
                  helpers,scripts. An instance adds its own, e.g. --dirs helpers,scripts,scripts/hooks
    --gate NAME   fast mode: only the subjects named NAME (basename without extension) and their suites
    --suite FILE  only the pairs of this suite (path relative to the root, or its basename)
    --changed REF only the pairs whose subject or suite changed since REF (`git diff REF...HEAD`) - the PR mode
    --main-ref REF  the declared survivors may only shrink against REF's scripts/mutation-probe.json: an entry
                  REF does not carry is red. While REF has no such file the tree's own list counts and the run
                  says so (first arrival).
    --list        print the pairs and exit
Exit 0 = every mutant was killed (or its survival is declared in scripts/mutation-probe.json),
1 = a mutant survived, a suite could not be measured, a mutant timed out, or a declaration is new against --main-ref
(an `until` moved later than main's counts as new). A kill is "by a case" when the mutant's RESULT shows fewer passes
than the base run's, else "by exit code only" (red, said apart, not failing the run),
2 = usage error / nothing to probe.
Declared survivors: scripts/mutation-probe.json {"accepted": [{"subject", "suite", "mutant", "reason", "until",
"ref"}]} - `reason` says why, `until` (YYYY-MM-DD) is the day the debt is due, `ref` names where the debt is
tracked (an issue, a PR, a ledger id). An entry missing one of the three, or past its `until`, declares nothing.
Runs on Linux, macOS, and on Windows when the bash it starts is Git Bash (WSL bash is refused, docs/os-traps.md OS-14).
"""
import argparse
import datetime
import glob
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

STALE_COPY_S = 6 * 3600

SUITE_GLOBS = (r"test-.*\.sh", r".*-test\.sh", r".*-test\.py", r"test-.*\.py", r"test-.*\.cjs", r".*-test\.cjs")
DEFAULT_DIRS = "helpers,scripts"
SUBJECT_EXT = (".cjs", ".js", ".py", ".sh")
MUTANTS = ("stub", "delete", "invert")
ACCEPTED = "scripts/mutation-probe.json"
ORIG_TAG = ".mutant-orig"
# always-allow stubs: a process run exits 0 silently, an in-process load gets exports that do nothing
_JS_STUB = ("#!/usr/bin/env node\n"
            "if (require.main === module) process.exit(0);\n"
            "const f = function () {};\n"
            "module.exports = new Proxy(f, { get: (t, k) => (k === 'then' || typeof k === 'symbol' ? undefined : f) });\n")
STUBS = {
    ".cjs": _JS_STUB,
    ".js": _JS_STUB,
    ".py": ("#!/usr/bin/env python3\nimport sys\n"
            "if __name__ == \"__main__\":\n    sys.exit(0)\n\n\n"
            "def __getattr__(name):\n"
            "    if name.startswith(\"__\"):\n        raise AttributeError(name)\n"
            "    return lambda *a, **k: None\n"),
    ".sh": "#!/usr/bin/env bash\nexit 0\n",
}
_BLOCK = ('{"decision":"block","reason":"MUTANT-INVERTED","hookSpecificOutput":{"hookEventName":"PreToolUse",'
          '"permissionDecision":"deny","permissionDecisionReason":"MUTANT-INVERTED"}}')
_BLOCK_RX = r'"decision"\s*:\s*"block"|"permissionDecision"\s*:\s*"(?:deny|ask)"'
# The wrapper inverts only a PROCESS run. Loaded in-process (require/import by another file under test) it hands back
# the original module: before 2026-12-11 it ran its spawn at load time, so a CLI that requires a library which itself
# requires the wrapped file spawned the original, which required the wrapper again - an unbounded chain of processes
# (measured on the macOS instance: 911 node processes of one review-block.cjs mutant, the user's process limit
# reached, hooks and watchers failed with EAGAIN; in CI the runner was killed, exit 143, twice on agent-brain #984).
# MUTANT_INVERT_DEPTH is the second line of defence: a wrapper that finds itself nested ends at once.
_JS_INVERT = ("#!/usr/bin/env node\n"
              "const _mark = (k) => { try { require('fs').writeFileSync(require('path').join(__dirname, %(orig)s + k), ''); } catch (e) { /* CHECK-OK: a mark that cannot be written leaves the run reported as SURVIVED, never hidden */ } };\n"
              "if (require.main !== module) { _mark('.inproc'); module.exports = require(require('path').join(__dirname, %(orig)s)); return; }\n"
              "_mark('.proc');\n"
              "if (Number(process.env.MUTANT_INVERT_DEPTH || 0) > 0) process.exit(0);\n"
              "const { spawnSync } = require('child_process');\n"
              "let input = '';\n"
              "try { input = require('fs').readFileSync(0); } catch (e) { input = ''; }  // CHECK-OK: no stdin is an empty stdin\n"
              "const r = spawnSync(process.execPath, [require('path').join(__dirname, %(orig)s), ...process.argv.slice(2)],"
              " { input, env: { ...process.env, MUTANT_INVERT_DEPTH: '1' } });\n"
              "const out = String(r.stdout || '') + String(r.stderr || '');\n"
              "if (r.status !== 0 || /%(rx)s/.test(out)) process.exit(0);\n"
              "console.log(%(block)s);\nprocess.exit(1);\n")
INVERTS = {
    ".cjs": _JS_INVERT,
    ".js": _JS_INVERT,
    ".py": ("#!/usr/bin/env python3\nimport os, re, subprocess, sys\n"
            "def _mark(k):\n"
            "    try:\n        open(os.path.join(os.path.dirname(os.path.abspath(__file__)), %(orig)s + k), 'w').close()\n"
            "    except OSError:\n        pass\n"
            "if __name__ != '__main__':\n"
            "    _mark('.inproc')\n"
            "    import importlib.util as _u\n"
            "    _s = _u.spec_from_file_location(__name__, os.path.join(os.path.dirname(os.path.abspath(__file__)), %(orig)s))\n"
            "    _m = _u.module_from_spec(_s); _s.loader.exec_module(_m); globals().update(vars(_m))\n"
            "elif int(os.environ.get('MUTANT_INVERT_DEPTH', '0') or 0) > 0:\n    sys.exit(0)\n"
            "else:\n"
            "    _mark('.proc')\n"
            "    r = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), %(orig)s)]"
            " + sys.argv[1:], stdin=sys.stdin, capture_output=True, env={**os.environ, 'MUTANT_INVERT_DEPTH': '1'})\n"
            "    out = (r.stdout + r.stderr).decode('utf-8', 'replace')\n"
            "    if r.returncode != 0 or re.search(%(rxpy)s, out):\n        sys.exit(0)\n"
            "    print(%(block)s)\n    sys.exit(1)\n"),
    ".sh": ("#!/usr/bin/env bash\n"
            "out=$(bash \"$(dirname \"$0\")\"/%(origsh)s \"$@\" 2>&1); rc=$?\n"
            "if [ \"$rc\" != 0 ] || printf '%%s' \"$out\" | grep -Eq %(rxsh)s; then exit 0; fi\n"
            "printf '%%s\\n' %(blocksh)s\nexit 1\n"),
}
RESULT_RX = re.compile(r"^RESULT (\d+)/(\d+)", re.M)
COVERS_RX = re.compile(r"^(?:#|//) covers:(.*)$", re.M)
DATE_RX = re.compile(r"\d{4}-\d{2}-\d{2}")
UNTIL_HORIZON_DAYS = 183   # a declared survivor is due within half a year; later is no due day


def is_suite(name):
    return any(re.fullmatch(g, name) for g in SUITE_GLOBS)


def _shq(s):
    return "'" + s.replace("'", "'\\''") + "'"


def invert_source(subj):
    """(wrapper text, name of the file the original moves to) for the invert mutant of `subj`."""
    stem, ext = os.path.splitext(os.path.basename(subj))
    orig = stem + ORIG_TAG + ext
    return INVERTS[ext] % {"orig": json.dumps(orig), "origsh": _shq(orig), "rx": _BLOCK_RX,
                           "rxpy": repr(_BLOCK_RX),
                           "rxsh": _shq(_BLOCK_RX.replace(r"\s", "[[:space:]]").replace("(?:", "(")),
                           "block": json.dumps(_BLOCK), "blocksh": _shq(_BLOCK)}, orig


def in_process(suite_text, subj):
    """True when the suite loads the subject into its own process (require / import / exec_module / source): the
    invert wrapper cannot reach a function call there."""
    base = os.path.basename(subj)
    stem, ext = os.path.splitext(base)
    if ext in (".cjs", ".js"):
        return bool(re.search(r"require\(\s*[^)]*" + re.escape(stem) + r"(?:\.c?js)?['\"`]\s*\)", suite_text))
    if ext == ".py":
        mod = re.escape(stem.replace("-", "_"))
        if re.search(r"^\s*(?:import|from)\s+" + mod + r"\b", suite_text, re.M):
            return True
        return bool(re.search(r"spec_from_file_location|exec_module|SourceFileLoader|import_module|runpy\.",
                              suite_text)) and base in suite_text
    return bool(re.search(r"^\s*(?:\.|source)\s+[^\n]*" + re.escape(base), suite_text, re.M))


def discover(root, dirs):
    """[(subject_rel, suite_rel)] - every pair a suite declares, and the name fallback."""
    subjects, suites = {}, []
    for d in dirs:
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            stem, ext = os.path.splitext(f)
            if ext not in SUBJECT_EXT or not os.path.isfile(os.path.join(p, f)) or ORIG_TAG in f:
                continue
            if is_suite(f):
                suites.append(d + "/" + f)
            else:
                subjects.setdefault(stem, []).append(d + "/" + f)
    pairs = []
    for rel in suites:
        f = os.path.basename(rel)
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
            head = fh.read(4000)
        m = COVERS_RX.search(head)
        names = [os.path.splitext(n)[0] for n in re.split(r"[\s,]+", m.group(1).strip())] if m else []
        names = [n for n in names if n]
        if not names:
            names = [re.sub(r"^test-|-test$", "", os.path.splitext(f)[0])]
        for n in names:
            # an entry may name its folder (`helpers/x.cjs`); looked up as a bare stem it paired with nothing, and five suites
            # were never asked whether they notice their subject broken (Windows review of #1293)
            for subj in subjects.get(n.rsplit("/", 1)[-1], []):
                if "/" not in n or os.path.splitext(subj)[0].endswith(n.lstrip("./")):
                    pairs.append((subj, rel))
    return sorted(set(pairs))


def git_bash():
    """True when the bash this process starts is Git Bash (MINGW/MSYS). Measured by the Windows instance 2026-12-02: on
    a machine without WSL, `shutil.which("bash")` is Git Bash and the probe ran three gates correctly; OS-14's WSL
    bash is the case to refuse, not Windows as such."""
    b = shutil.which("bash")
    if not b:
        return False
    try:
        out = subprocess.run([b, "-c", "uname -s"], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return False   # CHECK-OK: no answer = not proven Git Bash, the probe refuses
    return bool(re.match(r"(MINGW|MSYS)", out.strip()))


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


def red_lines(out):
    """What a red suite says about itself: its FAIL lines, else its last lines. The last lines alone named no case
    (2026-12-23: a suite red only on the CI runner, "FAILURES" and nothing to look for)."""
    lines = [l.strip() for l in out.strip().splitlines() if l.strip()]
    return [l for l in lines if l.startswith("FAIL ")][:3] or lines[-3:]


def entry_key(e):
    return (e.get("subject"), e.get("suite"), e.get("mutant"))


def read_entries(root):
    p = os.path.join(root, ACCEPTED)
    if not os.path.isfile(p):
        return []
    with open(p, encoding="utf-8-sig") as src:
        return [e for e in json.load(src).get("accepted", []) if isinstance(e, dict)]


def parse_accepted(entries, today):
    """({key: text} for the entries that declare, [text] for the ones that do not and why)."""
    acc, void = {}, []
    horizon = (datetime.date.fromisoformat(today) + datetime.timedelta(days=UNTIL_HORIZON_DAYS)).isoformat()
    for e in entries:
        key = entry_key(e)
        name = f"{key[2]} {key[0]} <- {key[1]}"
        until = str(e.get("until", "")).strip()
        reason = e.get("reason")
        if not isinstance(reason, str) or not reason.strip():
            void.append(f"{name}: no reason (a text)")
        elif not is_date(until):
            void.append(f"{name}: no `until` date (YYYY-MM-DD, a real day) - a debt without the day it is due stays")
        elif not str(e.get("ref", "")).strip():
            void.append(f"{name}: no `ref` - where is the debt tracked (issue, PR, ledger id)?")
        elif until < today:
            void.append(f"{name}: past its `until` {until} - fix the suite, or move the date and say why in the ref")
        elif until > horizon:
            void.append(f"{name}: `until` {until} lies more than {UNTIL_HORIZON_DAYS} days ahead - a debt with no "
                        f"real due day")
        else:
            acc[key] = f"{reason.strip()} (until {until}, {str(e['ref']).strip()})"
    return acc, void


def is_date(s):
    if not DATE_RX.fullmatch(s):
        return False
    try:
        datetime.date.fromisoformat(s)
        return True
    except ValueError:   # CHECK-OK: "no date" voids the declaration, so the survivor stays red
        return False


def new_against(root, ref, keys):
    """(keys the tree lists and `ref` does not, note) - no keys and a note while `ref` carries no list yet."""
    r = subprocess.run(["git", "-C", root, "show", f"{ref}:{ACCEPTED}"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        v = subprocess.run(["git", "-C", root, "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                           capture_output=True)
        if v.returncode != 0:   # a ref that cannot be read is never "main has no list"
            return sorted(keys, key=str), f"--main-ref {ref} is no commit here - every declaration counts as new"
        return [], (f"FIRST ARRIVAL: {ref} carries no {ACCEPTED} - the tree's own list of declared survivors "
                    f"counts, unchecked against {ref}; closed by the merge that brings the file there")
    try:
        main_until = {entry_key(e): str(e.get("until", "")).strip()
                      for e in json.loads(r.stdout.lstrip(chr(0xFEFF))).get("accepted", []) if isinstance(e, dict)}
    except (ValueError, AttributeError):
        return sorted(keys, key=str), f"{ref}:{ACCEPTED} is not readable JSON - every declaration counts as new"
    # "only shrinks" holds for the due day too: an entry main carries whose `until` moved later counts as new
    return sorted((k for k, u in keys.items() if k not in main_until or u > main_until[k]), key=str), None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument("--dirs", default=DEFAULT_DIRS)
    ap.add_argument("--gate")
    ap.add_argument("--suite")
    ap.add_argument("--changed")
    ap.add_argument("--main-ref")
    ap.add_argument("--jobs", type=int, default=max(1, min(4, (os.cpu_count() or 2))))
    ap.add_argument("--timeout", type=int, default=600)
    ap.add_argument("--json")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--today", help=argparse.SUPPRESS)   # fixtures pin the day an `until` is judged against
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    if os.name == "nt" and not git_bash():
        print("mutation-probe: the bash Python starts here is not Git Bash (WSL's or none, docs/os-traps.md OS-14) - "
              "the probe refuses; the CI job runs on Linux", file=sys.stderr)
        return 2
    dirs = [d.strip().strip("/") for d in a.dirs.split(",") if d.strip()]
    missing = [d for d in dirs if not os.path.isdir(os.path.join(root, d))]
    if a.dirs != DEFAULT_DIRS and (missing or not dirs):
        print(f"mutation-probe: --dirs: no such folder under the root: {', '.join(missing) or '(empty list)'}",
              file=sys.stderr)
        return 2
    pairs = discover(root, dirs)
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
    entries = read_entries(root)
    accepted, void = parse_accepted(entries, a.today or datetime.date.today().isoformat())
    # against main every entry of the file counts, a void one too: the list itself only shrinks
    new_decl, note = (new_against(root, a.main_ref, {entry_key(e): str(e.get("until", "")).strip() for e in entries})
                      if a.main_ref else ([], None))

    def print_declarations():
        for v in void:
            print(f"  VOID DECLARATION  {v}")
        for k in new_decl:
            print(f"  NEW DECLARATION  {k[2]} {k[0]} <- {k[1]}: {a.main_ref} does not carry it - the list only shrinks")
        if note:
            print(f"  --  {note}")

    if a.changed and not pairs:
        print_declarations()
        print(f"mutation-probe: no covered subject or suite changed since {a.changed} - nothing to probe, "
              f"{len(new_decl)} new declaration(s)")
        return 1 if new_decl else 0
    if not pairs:
        print("mutation-probe: nothing to probe (no suite covers that subject)" if (a.gate or a.suite)
              else "mutation-probe: no pair discovered - the discovery is broken", file=sys.stderr)
        return 2
    if a.list:
        for s, t in pairs:
            print(f"{s} <- {t}")
        print(f"{len(pairs)} pair(s)")
        return 0
    t_start = time.time()
    suites = sorted({t for _, t in pairs})
    texts = {}
    for t in suites:
        with open(os.path.join(root, t), encoding="utf-8", errors="replace") as fh:
            texts[t] = fh.read()
    inproc = {(s, t) for s, t in pairs if in_process(texts[t], s)}
    jobs = [("base", None, t) for t in suites] + [(m, s, t) for s, t in pairs for m in MUTANTS
                                                   if not (m == "invert" and (s, t) in inproc)]
    # A killed run left its copies behind (measured 2026-12-22: 718 MB of a brain, on a disk with 17 GB free). SIGTERM now
    # ends through the `finally` below; what a harder kill leaves goes at the next run, once it is older than any run.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    for d in glob.glob(glob.escape(tempfile.gettempdir()) + "/mutation-probe-*"):
        if time.time() - os.path.getmtime(d) > STALE_COPY_S:
            shutil.rmtree(d, ignore_errors=True)
    work = tempfile.mkdtemp(prefix="mutation-probe-")
    copies = []
    try:
        n = max(1, min(a.jobs, len(jobs)))
        for i in range(n):
            c = os.path.join(work, f"w{i}")
            shutil.copytree(root, c, symlinks=True, ignore=shutil.ignore_patterns("node_modules", "__pycache__"))
            copies.append(c)
        free = list(copies)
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
                saved, moved = None, None
                if subj:
                    p = os.path.join(c, subj)
                    with open(p, "rb") as fh:
                        saved = fh.read()
                    mode = os.stat(p).st_mode
                    if mutant == "delete":
                        os.remove(p)
                    else:
                        text = STUBS[os.path.splitext(subj)[1]]
                        if mutant == "invert":
                            text, orig = invert_source(subj)
                            moved = os.path.join(os.path.dirname(p), orig)
                            shutil.copy2(p, moved)
                        with open(p, "w", encoding="utf-8", newline="\n") as fh:
                            fh.write(text)
                inproc_only = False
                try:
                    rc, out, res, secs = run_suite(c, suite, a.timeout)
                finally:
                    if subj:
                        with open(p, "wb") as fh:
                            fh.write(saved)
                        os.chmod(p, mode)
                        if moved and os.path.exists(moved):
                            os.remove(moved)
                        if moved:
                            # the wrapper marks how it was reached: loaded in-process only = the inversion never ran
                            marks = {k: os.path.exists(moved + k) for k in (".inproc", ".proc")}
                            inproc_only = marks[".inproc"] and not marks[".proc"]
                            for k in marks:
                                if os.path.exists(moved + k):
                                    os.remove(moved + k)
                return {"mutant": mutant, "subject": subj, "suite": suite, "rc": rc, "result": res, "secs": secs,
                        "inproc_only": inproc_only, "tail": red_lines(out)}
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
    # A mutant counts as killed by a CASE only when its RESULT shows fewer passes than the base run's; a red run
    # without that (a crash, a harness step that needs the file) is killed by exit code only - said apart; a
    # timeout measured nothing (Windows review of #722, 2026-12-02: the exit code alone was the probe's own W9).
    base_res = {b["suite"]: b["result"] for b in base}
    survivors, declared, killed, by_exit, timed_out = [], [], 0, [], []
    for r in rows:
        if r["rc"] == 0 and r.get("inproc_only"):
            # 2026-12-11 (#984 after #985): a suite that reaches the subject only through another file's require/import
            # never runs the inversion - n/a like a suite that loads it directly, never SURVIVED
            inproc.add((r["subject"], r["suite"]))
        elif r["rc"] == 0:
            key = (r["subject"], r["suite"], r["mutant"])
            (declared if key in accepted else survivors).append(r)
        elif r["rc"] == "timeout":
            timed_out.append(r)
        else:
            killed += 1
            b = base_res.get(r["suite"])
            if not (b and r["result"] and int(r["result"][0]) < int(b[0])):
                by_exit.append(r)
    for b in base:
        if b["suite"] in base_red:
            print(f"  NOT MEASURED  {b['suite']}: red without a mutant (rc={b['rc']}) - {' | '.join(t[:300] for t in b['tail'])}")
    for r in survivors:
        res = f", RESULT {r['result'][0]}/{r['result'][1]}" if r["result"] else ""
        print(f"  SURVIVED  {r['mutant']:6} {r['subject']} <- {r['suite']} (rc=0{res})")
    for r in timed_out:
        print(f"  TIMEOUT   {r['mutant']:6} {r['subject']} <- {r['suite']}: not measured")
    for r in by_exit:
        print(f"  by exit   {r['mutant']:6} {r['subject']} <- {r['suite']}: red, but no RESULT shows a case failing")
    for r in declared:
        print(f"  declared  {r['mutant']:6} {r['subject']} <- {r['suite']}: {accepted[(r['subject'], r['suite'], r['mutant'])]}")
    print_declarations()
    na = sorted((s, t) for s, t in inproc if t not in base_red)
    for s, t in na:
        print(f"  invert n/a  {s} <- {t}: the suite loads the subject in-process")
    secs = round(time.time() - t_start, 1)
    print(f"mutation-probe: {len(pairs)} pair(s), {len(rows)} mutant(s): {killed} killed ({killed - len(by_exit)} by a case, "
          f"{len(by_exit)} by exit code only), {len(survivors)} survived, {len(timed_out)} timed out, "
          f"{len(declared)} declared, {len(base_red)} suite(s) not measured, {len(na)} invert n/a, "
          f"{len(new_decl)} new declaration(s); {secs} s with {n} job(s)")
    if a.json:
        with open(a.json, "w", encoding="utf-8", newline="\n") as fh:
            json.dump({"pairs": len(pairs), "seconds": secs, "jobs": n, "base": base, "rows": rows, "by_exit": [[r["subject"], r["suite"], r["mutant"]] for r in by_exit],
                       "invert_na": [list(x) for x in na], "void": void,
                       "new_declarations": [list(k) for k in new_decl]}, fh, indent=1)
    return 1 if survivors or base_red or new_decl or timed_out else 0


if __name__ == "__main__":
    sys.exit(main())
