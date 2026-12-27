#!/usr/bin/env bash
# covers: watch-gate close-stamp
# Fixture test for helpers/watch-gate.cjs — both directions.
# The must-block case is the incident itself (2026-10-09): an answer pushed into the
# shared-memory repo, addressed to another instance, turn ended, no watcher — the
# follow-up request only surfaced when the operator asked. Must-allow cases carry the
# weight: a live watcher (plain or inside collab-watch), a closed entry (`status: info`),
# a note to oneself, someone else's entry, a push in an EARLIER turn, a re-issue. A dead
# pid in the lock (an expired Monitor) must count as not armed. CI side (2026-10-13): a push
# into a checkout with workflows, a PR or a merge naming a repo, each without a ci-watch on
# that repo in the turn, must block; a push into a repo without workflows must not. Hand step
# (2026-10-11): a request to the human in the reply without a waiter in the turn must block; a
# Monitor or background waiter, a visible "⚙ no watcher:" line, past tense and a quoted request
# must not. GitHub side: a ticket or a question in a thread without a repo watch must block.
# Report ask (2026-11-27): "tell me when X" in a turn without any read must block; after a read and with a
# waiter it must not. Case selection: --only / --skip run exactly the named cases, an unknown name is said.
# Usage: bash scripts/test-watch-gate.sh (exit 0 = pass)
set -u
T="$(mktemp -d)"
SLEEPERS=()
trap 'for p in ${SLEEPERS[@]+"${SLEEPERS[@]}"}; do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT  # OS-22
G="$(cd "$(dirname "$0")" && pwd)/../helpers/watch-gate.cjs"
# Offline: a fake gh answers "does the named repo have workflows?" — o/plain has none (404),
# o/down cannot be measured (network error), every other repo has one.
# A node script, not a shell script: the gate runs it through node, which works on every OS
# (Windows node cannot exec a shebang file — OS-3, "a fixture hands a shell script to a native process").
printf '%s\n' 'const a = process.argv.slice(2).join(" ");' \
  'if (a.includes("repos/o/plain/")) { process.stderr.write("gh: Not Found (HTTP 404)\n"); process.exit(1); }' \
  'if (a.includes("repos/o/down/")) { process.stderr.write("error connecting to api.github.com\n"); process.exit(1); }' \
  'process.stdout.write("1\n");' > "$T/fake-gh.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$G" ] || { echo "  FAIL gate missing: $G"; exit 1; }

# OS-3: node opens these paths; a Git-Bash /tmp path would not resolve on Windows.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
export WATCH_GATE_GH="$(native "$T/fake-gh.cjs")"
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }

SM="$T/brain-shared-memory"
fresh() { # a new history, so exactly the next entry is in range
  rm -rf "$SM"; git init -q "$SM"; mkdir -p "$SM/core"
  git -C "$SM" config user.email t@t; git -C "$SM" config user.name t; git -C "$SM" config core.autocrlf false
}
fresh
entry() { # $1 file, $2 von, $3 audience, [$4 status]
  { echo '---'; echo "name: x"; echo 'metadata:'; echo "  von: $2"; echo "  audience: $3"
    [ -n "${4:-}" ] && echo "  status: $4"; echo '---'; echo body; } > "$SM/core/$1"
  git -C "$SM" add -A; git -C "$SM" commit -q -m "$1"
}

user() { printf '{"timestamp":"%s","message":{"role":"user","content":%s}}\n' "${2:-2020-01-01T00:00:00Z}" "$(js "$1")"; }
tool() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"%s","input":{"command":%s%s}}]}}\n' \
  "$1" "$(js "$2")" "${3:+,\"run_in_background\":true}"; }
asst() { printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$1")"; }
PUSH="cd ~/Projects/brain-shared-memory && git commit -q -m x && git push -q"

GA=()
gate() { # $1 transcript, $2 project root, [$3 stop_hook_active]; $SID = session id, GA = gate argv (array)
  printf '{"transcript_path":"%s","stop_hook_active":%s,"session_id":"%s"%s}' "$(native "$1")" "${3:-false}" "${SID:-}" "${XP:-}" \
    | CLAUDE_PROJECT_DIR="$(native "$2")" SHARED_MEMORY_REPO="$(native "$SM")" SHARED_MEMORY_SELF="ws" \
      node "$G" ${GA[@]+"${GA[@]}"} 2>&1   # OS-22: an empty array under set -u
}
check() { # $1 name, $2 transcript, $3 block|allow, $4 project root, [$5 stop_hook_active]
  local out
  out="$(gate "$2" "$4" "${5:-false}")"
  if [ "$3" = block ]; then
    case "$out" in *'"decision":"block"'*) ok "$1 blocks";; *) bad "$1 did not block: '$out'";; esac
  else
    [ -z "$out" ] && ok "$1 allows" || bad "$1 blocked wrongly: '$out'"
  fi
}
live_lock() { sleep 60 & SLEEPERS+=("$!"); mkdir -p "$(dirname "$1")"; echo "$!" > "$1"; }

R="$T/brain"; mkdir -p "$R"

# --- the incident: answer to another party pushed, no watcher
entry answer.md ws mac
{ user "bitte windows checks starten"; tool Bash "$PUSH"; asst "done"; } > "$T/t1.jsonl"
check "pushed answer to another party, no watcher" "$T/t1.jsonl" block "$R"

# notifications inside the turn are not a boundary
{ user "go"; tool Bash "$PUSH"; user "<task-notification>agent done</task-notification>"; asst "ok"; } > "$T/t2.jsonl"
check "push, then a task notification" "$T/t2.jsonl" block "$R"

# a skill loaded through the Skill tool (isMeta + sourceToolUseID) is no boundary either: the
# push before it stays in the turn (measured 2026-10-20 on the Windows instance)
SKILL_REC='{"isMeta":true,"sourceToolUseID":"toolu_x","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: x"}]}}'
{ user "go"; tool Bash "$PUSH"; echo "$SKILL_REC"; asst "ok"; } > "$T/t2s.jsonl"
check "push, then a loaded skill's text" "$T/t2s.jsonl" block "$R"

# an expired Monitor leaves a dead pid
mkdir -p "$R/.claude-state"; echo 999999 > "$R/.claude-state/shared-memory-watch.pid"
check "lock with a dead pid (expired watch)" "$T/t1.jsonl" block "$R"

# a plain shared-memory watcher sees no GitHub reply (operator 2026-12-07: a train check came as a PR comment)
live_lock "$R/.claude-state/shared-memory-watch.pid"
check "only a plain shared-memory watcher, GitHub unwatched" "$T/t1.jsonl" block "$R"
rm -f "$R/.claude-state/shared-memory-watch.pid"

# --- must allow
live_lock "$R/.claude-state/collab-watch/shared-memory-watch.pid"
live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
check "live collab-watch (shared memory and GitHub)" "$T/t1.jsonl" allow "$R"
rm -rf "$R/.claude-state"

