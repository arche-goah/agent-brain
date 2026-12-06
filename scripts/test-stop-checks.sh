#!/usr/bin/env bash
# covers: class-gate stop-verifier diagnose-gate stoppen-gate
#
# Effect proof for the Stop checks that had none. They run bundled behind the
# dispatcher, and a bundled check that stopped firing is invisible: the turn simply
# ends, which is what a satisfied check looks like too.
#
# Both directions per check. The "must stay silent" half carries the weight here —
# these gates interrupt a finished answer, so a false positive costs a whole re-issue.
#
# Usage: bash scripts/test-stop-checks.sh   (exit 0 = all fixtures pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
# ok/bad, the subject and the decision come from the shared fixture library: in the core repo a missing subject is a
# FAIL (measured 2026-11-29: stoppen-gate was looked up under scripts/hooks/, so its two cases were skipped in the core
# on every run), and a block is the decision field; the marker each case names is checked on top.
. "$(dirname "$0")/fixture-lib.sh"

# $1 name, $2 hook path, $3 transcript, $4 block|allow, $5 expected marker (block only)
run_hook() {
  local out hook rc
  hook=$(fixture_find "$2") || { fixture_missing "$1" "$2"; return 0; }
  # Git Bash on Windows: node cannot open /tmp/... - hand it the Windows form (no cygpath elsewhere: as it is)
  local tp; tp=$(cygpath -m "$3" 2>/dev/null || printf '%s' "$3")
  out=$(printf '{"transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$tp" "$ROOT" \
        | CLAUDE_PROJECT_DIR="$ROOT" node "$hook" 2>&1); rc=$?
  if [ "$4" = "block" ]; then
    assert_block "$1" "$out" "$rc"
    case "$out" in *"${5:-}"*) ok "$1 names ${5:-}";; *) bad "$1 does not name ${5:-}: ${out:0:120}";; esac
  else
    assert_silent "$1" "$out" "$rc"
  fi
}

# build a transcript: $1 file, $2 assistant text (json string), $3.. tool_use entries
mk() {
  local f="$1"; shift
  printf '%s\n' '{"message":{"role":"user","content":"frage"}}' > "$f"
  printf '%s\n' "$@" >> "$f"
}

echo "Stop checks:"

