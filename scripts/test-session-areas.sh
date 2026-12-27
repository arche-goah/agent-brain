#!/usr/bin/env bash
# covers: session-areas
# Fixture for helpers/session-areas.cjs — both directions.
# Must speak: two live sessions editing the same project folder (the incident 2026-11-08) get an
# OVERLAP line, once; a write into a peer's claim is named; the operator's prompt about other
# sessions injects the map; a commit with a pathspec records its folder.
# Must stay silent: different folders, a commit without paths (repo root — every session commits
# in the brain), a prompt about something else, a peer whose pid is gone (its record is deleted).
# Negative control: the session list without this helper (pid + cwd only) names no area at all.
# Usage: bash scripts/test-session-areas.sh   (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
_D="$(cd "$(dirname "$0")" && pwd)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
G="$(native "$_D/../helpers/session-areas.cjs")"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
has() { case "$2" in *"$3"*) ok "$1";; *) bad "$1: '${2:0:240}'";; esac; }
lacks() { case "$2" in *"$3"*) bad "$1: '${2:0:240}'";; *) ok "$1";; esac; }

B="$(native "$T/brain")"; P="$(native "$T/proj")"; CFG="$(native "$T/cfg")"
mkdir -p "$T/brain/.git" "$T/proj/.git" "$T/proj/hardware/node-board" "$T/proj/firmware" "$T/cfg/sessions"
printf '{"pid":101,"sessionId":"s-a","cwd":"%s","name":"brain-aa","status":"busy"}' "$B" > "$T/cfg/sessions/101.json"
printf '{"pid":102,"sessionId":"s-b","cwd":"%s","name":"brain-bb","status":"idle"}' "$B" > "$T/cfg/sessions/102.json"
export CLAUDE_CONFIG_DIR="$CFG" CLAUDE_PROJECT_DIR="$B" SESSION_AREAS_ALIVE="101,102"

edit() { # $1 session, $2 file -> hook stdout
  printf '{"session_id":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$1" "$B" "$2" | node "$G" record 2>&1
}
bashc() { # $1 session, $2 command
  node -e 'process.stdout.write(JSON.stringify({session_id:process.argv[1],cwd:process.argv[2],tool_name:"Bash",tool_input:{command:process.argv[3]}}))' "$1" "$B" "$2" | node "$G" record 2>&1
}
ask() { # $1 session, $2 prompt
  node -e 'process.stdout.write(JSON.stringify({session_id:process.argv[1],cwd:process.argv[2],prompt:process.argv[3]}))' "$1" "$B" "$2" | node "$G" prompt 2>&1
}

out=$(edit s-a "$P/firmware/main.c"); [ -z "$out" ] && ok "a first write alone is silent" || bad "first write: '$out'"
out=$(edit s-b "$P/hardware/node-board/board.kicad_pcb"); [ -z "$out" ] && ok "a write in another folder is silent" || bad "other folder: '$out'"
out=$(edit s-a "$P/hardware/node-board/board.kicad_sch")
has "the incident: both sessions in the same project folder -> OVERLAP" "$out" "OVERLAP: brain-aa and brain-bb"
has "the overlap names the folder" "$out" "hardware/node-board"
has "the overlap says how to coordinate" "$out" "SendMessage to brain-bb"
has "the overlap names the claim command where this file sits" "$out" "session-areas.cjs claim <path>"
has "the hook answers as PostToolUse additionalContext" "$out" '"hookEventName":"PostToolUse"'
out=$(edit s-a "$P/hardware/node-board/board.kicad_sch"); [ -z "$out" ] && ok "the same overlap is told once" || bad "told twice: '$out'"

out=$(bashc s-b "git -C $P commit -m x")
has "the other session hears the same overlap at its next write" "$out" "OVERLAP: brain-bb and brain-aa"
lacks "a commit without paths (repo root) is itself no overlap" "$out" "$(basename "$P")."
out=$(bashc s-a "git -C $P commit -m z"); [ -z "$out" ] && ok "two commits without paths in one repo stay silent" || bad "repo root: '$out'"
out=$(CLAUDE_CODE_SESSION_ID= node "$G" overlaps)
has "without a session of its own (a watch) every pair's overlap is listed" "$out" "hardware/node-board"
[ "$(grep -c '^OVERLAP:' <<<"$out")" = 1 ] && ok "each pair's overlap once" || bad "pair count: '$out'"
out=$(CLAUDE_CODE_SESSION_ID= node "$G" show)
lacks "without a session of its own there is no phantom row" "$out" "(this session)"
out=$(node "$G" show --session s-b)
has "the map lists every live session with its areas" "$out" "brain-aa pid 101 busy: writes"
has "the map marks this session" "$out" "brain-bb (this session)"
has "a commit without paths shows as repo-level area" "$out" "$(basename "$P") ("

out=$(node "$G" claim "$P/firmware" --note "firmware rework" --session s-b)
has "a claim is written and shown" "$out" '"firmware rework"'
out=$(edit s-a "$P/firmware/main.c")
has "a write into a peer's claim is named" "$out" "claimed by brain-bb (firmware rework)"
# 2026-12-15 (macOS instance): two live sessions claimed the same ledger file; claim-write-gate then held EACH of
# them for the other's claim and neither could write. A claim on a path a live peer already holds is refused.
out=$(node "$G" claim "$P/firmware" --note "mine too" --session s-a 2>&1); rc=$?
[ "$rc" = 1 ] && ok "a claim on the path a live peer holds is refused (rc 1)" || bad "second claim rc=$rc"
has "the refusal names the owner and its note" "$out" "brain-bb (firmware rework)"
lacks "the refused claim is not written" "$(node "$G" show --session s-a)" '"mine too"'
# The root of a disk is a slip: such a claim would hold every write of every peer (Windows review of #1277).
# The slash in the program stays one: Git Bash wrote its install folder there (Windows review of #1279).
TOP=$(MSYS2_ARG_CONV_EXCL='*' node -p 'require("path").parse(process.cwd()).root.replace(/\\/g, "/")')   # `/`, on Windows `C:/`
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$TOP" "$(native "$T/to-top")"
# the disk of the temp folder too: on a machine with two disks one of the two links leads to the other disk (#1279)
TOP2=$(MSYS2_ARG_CONV_EXCL='*' node -p 'require("path").parse(process.argv[1]).root.replace(/\\/g, "/")' "$(native "$T")")
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$TOP2" "$(native "$T/to-top2")"
for top in "$TOP" "$TOP2" "$(native "$T/to-top")" "$(native "$T/to-top2")" "C:"; do
  out=$(node "$G" claim "$top" --note "all of it" --session s-a 2>&1); rc=$?
  [ "$rc" = 2 ] && has "a claim on the root of a disk is refused with the reason ($top)" "$out" "is the root of a disk" || bad "root claim $top rc=$rc: $out"
