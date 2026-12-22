#!/usr/bin/env bash
# release.sh — the core's release path as ONE script: the release wagon rides in the train, the tag follows the merge.
#
#   release.sh wagon X.Y.Z   in a train worktree (branch train/*): assemble the changelog, set the version line of
#                            .claude-plugin/plugin.json and the BETA channel's ref (brain-core-next) in
#                            .claude-plugin/marketplace.json to vX.Y.Z, one commit; refused unless that commit is
#                            release-only (helpers/release-only.cjs) and its own pin check is green.
#   release.sh tag X.Y.Z     after the train merged: tag the first-parent commit of main that brought version X.Y.Z
#                            (the train's merge - never whatever main is later), push the tag, then the pin check,
#                            then this machine's brain-update.sh (not past a hold, scripts/core-update-hold.sh) and
#                            the brain's committed core pin read back against the tag.
#   release.sh check X.Y.Z   the pin check alone (exit 0 = pinned).
#
# Only the beta channel: the stable pin moves on its own criteria (scripts of the operator's instance), never here.
# `wagon` and `tag` carry the operator's word for this release: the core guard rule `release_sh_operator_word`
# (mechanism-rules.json) holds both until the call quotes it - the same word the train was cut with.
#
# WHY (measured 2026-12-09, release 2.1.9; the operator's instance holds the inventory of 74 checks on the path): a
# version line and a changelog hit 16 holds - a release PR on its own branch got no macOS/Windows CI the ruleset
# demands, the pin rode a second PR with the same gap, and the steps lived as prose in skill pr-watchdog. The train
# carries the full OS matrix and the one review round; the wagon on top is release-only and inherits both. The
# self-pin (a ref equal to the version being cut) is already green in scripts/suite-check.py. Every security check
# stays where it is: leak scan, name guard, CI on both systems, the other instance's content review, the operator's
# word (guard rule above), tag = version = changelog (CI release-tag), pin = tag (here).
#
# Run from the core clone or worktree (cwd). Exit 0 done, 1 refused or check red, 2 usage.
set -u
die() { echo "release.sh: $*" >&2; exit 1; }
[ $# -eq 2 ] || { sed -n 2,15p "$0" >&2; exit 2; }
CMD="$1"; VER="${2#v}"; CHAN="brain-core-next"; TAG="v$VER"
D="$(cd "$(dirname "$0")/.." && pwd)"
# node and python on Windows cannot open a Git Bash path (docs/os-traps.md OS-3/OS-19): hand them the native form
if command -v cygpath >/dev/null 2>&1; then DN="$(cygpath -m "$D")"; else DN="$D"; fi
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "release.sh: version X.Y.Z, got $VER" >&2; exit 2; }
PY=python3
"$PY" -c "import sys" >/dev/null 2>&1 || PY=python  # a run probe, not existence: python3 on Windows can be the Store stub (docs/os-traps.md OS-17)

