#!/usr/bin/env python3
"""case-register.py - every case in the ONE register, with a chosen way, a symptom check and a measured status.

WHY (operator 2026-11-23, proven as an instance alpha on the macOS instance until 2026-12-21, then ported here on the
operator's word 2026-12-21): every way out of a problem is allowed, but one is chosen and justified; every case stands
in one central register with a status; there must be no false "done"; a fixed case is not done blindly but stays in
the register and is checked again, e.g. every two weeks. Measured before the port: the instance tool ran in 151 of 792
sessions and wrote about 1200 entries; the core had nothing that turns a register entry into a measured status.

The register is the carrier register the core already has (templates/carrier-register.md; path: instance data
`carrier_register` in .claude/rules/root-cause-patterns.json, default docs/maintenance/carrier-register.md), extended by
fields - no second register:
  way:         root-now | agent | todo | limit | operator   - then " - <why this way>"
  thinking:    what was seen, which level, which alternative was dropped
  class:       the possible class this case is an instance of ("none seen yet" is an answer)
  check:       a command that measures the SYMPTOM (exit 0 = the symptom is gone), or `audit: <what a later audit
               counts>` for a behaviour no command can show
  should-have: the existing check that should have caught the case, with its weakness class (W1-W10 from
               docs/check-weakness-classes.md), or `none - <why no check could>`
  status:      way-chosen | built | effective <date> [· rechecked <date>] | open - recheck failed <date> (was ...)
               | resolved <date> - symptom check green, root not proven | retired <date> - <reason>
               | duplicate of <id> <date>
  recheck:     the next date the check runs again
Old entries without `status:` are reported as unjudged, never given an invented status.

  case-register.py new --id ... --title ... --incident ... --cause ... --invariant ... --replay ... --way ... --why ...
                       --thinking ... --class ... --check "<cmd>" --should-have ... [--carrier ...] [--carrier-test ...]
                       [--effect ...] [--related ...] [--found-by ...]
        appends the entry. The check RUNS first: with way root-now a green check makes the entry `effective`, a red one
        `built`; with every other way the check must be RED now - a todo whose check is already green measures nothing
        and is refused. Way root-now is refused unless its mechanism is proven four ways (see root_fix_unproven).
        FORM is normalised and printed (`normalised: ...`): a way with its reason in one value is split, a loosely
        written weakness class (w6) is written W6, a count-less replay is written `none - not counted (given: ...) -
        recheck <date>`. CONTENT stays refused: no cause, class, check, thinking or reason; a check that cannot run or
        is green now; an unknown weakness class.
  case-register.py set --id ID --field F --value V
        changes one field (carrier, carrier-test, replay, way, check, should-have, related, cause, status); the old
        value is kept as `was-<field>:`. status only as `retired - <reason>`; the others are measured, never written.
  case-register.py check [--id ID] [--all]
        runs the check of every entry that carries a status and is due (recheck <= today; --all: every one).
        built/way-chosen + green on way root-now -> effective · effective + green -> rechecked · effective + red ->
        open (a false "done", printed loud) · a check that could not run changes nothing and is named.
  case-register.py list [--classes]
        cases per status, due rechecks, entries that fell back, root-now cases without a proven carrier, fields
        written twice, unjudged entries; --classes adds every class with three or more cases.

Checks run through ledger-reconcile.py's runner (`permitted` + `run_check`) with the allow-list of the instance's
.claude/rules/ledgers.json (`allowed`, `register_timeout_s`): one runner for ledger and register, reading commands only.
Exit: 0 ok · 1 a check fell back or an entry was refused · 2 could not run. Stdlib only.
"""
from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import os
import re
import sys
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import json_file  # noqa: E402  the one reader of an instance JSON file

