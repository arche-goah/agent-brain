#!/usr/bin/env bash
# covers: onboarding-verify (where the report lands; check 1 access, check 5 bootup hook, check 12)
#
# The verifier writes a report INTO the brain it checks. Until 2026-09-13 that meant the
# brain ROOT — a file the root whitelist (rules/working-rules.md) has no seat for, so
# every run created what the next session had to move or delete (measured three times
# on one instance). The report is an artifact and lands in docs/maintenance/, named by
# host and date. This fixture runs the REAL script against throwaway brains; the eleven
# checks themselves go red there (no plugin, no gh) — fine, only the report's PLACE is
# under test, so the verifier's exit code is ignored. Both directions: a recognised
# brain must keep its root clean, and no brain at all must still leave a report.
#
# Run: bash scripts/onboarding-verify-test.sh    Exit 0 = all green.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
V="$HERE/onboarding-verify.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fails=0
ok()  { echo "  OK   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }

NAME="onboarding-report-${HOSTNAME:-$(hostname)}-$(date +%F).txt"
make_brain() { mkdir -p "$1/core" "$1/.claude"; printf '{}\n' > "$1/.claude/settings.json"; }

# Isolation: a HOME without Projects/*-brain, no BRAIN_DIR, an empty plugin cache — the
# script may find only what the fixture put in front of it, never the real brain.
mkdir -p "$T/home" "$T/cfg" "$T/elsewhere"
run() { # $1 working directory, rest = verifier arguments
  local d="$1"; shift
  ( cd "$d" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$@" >/dev/null 2>&1 )
}

echo "onboarding-verify — report placement:"

# --- 1 the documented call: brain path as argument, run from elsewhere ---------------
B1="$T/brain1"; make_brain "$B1"
run "$T/elsewhere" "$B1"
[ -e "$B1/onboarding-report.txt" ] && bad "argument: brain root got onboarding-report.txt" \
  || ok "argument: brain root stays clean"
[ -f "$B1/docs/maintenance/$NAME" ] && ok "argument: report at docs/maintenance/$NAME" \
  || bad "argument: report missing under docs/maintenance"

# --- 2 --out wins, and the default is not written beside it -------------------------
B2="$T/brain2"; make_brain "$B2"
run "$T/elsewhere" "$B2" --out "$T/custom/report.txt"
[ -f "$T/custom/report.txt" ] && ok "--out: report at the given path (directory created)" \
  || bad "--out: ignored"
[ -e "$B2/docs/maintenance/$NAME" ] && bad "--out: default file written anyway" \
  || ok "--out: default suppressed"
[ -e "$B2/onboarding-report.txt" ] && bad "--out: brain root got onboarding-report.txt" \
  || ok "--out: brain root stays clean"

# --- 3 the incident path: no argument, standing INSIDE a brain outside ~/Projects ----
B3="$T/brain3"; make_brain "$B3"
run "$B3"
[ -e "$B3/onboarding-report.txt" ] && bad "cwd-is-brain: root got onboarding-report.txt" \
  || ok "cwd-is-brain: root stays clean"
[ -e "$B3/$NAME" ] && bad "cwd-is-brain: report in the root under the new name" \
  || ok "cwd-is-brain: nothing in the root under the new name either"
[ -f "$B3/docs/maintenance/$NAME" ] && ok "cwd-is-brain: report under docs/maintenance" \
  || bad "cwd-is-brain: report missing under docs/maintenance"

# --- 4 no brain anywhere: the working directory keeps the report (unchanged) --------
mkdir -p "$T/nowhere"
run "$T/nowhere"
[ -f "$T/nowhere/$NAME" ] && ok "no brain: report in the working directory" \
  || bad "no brain: report not in the working directory"

# --- 5 a verify run is no session: the shared-memory cursor stays where it was -------
# (a Windows instance 2026-09-30: check 5 ran the bootup, which moved the cursor past
# entries no session had shown.) The stub bootup advances the cursor like the real one.
B5="$T/brain5"; make_brain "$B5"; mkdir -p "$B5/core/helpers" "$B5/.claude-state"
printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"core/helpers/session-bootup.sh"}]}]}}\n' > "$B5/.claude/settings.json"
printf '%s\n' '#!/usr/bin/env bash' \
  'echo "=== BRAIN BOOTUP CHECK ==="' \
  'echo "{\"lastSeenSha\": \"new\"}" > "${SHARED_MEMORY_STATE:-.claude-state/shared-memory-state.json}"' \
  > "$B5/core/helpers/session-bootup.sh"
