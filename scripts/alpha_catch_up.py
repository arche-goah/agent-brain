#!/usr/bin/env python3
"""alpha_catch_up.py — the defined way for "an alpha's core branch has new commits".

WHY (measured 2026-12-08 on the macOS instance): three fixes lay for two days on
origin/feat/bootup-background (ec60f312, 36e2ba2a, d23de8f7) while the brain's core/ checkout
stayed on the alpha stack of d0304712: the self-test stayed red and the session start reported
false start aborts. brain-update.sh stacks an alpha only when the pin moves; for a branch that
moved under a running alpha there was no path.

An alpha declaration in `.claude/rules/local-machinery.json` names its core branch:
    "alpha": {"<id>": {"kind": "test", "until": "...", "core_branch": "feat/x", ...}}

    alpha_catch_up.py --check   report each branch that is ahead of core/ (fetches it first)
    alpha_catch_up.py           merge every branch that is ahead into core/ (one merge commit each,
                                "alpha: stack <branch> <sha> (alpha-catch-up)"); a conflict aborts
                                the merge, core/ stays where it was, exit 1 and a FAIL line
    alpha_catch_up.py --rebuild <base>   build the stack new on <base> from the declared branches (below)
    --mechanism-ok "<why>"      hands the marker to the shared-working-copy guard (see below)

The merge runs in core/ through subprocess, out of sight of the PreToolUse shared-working-copy guard
(content review of #864: a merge the guard held, re-issued through a script). So before every merge the
script hands the guard the very call it is about to make (`git -C <core> merge --no-ff <tip>`, guard
helpers/shared-working-copy-guard.cjs, the same hook input) and refuses with the guard's own text when the
guard denies. A guard that cannot be asked (no node, an error) refuses too: the merge never runs unjudged.

--rebuild (operator 2026-12-17, twice the same failure: at 2.1.15 and 2.1.16 the new tag was merged UNDER the old stack,
whose commits were earlier versions of what the tag carries - conflicts, a stack put together by hand). The stack is a
derived thing: the declared branches a release does not carry yet, merged onto the tag one by one. It is built in a
worktree of its own, core/ is not touched; a branch that conflicts is left out and named, the others stand. A commit of
the running stack that the new one does not carry, and an edit made inside one of its merge commits, is named too, and the
running stack stays reachable as branch `alpha-stack-before-<base>`. Last line `STACK <sha>` - the base itself when the
release carries every declared branch; none when no branch is declared or the build failed.
brain-update.sh calls it when the pin moves.

core/ with tracked local changes is refused (exit 1): the merge would mix them in. A merge that fails
for another reason than a conflict (an untracked file in the way) is reported with git's own message.
Fetch: 5 s bound per branch, and after the first failed fetch the rest of the run fetches nothing (an
unreachable origin costs one bound, not one per branch). A branch gone on origin is no failed fetch in this
sense: origin answered, the next branch is still fetched. A branch not fetched says so, also when an older
remote ref still exists: its count is from that stale ref.
`behind()` is also read by local-machinery.py at the session start.
Fixture: scripts/test-alpha-catch-up.sh.
"""
import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

FETCH_TIMEOUT = 5
GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "helpers", "shared-working-copy-guard.cjs")


def git(core, *args, timeout=30):
    # LC_ALL=C: behind() reads git's own words ("couldn't find remote ref"), so they must not be translated
    return subprocess.run(["git", "-C", core, *args], capture_output=True, text=True,
                          encoding="utf-8", errors="replace", timeout=timeout, env={**os.environ, "LC_ALL": "C"})


def branches(decl):
    """{branch: [alpha keys]} from the declarations."""
    out = {}
    for key, d in ((decl or {}).get("alpha") or {}).items():
        b = d.get("core_branch") if isinstance(d, dict) else None
        if isinstance(b, str) and b:
            out.setdefault(b, []).append(key)
    return out


def fetch_reason(stderr):
    """git's own reason for a failed fetch: its first `fatal:` line, else every line joined (Windows review of #864:
    the LAST line read "and the repository exists.", the cause stood the line before)."""
    lines = [ln.strip() for ln in (stderr or "").splitlines() if ln.strip()]
    fatal = [ln for ln in lines if ln.startswith("fatal:")]
    return (fatal[0] if fatal else " ".join(lines)) or "?"