done
lacks "  ... and not written" "$(node "$G" show --session s-a)" '"all of it"'
out=$(node "$G" claim "$P/firmware/drivers" --note "a sub-area" --session s-a 2>&1); rc=$?
[ "$rc" = 0 ] && ok "a deeper claim inside a peer's claim stays allowed (a handed-over sub-area)" || bad "deeper claim rc=$rc: $out"
node "$G" release "$P/firmware/drivers" --session s-a >/dev/null
out=$(node "$G" claim "$P/firmware" --note "firmware rework" --session s-b 2>&1); rc=$?
[ "$rc" = 0 ] && ok "the owner's own re-claim is no refusal" || bad "re-claim rc=$rc: $out"
out=$(node "$G" release --session s-b)
lacks "release drops the claim" "$out" "firmware rework"
out=$(node "$G" claim "$P/firmware" --note "mine now" --session s-a 2>&1); rc=$?
[ "$rc" = 0 ] && ok "after the owner's release the path can be claimed" || bad "claim after release rc=$rc: $out"
node "$G" release --session s-a >/dev/null

bashc s-b "git add -A && git -C $P commit -m y -- firmware/main.c" >/dev/null
out=$(node "$G" show --session s-b)
has "a commit with a pathspec records its folder" "$out" "proj/firmware ("

