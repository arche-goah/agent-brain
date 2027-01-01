#!/usr/bin/env bash
# covers: core-merge-lint-gate
# Fixture for helpers/core-merge-lint-gate.cjs. No network: refs come from CORE_MERGE_LINT_REFS, stamps from a temp
# dir, the core repo from CORE_LINT_REPO (or from a temp checkout's origin). Both directions; rc 0 = all pass.
set -u
cd "$(dirname "$0")/.." || exit 1
G="helpers/core-merge-lint-gate.cjs"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
TN="$(native "$T")"
export CORE_LINT_REPO="example-org/core"
export CLAUDE_PROJECT_DIR="$TN"
export CORE_MERGE_LINT_BEHIND=1  # main moved past the head unless a probe says 0
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
verdict() { # $1 name, $2 output, $3 block|allow
  case "$2" in *'"deny"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked";;
    *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did not block";; esac
}
hook() { node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]}}))' "$1"; }
REFS='{"refs/pull/7/head":"aaaa111","refs/heads/main":"bbbb222"}'
probe() { verdict "$1" "$(hook "$2" | CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN" node "$G")" "$3"; }
probe "core merge without a stamp" "gh pr merge 7 -R example-org/core --squash" block
# Windows review 2026-11-17: the same merge through the PowerShell tool is held too
verdict "core merge through the PowerShell tool, no stamp" "$(node -e 'process.stdout.write(JSON.stringify({tool_name:"PowerShell",tool_input:{command:process.argv[1]}}))' "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN" node "$G")" block
: > "$T/aaaa111-bbbb222.ok"
probe "core merge with a stamp for head + main" "gh pr merge 7 -R example-org/core --squash" allow
probe "the --repo spelling with a stamp" "gh pr merge 7 --repo example-org/core --squash" allow
REFS='{"refs/pull/7/head":"aaaa111","refs/heads/main":"cccc333"}'
probe "same stamp, main moved" "gh pr merge 7 -R example-org/core --squash" block
# 2026-12-09 (pin #909): main already in the head - the merged tree is the head's, no stamp needed
verdict "no stamp, main is in the head" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_BEHIND=0 CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" allow
# One review round (operator 2026-12-10): a PR into train/next merges on its PR CI, no stamp; a merge into main keeps it
verdict "merge into train/next without a stamp" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_BASE=train/next CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" allow
# The command itself moves the base away from the release branch before it merges (measured beside #1279)
rnext() { verdict "$1" "$(hook "$2" | CORE_MERGE_LINT_BASE=train/next CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" "$3"; }
UPN="gh pr merge 7 -R example-org/core --merge"
rnext "a base moved to main in front of the merge" "gh pr edit 7 -R example-org/core --base main && $UPN" block
rnext "the same with -B and through bash -c" "bash -c 'gh pr edit 7 -B main'; $UPN" block
rnext "the same through the API" "gh api -X PATCH repos/example-org/core/pulls/7 -f base=main && $UPN" block
rnext "the repo in front of the verb" "gh pr -R example-org/core edit 7 --base main && $UPN" block
rnext "the number behind the flags" "gh pr edit --base main 7 -R example-org/core && $UPN" block
rnext "the PR by its URL" "gh pr edit https://github.com/example-org/core/pull/7 --base main && $UPN" block
rnext "a number in a variable may be this one" "N=7; gh pr edit \$N -R example-org/core --base main && $UPN" block
rnext "the PR of the branch may be this one, a flag's number is none" "gh pr edit --milestone 8 --base main && $UPN" block
rnext "the same number, its repo not written" "gh pr edit 7 --base main && $UPN" block
rnext "control: another PR moved to main" "gh pr edit 8 -R example-org/core --base main && $UPN" allow
rnext "control: this number in another repo" "gh pr edit 7 -R example-org/other --base main && $UPN" allow
rnext "control: a list of the PRs into main" "gh api -X GET repos/example-org/core/pulls -f base=main --jq length && $UPN" allow
rnext "control: the base only read" "gh api repos/example-org/core/pulls/7 --jq '{baseRefName: .base.ref}' && $UPN" allow
rnext "the base moved by the REST path of this PR" "gh api -X PATCH repos/example-org/core/pulls/7 -f base=main && $UPN" block
for p in 'repos/{owner}/{repo}/pulls/7' 'repos/:owner/:repo/pulls/7' 'repos/example-org/core/pulls/7/' 'repos/example-org/core/pulls/7?a=1'; do
  rnext "the base moved by $p" "gh api -X PATCH $p -f base=main && $UPN" block
