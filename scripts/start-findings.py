#!/usr/bin/env python3
"""start-findings.py — the session start's own findings as tracked entries (writer level).

WHY (operator order 2026-11-12, translated, question tool "Yes, like this"): the session-start findings move to the
writer level so the operator is not flooded and nothing is lost — each finding gets a stable id, an owner and a
counter in a file; the first reply shows ONE count line plus at most three items that need the operator; a finding
that keeps coming back goes loudly to the operator after n sessions. Before (agent-brain #502) every top-level `!!`
line reached the first reply, counted and "handled" in words only: a finding said handled but back at the next start
looked new.

State: <brain>/.claude-state/start-findings.json (instance state, never committed). Per finding:
  id             8 hex of the line with dates, shas and numbers normalised — the same finding keeps its id when
                 a count or an age in it changes; a line ending in a list (`…: a, b`) is keyed by its head
  text, detail   the latest line (without `!!`) and its indented sub-lines
  first_seen, last_seen, sessions_seen (one per distinct session id that saw it, information),
  days_seen, last_day (one per distinct local date that saw it)
  owner          "ai", or "operator" when the line matches an operator pattern (built-ins below, plus the
                 instance's `operator_patterns` in .claude/rules/start-findings.json)
  kind, ends     "state" when the line matches a state pattern (start-findings-kinds.json next to this script, plus
                 the instance's `state_patterns`), else "defect"; a state carries the action that ends it
  source         the hook that printed it ("bootup" for core/helpers/session-bootup.sh; `--source` of `record`/`wrap`)
  handled_at, handled_by, handled_how, handled_session, handled_evidence   set by `handled`; cleared (and `reopened`
                 counted) when the finding is back at a later session start — a fix that did not hold is not a fix.
                 Back after a handled WITH evidence: `failed_fixes` += 1 and `failed` keeps the evidence that failed
  closed_at      set when a session start no longer prints it (by its own source); cleared if it returns
Loud = days_seen >= loud_after_days (data, default 3), a defect, and not handled.

WHY kinds, evidence and open items (operator order 2026-12-08, translated: "reporting duties of the session start must
not only be reported and left; every reporting duty belongs to the open points; they must not drown or wander from
session to session; a red self-test is a need to act, not to report"). Measured on the macOS instance the same day: a
self-test finding back 19 times after "handled", a deadline 18 times, both handled in prose each time; a state (a second
session, a deadline within 7 days) can never be handled at all, so marking it fed the counter without meaning anything.
Now: a state is shown with its age and what ends it, never handled; a defect is handled only with evidence a machine can
read again (`--evidence commit:|pr:|register:|check:`); a defect still printed after such a claim is a FAILED fix
(failed_fixes); a defect seen on `open_item_after_days` days (default 3) or with a failed fix becomes an OPEN ITEM of
core/scripts/open-items.py, so helpers/open-items-gate.cjs holds the first reply for it like for any own item; from two
failed fixes on, `handled` needs a root-cause entry (`register:<id>`).

Usage:
  start-findings.py record [--root R] [--hook-input JSON] [--full] [--source NAME]   a hook's output on stdin; with a
                     session id it writes the state and prints the body with the tracked `!!` lines replaced by the brief
                     view; a hand run (no session id), --full or BOOTUP_FULL_FINDINGS=1 print the body unchanged and a hand
                     run writes nothing
  start-findings.py wrap --source NAME [--root R] -- <command ...>   the ONE entrance for any further SessionStart hook
                     (core or instance): runs the command with the hook's stdin, then records its output like `record`
                     and prints it (a failed command's output and exit code pass through unchanged)
  start-findings.py list [--root R] [--owner ai|operator] [--all]   every open finding in full (--all: closed ones too)
  start-findings.py handled <id> --evidence commit:<sha>|pr:<owner/repo#n>|register:<id>|check:<read-only command>
                     [--evidence ...] [--how "<text>"] [--by ai|operator] [--root R]   refused for a state, and for a
                     defect without evidence; a check must pass now (ledger-reconcile's read-only allow list)
  start-findings.py --brief | brief [--root R]                       the brief view of the current state
Stdlib only; python3 or python. Exit 0 except on a usage error or an unknown id.
"""
import argparse
import hashlib
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

