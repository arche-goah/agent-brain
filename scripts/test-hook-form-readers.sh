#!/usr/bin/env bash
# test-hook-form-readers.sh - every hook command the core registers is named by the readers of a hook refusal.
#
# WHY (2026-12-08, macOS instance): since the operator-lead preload of 2026-11-26 every core hook runs as
# `node -r "<lead>" "<gate>"`; the one form of where a gate's name sits in a refusal (gate-malfunction.json `gate`) and
# the LABEL of scripts/gate-health.py read only `[node "<gate>"]`, so for twelve days every hook malfunction read
# "a hook" - in the session start's gate-health report and in root-cause-gate. The third case that day of one class: a
# call or output form changed, its readers not moved along. This suite takes the forms from hooks/hooks.json itself,
# so a change of the call form turns it red at once: it names hooks/hooks.json, so core-push-lint --fast runs it
# whenever that file changes (scripts/reader-fixtures.sh), and CI runs it with every fixture suite.
#
# Per PreToolUse / PostToolUse hook (the events whose refusal text carries the hook's command line):
#   1. helpers/gate-label.cjs names an unlabelled timeout of it by its gate file
#   2. scripts/gate-health.py counts the same timeout under that name (gate-malfunction.json `gate`)
#   3. the LABEL of scripts/gate-health.py takes the same name from it
#
# Usage: test-hook-form-readers.sh [--settings <file>]...   each file is a further hook source in the same shape
#   (`{"hooks": {"PreToolUse": [...]}}`: a brain's .claude/settings.json, an installed plugin's hooks/hooks.json);
#   without it only the core's own hooks/hooks.json is read.
set -u
EXTRA=()
while [ $# -gt 0 ]; do
  case "$1" in
    --settings) EXTRA+=("${2:-}"); shift 2 ;;
    *) echo "unknown argument: $1"; exit 2 ;;
  esac
done
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# node and python are native processes: on Windows they get the drive form of a Git Bash path (OS-3)
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
NT="$(native "$T")"; NR="$(native "$ROOT")"
pass=0; fail=0
ok()  { echo "  OK  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL $1"; fail=$((fail + 1)); }
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)

# The hooks under test: command and the gate the readers must name - the last script path of the command, whatever runs
# it (node, python, bash) and whatever stands before it (a preload) or after it (arguments).
SRC=("$NR/hooks/hooks.json")
for f in "${EXTRA[@]:-}"; do [ -n "$f" ] && SRC+=("$(native "$f")"); done
"$PY" -c '
import json, re, sys
out = open(sys.argv[1], "w", encoding="utf-8", newline="\n")
for src in sys.argv[2:]:
    d = json.load(open(src, encoding="utf-8"))
    for ev in ("PreToolUse", "PostToolUse"):
        for m in d.get("hooks", {}).get(ev, []):
            for h in m.get("hooks", []):
                cmd = h.get("command", "")
                if h.get("type", "command") != "command" or not cmd:
                    continue
                paths = re.findall(r"([\w.-]+)\.(?:cjs|mjs|js|py|sh)\b", cmd)
                out.write(ev + "\t" + (paths[-1] if paths else "") + "\t" + cmd + "\n")
' "$NT/hooks.tsv" ${SRC[@]+"${SRC[@]}"} || { echo "  FAIL a hook source is unreadable: ${SRC[*]}"; echo "RESULT 0/1"; exit 1; }
total=$(wc -l < "$T/hooks.tsv" | tr -d ' ')
[ "$total" -gt 0 ] && ok "${#SRC[@]} hook source(s) register $total PreToolUse/PostToolUse hook command(s)" || bad "no hook read from ${SRC[*]}"
# Forms no registered hook has today, each with the gate the readers must name (Windows review of agent-brain#885, ten
# refusal forms fed to the readers): a Windows-native path (no `/` before the name), the preload with native paths,
# a data-file argument after the gate (the gate is the script the runner starts, not the last path in the bracket),
# `cmd /c` in front of the runner, a `bash -c "[ ... ] && ..."` command with a `]` inside the bracket, `node.exe`,
# a dispatcher that takes its gate as an argument, a python hook with an option, and a test in the shell before the
# runner (an instance's own hook, 2026-12-22: every timeout of it read "a hook").
form() { printf 'PreToolUse\t%s\t%s\n' "$1" "$2" >> "$T/hooks.tsv"; }
form file-guard 'node "C:\Users\x\core\helpers\file-guard.cjs"'
form native-gate 'node -r "C:\a\core\hooks\operator-lead.cjs" "C:\a\core\helpers\native-gate.cjs"'
form config-gate 'node "/d/core/helpers/config-gate.cjs" --config "/d/cfg/rules.js"'
form cmd-gate 'cmd /c node "/d/core/helpers/cmd-gate.cjs"'
form test-then-gate 'bash -c "[ -n \"$CLAUDE_PROJECT_DIR\" ] && node \"$CLAUDE_PROJECT_DIR/core/helpers/test-then-gate.cjs\""'
form exe-gate 'node.exe "/d/core/helpers/exe-gate.cjs"'
form render-review-gate 'node "${CLAUDE_PLUGIN_ROOT}/hooks/dispatch.cjs" render-review-gate.cjs'
form held-gate 'find "$CLAUDE_PROJECT_DIR/.claude-state/held" -name "*.held" 2>/dev/null | read -r _ || exit 0; node "$CLAUDE_PROJECT_DIR/scripts/hooks/held-gate.cjs" nudge'
form folder-gate '[ -d "$CLAUDE_PROJECT_DIR/x" ] || exit 0; bash "$CLAUDE_PROJECT_DIR/core/helpers/folder-gate.sh"'
form pr-class 'python3 "$CLAUDE_PROJECT_DIR/scripts/pr-class.py" --hook'
# a second runner behind the gate: a pipe or a fallback (review of #1193); the gate is the first runner's script
form piped-gate 'node "/d/core/helpers/piped-gate.cjs" | python "/d/scripts/log-it.py"'
form first-gate 'node "/d/core/helpers/first-gate.cjs" || node "/d/core/helpers/fallback.cjs"'