check "re-issue (stop_hook_active)" "$T/t1.jsonl" allow "$R" true
{ cat "$T/t1.jsonl"; user "Stop hook feedback: WATCH-GATE: ..."; asst "nothing awaited: pure log line"; } > "$T/t3.jsonl"
check "second stop in the same turn" "$T/t3.jsonl" allow "$R"
# Own echo by LABEL (operator 2026-10-10: no codes in the stop lines): behind the dispatcher the
# gate gets stop_check.label and its line carries no token; another check's line is not its own.
XP=',"stop_check":{"label":"WATCHER","marker":"WATCH-GATE"}'
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
WATCHER — a watcher is missing"; asst "nothing awaited: pure log line"; } > "$T/t3l.jsonl"
check "second stop in the same turn, echo by label" "$T/t3l.jsonl" allow "$R"
{ cat "$T/t1.jsonl"; user "Stop hook feedback:
CLASS — gate.cjs changed"; asst "ok"; } > "$T/t3f.jsonl"
check "another check's line is not its own echo" "$T/t3f.jsonl" block "$R"
XP=''
{ cat "$T/t1.jsonl"; user "next question" "2099-01-01T00:00:00Z"; asst "answer"; } > "$T/t4.jsonl"
check "push was in an earlier turn" "$T/t4.jsonl" allow "$R"
# The window is applied per commit (measured 2026-10-25 in shared-reach-check's fixture): a commit with
# an OLDER date on top (a pull of another machine's work, a rebase) must not hide the answer below it.
fresh; entry answer2.md ws mac
GIT_COMMITTER_DATE="2019-01-01T00:00:00Z" GIT_AUTHOR_DATE="2019-01-01T00:00:00Z" entry older-on-top.md other other
{ user "go" "2026-01-01T00:00:00Z"; tool Bash "$PUSH"; asst "done"; } > "$T/t4o.jsonl"
check "answer below a commit with an older date" "$T/t4o.jsonl" block "$R"
fresh; entry answer.md ws mac
{ user "go"; tool Bash "cd ~/Projects/other && git push -q"; } > "$T/t5.jsonl"
check "push to another repo" "$T/t5.jsonl" allow "$R"

# --- shared-memory-post.py --push commits and pushes in one call, no `git push` in the line (review of #1141, 2026-12-21:
# a request posted that way ended the turn with no watcher)
post_case() { # $1 name, $2 block|allow, $3 command, [$4 tool]
  { user "go"; tool "${4:-Bash}" "$3"; asst "posted"; } > "$T/post.jsonl"
  check "$1" "$T/post.jsonl" "$2" "$R"
}
PA="request --area core --to mac --title t"
P3="python""3"  # test data, never run; split so the bare-interpreter lint does not read it as a call
post_case "post --push" block "$P3 core/scripts/shared-memory-post.py $PA --body x --push"
post_case "post --push, py launcher, quoted absolute path" block "py -3 \"/x y/core/scripts/shared-memory-post.py\" $PA --push --body x"
post_case "post --push through env -C, with an assignment" block "A=b env -C /x/brain python core/scripts/shared-memory-post.py $PA --push"
post_case "post --push behind cd, continued lines" block "cd /x && $P3 core/scripts/shared-memory-post.py $PA \\
  --body x \\
  --push"
post_case "post --push, the script in a variable" block "P=/x/scripts/shared-memory-post.py; $P3 \"\$P\" $PA --push"
post_case "post --push inside bash -c" block "bash -c '$P3 core/scripts/shared-memory-post.py $PA --push'"
post_case "post --push after its body file, written by a heredoc" block "cat > /tmp/b.md <<'X'
it's the body
X
$P3 core/scripts/shared-memory-post.py $PA --body-file /tmp/b.md --push"
post_case "post --push with a heredoc body" block "$P3 core/scripts/shared-memory-post.py $PA --body \"\$(cat <<'X'
it's the body
X
)\" --push"
post_case "post --push in PowerShell, continued line" block "& python \"C:\\x y\\shared-memory-post.py\" $PA \`
  --push" PowerShell
post_case "post without --push" allow "$P3 core/scripts/shared-memory-post.py $PA --body \"then --push\""
post_case "post --push --help" allow "$P3 core/scripts/shared-memory-post.py --push --help"
post_case "grep for the call" allow "grep -n -- --push core/scripts/shared-memory-post.py"
post_case "cat of the script" allow "cat core/scripts/shared-memory-post.py --push"
post_case "echo of the call" allow "echo $P3 core/scripts/shared-memory-post.py request --push"
post_case "commit message with the call" allow "git commit -q -m \"docs; $P3 core/scripts/shared-memory-post.py request --push\""
post_case "the call only in a heredoc's text" allow "cat > /tmp/n.md <<'X'
$P3 core/scripts/shared-memory-post.py request --push
X"
post_case "another module run on the script" allow "$P3 -m py_compile core/scripts/shared-memory-post.py --push"

fresh; entry info.md ws mac info
check "entry closed with status: info" "$T/t1.jsonl" allow "$R"
fresh; entry self.md ws ws
check "note addressed to this instance only" "$T/t1.jsonl" allow "$R"
fresh; entry foreign.md mac ws
check "entry pulled in from another instance" "$T/t1.jsonl" allow "$R"

# --- LOG.md messages (2026-10-16: a request and its answer, both LOG headings, were invisible)
logentry() { # $1 heading after the date, e.g. "ws — AN mac: please check"
  mkdir -p "$SM/ops"; printf '## 2026-10-16 · %s\nbody\n\n' "$1" >> "$SM/ops/LOG.md"
  git -C "$SM" add -A; git -C "$SM" commit -q -m log
}
fresh; logentry "ws — AN mac: please run the fixture"
check "LOG request to another party, no watcher" "$T/t1.jsonl" block "$R"
fresh; logentry "ws (second session) — AN mac + win: please check"
check "LOG request, session-tagged sender, two addressees" "$T/t1.jsonl" block "$R"
fresh; logentry "ws — AN mac (status: open): fix needed"
check "LOG request with an open status" "$T/t1.jsonl" block "$R"
fresh; logentry "ws — AN mac (status: done): re fixture — 27/27"
check "LOG answer closed with status: done" "$T/t1.jsonl" allow "$R"
fresh; logentry "ws — AN ws: note to self"
check "LOG note addressed to this instance only" "$T/t1.jsonl" allow "$R"
fresh; logentry "mac — AN ws: please take over"
check "LOG entry from another instance" "$T/t1.jsonl" allow "$R"
fresh; logentry "ws — status line without an addressee"
check "LOG heading without AN is no message" "$T/t1.jsonl" allow "$R"
fresh; logentry "ws — AN mac: please run the fixture"
live_lock "$R/.claude-state/collab-watch/shared-memory-watch.pid"
live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
check "LOG request with a live collab watch" "$T/t1.jsonl" allow "$R"
rm -rf "$R/.claude-state"

# --- a further shared-memory channel (shared_channels.py, 2026-10-24): case (a) holds for a push
# into it, and only that channel's own watcher (collab-watch: <state>/shared-memory-<label>/) counts
DEV="$T/devices-repo"; git init -q "$DEV"; mkdir -p "$DEV/core"
git -C "$DEV" config user.email t@t; git -C "$DEV" config user.name t; git -C "$DEV" config core.autocrlf false
{ echo '---'; echo 'name: x'; echo 'metadata:'; echo '  von: ws'; echo '  audience: mac'; echo '---'; echo body; } > "$DEV/core/ask.md"
git -C "$DEV" add -A; git -C "$DEV" commit -q -m ask
mkdir -p "$R/.claude/rules"
printf '{"channels": [{"label": "devices", "repo": "%s"}]}\n' "$(native "$DEV")" > "$R/.claude/rules/shared-memory-channels.json"
fresh   # the default shared memory has nothing new in this turn
{ user "go"; tool Bash "git -C $(native "$DEV") push -q"; asst "posted"; } > "$T/d1.jsonl"
check "request pushed into a further channel, no watcher" "$T/d1.jsonl" block "$R"
live_lock "$R/.claude-state/shared-memory-watch.pid"
check "  ... the default channel's watcher does not cover it" "$T/d1.jsonl" block "$R"
live_lock "$R/.claude-state/collab-watch/shared-memory-devices/shared-memory-watch.pid"
check "  ... its own watcher inside collab-watch does" "$T/d1.jsonl" allow "$R"
rm -rf "$R/.claude-state" "$R/.claude"
fresh; logentry "ws — AN mac: please run the fixture"   # the state the cases below expect

