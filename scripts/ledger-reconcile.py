#!/usr/bin/env python3
"""Ledger reconcile: does the ledger's checkbox still say what the system says?

WHY (2026-10-19, a proving brain): 11 of the 12 orders a brain-scan had filed four days
earlier were done and still listed open. One commit carried out the fixes AND entered the
same findings as `- [ ]` — the state was copied from the report, never measured. The
session start and the ledger aggregator trust the checkbox, so the done work kept showing
as open work and was handed around as such. The operator's words: when something done is
listed as not done, find out why and fix the cause, as a standard, not case by case.

The carrier: an entry names how "done" is measured. A ledger entry (a `- [ ]` / `- [x]`
line plus its indented field lines) may carry
    check: <shell command>          exit 0 = the thing is done (read-only, fast)
    check: none — <why not>         not machine-checkable, said so on purpose
    check: delivered [owner/name]   a merged PR of the pinned core (or of that repo), or a commit of this brain, holds the
                                    line `Delivers: <this entry's id>` (scripts/delivery_lines.py) - for own work whose
                                    PR has no number yet. An entry with a real run keeps the run: it proves more
The script runs every `check:` of the registered ledgers and reports:
  DONE-OPEN   the entry is open, its check passes      -> tick it, and name why it was missed
  DELIVERED   the entry is open, merged work says it delivers it -> look at the effect, then tick it
  UNSAID      the entry is ticked behind `check: delivered`, no line says so and its exit names no merged PR of the core.
              Nothing went back: say it (a trailer in the next commit), or name the PR in the exit
  UNREADABLE  the delivery lines of a repo could not be read (offline): its entries are judged neither open nor done
  REGRESSED   the entry is ticked, its check fails     -> reopen it, or the check is wrong. Not for an entry
              whose current exit is `drop` or `parked`: it was closed without the work, nothing went back
  NO-CHECK    an open entry dated on/after `ratchet_since` names no check at all
  UNPROVEN    an open entry whose check was green the first time it was seen: no negative
              control, so "done" is unproven (operator 2026-10-28). The first results live in
              .claude-state/ledger-reconcile-seen.json; a brain's first run is a baseline, a
              changed check is seen anew, a hand run with --ledger keeps no memory. An entry line
              `negative-control: <sha>` lifts it when the check, run by this script against that
              commit's tree, is red there.
  PIN-MET     an open `check: none` entry that names the pin and PRs (`#N`, `agent-brain#N`), and
              every one of them is in the brain's pinned core (`pin_repo`, default `core`): its
              head or merge commit is an ancestor of the checkout (`gh pr view` + `git merge-base
              --is-ancestor`). A PR that cannot be read keeps the entry silent, never "met".
  PARKED      an open `check: none` entry whose text holds a command in backticks
              (`` check: none - `grep -c x f` = 1 ``): the measurement exists, but `none` is never
              run. Measured 2026-11-02 on a Windows brain: 16 entries of one ledger parked a command
              there; 5 of the open ones were done (work in the pin or on main) and still open. Write it as the check (a command that exits 0 when done: `grep -q`,
              `test -s`), or keep `none` with a reason and no command.
  MERGED-MAIN a check that reads the pinned core (`core/...`, `git -C core ...`) is red there and green
              on the core's current main (`origin/main`, fetched once per run, read in a temporary
              worktree under .claude-state that is removed afterwards; the submodule's own checkout
              never moves). Measured 2026-11-12 on the macOS instance: five entries whose work was
              merged on core main (a train merge) read red against the pin and were taken for
              "waiting for the next pin"; the operator: merged work is done in the core, the pin is a
              release question, nothing waits on it. An open entry is reported as done (tick it), a
              ticked one is not REGRESSED; red on main as well stays red.
  FORM-ONLY   an open entry whose exit says the work is the AI's own or rides on a PR (`exit: ai-does-it`,
              `in-pr`) and whose check is made only of word and file probes (`grep`, `test`, `ls`, `wc`, `cat`,
              `head`, `tail`, `diff`, `git grep`, `git ls-files`, `git cat-file`): refused as proof of delivery,
              named and not run - the word stays when the delivery breaks (see RUNNERS below). A proof is a
              run that fails without the delivery, or the merge (`git merge-base --is-ancestor`, `gh pr view … |
              grep -q MERGED`). `form-ok: <why>` on the entry says the text IS the delivery. `--form-report`
              counts such entries without running a check - the open ones, and the TICKED ones that claim a
              delivery (exit ai-does-it, in-pr, done-already, done, or no exit line; an exit that hands the
              entry elsewhere claims none) - and exits 1 while a ticked one exists, 2 when it could not count.
A check that times out or cannot start is reported as such, never as done.

Two bounds, because the checks run on their own at every session start:
- Only READ commands run. A check is parts joined by `&&`, `||` or `|`; every part must start
  with an allowed prefix (`allowed`, default ALLOWED below), any other shell control character
  (`;`, a single `&`, `<`, `>`, `(`, `)`, `$`, backtick, braces, newline) refuses the check, and
  so do options that write or start a program (`--output`, `--ext-diff`, `-O`, ...). A refused
  check is named, never run. "read-only" is then a property the script enforces.
- The session start never waits for the checks: it runs `--cached`, which prints the brief
  result of the PREVIOUS run (silent when that was clean) and starts the next run in the
  background — the brain-check pattern. Measured 2026-10-19 on a Windows brain: the start
  already took 18-28 s of its 30 s hook limit without this script, one start was cut at 31 s.
  The answer arrives one start later, said with its time.
- One time budget for the whole run (`budget_s`, default 30 s; each check also has
  `timeout_s`, default 5 s; a check starts only while its full timeout still fits). Checks the
  budget does not reach are counted as not run this time, never as done.

Ledgers are instance data: `.claude/rules/ledgers.json`
    {"ledgers": ["docs/maintenance/orders.md", ...], "ratchet_since": "YYYY-MM-DD",
     "timeout_s": 5, "budget_s": 10, "allowed": ["test", "grep", "git log", ...],
     "pin_repo": "core"}
Paths are relative to the brain root. No file = nothing registered (said once, not a gate).

Usage: ledger-reconcile.py [--root DIR] [--brief|--cached] [--ledger PATH ...] [--since DATE]
  --brief   silent when clean, one `!!` line per class otherwise
  --cached  what the session start runs: last run's --brief result now, next run in the background
            (result file .claude-state/ledger-reconcile.brief, its time in ...stamp)
Exit: 0 always without --strict; with --strict 1 when DONE-OPEN, MERGED-MAIN or REGRESSED exist.
Checks run with the brain root as working directory.
"""
import argparse
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ledger_fields import first_value  # noqa: E402  the one id grammar (ledger-fields.json)
from delivery_lines import Deliveries  # noqa: E402  the one reader of `Delivers: <id>`

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except Exception:
    pass

ENTRY = re.compile(r"^- \[( |x|X)\] (.*)$")
# An open `check: none` entry that waits for "the pin that carries #N" (2026-11-02, operator: yes,
# core PR): measured that day, four such PRs were in the brain's pin and none of the five entries
# moved — `none` was never looked at again. A bare `#N` or `agent-brain#N` is a PR of the pin repo;
# `<other-repo>#N` is not.
PIN_WORD = re.compile(r"(?<![\w-])pin\b", re.I)   # not inside a slug (`none-pin-bedingung`)
PIN_NEAR = 80   # characters on each side of the word pin in which a #N is the condition
PR_REF = re.compile(r"(?:(?<![\w-])agent-brain#|(?<![\w/#-])#)(\d+)\b")
# A bare `#N` right after another repo's name and one space ("heavy-metal #67") is that repo's number, not the
# core's: measured 2026-11-18 on the macOS instance, a project ledger's "Pin-Lage ... heavy-metal #67" read as
# a core PR waiting for the pin.
OTHER_REPO_BEFORE = re.compile(r"(?<![\w-])(?!agent-brain\s$)([A-Za-z0-9_.]+(?:-[A-Za-z0-9_.]+)+)\s$")


def core_refs(text, ledger=""):
    """The core PR numbers in `text`: `agent-brain#N`, and a bare `#N` no other repo's name owns. A hyphenated word
    before a bare `#N` is a repo's name only when the ledger also writes it as one (`name#N` or `owner/name`): the
    Windows review of this change (2026-11-18) measured "the follow-up #601" read as a repo and the core PR dropped."""
    out = []
    for m in PR_REF.finditer(text):
        if m.group(0).startswith("#"):
            o = OTHER_REPO_BEFORE.search(text[max(0, m.start() - 60):m.start()])
            if o and re.search(r"(?<![\w-])" + re.escape(o.group(1)) + r"#\d|/" + re.escape(o.group(1)) + r"\b", ledger or text):
                continue
        out.append(m.group(1))
    return out