done
rnext "the base moved by a graphql text in a file" "gh api graphql -F query=@q.graphql -f baseRefName=main && $UPN" block
rnext "control: another PR through the API" "gh api -X PATCH repos/example-org/core/pulls/8 -f base=main && $UPN" allow
# the clone is gone, the repo stands beside the number; a printed "gh pr merge rc=" is no second call (delta read of the reader)
vmain() { verdict "$1" "$(hook "$2" | CORE_MERGE_LINT_BASE=main CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" block; }
vmain "a merge in a clone nobody knows, its exit code printed" "cd \"\$WT_GONE\" && gh pr merge 7 --merge; echo \"gh pr merge rc=\$?\"; gh pr view 7 -R example-org/core --json state"
vmain "the same with a word behind &&" "cd \"\$WT_GONE\" && gh pr merge 7 --merge && echo \"pr merge done\"; gh pr view 7 -R example-org/core --json state"
rnext "control: a base moved to the release branch" "gh pr edit 7 -R example-org/core --base train/next && $UPN" allow
rnext "control: several merges into the release branch" "gh pr edit 6 -R example-org/core --title 'the base: main' && gh pr merge 6 -R example-org/core --merge && $UPN" allow
rnext "control: a comment that speaks of it" "gh pr comment 7 -R example-org/core --body 'after gh pr edit 7 --base main' && $UPN" allow
verdict "control: merge into main without a stamp" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_BASE=main CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" block
verdict "control: merge into a train/next look-alike without a stamp" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_BASE=train/next-2 CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" block
# Onto another open PR's branch (2026-12-23, #1052 onto #1111): no main is reached, no stamp. Anything else keeps it.
sprobe() { verdict "$1" "$(hook "gh pr merge 7 -R example-org/core --merge" | CORE_MERGE_LINT_BASE="$2" CORE_MERGE_LINT_OPEN="$3" CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" "$4"; }
sprobe "merge onto the branch of another open PR without a stamp" feat/below '[{"headRefName":"feat/below","isCrossRepository":false}]' allow
sprobe "control: a base no open PR has as its branch" feat/below '[]' block
sprobe "control: only a fork's PR has a branch of that name" feat/below '[{"headRefName":"feat/below","isCrossRepository":true}]' block
sprobe "control: the open PRs cannot be read" feat/below 'no json' block
# The base is read before the command runs: what could move it in between keeps the hold (second read of #1279)
sfirst() { verdict "$1" "$(hook "$2" | CORE_MERGE_LINT_BASE=feat/below CORE_MERGE_LINT_OPEN='[{"headRefName":"feat/below","isCrossRepository":false}]' CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" "$3"; }
UP="gh pr merge 7 -R example-org/core --merge"
sfirst "a stacked merge behind the merge of the PR below" "gh pr merge 6 -R example-org/core --merge --delete-branch && $UP" block
sfirst "a stacked merge behind a change of its base" "gh pr edit 7 -R example-org/core --base main && $UP" block
sfirst "a stacked merge beside a change of its base" "$UP & gh pr edit 7 -R example-org/core --base main" block
sfirst "a stacked merge with a change of its base inside" "$UP --body \"\$(gh pr edit 7 -R example-org/core --base main)\"" block
sfirst "the same on the second line of a quoted text" "$UP --body \"a
\$(gh pr edit 7 -R example-org/core --base main)\"" block
sfirst "the same behind an escaped quote" "$UP --body \"a\\\"; \$(gh pr edit 7 -R example-org/core --base main)\"" block
sfirst "a stacked merge that waits (--auto)" "$UP --auto" block
sfirst "a stacked merge in a loop" "for n in 7; do gh pr merge \$n -R example-org/core --merge; done" block
sfirst "control: a stacked merge, its exit code read behind it" "$UP 2>&1; echo rc=\$?" allow
# what stands behind the merge counts too: the PR merged again after its base moved, a list in the background
sfirst "a stacked merge, its base changed, merged again" "$UP; gh pr edit 7 -R example-org/core --base main; $UP" block
sfirst "the same behind ||" "$UP || { gh pr edit 7 -R example-org/core --base main; $UP; }" block
sfirst "a list in the background beside a change of the base" "$UP && echo ok & gh pr edit 7 -R example-org/core --base main" block
sfirst "a stacked merge that waits, spelled with quotes" "$UP --a\"uto\"" block
sfirst "a stacked merge with an echo that runs something" "$UP; echo \"\$(gh pr edit 7 -R example-org/core --base main)\"" block
sfirst "control: a stacked merge with brackets in its subject" "$UP --subject 'feat (x): a; b'" allow
sfirst "control: a stacked merge with a note behind it" "$UP --delete-branch # onto #6 (stacked)" allow
case "$(hook "gh pr edit 7 --base main && $UP" | CORE_MERGE_LINT_BASE=feat/below CORE_MERGE_LINT_OPEN='[{"headRefName":"feat/below","isCrossRepository":false}]' CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" in
  *"only as a command of its own"*) ok "  the hold names the way on";; *) bad "  the hold does not name the way on";; esac
