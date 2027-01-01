#!/usr/bin/env python3
"""Suite contract check — does this repo still fit the core it claims to fit?

WHY this exists: the conventions document has said since 2026-08-03 that every suite
carries semver, a changelog and a declared core version. Measured the same day across
four suites: zero tags, zero changelogs, zero declarations. A rule nobody can run is a
rule that has already drifted — especially with two people working in parallel.

Two ways to run it, deliberately the same code:
  scripts/suite-check.py <path>...     from the brain, over the suites it mounts
  python3 suite-check.py .             inside a suite's own CI, before anything merges

Read-only, stdlib, no network. Exit 0 = every suite passes, 1 = at least one error.

Findings are graded:
  ERROR   breaks compatibility with this core — blocks
  WARN    contract asks for it, absence is survivable for now
  INFO    observation, no obligation
"""
from __future__ import annotations

import argparse
import json
import re
import shlex
import subprocess
import sys
from pathlib import Path

CORE = Path(__file__).resolve().parent.parent
# Contract lives at the core repo root; config/ is the pre-split brain layout (fallback).
_candidates = [CORE / "core-contract.json", CORE / "config" / "core-contract.json"]
CONTRACT_PATH = next((p for p in _candidates if p.exists()), _candidates[0])

HOME_PATH = re.compile(r"/(?:Users|home)/[A-Za-z0-9._-]+")
ALLOWED_HOME = re.compile(r"^/Users/Shared\b")
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".venv", "venv"}
SKIP_SUFFIX = {".png", ".jpg", ".jpeg", ".gif", ".pdf", ".zip", ".gz", ".ico", ".lock",
               ".woff", ".woff2", ".ttf", ".mp4", ".mov", ".wav"}
RELEASE_TAG = re.compile(r"^v\d+\.\d+\.\d+$")


# The core a suite's CI may take the scan from (CONVENTIONS section 9): a fork of the same name is another scanner.
CORE_REPO = "arche-goah/agent-brain"
WORKSPACE = {".", "./", "$GITHUB_WORKSPACE", "$GITHUB_WORKSPACE/"}
# a step or a job that does not run, or whose red does not count; anything but a plain `false` is no promise
SWITCHED_OFF = re.compile(r"""^\s*(continue-on-error:\s*(?!['"]?false['"]?\s*$)\S|if:\s*['"]?(false|\$\{\{\s*false\s*\}\})['"]?\s*$)""", re.M)
# a line before the scan that can skip it, move it elsewhere or hide its red (GitHub runs the script with `bash -e`)
STEERS = re.compile(r"(?:^|[;&|({])\s*(?:(?:if|while|until|for|case|function|cd|pushd|exit|exec|trap|return|eval|source)\b"
                    r"|\.\s|set\s+\+(?:\w*e|o))|<<|\(\)\s*\{|^\s*\{")


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip())


def workflow_steps(text: str):
    """Yield (step, steps before it in the job, job keys, workflow head) as lists of lines, comments stripped, the step's
    `- ` replaced by blanks. By indent: the stdlib has no YAML parser."""
    lines = [re.sub(r"(^|\s)#.*$", "", ln).rstrip() for ln in text.splitlines()]

    def first(a, b, cond):
        return next((k for k in range(a, b) if lines[k].strip() and cond(k)), b)

    for j in [k for k, ln in enumerate(lines) if re.match(r"jobs:$", ln)]:
        end = first(j + 1, len(lines), lambda k: _indent(lines[k]) == 0)
        head = lines[:j] + lines[end:]
        a = first(j + 1, end, lambda k: True)
        while a < end:
            b = first(a + 1, end, lambda k: _indent(lines[k]) <= _indent(lines[a]))
            key = first(a + 1, b, lambda k: True)
            st = first(key, b, lambda k: lines[k].strip() == "steps:" and _indent(lines[k]) == _indent(lines[key]))
            item = first(st + 1, b, lambda k: True)
            if item < b:
                dash = _indent(lines[item])
                stop = first(item, b, lambda k: _indent(lines[k]) < dash
                             or (_indent(lines[k]) == dash and not lines[k].lstrip().startswith("-")))
                marks = [k for k in range(item, stop) if lines[k].strip() and _indent(lines[k]) == dash] + [stop]
                steps = [[lines[m].replace("-", " ", 1), *lines[m + 1:n]] for m, n in zip(marks, marks[1:])]
                for i, step in enumerate(steps):
                    yield step, steps[:i], lines[a:st] + lines[stop:b], head
            a = b


def step_script(step: list):
    """(commands of the step's `run:`, one per logical line; the step's lines without the script)."""
    key = _indent(next((ln for ln in step if ln.strip()), ""))
    r = next((k for k, ln in enumerate(step) if _indent(ln) == key and re.match(r"\s*run:(\s|$)", ln)), None)
    if r is None:
        return [], step
    end = next((k for k in range(r + 1, len(step)) if step[k].strip() and _indent(step[k]) <= key), len(step))
    value, body = step[r].split("run:", 1)[1].strip(), [ln.strip() for ln in step[r + 1:end]]
    if value.startswith("|"):
        script = "\n".join(body)
    elif value.startswith(">"):
        script = "\n".join(" ".join(para.split("\n")) for para in "\n".join(body).split("\n\n"))
    else:
        script = _unquote(" ".join([value, *body]).strip())
    script = re.sub(r"\$\{\{\s*github\.workspace\s*\}\}|\$\{GITHUB_WORKSPACE\}", "$GITHUB_WORKSPACE", script)
    script = re.sub(r"\$\{\{.*?\}\}", "$EXPRESSION", script)
    return [ln for ln in re.sub(r"\\\n", " ", script).split("\n") if ln.strip()], step[:r] + step[end:]