# --- PR side
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst "PR #1"; } > "$T/p1.jsonl"
check "PR created, no watch" "$T/p1.jsonl" block "$R"
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; tool Monitor "bash core/scripts/watch-pr.sh o/r 1 60"; } > "$T/p2.jsonl"
check "PR created, watch-pr armed in the turn" "$T/p2.jsonl" allow "$R"
live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
check "PR created, collab-watch repo watch lives" "$T/p1.jsonl" allow "$R"
rm -rf "$R/.claude-state"

# --- review-mirror (operator 2026-12-07): a review act on GitHub is mirrored into the shared memory in the same turn
{ user "review it"; tool Bash "gh pr review 5 -R o/r --comment --body-file b.md"; asst "reviewed"; } > "$T/rm1.jsonl"
check "review on GitHub without a shared-memory entry" "$T/rm1.jsonl" block "$R"
{ user "review it"; tool Bash "gh pr review 5 -R o/r --comment --body-file b.md"; tool Bash "python3 core/scripts/shared-memory-post.py note --area core --to x --title 'review of o/r#5' --body-file m.md"; } > "$T/rm2.jsonl"
check "review mirrored by shared-memory-post in the turn" "$T/rm2.jsonl" allow "$R"
{ user "merge"; tool Bash "gh pr merge 5 -R o/r --merge"; } > "$T/rm3.jsonl"
check "a merge without a mirror" "$T/rm3.jsonl" block "$R"
{ user "read"; tool Bash "gh api repos/o/r/issues/5/comments --jq '.[].body'"; tool Bash "gh pr view 5 -R o/r"; } > "$T/rm4.jsonl"
check "reading comments through the API is no review act (control)" "$T/rm4.jsonl" allow "$R"
{ user "comment"; tool Bash "gh api repos/o/r/issues/5/comments -f body=ok"; } > "$T/rm5.jsonl"
check "a comment posted through the API without a mirror" "$T/rm5.jsonl" block "$R"
# a collab-watch with its own COLLAB_WATCH_STATE (measured 2026-10-15, Windows instance): the
# variable lives on the Monitor command, so the gate finds the dir only through the registry
OWN="$T/own-state"
live_lock "$OWN/repo-activity-o.pid"
check "PR created, own-state collab-watch not registered" "$T/p1.jsonl" block "$R"
mkdir -p "$R/.claude-state"; (cygpath -m "$OWN" 2>/dev/null || echo "$OWN") > "$R/.claude-state/collab-watch-states"  # Windows form, as collab-watch.sh writes it
check "PR created, own-state collab-watch registered" "$T/p1.jsonl" allow "$R"
live_lock "$OWN/shared-memory-watch.pid"
check "pushed answer, own-state collab-watch registered" "$T/t1.jsonl" allow "$R"
rm -rf "$R/.claude-state" "$OWN"

