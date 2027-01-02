#!/usr/bin/env python3
"""release-scope.py - what ONE release carries, written down before it is cut, and checked before it closes.

WHY (operator 2026-11-06, translated: "what does it take for this to finally work reliably - the trains do not
solve it; you keep running CI individually and do not wait with pins and releases until everything is together").
Measured the same day on the macOS instance for beta 2.1.4: sixteen PRs each got their own lint and CI, the train
was rebuilt three times, and the train was closed (the Windows hand check requested) while the same instance still
had two own branches in work and two operator-released items unbuilt; the operator found them afterwards. Nothing
said what the release was meant to hold, so nothing could say that something was missing.

NO SCOPE BEFORE A PIN IS DUE (operator 2026-11-12, translated: "As long as no pin is acutely due, the train is
collected. How do you come to say now what will be in the train in maybe several days and automatically exclude
everything else? That is exactly the opposite of how we want to work."). Measured the same day on the macOS
instance: `open 2.1.6` ran right after a train merge with no pin or tag due; from then on the release was an opt-in
list, leaving anything out needed the operator's word, and the freeze gate held every new core branch outside it -
an early scope turned "the train is open" into "the train is closed". So: while no scope is open (the NORMAL state)
the train collects - every mature item rides along by default, there is no member list and no exclusion. `open`
starts a scope only when a pin/tag is acutely due, and only with the operator's quoted word naming that release:
    --operator-word '"<the operator's words>" <YYYY-MM-DD>'   (the form of RELEASE_EARLY_OK / RELEASE_SCOPE_EXCLUDE_OK;
                                                              at least three words inside the quote marks)
The word is stored in the scope file; a scope without it (opened before this rule) does not hold new branches.

The scope is a file in the INSTANCE that cuts the release (a core script's own folder is not the brain):
    <brain>/.claude-state/release-scope.json
    {"version": "2.1.4", "repo": "agent-brain", "status": "open"|"closed", "opened": "YYYY-MM-DD",
     "operator_word": "\"<their words>\" YYYY-MM-DD",
     "items": ["agent-brain#433", "feat/x", "<ledger id>"], "excluded": {"<item>": "<reason>"},
     "head": "<40-hex sha of the cut>", "branch": "train/next"}      (head/branch only after `cut`)
An item is a ledger id, `<repo>#<n>` (or `#<n>`) or a branch name.

    release-scope.py open <version> --operator-word W [--repo NAME]
                                                     start the scope when the pin is due (helpers/release-freeze-gate.cjs
                                                     then holds new core branches that are not in it)
    release-scope.py add <item> [<item> ...]          in this release
    release-scope.py exclude <item> <reason ...>      deliberately not in this release, with the reason; needs
                                                     RELEASE_SCOPE_EXCLUDE_OK='"<operator's words>" <YYYY-MM-DD>'
    release-scope.py cut <sha> [--branch train/next]  the cut: the release commit's full sha on the collecting branch
                                                     (release path train/next, 2026-12-09); from then on the freeze gate
                                                     holds only pushes to that branch, no new branches or PRs elsewhere
    release-scope.py show
    release-scope.py check --core-clone DIR [--version X.Y.Z]
    release-scope.py close                            after the tag; the freeze ends
    release-scope.py queue --core-clone DIR [--repo OWNER/NAME] [--branch train/next]
                                                     the next train's merge order (below)
Every subcommand takes --root DIR (the brain; default: the working directory).

`queue` - the next train's merge order (operator 2026-12-11, translated: "it needs a way beside the train branch to make
and review PRs already"; agreed with the other instance the same day: each PR branch is the prep lane, no standing prep
branches). While a release scope is open the PRs into the collecting branch wait (helpers/release-freeze-gate.cjs);
after the tag (`close`) they go in ONE BY ONE, in this order:
  * priority is a LABEL on the PR, `priority:<n>` - lower n first; several such labels: the lowest counts; no label:
    after every labelled PR. Ties and unlabelled PRs: oldest PR number first. A label that starts with `priority` in
    another form is named, never guessed. This is the one reader of that label; a watch that keeps the order in a
    ledger writes it onto the PR as the label.
  * ready = not a draft, no conflict with the branch (mergeStateStatus DIRTY), CI green at the head - read by
    helpers/merge-request-gate.cjs `ciNotGreen`, the reader the merge itself passes (node missing = not read = not ready).
  * a high-risk PR gets no merge command, it waits with the reason: the other side's review, then the builder's fresh deep
    read (docs/content-review.md, Merge trains). Whether both are done is read in its thread; this list does not judge it.
  * the merged-state proof is the stamp of scripts/core-merge-lint.sh (<head>-<branch sha>.ok, the PR's base merged
    in): a stamp for the branch's CURRENT head = fresh; a stamp for the same PR head on an older branch head = the base
    moved, re-run before the merge (GitHub does not re-run a PR's CI on a base move); none = run it (seconds when the
    branch is already in the head). Every merge moves the branch, so the list is read again after each merge.
It prints the order and, only after the tag, the commands for the session - it never merges (the merge stays a session
action under the gates). PRs come from `gh pr list --base <branch> --limit 200` inside the core clone (RELEASE_SCOPE_QUEUE_FIXTURE =
a JSON file in that output form); the branch head from `git ls-remote origin` in the clone. Exit 0 = listed, 1 = the
PRs or the branch head could not be read.

`check` is the close gate: exit 1 when anything of THIS instance is open but neither in the scope nor excluded -
  (a) an open PR of the core repo whose body carries this instance's key (scripts/instance_key.py; the key comes
      from SHARED_MEMORY_SELF, else from the brain's .claude/settings(.local).json env, as instance-key-gate reads it),
      read with `gh pr list --limit 500` inside the core clone (RELEASE_SCOPE_PR_FIXTURE = a JSON file in that output form);
  (b) a local branch of the core clone with commits not on origin/main;
  (c) an open entry of the brain's registered ledgers (.claude/rules/ledgers.json, read by open-items.py's reader)
      whose newest exit is `ai-does-it` or `in-pr` and whose `reach:` is shared or core.
A PR in the scope covers its branch, and the other way round. A source that cannot be read is a finding, never
silence. Exit: 0 clean, 1 findings, 2 usage.
"""
import argparse
import datetime
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from instance_key import key_for, key_in, self_id  # noqa: E402
import json_file  # noqa: E402

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # OS-9: the preflight reads this output
    sys.stderr.reconfigure(encoding="utf-8")
