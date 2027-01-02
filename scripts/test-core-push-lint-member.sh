#!/usr/bin/env bash
# covers: core-push-lint
# Fixture: scripts/core-push-lint.sh on a branch built on the release branch (a train member owes no stamp) ends without
# linting and without a stamp; --member lints it; a branch built on main is linted as before; a member commit that
# carries a watch-listed name is still red.
# Usage: bash scripts/test-core-push-lint-member.sh (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$HERE/fixture-lib.sh"
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }   # OS-3
export GIT_CONFIG_GLOBAL="$(nat "$T/gitconfig")" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = fixture\n\temail = f@x\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' > "$T/gitconfig"
git init -q --bare "$T/origin.git"; git clone -q "$T/origin.git" "$T/w" 2>/dev/null
W="$T/w"; mkdir -p "$W/scripts"
cp "$HERE/leak-scan.py" "$W/scripts/"
printf '#!/usr/bin/env bash\necho ran >> "%s"\nexit 0\n' "$(nat "$T/ran")" > "$W/scripts/ci-lint-local.sh"
git -C "$W" add -A; git -C "$W" commit -q -m base; git -C "$W" push -q origin main
git -C "$W" checkout -q -b train/next; git -C "$W" commit -q --allow-empty -m "train member"; git -C "$W" push -q origin train/next
printf '{"names":[]}' > "$T/names.json"
run() { CORE_PUSH_LINT_STAMPS="$T/stamps" CORE_PUSH_LINT_LOCK="$T/stamps/.lock" CORE_PUSH_LINT_NAMES="$T/names.json" bash "$HERE/core-push-lint.sh" "$@" "$W" 2>&1; }
ran() { [ -f "$T/ran" ] && wc -l < "$T/ran" | tr -d ' ' || echo 0; }

PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # OS-17
git -C "$W" checkout -q -b fix/member; git -C "$W" commit -q --allow-empty -m m1
out=$(run --fast); rc=$?
[[ $rc == 3 && $out == *"NOT LINTED"* && $(ran) == 0 && -z $(ls "$T/stamps" 2>/dev/null) ]] \
  && ok "a member ends at once: exit 3, no lint, no stamp" || bad "member: rc=$rc ran=$(ran) $out"
