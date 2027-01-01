#!/usr/bin/env bash
# covers: session-pull machine-profile machine-key
#
# Fixture for helpers/session-pull.sh, scripts/machine-profile.sh and scripts/machine-key.sh.
# Every property gets an input that must fire it and one that must stay silent. No network:
# every remote is a local bare repo, the one "dead network" remote is an ssh URL whose ssh
# command hangs.
#
# Usage: bash scripts/test-session-pull.sh   (exit 0 = all cases pass)
set -u
unset SHARED_MEMORY_REPO SHARED_MEMORY_SELF   # the session's own shared memory is not this suite's (test-fixture-own-home.sh)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PULL="$HERE/../helpers/session-pull.sh"
PROFILE="$HERE/machine-profile.sh"
KEYSH="$HERE/machine-key.sh"
BOOTUP="$HERE/../helpers/session-bootup.sh"
fails=0
ok()    { echo "  ok   $1"; }
bad()   { echo "  FAIL $1 — $2"; fails=$((fails + 1)); }
has()   { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "missing [$2]" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "unexpected [$2]" ;; *) ok "$1" ;; esac; }
same()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] != [$3]"; fi; }
differ(){ if [ "$2" != "$3" ]; then ok "$1"; else bad "$1" "unchanged [$2]"; fi; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# after the trap: the sandbox chains its own clean-up onto it. The fixture pushes (main included) into local bare
# remotes: a host that wires a pre-push hook globally must not decide those pushes.
. "$HERE/git-sandbox.sh"
# A path handed to a native process as DATA (env) must be in its form (os-traps OS-3).
native() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }
# A home of its own (2026-11-02): the bootup heals the statusline into ~/.claude - never the
# real one of the machine running this. USERPROFILE: Python and node read it on Windows, not HOME.
mkdir -p "$T/home"; export HOME="$T/home" USERPROFILE="$(native "$T/home")" CLAUDE_CONFIG_DIR="$(native "$T/home")/.claude"
git_q() { git -c user.email=t@t -c user.name=t -c init.defaultBranch=main -c protocol.file.allow=always "$@" >/dev/null 2>&1; }
head_of() { git -C "$1" rev-parse HEAD 2>/dev/null; }
n=0
# <name>: a bare remote $T/r/<name>.git and a working clone $T/w/<name> tracking main
mkrepo() {
  git_q init -q --bare "$T/r/$1.git"
  git_q clone -q "$T/r/$1.git" "$T/w/$1"
  echo seed > "$T/w/$1/seed.txt"
  git_q -C "$T/w/$1" add -A; git_q -C "$T/w/$1" commit -qm seed; git_q -C "$T/w/$1" push -q -u origin HEAD:main
}
# <name> [file]: one new upstream commit, pushed from a scratch clone
advance() {
  n=$((n + 1)); git_q clone -q "$T/r/$1.git" "$T/up$n"
  mkdir -p "$(dirname "$T/up$n/${2:-up.txt}")"; echo "$n" > "$T/up$n/${2:-up.txt}"
  git_q -C "$T/up$n" add -A; git_q -C "$T/up$n" commit -qm "up $n"; git_q -C "$T/up$n" push -q origin HEAD:main
}

# --- machine key --------------------------------------------------------------
echo "machine key:"
key=$(bash "$KEYSH")
case "$key" in ''|*[!a-z0-9_-]*) bad "key is a lowercase file-safe name" "[$key]" ;; *) ok "key is a lowercase file-safe name ($key)" ;; esac
if [ "$(uname -s)" = "Darwin" ] && command -v scutil >/dev/null 2>&1 && scutil --get LocalHostName >/dev/null 2>&1; then
  src=$(scutil --get LocalHostName); what="macOS: LocalHostName, not the network-dependent hostname"
else
  src=$(hostname); what="hostname"