sprobe "control: a merge into main while main itself heads an open PR" main '[{"headRefName":"main","isCrossRepository":false}]' block
# the heads cannot be read (GitHub gives no answer): held; another repo stays free, a push never asks for them
verdict "core merge while no head is readable" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_REFS='{}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" block
verdict "core merge while main is not readable" "$(hook "gh pr merge 7 -R example-org/core --squash" | CORE_MERGE_LINT_REFS='{"refs/pull/7/head":"aaaa111"}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" block
verdict "control: another repo while no head is readable" "$(hook "gh pr merge 7 -R example-org/other --squash" | CORE_MERGE_LINT_REFS='{}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" allow
probe "another repo is not gated" "gh pr merge 7 -R example-org/other --squash" allow
probe "the name as an argument is no merge" "grep -n 'gh pr merge 7 -R example-org/core' notes.md" allow
# The head is the branch, not the pull ref (2026-10-31: refs/pull/N/head one push behind the branch).
REFS='{"refs/pull/7/head":"aaaa111","branch-of-7":"eeee555","refs/heads/main":"cccc333"}'
: > "$T/aaaa111-cccc333.ok"
probe "a stamp for the stale pull ref while the branch moved on" "gh pr merge 7 -R example-org/core --squash" block
: > "$T/eeee555-cccc333.ok"
probe "a stamp for the branch head" "gh pr merge 7 -R example-org/core --squash" allow
# The repo is data: another configured core repo, the same command passes.
verdict "a brain whose core is another repo" "$(hook "gh pr merge 7 -R example-org/core-old --squash" | CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN/none" node "$G")" allow
# No CORE_LINT_REPO: the origin of the core checkout decides (in a brain, its core/ submodule).
O="$T/checkout"; git init -q "$O"; git -C "$O" remote add origin "https://github.com/example-org/core.git"
verdict "repo from the checkout's origin, no stamp" "$(hook "gh pr merge 9 -R example-org/core" | env -u CORE_LINT_REPO CORE_LINT_CHECKOUT="$(native "$O")" CORE_MERGE_LINT_REFS='{"branch-of-9":"ffff666","refs/heads/main":"cccc333"}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" block
git -C "$O" remote set-url origin "https://github.com/example-org/elsewhere.git"
verdict "the checkout's origin is another repo" "$(hook "gh pr merge 9 -R example-org/core" | env -u CORE_LINT_REPO CORE_LINT_CHECKOUT="$(native "$O")" CORE_MERGE_LINT_REFS='{"branch-of-9":"ffff666","refs/heads/main":"cccc333"}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" allow
verdict "no readable core repo = inert" "$(hook "gh pr merge 9 -R example-org/core" | env -u CORE_LINT_REPO CORE_LINT_CHECKOUT="$TN/nowhere" CORE_MERGE_LINT_REFS='{"branch-of-9":"ffff666","refs/heads/main":"cccc333"}' CORE_MERGE_LINT_STAMPS="$TN" node "$G")" allow
# Push of a core branch (2026-10-30): stamp per pushed commit.
PS="$T/push"; mkdir -p "$PS"; PSN="$(native "$PS")"
pprobe() { verdict "$1" "$(hook "$2" | CORE_PUSH_LINT_HEAD=dddd444 CORE_PUSH_LINT_STAMPS="$PSN" CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN" node "$G")" "$3"; }
pprobe "core branch push without a stamp" "git -C /tmp/wt push https://github.com/example-org/core.git fix/x:fix/x" block
: > "$PS/dddd444.ok"
pprobe "core branch push with a stamp" "git -C /tmp/wt push https://github.com/example-org/core.git fix/x:fix/x" allow
pprobe "a push to another repo is not gated" "git -C /tmp/wt push https://github.com/example-org/other.git fix/x" allow
rm "$PS/dddd444.ok"
: > "$PS/dddd444.fast.ok"
pprobe "a branch push with a fast stamp" "git -C /tmp/wt push https://github.com/example-org/core.git fix/x:fix/x" allow
pprobe "a train push with a fast stamp" "git -C /tmp/wt push https://github.com/example-org/core.git HEAD:refs/heads/train/2026-10-31-a" allow
rm "$PS/dddd444.fast.ok"
pprobe "the push named in a grep is no push" "grep -n 'git -C /tmp/wt push https://github.com/example-org/core.git' notes.md" allow
# A push by remote name from a fresh clone (2026-11-01): the remote's URL decides.
export CORE_PUSH_REMOTE_URL="https://github.com/example-org/core.git"
pprobe "a push by remote name to the core is gated" "git -C /tmp/wt push -u origin fix/x" block
pprobe "a bare push to the core is gated" "git -C /tmp/wt push -q" block
: > "$PS/dddd444.fast.ok"
pprobe "a push by remote name with a fast stamp" "git -C /tmp/wt push -u origin fix/x" allow
rm "$PS/dddd444.fast.ok"
export CORE_PUSH_REMOTE_URL="https://github.com/example-org/core-shared.git"
pprobe "a push to a repo whose name starts like the core's is not gated" "git -C /tmp/wt push origin main" allow
export CORE_PUSH_REMOTE_URL=""
pprobe "an unknown remote is not gated" "git -C $PSN push nowhere x" allow
unset CORE_PUSH_REMOTE_URL
# The pushed branch, not HEAD (2026-11-02: a clone standing on main pushed another branch on main's stamp).
W="$T/wt"; git init -q -b main "$W"; WN="$(native "$W")"
git -C "$W" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
git -C "$W" branch feat/x
git -C "$W" -c user.email=t@t -c user.name=t commit -q --allow-empty -m two
MAIN=$(git -C "$W" rev-parse HEAD); FEAT=$(git -C "$W" rev-parse feat/x)
rprobe() { verdict "$1" "$(hook "$2" | CORE_PUSH_REMOTE_URL="https://github.com/example-org/core.git" CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
: > "$PS/$MAIN.fast.ok"
rprobe "a named branch other than HEAD, only HEAD stamped" "git -C $WN push -u origin feat/x" block
rprobe "the same push of HEAD itself" "git -C $WN push -u origin HEAD:refs/heads/main" allow
: > "$PS/$FEAT.fast.ok"
rprobe "the named branch stamped" "git -C $WN push -u origin feat/x" allow
# A relative -C path (2026-11-28: `cd <scratch> && git clone … ab-mine && … git -C ab-mine push origin <branch>` went out
# unlinted - the gate read `ab-mine` against the hook's cwd and found no remote). No CORE_PUSH_REMOTE_URL: real remotes.
R="$T/rel"; git init -q -b main "$R"; git -C "$R" remote add origin "https://github.com/example-org/core.git"
git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m rel-core; RH=$(git -C "$R" rev-parse HEAD)
O2="$T/relother"; git init -q -b main "$O2"; git -C "$O2" remote add origin "https://github.com/example-org/other.git"
git -C "$O2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
cprobe() { verdict "$1" "$(hook "$2" | CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
cprobe "the incident: clone and push of a relative path in one command" "cd $TN && git clone -q https://github.com/example-org/core.git newclone && git -C newclone push -q origin fix/x" block
cprobe "a relative path after cd to a core clone, no stamp" "cd $TN && git -C rel push -q origin HEAD" block
cprobe "a relative path after cd to another repo" "cd $TN && git -C relother push -q origin HEAD" allow
: > "$PS/$RH.fast.ok"
cprobe "a relative path after cd to a core clone, stamped" "cd $TN && git -C rel push -q origin HEAD" allow
cprobe "a relative path read against the project dir" "git -C rel push -q origin HEAD" allow
rm "$PS/$RH.fast.ok"
cprobe "a relative path read against the project dir, no stamp" "git -C rel push -q origin HEAD" block
cprobe "a push without -C after cd to a core clone, no stamp" "cd $TN/rel && git push -q origin HEAD" block
cprobe "a push without -C after cd to another repo" "cd $TN/relother && git push -q origin HEAD" allow
cprobe "a git word in a message is no push" "echo 'git push later' > notes.md" allow
# Windows train review 2026-11-29: a path the reader cannot resolve held pushes to every repo. Shell spellings go through
# the shared reader (git-target.cjs); an unreadable worktree holds only when the same command creates it.
msys() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi; }
TU="$(msys "$T")"
# The project dir is a folder without these repos, so only a `cd`/Set-Location that was read reaches them.
xprobe() { verdict "$1" "$(hook "$2" | CLAUDE_PROJECT_DIR="$PSN" CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
xprobe "a Git Bash path cd to a core clone, no stamp" "cd $TU && git -C rel push -q origin HEAD" block
xprobe "a Git Bash path cd to another repo" "cd $TU && git -C relother push -q origin HEAD" allow
cprobe "a cd the reader cannot resolve, push to a missing worktree" "cd /no-such-mount/x && git -C relother push -q origin HEAD" allow
cprobe "a relative cd to a core clone, no stamp" "cd rel && git push -q origin HEAD" block
cprobe "a worktree added and pushed in one command" "git -C rel worktree add ../newwt && git -C newwt push -q origin HEAD" block
psprobe() { verdict "$1" "$(node -e 'process.stdout.write(JSON.stringify({tool_name:"PowerShell",tool_input:{command:process.argv[1]}}))' "$2" | CLAUDE_PROJECT_DIR="$PSN" CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
psprobe "PowerShell Set-Location to a core clone, no stamp" "Set-Location '$TN'; git -C rel push -q origin HEAD" block
psprobe "PowerShell Set-Location to another repo" "Set-Location '$TN'; git -C relother push -q origin HEAD" allow
psprobe "PowerShell Set-Location -Path to a core clone, no stamp" "Set-Location -Path '$TN/rel'; git push -q origin HEAD" block
# FAST MODE (operator 2026-12-10): a branch built on train/next is a member; its PR CI is its check, no stamp owed.
# A branch not built on it, and a push to train/next or main itself, still owe the stamp.
R="$T/member"; git init -q -b main "$R"; RN="$(native "$R")"
rg() { git -C "$R" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
rg commit -q --allow-empty -m main0; rg update-ref refs/remotes/origin/main HEAD
rg commit -q --allow-empty -m tn; rg update-ref refs/remotes/origin/train/next HEAD
rg checkout -q -b fix/m; rg commit -q --allow-empty -m member
# the release branch moves on after the member was cut: still a member (2026-12-10)
rg checkout -q -b tn-later origin/train/next; rg commit -q --allow-empty -m later; rg update-ref refs/remotes/origin/train/next HEAD; rg checkout -q fix/m
rg checkout -q -b fix/frommain origin/main; rg commit -q --allow-empty -m from-main
rg checkout -q --orphan fix/old; rg commit -q --allow-empty -m old-root
mprobe() { verdict "$1" "$(hook "$2" | CORE_PUSH_LINT_STAMPS="$PSN" CORE_MERGE_LINT_REFS="$REFS" CORE_MERGE_LINT_STAMPS="$TN" node "$G")" "$3"; }
mprobe "a member built on train/next pushes without a stamp" "git -C $RN push https://github.com/example-org/core.git fix/m:fix/m" allow
mprobe "control: a branch cut from main (no train/next commit) still owes the stamp" "git -C $RN push https://github.com/example-org/core.git fix/frommain:fix/frommain" block
mprobe "control: a branch not built on train/next still owes the stamp" "git -C $RN push https://github.com/example-org/core.git fix/old:fix/old" block
mprobe "control: a push to train/next itself still owes the stamp" "git -C $RN push https://github.com/example-org/core.git fix/m:train/next" block
# 2026-12-12: a member owes no stamp, but a head core-push-lint.sh measured RED (<sha>.red) does not go out
MH="$(git -C "$R" rev-parse fix/m)"
printf '  FAIL a fixture\n' > "$PS/$MH.red"
mprobe "a member whose head the lint found red is held" "git -C $RN push https://github.com/example-org/core.git fix/m:fix/m" block
: > "$PS/$MH.fast.ok"
mprobe "a member with a green stamp after the red run pushes" "git -C $RN push https://github.com/example-org/core.git fix/m:fix/m" allow
rm -f "$PS/$MH.red" "$PS/$MH.fast.ok"
mprobe "control: a member with no lint result at all still pushes (operator 2026-12-10)" "git -C $RN push https://github.com/example-org/core.git fix/m:fix/m" allow
# Every target of a push, not the second word of it (Windows review of #1286, 2026-12-23): each of these reached the release
# branch or main without a stamp.
rg checkout -q fix/m; rg remote add origin https://github.com/example-org/core.git
P="git -C $RN push"
mprobe "two refspecs, the second goes to train/next" "$P origin HEAD:fix/m HEAD:train/next" block
mprobe "a value option in front of the remote" "$P -o ci.skip origin HEAD:train/next" block
mprobe "... joined to other short options" "$P -uo ci.skip origin HEAD:train/next" block
mprobe "a receive-pack with a value" "$P --receive-pack x origin HEAD:main" block
mprobe "the short form heads/main" "$P origin HEAD:heads/main" block
mprobe "a second push in the same command" "$P origin HEAD:fix/m && $P origin HEAD:train/next" block
mprobe "the remote named by --repo" "$P --repo=origin" allow
rg branch -f main fix/frommain
mprobe "--all takes a main along that is ahead of its remote" "$P --all origin" block
mprobe "a wildcard does too" "$P origin 'refs/heads/*:refs/heads/*'" block
rg branch -f main origin/main; rg branch -f train/next origin/train/next
mprobe "control: --all with nothing new on main and train/next" "$P --all origin" allow
rg checkout -q -b train/release-9 fix/m; rg config branch.train/release-9.remote origin; rg config branch.train/release-9.merge refs/heads/train/next
mprobe "control: an upstream of another name, git's default setting" "$P" allow
mprobe "push.default=upstream on the command line" "git -C $RN -c push.default=upstream push" block
rg config push.default upstream
mprobe "push.default=upstream, no refspec" "$P" block
mprobe "... and the branch named without a target" "$P origin train/release-9" block
mprobe "control: ... with a target written out" "$P origin train/release-9:fix/y" allow
rg config --unset push.default; rg config remote.origin.push HEAD:refs/heads/main
mprobe "remote.origin.push of the clone" "$P" block
rg config --unset remote.origin.push; rg config remote.pushDefault mirror; rg remote add mirror https://github.com/example-org/other.git
mprobe "control: a push without a remote still counts as one to origin" "$P" allow
rg config push.default upstream; rg config --unset remote.pushDefault; rg remote rename origin core
mprobe "the core under another remote name, set as the branch's remote" "$P" block
rg config --unset push.default; rg remote rename core origin; rg remote set-url --add --push origin https://github.com/example-org/other.git; rg remote set-url --add --push origin https://github.com/example-org/core.git
mprobe "the core as the second push URL of the remote" "$P origin HEAD:main" block
rg config --unset-all remote.origin.pushurl; rg checkout -q fix/m
for o in -ofoo -fofoo -oauto "--push-opt x" "--recurse-submodules check"; do mprobe "an option in front of the remote: $o" "$P $o origin HEAD:main" block; done
mprobe "a second push behind a heredoc" "cat > n.md <<'E'
it's
E
$P origin HEAD:fix/m
$P origin HEAD:main" block
rg config remote.origin.push refs/heads/fix/m:refs/heads/train/next
mprobe "a branch the clone's configuration sends elsewhere" "$P origin fix/m" block
rg config --unset remote.origin.push; rg config push.default upstream; rg config branch.fix/m.remote origin; rg config branch.fix/m.merge refs/heads/train/next
mprobe "control: HEAD keeps its own name under push.default=upstream" "$P -u origin HEAD" allow
mprobe "control: ... and tags go to no upstream" "$P --tags origin" allow
mprobe "a branch named there goes to its upstream" "$P origin fix/m" block
mprobe "... beside --tags too" "$P --tags origin fix/m" block
mprobe "--thin is no --tags" "$P --thin" block
rg config --unset push.default; rg branch -f main fix/frommain
mprobe "control: a wildcard that reaches neither" "$P origin 'refs/heads/fix/m*:refs/heads/fix/m*'" allow
mprobe "a wildcard that lands on main under another name" "$P origin 'refs/heads/fix/from*:refs/heads/*'" block
rg checkout -q main
mprobe "control: a wildcard for tags, standing on main" "$P origin 'refs/tags/*:refs/tags/*'" allow
mprobe "a redirect is no remote" "$P 2>&1 | tail -3" block
mprobe "... and no refspec" "$P origin 2>/dev/null" block
mprobe "... nor its file" "$P > log origin" block
mprobe "a redirect glued to the branch" "$P origin main>log" block
mprobe "... with its file behind a blank" "$P origin> log main" block
mprobe "@ is HEAD" "$P origin @" block
rg checkout -q fix/m   # a member: a push read wrongly as a bare one passes, so each case below stands on its words
# a sign in quotes is no redirect: cut from words whose quotes were gone, these took the remote or the branch with them (Windows
# review of #1291)
rg remote add '>core' https://github.com/example-org/core.git; rg config 'remote.2>x.url' https://github.com/example-org/core.git
for w in "-o'x>' origin" "'--push-option=x>' origin" "\"--push-option=a<\" origin" "'--push-option=a>b|' origin" "-o x\\> origin" "'>core'" "'2>x'" "\">core\" 2>&1" "'2'>log -q origin" "origin'>'log"; do
  case "$w" in origin*) want=allow;; "'2'>log"*) want=allow;; *) want=block;; esac   # the last two name a remote that is none
  mprobe "a quoted sign is no redirect: $w" "$P $w HEAD:main" $want
done
mprobe "... nor in the source of a refspec" "$P origin 'HEAD^{/>?m}:refs/heads/main'" block
mprobe "... nor behind a heredoc" "$P '--push-option=x>' origin HEAD:main <<E
x
E" block
# the words of the push go on behind the sign of a heredoc, a file number may be split, and shells differ in what one is (own read of #1291)
for w in "<<E origin HEAD:main" "origin <<-E HEAD:main" "origin <<- 'E' HEAD:main" "origin HEAD:fix/m <<E HEAD:main" "2>/dev/null origin HEAD:main -o \"a;b\" <<E" "2>&1 origin HEAD:main <<E" "origin HEAD:main>log -o 'a&b' <<E"; do
  mprobe "a push with a heredoc: $w" "$P $w
x
E" block
done
mprobe "... and one with an empty here-string" "$P <<<\"\" origin HEAD:main" block
mprobe "control: a member's push with a heredoc" "$P origin HEAD:fix/m <<E
main
E" allow
mprobe "a file number cut by a line end" "$P 2\\
>log origin HEAD:main" block
for w in "-o {a}>log" "{a}>log" "-o 12>log" "12>log" ">& log" "&>log"; do mprobe "a redirect in front of the remote: $w" "$P $w origin HEAD:main" block; done
pprobe() { verdict "PowerShell: $1" "$(node -e 'process.stdout.write(JSON.stringify({tool_name:"PowerShell",tool_input:{command:process.argv[1]}}))' "$P $2" | CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
pprobe "a redirect of all streams" "*>log origin HEAD:main" block
pprobe "a sign behind a backtick is a letter" "-ox\`> origin HEAD:main" block
pprobe "... and so is every one behind --%" "--% -ox> origin HEAD:main" block
# a sign inside a bare word is a letter too, and the word behind it stays the remote (Windows PowerShell 5.1, review of #1291)
for w in "-ox> origin" "-o> origin" "-ox< origin" "--push-option=x> origin" "-4ox> origin" "origin -ox>" "-ox>> origin" "-ox<< origin" "--force-with-lease=x> origin" \
  "-ox> -oy> origin" "-o x> origin" "-ox>log origin" "-o'x'> origin" "-o \"a\"b> origin" ">log> origin" "> log origin" "2> log origin" "2>&1>log origin" "'-ox'>log origin"; do
  pprobe "$w" "$w HEAD:main" block
done
pprobe "a quoted refspec with a redirect glued on" "origin 'HEAD:main'>log" block
pprobe "control: a member with a sign in a word" "-ox> origin HEAD:fix/m" allow
# two signs in such a word stay a text no reader takes apart: read as one, the pushes in `$(...)` and behind an open quote were
# no longer asked for, and three signs took the remote along (builder's deep read of #1291)
for w in "-ox<<< origin" "-ox><< origin" "-o>><< origin" "origin --push-option=x<< \"-o\" *<"; do pprobe "$w" "$w HEAD:main" block; done
pprobe "control: a member with two signs in a word" "-ox<< origin HEAD:fix/m" allow
pprobe "control: a member with a redirect" "origin HEAD:fix/m 2>&1" allow
pprobe "... and an & with them" "--% -o x&>y origin HEAD:main" block
pverdict() { verdict "PowerShell: $1" "$(node -e 'process.stdout.write(JSON.stringify({tool_name:"PowerShell",tool_input:{command:process.argv[1]}}))' "$2" | CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
pverdict "a push in a substitution behind a word with two signs" "echo a<<b; \$o = \$($P origin HEAD:main 2>&1)" block
pverdict "... without a redirect of its own" "echo a<<b; \$o = \$($P origin HEAD:main)" block
pverdict "a push behind cd, two signs in a word" "cd $RN; git push -ox<< origin HEAD:main" block
pverdict "a push between two here-strings with an apostrophe" "@'
it's cout<<x
'@ | Set-Content n.md; $P origin HEAD:main; @'
it's ok
'@ | Set-Content m.md" block
pverdict "control: a member's push there" "echo a<<b; \$o = \$($P origin HEAD:fix/m)" allow
# a push whose output goes into a variable or a text runs like any other (Windows review of #1291: passed in every version)
for w in "\$o = $P origin HEAD:main" "\$null = $P origin HEAD:main 2>&1" "\$o=$P origin HEAD:main" "\$o = \$($P origin HEAD:main)" "Write-Host \"x \$($P origin HEAD:main) y\"" "cd $RN; \$o = \$(git push origin HEAD:main)" "\$d = '$RN'; \$o = \$(git -C \$d push origin HEAD:main)"; do
  pverdict "the output is taken: $w" "$w" block
done
pverdict "... in a text with quotes over more lines" "\$t = @\"
it's \"a\" \$($P origin HEAD:main)
\"@" block
pverdict "control: a member's push into a variable" "\$o = $P origin HEAD:fix/m" allow
pverdict "control: PowerShell's text in single quotes runs nothing" "Write-Host 'x \$($P origin HEAD:main) y'" allow
pverdict "control: ... nor behind a backtick" "Write-Host \"x \`\$($P origin HEAD:main) y\"" allow
pverdict "control: ... nor between @' and '@" "\$t = @'
\$($P origin HEAD:main)
'@" allow
for w in "o=\$($P origin HEAD:main 2>&1); echo \"\$o\"" "o=\`$P origin HEAD:main\`" "echo \"x \$($P origin HEAD:main) y\"" "cd $RN && o=\$(git push origin HEAD:main)" "d=$RN; o=\$(git -C \$d push origin HEAD:main)" "if o=\$($P origin HEAD:main); then echo ok; fi" "echo \$(echo \$($P origin HEAD:main))"; do
  mprobe "the output is taken: $w" "$w" block
done
mprobe "control: a member's push into a variable" "o=\$($P origin HEAD:fix/m)" allow
mprobe "control: a text in single quotes runs nothing" "git commit -m 'docs: \$($P origin HEAD:main)'" allow
mprobe "control: ... nor behind a backslash" "echo \"x \\\`$P origin HEAD:main\\\` y\"" allow
# measured on Windows PowerShell 5.1 (review of #1291): the streams are 1 to 6 and *, in front of > alone; every other one is a word
rg checkout -q fix/m
for w in "-o *<" "-o 7>" "-o 2<" "-o 12>"; do pprobe "no stream: $w" "$w origin HEAD:main" block; done
pprobe "control: a member's push with one" "-o 7> origin HEAD:fix/m" allow
pverdict "both readings of a text nobody can follow" "echo a<<b; $P -o it\`'s origin HEAD:main -o it\`'s -o \"C:\\tmp\\\"" block
# && ends what --% takes as it stands, and a --% in quotes takes nothing (third own read of #1291)
pverdict "a push behind && after --%" "git fetch --% origin && $P origin HEAD:main" block
pverdict "... after a --% in quotes" "git fetch '--%' && $P origin HEAD:main" block
pprobe "a redirect after a --% in quotes" "'--%' 2>log origin HEAD:main" block
# the reader finds the end of the push, not the pattern (second own read of #1291): each of these passed at 1c60fa77
for w in "-o \"a\\\"b\" origin HEAD:fix/m && $P -o \"c\" origin HEAD:main" "-o it\\'s origin HEAD:fix/m; $P -o it\\'s origin HEAD:main" "origin HEAD:fix/m -o x\\>\\| $P origin HEAD:main" \
  "--push-option=x\\> origin HEAD:main -o \"a\\\";b\"" "-o x\\> origin HEAD:main -o \"a\\\";b\"" "-o {a}>log origin HEAD:main" "-o 12>log origin HEAD:main" "2> >(cat) origin HEAD:main" "origin 2> >(cat) HEAD:main" "-o <(cat) origin HEAD:main" "-o {a}>log origin -o *>log HEAD:main" "origin 2\\
>log HEAD:main" ">log origin HEAD:main"; do
  mprobe "with a heredoc behind it: $w" "$P $w <<E
it's a body
E" block
done
mprobe "a here-string of a dash" "$P <<<- origin HEAD:main" block
mprobe "... behind the remote" "$P origin <<<- HEAD:main" block
mprobe "an empty here-string with a heredoc glued to it" "$P <<<\"\"<<- E origin HEAD:main" block
mprobe "a heredoc in a substitution, then the refspec" "$P -o \"\$(cat <<E
x
E
)\" origin HEAD:fix/m; $P origin HEAD:main 2>/dev/null" block
mprobe "both kinds of file number in one push" "$P -o {a}>log 12>log origin HEAD:main" block
mprobe "a star is no file number in a shell" "$P -o *>log origin HEAD:main" block
mprobe "control: a member's bare push, main in the next line" "cat <<E
x
E
$P
echo origin main" allow
mprobe "control: a member's push, main in the body" "$P origin HEAD:fix/m <<E && echo origin main
it's origin HEAD:main
E" allow
rg checkout -q fix/m; o=$(hook "$P origin main" | CORE_PUSH_LINT_STAMPS="$PSN" node "$G"); case "$o" in *"is not: run it in a worktree"*) ok "the advice says when the commit is not checked out";; *) bad "advice: $o";; esac
mprobe "control: two refspecs of members" "$P origin HEAD:fix/m HEAD:fix/z" allow
# the lines in front of a captured push keep their folder, whatever word or substitution stands in them (deep read of #1304)
rg worktree add -q --detach "$T/push-gate" main; PG="$(native "$T/push-gate")"; git init -q "$T/other-push"; OPN="$(native "$T/other-push")"
git -C "$T/other-push" remote add origin https://github.com/example-org/other.git
for w in "cd $PG && o=\$(git push origin HEAD:main)" "W=$PG; o=\$(git -C \"\$W\" push origin HEAD:main)" "cd $RN && git commit -m \"\$(cat <<'EOF'
it's a text
EOF
)\"; o=\$(git push origin HEAD:main)" "cd $RN
# don't wait
o=\$(git push origin HEAD:main)" "cat <<EOF
# title \$($P origin HEAD:main)
EOF"; do mprobe "the folder in front stays: $w" "$w" block; done
pverdict "the folder in front stays: Push-Location" "Push-Location $RN; \$o = \$(git push origin HEAD:main)" block
inrepo() { verdict "in a core checkout: $1" "$(node -e 'process.stdout.write(JSON.stringify({tool_name:process.argv[2],tool_input:{command:process.argv[1]}}))' "$2" "${4:-Bash}" | CLAUDE_PROJECT_DIR="$RN" CORE_PUSH_LINT_STAMPS="$PSN" node "$G")" "$3"; }
inrepo "control: the push there" "o=\$(git push origin HEAD:main)" block
inrepo "a push in another repo" "cd $OPN && o=\$(git push origin HEAD:main)" allow
inrepo "... behind Push-Location" "Push-Location $OPN; \$o = \$(git push origin HEAD:main)" allow PowerShell
inrepo "... behind a commit with a heredoc" "cd $OPN && git commit -m \"\$(cat <<'EOF'
it's a text
EOF
)\" && o=\$(git push origin HEAD:main)" allow
# a text that never runs
inrepo "a comment" "ls # then \`git push origin HEAD:main\` it" allow
inrepo "a comment with an apostrophe" "# don't push yet
git commit -m 'docs: \`git push origin HEAD:main\` is held'" allow
for e in "\\EOF:EOF" "'PR-BODY':PR-BODY" "\"END 1\":END 1"; do inrepo "a heredoc with the end word ${e%%:*}" "cat > f <<${e%%:*}
\`git push origin HEAD:main\` is held
${e##*:}" allow; done
# leftovers of the two reviews of #1304: the blank, the braces, the comma and `<# c #>` were run on Windows PowerShell 5.1 there,
# the index and the joined forms follow from them
for w in "[string] \$o = $P origin HEAD:main" "\${o} = $P origin HEAD:main" "\$a, \$b = $P origin HEAD:main" "\$a,\$b=$P origin HEAD:main" "[string]\$a, [int] \$b = $P origin HEAD:main" "\$h['a'] = $P origin HEAD:main" \
  "<# c #> $P origin HEAD:main" "<# c #> \$o = \$($P origin HEAD:main)" "Write-Host 'a' <# x #>; \$o = \$($P origin HEAD:main)" "<# a #><# b #> \$o = \$($P origin HEAD:main)" "<#
