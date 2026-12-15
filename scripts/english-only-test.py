#!/usr/bin/env python3
"""Fixture for english-only.py: an untracked text file is NAMED as not checked, never failed.

Both directions: without untracked files the output is the plain clean line (no note);
with an untracked .py the note names it and the exit stays 0; an untracked file whose
suffix the ratchet never reads stays unnamed. The script runs from a copy inside a
throwaway git repo, because it judges the repo it sits in.
"""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.stdout.reconfigure(encoding="utf-8", newline="\n")   # the smoke greps these lines
sys.stderr.reconfigure(encoding="utf-8")
fails = 0


def check(name, cond, detail=""):
    global fails
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  -- {detail}"))
    if not cond:
        fails += 1


def run(repo, *args):
    # The script prints an em dash; on Windows a redirected stdout uses the ANSI codepage
    # unless pinned (docs/os-traps.md OS-9), so the child is pinned to UTF-8 here.
    env = dict(os.environ, PYTHONIOENCODING="utf-8")
    env.pop("ENGLISH_ONLY_BASE", None)   # the host's CI setting must not reach the fixture
    p = subprocess.run([sys.executable, str(repo / "scripts" / "english-only.py"), *args],
                       capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)
    return p.returncode, p.stdout


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


tmp = Path(tempfile.mkdtemp())
try:
    repo = tmp / "repo"
    (repo / "scripts").mkdir(parents=True)
    shutil.copy(HERE / "english-only.py", repo / "scripts" / "english-only.py")
    (repo / "scripts" / "english-legacy.txt").write_text("", encoding="utf-8")
    (repo / "scripts" / "english-legacy-names.txt").write_text("", encoding="utf-8")
    (repo / "README.md").write_text("An English readme.\n", encoding="utf-8")
    git(repo, "init", "-q")
    git(repo, "add", "-A")

    rc, out = run(repo)
    check("clean tree: exit 0", rc == 0, out)
    check("clean tree: no note when nothing is untracked", "NOT checked" not in out, out)

    (repo / "scripts" / "new-tool.py").write_text("print('hello')\n", encoding="utf-8")
    (repo / "image.bin").write_bytes(b"\x00\x01")
    rc, out = run(repo)
    check("untracked .py: exit stays 0 (named, not failed)", rc == 0, out)
    check("untracked .py: the note names it", "scripts/new-tool.py" in out and "NOT checked" in out, out)
    check("untracked .bin: a suffix the ratchet never reads is not named", "image.bin" not in out, out)

    git(repo, "add", "-A")
    rc, out = run(repo)
    check("staged: the note is gone", "NOT checked" not in out, out)

    # Line ratchet (2026-10-25): a legacy file may not GAIN German. Measured on a suite PR that
    # added a German line to a baseline file and stayed green under the file-level rule.
    legacy = repo / "docs" / "legacy.md"
    legacy.parent.mkdir(parents=True, exist_ok=True)
    legacy.write_text("# Legacy\n\nDas ist fuer uns noch nicht uebersetzt.\n", encoding="utf-8")
    (repo / "scripts" / "english-legacy.txt").write_text("docs/legacy.md\n", encoding="utf-8")
    git(repo, "add", "-A")
    git(repo, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base")
    rc, out = run(repo, "--base", "HEAD")
    check("line ratchet: an unchanged legacy file is clean against its base", rc == 0, out)
    legacy.write_text(legacy.read_text(encoding="utf-8") + "Eine neue Zeile ueber das Geraet.\n", encoding="utf-8")
    git(repo, "add", "-A")
    rc, out = run(repo, "--base", "HEAD")
    check("line ratchet: a new German line in a legacy file fails against the base",
          rc == 1 and "NEW GERMAN LINES: docs/legacy.md (+1" in out, out)
    rc, out = run(repo)
    check("control: without a base the file-level rule alone holds (legacy file passes)", rc == 0, out)
    legacy.write_text("# Legacy\n\nAn English line first.\nDas ist fuer uns noch nicht uebersetzt.\n", encoding="utf-8")
    git(repo, "add", "-A")
    rc, out = run(repo, "--base", "HEAD")
    check("control: an English line added and a German line moved is not new German", rc == 0, out)
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# the quote exemption, both directions (ported with the rule from the grandma3 suite)
import importlib.util
spec = importlib.util.spec_from_file_location("english_only", HERE / "english-only.py")
eo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eo)
QUOTES = [
    ("quote with translation on the same line is exempt",
     '-- the operator: “das ist nicht gut” (translated: "that is not good")\n', False),
    ("quote with translation on the next comment line is exempt",
     '// decided: “kannst du ein Backup speichern?”\n// (translated: "can you save a backup?")\n', False),
    ("quote without its translation still counts", '-- the operator: “das ist nicht gut”\n', True),
    ("German outside the quote still counts", '-- “das ist gut” (translated: "that is good") und mehr\n', True),
    ("a quote in ASCII quotes is not the exempt form",
     '-- the operator: "das ist nicht gut" (translated: "that is not good")\n', True),
    ("a stray open quote does not exempt the lines after it",
     '-- stray open quote “here\n-- das ist nicht gut und mehr Deutsch hier\n-- the operator: “ok” (translated: "ok")\n', True),
    ("control: plain English stays clean", '-- the fade between colour and UV\n', False),
    # Windows review 2026-12-14: any or no text after "(translated:" exempted the quote.
    ("a German paragraph with a one-word fake translation still counts",
     '-- “Das ist für uns nicht gut, weil die Geräte über das Netz nicht erreichbar sind” (translated: x)\n', True),
    ("an empty translation still counts", '-- the operator: “das ist nicht gut” (translated:)\n', True),
    ("a German echo as translation still counts",
     '-- the operator: “das ist nicht gut” (translated: "das ist nicht gut")\n', True),
    ("control: a full English translation of the same paragraph is exempt",
     '-- “Das ist für uns nicht gut, weil die Geräte über das Netz nicht erreichbar sind” '
     '(translated: "that is not good for us, because the devices cannot be reached over the network")\n', False),
]
qtmp = Path(tempfile.mkdtemp())
try:
    # The core never opts in (AGENTS.md rule 7): loaded from the core tree the exemption is off.
    p = qtmp / "core.md"
    p.write_text('-- the operator: “das ist nicht gut” (translated: "that is not good")\n', encoding="utf-8")
    check("quote exemption: off in the core tree, a translated quote still counts",
          getattr(eo, "TRANSLATED_QUOTES", None) is False and eo.has_german(p) is True, f"opted in: {getattr(eo, 'TRANSLATED_QUOTES', None)}")
    eo.TRANSLATED_QUOTES = True   # the rule itself, as a repo that opted in reads it
    for i, (name, text, want) in enumerate(QUOTES):
        p = qtmp / f"q{i}.md"
        p.write_text(text, encoding="utf-8")
        check("quote exemption: " + name, eo.has_german(p) == want, f"want {want}")
    check("quote exemption: a new quote with translation is no new German line",
          eo.german_lines('“und so” (translated: "and so")\n') == [])
