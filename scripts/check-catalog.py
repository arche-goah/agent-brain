#!/usr/bin/env python3
# Trigger: by hand - the audit-audit and anyone asking which checks exist
"""Check catalog: every check the core ships, by level, with its trigger and where its result lands — generated.

WHY (audit-audit run on the Windows instance, 2026-11-10; released by the operator the same day): an inventory
found 173 checks (154 core, 19 instance) while the rules name six, and a fresh AI could not find, from its loaded
context, any level above the full audit. A hand-kept list drifts the day a hook is added; this one is read from the
places that wire the checks: hooks/hooks.json, the stop-check template, the session start script, the git hooks
and the CI workflow, the workflows, the deep-check skills the rule names and the self-tests - and, since the audit of
the checks 2026-11-30 found 43 core checks in no level (the scripts only another check runs), every remaining file of
scripts/ and helpers/ with the files that name it. Windows review of #479:
the commit/push moment was missing, comments and advice texts in the session start script counted as sections, a
keyword picked the skills (code-audit in, memory-dream out), and checks and self-tests were added into one number. It is printed, never committed: a stored copy would need regenerating in every
PR that adds a hook, skill or test, and those PRs would collide in that one file at every merge train.
`rules/intelligence.md` points here instead of listing the checks.

  check-catalog.py [--root DIR]            print the catalog (Markdown)
  check-catalog.py --by-level              the same checks sorted by the manifest's levels: shape, record, hold
                                           (audit-audit 2026-12-14: the catalog ordered by moment only)

What it checks comes from each file's own first header sentence; a file without one shows "(no header)" — that is
a finding about the file, not about the catalog.
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

LEVELS = [
    ("tool", "Every tool call", "PreToolUse / PostToolUse hook", "blocks the call (exit 2, reason on stderr) or a note"),
    ("prompt", "Every prompt", "UserPromptSubmit hook", "context added to the prompt"),
    ("turn", "Every turn end", "Stop hook through stop-dispatcher.cjs (template rows)", "holds the turn end (block) or a log (record)"),
    ("commit", "Every commit and push", "git hooks (helpers/git-hooks, wired by scripts/install-git-hooks.sh) and the CI lint job", "the commit or push refused, a red CI step"),
    ("start", "Session start", "SessionStart hook, sections of session-bootup.sh", "the session start report"),
    ("end", "Session end / compaction", "SessionEnd / PreCompact hook", "memory export, closing report"),
    ("demand", "On the operator's OK (deep checks)", "workflow or skill, proposed by the AI with its price, never started alone", "a report file named by the skill"),
    ("other", "Other hooks (no check)", "Notification hook", "a notice to the operator"),
    ("called", "Run by another check, a skill, a release step or by hand - and the libraries they load",
     "the file named in the second column", "whatever its caller does with it; a file nothing names has no trigger"),
    ("selftest", "Self-tests", "CI (all fixture suites, three OS) and scripts/brain-check.sh", "CI verdict, brain-check line in the session start"),
]


def first_sentence(path):
    """The first sentence of a file's header: a JS block comment, a Python docstring or a shell comment block."""
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read(6000)
    except OSError:
        return "(missing file)"
    m = re.search(r"/\*\*(.*?)(?:\*/|\Z)", text, re.S)
    if path.endswith((".cjs", ".js")) and m:
        body = " ".join(l.strip().lstrip("*").strip() for l in m.group(1).splitlines())
    elif path.endswith(".py") and re.search(r'"""', text):
        body = text.split('"""', 2)[1]
    else:
        lines = []
        for l in text.splitlines()[1:]:
            if not l.startswith("#"):
                break
            if re.match(r"#\s*Trigger:", l):   # the declared trigger is its own column, not the description
                continue
            lines.append(l.lstrip("#").strip())
        body = " ".join(lines)
    body = re.sub(r"\s+", " ", body).strip()
    body = re.sub(r"^(?:\S+\.(?:sh|py|cjs)\s*(?:\[[^\]]*\]\s*)?(?:<[^>]*>\s*)*[—-]\s*)", "", body)
    body = re.sub(r"^(?:(?:PreToolUse|PostToolUse|Stop|SessionStart|UserPromptSubmit)(?:\s*[Hh]ook)?(?:\s*\([^)]*\))?(?:\s*\+[^:]*)?:\s*)", "", body)
    if not body:
        return "(no header)"
    s = re.split(r"(?<=[.!?])\s", body, maxsplit=1)[0]
    return (s[:177] + "...") if len(s) > 180 else s