def _unquote(value: str) -> str:
    if len(value) > 1 and value[0] == value[-1] and value[0] in "'\"":
        return value[1:-1].replace("''", "'") if value[0] == "'" else value[1:-1].replace('\\"', '"')
    return value


def innermost(key: str, *levels):
    """The value of `key:` at the innermost level that names it (step, then job, then workflow), or None."""
    for level in levels:
        found = re.findall(rf"""(?:^|[\s{{,])["']?{re.escape(key)}["']?:[ \t]*(.*)$""", "\n".join(level), re.M)
        if found:
            return _unquote(found[-1].strip())
    return None


def runs_step(text: str, step: str) -> bool:
    """Does a workflow RUN `step`? Not a comment, a step's name or a command switched off: no `||` behind it that swallows
    its red, no `continue-on-error` or `if: false` on its step or its job. Weak-checks run 2026-11-29 (S7): a probe suite
    whose only hit was a comment `# leak-scan.py disabled` plus a step with all three passed with 0 errors."""
    return any(step in cmd and not re.search(r"\|\|(?!.*\bexit\s+[1-9])", cmd.split(step, 1)[1])
               for lines, _, job, _ in workflow_steps(text) if not SWITCHED_OFF.search("\n".join(lines + job))
               for cmd in step_script(lines)[0])


def _checkout_gaps(before: list, job: list, head: list):
    """(gaps, path of the core checkout) from the actions/checkout steps in front of the scan."""
    def value(step, key):
        return re.sub(r"\$\{\{\s*env\.(\w+)\s*\}\}", lambda m: innermost(m.group(1), job, head) or "", innermost(key, step) or "")

    suite, core, gaps = False, None, []
    for step in before:
        if not re.search(r"""^\s*uses:\s*['"]?actions/checkout@""", "\n".join(step), re.M):
            continue
        repo, ref, path = (value(step, k) for k in ("repository", "ref", "path"))
        at_root = path in ("", ".", "./")
        if not repo or re.fullmatch(r"\$\{\{\s*github\.repository\s*\}\}", repo):
            full = innermost("sparse-checkout", step) is None and (not ref or "${{" in ref)
            suite = full if at_root else suite or full
        elif at_root:
            suite = False   # it replaces what lay in the workspace
        if repo.lower() == CORE_REPO:
            core = path
            gaps = [] if RELEASE_TAG.match(ref) else [f"the core checkout is not pinned to a release tag (ref: {ref or 'none'})"]
    if core is None:
        gaps = [f"its job does not check out the core ({CORE_REPO}) before the scan"]
    if not suite:
        gaps.append("the suite's own tree is not checked out in full before the scan (a core checkout needs a `path:`)")
    return gaps, core


def _call_gaps(script: list, n: int, core) -> list:
    """Is line n of the script the core's scan over the whole tree, with its exit code as the step's? What is not known to
    be harmless is a gap: argparse takes abbreviated switches and the last --root, a list of bad forms stays open."""
    steer = next((ln.strip() for ln in script[:n] if STEERS.search(ln)), None)
    gaps = [f"a line before the scan can skip it, move it or hide its red ({steer}) - give the scan a step of its own"] if steer else []
    if any("LEAK_NAMES" in ln for ln in script):
        gaps.append("the script itself touches LEAK_NAMES_*")
    lex = shlex.shlex(re.sub(r"\s\d?>>?\s*(&\d|[^\s;|&]+)", " ", script[n]), posix=True, punctuation_chars=True)
    lex.whitespace_split, lex.commenters = True, ""
    try:
        words = list(lex)
    except ValueError:
        return gaps + ["the scan's line does not parse"]
    if any(set(w) <= set("();<>|&") for w in words):
        return gaps + ["the scan shares its line with another command (`||`, `;`, `&&`, a pipe): its red can be lost"]
    while words and re.match(r"\w+=", words[0]):
        words.pop(0)
    if words and re.fullmatch(r"(.*/)?(python[\d.]*|py)(\.exe)?", words[0]):
        words.pop(0)
        while words and re.fullmatch(r"-([IBEsu]+|3[\d.]*)", words[0]):
            words.pop(0)
    if not words or not words[0].endswith("leak-scan.py"):
        return gaps + ["leak-scan.py is named, not run"]
    tool, own = (re.sub(r"^(\$GITHUB_WORKSPACE/|\./)+", "", x) for x in (words.pop(0), core or ""))
    if not re.match(r"[$/~]", tool) and not (own and tool.startswith(own.rstrip("/") + "/")):
        gaps.append(f"{tool} is not the scan of the core checkout")
    rooted, bad = False, []
    while words:
        w = words.pop(0)
        if w == "--root" or w.startswith("--root="):
            value = w[7:] if "=" in w else words.pop(0) if words else ""
            rooted = True
            if value not in WORKSPACE:
                bad.append(f"--root {value}")
        elif w == "--commits" and words:
            words.pop(0)
        elif w == "--text":
            while words and not words[0].startswith("-"):
                words.pop(0)
        elif w != "--json" and not w.startswith("--commits="):
            bad.append(w)
    if bad or not rooted:
        gaps.append("the scan does not read this repo's whole tree (`--root .` and no switch that narrows it; found: "
                    + (" ".join(bad) or "no --root") + ")")
    return gaps


