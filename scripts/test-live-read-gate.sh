#!/usr/bin/env bash
# covers: live-read-gate
#
# Fixture test for helpers/live-read-gate.cjs — both directions. A gate nobody has seen
# FIRE is as useless as one nobody has seen STAY SILENT, so every domain rule gets a
# blocking case and an allowing case, plus the partial-read edges.
#
# Negative control: every must-block case is ALSO run against an always-allow stub and
# must come back "allow" there — proof that the case discriminates instead of passing
# for a reason unrelated to the gate. The stub is built in the temp dir; an alternative
# engine can be passed as $1 to run the whole suite against it.
#
# Usage: bash scripts/test-live-read-gate.sh [gate.cjs]   (exit 0 = all fixtures pass)
set -u

# Paths travel INSIDE data here (the transcript JSON, the cwd/project dir, the required
# paths in the instance file, the cat command the gate resolves). Git Bash /tmp/... does
# not resolve for node — every must-block case would read nothing and every must-allow
# case would pass for the wrong reason (docs/os-traps.md OS-3). cygpath states the path
# natively; elsewhere a no-op.
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
resolve() { for c in "core/$1" "$1"; do [ -f "$ROOT/$c" ] && { printf '%s' "$ROOT/$c"; return 0; }; done; return 1; }
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, assert_block/allow, RESULT line (fixture-lib.sh)
if [ $# -ge 1 ]; then GATE="$1"; else
  need_subject GATE helpers/live-read-gate.cjs
fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
NT=$(native "$T")
fail=0
must_block=0
flipped=0

STUB="$T/always-allow.cjs"
printf '%s\n' "process.stdin.resume(); process.stdin.on('end', () => process.exit(0));" > "$STUB"

mkdir -p "$T/.claude/rules" "$T/docs/net" "$T/.claude-state"
printf 'ledger\n' > "$T/docs/net/ledger.md"
printf 'memo\n' > "$T/memo.md"
# a LONG required file: 1468 lines, far beyond what one Read delivers
seq 1 1468 | sed 's/^/line /' > "$T/docs/net/long.md"
# Two domains. The second required path of the first is ABSOLUTE (an instance keeps some
# mandatory reading outside the repo, e.g. in its auto-memory). Addresses are RFC 5737.
CFG='{"domains":[
 {"name":"net","tools":["^mcp__nettool__"],
  "bash":["(?:^|[;&|(]\\s*)(?:\\S*/)?(ping|nc|ssh)\\b[^\\n;&|]*\\b192\\.0\\.2\\.\\d+\\b","(?:^|[;&|(]\\s*)(?:bash\\s+)?(?:\\S*/)?net-ssh(\\.sh)?(\\s|$)"],
  "required":[{"path":"docs/net/ledger.md","label":"first"},{"path":"MEMO","label":"second"}]},
 {"name":"handed","paths":["docs/net/blocks/.*\\.rsc$"],
  "required":[{"path":"docs/net/long.md","label":"before a block"}]},
 {"name":"long","tools":["^mcp__longtool__"],"bash":[],
  "required":[{"path":"docs/net/long.md","label":"the long one"}]}
]}'
printf '%s\n' "${CFG//MEMO/$NT/memo.md}" > "$T/.claude/rules/live-read.json"

