#!/usr/bin/env python3
"""Fixture for suite-check.py's marketplace check — both directions, offline, temp repos only.

Positive: entries on existing release tags of the repo itself pass; a foreign repo's tag is
not checkable offline and passes; a checkout without tags (a shallow CI clone) only warns.
Planted: no ref, a branch ref, a tag the repo does not have, a relative source and an
unparseable file must each be an ERROR. Last: the core's own marketplace.json carries no
ERROR (a WARN is allowed where the checkout has no tags).
"""
from __future__ import annotations

import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo

spec = importlib.util.spec_from_file_location("suite_check", HERE / "suite-check.py")
sc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sc)

fails = 0


def ok(cond: bool, what: str):
    global fails
    print(("PASS " if cond else "FAIL ") + what)
    if not cond:
        fails += 1


def git(repo: Path, *args: str):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


def make_repo(root: Path, name: str, tags=("v1.0.0", "v1.0.1")) -> Path:
    repo = root / name
    (repo / ".claude-plugin").mkdir(parents=True)
    git(repo, "init", "-q")
    git(repo, "remote", "add", "origin", "https://github.com/o/r.git")
    git(repo, "commit", "-q", "--allow-empty", "-m", "init")
    for t in tags:
        git(repo, "tag", t)
    return repo


def git_out_branch(repo: Path) -> str:
    return subprocess.run(["git", "-C", str(repo), "branch", "--show-current"],
                          check=True, capture_output=True, text=True).stdout.strip()


def entry(name: str, ref=None, repo="o/r") -> dict:
    src = {"source": "github", "repo": repo}
    if ref is not None:
        src["ref"] = ref
    return {"name": name, "source": src, "description": "x"}


def levels(repo: Path, plugins) -> list:
    path = repo / ".claude-plugin" / "marketplace.json"
    if isinstance(plugins, str):
        path.write_text(plugins, encoding="utf-8")
    else:
        path.write_text(json.dumps({"name": "m", "owner": {"name": "o"}, "plugins": plugins}),
                        encoding="utf-8")
    return [lvl for lvl, _ in sc.marketplace_findings(repo)]


