#!/usr/bin/env python3
"""local-machinery.py — where does this brain carry behaviour the shared core does not, and why?

WHY (measured 2026-10-08 on the proving brain): of 31 hook and stop-check entries, 12 ran from
the released core, 13 from three unmerged development checkouts (the whole session start and
the whole stop dispatcher among them), and 8 from the instance's own scripts — at least four of
them general mechanisms (a read gate before live systems, a time-word gate, a reconnect gate)
that no other brain had. Every brain then behaves differently, a measurement on one says nothing
about the others, and a fix made locally is a fix nobody else gets. Nothing showed it: every
hook worked, so nothing failed.

WHY THE INVENTORY (measured 2026-10-09, same brain): the first version scanned hooks, then
scripts — the search space followed each incident, not the invariant. Instance skills, rule
text, workflows, extra plugins, git hooks and scheduled jobs were never looked at, and the
deviations in them were found only when the operator asked. Three items declared "instance
only" were general (nobody checked the reason), and a near-copy of a core tool under another
name was invisible. So: one INVENTORY over every carrier type (CARRIERS below, each with a
planted case and a negative control in the fixture), declarations that must name the
instance token they rely on, a name-similarity check against the core, and one summary line.

The invariant: one system. Every item that carries behaviour runs from the core, OR it is
declared as instance machinery with the reason AND the instance-specific token it relies on,
OR it is an alpha with an expiry date. Anything else is a finding at every session start.

Declarations: `.claude/rules/local-machinery.json`
  {"identity_tokens": ["<host>", "<ip>", "<person>", "<device>", ...]   (or {"hosts": [...], ...}),
   "instance": {"<id or prefix>": {"why": "...", "evidence": "<token the item contains>",
                                   "distinct_from": "<core name it only resembles>"}},
                 (a rule section without a token may name instead "reach": "<repo file>" — the
                  reach analysis that judged it; the file must exist and contain its heading,
                  path or the declared prefix)
   "external": {"<id or prefix>": {"source": "<where it comes from>", "why": "..."}},
                 (third-party skills/plugins used as they are — not ours to port to the core)
   "alpha":   {"<id or prefix>": {"kind": "test" | "unreleased", "until": "YYYY-MM-DD", "why": "...",
                                  "core_pr": "<PR URL or owner/repo#n>",
                                  "record": "<file the test writes to, or URL / owner/repo#n>",
                                  "core_branch": "<core branch stacked onto core/, optional>"}},
                 (core_branch: the session start fetches it (5 s bound, no further fetch after a failed one)
                  and says when it is ahead of core/ or could not be fetched;
                  scripts/alpha_catch_up.py stacks it)
                 (test: a real test phase, the core port waits for it, `why` names what is measured and
                  `record` where - a file that exists and was written within `record_days` (7), or the
                  place its result stands; no record, a missing or a silent one = loud;
                  unreleased: a clear core feature wired before its release, `core_pr` required, the
                  date is an emergency brake; no kind, or unreleased without core_pr = loud)
   "review_days": 90, "review_batch": 3}
Every instance/external declaration carries "reviewed": "YYYY-MM-DD" — a deviation is judged again,
not justified once for good. Missing or older than review_days = due; the session start names the
review_batch oldest, `--review-all` (the brain-scan) lists every due one.
An item id is its repo-relative path (`~/` for the user's Claude dir, `<file>#<heading>` for a
rule section, `plugin:<id>`, `mcp:<server>`, `launchd:<file>`, `schtasks:<task>`). A key
matches when the id starts with it or a hook command contains it. The old string form
`"<path>": "<why>"` still counts as a declaration but is reported as a reason without evidence.

Usage: local-machinery.py [--repo DIR] [--home DIR] [--decl FILE] [--today YYYY-MM-DD]
                          [--list] [--carriers]
Output: nothing when every item is core or declared with evidence; otherwise one plain line per
kind of finding (`!! ` when loud; also: hook/stop-check targets that do not exist, same-named
thin wrappers of core items, carriers declared in two contradicting places) and a last line `local machinery summary: key=value ...`.
--list prints every item with its class and carrier. Exit 0 always — never blocks a start.
"""
import argparse
import csv
import datetime
import difflib
import io
import json
import os
import pathlib
import re
import shlex
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import plugin_records  # noqa: E402 - which install record of a plugin is this brain's
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)


def read_date(value):
    """The one reading of a date in the declarations: YYYY-MM-DD, blanks around it and a time behind it allowed. "" = none
    that can be read (20261001 sorts above every "2026-.." and was never past)."""
    m = re.fullmatch(r"(\d{4}-\d{2}-\d{2})(?:[T ].*)?", str(value or "").strip())
    try:
        return datetime.date.fromisoformat(m.group(1)).isoformat() if m else ""
    except ValueError:
        return ""   # CHECK-OK: no date is a finding to the caller, said as "no readable date"


def past(until, today):
    """No date, a date gone by, or none that can be read."""
    return (read_date(until) or "") < today


def until_said(until):
    return f"until {until}" if read_date(until) else f"no readable date: {until!r}, write YYYY-MM-DD" if until else "until ?"

# The session start reads this output through a pipe; unpinned, Windows Python emits the
# em dashes in the cp1252 codepage and ends lines CRLF (core register docs/os-traps.md OS-9).
try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # a stream that cannot be reconfigured
    pass

SCRIPT_EXT = (".sh", ".py", ".cjs", ".js", ".mjs", ".ps1")
TEXT_EXT = SCRIPT_EXT + (".md", ".json", ".txt", ".toml", ".yaml", ".yml", ".plist", ".xml", ".ts")
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".venv", "venv", "site-packages", ".claude-state"}
CORE_PLUGIN_PREFIXES = ("brain-core@", "brain-core-next@")  # same as plugin-scope-check.py
LOUD = ("missing", "shadow", "wrapper", "contradiction", "outside", "expired", "offmain", "clone", "edited", "general", "noevidence", "badevidence", "channels", "caughtup", "alphakind", "alpharecord", "alphabehind", "deadid")
CLASSES = LOUD + ("duplicate", "undeclared", "review")
# A deviation is not justified once and for all (operator order 2026-10-29: a local deviation must not
# stay justified once and never questioned again; past exceptions need routine review). Measured the same day on the macOS
# instance: 144 instance and 18 external declarations, none with a date — only an alpha carried one.
REVIEW_DAYS = 90
REVIEW_BATCH = 3


def review_due(decl, today, review_all=False, since_core=None, touched=None):
    """Instance/external declarations whose `reviewed` date is missing or older than review_days,
    oldest first (never reviewed = oldest). Returns (total due, the batch to show). The session start
    shows a few at a time (routine, never a wall); the brain-scan passes review_all: every DUE one. Until
    2026-12-17 it listed all of them, due or not: 200 of 360 findings of one scan were that list, 0 due.
    Each one still comes up by its own cadence or a core update that touches it. since_core (ISO date of the brain's last core update): a review older than it is due
    too (operator rule 2026-11-18, translated: "90 days, plus at every core update check local deviations
    without an expiry")."""
    # Per deviation since 2026-11-18 (drift scan, agreed between the instances): its own cadence (`review_every_days`,
    # capped by the path rule in template_deviation.cadence), and a core update makes it due only when the pin diff
    # touches it (template_deviation.touches; `touched` None = unknown, then every update counts, as before).
    try:
        import template_deviation as td
    except ImportError:  # a copy run outside scripts/ (fixture negative controls): one cadence for all, as before
        class td:  # noqa: N801
            REVIEW_DAYS = REVIEW_DAYS
            cadence = staticmethod(lambda key, d: REVIEW_DAYS)
            touches = staticmethod(lambda key, touched: True)
    batch = None if review_all else int(decl.get("review_batch") or REVIEW_BATCH)
    day = datetime.date.fromisoformat(today)
    due = []
    for sec in ("instance", "external"):
        for key, d in (decl.get(sec) or {}).items():
            rev = str(d.get("reviewed", "")) if isinstance(d, dict) else ""
            days = int(decl.get("review_days") or 0) or td.cadence(key, d)
            limit = (day - datetime.timedelta(days=days)).isoformat()
            pin = bool(since_core and rev and rev < since_core and (touched is None or td.touches(key, touched)))
            if not rev or rev < limit or pin:
                due.append((rev, sec, key, days))
    for key, d in (decl.get("alpha") or {}).items():
        until = str(d.get("until", "")) if isinstance(d, dict) else ""
        if read_date(until) > (day + datetime.timedelta(days=td.REVIEW_DAYS)).isoformat():
            due.append(("", "alpha", key, 0))  # a date more than 90 days ahead is an unlimited deviation in disguise
    due.sort()
    return len(due), [f"{key} ({sec}, until more than {td.REVIEW_DAYS} days ahead)" if sec == "alpha"
                      else f"{key} ({sec}, reviewed {rev or 'never'}, cadence {days} days)" for rev, sec, key, days in due[:batch]]