# transcript builders
#   line: one assistant message with one tool_use block (the CALL)
#   res : the harness's record of what a Read DELIVERED (file, startLine, numLines, totalLines)
line() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"%s","input":%s}]}}\n' "$1" "$2"; }
res()  { printf '{"message":{"role":"user","content":[{"type":"tool_result","content":"x"}]},"toolUseResult":{"type":"text","file":{"filePath":"%s","startLine":%s,"numLines":%s,"totalLines":%s}}}\n' "$NT/$1" "$2" "$3" "$4"; }
#   catcall/catres: a Bash call with its id, and the tool_result the harness wrote for that id (the OUTPUT)
catcall() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":%s}}]}}\n' "$1" "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")"; }
catres()  { printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s%s}]}}\n' "$1" "$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")" "${3:+,\"is_error\":true}"; }
raw() { # $1 engine, $2 transcript, $3 tool name, $4 tool_input json → the hook's stdout
  # JSON built by node from argv (escaping; a printf-built input broke on a double quote, 2026-11-02)
  node -e 'const a=process.argv;const h={tool_name:a[1],tool_input:JSON.parse(a[2]),transcript_path:a[3],cwd:a[4]};if(a[5])h.agent_id=a[5];process.stdout.write(JSON.stringify(h))' "$3" "$4" "$(native "$2")" "$NT" "${AGENT_ID:-}" \
    | CLAUDE_PROJECT_DIR="$NT" node "$1"
}
verdict() { if printf '%s' "$(raw "$@")" | grep -q '"permissionDecision":"deny"'; then echo deny; else echo allow; fi; }
# check <name> <deny|allow> <transcript> <tool> <tool_input>
check() {
  local name="$1" want="$2"; shift 2
  local got; got=$(verdict "$GATE" "$@")
  [ "$got" = "$want" ] && ok "$name → $want" || bad "$name: expected $want, got $got"
  if [ "$want" = deny ]; then
    must_block=$((must_block + 1))
    [ "$(verdict "$STUB" "$@")" = allow ] && flipped=$((flipped + 1))
  fi
}

echo "live-read-gate:"
# 1. nothing read → MCP live tool denied
: > "$T/t1.jsonl"
check "1 MCP live tool, nothing read" deny "$T/t1.jsonl" mcp__nettool__health '{}'
# 1n. no readable transcript (weak-checks run 2026-11-29, G5): the live tool goes to the human (ask), never through silently
out=$(raw "$GATE" "$T/absent.jsonl" mcp__nettool__health '{}')
case "$out" in *'"permissionDecision":"ask"'*) ok "1n no transcript, live tool → ask";; *) bad "1n no transcript: expected ask, got: $out";; esac
out=$(raw "$GATE" "$T/absent.jsonl" Read '{"file_path":"/x/notes.md"}')
[ -z "$out" ] && ok "1n control: no transcript, a tool outside every domain stays silent" || bad "1n control: $out"
# a double quote in the transcript path (escaping of the hook input); Windows refuses " in a file name
if cp "$T/t1.jsonl" "$T/q\"x.jsonl" 2>/dev/null; then
  check "1q a double quote in the transcript path (escaping)" deny "$T/q\"x.jsonl" mcp__nettool__health '{}'
else
  echo "  SKIP a double quote in the transcript path: this file system refuses the name"
fi

# 2. both required read completely (delivered Read + cat of a small file) → allowed
{ line Read "{\"file_path\":\"$NT/docs/net/ledger.md\"}"; res docs/net/ledger.md 1 1 1; catcall c1 "cat $NT/memo.md"; catres c1 memo; } > "$T/t2.jsonl"
check "2 both read (Read + cat)" allow "$T/t2.jsonl" mcp__nettool__health '{}'

# 2b. the CALL alone is not a read: a Read tool_use with no delivered record
{ line Read "{\"file_path\":\"$NT/docs/net/ledger.md\"}"; line Bash "{\"command\":\"cat $NT/memo.md\"}"; } > "$T/t2b.jsonl"
check "2b Read call without a delivered result" deny "$T/t2b.jsonl" mcp__nettool__health '{}'

# 3. only ONE of two read → still denied
{ res docs/net/ledger.md 1 1 1; } > "$T/t3.jsonl"
check "3 one of two required files read" deny "$T/t3.jsonl" mcp__nettool__health '{}'

# 4. a window that does not start at line 1 leaves a gap
{ res docs/net/long.md 40 1429 1468; } > "$T/t4.jsonl"
check "4 window from line 40 only" deny "$T/t4.jsonl" mcp__longtool__x '{}'

# 5. grep/sed of the file is not a read either
{ line Bash "{\"command\":\"grep -n foo $NT/docs/net/ledger.md\"}"; line Bash "{\"command\":\"sed -n 1,20p $NT/memo.md\"}"; } > "$T/t5.jsonl"
check "5 grep/sed only" deny "$T/t5.jsonl" mcp__nettool__health '{}'

