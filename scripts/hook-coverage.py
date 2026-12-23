#!/usr/bin/env python3
"""Hook coverage: which hooks the core template wires that this brain does not.

WHY: templates/settings.json only reaches a brain ONCE, at bootstrap. A hook added
to the template later (v1.3.12: the class-gate Stop hook) reaches existing brains
solely as a CHANGELOG sentence — and a brain that misses that sentence stays
silently half-functional: the helper ships, updates, passes every smoke check, and
never runs. Measured 2026-08-19 on the Windows instance: class-gate.cjs consumed
with v1.3.12, wired nowhere. This script makes the gap loud; it NEVER edits —
settings.json is operator territory (an agent cannot extend its own wiring).

SINCE 2.0.4 THE PLUGIN SHIPS THE CORE HOOKS (hooks/hooks.json; operator order 2026-10-23,
after a beta update left ten gaps on a brain and this script could only warn). The demand
is read from core/hooks/hooks.json (plus a `hooks` block the template may still carry);
with an enabled brain-core plugin whose install ships that file, those hooks count as
WIRED, and a copy of one in a settings scope is reported as a DUPLICATE — it fires twice,
because Claude Code dedupes only across settings files. A brain without the plugin, or
with a plugin cache from before 2.0.4, is told what to wire exactly as before.

WHAT COUNTS AS MISSING: a demanded hook command that points at core/helpers/<file>,
where <file> exists in the consumed core state, and no hook command under the SAME
event runs in this brain (plugin-shipped, or in the project, project-local or user
settings). Matching is by the whole helper file name, so path notation (slashes,
$CLAUDE_PROJECT_DIR vs absolute) never causes a false alarm; a file of that name that
resolves to ANOTHER script (under half of its lines shared) is another hook, see runs_file().

ALSO REPORTED: a gate the template sets to `"onFailure": "block"` (fail closed when the
hook cannot start, crashes or times out; Claude Code >= 2.1.295) that this brain wires
without it - "fails open".

ALSO REPORTED: a core hook wired with a shorter `timeout` than the template gives it.

ALSO REPORTED: a `permissions.allow` entry of the template that points into the core
(`Bash(node core/helpers/*)`, `Bash(python3 core/scripts/*)`, ...) which no settings scope
of this brain grants, verbatim or by a broader glob. Same class as an unwired hook: the
template reaches a brain once, so a core tool the harness must let the agent run by itself
(`question-gate.cjs resolve`, `ci-watch.sh`, ...) ends in a permission prompt — or, in auto
mode, in the classifier refusing it as a workaround. Measured 2026-10-11 on a Windows brain:
the agent could not close its own answered question, the operator had to run the command by
hand; the macOS brain, which carries the entry, ran the same command three times that day.
The same holds for the template's core UPDATE path (`claude plugin update|enable|...`, the
push block on `core/`): those entries name no core path, but without them the AI cannot
update its own core. Measured 2026-10-18 on a macOS brain: the move to 2.0.0 stopped at the
channel switch and the push block, both refused by the classifier.

ALSO REPORTED: a wired gate whose instance data is missing or empty, so it checks nothing
(`INERT-WITHOUT:` line in the helper's header names the file and keys; `"inert_ok": "<reason>"`
in the file declares the empty state deliberate). Matchers narrower than the template's are
reported per hook above.

ALSO REPORTED: a live system in `.claude/rules/live-read.json` with no check registered in
`.claude/rules/live-watchdog.json` (no suite of the same name, no `no_check` reason) - its
writes run with nothing measuring the system in between.

Usage: hook-coverage.py [brain-root]           (default: cwd)
Output: one line per missing hook — "<event>: <template command>".
Exit 0 and silent when covered; exit 1 when something is missing.
Callers: helpers/session-bootup.sh (!! line each session) and
scripts/brain-update.sh (WARN in the release catch-up).

       hook-coverage.py --table [brain-root]
Every core hook, one row each (event, hook, matcher, blocks on crash: yes|no) and the count of those that let a call
through when they crash, time out or are missing. Report only; exit 1 when no core hook is found.
       hook-coverage.py --runs <event> <helper file> [brain-root]
Where one core helper runs on <event> in this brain: one line per settings scope that wires it
and one for the enabled brain-core plugin that ships it. Exit 0 when it runs, 1 when nowhere.
Caller: scripts/onboarding-verify.sh check 5 (its grep of settings.json failed every brain whose
hooks come from the plugin - fresh-brain trial 2026-10-31).
"""
import datetime
import difflib
import importlib.util
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import template_deviation  # noqa: E402 - the one reader of permissions._template_deviations
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