# A field line is `  key: value`, and just as often a list item `  - key: value` or a code span
# `  - `key: value``: measured 2026-10-26 on the Windows instance, 20 of 20 entries the ratchet
# named as "without a check" were in list form, ids and checks unread.
FIELD = re.compile(r"^\s{2,}(?:[-*]\s+)?`?([a-z_-]+):\s?(.*)$")
# `id:` and `check:` kept on the entry line itself, as open-items.py reads `id:` there (measured 2026-11-02 on the
# Windows instance: 23 open entries wrote `| check: ...` inline, the ratchet named them all "without a check").
# Fields are separated by ` | `, ` · ` or ` ; ` (the macOS instance keeps the middle dot, the separators
# live-doc-lint.py accepts too); a value ends before the next `<sep> <word>:` or at the line end, and a value
# that opens with a backtick ends at its closing one.
INLINE_FIELD = re.compile(r"(?:^|\s)(id|check):\s*(`[^`]*`|.+?)\s*(?=\s[|·;]\s[^\s|·;]+:|$)")
DATE = re.compile(r"\b(20\d\d-\d\d-\d\d)\b")
NONE = re.compile(r"^none\b", re.I)
DELIVERED = re.compile(r"delivered(?:\s+([\w.-]+/[\w.-]+))?(?:\s+#.*)?")   # the whole check; `delivered soon` is a command
# A current exit line: a field line `exit:` (also as a list item or in backticks); `was-exit:` is history, not counted.
# A prose line that merely starts with the field name in a code span ("  `exit: ask-operator` went through ...") is no field:
# in the field's code-span form the span runs to the line end (measured 2026-11-08, macOS instance: counted as a second exit).
NOT_PROSE = r"(?![\s>*-]*`exit:[^`\n]*`[ \t]*\S)"
MULTI_EXIT = re.compile(r"^" + NOT_PROSE + r"[\s>*-]*`?exit:", re.M)
# The kind of the current exit (`exit: ai-does-it 2026-11-08 ...` -> ai-does-it); the same prose rule as MULTI_EXIT.
EXIT_KIND = re.compile(r"^" + NOT_PROSE + r"[\s>*-]*`?exit:\s*`?([\w-]+)", re.M)
# Exits that say the remaining work is the AI's own or rides on a PR: their delivery is code or a merge, which a
# reading command can see. With `check: none` nothing ever sees it, and the entry is reported open after it shipped.
OWN_WORK = {"ai-does-it", "in-pr"}
# Exits that close an entry WITHOUT the work: its check stays red for good, which is no regression.
UNDELIVERED = {"drop", "parked"}
# A command parked as text behind `none` (see PARKED above): a backtick span whose first word is a
# command. A path or a name in backticks (`core/x.md`, `#315`) is no command and stays a reason.
PARKED_CMD = re.compile(r"`\s*(?:test|\[|grep|ls|wc|head|tail|cat|diff|git|gh|python3?|node|bash|sh|find|jq)\s[^`]+`")


def entries(text):
    """Yield dicts: done, title, fields, first_date, line — one per checkbox entry."""
    cur = None
    for n, line in enumerate(text.splitlines(), 1):
        m = ENTRY.match(line)
        if m:
            if cur:
                yield cur
            cur = {"done": m.group(1) != " ", "title": m.group(2).strip(), "fields": {},
                   "text": line, "line": n}
            for f in INLINE_FIELD.finditer(m.group(2)):
                if f.group(1) not in cur["fields"]:
                    cur["fields"][f.group(1)] = f.group(2).strip().strip(" |·;").strip("`").strip()
                    cur.setdefault("inline", set()).add(f.group(1))
            # The id by the ONE grammar (ledger-fields.json): INLINE_FIELD misses a bold `**id: x**`. Measured
            # 2026-12-12 on the macOS instance: such entries carried no id and --ids never found them.
            if "id" not in cur["fields"] and first_value(m.group(2), "id"):
                cur["fields"]["id"] = first_value(m.group(2), "id")
                cur.setdefault("inline", set()).add("id")
            continue
        if cur is None:
            continue
        if not line.strip() or not line.startswith(" "):
            yield cur
            cur = None
            continue
        cur["text"] += "\n" + line
        f = FIELD.match(line)
        # a field line of its own outranks the same field kept inline on the entry line
        if f and (f.group(1) not in cur["fields"] or f.group(1) in cur.get("inline", ())):
            cur["fields"][f.group(1)] = f.group(2).strip().strip("`").strip()
            cur.get("inline", set()).discard(f.group(1))
    if cur:
        yield cur


def find_shell(explicit=None):
    """The POSIX shell that runs the checks, as a native path — never WSL's launcher.

    On Windows a bare-name lookup from Python finds System32's WSL launcher before Git Bash
    (docs/os-traps.md OS-14), so Git Bash is derived from git's own install folder:
    <Git>/cmd/git.exe or <Git>/mingw64/bin/git.exe -> <Git>/bin/bash.exe.
    """
    if explicit:
        return explicit
    env = os.environ.get("LEDGER_RECONCILE_SHELL")
    if env:
        return env
    if os.name == "nt":
        git = shutil.which("git")
        if not git:
            return None
        here = pathlib.Path(git).resolve().parent
        for base in (here.parent, here.parent.parent):
            cand = base / "bin" / "bash.exe"
            if cand.is_file():
                return str(cand)
        return None
    return shutil.which("bash")


# Prefixes a part of a check may start with — commands that read. A git subcommand is named in
# full, so `git push` or `git commit` never matches. An instance widens or narrows it with
# "allowed" in its ledgers.json; the list replaces this one, it does not add to it.
# `find` is NOT here: -delete/-exec make it a writer, and a check rarely needs it (`ls`, `test`).
ALLOWED = ["test", "[", "grep", "ls", "wc", "head", "tail", "cat", "diff",
           "git log", "git show", "git grep", "git rev-parse", "git ls-files", "git cat-file",
           "git merge-base", "git diff", "git status", "gh pr view"]
# `gh pr view` reads a PR's state - the natural check of an entry whose exit waits on a merge (measured
# 2026-11-07 on the Windows instance: 10 such checks in one brain's ledgers, every one refused). It is allowed
# only when it feeds a filter (`| grep -q MERGED`): it exits 0 for any existing PR, so as the last part it is
# refused in permitted(). Its one acting option opens a browser; that is refused below. `git -C <dir>` is read as the same git command:
# every brain checks its core submodule as `git -C core ...`; `-c` (a config override) stays refused.
GH_OPENS = {"--web", "-w"}
# The shell grammar a check may use is closed, not filtered: parts joined by `&&`, `||` or `|`
# (a pipe), each part a plain command with words. After those separators are taken out, ANY
# other shell control character refuses the check — `;`, a single `&`, `<`, `>`, `(`, `)`,
# `$`, a backtick, a newline. A blocklist of known tricks loses to the next trick (review of
# this PR, 2026-10-19: `&`, `<(…)` and a `;` inside find's -exec passed the first list).
SPLIT = re.compile(r"\s*(?:&&|\|\||\|)\s*")
CONTROL = re.compile(r"[;&<>()$`\n\r{}]")
# Options of allowed commands that write a file or start another program.
WRITING_OPTION = re.compile(r"^(--output|--ext-diff|--textconv|-O|--open-files-in-pager|--exec)")


def strip_comment(cmd):
    """The check without its trailing shell comment (` # ...` outside quotes). Measured 2026-12-07 on the macOS instance:
    8 of 9 refused checks carried `(` or `;` only in that comment - it never runs, so it does not decide."""
    q = None
    for i, ch in enumerate(cmd):
        if q:
            if ch == q:
                q = None
        elif ch in "'\"":
            q = ch
        elif ch == "#" and (i == 0 or cmd[i - 1] in " \t"):
            return cmd[:i].rstrip()
    return cmd


def permitted(cmd, allowed):
    """True when every part of the check is an allowed reading command and nothing can write."""
    parts = SPLIT.split(strip_comment(cmd).strip())
    if any(CONTROL.search(p) for p in parts):
        return False
    for part in parts:
        words = part.strip().lstrip("!").split()
        if not words:
            return False
        if len(words) > 3 and words[0] == "git" and words[1] == "-C":
            words = ["git"] + words[3:]
        if words[0] == "gh" and GH_OPENS & set(words):
            return False
        if not any(words[:len(p.split())] == p.split() for p in allowed):
            return False
        if any(WRITING_OPTION.match(w) for w in words[1:]):
            return False
    # `gh pr view` exits 0 for any PR that exists, open or merged, so as the LAST part it measures
    # nothing (measured 2026-11-23: `gh pr view 95 --json state` passed on an OPEN PR and the entry
    # was reported "done, tick it"). It must feed a filter: `gh pr view N --json state | grep -q MERGED`.
    if parts[-1].strip().lstrip("!").split()[:3] == ["gh", "pr", "view"]:
        return False
    return True


