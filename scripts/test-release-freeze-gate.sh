#!/usr/bin/env bash
# covers: release-freeze-gate
# test-release-freeze-gate.sh — while a release scope is open, a command that starts a NEW branch on the release's repo
# is held unless the branch is in the scope or the operator's quoted word stands in the command (operator 2026-11-06).
# Both directions, no network: the "core" is a throwaway repo whose origin URL ends in agent-brain.git.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject GATE helpers/release-freeze-gate.cjs
. "$(dirname "$0")/git-sandbox.sh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/brain/.claude-state"
git init -q -b main "$T/core"
git -C "$T/core" remote add origin https://example.invalid/o/agent-brain.git
git -C "$T/core" commit -q --allow-empty -m init
git init -q -b main "$T/suite"
git -C "$T/suite" remote add origin https://example.invalid/o/some-suite.git
CORE="$(native "$T/core")"; SUITE="$(native "$T/suite")"

WORD='"\"cut the beta now\" 2026-11-12"'   # operator_word as a JSON string
scope() { # $1 status, $2 JSON list of items, [$3 operator_word JSON string; default $WORD]
  printf '{"version": "2.1.4", "repo": "agent-brain", "status": "%s", "operator_word": %s, "items": %s, "excluded": {"feat/out": "later"}}\n' \
    "$1" "${3:-$WORD}" "$2" > "$T/brain/.claude-state/release-scope.json"
}