# 6. Bash network probe at a configured address, nothing read
check "6 ping a configured address, nothing read" deny "$T/t1.jsonl" Bash '{"command":"ping -c 1 192.0.2.249"}'
# 6b. the same probe through the PowerShell tool is the same channel (Windows, 2026-10-16)
check "6b ping through PowerShell, nothing read" deny "$T/t1.jsonl" PowerShell '{"command":"ping -n 1 192.0.2.249"}'

# 7. Bash that merely MENTIONS the address in a grep: reading, not touching
check "7 grep for an address in docs" allow "$T/t1.jsonl" Bash '{"command":"grep -rn 192.0.2.249 docs/"}'

# 8. configured script → deny without read, allow after
check "8a net-ssh, nothing read" deny "$T/t1.jsonl" Bash '{"command":"scripts/net-ssh.sh router /system resource print"}'
check "8b net-ssh after reading" allow "$T/t2.jsonl" Bash '{"command":"scripts/net-ssh.sh router /system resource print"}'
# 8c. the words in PROSE (a commit message) are not a touch — measured on the proving
#     instance: the first config blocked the commit that documented the gate
check "8c words inside a commit message" allow "$T/t1.jsonl" Bash '{"command":"git commit -m \"docs: net-ssh and ping 192.0.2.1 explained\""}'
# 8d. script after a separator or via bash still counts
check "8d net-ssh after ; via bash" deny "$T/t1.jsonl" Bash '{"command":"cd /x; bash scripts/net-ssh.sh router /export"}'

# 9. unrelated tools are never touched
check "9a unrelated built-in tool" allow "$T/t1.jsonl" Read '{"file_path":"/etc/hosts"}'
check "9b unrelated MCP tool" allow "$T/t1.jsonl" mcp__othertool__status '{}'

# --- the long-file class (coherence scan 2026-09-18 on the proving instance) ----------
# 11. THE measured case: one Read without offset, the harness delivers lines 1-426 of 1468
{ line Read "{\"file_path\":\"$NT/docs/net/long.md\"}"; res docs/net/long.md 1 426 1468; } > "$T/t11.jsonl"
check "11 capped read 1-426 of 1468" deny "$T/t11.jsonl" mcp__longtool__x '{}'
raw "$GATE" "$T/t11.jsonl" mcp__longtool__x '{}' | grep -q 'offset=427' \
  && ok "11b the message says where to continue (offset=427)" || bad "11b expected the continuation offset"

# 12. paging through until every line is covered (overlap allowed)
{ res docs/net/long.md 1 426 1468; res docs/net/long.md 427 500 1468; res docs/net/long.md 900 569 1468; } > "$T/t12.jsonl"
check "12 paged windows covering 1-1468" allow "$T/t12.jsonl" mcp__longtool__x '{}'

# 13. a hole in the middle
{ res docs/net/long.md 1 426 1468; res docs/net/long.md 600 869 1468; } > "$T/t13.jsonl"
check "13 hole 427-599" deny "$T/t13.jsonl" mcp__longtool__x '{}'

# 14. cat of a file too big for untruncated Bash output does not count
{ line Bash "{\"command\":\"cat $NT/docs/net/long.md\"}"; } > "$T/t14.jsonl"
seq 1 6000 | sed 's/^/a long line of filler text /' > "$T/docs/net/long.md"
check "14 cat of a file above the Bash output cap" deny "$T/t14.jsonl" mcp__longtool__x '{}'
seq 1 1468 | sed 's/^/line /' > "$T/docs/net/long.md"

# 15. the file GREW after it was read: the new lines were never delivered
printf 'a new gotcha\nand another\n' >> "$T/docs/net/long.md"
check "15 file grew after the read" deny "$T/t12.jsonl" mcp__longtool__x '{}'
seq 1 1468 | sed 's/^/line /' > "$T/docs/net/long.md"

# 16. a read far back in a large transcript still counts (a 16 MB tail window lost it)
{ res docs/net/ledger.md 1 1 1; catcall c1 "cat $NT/memo.md"; catres c1 memo; } > "$T/t16.jsonl"
node -e 'const fs=require("fs");const pad=JSON.stringify({message:{role:"user",content:[{type:"tool_result",content:"x".repeat(1024*1024)}]}})+"\n";for(let i=0;i<18;i++)fs.appendFileSync(process.argv[1],pad)' "$NT/t16.jsonl"
check "16 read 18 MB back in the transcript" allow "$T/t16.jsonl" mcp__nettool__health '{}'

