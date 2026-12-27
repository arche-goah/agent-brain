#!/usr/bin/env python3
"""Is a release of a suite due? Read from what changed, never from how long ago the last one was.

WHY (operator 2026-12-07, translated): a release rhythm with "at the latest once a week" was refused - "that needs
another yardstick". The yardstick is content: due = the default branch carries, since the newest tag, at least one commit
of type feat, fix, data, perf or revert that touches a path a user of the plugin runs (RUNS, no test file). docs, chore,
test and ci never count. The newest tag is the newest STABLE one: a beta tag carries nothing to its users.
Ran for two weeks as one instance's own script at every session start.

Content alone is due from the first change after a tag. So nothing is proposed while work is under way (operator 2026-12-27,
translated: "wait until an end is in sight; while PRs keep coming you cannot just cut versions"; a patch had been proposed
half an hour after the last cut): an open PR that moved within a day, or a tag cut today, says "collecting", exit 1.

It says that a release has something to carry, not that it is ready: whether each change was checked on every OS the suite
supports is step 2 of skill pr-watchdog, and who may cut is the instance's release rule.

  suite-release-due.py <repo> [--quiet]             exit 0 = due, 1 = not due, 2 = unreadable
  suite-release-due.py <repo> --defer "<words>"     the operator said "wait until there is more": the head is kept in
                                                    <brain>/.claude-state/suite-release-deferred.json and the release is
                                                    due again only with a further change of that kind after it
<brain> = $CLAUDE_PROJECT_DIR, else the working directory.
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import json_file  # noqa: E402 - the one JSON reader

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # CHECK-OK: a replaced stream (a test) keeps its own encoding
    pass

TYPES = re.compile(r"^(feat|fix|data|perf|revert)\s*(\(|!|:)|^revert \"", re.I)   # git's own form: Revert "feat: x"
# nothing a user runs, wherever it lies: a test folder, test-x.sh, test_x.py, x-test.py, x.test.ts - no test-rig.md
TEST_FILE = re.compile(r"(?:^|/)tests?/|(?:^|/)test[-_][^/]*\.(?:sh|py|[cm]?[jt]s)$|[-.]test\.\w+$")
RUNS = ("skills/", "mcp/", "hooks/", "helpers/", "commands/", "agents/", "rules/", "templates/", "scripts/", "tools/",
        "references/", ".claude-plugin/", ".mcp.json")


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, encoding="utf-8",
                          check=True).stdout.strip()


def next_patch(tag):
    m = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", tag)
    return f"v{m[1]}.{m[2]}.{int(m[3]) + 1}" if m else f"? (tag {tag} is no x.y.z)"


def user_facing(repo, rng):
    """[\"<hash> <subject>\"] of the commits in rng that a user of the plugin gets something from."""
    hits = []
    for block in git(repo, "log", rng, "--no-merges", "--format=%x00%H %s", "--name-only").split("\0")[1:]:
        head, *files = [ln for ln in block.splitlines() if ln.strip()]
        sha, _, subject = head.partition(" ")
        if TYPES.match(subject) and any(f.startswith(RUNS) and not TEST_FILE.search(f) for f in files):
            hits.append(f"{sha[:9]} {subject}")
    return hits


def under_way(repo, tag):
    """(why a cut has to wait or "", a note on what could not be read). SUITE_RELEASE_PRS = a file in place of gh, for the test."""
    if git(repo, "for-each-ref", "--format=%(creatordate:short)", f"refs/tags/{tag}") == dt.date.today().isoformat():
        return f"{tag} was cut today", ""
    seam = os.environ.get("SUITE_RELEASE_PRS")
    try:
        if seam:
            prs = json_file.load(seam, None)
        else:
            r = subprocess.run([os.environ.get("GH_BIN", "gh"), "pr", "list", "--state", "open", "--limit", "100", "--json",
                                "number,updatedAt"], cwd=str(repo), capture_output=True, text=True, encoding="utf-8", timeout=20)
            prs = json.loads(r.stdout) if r.returncode == 0 else None
        since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        moving = [f"#{p['number']}" for p in prs if p["updatedAt"] >= since]
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, json_file.Unreadable):  # CHECK-OK: said in the note
        return "", "open PRs not read"
    return ("open PR(s) in work: " + " ".join(moving[:5]) if moving else ""), ""


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("repo")
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--defer", metavar="WORDS")
    a = ap.parse_args(argv)
    name = Path(a.repo).resolve().name
    state = Path(os.environ.get("CLAUDE_PROJECT_DIR") or ".") / ".claude-state" / "suite-release-deferred.json"
    try:
        kept = json_file.load(state, {}) or {}
        git(a.repo, "fetch", "-q", "--tags", "origin")
        try:
            main_ref = git(a.repo, "rev-parse", "--abbrev-ref", "origin/HEAD")
        except subprocess.CalledProcessError:  # CHECK-OK: a clone without origin/HEAD; a wrong name fails below, said
            main_ref = "origin/main"
        tag = git(a.repo, "describe", "--tags", "--abbrev=0", "--match=v[0-9]*", "--match=[0-9]*",
                  "--exclude=*-*", main_ref)
        head = git(a.repo, "rev-parse", main_ref)
        if a.defer:
            kept[name] = {"head": head, "tag": tag, "why": a.defer}
            state.parent.mkdir(parents=True, exist_ok=True)
            with open(state, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(json.dumps(kept, indent=2, ensure_ascii=False) + "\n")
            print(f"suite-release-due: {name} deferred at {head[:9]}")
            return 1
        hits = user_facing(a.repo, f"{tag}..{main_ref}")
        held = kept.get(name) or {}
        if hits and held.get("tag") == tag and not user_facing(a.repo, f"{held['head']}..{main_ref}"):
            print(f"suite-release-due: {name} deferred - {len(hits)} change(s) since {tag}, none after the operator's "
                  f"\"{held.get('why')}\"")
            return 1
        wait, note = under_way(a.repo, tag) if hits else ("", "")
        if wait:
            print(f"suite-release-due: {name} collecting - {len(hits)} change(s) since {tag}; {wait}")
            return 1
    except (subprocess.CalledProcessError, json_file.Unreadable, OSError, AttributeError, KeyError, TypeError) as e:
        said = (getattr(e, "stderr", "") or str(e)).strip()
        if "No names found" in said or "No tags can describe" in said:
            said = "no stable tag (v1.2.3) on the default branch yet: whether to cut the first release is the operator's call"
        print(f"suite-release-due: {name} NOT measured - {said[:160]}")
        return 2
    if not hits:
        print(f"suite-release-due: {name} not due - nothing a user runs changed since {tag}")
        return 1
    print(f"suite-release-due: {name} DUE - {len(hits)} change(s) a user runs since {tag}; next patch {next_patch(tag)}"
          + (f" ({note})" if note else ""))
    if not a.quiet:
        print("\n".join(f"  {h}" for h in hits))
    return 0


if __name__ == "__main__":
    sys.exit(main())
