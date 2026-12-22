#!/usr/bin/env bash
# covers: release
# Fixture for scripts/release.sh: the wagon on a train branch is one release-only commit; refused off a train;
# tag + pin check against a local bare "origin"; the tag sits on the train's merge even when main moved on. No network.
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, RESULT line (fixture-lib.sh)
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
G() { git -C "$T/w" -c user.name=t -c user.email=t@example.invalid "$@"; }
git init -q --bare "$T/origin.git"
git init -q -b main "$T/w"
mkdir -p "$T/w/.claude-plugin" "$T/w/changelog.d" "$T/w/scripts" "$T/w/helpers"
cp "$SRC/scripts/release.sh" "$SRC/scripts/changelog-assemble.py" "$T/w/scripts/"
# the hold reader release.sh tag runs in the brain, with the machine-key.sh it sources
cp "$SRC/scripts/core-update-hold.sh" "$SRC/scripts/machine-key.sh" "$T/w/scripts/" || bad "fixture input: scripts/core-update-hold.sh missing"
# the helpers release.sh names, read from release.sh itself - never a hand list (2026-12-10: the list missed
# train-members.cjs after #919); all of helpers/ would bring gates that judge the fixture's own commits
for h in $(grep -o 'helpers/[a-z0-9-]*\.cjs' "$SRC/scripts/release.sh" | sort -u); do cp "$SRC/$h" "$T/w/helpers/"; done
[ -f "$T/w/helpers/train-members.cjs" ] && [ -f "$T/w/helpers/release-only.cjs" ] || bad "fixture input: release.sh names no helpers any more - the copy read nothing"
printf '{\n  "name": "x",\n  "version": "1.0.0"\n}\n' > "$T/w/.claude-plugin/plugin.json"
printf '{\n  "plugins": [\n    {\n      "name": "brain-core",\n      "source": {\n        "source": "url",\n        "ref": "v1.0.0"\n      }\n    },\n    {\n      "name": "brain-core-next",\n      "source": {\n        "source": "url",\n        "ref": "v1.0.0"\n      }\n    }\n  ]\n}\n' > "$T/w/.claude-plugin/marketplace.json"
printf '# Changelog\n\n## 1.0.0 — 2026-01-01\n\n- first\n' > "$T/w/CHANGELOG.md"
printf 'readme\n' > "$T/w/changelog.d/README.md"
G add -A; G commit -q -m init; G remote add origin "$T/origin.git"; G push -q origin main
G tag -a v1.0.0 -m v1.0.0; G push -q origin v1.0.0
printf -- '- **a fix** (test: T0)\n' > "$T/w/changelog.d/fix-a.md"; G add -A; G commit -q -m "fix: a"
R() { (cd "$T/w" && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid bash scripts/release.sh "$@" 2>&1); }

if out="$(R wagon 1.0.1)"; then bad "wagon off a train ran: $out"; else ok "wagon off a train branch is refused"; fi
if out="$(R wagon 1.0.1 brain-core)"; then bad "a channel argument ran: $out"; else ok "a channel argument (the stable pin) is refused"; fi
G checkout -q -b train/release-1-0-1
if out="$(R wagon 1.0.1)"; then ok "wagon on a train branch"; else bad "wagon failed: $out"; fi
if grep -q '"version": "1.0.1"' "$T/w/.claude-plugin/plugin.json"; then ok "version line set"; else bad "version not set"; fi
if [ "$(grep -c '"ref": "v1.0.1"' "$T/w/.claude-plugin/marketplace.json")" = 1 ]; then ok "only the beta channel pinned"; else bad "pin lines wrong"; fi
if grep -q '^## 1.0.1' "$T/w/CHANGELOG.md" && [ ! -f "$T/w/changelog.d/fix-a.md" ]; then ok "changelog assembled"; else bad "changelog not assembled"; fi
if out="$(R tag 1.0.1)"; then bad "tag before merge ran: $out"; else ok "tag before the merge is refused"; fi
G checkout -q main; G merge -q --no-ff -m "Merge train" train/release-1-0-1
merge="$(G rev-parse HEAD)"
printf 'late\n' > "$T/w/late.txt"; G add late.txt; G commit -q -m "a PR merged after the train"; G push -q origin main
out="$(R tag 1.0.1)"; rc=$?
if [ $rc -eq 0 ] && [[ "$out" == *"PIN-CHECK GREEN"* ]]; then ok "tag + pin check green after the merge"; else bad "tag rc=$rc: $out"; fi
[[ "$out" == *"NOTE no brain around this core clone"* ]] && ok "a clone outside a brain: the local update is named, not run" || bad "no-brain note missing: $out"
# the releasing brain installs the release (2026-12-12: pinned and closed, the next start installed it after the plugins
# loaded - two restarts): after a green pin check its brain-update.sh runs with BRAIN_UPDATE_ROOT set to that brain
# The brain: a git repo whose core/ is a clean checkout detached on a tag (the normal state - the hold reader passes it),
# pinned as a gitlink. The stub update logs its run and, given UPD_PIN, commits that sha as the brain's core pin.
mkdir -p "$T/brain/core/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'printf "ran root=%s\n" "$BRAIN_UPDATE_ROOT" > "$UPD_LOG"' \
  '[ -d "$BRAIN_UPDATE_ROOT/.claude-state/brain-update-auto.lock" ] && echo "lock held during the run" >> "$UPD_LOG"' \
  'if [ -n "${UPD_PIN:-}" ]; then git -C "$BRAIN_UPDATE_ROOT" update-index --cacheinfo "160000,$UPD_PIN,core" && git -C "$BRAIN_UPDATE_ROOT" -c user.name=t -c user.email=t@example.invalid commit -q -m pin; fi' \
  '[ -n "${UPD_SLEEP:-}" ] && sleep "$UPD_SLEEP"' \
  'exit "${UPD_RC:-0}"' > "$T/brain/core/scripts/brain-update.sh"