# The session start parses this output; left to the platform, Windows' console code page
# mangles the dashes in these lines (os-traps OS-9).
try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):  # a stream that cannot be reconfigured
    pass


UNREADABLE = []  # one line per present file that cannot be read; main() reports them as findings


def load(path):
    """{} for a missing file, as before; a present file that cannot be read is {} too, and named in UNREADABLE
    (weak-checks audit 2026-11-29: a BOM'd stop-checks.json was read as absent, without a word)."""
    v = json_file.load(path, {}, UNREADABLE)
    return {} if v is None else v


DISPATCHER = "pretool-dispatcher.cjs"


def with_dispatched(settings, root):
    """The gates helpers/pretool-dispatcher.cjs runs (core/hooks/pretool-gates.json, 2026-12-09) are wired wherever the
    dispatcher is: a hooks file that wires it gets those rows added to its PreToolUse list, each with its own matcher,
    timeout and onFailure - the dispatcher keeps all three per gate. Without this, every gate moved into the dispatcher
    read as unwired here, and a settings copy of one of them as no duplicate. The dispatcher's command names
    $CLAUDE_PROJECT_DIR/core, so the rows come from the brain's core/hooks/, whoever ships the dispatcher row."""
    groups = ((settings or {}).get("hooks") or {}).get("PreToolUse") or []
    if not any(DISPATCHER in str(h.get("command") or "") for g in groups if isinstance(g, dict)
               for h in (g.get("hooks") or []) if isinstance(h, dict)):
        return settings
    gates = load(os.path.join(root, "core", "hooks", "pretool-gates.json"))
    extra = [g for g in ((gates.get("hooks") or {}).get("PreToolUse") or []) if isinstance(g, dict)]
    if not extra:
        return settings
    out = dict(settings)
    out["hooks"] = dict(out.get("hooks") or {})
    out["hooks"]["PreToolUse"] = list(groups) + extra
    return out


def commands_by_event(settings):
    """event -> [(matcher, command)]. The MATCHER is carried on purpose: a hook can be
    wired and still not run, because its matcher names fewer tools than the template
    does. Measured 2026-09-02: mechanism-guard was wired everywhere with matcher
    \"Bash\", the template had widened to \"Bash|Monitor\", and a hand-built watcher —
    a Monitor command — passed every brain untouched while this check reported full
    coverage. Comparing commands alone cannot see that state."""
    out = {}
    for event, groups in (settings.get("hooks") or {}).items():
        for group in groups or []:
            if not isinstance(group, dict):
                continue
            matcher = group.get("matcher") or ""
            for h in group.get("hooks") or []:
                cmd = h.get("command") if isinstance(h, dict) else None
                if cmd:
                    out.setdefault(event, []).append((matcher, cmd, h.get("onFailure") or "continue"))
    return out


def timeouts(settings):
    """(event, core file) -> the largest `timeout` any wiring of it carries. Hooks without the
    field are left out: the harness default applies there, and this check does not guess it."""
    out = {}
    for event, groups in (settings.get("hooks") or {}).items():
        for group in groups or []:
            for h in (group.get("hooks") or []) if isinstance(group, dict) else []:
                m = re.search(r"core/(?:helpers|scripts)/([\w.-]+)", h.get("command") or "") if isinstance(h, dict) else None
                t = h.get("timeout") if m else None
                if isinstance(t, (int, float)):
                    key = (event, m.group(1))
                    out[key] = max(out.get(key, 0), t)
    return out


def matcher_tools(matcher):
    """The tool names a matcher covers. An empty matcher means every tool, which can
    never be narrower than the template — so it is returned as None, not as an empty
    set, to keep \"matches everything\" apart from \"matches nothing\". A matcher is a regex,
    so a `.*` alternative matches every tool too."""
    tools = {tok.strip() for tok in (matcher or "").split("|") if tok.strip()}
    if not tools or "*" in tools or ".*" in tools:
        return None
    return tools


