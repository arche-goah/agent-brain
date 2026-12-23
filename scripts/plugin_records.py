"""plugin_records.py — which install record of a plugin applies to THIS brain.

WHY (measured 2026-10-18): `installed_plugins.json` keeps one record per scope, and project-scope
records of OTHER projects on the same machine sit in the same list. Three readers took the first
record blindly (`rec[0]`): device-status reported a Mac mini's core plugin as 1.3.41 — the record of
a second project — while its own install was 2.0.0; brain-update had the same defect and was fixed in
#8. One function for every reader, so the next one cannot pick a stranger's record again.

Precedence follows Claude Code's own: a record for this brain's project (local or project scope)
over the user record. A record of another project is never this brain's. A git worktree is the same project: Claude
Code loads the main checkout's project plugins there (measured 2026-12-23, 2.1.356), so a record for the main checkout
counts too. A record whose folder is gone loads nothing; the next one counts.

`plugin_skills` (2026-12-22) stands on it: the skills the installed and enabled plugins bring into this brain, for every
check that asks what a session is offered.
"""
import os
import re
import sys
from pathlib import Path


def _main_checkout(root):
    """The main checkout when `root` is a git worktree (its `.git` is a file that names it), else ''."""
    try:
        with open(os.path.join(root, ".git"), encoding="utf-8") as fh:
            m = re.match(r"gitdir:\s*(.+?)[\\/]\.git[\\/]worktrees[\\/][^\\/]+\s*$", fh.read())
    except (OSError, ValueError):
        return ""  # CHECK-OK: .git is a folder or missing - no worktree
    return os.path.realpath(os.path.join(root, m.group(1))) if m else ""


def own_record(records, brain):
    """The record that applies to `brain`, or None. `records` = the list under a plugin id."""
    if not records:
        return None
    try:
        here = os.path.realpath(brain) if brain else ""
    except (OSError, ValueError):
        here = ""
    records = [r for r in records if isinstance(r, dict)] if isinstance(records, list) else []

    def of(folder):
        mine = [r for r in records if folder and isinstance(r.get("projectPath"), str) and r["projectPath"]
                and os.path.realpath(r["projectPath"]) == folder]
        return sorted(mine, key=lambda r: r.get("scope") != "local")   # the narrower scope first, as in the settings

    fit = (of(here) or of(_main_checkout(here) if here else "")) + [r for r in records if not r.get("projectPath")]
    return next((r for r in fit if not r.get("installPath") or os.path.exists(r["installPath"])), fit[0] if fit else None)


def plugin_skills(brain):
    """{plugin name: {skill name: path of its SKILL.md}} of every plugin that is enabled for `brain` and installed for it."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import json_file
    import settings_layers

    def load(path):
        try:
            data = json_file.load(path, {})
        except json_file.Unreadable:
            return {}  # CHECK-OK: an unreadable list names no plugin, as in the reader this replaces
        return data if isinstance(data, dict) else {}

    installed = load(settings_layers.user_dir() / "plugins" / "installed_plugins.json").get("plugins") or {}
    out = {}
    for pid, on in settings_layers.enabled_plugins(brain).items():
        record = own_record(installed.get(pid), brain) if on else None
        if not record or not record.get("installPath"):
            continue
        path = Path(record["installPath"].replace("\\", "/"))
        name = load(path / ".claude-plugin" / "plugin.json").get("name")
        if name:
            out.setdefault(name, {}).update({p.parent.name: p for p in path.glob("skills/*/SKILL.md")})
    return out
