#!/usr/bin/env python3
"""Which text does .github/workflows/text-leaks.yml scan, per event? The workflow's own TITLE/BODY expressions,
evaluated against a payload of each event it listens to.

WHY (weak-checks run 2026-11-29, core scripts report finding 3): BODY was `pull_request.body || comment.body ||
review.body`. A review and a review comment payload carry the PR as well, so on a PR with a description the PR's body
won and the review comment itself was never scanned - the last barrier against a name in public was open for every
review comment. The case below is the review comment on a PR with a body; it must yield the COMMENT's text.

The evaluator covers what GitHub expressions in this env block use: `||`, `&&`, `==`, string literals, dotted context
paths (missing = null, '' and null are falsy). An expression it cannot read fails the test - never a silent pass.
Usage: python3 scripts/text-leaks-event-test.py   (exit 0 = every case passed)
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WF = ROOT / ".github" / "workflows" / "text-leaks.yml"


def env_expr(text, name):
    m = re.search(r"^\s+%s:\s*\$\{\{\s*(.+?)\s*\}\}\s*$" % re.escape(name), text, re.M)
    if not m:
        raise SystemExit(f"FAIL {name}: no ${{{{ … }}}} expression found in {WF.name}")
    return m.group(1)


TOKEN = re.compile(r"\s*(\|\||&&|==|'[^']*'|[A-Za-z_][\w.\-]*|\(|\))")


def tokens(expr):
    out, i = [], 0
    while i < len(expr):
        m = TOKEN.match(expr, i)
        if not m:
            raise ValueError(f"cannot read expression at: {expr[i:]!r}")
        out.append(m.group(1))
        i = m.end()
        while i < len(expr) and expr[i].isspace():
            i += 1
    return out


def evaluate(expr, ctx):
    toks = tokens(expr)
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def atom():
        t = take()
        if t == "(":
            v = orx()
            if take() != ")":
                raise ValueError("unbalanced parenthesis")
            return v
        if t.startswith("'"):
            return t[1:-1]
        cur = ctx
        for part in t.split("."):
            cur = cur.get(part) if isinstance(cur, dict) else None
        return cur

    def eq():
        v = atom()
        while peek() == "==":
            take()
            v = (v == atom())
        return v

    def andx():
        v = eq()
        while peek() == "&&":
            take()
            r = eq()
            v = r if v else v
        return v

    def orx():
        v = andx()
        while peek() == "||":
            take()
            r = andx()
            v = v if v else r
        return v

    v = orx()
    if pos[0] != len(toks):
        raise ValueError(f"trailing tokens: {toks[pos[0]:]}")
    return v or ""


PR = {"title": "pr title", "body": "pr body", "number": 7}
CASES = [
    # (label, event_name, event payload, expected TITLE, expected BODY)
    ("review comment on a PR with a body", "pull_request_review_comment",
     {"pull_request": PR, "comment": {"body": "review comment text"}}, "", "review comment text"),
    ("review on a PR with a body", "pull_request_review",
     {"pull_request": PR, "review": {"body": "review body text"}}, "", "review body text"),
    ("issue comment", "issue_comment", {"issue": {"number": 7}, "comment": {"body": "issue comment text"}}, "", "issue comment text"),
    ("PR opened (control)", "pull_request", {"pull_request": PR}, "pr title", "pr body"),
    ("review without a body falls back to the PR body (control)", "pull_request_review",
     {"pull_request": PR, "review": {"body": None}}, "", "pr body"),
]


def main():
    text = WF.read_text(encoding="utf-8")
    title_x, body_x = env_expr(text, "TITLE"), env_expr(text, "BODY")
    passed = 0
    for label, name, event, want_t, want_b in CASES:
        ctx = {"github": {"event_name": name, "event": event}}
        try:
            got_t, got_b = evaluate(title_x, ctx), evaluate(body_x, ctx)
        except ValueError as e:
            print(f"  FAIL {label}: {e}")
            continue
        if (got_t, got_b) == (want_t, want_b):
            passed += 1
            print(f"  OK   {label}")
        else:
            print(f"  FAIL {label}: scanned title={got_t!r} body={got_b!r}, want title={want_t!r} body={want_b!r}")
    print(f"RESULT {passed}/{len(CASES)}")
    return 0 if passed == len(CASES) else 1


if __name__ == "__main__":
    sys.exit(main())
