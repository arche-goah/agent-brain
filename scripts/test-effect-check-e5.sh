#!/usr/bin/env bash
# effect-check E5: a bare script name in a rule must exist in a script folder of the brain or the core.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
# a stand-in home with one suite and an installed core that still ships a script the core folder has no more
export CLAUDE_CONFIG_DIR="$T/cfg"
mkdir -p "$T/cfg/plugins" "$T/suite/.claude-plugin" "$T/suite/hooks" "$T/oldcore/.claude-plugin" "$T/oldcore/helpers"
printf '{"name":"a-suite"}\n' > "$T/suite/.claude-plugin/plugin.json"; : > "$T/suite/hooks/suite-own-gate.cjs"
printf '{"name":"brain-core"}\n' > "$T/oldcore/.claude-plugin/plugin.json"; : > "$T/oldcore/helpers/left-the-core.cjs"
printf '{"enabledPlugins":{"a-suite@m":true,"brain-core@m":true}}\n' > "$T/cfg/settings.json"
printf '{"plugins":{"a-suite@m":[{"scope":"user","installPath":"%s"}],"brain-core@m":[{"scope":"user","installPath":"%s"}]}}\n' \
  "$(native "$T/suite")" "$(native "$T/oldcore")" > "$T/cfg/plugins/installed_plugins.json"
mkdir -p "$T/.claude/rules" "$T/scripts" "$T/.claude/skills/tool-x"
printf '%s\n' '# rules' 'Run `effect-check.sh` and `gone-carrier.py`; local `brain-own.sh`; skill `skill-own.py`; suite `suite-own-gate.cjs`; `left-the-core.cjs`.' > "$T/CLAUDE.md"
: > "$T/scripts/brain-own.sh"
: > "$T/.claude/skills/tool-x/skill-own.py"
line="$(bash "$HERE/effect-check.sh" "$T" 2>/dev/null | grep ' E5 ')"
fails=0
case "$line" in *gone-carrier.py*) echo "  OK  a bare name that exists nowhere is reported" ;; *) echo "  FAIL bare dangling name not reported: $line"; fails=1 ;; esac
case "$line" in *effect-check.sh*) echo "  FAIL a core script was reported: $line"; fails=1 ;; *) echo "  OK  a bare core script name resolves" ;; esac
case "$line" in *brain-own.sh*) echo "  FAIL a brain script was reported: $line"; fails=1 ;; *) echo "  OK  a bare brain script name resolves" ;; esac
case "$line" in *skill-own.py*) echo "  FAIL a skill's own script was reported: $line"; fails=1 ;; *) echo "  OK  a skill's own script resolves" ;; esac
case "$line" in *suite-own-gate.cjs*) echo "  FAIL a script of an installed suite was reported: $line"; fails=1 ;; *" E5 "*) echo "  OK  a script an installed suite ships resolves" ;; *) echo "  FAIL no E5 line"; fails=1 ;; esac
case "$line" in *left-the-core.cjs*) echo "  OK  a name only the installed core copy still has is reported" ;; *) echo "  FAIL the installed core copy hid a gone carrier: $line"; fails=1 ;; esac
printf '{"enabledPlugins":{}}\n' > "$T/cfg/settings.json"
case "$(bash "$HERE/effect-check.sh" "$T" 2>/dev/null | grep ' E5 ')" in *suite-own-gate.cjs*) echo "  OK  a suite that is not enabled carries nothing" ;; *) echo "  FAIL a disabled suite resolved a name"; fails=1 ;; esac
[ "$fails" = 0 ] && echo "effect-check E5 fixtures: ALL passed" || echo "effect-check E5 fixtures: FAILURES"
exit "$fails"
