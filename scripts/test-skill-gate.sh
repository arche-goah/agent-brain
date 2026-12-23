#!/usr/bin/env bash
# covers: skill-gate
#
# Fixture test for helpers/skill-gate.cjs — both directions. Every must-block case is also
# run against an always-allow stub and must come back "allow" there (negative control: the
# case discriminates instead of passing for an unrelated reason).
#
# Usage: bash scripts/test-skill-gate.sh [gate.cjs]   (exit 0 = all fixtures pass)
set -u

native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, assert_block/allow, RESULT line (fixture-lib.sh)
if [ $# -ge 1 ]; then GATE="$1"; else
  need_subject GATE helpers/skill-gate.cjs
fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
NT=$(native "$T")
fail=0
must_block=0
flipped=0

STUB="$T/always-allow.cjs"
printf '%s\n' "process.stdin.resume(); process.stdin.on('end', () => process.exit(0));" > "$STUB"

# --- layout: a project, a fake HOME with one enabled and one disabled plugin ---
P="$T/proj"; H="$T/fakehome"
mkdir -p "$P/.claude/skills/local-skill" "$P/.claude/rules" "$P/.claude-state" \
         "$H/.claude/plugins/cache/mk/tdp/1.0/skills/td-core" \
         "$H/.claude/plugins/cache/mk/tdp/1.0/skills/td-plain" \
         "$H/.claude/plugins/cache/mk/offp/1.0/skills/off-skill"
cat > "$H/.claude/plugins/cache/mk/tdp/1.0/skills/td-core/SKILL.md" <<'EOF'
---
name: td-core
description: Core rules for the td tool.
metadata:
  load-before-tools: "^mcp__td(-\\d+)?__"
---
body
EOF
printf -- '---\nname: td-plain\ndescription: no gate here\n---\nbody\n' > "$H/.claude/plugins/cache/mk/tdp/1.0/skills/td-plain/SKILL.md"
printf -- '---\nname: off-skill\ndescription: x\nmetadata:\n  load-before-tools: "^Bash$"\n---\n' > "$H/.claude/plugins/cache/mk/offp/1.0/skills/off-skill/SKILL.md"
cat > "$P/.claude/skills/local-skill/SKILL.md" <<'EOF'
---
name: local-skill
description: local, gated on python edits
metadata:
  load-before-tools: '^(Edit|Write)$'
  load-before-paths: '\.py$'
---
EOF
cat > "$H/.claude/plugins/installed_plugins.json" <<EOF
{"version":2,"plugins":{
 "tdp@mk":[{"scope":"project","projectPath":"$NT/proj","installPath":"$NT/fakehome/.claude/plugins/cache/mk/tdp/1.0"}],
 "offp@mk":[{"scope":"user","installPath":"$NT/fakehome/.claude/plugins/cache/mk/offp/1.0"}]}}
EOF
printf '{"enabledPlugins":{"tdp@mk":true,"offp@mk":true}}\n' > "$P/.claude/settings.json"
printf '{"enabledPlugins":{"offp@mk":false}}\n' > "$P/.claude/settings.local.json"
printf '{"rules":[{"skills":["core:lazy"],"tools":"^NotebookEdit$"}]}\n' > "$P/.claude/rules/skill-gate.json"

# --- transcripts ---
skillcall() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Skill","input":{"skill":"%s"}}]}}\n' "$1"; }
readcall()  { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Read","input":{"file_path":"%s"}}]}}\n' "$1"; }
: > "$T/empty.jsonl"
skillcall "tdp:td-core" > "$T/loaded-qualified.jsonl"
skillcall "td-core" > "$T/loaded-bare.jsonl"
printf '{"type":"user","message":{"role":"user","content":"<command-name>/tdp:td-core</command-name>"}}\n' > "$T/loaded-slash.jsonl"
readcall "$NT/fakehome/.claude/plugins/cache/mk/tdp/1.0/skills/td-core/SKILL.md" > "$T/loaded-read.jsonl"
skillcall "tdp:td-plain" > "$T/loaded-other.jsonl"
skillcall "local-skill" > "$T/loaded-local.jsonl"
# skill-gate.json rules name no SKILL.md path: a Read of <any>/skills/<bare name>/SKILL.md counts.
readcall "$NT/fakehome/.claude/plugins/cache/mk/core/1.0/skills/lazy/SKILL.md" > "$T/read-lazy.jsonl"
readcall "$NT/fakehome/.claude/plugins/cache/mk/core/1.0/skills/eager/SKILL.md" > "$T/read-eager.jsonl"
# Subagent layout as Claude Code writes it (measured on 2.1.301): the hook event carries the
# PARENT transcript_path <dir>/<session>.jsonl plus agent_id; the subagent's own transcript is
# <dir>/<session>/subagents/agent-<agent_id>.jsonl.
mkdir -p "$T/sess-empty/subagents" "$T/sess-loaded/subagents"
: > "$T/sess-empty.jsonl"
skillcall "tdp:td-core" > "$T/sess-loaded.jsonl"
skillcall "tdp:td-core" > "$T/sess-empty/subagents/agent-a1loaded.jsonl"
: > "$T/sess-empty/subagents/agent-a2empty.jsonl"
: > "$T/sess-loaded/subagents/agent-a2empty.jsonl"
readcall "$NT/somewhere/skills/lazy/SKILL.md" > "$T/sess-empty/subagents/agent-a3readlazy.jsonl"

run() { # engine tool transcript [file_path] [agent_id]
  local inp
  [ -n "${KEEP_HANDED:-}" ] || rm -f "$P/.claude-state/skill-gate-handed.jsonl"   # each case starts with nothing handed
  # JSON built by node from argv (escaping; a printf-built input broke on a double quote, 2026-11-02)
  inp=$(node -e 'const a=process.argv;const o={tool_name:a[1],tool_input:{file_path:a[2]},transcript_path:a[3]};if(a[4])o.agent_id=a[4];process.stdout.write(JSON.stringify(o))' \
    "$2" "${4:-}" "$(native "$T/$3")" "${5:-}")
  printf '%s' "$inp" | verdict "$1"
}
verdict() { # gate, input on stdin: block, allow, or crash - a gate that ends with an error answers nothing and is no "allow"
  local out rc
  out=$(CLAUDE_PROJECT_DIR="$NT/proj" SKILL_GATE_HOME="$NT/fakehome" node "$1" 2>"$T/stderr"); rc=$?
  if [ "$rc" -ne 0 ]; then echo "crash rc=$rc: $(grep -am1 Error "$T/stderr")"; return; fi
  case "$out" in *'"permissionDecision":"deny"'*) echo block;; *) echo allow;; esac
}
expect() { # want tool transcript [file_path] label [agent_id]
  local want=$1 tool=$2 tr=$3 fp=$4 label=$5 aid=${6:-} got
  got=$(run "$GATE" "$tool" "$tr" "$fp" "$aid")
  [ "$got" = "$want" ] && ok "$label" || bad "$label (want $want, got $got)"
  if [ "$want" = block ]; then
    must_block=$((must_block + 1))
    [ "$(run "$STUB" "$tool" "$tr" "$fp" "$aid")" = allow ] && flipped=$((flipped + 1))
  fi
}

