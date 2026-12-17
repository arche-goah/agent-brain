#!/usr/bin/env bash
# covers: train-members
# Fixture for helpers/train-members.cjs: the members of train/next come from git - a PR merge gives its second parent,
# a merge of main into train/next is skipped, any other commit (direct, squash) fails the read; a shallow clone still
# finds the second parent.
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, RESULT line (fixture-lib.sh)
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
G() { git -C "$T/w" -c user.name=t -c user.email=t@example.invalid "$@"; }
# the temp repo path reaches node natively (docs/os-traps.md OS-3): Git Bash /tmp does not resolve for node on Windows
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
M() { local d="$1"; shift; node "$(native "$SRC/helpers/train-members.cjs")" "$(native "$d")" "$@"; }
git init -q -b main "$T/w"
printf 'a\n' > "$T/w/a"; G add a; G commit -q -m init
G checkout -q -b train/next
G checkout -q -b feat/x; printf 'x\n' > "$T/w/x"; G add x; G commit -q -m "feat: x"
x="$(G rev-parse HEAD)"
G checkout -q train/next; G merge -q --no-ff -m "Merge pull request #7 from o/feat/x" feat/x
G checkout -q main; printf 'm\n' > "$T/w/m"; G add m; G commit -q -m "fix on main"
G checkout -q train/next; G merge -q --no-ff -m "Merge branch 'main' into train/next" main
clean="$(G rev-parse HEAD)"

out="$(M "$T/w" main "$clean" 2>"$T/err")"; rc=$?
[ $rc -eq 0 ] && ok "only PR merges and a main merge: exit 0" || bad "clean rc=$rc: $(cat "$T/err")"
[ "$out" = "- #7 feat/x $x" ] && ok "a PR merge is a member at its second parent; the main merge is skipped" || bad "clean out: $out"
printf '%s\n' "$out" | grep -aEq '^- #[0-9]+ [^ ]+ [0-9a-f]{40}$' && ok "lines carry the manifest form the gates read" || bad "form: $out"

printf 'd\n' > "$T/w/d"; G add d; G commit -q -m "fix: direct on train/next"
out="$(M "$T/w" main train/next 2>"$T/err")"; rc=$?
[ $rc -eq 1 ] && ok "a direct commit fails the read (exit 1)" || bad "direct rc=$rc"
grep -q "without a PR merge.*direct on train/next" "$T/err" && ok "the direct commit is named" || bad "direct err: $(cat "$T/err")"

