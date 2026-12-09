#!/usr/bin/env bash
# covers: question-codes question-gate
# Fixture for helpers/question-codes.cjs, read through helpers/question-gate.cjs (PreToolUse on AskUserQuestion) - both
# directions, plus the --replay CLI. Must block: a question whose carrying words are an internal code - a ledger id, a
# PR number, a commit id, a priority code, a gate name, a bare script name - in the question, the header, an option
# label or its description (the incident 2026-10-26 on the Windows instance: the operator could not read two questions
# carried by ledger ids and gate names). Must allow: the same code as the trailing reference in parentheses, an
# absolute path, a date, an English hyphen phrase (up-to-date, step-by-step), a product name (Node.js), plain words.
# Usage: bash scripts/test-question-codes.sh   (exit 0 = pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject G helpers/question-gate.cjs
need_subject QC helpers/question-codes.cjs
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
B="$T/brain"; mkdir -p "$B" "$T/home"
# a home of its own: the reader also takes the names of the user settings' enabled plugins
export HOME="$T/home" USERPROFILE="$(native "$T/home")"

# ask <case> <question JSON (one AskUserQuestion input)> <block|allow>
ask() {
  local out rc
  out=$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":%s,"session_id":"s1","cwd":"%s"}' "$2" "$(native "$B")" \
        | CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" 2>&1); rc=$?
  if [ "$3" = block ]; then assert_block "$1" "$out" "$rc"; else assert_allow "$1" "$out" "$rc"; fi
}
q() { printf '{"questions":[{"question":"%s","header":"%s","multiSelect":false,"options":[{"label":"%s","description":"%s"},{"label":"No","description":"Leave it."}]}]}' "$1" "${2:-Choice}" "${3:-Yes}" "${4:-Do it.}"; }

ask "a ledger id as the carrying word (the incident)" "$(q 'Shall I close render-farm-cleanup-step now?')" block
ask "a PR number" "$(q 'Merge #242 now?')" block
ask "a commit id" "$(q 'Revert 702838fb now?')" block
ask "a priority code" "$(q 'Fix the P1 first?')" block
ask "a gate name" "$(q 'Loosen the summary-gate?')" block
ask "a bare script name" "$(q 'Run sync.py again?')" block
ask "a code in the header" "$(q 'Go ahead?' 'farm-cleanup-step')" block
ask "a code in an option label" "$(q 'Which one?' 'Choice' 'Take #12')" block
ask "a code in an option description" "$(q 'Which one?' 'Choice' 'The first' 'as in render-farm-cleanup-step')" block
ask "the code as the trailing reference in parentheses" "$(q 'Shall I clean up the render folder now? (render-farm-cleanup-step, #242, P1)')" allow
ask "nested parentheses stay a reference" "$(q 'Shall I clean up the render folder now? (see (render-farm-cleanup-step))')" allow
ask "an absolute Windows path" "$(q 'Open C:/work/sync-job-runner/sync.py?')" allow
ask "an absolute Unix path" "$(q 'Open /srv/render-farm-cleanup/run.sh?')" allow
ask "a date" "$(q 'Keep the backup from 2026-12-09?')" allow
ask "an English hyphen phrase" "$(q 'Is the list up-to-date, step-by-step?')" allow
ask "a product name with .js" "$(q 'Install Node.js on the laptop?')" allow
ask "plain words" "$(q 'Shall I clean up the render folder now?' 'Cleanup' 'Yes, clean up' 'Moves old renders to the archive.')" allow
# the pure reader, both directions, through node
out=$(node -e 'const q=require(process.argv[1]);const f=q.findings({questions:[{question:"Close render-farm-cleanup-step?",options:[]}]});process.stdout.write(f.map(x=>x.code).join(","))' "$(native "$QC")")
[ "$out" = "render-farm-cleanup-step" ] && ok "findings() names the code" || bad "findings() named: '$out'"
out=$(node -e 'const q=require(process.argv[1]);process.stdout.write(String(q.findings({questions:[{question:"Close it? (render-farm-cleanup-step)",options:[]}]}).length))' "$(native "$QC")")
[ "$out" = "0" ] && ok "findings() leaves the reference" || bad "findings() on a reference: '$out'"
# --replay over a transcript dir: one held call, one clean call, a line that is no JSON
R="$T/replay"; mkdir -p "$R"
{ printf '{"timestamp":"t1","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Merge #242 now?')"
  printf '{"timestamp":"t2","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Merge it now? (#242)')"
  printf 'AskUserQuestion not json\n'; } > "$R/a1b2c3d4-x.jsonl"
