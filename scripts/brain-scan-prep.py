#!/usr/bin/env python3
"""brain-scan-prep.py — the deterministic half of the brain-scan: return channel, machine
checks and deep-check recommendation, before any judging agent spends a token.

WHY (audit of the audit process, measured 2026-10-09 on the proving brain):
  * The scan was a one-way funnel. Three producers appended proposals to the order list,
    nobody read their outcome: 68 proposals lay 3-5 weeks, 13 of them already done without
    anyone noticing, about a quarter of report-only measures vanished silently, and the
    same finding was reported up to ten times (CLAUDE.md size, hard-coded paths 9 -> 111
    lines) without ever becoming a decision. So every run now STARTS with what became of
    the last run's findings, and a finding seen a third time is a decision, not a line.
  * Two checklist sections (invariant register, self-check) had no executor at all, and
    the "MECHANISM due" lines of the register reached nobody. They are scripts — they run
    here, with the boundary detectors (local machinery, loose commitments) next to them.
  * The context-gathering agent cost ~121k tokens per run for reading three files.
  * The deep-check triggers (coherence-scan after many new rules, ...) were prose; the
    coherence trigger had been torn for weeks and no report said so.

What it does (read-only on the brain; writes only into --out):
  1. RETURN CHANNEL — reads the newest earlier report's finding index and the order list,
     and states per earlier finding: done / decided / dropped / still-open / vanished
     (vanished = it stood in the report and nowhere else). Counts in how many earlier
     reports each key appeared; seen twice and not settled = decision-due (if the scan
     finds it again, that is the third time).
  2. MACHINE CHECKS — effect-check, invariant-check (instance register), brain-selftest,
     local-machinery, commitments, fork-drift (network), decision-review (how the brain asked and acted
     alone, from the transcripts), recorder-report (would a recording gate have blocked); each turned into findings of the scan's finding shape.
     A script absent from this core checkout is reported ONCE as "not available".
  3. DEEP CHECK — one deterministic line per triggered deep check, with why and the price:
     the median of this machine's own run records (scripts/run-price.py), the old fixed
     number only as a marked fallback. It never starts anything.
  4. SUPPRESSION — entries of .claude/rules/suppressed-findings.json (scripts/suppressed-findings.py)
     hold back a machine finding whose title matches, and an earlier key they name reads
     "suppressed" in the return channel (never decision-due); the head says how many. An
     entry without reason, decider or expiry, or past it, suppresses nothing and is itself a
     P2 finding. The active list goes to <out>/suppressed.json for the scan agents.

Finding index (written by the report stage, read here on the next run) — one line each,
under a heading `## Finding index`:
    - key: <slug> | severity: <P0|P1|P2|INFO> | exit: <exit> | title: <title>
Exits (skill backlog-catch-up): done-already, ai-does-it, other-side, parked,
later-at-system, drop, operator-decision.
Order-list entries reference a finding by `id: <key>`. Markers for decided/dropped are
English built in; other languages are instance data in `.claude/rules/brain-scan-prep.json`
{"decided": [regex...], "dropped": [regex...]}.
An unchecked order-list entry containing the token `rebuild-ahead` announces a structural
rebuild (deep-check trigger for full-audit).

Usage: brain-scan-prep.py --out DIR [--repo DIR] [--today YYYY-MM-DD] [--core DIR]
                          [--memory-dir DIR] [--runs-dir DIR] [--skip-machine]
--runs-dir: the run-record dir the price is read from (default ~/.claude/projects/<munged repo>).
Writes: <out>/return-channel.json, <out>/scan-machine.json, <out>/report-machine.md,
        <out>/suppressed.json
Prints: human lines, then ONE last line: {"brain_scan_prep": {...}} (small summary).
Exit 0 always — a scan must still run when a check cannot.
"""
import argparse
import concurrent.futures
import datetime
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # OS-9: cp1252 + CRLF on Windows
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):
    pass

EXITS = ("done-already", "ai-does-it", "other-side", "parked", "later-at-system", "drop",
         "operator-decision")
INDEX_LINE = re.compile(r"^- key: ([a-z0-9][a-z0-9-]*) \| severity: (P0|P1|P2|INFO) \| "
                        r"exit: ([a-z-]+) \| title: (.*)$")
DATE = re.compile(r"\b(20\d\d-\d\d-\d\d)\b")
DECIDED = [r"\bdecided\b", r"\bdecision taken\b"]
DROPPED = [r"\bdropped\b", r"\bsuperseded\b", r"\bwithdrawn\b"]
NEW_RULES_MIN = 5
MEM_LINES, MEM_BYTES, MEM_NEAR = 200, 25600, 0.9


def sibling(name):
    """A script next to this one as a module (its file name has a hyphen)."""
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), Path(__file__).resolve().parent / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


RUN_PRICE = sibling("run-price")
SUPPRESS = sibling("suppressed-findings")


