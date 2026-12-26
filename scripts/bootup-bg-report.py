#!/usr/bin/env python3
"""bootup-bg-report.py - did every background session start bring its report? (helpers/session-bootup-bg.sh)

Reads that helper's record (.claude-state/bootup-bg.jsonl), its files (.claude-state/bootup-bg/<session>.*) and the session
transcripts. One line per start, then ONE summary line with the numbers the default was decided on (2026-12-26):
  built      how long the report took - the wait the old way put in front of the first message
  prompt     first message after the start, and from it to the first answer
  delivered  by the prompt hook or by the AI's own fetch; `rebuilt` = the background child was gone and fetch built it
  read       a fetched report the AI never looked at is a lost one: 2 of 67 on 2026-12-26, both marked delivered
  not delivered: the reason, read from the transcript
Exit 0 = no report was lost; 1 = one was: cut off, never read, or never delivered in a session that went on; 2 = nothing
measured.
(Until 2026-12-26 this compared each report with the newest old-way report, line kind by line kind. Dropped: with the
background as the default no new old-way start exists, and the difference to an old one is only content that changed.)

    bootup-bg-report.py [--root <brain>] [--transcripts <folder of session .jsonl>] [--json]
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import statistics
import sys
from collections import Counter
from pathlib import Path

END = "=== END BOOTUP ==="
SHORT_S = 60  # a session that ends this soon after its report was due did not go on without it


def iso(t) -> float | None:
    try:
        return dt.datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return None


def result_text(b) -> str:
    c = b.get("content")
    return c if isinstance(c, str) else "\n".join(x.get("text", "") for x in c or [] if isinstance(x, dict))


def transcript(path: Path, sid: str) -> dict | None:
    """What the transcript says about one start: first prompt, first answer, end, one-shot, fetch started, report read."""
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    r = {"prompt": None, "answer": None, "end": None, "one_shot": None, "fetch": False, "read": False}
    uses, fetch_ids, task = {}, set(), None
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        t = iso(d.get("timestamp"))
        r["end"] = t or r["end"]
        if r["one_shot"] is None and d.get("entrypoint"):
            r["one_shot"] = d["entrypoint"] in ("sdk-cli", "claude-code-github-action")
        if d.get("type") not in ("user", "assistant"):
            continue
        content = (d.get("message") or {}).get("content")
        if isinstance(content, str):
            content = [{"type": "text", "text": content}]
        for b in content or []:
            if not isinstance(b, dict):
                continue
            kind = b.get("type")
            if d["type"] == "user" and kind == "text" and r["prompt"] is None and not d.get("isMeta"):
                r["prompt"] = t
            if d["type"] == "assistant" and kind in ("text", "tool_use") and r["prompt"] and r["answer"] is None:
                r["answer"] = t
            if kind == "tool_use":
                uses[b.get("id")] = json.dumps(b.get("input"), ensure_ascii=False)
                if re.search(r"session-bootup-bg\.sh\S* fetch ", uses[b.get("id")]):
                    r["fetch"] = True
                    fetch_ids.add(b.get("id"))
            if kind == "tool_result":
                text, use = result_text(b), uses.get(b.get("tool_use_id"), "")
                if b.get("tool_use_id") in fetch_ids:
                    m = re.search(r"with ID: (\w+)", text)
                    task = m.group(1) if m else task
                # read whole, or through a filter on the fetch's output or the report file (an empty file answers < 200)
                if "=== BRAIN BOOTUP CHECK (" in text or (
                        len(text) > 200 and b.get("tool_use_id") not in fetch_ids
                        and ((task and task in use) or f"bootup-bg/{sid}.out" in use)):
                    r["read"] = True
    return r


def why_not(tr: dict | None, due: float) -> str:
    if tr is None:
        return "no transcript"
    if tr["one_shot"]:
        return "one-shot run"
    if tr["prompt"] is None:
        return "no prompt"
    if tr["end"] is not None and tr["end"] - due < SHORT_S:
        return "session ended before it" + (" (fetch was running)" if tr["fetch"] else "")
    return "LOST: the session went on without it"


def summary(rows: list[dict]) -> str:
    def stat(key: str) -> str:
        v = sorted(r[key] for r in rows if r[key] is not None)
        return f"median {round(statistics.median(v))} s, p90 {round(v[int(0.9 * (len(v) - 1))])} s, max {round(v[-1])} s" if v else "not measured"
    got = [r for r in rows if r["delivered"]]
    missing = Counter(r["why_not"] for r in rows if not r["delivered"])
    return (f"SUMMARY {len(rows)} start(s): built {stat('built_s')} | first prompt after the start {stat('prompt_s')} | "
            f"prompt to first answer {stat('answer_s')} | complete {sum(r['complete'] for r in rows)} | "
            f"delivered {len(got)} ({sum(r['by'] == 'fetch' for r in got)} by fetch, {sum(r['rebuilt'] for r in rows)} rebuilt), "
            f"never read {sum(r['read'] is False for r in got)} | not delivered {sum(missing.values())}"
            + (": " + ", ".join(f"{n} {w}" for w, n in missing.most_common()) if missing else ""))


def main(argv) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR", "."))
    ap.add_argument("--transcripts", help="folder of the session transcripts (default: ~/.claude/projects/<slug>)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    root = Path(a.root).resolve()
    tdir = Path(a.transcripts) if a.transcripts else \
        Path.home() / ".claude" / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(root))
    state = root / ".claude-state"
    starts, delivers, rebuilt = {}, {}, set()
    try:
        lines = (state / "bootup-bg.jsonl").read_text(encoding="utf-8").splitlines()
    except OSError:
        print(f"bootup-bg-report: NOT measured - no record at {state / 'bootup-bg.jsonl'}")
        return 2
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        sid = e.get("session")
        if e.get("event") == "start":
            starts.setdefault(sid, e)
        elif e.get("event") == "rebuild":
            rebuilt.add(sid)
        elif e.get("ready"):  # the first message often comes while the report is still being built (ready false)
            delivers.setdefault(sid, e)
    if not starts:
        print("bootup-bg-report: NOT measured - the record holds no background start")
        return 2
    rows = []
    for sid, s in starts.items():
        out_f, done_f = state / "bootup-bg" / f"{sid}.out", state / "bootup-bg" / f"{sid}.done"
        try:
            done = int(done_f.read_text(encoding="utf-8").strip())
        except (OSError, ValueError):
            done = None
        got = delivers.get(sid)
        # the record's own word first: the helper drops a report's files after 30 days
        complete = got["complete"] if got and "complete" in got else \
            out_f.is_file() and END in out_f.read_text(encoding="utf-8", errors="replace")
        tr = transcript(tdir / f"{sid}.jsonl", sid)
        p, ans = (tr or {}).get("prompt"), (tr or {}).get("answer")
        rows.append({"session": sid, "built_s": done - s["t"] if done else None,
                     "prompt_s": round(p - s["t"], 1) if p else None,
                     "answer_s": round(ans - p, 1) if p and ans else None,
                     "complete": complete, "delivered": bool(got), "by": (got or {}).get("by", "prompt") if got else None,
                     "rebuilt": sid in rebuilt,
                     # only a fetch leaves the reading to the AI; a prompt's hook output is in its context
                     "read": tr["read"] if got and got.get("by") == "fetch" and tr else None,
                     "why_not": None if got else why_not(tr, done or s["t"])})
    if a.json:
        print(json.dumps(rows, indent=1))
    else:
        for r in rows:
            print(f"{r['session'][:8]}: built in {r['built_s']} s, first prompt after {r['prompt_s']} s, answered in {r['answer_s']} s, "
                  f"complete {r['complete']}, "
                  + (f"delivered by {r['by']}{' after a rebuild' if r['rebuilt'] else ''}{', NEVER READ' if r['read'] is False else ''}"
                     if r["delivered"] else f"not delivered - {r['why_not']}"))
        print(summary(rows))
    lost = [r for r in rows if r["read"] is False or (r["delivered"] and not r["complete"]) or (r["why_not"] or "").startswith("LOST")]
    return 1 if lost else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
