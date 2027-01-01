#!/usr/bin/env python3
"""feedback-change-check.py - a commit that changes the operator's rule file carries the operator's word in the protocol.

The operator's binding corrections live in `.claude/rules/feedback.md`. Since 2026-10-22 every AI write there needed the
operator's confirmation in a permission dialog (templates/settings.json ask rule). Operator decision 2026-12-06 on the
macOS instance (translated): "feedback.md is no mechanism - the AI may rewrite it without asking, under the same rules,
always with a pointer and the operator's wording, but without stopping on an interactive question". The dialog goes; this
check carries what it guarded, at the commit:

  1. A staged change to feedback.md comes with a staged change to the instance's feedback PROTOCOL whose ADDED lines hold
     a date (YYYY-MM-DD) and a quotation of at least 8 characters in „…“, “…” or "…" - the operator's words, not a paraphrase.
     A MAINTENANCE edit (a path written out, a diet, a typo) that adds no operator word may instead add a protocol line
     with the word maintenance (or an instance word, .claude/rules/feedback-check.json) and the date of an EXISTING protocol entry it belongs to - anchored to a word the
     operator already said. Replayed over one brain's 47 feedback.md commits (2026-11-01..12-06): 22 carried no protocol
     addition; most were diets, renames and path fixes - the anchored form is their way.
  2. A rule line REMOVED from feedback.md (a line starting `- **`) needs, in the same added protocol text, a word that
     says it was replaced or dropped (replaces / supersedes / removed / dropped, or an instance word) - a rule never
     disappears silently.

The protocol is the one the instance declared (`.claude/rules/lesson-carriers.json` "protocol", the setting the lesson
audit reads); else the file feedback.md's header names (the first backticked path in its first 12 lines containing
"protocol" or "protokoll"); else docs/maintenance/feedback-protocol.md. A brain that keeps its dated operator quotes in
feedback.md itself declares `.claude/rules/feedback.md`: the ADDED lines of feedback.md are then the protocol addition.
Reads the git index only; writes nothing.

    python3 scripts/feedback-change-check.py            # in the brain's root, as the pre-commit hook runs it
    python3 scripts/feedback-change-check.py --selftest
"""
import importlib.util
import json
import os
import pathlib
import re
import subprocess
import sys

FEEDBACK = ".claude/rules/feedback.md"
DEFAULT_PROTOCOL = "docs/maintenance/feedback-protocol.md"
DATE = re.compile(r"\b20\d\d-\d\d-\d\d\b")
QUOTE = re.compile(r"„[^“”\"]{8,}[“”\"]|“[^”]{8,}”|\"[^\"]{8,}\"")
MAINT_WORDS = ["maintenance"]
DROP_WORDS = ["replaces", "replaced", "supersedes", "superseded", "removed", "dropped"]


def words_re(builtin, extra):
    alts = [re.escape(w) for w in builtin] + [w for w in extra if isinstance(w, str) and w]
    return re.compile(r"\b(?:" + "|".join(alts) + r")\b", re.I)


def instance_words(root):
    """The instance's language: .claude/rules/feedback-check.json maintenance_words / drop_words (regex parts)."""
    try:
        with open(os.path.join(root, ".claude", "rules", "feedback-check.json"), encoding="utf-8-sig") as fh:
            d = json.load(fh)
        return d.get("maintenance_words", []), d.get("drop_words", [])
    except (OSError, ValueError):
        return [], []


MAINT = words_re(MAINT_WORDS, [])
DROP = words_re(DROP_WORDS, [])


def git(root, *args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True, encoding="utf-8").stdout


def declared_protocol(root):
    """The protocol the instance DECLARED: `.claude/rules/lesson-carriers.json` "protocol", the one setting the lesson
    audit (scripts/lesson-carriers.py) reads - through that script's own loader, so both resolve the file one way. None
    while it is the default (then the header's path may still name another)."""
    try:
        spec = importlib.util.spec_from_file_location("lesson_carriers", str(pathlib.Path(__file__).resolve().with_name("lesson-carriers.py")))
        lc = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lc)
        p = lc.load_config(root).get("protocol")
        return p if p and p != lc.DEFAULTS["protocol"] else None
    except Exception:  # CHECK-OK: no loader or unreadable data = no declared protocol; the header and the default still resolve it
        return None


def protocol_path(header, declared=None):
    """The instance's setting first, then the header's backticked path, then the default."""
    if declared:
        return declared
    for ln in header.splitlines()[:12]:
        for m in re.finditer(r"`([^`]+\.md)`", ln):
            if re.search(r"protocol|protokoll", m.group(1), re.I):
                return m.group(1)
    return DEFAULT_PROTOCOL