WAYS = ("root-now", "agent", "todo", "limit", "operator")
AUDIT = re.compile(r"^\s*audit\s*:")
RECHECK_DAYS = 14
DEFAULT_REGISTER = os.path.join("docs", "maintenance", "carrier-register.md")
WEAKNESS_DOC = os.path.join(CORE, "docs", "check-weakness-classes.md")
# A refusal is no reason to drop the case: on the instance that proved this tool, one case was tried three times,
# refused three times, and never reached the register. A behaviour no command can show is entered as `audit: ...`.
AUDIT_HINT = ("A refusal is no reason to leave the case out: if no command can show this symptom (a behaviour), enter it "
              "with --check \"audit: <what a later audit counts for this case, in a sentence>\"")


def rules(root, name):
    return os.path.join(root, ".claude", "rules", name)


def register_path(root, notes):
    data = json_file.load(rules(root, "root-cause-patterns.json"), {}, notes=notes) or {}
    rel = data.get("carrier_register") if isinstance(data, dict) else None
    return os.path.join(root, rel if isinstance(rel, str) and rel else DEFAULT_REGISTER)


def reconciler():
    """ledger-reconcile.py as a module: one runner and one reading of "is this a run" for ledger and register."""
    spec = importlib.util.spec_from_file_location("ledger_reconcile", os.path.join(HERE, "ledger-reconcile.py"))
    lr = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lr)
    return lr


def runner(root, notes):
    """run(cmd) -> 'pass'|'fail'|'timeout'|'error'|'not permitted'."""
    lr = reconciler()
    cfg = json_file.load(rules(root, "ledgers.json"), {}, notes=notes) or {}
    allowed = cfg.get("allowed") or lr.ALLOWED
    timeout = int(cfg.get("register_timeout_s") or 30)
    shell = lr.find_shell()

    def run(cmd):
        return lr.run_check(cmd, root, timeout, shell) if lr.permitted(cmd, allowed) else "not permitted"
    return run


def weakness_classes():
    """The class ids the core's weakness-class table names (W1, W2, ...); empty when the page cannot be read."""
    try:
        text = open(WEAKNESS_DOC, encoding="utf-8").read()
    except OSError:
        return set()
    return set(re.findall(r"(?m)^\|\s*(W\d+)\s*\|", text))


def split(text):
    """(head, [entry text]) - an entry starts at a line '## '."""
    parts = re.split(r"(?m)^(?=## )", text)
    return parts[0], parts[1:]


def field(entry, key):
    m = re.search(rf"(?m)^{re.escape(key)}:[ \t]*(.*)$", entry)
    return m.group(1).strip() if m else None


def set_field(entry, key, value):
    line = f"{key}: {value}"
    if re.search(rf"(?m)^{re.escape(key)}:", entry):
        return re.sub(rf"(?m)^{re.escape(key)}:.*$", lambda _m: line, entry, count=1)
    return entry.rstrip("\n") + "\n" + line + "\n"


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


# The replay grammar of helpers/root-cause-gate.cjs (COUNT, NOT_A_COUNT, NONE_WITH_RECHECK), the same words in Python:
# a count with what it counts ("3 hits in 412 transcripts", "2 of 14 tags") or `none - <why> - recheck <date>`.
COUNT = re.compile(r"\b\d+\s*(?:of\s+\d+|[a-zÀ-ɏ]{2,})", re.I)
NOT_A_COUNT = re.compile(r"\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?Z?)?|\b\d{1,2}:\d{2}\b|\bv?\d+(?:\.\d+)+\b"
                         r"|\b(?:after|in|for|since|within|every)\s+\d+\s+\w+", re.I)
NONE_WITH_RECHECK = re.compile(r"^\s*none\b[\s\S]{4,}?\brecheck\s+\d{4}-\d{2}-\d{2}\b", re.I)


def replay_counted(v):
    return bool(v) and bool(COUNT.search(NOT_A_COUNT.sub("", v)) or NONE_WITH_RECHECK.search(v))