GC() { git -C "$T/brain/core" -c user.name=t -c user.email=t@example.invalid "$@"; }
GB() { git -C "$T/brain" -c user.name=t -c user.email=t@example.invalid "$@"; }
git init -q "$T/brain/core"; GC add -A; GC commit -q -m core; GC tag v0.9.0; GC checkout -q --detach v0.9.0
git init -q "$T/brain"; GB update-index --add --cacheinfo "160000,$(GC rev-parse HEAD),core"; GB commit -q -m brain
U() { RELEASE_BRAIN="$T/brain" UPD_LOG="$T/upd.log" R tag 1.0.1; }
# review of #1009, blocking 1: the brain's standing holds bind the release's update as they bind the automatic one
mkdir -p "$T/brain/.claude/rules"; printf '{"hold_until": "2999-01-01", "reason": "show day"}\n' > "$T/brain/.claude/rules/core-update.json"
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ $rc -eq 0 ] && [ ! -e "$T/upd.log" ] && [[ "$out" == *"NOTE local update held: held until 2999-01-01"*"show day"*"bring $T/brain to v1.0.1 by hand: bash core/scripts/brain-update.sh"* ]]; then
  ok "a hold date in the brain: the update is not run, the release ends 0 with the held NOTE"
else bad "held by date rc=$rc ran=$([ -e "$T/upd.log" ] && echo yes || echo no): $out"; fi
# delta review of #1009: a broken reader (fails silently, or truncated to 0 bytes) is no "no hold" - the show-day hold
# above must still hold. Only the reader's explicit `-` lets the update run.
printf 'exit 2\n' > "$T/w/scripts/core-update-hold.sh"
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ $rc -eq 0 ] && [ ! -e "$T/upd.log" ] && [[ "$out" == *"NOTE local update held: the hold reader"*"failed (rc 2"* ]]; then
  ok "a hold reader that exits 2 silently holds the update"
else bad "reader exit 2 rc=$rc ran=$([ -e "$T/upd.log" ] && echo yes || echo no): $out"; fi
: > "$T/w/scripts/core-update-hold.sh"
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ $rc -eq 0 ] && [ ! -e "$T/upd.log" ] && [[ "$out" == *"NOTE local update held: the hold reader"*"failed (rc 0, no answer)"* ]]; then
  ok "an empty hold reader (0 bytes) holds the update"
else bad "empty reader rc=$rc ran=$([ -e "$T/upd.log" ] && echo yes || echo no): $out"; fi
cp "$SRC/scripts/core-update-hold.sh" "$T/w/scripts/core-update-hold.sh"
rm -f "$T/brain/.claude/rules/core-update.json"
mkdir -p "$T/brain/.claude-state/brain-update-auto.lock"
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ $rc -eq 0 ] && [ ! -e "$T/upd.log" ] && [[ "$out" == *"NOTE local update held: an automatic run is still going"* ]]; then
  ok "an automatic run still going (its lock): the update is not run, the release ends 0 with the held NOTE"
