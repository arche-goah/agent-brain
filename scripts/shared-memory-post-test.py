#!/usr/bin/env python3
"""Fixture for scripts/shared-memory-post.py — both directions, sandbox only.
covers: scripts/shared-memory-post.py

Proves: a request becomes a file with its state written, the lint finds nothing in it and the
addressee's inbox lists it; a reply that names it (file stem or LOG id) settles it for the
inbox; every refusal writes nothing (unknown addressee, reply without --answers, an --answers
target that names nothing, SELF unset, a folder that is not an area).
Exit 0 = all pass.
"""
from __future__ import annotations

import atexit
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
POST = HERE / "shared-memory-post.py"
INBOX = HERE / "shared-memory-inbox.py"
sys.path.insert(0, str(HERE))
from importlib import import_module  # noqa: E402
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo

sml = import_module("shared-memory-lint")
STATE = import_module("shared-memory-parties").STATE_SINCE
fails = 0


def check(name: str, cond: bool, detail: str = "") -> None:
    global fails
    print(f"  {'ok  ' if cond else 'FAIL'}  {name}" + ("" if cond else f": {detail}"))
    fails += 0 if cond else 1


BRAIN = Path(tempfile.mkdtemp())  # the writing brain; by default without a core/ checkout
atexit.register(shutil.rmtree, BRAIN, True)
# Where the script's own checkout would be found, a folder that is none: the fixture runs from a
# clone of the core, and that clone's tag must not stand in for "the writing brain's core".
os.environ["DEVICE_STATUS_CORE"] = str(BRAIN)
ORIGIN_SINCE = getattr(sml, "ORIGIN_SINCE", "2026-10-29")
THIS_OS = {"darwin": "macos", "win32": "windows"}.get(sys.platform, "linux")


def post(repo: Path, *args: str, me: str = "kim-pc", brain: Path = BRAIN,
         date: str = STATE) -> subprocess.CompletedProcess:
    env = {**os.environ, "SHARED_MEMORY_SELF": me, "CLAUDE_PROJECT_DIR": str(brain)}
    return subprocess.run([sys.executable, str(POST), *args, "--repo", str(repo), "--date", date],
                          capture_output=True, text=True, encoding="utf-8", env=env)


def tagged_brain(root: Path, tag: str) -> Path:
    """A brain whose core/ is a git checkout of its own on `tag`."""
    core = root / "brain" / "core"
    core.mkdir(parents=True)
    (core / "f.txt").write_text("x", encoding="utf-8")
    for c in (["init", "-q"], ["add", "-A"], ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "c"],
              ["tag", tag]):
        subprocess.run(["git", "-C", str(core), *c], capture_output=True)
    return root / "brain"


def inbox(repo: Path, me: str) -> str:
    for c in (["add", "-A"], ["commit", "-qm", "x"]):
        subprocess.run(["git", "-C", str(repo), *c], capture_output=True)
    return subprocess.run([sys.executable, str(INBOX), "--open", "--repo", str(repo), "--to", "HEAD",
                           "--days", "100000", "--self", me],
                          capture_output=True, text=True, encoding="utf-8").stdout


def files(repo: Path) -> set[str]:
    return {p.relative_to(repo).as_posix() for p in repo.rglob("*.md") if ".git" not in p.parts}


