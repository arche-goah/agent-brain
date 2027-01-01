#!/usr/bin/env python3
"""gate-health: two health readings of the brain's gates over its recent session transcripts.

1. MALFUNCTIONS - a hook refusal that is no decision (it timed out or crashed). A gate that malfunctions in two or more
   sessions is named. Measured 2026-11-23 on the macOS instance (60 newest transcripts): content-review-gate timed out 37
   times in 15 sessions; no reply named a cause, and nothing outside the turn noticed - each session saw one retry that
   passed. The operator (translated): "detecting faults on your own ... is the goal". The form of a malfunction lives in
   ONE file, gate-malfunction.json at the core root (also read by helpers/root-cause-gate.cjs).
2. ERRS OFTEN - a gate whose decision refusals are mostly passed by its own OVERRIDE marker (operator 2026-11-23, rule
   "a gate that errs is a finding"; measured that day over 605 transcripts: CONDITIONAL-ORDER-GATE 224 of 375 refusals
   passed by `# CONDITION-NONE`). Which marker belongs to which gate, and whether passing by it is the gate's own rule
   path (a step done: never "errs") or an override, is data: gate-markers.json at the core root. A pass counts when the
   next PASSING call of the same tool with the same intent (the same path; Bash: half the command's words shared;
   searched to the transcript's end, a re-issue another gate held does not end it) carries the
   gate's marker, in the call or as a line in the answer before it. Also counted: calls carrying a marker at all (a
   marker written before any refusal shows a gate expected to misfire).

3. STOP HOLDS - a Stop check that held more than --stop-holds (10) turn ends of one session is named (measured
   2026-12-05 on the macOS instance: a suite's Stop hook held 82 turn ends of one session, each answered with text; the
   cause sat in the hook and was fixed in minutes once read). The check is the dispatcher label the hold names, asked
   of `stop-dispatcher.cjs --list`, else the hook's script name. --rates and --all list EVERY Stop check with its total,
   sessions and most in one session, no threshold (audit-audit 2026-12-14: a check holding 180 turn ends in 14 days, at
   most 12 in one session, was nearly invisible), and how many of its holds were answered with TEXT ONLY: no tool call
   between the hold and the next hold or prompt. A hold that made the session act caught something; one that only
   changed the wording is a candidate for false red (docs/check-weakness-classes.md), not a proof of it - for a check
   of the wording itself the new text IS the effect.

4. CUT OFF - a hook the harness stopped at its time limit (`hook_cancelled`, timedOut). A gate wired without onFailure
   block then lets the call pass, and no refusal text says so: reading 1 cannot see it (audit-audit 2026-12-21, AA-2).
   One line names every such hook of two or more sessions; --all lists each.

The session start runs it; per transcript the counts are cached (.claude-state/gate-health-cache.json, keyed by path,
size and mtime, voided when either data file changes), so only new or growing transcripts are read.

Usage: gate-health.py [--root <brain>] [--days 14] [--min-sessions 2] [--min-refusals 20] [--dir <transcript folder>]
                      [--markers <gate-markers.json>] [--stop-holds 10] [--all] [--rates] [--no-cache]
  prints one line per finding, nothing when all is quiet, one `NOT checked` line when no transcript of the window
  could be read; --all lists every malfunctioning gate; --rates prints the table
  gate | refusals | by own marker | rate | rule path | calls carrying its marker. Exit 0 always (a report, not a gate).
"""
from __future__ import annotations

import calendar
import glob
import hashlib
import json
import os
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

HERE = Path(__file__).resolve().parent
LABEL = re.compile(r'^(?:PreToolUse|PostToolUse):\S+ hook error:\s*(?:'
                   r'''\[(?:(?:[^\]\n]|\](?!:)){0,400}?[;&|]\s*)??(?:node|python3?|py|bash|sh|cmd)\b(?:[^\]\n]|\](?!:))*?[\s"'/\\]([\w.-]+)\.(?:cjs|mjs|js|py|sh)\b(?!["']?\s+(?:"[^"\n]*|'[^'\n]*|[^\s"'\]]*)\.(?:cjs|mjs|js|py|sh)\b)(?:[^\]\n]|\](?!:))*\]'''
                   r':\s*)?'
                   r'(?:BLOCKED \(([\w-]+)[,)]|(?!BLOCKED\b)([A-Z][A-Z0-9 _-]{2,40}?)\s*(?::| \())?')
