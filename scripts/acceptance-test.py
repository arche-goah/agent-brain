#!/usr/bin/env python3
"""Fixture for scripts/acceptance.py: no acceptance, a thin field, a fresh-eyes point without an answer, a statement for
third parties without a source, a result changed afterwards and a record copied to another result must fail; a full
acceptance must pass; no record may land next to the result or name its path; `open` must refuse without acceptance
(exit 1, nothing opened)."""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = str(Path(__file__).resolve().parent / "acceptance.py")
d = tempfile.mkdtemp()
state = Path(d) / "state"
ENV = dict(os.environ, ACCEPTANCE_DIR=str(state))


def run(*a):
    return subprocess.run([sys.executable, SCRIPT, *a], capture_output=True, text=True, env=ENV).returncode


img = str(Path(d) / "render.png")
Path(img).write_bytes(b"png")
report = str(Path(d) / "fresh.txt")
Path(report).write_text("Fresh eyes:\n- a dimension label is visible\n- the spot is round", encoding="utf-8")
base = ["write", img, "--inventory", "i" * 30, "--facts", "f" * 30, "--fresh-eyes-report", report]
A1, A2 = ["--answer", "1: done: label removed"], ["--answer", "2: rejected: the lens throws a round spot"]
assert run("check", img) == 1, "no acceptance must fail"
assert run("open", img) == 1, "open without acceptance must refuse"
assert run("write", img, "--inventory", "x", "--facts", "f" * 30, "--fresh-eyes-report", report, *A1, *A2) == 1, \
    "thin field must fail"
assert run(*base, *A1) == 1, "a fresh-eyes point without an answer must fail (the 2026-12-04 incident)"
assert run(*base, *A1, *A2) == 0, "full must pass"
assert not list(Path(d).glob("*.acceptance.json")), "no record next to the result"
rec = next(state.glob("*.json"))
assert d not in rec.read_text(encoding="utf-8"), "the record must not carry the result's path"
claims = str(Path(d) / "claims.txt")
Path(claims).write_text("The house provides the moving heads ||\n", encoding="utf-8")
assert run(*base, *A1, *A2, "--claims", claims) == 1, "a statement without a source must fail"
Path(claims).write_text("Wall height 3.2 m || operator 2026-12-01\n", encoding="utf-8")
assert run(*base, *A1, *A2, "--claims", claims) == 0, "a sourced statement must pass"
other = str(Path(d) / "other.png")
Path(other).write_bytes(b"another image")
import hashlib
(state / (hashlib.sha256(b"another image").hexdigest() + ".json")).write_bytes(rec.read_bytes())
assert run("check", other) == 1, "a record copied to another result must fail"
Path(img).write_bytes(b"png2")
assert run("check", img) == 1, "a result changed after its acceptance must fail"
assert run("selftest") == 0
print("acceptance-test ok")