# 17. a sub-agent reads in ITS OWN transcript; the hook input names the session's (2026-11-12)
mkdir -p "$T/s17/subagents"
: > "$T/s17.jsonl"
{ res docs/net/ledger.md 1 1 1; catcall c1 "cat $NT/memo.md"; catres c1 memo; } > "$T/s17/subagents/agent-abc123.jsonl"
AGENT_ID=abc123 check "17a sub-agent read in its own transcript" allow "$T/s17.jsonl" mcp__nettool__health '{}'
# 17c. another agent's read does not count for this one
AGENT_ID=zzz999 check "17c another sub-agent's read" deny "$T/s17.jsonl" mcp__nettool__health '{}'
# 17d. without an agent id the session's own (empty) transcript decides
check "17d session call, read only in a sub-agent" deny "$T/s17.jsonl" mcp__nettool__health '{}'

# 18. a cat counts by its OUTPUT, never by the call (weak-checks audit 2026-11-29, measured: each of these opened the
#     gate). The memo gets three lines here, so a pipe into head delivers only part of it.
printf 'memo 1\nmemo 2\nmemo 3\n' > "$T/memo.md"
{ res docs/net/ledger.md 1 1 1; catcall h1 "cat $NT/memo.md | head -1"; catres h1 "memo 1"; } > "$T/t18a.jsonl"
check "18a cat piped into head -1 (one line delivered)" deny "$T/t18a.jsonl" mcp__nettool__health '{}'
{ res docs/net/ledger.md 1 1 1; catcall h2 "cat $NT/memo.md > /dev/null"; catres h2 ""; } > "$T/t18b.jsonl"
check "18b cat redirected to /dev/null (nothing delivered)" deny "$T/t18b.jsonl" mcp__nettool__health '{}'
{ res docs/net/ledger.md 1 1 1; catcall h3 "cat $NT/memo.md"; catres h3 "memo 1
memo 2
memo 3" err; } > "$T/t18c.jsonl"
check "18c a cat whose result is an error" deny "$T/t18c.jsonl" mcp__nettool__health '{}'
{ res docs/net/ledger.md 1 1 1; catcall h4 "cat $NT/memo.md"; } > "$T/t18d.jsonl"
check "18d a cat call with no result" deny "$T/t18d.jsonl" mcp__nettool__health '{}'
{ res docs/net/ledger.md 1 1 1; catcall h5 "cat $NT/memo.md"; catres h5 "memo 1
memo 2
memo 3"; } > "$T/t18e.jsonl"
check "18e control: a cat whose output carries the whole file" allow "$T/t18e.jsonl" mcp__nettool__health '{}'
out18=$(raw "$GATE" "$T/t18a.jsonl" mcp__nettool__health '{}')
case "$out18" in *"output did not carry the whole file"*) ok "18f the reason says the cat's output was partial";; *) bad "18f reason: ${out18:0:200}";; esac
printf 'memo\n' > "$T/memo.md"