def same_script(path, core_file):
    """A file at another path is the core file when it is a copy of it: the same text, or a
    stale copy that kept at least half of its lines. Unreadable counts as a copy."""
    try:
        with open(path, encoding="utf-8", errors="replace") as a, \
                open(core_file, encoding="utf-8", errors="replace") as b:
            mine, core = a.read().splitlines(), b.read().splitlines()
    except OSError:
        return True
    return difflib.SequenceMatcher(None, mine, core, autojunk=False).ratio() >= 0.5


def runs_file(cmd, core_file, root, missing=True):
    """True when a wired command runs `core_file` (core/<helpers|scripts>/<name>) or a copy of it.
    The whole file name must match (`autonomous-question-gate.cjs` is no `question-gate.cjs`),
    in any path notation. A file of the same name that resolves to ANOTHER script is another
    hook: measured 2026-11-02 on a Windows brain, an instance's messaging hook
    `scripts/telegram-notify/notify.cjs` (13 % of lines shared with the core's sound
    `notify.cjs`) and the operator's own input guard, older than the core's and sharing 9 %,
    were both reported as copies that run twice.
    `missing`: what a same-named path outside core/ that does not exist counts as. The duplicate
    check keeps the careful side (a copy); the demand check passes False, so a broken path that
    merely ends in the core's file name does not stand in for the core hook (review on the macOS
    instance, 2026-11-02)."""
    name = os.path.basename(core_file)
    sub = os.path.basename(os.path.dirname(core_file))
    for dq, sq, bare in re.findall(r'"([^"]+)"|\'([^\']+)\'|(\S+)', cmd):
        path = (dq or sq or bare).replace("\\", "/")
        if path.rsplit("/", 1)[-1] != name:
            continue
        if re.search(r"(?<![\w.-])core/%s/%s$" % (sub, re.escape(name)), path):
            return True
        path = path.replace("${CLAUDE_PROJECT_DIR}", root).replace("$CLAUDE_PROJECT_DIR", root)
        path = os.path.expanduser(os.path.expandvars(path))
        if not os.path.isabs(path):
            path = os.path.join(root, path)
        if not os.path.isfile(path):
            return missing
        return same_script(path, core_file)
    return False


def declared_copy(root):
    """A test `f(command) -> bool`: is this wired command a deviation the brain declares on purpose in
    .claude/rules/local-machinery.json (instance, or an alpha whose date has not passed), with a
    reason? A user-level copy of a plugin hook can be wanted: the plugin runs in its project scope
    only, the copy guards every other project (measured 2026-11-10 on a Windows brain, the operator's
    input guard; audit-audit AA-5). Such a copy is no duplicate to drop.
    The answer comes from local-machinery.py (declared_live), the owner of that file's key rules -
    this script no longer reads the declarations itself: it compared whole commands with the keys,
    so a declaration keyed by the script's path (the other brain's habit) was unknown here. Without
    that script nothing counts as declared - the careful side, the copy is named."""
    try:
        spec = importlib.util.spec_from_file_location(
            "local_machinery", os.path.join(os.path.dirname(os.path.abspath(__file__)), "local-machinery.py"))
        lm = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lm)
        decl = lm.load(os.path.join(root, ".claude", "rules", "local-machinery.json"))
        UNREADABLE.extend(getattr(lm, "UNREADABLE", []))
        ctx = lm.Ctx(root, os.path.expanduser("~"))
    except Exception:
        return lambda cmd: False
    if not isinstance(decl, dict):
        return lambda cmd: False
    today = datetime.date.today().isoformat()
    def declared(cmd):
        # one command the key rules cannot parse counts as undeclared, it does not end the report (macOS review of #531)
        try:
            return lm.declared_live(decl, cmd, ctx, today)
        except Exception:
            return False
    return declared