def read(p):
    try:
        return Path(p).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def report_date(p):
    m = DATE.search(Path(p).name)
    return m.group(1) if m else ""


def parse_index(text):
    """The finding index of one report: {key: {severity, exit, title}}; None = no index."""
    if not re.search(r"^## Finding index\s*$", text, re.M):
        return None
    out = {}
    for line in text.splitlines():
        m = INDEX_LINE.match(line.strip())
        if m:
            out[m.group(1)] = {"severity": m.group(2), "exit": m.group(3), "title": m.group(4).strip()}
    return out


def parse_orders(text):
    """Order-list entries: [{checked, section, text, ids}] — an entry is a `- [ ]`/`- [x]`
    line plus every following line up to the next entry or heading."""
    entries, cur, section = [], None, ""
    for line in text.splitlines():
        if line.startswith("## "):
            section, cur = line[3:].strip(), None
            continue
        m = re.match(r"^- \[([ xX])\]", line)
        if m:
            cur = {"checked": m.group(1) != " ", "section": section, "text": line}
            entries.append(cur)
        elif cur is not None:
            cur["text"] += "\n" + line
    # `id:` on its own line or inside the entry line (`... | id: x | class: todo`, the field form of the
    # order-list convention). Measured 2026-11-10 on the Windows instance (audit-audit): all 232 ids of its
    # order list stand mid-line, none at a line start, so the return channel called 36 tracked findings
    # "vanished".
    for e in entries:
        e["ids"] = set(re.findall(r"(?:^|[|\s])id:\s*([A-Za-z0-9][A-Za-z0-9_.-]*)", e["text"], re.M))
    return entries


def ordered_open(entries):
    """Unchecked items in the ordered section — German or English template heading."""
    return [e for e in entries if not e["checked"] and re.match(r"(Open|Offen)\b", e["section"])]


def title_of(entry):
    m = re.search(r"\*\*(.+?)\*\*", entry["text"])
    return (m.group(1) if m else entry["text"].splitlines()[0])[:120]


def return_channel(reports, orders, markers, suppress=()):
    """State of every finding of the newest indexed earlier report."""
    indexed = [(p, parse_index(read(p))) for p in reports]
    latest = reports[-1] if reports else None
    latest_index = indexed[-1][1] if indexed else None
    seen = {}
    for _, idx in indexed:
        for k in (idx or {}):
            seen[k] = seen.get(k, 0) + 1
    rows = []
    if latest_index:
        by_id = {}
        for e in orders:
            for i in e["ids"]:
                by_id.setdefault(i, []).append(e)
        for key, f in latest_index.items():
            hits = by_id.get(key, [])
            text = "\n".join(e["text"] for e in hits)
            if any(SUPPRESS.matches(s, key, f["title"]) for s in suppress):
                state = "suppressed"  # dropped on purpose, with reason and expiry: never decision-due
            elif f["exit"] == "done-already" or any(e["checked"] or re.match(r"(Done|Erledigt)\b", e["section"]) for e in hits):
                # "done" without a check line is a claim (audit-audit 2026-11-02, macOS instance: on 10-30 seven keys the
                # return channel called done came back; the six that returned after a tick all had no check:). It keeps
                # counting toward a decision; only a done entry with a check stops the count.
                # An index exit done-already is the scan's own reading at that run and stays done.
                proven = f["exit"] == "done-already" or any(re.search(r"^\s*(?:[-*]\s+)?check:\s*(?!none\b)\S", e["text"], re.M) for e in hits)
                state = "done" if proven else "done-unproven"
            elif f["exit"] == "drop" or any(re.search(r, text, re.I) for r in markers["dropped"]):
                state = "dropped"
            elif hits and any(re.search(r, text, re.I) for r in markers["decided"]):
                state = "decided"
            elif hits:
                state = "still-open"
            else:
                state = "vanished"
            rows.append({"key": key, "title": f["title"], "severity": f["severity"], "exit": f["exit"],
                         "state": state, "seen": seen.get(key, 1)})
    decision_due = [r["key"] for r in rows if r["seen"] >= 2 and r["state"] in ("still-open", "vanished", "done-unproven")]
    return {
        "previous_report": str(latest) if latest else None,
        "previous_has_index": latest_index is not None,
        "earlier": rows,
        "decision_due": decision_due,
    }


def dated_lines_after(paths, after):
    n = 0
    for p in paths:
        for line in read(p).splitlines():
            ds = DATE.findall(line)
            if ds and (after is None or max(ds) > after):
                n += 1
    return n


