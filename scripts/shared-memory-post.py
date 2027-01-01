#!/usr/bin/env python3
"""Write a message to another party into the shared memory — ONE way, with its state written.

WHY: a request that lived only as a LOG heading had no name an answer could carry, so every
reader rebuilt its state from words — whether a reply repeated the title, a `re <x>`, the
numbers (`shared-memory-inbox.py`, five fixes in nine days) — and keyed it by its first 40
characters (`open-items.py`, fifteen fixes in seven). Measured 2026-10-19: 21 of 23 requests
the start report listed as open were long answered; the answers just did not repeat the
words. The answerer KNOWS what it answers; this tool makes it write that down.

  request   a file `<area>/request-<slug>-<date>.md`, `status: open`, `next:` = the devices
            the addressees resolve to (parties.json). Its file stem is its id.
  reply     a file `<area>/reply-<slug>-<date>.md` with `answers: <id>` — a file stem, or a
            LOG id `<area>/LOG@<date>#<n>` as the inbox prints it. `status: answered`, or
            `--status open` for a counter-question (then `next:` goes back to the asker).
  note      a file `<area>/note-<slug>-<date>.md`, `status: info` — nothing is asked.
  claim     a file `<area>/claim-<slug>-<date>.md` with `claims: <id>` (passed as --answers),
            written BEFORE the work and after a pull: the request leaves everyone else's list
            and stays on yours until you answer or close it. Refused when someone else
            already claimed it.
  decline   a file `<area>/decline-<slug>-<date>.md` with `declines: <id>` (passed as --answers): this
            machine cannot do it, the body says why. The request leaves your list only and stays open
            for everyone else it reaches. A `reply` that says "not done here" would close it for all.

Every message carries `os:` and `core:` — the writing device's system and core version
(`core: unknown` when no core checkout is found, never left out).

Every message also gets one LOG line in the area (`## <date> · <von> — AN <to> (status: s):
<title>` plus the file path), so the conversation stream stays readable; the file carries the
state. Addressees are checked against parties.json, an `answers:` target against the repo;
a refusal writes nothing. It writes files and regenerates the index. With `--push` it also commits
exactly the paths it wrote and pushes them; without it, committing and pushing stay the caller's step.
When another party pushed in between, it rebases its own commit, writes the generated pages anew as a
commit of their own and tries again, at most PUSH_TRIES times (2026-12-19, two Windows sessions on one day: three of four
pushes made by hand after the post were rejected, two rebases stopped in a generated index page).
It never forces, never takes a path it did not write, stops when a commit that is not its own is ahead
of the upstream too, and leaves a conflict in any other file to you.

A request may name what "done" will look like: `--done "pr <owner/repo>#<n> merged, tag <v>"`
writes the `done:` field; open-items.py and shared-memory-index.py measure it
(scripts/request_done.py) and show the request as settled with its evidence once every
condition reads met - no reply needed. A form request_done.py cannot read is refused here.

Usage: shared-memory-post.py request|reply|note|claim|decline --area AREA --to A[,B] --title TEXT
         [--body TEXT | --body-file PATH] [--answers ID[,ID]] [--status S] [--repo DIR]
         [--date YYYY-MM-DD] [--check-on OS[,OS]] [--done COND[,COND]] [--push [--trailer LINE]...]
Exit 0 = written (with --push: and pushed), 2 = refused (nothing written), 3 = written, but not pushed.
"""
from __future__ import annotations

import argparse
import datetime as dt
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from importlib import import_module  # noqa: E402
import request_done  # noqa: E402  (the forms a `done:` condition may take)

_parties = import_module("shared-memory-parties")
_lint = import_module("shared-memory-lint")
_device = import_module("device-status")

STATUS = {"request": "open", "reply": "answered", "note": "info", "claim": "info", "decline": "info"}
RELATION = {"reply": "answers", "claim": "claims", "decline": "declines"}   # the field each kind writes
HANDOVER_AREAS = ("core", "ops")   # core and AI mechanics, what touches several brains


def foreign_claims(repo: Path, target: str, me: set[str]) -> list[str]:
    """Who else already claimed `target` (a file stem or a LOG id) in the working tree and has not declined it since."""
    out, declined = [], set()
    for p in repo.rglob("*.md"):
        if ".git" in p.parts:
            continue
        text = p.read_text(encoding="utf-8", errors="replace")
        if not text.startswith("---") or target not in text:
            continue
        head = text.split("\n---", 1)[0]
        von = (re.search(r"^\s+von:\s*(\S+)", head, re.M) or [None, "?"])[1]
        rows = {f: v for f, v in re.findall(r"^\s+(claims|declines):(.*)$", head, re.M) if target in v}
        if "declines" in rows:
            declined.add(von.lower())
        elif rows and von.lower() not in me:
            out.append((von, p.relative_to(repo).as_posix()))
    return [f"{von} ({rel})" for von, rel in out if von.lower() not in declined]


def own_decline(repo: Path, target: str, me: set[str]) -> str:
    """This machine's own decline of `target`: a claim beside it would read as withdrawn (deep read of #1321)."""
    for p in repo.glob("*/decline-*.md"):
        head = p.read_text(encoding="utf-8", errors="replace").split("\n---", 1)[0]
        von = (re.search(r"^\s+von:\s*(\S+)", head, re.M) or [None, "?"])[1]
        row = re.search(r"^\s+declines:(.*)$", head, re.M)
        if row and target in row.group(1) and von.lower() in me:
            return p.relative_to(repo).as_posix()
    return ""


def refuse(msg: str) -> int:
    print(f"shared-memory-post: REFUSED - {msg} (nothing written)")
    return 2


def slug(title: str) -> str:
    t = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", "-", t).strip("-")[:50].rstrip("-") or "message"


def resolve_next(to: list[str], parties: dict, text: str = "", topic: str = "",
                 excepted: set[str] = frozenset()) -> list[str]:
    """The devices an addressee list reaches — what `next:` names. A category address leaves out the
    devices of a person who cannot see a repo the text names, the devices `--except` names and those of
    a person whose `except_topics` hold the entry's area; a device named by itself stays."""
    return resolve(to, parties, text, topic, excepted)[0]


def resolve(to, parties, text="", topic="", excepted=frozenset()):
    """(devices reached, devices a category would have reached but left out)."""
    devs = _parties.devices(parties)
    out, dropped = [], []
    for t in to:
        reach = sorted(d for d in devs if (t in _parties.EVERYONE or t in _parties.categories(d, parties))
                       and not _parties.without_access(d, text, parties))
        keep = [d for d in reach if not _parties.left_out(d, t, topic, set(excepted), parties)]
        dropped += [d for d in reach if d not in keep and d not in dropped]
        out += [d for d in (keep or ([] if reach else [t])) if d not in out]
    return out, [d for d in dropped if d not in out]


# A check request goes to every machine of that OS (`os:<os>`), never to one device, unless exactly
# one machine can do it (README of the shared memory; docs/shared-memory-audience.md). Measured
# 2026-10-28 on the macOS instance: Windows checks for six core PRs went to one Windows device as
# part of replies; the other Windows instances never saw them and the PRs waited. WHICH OS a check is asked on is
# declared (`--check-on`) or addressed (`os:<os>`), never read from words (2026-12-10). Check words still find the
# sentence that names the PR a declared check is about; they are English here, an instance adds its language in
# .claude/rules/shared-memory-post.json {"check_words": [regex, ...]}.
OS_NAMES = ("linux", "macos", "windows")
# only for the one note line below (a request that reads like a check but declares none); routing never reads it
OS_WORD = {"windows": r"\bwindows\b", "macos": r"\bmac\s?os\b", "linux": r"\blinux\b"}
# "re-check" and "run on <OS>" (2026-11-20, macOS instance): four core requests that day asked a Windows hand check of
# single PRs ("Please review", "Re-check", "Please re-run", "Run on Windows") and passed os_check_not_needed unseen.
# "please review / re-run" come from check-request-words.json (check_words() reads it); these two are not there.
# Replayed over the 196 os:windows requests under core/ of the shared memory: the old list missed 13, now all 13 are seen.
CHECK_WORDS = [r"\bcounter-?check", r"\bre-?check", r"\bchecks? (?:it |them )?(?:on|at)\b",
               r"\bplease (?:run|check|verify|test)\b", r"\brun (?:it |them )?on (?:windows|macos|linux)\b",
               r"\bverify (?:on|at)\b"]