MARKER_USE = re.compile(r"#\s*([A-Z][A-Z]+(?:-[A-Z]+)+)\b")
CACHE_V = "14"   # 14: a slash command ends the answer to a hold; 13: a hold answered with text only; 12: hooks cut off at their limit (AA-2); 11: a gate behind the dispatcher keeps its own label (AA-15); 10: a pass is searched to the transcript's end, no 8-call window (AA-9)
# A refusal of the PERMISSION layer is a hold too (operator 2026-12-10: "a register of all blocked actions"): the auto-mode
# classifier and the settings rules. Measured the same day over the 80 newest transcripts of the macOS instance: 78
# classifier refusals (54 "Undermining Oversight", 18 "Destructive or Unwanted Actions", 6 "Unauthorized Access") and
# 53 rule refusals - none of them in any gate count before.
PERMISSION = re.compile(r"Permission for this action was denied by the Claude Code auto mode classifier\. Reason: \[([^\]]+)\]"
                        r"|Permission to use \w+ with command .* has been denied", re.S)


def data():
    d = json.loads((HERE.parent / "gate-malfunction.json").read_text(encoding="utf-8"))
    return re.compile(d["refusal"]), re.compile("|".join(d["malfunction"])), re.compile(d["gate"])


def transcript_dir(root: str) -> Path:
    cfg = Path(os.environ.get("CLAUDE_CONFIG_DIR") or (Path.home() / ".claude"))
    return cfg / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(Path(root).resolve()))


SENTENCES: list = []   # the brain's operator sentences (operator-lines.json), set by main()
MARKERS: list = []     # the table's markers - the labels a sentence can stand in front of - set by main()


def _operator_lines(root: str) -> dict:
    """The `lines` of the brain's .claude/rules/operator-lines.json, BOM stripped - the rule of
    helpers/operator-lines.cjs, the one reader in node."""
    # A missing file is optional instance data; a PRESENT file that does not parse is named on stderr (round-2 review of
    # the 2026-12-06 train: the broad except swallowed it, the class json_file.load exists for).
    notes: list = []
    d = json_file.load(Path(root) / ".claude" / "rules" / "operator-lines.json", {}, notes=notes)
    for n in notes:
        print(f"gate-health: {n}", file=sys.stderr)
    lines = d.get("lines") if isinstance(d, dict) else None
    return lines if isinstance(lines, dict) else {}


def operator_sentences(root: str) -> list:
    """The table's sentences."""
    return [s for s in _operator_lines(root).values() if isinstance(s, str) and s]


def operator_markers(root: str) -> list:
    """The table's markers (its keys)."""
    return [k for k in _operator_lines(root) if isinstance(k, str) and k]


LEAD_PRE = re.compile(r'^(\s*(?:(?:PreToolUse|PostToolUse|Stop):\S*\s*hook error:\s*)?(?:\[[^\]]*\]:\s*)?)')


def strip_lead(t: str, sentences=None) -> str:
    """The refusal text without the operator's sentence in front (hooks/operator-lead.cjs writes it; Windows review of
    #683: with it every refusal was counted as 'a hook')."""
    ss = SENTENCES if sentences is None else sentences
    if not ss:
        return t
    m = LEAD_PRE.match(t)
    pre = m.group(1) if m else ""
    rest = t[len(pre):]
    again = True
    while again:
        again = False
        for s in ss:
            if rest.startswith(s + "\n") or rest.startswith(s + "\r\n"):
                rest = rest[rest.index("\n") + 1:]
                again = True
    return pre + rest


def strip_lead_structural(t: str, sentences=None, markers=None) -> str:
    """In a brain that writes sentences, up to three leading lines without a label are dropped when a line after them
    carries one - the rule of helpers/gate-label.cjs (Windows re-review of #683, 2026-11-27: a hold written with a
    sentence the operator has since edited or translated read 'a hook' again). Without sentences: unchanged. The label
    found counts only in the guard form or as a marker of the table (Windows review of #683, 2026-11-28: a foreign
    multi-line refusal read 'NOTE')."""
    ss = SENTENCES if sentences is None else sentences
    ks = MARKERS if markers is None else markers
    m = LABEL.search(t)
    if not ss or (m and (m.group(2) or m.group(3))):
        return t
    p = LEAD_PRE.match(t)
    pre = p.group(1) if p else ""
    ls = t[len(pre):].splitlines()
    for i in range(1, min(len(ls), 4)):
        c = pre + "\n".join(ls[i:])
        mc = LABEL.search(c)
        if mc and (mc.group(2) or (mc.group(3) and mc.group(3).strip() in ks)):
            return c
    return t


def label_of(t: str, gate=None) -> str:
    """The refusal's label; without one, the hook's file name or number the malfunction form names (Windows review of
    #646: 6 refusals landed as 'a hook')."""
    t = strip_lead_structural(strip_lead(t))
    m = LABEL.search(t)
    # the gate's own name (`BLOCKED (<gate>)`, `LABEL:`) before the script in the bracket: behind the dispatcher the
    # bracket names pretool-dispatcher.cjs for every gate (audit-audit 2026-12-14, AA-15: "pretool-dispatcher 132
    # refusals" were 163 verdicts of eight gates in 16 days, none a malfunction)
    lab = (next((g for g in (m.group(2), m.group(3), m.group(1)) if g), "") if m else "").strip()
    if not lab and gate is not None:
        g = gate.search(t)
        lab = (g.group(1) or f"command hook {g.group(2)}") if g else ""
    return lab or "a hook"