# Form, not content: on the proving instance 267 of 657 `new` calls were refused, about half for form the writer can
# settle itself - way and reason in one value (76), should-have without a W-class (39), replay without a count (12).
WAY_AT_START = re.compile(r"^\s*(root-now|agent|todo|limit|operator)\b\s*[—–:,;.\-]*\s*(.*)$", re.I | re.S)
WAY_WORDS = (("root-now", r"\broot[- ]?now\b|\bat the root\b"), ("agent", r"\bagents?\b"),
             ("todo", r"\btodo\b|\bto-do\b|\bbinding entry\b"), ("limit", r"\blimit\b"), ("operator", r"\boperator'?s?\b"))
W_CLASS = re.compile(r"\bW\d+\b")
SH_NONE = re.compile(r"none\s*[-—:]\s*\S.{19,}", re.S)


def normalise_way(value, why):
    """(way, why, note) or (None, None, refusal). A value that starts with a way takes the rest as its reason; a value
    that names exactly one way in words ("named limit", "fix at the root now") takes that way and keeps the words."""
    v = (value or "").strip()
    if v in WAYS:
        return v, why, None
    m = WAY_AT_START.match(v)
    if m:
        way, rest = m.group(1).lower(), m.group(2).strip()
    else:
        hits = [w for w, rx in WAY_WORDS if re.search(rx, v, re.I)]
        if len(hits) != 1:
            return None, None, (f"way must be one of {', '.join(WAYS)} - '{v}' names "
                                + ("none of them" if not hits else f"{len(hits)} of them ({', '.join(hits)})"))
        way, rest = hits[0], v
    new_why = " · ".join(x for x in (rest, (why or "").strip()) if x)
    return way, new_why, f"way '{v}' -> way {way}" + (f", reason '{rest}'" if rest else "")


def normalise_should_have(sh, known):
    """(value, note) or (None, refusal). A loosely written class (w6, W 6) is written W6; a class the weakness page does
    not name is refused, so is a check named without a class (the class makes a case countable against the checks)."""
    sh = (sh or "").strip()
    if SH_NONE.match(sh):
        return sh, None
    if not sh or re.match(r"none\b", sh, re.I):
        return None, ("--should-have names the check that should have caught this, with its weakness class, or "
                      "'none - <why no check could>' in a sentence")
    fixed = re.sub(r"\b[Ww][ -]?(\d+)\b", lambda m: "W" + m.group(1), sh)
    found = W_CLASS.findall(fixed)
    if not found:
        return None, ("--should-have names the check AND its weakness class (docs/check-weakness-classes.md), e.g. "
                      "'stop check X, W6: never triggered'; or 'none - <why no check could>'")
    unknown = sorted(set(found) - known)
    if unknown:
        return None, f"--should-have names {', '.join(unknown)}, which docs/check-weakness-classes.md does not define"
    if len(fixed) < 15:
        return None, "--should-have names the CHECK that should have caught this, not only its class"
    return fixed, (f"should-have class written as {', '.join(found)}" if fixed != sh else None)


def check_refusal(value, run):
    """(result, refusal): the result of a symptom check, or why it cannot stand as one."""
    if AUDIT.match(value):
        if len(value.split(":", 1)[1].strip()) < 20:
            return None, "`audit:` names WHAT the later audit counts for this case, in a sentence"
        return "audit", None
    res = run(value)
    if res in ("not permitted", "error", "timeout"):
        return None, (f"the check could not run ({res}) - a check that cannot run measures nothing; allowed commands: "
                      f".claude/rules/ledgers.json `allowed`. {AUDIT_HINT}")
    return res, None


# Where a carrier counts as WIRED: a hook or stop check names it, or a script one of those names reads it.
INSTANCE_WIRING = (".claude/settings.json", ".claude/settings.local.json", ".claude/rules/stop-checks.json")
CORE_WIRING = ("hooks/hooks.json", "hooks/pretool-gates.json")
REPLAY_N = re.compile(r"\b(\d+)\s*(?:of|/)\s*(\d+)\b")
NOTE_KEY = re.compile(r"^(?:_|(?:note|why|reason|comment|description)$)")   # prose beside the wiring, not wiring
SCRIPT_IN = re.compile(r"[\w$./{}\"-]*?([\w./-]+\.(?:cjs|js|mjs|py|sh))")