# Windows review 2026-11-11 (#473): quoted pathspecs with spaces, PowerShell commits, the Git Bash `-C` form.
mkdir -p "$T/proj/docs/a b"
bashc s-b "git -C \"$P\" commit -m q -- \"docs/a b/x.md\"" >/dev/null
out=$(node "$G" show --session s-b)
has "a quoted pathspec with a space is one path" "$out" "proj/docs/a b ("
mkdir -p "$T/proj/ps-only"
out=$(node -e 'process.stdout.write(JSON.stringify({session_id:"s-b",cwd:process.argv[1],tool_name:"PowerShell",tool_input:{command:"git -C \""+process.argv[2]+"\" commit -m p -- ps-only/x.txt"}}))' "$B" "$P" | node "$G" record 2>&1)
out=$(node "$G" show --session s-b)
has "a PowerShell commit is recorded like a Bash one" "$out" "proj/ps-only ("
out=$(node -e 'const {areasFromCall}=require(process.argv[1]);process.stdout.write(JSON.stringify(areasFromCall({cwd:process.argv[2],tool_name:"Bash",tool_input:{command:"git commit -C HEAD -- firmware/main.c"}})))' "$G" "$P")
has "commit -C <sha> after the verb is no directory" "$out" "proj/firmware"
out=$(node -e 'Object.defineProperty(process,"platform",{value:"win32"});const {nativePath}=require(process.argv[1]);process.stdout.write(nativePath("/c/work/x y/brain"))' "$(native "$_D/../helpers/published-text.cjs")")
[ "$out" = "C:/work/x y/brain" ] && ok "the Git Bash drive form becomes native (the -C and pathspec reader uses it)" || bad "nativePath: '$out'"
grep -q 'nativePath(dir)' "$_D/../helpers/session-areas.cjs" && ok "the -C value goes through nativePath" || bad "-C not translated"
# 2026-11-20: `git -C ~/<repo>` from the brain landed in <brain>/scripts (a false OVERLAP between two sessions)
mkdir -p "$T/hm"; ln -s "$T/proj" "$T/hm/proj" 2>/dev/null || cp -R "$T/proj" "$T/hm/proj"
out=$(HOME="$(native "$T/hm")" USERPROFILE="$(native "$T/hm")" node -e 'const {areasFromCall}=require(process.argv[1]);process.stdout.write(JSON.stringify(areasFromCall({cwd:process.argv[2],tool_name:"Bash",tool_input:{command:"git -C ~/proj commit -m t -- firmware/main.c"}})))' "$G" "$B")
has "a ~ path in -C is the home folder" "$out" "proj/firmware"
lacks "a ~ path in -C does not land in the cwd" "$out" "brain/firmware"
# 2026-12-06 (MA3 session record): `W=<scratch worktree>; git -C $W commit -- mcp/scripts/x.sh` from the brain was
# recorded as <brain>/mcp/scripts, a folder that does not exist
mkdir -p "$T/wt/.git" "$T/wt/mcp/scripts"; WT="$(native "$T/wt")"
out=$(node -e 'const {areasFromCall}=require(process.argv[1]);process.stdout.write(JSON.stringify(areasFromCall({cwd:process.argv[2],tool_name:"Bash",tool_input:{command:"W="+process.argv[3]+"; git -C $W commit -q -m x -- mcp/scripts/onpc-watch.sh"}})))' "$G" "$B" "$WT")
has "a -C through a variable set in the same command lands in its folder" "$out" "wt/mcp/scripts"
lacks "a -C through a variable set in the same command never lands in the cwd" "$out" "brain/mcp"
out=$(node -e 'const {areasFromCall}=require(process.argv[1]);process.stdout.write(JSON.stringify(areasFromCall({cwd:process.argv[2],tool_name:"Bash",tool_input:{command:"git -C $NOT_SET_HERE commit -q -m x -- mcp/scripts/onpc-watch.sh"}})))' "$G" "$B")
[ "$out" = "[]" ] && ok "a -C through a variable the command does not set records no area" || bad "unset variable: '$out'"
# 2026-12-06: a peer with file claims (scripts/onpc-watch*.sh) wrote scripts/onpc-watch.sh; the other session wrote
# scripts/hooks/x.cjs - "both write scripts/hooks" came every few minutes. Against a file-claim holder, only a common file meets.
fl=$(node -e '
const {overlaps}=require(process.argv[1]); const r=process.argv[2]; const now=Date.now(); const at=new Date(now-6e4).toISOString();
const claimAt=new Date(now-36e5).toISOString();
const ma3={id:"m",name:"ma3",claims:[{path:r+"/scripts/onpc-watch.sh",file:true,at:claimAt}],areas:{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/onpc-watch.sh"]}}};
const core=(f)=>({id:"c",name:"core",claims:[],areas:{[r+"/scripts/hooks"]:{at,root:r,files:[f]}}});
const a=overlaps(core(r+"/scripts/hooks/x.cjs"),[ma3],now).map(o=>o.why+" "+o.path);
const b=overlaps({...ma3,areas:{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/hooks/x.cjs"]}}},[core(r+"/scripts/hooks/x.cjs")],now).map(o=>o.why+" "+o.path);
process.stdout.write(JSON.stringify({a,b}));' "$G" "$B")
case "$fl" in *'"a":[]'*) ok "against a file-claim holder, folders that contain each other are no overlap" ;; *) bad "file-level: $fl" ;; esac
case "$fl" in *'"b":["both write'*) ok "control: the same file written by both is still an overlap" ;; *) bad "file-level control: $fl" ;; esac

out=$(ask s-b "check what the other session is doing")
has "the operator's prompt about other sessions injects the map" "$out" "<session-map>"
has "the injected map names the peer" "$out" "brain-aa"
out=$(ask s-b "fix the readme"); [ -z "$out" ] && ok "a prompt about something else stays silent" || bad "silent prompt: '${out:0:120}'"
# The alpha finding 2026-11-08: a watch event arrives as a prompt and names "sessions" — no operator word.
out=$(ask s-b "<task-notification><event>SESSIONS: changed — 2 sessions in /x — own-account commits may come from any of them; other sessions</event></task-notification>")
[ -z "$out" ] && ok "a watch task-notification naming sessions stays silent" || bad "task-notification fired: '${out:0:120}'"
out=$(ask s-b "<cross-session-message from=\"brain-aa\">the other session takes the firmware</cross-session-message>")
[ -z "$out" ] && ok "a peer's message naming the other session stays silent" || bad "peer message fired: '${out:0:120}'"
# Third alpha finding 2026-11-08: a subagent hand-back arrives as a queued peer command (raw start measured in the
# transcript) and names "parallel sessions".
HB='<agent-message from="a97fbc5c3aee96f13">
[Subagent hand-back] The text below is the final report of a subagent ... the prompt hook injects the session map when the operator names parallel sessions'
out=$(ask s-b "$HB"); [ -z "$out" ] && ok "a subagent hand-back naming parallel sessions stays silent" || bad "hand-back fired: '${out:0:120}'"
out=$(ask s-b "  note first, then [Subagent hand-back] about the other session"); [ -z "$out" ] && ok "the hand-back marker anywhere in the prompt is peer text" || bad "marker inside fired: '${out:0:120}'"
# Negative control: the operator's own words with the same content still bring the map.
out=$(ask s-b "the report says parallel sessions overlap — coordinate with the other session"); has "control: the operator naming parallel sessions still gets the map" "$out" "<session-map>"
mkdir -p "$T/mut/helpers"; cp "$_D/../session-areas.json" "$T/mut/"   # the mutant reads the core's word list beside it
cp "$_D/../helpers/published-text.cjs" "$T/mut/helpers/"; cp "$_D/../helpers/published-text.cjs" "$T/"   # and its parser
cp "$_D/../helpers/git-target.cjs" "$T/mut/helpers/"; cp "$_D/../helpers/git-target.cjs" "$T/"   # and the shared git-target reader
cp "$_D/../helpers/shell-segments.cjs" "$T/mut/helpers/"; cp "$_D/../helpers/shell-segments.cjs" "$T/"   # and its command-word reader
cp "$_D/../helpers/turn-kind.cjs" "$T/mut/helpers/"; cp "$_D/../helpers/turn-kind.cjs" "$T/"   # and the transcript-folder rule
cp "$_D/../helpers/same-path.cjs" "$T/mut/helpers/"; cp "$_D/../helpers/same-path.cjs" "$T/"   # and the path comparison
sed -e 's/ || PEER_TEXT\.test(text)//' -e 's/|<agent-message|/|/' "$_D/../helpers/session-areas.cjs" > "$T/mut/helpers/session-areas.cjs"
out=$(node -e 'process.stdout.write(JSON.stringify({session_id:"s-b",cwd:process.argv[1],prompt:process.argv[2]}))' "$B" "$HB" | node "$(native "$T/mut/helpers/session-areas.cjs")" prompt 2>&1)
has "control: without the peer filter the hand-back fires the map (the finding)" "$out" "<session-map>"
mkdir -p "$T/brain/.claude/rules"
printf '{"triggers":["andere session"]}' > "$T/brain/.claude/rules/session-areas.json"
out=$(ask s-b "was macht die andere session?"); has "the instance adds its own language" "$out" "<session-map>"

# The second alpha finding 2026-11-08: a commit without a pathspec was recorded as the whole repo and reported
# as a write into a claimed sub-folder. Now: the files of the commit the call made (sha from its own output),
# and a write known only as the repo root is no evidence against a claim.
. "$_D/git-sandbox.sh"
R="$(native "$T/real")"; mkdir -p "$T/real/docs/business" "$T/real/firmware"
git -C "$T/real" init -q; echo a > "$T/real/firmware/x.c"; git -C "$T/real" add firmware/x.c
git -C "$T/real" commit -qm fw; FW=$(git -C "$T/real" rev-parse --short HEAD)
echo b > "$T/real/docs/business/list.md"; git -C "$T/real" add docs/business/list.md
git -C "$T/real" commit -qm biz; BIZ=$(git -C "$T/real" rev-parse --short HEAD)
commit() { # $1 session, $2 tool stdout of the commit call
  node -e 'process.stdout.write(JSON.stringify({session_id:process.argv[1],cwd:process.argv[2],tool_name:"Bash",tool_input:{command:"git -C "+process.argv[2]+" commit -m x"},tool_response:{stdout:process.argv[3]}}))' "$1" "$R" "$2" | node "$G" record 2>&1
}
node "$G" claim "$R/docs/business" --note "shopping" --session s-a >/dev/null
out=$(commit s-b "nothing to commit"); lacks "the incident: a commit known only as the repo root is no write into a claim" "$out" "claimed by"
out=$(commit s-b "[main $FW] fw"); lacks "a commit whose files lie outside the claim is no overlap" "$out" "claimed by"
out=$(node "$G" show --session s-b); has "the commit's files are recorded, not the repo root" "$out" "real/firmware ("
out=$(commit s-b "[main $BIZ] biz"); has "a commit whose files lie inside the claim is named" "$out" "claimed by brain-aa (shopping)"
node "$G" release --session s-a >/dev/null
# Negative control: the helper without the repo-root guard (a mutated copy) reports the incident again.
sed -e '/if (v\.root === area) return false;/d' "$_D/../helpers/session-areas.cjs" > "$T/mutant.cjs"
grep -q 'v.root === area' "$T/mutant.cjs" && bad "control: the mutation did not apply" || ok "control: the mutation removed the guard"
node "$G" claim "$R/docs/business" --note "shopping" --session s-a >/dev/null
rm -f "$T/brain/.claude-state/session-areas/s-b.json"
out=$(node -e 'process.stdout.write(JSON.stringify({session_id:"s-b",cwd:process.argv[1],tool_name:"Bash",tool_input:{command:"git -C "+process.argv[1]+" commit -m x"},tool_response:{stdout:"nothing to commit"}}))' "$R" | node "$(native "$T/mutant.cjs")" record 2>&1)
has "control: without the guard the repo-root commit is reported as a write into the claim" "$out" "claimed by brain-aa"
node "$G" release --session s-a >/dev/null

# 2026-12-07 (macOS instance): one session wrote only scripts/awake-time.py (record: scripts), the other wrote
# scripts/hooks/*.cjs - "both write scripts/hooks" on every watch re-arm. A file directly in a parent folder is no
# write into its sub folder; same folder, a file cut into the parent, a folder pathspec and a folder claim still meet.
NEST='
const {overlaps}=require(process.argv[1]); const r=process.argv[2]; const now=Date.now(); const at=new Date(now-6e4).toISOString();
const s=(id,areas,claims)=>({id,name:id,claims:claims||[],areas});
const par=s("par",{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/awake-time.py"]}});
const sub=s("sub",{[r+"/scripts/hooks"]:{at,root:r,files:[r+"/scripts/hooks/x.cjs"]}});
const f=(me,p)=>overlaps(me,[p],now).map(o=>o.why+" "+o.path.slice(r.length));
process.stdout.write(JSON.stringify({
  nest:f(par,sub), nestRev:f(sub,par),
  same:f(s("x",{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/y.py"]}}),par),
  cut:f(s("x",{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/hooks/deep/z.cjs"]}}),sub),
  spec:f(s("x",{[r+"/scripts"]:{at,root:r,files:[]}}),sub),
  claim:f(s("x",{},[{path:r+"/scripts",at:new Date(now-36e5).toISOString()}]),sub),
  inClaim:f(par,s("c",{},[{path:r+"/scripts/hooks",at:new Date(now-36e5).toISOString()}])),
  inClaimReach:f(s("x",{[r+"/scripts"]:{at,root:r,files:[r+"/scripts/hooks/q.cjs"]}}),s("c",{},[{path:r+"/scripts/hooks",at:new Date(now-36e5).toISOString()}]))}));'
out=$(node -e "$NEST" "$G" "$B")
has "a file in the parent folder is no overlap with the peer's sub folder (2026-12-07)" "$out" '"nest":[]'
has "the same from the other side" "$out" '"nestRev":[]'
has "two sessions writing the same folder still overlap" "$out" '"same":["both write /scripts"]'
has "a parent record whose file lies in the sub folder still overlaps it" "$out" '"cut":["both write /scripts/hooks"]'
has "a folder pathspec (files unknown) still overlaps its sub folders" "$out" '"spec":["both write /scripts/hooks"]'
has "a claim on a folder still covers its sub folders" "$out" '"claim":["claimed by x, written by sub /scripts/hooks"]'
has "a file in the parent folder does not meet a peer's claim on a sub folder (2026-12-18)" "$out" '"inClaim":[]'
has "a write that reaches into the claimed sub folder still meets the claim" "$out" '"inClaimReach":["claimed by c /scripts"]'
sed -e '/if (!same(a, b) && (inside(b, a) ? !reachesInto/d' "$_D/../helpers/session-areas.cjs" > "$T/mut-nest.cjs"
grep -q '!reachesInto(a, va, b)' "$T/mut-nest.cjs" && bad "control: the nesting mutation did not apply" || ok "control: the mutation removed the nesting rule"
cp "$_D/../helpers/published-text.cjs" "$_D/../helpers/git-target.cjs" "$T/"
out=$(node -e "$NEST" "$(native "$T/mut-nest.cjs")" "$B")
has "control: without the rule the parent-folder write is reported again" "$out" '"nest":["both write /scripts/hooks"]'
# 2026-11-23, told once for real: (1) the told list was a fixed tail of 50 keys - with more live overlaps the
# oldest fell out and were told again on EVERY write; (2) two record calls of one session at the same time
# (parallel tool calls) both told the same overlap; (3) a claim on a FILE met every write in its folder.
B3="$(native "$T/brain3")"; mkdir -p "$T/brain3/.git"
for i in 1 2 3 4 5 6; do printf '{"pid":30%s,"sessionId":"t-%s","cwd":"%s","name":"brain-t%s"}' $i $i "$B3" $i > "$T/cfg/sessions/30$i.json"; done
ed3() { printf '{"session_id":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$1" "$B3" "$2" | CLAUDE_PROJECT_DIR="$B3" SESSION_AREAS_ALIVE="301,302,303,304,305,306" node "$G" record 2>&1; }
for s in 2 3 4 5 6; do for i in 1 2 3 4 5 6 7 8 9 10 11 12; do mkdir -p "$T/brain3/docs/p$s-$i"; ed3 t-$s "$B3/docs/p$s-$i/f.md" >/dev/null; done; done
# t-1 commits the whole folder (files unknown, so it reaches into every sub folder - a file written directly in docs/
# would not, 2026-12-07)
bc3() { node -e 'process.stdout.write(JSON.stringify({session_id:process.argv[1],cwd:process.argv[2],tool_name:"Bash",tool_input:{command:process.argv[3]}}))' "$1" "$B3" "$2" | CLAUDE_PROJECT_DIR="$B3" SESSION_AREAS_ALIVE="301,302,303,304,305,306" node "$G" record 2>&1; }
out=$(bc3 t-1 "git -C $B3 commit -m a -- docs"); [ "$(grep -o 'OVERLAP:' <<<"$out" | wc -l | tr -d ' ')" = 60 ] && ok "60 live overlaps are told at the first write" || bad "first tell: $(grep -o 'OVERLAP:' <<<"$out" | wc -l)"
out=$(bc3 t-1 "git -C $B3 commit -m b -- docs"); [ -z "$out" ] && ok "more than 50 live overlaps are still told once" || bad "told again: $(grep -o 'OVERLAP:' <<<"$out" | wc -l) lines"
mkdir -p "$T/brain3/par/q"; ed3 t-2 "$B3/par/q/a.md" >/dev/null
told=0; for r in 1 2 3 4 5 6; do
  rm -f "$T/brain3/.claude-state/session-areas/t-3.json"
  ed3 t-3 "$B3/par/q/b.md" > "$T/p1" & ed3 t-3 "$B3/par/q/c.md" > "$T/p2" & wait
  told=$((told + $(cat "$T/p1" "$T/p2" | grep -ac 'and brain-t2 — both write')))
done
[ "$told" = 6 ] && ok "two record calls of one session at once tell an overlap once" || bad "parallel calls told $told times in 6 rounds"
mkdir -p "$T/brain3/fc"; : > "$T/brain3/fc/mine.md"
CLAUDE_PROJECT_DIR="$B3" SESSION_AREAS_ALIVE="301,302,303,304,305,306" node "$G" claim "$B3/fc/mine.md" --note "one file" --session t-4 >/dev/null
out=$(ed3 t-5 "$B3/fc/other.md"); lacks "a claim on a file does not meet another file of its folder" "$out" "claimed by brain-t4"
out=$(ed3 t-5 "$B3/fc/mine.md"); has "a claim on a file meets that file written" "$out" "claimed by brain-t4 (one file)"
# Windows review 2026-11-23: an old lock of a LIVE holder (a hook running long) is not taken over; a dead holder's is.
L6="$T/brain3/.claude-state/session-areas/t-6.lock"
node -e 'require("fs").writeFileSync(process.argv[1], String(process.pid)); setTimeout(() => {}, 30000)' "$(native "$T/holder.pid")" &
HOLDER=$!; for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/holder.pid" ] && break; sleep 0.2; done
mkdir -p "$L6"; printf '{"pid":%s}' "$(cat "$T/holder.pid")" > "$L6/owner"; touch -t 202001010000 "$L6"
ed3 t-6 "$B3/fc/x.md" >/dev/null
[ -d "$L6" ] && ok "an old lock of a live holder is not taken over" || bad "the live holder's lock was taken over"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
ed3 t-6 "$B3/fc/y.md" >/dev/null
[ ! -d "$L6" ] && ok "a dead holder's lock is taken over" || bad "the dead holder's lock stayed"
# a lock 5 s old whose holder is unknown (no owner yet) is no stale lock: 2 s took it, a hook can run that long
rm -rf "$L6"; mkdir -p "$L6"; node -e 'const t=Date.now()/1000-5; require("fs").utimesSync(process.argv[1], t, t)' "$(native "$L6")"
ed3 t-6 "$B3/fc/z.md" >/dev/null
[ -d "$L6" ] && ok "a 5 s old lock is not stale" || bad "a 5 s old lock was taken over"
rm -rf "$L6"

# 2026-11-28 (macOS instance, two sessions): "claimed by A, written by B" came back on every re-arm although B's last
# write into the folder was older than A's claim - only the paths were compared. A write older than the claim does
# not meet it, in both directions and in the talked branch too; a write after the claim still does.
B4="$(native "$T/brain4")"; mkdir -p "$T/brain4/.git" "$T/brain4/work" "$T/brain4/shared"
printf '{"pid":401,"sessionId":"v-1","cwd":"%s","name":"brain-v1"}' "$B4" > "$T/cfg/sessions/401.json"
printf '{"pid":402,"sessionId":"v-2","cwd":"%s","name":"brain-v2"}' "$B4" > "$T/cfg/sessions/402.json"
V4() { CLAUDE_PROJECT_DIR="$B4" SESSION_AREAS_ALIVE="401,402" "$@"; }
ed4() { printf '{"session_id":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"},"transcript_path":"%s"}' "$1" "$B4" "$2" "${3:-}" | V4 node "$G" record 2>&1; }
ed4 v-1 "$B4/work/a.md" >/dev/null
ed4 v-1 "$B4/shared/a.md" >/dev/null
V4 node "$G" claim "$B4/work" --note "rework" --session v-2 >/dev/null
out=$(CLAUDE_CODE_SESSION_ID= V4 node "$G" overlaps); lacks "a write older than the claim is no overlap with it (the re-arm list)" "$out" "claimed by brain-v2"
out=$(V4 node "$G" show --session v-1); lacks "... nor for the writer (the peer's claim)" "$out" "claimed by brain-v2"
out=$(V4 node "$G" show --session v-2); lacks "... nor for the claimant (its own claim)" "$out" "written by brain-v1"
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"m1","name":"SendMessage","input":{"to":"brain-v1","message":"x"}}]}}\n' > "$T/v2.jsonl"
out=$(ed4 v-2 "$B4/shared/b.md" "$(native "$T/v2.jsonl")"); lacks "talked branch: a write older than the own claim is no overlap" "$out" "claimed by brain-v2"
# Negative control (before any newer write): the helper without the time rule (a mutated copy) reports the stale write.
sed -e '/if (!Number.isNaN(claimed) \&\& !Number.isNaN(wrote) \&\& wrote < claimed) return false;/d' "$_D/../helpers/session-areas.cjs" > "$T/mut/helpers/session-areas-time.cjs"
grep -q 'wrote < claimed' "$T/mut/helpers/session-areas-time.cjs" && bad "control: the time mutation did not apply" || ok "control: the mutation removed the time rule"
out=$(V4 node "$(native "$T/mut/helpers/session-areas-time.cjs")" show --session v-2); has "control: without the time rule the claimant is told of the stale write" "$out" "written by brain-v1"
out=$(ed4 v-1 "$B4/work/b.md"); has "a write after the claim still meets it" "$out" "claimed by brain-v2 (rework)"
# 2026-12-11 (macOS instance): the claimant's line said "record it with claim --note", but a re-claim keeps the old
# claim time, so the settled line came back on every re-arm. The claimant is told release-then-claim, and that settles.
mkdir -p "$T/brain4/settle"
V4 node "$G" claim "$B4/settle" --note "mine" --session v-2 >/dev/null
sleep 1
ed4 v-1 "$B4/settle/x.md" >/dev/null
out=$(V4 node "$G" show --session v-2); has "the claimant's line names release then claim" "$out" "release "
sleep 1
V4 node "$G" claim "$B4/settle" --note "settled" --session v-2 >/dev/null
out=$(V4 node "$G" show --session v-2); has "control: a re-claim alone keeps the old time - still told" "$out" "written by brain-v1 $(echo "$B4" | sed 's#^'"$(native "$HOME")"'#~#')/settle"
V4 node "$G" release "$B4/settle" --session v-2 >/dev/null
V4 node "$G" claim "$B4/settle" --note "settled" --session v-2 >/dev/null
out=$(V4 node "$G" show --session v-2); lacks "release then claim settles the earlier write" "$out" "/settle. Coordinate"
# 2026-12-03 (macOS instance): a FILE claim was met by the FOLDER's time - the peer wrote the claimed file before the
# claim and another file of the folder after it. The file's own time counts.
mkdir -p "$T/brain4/fold"
ed4 v-1 "$B4/fold/claimed.md" >/dev/null
sleep 1
V4 node "$G" claim "$B4/fold/claimed.md" --note "one file" --session v-2 >/dev/null
sleep 1
ed4 v-1 "$B4/fold/other.md" >/dev/null
out=$(V4 node "$G" show --session v-2); lacks "a file claim is not met by a later write of another file in its folder" "$out" "(one file), written by brain-v1"
sed -e 's/const t = (f \&\& v.fileAt \&\& v.fileAt\[f\]) || v.at;/const t = v.at;/' "$_D/../helpers/session-areas.cjs" > "$T/mut/helpers/session-areas-fileat.cjs"
grep -q 'v.fileAt\[f\]' "$T/mut/helpers/session-areas-fileat.cjs" && bad "control: the file-time mutation did not apply" || ok "control: the mutation removed the file time"
out=$(V4 node "$(native "$T/mut/helpers/session-areas-fileat.cjs")" show --session v-2); has "control: with the folder time the stale file write is reported" "$out" "(one file), written by brain-v1"
out=$(ed4 v-1 "$B4/fold/claimed.md"); has "the claimed file written after the claim still meets it" "$out" "claimed by brain-v2 (one file)"
V4 node "$G" release "$B4/fold/claimed.md" --session v-2 >/dev/null
# Review 2026-11-28: a re-claim of the same path (a new note) reset the claim time and hid the write made into the
# earlier claim. The re-claim keeps the first time; a release followed by a new claim starts a new one.
V4 node "$G" claim "$B4/work" --note "rework two" --session v-2 >/dev/null
out=$(V4 node "$G" show --session v-2); has "a re-claim keeps the write into the earlier claim" "$out" "claimed by brain-v2 (rework two), written by brain-v1"
V4 node "$G" release "$B4/work" --session v-2 >/dev/null
V4 node "$G" claim "$B4/work" --note "fresh" --session v-2 >/dev/null
out=$(V4 node "$G" show --session v-2); lacks "release then claim starts a new time: the older write no longer meets it" "$out" "written by brain-v1"

SESSION_AREAS_ALIVE="102" node "$G" show --session s-b >/dev/null
[ ! -f "$T/brain/.claude-state/session-areas/s-a.json" ] && ok "a dead peer's record is deleted" || bad "dead record kept"
out=$(SESSION_AREAS_ALIVE="102" node "$G" show --session s-b --peers-only); [ -z "$out" ] && ok "no live peer: --peers-only is silent" || bad "peers-only: '$out'"
# Incident 2026-12-09: /clear keeps the process, the registry names the same pid with a new session id; the old
# record's claim stayed until the process ended. Control: a record of a live pid the registry does not name stays.
D1="$T/brain/.claude-state/session-areas"
printf '{"id":"s-old","pid":102,"name":"brain-bb","areas":{},"claims":[{"path":"%s/x.json","file":true,"note":"old claim","at":"2026-12-07T00:00:00Z"}]}' "$B" > "$D1/s-old.json"
printf '{"id":"s-free","pid":103,"name":"brain-ff","areas":{},"claims":[]}' > "$D1/s-free.json"
out=$(SESSION_AREAS_ALIVE="102,103" node "$G" show --session s-b)
lacks "a cleared session's claim (same pid, new session id) is gone" "$out" "old claim"
[ ! -f "$D1/s-old.json" ] && ok "a cleared session's record is deleted" || bad "cleared record kept"
[ -f "$D1/s-free.json" ] && ok "control: a live pid the registry does not name keeps its record" || bad "unregistered live record deleted"
rm -f "$D1/s-free.json"
# Second symptom 2026-12-09: "OVERLAP: brain-fe and brain-fe" - two records of one process. Where the registry does not
# name that pid, the cleared-session rule cannot tell them apart; a process is still never its own peer.
NOW="$(node -e 'console.log(new Date().toISOString())')"
for s in s-dup1 s-dup2; do
  printf '{"id":"%s","pid":104,"name":"brain-dd","areas":{"%s/dup":{"at":"%s","root":null,"files":["%s/dup/a.md"]}},"claims":[]}' "$s" "$P" "$NOW" "$P" > "$D1/$s.json"
done
out=$(SESSION_AREAS_ALIVE="102,104" CLAUDE_CODE_SESSION_ID= node "$G" overlaps)
lacks "same pid, two records -> no OVERLAP line" "$out" "brain-dd and brain-dd"
node -e 'const f=process.argv[1],fs=require("fs");fs.writeFileSync(f,fs.readFileSync(f,"utf8").replace("\"pid\":104","\"pid\":105"))' "$(native "$D1/s-dup2.json")"
out=$(SESSION_AREAS_ALIVE="102,104,105" CLAUDE_CODE_SESSION_ID= node "$G" overlaps)
has "control: two processes in the same folder still overlap" "$out" "OVERLAP: brain-dd and brain-dd"
rm -f "$D1/s-dup1.json" "$D1/s-dup2.json"

# Negative control: what the session list knew before this helper — pid and cwd per session, never an area.
ctl=$(for f in "$T"/cfg/sessions/*.json; do node -e 'const r=require(process.argv[1]);console.log(`claude-session pid=${r.pid} cwd=${r.cwd}`)' "$(native "$f")"; done)
lacks "control: pid + cwd lines name no area — the incident stays invisible without the helper" "$ctl" "node-board"
# Control: the same two sessions without the PostToolUse record — the map knows them, but no area and no overlap.
B2="$(native "$T/brain2")"; mkdir -p "$T/brain2/.git"
printf '{"pid":201,"sessionId":"s-c","cwd":"%s","name":"brain-cc","status":"busy"}' "$B2" > "$T/cfg/sessions/201.json"
out=$(CLAUDE_PROJECT_DIR="$B2" SESSION_AREAS_ALIVE="201" node "$G" show --session s-x)
has "control: without recorded writes the map says so" "$out" "nothing recorded yet"
lacks "control: without recorded writes there is no OVERLAP" "$out" "OVERLAP"

# 2026-12-08: the map read no talk - two sessions that agreed by
# SendMessage still got "both write" lines from `show`/`overlaps` (the watch prints them on every re-arm)
B5="$(native "$T/brain5")"; mkdir -p "$T/brain5/.git" "$T/proj5/.git" "$T/proj5/lib"
printf '{"pid":501,"sessionId":"s-t1","cwd":"%s","name":"brain-t1","status":"busy"}' "$B5" > "$T/cfg/sessions/501.json"
printf '{"pid":502,"sessionId":"s-t2","cwd":"%s","name":"brain-t2","status":"busy"}' "$B5" > "$T/cfg/sessions/502.json"
V5() { CLAUDE_PROJECT_DIR="$B5" SESSION_AREAS_ALIVE="501,502" "$@"; }
for sid in s-t1 s-t2; do printf '{"session_id":"%s","cwd":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$sid" "$B5" "$(native "$T/proj5/lib/$sid.c")" | V5 node "$G" record >/dev/null 2>&1; done
out=$(V5 node "$G" overlaps --session s-t1); has "talk: two sessions writing one folder are an OVERLAP before they talked" "$out" "OVERLAP"
TD="$T/cfg/projects/$(node -e 'process.stdout.write(require("path").resolve(process.argv[1]).replace(/[^A-Za-z0-9]/g,"-"))' "$B5")"; mkdir -p "$TD"
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"m5","name":"SendMessage","input":{"to":"brain-t1","message":"I take lib/s-t2.c"}}]}}\n' > "$TD/s-t2.jsonl"
out=$(V5 node "$G" overlaps --session s-t1); lacks "talk: after the PEER messaged, the map prints no 'both write' line" "$out" "both write"
out=$(V5 node "$G" overlaps); lacks "talk: the whole-brain overlap list reads the talk too" "$out" "both write"
# a page the shared-memory tool regenerates (INDEX.md, LOG.md, <topic>/OPEN.md) is no write into that folder
SM="$T/shm"; mkdir -p "$SM/core" "$SM/grandma3"; git -C "$SM" init -q; printf '{}\n' > "$SM/parties.json"
printf 'x\n' > "$SM/core/OPEN.md"; printf 'y\n' > "$SM/grandma3/entry.md"; printf 'z\n' > "$SM/INDEX.md"
git -C "$SM" add -A; git -C "$SM" -c user.name=t -c user.email=t@t commit -q -m post; sha=$(git -C "$SM" rev-parse --short HEAD)
node -e 'process.stdout.write(JSON.stringify({session_id:"s-t2",cwd:process.argv[1],tool_name:"Bash",tool_input:{command:"git -C "+process.argv[2]+" commit -m post"},tool_response:{stdout:"[main "+process.argv[3]+"] post"}}))' "$B5" "$(native "$SM")" "$sha" \
  | V5 node "$G" record >/dev/null 2>&1
out=$(V5 node "$G" show --session s-t1)
has "generated pages: the topic entry is recorded" "$out" "shm/grandma3"
lacks "generated pages: a regenerated core/OPEN.md is no write into core/" "$out" "shm/core"
# only the documented layout is generated (Windows review of #881): LOG.md below the top and OPEN.md two levels down are
# hand-written pages and count as writes
mkdir -p "$SM/notes" "$SM/deep/topic"; printf 'l\n' > "$SM/notes/LOG.md"; printf 'o\n' > "$SM/deep/topic/OPEN.md"
git -C "$SM" add -A; git -C "$SM" -c user.name=t -c user.email=t@t commit -q -m hand; sha=$(git -C "$SM" rev-parse --short HEAD)
node -e 'process.stdout.write(JSON.stringify({session_id:"s-t2",cwd:process.argv[1],tool_name:"Bash",tool_input:{command:"git -C "+process.argv[2]+" commit -m hand"},tool_response:{stdout:"[main "+process.argv[3]+"] hand"}}))' "$B5" "$(native "$SM")" "$sha" \
  | V5 node "$G" record >/dev/null 2>&1
out=$(V5 node "$G" show --session s-t1)
has "generated pages: a LOG.md below the top is a write" "$out" "shm/notes"
has "generated pages: an OPEN.md two levels down is a write" "$out" "shm/deep/topic"
# on Windows a folder is the same in any letter case: a session started from `c:\\` was invisible to its peers (Windows
# review of #1228). The platform is set by hand, so the case runs on every OS; elsewhere the letters count.
mkdir -p "$T/cfgw/sessions"
node -e 'require("fs").writeFileSync(process.argv[1],JSON.stringify({pid:4711,sessionId:"s-w",name:"w",cwd:process.argv[2].toUpperCase()}))' "$(native "$T/cfgw/sessions/4711.json")" "$(native "$B5")"
seen() { CLAUDE_CONFIG_DIR="$(native "$T/cfgw")" SESSION_AREAS_ALIVE=4711 node -e 'Object.defineProperty(process,"platform",{value:process.argv[3]});process.stdout.write(String(require(process.argv[1]).sessions(process.argv[2],Date.now()).filter((s)=>s.id==="s-w").length))' "$(native "$G")" "$(native "$B5")" "$1"; }
# The folder is there, so the disk names it: the case needs a disk that takes both spellings for one folder (Linux: none).
if [ -d "$(printf '%s' "$T/brain5" | tr '[:lower:]' '[:upper:]')" ]; then
  n=$(seen win32); [ "$n" = 1 ] && ok "windows: a session whose folder differs in letter case is seen" || bad "windows: letter case hides a session ($n)"
else echo "  SKIP a folder in two letter cases: this disk tells them apart"; fi
# 2026-12-23: the same on macOS, whose volumes ignore letter case too. The folder is one that is not on the disk: for an
# existing one the disk gives the name, whatever platform is set by hand
node -e 'require("fs").writeFileSync(process.argv[1],JSON.stringify({pid:4711,sessionId:"s-w",name:"w",cwd:process.argv[2]+"/GONE"}))' "$(native "$T/cfgw/sessions/4711.json")" "$(native "$B5")"
gone() { CLAUDE_CONFIG_DIR="$(native "$T/cfgw")" SESSION_AREAS_ALIVE=4711 node -e 'Object.defineProperty(process,"platform",{value:process.argv[3]});process.stdout.write(String(require(process.argv[1]).sessions(process.argv[2]+"/gone",Date.now()).filter((s)=>s.id==="s-w").length))' "$(native "$G")" "$(native "$B5")" "$1"; }
n=$(gone darwin); [ "$n" = 1 ] && ok "macOS: a session whose folder differs in letter case is seen" || bad "macOS: letter case hides a session ($n)"
n=$(gone win32); [ "$n" = 1 ] && ok "windows: ... a folder that is not on the disk too" || bad "windows: letter case hides a session whose folder is gone ($n)"
n=$(gone linux); [ "$n" = 0 ] && ok "elsewhere another letter case is another folder" || bad "linux: letter case ignored ($n)"
# one folder under two names (a link; on Windows also an 8.3 short name) is one folder: a session started there is a peer,
# and what it claimed cannot be claimed again
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$(native "$T/brain5")" "$(native "$T/brain5-link")"
node -e 'require("fs").writeFileSync(process.argv[1],JSON.stringify({pid:4711,sessionId:"s-w",name:"w",cwd:process.argv[2]}))' "$(native "$T/cfgw/sessions/4711.json")" "$(native "$T/brain5-link")"
n=$(seen linux); [ "$n" = 1 ] && ok "a session whose folder was named through a link is seen" || bad "a link hides a session ($n)"
V5 node "$G" claim "$B5/one" --session s-t1 >/dev/null
out=$(V5 node "$G" claim "$(native "$T/brain5-link")/one" --session s-t2 2>&1); has "a claimed path is refused under its other name too" "$out" "is claimed by the live session brain-t1"
V5 node "$G" release "$(native "$T/brain5-link")/one" --session s-t1 >/dev/null
out=$(V5 node "$G" show --session s-t1); lacks "a claim is released under its other name" "$out" "brain5/one"
# the transcript folder has one home (turn-kind.cjs projectTranscriptDir) and it honours CLAUDE_CONFIG_DIR
tk="$(dirname "$G")/turn-kind.cjs"
got=$(CLAUDE_CONFIG_DIR="$(native "$T/cfgx")" node -e 'process.stdout.write(require(process.argv[1]).projectTranscriptDir(process.argv[2]))' "$(native "$tk")" "$(native "$B5")")
case "$got" in *cfgx*projects*) ok "transcript folder: projectTranscriptDir honours CLAUDE_CONFIG_DIR";; *) bad "transcript folder ignores CLAUDE_CONFIG_DIR: $got";; esac
grep -qF 'A-Za-z0-9' "$G" && bad "session-areas.cjs still carries its own copy of the transcript-folder rule" || ok "session-areas.cjs uses the one transcript-folder rule"

[ "$fail" = 0 ] && echo "test-session-areas: all checks passed" || { echo "test-session-areas: FAILED"; exit 1; }