echo '{"lastSeenSha": "old"}' > "$B5/.claude-state/shared-memory-state.json"
run "$B5" "$B5"
grep -q '"old"' "$B5/.claude-state/shared-memory-state.json" && ok "verify: shared-memory cursor untouched" \
  || bad "verify: shared-memory cursor advanced ($(cat "$B5/.claude-state/shared-memory-state.json"))"
grep -q "5.*Brain+hooks.*appears" "$B5/docs/maintenance/$NAME" 2>/dev/null && ok "verify: bootup still ran (check 5 sees its output)" \
  || bad "verify: check 5 did not see the bootup output"

# --- 6 a config dir with a SPACE (Windows profile "First Last"): an installed suite is
# found, not split into "/.../First" + "Last/..." and reported MISSING (os-traps OS-10).
SP="$T/cfg space"; B6="$T/brain6"; make_brain "$B6"
mkdir -p "$SP/plugins/cache/mkt/brain-core/1.0.0/skills/a" "$SP/plugins/cache/mkt/suite-x/1.0.0/skills/b"
touch "$SP/plugins/cache/mkt/brain-core/1.0.0/skills/a/SKILL.md" "$SP/plugins/cache/mkt/suite-x/1.0.0/skills/b/SKILL.md"
printf '{}
' > "$SP/plugins/cache/mkt/suite-x/1.0.0/.mcp.json"
# checks 3 and 4 read the core plugin installed for THIS brain, not the first folder of that name in the cache
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
CORE6="$SP/plugins/cache/mkt/brain-core/1.0.0"; OTHER6="$SP/plugins/cache/aaa/brain-core/0.1.0"
mkdir -p "$CORE6/.claude-plugin" "$CORE6/output-styles" "$OTHER6/.claude-plugin" "$OTHER6/output-styles" "$OTHER6/skills/z"
printf '{"name": "brain-core"}\n' | tee "$CORE6/.claude-plugin/plugin.json" > "$OTHER6/.claude-plugin/plugin.json"
touch "$OTHER6/output-styles/caveman.md" "$OTHER6/skills/z/SKILL.md"
printf '{"enabledPlugins": {"brain-core@mkt": true}}\n' > "$B6/.claude/settings.json"
rec6() { printf '{"plugins": {"brain-core@mkt": [{"scope": "project", "projectPath": "%s", "installPath": "%s"}%s]}}\n' "$(native "$T/elsewhere")" "$(native "$OTHER6")" "$1" > "$SP/plugins/installed_plugins.json"; }
run6() { ( cd "$B6" && HOME="$T/home" CLAUDE_CONFIG_DIR="$(native "$SP")" env -u BRAIN_DIR bash "$V" "$B6" >/dev/null 2>&1 ); }
rec6 ""; run6
grep -q "3 Plugin skills — core=MISSING" "$B6/docs/maintenance/$NAME" && ok "a core plugin installed for another project only is missing here" || bad "another project's plugin counted: $(grep -a ' 3 Plugin skills' "$B6/docs/maintenance/$NAME")"
rec6 ", {\"scope\": \"user\", \"installPath\": \"$(native "$CORE6")\"}"; run6
grep -qa "FAIL *4 Output style" "$B6/docs/maintenance/$NAME" && ok "the other project's output style does not count" || bad "check 4: $(grep -a ' 4 Output style' "$B6/docs/maintenance/$NAME")"
touch "$CORE6/output-styles/caveman.md"; run6
grep -qa "OK *4 Output style" "$B6/docs/maintenance/$NAME" && ok "the output style of this brain's core plugin is found" || bad "check 4: $(grep -a ' 4 Output style' "$B6/docs/maintenance/$NAME")"
grep -q "3 Plugin skills — core=present, suites=present (suite-x )" "$B6/docs/maintenance/$NAME" 2>/dev/null   && ok "space in path: suite found by its name"   || bad "space in path: $(grep ' 3 Plugin skills' "$B6/docs/maintenance/$NAME" 2>/dev/null)"