def rows_hooks(root):
    data = json_file.load(os.path.join(root, "hooks", "hooks.json"), {})  # a broken file raises, never "no hooks"
    # the gates helpers/pretool-dispatcher.cjs runs in one process (2026-12-09): same shape, each its own row here
    gates = json_file.load(os.path.join(root, "hooks", "pretool-gates.json"), {})
    for event, groups in (gates.get("hooks") or {}).items():
        data.setdefault("hooks", {}).setdefault(event, []).extend(groups or [])
    out = {"tool": [], "prompt": [], "start": [], "end": [], "turn": [], "other": []}
    lvl = {"PreToolUse": "tool", "PostToolUse": "tool", "UserPromptSubmit": "prompt", "SessionStart": "start",
           "SessionEnd": "end", "PreCompact": "end", "Notification": "other", "Stop": "turn"}
    seen = set()
    for event, groups in data.get("hooks", {}).items():
        for g in groups:
            for h in g.get("hooks", []):
                m = re.search(r"core/((?:helpers|scripts)/[\w.-]+)", h.get("command", ""))
                if not m:
                    continue
                key = (event, m.group(1))
                if key in seen:
                    continue
                seen.add(key)
                trig = event + (f" `{g['matcher']}`" if g.get("matcher") else "")
                out[lvl.get(event, "end")].append((m.group(1), trig, first_sentence(os.path.join(root, m.group(1)))))
    return out


def rows_stop(root):
    p = os.path.join(root, "templates", "rules-instance", "stop-checks.json")
    data = json_file.load(p, {})  # a broken template raises, never "no stop checks"
    out = []
    for c in data.get("checks", []):
        cmd = str(c.get("cmd", "")).replace("core/", "", 1)
        mode = c.get("mode", "block") + (", required" if c.get("required") else "")
        out.append((f"{c.get('marker')} ({cmd})", mode, first_sentence(os.path.join(root, cmd))))
    return out


def rows_bootup(root):
    p = os.path.join(root, "helpers", "session-bootup.sh")
    # only lines that RUN something: a comment or an advice text (echo/printf) naming a script is no section
    run = [l for l in open(p, encoding="utf-8").read().splitlines()
           if not l.lstrip().startswith("#") and not re.match(r"\s*(?:echo|printf)\b", l)]
    names = sorted(set(re.findall(r"(?:core/)?((?:scripts|helpers)/[a-z0-9_.-]+\.(?:py|sh|cjs))", "\n".join(run))) - {"helpers/session-bootup.sh"})
    return [(n, "section of session-bootup.sh", first_sentence(os.path.join(root, n))) for n in names]


def rows_commit(root):
    """The git hooks' checks (each `run_check "<name>" ... <script>` or a script they call) and the CI lint steps."""
    out = []
    gh = os.path.join(root, "helpers", "git-hooks")
    for hook in sorted(os.listdir(gh)) if os.path.isdir(gh) else []:
        text = open(os.path.join(gh, hook), encoding="utf-8").read()
        run = "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("#"))
        out.append((f"helpers/git-hooks/{hook}", "git hook (core.hooksPath, scripts/install-git-hooks.sh)",
                    first_sentence(os.path.join(gh, hook))))
        for var, n in sorted(set(re.findall(r"\$(root|core)/((?:scripts|helpers)/[a-z0-9_.-]+\.(?:py|sh|cjs))", run))):
            what = first_sentence(os.path.join(root, n))
            # `$root` is the repo that commits - the core itself or a brain. A `$root/` script the core does not
            # ship is the committing repo's own file, not a missing one (audit of the checks 2026-11-30: the catalog
            # said "(missing file)" for a brain's lint the hook runs only where it exists).
            if what == "(missing file)" and var == "root":
                what = "(a file of the repo that commits - the core does not ship it; the hook runs it where it exists)"
            if not any(r[0] == n and r[1] == f"git {hook}" for r in out):
                out.append((n, f"git {hook}", what))
    ci = os.path.join(root, ".github", "workflows", "ci.yml")
    if os.path.isfile(ci):
        for m in re.finditer(r"^\s*-\s*name:\s*(.+)$", open(ci, encoding="utf-8").read(), re.M):
            out.append((f"CI step: {m.group(1).strip()}", "CI (push, PR)", "see the step in .github/workflows/ci.yml"))
    return out