def is_checkout(core):
    """core/ is a git checkout (a .git dir or file) - one reader for behind() and main()."""
    return os.path.exists(os.path.join(core, ".git"))


def fetch_all(core, names):
    """{branch: note} after ONE ls-remote and ONE fetch for every declared branch; note "" = fetched now.
    One fetch per branch cost the session start 25 s (2026-12-15, macOS instance: 48 declared branches, ~0.5 s each,
    one after the other). ls-remote first, so a branch gone on origin is named and costs the others nothing - a
    fetch naming a missing ref fails as a whole. An unreachable origin: the first branch carries git's reason, the
    rest say they were skipped after it."""
    def failed(reason, which):
        return {b: reason if i == 0 else f"not fetched: skipped after the failed fetch of {which[0]}"
                for i, b in enumerate(which)}
    try:
        r = git(core, "ls-remote", "--heads", "origin", timeout=FETCH_TIMEOUT)
    except subprocess.TimeoutExpired:
        return failed(f"not fetched: timeout after {FETCH_TIMEOUT} s", names)
    if r.returncode:
        return failed("not fetched: " + fetch_reason(r.stderr), names)
    heads = "refs/heads/"
    live = {ln.split()[-1][len(heads):] for ln in r.stdout.splitlines() if ln.split() and ln.split()[-1].startswith(heads)}
    notes = {b: "" if b in live else "not fetched: the branch is gone on origin" for b in names}
    here = [b for b in names if b in live]
    if here:
        try:
            r = git(core, "fetch", "-q", "origin", *(f"+refs/heads/{b}:refs/remotes/origin/{b}" for b in here),
                    timeout=FETCH_TIMEOUT * 3)
            reason = "not fetched: " + fetch_reason(r.stderr) if r.returncode else ""
        except subprocess.TimeoutExpired:
            reason = f"not fetched: timeout after {FETCH_TIMEOUT * 3} s"
        if reason:
            notes.update(failed(reason, here))
    return notes


TRAIN = "refs/remotes/origin/train/next"


def not_own(core, tip):
    """What `train/next` has besides the branch: (rev-list exclusions, set of commits, the train commit the branch starts at
    or ""). The whole train while it holds none of the branch's commits, else the train before the first of them came in, plus what came in later without one - also
    when the branch grew after that merge (review of #1182: its merged commits were excluded with the train, and one
    core/ lacked read as carried). Nothing when no commit of the branch can be told from the train's (an empty branch,
    or one fast-forwarded into it): everything core/ lacks is counted then."""
    train = git(core, "rev-list", "--first-parent", TRAIN).stdout.split()
    on_train, own, start = set(train), [], ""
    for c in git(core, "rev-list", "--first-parent", tip).stdout.split() if train else ():
        if c in on_train:
            start = c
            break
        own.append(c)
    if not own:
        return [], set(), start
    since = set(git(core, "rev-list", "--ancestry-path", f"{own[-1]}..{TRAIN}").stdout.split())
    first = next((n for n in range(len(train) - 1, -1, -1) if train[n] in since), None)
    if first is None:
        return ["^" + TRAIN], set(), start
    log = git(core, "log", "--format=%H %P", f"{train[first]}^1..{TRAIN}").stdout.splitlines()
    parents = {ln.split()[0]: ln.split()[1:] for ln in log}

    def reach(todo, within):
        got = set()
        while todo:
            c = todo.pop()
            if c in within and c not in got:
                got.add(c)
                todo += parents[c]
        return got

    left, theirs = set(parents), set()
    for m in reversed(train[:first + 1]):   # oldest first: what each step of the train brought in
        brought = reach([m], left)
        left -= brought
        theirs |= brought - reach([c for c in own if c in brought], brought)
    return [f"^{train[first]}^1"], theirs, start


def of_branch(core, commit, upto):
    """A declared `core_commit` that lies in the history of `upto` and is no step of the train itself."""
    return git(core, "merge-base", "--is-ancestor", commit, upto).returncode == 0 and bool(not_own(core, commit)[0])