expect block mcp__td__create_node   empty.jsonl            "" "frontmatter gate: TD tool before the skill is loaded"
expect block mcp__td-2__get_info    empty.jsonl            "" "regex covers the second instance"
expect block mcp__td__create_node   loaded-other.jsonl     "" "a different skill of the same plugin does not count"
expect allow mcp__td__create_node   loaded-qualified.jsonl "" "Skill call, qualified name"
expect allow mcp__td__create_node   loaded-bare.jsonl      "" "Skill call, bare name"
expect allow mcp__td__create_node   loaded-slash.jsonl     "" "slash command"
expect allow mcp__td__create_node   loaded-read.jsonl      "" "Read of the SKILL.md (agent without Skill tool)"
# the same file through a link to its folder (one path comparison for every gate, 2026-12-23)
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$NT/fakehome/.claude/plugins/cache/mk/tdp/1.0/skills/td-core" "$NT/other-name"
readcall "$NT/other-name/SKILL.md" > "$T/loaded-link.jsonl"
expect allow mcp__td__create_node   loaded-link.jsonl      "" "Read of the SKILL.md under another name of its folder"
readcall "$NT/proj/.claude/skills/another/SKILL.md" > "$T/read-another.jsonl"
expect block mcp__td__create_node   read-another.jsonl     "" "Read of another skill's SKILL.md does not count"
expect allow mcp__other__x          empty.jsonl            "" "undeclared tool stays silent"
expect allow Bash                   empty.jsonl            "" "plugin disabled in a higher settings layer is not read"
expect block Edit                   empty.jsonl "$NT/proj/a.py" "project skill with a path filter: .py edit blocks"
expect allow Edit                   empty.jsonl "$NT/proj/a.md" "path filter: .md edit stays silent"
expect block Edit                   empty.jsonl "$NT/proj/a \"b\".py" "a double quote in the path still blocks (escaping)"
expect allow Edit                   loaded-local.jsonl "$NT/proj/a.py" "project skill loaded"
expect block NotebookEdit           empty.jsonl            "" "instance rule from skill-gate.json"
expect allow Skill                  empty.jsonl            "" "the Skill tool itself is never gated"
expect allow NotebookEdit           read-lazy.jsonl        "" "skill-gate.json rule: Read of the skill's SKILL.md counts (as the block message offers)"
expect block NotebookEdit           read-eager.jsonl       "" "skill-gate.json rule: Read of a different SKILL.md does not count"
# subagents: the event names the parent transcript; the subagent's own transcript is read too
expect allow mcp__td__create_node   sess-empty.jsonl  "" "subagent loaded the skill in its own transcript" a1loaded
expect block mcp__td__create_node   sess-empty.jsonl  "" "subagent did not load it, parent did not either" a2empty
expect allow mcp__td__create_node   sess-loaded.jsonl "" "parent loaded it: allow as before" a2empty
expect allow NotebookEdit           sess-empty.jsonl  "" "subagent read the SKILL.md of a skill-gate.json rule" a3readlazy
expect block mcp__td__create_node   sess-empty.jsonl  "" "subagent transcript missing: parent alone decides, as before" a9missing
expect allow mcp__td__create_node   sess-loaded.jsonl "" "subagent transcript missing, parent loaded: allow" a9missing
# load-before-commands (2026-11-03, register P1-15): a Bash/Monitor command reaching the same systems loads the skill too
mkdir -p "$P/.claude/skills/probe-skill"
printf -- '---\nname: probe-skill\ndescription: x\nmetadata:\n  load-before-tools: "^mcp__rig__"\n  load-before-commands: "osc-router|artnet"\n---\n' > "$P/.claude/skills/probe-skill/SKILL.md"
skillcall "probe-skill" > "$T/loaded-probe.jsonl"
cmdrun() { # tool command transcript
  rm -f "$P/.claude-state/skill-gate-handed.jsonl"
  printf '{"tool_name":"%s","tool_input":{"command":"%s"},"transcript_path":"%s"}' "$1" "$2" "$(native "$T/$3")" \
    | verdict "$GATE"
}
[ "$(cmdrun Bash 'python3 osc-router.py --listen 9000' empty.jsonl)" = block ] && ok "a Bash command matching load-before-commands needs the skill" || bad "Bash command not gated"
[ "$(cmdrun Monitor 'bash artnet-probe.sh' empty.jsonl)" = block ] && ok "a Monitor command is gated the same way" || bad "Monitor command not gated"
# Windows review of #691: the same command through the PowerShell tool (the Windows main shell) loads the skill too
[ "$(cmdrun PowerShell 'bash artnet-probe.sh' empty.jsonl)" = block ] && ok "a PowerShell command is gated the same way" || bad "PowerShell command not gated"
[ "$(cmdrun Bash 'python3 osc-router.py --listen 9000' loaded-probe.jsonl)" = allow ] && ok "with the skill loaded the command passes" || bad "loaded skill still blocks"
[ "$(cmdrun Bash 'ls -la' empty.jsonl)" = allow ] && ok "negative control: an unrelated command passes" || bad "unrelated command blocked"
[ "$(run "$GATE" mcp__rig__read empty.jsonl)" = block ] && ok "the same skill still gates its MCP tools" || bad "tools rule lost"
rm -rf "$P/.claude/skills/probe-skill"

