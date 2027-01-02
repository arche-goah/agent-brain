#!/usr/bin/env python3
"""Acceptance before handover: a result (render, preview, screenshot, any image, a sheet for others) reaches the
operator only with an acceptance record.

WHY (operator order 2026-11-23, "make it work for everything, in the core"): in one session the operator was shown
images carrying dimension labels, helper light cones, candidate markers, spot lights of an old variant, round light
spots where a projector throws a rectangle, and a cabinet the operator had said does not exist. Cause: the agent
checked its own task list and its measurements, never the whole result with the operator's eyes. The skill
`acceptance-before-handover` holds the procedure; this script is its carrier.

Where the record lives (2026-12-04, measured on a macOS instance): a record next to the result put the home path into
a tool repo (`result` held the absolute path) and that repo's leak scan blocked every commit. The record therefore
lives in the instance's state folder, `<project>/.claude-state/acceptance/<sha256>.json` (project =
$CLAUDE_PROJECT_DIR, else the working directory; $ACCEPTANCE_DIR overrides), keyed by the result's bytes, and names
the result by its file name only.

The record is bound to the result's bytes (sha256 and size, so a copied record does not pass) and carries:
  inventory    everything visible in the result, and what of it the agent added on the side (helpers, text, lights)
               - each removed, or kept with a reason
  facts        which facts file of the project (the operator's own statements about reality) was checked, and what
               it showed
  fresh_eyes   the report of an agent that got ONLY the result and the operator's words, and an answer per point it
               made (2026-12-04, a point of the fresh eyes fell away silently while the field was long enough):
               every line of the report that starts with "- " is a point; `--answer "N: done|rejected: why"` once per
               point, N counted from 1. A report without such lines has no points.
               A report that already stands in the record of another result is said and recorded (`report_from`), never
               held: a reader saw THAT picture. Measured 2026-12-31 on a macOS instance: 120 records, 77 different
               reports, one of them in 11 records; five of nine versions of a sheet stood on an old report, one of them
               a new layout, and the operator found its faults.
  claims       only for a sheet for third parties (`--claims FILE`; 2026-12-04, an agent wrote "the house provides the
               moving heads" on a technical plan, a sentence nobody had said): one statement per line as
               `statement || source`; the source names the operator's word with its date, a measurement or a file
               path. A statement without a source fails.
  unopened     files that facts or claims name and this session never opened (a read, or a command that names them): a
               note for the reader of the record, never a hold - an agent may have read them. Measured 2026-12-31 on a macOS
               instance: a plan was accepted against a file of which only the search hits had been seen.

Usage:
  acceptance.py write <result> --inventory TEXT --facts TEXT --fresh-eyes-report FILE [--answer "N: done|rejected: why"]...
                               [--claims FILE]
  acceptance.py check <result>            exit 0 = accepted, 1 = not
  acceptance.py open  <result>            opens the result ONLY when accepted: in the default browser, or with the
                                          instance's own opener, `.claude/rules/acceptance.json`
                                          {"opener": ["scripts/show.sh"]} - a command and its arguments, run in the project
                                          folder. The file's path comes last, or its URI where an argument says {uri}. On
                                          Windows a script needs its interpreter first (["powershell", "-File", "x.ps1"]).
                                          The call waits for the opener: name one that hands off and returns
                                          It finds $ACCEPTANCE_OPENING set to the file: accepted already, show it. Asking
                                          `open` for that file again is refused
  acceptance.py selftest
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unicodedata
import webbrowser
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

MIN_LEN = 25  # fewer characters is a phrase, not a check
WHY_LEN = 10  # a reason per fresh-eyes point
OPENING = "ACCEPTANCE_OPENING"  # set for the opener: the file it was called for (2027-01-02, two scripts called each other without end)
ANSWER_RE = re.compile(r"^\s*(\d+)\s*:\s*(done|rejected)\s*:\s*(.+)$", re.S)
FILE_RE = re.compile(r"[\w.~/\\-]*\w\.(?:md|txt|pdf|json|csv|html?|docx?|xlsx?|pptx?|py|toe|tox|mvr|png|jpe?g|svg)\b", re.I)
SOURCE_RE = re.compile(r"\b20\d\d-\d\d-\d\d\b|/|\bmeasured\b|\bgemessen\b", re.I)


def project():
    return Path(os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()).resolve()


def store():
    d = os.environ.get("ACCEPTANCE_DIR")
    return Path(d) if d else project() / ".claude-state" / "acceptance"


def digest(path):
    """sha256 and size of the result: the acceptance is bound to exactly these bytes (review 2026-11-23, measured: a
    freshness check by mtime passed an acceptance copied next to another image, and one touched after the result
    changed)."""
    data = Path(path).read_bytes()
    return hashlib.sha256(data).hexdigest(), len(data)


def points(report):
    return [l[2:].strip() for l in report.splitlines() if l.startswith("- ")]


def fresh_ok(fe):
    if not isinstance(fe, dict) or len(str(fe.get("report", "")).strip()) < MIN_LEN:
        return "field 'fresh_eyes' missing or its report too thin (under %d characters)" % MIN_LEN
    pts, ans = points(fe["report"]), fe.get("answers", {})
    for i, p in enumerate(pts, 1):
        a = ans.get(str(i))
        if not a or len(a.get("why", "").strip()) < WHY_LEN:
            return "fresh-eyes point %d has no answer with a reason: %s" % (i, p[:80])
    extra = sorted(set(ans) - {str(i) for i in range(1, len(pts) + 1)})
    if extra:
        return "answers to points the report does not have: %s" % ", ".join(extra)
    return ""


def claims_ok(claims):
    for c in claims or []:
        if not SOURCE_RE.search(c.get("source", "")):
            return "statement without a source (operator's word with date, measurement or file): %s" % c["text"][:80]
    return ""


def check(path):
    if not os.path.exists(path):
        return False, "result missing: %s" % path
    sha, size = digest(path)
    s = store() / (sha + ".json")
    if not s.exists():
        return False, "no acceptance for these bytes (%s)" % s
    try:
        d = json_file.load(s)
    except json_file.Unreadable as e:
        return False, "acceptance unreadable: %s" % e
    if d is None:
        return False, "no acceptance for these bytes (%s)" % s
    if d.get("sha256") != sha or d.get("size") != size:
        return False, "acceptance belongs to other bytes - it was copied from another result"
    for k in ("inventory", "facts"):
        if len(str(d.get(k, "")).strip()) < MIN_LEN:
            return False, "field '%s' missing or too thin (under %d characters)" % (k, MIN_LEN)
    why = fresh_ok(d.get("fresh_eyes")) or claims_ok(d.get("claims"))
    return (False, why) if why else (True, "accepted")


def report_from(report, sha):
    """The first result this very report was written for, when that is another one: {name, time} or None. A record of this
    result that carries the report already keeps its answer: writing it again changes nothing about whose report it is."""
    text, first = " ".join(report.split()), None
    try:
        own = json_file.load(store() / (sha + ".json"), {})
    except json_file.Unreadable:
        own = {}  # CHECK-OK: an unreadable record of its own says nothing; the other records are read as before
    fe = own.get("fresh_eyes") if isinstance(own, dict) else None
    if text and isinstance(fe, dict) and " ".join(str(fe.get("report", "")).split()) == text:
        return own.get("report_from")
    for f in store().glob("*.json") if text else ():
        try:
            d = json_file.load(f)
        except json_file.Unreadable:
            continue  # CHECK-OK: one broken record hides at most a note; check() names it for its own result
        fe = d.get("fresh_eyes") if isinstance(d, dict) else None
        if isinstance(fe, dict) and d.get("sha256") != sha and " ".join(str(fe.get("report", "")).split()) == text:
            if first is None or str(d.get("time", "")) < first["time"]:
                first = {"name": str(d.get("name", "")), "time": str(d.get("time", ""))}
    return first


def reused(path):
    """The note for a result whose reader saw another picture, "" = none."""
    try:
        d = json_file.load(store() / (digest(path)[0] + ".json"), {}) if os.path.exists(path) else {}
    except json_file.Unreadable:
        return ""  # CHECK-OK: check() has already refused this record
    src = d.get("report_from") if isinstance(d, dict) else None
    return ("NOTE: the reader's report was written for %s (%s), not for this result. For a new layout or a changed picture "
            "get a new reader; otherwise tell the operator that nobody has read this version." % (src["name"], src["time"])) if src else ""


def plain(text):
    return unicodedata.normalize("NFC", text).casefold()   # Plan.PDF is plan.pdf, and macOS writes an umlaut as two signs


def opened_here():
    """What the tool calls of this session and of its agents opened or named, as one text; None when no transcript can be
    read. The call that writes an acceptance names the files itself: what stands from there on is left out."""
    sid = os.environ.get("CLAUDE_CODE_SESSION_ID") or os.environ.get("CLAUDE_SESSION_ID") or ""
    root = Path(os.environ.get("CLAUDE_CONFIG_DIR") or (Path.home() / ".claude")) / "projects"
    found = sorted(root.glob("*/%s.jsonl" % sid))[:1] if re.fullmatch(r"[\w-]+", sid) else []
    if not found:
        return None
    seen = []
    for log in found + sorted(found[0].with_suffix("").glob("subagents/*.jsonl")):
        try:
            with open(log, encoding="utf-8", errors="replace") as f:
                for line in f:
                    if '"tool_use"' not in line:
                        continue
                    try:
                        content = (json.loads(line).get("message") or {}).get("content")
                    except (ValueError, AttributeError):
                        continue  # CHECK-OK: one broken line hides at most a read: the note says "not opened" too often, never too rarely
                    for b in content if isinstance(content, list) else ():
                        i = b.get("input") if isinstance(b, dict) and b.get("type") == "tool_use" else None
                        if isinstance(i, dict):
                            seen += [str(i.get(k, "")) for k in ("file_path", "filepath", "path", "url")]
                            seen.append(str(i.get("command", "")).split("acceptance.py")[0])
        except OSError:
            return None  # CHECK-OK: a log that cannot be read proves nothing about a file; no note is claimed
    return plain("\n".join(seen))


def unopened(facts, claims, result=""):
    """The files named as a source that this session never opened, by file name; [] when there is no transcript to ask."""
    named = {re.split(r"[/\\]", m)[-1] for t in [facts] + [c.get("source", "") for c in claims or []] for m in FILE_RE.findall(t)}
    named = {n for n in named if plain(n) != plain(os.path.basename(result))}
    seen = opened_here() if named else None
    return [] if seen is None else sorted(n for n in named if not re.search(r"(?<![\w.-])%s(?![\w-])" % re.escape(plain(n)), seen))


def unopened_note(path):
    """The note for named and never opened sources, "" = none."""
    try:
        d = json_file.load(store() / (digest(path)[0] + ".json"), {}) if os.path.exists(path) else {}
    except json_file.Unreadable:
        return ""  # CHECK-OK: check() has already refused this record
    names = d.get("unopened") if isinstance(d, dict) else None
    return ("NOTE: named as a source and not opened in this session: %s. Open it and compare, or say who read it."
            % ", ".join(names)) if names else ""


def parse_answers(lines):
    out = {}
    for l in lines:
        m = ANSWER_RE.match(l)
        if not m:
            return None, "answer not in the form 'N: done|rejected: why': %s" % l
        out[m.group(1)] = {"outcome": m.group(2), "why": m.group(3).strip()}
    return out, ""


def parse_claims(text):
    out = []
    for l in text.splitlines():
        if l.strip():
            t, _, src = l.partition("||")
            out.append({"text": t.strip(), "source": src.strip()})
    return out


def write(path, inventory, facts, report, answers, claims=None):
    if not os.path.exists(path):
        return False, "result missing: %s" % path
    ans, err = parse_answers(answers)
    if err:
        return False, err
    sha, size = digest(path)
    d = {"name": os.path.basename(path), "time": time.strftime("%Y-%m-%d %H:%M:%S"), "sha256": sha, "size": size,
         "inventory": inventory, "facts": facts, "fresh_eyes": {"report": report, "answers": ans}}
    if claims is not None:
        d["claims"] = claims
    names = unopened(facts, claims, path)
    if names:
        d["unopened"] = names
    src = report_from(report, sha)
    if src:
        d["report_from"] = src
    store().mkdir(parents=True, exist_ok=True)
    (store() / (sha + ".json")).write_bytes(json.dumps(d, ensure_ascii=False, indent=2).encode("utf-8") + b"\n")
    return check(path)


def show(path):
    """Open the accepted result; the error as text, "" when it went well. A configured opener that fails is named and
    nothing else opens: the operator set it because the default window is the wrong one."""
    try:
        conf = json_file.load(project() / ".claude" / "rules" / "acceptance.json", {})
    except json_file.Unreadable as e:
        return str(e)
    path = Path(path).resolve()
    cmd = conf.get("opener") if isinstance(conf, dict) else None
    if not cmd:
        webbrowser.open(path.as_uri())  # browser, not the OS image viewer: it renders at once
        return ""
    if not isinstance(cmd, list) or not all(isinstance(c, str) for c in cmd):
        return "acceptance.json: `opener` is a list of strings, the command and its arguments"
    own = project() / cmd[0]
    try:
        rest = [a.replace("{uri}", path.as_uri()) for a in cmd[1:]]
        rest += [] if rest != cmd[1:] else [str(path)]
        rc = subprocess.run([str(own) if own.is_file() else cmd[0], *rest], cwd=project(),
                            env={**os.environ, OPENING: str(path)}).returncode
    except OSError as e:
        return "opener %s: %s" % (cmd[0], e.strerror or e)
    return "opener %s ended with exit code %d" % (cmd[0], rc) if rc else ""


def open_result(path):
    if os.environ.get(OPENING) == str(Path(path).resolve()):
        return False, "not opened - the opener asked for the same file again instead of showing it (.claude/rules/acceptance.json)"
    ok, why = check(path)
    err = show(path) if ok else ""
    return (False, "accepted, but not opened - " + err) if err else (ok, why)


def selftest():
    d = tempfile.mkdtemp()
    os.environ["ACCEPTANCE_DIR"] = str(Path(d) / "state")
    p = str(Path(d) / "image.png")
    Path(p).write_bytes(b"x")
    rep = "The agent saw:\n- a label floats over the wall\n- the light is too round"
    good = ["1: done: label removed from the scene", "2: rejected: the lens really throws a round spot"]
    assert not check(p)[0], "without acceptance it must not pass"
    write(p, "short", "f" * 30, rep, good)
    assert not check(p)[0], "a thin field must fail"
    write(p, "i" * 30, "f" * 30, rep, good[:1])
    assert not check(p)[0], "a fresh-eyes point without an answer must fail"
    write(p, "i" * 30, "f" * 30, rep, good)
    assert check(p)[0], "a full acceptance must pass"
    assert not any(Path(d).glob("*.acceptance.json")), "no record may land next to the result"
    rec = json_file.load(store() / (digest(p)[0] + ".json"))
    assert rec["name"] == "image.png" and d not in json.dumps(rec), "the record names the file, never its path"
    write(p, "i" * 30, "f" * 30, rep, good, parse_claims("Moving heads come from the house ||\nWall 3.2 m || plan.pdf/2"))
    assert not check(p)[0], "a claim without a source must fail"
    write(p, "i" * 30, "f" * 30, rep, good, parse_claims("Wall 3.2 m || measured on site 2026-12-01"))
    assert check(p)[0], "sourced claims must pass"
    os.environ["CLAUDE_PROJECT_DIR"] = d
    rules = Path(d) / ".claude" / "rules"
    rules.mkdir(parents=True)
    seen, opened = Path(d) / "seen.txt", []
    (Path(d) / "opener.py").write_bytes(b"import sys; open(sys.argv[1], 'wb').write(sys.argv[2].encode())")
    real, webbrowser.open = webbrowser.open, opened.append
    assert open_result(p)[0] and len(opened) == 1, "without a setting the default browser opens it"
    setting = [sys.executable, str(Path(d) / "opener.py"), str(seen)]
    (rules / "acceptance.json").write_bytes(json.dumps({"opener": setting}).encode())
    assert open_result(p)[0] and seen.read_bytes() == str(Path(p).resolve()).encode(), "the instance's opener gets the path"
    (rules / "acceptance.json").write_bytes(json.dumps({"opener": [sys.executable, "opener.py", str(seen), "{uri}"]}).encode())
    assert open_result(p)[0] and seen.read_bytes() == Path(p).resolve().as_uri().encode(), "the URI where asked, the opener's folder is the project"
    for bad in ('{"opener": ["no-such-opener"]}', '{"opener": "a string"}', "{broken",
                json.dumps({"opener": [sys.executable, "-c", "raise SystemExit(3)"]})):
        (rules / "acceptance.json").write_bytes(bad.encode())
        assert not open_result(p)[0], "an opener that does not work is named: " + bad
    again = Path(d) / "again.py"  # an opener that asks acceptance.py for the same file; its own count ends it, so a loop is red, not endless
    again.write_bytes(b"import os, subprocess, sys\nn = int(os.environ.get('N', '0'))\nopen(sys.argv[2], 'a').write('x')\n"
                      b"sys.exit(9 if n > 3 else subprocess.run([sys.executable, sys.argv[1], 'open', sys.argv[3]], "
                      b"env={**os.environ, 'N': str(n + 1)}, capture_output=True).returncode)")
    count = Path(d) / "count.txt"
    (rules / "acceptance.json").write_bytes(json.dumps({"opener": [sys.executable, str(again), os.path.abspath(__file__), str(count)]}).encode())
    assert not open_result(p)[0] and count.read_bytes() == b"x", "an opener that asks again is called once and named"
    assert len(opened) == 1, "with an opener set the default browser stays closed"
    webbrowser.open = real
    Path(p).write_bytes(b"changed")
    assert not open_result(p)[0], "a changed result is not opened"
    assert not check(p)[0], "a result changed after its acceptance must fail"
    q = str(Path(d) / "other.png")
    Path(q).write_bytes(b"other")
    src = next(store().glob("*.json"))
    (store() / (digest(q)[0] + ".json")).write_bytes(src.read_bytes())
    assert not check(q)[0], "a record copied to another result must fail"
    v1, v2 = str(Path(d) / "v1.png"), str(Path(d) / "v2.png")
    Path(v1).write_bytes(b"v1")
    Path(v2).write_bytes(b"v2")
    first = "The first reader:\n- the arrow points nowhere"
    one = ["1: done: arrow ends at the desk"]
    write(v1, "i" * 30, "f" * 30, first, one)
    assert check(v1)[0] and not reused(v1), "a new report carries no note"
    write(v1, "i" * 30, "f" * 30, first, one)
    assert not reused(v1), "the same result written again is no reuse"
    ok, _ = write(v2, "i" * 30, "f" * 30, first + "\n", one)
    assert ok and "v1.png" in reused(v2), "an old report on a new result passes and is said"
    write(v1, "i" * 30, "f" * 30, first, one)
    write(v2, "i" * 30, "f" * 30, first, one)
    assert not reused(v1) and "v1.png" in reused(v2), "written again after the other took the report over, both keep their answer"
    write(v2, "i" * 30, "f" * 30, "The second reader:\n- the title is cut", ["1: done: title in two lines"])
    assert check(v2)[0] and not reused(v2), "a new reader ends the note"
    cfg = Path(d) / "cfg" / "projects" / "x"
    cfg.mkdir(parents=True)
    os.environ.update(CLAUDE_CONFIG_DIR=str(Path(d) / "cfg"), CLAUDE_CODE_SESSION_ID="s-1")
    facts = "facts.md says the wall is 3.2 m, plan.pdf shows the door"
    write(v1, "i" * 30, facts, first, one)
    assert not unopened_note(v1), "no transcript: nothing is claimed"
    call = lambda **i: json.dumps({"message": {"content": [{"type": "tool_use", "input": i}]}}) + "\n"
    (cfg / "s-1.jsonl").write_bytes((call(file_path="/p/facts.md") + call(command="acceptance.py write x --facts 'plan.pdf'")).encode())
    write(v1, "i" * 30, facts, first, one)
    assert check(v1)[0] and "plan.pdf" in unopened_note(v1) and "facts.md" not in unopened_note(v1), "a named file nobody opened is said, and passes"
    with open(cfg / "s-1.jsonl", "ab") as f:
        f.write(call(command="pdftotext docs/plan.pdf -").encode())
    write(v1, "i" * 30, facts, first, one)
    assert not unopened_note(v1), "opened by a command: no note"
    with open(cfg / "s-1.jsonl", "ab") as f:
        f.write(call(command="cat Notes.MD && acceptance.py write x").encode())
    (cfg / "s-1" / "subagents").mkdir(parents=True)
    (cfg / "s-1" / "subagents" / "agent-1.jsonl").write_bytes(call(file_path="/p/rig.json").encode())
    facts = "notes.md and rig.json were checked against v1.png, and cts.md too"
    write(v1, "i" * 30, facts, first, one)
    assert json_file.load(store() / (digest(v1)[0] + ".json"))["unopened"] == ["cts.md"], "an agent's read, a command before the write and another case count; the result itself is no source; facts.md is not cts.md"
    print("acceptance selftest ok")


def args(name):
    a = sys.argv
    return [a[i + 1] for i in range(len(a) - 1) if a[i] == name]


def arg(name):
    v = args(name)
    return v[0] if v else ""


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    cmd = sys.argv[1]
    if cmd == "selftest":
        selftest()
        return 0
    if len(sys.argv) < 3 or cmd not in ("write", "check", "open"):
        print(__doc__)
        return 2
    target = sys.argv[2]
    if cmd == "write":
        rf, cf = arg("--fresh-eyes-report"), arg("--claims")
        report = Path(rf).read_text(encoding="utf-8") if rf else ""
        claims = parse_claims(Path(cf).read_text(encoding="utf-8")) if cf else None
        ok, why = write(target, arg("--inventory"), arg("--facts"), report, args("--answer"), claims)
    elif cmd == "open":
        ok, why = open_result(target)
    else:
        ok, why = check(target)
    print(("ACCEPTED: " if ok else "NOT ACCEPTED: ") + why)
    for note in (reused(target), unopened_note(target)) if ok else ():
        if note:
            print(note)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