UNREADABLE = []  # one line per present file that cannot be read; main() prints them


def load(path):
    """None for a missing file, as before; a present file that cannot be read is None too, and named in UNREADABLE
    (weak-checks audit 2026-11-29: a BOM'd stop-checks.json or local-machinery.json was read as absent)."""
    return json_file.load(path, None, UNREADABLE)


def read(path, cap=262144):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(cap)
    except OSError:
        return ""


def copy_of(mine, core):
    """A same-named file is a copy of the core one when it kept at least half of its lines -
    the reading hook-coverage.py's duplicate check uses."""
    return difflib.SequenceMatcher(None, mine.splitlines(), core.splitlines(), autojunk=False).ratio() >= 0.5


def read_tree(d, cap=1 << 20):
    out, total = [], 0
    for p in sorted(pathlib.Path(d).rglob("*")):
        if total > cap:
            break
        if p.is_file() and not SKIP_DIRS & set(p.parts) and (p.suffix in TEXT_EXT or not p.suffix):
            t = read(p)
            out.append(t)
            total += len(t)
    return "\n".join(out)


def git(*args):
    try:
        r = subprocess.run(["git", *args], capture_output=True, text=True, timeout=10)
        return r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


class Ctx:
    def __init__(self, repo, home):
        self.repo_abs = os.path.abspath(repo).replace("\\", "/")
        self.root = pathlib.Path(repo).resolve()
        self.home = pathlib.Path(home).resolve()
        self.unchecked = []
        self.core_hooks = []
        self.missing = []

    def under(self, p, base):
        try:
            pathlib.Path(p).resolve().relative_to(base)
            return True
        except (ValueError, OSError):
            return False

    def rel_id(self, p):
        p = pathlib.Path(p)
        for base, pre in ((self.root, ""), (self.home, "~/")):
            try:
                return pre + p.resolve().relative_to(base).as_posix()
            except (ValueError, OSError):
                pass
        return str(p).replace("\\", "/")

    def in_core(self, p):
        return self.under(p, self.root / "core")


def item(carrier, id_, content, file=None, kind="instance", cmd=None, name=None):
    return {"carrier": carrier, "id": id_, "content": content or "", "file": file,
            "kind": kind, "cmd": cmd, "name": name}


# ---------------------------------------------------------------- hooks and stop checks

def tokens(cmd):
    norm = cmd.replace("\\", "/")
    try:
        return shlex.split(norm)
    except ValueError:
        return norm.replace('"', " ").split()


def classify(cmd, C):
    norm = cmd.replace("\\", "/")
    if "CLAUDE_PLUGIN_ROOT" in norm or "/core/" in norm:
        return "core"
    toks = tokens(cmd)
    if any(t.startswith("core/") for t in toks):
        return "core"
    if "$CLAUDE_PROJECT_DIR" in norm or "%CLAUDE_PROJECT_DIR%" in norm or "${CLAUDE_PROJECT_DIR}" in norm:
        return "instance"
    for tok in toks:
        if tok.startswith("~/"):
            tok = C.home.as_posix() + tok[1:]
        if tok.startswith("/") or (len(tok) > 2 and tok[1] == ":"):
            if tok.startswith(C.repo_abs + "/") or tok.startswith(C.root.as_posix() + "/"):
                return "instance"
            if tok.endswith(SCRIPT_EXT):
                return "outside"
    return "instance"


def cmd_target(cmd, C):
    """The script a hook command runs, as a path (it may not exist)."""
    best = None
    for tok in tokens(cmd):
        for var in ("${CLAUDE_PROJECT_DIR}", "$CLAUDE_PROJECT_DIR", "%CLAUDE_PROJECT_DIR%"):
            tok = tok.replace(var, C.repo_abs)
        # The home directory spelled the way the shell expands it (`cmd /c` on Windows
        # takes %USERPROFILE%). Unexpanded, an existing user-level hook read as "missing"
        # (measured 2026-10-10: toast.cjs present, reported as gone).
        for var in ("%USERPROFILE%", "${HOME}", "$HOME"):
            if tok.startswith(var):
                tok = C.home.as_posix() + tok[len(var):]
        if tok.startswith("~/"):
            tok = C.home.as_posix() + tok[1:]
        p = pathlib.Path(tok)
        if not p.is_absolute():
            p = C.root / tok
        if tok.endswith(SCRIPT_EXT) or p.is_file():
            best = p
    return best


def settings_files(C):
    return [C.root / ".claude" / "settings.json", C.root / ".claude" / "settings.local.json",
            C.home / ".claude" / "settings.json"]


def hook_item(carrier, cmd, C):
    kind = classify(cmd, C)
    t = cmd_target(cmd, C)
    # A target that is gone fails silently: a stop check with an absolute path into a removed
    # dev checkout just stops running (measured 2026-10-09: 8 of 11 stop checks on the proving
    # brain pointed into dev checkouts by absolute path, and no other check would notice).
    if t and not t.exists() and "CLAUDE_PLUGIN_ROOT" not in cmd:
        C.missing.append(f"{carrier}: {C.rel_id(t)}")
    if kind == "core":
        C.core_hooks.append((carrier, cmd))
        return None
    content = read(t) if t and t.is_file() else cmd
    return item(carrier, C.rel_id(t) if t else cmd, content, file=t if t and t.is_file() else None,
                kind=kind, cmd=cmd, name=t.name if t else None)


def scan_hooks(C):
    out = []
    for f in settings_files(C):
        for matchers in ((load(f) or {}).get("hooks") or {}).values():
            for m in matchers or []:
                for h in (m.get("hooks") or []) if isinstance(m, dict) else []:
                    if isinstance(h, dict) and h.get("command"):
                        out.append(hook_item("hook", h["command"], C))
    return out


def scan_stop_checks(C):
    checks = load(C.root / ".claude" / "rules" / "stop-checks.json")
    if isinstance(checks, dict):
        checks = checks.get("checks")
    out = []
    for c in checks or []:
        cmd = (c.get("cmd") or c.get("command")) if isinstance(c, dict) else None
        if cmd:
            out.append(hook_item("stop-check", cmd, C))
    return out


# ---------------------------------------------------------------- other carriers

def mcp_servers(C):
    """Every MCP server wired into this brain, from all three places Claude Code reads: the
    repo's `.mcp.json`, and `~/.claude.json` — user scope (`mcpServers`) and local scope
    (`projects[<this brain>].mcpServers`, what `claude mcp add -s local` writes). Reading only
    `.mcp.json` left a suite clone wired in local scope invisible to every check below."""
    out = dict((load(C.root / ".mcp.json") or {}).get("mcpServers") or {})
    cj = load(C.home / ".claude.json") or {}
    out.update({f"user:{k}": v for k, v in (cj.get("mcpServers") or {}).items()})
    me = os.path.normcase(os.path.realpath(str(C.root)))
    for key, proj in (cj.get("projects") or {}).items():
        if isinstance(proj, dict) and os.path.normcase(os.path.realpath(key)) == me:
            out.update({f"local:{k}": v for k, v in (proj.get("mcpServers") or {}).items()})
    return {k: v for k, v in out.items() if isinstance(v, dict)}


def scan_mcp(C):
    """MCP servers that run a file inside this brain (servers from suite checkouts are covered
    by the off-main check, package-manager servers are not local machinery)."""
    out = []
    for name, srv in mcp_servers(C).items():
        for tok in [srv.get("command") or ""] + [str(x) for x in srv.get("args") or []]:
            p = pathlib.Path(tok) if os.path.isabs(tok) else C.root / tok
            if tok and p.is_file() and C.under(p, C.root) and not C.in_core(p):
                out.append(item("mcp", f"mcp:{name}", read(p), file=p, name=p.name))
                break
    return out


def scan_git_hooks(C):
    """Effective git hooks of this brain: local core.hooksPath, else global, else .git/hooks.
    Only names without a dot run as hooks (pre-commit, pre-push, ...)."""
    if not (C.root / ".git").exists():
        return []
    local = git("-C", str(C.root), "config", "--local", "core.hooksPath")
    glob_ = git("config", "--global", "core.hooksPath")
    if local or glob_:
        raw = os.path.expanduser(local or glob_)
        d = pathlib.Path(raw) if os.path.isabs(raw) else (C.root / raw if local else pathlib.Path(raw))
    else:
        gp = git("-C", str(C.root), "rev-parse", "--git-path", "hooks")
        d = pathlib.Path(gp) if os.path.isabs(gp) else C.root / gp
    out = []
    if d.is_dir():
        for p in sorted(d.iterdir()):
            if p.is_file() and "." not in p.name and not C.in_core(p):
                kind = "instance" if C.under(p, C.root) else "outside"
                out.append(item("git-hook", C.rel_id(p), read(p), file=p, kind=kind, name=p.name))
    return out