else bad "held by lock rc=$rc ran=$([ -e "$T/upd.log" ] && echo yes || echo no): $out"; fi
# a lock older than an hour is a run that died: taken over, as at a session start
touch -t 200001010000 "$T/brain/.claude-state/brain-update-auto.lock"
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ -e "$T/upd.log" ] && [[ "$out" != *"local update held"* ]] && [ ! -d "$T/brain/.claude-state/brain-update-auto.lock" ]; then
  ok "a lock older than an hour is taken over and released"
else bad "stale lock rc=$rc ran=$([ -e "$T/upd.log" ] && echo yes || echo no): $out"; fi
# review of #1009, blocking 2: exit 0 without the pin on the tag (beta plugin not enabled / not installed) is no success
rm -f "$T/upd.log"; out="$(U)"; rc=$?
if [ $rc -eq 1 ] && [ -e "$T/upd.log" ] && [[ "$out" == *"LOCAL UPDATE FAILED"*"committed core pin is $(GB rev-parse HEAD:core), not v1.0.1"* ]] && [[ "$out" != *"LOCAL UPDATE: "* ]]; then
  ok "an update that ends 0 with the brain's pin not on the tag fails the tag step"
else bad "update 0 without the pin rc=$rc: $out"; fi
out="$(UPD_RC=1 U)"; rc=$?
[ $rc -ne 0 ] && [[ "$out" == *"LOCAL UPDATE FAILED"* ]] && ok "a failed local update fails the tag step" || bad "failed update rc=$rc: $out"
[ ! -d "$T/brain/.claude-state/brain-update-auto.lock" ] && ok "the lock is released after a failed update" || bad "the lock outlived a failed update"
rm -f "$T/upd.log"; out="$(UPD_PIN="$merge" U)"; rc=$?
if [ $rc -eq 0 ] && grep -q "ran root=$T/brain" "$T/upd.log" 2>/dev/null && [[ "$out" == *"LOCAL UPDATE: "* ]] && [ "$(GB rev-parse HEAD:core)" = "$merge" ]; then
  ok "after a green pin check the brain's update runs on that brain and its pin is read back on the tag"
else bad "local update rc=$rc log=$(cat "$T/upd.log" 2>/dev/null): $out"; fi
# delta review of #1009: the release TAKES the start's lock for its update, so a session start meanwhile holds
if grep -q "lock held during the run" "$T/upd.log" 2>/dev/null && [ ! -d "$T/brain/.claude-state/brain-update-auto.lock" ]; then
  ok "the release holds the auto-update lock during its update and releases it after"
else bad "lock during/after: log=$(cat "$T/upd.log" 2>/dev/null), lock after=$([ -d "$T/brain/.claude-state/brain-update-auto.lock" ] && echo yes || echo no)"; fi
# third review of #1009: TERM to release.sh alone while its update still runs must not free the lock (an EXIT trap did,
# and a start could begin a second update next to the orphan)
rm -f "$T/upd.log"
(cd "$T/w" && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
  RELEASE_BRAIN="$T/brain" UPD_LOG="$T/upd.log" UPD_PIN="$merge" UPD_SLEEP=3 exec bash scripts/release.sh tag 1.0.1 >/dev/null 2>&1) &
rp=$!
for _ in $(seq 1 100); do grep -q '^ran ' "$T/upd.log" 2>/dev/null && break; sleep 0.1; done
kill -TERM "$rp" 2>/dev/null; wait "$rp" 2>/dev/null
if [ -d "$T/brain/.claude-state/brain-update-auto.lock" ]; then ok "TERM to the release during its update leaves the lock (no second update beside the orphan)"
else bad "TERM freed the lock while the update ran on"; fi
sleep 3; rmdir "$T/brain/.claude-state/brain-update-auto.lock" 2>/dev/null
rm -f "$T/upd.log"
out="$(RELEASE_BRAIN="$T/brain" UPD_LOG="$T/upd.log" R check 1.0.2)"
[ ! -e "$T/upd.log" ] && ok "negative control: check alone never runs the update" || bad "check ran the update"
if [ "$(git -C "$T/origin.git" rev-parse -q --verify 'refs/tags/v1.0.1^{commit}')" = "$merge" ]; then ok "the tag sits on the train's merge, not on the later commit"; else bad "tag not on the train's merge"; fi
if out="$(R check 1.0.2)"; then bad "check green for 1.0.2: $out"; else ok "check of an unreleased version is red"; fi