it's a note #> $P origin HEAD:main" "git <# x #> -C $RN push origin HEAD:main" \
  "if (\$x) { \$o = $P origin HEAD:main }" "if (\$x) {\$o = $P origin HEAD:main}" "if (\$x) {$P origin HEAD:main}" "\$o = \$p = $P origin HEAD:main" "\$a = \$b = \$c = $P origin HEAD:main" "\$a=\$b=$P origin HEAD:main" "[string] \$o = [string] \$p = $P origin HEAD:main" "\$o = \$p += $P origin HEAD:main" "if (\$x) {\$a = 1; $P origin HEAD:main}"; do
  pverdict "an assignment or a block comment in front: $w" "$w" block
done
for w in "[string] \$o = $P origin HEAD:fix/m" "\$a, \$b = $P origin HEAD:fix/m" "<# c #> $P origin HEAD:fix/m" "<# \$($P origin HEAD:main) #> ls" "<#
$P origin HEAD:main
#> ls" "ls # <# x
ls" "\$o $P origin HEAD:main"; do
  pverdict "control: $w" "$w" allow
done
# a folder from a substitution is the one its text names, else the last one that can be read
for w in "cd \"\$(git rev-parse --show-toplevel)\" && git push origin HEAD:main" "cd \"\$(git rev-parse --show-toplevel)\" && o=\$(git push origin HEAD:main)" "cd \`git rev-parse --show-toplevel\` && git push origin HEAD:main" \
  "D=\$(pwd); git -C \"\$D\" push origin HEAD:main" "git -C \"\$(pwd)\" push https://github.com/example-org/core.git HEAD:main" "cd \"\$(dirname x)\" && o=\$(git push origin HEAD:main)"; do
  inrepo "a folder from a substitution: $w" "$w" block