def schtasks_today(C, needles):
    """[[task name, csv line]] of the tasks that name this brain. `schtasks /query /v` is asked once per calendar day
    (measured 2026-12-10, Windows: 7 s warm, one part of a session start killed at its 120 s limit), so a task added
    today is seen tomorrow. A query that failed or returned nothing is not kept."""
    cache = C.root / ".claude-state" / "local-machinery-schtasks.json"
    today = datetime.date.today().isoformat()
    kept = json_file.load(cache, None, [])
    if isinstance(kept, dict) and kept.get("date") == today and isinstance(kept.get("rows"), list):
        return kept["rows"]
    try:
        r = subprocess.run(["schtasks", "/query", "/fo", "csv", "/v"], capture_output=True,
                           text=True, errors="replace", timeout=60)
        rows = list(csv.reader(io.StringIO(r.stdout)))
    except (OSError, subprocess.SubprocessError, csv.Error):   # CHECK-OK: no answer = no task listed, nothing kept
        return []
    found = [[row[1], ",".join(row)] for row in rows[1:]
             if len(row) > 1 and row != rows[0] and any(n in ",".join(row).lower() for n in needles)]
    if r.returncode == 0 and len(rows) > 1:
        try:
            cache.parent.mkdir(parents=True, exist_ok=True)
            with open(cache, "w", encoding="utf-8", newline="\n") as f:
                json.dump({"date": today, "rows": found}, f)
        except OSError:   # CHECK-OK: the cache is a speed-up, never a reason to fail
            pass
    return found


def scan_scheduled(C):
    """Scheduled jobs that run something in this brain. macOS: per-user LaunchAgents;
    Windows: schtasks. Anywhere else the carrier is reported as not checked."""
    needles = {C.repo_abs.lower(), C.root.as_posix().lower()}
    needles |= {n.replace("/", "\\") for n in needles}
    la = C.home / "Library" / "LaunchAgents"
    out = []
    if la.is_dir():
        for p in sorted(la.glob("*.plist")):
            t = read(p)
            if any(n in t.lower() for n in needles):
                out.append(item("scheduled", f"launchd:{p.name}", t, file=p, name=p.stem))
        return out
    if shutil.which("schtasks"):
        for name, line in schtasks_today(C, needles):
            out.append(item("scheduled", f"schtasks:{name}", line, name=name.strip("\\")))
        return out
    C.unchecked.append("scheduled")
    return out


def enabled_plugins(C):
    """plugin id -> enabled flag, with Claude Code's precedence: local over project over user."""
    enabled = {}
    user, project, local = settings_files(C)[2], settings_files(C)[0], settings_files(C)[1]
    for f in (user, project, local):
        for pid, on in ((load(f) or {}).get("enabledPlugins") or {}).items():
            enabled[pid] = on
    return enabled


def both_channels(C):
    """Suites whose stable plugin AND its `-next` beta are enabled at once. Both ship the same
    skills, hooks and MCP server, so the session runs two versions side by side and which one
    answers is undefined. "Never both channels on" was discipline only (operator assessment of
    the beta/stable marketplace, 2026-10-11); operator word 2026-10-28: make it a start check."""
    on = {pid for pid, v in enabled_plugins(C).items() if v is True}
    out = []
    for pid in sorted(on):
        name, _, market = pid.partition("@")
        if name.endswith("-next") and f"{name[:-5]}@{market}" in on:
            out.append(f"{name[:-5]} + {name} ({market})")
    return out


def scan_plugins(C):
    """Enabled plugins that are neither the core plugin nor a suite listed in
    config/ecosystem.json (kind suite/core, field consumer_plugin)."""
    eco = (load(C.root / "config" / "ecosystem.json") or {}).get("repos") or {}
    known = {r.get("consumer_plugin") for r in eco.values()
             if isinstance(r, dict) and r.get("kind") in ("suite", "core")}
    # The marketplace plugin of a suite this brain lists IS the defined way to consume it,
    # even before ecosystem.json names it (measured 2026-10-11: grandma3-next read as undeclared).
    suites = {k.lower() for k, r in eco.items() if isinstance(r, dict) and r.get("kind") == "suite"}
    for repo, ids in published_repos(C).items():
        if repo.split("/")[-1] in suites:
            known.update(ids)
    installed = (load(C.home / ".claude" / "plugins" / "installed_plugins.json") or {}).get("plugins") or {}
    enabled = enabled_plugins(C)
    out = []
    for pid, on in sorted(enabled.items()):
        if on is not True or pid in known or pid.startswith(CORE_PLUGIN_PREFIXES):
            continue
        path = (plugin_records.own_record(installed.get(pid), C.root) or {}).get("installPath")
        content = read_tree(path) if path and os.path.isdir(path) else pid
        out.append(item("plugin", f"plugin:{pid}", content, name=pid.split("@")[0]))
    return out


# Claude Code keeps two directories of its own under ~/.claude/skills. `.trash` (any dot
# directory) holds what the harness removed - never a loaded skill. `synced/<bucket>/` holds
# the account's claude.ai skills: mostly vendor skills, but a user's OWN uploads land there
# too (measured 2026-09-30 on the Mac: six with `creatorType: user`, one of them a stale copy
# of a suite skill - exactly the local carrier this inventory exists to show). So a synced
# skill is skipped only when its bucket's manifest.json says it is Anthropic's (`creatorType:
# anthropic` on one machine, `source: anthropic*` on another - measured 2026-10-10); a user
# upload, an entry without either field and an unreadable manifest are reported.
def synced_vendor(bucket):
    m = load(bucket / "manifest.json")
    if not isinstance(m, dict):
        return set()
    out = set()
    for e in m.get("skills") or []:
        if not isinstance(e, dict):
            continue
        ct, src = str(e.get("creatorType") or ""), str(e.get("source") or "")
        if ct == "anthropic" or (not ct and src.startswith("anthropic")):
            out.update(str(e.get(k)) for k in ("skillId", "name") if e.get(k))
    return out


def scan_skills(C):
    out = []
    home = C.home / ".claude" / "skills"
    for base in (C.root / ".claude" / "skills", home):
        if base.is_dir():
            for d in sorted(base.iterdir()):
                if d.name.startswith("."):
                    continue
                if base == home and d.name == "synced" and d.is_dir() and not d.is_symlink():
                    for bucket in sorted(x for x in d.iterdir() if x.is_dir() and not x.name.startswith(".")):
                        vendor = synced_vendor(bucket)
                        for sk in sorted(x for x in bucket.iterdir() if x.is_dir() and not x.name.startswith(".")):
                            if sk.name not in vendor:
                                out.append(item("skill", C.rel_id(sk), read_tree(sk), file=sk, name=sk.name))
                    continue
                if d.is_dir() and not d.is_symlink():
                    out.append(item("skill", C.rel_id(d), read_tree(d), file=d, name=d.name))
    return out


def scan_workflows(C):
    base = C.root / ".claude" / "workflows"
    out = []
    if base.is_dir():
        for p in sorted(base.iterdir()):
            if p.is_file() and not p.is_symlink():
                out.append(item("workflow", C.rel_id(p), read(p), file=p, name=p.stem))
    return out


def md_carrier(sub, carrier):
    def scan(C):
        out = []
        for base in (C.root / ".claude" / sub, C.home / ".claude" / sub):
            if base.is_dir():
                for p in sorted(base.rglob("*.md")):
                    if p.is_file() and not p.is_symlink():
                        out.append(item(carrier, C.rel_id(p), read(p), file=p, name=p.stem))
        return out
    return scan


def sections(text):
    # A heading inside an HTML comment is no section: the templates carry their example entry
    # that way (measured 2026-10-16: feedback.md's "YYYY-MM-DD — <title of the rule>").
    cur, buf, out, comment = "(top)", [], [], False
    for ln in text.splitlines():
        m = None if comment else re.match(r"#{2,3} +(.+?)\s*$", ln)
        if m:
            out.append((cur, buf))
            cur, buf = m.group(1), []
        buf.append(ln)
        o, c = ln.rfind("<!--"), ln.rfind("-->")
        if o > c:
            comment = True
        elif c > o:
            comment = False
    out.append((cur, buf))
    return [(h, "\n".join(b)) for h, b in out if "\n".join(b).strip()]