# A check made only of word and file probes reads a FORM: the word stays when the delivery breaks. Measured
# 2026-11-30 on a macOS instance (audit of the checks): 221 of 305 command checks in 29 ledgers were such probes,
# 173 ticked entries stood on one, and in 10 of 10 sampled ones the delivery could break with the check still green
# (a comment line carrying the word, a hook file emptied while its settings line stays, a script unwired). For an
# entry whose delivery is behaviour - its exit says the work is the AI's own or rides on a PR (OWN_WORK) - such a
# check is refused as proof: an open entry is named and not run, and --form-report counts the ticked ones. Where
# the text IS the delivery (a rule line, a document), the entry says so: `form-ok: <why>`.
# Since 2026-12-15 (audit-audit 2026-12-14 AA-2) the list is POSITIVE: a check counts as a run only when one of its
# parts starts a program from a file (RUNNERS with a script argument, not `-c`/`-e` inline text), or asks git or gh
# for state other than a word, a path or the PR's own text. Every other head - rg, echo, true, sed, find, jq, sleep,
# curl without the status code, an inline `python3 -c` count - reads a form: the negative list let 7 of 8 such forms pass as a run.
RUNNERS = {"sh", "zsh", "python3", "python", "py", "node", "npm", "npx", "pytest", "make", "swift", "pwsh",
           "powershell", "cargo", "go", "uv", "ruby", "deno", "bash"}
SELF_RUN = {"pytest", "make"}                 # bare, they run the repo's files (tests, a Makefile)
# A wrapper starts the command after it; its options are skipped, with the argument of those that take one (review of
# #1069: `timeout -s KILL 30 bash run.sh`, `env -i`, `sudo` fell through to FORM). `;` needs no rule here: permitted()
# refuses any check carrying it before it runs.
WRAPPERS = {"env": {"-u", "--unset", "-C", "--chdir"}, "command": set(), "exec": {"-a"}, "nohup": set(),
            "time": {"-o", "-f"}, "sudo": {"-u", "-g", "-C", "-h", "-p", "-U"}, "nice": {"-n"},
            "timeout": {"-s", "--signal", "-k", "--kill-after"}}
SSH_ARG = {"-p", "-i", "-o", "-l", "-F", "-J", "-b", "-c", "-e", "-E", "-L", "-R", "-D", "-W", "-S", "-m", "-O", "-Q", "-w"}
SCRIPT = re.compile(r"\.(?:sh|bash|py|cjs|mjs|js|ps1)$", re.I)


# Options whose NEXT word is their argument, not the script (review of #1069: `python3 -X utf8 -c`, `bash -o pipefail
# -c`, `node -r x -e` passed as runs because the argument ended the scan). PowerShell's are matched by prefix below.
ARG_OPTS = {"python": {"-X", "-W"}, "sh": {"-o", "+o", "-O", "+O"}, "node": {"-r", "--require"}, "ruby": {"-r", "-I"}}
PS_ARG = ("-executionpolicy", "-windowstyle", "-outputformat", "-inputformat", "-configurationname", "-psconsolefile",
          "-version", "-workingdirectory", "-settingsfile")


def ps_prefix(low, name, shortest=2):
    """`low` abbreviates the PowerShell parameter `name` (PowerShell accepts any unambiguous prefix)."""
    return len(low) >= shortest and name.startswith(low)


def inline(head, opts):
    """True when the runner's leading options hand it inline text instead of a file (Windows review of #1069: a flag
    clustered or not first - `bash -lc`, `sh -ec`, `python3 -I -c`, `pwsh -Command`, `node -pe` - passed as a run).
    The scan skips the argument of an option that takes one (ARG_OPTS); an option outside that list that takes an
    argument still ends the scan there, and its argument is read as the script (a run - the safe side is a form)."""
    fam = "python" if head in ("python", "python3", "py") else "sh" if head in ("sh", "zsh", "bash") else head
    skip = False
    for o in opts:
        if skip:
            skip = False
            continue
        low = o.lower()
        if head in ("pwsh", "powershell"):
            if not o.startswith("-"):
                # Windows PowerShell 5.1 runs a positional argument as a command - but a positional script path as a
                # file (`powershell ./x.ps1`, measured in the review of #1095); pwsh runs any positional as a file
                return head == "powershell" and not SCRIPT.search(o.strip("'\""))
            if ps_prefix(low, "-file"):
                return False
            if ps_prefix(low, "-command") or low == "-c" or low in ("-e", "-ec") or ps_prefix(low, "-encodedcommand", 3):
                return True
            # after -c/-e/-f: a two-letter prefix (`-w hidden`, `-v 2`) and the alias `-ep` take an argument too
            skip = low == "-ep" or any(ps_prefix(low, p, 2) for p in PS_ARG)
            continue
        if not o.startswith(("-", "+")):
            return False                      # the first non-option is the script: a file
        if o in ARG_OPTS.get(fam, ()):
            skip = True
            continue
        if fam == "sh" and not o.startswith("--") and o.startswith("-") and "c" in o[1:]:
            return True
        # python: walk a short cluster as getopt does - `c` is inline text (`-Ic`, `-Sc`); `m`, `W`, `X` take the rest
        # of the word as their argument (`-mcompileall` is a module run, `-Wdefault::ResourceWarning` a warning filter;
        # review of #1095: a `c` inside that argument read as inline)
        if fam == "python" and not o.startswith("--"):
            for i, ch in enumerate(o[1:]):
                if ch == "c":
                    return True
                if ch == "m":
                    return False              # a module run, its name attached or next
                if ch in "WX":
                    skip = i == len(o) - 2    # the argument is the next word when nothing follows in the cluster
                    break
            continue
        if fam == "node" and (low in ("--eval", "--print") or (not o.startswith("--") and set(o[1:]) & {"e", "p"})):
            return True
        if fam == "ruby" and not o.startswith("--") and "e" in o[1:]:
            return True
    return False
FORM_GIT = {"grep", "ls-files", "cat-file",    # the same probes, asked of git: a word, a path, an object
            "status"}                          # exits 0 whatever the tree holds: `grep -q x f && git status` passed as a run
# A search in the text a PR's author wrote finds a MENTION, not a delivery (audit-audit 2026-12-21 AA-6, macOS instance:
# 97 ledger entries asked `gh pr list --search '"<id>" in:body'`; six package checks were red with 19 of 24 merges
# shipped, and seven open entries would have read green over a PR that only names them).
PR_TEXT = re.compile(r"\bin:(?:title|body|comments)\b")
FORM_MODULES = {"json.tool"}                   # `python3 -m json.tool f` parses a file, it runs none of the repo's
DONE_KINDS = {"done-already", "done"}          # exits that tick the box "with the evidence" (skill backlog-catch-up)


def node_test(opts):
    """`--test` among node's LEADING options only - after inline text or the script it is that program's argv
    (`node -e 1 --test`, review of #1095 at 680de967)."""
    for o in opts:
        if o == "--test":
            return True
        if not o.startswith("-") or o in ("--eval", "--print") or (not o.startswith("--") and set(o[1:]) & {"e", "p"}):
            return False
    return False