def judge(fb_diff, proto_added, proto_path, known_dates=(), maint=None, drop=None):
    """None = fine; else the reason. fb_diff: the staged unified diff of feedback.md; proto_added: added protocol text;
    known_dates: the dates of the protocol's entries before this commit (for an anchored maintenance line)."""
    if not fb_diff.strip():
        return None
    if not proto_added.strip():
        return (f"{FEEDBACK} changed, but {proto_path} has no staged addition - write the protocol entry "
                "(the operator's words in quotes, the date, the pointer) in the same commit")
    maint, drop = maint or MAINT, drop or DROP
    quoted = DATE.search(proto_added) and QUOTE.search(proto_added)
    anchored = maint.search(proto_added) and any(d in set(known_dates) for d in DATE.findall(proto_added))
    if not quoted and not anchored:
        return (f"the protocol addition in {proto_path} carries no date (YYYY-MM-DD) and quotation of the operator "
                "(8+ characters in „…“ or \"…\") - a paraphrase is no operator word; a maintenance edit names "
                "'maintenance' (or an instance word) and the date of the existing entry it belongs to")
    removed = [l[1:] for l in fb_diff.splitlines() if l.startswith("-") and not l.startswith("---") and l[1:].lstrip().startswith("- **")]
    added = {l[1:].split("**")[1] for l in fb_diff.splitlines() if l.startswith("+") and "**" in l and l[1:].lstrip().startswith("- **")
             and len(l[1:].split("**")) > 2}
    gone = [r for r in removed if len(r.split("**")) < 3 or r.split("**")[1] not in added]
    if gone and (not quoted or not drop.search(proto_added)):
        title = gone[0].split("**")[1] if len(gone[0].split("**")) > 2 else gone[0][:60]
        return (f"a rule left {FEEDBACK} ({title!r}) and the protocol addition does not say it was replaced or dropped "
                "(replaces / supersedes / removed / dropped, or an instance word) with the operator's quoted word - a rule never "
                "disappears silently, and never by maintenance")
    return None


def main(argv):
    if "--selftest" in argv:
        return selftest()
    root = git(".", "rev-parse", "--show-toplevel").strip() or "."
    fb_diff = git(root, "diff", "--cached", "--unified=0", "--", FEEDBACK)
    if not fb_diff.strip():
        return 0
    if not git(root, "rev-parse", "--verify", "-q", "HEAD").strip():
        return 0  # a brain's first commit: the rules are the template's, there is no earlier rule to change (2026-12-31)
    header = git(root, "show", f":{FEEDBACK}")
    proto = protocol_path(header, declared_protocol(root))
    # a brain whose dated operator quotes live in feedback.md itself: its added lines are the protocol addition
    proto_diff = fb_diff if proto == FEEDBACK else git(root, "diff", "--cached", "--unified=0", "--", proto)
    added = "\n".join(l[1:] for l in proto_diff.splitlines() if l.startswith("+") and not l.startswith("+++"))
    before = git(root, "show", f"HEAD:{proto}")
    known = DATE.findall(before) if proto == FEEDBACK else re.findall(r"^#+\s*(20\d\d-\d\d-\d\d)", before, re.M)
    mw, dw = instance_words(root)
    reason = judge(fb_diff, added, proto, known, words_re(MAINT_WORDS, mw), words_re(DROP_WORDS, dw))
    if reason:
        print(f"feedback-change-check: {reason}")
        return 1
    return 0


def selftest():
    fb = "@@ -1 +1 @@\n-- **Old rule** (2026-10-01): x\n+- **Old rule** (2026-12-06): y\n"
    good = 'Quote (operator, 2026-12-06): „this belongs in a mechanism"'
    cases = [
        ("no feedback change, nothing to check", judge("", "", "p.md") is None),
        ("a change without a protocol addition is held", "no staged addition" in (judge(fb, "", "p.md") or "")),
        ("a paraphrase without a quote is held", "no date" in (judge(fb, "2026-12-06 the operator wants it so", "p.md") or "")),
        ("a date and a quotation pass", judge(fb, good, "p.md") is None),
        ("a straight-quoted operator word passes", judge(fb, '2026-12-06: "no pause without a reason"', "p.md") is None),
        ("a removed rule without a replace word is held", "never disappears" in (judge("@@ -1 +0,0 @@\n-- **Gone rule** (2026-10-01): x\n", good, "p.md") or "")),
        ("a removed rule with 'replaces' passes", judge("@@ -1 +0,0 @@\n-- **Gone rule** (2026-10-01): x\n", good + " replaces the rule", "p.md") is None),
        ("an instance drop word (data) passes", judge("@@ -1 +0,0 @@\n-- **Gone rule** (2026-10-01): x\n", good + " zzdropzz", "p.md",
                                                     drop=words_re(DROP_WORDS, ["zzdropzz"])) is None),
        ("a reworded rule under the same title is no removal", judge(fb, good, "p.md") is None),
        ("a maintenance line anchored to an existing entry date passes",
         judge(fb, "maintenance for 2026-12-03: path written out", "p.md", ["2026-12-03"]) is None),
        ("a maintenance line with an unknown date is held",
         judge(fb, "maintenance for 2026-12-09: path", "p.md", ["2026-12-03"]) is not None),
        ("maintenance never removes a rule",
         "never by maintenance" in (judge("@@ -1 +0,0 @@\n-- **Gone rule** (2026-10-01): x\n", "maintenance for 2026-12-03 replaces", "p.md", ["2026-12-03"]) or "")),
        ("the header's protocol path is read", protocol_path("> x `docs/maintenance/feedback-protocol-log.md` (append-only)") == "docs/maintenance/feedback-protocol-log.md"),
        ("the default protocol path without a header", protocol_path("# Feedback") == DEFAULT_PROTOCOL),
        ("the instance's declared protocol wins over the header's", protocol_path("> `docs/x-protocol.md`", "docs/own.md") == "docs/own.md"),
    ]
    bad = [n for n, ok in cases if not ok]
    for n, ok in cases:
        print(f"{'ok  ' if ok else 'FAIL'} {n}")
    print(f"RESULT {len(cases) - len(bad)}/{len(cases)}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
