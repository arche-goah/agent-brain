#!/usr/bin/env python3
"""gh-conditional.py - a GitHub REST GET that costs no budget when nothing changed.

WHY (measured 2026-12-08 on the macOS instance): the account's REST budget fell under 25 % in a day of several
sessions. One repo-activity round costs five calls per repo (two comment lists and the run list over REST, two PR
lists over GraphQL; counted with a fake gh), and the collaboration watch polls 24 repos - about 2400 calls an hour
from one machine, most of them answering "nothing new". GitHub does not count a conditional request that comes back
`304 Not Modified` (measured the same day: X-RateLimit-Used 94 before and after a 304). So the watch asks with the
ETag of its last answer and, on 304, reads that answer back from its own cache.

Usage: gh-conditional.py <cache-dir> <api-path>
  prints the response body (from GitHub on 200, from the cache on 304); exit 0. Any other answer (an error, no
  network, 304 without a cached body): prints nothing, exit 1 - the caller sees an empty answer, as with a failed
  `gh api` before. Cache files older than 7 days are removed on the way (a cursor that moved leaves its old path).
  GH_CONDITIONAL_GH: the gh command line (shlex-split, default `gh`). A fixture names its fake there: on Windows a
  Python child resolves a bare `gh` by PATHEXT and runs the real CLI, never a bash fake first on PATH (Windows review
  of #886: the fixture's comment cases reached the real API).
"""
import hashlib
import os
import re
import shlex
import subprocess
import sys
import time

KEEP_S = 7 * 86400


def main(argv):
    if len(argv) != 3:
        print(next(x for x in __doc__.splitlines() if x.startswith("Usage:")), file=sys.stderr)
        return 2
    cache, path = argv[1], argv[2]
    os.makedirs(cache, exist_ok=True)
    key = os.path.join(cache, hashlib.sha1(path.encode("utf-8")).hexdigest()[:20])
    etag = ""
    if os.path.isfile(key + ".etag") and os.path.isfile(key + ".body"):
        with open(key + ".etag", encoding="utf-8") as fh:
            etag = fh.read().strip()
    cmd = shlex.split(os.environ.get("GH_CONDITIONAL_GH") or "gh") + ["api", "-i"] + (["-H", "If-None-Match: " + etag] if etag else []) + [path]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return 1
    parts = re.split(r"\r?\n\r?\n", r.stdout, maxsplit=1)
    head = parts[0]
    body = parts[1] if len(parts) > 1 else ""
    m = re.match(r"HTTP/\S+\s+(\d{3})", head)
    status = int(m.group(1)) if m else 0
    if status == 304 and etag:
        with open(key + ".body", encoding="utf-8") as fh:
            sys.stdout.write(fh.read())
        os.utime(key + ".body")
        os.utime(key + ".etag")
    elif status == 200 and r.returncode == 0:
        sys.stdout.write(body)
        tag = re.search(r"(?im)^etag:\s*(.+?)\s*$", head)
        if tag:
            with open(key + ".body", "w", encoding="utf-8", newline="\n") as fh:
                fh.write(body)
            with open(key + ".etag", "w", encoding="utf-8", newline="\n") as fh:
                fh.write(tag.group(1))
    else:
        # gh's own error goes on: the watch says it once per outage (WATCH-ERROR ... HTTP 502), never "gh exited 1"
        sys.stderr.write(r.stderr)
        return 1
    now = time.time()
    for e in os.scandir(cache):
        try:
            if e.is_file() and now - e.stat().st_mtime > KEEP_S:
                os.remove(e.path)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
    sys.exit(main(sys.argv))
