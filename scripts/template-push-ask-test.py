#!/usr/bin/env python3
"""The settings template's main-push ask rules, against the commands they must and must not catch.

WHY (measured 2026-10-30 on the macOS instance): the old rules `git push * main*` asked on any later text
starting with "main" (a branch `maintenance-fix`, a comment), and missed `git push origin feat/x:main` (a push
of another branch onto main: no space before "main"). The new rules ask on `main` as a word or `:main`.
`*` is matched as "any characters", the way the permission globs read it.
Since 2026-12-08 the template carries no main-push text rule at all: the pre-push hook judges main by its refs
per repo (helpers/git-hooks/pre-push, behaviour in scripts/test-pre-push.sh); every case below is free, and the
last check asserts the hook still holds main.

    python3 scripts/template-push-ask-test.py   (exit 0 = all pass)
"""
import fnmatch
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ask = json.loads((ROOT / "templates" / "settings.json").read_text(encoding="utf-8"))["permissions"]["ask"]
pats = [m.group(1) for r in ask if (m := re.fullmatch(r"Bash\((.*)\)", r)) and "push" in r and "main" in r]

CASES = [
    # Since 2026-11-02 the `git -C <repo> push` forms have no text rule: a glob over the whole command also
    # matched commit messages; the pre-push hook judges their real target (scripts/test-pre-push.sh).
    ("git -C /r push origin main", False),
    ("git -C /r commit -m 'a push to main needs a stamp'", False),
    ("git push origin main", False),
    ("git push origin HEAD:main", False),
    ("git push origin feat/x:main", False),
    ("git -C /r push origin maintenance-fix", False),
    ("git -C /r push -u origin fix/main-loop", False),
    ("git -C /r push https://github.com/o/r.git fix/x:fix/x", False),
    # 2026-11-08 (macOS instance, operator: "Ja, verengen"): `* main *` asked on the word main inside a comment;
    # a push with flags after `main` is judged by its refs in helpers/git-hooks/pre-push instead.
    ("git push -q # this is the brain's own main push", False),
    ("git push origin main -u", False),
]
fail = 0
for cmd, want in CASES:
    got = any(fnmatch.fnmatchcase(cmd, p) for p in pats)
    print(("  ok  " if got == want else "  FAIL") + f" {'asks' if want else 'free'}: {cmd}")
    fail |= got != want
ps = [r for r in ask if r.startswith("PowerShell(") and "push" in r and "main" in r]
if sorted(r[len("PowerShell("):] for r in ps) != sorted(r[len("Bash("):] for r in ask if r.startswith("Bash(") and "push" in r and "main" in r):
    print("  FAIL PowerShell twins differ from the Bash rules")
    fail = 1
else:
    print("  ok   every Bash rule has its PowerShell twin")
hook = (ROOT / "helpers" / "git-hooks" / "pre-push").read_text(encoding="utf-8")
if re.search(r"refs/heads/main\|refs/heads/master\)", hook) and "not in main_ok" in hook:
    print("  ok   the pre-push hook still holds a push to main of an unlisted repo")
else:
    print("  FAIL the template leaves main to the pre-push hook, but the hook no longer holds it")
    fail = 1
print("template-push-ask: " + ("FAILED" if fail else "all pass"))
sys.exit(fail)
