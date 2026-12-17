#!/usr/bin/env python3
"""Fixture for check-catalog.py: the catalog is read from the files that wire the checks, on the real core and on a
small fake core (a new hook appears, a file without a header says so, a non-check skill stays out)."""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
TOOL = os.path.join(HERE, "check-catalog.py")
fails = 0


def check(label, cond):
    global fails
    print(("  OK   " if cond else "  FAIL ") + label)
    fails += 0 if cond else 1


def run(root, *extra):
    p = subprocess.run([sys.executable, TOOL, "--root", root, *extra], capture_output=True, text=True, encoding="utf-8")
    return p.returncode, p.stdout


rc, out = run(ROOT)
check("real core: exit 0", rc == 0)
for title in ("## Every tool call", "## Every turn end", "## Every commit and push", "## Session start", "## On the operator's OK", "## Self-tests"):
    check(f"real core: section {title[3:]}", title in out)
check("real core: a wired gate is listed with its trigger", "`helpers/merge-request-gate.cjs` | PreToolUse" in out)
check("real core: a stop-check row is listed with its mode", "CLASS-GATE (helpers/class-gate.cjs)` | block" in out)
check("real core: the audit-audit skill is a deep check", "`skill audit-audit`" in out)
check("real core: this fixture is a self-test", "`check-catalog-test.py`" in out)
# Windows review of #479
check("real core: a pre-commit check is listed", "`scripts/leak-scan.py` | git pre-commit" in out)
check("real core: a CI lint step is listed", "CI step: english-only ratchet" in out)
check("real core: memory-dream is a deep check", "`skill memory-dream`" in out)
check("real core: code-audit is no deep check", "`skill code-audit`" not in out)
check("real core: verification-before-completion is no deep check", "skill verification-before-completion" not in out)
check("real core: a gate named only in a bootup comment is no session-start section", "`helpers/open-items-gate.cjs` | section of session-bootup.sh" not in out)
check("real core: checks and self-tests are counted apart", "self-tests that test them" in out)