try:  # OS-9: the bootup and open-items-gate.cjs parse this output
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8", newline="\n")  # error lines carry an em dash; cp1252 CI run, 2026-11-12
    sys.stdin.reconfigure(encoding="utf-8")
except Exception:
    pass

# Loud counts DAYS, not sessions: several sessions start on one day, and a session counter made 17 items a start loud
# in the 2026-11-12 replay - the flood the order forbids.
LOUD_AFTER_DAYS = 3
BRIEF_MAX = 3
# A line that names the operator's move. English built-ins; an instance adds its language as data.
OPERATOR = [r"\bask the operator\b", r"\bthe operator'?s (edit|word|call|decision)\b", r"\bneeds? the operator\b"]
# Lines session-audit.py reads back from the transcript as proof of a finished or broken start: printed as they are.
# Lines kept in full beside the brief view: a start that broke off - the bootup's own, or a wrapped hook's command
# that failed (its findings never came, so the count alone would say nothing).
KEEP = re.compile(r"^!! (session-bootup aborted early|session start took|[\w.-]+: the hook command failed)")
FINDING = re.compile(r"^!!\s")
OWN_BLOCK = re.compile(r"^!! open for us:")


def norm(line):
    """The line with every moving part replaced: same finding, same id, whatever count or age it prints today."""
    s = re.sub(r"^!!\s*", "", line.strip())
    s = re.sub(r"\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?Z?)?", "<date>", s)
    s = re.sub(r"\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b", "<sha>", s)
    s = re.sub(r"\d+(?:[.,]\d+)?", "<n>", s)
    return re.sub(r"\s+", " ", s).strip().lower()


def key_text(line):
    """What the id is made of. A line whose part after its LAST ": " is a list (holds "," or " | ", or is one
    item without a space) is keyed by its head only: `ledger: 2 open entries …: a, b` and `…: a, c` are one finding
    whose list changed (replay 2026-11-12: one such line split into 21 variants). The list stays in the stored text."""
    s = re.sub(r"^!!\s*", "", line.strip())
    i = s.rfind(": ")
    if i > 0:
        tail = s[i + 2:].strip()
        if tail and ("," in tail or " | " in tail or not re.search(r"\s", tail)):
            s = s[:i]
    return norm(s)


def fid(line):
    return hashlib.sha1(key_text(line).encode("utf-8")).hexdigest()[:8]


def load(p):
    try:
        with open(p, encoding="utf-8") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def config(root):
    d = load(root / ".claude" / "rules" / "start-findings.json")
    pats = list(OPERATOR)
    for s in d.get("operator_patterns") or []:
        try:
            re.compile(s)
            pats.append(s)
        except re.error:
            pass
    try:
        loud = max(1, int(d.get("loud_after_days", LOUD_AFTER_DAYS)))
    except (TypeError, ValueError):
        loud = LOUD_AFTER_DAYS
    return re.compile("|".join(pats), re.I), loud


OPEN_ITEM_AFTER_DAYS = 3
KINDS_FILE = Path(__file__).resolve().parent / "start-findings-kinds.json"


def kinds(root):
    """(state patterns [(regex, ends)], open_item_after_days): the core's patterns, then the instance's
    `state_patterns` ([{"match": regex, "ends": "<the action that ends the state>"}]) in its start-findings.json.
    A pattern that does not compile is skipped; no file means no states (every finding is a defect - the safe side)."""
    out = []
    for src in (load(KINDS_FILE), load(root / ".claude" / "rules" / "start-findings.json")):
        for p in src.get("state_patterns") or []:
            if not isinstance(p, dict) or not p.get("match"):
                continue
            try:
                out.append((re.compile(p["match"], re.I), str(p.get("ends") or "")))
            except re.error:
                pass
    d = load(root / ".claude" / "rules" / "start-findings.json")
    try:
        after = max(1, int(d.get("open_item_after_days", OPEN_ITEM_AFTER_DAYS)))
    except (TypeError, ValueError):
        after = OPEN_ITEM_AFTER_DAYS
    return out, after


def kind_of(text, states):
    for rx, ends in states:
        if rx.search(text):
            return "state", ends
    return "defect", ""