# --- class-gate: fires after a turn that changed code, not on doc-only work ---
mk "$T/code.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"fertig"},{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"scripts/hooks/probe.cjs","new_string":"x"}}]}}'
run_hook "class-gate/code turn" core/helpers/class-gate.cjs "$T/code.jsonl" block "CLASS-GATE"
mk "$T/doc.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"notiert"},{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"docs/maintenance/session-log.md","new_string":"x"}}]}}'
run_hook "class-gate/doc turn" core/helpers/class-gate.cjs "$T/doc.jsonl" allow
# answered in advance: a ⚙ line after the last edit passes - before, every code turn showed the
# operator a "Stop hook error" even when the answer was already there (2026-10-12)
mk "$T/answered.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"scripts/hooks/probe.cjs","new_string":"x"}}]}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"fertig.\n\n⚙ built on the writer level, no class elsewhere"}]}}'
run_hook "class-gate/answered in advance" core/helpers/class-gate.cjs "$T/answered.jsonl" allow
# ... but an edit AFTER the ⚙ line reopens it
mk "$T/reopened.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"⚙ writer level, no class"},{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"scripts/hooks/probe.cjs","new_string":"x"}}]}}'
run_hook "class-gate/edit after the answer" core/helpers/class-gate.cjs "$T/reopened.jsonl" block "CLASS-GATE"
# Every change names its level (2026-10-19): a ⚙ line without it is no answer
mk "$T/nolevel.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"scripts/hooks/probe.cjs","new_string":"x"}}]}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"⚙ no class"}]}}'
run_hook "class-gate/⚙ line without a level" core/helpers/class-gate.cjs "$T/nolevel.jsonl" block "on which level"
# A git checkout under a temp folder is WORK (a core PR worktree), a loose temp file is not.
# Native paths: on Windows the temp folder is ...\Temp\..., which the gate knows as temp too.
NT=$(cygpath -m "$T" 2>/dev/null || printf '%s' "$T")
mkdir -p "$T/wt/scripts" "$T/loose"; printf 'gitdir: /elsewhere\n' > "$T/wt/.git"
mk "$T/worktree.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"'"$NT"'/wt/scripts/x.py","new_string":"x"}}]}}'
run_hook "class-gate/code in a temp worktree" core/helpers/class-gate.cjs "$T/worktree.jsonl" block "CLASS-GATE"
mk "$T/loose.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"'"$NT"'/loose/x.py","new_string":"x"}}]}}'
run_hook "class-gate/loose temp file" core/helpers/class-gate.cjs "$T/loose.jsonl" allow
mk "$T/wtdoc.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"'"$NT"'/wt/README.md","new_string":"x"}}]}}'
run_hook "class-gate/doc in a temp worktree" core/helpers/class-gate.cjs "$T/wtdoc.jsonl" allow
# rule and gate data is behaviour, other JSON stays docs
mk "$T/ruledata.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":".claude/rules/stop-checks.json","new_string":"x"}}]}}'
run_hook "class-gate/rule data json" core/helpers/class-gate.cjs "$T/ruledata.jsonl" block "CLASS-GATE"
mk "$T/plainjson.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"docs/data/table.json","new_string":"x"}}]}}'
run_hook "class-gate/plain json" core/helpers/class-gate.cjs "$T/plainjson.jsonl" allow
# the harness wiring is behaviour too: a permission rule dropped from settings.json never asked
# whether the core template had the same hole (2026-10-21)
mk "$T/settings.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":".claude/settings.json","new_string":"x"}}]}}'
run_hook "class-gate/settings.json" core/helpers/class-gate.cjs "$T/settings.jsonl" block "core PR"
# native path form, as the harness writes it: Git Bash's /tmp/... form of a checkout under the
# Windows temp dir resolves to nothing in node, the gate read a loose temp file (2026-10-21, Windows)
ROOT_NATIVE=$(cygpath -m "$ROOT" 2>/dev/null || printf '%s' "$ROOT")
mk "$T/mcp.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"'"$ROOT_NATIVE"'/.mcp.json","new_string":"x"}}]}}'
run_hook "class-gate/.mcp.json (absolute)" core/helpers/class-gate.cjs "$T/mcp.jsonl" block "CLASS-GATE"
mk "$T/settingsdoc.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"docs/settings.json","new_string":"x"}}]}}'
run_hook "class-gate/a settings.json outside .claude is data" core/helpers/class-gate.cjs "$T/settingsdoc.jsonl" allow
# the level in the operator's language comes from instance data, never from the core
need_subject CG helpers/class-gate.cjs
if [ -n "$CG" ]; then
  mkdir -p "$T/brain/.claude/rules"; printf '{"level_patterns": ["\\\\bzorbalevel\\\\b"]}\n' > "$T/brain/.claude/rules/class-gate.json"
  mk "$T/de.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","id":"e1","input":{"file_path":"scripts/hooks/probe.cjs","new_string":"x"}}]}}' '{"message":{"role":"assistant","content":[{"type":"text","text":"⚙ zorbalevel holds now"}]}}'
  tp=$(cygpath -m "$T/de.jsonl" 2>/dev/null || printf '%s' "$T/de.jsonl")
  out=$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$tp" | CLAUDE_PROJECT_DIR="$NT/brain" node "$CG" 2>&1)
  [ -z "$out" ] && ok "class-gate/level word from instance data allows" || bad "class-gate/instance level word: ${out:0:120}"
  out=$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$tp" | CLAUDE_PROJECT_DIR="$NT/nobrain" node "$CG" 2>&1)
  assert_block "class-gate/same line without the data (discriminator)" "$out" $?
fi

