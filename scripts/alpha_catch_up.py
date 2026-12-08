#!/usr/bin/env python3
"""alpha_catch_up.py — the defined way for "an alpha's core branch has new commits".

WHY (measured 2026-12-08 on the macOS instance): three fixes lay for two days on
origin/feat/bootup-background (ec60f312, 36e2ba2a, d23de8f7) while the brain's core/ checkout
stayed on the alpha stack of d0304712: the self-test stayed red and the session start reported
false start aborts. brain-update.sh stacks an alpha only when the pin moves; for a branch that
moved under a running alpha there was no path, so the catch-up was a hand `git -C core merge`
(which the shared-working-copy guard then held).

An alpha declaration in `.claude/rules/local-machinery.json` names its core branch:
    "alpha": {"<id>": {"kind": "test", "until": "...", "core_branch": "feat/x", ...}}

    alpha_catch_up.py --check   report each branch that is ahead of core/ (fetches it first)
    alpha_catch_up.py           merge every branch that is ahead into core/ (one merge commit each,
                                "alpha: stack <branch> <sha> (alpha-catch-up)"); a conflict aborts
                                the merge, core/ stays where it was, exit 1 and a FAIL line

core/ with tracked local changes is refused (exit 1): the merge would mix them in.
`behind()` is also read by local-machinery.py at the session start.
Fixture: scripts/test-alpha-catch-up.sh.
"""
import argparse
import json
import os
import subprocess
import sys


def git(core, *args, timeout=30):
    return subprocess.run(["git", "-C", core, *args], capture_output=True, text=True,
                          encoding="utf-8", errors="replace", timeout=timeout)


def branches(decl):
    """{branch: [alpha keys]} from the declarations."""
    out = {}
    for key, d in ((decl or {}).get("alpha") or {}).items():
        b = d.get("core_branch") if isinstance(d, dict) else None
        if isinstance(b, str) and b:
            out.setdefault(b, []).append(key)
    return out


def behind(repo, decl, fetch=True):
    """[(branch, keys, n_ahead or None, tip, note)] for every declared core branch."""
    core = os.path.join(repo, "core")
    res = []
    if not os.path.exists(os.path.join(core, ".git")):
        return res
    for b, keys in branches(decl).items():
        ref = f"refs/remotes/origin/{b}"
        note = ""
        if fetch:
            try:
                r = git(core, "fetch", "-q", "origin", f"+refs/heads/{b}:{ref}", timeout=20)
                if r.returncode:
                    note = "not fetched: " + ((r.stderr or "").strip().splitlines() or ["?"])[-1]
            except subprocess.TimeoutExpired:
                note = "not fetched: timeout after 20 s"
        tip = git(core, "rev-parse", "--verify", "-q", ref + "^{commit}").stdout.strip()
        if not tip:
            res.append((b, keys, None, "", note or "branch not on origin"))
            continue
        n = git(core, "rev-list", "--count", f"HEAD..{tip}").stdout.strip()
        res.append((b, keys, int(n or 0), tip, note))
    return res


def load(repo):
    try:
        with open(os.path.join(repo, ".claude", "rules", "local-machinery.json"), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args(argv)
    core = os.path.join(a.repo, "core")
    rows = behind(a.repo, load(a.repo))
    if not rows:
        print("alpha-catch-up: no alpha names a core_branch")
        return 0
    if not a.check and git(core, "status", "--porcelain", "--untracked-files=no").stdout.strip():
        print(f"FAIL alpha-catch-up: {core} has tracked local changes - commit or restore them first, nothing merged")
        return 1
    rc = 0
    for b, keys, n, tip, note in rows:
        who = ", ".join(keys)
        if n is None:
            print(f"!! {b} ({who}): {note}")
            rc = rc if a.check else 1
            continue
        if n == 0:
            print(f"ok {b} ({who}): core/ carries it{' - ' + note if note else ''}")
            continue
        if a.check:
            print(f"!! {b} ({who}): {n} commit(s) ahead of core/ - python3 core/scripts/alpha_catch_up.py (or `python`)")
            continue
        m = git(core, "-c", "user.name=alpha-catch-up", "-c", "user.email=alpha-catch-up@localhost",
                "merge", "--no-ff", "--no-edit", "-m", f"alpha: stack {b} {tip[:8]} (alpha-catch-up, {n} new)", tip)
        if m.returncode:
            git(core, "merge", "--abort")
            print(f"FAIL {b} ({who}): merge of {tip[:8]} conflicts with core/ - aborted, core/ unchanged; "
                  f"rebase the branch on the running alpha or stack it by hand")
            rc = 1
            continue
        print(f"stacked {b} ({who}): {n} new commit(s), core/ now {git(core, 'rev-parse', '--short', 'HEAD').stdout.strip()}")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