except Exception:
    pass

STATE = Path(".claude-state") / "release-scope.json"
# `reach:` as a field - its own line (`  - reach: shared`) or inline after a separator (`id: x · reach: shared`);
# the words "reach: shared" inside a sentence are prose, not the entry's field.
REACH = re.compile(r"(?:^\s*(?:[-*]\s+)?|[|·;]\s*)`?reach:\s*`?(shared|core)\b", re.I | re.M)
ACTIVE_EXITS = ("ai-does-it", "in-pr")
# The operator's words in quote marks (straight or typographic), as release-preflight's RELEASE_EARLY_OK takes them.
QUOTED = re.compile(r"[\"“„«][^\"“”„«»]{3,}[\"”“»]")
DATED = re.compile(r"\b\d{4}-\d{2}-\d{2}\b")


def operator_word_ok(word):
    """The operator's quoted words with their date; the quote holds at least three words."""
    m = QUOTED.search(word or "")
    return bool(m and DATED.search(word) and len(m.group(0)[1:-1].split()) >= 3)


def state_path(root):
    return Path(root) / STATE


def load(root):
    try:
        data = json.loads(state_path(root).read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def save(root, data):
    p = state_path(root)
    p.parent.mkdir(parents=True, exist_ok=True)
    with open(p, "w", encoding="utf-8", newline="\n") as f:  # OS-2
        json.dump(data, f, indent=1, ensure_ascii=False)
        f.write("\n")


def run(cmd, cwd=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=60)
        return p.returncode, p.stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, str(e)


def instance_key(root):
    """This instance's key: SHARED_MEMORY_SELF, else the brain's settings env (the reading of instance-key-gate)."""
    sid = self_id()
    if not sid:
        for name in ("settings.local.json", "settings.json"):
            try:
                env = json_file.load(Path(root) / ".claude" / name, {}, notes=[]).get("env") or {}
            except AttributeError:
                continue
            if env.get("SHARED_MEMORY_SELF"):
                sid = self_id({"SHARED_MEMORY_SELF": str(env["SHARED_MEMORY_SELF"])})
                break
    return key_for(sid)


def open_prs(clone):
    """Rows of `gh pr list --limit 500` (number, headRefName, body, title), or None when they cannot be read."""
    fixture = os.environ.get("RELEASE_SCOPE_PR_FIXTURE")
    if fixture:
        try:
            rows = json.loads(Path(fixture).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None
    else:
        rc, out = run(["gh", "pr", "list", "--state", "open", "--limit", "500",
                       "--json", "number,headRefName,body,title"], cwd=clone)
        if rc != 0:
            return None
        try:
            rows = json.loads(out)
        except ValueError:
            return None
    return rows if isinstance(rows, list) else None


def unshipped_branches(clone):
    """{branch: commits not on origin/main} for every local branch with at least one, or None (no origin/main)."""
    if run(["git", "-C", str(clone), "rev-parse", "--verify", "-q", "refs/remotes/origin/main"])[0] != 0:
        return None
    rc, out = run(["git", "-C", str(clone), "for-each-ref", "--format=%(refname:short)", "refs/heads/"])
    if rc != 0:
        return None
    found = {}
    for b in out.split():
        rc, n = run(["git", "-C", str(clone), "rev-list", "--count", f"refs/remotes/origin/main..refs/heads/{b}"])
        if rc == 0 and n.strip().isdigit() and int(n) > 0:
            found[b] = int(n)
    return found


def released_on_main(clone, version):
    """True when origin/main already carries the release commit of `version` (its plugin.json says so): the release's
    content is then fixed - it is origin/main - and nothing still open can be in it any more."""
    if not version:
        return False
    rc, out = run(["git", "-C", str(clone), "show", "refs/remotes/origin/main:.claude-plugin/plugin.json"])
    if rc != 0:
        return False
    try:
        return json.loads(out).get("version") == version
    except ValueError:  # CHECK-OK: an unparsable plugin.json on main is no release there: the scope stays open (strict side)
        return False


def ledger_items(root):
    """(items, unread) from open-items.py's ledger reader - one parser, not a third (items None: no registry)."""
    spec = importlib.util.spec_from_file_location("open_items", HERE / "open-items.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.ledgers(Path(root))


def check(root, clone, version):
    scope = load(root)
    if scope is None:
        print(f"FAIL no release scope at {STATE.as_posix()} - a pin is being cut, so it is due now: "
              "release-scope.py open <version> --operator-word '\"<the operator's words naming this release>\" <YYYY-MM-DD>'")
        return 1
    repo = scope.get("repo") or "agent-brain"
    covered = set(scope.get("items") or []) | set((scope.get("excluded") or {}).keys())
    findings, notes = [], []
    if version and scope.get("version") != version:
        findings.append(("scope", scope.get("version") or "?",
                         f"the scope is for {scope.get('version')}, this release is {version} - open the right scope"))

    key = instance_key(root)
    prs = open_prs(clone)
    pr_branch_covered = set()
    if not key:
        findings.append(("source", "instance key", "SHARED_MEMORY_SELF unset - own PRs cannot be told apart (NOT run)"))
    if prs is None:
        findings.append(("source", "open PRs", "could not be read (gh missing, not logged in, or not this repo)"))
    else:
        for p in prs:
            ids = {f"{repo}#{p.get('number')}", f"#{p.get('number')}"}
            if ids & covered:
                pr_branch_covered.add(p.get("headRefName") or "")
        if key:
            for p in prs:
                ids = {f"{repo}#{p.get('number')}", f"#{p.get('number')}", p.get("headRefName") or ""}
                if key_in(p.get("body") or "") == key and not ids & covered:
                    findings.append(("PR", f"{repo}#{p.get('number')}",
                                     f"own open PR ({p.get('headRefName')}): {(p.get('title') or '')[:70]}"))

    branches = unshipped_branches(clone)
    if branches is None:
        findings.append(("source", "branches", f"no origin/main in {Path(clone).as_posix()} (NOT run)"))
    else:
        for b, n in sorted(branches.items()):
            if b not in covered and b not in pr_branch_covered:
                findings.append(("branch", b, f"{n} commit(s) not on origin/main"))

    try:
        items, unread = ledger_items(root)
    except Exception as e:  # the reader failing is a source not read, never "nothing open"
        items, unread = [], [f"the ledger reader (open-items.py: {type(e).__name__})"]
    if items is None:
        notes.append("no ledger registry (.claude/rules/ledgers.json) - no ledger entries to compare")
    for u in unread:
        findings.append(("source", "ledger", f"{u} could not be read"))
    for it in items or []:
        if it.get("exit") in ACTIVE_EXITS and REACH.search(it.get("body") or ""):
            if not {it.get("ref"), it.get("id")} & covered:
                findings.append(("ledger", it.get("ref"), f"exit {it['exit']}: {it.get('text', '')[:70]}"))

    # After the cut (the operator 2026-12-05, translated: "build our system so that no pointless extra sentences from me
    # are needed for a train to run that we approved several times and that was checked on Windows"): once origin/main carries this version's release commit, the release IS origin/main. An open PR, a branch
    # off main or an open ledger entry cannot be in it - it rides a later train - so it is named, never a finding that
    # waits for an exclusion word. Measured 2026-12-05 on the macOS instance, release 2.1.8: the train was reviewed on
    # both systems and merged, yet 7 PRs opened after the merge and 15 old local branches held the tag until each was
    # excluded on the operator's quoted word.
    if released_on_main(clone, scope.get("version")):
        later = [f for f in findings if f[0] in ("PR", "branch", "ledger")]
        findings = [f for f in findings if f[0] not in ("PR", "branch", "ledger")]
        if later:
            notes.append(f"{len(later)} open item(s) of this instance ride a later train - origin/main already carries "
                         f"the {scope.get('version')} release commit, so its content is fixed: "
                         + ", ".join(i for _, i, _ in later[:12]) + (" ..." if len(later) > 12 else ""))
    for n in notes:
        print(f"     {n}")
    if not findings:
        print(f"OK   release scope {scope.get('version')}: every open item of this instance is in the scope or excluded")
        return 0
    for kind, ident, why in findings:
        print(f"OPEN {kind} {ident} - {why}")
        if kind not in ("source", "scope"):
            print(f"       in this release:  release-scope.py add {ident}")
            print(f"       not in it:        ask the operator; RELEASE_SCOPE_EXCLUDE_OK='\"<their words>\" <date>' "
                  f"release-scope.py exclude {ident} \"<reason>\"")
    print(f"FAIL {len(findings)} item(s) of this instance are open but not in release scope {scope.get('version')}")
    return 1


PRIORITY = re.compile(r"^priority:\s*(\d+)$", re.I)
QUEUE_FIELDS = "number,title,headRefName,headRefOid,isDraft,labels,mergeStateStatus,statusCheckRollup,body,files,changedFiles"
CI_READER = Path(os.environ.get("RELEASE_SCOPE_CI_READER") or HERE.parent / "helpers" / "merge-request-gate.cjs")  # env: fixture seam
RISK_READER = HERE.parent / "helpers" / "content-review-gate.cjs"


def priority(labels):
    """(n, odd) from a PR's labels: n = the lowest `priority:<n>` or None; odd = labels that start with `priority` in
    another form (named, never guessed)."""
    names = [str((lab or {}).get("name") or "") for lab in labels or []]
    found = [int(m.group(1)) for m in map(PRIORITY.match, names) if m]
    odd = [n for n in names if n.lower().startswith("priority") and not PRIORITY.match(n)]
    return (min(found) if found else None), odd


def ci_state(pr):
    """'' when CI is green at the head, else what is not green - read by merge-request-gate's ciNotGreen, the reader the
    merge passes. Unreadable (no node, no reader) is never green."""
    try:
        r = subprocess.run(["node", "-e", "const g=require(process.argv[1]);let s='';process.stdin.on('data',d=>{s+=d})"
                            ".on('end',()=>process.exit(g.ciNotGreen(JSON.parse(s),{repo:'',nr:''},'')))", str(CI_READER)],
                           input=json.dumps(pr), capture_output=True, text=True, encoding="utf-8", timeout=20)
    except (OSError, subprocess.SubprocessError) as e:  # CHECK-OK: unread CI is reported as not green, never as green
        return f"CI not read ({type(e).__name__})"
    if r.returncode == 0:
        return ""
    m = re.search(r"not green at the head: ([^\n]*?)\.?\s*$", r.stderr, re.M)
    return f"CI not green: {m.group(1)}" if m else f"CI not read (rc {r.returncode})"


def risk_wait(pr):
    """'' for a low or medium PR, else why no merge command is printed: high risk goes in only after two reads
    (docs/content-review.md, Merge trains). The risk is content-review-gate's prRisk: the higher of the `Risk:` line and
    the files' floor. Said, never held; an unread risk is not taken for a low one, nor is a body that declares none."""
    try:
        r = subprocess.run(["node", "-e", "const g=require(process.argv[1]);let s='';process.stdin.on('data',d=>{s+=d})"
                            ".on('end',()=>{const p=JSON.parse(s),r=g.RISKS[g.prRisk(p)];"
                            "console.log(r!=='high'&&g.declared(p.body)<0?'':r)})", str(RISK_READER)],
                           input=json.dumps(pr), capture_output=True, text=True, encoding="utf-8", timeout=20)
        risk = r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):  # CHECK-OK: an unread risk waits below, it never counts as low
        risk = ""
    if risk in ("low", "medium"):
        return ""
    return ("high risk: first the other side's review, then the builder's fresh deep read" if risk == "high" else "risk not read")


def queue_prs(clone, branch):
    """Open PRs into `branch` (QUEUE_FIELDS), or None when they cannot be read."""
    fixture = os.environ.get("RELEASE_SCOPE_QUEUE_FIXTURE")
    if fixture:
        try:
            rows = json_file.load(fixture)
        except json_file.Unreadable:  # CHECK-OK: an unreadable list is None, which the caller reports as a failed read
            return None
    else:
        rc, out = run(["gh", "pr", "list", "--state", "open", "--base", branch, "--limit", "200", "--json", QUEUE_FIELDS],
                      cwd=clone)
        try:
            rows = json.loads(out) if rc == 0 else None
        except ValueError:  # CHECK-OK: unparsable gh output is None, which the caller reports as a failed read
            rows = None
    return rows if isinstance(rows, list) else None


def branch_head(clone, branch):
    rc, out = run(["git", "-C", str(clone), "ls-remote", "origin", f"refs/heads/{branch}"])
    sha = out.split()[0] if rc == 0 and out.strip() else ""
    return sha if re.fullmatch(r"[0-9a-f]{40}", sha) else None


def repo_of(clone):
    rc, out = run(["git", "-C", str(clone), "config", "--get", "remote.origin.url"])
    m = re.search(r"github\.com[:/]+([\w.-]+/[\w.-]+?)(?:\.git)?/?$", out.strip()) if rc == 0 else None
    return m.group(1) if m else ""


def stamp_state(stamps, head, base_sha):
    """'fresh' | 'stale' (a stamp for this head on another base head) | 'none' - scripts/core-merge-lint.sh's stamps."""
    if (stamps / f"{head}-{base_sha}.ok").exists():
        return "fresh"
    return "stale" if head and any(stamps.glob(f"{head}-*.ok")) else "none"


def queue(root, clone, repo, branch):
    scope = load(root)
    held = bool(scope) and scope.get("status") == "open" and bool(str(scope.get("operator_word") or "").strip())
    prs = queue_prs(clone, branch)
    base_sha = branch_head(clone, branch)
    if prs is None or base_sha is None:
        print(f"FAIL the queue into {branch} cannot be read: "
              + ("the open PRs (gh)" if prs is None else f"the head of {branch} (git ls-remote origin in {Path(clone).as_posix()})"))
        return 1
    repo = repo or repo_of(clone) or "<owner/name>"
    stamps = Path(os.environ.get("CORE_MERGE_LINT_STAMPS") or Path(root) / ".claude-state" / "core-merge-lint")
    rows = []
    for p in prs:
        n, odd = priority(p.get("labels"))
        rows.append((n if n is not None else float("inf"), int(p.get("number") or 0), n, odd, p))
    rows.sort(key=lambda r: (r[0], r[1]))
    print(f"queue into {branch} (head {base_sha[:7]}): {len(rows)} open PR(s), priority label first, then oldest")
    if held:
        print(f"HELD release scope {scope.get('version')} is open - these merge after the tag (release-scope.py close); "
              "no merge commands until then")
    first = True
    for _, nr, n, odd, p in rows:
        head = str(p.get("headRefOid") or "")
        tag = f"priority {n}" if n is not None else "no priority"
        why = []
        if p.get("isDraft"):
            why.append("draft")
        if str(p.get("mergeStateStatus") or "").upper() == "DIRTY":
            why.append(f"conflicts with {branch} - rebase")
        if not why:
            ci = ci_state(p)
            if ci:
                why.append(ci)
            risk = risk_wait(p)
            if risk:
                why.append(risk)
        odd_note = f"; label {', '.join(odd)} not read (form priority:<n>)" if odd else ""
        title = (p.get("title") or "")[:60]
        if why:
            print(f"  WAIT #{nr} ({tag}) {title} - {'; '.join(why)}{odd_note}")
            continue
        st = stamp_state(stamps, head, base_sha)
        lint = {"fresh": f"merge lint fresh at {branch} {base_sha[:7]}",
                "stale": f"{branch} moved since the merge lint - re-run before the merge",
                "none": "no merge lint yet - run it before the merge"}[st]
        print(f"  READY #{nr} ({tag}) {title} - {lint}{odd_note}")
        if held:
            continue
        if not first:
            print(f"        after the one above is merged: read this queue again ({branch} moves with every merge)")
        elif st != "fresh":
            print(f"        bash {(HERE / 'core-merge-lint.sh').as_posix()} {nr}   (detached; on its GREEN line read this queue again)")
        else:
            print(f"        gh pr merge {nr} -R {repo} --merge --match-head-commit {head}")
        first = False
    # what is merged already is in no open PR: a member without the other side's review is missing before the cut too
    # (release 2.2.1: three reports named two open PRs, 23 of 81 members had no counting review)
    rc, out = run(["node", str(HERE / "train-review-coverage.cjs"), "--core", str(clone), "--repo", repo, "--branch", branch])
    print(out.rstrip() if out.strip() and rc in (0, 1, 2) else f"review coverage of {branch}: NOT read (rc {rc})")
    return 0


def main(argv=None):
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--root", default=".", help="the brain (default: working directory)")
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    o = sub.add_parser("open", parents=[common])
    o.add_argument("version")
    o.add_argument("--repo", default="agent-brain", help="the repo this release is cut from")
    o.add_argument("--operator-word", default="",
                   help="'\"<the operator's words naming this release>\" <YYYY-MM-DD>' - a scope opens only when a pin is due")
    a = sub.add_parser("add", parents=[common])
    a.add_argument("items", nargs="+")
    e = sub.add_parser("exclude", parents=[common])
    e.add_argument("item")
    e.add_argument("reason", nargs="+")
    k = sub.add_parser("cut", parents=[common])
    k.add_argument("sha", help="the full 40-hex sha of the release commit (the cut)")
    k.add_argument("--branch", default="train/next", help="the branch the release is cut on")
    sub.add_parser("show", parents=[common])
    c = sub.add_parser("check", parents=[common])
    c.add_argument("--core-clone", required=True, help="the core clone whose branches and PRs are read")
    c.add_argument("--version", default="", help="the version being cut; must be the scope's")
    sub.add_parser("close", parents=[common])
    q = sub.add_parser("queue", parents=[common])
    q.add_argument("--core-clone", required=True, help="the core clone whose origin and PRs are read")
    q.add_argument("--repo", default="", help="owner/name for the merge commands (default: the clone's origin)")
    q.add_argument("--branch", default="train/next", help="the collecting branch")
    args = ap.parse_args(argv)
    root = args.root
    today = datetime.date.today().isoformat()
    scope = load(root)
    is_open = bool(scope) and scope.get("status") == "open"

    if args.cmd == "open":
        if is_open and scope.get("version") != args.version:
            print(f"FAIL release scope {scope.get('version')} is open - close it first (release-scope.py close)")
            return 1
        if is_open:
            print(f"release scope {args.version} is already open ({len(scope.get('items') or [])} item(s))")
            return 0
        if not operator_word_ok(args.operator_word):
            print(f"FAIL no release scope opened: the train is open and collects everything until a pin is due - every "
                  f"mature item rides along, no member list, no exclusion (operator 2026-11-12). Open {args.version} only "
                  "when its pin/tag is acutely due, with the operator's word naming it: release-scope.py open "
                  f"{args.version} --operator-word '\"<their words, at least three>\" <YYYY-MM-DD>'")
            return 3
        save(root, {"version": args.version, "repo": args.repo, "status": "open", "opened": today,
                    "operator_word": args.operator_word.strip(), "items": [], "excluded": {}})
        print(f"release scope {args.version} opened in {STATE.as_posix()}; new {args.repo} branches outside it are held")
        return 0
    if args.cmd == "check":
        return check(root, args.core_clone, args.version)
    if args.cmd == "queue":
        return queue(root, args.core_clone, args.repo, args.branch)
    if args.cmd == "show":
        if not scope:
            print("no release scope")
            return 1
        print(f"release scope {scope.get('version')} ({scope.get('repo')}) - {scope.get('status')} since "
              f"{scope.get('closed') or scope.get('opened')}")
        print(f"  operator: {scope.get('operator_word') or '(none - opened before a pin was due; holds nothing)'}")
        if scope.get("head"):
            print(f"  cut: {scope.get('branch')} at {scope.get('head')} - only pushes to {scope.get('branch')} are held")
        for i in scope.get("items") or []:
            print(f"  in   {i}")
        for i, why in sorted((scope.get("excluded") or {}).items()):
            print(f"  out  {i} - {why}")
        return 0
    if not is_open:
        print("FAIL no open release scope - release-scope.py open <version>")
        return 1
    if args.cmd == "add":
        items = scope.setdefault("items", [])
        for i in args.items:
            (scope.get("excluded") or {}).pop(i, None)
            if i not in items:
                items.append(i)
        save(root, scope)
        print(f"in release scope {scope['version']}: {', '.join(args.items)}")
    elif args.cmd == "exclude":
        reason = " ".join(args.reason).strip()
        if not reason:
            print("FAIL an exclusion names its reason")
            return 2
        # What a release leaves out is the operator's call (release is on every operator-only list). Measured
        # 2026-11-11 on the macOS instance: check 11 held tag 2.1.5 because 21 own PRs, older than the train, were
        # neither in it nor excluded; a script excluded all 21 with one reason that quoted the operator about the check
        # procedure, not about leaving them out. The preflight went green, the PRs stood for good.
        word = os.environ.get("RELEASE_SCOPE_EXCLUDE_OK", "")
        if not (QUOTED.search(word) and re.search(r"\b\d{4}-\d{2}-\d{2}\b", word)):
            print(f"FAIL leaving {args.item} out of release {scope.get('version')} is the operator's call: ask with the list, "
                  "then RELEASE_SCOPE_EXCLUDE_OK='\"<their words about these items>\" <YYYY-MM-DD>' release-scope.py exclude ...")
            return 3
        reason = f"{reason} — operator: {word.strip()}"
        scope["items"] = [i for i in scope.get("items") or [] if i != args.item]
        scope.setdefault("excluded", {})[args.item] = reason
        save(root, scope)
        print(f"excluded from release scope {scope['version']}: {args.item} - {reason}")
    elif args.cmd == "cut":
        # A full sha, never a short one or a ref name: the gate compares it byte for byte with what a push sends.
        if not re.fullmatch(r"[0-9a-f]{40}", args.sha):
            print(f"FAIL the cut is a full 40-hex commit sha, not {args.sha!r}")
            return 2
        scope["head"], scope["branch"] = args.sha, args.branch
        save(root, scope)
        print(f"release scope {scope['version']} cut on {args.branch} at {args.sha}; only pushes to {args.branch} are held")
    elif args.cmd == "close":
        scope["status"], scope["closed"] = "closed", today
        save(root, scope)
        print(f"release scope {scope['version']} closed; the freeze on new branches ends")
        print(f"next: the waiting PRs into {scope.get('branch') or 'train/next'} merge one by one in their order - "
              "release-scope.py queue --core-clone <core clone>")
    return 0


if __name__ == "__main__":
    sys.exit(main())