def form_only(cmd):
    """True unless some part of the check runs a program from a file or reads git/gh state beyond a word or a file."""
    for part in SPLIT.split(cmd.strip()):
        words = part.strip().lstrip("!").split()
        # a quoted program path with a space is one word (`"C:\Program Files\nodejs\node.exe" -e 1`, review of #1095)
        if words and words[0][:1] in "'\"" and not (len(words[0]) > 1 and words[0].endswith(words[0][0])):
            q = words[0][0]
            end = next((i for i, w in enumerate(words[1:], 1) if w.endswith(q)), None)
            if end is not None:
                words = [" ".join(words[:end + 1])] + words[end + 1:]
        base = lambda w: re.sub(r"\.exe$", "", re.split(r"[/\\]", w.strip("'\""))[-1], flags=re.I).lower()
        while words:
            if re.match(r"^[A-Za-z_]\w*=", words[0]):
                words = words[1:]
                continue
            name = base(words[0])             # `/usr/bin/env`, `/usr/bin/timeout` too (review of #1095)
            if name not in WRAPPERS:
                break
            words = words[1:]
            while words and words[0].startswith("-"):
                o, words = words[0], words[1:]
                if o == "--":
                    break
                # a cluster ending in an option that takes an argument (`sudo -iu ci`) takes the next word too
                arg = o in WRAPPERS[name] or (not o.startswith("--") and len(o) > 2 and "-" + o[-1] in WRAPPERS[name])
                if arg and words:
                    words = words[1:]
            if name == "timeout" and words:
                words = words[1:]             # the duration
        if not words:
            continue
        w0 = words[0].strip("'\"")
        head = base(w0)
        # a script executed directly (`./x.sh`, `scripts/x.sh`, `core/scripts/x.py`) is a run (Windows review of #1069),
        # and so is a relative path whose file name has no dot (`./scripts/brain-selftest`, `scripts/run`); a relative
        # path to a document (`docs/x.md`) is not a program, and an absolute path (`/usr/bin/grep`, a quoted
        # `"C:\Program Files\...\node.exe"`) is read by its head like any command (review of #1095)
        # a relative path to an interpreter (`.venv/bin/python -c 1`, `./node_modules/.bin/node -e 1`) is read by its
        # head, so inline() sees the flag (review of #1095 at 680de967)
        if re.search(r"[/\\]", w0) and (SCRIPT.search(w0) or (
                head not in RUNNERS and not re.match(r"^(?:/|[A-Za-z]:[/\\]|\\\\)", w0)
                and "." not in re.split(r"[/\\]", w0)[-1])):
            return False
        if head in SELF_RUN or (head == "node" and node_test(words[1:])):
            return False                      # bare, they run the repo's files (`node --test` like pytest)
        if head == "ssh":
            # a remote run counts as a run when the remote command does (review of #1069): read it like a local check
            rest = words[1:]
            while rest and rest[0].startswith("-"):
                o, rest = rest[0], rest[1:]
                if o == "--":
                    break
                if o in SSH_ARG and rest:
                    rest = rest[1:]
            cmdw = rest[1:]
            if cmdw[:1] == ["--"]:
                cmdw = cmdw[1:]               # `ssh host -- cmd`
            remote = " ".join(cmdw).strip("'\"")
            if remote and not form_only(remote):
                return False
            continue
        if head == "deno" and words[1:2] == ["eval"]:
            continue                          # inline text
        if len(words) > 3 and head == "git" and words[1] == "-C":
            words = ["git"] + words[3:]
        if head == "git":
            # `git show <rev>:<path>` prints a file and `git rev-parse --verify <rev>:<path>` asks if it exists: a word
            # or a file, asked of git (Windows review of #731, 2026-12-02: both passed as proof of delivery)
            blob = any(":" in w and not w.startswith("-") for w in words[2:])
            if len(words) >= 2 and not (words[1] in FORM_GIT or (words[1] in ("show", "rev-parse") and blob)):
                return False
        elif head == "gh":
            # `gh pr view N --json title|body|comments` reads text the PR's author wrote, never a merge or a check
            if PR_TEXT.search(part):
                continue
            fields = next((words[i + 1] for i, w in enumerate(words[:-1]) if w == "--json"), "")
            if words[1:3] != ["pr", "view"] or not fields or not set(fields.split(",")) <= {"title", "body", "comments"}:
                return False
        elif head == "curl":
            # the status code comes from the running service; a word in the page it returns is still a word
            if "%{http_code}" in part or "%{response_code}" in part:
                return False
        elif head in RUNNERS and any(a == "-m" and b in FORM_MODULES for a, b in zip(words[1:], words[2:])):
            continue
        elif head in RUNNERS and len(words) > 1 and not inline(head, words[1:]):
            if any(not w.startswith("-") for w in words[1:]):
                return False
    return True


def form_ok(e):
    """`form-ok: <why>` declares the text IS the delivery - only with a reason: three words, twenty characters
    (audit-audit 2026-12-14 AA-2: `form-ok: ja!` freed a probe)."""
    why = e["fields"].get("form-ok", "").strip()
    return len(why) >= 20 and len(why.split()) >= 3


def form_proof(e, chk):
    """A form-only check on an entry whose delivery is behaviour, with no `form-ok: <why>` on the entry."""
    kinds = EXIT_KIND.findall(e["text"])
    if e["done"]:
        # a ticked entry claims the delivery: by its exit (own work, a PR, `done-already` = "tick it with the
        # evidence"), or with no exit line at all. An exit that hands it elsewhere (drop, a decision, another
        # side, later at a system) claims none.
        claims = not kinds or kinds[-1] in OWN_WORK | DONE_KINDS
    else:
        claims = bool(kinds) and kinds[-1] in OWN_WORK
    if not claims or NONE.match(chk) or DELIVERED.fullmatch(chk) or not form_only(chk):
        return False
    return not form_ok(e)


def form_report(root, ledgers):
    """Exit 1 while a ticked behaviour entry stands on a form-only check. Runs no check - it reads their form."""
    ticked, open_, declared = [], [], 0
    for rel in ledgers:
        try:
            text = (pathlib.Path(root) / rel).read_text(encoding="utf-8-sig")
        except OSError:
            print(f"ledger form-report: {rel} cannot be read - NOT counted")
            return 2
        for e in entries(text):
            chk = e["fields"].get("check", "")
            if not chk or NONE.match(chk) or not form_only(chk):
                continue
            if form_proof(e, chk):
                (ticked if e["done"] else open_).append(f"{rel}:{e['line']} {label(e, rel)} - check: {chk}")
            elif form_ok(e):
                declared += 1
    for row in ticked:
        print(f"  ticked  {row}")
    for row in open_:
        print(f"  open    {row}")
    print(f"ledger form-report: {len(ticked)} ticked entr(y/ies) that claim a delivery (exit ai-does-it, in-pr, "
          f"done-already, done, or none) and {len(open_)} open one(s) (exit ai-does-it, in-pr) stand on a word or "
          f"file probe alone; {declared} more declare `form-ok`; {len(ledgers)} ledger(s) read")
    return 1 if ticked else 0


def run_check(cmd, root, timeout, shell):
    """'pass' | 'fail' | 'timeout' | 'error'."""
    if not shell:
        return "error"
    # Windows: the --cached run is detached and has no console, so every check it starts would
    # get a NEW console — measured 2026-10-19 on a Windows brain: 4 checks 12.3 s with default
    # flags, 0.11 s with CREATE_NO_WINDOW (and presumably no window flashing per check).
    kw = {"creationflags": 0x08000000} if os.name == "nt" else {}
    try:
        r = subprocess.run([shell, "-c", cmd], cwd=root, timeout=timeout,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kw)
    except subprocess.TimeoutExpired:
        return "timeout"
    except OSError:
        return "error"
    return "pass" if r.returncode == 0 else "fail"


_PR_LIST = {}   # pin path -> {number: [shas]} read once per run, or None when the list could not be read


_DEADLINE = []   # the running reconcile's monotonic deadline, set in _reconcile


def pr_list(pin, timeout):
    """Head and merge commit of the pin repo's PRs, read with ONE call per run (the newest 1000, any state).

    Before, every PR an entry names was one `gh pr view` of about a second: measured 2026-11-30, 58 lookups in
    one brain's ledgers, out of the budget of the checks."""
    if pin not in _PR_LIST:
        # bounded by what is left of the run's budget (Windows review of #734, 2026-12-02: the list took 12.7 s and
        # could run ~10 s past budget_s); no time left = unreadable this run, never a wait past the budget
        left = (_DEADLINE[0] - time.monotonic()) if _DEADLINE else None
        cap = max(timeout * 3, 15) if left is None else min(max(timeout * 3, 15), left)
        if cap < 1:
            return None
        try:
            r = subprocess.run(["gh", "pr", "list", "--state", "all", "--limit", "1000", "--json",
                                "number,headRefOid,mergeCommit"], cwd=pin, capture_output=True, text=True,
                               encoding="utf-8", timeout=cap)
            rows = json.loads(r.stdout) if r.returncode == 0 else None
        except (OSError, subprocess.SubprocessError, ValueError):
            rows = None   # CHECK-OK: None = "list unreadable", pr_commits() then asks per PR as before
        _PR_LIST[pin] = None if not isinstance(rows, list) else {
            str(d.get("number")): [s for s in (d.get("headRefOid"), (d.get("mergeCommit") or {}).get("oid")) if s]
            for d in rows if isinstance(d, dict)}
    return _PR_LIST[pin]


def pr_commits(pin, n, timeout):
    """Head and merge commit of PR n of the pin repo, or None when unreadable.
    A PR in a merge train is closed, not merged: its head is in the pin, not a merge commit.
    The archive history before a repo cut reuses the numbers, so the subject line is no proof."""
    fake = os.environ.get("LEDGER_RECONCILE_PR_SHAS")   # fixtures: {"N": ["sha", ...]}
    if fake:
        try:
            return json.loads(pathlib.Path(fake).read_text(encoding="utf-8")).get(str(n))
        except (OSError, ValueError):
            return None
    listed = pr_list(pin, timeout)
    if listed is not None and str(n) in listed:
        return listed[str(n)] or None
    # not in the list (older than its 1000, or the list could not be read): ask for this one PR
    try:
        r = subprocess.run(["gh", "pr", "view", str(n), "--json", "headRefOid,mergeCommit"], cwd=pin,
                           capture_output=True, text=True, encoding="utf-8", timeout=timeout)
        d = json.loads(r.stdout) if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    if not d:
        return None
    return [s for s in (d.get("headRefOid"), (d.get("mergeCommit") or {}).get("oid")) if s]