def deep_checks(repo, rc, orders, mem_dir, prices=None):
    why = {}  # check -> reasons; two reasons for one check are ONE recommendation
    prices = prices or {}

    def price(name):
        """'~2.6M tokens per run, <median of n run(s) on this machine | fallback ...>' (scripts/run-price.py)."""
        return RUN_PRICE.price_line(name, prices.get(name)).split(": ", 1)[1]

    def say(check, reason):
        why.setdefault(check, []).append(reason)

    # kohaerenz-scan/ = the folder before the LA1 rename (2026-08-14); registers written there still count
    regs = sorted([p for d in ("coherence-scan", "kohaerenz-scan")
                   for p in (repo / "docs/research" / d).glob("register-*.md")], key=report_date)
    last_reg = report_date(regs[-1]) if regs else None
    rule_files = [repo / "CLAUDE.md"] + sorted((repo / ".claude/rules").rglob("*.md"))
    n = dated_lines_after([p for p in rule_files if p.is_file()], last_reg)
    if n >= NEW_RULES_MIN:
        since = f"since the last coherence register ({last_reg})" if last_reg else "and no coherence register yet"
        say("coherence-scan", f"{n} new dated rule lines {since}")
    recurring = [r for r in rc["earlier"] if r["seen"] >= 3 and r["state"] in ("still-open", "vanished")]
    if recurring:
        say("coherence-scan", f"{len(recurring)} finding(s) came back a third time without a fix "
                              f"({', '.join(r['key'] for r in recurring[:3])}) — the source keeps producing them")
    idx = mem_dir / "MEMORY.md"
    if idx.is_file():
        raw = idx.read_bytes()
        nl = raw.count(b"\n") + (0 if raw.endswith(b"\n") or not raw else 1)
        if nl >= MEM_LINES * MEM_NEAR or len(raw) >= MEM_BYTES * MEM_NEAR:
            say("memory-dream", f"memory index at {nl}/{MEM_LINES} lines, {len(raw)}/{MEM_BYTES} bytes")
    ahead = [e for e in orders if not e["checked"] and "rebuild-ahead" in e["text"]]
    if ahead:
        say("full-audit", f"the order list announces a structural rebuild ({title_of(ahead[0])})")
    # Under the 14-day cadence a coherence trigger suggests the PARTIAL run (operator decision 2026-11-02, macOS
    # instance: four full runs in 24 days, ~6.7 M tokens over the cadence) — args partial: {since: <last register>}.
    lines = []
    for c, r in why.items():
        if c == "coherence-scan" and last_reg:
            try:
                age = (datetime.date.today() - datetime.date.fromisoformat(last_reg)).days
            except ValueError:
                age = None
            if age is not None and age < 14:
                lines.append(f"deep check suggested: coherence-scan PARTIAL (args partial: {{since: \"{last_reg}\"}}) — "
                             f"{'; '.join(r)} — the last full register is {age} day(s) old, a full run waits for day 14; "
                             f"a partial run audits only the rule files changed since, three lenses")
                continue
        lines.append(f"deep check suggested: {c} — {'; '.join(r)} — price: {price(c)} "
                     f"(brain-scan {price('brain-scan').split(' per run')[0]})")
    return lines


# ── machine checks ─────────────────────────────────────────────────────────
# Sections an instance checklist may number its own way: their executor finds them by title or runs them by name
# (the shared-memory agent; invariant-check in machine()).
COVERED_BY_TITLE = re.compile(r"shared[ -]memory|invarian", re.I)


def extra_sections(checklist, workflow):
    """Numbered sections of the instance's checklist that no executor of the workflow names ("7c", "12").
    Measured 2026-12-22: an instance had added 7c and 7d; the scan skipped both without a word, because the fixture
    compares only the core template with the executor line."""
    line = re.search(r"^// SECTION_EXECUTORS:(.*)$", workflow, re.M)
    known = set(re.findall(r"(\w+)=", line.group(1))) if line else set()
    return [f"{n}. {t.strip()}" for n, t in re.findall(r"^## (\d+[a-z]?)\.[ \t]+(.+)$", checklist, re.M)
            if n not in known and not COVERED_BY_TITLE.search(t)]


def run(cmd, cwd, timeout, env=None):
    try:
        p = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=timeout,
                           env={**os.environ, **env} if env else None)
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        return None, f"timeout after {timeout}s"
    except OSError as e:
        return None, str(e)


def F(sev, title, state=None):
    f = {"severity": sev, "title": title[:400]}
    if state:
        f["state"] = state
    return f


def crash(name, rc, out):
    tail = " ".join(out.strip().splitlines()[-2:])[:200]
    return F("P1", f"{name} did not complete (rc={rc}): {tail} — a crash, not a finding about the brain")


def map_effect(rc, out, skip_e6):
    rows = re.findall(r"^(OK|ROT|WARN|INFO)\s+(E\d+)\s+(.*)$", out, re.M)
    if rc not in (0, 1) or not rows:
        return [crash("effect-check.sh", rc, out)]
    res, ok = [], []
    for kind, eid, rest in rows:
        if skip_e6 and eid == "E6":
            continue
        if kind == "OK":
            ok.append(eid)
        else:
            res.append(F({"ROT": "P1", "WARN": "P2", "INFO": "INFO"}[kind], f"effect-check {eid}: {rest.strip()}"))
    if ok:
        res.append(F("OK", f"effect-check {', '.join(ok)} green", "verified"))
    return res