out=$(run --fast --member); rc=$?
[[ $rc == 0 && $out == *"GREEN"* && $(ran) == 1 ]] && ok "--member lints it" || bad "--member: rc=$rc ran=$(ran) $out"
# 2026-12-22: a red mark from an earlier run, its cause gone - the push gate refuses the head until a green run stamps it
git -C "$W" commit -q --allow-empty -m m2; mark="$T/stamps/$(git -C "$W" rev-parse HEAD)"; echo "FAIL x" > "$mark.red"
out=$(run --fast); rc=$?
[[ $rc == 0 && $out == *"GREEN"* && $(ran) == 2 && -f $mark.fast.ok ]] && ok "a member marked red is linted again and stamped" || bad "red mark: rc=$rc ran=$(ran) $out"
printf '{"names": ["Watched Person"], "instances": []}' > "$T/names.json"
git -C "$W" checkout -q -b fix/named train/next; git -C "$W" -c user.name="Watched Person" commit -q --allow-empty -m n1
out=$(run --fast); rc=$?
[[ $rc == 1 && $out == *"RED"* && $(ran) == 2 ]] && ok "a member commit with a watch-listed name is still red" || bad "named: rc=$rc ran=$(ran) $out"
git -C "$W" checkout -q -b fix/plain main; git -C "$W" commit -q --allow-empty -m p1
out=$(run --fast); rc=$?
[[ $rc == 0 && $out == *"GREEN"* && $(ran) == 3 ]] && ok "a branch built on main is linted as before" || bad "main: rc=$rc ran=$(ran) $out"
# 2027-01-02 (#1365): right after the release merge main has every commit of train/next
git clone -q "$T/origin.git" "$T/r" 2>/dev/null; R="$T/r"
git -C "$R" checkout -q main; git -C "$R" merge -q --no-ff -m "release merge" origin/train/next
git -C "$R" push -q origin HEAD:refs/heads/main
member() { node -e 'process.exit(require(process.argv[1]).releaseMember(process.argv[2],process.argv[3],"origin HEAD:fix/x")?0:1)' "$(nat "$HERE/../helpers/core-merge-lint-gate.cjs")" "$(nat "$R")" "$(git -C "$R" rev-parse HEAD)"; }
git -C "$R" checkout -q -b fix/after origin/train/next; git -C "$R" commit -q --allow-empty -m a1
member && ok "a branch cut from the train right after its release is a member" || bad "after the release: no member"
git -C "$R" checkout -q -b fix/hot origin/main; git -C "$R" commit -q --allow-empty -m h1
member && bad "a hotfix cut from main passes as a member" || ok "control: a hotfix cut from main is none"
git -C "$R" checkout -q -b next origin/train/next; git -C "$R" commit -q --allow-empty -m "next member"; git -C "$R" push -q origin HEAD:refs/heads/after-train
git -C "$R" update-ref refs/remotes/origin/train/next HEAD; git -C "$R" checkout -q fix/after
member && ok "... and stays one when the next train has its first member" || bad "first member merged: no member"
git -C "$R" checkout -q fix/hot
member && bad "the hotfix passes once the next train has a member" || ok "control: the hotfix stays none"
# a hotfix branch merged into main and carried by the train, then one commit more (deep read of #1368, the case of #968)
git -C "$R" checkout -q -B mainline origin/main; git -C "$R" merge -q --no-ff -m "merge hotfix" fix/hot; git -C "$R" update-ref refs/remotes/origin/main HEAD
git -C "$R" checkout -q -B nextline origin/train/next; git -C "$R" merge -q --no-ff -m "main into the train" origin/main
git -C "$R" checkout -q -B mainline2 origin/main; git -C "$R" merge -q --no-ff -m "second release" nextline
git -C "$R" update-ref refs/remotes/origin/train/next nextline; git -C "$R" update-ref refs/remotes/origin/main HEAD
git -C "$R" checkout -q fix/hot; git -C "$R" commit -q --allow-empty -m h2
member && bad "a merged hotfix branch with a new commit passes" || ok "control: a merged hotfix branch with a new commit is none"
git -C "$R" checkout -q -b fix/after2 origin/train/next; git -C "$R" commit -q --allow-empty -m a2
member && ok "... while a branch cut from that train is a member" || bad "second release: no member"
# release 2.2.0, 2026-12-23: the release commit stood on a local branch of its own and was pushed to the release branch. The
# lint said "owes no stamp: push it", the push gate asked for the stamp. Both answer for the target now.
git -C "$W" checkout -q -b train/release-1.0.0 train/next; git -C "$W" commit -q --allow-empty -m release; mark="$T/stamps/$(git -C "$W" rev-parse HEAD)"
out=$(run --fast); rc=$?
[[ $rc == 3 && $out == *"--to <branch>"* ]] && ok "without a target it says what a push elsewhere owes" || bad "no target: rc=$rc $out"
gate() { printf '{"tool_name":"Bash","tool_input":{"command":"git -C %s push origin HEAD:%s"}}' "$(nat "$W")" "$1" \
  | CORE_LINT_REPO=example-org/core CORE_PUSH_REMOTE_URL=https://github.com/example-org/core CORE_PUSH_LINT_STAMPS="$(nat "$T/stamps")" node "$HERE/../helpers/core-merge-lint-gate.cjs" 2>&1; }
g=$(gate train/next)
[[ $g == *"core-push-lint.sh --fast --to train/next "* ]] && ok "the push gate names the lint with the target" || bad "gate: $g"
out=$(run --fast --to train/next); rc=$?
[[ $rc == 0 && $out == *"GREEN"* && -f $mark.fast.ok ]] && ok "... and that lints and stamps" || bad "--to: rc=$rc $out"
g=$(gate train/next); [[ $g != *CORE-PUSH-LINT* ]] && ok "... and the push goes out" || bad "gate after the stamp: $g"
# the stamp names a commit only: its target and age are said when it is reused, and it counts for every target (review of #1286)
"$PY" -c 'import os, sys, time; t = time.time() - 40 * 86400; os.utime(sys.argv[1], (t, t))' "$(nat "$mark.fast.ok")"
n0=$(ran); out=$(run --fast --to main); rc=$?
[[ $rc == 0 && $(ran) == "$n0" && $out == *"linted for train/next, 2"*"stamp is 40 days old"* ]] && ok "a reused stamp says its target and its age" || bad "reused: rc=$rc ran=$(ran)/$n0 $out"
: > "$mark.fast.ok"; out=$(run --fast --to main)
[[ $out == *"already stamped (target not recorded; stamp is 0 h old)"* ]] && ok "... and one that names no target says that" || bad "old stamp: $out"
n0=$(ran); git -C "$W" commit -q --allow-empty -m again; out=$(run --fast --to fix/other); rc=$?
[[ $rc == 3 && $(ran) == "$n0" ]] && ok "control: a member pushed to a feature branch owes none" || bad "--to feature: rc=$rc $out"
for to in origin/main +main refs/heads/main; do
  git -C "$W" commit -q --allow-empty -m "to $to"; n0=$(ran); out=$(run --fast --to "$to"); rc=$?
  [[ $rc == 0 && $(ran) == $((n0 + 1)) ]] && ok "--to $to is main: linted" || bad "--to $to: rc=$rc $out"
done
# another run stamps the commit between the first look and the lock: a stand-in python3 does it where the lock is taken
mkdir -p "$T/bin"; BIN=$(cd "$T/bin" && pwd)   # not $T: PATH splits at the colon of C:/ (Windows review of #1291)
real="$(command -v "$PY")"
printf '#!/usr/bin/env bash\ncase "$*" in *os.mkdir*) bash "%s/window.sh";; esac\nexec "%s" "$@"\n' "$T" "$real" > "$T/bin/python3"; chmod +x "$T/bin/python3"
git -C "$W" commit -q --allow-empty -m window; sha="$(git -C "$W" rev-parse HEAD)"; n0=$(ran)
echo ": > '$T/stamps/$sha.fast.ok'" > "$T/window.sh"
out=$(PATH="$BIN:$PATH" run --fast --member); rc=$?
[[ $rc == 0 && $out == *"stamped by the run ahead"* && $(ran) == "$n0" ]] && ok "a stamp set before the lock is seen under it" || bad "window: rc=$rc ran=$(ran)/$n0 $out"
git -C "$W" commit -q --allow-empty -m window2; sha="$(git -C "$W" rev-parse HEAD)"
echo ": > '$T/stamps/$sha.fast.ok'; git -C '$W' commit -q --allow-empty -m later" > "$T/window.sh"
out=$(PATH="$BIN:$PATH" run --fast --member); rc=$?
[[ $rc == 2 && $out == *"moved while queued"* ]] && ok "... but not for a HEAD that moved meanwhile" || bad "moved: rc=$rc $out"
fixture_end
