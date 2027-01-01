#!/usr/bin/env python3
"""template-drift.py — which rules of the core templates does this brain NOT carry?

WHY (measured 2026-10-26 on the Windows instance): in an autonomous run the auto-mode classifier
refused `gh pr ready` ("Unrequested Commit in a Connected App"), so the operator had to click it
by hand. The brain's `.claude/settings.json` carried 22 of the template's 83 allow rules —
`gh pr ready`, `gh pr create`, `gh pr comment`, `gh pr review`, `gh pr edit` and more were
missing, and every one of them left the step to the classifier. The core template had gained
those rules from exactly such incidents, but a template is copied once, when a brain is
bootstrapped: no improvement to it ever reaches an existing brain. `autonomy-diagnose.py` could
show the gap (section 4, the template column) — on demand only; nothing ran it, so the gap
stayed silent for weeks.

The same day, the second half: the classifier also refused taking over template rules
("Self-Modification") and counter-checks of the organisation's own PRs ("Code from External",
on the macOS instance). Its trust lives in `autoMode`, which Claude Code reads ONLY from the
user's `~/.claude/settings.json` (and managed settings), never from a project's settings — so
no repo template could carry it. `templates/user-settings.json` now does, and this script
checks it too.

The invariants:
  1. every allow, ask and deny rule of `core/templates/settings.json` is in the brain's project
     settings, OR the brain declares why not in `permissions._template_deviations`
     ({"<rule>": "<why>"}, a blank reason does not count);
  2. every `autoMode` entry of `core/templates/user-settings.json` is in the user's
     `~/.claude/settings.json`, with `<org>` filled from the marketplace repo the settings name;
  3. every data file of `core/templates/rules-instance/` whose name a core helper reads is in the
     brain's `.claude/rules/` (macOS finding on #142, 2026-10-26: `autonomous-patterns.json` never
     reached an older brain, so a German order never switched the autonomous mode on there);
  4. every stop check of `core/templates/rules-instance/stop-checks.json` that is not `required` is in
     the brain's `.claude/rules/stop-checks.json`, or switched off there in `"disabled"` with a reason
     (Windows instance 2026-11-05: MODE-LOG was missing and nothing said so) - a note, not a `!!`;
  5. every top-level setting of `core/templates/settings.json` with a plain value (`viewMode`) is set in the brain's
     project settings, to the template's value or its own (operator 2026-11-26: focus view as the core default) - a note.
     The same for every variable of the template's `env` block.
Anything else is named at every session start, loudly, as long as it stands.

Usage:
  template-drift.py [--repo DIR]           report (silent when nothing is missing; exit 0)
  template-drift.py --apply-user [--org O] merge the missing autoMode entries into
                                           ~/.claude/settings.json, after a dated copy of it.
                                           Run by the PERSON at the machine (`! <command>`):
                                           widening the classifier's trust is their step.
  template-drift.py --copy-data [--repo DIR] [--rules-template D] [--helpers D]
                                           copy the data files of invariant 3 the brain lacks
                                           from the template, never over an existing file
                                           (bootstrap-brain.sh, against the consumed core).
"""
import argparse
import datetime
import json
import os
import pathlib
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import template_deviation  # noqa: E402 - the one reader of permissions._template_deviations
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except Exception:
    pass

KINDS = ("allow", "ask", "deny")
AUTO_KINDS = ("environment", "allow", "soft_deny", "hard_deny")
SHOWN = 5
# A file with a set-up of its own is neither copied nor missed: without it the helper is silent on purpose, and a whole copy
# reads as "this brain has chosen" - the person is then never asked (session kinds, fresh-brain trial 2026-12-31).
OWN_SETUP = ("session-kinds.json",)
TEMPLATES = pathlib.Path(__file__).resolve().parent.parent / "templates"


UNREADABLE = []  # one line per present file that cannot be read; main() prints them


def load(path):
    """None for a missing file, as before; a present file that cannot be read is None too, and named in UNREADABLE
    (weak-checks audit 2026-11-29: a BOM'd stop-checks.json was read as "no instance file", so no drift was named)."""
    return json_file.load(path, None, UNREADABLE)


def py_name():
    """The interpreter a printed command names: the one the caller resolved (PYTHON — the session
    start passes its own), else the one running this script; never a fixed `python3`, which on
    Windows can be the Store stub (os-traps OS-17). Measured 2026-10-31 in a fresh-brain trial on
    Windows: the session start resolved `python` and this line still told the person to run
    `! python3 core/scripts/template-drift.py --apply-user`."""
    name = os.environ.get("PYTHON", "").strip()
    if name:
        return name
    exe = os.path.basename(sys.executable or "")
    return (exe[:-4] if exe.lower().endswith(".exe") else exe) or "python3"