# The hold hands the skill's text over (audit of the holds 2026-12-14): the refusal carries the SKILL.md text, and the
# same caller's repeated call passes without a Skill call; another caller, or a skill without a file, still holds.
rm -f "$P/.claude-state/skill-gate-handed.jsonl"
: > "$T/handed.jsonl"; : > "$T/handed-other.jsonl"
reason=$(printf '{"tool_name":"mcp__td__create_node","tool_input":{},"transcript_path":"%s"}' "$(native "$T/handed.jsonl")" \
  | CLAUDE_PROJECT_DIR="$NT/proj" SKILL_GATE_HOME="$NT/fakehome" node "$GATE" 2>/dev/null)
case "$reason" in *'Core rules for the td tool.'*) ok "the hold hands the skill's text over" ;; *) bad "the hold carries no skill text" ;; esac
[ "$(KEEP_HANDED=1 run "$GATE" mcp__td__create_node handed.jsonl)" = allow ] && ok "the repeated call after a handed text passes" || bad "the repeated call is held again"
[ "$(KEEP_HANDED=1 run "$GATE" mcp__td__create_node handed-other.jsonl)" = block ] && ok "a text handed to one caller does not count for another" || bad "handed text leaked to another caller"
[ "$(KEEP_HANDED=1 run "$GATE" mcp__td__create_node handed.jsonl "" a7sub)" = block ] && ok "a sub-agent of the same session has its own handed list" || bad "handed text leaked to a sub-agent"
KEEP_HANDED=1 run "$GATE" NotebookEdit handed.jsonl >/dev/null
[ "$(KEEP_HANDED=1 run "$GATE" NotebookEdit handed.jsonl)" = block ] && ok "a skill with no SKILL.md on disk is never counted as handed" || bad "a skill without a file counted as handed"
rm -f "$P/.claude-state/skill-gate-handed.jsonl"

# fail-open: no transcript on disk
got=$(printf '{"tool_name":"mcp__td__x","tool_input":{},"transcript_path":"%s"}' "$NT/missing.jsonl" \
  | verdict "$GATE")
[ "$got" = allow ] && ok "fail-open without a transcript" || bad "fail-open without a transcript"

[ "$flipped" = "$must_block" ] && ok "negative control: all $must_block blocking cases allow under the stub" \
  || bad "negative control: only $flipped of $must_block blocking cases flip under the stub"
fixture_end
