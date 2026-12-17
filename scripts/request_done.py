#!/usr/bin/env python3
"""The done-check of a shared-memory request: its optional `done:` field, MEASURED.

WHY (measured 2026-12-12 on a Windows instance): a request closed only when someone wrote a
reply with `answers:`. Nothing read whether the thing it asked for had happened, so a request
to bring a PR onto the train stood open after that PR merged, a review-round request stood open
after its release was tagged, and at least 17 more such requests printed as work at every
session start. The asker knows at writing time what "done" will look like; the request says it
(`done: pr <owner/repo>#<n> merged` or `done: tag <v>`) and every reader measures it instead of
waiting for a reply.

The field is a CONDITION, never a claim: a request counts as done only when every condition
was read met just now. A condition that cannot be read (no `gh`, no network, an unknown form)
is "unreadable", and unreadable is NOT done - the request stays open and the reader says why.

Forms (one string, or a list - all of them must hold):
  pr <owner/repo>#<n> merged      the PR is merged (closed unmerged is not done)
  pr #<n> merged | pr <n> merged  the same in the default repo
  tag <owner/repo>@<v>            the tag exists on the remote
  tag <v>                         the same in the default repo
The default repo is the core's own origin (read from git, never written down).

Fixtures: REQUEST_DONE_FIXTURE names a JSON file {"pr owner/repo#n": "MERGED"|"OPEN"|"CLOSED",
"tag owner/repo@v": "present"|"absent", "default_repo": "owner/repo"}; a key it lacks reads as
unreadable. Stdlib only.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import json_file  # noqa: E402  (the one JSON reader)
PR = re.compile(r"^pr\s+([\w.-]+/[\w.-]+)?#?(\d+)\s+merged$", re.I)
TAG = re.compile(r"^tag\s+(?:([\w.-]+/[\w.-]+)@)?(\S+)$", re.I)
DONE, OPEN, UNREADABLE = "done", "open", "unreadable"
_cache = {}  # ponytail: one process lifetime; a session start reads each condition once


def _sh(cmd):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=20)
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, "", str(e)
    return p.returncode, p.stdout, p.stderr


def _fixture():
    fx = os.environ.get("REQUEST_DONE_FIXTURE")
    return json_file.load(fx, missing={}) if fx else None  # a broken fixture raises: a fixture is never quietly empty


def default_repo():
    """owner/repo of the core's own origin, "" when git cannot say."""
    fx = _fixture()
    if fx is not None:
        return fx.get("default_repo", "")
    if "repo" not in _cache:
        rc, out, _ = _sh(["git", "-C", str(HERE.parent), "remote", "get-url", "origin"])
        m = re.search(r"[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$", out.strip()) if rc == 0 else None
        _cache["repo"] = m.group(1) if m else ""
    return _cache["repo"]


def conditions(value):
    """The `done:` field as a list of strings (it may be one string or a YAML list)."""
    vals = value if isinstance(value, list) else [value]
    return [str(v).strip() for v in vals if v is not None and str(v).strip()]


def check_one(cond):
    """(state, evidence) for one condition; state is done / open / unreadable."""
    m = PR.match(cond)
    t = None if m else TAG.match(cond)
    if not m and not t:
        return UNREADABLE, f"'{cond}' is no known form (pr <owner/repo>#<n> merged | tag <v>)"
    repo = (m or t).group(1) or default_repo()
    if not repo:
        return UNREADABLE, f"'{cond}' names no repo and the core's origin cannot be read"
    key = f"pr {repo}#{m.group(2)}" if m else f"tag {repo}@{t.group(2)}"
    fx = _fixture()
    if fx is not None:
        got = fx.get(key)
    elif key in _cache:
        got = _cache[key]
    elif m:
        rc, out, _ = _sh(["gh", "pr", "view", m.group(2), "-R", repo, "--json", "state", "--jq", ".state"])
        got = _cache[key] = out.strip() if rc == 0 else None
    else:
        rc, out, err = _sh(["gh", "api", f"repos/{repo}/git/ref/tags/{t.group(2)}", "--jq", ".ref"])
        got = _cache[key] = "present" if rc == 0 and out.strip() else "absent" if "404" in err else None
    if not got:
        return UNREADABLE, f"{key} could not be read"
    if m:
        return (DONE, f"{key} merged") if got == "MERGED" else (OPEN, f"{key} is {got.lower()}")
    return (DONE, f"{key} exists") if got == "present" else (OPEN, f"{key} does not exist yet")


def check(value):
    """(state, evidence) for a whole `done:` field, None when the request has none. Done only when
    every condition reads done; unreadable beats open, so a reader always says it could not measure."""
    res = [check_one(c) for c in conditions(value)]
    if not res:
        return None
    for state in (UNREADABLE, OPEN):
        bad = [ev for s, ev in res if s == state]
        if bad:
            return state, "; ".join(bad)
    return DONE, "; ".join(ev for _, ev in res)
