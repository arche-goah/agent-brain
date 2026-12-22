#!/usr/bin/env python3
"""DETERMINISTIC memory linter — the machine, not the interpreter.

WHY (finding 2026-08-02): our audit suite (brain-scan, memory-dream,
coherence-scan) is purely LLM-based and therefore NOT reproducible — two runs
on the same state can produce different findings, and an overlooked dead link
is indistinguishable from "there wasn't one". This script checks the
mechanically checkable part FIRST and always delivers the same result for the
same input. The LLM skills should afterwards only judge what actually needs
judgment.

Idea borrowed from AgriciDaniel/claude-obsidian (MIT) — but its `lint_engine.py`
itself does not fit: it expects a `wiki/` structure, a different frontmatter
schema (title/type/status/created/updated/tags), and knows nothing about our
actual drift class, namely MEMORY.md index <-> files.
Run against our memory it found 0 real findings out of 55 false positives.

CHECKS (all read-only, no writes, stdlib only):
  1. index-drift    MEMORY.md line without a file / file without an index line.
                    SUB-INDEXES: a file named `index-<topic>.md` that MEMORY.md links
                    counts as part of the index — its entries are indexed too (one
                    level deep, no recursion). That is how a brain keeps MEMORY.md
                    under the harness limit without losing files: the topic index is
                    read on demand, MEMORY.md carries one pointer line per topic.
  2. frontmatter    name + description + metadata.type present and valid
  3. name-mismatch  frontmatter `name` != filename (slug)
  4. dead-links     [[wikilink]] without a target file
  5. limits         MEMORY.md max 200 lines / 25600 bytes (enforced by harness)
                    + index ENTRY max 400 characters (checklist §5)
  6. snapshot-drift Auto-Memory <-> docs/memory-snapshot/ (our DOUBLE STRUCTURE),
                    plus manifest -> file: a `.sync-manifest.json` entry with no file
                    on either side (a ghost)
  7. rule-home      a BINDING memory (its description says HARD) names the rule file
                    that carries the rule: `metadata.home: <path> :: <anchor>`, the path
                    relative to the instance root, the anchor a phrase that file holds.
                    Memory is loaded on demand and has no rank among the rules; a binding
                    rule that lives only there loses against the always-loaded text
                    (coherence register 2026-09-18, finding "layering inverted"). The
                    memory stays the lesson, the rule file is its home; the producer of
                    the memory writes the field, the linter never guesses it.
  8. dead-paths     a backticked repo path in an index entry or an always-loaded rule file
                    (<root>/.claude/rules/*.md) must exist under the instance root or its
                    core/ checkout. A reader followed such a pointer to a removed guard, a
                    closed ledger or a superseded plan (an instance, three rounds 2026-11-02,
                    11-16, 12-05). Placeholders (<...>, *, {}, ...) are skipped; a path right
                    after "<repo>:" belongs to another repo and is skipped.
  9. hard-weight    "HARD" in an index entry or a rule file names its carrier: a backticked
                    script, gate or data file, an upper-case gate marker (FOO-GATE), or
                    `needs_operator_word`. The core reserves HARD for a rule WITH a mechanical
                    check (rules/thinking-protocol.md, Priority Hierarchy); as a weight word a
                    recalled HARD outranked rules it never had a check for.
                    Instance vocabulary (its own words for a carrier, a line ABOUT the word,
                    a folder created later, other repos' names): optional
                    <root>/.claude/rules/memory-lint.json {"carrier_words": [], "skip_words": [],
                    "not_yet_words": [], "foreign_repos": []}.

Usage: memory-lint.py [--memory DIR] [--snapshot DIR] [--root DIR] [--json]
Exit 0 = clean, 1 = findings, 2 = unreadable.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path

# The session start parses this output. Left to the platform, Windows' console code page
# wrote the "…" of a truncated entry as one byte that is not UTF-8, and the operator saw
# "braucht-neu�" (measured 2026-10-11; os-traps OS-9).
try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # a stream that cannot be reconfigured
    pass

# Auto-Memory path: Claude Code mints the project path into a folder name (/ -> -).
# Core rule: never hardcode an instance path — it is derived from the INSTANCE root
# (cwd or BRAIN_DIR), NOT from this script's own checkout: that sits as a submodule
# under <instance>/core and would mint the wrong folder. --mem overrides.
import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)
_INSTANCE = Path(os.environ.get("BRAIN_DIR", Path.cwd())).resolve()
# Claude Code replaces EVERY character except [A-Za-z0-9] with '-', not just '/'. On
# POSIX the difference does not show; on Windows the path is `C:\Users\...\brain`, `/`
# does not appear in it, and the unchanged absolute path resets the whole prefix at
# pathlib's `/` join — the linter then searched `<instance>\memory` and aborted with
# exit 2. A brain that follows the rule "memory lives in Auto-Memory" never has this
# folder. The same minting has lived in helpers/session-bootup.sh since 2026-08-04,
# verified there against real folders on both platforms.
MEM_DEFAULT = (
    Path.home() / ".claude/projects"
    / re.sub(r"[^A-Za-z0-9]", "-", str(_INSTANCE))
    / "memory"
)
SNAP_DEFAULT = _INSTANCE / "docs/memory-snapshot"
INDEX = "MEMORY.md"
VALID_TYPES = {"user", "feedback", "project", "reference"}
MAX_LINES, MAX_BYTES = 200, 25600
LOCK_STALE_S = 15   # memory-sync.cjs's own stale threshold — kept in sync by convention,
                    # not shared code (one's Node, one's Python, not worth an IPC file)
MAX_INDEX_LINE = 400   # checklist §5; applies ONLY to entry lines ("- [Title](file.md) — …"),
                       # not to the explanatory header block (otherwise false alarm on prose)

BINDING = re.compile(r"\bHARD\b")   # the word the memory itself uses to say it binds
WIKILINK = re.compile(r"\[\[([^\]|#]+)")
INDEX_LINK = re.compile(r"\[[^\]]*\]\(([^)]+\.md)\)")
REPO_PATH = re.compile(r"`((?:scripts|core|docs|config|helpers|hooks|rules|skills|\.claude)/[^`\s:]+?)(?::\d+(?:-\d+)?)?`")
PLACEHOLDER = re.compile(r"[<>*{}]|\.\.\.|…")
CARRIER = re.compile(r"`[^`]*\.(?:cjs|js|mjs|py|sh|ps1|json)\b[^`]*`|\b[\w-]+\.(?:cjs|py|sh)\b"
                     r"|\b[A-Z][A-Z0-9]+(?:-[A-Z0-9]+)*-GATE\b|needs_operator_word|`relay\(\)`")
SKIP_HARD = re.compile(r"HARD itself|HARD is reserved|HARD label|\b[Nn]ot HARD\b")   # lines ABOUT the word
OTHER_REPO = re.compile(r"\b[\w-]+-suite:|\bagent-brain:")


def vocab(root: Path) -> dict:
    """The instance's own words (optional .claude/rules/memory-lint.json); none without it."""
    notes = []
    d = json_file.load(root / ".claude/rules/memory-lint.json", {}, notes=notes)
    for n in notes:
        print(f"memory-lint: {n}", file=sys.stderr)

    def rx(key, fmt="{}"):
        words = d.get(key) or []
        return re.compile(fmt.format("|".join(map(re.escape, words)))) if words else None
    return {"carrier": rx("carrier_words"), "skip": rx("skip_words"), "not_yet": rx("not_yet_words"),
            "foreign": rx("foreign_repos", r"\b(?:{}):")}