def in_pin(pin, sha, timeout):
    try:
        return subprocess.run(["git", "-C", pin, "merge-base", "--is-ancestor", sha, "HEAD"],
                              capture_output=True, timeout=timeout).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


# The code a ledger title opens with: `- [x] **KS-110 (P1) ...`, `**FA22-03 ...`.
TITLE_CODE = re.compile(r"^\s*- \[[ xX]\]\s+\*\*([A-Z][A-Z0-9]*-[0-9]+)\b")
EXIT_DATE = re.compile(r"^\s*(?:[-*]\s+)?`?exit:\s*[\w-]+\s+(20\d\d-\d\d-\d\d)", re.M)
# An entry the operator parked ("passt jetzt mal so", taken up again on their word) is not DONE-OPEN while its
# check passes: the check measured the work so far, the operator chose to stop there. Measured 2026-11-25 on a
# Windows brain: two parked entries stood in every start report as "check green - tick it" since the park.
# A negative control said in the entry (2026-12-05, macOS instance: an entry carried "the check is red against the state
# before the work: <sha>" in prose, and only a changed check text lifted UNPROVEN). The field names the commit; the
# reader runs the check itself against that commit's tree - a control the entry only claims proves nothing.
NEG_CONTROL = re.compile(r"^\s*(?:[-*]\s+)?`?negative-control:\s*([0-9a-f]{7,40})\b", re.M)


def control_red(chk, root, sha, timeout, shell):
    """Run the check in a copy of `sha`'s tree (git archive into a temp dir: no worktree, no index touched). True when
    it is red there, False when green, None when the commit or its archive cannot be read."""
    import io
    import tarfile
    import tempfile
    try:
        r = subprocess.run(["git", "-C", str(root), "archive", "--format=tar", sha], capture_output=True,
                           timeout=timeout)
        if r.returncode != 0:
            return None
        with tempfile.TemporaryDirectory() as tmp:
            with tarfile.open(fileobj=io.BytesIO(r.stdout)) as t:
                if hasattr(tarfile, "data_filter"):
                    t.extractall(tmp, filter="data")
                else:
                    t.extractall(tmp)
            res = run_check(chk, tmp, timeout, shell)
    except (OSError, subprocess.SubprocessError, tarfile.TarError):  # CHECK-OK: None = the commit or archive cannot be read; the caller then leaves the entry unproven (the strict side), without naming it
        return None
    return {"fail": True, "pass": False}.get(res)


PARKED_EXIT = re.compile(r"^\s*(?:[-*]\s+)?`?exit:\s*parked\b", re.M)


def pin_date(pin, timeout):
    """Commit date of the pinned checkout (YYYY-MM-DD), or "" when unreadable."""
    try:
        return subprocess.run(["git", "-C", pin, "log", "-1", "--format=%cs", "HEAD"], capture_output=True,
                              text=True, timeout=timeout).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


class CoreMain:
    """The core's current main as a temporary worktree, made on first use, for checks that read the pin.

    A check names the pin by its path (`core/x`, `git -C core ...`); the same check is re-run with that path
    pointing at the worktree. The path is relative to the brain root and under .claude-state (the script's
    own state folder), so the rewritten command stays inside the closed grammar `permitted` reads.
    """

    def __init__(self, root, pin, timeout, ref="origin/main"):
        self.root, self.pin, self.timeout, self.ref = root, pin, timeout, ref
        self.rel = os.path.relpath(pin, root).replace(os.sep, "/") if pin else ""
        self.tree = None      # relative path of the worktree, once made
        self.tried = False
        self.ref_pat = (re.compile(r"(?<![\w./-])" + re.escape(self.rel) + r"(?=/)|(?<=-C )"
                                   + re.escape(self.rel) + r"(?=\s|$)") if self.rel and not self.rel.startswith("..")
                        else None)

    def reads_pin(self, cmd):
        return bool(self.ref_pat and self.ref_pat.search(cmd))

    def _git(self, *args, timeout=None):
        return subprocess.run(["git", "-C", self.pin, *args], capture_output=True, text=True,
                              timeout=timeout or self.timeout)

    def path(self):
        """The worktree's path relative to the root, or None when main cannot be read (then nothing is claimed)."""
        if self.tried:
            return self.tree
        self.tried = True
        self.sweep()
        rel = f".claude-state/ledger-reconcile-main-{os.getpid()}"
        try:
            # A failed fetch (offline) keeps the last fetched main: main only moves forward, so green there is
            # still merged. No such ref at all = no claim.
            self._git("fetch", "-q", "origin", self.ref.split("/", 1)[-1], timeout=max(self.timeout, 20))
            if self._git("rev-parse", "--verify", "-q", self.ref + "^{commit}").returncode != 0:
                return None
            # Main holds nothing the checkout lacks: green there is an older state, not merged work. Measured 2026-12-22 on
            # the macOS instance, core/ standing on the train: `! grep <sentence>` was red on core/ and green on main,
            # because the sentence had come with the train - the entry was reported "done in the core, tick it".
            if self._git("merge-base", "--is-ancestor", self.ref, "HEAD").returncode == 0:
                return None
            (pathlib.Path(self.root) / ".claude-state").mkdir(exist_ok=True)
            dest = str(pathlib.Path(self.root) / rel)
            if self._git("worktree", "add", "-q", "--detach", dest, self.ref,
                         timeout=max(self.timeout, 20)).returncode != 0:
                return None
        except (OSError, subprocess.SubprocessError):
            return None
        self.tree = rel
        return rel

    # A run's worktree older than this is a leftover whatever its pid says (the run budget is seconds).
    STALE_S = 600

    @staticmethod
    def _alive(pid):
        """False only when the pid is measurably gone. Windows: unknown (os.kill there terminates)."""
        if os.name == "nt":
            return None
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except OSError:
            return True
        return True

    def sweep(self):
        """Remove what an earlier run left: killed between path() and close() (a registered worktree), or a
        close() whose rmtree a held file stopped (a plain folder; review 2026-11-13, Windows instance).
        Stale = its pid is gone (POSIX) or it is older than STALE_S; this run's own and a live young one stay."""
        state = pathlib.Path(self.root) / ".claude-state"
        swept = False
        for d in state.glob("ledger-reconcile-main-*") if state.is_dir() else []:
            try:
                pid = int(d.name.rsplit("-", 1)[1])
                age = time.time() - d.stat().st_mtime
            except (ValueError, OSError):
                continue
            if pid == os.getpid() or not (self._alive(pid) is False or age > self.STALE_S):
                continue
            try:
                self._git("worktree", "remove", "--force", str(d), timeout=max(self.timeout, 20))
            except (OSError, subprocess.SubprocessError):
                pass
            shutil.rmtree(d, ignore_errors=True)
            swept = True
        if swept:
            try:
                self._git("worktree", "prune")
            except (OSError, subprocess.SubprocessError):
                pass

    def rewrite(self, cmd):
        tree = self.path()
        return self.ref_pat.sub(tree, cmd) if tree else None

    def close(self):
        if not self.tree:
            return
        dest = str(pathlib.Path(self.root) / self.tree)
        try:
            self._git("worktree", "remove", "--force", dest, timeout=max(self.timeout, 20))
        except (OSError, subprocess.SubprocessError):
            pass
        shutil.rmtree(dest, ignore_errors=True)
        # prune acts on the whole core checkout: it drops every entry whose folder is gone, not only this run's
        try:
            self._git("worktree", "prune")
        except (OSError, subprocess.SubprocessError):
            pass
        self.tree = None


def pin_met(e, pin, timeout, since="", ledger=""):
    """Every PR an open `check: none` entry names next to the word pin is in the pin: True.
    `since` = the pin's commit date: an entry whose newest exit is dated on or after it was looked at
    after the pin moved, and stays silent (macOS instance, 2026-11-02: entries already set to their
    real state were named again on every run)."""
    if e["done"] or not pin:
        return False
    exits = EXIT_DATE.findall(e["text"])
    if since and exits and max(exits) >= since:
        return False
    # Only the PRs written near the word count: measured 2026-11-02 on the macOS instance, the whole
    # entry's #N made a 25-PR collection entry and a suite's "Pin `x` folgt" read as conditions.
    t = e["text"]
    nums = sorted({n for m in PIN_WORD.finditer(t)
                   for n in core_refs(t[max(0, m.start() - PIN_NEAR):m.end() + PIN_NEAR], ledger)}, key=int)
    if not nums:
        return False
    for n in nums:
        shas = pr_commits(pin, n, timeout)
        if not shas or not any(in_pin(pin, s, timeout) for s in shas):
            return False
    return True