TEMPLATES = pathlib.Path(__file__).resolve().parent.parent / "templates"


def norm(body):
    return "\n".join(ln.rstrip() for ln in body.strip().splitlines())


def template_sections(rel):
    """The sections of the core template a brain's rule file was bootstrapped from, normalised."""
    if rel == "CLAUDE.md":
        t = TEMPLATES / "CLAUDE.md"
    elif rel == ".claude/rules/feedback.md":
        t = TEMPLATES / "feedback.md"
    elif rel.startswith(".claude/rules/") and rel.count("/") == 2:
        t = TEMPLATES / "rules-instance" / rel.rsplit("/", 1)[1]
    else:
        return {}
    return {h: norm(b) for h, b in sections(read(t, cap=1 << 21))} if t.is_file() else {}


def scan_rules(C):
    """Rule text, one item per ## / ### section: a whole file always contains some instance
    token, a general rule added to it would hide behind the others. A section still identical
    to the core template it came from is core by origin, not local machinery (measured
    2026-10-16: a freshly bootstrapped brain reported 18 template sections as general)."""
    files = [C.root / "CLAUDE.md", C.root / "CLAUDE.local.md", C.home / ".claude" / "CLAUDE.md"]
    for base in (C.root / ".claude" / "rules", C.home / ".claude" / "rules"):
        if base.is_dir():
            files += sorted(base.glob("*.md"))
    out = []
    for f in files:
        if not f.is_file():
            continue
        rel, seen = C.rel_id(f), {}
        tmpl = template_sections(rel)
        for head, body in sections(read(f, cap=1 << 21)):
            seen[head] = seen.get(head, 0) + 1
            sid = f"{rel}#{head}" + (f" ({seen[head]})" if seen[head] > 1 else "")
            if seen[head] == 1 and tmpl.get(head) == norm(body):
                C.core_hooks.append(("rule", f"{sid} (template)"))
                continue
            out.append(item("rule", sid, body))
    return out


def rule_key(r, i):
    """What a rule in a rule list is called: its `id`, else its list position. The one source for the inventory
    (scan_guard_rules) and the dead-declaration reader (dead_rule_ids) - Windows review of PR 883: a second copy
    without the position fallback reported six positional declarations of existing rules as dead."""
    return str(r.get("id") or i)


def scan_guard_rules(C):
    """Guard rules of the instance (`.claude/rules/mechanism-rules.json`), one item per rule:
    a rule refuses or allows a command in this brain only, so a general one is a deviation
    like a hook (measured 2026-10-28: a rule keeping marketplace pins on the owner's word
    lived in one brain for weeks, and its read exemption refused plain reads - nothing
    reported it, the inventory looked at hooks and rule text, not at guard data). A rule whose
    pattern the core's own mechanism-rules.json or the template also carries is core."""
    rules = load(C.root / ".claude" / "rules" / "mechanism-rules.json")
    rules = (rules or {}).get("rules") if isinstance(rules, dict) else rules
    known = set()
    for f in (C.root / "core" / "mechanism-rules.json", TEMPLATES / "rules-instance" / "mechanism-rules.json"):
        data = load(f)
        data = (data or {}).get("rules") if isinstance(data, dict) else data
        known |= {r.get("pattern") for r in data or [] if isinstance(r, dict)}
    out = []
    for i, r in enumerate(rules or []):
        if not isinstance(r, dict) or not r.get("pattern"):
            continue
        rid = f".claude/rules/mechanism-rules.json#{rule_key(r, i)}"
        if r["pattern"] in known:
            C.core_hooks.append(("guard-rule", f"{rid} (core)"))
            continue
        out.append(item("guard-rule", rid, json.dumps(r, ensure_ascii=False)))
    return out


def ignored_dirs(root):
    """The folders git ignores as a whole (.gitignore, this clone's .git/info/exclude, the user's global file). Not a repo, or git silent = none: then every folder is read, as before."""
    try:
        r = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                            "--directory"], capture_output=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return set()
    names = r.stdout.decode("utf-8", "surrogateescape").split("\0") if r.returncode == 0 else []
    return {root / n.rstrip("/") for n in names if n.endswith("/")}


def scan_scripts(C):
    """Every script in the brain outside the core and the other carriers. Fixtures (test-*,
    *-test.*, test_*.py, *_test.py) belong to the script they test."""
    out = []
    # docs/research holds measurement scripts of a report — evidence beside its report, not running machinery
    # (audit-audit 2026-11-02, macOS instance: 28 of 32 "general/undeclared" items of one day were such scripts).
    # A research script that a hook or a scheduled job runs is still found: those carriers name it.
    prune = {C.root / "core", C.root / ".claude" / "skills", C.root / ".claude" / "workflows",
             C.root / "docs" / "research"}
    # A folder the brain's .gitignore names is working material (renders, captures), not machinery: on 2026-12-26 a start
    # reported 31 throwaway scripts of one day's render folders as undeclared. Same limit as above: one that is wired is named.
    prune |= ignored_dirs(C.root)
    for dirpath, dirnames, filenames in os.walk(C.root):
        dp = pathlib.Path(dirpath)
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and dp / d not in prune
                             and not (dp / d / ".git").exists() and not (dp / d).is_symlink())
        for fn in sorted(filenames):
            p = dp / fn
            if p.suffix not in SCRIPT_EXT or p.is_symlink():
                continue
            if fn.startswith(("test-", "test_")) or "-test." in fn or p.stem.endswith("_test"):
                continue
            out.append(item("script", C.rel_id(p), read(p), file=p, name=fn))
    return out


# Order matters: the first carrier that claims a file owns it (a hook's script is a hook, not
# also a loose script). The fixture removes one line at a time — keep one carrier per line.
CARRIERS = {
    "hook": scan_hooks,
    "stop-check": scan_stop_checks,
    "mcp": scan_mcp,
    "git-hook": scan_git_hooks,
    "scheduled": scan_scheduled,
    "plugin": scan_plugins,
    "skill": scan_skills,
    "workflow": scan_workflows,
    "output-style": md_carrier("output-styles", "output-style"),
    "agent": md_carrier("agents", "agent"),
    "command": md_carrier("commands", "command"),
    "rule": scan_rules,
    "guard-rule": scan_guard_rules,
    "script": scan_scripts,
}


def inventory(C):
    items, claimed = [], set()
    for scan in CARRIERS.values():
        for it in scan(C):
            if not it:
                continue
            if it["file"]:
                key = os.path.normcase(os.path.realpath(it["file"]))
                if key in claimed:
                    continue
                claimed.add(key)
            items.append(it)
    return items


# ---------------------------------------------------------------- core names

def core_names(C):
    """name -> core path, over scripts, helpers, workflows and skills of the core checkout."""
    names = {}
    core = C.root / "core"
    for sub in ("scripts", "helpers", "workflows"):
        d = core / sub
        if d.is_dir():
            for p in d.rglob("*"):
                if p.is_file() and "__pycache__" not in p.parts:
                    names.setdefault(p.name, f"{sub}/{p.name}")
                    names.setdefault(p.stem, f"{sub}/{p.name}")
    if (core / "skills").is_dir():
        for d in (core / "skills").iterdir():
            if d.is_dir():
                names.setdefault(d.name, f"skills/{d.name}")
    return names


def stem_tokens(name):
    return [t for t in re.split(r"[-_.]+", pathlib.Path(name).stem.lower()) if t]


def shared_run(a, b):
    best = 0
    for i in range(len(a)):
        for j in range(len(b)):
            k = 0
            while i + k < len(a) and j + k < len(b) and a[i + k] == b[j + k]:
                k += 1
            best = max(best, k)
    return best


_NEAR = {}   # id(core) -> (core, [(path, tokens)]): the core's tool names are tokenized once per run, not once per name


def near_duplicate(name, core):
    """A core name that shares a run of at least two name tokens (wait-mcp-restart vs
    wait-mcp-reconnect). Fixtures on the core side are not tools.
    Measured 2026-12-15 (audit-audit AA-28): 122 calls tokenized every core name again - 3.5 of 14 s of the run;
    the names are tokenized once, and a core name sharing no token with the name is not compared at all."""
    mine = stem_tokens(name)
    if len(mine) < 2:
        return None
    if _NEAR.get(id(core), (None,))[0] is not core:
        _NEAR[id(core)] = (core, [(cpath, set(t), t) for cname, cpath in sorted(core.items())
                                  if not cname.startswith(("test-", "test_")) and "-test" not in cname and "." not in cname
                                  for t in [stem_tokens(cname)]])
    ms = set(mine)
    for cpath, cset, ctoks in _NEAR[id(core)][1]:
        if ms & cset and shared_run(mine, ctoks) >= 2:
            return cpath
    return None


