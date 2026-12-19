#!/usr/bin/env python3
"""Where do this brain's mechanisms work AGAINST each other?

The fast self-test (`scripts/brain-selftest.sh`) answers "does each mechanism still
run". This answers the harder one the operator asked for (2026-08-20): contradictions,
friction between mechanisms, and whether the whole still makes sense.

The trigger was a measured case: consolidating seven Stop hooks into one dispatcher
silently turned `hook-coverage.py` into a permanent false alarm, because it matches
helper filenames in settings.json and cannot know a dispatcher runs them. Both parts
worked perfectly on their own. Nothing was broken — they just stopped fitting.

WHAT THIS IS AND IS NOT: it detects friction CANDIDATES mechanically and prints them
with the reason they look suspicious. It does not judge — judging "is this sensible"
needs a reader, and it is cheap once the candidates are on the table. That split is the
point: the expensive multi-agent coherence-scan audits the RULES, this audits the
MACHINERY, and neither guesses what the other measures.

    python3 scripts/brain-friction.py [brain-root]

Exit 0 always: everything here is a candidate for a decision, never a verdict. A tool
that fails on a suspicion trains people to ignore it.
"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

# This script's stdout is PARSED by scripts/brain-check.sh (a `sed` for the candidate
# count). On Windows, Python's stdout is neither UTF-8 nor LF once it is redirected: it
# takes the ANSI codepage and translates newlines. Measured 2026-09-24 on a Windows brain,
# core v1.3.38: the headline's em dash left this script as the single byte 0x97 and every
# line ended CRLF, so the extracting `sed` could consume neither -- a regex `.*` stops at
# an invalid byte. brain-check.sh then compared `1<0x97> decide each, ...` against 0, said
# `integer expression expected`, and took its "needs a look" branch. The session-start hook
# runs exactly that path, so the brain raised a permanent false alarm while a hand-run
# brain-check was green. The PRODUCER pins the form; a consumer cannot repair bytes that
# already left wrong (core register docs/os-traps.md, form A and OS-2).
try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # a stream that cannot be reconfigured
    pass

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1
                       else os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
os.chdir(ROOT)
findings = []


def note(kind, text, why):
    findings.append((kind, text, why))


def read_json(path):
    """{} for a missing file, as before; a present file that cannot be read is {} too, and a candidate of its own
    (weak-checks audit 2026-11-29: a BOM'd stop-checks.json was read as "no stop checks", without a word)."""
    notes = []
    data = json_file.load(path, {}, notes)
    for n in notes:
        note("unreadable config", path, n)
    return data


def walk_files(*dirs, exts=(".sh", ".py", ".cjs", ".js", ".md", ".json")):
    for base in dirs:
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = [d for d in dirnames
                           if d not in (".git", "node_modules", "__pycache__")]
            for fn in filenames:
                if fn.endswith(exts):
                    yield os.path.join(dirpath, fn)


settings = read_json(".claude/settings.json")
hooks = settings.get("hooks", {})
stop_cfg = read_json(".claude/rules/stop-checks.json")
checks = stop_cfg.get("checks", [])
# Keyed with "/" on every platform: checks 3 and 4 look up a stop check's `cmd`
# ("core/helpers/x.cjs") here, and os.walk yields "core\\helpers\\x.cjs" on Windows —
# the lookup then missed and both checks went silent there (measured 2026-10-23 in CI).
sources = {p.replace(os.sep, "/"): open(p, encoding="utf-8", errors="ignore").read()
           for p in walk_files(".claude", "core", "scripts", "docs", "config")
           if os.path.isfile(p)}

# --- 1. two mechanisms on the same event, one of them a dispatcher ------------
for event, groups in hooks.items():
    cmds = [h.get("command", "") for g in groups for h in g.get("hooks", [])]
    dispatchers = [c for c in cmds if "dispatcher" in c]
    if dispatchers and len(cmds) > 1:
        note("double-fire", f"{event}: dispatcher plus {len(cmds) - 1} more hook(s)",
             "a dispatcher runs its checks itself — anything also wired directly "
             "fires twice per turn")

def is_fixture(basename):
    return (basename.startswith("test-")
            or basename.endswith(("-test.sh", "-test.py")))


# --- 2. a check that reads settings.json cannot see indirection ---------------
HOOKS_READ = re.compile(r"""\[\s*['"]hooks['"]\s*\]|\.get\(\s*['"]hooks['"]|\.hooks\b|\.hooks\?\.""")
# This is the exact class that was measured: the subject moved behind a dispatcher and
# the check kept matching on the old shape.
if checks:
    registered = {os.path.basename(c.get("cmd", "")) for c in checks}
    for path, text in sources.items():
        if not path.endswith((".py", ".cjs", ".sh")) or "dispatcher" in path:
            continue
        # A fixture builds its own settings.json in a temp dir; it checks nothing live.
        # Measured 2026-11-05 on a macOS instance: test-hook-coverage.sh names question-gate.cjs
        # in a negative case and was reported blind every session start (checks 3 and 4 already
        # skip fixtures with the same predicate).
        if is_fixture(os.path.basename(path)):
            continue
        # A file that DELEGATES to hook-coverage inherits its blindness, it does not
        # add a second one — reporting it separately turns one finding into four.
        if "hook-coverage" in text and "hook-coverage" not in path:
            continue
        # A file that reads stop-checks.json itself knows the indirection: the finding's own
        # remedy ("unless it knows stop-checks.json") is already applied, so it is not blind.
        # Measured 2026-10-11 on a Windows instance: hook-coverage.py (which does read the
        # config, registered_via_dispatcher) was reported blind every session.
        if "stop-checks" in text:
            continue
        # It must READ the hooks of settings.json - index or attribute `hooks` - not only name the file or a helper.
        # Measured 2026-12-18 on a macOS instance: topic-session.py (reads settings.json for enabledPlugins, names
        # session-mode.cjs in its docstring) and compact-handover.cjs (names settings.json for autoCompactWindow,
        # require()s handover-context-gate.cjs as a library) were both reported blind; neither reads a hook entry.
        if "settings.json" in text and HOOKS_READ.search(text):
            # The helper name must appear in CODE: a file that only mentions a helper in a
            # comment does not match on it. Measured 2026-10-19 on a macOS instance:
            # mechanism-guard.cjs names question-gate.cjs in one comment line and was
            # reported blind every session start.
            code = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
            code = "\n".join(l for l in code.splitlines()
                             if not l.lstrip().startswith(("#", "//")))
            hits = [n for n in registered if n and n in code]
            if hits:
                note("blind-to-indirection",
                     f"{path} matches on {', '.join(sorted(hits)[:3])}",
                     "it reads settings.json, but these run via the dispatcher — "
                     "it will report them as missing unless it knows stop-checks.json")

# --- 3. a recorder nobody reads ----------------------------------------------
# The dispatcher's logs (<marker>.jsonl) have ONE reader by construction:
# recorder-report.py, which the brain-scan runs. It counts only while a real script
# starts it. Before it existed, a log counted as read when any file named it — a
# changelog line, a comment, a fixture — so recall and absence looked read and were not
# (measured 2026-10-23, core v2.0.3).
report = next((p for p in sources if os.path.basename(p) == "recorder-report.py"), None)
report_run = report is not None and any(
    re.search(r"recorder-report\.py", t) for p, t in sources.items()
    if p.endswith((".sh", ".py", ".js", ".cjs")) and p != report
    and not is_fixture(os.path.basename(p)) and "brain-friction" not in p)
for c in checks:
    if c.get("mode") != "record":
        continue
    log = f"{c.get('marker', '').lower()}.jsonl"
    # A gate may keep a log of its own instead (promise-gate: promises.jsonl, read by
    # skill session-close) — then the dispatcher's log holds no rows (it is still created,
    # empty, on every clean run since core #693), and the own log is the one that needs a
    # reader.
    gate = c.get("cmd", "")
    own = set(re.findall(r"['\"]([\w.-]+\.jsonl)['\"]", sources.get(gate, ""))) - {log}
    if own:
        readers = [p for p, t in sources.items()
                   if any(o in t for o in own) and p != gate and p != "CHANGELOG.md"
                   and not is_fixture(os.path.basename(p))]
        log = ", ".join(sorted(own))
    else:
        readers = [report] if report_run else []
    if not readers:
        note("write-only", f"{c.get('label')} records to .claude-state/{log}",
             "nothing reads that log — a recording check without a report is a "
             "measurement series nobody looks at")

# --- 4. blocking check without a cooldown ------------------------------------
for c in checks:
    if c.get("mode") == "record":
        continue
    path = c.get("cmd", "")
    text = sources.get(path, "")
    # A gate that fires once per turn or only on the first reply has a quiet period of
    # another shape; it says so under "Frequency design:" (stoppen-gate, premise-gate).
    if text and not re.search(r"cooldown|Frequency design:", text, re.I):
        note("no-cooldown", f"{c.get('label')} ({os.path.basename(path)})",
             "it blocks on every hit with no quiet period — an unconditional trigger "
             "becomes ritual and takes the working checks down with it")

# --- 5. allowlist drift ------------------------------------------------------
manual = read_json(".claude/rules/manual-tools.json").get("manual", [])
existing = {os.path.basename(p) for p in sources}
for name in manual:
    if name not in existing:
        note("stale-allowlist", name,
             "listed as a hand-run tool but the file does not exist any more")
    else:
        # A MENTION IS NOT A CALL — third instance of that class in one day, this time
        # produced by the tool that looks for it. An invocation has a runner in front
        # of it; a docstring naming a script does not.
        # The runner is a WORD of its own: "sh" inside another script's name (a table row "other-ssh.sh/<tool>") is
        # no runner (2026-12-18, an inventory script listing two hand tools was reported as their caller).
        invoke = re.compile(
            r'(?:(?<![\w./$-])(?:bash|sh|node|python3?)\b|\$PY\b|\$PYTHON\b|\./|\bexec |subprocess[^\n]*?)'
            r'[^\n]{0,40}' + re.escape(name))
        # A FIXTURE IS NOT A SCHEDULER. The note below already says being USED by
        # another tool is fine — and then this check reported exactly that case,
        # because a hand tool with an effect proof is CALLED by its own test. The two
        # mechanisms pulled against each other: brain-selftest demands a fixture for
        # every mechanism, this one flagged the fixture as a contradiction, so doing
        # the right thing produced a permanent candidate on every instance. Measured
        # 2026-09-24 on alex-workstation: `onboarding-verify.sh` (hand-run by
        # construction, checks a freshly bootstrapped brain once) reported against
        # `test-onboarding-leak-check.sh`, its own fixture.
        #
        # The predicate is the one brain-selftest.sh already uses for the same blind
        # spot — three naming shapes, all of them the fixture layer, not a mechanism.
        # Kept as a literal copy rather than a shared import: the two runners have no
        # common module today, and inventing one for four lines is the bigger change.
        # (`is_fixture` is defined above check 2, which needs the same predicate.)
        callers = [p for p, t in sources.items()
                   if p.endswith((".sh", ".py", ".cjs")) and invoke.search(t)
                   and os.path.basename(p) != name
                   and not is_fixture(os.path.basename(p))]
        if callers:
            # Report a REAL caller, not merely the first match: before this filter the
            # reported name could be a fixture while an actual scheduler sat further
            # down the list, which points the reader at the harmless half of the find.
            note("allowlist-contradiction", f"{name} is invoked by "
                 f"{os.path.basename(callers[0])}",
                 "it is declared hand-run, but a script actually starts it — one of "
                 "the two statements is wrong (being USED by another tool is fine; "
                 "being scheduled behind the operator's back is not)")

# --- 6. dangling references in the rule stack --------------------------------
claude_md = sources.get("CLAUDE.md", "")
for imp in re.findall(r'^@([\w./-]+)', claude_md, re.M):
    if not os.path.exists(imp):
        note("dangling-import", imp, "CLAUDE.md imports a rule file that is not there — "
             "the rule is silently absent from every session")

for path, text in sources.items():
    if not path.endswith(".json") or "settings" not in path and "checks" not in path:
        continue
    for ref in re.findall(r'"((?:core|scripts|helpers)/[\w./-]+\.(?:cjs|py|sh))"', text):
        if not os.path.exists(ref):
            note("dangling-config", f"{path} -> {ref}",
                 "the config points at a file that does not exist")

# --- accepted candidates: judged once, not asked again ------------------------
# A scanner that keeps reporting a decision that was already made becomes noise, and
# noise is how the working checks lose their audience. Accepted entries carry the
# REASON, so disagreeing later is possible against something concrete.
# An acceptance is judged again after REVIEW_DAYS (operator order 2026-10-29: a deviation allowed once
# is reviewed routinely, not left alone for good): `reviewed`, else `since`, older than that = the
# candidate comes back, marked, until the entry carries a fresh `reviewed` date.
import datetime as _dt
REVIEW_DAYS = 90
_today = _dt.date.fromisoformat(os.environ.get("BRAIN_FRICTION_TODAY") or _dt.date.today().isoformat())
_limit = (_today - _dt.timedelta(days=REVIEW_DAYS)).isoformat()
accepted = read_json(".claude/rules/friction-accepted.json").get("accepted", [])
suppressed = 0
kept = []
for kind, text, why in findings:
    hit = next((a for a in accepted if a.get("kind") == kind and a.get("match", "") in text), None)
    stamp = str((hit or {}).get("reviewed") or (hit or {}).get("since") or "")
    if hit and stamp >= _limit:
        suppressed += 1
    elif hit:
        kept.append((kind, text, f"{why} [accepted {stamp or 'undated'}, due for review: still true? then set \"reviewed\": \"<today>\"]"))
    else:
        kept.append((kind, text, why))
findings = kept

# --- report ------------------------------------------------------------------
print(f"brain friction scan — {ROOT}")
if suppressed:
    print(f"({suppressed} candidate(s) accepted earlier — "
          f".claude/rules/friction-accepted.json carries the reasons)")
print()
if not findings:
    print("no friction candidates found.")
    print("\nThat is not a clean bill of health: this checks the shapes it knows "
          "(double firing, blind checks, write-only recorders, missing cooldowns, "
          "allowlist contradictions, dangling references). Whether the whole still "
          "makes SENSE is a reading job, and the candidates above are what makes it "
          "cheap.")
    sys.exit(0)

by_kind = {}
for kind, text, why in findings:
    by_kind.setdefault(kind, []).append((text, why))
for kind, items in by_kind.items():
    print(f"{kind} ({len(items)}):")
    for text, why in items:
        print(f"  ?? {text}")
        print(f"     {why}")
    print()
print(f"{len(findings)} friction candidate(s) — decide each, none of them is a verdict.")
sys.exit(0)
