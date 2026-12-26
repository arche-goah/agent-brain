#!/usr/bin/env bash
# covers: gate-label operator-lines
# Fixture for helpers/gate-label.cjs - one reader for the gate behind a hook refusal (2026-11-23: four parsers
# disagreed; a label with spaces was cut to its first word, an unlabelled refusal became "a hook").
# Usage: bash scripts/test-gate-label.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
L="$(native "$_D/../helpers/gate-label.cjs")"
fail=0
is() { # $1 label, $2 refusal text, $3 expected
  local got; got=$(node -e 'process.stdout.write(require(process.argv[1]).gateLabel(process.argv[2]))' "$L" "$2")
  [ "$got" = "$3" ] && echo "  OK  $1" || { echo "  FAIL $1: got '$got', want '$3'"; fail=1; }
}
is "a label with spaces is kept whole" 'PreToolUse:Bash hook error: SHARED WORKING COPY (/r): another session works here' 'SHARED WORKING COPY'
is "a label ends at ' ('" 'PreToolUse:Bash hook error: MECHANISM CHECK (agent-brain): a shell heredoc' 'MECHANISM CHECK'
is "a label ends at ':'" 'PreToolUse:AskUserQuestion hook error: MODE-QUESTION-ORDER: ask the mode last' 'MODE-QUESTION-ORDER'
is "BLOCKED (<gate>) names the gate" 'PreToolUse:Bash hook error: [node "$CLAUDE_PROJECT_DIR/core/helpers/content-review-gate.cjs"]: BLOCKED (content-review-gate): risk' 'content-review-gate'
is "an unlabelled refusal is named by its node hook" 'PreToolUse:Bash hook error: [node "$CLAUDE_PROJECT_DIR/core/helpers/slow-gate.cjs"]: timed out; blocking because onFailure is "block"' 'slow-gate'
is "an unlabelled refusal is named by its hook number" 'PreToolUse:Bash hook error: [command hook 29]: not here, use the target' 'command hook 29'
is "a label after the hook bracket wins over the hook" 'PreToolUse:Bash hook error: [node "x/core/helpers/x-gate.cjs"]: FACT-HOME: one place only' 'FACT-HOME'
# Windows review of #643 (2026-11-24): a bare BLOCKED is a verdict word, not a gate; the two gates it lumped stay apart
is "BLOCKED (<gate>, more) names the gate" 'PreToolUse:Bash hook error: BLOCKED (instance-key-gate, change level): no key' 'instance-key-gate'
is "a bare BLOCKED: is named by its node hook" 'PreToolUse:Edit hook error: [node "x/core/helpers/file-guard.cjs"]: BLOCKED: /r/a.md' 'file-guard'
is "an unlabelled refusal of a hook run with the operator-lead preload is named by the gate, not the preload" 'PreToolUse:Bash hook error: [node -r "$CLAUDE_PROJECT_DIR/core/hooks/operator-lead.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/conditional-order-gate.cjs"]: timed out; blocking because onFailure is "block"' 'conditional-order-gate'
is "a python hook with an argument is named by its script" 'PreToolUse:Bash hook error: [python3 "$CLAUDE_PROJECT_DIR/scripts/pr-class.py" --hook]: timed out; blocking because onFailure is "block"' 'pr-class'
is "a runner that takes its gate as an argument is named by the gate, the last script path" 'PreToolUse:Bash hook error: [node "${CLAUDE_PLUGIN_ROOT}/hooks/dispatch.cjs" render-review-gate.cjs]: timed out; blocking because onFailure is "block"' 'render-review-gate'
# Windows review of #885 (2026-12-08): ten refusal forms fed to the readers; the regressions and the old gaps
is "a Windows-native gate path (backslash before the name) is named" 'PreToolUse:Edit hook error: [node "C:\Users\x\core\helpers\file-guard.cjs"]: timed out; blocking because onFailure is "block"' 'file-guard'
is "the preload with native paths is named by the gate" 'PreToolUse:Bash hook error: [node -r "C:\a\core\hooks\operator-lead.cjs" "C:\a\core\helpers\x-gate.cjs"]: timed out; blocking because onFailure is "block"' 'x-gate'
is "a data-file argument after the gate does not win over the gate" 'PreToolUse:Bash hook error: [node "/d/core/helpers/x-gate.cjs" --config "/d/cfg/rules.js"]: timed out; blocking because onFailure is "block"' 'x-gate'
is "cmd /c in front of the runner is read" 'PreToolUse:Bash hook error: [cmd /c node "/d/core/helpers/x-gate.cjs"]: timed out; blocking because onFailure is "block"' 'x-gate'
is "a bash -c command with a ] inside the bracket is named by its gate" 'PreToolUse:Bash hook error: [bash -c "[ -n \"$CLAUDE_PROJECT_DIR\" ] && node \"$CLAUDE_PROJECT_DIR/core/helpers/x-gate.cjs\""]: timed out; blocking because onFailure is "block"' 'x-gate'
is "a label after a bracket with a ] inside wins over the hook" 'PreToolUse:Bash hook error: [bash -c "[ -n \"$D\" ] && node \"$D/core/helpers/x-gate.cjs\""]: BLOCKED (y-gate): no' 'y-gate'
is "a bare BLOCKED: without a hook is 'a hook'" 'PreToolUse:Edit hook error: BLOCKED: /r/a.md' 'a hook'
is "lower-case text without a hook is 'a hook'" 'PreToolUse:Bash hook error: no.' 'a hook'
[ $fail = 0 ] && echo "gate-label: all checks passed" || { echo "gate-label: FAILURES"; exit 1; }