# ---------------------------------------------------------------- judging

def covers(k, ident):
    """A path key covers what lies under it. A `#` key covers its item, or a prefix cut at a word boundary
    (measured 2026-10-30: the declaration of mechanism-rules.json#merge covered #mergelint, a rule nobody had
    declared; measured 2026-11-02 on the Windows instance: `feedback.md#2026-` deliberately covers every dated
    section, exact-only matching left 57 items undeclared there)."""
    if "#" not in k:
        return ident.startswith(k)
    if ident == k:
        return True
    return ident.startswith(k) and (not re.match(r"\w", k[-1]) or not re.match(r"\w", ident[len(k)]))


def match(decl, it):
    keys = [k for k in decl if covers(k, it["id"]) or (it["cmd"] and k in it["cmd"])]
    return max(keys, key=len) if keys else None


def declared_live(decl, cmd, C, today):
    """Is this wired hook command a deviation the brain declared on purpose, and does the declaration
    still hold? The ONE answer for every reader outside this file (hook-coverage.py asks here).
    A key matches as everywhere in this file: it covers the id of the script the command runs
    (repo-relative, `~/` for the user's Claude dir) or it stands in the command text. An alpha that
    matches decides, as in judge(): past its date it declares nothing, whatever `instance` says. Each
    declaration needs a reason (`why`; the old string form is its own reason).
    WHY here (content review of the declared-copy fix, 2026-11-10): hook-coverage.py read the file
    itself and compared whole commands with the keys. One brain keys its declarations by command, the
    other by file path — the same declaration held on one and was unknown on the other."""
    t = cmd_target(cmd, C)
    it = {"id": C.rel_id(t) if t else cmd, "cmd": cmd}

    def section(name):
        sec = decl.get(name) if isinstance(decl, dict) else None
        return {k: v for k, v in (sec or {}).items() if str(k).strip()} if isinstance(sec, dict) else {}

    def reason(d):
        return str((d.get("why") if isinstance(d, dict) else d) or "").strip()

    alpha, inst = section("alpha"), section("instance")
    ka = match(alpha, it)
    if ka is not None:
        d = alpha[ka]
        return bool(reason(d)) and isinstance(d, dict) and not past(d.get("until"), today)
    ki = match(inst, it)
    return ki is not None and bool(reason(inst[ki]))


def identity_matcher(tokens_):
    if isinstance(tokens_, dict):
        tokens_ = [t for v in tokens_.values() for t in (v if isinstance(v, list) else [v])]
    tokens_ = [str(t) for t in tokens_ or [] if str(t).strip()]
    if not tokens_:
        return None
    alt = "|".join(re.escape(t) for t in sorted(tokens_, key=len, reverse=True))
    return re.compile(rf"(?<![A-Za-z0-9])(?:{alt})(?![A-Za-z0-9])", re.IGNORECASE)


def caught_up(C, d, it):
    """An alpha that names what it anticipates is caught up once the running core carries it
    (operator 2026-10-31: alphas are unwired with the core update, not left running until their date).
    `core_commit`: the core commit the copy anticipates - caught up when it is an ancestor of the
    core checkout's HEAD. `replaces`: the core file it copies - caught up when the core file equals
    the copy with its core-relative requires read back (`../../core/helpers/` -> `./`)."""
    core = C.root / "core"
    if not core.is_dir():
        return ""
    sha = str(d.get("core_commit") or "").strip()
    if sha:
        try:
            r = subprocess.run(["git", "-C", str(core), "merge-base", "--is-ancestor", sha, "HEAD"],
                               capture_output=True, text=True, timeout=10)
            if r.returncode == 0:
                return f"core carries {sha[:7]}"
        except (OSError, subprocess.SubprocessError):
            pass
    rep = str(d.get("replaces") or "").strip()
    if rep:
        try:
            mine = (it.get("content") or "").replace("../../core/helpers/", "./")
            theirs = (core / rep).read_text(encoding="utf-8")
            if mine.strip() and mine.strip() == theirs.strip():
                return f"core/{rep} is the same"
        except OSError:
            pass
    return ""


def judge(items, decl, C, today):
    inst, alpha = decl.get("instance") or {}, decl.get("alpha") or {}
    ext = decl.get("external") or {}
    ident = identity_matcher(decl.get("identity_tokens"))
    core = core_names(C)
    found = {c: [] for c in CLASSES}
    # A carrier listed in two contradicting places: declared "run by hand" in the core's
    # manual-tools list (read by brain-selftest.sh) yet wired to run by itself.
    manual = set((load(C.root / ".claude" / "rules" / "manual-tools.json") or {}).get("manual") or [])
    for it in items:
        it["class"] = "ok"
        name = it["name"]
        ka, ki = match(alpha, it), match(inst, it)
        # A wrapper in the command is no second declaration of the item: `bash wrap.sh name python3 x.py`
        # matches the wrapper's key by command text and x.py's key by its path (measured 2026-11-17, four
        # SessionStart scripts behind a data-frame wrapper read as "declared both instance and alpha").
        # The key that covers the item's own path decides; a contradiction needs both to cover it.
        if ka and ki and covers(ka, it["id"]) != covers(ki, it["id"]):
            ka, ki = (ka, None) if covers(ka, it["id"]) else (None, ki)
        if name and name in core and it["carrier"] in ("script", "skill", "workflow"):
            # A declared alpha copy of a core item the pin does not carry yet is the deviation
            # itself, not a shadow: measured 2026-10-27, two copies of merged core changes ahead
            # of the pin were told "remove the copy" — removing them would drop the behaviour.
            # Once the pinned core file equals the copy, the pin carries it: then it IS a shadow.
            pinned = C.root / "core" / core[name]
            calls_core = ("core/" + core[name]) in it["content"].replace("\\", "/")
            if ka and pinned.is_file() and it["content"] and read(pinned) != it["content"]:
                pass
            elif pinned.is_file() and it["content"] and not calls_core and not copy_of(it["content"], read(pinned)):
                # Same name, another tool: measured 2026-11-02/03 on two Windows brains, the
                # messaging hook scripts/telegram-notify/notify.cjs (13 % of its lines shared with
                # the core's sound helpers/notify.cjs) was told at every start to "remove the copy".
                pass
            else:
                # Same name: a thin wrapper that only calls the core one looks like a copy from
                # outside (measured 2026-10-09) — say which, the fix differs.
                cls = "wrapper" if calls_core else "shadow"
                it["class"] = cls
                found[cls].append(it["id"])
                continue
        if name in manual and it["carrier"] in ("hook", "stop-check", "git-hook", "scheduled", "mcp"):
            found["contradiction"].append(f"{it['id']} (manual-tools.json, yet wired as {it['carrier']})")
        if ka and ki:
            found["contradiction"].append(f"{it['id']} (declared both instance '{ki}' and alpha '{ka}')")
        if ka:
            caught = caught_up(C, alpha[ka], it) if isinstance(alpha[ka], dict) else ""
            if caught:
                it["class"] = "caughtup"
                found["caughtup"].append(f"{ka} ({caught})")
                continue
            until = str((alpha[ka] or {}).get("until", "")) if isinstance(alpha[ka], dict) else ""
            if past(until, today):
                it["class"] = "expired"
                found["expired"].append(f"{ka} ({until_said(until)})")
            continue
        ke = match(ext, it)
        if ke and not ki:
            src = (ext[ke] or {}).get("source", "") if isinstance(ext[ke], dict) else ""
            if not str(src).strip():
                it["class"] = "noevidence"
                found["noevidence"].append(f"{it['id']} (external without source)")
            continue
        d = inst.get(ki) if ki else None
        if ki:
            ev = d.get("evidence") if isinstance(d, dict) else None
            evs = [ev] if isinstance(ev, str) else [e for e in ev or [] if isinstance(e, str)]
            evs = [e for e in evs if len(e.strip()) >= 3]
            reach = d.get("reach") if isinstance(d, dict) else None
            if not evs and reach:
                # The reach analysis is the evidence: it must exist and name this item - or the
                # id/prefix the item is declared under (one line for a whole tool folder).
                rf = C.root / str(reach)
                txt = rf.read_text(encoding="utf-8", errors="replace") if rf.is_file() else ""
                if not any(n.split("#", 1)[-1] in txt for n in (it["id"], ki)):
                    it["class"] = "badevidence"
                    found["badevidence"].append(f"{it['id']} (reach {reach} does not name it)")
            elif not evs:
                it["class"] = "noevidence"
                found["noevidence"].append(it["id"])
            elif ident and not any(ident.search(e) for e in evs):
                # Evidence is what makes an item THIS brain's: a token of its identity, not any word the
                # item contains. Measured 2026-11-02 on the macOS instance: 33 of 122 instance declarations
                # leaned on words like a suite name ("grandma3"), a file name or a protocol ("DMX"), and a
                # private release-chain plugin stayed declared "not a core candidate" for a week.
                it["class"] = "badevidence"
                found["badevidence"].append(f"{it['id']} ({'|'.join(evs)} is no identity token of this brain)")
            elif not any(e.lower() in it["content"].lower() for e in evs):
                it["class"] = "badevidence"
                found["badevidence"].append(f"{it['id']} ({'|'.join(evs)})")
        elif it["kind"] == "outside":
            it["class"] = "outside"
            found["outside"].append(it["cmd"] or it["id"])
        elif ident and not ident.search(it["content"]):
            it["class"] = "general"
            found["general"].append(it["id"])
        else:
            it["class"] = "undeclared"
            found["undeclared"].append(it["id"])
        dup = near_duplicate(name, core) if name else None
        distinct = d.get("distinct_from") if isinstance(d, dict) else None
        if dup and not (distinct and distinct in dup):
            found["duplicate"].append(f"{it['id']} (core {dup})")
    return found