def registered_via_dispatcher(root, wired):
    """Helpers a wired dispatcher runs on the brain's behalf.

    The claim is only accepted when BOTH halves hold: a dispatcher is actually wired in
    settings, AND the helper is registered in its config. Either half alone would turn
    this into a way to silence the check by writing a file.
    """
    if not any("dispatcher" in c for pairs in wired.values() for _, c, _f in pairs):
        return set()
    cfg = load(os.path.join(root, ".claude", "rules", "stop-checks.json"))
    out = set()
    for check in cfg.get("checks") or []:
        cmd = check.get("cmd") if isinstance(check, dict) else None
        m = re.match(r"core/helpers/([\w.-]+)$", cmd or "")
        if m:  # an instance check that shares a core helper's file name is not that helper
            out.add(m.group(1))
    return out


INERT_RX = re.compile(r"^\s*\*?\s*INERT-WITHOUT:\s*(\S+)(?:\s+(\S+))?", re.M)


def inert_without(helper_path):
    """(data file, [keys]) a helper declares it needs, or None. The gate is inert when the file
    is missing, or every named key is empty and the file carries no `inert_ok` reason."""
    try:
        with open(helper_path, encoding="utf-8", errors="replace") as f:
            m = INERT_RX.search(f.read(8000))
    except OSError:
        return None
    if not m:
        return None
    return m.group(1), [k for k in (m.group(2) or "").split("|") if k]


def wired_helpers(root, wired):
    """(event, helper file) for every core helper that runs here: wired directly, or
    registered behind a wired dispatcher (those run on the Stop event)."""
    out = set()
    for event, pairs in wired.items():
        for _m, cmd, _f in pairs:
            m = re.search(r"core/helpers/([\w.-]+)", cmd)
            if m:
                out.add((event, m.group(1)))
    for helper in registered_via_dispatcher(root, wired):
        out.add(("Stop", helper))
    return out


# Template permissions a brain must carry: entries into the core, and the core update path.
CORE_PERMISSION = re.compile(r"core/(helpers|scripts)|^Bash\(claude plugin (update|marketplace update|enable|disable|install)\b"
                             r"|remote set-url --push origin DISABLED")


def allow_entries(settings):
    return [e for e in ((settings.get("permissions") or {}).get("allow") or []) if isinstance(e, str)]


def granted(entry, have):
    """A template entry is granted when a brain scope carries it verbatim, or a broader glob
    whose fixed prefix the entry starts with (`Bash(node core/*)` covers `Bash(node core/helpers/*)`)."""
    for h in have:
        if h == entry:
            return True
        if h.endswith("*)") and entry.startswith(h[:-2]):
            return True
    return False


def demanded_hooks(root, template):
    """The hooks every brain must run: `core/hooks/hooks.json` (the plugin ships it since
    2.0.4) merged with a `hooks` block the settings template may still carry (cores before
    2.0.4, and fixtures that build their own template). Same shape as a settings file, so the
    readers above apply."""
    merged = {}
    for src in (with_dispatched(load(os.path.join(root, "core", "hooks", "hooks.json")), root), with_dispatched(template, root)):
        for event, groups in (src.get("hooks") or {}).items():
            merged.setdefault(event, []).extend(g for g in (groups or []) if isinstance(g, dict))
    return {"hooks": merged}


def enabled_plugins(root, cfg):
    """plugin id -> enabled, with Claude Code's precedence: the user settings, then the project's, then the project-local
    ones - a later scope's value wins, so a project's `false` switches off a plugin the user enabled (review of #1134:
    a union of every `true` listed a plugin the project had switched off)."""
    out = {}
    for p in (os.path.join(cfg, "settings.json"), os.path.join(root, ".claude", "settings.json"),
              os.path.join(root, ".claude", "settings.local.json")):
        out.update(load(p).get("enabledPlugins") or {})
    return out


def plugin_install(root, cfg, pid):
    """The installPath of the install record of `pid` that loads in this project: a record with a projectPath of
    another project is skipped (it is that project's, maybe an older version). None when no record fits."""
    for rec in (load(os.path.join(cfg, "plugins", "installed_plugins.json")).get("plugins") or {}).get(pid) or []:
        if not isinstance(rec, dict):
            continue
        pp = rec.get("projectPath")
        if pp and os.path.realpath(pp) != os.path.realpath(root):
            continue
        if rec.get("installPath"):
            return rec["installPath"]
    return None