# --- 7 check 12: shared-memory self — skip without a checkout, red unset, green set ----
B7="$T/brain7"; make_brain "$B7"
( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
    SHARED_MEMORY_REPO="$T/no-such-repo" bash "$V" "$B7" >/dev/null 2>&1 )
grep -q "^SKIP 12 Shared-memory self" "$B7/docs/maintenance/$NAME" && ok "self: no checkout, SKIP" \
  || bad "self: no checkout did not SKIP"
mkdir -p "$T/smr"
( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
    SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 ); vrc=$?
grep -q "^FAIL 12 Shared-memory self" "$B7/docs/maintenance/$NAME" && ok "self: unset, FAIL" \
  || bad "self: unset did not FAIL"
# the verdict is the exit code too (mutation probe 2026-12-01: with the exit inverted every case here stayed green -
# the suite read the report file and never what the script returned)
[ "$vrc" != 0 ] && ok "a report with a FAIL line ends with a non-zero exit" || bad "a FAIL in the report, exit 0"
printf '{"env":{"SHARED_MEMORY_SELF":"me-test"}}\n' > "$B7/.claude/settings.json"
( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
    SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 )
grep -q "^OK   12 Shared-memory self — SHARED_MEMORY_SELF=me-test" "$B7/docs/maintenance/$NAME" && ok "self: set in settings env, OK" \
  || bad "self: set in settings env not seen"
printf '\357\273\277{"env":{"SHARED_MEMORY_SELF":"me-bom"}}\n' > "$B7/.claude/settings.json"
( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
    SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 )
grep -q "^OK   12 Shared-memory self — SHARED_MEMORY_SELF=me-bom" "$B7/docs/maintenance/$NAME" && ok "self: a byte order mark hides nothing" \
  || bad "self: settings with a byte order mark not read"

# Git Bash with its path conversion off (Windows review of #1274); elsewhere the variable means nothing
( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF MSYS_NO_PATHCONV=1 \
    SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 )
grep -q "^OK   12 Shared-memory self — SHARED_MEMORY_SELF=me-bom" "$B7/docs/maintenance/$NAME" && ok "self: read with Git Bash's path conversion off" \
  || bad "self: not read with Git Bash's path conversion off"
# ... and, on every system, a stand-in cygpath notes what it is asked for
mkdir -p "$T/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$2" >> "%s/asked"\nprintf "%%s" "$2"\n' "$T" > "$T/bin/cygpath"; chmod +x "$T/bin/cygpath"
( cd "$B7" && PATH="$T/bin:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
    SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 )
grep -qxF "$B7/.claude/settings.json" "$T/asked" && grep -qxF "$HERE" "$T/asked" && ok "self: script folder and settings file are handed over in the system's form" \
  || bad "self: a path went to Python as written: $(cat "$T/asked" 2>/dev/null)"

# no answer from cygpath, but a shell that prints a folder natively (Git Bash's `pwd -W`): a folder, a file in one, neither
natfn="$(sed -n '/^nat() {/,/^}/p' "$HERE/onboarding-verify.sh")"
natw() { ( eval "$natfn"; cygpath() { return 1; }; pwd() { if [ "${1:-}" = -W ]; then echo "W:$(builtin pwd)"; else builtin pwd; fi; }; nat "$1" ); }
mkdir -p "$T/nat dir"; : > "$T/nat dir/f.json"; nd="$(cd "$T/nat dir" && pwd)"
[ "$(natw "$T/nat dir")|$(natw "$T/nat dir/f.json")|$(natw "$T/none/x")" = "W:$nd|W:$nd/f.json|$T/none/x" ] && ok "nat: without cygpath the shell's own native form counts" \
  || bad "nat: $(natw "$T/nat dir")|$(natw "$T/nat dir/f.json")|$(natw "$T/none/x")"
