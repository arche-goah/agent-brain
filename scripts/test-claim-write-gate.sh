#!/bin/bash
# Fixture for helpers/claim-write-gate.cjs.
# Cases: no claim -> pass; write into a peer's claim -> deny naming it; own deeper claim inside the peer's -> pass;
# peer gone -> pass; peer in another root -> pass; a file next to (not inside) the claim -> pass.
# Paths go to node as data, so they are stated natively (os-traps OS-3).
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$(native "$HERE/../helpers/claim-write-gate.cjs")"
T="$(native "$(mktemp -d)")"; fail=0
ok() { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
ROOT="$T/brain"; mkdir -p "$ROOT/.claude-state/session-areas" "$T/cfg/sessions"
export CLAUDE_CONFIG_DIR="$T/cfg" CLAUDE_PROJECT_DIR="$ROOT"
reg() { printf '{"pid":%s,"sessionId":"%s","cwd":"%s","name":"%s","status":"busy"}\n' "$1" "$2" "$3" "$4" > "$T/cfg/sessions/$2.json"; }
rec() { printf '{"id":"%s","areas":{},"claims":[%s],"told":[]}' "$1" "$2" > "$ROOT/.claude-state/session-areas/$1.json"; }
run() { printf '{"session_id":"me","tool_name":"Edit","tool_input":{"file_path":"%s"},"cwd":"%s"}' "$1" "$ROOT" | node "$GATE"; }
S="$ROOT/docs/business/einkauf"
reg 100 me "$ROOT" brain-a; reg 200 peer "$ROOT" brain-b
export SESSION_AREAS_ALIVE=100,200
rec me ''; rec peer ''
[ -z "$(run "$S/list.md")" ] && ok "no claim: pass" || bad "no claim: pass"
rec peer "{\"path\":\"$S\",\"note\":\"shopping\"}"
out="$(run "$S/sub/list.md")"
[[ "$out" == *'"deny"'* && "$out" == *brain-b* ]] && ok "write into a peer's claim: deny naming it" || bad "peer claim: deny ($out)"
[ -z "$(run "$ROOT/docs/business/other.md")" ] && ok "file beside the claim: pass" || bad "beside claim: pass"
[ -z "$(run "$ROOT/docs/business/einkaufsliste.md")" ] && ok "name prefix is not inside (einkauf vs einkaufsliste): pass" || bad "prefix: pass"
rec me "{\"path\":\"$S/sub\",\"note\":\"handed to me\"}"
[ -z "$(run "$S/sub/list.md")" ] && ok "own deeper claim inside the peer's: pass" || bad "own deeper claim: pass"
rec me ''
# a shell write is a write (2026-12-05: a python -c write went into a peer's claimed ledger past this gate)
runb() { node -e 'process.stdout.write(JSON.stringify({session_id:"me",tool_name:"Bash",tool_input:{command:process.argv[1]},cwd:process.argv[2]}))' "$1" "$ROOT" | node "$GATE"; }
out="$(runb "echo x >> $S/list.md")"
[[ "$out" == *'"deny"'* ]] && ok "a shell redirection into a peer's claim: deny" || bad "shell redirect: deny ($out)"
out="$(runb "cd $S && python -c 'p=\"list.md\"; s=open(p).read(); open(p,\"w\").write(s)'")"
[[ "$out" == *'"deny"'* ]] && ok "a python -c write into a peer's claim (after cd): deny" || bad "python -c: deny ($out)"
[ -z "$(runb "grep -n \"$S/list.md\" notes.md")" ] && ok "a grep naming the claimed path: pass (no write)" || bad "grep: pass"
[ -z "$(runb "echo x > $ROOT/docs/other.md")" ] && ok "a shell write beside the claim: pass" || bad "shell beside: pass"
export SESSION_AREAS_ALIVE=100
[ -z "$(run "$S/list.md")" ] && ok "peer process gone: pass" || bad "peer gone: pass"
export SESSION_AREAS_ALIVE=100,200
rec peer "{\"path\":\"$S\",\"note\":\"shopping\"}"
reg 200 peer "$T/other" brain-b; rm "$ROOT/.claude-state/session-areas/peer.json"  # its record lives in its own root
[ -z "$(run "$S/list.md")" ] && ok "peer in another root: pass" || bad "other root: pass"
# the wiring: claim-write-gate runs on Bash too, root-cause-gate --pre does not (2026-12-05, PR wiring); the PreToolUse
# gates are rows of hooks/pretool-gates.json since 2026-12-09 (one dispatcher runs them)
HJ="$(native "$HERE/../hooks/pretool-gates.json")"
w="$(node -e 'const d=require(process.argv[1]);const g=d.hooks.PreToolUse;const has=(n)=>g.filter((m)=>m.hooks.some((h)=>h.command.includes(n))).map((m)=>m.matcher);const c=has("claim-write-gate.cjs"),r=g.filter((m)=>m.hooks.some((h)=>h.command.includes("root-cause-gate.cjs")&&h.command.includes("--pre"))).map((m)=>m.matcher);process.stdout.write(String(c.some((m)=>m.split("|").includes("Bash")))+" "+String(r.some((m)=>m.split("|").includes("Bash"))))' "$HJ")"
[ "$w" = "true false" ] && ok "pretool-gates.json wires claim-write-gate on Bash, not the root-cause pre check" || bad "pretool-gates.json wiring: $w"
rm -rf "$T"
[ "$fail" = 0 ] && echo "claim-write-gate: all pass" || { echo "claim-write-gate: FAILURES"; exit 1; }
