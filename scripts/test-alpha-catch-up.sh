#!/usr/bin/env bash
# covers: alpha_catch_up
#
# Fixture for scripts/alpha_catch_up.py and its session-start line in local-machinery.py: a brain whose
# core/ runs an alpha stack, an origin whose declared core branch moved on. Both directions: ahead is
# reported and stacked, a stacked branch is silent, a conflict aborts and leaves core/ as it was, tracked
# local changes are refused, a branch missing on origin is named.
# Incident 2026-12-08 (macOS instance): three fixes two days on feat/bootup-background, core/ stayed behind.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$HERE/fixture-lib.sh"
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }   # OS-3: a path handed to native git as data
export GIT_CONFIG_GLOBAL="$(nat "$T/gitconfig")" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = fixture\n\temail = f@x\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' > "$T/gitconfig"

git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/dev" 2>/dev/null
printf 'base\n' > "$T/dev/f.txt"; git -C "$T/dev" add f.txt; git -C "$T/dev" commit -q -m base; git -C "$T/dev" push -q origin main
git -C "$T/dev" checkout -q -b feat/x
printf 'x1\n' > "$T/dev/x.txt"; git -C "$T/dev" add x.txt; git -C "$T/dev" commit -q -m x1; git -C "$T/dev" push -q origin feat/x

mkdir -p "$T/b/.claude/rules"
git clone -q "$T/origin.git" "$T/b/core" 2>/dev/null
git -C "$T/b/core" merge -q --no-edit origin/feat/x   # the alpha stack as it stands
printf '{"alpha":{"core/helpers/x.cjs":{"kind":"test","until":"2099-01-01","core_branch":"feat/x"}}}' > "$T/b/.claude/rules/local-machinery.json"
# The shared-working-copy guard the script asks before a merge: its process list replaced by the fixture seam (one
# session = no peer), no live-peer registry (an empty config dir), so the machine's real sessions do not leak in.
export SHARED_COPY_FIXTURE_SESSIONS="$(nat "$T/b")" CLAUDE_CONFIG_DIR="$(nat "$T/nocfg")"
mkdir -p "$T/nocfg"
PEER="$(nat "$T/b");$(nat "$T/b/core")"   # a second session whose cwd is core/
ACU() { "$PY" "$HERE/alpha_catch_up.py" --repo "$T/b" "$@"; }
LM()  { "$PY" "$HERE/local-machinery.py" --repo "$T/b" --home "$T/home" --today 2026-12-08; }
mkdir -p "$T/home"

out=$(ACU --check); [[ $out == *"ok feat/x"* ]] && ok "a stacked branch is reported as carried" || bad "carried: $out"
out=$(LM); [[ $out != *"alpha core branch"* ]] && ok "session start silent while core/ carries the branch" || bad "silent: $out"

printf 'x2\n' >> "$T/dev/x.txt"; git -C "$T/dev" commit -q -am x2; git -C "$T/dev" push -q origin feat/x
out=$(ACU --check); [[ $out == *"feat/x"*"1 commit(s) ahead"* ]] && ok "--check names the branch 1 commit ahead" || bad "ahead: $out"
out=$(LM); [[ $out == *"alpha core branch(es) ahead"*"feat/x"* ]] && ok "session start names the branch ahead" || bad "start line: $out"
head_before=$(git -C "$T/b/core" rev-parse HEAD)

printf 'local\n' >> "$T/b/core/f.txt"
ACU >/dev/null; rc=$?
[[ $rc == 1 && $(git -C "$T/b/core" rev-parse HEAD) == "$head_before" ]] && ok "tracked local changes refused, core/ unchanged" || bad "dirty: rc=$rc"
git -C "$T/b/core" checkout -q -- f.txt

# review of #864: the merge runs out of sight of the PreToolUse guard, so the script asks the guard itself
out=$(SHARED_COPY_FIXTURE_SESSIONS="$PEER" ACU); rc=$?
[[ $rc == 1 && $out == *"SHARED WORKING COPY"* && $(git -C "$T/b/core" rev-parse HEAD) == "$head_before" ]] \
  && ok "a live peer in core/: refused with the guard's text, core/ unchanged" || bad "peer: rc=$rc $out"

