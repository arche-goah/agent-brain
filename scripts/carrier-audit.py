#!/usr/bin/env python3
"""carrier-audit.py — does each lesson in the feedback protocol BIND, or is it prose?

WHY (operator, 2026-10-26, after two corrections in one afternoon were "carried" by a sentence in the
feedback protocol): "a rule in the protocol is no binding mechanic, we have known that for months …
a rule entered in the feedback amounts to an empty promise in the long run". Measured the same day:
lesson-carriers.py accepted `Carrier: prose, because …` and exits 0; commitments.py counted a write
to a memory or feedback file as the carrier of a promise. Both measure that something was WRITTEN,
not that something BINDS.

THE INVARIANT: a lesson about what the AI does is carried by a mechanism that runs without being
remembered — a wired gate that refuses, a data row such a gate reads, or a CI step. Everything else
is prose, however carefully worded.

Classes per entry (strongest carrier named on its `Carrier:` lines wins):
  PATH     the carrier line DECLARES a shaped path - `tool: <file>`, `writer: <file>`, `default: <file>` or
           `reader: <file>` - and that file exists and has a test (manifest 2026-12-10: shape the path before a
           record or a hold). A script only named, or declared without a test, stays REPORT. Binds like GATE.
  GATE     a named file is a hook command wired in the plugin's hooks/hooks.json or the brain's
           settings, or a .json data file whose name a wired helper reads, or a .github/workflows file;
           or a backticked id that is a rule id in a mechanism-rules.json. Untested gates are flagged.
  REPORT   a named script exists but only reports (not wired as a hook) — it informs, it does not bind.
  PENDING  only a PR reference (#123) — binds once merged and consumed; re-run then.
  PROSE    the carrier names only text: protocol, feedback.md, rules/*.md, memory, ledger, "prose".
  NONE     no carrier line at all.
An entry carrying `operator-ok: "<quote>"` on its carrier lines counts as an accepted prose decision.

Usage: carrier-audit.py [--repo DIR] [--protocol FILE] [--since YYYY-MM-DD] [--gate] [--json]
       carrier-audit.py --presence [lesson-carriers.py options]  — does an entry/memory NAME a carrier at all
  (the presence question, implemented in lesson-carriers.py; one entry point for both strengths since 2026-11-02).
  report mode (default): every entry with its class, then a summary; exit 0.
  --gate: exit 1 when an entry dated on/after --since is not GATE/PATH/PENDING and has no operator-ok —
          the blocking form for a hook or CI.
Instance data: .claude/rules/lesson-carriers.json (protocol, carrier_keys, entry_heading, other_keys —
the instance's names for the non-carrier keys that end a carrier block) — shared with lesson-carriers.py.
Also GATE: a backticked text that is (part of) a permission rule in any settings scope — allow/ask/deny
bind the harness too. A .json file counts as gate data only under .claude/rules/ or as a
mechanism-rules.json that a wired helper reads; a plugin.json is a manifest, not a gate.
"""
import argparse
import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

UNREADABLE = []  # one line per present instance file that cannot be read; main() prints them


def load(path):
    """None for a missing file, as before; a present file that cannot be read is None too, and named in UNREADABLE
    (weak-checks audit 2026-11-29: a BOM'd settings or stop-checks.json was read as absent, without a word)."""
    return json_file.load(path, None, UNREADABLE)

try:
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stderr.reconfigure(encoding="utf-8")
except (AttributeError, ValueError):
    pass

DEFAULTS = {
    "protocol": "docs/maintenance/feedback-protocol.md",
    "carrier_keys": ["Carrier"],
    "entry_heading": r"^## (\d{4}-\d{2}-\d{2})",
    "other_keys": ["Reach", "Occasion", "Rule", "Correction", "Why", "Evidence"],
}
MECH_EXT = re.compile(r"[\w./-]+\.(?:cjs|mjs|js|py|sh|ps1|json|ya?ml)\b")
PR_REF = re.compile(r"(?:#|PR\s*#?)(\d{1,5})\b")
BACKTICK = re.compile(r"`([^`\s]{2,80})`")
BACKTICK_SPACED = re.compile(r"`([^`\n]{6,200})`")   # a permission rule is quoted whole: `Bash(<cmd> <args>)`
PATH_DECL = re.compile(r"(?<![\w-])(?:tool|writer|default|reader)\s*:\s*`?([\w./-]+\.(?:cjs|mjs|js|py|sh|ps1))\b", re.I)
OPERATOR_OK = re.compile(r"operator-ok\s*:\s*[\"“„].{6,}[\"”“]", re.I)