def root_fix_unproven(root, carrier, carrier_test, replay, run):
    """A root fix is proven four ways, each read here, not claimed (2026-11-29, proving instance: a case went in as
    root-now with no mechanism - caught up by hand, the register said "built"). Returns None when proven, else what is
    missing:
    (1) EXISTS   - --carrier names the file of the mechanism (relative to the brain root);
    (2) WIRED    - a hook or stop check names it, or a script one of those names reads it (a carrier without a trigger
                   is the second-to-last step); a note or a reason beside the wiring is prose and wires nothing;
    (3) TESTED   - --carrier-test is a fixture command that RUNS green now, not a probe of a file or a word, and it is
                   THIS mechanism's fixture: the command or a script it starts names the carrier's file;
    (4) REPLAYED - --replay states "<n> of <m>" with n >= 1 and m >= 2: run over the history, the fix catches the
                   incident and kin. "1 of 1" is the incident itself.
    (2)-(4) sharpened by audit-audit 2026-12-21 AA-7: an empty gate named only in a `_note`, with `git status` as its
    test and "1 of 1" as its replay, read as proven all four ways."""
    car = carrier.split()[0] if carrier and carrier.split() else ""
    if not car or not os.path.isfile(os.path.join(root, car)):
        return "(1) --carrier names no existing FILE"
    rel = car.replace("\\", "/")
    if not wired_carrier(root, rel):
        return (f"(2) {rel} is named by no hook or stop check ({', '.join(INSTANCE_WIRING + CORE_WIRING)}, "
                "~/.claude/settings.json), and no script those wire reads it - built but never triggered")
    if not carrier_test:
        return "(3) --carrier-test, the fixture command of the mechanism, is missing"
    if reconciler().form_only(carrier_test):
        return f"(3) --carrier-test `{carrier_test[:60]}` is a probe of a file or a word, no fixture - name the suite that runs the mechanism"
    if not tests_carrier(root, carrier_test, rel):
        return (f"(3) --carrier-test `{carrier_test[:60]}` names {os.path.basename(rel)} nowhere, neither in the command nor in a "
                "script it starts - it is another mechanism's fixture")
    res = run(carrier_test)
    if res != "pass":
        return f"(3) --carrier-test did not pass ({res})"
    pairs = [(int(n), int(m)) for n, m in REPLAY_N.findall(replay or "")]
    if not pairs or any(n < 1 or m < 2 for n, m in pairs):
        return ('(4) --replay names no "<n> of <m>" with n >= 1 and m >= 2, or one of its counts is 0 (the fix run over the '
                'history, the incident among the hits; "1 of 1" is the incident itself)')
    return None


def tests_carrier(root, cmd, rel):
    """The fixture names the carrier: in the command (`node <carrier> --selftest`) or in a script the command starts."""
    base = os.path.basename(rel)
    if base in cmd:
        return True
    for m in SCRIPT_IN.finditer(cmd):
        try:
            if base in open(os.path.join(root, m.group(1)), encoding="utf-8", errors="replace").read():
                return True
        except OSError:
            continue
    return False


def wiring_text(raw):
    """The strings of a wiring file without its prose (NOTE_KEY). A file that is no JSON is read as it stands."""
    try:
        data = json.loads(raw.lstrip("\ufeff"))
    except ValueError:
        return raw
    out, todo = [], [data]
    while todo:
        x = todo.pop()
        if isinstance(x, dict):
            for k, v in x.items():
                if not NOTE_KEY.match(k):
                    out.append(k)
                    todo.append(v)
        elif isinstance(x, list):
            todo += x
        elif isinstance(x, str):
            out.append(x)
    return "\n".join(out)