# 1. gate-label
node -e '
const fs = require("fs");
const { gateLabel } = require(process.argv[1]);
for (const line of fs.readFileSync(process.argv[2], "utf8").split("\n").filter(Boolean)) {
  const [ev, want, cmd] = line.split("\t");
  const text = `${ev}:Bash hook error: [${cmd}]: timed out; blocking because onFailure is "block"`;
  const got = gateLabel(text, process.argv[3]);
  console.log((want && got === want ? "OK" : "FAIL") + "\t" + (want || "(no gate file in the command)") + "\t" + got);
}' "$NR/helpers/gate-label.cjs" "$NT/hooks.tsv" "$NT" > "$T/label.out"
nl=$(grep -c "^FAIL" "$T/label.out")
[ "$nl" -eq 0 ] && ok "gate-label names every hook by its gate file" \
  || bad "gate-label: $nl hook(s) not named by their gate: $(grep '^FAIL' "$T/label.out" | cut -f2,3 | tr '\t\n' '= ' | cut -c1-300)"

# 2. gate-health counts each hook's timeout under its gate name (two sessions each, the report's threshold)
"$PY" -c '
import json, sys
rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
for s in ("a", "b"):
    with open(sys.argv[2] + "/" + s + ".jsonl", "w", encoding="utf-8", newline="\n") as fh:
        for ev, want, cmd in rows:
            text = ev + ":Bash hook error: [" + cmd + "]: timed out; blocking because onFailure is \"block\""
            fh.write(json.dumps({"type": "user", "message": {"role": "user", "content": [
                {"type": "tool_result", "tool_use_id": "t", "is_error": True, "content": text}]}}) + "\n")
' "$NT/hooks.tsv" "$NT"
"$PY" "$NR/scripts/gate-health.py" --root "$NT" --dir "$NT" --no-cache --all > "$T/health.out" 2>&1
miss=""
while IFS=$'\t' read -r ev want cmd; do
  [ -n "$want" ] || continue
  grep -q "gate-health: $want timed out" "$T/health.out" || miss="$miss $want"
done < "$T/hooks.tsv"
grep -q "gate-health: a hook timed out" "$T/health.out" && miss="$miss (a hook)"
[ -z "$miss" ] && ok "gate-health counts every hook's timeout under its gate name" || bad "gate-health did not name:$miss"

# 3. gate-health LABEL
"$PY" -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("gh", sys.argv[1]); gh = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gh)
bad = []
for l in open(sys.argv[2], encoding="utf-8"):
    ev, want, cmd = l.rstrip("\n").split("\t")
    m = gh.LABEL.match(ev + ":Bash hook error: [" + cmd + "]: timed out")
    got = m.group(1) if m else None
    if not want or got != want:
        bad.append(f"{want or cmd[:40]}={got}")
print(" ".join(bad))
' "$NR/scripts/gate-health.py" "$NT/hooks.tsv" > "$T/lab.out" 2>&1
# \r too: python on Windows ends its (empty) line with CRLF (Windows review of agent-brain#885: RESULT 4/5 there)
[ ! -s "$T/lab.out" ] || [ -z "$(tr -d ' \r\n' < "$T/lab.out")" ] && ok "gate-health LABEL takes every hook's gate name" \
  || bad "gate-health LABEL: $(cut -c1-300 "$T/lab.out")"

# Negative control: the old pattern, which read only [node "<gate>"], misses the preload form - the suite can go red
old='\[node "[^"]*?([\w.-]+)\.(?:cjs|js)"[^\]]*\]'
pre='PreToolUse:Bash hook error: [node -r "$CLAUDE_PROJECT_DIR/core/hooks/operator-lead.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/x-gate.cjs"]: timed out'
"$PY" -c 'import re, sys; sys.exit(0 if re.search(sys.argv[1], sys.argv[2]) is None else 1)' "$old" "$pre" \
  && ok "negative control: the pre-2026-12-08 pattern does not name a preloaded hook" || bad "negative control matched"

echo
echo "RESULT $pass/$((pass + fail))"
[ "$fail" -eq 0 ] && echo "hook-form-readers: all checks passed" || echo "hook-form-readers: FAILURES"
exit "$fail"