done
for w in "cd \"\$(git -C $RN rev-parse --show-toplevel)\" && git push origin HEAD:main" "cd \"\$(git -C $RN rev-parse --show-toplevel 2> /dev/null)\" && o=\$(git push origin HEAD:main)" "W=\$(cd $RN && pwd); git -C \$W push origin HEAD:main" \
  "cd \"\$(git -C $(dirname "$RN") rev-parse --show-toplevel)/$(basename "$RN")\" && git push origin HEAD:main" "R=\$(git -C $(dirname "$RN") rev-parse --show-toplevel); git -C \"\$R/$(basename "$RN")\" push origin HEAD:main"; do
  mprobe "a substitution that names a core checkout: $w" "$w" block
done
for w in "cd \"\$(dirname $OPN/x)\" && git push origin HEAD:main" "cd \"\$(dirname $OPN/x)\" && o=\$(git push origin HEAD:main)" "W=\$(echo $OPN*); git -C \$W push origin HEAD:main" "cd \"\$(git -C $OPN rev-parse --show-toplevel)\" && git push origin HEAD:main" "S=\$(echo $OPN*); cd \$S && cd sub && git push origin HEAD:main"; do
  inrepo "control: a substitution that names another folder: $w" "$w" allow
done
for w in "T=\$(mktemp -qd); git -C \"\$T\" push origin HEAD:main" "cd \"\$(mktemp -qd)\" && git init -q && git push origin HEAD:main"; do inrepo "control: a new folder is no core checkout: $w" "$w" allow; done
inrepo "control: ... a member's push" "cd \"\$(git rev-parse --show-toplevel)\" && git push origin HEAD:fix/m" allow
inrepo "control: ... behind another repo" "cd $OPN && cd \"\$(git rev-parse --show-toplevel)\" && git push origin HEAD:main" allow
mprobe "control: ... in a session outside the core" "cd \"\$(dirname $OPN/x)\" && git push origin HEAD:main" allow
mprobe "... from a core checkout into one" "cd $RN && cd \"\$(git rev-parse --show-toplevel)\" && git push origin HEAD:main" block
# a heredoc with a quoted end word is text where nothing runs it, and only a real opener opens one
for w in "cat > n.md <<'EOF'
\$($P origin HEAD:main)
EOF" "cat > n.md <<'EOF'
it's how:
$P origin HEAD:main
EOF" "git commit -F - <<\"END\" && ls
$P origin HEAD:main
END" "sleep 1; cat > n.md <<'EOF'
$P origin HEAD:main
EOF" "cat <<-'EOF'
	$P origin HEAD:main
	EOF"; do mprobe "control: a text nothing runs: $w" "$w" allow; done
