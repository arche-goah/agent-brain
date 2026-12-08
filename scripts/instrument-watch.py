#!/usr/bin/env python3
"""instrument-watch.py — an instrument for an unexplained failure runs until the cause is explained.

WHY (operator order 2026-10-29; incident 2026-10-26 on the macOS instance): a desk application quit
twice; a watcher was armed, then left to expire by the session's own rule "only while working at the
desk". The application quit a third time with no instrument running — the exit data was lost. The
operator: "why did you not restart it?" A Monitor ends after 30 minutes and a session ends; nothing
said that the instrument was still owed while the cause stood open.

Data (instance): `.claude/rules/instruments.json`
  {"instruments": [{"id": "<name>", "match": "<substring of the program's or its script's file name; with a / or \\ of its path>",
                    "cause": "<ledger id of the open cause>", "start": "<the command that arms it>"}]}
A cause is open while a registered ledger (`.claude/rules/ledgers.json`) holds `- [ ]` with `id: <cause>`.
Output: one `!!` line per instrument whose cause is open and whose process is not running, with the
command that re-arms it (detached). Silent when every owed instrument runs, or none is owed. A cause
that no ledger names is said too — an instrument tied to nothing is a stale entry. Exit 0 always.

Usage: instrument-watch.py [--repo DIR] [--ps-output FILE]   (--ps-output: fixture seam for the process list)
"""
import argparse
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ledger_fields import first_value  # noqa: E402  the one id grammar (ledger-fields.json)

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):
    pass

BOX = re.compile(r"^- \[( |x|X)\] ")


def load(p):
    try:
        return json.loads(pathlib.Path(p).read_text(encoding="utf-8"))
    except Exception:
        return {}


def cause_states(repo):
    """{ledger id: True if open, False if ticked} over every registered ledger."""
    out = {}
    for rel in (load(repo / ".claude" / "rules" / "ledgers.json").get("ledgers") or []):
        try:
            lines = (repo / rel).read_text(encoding="utf-8").splitlines()
        except OSError:
            continue
        state = None
        for line in lines:
            m = BOX.match(line)
            if m:
                state = m.group(1) == " "
                v = first_value(line, "id")  # the field form on the entry line itself (`... | id: x`)
                if v:
                    out[v] = state
                continue
            if state is None:
                continue
            if not line.startswith(" "):
                state = None
                continue
            v = first_value(line, "id")
            if v:
                out[v] = state
    return out


def process_lines(ps_file=None):
    if ps_file:
        return pathlib.Path(ps_file).read_text(encoding="utf-8").splitlines()
    cmd = ["ps", "-eo", "args"] if os.name != "nt" else ["wmic", "process", "get", "CommandLine"]
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout.splitlines()
    except Exception:
        return None


# What a process line RUNS: its program, and - through interpreters and wrappers - the script it hands on.
# Windows review of #869 (2026-12-08): the first two words missed `"C:\Program Files\...\python.exe" x.py`,
# `python -u x.py`, `bash -c x.sh`, `node -r ./h.cjs x.js` and `caffeinate -i bash x.sh`. Per wrapper: the
# options that take a value, the option that names the script (python -m), the one that carries a command
# (bash -c), and the ones after which no script follows (python -c, node -e). A reader (tail, less, grep, an
# analysis script) is no wrapper, so a log or path it names is never the running instrument.
FAMILIES = [  # (name pattern, options with a value, option naming the script, option carrying a command, no script)
    (r"python[\d.]*w?|py", {"-w", "-x", "-q"}, {"-m"}, set(), {"-c"}),
    (r"bash|sh|zsh|dash", {"-o", "-O", "+o", "+O"}, set(), {"-c"}, set()),
    (r"node|deno|bun", {"-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions"},
     set(), set(), {"-e", "-p", "--eval", "--print"}),
    (r"ruby|perl", set(), set(), set(), {"-e", "-E"}),
    (r"pwsh|powershell", {"-executionpolicy", "-workingdirectory"}, {"-file", "-f"}, {"-command", "-c"}, set()),
    (r"caffeinate", {"-w", "-t"}, set(), set(), set()),
    (r"env", {"-u", "-C"}, set(), {"-S"}, set()),
    (r"sudo", {"-u", "-g", "-C", "-D"}, set(), set(), set()),
    (r"nice", {"-n"}, set(), set(), set()),
    (r"nohup|time", set(), set(), set(), set()),
]


def _family(base):
    for pat, *opts in FAMILIES:
        if re.fullmatch(pat, base.lower()):
            return opts
    return None


def _tokens(line):
    try:
        toks = shlex.split(line, posix=False)  # keeps a quoted Windows path with spaces as one token
    except ValueError:
        toks = line.split()
    return [t[1:-1] if len(t) > 1 and t[0] == t[-1] and t[0] in "\"'" else t for t in toks]


def _base(tok):
    b = re.split(r"[\\/]", tok)[-1]
    return b[:-4] if b.lower().endswith(".exe") else b


def run_names(line):
    """The program and every script it hands on, as tokens (paths kept)."""
    toks, out, i = _tokens(line), [], 0
    while i < len(toks):
        prog = toks[i]
        out.append(prog)
        fam = _family(_base(prog))
        if fam is None:
            break  # no wrapper: what follows are its arguments, never a program it runs
        value, script, command, stop = fam
        fold = (lambda s: s.lower()) if re.fullmatch(r"pwsh|powershell|python[\d.]*w?|py", _base(prog).lower()) \
            else (lambda s: s)  # PowerShell options are case-blind; python's -W/-X/-Q are listed folded
        i += 1
        while i < len(toks):
            t = fold(toks[i])
            if _base(prog).lower() == "env" and re.match(r"^[A-Za-z_]\w*=", toks[i]):
                i += 1  # env VAR=value
            elif t in stop:
                return out
            elif t in script:
                return out + toks[i + 1:i + 2]
            elif t in command:
                i += 1
                break  # the command string's first word runs next
            elif t in value:
                i += 2
            elif t.startswith(("-", "+")):
                i += 1
            else:
                break  # the first non-option argument: the next program or the script
        else:
            break
    return out


def runs(match, line):
    """A match with a path separator is read against the whole token, else against its file name."""
    by_path = "/" in match or "\\" in match
    return any(match in (t if by_path else _base(t)) for t in run_names(line))


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    ap.add_argument("--ps-output")
    a = ap.parse_args(argv)
    repo = pathlib.Path(a.repo)
    items = load(repo / ".claude" / "rules" / "instruments.json").get("instruments") or []
    if not items:
        return 0
    causes = cause_states(repo)
    procs = process_lines(a.ps_output)
    for it in items:
        name, cause = it.get("id", "?"), it.get("cause", "")
        if cause not in causes:
            print(f"!! instrument '{name}': its cause '{cause}' stands in no registered ledger — tie it to the open "
                  "ledger entry, or remove the instrument")
            continue
        if not causes[cause]:
            continue  # cause explained: the instrument is no longer owed
        if procs is None:
            print(f"instrument '{name}': process list unreadable — not checked (cause '{cause}' is open)")
            continue
        match = str(it.get("match") or "").strip()
        if not match:
            print(f"!! instrument '{name}' names no `match` - an empty match would count every process as the instrument")
            continue
        # The program or its script, not any word of a command line (weak-checks run 2026-11-29: `tail -f
        # .../onpc-watch.log` counted as the running onpc-watch) - see runs().
        if not any(runs(match, p) for p in procs):
            print(f"!! instrument '{name}' is not running, its cause '{cause}' is still open — re-arm it detached: "
                  f"{it.get('start', '(no start command named)')}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