def wired_carrier(root, rel):
    """WIRED: a wiring file names the carrier (by its brain path, or by its path inside the core for a core hook), or a
    script a wiring file names reads it by its file name. One level deep - a longer chain is named, not followed."""
    files = [os.path.join(root, w) for w in INSTANCE_WIRING] + [os.path.join(CORE, w) for w in CORE_WIRING] \
        + [os.path.expanduser(os.path.join("~", ".claude", "settings.json"))]
    texts = []
    for f in files:
        try:
            texts.append(wiring_text(open(f, encoding="utf-8").read()).replace("\\", "/"))
        except OSError:
            pass
    try:
        core_rel = os.path.relpath(os.path.join(root, rel), CORE).replace("\\", "/")
    except ValueError:  # Windows: brain and core on two drives have no relative path, so the carrier is not in the core
        core_rel = ".."
    names = {rel} | ({core_rel} if not core_rel.startswith("..") else set())
    if any(n in t for t in texts for n in names):
        return True
    base, target = os.path.basename(rel), os.path.abspath(os.path.join(root, rel))
    for t in texts:
        for m in SCRIPT_IN.finditer(t):
            p = re.sub(r"^.*(?:CLAUDE_PROJECT_DIR|CLAUDE_PLUGIN_ROOT)\}?/", "", m.group(1))
            for cand in (os.path.join(root, p), os.path.join(CORE, p)):
                if os.path.isfile(cand) and os.path.abspath(cand) != target:
                    try:
                        if base in open(cand, encoding="utf-8", errors="replace").read():
                            return True
                    except OSError:
                        pass
    return False


def cmd_new(a, today, run, path):
    notes = []
    way, why, note = normalise_way(a.way, a.why)
    if not way:
        return refuse(note)
    a.way, a.why = way, why
    if note:
        notes.append(note)
    for name in ("why", "thinking", "class_", "check", "cause", "incident", "invariant", "replay"):
        if not (getattr(a, name) or "").strip():
            return refuse(f"--{name.rstrip('_')} is empty - a case names its way, its reason, its thinking, its class and its check")
    known = weakness_classes()
    if not known:
        print(f"case-register: the weakness classes cannot be read ({WEAKNESS_DOC})", file=sys.stderr)
        return 2
    sh, note = normalise_should_have(a.should_have, known)
    if sh is None:
        return refuse(note)
    if note:
        notes.append(note)
    recheck = (datetime.date.fromisoformat(today) + datetime.timedelta(days=RECHECK_DAYS)).isoformat()
    if a.way != "root-now" and not replay_counted(a.replay):
        a.replay = f"none - not counted (given: {a.replay.strip()}) - recheck {recheck}"
        notes.append(f"replay carries no count - written as 'none - not counted ... - recheck {recheck}'")
    text = open(path, encoding="utf-8").read()
    if re.search(rf"(?m)^id:[ \t]*{re.escape(a.id)}[ \t]*$", text):
        return refuse(f"id {a.id} stands in the register already")
    if a.way == "root-now":
        why_not = root_fix_unproven(a.root, a.carrier, a.carrier_test, a.replay, run)
        if why_not:
            return refuse(f"way root-now is a mechanism proven four ways - {why_not}. A step caught up by hand is no "
                          "root fix: take way todo or agent until the mechanism stands")
    res, refusal = check_refusal(a.check, run)
    if refusal:
        return refuse(refusal)
    if a.way != "root-now" and res == "pass":
        return refuse("the check is green NOW, so it does not measure the symptom this case leaves open - write the "
                      f"command that shows the problem. {AUDIT_HINT}")
    status = (f"effective {today}" if res == "pass" else "built") if a.way == "root-now" else "way-chosen"
    lines = [f"## {today} — {a.title}", f"id: {a.id}", f"incident: {a.incident}", f"cause: {a.cause}",
             f"invariant: {a.invariant}"]
    if a.effect:
        lines.append(f"effect: {a.effect}")
    lines += [f"class: {a.class_}", f"way: {a.way} — {a.why}", f"thinking: {a.thinking}",
              f"carrier: {a.carrier or 'none yet - see way'}"]
    if a.carrier_test:
        lines.append(f"carrier-test: {a.carrier_test}")
    if a.related:
        lines.append(f"related: {a.related}")
    lines += [f"replay: {a.replay}", f"check: {a.check}", f"status: {status}", f"recheck: {recheck}"]
    if a.found_by:
        lines.append(f"found-by: {a.found_by}")
    lines.append(f"should-have: {sh}")
    write(path, text.rstrip("\n") + "\n\n" + "\n".join(lines) + "\n")
    for n_ in notes:
        print(f"normalised: {n_}")
    print(f"registered {a.id}: way {a.way}, check {res}, status {status}, recheck {recheck}")
    return 0


