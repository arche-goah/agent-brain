#!/usr/bin/env bash
# covers: review-cover
# Fixture for helpers/review-cover.cjs: a head is covered by a positive review at a commit of the same tree, or by a
# chain full review + delta reviews "A..B"; a later negative review of the head uncovers it. Real git trees, no network.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/helpers/review-cover.cjs"
[ -f "$H" ] || { echo "  FAIL helpers/review-cover.cjs missing"; exit 1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
G="$T/repo"; git init -q "$G"
gc() { git -C "$G" -c user.name=f -c user.email=f@x -c commit.gpgsign=false "$@"; }
printf 'a\n' > "$G/f"; gc add f; gc commit -q -m h0; H0=$(git -C "$G" rev-parse HEAD)
gc commit -q --allow-empty -m "rebuild, same tree"; R0=$(git -C "$G" rev-parse HEAD)
printf 'b\n' > "$G/f"; gc commit -q -am h1; H1=$(git -C "$G" rev-parse HEAD)
printf 'c\n' > "$G/f"; gc commit -q -am h2; H2=$(git -C "$G" rev-parse HEAD)
# run <head> <json reviews> -> rc
run() { printf '%s' "$2" | node "$(native "$H")" --dir "$(native "$G")" --head "$1" >/dev/null 2>&1; echo $?; }
rv() { printf '{"ok":%s,"text":"%s"}' "$1" "$2"; }

[ "$(run "$H0" "[$(rv true "OK at ${H0:0:7}")]")" = 0 ] && ok "a positive review at the head covers it" || bad "review at head"
[ "$(run "$R0" "[$(rv true "OK at ${H0:0:7}")]")" = 0 ] && ok "a rebuild with the same tree is covered by the review of the old commit" || bad "same tree"
[ "$(run "$H1" "[$(rv true "OK at ${H0:0:7}")]")" = 1 ] && ok "control: a new tree is not covered by the old review" || bad "new tree control"
[ "$(run "$H2" "[$(rv true "OK at ${H0:0:7}"),$(rv true "Delta ${H0:0:7}..${H1:0:7} OK"),$(rv true "Delta ${H1:0:7}..${H2:0:7} OK")]")" = 0 ] \
  && ok "a chain full + two deltas reaches the head" || bad "chain"
[ "$(run "$H2" "[$(rv true "OK at ${H0:0:7}"),$(rv true "Delta ${H1:0:7}..${H2:0:7} OK")]")" = 1 ] \
  && ok "control: a delta whose start is not covered does not reach the head" || bad "broken chain"
[ "$(run "$H2" "[$(rv true "OK at ${H0:0:7}"),$(rv true "Delta ${H0:0:7}..${H1:0:7} OK"),$(rv true "Delta ${H1:0:7}..${H2:0:7} OK"),$(rv false "not OK at ${H2:0:7}: the late fix drops a case")]")" = 1 ] \
  && ok "a later negative review of the head uncovers it" || bad "later negative"
[ "$(run "$H0" "[$(rv false "not OK at ${H0:0:7}"),$(rv true "OK at ${H0:0:7} after the answer")]")" = 0 ] \
  && ok "a positive review after a negative one covers it again" || bad "positive after negative"
[ "$(run "$R0" "[$(rv true "OK at ${H0:0:7}"),$(rv false "changes requested at ${R0:0:7}")]")" = 1 ] \
  && ok "a negative review of a same-tree commit counts for the head too" || bad "negative same tree"
[ "$(run "0000000" "[$(rv true "OK at ${H0:0:7}")]")" = 2 ] && ok "an unreadable head is not covered (exit 2, the caller decides)" || bad "unreadable head"

[ "$fail" -eq 0 ] && echo "test-review-cover: all checks passed"
exit "$fail"