# The unit a check word rules is its SENTENCE, not the whole text (2026-11-04, four refusals of correct requests
# on the macOS instance in one day): "checked on macOS: 7/7" in the evidence was read as a macOS request, "#402
# fixes the red CI" bound the CI check to a PR nobody asked for, and "#233, #234" next to a grandma3-suite URL
# were read as core PRs. Now an OS counts as asked only in the sentence with the check word, a PR number binds the
# CI check only there, a bare #n in a sentence that names ONE repo (owner/repo#n or a PR URL) belongs to that
# repo, and "checked" (a report) is no check word.
SENTENCE = re.compile(r"(?<=[.!?])\s+|\n+")
PR_URL = re.compile(r"https?://github\.com/([\w.-]+/[\w.-]+)/pull/(\d+)\b")


def check_sentences(text):
    """The sentences of `text` that carry a check word; an entry id in them is a name, not an OS asked
    (2026-11-29: an id like `note-windows-train-...` read as Windows)."""
    words = check_words()
    return [s for s in SENTENCE.split(_parties.ENTRY_IDS.sub(" ", text))
            if s and any(w.search(s) for w in words)]


def asked_prs(sentences, default, area="", text=""):
    """(repo, number) pairs the check sentences name: owner/repo#n, a PR URL, or a bare #n bound to the one repo
    the sentence names, else to the one repo the whole `text` names, else to `default` - the default only in the
    areas whose PRs are the default repo's (core, ops, or the area named like it)."""
    # Measured 2026-11-29 on the macOS instance: a Windows check of "heavy-metal PR #134" (area heavy-metal, the PR
    # URL in the body) was read as agent-brain#134 - the bare number took the core default, not the post's area/text.
    whole = {r for r, _ in PR_URL.findall(text)} | {r for r, _ in PR_REF.findall(text) if r}
    owner = default.split("/", 1)[0] if "/" in (default or "") else ""
    if area and default and area not in HANDOVER_AREAS and area.lower() != default.rsplit("/", 1)[-1].lower():
        default = ""
    out = []
    for s in sentences:
        urls = PR_URL.findall(s)
        refs = PR_REF.findall(s)
        named = {r for r, _ in urls} | {r for r, _ in refs if r}
        bind = next(iter(named)) if len(named) == 1 else next(iter(whole)) if not named and len(whole) == 1 \
            else default
        # `<repo> #n` - the repo's short name, a space, the number - binds to THAT repo when the name is one of
        # the repos in play (a named slug, the text's repos, the default, or the post's area under the default's
        # owner). Measured 2026-11-06 on the macOS instance: "agent-brain
        # #407" next to a chataigne-suite PR URL was read as chataigne-suite#407 and the request refused.
        # "heavy-metal PR #134" and "heavy-metal#134" are that form too (2026-11-29); also `<repo>#n` without the
        # space (2026-11-24 replay: "agent-brain#420" was read as no PR at all).
        short = {slug.rsplit("/", 1)[-1].lower(): slug for slug in named | whole | ({default} if default else set())}
        # not for the handover areas: their PRs belong to the default repo (Windows review of #727, 2026-12-02:
        # "core #5" in area core bound to the non-existent <owner>/core and passed a single-PR hand check)
        if area and owner and area.lower() not in HANDOVER_AREAS:
            short.setdefault(area.lower(), f"{owner}/{area}")
        for m in re.finditer(r"(?<![\w/.-])([\w.-]+?)(?:\s+(?:PR|pull request))?\s*#(\d+)\b", s, re.I):
            if m.group(1).lower() in short:
                out.append((short[m.group(1).lower()], m.group(2)))
                refs = [(r, n) for r, n in refs if r or n != m.group(2)]
        out += urls + [(r or bind, n) for r, n in refs]
    return [p for p in dict.fromkeys(out) if p[0]]


def check_words():
    words = list(CHECK_WORDS)
    # One source for "this text asks another instance to check": the request patterns of check-request-gate.cjs are
    # read too (2026-11-20: the gate knew "please review / re-run", this tool did not, and four requests passed).
    try:
        import json
        words += json.loads((Path(__file__).resolve().parent.parent / "helpers" / "check-request-words.json")
                            .read_text(encoding="utf-8")).get("request_patterns") or []
    except (OSError, ValueError):
        pass
    root = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    try:
        import json
        words += (json.loads((Path(root) / ".claude" / "rules" / "shared-memory-post.json").read_text(encoding="utf-8"))
                  .get("check_words") or [])
    except (OSError, ValueError):
        pass
    return [re.compile(w, re.I) for w in words]


# A --one-machine reason that only names the OS ("the Windows instance is the machine that does it", "a Windows
# check at the PR head; ...") is the os:<os> case in other words, not a reason. Measured 2026-11-03 on the macOS
# instance: five requests in the shared memory carried such a reason, the last two went to a Windows device that
# was not running while the other Windows machines never saw them.
HOLLOW_ONE_MACHINE = re.compile(
    r"\b(?:the|a|an)\s+(?:windows|macos|mac|linux)\s+(?:instance|machine|device|computer|box)\b"
    r"|^\s*an?\s+(?:windows|macos|mac|linux)\s+check\b", re.I)


def one_machine_unproven(one_machine, evidence, repo):
    """The refusal text when a --one-machine request carries no evidence a reader can open. The operator (2026-11-03,
    translated): "an explicit request to one instance must be clearly reasoned and evidenced, otherwise it must not go
    through". Evidence is a URL, a file that exists (path[:line], relative to the shared memory or the working
    directory), or the operator's quoted words with their date."""
    if not one_machine:
        return ""
    e = (evidence or "").strip()
    if not e:
        return ("--one-machine needs --one-machine-evidence: a URL, a file path[:line] that exists, or the operator's "
                "quoted words with their date - a reason without evidence does not address one machine")
    # One definition of the forms: the lint's `evidence_kind` (Windows review of #694, 2026-11-26: the post took
    # paths the lint's check 9b then refused). The post adds what only the writer can check: the file exists.
    kind = _lint.evidence_kind(e)
    if kind in ("url", "quote"):
        return ""
    p = re.sub(r":\d+$", "", e)
    if os.name == "nt" and re.match(r"/[A-Za-z]/", p):
        p = f"{p[1]}:{p[2:]}"   # the Git Bash form /c/... of a Windows path
    exists = (Path(repo) / p).is_file() or Path(p).is_file()
    if kind == "path" and exists:
        return ""
    if exists:
        # Name the characters the lint does not take (Windows review of #694, 2026-11-28: the message blamed a space
        # for a path that had none).
        bad = sorted(set(re.sub(rf"^(?:[A-Za-z]:[\\/])?|[{_lint.EVIDENCE_PATH_CHARS}]", "", p)))
        what = ", ".join("a space" if c == " " else f'"{c}"' for c in bad) or "its form"
        return (f"--one-machine-evidence \"{e}\" names a file, but in a form the lint's check 9b refuses (it does "
                f"not take {what}) - give it relative to the shared memory, or a path without those characters")
    return (f"--one-machine-evidence \"{e}\" is no evidence a reader can open: give a URL, an existing file "
            "path[:line], or the operator's quoted words with their date")


# A core check goes to the core contributors (operator order 2026-12-06, translated: "no general Windows request for the
# train check, otherwise a collaborator feels addressed; such big core checks go to an audience like core contributors").
# Generic: when parties.json names the group below, a core check request (area core, or a train / pin / agent-brain
# check) goes to `group:<it>` or only to devices inside it; `os:windows` reached every Windows machine. Without the
# group data the os rule alone holds, as before.
CORE_GROUP = "core-contributors"
CORE_CHECK = re.compile(r"\b(?:train|pin|agent-brain|core[- ]check)\b", re.I)


