#!/usr/bin/env bash
# covers: pr-overlap-gate branch-start
# Fixture for helpers/pr-overlap-gate.cjs - both directions, no network (PR_OVERLAP_FIXTURE).
# The must-block case is the incident (2026-10-28): a new core PR changed the three files an open PR of
# the parallel session already changed.
# Usage: bash scripts/test-pr-overlap-gate.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$_D/.." && pwd)"
. "$_D/fixture-lib.sh"
need_subject G helpers/pr-overlap-gate.cjs
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
FIX='{"files":["scripts/pattern-cases.py","scripts/test-pattern-cases.sh"],"prs":[{"number":194,"title":"fix(pattern-cases)","headRefName":"fix/pattern-cases-answer","files":[{"path":"scripts/pattern-cases.py"}]},{"number":199,"title":"feat(device-status)","headRefName":"feat/device-status","files":[{"path":"scripts/device-status.py"}]}]}'
check() { # $1 label, $2 command, $3 block|allow, [$4 fixture]
  local out
  # hook input built by node from argv (2026-11-02, same class as core #337)
  out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]}}))' "$2" | PR_OVERLAP_FIXTURE="${4:-$FIX}" node "$G" 2>&1)
  case "$out" in
    *'"permissionDecision":"deny"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}";;
    *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:200}'";;
  esac
}
C="gh pr create -R arche-goah/agent-brain --head feat/pattern-cases-commitments --title x --body-file b.md"
check "the incident: an open PR changes the same file" "$C" block
check "a bare double quote in the command still blocks" "$C --label \"x\"" block
out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(js "$C")" | PR_OVERLAP_FIXTURE="$FIX" node "$G")
case "$out" in *"#194"*"scripts/pattern-cases.py"*) ok "the block names the PR and the shared file";; *) bad "PR or file not named: $out";; esac
case "$out" in *"#199"*) bad "a PR without shared files was named";; *) ok "a PR without shared files is not named";; esac
# Windows review 2026-11-17: the same call through the PowerShell tool is held too (Bash-only let it pass on Windows)
out=$(printf '{"tool_name":"PowerShell","tool_input":{"command":%s}}' "$(js "$C")" | PR_OVERLAP_FIXTURE="$FIX" node "$G")
case "$out" in *'"permissionDecision":"deny"'*) ok "the PowerShell tool is held as well";; *) bad "PowerShell passed: ${out:0:200}";; esac
# the PreToolUse gates are rows of hooks/pretool-gates.json since 2026-12-09 (helpers/pretool-dispatcher.cjs runs them)
grep -aq '"matcher": "Bash|PowerShell"' "$(dirname "$G")/../hooks/pretool-gates.json" && node -e '
const d=require(process.argv[1]);process.exit(d.hooks.PreToolUse.some(g=>/PowerShell/.test(g.matcher)&&g.hooks.some(h=>/pr-overlap-gate/.test(h.command)))?0:1)' "$(cd "$(dirname "$G")/.." && pwd)/hooks/pretool-gates.json" \
  && ok "pretool-gates.json registers it for Bash and PowerShell" || bad "pretool-gates.json: not registered for PowerShell"
