#!/usr/bin/env python3
"""covers: device-status

Both directions. The silent cases carry the weight: an unchanged report must not commit (the device file would
otherwise churn every session), and --brief must say nothing when every device is on its pin (a line every start
is a line nobody reads). Invented devices only; a temp git repo stands in for the shared memory.

Run: scripts/device-status-test.py    Exit 0 = all green.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo
SCRIPT = ROOT / "scripts" / "device-status.py"
fails = 0
GIT_ENV = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}


def check(cond: bool, msg: str) -> None:
    global fails
    print(("  ok    " if cond else "  FAIL  ") + msg)
    if not cond:
        fails += 1


def git(*a: str, cwd: Path) -> str:
    return subprocess.run(["git", *a], cwd=cwd, capture_output=True, text=True,
                          env={**os.environ, **GIT_ENV}).stdout.strip()


def write(p: Path, data) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(data if isinstance(data, str) else json.dumps(data), encoding="utf-8")


tmp = Path(tempfile.mkdtemp(prefix="device-status-"))
try:
    # shared memory: bare remote + clone, parties.json with one person on two devices (one os unknown) + one more
    bare = tmp / "remote.git"
    subprocess.run(["git", "init", "-q", "--bare", str(bare)], check=True)
    shared = tmp / "shared"
    subprocess.run(["git", "clone", "-q", str(bare), str(shared)], check=True, capture_output=True)
    write(shared / "parties.json", {"people": {
        "alpha": {"github": "alpha-gh", "devices": {"alpha-mac": {"os": "macos"}, "alpha-box": {"os": None}}},
        "beta": {"github": "beta-gh", "devices": {"beta-win": {"os": "windows"}}}}})
    git("add", "-A", cwd=shared); git("commit", "-q", "-m", "init", cwd=shared); git("push", "-q", cwd=shared)

    # brain with a core/ checkout on a tag, plugin config with an enabled channel, its install record and its pin
    brain = tmp / "brain"
    core = brain / "core"
    core.mkdir(parents=True)
    git("init", "-q", cwd=core)
    write(core / "f.txt", "x")
    git("add", "-A", cwd=core); git("commit", "-q", "-m", "c", cwd=core); git("tag", "v1.0.0", cwd=core)
    git("remote", "add", "origin", "https://example.invalid/o/r.git", cwd=core)  # the core's repo = the core plugin's repo
    write(brain / ".claude" / "settings.json", {"enabledPlugins": {"brain-core@mkt": True, "other@mkt": False}})
    # the suite plugin is enabled only in the LOCAL layer (a beta channel on one machine)
    write(brain / ".claude" / "settings.local.json", {"enabledPlugins": {"a-plugin@mkt": True}})
    write(brain / "config" / "ecosystem.json", {"repos": {
        "a-suite": {"kind": "suite", "version": "v0.2.0", "commit": "abcdef1234567890", "path": "/secret/place"},
        "b-suite": {"kind": "suite", "version": "v0.9.0", "commit": "fedcba0987654321"},
        "own-project": {"kind": "project", "commit": "1234567"}}})
    write(brain / ".claude" / "rules" / "collab-watch.json", {"repo_watches": []})  # a filled-in standing watch
    cfg = tmp / "cfg"

    def channel(installed: str, pin: str) -> None:
        write(cfg / "plugins" / "installed_plugins.json",
              {"plugins": {"brain-core@mkt": [{"scope": "user", "version": installed, "installPath": str(tmp)}],
                           "a-plugin@mkt": [{"scope": "local", "version": "0.3.0", "installPath": str(tmp)}]}})
        write(cfg / "plugins" / "marketplaces" / "mkt" / ".claude-plugin" / "marketplace.json",
              {"plugins": [{"name": "brain-core", "source": {"source": "github", "repo": "o/r", "ref": pin}},
                           {"name": "a-plugin", "source": {"source": "github", "repo": "o/a-suite", "ref": "v0.3.0"}}]})

    env = {**os.environ, **GIT_ENV, "SHARED_MEMORY_REPO": str(shared), "SHARED_MEMORY_SELF": "alpha-mac,alpha",
           "CLAUDE_PROJECT_DIR": str(brain), "CLAUDE_CONFIG_DIR": str(cfg), "DEVICE_STATUS_CORE": str(core)}

    def ds(*a: str):
        p = subprocess.run([sys.executable, str(SCRIPT), *a], capture_output=True, text=True, env=env)
        return p.returncode, (p.stdout + p.stderr).strip()

    def commits() -> int:
        return int(git("rev-list", "--count", "HEAD", cwd=shared) or 0)

    # one shared-memory entry of this device today (its last post), one of another device later in the year
    today = __import__("datetime").date.today().isoformat()
    write(shared / "topic" / "note.md", f"---\nname: note\nmetadata:\n  von: alpha-mac\n  date: {today}\n---\nx\n")
    write(shared / "topic" / "other.md", "---\nname: other\nmetadata:\n  von: beta-win\n  date: 2999-01-01\n---\nx\n")
    write(shared / "topic" / "LOG.md", "---\nvon: alpha-mac\ndate: 2999-01-01\n---\n")  # generated file, never counted
    git("add", "-A", cwd=shared); git("commit", "-q", "-m", "entries", cwd=shared); git("push", "-q", cwd=shared)

    print("report")
    channel("1.0.0", "v1.0.0")
    n0 = commits()
    rc, out = ds("report")
    devfile = shared / "devices" / "alpha-mac.json"
    check(rc == 0 and devfile.is_file() and commits() == n0 + 1, "first report writes and commits devices/alpha-mac.json")
    doc = json.loads(devfile.read_text(encoding="utf-8"))
    core_rec = next((p for p in doc["plugins"] if p["plugin"] == "brain-core@mkt"), {})
    check(doc["core"]["tag"] == "v1.0.0" and core_rec.get("pin") == "v1.0.0", "report carries core tag and pin")
    check("a-suite" in doc["suites"] and "own-project" not in doc["suites"], "suites recorded, own projects left out")
    check(doc["suites"]["a-suite"]["version"] == "v0.3.0" and doc["suites"]["a-suite"]["source"] == "plugin a-plugin@mkt",
          "a suite with an enabled plugin (settings.local.json layer) reports the plugin's installed version, not the record's")
    check(doc["suites"]["b-suite"]["version"] == "v0.9.0" and doc["suites"]["b-suite"]["source"] == "record",
          "NEGATIVE: a suite without a plugin keeps the record's version, marked as record")
    check("r" not in doc["suites"], "NEGATIVE: the core's own plugin is not listed as a suite")
    check(doc.get("watch", {}).get("standing") == "on", "a filled-in collab-watch.json reports the standing watch as on")
    check(doc.get("activity", {}).get("last_post") == today,
          "last_post = the newest entry with this device's von:, another device's and a LOG.md are not counted")
    check(str(tmp) not in devfile.read_text(encoding="utf-8") and "/secret" not in devfile.read_text(encoding="utf-8"),
          "no path in the device file")
    check(isinstance(doc.get("decisions"), dict) and "questions" in doc["decisions"],
          "the report carries this brain's decision numbers (decision-review --numbers, 7 days)")
    check(git("rev-list", "--count", "HEAD", cwd=bare) == str(commits()), "report pushed")
    rc, out = ds("report")
    check(rc == 0 and commits() == n0 + 1 and "unchanged" in out, "NEGATIVE: unchanged state does not commit again")
    git("reset", "-q", "--soft", "HEAD~1", cwd=shared)   # the card is written and staged, its commit never came
    rc, out = ds("report")
    check(rc == 0 and commits() == n0 + 1 and not git("status", "--porcelain", cwd=shared), "a card left without its commit is committed by the next report")
    rc, out = ds("report", "--dry-run")
    check(commits() == n0 + 1, "NEGATIVE: --dry-run writes nothing")
    # somebody else's entry arrived meanwhile, and the checkout's pre-commit hook refuses a commit while it is behind
    other = tmp / "other"
    git("clone", "-q", str(bare), str(other), cwd=tmp)
    git("commit", "-q", "--allow-empty", "-m", "a post of another party", cwd=other)
    git("push", "-q", cwd=other)
    hook = shared / ".git" / "hooks" / "pre-commit"
    write(hook, '#!/bin/sh\ngit fetch -q\ntest "$(git rev-list --count HEAD..@{u})" = 0\n')
    hook.chmod(0o755)
    channel("1.0.1", "v1.0.1")
    rc, out = ds("report")
    check("reported" in out and "WARN" not in out and not git("status", "--porcelain", cwd=shared)
          and git("rev-list", "--count", "HEAD", cwd=bare) == str(n0 + 3), "a report in a checkout that is behind pulls first, then commits and pushes")
    hook.unlink()
    channel("1.0.0", "v1.0.0")
    ds("report")
    n0 = commits() - 1
    # a brain whose core/ is a copied folder, not a checkout of its own (a fixture brain run with the real
    # session env), has nothing to measure and must not overwrite the device file — two shapes: no repo
    # at all, and a folder inside some other repo
    before = devfile.read_text(encoding="utf-8")
    for fake in (tmp / "fakebrain", shared / "fakebrain"):
        write(fake / "core" / "x.txt", "x")
        p = subprocess.run([sys.executable, str(SCRIPT), "report"], capture_output=True, text=True,
                           env={**env, "CLAUDE_PROJECT_DIR": str(fake)})
        check(p.returncode == 0 and "not a git checkout" in p.stdout and commits() == n0 + 1
              and devfile.read_text(encoding="utf-8") == before,
              f"NEGATIVE: core/ without its own checkout ({fake.parent.name}) reports nothing, writes nothing")
    env.pop("SHARED_MEMORY_SELF")
    write(brain / ".claude" / "settings.json", {"enabledPlugins": {"brain-core@mkt": True, "other@mkt": False},
                                               "env": {"SHARED_MEMORY_SELF": "alpha-mac,alpha"}})
    rc, out = ds("report", "--dry-run")
    check("alpha-mac" in out and "not reported" not in out,
          "device id read from the brain's settings env when the env var is unset")
    settings = brain / ".claude" / "settings.json"
    settings.write_bytes(b"\xef\xbb\xbf" + settings.read_bytes())
    rc, out = ds("report", "--dry-run")
    check("alpha-mac" in out and "not reported" not in out, "... with a byte order mark too")

    print("brief")
    write(shared / "devices" / "alpha-box.json", {**doc, "device": "alpha-box"})
    write(shared / "devices" / "beta-win.json", {**doc, "device": "beta-win"})
    rc, out = ds("table", "--brief")
    check(rc == 0 and out == "", "NEGATIVE: every device on its pin -> --brief prints nothing")
    (shared / "devices" / "beta-win.json").unlink()
    rc, out = ds("--brief")
    check("never reported: beta-win" in out, "a device in parties.json without a report is named")
    # the standing watch of the OTHER devices: not set up / off without a reason are named, off with one is not
    write(shared / "devices" / "beta-win.json", {**doc, "device": "beta-win", "watch": {"standing": "not set up"}})
    write(shared / "devices" / "alpha-box.json", {**doc, "device": "alpha-box", "watch": {"standing": "off: bench only"}})
    rc, out = ds("--brief")
    check("standing watch not set up" in out and "beta-win" in out, "a device without a standing watch is named")
    check("alpha-box" not in out, "NEGATIVE: a watch declared off with a reason is not a problem")
    # a device that ran a session (its report) but posted nothing for a week, or never, is named
    write(shared / "devices" / "beta-win.json", {**doc, "device": "beta-win", "reported": "2026-10-23",
                                                 "activity": {"last_post": "2026-10-16"}})
    write(shared / "devices" / "alpha-box.json", {**doc, "device": "alpha-box", "activity": {"last_post": ""}})
    rc, out = ds("--brief")
    check("beta-win" in out and "no shared-memory entry since 2026-10-16" in out, "seven silent days are named")
    check("alpha-box" in out and "no shared-memory entry ever" in out, "a device that never posted is named")
    write(shared / "devices" / "beta-win.json", {**doc, "device": "beta-win", "reported": "2026-10-23",
                                                 "activity": {"last_post": "2026-10-20"}})
    write(shared / "devices" / "alpha-box.json", {k: v for k, v in doc.items() if k != "activity"} | {"device": "alpha-box"})
    rc, out = ds("--brief")
    check("shared-memory entry" not in out,
          "NEGATIVE: a post three days before the report, and an old report without the block, are not named")
    write(shared / "devices" / "alpha-box.json", {**doc, "device": "alpha-box"})
    write(shared / "devices" / "beta-win.json", {**doc, "device": "beta-win"})
    # this device's own states, read from its collab-watch.json
    rules = brain / ".claude" / "rules" / "collab-watch.json"
    for content, want in (({"_comment": ["<placeholder>"], "repo_watches": []}, "on"),
                          ({"repo_watches": [{"repos": ["<owner>/<repo>"]}]}, "template"),
                          ({"standing_watch": "off: no collaborators"}, "off: no collaborators"),
                          ({"standing_watch": "off"}, "off (no reason)")):
        write(rules, content)
        rc, out = ds("report", "--dry-run")
        # "on" equals the state already reported, so the report says "unchanged" instead of printing it
        check(f'"standing": "{want}"' in out or (want == "on" and "unchanged" in out),
              f"collab-watch.json {json.dumps(content)[:50]} -> standing {want}")
    rules.unlink()
    rc, out = ds("report", "--dry-run")
    check('"standing": "not set up"' in out, "no collab-watch.json -> standing not set up")
    write(rules, {"repo_watches": []})
    channel("1.1.0", "v1.1.0")
    ds("report")
    rc, out = ds("--brief")
    check("alpha-mac" in out and "pin v1.1.0" in out, "core behind the pin is flagged")
    check("vs plugin 1.1.0" in out, "core vs plugin mismatch on the same device is flagged")
    write(core / "f.txt", "edited")
    ds("report")
    rc, out = ds("--brief")
    check("local edits" in out, "local edits in core/ are flagged")

    print("same tag, other commit")
    # Measured 2026-10-18 after the history cut: "v1.0.0" from the old history and from the new one
    # read the same in the table. A device whose tag names a different commit than this core's tag
    # is named; one whose commit matches is not (NEGATIVE CONTROL: alpha-mac, reported above).
    write(shared / "devices" / "gamma-win.json",
          {"device": "gamma-win", "core": {"tag": "v1.0.0", "commit": "deadbeef0000", "local_edits": False},
           "plugins": [], "suites": {}, "reported": "2026-10-18"})
    rc, out = ds("--brief")
    check("gamma-win: core v1.0.0 is commit deadbee" in out and "old history" in out,
          "a tag that names another commit is named as old history or a local build")
    check("alpha-mac: core v1.0.0 is commit" not in out, "NEGATIVE: a device on this core's commit is not named")
    (shared / "devices" / "gamma-win.json").unlink()

    print("filters")
    rc, out = ds("--person", "alpha")
    check(rc == 0 and "alpha-mac" in out and "alpha-box" in out and "beta-win" not in out,
          "--person lists every device of that person, only those")
    rc, out = ds("--os", "macos")
    check("alpha-mac" in out and "alpha-box" not in out, "NEGATIVE: --os excludes a device whose os is unknown")
    rc, out = ds("--person", "gamma")
    check(rc != 0 and "unknown person" in out and "alpha" in out and "beta" in out,
          "unknown person errors and lists the known ones")
    rc, out = ds("--device", "nope")
    check(rc != 0 and "unknown device" in out, "unknown device errors")
    rc, out = ds("--device", "alpha-mac")
    check("suite  a-suite: v0.3.0" in out and "plugin brain-core@mkt" in out, "--device shows plugins and suites")
    check("suite  b-suite: v0.9.0" in out and "from the record, not measured" in out,
          "--device marks a suite version that comes from the record")
    rc, out = ds("--person", "alpha", "--os", "windows")
    check(rc == 0 and "alpha-mac" not in out, "filters combine")

    print("trailer: the writing brain's core, never the shared-memory repo's")
    # Measured 2026-10-28: the commit hook runs inside the shared-memory repo, whose `core/` is a
    # topic folder; the trailer described THAT repo and stamped its parent commit as the core.
    write(shared / "core" / "LOG.md", "# Log\n")
    git("add", "-A", cwd=shared); git("commit", "-q", "-m", "core topic", cwd=shared)
    shared_head = git("rev-parse", "--short=7", "HEAD", cwd=shared)
    tenv = {k: v for k, v in env.items() if k != "CLAUDE_PROJECT_DIR"}

    def trailer(**over: str) -> str:
        p = subprocess.run([sys.executable, str(SCRIPT), "trailer"], capture_output=True, text=True,
                           cwd=shared, env={**tenv, **over})
        return p.stdout + p.stderr

    out = trailer()
    check("core=v1.0.0@" in out and shared_head not in out,
          f"cwd in the shared-memory repo, no project dir: the core the script belongs to ({out.strip()[:90]})")
    out = trailer(CLAUDE_PROJECT_DIR=str(brain), DEVICE_STATUS_CORE=str(tmp / "nowhere"))
    check("core=v1.0.0@" in out, "the project dir's core/ checkout is read first")
    out = trailer(DEVICE_STATUS_CORE=str(tmp / "nowhere"))
    check("core=unknown" in out and shared_head not in out,
          f"NEGATIVE: no brain core found -> core=unknown, never a foreign hash ({out.strip()[:90]})")

    print("entries by device and core version")
    for stem, von, ver in (("e-old", "alpha-mac", "v1.0.0"), ("e-new", "alpha-mac", "v1.2.0-3-gabc1234"),
                           ("e-other", "beta-win", "v1.3.0"), ("e-none", "alpha-mac", "")):
        write(shared / "topic" / f"{stem}.md", f"---\nname: {stem}\nmetadata:\n  von: {von}\n  date: 2026-10-29\n"
              + (f"  os: macos\n  core: {ver}\n" if ver else "") + "---\nx\n")
    rc, out = ds("entries", "--device", "alpha-mac", "--since-core", "v1.1.0")
    check(rc == 0 and "topic/e-new.md" in out and "v1.2.0-3-gabc1234" in out,
          "entries --device --since-core lists that device's entries at or after the version")
    check("e-old" not in out and "e-other" not in out and "topic/e-none.md" not in out,
          "NEGATIVE: an older core, another device and an entry without core are not listed")
    check("without core" in out, "entries without a core field are counted, not silently dropped")
    rc, out = ds("entries", "--device", "alpha-mac")
    check("topic/e-old.md" in out and "topic/e-new.md" in out and "topic/e-none.md" in out and "e-other" not in out,
          "without --since-core every entry of the device is listed")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print(f"device-status-test: {'all passed' if not fails else str(fails) + ' FAILED'}")
sys.exit(1 if fails else 0)