out=$(ACU); rc=$?
[[ $rc == 0 && $out == *"stacked feat/x"* ]] && ok "catch-up stacks the branch" || bad "stack: rc=$rc $out"
git -C "$T/b/core" merge-base --is-ancestor "$(git -C "$T/dev" rev-parse HEAD)" HEAD && ok "core/ now contains the branch tip" || bad "tip not in core/"
[[ $(git -C "$T/b/core" log -1 --format=%s) == "alpha: stack feat/x "* ]] && ok "one merge commit named after the branch" || bad "subject: $(git -C "$T/b/core" log -1 --format=%s)"
out=$(ACU); [[ $out == *"ok feat/x"* ]] && ok "a second run changes nothing" || bad "idempotent: $out"

# a merge that fails without a conflict: an untracked file in core/ is in the way of a file the branch adds
printf 'y\n' > "$T/dev/y.txt"; git -C "$T/dev" add y.txt; git -C "$T/dev" commit -q -m y1; git -C "$T/dev" push -q origin feat/x
printf 'mine\n' > "$T/b/core/y.txt"
head_before=$(git -C "$T/b/core" rev-parse HEAD)
out=$(ACU); rc=$?
[[ $rc == 1 && $out == *"git says:"*"untracked"* && $out != *"conflicts"* && $(git -C "$T/b/core" rev-parse HEAD) == "$head_before" ]] \
  && ok "a non-conflict merge failure reports git's own message, not 'conflicts'" || bad "untracked: rc=$rc $out"
rm -f "$T/b/core/y.txt"
out=$(SHARED_COPY_FIXTURE_SESSIONS="$PEER" ACU --mechanism-ok "fixture: the peer is idle"); rc=$?
[[ $rc == 0 && $out == *"stacked feat/x"* ]] && ok "with a peer, --mechanism-ok hands the marker to the guard and stacks" || bad "marker: rc=$rc $out"

# 2027-01-02: the refusal names a claim on core/ as the way on; the script has to tell the guard which session asks
printf 'z\n' > "$T/dev/z.txt"; git -C "$T/dev" add z.txt; git -C "$T/dev" commit -q -m z1; git -C "$T/dev" push -q origin feat/x
mkdir -p "$T/cfg/sessions" "$T/b/.claude-state/session-areas"
printf '{"pid":901,"sessionId":"s-own","cwd":"%s","name":"own"}\n' "$(nat "$T/b")" > "$T/cfg/sessions/901.json"
printf '{"pid":902,"sessionId":"s-peer","cwd":"%s","name":"peer"}\n' "$(nat "$T/b")" > "$T/cfg/sessions/902.json"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"areas":{"%s":{"at":"%s"}}}\n' "$(nat "$T/b/core")" "$NOW" > "$T/b/.claude-state/session-areas/s-peer.json"
AS() { CLAUDE_CONFIG_DIR="$(nat "$T/cfg")" SESSION_AREAS_ALIVE=901,902 SHARED_COPY_FIXTURE_SESSIONS="$PEER" CLAUDE_SESSION_ID='' \
  CLAUDE_CODE_SESSION_ID="$1" ACU; }
out=$(AS ''); rc=$?
[[ $rc == 1 && $out == *"SHARED WORKING COPY"* ]] && ok "a shell without a session id: refused beside a peer" || bad "no id: rc=$rc $out"
out=$(AS s-own); rc=$?
[[ $rc == 1 && $out == *"SHARED WORKING COPY"* ]] && ok "no claim yet, a peer wrote in core/: refused" || bad "no claim: rc=$rc $out"
printf '{"claims":[{"path":"%s","at":"%s"}]}\n' "$(nat "$T/b/core")" "$NOW" > "$T/b/.claude-state/session-areas/s-own.json"
out=$(AS s-other); rc=$?
[[ $rc == 1 && $out == *"SHARED WORKING COPY"* ]] && ok "another session's claim does not lift the refusal" || bad "foreign claim: rc=$rc $out"
out=$(AS s-own); rc=$?
[[ $rc == 0 && $out == *"stacked feat/x"* ]] && ok "the session that claims core/ stacks beside a peer that only wrote there" || bad "own claim: rc=$rc $out"

