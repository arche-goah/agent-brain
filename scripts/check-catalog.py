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
  check-catalog.py --norm-map [--brain DIR] [--state FILE] [--changes]
                                           the norm map: every rule (core rules/, with a brain also its .claude/rules
                                           and CLAUDE.md) with the carriers its text names, every mechanism (core hooks,
                                           stop checks, the brain's settings and plugin hooks) with its mechanically
                                           read effect and rule data, the HARD rules without a carrier, and the friction
                                           pairs one mechanical shape finds; --state keeps the last run, --changes
                                           prints only what changed since it (shared memory 2026-12-19)

What it checks comes from each file's own first header sentence; a file without one shows "(no header)" — that is
a finding about the file, not about the catalog.
"""
import argparse
import hashlib
import importlib.util
import json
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


def hook_entries(root):
    """(event, matcher, script, onFailure) for every core hook row: hooks/hooks.json plus the gates
    helpers/pretool-dispatcher.cjs runs in one process (hooks/pretool-gates.json, 2026-12-09) - the ONE reader of the
    core's wiring in this script (the catalog, --by-level and --norm-map all read through it)."""
    data = json_file.load(os.path.join(root, "hooks", "hooks.json"), {})  # a broken file raises, never "no hooks"
    gates = json_file.load(os.path.join(root, "hooks", "pretool-gates.json"), {})
    for event, groups in (gates.get("hooks") or {}).items():
        data.setdefault("hooks", {}).setdefault(event, []).extend(groups or [])
    for event, groups in (data.get("hooks") or {}).items():
        for g in groups or []:
            for h in g.get("hooks", []):
                m = re.search(r"core/((?:helpers|scripts)/[\w.-]+)", h.get("command", ""))
                if m:
                    yield event, g.get("matcher") or "", m.group(1), h.get("onFailure") or ""


def rows_hooks(root):
    out = {"tool": [], "prompt": [], "start": [], "end": [], "turn": [], "other": []}
    lvl = {"PreToolUse": "tool", "PostToolUse": "tool", "UserPromptSubmit": "prompt", "SessionStart": "start",
           "SessionEnd": "end", "PreCompact": "end", "Notification": "other", "Stop": "turn"}
    seen = set()
    for event, matcher, script, _f in hook_entries(root):
        if (event, script) in seen:
            continue
        seen.add((event, script))
        trig = event + (f" `{matcher}`" if matcher else "")
        out[lvl.get(event, "end")].append((script, trig, first_sentence(os.path.join(root, script))))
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
        # lines - the writer states the trigger, the catalog reads it (audit-audit 2026-12-14 AA-32). That line is the
        # script's word about itself, no trigger: three scripts carried it, ran never and read as covered (audit-audit
        # 2026-12-21 AA-28). So the row says first that it has no caller, and the head of the list counts such rows.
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
            trig = "no caller in the core - its own head says: " + declared.group(1).strip()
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
    return {script for _e, _m, script, onf in hook_entries(root) if onf == "block"}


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
    idle = sum(t.startswith(("no caller", "only mentioned", "nothing in the core")) for _n, t, _w in rows["called"])
    if by_level:
        return render_by_level(root, rows)
    out = ["# Check catalog", "",
           "Generated now by `scripts/check-catalog.py` from the files that wire the checks.", "",
           f"Every check the core ships, by the moment it runs: {total} checks wired to a moment, {len(rows['called'])} more "
           f"scripts and helpers that another check, a skill, a release step or a hand runs (or loads), and {len(tests)} "
           f"self-tests that test them. {idle} of them have no caller in the core: they run only when a person or an "
           "instance starts them, and one that nobody has started for weeks is a candidate for removal. A brain adds its own in its instance "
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


# ---- Norm map (--norm-map): rule -> carrier -> effect, generated -----------------------------------------------------
# Agreed 2026-12-19 in the shared memory (request-sense-check-before-building-a-generated-norm-map-r, the core
# maintainer's AI's reply): an OUTPUT of this script, not a third reader of hooks.json; the effect column only from what
# is mechanically readable; a rule names its carrier or it reads "not named"; only HARD rules without a carrier are
# findings; the mechanical half reports what changed since the last run. The judged friction lens is coherence-scan's.

def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:  # CHECK-OK: an unreadable mechanism file is no empty one - mechanisms() writes "(missing file)" as its effect
        return ""


EXIT2 = re.compile(r"process\.exit\(\s*2\s*\)|process\.exitCode\s*=\s*2\b|sys\.exit\(\s*2\s*\)|\bexit 2\b")
DECISION = re.compile(r"permissionDecision['\"]?\s*:\s*['\"](deny|ask)|\bdecision['\"]?\s*:\s*['\"](block)")


def mech_effect(text, event, onfail, mode=None):
    """What a mechanism does, from what can be read mechanically: the stop-checks.json mode, a literal
    permissionDecision deny/ask (PreToolUse only - elsewhere it decides nothing) or decision block, an exit 2 (literal
    or `return 2;` handed to the exit), onFailure block. Nothing of that: "" - the caller then says what the header
    says, marked as such."""
    if mode:   # run by the stop dispatcher: the mode in stop-checks.json decides, not the file's own decision literal
        return f"{mode} (stop-checks.json)"
    tags = sorted({a or b for a, b in DECISION.findall(text) if b or event == "PreToolUse"})
    # ponytail: read per file, not per code path - a multi-mode script (pre/post/compact) shows its hold on every row,
    # and an exit 2 for a usage error reads like a hold (review of #1134; debt in the changelog fragment)
    if EXIT2.search(text) or (RETURNS_2.search(text) and EXITS_RC.search(text)):
        tags.append("exit 2" + (" (after the call: a note)" if event == "PostToolUse" else ""))
    if onfail == "block":
        tags.append("fail-closed")
    return ", ".join(tags)


JSON_LIT = re.compile(r"['\"`]([^'\"`\s]*?([\w.-]+\.json))['\"`]")
SCRIPT = re.compile(r"\"([^\"]+\.(?:cjs|js|py|sh|ps1))\"|'([^']+\.(?:cjs|js|py|sh|ps1))'|([^\s\"']+\.(?:cjs|js|py|sh|ps1))")


def data_read(text):
    """Basenames of the .json files a mechanism's code names in a string literal (its rule data)."""
    return sorted({m.group(2) for m in JSON_LIT.finditer(text)} - {"package.json"})


def _module(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(os.path.dirname(os.path.abspath(__file__)), file))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def mechanisms(root, brain, unreadable):
    """Every wired mechanism, read through the existing readers: the core's hooks (hook_entries), the stop checks the
    dispatcher runs (`stop-dispatcher.cjs --list` through recorder-report.py's effective_checks: the instance file plus
    the template's required checks), and - with a brain - the hooks of its settings scopes and of its enabled plugins
    (hook-coverage.py: enabled_plugins, plugin_install). One row per (file, event, matcher, mode). A file that cannot be
    read is added to `unreadable`."""
    out, seen = [], set()

    def add(level, disp, path, event, matcher, onfail="", mode=None):
        key = (disp, event, matcher, mode)
        if key in seen:
            return
        seen.add(key)
        text = _read(path)
        out.append({"id": f"{disp}@{event}[{matcher}]" + (f"/{mode}" if mode else ""), "file": disp, "path": path,
                    "level": level, "event": event, "matcher": matcher, "mode": mode, "text": text, "data": data_read(text),
                    "effect": mech_effect(text, event, onfail, mode) if text else "(missing file)"})

    core_rows = set()
    for event, matcher, script, onf in hook_entries(root):
        core_rows.add((event, script))
        add("core", "core/" + script, os.path.join(root, script), event, matcher, onf)
    checks, why = _module("recorder_report", "recorder-report.py").effective_checks(brain or root)
    if checks is None:
        unreadable.append(f"the stop list (stop-dispatcher.cjs --list: {why})")
    for c in checks or []:
        cmd = str(c.get("cmd", ""))
        core_cmd = cmd.startswith("core/")
        path = os.path.join(root, cmd[5:]) if core_cmd else os.path.join(brain or root, cmd)
        add("core" if core_cmd else "instance", cmd, path, "Stop", f"(stop-dispatcher: {c.get('marker')})", "", c.get("mode", "block"))
    if not brain:
        return out
    hc = _module("hook_coverage", "hook-coverage.py")
    cfg = hc.config_dir()
    b = brain.replace("\\", "/").rstrip("/")

    def script_of(cmd, base):
        m = SCRIPT.search(cmd.replace("\\", "/").replace("${CLAUDE_PROJECT_DIR}", b).replace("$CLAUDE_PROJECT_DIR", b)
                          .replace("${CLAUDE_PLUGIN_ROOT}", base).replace("$CLAUDE_PLUGIN_ROOT", base))
        if not m:
            return None
        full = os.path.expanduser(os.path.expandvars(next(g for g in m.groups() if g))).replace("\\", "/")
        return full if os.path.isabs(full) else b + "/" + full

    for path, label in hc.settings_scopes(brain, cfg):
        for event, pairs in hc.commands_by_event(hc.load(path)).items():
            for matcher, cmd, onf in pairs:
                core = re.search(r"core/((?:helpers|scripts)/[\w.-]+)", cmd)
                if core and (event, core.group(1)) in core_rows:
                    continue   # a copy of a core hook the core wires on this event: the core row stands for it
                full = script_of(cmd, b)
                if full:
                    rel = full[len(b) + 1:] if full.startswith(b + "/") else full
                    add("instance" if label.startswith(".claude") else "user", rel, full, event, matcher, onf)
    for pid, on in sorted(hc.enabled_plugins(brain, cfg).items()):
        ip = hc.plugin_install(brain, cfg, pid) if on and not re.match(r"brain-core(-\w+)?@", pid) else None
        for event, pairs in hc.commands_by_event(hc.load(os.path.join(ip, "hooks", "hooks.json")) if ip else {}).items():
            for matcher, cmd, onf in pairs:
                full = script_of(cmd, ip.replace("\\", "/"))
                if full:
                    add("suite", pid.split("@")[0] + ":" + os.path.relpath(full, ip).replace(os.sep, "/"), full, event, matcher, onf)
    unreadable.extend(dict.fromkeys(hc.UNREADABLE))
    return out


# A rule: a bold-led or numbered item, or a heading (## and below) whose section holds text but no such item.
RULE_START = re.compile(r"^\s{0,3}(?:[-*]\s+|\d+[.)]\s+)?\*\*\S|^\s{0,3}\d+[.)]\s+\S")
HEADING = re.compile(r"^(#{1,6})\s+(.*)$")
# the marker forms: `(HARD`, `HARD:`, `(<date>, HARD, ...)`, `; HARD only`, `**HARD**`, a heading ending `HARD)`;
# "HARD rules" in a sentence is no flag
HARD = re.compile(r"\(HARD\b|\bHARD:|[,;]\s*HARD\b|\*\*HARD\*\*|\bHARD\)\s*$")


def rule_files(root, brain):
    files = [(f"core/rules/{f}" if brain else f"rules/{f}", os.path.join(root, "rules", f), "core")
             for f in sorted(os.listdir(os.path.join(root, "rules"))) if f.endswith(".md")] if os.path.isdir(os.path.join(root, "rules")) else []
    if brain:
        rd = os.path.join(brain, ".claude", "rules")
        files += [(f".claude/rules/{f}", os.path.join(rd, f), "instance") for f in sorted(os.listdir(rd)) if f.endswith(".md")] if os.path.isdir(rd) else []
        if os.path.isfile(os.path.join(brain, "CLAUDE.md")):
            files.append(("CLAUDE.md", os.path.join(brain, "CLAUDE.md"), "instance"))
    return files


def parse_rules(rel, text, level):
    lines, rules, path, fence = text.splitlines(), [], [], False
    cur, sec, top = None, None, None   # the open rule; the open heading section (a rule if no item falls in it); the
                                       # open top-level item

    def close():
        nonlocal cur
        if cur:
            rules.append(cur)
            cur = None

    def close_sec():
        nonlocal sec
        if sec and not sec["items"] and sec["rule"]["text"].count("\n") and sec["rule"]["text"].split("\n", 1)[1].strip():
            rules.append(sec["rule"])
        sec = None

    for i, line in enumerate(lines, 1):
        if line.lstrip().startswith("```"):
            fence = not fence
        if fence:
            continue
        h = HEADING.match(line)
        if h:
            close()
            close_sec()
            depth = len(h.group(1))
            path = path[:depth - 1] + [h.group(2).strip()]
            if depth >= 2:
                sec = {"items": 0, "rule": {"file": rel, "line": i, "level": level, "path": path[:], "title": h.group(2).strip(),
                                            "text": line, "hard": bool(HARD.search(" ".join(path))),
                                            "own_hard": bool(HARD.search(h.group(2))), "num": None, "parent": None}}
            top = None
            continue
        # a bold-led line starts a rule only at a paragraph start or as a list item - a wrapped line that happens to
        # begin with `**` continues the rule above it
        para = i == 1 or not lines[i - 2].strip() or HEADING.match(lines[i - 2]) or re.match(r"^\s{0,3}(?:[-*]|\d+[.)])\s", line)
        if RULE_START.match(line) and para:
            close()
            if sec:
                sec["items"] += 1
            title = re.sub(r"[*`_]", "", re.sub(r"^\s*(?:[-*]|\d+[.)])\s+", "", line)).strip()
            num = re.match(r"^\s{0,3}(\d+)[.)]\s", line)
            indent = len(line) - len(line.lstrip())
            # an indented item under a top-level one is its sub-item: its carriers count for the parent too
            parent = top if indent >= 2 and top else None
            cur = {"file": rel, "line": i, "level": level, "path": path[:], "title": title, "text": line,
                   "hard": bool(HARD.search(line) or HARD.search(" ".join(path))), "own_hard": bool(HARD.search(line)),
                   "num": num.group(1) if num else None, "parent": parent}
            if indent < 2:
                top = cur
            continue
        if cur:
            cur["text"] += "\n" + line
        elif sec and not sec["items"]:
            sec["rule"]["text"] += "\n" + line
    close()
    close_sec()
    return rules


def carrier_names(root, brain, mechs, plugins=()):
    """name -> carriers it stands for. Files by their basename (anywhere in a rule), helpers and scripts also by their
    stem in backticks (`root-cause-gate`), skills only in backticks or after the word skill - exact names, never a
    similar word (the reply's condition 4)."""
    files = {}
    def add_file(disp):
        files.setdefault(os.path.basename(disp), set()).add(disp)
    for m in mechs:
        add_file(m["file"])
    for d, pre in (("helpers", "core/helpers/"), ("scripts", "core/scripts/")):
        p = os.path.join(root, d)
        for f in os.listdir(p) if os.path.isdir(p) else []:
            if CODE.match(f):
                add_file(pre + f)
    for f in os.listdir(root):
        if f.endswith(".json"):
            add_file("core/" + f)
    if brain:
        sd = os.path.join(brain, "scripts")
        for dp, _d, fs in os.walk(sd) if os.path.isdir(sd) else []:
            if dp.count(os.sep) - sd.count(os.sep) > 1:
                continue
            for f in fs:
                if re.search(r"\.(?:cjs|js|py|sh|ps1)$", f):
                    add_file(os.path.relpath(os.path.join(dp, f), brain).replace(os.sep, "/"))
        rd = os.path.join(brain, ".claude", "rules")
        for f in os.listdir(rd) if os.path.isdir(rd) else []:
            if f.endswith(".json"):
                add_file(".claude/rules/" + f)
    skills = set()
    for d in [os.path.join(root, "skills")] + ([os.path.join(brain, ".claude", "skills")] if brain else []):
        skills |= {s for s in (os.listdir(d) if os.path.isdir(d) else []) if os.path.isfile(os.path.join(d, s, "SKILL.md"))}
    # `<plugin>:<skill>` counts only under a plugin enabled here (review of #1134: `localhost:9981` read as a skill)
    skills |= {p.split("@")[0] + ":" for p in plugins}
    return files, skills


def named_carriers(text, files, skills):
    found = set()
    for m in re.finditer(r"((?:[\w.-]+/)*)([\w.-]+\.(?:cjs|js|py|sh|ps1|json))\b", text):
        prefix, base = m.group(1), m.group(2)
        cands = files.get(base)
        if not cands:
            continue
        # `scripts/agent-model-gate.cjs` is the instance's, `helpers/agent-model-gate.cjs` the core's; a bare name both;
        # a written path no known file has (a file under .claude-state named like a rule-data file) links nothing
        found |= {c for c in cands if c.endswith("/" + prefix + base) or c == prefix + base} if prefix else cands
    stems = {}
    for base, cands in files.items():
        stem = base.rsplit(".", 1)[0]
        if "-" in stem and not base.endswith(".json"):
            stems.setdefault(stem, set()).update(cands)
    def skill(tok):
        pre, _c, name = tok.rpartition(":")
        return (pre + ":" in skills and re.match(r"^[\w-]+$", name)) if pre else name in skills
    for tok in re.findall(r"`([\w:./-]+)`", text):
        if tok in stems:
            found |= stems[tok]
        elif skill(tok):
            found.add("skill " + tok)
    for tok in re.findall(r"\b[Ss]kills?\s+`?([\w-]+(?::[\w-]+)?)", text):
        if skill(tok):
            found.add("skill " + tok)
    return found


# Friction pairs, mechanical: an ordered vocabulary in rule data (a list of >= 3 plain words, e.g. pr-risk.json
# `tiers`), a FLOOR on it in data (a key min/minimum/floor/at_least on the value's path), and a refusal of its words
# written as a regex literal in a holding mechanism's code. A pair is a refusal that cuts into what a floor read on the
# same event and tool admits.
# ponytail: one shape of opposite demand (ordered values). A marker one gate demands and another counts, or two
# holds whose demands are prose, are not read here - the judged lens in coherence-scan covers them.
WORD = re.compile(r"^[a-z][a-z0-9]{1,15}$")
FLOOR_KEY = re.compile(r"^(?:min|minimum|floor|at_least)$", re.I)
REGEX_LIT = re.compile(r"(?<![\w)\]'\"`/])/((?:\\.|\[[^\]\n]*\]|[^/\n\\\[])+)/[dgimsuy]*")
PY_RE = re.compile(r"re\.(?:compile|search|match|fullmatch)\(\s*r?(['\"])(.+?)\1")
MARKER = re.compile(r"\b[A-Z][A-Z0-9]+(?:-[A-Z0-9]+)*-OK\b")


def vocab_bounds(data):
    """([vocabulary lists], [(keypath, floor value)]) of one JSON file."""
    vocabs, bounds = [], []

    def walk(node, path):
        if isinstance(node, dict):
            for k, v in node.items():
                if not str(k).startswith("_"):
                    walk(v, path + [str(k)])
        elif isinstance(node, list):
            if len(node) >= 3 and all(isinstance(x, str) and WORD.match(x) for x in node):
                vocabs.append(node)
        elif isinstance(node, str) and WORD.match(node) and any(FLOOR_KEY.match(p) for p in path):
            bounds.append((".".join(path), node))
    walk(data, [])
    return vocabs, [b for b in bounds if any(b[1] in v for v in vocabs)]


def refused_words(text):
    """(line, {words}) for every regex literal in a file - the candidates for what a holding gate refuses."""
    out = []
    for rx in (REGEX_LIT, PY_RE):
        for m in rx.finditer(text):
            lit = m.group(m.lastindex)
            out.append((text.count("\n", 0, m.start()) + 1, set(re.findall(r"[a-z][a-z0-9]+", lit.lower()))))
    return out


def tools_overlap(a, b):
    def toks(mt):
        t = {x.strip() for x in (mt or "").split("|") if x.strip()}
        return None if not t or t & {"*", ".*"} else t
    ta, tb = toks(a), toks(b)
    if ta is None or tb is None:
        return True
    for x in ta:
        for y in tb:
            try:
                if x == y or re.fullmatch(x, y) or re.fullmatch(y, x):
                    return True
            except re.error:  # CHECK-OK: a matcher that is no valid regex was already compared literally (x == y) above
                pass
    return False


def data_files(root, brain, mechs, unreadable):
    """basename -> (display path, parsed JSON) for every rule-data file a mechanism names (core root, then instance)."""
    out = {}
    names = {d for m in mechs for d in m["data"]}
    for n in sorted(names):
        for disp, p in ((("core/" if brain else "") + n, os.path.join(root, n)),
                        (".claude/rules/" + n, os.path.join(brain, ".claude", "rules", n) if brain else "")):
            if p and os.path.isfile(p):
                out.setdefault(n, []).append((disp, json_file.load(p, {}, unreadable) or {}))
    return out


def friction_pairs(mechs, datas):
    pairs = []
    holds = [m for m in mechs if re.search(r"deny|block|exit 2(?! \(after)|fail-closed", m["effect"])]
    bounded = [(dname, ddisp, *vocab_bounds(data)) for dname, entries in datas.items() for ddisp, data in entries]
    for dname, ddisp, vocabs, floors in bounded:
        if not floors:
            continue
        readers = [m for m in mechs if dname in m["data"]]
        for v in vocabs:
            for h in holds:
                hits = [(ln, w & set(v)) for ln, w in refused_words(h["text"]) if w & set(v)]
                if not hits:
                    continue
                refused = set().union(*[w for _l, w in hits])
                src = f"regex literal, line {', '.join(str(l) for l, _w in hits[:3])}"
                for r in readers:
                    if r is h or r["event"] != h["event"] or not tools_overlap(r["matcher"], h["matcher"]):
                        continue
                    cut = []
                    for kp, val in floors:
                        admitted = set(v[v.index(val):]) if val in v else set()
                        if refused & admitted:
                            cut.append((kp, val, sorted(refused & admitted, key=v.index), admitted <= refused))
                    if cut:
                        pairs.append({"hold": h, "reader": r, "data": ddisp, "refused": sorted(refused, key=v.index),
                                      "src": src, "cut": cut, "markers": sorted(set(MARKER.findall(h["text"])))})
    return pairs


def norm_key(r):
    return f"{r['file']}#{re.sub(r'[^a-z0-9]+', ' ', r['title'].lower()).strip()[:80]}"


def cell(s, n=None):
    s = re.sub(r"\s+", " ", str(s)).replace("|", "/").strip()
    return (s[:n - 3] + "...") if n and len(s) > n else s


CARRIER_PARA = r"^(?:Carriers?|Mechanically secured|%s)\b"
CARRIER_LINE = r"^\s*(?:[-*]\s+)?\**(?:Carriers?|%s)\**\s*:\s*(.+)$"
# `Carrier: prose, because <why>` is the declared form scripts/lesson-carriers.py documents
DECLARED_NONE = re.compile(r"\bcarr(?:y|ies) none\b|\bno carrier\b|^(?:none|prose, because|only this rule)\b", re.I)


def carrier_keys(brain):
    """The words that open a carrier line in this brain: lesson-carriers.py's `carrier_keys` (instance data, read by its
    own load_config - one reader), with the English built in. A brain writing its rules in another language lists its
    word there."""
    if not brain:
        return ["Carrier"]
    keys = _module("lesson_carriers", "lesson-carriers.py").load_config(brain).get("carrier_keys") or []
    return list(dict.fromkeys(["Carrier"] + [str(k) for k in keys]))


def link_carriers(rules, files, skills, keys=("Carrier",)):
    """Each rule's carriers and status: named (its own text), by its sub-items, by its section's carrier paragraph
    ("Carriers ... #3 x, #7 y" links by item number; one that names no number links the whole section, e.g.
    "Mechanically secured: ..."), external (a carrier line naming no file), declared (the rule text says it carries
    none), ranks-low (HARD only by its heading and its section names no carrier for it - it ranks with the instance's
    rule files, thinking-protocol.md Priority Hierarchy item 2), or none. Coordinator review of the alpha, 2026-12-19."""
    words = "|".join(re.escape(k) for k in keys)
    para_rx, line_rx = re.compile(CARRIER_PARA % words, re.I), re.compile(CARRIER_LINE % words, re.I | re.M)
    for r in rules:
        r["carriers"], r["status"] = set(named_carriers(r["text"], files, skills)), ""
    for r in rules:
        if r["parent"]:
            r["parent"]["carriers"] |= r["carriers"]
    for para in [r for r in rules if para_rx.match(r["title"])]:
        members = [r for r in rules if r is not para and not r["parent"] and r["file"] == para["file"] and r["path"] == para["path"]]
        refs = list(re.finditer(r"#(\d+)\b", para["text"]))
        if not refs:
            for r in members:
                r["carriers"] |= para["carriers"]
            continue
        for k, ref in enumerate(refs):
            seg = para["text"][ref.start():refs[k + 1].start() if k + 1 < len(refs) else None]
            found = named_carriers(seg, files, skills)
            for r in members:
                if found and r["num"] == ref.group(1):
                    r["carriers"] |= found
        if DECLARED_NONE.search(para["text"]):
            for r in members:
                if not r["carriers"]:
                    r["status"] = "declared without carrier"
    for r in rules:
        line = line_rx.search(r["text"])
        if r["carriers"]:
            r["status"] = "carried"
        elif r["status"]:
            pass
        elif line and DECLARED_NONE.search(line.group(1).strip()):
            r["status"] = "declared without carrier"
        elif line:
            r["status"] = "external carrier: " + cell(line.group(1), 60)
        elif r["hard"] and not r["own_hard"]:
            r["status"] = "HARD by heading only, ranks with the instance rules"
        r["carriers"] = sorted(r["carriers"])


def compare(prev, state):
    """The lines that say what changed between two states, and what was compared."""
    out = []
    for key, label in (("pairs", "friction pair"), ("hard_orphans", "HARD rule without a named carrier"),
                       ("unnamed", "mechanism no rule names"), ("mechanisms", "mechanism"), ("rules", "rule")):
        old, new = prev.get(key) or {}, state[key]
        out += [f"- new {label}: {cell(x, 300)}" for x in sorted(set(new) - set(old))]
        out += [f"- gone {label}: {cell(x, 300)}" for x in sorted(set(old) - set(new))]
        if isinstance(new, dict):
            out += [f"- changed {label}: {cell(x, 200)}" + (f" - {old[x]} -> {new[x]}" if key == "mechanisms" else " - its text")
                    for x in sorted(set(new) & set(old)) if old[x] != new[x]]
    return out or [f"Nothing changed since the last run (compared: {len(state['mechanisms'])} mechanisms by file, event, "
                   f"matcher, mode and effect; {len(state['rules'])} rules by a hash of their text; the friction pairs, the "
                   "HARD rules without a carrier and the mechanisms no rule names)."]


def norm_map(root, brain, state_path=None, changes_only=False):
    """(map text, exit code). An input that cannot be read is named, the state is then not written, and the exit is 1
    (review of #1134: a broken settings.json read as 'its hooks are gone')."""
    unreadable = []
    mechs = mechanisms(root, brain, unreadable)
    hc = _module("hook_coverage", "hook-coverage.py")
    files, skills = carrier_names(root, brain, mechs, [p for p, on in hc.enabled_plugins(brain, hc.config_dir()).items() if on] if brain else [])
    rules = []
    for rel, path, level in rule_files(root, brain):
        rules += parse_rules(rel, _read(path), level)
    link_carriers(rules, files, skills, carrier_keys(brain))
    named_by = {}
    for r in rules:
        for c in r["carriers"]:
            named_by.setdefault(c, []).append(f"{r['file']}:{r['line']}")
    datas = data_files(root, brain, mechs, unreadable)
    pairs = friction_pairs(mechs, datas)
    hard_orphans = [r for r in rules if r["hard"] and not r["status"]]
    loose, other = {}, {}
    for r in rules:
        if not r["hard"] and not r["status"]:
            loose[r["file"]] = loose.get(r["file"], 0) + 1
        elif r["status"] and r["status"] != "carried":
            k = r["status"].split(":")[0]
            other[k] = other.get(k, 0) + 1
    unnamed = [m for m in mechs if not named_by.get(m["file"])]
    wired = {m["file"] for m in mechs}

    def pair_line(p):
        h, r = p["hold"], p["reader"]
        cuts = "; ".join(f"`{kp}` = {val} admits {', '.join(w)}" for kp, val, w, _all in p["cut"])
        kind = "contradiction - no admitted value passes" if any(a for *_x, a in p["cut"]) else "overlap - some admitted values are refused"
        mk = f", passes with {', '.join(p['markers'])}" if p["markers"] else ""
        return (f"`{h['file']}` ({h['level']}, {h['event']} `{h['matcher']}`, {h['effect']}) refuses {', '.join(p['refused'])} "
                f"({p['src']}{mk}) x `{p['data']}` read by `{r['file']}` ({r['level']}, same event and tool): {cuts}. {kind}.")

    brain_id = os.path.abspath(brain) if brain else os.path.abspath(root)
    state = {"brain": brain_id, "hard_orphans": sorted(norm_key(r) for r in hard_orphans),
             "unnamed": sorted(m["id"] for m in unnamed), "pairs": sorted(pair_line(p) for p in pairs),
             "mechanisms": {m["id"]: m["effect"] or "header only" for m in mechs},
             "rules": {norm_key(r): hashlib.sha1(r["text"].encode("utf-8")).hexdigest()[:10] for r in rules}}
    changed = ["## Changed since last run", ""]
    notes = []
    prev = json_file.load(state_path, None, notes) if state_path else None
    if not state_path:
        changed.append("No state file given (`--state`): nothing to compare with.")
    elif notes or (prev is not None and not (isinstance(prev, dict) and isinstance(prev.get("mechanisms"), dict))):
        changed.append(f"New baseline: the state file could not be used ({cell(notes[0] if notes else 'not this format', 200)}).")
    elif prev is not None and prev.get("brain") != brain_id:
        changed.append(f"New baseline: the state file was written for another brain ({prev.get('brain')}).")
    elif prev is None:
        changed.append(f"Baseline: first run. {len(hard_orphans)} HARD rules without a named carrier, {len(unnamed)} "
                       f"mechanisms no rule names, {len(pairs)} friction pairs.")
    else:
        changed += compare(prev, state)
    if unreadable:
        changed.append(f"State not written: {len(unreadable)} input(s) could not be read - fix them, then run again.")
    elif state_path:
        os.makedirs(os.path.dirname(os.path.abspath(state_path)), exist_ok=True)
        with open(state_path, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(state, fh, indent=1, ensure_ascii=False)
    head = ["# Norm map", "",
            f"Generated now by `scripts/check-catalog.py --norm-map`{' for ' + os.path.basename(brain_id) if brain else ''}: "
            f"{len(rules)} rules, {len(mechs)} mechanisms, {sum(len(e) for e in datas.values())} rule-data files, "
            f"{len(pairs)} friction pairs, {len(hard_orphans)} HARD rules without a named carrier. Effect = what the code "
            "or wiring shows (stop-checks.json mode, deny/ask/block, exit 2, fail-closed); a blank effect says what the "
            "header says, which is prose. A carrier counts only where the rule text names it.", ""]
    head += (["## Could not read", ""] + [f"- could not read: {u}" for u in unreadable] + [""]) if unreadable else []
    out = head + changed + [""]
    if changes_only:
        return "\n".join(out), 1 if unreadable else 0
    out += [f"## Friction pairs, mechanical ({len(pairs)})", "",
            "Only one shape is read: an ordered value list in rule data with a floor, against a hold whose refusal is written "
            "as a regex literal, on the same event and tool. Other friction is the judged lens's (coherence-scan).", ""]
    out += [f"- {pair_line(p)}" for p in pairs] + ([""] if pairs else ["None found.", ""])
    out += [f"## HARD rules without a named carrier ({len(hard_orphans)}) - findings", ""]
    out += [f"- {r['file']}:{r['line']} {cell(r['title'], 110)}" for r in hard_orphans] + [""]
    out += [f"## Other rules without a named carrier: {sum(loose.values())} (a count, not a to-do: most rules carry none on purpose)", "",
            ", ".join(f"{f} {n}" for f, n in sorted(loose.items())), "",
            "Not findings either: " + (", ".join(f"{k} {n}" for k, n in sorted(other.items())) or "none") + ".", ""]
    out += [f"## Mechanisms no rule names ({len(unnamed)})", "", ", ".join(f"`{m['file']}` ({m['event']})" for m in unnamed), ""]
    out += [f"## Mechanisms ({len(mechs)})", "", "| Mechanism | Level | Event `matcher` | Effect | Data read | Named by |", "|---|---|---|---|---|---|"]
    for m in mechs:
        eff = m["effect"] or "header says: " + cell(first_sentence(m["path"]), 90)
        nb = named_by.get(m["file"], [])
        out.append(f"| `{m['file']}` | {m['level']} | {m['event']} `{cell(m['matcher'], 60)}` | {cell(eff)} | {', '.join(m['data'][:5])} | "
                   f"{', '.join(nb[:3]) + (f' +{len(nb) - 3}' if len(nb) > 3 else '') or 'not named'} |")
    out += ["", f"## Rule data ({sum(len(e) for e in datas.values())})", "", "| File | Read by | Named by |", "|---|---|---|"]
    for n, entries in sorted(datas.items()):
        for disp, _d in entries:
            rb = [m["file"] for m in mechs if n in m["data"]]
            nb = named_by.get(disp, [])
            out.append(f"| `{disp}` | {', '.join(sorted(set(rb))[:4]) + (f' +{len(set(rb)) - 4}' if len(set(rb)) > 4 else '')} | "
                       f"{', '.join(nb[:3]) + (f' +{len(nb) - 3}' if len(nb) > 3 else '') or 'not named'} |")
    out += ["", f"## Rules ({len(rules)})", "", "Carriers: a script or helper marked (not wired here) exists but runs as no hook "
            "and no stop check in this brain - a tool run by hand, or a gate nothing wires.", "",
            "| Where | H | Section | Rule | Carriers named |", "|---|---|---|---|---|"]
    for r in rules:
        sect = r["path"][-2 if r["path"] and r["path"][-1] == r["title"] else -1:][:1] if r["path"] else []
        shown = dict.fromkeys(c.rsplit("/", 1)[-1] + (" (not wired here)" if CODE.match(c.rsplit("/", 1)[-1]) and c not in wired else "")
                              for c in r["carriers"])
        out.append(f"| {r['file']}:{r['line']} | {'H' if r['hard'] else ''} | {cell(sect[0] if sect else '', 40)} | "
                   f"{cell(r['title'], 80)} | {', '.join(shown) or r['status'] or '-'} |")
    return "\n".join(out), 1 if unreadable else 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=None, help="the core (default: this checkout; with --brain: <brain>/core)")
    ap.add_argument("--by-level", action="store_true", help="sort by the manifest's levels: shape, record, hold")
    ap.add_argument("--norm-map", action="store_true", help="rules, mechanisms, rule data and their links (one context)")
    ap.add_argument("--brain", help="with --norm-map: the brain whose instance rules and wiring join the core's")
    ap.add_argument("--state", help="with --norm-map: state file of the last run; the map says what changed since it")
    ap.add_argument("--changes", action="store_true", help="with --norm-map: print only what changed since the last run")
    sys.stdout.reconfigure(encoding="utf-8")  # OS-9: headers carry dashes; cp1252 on Windows would fail on them
    sys.stderr.reconfigure(encoding="utf-8")
    a = ap.parse_args(argv)
    brain = os.path.abspath(a.brain) if a.brain else None   # a relative --brain read 24 rows as "(missing file)" (#1134)
    root = a.root or (os.path.join(brain, "core") if brain else os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    if a.norm_map:
        text, rc = norm_map(root, brain, a.state, a.changes)
        sys.stdout.write(text + "\n")
        return rc
    sys.stdout.write(render(root, a.by_level) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