# 19. a file written for the operator's hand (2026-12-23): held until the reading is whole, on the path alone
W19="{\"file_path\":\"$NT/docs/net/blocks/x.rsc\",\"content\":\"/ip firewall\"}"
check "19a a block file with nothing read" deny "$T/t1.jsonl" Write "$W19"
check "19b the same through Edit" deny "$T/t1.jsonl" Edit "$W19"
{ line Read "{\"file_path\":\"$NT/docs/net/long.md\"}"; res docs/net/long.md 1 426 1468; } > "$T/t19p.jsonl"
check "19c the reading in part" deny "$T/t19p.jsonl" Write "$W19"
{ cat "$T/t19p.jsonl"; res docs/net/long.md 427 1042 1468; } > "$T/t19w.jsonl"
check "19d the reading whole" allow "$T/t19w.jsonl" Write "$W19"
check "19e another file" allow "$T/t1.jsonl" Write "{\"file_path\":\"$NT/docs/net/notes.md\",\"content\":\"docs/net/blocks/x.rsc\"}"
check "19f a command that only names the file" allow "$T/t1.jsonl" Bash "{\"command\":\"cat docs/net/blocks/x.rsc\"}"
check "19g a Windows path" deny "$T/t1.jsonl" Write '{"file_path":"C:\\b\\docs\\net\\blocks\\x.rsc","content":"x"}'
check "19h a path that goes round a folder" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/docs/net/other/../blocks/x.rsc\",\"content\":\"x\"}"
check "19i a path relative to the call's folder" deny "$T/t1.jsonl" Write '{"file_path":"docs/net/blocks/x.rsc","content":"x"}'
check "19j a path that only passes through the folder" allow "$T/t1.jsonl" Write "{\"file_path\":\"$NT/docs/net/blocks/../x.rsc\",\"content\":\"x\"}"
#     ... the folder under another name (a link; on Windows also an 8.3 short name), and a name Windows trims to this file
mkdir -p "$T/docs/net/blocks"
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$NT/docs/net/blocks" "$NT/other-name"
check "19n the folder under another name" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/other-name/x.rsc\",\"content\":\"x\"}"
check "19o ... with a new folder below it" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/other-name/new/x.rsc\",\"content\":\"x\"}"
for end in ' ' '.' ':s'; do
  check "19p a name ending in '$end'" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/docs/net/blocks/x.rsc$end\",\"content\":\"x\"}"
done
check "19q control: the other name with another file" allow "$T/t1.jsonl" Write "{\"file_path\":\"$NT/other-name/x.md\",\"content\":\"x\"}"
#     ... a link whose target is not there yet (2026-12-23, second read of #1263): the write creates it in the guarded folder
node -e 'const l=(a,b)=>require("fs").symlinkSync(a,b,"junction"),[t]=process.argv.slice(1);l(t+"/docs/net/blocks/later",t+"/later-name");l(t+"/later-name",t+"/later-two");l(t+"/loop-b",t+"/loop-a");l(t+"/loop-a",t+"/loop-b")' "$NT"
check "19r a link to a folder that is not there yet" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/later-name/x.rsc\",\"content\":\"x\"}"
check "19s ... through a second link" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/later-two/new/x.rsc\",\"content\":\"x\"}"
check "19t control: links in a circle end" allow "$T/t1.jsonl" Write "{\"file_path\":\"$NT/loop-a/x.rsc\",\"content\":\"x\"}"
if ln -s docs/net/blocks/y.rsc "$T/plain.txt" 2>/dev/null && [ -L "$T/plain.txt" ]; then
  check "19u a file link by a relative text, its target not there yet" deny "$T/t1.jsonl" Write "{\"file_path\":\"$NT/plain.txt\",\"content\":\"x\"}"
else echo "  SKIP a file link: this system makes none"; fi
#     ... the required file read under another name of its folder, or of itself, is read (Windows review of #1263)
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$NT/docs/net" "$NT/NET~1"
res "NET~1/long.md" 1 1468 1468 > "$T/t19v.jsonl"
check "19v the reading under another name of its folder" allow "$T/t19v.jsonl" Write "$W19"
{ line Bash "{\"command\":\"ls\"}"; res "NET~1/long.md" 1 426 1468; } > "$T/t19w2.jsonl"
check "19w ... in part" deny "$T/t19w2.jsonl" Write "$W19"
if ln -s docs/net/long.md "$T/LONG~1.MD" 2>/dev/null && [ -L "$T/LONG~1.MD" ]; then
  res "LONG~1.MD" 1 1468 1468 > "$T/t19x.jsonl"
  check "19x the reading under another name of the file" allow "$T/t19x.jsonl" Write "$W19"
