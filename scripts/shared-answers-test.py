#!/usr/bin/env python3
"""Fixture for scripts/shared_answers.py own_open_requests: which PRs an own open request names.

2026-12-08 (macOS instance): two open content-review requests in the core area named their PRs as `#862`, `PRs 862-867`,
`core 832` - only in the body or without a repo prefix - and open-items listed every one of them as our move. Cases: a
`<repo>#N` description (the old form), a `#N` in the body and a `PRs N-M` range in an area with a known repo, a bare
number (no mention), a request of another device, a closed request, and an area without a known repo.
Exit 0 = all pass; prints RESULT n/total.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import shared_answers  # noqa: E402

passed = total = 0


def ok(cond, what, got=""):
    global passed, total
    total += 1
    passed += 1 if cond else 0
    print(("  OK   " if cond else "  FAIL ") + what + ("" if cond else f" - got {got}"))


def note(root, area, name, front, body):
    d = root / area
    d.mkdir(parents=True, exist_ok=True)
    text = "---\nname: " + name + "\n" + "".join(f"{k}: {v}\n" for k, v in front.items()) + "---\n\n" + body + "\n"
    with open(d / (name + ".md"), "w", encoding="utf-8", newline="\n") as fh:   # write_text(newline=) is 3.10+ (OS-13)
        fh.write(text)


with tempfile.TemporaryDirectory() as t:
    root = Path(t)
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    os.environ["SHARED_MEMORY_SELF"] = "me-mac"
    base = {"von": "me-mac", "status": "open", "next": "peer-main", "date": "2026-12-08"}
    note(root, "core", "request-old-form", dict(base, description='"Check agent-brain#100 #101"'), "please")
    note(root, "core", "request-body-and-range", dict(base, description='"Content review: six core PRs (862-867)"'),
         "1. #862 fix one\n2. PRs 863-865 three more\n3. core 832 the train\nnot a PR: 580 real prompts")
    note(root, "core", "request-of-another", dict(base, von="peer-main", description='"Review #700"'), "#700")
    note(root, "core", "request-closed", dict(base, status="done", description='"Review #701"'), "#701")
    note(root, "grandma3", "request-other-area", dict(base, description='"Review #702"'), "#702")
    # The Windows review's five probes (2026-12-08): a horizontal rule in the body, a `#N` behind another repo's
    # name or behind "issue", a CRLF-written request, a range wider than 50.
    note(root, "core", "request-with-rule", base, "1. #900 first\n\n---\n\n2. #901 after a rule")
    note(root, "core", "request-other-repo", base,
         "measured on grandma3-suite #260, see arche-goah/show-tools#261 and issue #930, issues #931\n"
         "core PR #940\n- #941 a bullet")
    crlf = ("---\r\nname: request-crlf\r\n" + "".join(f"{k}: {v}\r\n" for k, v in base.items())
            + "---\r\n\r\n#910 crlf\r\n")
    with open(root / "core" / "request-crlf.md", "w", encoding="utf-8", newline="") as fh:
        fh.write(crlf)
    note(root, "core", "request-wide-range", base, "PRs 920-990")
    got = shared_answers.own_open_requests(str(root))
    ok("agent-brain#100" in got and "agent-brain#101" in got, "the old form `<repo>#N #M` in the description is read", got)
    ok("agent-brain#862" in got, "a `#N` in the body of a core request names that core PR", sorted(got))
    ok(all(f"agent-brain#{n}" in got for n in (863, 864, 865)), "a range `PRs N-M` names every PR in it", sorted(got))
    ok("agent-brain#832" in got, "`core N` names that core PR", sorted(got))
    ok("agent-brain#580" not in got, "a bare number is no mention", sorted(got))
    ok("agent-brain#700" not in got, "another device's request is not ours", sorted(got))
    ok("agent-brain#701" not in got, "a closed request names nothing", sorted(got))
    ok("agent-brain#702" not in got, "an area without a known repo maps no bare `#N` to the core", sorted(got))
    ok("agent-brain#900" in got and "agent-brain#901" in got, "a horizontal rule in the body keeps the text before it",
       sorted(got))
    ok("agent-brain#260" not in got and "agent-brain#261" not in got,
       "a `#N` behind another repo's name is not a core PR", sorted(got))
    ok("agent-brain#930" not in got and "agent-brain#931" not in got, "a `#N` behind `issue` is not a core PR",
       sorted(got))
    ok("agent-brain#940" in got and "agent-brain#941" in got, "the same request's own core PR is still named",
       sorted(got))
    ok("agent-brain#910" in got, "a CRLF-written request is read", sorted(got))
    ok("agent-brain#920" in got and "agent-brain#990" in got and "agent-brain#950" not in got,
       "a range wider than 50 names only its two ends", sorted(got))
    ok(got.get("agent-brain#862") == ("peer-main", "2026-12-08"), "the request's next and date ride along", got.get("agent-brain#862"))

print(f"RESULT {passed}/{total}")
print("shared-answers-test: all checks passed" if passed == total else "shared-answers-test: FAILURES")
sys.exit(0 if passed == total else 1)