def core_scan_gaps(text: str) -> list:
    """What keeps a workflow's leak-scan step from being the CORE's scan of this repo's whole tree with a required name
    list. [] = it is.

    For a suite without a copy of its own (contract 1.6.0): naming leak-scan.py is not enough. The job has to check out the
    suite and the core at a release tag, the scan has to read the whole tree (`--root .` in the workspace; without it the
    scan reads the core checkout) and its red has to count, and the list comes from the secret with LEAK_NAMES_REQUIRED=1
    (or the dependabot exception the core's own CI uses) - the innermost value counts. Several scans: one complete one is
    enough, else the gaps of the best one."""
    best = None
    for step, before, job, head in workflow_steps(text):
        script, keys = step_script(step)
        if SWITCHED_OFF.search("\n".join(keys + job)):
            continue
        for n, cmd in enumerate(script):
            if "leak-scan.py" not in cmd:
                continue
            gaps, core = _checkout_gaps(before, job, head)
            gaps += _call_gaps(script, n, core)
            where = innermost("working-directory", keys, job, head)
            if where is not None and re.sub(r"\$\{\{\s*github\.workspace\s*\}\}", "$GITHUB_WORKSPACE", where) not in WORKSPACE:
                gaps.append(f"the scan runs in another directory (working-directory: {where})")
            shell = innermost("shell", keys, job, head)
            if shell is not None and not re.fullmatch(r"bash|sh", shell):
                gaps.append(f"its shell may not stop at a red (shell: {shell})")
            if not re.fullmatch(r"\$\{\{\s*secrets\.\w+\s*\}\}", innermost("LEAK_NAMES_JSON", keys, job, head) or ""):
                gaps.append("LEAK_NAMES_JSON does not come from a secret")
            if not re.fullmatch(r"1|\$\{\{\s*github\.actor\s*==\s*'dependabot\[bot\]'\s*&&\s*'0'\s*\|\|\s*'1'\s*\}\}",
                                innermost("LEAK_NAMES_REQUIRED", keys, job, head) or ""):
                gaps.append("LEAK_NAMES_REQUIRED is not 1")
            if best is None or len(gaps) < len(best):
                best = gaps
    return ["no step runs leak-scan.py"] if best is None else best


def git_out(repo: Path, *args: str) -> str:
    try:
        return subprocess.run(["git", "-C", str(repo), *args],
                              capture_output=True, text=True, timeout=15).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def single_branch(repo: Path) -> bool:
    """True for a `git clone --single-branch` checkout: its fetch refspec names one branch, not
    refs/heads/*. Offline on purpose - asking origin cost ~45 s of fixture time per run."""
    specs = git_out(repo, "config", "--get-all", "remote.origin.fetch").splitlines()
    return bool(specs) and not any("refs/heads/*" in s for s in specs)


# Shipped hook templates (templates/suite/hooks/, 2026-11-04): a suite with an npm MCP server copies
# ensure-deps.cjs + hooks.json unchanged; the plugin's name comes from its manifest. Measured
# 2026-11-03 on the macOS instance: two suites carried the same 105 lines, differing only in the
# five lines naming the suite, and a fix in one copy reached no other. A copy that differs from
# this core's template is a WARN, not an ERROR: a suite may deviate with a reason it writes down.
HOOK_TEMPLATES = ("hooks/ensure-deps.cjs", "hooks/ensure-link.cjs", "hooks/hooks.json")
# ensure-link.cjs (2026-11-25) is the one writer of the mcp/node_modules link and the server's preload:
# after `claude plugin update` the first MCP connect ran before the SessionStart hook relinked, failed,
# and the harness cached the failure (measured 2026-11-13 on the Windows instance, grandma3-next 1.2.0).
PRELOAD = "hooks/ensure-link.cjs"


def hook_template_findings(repo: Path, core: Path = CORE) -> list:
    out = []
    # The core itself carries the templates and wires its own gates in hooks/hooks.json: no suite copy
    # to judge (measured 2026-11-06 on the Windows instance: suite-check on the core warned on its own
    # hooks.json).
    if (repo / "templates" / "suite" / "hooks").is_dir():
        return out
    for rel in HOOK_TEMPLATES:
        own, tpl = repo / rel, core / "templates" / "suite" / rel
        if not own.is_file() or not tpl.is_file():
            continue
        norm = lambda p: p.read_bytes().replace(b"\r\n", b"\n")
        if norm(own) == norm(tpl):
            out.append(("INFO", f"{rel}: equals the core template"))
        else:
            out.append(("WARN", f"{rel}: differs from the core template templates/suite/{rel} - take the "
                                "template unchanged (the plugin name is read from plugin.json), or say why not"))
    if (repo / "hooks" / "ensure-deps.cjs").is_file() and (core / "templates" / "suite" / PRELOAD).is_file():
        if not (repo / PRELOAD).is_file():
            out.append(("WARN", f"{PRELOAD}: missing - the template ensure-deps.cjs requires it; copy "
                                f"templates/suite/{PRELOAD} unchanged"))
        mcp = repo / ".mcp.json"
        if mcp.is_file() and PRELOAD not in mcp.read_text(encoding="utf-8", errors="replace"):
            out.append(("WARN", f".mcp.json: the server start does not preload {PRELOAD} - start it as "
                                f"`node --require ${{CLAUDE_PLUGIN_ROOT}}/{PRELOAD} <server>`, or the first "
                                "connect after a plugin update fails before the SessionStart hook relinks"))
        # ensure-link.cjs puts a SYMLINK at mcp/node_modules; the usual line `node_modules/` matches folders only
        # (measured 2026-12-21: two suites; a clone loaded in place then reads as changed and its update is refused).
        ign = repo / ".gitignore"
        lines = ign.read_text(encoding="utf-8", errors="replace").splitlines() if ign.is_file() else []
        if not any(re.fullmatch(r"/?(?:\*\*/|mcp/)?node_modules", x.strip()) for x in lines):
            out.append(("WARN", ".gitignore: mcp/node_modules is a symlink (ensure-link.cjs) and stays untracked - "
                                "write `node_modules` without the trailing slash"))
    return out