def map_invariants(rc, out):
    if rc not in (0, 1):
        return [crash("invariant-check.py", rc, out)]
    drift = [l.strip() for l in out.splitlines() if re.search(r"NEW site:|drift:|vanished:|search failed:", l)]
    due = len(re.findall(r"MECHANISM due", out))
    res = [F("P1", f"invariant register drift ({len(drift)} line(s)): {'; '.join(drift[:3])}")] if drift else []
    if due:
        res.append(F("P2", f"invariant register: {due} class(es) with a MECHANISM due — they have no other reader"))
    if not res:
        res.append(F("OK", "invariant-check: no drift, no mechanism due", "verified"))
    return res


def map_selftest(rc, out):
    if rc == 0:
        return [F("OK", "brain-selftest: everything that has a proof passed it", "verified")]
    if rc == 1 and "SELF-TEST: FAILURE" in out:
        bad = [l.strip() for l in out.splitlines() if l.strip().startswith(("!!", "FAIL"))]
        return [F("P1", f"brain-selftest failed: {'; '.join(bad[:4]) or 'see the self-test output'}")]
    return [crash("brain-selftest.sh", rc, out)]


def map_lines(name, rc, out, loud_prefix, summary_prefix, sev):
    if rc != 0:
        return [crash(name, rc, out)]
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    summ = [l for l in lines if l.startswith(summary_prefix)]
    hits = [l for l in lines if l.startswith(loud_prefix)]
    res = [F(sev, f"{name}: {h[:300]}") for h in hits[:10]]
    if len(hits) > 10:
        res.append(F(sev, f"{name}: {len(hits) - 10} more line(s) of the same kind"))
    if not hits:
        res.append(F("OK", f"{name}: {summ[-1] if summ else 'nothing to report'}", "verified"))
    return res


def map_fork_drift(rc, out):
    """fork-drift.py exits 2 when GitHub could not be read — an unchecked source, said as such,
    not a crash of the brain's machinery and never 'no drift'."""
    if rc == 2:
        line = next((l.strip() for l in out.splitlines() if l.startswith("fork drift summary:")), out.strip()[:200])
        return [F("P2", f"fork-drift: {line}")]
    return map_lines("fork-drift", rc, out, "!!", "fork drift summary:", "P2")


def map_decision_review(rc, out):
    """How often this brain asked its human, how often needlessly, and where it acted alone and was corrected.
    The numbers are the trend; candidates are hints the scan confirms or rejects; a proposal needs two confirmed."""
    if rc != 0:
        return [crash("decision-review", rc, out)]
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    res = [F("INFO", "decision-review: " + " · ".join(l for l in lines[:3] if not l.startswith("candidates")))]
    n = sum(1 for l in out.splitlines() if re.match(r"^  [0-9a-f]{8} ", l))
    if n:
        res.append(F("INFO", f"decision-review: {n} candidate(s) — confirm or reject each "
                             "(core/scripts/decision-review.py --confirm/--reject <id>)"))
    res += [F("P2", "decision-review: " + l[len("PROPOSAL: "):]) for l in lines if l.startswith("PROPOSAL: ")]
    return res


RC_SUMMARY = re.compile(r"corrections (\d+) · reply named a cause (\d+).*?without a mechanism write in the same turn (\d+)")


def map_root_cause(rc, out, *_):
    """The cause-review count: due when a correction stayed without a cause, or a cause without a mechanism."""
    m = RC_SUMMARY.search(out or "")
    if rc != 0 or not m:
        return [crash("root-cause-gate --review", rc, out)]
    corr, named, bare = (int(x) for x in m.groups())
    if corr - named > 0 or bare > 0:
        return [F("P2", f"root-cause review due: {corr} correction(s) since the last scan, {corr - named} without a "
                        f"cause in the reply, {bare} turn(s) named a cause without a mechanism — run skill "
                        "root-cause-review (report only) and decide the classes it groups")]
    return []


LEFTOVER_DAYS = 7