def load_config(repo):
    cfg = dict(DEFAULTS)
    d = load(os.path.join(repo, ".claude", "rules", "lesson-carriers.json"))
    for k in DEFAULTS:
        if isinstance(d, dict) and d.get(k):
            cfg[k] = d[k]
    return cfg


def entries(text, heading_rx):
    rx = re.compile(heading_rx)
    cur = None
    for line in text.splitlines():
        m = rx.match(line)
        if m:
            if cur:
                yield cur
            cur = [m.group(1), line[m.end():].strip(" —-:·"), []]
        elif line.startswith("## ") and cur:
            yield cur
            cur = None
        elif cur is not None:
            cur[2].append(line)
    if cur:
        yield cur


def key_rx(keys):
    return re.compile(r"^\s*\**(?:%s)\**\s*:" % "|".join(re.escape(k) for k in keys), re.I)


def carrier_text(body, keys, other_keys=DEFAULTS["other_keys"]):
    """The text of every carrier line plus its continuation lines (until a blank or another key)."""
    rx, other = key_rx(keys), key_rx(other_keys)
    out, on = [], False
    for ln in body:
        if rx.match(ln):
            on = True
            out.append(ln)
        elif on and ln.strip() and not other.match(ln) and not ln.startswith("**"):
            out.append(ln)
        else:
            on = False
    return "\n".join(out) if out else None


def hook_commands(repo, core):
    """Every command string wired as a hook: plugin hooks.json + the brain's settings files."""
    cmds = []
    files = ([os.path.join(core, "hooks", "hooks.json"),
              os.path.join(core, "hooks", "pretool-gates.json")]   # the gates helpers/pretool-dispatcher.cjs runs (2026-12-09)
             + [os.path.join(repo, ".claude", n) for n in ("settings.json", "settings.local.json")]
             + [os.path.join(os.path.expanduser("~"), ".claude", "settings.json")])   # user scope wires gates too
    for fp in files:
        d = load(fp)
        if not isinstance(d, dict):
            continue
        for ev in (d.get("hooks") or {}).values():
            for m in ev:
                for h in m.get("hooks", []):
                    if h.get("command"):
                        cmds.append(h["command"])
    # The stop dispatcher (a hook itself) runs every row of the instance's stop-checks.json —
    # those checks are wired just as much. Measured 2026-10-28 on the macOS instance: a Stop check
    # wired only there was called "report only", and the pre-commit refused a protocol entry
    # naming it as its carrier.
    d = load(os.path.join(repo, ".claude", "rules", "stop-checks.json"))
    rows = (d.get("checks") or []) if isinstance(d, dict) else []
    cmds += [r["cmd"] for r in rows if isinstance(r, dict) and isinstance(r.get("cmd"), str)]
    return cmds


def permission_rules(repo):
    """Every ask and deny rule string in the brain's and the user's settings. An allow rule binds nothing: it only
    spares a dialog, the same command without it still runs (weak-checks run 2026-11-29, S6: a lesson quoting a backticked
    part of `Bash(git commit *)` in allow was classed GATE)."""
    rules = []
    for fp in ([os.path.join(repo, ".claude", n) for n in ("settings.json", "settings.local.json")]
               + [os.path.join(os.path.expanduser("~"), ".claude", "settings.json")]):
        d = load(fp)
        if not isinstance(d, dict):
            continue
        perms = d.get("permissions") or {}
        for k in ("ask", "deny"):
            rules += [r for r in perms.get(k) or [] if isinstance(r, str)]
    return rules


def wired_basenames(cmds):
    names = set()
    for c in cmds:
        for tok in re.findall(r"[\w./${}-]+\.(?:cjs|mjs|js|py|sh|ps1)", c):
            names.add(os.path.basename(tok))
    return names


def helper_sources(repo, core, wired):
    """Source text of every wired helper — to see which data files they read."""
    src = []
    for root in (core, repo):
        for fp in walk_files(root):
            if os.path.basename(fp) in wired:
                try:
                    with open(fp, encoding="utf-8", errors="replace") as f:
                        src.append(f.read())
                except OSError:
                    pass
    return "\n".join(src)