with tempfile.TemporaryDirectory() as t:
    for d in ("hooks", "helpers", "helpers/git-hooks", "rules", ".github/workflows", "scripts", "workflows", "skills/fake-audit", "skills/fake-writer", "templates/rules-instance"):
        os.makedirs(os.path.join(t, d))
    json.dump({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/core/helpers/new-gate.cjs"'}]}]}},
              open(os.path.join(t, "hooks", "hooks.json"), "w", encoding="utf-8"))
    open(os.path.join(t, "helpers", "new-gate.cjs"), "w", encoding="utf-8").write("#!/usr/bin/env node\n/**\n * PreToolUse Hook (Bash): holds a fake call. More text.\n */\n")
    open(os.path.join(t, "helpers", "bare.cjs"), "w", encoding="utf-8").write("#!/usr/bin/env node\nconst x = 1;\n")
    open(os.path.join(t, "helpers", "session-bootup.sh"), "w", encoding="utf-8").write("#!/usr/bin/env bash\nnode core/helpers/bare.cjs\n# see helpers/commented.cjs\necho \"run scripts/advice.sh\"\n")
    open(os.path.join(t, "helpers", "git-hooks", "pre-push"), "w", encoding="utf-8").write('#!/bin/sh\n# scripts/not-run.py\npython3 "$root/scripts/push-check.py"\n')
    open(os.path.join(t, "scripts", "push-check.py"), "w", encoding="utf-8").write('"""Checks a push."""\n')
    open(os.path.join(t, ".github", "workflows", "ci.yml"), "w", encoding="utf-8").write("jobs:\n  lint:\n    steps:\n      - name: fake lint\n        run: true\n")
    open(os.path.join(t, "rules", "intelligence.md"), "w", encoding="utf-8").write("(3) **deep check** — only on a reason: `fake-audit`. The AI tells.\n")
    json.dump({"checks": [{"marker": "FAKE-GATE", "cmd": "core/helpers/new-gate.cjs", "mode": "record", "required": True}]},
              open(os.path.join(t, "templates", "rules-instance", "stop-checks.json"), "w", encoding="utf-8"))
    open(os.path.join(t, "workflows", "fake-scan.js"), "w", encoding="utf-8").write("export const meta = {\n  name: 'fake-scan',\n  description: 'Fake scan of nothing',\n}\n")
    open(os.path.join(t, "skills", "fake-audit", "SKILL.md"), "w", encoding="utf-8").write("---\nname: fake-audit\ndescription: Audit of fakes. Use rarely.\n---\n")
    open(os.path.join(t, "skills", "fake-writer", "SKILL.md"), "w", encoding="utf-8").write("---\nname: fake-writer\ndescription: Writes letters.\n---\n")
    open(os.path.join(t, "scripts", "test-fake.sh"), "w", encoding="utf-8").write("#!/usr/bin/env bash\n")
    rc, out = run(t)
    check("fake core: exit 0", rc == 0)
    check("fake core: the new hook is listed, its prefix cut", "`helpers/new-gate.cjs` | PreToolUse `Bash` | holds a fake call. |" in out)
    check("fake core: a file without a header says so", "`helpers/bare.cjs` | section of session-bootup.sh | (no header) |" in out)
    check("fake core: a template stop row with mode and required", "FAKE-GATE (helpers/new-gate.cjs)` | record, required" in out)
    check("fake core: the workflow is a deep check", "`workflow fake-scan` | Workflow tool | Fake scan of nothing |" in out)
    check("fake core: an audit skill is a deep check", "`skill fake-audit`" in out)
    check("fake core: a non-check skill stays out", "fake-writer" not in out)
    check("fake core: a pre-push script is listed", "`scripts/push-check.py` | git pre-push | Checks a push." in out)
    check("fake core: a commented script in a git hook is no row", "| `scripts/not-run.py` |" not in out)
    check("fake core: a CI step is listed", "CI step: fake lint" in out)
    check("fake core: bootup comments and advice texts are no sections", "commented.cjs" not in out and "advice.sh" not in out)
    check("fake core: the self-test is counted", "## Self-tests (1)" in out and "`test-fake.sh`" in out)
    # audit of the checks 2026-11-30: a check only ANOTHER check runs was in no level (43 on the real core), and a
    # brain's own script the pre-commit hook runs where it exists read as "(missing file)"
    w = lambda rel, text: open(os.path.join(t, rel), "w", encoding="utf-8", newline="\n").write(text)
    w("scripts/stage-part.py", '"""Counts the stage."""\n')
    w("scripts/stage.py", '"""Runs the stage."""\nimport subprocess\nsubprocess.run(["python3", "scripts/stage-part.py"])\nimport stage_lib\n')
    w("scripts/stage_lib.py", '"""Reads for the stage."""\n')
    w("scripts/lonely.py", '"""Nobody runs this."""\n')
    os.makedirs(t + "/docs", exist_ok=True)   # OS-1: no new os.path.join site
    w("scripts/listed-only.py", '"""Only a register lists it."""\n')
    w("docs/register.md", "known: scripts/listed-only.py=1\n")
    w("scripts/by-hand.py", '#!/usr/bin/env python3\n# Trigger: by hand, after a merge round\n"""Started by a person."""\n')
    w("scripts/test-lonely.sh", "#!/usr/bin/env bash\npython3 scripts/lonely.py\n")
    w("scripts/my-lonely.py-notes.sh", "#!/usr/bin/env bash\n# about my-lonely.py only\n")
    w("skills/fake-audit/SKILL.md", "---\nname: fake-audit\ndescription: Audit of fakes. Use rarely.\n---\nRun `python3 scripts/stage.py`.\n")
    w("helpers/git-hooks/pre-commit", '#!/bin/sh\n# The commit hook.\n[ -f "$root/scripts/brain-only.py" ] && python3 "$root/scripts/brain-only.py"\npython3 "$core/scripts/gone.py"\n')
    rc, out = run(t)
    called = out.split("## Run by another check", 1)[-1].split("## Self-tests", 1)[0]
    check("fake core: a script only another script runs is listed with its caller",
          "| `scripts/stage-part.py` | named by scripts/stage.py | Counts the stage. |" in called)
    check("fake core: a script only a skill names is listed with the skill",
          "| `scripts/stage.py` | named by skills/fake-audit/SKILL.md | Runs the stage. |" in called)
    check("fake core: a module is named by its import", "| `scripts/stage_lib.py` | named by scripts/stage.py |" in called)
    check("fake core: a script only its own suite runs has no caller - a test triggers nothing",
          "| `scripts/lonely.py` | nothing in the core names it | Nobody runs this. |" in called)
    check("fake core: a tool that declares its trigger in its head is listed with it, not as unnamed (AA-32)",
          "| `scripts/by-hand.py` | declared: by hand, after a merge round | Started by a person. |" in called)
    check("fake core: a script only a doc or register names is said as mentioned, not run (Windows review of #733)",
          "| `scripts/listed-only.py` | only mentioned in docs/register.md - nothing runs it |" in called)
    check("fake core: a file wired above is not listed a second time", "new-gate.cjs" not in called and "push-check.py" not in called)
    check("fake core: the git hook itself is a row", "| `helpers/git-hooks/pre-commit` | git hook" in out)
    check("fake core: a $root script the core does not ship is the committing repo's file, not a missing one",
          "| `scripts/brain-only.py` | git pre-commit | (a file of the repo that commits" in out)
    check("fake core: a $core script that is gone IS a missing file", "| `scripts/gone.py` | git pre-commit | (missing file) |" in out)
    check("fake core: the opening line counts the called files apart", "more scripts and helpers that another check" in out)
    # audit-audit 2026-12-14 AA-25: --by-level sorts by the manifest's levels (shape, record, hold)
    w("helpers/new-gate.cjs", "#!/usr/bin/env node\n/**\n * PreToolUse Hook (Bash): holds a fake call. More text.\n */\nprocess.exit(2);\n")
    rc, out = run(t, "--by-level")
    part = lambda head: out.split(head, 1)[-1].split("\n## ", 1)[0] if head in out else ""
    shape, record, hold = part("## Shape the path"), part("## Record"), part("## Hold")
    check("--by-level: exit 0, three sections in manifest order",
          rc == 0 and 0 < out.find("## Shape the path") < out.find("## Record") < out.find("## Hold"))
    check("--by-level: a tool hook with a blocking exit is a hold", "`helpers/new-gate.cjs` | Every tool call" in hold)
    check("--by-level: a stop row in record mode is a record", "FAKE-GATE (helpers/new-gate.cjs)` | Every turn end | record" in record)
    check("--by-level: a push check is a hold", "`scripts/push-check.py` | Every commit and push" in hold)
    check("--by-level: a session-start section is a record", "`helpers/bare.cjs` | Session start" in record)
    check("--by-level: a workflow and a called script shape the path", "`workflow fake-scan`" in shape and "`scripts/stage.py`" in shape)
    check("--by-level: self-tests are left out", "test-fake.sh" not in out)
    # review of #1079: the core's gates block with `return 2;` from a function and hand it to the exit; a bare
    # `return 2` for a CLI usage error is no hold; a row wired fail-closed is a hold by its wiring
    hook = lambda f, **kw: {"type": "command", "command": f'node "$CLAUDE_PROJECT_DIR/core/helpers/{f}"', **kw}
    w("hooks/hooks.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
        hook("new-gate.cjs"), hook("rc-gate.cjs"), hook("hook-exit-gate.cjs"), hook("exitcode-gate.cjs"),
        hook("cli-usage.cjs"), hook("lib-gate.cjs", onFailure="block")]}]}}))
    hdr = "#!/usr/bin/env node\n/**\n * PreToolUse Hook (Bash): a fake.\n */\n"
    w("helpers/rc-gate.cjs", hdr + "function main() {\n  return 2;\n}\nconst rc = main();\nif (rc) {\n    process.exit(rc);\n}\n")
    w("helpers/hook-exit-gate.cjs", hdr + "function main() { return 2; }\nconst rc = main();\nhookExit(rc);\n")
    w("helpers/exitcode-gate.cjs", hdr + "const block = (m) => { console.error(m); return 2; };\nconst rc = block('x');\nprocess.exitCode = rc;\n")
    w("helpers/cli-usage.cjs", hdr + "function cli() {\n  console.error('usage');\n  return 2;\n}\nif (hook) process.exitCode = 0;\nelse process.exitCode = cli(argv);\n")
    w("helpers/lib-gate.cjs", hdr + "require('./lib').run();\n")
    rc, out = run(t, "--by-level")
    record, hold = part("## Record"), part("## Hold")
    check("--by-level: `return 2;` handed to process.exit(rc) is a hold", "`helpers/rc-gate.cjs` | Every tool call" in hold)
    check("--by-level: `return 2;` handed to hookExit(rc) is a hold", "`helpers/hook-exit-gate.cjs` | Every tool call" in hold)
    check("--by-level: `return 2;` handed to process.exitCode = rc is a hold", "`helpers/exitcode-gate.cjs` | Every tool call" in hold)
    check("--by-level: a bare `return 2` for a CLI usage error stays a record", "`helpers/cli-usage.cjs` | Every tool call" in record)
    check("--by-level: a row wired onFailure block is a hold by its wiring", "`helpers/lib-gate.cjs` | Every tool call" in hold)
    # review of #1079 (non-blocking): a literal `process.exitCode = 2` blocks; a PostToolUse hook cannot refuse the
    # call that already ran, so its row is a record whatever the file or its PreToolUse wiring says
    w("hooks/hooks.json", json.dumps({"hooks": {
        "PreToolUse": [{"matcher": "Bash", "hooks": [hook("literal-exitcode.cjs"), hook("both.cjs", onFailure="block")]}],
        "PostToolUse": [{"matcher": "Bash", "hooks": [hook("post-gate.cjs"), hook("both.cjs")]}]}}))
    w("helpers/literal-exitcode.cjs", hdr + "if (bad) { console.error('no'); process.exitCode = 2; }\n")
    w("helpers/post-gate.cjs", hdr + "process.exit(2);\n")
    w("helpers/both.cjs", hdr + "require('./lib').run();\n")
    rc, out = run(t, "--by-level")
    record, hold = part("## Record"), part("## Hold")
    check("--by-level: a literal `process.exitCode = 2` is a hold", "`helpers/literal-exitcode.cjs` | Every tool call" in hold)
    check("--by-level: a PostToolUse hook with a blocking exit is a record", "`helpers/post-gate.cjs` | Every tool call" in record)
    check("--by-level: a script wired fail-closed in PreToolUse is a hold there and a record in PostToolUse",
          "`helpers/both.cjs` | Every tool call | PreToolUse" in hold and "`helpers/both.cjs` | Every tool call | PostToolUse" in record)

rc, out = run(ROOT, "--by-level")
part = lambda head: out.split(head, 1)[-1].split("\n## ", 1)[0] if head in out else ""
record, hold = part("## Record"), part("## Hold")
for g in ("public-text-guard", "instance-key-gate", "pr-close-gate", "review-claim-gate",
          "check-request-gate", "merge-request-gate", "content-review-gate", "release-freeze-gate"):
    check(f"real core --by-level: {g} is a hold", f"`helpers/{g}.cjs` | Every tool call" in hold)
for g in ("junk-cleaner", "session-areas", "notify", "plan-label-gate"):
    check(f"real core --by-level: {g} stays a record", f"`helpers/{g}.cjs` | Every tool call" in record)
for g in ("decision-register", "mode-owed", "live-watchdog"):
    check(f"real core --by-level: PostToolUse {g} is a record", f"`helpers/{g}.cjs` | Every tool call | PostToolUse" in record
          and f"`helpers/{g}.cjs` | Every tool call | PostToolUse" not in hold)

print("check-catalog-test: " + ("all checks passed" if not fails else f"{fails} FAILED"))
sys.exit(1 if fails else 0)