# Short (2026-10-31): a stacked branch overlapped ~45 PRs and the block listed every file (~5000 characters).
BIG=$(node -e 'const f=["a","b","c","d","e"];const prs=[];for(let i=1;i<=8;i++)prs.push({number:i,title:"pr "+i,headRefName:"h"+i,files:f.slice(0,i>5?1:5).map(p=>({path:p}))});process.stdout.write(JSON.stringify({files:f,prs}))')
out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(js "$C")" | PR_OVERLAP_FIXTURE="$BIG" node "$G")
case "$out" in *"8 open PR(s)"*"+3 more PR(s)"*) ok "many overlapping PRs: count, top five, the rest as a number";; *) bad "no cap: ${out:0:300}";; esac
case "$out" in *'"#6 '*) bad "a PR outside the top five is listed: ${out:0:300}";; *) ok "the PRs with the most shared files come first";; esac
case "$out" in *"(a, b, c +2)"*) ok "at most three files per PR, the rest as a number";; *) bad "files not capped: ${out:0:300}";; esac
check "a marker with a reason passes" "$C # OVERLAP-OK: #194 lacks the instance case, agreed with the owner" allow
check "a marker without a reason does not pass" "$C # OVERLAP-OK:" block
check "no overlap passes" "$C" allow '{"files":["helpers/x.cjs"],"prs":[{"number":194,"title":"t","headRefName":"b","files":[{"path":"scripts/pattern-cases.py"}]}]}'
# Lines, not files (macOS instance 2026-12-13: 27 holds, 24 false - 16 the same file in another hunk, 3 a list file).
HD() { printf '"diff --git a/a.py b/a.py\\n--- a/a.py\\n+++ b/a.py\\n@@ -%s @@\\n x"' "$1"; }
MINE='{"filename":"a.py","patch":"@@ -10,7 +10,8 @@\n ctx\n+new"}'
check "the same file, another hunk passes" "$C" allow "{\"files\":[$MINE],\"prs\":[{\"number\":5,\"title\":\"t\",\"headRefName\":\"b\",\"files\":[{\"path\":\"a.py\"}]}],\"diffs\":{\"5\":$(HD '200,6 +200,7')}}"
check "the same hunk is held" "$C" block "{\"files\":[$MINE],\"prs\":[{\"number\":5,\"title\":\"t\",\"headRefName\":\"b\",\"files\":[{\"path\":\"a.py\"}]}],\"diffs\":{\"5\":$(HD '14,3 +14,4')}}"
check "negative control: the other-hunk pair read file-only (no patch) is held" "$C" block "{\"files\":[\"a.py\"],\"prs\":[{\"number\":5,\"title\":\"t\",\"headRefName\":\"b\",\"files\":[{\"path\":\"a.py\"}]}],\"diffs\":{\"5\":$(HD '200,6 +200,7')}}"
check "their diff unreadable: the whole file counts" "$C" block "{\"files\":[$MINE],\"prs\":[{\"number\":5,\"title\":\"t\",\"headRefName\":\"b\",\"files\":[{\"path\":\"a.py\"}]}]}"
check "both PRs add the same new file: held" "$C" block "{\"files\":[{\"filename\":\"a.py\",\"patch\":\"@@ -0,0 +1,3 @@\\n+x\"}],\"prs\":[{\"number\":5,\"title\":\"t\",\"headRefName\":\"b\",\"files\":[{\"path\":\"a.py\"}]}],\"diffs\":{\"5\":$(HD '0,0 +1,9')}}"
check "a CHANGELOG-only overlap passes" "$C" allow '{"files":["CHANGELOG.md","docs/os-traps.md"],"prs":[{"number":5,"title":"t","headRefName":"b","files":[{"path":"CHANGELOG.md"},{"path":"docs/os-traps.md"}]}]}'
out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(js "$C")" | PR_OVERLAP_FIXTURE='{"files":["CHANGELOG.md","b.py"],"prs":[{"number":5,"title":"t","headRefName":"b","files":[{"path":"CHANGELOG.md"},{"path":"b.py"}]}]}' node "$G")
case "$out" in *'"permissionDecision":"deny"'*"(b.py)"*) ok "a real overlap next to CHANGELOG is held, CHANGELOG not named";; *) bad "list file named or overlap lost: ${out:0:300}";; esac
check "the branch's own PR (same head) does not count" "$C" allow '{"files":["a.py"],"prs":[{"number":9,"title":"t","headRefName":"feat/pattern-cases-commitments","files":[{"path":"a.py"}]}]}'
# release path train/next (2026-12-09): PRs whose base is the proposed branch ride inside it - no overlap; the same files
# in a PR on another base still are one (negative control).
TN="gh pr create -R arche-goah/agent-brain --head train/next --base main --title x --body-file b.md"
check "train/next -> main: a feature PR based on train/next is no overlap" "$TN" allow '{"files":["a.py"],"prs":[{"number":5,"title":"feat(a)","headRefName":"feat/a","baseRefName":"train/next","files":[{"path":"a.py"}]}]}'
check "train/next -> main: a PR on main with the same file still overlaps" "$TN" block '{"files":["a.py"],"prs":[{"number":5,"title":"feat(a)","headRefName":"feat/a","baseRefName":"train/next","files":[{"path":"a.py"}]},{"number":6,"title":"fix(a)","headRefName":"fix/a","baseRefName":"main","files":[{"path":"a.py"}]}]}'
check "a feature PR into train/next still sees a sibling on train/next" "gh pr create -R arche-goah/agent-brain --head feat/b --base train/next -t x -b y" block '{"files":["a.py"],"prs":[{"number":5,"title":"feat(a)","headRefName":"feat/a","baseRefName":"train/next","files":[{"path":"a.py"}]}]}'
# N2 (#914 review): the mirror - the open release PR train/next -> main is the base of a new feature PR, which rides in it
REL='{"files":["a.py"],"prs":[{"number":914,"title":"release","headRefName":"train/next","baseRefName":"main","files":[{"path":"a.py"}]}]}'
check "a feature PR into train/next while the release PR is open is no overlap" "gh pr create -R arche-goah/agent-brain --head feat/b --base train/next -t x -b y" allow "$REL"
check "the same with --base=train/next" "gh pr create -R arche-goah/agent-brain --head feat/b --base=train/next -t x -b y" allow "$REL"
check "a feature PR into main still overlaps the release PR" "gh pr create -R arche-goah/agent-brain --head feat/b --base main -t x -b y" block "$REL"
check "into train/next, a PR on main with the same file still overlaps" "gh pr create -R arche-goah/agent-brain --head feat/b --base train/next -t x -b y" block '{"files":["a.py"],"prs":[{"number":914,"title":"release","headRefName":"train/next","baseRefName":"main","files":[{"path":"a.py"}]},{"number":6,"title":"fix(a)","headRefName":"fix/a","baseRefName":"main","files":[{"path":"a.py"}]}]}'
check "not a create call (gh pr list)" "gh pr list -R arche-goah/agent-brain" allow
check "create without --head or repo fails open" "gh pr create --title x" allow
check "unreadable data fails open" "$C" allow 'not json'
# branch start (2026-10-29): the incident - a worktree for a translation the same AI's open #232 already carried
SF='{"repo":"arche-goah/grandma3-suite","prs":[{"number":232,"title":"chore(docs): English sweep of mcp/REFERENCE.md","headRefName":"chore/english-sweep-reference"},{"number":231,"title":"chore(docs): English sweep of three tool files","headRefName":"chore/english-sweep-tool-files"}]}'
W="git -C /x/grandma3-suite worktree add -b chore/english-sweep-reference /tmp/w origin/main"
check "the incident: a worktree branch in a repo with open PRs" "$W" block "$SF"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(js "$W")" | PR_OVERLAP_FIXTURE="$SF" node "$G")
case "$out" in *"#232"*"already uses the branch name"*) ok "the block lists the PRs and the same branch name";; *) bad "list or name missing: ${out:0:300}";; esac
# 2026-11-23: #645 fixed what the open #618 had fixed - a title does not say which lines change, the diff search does
case "$out" in *"pr-diff-search.py"*"-R arche-goah/grandma3-suite"*) ok "the block names the diff search for that repo";; *) bad "diff search not named: ${out:0:400}";; esac
check "checkout -b is a branch start too" "git checkout -b feat/x" block "$SF"
check "switch -c is a branch start too" "git -C /x/r switch -c feat/x" block "$SF"
# one reader with release-freeze-gate (branch-start.cjs, 2026-11-17): forms the old regex missed
check "switch --create is a branch start" "git -C /x/r switch --create feat/x" block "$SF"
check "a -c option before the subcommand" "git -c core.autocrlf=false checkout -b feat/x" block "$SF"
check "a quoted -C path with a space" 'git -C "/x/First Last/r" checkout -b feat/x' block "$SF"
check "a PRS-READ marker with a reason passes" "$W # PRS-READ: #232 carries it - not built" allow "$SF"
check "a PRS-READ marker without a reason does not pass" "$W # PRS-READ:" block "$SF"
check "a repo without open PRs passes" "$W" allow '{"repo":"a/b","prs":[]}'
check "a worktree on an existing branch is no start" "git -C /x/r worktree add /tmp/w origin/main" allow "$SF"
check "git checkout of a file is no start" "git checkout -- a.py" allow "$SF"
# The reading is measured (release probe 2.1.14: PRS-READ typed right after the session's own gh pr list / pr-diff-search).
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
TR="$(native "$(mktemp -d)")"   # OS-3: the transcript path goes to node
rec() { node -e 'process.stdout.write(JSON.stringify({type:"assistant",timestamp:process.argv[1],message:{role:"assistant",content:[{type:"tool_use",name:"Bash",input:{command:process.argv[2]}}]}})+"\n")' "$1" "$2"; }
startT() { # $1 label, $2 transcript, $3 now (ms), $4 block|allow
  local out
  out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",transcript_path:process.argv[2],tool_input:{command:process.argv[1]}}))' "$W" "$2" \
    | PR_OVERLAP_FIXTURE="$SF" PR_OVERLAP_NOW="$3" node "$G" 2>&1)
  case "$out" in
    *'"permissionDecision":"deny"'*) [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}";;
    *) [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:200}'";;
  esac
}
T0=$(node -e 'process.stdout.write(String(Date.parse("2026-12-11T11:13:46Z")))')
rec 2026-12-11T11:13:46Z "gh pr list -R arche-goah/grandma3-suite --state open" > "$TR/list.jsonl"
rec 2026-12-11T11:13:46Z "python3 core/scripts/pr-diff-search.py 'REFERENCE|chore: release' -R arche-goah/grandma3-suite 2>&1 | tail -5" > "$TR/search.jsonl"
rec 2026-12-11T11:13:46Z "gh pr list -R arche-goah/agent-brain" > "$TR/other.jsonl"
rec 2026-12-11T11:13:46Z "git status # PRS-READ: pr-diff-search -R arche-goah/grandma3-suite no hit" > "$TR/comment.jsonl"
printf '%s\n' '{"type":"api-request-blob","timestamp":"2026-12-11T11:13:46Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"gh pr list -R arche-goah/grandma3-suite"}}]}}' > "$TR/blob.jsonl"
startT "a gh pr list of the repo 10 min before" "$TR/list.jsonl" $((T0 + 600000)) allow
startT "a pr-diff-search of the repo 10 min before" "$TR/search.jsonl" $((T0 + 600000)) allow
startT "the same read two hours before" "$TR/list.jsonl" $((T0 + 7200000)) block
startT "a read of ANOTHER repo" "$TR/other.jsonl" $((T0 + 600000)) block
startT "a marker comment that names the search is no read" "$TR/comment.jsonl" $((T0 + 600000)) block
startT "a request blob replaying the read is no read" "$TR/blob.jsonl" $((T0 + 600000)) block
startT "an unreadable transcript" "$TR/missing.jsonl" $((T0 + 600000)) block
# AA-14 (audit-audit 2026-12-14): a sub-agent's call carries the parent's transcript_path and its agent_id; its own read
# stands in <session>/subagents/agent-<id>.jsonl
mkdir -p "$TR/sess/subagents"; rec 2026-12-11T11:13:46Z "git status" > "$TR/sess.jsonl"
cp "$TR/search.jsonl" "$TR/sess/subagents/agent-a1.jsonl"
startA() { # $1 label, $2 agent id, $3 block|allow
  local out
  out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",transcript_path:process.argv[2],agent_id:process.argv[3],tool_input:{command:process.argv[1]}}))' "$W" "$TR/sess.jsonl" "$2" \
    | PR_OVERLAP_FIXTURE="$SF" PR_OVERLAP_NOW=$((T0 + 600000)) node "$G" 2>&1)
  case "$out" in
    *'"permissionDecision":"deny"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}";;
    *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block: '${out:0:200}'";;
  esac
}
startA "a sub-agent's own read in its own transcript" a1 allow
startA "another sub-agent of the session that read nothing (control)" a2 block
cp "$TR/list.jsonl" "$TR/sess.jsonl"
startA "the parent's read still counts for its sub-agent" a2 allow
out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(js "$W")" | PR_OVERLAP_FIXTURE="$SF" node "$G")
case "$out" in *"then the same command again"*"no marker"*) ok "the block names the read as the pass";; *) bad "read pass not named: ${out:0:400}";; esac
rm -rf "$TR"
# Every open PR, not one page (2026-12-06: the branch-start list read 30 and said "30 open PR(s)" with 98 open).
# A stand-in gh (seam PR_OVERLAP_GH) answers 109 open PRs, cut at whatever --limit it is given; no PR_OVERLAP_FIXTURE.
T="$(mktemp -d)"; mkdir -p "$T/repo"   # OS-3: every path handed to node/git below goes through native
printf '%s\n' "const a=process.argv.slice(2);const i=a.indexOf('--limit');const n=Math.min(109,i>=0?Number(a[i+1]):30);process.stdout.write(JSON.stringify(Array.from({length:n},(_,k)=>({number:k+1,title:'pr '+(k+1),headRefName:'b'+(k+1),files:[]}))));" > "$T/gh.cjs"
git -C "$T/repo" init -q && git -C "$T/repo" remote add origin https://github.com/o/r.git
out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]}}))' "git -C $(native "$T/repo") checkout -b feat/new" \
  | PR_OVERLAP_GH="$(native "$T/gh.cjs")" node "$G" 2>&1)