# train/next (2026-12-10): the wagon needs a green FULL run (workflow_dispatch, all three portability checks) on the
# head it is cut on; a push run there is ubuntu only. gh is a stub: GH_RUN = the run id the list query returns,
# GH_RAN = the count of green portability checks the view query returns; every call lands in $T/gh.log.
mkdir -p "$T/bin"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$GH_LOG"' \
  'case "$1 $2 $*" in *"--event push"*) printf "%s\n" "${GH_PUSH:-}" ;; *"--workflow mutation-probe"*) printf "%s\n" "${GH_PROBE:-}" ;; "run list"*) printf "%s\n" "${GH_RUN:-}" ;; "run view"*) printf "%s\n" "${GH_RAN:-0}" ;; esac' > "$T/bin/gh"
chmod +x "$T/bin/gh"
G checkout -q -b train/next main
# the wagon reads its members from the PR merges on train/next (helpers/train-members.cjs): the member rides in as one
G checkout -q -b fix-b train/next
printf 'import os, sys\nopen(os.environ.get("SCOPE_LOG", os.devnull), "a").write(" ".join(sys.argv[1:]) + "\\n")\n' > "$T/w/scripts/release-scope.py"
printf -- '- **b fix** (test: T0)\n' > "$T/w/changelog.d/fix-b.md"; G add -A; G commit -q -m "fix: b"
G checkout -q train/next; G merge -q --no-ff -m "Merge pull request #2 from o/fix-b" fix-b
base="$(G rev-parse HEAD)"
W() { PATH="$T/bin:$PATH" GH_LOG="$T/gh.log" R wagon 1.0.2; }
: > "$T/gh.log"
out="$(GH_RUN="" W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"no green full run"* ]] && [[ "$out" == *"gh workflow run CI --ref train/next"* ]] && [[ "$out" == *"gh workflow run mutation-probe --ref train/next"* ]] && [ "$(G rev-parse HEAD)" = "$base" ]; then
  ok "train/next without a green full run: refused, names the commands that start it and the probe, nothing committed"
else bad "no full run rc=$rc head moved=$([ "$(G rev-parse HEAD)" = "$base" ] || echo yes): $out"; fi
if grep -q -- "--event workflow_dispatch --commit $base --status success" "$T/gh.log" && ! grep -q -- "--event push --commit $base --status success" "$T/gh.log"; then
  ok "the wagon asks for a green workflow_dispatch run on the cut head; the push run is only read for its red"
else bad "gh calls: $(cat "$T/gh.log")"; fi
# the train/next wagon is told by its head, not its branch name (release 2.1.13: train/next was held by another worktree,
# the wagon ran on train/wagon-* and skipped the full-run check, the members and the cut)
G push -q origin train/next; G checkout -q -b train/wagon-other train/next
out="$(GH_RUN="" W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"no green full run"* ]] && [ "$(G rev-parse HEAD)" = "$base" ]; then
  ok "a wagon on another train/* name at origin/train/next's head is the train/next wagon (full run asked)"
else bad "other name rc=$rc: $out"; fi
G checkout -q train/next; G branch -q -D train/wagon-other
out="$(GH_RUN=77 GH_RAN=2 W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"no green full run"* ]] && [ "$(G rev-parse HEAD)" = "$base" ]; then
  ok "a full run with only two portability checks green is refused"
else bad "two of three rc=$rc: $out"; fi
out="$(GH_RUN=77 GH_RAN=garbage W)"; rc=$?
if [ $rc -ne 0 ] && [ "$(G rev-parse HEAD)" = "$base" ]; then ok "an unreadable job count is refused, never read as green"; else bad "garbage count rc=$rc: $out"; fi
out="$(GH_RUN="" GH_PUSH="completed failure https://x/runs/9" W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"push run is RED"* ]] && [ "$(G rev-parse HEAD)" = "$base" ]; then
  ok "a red push run on the head is said before a full run is asked for"
else bad "red push run rc=$rc: $out"; fi
out="$(GH_RUN="" GH_PUSH="in_progress  https://x/runs/9" W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"push run still runs"* ]]; then ok "a running push run is waited for"; else bad "running push rc=$rc: $out"; fi
: > "$T/gh.log"
out="$(GH_RUN=77 GH_RAN=3 GH_PUSH="completed failure https://x/runs/9" W)"; rc=$?
if [ $rc -eq 0 ] && [ "$(G rev-parse HEAD^)" = "$base" ] && grep -q '"version": "1.0.2"' "$T/w/.claude-plugin/plugin.json"; then
  ok "a green full run with all three portability checks: the wagon rides on the cut head"
