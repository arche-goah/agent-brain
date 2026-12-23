#!/usr/bin/env bash
# covers: pretool-dispatcher hook-exit hook-timing operator-lead
# Fixture for helpers/pretool-dispatcher.cjs - the ONE PreToolUse hook that runs the core's gates in one node process.
# Must hold (the conditions agreed with the macOS instance, 2026-12-09): every gate whose matcher fits runs, in row
# order, first deny wins (exit 2 with its stderr, or the gate's JSON byte for byte); a gate with onFailure block that
# throws, exits otherwise or runs past its timeout is a deny naming it, one without it passes as before; the operator's
# lead line comes once; each gate sees its own argv, stdin and require.main, and its hookExit ends only itself; the
# timing log gets a start and an end per gate (a timeout: no end); an unreadable gate list holds every call. And the
# shipped wiring: hooks.json has the dispatcher as its only PreToolUse hook, with the sum of the gates' timeouts.
# Usage: bash scripts/test-pretool-dispatcher.sh   (exit 0 = pass)
set -u
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject D helpers/pretool-dispatcher.cjs
need_subject HX helpers/hook-exit.cjs
need_subject OL hooks/operator-lead.cjs
need_subject HT hooks/hook-timing.cjs
need_subject OLINES helpers/operator-lines.cjs
need_subject GATES hooks/pretool-gates.json
need_subject HJ hooks/hooks.json
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# A fake core: the dispatcher and what it loads, plus probe gates; the project root is $T (core/ under it).
mkdir -p "$T/core/helpers" "$T/core/hooks" "$T/.claude/rules"
cp "$D" "$HX" "$OLINES" "$T/core/helpers/"; cp "$OL" "$HT" "$T/core/hooks/"
P="$T/core/helpers"
deny_gate() { printf 'setTimeout(() => process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:%s}})+"\\n"), %s);\n' "$2" "${3:-0}" > "$P/$1"; }
deny_gate deny-a.cjs '"A says no"'
deny_gate deny-b.cjs '"B says no"' 300
deny_gate mark.cjs '"PROBE-MARK: the probe held it"'
printf 'process.stderr.write("E2 reason\\n"); process.exit(2);\n' > "$P/exit2.cjs"
printf 'throw new Error("probe crash");\n' > "$P/crash.cjs"
printf 'setTimeout(() => {}, 20000);\n' > "$P/slow.cjs"
printf 'setTimeout(() => {}, 1000);\n' > "$P/second.cjs"
printf '\n' > "$P/quiet.cjs"
printf 'process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:"ask why"}})+"\\n");\n' > "$P/ask.cjs"
printf 'process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:"ctx one"}})+"\\n");\n' > "$P/ctx.cjs"
printf 'process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:"ctx two"}})+"\\n");\n' > "$P/ctx2.cjs"
# what a gate sees: its argv, require.main, the payload on stdin; ends through hookExit (must end only itself)
printf '%s\n' "let d='';process.stdin.on('data',(c)=>{d+=c;});process.stdin.on('end',()=>{" \
  "process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:'PreToolUse',additionalContext:JSON.stringify({argv:process.argv.slice(2),main:require.main===module,tool:JSON.parse(d).tool_name})}})+'\\n');" \
  "require('./hook-exit.cjs').exit(0);});" > "$P/argv.cjs"
printf '{"lines": {"PROBE-MARK": "Ein Satz vorne."}}\n' > "$T/.claude/rules/operator-lines.json"

# cfg '<matcher>;<file>;<timeout>;<block>;<args>' ... -> the fake core's gate list
cfg() {
  node -e '
const rows = process.argv.slice(1).map((r) => { const [m, f, t, b, a] = r.split(";");
  const h = { type: "command", command: `node -r "$CLAUDE_PROJECT_DIR/core/hooks/operator-lead.cjs" "$CLAUDE_PROJECT_DIR/core/helpers/${f}"${a ? " " + a : ""}`, timeout: Number(t) };
  if (b === "block") h.onFailure = "block"; return { matcher: m, hooks: [h] }; });
require("fs").writeFileSync(process.env.GF, JSON.stringify({ hooks: { PreToolUse: rows } }));' "$@"
}
export GF="$(native "$T/core/hooks/pretool-gates.json")"
LOG="$T/.claude-state/hook-timing/timing.jsonl"
call() { # call <tool> -> sets out, err, rc
  local in; in=$(printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"command":"ls"}}' "$1")
  out="$(printf '%s' "$in" | CLAUDE_PROJECT_DIR="$(native "$T")" node -r "$(native "$T/core/hooks/operator-lead.cjs")" "$(native "$T/core/helpers/pretool-dispatcher.cjs")" 2>"$T/err")"; rc=$?
  err="$(cat "$T/err")"
}

