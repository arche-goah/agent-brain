#!/usr/bin/env python3
"""ledger-one-exit — migrate a brain's ledgers to one current `exit:` line per open entry; older exits become `was-exit:`.

The convention (operator decision 2026-11-06, CONVENTIONS via skill backlog-catch-up step 4) and its lint
(`ledger-reconcile.py`, finding `multi_exit`) name entries with more than one current exit; this script is the one-time
migration. Measured on the macOS instance the same day: 84 of 282 open entries carried 2-10 `exit:` lines (178 lines in
86 entries renamed); after the migration the pinned reader classified exactly like the fixed one.

The newest exit by date stays `exit:` (same date: the later line in the text); every other exit line of the entry is
renamed to `was-exit:` - text, order and indentation unchanged, so the history stays readable and no reader counts it.
Ticked entries are left as they are. Ledgers come from the brain's `.claude/rules/ledgers.json`.

    python3 core/scripts/ledger-one-exit.py [--root <brain>] [--write | --staged]

`--staged` is the pre-commit step (helpers/git-hooks/pre-commit): it judges only the registered ledgers the commit
stages, by their STAGED content, and never writes. Measured 2026-11-08 on the macOS instance: three entries with two
`exit:` lines went through three path commits on one ledger, because only ledger-reconcile.py (session start) knew the
convention; the operator the same day, translated: "exit vs was-exit apparently needs a mechanical safeguard".

`--staged` also asks for the `open:` line: a commit that adds a dated state line to an open entry and leaves the entry's older
`open: ...` line as it is, is held until that line is rewritten (what is done goes out of it) or says by a date in front of its colon that it
still holds (`open 2027-01-31: ...`, good for every state of that day; Windows review of #1361: 11 of 12 held lines were still true). Measured 2027-01-01 on the
macOS instance: an entry said "open: first session in a fresh brain" and, four lines further down, that the operator had
done it; the agent read the first line and asked the operator for it again. Only an entry this commit touches is judged.
Words of another language: `open_line_patterns` in ledgers.json (regular expressions for the word in front of the colon).

Default is a preview. Exit 0 = nothing to change (or written), 1 = the preview found entries to change, 2 = no registry.
"""
import argparse
import json
import re
import shlex
import subprocess
import sys
from pathlib import Path

EXIT = re.compile(r"^([\s>*-]*`?)exit:(\s*`?[\w-]+(?:\s+(\d{4}-\d{2}-\d{2}))?)")
# A prose line wrapped so that it starts with the field name in a code span ("  `exit: ask-operator` went through ...") is no
# field: in the field's code-span form the span runs to the end of the line. Measured 2026-11-08 on the macOS instance:
# two such prose lines were read as exits (one counted as a second exit, one as an unknown exit kind).
PROSE_SPAN = re.compile(r"^[\s>*-]*`exit:[^`\n]*`\s*\S")


def exit_match(line):
    return None if PROSE_SPAN.match(line) else EXIT.match(line)
ENTRY = re.compile(r"^- \[[ xX]\] ")


def entries(lines):
    """(start, end) line ranges of open `- [ ]` entries."""
    i = 0
    while i < len(lines):
        if lines[i].startswith("- [ ]"):
            j = i + 1
            while j < len(lines) and not ENTRY.match(lines[j]) and not lines[j].startswith("#"):
                j += 1
            yield i, j
            i = j
        else:
            i += 1


def migrate(lines):
    """Rewrite in place; return (entries changed, lines renamed)."""
    n_entries = n_lines = 0
    for a, b in entries(lines):
        ex = [(k, m.group(3) or "") for k in range(a, b) for m in [exit_match(lines[k])] if m]
        if len(ex) < 2:
            continue
        keep = max(enumerate(ex), key=lambda ie: (ie[1][1], ie[0]))[1][0]
        for k, _ in ex:
            if k != keep:
                lines[k] = EXIT.sub(lambda m: m.group(1) + "was-exit:" + m.group(2), lines[k], count=1)
                n_lines += 1
        n_entries += 1
    return n_entries, n_lines


DATE = re.compile(r"\b20\d\d-\d\d-\d\d\b")
FIELD = re.compile(r"^\s+[*_`]*(?:was-)?(?:exit|id|check|goal|plan|class|origin|waiting|register|carrier)\b")


def open_line(words):
    return re.compile(r"^\s+[*_]*(?:" + "|".join(words) + r")\b[^:\n]{0,40}:", re.I)