probe() { # $1 label, $2 command, $3 block|allow, [$4 cwd]
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"${4:-$CORE}\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}"
  else [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}

scope open '["feat/listed", "agent-brain#5"]'
probe "worktree add -b, branch not in the scope" "git -C $CORE worktree add ../wt -b feat/new" block
probe "worktree add -b, branch in the scope" "git -C $CORE worktree add ../wt -b feat/listed" allow
probe "checkout -b in the core's working dir, not listed" "git checkout -b feat/new" block
probe "switch -c after another command, not listed" "git status && git switch -c feat/new" block
probe "switch --create=, not listed" "git switch --create=feat/new" block
probe "an excluded branch is named in the scope" "git switch -c feat/out" allow
probe "gh pr create --head, not listed" "gh pr create --head feat/new --title x --body y" block
probe "gh pr create --repo of the release, listed head" "gh pr create -R o/agent-brain -H feat/listed -t x -b y" allow
probe "gh pr create on the current branch (main), not listed" "gh pr create --title x --body y" block
probe "a new branch in another repo" "git -C $SUITE checkout -b feat/new" allow "$SUITE"
probe "gh pr create for another repo" "gh pr create --repo o/some-suite --head feat/new -t x -b y" allow
probe "plain checkout of an existing branch is no new work" "git checkout main" allow
probe "a commit message naming the command is no command" "git commit -m 'git checkout -b feat/new'" allow
probe "marker with the operator's quoted word and date" "git checkout -b feat/new # SCOPE-OK: \"start it now\" 2026-11-06" allow
probe "marker without a quotation" "git checkout -b feat/new # SCOPE-OK: the operator agreed" block
git -C "$T/core" tag v2.1.4
probe "open scope whose tag v2.1.4 already stands reads as closed" "git checkout -b feat/new" allow
git -C "$T/core" tag -d v2.1.4 >/dev/null
probe "tag removed again: the open scope holds" "git checkout -b feat/new" block
# The tag on the remote counts (macOS 2026-12-05: v2.1.8 on the remote, the local checkout had not fetched it, a new PR
# was held). The "remote" is a local bare repo named agent-brain.git, so no network is touched.
mkdir -p "$T/o"; git init -q --bare -b main "$T/o/agent-brain.git"
git -C "$T/core" remote set-url origin "$(native "$T/o/agent-brain.git")"
git -C "$T/core" push -q origin main 2>/dev/null
probe "negative control: the remote has no tag either - holds" "git checkout -b feat/new" block
git -C "$T/o/agent-brain.git" tag v2.1.4 main
probe "tag only on the remote, not fetched here: reads as closed" "git checkout -b feat/new" allow
git -C "$T/o/agent-brain.git" tag -d v2.1.4 >/dev/null
git -C "$T/core" remote set-url origin https://example.invalid/o/agent-brain.git
# No scope before a pin is due (operator 2026-11-12): an open scope without the operator's word was opened while the
# train still collected - it holds nothing.
# Release path train/next (2026-12-09): once the scope records the cut (head sha + branch), new branches and PRs elsewhere
# are not held; only a push to the cut branch that is not the cut itself is.
git -C "$T/core" checkout -q -b train/next
git -C "$T/core" commit -q --allow-empty -m "release commit"
CUT=$(git -C "$T/core" rev-parse HEAD)
scope open '["feat/listed"]'
probe "negative control, no head recorded: a new branch is held as before" "git -C $CORE switch -c feat/after-cut" block
node -e 'const f=process.argv[1];const j=JSON.parse(require("fs").readFileSync(f,"utf8"));j.head=process.argv[2];j.branch="train/next";require("fs").writeFileSync(f,JSON.stringify(j))' \
  "$(native "$T/brain/.claude-state/release-scope.json")" "$CUT"
probe "cut recorded: a new branch outside the scope is not held" "git -C $CORE switch -c feat/after-cut" allow
probe "cut recorded: gh pr create into train/next is not held" "gh pr create -R o/agent-brain -H feat/after-cut -B train/next -t x -b y" allow
probe "cut recorded: pushing the cut itself to train/next passes" "git -C $CORE push origin train/next" allow
probe "cut recorded: a bare push on train/next at the cut passes" "git -C $CORE push" allow
git -C "$T/core" commit -q --allow-empty -m "merged after the cut"
probe "cut recorded: a push to train/next past the cut is held" "git -C $CORE push origin train/next" block
probe "cut recorded: a bare push on train/next past the cut is held" "git -C $CORE push" block
probe "cut recorded: HEAD:train/next past the cut is held" "git -C $CORE push origin HEAD:refs/heads/train/next" block
probe "cut recorded: a push of another branch passes" "git -C $CORE push origin feat/after-cut" allow
probe "cut recorded: the operator's quoted word passes the push" "git -C $CORE push origin train/next # SCOPE-OK: \"push it now\" 2026-12-09" allow
probe "cut recorded: a push to train/next of another repo passes" "git -C $SUITE push origin train/next" allow "$SUITE"
git -C "$T/core" reset -q --hard "$CUT"
probe "cut recorded, at the cut: push --delete of train/next is held (N4)" "git -C $CORE push --delete origin train/next" block
probe "cut recorded, at the cut: push -d of train/next is held (N4)" "git -C $CORE push -d origin train/next" block
probe "cut recorded, at the cut: push :train/next is held (N4)" "git -C $CORE push origin :train/next" block
probe "cut recorded: push --delete of another branch passes" "git -C $CORE push --delete origin feat/old" allow
# B2 (#914 review): gh pr merge into the cut branch moves the release server-side
export RELEASE_FREEZE_PR_BASE='{"999":"train/next","998":"main"}'
probe "cut recorded: gh pr merge of a PR based on train/next is held (B2)" "gh pr merge 999 -R o/agent-brain --squash" block
probe "cut recorded: gh pr merge of a PR based on main passes" "gh pr merge 998 -R o/agent-brain --squash" allow
probe "cut recorded: gh pr merge with an unreadable base is held" "gh pr merge 997 -R o/agent-brain --squash" block
probe "cut recorded: gh pr merge into train/next of another repo passes" "gh pr merge 999 -R o/some-suite --squash" allow
probe "cut recorded: a PR URL of the core from another cwd is held (B2b)" "gh pr merge https://github.com/o/agent-brain/pull/999 --squash" block "$SUITE"
probe "cut recorded: a PR URL of another repo passes (control)" "gh pr merge https://github.com/o/some-suite/pull/999 --squash" allow "$SUITE"
probe "cut recorded: the operator's quoted word passes the merge" "gh pr merge 999 -R o/agent-brain --squash # SCOPE-OK: \"merge it now\" 2026-12-09" allow
git -C "$T/core" checkout -q main
scope open '["feat/listed"]'
probe "no cut recorded: gh pr merge into train/next is not this gate's (old behaviour)" "gh pr merge 999 -R o/agent-brain --squash" allow
# ROLLING TRAIN before the cut (operator 2026-12-11): a scope listing train/next lets the next train's work start
# (branches, PRs, reviews) and holds only what would move train/next - a push to it and a merge into it
scope open '["train/next", "agent-brain#5"]'
probe "rolling, not cut: a new branch for the next train" "git -C $CORE worktree add ../wt -b feat/next-train" allow
probe "rolling, not cut: gh pr create for the next train" "gh pr create -R o/agent-brain -H feat/next-train -B train/next -t x -b y" allow
probe "rolling, not cut: a push to train/next" "git -C $CORE push origin HEAD:train/next" block
export RELEASE_FREEZE_PR_BASE='{"777": "train/next", "778": "main"}'
probe "rolling, not cut: a merge into train/next" "gh pr merge 777 -R o/agent-brain --merge" block
probe "rolling, not cut: a merge into another base" "gh pr merge 778 -R o/agent-brain --merge" allow
export RELEASE_FREEZE_PR_BASE='{"5": "train/next"}'
probe "rolling, not cut: a merge of a PR the scope lists lands (a release fix before the cut)" "gh pr merge 5 -R o/agent-brain --merge" allow
unset RELEASE_FREEZE_PR_BASE
scope open '["feat/listed"]' '""'
probe "open scope without the operator's word holds nothing" "git checkout -b feat/new" allow
scope closed '[]'
probe "closed scope" "git checkout -b feat/new" allow
rm -f "$T/brain/.claude-state/release-scope.json"
probe "no scope file" "git checkout -b feat/new" allow
printf 'not json' > "$T/brain/.claude-state/release-scope.json"
probe "unreadable scope file fails open" "git checkout -b feat/new" allow

fixture_end