# 1. first deny in ROW order wins, even when it answers later
cfg 'Bash;deny-b.cjs;10;block' 'Bash;deny-a.cjs;10;block'; call Bash
assert_block "two denying gates" "$out" "$rc"
[[ "$out" == *'B says no'* && "$out" != *'A says no'* ]] && ok "the first row's deny wins, the later one is not mixed in" || bad "order: $out"

# 2. matchers as the harness reads them
cfg 'Write;deny-a.cjs;10;block'; call Bash; assert_silent "a gate whose matcher names another tool" "$out" "$rc"
cfg 'Edit;deny-a.cjs;10;block'; call NotebookEdit; assert_silent "a plain name list is exact (Edit is not NotebookEdit)" "$out" "$rc"
cfg 'Bash|PowerShell;deny-a.cjs;10;block'; call PowerShell; assert_block "an exact name list fires on each of its names" "$out" "$rc"
cfg 'mcp__.*;deny-a.cjs;10;block'; call mcp__td__write; assert_block "a regex matcher" "$out" "$rc"
call Read; assert_silent "a regex matcher that does not fit" "$out" "$rc"
cfg '.*;deny-a.cjs;10;block'; call Glob; assert_block "the matcher .* fires on every tool" "$out" "$rc"

# 2b. record mode per instance: only a row marked recordable, only while the instance names it, always written first
recordable() { node -e 'const f=process.env.GF,d=JSON.parse(require("fs").readFileSync(f,"utf8"));d.hooks.PreToolUse[0].hooks[0].recordable=true;require("fs").writeFileSync(f,JSON.stringify(d));'; }
GM="$T/.claude/rules/gate-modes.json"; GR="$T/.claude-state/gate-records.jsonl"
cfg 'Bash;deny-a.cjs;10;block'; recordable; call Bash; assert_block "a recordable gate holds while no instance file names it" "$out" "$rc"
printf '{"record":{"deny-a.cjs":"test"}}\n' > "$GM"; call Bash; assert_silent "a recordable gate the instance set to record" "$out" "$rc"
grep -q '"gate":"deny-a.cjs".*"reason":"A says no"' "$GR" && ok "  ... its hold is in the record with its reason" || bad "record: $(cat "$GR" 2>&1)"
cfg 'Bash;deny-a.cjs;10;block' 'Bash;deny-b.cjs;10;block'; recordable; call Bash
[[ "$out" == *'B says no'* ]] && ok "  ... the next gate's deny still holds" || bad "second gate: $out"
cfg 'Bash;deny-a.cjs;10;block'; call Bash; assert_block "a gate not marked recordable holds although the file names it" "$out" "$rc"
cfg 'Bash;deny-a.cjs;10;block'; recordable; rm -f "$GR"; mkdir "$GR"; call Bash; assert_block "a hold that cannot be recorded stays a hold" "$out" "$rc"; rmdir "$GR"
printf '{broken' > "$GM"; call Bash; assert_block "an unreadable gate-modes.json switches nothing" "$out" "$rc"; rm -f "$GM"
m="$(node -e 'const g=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(g.hooks.PreToolUse.flatMap(x=>x.hooks).filter(h=>h.recordable).map(h=>h.command.match(/([\w-]+)\.cjs"( --\w+)?$/)[0]).join("|"))' "$(native "$GATES")")"
[ "$m" = 'root-cause-gate.cjs" --pre|conditional-order-gate.cjs"' ] && ok "shipped: exactly the two form gates are recordable, no safety gate" || bad "recordable rows: $m"