def unread_logs(repo, core):
    """A log in .claude-state/ that no file but its writer names has no reader (audit-audit 2026-11-02, macOS instance:
    claim-gate, mdm-hint and three guard logs were written for weeks and read by nothing). A reader is any second file
    under the brain's or the core's scripts/helpers/skills, or a stop-checks row whose recorder recorder-report reads.
    `<marker>.runs.jsonl` has one: local-machinery.py builds its name from the marker, no file spells it out. A log
    nobody has written for LEFTOVER_DAYS days is no open question but what a removed check left behind: counted in one
    INFO line. Measured 2026-12-23 on the macOS instance: 48 lines, 22 of them run traces, 13 leftovers."""
    state = repo / ".claude-state"
    if not state.is_dir():
        return []
    texts = []
    for base in (repo / "scripts", repo / ".claude", core / "scripts", core / "helpers", core / "skills"):
        if base.is_dir():
            for p in base.rglob("*"):
                if p.is_file() and p.suffix in (".py", ".sh", ".cjs", ".js", ".json", ".md") and p.stat().st_size < 2_000_000:
                    try:
                        texts.append(p.read_text(encoding="utf-8", errors="ignore"))
                    except OSError:
                        pass
    # The dispatcher names a recorder's log after its marker (<marker>.jsonl); recorder-report reads every one.
    read_by_report = set()
    out = []
    try:
        cfg = json_file.load(repo / ".claude/rules/stop-checks.json", {})
    except json_file.Unreadable as e:  # said, not read as "no recorders" (weak-checks audit 2026-11-29)
        out.append(F("P2", f"{e} - its recorders' logs are judged below as if none were registered; fix the file"))
        cfg = {}
    for c in (cfg.get("checks") or []) if isinstance(cfg, dict) else []:
        if isinstance(c, dict) and c.get("mode") == "record" and c.get("marker"):
            read_by_report.add(c["marker"].lower() + ".jsonl")
    left = []
    for log in sorted(state.glob("*.jsonl")) + sorted(state.glob("*.log")):
        if log.stat().st_size == 0 or re.search(r"\.(?:\d+|runs)\.jsonl$", log.name) or log.name in read_by_report:
            continue
        stem = log.name.rsplit(".", 1)[0]
        named = sum(1 for t in texts if log.name in t or f"'{stem}'" in t or f'"{stem}"' in t)
        if named < 2 and time.time() - log.stat().st_mtime > LEFTOVER_DAYS * 86400:
            left.append(log)
        elif named < 2:
            out.append(F("P2", f"log without a reader: .claude-state/{log.name} ({log.stat().st_size // 1024} KB) — "
                               "named by at most its writer; give it a reader (a scan job, recorder-report) or stop writing it"))
    if left:
        out.append(F("INFO", f"{len(left)} log(s) nobody has written for {LEFTOVER_DAYS} days and nothing reads "
                             f"({sum(p.stat().st_size for p in left) // 1024} KB): {', '.join(p.name for p in left)} - left by removed checks"))
    return out


def new_holds(repo, last_date):
    """A recorder line, not a hold (audit-audit 2026-12-14 AA-31): the Stop checks that BLOCK now and did not at the last
    scan (new rows, or record raised to block) are counted, and the ones whose row carries no `hold` object with `class`,
    `level` and `replaces` are named - 12 new Stop rows in 14 days were all `block`, few said which class, level or what
    they replace. Baseline: the file as of the last scan date, from git; no date or no history = every block row is new.
    Both sides read the instance file, not `stop-dispatcher.cjs --list`: the baseline is a git revision `--list` cannot
    read, and template rows counted on the current side only would look new - so a row that comes only from the
    template is not counted (open question: count it once both sides can be read through `--list`)."""
    rel = ".claude/rules/stop-checks.json"

    def blocking(text):
        try:
            cfg = json.loads(text.lstrip(chr(0xFEFF)))
        except ValueError:  # CHECK-OK: an unparseable file is named by unread_logs (the current one) - here it only means no baseline, every block row counts as new
            return None
        # The dispatcher blocks on every row whose mode is not "record" (stop-dispatcher.cjs: a missing or other mode
        # runs as a block), so that is what counts here; a row without label and marker is keyed by its cmd. A row with
        # none of the three cannot run in the dispatcher and is dropped - keyed by its position, a row inserted before it
        # made it look new (review of #1078).
        rows = cfg.get("checks") if isinstance(cfg, dict) else None
        return {str(k): c for c in (rows if isinstance(rows, list) else [])
                if isinstance(c, dict) and c.get("mode") != "record"
                and (k := c.get("label") or c.get("marker") or c.get("cmd"))}

    try:
        now = blocking((repo / rel).read_text(encoding="utf-8"))
    except OSError:  # CHECK-OK: a brain without a stop-checks file has no Stop holds to count; the reader of that file names a missing one elsewhere
        return []
    if now is None:
        return []
    old = {}
    if last_date:
        rc, rev = run(["git", "log", "-1", f"--before={last_date} 23:59:59", "--format=%H", "--", rel], repo, 30)
        if rc == 0 and rev.strip():
            rc, txt = run(["git", "show", f"{rev.strip()}:{rel}"], repo, 30)
            old = (blocking(txt) if rc == 0 else None) or {}
    new = [k for k in now if k not in old]
    bare = [k for k in new if not all(isinstance(now[k].get("hold"), dict) and now[k]["hold"].get(f)
                                      for f in ("class", "level", "replaces"))]
    if not bare:
        return []
    return [F("P2", f"{len(bare)} of {len(new)} Stop check(s) hold since the last scan and name no class, level or what "
                    f"they replace: {', '.join(bare[:8])} - add `\"hold\": {{\"class\", \"level\", \"replaces\"}}` to the row "
                    "(a record line, not a hold: Manifest 3, the lowest level that carries it)")]