def label(e, path):
    # Some ledgers keep several fields on one line ("id: x · class: todo"): the id is its first word.
    ident = (e["fields"].get("id") or "").replace("`", " ").split()
    return ident[0] if ident else f"{path}:{e['line']}"


def reconcile(root, ledgers, since, timeout, shell, allowed=ALLOWED, budget=10.0, seen=None, pin=None, ran=None):
    """`seen`: {entry + check: result on the run that first saw that check}, updated in place.
    None = no memory (hand runs with --ledger); an empty dict on a brain's first run = baseline.
    `pin`: the pinned core checkout; open `check: none` entries waiting for its PRs are measured."""
    out = {"done_open": [], "regressed": [], "no_check": [], "broken": [], "missing": [],
           "refused": [], "not_run": [], "unproven": [], "pin_met": [], "parked": [], "multi_exit": [],
           "own_unchecked": [], "merged_main": [], "form_only": [], "delivered": [], "unsaid": [], "unreadable": []}
    main = CoreMain(root, pin, timeout)
    try:
        return _reconcile(out, main, root, ledgers, since, timeout, shell, allowed, budget, seen, pin, ran)
    finally:
        main.close()


NETWORK_PART = re.compile(r"(?:^|&&|\|\||\|)\s*!?\s*gh\s")
TICKED_REST_S = 24 * 3600   # a ticked entry's check runs once a day, an open one every start
NET_JOBS = 8   # network checks of one run that wait at the same time
NOT_RUN_STALE_S = 72 * 3600   # a check not reached is named once its last run is older (a full round took <= 60 h)
NAMED = "\x1fnamed"   # suffix of a `ran` key: the check's last result was reported (REGRESSED or no answer)


def is_network(cmd):
    """A check that asks GitHub (`gh ...` in any part): its time is the network's, not the check's."""
    return bool(NETWORK_PART.search(cmd))