[ -z "$(natw "")" ] && ok "nat: no path stays no path" || bad "nat of nothing: $(natw "")"
[ "$(cd "$T" && CDPATH="$T" natw "nat dir")" = "W:$nd" ] && ok "nat: a CDPATH writes nothing into the path" || bad "nat with CDPATH: $(cd "$T" && CDPATH="$T" natw "nat dir")"
# a cygpath that fails after it wrote something, one that says nothing, one that ends its line with CR LF (second read of #1279)
# The last one answers with the real cygpath's path where there is one: the POSIX path echoed back opens nothing in Python
# once Git Bash's path conversion is off (Windows review of #1286).
realcyg="$(command -v cygpath 2>/dev/null)"
for kind in 'printf /no/such/place; exit 1' 'exit 0' 'printf "%s\r\n" "$(own "$2")"'; do
  printf '#!/bin/sh\nown() { if [ -n "%s" ]; then "%s" -m "$1"; else printf "%%s" "$1"; fi; }\n%s\n' "$realcyg" "$realcyg" "$kind" > "$T/bin/cygpath"
  ( cd "$B7" && PATH="$T/bin:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR -u SHARED_MEMORY_SELF \
      SHARED_MEMORY_REPO="$T/smr" bash "$V" "$B7" >/dev/null 2>&1 )
  grep -q "^OK   12 Shared-memory self — SHARED_MEMORY_SELF=me-bom" "$B7/docs/maintenance/$NAME" && ok "self: read beside a cygpath that does: $kind" \
    || bad "self: not read beside a cygpath that does: $kind"
done

# --- 7b check 13: the person's own text - skip when not set up or declined, green with current copies, red without the clone
v13() { ( cd "$B7" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR SHARED_MEMORY_REPO="$T/no-such-repo" bash "$V" "$B7" >/dev/null 2>&1 ); grep ' 13 Person repo' "$B7/docs/maintenance/$NAME"; }
case "$(v13)" in "SKIP 13"*) ok "person repo: not set up, SKIP";; *) bad "person repo: not set up did not SKIP";; esac
mkdir -p "$B7/.claude/rules"; printf '{"declined": "2026-12-23"}\n' > "$B7/.claude/rules/person-text.json"
case "$(v13)" in "SKIP 13"*2026-12-23*) ok "person repo: declined, SKIP with the date";; *) bad "person repo: declined did not SKIP";; esac
printf '{"source": "person-src"}\n' > "$B7/.claude/rules/person-text.json"
case "$(v13)" in "FAIL 13"*) ok "person repo: set up without its clone, FAIL";; *) bad "person repo: missing clone not red";; esac
mkdir -p "$B7/person-src"; printf 'who\n' > "$B7/person-src/profile.md"
case "$(v13)" in "OK   13"*) ok "person repo: copies current, OK";; *) bad "person repo: current copies not green";; esac

# Stubs for gh, ssh and claude: checks 1 and 5 below must not depend on the runner's own logins.
stubs() { # stubs <dir> <gh exit code> <what ssh says>
  mkdir -p "$1"
  printf '#!/bin/sh\nexit %s\n' "$2" > "$1/gh"
  printf '#!/bin/sh\necho "%s"\nexit 1\n' "$3" > "$1/ssh"
  printf '#!/bin/sh\nexit 1\n' > "$1/claude"
  chmod +x "$1/gh" "$1/ssh" "$1/claude"
}
SSH_OK="Hi fixture! You've successfully authenticated, but GitHub does not provide shell access."
SSH_RED="git@github.com: Permission denied (publickey)."