# 3. exit 2: the gate's stderr is the reason, the dispatcher exits 2 with it
cfg 'Bash;quiet.cjs;10;block' 'Bash;exit2.cjs;10;block' 'Bash;deny-a.cjs;10;block'; call Bash
assert_block "a gate that exits 2" "$out" "$rc"
[ "$rc" = 2 ] && [ "$err" = "E2 reason" ] && ok "exit 2 passes on with exactly the gate's stderr" || bad "exit2: rc=$rc err='$err' out='$out'"

# 4./5. fail closed only where the row says so
cfg 'Bash;crash.cjs;10;block'; call Bash
assert_block "a gate with onFailure block that throws" "$out" "$rc"
[[ "$out" == *'crash.cjs'*'onFailure is block'* ]] && ok "the crash deny names the gate" || bad "crash reason: $out"
cfg 'Bash;crash.cjs;10;'; call Bash
assert_allow "a gate without onFailure block that throws (fails open, as before)" "$out" "$rc"
[[ "$err" == *'crash.cjs'*'not blocking'* ]] && ok "its failure is still named on stderr" || bad "crash note: '$err'"
s=$(date +%s); cfg 'Bash;slow.cjs;1;block'; call Bash; took=$(( $(date +%s) - s ))
assert_block "a gate with onFailure block past its timeout" "$out" "$rc"
[[ "$out" == *'slow.cjs timed out after 1 s'* ]] && [ "$took" -lt 8 ] && ok "the timeout deny names the gate and comes at its limit" || bad "timeout: ${took}s $out"
cfg 'Bash;slow.cjs;1;'; call Bash; assert_allow "a gate without onFailure block past its timeout" "$out" "$rc"
[[ "$out" == *'slow.cjs timed out'* ]] && ok "  ... its failure is named to the agent (additionalContext), not only on stderr" || bad "fail-open note: $out"
# AA-15: a failing block gate with a subject holds only calls in it; any other call passes, the malfunction named
subj() { node -e 'const f=process.env.GF,d=JSON.parse(require("fs").readFileSync(f,"utf8"));d.hooks.PreToolUse[0].hooks[0].failClosedOn=process.argv[1];require("fs").writeFileSync(f,JSON.stringify(d));' "$1"; }
cfg 'Bash;crash.cjs;10;block'; subj '\bgh\s+pr\s+merge\b'; call Bash
assert_allow "a crashing block gate with failClosedOn, call outside its subject (ls)" "$out" "$rc"
[[ "$out" == *'MALFUNCTION, not a verdict'*'crash.cjs'* ]] && ok "  ... the malfunction is named in additionalContext" || bad "malfunction note: $out"
callc() { local in; in=$(printf '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s"}}' "$1")
  out="$(printf '%s' "$in" | CLAUDE_PROJECT_DIR="$(native "$T")" node -r "$(native "$T/core/hooks/operator-lead.cjs")" "$(native "$T/core/helpers/pretool-dispatcher.cjs")" 2>"$T/err")"; rc=$?; }