case "$out" in *'has 109 open PR(s)'*) ok "the branch-start list reads every open PR (109, not one page)";; *) bad "the branch-start list was cut: ${out:0:160}";; esac
# Windows review of #923: a gh that fails is said as "not checked", never read as "no open PRs" - context, no deny
printf '%s\n' "process.stderr.write('HTTP 502');process.exit(1);" > "$T/ghfail.cjs"
out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]}}))' "git -C $(native "$T/repo") checkout -b feat/new" \
  | PR_OVERLAP_GH="$(native "$T/ghfail.cjs")" node "$G" 2>&1)
case "$out" in *'"permissionDecision"'*) bad "a failed list read held the step: ${out:0:160}";; *'PRS-FIRST: not checked - gh failed'*) ok "a failed list read says not checked (context, no hold)";; *) bad "a failed list read stayed silent: ${out:0:160}";; esac
# Release review 2.1.14 (macOS half, #975): the `gh pr create` path says it too - reverting its catch to a silent
# `return null` kept every case green because only the branch-start path was driven.
out=$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]}}))' "gh pr create -R o/r --head feat/new --title x --body-file b.md" \
  | PR_OVERLAP_GH="$(native "$T/ghfail.cjs")" node "$G" 2>&1)
case "$out" in *'"permissionDecision"'*) bad "a failed compare read held the create: ${out:0:160}";; *'PR-OVERLAP: not checked - gh failed'*) ok "gh pr create: a failed read says not checked (context, no hold)";; *) bad "gh pr create: a failed read stayed silent: ${out:0:160}";; esac
rm -rf "$T"
fixture_end