# --- stop-verifier: only markers THIS turn wrote count -----------------------
# The marker word is assembled so this fixture file does not contain it literally —
# same reason the hook itself does it: a test that trips its own subject is useless.
M="TO""DO"
# The gate reads the file too (a marker counts only while it is still there): real files.
NT=$(cygpath -m "$T" 2>/dev/null || printf '%s' "$T")
mkdir -p "$T/sv"; printf '# %s: spaeter\n' "$M" > "$T/sv/x.py"
mk "$T/marker.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"gebaut"},{"type":"tool_use","name":"Write","id":"w1","input":{"file_path":"'"$NT"'/sv/x.py","content":"# '"$M"': spaeter"}}]}}'
run_hook "stop-verifier/unfinished marker" core/helpers/stop-verifier.cjs "$T/marker.jsonl" block "INCOMPLETE"
mk "$T/clean.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"gebaut"},{"type":"tool_use","name":"Write","id":"w1","input":{"file_path":"'"$NT"'/sv/x.py","content":"print(1)"}}]}}'
run_hook "stop-verifier/clean code" core/helpers/stop-verifier.cjs "$T/clean.jsonl" allow
# Written this turn, then removed again in the same turn (2026-10-19: it kept blocking every
# turn end of a long autonomous stretch): the file no longer has it -> allow.
printf 'print(1)\n' > "$T/sv/y.py"
mk "$T/removed.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","id":"w1","input":{"file_path":"'"$NT"'/sv/y.py","content":"# '"$M"': spaeter"}},{"type":"tool_use","name":"Edit","id":"e2","input":{"file_path":"'"$NT"'/sv/y.py","new_string":"print(1)"}}]}}'
run_hook "stop-verifier/marker written then removed" core/helpers/stop-verifier.cjs "$T/removed.jsonl" allow
mk "$T/gone.jsonl" '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","id":"w1","input":{"file_path":"'"$NT"'/sv/deleted.py","content":"# '"$M"': spaeter"}}]}}'
run_hook "stop-verifier/marker in a file that no longer exists" core/helpers/stop-verifier.cjs "$T/gone.jsonl" allow

# --- diagnose-gate: a tool reported a failure and no log was read ------------
mk "$T/fail.jsonl" \
  '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","id":"b1","input":{"command":"ping x"}}]}}' \
  '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"b1","content":"ERROR: connection timeout"}]}}' \
  '{"message":{"role":"assistant","content":[{"type":"text","text":"The device does not answer because the port is down."}]}}'
run_hook "diagnose-gate/tool failure" core/helpers/diagnose-gate.cjs "$T/fail.jsonl" block "DIAGNOSE-GATE"
mk "$T/nofail.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"All green, value from the log."}]}}'
run_hook "diagnose-gate/no failure" core/helpers/diagnose-gate.cjs "$T/nofail.jsonl" allow
# (more cases, the instance data and the cooldown: scripts/test-diagnose-gate.sh)

# --- stoppen-gate: a closing permission question is a disguised stop ---------
# English: the core keeps English built-ins, a language is instance data (the German sentence this case had could
# never block in the core, which nobody saw while the case was skipped).
mk "$T/ask.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"The setup stands. Should I proceed with the merge?"}]}}'
run_hook "stoppen-gate/closing question" core/helpers/stoppen-gate.cjs "$T/ask.jsonl" block "STOPPEN-GATE"
mk "$T/report.jsonl" '{"message":{"role":"assistant","content":[{"type":"text","text":"Aufbau steht, gemessen und berichtet."}]}}'
run_hook "stoppen-gate/plain report" core/helpers/stoppen-gate.cjs "$T/report.jsonl" allow

# --- reconnect: a reload asked of the human without a waiter -----------------
# The instance's reconnect-gate is absorbed by watch-gate case (c) in the core (instance
# wording: `reload_ask_patterns` in .claude/rules/watch-gate.json); its cases stand in
# scripts/test-watch-gate.sh.

# (umlaut-gate: an instance gate under scripts/hooks/, never part of the core - its two cases were skipped in every
# layout this suite runs in, so they measured nothing and are gone; the instance that keeps the gate keeps its cases.)

echo
fixture_end
