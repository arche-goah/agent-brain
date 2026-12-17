#!/usr/bin/env bash
# covers: question-codes question-gate
# Fixture for helpers/question-codes.cjs, read through helpers/question-gate.cjs (PreToolUse on AskUserQuestion) - both
# directions, plus the --replay CLI and the session-start count. A RECORD, not a refusal (macOS content review under
# "Fewest holds", #918, 2026-12-10): every question goes on; one whose carrying words are an internal code - a ledger id,
# a PR number, a commit id, a priority code, a gate name, a bare script name - in the question, the header, an option
# label or its description leaves one line in .claude-state/question-codes.jsonl (the incident 2026-10-26 on the Windows
# instance: the operator could not read two questions carried by ledger ids and gate names). No line: the same code as
# the trailing reference in parentheses, an absolute path, a date, an English hyphen phrase (up-to-date, step-by-step),
# a product name (Node.js), plain words. `question-gate.cjs list` (session start) counts the record, silent at zero.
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
# a home of its own: nothing of the machine's own settings reaches the cases
export HOME="$T/home" USERPROFILE="$(native "$T/home")"

lines() { if [ -f "$1" ]; then grep -c '' "$1"; else echo 0; fi; }
# ask <case> <question JSON (one AskUserQuestion input)> <recorded|clean> [brain]: the question always goes on; recorded =
# the record grew by one line, clean = it did not
ask() {
  local br="${4:-$B}" out rc before after d want
  local rec="$br/.claude-state/question-codes.jsonl"
  before=$(lines "$rec")
  out=$(printf '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":%s,"session_id":"s1","cwd":"%s"}' "$2" "$(native "$br")" \
        | CLAUDE_PROJECT_DIR="$(native "$br")" node "$G" 2>&1); rc=$?
  after=$(lines "$rec")
  d=$(fixture_decision "$out" "$rc")
  if [ "$3" = recorded ]; then want=$((before + 1)); else want=$before; fi
  if [ "$d" = allow ] && [ "$after" = "$want" ]; then ok "$1: goes on, $3"
  else bad "$1: decision $d, record $before -> $after (want $3): '${out:0:200}'"; fi
}
q() { printf '{"questions":[{"question":"%s","header":"%s","multiSelect":false,"options":[{"label":"%s","description":"%s"},{"label":"No","description":"Leave it."}]}]}' "$1" "${2:-Choice}" "${3:-Yes}" "${4:-Do it.}"; }

ask "a ledger id as the carrying word (the incident)" "$(q 'Shall I close render-farm-cleanup-step now?')" recorded
ask "a PR number" "$(q 'Merge #242 now?')" recorded
ask "a commit id" "$(q 'Revert 702838fb now?')" recorded
ask "a priority code" "$(q 'Fix the P1 first?')" recorded
ask "a gate name" "$(q 'Loosen the summary-gate?')" recorded
ask "a bare script name" "$(q 'Run sync.py again?')" recorded
ask "a code in the header" "$(q 'Go ahead?' 'farm-cleanup-step')" recorded
ask "a code in an option label" "$(q 'Which one?' 'Choice' 'Take #12')" recorded
ask "a code in an option description" "$(q 'Which one?' 'Choice' 'The first' 'as in render-farm-cleanup-step')" recorded
ask "the code as the trailing reference in parentheses" "$(q 'Shall I clean up the render folder now? (render-farm-cleanup-step, #242, P1)')" clean
ask "nested parentheses stay a reference" "$(q 'Shall I clean up the render folder now? (see (render-farm-cleanup-step))')" clean
ask "an absolute Windows path" "$(q 'Open C:/work/sync-job-runner/sync.py?')" clean
ask "an absolute Unix path" "$(q 'Open /srv/render-farm-cleanup/run.sh?')" clean
ask "a date" "$(q 'Keep the backup from 2026-12-09?')" clean
ask "an English hyphen phrase" "$(q 'Is the list up-to-date, step-by-step?')" clean
ask "a product name with .js" "$(q 'Install Node.js on the laptop?')" clean
ask "plain words" "$(q 'Shall I clean up the render folder now?' 'Cleanup' 'Yes, clean up' 'Moves old renders to the archive.')" clean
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
printf '%s\n' '{"repos":{"print-farm-suite":{}},"plugins":{"render-tools-kit@market-one":{},"brain-core-next@agent-brain":{}}}' > "$N/config/ecosystem.json"
printf '%s\n' '{"mcpServers":{"light-desk-bridge":{"command":"node"}}}' > "$N/.mcp.json"
printf '%s\n' '{"names":["uplink-lte-01"],"name_patterns":["claude-[a-z0-9-]+-\\d+","(["]}' > "$N/.claude/rules/question-codes.json"
nask() { ask "$1" "$(q "$2")" "$3" "$4"; }  # nask <case> <question> <recorded|clean> <brain>
nask "a repo name from ecosystem.json" 'Update print-farm-suite now?' clean "$N"
nask "a plugin name from ecosystem.json" 'Reload render-tools-kit?' clean "$N"
nask "an installed plugin's name (name@marketplace) from ecosystem.json" 'Update brain-core-next now?' clean "$N"
nask "an MCP server's name from .mcp.json" 'Restart light-desk-bridge?' clean "$N"
nask "a device name from the instance's names" 'Reboot uplink-lte-01?' clean "$N"
nask "a session name by the instance's pattern (a broken pattern beside it is skipped)" 'Close claude-brain-13?' clean "$N"
nask "the same repo name in a brain that does not know it" 'Update print-farm-suite now?' recorded "$B"
nask "the same device name in a brain that does not know it" 'Reboot uplink-lte-01?' recorded "$B"
nask "a ledger id stays a code next to known names" 'Close render-farm-cleanup-step on uplink-lte-01?' recorded "$N"
nask "a PR number stays a code next to known names" 'Merge #242 into print-farm-suite?' recorded "$N"
R2="$T/replay2"; mkdir -p "$R2"
{ printf '{"timestamp":"t1","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Update print-farm-suite now?')"
  printf '{"timestamp":"t2","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":%s}]}}\n' "$(q 'Merge #242 now?')"; } > "$R2/e5f6a7b8-x.jsonl"
