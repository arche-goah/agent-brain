#!/usr/bin/env bash
# covers: gpu-apps-gate
# Fixture for helpers/gpu-apps-gate.cjs - both directions. Must block: a call to a second listed GPU program in the
# session (the incident 2026-11-14 on the Windows instance: a path tracer and a 3D program cooking in one turn), the way
# back after a one-switch yes, a third program, and the three gaps of the macOS review of #904 (2026-12-09): a parallel
# session that touched the other program (G2), recorded words that are only a fragment of something the operator said
# (G1) or that the operator said BEFORE the denial, an unreadable transcript (G3). Must allow: the first call of a
# session, further calls to the active program, a tool of no listed program, a switch after the operator's words said
# after the denial, back and forth inside a session pair, no data file (inert), unreadable input (fail open).
# The yes is checked by the core's one operator-word check (helpers/operator-word.cjs, agent-brain #723); in a core
# without it every switch stays closed, and the cases that need a yes assert exactly that.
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
HAVE_WORD=0; [ -f "$(dirname "$G")/operator-word.cjs" ] && HAVE_WORD=1
yes_case() { if [ "$HAVE_WORD" = 1 ]; then echo allow; else echo block; fi; }   # a real yes opens only with the shared check

B="$T/brain"; mkdir -p "$B/.claude/rules"
printf '%s\n' '{"programs":{"tdx":"^mcp__tdx(-\\d+)?__","houdini":"^mcp__houdini__","blender":"^mcp__blender__","broken":"(["}}' \
  > "$B/.claude/rules/gpu-apps.json"
TA="$T/a.jsonl"; TB="$T/b.jsonl"
user "work autonomously on the render, the houdini scene first" > "$TA"
user "build the blender scene" > "$TB"

# probe <case> <session> <tool> <block|allow> [transcript] [project dir]
probe() {
  local out rc
  out=$(printf '{"session_id":"%s","tool_name":"%s","tool_input":{},"transcript_path":"%s"}' "$2" "$3" "$(native "${5:-$TA}")" \
        | CLAUDE_PROJECT_DIR="$(native "${6:-$B}")" node "$G" 2>&1); rc=$?
  if [ "$4" = block ]; then assert_block "$1" "$out" "$rc"; else assert_allow "$1" "$out" "$rc"; fi
}
cli() { CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" "$@" >/dev/null 2>&1; }

probe "first call of the session makes houdini active" s1 mcp__houdini__cook_node allow
probe "the active program again" s1 mcp__houdini__get_scene_info allow
probe "a tool of no listed program" s1 mcp__context7__query-docs allow
probe "a second GPU program (the incident)" s1 mcp__tdx-2__execute_python_script block
# G2: a parallel session in the same brain must not reset session s1
probe "a parallel session's first call (its own program)" s9 mcp__blender__execute_blender_code allow "$TB"
probe "G2: s1 calls the program the parallel session uses - still a switch for s1" s1 mcp__blender__get_scene_info block
# G1: a fragment of an earlier, unrelated message is no yes
cli allow tdx --session s1 '"autonom"'
probe "G1: recorded words that are a fragment of an unrelated message" s1 mcp__tdx__get_info block
# words said BEFORE the denial are no answer to it
cli allow tdx --session s1 '"work autonomously on the render"'
probe "words said before the denial, verbatim and long enough" s1 mcp__tdx__get_info block
# the operator's answer after the denial
user "yes, switch to tdx for the render now" >> "$TA"
cli allow tdx --session s1 '"yes, switch to tdx for the render now"'
probe "the switch after the operator's yes said after the denial" s1 mcp__tdx__get_info "$(yes_case)"
if [ "$HAVE_WORD" = 1 ]; then
  probe "the switched-to program stays active" s1 mcp__tdx-2__get_info allow
  probe "the way back asks again (one yes, one switch)" s1 mcp__houdini__cook_node block
fi
# G3: an unreadable transcript never opens a switch
probe "s2 starts in houdini" s2 mcp__houdini__cook_node allow "$T/missing.jsonl"
probe "s2 denied tdx (no transcript)" s2 mcp__tdx__get_info block "$T/missing.jsonl"
cli allow tdx --session s2 '"yes, switch to tdx for the render now"'
probe "G3: recorded words with an unreadable transcript" s2 mcp__tdx__get_info block "$T/missing.jsonl"
# session pair, said after the denial
TC="$T/c.jsonl"; user "start in houdini" > "$TC"
probe "s3 starts in houdini" s3 mcp__houdini__cook_node allow "$TC"
probe "s3 denied blender" s3 mcp__blender__get_scene_info block "$TC"
user "both programs are free until the end of the session" >> "$TC"
cli allow-session blender --session s3 '"both programs are free until the end of the session"'
probe "session pair: to the second program" s3 mcp__blender__get_scene_info "$(yes_case)" "$TC"
if [ "$HAVE_WORD" = 1 ]; then
  probe "session pair: and back" s3 mcp__houdini__cook_node allow "$TC"
  probe "session pair: a third program still asks" s3 mcp__tdx__get_info block "$TC"
fi
# the CLI: words required, a denial first, one session named when several wait
if cli allow tdx; then bad "allow without words: recorded"; else ok "allow without words is refused"; fi
if cli allow unreal '"yes, go ahead with unreal now"'; then bad "allow without a denial: recorded"; else ok "allow without a denial is refused"; fi
probe "s4 starts in houdini" s4 mcp__houdini__cook_node allow
probe "s4 denied blender" s4 mcp__blender__get_scene_info block
probe "s5 starts in houdini" s5 mcp__houdini__cook_node allow
probe "s5 denied blender" s5 mcp__blender__get_scene_info block
if cli allow blender '"yes, go ahead with blender now"'; then bad "two sessions wait, none named: recorded"; else ok "two sessions wait: --session is required"; fi
if cli allow blender --session s4 '"yes, go ahead with blender now"'; then ok "allow with --session is recorded"; else bad "allow with --session: refused"; fi
E="$T/empty"; mkdir -p "$E"
probe "no data file: inert" s6 mcp__tdx__get_info allow "$TA" "$E"
probe "no data file: inert, second program" s6 mcp__houdini__cook_node allow "$TA" "$E"
out=$(printf 'not json' | CLAUDE_PROJECT_DIR="$(native "$B")" node "$G" 2>&1); rc=$?
assert_allow "unreadable input fails open" "$out" "$rc"
fixture_end