def deep_skills(root):
    """The skills the rule names as deep checks (rules/intelligence.md, "(3) deep check" and the audit-audit paragraph)."""
    try:
        text = open(os.path.join(root, "rules", "intelligence.md"), encoding="utf-8").read()
    except OSError:
        return set()
    names = set()
    m = re.search(r"\*\*deep check\*\*(.*?)\.\s", text, re.S)
    if m:
        names |= set(re.findall(r"`([\w-]+)`", m.group(1)))
    names |= set(re.findall(r"\*\*Above them, the [\w-]+\*\*[^`]*?skill `([\w-]+)`", text))
    return names


def rows_demand(root):
    out = []
    wf = os.path.join(root, "workflows")
    for f in sorted(os.listdir(wf)) if os.path.isdir(wf) else []:
        if f.endswith(".js"):
            m = re.search(r"description:\s*'((?:[^'\\]|\\.)*)'", open(os.path.join(wf, f), encoding="utf-8").read())
            out.append((f"workflow {f[:-3]}", "Workflow tool", (m.group(1) if m else "(no description)")[:180]))
    sk = os.path.join(root, "skills")
    deep = deep_skills(root)
    for d in sorted(os.listdir(sk)) if os.path.isdir(sk) else []:
        p = os.path.join(sk, d, "SKILL.md")
        if not os.path.isfile(p):
            continue
        m = re.search(r"^description:\s*(.+)$", open(p, encoding="utf-8").read(), re.M)
        desc = m.group(1).strip() if m else ""
        if d in deep:
            s = re.split(r"(?<=[.!?])\s", desc, maxsplit=1)[0]
            out.append((f"skill {d}", "Skill tool", (s[:177] + "...") if len(s) > 180 else s))
    return out


def rows_selftests(root):
    sc = os.path.join(root, "scripts")
    names = sorted(f for f in os.listdir(sc) if re.match(r"^(test-.+\.(sh|cjs|py)|.+-test\.(py|sh|cjs))$", f))
    return names


CODE = re.compile(r"^[A-Za-z0-9_.-]+\.(?:py|sh|cjs|js)$")
SUITE = re.compile(r"^(test-.+\.(sh|cjs|py)|.+-test\.(py|sh|cjs))$")
# Sources that only NAME a script (prose, registers, conventions): no caller. Skills stay callers - a skill's steps
# are what the agent runs.
DOC_ONLY = re.compile(r"^(?:docs/|rules/|templates/.+\.md$|(?:CONVENTIONS|AGENTS|CONTRIBUTING|ONBOARDING)\.md$)")


def rows_called(root, listed):
    """Every script and helper the core ships that no level above lists, with the files that name it.

    The levels above are read from the wiring files, so a check that only ANOTHER check runs was in no level: the
    whole brain-scan stage (the scripts brain-scan-prep.py calls), the parts of the self-test, the release chain,
    the close steps, the analyses run by hand (audit of the checks 2026-11-30: 43 core checks were missing). This
    level lists the rest of scripts/ and helpers/ by construction - checks and the libraries they load alike -
    so "it is not in the catalog" means "the core does not ship it". Callers are the files that name the
    basename (or import the module): scripts, helpers, git hooks, workflows, skills, rules, docs, templates, the
    conventions and the CI workflows; a
    fixture suite is no caller (a test triggers nothing)."""
    files = []
    for d in ("scripts", "helpers"):
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            if CODE.match(f) and not SUITE.match(f) and os.path.isfile(os.path.join(p, f)) and f"{d}/{f}" not in listed:
                files.append(f"{d}/{f}")
    sources = {}
    for d, pat in (("scripts", CODE), ("helpers", CODE), ("helpers/git-hooks", re.compile(r".+")),
                   ("workflows", re.compile(r".+\.js$")), ("rules", re.compile(r".+\.md$")),
                   (".github/workflows", re.compile(r".+\.ya?ml$")), ("hooks", re.compile(r".+\.json$")),
                   ("", re.compile(r"^(?:CONVENTIONS|AGENTS|CONTRIBUTING|ONBOARDING)\.md$"))):
        p = os.path.join(root, d)
        for f in sorted(os.listdir(p)) if os.path.isdir(p) else []:
            full = os.path.join(p, f)
            if pat.match(f) and os.path.isfile(full) and not SUITE.match(f):
                sources[(d + "/" if d else "") + f] = full
    for top, exts in (("skills", (".md",)), ("docs", (".md",)), ("templates", (".md", ".json", ".sh", ".cjs", ".py"))):
        base = os.path.join(root, top)
        for dp, _dirs, fs in os.walk(base) if os.path.isdir(base) else []:
            for f in fs:
                if f.endswith(exts):
                    full = os.path.join(dp, f)
                    sources[os.path.relpath(full, root).replace(os.sep, "/")] = full
    texts = {}
    for rel, full in sources.items():
        try:
            with open(full, encoding="utf-8", errors="replace") as fh:
                texts[rel] = fh.read()
        except OSError:
            texts[rel] = ""
    out = []
    for rel in files:
        base = os.path.basename(rel)
        pat = r"(?<![\w.-])" + re.escape(base) + r"(?![\w-])"
        stem = base[:-3]
        if base.endswith(".py") and stem.isidentifier():   # a module is named by its import, without the extension
            pat += r"|^\s*(?:import|from)\s+" + re.escape(stem) + r"\b"
        rx = re.compile(pat, re.M)
        callers = sorted(c for c, t in texts.items() if c != rel and rx.search(t))
        # A doc, a rule text or a register only NAMES a script; nothing runs it from there (Windows review of #733,
        # 2026-12-02: invariant-index.py read "named by docs/os-traps.md" - its line in a lint allow-list).
        runners = [c for c in callers if not DOC_ONLY.match(c)]
        # A tool only a person (or an opt-in hook) starts says so in its own head: `# Trigger: <when>` in the first
        # lines - the writer states the trigger, the catalog reads it (audit-audit 2026-12-14 AA-32).
        path_of_rel = os.path.join(root, rel)
        try:
            with open(path_of_rel, encoding="utf-8", errors="replace") as fh:
                head = "".join(fh.readline() for _ in range(15))
        except OSError:
            head = ""
        declared = re.search(r"^\s*(?:#|//|\*)\s*Trigger:\s*(\S.*)$", head, re.M)
        if runners:
            trig = "named by " + ", ".join(runners[:3]) + (f" (+{len(runners) - 3} more)" if len(runners) > 3 else "")
        elif declared:
            trig = "declared: " + declared.group(1).strip()
        elif callers:
            trig = "only mentioned in " + ", ".join(callers[:3]) + " - nothing runs it"
        else:
            trig = "nothing in the core names it"
        out.append((rel, trig, first_sentence(path_of_rel)))
    return out


