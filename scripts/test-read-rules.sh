#!/usr/bin/env bash
# covers: read-rules mechanism-guard live-read-gate release-freeze-gate
# test-read-rules.sh - the one reader for a gate's JSON rules (helpers/read-rules.cjs) and the three PreToolUse gates
# that read through it. Weak-checks audit 2026-11-29, measured on copies: a rules file with a UTF-8 byte order mark
# or one comma too many switched the instance's rules off without a word (mechanism-guard DENY -> PASS,
# live-read-gate DENY -> PASS, release-freeze-gate rc 2 -> rc 0). Each case asserts the DECISION (deny JSON / rc 2),
# and each fault case has a control (the same file without the fault) that must decide the same way.
# Usage: bash scripts/test-read-rules.sh   (exit 0 = all cases pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/git-sandbox.sh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
need() { [ -f "$ROOT/helpers/$1" ] || { echo "  FAIL helpers/$1 is missing - this suite has no subject"; exit 1; }; }
need read-rules.cjs; need mechanism-guard.cjs; need live-read-gate.cjs; need release-freeze-gate.cjs
fail=0; n=0; p=0
ok()  { n=$((n+1)); p=$((p+1)); echo "  OK   $1"; }
bad() { n=$((n+1)); echo "  FAIL $1"; fail=1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home"
bom() { printf '\357\273\277'; cat "$1"; }   # $1 file -> the same bytes behind a UTF-8 BOM
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }

# --- the reader ---------------------------------------------------------------------------------------------
R="$(native "$ROOT/helpers/read-rules.cjs")"
P0="$T/p0"; mkdir -p "$P0/.claude"
printf '{"a": 1}\n' > "$T/plain.json"
bom "$T/plain.json" > "$T/bom.json"
node -e 'require("fs").writeFileSync(process.argv[1], Buffer.concat([Buffer.from([0xff,0xfe]), Buffer.from("{\"a\": 1}", "utf16le")]))' "$(native "$T/u16.json")"
printf '{"a": 1,}\n' > "$T/comma.json"
rr() { CLAUDE_PROJECT_DIR="$(native "$P0")" node -e 'const r=require(process.argv[1]).readJson(process.argv[2]); process.stdout.write(JSON.stringify(r))' "$R" "$(native "$1")"; }
case "$(rr "$T/plain.json")" in *'"value":{"a":1}'*'"error":null'*) ok "reader: plain file";; *) bad "reader plain: $(rr "$T/plain.json")";; esac
case "$(rr "$T/bom.json")" in *'"value":{"a":1}'*'"error":null'*) ok "reader: a UTF-8 BOM is no error";; *) bad "reader BOM: $(rr "$T/bom.json")";; esac
case "$(rr "$T/u16.json")" in *'"value":{"a":1}'*) ok "reader: UTF-16 LE (PowerShell 5.1 default) is decoded";; *) bad "reader UTF-16: $(rr "$T/u16.json")";; esac
case "$(rr "$T/nothing.json")" in *'"missing":true'*'"error":null'*) ok "reader: a missing file is missing, no error";; *) bad "reader missing: $(rr "$T/nothing.json")";; esac
case "$(rr "$T/comma.json")" in *'"value":null'*'"error":"'*'not valid JSON'*) ok "reader: one comma too many is an error, not an empty file";; *) bad "reader comma: $(rr "$T/comma.json")";; esac
grep -q 'comma.json' "$P0/.claude-state/rules-unreadable.jsonl" 2>/dev/null && ok "reader: the error is recorded for the turn end" || bad "reader: error not recorded"
su() { CLAUDE_PROJECT_DIR="$(native "$P0")" node -e 'process.stdout.write(JSON.stringify(require(process.argv[1]).stillUnreadable()))' "$R"; }
case "$(su)" in *'comma.json'*'not valid JSON'*) ok "stillUnreadable names the broken file";; *) bad "stillUnreadable: $(su)";; esac
printf '{"a": 1}\n' > "$T/comma.json"
case "$(su)" in '[]') ok "stillUnreadable drops a file that reads again";; *) bad "fixed file still listed: $(su)";; esac
[ ! -f "$P0/.claude-state/rules-unreadable.jsonl" ] && ok "the record is gone once nothing is broken" || bad "record left behind"
pj() { CLAUDE_PROJECT_DIR="$(native "$P0")" node -e 'try{require(process.argv[1]).parseJsonFile(process.argv[2]);console.log("NO-THROW")}catch(e){console.log("THROW "+(e.code||e.message))}' "$R" "$(native "$1")"; }
case "$(pj "$T/nothing.json")" in 'THROW ENOENT') ok "parseJsonFile throws ENOENT on a missing file, as JSON.parse(readFileSync) did";; *) bad "parseJsonFile missing: $(pj "$T/nothing.json")";; esac
case "$(pj "$T/bom.json")" in 'NO-THROW') ok "parseJsonFile reads a BOM file";; *) bad "parseJsonFile BOM: $(pj "$T/bom.json")";; esac