def repo_slug(text: str) -> str:
    """owner/name out of a GitHub slug or a git URL, lowercase; '' if none."""
    m = re.search(r"([^/:\s]+/[^/:\s]+?)(?:\.git)?/?$", str(text or "").strip())
    return m.group(1).lower() if m else ""


def marketplace_findings(repo: Path):
    """A marketplace in the repo pins release tags, never a branch (AGENTS.md #5).

    WHY: the core carries its own public marketplace since 2026-10-31; an entry without a
    ref, on a branch, or on a tag that does not exist would reach every consumer as main or
    as a failed install. A ref is checked against the repo's tags only when the entry points
    at THIS repo (origin) — another repo's tags are not readable offline.
    """
    out = []
    mj = repo / ".claude-plugin" / "marketplace.json"
    if not mj.exists():
        return out
    try:
        plugins = json.loads(mj.read_text(encoding="utf-8")).get("plugins")
    except (json.JSONDecodeError, AttributeError) as e:
        return [("ERROR", f".claude-plugin/marketplace.json does not parse: {e}")]
    if not isinstance(plugins, list):
        return [("ERROR", ".claude-plugin/marketplace.json: 'plugins' is not a list")]
    own = repo_slug(git_out(repo, "remote", "get-url", "origin"))
    tags = set(git_out(repo, "tag", "-l").split())
    # The release this checkout ships: a pin on exactly that version is the tag the release cuts at its
    # merge, so fixes, version bump and pin travel in ONE train (operator 2026-11-02: "a whole instance
    # every day only preparing a release - that does not work"; v2.1.1 took three trains).
    try:
        cutting = "v" + str(json.loads((repo / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8")).get("version") or "")
    except (OSError, json.JSONDecodeError, AttributeError):
        cutting = ""
    if cutting == "v" or cutting in tags:
        cutting = ""  # no version, or that tag exists already: nothing is being cut here
    for p in plugins:
        name = p.get("name", "?") if isinstance(p, dict) else "?"
        src = p.get("source") if isinstance(p, dict) else None
        where = f".claude-plugin/marketplace.json: {name}"
        if isinstance(src, str):
            out.append(("ERROR", f"{where}: relative source {src!r} follows the branch the "
                                 "marketplace clone is on, not a release tag"))
            continue
        if not isinstance(src, dict) or not (src.get("repo") or src.get("url")):
            continue
        ref = str(src.get("ref") or "")
        if not ref:
            out.append(("ERROR", f"{where}: no ref - the entry follows the default branch"))
        elif not RELEASE_TAG.match(ref):
            out.append(("ERROR", f"{where}: ref {ref!r} is not a release tag (vX.Y.Z)"))
        elif own and repo_slug(src.get("repo") or src.get("url")) == own:
            if ref == cutting:
                out.append(("INFO", f"{where}: ref {ref} is the release this checkout cuts "
                                    "(plugin.json) - tag it at the merge"))
            elif not tags:
                out.append(("WARN", f"{where}: no tags in this checkout (shallow clone?) - "
                                    f"ref {ref} unchecked"))
            elif ref not in tags:
                # A tag-push CI run checks out the pushed tag alone, shallow: the other pinned tags are
                # absent from the checkout, not from the repo (measured 2026-11-02, the v2.1.1 tag run:
                # "ref v2.0.0 is no tag" while v2.0.0 exists). Shallow = unchecked, like no tags at all.
                if git_out(repo, "rev-parse", "--is-shallow-repository").strip() == "true":
                    out.append(("WARN", f"{where}: ref {ref} not among the tags of this shallow "
                                        "checkout - unchecked"))
                # A single-branch clone carries only the tags its branch reaches (measured 2026-11-03:
                # `git clone --single-branch` of main, v2.0.0 on the cut-off history missing, "is no
                # tag of this repo" while origin has it). Unchecked, like a shallow checkout.
                elif single_branch(repo):
                    out.append(("WARN", f"{where}: ref {ref} not among the tags of this single-branch "
                                        "clone - unchecked (git fetch --tags)"))
                else:
                    out.append(("ERROR", f"{where}: ref {ref} is no tag of this repo"))
    return out


def parse_version(text):
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)$", str(text).strip())
    return tuple(int(g) for g in m.groups()) if m else None


def satisfies(core, spec):
    """Minimal range check: '>=1.2.0', '1.2.0', or '*'. Anything else is a finding."""
    spec = str(spec).strip()
    if spec == "*":
        return True, None
    m = re.match(r"^(>=|==|=)?\s*(\d+\.\d+\.\d+)$", spec)
    if not m:
        return False, f"cannot read requires_core {spec!r} — use '>=X.Y.Z', 'X.Y.Z' or '*'"
    op, want = m.group(1) or "==", parse_version(m.group(2))
    if op == ">=":
        # A major bump is breaking by definition, so >= does not cross it.
        ok = core >= want and core[0] == want[0]
        return ok, None if ok else (
            f"needs core {spec}, this core is {'.'.join(map(str, core))}"
            + (" (major differs — breaking by definition)" if core[0] != want[0] else ""))
    ok = core == want
    return ok, None if ok else f"pinned to core {spec}, this core is {'.'.join(map(str, core))}"


def tracked_files(repo: Path):
    """git ls-files, so untracked scratch and ignored instance data are out of scope."""
    try:
        out = subprocess.run(["git", "-C", str(repo), "ls-files", "-z"],
                             capture_output=True, text=True, timeout=30)
        if out.returncode == 0:
            return [repo / p for p in out.stdout.split("\0") if p]
    except (OSError, subprocess.SubprocessError):
        pass
    return [p for p in repo.rglob("*")
            if p.is_file() and not any(d in p.parts for d in SKIP_DIRS)]


def workflow_trigger_findings(text):
    """Findings for one workflow file: unfiltered push triggers, expensive runners.

    Text heuristics on purpose — stdlib has no YAML parser, and a linter that needs
    pip install would not run in the places this script runs (bare suite CI, brain).
    """
    out = []
    lines = text.splitlines()
    for i, line in enumerate(lines):
        # flow style: `on: push` / `on: [push, pull_request]`
        m = re.match(r"^on:\s*(\S.*)$", line)
        if m and re.search(r"\bpush\b", m.group(1)):
            if not re.search(r"branches|tags|paths", m.group(1)):
                out.append(("ERROR", "unfiltered `push` trigger (flow style) — every PR "
                                     "branch runs twice; filter to branches/tags like "
                                     "`push: {branches: [main], tags: ['v*']}`"))
            continue
        # block style: a `push:` mapping key — filtered iff its indented block
        # (or the same line, inline mapping) names branches/tags/paths
        m = re.match(r"^(\s+)push:\s*(.*)$", line)
        if m is None:
            continue
        indent, inline = len(m.group(1)), m.group(2)
        if re.search(r"branches|tags|paths", inline):
            continue
        filtered = False
        for nxt in lines[i + 1:]:
            if not nxt.strip() or nxt.lstrip().startswith("#"):
                continue
            if len(nxt) - len(nxt.lstrip()) <= indent:
                break
            if re.match(r"^\s*(branches|tags|paths)(-ignore)?:", nxt):
                filtered = True
                break
        if not filtered:
            out.append(("ERROR", "unfiltered `push` trigger — every PR branch runs "
                                 "twice; add `branches: [main]` (+ tags for releases)"))
    if re.search(r"runs-on:.*macos|matrix:[\s\S]*macos", text):
        out.append(("INFO", "macOS runner in use — bills 10x; keep it behind filtered "
                            "triggers only"))
    return out


PY_VERSION_PIN = re.compile(r"python-version:\s*[\"']?(3\.\d+)")


def python_floor_findings(has_py: bool, floor, ci_text: str):
    """WARNs for the declared Python floor (contract 1.4.0). Measured 2026-11-06: two suites pinned CI to 3.12
    while their code silently needed it; the Windows instance's `python` was 3.11 and the MCP server of one of
    them did not import. Nothing to say when the suite has no Python or its CI pins no version."""
    pins = set(PY_VERSION_PIN.findall(ci_text))
    if not has_py or not pins:
        return []
    if floor is None:
        return [("WARN", f"CI pins python-version {', '.join(sorted(pins))} but dependencies.json declares no "
                         "python_floor - declare the lowest version the suite supports and run a CI leg on it")]
    if not isinstance(floor, str) or not re.fullmatch(r"3\.\d+", floor):
        return [("WARN", "dependencies.json: python_floor must be a string like \"3.11\"")]
    if floor not in pins:
        return [("WARN", f"python_floor {floor} is declared but no CI workflow pins python-version {floor} - "
                         "the floor is not run")]
    return []


# An MCP server that writes its version into the code reports that number at `initialize` while the
# plugin moves on (measured 2026-11-16 on the macOS instance: four suites, two already apart — 0.2.0 vs
# 0.2.15, 1.0.0 vs 1.0.7). The version belongs to .claude-plugin/plugin.json and is read from there at start.
SERVER_SRC_SUFFIX = {".py", ".ts", ".js", ".mjs", ".cjs"}
SERVER_VERSION_LITERAL = re.compile(
    r"""(?:\bSERVER_VERSION\s*[:=]\s*["'](\d+\.\d+\.\d+)["']"""
    r"""|(?:serverInfo|McpServer|\bServer\s*\()[\s\S]{0,200}?\bversion["']?\s*[:=]\s*["'](\d+\.\d+\.\d+)["'])""")


def server_version_findings(repo: Path, files, plugin_version) -> list:
    """WARN per hardcoded MCP server version literal; says whether it already differs from plugin.json."""
    out = []
    for f in files:
        if f.suffix.lower() not in SERVER_SRC_SUFFIX or not f.is_file():
            continue
        rel = f.relative_to(repo).as_posix()
        if re.search(r"(^|/)(fixtures?|node_modules|tests?)/", rel) or re.search(r"(^|[-_.])test([-_.]|$)", f.stem):
            continue  # a test stub carries a version on purpose
        try:
            text = f.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        for m in SERVER_VERSION_LITERAL.finditer(text):
            lit = m.group(1) or m.group(2)
            line = text.count("\n", 0, m.start()) + 1
            state = ("no plugin.json version to compare" if not plugin_version
                     else f"already differs from plugin.json {plugin_version}" if lit != plugin_version
                     else "equal to plugin.json today, apart at the next release")
            out.append(("WARN", f"{rel}:{line}: MCP server version written into the code ({lit}, {state}) - "
                                "read it from .claude-plugin/plugin.json at start"))
    return out


# The context index (contract 1.7.0, CONVENTIONS §2): one file per suite that names every mandatory reading with
# its trigger, and two registers - ways that work, ways that are missing - with one cell per OS. Measured 2026-12-21
# on the macOS instance: a session handed the operator hand steps that had a headless way, because no page said which
# list to search first. WARN while the suites catch up.
CONTEXT_INDEX = "references/context-index.md"
REGISTERS = ("Ways that work", "Ways that are missing")
OS_COLUMNS = ("macOS", "Windows", "Linux")
OS_STATE = re.compile(r"\b(measured|derived|not tried)\b", re.I)
OS_NO_STATE = re.compile(r"\b(not|never)\s+(yet\s+)?measured\b", re.I)
OS_ELSEWHERE = re.compile(r"^(n/a\b|see\s+\S)", re.I)     # does not apply on this system / measured there, pointed at
OS_UNTRIED = re.compile(r"^(not tried\b.*|n/a\b.*)?$", re.I | re.S)
OS_DATE = re.compile(r"\b20\d\d-\d\d-\d\d\b")
# an empty cell, a stand-in for one, or a cell that is one whole <placeholder>; `At Gel <book>.<n>` is a way, `< 5 ms` a value
UNFILLED = re.compile(r"^\s*(-+|[—–?]|\.\.\.|…|tbd\.?|todo\.?|n/a|`?<[a-z].*>`?)?\s*$", re.I)
CELL_SPLIT = re.compile(r"(?<!\\)\|")                    # a way is often a shell command: `a \| b`
TICK_PATH = re.compile(r"`([^`\s<>*$~:{}]+\.(?:md|json|py|ps1|sh|cjs|mjs|js|ts|txt|ya?ml|toml|lua|xml)|(?!/)[^`\s<>*$~:{}]*/)`")   # a file, or a folder written with its slash
MD_LINK = re.compile(r"\]\(([^)\s]{1,500})\)")


def md_tables(text: str, wanted: tuple = ()):
    """(heading, header cells, rows) for every pipe table; heading = the last `##` line above it, or a deeper one that
    carries a `wanted` name (a register under `###` was counted to the table above it, #1151). A code fence shows a table."""
    heading, table, fence = "", [], ""
    for line in text.splitlines() + [""]:
        mark = re.match(r"\s*(```+|~~~+)", line)
        if mark and (not fence or mark.group(1).startswith(fence)):
            fence = "" if fence else mark.group(1)
        if fence:
            line = ""
        if line.lstrip().startswith("|"):
            table.append([c.strip() for c in CELL_SPLIT.split(line.strip().removeprefix("|").removesuffix("|"))])
            continue
        if len(table) >= 2:
            yield heading, table[0], table[2:]
        table = []
        deeper = re.match(r"#{3,6}\s+(.*)", line)
        if line.startswith("## "):
            heading = line[3:].strip()
        elif deeper and deeper.group(1).strip().lower().startswith(wanted):
            heading = deeper.group(1).strip()


def _there(path: Path) -> bool:
    try:
        return path.exists()
    except (OSError, ValueError):  # CHECK-OK: a name no system can hold is no file; Python before 3.12 throws here
        return False


def _os_cell_ok(cell: str) -> bool:
    if OS_ELSEWHERE.search(cell):
        return True
    if UNFILLED.search(cell) or OS_NO_STATE.search(cell) or not OS_STATE.search(cell):
        return False
    return bool(OS_DATE.search(cell)) or not re.search(r"\bmeasured\b", cell, re.I)


def _unfilled(rows, col) -> list:
    return [i + 1 for i, r in enumerate(rows) if col >= len(r) or UNFILLED.search(r[col])]


def context_index_findings(repo: Path, rel: str = CONTEXT_INDEX) -> list:
    if (repo / "templates" / "suite").is_dir():
        return []  # the core carries the template, it is no suite
    doc = repo / rel
    if not doc.is_file():
        return [("WARN", f"{rel}: missing - the suite's one context file (mandatory readings with their trigger, "
                         "ways that work and ways that are missing, one cell per OS; CONVENTIONS §2, skeleton "
                         "templates/suite/" + CONTEXT_INDEX + ")")]
    text = doc.read_text(encoding="utf-8", errors="replace")
    out = []
    tables = list(md_tables(text, ("mandatory reading", *(r.lower() for r in REGISTERS))))
    reading = [t for t in tables if t[0].lower().startswith("mandatory reading")]
    if not reading:
        out.append(("WARN", f"{rel}: no `## Mandatory reading` table"))
    for _, head, rows in reading:
        col = next((i for i, h in enumerate(head) if h.lower().startswith("when")), None)
        if col is None:
            out.append(("WARN", f"{rel}: the Mandatory reading table has no When column"))
            continue
        bad = _unfilled(rows, col)
        if not rows or bad:
            out.append(("WARN", f"{rel}: mandatory reading without a when (row {', '.join(map(str, bad)) or 'none'})"))
        col = next((i for i, h in enumerate(head) if h.lower().startswith("read")), None)
        if col is None:
            out.append(("WARN", f"{rel}: the Mandatory reading table has no Read column"))
        elif _unfilled(rows, col):
            out.append(("WARN", f"{rel}: mandatory reading names nothing to read (row {', '.join(map(str, _unfilled(rows, col)))})"))
    # Two registers, one cell per OS (operator 2026-12-21): an empty cell = not tried; a row with no cell filled
    # stands on assumption.
    for name in REGISTERS:
        regs = [t for t in tables if t[0].lower().startswith(name.lower())]
        if not regs:
            out.append(("WARN", f"{rel}: no `## {name}` register"))
        for _, head, rows in regs:
            low = [h.lower() for h in head]
            cols = [low.index(o.lower()) for o in OS_COLUMNS if o.lower() in low]
            if len(cols) < len(OS_COLUMNS):
                out.append(("WARN", f"{rel}: `{name}` lacks a column per OS ({', '.join(OS_COLUMNS)})"))
                continue
            if name == REGISTERS[0] and not rows:
                out.append(("WARN", f"{rel}: `{name}` has no row"))
            cells = lambda r: [r[c] if c < len(r) else "" for c in cols]
            for c in [i for i in range(min(2, len(head))) if i not in cols]:   # the task, and the way or the missing access
                if _unfilled(rows, c):
                    out.append(("WARN", f"{rel}: `{name}` row {', '.join(map(str, _unfilled(rows, c)))}: `{head[c]}` is not filled"))
            empty = [i + 1 for i, r in enumerate(rows) if all(OS_UNTRIED.match(c) for c in cells(r))]
            bad = [i + 1 for i, r in enumerate(rows) if i + 1 not in empty and any(c and not _os_cell_ok(c) for c in cells(r))]
            if empty:
                out.append(("WARN", f"{rel}: `{name}` row {', '.join(map(str, empty))} has no OS cell with a result - nothing tried"))
            if bad:
                out.append(("WARN", f"{rel}: `{name}` row {', '.join(map(str, bad))}: an OS cell names no state "
                                    "(date · version · measured / measured once, or derived, not tried, n/a, see <where>)"))
    dead = []
    to_read = " ".join(c for _, _, rows in reading for r in rows for c in r)   # there `rules/` is a folder to open, never a branch
    for m in TICK_PATH.finditer(text):
        # one word with a slash behind it may be a branch prefix (`feat/`): only a folder inside a folder is surely a path
        if (not re.fullmatch(r"[^/]+/", m.group(1)) or m.group(0) in to_read) and not (_there(repo / m.group(1)) or _there(doc.parent / m.group(1))):
            dead.append(m.group(1))
    for m in MD_LINK.finditer(text):
        target = m.group(1).split("#", 1)[0]
        if target and not re.match(r"[a-z]+:", target) and "<" not in target and not _there(doc.parent / target):
            dead.append(target)
    if dead:
        out.append(("WARN", f"{rel}: does not resolve: {', '.join(sorted(set(dead))[:5])}"))
    marks = re.findall(r"GENERATED:(BEGIN|END)", text)
    if marks != ["BEGIN", "END"] * (len(marks) // 2):
        out.append(("WARN", f"{rel}: GENERATED:BEGIN and GENERATED:END do not pair"))
    readers = list(repo.glob("skills/*/SKILL.md")) + [repo / n for n in ("AGENTS.md", "CLAUDE.md", "README.md")]
    if not any(p.is_file() and rel in p.read_text(encoding="utf-8", errors="replace") for p in readers):
        out.append(("WARN", f"{rel}: no skill, AGENTS.md, CLAUDE.md or README.md points at it - nothing leads a session there"))
    return out


def check(repo: Path, contract: dict):
    """Return a list of (level, message)."""
    out = []
    add = lambda lvl, msg: out.append((lvl, msg))
    core = parse_version(contract["contract_version"])

    if not (repo / ".git").exists():
        add("WARN", "not a git repository — no history, nothing to pin")

    for rel in contract["required_files"]:
        if not (repo / rel).exists():
            add("ERROR", f"missing required file: {rel}")

    # plugin manifest
    pj = repo / ".claude-plugin" / "plugin.json"
    if pj.exists():
        try:
            data = json.loads(pj.read_text(encoding="utf-8"))
            for field in contract["plugin_required_fields"]:
                if not data.get(field):
                    add("ERROR", f".claude-plugin/plugin.json: missing {field!r}")
        except json.JSONDecodeError as e:
            add("ERROR", f".claude-plugin/plugin.json does not parse: {e}")
    out.extend(marketplace_findings(repo))
    out.extend(hook_template_findings(repo))
    out.extend(context_index_findings(repo))

    # dependency manifest + the core declaration
    dj = repo / "dependencies.json"
    live_docs_declared = False
    py_floor = None
    if dj.exists():
        try:
            data = json.loads(dj.read_text(encoding="utf-8"))
            py_floor = data.get("python_floor")
            for field in contract["dependencies_required_fields"]:
                if field not in data:
                    lvl = "ERROR" if field == "requires_core" else "WARN"
                    add(lvl, f"dependencies.json: missing {field!r}")
            # optional capability (contract 1.2.0): live documentation opts into the
            # measurement-state lint; the opt-in without the CI step is a declaration
            # nobody checks (section 9)
            if "live_docs" in data:
                if isinstance(data["live_docs"], list):
                    live_docs_declared = True
                else:
                    add("WARN", "dependencies.json: live_docs must be a list of paths or globs")
            if "requires_core" in data:
                ok, why = satisfies(core, data["requires_core"])
                if not ok:
                    add("ERROR", f"core mismatch: {why}")
        except json.JSONDecodeError as e:
            add("ERROR", f"dependencies.json does not parse: {e}")

    # the leak scan has to actually run, not just exist
    ci = repo / ".github" / "workflows"
    if ci.is_dir():
        text = "\n".join(f.read_text(encoding="utf-8", errors="replace") for f in ci.glob("*.yml"))
        for step in contract["required_ci_steps"]:
            if not runs_step(text, step):
                add("ERROR", f"no CI step runs {step} (a comment, `|| true`, `continue-on-error: true` "
                             "or `if: false` does not count)")
        if (repo / "scripts" / "leak-scan.py").exists():
            if not (repo / "core-contract.json").exists():   # the core's own scan IS the original
                add("WARN", "carries its own scripts/leak-scan.py - run the core's in CI and drop the copy "
                            "(contract 1.6.0, CONVENTIONS section 9)")
        elif runs_step(text, "leak-scan.py"):   # none at all is the error above
            gaps = min((core_scan_gaps(f.read_text(encoding="utf-8", errors="replace")) for f in ci.glob("*.yml")), key=len)
            if gaps:
                add("ERROR", "no own scripts/leak-scan.py, and CI does not run the core's scan with the name list: "
                             + "; ".join(gaps))
        if live_docs_declared and "live-doc-lint.py" not in text:
            add("WARN", "dependencies.json declares live_docs but no CI step runs live-doc-lint.py "
                        "(core scripts/live-doc-lint.py --changed <base-ref>)")
        # Actions minutes are a limited quota: an unfiltered `push` trigger runs every PR
        # branch twice (push event + pull_request event). Measured 2026-08-13: that pattern
        # used up a monthly quota mid-month and stopped CI in every repo drawing on it.
        # macOS runners count 10x, Windows 2x.
        for f in sorted(ci.glob("*.yml")):
            for lvl, msg in workflow_trigger_findings(
                    f.read_text(encoding="utf-8", errors="replace")):
                add(lvl, f"{f.relative_to(repo)}: {msg}")
    files = tracked_files(repo)
    plugin_version = None
    try:
        plugin_version = json.loads(pj.read_text(encoding="utf-8")).get("version") if pj.exists() else None
    except (OSError, json.JSONDecodeError):
        pass
    out.extend(server_version_findings(repo, files, plugin_version))
    if ci.is_dir():
        out.extend(python_floor_findings(any(f.suffix == ".py" for f in files), py_floor, text))
    # absolute home paths in anything tracked
    hits = 0
    for f in files:
        if f.suffix.lower() in SKIP_SUFFIX or not f.is_file():
            continue
        try:
            text = f.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        for m in HOME_PATH.finditer(text):
            if not ALLOWED_HOME.match(m.group(0)):
                hits += 1
                if hits <= 3:
                    add("ERROR", f"absolute home path in {f.relative_to(repo)}: {m.group(0)}")
    if hits > 3:
        add("ERROR", f"...and {hits - 3} more absolute home paths")

    # versioning: asked for by CONVENTIONS section 6, not yet blocking
    if not (repo / "CHANGELOG.md").exists():
        add("WARN", "no CHANGELOG.md — CONVENTIONS section 6 asks for one")
    try:
        tags = subprocess.run(["git", "-C", str(repo), "tag"],
                              capture_output=True, text=True, timeout=15).stdout.split()
        if not tags:
            add("WARN", "no tags — a suite without a version cannot be pinned")
        else:
            add("INFO", f"latest tag: {sorted(tags)[-1]}")
    except (OSError, subprocess.SubprocessError):
        pass
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="+", help="suite repo paths")
    ap.add_argument("--contract", default=str(CONTRACT_PATH))
    ap.add_argument("--strict", action="store_true", help="warnings block too")
    args = ap.parse_args()

    contract = json.loads(Path(args.contract).read_text(encoding="utf-8"))
    core = contract["contract_version"]
    print(f"suite-check: core contract {core}\n")

    worst = 0
    for raw in args.paths:
        repo = Path(raw).expanduser().resolve()
        if not repo.is_dir():
            print(f"!! {raw}: not a directory")
            worst = 1
            continue
        findings = check(repo, contract)
        errors = [f for f in findings if f[0] == "ERROR"]
        warns = [f for f in findings if f[0] == "WARN"]
        verdict = "FAIL" if errors else ("WARN" if warns else "OK")
        print(f"{verdict:5s} {repo.name}  ({len(errors)} error, {len(warns)} warn)")
        for lvl, msg in findings:
            print(f"        [{lvl}] {msg}")
        if errors or (args.strict and warns):
            worst = 1
        print()
    return worst


if __name__ == "__main__":
    sys.exit(main())