# The manifest's three levels (docs/mechanism-without-locking.md), lowest first: shape the path > record > hold.
MANIFEST = [("shape", "Shape the path - a tool, a writer, a default, one reader: run on demand or by another check"),
            ("record", "Record - a report, a log, context added; nothing is held"),
            ("hold", "Hold - refuses a call, a turn end, a commit or a push")]
# A tool hook holds when its wiring row fails closed (`onFailure: "block"` in hooks.json or pretool-gates.json - only a
# gate that refuses calls is wired so), or when its file carries a blocking form. The forms the core's gates use: a
# literal exit 2, a JSON deny, or `return 2;` from a function whose result is handed to the exit (`process.exit(rc)`,
# `hookExit(rc)`, `process.exitCode = rc;`). A bare `return 2` alone is no hold: session-areas.cjs returns it for a CLI
# usage error and its hook path always ends with 0 (review of #1079: 8 gates blocking by `return 2` read as record).
# ponytail: a gate that blocks only through a library it loads and is not wired fail-closed still reads as record.
# ponytail: `return 2;` + an exit of an identifier is co-occurrence in the file, not data flow - it misses
# `process.exit(BLOCK)` with a constant, `return 2` without `;`, `process.exit(main())`, and reads a CLI `return 2;`
# next to an unrelated `process.exit(code)` as hold (review of #1079). Every core gate is also caught by its wiring;
# read the flow if an unwired gate is ever misfiled.
BLOCKS = re.compile(r"process\.exit\(\s*2\s*\)|process\.exitCode\s*=\s*2\b|sys\.exit\(\s*2\s*\)|\bexit 2\b|permissionDecision"
                    r"|decision['\"]?\s*:\s*['\"]block")
RETURNS_2 = re.compile(r"\breturn 2\s*;")
EXITS_RC = re.compile(r"(?:process\.exit|hookExit)\(\s*[A-Za-z_$][\w$]*\s*\)|process\.exitCode\s*=\s*[A-Za-z_$][\w$]*\s*;")


def fail_closed(root):
    """Scripts whose hook row is wired `onFailure: "block"` (hooks.json, pretool-gates.json)."""
    out = set()
    for f in ("hooks.json", "pretool-gates.json"):
        for groups in (json_file.load(f"{root}/hooks/{f}", {}).get("hooks") or {}).values():
            for g in groups or []:
                for h in g.get("hooks", []):
                    m = re.search(r"core/((?:helpers|scripts)/[\w.-]+)", h.get("command", ""))
                    if m and h.get("onFailure") == "block":
                        out.add(m.group(1))
    return out


