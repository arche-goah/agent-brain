#!/usr/bin/env python3
"""Hook run-time trend for the session start: ONE line when the median hook run grew over the last 14 days.

WHY (audit-audit 2026-12-14, AA-29): hooks that run in parallel before every tool call cost 3.8 h of waiting in 14
days, and the median per call had grown 21 % (289 -> 351 ms) - found only by a transcript scan nobody runs at a start.
`hooks/hook-timing.cjs` already records every hook run (start/end, ms) under `.claude-state/hook-timing/`, but that
log rotates after 5 MB, so it holds hours, not 14 days. This script reads it at the session start, keeps one summary
per day (`daily.json`: runs and median ms of the ended runs), and compares the last 7 days with the 7 before.

  hook-runtime-trend.py [--root DIR] [--today YYYY-MM-DD] [--pct 20] [--min-runs 50]

Silent (no output, exit 0) when the trend is flat, a window has no day with --min-runs ended runs, or no log exists:
a trend needs 8+ days of starts before it can speak. The measure is the median of ended hook runs of ALL hooks that
load `operator-lead.cjs` (the audit's per-call wall time is the max over parallel hooks, which the log does not tie
together) - a proxy that moves with it; the per-hook table: `node core/hooks/hook-timing.cjs --report`.
A record, never a gate: always exit 0.
"""
import argparse
import datetime
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import json_file  # noqa: E402 - the one JSON reader

KEEP_DAYS = 60
MIN_ABS_MS = 20   # a 25 % growth of a 40 ms median is noise


def day_summary(log_dir):
    """{day: {n, med}} over the ended runs in timing.1.jsonl + timing.jsonl."""
    by = {}
    for name in ("timing.1.jsonl", "timing.jsonl"):
        try:
            text = (log_dir / name).read_text(encoding="utf-8", errors="replace")
        except OSError:  # CHECK-OK: no log file = no runs counted; the trend then stays silent
            continue
        for ln in text.splitlines():
            if '"ev":"end"' not in ln:
                continue
            try:
                r = json.loads(ln)
            except ValueError:  # CHECK-OK: a torn last line is skipped, not counted
                continue
            ms = r.get("ms") if isinstance(r, dict) else None
            if isinstance(ms, (int, float)) and isinstance(r.get("t"), str):
                by.setdefault(r["t"][:10], []).append(ms)
    return {d: {"n": len(v), "med": statistics.median(v)} for d, v in by.items()}


def merge(stored, fresh):
    """A rotated log holds less of an old day than it did: the larger run count wins."""
    out = {d: v for d, v in stored.items() if isinstance(v, dict) and isinstance(v.get("n"), int)}
    for d, v in fresh.items():
        if d not in out or v["n"] >= out[d]["n"]:
            out[d] = v
    keep = sorted(out)[-KEEP_DAYS:]
    return {d: out[d] for d in keep}


def trend(days, today, pct, min_runs):
    """(old_med, new_med, old_runs, new_runs) or None. Recent = the 7 days up to today, old = the 7 before."""
    def window(lo, hi):
        sel = [v for d, v in days.items()
               if lo <= (today - datetime.date.fromisoformat(d)).days < hi and v["n"] >= min_runs]
        return (statistics.median(v["med"] for v in sel), sum(v["n"] for v in sel)) if sel else None
    new, old = window(0, 7), window(7, 14)
    if not new or not old:
        return None
    if new[0] >= old[0] * (1 + pct / 100) and new[0] - old[0] >= MIN_ABS_MS:
        return old[0], new[0], old[1], new[1]
    return None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=".")
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    ap.add_argument("--pct", type=float, default=20)
    ap.add_argument("--min-runs", type=int, default=50)
    a = ap.parse_args(argv)
    log_dir = Path(a.root) / ".claude-state" / "hook-timing"
    if not log_dir.is_dir():
        return 0
    daily = log_dir / "daily.json"
    stored = json_file.load(daily, missing={}, notes=[])
    days = merge(stored if isinstance(stored, dict) else {}, day_summary(log_dir))
    try:
        with open(daily, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(days, sort_keys=True))
    except OSError:  # CHECK-OK: the summary is a speed-up of the next start, never a reason to fail
        pass
    t = trend(days, datetime.date.fromisoformat(a.today), a.pct, a.min_runs)
    if t:
        print(f"hook run time: median per hook run {t[0]:.0f} -> {t[1]:.0f} ms (+{(t[1] / t[0] - 1) * 100:.0f} %), "
              f"last 7 days ({t[3]} runs) against the 7 before ({t[2]} runs) - per hook: "
              f"node core/hooks/hook-timing.cjs --report")
    return 0


if __name__ == "__main__":
    sys.exit(main())