# ---------------------------------------------------------------- the two checks that are not items

def same_tree(key, top):
    # Text match first; then the real paths, because one directory has two spellings on
    # Windows — the 8.3 short name in a temp path vs git's long name (os-traps OS-8).
    if key.rstrip("/\\").replace("\\", "/") in top.replace("\\", "/"):
        return True
    if not os.path.exists(key):
        return False
    k = os.path.normcase(os.path.realpath(key)).rstrip("/\\")
    t = os.path.normcase(os.path.realpath(top))
    return t == k or t.startswith(k + os.sep)


def tool_source_tops(C):
    """Top-level checkouts outside this brain that feed it an MCP server (any scope, see
    mcp_servers) or a skill symlink -> {top: branch}."""
    paths = []
    for srv in mcp_servers(C).values():
        for tok in [srv.get("command") or ""] + [str(x) for x in srv.get("args") or []]:
            if os.path.isabs(tok) and os.path.exists(tok):
                paths.append(pathlib.Path(tok))
    skills = C.root / ".claude" / "skills"
    if skills.is_dir():
        paths += [p.resolve() for p in skills.iterdir() if p.is_symlink()]
    found = {}
    for p in paths:
        top = git("-C", str(p if p.is_dir() else p.parent), "rev-parse", "--show-toplevel")
        if not top or pathlib.Path(top).resolve() == C.root or top in found:
            continue
        found[top] = git("-C", top, "rev-parse", "--abbrev-ref", "HEAD")
    return found


def tool_sources_off_main(C, tops=None):
    """Suite working trees are fine on main and unreleased code on any other branch. Returns
    `(<checkout>, <branch>)` for every source checkout not on main/master."""
    tops = tool_source_tops(C) if tops is None else tops
    return [(t, b) for t, b in tops.items() if b and b not in ("main", "master")]


def shared_tokens(decl, C):
    """Identity tokens that are the name of a published plugin or suite repo: every brain that uses that
    suite contains them, so they mark nothing as this brain's (measured 2026-11-02: grandma3, mikrotik,
    touchosc in one brain's list made a release-chain plugin read as instance machinery)."""
    toks = decl.get("identity_tokens") or []
    if isinstance(toks, dict):
        toks = [t for v in toks.values() for t in (v if isinstance(v, list) else [v])]
    names = set()
    for repo, ids in published_repos(C).items():
        names.add(repo.split("/")[-1].lower())
        names.add(re.sub(r"-suite$", "", repo.split("/")[-1].lower()))
        for pid in ids:
            n = pid.split("@", 1)[0].lower()
            names.update({n, re.sub(r"-next$", "", n)})
    return [f"identity_tokens: {t} (the name of a published plugin or suite, not this brain's)"
            for t in toks if str(t).strip().lower() in names]


def published_repos(C):
    """{'owner/repo': ['plugin@marketplace', ...]} from every marketplace this machine has added."""
    out = {}
    for mf in (C.home / ".claude" / "plugins" / "marketplaces").glob("*/.claude-plugin/marketplace.json"):
        mkt = mf.parent.parent.name
        for p in (load(mf) or {}).get("plugins") or []:
            src = p.get("source") if isinstance(p, dict) else None
            if not (isinstance(src, dict) and p.get("name")):
                continue
            repo = src.get("repo") or ""
            if not repo:  # "url" entries (HTTPS form since 2026-11-02)
                m = re.search(r"github\.com[:/]+(.+?)(?:\.git)?/?$", src.get("url") or "")
                repo = m.group(1) if m else ""
            if repo:
                out.setdefault(repo.lower(), []).append(f"{p['name']}@{mkt}")
    return out


def clones_with_plugin(C, tops=None):
    """A suite that ships as a plugin is consumed as the plugin; a clone feeding the brain is a
    deviation even on main (operator order 2026-10-11: a clone only to check a PR head, then
    back). Returns `(<checkout>, <plugins>)` per such checkout."""
    tops = tool_source_tops(C) if tops is None else tops
    pub = published_repos(C)
    out = []
    for top in tops:
        m = re.search(r"github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?$", git("-C", top, "remote", "get-url", "origin"))
        if m and m.group(1).lower() in pub:
            out.append((top, pub[m.group(1).lower()]))
    return out