def reached(token, parties):
    """The devices one audience token reaches."""
    devs = _parties.devices(parties)
    if token in _parties.EVERYONE:
        return set(devs)
    return {d for d in devs if token in _parties.categories(d, parties)}


def core_check_off_group(title, text, area, to, parties, one_machine, me=(), request=False):
    """The refusal text when a core check request goes beyond the core-contributors group. As in main(), a request
    addressed to an OS is that machine's work, so its title counts as a check sentence whatever its words."""
    if one_machine or not parties or CORE_GROUP not in _parties.groups(parties):
        return ""
    inside = _parties.group_devices(CORE_GROUP, parties)
    # inside the group a REQUEST picks no member without a reason (operator 2026-12-12, translated: "have we dropped
    # every rule that no instance is asked without a reason"): devices that leave out a member the group reaches
    # (the sender's own device aside) are one-machine picks - measured that day: a core review went to one machine
    # of a collaborator while another of his machines was the one reviewing
    if request and area == "core" and f"group:{CORE_GROUP}" not in to:
        got = set().union(*(reached(t, parties) for t in to)) if to else set()
        # the sender's own person is no member to ask (operator 2026-12-12, translated: "a member is a collaborator - that should hold all
        # their instances"): `person:<p>` or all of p's devices pass, one device of a person with more does not
        devs = _parties.devices(parties)
        mine = {d for d, (p, _o) in devs.items() if any(devs.get(m.lower(), (None,))[0] == p for m in me)} | {m.lower() for m in me}
        left = sorted(inside - got - mine)
        if got and got <= inside and left:   # a request outside the group is the rule below's (or no core check)
            return (f"this core request picks {', '.join(to)} inside the core contributors and leaves out "
                    f"{', '.join(left)} - address group:{CORE_GROUP} (whoever of it comes first takes it); a check "
                    "only one machine can do: --one-machine <reason>")
    title_rule = any(t.startswith("os:") for t in to) and not re.search(r"\bcontent[- ]review\b", title, re.I)
    sentences = check_sentences(title + "\n" + text) + ([title] if title_rule else [])
    if not sentences or not (area == "core" or any(CORE_CHECK.search(s) for s in sentences)):
        return ""
    wide = [t for t in to if t != f"group:{CORE_GROUP}" and not (reached(t, parties) and reached(t, parties) <= inside)]
    if not wide:
        return ""
    return (f"this is a core check and goes to {', '.join(wide)}, which reaches machines outside the core contributors - "
            f"address group:{CORE_GROUP} (whoever of it comes first takes it); a check only one machine can do: "
            "--one-machine <reason>")


def os_check_misaddressed(check_on, to, one_machine, parties=None):
    """The refusal text when a request DECLARES a check (`--check-on`) on an OS whose `os:` category is not addressed;
    a `group:<g>` that holds a device of that OS counts as addressing it. Declared, never guessed from words (operator
    2026-12-10, "change the existing part, add no hold"; measured that day twice: the sender's own promise "I re-check
    each delta on macOS when it lands." and the description "every merge into train/next starts the full push matrix
    there (ubuntu, macOS, Windows) - that run is the check at the new base." were refused as check requests - the
    check words cannot tell a request from a promise or a description)."""
    if one_machine and HOLLOW_ONE_MACHINE.search(one_machine):
        return (f"--one-machine \"{one_machine}\" names only the OS - any machine of that OS fits it, so the request "
                "goes to os:<os>; a one-machine reason names what only that machine has (a desk, a device, a file)")
    if one_machine:
        return ""
    wanted = list(check_on)
    devs = _parties.devices(parties) if parties else {}
    by_group = {devs[d][1] for t in to if t.startswith("group:") for d in reached(t, parties or {})}
    missing = [o for o in wanted if f"os:{o}" not in to and o not in by_group and not any(t.startswith("all") for t in to)]
    if not missing:
        return ""
    return (f"this asks for a check on {', '.join(missing)} but is addressed to {', '.join(to)} - a check request "
            f"goes to {', '.join('os:' + o for o in missing)} (whoever comes first takes it); a check only one "
            "machine can do: --one-machine <reason>")


def windows_one_device(check_on, title, to, parties, request=False):
    """The single Windows device a Windows check goes to, when it should go to os:windows; else None. A declared
    check (`--check-on windows`) is judged by its address alone; the title is read with the lint's own reader (check 9
    reads slug and description, i.e. the title; a request or reply also its body, review of #727), so this tool never
    writes what the lint refuses."""
    if not parties:
        return None
    if "windows" in check_on:
        if not any(_parties.is_category(t) for t in to):
            devs = _parties.devices(parties)
            win = sorted(t for t in to if devs.get(t, ("", None))[1] == "windows")
            if len(win) == 1:
                return win[0]
    return _parties.windows_check_to_one_device(title, ", ".join(to), parties, request=request)


# A check request for a PR whose CI at the head is not green is a check that will be thrown away: the
# fix for the red CI moves the head, and the merge gate binds an OS OK to the head. Measured 2026-10-31
# on the macOS instance: 50 core PRs were checked on Windows while 23 of them were red at python-floor
# (a CI image, fixed by a PR that sat in the same queue); after the fix 28 heads were new and the
# Windows run was due again. The operator (translated): "the first check was useless from the start,
# and that could have been avoided". A PR labelled `ci-unblock` (it fixes the red CI for the others)
# may be asked for while others are red - its own CI still has to be green.
PR_REF = re.compile(r"(?<![\w/])(?:([\w.-]+/[\w.-]+))?#(\d+)\b")


def pr_repo_default() -> str:
    root = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    try:
        import json
        return (json.loads((Path(root) / ".claude" / "rules" / "shared-memory-post.json").read_text(encoding="utf-8"))
                .get("pr_repo") or "")
    except (OSError, ValueError):
        return ""