def user_settings_path():
    cfg = os.environ.get("CLAUDE_CONFIG_DIR")
    return (pathlib.Path(cfg) if cfg else pathlib.Path.home() / ".claude") / "settings.json"


def org_of(repo):
    """The owner this brain treats as its own, from eco_owner.py (ecosystem owner, else a marketplace
    the login may write to, else the login), or None. Not the org of the first marketplace: a
    stranger whose only marketplace is the public core one got the core maintainers' org written
    into ~/.claude as "the organisation's own repositories" (outsider trial on Windows, 2026-11-02)."""
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    import eco_owner
    return eco_owner.resolve(repo)[0] or None


def shown(kind, gone):
    return f"{kind} {len(gone)}: " + ", ".join(gone[:SHOWN]) + (f" (+{len(gone) - SHOWN} more)" if len(gone) > SHOWN else "")


def project_drift(repo, template):
    tpl = load(template)
    tpl = (tpl or {}).get("permissions")
    if tpl is None:
        return None  # a core without the template has nothing to compare against
    here = load(pathlib.Path(repo) / ".claude" / "settings.json")
    if here is None:
        return ("!! settings: .claude/settings.json missing or not valid JSON - the core template's "
                "permission rules cannot be compared")
    here = here.get("permissions") or {}
    judged = template_deviation.declared(here, since_core=template_deviation.core_updated(repo))
    valid = {k for k, (ok, _w) in judged.items() if ok}
    parts, total, undated = [], 0, []
    for kind in KINDS:
        have = set(here.get(kind) or [])
        gone = [r for r in tpl.get(kind) or [] if r not in have and r not in valid]
        undated += [f"{r} ({judged[r][1]})" for r in gone if r in judged]
        bare = [r for r in gone if r not in judged]   # missing AND undeclared
        if bare:
            parts.append(shown(kind, bare))
            total += len(bare)
    if not parts and not undated:
        return None
    # One message with both parts (Windows review of #599, 2026-11-18): when a declared deviation did not count, the
    # rules missing AND undeclared in the same run were left out until the next run.
    msgs = []
    if undated:
        # Declared, but no longer counted: time-limited and expired, unlimited and not recertified, or a bare text.
        msgs.append(f"{len(undated)} declared template deviation(s) do not count - {'; '.join(undated[:SHOWN])}"
                    f"{f' (+{len(undated) - SHOWN} more)' if len(undated) > SHOWN else ''}. A deviation is a time-limited "
                    f"alpha ({{\"until\": \"YYYY-MM-DD\", \"why\": ...}}) or an unlimited one, explained in full and recertified "
                    f"every 90 days ({{\"reviewed\": \"YYYY-MM-DD\", \"why\": ...}}); otherwise take the template's rule over")
    if not parts:
        return "!! settings: " + msgs[0]
    msgs.append(f"{total} permission rule(s) of the core template are not in this brain's "
            f".claude/settings.json - {'; '.join(parts)}. A missing allow leaves the step to the "
            f"harness (in auto mode the classifier may refuse it), a missing deny or ask drops a "
            f"limit. Take them over, or declare why in permissions._template_deviations "
            f"(full list: {py_name()} core/scripts/autonomy-diagnose.py, section 4)")
    return "!! settings: " + " | ".join(msgs)


def key_drift(repo, template):
    """Invariant 5: a top-level setting of the template with a plain value (string, number, bool - `viewMode`) that the
    brain's .claude/settings.json does not set at all, and every variable of its `env` block likewise. A brain that sets
    its own value is not behind; it chose."""
    tpl = load(template) or {}
    here = load(pathlib.Path(repo) / ".claude" / "settings.json")
    if here is None:
        return None   # project_drift names a missing or broken file already
    # A person's own value in settings.local.json is a choice too (Windows review of #685, 2026-11-26)
    local = load(pathlib.Path(repo) / ".claude" / "settings.local.json") or {}
    # ... and so is one in the user's own settings: the project file would override it (deep read of #1135, 2026-12-22)
    user = load(user_settings_path()) or {}
    gone = [f'"{k}": {json.dumps(v)}' for k, v in tpl.items()
            if not k.startswith("_") and isinstance(v, (str, int, float, bool)) and not any(k in s for s in (here, local, user))]
    env_set = {k for s in (here, local, user) for k in s.get("env") or {}} | set(os.environ)   # exported by the shell counts too
    gone += [f'env "{k}": {json.dumps(v)}' for k, v in (tpl.get("env") or {}).items() if k not in env_set]
    if not gone:
        return None
    return (f"note: settings: {len(gone)} setting(s) of the core template are not in this brain's .claude/settings.json "
            f"- {', '.join(gone)}. Take them over (a settings edit is the operator's), or set the brain's own value; "
            f"a per-person value goes into .claude/settings.local.json or the user's own settings.json and counts as that choice, as does an env variable set in the environment")