def model_fit(repo):
    """The model-fit record's reader, run by the scan (review of #1087: run-price's fit and `flaw` count reached a reader
    only by hand). One line: a finding where spawns ran over or under the class their task needs or wrote no fitting
    Model line, else a note with the count."""
    fits = RUN_PRICE.spawn_fit(repo)
    if not fits:
        return []
    tot = {k: sum(v[k] for v in fits.values()) for k in ("n", "over", "under", "flaw")}
    per = "; ".join(f"{t} {v['n']} (over {v['over']}, under {v['under']}, flawed {v['flaw']})" for t, v in sorted(fits.items()))
    if tot["over"] or tot["under"] or tot["flaw"]:
        return [F("P2", f"model fit, last 14 days: {tot['over']} spawn(s) over and {tot['under']} under the class their task "
                        f"needs, {tot['flaw']} with a missing or mismatched Model line, of {tot['n']} - {per} "
                        "(details: scripts/run-price.py)")]
    return [F("INFO", f"model fit, last 14 days: {tot['n']} spawn(s), every one on a fitting class with its Model line")]


def machine(repo, core, last_date, today):
    py = sys.executable or "python3"
    bash = shutil.which("bash") or "bash"
    S = core / "scripts"
    days = 14
    if last_date:
        try:
            days = max(1, (datetime.date.fromisoformat(today) - datetime.date.fromisoformat(last_date)).days)
        except ValueError:
            pass
    register = repo / "docs/maintenance/invariants.md"
    jobs = {
        "effect-check.sh": ([bash, str(S / "effect-check.sh"), str(repo)], 120),
        "invariant-check.py": ([py, str(S / "invariant-check.py"), str(register)], 180),
        # BRAIN_SELFTEST_BG=1: on a fixture-cache miss the self-test reports the previous verdict
        # (with its age) and re-measures in the background, as at session start. A cold run took
        # 776 s on a Windows brain (2026-10-25, ~110 fixtures, the slowest 30-60 s each), and the
        # whole prep step runs inside ONE tool call capped at 600 s (workflows/brain-scan.js) —
        # the old 420 s limit cut it, and no limit under that cap can hold a cold run.
        "brain-selftest.sh": ([bash, str(S / "brain-selftest.sh"), str(repo)], 420, {"BRAIN_SELFTEST_BG": "1"}),
        # --review-all: every declared deviation DUE for review, not only the oldest few the session start shows.
        "local-machinery.py": ([py, str(S / "local-machinery.py"), "--repo", str(repo), "--review-all"], 120),
        "commitments.py": ([py, str(S / "commitments.py"), "--repo", str(repo), "--days", str(days)], 120),
        # Operator corrections without a carrier line (2026-10-25): every entry of the feedback
        # protocol since the last scan names its Traeger/Carrier, or it is a finding.
        # One entry point for both strengths of the carrier question (2026-11-02): --presence is lesson-carriers.
        "carrier-audit.py": ([py, str(S / "carrier-audit.py"), "--presence", "--repo", str(repo),
                              "--since", str(last_date or "0000-00-00")], 60),
        # A dated state in rule prose ("alpha until <date>") that expired or disagrees with its record.
        "state-prose-lint.py": ([py, str(S / "state-prose-lint.py"), "--repo", str(repo), "--today", today], 30),
        # A carrier the rules name but that does not exist (operator order 2026-10-28, KS-82).
        "dead-carriers.py": ([py, str(S / "dead-carriers.py"), "--repo", str(repo)], 30),
        # Reads every transcript of the window: here and not at the session start.
        "decision-review.py": ([py, str(S / "decision-review.py"), "--root", str(repo), "--days", str(days)], 300),
        # The only reader of the stop dispatcher's recorder logs: would a recording gate
        # have blocked, how often? A due one is a decision: block, keep recording, unwire.
        "recorder-report.py": ([py, str(S / "recorder-report.py"), "--root", str(repo), "--days", str(days),
                                "--today", today], 60),
        # Network (GitHub): here and not at the session start, whose budget is seconds.
        "fork-drift.py": ([py, str(S / "fork-drift.py"), "--brain", str(repo)], 300),
        # The count behind skill root-cause-review (audit-audit 2026-11-02, macOS instance: its cadence "every
        # two weeks with the brain-scan" stood only in prose, nothing here ran it, the review never ran).
        "root-cause-gate.cjs": (["node", str(core / "helpers" / "root-cause-gate.cjs"), "--review",
                                 "--since", str(last_date or "0000-00-00")], 180, {"CLAUDE_PROJECT_DIR": str(repo)}),
    }
    where = {"root-cause-gate.cjs": core / "helpers"}
    missing = [n for n in jobs if not (where.get(n, S) / n).is_file()]
    findings = []
    if not register.is_file() and "invariant-check.py" not in missing:
        findings.append(F("INFO", "no invariant register at docs/maintenance/invariants.md — section not executed"))
        jobs.pop("invariant-check.py")
    run_jobs = {n: j for n, j in jobs.items() if n not in missing}
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        futs = {n: ex.submit(run, j[0], repo, j[1], j[2] if len(j) > 2 else None) for n, j in run_jobs.items()}
        out = {n: f.result() for n, f in futs.items()}
    if "effect-check.sh" in out:
        findings += map_effect(*out["effect-check.sh"], skip_e6="commitments.py" in out)
    if "invariant-check.py" in out:
        findings += map_invariants(*out["invariant-check.py"])
    if "brain-selftest.sh" in out:
        findings += map_selftest(*out["brain-selftest.sh"])
    if "local-machinery.py" in out:
        findings += map_lines("local-machinery", *out["local-machinery.py"], "!!", "local machinery summary:", "P1")
        rc_lm, out_lm = out["local-machinery.py"][:2]
        if rc_lm == 0:
            # One finding per due deviation: the scan judges each again (reason, carrier, use);
            # map_lines caps at ten, a review must not.
            findings += [F("P2", f"local-machinery review: {l.strip()[len('review: '):]} — judge again: reason still true, "
                                 "core or suite carries it by now, still used? then core PR, unwire, or reviewed: <today>")
                         for l in out_lm.splitlines() if l.strip().startswith("review: ")]
    if "commitments.py" in out:
        findings += map_lines("commitments", *out["commitments.py"], "loose commitment", "commitments summary:", "P2")
    if "carrier-audit.py" in out:
        findings += map_lines("lesson-carriers", *out["carrier-audit.py"], "lesson without carrier", "lesson-carriers summary:", "P2")
    if "state-prose-lint.py" in out:
        findings += map_lines("state-prose", *out["state-prose-lint.py"], "state in prose:", "state-prose summary:", "P2")
    if "dead-carriers.py" in out:
        findings += map_lines("dead-carriers", *out["dead-carriers.py"], "dead carrier:", "dead-carriers summary:", "P2")
    if "recorder-report.py" in out:
        findings += map_lines("recorder-report", *out["recorder-report.py"], "!!", "recorder report summary:", "P2")
    if "fork-drift.py" in out:
        findings += map_fork_drift(*out["fork-drift.py"])
    if "decision-review.py" in out:
        findings += map_decision_review(*out["decision-review.py"])
    if "root-cause-gate.cjs" in out:
        findings += map_root_cause(*out["root-cause-gate.cjs"])
    findings += unread_logs(repo, core)
    findings += new_holds(repo, last_date)
    findings += model_fit(repo)
    if missing:
        findings.append(F("INFO", f"not available in this core checkout: {', '.join(missing)}"))
    return findings, sorted(run_jobs)