def lacking(core, tip):
    """(the set missing() counts for one commit of the branch, None when git cannot say; where the branch starts)."""
    base, theirs, start = not_own(core, tip)
    r = git(core, "rev-list", "--cherry-pick", "--right-only", "--no-merges", f"HEAD...{tip}", *base)
    return None if r.returncode else set(r.stdout.split()) - theirs, start


def picked(core):
    """The commits core/ says it carries: `git cherry-pick -x` writes the source into the message. The patch-id covers the
    lines around a change too, so a pick onto other neighbours, or one whose conflict was resolved, finds no match
    (2026-12-23, macOS instance: #1230, same changed lines, and #1228 read as "1 commit(s) ahead" at every start)."""
    log = git(core, "log", "-1000", "--format=%B", "--grep=cherry picked from commit", "HEAD").stdout
    return set(re.findall(r"^\(cherry picked from commit ([0-9a-f]{40})\)$", log, re.M))


def missing(core, tip, named=()):
    """How many of the branch's OWN commits core/ does not carry, by content (patch-id), never by ancestry.

    Ancestry counted a commit wired by cherry-pick as missing for ever, and with it every train commit the branch had
    merged in (measured 2026-12-22: 51 of 55 branches "ahead", 8 of them really; four merged fixes that ran nowhere were
    lost among them). Not own: what `train/next` has besides the branch (not_own). Not counted although core/ lacks it: an edit made inside a merge commit (it has no patch of its own), and a commit picked into
    core/ and reverted there later (its pick is still found).

    A branch merged into the train that then takes the train in as a FAST-FORWARD and grows looks in the graph like one
    freshly cut from the train: its earlier commits read as the train's. `named`, the declaration's `core_commit`, tells
    the two apart: one from before the branch's start on the train is counted beside the tip. Limits: a commit made after
    that `core_commit` and before the fast-forward stays unseen, and so does every earlier one when no such commit is named (--check
    says so where the branch starts at a merge of the train, graph_blind); likewise a side branch that reached the train
    before it came into this one, and a train fast-forwarded to the branch."""
    if git(core, "merge-base", "--is-ancestor", tip, "HEAD").returncode == 0:
        return 0
    own, start = lacking(core, tip)
    lack = [own, *(lacking(core, c)[0] for c in named if start and of_branch(core, c, start))]
    if None in lack:   # not measurable is never "nothing missing"
        return int(git(core, "rev-list", "--count", f"HEAD..{tip}").stdout.strip() or 1)
    return len(set().union(*lack) - picked(core))


def core_commits(decl, keys):
    """What the declarations name in `core_commit`."""
    return [c for c in (str((decl["alpha"][k] or {}).get("core_commit") or "") for k in keys) if c]


def graph_blind(core, tip, named):
    """The branch starts at a merge of the train - cut there, or fast-forwarded to it - and no `core_commit` from
    before that start tells which: one made after it says nothing about the time before (review of #1199). Never when core/ contains the tip itself: then it has all of its history."""
    if git(core, "merge-base", "--is-ancestor", tip, "HEAD").returncode == 0:
        return False
    start = not_own(core, tip)[2]
    return (bool(start) and git(core, "rev-parse", "--verify", "-q", start + "^2").returncode == 0
            and not any(of_branch(core, c, start) for c in named))


def behind(repo, decl, fetch=True):
    """[(branch, keys, n_missing or None, tip, note)] for every declared core branch.
    note is "" when the branch was fetched now; when it was not, note starts with "not fetched"."""
    core = os.path.join(repo, "core")
    res = []
    if not is_checkout(core):
        return res
    decl_branches = branches(decl)
    notes = fetch_all(core, list(decl_branches)) if fetch and decl_branches else {}
    for b, keys in decl_branches.items():
        ref = f"refs/remotes/origin/{b}"
        note = notes.get(b, "")
        tip = git(core, "rev-parse", "--verify", "-q", ref + "^{commit}").stdout.strip()
        if not tip:
            res.append((b, keys, None, "", note or "branch not on origin"))
            continue
        res.append((b, keys, missing(core, tip, core_commits(decl, keys)), tip, note))
    return res