# --- mechanism-guard ------------------------------------------------------------------------------------------
P="$T/mg"; mkdir -p "$P/.claude/rules"
printf '[{"pattern": "\\\\bdanger-cmd\\\\b", "was": "the danger command", "instead": "the documented tool"}]\n' > "$T/mg-rules.json"
mg() { # $1 tool, $2 command or file path -> the guard's stdout
  local ti
  if [ "$1" = Bash ]; then ti="{\"command\":$(js "$2")}"; else ti="{\"file_path\":$(js "$2"),\"content\":\"x\"}"; fi
  printf '{"tool_name":"%s","tool_input":%s,"cwd":%s}' "$1" "$ti" "$(js "$(native "$P")")" \
    | HOME="$T/home" USERPROFILE="$T/home" CLAUDE_PROJECT_DIR="$(native "$P")" node "$(native "$ROOT/helpers/mechanism-guard.cjs")" 2>/dev/null
}
cp "$T/mg-rules.json" "$P/.claude/rules/mechanism-rules.json"
case "$(mg Bash 'danger-cmd run')" in *'"permissionDecision":"deny"'*) ok "mechanism-guard control: the rule holds (no BOM)";; *) bad "control did not hold";; esac
bom "$T/mg-rules.json" > "$P/.claude/rules/mechanism-rules.json"
case "$(mg Bash 'danger-cmd run')" in *'"permissionDecision":"deny"'*'the danger command'*) ok "mechanism-guard: a BOM rules file still holds by its rule";; *) bad "mechanism-guard BOM: the rule was lost (pass-through)";; esac
printf '[{"pattern": "x", "was": "y", "instead": "z"},]\n' > "$P/.claude/rules/mechanism-rules.json"
case "$(mg Bash 'danger-cmd run')" in *'"permissionDecision":"deny"'*'cannot be read'*) ok "mechanism-guard: a broken rules file holds with the reason";; *) bad "mechanism-guard broken file: passed silently";; esac
case "$(mg Bash 'ls')" in *'"permissionDecision":"deny"'*) ok "mechanism-guard: a broken rules file holds any command";; *) bad "broken rules: ls passed";; esac
case "$(mg Write "$(native "$P/.claude/rules/mechanism-rules.json")")" in '') ok "mechanism-guard: a Write to the broken file itself passes (the way out)";; *) bad "the repair write was held";; esac
case "$(mg Write "$(native "$P/other.txt")")" in *'"permissionDecision":"deny"'*) ok "mechanism-guard: a Write elsewhere is held while the rules are broken";; *) bad "write elsewhere passed";; esac
: > "$P/.claude/rules/mechanism-rules.json"
case "$(mg Bash 'ls')" in *'"permissionDecision":"deny"'*'cannot be read'*) ok "mechanism-guard: an EMPTY (0-byte) instance rules file holds too - it is there and says nothing";; *) bad "empty instance rules file passed";; esac
rm -f "$P/.claude/rules/mechanism-rules.json"
case "$(mg Bash 'danger-cmd run')" in '') ok "mechanism-guard: no rules file is the quiet state";; *) bad "missing file held";; esac