# `git show <rev>:<path>` with a slash before the colon is rewritten by Git Bash into a path list (Windows review
# 2026-12-09: "ambiguous argument 'origin\main;.claude-plugin\plugin.json'"): resolve the rev to a sha first.
show() { git show "$(git rev-parse "$1^{commit}" 2>/dev/null):$2" 2>/dev/null; }
version_at() { show "$1" .claude-plugin/plugin.json | "$PY" -c 'import json,sys; print(json.load(sys.stdin).get("version",""))' 2>/dev/null; }
ref_at() { show "$1" .claude-plugin/marketplace.json | "$PY" -c 'import json,sys
c=sys.argv[1]
print(next(((p.get("source") or {}).get("ref","") for p in json.load(sys.stdin)["plugins"] if p.get("name")==c), ""))' "$CHAN" 2>/dev/null; }

# The brain around this core clone: RELEASE_SCOPE_BRAIN or RELEASE_BRAIN (a fixture, a clone outside a brain), else the
# superproject - for a worktree of the submodule, the one its git dir belongs to. Empty = none found. One reader for the
# wagon's scope cut and the tag's local update (2026-12-15: the wagon cut the scope with the core worktree as root and
# found no scope, twice - 357662d, a51f810).
brain_root() {
  local b="${RELEASE_SCOPE_BRAIN:-${RELEASE_BRAIN:-$(git rev-parse --show-superproject-working-tree 2>/dev/null)}}" wt
  if [ -z "$b" ]; then
    wt=$(git config --file "$(git rev-parse --git-common-dir)/config" core.worktree 2>/dev/null)
    [ -n "$wt" ] && b=$(cd "$(git rev-parse --git-common-dir)/$wt/.." 2>/dev/null && pwd)
  fi
  printf '%s' "$b"
}
pin_check() { # $1 = rev holding the marketplace
  local v ref
  v="$(version_at "$TAG")"
  [ "$v" = "$VER" ] || { echo "PIN-CHECK RED: tag $TAG missing or its plugin.json says '$v'"; return 1; }
  ref="$(ref_at "$1")"
  [ "$ref" = "$TAG" ] || { echo "PIN-CHECK RED: $CHAN on $1 pins '$ref', not $TAG"; return 1; }
  echo "PIN-CHECK GREEN: $TAG = plugin.json $VER, $CHAN on $1 pins $TAG"
}

case "$CMD" in
  wagon)
    case "$(git rev-parse --abbrev-ref HEAD)" in train/*) ;; *) die "the wagon rides on a train/* branch (full OS matrix), not on $(git rev-parse --abbrev-ref HEAD)";; esac
    [ -z "$(git status --porcelain)" ] || die "worktree not clean"
    git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG exists already"
    base="$(git rev-parse HEAD)"
    # The train/next wagon is the one on the head origin/train/next carries, whatever the local branch is called: a second
    # worktree can hold the name train/next, and a wagon on another train/* name skipped the full-run check, the member
    # list and the recorded cut without a word (release 2.1.13, macOS instance, register release-wagon-liest-branch-namen).
    git fetch -q origin train/next 2>/dev/null
    on_next=""
    if [ "$(git rev-parse --abbrev-ref HEAD)" = "train/next" ] || [ "$base" = "$(git rev-parse -q --verify origin/train/next 2>/dev/null)" ]; then on_next=1; fi
    # train/next: the wagon goes on a head whose FULL run went green - the one run per release on all three OS, started
    # by hand on the head to cut (ci.yml workflow_dispatch); only then the release PR's matrix is skipped (job `proven`,
    # release_only). A push to train/next runs ubuntu only (2026-12-10: every merge started ~60 min on Windows, the
    # next merge cancelled the pending one, and a head rarely got green while merges went on).
    if [ -n "$on_next" ]; then
      run=$(gh run list --workflow CI --branch train/next --event workflow_dispatch --commit "$base" --status success \
        --json databaseId -q '.[0].databaseId' 2>/dev/null)
      ran=0
      # all three portability checks RAN green in it - the same count job `proven` takes from the run
      [ -n "$run" ] && ran=$(gh run view "$run" --json jobs \
        -q '[.jobs[] | select((.name == "portability (ubuntu-latest)" or .name == "portability (macos-latest)" or .name == "portability (windows-latest)") and .conclusion == "success")] | length' 2>/dev/null)
      # The cheap push run (ubuntu, minutes) reads the merged state first (2026-12-10, release 2.1.12: the push run on
      # 3986c30 went red at 14:57, the 25-min full run was started at 15:02 anyway and went red on the same case). A
      # red or running push run on the head is said before the full run is asked for.
      if [ "${ran:-0}" -lt 3 ] 2>/dev/null; then
        push=$(gh run list --workflow CI --branch train/next --event push --commit "$base" \
          --json conclusion,status,url -q '.[0] | "\(.status) \(.conclusion) \(.url)"' 2>/dev/null)
        case "$push" in
          "completed failure "*) die "train/next head ${base:0:7}: its push run is RED (${push##* }) - fix the merged state first, a full run on it fails the same way" ;;
          "in_progress "*|"queued "*) die "train/next head ${base:0:7}: its push run still runs (${push##* }) - wait for it green, then start the full run" ;;
        esac
      fi
      [ "${ran:-0}" -ge 3 ] 2>/dev/null || die "train/next head ${base:0:7} has no green full run (all three portability checks) - push this head, then start both runs:
  gh workflow run CI --ref train/next
  gh workflow run mutation-probe --ref train/next
(~25 min; it runs on the head origin/train/next has then - it must be ${base:0:7}). Then run the wagon again."
      # The probe skips the release commit only when it passed on this head (mutation-probe.yml, step `proven`), and nothing
      # else starts it on train/next: release 2.1.17 ran it 33 min again, its head had no probe run at all (2026-12-18).
      # Said, never a stop: without it the release is slower, not wrong.
      [ -n "$(gh run list --workflow mutation-probe --branch train/next --commit "$base" --status success \
        --json databaseId -q '.[0].databaseId' 2>/dev/null)" ] \
        || echo "NOTE: mutation-probe has not passed on ${base:0:7} - the release PR runs it in full (~30 min). To save that: gh workflow run mutation-probe --ref train/next, wait for green, then the wagon." >&2
    fi
    # train/next: the release PR's member list comes from the branch, never typed (helpers/train-members.cjs; release
    # 2.1.11 #915 needed it by hand, and a member left out of a typed list rides to main unread by every gate). Read
    # BEFORE the wagon commit and the recorded cut (Windows review of #919, N1): a commit without a PR merge stops the
    # wagon with the branch untouched, so the fix can still be pushed to train/next.
    members=""
    if [ -n "$on_next" ]; then
      git fetch -q origin main || die "fetch of main failed - the member list needs origin/main"
      list=$(node "$DN/helpers/train-members.cjs" "$DN" origin/main "$base") \
        || die "train/next carries a commit without a PR merge (named above) - merge every PR into train/next with a merge commit; revert or re-land the commit through a PR, then cut again. Nothing was committed."
      members=$(printf '## Merge train - release %s over train/next\n\nMembers (from git: every PR merged into train/next since main; the one release review at the train head judges each with its own line):\n\n%s\n' "$VER" "$list")
    fi
    # A head that carries the wagon already (version $VER, no tag yet): a fix the review round asked for merged after
    # it, so its fragment folds into the existing section - a second wagon, never a hand edit (2026-12-11, 2.1.14 #993).
    # Content review of #1010: a local tag check misses a tag that exists only at origin (the wagon fetches no tags) -
    # ask origin itself before folding into a section that may already be released. ls-remote: 0 found, 2 not found.
    fold=""
    if [ "$(version_at HEAD)" = "$VER" ]; then
      git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1; lr=$?
      [ "$lr" -eq 0 ] && die "$TAG exists at origin - version $VER is released, a late fix goes into the next version"
      [ "$lr" -eq 2 ] || die "could not ask origin whether $TAG exists (git ls-remote exit $lr) - nothing folded"
      fold="--fold"
    fi
    "$PY" "$DN/scripts/changelog-assemble.py" "$VER" --root "$DN" $fold || die "changelog-assemble refused"
    RS_ROOT="$DN" RS_VER="$VER" RS_CHAN="$CHAN" "$PY" - <<'PYEOF' || die "version or pin line not written"
import json, os, pathlib, re, sys
# values come in the environment, never as argv after `-` (docs/os-traps.md OS-6)
root, ver, chan = pathlib.Path(os.environ["RS_ROOT"]), os.environ["RS_VER"], os.environ["RS_CHAN"]
p = root / ".claude-plugin" / "plugin.json"
s = p.read_text(encoding="utf-8")
s2, n = re.subn(r'("version"\s*:\s*")[^"]*(")', r'\g<1>' + ver + r'\g<2>', s, count=1)
m = root / ".claude-plugin" / "marketplace.json"
t = m.read_text(encoding="utf-8")
# the channel's own entry, parsed as JSON - a missing ref there must never move the next plugin's ref (review N4a)
entry = next((e for e in json.loads(t)["plugins"] if e.get("name") == chan), None)
if not n or not entry or "ref" not in (entry.get("source") or {}):
    sys.exit(1)
i = t.find('"name": "%s"' % chan)
j = t.find('"ref"', i)
k = t.find('"name"', i + 1)
if i < 0 or j < 0 or (0 <= k < j):
    sys.exit(1)
t2 = t[:j] + re.sub(r'("ref"\s*:\s*")[^"]*(")', r'\g<1>v' + ver + r'\g<2>', t[j:], count=1)
p.write_text(s2, encoding="utf-8"); m.write_text(t2, encoding="utf-8")
PYEOF
    git add -A CHANGELOG.md changelog.d .claude-plugin/plugin.json .claude-plugin/marketplace.json
    git commit -q -m "chore: release $VER" || die "commit failed"
    node "$DN/helpers/release-only.cjs" "$DN" "$base" HEAD || die "the wagon is not release-only - reset it: git reset --hard $base"
    [ "$(version_at HEAD)" = "$VER" ] && [ "$(ref_at HEAD)" = "$TAG" ] || die "the wagon does not carry version $VER and the $CHAN pin $TAG - reset it: git reset --hard $base"
    # train/next: the cut is recorded by the script, never typed - release-freeze-gate then holds only pushes to train/next
    if [ -n "$on_next" ]; then
      sroot="$(brain_root)"   # the scope lives in the brain's .claude-state, never in this clone
      "$PY" "$DN/scripts/release-scope.py" cut "$(git rev-parse HEAD)" --branch train/next ${sroot:+--root "$sroot"} \
        || die "no open release scope recorded the cut, so nothing freezes train/next - open the scope (release-scope.py), then run: release-scope.py cut $(git rev-parse HEAD) (review of #914, N4)"
    fi
    # `train head:` names the head the release review and the OS checks are read at (release-preflight.sh check 8 covers
    # every member from a review on this thread that names it - Windows review of #938, N3)
    [ -n "$members" ] && printf '%s\ntrain head: %s\n' "$members" "$(git rev-parse HEAD)"
    echo "WAGON: $(git rev-parse --short HEAD) chore: release $VER on $(git rev-parse --abbrev-ref HEAD) - push, one CI + review round at this head, merge, then: release.sh tag $VER"
    ;;
  tag)
    git fetch -q --tags origin main || die "fetch failed"
    [ "$(version_at origin/main)" = "$VER" ] || die "origin/main does not carry version $VER - the train with the wagon is not merged"
    # the first-parent commit of main that brought the version: the train's merge, so a PR merged after it never
    # lands in the tag without its changelog line (Windows review 2026-12-09, N4b)
    at="$(git rev-parse origin/main)"
    for c in $(git rev-list --first-parent origin/main); do
      [ "$(version_at "$c")" = "$VER" ] || break
      at="$c"
    done
    if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
      [ "$(git rev-parse "$TAG^{commit}")" = "$at" ] || die "tag $TAG exists on another commit"
    else
      git tag -a "$TAG" -m "$TAG" "$at" || die "tag failed"
      git push -q origin "refs/tags/$TAG" || die "tag push failed"
    fi
    pin_check "$at" || exit 1
    # The releasing machine installs what it just released (2026-12-12: the core session pinned 2.1.14 and closed; the
    # next start installed it 11 s in, after the plugins had loaded, and the operator had to restart twice). The brain
    # is the superproject of this core clone - for a worktree of the submodule, the one its git dir belongs to.
    # RELEASE_BRAIN names it directly (a fixture, a clone outside a brain).
    brain="$(brain_root)"
    if [ -z "$brain" ] || [ ! -f "$brain/core/scripts/brain-update.sh" ]; then
      echo "NOTE no brain around this core clone - bring the releasing brain to $TAG with its core/scripts/brain-update.sh"
      exit 0
    fi
    # The brain's standing holds bind this run as they bind the automatic one at a start (content review of #1009,
    # blocking 1: a release on a held show machine moved core/ and pushed the pin anyway) - the one reader both use,
    # plus a standing lock (an automatic run still going). The release itself is done; only the local update waits.
    # Only the reader's explicit `-` means "no hold"; empty output or another exit code holds (delta review of #1009).
    if [ -f "$D/scripts/core-update-hold.sh" ]; then
      hold=$(cd "$brain" && bash "$D/scripts/core-update-hold.sh" 2>/dev/null); hrc=$?
      hold="${hold//$'\r'/}"
      if [ "$hrc" -ne 0 ] || [ -z "$hold" ]; then
        hold="the hold reader scripts/core-update-hold.sh of this core clone failed (rc $hrc$([ -z "$hold" ] && printf ', no answer')) - it holds"
      elif [ "$hold" = "-" ]; then
        hold=""
      fi
    else
      hold="the hold reader scripts/core-update-hold.sh is missing in this core clone"
    fi
    # One update at a time: the release TAKES the lock the session start takes (the same mkdir(2) through Python - the
    # mkdir tool of uutils says "created" for an existing directory, OS-26 - and the same takeover of a lock older than an
    # hour), so a start during this update holds instead of starting a second one (delta review of #1009). The path is
    # relative to the brain, so Python on Windows never gets a Git Bash path (OS-19).
    lock=".claude-state/brain-update-auto.lock"
    if [ -z "$hold" ]; then
      mkdir -p "$brain/.claude-state"
      [ -d "$brain/$lock" ] && [ -n "$(find "$brain/$lock" -maxdepth 0 -mmin +60 2>/dev/null)" ] && rmdir "$brain/$lock" 2>/dev/null
      (cd "$brain" && "$PY" -c 'import os, sys; os.mkdir(sys.argv[1])' "$lock" 2>/dev/null) \
        || hold="an automatic run is still going (lock $lock)"
    fi
    if [ -n "$hold" ]; then
      echo "NOTE local update held: $hold - bring $brain to $TAG by hand: bash core/scripts/brain-update.sh"
      exit 0
    fi
    # The lock goes when brain-update.sh has RETURNED, never from an EXIT trap: a TERM/HUP to this script alone ran the
    # trap while brain-update.sh went on as an orphan, and a start could take the lock for a second run (third review of
    # #1009). A signal leaves the lock; it is taken over after an hour, as at the session start.
    BRAIN_UPDATE_ROOT="$brain" bash "$brain/core/scripts/brain-update.sh"; bu=$?
    rmdir "$brain/$lock" 2>/dev/null
    [ "$bu" -eq 0 ] || { echo "LOCAL UPDATE FAILED: $brain is not on $TAG - read the FAIL lines above"; exit 1; }
    # exit 0 is no proof: brain-update.sh ends 0 without moving core/ when the beta channel plugin is not enabled or
    # not installed (review of #1009, blocking 2). The brain's committed pin is the measurement.
    now=$(git -C "$brain" rev-parse -q --verify HEAD:core 2>/dev/null)
    if [ "$now" != "$at" ]; then
      echo "LOCAL UPDATE FAILED: $brain's update ended 0, but its committed core pin is ${now:-unreadable}, not $TAG (${at}) - read its WARN/NOTE lines (is $CHAN enabled and installed in that brain?)"
      exit 1
    fi
    echo "LOCAL UPDATE: $brain runs $TAG (a restart, if the update asked for one, loads it)"
    ;;
  check) git fetch -q --tags origin main; pin_check origin/main ;;
  *) sed -n 2,15p "$0" >&2; exit 2 ;;
esac