def dead_paths(text: str, root: Path, v: dict) -> list:
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        if v["not_yet"] and v["not_yet"].search(line):
            continue
        for m in REPO_PATH.finditer(line):
            path = m.group(1).rstrip("/.,;)")
            if PLACEHOLDER.search(path):
                continue
            before = line[max(0, m.start() - 80):m.start()]
            if OTHER_REPO.search(before) or (v["foreign"] and v["foreign"].search(before)):
                continue   # a path in another repo, named just before it
            if not ((root / path).exists() or (root / "core" / path).exists()):
                out.append((n, path))
    return out


def hard_weight(text: str, v: dict) -> list:
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        if not BINDING.search(line) or SKIP_HARD.search(line) or (v["skip"] and v["skip"].search(line)):
            continue
        if CARRIER.search(line) or (v["carrier"] and v["carrier"].search(line)):
            continue
        out.append((n, line.strip()[:140]))
    return out


def frontmatter(text: str) -> dict | None:
    """Minimal YAML frontmatter parser — only what our schema needs.
    Deliberately NO yaml import: the script should run without pip (like the rest)."""
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    if end == -1:
        return None
    out: dict = {}
    section = None
    for raw in text[3:end].splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indented = raw[:1].isspace()
        line = raw.strip()
        if ":" not in line:
            continue
        k, _, v = line.partition(":")
        k, v = k.strip(), v.strip().strip('"').strip("'")
        if indented and section:
            out.setdefault(section, {})[k] = v
        elif v == "":
            section = k
            out.setdefault(k, {})
        else:
            section = None
            out[k] = v
    return out