def _reconcile(out, main, root, ledgers, since, timeout, shell, allowed, budget, seen, pin, ran=None):
    """Local checks first, then the ones that ask the network, several at a time.

    Measured 2026-11-30 on a macOS instance (audit of the checks): 237 local checks ran in 3.2 s together, while
    60 `gh` checks and 58 pin lookups (about 1.2 s each, one after the other, the first ledger carrying 45 of
    them) used up the 30 s budget - 105 checks were "not reached", most of them local ones standing behind.
    A local check never waits for the network now; the network checks run NET_JOBS at a time, and the pin
    lookups read the PR list once (pr_commits). The budget and "not reached is never done" hold as before."""
    pin_since = pin_date(pin, timeout) if pin else ""
    baseline = seen is not None and not seen
    now = time.time()

    def last_run(e, rel, chk):
        """When the check last ran, 0 = never. A value that is no number (a hand-edited record) or lies in the future
        (a clock that jumped back) counts as never run: it neither rests the check nor keeps it from being named."""
        v = ran.get(f"{label(e, rel)}\x1f{chk}", 0) if ran is not None else 0
        return v if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 < v <= now else 0

    def rests(e, rel, chk):
        # A TICKED entry's check only guards against a regression: it rests for TICKED_REST_S after its last run
        # (audit-audit 2026-12-14, AA-28: 96 % of the local time went to ticked entries); not counted as not run.
        # Only after a run that reported nothing: a check found red (REGRESSED) or without an answer runs again at the
        # next start, so the finding is named every start until it is fixed (review of #1085: it was named once and
        # then dropped from the brief and from `regressed` for 24 h).
        return (e["done"] and ran is not None and f"{label(e, rel)}\x1f{chk}{NAMED}" not in ran
                and now - last_run(e, rel, chk) < TICKED_REST_S)

    deadline = time.monotonic() + budget
    _DEADLINE[:] = [deadline]
    local, network, pins, lines = [], [], [], []
    for rel in ledgers:
        path = pathlib.Path(root) / rel
        try:
            text = path.read_text(encoding="utf-8")
        except OSError:
            out["missing"].append(rel)
            continue
        for e in entries(text):
            # ONE current exit per open entry (operator decision 2026-11-06, "Ja, Konvention + Lint + Migration"):
            # a new exit replaces the current one, the old line becomes `was-exit:`. Measured the same day: 84 of
            # 282 open entries carried 2-10 `exit:` lines and the readers disagreed on which one counts.
            if not e["done"] and len(MULTI_EXIT.findall(e["text"])) > 1:
                out["multi_exit"].append(label(e, rel))
            chk = e["fields"].get("check", "")
            if not chk:
                d = DATE.search(e["text"])
                if not e["done"] and since and d and d.group(1) >= since:
                    out["no_check"].append(label(e, rel))
                continue
            if NONE.match(chk):
                if not e["done"] and PARKED_CMD.search(chk):
                    out["parked"].append(label(e, rel))
                # Measured 2026-11-08 on the macOS instance: three open entries (own work or waiting on a core PR)
                # were shipped in the pin and still reported "open" for 8 sessions - their `check: none` could not see it.
                kinds = EXIT_KIND.findall(e["text"])
                if not e["done"] and kinds and kinds[-1] in OWN_WORK:
                    out["own_unchecked"].append(label(e, rel))
                pins.append((e, rel, text))
                continue
            d = DELIVERED.fullmatch(chk)
            if d:
                lines.append((e, rel, d.group(1) or ""))
                continue
            if not permitted(chk, allowed):
                out["refused"].append(label(e, rel))
                continue
            if not e["done"] and form_proof(e, chk):
                out["form_only"].append(label(e, rel))   # refused as proof of delivery, not run
                continue
            if rests(e, rel, chk):
                continue
            (network if is_network(chk) else local).append((e, rel, chk))

    def judge(e, rel, chk, res):
        # Red on the pin, but the check reads the pin: is the change merged on core main (2026-11-12)?
        on_main = False
        if res == "fail" and main.reads_pin(chk) and deadline - time.monotonic() >= timeout:
            alt = main.rewrite(chk)
            on_main = bool(alt) and permitted(alt, allowed) and run_check(alt, root, timeout, shell) == "pass"
        # Negative control (operator 2026-10-28): a check that is green the first time it is
        # seen on an open entry never showed it can be red — measured that day, two checks
        # grepped a word that stood in the file before the work, one waited for a format the
        # work never writes. Such an entry is UNPROVEN, not done, until its check is changed.
        key = f"{label(e, rel)}\x1f{chk}"
        first = None
        # A brain's first run records "baseline": checks written before this rule are not judged.
        if seen is not None and res in ("pass", "fail"):
            first = seen.setdefault(key, "baseline" if baseline else res)
        if res == "pass" and not e["done"] and first == "pass" and seen is not None:
            m = NEG_CONTROL.search(e["text"])
            if m and control_red(chk, root, m.group(1), timeout, shell):
                first = seen[key] = "fail"   # red at the named commit: proven, judged as seen red once
        if res in ("timeout", "error"):
            out["broken"].append(f"{label(e, rel)} ({res})")
            return True
        elif res == "pass" and not e["done"] and first == "pass":
            out["unproven"].append(label(e, rel))
            out.setdefault("unproven_at", []).append({"ledger": rel, "line": e["line"], "id": label(e, rel)})
        elif (res == "pass" or on_main) and not e["done"] and PARKED_EXIT.search(e["text"]):
            pass   # parked: neither DONE-OPEN nor MERGED-MAIN (both feed the "tick it" rows; review of #671)
        elif res == "pass" and not e["done"]:
            out["done_open"].append(label(e, rel))
            out.setdefault("done_open_at", []).append({"ledger": rel, "line": e["line"], "id": label(e, rel)})
        elif on_main and not e["done"]:
            # done in the core; open-items.py lists it with the DONE-OPEN rows ("check green - tick it")
            out["merged_main"].append(label(e, rel))
            out.setdefault("done_open_at", []).append({"ledger": rel, "line": e["line"], "id": label(e, rel),
                                                       "where": "core main, not pinned"})
        elif res == "fail" and e["done"] and not on_main and (EXIT_KIND.findall(e["text"]) or [""])[-1] not in UNDELIVERED:
            out["regressed"].append(label(e, rel))
            return True
        return False

    # ROLLING (2026-12-12, macOS instance, start finding seen on 18 days): the checks ran in ledger order every time, so
    # the budget always cut the same tail - 444 of 510 checks were never run. Measured that day: 510 checks took 145 s
    # one after the other (155 network 82.6 s, 6 slow local 49.5 s, 349 cheap local 12.9 s). `ran` holds when each
    # check last ran; the longest-unchecked go first, so every check comes round within a few starts and the budget
    # (the session start's wait) stays as it is. Without `ran` (an unregistered run) the order is the ledger's.
    if ran is not None:
        # Open entries first. A ticked check sorts with them, by the same age, once it is overdue (its last run
        # NOT_RUN_STALE_S old, or never) or its last result was reported - review of #1085: open checks alone above
        # the budget kept every ticked check from ever running, and a regression waited behind them.
        def last(j):
            t = last_run(*j)
            rest_group = (j[0]["done"] and now - t < NOT_RUN_STALE_S
                          and f"{label(j[0], j[1])}\x1f{j[2]}{NAMED}" not in ran)
            return (rest_group, t)
        local.sort(key=last)
        network.sort(key=last)

    # A check the budget did not reach is named only once it is OVERDUE (2026-12-15, macOS instance): with the rolling
    # order the cut is the design - every check comes round - yet the start named 227-339 "not reached" every time
    # (start finding on 21 days, "handled" 14 times). Measured that day: 521 of 522 checks had run within 24 h, the
    # oldest 60 h ago. Never run, or not for NOT_RUN_STALE_S, stays named; without a record (a hand run) every cut is.
    def not_reached(e, rel, chk):
        if ran is None or now - last_run(e, rel, chk) >= NOT_RUN_STALE_S:
            out["not_run"].append(label(e, rel))

    def stamp(e, rel, chk, named):
        if ran is not None:
            key = f"{label(e, rel)}\x1f{chk}"
            ran[key] = int(time.time())
            if named:
                ran[key + NAMED] = 1
            else:
                ran.pop(key + NAMED, None)

    # The network checks run NET_JOBS at a time WHILE the local ones run (2026-12-12: measured over six real runs with
    # the rolling order alone, the local queue used the whole budget every time and the network checks behind it never
    # came round - the record stopped at 355 of 510). Each starts only while its full timeout still fits the budget,
    # in the rolling order; the verdicts are judged after the local loop, one after the other - judge() writes `seen`
    # and may build the core-main worktree.
    from concurrent.futures import ThreadPoolExecutor
    def net_one(j):
        return run_check(j[2], root, timeout, shell) if deadline - time.monotonic() >= timeout else None
    pool = ThreadPoolExecutor(NET_JOBS)
    # The delivery lines: one question per repo for all entries, asked first, inside the budget (2026-12-22).
    said = Deliveries(root, pin)
    asked = pool.submit(said.read, sorted({repo for _, _, repo in lines}), min(max(timeout * 3, 15), budget)) if lines else None
    futures = [pool.submit(net_one, j) for j in network]

    for e, rel, chk in local:
        # A check starts only while its full timeout still fits the budget, so a check that
        # runs always gets its whole timeout — a slow one is "timeout", never cut short.
        if deadline - time.monotonic() < timeout:
            not_reached(e, rel, chk)
            continue
        stamp(e, rel, chk, judge(e, rel, chk, run_check(chk, root, timeout, shell)))
    pool.shutdown(wait=True)
    for (e, rel, chk), fut in zip(network, futures):
        res = fut.result()
        if res is None:
            not_reached(e, rel, chk)
            continue
        stamp(e, rel, chk, judge(e, rel, chk, res))
    if asked:
        asked.result()
    for e, rel, repo in lines:
        res = said.verdict(label(e, rel), repo, e["text"] if e["done"] else "")
        if res == "error":
            where = repo or "the pinned core"
            if where not in out["unreadable"]:
                out["unreadable"].append(where)
        elif res == "pass" and not e["done"] and not PARKED_EXIT.search(e["text"]):
            out["delivered"].append(label(e, rel))
            out.setdefault("done_open_at", []).append({"ledger": rel, "line": e["line"], "id": label(e, rel),
                                                       "where": "delivered, effect not measured"})
        elif res == "fail" and e["done"] and (EXIT_KIND.findall(e["text"]) or [""])[-1] not in UNDELIVERED:
            out["unsaid"].append(label(e, rel))
    for e, rel, text in pins:
        if deadline - time.monotonic() >= timeout and pin_met(e, pin, timeout, pin_since, text):
            out["pin_met"].append(label(e, rel))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
    ap.add_argument("--ledger", action="append", default=[])
    ap.add_argument("--since")
    ap.add_argument("--brief", action="store_true")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--shell", help="POSIX shell that runs the checks (native path)")
    ap.add_argument("--cached", action="store_true")
    ap.add_argument("--out", help=argparse.SUPPRESS)   # the background run's result file
    ap.add_argument("--ids", help="comma list: run only these entries' checks, print {id: pass|fail|refused|none} as JSON")
    ap.add_argument("--form-report", action="store_true",
                    help="count the entries whose delivery is behaviour and whose check is only a word or file probe; "
                         "exit 1 while a ticked one exists (runs no check)")
    a = ap.parse_args()
    # Absolute once, here: the --cached child runs with cwd=<root> AND gets --root, so a relative
    # root was resolved twice and the background run wrote nothing (Windows review, 2026-10-19).
    a.root = str(pathlib.Path(a.root).resolve())

    if a.cached:
        return cached(a)

    cfg = {}
    cfg_path = pathlib.Path(a.root) / ".claude" / "rules" / "ledgers.json"
    # Read with --ledger too: it narrows WHICH ledgers, never the brain's `allowed`, budget or ratchet. Measured
    # 2026-12-12 on the macOS instance: a hand run with --ledger skipped the file, judged by the core default
    # list and named four checks "refused" that the registered run allows.
    try:
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        if not a.ledger:
            if a.form_report:
                print("ledger form-report: no ledgers registered (.claude/rules/ledgers.json) - NOT counted")
                return 2
            if not a.brief:
                print("ledger-reconcile: no ledgers registered (.claude/rules/ledgers.json) - nothing checked")
            return 0
    ledgers = a.ledger or cfg.get("ledgers") or []
    since = a.since or cfg.get("ratchet_since")
    timeout = float(cfg.get("timeout_s") or 5)
    budget = float(cfg.get("budget_s") or 30)
    allowed = cfg.get("allowed") or ALLOWED
    shell = find_shell(a.shell)
    if a.form_report:
        return form_report(a.root, ledgers)
    if a.ids is not None:
        # One question to the operator names ledger ids (question-gate, 2026-10-31): their checks run NOW,
        # so a done item is reported instead of asked. Only the named ids; unknown ids are left out.
        want = {x for x in a.ids.split(",") if x}
        res = {}
        pin = pathlib.Path(a.root) / cfg.get("pin_repo", "core")
        said = Deliveries(a.root, str(pin) if (pin / ".git").exists() else None)

        def delivered(e, ident, repo):
            if repo not in said.prs:
                said.read([repo], timeout)
            return said.verdict(ident, repo, e["text"] if e["done"] else "")
        for rel in ledgers:
            try:
                text = (pathlib.Path(a.root) / rel).read_text(encoding="utf-8")
            except OSError:
                continue
            for e in entries(text):
                # An entry is named by its `id:` or by the code its title opens with (`**KS-110 (P1) ...**`):
                # measured 2026-11-18 on the macOS instance, a question named "KS-110, KS-106" - both ticked since
                # 2026-10-28 - and passed, because only lowercase slugs were looked up and only a green check counted.
                code = TITLE_CODE.match(e["text"])
                ident = label(e, rel)
                if ident not in want and code and code.group(1) in want:
                    ident = code.group(1)
                if ident not in want or ident in res:
                    continue
                chk = e["fields"].get("check", "")
                # ticked behind `check: none` = done by the ledger's word; a ticked entry WITH a check is judged by it
                # (Windows review 2026-11-18: five ticked entries with a failing check would have read as done)
                if e["done"] and (not chk or NONE.match(chk)):
                    res[ident] = "ticked"
                    continue
                d = DELIVERED.fullmatch(chk)
                res[ident] = ("none" if not chk or NONE.match(chk) else
                              delivered(e, label(e, rel), d.group(1) or "") if d else
                              "refused" if not permitted(chk, allowed) else
                              "form-only" if not e["done"] and form_proof(e, chk) else
                              run_check(chk, a.root, timeout, shell))
        sys.stdout.write(json.dumps(res, sort_keys=True) + "\n")
        return 0
    # The memory of first results lives beside the cached result; only a registered run keeps it.
    seen_path = pathlib.Path(a.root) / ".claude-state" / "ledger-reconcile-seen.json"
    seen = None
    ran_path = seen_path.with_name("ledger-reconcile-ran.json")   # when each check last ran (the rolling order)
    ran = None
    if not a.ledger:
        try:
            seen = json.loads(seen_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            seen = {}
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import json_file  # the one JSON reader; no record or an unreadable one = every check counts as never run
        ran = json_file.load(ran_path, missing={}, notes=[]) or {}
    pin = pathlib.Path(a.root) / cfg.get("pin_repo", "core")
    pin = str(pin) if (pin / ".git").exists() else None
    began = time.time()   # the ledgers are read now: a file edited while the checks run is newer than this result
    r = reconcile(a.root, ledgers, since, timeout, shell, allowed, budget, seen, pin, ran)
    if seen is not None:
        seen_path.parent.mkdir(exist_ok=True)
        for path, data in ((seen_path, seen), (ran_path, ran)):
            tmp = path.with_name(f"{path.name}.{os.getpid()}")
            with open(tmp, "w", encoding="utf-8", newline="\n") as f:
                json.dump(data, f, ensure_ascii=False, sort_keys=True)
            os.replace(tmp, path)
        # The DONE-OPEN entries machine-readably, with the run's time (audit-audit 2026-11-02, package D: entries
        # whose work shipped in a new pin stayed listed as open own work for up to 17 sessions, because the brief
        # above is prose only). open-items.py reads this file and lists such an entry as "check green - tick it",
        # never as open work, while the result is fresher than the ledger file. `regressed` (ticked, check
        # red) too: the weekly core check (scripts/core-check.py, C5) re-measures both directions from here.
        res_path = seen_path.with_name("ledger-reconcile.json")
        tmp = res_path.with_name(f"{res_path.name}.{os.getpid()}")
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            json.dump({"at": began, "done_open": r.get("done_open_at", []),
                       "unproven": r.get("unproven_at", []), "regressed": list(r.get("regressed", []))},
                      f, ensure_ascii=False, sort_keys=True)
        os.replace(tmp, res_path)
    r.pop("done_open_at", None)
    r.pop("unproven_at", None)
    lines = []

    def say(key, head, tail):
        items = r[key]
        if items:
            shown = ", ".join(items[:8]) + (f" (+{len(items) - 8} more)" if len(items) > 8 else "")
            lines.append(f"!! ledger: {len(items)} {head}: {shown} - {tail}")

    say("done_open", "entr(y/ies) done but still open (its check passes)",
        "tick it with the evidence, and name why the ledger missed it (copied from a report? fixed in passing?)"
        " - or, with work left, the check measures only a part: make it measure the exit")
    say("delivered", "open entr(y/ies) that merged work says it delivers (`Delivers: <id>`)",
        "the line says delivered, not that it works: look at the effect, then tick it with the evidence")
    say("unsaid", "ticked entr(y/ies) that no `Delivers:` line and no merged PR in the exit line vouches for",
        "nothing went back: put the trailer `Delivers: <id>[, <id>]` on this brain's next ledger commit (in its last block, no empty"
        " line between it and Co-Authored-By), or name the merged"
        " PR (`exit: done <date> - <core repo>#N`); not delivered after all = reopen it")
    say("unreadable", "repo(s) whose delivery lines could not be read",
        "not measurable this run - their `check: delivered` entries are neither open nor done by it")
    say("merged_main", "open entr(y/ies) merged in core main, not pinned (check red on the pin, green on main)",
        "done in the core: tick it with the evidence - the pin is a release question, nothing waits on it")
    say("unproven", "open entr(y/ies) whose check was green from its first run - negative control missing",
        "a check must be red while the work is missing: run it against the state before the work, sharpen it"
        " until it is, then it counts (a changed check is seen anew)")
    say("pin_met", "open `check: none` entr(y/ies) waiting for a pin whose named PRs are all in it",
        "condition met - measure the exit now: do the waiting work, or tick it with the evidence")
    say("parked", "open `check: none` entr(y/ies) that park a command as text - never run",
        "write it as the check, a command that exits 0 when done (`grep -q` instead of `grep -c ... = 1`,"
        " `test -s` for \"not empty\"), or keep `none` with a reason and no command")
    say("own_unchecked", "open entr(y/ies) whose exit is the AI's own work or a PR, with `check: none`",
        "its delivery is code or a merge - name what fails without it: a run (a fixture or probe the instance lists"
        " in `allowed`), `git -C core merge-base --is-ancestor <sha> HEAD` or `gh pr view <n> --json state | grep -q"
        " MERGED`; no PR yet: `check: delivered`, and its PR or commit says `Delivers: <id>`; a word probe (`grep -q`, `test -f`) is no proof of delivery. Else the entry stays reported open"
        " after it shipped")
    say("form_only", "open entr(y/ies) whose exit is the AI's own work or a PR and whose check is only a word or file"
        " probe - not run, no proof of delivery",
        "the word stays when the delivery breaks: name a run that fails without it (a fixture or probe in `allowed`),"
        " `git -C core merge-base --is-ancestor <sha> HEAD` or `gh pr view <n> --json state | grep -q MERGED`, or, with no PR yet,"
        " `check: delivered` (its PR or commit then says `Delivers: <id>`); where"
        " the text IS the delivery (a rule line, a document) say so on the entry: `form-ok: <why>`")
    say("regressed", "ticked entr(y/ies) whose check fails",
        "reopen it, or the check no longer measures the thing")
    say("broken", "check(s) that could not give an answer",
        "a check must be a fast, read-only command - fix it or write `check: none - <why>`"
        + ("" if shell else " (no POSIX shell found to run checks with)"))
    say("refused", "check(s) refused, not run (not on the read-only allow list, or writing)",
        "rewrite it with a reading command, or widen `allowed` in .claude/rules/ledgers.json on purpose")
    say("not_run", f"check(s) not reached within the {budget:g} s budget and not run for {NOT_RUN_STALE_S // 3600} h",
        "never counted as done - the rolling order no longer brings them round: make the checks faster, or raise `budget_s`")
    say("missing", "registered ledger file(s) not found", "fix .claude/rules/ledgers.json")
    say("multi_exit", "open entr(y/ies) with more than one current `exit:` line",
        "keep the newest as `exit:`, rename the older ones to `was-exit:` (skill backlog-catch-up, one exit per entry)")
    say("no_check", f"open entr(y/ies) since {since} without a `check:` line",
        "name the command that measures done, or `check: none — <why not machine-checkable>`")
    if not a.brief and not any(r.values()):
        lines.append(f"ledger-reconcile: {len(ledgers)} ledger(s) - every check agrees with its checkbox")
    text = "".join(l + "\n" for l in lines)
    if a.out:
        out = pathlib.Path(a.out)
        tmp = out.with_name(f"{out.name}.{os.getpid()}")   # two starts at once never share a file
        # open(newline=) and not Path.write_text(newline=): the latter is 3.10+ (os-traps OS-13)
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        os.replace(tmp, out)
        with open(out.with_name(out.stem + ".stamp"), "w", encoding="utf-8", newline="\n") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M") + "\n")
    else:
        sys.stdout.write(text)
    if a.strict and (r["done_open"] or r["delivered"] or r["merged_main"] or r["regressed"] or r["unsaid"]):
        return 1
    return 0


def commits_since(root, stamp):
    """Commits made after the stamp file was written. Measured 2026-10-28 on the macOS instance:
    three entries reported "done but still open" from a run at 22:23 had been ticked after it."""
    try:
        since = os.path.getmtime(stamp)
        out = subprocess.run(["git", "-C", str(root), "log", "-n", "200", "--format=%ct"],
                             capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return 0
    return sum(1 for t in out.split() if t.isdigit() and int(t) > since)


def cached(a):
    """Session start: the previous run's brief result, the next run started in the background."""
    state = pathlib.Path(a.root) / ".claude-state"
    out = state / "ledger-reconcile.brief"
    try:
        prev = out.read_text(encoding="utf-8")
    except OSError:
        prev = ""
    if prev.strip():
        try:
            when = (state / "ledger-reconcile.stamp").read_text(encoding="utf-8").strip()
        except OSError:
            when = "an earlier start"
        sys.stdout.write(prev)
        print(f"   (ledger reconcile: result of {when}; the next run is measuring in the background)")
        newer = commits_since(a.root, state / "ledger-reconcile.stamp")
        if newer:
            print(f"   ({newer} commit(s) since that result - an entry above may be ticked already; the background run re-measures)")
    try:
        state.mkdir(exist_ok=True)
    except OSError:
        return 0
    cmd = [sys.executable, str(pathlib.Path(__file__).resolve()), "--root", a.root,
           "--brief", "--out", str(out)]
    if a.shell:
        cmd += ["--shell", a.shell]
    for led in a.ledger:
        cmd += ["--ledger", led]
    if a.since:
        cmd += ["--since", a.since]
    kw = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL,
          "cwd": a.root}
    if os.name == "nt":
        # CREATE_NO_WINDOW, not DETACHED_PROCESS (OS-18): the run gets a console of its own with no
        # window, and every child it starts (bash, git, gh) inherits it. Detached without a console,
        # each child not flagged by hand got a NEW console - measured 2026-11-25 on a Windows brain: the
        # `gh pr view` and `git` calls opened 3 Windows Terminal windows per session start, taking focus.
        kw["creationflags"] = 0x08000000 | 0x00000200   # CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP
    else:
        kw["start_new_session"] = True
    try:
        subprocess.Popen(cmd, **kw)
    except OSError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