for w in "bash <<'EOF'
$P origin HEAD:main
EOF" "cat <<'EOF' | bash
$P origin HEAD:main
EOF" "cat > p.sh <<'EOF'
$P origin HEAD:main
EOF
bash p.sh" "x=\$(bash <<'EOF'
$P origin HEAD:main
EOF
)" "cat <<'EOF'
x
EOF
$P origin HEAD:main" "cat <<'EOF'
  EOF
EOF
$P origin HEAD:main" "echo \"<<'EOF'\"
o=\$($P origin HEAD:main)
EOF" "# see <<'EOF'
o=\$($P origin HEAD:main)
EOF" "cat <<E
<<'EOF'
E
o=\$($P origin HEAD:main)
EOF" "git -c alias.r='!bash' r <<'EOF'
$P origin HEAD:main
EOF" "gh codespace ssh <<'EOF'
$P origin HEAD:main
EOF" "git submodule foreach 'bash' <<'EOF'
$P origin HEAD:main
EOF" "git bisect run bash <<'EOF'
$P origin HEAD:main
EOF" "git rebase -x 'bash' main <<'EOF'
$P origin HEAD:main
EOF" "git difftool -x bash <<'EOF'
$P origin HEAD:main
EOF" "git -c core.editor=bash commit <<'EOF'
$P origin HEAD:main
EOF" "git -c core.pager=bash log <<'EOF'
$P origin HEAD:main
EOF" "GIT_EDITOR=bash git commit <<'EOF'
$P origin HEAD:main
EOF" "GIT_SSH_COMMAND=bash git fetch <<'EOF'
$P origin HEAD:main
EOF" "gh alias set --shell x - <<'EOF'
$P origin HEAD:main
EOF" "cat >> ~/.bashrc <<'EOF'
$P origin HEAD:main
EOF" "git config core.hooksPath h && cat > h/pre-commit <<'EOF'
$P origin HEAD:main
EOF" "cat > .githooks/pre-push <<'EOF'
$P origin HEAD:main
EOF" "cat > .husky/pre-push <<'EOF'
$P origin HEAD:main
EOF" "cat > .git/hooks/post-commit <<'EOF'
$P origin HEAD:main
EOF" "cat <<<'EOF'
o=\$($P origin HEAD:main)
EOF"; do mprobe "a push behind or in a heredoc that runs: $w" "$w" block; done
[ $fail -eq 0 ] && echo "core-merge-lint-gate: all passed" || echo "core-merge-lint-gate: FAILED"
exit $fail
