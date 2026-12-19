#!/usr/bin/env python3
"""bootup-bg-report.py - the measurement of the local test alpha helpers/session-bootup-bg.sh, per start.

Reads the alpha's record (.claude-state/bootup-bg.jsonl), the finished reports (.claude-state/bootup-bg/<session>.out)
and the session transcripts, and prints one line per background start:
  (a) time: start mark -> the first question window (the first AskUserQuestion of the session), the first prompt ->
      that question, and how long the report took in the background - the wait the old way put in front of the first
      input (session-bootup.sh ran in the SessionStart hook, which holds the input until it ends)
  (b) report: complete (its end marker), and against the old way - every line kind of the newest old-way start report
      in the transcripts' saved hook outputs that the background report lacks, and the other way round. A line kind is
      the line with digits, times and paths blanked, so a changed count is no difference, a missing check is.
Exit 0 = every measured start has (b) complete and no missing kind; 1 = a start failed one of them; 2 = nothing measured.

    bootup-bg-report.py [--root <brain>] [--transcripts <folder of session .jsonl>] [--json]
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
from pathlib import Path

END = "=== END BOOTUP ==="


def kinds(text: str) -> set[str]:
    out = set()
    for line in text.splitlines():
        s = line.strip()
        if not s or s.startswith(("<", "-> Claude")):
            continue
        s = re.sub(r"(?:/|[A-Za-z]:\\)[^\s,;)]*", "<path>", s)
        s = re.sub(r"\d+", "#", s)
        out.add(" ".join(s.split()[:4]))
    return out


def iso(t: str) -> float | None:
    try:
        return dt.datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return None


def transcript_times(path: Path) -> tuple[float | None, float | None]:
    """(first operator prompt, first AskUserQuestion) as epoch seconds."""
    prompt = question = None
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None, None
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        msg = d.get("message") or {}
        t = iso(d.get("timestamp", ""))
        if prompt is None and d.get("type") == "user" and isinstance(msg.get("content"), str) and t:
            prompt = t
        if question is None and d.get("type") == "assistant" and t:
            for b in msg.get("content") or []:
                if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion":
                    question = t
                    break
        if prompt and question:
            break
    return prompt, question


def old_way_report(transcripts: Path, exclude: set[str]) -> str:
    """The newest SessionStart output of a session that did not run the alpha: a saved hook output file, or inline."""
    best, best_t = "", 0.0
    for f in transcripts.glob("*/tool-results/hook-*.txt"):
        if f.parent.parent.name in exclude:
            continue
        try:
            txt = f.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if "BRAIN BOOTUP CHECK" in txt and f.stat().st_mtime > best_t:
            best, best_t = txt, f.stat().st_mtime
    return best


def main(argv) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR", "."))
    ap.add_argument("--transcripts", help="folder of the session transcripts (default: ~/.claude/projects/<slug>)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    root = Path(a.root).resolve()
    tdir = Path(a.transcripts) if a.transcripts else \
        Path.home() / ".claude" / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(root))
    rec = root / ".claude-state" / "bootup-bg.jsonl"
    starts, delivers = {}, {}
    try:
        for line in rec.read_text(encoding="utf-8").splitlines():
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("event") == "start":
                starts.setdefault(e.get("session"), e)
            # the first prompt often comes while the report is still building (ready false, the hook
            # says "comes with the next message"); the delivery that counts is the first ready one
            # (2026-12-07: 5 of 5 real starts read "delivered False" although each report arrived)
            elif not (delivers.get(e.get("session")) or {}).get("ready"):
                delivers[e.get("session")] = e
    except OSError:
        print(f"bootup-bg-report: NOT measured - no record at {rec}")
        return 2
    if not starts:
        print("bootup-bg-report: NOT measured - the record holds no background start")
        return 2
    old = old_way_report(tdir, set(starts))
    old_kinds = kinds(old) if old else set()
    rows, bad = [], 0
    for sid, s in starts.items():
        out_f = root / ".claude-state" / "bootup-bg" / f"{sid}.out"
        done_f = root / ".claude-state" / "bootup-bg" / f"{sid}.done"
        out = out_f.read_text(encoding="utf-8", errors="replace") if out_f.is_file() else ""
        built = None
        if done_f.is_file():
            try:
                built = int(done_f.read_text(encoding="utf-8").strip()) - int(s["t"])
            except (ValueError, KeyError):
                built = None
        prompt, question = transcript_times(tdir / f"{sid}.jsonl")
        complete = END in out
        missing = sorted(old_kinds - kinds(out)) if old and out else []
        extra = sorted(kinds(out) - old_kinds) if old and out else []
        row = {"session": sid, "start_to_question_s": round(question - s["t"], 1) if question else None,
               "prompt_to_question_s": round(question - prompt, 1) if question and prompt else None,
               "report_built_s": built, "delivered": bool((delivers.get(sid) or {}).get("ready")),
               "complete": complete, "missing_vs_old": missing, "new_vs_old": extra, "old_way_found": bool(old)}
        bad += (not complete) or bool(missing)
        rows.append(row)
    if a.json:
        print(json.dumps(rows, indent=1))
    else:
        for r in rows:
            print(f"{r['session'][:8]}: start->question {r['start_to_question_s']} s, prompt->question "
                  f"{r['prompt_to_question_s']} s, report built in {r['report_built_s']} s (the old way's wait), "
                  f"delivered {r['delivered']}, complete {r['complete']}, "
                  + (f"missing vs old: {len(r['missing_vs_old'])} {r['missing_vs_old'][:5]}" if r["old_way_found"]
                     else "old way: NOT found - (b) not measured"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