# review of #864 gap (c): a failed fetch with an older remote ref present must not look carried; one failed fetch
# stops the rest of the run's fetches
url=$(git -C "$T/b/core" remote get-url origin)
git -C "$T/b/core" remote set-url origin "$(nat "$T/nowhere.git")"
printf '{"alpha":{"core/helpers/x.cjs":{"kind":"test","until":"2099-01-01","core_branch":"feat/x"},"k2":{"kind":"test","until":"2099-01-01","core_branch":"feat/y"}}}' > "$T/b/.claude/rules/local-machinery.json"
out=$(LM); [[ $out == *"or not fetched"*"feat/x"*"not fetched"* ]] && ok "session start names a stale branch as not fetched" || bad "stale start: $out"
out=$(ACU --check)
[[ $out == *"!! feat/x"*"not fetched"*"stale"* && $out != *"ok feat/x"* ]] && ok "--check says not fetched instead of carried" || bad "stale check: $out"
[[ $out == *"feat/y"*"skipped after the failed fetch of feat/x"* ]] && ok "after one failed fetch the next branch is not fetched" || bad "skip: $out"
git -C "$T/b/core" remote set-url origin "$url"
printf '{"alpha":{"core/helpers/x.cjs":{"kind":"test","until":"2099-01-01","core_branch":"feat/x"}}}' > "$T/b/.claude/rules/local-machinery.json"

# conflict: the branch rewrites a line core/ changed locally in the alpha stack
printf 'alpha-local\n' > "$T/b/core/x.txt"; git -C "$T/b/core" commit -q -am "local alpha edit"
printf 'branch-edit\n' > "$T/dev/x.txt"; git -C "$T/dev" commit -q -am x3; git -C "$T/dev" push -q origin feat/x
head_before=$(git -C "$T/b/core" rev-parse HEAD)
out=$(ACU); rc=$?
[[ $rc == 1 && $out == *"FAIL feat/x"*"conflicts"* ]] && ok "a conflict fails loud" || bad "conflict: rc=$rc $out"
gd=$(git -C "$T/b/core" rev-parse --absolute-git-dir)
[[ ! -e "$gd/MERGE_HEAD" && $(git -C "$T/b/core" rev-parse HEAD) == "$head_before" && -z $(git -C "$T/b/core" status --porcelain --untracked-files=no) ]] \
  && ok "the conflict leaves core/ as it was (no MERGE_HEAD, clean tree)" || bad "conflict left state behind"