callc 'gh pr merge 5 --squash'; assert_block "the same gate on a call in its subject (gh pr merge) stays closed" "$out" "$rc"
cfg 'Bash;slow.cjs;1;block'; subj '\bgit\b'; callc 'ls -la'
assert_allow "a block gate past its timeout, call outside its subject" "$out" "$rc"
cfg 'Bash;crash.cjs;10;block'; subj '(['; call Bash; assert_block "an unreadable subject regex holds, as before the field" "$out" "$rc"
# record mode records verdicts only (review of #1156): a crash or a timeout of a recorded gate stays a malfunction
printf '{"record":{"crash.cjs":"test","slow.cjs":"test"}}\n' > "$GM"; rm -f "$GR"
cfg 'Bash;crash.cjs;10;block'; recordable; subj '\bgit\b'; callc 'ls -la'
assert_allow "a crash in record mode, call outside the gate's subject" "$out" "$rc"
[[ "$out" == *'MALFUNCTION, not a verdict'*'crash.cjs'* ]] && ok "  ... the malfunction is still named" || bad "malfunction note in record mode: '$out'"
callc 'git push'; assert_block "a crash in record mode, call in the gate's subject, stays closed" "$out" "$rc"
cfg 'Bash;slow.cjs;1;block'; recordable; subj '\bgit\b'; callc 'git push'
assert_block "a timeout in record mode, call in the gate's subject, stays closed" "$out" "$rc"
[ ! -e "$GR" ] && ok "  ... and none of them is counted as a hold" || bad "malfunction recorded: $(cat "$GR")"
rm -f "$GM"
# review of #1072: the SHIPPED subjects, read on the raw command (not its JSON text), cover what each gate's own reader
# reads - multi-line (LF, CRLF), gh.exe and the PowerShell call form, git commit -m, a quoted -C path, the external set,
# a script run; and a call outside stays outside. A crashing block gate gets the real row's failClosedOn.
realsubj() { node -e 'const fs=require("fs"),g=JSON.parse(fs.readFileSync(process.argv[1],"utf8")),f=process.env.GF,d=JSON.parse(fs.readFileSync(f,"utf8"));
let s=null;for(const grp of g.hooks.PreToolUse)for(const h of grp.hooks)if(h.command.includes("/"+process.argv[2]+".cjs"))s=h.failClosedOn;
if(typeof s!=="string"){console.error("no failClosedOn for "+process.argv[2]);process.exit(1);}
d.hooks.PreToolUse[0].hooks[0].failClosedOn=s;fs.writeFileSync(f,JSON.stringify(d));' "$(native "$GATES")" "$1"; }
callj() { # callj <tool> <command> - the payload built by JSON.stringify, so newlines and quotes are real
  local in; in="$(node -e 'process.stdout.write(JSON.stringify({session_id:"s1",hook_event_name:"PreToolUse",tool_name:process.argv[1],tool_input:process.argv[1]==="Agent"?{prompt:process.argv[2]}:{command:process.argv[2]}}))' "$1" "$2")"
  out="$(printf '%s' "$in" | CLAUDE_PROJECT_DIR="$(native "$T")" node -r "$(native "$T/core/hooks/operator-lead.cjs")" "$(native "$T/core/helpers/pretool-dispatcher.cjs")" 2>"$T/err")"; rc=$?; }
LF=$'\n'; CRLF=$'\r\n'
held() { cfg "$1;crash.cjs;10;block"; realsubj "$2"; callj "$1" "$3"; assert_block "$2 subject holds: $4" "$out" "$rc"; }
passed() { cfg "$1;crash.cjs;10;block"; realsubj "$2"; callj "$1" "$3"; assert_allow "$2 subject passes: $4" "$out" "$rc"; }
held Bash merge-request-gate "ls${LF}gh pr merge 5" "multi-line, gh on its own line (LF)"
held Bash merge-request-gate "ls${CRLF}gh pr merge 5" "multi-line, gh on its own line (CRLF)"
held Bash merge-request-gate 'gh.exe pr merge 5' "gh.exe pr merge"
held PowerShell merge-request-gate '& "C:\Program Files\GitHub CLI\gh.exe" pr merge 5' "PowerShell & \"...\\gh.exe\" pr merge"
held Bash pr-close-gate 'gh.exe pr close 5' "gh.exe pr close"
held Bash content-review-gate "echo a${LF}gh pr merge 5" "multi-line gh pr merge"
held Bash content-review-gate 'git commit -m "x"' "git commit (its own model-floor check reads git)"
held Bash public-text-guard 'git commit -m "a message" -- a.md' "git commit -m (its own trigger)"
held Bash public-text-guard "cd x${LF}git tag -a v1 -m note" "multi-line git tag -m"
held Bash public-text-guard 'bash post.sh' "a script run (the guard reads the script's body)"
held Bash instance-key-gate 'X=1 ./post' "a directly run script path"
held PowerShell instance-key-gate 'pwsh -File post.ps1' "a PowerShell script run"
held Bash conditional-order-gate 'git -C "D:/my repo" push origin HEAD' "git -C with a spaced, quoted path"
# a writing gh api call (EXTERNAL: any method but GET); the merge endpoint itself cannot stand in a shell line here -
# mechanism-guard refuses a raw-API merge pattern in any command text, so the case uses another PUT endpoint
held Bash conditional-order-gate 'gh api -X PUT repos/o/r/topics' "gh api -X PUT"
held Bash conditional-order-gate 'gh pr comment 5 --body x' "gh pr comment"
held Bash conditional-order-gate 'gh issue create --title x' "gh issue create"
held Bash conditional-order-gate 'claude -p "summarise"' "claude -p"
held Bash conditional-order-gate "echo a${CRLF}git push" "multi-line git push (CRLF)"
held Bash shared-working-copy-guard "echo a${LF}git push" "multi-line git write (LF)"
held Bash release-freeze-gate "echo a${LF}git push origin main" "multi-line git push"
held Bash merge-request-gate "printf 'set -e\ngh pr merge 5\n' > m.sh; bash m.sh" "gh behind a written \\n (printf)"
held Bash content-review-gate "bash -c \$'set -e\tgh pr merge 5'" "gh behind a written \\t (\$'...')"
held PowerShell merge-request-gate '"a`ngh pr merge 5" | iex' "gh behind a PowerShell line break"
held Bash release-freeze-gate "printf 'x\ngit push origin main' | sh" "git behind a written \\n"
passed Bash merge-request-gate "printf 'length\nright\n' > notes.md" "words that only hold the letters gh"
passed Bash merge-request-gate 'ls C:\\neigh\\tough' "a Windows path whose folders start with n and t"
passed Bash conditional-order-gate 'ls -la' "ls (outside)"
passed Bash merge-request-gate "ls${LF}cat notes.md" "a multi-line read without gh"
passed Bash public-text-guard 'ls -la' "ls (outside)"
passed Agent conditional-order-gate 'look up the merge rules' "an Agent call (no external effect; named in the PR body)"
# review of #1072 (follow-up): Bash's `description` is no part of the subject - a call described with "git" or "gh"
# whose command is outside passes; a directly run quoted path with a space in its first segment is a script run
calld() { local in; in="$(node -e 'process.stdout.write(JSON.stringify({session_id:"s1",hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:process.argv[1],description:process.argv[2]}}))' "$1" "$2")"
  out="$(printf '%s' "$in" | CLAUDE_PROJECT_DIR="$(native "$T")" node -r "$(native "$T/core/hooks/operator-lead.cjs")" "$(native "$T/core/helpers/pretool-dispatcher.cjs")" 2>"$T/err")"; rc=$?; }
cfg "Bash;crash.cjs;10;block"; realsubj merge-request-gate; calld 'ls -la' 'list files before the gh pr merge'
assert_allow "merge-request-gate subject passes: a description naming gh, command outside" "$out" "$rc"
cfg "Bash;crash.cjs;10;block"; realsubj merge-request-gate; calld 'gh pr merge 5' 'merge it'
assert_block "merge-request-gate subject holds: the command itself (control)" "$out" "$rc"
held Bash instance-key-gate '"my scripts/post" --go' "a quoted relative path with a space, run directly"
held Bash public-text-guard "'my scripts/post'" "a single-quoted relative path with a space, run directly"
cfg 'Bash;nope.cjs;10;block'; call Bash; assert_block "a row whose script is missing, with onFailure block" "$out" "$rc"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash x.sh","timeout":5,"onFailure":"block"}]}]}}' > "$T/core/hooks/pretool-gates.json"
call Bash; assert_block "a row that is no node command, with onFailure block" "$out" "$rc"

# 6./7. answers: one passes byte for byte, several merge (ask first, every context kept)
cfg 'Bash;ctx.cjs;10;'; call Bash
[ "$out" = "$(node "$(native "$P/ctx.cjs")")" ] && ok "a single answer is passed on byte for byte" || bad "single: $out"
cfg 'Bash;ctx.cjs;10;' 'Bash;ask.cjs;10;block' 'Bash;ctx2.cjs;10;'; call Bash
assert_block "an ask among other answers (ask is a hold in the fixture's reading)" "$out" "$rc"
node -e 'const o=JSON.parse(process.argv[1]).hookSpecificOutput;process.exit(o.permissionDecision==="ask"&&o.permissionDecisionReason==="ask why"&&o.additionalContext==="ctx one\n\nctx two"?0:1)' "$out" \
  && ok "merged: the ask, its reason and both contexts in row order" || bad "merge: $out"

# 8. each gate's own argv, require.main, stdin; its hookExit ends only itself
cfg 'Bash;argv.cjs;10;block;--pre x'; call Bash
node -e 'const c=JSON.parse(JSON.parse(process.argv[1]).hookSpecificOutput.additionalContext);process.exit(c.argv.join(" ")==="--pre x"&&c.main===true&&c.tool==="Bash"?0:1)' "$out" \
  && ok "a gate sees its argv, require.main === module and the payload" || bad "argv: $out"
cfg 'Bash;argv.cjs;10;block' 'Bash;deny-a.cjs;10;block'; call Bash
[[ "$out" == *'A says no'* ]] && ok "a gate's hookExit ends that gate, not the dispatcher" || bad "hookExit: $out"

# 9. the operator's lead line once, not twice
cfg 'Bash;mark.cjs;10;block'; call Bash
node -e 'const r=JSON.parse(process.argv[1]).hookSpecificOutput.permissionDecisionReason;process.exit(r==="Ein Satz vorne.\nPROBE-MARK: the probe held it"?0:1)' "$out" \
  && ok "the operator-lead sentence stands once in front of the hold" || bad "lead: $out"

# 10. timing per gate; parallel, not one after the other
rm -f "$LOG"; cfg 'Bash;second.cjs;10;' 'Bash;second.cjs;10;' 'Bash;second.cjs;10;'; call Bash
# the dispatcher's own run time from its timing line (one after the other would be >= 3000 ms)
took=$(node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter((x)=>/"hook":"pretool-dispatcher.cjs","ev":"end"/.test(x));process.stdout.write(String(l.length?JSON.parse(l[0]).ms:-1))' "$(native "$LOG")")
[ "$took" -ge 1000 ] && [ "$took" -lt 2900 ] && ok "three 1 s gates run side by side (${took} ms)" || bad "not parallel: ${took} ms"
n_s=$(grep -ac '"hook":"second.cjs","ev":"start"' "$LOG"); n_e=$(grep -ac '"hook":"second.cjs","ev":"end".*"via":"pretool-dispatcher.cjs"' "$LOG")
[ "$n_s" = 3 ] && [ "$n_e" = 3 ] && ok "a start and an end line per gate, marked via the dispatcher" || bad "timing lines: $n_s/$n_e $(cat "$LOG")"
grep -aq '"hook":"pretool-dispatcher.cjs","ev":"end"' "$LOG" && ok "the dispatcher's own run ends its line (hookExit runs the exit listeners)" || bad "dispatcher end line missing"
cfg 'Bash;slow.cjs;1;block'; call Bash
rep="$(node "$(native "$T/core/hooks/hook-timing.cjs")" --report "$(native "$LOG")")"
printf '%s' "$rep" | grep -aq '^slow.cjs: runs 1, unfinished 1' && ok "a gate stopped at its timeout counts as unfinished" || bad "report: $rep"

# 10b. a gh call reaches every gate in one order, whatever stands in front of the subcommand (2026-12-23); any other command
# byte for byte, and without the reader the text as it was written
printf '%s\n' "let d='';process.stdin.on('data',(c)=>{d+=c;});process.stdin.on('end',()=>{process.stdout.write(JSON.stringify({hookSpecificOutput:{hookEventName:'PreToolUse',additionalContext:'SAW '+JSON.parse(d).tool_input.command}})+'\\n');});" > "$P/saw.cjs"
saw() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" | CLAUDE_PROJECT_DIR="$(native "$T")" node "$(native "$T/core/helpers/pretool-dispatcher.cjs")" 2>/dev/null; }
cfg 'Bash;saw.cjs;10;block'
case "$(saw 'gh -R o/r pr merge 5')" in *"SAW gh -R o/r pr merge 5"*) ok "no reader beside the dispatcher: the gate still runs, on the text as written" ;; *) bad "no reader: $(saw 'gh -R o/r pr merge 5')" ;; esac
cp "$ROOT/helpers/published-text.cjs" "$P/"
case "$(saw 'gh -R o/r pr merge 5 --squash')" in *"SAW gh pr merge 5 -R o/r --squash"*) ok "gh -R o/r pr merge 5: the gate sees gh pr merge 5" ;; *) bad "gh order: $(saw 'gh -R o/r pr merge 5 --squash')" ;; esac
case "$(saw 'grep -R x .  &&  gh pr list')" in *"SAW grep -R x .  &&  gh pr list"*) ok "another command reaches it unchanged (control)" ;; *) bad "unchanged: $(saw 'grep -R x .  &&  gh pr list')" ;; esac

