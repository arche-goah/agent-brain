#!/bin/bash
# covers: claim-write-gate same-path
# Fixture for helpers/claim-write-gate.cjs.
# Cases: no claim -> pass; write into a peer's claim -> deny naming it; own deeper claim inside the peer's -> pass;
# peer gone -> pass; peer in another root -> pass; a file next to (not inside) the claim -> pass.
# Paths go to node as data, so they are stated natively (os-traps OS-3).
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$(native "$HERE/../helpers/claim-write-gate.cjs")"
ROOT="$(cd "$HERE/.." && pwd)"
. "$HERE/fixture-lib.sh"
need_subject _G helpers/claim-write-gate.cjs
T="$(native "$(mktemp -d)")"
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
# 2026-12-17: a script that READS a claimed file and writes a copy into a scratch folder was held - its write path was put
# together (`S + 'scan.js'`), so every literal in it counted as a target. A path made of constants names its file.
NL=$'\n'
py() { printf "python3 - <<'X'\n%s\nX" "$1"; }
C="S='$T/out/'${NL}def sub(t, a, b):${NL}    assert t.count(a) == 1, a; return t.replace(a, b)${NL}t=open('$S/list.md').read()"
C="$C${NL}t=sub(t, \"phase: 'a', f('x')\", 'b/c.md')${NL}open(S+'list.md','w').write(t)"
out="$(runb "$(py "$C")")"
[ -z "$out" ] && ok "python reads a claimed file and writes elsewhere, path from constants: pass" || bad "claimed file only read: pass ($out)"
out="$(runb "python3 -c \"p='$T/out/x.json'; s=open('$S/list.md').read(); open(p,'w').write(s)\"")"
[ -z "$out" ] && ok "the same as python -c, through a variable: pass" || bad "python -c, claimed file only read: pass ($out)"
out="$(runb "python3 -c \"p='/x/RUNNER~1/x.json'; s=open('$S/list.md').read(); open(p,'w').write(s)\"")"
[ -z "$out" ] && ok "a ~ inside a path (Windows short name) is part of the name: pass" || bad "~ inside a path: pass ($out)"
for c in "d='$S/'; open(d+'my list~1.md','w').write('1')" "d='$S/'; open(d+'my list.md','w').write('1')" "p='~/x'; s='$S/list.md'; open(p,'w').write(s)" "d='$S/'; s=open('$S/list.md').read(); open(d+'list.md','w').write(s)" "p='$T/x'; p='$S/list.md'; open(p,'w').write('1')" \
         "p='$T/x'${NL}for p in ['$S/list.md']:${NL}  open(p,'w').write('1')" "p='$T/x'${NL}def w(p):${NL}  open(p,'w').write('1')${NL}w('$S/list.md')" \
         "q='$T/x'; p='$S/list.md'; open(q,'w'); open(p,'a').write('1')" "import os as o; q='$T/x'; p='$S/list.md'; f=open(q,'w'); o.replace(q,p)" \
         "import shutil; q='$T/x'; p='$S/list.md'; open(q,'w'); shutil.copy(q,p)" "x='$S/list.md'; p=x if x else '$T/x'; open(p,'w').write('1')"; do
  out="$(runb "$(py "$c")")"
  [[ "$out" == *'"deny"'* ]] && ok "still a write into the claim, deny: ${c//$NL/ }" || bad "python write into the claim passed: $c"
done
# 2027-01-02: a script behind `cd <scratch>` writes there, not into the claimed path of the same name below the root
W="p='docs/business/einkauf/list.md'; s=open(p).read(); open(p,'w').write(s)"
case "$S" in "$ROOT/docs/business/einkauf") ok "the claim the next cases name";; *) bad "the claim is $S, the next cases prove nothing";; esac
[[ "$(runb "$(py "$W")")" == *'"deny"'* ]] && ok "control: the relative path from the root lies in the claim: deny" || bad "relative path into the claim passes"
mkdir -p "$T/out"; out="$(runb "cd $T/out; $(py "$W")")$(runb "cd $T/out && $(py "$W")")"
[ -z "$out" ] && ok "the same script behind cd <scratch>: pass" || bad "a write in the scratch folder held ($out)"
for f in "[ -d nope ] && cd $T/out; " "false && W=$T/out; cd \$W; " "cd $T/out && node ok.js && cd $ROOT && " "[ -d nope ] && cd $T/out && cat <<< t
" "[ -d nope ] &&
  cd $T/out
