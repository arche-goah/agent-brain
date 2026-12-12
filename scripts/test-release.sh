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
mkdir -p "$T/brain/core/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'printf "ran root=%s\n" "$BRAIN_UPDATE_ROOT" > "$UPD_LOG"' 'exit "${UPD_RC:-0}"' > "$T/brain/core/scripts/brain-update.sh"
out="$(RELEASE_BRAIN="$T/brain" UPD_LOG="$T/upd.log" R tag 1.0.1)"; rc=$?
if [ $rc -eq 0 ] && grep -q "ran root=$T/brain" "$T/upd.log" 2>/dev/null && [[ "$out" == *"LOCAL UPDATE: "* ]]; then
  ok "after a green pin check the brain's update runs on that brain"
else bad "local update rc=$rc log=$(cat "$T/upd.log" 2>/dev/null): $out"; fi
out="$(RELEASE_BRAIN="$T/brain" UPD_LOG="$T/upd.log" UPD_RC=1 R tag 1.0.1)"; rc=$?
[ $rc -ne 0 ] && [[ "$out" == *"LOCAL UPDATE FAILED"* ]] && ok "a failed local update fails the tag step" || bad "failed update rc=$rc: $out"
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
  'case "$1 $2 $*" in *"--event push"*) printf "%s\n" "${GH_PUSH:-}" ;; "run list"*) printf "%s\n" "${GH_RUN:-}" ;; "run view"*) printf "%s\n" "${GH_RAN:-0}" ;; esac' > "$T/bin/gh"
chmod +x "$T/bin/gh"
G checkout -q -b train/next main
# the wagon reads its members from the PR merges on train/next (helpers/train-members.cjs): the member rides in as one
G checkout -q -b fix-b train/next
printf 'import sys\nsys.exit(0)\n' > "$T/w/scripts/release-scope.py"
printf -- '- **b fix** (test: T0)\n' > "$T/w/changelog.d/fix-b.md"; G add -A; G commit -q -m "fix: b"
G checkout -q train/next; G merge -q --no-ff -m "Merge pull request #2 from o/fix-b" fix-b
base="$(G rev-parse HEAD)"
W() { PATH="$T/bin:$PATH" GH_LOG="$T/gh.log" R wagon 1.0.2; }
: > "$T/gh.log"
out="$(GH_RUN="" W)"; rc=$?
if [ $rc -ne 0 ] && [[ "$out" == *"no green full run"* ]] && [[ "$out" == *"gh workflow run CI --ref train/next"* ]] && [ "$(G rev-parse HEAD)" = "$base" ]; then
  ok "train/next without a green full run: refused, names the command that starts it, nothing committed"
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
if grep -q "run view 77" "$T/gh.log" && grep -q 'portability (windows-latest)' "$T/gh.log" && grep -q 'portability (macos-latest)' "$T/gh.log" && grep -q 'portability (ubuntu-latest)' "$T/gh.log"; then
  ok "the job count reads the three exact required check names of that run"
else bad "gh calls: $(cat "$T/gh.log")"; fi
fixture_end