def escalated(st, after, current=None, states=None):
    """The defects that are open items: seen on `after` days or more, or with a failed fix; neither closed nor carried
    by a handled claim that the next start has not judged yet. With `states` the kind is judged from the text now, so
    an entry an older script wrote (no kind yet) is never taken for a defect when it is a state."""
    out = []
    for e in st.get("findings", {}).values():
        kind = kind_of(e.get("text", ""), states)[0] if states is not None else e.get("kind")
        if e.get("closed_at") or kind == "state" or e.get("handled_at"):
            continue
        if current is not None and e["id"] not in current:
            continue
        if int(e.get("days_seen", 0)) >= after or int(e.get("failed_fixes", 0)) >= 1:
            out.append(e)
    return sorted(out, key=lambda e: (-int(e.get("failed_fixes", 0)), -int(e.get("days_seen", 0)), e["id"]))


def state_path(root):
    return root / ".claude-state" / "start-findings.json"


def save(root, st):
    # The temp name is per process: two sessions saving at once shared one fixed ".tmp" name, and the first
    # os.replace pulled the file from under the second (FileNotFoundError, its change lost; measured 2026-12-05).
    p = state_path(root)
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_name(f"{p.name}.{os.getpid()}.tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:  # OS-2 / OS-13: pinned, 3.9-safe
        f.write(json.dumps(st, indent=1, ensure_ascii=False) + "\n")
    os.replace(tmp, p)


class locked:
    """Read-change-write of the state under one lock file, so two sessions marking findings at once do not lose
    one of the two changes. O_EXCL works on every OS (no fcntl on Windows); a lock older than STALE seconds is
    a crashed holder's and is taken over; after WAIT seconds the change goes ahead unlocked rather than block a
    start (the per-process temp name above still keeps the file whole)."""

    WAIT, STALE = 5.0, 30.0

    def __init__(self, root):
        self.p = state_path(root).with_name("start-findings.lock")
        self.held = False

    def __enter__(self):
        import time
        self.p.parent.mkdir(parents=True, exist_ok=True)
        end = time.time() + self.WAIT
        while True:
            try:
                os.close(os.open(self.p, os.O_CREAT | os.O_EXCL | os.O_WRONLY))
                self.held = True
                return self
            except FileExistsError:
                try:
                    if time.time() - self.p.stat().st_mtime > self.STALE:
                        self.p.unlink()
                        continue
                except OSError:
                    continue
                if time.time() > end:
                    return self
                time.sleep(0.05)
            except OSError:
                return self

    def __exit__(self, *exc):
        if self.held:
            try:
                self.p.unlink()
            except OSError:
                pass
        return False


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def today():
    """The local calendar date; START_FINDINGS_TODAY sets it for fixtures."""
    return os.environ.get("START_FINDINGS_TODAY") or datetime.now().date().isoformat()


def parse(body):
    """[(index, line, [sub-lines])] for every top-level finding outside the open-items block."""
    lines = body.split("\n")
    out = []
    i = 0
    while i < len(lines):
        l = lines[i]
        if FINDING.match(l) and not OWN_BLOCK.match(l):
            j = i + 1
            while j < len(lines) and lines[j][:1] in (" ", "\t") and lines[j].strip():
                j += 1
            out.append((i, j, l, lines[i + 1:j]))
            i = j
            continue
        i += 1
    return lines, out


def session_of(hook_input):
    try:
        return str(json.loads(hook_input or "{}").get("session_id") or "")
    except Exception:
        return ""


def update(st, found, session, op_rx, day=None, source="bootup", states=(), close_unseen=True):
    """Fold one hook's findings into the state. A new session counts once per source, a new local date once; one of
    the same source not seen is closed (another hook's findings are not this hook's to close) - unless the run failed
    (close_unseen False): a run that broke off has not seen them gone."""
    fs = st.setdefault("findings", {})
    by_src = st.setdefault("last_session_by_source", {})
    last = by_src.get(source) or (st.get("last_session") if source == "bootup" else "")
    new_session = not session or session != last
    t = now()
    day = day or today()
    seen = set()
    for _, _, line, sub in found:
        k = fid(line)
        if k in seen:
            continue
        seen.add(k)
        e = fs.get(k)
        fresh = e is None
        if fresh:
            e = fs[k] = {"id": k, "first_seen": t, "sessions_seen": 0}
        e["text"] = re.sub(r"^!!\s*", "", line.strip())
        e["detail"] = [s.strip() for s in sub]
        e["owner"] = "operator" if op_rx.search(line) else "ai"
        e["source"] = source
        e["kind"], ends = kind_of(e["text"], states)
        if ends:
            e["ends"] = ends
        else:
            e.pop("ends", None)
        if fresh or new_session:
            e["sessions_seen"] = int(e.get("sessions_seen", 0)) + 1
            if e.get("handled_at") and e.get("handled_session") != session:
                ev = e.get("handled_evidence")
                if ev and e["kind"] == "defect":
                    # The claim named evidence and the producer still prints the finding: the fix failed.
                    e["failed_fixes"] = int(e.get("failed_fixes", 0)) + 1
                    e.setdefault("failed", []).append({"evidence": ev, "how": e.get("handled_how", ""),
                                                       "handled_at": e.get("handled_at"), "back_at": t})
                    e["failed"] = e["failed"][-10:]
                e["reopened"] = int(e.get("reopened", 0)) + 1
                e["last_handled"] = {x: e.pop(x) for x in ("handled_at", "handled_by", "handled_how", "handled_session",
                                                           "handled_evidence") if x in e}
        if e.get("last_day") != day:
            e["days_seen"] = int(e.get("days_seen", 0)) + 1
            e["last_day"] = day
        e["last_seen"] = t
        e.pop("closed_at", None)
    if new_session and close_unseen:
        for k, e in fs.items():
            if k not in seen and not e.get("closed_at") and (e.get("source") or "bootup") == source:
                e["closed_at"] = t
    if session:
        by_src[source] = session
        st["last_session"] = session
    return seen


def open_items(st):
    return [e for e in st.get("findings", {}).values() if not e.get("closed_at")]


def age_days(e, day=None):
    try:
        first = datetime.strptime(str(e.get("first_seen", ""))[:10], "%Y-%m-%d").date()
        return (datetime.strptime(day or today(), "%Y-%m-%d").date() - first).days
    except ValueError:
        return 0


def brief(st, loud_after, current=None, source="bootup", open_after=OPEN_ITEM_AFTER_DAYS):
    """The count line, up to three operator items, every loud defect (marked when it is an open item), and every state
    with its age and what ends it."""
    items = [e for e in open_items(st) if current is None or e["id"] in current]
    if not items:
        return []
    defects = [e for e in items if e.get("kind") != "state"]
    states = [e for e in items if e.get("kind") == "state"]
    loud = [e for e in defects if not e.get("handled_at") and (int(e.get("days_seen", 0)) >= loud_after
                                                               or int(e.get("failed_fixes", 0)) >= 1)]
    oper = [e for e in defects if e.get("owner") == "operator" and not e.get("handled_at")]
    opened = {e["id"] for e in escalated(st, open_after, current)}
    key = lambda e: (-int(e.get("days_seen", 0)), -int(e.get("sessions_seen", 0)), e["id"])
    oper.sort(key=key)
    loud.sort(key=key)
    shown_op = oper[:BRIEF_MAX]
    n = len(items)
    label = "session-start findings" if source == "bootup" else f"session-start findings of {source}"
    head = (f"!! {label}: {n} — {len(oper)} need the operator, {len(loud)} back on {loud_after}+ days"
            f" or after a failed fix, {len(opened)} of them open items, {len(states)} state(s) that end by an action;"
            f" the rest are tracked in .claude-state/start-findings.json (say \"{n} session-start findings\";"
            f" all of them: python3 core/scripts/start-findings.py list (or `python`);"
            f" a fixed defect: python3 core/scripts/start-findings.py (or `python`) handled ID --evidence "
            f"commit:SHA|pr:OWNER/REPO#N|register:ID|check:CMD; prose alone is refused)")
    out = [head]
    shown = set()
    for e in shown_op + loud:
        if e["id"] in shown:
            continue
        shown.add(e["id"])
        tags = "+".join(t for t, on in (("operator", e in shown_op), ("loud", e in loud)) if on)
        rep = ""
        if e in loud:
            rep = f"seen on {e.get('days_seen', 0)} days ({e.get('sessions_seen', 0)} sessions), not handled: "
            if e.get("failed_fixes"):
                last = (e.get("failed") or [{}])[-1].get("evidence") or []
                rep += f"[{e['failed_fixes']} failed fix(es), last evidence {', '.join(last)}] "
            if e["id"] in opened:
                rep += "[open item] "
        out.append(f"!! [finding|{tags}] {e['id']} {rep}{e['text']}")
    if len(oper) > BRIEF_MAX:
        out.append(f"!! [finding|operator] {len(oper) - BRIEF_MAX} more need the operator: python3 core/scripts/start-findings.py list --owner operator (or `python`)")
    # A state is no defect and never "handled": shown with its age and the action that ends it, never demanded as an
    # item of the first reply (its own tag, not [finding|...]).
    for e in sorted(states, key=key):
        ends = e.get("ends") or "the state changes"
        out.append(f"!! [finding-state] {e['id']} since {str(e.get('first_seen', ''))[:10]} ({age_days(e)} days):"
                   f" {e['text']} — ends when: {ends}")
    return out


def cmd_record(a, root, body=None):
    body = sys.stdin.read() if body is None else body
    op_rx, loud_after = config(root)
    states, open_after = kinds(root)
    source = getattr(a, "source", None) or "bootup"
    lines, found = parse(body)
    session = session_of(a.hook_input)
    with locked(root):
        st = load(state_path(root))
        current = update(st, found, session, op_rx, source=source, states=states,
                         close_unseen=not getattr(a, "keep_open", False))
        if session:
            try:
                save(root, st)
            except Exception:
                pass  # an unwritable state must not cost the start its lines
    # A hand run (no session id) is a person at the terminal who wants every line, as brain-check gives it.
    if a.full or os.environ.get("BOOTUP_FULL_FINDINGS") == "1" or not found or not session:
        sys.stdout.write(body)
        return 0
    drop = set()
    for i, j, line, _ in found:
        if not KEEP.match(line):
            drop.update(range(i, j))
    out = []
    first = found[0][0]
    for i, l in enumerate(lines):
        if i == first:
            out.extend(brief(st, loud_after, current, source, open_after))
        if i not in drop:
            out.append(l)
    sys.stdout.write("\n".join(out))
    return 0


def cmd_wrap(a, root):
    """The one entrance for any further SessionStart hook: the hook's own stdin (the session JSON) goes to the command
    unchanged, its output is recorded under --source like the bootup's. When the command fails (non-zero exit, or it
    cannot start), that is itself a finding of the source - `!! <source>: the hook command failed`, with the exit code
    and the last stderr line - recorded and printed with exit 0, because a SessionStart hook's output reaches the
    session only on success; a failed run closes none of the source's earlier findings (it has not seen them gone).
    When this recording fails, the output is printed as it came - a finding is never lost to the wrapper."""
    import shutil
    import subprocess
    cmd = list(a.command or [])
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        print("wrap needs a command after --", file=sys.stderr)
        return 2
    hook_input = "" if sys.stdin is None or sys.stdin.isatty() else sys.stdin.read()
    # The program in PATH order: Windows' CreateProcess searches System32 before PATH, so a bare `bash` there is the
    # WSL launcher, not the Git Bash the harness runs hooks with (Windows review of #868: the hook never ran).
    cmd[0] = shutil.which(cmd[0]) or cmd[0]
    failed = None
    try:
        p = subprocess.run(cmd, input=hook_input, capture_output=True, text=True, encoding="utf-8", errors="replace")
    except OSError as e:
        out, err, failed = "", "", [f"cannot start: {e}"]
    else:
        out, err = p.stdout or "", p.stderr or ""
        if p.returncode != 0:
            last = next((l.strip() for l in reversed(err.splitlines()) if l.strip()), "")
            failed = [f"exit {p.returncode}"] + ([f"stderr: {last[:200]}"] if last else ["no stderr"])
    if err:
        sys.stderr.write(err)
    body = out
    if failed:
        prog = os.path.basename(cmd[0])
        body = body + ("" if not body or body.endswith("\n") else "\n") + \
            f"!! {a.source}: the hook command failed ({prog})\n" + "".join(f"   {d}\n" for d in failed)
        a.keep_open = True
    if a.stderr_findings:
        # A hook that logs its findings to stderr (`[tag] !! text`): the harness shows a SessionStart hook's stderr to
        # nobody, so such a line was a reporting duty that never reached a session. Lifted into the body as `!! tag: text`.
        lifted = [f"!! {m.group(1)}: {m.group(2)}" for m in
                  (STDERR_FINDING.match(l) for l in err.splitlines()) if m]
        if lifted:
            body = body + ("" if not body or body.endswith("\n") else "\n") + "\n".join(lifted) + "\n"
    a.hook_input = a.hook_input or hook_input
    try:
        return cmd_record(a, root, body)
    except Exception:
        sys.stdout.write(body)
        return 0


STDERR_FINDING = re.compile(r"^\[([\w.-]+)\]\s*!!\s+(.*\S)")


def cmd_list(a, root):
    st = load(state_path(root))
    items = list(st.get("findings", {}).values()) if a.all else open_items(st)
    if a.owner:
        items = [e for e in items if e.get("owner") == a.owner]
    for e in sorted(items, key=lambda e: (-int(e.get("sessions_seen", 0)), e["id"])):
        flags = [e.get("kind", "defect"), e.get("owner", "ai"),
                 f"seen on {e.get('days_seen', 0)} days, {e.get('sessions_seen', 0)} sessions"]
        if e.get("source") and e["source"] != "bootup":
            flags.append(f"from {e['source']}")
        if e.get("kind") == "state":
            flags.append(f"ends when: {e.get('ends') or 'the state changes'}")
        if e.get("handled_at"):
            ev = ", ".join(e.get("handled_evidence") or []) or "no evidence"
            flags.append(f"handled {e['handled_at'][:10]} by {e.get('handled_by', '?')} [{ev}]: {e.get('handled_how', '')}")
        if e.get("failed_fixes"):
            flags.append(f"{e['failed_fixes']} failed fix(es)")
        if e.get("reopened"):
            flags.append(f"back {e['reopened']}x after handled")
        if e.get("closed_at"):
            flags.append(f"closed {e['closed_at'][:10]}")
        print(f"{e['id']} [{' · '.join(flags)}] {e.get('text', '')}")
        for s in e.get("detail") or []:
            print(f"    {s}")
    if not items:
        print("no session-start findings open")
    return 0


EVIDENCE = {
    "commit": re.compile(r"^[0-9a-f]{7,40}$"),
    "pr": re.compile(r"^[\w.-]+/[\w.-]+#\d+$"),
    "register": re.compile(r"^[\w.:/-]{3,}$"),
}


def _reconcile_mod():
    """ledger-reconcile.py's read-only check grammar (permitted, run_check, find_shell): ONE allow list for every
    check a ledger entry or a handled finding names."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("ledger_reconcile", Path(__file__).resolve().parent / "ledger-reconcile.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def check_evidence(root, ev):
    """'' when the evidence is machine-readable and holds now, else why it is refused."""
    kind, _, val = ev.partition(":")
    val = val.strip()
    if kind == "check":
        if not val:
            return "check: names no command"
        mod = _reconcile_mod()
        cfg = load(root / ".claude" / "rules" / "ledgers.json")
        allowed = cfg.get("allowed") or mod.ALLOWED
        if not mod.permitted(val, allowed):
            return f"check '{val}' is not on the read-only allow list (ledger-reconcile.py ALLOWED)"
        res = mod.run_check(val, str(root), float(cfg.get("timeout_s") or 5), mod.find_shell())
        return "" if res == "pass" else f"check '{val}' does not pass now ({res}) - a fix whose check fails is no fix"
    rx = EVIDENCE.get(kind)
    if not rx:
        return f"'{ev}': evidence is commit:<sha>, pr:<owner/repo#n>, register:<id> or check:<read-only command>"
    if not rx.match(val):
        return f"'{ev}': not a valid {kind} reference"
    if kind == "commit":
        import subprocess
        for repo in (root, root / "core"):
            try:
                r = subprocess.run(["git", "-C", str(repo), "cat-file", "-e", f"{val}^{{commit}}"],
                                   capture_output=True, timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                continue
            if r.returncode == 0:
                return ""
        return f"commit {val} is not in this brain or its core checkout"
    return ""


def cmd_handled(a, root):
    """A defect is handled only with evidence a machine can read again; the next start judges it (still printed =
    failed fix). A state is never handled. From two failed fixes on, a root-cause entry (register:<id>) must be among
    the evidence."""
    evidence = [x.strip() for x in (a.evidence or []) if x and x.strip()]
    with locked(root):
        st = load(state_path(root))
        e = st.get("findings", {}).get(a.id)
        if not e:
            print(f"unknown finding id {a.id} — see: start-findings.py list", file=sys.stderr)
            return 1
        if e.get("kind") == "state" or kind_of(e.get("text", ""), kinds(root)[0])[0] == "state":
            print(f"{a.id} is a state, not a defect: it is never handled - it ends when: "
                  f"{e.get('ends') or 'the state changes'}", file=sys.stderr)
            return 3
        if not evidence:
            print(f"{a.id}: prose alone is refused - name --evidence commit:<sha>|pr:<owner/repo#n>|register:<id>|"
                  "check:<read-only command>; the next session start re-reads it (still printed = a failed fix)",
                  file=sys.stderr)
            return 3
        if int(e.get("failed_fixes", 0)) >= 2 and not any(x.startswith("register:") for x in evidence):
            print(f"{a.id}: {e['failed_fixes']} fixes failed already - the next claim needs the root cause: "
                  "--evidence register:<id> (the register entry with cause and class)", file=sys.stderr)
            return 3
        for ev in evidence:
            why = check_evidence(root, ev)
            if why:
                print(f"{a.id}: refused - {why}", file=sys.stderr)
                return 3
        e.update(handled_at=now(), handled_by=a.by, handled_how=a.how or "", handled_evidence=evidence,
                 handled_session=st.get("last_session", ""))
        save(root, st)
    print(f"{a.id} handled [{', '.join(evidence)}]{': ' + a.how if a.how else ''}")
    return 0


def cmd_release(a, root):
    """The operator released the AI's start findings in this session (their words, quoted as said): interactive turn
    ends are then held for them like for released ledger work (autonomous-idle-gate). The gate checks the words in
    the operator's messages, so a release nobody said does not count. Operator 2026-11-18: own start findings hold a
    turn end "only autonomous or released"."""
    words = (a.words or "").strip()
    if len(words) < 4:
        print("release needs the operator's words (--words '<as said>')", file=sys.stderr)
        return 1
    with locked(root):
        st = load(state_path(root))
        st["released"] = {"words": words, "at": now(), "session": st.get("last_session", "")}
        save(root, st)
    print(f"start findings released for this session: \"{words}\"")
    return 0


def cmd_brief(a, root):
    _, loud_after = config(root)
    _, open_after = kinds(root)
    for l in brief(load(state_path(root)), loud_after, open_after=open_after):
        print(l)
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    p.add_argument("--brief", action="store_true", help="the brief view (same as the brief command)")
    sub = p.add_subparsers(dest="cmd")
    r = sub.add_parser("record")
    r.add_argument("--hook-input", default="")
    r.add_argument("--full", action="store_true")
    r.add_argument("--source", default="bootup")
    wr = sub.add_parser("wrap")
    wr.add_argument("--source", required=True)
    wr.add_argument("--hook-input", default="")
    wr.add_argument("--full", action="store_true")
    wr.add_argument("--stderr-findings", action="store_true",
                    help="also record the command's stderr lines of the form `[tag] !! text`")
    wr.add_argument("command", nargs=argparse.REMAINDER)
    l = sub.add_parser("list")
    l.add_argument("--owner", choices=["ai", "operator"])
    l.add_argument("--all", action="store_true")
    h = sub.add_parser("handled")
    h.add_argument("id")
    h.add_argument("--evidence", action="append", default=[])
    h.add_argument("--how", default="")
    h.add_argument("--by", default="ai", choices=["ai", "operator"])
    b = sub.add_parser("brief")
    rl = sub.add_parser("release")
    rl.add_argument("--words", required=True)
    for s in (r, wr, l, h, b, rl):
        s.add_argument("--root", default=argparse.SUPPRESS)
    a = p.parse_args(argv)
    root = Path(a.root)
    if a.brief or not a.cmd:
        return cmd_brief(a, root)
    return {"record": cmd_record, "wrap": cmd_wrap, "list": cmd_list, "handled": cmd_handled, "brief": cmd_brief,
            "release": cmd_release}[a.cmd](a, root)


if __name__ == "__main__":
    sys.exit(main())