finally:
    shutil.rmtree(qtmp, ignore_errors=True)

# The opt-in, end to end: off by default, on with the repo's file, refused in a tree that carries core-contract.json.
tmp = Path(tempfile.mkdtemp())
try:
    repo = tmp / "suite"
    (repo / "scripts").mkdir(parents=True)
    shutil.copy(HERE / "english-only.py", repo / "scripts" / "english-only.py")
    (repo / "README.md").write_text('The operator: “das ist nicht gut” (translated: "that is not good")\n', encoding="utf-8")
    git(repo, "init", "-q")
    git(repo, "add", "-A")
    rc, out = run(repo)
    check("opt-in: without the repo's file a translated quote is German", rc == 1 and "NEW GERMAN: README.md" in out, out)
    (repo / "scripts" / "english-translated-quotes.txt").write_text(
        "the suite cites the operator's decisions word for word\n", encoding="utf-8")
    git(repo, "add", "-A")
    rc, out = run(repo)
    check("opt-in: with the repo's file the translated quote is exempt", rc == 0, out)
    (repo / "core-contract.json").write_text("{}\n", encoding="utf-8")
    git(repo, "add", "-A")
    rc, out = run(repo)
    check("opt-in: refused in the core tree, the file is a finding and the quote counts",
          rc == 1 and "QUOTE OPT-IN IN THE CORE" in out and "NEW GERMAN: README.md" in out, out)
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print("english-only: all checks passed" if not fails else f"english-only: {fails} check(s) FAILED")
sys.exit(1 if fails else 0)
