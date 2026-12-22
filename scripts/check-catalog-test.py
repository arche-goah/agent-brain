#!/usr/bin/env python3
"""Fixture for check-catalog.py: the catalog is read from the files that wire the checks, on the real core and on a
small fake core (a new hook appears, a file without a header says so, a non-check skill stays out)."""
import json
import os
import re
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
          "| `scripts/by-hand.py` | no caller in the core - its own head says: by hand, after a merge round | Started by a person. |" in called)
    check("fake core: a script only a doc or register names is said as mentioned, not run (Windows review of #733)",
          "| `scripts/listed-only.py` | only mentioned in docs/register.md - nothing runs it |" in called)
    check("fake core: a file wired above is not listed a second time", "new-gate.cjs" not in called and "push-check.py" not in called)
    check("fake core: the git hook itself is a row", "| `helpers/git-hooks/pre-commit` | git hook" in out)
    check("fake core: a $root script the core does not ship is the committing repo's file, not a missing one",
          "| `scripts/brain-only.py` | git pre-commit | (a file of the repo that commits" in out)
    check("fake core: a $core script that is gone IS a missing file", "| `scripts/gone.py` | git pre-commit | (missing file) |" in out)
    check("fake core: the opening line counts the scripts without a caller (AA-28)", re.search(r"\b(\d+) of them have no caller in the core", out).group(1) == str(sum(m in ln for ln in called.splitlines() for m in ("| no caller in", "| only mentioned", "| nothing in the core"))) != "0")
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

# --norm-map (shared memory 2026-12-19, norm map as an extension of coherence-scan): rules, mechanisms and rule data
# joined; the red case is a brain's own Agent gate refusing a model class the core's pr-risk.json floor admits
def norm(core, brain, *extra):
    env = dict(os.environ, CLAUDE_CONFIG_DIR=os.path.join(brain, "no-user-config"))   # no user settings leak in
    p = subprocess.run([sys.executable, TOOL, "--norm-map", "--root", core, "--brain", brain, *extra],
                       capture_output=True, text=True, encoding="utf-8", env=env)
    return p.returncode, p.stdout