def guard_denies(repo, core, tip, marker):
    """The shared-working-copy guard's verdict on the merge this script is about to run: None (allowed) or
    the guard's refusal text. The guard gets the hook input it would get for the same call typed by hand.
    The guard's "who works HERE" refinement needs to know who asks: the harness names the session CLAUDE_CODE_SESSION_ID
    in a tool shell (measured 2027-01-02, macOS instance: only the older CLAUDE_SESSION_ID was read, so the claim the
    refusal itself names never lifted it). Without an id the count alone decides and the merge needs the marker."""
    cmd = f"git -C {shlex.quote(core.replace(os.sep, '/'))} merge --no-ff {tip}"
    if marker:
        cmd += f" # MECHANISM-OK: {marker}"
    node = shutil.which("node")
    if not node or not os.path.isfile(GUARD):
        return f"the shared-working-copy guard cannot be asked (node: {node or 'not found'}, guard: {GUARD})"
    sid = os.environ.get("CLAUDE_CODE_SESSION_ID") or os.environ.get("CLAUDE_SESSION_ID") or ""
    payload = json.dumps({"tool_name": "Bash", "session_id": sid,
                          "cwd": repo, "tool_input": {"command": cmd}})
    try:
        r = subprocess.run([node, GUARD], input=payload, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=30, env={**os.environ, "CLAUDE_PROJECT_DIR": repo})
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"the shared-working-copy guard cannot be asked ({e})"
    if r.returncode:
        return f"the shared-working-copy guard failed (rc={r.returncode}: {(r.stderr or '').strip()[:200]})"
    for line in (r.stdout or "").splitlines():
        try:
            out = json.loads(line).get("hookSpecificOutput") or {}
        except (ValueError, AttributeError):  # CHECK-OK: a line of the guard that is no JSON object is its prose, not a verdict - a deny is always the JSON hookSpecificOutput form
            continue
        if out.get("permissionDecision") == "deny":
            return out.get("permissionDecisionReason") or "denied"
    return None


def load(repo):
    """The brain's local-machinery declarations; absent -> {}. A present file that cannot be read is said on stderr,
    never read as "no alpha" (json_file, the one reader)."""
    notes = []
    d = json_file.load(os.path.join(repo, ".claude", "rules", "local-machinery.json"), {}, notes)
    for n in notes:
        print(f"alpha_catch_up: {n}", file=sys.stderr)
    return d if isinstance(d, dict) else {}