def wanted_auto(user_template, org, key="autoMode"):
    tpl = (load(user_template) or {}).get(key) or {}
    return {k: [e.replace("<org>", org) for e in tpl.get(k) or []] for k in AUTO_KINDS if tpl.get(k)}


def user_drift(user, user_template, org):
    """(line or None, missing entries, retired entries still present)."""
    want = wanted_auto(user_template, org)
    if not want:
        return None, {}, {}
    have = (user or {}).get("autoMode") or {}
    missing = {k: [e for e in v if e not in (have.get(k) or [])] for k, v in want.items()}
    missing = {k: v for k, v in missing.items() if v}
    # A narrowed entry is only safe once its wider old form is gone (_retired in the template).
    old = wanted_auto(user_template, org, "_retired")
    stale = {k: [e for e in v if e in (have.get(k) or [])] for k, v in old.items()}
    stale = {k: v for k, v in stale.items() if v}
    if not missing and not stale:
        return None, {}, {}
    parts = [f"{sum(len(v) for v in missing.values())} missing"] if missing else []
    if stale:
        parts.append(f"{sum(len(v) for v in stale.values())} retired but still present (wider than the template now allows)")
    return (f"!! settings: autoMode in ~/.claude/settings.json is behind the core template ({', '.join(parts)}) - "
            f"the auto-mode classifier reads its trust only from there, so an autonomous run stops on steps it "
            f"would clear, or keeps a trust the template withdrew. The person at this machine runs: "
            f"! {py_name()} core/scripts/template-drift.py --apply-user"), missing, stale


def apply_user(user_template, org_arg, repo):
    path = user_settings_path()
    user = load(path)
    if user is None and path.exists():
        print(f"template-drift: {path.as_posix()} is not valid JSON - nothing written")
        return 1
    user = user or {}
    org = org_arg or org_of(repo)
    if not org:
        print("template-drift: no owner known (config/ecosystem.json \"owner\", a marketplace this login may write to, "
              "or the gh login) - nothing written; pass --org <org>")
        return 1
    _, missing, stale = user_drift(user, user_template, org)
    if not missing and not stale:
        print(f"template-drift: {path.as_posix()} already carries every autoMode entry of the template - nothing written")
        return 0
    if path.exists():
        stamp = datetime.datetime.now().strftime("%Y-%m-%d_%H%M%S")
        shutil.copy2(path, path.with_name(f"settings.{stamp}.json"))
    auto = user.setdefault("autoMode", {})
    for kind, entries in stale.items():
        auto[kind] = [e for e in auto.get(kind) or [] if e not in entries]
    for kind, entries in missing.items():
        lst = auto.setdefault(kind, [])
        if "$defaults" in entries and "$defaults" not in lst:
            lst.insert(0, "$defaults")
        lst.extend(e for e in entries if e != "$defaults")
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    # open(), not the pathlib writer with newline=: that keyword is Python 3.10+ (OS-13, stock macOS has 3.9)
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(user, indent=2, ensure_ascii=False) + "\n")
    os.replace(tmp, path)
    print(f"template-drift: {sum(len(v) for v in missing.values())} autoMode entr(y/ies) written, "
          f"{sum(len(v) for v in stale.values())} retired removed, in {path.as_posix()} "
          f"(org {org}); previous file kept as a dated copy. Check: claude auto-mode config")
    return 0


def data_gone(repo, rules_tpl, helpers):
    """Names of the template data files a core helper reads that this brain's .claude/rules/ lacks
    (invariant 3) — the ONE list, read by the session start's report and by bootstrap's copy."""
    rules_tpl, helpers = pathlib.Path(rules_tpl), pathlib.Path(helpers)
    if not rules_tpl.is_dir() or not helpers.is_dir():
        return []
    code = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in sorted(helpers.glob("*.cjs")))
    here = pathlib.Path(repo) / ".claude" / "rules"
    return [p.name for p in sorted(rules_tpl.glob("*.json"))
            if p.name not in OWN_SETUP and f"'{p.name}'" in code and not (here / p.name).exists()]