with tempfile.TemporaryDirectory() as td:
    base = Path(td)
    repo = make_repo(base, "tagged")
    ok(levels(repo, [entry("a", "v1.0.0"), entry("a-next", "v1.0.1")]) == [],
       "stable + beta on existing tags of this repo: no finding")
    ok(levels(repo, [entry("b", "v7.7.7", repo="other/suite")]) == [],
       "a foreign repo's tag is not checked offline: no finding")
    ok(levels(repo, [entry("a")]) == ["ERROR"], "no ref (default branch): ERROR")
    ok(levels(repo, [entry("a", "main")]) == ["ERROR"], "ref on main: ERROR")
    ok(levels(repo, [entry("a", "v9.9.9")]) == ["ERROR"], "ref on a missing tag: ERROR")
    ok(levels(repo, [{"name": "a", "source": "./"}]) == ["ERROR"], "relative source: ERROR")
    ok(levels(repo, "{not json") == ["ERROR"], "unparseable marketplace.json: ERROR")
    levels(repo, [entry("a", "main")])
    contract = json.loads(sc.CONTRACT_PATH.read_text(encoding="utf-8"))
    ok(any(lvl == "ERROR" and "marketplace.json" in msg for lvl, msg in sc.check(repo, contract)),
       "check() carries the marketplace finding (wired, not only defined)")
    untagged = make_repo(base, "shallow", tags=())
    ok(levels(untagged, [entry("a", "v1.0.0")]) == ["WARN"],
       "a checkout without tags (shallow clone): WARN, not ERROR")
    # The tag-push checkout (2026-11-02, v2.1.1): shallow, holding only the pushed tag.
    git(repo, "commit", "-q", "--allow-empty", "-m", "second")
    git(repo, "tag", "v1.0.2")
    one = base / "one-tag"
    subprocess.run(["git", "clone", "-q", "--depth", "1", "--branch", "v1.0.2",
                    (repo.resolve()).as_uri(), str(one)], check=True, capture_output=True)
    (one / ".claude-plugin").mkdir(exist_ok=True)
    git(one, "remote", "set-url", "origin", "https://github.com/o/r.git")
    ok(levels(one, [entry("a", "v1.0.0"), entry("a-next", "v1.0.2")]) == ["WARN"],
       "a shallow tag checkout holding only the pushed tag: the other pin WARNs, not ERROR")
    ok(levels(repo, [entry("a", "v9.9.9")]) == ["ERROR"],
       "the same missing tag in a full checkout stays an ERROR (control)")
    # A single-branch clone (2026-11-03): complete, but only the tags its branch reaches; the
    # pinned tag sits on another line of history: unchecked = WARN. A full clone missing it = ERROR.
    orig = make_repo(base, "orig", tags=())
    git(orig, "checkout", "-q", "-b", "old")
    git(orig, "commit", "-q", "--allow-empty", "-m", "old line")
    git(orig, "tag", "v0.9.0")
    git(orig, "checkout", "-q", "-")
    git(orig, "commit", "-q", "--allow-empty", "-m", "main line")
    git(orig, "tag", "v1.0.0")
    sb = base / "single"
    subprocess.run(["git", "clone", "-q", "--single-branch", "--branch", git_out_branch(orig),
                    orig.resolve().as_uri(), str(sb)], check=True, capture_output=True)
    (sb / ".claude-plugin").mkdir(exist_ok=True)
    ok(levels(sb, [entry("a", "v0.9.0", repo=sc.repo_slug(orig.resolve().as_uri()))]) == ["WARN"],
       "a single-branch clone missing a tag origin has: WARN (git fetch --tags), not ERROR")
    full = base / "full"
    subprocess.run(["git", "clone", "-q", orig.resolve().as_uri(), str(full)], check=True, capture_output=True)
    (full / ".claude-plugin").mkdir(exist_ok=True)
    ok(levels(full, [entry("a", "v9.9.9", repo=sc.repo_slug(orig.resolve().as_uri()))]) == ["ERROR"],
       "a full clone missing the tag stays an ERROR (control)")
    # One train carries fixes + version bump + pin (2026-11-02): a pin on the version this checkout
    # ships is the tag the release cuts at its merge.
    rel = make_repo(base, "release", tags=("v1.0.0",))
    (rel / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": "p", "version": "1.0.1"}), encoding="utf-8")
    ok(levels(rel, [entry("a", "v1.0.0"), entry("a-next", "v1.0.1")]) == ["INFO"],
       "a pin on the version plugin.json ships (the tag this release cuts): INFO, not ERROR")
    ok(levels(rel, [entry("a-next", "v1.0.2")]) == ["ERROR"],
       "a pin on a missing tag that is NOT the shipped version stays an ERROR (control)")
    (rel / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": "p", "version": "1.0.0"}), encoding="utf-8")
    ok(levels(rel, [entry("a-next", "v1.0.0")]) == [],
       "the shipped version whose tag exists already: an ordinary pin, no finding (control)")

    # Hook templates (2026-11-04): a suite's copy of ensure-deps.cjs / hooks.json is judged against the
    # core's templates/suite/hooks - unchanged = INFO, edited = WARN (never ERROR), absent = nothing.
    tpl_dir = HERE.parent / "templates" / "suite" / "hooks"
    hooked = make_repo(base, "hooked")
    (hooked / "hooks").mkdir()
    for f in ("ensure-deps.cjs", "ensure-link.cjs", "hooks.json"):
        (hooked / "hooks" / f).write_bytes((tpl_dir / f).read_bytes())
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)] == ["INFO", "INFO", "INFO"],
       "hook copies equal to the core templates: INFO only")
    # ensure-link.cjs (2026-11-25): the template ensure-deps.cjs requires it, and the server start preloads it.
    preload = '{"mcpServers":{"s":{"command":"node","args":["--require","${CLAUDE_PLUGIN_ROOT}/hooks/ensure-link.cjs","x"]}}}'
    (hooked / ".mcp.json").write_text(preload.replace("--require\",\"${CLAUDE_PLUGIN_ROOT}/hooks/ensure-link.cjs\",\"", ""),
                                      encoding="utf-8")
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)] == ["INFO", "INFO", "INFO", "WARN"],
       ".mcp.json starts the server without the ensure-link preload: WARN")
    (hooked / ".mcp.json").write_text(preload, encoding="utf-8")
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)] == ["INFO", "INFO", "INFO"],
       ".mcp.json with the ensure-link preload: no WARN (control)")
    (hooked / "hooks" / "ensure-link.cjs").unlink()
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)] == ["INFO", "INFO", "WARN"],
       "ensure-deps.cjs copied without ensure-link.cjs (its require would fail): WARN")
    (hooked / "hooks" / "ensure-link.cjs").write_bytes((tpl_dir / "ensure-link.cjs").read_bytes())
    (hooked / "hooks" / "ensure-deps.cjs").write_text(
        (tpl_dir / "ensure-deps.cjs").read_text(encoding="utf-8").replace("${name}:", "my-suite:", 1), encoding="utf-8")
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)] == ["WARN", "INFO", "INFO"],
       "an edited hook copy (the suite name written in): WARN, the others still INFO")
    (hooked / "hooks" / "hooks.json").write_bytes((tpl_dir / "hooks.json").read_bytes().replace(b"\n", b"\r\n"))
    ok([lvl for lvl, _ in sc.hook_template_findings(hooked)][2] == "INFO",
       "a CRLF copy of hooks.json (Windows checkout) still equals the template")
    ok(any(lvl == "WARN" and "ensure-deps.cjs" in msg for lvl, msg in sc.check(hooked, contract)),
       "check() carries the hook-template finding (wired, not only defined)")
    ok(sc.hook_template_findings(make_repo(base, "nohooks")) == [],
       "a suite without hooks/: no finding (control)")
    (hooked / "templates" / "suite" / "hooks").mkdir(parents=True)
    ok(sc.hook_template_findings(hooked) == [],
       "the core itself (it carries templates/suite/hooks): its own hooks.json is not judged")

    # Python floor (contract 1.4.0, 2026-11-06): two suites pinned CI to 3.12 while their code silently needed it.
    ci312 = 'steps:\n  - uses: actions/setup-python@v5\n    with:\n      python-version: "3.12"\n'
    ci311 = ci312 + '  - uses: actions/setup-python@v5\n    with:\n      python-version: "3.11"\n'
    pf = sc.python_floor_findings
    ok([l for l, _ in pf(True, None, ci312)] == ["WARN"], "Python suite, CI pins 3.12, no floor declared: WARN")
    ok([l for l, _ in pf(True, "3.11", ci312)] == ["WARN"], "floor 3.11 declared but no CI leg on it: WARN")
    ok(pf(True, "3.11", ci311) == [], "floor declared and run in CI: no finding")
    ok([l for l, _ in pf(True, 3.11, ci311)] == ["WARN"], "a floor that is not a \"3.N\" string: WARN")
    ok(pf(False, None, ci312) == [], "no tracked .py files: no finding (control)")
    ok(pf(True, None, "steps:\n  - run: npm test\n") == [], "CI pins no python-version: no finding (control)")
    pyrepo = make_repo(base, "pyfloor")
    (pyrepo / "tool.py").write_text("print(1)\n", encoding="utf-8")
    (pyrepo / ".github" / "workflows").mkdir(parents=True)
    (pyrepo / ".github" / "workflows" / "ci.yml").write_text(ci312, encoding="utf-8")
    git(pyrepo, "add", "-A")
    ok(any(l == "WARN" and "python_floor" in m for l, m in sc.check(pyrepo, contract)),
       "check() carries the python-floor finding (wired, not only defined)")

    # MCP server version (2026-11-16): four suites wrote it into the code, two already apart from plugin.json.
    sv = make_repo(base, "srvver")
    (sv / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": "x", "version": "1.0.7"}), encoding="utf-8")
    (sv / "mcp").mkdir()
    (sv / "mcp" / "server.py").write_text('SERVER_VERSION = "1.0.0"\n', encoding="utf-8")
    (sv / "mcp" / "index.ts").write_text('const s = new McpServer({ name: "x", version: "1.0.7" });\n', encoding="utf-8")
    (sv / "mcp" / "fixtures").mkdir()
    (sv / "mcp" / "fixtures" / "stub.ts").write_text('new McpServer({ name: "s", version: "9.9.9" })\n', encoding="utf-8")
    git(sv, "add", "-A")
    found = [m for l, m in sc.check(sv, contract) if "MCP server version" in m]
    ok(any("server.py:1" in m and "already differs" in m for m in found), "a literal apart from plugin.json: WARN, says it differs")
    ok(any("index.ts:1" in m and "equal to plugin.json today" in m for m in found), "an equal literal: WARN, the drift trap")
    ok(not any("fixtures" in m for m in found), "a test fixture stub is no finding (control)")
    rd = make_repo(base, "srvread")
    (rd / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": "x", "version": "1.0.7"}), encoding="utf-8")
    (rd / "server.py").write_text('SERVER_VERSION = json.load(open(PLUGIN))["version"]\n', encoding="utf-8")
    git(rd, "add", "-A")
    ok(not any("MCP server version" in m for _, m in sc.check(rd, contract)), "a version read from plugin.json: no finding (control)")
    nv = make_repo(base, "srvnover")
    (nv / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": "x"}), encoding="utf-8")
    (nv / "server.py").write_text('SERVER_VERSION = "1.0.0"\n', encoding="utf-8")
    git(nv, "add", "-A")
    ok(any("server.py:1" in m and "no plugin.json version to compare" in m for _, m in sc.check(nv, contract)),
       "a literal with no plugin.json version: WARN, says there is nothing to compare")

    # Context index (contract 1.5.0, 2026-12-21): one file per suite names every mandatory reading WITH its trigger
    # and every task route WITH its evidence. A session handed the operator hand steps that had a headless way,
    # because nothing said which list to search first. WARN only - existing suites lack the file.
    GOOD = """# Example suite - context index

## Mandatory reading

| When | Read |
|---|---|
| Every session, before the first tool call | `skills/main/SKILL.md` |
| Before a release | [the release notes](../docs/release.md) |

## Ways that work

| Task | Way | macOS | Windows | Linux |
|---|---|---|---|---|
| Read the device state | tool `ex_state` | 2026-12-21 · 2.5 · measured | 2026-12-20 · 2.5 · measured once | |

## Ways that are missing

| Task | Missing access | macOS | Windows | Linux |
|---|---|---|---|---|
| Import a vendor file | the API answers false; hand only | 2026-12-21 · 2.5 · measured | derived | |
"""

    def ci_repo(name, doc=GOOD, pointer=True):
        r = make_repo(base, name)
        (r / "skills" / "main").mkdir(parents=True)
        (r / "docs").mkdir()
        (r / "docs" / "release.md").write_text("x\n", encoding="utf-8")
        (r / "skills" / "main" / "SKILL.md").write_text(
            "Read `references/context-index.md` first.\n" if pointer else "no pointer\n", encoding="utf-8")
        if doc is not None:
            (r / "references").mkdir()
            (r / "references" / "context-index.md").write_text(doc, encoding="utf-8")
        return r

    def cx(r):
        return sc.context_index_findings(r)

    ok(cx(ci_repo("cx-good")) == [], "context index with when per reading, both registers with OS cells, live links, a pointer: no finding")
    f = cx(ci_repo("cx-none", doc=None))
    ok([l for l, _ in f] == ["WARN"] and "missing" in f[0][1], "no context index: WARN (not ERROR - existing suites lack it)")
    f = cx(ci_repo("cx-nowhen", doc=GOOD.replace("| Before a release |", "|  |")))
    ok([l for l, _ in f] == ["WARN"] and "when" in f[0][1].lower(), "a mandatory reading without a when: WARN")
    f = cx(ci_repo("cx-placeholder", doc=GOOD.replace("Before a release", "<when>")))
    ok([l for l, _ in f] == ["WARN"] and "when" in f[0][1].lower(), "a when left as a <placeholder>: WARN")
    f = cx(ci_repo("cx-nowhencol", doc=GOOD.replace("| When | Read |", "| Read | Note |")))
    ok([l for l, _ in f] == ["WARN"] and "When" in f[0][1], "a mandatory-reading table without a When column: WARN")
    f = cx(ci_repo("cx-nosection", doc=GOOD.replace("## Mandatory reading", "## Reading")))
    ok([l for l, _ in f] == ["WARN"] and "Mandatory reading" in f[0][1], "no Mandatory reading section: WARN")
    f = cx(ci_repo("cx-deadtick", doc=GOOD.replace("skills/main/SKILL.md", "skills/gone/SKILL.md")))
    ok([l for l, _ in f] == ["WARN"] and "skills/gone/SKILL.md" in f[0][1], "a backticked path that does not resolve: WARN")
    f = cx(ci_repo("cx-deadlink", doc=GOOD.replace("../docs/release.md", "../docs/gone.md")))
    ok([l for l, _ in f] == ["WARN"] and "docs/gone.md" in f[0][1], "a markdown link that does not resolve: WARN")
    ok(cx(ci_repo("cx-ext", doc=GOOD + "\nSee [the vendor](https://example.com/x.md) and `<suite>/config.json`.\n")) == [],
       "a web link and a <placeholder> path are not checked as files (control)")
    f = cx(ci_repo("cx-noos", doc=GOOD.replace("| 2026-12-21 · 2.5 · measured | 2026-12-20 · 2.5 · measured once | |", "| | | |")))
    ok([l for l, _ in f] == ["WARN"] and "no OS cell" in f[0][1], "a way that works with no OS cell filled (nothing tried): WARN")
    f = cx(ci_repo("cx-noosmiss", doc=GOOD.replace("| 2026-12-21 · 2.5 · measured | derived | |", "| | | |")))
    ok([l for l, _ in f] == ["WARN"] and "no OS cell" in f[0][1], "a missing way with no OS cell filled: WARN")
    f = cx(ci_repo("cx-nostate", doc=GOOD.replace("2026-12-20 · 2.5 · measured once", "works fine")))
    ok([l for l, _ in f] == ["WARN"] and "state" in f[0][1], "an OS cell that names no state (measured / derived / not tried): WARN")
    f = cx(ci_repo("cx-oscol", doc=GOOD.replace("| macOS | Windows | Linux |\n|---|---|---|---|---|\n| Read", "| macOS | Windows | Evidence |\n|---|---|---|---|---|\n| Read")))
    ok([l for l, _ in f] == ["WARN"] and "column per OS" in f[0][1], "a register without a column per OS: WARN")
    f = cx(ci_repo("cx-nowork", doc=GOOD.replace("## Ways that work", "## Routes")))
    ok([l for l, _ in f] == ["WARN"] and "Ways that work" in f[0][1], "no Ways that work register: WARN")
    f = cx(ci_repo("cx-nomiss", doc=GOOD.split("## Ways that are missing")[0]))
    ok([l for l, _ in f] == ["WARN"] and "Ways that are missing" in f[0][1], "no Ways that are missing register: WARN")
    ok(cx(ci_repo("cx-missempty", doc=GOOD.split("| Import")[0])) == [],
       "an empty Ways that are missing register (nothing found missing): no finding (control)")
    f = cx(ci_repo("cx-workempty", doc=GOOD.replace("| Read the device state | tool `ex_state` | 2026-12-21 · 2.5 · measured | 2026-12-20 · 2.5 · measured once | |\n", "")))
    ok([l for l, _ in f] == ["WARN"] and "no row" in f[0][1], "an empty Ways that work register: WARN")
    f = cx(ci_repo("cx-nopointer", pointer=False))
    ok([l for l, _ in f] == ["WARN"] and "points" in f[0][1], "no skill, AGENTS.md, CLAUDE.md or README.md points at it: WARN")
    f = cx(ci_repo("cx-gen", doc=GOOD + "\n<!-- GENERATED:BEGIN -->\n| a | b |\n"))
    ok([l for l, _ in f] == ["WARN"] and "GENERATED" in f[0][1], "a generated block opened and never closed: WARN")
    ok(cx(ci_repo("cx-genok", doc=GOOD + "\n## Lookup (generated)\n\n<!-- GENERATED:BEGIN -->\n| a | b |\n|---|---|\n| x | y |\n<!-- GENERATED:END -->\n")) == [],
       "a closed generated lookup under its own heading is no register (control)")
    skel = HERE.parent / "templates" / "suite" / "references" / "context-index.md"
    ok(skel.is_file(), "the suite template carries the context-index skeleton")
    if skel.is_file():
        f = cx(ci_repo("cx-skeleton", doc=skel.read_text(encoding="utf-8")))
        ok(bool(f) and all(l == "WARN" for l, _ in f) and any("when" in m.lower() for _, m in f),
           "the skeleton copied unfilled: WARN on its placeholders, never silent")
    ok(any(l == "WARN" and "context-index.md" in m for l, m in sc.check(ci_repo("cx-wired", doc=None), contract)),
       "check() carries the context-index finding (wired, not only defined)")
    ok(cx(HERE.parent) == [], "the core itself (it carries templates/suite): not judged as a suite")

core_levels = [lvl for lvl, _ in sc.marketplace_findings(HERE.parent)]
ok((HERE.parent / ".claude-plugin" / "marketplace.json").exists() and "ERROR" not in core_levels,
   "the core's own marketplace.json: no ERROR")

# weak-checks run 2026-11-29 (S7): the leak scan has to RUN - a comment, `|| true`, `continue-on-error` or `if: false`
# do not count (the probe suite with all three passed with 0 errors)
OFF = """jobs:
  leaks:
    steps:
      # leak-scan.py disabled for now
      - name: scan
        if: false
        continue-on-error: true
        run: python3 scripts/leak-scan.py || true
"""
RUN = """jobs:
  leaks:
    steps:
      - name: checkout
        uses: actions/checkout@v4
        if: false
      - name: scan
        run: python3 scripts/leak-scan.py --root .
"""
ok(not sc.runs_step(OFF, "leak-scan.py"), "a leak-scan step that is commented, `|| true`, continue-on-error and if: false does not run")
ok(not sc.runs_step(OFF.replace("        if: false\n        continue-on-error: true\n", "").replace(" || true", "")
                    .replace("run: python3", "# run: python3"), "leak-scan.py"), "a commented-out run line does not run")
ok(not sc.runs_step(RUN.replace("--root .", "--root . || true"), "leak-scan.py"), "`|| true` on the run line does not run")
ok(sc.runs_step(RUN, "leak-scan.py"), "control: a plain run step runs (an `if: false` on ANOTHER step does not count)")

print(f"\n{'FAIL' if fails else 'OK'}: suite-check marketplace fixture ({fails} failing)")
sys.exit(1 if fails else 0)