def added_lines(root, rel):
    """Line numbers (1-based, new side) the staged diff of `rel` adds."""
    r = subprocess.run(["git", "-C", str(root), "diff", "--cached", "-U0", "--", rel], capture_output=True, text=True, encoding="utf-8")
    out = set()
    for m in re.finditer(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", r.stdout, re.M):
        out.update(range(int(m.group(1)), int(m.group(1)) + int(m.group(2) or 1)))
    return out


def stale_open(lines, added, rx):
    """[(line of the open line, its text)]: the entry got a dated state line in this commit, its open line stayed as it was and
    carries no date of its own from that day or later - such a date says it still holds."""
    out = []
    for a, b in entries(lines):
        if a + 1 in added:   # the entry itself is new or reworded
            continue
        opens = [k for k in range(a + 1, b) if rx.match(lines[k])]
        if not opens or any(k + 1 in added for k in opens):
            continue
        new = [DATE.search(lines[k][:60]).group(0) for k in range(a + 1, b)
               if k + 1 in added and DATE.search(lines[k][:60]) and not FIELD.match(lines[k])]
        if new:
            said = {k: DATE.search(rx.match(lines[k]).group(0)) for k in opens}
            out += [(k + 1, lines[k].strip()[:100]) for k in opens if not said[k] or said[k].group(0) < max(new)]
    return out


def known_exits():
    """The exit kinds the aggregator reads - its own set (open-items.py EXITS), never a second list here. None if unreadable."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("open_items", Path(__file__).resolve().parent / "open-items.py")
    try:
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return set(mod.EXITS)
    except Exception:  # noqa: BLE001 - a broken aggregator must not block every commit; the exit-kind check then stays off
        return None


def unknown_kinds(lines, kinds):
    """[(line number, kind)] of open entries whose current exit kind the aggregator does not know."""
    out = []
    for a, b in entries(lines):
        for k in range(a, b):
            m = exit_match(lines[k])
            if m:
                kind = m.group(2).strip().strip("`").split()[0]
                if kind not in kinds:
                    out.append((k + 1, kind))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=".", help="the brain's root (default: the current directory)")
    ap.add_argument("--write", action="store_true", help="rewrite the ledgers (default: preview)")
    ap.add_argument("--staged", action="store_true",
                    help="pre-commit mode: judge only the registered ledgers this commit stages, by their staged content")
    a = ap.parse_args(argv)
    if a.staged and a.write:
        ap.error("--staged judges the index; it never writes")
    root = Path(a.root).resolve()
    reg = root / ".claude" / "rules" / "ledgers.json"
    try:
        registry = json.loads(reg.read_text(encoding="utf-8"))
        ledgers = registry.get("ledgers") or []
    except (OSError, ValueError) as e:
        print(f"ledger-one-exit: cannot read {reg.as_posix()}: {e}", file=sys.stderr)
        return 2
    staged = None
    if a.staged:
        r = subprocess.run(["git", "-C", str(root), "diff", "--cached", "--name-only", "--diff-filter=ACMR"],
                           capture_output=True, text=True, encoding="utf-8")
        staged = set(r.stdout.splitlines()) if r.returncode == 0 else set()
    total_entries = total_lines = 0
    kinds = known_exits() if a.staged else None
    if a.staged and kinds is None:
        print("ledger-one-exit: exit-kind check off: open-items.py unreadable", file=sys.stderr)
    bad_kinds, stale = [], []
    try:
        rx = open_line([r"(?:still )?open"] + list(registry.get("open_line_patterns") or []))
    except (re.error, TypeError) as e:
        print(f"ledger-one-exit: open_line_patterns unreadable ({e}), the built-in word alone counts", file=sys.stderr)
        rx = open_line([r"(?:still )?open"])
    for rel in ledgers:
        p = root / rel
        if staged is not None:
            if rel not in staged:
                continue
            r = subprocess.run(["git", "-C", str(root), "show", f":{rel}"], capture_output=True, text=True, encoding="utf-8")
            if r.returncode != 0:
                continue
            lines = r.stdout.split("\n")
        elif not p.is_file():
            continue
        else:
            lines = p.read_text(encoding="utf-8").split("\n")
        if kinds:
            # Measured 2026-11-08 (macOS instance): `exit: ask-operator` went through a commit; only the session-start
            # aggregator said "unknown exit" a session later.
            bad_kinds += [(rel, n, k) for n, k in unknown_kinds(lines, kinds)]
        if a.staged:
            stale += [(rel, n, t) for n, t in stale_open(lines, added_lines(root, rel), rx)]
        n_entries, n_lines = migrate(lines)
        if n_lines:
            total_entries += n_entries
            total_lines += n_lines
            print(f"{rel}: {n_lines} exit line(s) in {n_entries} entr(y/ies) -> was-exit:")
            if a.write:
                # newline="\n": the lines were split on \n, so a CRLF file keeps its \r and an LF file stays LF -
                # Windows text mode would otherwise turn every \n into \r\n (docs/os-traps.md OS-2).
                with open(p, "w", encoding="utf-8", newline="\n") as f:
                    f.write("\n".join(lines))
    print(f"ledger-one-exit: {total_entries} entr(y/ies), {total_lines} line(s) {'rewritten' if a.write else 'to rewrite'}")
    if a.staged and total_lines:
        # quoted: a Windows profile with a space broke the command handed out (Windows review 2026-11-12, OS-19 note)
        print("An open entry carries ONE current exit: line; older ones are was-exit: (convention 2026-11-06). Fix and stage again:\n"
              f"  python3 {shlex.quote(Path(__file__).resolve().as_posix())} --root {shlex.quote(root.as_posix())} --write")
    for rel, n, k in bad_kinds:
        print(f"{rel}:{n}: unknown exit kind '{k}' - write one of {', '.join(sorted(kinds))} (skill backlog-catch-up)")
    for rel, n, t in stale:
        print(f"{rel}:{n}: the entry got a newer state, its open line stayed: \"{t}\" - rewrite it to what is open NOW, or, if it still holds as it stands, put the day in front of its colon (open 2027-01-31: ...), and stage again")
    if bad_kinds or stale:
        return 1
    return 0 if (a.write or not total_lines) else 1


if __name__ == "__main__":
    sys.exit(main())