def copy_data(repo, rules_tpl, helpers):
    """Copy every data file data_gone() names from the template into .claude/rules/, never over an
    existing file. Caller: scripts/bootstrap-brain.sh — a hand-kept copy list there fell behind this
    one (fresh-brain trial 2026-10-31: 8 of 16 files missing, the first session start was red)."""
    here = pathlib.Path(repo) / ".claude" / "rules"
    here.mkdir(parents=True, exist_ok=True)
    done = []
    for name in data_gone(repo, rules_tpl, helpers):
        if not (here / name).exists():
            shutil.copyfile(pathlib.Path(rules_tpl) / name, here / name)
            done.append(name)
    print(f"template-drift: {len(done)} data file(s) copied into .claude/rules/"
          + (f" - {', '.join(done)}" if done else " - nothing was missing"))
    return 0


def data_drift(repo, rules_tpl, helpers):
    """The session-start line for data_gone(), or None."""
    gone = data_gone(repo, rules_tpl, helpers)
    if not gone:
        return None
    return (f"!! settings: {len(gone)} data file(s) of core/templates/rules-instance/ that a core helper reads are "
            f"not in this brain's .claude/rules/ - {', '.join(gone[:SHOWN])}{f' (+{len(gone) - SHOWN} more)' if len(gone) > SHOWN else ''}. "
            f"Without one the helper runs on its built-ins alone (an autonomous order in the operator's language, "
            f"for one, never switches the mode). Copy each from core/templates/rules-instance/ and fill in this "
            f"brain's values (the template's own defaults are a valid start)")


def stop_check_drift(repo, rules_tpl):
    """A note for every stop check of the template's stop-checks.json the brain's file lacks (invariant 4).
    Measured 2026-11-05 on the Windows instance: MODE-LOG stood in the template and not in the brain's file,
    and no session start said so. A `required` check is left out - stop-dispatcher.cjs runs it from the
    template anyway (requiredFromTemplate) - and so is a marker the brain switched off on purpose in
    `"disabled": {"<MARKER>": "<why>"}`. A note, not a `!!`: a missing optional check is a choice to look at."""
    tpl = load(pathlib.Path(rules_tpl) / "stop-checks.json")
    here = load(pathlib.Path(repo) / ".claude" / "rules" / "stop-checks.json")
    if not isinstance(tpl, dict) or not isinstance(here, dict):
        return None  # no template, or no instance file (the dispatcher then runs the template as is)
    have = {c.get("marker") for c in here.get("checks") or [] if isinstance(c, dict)}
    off = here.get("disabled") or {}
    gone = [c["marker"] for c in tpl.get("checks") or []
            if isinstance(c, dict) and c.get("marker") and not c.get("required")
            and c["marker"] not in have and not str(off.get(c["marker"], "")).strip()]
    if not gone:
        return None
    return (f"note: stop checks: {len(gone)} check(s) of core/templates/rules-instance/stop-checks.json are not in "
            f"this brain's .claude/rules/stop-checks.json - {', '.join(gone[:SHOWN])}"
            f"{f' (+{len(gone) - SHOWN} more)' if len(gone) > SHOWN else ''}. Take each over from the template, "
            f"or switch it off on purpose with \"disabled\": {{\"<MARKER>\": \"<why>\"}}")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--repo", default=".")
    a.add_argument("--template", default=str(TEMPLATES / "settings.json"))
    a.add_argument("--user-template", default=str(TEMPLATES / "user-settings.json"))
    a.add_argument("--rules-template", default=str(TEMPLATES / "rules-instance"))
    a.add_argument("--helpers", default=str(TEMPLATES.parent / "helpers"))
    a.add_argument("--apply-user", action="store_true")
    a.add_argument("--copy-data", action="store_true")
    a.add_argument("--org")
    args = a.parse_args()
    if args.apply_user:
        return apply_user(args.user_template, args.org, args.repo)
    if args.copy_data:
        return copy_data(args.repo, args.rules_template, args.helpers)
    for line in (project_drift(args.repo, args.template),
                 key_drift(args.repo, args.template),
                 data_drift(args.repo, args.rules_template, args.helpers),
                 stop_check_drift(args.repo, args.rules_template)):
        if line:
            print(line)
    user = load(user_settings_path())
    org = args.org or org_of(args.repo)
    if org:
        uline, _, _ = user_drift(user, args.user_template, org)
        if uline:
            print(uline)
    for n in dict.fromkeys(UNREADABLE):
        print(f"!! settings: unreadable: {n}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