def edited_core(C):
    """Files edited inside the core checkout itself (the pin check in session-bootup.sh sees a
    moved commit, not uncommitted edits)."""
    if not (C.root / "core" / ".git").exists():
        return []
    try:
        r = subprocess.run(["git", "-C", str(C.root / "core"), "status", "--porcelain",
                            "--untracked-files=no"], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return []
    return [ln[3:] for ln in r.stdout.splitlines() if ln.strip()] if r.returncode == 0 else []


# ---------------------------------------------------------------- output

def short(items, n=6):
    seen = []
    for i in items:
        if i not in seen:
            seen.append(i)
    return ", ".join(seen[:n]) + (f" (+{len(seen) - n})" if len(seen) > n else "")


def uniq(xs):
    return list(dict.fromkeys(xs))


# The repo is named (Windows review 2026-11-17: a bare "#n" names no repo). Shape only: reading the PR state would be
# a network call at every session start, so a PR closed unmerged stays silent until the date (the debt).
CORE_PR = re.compile(r"[\w.-]+/[\w.-]+#\d+|https?://\S+/pull/\d+/?")


def alpha_kinds(decl):
    """Every alpha names its kind (operator 2026-11-17): `test` waits for a real test result before
    the core port; `unreleased` is a clear core feature wired at once so nobody waits for a release,
    and its core PR exists from the start. Before, an alpha read as "wait for the date, then port"
    held a generic feature back for weeks. The old string form has no kind."""
    out = []
    for key, d in (decl.get("alpha") or {}).items():
        kind = str(d.get("kind") or "").strip() if isinstance(d, dict) else ""
        if kind not in ("test", "unreleased"):
            out.append(f"{key} ({'kind ' + repr(kind) if kind else 'no kind'})")
        elif kind == "unreleased" and not CORE_PR.fullmatch(str(d.get("core_pr") or "").strip()):
            out.append(f"{key} (unreleased without core_pr)")
    return out


RECORD_DAYS = 7
OS_METADATA = {".DS_Store", "desktop.ini", "Thumbs.db"}
WEB_NO_SCHEME = re.compile(r"^(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|io|dev|ai|app)/\S*$", re.I)


def dead_rule_ids(decl, repo):
    """A declaration `<rule file>.json#<id>` whose id the rule file no longer carries (2026-12-08, macOS instance: `#tag`
    and `#core_tag_pin_review` stood in local-machinery.json, the latter dead since 2026-11-29 - a declaration that
    covers nothing keeps a deviation alive in the list and hides that the rule went). Read: JSON files with a `rules`
    list (or a top-level list) of rule objects; a rule is named by rule_key() (its id, else its list position - the
    name the inventory gives it, so a positional declaration `#4` of an existing rule stays silent); a key whose id
    is a word-bounded prefix of a live id counts (covers()). A file that cannot be read is named too."""
    out = []
    for sec in ("instance", "external", "alpha"):
        for key in (decl.get(sec) or {}):
            k = str(key)
            if "#" not in k:
                continue
            rel, frag = k.split("#", 1)
            if not rel.endswith(".json") or not frag:
                continue
            f = os.path.join(repo, rel)
            data = json_file.load(f, None, [])
            if data is None:
                out.append(f"{k} ({sec}: {rel} unreadable or gone)")
                continue
            items = data.get("rules") if isinstance(data, dict) else data
            if not isinstance(items, list):
                continue  # no rule list (ids under another key): not this reader's shape
            ids = [rule_key(r, i) for i, r in enumerate(items) if isinstance(r, dict)]
            if not ids:
                continue  # a list without rule objects: not this reader's shape
            if not any(covers(f"{rel}#{frag}", f"{rel}#{i}") for i in ids):
                out.append(f"{k} ({sec}: no rule with id `{frag}` in {rel} any more)")
    return out


def alpha_records(decl, repo, home, today):
    """A `test` alpha names where its measurement is written (`record`), and that record lives.
    `unreleased` had its checkable half from the start (`core_pr`); `test` had none - the kind alone
    passed. Measured 2026-11-23 on a macOS instance: 53 test alphas, 44 named no record at all, and
    one gate ran its whole 14 days without writing the record its declaration called the measurement,
    so the decision at the expiry date (port, extend, unwire) had no data; 30 of 81 alphas had been
    extended at least once. `record` is a path (relative to the brain, `~` or absolute; a list for
    several) or the place a result stands that is no file (a URL, owner/repo#n - shape only, no
    network call at a session start). A path must exist - the instrument creates it on its
    first run (measured the same evening: a `touch` by the declaring session was refused by the
    permission layer, so a record that waits for a hand may never appear), empty counts as armed -
    and must have been written within `record_days` (per alpha, else the file's
    top-level value, else 7): a record nobody wrote for a week means the instrument stopped running.
    What this check can see is the file's mtime and nothing else: a stop-dispatcher recorder touches
    its log on every clean run, hit or not (core #693), so an idle recorder stays fresh and "the
    thing it waits for does not happen" is no longer visible here - that question belongs to the
    counts in `recorder-report.py` (entries and would-block per window), not to this freshness
    check. An instrument that writes only on a hit still goes stale while idle."""
    out = []
    try:
        now = datetime.date.fromisoformat(today)
    except ValueError:
        now = datetime.date.today()
    for key, d in (decl.get("alpha") or {}).items():
        if not isinstance(d, dict) or str(d.get("kind") or "").strip() != "test":
            continue
        rec = d.get("record")
        recs = [rec] if isinstance(rec, str) else [r for r in (rec if isinstance(rec, list) else []) if isinstance(r, str)]
        recs = [r.strip() for r in recs if r.strip()]
        if not recs:
            out.append(f"{key} (test without record)")
            continue
        try:
            days = int(d.get("record_days") or decl.get("record_days") or RECORD_DAYS)
        except (TypeError, ValueError):
            days = RECORD_DAYS
        for r in recs:
            # A URL without its scheme (github.com/...) is a place, not a path (Windows review of #650, 2026-11-24)
            if re.match(r"https?://\S+$", r) or CORE_PR.fullmatch(r):
                continue
            # OS-1: the joined path only opens the file; the finding prints `r`, the declared text.
            # `~\` and a Git Bash drive path (`/c/<dir>/...`) were read as missing on Windows (same review).
            p = os.path.join(home, r[2:]) if r[:2] in ("~/", "~\\") else r
            m = re.match(r"^/([a-zA-Z])/(.*)$", p)
            if m and os.name == "nt":
                p = f"{m.group(1).upper()}:/{m.group(2)}"
            p = p if os.path.isabs(p) else os.path.join(repo, p)
            if os.path.isdir(p):
                # A folder of runs: its freshest file is the record's last write, not the folder's own mtime
                # (that moves only when an entry is added or removed - same review). Two levels deep (a folder of
                # per-run folders), OS metadata files are no write (Windows review of #688, 2026-11-26).
                times = []
                for top, dirs, files in os.walk(p):
                    if top[len(p):].count(os.sep) >= 2:
                        dirs[:] = []
                    times += [(pathlib.Path(top) / f).stat().st_mtime for f in files if f not in OS_METADATA]
                if not times:
                    # an empty folder counts as armed only for `record_days` after it was made (weak-checks run
                    # 2026-11-29, S16: an empty folder passed for good, an instrument that never wrote stayed "armed")
                    age = (now - datetime.date.fromtimestamp(os.path.getmtime(p))).days
                    if age > days:
                        out.append(f"{key} (record {r} is an empty folder, made {age} d ago - nothing ever written)")
                    continue
                age = (now - datetime.date.fromtimestamp(max(times))).days
                if age > days:
                    out.append(f"{key} (record {r} not written for {age} d)")
                continue
            # A blocking stop check traces to `<marker>.runs.jsonl` beside the recorders' `<marker>.jsonl` (core #730, after
            # its Windows review); a declaration naming `<marker>.jsonl` is read with that sibling, the fresher write
            # counts (round-2 review of the 2026-12-06 train: the trace had no reader, and a test alpha of a blocking
            # check measured nothing again).
            runs = p[:-len(".jsonl")] + ".runs.jsonl" if p.endswith(".jsonl") and not p.endswith(".runs.jsonl") else None
            found = [f for f in (p, runs) if f and os.path.isfile(f)]
            if not found:
                # A URL written without its scheme (github.com/...) is a place, not a path - checked only after the
                # path test, so a relative path that happens to look like a domain is still read as a path.
                if not WEB_NO_SCHEME.match(r):
                    out.append(f"{key} (record {r} does not exist)")
                continue
            age = (now - datetime.date.fromtimestamp(max(os.path.getmtime(f) for f in found))).days
            if age > days:
                out.append(f"{key} (record {r} not written for {age} d)")
    return out


MESSAGES = {
    "edited": "!! local machinery: {n} core file(s) edited inside core/: {x} — core changes go as a PR against the core, never edited in place",
    "offmain": "!! local machinery: {n} tool source checkout(s) not on main feed this brain (MCP server or skill symlink): {x} — unreleased code in every session; switch the checkout back to main, or declare it as alpha",
    "clone": "!! local machinery: {n} suite clone(s) feed this brain although the suite ships as a plugin: {x} — consume the plugin (marketplace); a clone is only for checking a PR head, then back — or declare it as alpha with a date",
    "missing": "!! local machinery: {n} hook or stop-check target(s) do not exist: {x} — the check silently stopped running; restore the path, repoint it at the core, or unwire it",
    "wrapper": "!! local machinery: {n} same-named instance wrapper(s) only call the core item: {x} — remove the wrapper and call the core one directly",
    "contradiction": "!! local machinery: {n} item(s) are declared in two contradicting places: {x} — decide which one is true and fix the other",
    "shadow": "!! local machinery: {n} instance item(s) shadow a core item of the same name: {x} — use the core one and remove the copy, or rename it if it is a different tool",
    "caughtup": "!! local machinery: {n} alpha(s) the running core has caught up with, still wired or declared: {x} — unwire the copy and its wiring now, and drop the declaration (the core carries it)",
    "expired": "!! local machinery: {n} declaration(s) past their date, or with none that can be read: {x} — merge, extend with a reason, or unwire",
    "alphakind": "!! local machinery: {n} alpha declaration(s) without a valid kind: {x} — name \"kind\": \"test\" (a real test phase; the core port waits for its result) or \"unreleased\" (a clear core feature wired before its release) with \"core_pr\": the core PR (URL or owner/repo#n), opened now",
    "alphabehind": "!! local machinery: {n} alpha core branch(es) ahead of the running core/ checkout or not fetched: {x} — stack them: python3 core/scripts/alpha_catch_up.py (or `python`; a conflict aborts and leaves core/ as it was)",
    "deadid": "!! local machinery: {n} declaration(s) naming a rule id their rule file no longer carries: {x} — the rule went or was renamed; delete the declaration or point it at the rule that carries the deviation now",
    "alpharecord": "!! local machinery: {n} test alpha(s) whose measurement has no living record: {x} — a test names \"record\": the file it writes its measurement to (the instrument creates it on its first run) or the URL / owner/repo#n where its result stands; a missing or silent record means the test measures nothing: make it write, or decide now (port, unwire) instead of at the date",
    "outside": "!! local machinery: {n} item(s) run from outside this brain and outside the core, undeclared: {x} — for the AI: classify each (why local, sensible, core-worthy?) and declare it as alpha with a date in .claude/rules/local-machinery.json, or open the core PR",
    "general": "!! local machinery: {n} undeclared item(s) contain none of this brain's identity tokens, presumably general: {x} — for the AI: core (or suite) PR, or declare as instance with the token it relies on as evidence",
    "noevidence": "!! local machinery: {n} instance declaration(s) give a reason without evidence: {x} — add \"evidence\": the instance-specific token the item relies on",
    "badevidence": "!! local machinery: {n} item(s) whose evidence does not hold (not in the item, or no identity token of this brain, or an identity token that every user of a suite carries): {x} — reclassify: core (or suite) PR, real identity evidence (add the token to identity_tokens only if it names this brain alone), or a reach analysis",
    "channels": "!! local machinery: {n} suite(s) with the stable AND the beta plugin enabled at once: {x} — both ship the same skills and server, which one answers is undefined; disable one (the beta on a machine that checks the beta, else the beta) and start a new session",
    "duplicate": "local machinery: {n} item(s) look like a near-duplicate of a core item: {x} — for the AI: same purpose = use the core one; different = declare \"distinct_from\"",
    "undeclared": "local machinery: {n} item(s) without a declaration{c}: {x} — for the AI: classify each; general = core PR, instance-only = declare why + evidence",
    "review": "local machinery: {n} declared deviation(s) due for review{c}: {x} — for the AI, this session: judge each again (is the reason still true? does the core or a suite carry it by now? is it still used?), then core PR, unwire, or set \"reviewed\": \"<today>\" with what was checked",
}


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=os.environ.get("CLAUDE_PROJECT_DIR") or ".")
    ap.add_argument("--home", default=os.path.expanduser("~"))
    ap.add_argument("--decl", help="declarations file (default: <repo>/.claude/rules/local-machinery.json)")
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--carriers", action="store_true", help="print the carrier types and exit")
    ap.add_argument("--review-all", action="store_true",
                    help="brain-scan: list EVERY declaration due for review, not the oldest few")
    a = ap.parse_args(argv)
    if a.carriers:
        print("\n".join(CARRIERS))
        return 0
    C = Ctx(a.repo, a.home)
    decl = load(a.decl or os.path.join(a.repo, ".claude", "rules", "local-machinery.json"))
    decl = decl if isinstance(decl, dict) else {}

    items = inventory(C)
    found = judge(items, decl, C, a.today)
    found["badevidence"] += shared_tokens(decl, C)
    found["edited"] = edited_core(C)
    found["missing"] = C.missing
    found["channels"] = both_channels(C)
    found["alphakind"] = alpha_kinds(decl)
    found["alpharecord"] = alpha_records(decl, a.repo, a.home, a.today)
    found["deadid"] = dead_rule_ids(decl, a.repo)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    # An alpha's core branch that moved on while core/ stayed (measured 2026-12-08: three fixes two days on the branch,
    # the self-test red meanwhile); alpha_catch_up.py is the reader and the defined way to stack them. A branch not
    # fetched is named even when an older remote ref exists (review of #864: a failed fetch looked like "carried").
    try:
        import alpha_catch_up
        rows = alpha_catch_up.behind(a.repo, decl)
        # A branch gone on origin whose last commit the PINNED core carries is released, not behind: only its declaration
        # is left (2026-12-17, macOS instance: 71 of 80 "behind" branches were these, and stacking them does nothing).
        # The pin, not the checkout: a member the running stack carries ahead of its release still needs its declaration.
        pin = (git("-C", a.repo, "ls-tree", "HEAD", "core").split() + [""] * 3)[2]
        core = str(C.root / "core")
        released = {b for b, _k, _n, tip, note in rows if pin and tip and note.endswith("gone on origin")
                    and git("-C", core, "merge-base", tip, pin).strip() == tip}
        found["caughtup"] += [f"{', '.join(k)} (branch {b}, the pin carries it)" for b, k, *_ in rows if b in released]
        found["alphabehind"] = [f"{b} ({', '.join(k)}): " + (f"{n} commit(s) ahead" if n else "") + (", " if n and note else "")
                                + (f"{note} (counted from the last fetched ref)" if note and n is not None else note)
                                for b, k, n, _tip, note in rows if b not in released
                                # gone on origin and carried by core/: merged, waits for the release - nothing to stack
                                and (n is None or n > 0 or (note and not note.endswith("gone on origin")))]
    except ImportError:  # a copy run outside scripts/ (fixture negative controls)
        found["alphabehind"] = []
    try:
        import template_deviation  # the one reader of the brain's last core update
        cu = template_deviation.core_updated(a.repo)
        tc = template_deviation.core_touched(a.repo)
    except ImportError:  # a copy run outside scripts/ (fixture negative controls): the 90 days alone
        cu = tc = None
    n_due, found["review"] = review_due(decl, a.today, a.review_all, cu.isoformat() if cu else None, tc)
    if a.review_all:
        print(f"local machinery review: {n_due} declared deviation(s) due, all listed - judge each again "
              "(reason still true? core or suite carries it by now? still used?), then core PR, unwire, "
              "or \"reviewed\": \"<today>\" with what was checked")
        for x in found["review"]:
            print(f"  review: {x}")
        found["review"] = []  # listed in full above; the routine batch line below would repeat it
    alpha = decl.get("alpha") or {}
    tops = tool_source_tops(C)
    # Every declared source checkout has its date read, on main or off it. Before, a clone ON main
    # only asked "declared?" — measured 2026-10-25 on a Windows brain: a clone alpha four days
    # past its date still fed the MCP server and no session start said so.
    for top, plugins in clones_with_plugin(C, tops):
        ka = next((k for k in alpha if same_tree(k, top)), None)
        if not ka:
            found["clone"].append(f"{os.path.basename(top)} (plugin {'/'.join(plugins)})")
            continue
        until = str((alpha[ka] or {}).get("until", "")) if isinstance(alpha[ka], dict) else ""
        if past(until, a.today):
            found["expired"].append(f"{ka} ({until_said(until)})")
    for top, br in tool_sources_off_main(C, tops):
        ka = next((k for k in alpha if same_tree(k, top)), None)
        if not ka:
            found["offmain"].append(f"{os.path.basename(top)}@{br}")
            continue
        until = str((alpha[ka] or {}).get("until", "")) if isinstance(alpha[ka], dict) else ""
        if past(until, a.today):
            found["expired"].append(f"{ka} ({until_said(until)})")
    # A declared alpha that is no wired item (a data file such as a rules json: 71 of 172 keys on one brain)
    # had its date read by nobody; a trial past its date showed expired=0. Every key's date is read here.
    carried = " ".join(found["caughtup"] + found["expired"])
    for ka, d in alpha.items():
        until = str(d.get("until", "")) if isinstance(d, dict) else ""
        if past(until, a.today) and f"{ka} (" not in carried:
            found["expired"].append(f"{ka} ({until_said(until)})")
    # A date in another section was read by nobody (macOS instance, 2026-12-22: 3 dated instance entries, one a week
    # past its date, expired=0). There a date is optional; once written it counts.
    for sec in ("instance", "external"):
        for key, d in (decl.get(sec) or {}).items():
            until = str(d.get("until") or "") if isinstance(d, dict) else ""
            if until and past(until, a.today):
                found["expired"].append(f"{key} ({sec}, {until_said(until)})")

    if a.list:
        for carrier, cmd in C.core_hooks:
            print(f"{'core':11} {carrier:12} {cmd}")
        for it in items:
            print(f"{it['class']:11} {it['carrier']:12} {it['id']}")

    for cls in ("missing", "edited", "channels", "offmain", "clone", "shadow", "wrapper", "contradiction", "caughtup", "expired", "alphakind", "alpharecord", "alphabehind", "deadid", "outside", "general",
                "noevidence", "badevidence", "duplicate", "undeclared", "review"):
        xs = uniq(found[cls])
        if not xs:
            continue
        c = ""
        if cls == "review":
            print(MESSAGES[cls].format(n=n_due, x=", ".join(xs), c=f" (oldest {len(xs)} shown)"))
            continue
        if cls == "undeclared":
            per = {}
            for it in items:
                if it["class"] == "undeclared":
                    per[it["carrier"]] = per.get(it["carrier"], 0) + 1
            c = " (" + ", ".join(f"{k} {v}" for k, v in per.items()) + ")"
            if not decl.get("identity_tokens"):
                c += " [no identity_tokens declared: general items cannot be told apart]"
        print(MESSAGES[cls].format(n=len(xs), x=short(xs), c=c))
    for n in dict.fromkeys(UNREADABLE):
        print(f"!! local machinery: unreadable: {n}")
    if any(found[c] for c in CLASSES) or C.unchecked:
        counts = " ".join(f"{c}={n_due if c == 'review' else len(uniq(found[c]))}" for c in CLASSES)
        un = f" unchecked={','.join(C.unchecked)}" if C.unchecked else ""
        print(f"local machinery summary: items={len(items)} {counts}{un}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