# --- CI side (measured 2026-10-13): a push into a checkout with Actions workflows starts a run.
# Four of five such pushes that session had a ci-watch; the fifth went red and nobody saw it.
CI="$T/cirepo"; git init -q "$CI"; mkdir -p "$CI/.github/workflows"; echo "name: ci" > "$CI/.github/workflows/ci.yml"
git -C "$CI" remote add origin https://github.com/o/r.git
PLAIN="$T/plainrepo"; git init -q "$PLAIN"; git -C "$PLAIN" remote add origin https://github.com/o/plain.git
CIN="$(native "$CI")"; PLAINN="$(native "$PLAIN")"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; asst "pushed"; } > "$T/c1.jsonl"
check "push into a repo with CI, no ci-watch" "$T/c1.jsonl" block "$R"
# push is git's SUBCOMMAND (measured 2026-10-25, macOS): a local commit whose message says "push"
# started no run; a push through a quoted -C path with a blank did.
{ user "fix"; tool Bash "git -C $CIN commit -q -m \"pin bump, push after review\""; asst "committed"; } > "$T/c1m.jsonl"
check "local commit whose message says push" "$T/c1m.jsonl" allow "$R"
CIQ="$T/ci repo"; git init -q "$CIQ"; mkdir -p "$CIQ/.github/workflows"; echo "name: ci" > "$CIQ/.github/workflows/ci.yml"
git -C "$CIQ" remote add origin https://github.com/o/r.git
{ user "fix"; tool Bash "git -C \"$(native "$CIQ")\" push -q origin x"; asst "pushed"; } > "$T/c1q.jsonl"
check "push through a quoted -C path with a blank, no ci-watch" "$T/c1q.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash core/scripts/ci-watch.sh pr o/r 7" bg; } > "$T/c2.jsonl"
check "push, ci-watch pr armed in the background" "$T/c2.jsonl" allow "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Monitor "bash core/scripts/ci-watch.sh ref o/r main"; } > "$T/c3.jsonl"
check "push, ci-watch ref armed via Monitor" "$T/c3.jsonl" allow "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash core/scripts/ci-watch.sh pr o/other 7" bg; } > "$T/c4.jsonl"
check "negative control: ci-watch on another repo" "$T/c4.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash core/scripts/ci-watch.sh pr o/r 7"; } > "$T/c5.jsonl"
check "negative control: a foreground ci-watch call is not a watch" "$T/c5.jsonl" block "$R"
# a quoted script path (Windows paths with spaces): the closing quote sits between `.sh` and the blank
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash \"C:/tools/x y/ci-watch.sh\" pr o/r 7" bg; } > "$T/c6.jsonl"
check "push, ci-watch armed with a quoted script path" "$T/c6.jsonl" allow "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash 'C:/x/ci-watch.sh' pr o/other 7" bg; } > "$T/c7.jsonl"
check "negative control: quoted path, another repo" "$T/c7.jsonl" block "$R"
# the swapped form `pr <n> <owner/repo>` ci-watch.sh takes since #492 (Windows review: the gate reported no watch)
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash core/scripts/ci-watch.sh pr 7 o/r" bg; } > "$T/c8.jsonl"
check "push, ci-watch armed in the swapped form" "$T/c8.jsonl" allow "$R"
{ user "fix"; tool Bash "git -C $CIN push -q origin x"; tool Bash "bash core/scripts/ci-watch.sh pr 7 o/other" bg; } > "$T/c9.jsonl"
check "negative control: swapped form, another repo" "$T/c9.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $PLAINN push -q origin x"; } > "$T/c6.jsonl"
check "push into a repo without workflows" "$T/c6.jsonl" allow "$R"
# A workflow that runs only on main and on PRs starts nothing for a feature-branch push (measured 2026-11-16, macOS:
# four suite branches pushed, zero runs, a watcher demanded for each). The form the suites use, then the list form.
MO="$T/mainonly"; git init -q "$MO"; mkdir -p "$MO/.github/workflows"; git -C "$MO" remote add origin https://github.com/o/r.git
printf 'name: CI\non:\n  push:\n    branches: [main]\n    tags: ["v*"]\n  pull_request:\njobs: {}\n' > "$MO/.github/workflows/ci.yml"
MON="$(native "$MO")"
{ user "fix"; tool Bash "git -C $MON push -q -u origin fix/thing"; asst "pushed"; } > "$T/w1.jsonl"
# Windows review 2026-11-17 (finding on #557): a quiet push to an EXISTING branch runs `pull_request` (synchronize) -
# the follow-up commit on an open PR. Without `[new branch]` in the output it is a run.
check "quiet push to a feature branch, pull_request workflow: a run (follow-up on an open PR)" "$T/w1.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $MON push -q origin main"; asst "pushed"; } > "$T/w2.jsonl"
check "push to main of that repo, no ci-watch" "$T/w2.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $MON push -q origin HEAD:refs/heads/main"; asst "pushed"; } > "$T/w3.jsonl"
check "push HEAD:refs/heads/main, no ci-watch" "$T/w3.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $MON push -q"; asst "pushed"; } > "$T/w4.jsonl"
check "a bare push (branch unknown) counts as a run" "$T/w4.jsonl" block "$R"
printf 'on:\n  push:\n    branches:\n      - main\n      - "release/**"\n  pull_request:\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; tool Bash "git -C $MON push -q origin fix/thing"; asst "pushed"; } > "$T/w5.jsonl"
check "list form: quiet feature-branch push is a run through pull_request" "$T/w5.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $MON push -q origin release/2.1/rc"; asst "pushed"; } > "$T/w6.jsonl"
check "list form: a release/** branch is a run" "$T/w6.jsonl" block "$R"
printf 'on:\n  push:\n    tags: ["v*"]\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; tool Bash "git -C $MON push -q origin main"; asst "pushed"; } > "$T/w7.jsonl"
check "tags-only workflow: a branch push starts nothing" "$T/w7.jsonl" allow "$R"
printf 'on: [push, pull_request]\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; tool Bash "git -C $MON push -q origin fix/thing"; asst "pushed"; } > "$T/w8.jsonl"
check "on: [push, ...]: every branch push is a run" "$T/w8.jsonl" block "$R"
# A push that never ran or moved no ref starts no run (measured 2026-11-09, macOS: a PreToolUse gate refused the push,
# the branch was not on the remote, the Stop check still demanded a watcher). The result is matched by tool_use_id.
idtool() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":%s}}]}}\n' "$1" "$(js "$2")"; }
result() { printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":%s}]}}\n' "$1" "$2" "$(js "$3")"; }
# 2026-11-17 (#557 review): a NEW branch starts nothing on main+pull_request (the measured 11-16 case), an update does
printf 'name: CI\non:\n  push:\n    branches: [main]\n  pull_request:\njobs: {}\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; idtool n1 "git -C $MON push -u origin fix/thing"; result n1 false " * [new branch]      fix/thing -> fix/thing"; asst "pushed"; } > "$T/n1.jsonl"
check "a [new branch] push on main+pull_request starts nothing" "$T/n1.jsonl" allow "$R"
{ user "fix"; idtool n2 "git -C $MON push origin fix/thing"; result n2 false "   1234567..89abcde  fix/thing -> fix/thing"; asst "pushed"; } > "$T/n2.jsonl"
check "an update of an existing branch on main+pull_request is a run" "$T/n2.jsonl" block "$R"
# 2026-11-18: a quiet push (-q) of a branch with no PR - no [new branch] line, but GitHub's "Create a pull request" hint
{ user "fix"; idtool n7 "git -C $MON push -q -u origin fix/quiet"; result n7 false "remote: Create a pull request for 'fix/quiet' on GitHub by visiting:"; asst "pushed"; } > "$T/n7.jsonl"
check "a quiet push GitHub answers with 'Create a pull request' starts nothing on main+pull_request" "$T/n7.jsonl" allow "$R"
printf 'on:\n  push:\n    branches: [main]\n  pull_request:\n    types: [opened]\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; idtool n3 "git -C $MON push origin fix/thing"; result n3 false "   1234567..89abcde  fix/thing -> fix/thing"; asst "pushed"; } > "$T/n3.jsonl"
check "pull_request.types without synchronize: an update starts nothing" "$T/n3.jsonl" allow "$R"
printf 'on:\n# triggers\n  push:\n    branches: [main]\n' > "$MO/.github/workflows/ci.yml"
{ user "fix"; tool Bash "git -C $MON push -q origin main"; asst "pushed"; } > "$T/n4.jsonl"
check "a column-0 comment inside on: does not end the block" "$T/n4.jsonl" block "$R"
{ user "fix"; tool Bash "git -C $MON push -q -o ci.skip origin main"; asst "pushed"; } > "$T/n5.jsonl"
check "-o <value> is skipped: origin main read right" "$T/n5.jsonl" block "$R"
{ user "fix"; idtool n6 "git -C $MON push origin fix/a; git -C $MON push origin main"; result n6 false " * [new branch]      fix/a -> fix/a"; asst "pushed"; } > "$T/n6.jsonl"
check "the second push of a compound call is read too" "$T/n6.jsonl" block "$R"
{ user "fix"; idtool p1 "git -C $CIN push -u origin x"; result p1 true "PreToolUse:Bash hook error: CORE-PUSH-LINT: no green stamp"; asst "held"; } > "$T/c8.jsonl"
check "push refused by a hook before it ran" "$T/c8.jsonl" allow "$R"
{ user "fix"; idtool p2 "git -C $CIN push origin x"; result p2 true "pre-push: BLOCKED (origin)
error: failed to push some refs to 'https://github.com/o/r.git'"; asst "held"; } > "$T/c9.jsonl"
check "push rejected without a ref update" "$T/c9.jsonl" allow "$R"
{ user "fix"; idtool p3 "git -C $CIN push origin x"; result p3 false "To https://github.com/o/r.git
   1234567..89abcde  x -> x"; asst "pushed"; } > "$T/c10.jsonl"
check "negative control: a push that moved a ref, no ci-watch" "$T/c10.jsonl" block "$R"
{ user "fix"; idtool p4 "git -C $CIN push origin x y"; result p4 true " * [new branch]      x -> x
 ! [rejected]        y -> y (non-fast-forward)"; asst "half"; } > "$T/c11.jsonl"
check "negative control: a failed push that still moved one ref" "$T/c11.jsonl" block "$R"
{ user "fix"; tool Bash "cd $CIN && git push -q"; } > "$T/c7.jsonl"
check "cd-form push into a repo with CI" "$T/c7.jsonl" block "$R"
live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
check "a live collab-watch lock does not replace the CI watch of a push" "$T/c1.jsonl" block "$R"
rm -rf "$R/.claude-state"
{ user "merge"; tool Bash "gh pr merge 5 --repo o/r --squash"; } > "$T/m1.jsonl"
check "merge names a repo, nothing watches the base branch" "$T/m1.jsonl" block "$R"
{ user "merge"; tool Bash "gh pr merge 5 --repo o/r --squash"; tool Bash "bash core/scripts/ci-watch.sh ref o/r main" bg; } > "$T/m2.jsonl"
GA=(--skip review-mirror); check "merge, ci-watch ref armed" "$T/m2.jsonl" allow "$R"; GA=()
{ user "pr"; tool Bash "gh pr create --repo o/r --title x"; tool Monitor "bash core/scripts/watch-pr.sh o/r 1 60"; } > "$T/p3.jsonl"
check "PR created with the repo named, reaction watch but no CI watch" "$T/p3.jsonl" block "$R"
{ user "pr"; tool Bash "gh pr create --repo o/r --title x"; tool Bash "bash core/scripts/ci-watch.sh pr o/r 1" bg; } > "$T/p4.jsonl"
check "PR created, ci-watch armed (also a PR-side watch)" "$T/p4.jsonl" allow "$R"
# A named repo without workflows starts no run (measured 2026-10-16 on macOS and Windows: a
# merge into a private repo without CI blocked the turn end with every watcher alive).
{ user "merge"; tool Bash "gh pr merge 2 -R o/plain --merge"; } > "$T/m3.jsonl"
GA=(--skip review-mirror); check "merge names a repo without workflows (API 404)" "$T/m3.jsonl" allow "$R"; GA=()
{ user "merge"; tool Bash "gh pr merge 2 -R o/plain --merge"; } > "$T/m4.jsonl"
GA=(--skip review-mirror); check "merge names a repo whose local checkout has no workflows" "$T/m4.jsonl" allow "$PLAIN"; GA=()
{ user "merge"; tool Bash "gh pr merge 2 -R o/r --merge"; } > "$T/m5.jsonl"
check "negative control: local checkout of the named repo has workflows" "$T/m5.jsonl" block "$CI"
{ user "merge"; tool Bash "gh pr merge 2 -R o/down --merge"; } > "$T/m6.jsonl"
check "negative control: workflows not measurable counts as CI" "$T/m6.jsonl" block "$R"

# --- a reload asked of the human (class measured 2026-10-11: "/mcp reconnect" asked, no waiter armed, noticed only when the operator said so)
{ user "update the plugin"; tool Bash "claude plugin install x"; asst "Installed. Please run /mcp to reconnect."; } > "$T/r1.jsonl"
check "reload asked, no waiter" "$T/r1.jsonl" block "$R"
{ user "update the plugin"; tool Bash "bash core/scripts/wait-mcp-reconnect.sh ~/.x/mcp-boot.json 900" bg; asst "Please run /mcp to reconnect."; } > "$T/r2.jsonl"
check "reload asked, waiter armed in the turn" "$T/r2.jsonl" allow "$R"
{ user "what is the state?"; tool Bash "git status"; asst "Clean. Nothing to reload."; } > "$T/r3.jsonl"
check "no reload asked" "$T/r3.jsonl" allow "$R"
{ user "update the plugin"; tool Bash "claude plugin install x"; asst "Bitte /reload-plugins."; } > "$T/r4.jsonl"
check "reload-plugins asked, no waiter" "$T/r4.jsonl" block "$R"
# A local command is not a prompt (measured 2026-10-11): the operator's /mcp leaves three
# frame-only records; the waiter armed before them must stay in the turn.
CAVEAT='<local-command-caveat>The command below was run directly in Claude Code, not sent to you as a request.</local-command-caveat>'
CMD='<command-name>/mcp</command-name>
            <command-message>mcp</command-message>
            <command-args></command-args>'
OUT='<local-command-stdout>Reconnected to grandma3.</local-command-stdout>'
{ user "update the plugin"; tool Bash "bash core/scripts/wait-mcp-reconnect.sh ~/.x/mcp-boot.json 900" bg
  asst "Please run /mcp to reconnect."; user "$CAVEAT"; user "$CMD"; user "$OUT"
  asst "Back. A reconnect re-read the tool list."; } > "$T/r5.jsonl"
check "waiter, then the operator's /mcp echo, then the reply" "$T/r5.jsonl" allow "$R"
{ user "update the plugin"; tool Bash "claude plugin install x"; asst "Please run /mcp to reconnect."
  user "$CAVEAT"; user "$CMD"; user "$OUT"; asst "Please run /mcp to reconnect again."; } > "$T/r6.jsonl"
check "negative control: /mcp echo, reload asked, no waiter" "$T/r6.jsonl" block "$R"
# instance reload wording extends the built-ins (reload_ask_patterns; the absorbed reconnect-gate kept it in code)
{ user "fix the tool"; tool Bash "git status"; asst "Fixed. zzreloadzz the server, then tell me."; } > "$T/r7.jsonl"
check "instance reload word, no data: silent" "$T/r7.jsonl" allow "$R"
mkdir -p "$R/.claude/rules"; printf '{"reload_ask_patterns":["zzreload[z]{2}"]}\n' > "$R/.claude/rules/watch-gate.json"
check "instance reload word with its data, no waiter: blocks" "$T/r7.jsonl" block "$R"
{ user "fix the tool"; tool Bash "bash core/scripts/wait-mcp-reconnect.sh ~/.x/mcp-boot.json 900" bg; asst "Fixed. zzreloadzz the server, then tell me."; } > "$T/r8.jsonl"
check "instance reload word with its data, waiter armed: allows" "$T/r8.jsonl" allow "$R"
rm -f "$R/.claude/rules/watch-gate.json"

# --- a hand step asked of the human (class 2026-10-11: "onPC must be running" asked, no watcher, the operator reported the start)
{ user "check the desk"; tool Bash "git status"; asst "Please start onPC and load the show; I check the engine afterwards."; } > "$T/h1.jsonl"
check "hand step asked, no waiter" "$T/h1.jsonl" block "$R"
{ user "check the desk"; tool Monitor "bash scripts/onpc-watch.sh"; asst "Please start onPC and load the show; the watch reports the engine."; } > "$T/h2.jsonl"
check "hand step asked, Monitor armed in the turn" "$T/h2.jsonl" allow "$R"
{ user "check the desk"; tool Bash "bash scripts/wait-link.sh sw-foh 900" bg; asst "Please plug in the uplink cable; the link watch reports when it is up."; } > "$T/h3.jsonl"
check "hand step asked, background waiter armed" "$T/h3.jsonl" allow "$R"
{ user "check the desk"; tool Bash "git status"; asst "Could you switch on the router? ⚙ no watcher: office network, no probe allowed from here."; } > "$T/h4.jsonl"
check "hand step asked, no-watcher line names why" "$T/h4.jsonl" allow "$R"
{ user "check the desk"; tool Bash "git status"; asst "onPC must be running for the next step."; } > "$T/h5.jsonl"
check "necessity form (onPC must be running), no waiter" "$T/h5.jsonl" block "$R"
{ user "check the desk"; tool Bash "git status"; asst "I started onPC through the launcher and the engine answers."; } > "$T/h6.jsonl"
check "no request, past tense" "$T/h6.jsonl" allow "$R"
{ user "check the desk"; tool Bash "git status"; asst 'The ledger quotes the old reply "please start onPC" as the incident.'; } > "$T/h7.jsonl"
check "request only quoted" "$T/h7.jsonl" allow "$R"
mkdir -p "$R/.claude/rules"; printf '{"hand_step_patterns":["\\\\bzzhandzz\\\\b"]}\n' > "$R/.claude/rules/watch-gate.json"
{ user "check the desk"; tool Bash "git status"; asst "zzhandzz the desk now."; } > "$T/h8.jsonl"
check "instance hand-step pattern extends the built-ins" "$T/h8.jsonl" block "$R"
rm -f "$R/.claude/rules/watch-gate.json"

# --- (e2) a state asked of the human that the turn never read (measured 2026-11-27: "tell me when the
# board is on USB" while it was already enumerated; the waiter armed afterwards found it after 0 s)
{ user "flash it"; asst "Tell me when the board is on USB."; } > "$T/ra1.jsonl"
check "(e2) report ask, no tool call at all" "$T/ra1.jsonl" block "$R"
case "$(gate "$T/ra1.jsonl" "$R")" in *"never measured"*) ok "(e2) the finding names the missing read";; *) bad "(e2) finding text";; esac
{ user "flash it"; tool ScheduleWakeup ""; asst "Let me know once the board is on USB."; } > "$T/ra5.jsonl"
check "(e2) report ask, only a wakeup (a waiter that reads nothing)" "$T/ra5.jsonl" block "$R"
{ user "flash it"; tool Bash "ls /dev/cu.*"; tool Monitor "bash scripts/wait-usb.sh"; asst "Tell me when the board is on USB."; } > "$T/ra3.jsonl"
check "(e2) report ask after a read, waiter armed" "$T/ra3.jsonl" allow "$R"
{ user "flash it"; tool mcp__dev__devices ""; tool ScheduleWakeup ""; asst "Tell me when the board is on USB."; } > "$T/ra4.jsonl"
check "(e2) report ask after an MCP read, wakeup armed" "$T/ra4.jsonl" allow "$R"
{ user "flash it"; tool Bash "ls /dev/cu.*"; asst "Tell me when the board is on USB."; } > "$T/ra2.jsonl"
case "$(gate "$T/ra2.jsonl" "$R")" in *"no waiter runs"*) ok "(e2) read but no waiter: held as a hand step";; *) bad "(e2) read without waiter not held as a hand step";; esac
{ user "flash it"; asst "Tell me when the router is up. ⚙ no watcher: office network, no probe allowed from here."; } > "$T/ra6.jsonl"
check "(e2) report ask with a no-watcher line" "$T/ra6.jsonl" allow "$R"
{ user "which one?"; asst "Let me know if you prefer the short or the long form."; } > "$T/ra7.jsonl"
check "(e2) a preference question is no report ask" "$T/ra7.jsonl" allow "$R"
{ user "flash it"; tool ScheduleWakeup ""; asst "Sag Bescheid, wenn das Board am USB haengt."; } > "$T/ra8.jsonl"
check "(e2) instance wording without its data: built-ins only" "$T/ra8.jsonl" allow "$R"
mkdir -p "$R/.claude/rules"; printf '{"report_ask_patterns":["\\\\bsag\\\\s+bescheid\\\\b"]}\n' > "$R/.claude/rules/watch-gate.json"
check "(e2) instance report_ask_patterns extend the built-ins" "$T/ra8.jsonl" block "$R"
rm -f "$R/.claude/rules/watch-gate.json"
# review of #698 (Windows instance 2026-11-28): decision and fact questions are no state requests (finding 1)
n=0; for s in "Let me know when you are ready to continue." "Tell me once you have decided." "Can you tell me when the show is?" \
              "Let me know as soon as possible which option you want."; do
  n=$((n + 1)); { user "next?"; asst "$s"; } > "$T/rq$n.jsonl"; check "(e2) not a state request: $s" "$T/rq$n.jsonl" allow "$R"; done