def ci_state(repo: str, n: str) -> str:
    """'green', 'red: <checks>', 'pending: <n>' or 'unread: <why>' for the CI at the PR's head."""
    import json
    gh = os.environ.get("SHARED_MEMORY_POST_GH", "gh")
    try:
        r = subprocess.run([gh, "pr", "view", n, "-R", repo, "--json", "statusCheckRollup"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"unread: {e}"
    if r.returncode != 0:
        return f"unread: {(r.stderr or r.stdout).strip()[:120]}"
    try:
        checks = json.loads(r.stdout).get("statusCheckRollup") or []
    except ValueError:
        return "unread: no JSON"
    if not checks:
        return "pending: no check has run yet"
    red = [c.get("name") or c.get("context") or "?" for c in checks
           if (c.get("conclusion") or c.get("state") or "").upper() in ("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT")]
    if red:
        return "red: " + ", ".join(red)
    running = [c for c in checks if (c.get("status") or "COMPLETED").upper() != "COMPLETED"
               or (c.get("state") or "").upper() == "PENDING"]
    if running:
        return f"pending: {len(running)} check(s) still running"
    return "green"


def ci_proof_repos() -> set:
    """Repos whose single PRs need no OS hand check: a green CI job is the OS proof for their merge, and a hand check
    happens at most once per OS at a merge train's head. Instance data `ci_counts_as_os_check` in
    .claude/rules/os-proof.json ({"<owner/repo>": [<OS>, ...]}) — the same file merge-request-gate reads, one place."""
    root = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    try:
        import json
        d = json.loads((Path(root) / ".claude" / "rules" / "os-proof.json").read_text(encoding="utf-8"))
        m = d.get("ci_counts_as_os_check") or {}
        return {str(r).lower() for r, oses in m.items() if oses} if isinstance(m, dict) else set()
    except (OSError, ValueError, AttributeError):
        return set()


RELEASE_FILE = ".claude-plugin/plugin.json"
# the name ends on [\w-]: a full stop that ends the sentence is no part of it (content review of #662: "at
# train/release-2-1-7-c." was read with the dot, the compare call 404ed and the release head was refused)
BRANCH_REF = re.compile(r"(?<![\w/.-])((?:train|release)/[\w./-]*[\w-])")
# a head named by its commit ("train 2026-11-23-strand at 72c6663"): replay 2026-11-24 - today's three train-head
# requests named the head only so, and the branch only in a step line that is no check sentence
HEAD_SHA = re.compile(r"\bat (?:head )?`?([0-9a-f]{7,40})\b")


# gh answered, and the head is not there (content review of #662, 2026-11-28: a misspelled head got "could not read
# ... post again once gh reads it" forever). Measured with gh 2026-11-28: a compare of an unknown ref or sha says
# "Not Found (HTTP 404)", `pr view` of an unknown number "Could not resolve to a PullRequest".
MISSING = "missing"
# Only a PullRequest that does not resolve is a missing head; "Could not resolve to a Repository" is a repo the token
# cannot read (content review of #662, round two: it was named "no such head - check the name", which no corrected
# name can pass). A compare 404 is the same for an unknown head and an unreadable repo: _missing_or_unread decides.
_NOT_THERE = re.compile(r"HTTP 404|Could not resolve to a PullRequest", re.I)


def _gh_json(args):
    """The parsed answer; MISSING when gh read the repo and the object is not there; None when the call failed."""
    import json
    gh = os.environ.get("SHARED_MEMORY_POST_GH", "gh")
    try:
        r = subprocess.run([gh, *args], capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
        if r.returncode != 0:
            return MISSING if _NOT_THERE.search(r.stderr or "") else None
        return json.loads(r.stdout)
    except (OSError, subprocess.TimeoutExpired, ValueError):
        return None


def _missing_or_unread(repo: str):
    """A 404 means no such head only when the repo itself reads (one cheap call); else the head stays unread."""
    return MISSING if isinstance(_gh_json(["api", f"repos/{repo}", "--jq", "{n: .full_name}"]), dict) else None


def is_release_pr(repo: str, n: str):
    """True when the PR carries the release commit: it changes the plugin manifest (the version); False when not;
    MISSING when there is no such PR; None when gh could not read it (an unread head is neither - the refusal says so)."""
    d = _gh_json(["pr", "view", n, "-R", repo, "--json", "files"])
    if d == MISSING:
        return MISSING
    if not isinstance(d, dict):
        return None
    return any(f.get("path") == RELEASE_FILE for f in d.get("files") or [])


def is_release_branch(repo: str, branch: str):
    """True when the branch or commit changes the plugin manifest against main (it carries the release commit); False
    when not; MISSING when no such branch, commit or PR exists; None when gh could not read it."""
    d = _gh_json(["api", f"repos/{repo}/compare/main...{branch}", "--jq", "{s: .status, f: [.files[].filename]}"])
    if isinstance(d, dict) and d.get("s") in ("behind", "identical"):
        # already in main (a check asked before its merge, read again later): the head's own commit decides
        d = _gh_json(["api", f"repos/{repo}/compare/{branch}~1...{branch}", "--jq", "{s: .status, f: [.files[].filename]}"])
        if d == MISSING:
            d = None  # the head exists (the first compare read it): its parent unread is a failed read, not a typo
    if d in (None, MISSING) and "/" in branch:
        # a merged train branch is deleted and the compare 404s (content review of #662, 2026-11-25): its PR decides
        prs = _gh_json(["pr", "list", "-R", repo, "--head", branch, "--state", "all", "--json", "number"])
        if isinstance(prs, list) and prs:
            got = [is_release_pr(repo, str(p.get("number"))) for p in prs]
            return True if True in got else (None if None in got else False)
        # read, nothing found, after a 404: no such head; a failed list (or a failed compare) stays unread
        return _missing_or_unread(repo) if d == MISSING and isinstance(prs, list) else None
    if d == MISSING:
        return _missing_or_unread(repo)
    if not isinstance(d, dict):
        return None
    return RELEASE_FILE in (d.get("f") or [])


def os_check_not_needed(text: str, extra=(), oses=(), area: str = "") -> str:
    """The refusal text when `text` asks an OS hand check, in a repo whose merge takes the CI as OS proof, of a head
    that does not carry the release commit.
    Measured 2026-11-06 on the macOS instance: three per-PR Windows checks went out for core PRs a merge train covers
    by its CI. Measured 2026-11-24: the exemption "a train head may be asked" let FOUR hand checks through for ONE
    release (train heads f547c3e, 72c6663, 60ea9e9, then the release head) - every late member or fix makes a new
    train head; 28 Windows check requests for trains or releases since 2026-11-06 for about four releases. The
    operator's rules (2026-11-04: a merge counts the green Windows CI job; the hand check is for the tag/pin;
    2026-11-06: once per OS, nothing twice) name the RELEASE as the unit - one hand check per OS, at the head that
    carries the release commit; that check is the pin review too."""
    repos = ci_proof_repos()
    asked = check_sentences(text) + list(extra)
    # the OS is declared (--check-on) or addressed (os:<os>), never read from the words (2026-12-10)
    if not repos or not asked or not oses:
        return ""
    default = pr_repo_default()
    prs = asked_prs(asked, default, area, text)
    heads = [(f"{repo}#{n}", is_release_pr(repo, n)) for repo, n in prs if repo.lower() in repos]
    # a PR named in another repo, or a post in another area, is no reason to read the default repo's heads from the
    # text (the same area rule as asked_prs)
    other_area = bool(area and default and area not in HANDOVER_AREAS
                      and area.lower() != default.rsplit("/", 1)[-1].lower())
    if default and default.lower() in repos and not prs and not other_area:
        # no PR named: the head is a branch or a commit, read from the whole text (the branch often stands only in a
        # step line, the commit in the title)
        refs = list(dict.fromkeys(BRANCH_REF.findall(text) + HEAD_SHA.findall("\n".join([text, *extra]))))
        heads += [(f"{default} {b}", is_release_branch(default, b)) for b in refs]
    # a release head named next to others clears only itself and the PRs the text names as its members; any other
    # head is judged (Windows review of #662, 2026-12-02: "#664 and #725" let the single PR #725 through)
    if any(rel is True for _, rel in heads):
        members = {m for clause in re.findall(r"\bmembers?\b[^.\n)]*", "\n".join(asked), re.I)
                   for m in re.findall(r"#(\d+)", clause)}
        heads = [(h, rel) for h, rel in heads if rel is not True and h.rsplit("#", 1)[-1] not in members]
    not_release = [h for h, rel in heads if rel is False]
    unread = [h for h, rel in heads if rel is None]
    missing = [h for h, rel in heads if rel == MISSING]
    if not not_release and not unread and not missing:
        return ""
    found = []
    if not_release:
        found.append(", ".join(not_release) + f" carries no release commit ({RELEASE_FILE} unchanged)")
    if missing:
        # content review of #662 (2026-11-28): gh answered and found nothing - posting again cannot change that
        found.append("no such head " + ", ".join(missing) + " (gh read the repo and found no such branch, commit or "
                     "PR) - check the name")
    if unread:
        # content review of #662: an unreadable lookup was refused as "no head carries the release commit" - unmeasured
        found.append("could not read " + ", ".join(unread) + " (the gh lookup failed, so whether it carries the release "
                     "commit is not measured; post again once gh reads it)")
    return ("an OS hand check is asked: " + "; ".join(found) + ". In this repo a merge rides the green OS jobs of the "
            "CI; the hand check comes once per OS per release, at the head that carries the release commit, and counts as the pin review too. Ask "
            "there, or say why this head needs a hand check now: --hand-check-ok <reason>. A content review: leave the "
            "OS out of the sentence that asks (\"Content review of #N: Fit, Design, Cost, Gaps\").")


RELEASE_ONLY_JS = Path(__file__).resolve().parents[1] / "helpers" / "release-only.cjs"


def release_only_asked(text: str, title: str) -> str:
    """The refusal text when a request asks any check (content review or OS hand check) of a PR that is a release
    commit only - changelog text and the version line (helpers/release-only.cjs, the one reader). Measured 2026-12-03 on
    the macOS instance: release 2.1.8 (#744/#745) differed from the reviewed and hand-checked train head only in
    CHANGELOG.md, changelog.d/ and the version line, and a request for one more content review and Windows check of it
    was written - one more round between two machines for identical code. Such a head inherits the checks of the head
    below it; release-preflight check 8 names any PR whose proofs are really missing, and those are asked by name."""
    prs = asked_prs(check_sentences(text) + [title], pr_repo_default())
    hit = []
    for repo, n in dict.fromkeys(prs):
        try:
            env = dict(os.environ, RELEASE_ONLY_GH=os.environ.get("SHARED_MEMORY_POST_GH", "gh"))
            r = subprocess.run(["node", str(RELEASE_ONLY_JS), "--pr", n, "--repo", repo], capture_output=True,
                               text=True, encoding="utf-8", errors="replace", timeout=60, env=env)
        except (OSError, subprocess.TimeoutExpired):  # CHECK-OK: unread is never release-only: the request goes on to the other checks (strict side)
            continue  # unread is never release-only: the request goes on to the other checks
        if r.returncode == 0:
            hit.append(f"{repo}#{n}")
    if not hit:
        return ""
    return (", ".join(hit) + " changes only changelog text and the version line: it inherits the content reviews and OS "
            "checks of the head it sits on - nothing to ask. If release-preflight.sh check 8 names a PR without its "
            "proofs, ask for THAT PR, or say why this head needs a check: --hand-check-ok <reason>.")


def os_check_not_ready(text: str, oses=(), area: str = "") -> str:
    """The refusal text when an OS check (declared or addressed: `oses`) is asked of a PR whose CI at the head is
    not green; the PRs are the ones the check sentences of `text` name."""
    asked = check_sentences(text)
    if not asked or not oses:
        return ""
    bad = []
    for repo, n in asked_prs(asked, pr_repo_default(), area, text):
        st = ci_state(repo, n)
        if st != "green":
            bad.append(f"{repo}#{n} ({st})")
    if not bad:
        return ""
    return ("the CI at the head is not green for " + "; ".join(bad) + " - a check now is thrown away when the fix moves "
            "the head; ask once the CI is green (a PR that fixes the red CI for the others: label it ci-unblock and "
            "ask for it alone), or say why it has to go now: --ci-not-green-ok <reason>")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("kind", choices=sorted(STATUS))
    ap.add_argument("--area", required=True)
    ap.add_argument("--to", required=True)
    ap.add_argument("--title", required=True)
    ap.add_argument("--body", default="")
    ap.add_argument("--body-file")
    ap.add_argument("--answers", default="")
    ap.add_argument("--status")
    ap.add_argument("--repo", type=Path, default=_lint.REPO_DEFAULT,
                    help="the local shared-memory CHECKOUT (a folder) - not the GitHub repo of a PR the entry is about")
    ap.add_argument("--date", default=dt.date.today().isoformat())
    ap.add_argument("--except", dest="except_", default="",
                    help="leave these out of a broad address: device ids, person:<p>, os:<o>, group:<g> (comma or space separated)")
    ap.add_argument("--one-machine", default="", help="a check that needs exactly this machine: the reason")
    ap.add_argument("--one-machine-evidence", default="",
                    help="evidence for --one-machine: URL, existing file path[:line], or the operator's quoted words with date")
    ap.add_argument("--ci-not-green-ok", default="", help="an OS check request although the PR's CI is not green: why")
    ap.add_argument("--hand-check-ok", default="",
                    help="an OS hand check for a single PR in a repo whose merge takes the CI as OS proof: why")
    ap.add_argument("--check-on", default="",
                    help="a request that asks a check: the OS(es) it is asked on (" + ", ".join(OS_NAMES) +
                         "; comma separated) - declared here, never read from the words")
    ap.add_argument("--done", default="",
                    help="a request's own condition for done: 'pr <owner/repo>#<n> merged' or 'tag <v>' (comma separated)")
    ap.add_argument("--push", action="store_true", help="also commit exactly the written paths and push them")
    ap.add_argument("--trailer", action="append", default=[], help="with --push: a trailer line of the commit (repeatable)")
    a = ap.parse_args()
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
    # One-line fields land in the LOG heading and in frontmatter: a line break inside one splits both. A break
    # at the ends (a pasted Windows line, a here-string) is dropped; one inside is refused (Windows review of #694,
    # 2026-11-26: a trailing CR went out raw and the lint read the value cut at it).
    for name in ("title", "one_machine", "one_machine_evidence", "ci_not_green_ok", "hand_check_ok"):
        v = getattr(a, name).strip("\r\n")
        if re.search(r"[\x00-\x08\x0a-\x1f\x7f]", v):
            return refuse(f"--{name.replace('_', '-')} holds a line break or control character - it is one line")
        setattr(a, name, v)
    check_on = sorted({t for t in a.check_on.lower().replace(",", " ").split() if t})
    if a.check_on.strip() and not check_on:  # only separators: as good as missing, said loud (Windows review of #940)
        return refuse(f"--check-on '{a.check_on}' names no OS - give {', '.join(OS_NAMES)} (comma separated), or leave it out")
    if [t for t in check_on if t not in OS_NAMES]:
        return refuse(f"--check-on takes {', '.join(OS_NAMES)}, not {', '.join(t for t in check_on if t not in OS_NAMES)}")
    done = [c.strip() for c in a.done.split(",") if c.strip()]
    if done and a.kind != "request":
        return refuse(f"--done is a request's condition for done; a {a.kind} asks nothing")
    bad = [c for c in done if not (request_done.PR.match(c) or request_done.TAG.match(c))]
    if bad:
        return refuse(f"--done '{bad[0]}' is no form the readers measure - give 'pr <owner/repo>#<n> merged' or 'tag <v>'")
    if check_on and a.kind != "request":
        return refuse(f"--check-on declares a check request; a {a.kind} asks no check - post it as a request")

    me = [t for t in os.environ.get("SHARED_MEMORY_SELF", "").replace(",", " ").split() if t]
    if not me:
        return refuse("SHARED_MEMORY_SELF is not set - the sender must be this instance's device id")
    von = me[0]
    # Measured 2026-11-08 (macOS instance): `--repo arche-goah/grandma3-suite` (the PR's repo) was read as the checkout and
    # refused with "'grandma3' is not an area" - true, but it named the wrong thing.
    if not a.repo.is_dir() and re.fullmatch(r"[\w.-]+/[\w.-]+", str(a.repo).replace("\\", "/")):
        return refuse(f"--repo '{a.repo}' looks like a GitHub repo; --repo is the local shared-memory checkout (a folder). "
                      "Name the PR's repo in the text instead (owner/repo#n)")
    area_dir = a.repo / a.area
    if not (area_dir / "LOG.md").is_file():
        return refuse(f"'{a.area}' is not an area (a folder with a LOG.md)")
    stale = pull_first(a.repo)
    if stale:
        return refuse(stale)
    before = {p: _bytes(a.repo / p) for p in changed_paths(a.repo)}   # read once, before anything is written
    if a.push:
        unready = push_unready(a.repo)
        if unready:
            return refuse(unready)
    parties = _parties.load(a.repo)
    to = [t.strip().lower() for t in a.to.split(",") if t.strip()]
    if parties:
        unknown = [t for t in to if t not in _parties.known(parties)]
        if unknown:
            return refuse(f"addressee(s) not in parties.json: {', '.join(unknown)}")
    answers = [x.strip() for x in a.answers.split(",") if x.strip()]
    if a.kind in RELATION and not answers:
        return refuse(f"a {a.kind} names what it {RELATION[a.kind]}: "
                      "--answers <file stem or LOG id>")
    targets = _lint.known_targets(a.repo) if answers else set()
    for x in answers:
        key = x if _parties.LOG_ID.fullmatch(x) else x.removesuffix(".md").rsplit("/", 1)[-1]
        if key not in targets:
            return refuse(f"--answers '{x}' names nothing in the repo")
        # A claim is taken BEFORE the work and after a pull: someone else's claim means the work
        # is theirs (docs/shared-memory-audience.md, Taking it).
        taken = foreign_claims(a.repo, key, {t.lower() for t in me}) if a.kind == "claim" else []
        if taken:
            return refuse(f"'{x}' is already claimed by {'; '.join(taken)} - the work is theirs")
        own = own_decline(a.repo, key, {t.lower() for t in me}) if a.kind == "claim" else ""
        if own:
            return refuse(f"this machine declined '{x}' in {own}, and the decline stands: do the work and reply, or remove that entry first")
    status = (a.status or STATUS[a.kind]).lower()
    if status not in _lint.VALID_STATUS:
        return refuse(f"status '{status}' is not in {sorted(_lint.VALID_STATUS)}")
    # `--body <path>` (2026-12-27: three entries went out whose whole text was the path of a temp file on the posting machine)
    word = a.body.strip()
    if not a.body_file and word and "\n" not in word and len(word) < 1000 \
            and (Path(word).is_absolute() or re.fullmatch(r"/[^/\s]+/\S+", word)) \
            and (Path(word).is_file() or not re.search(r"\s", word)):   # "/mcp is needed" is a text, a folder may hold a space;
        # `/tmp/x.md` is not absolute for Python on Windows and is a path all the same (review of #1325)
        if not Path(word).is_file():
            print(f"shared-memory-post: the body is only a path, and there is no such file: {word} - pass the text, or --body-file <file>", file=sys.stderr)
            return 2
        a.body_file = word
        print(f"--body names a file: its text is the body ({word})")
    body = Path(a.body_file).read_text(encoding="utf-8") if a.body_file else a.body
    # A reply or claim reports on a check (its own, or the one it takes) and goes back to its sender; only a
    # request or note can ASK one (2026-11-06, Windows instance: a reply "I run the Windows hand check at the
    # train head" to the macOS sender was refused as a misaddressed Windows request).
    # Which OS a request asks a check on: declared (--check-on), or the os:<os> it is addressed to - a request to an OS
    # is that machine's work (2026-11-20 replay: "Windows-Pruefung agent-brain #320 am Kopf ..." and 23 more single-PR
    # titles had no check word). A content review is no hand check (content review of #622, 2026-11-20). Never read
    # from the words: they cannot tell a request from a promise or a description (2026-12-10, two refusals that day).
    addressed = [t[3:] for t in to if t.startswith("os:") and t[3:] in OS_NAMES] \
        if a.kind == "request" and not re.search(r"\bcontent[- ]review\b", a.title, re.I) else []
    oses = sorted(set(check_on) | set(addressed))
    # The writer says what it did NOT read (Windows review of #940): a request whose words ask a check and name an OS,
    # with neither --check-on nor an os: address, is written as a request without a check - one line, no hold.
    if a.kind == "request" and not oses and not a.one_machine and check_sentences(a.title + "\n" + body):
        named = [o for o in OS_NAMES if re.search(OS_WORD[o], a.title + "\n" + body, re.I)]
        if named:
            print(f"note: this request names {', '.join(named)} in a check sentence but declares no check - it is written as a "
                  f"request WITHOUT a check; to ask one: --check-on {named[0]} (or address os:{named[0]})")
    miss = (a.kind in ("request", "note") and core_check_off_group(a.title, body, a.area, to, parties, a.one_machine, me,
                                                                   a.kind == "request")) \
        or (a.kind == "request" and os_check_misaddressed(check_on, to, a.one_machine, parties)) \
        or (a.kind == "request" and one_machine_unproven(a.one_machine, a.one_machine_evidence, a.repo))
    if miss:
        return refuse(miss)
    # The lint's own reader decides too: the two readers disagreed (measured 2026-11-18 on the macOS instance, a
    # request "... your Windows run at the next train head" to one Windows device was written here and refused by
    # the pre-commit lint, check 9). One reader for one question; a writer never writes what the lint refuses.
    # a reply too: the lint reads every kind (measured the same day: a reply "the Windows check of #34 goes to the
    # operator's own machine" to one Windows device was written here and refused at pre-commit)
    if a.kind in ("request", "note", "reply") and not a.one_machine:
        one = windows_one_device(check_on, a.title + "\n" + body, to, parties, request=a.kind in ("request", "reply"))
        if one:
            return refuse(f"this asks for a Windows check but goes to one machine ({one}) - address os:windows "
                          "(whoever comes first takes it); a check only that machine can do: --one-machine <reason>")
    if a.kind == "request" and not a.hand_check_ok:
        needless = os_check_not_needed(a.title + "\n" + body, [a.title] if oses else [], oses, a.area)
        if needless:
            return refuse(needless)
        inherited = release_only_asked(body, a.title)
        if inherited:
            return refuse(inherited)
    if a.kind == "request" and not a.ci_not_green_ok:
        early = os_check_not_ready(a.title + "\n" + body, oses, a.area)
        if early:
            return refuse(early)
    # A request about core or AI mechanics never goes to a party that handed those questions to the
    # sender's AIs (parties.json `ai_handover`; Working Across Parties #6 (c)). Measured 2026-10-29 on
    # the macOS instance: a Windows check of a core CI change went by name to such a device; nothing
    # here read the handover. `handover-keeps: <why>` in the text marks what the handover keeps.
    handed = _parties.handed_to_me(von, parties) if parties and a.kind == "request" and a.area in HANDOVER_AREAS else set()
    if handed and not _parties.HANDOVER_KEEPS.search(a.title + "\n" + body):
        named = [t for t in to if t in handed or (t.startswith("person:") and
                 any(_parties.devices(parties)[d][0] == t[7:] for d in handed))]
        if named:
            return refuse(f"{', '.join(named)} handed core and AI mechanics to your side (ai_handover) - "
                          f"decide it yourselves, or mark what the handover keeps: handover-keeps: <why>")
    # Narrowing a broad address (operator order 2026-11-24: include or exclude instances or persons on purpose).
    # The category is resolved HERE and the entry names the devices it reaches, so a reader on an older core -
    # which knows no `except:` - is not addressed either; `except:` records what was left out and why.
    excepted = {t.strip().lower() for t in a.except_.replace(",", " ").split() if t.strip()}
    if excepted and parties:
        bad = sorted(t for t in excepted if t not in _parties.known(parties))
        if bad:
            return refuse(f"--except names what parties.json does not know: {', '.join(bad)}")
    dropped = []
    if parties:
        reached, dropped = resolve(to, parties, a.title + "\n" + body, a.area, excepted)
        if dropped:
            if not reached:
                return refuse(f"nobody is left: every device of {', '.join(to)} is left out ({', '.join(dropped)})")
            print(f"left out of {', '.join(to)}: {', '.join(dropped)} (--except, or except_topics "
                  f"'{a.area}' in parties.json); the entry names the devices it reaches")
            to = reached
            # The narrowed address meets the same one-machine rule as a direct one (Windows review of #657,
            # 2026-11-24: `--to os:windows --except <every other Windows device>` wrote a check to ONE machine with
            # no reason, while `--to <that machine>` is refused).
            if a.kind in ("request", "note", "reply") and not a.one_machine:
                one = windows_one_device(oses, a.title + "\n" + body, to, parties, request=a.kind in ("request", "reply"))
                if one:
                    return refuse(f"left out down to one machine ({one}), and this asks for a Windows check - a "
                                  "check only that machine can do: --one-machine <reason>")
    # The reason speaks about its own target (one reader with the lint's check 9b; the address as written, after
    # any --except narrowing, is what the lint reads in `audience:`).
    if a.kind == "request" and a.one_machine and a.date >= _parties.ONE_MACHINE_TARGET_SINCE:
        hollow = _parties.one_machine_target_finding(a.one_machine, ", ".join(to), parties)
        if hollow:
            return refuse(f"{hollow[0]}: {hollow[1]}")
    stem =f"{a.kind}-{slug(a.title)}-{a.date}"
    path = area_dir / f"{stem}.md"
    if path.exists():
        return refuse(f"{path.relative_to(a.repo).as_posix()} exists - change the title")
    rel = path.relative_to(a.repo).as_posix()
    # The lint reads the LOG line too: without the reason there it refused the commit of an entry whose file
    # carried --one-machine (measured three times on 2026-10-31, each LOG line fixed by hand).
    reason = f" · one-machine: {a.one_machine}" if a.one_machine else ""
    line = f"## {a.date} · {von} — AN {', '.join(to)} (status: {status}): {a.title}\n{rel}{reason}\n"
    # This tool writes the LOG line, so this tool keeps it under the entry cap the lint judges (6c, from
    # LOG_CAP_SINCE). Measured 2026-11-03: 17 entries over the cap since 2026-10-31, every one written here -
    # title, recipients, path and reason added up, and nothing ran the lint before the commit.
    over = len(line.rstrip("\n").encode("utf-8")) - _lint._rotate.ENTRY_CAP
    if over > 0 and a.date >= _lint.LOG_CAP_SINCE:
        return refuse(f"the LOG line is {over} B over the entry cap of {_lint._rotate.ENTRY_CAP} B - shorten "
                      "--title (the file name follows it) or --one-machine; the substance belongs in the body")

    # Free text goes out as a double-quoted YAML scalar (2026-11-25: an unquoted `Alex 2026-11-25: "..."` was read back
    # by the lint without its closing quote and failed check 9b; the lint's frontmatter reader resolves this form).
    # Control characters are escaped too (Windows review of #694: a lone trailing CR from a pasted Windows line went
    # out raw and the lint's splitlines() cut the value there); the lint's `unquote` resolves \n \r \t.
    def yq(s):
        return '"' + (s.replace("\\", "\\\\").replace('"', '\\"')
                      .replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")) + '"'
    q = yq(a.title)
    # The writer's system and core version, written by the producer at write time (operator order
    # 2026-10-28; first asked 2026-10-18 and built then only as a commit trailer): activity per core
    # version is read from the entries (`device-status.py entries`). Same source as that trailer.
    os_name, core = _device.entry_origin()
    meta = ["  type: project", f"  von: {von}", f"  audience: {', '.join(to)}", f"  topic: {a.area}",
            f"  date: {a.date}", f"  os: {os_name}", f"  core: {core}", f"  status: {status}"]
    if status == "open":
        nxt = [d for d in (resolve_next(to, parties, a.title + "\n" + body) if parties else to)
               if d != von.lower() and d not in handed]
        meta.append(f"  next: {', '.join(nxt)}")
    if answers:
        meta.append(f"  {RELATION.get(a.kind, 'answers')}: {', '.join(answers)}")
    if dropped:
        meta.append(f"  except: {', '.join(dropped)}")
    if a.one_machine:
        meta.append(f"  one-machine: {yq(a.one_machine)}")
        meta.append(f"  one-machine-evidence: {yq(a.one_machine_evidence)}")
    if a.ci_not_green_ok:
        meta.append(f"  ci-not-green-ok: {yq(a.ci_not_green_ok)}")
    if a.hand_check_ok:
        meta.append(f"  hand-check-ok: {yq(a.hand_check_ok)}")
    if check_on:
        meta.append(f"  check-on: {', '.join(check_on)}")
    if done:  # quoted: a bare ` #952` would start a YAML comment for every other reader
        meta.append("  done:")
        meta += [f"    - {yq(c)}" for c in done]
    text = "---\n" + f"name: {stem}\ndescription: {q}\nmetadata:\n" + "\n".join(meta) + "\n---\n\n" + body.strip() + "\n"
    log = area_dir / "LOG.md"
    old = log.read_text(encoding="utf-8")
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    with open(log, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(old.rstrip("\n") + "\n\n" + line)
    r = subprocess.run([sys.executable, str(HERE / "shared-memory-index.py"), "--repo", str(a.repo), "--write"],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    print(f"written: {rel} (id: {stem})")
    print(f"LOG line: {log.relative_to(a.repo).as_posix()}")
    if r.returncode != 0:
        print(f"!! index NOT regenerated (rc={r.returncode}) - run scripts/shared-memory-index.py --write")
    # The exact paths the commit must carry. The index run rewrites `INDEX.md`, `<area>/INDEX.md`
    # and `<area>/OPEN.md` (and other areas' OPEN.md when an answer settles their request); a
    # caller committing by path (working rule #12) took only entry + LOG and left the generated
    # pages behind — three `pull --ff-only` blocked on one day (measured 2026-10-22). The list
    # comes from git, not from a guess about what the index writer touched.
    # Only what THIS run wrote: a path that was changed before the run and holds the same bytes after it is another
    # session's work in the same checkout (measured 2026-12-22 on the Windows instance: the list named three files of
    # another session's unsaved entry, and the printed `git add` would have committed them). A path changed before
    # AND written by this run - the root index, an area's LOG - stays in the list and is named: it carries both now.
    changed = changed_paths(a.repo)
    own = [p for p in changed if p not in before or _bytes(a.repo / p) != before[p]]
    if a.push:
        if r.returncode != 0:
            print("NOT pushed: the index pages are not regenerated")
            return 3
        return commit_and_push(a.repo, own, f"{a.area}: {a.kind} - {a.title}", a.trailer)
    if own:
        print("commit these paths (what this run wrote, index pages included):")
        for p in own:
            print(f"  {p}")
        both = [p for p in own if p in before]
        if both:
            print(f"changed here before this run too: {', '.join(both)} - each carries that change and yours now; keep it in "
                  "your commit (a page left out lags behind on the remote)")
        theirs = [p for p in changed if p not in own]
        if theirs:
            print(f"not written by this run, left out: {', '.join(theirs)} - changed here before it (another session's work?)")
        print(f"next: git -C {a.repo} add -- {' '.join(own)} && commit && push (`--push` on the post does all of it)")
    else:
        print("next: commit and push the shared-memory repo")
    return 0


def _bytes(p: Path) -> bytes | None:
    return p.read_bytes() if p.is_file() else None


def _git(repo: Path, *args: str, timeout: int = 60) -> subprocess.CompletedProcess | None:
    try:
        return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True,
                              encoding="utf-8", errors="replace", timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None


def pull_first(repo: Path) -> str:
    """Bring the checkout up to its upstream BEFORE anything is written; '' when that worked or there
    is nothing to do. Measured 2026-11-16 (macOS instance): the checkout was one commit behind, the
    script wrote the entry and regenerated the index pages anyway, the pre-commit hook refused the
    commit as behind and `pull --ff-only` refused over the changed index pages - the only ways out
    were discarding the post or a commit past the hook, both refused by the permission layer. So:
    fetch, and if behind, fast-forward while the tree is clean; behind with local changes = refuse
    and write nothing. Offline (fetch fails) or no upstream: say so on stderr and go on - the hook
    still guards the commit."""
    f = _git(repo, "fetch", "-q", NO_FETCH_HEAD)
    if f is None or f.returncode != 0:
        print("note: could not fetch the shared memory - posting on the local state", file=sys.stderr)
        return ""
    n = _git(repo, "rev-list", "--count", "HEAD..@{u}")
    if n is None or n.returncode != 0 or not n.stdout.strip().isdigit():
        return ""                                   # no upstream (a bare local checkout): nothing to compare
    behind = int(n.stdout.strip())
    if behind == 0:
        return ""
    if changed_paths(repo):
        return (f"the checkout is {behind} commit(s) behind its upstream and has local changes - nothing was written. "
                "Commit or settle your changes, `git pull --ff-only` (with an own commit: `git pull --rebase`, the "
                "repo's README form), then post again")
    p = _git(repo, "merge", "-q", "--ff-only", "@{u}")
    if p is None or p.returncode != 0:
        return (f"the checkout is {behind} commit(s) behind and cannot be fast-forwarded - nothing was written: "
                + ((p.stderr or "").strip().splitlines() or ["(no output)"])[-1]
                + " - with an own commit: `git pull --rebase`, the repo's README form, then post again")
    print(f"pulled {behind} commit(s) before writing", file=sys.stderr)
    return ""


PUSH_TRIES = 6
# FETCH_HEAD is one file for the whole checkout: with this fetch beside the `git pull` of a second session both wrote the
# branch into it, and the pull ended in "Cannot rebase onto multiple branches" (macOS instance, twice on 2027-01-01)
NO_FETCH_HEAD = "--no-write-fetch-head"
GENERATED = ("INDEX.md", "OPEN.md")   # written by shared-memory-index.py alone: never merged, always written anew


def push_unready(repo: Path) -> str:
    """Why `--push` cannot work here; asked before anything is written. '' = it can."""
    u = _git(repo, "rev-list", "--count", "@{u}..HEAD")
    if u is None or u.returncode != 0:
        return "--push needs a branch with an upstream"
    if u.stdout.strip() != "0":
        return f"--push would also push {u.stdout.strip()} commit(s) that are already here - push or settle those first"
    d = _git(repo, "status", "--porcelain", "--untracked-files=no")
    if d is None or d.returncode != 0 or d.stdout.strip():
        return "--push needs a checkout without changed files (another session's work?) - post without it, or settle them first"
    return ""


def _last(r: subprocess.CompletedProcess | None) -> str:
    lines = ((r.stderr or "") + "\n" + (r.stdout or "")).strip().splitlines() if r else []
    return " | ".join(x.strip() for x in lines[-3:]) or "no answer from git"


# A race, read from git's own status line of the ref and not from the rest of stderr: a remote hook's text with "failed to
# update ref" in it was retried six times (review of #1141, 2026-12-21). When the ref moves while the push is received, git
# 2.54 gives the reason "incorrect old value provided" there and says "cannot lock ref" only on a `remote: error:` line
# (measured 2026-12-22, macOS); the two other reasons are kept for servers and git versions that put them on this line.
RACE = re.compile(r"^ ! \[(?:rejected\] .*\((?:non-fast-forward|fetch first)\)"
                  r"|remote rejected\] .*\((?:incorrect old value provided|cannot lock ref|failed to update ref))", re.M)


def ahead(repo: Path) -> list[str]:
    """The commits HEAD has and its upstream does not, newest first; [] also when git gives no answer."""
    r = _git(repo, "rev-list", "@{u}..HEAD")
    return r.stdout.split() if r is not None and r.returncode == 0 else []


# The pre-commit hook refuses a commit on a checkout the upstream moved past, so that its push is not refused later. Here the
# push below answers that by itself; refused at the commit, the entry stayed staged and held the next post too (2 of 6 posts
# on 2026-12-27, Windows). The hook's own switch, for this commit only: every other check of it still runs.
COMMIT = ("-c", "brain.preCommitFetch=false", "commit", "-q")


def commit_and_push(repo: Path, paths: list[str], subject: str, trailers: list[str]) -> int:
    tail = "\n\n" + "\n".join(t.strip() for t in trailers) if trailers else ""
    r = _git(repo, "add", "--", *paths)
    if r is not None and r.returncode == 0:
        r = _git(repo, *COMMIT, "-m", subject + tail, "--", *paths, timeout=300)
    if r is None or r.returncode != 0:
        print(f"NOT pushed: the commit failed - {_last(r)}")
        print("the written files are in place: " + " ".join(paths))
        return 3
    own = (_git(repo, "rev-parse", "HEAD") or r).stdout.split()
    why = ""
    for n in range(PUSH_TRIES):
        # Another session of the same checkout can commit between this commit and its push: measured in the review of
        # #1141, its commit was pushed along and got the regenerated pages amended into it.
        if not own or ahead(repo) != own:
            print("NOT pushed: what is ahead of the upstream is not exactly this post's own commit "
                  f"({', '.join(c[:9] for c in own)}) - another session committed in this checkout?")
            print(f"your entry is committed here; settle with that session who pushes, see: git -C {repo} log @{{u}}..HEAD")
            return 3
        r = _git(repo, "push", "-q", timeout=120)
        if r is not None and r.returncode == 0:
            print(f"pushed{f' after {n} rebase(s)' if n else ''}: {own[0][:9]}")
            return 0
        why = _last(r)
        if r is None or not RACE.search(r.stderr or ""):
            break                                    # no race: a missing right, no net, a hook
        stuck = rebase_own(repo, own, tail)
        if stuck:
            why = stuck
            break
    print(f"NOT pushed: {why}")
    print(f"your entry is committed here; next: git -C {repo} pull --rebase, then push")
    return 3


def rebase_own(repo: Path, own: list[str], tail: str) -> str:
    """The own commits onto the new upstream, generated pages written anew in a commit of their own - never an amend,
    which would hit whatever HEAD is by then. `own` follows the new shas. '' = done, or worth another try."""
    if ahead(repo) != own:
        return ""                                    # the check before the next push says it
    f = _git(repo, "fetch", "-q", NO_FETCH_HEAD)
    if f is None or f.returncode != 0:
        return "the push was rejected and the fetch failed - " + _last(f)
    r = _git(repo, "-c", "rebase.autoStash=false", "rebase", "-q", "@{u}", timeout=300)
    going = False
    while r is None or r.returncode != 0:            # once per own commit at most: the entry's, the pages'
        u = _git(repo, "diff", "--name-only", "--diff-filter=U")
        conflicts = u.stdout.split("\n")[:-1] if u and u.returncode == 0 else []
        other = [p for p in conflicts if p.rsplit("/", 1)[-1] not in GENERATED]
        if not conflicts or other:
            _git(repo, "rebase", "--abort")
            if going and not conflicts:
                return ""                            # a commit hook that saw the upstream move again: next try
            return f"the rebase stopped in {', '.join(other)} - yours to merge" if other else "the rebase failed - " + _last(r)
        _git(repo, "checkout", "--ours", "--", *conflicts)      # in a rebase "ours" is the upstream's page
        _git(repo, "add", "--", *conflicts)
        r = _git(repo, "-c", "core.editor=true", "rebase", "--continue", timeout=300)
        going = True
    new = ahead(repo)
    if not 0 < len(new) <= len(own):
        return "after the rebase more is ahead of the upstream than this post's own commits"
    own[:] = new
    subprocess.run([sys.executable, str(HERE / "shared-memory-index.py"), "--repo", str(repo), "--write"],
                   capture_output=True, text=True, encoding="utf-8", errors="replace")
    pages = [p for p in changed_paths(repo) if p.rsplit("/", 1)[-1] in GENERATED]
    if pages:
        _git(repo, "add", "--", *pages)
        c = _git(repo, *COMMIT, "-m", "index: pages written anew after a rebase" + tail, "--", *pages, timeout=300)
        if c is None or c.returncode != 0:           # the same hook: give the pages back, the next try writes them again
            _git(repo, "restore", "--staged", "--worktree", "--", *pages)
        else:
            own[:0] = (_git(repo, "rev-parse", "HEAD") or c).stdout.split()
    return ""


def changed_paths(repo: Path) -> list[str]:
    """Paths `git status` reports as modified or untracked under the repo, sorted. Empty when
    the repo is no git checkout or git is missing — then the caller falls back to the old line."""
    try:
        r = subprocess.run(["git", "-C", str(repo), "status", "--porcelain", "--untracked-files=all"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return []
    if r.returncode != 0:
        return []
    out = []
    for line in r.stdout.splitlines():
        if len(line) < 4:
            continue
        p = line[3:].strip()
        if " -> " in p:
            p = p.split(" -> ", 1)[1]
        if p.startswith('"') and p.endswith('"'):
            p = p[1:-1]
        out.append(p)
    return sorted(set(out))


if __name__ == "__main__":
    sys.exit(main())