# --- 8 check 1: the gh login is mandatory, missing SSH is only a warning (the preflight's rule;
# fresh-brain trial 2026-10-31: HTTPS through gh, as ONBOARDING.md allows, read FAIL here) -------
access() { # access <stub dir> -> the report's check-1 line
  local b="$T/brain-access"; rm -rf "$b"; make_brain "$b"
  ( cd "$b" && PATH="$1:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$b" >/dev/null 2>&1 )
  grep -a ' 1 Access' "$b/docs/maintenance/$NAME"
}
stubs "$T/bin-both" 0 "$SSH_OK"; stubs "$T/bin-https" 0 "$SSH_RED"; stubs "$T/bin-ssh" 1 "$SSH_OK"
line=$(access "$T/bin-both")
case "$line" in "OK    1 Access — gh=ok, ssh=ok"*) ok "access: gh and SSH, OK";; *) bad "access: gh and SSH: '$line'";; esac
line=$(access "$T/bin-https")
case "$line" in "WARN  1 Access — gh=ok, ssh=red"*) ok "access: gh without SSH, WARN (not FAIL)";; *) bad "access: gh without SSH: '$line'";; esac
line=$(access "$T/bin-ssh")
case "$line" in "FAIL  1 Access — gh=red, ssh=ok"*) ok "access: SSH without the gh login, FAIL";; *) bad "access: SSH without gh: '$line'";; esac

# --- 9 check 5: the bootup hook shipped by the brain-core plugin (hooks/hooks.json, since 2.0.4)
# counts; a brain's settings.json no longer names it (fresh-brain trial 2026-10-31: FAIL forever).
# installPath is DATA for python, so it is stated natively (docs/os-traps.md OS-3).
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
plugin_brain() { # plugin_brain <brain> <config dir> <install ships hooks/hooks.json: yes|no>
  local inst="$2/plugins/cache/fx/brain-core/9.9.9"
  make_brain "$1"; mkdir -p "$1/core/helpers" "$inst"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "=== BRAIN BOOTUP CHECK ==="' > "$1/core/helpers/session-bootup.sh"
  printf '{"enabledPlugins": {"brain-core@fx": true}}\n' > "$1/.claude/settings.json"
  if [ "$3" = yes ]; then mkdir -p "$inst/hooks"; cp "$HERE/../hooks/hooks.json" "$inst/hooks/"; fi
  printf '{"plugins": {"brain-core@fx": [{"scope": "user", "installPath": "%s"}]}}\n' "$(native "$inst")" \
    > "$2/plugins/installed_plugins.json"
}
hooks5() { # hooks5 <brain> <config dir> -> the report's check-5 line
  ( cd "$1" && PATH="$T/bin-both:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$(native "$2")" env -u BRAIN_DIR bash "$V" "$1" >/dev/null 2>&1 )
  grep -a ' 5 Brain+hooks' "$1/docs/maintenance/$NAME"
}
plugin_brain "$T/brain9" "$T/cfg9" yes
line=$(hooks5 "$T/brain9" "$T/cfg9")
case "$line" in "OK    5 Brain+hooks"*"plugin brain-core@fx"*"appears"*) ok "plugin-shipped bootup hook: OK, and the bootup ran";; *) bad "plugin-shipped bootup hook: '$line'";; esac
plugin_brain "$T/brain9b" "$T/cfg9b" no
line=$(hooks5 "$T/brain9b" "$T/cfg9b")
case "$line" in "FAIL  5 Brain+hooks"*"runs no core/helpers/session-bootup.sh"*) ok "plugin cache without hooks/, no settings line: FAIL";; *) bad "no hook anywhere: '$line'";; esac