# the harness's own read tools are a read (finding 2)
{ user "flash it"; tool Read "/tmp/flash.log"; tool ScheduleWakeup ""; asst "Tell me when the board is on USB."; } > "$T/ra9.jsonl"
check "(e2) report ask after a Read, wakeup armed" "$T/ra9.jsonl" allow "$R"

# --- case selection (2026-11-27: the gate ran as a recorder because 140 of 148 hits were the standing
# watch; the 4 hand-step hits drowned). One row blocks on some cases, a second row records the rest.
mkdir -p "$T/sel/.claude/rules"
printf '{"shared_memory": {"repo": "~/x", "interval": 120}, "repo_watches": []}\n' > "$T/sel/.claude/rules/collab-watch.json"
{ user "check the desk"; tool Bash "git status"; asst "Please start onPC and load the show."; } > "$T/sel1.jsonl"
{ user "wie ist der stand"; asst "Alles gruen."; } > "$T/sel2.jsonl"
out="$(gate "$T/sel1.jsonl" "$T/sel")"
case "$out" in *"hand step"*"standing watch"*) ok "no flag: both cases run";; *) bad "no flag: '$out'";; esac
GA=(--only hand-step,reload); out="$(gate "$T/sel1.jsonl" "$T/sel")"
case "$out" in *"standing watch"*) bad "--only hand-step,reload let the standing watch through";; *"hand step"*) ok "--only hand-step,reload: the hand step blocks alone";; *) bad "--only: '$out'";; esac
check "--only hand-step,reload: a standing-watch-only turn passes" "$T/sel2.jsonl" allow "$T/sel"
check "--only hand-step,reload: the reload case still blocks" "$T/r1.jsonl" block "$R"
GA=(--skip hand-step,reload); out="$(gate "$T/sel1.jsonl" "$T/sel")"
case "$out" in *"hand step"*) bad "--skip hand-step,reload let the hand step through";; *"standing watch"*) ok "--skip hand-step,reload: the rest blocks without the hand step";; *) bad "--skip: '$out'";; esac
check "--skip hand-step,reload: a hand-step-only turn passes" "$T/h1.jsonl" allow "$R"
check "--skip hand-step,reload: a report ask still blocks (its own case)" "$T/ra1.jsonl" block "$R"
GA=(--only=hand-step); check "--only=<names> form" "$T/h1.jsonl" block "$R"
GA=(--only hand-stp); out="$(gate "$T/h1.jsonl" "$R")"
case "$out" in *'"decision":"block"'*) bad "unknown name: blocked anyway";; *"unknown case name"*"hand-stp"*) ok "unknown case name is said, not dropped";; *) bad "unknown name silent: '$out'";; esac
# an empty --only is said and read as no flag (review of #698, finding 3)
for GA in "--only" "--only=" "--only ,"; do
  read -r -a GA <<< "$GA"; out="$(gate "$T/h1.jsonl" "$R")"
  case "$out" in *'"decision":"block"'*"without case names"*|*"without case names"*'"decision":"block"'*) ok "empty selection (${GA[*]}): said and still blocks";; *) bad "empty selection (${GA[*]}): '$out'";; esac
