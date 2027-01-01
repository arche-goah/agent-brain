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
  also           the other lines of this start that share the id (they differ only in a count or a one-word tail);
                 shown after the text, never dropped
  first_seen, last_seen, sessions_seen (one per distinct session id that saw it, information),
  days_seen, last_day (one per distinct local date that saw it)
  owner          "ai", or "operator" when any of its lines matches an operator pattern (built-ins below, plus the
                 instance's `operator_patterns` in .claude/rules/start-findings.json)
  fp             8 hex of the WHOLE measured content (line with its list, and its sub-lines; dates, shas and ages
                 normalised, counts kept) - the id
                 stays the key, fp says whether what the start measures changed
  handled_at, handled_by, handled_how, handled_session, handled_fp, handled_day   set by `handled`; cleared (and
                 `reopened` counted) when the finding is back at a later session start WITH A CHANGED fp, or with the
                 same fp on a later local day from the second start since the mark on (handled_prints), or after
                 a start that no longer printed it - a fix that did not hold is not a fix, but the same measurement
                 re-printed on the day of the mark is no new finding (2026-12-05, below; 2026-12-15 in update())
  waiting        {on, why, until, fp, at} set by `wait`: the finding waits on another party or a date and is neither
                 workable now nor done; it ends (and the finding is open again, `wait_ended` says why) when `until` has
                 passed or the measured content changes
  closed_at      set when a session start no longer prints it; cleared if it returns
State of a finding, the ONE label every reader takes from here: done (handled) · waiting · open.
WHY fp and waiting (operator 2026-12-05, translated: "when something has been worked on it should no longer be acutely
open … clear labels for what is really open and workable, what is waiting right now and for which reason … a task that
cannot be done right now must not block again and again … when it waits on someone else, that is a list of its own"):
measured the same day, a handled finding came back at the next session start of ANY session although nothing in it had
changed (36e8a9eb six times), and a helper session re-issued the same 10-14 BLOCKED lines at almost every turn end for
findings that waited on the operator or on another session.
Loud = days_seen >= loud_after_days (data, default 3) and not handled.

Usage:
  start-findings.py record [--root R] [--hook-input JSON] [--full]   bootup body on stdin; with a session id it writes
                     the state and prints the body with the tracked `!!` lines replaced by the brief view; a hand run
                     (no session id), --full or BOOTUP_FULL_FINDINGS=1 print the body unchanged and a hand run writes nothing
  start-findings.py list [--root R] [--owner ai|operator] [--all]   every open finding in full (--all: closed ones too)
  start-findings.py handled <id> --how "<text>" [--by ai|operator] [--root R]
  start-findings.py wait <id> --on <party> --why "<text>" [--until YYYY-MM-DD] [--root R]
  start-findings.py waiting [--root R]                                 the waiting findings, grouped by whom they wait on
  start-findings.py --brief | brief [--root R]                       the brief view of the current state
Stdlib only; python3 or python. Exit 0 except on a usage error or an unknown id.
"""
import argparse
import hashlib
import json
import math
import os
import re
import sys
from datetime import date, datetime, timedelta, timezone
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
KEEP = re.compile(r"^!! (session-bootup aborted early|session start took)")
FINDING = re.compile(r"^!!\s")
# Lines with a home of their own, printed as they are and never tracked here: the open-items block, and the queue of PRs
# that wait (scripts/pr-ball.py) - its PRs change while the line stays, so ONE id for it never ended: marked handled 14
# times in 33 days, each time reopened by the next PR (audit-audit 2026-12-21, AA-14). open-items.py tracks each PR.
OWN_BLOCK = re.compile(r"^!! (?:open for us:|PR waiting on you\b)")
# brain-check's brief is a heading over failing checks. Each cause is a finding of its own: under the one heading every
# new red took over the id, the age and the "handled" of the last one (29 times; the same audit).
CHECK_HEAD = re.compile(r"^!! brain-check: needs a look\s*$")
CAUSE = re.compile(r"^brain-check: (.+?) \[([^\]]+)\]")
SCRIPT = re.compile(r"[\w./-]+\.(?:sh|cjs|mjs|js|py)\b")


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
    c = CAUSE.match(s)
    if c:
        return f"brain-check: {norm(c.group(1))} [{c.group(2)}]"
    i = s.rfind(": ")
    if i > 0:
        tail = s[i + 2:].strip()
        if tail and ("," in tail or " | " in tail or not re.search(r"\s", tail)):
            s = s[:i]
    return norm(s)


def fid(line):
    return hashlib.sha1(key_text(line).encode("utf-8")).hexdigest()[:8]


# An age: a number with a time unit. It grows by itself and is no change of content; every other number is a count.
AGE = re.compile(r"\d+(?:[.,]\d+)?\s*(?:s|sec|secs|seconds?|m|min|mins|minutes?|h|hrs?|hours?|d|days?|w|wks?|weeks?)\b",
                 re.I)


# What a reused result says about its own run (ledger-reconcile.py, brain-check.sh --cached): when it was measured and how
# many commits came since. It grows with every commit and is no content: a finding handled in between came back "changed"
# at the next start (2026-12-27).
RUN_NOTE = re.compile(r"\s*\((?:\d+ commit\(s\) since that result|(?:ledger reconcile|brain-check): result of )")


def fingerprint(line, sub):
    """The whole measured content: the line WITH its list and every sub-line, with dates, shas and ages normalised.
    A count stays in it (Windows review of this PR: "1 alpha past its date" marked handled, then "3 alpha", stayed
    done); an age that grows is no change of content; an item added to the list is."""
    s = re.sub(r"^!!\s*", "", line.strip()) + "\n" + "\n".join(x.strip() for x in sub if not RUN_NOTE.match(x))
    s = re.sub(r"\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?Z?)?", "<date>", s)
    s = re.sub(r"\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b", "<sha>", s)
    s = AGE.sub("<age>", s)
    return hashlib.sha1(re.sub(r"\s+", " ", s).strip().lower().encode("utf-8")).hexdigest()[:8]


def state_of(e, day=None):
    """done · waiting · open - the one label; a wait whose date has passed is open again."""
    if e.get("handled_at"):
        return "done"
    w = e.get("waiting")
    if w and not (w.get("until") and w["until"] < (day or today())):
        return "waiting"
    return "open"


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
                except OSError:  # CHECK-OK: the lock file vanished between the failed create and the stat (its holder released it) - the loop retries the create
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
            except OSError:  # CHECK-OK: releasing is best effort - a lock that stays is a crashed holder's and the next run takes it over after STALE seconds
                pass
        return False


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def local_day(stamp):
    """The local date of a UTC stamp `YYYY-MM-DDTHH:MM:SSZ` (an old mark without handled_day: its UTC date compared
    with the local day reopened a mark made between local midnight and the UTC offset); its first ten characters if
    it is no such stamp."""
    try:
        return datetime.strptime(str(stamp), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).astimezone().date().isoformat()
    except ValueError:
        return str(stamp)[:10]


def today():
    """The local calendar date; START_FINDINGS_TODAY sets it for fixtures."""
    return os.environ.get("START_FINDINGS_TODAY") or datetime.now().date().isoformat()


def causes(line, sub):
    """[(line, [sub-lines])]: the brain-check heading as one finding per cause - the failing check and, where its FAIL lines
    name them, each failing script. Lines about the run (reused, measured, FAILURE) name no cause and stay out of the
    content. Any other finding, and a heading whose sub-lines name no check, comes back as it is."""
    if not CHECK_HEAD.match(line):
        return [(line, sub)]
    out = []
    check, fails = None, []

    def close():
        if check is None:
            return
        by = {}
        for f in fails:
            m = SCRIPT.search(f)
            by.setdefault(m.group(0) if m else norm(f)[:60].replace("]", ")"), []).append(f)
        for name, ls in (by or {"no detail": []}).items():
            out.append((f"!! brain-check: {check} [{name}]" + (f" {ls[0]}" if ls else ""), ls[1:]))

    for s in sub:
        m = re.match(r"\s*!!\s+(.*)$", s)
        if m:
            close()
            check, fails = m.group(1).strip().rstrip(":").replace("[", "(").replace("]", ")"), []
        elif re.match(r"\s*FAIL\b", s):
            fails.append(s.strip())
    close()
    return out or [(line, sub)]


def parse(body):
    """[(first line, end, line, [sub-lines])] for every top-level finding outside the lines with a home of their own;
    the causes of one heading share its place in the body."""
    lines = body.split("\n")
    out = []
    i = 0
    while i < len(lines):
        l = lines[i]
        if FINDING.match(l) and not OWN_BLOCK.match(l):
            j = i + 1
            while j < len(lines) and lines[j][:1] in (" ", "\t") and lines[j].strip():
                j += 1
            out.extend((i, j, ln, sub) for ln, sub in causes(l, lines[i + 1:j]))
            i = j
            continue
        i += 1
    return lines, out


def session_of(hook_input):
    try:
        return str(json.loads(hook_input or "{}").get("session_id") or "")
    except Exception:
        return ""


def update(st, found, session, op_rx, day=None):
    """Fold this start's findings into the state. A new session counts once, a new local date once; one not seen
    is closed."""
    fs = st.setdefault("findings", {})
    new_session = not session or session != st.get("last_session")
    t = now()
    day = day or today()
    seen = set()
    for _, _, line, sub in found:
        k = fid(line)
        txt = re.sub(r"^!!\s*", "", line.strip())
        if k in seen:
            # Two lines that differ only in a count or a one-word tail share an id (key_text). Both are kept: the
            # second one's text goes along, never dropped (a red fixture vanished from the first reply this way -
            # two `selftest: red fixture: <name>` lines became one finding, the second name gone).
            if txt != fs[k]["text"] and txt not in fs[k]["also"]:
                fs[k]["also"].append(txt)
                fs[k]["detail"] += [s.strip() for s in sub]
            if op_rx.search(line):
                fs[k]["owner"] = "operator"   # any line of the id that is the operator's makes the finding theirs
            continue
        seen.add(k)
        e = fs.get(k)
        fresh = e is None
        if fresh:
            e = fs[k] = {"id": k, "first_seen": t, "sessions_seen": 0}
        e["text"] = txt
        e["also"] = []
        e["detail"] = [s.strip() for s in sub]
        e["owner"] = "operator" if op_rx.search(line) else "ai"
        e["fp"] = fingerprint(line, sub)
        if fresh or new_session:
            e["sessions_seen"] = int(e.get("sessions_seen", 0)) + 1
            # handled stays handled while the start measures the same content ON THE DAY it was marked (a start can
            # print a result measured before the fix - 36e8a9eb six times in one day, 2026-12-05); a change reopens
            # it, and so does the same content on a LATER day, from the second start since the mark on: a start prints
            # the result the start before it measured, so the first one after the mark can still show the state before
            # the fix, on the next day too (builder's deep review of #1058); the second one cannot. Still printed
            # there, the fix did not hold (2026-12-15, macOS instance: 55 of 341 findings came back after "handled",
            # 224 times; 54f863f3 stood three days under a mark whose cause was another one). A finding that a start
            # since the mark no longer printed and that is back is a new occurrence, whatever its window says.
            # What is not done but waits goes through `wait`. An old mark without handled_fp keeps the old rule.
            # A finding that counts a window of history ("... (last 14 days)", gate-health) keeps its unchanged count
            # until the window has passed - unchanged means nothing new happened, so it is reopened only after that.
            marked = e.get("handled_day") or local_day(e.get("handled_at", ""))
            marked_day = e.get("handled_until") or (window_end(e["text"], marked) if marked else "") or marked
            if e.get("handled_at"):
                e["handled_prints"] = int(e.get("handled_prints", 0)) + 1
            if e.get("handled_at") and e.get("handled_session") != session and (
                    e.get("handled_fp") != e["fp"] or e.get("closed_at", "") >= e["handled_at"]
                    or (marked_day < day and e["handled_prints"] >= 2)):
                e["reopened"] = int(e.get("reopened", 0)) + 1
                e["last_handled"] = {x: e.pop(x) for x in ("handled_at", "handled_by", "handled_how", "handled_session", "handled_fp",
                                                          "handled_day", "handled_until", "handled_prints") if x in e}
        w = e.get("waiting")
        if w:
            ended = "its date passed" if w.get("until") and w["until"] < day else (
                "the measured content changed" if w.get("fp") and w["fp"] != e["fp"] else None)
            if ended:
                e["wait_ended"] = {"why": ended, "at": t, "was": e.pop("waiting")}
        if e.get("last_day") != day:
            e["days_seen"] = int(e.get("days_seen", 0)) + 1
            e["last_day"] = day
        e["last_seen"] = t
        e.pop("closed_at", None)
    if new_session:
        for k, e in fs.items():
            if k not in seen and not e.get("closed_at"):
                e["closed_at"] = t
    if session:
        st["last_session"] = session
    return seen


def open_items(st):
    return [e for e in st.get("findings", {}).values() if not e.get("closed_at")]


def shown_text(e):
    also = e.get("also") or []
    return e.get("text", "") + (f" | also: {' | '.join(also)}" if also else "")


def brief(st, loud_after, current=None):
    """The count line, up to three operator items, and every loud one."""
    items = [e for e in open_items(st) if current is None or e["id"] in current]
    if not items:
        return []
    loud = [e for e in items if state_of(e) == "open" and int(e.get("days_seen", 0)) >= loud_after]
    oper = [e for e in items if e.get("owner") == "operator" and state_of(e) == "open"]
    waiting = [e for e in items if state_of(e) == "waiting"]
    key = lambda e: (-int(e.get("days_seen", 0)), -int(e.get("sessions_seen", 0)), e["id"])
    oper.sort(key=key)
    loud.sort(key=key)
    shown_op = oper[:BRIEF_MAX]
    n = len(items)
    head = (f"!! session-start findings: {n} — {len(oper)} need the operator, {len(loud)} back on {loud_after}+ days"
            f" unhandled, {len(waiting)} waiting (start-findings.py waiting); the rest are tracked in .claude-state/start-findings.json (say \"{n} session-start findings\";"
            f" all of them: python3 core/scripts/start-findings.py list (or `python`);"
            f" mark one: python3 core/scripts/start-findings.py handled <id> --how \"...\" (or `python`))")
    out = [head]
    shown = set()
    for e in shown_op + loud:
        if e["id"] in shown:
            continue
        shown.add(e["id"])
        tags = "+".join(t for t, on in (("operator", e in shown_op), ("loud", e in loud)) if on)
        rep = (f"seen on {e.get('days_seen', 0)} days ({e.get('sessions_seen', 0)} sessions), not handled: "
               if e in loud else "")
        out.append(f"!! [finding|{tags}] {e['id']} {rep}{shown_text(e)}")
    if len(oper) > BRIEF_MAX:
        out.append(f"!! [finding|operator] {len(oper) - BRIEF_MAX} more need the operator: python3 core/scripts/start-findings.py list --owner operator (or `python`)")
    return out


def cmd_record(a, root):
    body = sys.stdin.read()
    op_rx, loud_after = config(root)
    lines, found = parse(body)
    session = session_of(a.hook_input)
    with locked(root):
        st = load(state_path(root))
        current = update(st, found, session, op_rx)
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
            out.extend(brief(st, loud_after, current))
        if i not in drop:
            out.append(l)
    sys.stdout.write("\n".join(out))
    return 0


def cmd_list(a, root):
    st = load(state_path(root))
    items = list(st.get("findings", {}).values()) if a.all else open_items(st)
    if a.owner:
        items = [e for e in items if e.get("owner") == a.owner]
    for e in sorted(items, key=lambda e: (-int(e.get("sessions_seen", 0)), e["id"])):
        flags = [state_of(e), e.get("owner", "ai"), f"seen on {e.get('days_seen', 0)} days, {e.get('sessions_seen', 0)} sessions"]
        if state_of(e) == "waiting":
            w = e["waiting"]
            flags.append(f"waits on {w.get('on', '?')}{' until ' + w['until'] if w.get('until') else ''}: {w.get('why', '')}")
        if e.get("handled_at"):
            flags.append(f"handled {e['handled_at'][:10]} by {e.get('handled_by', '?')}: {e.get('handled_how', '')}")
        if e.get("reopened"):
            flags.append(f"back {e['reopened']}x after handled")
        if e.get("closed_at"):
            flags.append(f"closed {e['closed_at'][:10]}")
        print(f"{e['id']} [{' · '.join(flags)}] {shown_text(e)}")
        for s in e.get("detail") or []:
            print(f"    {s}")
    if not items:
        print("no session-start findings open")
    return 0


WINDOW = re.compile(r"[(,]\s*last (\d+(?:\.\d+)?) days?\)", re.I)   # "(last 14 days)" and "(<session>, last 14 days)"


def window_end(text, base=None):
    """The last local date a finding over "(last N days)" of history can still print an unchanged count after a fix
    marked on `base` (default today); "" when the text names no window."""
    m = WINDOW.search(text)
    if not m:
        return ""
    try:
        return (date.fromisoformat(base or today()) + timedelta(days=math.ceil(float(m.group(1))))).isoformat()
    except (ValueError, OverflowError):   # CHECK-OK: an old mark whose stamp is no date, or a window past the calendar's end - no window, the day rule applies
        return ""


def cmd_handled(a, root):
    with locked(root):
        st = load(state_path(root))
        e = st.get("findings", {}).get(a.id)
        if not e:
            print(f"unknown finding id {a.id} — see: start-findings.py list", file=sys.stderr)
            return 1
        e.update(handled_at=now(), handled_by=a.by, handled_how=a.how, handled_session=st.get("last_session", ""),
                 handled_fp=e.get("fp", ""), handled_day=today(), handled_until=window_end(e.get("text", "")))
        e.pop("waiting", None)
        e.pop("handled_prints", None)
        save(root, st)
    print(f"{a.id} handled: {a.how} - it counts as done once a start on a later day no longer prints it; still"
          " printed on a later day by the second start since the mark, it is reopened. A finding that waits on someone or a date: start-findings.py wait")
    return 0


def cmd_wait(a, root):
    """The finding waits on another party or a date: out of the open count, into the waiting list, back to open when
    the date passes or the measured content changes."""
    st = load(state_path(root))
    e = st.get("findings", {}).get(a.id)
    if not e:
        print(f"unknown finding id {a.id} — see: start-findings.py list", file=sys.stderr)
        return 1
    a.on, a.why = a.on.strip(), a.why.strip()
    if not a.on or not a.why:
        print("wait needs a party (--on) and a reason (--why), both non-empty", file=sys.stderr)
        return 2
    try:  # a real calendar date: 2026-99-99 and 2026-02-30 are refused (Windows review of this PR)
        if a.until and (not re.match(r"^\d{4}-\d{2}-\d{2}$", a.until) or not date.fromisoformat(a.until)):
            raise ValueError
    except ValueError:
        print("--until takes a real date YYYY-MM-DD", file=sys.stderr)
        return 2
    e["waiting"] = {"on": a.on, "why": a.why, "until": a.until or "", "fp": e.get("fp", ""), "at": now()}
    save(root, st)
    print(f"{a.id} waits on {a.on}{' until ' + a.until if a.until else ''}: {a.why}")
    return 0


def cmd_waiting(a, root):
    st = load(state_path(root))
    items = [e for e in open_items(st) if state_of(e) == "waiting"]
    by = {}
    for e in items:
        by.setdefault(e["waiting"].get("on", "?"), []).append(e)
    for on in sorted(by):
        print(f"waiting on {on}:")
        for e in by[on]:
            w = e["waiting"]
            print(f"  {e['id']}{' until ' + w['until'] if w.get('until') else ''} — {w.get('why', '')} — {e.get('text', '')[:100]}")
    if not items:
        print("no session-start finding waits")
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
    for l in brief(load(state_path(root)), loud_after):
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
    l = sub.add_parser("list")
    l.add_argument("--owner", choices=["ai", "operator"])
    l.add_argument("--all", action="store_true")
    h = sub.add_parser("handled")
    h.add_argument("id")
    h.add_argument("--how", required=True)
    h.add_argument("--by", default="ai", choices=["ai", "operator"])
    b = sub.add_parser("brief")
    rl = sub.add_parser("release")
    rl.add_argument("--words", required=True)
    w = sub.add_parser("wait")
    w.add_argument("id")
    w.add_argument("--on", required=True)
    w.add_argument("--why", required=True)
    w.add_argument("--until", default="")
    wl = sub.add_parser("waiting")
    for s in (r, l, h, b, rl, w, wl):
        s.add_argument("--root", default=argparse.SUPPRESS)
    a = p.parse_args(argv)
    root = Path(a.root)
    if a.brief or not a.cmd:
        return cmd_brief(a, root)
    return {"record": cmd_record, "list": cmd_list, "handled": cmd_handled, "brief": cmd_brief,
            "release": cmd_release, "wait": cmd_wait, "waiting": cmd_waiting}[a.cmd](a, root)


if __name__ == "__main__":
    sys.exit(main())