# the wagon is the state release.sh writes (content reviews of #1010): plugin.json version X.Y.Z, the beta ref vX.Y.Z,
# no other ref moved, changelog.d only deleted, under the subject "chore: release X.Y.Z" - only that is read past
mkdir -p "$T/w/.claude-plugin" "$T/w/changelog.d"
mp() { printf '{\n  "plugins": [\n    {\n      "name": "brain-core",\n      "source": {\n        "ref": "%s"\n      }\n    },\n    {\n      "name": "brain-core-next",\n      "source": {\n        "ref": "%s"\n      }\n    }\n  ]\n}\n' "$1" "$2" > "$T/w/.claude-plugin/marketplace.json"; }
pv() { printf '{\n  "name": "brain-core",\n  "version": "%s"\n}\n' "$1" > "$T/w/.claude-plugin/plugin.json"; }
G reset -q --hard "$clean"
mp v1.0.0 v1.0.0; pv 1.0.0; printf -- '- a\n' > "$T/w/changelog.d/a.md"; printf -- '- b\n' > "$T/w/changelog.d/b.md"; G add -A; G commit -q -m "Merge pull request #8 from o/pin"; pinbase="$(G rev-parse HEAD)"
wagon() { mp v1.0.0 v1.0.1; pv 1.0.1; G rm -q changelog.d/a.md; printf '# Changelog\n\n## 1.0.1\n\n- a\n' > "$T/w/CHANGELOG.md"; G add -A; G commit -q -m "chore: release 1.0.1"; }
wagon
out="$(M "$T/w" "$pinbase" train/next 2>"$T/err")"; rc=$?
[ $rc -eq 0 ] && [ -z "$out" ] && ok "the wagon (version, beta pin, fragments folded) is skipped" || bad "wagon rc=$rc out=$out: $(cat "$T/err")"
printf -- '- c\n' > "$T/w/changelog.d/c.md"; G add -A; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a fragment ADDED under the wagon subject fails" || bad "added fragment under the wagon subject passed"
G reset -q --hard "$pinbase"; wagon; G rm -q changelog.d/b.md; printf '# Changelog\n\n## 1.0.1\n\n- a\n- b\n' > "$T/w/CHANGELOG.md"; G add -A; G commit -q -m "chore: release 1.0.1"
out="$(M "$T/w" "$pinbase" train/next 2>"$T/err")"; rc=$?
[ $rc -eq 0 ] && ok "a second wagon on the wagon state (folds a fragment) is skipped" || bad "second wagon rc=$rc: $(cat "$T/err")"
G reset -q --hard "$pinbase"; wagon; printf '# Changelog\n\n## 1.0.1\n\n- a\n- hand\n' > "$T/w/CHANGELOG.md"; G add -A; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a hand CHANGELOG edit on the wagon state, under the wagon subject, fails (no fragment folded)" || bad "hand edit after the wagon passed"
G reset -q --hard "$pinbase"
printf 'z\n' > "$T/w/z"; G add z; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "negative control: a release-named commit with content still fails" || bad "content commit named like a release passed"
G reset -q --hard "$pinbase"
printf '# Changelog\n\n- tweak\n' > "$T/w/CHANGELOG.md"; G add CHANGELOG.md; G commit -q -m "docs: tweak"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a hand changelog edit under another subject fails" || bad "hand changelog edit passed"
G reset -q --hard "$pinbase"
printf '# Changelog\n\n- tweak\n' > "$T/w/CHANGELOG.md"; G add CHANGELOG.md; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a CHANGELOG-only edit under the wagon subject fails (no version, no pin)" || bad "changelog-only wagon subject passed"
G reset -q --hard "$pinbase"
mp v1.0.1 v1.0.1; pv 1.0.1; G add -A; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a wagon that also moves the STABLE pin fails" || bad "stable pin move passed"
G reset -q --hard "$pinbase"
mp v1.0.0 v9.9.9; pv 1.0.1; G add -A; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a wagon moving the beta pin to another version fails" || bad "beta pin to a foreign version passed"
G reset -q --hard "$pinbase"
mp v1.0.0 v1.0.1; pv 7.7.7; G add -A; G commit -q -m "chore: release 1.0.1"
M "$T/w" "$pinbase" train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a version that does not match the subject fails" || bad "foreign version passed"
G reset -q --hard "$clean"
printf 'y\n' > "$T/w/y"; G add y; G commit -q -m "fix: rides along (#101)"
M "$T/w" main train/next >/dev/null 2>&1; [ $? -eq 1 ] && ok "a squash subject naming a PR is no member (exit 1)" || bad "squash passed"

git clone -q --depth 3 --branch train/next "file://$T/w" "$T/s" 2>/dev/null
out="$(M "$T/s" HEAD~1 HEAD 2>/dev/null)"; rc=$?
[ $rc -eq 1 ] && ok "shallow clone: the squash commit still fails" || bad "shallow rc=$rc: $out"
M "$T/w" main nosuchref >/dev/null 2>&1; [ $? -eq 1 ] && ok "an unknown ref fails (1), no empty list" || bad "unknown ref did not fail"
node "$(native "$SRC/helpers/train-members.cjs")" >/dev/null 2>&1; [ $? -eq 2 ] && ok "usage (2)" || bad "usage rc"
fixture_end