done
GA=()

# --- a ticket or a question posted on GitHub (class 2026-10-11: a ticket opened, covered only by a collab-watch that happened to run)
{ user "file it"; tool Bash "gh issue create -R o/r --title x --body 'the limit'"; asst "Ticket opened."; } > "$T/i1.jsonl"
check "issue created, no repo watch" "$T/i1.jsonl" block "$R"
{ user "ask"; tool Bash "gh pr comment 7 -R o/r --body 'Which head did you test, please?'"; asst "Asked."; } > "$T/i2.jsonl"
check "question posted as a comment, no repo watch" "$T/i2.jsonl" block "$R"
{ user "report"; tool Bash "gh pr comment 7 -R o/r --body 'macOS check at abc: 50 pass, 0 fail.'"; asst "Reported."; } > "$T/i3.jsonl"
GA=(--skip review-mirror); check "a comment that only reports" "$T/i3.jsonl" allow "$R"; GA=()
live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
check "issue created, collab-watch repo watch lives" "$T/i1.jsonl" allow "$R"
rm -rf "$R/.claude-state"

# --- the close turn (coherence scan 2026-10-15, P1-2): skill session-close arms no watcher it
# will not be alive to read and lists each item as an open end instead. A close stamp of this
# session and turn passes exactly the listed items; a stamp without the listing, another
# session's stamp, a stamp older than the turn, or no stamp at all still block.
toolid() { printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":%s}}]}}\n' "$1" "$(js "$2")"; }
result() { printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$(js "$2")"; }
CLOSE_LINE="- 2026-10-15 10:00:00 | main | close"
stamp() { # $1 stamp session id, $2 open-end lines of this close's entry (may be empty)
  mkdir -p "$R/.claude-state" "$R/docs/maintenance"
  printf '%s\n%s\n' "$1" "$CLOSE_LINE" > "$R/.claude-state/session-close.stamp"
  { echo "- 2026-10-14 09:00:00 | main | close"; echo "  open end: o/tool-suite #9 listed by an OLDER entry"
    echo "$CLOSE_LINE"; echo "  topic: fixture close"; [ -n "$2" ] && printf '%s\n' "$2"
    echo "- 2026-10-16 08:00:00 | main | close"; echo "  open end: o/tool-suite #9 listed by a LATER entry"; } > "$R/docs/maintenance/session-log.md"
}
PRE="bash core/helpers/session-closing.sh --pre-commit --session S1"
{ user "close the session"; tool Bash "$PRE"; toolid tu1 "gh pr create --repo o/tool-suite --title x --body-file b.md"
  result tu1 "https://github.com/o/tool-suite/pull/9"; asst "Persisted - you can shut down."; } > "$T/cs1.jsonl"
SID=S1
stamp S1 "  open end: o/tool-suite #9 awaits CI and review"
check "close stamp + PR and CI listed as open ends" "$T/cs1.jsonl" allow "$R"
stamp S1 ""
check "close stamp without the listing (older/later entries do not count)" "$T/cs1.jsonl" block "$R"
stamp S1 "  open end: o/tool-suite #90 awaits CI"
check "close stamp listing another PR number (#90 is not #9)" "$T/cs1.jsonl" block "$R"
stamp S1 "  open end: o/other-suite #9 awaits CI"
check "close stamp listing the number in another repo" "$T/cs1.jsonl" block "$R"
stamp OTHER "  open end: o/tool-suite #9 awaits CI and review"
check "close stamp of another session" "$T/cs1.jsonl" block "$R"
stamp "" "  open end: o/tool-suite #9 awaits CI and review"
check "close stamp without a session id (older harness), close ran in this turn" "$T/cs1.jsonl" allow "$R"
rm -rf "$R/.claude-state"
check "no close stamp, entry listed anyway" "$T/cs1.jsonl" block "$R"
stamp S1 "  open end: o/tool-suite #9 awaits CI and review"
{ user "close the session"; toolid tu1 "gh pr create --repo o/tool-suite --title x"; result tu1 "https://github.com/o/tool-suite/pull/9"; asst "done"; } > "$T/cs2.jsonl"
check "close stamp, but this turn never ran the close" "$T/cs2.jsonl" block "$R"
{ user "close the session" "2099-01-01T00:00:00Z"; tool Bash "$PRE"; toolid tu1 "gh pr create --repo o/tool-suite --title x"
  result tu1 "https://github.com/o/tool-suite/pull/9"; asst "done"; } > "$T/cs3.jsonl"
check "close stamp written before the turn began" "$T/cs3.jsonl" block "$R"
{ user "close the session"; tool Bash "$PRE"; tool Bash "$PUSH"; asst "Persisted - you can shut down."; } > "$T/cs4.jsonl"
fresh; entry close-request.md ws mac
stamp S1 "  open end: close-request (shared memory) awaits the answer from mac"
check "close stamp + shared-memory request listed by its file name" "$T/cs4.jsonl" allow "$R"
stamp S1 "  open end: some other request"
check "close stamp, shared-memory request not listed" "$T/cs4.jsonl" block "$R"
{ user "close the session"; tool Bash "$PRE"; toolid tu1 "gh pr create --repo o/tool-suite --title x"; result tu1 "https://github.com/o/tool-suite/pull/9"
  asst "Persisted. Please start onPC tomorrow."; } > "$T/cs5.jsonl"
stamp S1 "  open end: o/tool-suite #9 awaits CI and review"
check "close stamp never covers a hand step asked of the human" "$T/cs5.jsonl" block "$R"
SID=""
rm -rf "$R/.claude-state" "$R/docs"

# Windows: the hook does not run in Git Bash (measured 2026-10-11) — its PATH holds Git\cmd,
# not Git\usr\bin, so a bare `ps` is ENOENT and every live watcher read as dead. The gate must
# find Git's ps.exe itself. Run it with exactly that PATH: node's dir + Git\cmd.
if command -v cygpath >/dev/null 2>&1 && [ -d "/c/Program Files/Git/cmd" ]; then
  NODE_DIR="$(dirname "$(command -v node)")"
  # the pair an awaited answer needs since #852 (a plain shared-memory watcher alone is held - see the case above); the case
  # keeps its point: Git's ps.exe is found under the Git\cmd-only hook PATH for BOTH locks (Windows review of 2.1.13, finding on #852)
  live_lock "$R/.claude-state/collab-watch/shared-memory-watch.pid"
  live_lock "$R/.claude-state/collab-watch/repo-activity-o.pid"
  fresh; entry answer2.md ws mac
  out="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$(native "$T/t1.jsonl")" \
    | PATH="$NODE_DIR:/c/Program Files/Git/cmd" CLAUDE_PROJECT_DIR="$(native "$R")" SHARED_MEMORY_REPO="$(native "$SM")" \
      SHARED_MEMORY_SELF="ws" "$NODE_DIR/node" "$(native "$G")" 2>&1)"
  [ -z "$out" ] && ok "Windows hook PATH (no Git\\usr\\bin): a live watcher still counts" || bad "Windows hook PATH: live watcher read as dead: '$out'"
  rm -rf "$R/.claude-state"
fi

# negative control: an always-allow stub must fail every must-block case, or the
# block assertions above prove nothing
printf 'process.stdin.resume();process.stdin.on("end",()=>process.exit(0));
' > "$T/stub.cjs"

# --- (g) the standing watch: a filled-in collab-watch.json, a turn with no own act at all
SW="$T/standing"; mkdir -p "$SW/.claude/rules"
printf '{"shared_memory": {"repo": "~/x", "interval": 120}, "repo_watches": []}\n' > "$SW/.claude/rules/collab-watch.json"
{ user "wie ist der stand"; asst "Alles gruen."; } > "$T/g1.jsonl"
check "(g) brain can watch, no standing watch lives" "$T/g1.jsonl" block "$SW"
live_lock "$SW/.claude-state/collab-watch/repo-activity-core.pid"
check "(g) a live collab-watch lock" "$T/g1.jsonl" allow "$SW"
rm -f "$SW/.claude-state/collab-watch/repo-activity-core.pid"; echo 999999 > "$SW/.claude-state/collab-watch/shared-memory-watch.pid"
check "(g) only a dead lock (the Monitor expired)" "$T/g1.jsonl" block "$SW"
{ user "weiter"; tool Monitor "bash core/scripts/collab-watch.sh"; asst "Waechter laeuft."; } > "$T/g2.jsonl"
check "(g) collab-watch armed in this turn" "$T/g2.jsonl" allow "$SW"
printf '{"standing_watch": "off: Werkbank ohne Kollegen", "repo_watches": []}\n' > "$SW/.claude/rules/collab-watch.json"
check "(g) declared off with a reason" "$T/g1.jsonl" allow "$SW"
printf '{"standing_watch": "off", "repo_watches": []}\n' > "$SW/.claude/rules/collab-watch.json"
check "(g) off without a reason" "$T/g1.jsonl" block "$SW"
printf '{"_comment": ["replace <placeholder>"], "repo_watches": [{"tag": "core", "repos": ["<owner>/<core-repo>"]}]}\n' > "$SW/.claude/rules/collab-watch.json"
check "(g) template placeholders left: not judged here" "$T/g1.jsonl" allow "$SW"
check "(g) no collab-watch.json: not judged here" "$T/g1.jsonl" allow "$R"
printf '{"_comment": ["a <placeholder> only in the comment"], "repo_watches": []}\n' > "$SW/.claude/rules/collab-watch.json"
check "(g) a placeholder only in _comment still judges" "$T/g1.jsonl" block "$SW"
# one session of several watches (2026-12-22): the brain names it, the others owe no standing watch
mkdir -p "$T/swcfg/sessions"
swname() { # $1 the session's registered name, $2 the pattern -> the gate's answer
  printf '{"pid":4242,"sessionId":"sw-session-1","cwd":"%s","name":"%s"}\n' "$(native "$SW")" "$1" > "$T/swcfg/sessions/s.json"
  printf '{"standing_watch_session": "%s", "repo_watches": []}\n' "$2" > "$SW/.claude/rules/collab-watch.json"
  [ -z "${3-}" ] || printf '{"pid":4242,"sessionId":"sw-session-2","cwd":"%s","name":"%s"}\n' "$(native "$SW")" "$3" > "$T/swcfg/sessions/s2.json"
  printf '{"session_id":"sw-session-1","transcript_path":"%s","stop_hook_active":false,"cwd":"%s"}' "$(native "$T/g1.jsonl")" "$(native "$SW")" \
    | CLAUDE_CONFIG_DIR="$(native "$T/swcfg")" SESSION_AREAS_ALIVE=4242 CLAUDE_PROJECT_DIR="$(native "$SW")" node "$G" 2>&1
}
case "$(swname brain-helper-1 'main-core$')" in *'"decision":"block"'*) ok "(g) the watching session is gone: the duty is back";; *) bad "(g) released although no watching session lives";; esac
[ -z "$(swname brain-helper-1 'main-core$' brain-main-core)" ] && ok "(g) another session is the watching one: pass" || bad "(g) a session that is not the watching one was held"
case "$(swname brain-main-core 'main-core$')" in *'"decision":"block"'*) ok "(g) the named session still owes the watch";; *) bad "(g) the named session passed";; esac
case "$(swname brain-helper-1 '([')" in *'"decision":"block"'*) ok "(g) an unreadable pattern keeps the duty";; *) bad "(g) an unreadable pattern released it";; esac
rm -f "$T/swcfg/sessions/s.json" "$T/swcfg/sessions/s2.json"; printf '{"standing_watch_session": "main-core$", "repo_watches": []}\n' > "$SW/.claude/rules/collab-watch.json"
check "(g) a session without a readable name keeps the duty" "$T/g1.jsonl" block "$SW"