printf '{"alpha":{"k":{"kind":"test","core_branch":"feat/gone"}}}' > "$T/b/.claude/rules/local-machinery.json"
out=$(ACU --check); [[ $out == *"feat/gone"*"not"* ]] && ok "a branch missing on origin is named" || bad "missing: $out"
# Windows review of #864: the fetch reason is git's fatal line, not its last line
out=$("$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import alpha_catch_up as a; print(a.fetch_reason("fatal: unable to access x: Could not resolve host\nPlease make sure you have the correct access rights\nand the repository exists."))' "$(nat "$HERE")")
[[ $out == "fatal: unable to access x: Could not resolve host" ]] && ok "a failed fetch names git's fatal line" || bad "fetch reason: $out"
# A branch gone on origin (merged and deleted) is an answer FROM origin: it costs no other branch its fetch
# (measured 2026-12-12: every branch declared after a deleted one read "skipped after the failed fetch").
printf '{"alpha":{"k":{"kind":"test","core_branch":"feat/gone"},"k2":{"kind":"test","core_branch":"feat/x"}}}' > "$T/b/.claude/rules/local-machinery.json"
out=$(ACU --check)
[[ $out == *"feat/gone"*"gone on origin"* && $out == *"feat/x"*"ahead"* && $out != *"skipped after"* ]] \
  && ok "a branch gone on origin does not stop the next branch's fetch" || bad "gone then next: $out"
# One fetch for every declared branch (2026-12-15: one per branch, 48 branches, 25 s of the session start).
git -C "$T/dev" branch -q -f feat/z feat/x; git -C "$T/dev" push -q origin feat/z
printf '{"alpha":{"k":{"kind":"test","core_branch":"feat/x"},"k2":{"kind":"test","core_branch":"feat/z"}}}' > "$T/b/.claude/rules/local-machinery.json"
out=$(GIT_TRACE="$(nat "$T/trace")" ACU --check)
n=$(grep -c 'built-in: git fetch' "$T/trace" 2>/dev/null)
[[ $n == 1 && $out == *"feat/x"*"ahead"* && $out == *"feat/z"*"ahead"* ]] \
  && ok "two declared branches: one fetch brings both" || bad "fetches: $n, $out"
mv "$T/b/core/.git" "$T/b/core/.git-away"
out=$(ACU --check); [[ $out == *"is not a git checkout"* ]] && ok "a core/ without .git is said so, not 'no alpha'" || bad "no checkout: $out"
mv "$T/b/core/.git-away" "$T/b/core/.git"
printf '{"alpha":{"k":{"kind":"test"}}}' > "$T/b/.claude/rules/local-machinery.json"
out=$(ACU --check); [[ $out == *"no alpha names a core_branch"* ]] && ok "no core_branch: nothing to do" || bad "none: $out"

# 2026-12-17 (macOS instance, 71 of 80 "behind" branches): a branch gone on origin whose last commit the PINNED core
# carries is released - its declaration is what is left, not a branch to stack. Carried by the checkout alone (a member
# ahead of its release) it is neither: nothing to stack, and its declaration is still needed (2026-12-22).
git clone -q "$T/origin.git" "$T/rel" 2>/dev/null
git -C "$T/rel" checkout -q -b feat/rel; git -C "$T/rel" commit -q --allow-empty -m rel; git -C "$T/rel" push -q origin feat/rel
mkdir -p "$T/p/.claude/rules"; git clone -q "$T/origin.git" "$T/p/core" 2>/dev/null
old=$(git -C "$T/p/core" rev-parse HEAD)
git -C "$T/p/core" merge -q --no-edit origin/feat/rel; git -C "$T/rel" push -q origin --delete feat/rel
git -C "$T/p" init -q
printf '{"alpha":{"core/changelog.d/r.md#pr1":{"kind":"unreleased","until":"2099-01-01","core_pr":"o/r#1","core_branch":"feat/rel"}}}' > "$T/p/.claude/rules/local-machinery.json"
pin() { git -C "$T/p" update-index --add --cacheinfo "160000,$1,core"; git -C "$T/p" commit -q -m pin; }
LMP() { "$PY" "$HERE/local-machinery.py" --repo "$T/p" --home "$T/home" --today 2026-12-17; }
pin "$old"; out=$(LMP)
[[ $out != *"feat/rel"* && $out != *"caught up"* ]] && ok "gone on origin, carried by the checkout only: neither behind nor caught up" || bad "ahead of the pin: $out"
pin "$(git -C "$T/p/core" rev-parse HEAD)"; out=$(LMP)
[[ $out == *"caught up"*"branch feat/rel, the pin carries it"* && $out != *"alpha core branch(es) ahead"* ]] && ok "gone on origin, carried by the pin: its declaration is named to drop" || bad "released: $out"

# 2026-12-22 (macOS instance, 51 of 55 branches "ahead", 8 really): core/ is wired by cherry-pick and a branch merges
# train/next in. Counted is what the branch itself brings and core/ does not carry, by content.
D="$T/pick"; git clone -q "$T/origin.git" "$D" 2>/dev/null
put() { printf '%s\n' "$2" > "$D/$1"; git -C "$D" add "$1"; git -C "$D" commit -q -m "$3"; }
git -C "$D" checkout -q -b train/next; put t1.txt t "t1"; git -C "$D" push -q origin train/next
git -C "$D" checkout -q -b feat/p main; put p1.txt p "p1"; p1=$(git -C "$D" rev-parse HEAD)
git -C "$D" merge -q --no-edit train/next; git -C "$D" push -q origin feat/p
mkdir -p "$T/q/.claude/rules"; git clone -q "$T/origin.git" "$T/q/core" 2>/dev/null; git -C "$T/q" init -q
printf '{"alpha":{"core/changelog.d/p.md#pr2":{"kind":"unreleased","until":"2099-01-01","core_pr":"o/r#2","core_branch":"feat/p"}}}' > "$T/q/.claude/rules/local-machinery.json"
ACUQ() { "$PY" "$HERE/alpha_catch_up.py" --repo "$T/q" --check; }
LMQ() { "$PY" "$HERE/local-machinery.py" --repo "$T/q" --home "$T/home" --today 2026-12-22; }
out=$(ACUQ); [[ $out == *"feat/p"*"1 commit(s) ahead"* ]] && ok "train commits merged into the branch are not its own" || bad "own commits: $out"
printf 'own\n' > "$T/q/core/own.txt"; git -C "$T/q/core" add own.txt; git -C "$T/q/core" commit -q -m own
git -C "$T/q/core" cherry-pick "$p1" >/dev/null
out=$(ACUQ); [[ $out == *"ok feat/p"* ]] && ok "a commit wired by cherry-pick is carried" || bad "picked: $out"
# the same subject with other content is not carried (Windows review of #1110)
put p1.txt p-new "p1"; p2=$(git -C "$D" rev-parse HEAD); git -C "$D" push -q origin feat/p
out=$(ACUQ); [[ $out == *"feat/p"*"1 commit(s) ahead"* ]] && ok "same subject, new content: named as missing" || bad "subject: $out"
# merged into the train and deleted on origin while core/ lacks the last commit: still named, then silent once wired
git -C "$D" checkout -q train/next; git -C "$D" merge -q --no-ff --no-edit feat/p; put t2.txt t "t2"
git -C "$D" push -q origin train/next; git -C "$D" push -q origin --delete feat/p; git -C "$T/q/core" fetch -q origin train/next
out=$(LMQ); [[ $out == *"alpha core branch(es) ahead"*"feat/p"*"1 commit(s) ahead"* ]] && ok "merged and gone, not carried by core/: named with its one commit" || bad "merged, missing: $out"
git -C "$T/q/core" cherry-pick "$p2" >/dev/null
out=$(LMQ); [[ $out != *"feat/p"* ]] && ok "merged and gone, carried: silent at the session start" || bad "merged, carried: $out"
out=$(ACUQ); rc=$?; [[ $rc == 0 && $out == *"ok feat/p"*"gone on origin"* ]] && ok "merged and gone, carried: --check says ok" || bad "check gone: rc=$rc $out"

# review of #1182: a branch merged into the train that then grew is no ancestor of the train - its merged commit was
# excluded with the train, and core/ lacking it read "carries it". Both ways into the train: its own merge (feat/g), and
# through a branch stacked on it (feat/s). core/ picks the new commit first, then the merged one.
grow() { # $1 branch, $2 the branch that is merged into the train
  local b="$1" c="${1#feat/}" c1 c2
  git -C "$D" checkout -q -b "$b" main; put "${c}1.txt" 1 "${c}1"; c1=$(git -C "$D" rev-parse HEAD)
  [ "$2" = "$b" ] || { git -C "$D" checkout -q -b "$2"; put "${c}top.txt" t "${c}top"; }
  git -C "$D" checkout -q train/next; git -C "$D" merge -q --no-ff --no-edit "$2"; put "${c}after.txt" a "${c}after"
  # a foreign branch comes into the train after that, and with the train into the branch: not its own
  git -C "$D" checkout -q -b "feat/other-$c"; put "${c}other.txt" o "${c}other"; git -C "$D" checkout -q train/next
  git -C "$D" merge -q --no-ff --no-edit "feat/other-$c"
  git -C "$D" checkout -q "$b"; git -C "$D" merge -q --no-ff --no-edit train/next; put "${c}2.txt" 2 "${c}2"; c2=$(git -C "$D" rev-parse HEAD)
  git -C "$D" push -q origin train/next "$b"; git -C "$T/q/core" fetch -q origin train/next
  printf '{"alpha":{"x#1":{"kind":"unreleased","until":"2099-01-01","core_pr":"o/r#3","core_branch":"%s"}}}' "$b" > "$T/q/.claude/rules/local-machinery.json"
  out=$(ACUQ); [[ $out == *"$b"*"2 commit(s) ahead"* ]] && ok "$3, then grew: both commits missing" || bad "$3, grew, none: $out"
  git -C "$T/q/core" cherry-pick "$c2" >/dev/null
  out=$(ACUQ); [[ $out == *"$b"*"1 commit(s) ahead"* ]] && ok "$3, then grew: only the new one wired, the merged one is missing" || bad "$3, grew, new only: $out"
  git -C "$T/q/core" cherry-pick "$c1" >/dev/null
  out=$(ACUQ); [[ $out == *"ok $b"* ]] && ok "$3, then grew: both wired, carried (control)" || bad "$3, grew, both: $out"
}
grow feat/g feat/g "merged into the train"
grow feat/s feat/s-top "merged through a stacked branch"

# deep check of #1199: merged into the train, then the train taken in as a FAST-FORWARD (git's default there), then grown.
# The graph is that of a branch freshly cut from the train; only the declaration's core_commit names the earlier commit.
git -C "$D" checkout -q -b feat/f main; put f1.txt 1 f1; f1=$(git -C "$D" rev-parse HEAD)
git -C "$D" checkout -q train/next; git -C "$D" merge -q --no-ff --no-edit feat/f; fm=$(git -C "$D" rev-parse HEAD)
git -C "$D" checkout -q feat/f; git -C "$D" merge -q --ff-only train/next; put f2.txt 2 f2; f2=$(git -C "$D" rev-parse HEAD)
git -C "$D" push -q origin train/next feat/f; git -C "$T/q/core" fetch -q origin train/next feat/f
git -C "$T/q/core" cherry-pick "$f2" >/dev/null
declf() { printf '{"alpha":{"x#1":{"kind":"unreleased","until":"2099-01-01","core_pr":"o/r#4","core_branch":"feat/f"%s}}}' "$1" > "$T/q/.claude/rules/local-machinery.json"; }
declf ",\"core_commit\":\"$f1\""
out=$(ACUQ); [[ $out == *"feat/f"*"1 commit(s) ahead"* ]] && ok "fast-forwarded to the train, then grew: core_commit names the merged one, it is missing" || bad "ff, named: $out"
declf ""
out=$(ACUQ); [[ $out == *"ok feat/f"*"(*)"*"as far as the graph shows"*"core_commit"* ]] && ok "  ... no core_commit: --check says what it cannot see" || bad "ff, unnamed: $out"
declf ",\"core_commit\":\"$fm\""
out=$(ACUQ); [[ $out == *"ok feat/f"*"as far as the graph shows"* ]] && ok "  ... a core_commit that is a step of the train counts nothing foreign" || bad "ff, train commit: $out"
declf ",\"core_commit\":\"$f2\""   # the usual value after re-wiring (review of #1199: the note went silent exactly then)
out=$(ACUQ); [[ $out == *"ok feat/f"*"(*)"*"as far as the graph shows"* ]] && ok "  ... core_commit names the newest wired commit: the note stays" || bad "ff, newest: $out"
git -C "$T/q/core" cherry-pick "$f1" >/dev/null; declf ",\"core_commit\":\"$f1\""
out=$(ACUQ); [[ $out == *"ok feat/f"* && $out != *"as far as"* ]] && ok "  ... both wired, carried, nothing left to say (control)" || bad "ff, both: $out"
declf ""; git -C "$T/q/core" merge -q --no-edit "$f2" >/dev/null 2>&1
out=$(ACUQ); [[ $out == *"ok feat/f"* && $out != *"as far as"* ]] && ok "  ... core/ contains the tip itself: nothing unseen (control)" || bad "ff, merged: $out"

# 2026-12-23 (macOS instance): a pick whose conflict was resolved has another patch than its source and read as missing
# at every start. `cherry-pick -x` names the source; without that name nothing is assumed.
git -C "$D" checkout -q -b feat/c main; put own.txt theirs c1; c1=$(git -C "$D" rev-parse HEAD); git -C "$D" push -q origin feat/c
git -C "$T/q/core" fetch -q origin feat/c
printf '{"alpha":{"x#1":{"kind":"unreleased","until":"2099-01-01","core_pr":"o/r#5","core_branch":"feat/c"}}}' > "$T/q/.claude/rules/local-machinery.json"
resolve() { # $@ = flags of cherry-pick
  git -C "$T/q/core" cherry-pick "$@" "$c1" >/dev/null 2>&1; printf 'both\n' > "$T/q/core/own.txt"; git -C "$T/q/core" add own.txt
  git -C "$T/q/core" -c core.editor=true cherry-pick --continue >/dev/null 2>&1
}
before=$(git -C "$T/q/core" rev-parse HEAD); resolve
out=$(ACUQ); [[ $out == *"feat/c"*"1 commit(s) ahead"* ]] && ok "a resolved conflict, source not named: still counted as missing" || bad "resolved, unnamed: $out"
git -C "$T/q/core" reset -q --hard "$before"; resolve -x
out=$(ACUQ); [[ $out == *"ok feat/c"* ]] && ok "a resolved conflict, picked with -x: carried" || bad "resolved, -x: $out"
put own.txt again c2; git -C "$D" push -q origin feat/c
out=$(ACUQ); [[ $out == *"feat/c"*"1 commit(s) ahead"* ]] && ok "  ... the branch's next commit is missing again" || bad "resolved, grown: $out"

fixture_end