# --- check 2: a core plugin that is listed but DISABLED is no enabled core (weak-checks run 2026-11-29: the text
# listing names it with `Status: disabled`, and presence alone went green) ---------------------------------------
plugins2() { # plugins2 <enabled true|false> -> the report's check-2 line
  local b="$T/brain-pl"; rm -rf "$b" "$T/bin-pl"; make_brain "$b"; stubs "$T/bin-pl" 0 "$SSH_OK"
  printf '#!/bin/sh\nif [ "$3" = "--json" ]; then echo '"'"'[{"id":"brain-core@fx","scope":"user","enabled":%s}]'"'"'; else echo "brain-core@fx Status: x"; fi\n' "$1" > "$T/bin-pl/claude"
  ( cd "$b" && PATH="$T/bin-pl:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$b" >/dev/null 2>&1 )
  grep -a ' 2 Plugins' "$b/docs/maintenance/$NAME"
}
line=$(plugins2 false)
case "$line" in "FAIL  2 Plugins"*"enabled in no scope"*) ok "core plugin listed but disabled: FAIL";; *) bad "disabled core plugin: '$line'";; esac
line=$(plugins2 true)
case "$line" in "OK    2 Plugins"*) ok "control: core plugin enabled: OK";; *) bad "enabled core plugin: '$line'";; esac
# The scope checker that never ran (no working Python: the Store stub ends with 49) leaves the scope unknown, not green.
printf '#!/bin/sh\nexit 49\n' | tee "$T/bin-pl/python3" > "$T/bin-pl/python"; chmod +x "$T/bin-pl/python3" "$T/bin-pl/python"
( cd "$T/brain-pl" && PATH="$T/bin-pl:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$T/brain-pl" >/dev/null 2>&1 )
line=$(grep -a ' 2 Plugins' "$T/brain-pl/docs/maintenance/$NAME"); rm -f "$T/bin-pl/python3" "$T/bin-pl/python"
case "$line" in "FAIL  2 Plugins"*"core channel=present scope UNCHECKED"*"exit 49"*) ok "the scope checker did not run: FAIL, said as unchecked";; *) bad "scope checker without Python: '$line'";; esac
# Three more ways to an unknown scope (own read of #1311): no --json answer, an answer nobody understands, a checker that
# crashes (exit 1, the code of a duplicate, but without an entry).
scope2() { ( cd "$T/brain-pl" && PATH="$T/bin-pl:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$T/brain-pl" >/dev/null 2>&1 ); grep -a ' 2 Plugins' "$T/brain-pl/docs/maintenance/$NAME"; }
for a in "" "not json"; do
  printf '#!/bin/sh\nif [ "$3" = "--json" ]; then printf "%%s" "%s"; else echo "brain-core@fx"; fi\n' "$a" > "$T/bin-pl/claude"
  line=$(scope2); case "$line" in "WARN  2 Plugins"*"core channel=present scope UNCHECKED"*) ok "--json answers '$a': WARN, scope unchecked";; *) bad "--json answers '$a': '$line'";; esac
done
line=$(plugins2 true >/dev/null; printf '#!/bin/sh\nexit 1\n' | tee "$T/bin-pl/python3" > "$T/bin-pl/python"; chmod +x "$T/bin-pl/python3" "$T/bin-pl/python"; scope2); rm -f "$T/bin-pl/python3" "$T/bin-pl/python"
case "$line" in *"TWO scopes"*) bad "a crash is reported as a duplicate: '$line'";; "FAIL  2 Plugins"*"scope UNCHECKED"*) ok "a crash of the checker is no duplicate";; *) bad "crash: '$line'";; esac
# A project install is enabled only for a caller inside the project; the documented call stands somewhere else.
b="$T/brain-pl"; b_real="$(cd "$b" && pwd -P)"
printf '#!/bin/sh\n[ "$(pwd -P)" = "%s" ] && e=true || e=false\nif [ "$3" = "--json" ]; then echo "[{\\"id\\":\\"brain-core@fx\\",\\"scope\\":\\"project\\",\\"enabled\\":$e}]"; else echo "brain-core@fx"; fi\n' "$b_real" > "$T/bin-pl/claude"
( cd "$T/elsewhere" && PATH="$T/bin-pl:$PATH" HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" env -u BRAIN_DIR bash "$V" "$b" >/dev/null 2>&1 )
line=$(grep -a ' 2 Plugins' "$b/docs/maintenance/$NAME")
case "$line" in "OK    2 Plugins"*) ok "a project install, verified from another folder: OK";; *) bad "project install from elsewhere: '$line'";; esac

echo
if (( fails )); then echo "onboarding-verify-test: $fails FAILURE(S)"; exit 1; fi
echo "onboarding-verify-test: all checks passed"
