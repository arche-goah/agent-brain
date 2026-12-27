"""delivery_lines.py - which ledger entries does merged work say it delivers? One reader of `Delivers: <id>`.

WHY (2026-12-22, a macOS instance): 44 of 48 open own-work entries had no form of `check:` that was true. No PR existed
yet, so there was no number for `gh pr view <n>`; `check: none` is reported as unchecked; a search for the id in PR texts
finds a mention, not a delivery. Now the work names the entry instead of the entry naming the work:
    Delivers: <id>[, <id> ...]    the WHOLE entry is delivered: a line of its own in a PR's body, or a commit trailer
    Part-of: <id>                 a part of it: read by people, closes nothing (this reader does not look for it)
The line is its author's statement that the work is delivered. It is no run and says nothing about the effect.

A TICKED entry has a second witness: its exit line, `exit: done <date> - <core repo>#N`, with every named PR merged. Measured
2026-12-23 on a macOS instance: six entries were ticked that way, their PRs merged before anyone knew the line belonged in
the body; the session start called all six gone back. An OPEN entry that names a PR stays open: a mention.

A line counts at the start of a line, outside code fences and HTML comments, holding ids only. An id counts whole.
"""
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402  the one JSON reader

LIMIT = 1000   # the most a GitHub search returns; a full answer proves no absence
LINE = re.compile(r"Delivers:[ \t]*([\w.-]+(?:(?:[ \t]*,[ \t]*|[ \t]+)[\w.-]+)*)[ \t]*")
FENCE = re.compile(r" {0,3}(`{3,}|~{3,})")


def ids_in(text):
    """The ids of the `Delivers:` lines in a PR body."""
    out, fence = set(), ""
    for line in re.sub(r"<!--.*?-->", "", text or "", flags=re.S).splitlines():
        f = FENCE.match(line)
        if fence:
            if f and f.group(1).startswith(fence) and not line.strip().strip(fence[0]):
                fence = ""
            continue
        if f:
            fence = f.group(1)
            continue
        m = LINE.fullmatch(line)
        if m:
            out.update(re.split(r"[,\s]+", m.group(1)))
    return out


def merged(repo, cwd, timeout):
    """(ids, complete) of a repo's merged PRs, read with ONE call; None when it could not be read.
    `repo` = owner/name, or "" for the repo the checkout `cwd` belongs to."""
    fake = os.environ.get("LEDGER_RECONCILE_DELIVERY")   # fixtures: {"<repo>": [{"state": .., "body": ..}] | null}
    try:
        if fake:
            rows = (json_file.load(fake, missing={}, notes=[]) or {}).get(repo)
        else:
            r = subprocess.run(["gh", "pr", "list", *(["-R", repo] if repo else []), "--state", "merged", "--search",
                                '"Delivers" in:body', "--limit", str(LIMIT), "--json", "state,body"], cwd=cwd,
                               capture_output=True, text=True, encoding="utf-8", timeout=timeout)
            rows = json.loads(r.stdout) if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError, ValueError):
        return None   # CHECK-OK: None = "not measurable", the caller names the repo and judges no entry by it
    if not isinstance(rows, list):
        return None
    ids = set()
    for d in rows:
        if d.get("state") == "MERGED":
            ids |= ids_in(d.get("body"))
    return ids, len(rows) < LIMIT


def committed(root, timeout):
    """The ids in the `Delivers:` trailers of the brain's own history; None when git could not read it."""
    try:
        r = subprocess.run(["git", "-C", str(root), "log", "--format=%(trailers:key=Delivers,unfold)"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None   # CHECK-OK: None = "not measurable", as above
    return ids_in(r.stdout) if r.returncode == 0 else None


DONE_EXIT = re.compile(r"^[\s>*-]*`?exit:\s*`?done\b(.*)$", re.M)
FORMER = re.compile(r"\s(?:\u2014|\u2013|-+)\s(?:war|was):")   # what an exit line keeps of its former exits
PR_REF = re.compile(r"([\w.-]+)#(\d+)")
MERGE = re.compile(r"^Merge pull request #(\d+)\b|\(#(\d+)\)$", re.M)


def core_merges(pin):
    """(repo name, numbers of the PRs merged on any fetched branch of the pinned core), read from its git, no network."""
    def git(*a):
        r = subprocess.run(["git", "-C", str(pin), *a], capture_output=True, text=True, encoding="utf-8", errors="replace",
                           timeout=20)
        return r.stdout if r.returncode == 0 else ""
    try:
        name = re.sub(r"\.git$", "", git("remote", "get-url", "origin").strip().rstrip("/")).replace("\\", "/")
        log = git("log", "--remotes=origin", "--format=%s")
    except (OSError, subprocess.SubprocessError):
        return "", set()   # CHECK-OK: no witness = the entry is named, never passed
    return re.split(r"[/:]", name)[-1], {a or b for a, b in MERGE.findall(log)}


class Deliveries:
    """The answers of one run: each repo and the history are asked once."""

    def __init__(self, root, pin):
        self.root, self.pin, self.prs, self.own, self.core = root, pin, {}, None, None

    def read(self, repos, timeout):
        self.own = committed(self.root, timeout)
        for repo in repos:
            self.prs[repo] = merged(repo, self.pin or self.root, timeout)

    def shipped(self, text):
        """Does the entry's current exit say `done` and name PRs of the pinned core, all of them merged?"""
        done = DONE_EXIT.findall(text)
        refs = PR_REF.findall(FORMER.split(done[-1])[0]) if done and self.pin else []
        if not refs:
            return False
        if self.core is None:
            self.core = core_merges(self.pin)
        named = [n for name, n in refs if name == self.core[0]]
        return bool(named) and all(n in self.core[1] for n in named)

    def verdict(self, ident, repo, ticked=""):
        """'pass' | 'fail' | 'error' (not measurable: neither open nor done). `ticked`: the text of a ticked entry."""
        got = self.prs.get(repo)
        if ident in (self.own or ()) or (got and ident in got[0]) or (ticked and not repo and self.shipped(ticked)):
            return "pass"
        return "error" if self.own is None or not got or not got[1] else "fail"