def intent(inp: str):
    """A call's intent: its file path, else the words of its command without comments (the form of root-cause-gate's
    anomaly check: the same path, or at least half the command's words shared)."""
    try:
        d = json.loads(inp)
    except ValueError:
        return ("raw", inp)
    if isinstance(d.get("file_path"), str):
        return ("file", d["file_path"])
    if isinstance(d.get("command"), str):
        cmd = re.sub(r"#.*$", "", d["command"], flags=re.M)
        return ("words", frozenset(re.findall(r"[\w./-]{3,}", cmd)) or frozenset([cmd.strip()]))
    return ("raw", inp[:200])


def same_intent(a, b) -> bool:
    if a[0] != b[0]:
        return False
    if a[0] == "words":
        u = a[1] | b[1]
        return bool(u) and len(a[1] & b[1]) / len(u) >= 0.5
    return a[1] == b[1]


def read_calls(f: Path):
    """The transcript as an ordered list of (id, tool, input json) - assistant text kept as (None, "_text", text) -
    and the results by call id: (is_error, text)."""
    # A record of type `api-request-blob` repeats earlier messages with the same tool_use ids, a Bash command sometimes
    # with another text (measured 2026-12-07 on the macOS instance: 1372 of 2328 call ids twice in one transcript) - every
    # refusal was counted twice and its copy as "passed in another form". Such records are skipped, an id counts once.
    calls, res, allres, seen = [], {}, [], set()
    with f.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            if '"tool_use"' not in line and '"tool_result"' not in line and '"text"' not in line:
                continue
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if not isinstance(rec, dict) or rec.get("type") == "api-request-blob":
                continue
            msg = rec.get("message") or {}
            content = msg.get("content") if isinstance(msg, dict) else None
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "tool_use":
                    if b.get("id") in seen:
                        continue
                    seen.add(b.get("id"))
                    calls.append((b.get("id"), b.get("name"), json.dumps(b.get("input") or {})))
                elif b.get("type") == "text" and b.get("text") and calls and msg.get("role") == "assistant":
                    calls.append((None, "_text", b["text"]))
                elif b.get("type") == "tool_result":
                    c = b.get("content")
                    txt = c if isinstance(c, str) else " ".join(x.get("text", "") for x in c or [] if isinstance(x, dict))
                    res[b.get("tool_use_id")] = (bool(b.get("is_error")), txt.strip())
                    allres.append(res[b.get("tool_use_id")])
    return calls, res, allres


def way_on(root: str, data: dict):
    """The phrases with which a refusal names its own way on - ONE source with root-cause-gate.cjs: the built-ins in
    gate-markers.json (`way_on`), other languages in the brain's root-cause-patterns.json (`way_on_patterns`). A pass
    after such a refusal is the gate followed, not another form (strand review 2026-11-23: FACT-HOME's way on is a
    changed edit, "look it up, then refer to it", and was counted as bypassed)."""
    pats = list(data.get("way_on") or [])
    try:
        extra = json.loads((Path(root) / ".claude" / "rules" / "root-cause-patterns.json").read_text(encoding="utf-8"))
        pats += [p for p in extra.get("way_on_patterns") or [] if isinstance(p, str)]
    except (OSError, ValueError):
        pass
    good = []
    for p in pats:
        try:
            re.compile(p)
            good.append(p)
        except re.error:
            continue   # a pattern Python cannot read is skipped, never a crash
    return re.compile("|".join(good), re.I) if good else None


DEMANDED = re.compile(r'["“„`]([^"“”`\n]{6,240})["”“`]')


def demanded_forms(t: str):
    """The literal forms a refusal demands, e.g. 'add to the question text: "Decision: <a|b> - not measurable: <why>"' gives
    'Decision:' - the quoted text up to its first placeholder. A re-issue that newly carries one of them is the gate
    followed (2026-12-05, macOS instance: 49 of 49 re-asks after an operator-question hold carried the demanded line and
    were counted as passed in another form). Language-free: the form is read from the refusal itself."""
    out = []
    for m in DEMANDED.finditer(t):
        lit = m.group(1).split("<")[0].strip()
        # an override marker ("# NAME-OK: <why>") is no demanded form: passing by it is an override, counted apart
        if len(lit) >= 6 and not lit.startswith("#") and not re.fullmatch(r"[A-Z][A-Z0-9-]+:", lit):
            out.append(lit)
    return out


def _carries(call: str, lit: str) -> bool:
    """The call is stored as JSON text: a non-ASCII form is looked for in both spellings."""
    return lit in call or json.dumps(lit)[1:-1] in call


def holds_a_record(f: Path) -> bool:
    """True when at least one line of `f` is a JSON object - a file of other text is no transcript read."""
    with f.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            try:
                if isinstance(json.loads(line), dict):
                    return True
            except ValueError:
                continue   # CHECK-OK: a line that is no JSON is what this asks about; none at all = "NOT checked"
    return False


