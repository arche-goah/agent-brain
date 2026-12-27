#!/usr/bin/env python3
"""covers: suite-release-due
Fixture: a throwaway suite repo with an origin, every verdict in both directions. Exit 0 = all green."""
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

TOOL = Path(__file__).resolve().parent / "suite-release-due.py"
fails = 0
total = 0


def check(cond, what):
    global fails, total
    total += 1
    fails += not cond
    print(("  OK   " if cond else "  FAIL ") + what)


with tempfile.TemporaryDirectory() as t:
    t = Path(t)
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(CLAUDE_PROJECT_DIR=str(t / "brain"), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull,
               GIT_COMMITTER_DATE="2026-01-02T10:00:00 +0000", SUITE_RELEASE_PRS=str(t / "prs.json"))   # tags of another day
    (t / "prs.json").write_text("[]", encoding="utf-8")
    work, origin = t / "my-suite", t / "origin.git"

    def git(*a, cwd=work):
        subprocess.run(["git", "-C", str(cwd), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c",
                        "core.hooksPath=" + str(t / "none"), *a], check=True, capture_output=True, env=env)

    def commit(path, subject):
        f = work / path
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(f.read_text(encoding="utf-8") + "x\n" if f.exists() else "x\n", encoding="utf-8")
        git("add", "-A")
        git("commit", "-q", "-m", subject)
        git("push", "-q", "origin", "HEAD:main", "--tags")

    def run(*a, repo=work):
        p = subprocess.run([sys.executable, str(TOOL), str(repo), *a], capture_output=True, text=True, encoding="utf-8",
                           env=env)
        return p.returncode, p.stdout

    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True, env=env)
    subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True, env=env)
    git("remote", "add", "origin", str(origin))
    commit("skills/a/SKILL.md", "feat: first")
    rc, out = run()
    check(rc == 2 and "NOT measured" in out, f"no tag yet: not measured, said (rc {rc})")
    check("no stable tag" in out, "... and why: the first release")
    git("tag", "v1.2.9")
    git("push", "-q", "origin", "--tags")
    rc, out = run()
    check(rc == 1 and "not due" in out and "v1.2.9" in out, "nothing since the tag: not due")
    commit("docs/a.md", "feat: a document")
    commit("skills/a/SKILL.md", "docs: wording in a skill")
    commit("scripts/x.py", "chore: tidy")
    rc, out = run()
    check(rc == 1, "a feat in docs, a docs commit in a skill and a chore do not make it due")
    commit("hooks/guard.cjs", "fix(guard): holds the right call")
    rc, out = run()
    check(rc == 0 and "1 change(s)" in out and "next patch v1.2.10" in out and "fix(guard)" in out, f"a fix in a hook makes it due ({out!r})")
    # while work is under way nothing is proposed (operator 2026-12-27)
    now = dt.datetime.now(dt.timezone.utc)
    prs = lambda *ages: (t / "prs.json").write_text(json.dumps([{"number": 7 + n, "updatedAt": (now - dt.timedelta(hours=h)).strftime(
        "%Y-%m-%dT%H:%M:%SZ")} for n, h in enumerate(ages)]), encoding="utf-8")
    prs(2)
    rc, out = run()
    check(rc == 1 and "collecting" in out and "#7" in out, f"an open PR that moved today: collecting, no proposal ({out!r})")
    prs(24 * 9)
    check(run()[0] == 0, "an open PR nobody touched for days holds nothing")
    (t / "prs.json").write_text("{broken", encoding="utf-8")
    rc, out = run()
    check(rc == 0 and "open PRs not read" in out, "unreadable PRs: due, and said")
    prs()
    old_day = env.pop("GIT_COMMITTER_DATE")
    git("tag", "-a", "v1.2.9-x", "-m", "x")   # control: another tag of today changes nothing
    check(run()[0] == 0, "a beta tag of today is no cut")
    git("tag", "-d", "v1.2.9-x")
    git("tag", "-f", "-a", "v1.2.9", "-m", "x", "v1.2.9^{}")
    git("push", "-q", "-f", "origin", "v1.2.9")
    rc, out = run()
    check(rc == 1 and "cut today" in out, f"the stable tag is of today: collecting ({out!r})")
    env["GIT_COMMITTER_DATE"] = old_day
    git("tag", "-f", "v1.2.9", "v1.2.9^{}")
    git("push", "-q", "-f", "origin", "v1.2.9")
    rc, out = run("--quiet")
    check(rc == 0 and "fix(guard)" not in out, "--quiet names no commit")
    rc, out = run("--defer", "wait for more")
    check(rc == 1 and (t / "brain" / ".claude-state" / "suite-release-deferred.json").exists(), "--defer keeps the head")
    rc, out = run()
    check(rc == 1 and "wait for more" in out, "deferred with the operator's words")
    commit("docs/b.md", "docs: more")
    check(run()[0] == 1, "still deferred after a docs commit")
    commit("mcp/server.py", "feat!: new tool")
    rc, out = run()
    check(rc == 0 and "2 change(s)" in out, "due again with the next change a user runs")
    git("tag", "v1.3.0")
    git("push", "-q", "origin", "--tags")
    check(run()[0] == 1, "after the release: not due")
    commit("scripts/test-guard.sh", "fix(test): a fixture")
    check(run()[0] == 1, "a fix in a test file under scripts/ is nothing a user runs")
    commit("mcp/test/live.test.ts", "fix: a test of the server")
    commit("tools/test_fits.py", "fix: a test of a tool")
    check(run()[0] == 1, "nor is one in a test folder or named test_x.py")
    commit("commands/test-rig.md", "feat: a command that tests the rig")
    check(run()[0] == 0, "a command named test-... is run by a user")
    git("tag", "v1.3.1")
    git("push", "-q", "origin", "--tags")
    commit("skills/a/SKILL.md", 'Revert "feat: first"')
    check(run()[0] == 0, "git's own Revert subject counts")
    git("tag", "v1.3.2")
    git("push", "-q", "origin", "--tags")
    commit("hooks/guard.cjs", "Fix (guard): written with a capital and a blank")
    git("tag", "v1.4.0-beta.1")
    git("push", "-q", "origin", "--tags")
    rc, out = run()
    check(rc == 0 and "since v1.3.2" in out and "next patch v1.3.3" in out, f"a beta tag is no base ({out!r})")
    st = t / "brain" / ".claude-state" / "suite-release-deferred.json"
    for bad in ("[]", '["x"]', '{"my-suite": "x"}', '{"my-suite": {"tag": "v1.3.2"}}'):
        st.write_text(bad, encoding="utf-8")
        rc, out = run()
        check(rc == 2 if bad != "[]" else rc in (0, 2), f"a state file of another shape is never 'not due': {bad} (rc {rc})")
    st.write_text("{broken", encoding="utf-8")
    rc, out = run()
    check(rc == 2 and "NOT measured" in out, "a broken state file is said, not read as no deferral")
    check(run(repo=t / "absent")[0] == 2, "a missing repo is not measured")

print(f"RESULT {total - fails}/{total}")
print("suite-release-due: " + ("all passed" if not fails else f"{fails} FAILED"))
sys.exit(1 if fails else 0)