def cmd_check(a, today, run, path):
    _head, entries = split(open(path, encoding="utf-8").read())
    fell, moved, unmeasured, waits, ran = [], [], [], [], 0
    changed = {}
    nxt = (datetime.date.fromisoformat(today) + datetime.timedelta(days=RECHECK_DAYS)).isoformat()
    for e in entries:
        status, check, eid = field(e, "status"), field(e, "check"), field(e, "id") or "?"
        # a duplicate counts under its twin; a retired case has nothing left to measure - re-running it would report a
        # false relapse
        if not status or not check or (a.id and eid != a.id) or status.startswith(("duplicate", "retired")):
            continue
        if not a.all and not a.id and (field(e, "recheck") or "") > today:
            continue
        if AUDIT.match(check):
            waits.append(eid)   # measured by a later audit's count, never by a command
            continue
        res = run(check)
        ct = field(e, "carrier-test")
        if res == "pass" and ct:
            res = run(ct)   # the mechanism's own fixture is rechecked too: a carrier that broke is no longer a root fix
        ran += 1
        if res not in ("pass", "fail"):
            unmeasured.append(f"{eid} ({res})")
            continue
        word = status.split()[0]
        way = ((field(e, "way") or "").split() or [""])[0]
        if res == "pass" and way != "root-now" and word not in ("effective", "resolved"):
            # a todo/agent/limit case whose symptom check is green is no fix - no mechanism was built, so the check
            # either never measured the symptom or the work happened elsewhere. Said, never flipped to effective.
            unmeasured.append(f"{eid} (way {way}, check green - re-judge: does the check show the symptom?)")
            continue
        if res == "pass":
            if word in ("effective", "resolved"):
                new = re.sub(r"\s*·\s*rechecked.*$", "", status) + f" · rechecked {today}"
            else:
                new = f"effective {today}"
                moved.append(f"{eid}: {word} -> effective")
        elif word in ("effective", "resolved"):
            new = f"open — recheck failed {today} (was {status})"
            fell.append(eid)
        else:
            new = status   # the symptom is still there, as the status says
        if eid != "?":   # an entry without id cannot be found again after the re-read: left as it is
            changed[eid] = set_field(set_field(e, "status", new), "recheck", nxt)
    # The checks can run for minutes; another writer may append meanwhile. Re-read and replace only the entries this run
    # changed (proving instance 2026-12-12: a run wrote its start state back and lost a new entry).
    head, now = split(open(path, encoding="utf-8").read())
    write(path, head + "".join(changed.get(field(x, "id") or "?", x) for x in now))
    print(f"case-register check: {ran} run · {len(moved)} became effective · {len(fell)} fell back · {len(unmeasured)} not measured")
    if waits:
        print(f"  wait for an audit's count ({len(waits)}): {', '.join(waits)}")
    for m in moved:
        print(f"  effective: {m}")
    for f in fell:
        print(f"!! a case marked effective shows its symptom again: {f} - it is open, find out why the fix did not hold")
    for u in unmeasured:
        print(f"  not measured: {u}")
    return 1 if fell else 0


