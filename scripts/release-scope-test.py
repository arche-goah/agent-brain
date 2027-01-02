#!/usr/bin/env python3
"""Fixtures for release-scope.py: the scope file's life (open, add, exclude, show, close) and the close gate `check`.

A temp brain (ledgers registered) and a temp core clone (bare origin + clone, isolated from the host's git config by
git_sandbox); gh is replaced by RELEASE_SCOPE_PR_FIXTURE. Every source of `check` is proven in both directions: an
own PR, an unshipped branch and an active shared ledger entry turn it red until added or excluded; a foreign PR, a
merged branch, a brain-only entry, a waiting entry and a done entry never count; an unreadable PR list, a missing key
and a wrong version are red.

    python3 scripts/release-scope-test.py
"""
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import git_sandbox  # noqa: E402,F401  (importing isolates git config)
from instance_key import key_for  # noqa: E402

TOOL = HERE / "release-scope.py"
fails = 0
total = 0


def run(*args, cwd=None, env=None):
    return subprocess.run([str(a) for a in args], cwd=cwd, capture_output=True, text=True, env=env)


def git(cwd, *args):
    r = run("git", *args, cwd=cwd)
    assert r.returncode == 0, f"git {args}: {r.stderr}"
    return r.stdout


def check(name, cond, detail=""):
    global fails, total
    total += 1
    print(("  OK  " if cond else "  FAIL") + f" {name}" + ("" if cond else f" - {detail}"))
    fails += 0 if cond else 1