def holds_in_file(text):
    return bool(BLOCKS.search(text) or (RETURNS_2.search(text) and EXITS_RC.search(text)))


def manifest_level(key, trig, path, closed=frozenset()):
    """shape | record | hold for one catalog row (key = its moment)."""
    if key in ("demand", "called"):
        return "shape"
    if key == "commit":
        return "hold"
    if key == "turn":
        return "hold" if trig.startswith("block") else "record"
    if key == "tool":
        # a PostToolUse hook runs after the call and cannot refuse it: a note to the agent, never a hold (review of
        # #1079). So only PreToolUse rows reach the wiring and file reads below, and `closed` keyed by script is
        # enough - a script wired fail-closed in PreToolUse can no longer lend its level to its PostToolUse row.
        if trig.startswith("PostToolUse"):
            return "record"
        if any(path.endswith("/" + c) for c in closed):
            return "hold"
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                return "hold" if holds_in_file(fh.read()) else "record"
        except OSError:
            return "record"
    return "record"   # prompt, start, end, other


def render_by_level(root, rows):
    lv = {k: [] for k, _ in MANIFEST}
    moment = {k: t for k, t, _trig, _res in LEVELS}
    closed = fail_closed(root)
    for key, items in rows.items():
        for name, trig, what in items:
            m = re.search(r"((?:scripts|helpers)/[\w./-]+\.(?:py|sh|cjs|js))", name)
            lv[manifest_level(key, trig, f"{root}/{m.group(1)}" if m else "", closed)].append((name, moment[key], trig, what))
    out = ["# Check catalog by manifest level", "",
           "Generated now by `scripts/check-catalog.py --by-level`: every check the core ships, sorted by the manifest's "
           "levels (`docs/mechanism-without-locking.md`) - shape the path before recording, recording before holding. "
           "Self-tests are left out (they test the checks).", ""]
    for k, title in MANIFEST:
        out += [f"## {title} ({len(lv[k])})", "", "| Check | Moment | Trigger | What it checks |", "|---|---|---|---|"]
        out += [f"| `{n}` | {mo} | {tr} | {w.replace('|', '/')} |" for n, mo, tr, w in lv[k]] + [""]
    return "\n".join(out)


def render(root, by_level=False):
    h = rows_hooks(root)
    rows = {"tool": h["tool"], "prompt": h["prompt"], "turn": h["turn"] + rows_stop(root),
            "commit": rows_commit(root), "start": h["start"] + rows_bootup(root), "end": h["end"],
            "demand": rows_demand(root), "other": h["other"]}
    tests = rows_selftests(root)
    total = sum(len(v) for k, v in rows.items() if k != "other")
    listed = set()
    for items in rows.values():
        for name, _trig, _what in items:
            m = re.search(r"((?:scripts|helpers)/[\w.-]+\.(?:py|sh|cjs|js))", name)
            if m:
                listed.add(m.group(1))
    rows["called"] = rows_called(root, listed)
    if by_level:
        return render_by_level(root, rows)
    out = ["# Check catalog", "",
           "Generated now by `scripts/check-catalog.py` from the files that wire the checks.", "",
           f"Every check the core ships, by the moment it runs: {total} checks wired to a moment, {len(rows['called'])} more "
           f"scripts and helpers that another check, a skill, a release step or a hand runs (or loads), and {len(tests)} "
           "self-tests that test them. A brain adds its own in its instance "
           "files (`.claude/settings.json`, `.claude/rules/stop-checks.json`); those are not listed here.", ""]
    for key, title, trigger, result in LEVELS:
        if key == "selftest":
            out += [f"## {title} ({len(tests)})", "", f"Trigger: {trigger}. Result: {result}.", "",
                    ", ".join(f"`{t}`" for t in tests), ""]
            continue
        items = rows.get(key, [])
        out += [f"## {title} ({len(items)})", "", f"Trigger: {trigger}. Result: {result}.", "",
                "| Check | Trigger | What it checks |", "|---|---|---|"]
        for name, trig, what in items:
            out.append(f"| `{name}` | {trig} | {what.replace('|', '/')} |")
        out.append("")
    return "\n".join(out)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument("--by-level", action="store_true", help="sort by the manifest's levels: shape, record, hold")
    sys.stdout.reconfigure(encoding="utf-8")  # OS-9: headers carry dashes; cp1252 on Windows would fail on them
    sys.stderr.reconfigure(encoding="utf-8")
    a = ap.parse_args(argv)
    sys.stdout.write(render(a.root, a.by_level) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
