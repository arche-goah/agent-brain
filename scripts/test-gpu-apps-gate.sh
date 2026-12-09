#!/usr/bin/env bash
# covers: gpu-apps-gate
# Fixture for helpers/gpu-apps-gate.cjs - both directions. Must block: a call to a second listed GPU program in the
# session (the incident 2026-11-14 on the Windows instance: a path tracer and a 3D program cooking in one turn), the way
# back after a one-switch yes, a third program, a yes whose recorded words stand nowhere in the operator's messages
# (a paraphrase), a session pair recorded without the operator's words in the transcript. Must allow: the first call
# of a session, further calls to the active program, a tool of no listed program, a switch after the operator's
# recorded and spoken yes, back and forth inside a session pair, a new session, no data file (inert), a broken pattern
# in the data (skipped), unreadable input (fail open).
# Usage: bash scripts/test-gpu-apps-gate.sh   (exit 0 = pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject G helpers/gpu-apps-gate.cjs
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
user() { printf '{"type":"user","message":{"role":"user","content":%s}}\n' "$(js "$1")"; }
answer() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[]}}]}}\n'
  printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q1","content":%s}]}}\n' "$(js "Your questions have been answered: $1. You can now continue")"; }

B="$T/brain"; mkdir -p "$B/.claude/rules"
printf '%s\n' '{"programs":{"tdx":"^mcp__tdx(-\\d+)?__","houdini":"^mcp__houdini__","blender":"^mcp__blender__","broken":"(["}}' \
  > "$B/.claude/rules/gpu-apps.json"
TR="$T/t.jsonl"
{ user "build the scene in houdini"; answer '"Also work in tdx?"="yes, switch to tdx for the render"'; user "both are free until the end of the session"; } > "$TR"

# probe <case> <session> <tool> <block|allow> [project dir]
probe() {
  local out rc
  out=$(printf '{"session_id":"%s","tool_name":"%s","tool_input":{},"transcript_path":"%s"}' "$2" "$3" "$(native "$TR")" \
        | CLAUDE_PROJECT_DIR="$(native "${5:-$B}")" node "$G" 2>&1); rc=$?
  if [ "$4" = block ]; then assert_block "$1" "$out" "$rc"; else assert_allow "$1" "$out" "$rc"; fi
}
cli() { CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" "$@" >/dev/null 2>&1; }

probe "first call of the session makes houdini active" s1 mcp__houdini__cook_node allow
probe "the active program again" s1 mcp__houdini__get_scene_info allow
probe "a tool of no listed program" s1 mcp__context7__query-docs allow
probe "a second GPU program (the incident)" s1 mcp__tdx-2__execute_python_script block
cli allow tdx "switch to tdx, I think"
probe "a yes whose words the operator never said (paraphrase)" s1 mcp__tdx__get_info block
cli allow tdx "yes, switch to tdx for the render"
probe "the switch after the operator's spoken yes" s1 mcp__tdx__get_info allow
probe "the switched-to program stays active" s1 mcp__tdx-2__get_info allow
probe "the way back asks again (one yes, one switch)" s1 mcp__houdini__cook_node block
probe "a third program asks too" s1 mcp__blender__execute_blender_code block
probe "a new session starts empty" s2 mcp__blender__execute_blender_code allow
cli allow-session houdini "free for the session, as I say"
probe "a session pair without the operator's words" s2 mcp__houdini__cook_node block
cli allow-session houdini "both are free until the end of the session"
probe "session pair: to the second program" s2 mcp__houdini__cook_node allow
probe "session pair: and back" s2 mcp__blender__get_scene_info allow
probe "session pair: a third program still asks" s2 mcp__tdx__get_info block
# the CLI refuses a record without words or before the first call
if cli allow tdx; then bad "allow without words: recorded"; else ok "allow without words is refused"; fi
E="$T/empty"; mkdir -p "$E"
if CLAUDE_PROJECT_DIR="$(native "$E")" node "$G" allow tdx "yes" >/dev/null 2>&1; then
  bad "allow before the first call: recorded"; else ok "allow before the first call is refused"; fi
probe "no data file: inert" s3 mcp__tdx__get_info allow "$E"
probe "no data file: inert, second program" s3 mcp__houdini__cook_node allow "$E"
out=$(printf 'not json' | CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" 2>&1); rc=$?
assert_allow "unreadable input fails open" "$out" "$rc"
fixture_end