def rule_home(name: str, fm: dict, root: Path) -> dict | None:
    """Finding for a binding memory whose rule has no home in a rule file, else None.
    A topic index (`index-<topic>.md`) lists binding memories; it binds nothing itself."""
    if name.startswith("index-") or not BINDING.search(fm.get("description") or ""):
        return None
    meta = fm.get("metadata") if isinstance(fm.get("metadata"), dict) else {}
    home = meta.get("home") or ""
    path, sep, anchor = (s.strip() for s in home.partition("::"))
    if not (path and sep and anchor):
        return {"file": name, "issue": "binding memory names no rule home",
                "fix": "metadata.home: <rule file> :: <phrase that file holds> — or drop HARD"}
    target = root / path
    if not target.is_file():
        return {"file": name, "issue": "rule home file missing", "home": path}
    if anchor.lower() not in target.read_text(encoding="utf-8", errors="replace").lower():
        return {"file": name, "issue": "rule home does not hold the anchor", "home": path, "anchor": anchor}
    return None


def lint(mem: Path, snap: Path | None, root: Path = _INSTANCE) -> dict:
    f: dict[str, list] = {k: [] for k in (
        "index_drift", "frontmatter", "name_mismatch",
        "dead_links", "limits", "snapshot_drift", "rule_home", "dead_paths", "hard_weight")}

    index_path = mem / INDEX
    if not index_path.is_file():
        f["index_drift"].append({"issue": "MEMORY.md missing", "path": str(index_path)})
        return {"findings": f, "counts": {k: len(v) for k, v in f.items()}, "scanned": 0}

    index_text = index_path.read_text(encoding="utf-8", errors="replace")
    files = sorted(p for p in mem.glob("*.md") if p.name != INDEX)
    stems = {p.stem for p in files}

    # 1. index drift — both directions
    linked = {Path(m).stem for m in INDEX_LINK.findall(index_text)}
    # Sub-indexes: `index-<topic>.md` linked from MEMORY.md is itself an index. Its
    # entries count as indexed, its entry lines obey the same per-line limit. One level
    # only — a sub-index linking another sub-index is not followed (keeps "where is this
    # file indexed?" answerable by reading at most two files).
    sub_texts: dict[str, str] = {}
    for stem in sorted(s for s in linked if s.startswith("index-") and s in stems):
        sub_texts[stem] = (mem / f"{stem}.md").read_text(encoding="utf-8", errors="replace")
        linked |= {Path(m).stem for m in INDEX_LINK.findall(sub_texts[stem])}
    for miss in sorted(linked - stems):
        f["index_drift"].append({"issue": "index points to a missing file", "target": miss})
    for miss in sorted(stems - linked):
        f["index_drift"].append({"issue": "file not in the index", "file": miss + ".md"})

    # 5. limits (harness-enforced -> exceeding them means a silent loss)
    n_lines = len(index_text.splitlines())
    n_bytes = len(index_text.encode("utf-8"))
    if n_lines > MAX_LINES:
        f["limits"].append({"issue": "MEMORY.md too long", "lines": n_lines, "max": MAX_LINES})
    if n_bytes > MAX_BYTES:
        f["limits"].append({"issue": "MEMORY.md too large", "bytes": n_bytes, "max": MAX_BYTES})
    # index entries individually: one overlong line eats the budget of all the others
    # (sub-indexes included — they are read whole when their topic is opened)
    for src, text_ in [(INDEX, index_text)] + [(s + ".md", t) for s, t in sub_texts.items()]:
        for i, raw in enumerate(text_.splitlines(), 1):
            # a bold sub-index entry ("- **Topic** — …") is an entry too (an instance, 2026-11-16: 529 chars unseen)
            if raw.startswith(("- [", "- **")) and len(raw) > MAX_INDEX_LINE:
                f["limits"].append({"issue": "index entry too long", "index": src, "line": i,
                                    "chars": len(raw), "max": MAX_INDEX_LINE,
                                    "entry": raw[:60] + "…"})

    # 8. + 9. the always-loaded text: index entries and the instance's rule files
    v = vocab(root)
    loaded = [(INDEX, index_text)] + [(s + ".md", t) for s, t in sub_texts.items()]
    loaded += [(rp.relative_to(root).as_posix(), rp.read_text(encoding="utf-8", errors="replace"))
               for rp in sorted((root / ".claude/rules").rglob("*.md"))]
    for src, text_ in loaded:
        for n, path in dead_paths(text_, root, v):
            f["dead_paths"].append({"file": src, "line": n, "path": path})
        for n, line in hard_weight(text_, v):
            f["hard_weight"].append({"file": src, "line": n, "text": line})

    for p in files:
        text = p.read_text(encoding="utf-8", errors="replace")
        fm = frontmatter(text)
        # 2. frontmatter against OUR schema
        if fm is None:
            f["frontmatter"].append({"file": p.name, "issue": "no frontmatter"})
        else:
            for req in ("name", "description"):
                if not fm.get(req):
                    f["frontmatter"].append({"file": p.name, "issue": f"'{req}' missing/empty"})
            meta = fm.get("metadata")
            t = meta.get("type") if isinstance(meta, dict) else None
            if not t:
                f["frontmatter"].append({"file": p.name, "issue": "metadata.type missing"})
            elif t not in VALID_TYPES:
                f["frontmatter"].append({"file": p.name, "issue": f"metadata.type '{t}' invalid",
                                         "allowed": sorted(VALID_TYPES)})
            # 3. name == filename
            if fm.get("name") and fm["name"] != p.stem:
                f["name_mismatch"].append({"file": p.name, "frontmatter_name": fm["name"]})
            # 7. a binding memory names its rule home
            hit = rule_home(p.name, fm, root)
            if hit:
                f["rule_home"].append(hit)
        # 4. dead wikilinks
        body = text.split("\n---", 1)[-1] if fm is not None else text
        for target in WIKILINK.findall(body):
            t = target.strip()
            if t and t not in stems:
                f["dead_links"].append({"file": p.name, "target": t})

    # 6. snapshot drift — our double structure (auto-memory + repo snapshot)
    # NOTE: the MANIFEST is the truth about WHAT gets mirrored — not the mere
    # presence of a .md. The snapshot legitimately carries its own files
    # (README.md explains the snapshot itself). The first run 2026-08-02 flagged
    # exactly those as false drift; the instrument was sharpened instead of
    # trusting the finding.
    skipped = False
    if snap and snap.is_dir():
        # memory-sync.cjs (a SessionStart hook, same as this check) writes the manifest
        # and snapshot files without transactional guarantees. Reading them mid-write
        # produced a real false positive (2026-08-20, invariant I-7): the manifest had
        # been updated but a snapshot .md write was still in flight, "content differs"
        # fired on a file nobody actually changed. A lock file (memory-sync.cjs writes
        # it for the duration of export/import/prune) makes that window visible instead
        # of silently misread — skip the comparison rather than report a phantom drift.
        lock = snap / ".sync.lock"
        try:
            if time.time() - lock.stat().st_mtime < LOCK_STALE_S:
                skipped = True
        except FileNotFoundError:
            pass
        if not skipped:
            try:
                mirrored = set(json.loads(
                    (snap / ".sync-manifest.json").read_text(encoding="utf-8")).get("files", {}))
            except Exception:
                mirrored = {p.name for p in snap.glob("*.md")}   # no manifest -> evaluate everything
            present = {p.name for p in snap.glob("*.md")}
            snap_files = present & mirrored
            # Manifest -> file: an entry whose file is in NEITHER the snapshot nor the
            # live memory is a ghost. The intersection above drops it silently, so
            # "manifest lies" and "all in sync" printed the same "all clean" (measured
            # 2026-09-07: a deleted memory stayed in the manifest for weeks). A live file
            # missing from the snapshot is the "missing" finding below, not a ghost.
            for ghost in sorted(mirrored - present - {s + ".md" for s in stems} - {INDEX}):
                f["snapshot_drift"].append({"issue": "manifest entry without a file", "file": ghost,
                                            "fix": "memory-sync.cjs prune"})
            for miss in sorted({s + ".md" for s in stems} - snap_files):
                f["snapshot_drift"].append({"issue": "missing from the repo snapshot", "file": miss,
                                            "fix": "node core/helpers/memory-sync.cjs export"})
            for extra in sorted(snap_files - {s + ".md" for s in stems} - {INDEX}):
                f["snapshot_drift"].append({"issue": "in the snapshot, but no longer in memory",
                                            "file": extra,
                                            "fix": "memory-sync.cjs prune (after memory delete)"})
            for p in files:                       # drifted apart in content?
                sp = snap / p.name
                if sp.is_file() and sp.read_bytes() != p.read_bytes():
                    f["snapshot_drift"].append({"issue": "content differs", "file": p.name})

    return {"findings": f, "counts": {k: len(v) for k, v in f.items()}, "scanned": len(files),
            "snapshot_skipped": skipped}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--memory", type=Path, default=MEM_DEFAULT)
    ap.add_argument("--snapshot", type=Path, default=SNAP_DEFAULT)
    ap.add_argument("--root", type=Path, default=_INSTANCE,
                    help="instance root the rule-home paths are relative to")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()

    if not a.memory.is_dir():
        print(f"ERROR: memory directory not found: {a.memory}", file=sys.stderr)
        return 2

    rep = lint(a.memory, a.snapshot, a.root)
    if a.json:
        print(json.dumps(rep, indent=2, ensure_ascii=False))
    else:
        total = sum(rep["counts"].values())
        print(f"memory-lint: {rep['scanned']} file(s) checked, {total} finding(s)")
        for cat, items in rep["findings"].items():
            if not items:
                continue
            print(f"\n!! {cat} ({len(items)}):")
            for it in items[:20]:
                print("   " + json.dumps(it, ensure_ascii=False))
            if len(items) > 20:
                print(f"   ... and {len(items) - 20} more")
        if rep.get("snapshot_skipped"):
            print("(snapshot check skipped: memory-sync.cjs lock is fresh — sync in progress)")
        if total == 0:
            what = "index, frontmatter, links, limits, rule homes" if rep.get("snapshot_skipped") \
                else "index, frontmatter, links, limits, rule homes, snapshot"
            print(f"all clean ({what}).")
    return 1 if sum(rep["counts"].values()) else 0


if __name__ == "__main__":
    sys.exit(main())
