#!/usr/bin/env python3
"""Fixture for the listing budget of skill-lint.py: a brain's own skills and those of its enabled plugins share one budget.

The measured case (2026-12-22, a macOS brain): 9 own skills were reported as ~11 % of the budget, the listing carried 92.
Exit 0 = all pass.
"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

LINT = Path(__file__).resolve().with_name("skill-lint.py")
fails = total = 0


def check(cond, msg):
    global fails, total
    total += 1
    print(("  ok    " if cond else "  FAIL  ") + msg)
    fails += 0 if cond else 1


def skill(folder, name, chars, extra=""):
    (folder / name).mkdir(parents=True)
    (folder / name / "SKILL.md").write_text(f"---\nname: {name}\ndescription: {'x' * chars}\n{extra}---\n\nbody\n", encoding="utf-8")


with tempfile.TemporaryDirectory() as t:
    t = Path(os.path.realpath(t))
    brain, cfg = t / "brain", t / "cfg"
    own = brain / ".claude" / "skills"
    skill(own, "own", 97)
    (own / "REGISTRY.md").write_text("| own |\n", encoding="utf-8")
    plugins = {}
    for name, count in (("big", 9), ("off", 5)):
        path = t / "cache" / name
        (path / ".claude-plugin").mkdir(parents=True)
        (path / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": name}), encoding="utf-8")
        for i in range(count):
            skill(path / "skills", f"s{i}", 1000)
        plugins[f"{name}@m"] = [{"scope": "user", "installPath": path.as_posix()}]
    skill(t / "cache" / "big" / "skills", "manual", 1000, "disable-model-invocation: true\n")
    (cfg / "plugins").mkdir(parents=True)
    (cfg / "plugins" / "installed_plugins.json").write_text(json.dumps({"plugins": plugins}), encoding="utf-8")

    def run(settings, *args, skills=None):
        (brain / ".claude" / "settings.json").write_text(json.dumps(settings), encoding="utf-8")
        env = dict(os.environ, BRAIN_DIR=str(brain), CLAUDE_CONFIG_DIR=str(cfg), PYTHONIOENCODING="utf-8")
        p = subprocess.run([sys.executable, str(LINT), "--json", *args, *(["--skills", str(skills)] if skills else [])],
                           capture_output=True, text=True, encoding="utf-8", env=env)
        return p.returncode, json.loads(p.stdout)

    on = {"enabledPlugins": {"big@m": True, "off@m": False}}
    # own 100 + 9 x (6 + 1000) = 9154 characters = 2288 tokens; the default budget at 200k is 2000 tokens
    rc, rep = run(on)
    check(rep["plugin_skills"] == 10, "the enabled plugin's skills are counted, the switched-off plugin's are not")
    check(rep["budget_with_plugins"]["200000"] == 114, "their size is in the share, a manual-only skill costs nothing")
    check(rep["counts"]["budget_plugins"] == 1 and rc == 0, "over the budget only with plugins: named, exit 0")
    rc, rep = run(on, "--ctx", "1000000")
    check(rep["counts"]["budget_plugins"] == 0, "the same set fits a 1M window: silent")
    rc, rep = run({**on, "skillListingBudgetFraction": 0.04})
    check(rep["budget_with_plugins"]["200000"] == 29, "the brain's own fraction is read")
    rc, rep = run({"enabledPlugins": {}})
    check(rep["plugin_skills"] == 0 and rep["budget_pct"] == 1, "without plugins the own skills stand alone")
    rc, rep = run(on, skills=t / "cache" / "off" / "skills")
    check(rep["plugin_skills"] == 0, "a suite's folder is linted without the plugins of the machine")
    check(rep["budget_pct"] == 16, "a suite's folder is held against the payload ceiling, not the host's default")
    skill(own, "huge", 1000)
    for i in range(8):
        skill(own, f"huge{i}", 1000)
    rc, rep = run({"enabledPlugins": {}})
    check(rep["counts"]["budget"] == 1 and rc == 1, "own skills over the budget stay a finding")

print(f"RESULT {total - fails}/{total}")
sys.exit(1 if fails else 0)
