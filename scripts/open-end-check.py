#!/usr/bin/env python3
"""open-end-check.py [--root <brain>] [--days N] [--today YYYY-MM-DD] - reader of an open end's `· check:` at the start.

A closing session leaves `open end: ... · check: <reading command>` lines in docs/maintenance/session-log.md (skill
session-close, step 4); the check exits 0 when the end is DONE. This runs each one from the last N days (default 7)
with ledger-reconcile.py's allow list and runner, and prints a line per end that is done or gives no answer. An end that
still holds stays silent - the start relays it as before, now known to be current.

WHY (Windows content review of core #982, 2026-12-11): the skill said "the next session runs it" and nothing did.
Exit 0 always: a start report line, never a hold. Stdlib only.
"""
import argparse, datetime, importlib.util, os, re, shutil, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ENTRY_RX = re.compile(r"^- (\d{4}-\d{2}-\d{2})\b")
END_RX = re.compile(r"open end:\s*(.*?)\s*·\s*check:\s*(.+?)\s*$")


def ends(path, days, today):
    """Unique (what, check) pairs from entries no older than `days`."""
    out, recent = [], False
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError:
        return out
    for line in lines:
        m = ENTRY_RX.match(line)
        if m:
            try:
                recent = (today - datetime.date.fromisoformat(m.group(1))).days <= days
            except ValueError:
                recent = False
            continue
        e = END_RX.search(line)
        if recent and e and e.groups() not in out:
            out.append(e.groups())
    return out


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR", "."))
    ap.add_argument("--days", type=int, default=7)
    ap.add_argument("--today")
    # a total budget (release review 2.1.14, #982): N checks of up to 5 s each ran with no end at every start, against
    # the hook limit the start-time budget (#983) guards. Default 12 s; an end not reached is said, never dropped.
    ap.add_argument("--budget", type=float, default=12.0)
    a = ap.parse_args(argv)
    today = datetime.date.fromisoformat(a.today) if a.today else datetime.date.today()
    found = ends(os.path.join(a.root, "docs", "maintenance", "session-log.md"), a.days, today)
    if not found:
        return 0
    spec = importlib.util.spec_from_file_location("lr", os.path.join(HERE, "ledger-reconcile.py"))
    lr = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lr)
    sys.path.insert(0, HERE)
    import json_file
    # an unreadable ledgers.json is read as absent (the default list); json_file names it nowhere here - the start's
    # ledger-reconcile.py run reads the same file and says so
    allowed = (json_file.load(os.path.join(a.root, ".claude", "rules", "ledgers.json"), {}, notes=[]) or {}).get("allowed") or lr.ALLOWED
    shell = shutil.which("bash")
    t0 = time.monotonic()
    done = []
    for i, (what, chk) in enumerate(found):
        left = a.budget - (time.monotonic() - t0)
        if left <= 0:
            print(f"open end checks stopped after the {a.budget:g} s budget: {len(found) - i} end(s) not checked - say them as of their close")
            break
        if not lr.permitted(chk, allowed):
            print(f"open end not checkable (check is not a read-only allowed command): {what[:90]} - say it as of its close")
            continue
        res = lr.run_check(chk, a.root, min(5, left), shell)
        if res == "pass":
            done.append(what[:50])
        elif res != "fail":
            print(f"open end check gave no answer ({res}): {what[:90]} - say it as of its close")
    # one line for all done ends (audit-audit 2026-12-14 AA-22: 19 such lines, 2.7 KB of a start report at its cut,
    # each saying only "do not relay")
    if done:
        print("open end DONE by its check - do not relay as open: " + " | ".join(done))
    return 0


if __name__ == "__main__":
    sys.exit(main())