# The hold is for the instance's OWN rules files only (Windows content review): a file the instance does not own -
# an enabled plugin's mechanism-rules.json, the core submodule's - is recorded and named at the turn end (RULES),
# while every other rule keeps judging. A plugin's broken file used to hold every Bash and Write of the brain, with a
# write into the plugin cache as the only way out.
cp "$T/mg-rules.json" "$P/.claude/rules/mechanism-rules.json"
HM="$T/home"; PL="$T/plugin-cache/suite"; mkdir -p "$PL" "$HM/.claude/plugins"
printf '{"plugins":{"suite@mk":[{"installPath":%s}]}}\n' "$(js "$(native "$PL")")" > "$HM/.claude/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"suite@mk":true}}\n' > "$P/.claude/settings.json"
printf '{"tool":"suite","rules":[{"pattern":"\\\\bsuite-danger\\\\b","was":"the suite shortcut","instead":"the suite tool"}]}\n' > "$PL/mechanism-rules.json"
case "$(mg Bash 'suite-danger go')" in *'"permissionDecision":"deny"'*'the suite shortcut'*) ok "mechanism-guard control: an enabled plugin's rule holds";; *) bad "plugin control did not hold";; esac
printf '{"tool":"suite","rules":[],}\n' > "$PL/mechanism-rules.json"
rm -f "$P/.claude-state/rules-unreadable.jsonl"
case "$(mg Bash 'ls')" in '') ok "mechanism-guard: a broken PLUGIN rules file does not hold an unrelated command";; *) bad "broken plugin file held ls";; esac
case "$(mg Write "$(native "$P/other.txt")")" in '') ok "mechanism-guard: a broken PLUGIN rules file does not hold a Write elsewhere";; *) bad "broken plugin file held a write";; esac
case "$(mg Bash 'danger-cmd run')" in *'"permissionDecision":"deny"'*'the danger command'*) ok "mechanism-guard: beside a broken plugin file the instance rule still judges by its own text";; *) bad "instance rule lost beside a broken plugin file";; esac
grep -q 'suite' "$P/.claude-state/rules-unreadable.jsonl" 2>/dev/null && ok "mechanism-guard: the broken plugin file is recorded for the turn end" || bad "broken plugin file not recorded"
printf '{}\n' > "$P/.claude/settings.json"
rm -f "$P/.claude/rules/mechanism-rules.json" "$P/.claude-state/rules-unreadable.jsonl"
mkdir -p "$P/core"
printf '{"tool":"agent-brain","rules":[{"pattern":"\\\\bcore-danger\\\\b","was":"the core shortcut","instead":"the core tool"}]}\n' > "$P/core/mechanism-rules.json"
case "$(mg Bash 'core-danger go')" in *'"permissionDecision":"deny"'*'the core shortcut'*) ok "mechanism-guard control: the core submodule's rule holds without a plugin";; *) bad "core control did not hold";; esac
printf '{"tool":"agent-brain","rules":[],}\n' > "$P/core/mechanism-rules.json"
case "$(mg Bash 'ls')" in '') ok "mechanism-guard: a broken CORE rules file does not hold an unrelated command (its repair runs through git)";; *) bad "broken core file held ls";; esac
grep -q 'core' "$P/.claude-state/rules-unreadable.jsonl" 2>/dev/null && ok "mechanism-guard: the broken core file is recorded for the turn end" || bad "broken core file not recorded"
mkdir -p "$P/.claude/rules"; printf '{"checks":[]}\n' > "$P/.claude/rules/stop-checks.json"
dout="$(printf '{"session_id":"s"}' | CLAUDE_PROJECT_DIR="$(native "$P")" node "$(native "$ROOT/helpers/stop-dispatcher.cjs")" 2>/dev/null)"
case "$dout" in *'"decision":"block"'*'RULES'*'core/mechanism-rules.json'*) ok "stop dispatcher: the broken core rules file is a RULES block at the turn end";; *) bad "dispatcher did not name the core file: $(printf '%s' "$dout" | head -c 300)";; esac
rm -rf "$P/core" "$P/.claude/rules/stop-checks.json" "$P/.claude-state/rules-unreadable.jsonl"

# --- live-read-gate -------------------------------------------------------------------------------------------
L="$T/lr"; mkdir -p "$L/.claude/rules"
printf 'line 1\nline 2\n' > "$L/ledger.md"
printf '{"domains":[{"name":"net","tools":["^mcp__probenet__"],"required":[{"path":"ledger.md","label":"ledger"}]}]}\n' > "$T/lr.json"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"go"}}' > "$T/lr.jsonl"
lr() { printf '{"tool_name":"%s","tool_input":{},"transcript_path":%s}' "$1" "$(js "$(native "$T/lr.jsonl")")" \
  | CLAUDE_PROJECT_DIR="$(native "$L")" node "$(native "$ROOT/helpers/live-read-gate.cjs")" 2>/dev/null; }