fi
res "docs/net/ledger.md" 1 1468 1468 > "$T/t19y.jsonl"
check "19y control: another file read" deny "$T/t19y.jsonl" Write "$W19"
#     ... the disk is asked for the written name only when a domain has `paths` (second read of #1263)
printf '%s\n' 'const fs = require("fs"), f = fs.realpathSync.native; fs.realpathSync.native = (p, ...a) => { fs.appendFileSync(process.env.ASKED, p + "\n"); return f(p, ...a); };' > "$T/asked.cjs"
asked() { : > "$T/asked.log"; printf '{"tool_name":"Write","tool_input":{"file_path":"%s"},"cwd":"%s","transcript_path":"%s"}' "$NT/docs/net/notes.md" "$NT" "$NT/t1.jsonl" | ASKED="$NT/asked.log" CLAUDE_PROJECT_DIR="$NT" node -r "$NT/asked.cjs" "$GATE" >/dev/null; wc -l < "$T/asked.log" | tr -d ' '; }
n=$(asked); if [ "$n" -gt 0 ]; then ok "19z control: a domain with paths asks the disk for the written name"; else bad "19z control: the disk was not asked"; fi
cp "$T/.claude/rules/live-read.json" "$T/keep.json"
printf '{"domains":[{"name":"net","tools":["^mcp__nettool__"],"required":[{"path":"docs/net/long.md"}]}]}\n' > "$T/.claude/rules/live-read.json"
n=$(asked); if [ "$n" = 0 ]; then ok "19z no domain with paths: a write asks the disk nothing"; else bad "19z the disk was asked $n times for nothing"; fi
cp "$T/keep.json" "$T/.claude/rules/live-read.json"
#     ... and the dispatcher really asks this gate for every file tool (the cases above call it directly)
if [ -f "$ROOT/hooks/pretool-gates.json" ] && [ -f "$ROOT/helpers/pretool-dispatcher.cjs" ]; then
  miss=$(cd "$ROOT" && node -e '
    const D=require("./helpers/pretool-dispatcher.cjs"),g=JSON.parse(require("fs").readFileSync("hooks/pretool-gates.json","utf8"));
    const has=(t)=>D.dueGates(g,t,{CLAUDE_PROJECT_DIR:"/b"}).some((x)=>x.name==="live-read-gate.cjs");
    process.stdout.write(["Bash","mcp__x__y","Write","Edit","MultiEdit","NotebookEdit"].filter((t)=>!has(t)).concat(has("Read")?["Read is asked"]:[]).join(" "))' 2>&1)
  if [ -z "$miss" ]; then ok "19k the dispatcher asks the gate for commands and for every file tool, not for Read"; else bad "19k not asked for: $miss"; fi
fi
#     ... a pattern that is no regex is written to the log, not dropped in silence
printf '{"domains":[{"name":"handed","paths":["(broken"],"required":[{"path":"docs/net/long.md"}]}]}\n' > "$T/.claude/rules/live-read.json"
check "19l a pattern that is no regex holds nothing" allow "$T/t1.jsonl" Write "$W19"
if grep -q "BAD-REGEX (broken" "$T/.claude-state/live-read-gate.log"; then ok "19m ... and the log names it"; else bad "19m the log does not name the broken pattern"; fi

# 19x a transcript line cut off inside an escape, or with a raw backslash path: no read, and no end of the gate
# (second read of #1269, 2026-12-23: the parse error ended it, every live tool passed for the rest of the session)
printf '{"domains":[{"name":"nettool","tools":["^mcp__nettool__"],"required":[{"path":"docs/net/long.md"}]}]}\n' > "$T/.claude/rules/live-read.json"
printf '%s\n' '{"type":"user","toolUseResult":{"file":{"filePath":"C:\\Users\{"type":"user"}' > "$T/torn1.jsonl"
printf '%s\n' '{"type":"user","toolUseResult":{"file":{"filePath":"C:\Users\q\a.md","startLine":1}}}' > "$T/torn2.jsonl"
check "19x a transcript line cut off inside an escape" deny "$T/torn1.jsonl" mcp__nettool__health '{}'
printf '%s\n' '{"message":{"role":"assistant","content":[null,{"type":"text","text":"long.md"}]}}' > "$T/torn3.jsonl"
check "19z a record of an unknown shape that names the file" deny "$T/torn3.jsonl" mcp__nettool__health '{}'
if [[ "$(raw "$GATE" "$T" mcp__nettool__health '{}')" == *'"permissionDecision":"ask"'* ]]; then ok "19za a transcript that cannot be read at all: ask"; else bad "19za an unreadable transcript passes in silence"; fi
check "19y ... and one with single backslashes" deny "$T/torn2.jsonl" mcp__nettool__health '{}'

# follow-ups of #1269 (2026-12-23)
#     ... on a disk that tells letter case apart another case is another file. The disk is a stand-in: it gives every
#     name back as it was asked, on a system whose names count without case
printf '%s\n' 'Object.defineProperty(process, "platform", { value: "darwin" }); require("fs").realpathSync.native = (p) => p;' > "$T/exact.cjs"
exact() { printf '{"tool_name":"mcp__nettool__health","tool_input":{},"cwd":"%s","transcript_path":"%s"}' "$NT" "$NT/$1" | CLAUDE_PROJECT_DIR="$NT" node -r "$NT/exact.cjs" "$GATE"; }
res "docs/net/LONG.md" 1 1468 1468 > "$T/case1.jsonl"; res "docs/net/long.md" 1 1468 1468 > "$T/case2.jsonl"
if [[ "$(exact case1.jsonl)" == *'"deny"'* ]]; then ok "19zb a disk that tells case apart: LONG.md is no read of long.md"; else bad "19zb another file opened the gate"; fi
if [ -z "$(exact case2.jsonl)" ]; then ok "19zc control: ... and long.md is"; else bad "19zc the read does not count"; fi
#     ... a sub-agent transcript that cannot be read asks only while a read is missing
mkdir -p "$T/case2/subagents/agent-dir1.jsonl" "$T/case1/subagents/agent-dir1.jsonl"
AGENT_ID=dir1; if [ -z "$(raw "$GATE" "$T/case2.jsonl" mcp__nettool__health '{}')" ]; then ok "19zd the main transcript proves the read, the sub-agent's cannot be read: no word"; else bad "19zd asked although the read is proven"; fi
: > "$T/none.jsonl"; mkdir -p "$T/none/subagents/agent-dir1.jsonl"
if [[ "$(raw "$GATE" "$T/none.jsonl" mcp__nettool__health '{}')" == *'"permissionDecision":"ask"'* ]]; then ok "19ze ... and with no read at all: ask"; else bad "19ze an unreadable transcript is not said"; fi
unset AGENT_ID
#     ... `paths` that is no pattern names no file: a write stays free (second read of #1277)
for p in '{"a":1}' '[{"a":1}]' '7'; do
  printf '%s\n' "{\"domains\":[{\"name\":\"handed\",\"paths\":$p,\"required\":[{\"path\":\"docs/net/long.md\"}]}]}" > "$T/.claude/rules/live-read.json"
  check "19zh paths given as $p" allow "$T/none.jsonl" Write "$W19"
done
#     ... a `paths` pattern written with backslashes matches
printf '%s\n' '{"domains":[{"name":"handed","paths":["docs\\\\net\\\\blocks\\\\.*\\.rsc$"],"required":[{"path":"docs/net/long.md"}]}]}' > "$T/.claude/rules/live-read.json"
check "19zf a pattern with backslash separators holds" deny "$T/none.jsonl" Write "$W19"
check "19zg control: ... a file beside the folder passes" allow "$T/none.jsonl" Write "{\"file_path\":\"$NT/docs/net/x.rsc\",\"content\":\"x\"}"

# 10. broken instance file → fail-open, logged
printf '{"domains": [' > "$T/.claude/rules/live-read.json"
check "10a broken instance file (fail-open)" allow "$T/t1.jsonl" mcp__nettool__health '{}'
grep -q BAD-CONFIG "$T/.claude-state/live-read-gate.log" 2>/dev/null \
  && ok "10b broken file is logged" || bad "10b expected a BAD-CONFIG log line"
# 10c. no instance file at all → silent no-op: allowed, nothing written
rm -f "$T/.claude/rules/live-read.json" "$T/.claude-state/live-read-gate.log"
check "10c no instance file (inert)" allow "$T/t1.jsonl" mcp__nettool__health '{}'
[ ! -e "$T/.claude-state/live-read-gate.log" ] && ok "10d no instance file writes no log" || bad "10d inert gate wrote a log"

# --- negative control: the always-allow stub must turn every must-block case red ----
if [ "$must_block" -gt 0 ] && [ "$flipped" -eq "$must_block" ]; then
  ok "negative control: always-allow stub fails all $must_block must-block cases"
else
  bad "negative control: only $flipped of $must_block must-block cases discriminate"
fi

echo
fixture_end