# 11. no readable gate list: every call is held
printf '{ broken' > "$T/core/hooks/pretool-gates.json"; call Read
assert_block "an unreadable gate list" "$out" "$rc"

# 12. the shipped wiring
node -e '
const [hj, gf] = process.argv.slice(1).map((f) => JSON.parse(require("fs").readFileSync(f, "utf8")));
const pre = hj.hooks.PreToolUse; const h = pre.length === 1 && pre[0].hooks.length === 1 ? pre[0].hooks[0] : {};
let sum = 0; for (const g of gf.hooks.PreToolUse) for (const r of g.hooks) sum += r.timeout;
const ok = pre[0].matcher === ".*" && /pin-guard\.cjs/.test(h.command) && /pretool-dispatcher\.cjs/.test(h.command) && h.timeout === sum && h.onFailure === "block";
process.stdout.write(`${ok} ${sum}`);' "$(native "$HJ")" "$(native "$GATES")" > "$T/w"
[[ "$(cat "$T/w")" == true* ]] && ok "hooks.json: the dispatcher is the one PreToolUse hook, timeout = sum of the gates ($(cut -d' ' -f2 "$T/w") s), onFailure block" || bad "hooks.json wiring: $(cat "$T/w")"
# every row parses, and its preload and script are files this core ships ("<P>/core" stands for the brain's core/)
bad_rows="$(node -e '
const { parseCommand } = require(process.argv[1]); const fs = require("fs");
const g = JSON.parse(fs.readFileSync(process.argv[2], "utf8")); const out = [];
const here = (p) => p.replace("<P>/core", process.argv[3]);
for (const grp of g.hooks.PreToolUse) for (const h of grp.hooks) {
  const c = parseCommand(h.command, { CLAUDE_PROJECT_DIR: "<P>" });
  if (!c || !fs.existsSync(here(c.script)) || !c.preload.every((p) => fs.existsSync(here(p))) || !(h.timeout > 0)) out.push(h.command);
}
process.stdout.write(out.join("\n"));' "$(native "$D")" "$(native "$GATES")" "$(native "$ROOT")")"
[ -z "$bad_rows" ] && ok "every shipped gate row is a node command whose script the core ships, with a timeout" || bad "rows: $bad_rows"