fi
exp=$(printf '%s' "${src%%.*}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]/-/g')
same "key comes from $what" "$key" "$exp"
same "sourced function and script agree" "$(. "$KEYSH"; machine_key)" "$key"

# --- machine profile ----------------------------------------------------------
echo "machine profile:"
B0="$T/pbrain"; mkdir -p "$B0"
out=$(bash "$PROFILE" "$B0" 2>&1)
same "no config/machines: silent (opt-in)" "$out" ""
mkdir -p "$B0/config/machines"
out=$(bash "$PROFILE" "$B0" 2>&1)
has "missing profile: one line naming the key" "!! machine: $key — no profile yet" "$out"
has "missing profile: the exact command to create it" "cp core/templates/machine-profile.md config/machines/$key.md" "$out"
has "no probe list: tools are 'not measured', not 'no'" "tools: not measured" "$out"
same "missing profile: exactly one line" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1"
sed -e 's/^- Alias:.*/- Alias: Studio box/' -e 's/^- Sender id:.*/- Sender id: op-studio/' \
  "$HERE/../templates/machine-profile.md" > "$B0/config/machines/$key.md"
printf '# probe list\ngit\nzz-no-such-tool-%s\n' "$$" > "$B0/config/machines/probe-tools.txt"
out=$(bash "$PROFILE" "$B0" 2>&1)
has "present profile: alias and sender id" "(alias Studio box, sender id op-studio)" "$out"
hasnt "present profile: no alarm" "!!" "$out"
has "tools measured live: present one" "tools on PATH: git" "$out"
has "tools measured live: absent one" "missing: zz-no-such-tool-$$" "$out"
out=$(CLAUDE_PROJECT_DIR="$B0" bash "$BOOTUP" 2>&1)
has "the session start carries the machine line" "machine: $key — profile config/machines/$key.md" "$out"

# --- session pull: setup --------------------------------------------------------
echo "session pull:"
mkdir -p "$T/r" "$T/w"
mkrepo brain; mkrepo core
BRAIN="$T/w/brain"
git_q -C "$BRAIN" submodule add -q "$T/r/core.git" core
git_q -C "$BRAIN" commit -qm "mount core"; git_q -C "$BRAIN" push -q origin HEAD:main
for r in clean dirty nobranch diverged extra; do mkrepo "$r"; done
git_q init -q --bare "$T/r/missing.git"; git_q clone -q "$T/r/missing.git" "$T/seedm"
echo m > "$T/seedm/m.txt"; git_q -C "$T/seedm" add -A; git_q -C "$T/seedm" commit -qm m; git_q -C "$T/seedm" push -q origin HEAD:main
advance clean; advance dirty; advance diverged; advance extra; advance core
advance brain docs/memory-snapshot/note.md
echo "local edit" > "$T/w/dirty/seed.txt"                     # tracked file, upstream does not touch it
git_q -C "$T/w/nobranch" checkout -q -b local-only
# A commit on a clone behind its upstream is the point here; on a machine whose global hooks carry
# the core's pre-commit, its behind check would refuse it — the switch says "on purpose".
echo own > "$T/w/diverged/own.txt"; git_q -C "$T/w/diverged" add -A
git_q -C "$T/w/diverged" -c brain.preCommitFetch=false commit -qm own
mkdir -p "$BRAIN/config/machines"
printf '{"repos":{"brain":{"path":"%s","kind":"instance"},"core":{"path":"%s/core","kind":"core","remote":"%s"},"clean":{"path":"%s"},"dirty":{"path":"%s"},"nobranch":{"path":"%s"},"diverged":{"path":"%s"},"missing":{"path":"%s","remote":"%s"},"orphan":{"path":"%s"}}}\n' \
  "$BRAIN" "$BRAIN" "$T/r/core.git" "$T/w/clean" "$T/w/dirty" "$T/w/nobranch" "$T/w/diverged" \
  "$T/w/missing" "$T/r/missing.git" "$T/w/orphan" > "$BRAIN/config/ecosystem.json"
CFG_JSON=$(printf '{"ecosystem":true,"extra":[{"path":"%s"}],"stall_seconds":20,"budget_seconds":120}' "$T/w/extra")

h_clean=$(head_of "$T/w/clean"); h_dirty=$(head_of "$T/w/dirty"); h_div=$(head_of "$T/w/diverged")
h_core=$(head_of "$BRAIN/core"); h_brain=$(head_of "$BRAIN"); h_extra=$(head_of "$T/w/extra")
run_pull() { (cd "$BRAIN" && CLAUDE_PROJECT_DIR="$BRAIN" bash "${1:-$PULL}" >"$T/out" 2>"$T/err" </dev/null); echo $?; }

# opt-in: no config, nothing happens
rc=$(run_pull)
same "no config/session-pull.json: exit 0" "$rc" "0"
same "no config: silent" "$(cat "$T/err" "$T/out")" ""
same "no config: nothing pulled" "$(head_of "$T/w/clean")" "$h_clean"

# per-machine opt-out from the profile
printf '%s\n' "$CFG_JSON" > "$BRAIN/config/session-pull.json"
printf -- '- Alias: show box\n- Session pull: off\n' > "$BRAIN/config/machines/$key.md"
run_pull >/dev/null
has "profile 'Session pull: off': says so" "off on this machine" "$(cat "$T/err")"
same "profile 'Session pull: off': nothing pulled" "$(head_of "$T/w/clean")" "$h_clean"
rm -f "$BRAIN/config/machines/$key.md"

# the real run
rc=$(run_pull); err=$(cat "$T/err")
same "exit 0" "$rc" "0"
out=$(cat "$T/out")
# stdout reaches the session: the findings that need a look go there, the all-clear does not
has   "stdout: names the repos that need a look" "need a look" "$out"
has   "stdout: the dirty repo is in it" "dirty: uncommitted changes" "$out"
has   "stdout: the diverged repo is in it" "diverged (main): diverged" "$out"
hasnt "stdout: no all-clear lines (updated/cloned stay on stderr)" "updated" "$out"
same "clean repo behind upstream: fast-forwarded" "$(head_of "$T/w/clean")" "$(git -C "$T/r/clean.git" rev-parse main)"
has  "clean repo: one 'updated' line" "clean (main): updated" "$err"
same "dirty repo: HEAD untouched" "$(head_of "$T/w/dirty")" "$h_dirty"
same "dirty repo: the edit is still there" "$(cat "$T/w/dirty/seed.txt")" "local edit"
has  "dirty repo: reported" "dirty: uncommitted changes — not pulled" "$err"
has  "repo without upstream: skipped with a note" "nobranch: no upstream on 'local-only' — skipped" "$err"
same "diverged repo: HEAD untouched" "$(head_of "$T/w/diverged")" "$h_div"
has  "diverged repo: reported" "diverged (main): diverged — 1 local and 1 upstream" "$err"
same "missing repo with a remote: cloned" "$(head_of "$T/w/missing")" "$(git -C "$T/r/missing.git" rev-parse main)"
has  "missing repo: one 'cloned' line" "missing: cloned from" "$err"
has  "missing repo without a remote: skipped" "orphan: not checked out at" "$err"
same "core submodule: never pulled (its remote moved on)" "$(head_of "$BRAIN/core")" "$h_core"
hasnt "core submodule: no line at all" "core:" "$err"
differ "brain itself: fast-forwarded" "$(head_of "$BRAIN")" "$h_brain"
has  "brain: pull of the memory snapshot is named" "the pull changed docs/memory-snapshot" "$err"
differ "extra repo (not in ecosystem.json): fast-forwarded" "$(head_of "$T/w/extra")" "$h_extra"
has  "summary line" "done in" "$err"

# negative control on the second run: nothing behind any more, so no 'updated' line
run_pull >/dev/null
hasnt "second run: nothing left to update" "): updated" "$(cat "$T/err")"
has   "second run: the summary counts none" "0 updated" "$(cat "$T/err")"

# the brain pull brings a new core pin (another machine ran brain-update.sh): core/ follows it.
# Measured 2026-10-22: new hooks next to the old core refused every tool call afterwards.
# <scratch> : clone the brain, move its core pointer to core's main, push
bump_pin() {
  n=$((n + 1)); git_q clone -q "$T/r/brain.git" "$T/up$n"
  git_q -C "$T/up$n" submodule update -q --init core
  git_q -C "$T/up$n/core" fetch -q origin; git_q -C "$T/up$n/core" checkout -q --detach origin/main
  git_q -C "$T/up$n" add core; git_q -C "$T/up$n" commit -qm "pin $n"; git_q -C "$T/up$n" push -q origin HEAD:main
}
git_q -C "$BRAIN/core" checkout -q --detach "$h_core"   # the submodule as a brain has it: detached on the pin
bump_pin; want=$(git -C "$T/r/core.git" rev-parse main)
run_pull >/dev/null
same "pin moved by the pull: core/ follows it" "$(head_of "$BRAIN/core")" "$want"
has  "pin moved by the pull: one line names the move" "core: ${h_core:0:7} -> ${want:0:7}" "$(cat "$T/err")"
same "pin moved by the pull: the brain stays clean" "$(git -C "$BRAIN" status --porcelain --untracked-files=no)" ""
# negative control: core/ on a branch (someone works there) is never moved, only named
advance core; git_q -C "$BRAIN/core" checkout -q -b work-in-core; h_work=$(head_of "$BRAIN/core")
bump_pin
run_pull >/dev/null
same "core/ on a branch: not moved" "$(head_of "$BRAIN/core")" "$h_work"
has  "core/ on a branch: named" "core: on a branch or with local edits" "$(cat "$T/out")"
git_q -C "$BRAIN/core" checkout -q --detach "$(git -C "$BRAIN" rev-parse HEAD:core)"; git_q -C "$BRAIN/core" branch -D work-in-core
run_pull >/dev/null   # the brain catches up with the pin it could not pull above
same "after the branch case: core/ on the brain's pin again" "$(head_of "$BRAIN/core")" "$(git -C "$BRAIN" rev-parse HEAD:core)"

# review of #78, 1: a pin moved BACKWARDS is named, never checked out (the downgrade brain-update.sh refuses too)
# <commit> : clone the brain, set its core pointer to that commit, push
pin_to() {
  n=$((n + 1)); git_q clone -q "$T/r/brain.git" "$T/up$n"
  git_q -C "$T/up$n" submodule update -q --init core
  git_q -C "$T/up$n/core" checkout -q --detach "$1"
  git_q -C "$T/up$n" add core; git_q -C "$T/up$n" commit -qm "pin $n"; git_q -C "$T/up$n" push -q origin HEAD:main
}
h_now=$(head_of "$BRAIN/core")
pin_to "$h_core"
run_pull >/dev/null
same "pin moved backwards: core/ not checked out" "$(head_of "$BRAIN/core")" "$h_now"
has  "pin moved backwards: named, with the rollback command" "the brain pins an OLDER core (${h_now:0:7} -> ${h_core:0:7})" "$(cat "$T/out")"
pin_to "$h_now"; git_q -C "$BRAIN/core" checkout -q --detach "$h_core"   # the brain's pin forward again: the next case starts clean
git_q -C "$BRAIN" -c submodule.recurse=false merge -q --ff-only origin/main 2>/dev/null; git_q -C "$BRAIN" fetch -q origin
git_q -C "$BRAIN" -c submodule.recurse=false merge -q --ff-only origin/main
git_q -C "$BRAIN/core" checkout -q --detach "$(git -C "$BRAIN" rev-parse HEAD:core)"

# review of #78, 2: a move that fails heals at a later start (by state, not by the pull event): the new pin adds a
# file core/ holds untracked - the checkout refuses; while it stays, the brain is refused with the real cause; once it
# is gone, the next start moves core/ and pulls the brain
advance core obstacle.txt; bump_pin; want=$(git -C "$T/r/core.git" rev-parse main); h_from=$(head_of "$BRAIN/core")
echo mine > "$BRAIN/core/obstacle.txt"
run_pull >/dev/null
same "failed move: core/ stays" "$(head_of "$BRAIN/core")" "$h_from"
has  "failed move: named" "core: could not move to the pin ${want:0:7}" "$(cat "$T/out")"
advance brain; h_b=$(head_of "$BRAIN")
run_pull >/dev/null
same "failed move, next start: the brain is not pulled" "$(head_of "$BRAIN")" "$h_b"
has  "failed move, next start: the refusal names core/, not local edits" "brain: only core/ is off the brain's pin" "$(cat "$T/out")"
rm -f "$BRAIN/core/obstacle.txt"
run_pull >/dev/null
same "obstacle gone, next start: core/ on the pin" "$(head_of "$BRAIN/core")" "$want"
differ "obstacle gone, next start: the brain is pulled again" "$(head_of "$BRAIN")" "$h_b"

# a declared alpha in core/ (local-machinery.json, until today or later) is left alone, and only logged
advance core; git_q -C "$BRAIN/core" fetch -q origin; git_q -C "$BRAIN/core" checkout -q --detach origin/main; h_alpha=$(head_of "$BRAIN/core")
mkdir -p "$BRAIN/.claude/rules"
printf '{"alpha": {"core": {"until": "2999-12-31", "measures": "test"}}}\n' > "$BRAIN/.claude/rules/local-machinery.json"
run_pull >/dev/null
same "declared alpha: core/ stays on its checkout" "$(head_of "$BRAIN/core")" "$h_alpha"
has  "declared alpha: logged" "core: a declared alpha on ${h_alpha:0:7}" "$(cat "$T/err")"
hasnt "declared alpha: no core line that needs a look" "core: on a branch" "$(cat "$T/out")"
rm -f "$BRAIN/.claude/rules/local-machinery.json"
git_q -C "$BRAIN/core" checkout -q --detach "$(git -C "$BRAIN" rev-parse HEAD:core)"

# a dirty brain is not pulled
advance brain; h_brain=$(head_of "$BRAIN")
echo x >> "$BRAIN/seed.txt"
run_pull >/dev/null
same "dirty brain: not pulled" "$(head_of "$BRAIN")" "$h_brain"
has  "dirty brain: reported" "brain: uncommitted changes" "$(cat "$T/err")"
git -C "$BRAIN" checkout -q -- seed.txt

# leftovers of an ended session: only docs/memory-snapshot/ and the session log are dirty -> the brain is
# pulled anyway and the leftovers are committed by path afterwards (2026-11-16: such starts skipped the pull)
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
advance brain docs/maintenance/session-log.md; run_pull >/dev/null   # the brain level with a session log in it
advance brain; h_up=$(git -C "$T/r/brain.git" rev-parse main)
echo "left by an ended session" >> "$BRAIN/docs/memory-snapshot/note.md"
echo "line" >> "$BRAIN/docs/maintenance/session-log.md"
run_pull >/dev/null
if git -C "$BRAIN" merge-base --is-ancestor "$h_up" HEAD 2>/dev/null; then ok "leftovers only: the brain is pulled"; else bad "leftovers only: the brain is pulled" "upstream ${h_up:0:7} not in HEAD"; fi
same "leftovers only: committed, tree clean" "$(git -C "$BRAIN" status --porcelain --untracked-files=no)" ""
has  "leftovers only: the commit names them" "leftovers of an ended session" "$(git -C "$BRAIN" log -1 --format=%s)"
has  "leftovers only: said on stderr" "committed the leftovers of an ended session by path (2 file(s))" "$(cat "$T/err")"
git_q -C "$BRAIN" push -q origin HEAD:main
# negative control: a leftover next to a real edit -> nothing pulled, nothing committed
advance brain; h_b=$(head_of "$BRAIN")
echo more >> "$BRAIN/docs/memory-snapshot/note.md"; echo x >> "$BRAIN/seed.txt"
run_pull >/dev/null
same "leftover plus a real edit: not pulled" "$(head_of "$BRAIN")" "$h_b"
has  "leftover plus a real edit: reported as uncommitted changes" "brain: uncommitted changes" "$(cat "$T/err")"
git -C "$BRAIN" checkout -q -- seed.txt docs/memory-snapshot/note.md
run_pull >/dev/null   # level again for the cases below
# a brain that tracks no docs/memory-snapshot/, only its session log dirty: the commit must not name the absent folder
# (Windows review 2026-11-17: the pathspec refused the commit)
git_q -C "$BRAIN" rm -r -q docs/memory-snapshot; git_q -C "$BRAIN" commit -qm "no snapshot"; h_rm=$(head_of "$BRAIN")
git_q -C "$BRAIN" push -q origin HEAD:main
advance brain; h_up=$(git -C "$T/r/brain.git" rev-parse main)
echo "line" >> "$BRAIN/docs/maintenance/session-log.md"
run_pull >/dev/null
if git -C "$BRAIN" merge-base --is-ancestor "$h_up" HEAD 2>/dev/null; then ok "session log only, no snapshot tracked: pulled"; else bad "session log only, no snapshot tracked: pulled" "upstream ${h_up:0:7} not in HEAD"; fi
same "session log only, no snapshot tracked: committed, tree clean" "$(git -C "$BRAIN" status --porcelain --untracked-files=no)" ""
git_q -C "$BRAIN" revert --no-edit "$h_rm"; git_q -C "$BRAIN" push -q origin HEAD:main
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

# dead network: a remote that never answers costs the stall limit, not the session start
git_q clone -q "$T/r/clean.git" "$T/w/hang"
git -C "$T/w/hang" remote set-url origin "ssh://hang.invalid/x.git"
printf '#!/bin/sh\nsleep 20\n' > "$T/hang.sh"
# stall 4 > budget 3: the hang alone spends the budget, so the second repo is not reached.
# The brain is made dirty for this run, so its step is skipped at once and the budget measures
# the hang only — measured 2026-10-10 on the Windows CI runner: a plain local fetch of the
# brain alone took longer than 3 s there, spent the budget before the hang was reached, and
# both assertions below failed for a reason that had nothing to do with the stall limit.
printf '{"ecosystem":false,"extra":[{"path":"%s"},{"path":"%s"}],"stall_seconds":4,"budget_seconds":3}\n' \
  "$T/w/hang" "$T/w/clean" > "$BRAIN/config/session-pull.json"
echo x >> "$BRAIN/seed.txt"
t0=$SECONDS
(cd "$BRAIN" && CLAUDE_PROJECT_DIR="$BRAIN" GIT_SSH_COMMAND="sh $(native "$T/hang.sh")" bash "$PULL" >/dev/null 2>"$T/err" </dev/null)
dt=$((SECONDS - t0))
git -C "$BRAIN" checkout -q -- seed.txt
has "hanging remote: reported after the stall limit" "hang: fetch failed — no answer within 4s" "$(cat "$T/err")"
if [ "$dt" -lt 12 ]; then ok "hanging remote: run ended in ${dt}s (stall 4 s, not the 20 s hang)"; else bad "hanging remote: run took ${dt}s" "stall limit not applied"; fi
has "run budget: the rest is named, not silently dropped" "1 not reached (budget 3s spent)" "$(cat "$T/err")"

# negative control: a variant WITHOUT the dirty guard must fail the dirty case above —
# proof that the case has teeth (the upstream commit does not touch the edited file, so
# git itself would happily fast-forward).
sed '/status --porcelain --untracked-files=no/,/^  fi$/d' "$PULL" > "$T/broken-pull.sh"
printf '%s\n' "$CFG_JSON" > "$BRAIN/config/session-pull.json"
advance dirty; h_dirty=$(head_of "$T/w/dirty")
run_pull "$T/broken-pull.sh" >/dev/null
differ "negative control: without the dirty guard the dirty repo IS pulled" "$(head_of "$T/w/dirty")" "$h_dirty"

echo
# On a failure, show what the pull itself said in its last run — CI logs otherwise carry only
# the FAIL line, and a timing failure on a slow runner cannot be told from a logic failure.
[ "$fails" -eq 0 ] || { echo "--- last session-pull stderr ---"; cat "$T/err" 2>/dev/null; }
if [ "$fails" -eq 0 ]; then echo "session-pull fixtures: ALL passed"; else echo "session-pull fixtures: $fails FAILED"; fi
[ "$fails" -eq 0 ]