cp "$T/lr.json" "$L/.claude/rules/live-read.json"
case "$(lr mcp__probenet__ping)" in *'"permissionDecision":"deny"'*) ok "live-read-gate control: unread ledger holds (no BOM)";; *) bad "live-read control did not hold";; esac
bom "$T/lr.json" > "$L/.claude/rules/live-read.json"
case "$(lr mcp__probenet__ping)" in *'"permissionDecision":"deny"'*'not read yet'*) ok "live-read-gate: a BOM config still holds by its domain";; *) bad "live-read BOM: domain lost (pass-through)";; esac
printf '{"domains":[],}\n' > "$L/.claude/rules/live-read.json"
case "$(lr mcp__probenet__ping)" in *'"permissionDecision":"deny"'*'cannot be read'*) ok "live-read-gate: a broken config holds with the reason";; *) bad "live-read broken config: passed silently";; esac
rm -f "$L/.claude/rules/live-read.json"
case "$(lr mcp__probenet__ping)" in '') ok "live-read-gate: no config is the quiet state";; *) bad "live-read missing config held";; esac

# --- release-freeze-gate --------------------------------------------------------------------------------------
B="$T/rf"; mkdir -p "$B/.claude-state"
git init -q -b main "$T/core"
git -C "$T/core" remote add origin https://example.invalid/o/agent-brain.git
git -C "$T/core" commit -q --allow-empty -m init
printf '{"version":"9.9.9","repo":"agent-brain","status":"open","operator_word":"\\"cut it\\" 2026-11-29","items":[]}\n' > "$T/scope.json"
rf() { printf '{"tool_name":"Bash","cwd":%s,"tool_input":{"command":"git checkout -b feat/new"}}' "$(js "$(native "$T/core")")" \
  | CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$ROOT/helpers/release-freeze-gate.cjs")" >/dev/null 2>"$T/rf.err"; echo $?; }
cp "$T/scope.json" "$B/.claude-state/release-scope.json"
[ "$(rf)" = 2 ] && ok "release-freeze-gate control: open scope holds a new branch (no BOM)" || bad "release-freeze control did not hold"
bom "$T/scope.json" > "$B/.claude-state/release-scope.json"
[ "$(rf)" = 2 ] && ok "release-freeze-gate: a BOM scope file still holds" || bad "release-freeze BOM: rc 0 (pass-through)"
printf '{"version":"9.9.9",}\n' > "$B/.claude-state/release-scope.json"
rc=$(rf)
[ "$rc" = 2 ] && grep -q 'cannot be read' "$T/rf.err" && ok "release-freeze-gate: an unreadable scope holds with the reason" || bad "release-freeze broken scope: rc $rc"
rm -f "$B/.claude-state/release-scope.json"
[ "$(rf)" = 0 ] && ok "release-freeze-gate: no scope is the normal state" || bad "release-freeze missing scope held"

# --- the lint: no new own reader, the list only shrinks -----------------------------------------------------------
LINT="$ROOT/scripts/json-reader-lint.py"
PYI=python3; "$PYI" -c 'import sys' >/dev/null 2>&1 || PYI=python
"$PYI" "$LINT" >"$T/lint.out" 2>&1 && ok "json-reader-lint: this repo is clean" || bad "json-reader-lint on this repo: $(tail -3 "$T/lint.out")"
LR="$T/lintrepo"; mkdir -p "$LR/helpers" "$LR/scripts"
printf '{"allowed": {"old.cjs": 1}}\n' > "$LR/scripts/json-reader-lint-allow.json"
printf "const fs = require('fs');\nconst a = JSON.parse(fs.readFileSync('a.json', 'utf8'));\n" > "$LR/helpers/old.cjs"
"$PYI" "$LINT" --root "$LR" >/dev/null 2>&1 && ok "json-reader-lint control: a listed reader passes" || bad "listed reader flagged"
printf "const fs = require('fs');\nconst b = JSON.parse(fs.readFileSync('b.json', 'utf8'));\n" > "$LR/helpers/new.cjs"
"$PYI" "$LINT" --root "$LR" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "json-reader-lint: a new own reader is red" || bad "new own reader passed (rc $rc)"
rm -f "$LR/helpers/new.cjs"; printf "const x = 1;\n" > "$LR/helpers/old.cjs"
"$PYI" "$LINT" --root "$LR" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "json-reader-lint: a moved reader must lower the list (shrink-only)" || bad "list not lowered passed (rc $rc)"
printf '{"allowed": ' > "$LR/scripts/json-reader-lint-allow.json"
"$PYI" "$LINT" --root "$LR" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "json-reader-lint: an unreadable list is NOT checked (rc 2), never clean" || bad "unreadable list: rc $rc"

echo
echo "RESULT $p/$n"
[ "$fail" -eq 0 ] && echo "read-rules fixtures: ALL passed" || echo "FAILURE"
exit "$fail"