# 13. plugin ahead of the pin (Windows instance 2026-12-10: plugin 2.1.12 over a v2.1.8 pin held EVERY tool call -
# "Cannot find module .../pretool-dispatcher.cjs" with onFailure block): a brain whose core/ has no dispatcher gets
# reads and the core update through, every other call DENIED naming the update (Windows review of #959: not all guards silently off); a brain whose core/ has it still runs it.
cmd13="$(node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).hooks.PreToolUse[0].hooks[0].command)' "$(native "$HJ")")"
mkdir -p "$T/oldpin/core/helpers"
p13() { printf "%s" "$1" | CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$T/oldpin" bash -c "$cmd13" 2>/dev/null; }
o13="$(p13 '{"tool_name":"Read","tool_input":{}}')"; [ -z "$o13" ] && ok "old pin: a Read passes (no decision)" || bad "old pin Read: $o13"
o13="$(p13 '{"tool_name":"Bash","tool_input":{"command":"bash core/scripts/brain-update.sh"}}')"; [ -z "$o13" ] && ok "old pin: the core update itself passes" || bad "old pin update: $o13"
o13="$(p13 '{"tool_name":"Bash","tool_input":{"command":"rm -rf x"}}')"; rc13=$?
assert_block "old pin: any other call is denied, the guards are not silently off (Windows review of #959)" "$o13" "$rc13"
case "$o13" in *brain-update*) ok "  ... the deny names the core update" ;; *) bad "  ... deny text: $o13" ;; esac
mkdir -p "$T/newpin/core/helpers" "$T/newpin/core/hooks"
printf 'process.stdout.write("RAN");\n' > "$T/newpin/core/helpers/pretool-dispatcher.cjs"
out13="$(printf '{}' | CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$T/newpin" bash -c "$cmd13" 2>/dev/null)"
[ "$out13" = RAN ] && ok "control: a core/ with the dispatcher still runs it" || bad "new pin did not run the dispatcher: $out13"

fixture_end