# --- (h) "nothing open" while a CI verdict of this session is unread (measured 2026-10-18: a
# watch on main armed after a merge, then "nothing open, our work is through" twice while that
# run was still in progress). The watch was armed TURNS earlier — the gate reads the session.
WATCH_MAIN="bash core/scripts/ci-watch.sh ref o/r main 1800"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; asst "merged, CI is watched"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc1.jsonl"
check "(h) done claim, CI watch of an earlier turn without a verdict" "$T/dc1.jsonl" block "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH GREEN: o/r main — success</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc2.jsonl"
check "(h) done claim after the verdict was read" "$T/dc2.jsonl" allow "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH UNKNOWN: timeout after 1800s — ref o/r main never reached a terminal verdict</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc3.jsonl"
check "(h) UNKNOWN is no verdict" "$T/dc3.jsonl" block "$R"
{ user "push it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH NO-CI: o/r has no Actions workflow — nothing to wait for</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc3b.jsonl"
check "(h) NO-CI is a terminal answer" "$T/dc3b.jsonl" allow "$R"
{ user "push it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH NO-CI: o/other has no Actions workflow — nothing to wait for</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc3c.jsonl"
check "(h) NO-CI of another repo does not count" "$T/dc3c.jsonl" block "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "anything open?"; asst "One thing is open: the CI run on main, awaited."; } > "$T/dc4.jsonl"
check "(h) pending CI said as open" "$T/dc4.jsonl" allow "$R"
{ user "anything open?"; asst "Nothing open, all done."; } > "$T/dc5.jsonl"
check "(h) done claim without any CI watch" "$T/dc5.jsonl" allow "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH GREEN: o/r main — success</task-notification>"; user "merge the next"; tool Bash "$WATCH_MAIN" bg; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc6.jsonl"
check "(h) a newer watch on the same target after the old verdict" "$T/dc6.jsonl" block "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "<task-notification>CI-WATCH GREEN: o/r PR #8 — 11 checks, none failing</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc7.jsonl"
check "(h) a verdict of another target does not count" "$T/dc7.jsonl" block "$R"
{ user "build"; tool Monitor "bash core/scripts/ci-watch.sh pr o/r 8 1800"; user "<task-notification>CI-WATCH GREEN: o/r PR #8 — 11 checks, none failing</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc8.jsonl"
check "(h) PR watch with its verdict read" "$T/dc8.jsonl" allow "$R"
{ user "build"; tool Monitor "bash core/scripts/ci-watch.sh pr 8 o/r 1800"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc8s.jsonl"
check "(h) swapped-form PR watch without its verdict" "$T/dc8s.jsonl" block "$R"
{ user "build"; tool Monitor "bash core/scripts/ci-watch.sh pr 8 o/r 1800"; user "<task-notification>CI-WATCH GREEN: o/r PR #8 — 11 checks, none failing</task-notification>"; user "anything open?"; asst "Nothing open, all done."; } > "$T/dc8t.jsonl"
check "(h) swapped-form PR watch with its verdict read" "$T/dc8t.jsonl" allow "$R"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "anything open?"; asst 'You asked whether "nothing open" holds — the CI run on main is still awaited.'; } > "$T/dc9.jsonl"
check "(h) a quoted claim is talk about it" "$T/dc9.jsonl" allow "$R"
DC="$T/dc-brain"; mkdir -p "$DC/.claude/rules"
{ user "merge it"; tool Bash "$WATCH_MAIN" bg; user "noch was offen?"; asst "Nichts offen, unsere Arbeit ist durch."; } > "$T/dc10.jsonl"
check "(h) other language without instance patterns: built-ins only" "$T/dc10.jsonl" allow "$DC"
printf '{"done_claim_patterns": ["\\\\bnichts\\\\s+(?:mehr\\\\s+)?offen\\\\b", "\\\\barbeit\\\\s+ist\\\\s+durch\\\\b"]}\n' > "$DC/.claude/rules/watch-gate.json"
check "(h) instance done-claim patterns" "$T/dc10.jsonl" block "$DC"

# --- a measured BLOCKED end with a declared watcher gap (2026-11-16) ---
# `BLOCKED:` + `WATCH-GAP: <key>` passes the coverable watcher findings when the key is an entry of
# .claude/rules/local-machinery.json; an undeclared key, a missing BLOCKED line or a hand step still block.
WG="$T/wg-brain"; mkdir -p "$WG/.claude/rules"
printf '{"instance":{"scripts/no-watch-here":{"why":"show machine offline, no poller","evidence":["x"],"watch_gap":"the show machine has no network, nothing can poll it"},"CLAUDE.md":{"why":"instance rules","evidence":["x"]}},"alpha":{},"external":{}}\n' \
  > "$WG/.claude/rules/local-machinery.json"
# Windows review 2026-11-17 (#546): a declared entry that declares no watcher gap is no pass
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst "BLOCKED: PR review. WATCH-GAP: CLAUDE.md"; } > "$T/wg0.jsonl"
check "WATCH-GAP naming a declared but unrelated key (no watch_gap field)" "$T/wg0.jsonl" block "$WG"
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst "BLOCKED: PR review — no watcher can run here. WATCH-GAP: scripts/no-watch-here"; } > "$T/wg1.jsonl"
check "BLOCKED + declared WATCH-GAP" "$T/wg1.jsonl" allow "$WG"
# Windows review of #583 (2026-11-18): the whole marker line set as inline code is read too
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst '`BLOCKED: PR review - no watcher can run here. WATCH-GAP: scripts/no-watch-here`'; } > "$T/wg1b.jsonl"
check "BLOCKED + declared WATCH-GAP set as inline code" "$T/wg1b.jsonl" allow "$WG"
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst "BLOCKED: PR review — WATCH-GAP: scripts/made-up"; } > "$T/wg2.jsonl"
check "WATCH-GAP naming an undeclared key" "$T/wg2.jsonl" block "$WG"
{ user "build the PR"; tool Bash "gh pr create --title x --body y"; asst "No watcher here. WATCH-GAP: scripts/no-watch-here"; } > "$T/wg3.jsonl"
check "WATCH-GAP without a BLOCKED line" "$T/wg3.jsonl" block "$WG"
{ user "go"; asst "BLOCKED: the run. WATCH-GAP: scripts/no-watch-here. Please start the onPC desk."; } > "$T/wg4.jsonl"
check "WATCH-GAP does not cover a hand step" "$T/wg4.jsonl" block "$WG"

G0="$G"; G="$T/stub.cjs"; before=$fail; fail=0
for c in t1 t2 p1 r1 r4 c1 c7 m1 p3 h1 h5 ra1 ra5 i1 i2 cs2 cs5 dc1 dc3 dc6 dc7; do check "stub on $c" "$T/$c.jsonl" block "$R" >/dev/null; done
check "stub on g1" "$T/g1.jsonl" block "$SW" >/dev/null
caught=$fail; G="$G0"; fail=$before
[ "$caught" = 1 ] && ok "always-allow stub fails the must-block cases" || bad "negative control: stub passed every must-block case"

[ "$fail" = 0 ] && echo "watch-gate: all checks passed" || echo "watch-gate: FAILURES"
exit "$fail"