def rebuild(core, decl, base):
    """Build the alpha stack new on `base`; prints what went in, what stayed out, and `STACK <sha>`. Returns the exit code.
    What a release or the new stack carries is decided by content (ancestor, patch-id, a merge that changes nothing), never
    by a commit's subject (Windows review of #1110: a branch whose last subject repeats in the history was skipped)."""
    out = lambda *a: git(core, *a).stdout.strip()  # noqa: E731
    names = branches(decl)
    if not names:
        return 0   # no declared branch: nothing to build from, the caller keeps its own way
    sha = out("rev-parse", "--verify", "-q", base + "^{commit}")
    if not sha:
        print(f"FAIL alpha stack: {base} is no commit in {core}")
        return 1
    old = out("rev-parse", "HEAD")
    notes = fetch_all(core, list(names))
    tips = {}
    for b, keys in names.items():
        # a branch gone on origin (merged into the next release, or closed): the commit its declaration names
        gone = notes.get(b, "").endswith("gone on origin")
        tip = "" if gone else out("rev-parse", "--verify", "-q", f"refs/remotes/origin/{b}^{{commit}}")
        tip = tip or next((t for t in (out("rev-parse", "--verify", "-q", c + "^{commit}") for c in reversed(core_commits(decl, keys))) if t), "")
        if notes.get(b) and not gone:
            if not tip:
                print(f"FAIL alpha stack: {b} {notes[b]}, and no commit of it is here")
                return 1
            print(f"!! {b}: {notes[b]} - built from the last known {tip[:8]}")
        tips[b] = (tip, gone)
    lost = [b for b, (tip, _) in tips.items() if not tip]
    if lost:
        print(f"gone on origin, no commit named, nothing to stack: {', '.join(lost)}")
    tmp = tempfile.mkdtemp(prefix="alpha-stack-")
    tree = tmp + "/core"
    if git(core, "worktree", "add", "--detach", tree, sha, timeout=120).returncode:
        shutil.rmtree(tmp, ignore_errors=True)
        print("FAIL alpha stack: no worktree to build it in")
        return 1
    left_out = []   # tips left out over a conflict
    settled = []    # tips whose content the release holds already although no patch-id says so (squash merge)
    try:
        for b, (tip, gone) in tips.items():
            if not tip or git(tree, "merge-base", "--is-ancestor", tip, "HEAD").returncode == 0:
                continue
            picks = out("cherry", sha, tip).splitlines()
            if picks and all(ln.startswith("-") for ln in picks):
                continue   # every commit of it is in the release, picked or rebased
            m = git(tree, "-c", "user.name=alpha-catch-up", "-c", "user.email=alpha-catch-up@localhost",
                    "merge", "--no-ff", "--no-edit", "-m", f"alpha: stack {b} {tip[:8]} (rebuild on {base})", tip, timeout=120)
            if m.returncode:
                files = git(tree, "diff", "--name-only", "--diff-filter=U").stdout.split()
                git(tree, "merge", "--abort")
                left_out.append(tip)
                print(f"!! {b} {tip[:8]}: conflicts with the stack ({', '.join(files) or 'git: ' + (m.stderr or m.stdout).strip()[:120]}) - left out; "
                      + ("gone on origin: if the release carries it, drop its declaration" if gone else "bring the branch up to date"))
            elif git(tree, "diff", "--quiet", "HEAD~1", "HEAD").returncode == 0:
                git(tree, "reset", "-q", "--hard", "HEAD~1")   # its content stands already (squashed into the release)
                settled.append(tip)
            else:
                print(f"stacked {b} {tip[:8]}")
        new = git(tree, "rev-parse", "HEAD").stdout.strip()
    finally:
        git(core, "worktree", "remove", "--force", tree, timeout=120)
        shutil.rmtree(tmp, ignore_errors=True)
    # what the running stack had and the new one has not: commits by patch-id, and edits made inside a merge commit
    subjects = lambda rev: set(out("log", "--no-merges", "--format=%s", rev).splitlines())  # noqa: E731
    have = subjects(new).union(*(subjects(t) for t in left_out))
    named = left_out + settled   # their commits are accounted for: waiting, or in the release as one squash
    waits = set(out("rev-list", *named, f"^{sha}").splitlines()) if named else set()
    for ln in out("cherry", "-v", new, old).splitlines():
        sign, c, subject = ln.split(" ", 2)
        if sign == "+" and c not in waits:
            print(f"another version of it stands or waits: {c[:8]} {subject}" if subject in have
                  else f"!! not in the new stack, no declared branch carries it: {c[:8]} {subject}")
    for ln in out("rev-list", "--merges", "--parents", f"{new}..{old}").splitlines():
        c, *parents = ln.split()
        if c in waits:
            continue
        if len(parents) > 2:   # git answers these with a warning text, not with file names
            print(f"!! merge {c[:8]} of the stack before: its own edits were not checked (a merge of {len(parents)} parents, git compares only two)")
            continue
        r = git(core, "show", "--remerge-diff", "--format=", "--name-only", c)   # git 2.35+
        if r.returncode or r.stdout.strip():
            print(f"!! merge {c[:8]} of the stack before: " + ("its own edits were not checked (git too old for --remerge-diff)" if r.returncode
                  else f"edits made in the merge itself are not carried over ({', '.join(r.stdout.split())})"))
    keep = "alpha-stack-before-" + base.replace("tags/", "").replace("/", "-")
    had = out("rev-parse", "--verify", "-q", f"refs/heads/{keep}")
    if had and had != old:   # a second rebuild on the same base: the first stack keeps its name
        keep += "-" + old[:8]
    git(core, "branch", "-f", keep, old)
    print(f"the stack before this one: branch {keep} ({old[:8]})")
    if new == sha:
        print(f"nothing stacked: core/ is on {base}, {len(left_out)} branch(es) left out above still wait" if left_out
              else f"nothing left to stack: the alpha ends on {base}")
    print(f"STACK {new}")
    return 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--rebuild", default="", metavar="BASE", help="build the stack new on BASE (a tag or commit)")
    ap.add_argument("--mechanism-ok", default="", metavar="WHY",
                    help="the marker the shared-working-copy guard names, with its justification")
    a = ap.parse_args(argv)
    repo = os.path.abspath(a.repo)
    core = os.path.join(repo, "core")
    if not is_checkout(core):
        print(f"alpha-catch-up: {core} is not a git checkout - nothing to compare (Windows review of #864)")
        return 0
    if a.rebuild:
        return rebuild(core, load(repo), a.rebuild)
    decl = load(repo)
    rows = behind(repo, decl)
    if not rows:
        print("alpha-catch-up: no alpha names a core_branch")
        return 0
    if not a.check and git(core, "status", "--porcelain", "--untracked-files=no").stdout.strip():
        print(f"FAIL alpha-catch-up: {core} has tracked local changes - commit or restore them first, nothing merged")
        return 1
    rc = unseen = 0
    for b, keys, n, tip, note in rows:
        who = ", ".join(keys)
        stale = f" ({note}; counted from the last fetched ref, which may be stale)" if note else ""
        if n is None:
            print(f"!! {b} ({who}): {note}")
            rc = rc if a.check else 1
            continue
        if n == 0:
            if note.endswith("gone on origin"):
                print(f"ok {b} ({who}): core/ carries it, the branch is gone on origin (merged into the train, or closed)")
            elif note:
                print(f"!! {b} ({who}): core/ carries the last fetched ref{stale}")
                rc = rc if a.check else 1
            else:
                blind = graph_blind(core, tip, core_commits(decl, keys))
                unseen += blind
                print(f"ok {b} ({who}): core/ carries it" + (" (*)" if blind else ""))
            continue
        if a.check:
            print(f"!! {b} ({who}): {n} commit(s) ahead of core/{stale} - python3 core/scripts/alpha_catch_up.py (or `python`)")
            continue
        denied = guard_denies(repo, core, tip, a.mechanism_ok)
        if denied:
            print(f"FAIL {b} ({who}): the shared-working-copy guard holds the merge of {tip[:8]} into core/, nothing merged:\n"
                  f"{denied}\n(the marker goes in as: alpha_catch_up.py --mechanism-ok \"<why>\")")
            rc = 1
            continue
        head = git(core, "rev-parse", "HEAD").stdout.strip()
        m = git(core, "-c", "user.name=alpha-catch-up", "-c", "user.email=alpha-catch-up@localhost",
                "merge", "--no-ff", "--no-edit", "-m", f"alpha: stack {b} {tip[:8]} (alpha-catch-up, {n} new)", tip)
        if m.returncode:
            gd = git(core, "rev-parse", "--absolute-git-dir").stdout.strip()
            if gd and os.path.exists(os.path.join(gd, "MERGE_HEAD")):
                files = git(core, "diff", "--name-only", "--diff-filter=U").stdout.split()
                git(core, "merge", "--abort")
                print(f"FAIL {b} ({who}): merge of {tip[:8]} conflicts with core/ ({', '.join(files) or '?'}) - aborted, "
                      f"core/ unchanged; rebase the branch on the running alpha or stack it by hand")
            else:
                said = " | ".join(x.strip() for x in ((m.stderr or "") + (m.stdout or "")).splitlines() if x.strip())
                moved = git(core, "rev-parse", "HEAD").stdout.strip() != head
                print(f"FAIL {b} ({who}): merge of {tip[:8]} did not run{' (HEAD moved!)' if moved else ', core/ unchanged'}"
                      f" - git says: {said or '?'}")
            rc = 1
            continue
        print(f"stacked {b} ({who}): {n} new commit(s){stale}, core/ now {git(core, 'rev-parse', '--short', 'HEAD').stdout.strip()}")
    if unseen:   # one line for all: on one brain 44 of 71 branches are cut from a merge of the train
        print("(*) as far as the graph shows: the branch starts at a merge of the train. Was it merged before that and then "
              "fast-forwarded, its commits from before are not seen - name the first of them in core_commit")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