out=$(node "$QC" --replay "$(native "$R")" 2>&1)
case "$out" in *"calls=2 would_hold=1"*) ok "--replay counts calls and holds" ;; *) bad "--replay said: '$out'" ;; esac
case "$out" in *"a1b2c3d4 t1 #242"*) ok "--replay names the held call" ;; *) bad "--replay listed: '$out'" ;; esac
if node "$QC" --replay >/dev/null 2>&1; then bad "--replay without a dir: exit 0"; else ok "--replay without a dir is refused"; fi

# Names the operator knows are no codes (macOS review of #906, 2026-12-09: repo, plugin, device and session names were
# held). Brain N carries every source; brain B (above) carries none, so the same tokens hold there.
N="$T/named"; mkdir -p "$N/.claude/rules" "$N/config"
printf '%s\n' '{"repos":{"print-farm-suite":{}},"plugins":{"render-tools-kit":{}}}' > "$N/config/ecosystem.json"
printf '%s\n' '{"enabledPlugins":{"brain-core-next@agent-brain":true}}' > "$N/.claude/settings.json"
printf '%s\n' '{"mcpServers":{"light-desk-bridge":{"command":"node"}}}' > "$N/.mcp.json"
printf '%s\n' '{"names":["uplink-lte-01"],"name_patterns":["claude-[a-z0-9-]+-\\d+","(["]}' > "$N/.claude/rules/question-codes.json"
nask() { # nask <case> <question> <block|allow> <brain>
  local out rc
  out=$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":%s,"session_id":"s1","cwd":"%s"}' "$(q "$2")" "$(native "$4")" \
        | CLAUDE_PROJECT_DIR="$(native "$4")" node "$G" 2>&1); rc=$?
  if [ "$3" = block ]; then assert_block "$1" "$out" "$rc"; else assert_allow "$1" "$out" "$rc"; fi
}
nask "a repo name from ecosystem.json" 'Update print-farm-suite now?' allow "$N"
nask "a plugin name from ecosystem.json" 'Reload render-tools-kit?' allow "$N"
nask "an enabled plugin's name from the settings" 'Update brain-core-next now?' allow "$N"
nask "an MCP server's name from .mcp.json" 'Restart light-desk-bridge?' allow "$N"
nask "a device name from the instance's names" 'Reboot uplink-lte-01?' allow "$N"
nask "a session name by the instance's pattern (a broken pattern beside it is skipped)" 'Close claude-brain-13?' allow "$N"
nask "the same repo name in a brain that does not know it" 'Update print-farm-suite now?' block "$B"
nask "the same device name in a brain that does not know it" 'Reboot uplink-lte-01?' block "$B"
nask "a ledger id stays a code next to known names" 'Close render-farm-cleanup-step on uplink-lte-01?' block "$N"
nask "a PR number stays a code next to known names" 'Merge #242 into print-farm-suite?' block "$N"
R2="$T/replay2"; mkdir -p "$R2"
{ printf '{"timestamp":"t1","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Update print-farm-suite now?')"
  printf '{"timestamp":"t2","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Merge #242 now?')"; } > "$R2/e5f6a7b8-x.jsonl"
out=$(node "$QC" --replay "$(native "$R2")" --root "$(native "$N")" 2>&1)
case "$out" in *"calls=2 would_hold=1"*) ok "--replay --root reads that brain's names" ;; *) bad "--replay --root said: '$out'" ;; esac
out=$(CLAUDE_PROJECT_DIR="$(native "$B")" node "$QC" --replay "$(native "$R2")" 2>&1)
case "$out" in *"calls=2 would_hold=2"*) ok "--replay without the names holds both" ;; *) bad "--replay without names said: '$out'" ;; esac
fixture_end