def mechanism_rule_ids(repo, core):
    ids = set()
    for fp in (os.path.join(repo, ".claude", "rules", "mechanism-rules.json"), os.path.join(core, "mechanism-rules.json")):
        d = load(fp)
        if d is None:
            continue
        rules = d.get("rules", d) if isinstance(d, dict) else d
        for r in rules if isinstance(rules, list) else []:
            if isinstance(r, dict) and r.get("id"):
                ids.add(str(r["id"]))
    return ids


def walk_files(root):
    """Every file under root, hidden folders included (.claude/rules holds the gate data), no node_modules/.git."""
    for dp, dns, fns in os.walk(root):
        dns[:] = [d for d in dns if d not in ("node_modules", ".git")]
        for fn in fns:
            yield os.path.join(dp, fn)


def find_file(token, roots):
    token = token.strip("`'\"(),; ").rstrip(".")   # a leading dot is part of .claude/…
    for root in roots:
        p = os.path.join(root, token)
        if os.path.isfile(p):
            return p
    base = os.path.basename(token)
    for root in roots:
        for fp in walk_files(root):
            if os.path.basename(fp) == base:
                return fp
    return None


def has_test(path, roots):
    stem = os.path.splitext(os.path.basename(path))[0]
    names = (f"test-{stem}.", f"{stem}-test.", f"{stem}.test.", f"test_{stem}.")
    for root in roots:
        for fp in walk_files(root):
            if os.path.basename(fp).startswith(names):
                return True
    return False


def classify(ctext, ctx):
    if ctext is None:
        return "NONE", []
    if OPERATOR_OK.search(ctext):
        return "OPERATOR-OK", []
    # The carrier field that DECLARES itself prose or none is prose, whatever it names after (S6: "Carrier: prose for
    # now; maybe later something next to `mechanism-guard.cjs`" was classed GATE on the helper's name).
    if re.match(r"""[^:\n]{0,40}:\s*["'`*_]*(?:prose|none)\b""", ctext, re.I):
        return "PROSE", []
    found, cls = [], None
    tokens = set(MECH_EXT.findall(ctext))
    for tok in tokens:
        fp = find_file(tok, ctx["roots"])
        if not fp:
            continue
        base = os.path.basename(fp)
        posix = fp.replace(os.sep, "/")   # OS-1: compare forward-slashed text, never the platform separator
        gate_data = ("/.claude/rules/" in posix or base == "mechanism-rules.json") and base in ctx["helper_src"]
        is_gate = base in ctx["wired"] or "/.github/workflows/" in posix or (fp.endswith(".json") and gate_data)
        if is_gate:
            cls = "GATE"
            found.append(base + ("" if fp.endswith(".json") or has_test(fp, ctx["roots"]) else " (untested)"))
        elif cls != "GATE" and not fp.endswith((".md",)):
            cls = cls or "REPORT"
            found.append(base + " (report only)")
    for tok in PATH_DECL.findall(ctext):
        fp = find_file(tok, ctx["roots"])
        if fp and cls != "GATE" and has_test(fp, ctx["roots"]):
            cls = "PATH"
            found.append(f"declared path {os.path.basename(fp)}")
    for tok in BACKTICK.findall(ctext):
        if tok in ctx["rule_ids"]:
            cls = "GATE"
            found.append(f"mechanism rule `{tok}`")
    for tok in BACKTICK_SPACED.findall(ctext):
        if any(tok in r for r in ctx["perm_rules"]):
            cls = "GATE"
            found.append(f"permission rule `{tok}`")
    if cls:
        return cls, found
    if PR_REF.search(ctext):
        return "PENDING", ["PR " + ", ".join("#" + n for n in PR_REF.findall(ctext))]
    return "PROSE", []