SCRIPT = re.compile(r"([\w.-]+)\.(?:cjs|mjs|js|py|sh)\b")


def cut_off(f: Path) -> dict:
    """{"<script> (<event>)": n} of the hooks this transcript shows stopped at their time limit."""
    out = {}
    with f.open(encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if '"hook_cancelled"' not in line:
                continue
            try:
                a = json.loads(line).get("attachment") or {}
            except (ValueError, AttributeError):  # CHECK-OK: a torn transcript line carries no hook record; a report, no hold
                continue
            if a.get("type") != "hook_cancelled" or not a.get("timedOut"):
                continue
            # the last script of the command is the hook; one before it is a preload (`node -r x.cjs gate.cjs`)
            names = SCRIPT.findall(str(a.get("command") or ""))
            nm = f"{names[-1] if names else 'a command hook'} ({a.get('hookEvent') or '?'})"
            out[nm] = out.get(nm, 0) + 1
    return out


def scan_file(f: Path, rx, gmap, way=None):
    """One transcript: {"malf": {gate: [n, what]}, "rates": {gate: [refusals, passed by own marker]}, "carry": {marker: n}}."""
    refusal, malf, gate = rx
    calls, res, allres = read_calls(f)
    out = {"malf": {}, "rates": {}, "carry": {}}
    for _cid, name, inp in calls:
        if name != "_text":
            for mk in set(MARKER_USE.findall(inp)):
                out["carry"][mk] = out["carry"].get(mk, 0) + 1
    for err, t in allres:               # every error result, with or without its call in the transcript
        if err and refusal.search(t) and malf.search(t):
            g = gate.search(t)
            nm = (g.group(1) or f"command hook {g.group(2)}") if g else "a hook"
            e = out["malf"].setdefault(nm, [0, malf.search(t).group(0).split(";")[0]])
            e[0] += 1
    keys = [None if name == "_text" else intent(inp) for _cid, name, inp in calls]   # parsed once, not per refusal
    for i, (cid, name, inp) in enumerate(calls):
        if name == "_text":
            continue
        err, t = res.get(cid, (False, ""))
        perm = PERMISSION.search(t) if err else None
        if not err or (not perm and (not refusal.search(t) or malf.search(t))):
            continue
        lab = (f"PERMISSION classifier: {perm.group(1)}" if perm.group(1) else "PERMISSION rule") if perm else label_of(t, gate)
        # [refusals, passed by its own marker, passed in another form, never passed within the window] - the last two
        # rate a gate without a marker too (strand review 2026-11-23: AUTONOMOUS-GATE, the incident's gate, has none)
        r = out["rates"].setdefault(lab, [0, 0, 0, 0])
        r[0] += 1
        own = (gmap.get(lab) or {}).get("markers") or []
        key, passed = keys[i], False
        # The pass is looked for until the same intent passes or the transcript ends; a re-issue another gate held does
        # not end the search (audit-audit 2026-12-14, AA-9: an 8-call window reported PR-OVERLAP 52 %, measured 27 of 27).
        # ponytail: no bound - a much later unrelated call sharing half the words can count as the pass; bound it if measured.
        for j in range(i + 1, len(calls)):
            cid2, name2, inp2 = calls[j]
            # the pass of the SAME intent decides (measured: the next same-tool call was often another command)
            if name2 != name or res.get(cid2, (True, ""))[0] or not same_intent(key, keys[j]):
                continue
            said = "\n".join(c[2] for c in calls[i + 1:j] if c[1] == "_text")
            passed = True
            if any(re.search(r"#\s*" + re.escape(n) + r"\b", inp2)
                   or re.search(r"(?m)^[ \t>*_`-]*" + re.escape(n) + r":", said) for n in own):
                r[1] += 1
            # a gate that judges every call's content (gate-markers.json changed_call_is_way_on): the changed call that
            # passed was judged again by the gate itself - its way on, not another form (2026-12-13, public-text-guard)
            elif inp2 != inp and not (way and way.search(t)) and not (gmap.get(lab) or {}).get("changed_call_is_way_on") \
                    and not (not MARKER_USE.search(inp2)   # a marker in the re-issue is an override, never the form followed
                         and any(_carries(inp2, lit) and not _carries(inp, lit) for lit in demanded_forms(t))):
                # an identical retry, or a changed call after a refusal that names its way on, is the gate followed
                r[2] += 1
            break
        if not passed:
            r[3] += 1
    return out


STOP_CHECKS = None   # [(label, marker)] of the stop dispatcher, asked once (lazily) of `stop-dispatcher.cjs --list`


def stop_checks(root: str) -> list:
    """The dispatcher's checks, asked of the dispatcher itself - recorder-report.py's reader, not a copy of the merge."""
    global STOP_CHECKS
    if STOP_CHECKS is None:
        STOP_CHECKS = []
        try:
            import importlib.util
            spec = importlib.util.spec_from_file_location("recorder_report", HERE / "recorder-report.py")
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            checks, _why = mod.effective_checks(root)
            STOP_CHECKS = [(c.get("label", ""), c.get("marker", "")) for c in checks or [] if isinstance(c, dict)]
        except Exception:   # CHECK-OK: without the list a dispatcher hold still counts, under the dispatcher's name
            STOP_CHECKS = []
    return STOP_CHECKS


def in_conversation(rec) -> bool:
    """A record of the session's own conversation: not the summary a compaction writes and not a sub-agent's. The first and
    the type are isTranscriptRecord()'s answer in helpers/turn-kind.cjs, held in step by the parity case of gate-health-test.py;
    the sub-agent's record is left out here only."""
    return (isinstance(rec, dict) and rec.get("isCompactSummary") is not True and rec.get("isSidechain") is not True
            and rec.get("type") in (None, "user", "assistant"))


INTERRUPT = "[Request interrupted"


def stop_holds(f: Path, root: str) -> dict:
    """Stop holds per check in one transcript: {check: [n, answered with text only]}. A hold is the harness's `hook_blocking_error` attachment of a
    Stop hook; the check is each dispatcher label its text names (the dispatcher's own echo form: `LABEL — ` or
    `· LABEL `, or `[MARKER]`), else the hook's script name (a suite's own Stop hook)."""
    out, waiting = {}, []   # waiting: the checks of the last hold, until the answer to it shows a tool call or ends

    def text_only():
        for nm in waiting:
            out[nm][1] += 1
        waiting.clear()
    with f.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            if waiting and ('"tool_use"' in line or '"user"' in line):
                try:
                    rec = json.loads(line)
                except ValueError:  # CHECK-OK: one torn transcript line is skipped, the next one decides
                    continue
                if not in_conversation(rec):
                    continue
                msg = rec.get("message")
                said = msg.get("content") if isinstance(msg, dict) else msg
                blocks = [b for b in said if isinstance(b, dict)] if isinstance(said, list) else []
                kinds = {b.get("type") for b in blocks}
                first = said if isinstance(said, str) else str(blocks[0].get("text") or "") if blocks else ""
                if rec.get("type") == "user" and first.startswith(INTERRUPT):
                    waiting.clear()   # cut off: there is no answer to count
                elif rec.get("type") == "assistant" and "tool_use" in kinds:
                    waiting.clear()
                elif rec.get("type") == "user" and "tool_result" not in kinds and (rec.get("origin") or not rec.get("isMeta")):
                    text_only()   # the next prompt, slash command, peer message or notification: the answer is over
                continue
            if '"hook_blocking_error"' not in line or '"Stop"' not in line:
                continue
            try:
                a = json.loads(line).get("attachment") or {}
            except ValueError:  # CHECK-OK: one torn transcript line is skipped, the other holds are counted
                continue
            if a.get("type") != "hook_blocking_error" or a.get("hookName") != "Stop":
                continue
            be = a.get("blockingError") or {}
            cmd = str(be.get("command") or "") if isinstance(be, dict) else ""
            text = str(be.get("blockingError") or "") if isinstance(be, dict) else str(be)
            names = []
            if "stop-dispatcher" in cmd:
                for lab, mk in stop_checks(root):
                    if (lab and re.search(r"(?:^|\n)(?:· )?" + re.escape(lab) + r"(?: —|\s)", text)) \
                            or (mk and "[" + mk + "]" in text):
                        names.append(lab or mk)
                names = list(dict.fromkeys(names)) or ["stop-dispatcher"]   # one label can stand for two markers
            else:
                m = re.findall(r"([\w.-]+)\.(?:c?js|mjs|py|sh)\b", cmd)
                names = [m[-1] if m else (cmd.strip()[:40] or "a Stop hook")]
            text_only()   # held again before any tool call
            for nm in names:
                out.setdefault(nm, [0, 0])[0] += 1
            waiting.extend(names)
    text_only()
    return out


def opt(argv, k, d):
    return argv[argv.index(k) + 1] if k in argv and argv.index(k) + 1 < len(argv) else d


def unread_records(root, template, now=None, days=7):
    """3. UNREAD RECORDS - a Stop check the core ships as `block` that this brain runs as `record`, with records in the
    last `days` and no `reader:` naming who reads them. Its duty then has no carrier: it sees every case and holds
    none (weekly core check design P1, 2026-12-03: the watch gate recorded 'no standing watch' 245 times in one day,
    1117 times in all, while no watch ran for 5 hours; the idle gate 611 times). One line per such check."""
    now = now or time.time()
    if not (Path(root) / ".claude" / "rules" / "stop-checks.json").is_file():
        return []   # no instance stop checks: the template runs as shipped, nothing switched to record
    try:
        tpl = json.loads(Path(template).read_text(encoding="utf-8-sig"))
        inst = json.loads((Path(root) / ".claude" / "rules" / "stop-checks.json").read_text(encoding="utf-8-sig"))
    except (OSError, ValueError) as e:
        return [f"gate-health: stop-checks unreadable ({e}) - unread records NOT checked"]
    shipped = {c.get("marker"): c.get("mode", "block") for c in tpl.get("checks") or [] if isinstance(c, dict)}
    out = []
    for c in inst.get("checks") or []:
        if not isinstance(c, dict) or c.get("mode") != "record" or shipped.get(c.get("marker")) != "block":
            continue
        if str(c.get("reader") or "").strip():
            continue
        # the log and the generations the stop dispatcher rotates it to (`rotate()`: <marker>.1.jsonl, or
        # <marker>.<stamp>.jsonl with keep_history) - right after a rotation the current file alone held nothing recent
        stem = str(c.get("marker", "")).lower()
        gen = re.compile(re.escape(stem) + r"(?:\.(?:1|\d{8}T\d{6}))?\.jsonl")
        n = 0
        for log in sorted((Path(root) / ".claude-state").glob(f"{glob.escape(stem)}*.jsonl")):
            if not gen.fullmatch(log.name):
                continue   # <marker>.runs.jsonl is a blocking check's trace, no record
            try:
                with open(log, encoding="utf-8", errors="replace") as fh:
                    for line in fh:
                        try:
                            at = json.loads(line).get("at", "")
                        except ValueError:  # CHECK-OK: one torn record line is skipped, the others are counted
                            continue
                        t = time.mktime(time.strptime(at[:19], "%Y-%m-%dT%H:%M:%S")) if len(at) >= 19 else 0
                        n += t and now - t <= days * 86400
            except OSError:  # CHECK-OK: a generation gone between glob and open: nothing it failed to hold
                continue
        if n:
            out.append(f"gate-health: {c.get('marker')} holds no turn here - the core ships it as block, this brain runs it "
                       f"as record: {n} records in {days} days and no `reader:` - a duty with no carrier; switch it back "
                       f"or name who reads it")
    return out


def recorded_holds(root, now=None, days=14):
    """4. RECORDED HOLDS - a PreToolUse gate this brain runs as record (.claude/rules/gate-modes.json): how often it would
    have held in the last `days`, so the numbers decide between holding again and removing it. This is the reader of
    .claude-state/gate-records.jsonl (writer: helpers/pretool-dispatcher.cjs). One line per gate, 0 included.
    A reason that says `until <YYYY-MM-DD>` is a decision with its day: before that day the gate is silent here. Measured
    2026-12-31: the operator had confirmed the record mode until 2027-01-06, and the line came back three times after it
    was handled, in 121 sessions, asking for that same decision. Without a day, or from the day on, it asks."""
    now = now or time.time()
    f = Path(root) / ".claude" / "rules" / "gate-modes.json"
    if not f.is_file():
        return []
    try:
        named = json.loads(f.read_text(encoding="utf-8-sig")).get("record") or {}
        named.items()   # a list or a string switches nothing in the dispatcher either
    except (OSError, ValueError, AttributeError) as e:
        return [f"gate-health: gate-modes.json unreadable ({e}) - every gate holds as shipped"]
    # the dispatcher's own rule: only a row marked recordable can be switched
    rows = json_file.load(str(HERE.parent / "hooks" / "pretool-gates.json"), {}).get("hooks", {}).get("PreToolUse", [])
    can = {m for g in rows for h in g["hooks"] if h.get("recordable") is True for m in re.findall(r"([\w-]+\.cjs)\"", h["command"])[-1:]}
    today = time.strftime("%Y-%m-%d", time.localtime(now))
    until = lambda why: max(re.findall(r"\buntil (\d{4}-\d{2}-\d{2})\b", str(why), re.I), default="")
    modes = {g: why for g, why in named.items() if g in can and until(why) <= today}
    n = dict.fromkeys(modes, 0)
    log = Path(root) / ".claude-state" / "gate-records.jsonl"
    if log.is_file():
        for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
            try:
                r = json.loads(line)
                t = calendar.timegm(time.strptime(r["at"][:19], "%Y-%m-%dT%H:%M:%S"))
            except (ValueError, KeyError, TypeError):  # CHECK-OK: one torn record line is skipped, the others are counted
                continue
            if r.get("gate") in n and now - t <= days * 86400:
                n[r["gate"]] += 1
    return [f"gate-health: {g} runs as record here ({str(why)[:120]}): it would have held {n[g]} calls in {days} days - "
            f"read a sample, then hold again or remove it" for g, why in modes.items()] + [
            f"gate-health: gate-modes.json names {g}, which cannot be set to record - it holds as shipped" for g in named if g not in can]


def main(argv):
    root = opt(argv, "--root", os.environ.get("CLAUDE_PROJECT_DIR", "."))
    if "--dir" not in argv or "--root" in argv:
        tpl = HERE.parent / "templates" / "rules-instance" / "stop-checks.json"
        for line in unread_records(root, opt(argv, "--template", str(tpl))) + recorded_holds(root):
            print(line)
    days = float(opt(argv, "--days", "14"))
    least = int(opt(argv, "--min-sessions", "2"))
    least_n = int(opt(argv, "--min-refusals", "20"))
    most_holds = int(opt(argv, "--stop-holds", "10"))
    folder = Path(opt(argv, "--dir", "")) if "--dir" in argv else transcript_dir(root)
    mpath = Path(opt(argv, "--markers", str(HERE.parent / "gate-markers.json")))
    try:
        rx = data()
    except (OSError, ValueError, KeyError) as e:
        print(f"gate-health: gate-malfunction.json unreadable ({e}) - NOT checked")
        return 0
    try:
        mraw = mpath.read_text(encoding="utf-8")
        mdata = json.loads(mraw)
        gmap = mdata.get("gates") or {}
    except (OSError, ValueError) as e:
        print(f"gate-health: {mpath.name} unreadable ({e}) - marker rates NOT checked")
        mraw, mdata, gmap = "", {}, {}
    way = way_on(root, mdata)
    mraw += way.pattern if way else ""   # the instance's way-on words take part in the cache key too
    global SENTENCES, MARKERS
    SENTENCES = operator_sentences(root)   # the operator's sentence in front of a hold is no label (#683)
    MARKERS = operator_markers(root)
    version = CACHE_V + hashlib.sha1((HERE.parent / "gate-malfunction.json").read_bytes() + mraw.encode()
                                     + "\n".join(SENTENCES + MARKERS).encode()).hexdigest()[:12]
    cpath = Path(root) / ".claude-state" / "gate-health-cache.json"
    cache = {}
    if "--no-cache" not in argv:
        try:
            cache = json.loads(cpath.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            cache = {}
    since = time.time() - days * 86400
    malf, rates, carry, fresh, held, stops, cut = {}, {}, {}, {}, {}, {}, {}
    # A folder without a transcript READ in the window gave "all quiet" (rc 0, no line) - the same silence as a healthy
    # run (audit-audit 2026-11-30, F12; review of #729: count what was read, not what is named *.jsonl). Said once.
    read_n = 0
    for f in sorted(folder.glob("*.jsonl")):
        try:
            st = f.stat()
        except OSError:
            continue
        if st.st_mtime < since:
            continue
        k = str(f)
        c = cache.get(k)
        if c and c.get("v") == version and c.get("size") == st.st_size and c.get("mtime") == st.st_mtime:
            got = c["data"]
        else:
            try:
                got = scan_file(f, rx, gmap, way)
                got["stop"] = stop_holds(f, root)
                got["read"] = holds_a_record(f)
                got["cut"] = cut_off(f)
            except OSError:
                continue
        fresh[k] = {"v": version, "size": st.st_size, "mtime": st.st_mtime, "data": got}
        read_n += 1 if got.get("read", True) else 0
        for nm, (n, what) in got["malf"].items():
            e = malf.setdefault(nm, {"n": 0, "sessions": set(), "what": what})
            e["n"] += n
            e["sessions"].add(f.stem)
        for lab, vals in got["rates"].items():
            r = rates.setdefault(lab, [0, 0, 0, 0])
            for idx, v in enumerate(vals):
                r[idx] += v
        for mk, n in got["carry"].items():
            carry[mk] = carry.get(mk, 0) + n
        for nm, n in got["cut"].items():
            c = cut.setdefault(nm, [0, 0])
            c[0], c[1] = c[0] + n, c[1] + 1
        for nm, (n, bare) in (got.get("stop") or {}).items():
            s = stops.setdefault(nm, [0, 0, 0, 0])   # [holds, sessions, most in one, text only] - every check, no threshold
            s[0], s[1], s[2], s[3] = s[0] + n, s[1] + 1, max(s[2], n), s[3] + bare
            if n > most_holds:
                held.setdefault(nm, []).append((n, f.stem))
    if "--no-cache" not in argv:
        try:
            cpath.parent.mkdir(parents=True, exist_ok=True)
            with cpath.open("w", encoding="utf-8", newline="\n") as fh:
                fh.write(json.dumps(fresh))
        except OSError:
            pass   # the cache is a speed-up, never a reason to fail
    if not read_n:
        if os.environ.get("BRAIN_FIRST_START"):
            return 0   # a brain's very first start (session-bootup.sh): there is no transcript yet
        print(f"gate-health: no transcript of the last {days:g} days read in {folder} - NOT checked")
        return 0
    for nm, e in sorted(malf.items(), key=lambda kv: -kv[1]["n"]):
        if "--all" in argv or len(e["sessions"]) >= least:
            print(f"gate-health: {nm} {e['what']} {e['n']}x in {len(e['sessions'])} session(s) (last {days:g} days) - "
                  "a malfunction is no decision: measure why (its run time, what it read), fix it at the gate")
    named = [f"{nm} {n}x in {ss} session(s)" for nm, (n, ss) in sorted(cut.items(), key=lambda kv: -kv[1][0])
             if "--all" in argv or ss >= least]
    if named:
        print(f"gate-health: cut off at the time limit (last {days:g} days): {', '.join(named)} - a gate without onFailure "
              "block let those calls pass unchecked: measure its run time, give it a deadline of its own that holds")
    # A Stop check that holds turn end after turn end of one session is a finding that day, not an obstacle to answer
    # with text (measured 2026-12-05 on the macOS instance: a suite's Stop hook held 82 turn ends of one session over
    # about 12 hours; each was answered with a paragraph, the cause was read in the hook only when the operator asked).
    for nm, ss in sorted(held.items(), key=lambda kv: -max(n for n, _ in kv[1])):
        n, sid = max(ss)
        print(f"gate-health: Stop check {nm} held {n} turn ends of one session ({sid[:8]}"
              + (f", and {len(ss) - 1} more session(s) above {most_holds}" if len(ss) > 1 else "")
              + f", last {days:g} days) - a hold on every turn end is a gate finding the same day: read its cause in "
              "the check, then fix it or name its owner with a check")
    # every Stop check with its total, no threshold (audit-audit 2026-12-14, AA-9: PFAD held 180 turn ends in 14 days,
    # never more than 12 in one session, and stood nowhere) - in the table, or under --all alone; the start stays quiet
    stop_rows = [f"Stop check {nm} | {s[0]} turn ends held in {s[1]} session(s), at most {s[2]} in one, {s[3]} answered with text only | - | - | - | - | - | -"
                 for nm, s in sorted(stops.items(), key=lambda kv: -kv[1][0])]
    if "--all" in argv and "--rates" not in argv and "--register" not in argv:
        for row in stop_rows:
            print("gate-health: " + row.split(" | - |")[0])
    if "--rates" in argv or "--register" in argv:
        # --register <file>: the same table written as the hold register (operator 2026-12-10: "a register of all blocked
        # actions", read with fresh eyes at every brain-scan - docs/mechanism-without-locking.md, level 2)
        out_lines = []
        say = print if "--register" not in argv else out_lines.append
        say("gate | refusals | by own marker | rate | rule path | calls carrying its marker | other form | never passed")
        for lab, (n, m, o, nv) in sorted(rates.items(), key=lambda kv: -kv[1][0]):
            g = gmap.get(lab) or {}
            rp = "-" if "rule_path" not in g else ("yes" if g["rule_path"] else "no")
            # a marker two gates share counts its calls for both - said, so the column is not read as this gate's alone
            shared = lambda mk: [o for o, og in gmap.items() if o != lab and mk in (og.get("markers") or [])]
            ca = " + ".join(f"{mk} {carry.get(mk, 0)}" + (f" (shared with {', '.join(shared(mk))})" if shared(mk) else "")
                            for mk in g.get("markers") or []) or "-"
            say(f"{lab} | {n} | {m} | {round(100 * m / n)} % | {rp} | {ca} | {o} | {nv}")
        for row in stop_rows:
            say(row)
        if "--register" in argv:
            reg = Path(opt(argv, "--register", ""))
            head = [f"# Hold register - last {days:g} days, {read_n} transcripts, written {time.strftime('%Y-%m-%d %H:%M')}", "",
                    "Every refusal the brain met: gates, Stop checks, the permission layer. Read with fresh eyes at every "
                    "brain-scan (core docs/mechanism-without-locking.md); a hold with no true catch is removed or defused.", "",
                    "| " + out_lines[0] + " |", "|" + "---|" * 8]
            reg.parent.mkdir(parents=True, exist_ok=True)
            with reg.open("w", encoding="utf-8", newline="\n") as fh:   # pinned line ending (docs/os-traps.md OS-2)
                fh.write("\n".join(head + ["| " + x + " |" for x in out_lines[1:]]) + "\n")
            print(f"gate-health: hold register written - {reg} ({len(out_lines) - 1} rows)")
        return 0
    for lab, (n, m, o, _nv) in sorted(rates.items(), key=lambda kv: -kv[1][0]):
        g = gmap.get(lab) or {}
        if g.get("rule_path") is False and n >= least_n and m * 2 > n:
            print(f"gate-health: {lab} errs often - {m} of {n} refusals ({round(100 * m / n)} %) passed by its override "
                  f"marker (last {days:g} days) - a gate that errs is a finding: find what it misreads, fix the trigger")
        elif n >= least_n and o * 2 > n:
            print(f"gate-health: {lab} is bypassed often - {o} of {n} refusals ({round(100 * o / n)} %) passed in another "
                  f"form (last {days:g} days) - a gate that errs, or a way around it: either is a finding")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
