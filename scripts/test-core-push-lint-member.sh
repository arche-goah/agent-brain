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
fixture_end