out=$(node "$QC" --replay "$(native "$R2")" --root "$(native "$N")" 2>&1)
case "$out" in *"calls=2 would_hold=1"*) ok "--replay --root reads that brain's names" ;; *) bad "--replay --root said: '$out'" ;; esac
out=$(CLAUDE_PROJECT_DIR="$(native "$B")" node "$QC" --replay "$(native "$R2")" 2>&1)
case "$out" in *"calls=2 would_hold=2"*) ok "--replay without the names holds both" ;; *) bad "--replay without names said: '$out'" ;; esac

# The macOS review's probes (2026-12-10): the same thing said with and without `#`, and a plain "option #2" - none is
# held any more; each leaves a line, and the line names the code.
ask "the review's probe: merge #894" "$(q 'Shall I merge #894 now?')" recorded
grep -q '"codes":\["#894"\]' "$B/.claude-state/question-codes.jsonl" && ok "the record line names the code (#894)" \
  || bad "the record line lacks the code: '$(tail -1 "$B/.claude-state/question-codes.jsonl" 2>/dev/null)'"
ask "the review's probe: take option #2" "$(q 'Shall I take option #2?')" recorded
ask "the review's probe: merge PR 894 (no code by spelling)" "$(q 'Shall I merge PR 894 now?')" clean
# The session start counts the record (question-gate.cjs list): a count line with the number, silent without a record,
# a line older than the window not counted.
n=$(lines "$B/.claude-state/question-codes.jsonl")
out=$(CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" list 2>&1)
case "$out" in *"internal code as their main word: $n in 14 days, 1 session(s)"*) ok "list counts the record ($n)" ;;
  *) bad "list said: '${out:0:300}'" ;; esac
C="$T/clean"; mkdir -p "$C"
out=$(CLAUDE_PROJECT_DIR="$(native "$C")" node "$G" list 2>&1)
case "$out" in *"internal code"*) bad "list spoke without a record: '${out:0:200}'" ;; *) ok "list is silent without a record" ;; esac
mkdir -p "$C/.claude-state"
printf '%s\n' '{"at":"2020-01-01T00:00:00Z","session":"old","codes":["#1"],"would_block":true}' > "$C/.claude-state/question-codes.jsonl"
out=$(CLAUDE_PROJECT_DIR="$(native "$C")" node "$G" list 2>&1)
case "$out" in *"internal code"*) bad "list counted a line older than 14 days: '${out:0:200}'" ;; *) ok "list leaves a line older than the window" ;; esac
fixture_end
