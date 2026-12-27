#!/usr/bin/env bash
# covers: dead-carriers
# Fixture for scripts/dead-carriers.py — a carrier a rule names but that does not exist is reported;
# a present one, a glob, an absence note and a path in a named sibling repo are not.
# Usage: bash scripts/test-dead-carriers.sh   (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PY="${PYTHON:-python3}"; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
S="$(cd "$(dirname "$0")" && pwd)/dead-carriers.py"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
B="$T/brain"; mkdir -p "$B/.claude/rules" "$B/scripts" "$B/core/skills/present-skill"
touch "$B/scripts/here.sh"
printf '%s\n' 'Run `scripts/here.sh` and `scripts/missing.sh`.' 'Skill `brain-core:present-skill`, skill brain-core:gone-skill.' > "$B/CLAUDE.md"
printf '%s\n' 'Glob `docs/*.md` is no carrier.' 'The symlink `scripts/old.sh` was removed.' 'Line `docs/x.md:12` points into a file.' > "$B/.claude/rules/a.md"
out=$("$PY" "$(native "$S")" --repo "$(native "$B")" 2>&1); rc=$?
case "$out" in *"dead carrier: CLAUDE.md:1 names scripts/missing.sh"*) ok "a missing script is named";; *) bad "missing script: $out";; esac
case "$out" in *"names brain-core:gone-skill"*) ok "a missing core skill is named";; *) bad "missing skill: $out";; esac
case "$out" in *"scripts/here.sh"*|*"present-skill"*) bad "a present carrier was reported: $out";; *) ok "present carriers are silent";; esac
case "$out" in *"docs/*"*|*"old.sh"*) bad "a glob or an absence note was reported: $out";; *) ok "globs and absence notes are skipped";; esac
case "$out" in *"names docs/x.md"*) ok "a file:line reference is checked as its file";; *) bad "file:line: $out";; esac
case "$out" in *"dead-carriers summary: 5 named, 3 missing"*) ok "the summary counts named and missing";; *) bad "summary: $out";; esac
[ "$rc" -eq 0 ] && ok "a report, exit 0" || bad "rc=$rc"
# An instance's own absence words come as data (the core stays English).
printf '%s\n' 'Folder `docs/private/` - sentinel-absent-word.' >> "$B/.claude/rules/a.md"
case "$("$PY" "$(native "$S")" --repo "$(native "$B")" 2>&1)" in *"docs/private/"*) ok "without instance data the line is checked";; *) bad "line skipped without data";; esac
printf '%s\n' '{"absence_patterns": ["sentinel-absent-word"]}' > "$B/.claude/rules/dead-carriers.json"
case "$("$PY" "$(native "$S")" --repo "$(native "$B")" 2>&1)" in *"docs/private/"*) bad "instance absence word ignored";; *) ok "an instance absence word skips the line";; esac
# 2026-11-02 (audit-audit): a bare script name in backticks names a carrier too; a workflow offered as
# brain-core:<name> and a skill's own script are present.
B2="$T/brain2"; mkdir -p "$B2/.claude/rules" "$B2/scripts/hooks" "$B2/core/workflows" "$B2/.claude/skills/suite-skill/scripts"
touch "$B2/scripts/hooks/found-gate.cjs" "$B2/core/workflows/a-scan.js" "$B2/.claude/skills/suite-skill/scripts/tool.py"
printf '%s\n' 'Measure with `gone-measure.py --precision`, gate `found-gate.cjs`, tool `tool.py`, workflow brain-core:a-scan.' > "$B2/CLAUDE.md"
out2=$("$PY" "$(native "$S")" --repo "$(native "$B2")" 2>&1)
case "$out2" in *"names gone-measure.py"*) ok "a bare script name that exists nowhere is named";; *) bad "bare missing script: $out2";; esac
case "$out2" in *"found-gate.cjs"*|*"tool.py"*|*"a-scan"*) bad "a present bare script / workflow was reported: $out2";;
  *) ok "bare scripts in the script folders, a skill's own script and a workflow are present";; esac
# 2026-12-23: a suite comes as a plugin, its scripts lie in no folder of the brain
export CLAUDE_CONFIG_DIR="$T/cfg"; mkdir -p "$T/cfg/plugins" "$T/suite/.claude-plugin" "$T/suite/hooks"
printf '{"name":"a-suite"}\n' > "$T/suite/.claude-plugin/plugin.json"; : > "$T/suite/hooks/gone-measure.py"
printf '{"enabledPlugins":{"a-suite@m":true}}\n' > "$T/cfg/settings.json"
printf '{"plugins":{"a-suite@m":[{"scope":"user","installPath":"%s"}]}}\n' "$(native "$T/suite")" > "$T/cfg/plugins/installed_plugins.json"
case "$("$PY" "$(native "$S")" --repo "$(native "$B2")" 2>&1)" in *"gone-measure.py"*) bad "a script of an installed suite was reported";; *"4 named, 0 missing"*) ok "a script an installed suite ships is present";; *) bad "suite script: no summary";; esac
echo
[ "$fail" -eq 0 ] && echo "dead-carriers: all cases pass" || echo "dead-carriers: FAILURES"
exit "$fail"