else bad "green full run rc=$rc: $out"; fi
# release 2.1.17 (2026-12-18): no probe run on the cut head, so the release PR ran it 33 min again - said, never a stop
if [[ "$out" == *"NOTE: mutation-probe has not passed on ${base:0:7}"* ]] && grep -q -- "--workflow mutation-probe --branch train/next --commit $base --status success" "$T/gh.log"; then
  ok "a cut head the mutation probe has not passed is named, and the wagon still rides"
else bad "missing probe not named: $out"; fi
G reset -q --hard "$base"
out="$(GH_RUN=77 GH_RAN=3 GH_PROBE=88 W)"; rc=$?
if [ $rc -eq 0 ] && [[ "$out" != *"mutation-probe has not passed"* ]]; then ok "a passed probe on the cut head is silent"; else bad "passed probe rc=$rc: $out"; fi
# the scope is cut in the brain, never with this clone as its root (2026-12-15: "no open release scope", twice)
G reset -q --hard "$base"; : > "$T/scope.log"
out="$(SCOPE_LOG="$T/scope.log" RELEASE_SCOPE_BRAIN="$T/brain" GH_RUN=77 GH_RAN=3 GH_PUSH="completed success https://x/runs/9" W)"; rc=$?
if [ $rc -eq 0 ] && grep -q "^cut [0-9a-f]\{40\} --branch train/next --root .*/brain\$" "$T/scope.log"; then
  ok "the wagon cuts the release scope in the brain (--root)"
else bad "scope cut rc=$rc: $(cat "$T/scope.log") $out"; fi
if grep -q "run view 77" "$T/gh.log" && grep -q 'portability (windows-latest)' "$T/gh.log" && grep -q 'portability (macos-latest)' "$T/gh.log" && grep -q 'portability (ubuntu-latest)' "$T/gh.log"; then
  ok "the job count reads the three exact required check names of that run"
else bad "gh calls: $(cat "$T/gh.log")"; fi
# a fix the review round asked for merges AFTER the wagon (2026-12-11, 2.1.14 #993: folded into the section by hand):
# a second wagon run folds its fragment into the existing, untagged section
G checkout -q -b fix-c train/next
printf -- '- **c fix** (test: T0)\n' > "$T/w/changelog.d/fix-c.md"; G add -A; G commit -q -m "fix: c"
G checkout -q train/next; G merge -q --no-ff -m "Merge pull request #3 from o/fix-c" fix-c
late="$(G rev-parse HEAD)"
out="$(GH_RUN=77 GH_RAN=3 W)"; rc=$?
cl="$(cat "$T/w/CHANGELOG.md")"
if [ $rc -eq 0 ] && [ "$(G rev-parse HEAD^)" = "$late" ] && [ "$(grep -c '^## 1.0.2' "$T/w/CHANGELOG.md")" = 1 ] \
   && [ ! -f "$T/w/changelog.d/fix-c.md" ] && [ "${cl%%c fix*}" != "$cl" ] \
   && [ "$(printf %s "$cl" | grep -an 'b fix' | cut -d: -f1)" -lt "$(printf %s "$cl" | grep -an 'c fix' | cut -d: -f1)" ] \
   && [ "$(printf %s "$cl" | grep -an 'c fix' | cut -d: -f1)" -lt "$(printf %s "$cl" | grep -an '^## 1.0.1' | cut -d: -f1)" ]; then
  ok "a late fix after the wagon: the second wagon folds its fragment into the one ## 1.0.2 section"
else bad "late fold rc=$rc: $out | $(grep -n '^## \|fix' "$T/w/CHANGELOG.md" | tr '\n' ' ')"; fi
# content review of #1010: the tag exists only at origin (the wagon fetches no tags) - no fold into a released section
git -C "$T/origin.git" tag v1.0.2 "$(git -C "$T/origin.git" rev-parse main)"
G checkout -q -b fix-d train/next
printf -- '- **d fix** (test: T0)\n' > "$T/w/changelog.d/fix-d.md"; G add -A; G commit -q -m "fix: d"
G checkout -q train/next; G merge -q --no-ff -m "Merge pull request #4 from o/fix-d" fix-d
late2="$(G rev-parse HEAD)"
out="$(GH_RUN=77 GH_RAN=3 W 2>&1)"; rc=$?
if [ $rc -ne 0 ] && [ "$(G rev-parse HEAD)" = "$late2" ] && [ -f "$T/w/changelog.d/fix-d.md" ] && [[ "$out" == *"exists at origin"* ]]; then
  ok "a tag only at origin: the wagon refuses to fold into the released section, nothing committed"
else bad "origin-only tag rc=$rc head=$(G rev-parse --short HEAD): $out"; fi
fixture_end