with tempfile.TemporaryDirectory() as t:
    core, brain = os.path.join(t, "core"), os.path.join(t, "brain")
    w = lambda rel, text: (os.makedirs(os.path.dirname(os.path.join(t, rel)), exist_ok=True),
                           open(os.path.join(t, rel), "w", encoding="utf-8", newline="\n").write(text))
    hook = lambda f, **kw: {"type": "command", "command": f'node "$CLAUDE_PROJECT_DIR/core/helpers/{f}"', **kw}
    w("core/hooks/hooks.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [hook("level-reader.cjs")]}]}}))
    w("core/hooks/pretool-gates.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Agent", "hooks": [hook("agent-model-gate.cjs")]}]}}))
    w("core/helpers/agent-model-gate.cjs", "/**\n * agent-model-gate - records the model class of a spawn.\n */\n"
      "const t = require('path').join(__dirname, '..', 'pr-risk.json');\n")
    w("core/helpers/level-reader.cjs", "/**\n * level-reader - reads the levels.\n */\nconst f = 'levels.json';\n")
    w("core/pr-risk.json", json.dumps({"_doc": "x", "tiers": ["haiku", "sonnet", "opus", "fable"],
                                       "minimum": {"medium": {"build": "sonnet", "review": "opus"}}}))
    w("core/levels.json", json.dumps({"levels": ["low", "mid", "high"], "minimum": {"x": "mid"}}))
    w("core/templates/rules-instance/stop-checks.json", json.dumps({"checks": []}))
    w("core/rules/working-rules.md", "# Working rules\n\n## Model Routing (HARD)\n\n"
      "1. **Every spawn names its class** - carrier `core/helpers/agent-model-gate.cjs`.\n"
      "2. **Reviews run on the floor of the risk** with no carrier named.\n\n## Plain\n\n"
      "**A plain rule** without a carrier, and a similar word: agent model gate.\nThe paragraph wraps and\n"
      "**this bold wrap** is no rule of its own.\n")
    agent_gate = ("/**\n * PreToolUse on Agent: a spawn names its model.\n */\nconst EXPENSIVE = /^(fable|mythos)/i;\n"
                  "const MARK = /SESSION-MODEL-OK:\\s*\\S/;\nif (EXPENSIVE.test(m) && !MARK.test(p)) process.exit(2);\n")
    w("brain/scripts/agent-model-gate.cjs", agent_gate)
    w("brain/scripts/quiet-hint.cjs", "/**\n * Prompt hint: says something friendly.\n */\nconsole.log('hi');\n")
    w("brain/.claude/settings.json", json.dumps({"hooks": {
        "PreToolUse": [{"matcher": "Agent", "hooks": [{"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/scripts/agent-model-gate.cjs"'}]}],
        "UserPromptSubmit": [{"hooks": [{"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/scripts/quiet-hint.cjs"'}]}]}}))
    w("brain/.claude/rules/feedback.md", "# Feedback\n\n### 2026-11-15 - Helper agents on cheap models\n\n"
      "- Every agent names its model. Carrier: `scripts/agent-model-gate.cjs`.\n\n### 2026-11-16 - HARD: never X\n\n- Nothing carries it.\n")
    # coordinator review of the alpha 2026-12-19: carriers a section, a sub-item or a carrier line names, and items the
    # rule text declares carrier-less, are no findings
    w("core/rules/carriers.md", "# Carriers\n\n## Section Wide (HARD)\n\n1. **First wide item** with no own carrier.\n\n"
      "**Mechanically secured:** `core/helpers/agent-model-gate.cjs` holds it.\n\n## Numbered (HARD)\n\n"
      "1. **Numbered one** no carrier.\n2. **Numbered two** no carrier.\n3. **Numbered three** no carrier.\n\n"
      "**Carriers** (HARD needs a check): #2 `core/helpers/level-reader.cjs`. The other items carry none.\n\n"
      "## Evidence\n\n0. **PARENT RULE (HARD, test):**\n   - **Child a:** plain.\n   - **Child b:** carried by `level-reader.cjs`.\n\n"
      "## External\n\n### 2026-10-11 - HARD: no mail in commits\n\n- Author only noreply.\n- Bearer: the host's push protection.\n\n"
      "### 2026-10-12 - HARD: never Z\n\n- Carrier: prose, because nothing can see it.\n")
    w("brain/.claude/rules/lesson-carriers.json", json.dumps({"carrier_keys": ["Bearer"]}))   # the brain's own key word
    state = os.path.join(t, "state.json")
    rc, out = norm(core, brain, "--state", state)
    hard = out.split("## HARD rules without a named carrier", 1)[-1].split("\n## ", 1)[0]
    rules = out.split("## Rules", 1)[-1]
    row = lambda title: next((l for l in rules.splitlines() if "| " + title in l), "")
    check("norm-map review 1: a section's carrier paragraph without item numbers carries every item of the section",
          "First wide item" not in hard and row("First wide item").endswith("| agent-model-gate.cjs |"))
    check("norm-map review 1: a carrier paragraph with #N carries item N", row("Numbered two").endswith("| level-reader.cjs |"))
    check("norm-map review 2: items the carrier paragraph declares carrier-less are counted, not findings",
          "Numbered one" not in hard and "Numbered three" not in hard and row("Numbered three").endswith("| declared without carrier |"))
    check("norm-map review 2: an item HARD only by its heading, its section naming no carrier for it, ranks with the instance rules",
          "Reviews run on the floor of the risk" not in hard and row("Reviews run on the floor").endswith("| HARD by heading only, ranks with the instance rules |"))
    check("norm-map review 3: carriers named in sub-items carry their parent", "PARENT RULE" not in hard and "level-reader.cjs" in row("PARENT RULE"))
    check("norm-map review 4: a carrier line (the brain's own key word from lesson-carriers.json) naming no file is an external carrier",
          "no mail in commits" not in hard and row("2026-10-11 - HARD: no mail in commits").endswith("| external carrier: the host's push protection. |"))
    check("norm-map review 4: `Carrier: prose, because ...` is declared without carrier, not a finding",
          "never Z" not in hard and row("2026-10-12 - HARD: never Z").endswith("| declared without carrier |"))
    pairs = out.split("## Friction pairs", 1)[-1].split("\n## ", 1)[0]
    check("norm-map: exit 0 and the opening line counts rules, mechanisms and pairs", rc == 0 and "rules," in out and "friction pairs" in out)
    check("norm-map red case: the brain's Agent gate refusing fable is paired with the core's pr-risk.json floor",
          "`scripts/agent-model-gate.cjs` (instance, PreToolUse `Agent`, exit 2) refuses fable" in pairs
          and "`core/pr-risk.json` read by `core/helpers/agent-model-gate.cjs`" in pairs and "SESSION-MODEL-OK" in pairs)
    check("norm-map: the pair says which floor admits what", "`minimum.medium.review` = opus admits fable" in pairs)
    check("norm-map: a hook without a readable hold says what its header says", "header says: Prompt hint: says something friendly." in out)
    hard = out.split("## HARD rules without a named carrier", 1)[-1].split("\n## ", 1)[0]
    check("norm-map orphans: a rule marked HARD itself naming no carrier is a finding", "HARD: never X" in hard)
    check("norm-map orphans: a HARD rule naming its carrier is none", "Every spawn names its class" not in hard)
    check("norm-map orphans: a plain rule without a carrier is only counted", "A plain rule" not in hard and "## Other rules without a named carrier: " in out
          and row("A plain rule").endswith("| - |"))
    check("norm-map: a wrapped line starting with ** is no rule", "this bold wrap" not in out)
    rules = out.split("## Rules", 1)[-1]
    check("norm-map: a path-qualified name links the core helper only",
          "| Every spawn names its class - carrier core/helpers/agent-model-gate.cjs. | agent-model-gate.cjs |" in rules
          and "`core/helpers/agent-model-gate.cjs` | core | PreToolUse `Agent` | header says" in out and "working-rules.md:5" in out.split("`core/helpers/agent-model-gate.cjs` | core", 1)[-1].split("\n", 1)[0]
          and "working-rules.md" not in out.split("`scripts/agent-model-gate.cjs` | instance", 1)[-1].split("\n", 1)[0])
    check("norm-map: a similar word is no link (\"agent model gate\" names nothing)", "| A plain rule without a carrier, and a similar word: agent model gate. | - |" in rules)
    unnamed = out.split("## Mechanisms no rule names", 1)[-1].split("\n## ", 1)[0]
    check("norm-map orphans: a mechanism no rule names is listed", "`scripts/quiet-hint.cjs`" in unnamed and "`scripts/agent-model-gate.cjs`" not in unnamed)
    check("norm-map: the rule data a gate reads is a row", "| `core/pr-risk.json` | core/helpers/agent-model-gate.cjs |" in out)
    check("norm-map changes: the first run is the baseline", "Baseline: first run" in out)
    rc, out = norm(core, brain, "--state", state, "--changes")
    check("norm-map changes: an unchanged second run says so, and --changes prints only that section",
          "Nothing changed since the last run (compared:" in out and "## Mechanisms" not in out and "## Rules" not in out)
    # negative control: the old instance gate (refuses only a missing model) and a gate on another tool are no pair
    w("brain/scripts/agent-model-gate.cjs", "/**\n * PreToolUse on Agent.\n */\nif (!i.model) process.exit(2);\n")
    w("brain/.claude/rules/feedback.md", "# Feedback\n\n### 2026-11-16 - HARD: never X\n\n- Nothing carries it.\n\n### 2026-11-17 - HARD: never Y\n\n- Nothing.\n")
    w("brain/scripts/bash-model-gate.cjs", agent_gate)
    s = json.load(open(os.path.join(brain, ".claude", "settings.json"), encoding="utf-8"))
    s["hooks"]["PreToolUse"].append({"matcher": "Bash", "hooks": [{"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/scripts/bash-model-gate.cjs"'}]})
    w("brain/.claude/settings.json", json.dumps(s))
    rc, out = norm(core, brain, "--state", state)
    check("norm-map negative control: the old gate (no class refused) is no pair", "refuses fable" not in out.split("## Friction pairs", 1)[-1].split("\n## ", 1)[0])
    check("norm-map changes: the pair that went is reported", "- gone friction pair: `scripts/agent-model-gate.cjs`" in out)
    check("norm-map changes: a new HARD rule without a carrier is reported", "- new HARD rule without a named carrier: .claude/rules/feedback.md#2026 11 17 hard never y" in out)
    # not tuned to model names: any ordered word list with a floor, refused by a hold on the same event and tool
    w("brain/scripts/level-gate.cjs", "/**\n * PreToolUse on Bash.\n */\nif (/\\b(high)\\b/.test(c)) process.exit(2);\n")
    s["hooks"]["PreToolUse"].append({"matcher": "Bash", "hooks": [{"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/scripts/level-gate.cjs"'}]})
    w("brain/.claude/settings.json", json.dumps(s))
    rc, out = norm(core, brain)
    pairs = out.split("## Friction pairs", 1)[-1].split("\n## ", 1)[0]
    check("norm-map: another vocabulary (levels low/mid/high) is paired the same way",
          "`scripts/level-gate.cjs` (instance, PreToolUse `Bash`, exit 2) refuses high" in pairs and "`core/levels.json` read by `core/helpers/level-reader.cjs`" in pairs)
    check("norm-map: a model-class refusal on Bash meets no model floor read on Bash - no pair", "bash-model-gate" not in pairs)
    check("norm-map: without --state it says there is nothing to compare", "No state file given" in out)

# review of #1134: each blocking finding (red at ed0b37ed) and the two mutants that survived
with tempfile.TemporaryDirectory() as t:
    core, brain = os.path.join(t, "core"), os.path.join(t, "brain")
    cfg = os.path.join(brain, "no-user-config")   # norm() points CLAUDE_CONFIG_DIR here
    w = lambda rel, text: (os.makedirs(os.path.dirname(os.path.join(t, rel)), exist_ok=True),
                           open(os.path.join(t, rel), "w", encoding="utf-8", newline="\n").write(text))
    cmd = lambda rel: {"type": "command", "command": f'node "$CLAUDE_PROJECT_DIR/{rel}"'}
    w("core/hooks/hooks.json", json.dumps({"hooks": {}}))
    w("core/hooks/pretool-gates.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Agent", "hooks": [
        {"type": "command", "command": 'node "$CLAUDE_PROJECT_DIR/core/helpers/agent-model-gate.cjs"'}]}]}}))
    w("core/helpers/agent-model-gate.cjs", "/**\n * records the class.\n */\nconst f = 'pr-risk.json';\n")
    w("core/pr-risk.json", json.dumps({"tiers": ["haiku", "sonnet", "opus", "fable"], "minimum": {"high": {"review": "opus"}}}))
    w("core/templates/rules-instance/stop-checks.json", json.dumps({"checks": []}))
    w("core/helpers/commitment-carrier-gate.cjs", "/**\n * Stop: a promise without a carrier.\n */\n")
    w("core/rules/forms.md", "# Forms\n\n## Section\n\n1. **Date first** (2026-12-01, HARD, operator) no carrier.\n"
      "2. **Bold mark** **HARD** no carrier.\n3. **Semicolon** - a rule; HARD only here.\n"
      "4. **HARD: never send** to `localhost:9981`.\n5. **Plugin skill** (HARD) runs `suite:my-skill`.\n"
      "6. **Wrong path** (HARD) reads `.claude-state/pr-risk.json`.\n\n## Proactive part (order fidelity HARD)\n\nProse only.\n")
    gate = "/**\n * PreToolUse: refuses the top class.\n */\nif (/^(fable)/.test(m)) process.exit(2);\n"
    w("brain/scripts/model-gate.cjs", gate)
    w("brain/scripts/my-stop.cjs", "/**\n * Stop: a check.\n */\n")
    w("brain/.claude/rules/stop-checks.json", json.dumps({"checks": [{"marker": "MY-STOP", "cmd": "scripts/my-stop.cjs", "mode": "block"}]}))
    settings = {"enabledPlugins": {"off@m": False}, "hooks": {
        "PreToolUse": [{"matcher": "Bash", "hooks": [cmd("scripts/model-gate.cjs")]}, {"matcher": "Agent", "hooks": [cmd("scripts/model-gate.cjs")]}],
        "SessionStart": [{"hooks": [cmd("core/helpers/only-here.cjs")]}]}}
    w("brain/.claude/settings.json", json.dumps(settings))
    w("brain/core/helpers/only-here.cjs", "/**\n * Session start: only this brain wires it.\n */\n")
    for name in ("old", "new", "off"):
        w(f"plugins/{name}/hooks/hooks.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
            {"type": "command", "command": f'node "${{CLAUDE_PLUGIN_ROOT}}/hooks/{name}-guard.cjs"'}]}]}}))
        w(f"plugins/{name}/hooks/{name}-guard.cjs", "process.exit(2);\n")
    w("brain/no-user-config/settings.json", json.dumps({"enabledPlugins": {"suite@m": True, "off@m": True}}))
    w("brain/no-user-config/plugins/installed_plugins.json", json.dumps({"plugins": {
        "suite@m": [{"projectPath": os.path.join(t, "other-project"), "installPath": os.path.join(t, "plugins", "old")},
                    {"projectPath": brain, "installPath": os.path.join(t, "plugins", "new")}],
        "off@m": [{"installPath": os.path.join(t, "plugins", "off")}]}}))
    state = os.path.join(t, "state.json")
    rc, out = norm(core, brain, "--state", state)
    hard = out.split("## HARD rules without a named carrier", 1)[-1].split("\n## ", 1)[0]
    check("review 1: a required template stop check the instance file lacks has its row (stop-dispatcher.cjs --list)",
          "`core/helpers/commitment-carrier-gate.cjs` | core | Stop `(stop-dispatcher: COMMITMENT-CARRIER-GATE)` | block (stop-checks.json)" in out)
    check("review 1: a core script wired only in the brain's settings has its row", "| `core/helpers/only-here.cjs` | instance | SessionStart" in out)
    check("review 1 (surviving mutant): the plugin hooks come from this project's install record",
          "| `suite:hooks/new-guard.cjs` | suite | PreToolUse" in out and "old-guard" not in out)
    check("review 1: a plugin the project switched off runs no hook, whatever the user enabled", "off-guard" not in out)
    check("review 1: a gate wired on Bash and on Agent keeps both rows - the red pair is named",
          "`scripts/model-gate.cjs` (instance, PreToolUse `Agent`, exit 2) refuses fable" in out)
    for title in ("Date first", "Bold mark", "Semicolon", "HARD: never send", "Proactive part (order fidelity HARD)", "Wrong path"):
        check(f"review 2: a HARD marker form is read and its rule is a finding: {title}", title in hard)
    check("review 2: `x:y` under an enabled plugin is a skill carrier", "Plugin skill" not in hard)
    check("first run: the baseline", "Baseline: first run" in out and os.path.isfile(state))
    w("brain/scripts/model-gate.cjs", gate.replace("process.exit(2)", "console.log('x')"))
    w("brain/.claude/rules/stop-checks.json", json.dumps({"checks": [{"marker": "MY-STOP", "cmd": "scripts/my-stop.cjs", "mode": "record"}]}))
    w("core/rules/forms.md", open(os.path.join(core, "rules", "forms.md"), encoding="utf-8").read().replace("Prose only.", "Prose, rewritten."))
    rc, out = norm(core, brain, "--state", state, "--changes")
    check("review 3: a gate that lost its exit 2 is a changed mechanism",
          "- changed mechanism: scripts/model-gate.cjs@PreToolUse[Agent] - exit 2 -> header only" in out)
    check("review 3: a stop check from block to record is reported",
          "- gone mechanism: scripts/my-stop.cjs@Stop[(stop-dispatcher: MY-STOP)]/block" in out
          and "- new mechanism: scripts/my-stop.cjs@Stop[(stop-dispatcher: MY-STOP)]/record" in out)
    check("review 3: a rewritten rule text is reported", "- changed rule: core/rules/forms.md#proactive part order fidelity hard - its text" in out)
    rc, out = norm(core, brain, "--state", state, "--changes")
    check("review 3 (surviving mutant): a third run after the change is quiet again, naming what it compared",
          "Nothing changed since the last run (compared:" in out)
    before = open(state, encoding="utf-8").read()
    w("brain/.claude/settings.json", "{ broken")
    w("core/pr-risk.json", "{ broken")
    rc, out = norm(core, brain, "--state", state)
    check("review 4: a broken settings.json is named, exit 1, the state is not written",
          rc == 1 and "could not read:" in out and "settings.json" in out.split("## Could not read", 1)[-1].split("\n## ", 1)[0]
          and open(state, encoding="utf-8").read() == before)
    check("review 4: a broken pr-risk.json is named", "pr-risk.json" in out.split("## Could not read", 1)[-1].split("\n## ", 1)[0])
    w("brain/.claude/settings.json", json.dumps(settings))
    w("core/pr-risk.json", json.dumps({"tiers": ["haiku", "sonnet", "opus", "fable"], "minimum": {"high": {"review": "opus"}}}))
    w("other-state.json", json.dumps({"brain": "/another/brain", "mechanisms": {}, "rules": {}}))
    rc, out = norm(core, brain, "--state", os.path.join(t, "other-state.json"), "--changes")
    check("non-blocking: a state of another brain is a named new baseline", "New baseline: the state file was written for another brain" in out)
    w("list-state.json", "[]")
    rc, out = norm(core, brain, "--state", os.path.join(t, "list-state.json"), "--changes")
    check("non-blocking: a state in another format is a named new baseline, no traceback", rc == 0 and "New baseline: the state file could not be used" in out)
    env = dict(os.environ, CLAUDE_CONFIG_DIR=cfg)
    p = subprocess.run([sys.executable, TOOL, "--norm-map", "--root", core, "--brain", "brain"], cwd=t,
                       capture_output=True, text=True, encoding="utf-8", env=env)
    check("non-blocking: a relative --brain is read from where it is", "| `scripts/model-gate.cjs` | instance | PreToolUse `Agent` | header says" in p.stdout)

rc, out = run(ROOT, "--norm-map")
check("real core --norm-map: exit 0, the core's gates and pr-risk.json are in it",
      rc == 0 and "`helpers/content-review-gate.cjs` | core |" in out.replace("`core/helpers/", "`helpers/") and "pr-risk.json" in out)
check("real core --norm-map: fits one context (under 240 kB, about 60k tokens)", len(out.encode("utf-8")) < 240000)

# code scanning 2026-12-22 (release 2.1.18): a bracket pair could be read two ways, so the time doubled with every pair
probe = ("import importlib.util as u,sys\n"
         "s=u.spec_from_file_location('c',sys.argv[1]);m=u.module_from_spec(s);s.loader.exec_module(m)\n"
         "print(m.REGEX_LIT.search('/'+'[]'*60),m.REGEX_LIT.findall('x = /a[/b]c/i;'))")
try:
    p = subprocess.run([sys.executable, "-c", probe, TOOL], capture_output=True, text=True, encoding="utf-8", timeout=30)
    check("regex literal: 60 open bracket pairs end at once, a class with a slash is still read", p.stdout.strip() == "None ['a[/b]c']")
except subprocess.TimeoutExpired:
    check("regex literal: 60 open bracket pairs end at once, a class with a slash is still read", False)

print("check-catalog-test: " + ("all checks passed" if not fails else f"{fails} FAILED"))
sys.exit(1 if fails else 0)