def plugin_shipped_hooks(root, cfg):
    """(plugin id, hooks settings) of the enabled brain-core plugin whose install ships
    hooks/hooks.json — Claude Code registers those when the plugin loads, so they RUN in this
    brain without a settings line. Both halves are required: enabled (enabled_plugins), AND an
    install record with the file (plugin_install); a cache from before 2.0.4 has no hooks/ and
    ships nothing. Nothing enabled or nothing shipped -> (None, {})."""
    for pid in sorted(k for k, v in enabled_plugins(root, cfg).items() if v and re.match(r"brain-core(-\w+)?@", k)):
        ip = plugin_install(root, cfg, pid)
        shipped = with_dispatched(load(os.path.join(ip, "hooks", "hooks.json")), root) if ip else {}
        if shipped.get("hooks"):
            return pid, shipped
    return None, {}


def settings_scopes(root, cfg):
    """(path, label) of every settings file whose hooks run in this brain; the label is a fixed
    forward-slashed name for the output."""
    return ((os.path.join(root, ".claude", "settings.json"), ".claude/settings.json"),
            (os.path.join(root, ".claude", "settings.local.json"), ".claude/settings.local.json"),
            (os.path.join(cfg, "settings.json"), "the user settings.json"))


def config_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")


def runs_where(root, cfg, event, helper):
    """Where `helper` runs on `event` in this brain: the settings scopes that wire it, and the
    enabled brain-core plugin whose install ships it. An empty list = it runs nowhere."""
    core_file = next((p for p in (os.path.join(root, "core", s, helper) for s in ("helpers", "scripts"))
                      if os.path.isfile(p)), os.path.join(root, "core", "helpers", helper))
    where = [label for p, label in settings_scopes(root, cfg)
             if any(runs_file(c, core_file, root, missing=False) for _m, c, _f in commands_by_event(with_dispatched(load(p), root)).get(event, []))]
    plugin_id, shipped = plugin_shipped_hooks(root, cfg)
    if any(runs_file(c, core_file, root, missing=False) for _m, c, _f in commands_by_event(shipped).get(event, [])):
        where.append("the plugin %s (hooks/hooks.json)" % plugin_id)
    return where