def more(items, n=8):
    return ", ".join(items[:n]) + (f" (+{len(items) - n} more)" if len(items) > n else "")


def cmd_list(a, today, _run, path):
    _head, entries = split(open(path, encoding="utf-8").read())
    by, due, fell, classes, unjudged, nocar, dupkeys = Counter(), [], [], Counter(), 0, [], []
    for e in entries:
        # a field written twice is read by its first line only, so a carried case can show as uncarried
        keys = re.findall(r"(?m)^([a-z][a-z-]*):", e)
        d = sorted({k for k in keys if keys.count(k) > 1 and not k.startswith("was-") and k not in ("note", "update")})
        if d:
            dupkeys.append(f"{field(e, 'id') or '?'} ({'/'.join(d)})")
        status = field(e, "status")
        if not status:
            unjudged += 1
            continue
        word = (status.split() or ["?"])[0]
        by[word] += 1
        eid = field(e, "id") or "?"
        c = (field(e, "class") or "").strip().lower()
        if c and not c.startswith("none") and word != "duplicate":
            classes[c] += 1   # a retired case stays an instance of its class; a duplicate counts under its twin
        if word in ("retired", "duplicate"):
            continue
        if (field(e, "way") or "").startswith("root-now") and \
                ((field(e, "carrier") or "none").startswith("none") or not field(e, "carrier-test")):
            nocar.append(eid)
        if (field(e, "recheck") or "9999") <= today:
            due.append(eid)
        if "recheck failed" in status:
            fell.append(eid)
    rel = os.path.relpath(path, a.root).replace("\\", "/")
    print(f"case-register: {sum(by.values())} cases with a status ({', '.join(f'{k} {v}' for k, v in sorted(by.items())) or 'none'})"
          f" · {unjudged} older entries unjudged ({rel})")
    if fell:
        print(f"!! fell back after 'effective': {', '.join(fell)}")
    if nocar:
        print(f"!! {len(nocar)} case(s) marked root-now without a proven carrier (no mechanism file or no carrier-test): "
              f"{more(nocar)} - build the mechanism and name it, or set the way to todo/agent")
    if dupkeys:
        print(f"!! {len(dupkeys)} case(s) carry a field twice, only the first line is read: {more(dupkeys)} - merge them")
    if due:
        print(f"  recheck due: {', '.join(due)}")
    if a.classes:
        for c, n in classes.most_common():
            if n >= 3:
                print(f"  class with {n} cases: {c}")
    return 1 if fell else 0


SETTABLE = ("carrier", "carrier-test", "replay", "way", "check", "should-have", "related", "cause", "status")
RETIRED = re.compile(r"^\s*retired\b\s*[—–:,;\-]*\s*(.*)$", re.I | re.S)


