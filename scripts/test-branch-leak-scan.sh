#!/usr/bin/env bash
# Fixture for scripts/branch-leak-scan.py - a branch beyond main that carries a watched name is found, a clean one is not,
# a deleted branch drops out, a missing list is "not run" (2), never a silent 0.
# covers: branch-leak-scan
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/git-sandbox.sh"   # the host's git hooks must not decide the fixture's pushes (test-git-sandbox class guard)
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
pass=0; total=0
ok()  { echo "  OK   $1"; pass=$((pass+1)); total=$((total+1)); }
bad() { echo "  FAIL $1"; fail=1; total=$((total+1)); }
g() { git -c user.name=neutral -c user.email=n@example.invalid -c init.defaultBranch=main "$@"; }
g init -q --bare "$T/origin.git"
g clone -q "$T/origin.git" "$T/work" 2>/dev/null
echo a > "$T/work/a.txt"; g -C "$T/work" add a.txt; g -C "$T/work" commit -q -m base; g -C "$T/work" push -q origin main
g -C "$T/work" checkout -q -b clean; echo b > "$T/work/b.txt"; g -C "$T/work" add b.txt; g -C "$T/work" commit -q -m clean; g -C "$T/work" push -q origin clean
g -C "$T/work" checkout -q main; g -C "$T/work" checkout -q -b leaky; echo c > "$T/work/c.txt"; g -C "$T/work" add c.txt
git -C "$T/work" -c user.name=Zorbanek -c user.email=z@example.invalid commit -q -m leak; g -C "$T/work" push -q origin leaky
g clone -q "$T/origin.git" "$T/scan" 2>/dev/null
run() { env -u LEAK_NAMES_JSON LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$HERE/branch-leak-scan.py" --clone "$(native "$T/scan")" "$@" 2>&1; }
OUT="$(run)"; rc=$?
[ "$rc" = 1 ] && ok "a branch with a watched author name: exit 1" || bad "exit $rc, wanted 1: $OUT"
case "$OUT" in *'origin/leaky carries a watched name'*) ok "the leaking branch is named";; *) bad "leaking branch not named: $OUT";; esac
case "$OUT" in *'origin/clean carries'*) bad "the clean branch was named";; *) ok "the clean branch is not named";; esac
git -C "$T/origin.git" update-ref -d refs/heads/leaky
OUT="$(run)"; rc=$?
[ "$rc" = 0 ] && ok "after the branch is deleted on the remote: exit 0 (fetch prunes it)" || bad "after delete exit $rc: $OUT"
# every class leak-scan reports counts, and one branch's verdict never depends on another branch: a private author
# e-mail with no watched name anywhere is a finding of its own (built in two parts so the tree scan does not see it)
PRIV="kim.sample@$(printf 'mail').$(printf 'net')"
g -C "$T/work" checkout -q main; g -C "$T/work" checkout -q -b mailonly; echo d > "$T/work/d.txt"; g -C "$T/work" add d.txt
git -C "$T/work" -c user.name=neutral -c user.email="$PRIV" commit -q -m mail; g -C "$T/work" push -q origin mailonly
OUT="$(run)"; rc=$?
[ "$rc" = 1 ] && ok "a branch with only a private author e-mail, the only leaky one: exit 1" || bad "e-mail-only exit $rc, wanted 1: $OUT"
case "$OUT" in *'origin/mailonly carries a private e-mail address'*) ok "the e-mail branch is named by its kind";; *) bad "e-mail branch not named by its kind: $OUT";; esac
case "$OUT" in *'origin/clean carries'*) bad "the clean branch was named next to the e-mail branch";; *) ok "the clean branch stays unnamed next to the e-mail branch";; esac
g -C "$T/work" push -q origin leaky
OUT="$(run)"; rc=$?
case "$OUT" in *'origin/mailonly carries a watched name'*) bad "the e-mail branch is mislabelled once a name branch exists: $OUT";; *'origin/mailonly carries a private e-mail address'*) ok "with a name branch beside it the e-mail branch keeps its own label";; *) bad "e-mail branch missing next to a name branch: $OUT";; esac
g -C "$T/work" push -q --delete origin leaky mailonly
# round-2 review of the 2026-12-06 train: commit metadata that is no UTF-8 raised a traceback with exit 1 ("a leak")
g -C "$T/work" checkout -q main; g -C "$T/work" checkout -q -b latin; echo e > "$T/work/e.txt"; g -C "$T/work" add e.txt
# an encoding header git cannot convert from makes `git log` print the raw bytes (measured: a plain Latin-1 message is re-encoded)
g -C "$T/work" -c i18n.commitEncoding=bogus-enc commit -q -m "$(printf 'caf\351 clean')" -- e.txt 2>/dev/null; g -C "$T/work" push -q origin latin
OUT="$(run)"; rc=$?
[ "$rc" = 0 ] && ok "a clean branch whose message is no UTF-8: exit 0, no traceback" || bad "non-UTF-8 message gave exit $rc: ${OUT:0:300}"
g -C "$T/work" push -q --delete origin latin
OUT="$(env -u LEAK_NAMES_JSON "$PY" "$HERE/branch-leak-scan.py" --clone "$(native "$T/scan")" --names "$(native "$T/none.json")" 2>&1)"; rc=$?
[ "$rc" = 2 ] && ok "no watch list: not run (2), never a silent 0" || bad "no list gave exit $rc"
echo "RESULT $pass/$total"   # the count CI compares with main (scripts/fixture-counts.json)
[ "$fail" = 0 ] && echo "branch-leak-scan: all cases pass" || { echo "branch-leak-scan: FAILURES"; exit 1; }
