#!/usr/bin/env python3
"""folder-hygiene.py - do the folders the operator opens show the current version on top, a map and no junk?

The rule and its reasons: docs/human-navigable-folders.md. Which folders count is instance data,
<brain>/.claude/rules/folder-hygiene.json (template: templates/rules-instance/folder-hygiene.json). No file = no folder
declared = silent.

  SUPERSEDED    <name>_v3_... beside <name>_v4_...: the older one belongs in old/ (also -v3, _V3)
  NEWER-IN-OLD  <name>_v1 on top while old/ holds <name>_v2: the operator opens the older one
  JUNK          .DS_Store, Thumbs.db, desktop.ini, __pycache__, *.pyc, .blend1 autosaves, ~$ lock files
  JUNK-LINKED   the same behind a Windows junction, outside the root: reported, never deleted
  NO-MAP        a root without a README.md, or with an empty one

  folder-hygiene.py [--recent HOURS] [--fix-junk] [folder ...]     default: the roots of the instance file
--recent = only what a file written in the last HOURS left behind (skill session-close: this session's own leftovers).
--fix-junk deletes the JUNK findings, nothing else; a ~$ lock file younger than 24 h stays and is reported, its document may
be open.

Exit 0 = nothing found, 1 = findings printed, 2 = could not check (docs/check-design.md). Fixture: folder-hygiene-test.py
"""
import argparse
import fnmatch
import os
import re
import shutil
import stat
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_dir import resolve_project_dir  # noqa: E402
import json_file  # noqa: E402  (the one reader of a brain's JSON)

JUNK = re.compile(r"^(\.DS_Store|Thumbs\.db|desktop\.ini|~\$.*)$|(\.pyc|\.blend\d+)$", re.I)
VERSION = re.compile(r"[_-]v(\d+)(?=[_.-])", re.I)
STAMP = re.compile(r"_\d{4}-\d{2}-\d{2}(_\d{4})?")
SKIP = {"old", "node_modules", "venv"}   # and every folder that starts with a dot


def versioned(name):
    """(document, number) - the same document is the same name without its version and its date; None = no version."""
    m = VERSION.search(name)
    return m and (STAMP.sub("", name[:m.start()] + "_vN" + name[m.end():]).lower(), int(m[1]))


def junction(path):
    """A Windows junction: os.walk before Python 3.12 walks into it, also when it points back at the root."""
    try:
        return getattr(os.lstat(path), "st_reparse_tag", 0) == getattr(stat, "IO_REPARSE_TAG_MOUNT_POINT", -1)
    except OSError:
        return True   # CHECK-OK: gone or unreadable, there is nothing to walk into


def apart(path, bases):
    """Does the junction lead to a folder that neither holds nor lies in one walked already? Then its target joins `bases`."""
    try:
        t = os.path.normcase(os.path.realpath(path))
    except OSError:
        return False   # CHECK-OK: gone or unreadable, there is nothing to walk into
    if any((t + os.sep).startswith(b + os.sep) or (b + os.sep).startswith(t + os.sep) for b in bases):
        return False
    bases.append(t)
    return os.path.isdir(path)


def scan(root, skip=(), keep=(), since=0.0):
    """[(kind, path)] of one root."""
    def written(path):
        try:
            return os.path.getmtime(path) >= since
        except OSError:
            return False   # CHECK-OK: gone between the listing and this read, nothing left to report

    out = []
    readme = os.path.join(root, "README.md")
    if not since and not (os.path.isfile(readme) and os.path.getsize(readme)):
        out.append(("NO-MAP", root))
    left_out = lambda x: x in SKIP or x in skip or x == "__pycache__" or x.startswith(".")
    tops, bases = [root], [os.path.normcase(os.path.realpath(root))]
    for top, (d, dirs, files) in ((t, row) for t in tops for row in os.walk(t)):   # tops grows: a junction to elsewhere is one
        junk = "JUNK" if top is root else "JUNK-LINKED"
        if "__pycache__" in dirs and written(os.path.join(d, "__pycache__")):
            out.append((junk, os.path.join(d, "__pycache__")))
        old = os.path.join(d, "old")
        in_old = {}
        for doc, n in filter(None, map(versioned, os.listdir(old) if "old" in dirs else ())):
            in_old[doc] = max(n, in_old.get(doc, 0))
        dirs[:] = [x for x in dirs if not left_out(x)]
        links = {x: at for x in dirs for at in [os.path.join(d, x)] if junction(at)}
        dirs[:] = [x for x in dirs if x not in links]
        tops += [at for at in links.values() if not left_out(os.path.basename(os.path.realpath(at))) and apart(at, bases)]
        docs = {}
        for f in files:
            path = os.path.join(d, f)
            if JUNK.search(f):
                if written(path):
                    out.append((junk, path))
            elif versioned(f) and not any(fnmatch.fnmatch(path.replace("\\", "/"), k) for k in keep):
                doc, n = versioned(f)
                docs.setdefault(doc, []).append((n, path))
        for doc, all_of in docs.items():
            last = max(n for n, _ in all_of)
            newest = [p for n, p in all_of if n == last]
            if not any(map(written, newest)):
                continue
            out += [("SUPERSEDED", p) for n, p in sorted(all_of) if n < last]
            if in_old.get(doc, 0) > last:
                out.append(("NEWER-IN-OLD", newest[0]))
    return out


def full(path):
    return os.path.expanduser(path).replace("\\", "/")


def roots(patterns):
    """'<dir>/*' = every folder in <dir> is a root of its own."""
    for p in map(full, patterns):
        if p.endswith("/*"):
            yield from sorted(e.path for e in os.scandir(p[:-2]) if e.is_dir() and not e.name.startswith("."))
        else:
            os.listdir(p)   # a root that is gone is said, not skipped
            yield p


def main():
    ap = argparse.ArgumentParser(description="current version on top, a map, no junk - in the folders the operator opens")
    ap.add_argument("folders", nargs="*")
    ap.add_argument("--recent", type=float, metavar="HOURS")
    ap.add_argument("--fix-junk", action="store_true")
    a = ap.parse_args()
    cfg_path = Path(resolve_project_dir()) / ".claude/rules/folder-hygiene.json"
    try:
        cfg = json_file.load(cfg_path, {})
        bare = [k.get("path") for k in cfg.get("keep", []) if not str(k.get("why", "")).strip()]
        if bare:
            raise ValueError(f"'keep' without a 'why': {', '.join(map(str, bare))}")
        found = []
        for r in roots(a.folders or cfg.get("roots", [])):
            found += scan(r, cfg.get("work_folders", []), [full(k["path"]) for k in cfg.get("keep", [])],
                          time.time() - a.recent * 3600 if a.recent else 0.0)
        if a.fix_junk:
            left = []
            for kind, p in found:
                try:
                    if kind != "JUNK":
                        left.append((kind, p))
                    elif os.path.basename(p).startswith("~$") and os.path.getmtime(p) > time.time() - 86400:
                        left.append((kind, p))   # the lock of a document that may be open right now
                    else:
                        shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
                except FileNotFoundError:   # CHECK-OK: named twice by overlapping roots, or gone by itself: not there is the aim
                    continue
                except OSError as e:
                    left.append(("NOT-DELETED", f"{p} ({e.strerror or e})"))
            found = left
    except (OSError, ValueError, json_file.Unreadable) as e:
        print(f"folder-hygiene: could not check - {e}")
        return 2
    for kind, p in found:
        print(f"{kind:12} {p}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
