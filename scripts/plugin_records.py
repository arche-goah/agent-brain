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

`plugin_roots` stands on it: the folder of every plugin enabled and installed for this brain; `plugin_skills`
(2026-12-22), the skills they bring, for every check that asks what a session is offered; `in_plugins`, whether one of
them ships a file of that name, for the checks that ask whether a carrier a rule names exists.

  plugin_records.py missing <brain> <file name>...   prints the names no plugin of this brain ships, one per line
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


def plugin_roots(brain):
    """{plugin name: its folder} of every plugin that is enabled for `brain` and installed for it."""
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
            out[name] = path
    return out


def plugin_skills(brain):
    """{plugin name: {skill name: path of its SKILL.md}} of the same plugins."""
    return {name: {p.parent.name: p for p in root.glob("skills/*/SKILL.md")} for name, root in plugin_roots(brain).items()}


def in_plugins(brain, names):
    """The `names` (file names) that a plugin of `brain` ships, in any folder. The core's own plugin does not count: a
    core carrier is looked up in core/, and the installed copy can be of another version."""
    left, found = set(names), set()
    for plugin, root in plugin_roots(brain).items() if left else ():
        if plugin == "brain-core":
            continue
        for _, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if d not in ("node_modules", ".git", ".venv")]
            found |= left.intersection(files)
        if found == left:
            break
    return found


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] != "missing":
        sys.exit("usage: plugin_records.py missing <brain> <file name>...")
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
    have = in_plugins(sys.argv[2], sys.argv[3:])
    print("\n".join(n for n in sys.argv[3:] if n not in have))