" "cd $T/out
. ./go.sh
" "cd $T/out && put() {
" "cd $T/out && for d in 1 2; do
"; do
  [[ "$(runb "$f$(py "$W")")" == *'"deny"'* ]] && ok "a cd that is skipped does not carry the script out of the claim: deny" || bad "passes behind a skipped cd: $f"
done
[[ "$(runb "cd $ROOT/docs/business && $(py "p='einkauf/list.md'; s=open(p).read(); open(p,'w').write(s)")")" == *'"deny"'* ]] && ok "a script behind cd into the claim's folder: deny" || bad "cd towards the claim passes"
# Paths every closing session writes by construction (working-rules #12: session log, handoff, memory snapshot) stay
# writable inside a peer's claim (2026-12-14: a project session's close was held from appending its session-log lines
# because the main session had claimed docs/maintenance - session-close step 4 says every closing session commits them)
M="$ROOT/docs/maintenance"; rec peer "{\"path\":\"$M\",\"note\":\"core\"}"
[ -z "$(run "$M/session-log.md")" ] && ok "session-log.md inside a peer's claim: pass (written by every close)" || bad "session-log: pass"
[ -z "$(runb "echo '- x' >> $M/session-log.md")" ] && ok "a shell append to session-log.md inside a peer's claim: pass" || bad "session-log shell: pass"
out="$(run "$M/decision-log.md")"
[[ "$out" == *'"deny"'* ]] && ok "another file of the same claim still: deny (control)" || bad "decision-log: deny ($out)"
rec peer "{\"path\":\"$ROOT/docs\",\"note\":\"docs\"}"
[ -z "$(run "$ROOT/docs/memory-snapshot/x.md")" ] && ok "docs/memory-snapshot/ inside a peer's claim: pass" || bad "snapshot: pass"
rec peer "{\"path\":\"$ROOT/.claude\",\"note\":\"settings\"}"
[ -z "$(run "$ROOT/.claude/HANDOFF.md")" ] && ok ".claude/HANDOFF.md inside a peer's claim: pass" || bad "handoff: pass"
rec peer "{\"path\":\"$S\",\"note\":\"shopping\"}"
export SESSION_AREAS_ALIVE=100
[ -z "$(run "$S/list.md")" ] && ok "peer process gone: pass" || bad "peer gone: pass"
export SESSION_AREAS_ALIVE=100,200
rec peer "{\"path\":\"$S\",\"note\":\"shopping\"}"
reg 200 peer "$T/other" brain-b; rm "$ROOT/.claude-state/session-areas/peer.json"  # its record lives in its own root
[ -z "$(run "$S/list.md")" ] && ok "peer in another root: pass" || bad "other root: pass"
reg 200 peer "$ROOT" brain-b
# 2026-12-23 (second read of #1263): the peer was seen in any letter case, its claim held in one only. The platform is set
# by hand, so the cases run on every OS; the folders of the claim are not on the disk, which else gives the name itself
runp() { printf '{"session_id":"me","tool_name":"Edit","tool_input":{"file_path":"%s"},"cwd":"%s"}' "$2" "$ROOT" | node -r "$T/$1.cjs" "$GATE"; }
for p in win32 darwin linux; do printf 'Object.defineProperty(process, "platform", { value: "%s" });\n' "$p" > "$T/$p.cjs"; done
rec peer "{\"path\":\"$ROOT/docs\",\"note\":\"docs\"}"
for p in win32 darwin; do
  [[ "$(runp $p "$T/Brain/docs/a.md")" == *'"deny"'* ]] && ok "$p: <Root>/docs/a.md lies in a claim on <root>/docs: deny" || bad "$p: another letter case of the root passes"
  [[ "$(runp $p "$ROOT/DOCS/a.md")" == *'"deny"'* ]] && ok "$p: ... and in another case of the claimed folder: deny" || bad "$p: another letter case of the folder passes"
done
[[ "$(runp win32 "${ROOT//\//\\\\}\\\\Docs\\\\a.md")" == *'"deny"'* ]] && ok "win32: ... and with backslashes: deny" || bad "win32: backslashes pass"
[ -z "$(runp linux "$ROOT/DOCS/a.md")" ] && ok "control: on linux another letter case is another folder: pass" || bad "linux: letter case ignored"
[ -z "$(runp win32 "$ROOT/Docs2/a.md")" ] && ok "control: win32, a folder beside the claim: pass" || bad "win32: beside the claim held"
rec me "{\"path\":\"$ROOT/DOCS/sub\",\"note\":\"handed to me\"}"
[ -z "$(runp win32 "$ROOT/docs/Sub/a.md")" ] && ok "win32: the own deeper claim in another letter case: pass" || bad "win32: own deeper claim held"
rec me ''
[ -z "$(runp win32 "$ROOT/docs/Maintenance/Session-Log.md")" ] && ok "win32: the session log in another letter case: pass" || bad "win32: session log held"
# one folder under two names: a link into the claim, a link whose target is not there yet, a link that leads out of it
link() { node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$1" "$2"; }
mkdir -p "$ROOT/docs" "$T/out"; link "$ROOT/docs" "$T/short~1"; link "$ROOT/docs/later" "$T/later"; link "$T/out" "$ROOT/docs/away"
[[ "$(run "$T/short~1/a.md")" == *'"deny"'* ]] && ok "the claimed folder under another name: deny" || bad "another name of the claimed folder passes"
[[ "$(run "$T/later/a.md")" == *'"deny"'* ]] && ok "a link to a folder of the claim that is not there yet: deny" || bad "a link with no target yet passes"
[[ "$(run "$ROOT/docs/away/a.md")" == *'"deny"'* ]] && ok "control: a link in the claim that leads out of it is still held by its name" || bad "a link out of the claim passes"
rec me "{\"path\":\"$T/short~1/sub\",\"note\":\"handed to me\"}"
[ -z "$(run "$ROOT/docs/sub/a.md")" ] && ok "the own deeper claim under another name of the folder: pass" || bad "own deeper claim under another name held"
rec me ''
# second read of #1269 (2026-12-23): ways a claim that held before was lost
link "$ROOT" "$ROOT/docs/toroot"; rec me "{\"path\":\"$ROOT/docs/toroot\",\"note\":\"a link to the root\"}"
[[ "$(run "$ROOT/docs/a.md")" == *'"deny"'* ]] && ok "an own claim that is the root under a deeper name does not beat the peer's: deny" || bad "a link to the root beats the peer's claim"
rec me ''; rec peer "null,{\"path\":\"$ROOT/docs\",\"note\":\"docs\"}"
[[ "$(run "$ROOT/docs/a.md")" == *'"deny"'* ]] && ok "a claim beside an entry that is none: deny" || bad "a null entry opens the claim"
SP="$(native "$HERE/../helpers/same-path.cjs")"; NT="$(native "$T")"
[ "$(node -e 'const s=require(process.argv[1]);process.stdout.write(String(s.real("/x/"+"d/".repeat(9000)+"a").length>9000))' "$SP" 2>&1)" = true ] && ok "a path of 9000 folders is answered, not thrown at" || bad "a very deep path throws"
if [ "$(node -p process.platform)" = win32 ]; then echo "  SKIP a backslash as a letter of the name: on Windows it is a separator"
elif [ "$(node -e 'const s=require(process.argv[1]);process.stdout.write(String(s.same("/x/docs"+String.fromCharCode(92)+"a.md","/x/docs/a.md")))' "$SP")" = false ]; then ok "a backslash is a letter of the name outside Windows"; else bad "a backslash taken for a slash"; fi
# follow-ups of #1269 (2026-12-23)
rec peer "{\"path\":{\"toString\":1}},{\"path\":\"$ROOT/docs\",\"note\":\"docs\"}"
[[ "$(run "$ROOT/docs/a.md")" == *'"deny"'* ]] && ok "a claim beside an entry whose path is no text: deny" || bad "a path that is no text opens the claim"
runps() { node -e 'process.stdout.write(JSON.stringify({session_id:"me",tool_name:"PowerShell",tool_input:{command:process.argv[1]},cwd:process.argv[2]}))' "$1" "$ROOT" | node "$GATE"; }
[[ "$(runps 'echo x > docs\a.md')" == *'"deny"'* ]] && ok "PowerShell: a redirect with a backslash into the claim: deny" || bad "PowerShell: a backslash redirect passes"
[ -z "$(runps 'echo x > other\a.md')" ] && ok "control: PowerShell, a folder beside the claim: pass" || bad "PowerShell: beside the claim held"
rec peer '{"path":"/","note":"all"}'
[[ "$(run "/one/a.md")" == *'"deny"'* ]] && ok "a claim on the root of the disk holds what lies in it" || bad "a claim on the root holds nothing"
rec peer "{\"path\":\"$ROOT/docs\",\"note\":\"docs\"}"
forms() { node -r "$NT/$1.cjs" -e 'const s=require(process.argv[1]);process.stdout.write(["/c/w/a.md","/mnt/c/w/a.md","/cygdrive/C/w/a.md","/code/w/a.md"].map((p)=>s.same(p,"C:/w/a.md")).join(" "))' "$SP"; }
[ "$(forms win32)" = "true true true false" ] && ok "win32: /c/x, /mnt/c/x and /cygdrive/c/x are C:/x, /code/x is not" || bad "win32: drive forms: $(forms win32)"
[ "$(forms linux)" = "false false false false" ] && ok "control: linux, /c/x is a folder of its own" || bad "linux: drive forms: $(forms linux)"
# the wiring: claim-write-gate runs on Bash too, root-cause-gate --pre does not (2026-12-05, PR wiring); the PreToolUse
# gates are rows of hooks/pretool-gates.json since 2026-12-09 (one dispatcher runs them)
HJ="$(native "$HERE/../hooks/pretool-gates.json")"
w="$(node -e 'const d=require(process.argv[1]);const g=d.hooks.PreToolUse;const has=(n)=>g.filter((m)=>m.hooks.some((h)=>h.command.includes(n))).map((m)=>m.matcher);const c=has("claim-write-gate.cjs"),r=g.filter((m)=>m.hooks.some((h)=>h.command.includes("root-cause-gate.cjs")&&h.command.includes("--pre"))).map((m)=>m.matcher);process.stdout.write(String(c.some((m)=>m.split("|").includes("Bash")))+" "+String(r.some((m)=>m.split("|").includes("Bash"))))' "$HJ")"
[ "$w" = "true false" ] && ok "pretool-gates.json wires claim-write-gate on Bash, not the root-cause pre check" || bad "pretool-gates.json wiring: $w"
rm -rf "$T"
fixture_end
