#!/usr/bin/env bash
# covers: auto-fire-coverage
#
# Fixture for scripts/auto-fire-coverage.py — both directions of the table check: a skill a plugin ships
# that the table omits (missing), and a row naming a skill the plugin no longer ships (stale). A plugin
# enabled only in the project's settings.local.json is checked too (measured 2026-10-29: it was not).
# Usage: bash scripts/test-auto-fire-coverage.sh   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

CFG="$T/cfg"; B="$T/brain"; P="$T/plug"
mkdir -p "$CFG/plugins" "$B/.claude/rules" "$P/.claude-plugin" "$P/skills/alpha" "$P/skills/beta"
printf '{"name":"suite"}' > "$P/.claude-plugin/plugin.json"
printf -- '---\nname: alpha\ndescription: a\n---\n' > "$P/skills/alpha/SKILL.md"
printf -- '---\nname: beta\ndescription: b\n---\n' > "$P/skills/beta/SKILL.md"
printf '{"version":2,"plugins":{"suite@m":[{"installPath":"%s"}]}}' "$(native "$P")" > "$CFG/plugins/installed_plugins.json"
printf '{}' > "$CFG/settings.json"
run() { CLAUDE_CONFIG_DIR="$(native "$CFG")" "$PY" "$HERE/auto-fire-coverage.py" "$(native "$B")"; }
table() { printf '%s\n' "$1" > "$B/.claude/rules/intelligence-instance.md"; }

# enabled only in settings.local.json: before 2026-10-29 the plugin was never read
printf '{"enabledPlugins":{"suite@m":true}}' > "$B/.claude/settings.local.json"
table '| x | `suite:alpha` |'
out=$(run); [[ "$out" == "suite:beta" ]] && ok "plugin enabled in settings.local.json is checked (missing beta)" || bad "local-enabled: '$out'"

table '| x | `suite:alpha` · `suite:beta` |'
out=$(run); rc=$?; [[ -z "$out" && $rc -eq 0 ]] && ok "fully covered table is silent" || bad "covered: rc=$rc '$out'"

table '| x | `suite:alpha` · `suite:beta` · `suite:gone` |'
out=$(run); grep -qx 'stale row: suite:gone (the plugin ships no such skill)' <<< "$out" && ok "row naming a skill the plugin no longer ships is stale" || bad "stale: '$out'"

mkdir -p "$P/workflows"; printf 'export const meta = {}\n' > "$P/workflows/scan.js"
table '| x | `suite:alpha` · `suite:beta` · `suite:scan` |'
out=$(run); [[ -z "$out" ]] && ok "a row may name a workflow the plugin ships" || bad "workflow: '$out'"

# a plugin that ships workflows and no skill (Windows review of #1224): its folder was derived from its skills
mv "$P/skills" "$P/skills-away"
table '| x | `suite:scan` |'
out=$(run); [[ -z "$out" ]] && ok "a row may name a workflow of a plugin without a skill" || bad "workflow, no skill: '$out'"
mv "$P/skills-away" "$P/skills"

table '| x | `suite:alpha` · `suite:beta` · `harness-family:docx` |'
out=$(run); [[ -z "$out" ]] && ok "a prefix this machine does not know is no finding" || bad "unknown prefix: '$out'"

table '| x | `suite:alpha` · `suite:beta` · `suite:gone` |
<!-- auto-fire-ignore: suite:gone -->'
out=$(run); [[ -z "$out" ]] && ok "an ignored id is neither missing nor stale" || bad "ignored: '$out'"

# Two install records (2026-12-22): the first belongs to another project and an older version that ships no beta.
O="$T/plug-old"; mkdir -p "$O/.claude-plugin" "$O/skills/alpha" "$T/other"
printf '{"name":"suite"}' > "$O/.claude-plugin/plugin.json"
cp "$P/skills/alpha/SKILL.md" "$O/skills/alpha/SKILL.md"
printf '{"version":2,"plugins":{"suite@m":[{"scope":"local","projectPath":"%s","installPath":"%s"},{"scope":"local","projectPath":"%s","installPath":"%s"}]}}' \
  "$(native "$T/other")" "$(native "$O")" "$(native "$B")" "$(native "$P")" > "$CFG/plugins/installed_plugins.json"
table '| x | `suite:alpha` |'
out=$(run); [[ "$out" == "suite:beta" ]] && ok "this brain's install record is read, not the first one" || bad "own record: '$out'"
table '| x | `suite:alpha` · `suite:beta` |'
out=$(run); [[ -z "$out" ]] && ok "a row for a skill of the own version is not stale" || bad "own record, stale: '$out'"

# The brain's own surface (2026-10-30): .mcp.json servers and instance skills the table names nowhere.
printf '{"mcpServers":{"probe":{},"bridge":{},"tdmac":{},"res-arena":{}}}' > "$B/.mcp.json"
mkdir -p "$B/.claude/skills/plan-writer" "$B/.claude/skills/_draft-x"
printf -- '---\nname: plan-writer\ndescription: p\n---\n' > "$B/.claude/skills/plan-writer/SKILL.md"
printf -- '---\nname: x\ndescription: d\n---\n' > "$B/.claude/skills/_draft-x/SKILL.md"
table '| x | `suite:alpha` · `suite:beta` · MCP `mcp__bridge__*` · `mcp__res-*` |'
out=$(run)
grep -qx 'mcp server: probe' <<< "$out" && ok "an unnamed .mcp.json server is listed" || bad "server probe: '$out'"
grep -qx 'mcp server: tdmac' <<< "$out" && ok "a second unnamed server is listed" || bad "server tdmac: '$out'"
grep -q 'bridge' <<< "$out" && bad "a server named by its tool prefix was listed: '$out'" || ok "a server named as mcp__<name>__ counts as named"
grep -q 'res-arena' <<< "$out" && bad "a server under a wildcard row was listed: '$out'" || ok "a wildcard row mcp__<start>* names the server"
grep -qx 'instance skill: plan-writer' <<< "$out" && ok "an unnamed instance skill is listed" || bad "skill: '$out'"
grep -q '_draft-x' <<< "$out" && bad "a draft skill was listed: '$out'" || ok "a draft skill (_draft-) is no finding"
table '| x | `suite:alpha` · `suite:beta` · MCP `mcp__bridge__*` · `mcp__res-*` · `probe` · tdmac · `plan-writer` |'
out=$(run); rc=$?; [[ -z "$out" && $rc -eq 0 ]] && ok "fully named local surface is silent" || bad "local covered: rc=$rc '$out'"

(( fail )) && { echo "test-auto-fire-coverage: FAILED"; exit 1; }
echo "test-auto-fire-coverage: all checks passed"