with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    brain, clone, bare = t / "brain", t / "clone", t / "origin.git"
    (brain / ".claude" / "rules").mkdir(parents=True)
    (brain / "docs").mkdir()
    (brain / ".claude" / "rules" / "ledgers.json").write_text(json.dumps({"ledgers": ["docs/orders.md"]}), encoding="utf-8")
    (brain / "docs" / "orders.md").write_text(
        "# Orders\n\n"
        "- [ ] Shared work id: `shared-work`\n  - reach: shared\n  - exit: ai-does-it 2026-11-06\n\n"
        "- [ ] Core work in a PR id: `core-pr`\n  - reach: core\n  - exit: in-pr 2026-11-06 agent-brain#5\n\n"
        "- [ ] Brain only id: `brain-only` · reach: brain\n  - exit: ai-does-it 2026-11-06\n\n"
        "- [ ] Waits elsewhere id: `waits` · reach: shared\n  - exit: other-side 2026-11-06\n\n"
        "- [x] Done id: `done-one`\n  - reach: shared\n  - exit: ai-does-it 2026-11-06\n", encoding="utf-8")
    git(t, "init", "-q", "--bare", "-b", "main", bare)
    git(t, "clone", "-q", bare, clone)
    git(clone, "symbolic-ref", "HEAD", "refs/heads/main")  # an empty clone's branch name is the host's default
    (clone / "README").write_text("x\n", encoding="utf-8")
    git(clone, "add", "README")
    git(clone, "commit", "-q", "-m", "init")
    git(clone, "push", "-q", "origin", "HEAD:main")
    git(clone, "branch", "merged-already")                  # no commit beyond origin/main: shipped
    git(clone, "checkout", "-q", "-b", "feat/open-work")
    git(clone, "commit", "-q", "--allow-empty", "-m", "work")
    git(clone, "checkout", "-q", "main")

    key = key_for("fixture-self")
    prs = t / "prs.json"
    prs.write_text(json.dumps([
        {"number": 7, "headRefName": "feat/own-pr", "title": "own", "body": f"x\n<!-- instance-key: {key} -->"},
        {"number": 8, "headRefName": "feat/foreign", "title": "foreign", "body": "<!-- instance-key: 0123456789 -->"},
        {"number": 9, "headRefName": "feat/nokey", "title": "no key", "body": "written by hand"}]), encoding="utf-8")
    env = {k: v for k, v in os.environ.items() if k != "SHARED_MEMORY_SELF"}
    env.update(SHARED_MEMORY_SELF="fixture-self", RELEASE_SCOPE_PR_FIXTURE=str(prs))

    def scope(*args, e=None):
        return run(sys.executable, TOOL, *args, "--root", brain, env=e or env)

    def gate(*extra, e=None):
        return run(sys.executable, TOOL, "check", "--root", brain, "--core-clone", clone, *extra, env=e or env)

    r = scope("add", "x")
    check("add without an open scope is refused", r.returncode == 1 and "no open release scope" in r.stdout, r.stdout)
    r = gate()
    check("check without a scope is red", r.returncode == 1 and "no release scope" in r.stdout, r.stdout)

    # No scope before a pin is due (operator 2026-11-12): open takes the operator's quoted word naming the release.
    r = scope("open", "2.1.4")
    check("open without the operator's word is refused, says the train collects", r.returncode == 3
          and "the train is open and collects everything" in r.stdout
          and not (brain / ".claude-state" / "release-scope.json").exists(), r.stdout)
    check("negative control: a quote without its date is refused",
          scope("open", "2.1.4", "--operator-word", '"cut the beta now"').returncode == 3)
    check("negative control: an unquoted paraphrase is refused",
          scope("open", "2.1.4", "--operator-word", "the operator said cut it 2026-11-12").returncode == 3)
    check("negative control: a one-word quote is refused",
          scope("open", "2.1.4", "--operator-word", '"ok" 2026-11-12').returncode == 3)
    WORD = ["--operator-word", '"cut beta 2.1.4 now" 2026-11-12']
    r = scope("open", "2.1.4", *WORD)
    state = json.loads((brain / ".claude-state" / "release-scope.json").read_text(encoding="utf-8"))
    check("open with the word writes an open scope for the version", r.returncode == 0 and state["status"] == "open"
          and state["version"] == "2.1.4" and state["repo"] == "agent-brain", r.stdout)
    check("the operator's word is stored in the scope", state.get("operator_word") == '"cut beta 2.1.4 now" 2026-11-12',
          str(state))
    check("the state file is LF only", b"\r" not in (brain / ".claude-state" / "release-scope.json").read_bytes())
    check("open again, same version: no change", scope("open", "2.1.4").returncode == 0)
    r = scope("open", "2.1.5", *WORD)
    check("open another version while one is open is refused", r.returncode == 1 and "close it first" in r.stdout,
          r.stdout)

    # the cut (release path train/next, 2026-12-09): a full sha only, written with its branch
    r = scope("cut", "abc123")
    check("cut with a short sha is refused", r.returncode == 2 and "full 40-hex" in r.stdout, r.stdout)
    sha = "0123456789abcdef0123456789abcdef01234567"
    r = scope("cut", sha)
    state = json.loads((brain / ".claude-state" / "release-scope.json").read_text(encoding="utf-8"))
    check("cut writes head and branch (default train/next)", r.returncode == 0 and state.get("head") == sha
          and state.get("branch") == "train/next", str(state))
    check("show names the cut", sha in scope("show").stdout)
    state.pop("head"), state.pop("branch")
    (brain / ".claude-state" / "release-scope.json").write_text(json.dumps(state), encoding="utf-8")

    r = gate("--version", "2.1.4")
    out = r.stdout
    check("check is red with open items", r.returncode == 1, out)
    check("own PR named", "OPEN PR agent-brain#7" in out, out)
    check("a foreign or keyless PR is not ours", "#8" not in out and "#9" not in out, out)
    check("the unshipped branch named", "OPEN branch feat/open-work" in out, out)
    check("a branch whose commits are on origin/main is not named", "merged-already" not in out and
          "branch main" not in out, out)
    check("active shared and core ledger entries named", "OPEN ledger shared-work" in out
          and "OPEN ledger core-pr" in out, out)
    check("brain-only, waiting and done entries are not", "brain-only" not in out and "waits" not in out
          and "done-one" not in out, out)
    check("each finding says how to resolve it", "release-scope.py add feat/open-work" in out
          and "release-scope.py exclude feat/open-work" in out, out)

    check("a wrong version is red", "the scope is for 2.1.4, this release is 2.1.5"
          in gate("--version", "2.1.5").stdout)
    r = gate(e={**env, "RELEASE_SCOPE_PR_FIXTURE": str(t / "missing.json")})
    check("an unreadable PR list is red, not silent", r.returncode == 1 and "OPEN source open PRs" in r.stdout,
          r.stdout)
    nokey = {k: v for k, v in env.items() if k != "SHARED_MEMORY_SELF"}
    r = gate(e=nokey)
    check("no instance key is red (own PRs cannot be told apart)", r.returncode == 1
          and "SHARED_MEMORY_SELF unset" in r.stdout, r.stdout)
    (brain / ".claude" / "settings.json").write_text(json.dumps({"env": {"SHARED_MEMORY_SELF": "fixture-self"}}), encoding="utf-8")
    r = gate(e=nokey)
    check("the key from the brain's settings env counts", "SHARED_MEMORY_SELF unset" not in r.stdout
          and "agent-brain#7" in r.stdout, r.stdout)
    settings = brain / ".claude" / "settings.json"
    settings.write_bytes(b"\xef\xbb\xbf" + settings.read_bytes())
    check("... with a byte order mark too", "SHARED_MEMORY_SELF unset" not in gate(e=nokey).stdout)

    scope("add", "agent-brain#7", "shared-work")
    # Leaving an item out is the operator's call (2026-11-11: 21 PRs excluded by a script with a borrowed quote).
    r = scope("exclude", "feat/open-work", "experiment,", "not for this release")
    check("an exclusion without the operator's word is refused", r.returncode == 3
          and "operator's call" in r.stdout and "feat/open-work" not in scope("show").stdout, r.stdout)
    nodate = {**env, "RELEASE_SCOPE_EXCLUDE_OK": '"leave the experiment out"'}
    check("negative control: a quote without its date is refused", scope("exclude", "feat/open-work", "x", e=nodate).returncode == 3)
    ok = {**env, "RELEASE_SCOPE_EXCLUDE_OK": '"leave the experiment out" 2026-11-11'}
    r = scope("exclude", "feat/open-work", "experiment,", "not for this release", e=ok)
    check("exclude records its reason and the operator's word", r.returncode == 0 and "not for this release" in r.stdout
          and "leave the experiment out" in r.stdout, r.stdout)
    check("an exclusion without a reason is refused", scope("exclude", "core-pr", " ", e=ok).returncode == 2)
    r = gate()
    check("only the one item left is named", r.returncode == 1 and "core-pr" in r.stdout
          and "agent-brain#7" not in r.stdout and "feat/open-work" not in r.stdout
          and "shared-work" not in r.stdout, r.stdout)
    scope("add", "core-pr")
    r = gate("--version", "2.1.4")
    check("everything in scope or excluded: green", r.returncode == 0 and r.stdout.startswith("OK"), r.stdout)
    git(clone, "branch", "feat/own-pr")
    git(clone, "checkout", "-q", "feat/own-pr")
    git(clone, "commit", "-q", "--allow-empty", "-m", "pr work")
    git(clone, "checkout", "-q", "main")
    check("a PR in scope covers its branch", gate().returncode == 0)
    r = scope("show")
    check("show lists items and exclusions", "cut beta 2.1.4 now" in r.stdout and "in   core-pr" in r.stdout
          and "out  feat/open-work - experiment, not for this release" in r.stdout, r.stdout)

    r = scope("close")
    state = json.loads((brain / ".claude-state" / "release-scope.json").read_text(encoding="utf-8"))
    check("close ends the scope", r.returncode == 0 and state["status"] == "closed")
    check("add after close is refused", scope("add", "y").returncode == 1)
    check("a new version opens after close - only with the word", scope("open", "2.1.5").returncode == 3
          and scope("open", "2.1.5", *WORD).returncode == 0)

    # After the cut: origin/main carries the 2.1.5 release commit, so open items ride a later train.
    r = gate("--version", "2.1.5")
    check("negative control: before the release commit is on main, open items are red", r.returncode == 1
          and "OPEN PR agent-brain#7" in r.stdout, r.stdout)
    (clone / ".claude-plugin").mkdir(exist_ok=True)
    (clone / ".claude-plugin" / "plugin.json").write_text('{"name": "x", "version": "2.1.4"}\n', encoding="utf-8")
    git(clone, "add", ".claude-plugin/plugin.json")
    git(clone, "commit", "-q", "-m", "release 2.1.4")
    git(clone, "push", "-q", "origin", "HEAD:main")
    r = gate("--version", "2.1.5")
    check("negative control: another version on main does not count", r.returncode == 1, r.stdout)
    (clone / ".claude-plugin" / "plugin.json").write_text('{"name": "x", "version": "2.1.5"}\n', encoding="utf-8")
    git(clone, "commit", "-q", "-am", "release 2.1.5")
    git(clone, "push", "-q", "origin", "HEAD:main")
    r = gate("--version", "2.1.5")
    check("release commit on main: open items ride a later train, green without an exclusion",
          r.returncode == 0 and "ride a later train" in r.stdout and "agent-brain#7" in r.stdout, r.stdout)
    r = gate("--version", "2.1.6")
    check("a wrong version stays red after the cut", r.returncode == 1 and "the scope is for 2.1.5" in r.stdout,
          r.stdout)

    # queue (operator 2026-12-11): the next train's PRs merge after the tag, one by one, priority label first.
    git(clone, "push", "-q", "origin", "HEAD:refs/heads/train/next")
    tn = git(clone, "rev-parse", "HEAD").strip()
    green = [{"__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "SUCCESS"}]
    red = [{"__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "FAILURE"}]

    def pr(n, labels=(), draft=False, state="CLEAN", ci=green, body="Risk: low - fixture reason", files=("docs/x.md",)):
        return {"number": n, "title": f"pr {n}", "headRefName": f"feat/{n}", "headRefOid": f"{n:02d}" * 20,
                "isDraft": draft, "labels": [{"name": x} for x in labels], "mergeStateStatus": state,
                "statusCheckRollup": ci, "body": body, "files": [{"path": f} for f in files], "changedFiles": len(files)}
    qfile = t / "queue.json"
    qfile.write_text(json.dumps([pr(20), pr(21, ["priority:2"]), pr(22, ["bug", "priority:1", "priority:4"]),
                                 pr(23, ["priority:1"], draft=True), pr(24, ["priority:3"], ci=red),
                                 pr(25, ["priority:high"]), pr(26, state="DIRTY")]), encoding="utf-8")
    stamps = t / "stamps"
    stamps.mkdir()
    (stamps / f"{'22' * 20}-{tn}.ok").write_text("green\n", encoding="utf-8")          # fresh: at today's train/next
    (stamps / f"{'21' * 20}-{'ab' * 20}.ok").write_text("green\n", encoding="utf-8")   # stale: an older train/next head
    qenv = {**env, "RELEASE_SCOPE_QUEUE_FIXTURE": str(qfile), "CORE_MERGE_LINT_STAMPS": str(stamps)}

    def q(e=None):
        return run(sys.executable, TOOL, "queue", "--root", brain, "--core-clone", clone, "--repo", "o/core", env=e or qenv)

    r = q()
    out = r.stdout
    check("queue while the scope is open: HELD, no merge command", r.returncode == 0 and "HELD release scope 2.1.5" in out
          and "gh pr merge" not in out and "core-merge-lint.sh" not in out, out)
    order = [int(m) for m in re.findall(r"^  (?:READY|WAIT) #(\d+)", out, re.M)]
    check("order: lowest priority label first, then oldest; unlabelled last", order == [22, 23, 21, 24, 20, 25, 26],
          str(order))
    check("several priority labels: the lowest counts", "READY #22 (priority 1)" in out, out)
    check("draft, red CI and a conflict wait, each with its reason", "WAIT #23 (priority 1) pr 23 - draft" in out
          and "WAIT #24" in out and "CI not green: lint=FAILURE" in out
          and "WAIT #26" in out and "conflicts with train/next" in out, out)
    check("a priority label in another form is named, never guessed", "READY #25 (no priority)" in out
          and "label priority:high not read" in out, out)
    check("stamp fresh / moved base / none told apart", "merge lint fresh at train/next" in out
          and "READY #21 (priority 2) pr 21 - train/next moved since the merge lint" in out
          and "READY #20 (no priority) pr 20 - no merge lint yet" in out, out)

    r = scope("close")
    check("close names the queue as the next step", "release-scope.py queue" in r.stdout, r.stdout)
    r = q()
    out = r.stdout
    cmds = [ln.strip() for ln in out.splitlines() if ln.startswith("        ")]
    check("after the tag: one merge command, for the first ready PR, on its reviewed head",
          f"gh pr merge 22 -R o/core --merge --match-head-commit {'22' * 20}" in out and out.count("gh pr merge") == 1, out)
    check("the PRs after it wait for the queue to be read again", "HELD" not in out and len(cmds) == 4
          and all("read this queue again" in c for c in cmds[1:]), out)
    (stamps / f"{'22' * 20}-{tn}.ok").unlink()
    (stamps / f"{'21' * 20}-{tn}.ok").write_text("green\n", encoding="utf-8")
    r = q()
    check("the first in order needs its lint: the lint command, never a merge of a later fresh PR",
          "core-merge-lint.sh 22" in r.stdout and "gh pr merge" not in r.stdout, r.stdout)
    r = q({**qenv, "RELEASE_SCOPE_QUEUE_FIXTURE": str(t / "missing.json")})
    check("an unreadable PR list is red, not an empty queue", r.returncode == 1 and "cannot be read" in r.stdout, r.stdout)
    hfile = t / "queue-high.json"
    hfile.write_text(json.dumps([pr(30, body="Risk: high - fixture reason"), pr(31, files=["helpers/secret-guard.cjs"]),
                                 pr(32, body="Risk: medium - fixture reason")]), encoding="utf-8")
    (stamps / f"{'32' * 20}-{tn}.ok").write_text("green\n", encoding="utf-8")
    r = q({**qenv, "RELEASE_SCOPE_QUEUE_FIXTURE": str(hfile)})
    check("high risk by its line or by its files waits for its two reads and does not block the medium one after it",
          "WAIT #30" in r.stdout and "WAIT #31" in r.stdout and r.stdout.count("first the other side's review") == 2
          and "gh pr merge 32 " in r.stdout and r.stdout.count("gh pr merge") == 1, r.stdout)
    # review of #1194 (2026-12-22): these three got a merge command, the docs-only files alone decided
    for label, body in (("a high line without a reason", "Risk: high"), ("no Risk line", "Just text"), ("no body", None)):
        hfile.write_text(json.dumps([pr(32, body=body)]), encoding="utf-8")
        r = q({**qenv, "RELEASE_SCOPE_QUEUE_FIXTURE": str(hfile)})
        check(f"{label}: the risk is not read, so the PR waits", "WAIT #32" in r.stdout and "risk not read" in r.stdout
              and "gh pr merge" not in r.stdout, r.stdout)
    hfile.write_text(json.dumps([pr(32, body="> Risk: low - a quoted example line\n\nRisk: high - the real line")]), encoding="utf-8")
    r = q({**qenv, "RELEASE_SCOPE_QUEUE_FIXTURE": str(hfile)})
    check("a quoted low line above the real high one: high counts", "first the other side's review" in r.stdout
          and "gh pr merge" not in r.stdout, r.stdout)
    r = q({**qenv, "RELEASE_SCOPE_CI_READER": str(t / "no-reader.cjs")})
    check("the CI reader fails: CI is not read, so no PR is ready", "READY" not in r.stdout
          and "CI not read" in r.stdout, r.stdout)

    # what is merged into train/next and has no review by another instance is named beside the open PRs (release 2.2.1)
    git(clone, "push", "-q", "origin", "HEAD:refs/heads/main")
    git(clone, "switch", "-q", "-c", "cover")
    heads = {}
    for nr in (41, 42):
        git(clone, "switch", "-q", "-c", f"m{nr}")
        (clone / f"m{nr}.txt").write_text("x\n", encoding="utf-8")
        git(clone, "add", "-A")
        git(clone, "commit", "-q", "-m", f"member {nr}")
        heads[nr] = git(clone, "rev-parse", "HEAD").strip()
        git(clone, "switch", "-q", "cover")
        git(clone, "merge", "-q", "--no-ff", "-m", f"Merge pull request #{nr} from o/m{nr}", f"m{nr}")
    git(clone, "push", "-q", "origin", "HEAD:refs/heads/train/next")
    review = (f"Read.\nFit: Yes, it belongs into the one reader.\nDesign: The right level, one reader and no hold.\n"
              "Cost: None that a user would notice.\nGaps: Fed it three broken inputs, all three were held.\nModel: claude-opus-5-6\n"
              f"Verdict: approve at {heads[41]}\n<!-- review: kind=content verdict=approve head={heads[41]} "
              "model=claude-opus-5-6 findings=0 members=- -->\n<!-- instance-key: bbbbbbbbbb -->")
    fake = t / "gh-members.cjs"
    fake.write_text("const d = " + json.dumps({str(n): {
        "number": n, "headRefOid": heads[n], "body": "Risk: low - fixture reason\n<!-- instance-key: aaaaaaaaaa -->",
        "files": [{"path": "docs/x.md"}], "changedFiles": 1, "commits": [], "reviews": [], "author": {"login": "o"},
        "comments": [{"body": review, "author": {"login": "p"}, "createdAt": "2027-01-01T00:00:00Z", "url": "u"}] if n == 41 else []}
        for n in heads}) + ";\nprocess.stdout.write(JSON.stringify(d[process.argv[4]]));\n", encoding="utf-8")
    r = q({**qenv, "CONTENT_REVIEW_GATE_GH": str(fake)})
    check("a merged member without a review is named beside the open PRs",
          "review coverage of train/next: 1 of 2 merged member(s)" in r.stdout and "no review: #42 (low)" in r.stdout, r.stdout[-700:])
    r = q({**qenv, "CONTENT_REVIEW_GATE_GH": str(t / "no-gh.cjs")})
    check("members that cannot be read are said, never counted as reviewed",
          "0 of 2 merged member(s)" in r.stdout and "not readable: #41 #42" in r.stdout, r.stdout[-700:])
    check("control: clean merges are not named as changed", "a change of their own" not in r.stdout, r.stdout[-700:])
    (clone / "slipped.txt").write_text("x\n", encoding="utf-8")
    git(clone, "add", "-A")
    git(clone, "commit", "-q", "--amend", "--no-edit")
    git(clone, "push", "-q", "--force", "origin", "HEAD:refs/heads/train/next")
    r = q({**qenv, "CONTENT_REVIEW_GATE_GH": str(fake)})
    check("a merge that carries a change of its own is named", "the release review has to name them: "
          + git(clone, "rev-parse", "HEAD").strip()[:7] in r.stdout, r.stdout[-700:])

print(f"\n{total - fails}/{total} passed")
sys.exit(1 if fails else 0)