def main() -> int:
    # Windows review of #727 (2026-12-02): a handover area's name never binds as a repo of its own.
    smp = import_module("shared-memory-post")
    got = smp.asked_prs(["Windows check of core #5 at its head."], "o/agent-brain", "core", "Windows check of core #5.")
    check("'core #5' in the core area binds to the default repo, not <owner>/core", got == [("o/agent-brain", "5")], str(got))
    got = smp.asked_prs(["Windows check of heavy-metal #5."], "o/agent-brain", "heavy-metal", "Windows check of heavy-metal #5.")
    check("control: a project area still binds to its own repo", got == [("o/heavy-metal", "5")], str(got))
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        for c in (["init", "-q"], ["config", "user.email", "t@t"], ["config", "user.name", "t"],
                  ["config", "core.autocrlf", "false"]):
            subprocess.run(["git", "-C", str(repo), *c], capture_output=True)
        (repo / "core").mkdir()
        (repo / "core" / "LOG.md").write_text(
            f"# Log\n\n## {STATE} · kim-pc — AN alex-mac: a question in the stream\nno file\n", encoding="utf-8")
        (repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-pc": {"os": "windows"}}},
            "alex": {"github": "a", "devices": {"alex-mac": {"os": "macos"}, "alex-win": {"os": "windows"}}},
            # sam handed core and AI mechanics to kim's AIs: a Windows fan-out from kim skips sam-win
            "sam": {"github": "s", "devices": {"sam-win": {"os": "windows"}}, "ai_handover": {"to": "kim"}}}}),
            encoding="utf-8")

        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Check core #42 on Windows",
                 "--body", "Run the fixture at the head.")
        req = repo / "core" / f"request-check-core-42-on-windows-{STATE}.md"
        # `--body <path>` posted the path as the whole text, three times on 2026-12-27
        said = Path(tempfile.mkdtemp(prefix="my dir ")) / "said.md"   # a folder with a space, common on Windows
        said.write_text("Text from the file.\n", encoding="utf-8")
        r2 = post(repo, "note", "--area", "core", "--to", "alex-mac", "--title", "A body that is a file", "--body", str(said))
        got2 = (repo / "core" / f"note-a-body-that-is-a-file-{STATE}.md")
        body2 = got2.read_text(encoding="utf-8") if got2.is_file() else ""
        check("--body with the path of a file posts its text", r2.returncode == 0 and "Text from the file." in body2
              and str(said) not in body2, r2.stdout + r2.stderr + body2)
        r2 = post(repo, "note", "--area", "core", "--to", "alex-mac", "--title", "A path without a file", "--body", str(repo / "gone.md"))
        check("... and an absolute path without a file is refused", r2.returncode != 0 and "--body-file" in r2.stderr
              and not (repo / "core" / f"note-a-path-without-a-file-{STATE}.md").exists(), r2.stdout + r2.stderr)
        r2 = post(repo, "note", "--area", "core", "--to", "alex-mac", "--title", "A POSIX path", "--body", "/tmp/gone-0/x.md")
        check("... a POSIX path without a file too, on Windows as well", r2.returncode != 0 and "--body-file" in r2.stderr, r2.stdout + r2.stderr)
        said.unlink()
        said.parent.rmdir()
        check("a request is written as a file", r.returncode == 0 and req.is_file(), r.stdout + r.stderr)
        text = req.read_text(encoding="utf-8") if req.is_file() else ""
        check("its state is written: status open, next = the Windows devices but the sender",
              "  status: open\n" in text and "  next: alex-win\n" in text, text)
        # Origin fields (operator order 2026-10-28): the writer's system and core version, so
        # activity per core version is readable from the entries. Measured: 1 of 1076 carried one.
        check("the entry carries the writing device's system (os:)", f"  os: {THIS_OS}\n" in text, text)
        check("a brain whose core is unreadable writes `core: unknown`, never omits it",
              "  core: unknown\n" in text, text)
        log = (repo / "core" / "LOG.md").read_text(encoding="utf-8")
        check("one LOG line points at the file",
              f"## {STATE} · kim-pc — AN os:windows (status: open): Check core #42 on Windows\ncore/{req.name}" in log, log)
        # The commit list names every path this run changed — entry, LOG and the generated index
        # pages — so a by-path commit cannot leave INDEX.md/OPEN.md behind (measured 2026-10-22:
        # three blocked `pull --ff-only` on one day from exactly that).
        listed = [l.strip() for l in r.stdout.splitlines() if l.startswith("  ")]
        check("the output lists the paths to commit: entry, LOG and the regenerated index pages",
              f"core/{req.name}" in listed and "core/LOG.md" in listed and "INDEX.md" in listed
              and "core/OPEN.md" in listed, r.stdout)
        check("the next line is one git add over exactly those paths",
              any(l.startswith("next: git -C ") and "core/OPEN.md" in l and "core/LOG.md" in l for l in r.stdout.splitlines()),
              r.stdout)
        found = sml.lint(repo)["findings"]
        bad = [i for k in ("frontmatter", "fields", "relations", "audience", "name_mismatch", "topic_mismatch")
               for i in found[k] if req.name in json.dumps(i) or "Check core #42" in json.dumps(i)]
        check("the lint finds nothing in what the tool wrote", not bad, json.dumps(bad))
        check("the addressee's inbox lists the request", req.stem in inbox(repo, "alex-win"))

        r = post(repo, "reply", "--area", "core", "--to", "kim-pc", "--title", "core 42 OK on Windows",
                 "--answers", req.stem, me="alex-win")
        check("a reply naming the file stem is written", r.returncode == 0, r.stdout + r.stderr)
        check("the reply settles the request for the inbox", req.stem not in inbox(repo, "alex-win"))

        lid = f"core/LOG@{STATE}#1"
        check("control: the LOG-only question is open with its id", lid in inbox(repo, "alex-mac"))
        r = post(repo, "reply", "--area", "core", "--to", "kim-pc", "--title", "answer to the stream question",
                 "--answers", lid, me="alex-mac")
        check("a reply may name a LOG id", r.returncode == 0, r.stdout + r.stderr)
        check("the reply settles the LOG request", lid not in inbox(repo, "alex-mac"))
        # Claims: taken before the work; settled for the others, open for the claimer until answered.
        r = post(repo, "request", "--area", "core", "--to", "alex-mac,alex-win", "--title", "Measure the pin list")
        req2 = f"request-measure-the-pin-list-{STATE}"
        r = post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "taking the pin list",
                 "--answers", req2, me="alex-win")
        check("a claim is written", r.returncode == 0, r.stdout + r.stderr)
        mine = inbox(repo, "alex-win")
        check("the claimer keeps it: 'claimed by you'", req2 in mine and "claimed by you" in mine, mine)
        check("the other addressee no longer sees it", req2 not in inbox(repo, "alex-mac"))
        r = post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "me too",
                 "--answers", req2, me="alex-mac")
        check("refused: a second claim on a claimed request", r.returncode == 2 and "already claimed" in r.stdout,
              r.stdout + r.stderr)
        (repo / "core" / "claim-crossed.md").write_text(
            f"---\nname: claim-crossed\ndescription: \"crossed\"\nmetadata:\n  type: project\n  von: alex-mac\n"
            f"  audience: kim-pc\n  topic: core\n  date: {STATE}\n  claims: {req2}\n---\n\nx\n", encoding="utf-8")
        check("two crossed claims show on the claimer's list", "ALSO claimed by alex-mac" in inbox(repo, "alex-win"))
        (repo / "core" / "claim-crossed.md").unlink()
        # A decline: off the list of the one who cannot, open for the others and for the asker.
        r = post(repo, "request", "--area", "core", "--to", "alex-mac,alex-win", "--title", "Open the print file")
        req3 = f"request-open-the-print-file-{STATE}"
        r = post(repo, "decline", "--area", "core", "--to", "kim-pc", "--title", "no access from here",
                 "--answers", req3, me="alex-win")
        check("a decline is written", r.returncode == 0, r.stdout + r.stderr)
        check("the decliner no longer sees it", req3 not in inbox(repo, "alex-win"))
        check("it stays open for the other addressee", req3 in inbox(repo, "alex-mac"))
        said = next((repo / "core").glob("decline-*.md")).read_text(encoding="utf-8")
        answers = import_module("shared_answers").answers
        check("a decline is no answer for the asker, a reply is",
              not answers(req3, Path("d.md"), said, "kim-pc")
              and answers(req3, Path("d.md"), said.replace("declines:", "answers:"), "kim-pc"))
        # The same decline with a block list, as a hand may write it (review of #1321).
        df = next((repo / "core").glob("decline-*.md"))
        block = said.replace(f"  declines: {req3}\n", f"  declines:\n    - request-of-another-day\n    - {req3}\n")
        df.write_text(block, encoding="utf-8")
        check("a decline as a block list: gone for the decliner, open for the other", block != said
              and req3 not in inbox(repo, "alex-win") and req3 in inbox(repo, "alex-mac"))
        check("... and no answer for the asker", not answers(req3, Path("d.md"), block, "kim-pc")
              and answers(req3, Path("d.md"), block.replace("declines:", "answers:"), "kim-pc"))
        r = post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "after a block list", "--answers", req3, me="alex-win")
        check("... and a claim beside it is refused", r.returncode == 2 and "decline-" in r.stdout, r.stdout + r.stderr)
        df.write_text(said, encoding="utf-8")
        rows = import_module("shared-memory-parties").relation_rows
        check("control: a block list ends at the next field", rows("---\n  claims:\n    - a\n  topics:\n    - b\n  answers: c, d")
              == [("claims", ", a"), ("answers", " c, d")], str(rows("---\n  claims:\n    - a\n  topics:\n    - b\n  answers: c, d")))
        # Claimed first, as the tool asks, then declined: the claim is gone for everyone (review of #1321).
        r = post(repo, "request", "--area", "core", "--to", "alex-mac,alex-win", "--title", "Open the second file")
        req4 = f"request-open-the-second-file-{STATE}"
        post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "taking the second file", "--answers", req4, me="alex-win")
        check("control: claimed, the other addressee does not see it", req4 not in inbox(repo, "alex-mac"))
        r = post(repo, "decline", "--area", "core", "--to", "kim-pc", "--title", "second file: no access at " + "ab12cd34" * 5,
                 "--answers", req4, me="alex-win")
        check("claim, then decline: written", r.returncode == 0, r.stdout + r.stderr)
        check("claim, then decline: the decliner is rid of it", req4 not in inbox(repo, "alex-win"))
        check("claim, then decline: the other addressee sees it again", req4 in inbox(repo, "alex-mac"))
        os.environ["SHARED_MEMORY_SELF"] = "alex-win"
        check("a decline is no look at the head it names", "ab12cd34" * 5 not in import_module("shared_answers").own_shared_shas(repo))
        os.environ.pop("SHARED_MEMORY_SELF")
        r = post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "then I take it", "--answers", req4, me="alex-mac")
        check("claim, then decline: the next one can take it", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "claim", "--area", "core", "--to", "kim-pc", "--title", "access came after all", "--answers", req3, me="alex-win")
        check("a claim beside the own decline is refused and names it", r.returncode == 2 and "decline-" in r.stdout, r.stdout + r.stderr)
        # A LOG request: the field settles it for the decliner only, and an id in the decline's title settles nothing.
        with (repo / "core" / "LOG.md").open("a", encoding="utf-8") as fh:
            fh.write(f"\n## {STATE} \u00b7 kim-pc \u2014 AN alex-mac, alex-win: can one of you open the slicer?\nPlease look.\n")
        lids = [i for i in re.findall(rf"core/LOG@{STATE}#\d+", inbox(repo, "alex-mac")) if i in inbox(repo, "alex-win")]
        check("control: the LOG question is open for both", len(lids) == 1, str(lids))
        r = post(repo, "decline", "--area", "core", "--to", "kim-pc", "--title", f"cannot do {lids[0]}", "--answers", lids[0], me="alex-win")
        check("a LOG id can be declined", r.returncode == 0, r.stdout + r.stderr)
        check("LOG id declined: gone for the decliner", lids[0] not in inbox(repo, "alex-win"))
        check("LOG id declined: open for the other addressee", lids[0] in inbox(repo, "alex-mac"))
        # The asker's side: once everyone who was to move declined, the PR is the asker's move again.
        r = post(repo, "request", "--area", "core", "--to", "alex-mac", "--title", "Look at agent-brain #77")
        req5 = f"request-look-at-agent-brain-77-{STATE}"
        os.environ["SHARED_MEMORY_SELF"] = "kim-pc"
        waits = lambda: "agent-brain#77" in import_module("shared_answers").own_open_requests(repo)
        check("control: the asked PR waits on the addressee", waits(), r.stdout + r.stderr)
        post(repo, "decline", "--area", "core", "--to", "kim-pc", "--title", "no such program", "--answers", req5, me="alex-mac")
        check("all who were asked declined: the PR waits on nobody else", not waits())
        r = post(repo, "request", "--area", "core", "--to", "alex-mac", "--title", "Look at agent-brain #78")
        f6 = repo / "core" / f"request-look-at-agent-brain-78-{STATE}.md"
        f6.write_text(f6.read_text(encoding="utf-8").replace("  next: alex-mac\n", "  next: alex-mac, old-box\n"), encoding="utf-8")
        waits78 = lambda: "agent-brain#78" in import_module("shared_answers").own_open_requests(repo)
        check("control: a retired id beside the addressee, the PR waits", waits78() and "old-box" in f6.read_text(encoding="utf-8"))
        post(repo, "decline", "--area", "core", "--to", "kim-pc", "--title", "not here either", "--answers", f6.stem, me="alex-mac")
        pj = repo / "parties.json"
        kept = pj.read_text(encoding="utf-8")
        check("control: a name parties.json does not know keeps the request waiting", waits78())
        parties = json.loads(kept)
        parties["people"]["kim"]["legacy_ids"] = ["old-box"]
        parties["people"]["odd"] = None   # an entry of another shape breaks no reader
        pj.write_text(json.dumps(parties), encoding="utf-8")
        check("a retired id in `next` keeps nobody waiting", not waits78())
        pj.write_text(kept, encoding="utf-8")
        os.environ.pop("SHARED_MEMORY_SELF")
        gone = repo / "core" / "decline-gone.md"
        gone.write_text(said.replace(req3, "request-that-never-was"), encoding="utf-8")
        check("the lint names a decline of nothing", "request-that-never-was" in json.dumps(sml.lint(repo)["findings"]["relations"]))
        gone.unlink()
        r = post(repo, "reply", "--area", "core", "--to", "kim-pc", "--title", "pin list measured",
                 "--answers", req2, me="alex-win")
        check("the claimer's answer settles it for the claimer too", req2 not in inbox(repo, "alex-win"))

        ids = import_module("shared-memory-parties").log_ids_in(
            (repo / "core" / "LOG.md").read_text(encoding="utf-8"), "core")
        check("several senders on one day: every LOG id is unique", len(ids) == len(set(ids)) > 3, str(ids))

        before = files(repo)
        log_before = (repo / "core" / "LOG.md").read_text(encoding="utf-8")
        cases = [
            ("unknown addressee", post(repo, "request", "--area", "core", "--to", "nobody-box", "--title", "x")),
            ("reply without --answers", post(repo, "reply", "--area", "core", "--to", "kim-pc", "--title", "y")),
            ("--answers naming nothing", post(repo, "reply", "--area", "core", "--to", "kim-pc", "--title", "z",
                                              "--answers", "core/LOG@2026-01-01#7")),
            ("SELF unset", post(repo, "request", "--area", "core", "--to", "kim-pc", "--title", "w", me="")),
            ("a folder that is not an area", post(repo, "note", "--area", "nowhere", "--to", "kim-pc", "--title", "v")),
            # 2026-10-28: a Windows check sent to one device never reached the other Windows instances
            ("a Windows check addressed to one device",
             post(repo, "request", "--area", "core", "--to", "alex-win", "--title", "u",
                  "--body", "Please counter-check #7 on Windows at the head.", "--check-on", "windows", me="alex-mac")),
            # 2026-12-10: the check is declared - a declared Windows check to a macOS-only party is misaddressed
            ("a declared Windows check addressed to a macOS-only device",
             post(repo, "request", "--area", "core", "--to", "alex-mac", "--title", "u2",
                  "--body", "Please run the fixtures at the head of #7.", "--check-on", "windows")),
            ("--check-on on a note (a note asks nothing)",
             post(repo, "note", "--area", "core", "--to", "os:windows", "--title", "u3", "--check-on", "windows")),
            ("--check-on naming no OS",
             post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "u4", "--check-on", "amiga")),
            # 2026-10-29: a core check went by name to a party that handed core mechanics to the sender's side
            ("a core request to a party that handed core mechanics over",
             post(repo, "request", "--area", "core", "--to", "sam-win", "--title", "t")),
            ("the same by person", post(repo, "request", "--area", "core", "--to", "person:sam", "--title", "s")),
            # 2026-11-03: 17 LOG lines over the entry cap since 2026-10-31, every one written by this tool
            # 2026-11-18: written here, refused by the lint's reader at the pre-commit (check 9)
            ("a Windows run the lint reads, to one Windows device",
             post(repo, "request", "--area", "core", "--to", "alex-win", "--title",
                  "Replay: your Windows run at the next train head", "--body", "Please post the exit code.")),
            # the same for a reply (2026-11-18: "the Windows check of #34 goes to ..." to one Windows device, refused at pre-commit)
            ("a reply the lint reads as a Windows check, to one Windows device",
             post(repo, "reply", "--area", "core", "--to", "alex-win", "--title",
                  "Re: your Windows run at the next train head", "--body", "Please post the exit code.",
                  "--answers", f"request-check-core-42-on-windows-{STATE}")),
            ("a LOG line over the entry cap",
             post(repo, "note", "--area", "core", "--to", "kim-pc", "--title", "long title " * 30,
                  date=sml.LOG_CAP_SINCE)),
        ]
        for name, r in cases:
            check(f"refused: {name}", r.returncode == 2 and "REFUSED" in r.stdout, r.stdout + r.stderr)
        check("a refusal writes nothing",
              files(repo) == before and (repo / "core" / "LOG.md").read_text(encoding="utf-8") == log_before)
        # A request to one machine needs a reason that is more than its OS, and evidence a reader can open
        # (operator 2026-11-03; measured the same day: five requests carried "the Windows instance is the machine
        # that does it", the last two went to a Windows device that was not running).
        one_args = ("request", "--area", "core", "--to", "alex-win", "--title", "One machine check",
                    "--body", "Please counter-check on Windows: only this box has the device.")
        for name, extra, word in [
            ("a reason without evidence", ("--one-machine", "the USB device sits at this box"), "one-machine-evidence"),
            ("a reason that only names the OS", ("--one-machine", "the Windows instance is the machine that does it",
                                                 "--one-machine-evidence", "https://example.org/x"), "names only the OS"),
            ("an OS-check reason", ("--one-machine", "a Windows check at the PR head; the proposal came from here",
                                    "--one-machine-evidence", "https://example.org/x"), "names only the OS"),
            ("evidence nobody can open", ("--one-machine", "the USB device sits at this box",
                                          "--one-machine-evidence", "trust me"), "no evidence a reader can open"),
        ]:
            r = post(repo, *one_args, *extra, me="alex-mac")
            check(f"refused: one machine, {name}", r.returncode == 2 and word in r.stdout, r.stdout + r.stderr)
        r = post(repo, *one_args, "--one-machine", "the USB device sits at this box",
                 "--one-machine-evidence", "https://example.org/devices/usb-box", me="alex-mac")
        one = repo / "core" / f"request-one-machine-check-{STATE}.md"
        check("a check for exactly one machine passes with --one-machine, and the reason is written",
              r.returncode == 0 and one.is_file() and 'one-machine: "the USB device' in one.read_text(encoding="utf-8"),
              r.stdout + r.stderr)
        # 2026-11-25: the post tool took a dated quote the lint then called "without evidence" - the value went out
        # unquoted and the lint's reader cut a quote off. What the post accepts, the lint accepts.
        for n, ev in [("colon", 'Alex 2026-11-25: "keep the desk on this box"'),
                      ("lead", '"keep the desk on this box" (Alex, 2026-11-25)')]:
            r = post(repo, "request", "--area", "core", "--to", "alex-win", "--title", f"One machine quote {n}",
                     "--body", "Please counter-check on Windows: only this box has the device.",
                     "--one-machine", "the USB device sits at this box", "--one-machine-evidence", ev, me="alex-mac")
            p = repo / "core" / f"request-one-machine-quote-{n}-{STATE}.md"
            meta = (sml.frontmatter(p.read_text(encoding="utf-8")) or {}).get("metadata", {}) if p.is_file() else {}
            f = {"audience": []}
            sml.one_machine_findings(f, p.name, str(meta.get("one-machine")), str(meta.get("one-machine-evidence") or ""))
            check(f"a dated quote the post accepts ({n} form) passes the lint, read back unchanged",
                  r.returncode == 0 and not f["audience"] and meta.get("one-machine-evidence") == ev,
                  f"{r.stdout}{r.stderr} meta={meta} findings={f['audience']}")
        # Windows review of #694 (2026-11-26): ONE definition of the evidence forms. A file the post accepts the
        # lint accepts; an existing file whose path the lint cannot take (a space) is refused at the post, saying why.
        (repo / "core" / "evidence-note.md").write_text("x\n", encoding="utf-8")
        (repo / "core" / "evidence note.md").write_text("x\n", encoding="utf-8")
        for n, ev, want in [("plain path", "core/evidence-note.md:3", 0), ("path with a space", "core/evidence note.md", 1)]:
            r = post(repo, "request", "--area", "core", "--to", "alex-win", "--title", f"One machine file {n}",
                     "--body", "Please counter-check on Windows: only this box has the device.",
                     "--one-machine", "the USB device sits at this box", "--one-machine-evidence", ev, me="alex-mac")
            slug = n.replace(" ", "-")
            p = repo / "core" / f"request-one-machine-file-{slug}-{STATE}.md"
            meta = (sml.frontmatter(p.read_text(encoding="utf-8")) or {}).get("metadata", {}) if p.is_file() else {}
            f = {"audience": []}
            sml.one_machine_findings(f, n, "the USB device sits at this box", ev)
            if want == 0:
                check("an existing file path the post accepts passes the lint, read back unchanged",
                      r.returncode == 0 and not f["audience"] and meta.get("one-machine-evidence") == ev,
                      f"{r.stdout}{r.stderr} findings={f['audience']}")
            else:
                check("an existing file whose path the lint refuses is refused at the post, naming the space",
                      r.returncode != 0 and "space" in (r.stdout + r.stderr) and f["audience"] and not p.exists(),
                      f"{r.stdout}{r.stderr} findings={f['audience']}")
        check("Windows path forms are path evidence for both (drive with backslash or slash, :line)",
              all(sml.evidence_kind(e) == "path" for e in
                  ("C:\\Tools\\proof-é.md", "C:/Tools/proof.md:3", "core/evidence-note.md")),
              str([sml.evidence_kind(e) for e in ("C:\\Tools\\proof-é.md", "C:/Tools/proof.md:3")]))
        # Windows review of #694 (2026-11-28): a Windows 8.3 short path (`C:\Users\ABCDEF~1\...`, the form %TEMP%
        # takes under a profile name with a space) is path evidence; a refused path names ITS character, not "a space".
        check("an 8.3 short path with ~ is path evidence for both",
              sml.evidence_kind("C:\\Users\\ABCDEF~1\\AppData\\ev.md") == "path",
              sml.evidence_kind("C:\\Users\\ABCDEF~1\\AppData\\ev.md"))
        (repo / "core" / "EVIDEN~1.md").write_text("x\n", encoding="utf-8")
        (repo / "core" / "evidence(1).md").write_text("x\n", encoding="utf-8")
        r = post(repo, "request", "--area", "core", "--to", "alex-win", "--title", "One machine file short",
                 "--body", "Please counter-check on Windows: only this box has the device.",
                 "--one-machine", "the USB device sits at this box", "--one-machine-evidence", "core/EVIDEN~1.md",
                 me="alex-mac")
        check("an existing file given by its 8.3 short path is written", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "alex-win", "--title", "One machine file paren",
                 "--body", "Please counter-check on Windows: only this box has the device.",
                 "--one-machine", "the USB device sits at this box", "--one-machine-evidence", "core/evidence(1).md",
                 me="alex-mac")
        out = r.stdout + r.stderr
        check("a refused existing path names the character the lint does not take, not a space",
              r.returncode != 0 and '"("' in out and "space" not in out, out)
        # A raw CR (a pasted Windows line) never reaches the file: dropped at the ends, refused inside, and the
        # quoting escapes control characters that the lint's reader resolves.
        r = post(repo, "request", "--area", "core", "--to", "alex-win", "--title", "One machine trailing cr",
                 "--body", "Please counter-check on Windows: only this box has the device.",
                 "--one-machine", "the USB device sits at this box",
                 "--one-machine-evidence", 'Alex 2026-11-25: "keep the desk on this box"\r', me="alex-mac")
        p = repo / "core" / f"request-one-machine-trailing-cr-{STATE}.md"
        raw = p.read_bytes() if p.is_file() else b""
        meta = (sml.frontmatter(raw.decode("utf-8")) or {}).get("metadata", {}) if raw else {}
        check("a trailing CR is dropped: no raw CR in the file, the value reads back whole",
              r.returncode == 0 and b"\r" not in raw
              and meta.get("one-machine-evidence") == 'Alex 2026-11-25: "keep the desk on this box"',
              f"{r.stdout}{r.stderr} meta={meta}")
        r = post(repo, "note", "--area", "core", "--to", "alex-win", "--title", "two\rlines", "--body", "x",
                 me="alex-mac")
        check("a line break inside a one-line field is refused", r.returncode != 0 and "one line" in r.stdout + r.stderr,
              r.stdout + r.stderr)
        check("the lint's reader resolves the escapes the post writes (\\r \\n \\t, and \\\\n stays a backslash-n)",
              sml.unquote('"a\\rb\\nc\\td\\\\n\\"e"') == 'a\rb\nc\td\\n"e', repr(sml.unquote('"a\\rb\\nc\\td\\\\n\\"e"')))
        check("the LOG line carries the one-machine reason too (the lint reads it there)",
              f"core/request-one-machine-check-{STATE}.md · one-machine: the USB device sits at this box"
              in (repo / "core" / "LOG.md").read_text(encoding="utf-8"))
        # 2026-12-10, measured twice: a promise and a description were refused as check requests (word guessing)
        for kind, title, sent, to, me_ in (
                ("note", "Delta checks follow", "I re-check each delta on macOS when it lands.", "alex-win", "alex-mac"),
                ("request", "Delta checks follow r", "I re-check each delta on macOS when it lands.", "alex-win", "alex-mac"),
                ("note", "Base check by CI", "every merge into train/next starts the full push matrix there (ubuntu, "
                 "macOS, Windows) - that run is the check at the new base.", "alex-mac", "kim-pc"),
                ("request", "Base check by CI r", "every merge into train/next starts the full push matrix there (ubuntu, "
                 "macOS, Windows) - that run is the check at the new base.", "alex-mac", "kim-pc")):
            # the misaddressed rule judged by words is gone; a request to ONE Windows device is still read by the
            # stricter one-device writer of the review of #727 (body included), which these cases do not touch
            r = post(repo, kind, "--area", "core", "--to", to, "--title", title, "--body", sent, me=me_)
            check(f"measured 2026-12-10: '{sent[:40]}...' posts as a {kind} without --check-on", r.returncode == 0,
                  r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Declared check on Windows",
                 "--body", "Run the fixtures at main.", "--check-on", "windows", me="alex-mac")
        dc = repo / "core" / f"request-declared-check-on-windows-{STATE}.md"
        check("a declared check request is written with its check-on field",
              r.returncode == 0 and dc.is_file() and "  check-on: windows\n" in dc.read_text(encoding="utf-8"),
              r.stdout + r.stderr)
        r = post(repo, "note", "--area", "core", "--to", "alex-win", "--title", "Windows box moved",
                 "--body", "The Windows box now stands in room 2.", me="alex-mac")
        check("control: a note that only names Windows (no check asked) passes", r.returncode == 0, r.stdout + r.stderr)
        # Windows review of #940: an undeclared request that reads like a check says so; separators only are refused
        r = post(repo, "request", "--area", "core", "--to", "alex-mac", "--title", "macOS check please",
                 "--body", "Please check #7 on macOS at the head.", me="kim-pc")
        check("an undeclared request that reads like a macOS check is written and says no check was asked",
              r.returncode == 0 and "declares no check" in r.stdout and "--check-on macos" in r.stdout, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "alex-mac", "--title", "Room booking",
                 "--body", "Please book room 2 for Friday.", me="kim-pc")
        check("control: a request without a check sentence prints no such note",
              r.returncode == 0 and "declares no check" not in r.stdout, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Separators only",
                 "--body", "Run the fixtures at main.", "--check-on", ",", me="alex-mac")
        check("--check-on of separators only is refused", r.returncode != 0 and "names no OS" in (r.stdout + r.stderr),
              r.stdout + r.stderr)
        # 2026-11-06: a reply reporting the sender's own check was read as a misaddressed request
        r = post(repo, "reply", "--area", "core", "--to", "alex-mac", "--title", "Windows OK, train check follows",
                 "--answers", req.stem, "--body", "OK on Windows. I run the Windows hand check at the train head.",
                 me="alex-win")
        check("control: a reply that reports a Windows check to the macOS sender passes", r.returncode == 0,
              r.stdout + r.stderr)
        # 2026-11-29 (macOS instance), three false holds: a reply that only NAMED an entry id holding "windows" (held
        # twice), and a design question that named Windows in one sentence while "check" / "run" stood in others.
        wid = f"note-windows-train-9-reviewed-at-abc1234-def5678-nex-{STATE}"
        for kind, title, body, want, label in (
            ("reply", "train 9: B1 and B2 being fixed now",
             f"Re {wid}: thanks. Please finish your review as running, then check only the fix delta at the new head.",
             0, "a reply naming an entry id with 'windows' in it is no Windows check"),
            ("reply", "train 9: fix delta named",
             f"Answers {wid}; please check only the fix delta at the new head.",
             0, "the id and the check word in one sentence: the id is still no Windows"),
            ("request", "design feedback: generic robust-check carrier",
             "Is a full mutation run cheap enough for every train? Anything on Windows (path, shell) that would make "
             "the probe report false greens? Same form as last time, as a reply here.",
             0, "a design question naming Windows only inside a question is no Windows check"),
            ("request", "Two questions for the Windows box",
             "Does bash scripts/test-x.sh pass at head abc1234? Does a path with a space survive?",
             2, "plain questions with a check word under a title naming Windows ask the run (review of #727, 2026-12-02)"),
            ("request", "Windows check at the new head",
             f"Re {wid}: please run the fixture at the new head abc1234.",
             2, "NEGATIVE: a real Windows check request to one device is still refused (id named next to it)"),
            ("request", "train 9 follow-up",
             "Could you run the Windows check at head abc1234?",
             2, "NEGATIVE: a question in request form ('could you') asking a Windows check is still refused"),
            # replay 2026-11-29: requests whose Windows and check word stand in different sentences (632/633, 608)
            ("request", "Content review: #632 and #633",
             "Hooks end without process.exit.\n**What only Windows can answer:**\n1. Do the 37 fixtures pass with "
             "your Node?\n2. The hang count of the content-review gate on a large transcript, if you can measure it.",
             2, "NEGATIVE: a request listing its Windows questions under a lead-in line is still refused"),
            ("request", "Review core 608",
             "Please review it and post the structured Windows OK. Run it in a linked worktree too.",
             2, "NEGATIVE: a request asking to post the Windows OK is still refused"),
            ("reply", "608 reviewed",
             "Please review it and post the structured Windows OK. Run it in a linked worktree too.",
             2, "NEGATIVE: the same demand inside a reply is still refused (the 2026-10-28 class)"),
            # 2026-12-15 (a Windows instance): the "test" in a script's name, next to its result, was the only check word
            ("reply", "both answers taken",
             "Measured on Windows: test-public-text-guard 156/156, test-pre-push green; merge-tree clean against "
             "train/next.", 0, "a reply reporting its own Windows results by script name is no Windows check"),
            ("reply", "both answers taken, second half",
             "On Windows `scripts/test-pre-push.sh`: 12/12, scripts/suite-check-test.py ok.",
             0, "the same with a path, a code span and a colon"),
            ("reply", "both answers taken", "For Windows at head abc1234: bash scripts/test-pre-push.sh",
             2, "NEGATIVE: a script name without a result is still an ask"),
            ("reply", "both answers taken", "On macOS test-pre-push 12/12. Please run it on Windows too.",
             2, "NEGATIVE: an ask next to a reported result is still refused"),
        ):
            extra = ("--answers", req.stem) if kind == "reply" else ()
            r = post(repo, kind, "--area", "core", "--to", "alex-win", "--title", title, "--body", body, *extra,
                     me="alex-mac")
            check(f"Windows mention: {label}", r.returncode == want and (want == 0 or "REFUSED" in r.stdout),
                  r.stdout + r.stderr)
        r = post(repo, "note", "--area", "core", "--to", "sam-win", "--title", "Core 2.1 is out")
        check("control: a note to the handing-over party passes", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "sam-win", "--title", "Confirm the USB prompt",
                 "--body", "handover-keeps: a dialog only the person at that box can confirm")
        check("control: a request the handover keeps passes with handover-keeps", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Run lint at head", me="alex-mac")
        nxt = (repo / "core" / f"request-run-lint-at-head-{STATE}.md").read_text(encoding="utf-8")
        check("control: from a sender the handover does not name, the fan-out still reaches sam-win",
              "sam-win" in nxt and "kim-pc" in nxt, nxt)

        # An OS check request waits for green CI at the PR's head (2026-10-31: 50 Windows runs, 28 thrown away).
        ghb = Path(tempfile.mkdtemp())
        stub = ghb / "gh-stub.py"
        stub.write_text(
            "import json, os, sys\n"
            "if sys.argv[1:3] == ['pr', 'list'] and 'train/listfail' in sys.argv:\n"
            "    print('could not connect', file=sys.stderr); sys.exit(1)\n"
            "if sys.argv[1:3] == ['pr', 'list']:\n"
            "    print(json.dumps([{'number': 8}] if 'train/release-2-1-7-merged' in sys.argv else [])); sys.exit(0)\n"
            "n = sys.argv[3]\n"
            "repo = sys.argv[5] if len(sys.argv) > 5 else ''\n"
            "if sys.argv[1] == 'api' and '/compare/' not in sys.argv[2]:\n"
            "    if os.environ.get('GH_STUB_NOREPO'):\n"
            "        print('gh: Not Found (HTTP 404)', file=sys.stderr); sys.exit(1)\n"
            "    print(json.dumps({'n': sys.argv[2][6:]})); sys.exit(0)\n"
            "if sys.argv[1:3] == ['pr', 'view'] and n == '77':\n"
            "    print(\"GraphQL: Could not resolve to a Repository with the name 'o/core'.\", file=sys.stderr); sys.exit(1)\n"
            "if sys.argv[1] == 'api' and any(w in sys.argv[2] for w in ('merged', 'typo', 'deadbee', 'listfail')) \\\n"
            "        or sys.argv[1] == 'api' and sys.argv[2].endswith('.'):\n"
            "    print('gh: Not Found (HTTP 404)', file=sys.stderr); sys.exit(1)\n"
            "if sys.argv[1:3] == ['pr', 'view'] and n == '99999':\n"
            "    print('GraphQL: Could not resolve to a PullRequest with the number of 99999.', file=sys.stderr); sys.exit(1)\n"
            "if 'files' in sys.argv and n == '9':\n"
            "    print('could not connect', file=sys.stderr); sys.exit(1)\n"
            "if sys.argv[1] == 'api':\n"
            "    rel = 'release-2-1-7' in sys.argv[2] or 'f46f083' in sys.argv[2]\n"
            "    print(json.dumps({'s': 'ahead', 'f': ['CHANGELOG.md', '.claude-plugin/plugin.json'] if rel else ['helpers/x.cjs']})); sys.exit(0)\n"
            "if 'files' in sys.argv:\n"
            "    print(json.dumps({'files': [{'path': '.claude-plugin/plugin.json'}] if n == '8' else [{'path': 'helpers/x.cjs'}]})); sys.exit(0)\n"
            "if 'headRefName' in sys.argv:\n"
            "    print(json.dumps({'headRefName': 'train/2026-11-06-1432' if n in ('7', '8') else 'feat/x'})); sys.exit(0)\n"
            "if repo == 'o/other':\n"
            "    print(json.dumps({'statusCheckRollup': [{'name': 'lint', 'status': 'COMPLETED', 'conclusion': 'SUCCESS'}]})); sys.exit(0)\n"
            "rows = {'1': [{'name': 'lint', 'status': 'COMPLETED', 'conclusion': 'SUCCESS'}],\n"
            "        '7': [{'name': 'lint', 'status': 'COMPLETED', 'conclusion': 'SUCCESS'}],\n"
            "        '8': [{'name': 'lint', 'status': 'COMPLETED', 'conclusion': 'SUCCESS'}],\n"
            "        '2': [{'name': 'python-floor', 'status': 'COMPLETED', 'conclusion': 'FAILURE'},\n"
            "              {'name': 'lint', 'status': 'COMPLETED', 'conclusion': 'SUCCESS'}],\n"
            "        '3': [{'name': 'lint', 'status': 'IN_PROGRESS', 'conclusion': ''}]}\n"
            "if n not in rows:\n"
            "    print('no such PR', file=sys.stderr); sys.exit(1)\n"
            "print(json.dumps({'statusCheckRollup': rows[n]}))\n", encoding="utf-8")
        launcher = ghb / ("gh.cmd" if os.name == "nt" else "gh")
        launcher.write_text((f'@"{sys.executable}" "{stub}" %*\n' if os.name == "nt"
                             else f'#!/bin/sh\nexec "{sys.executable}" "{stub}" "$@"\n'), encoding="utf-8")
        launcher.chmod(0o755)
        cib = Path(tempfile.mkdtemp())
        (cib / ".claude" / "rules").mkdir(parents=True)
        (cib / ".claude" / "rules" / "shared-memory-post.json").write_text(json.dumps({"pr_repo": "o/core"}), encoding="utf-8")
        os.environ["SHARED_MEMORY_POST_GH"] = str(launcher)
        try:
            for n, want, label in (("1", 0, "green CI at the head passes"),
                                   ("2", 2, "red CI at the head is refused"),
                                   ("3", 2, "running CI at the head is refused"),
                                   ("4", 2, "an unreadable CI state is refused, never read as green")):
                r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", f"Please check PR #{n} on Windows",
                         "--body", f"Please run the fixture on Windows at the head of #{n}.", me="alex-mac", brain=cib)
                check(f"OS check request: {label}", r.returncode == want and (want == 0 or "CI at the head is not green" in r.stdout),
                      r.stdout + r.stderr)
            r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Please check PR #2 on Windows now",
                     "--body", "Please run on Windows: #2 fixes the red CI for all others.",
                     "--ci-not-green-ok", "#2 is the ci-unblock fix", me="alex-mac", brain=cib)
            check("--ci-not-green-ok lets it go and writes the reason",
                  r.returncode == 0 and 'ci-not-green-ok: "#2 is the ci-unblock fix' in
                  (repo / "core" / f"request-please-check-pr-2-on-windows-now-{STATE}.md").read_text(encoding="utf-8"),
                  r.stdout + r.stderr)
            r = post(repo, "note", "--area", "core", "--to", "alex-win", "--title", "PR #2 is red",
                     "--body", "FYI #2 is red on Windows.", me="alex-mac", brain=cib)
            check("control: a note naming a red PR (no check asked) passes", r.returncode == 0, r.stdout + r.stderr)
            # 2026-11-04: the check word rules its sentence, not the whole text (four correct requests refused in a day).
            for title, body, want, label in (
                ("Fixtures on Windows at main", "Please run the fixtures on Windows at the head of #1.\n"
                 "We checked on macOS: 7/7 pass, the macOS side is done.", 0,
                 "an OS in the evidence sentence is a report, not a request"),
                ("Fixtures on Windows at main two", "Please run the fixtures on Windows at main.\n"
                 "#2 fixes the red CI for the others.", 0,
                 "a PR number outside the check sentence binds no CI check"),
                ("Other repo by URL", "Please check on Windows at the head of #2 (https://github.com/o/other/pull/2).", 0,
                 "a bare number next to another repo's PR URL belongs to that repo"),
                ("Other repo by name", "Please check on Windows at the head of o/other#2.", 0,
                 "owner/repo#n binds the number to that repo"),
                # 2026-11-06: "<repo> #n" (short name, space, number) binds to that repo, not to the URL's repo.
                ("Repo name with a space", "Please check on Windows at the head of core #2 (https://github.com/o/other/pull/2).", 2,
                 "'<repo> #n' binds to the named repo (o/core#2 is red), not to the URL's repo"),
                ("Plain word before a number", "Please check on Windows at the head of PR #2 (https://github.com/o/other/pull/2).", 0,
                 "control: 'PR #n' names no repo, the URL's repo still binds"),
                ("Default repo bare number", "Please check on Windows at the head of #2.", 2,
                 "control: a bare number in the check sentence is the default repo, red is refused"),
                ("Report only", "Checked on Windows at the head of #2: red, python-floor.", 0,
                 "control: 'checked' is a report, no check word"),
                # 2026-11-06: an OS with a report word ("macOS OK is posted") in a check sentence was read as asked.
                ("Two suite PRs", "Windows check at head, please, for two suite PRs of ours (macOS OK is posted on "
                 "both, CI green on both):", 0, "an OS in a report clause of the check sentence is not asked"),
            ):
                r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", title, "--body", body,
                         me="alex-mac", brain=cib)
                check(f"check sentence: {label}", r.returncode == want, r.stdout + r.stderr)
            # 2026-12-10: which OS is asked is declared, never read from the words
            r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "macOS asked of Windows",
                     "--body", "macOS check at head, please", "--check-on", "macos", me="alex-mac", brain=cib)
            check("declared: a macOS check addressed to os:windows is refused",
                  r.returncode == 2 and "check on macos" in r.stdout, r.stdout + r.stderr)
            r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "macOS words to Windows",
                     "--body", "macOS check at head, please", me="alex-mac", brain=cib)
            check("undeclared: an OS in the words is no request on that OS", r.returncode == 0, r.stdout + r.stderr)
            check("check sentence: the incident request is written",
                  (repo / "core" / f"request-two-suite-prs-{STATE}.md").is_file())
            r = post(repo, "request", "--area", "core", "--to", "os:macos", "--title", "macOS check at main",
                     "--body", "Please check on macOS at main; the Windows OK is in the thread.", me="alex-win", brain=cib)
            check("check sentence: 'the Windows OK is in the thread' is a report, the macOS request passes",
                  r.returncode == 0 and (repo / "core" / f"request-macos-check-at-main-{STATE}.md").is_file(),
                  r.stdout + r.stderr)
            # 2026-11-06: in a repo whose merge takes the CI as OS proof, a hand check of a SINGLE PR is refused; the
            # train head may be asked; a reason lets it go.
            cip = Path(tempfile.mkdtemp())
            (cip / ".claude" / "rules").mkdir(parents=True)
            (cip / ".claude" / "rules" / "shared-memory-post.json").write_text(
                json.dumps({"pr_repo": "o/core"}), encoding="utf-8")
            (cip / ".claude" / "rules" / "os-proof.json").write_text(
                json.dumps({"ci_counts_as_os_check": {"o/core": ["Windows"]}}), encoding="utf-8")
            try:
                for title, body, extra, want, label in (
                    ("Single PR hand check", "Please run the fixtures on Windows at the head of #1.", [], 2,
                     "a hand check of a single PR in a CI-proof repo is refused"),
                    # 2026-11-24: four hand checks for ONE release, one per train head - the unit is the release
                    ("Train head hand check", "Please run the fixtures on Windows at the head of #7.", [], 2,
                     "a merge train's PR without the release commit is refused (the merge rides the CI)"),
                    ("Release head hand check", "Please run the fixtures on Windows at the head of #8.", [], 0,
                     "the PR that carries the release commit may be asked"),
                    ("Train branch only", "Please run every fixture suite on Windows at train/2026-11-23-strand.", [], 2,
                     "a train branch named without a PR is refused when it carries no release commit"),
                    ("Release branch only", "Please run every fixture suite on Windows at train/release-2-1-7-b.", [], 0,
                     "a branch that carries the release commit may be asked"),
                    ("Release with members", "Please run the fixtures on Windows at the head of #8 (members #1, #7).", [], 0,
                     "a release head named with its members passes"),
                    ("Release plus single PR", "Please run the fixtures on Windows at the head of #8 and #1.", [], 2,
                     "a release head next to an unrelated single PR is refused for the single PR (review of #662, 2026-12-02)"),
                    ("Train head by commit", "Please run the full lint on Windows at 72c6663 (train 2026-11-23-strand).", [], 2,
                     "a train head named only by its commit is refused when it carries no release commit"),
                    ("Release head by commit", "Please run the full lint on Windows at f46f083 (release 2.1.3).", [], 0,
                     "a release head named by its commit passes"),
                    ("Short repo name", "Please run on Windows at the head of core#7.", [], 2,
                     "'<repo>#n' without a space binds to that repo (a train head without the release commit)"),
                    ("Single PR with a reason", "Please run the fixtures on Windows at the head of #1.",
                     ["--hand-check-ok", "touches the Windows hook path only a machine shows"], 0,
                     "a stated reason lets a single-PR hand check go"),
                    # 2026-11-20: the wordings of four requests that passed unseen
                    ("Review single PR", "Please review #1 at abc1234 on Windows.", [], 2,
                     "'please review' with Windows for a single PR is refused"),
                    ("Re-check single PR", "Re-check #1 at abc1234 on Windows - the finding is fixed.", [], 2,
                     "'re-check' on Windows for a single PR is refused"),
                    ("Run on Windows single PR", "Run on Windows the fixture of #1 at abc1234.", [], 2,
                     "'run on Windows' for a single PR is refused"),
                    ("Content review only", "Please review #1 at abc1234: Fit, Design, Cost, Gaps.", [], 0,
                     "control: a content review that names no OS passes"),
                    # 2026-11-20 replay: to os:<os>, the title is a check sentence whatever its words
                    ("Windows-Pruefung o/core#1 am Kopf abc1234", "Der Fix ist drin.", [], 2,
                     "a title naming the OS and a single PR is refused without a check word"),
                    ("Content review: o/core#1 start findings", "Fit, Design, Cost, Gaps.", [], 0,
                     "control: a title naming no OS passes"),
                    # content review of #622: a content-review title naming the OS is no hand check
                    ("Content review core o/core#1 on Windows", "Fit, Design, Cost, Gaps; no hand run.", [], 0,
                     "a content-review title naming the OS passes"),
                ):
                    r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", title, "--body", body,
                             *extra, me="alex-mac", brain=cip)
                    check(f"hand check: {label}", r.returncode == want, r.stdout + r.stderr)
                # content review of #662 (2026-11-25): the sentence's full stop, a merged (deleted) release branch, and
                # an unreadable lookup that was refused as if measured
                for title, body, want, text, label in (
                    ("Release branch at sentence end", "Please run every fixture suite on Windows at train/release-2-1-7-c.",
                     0, "", "a release branch at the end of a sentence is read without the full stop"),
                    ("Merged release branch", "Please run every fixture suite on Windows at train/release-2-1-7-merged.",
                     0, "", "a merged (deleted) release branch is judged through its PR"),
                    ("Unreadable release PR", "Please run the fixtures on Windows at the head of #9.",
                     2, "could not read o/core#9", "an unreadable head is refused as unread, not as 'no release commit'"),
                    ("Train head wording", "Please run the fixtures on Windows at the head of #7.",
                     2, "o/core#7 carries no release commit", "control: a read train head keeps the measured wording"),
                    # content review of #662 (2026-11-28): a head that does not exist got "could not read ... post
                    # again" forever - gh answered, and found nothing
                    ("Misspelled release branch", "Please run every fixture suite on Windows at train/release-2-1-7-typo.",
                     2, "no such head o/core train/release-2-1-7-typo", "a misspelled branch is named as no such head"),
                    ("Unknown commit", "Please run the full lint on Windows at deadbee.",
                     2, "no such head o/core deadbee", "an unknown commit is named as no such head"),
                    ("Unknown PR", "Please run the fixtures on Windows at the head of #99999.",
                     2, "no such head o/core#99999", "a PR number gh cannot resolve is named as no such head"),
                    ("Branch list failed", "Please run every fixture suite on Windows at train/listfail.",
                     2, "could not read o/core train/listfail", "control: a 404 with a FAILED PR list stays unread"),
                    # content review of #662, round two: a repo the token cannot read is unread, never "no such head"
                    ("Unreadable repo PR", "Please run the fixtures on Windows at the head of #77.",
                     2, "could not read o/core#77", "a PR in a repo gh cannot resolve stays unread, not no such head"),
                    ("Unreadable repo commit", "Please run the full lint on Windows at deadbee.",
                     2, "could not read o/core deadbee", "a commit 404 in a repo that does not read stays unread"),
                ):
                    if title == "Unreadable repo commit":
                        os.environ["GH_STUB_NOREPO"] = "1"
                    r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", title, "--body", body,
                             me="alex-mac", brain=cip)
                    os.environ.pop("GH_STUB_NOREPO", None)
                    check(f"hand check: {label}", r.returncode == want and text in r.stdout, r.stdout + r.stderr)
                # 2026-11-29 (macOS instance): "Windows platform check for heavy-metal PR #134" (area heavy-metal, the
                # PR URL in the body) was read as the default repo's #134 and refused as a single core PR.
                (repo / "heavy-metal").mkdir(exist_ok=True)
                (repo / "heavy-metal" / "LOG.md").write_text("# Log\n", encoding="utf-8")
                for area, title, body, want, word, label in (
                    ("heavy-metal", "Windows platform check for heavy-metal PR #1 at head abc1234",
                     "PR https://github.com/o/heavy-metal/pull/1 has a new head. Asked: the Windows platform check.", 0,
                     "", "the measured case: 'heavy-metal PR #n' with its URL is that repo's PR, not the default's"),
                    ("heavy-metal", "Windows check of heavy-metal#1 at head abc1234", "Please run it on Windows.", 0,
                     "", "'<area>#n' without a URL binds to the area's repo"),
                    ("heavy-metal", "Windows check for PR #1 at head abc1234", "Please run it on Windows.", 0,
                     "", "a bare number in another area takes no core default"),
                    ("heavy-metal", "Windows platform check for heavy-metal PR #2 at head abc1234",
                     "Please run the fixtures on Windows at the head of heavy-metal PR #2.", 2,
                     "CI at the head is not green", "NEGATIVE: that repo's red CI is still refused"),
                    ("core", "Windows check for PR #1 at head abc1234", "Please run it on Windows.", 2,
                     "o/core#1 carries no release commit", "NEGATIVE: a bare number in the core area is still the default repo's PR"),
                    ("core", "Windows check of core #1 at head abc1234", "Please run it on Windows.", 2,
                     "o/core#1 carries no release commit", "NEGATIVE: 'core #n' in the core area is the default repo's PR, no <owner>/core (review of #727)"),
                ):
                    r = post(repo, "request", "--area", area, "--to", "os:windows", "--title", title, "--body", body,
                             me="alex-mac", brain=cip)
                    check(f"PR repo: {label}", r.returncode == want and word in r.stdout, r.stdout + r.stderr)
            finally:
                shutil.rmtree(cip, True)
        finally:
            os.environ.pop("SHARED_MEMORY_POST_GH", None)
            shutil.rmtree(ghb, True)
            shutil.rmtree(cib, True)

        brain = tagged_brain(BRAIN, "v9.9.9")  # outside the shared-memory repo
        r = post(repo, "note", "--area", "core", "--to", "alex-win", "--title", "Core version stamp",
                 me="alex-mac", brain=brain, date=ORIGIN_SINCE)
        stamped = repo / "core" / f"note-core-version-stamp-{ORIGIN_SINCE}.md"
        st = stamped.read_text(encoding="utf-8") if stamped.is_file() else ""
        check("a brain with a core checkout writes its core version (`core: v9.9.9`)",
              r.returncode == 0 and "  core: v9.9.9\n" in st, r.stdout + r.stderr + st)

        def origin_hits(name: str) -> list:
            return [i for i in sml.lint(repo)["findings"]["fields"] if name in json.dumps(i)]

        check("the lint finds nothing in a new entry the tool wrote", not origin_hits(stamped.name),
              json.dumps(origin_hits(stamped.name)))
        for stem, date in (("note-hand-new", ORIGIN_SINCE), ("note-hand-old", STATE)):
            (repo / "core" / f"{stem}.md").write_text(
                f"---\nname: {stem}\ndescription: \"by hand\"\nmetadata:\n  type: project\n  von: alex-mac\n"
                f"  audience: kim-pc\n  topic: core\n  date: {date}\n---\n\nx\n", encoding="utf-8")
        new_hits = origin_hits("note-hand-new.md")
        check("the lint names a new entry without core:",
              any("core" in (i.get("fields") or []) for i in new_hits), json.dumps(new_hits))
        check("NEGATIVE: an entry dated before the rule is not judged", not origin_hits("note-hand-old.md"),
              json.dumps(origin_hits("note-hand-old.md")))
    # A person whose account cannot see a private repo is left out of `next` for a category address that names
    # that repo (measured 2026-11-02: a Windows check for a private suite PR went to three devices of a person
    # whose account cannot open the repo). An explicitly named device stays.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "-C", str(repo), "init", "-q"], capture_output=True)
        (repo / "core").mkdir()
        (repo / "core" / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-mac": {"os": "macos"}, "kim-win": {"os": "windows"}}},
            "lee": {"github": "l", "devices": {"lee-win": {"os": "windows"}},
                    "private_repos_without_access": ["o/secret-suite"]}}}), encoding="utf-8")
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Check o/secret-suite#4 on Windows",
                 "--body", "Run the fixture at the head.", me="kim-mac")
        req = repo / "core" / f"request-check-o-secret-suite-4-on-windows-{STATE}.md"
        t = req.read_text(encoding="utf-8") if req.is_file() else ""
        check("os:windows naming a repo a person cannot see leaves that person's devices out of next",
              "  next: kim-win\n" in t, r.stdout + r.stderr + t)
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Check o/open-suite#5 on Windows",
                 "--body", "Run the fixture at the head.", me="kim-mac")
        req = repo / "core" / f"request-check-o-open-suite-5-on-windows-{STATE}.md"
        t = req.read_text(encoding="utf-8") if req.is_file() else ""
        check("NEGATIVE: a repo not on the list reaches every Windows device",
              "  next: kim-win, lee-win\n" in t, r.stdout + r.stderr + t)
    # 2026-11-24 (operator order, translated: "build it generically so that instances or persons can always be
    # included or excluded on purpose"): a person's except_topics and an entry's --except narrow a broad address; the entry then names the
    # devices it reaches, so a reader on an older core is not addressed either. A device or person named stays reached.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "-C", str(repo), "init", "-q"], capture_output=True)
        for area in ("core", "grandma3"):
            (repo / area).mkdir()
            (repo / area / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-mac": {"os": "macos"}, "kim-win": {"os": "windows"}}},
            "max": {"github": "m", "devices": {"max-win": {"os": "windows"}, "max-pc": {"os": "windows"}}},
            "lee": {"github": "l", "devices": {"lee-win": {"os": "windows"}}, "except_topics": ["core"]}}}),
            encoding="utf-8")
        body = ("--body", "Run the full lint and the fixtures at the head.")
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Verify train t1 on Windows",
                 *body, me="kim-mac")
        t = (repo / "core" / f"request-verify-train-t1-on-windows-{STATE}.md")
        t = t.read_text(encoding="utf-8") if t.is_file() else ""
        check("except_topics: a core request to os:windows leaves that person out and names the devices it reaches",
              "  audience: kim-win, max-pc, max-win\n" in t and "  except: lee-win\n" in t and "lee-win" not in
              t.split("  except:")[0], r.stdout + r.stderr + t)
        r = post(repo, "request", "--area", "grandma3", "--to", "os:windows", "--title", "Verify suite t2 on Windows",
                 *body, me="kim-mac")
        t = (repo / "grandma3" / f"request-verify-suite-t2-on-windows-{STATE}.md")
        t = t.read_text(encoding="utf-8") if t.is_file() else ""
        check("NEGATIVE: another area keeps os:windows whole (no except written)",
              "  audience: os:windows\n" in t and "except:" not in t, r.stdout + r.stderr + t)
        r = post(repo, "request", "--area", "core", "--to", "lee-win", "--title", "Verify train t3 on lee-win",
                 *body, "--one-machine", "the only machine with the desk attached", "--one-machine-evidence",
                 "https://example.org/desk", me="kim-mac")
        t = (repo / "core" / f"request-verify-train-t3-on-lee-win-{STATE}.md")
        t = t.read_text(encoding="utf-8") if t.is_file() else ""
        check("NEGATIVE: a device named by itself is reached despite except_topics",
              "  audience: lee-win\n" in t and "except:" not in t, r.stdout + r.stderr + t)
        r = post(repo, "request", "--area", "grandma3", "--to", "os:windows", "--except", "person:max",
                 "--title", "Verify suite t4 on Windows", *body, me="kim-mac")
        t = (repo / "grandma3" / f"request-verify-suite-t4-on-windows-{STATE}.md")
        t = t.read_text(encoding="utf-8") if t.is_file() else ""
        check("--except person:<p> leaves every device of that person out of a broad address",
              "  audience: kim-win, lee-win\n" in t and "  except: max-pc, max-win\n" in t, r.stdout + r.stderr + t)
        # Windows review of #657 (2026-11-24): narrowing down to ONE Windows device needs --one-machine like a direct address
        r = post(repo, "request", "--area", "grandma3", "--to", "os:windows", "--except", "person:max,kim-win",
                 "--title", "Verify suite t6 on Windows", *body, me="kim-mac")
        check("--except that leaves one Windows device for a Windows check is refused without --one-machine",
              r.returncode != 0 and "one-machine" in r.stdout + r.stderr
              and not (repo / "grandma3" / f"request-verify-suite-t6-on-windows-{STATE}.md").is_file(), r.stdout + r.stderr)
        r = post(repo, "request", "--area", "grandma3", "--to", "os:windows", "--except", "nobody-known",
                 "--title", "Verify suite t5 on Windows", *body, me="kim-mac")
        check("--except with an unknown token is refused", r.returncode != 0 and "does not know" in r.stdout + r.stderr,
              r.stdout + r.stderr)
    # 2026-12-06 (operator, translated): "no general Windows request for the train check, otherwise a collaborator feels
    # addressed; such big core checks go to an audience like core contributors". With a `core-contributors` group in
    # parties.json a core check goes to the group (or only its devices); without the group the os rule holds (above).
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "-C", str(repo), "init", "-q"], capture_output=True)
        for area in ("core", "grandma3"):
            (repo / area).mkdir()
            (repo / area / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-mac": {"os": "macos"}, "kim-win": {"os": "windows"}}},
            "max": {"github": "m", "devices": {"max-win": {"os": "windows"}, "max-pc": {"os": "windows"}}},
            "lee": {"github": "l", "devices": {"lee-win": {"os": "windows"}}}},
            "groups": {"core-contributors": ["person:kim", "person:max"]}}), encoding="utf-8")
        body = ("--body", "Run the full lint and the fixtures at the head.")
        r = post(repo, "request", "--area", "core", "--to", "group:core-contributors",
                 "--title", "Verify train g1 on Windows", *body, me="kim-mac")
        t = repo / "core" / f"request-verify-train-g1-on-windows-{STATE}.md"
        t = t.read_text(encoding="utf-8") if t.is_file() else ""
        check("group: a core train check to group:core-contributors is written (the group holds a Windows device)",
              r.returncode == 0 and "group:core-contributors" in t, r.stdout + r.stderr + t)
        out = inbox(repo, "kim-win") + inbox(repo, "max-win")
        check("group: the request reaches the group's Windows devices", out.count("Verify train g1") >= 2, out)
        check("group: it does not reach a Windows device outside the group",
              "Verify train g1" not in inbox(repo, "lee-win"), inbox(repo, "lee-win"))
        lint = subprocess.run([sys.executable, str(HERE / "shared-memory-lint.py"), "--repo", str(repo)],
                              capture_output=True, text=True, encoding="utf-8")
        check("group: the lint knows group:<name> as an audience token", "audience token unknown" not in lint.stdout,
              lint.stdout[-800:])
        r = post(repo, "request", "--area", "core", "--to", "os:windows", "--title", "Verify train g2 on Windows",
                 *body, me="kim-mac")
        check("group: a core train check to os:windows is refused and names the group",
              r.returncode != 0 and "group:core-contributors" in r.stdout + r.stderr
              and not (repo / "core" / f"request-verify-train-g2-on-windows-{STATE}.md").is_file(), r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "kim-win, max-win, max-pc", "--title", "Verify train g3 on Windows",
                 *body, me="kim-mac")
        check("group: devices that all lie inside the group pass", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "max-win", "--title", "Content review of agent-brain 7",
                 *body, me="kim-mac")
        check("group: a core request to ONE member device while the group reaches others is refused (2026-12-12)",
              r.returncode != 0 and "group:core-contributors" in r.stdout + r.stderr and "max-pc" in r.stdout + r.stderr,
              r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "person:max", "--title", "Content review of agent-brain 10",
                 *body, me="kim-mac")
        check("group: a core request to a member PERSON (all their devices) passes, the sender's own other devices aside",
              r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "request", "--area", "core", "--to", "max-win", "--title", "Content review of agent-brain 8",
                 *body, "--one-machine", "only max-win holds the desk file", "--one-machine-evidence",
                 "https://example.org/x", me="kim-mac")
        check("group: the same request with a one-machine reason passes", r.returncode == 0, r.stdout + r.stderr)
        r = post(repo, "note", "--area", "core", "--to", "max-win", "--title", "agent-brain 9 merged into train g",
                 "--body", "Merged after your review.", me="kim-mac")
        check("NEGATIVE: a note to one member (a merge report to its author) is no pick", r.returncode == 0,
              r.stdout + r.stderr)
        r = post(repo, "request", "--area", "grandma3", "--to", "os:windows", "--title", "Verify suite g4 on Windows",
                 *body, me="kim-mac")
        check("NEGATIVE: a suite check outside the core keeps os:windows", r.returncode == 0, r.stdout + r.stderr)
    # 2026-11-27 (macOS instance): the one-machine reason "Windows workstation is down for now" passed the form checks and a
    # review any device of the collaborator could answer went to one of them. From ONE_MACHINE_TARGET_SINCE the reason
    # names its own target when another device (same person or same OS) could take the request - one reader with the lint.
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "-C", str(repo), "init", "-q"], capture_output=True)
        (repo / "core").mkdir()
        (repo / "core" / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (repo / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-mac": {"os": "macos"}}},
            "max": {"github": "m", "devices": {"max-win": {"os": "windows"}, "max-pc": {"os": "windows"}}},
            "solo": {"github": "o", "devices": {"solo-box": {"os": "linux"}}}}}), encoding="utf-8")
        since = import_module("shared-memory-parties").ONE_MACHINE_TARGET_SINCE
        ev = ("--one-machine-evidence", "https://example.org/x")

        def one(title: str, to: str, reason: str, date: str = since) -> tuple:
            r = post(repo, "request", "--area", "core", "--to", to, "--title", title,
                     "--body", "Read the draft and answer in the thread.", "--one-machine", reason, *ev,
                     me="kim-mac", date=date)
            from_slug = title.lower().replace(" ", "-")
            return r, repo / "core" / f"request-{from_slug}-{date}.md"

        before = files(repo)
        r, f = one("Review t1", "max-pc", "Windows workstation is down for now")
        check("refused: the measured case, a reason about another machine being down, points to person:/os: and --except",
              r.returncode == 2 and "person:max" in r.stdout and "--except" in r.stdout and not f.is_file(),
              r.stdout + r.stderr)
        r, f = one("Review t2", "max-pc", "max-win lacks the USB dongle")
        check("refused: a reason that names a sibling device instead of its target",
              r.returncode == 2 and "different device" in r.stdout and not f.is_file(), r.stdout + r.stderr)
        check("the refusals wrote nothing", files(repo) == before)
        r, f = one("Review t3", "max-pc", "max-pc is the only machine with the USB dongle attached")
        check("a reason naming its target with a property of its own passes", r.returncode == 0 and f.is_file(),
              r.stdout + r.stderr)
        # review of #699 (Windows instance 2026-11-28): a reason that names its target passes, unavailability words or not
        r, f = one("Review t3b", "max-pc", "the desk is not available on any other machine than max-pc")
        check("a reason naming its target passes although it speaks of unavailability", r.returncode == 0 and f.is_file(),
              r.stdout + r.stderr)
        r, f = one("Review t3c", "max-pc", "max-pc holds the offline cache of the show")
        check("'offline' in a reason that names its target is no refusal", r.returncode == 0 and f.is_file(),
              r.stdout + r.stderr)
        r, f = one("Review t4", "solo-box", "the USB dongle sits at this box")
        check("a device no other device could stand in for passes as before", r.returncode == 0 and f.is_file(),
              r.stdout + r.stderr)
        r, f = one("Review t5", "max-pc", "Windows workstation is down for now", date="2026-11-27")
        check("a request dated before the cut-off is judged as before", r.returncode == 0 and f.is_file(),
              r.stdout + r.stderr)
        found = [i for i in sml.lint(repo)["findings"]["audience"] if i["issue"].startswith("one-machine reason")]
        check("the lint finds nothing in what the tool wrote (one reader)", not found, json.dumps(found))
    # 2026-11-08 (macOS instance): the PR's GitHub repo given as --repo was refused as "not an area" - now named for what it is
    r = post(Path("o/some-suite"), "request", "--area", "core", "--to", "os:windows", "--title", "x", "--body", "y")
    check("--repo owner/repo (a GitHub repo, no folder) is refused and named as such",
          r.returncode != 0 and "looks like a GitHub repo" in (r.stdout + r.stderr), r.stdout + r.stderr)
    # A checkout BEHIND its upstream (measured 2026-11-16, macOS instance): the script wrote entry and index pages
    # onto the stale tree, the commit was refused as behind and the pull refused over the written pages.
    with tempfile.TemporaryDirectory() as tmp:
        g = lambda d, *c: subprocess.run(["git", "-C", str(d), *c], capture_output=True, text=True)  # noqa: E731
        origin, a_dir, b_dir = Path(tmp) / "origin.git", Path(tmp) / "a", Path(tmp) / "b"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], capture_output=True)
        subprocess.run(["git", "clone", "-q", str(origin), str(a_dir)], capture_output=True)
        for c in (["config", "user.email", "t@t"], ["config", "user.name", "t"], ["checkout", "-q", "-b", "main"]):
            g(a_dir, *c)
        (a_dir / "core").mkdir()
        (a_dir / "core" / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (a_dir / "INDEX.md").write_text("# Index\n", encoding="utf-8")
        (a_dir / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-pc": {"os": "windows"}}},
            "alex": {"github": "a", "devices": {"alex-mac": {"os": "macos"}}}}}), encoding="utf-8")
        g(a_dir, "add", "-A"); g(a_dir, "commit", "-qm", "seed"); g(a_dir, "push", "-q", "-u", "origin", "main")
        subprocess.run(["git", "clone", "-q", str(origin), str(b_dir)], capture_output=True)
        for c in (["config", "user.email", "t@t"], ["config", "user.name", "t"]):
            g(b_dir, *c)
        (b_dir / "core" / "other.md").write_text("another instance's entry\n", encoding="utf-8")
        g(b_dir, "add", "-A"); g(b_dir, "commit", "-qm", "other"); g(b_dir, "push", "-q")
        head = a_dir / ".git" / "FETCH_HEAD"; head.write_text("a second session's pull\n", encoding="utf-8")
        r = post(a_dir, "request", "--area", "core", "--to", "alex-mac", "--title", "Behind and clean", "--body", "x")
        check("the script leaves FETCH_HEAD to a pull that runs beside it", head.read_text(encoding="utf-8") == "a second session's pull\n",
              head.read_text(encoding="utf-8"))
        check("behind with a clean tree: the script pulls first, then writes",
              r.returncode == 0 and (a_dir / "core" / "other.md").is_file()
              and (a_dir / "core" / f"request-behind-and-clean-{STATE}.md").is_file(), r.stdout + r.stderr)
        g(a_dir, "add", "-A"); g(a_dir, "commit", "-qm", "own")       # a's own post committed, not pushed
        (b_dir / "core" / "third.md").write_text("one more\n", encoding="utf-8")
        g(b_dir, "add", "-A"); g(b_dir, "commit", "-qm", "third"); g(b_dir, "pull", "-q", "--rebase"); g(b_dir, "push", "-q")
        (a_dir / "core" / "draft.md").write_text("uncommitted\n", encoding="utf-8")
        before = files(a_dir)
        r = post(a_dir, "request", "--area", "core", "--to", "alex-mac", "--title", "Behind and dirty", "--body", "x")
        check("behind with local changes: refused, nothing written",
              r.returncode != 0 and "behind" in (r.stdout + r.stderr) and files(a_dir) == before, r.stdout + r.stderr)
        (a_dir / "core" / "draft.md").unlink()                        # clean again, but diverged: ff-only fails
        before = files(a_dir)
        r = post(a_dir, "request", "--area", "core", "--to", "alex-mac", "--title", "Behind and diverged", "--body", "x")
        check("behind and diverged: ff-only refused, the message names `git pull --rebase`",
              r.returncode != 0 and "git pull --rebase" in (r.stdout + r.stderr) and files(a_dir) == before,
              r.stdout + r.stderr)
    # --push (2026-12-19): commit and push in one call, also when another party pushes in between
    with tempfile.TemporaryDirectory() as tmp:
        def g(d, *c):
            return subprocess.run(["git", "-C", str(d), *c], capture_output=True, text=True, encoding="utf-8")
        origin, a_dir, b_dir = Path(tmp) / "origin.git", Path(tmp) / "a", Path(tmp) / "b"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], capture_output=True)
        subprocess.run(["git", "clone", "-q", str(origin), str(a_dir)], capture_output=True)
        g(a_dir, "checkout", "-q", "-b", "main")
        (a_dir / "core").mkdir()
        (a_dir / "core" / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (a_dir / ".gitattributes").write_text("* text=auto eol=lf\n*/LOG.md merge=union\n", encoding="utf-8")
        (a_dir / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-pc": {"os": "windows"}}},
            "alex": {"github": "a", "devices": {"alex-mac": {"os": "macos"}}}}}), encoding="utf-8")
        subprocess.run([sys.executable, str(HERE / "shared-memory-index.py"), "--repo", str(a_dir), "--write"], capture_output=True)
        g(a_dir, "add", "-A"); g(a_dir, "commit", "-qm", "seed"); g(a_dir, "push", "-q", "-u", "origin", "main")
        subprocess.run(["git", "clone", "-q", str(origin), str(b_dir)], capture_output=True)

        def req(d, title, *more, me="kim-pc"):
            return post(d, "request", "--area", "core", "--to", "alex-mac", "--title", title, "--body", "x", *more, me=me)

        def remote(path):
            return g(origin, "show", f"main:{path}")
        (a_dir / "core" / "draft.md").write_text("another session's untracked draft\n", encoding="utf-8")
        r = req(a_dir, "Push one", "--push", "--trailer", "X-Test: yes")
        head = g(origin, "log", "-1", "--format=%B", "main").stdout
        check("--push: the entry is on the remote, with its trailer",
              r.returncode == 0 and remote(f"core/request-push-one-{STATE}.md").returncode == 0 and "X-Test: yes" in head,
              r.stdout + r.stderr + head)
        check("--push: a file it did not write stays out", remote("core/draft.md").returncode != 0
              and (a_dir / "core" / "draft.md").is_file(), g(a_dir, "status", "--short").stdout)

        # the race: a hook of a's checkout lets b push first, right before a's push leaves
        def race(times: int, script: str, name: str = "pre-push") -> None:
            hook = a_dir / ".git" / "hooks" / name
            hook.parent.mkdir(exist_ok=True)
            hook.write_bytes(("#!/bin/sh\n" + f'n=$(cat "{Path(tmp).as_posix()}/n" 2>/dev/null || echo 0)\n[ "$n" -ge {times} ] && exit 0\n'
                            + f'echo $((n+1)) > "{Path(tmp).as_posix()}/n"\nunset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX\n'
                            + script + "\nexit 0\n").encode("utf-8"))
            hook.chmod(0o755)
            (Path(tmp) / "n").unlink(missing_ok=True)
        env = f'SHARED_MEMORY_SELF=alex-mac CLAUDE_PROJECT_DIR="{BRAIN.as_posix()}"'
        other = (f'{env} "{Path(sys.executable).as_posix()}" "{POST.as_posix()}" note --area core --to kim-pc --title "Other $n" '
                 f'--body y --repo "{b_dir.as_posix()}" --date {STATE} --push >> "{Path(tmp).as_posix()}/b.log" 2>&1')
        race(2, other)
        r = req(a_dir, "Push two", "--push")
        blog = (Path(tmp) / "b.log").read_text(encoding="utf-8") if (Path(tmp) / "b.log").is_file() else "b never ran"
        check("--push: rejected twice, rebased, pushed", r.returncode == 0 and "after 2 rebase(s)" in r.stdout, r.stdout + r.stderr + blog)
        idx, log = remote("core/INDEX.md").stdout, remote("core/LOG.md").stdout
        check("--push: index and LOG on the remote carry every entry",
              all(t in idx and t in log for t in ("Push one", "Push two", "Other 0", "Other 1")) and "<<<<" not in idx + log, idx + log)
        subprocess.run([sys.executable, str(HERE / "shared-memory-index.py"), "--repo", str(a_dir), "--write"], capture_output=True)
        check("--push: the pushed pages are the ones the generator writes",
              not g(a_dir, "status", "--short", "--untracked-files=no").stdout, g(a_dir, "diff").stdout)

        # the other entry lands before the COMMIT, under the real pre-commit hook, which refuses a checkout that is behind
        race(0, "")                                  # the pre-push hook lets everything through
        real = f'\nexec bash "{(HERE.parent / "helpers" / "git-hooks" / "pre-commit").as_posix()}"'
        race(1, other.replace("Other $n", "Early $n") + real, "pre-commit")
        r = req(a_dir, "Push early", "--push")
        idx = remote("core/INDEX.md").stdout
        check("--push: an entry that lands before the commit is a race too, both arrive",
              r.returncode == 0 and "after 1 rebase(s)" in r.stdout and "Push early" in idx and "Early 0" in idx
              and not g(a_dir, "status", "--short", "--untracked-files=no").stdout, r.stdout + r.stderr)
        # control: the hook itself still refuses a hand-made commit in that state
        race(1, other.replace("Other $n", "Hand $n") + real, "pre-commit")
        c = g(a_dir, "commit", "-q", "--allow-empty", "-m", "by hand")
        check("--push: the hook still refuses a commit by hand on a checkout that is behind (control)",
              c.returncode != 0 and "is behind" in c.stdout + c.stderr, c.stdout + c.stderr)
        (a_dir / ".git" / "hooks" / "pre-commit").unlink()
        g(a_dir, "pull", "-q")

        # the ref moves while the push is received: git names that race with another reason than "fetch first"
        g(b_dir, "pull", "-q")
        (b_dir / "core" / "side.md").write_text("side\n", encoding="utf-8")
        g(b_dir, "add", "-A"); g(b_dir, "commit", "-qm", "side"); g(b_dir, "push", "-q", "origin", "HEAD:refs/heads/side")
        receive = origin / "hooks" / "pre-receive"
        receive.parent.mkdir(exist_ok=True)
        receive.write_bytes(("#!/bin/sh\n[ -e moved ] && exit 0\n: > moved\nunset GIT_QUARANTINE_PATH\n"
                             "git update-ref refs/heads/main refs/heads/side\n").encode("utf-8"))
        receive.chmod(0o755)
        r = req(a_dir, "Push lock", "--push")
        check("--push: a ref that moves during the push is a race, tried again",
              r.returncode == 0 and "after 1 rebase(s)" in r.stdout and remote("core/side.md").returncode == 0, r.stdout + r.stderr)
        receive.unlink()

        # another session commits in the SAME checkout between the post's commit and its push, and the push is raced
        race(1, 'n=9; ' + other + f'\ncd "{a_dir.as_posix()}" && echo theirs > core/foreign.md && git add core/foreign.md '
                '&& git commit -qm foreign -- core/foreign.md')
        r = req(a_dir, "Push foreign", "--push")
        check("--push: another session's commit in this checkout stops it, exit 3",
              r.returncode == 3 and "another session committed" in r.stdout, r.stdout + r.stderr)
        check("--push: that commit is neither pushed nor changed", remote("core/foreign.md").returncode != 0
              and g(a_dir, "show", "--name-only", "--format=%s", "HEAD").stdout.split() == ["foreign", "core/foreign.md"],
              g(a_dir, "log", "--stat", "-3").stdout)
        g(a_dir, "reset", "-q", "--hard", "@{u}")
        g(a_dir, "pull", "-q")

        # a conflict outside the generated pages is never resolved here: both sides write the same entry file
        race(1, f'cd "{b_dir.as_posix()}" && git pull -q && echo theirs > core/request-push-three-{STATE}.md && git add -A '
                '&& git commit -qm theirs && git push -q')
        r = req(a_dir, "Push three", "--push")
        check("--push: a conflict in an entry is left to the caller, exit 3, the commit kept",
              r.returncode == 3 and "yours to merge" in r.stdout and g(a_dir, "rev-list", "--count", "@{u}..HEAD").stdout.strip() == "1"
              and not (a_dir / ".git" / "rebase-merge").exists(), r.stdout + r.stderr)
        check("--push: the other side's file is untouched on the remote",
              remote(f"core/request-push-three-{STATE}.md").stdout == "theirs\n", "")
        before = files(a_dir)
        r = req(a_dir, "Push four", "--push")
        check("--push: refused beside an unpushed commit, nothing written", r.returncode == 2 and files(a_dir) == before, r.stdout + r.stderr)
        (b_dir / "core" / "LOG.md").write_text("# Log\nchanged by another session\n", encoding="utf-8")
        g(b_dir, "pull", "-q")
        before = files(b_dir)
        r = req(b_dir, "Push five", "--push", me="alex-mac")
        check("--push: refused over another session's changed file, nothing written",
              r.returncode == 2 and "changed files" in r.stdout and files(b_dir) == before, r.stdout + r.stderr)
        g(b_dir, "checkout", "-q", "--", "core/LOG.md")
        # no race: the remote refuses, in the words of one. One try, no rebase (review of #1141: six)
        hook = origin / "hooks" / "pre-receive"
        hook.parent.mkdir(exist_ok=True)
        hook.write_bytes(("#!/bin/sh\necho try >> tries\necho 'no right to push: fetch first, failed to update ref' >&2\n"
                         "exit 1\n").encode("utf-8"))
        hook.chmod(0o755)
        r = req(b_dir, "Push six", "--push", me="alex-mac")
        check("--push: a refusal by the remote is named, exit 3", r.returncode == 3 and "NOT pushed" in r.stdout, r.stdout + r.stderr)
        tries = (origin / "tries").read_text(encoding="utf-8").count("try")
        check("--push: a refusal that only sounds like a race is tried once", tries == 1, f"{tries} tries")
    # no --push, two sessions in one checkout (2026-12-22, measured on the Windows instance: the commit list named three
    # files of another session's unsaved entry): the list names what THIS run wrote, and says what was changed before it
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        for c in (["init", "-q"], ["config", "user.email", "t@t"], ["config", "user.name", "t"],
                  ["config", "core.autocrlf", "false"]):
            subprocess.run(["git", "-C", str(repo), *c], capture_output=True)
        for area in ("core", "web"):
            (repo / area).mkdir()
            (repo / area / "LOG.md").write_text("# Log\n", encoding="utf-8")
        (repo / "parties.json").write_text(json.dumps({"people": {
            "kim": {"github": "k", "devices": {"kim-pc": {"os": "windows"}}},
            "alex": {"github": "a", "devices": {"alex-mac": {"os": "macos"}}}}}), encoding="utf-8")
        subprocess.run([sys.executable, str(HERE / "shared-memory-index.py"), "--repo", str(repo), "--write"], capture_output=True)
        for c in (["add", "-A"], ["commit", "-qm", "seed"]):
            subprocess.run(["git", "-C", str(repo), *c], capture_output=True)
        alone = post(repo, "request", "--area", "web", "--to", "kim-pc", "--title", "Theirs unsaved", "--body", "x", me="alex-mac")
        (repo / "web" / "draft.txt").write_text("their draft\n", encoding="utf-8")
        r = post(repo, "note", "--area", "core", "--to", "alex-mac", "--title", "Mine", "--body", "y")
        mine, theirs = f"core/note-mine-{STATE}.md", f"web/request-theirs-unsaved-{STATE}.md"
        lines = r.stdout.splitlines()
        listed = {l.strip() for l in lines if l.startswith("  ")}
        nxt = next((l for l in lines if l.startswith("next: git -C ")), "")
        check("two sessions, no --push: the list names this run's entry, its LOG and the index pages it wrote",
              alone.returncode == 0 and r.returncode == 0 and {mine, "core/LOG.md", "core/INDEX.md", "INDEX.md"} <= listed,
              alone.stdout + alone.stderr + r.stdout + r.stderr)
        check("  ... and not another session's unsaved files, in the list or in the next line",
              not {theirs, "web/LOG.md", "web/draft.txt"} & listed and mine in nxt and "web/" not in nxt, r.stdout)
        check("  ... which it names as left out", any(l.startswith("not written by this run, left out: ") and theirs in l
                                                       and "web/draft.txt" in l for l in lines), r.stdout)
        check("  ... and the root index both wrote stays in the list, named as carrying both",
              "INDEX.md" in listed and any(l.startswith("changed here before this run too: ")
                                           and "INDEX.md" in l.split(": ", 1)[1].split(" - ")[0].split(", ") for l in lines),
              r.stdout)
        check("control: alone in a clean checkout neither line is printed",
              "left out" not in alone.stdout and "before this run too" not in alone.stdout and f"  {theirs}" in alone.stdout,
              alone.stdout)
    print("shared-memory-post: all cases pass" if not fails else f"shared-memory-post: {fails} FAILURES")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