def table(root):
    """Every core hook the brain must run, one row each, with its `blocks on crash` column: `yes` when the core wires
    it with "onFailure": "block" (a crash, a timeout or a missing script refuses the call), `no` when a crash lets the
    call through. Weak-checks run 2026-11-29 (G26): which gates fail open was nowhere visible. The column shows the
    state; which gate SHOULD block is a decision per gate, not this report's (it changes behaviour in every brain)."""
    template = load(os.path.join(root, "core", "templates", "settings.json"))
    rows = []
    for event, pairs in commands_by_event(demanded_hooks(root, template)).items():
        for matcher, cmd, on_failure in pairs:
            m = re.search(r"core/(?:helpers|scripts)/([\w.-]+)((?:\"?\s+[\w-]+)?)", cmd)
            if m:
                arg = m.group(2).strip('" ')   # `memory-sync.cjs import` and `... export` are two hooks
                rows.append((event, m.group(1) + (" " + arg if arg else ""), matcher or "*",
                             "yes" if on_failure == "block" else "no"))
    for n in dict.fromkeys(UNREADABLE):
        print("unreadable: %s" % n)
    if not rows:
        print("hook-coverage --table: no core hooks found under %s/core" % root)
        return 1
    print("event\thook\tmatcher\tblocks on crash")
    for r in rows:
        print("\t".join(r))
    print("blocks on crash: %d of %d core hooks; the other %d let the call through when they crash, time out or are "
          "missing" % (sum(r[3] == "yes" for r in rows), len(rows), sum(r[3] == "no" for r in rows)))
    return 1 if UNREADABLE else 0


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--runs":
        if len(sys.argv) < 4:
            print("usage: hook-coverage.py --runs <event> <helper file> [brain-root]")
            return 2
        where = runs_where(sys.argv[4] if len(sys.argv) > 4 else ".", config_dir(), sys.argv[2], sys.argv[3])
        for line in where:
            print(line)
        return 0 if where else 1
    if len(sys.argv) > 1 and sys.argv[1] == "--table":
        return table(sys.argv[2] if len(sys.argv) > 2 else ".")
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    template = load(os.path.join(root, "core", "templates", "settings.json"))
    if not template:
        for n in UNREADABLE:  # a template that is there but broken is no "pre-template core"
            print("unreadable: %s" % n)
        return 1 if UNREADABLE else 0  # no consumed template (not a brain, or pre-template core): nothing to demand
    demand = demanded_hooks(root, template)

    cfg = config_dir()
    wired = {}
    have_allow = []
    deviated = set()
    have_timeout = {}
    scopes = {}  # (event, command) -> the settings scope that wires it, as a fixed forward-slashed label
    for p, label in settings_scopes(root, cfg):
        s = with_dispatched(load(p), root)
        for event, pairs in commands_by_event(s).items():
            wired.setdefault(event, []).extend(pairs)
            for _m, c, _f in pairs:
                scopes[(event, c)] = label
        have_allow.extend(allow_entries(s))
        # A rule the brain declares in permissions._template_deviations is no gap while its declaration counts - the
        # one reader template_deviation.py (time-limited until a date, or unlimited and recertified within 90 days and
        # since the last core update; operator 2026-11-18), the same as template-drift.py.
        deviated.update(template_deviation.counts(s.get("permissions"), since_core=template_deviation.core_updated(root)))
        for key, t in timeouts(s).items():
            have_timeout[key] = max(have_timeout.get(key, 0), t)

    # The plugin's hooks run here too. A copy of one of them in a settings scope makes the
    # gate fire TWICE per call (Claude Code dedupes only across settings files, never a
    # plugin's copy against a settings copy) — named before the shipped hooks join `wired`,
    # so every later check sees the brain as it runs: plugin hooks plus its own.
    duplicate = []
    declared = declared_copy(root)
    plugin_id, shipped = plugin_shipped_hooks(root, cfg)
    for event, pairs in commands_by_event(shipped).items():
        for _m, cmd, _f in pairs:
            m = re.search(r"core/(helpers|scripts)/([\w.-]+)", cmd)
            if not m:
                continue
            core_file = os.path.join(root, "core", m.group(1), m.group(2))
            for _wm, wc, _wf in wired.get(event, []):
                if declared(wc):
                    continue
                if runs_file(wc, core_file, root):
                    duplicate.append("%s: %s runs twice - the plugin %s ships it (hooks/hooks.json) and %s wires a "
                                     "copy; drop the copy from %s" % (event, m.group(2), plugin_id,
                                                                      scopes.get((event, wc), "a settings scope"),
                                                                      scopes.get((event, wc), "that settings file")))
        wired.setdefault(event, []).extend(pairs)
    for key, t in timeouts(shipped).items():
        have_timeout[key] = max(have_timeout.get(key, 0), t)

    # A hook wired with a SHORTER timeout than the template is killed before the core expects
    # it to be done, and a killed SessionStart hook reports nothing. The field reaches a brain
    # only at bootstrap, like the hooks themselves. Measured 2026-10-19 on a Windows brain: the
    # start report took 18-28 s against 30 s, one start was killed after 31 s and its report
    # never arrived; the template went to 60 s, and without this line no existing brain hears it.
    shorter = []
    for (event, helper), want in sorted(timeouts(demand).items()):
        have = have_timeout.get((event, helper))
        if have is not None and have < want:
            shorter.append("%s: %s has timeout %s s - the template gives it %s s; raise it in .claude/settings.json"
                           % (event, helper, have, want))

    not_granted = []
    for entry in allow_entries(template):
        if CORE_PERMISSION.search(entry) and not granted(entry, have_allow) and entry not in deviated:
            not_granted.append('permissions: "%s" from the core template is not granted here - every run of a core '
                               'tool it covers ends in a prompt, or in auto mode in the classifier refusing it; add it '
                               'to .claude/settings.json permissions.allow' % entry)

    # A helper can be wired INDIRECTLY: a dispatcher hook runs several checks itself
    # and the settings then name only the dispatcher. Matching on filenames alone
    # reports those as missing — measured 2026-08-20 on an instance that consolidated
    # seven Stop hooks into one: two live helpers were reported missing every session,
    # and a warning that is always there stops being a signal.
    dispatched = registered_via_dispatcher(root, wired)

    missing = []
    narrower = []
    fail_open = []
    for event, pairs in commands_by_event(demand).items():
        for matcher, cmd, on_failure in pairs:
            # Any template hook pointing INTO the consumed core counts, not just
            # helpers/. Measured 2026-08-20: brain-check.sh lives in core/scripts, so a
            # brain that never wired it was reported as fully covered — the check that
            # exists to catch "shipped but not wired" had a blind spot of exactly that
            # shape.
            m = re.search(r"core/(helpers|scripts)/([\w.-]+)", cmd)
            if not m:
                continue  # template command outside the core: not this check's contract
            sub, helper = m.group(1), m.group(2)
            if not os.path.isfile(os.path.join(root, "core", sub, helper)):
                continue  # not in the consumed core yet: nothing to wire
            core_file = os.path.join(root, "core", sub, helper)
            runs = [(m, c, f) for m, c, f in wired.get(event, []) if runs_file(c, core_file, root, missing=False)]
            hits = [(m, c) for m, c, _f in runs]
            # A gate the template makes fail CLOSED (onFailure: block, Claude Code >= 2.1.295)
            # but this brain wires with the default "continue": a crash, a timeout or a
            # missing script then lets every action through. Field only reaches a brain at
            # bootstrap, like the hooks themselves, so it is checked the same way.
            if on_failure == "block" and hits and not any(f == "block" for _m, _c, f in runs):
                fail_open.append("%s: %s fails open - the template sets \"onFailure\": \"block\"" % (event, helper))
            if hits:
                # Wired — but a matcher that names fewer tools than the template means
                # the hook does not run where the template says it must.
                want = matcher_tools(matcher)
                if want:
                    for m, _c in hits:
                        have = matcher_tools(m)
                        if have is None:
                            continue  # matches everything, never narrower
                        gap = want - have
                        if gap:
                            narrower.append(
                                "%s: %s runs only on %s — the template also wires %s"
                                % (event, helper, m or "(none)", "|".join(sorted(gap)))
                            )
                continue
            if helper in dispatched:
                continue  # runs behind a dispatcher, see registered_via_dispatcher()
            missing.append("%s: %s" % (event, cmd))

    # A wired gate whose INSTANCE DATA is missing checks nothing and says so nowhere, or only on
    # stderr, where nobody reads it. Measured twice: 2026-10-10 on a Windows instance
    # (public-text-guard wired, leak-names.json missing) and 2026-10-12 on the same instance
    # (live-read-gate wired, live-read.json missing — a silent no-op in a brain with three live
    # systems, found only by a coherence scan). Each helper declares its data file in its own
    # header (`INERT-WITHOUT: <file> <key>[|<key>]`), so this check needs no hand list: a new
    # data-only gate is covered by the line it ships with. A brain for which "nothing to check"
    # IS the right state (no live systems) says so in the file — `"inert_ok": "<reason>"` — the
    # same declared-with-a-reason move as local-machinery.json; an empty list copied from the
    # template is not a decision.
    inert = []
    for event, helper in sorted(wired_helpers(root, wired)):
        need = inert_without(os.path.join(root, "core", "helpers", helper))
        if not need:
            continue
        rel, keys = need
        data_path = os.path.join(root, *rel.split("/"))
        if not os.path.isfile(data_path):
            inert.append("%s: %s is wired but %s does not exist - it checks nothing; fill it (template: "
                         "core/templates/rules-instance/) or say why in \"inert_ok\"" % (event, helper, rel))
            continue
        data = load(data_path) or {}
        ok = data.get("inert_ok")
        if keys and not any(data.get(k) for k in keys) and not (isinstance(ok, str) and ok.strip()):
            inert.append("%s: %s is wired but %s has no %s - it checks nothing; fill it or say why in \"inert_ok\""
                         % (event, helper, rel, " or ".join(keys)))

    # A live system nobody checks. live-watchdog.cjs runs a SUITE's check after N writes, but
    # only for the live systems the instance maps to a check; a live-read.json domain with no
    # suite of the same name in live-watchdog.json is written to without anything measuring it
    # between the writes. The core cannot write that check (it lives in the suite), so it makes
    # the gap visible instead - same declared-with-a-reason exit as inert_ok: `no_check`.
    if os.path.isfile(os.path.join(root, "core", "helpers", "live-watchdog.cjs")):
        domains = load(os.path.join(root, ".claude", "rules", "live-read.json")).get("domains") or []
        lw = load(os.path.join(root, ".claude", "rules", "live-watchdog.json"))
        checked = {s.get("name") for s in lw.get("suites") or [] if isinstance(s, dict) and s.get("check")}
        reasons = lw.get("no_check") if isinstance(lw.get("no_check"), dict) else {}
        for d in domains:
            name = d.get("name") if isinstance(d, dict) else None
            # a domain of `paths` alone holds files written for the operator's hand: no tool call to measure after
            if name and d.get("paths") and not d.get("tools") and not d.get("bash"):
                continue
            if name and name not in checked and not str(reasons.get(name) or "").strip():
                inert.append("live system \"%s\" (live-read.json) has no check in .claude/rules/live-watchdog.json - "
                             "writes to it run unmeasured; register its suite's check script, or say why in "
                             "\"no_check\"" % name)

    # The reverse gap: a hook wired HERE whose helper the consumed core does not ship. With
    # "onFailure": "block" it refuses every call it matches — measured 2026-10-11 on a Windows
    # instance: instance-key-gate.cjs was wired from the template of an off-pin core checkout;
    # once core/ went back to its pin the file was gone and every Bash call in two sessions was
    # refused ("Cannot find module …"), while this check reported nothing. Wiring must follow
    # the template of the core that is actually consumed.
    broken = []
    for event, pairs in wired.items():
        for _m, cmd, on_failure in pairs:
            m = re.search(r"core/(helpers|scripts)/([\w.-]+)", cmd)
            if m and not os.path.isfile(os.path.join(root, "core", m.group(1), m.group(2))):
                broken.append("%s: %s is wired but the consumed core does not ship it - %s"
                              % (event, m.group(2), "every call it matches is refused (onFailure: block); unwire it "
                                 "or update the core" if on_failure == "block" else "the hook errors on every call; unwire it "
                                 "or update the core"))
            # A preload (`node -r <file> <hook>`, hooks/operator-lead.cjs since #683) is the same class for EVERY hook
            # that names it: node stops with "Cannot find module" before the hook runs (Windows review of #683, probe
            # 4: a core checkout older than the hooks.json that names it refuses every call). Not under helpers/ or
            # scripts/, so the line above never saw it.
            for pre in re.findall(r'(?:^|\s)-r\s+"?(?:\$\{?CLAUDE_PROJECT_DIR\}?/)?(core/[^"\s]+)"?', cmd):
                if not os.path.isfile(os.path.join(root, pre)):
                    broken.append("%s: the preload %s is named but the consumed core does not ship it - %s"
                                  % (event, pre, "every hook that names it refuses every call it matches (Cannot find "
                                     "module); update the core, or take -r out of the hook commands"))
    broken = list(dict.fromkeys(broken))   # one preload names many hooks: each finding once
    # Same class behind the dispatcher, with the opposite effect: stop-dispatcher.cjs SKIPS a
    # registered check whose file is missing (`if (!fs.existsSync(cmd)) return resolve(null)`),
    # so that gate falls away without a word while the selftest counts it as covered.
    if any("dispatcher" in c for pairs in wired.values() for _, c, _f in pairs):
        stop_cfg = load(os.path.join(root, ".claude", "rules", "stop-checks.json"))
        for check in stop_cfg.get("checks") or []:
            cmd = check.get("cmd") if isinstance(check, dict) else None
            if cmd and re.match(r"core/(helpers|scripts)/", cmd) and not os.path.isfile(os.path.join(root, cmd)):
                broken.append("Stop: %s is registered in .claude/rules/stop-checks.json but the consumed core does not "
                              "ship it - the dispatcher skips it without a word, so that check never runs"
                              % os.path.basename(cmd))

    unreadable = ["unreadable: %s" % n for n in dict.fromkeys(UNREADABLE)]
    findings = unreadable + duplicate + broken + missing + narrower + fail_open + shorter + inert + not_granted
    for line in findings:
        print(line)
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