def cmd_set(a, today, run, path):
    """Fill or change one field of an existing case; the old value is kept as `was-<field>:`. A carrier-test must run
    green now; a case on way root-now must pass the same four-part proof as `new`, and goes to built when it does. A
    check that is green now on an existing case makes it `resolved` (symptom gone, root not proven), never effective."""
    fld, value = a.field, a.value
    if fld not in SETTABLE:
        return refuse(f"--field is one of {', '.join(SETTABLE)}")
    note = None
    if fld == "should-have":
        known = weakness_classes()
        if not known:
            print(f"case-register: the weakness classes cannot be read ({WEAKNESS_DOC})", file=sys.stderr)
            return 2
        value, note = normalise_should_have(value, known)
        if value is None:
            return refuse(note)
    if fld == "way" and (not value.split() or value.split()[0] not in WAYS):
        return refuse(f"way must start with one of {', '.join(WAYS)}")
    if fld == "status":
        m = RETIRED.match(value)
        if not m:
            return refuse("status is set by hand only to `retired - <reason>`; the others are measured by check")
        if len(m.group(1).strip()) < 10:
            return refuse("retired names its reason in a sentence (carrier removed on whose word, check can no longer run because ...)")
        value = f"retired {today} — {m.group(1).strip()}"
    text = open(path, encoding="utf-8").read()
    m = re.search(rf"(?m)^id:[ \t]*{re.escape(a.id)}[ \t]*$", text)
    if not m:
        return refuse(f"no case {a.id} in the register")
    k = text.rfind("\n## ", 0, m.start()) + 1
    e = text.find("\n## ", m.start())
    e = e + 1 if e >= 0 else len(text)
    block = text[k:e]
    if fld == "carrier-test":
        res = run(value)
        if res != "pass":
            return refuse(f"--value `{value}` did not pass ({res})")
    if fld == "check":
        way = (re.search(r"(?m)^way:[ \t]*(\S+)", block) or [None, ""])[1]
        res, refusal = check_refusal(value, run)
        if refusal:
            return refuse(refusal)
        if way != "root-now" and res == "pass":
            block = re.sub(r"(?m)^status:[ \t]*(.*)$",
                           lambda s: f"status: resolved {today} — symptom check green, root not proven\nwas-status: {s.group(1)}",
                           block, count=1)
            note = "check green now: status set to resolved (symptom gone, root not proven)"
    line = re.search(rf"(?m)^{re.escape(fld)}:[ \t]*(.*)$", block)
    if line:
        block = block[:line.start()] + f"{fld}: {value}\nwas-{fld}: {line.group(1)}" + block[line.end():]
    else:
        block = block.rstrip("\n") + f"\n{fld}: {value}\n"

    def get(f):
        return (re.search(rf"(?m)^{re.escape(f)}:[ \t]*(.*)$", block) or [None, ""])[1]
    if fld != "status" and get("way").split()[:1] == ["root-now"]:
        why_not = root_fix_unproven(a.root, get("carrier"), get("carrier-test"), get("replay"), run)
        if why_not:
            return refuse(f"the case is on way root-now and its proof fails - {why_not}")
        block = re.sub(r"(?m)^status:[ \t]*(open|way-chosen|resolved)\b.*$", f"status: built {today}", block, count=1)
    write(path, text[:k] + block + text[e:])
    if note:
        print(f"normalised: {note}")
    print(f"set {a.id}: {fld}")
    return 0


def refuse(why):
    print(f"refused: {why}")
    return 1


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    sub = ap.add_subparsers(dest="cmd", required=True)
    n = sub.add_parser("new")
    for k in ("id", "title", "incident", "cause", "invariant", "replay", "way", "thinking", "check", "should-have"):
        n.add_argument("--" + k, required=True)
    n.add_argument("--why", default="", help="the reason for the way; may also follow the way in --way (todo - because ...)")
    n.add_argument("--class", dest="class_", required=True)
    for k in ("carrier", "carrier-test", "effect", "related", "found-by"):
        n.add_argument("--" + k, default="")
    c = sub.add_parser("check")
    c.add_argument("--id")
    c.add_argument("--all", action="store_true")
    sub.add_parser("list").add_argument("--classes", action="store_true", help="also print every class with 3+ cases")
    st = sub.add_parser("set")
    st.add_argument("--id", required=True)
    st.add_argument("--field", required=True)
    st.add_argument("--value", required=True)
    a = ap.parse_args(argv)
    a.root = os.path.abspath(a.root)
    notes = []
    try:
        run = runner(a.root, notes)
    except (OSError, AttributeError, ImportError) as e:
        print(f"case-register: the check runner is not readable ({e})", file=sys.stderr)
        return 2
    path = register_path(a.root, notes)
    for x in notes:
        print(f"case-register: {x}", file=sys.stderr)
    if not os.path.isfile(path):
        print(f"case-register: no register file ({os.path.relpath(path, a.root)}; template: templates/carrier-register.md)",
              file=sys.stderr)
        return 2
    return {"new": cmd_new, "check": cmd_check, "list": cmd_list, "set": cmd_set}[a.cmd](a, a.today, run, path)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
    sys.exit(main(sys.argv[1:]))
