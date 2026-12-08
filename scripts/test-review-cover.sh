#!/usr/bin/env bash
# covers: review-cover
# Fixture for helpers/review-cover.cjs: a head is covered by a positive review at a commit of the same tree, or by a
# chain full review + delta reviews "A..B"; a later negative review of the head uncovers it. Real git trees, no network.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject H helpers/review-cover.cjs
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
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
# Windows review of PR 876: stdin that is no JSON is not "head unreadable" - its own exit code
cj=$(printf 'not json' | node "$(native "$H")" --dir "$(native "$G")" --head "$H0" >/dev/null 2>&1; echo $?)
[ "$cj" = 3 ] && ok "stdin that is no JSON exits 3, apart from an unreadable head (2)" || bad "bad JSON exit: $cj"

# The sha filter lives in review-cover.cjs, so the --b64 reader (release-preflight) reads a review as the gate does
# (Windows review of PR 876, Gaps 2): a sha only in a "not read" sentence, inside a code fence or in a `>` quote signs
# nothing; the control: the sha the review does sign still covers.
NL=$'\n'; FENCE='```'
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
runb() { node "$(native "$H")" --dir "$(native "$G")" --head "$1" --b64 "$(b64 "$2")" >/dev/null 2>&1; echo $?; }
NOTREAD="Windows OK at ${H0:0:7}.${NL}Not read: the rebuilt head ${H1:0:7}."
[ "$(runb "$H1" "$NOTREAD")" = 1 ] && ok "--b64: a sha only in a 'Not read:' sentence does not cover" || bad "--b64 not-read sentence covers"
[ "$(runb "$H0" "$NOTREAD")" = 0 ] && ok "--b64 control: the sha the same review signs covers" || bad "--b64 signed sha control"
INFENCE="Windows OK at ${H0:0:7}.${NL}${FENCE}${NL}git log ${H1:0:7}${NL}${FENCE}"
[ "$(runb "$H1" "$INFENCE")" = 1 ] && ok "--b64: a sha only inside a code fence does not cover" || bad "--b64 fenced sha covers"
[ "$(runb "$H1" "Windows OK at ${H0:0:7}.${NL}> earlier: OK at ${H1:0:7}")" = 1 ] && ok "--b64: a sha only in a quote does not cover" || bad "--b64 quoted sha covers"
JS=$(node -e 'process.stdout.write(JSON.stringify([{ ok: true, text: process.argv[1] }]))' "$INFENCE")
[ "$(run "$H1" "$JS")" = 1 ] && ok "stdin: the same filter (a fenced sha does not cover)" || bad "stdin fenced sha covers"

fixture_end
