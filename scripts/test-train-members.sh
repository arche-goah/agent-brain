#!/usr/bin/env bash
# covers: train-members
# Fixture for helpers/train-members.cjs: the members of train/next come from git - a PR merge gives its second parent,
# a squash commit gives itself, any other commit is named as no member; a shallow clone still finds the second parent.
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
printf 'y\n' > "$T/w/y"; G add y; G commit -q -m "fix: y (#8)"
y="$(G rev-parse HEAD)"
printf 'v\n' > "$T/w/v"; G add v; G commit -q -m "chore: release 1.0.1"

out="$(M "$T/w" main train/next 2>"$T/err")"; rc=$?
[ $rc -eq 0 ] && ok "reader exits 0" || bad "reader rc=$rc"
[ "$(printf '%s\n' "$out" | sed -n 1p)" = "- #7 feat/x $x" ] && ok "a PR merge is a member at its second parent" || bad "merge line: $out"
[ "$(printf '%s\n' "$out" | sed -n 2p)" = "- #8 squash $y" ] && ok "a squash commit is a member at itself" || bad "squash line: $out"
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ] && ok "the release commit is no member" || bad "member count: $out"
grep -q "no member: .* chore: release 1.0.1" "$T/err" && ok "a commit that is no PR is named, never silent" || bad "stderr: $(cat "$T/err")"
printf '%s\n' "$out" | grep -aEq '^- #[0-9]+ [^ ]+ [0-9a-f]{40}$' && ok "lines carry the manifest form the gates read" || bad "form: $out"

git clone -q --depth 4 --branch train/next "file://$T/w" "$T/s" 2>/dev/null
out="$(M "$T/s" HEAD~3 HEAD 2>/dev/null)"
case "$out" in *"- #7 feat/x $x"*"- #8 squash $y"*) ok "shallow clone (merge grafted to one parent): both members read";; *) bad "shallow: $out";; esac
M "$T/w" main nosuchref >/dev/null 2>&1; [ $? -eq 1 ] && ok "an unknown ref fails (1), no empty list" || bad "unknown ref did not fail"
node "$(native "$SRC/helpers/train-members.cjs")" >/dev/null 2>&1; [ $? -eq 2 ] && ok "usage (2)" || bad "usage rc"
fixture_end