def render(rc, deep, orders_open, supp=None):
    st = {}
    for r in rc["earlier"]:
        st[r["state"]] = st.get(r["state"], 0) + 1
    L = ["## Return channel (what became of the last run's findings)", ""]
    if not rc["previous_report"]:
        L.append("No earlier report — nothing to trace back.")
    elif not rc["previous_has_index"]:
        L.append(f"The previous report ({Path(rc['previous_report']).name}) has no finding index — "
                 "its findings cannot be traced; tracing starts with this run.")
    else:
        L.append(f"Previous report {Path(rc['previous_report']).name}: {len(rc['earlier'])} finding(s) — "
                 + ", ".join(f"{k} {v}" for k, v in sorted(st.items())))
        L.append("")
        for r in rc["earlier"]:
            L.append(f"- {r['state']}: `{r['key']}` ({r['severity']}, exit was {r['exit']}, seen {r['seen']}x) — {r['title']}")
        if rc["decision_due"]:
            L += ["", "Seen twice without a fix — if this run finds them again each is settled (source closed, "
                      "accepted, or the operator's decision where they decide it better), not repeated: " + ", ".join(f"`{k}`" for k in rc["decision_due"])]
    L += ["", "## Ordered items (not executed by the scan — fixing happens in the session)", ""]
    L += [f"- {title_of(e)}" for e in orders_open] or ["None open."]
    L += ["", "## Deep check", ""]
    L += deep or ["No deep check suggested."]
    if supp and (supp["active"] or supp["problems"]):
        earlier = [r["key"] for r in rc["earlier"] if r["state"] == "suppressed"]
        L += ["", "## Suppressed (.claude/rules/suppressed-findings.json)", "",
              f"{supp['machine']} machine finding(s) suppressed, {len(earlier)} earlier key(s) suppressed"
              + (f" ({', '.join(earlier)})" if earlier else "") + f"; {len(supp['active'])} active entr(y/ies)"
              + (f", {len(supp['problems'])} entr(y/ies) with a problem (reported as findings)" if supp["problems"] else "")]
    return "\n".join(L) + "\n\n"


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=".")
    ap.add_argument("--out", required=True)
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    ap.add_argument("--core", default=str(Path(__file__).resolve().parent.parent))
    ap.add_argument("--memory-dir")
    ap.add_argument("--runs-dir")
    ap.add_argument("--skip-machine", action="store_true")
    a = ap.parse_args(argv)
    repo, out, core = Path(a.repo).resolve(), Path(a.out), Path(a.core).resolve()
    out.mkdir(parents=True, exist_ok=True)
    mem = Path(a.memory_dir) if a.memory_dir else (
        Path.home() / ".claude/projects" / re.sub(r"[^A-Za-z0-9]", "-", str(repo)) / "memory")
    data = {}
    try:
        data = json.loads(read(repo / ".claude/rules/brain-scan-prep.json") or "{}")
    except ValueError:
        pass
    markers = {"decided": DECIDED + data.get("decided", []), "dropped": DROPPED + data.get("dropped", [])}

    reports = sorted((p for p in (repo / "docs/research/brain-scan").glob("scan-*.md")
                      if report_date(p) and report_date(p) < a.today), key=report_date)
    orders = parse_orders(read(repo / "docs/maintenance/brain-scan-auftraege.md"))
    active, problems = SUPPRESS.load(repo, a.today)
    rc = return_channel(reports, orders, markers, active)
    last_date = report_date(reports[-1]) if reports else None
    runs_dir = Path(a.runs_dir) if a.runs_dir else RUN_PRICE.record_dir(repo)
    deep = deep_checks(repo, rc, orders, mem, RUN_PRICE.prices(runs_dir) if runs_dir.is_dir() else {})
    oo = ordered_open(orders)
    findings, ran = ([], []) if a.skip_machine else machine(repo, core, last_date, a.today)
    # A deliberately dropped finding stays out until its entry expires; OK lines are no findings to hold back.
    kept = [f for f in findings if f["severity"] == "OK" or not any(SUPPRESS.matches(s, None, f["title"]) for s in active)]
    supp = {"machine": len(findings) - len(kept), "active": active, "problems": problems}
    findings = kept + [F("P2", f"suppressed-findings: {p}") for p in problems]

    rc_out = dict(rc, deep_check=deep, ordered_open=[title_of(e) for e in oo], last_scan_date=last_date)
    with open(out / "return-channel.json", "w", encoding="utf-8", newline="\n") as fh:
        fh.write(json.dumps(rc_out, indent=1, ensure_ascii=False) + "\n")
    with open(out / "scan-machine.json", "w", encoding="utf-8", newline="\n") as fh:
        fh.write(json.dumps(
            {"section": "machine", "summary": f"deterministic checks run: {', '.join(ran) or 'none'}",
             "findings": findings}, indent=1, ensure_ascii=False) + "\n")
    with open(out / "report-machine.md", "w", encoding="utf-8", newline="\n") as fh:
        fh.write(render(rc, deep, oo, supp))
    with open(out / "suppressed.json", "w", encoding="utf-8", newline="\n") as fh:
        fh.write(json.dumps({"active": active, "suppressed_machine": supp["machine"]}, indent=1, ensure_ascii=False) + "\n")

    states = {s: sum(1 for r in rc["earlier"] if r["state"] == s)
              for s in ("done", "decided", "dropped", "still-open", "vanished", "suppressed")}
    for l in deep:
        print(l)
    summary = {
        "return_channel": str(out / "return-channel.json"),
        "machine_file": str(out / "scan-machine.json"),
        "report_head": str(out / "report-machine.md"),
        "last_scan_date": last_date,
        "earlier": len(rc["earlier"]), "states": states,
        "decision_due": rc["decision_due"],
        "deep_check": deep,
        "extra_sections": extra_sections(read(repo / "docs/maintenance/brain-scan-checklist.md"),
                                         read(core / "workflows/brain-scan.js")),
        "ordered_open": len(oo),
        "machine_findings": len(findings),
        "machine_ok": sum(1 for f in findings if f["severity"] == "OK"),
        "machine_p0": sum(1 for f in findings if f["severity"] == "P0"),
        "machine_p1": sum(1 for f in findings if f["severity"] == "P1"),
        "suppressed": supp["machine"],
        "suppress_active": len(active),
    }
    print(json.dumps({"brain_scan_prep": summary}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