def presence(argv):
    """`--presence`: the weaker question of the same `Carrier:` lines — does an entry or a lesson memory NAME a
    carrier at all (lesson-carriers.py, kept as the implementation module its fixture imports). One entry point
    for both strengths (audit of the audits 2026-11-02: two scripts asked the same question of the same lines)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "lesson_carriers", os.path.join(os.path.dirname(os.path.abspath(__file__)), "lesson-carriers.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    sys.argv = ["carrier-audit.py --presence", *[a for a in argv if a != "--presence"]]
    return mod.main()


def main():
    if "--presence" in sys.argv[1:]:
        return presence(sys.argv[1:])
    ap = argparse.ArgumentParser(description="does each lesson bind, or is it prose?")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--core", help="core root (default <repo>/core, else the repo itself)")
    ap.add_argument("--protocol")
    ap.add_argument("--since")
    ap.add_argument("--gate", action="store_true")
    ap.add_argument("--staged", action="store_true",
                    help="judge only entries the staged protocol adds over HEAD (pre-commit); implies --gate")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    if a.staged:
        a.gate = True
    repo = os.path.abspath(a.repo)
    core = os.path.abspath(a.core or (os.path.join(repo, "core") if os.path.isdir(os.path.join(repo, "core", "helpers")) else repo))
    cfg = load_config(repo)
    proto = a.protocol or os.path.join(repo, cfg["protocol"])
    known = None
    if a.staged:
        import subprocess
        rel = os.path.relpath(proto, repo).replace(os.sep, "/")
        def show(ref):
            r = subprocess.run(["git", "-C", repo, "show", f"{ref}:{rel}"], capture_output=True, text=True, encoding="utf-8")
            return r.stdout if r.returncode == 0 else None
        staged_text = show("")          # ":path" = the index
        if staged_text is None:
            return 0                    # protocol not in this commit's tree: nothing to judge
        head_text = show("HEAD") or ""
        known = {(d, t) for d, t, _ in entries(head_text, cfg["entry_heading"])}
        text = staged_text
    try:
        if known is None:
            with open(proto, encoding="utf-8") as f:
                text = f.read()
    except OSError as e:
        print(f"carrier-audit: cannot read {proto}: {e}")
        print("carrier-audit summary: NOT checked (protocol unreadable)")
        return 1 if a.gate else 0
    wired = wired_basenames(hook_commands(repo, core))
    ctx = {"roots": [repo, core], "wired": wired, "helper_src": helper_sources(repo, core, wired),
           "rule_ids": mechanism_rule_ids(repo, core), "perm_rules": permission_rules(repo)}
    rows = []
    for date, title, body in entries(text, cfg["entry_heading"]):
        if a.since and date < a.since:
            continue
        if known is not None and (date, title) in known:
            continue                    # --staged: only what this commit adds
        ctext = carrier_text(body, cfg["carrier_keys"], cfg["other_keys"])
        if ctext is None:
            # Entries older than the carrier-line convention: judge the whole text, say so.
            cls, why = classify("\n".join(body), ctx)
            cls = "NONE" if cls == "PROSE" else cls
            why = why + ["no carrier line — judged from the text"]
        else:
            cls, why = classify(ctext, ctx)
        rows.append({"date": date, "title": title, "class": cls, "evidence": why})
    counts = {}
    for r in rows:
        counts[r["class"]] = counts.get(r["class"], 0) + 1
    bad = [r for r in rows if r["class"] not in ("GATE", "PATH", "PENDING", "OPERATOR-OK")]
    for n in dict.fromkeys(UNREADABLE):  # on stderr in --json mode, so the JSON on stdout stays parseable
        print(f"carrier-audit: unreadable: {n}", file=sys.stderr if a.json else sys.stdout)
    if a.json:
        print(json.dumps({"entries": rows, "counts": counts}, ensure_ascii=False, indent=1))
    else:
        for r in rows:
            ev = f" — {'; '.join(r['evidence'])}" if r["evidence"] else ""
            print(f"{r['class']:<11} {r['date']} {r['title'][:90]}{ev}")
        print("carrier-audit summary: entries=%d %s not-binding=%d" % (
            len(rows), " ".join(f"{k.lower()}={v}" for k, v in sorted(counts.items())), len(bad)))
        if a.gate and bad:
            print("carrier-audit: a lesson about what the AI does must name a mechanism that BINDS — a tested tool, writer, "
                  "default or reader declared as `writer: <file>` (etc.), a wired gate, a data row a wired gate reads, a "
                  "mechanism-rules id or a CI step (build it in this commit). Prose only with the "
                  "operator's quoted word on the carrier line: operator-ok: \"<quote>\" (date).")
    return 1 if (a.gate and bad) else 0


if __name__ == "__main__":
    sys.exit(main())
