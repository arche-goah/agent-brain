#!/usr/bin/env python3
"""Fixture for scripts/gate-health.py: a gate that timed out in two sessions is named; one session is not (below the
threshold); a gate's decision (a refusal with a reason) and an old transcript are no malfunction; --all lists every
gate. Usage: python3 scripts/gate-health-test.py   (exit 0 = pass)"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
fails = 0


def ok(c, label, out=""):
    global fails
    print(("  ok    " if c else "  FAIL  ") + label + ("" if c else f": {out!r}"))
    fails += 0 if c else 1


def result(text):
    return json.dumps({"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": "t", "is_error": True, "content": text}]}}) + "\n"


TIMEOUT = 'PreToolUse:Bash hook error: [node "$CLAUDE_PROJECT_DIR/core/helpers/slow-gate.cjs"]: timed out; blocking because onFailure is "block"'
NUMBERED = 'PreToolUse:Bash hook error: [command hook 7]: timed out; blocking because onFailure is "block"'
DECISION = "PreToolUse:Bash hook error: MECHANISM CHECK (agent-brain): a heredoc"

with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    (d / "s1.jsonl").write_text(result(TIMEOUT) + result(DECISION), encoding="utf-8")
    (d / "s2.jsonl").write_text(result(TIMEOUT) + result(NUMBERED), encoding="utf-8")
    old = d / "s0.jsonl"
    old.write_text(result(TIMEOUT) * 5, encoding="utf-8")
    t = time.time() - 30 * 86400
    os.utime(old, (t, t))

    def run(*a):
        return subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache", *a],
                              capture_output=True, text=True, encoding="utf-8").stdout

    out = run()
    ok("slow-gate timed out 2x in 2 session(s)" in out, "a gate that timed out in two sessions is named, with count and sessions", out)
    ok("command hook 7" not in out, "one session is below the threshold", out)
    ok("MECHANISM" not in out, "a gate's decision is no malfunction", out)
    ok("7x" not in out, "a transcript older than the window is not counted", out)
    out = run("--all")
    ok("command hook 7 timed out 1x in 1 session(s)" in out, "--all lists every gate, a numbered hook too", out)
    # a hook cut off at its limit lets the call pass and writes no refusal text: read from the harness's record (AA-2)
    def cancelled(cmd, timed_out=True):
        return json.dumps({"type": "attachment", "attachment": {"type": "hook_cancelled", "hookEvent": "PreToolUse",
                                                               "command": cmd, "timedOut": timed_out}}) + "\n"
    ok("cut off" not in run(), "no hook cut off: no line", run())
    preload = 'node -r "/x/hooks/lead.cjs" "/x/helpers/open-gate.cjs"'
    (d / "s3.jsonl").write_text(cancelled(preload) * 2 + cancelled("python3 /x/once.py --hook"), encoding="utf-8")
    (d / "s4.jsonl").write_text(cancelled(preload) + cancelled("node /x/esc-gate.cjs", False), encoding="utf-8")
    out = run()
    ok("open-gate (PreToolUse) 3x in 2 session(s)" in out, "a hook cut off in two sessions is named, not its preload", out)
    ok("once" not in out, "cut off in one session: below the threshold", out)
    ok("once (PreToolUse) 1x" in run("--all"), "--all names it", run("--all"))
    ok("esc-gate" not in run("--all"), "a hook the operator interrupted is no timeout", run("--all"))
    empty = d / "empty"
    empty.mkdir()
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(empty), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    # an empty or missing folder is no "all quiet": it says it did not look (audit-audit 2026-11-30, F12)
    ok("NOT checked" in out, "no transcripts: said, not silent", out)
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d / "missing"), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("NOT checked" in out, "a missing folder: said, not silent", out)
    # review of #729: a *.jsonl that is a folder, or a transcript older than the window, is nothing read
    odd = d / "odd"
    (odd / "x.jsonl").mkdir(parents=True)
    old = odd / "old.jsonl"
    old.write_text("{}\n", encoding="utf-8")
    os.utime(old, (time.time() - 30 * 86400, time.time() - 30 * 86400))
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(odd), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("NOT checked" in out, "only a folder named *.jsonl and a transcript older than the window: said, not silent", out)
    junk = d / "junk"
    junk.mkdir()
    (junk / "j.jsonl").write_text('not json "text"\nstill not\n', encoding="utf-8")
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(junk), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("NOT checked" in out, "a transcript without one JSON record is nothing read: said, not silent", out)
    quiet = d / "quiet"
    quiet.mkdir()
    (quiet / "q.jsonl").write_text(json.dumps({"type": "user", "message": {"role": "user", "content": "hi"}}) + "\n", encoding="utf-8")
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(quiet), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok(out == "", "all quiet (a transcript without a malfunction): silent", out)

# --- 2026-12-08: since 2026-11-26 every hook command carries the operator-lead preload (`node -r "<lead>" "<gate>"`);
# the gate form read only `[node "<gate>"]`, so every malfunction since was named "a hook" (macOS instance: a
# conditional-order-gate timeout of that day stood in the 14-day report as "a hook timed out 1x")
PRELOAD = ('PreToolUse:Bash hook error: [node -r "$CLAUDE_PROJECT_DIR/core/hooks/operator-lead.cjs" '
           '"$CLAUDE_PROJECT_DIR/core/helpers/slow-gate.cjs"]: timed out; blocking because onFailure is "block"')
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    (d / "p1.jsonl").write_text(result(PRELOAD), encoding="utf-8")
    (d / "p2.jsonl").write_text(result(PRELOAD), encoding="utf-8")
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache"],
                         capture_output=True, text=True, encoding="utf-8").stdout
    ok("slow-gate timed out 2x in 2 session(s)" in out, "a gate run with the operator-lead preload is named, not 'a hook'", out)
    ok("operator-lead" not in out, "the preload is not taken for the gate", out)

# --- audit-audit 2026-12-14 (AA-15): behind the dispatcher the bracket names pretool-dispatcher.cjs for every gate; the
# refusal's own `BLOCKED (<gate>)` or `LABEL:` is its name ("pretool-dispatcher 132 refusals" were verdicts of 8 gates)
sys.path.insert(0, str(HERE))
import importlib.util  # noqa: E402
_spec = importlib.util.spec_from_file_location("gate_health", HERE / "gate-health.py")
gh_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gh_mod)
DISP = ('PreToolUse:Bash hook error: [node -r "/x/hooks/pin-guard.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/pretool-dispatcher.cjs"]: '
        'BLOCKED (instance-key-gate): this GitHub text carries no instance key.')
DISP2 = ('PreToolUse:Bash hook error: [node -r "/x/hooks/pin-guard.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/pretool-dispatcher.cjs"]: '
         'PR-OVERLAP: 2 open PR(s) change the same lines')
DISP3 = ('PreToolUse:Bash hook error: [node -r "/x/hooks/pin-guard.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/pretool-dispatcher.cjs"]: '
         'timed out; blocking because onFailure is "block"')
ok(gh_mod.label_of(DISP) == "instance-key-gate", "behind the dispatcher a BLOCKED (<gate>) refusal keeps the gate's name", gh_mod.label_of(DISP))
ok(gh_mod.label_of(DISP2) == "PR-OVERLAP", "behind the dispatcher a LABEL: refusal keeps its label", gh_mod.label_of(DISP2))
ok(gh_mod.label_of(DISP3) == "pretool-dispatcher", "a refusal with no label of its own is still named by the script (control)", gh_mod.label_of(DISP3))

# --- marker rate per gate (operator 2026-11-23: "a gate that errs is a finding"): >= 20 refusals, > 50 % by marker
def use(i, cmd):
    return json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [
        {"type": "tool_use", "id": f"u{i}", "name": "Bash", "input": {"command": cmd}}]}}) + "\n"


def res(i, err, text):
    return json.dumps({"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": f"u{i}", "is_error": err, "content": text}]}}) + "\n"


def say(text):
    return json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}) + "\n"


NOISY = "PreToolUse:Bash hook error: NOISY GATE: the order has a condition. Add `# NOISY-NONE: <why>` to the call."
QUIET = "PreToolUse:Bash hook error: QUIET-GATE (core): no. Use the documented path."
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    lines, n = [], 0
    for k in range(24):                       # 24 refusals: 16 passed by the marker it names, 8 by another form
        cmd = f"gh pr comment {k} --body-file x"
        lines += [use(n, cmd), res(n, True, NOISY)]
        if k < 13:
            lines += [use(n + 1, cmd + " # NOISY-NONE: no condition"), res(n + 1, False, "ok")]
        elif k < 16:                          # the marker as a line in the answer, then the same call
            lines += [say("NOISY-NONE: the condition is met"), use(n + 1, cmd), res(n + 1, False, "ok")]
        else:                                 # an unrelated command passes first, then the same call without a marker
            lines += [use(n + 1, "ls"), res(n + 1, False, "ok"), use(n + 2, cmd + " --edit"), res(n + 2, False, "ok")]
        n += 3
    for k in range(25):                       # 25 refusals of a gate nobody overrides
        lines += [use(n, f"cat f{k}"), res(n, True, QUIET), use(n + 1, f"cat f{k} | head"), res(n + 1, False, "ok")]
        n += 2
    for k in range(21):                       # 21 refusals that name their way on, then a changed call: the gate followed
        lines += [use(n, f"git commit -a q{k}"), res(n, True, "PreToolUse:Bash hook error: WAYON-GATE: the form that passes is a commit by path."),
                  use(n + 1, f"git commit q{k} -- f{k}"), res(n + 1, False, "ok")]
        n += 2
    for k in range(21):                       # the same in another language as instance data (way_on_patterns): a language is data
        lines += [use(n, f"edit z{k}"), res(n, True, "PreToolUse:Bash hook error: LOCAL-GATE: primero mira, luego remite."),
                  use(n + 1, f"edit z{k} ref"), res(n + 1, False, "ok")]
        n += 2
    for k in range(21):                       # 21 refusals that quote the form they demand; the re-issue carries it: followed
        lines += [use(n, f"ask the operator which way q{k} goes now please"), res(n, True, 'PreToolUse:Bash hook error: FORM-GATE: if it is one, add to the text: '
                                                    '"Decision: <hands|money> — not measurable: <why>". If not, decide it.'),
                  use(n + 1, f"ask the operator which way q{k} goes now please Decision: hands — not measurable:"),
                  res(n + 1, False, "ok")]
        n += 2
    for k in range(21):                       # control: the same refusal, a changed re-issue WITHOUT the demanded form
        lines += [use(n, f"tell the operator which way q{k} goes now please"), res(n, True, 'PreToolUse:Bash hook error: FORMLESS-GATE: if it is one, add to the text: '
                                                     '"Decision: <hands|money> — not measurable: <why>". If not, decide it.'),
                  use(n + 1, f"tell the operator which way q{k} goes now please anyway"), res(n + 1, False, "ok")]
        n += 2
    for k in range(21):                       # 21 refusals of a markerless gate that never pass (the step dropped)
        lines += [use(n, f"touch q{k}"), res(n, True, "PreToolUse:Bash hook error: NEVER-GATE: not now.")]
        n += 1
    for k in range(21):                       # 21 refusals, each repeated by an api-request-blob record (2026-12-07)
        lines += [use(n, f"touch b{k}"), res(n, True, "PreToolUse:Bash hook error: BLOB-GATE: not now."),
                  json.dumps({"type": "api-request-blob", "hash": "h", "message": json.loads(use(n, f"cd /x && touch b{k}"))["message"]}) + "\n"]
        n += 1
    for k in range(21):                       # 21 refusals passed by the identical retry (a step done in between)
        lines += [use(n, f"git pull q{k}"), res(n, True, "PreToolUse:Bash hook error: SAME-GATE: read first."),
                  use(n + 1, f"git pull q{k}"), res(n + 1, False, "ok")]
        n += 2
    for k in range(10):                       # 10 refusals, all by marker - under the 20-refusal floor
        lines += [use(n, f"rm t{k}"), res(n, True, NOISY.replace("NOISY GATE", "SMALL GATE")),
                  use(n + 1, f"rm t{k} # NOISY-NONE: ok"), res(n + 1, False, "ok")]
        n += 2
    for k in range(22):                       # 22 refusals of a read-then-confirm gate, all passed by its marker
        lines += [use(n, f"gh pr create t{k}"), res(n, True, NOISY.replace("NOISY GATE", "RULE GATE").replace("NOISY-NONE", "WAS-READ")),
                  use(n + 1, f"gh pr create t{k} # WAS-READ: read"), res(n + 1, False, "ok")]
        n += 2
    lines += [use(n, "git push # NOISY-NONE: before any refusal"), res(n, False, "ok")]   # a pre-emptive marker
    n += 1
    lines += [use(n, "make x"), res(n, True, "PreToolUse:Bash hook error: [command hook 29]: not here, use the target")]
    (d / "m.jsonl").write_text("".join(lines), encoding="utf-8")
    mk = d / "markers.json"
    mk.write_text(json.dumps({"gates": {
        "NOISY GATE": {"markers": ["NOISY-NONE"], "rule_path": False},
        "SMALL GATE": {"markers": ["NOISY-NONE"], "rule_path": False},
        "RULE GATE": {"markers": ["WAS-READ"], "rule_path": True},
        "QUIET-GATE": {"markers": ["QUIET-OK"], "rule_path": False}},
        "way_on": ["the form that passes"]}), encoding="utf-8")
    wroot = d / "wbrain"
    (wroot / ".claude" / "rules").mkdir(parents=True)
    (wroot / ".claude" / "rules" / "root-cause-patterns.json").write_text(json.dumps({"way_on_patterns": ["mira, luego remite"]}), encoding="utf-8")

    # the brain the script reads defaults to CLAUDE_PROJECT_DIR; a run inside a real brain must not see its instance
    # words (measured while building this: a real brain's way_on_patterns leaked into the no-data control)
    bare = d / "bare-brain"
    bare.mkdir()
    env = {**os.environ, "CLAUDE_PROJECT_DIR": str(bare)}

    def run2(*a):
        return subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--markers", str(mk), *a],
                              capture_output=True, text=True, encoding="utf-8", env=env).stdout

    out = run2("--no-cache")
    ok("NOISY GATE errs often - 16 of 24 refusals (67 %) passed by its override marker" in out,
       "an override gate with >= 20 refusals mostly passed by its marker errs often, the answer-line form counted", out)
    ok("QUIET-GATE is bypassed often - 25 of 25 refusals (100 %) passed in another form" in out,
       "a gate whose refusals pass in another form is reported too, with or without a marker (strand review)", out)
    ok("NEVER-GATE" not in out and "SAME-GATE" not in out,
       "refusals that never pass, or pass as the identical retry, are no finding", out)
    ok("SMALL GATE" not in out, "under 20 refusals is no finding (floor)", out)
    ok("RULE GATE" not in out, "a gate whose marker is its rule path never errs often, 100 % or not (data field)", out)
    out = run2("--rates", "--no-cache")
    ok("NOISY GATE | 24 | 16 | 67 % | no | NOISY-NONE 24" in out and "QUIET-GATE | 25 | 0 | 0 % | no" in out
       and "SMALL GATE | 10 | 10 | 100 % | no" in out and "RULE GATE | 22 | 22 | 100 % | yes | WAS-READ 22" in out,
       "--rates: gate · refusals · by own marker · rate · rule path · calls carrying it (a pre-emptive marker counted)", out)
    ok("QUIET-GATE | 25 | 0 | 0 % | no | QUIET-OK 0 | 25 | 0" in out and "NEVER-GATE | 21 | 0 | 0 % | - | - | 0 | 21" in out
       and "SAME-GATE | 21 | 0 | 0 % | - | - | 0 | 0" in out,
       "--rates: other form and never passed per gate, a markerless gate rated too", out)
    ok("BLOB-GATE | 21 | 0 | 0 % | - | - | 0 | 21" in out,
       "a call repeated by an api-request-blob record counts once, its copy is no pass in another form", out)
    ok("WAYON-GATE | 21 | 0 | 0 % | - | - | 0 | 0" in out,
       "a changed call after a refusal that names its way on (gate-markers.json way_on) is the gate followed, not another form", out)
    ok("FORM-GATE | 21 | 0 | 0 % | - | - | 0 | 0" in out,
       "a re-issue that newly carries the form the refusal quoted is the gate followed, not another form", out)
    ok("FORMLESS-GATE | 21 | 0 | 0 % | - | - | 21 | 0" in out,
       "a changed re-issue without the demanded form still counts as another form (control)", out)
    ok("LOCAL-GATE | 21 | 0 | 0 % | - | - | 21 | 0" in out,
       "without the instance's way-on words the same refusal in another language counts as another form (control)", out)
    out = run2("--rates", "--no-cache", "--root", str(wroot))
    ok("LOCAL-GATE | 21 | 0 | 0 % | - | - | 0 | 0" in out,
       "with the instance's way_on_patterns (root-cause-patterns.json, the reader root-cause-gate uses) it is followed", out)
    ok("NOISY-NONE 24 (shared with SMALL GATE)" in out, "a marker two gates share says so in the column (Windows review of #646)", out)
    ok("command hook 29 | 1 |" in out and "a hook" not in out, "a refusal without a label is named by its hook number, not 'a hook' (Windows review)", out)
    # NOISY-NONE: 13 in calls + 10 SMALL + 1 pre-emptive = 24 calls carry it; the 3 answer lines are no calls
    # the cache: a second run reads it, a grown transcript is read again
    root = d / "brain"
    root.mkdir()
    first = run2("--rates", "--root", str(root))
    ok((root / ".claude-state" / "gate-health-cache.json").is_file(), "the counts are cached per transcript")
    ok(run2("--rates", "--root", str(root)) == first, "a run from the cache gives the same table", first)
    with (d / "m.jsonl").open("a", encoding="utf-8") as fh:
        fh.write(use(9999, "cat zz") + res(9999, True, QUIET))
    ok("QUIET-GATE | 26 |" in run2("--rates", "--root", str(root)), "a grown transcript is read again, not served from the cache")

# --- 2026-12-13 (macOS instance): public-text-guard has no marker - its way on is a changed call it judges again. 8 of its
# "passed in another form" were the text changed or the call no longer publishing. The SHIPPED gate-markers.json says so.
PTG = ('PreToolUse:Bash hook error: [node "$CLAUDE_PROJECT_DIR/core/helpers/public-text-guard.cjs"]: BLOCKED '
       '(public-text-guard): text for o/pub names someone from the watch list: "x" (the published text).')
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    lines, n = [], 0
    for k in range(21):
        lines += [use(n, f"git -C /w{k} commit -m named-{k} -- notes.md"), res(n, True, PTG),
                  use(n + 1, f"git -C /w{k} commit -m clean-{k} -- notes.md"), res(n + 1, False, "ok")]
        n += 2
    (d / "p.jsonl").write_text("".join(lines), encoding="utf-8")
    bare = d / "bare"
    bare.mkdir()
    env = {**os.environ, "CLAUDE_PROJECT_DIR": str(bare)}
    shipped = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache", "--rates"],
                             capture_output=True, text=True, encoding="utf-8", env=env).stdout
    ok("public-text-guard | 21 | 0 | 0 % | yes | - | 0 | 0" in shipped,
       "public-text-guard: a changed call that passes is its way on, not another form (shipped gate-markers.json)", shipped)
    raw = json.loads((HERE.parent / "gate-markers.json").read_text(encoding="utf-8"))
    raw["gates"].pop("public-text-guard", None)
    mk = d / "markers.json"
    mk.write_text(json.dumps(raw), encoding="utf-8")
    before = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache", "--rates",
                             "--markers", str(mk)], capture_output=True, text=True, encoding="utf-8", env=env).stdout
    ok("public-text-guard | 21 | 0 | 0 % | - | - | 21 | 0" in before,
       "control: without the entry the same 21 count as passed in another form (the measured miscount)", before)

# --- 2027-01-02 (macOS instance): two gates that read a state outside the call (GitHub, the PRs read in the turn) were named as
# "bypassed often" at every session start; the calls that passed were the same step once the state was there.
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    (d / "bare").mkdir()
    lines, n = [], 0
    for k in range(21):
        for gate_text, call in (("BLOCKED (merge-request-gate): o/r#1 - no comment says OK at the head on: macOS.", f"gh pr merge {k} -R o/r --merge --match-head-commit abc{k}"),
                                ("PRS-FIRST: o/r has 2 open PR(s) - read them before building on a new branch.", f"git -C /w{k} worktree add -b fix/a{k} /tmp/a{k} origin/main")):
            lines += [use(n, call), res(n, True, "PreToolUse:Bash hook error: " + gate_text), use(n + 1, call + "; git status"), res(n + 1, False, "ok")]
            n += 2
    (d / "p.jsonl").write_text("".join(lines), encoding="utf-8")
    raw = json.loads((HERE.parent / "gate-markers.json").read_text(encoding="utf-8"))
    for g in ("merge-request-gate", "PRS-FIRST"):
        raw["gates"][g].pop("changed_call_is_way_on", None)
    (d / "markers.json").write_text(json.dumps(raw), encoding="utf-8")
    out = {}
    for name, extra in (("shipped", []), ("without", ["--markers", str(d / "markers.json")])):
        out[name] = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache", *extra],
                                   capture_output=True, text=True, encoding="utf-8", env={**os.environ, "CLAUDE_PROJECT_DIR": str(d / "bare")}).stdout
    for g in ("merge-request-gate", "PRS-FIRST"):
        ok(f"{g} is bypassed often" not in out["shipped"], f"{g}: the same step once its state is there is no bypass (shipped gate-markers.json)", out["shipped"])
        ok(f"{g} is bypassed often - 21 of 21" in out["without"], f"control: {g} without the entry is named (the measured miscount)", out["without"])

# --- Stop holds per check and session (measured 2026-12-05 on the macOS instance: a suite's Stop hook held 82 turn ends of
# one session, each answered with text). More than --stop-holds (10) in ONE session is named; the check is the dispatcher
# label the hold names, else the hook's script name.
def hold(cmd, text):
    return json.dumps({"type": "attachment", "attachment": {"type": "hook_blocking_error", "hookName": "Stop",
                       "blockingError": {"blockingError": text, "command": cmd}}}) + "\n"


SUITE = 'node "${CLAUDE_PLUGIN_ROOT}/hooks/suite-guard.cjs" stop'
DISP = 'node "$CLAUDE_PROJECT_DIR/core/helpers/stop-dispatcher.cjs"'
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    sroot = d / "sbrain"
    (sroot / ".claude" / "rules").mkdir(parents=True)
    (sroot / ".claude" / "rules" / "stop-checks.json").write_text(json.dumps({"checks": [
        {"label": "IDLE", "marker": "IDLE-GATE", "cmd": "x.cjs"}, {"label": "EMPTY PROMISE", "marker": "PROMISE-X", "cmd": "y.cjs"}]}),
        encoding="utf-8")
    tr = d / "t"
    tr.mkdir()
    (tr / "s-loud.jsonl").write_text(hold(SUITE, "The network was changed and not checked since.") * 11
                                     + hold(DISP, "IDLE — missing: a move on released work") * 4
                                     + hold(DISP, "Stopped: a sentence.\nTurn end (2):\n· IDLE          missing\n· EMPTY PROMISE x") * 7,
                                     encoding="utf-8")
    (tr / "s-quiet.jsonl").write_text(hold(SUITE, "x") * 10 + hold(DISP, "EMPTY PROMISE — y") * 10, encoding="utf-8")
    env = {**os.environ, "CLAUDE_PROJECT_DIR": str(sroot)}
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(tr), "--no-cache", "--root", str(sroot)],
                         capture_output=True, text=True, encoding="utf-8", env=env).stdout
    ok("Stop check suite-guard held 11 turn ends of one session (s-loud" in out,
       "a suite Stop hook that held 11 turn ends of one session is named by its script", out)
    ok("Stop check IDLE held 11 turn ends of one session (s-loud" in out,
       "a dispatcher check is counted by its label in both echo forms (single and list)", out)
    ok("EMPTY PROMISE" not in out and "s-quiet" not in out,
       "10 holds (7 + 10 in two sessions, never more than 10 in one) are no finding", out)
    # audit-audit 2026-12-14 (AA-9): a check that held 180 turn ends in 14 days, never more than 12 in one session, was
    # nearly invisible - --rates and --all name every Stop check with its total, sessions and most in one, no threshold
    for flag in ("--rates", "--all"):
        out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(tr), "--no-cache", "--root", str(sroot), flag],
                             capture_output=True, text=True, encoding="utf-8", env=env).stdout
        ok("Stop check EMPTY PROMISE | 17 turn ends held in 2 session(s), at most 10 in one" in out,
           f"{flag}: a Stop check below the per-session threshold is listed with its total, sessions and most in one", out)
        ok("Stop check suite-guard | 21 turn ends held in 2 session(s), at most 11 in one" in out,
           f"{flag}: the total counts the sessions below the threshold too", out)
    # what a hold led to: a tool call before the next hold or prompt, or only another wording
    act = json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "a", "name": "Bash", "input": {}}]}}) + "\n"
    say = json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "a \"tool_use\" in words"}]}}) + "\n"
    fed = json.dumps({"type": "user", "isMeta": True, "message": {"role": "user", "content": "Stop hook feedback: x"}}) + "\n"
    nxt = json.dumps({"type": "user", "origin": {"kind": "human"}, "message": {"role": "user", "content": "go on"}}) + "\n"
    H = hold(DISP, "IDLE — missing") + fed
    # a local slash command is a user record without an origin; the tool call after it answers the command, not the hold
    slash = json.dumps({"type": "user", "message": {"role": "user", "content": "<command-name>/status</command-name>"}}) + "\n"
    back = json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "a", "content": "x"}]}}) + "\n"
    three = d / "v"
    three.mkdir()
    (three / "s-a.jsonl").write_text(H + say + slash + act + H + back + act + H + say, encoding="utf-8")
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(three), "--no-cache", "--root", str(sroot), "--all"],
                         capture_output=True, text=True, encoding="utf-8", env=env).stdout
    ok("Stop check IDLE | 3 turn ends held in 1 session(s), at most 3 in one, 2 answered with text only" in out,
       "a hold followed by a local slash command was answered with text only, a tool result ends no answer", out)
    two = d / "u"
    two.mkdir()
    (two / "s-a.jsonl").write_text(H + say + act + H + say + nxt + act + H + H + act + H + say, encoding="utf-8")
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(two), "--no-cache", "--root", str(sroot), "--all"],
                         capture_output=True, text=True, encoding="utf-8", env=env).stdout
    ok("Stop check IDLE | 5 turn ends held in 1 session(s), at most 5 in one, 3 answered with text only" in out,
       "holds are split by what followed: two led to a tool call; a prompt, another hold and the end of the file came before "
       "one in the other three", out)

    # reviews of agent-brain 1266: what is no part of the conversation ends no answer, an odd record stops no report
    compact = json.dumps({"type": "user", "isCompactSummary": True, "message": {"role": "user", "content": "This session is being continued"}}) + "\n"
    side = json.dumps({"type": "user", "isSidechain": True, "message": {"role": "user", "content": "a sub-agent's brief"}}) + "\n"
    cut = json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user]"}]}}) + "\n"
    odd = "".join(json.dumps(r) + "\n" for r in (
        {"type": "assistant", "message": "\"user\" as a string"}, {"type": "assistant", "message": {"content": 7, "role": "user"}}, ["user"]))
    odd = odd.replace('["user"]', '["x", "user"]')
    four = d / "w"
    four.mkdir()
    (four / "s-a.jsonl").write_text(H + say + compact + act + H + side + act + H + cut + nxt + H + odd + act, encoding="utf-8")
    r = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(four), "--no-cache", "--root", str(sroot), "--all"],
                       capture_output=True, text=True, encoding="utf-8", env=env)
    ok("Stop check IDLE | 4 turn ends held in 1 session(s), at most 4 in one, 0 answered with text only" in r.stdout,
       "a compaction summary, a sub-agent's record, an interrupt and records of an odd shape are no answer with text only", r.stdout + r.stderr)
    import importlib.util
    spec = importlib.util.spec_from_file_location("gate_health", HERE / "gate-health.py")
    gh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gh)
    recs = [json.loads(x) for x in (compact, nxt, act, back, slash, hold(DISP, "x"), '{"message": {}}', '{"type": "api-request-blob"}')]
    js = subprocess.run(["node", "-e", "const t=require(process.argv[1]);process.stdout.write(JSON.stringify(JSON.parse("
                         "require('fs').readFileSync(0,'utf8')).map(t.isTranscriptRecord)))",
                         str(HERE.parent / "helpers" / "turn-kind.cjs")], input=json.dumps(recs), capture_output=True, text=True, encoding="utf-8")
    ok(js.stdout and json.loads(js.stdout) == [gh.in_conversation(x) for x in recs],
       "parity: turn-kind.cjs calls the same records conversation", js.stdout + js.stderr)
    ok(not gh.in_conversation(json.loads(side)), "a sub-agent's record is left out here, turn-kind.cjs does not look at it")

# --- audit-audit 2026-12-14 (AA-9): a marker pass was looked for in the next 8 calls only; a marker re-issue that ANOTHER
# gate held again and again fell out of that window (measured 2026-12-13: PR-OVERLAP 27 of 27 passed by its marker,
# reported 52 %). The search runs until the same intent passes or the transcript ends.
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    lines, n = [], 0
    for k in range(3):
        cmd = f"gh pr create --title late-{k} --body-file b{k}"
        lines += [use(n, cmd), res(n, True, "PreToolUse:Bash hook error: LATE GATE: overlap. Add `# LATE-OK: <why>`.")]
        n += 1
        for _ in range(9):                    # the marker re-issue, held nine times by another gate
            lines += [use(n, cmd + " # LATE-OK: read the other diff"), res(n, True, "PreToolUse:Bash hook error: OTHER GATE: not yet.")]
            n += 1
        lines += [use(n, cmd + " # LATE-OK: read the other diff"), res(n, False, "ok")]
        n += 1
    (d / "late.jsonl").write_text("".join(lines), encoding="utf-8")
    mk = d / "markers.json"
    mk.write_text(json.dumps({"gates": {"LATE GATE": {"markers": ["LATE-OK"], "rule_path": False}}}), encoding="utf-8")
    bare = d / "bare"
    bare.mkdir()
    out = subprocess.run([sys.executable, str(HERE / "gate-health.py"), "--dir", str(d), "--no-cache", "--rates", "--markers", str(mk)],
                         capture_output=True, text=True, encoding="utf-8", env={**os.environ, "CLAUDE_PROJECT_DIR": str(bare)}).stdout
    ok("LATE GATE | 3 | 3 | 100 % | no | LATE-OK 30 | 0 | 0" in out,
       "a marker re-issue held nine times by another gate, then passing, is a pass by the marker (no 8-call window)", out)
# 3. unread records (core check design P1, 2026-12-03): a block-shipped check run as record, records, no reader
import importlib.util as _u
_s = _u.spec_from_file_location("gh", str(HERE / "gate-health.py"))
gh = _u.module_from_spec(_s)
_s.loader.exec_module(gh)
with tempfile.TemporaryDirectory() as t2:
    r2 = Path(t2)
    (r2 / ".claude" / "rules").mkdir(parents=True)
    (r2 / ".claude-state").mkdir()
    tpl = r2 / "tpl.json"
    tpl.write_text(json.dumps({"checks": [{"marker": "WATCH-GATE", "mode": "block"}, {"marker": "NOTE-GATE", "mode": "record"},
                                         {"marker": "READ-GATE", "mode": "block"}]}), encoding="utf-8")
    (r2 / ".claude" / "rules" / "stop-checks.json").write_text(json.dumps({"checks": [
        {"marker": "WATCH-GATE", "mode": "record"}, {"marker": "NOTE-GATE", "mode": "record"},
        {"marker": "READ-GATE", "mode": "record", "reader": "scripts/read-gate-report.py"}]}), encoding="utf-8")
    now = time.time()
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(now - 3600))
    for m in ("watch-gate", "note-gate", "read-gate"):
        (r2 / ".claude-state" / f"{m}.jsonl").write_text(json.dumps({"at": stamp}) + "\n", encoding="utf-8")
    lines = gh.unread_records(r2, tpl, now=now)
    ok(any("WATCH-GATE holds no turn here" in l and "1 records" in l for l in lines),
       "a check the core ships as block, run here as record with records and no reader, is named", "\n".join(lines))
    ok(not any("NOTE-GATE" in l for l in lines), "control: a check the core ships as record is not named", "\n".join(lines))
    ok(not any("READ-GATE" in l for l in lines), "control: a record check with a named reader is not named", "\n".join(lines))
    (r2 / ".claude-state" / "watch-gate.jsonl").write_text(
        json.dumps({"at": time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(now - 30 * 86400))}) + "\n", encoding="utf-8")
    ok(not gh.unread_records(r2, tpl, now=now), "control: records older than the window are no finding")
    # audit-audit 2026-12-14 (AA-9): the stop dispatcher rotates a full record log to <marker>.1.jsonl (or
    # <marker>.<stamp>.jsonl); right after a rotation the current file held nothing recent and the finding went silent
    (r2 / ".claude-state" / "watch-gate.1.jsonl").write_text(json.dumps({"at": stamp}) + "\n", encoding="utf-8")
    (r2 / ".claude-state" / "watch-gate.20261201T101010.jsonl").write_text(json.dumps({"at": stamp}) + "\n", encoding="utf-8")
    lines = gh.unread_records(r2, tpl, now=now)
    ok(any("WATCH-GATE holds no turn here" in l and "2 records" in l for l in lines),
       "the rotated generations of a record log are read too", "\n".join(lines))
    (r2 / ".claude-state" / "watch-gate.1.jsonl").unlink()
    (r2 / ".claude-state" / "watch-gate.20261201T101010.jsonl").unlink()
    (r2 / ".claude-state" / "watch-gate.runs.jsonl").write_text(json.dumps({"at": stamp}) + "\n", encoding="utf-8")
    ok(not gh.unread_records(r2, tpl, now=now), "control: a blocking check's trace (<marker>.runs.jsonl) is no record")

# round-2 review of the 2026-12-06 train: a PRESENT but broken operator-lines.json was swallowed like a missing one
import contextlib as _cl
import io as _io
with tempfile.TemporaryDirectory() as td:
    rules = Path(td) / ".claude" / "rules"
    rules.mkdir(parents=True)
    buf = _io.StringIO()
    with _cl.redirect_stderr(buf):
        none = gh.operator_sentences(td)
    ok(none == [] and buf.getvalue() == "", "control: no operator-lines.json - empty, nothing said", buf.getvalue())
    (rules / "operator-lines.json").write_text('{"lines": {"A": "x",}}', encoding="utf-8")
    buf = _io.StringIO()
    with _cl.redirect_stderr(buf):
        broken = gh.operator_sentences(td)
    ok(broken == [] and "operator-lines.json" in buf.getvalue(), "a broken operator-lines.json is named on stderr",
       buf.getvalue())

# hold register: refusals of the permission layer count as holds (2026-12-10)
cls = gh.PERMISSION.search("Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Undermining Oversight]. If you")
ok(cls and cls.group(1) == "Undermining Oversight", "a classifier refusal is a hold, labelled by its reason", str(cls))
rule = gh.PERMISSION.search("Permission to use Bash with command git push --force origin x has been denied.")
ok(rule and rule.group(1) is None, "a settings-rule refusal is a hold", str(rule))
ok(gh.PERMISSION.search("Permission granted, command ran") is None, "control: a granted call is no hold", "")

# --- review of #1074: gate-health.py carries the label rules of helpers/gate-label.cjs in Python; the same refusals fed
# to both must give the same name (the drift #1074 fixed in one of them would have shown here)
PARITY = [('PreToolUse:Bash hook error: [node -r "/x/hooks/pin-guard.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/pretool-dispatcher.cjs"]: '
           'BLOCKED (instance-key-gate): this GitHub text carries no instance key.'), DISP2, DISP3, TIMEOUT, NUMBERED, DECISION,
          "Stopped: a sentence.\nTurn end (2):\n· IDLE          missing\n· EMPTY PROMISE x",
          "PreToolUse:Bash hook error: BLOCKED (content-review-gate, change level): no Fit line",
          "PreToolUse:Bash hook error: BLOCKED: file-guard refuses this path",
          "PreToolUse:Bash hook error: SHARED WORKING COPY: another session's rebase",
          'PreToolUse:Edit hook error: [node "$CLAUDE_PROJECT_DIR/core/helpers/x-gate.cjs"]: lower-case reason only',
          "PreToolUse:Bash hook error: plain words without a label",
          'PreToolUse:Bash hook error: [node -r "/x/hooks/pin-guard.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/pretool-dispatcher.cjs"]: '
          'CLAIM: /a/b lies in /a, claimed by the live session s']
import re  # noqa: E402
gate_rx = re.compile(json.loads((HERE.parent / "gate-malfunction.json").read_text(encoding="utf-8"))["gate"])
js = subprocess.run(["node", "-e", "const {gateLabel}=require(process.argv[1]);"
                     "process.stdout.write(JSON.stringify(JSON.parse(process.argv[2]).map((t)=>gateLabel(t))))",
                     str(HERE.parent / "helpers" / "gate-label.cjs"), json.dumps(PARITY)],
                    capture_output=True, text=True, encoding="utf-8")
node_labels = json.loads(js.stdout or "[]")
py_labels = [gh_mod.label_of(t, gate_rx) for t in PARITY]
ok(len(node_labels) == len(PARITY), "parity: gate-label.cjs answered for every sample", js.stderr)
for t, n, p in zip(PARITY, node_labels, py_labels):
    ok(n == p, f"parity: gate-label.cjs and gate-health.py name the same gate ({n!r})", f"node {n!r} vs python {p!r} for {t[:90]!r}")

# recorded holds of a PreToolUse gate in record mode (gate-modes.json): counted per gate, old and torn lines left out
import tempfile, time as _t  # noqa: E402
with tempfile.TemporaryDirectory() as td:
    r = Path(td)
    ok(gh_mod.recorded_holds(td) == [], "no gate-modes.json: no line")
    (r / ".claude" / "rules").mkdir(parents=True)
    (r / ".claude-state").mkdir()
    (r / ".claude" / "rules" / "gate-modes.json").write_text("{\"record\": {\"root-cause-gate.cjs\": \"test\", \"conditional-order-gate.cjs\": \"test\", \"secret-guard.cjs\": \"test\"}}", encoding="utf-8")
    at = lambda d: _t.strftime("%Y-%m-%dT%H:%M:%S.000Z", _t.gmtime(_t.time() - d * 86400))
    (r / ".claude-state" / "gate-records.jsonl").write_text(
        "".join(json.dumps({"at": at(d), "gate": g}) + "\n" for d, g in ((1, "root-cause-gate.cjs"), (2, "root-cause-gate.cjs"), (30, "root-cause-gate.cjs"), (1, "x.cjs"))) + "{torn\n",
        encoding="utf-8")
    got = gh_mod.recorded_holds(td)
    ok("root-cause-gate.cjs" in got[0] and "held 2 calls" in got[0] and "held 0 calls" in got[1], "recorded holds per gate, 14 days", got)
    # the dispatcher's own rule (review of #1156): a row not marked recordable holds as shipped, a record that is no object switches nothing
    ok(len(got) == 3 and "secret-guard.cjs" in got[2] and "holds as shipped" in got[2] and "runs as record" not in got[2],
       "a gate that cannot be switched is not reported as switched", got)
    # a decision with its day (2026-12-31): silent before it, asked from that day on
    day = lambda d: _t.strftime("%Y-%m-%d", _t.localtime(_t.time() + d * 86400))
    for d, lines in ((7, 0), (0, 1), (-7, 1)):
        (r / ".claude" / "rules" / "gate-modes.json").write_text(json.dumps({"record": {"root-cause-gate.cjs": f"confirmed {day(-20)}. Until {day(d)}, then decide"}}), encoding="utf-8")
        got = gh_mod.recorded_holds(td)
        ok(len(got) == lines, f"record mode decided until day {d:+d}: {lines} line(s)", got)
    for bad_record in ('["root-cause-gate.cjs"]', '"root-cause-gate.cjs"'):
        (r / ".claude" / "rules" / "gate-modes.json").write_text('{"record": %s}' % bad_record, encoding="utf-8")
        try:
            got = gh_mod.recorded_holds(td)
        except AttributeError as e:
            got = [f"crashed: {e}"]
        ok(len(got) == 1 and "every gate holds as shipped" in got[0], f"record is no object ({bad_record[0]}): named, no crash", got)

print("gate-health-test: all checks passed" if not fails else f"gate-health-test: {fails} FAILURE(S)")
sys.exit(1 if fails else 0)
