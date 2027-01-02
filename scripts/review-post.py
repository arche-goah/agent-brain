#!/usr/bin/env python3
"""review-post.py - the ONE writer of a review comment: content review, OS OK, findings, release member verdicts.

    review-post.py <owner/repo> <pr> --head <the head sha you read> --kind content|os|content+os|release|deep
        --verdict approve|changes-requested --model <model id> --details-file <file>
        [--os macOS|Windows|Linux]                            (kinds os, content+os)
        [--fit T --design T --cost T --gaps T]                (kinds content, content+os, release, deep)
        [--finding <builder> blocking|non-blocking <what>]... (any kind)
        [--member <n> approve|changes-requested <reason>]...  (kind release: one per member)
        (kind deep: the building side's own deep read of its high-risk PR, by a fresh agent - the merge gate of a suite asks it)
        [--answers <request stem>[,<stem>]]                    (shared-memory requests this review answers)
        [--replaces <comment url>]                            (a second verdict of this instance at the same head)
    review-post.py <owner/repo> <pr> --head <sha> --claim     (first step of a review: say that this session reads it)
        [--texts-file <json>]   the label texts, findings and member lines from a file, in place of those flags:
                                {"fit": T, "design": T, "cost": T, "gaps": T,
                                 "findings": [{"builder": B, "blocking": true|false, "what": T}],
                                 "members": [{"n": N, "verdict": "approve"|"changes-requested", "reason": T}]}

--texts-file (2026-12-23, measured on the Windows instance, docs/os-traps.md OS-27): a review of a gate that reads
commands quoted the forms it had probed in --finding, and Windows refused to start this script - twice, as "Access is
denied" at process creation, with the antivirus log naming the command line as the thing it found. A review's prose
is data, but as a flag it is part of a command, and what scans commands reads it as one. From a file nothing of it
stands on the command line. One place only: the file beside a text flag is refused, and so is a key the writer does
not know - a misspelt `findings` would otherwise drop every finding and let an approve through.

--answers (2026-12-17, measured on the Windows instance: five review requests stayed open in the shared memory for two
days although every review was posted at the PR's head - the review went to GitHub, the request was never closed, and
each start report named them as "your move" again). Each stem must be a file in the shared-memory checkout
(SHARED_MEMORY_REPO or ~/Projects/brain-shared-memory); the writer then prints a second line, the shared-memory-post.py
reply that closes them, addressed to the request's `von:` in its area.

The thread is read before anything is written (2027-01-01, Windows instance: two sessions of one device reviewed #1339 at
one head under one key; the second verdict, against the first, came six minutes after the merge, and by the key the
later one counts). A review of this instance at the same head and of the same kind refuses the write and is named;
--replaces <its url> is the deliberate second verdict. A merged PR is said, not refused: reading a member after its
merge is the rolling review. --claim prints the post line of a claim comment in the form scripts/review-duty.cjs reads,
plus the session; it is refused on a head that has moved and while another session's claim at that head is younger than CLAIM_MIN minutes.
Only comments of the logged-in account with the own key count; an unreadable thread is said and holds nothing.

It WRITES the body next to the details file (`<details>.review.md`) and PRINTS the post line
`gh pr comment <n> -R <repo> --body-file <f>`; the session runs that line itself. It never posts: the text guards
(public-text-guard, instance-key-gate) read only the command the tool runs (the reason scripts/post-os-ok.sh gives).

WHY (operator order 2026-12-11, translated: "the form of a review must not block all the time; often there was a full
content review and OK, but the comment was not in exactly the required form and everything blocked - a safe way that
opens no hole but works reliably"). Measured that night by the Windows instance: three clean reviews held by prose
readers (a PR number read as a finding count; "our two findings" read as open; a Cost line under 25 characters) and two
holes (#970: request forms read as an OS OK; #979: "OK requested" read as an OK). The writer checks the form ONCE, at
write time, with the gate's own rules, and puts the result in one machine-readable line, the review block
(helpers/review-block.cjs) - the readers trust that line instead of re-reading the prose.

What it refuses, each with its fix: a missing or too short Fit / Design / Cost / Gaps line (the gate's `missing()`,
called through `node helpers/review-block.cjs labels`, so the rules have one source), a model that is no family of
pr-risk.json `tiers`, a finding without a builder, a member line with a reason under 10 characters, an approve that
still carries a blocking finding or a changes-requested member, no head, no instance key, a review of the poster's own
PR, an OS-only post on another instance's PR (content-review-gate CHECK 3b asks it for the content lines), details
that carry their own label, Model, Verdict, finding, review-block or instance-key line. The body is read back through the
block reader before it is written: what it parses must be what was asked.

--head is the head the reviewer READ (7 to 40 hex), named by the caller and never taken from the PR at write time
(2026-12-22, measured on the Windows instance over one review run: 3 of 72 reviews named a head nobody had read - the
writer took the PR's head of the moment, and a merge of the base had landed between the read and the post). It is
checked against the PR's BRANCH read with `git ls-remote` (as post-os-ok.sh); the body names that head in full. A PR
that moved since is refused, and the refusal names the command that shows what came in. The key comes from
scripts/instance_key.py (SHARED_MEMORY_SELF); without one nothing is written.
Fixture seams: REVIEW_POST_DRY=1 prints the body and takes --head as given, unchecked; REVIEW_POST_LIVE_HEAD stands in
for the live head, REVIEW_POST_THREAD (a JSON file) for the thread; REVIEW_POST_AUTHOR_KEY sets the PR author's key (`none` = no key).
Exit 0 = body written and the post line printed, 2 = refused or could not run.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import instance_key  # noqa: E402 - the one key reader
import json_file  # noqa: E402 - the one JSON reader (BOM-safe)

KINDS = ["content", "os", "content+os", "release", "deep"]
CONTENT_KINDS = ["content", "content+os", "release"]
LABEL_KINDS = [*CONTENT_KINDS, "deep"]   # the kinds that carry Fit / Design / Cost / Gaps
OSES = ["macOS", "Windows", "Linux"]
LABELS = ["Fit", "Design", "Cost", "Gaps"]
OWN_LINE_RX = re.compile(r"^\s*(?:[-*>]\s*)*(?:\*\*)?(fit|design|cost|gaps|model|verdict)(?:\*\*)?(?:\s*\([^)\n]*\))?\s*:", re.I | re.M)
MARK_RX = re.compile(r"<!--\s*(?:review|instance-key|os-review):", re.I)
HELP_LABEL = {
    "Fit": "what already does this (rule, gate, script, skill); duplicate, extension or contradiction; right place",
    "Design": "right object and level; a second copy of a rule; a simpler way; what it couples",
    "Cost": "how often it runs, what it adds to context or a run, what it weakens",
    "Gaps": "what you fed it to break it (inputs, edge cases, bypasses) and what came out",
}


def die(lines):
    for line in lines:
        print(f"review-post: {line}", file=sys.stderr)
    sys.exit(2)


def run(args, stdin=None):
    try:
        r = subprocess.run(args, input=stdin, capture_output=True, text=True, encoding="utf-8", timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout if r.returncode == 0 else None


def node_cli(cmd, text):
    """helpers/review-block.cjs <cmd> on `text`: its JSON answer, or a refusal when node cannot run it."""
    node = shutil.which("node")
    out = run([node, os.path.join(ROOT, "helpers", "review-block.cjs"), *cmd], text) if node else None
    if out is None:
        die(["node could not run helpers/review-block.cjs - the label rules and the block reader live there; nothing written"])
    return json.loads(out)


def tiers():
    try:
        cfg = json_file.load(os.path.join(ROOT, "pr-risk.json"), {})
    except json_file.Unreadable as e:
        die([f"{e} - the model families are read there; nothing written"])
    return [str(t).lower() for t in (cfg or {}).get("tiers", [])]


def pr_view(repo, pr, fields):
    out = run(["gh", "pr", "view", pr, "-R", repo, "--json", fields])
    try:
        return json.loads(out) if out else None
    except ValueError:
        return None


def live_head(repo, pr):
    v = pr_view(repo, pr, "headRefName,isCrossRepository")
    if not v:
        # gh gave no answer. The pull ref could still be read, but it can stand one push behind the branch
        # (post-os-ok.sh, 2026-10-31), and a head behind would refuse a correct --head as moved (review of #1212).
        return ""
    ref = f"refs/heads/{v['headRefName']}" if not v.get("isCrossRepository") and v.get("headRefName") else f"refs/pull/{pr}/head"
    out = run(["git", "ls-remote", f"https://github.com/{repo}", ref]) or ""
    if not out and ref != f"refs/pull/{pr}/head":
        # A merged PR whose branch was deleted: GitHub keeps its last head under refs/pull/<n>/head, the head a
        # rolling member review names (content-review.md "Rolling"; measured 2026-12-14 on 34 train/next members).
        out = run(["git", "ls-remote", f"https://github.com/{repo}", f"refs/pull/{pr}/head"]) or ""
    return out[:40].lower()


CLAIM_MIN = 120   # as claim_ttl_minutes of review-duty.cjs


def own_thread(repo, pr, key):
    """(state, this instance's comments, oldest first) of the PR; (None, []) when unreadable, said once."""
    seam = os.environ.get("REVIEW_POST_THREAD")
    v = json_file.load(seam) if seam else pr_view(repo, pr, "state,comments")
    if not v:
        print(f"review-post: the thread of {repo}#{pr} is unreadable - not checked for an earlier review or claim of this instance", file=sys.stderr)
        return None, []
    return v.get("state"), [c for c in v.get("comments") or [] if c.get("viewerDidAuthor") and instance_key.key_in(c.get("body") or "") == key]


def own_reviews(comments, head):
    """The review blocks among them at this head: [(kind, verdict, comment)]."""
    out = []
    for c in comments:
        b = node_cli(["parse"], c["body"]) if "<!-- review:" in c["body"] else None
        if b and str(b.get("head", "")).startswith(head):
            out.append((b["kind"], b["verdict"], c))
    return out


def claim(argv):
    """--claim: the first step of a review. Writes the claim comment, prints its post line."""
    ap = argparse.ArgumentParser(prog="review-post.py --claim")
    ap.add_argument("repo")
    ap.add_argument("pr")
    ap.add_argument("--head", required=True)
    ap.add_argument("--claim", action="store_true")
    a = ap.parse_args(argv)
    head, key = a.head.lower(), instance_key.self_key()
    errs = []
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", a.repo) or not re.fullmatch(r"\d+", a.pr) or not re.fullmatch(r"[0-9a-f]{7,40}", head):
        errs.append("give OWNER/REPO, the PR number and the head sha you are going to read (7 to 40 hex)")
    if not key:
        errs.append("no instance key (SHARED_MEMORY_SELF unset?) - nothing written")
    if errs:
        die(errs)
    me = re.sub(r"[^\w-]", "", os.environ.get("CLAUDE_CODE_SESSION_ID", ""))[:8] or "unknown"
    live = (os.environ.get("REVIEW_POST_LIVE_HEAD") or live_head(a.repo, a.pr)).lower()
    if live and not live.startswith(head):   # unreadable = not checked: the review itself is refused on a moved head
        errs.append(f"--head {head[:12]} is not the head of {a.repo}#{a.pr} (that is {live[:12]} now) - read and claim that one")
    if not live:
        print(f"review-post: the head of {a.repo}#{a.pr} is unreadable - not checked whether it has moved", file=sys.stderr)
    _, mine = own_thread(a.repo, a.pr, key)
    for kind, verdict, c in own_reviews(mine, head):
        errs.append(f"this instance has reviewed {head[:7]} already: {kind}, {verdict}, {c.get('url')}")
    for c in mine:
        m = re.search(r"<!--\s*review-duty-claim:\s*([0-9a-f]{7,40})\s*-->", c["body"], re.I)
        who = re.search(r"<!--\s*claim-session:\s*([\w-]+)\s*-->", c["body"])
        if not m or m.group(1)[:7].lower() != head[:7] or (who and who.group(1) == me != "unknown"):
            continue
        age = (datetime.now(timezone.utc) - datetime.fromisoformat(c["createdAt"].replace("Z", "+00:00"))).total_seconds() / 60
        if age < CLAIM_MIN:
            errs.append(f"another session of this instance reads {head[:7]} since {c['createdAt']}: {c.get('url')} - leave it to that one")
    if errs:
        die(errs)
    path = Path(tempfile.mkdtemp(prefix="review-claim-")) / "claim.md"
    path.write_bytes((f"This instance reads head {head[:7]} now (session {me}); the review comment follows here.\n"
                      f"<!-- review-duty-claim: {head[:7]} -->\n<!-- claim-session: {me} -->\n<!-- instance-key: {key} -->\n").encode())
    print("review-post: claim written - post it with this line, run directly so the text guards see it:")
    print(f"gh pr comment {a.pr} -R {a.repo} --body-file {path.as_posix()}")
    return 0


def texts_from_file(a):
    """--texts-file: put the file's label texts, findings and member lines where the flags would have put them, so
    every check below reads them unchanged. Returns the refusals; the file is the one place or it is not used."""
    flags = [f"--{lab.lower()}" for lab in LABELS if getattr(a, lab.lower())]
    flags += [f for f, got in (("--finding", a.finding), ("--member", a.member)) if got]
    if flags:
        return [f"--texts-file beside {', '.join(flags)} - give the texts in ONE place, the file or the flags"]
    try:
        t = json_file.load(a.texts_file)
    except json_file.Unreadable as e:
        return [f"--texts-file: {e}"]
    if not isinstance(t, dict):
        return [f"--texts-file '{a.texts_file}' is missing or holds no JSON object - see the usage for its keys"]
    errs = []
    keys = [lab.lower() for lab in LABELS] + ["findings", "members"]
    if set(t) - set(keys):
        errs.append(f"--texts-file: unknown key(s) {', '.join(sorted(set(t) - set(keys)))} - the keys are {', '.join(keys)}")
    for lab in LABELS:
        v = t.get(lab.lower(), "")
        if not isinstance(v, str):
            errs.append(f"--texts-file: '{lab.lower()}' is not a text")
        else:
            setattr(a, lab.lower(), v)
    rows = {"findings": (a.finding, {"builder": str, "blocking": bool, "what": str}),
            "members": (a.member, {"n": (int, str), "verdict": str, "reason": str})}
    for name, (into, shape) in rows.items():
        got = t.get(name, [])
        for i, row in enumerate(got if isinstance(got, list) else [None], 1):
            # every key, each of its type: a finding without `blocking`, or with the word "false", must not count as non-blocking
            if not isinstance(row, dict) or set(row) != set(shape) or isinstance(row.get("n"), bool) \
                    or not all(isinstance(row[k], kind) for k, kind in shape.items()):
                errs.append(f"--texts-file: {name} entry {i} is not an object of exactly {', '.join(shape)} "
                            f"({'blocking is true or false, ' if name == 'findings' else ''}the rest texts)")
            elif name == "findings":
                into.append([row["builder"], "blocking" if row["blocking"] else "non-blocking", row["what"]])
            else:
                into.append([str(row["n"]), row["verdict"], row["reason"]])
    return errs


def main():
    if "--claim" in sys.argv[1:]:
        return claim(sys.argv[1:])
    ap = argparse.ArgumentParser(prog="review-post.py", description="Write a review comment with its review block.")
    ap.add_argument("repo")
    ap.add_argument("pr")
    ap.add_argument("--head", default="", help="the head sha you read and judged, 7 to 40 hex")
    ap.add_argument("--kind", required=True, choices=KINDS)
    ap.add_argument("--verdict", required=True, choices=["approve", "changes-requested"])
    ap.add_argument("--model", required=True)
    ap.add_argument("--os", choices=OSES)
    ap.add_argument("--details-file", required=True)
    for label in LABELS:
        ap.add_argument(f"--{label.lower()}", default="")
    ap.add_argument("--finding", nargs=3, action="append", default=[], metavar=("BUILDER", "BLOCKING", "WHAT"))
    ap.add_argument("--member", nargs=3, action="append", default=[], metavar=("N", "VERDICT", "REASON"))
    ap.add_argument("--answers", default="", help="shared-memory request stem(s) this review answers, comma separated")
    ap.add_argument("--texts-file", default="", help="a JSON file with the label texts, findings and member lines, in place of their flags")
    ap.add_argument("--replaces", default="", help="url of this instance's own review at the same head that this one replaces on purpose")
    a = ap.parse_args()

    errs = texts_from_file(a) if a.texts_file else []
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", a.repo):
        errs.append(f"repo '{a.repo}' is not OWNER/REPO")
    if not re.fullmatch(r"\d+", a.pr):
        errs.append(f"PR '{a.pr}' is not a number")
    content = a.kind in LABEL_KINDS
    # details: present, and no line the writer writes itself
    details = ""
    try:
        with open(a.details_file, "rb") as fh:
            details = fh.read().decode("utf-8-sig").replace("\r\n", "\n").strip()
    except OSError:
        pass
    if not details:
        errs.append(f"details file '{a.details_file}' missing or empty - say what was read and run, above the block")
    m = OWN_LINE_RX.search(details)
    if m:
        errs.append(f"the details carry their own `{m.group(1)}:` line - give it as --{m.group(1).lower()} (labels) or drop it "
                    "(Model and Verdict are written from --model and --verdict); a second one would be read by the old prose readers")
    if re.search(r"\*\*finding(?:\s+\d+)?\s*\(builder", details, re.I):
        errs.append("the details carry a finding line - give each as --finding <builder> blocking|non-blocking <what>, so the "
                    "block counts it")
    if MARK_RX.search(details):
        errs.append("the details carry a review, os-review or instance-key marker - remove it; the writer adds the one block and the key")
    # model: a known family
    fams = tiers()
    if not re.fullmatch(r"[a-z0-9][\w.-]*", a.model, re.I) or not any(f in a.model.lower() for f in fams):
        errs.append(f"--model '{a.model}' names no family of pr-risk.json tiers ({', '.join(fams)}) - write the model this review "
                    "ran on as the transcript records it, e.g. claude-opus-5-5")
    # os
    if "os" in a.kind and not a.os:
        errs.append(f"--kind {a.kind} needs --os macOS|Windows|Linux - the system this review ran on")
    if "os" not in a.kind and a.os:
        errs.append(f"--os is only for --kind os or content+os (this is {a.kind})")
    # labels: the gate's own rules, through node
    labels = "\n".join(f"{lab}: {getattr(a, lab.lower()).strip()}" for lab in LABELS if getattr(a, lab.lower()).strip())
    if content:
        for lab in node_cli(["labels", a.kind], labels):
            got = getattr(a, lab.lower()).strip()
            why = ("missing" if not got else "an empty word" if re.fullmatch(r"(?i)(n/?a|none|ok(ay)?|fine|lgtm|looks good|-+|yes|no)\.?", got)
                   else "the same answer as another label" if sum(1 for x in LABELS if getattr(a, x.lower()).strip().lower() == got.lower()) > 1
                   else f"too short ({len(got)} characters)")
            errs.append(f"--{lab.lower()} is {why} - give a real answer, at least 25 characters, or a no with its reason "
                        f"('None at run time.'); it answers: {HELP_LABEL[lab]}")
    elif labels:
        errs.append(f"--kind {a.kind} carries no content lines - use --kind content+os for an OS review with a content review")
    # findings
    findings = []
    for builder, blocking, what in a.finding:
        if not builder.strip() or builder.strip() in ("-", "?"):
            errs.append(f"finding '{what[:60]}' has no builder - name who builds the fix (e.g. 'PR author', 'the Windows instance')")
        if blocking not in ("blocking", "non-blocking"):
            errs.append(f"finding '{what[:60]}': the second value is '{blocking}' - write blocking or non-blocking")
        if len(what.strip()) < 10:
            errs.append(f"finding by '{builder}': say what it is (at least 10 characters)")
        findings.append((builder.strip(), blocking == "blocking", what.strip()))
    n_block = sum(1 for f in findings if f[1])
    if a.verdict == "approve" and n_block:
        errs.append(f"approve with {n_block} blocking finding(s) - mark them non-blocking, or write --verdict changes-requested")
    # members
    members = []
    for n, v, reason in a.member:
        if not re.fullmatch(r"\d+", n):
            errs.append(f"member '{n}' is not a PR number")
        if v not in ("approve", "changes-requested"):
            errs.append(f"member #{n}: '{v}' - write approve or changes-requested")
        if len(reason.strip()) < 10:
            errs.append(f"member #{n}: the reason '{reason.strip()}' is under 10 characters - say what was judged")
        members.append((n, v, reason.strip()))
    if a.kind == "release" and not members:
        errs.append("--kind release needs one --member <n> approve|changes-requested <reason> per member of the train")
    if a.kind != "release" and members:
        errs.append(f"--member is only for --kind release (this is {a.kind})")
    if len({n for n, _, _ in members}) != len(members):
        errs.append("a member is named twice - one line per member")
    if a.verdict == "approve" and any(v == "changes-requested" for _, v, _ in members):
        errs.append("approve while a member says changes-requested - write --verdict changes-requested")
    # key and author
    key = instance_key.self_key()
    if not key:
        errs.append("no instance key (SHARED_MEMORY_SELF unset?) - the readers count only a text that carries one; nothing written")
    author = os.environ.get("REVIEW_POST_AUTHOR_KEY")
    if author is None:
        body = (pr_view(a.repo, a.pr, "body") or {}).get("body")
        author = instance_key.key_in(body) if body is not None else None
        if body is None:
            print(f"review-post: the body of {a.repo}#{a.pr} is unreadable - not checked whether this is your own PR", file=sys.stderr)
    author = None if author in (None, "", "none") else author.lower()
    if key and a.kind == "deep" and author != key and not (author and node_cli(["same-party", key, author], "")):
        errs.append(f"{a.repo}#{a.pr} is not your own PR - the deep read of a high-risk PR is the building side's; yours is --kind content")
    if key and author == key and a.kind in CONTENT_KINDS:
        errs.append(f"{a.repo}#{a.pr} carries your own instance key - a content review of your own PR is not counted; "
                    "ask the other instance (an own OS check: --kind os; the deep read of your own high-risk PR: --kind deep)")
    if key and author and author != key and a.kind == "os":
        errs.append(f"{a.repo}#{a.pr} is another instance's PR - an OS review there carries the content review too "
                    "(content-review-gate CHECK 3b): --kind content+os with --fit/--design/--cost/--gaps")
    # head: the one the reviewer read, checked against the PR as it stands now
    dry = os.environ.get("REVIEW_POST_DRY") == "1"
    head = a.head.strip().lower()
    if not re.fullmatch(r"[0-9a-f]{7,40}", head):
        # Said together with every other error, not after them. And no command for "the PR's head now": pasting its
        # answer is the old defect with a flag in front (both: review of #1212).
        errs.append(f"--head '{a.head}' is no sha - name the head you READ and judged, 7 to 40 hex: the commit you checked "
                    "out or diffed (git rev-parse HEAD there), not the PR's head of this moment")
    elif not errs and not dry:
        live = (os.environ.get("REVIEW_POST_LIVE_HEAD") or live_head(a.repo, a.pr)).lower()
        if not live:
            errs.append(f"the head of {a.repo}#{a.pr} is unreadable (network, gh login, branch not pushed?) - nothing written")
        elif not live.startswith(head):
            # Three causes, one refusal: the writer cannot tell them apart without a second read, the caller can.
            cmp = f"gh api repos/{a.repo}/compare/{{}}...{{}} -q '.commits[].commit.message, .files[].filename'"
            errs.append(f"--head {head[:12]} is not the head of {a.repo}#{a.pr} (that is {live[:12]} now) - nothing written. "
                        f"New commits since you read it: {cmp.format(head, live)} shows what came in. It shows nothing: the "
                        f"branch was moved back or rewritten, and {cmp.format(live, head)} shows what was taken out. It "
                        "fails: the sha you gave is not in the repo (mistyped?). Read the difference, then give the head "
                        "you have read")
        else:
            head = live
    if not errs and not re.fullmatch(r"[0-9a-f]{40}", head):
        errs.append(f"no full head sha for {a.repo}#{a.pr} ('{head}') - a verdict names the head it judged in full")
    # the thread: an own review at this head of the same kind, and a merge that came meanwhile
    if not errs and not dry:
        state, mine = own_thread(a.repo, a.pr, key)
        same = [r for r in own_reviews(mine, head) if r[0] == a.kind or {r[0], a.kind} <= set(CONTENT_KINDS)]
        if same and a.replaces != same[-1][2].get("url"):
            _, verdict, c = same[-1]
            errs.append(f"this instance has reviewed {head[:7]} already ({verdict}, {c.get('createdAt')}): {c.get('url')} - by the key the later "
                        "verdict counts. Another session's? Post what yours adds as a plain comment, without a verdict. Meant to replace it: "
                        f"--replaces {c.get('url')}")
        elif a.replaces and not same:
            errs.append(f"--replaces {a.replaces}: no such review of this instance at {head[:7]}")
        if state == "MERGED":
            print(f"review-post: {a.repo}#{a.pr} is merged already - a finding needs a follow-up PR, and changes-requested holds the next release",
                  file=sys.stderr)
    # answers: each request must exist in the shared-memory checkout; its area and author address the closing reply
    asked = [x.strip() for x in a.answers.split(",") if x.strip()]
    closing = []
    if asked:
        shared = Path(os.environ.get("SHARED_MEMORY_REPO") or Path.home() / "Projects" / "brain-shared-memory")
        for stem in asked:
            # a file stem only: a glob character or a path would match another request (review of #1103, macOS instance)
            if not re.fullmatch(r"[A-Za-z0-9._-]+", stem) or stem.startswith("."):
                errs.append(f"--answers '{stem}': not a file stem - give the request's file name without folder and .md")
                continue
            hits = sorted(shared.glob(f"*/{stem}.md")) if shared.is_dir() else []
            if not hits:
                errs.append(f"--answers '{stem}': no such request in {shared.as_posix()} - give the file stem as the start report names it")
                continue
            von = re.search(r"^\s*von:\s*(\S+)", hits[0].read_text(encoding="utf-8-sig"), re.M)
            if not von:
                errs.append(f"--answers '{stem}': the request names no `von:` - the closing reply would have no addressee")
                continue
            closing.append((hits[0].parent.name, von.group(1), stem))
        if len({c[0] for c in closing}) > 1:
            errs.append("--answers names requests in more than one area - one review post closes requests of one area")
    if errs:
        die(errs)

    # the body: details, the lines old readers read, the block, the key
    out = [details, ""]
    if a.kind == "deep":
        out.insert(0, f"Deep read by the side that built this (a fresh reviewer agent without the session's context, high risk): {a.verdict}.\n")
    for builder, blocking, what in findings:
        out.append(f"**Finding (builder: {builder}{'' if blocking else ', non-blocking'}) - {what}**")
    for n, v, reason in members:
        out.append(f"- #{n}: {v} - {reason}")
    if content:
        out += [f"{lab}: {getattr(a, lab.lower()).strip()}" for lab in LABELS]
    if a.os:
        word = "OK" if a.verdict == "approve" else "FAIL"
        out.append(f"**{a.os} {word} at head `{head[:7]}`** (the {a.os} instance).")
        out.append(f"<!-- os-review: os={a.os} verdict={'ok' if a.verdict == 'approve' else 'fail'} head={head} -->")
    out.append(f"Model: {a.model}")
    out.append(f"Verdict: {'approve' if a.verdict == 'approve' else 'changes requested'} at {head}")
    mem = ",".join(f"{n}:{'a' if v == 'approve' else 'c'}" for n, v, _ in members) or "-"
    out.append(f"<!-- review: kind={a.kind} verdict={a.verdict} head={head} model={a.model} os={a.os or '-'} "
               f"findings={n_block} members={mem} -->")
    out.append(f"<!-- instance-key: {key} -->")
    text = "\n".join(out) + "\n"

    # read it back: the block must say what was asked, the labels must count
    got = node_cli(["parse"], text)
    want = {"kind": a.kind, "verdict": a.verdict, "head": head, "model": a.model, "os": a.os, "findings": n_block, "key": key,
            "members": {n: ("a" if v == "approve" else "c") for n, v, _ in members} or None}
    if not got or any(got.get(k) != v for k, v in want.items()):
        die([f"the written body does not read back as asked (read: {got}) - nothing written; report this as a writer defect"])
    if content and node_cli(["labels", a.kind], text):
        die(["the written body loses a content line when read back - nothing written; report this as a writer defect"])

    base = os.path.splitext(a.details_file)[0]
    path = base + ".review.md"
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    if dry:
        sys.stdout.write(text)
        return 0
    print(f"review-post: body written to {path} - post it with this line, run directly so the text guards see it:")
    print(f"gh pr comment {a.pr} -R {a.repo} --body-file {path}")
    if closing:
        to = ",".join(sorted({c[1] for c in closing if c[1]}))
        word = "approve" if a.verdict == "approve" else "changes requested"
        run = Path(sys.executable).as_posix()
        # a quoted path in front is a call in Bash and a mere text in PowerShell: quoted only where it has to be
        plain = re.fullmatch(r"[\w./:+-]+", run)
        print("review-post: then close the request(s) in the shared memory with this line (the review alone leaves them open"
              + ("" if plain else "; in PowerShell put `& ` in front") + "):")
        print((run if plain else f"\"{run}\"") + f" \"{(Path(HERE) / 'shared-memory-post.py').as_posix()}\" reply --area {closing[0][0]} --to {to} "
              f"--title \"Review {a.repo}#{a.pr}: {word} at {head[:8]}\" "
              f"--body \"Review of {a.repo}#{a.pr} posted on the PR: {word} at {head}.\" "
              f"--answers {','.join(c[2] for c in closing)} --status answered")
    return 0


if __name__ == "__main__":
    sys.exit(main())
