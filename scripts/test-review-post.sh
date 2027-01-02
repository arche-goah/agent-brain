#!/usr/bin/env bash
# covers: review-post review-block
# test-review-post.sh — the one writer of a review comment refuses every incomplete form at write time, each with its
# fix, and what it writes reads back through the block reader as the same fields. No network: the head, the author's
# key and the instance come from the writer's seams.
#
# WHY (operator order 2026-12-11): a review that was complete in content was held because its comment was not in the
# exact form the readers read. The writer checks the form once, with the gate's own rules, and refuses before posting.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
need_subject WRITER scripts/review-post.py
need_subject RB helpers/review-block.cjs
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # Windows: python3 can be the Store stub (OS-17)
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H=0123456789abcdef0123456789abcdef01234567
OWN="$(node -e 'console.log(require(process.argv[1]).keyFor("win"))' "$(native "$ROOT/helpers/instance-key-gate.cjs")")"
printf 'Read the diff at the head; ran the gate fixtures, all passed.\n' > "$T/details.md"
DET="$(native "$T/details.md")"
FIT="the one writer replaces three prose readers' wording"
DESIGN="fields checked at write time, one reader shared by three gates"
COST="one node call per post, nothing at session start"
GAPS="fed two blocks, an author block and an old head: all unread"
printf '{"state": "OPEN", "comments": []}\n' > "$T/thread.json"; export REVIEW_POST_THREAD; REVIEW_POST_THREAD="$(native "$T/thread.json")"   # no network: an empty thread
# w [extra env as VAR=value ...] -- <writer args>: runs the writer dry; prints its stdout and stderr, rc in $T/rc
# (--head $H comes first, so a case that gives its own --head wins: argparse keeps the last one)
w() {
  local env=()   # bash 3.2 (macOS) with set -u: an empty array is expanded through ${env[@]+...}
  while [ "$1" != -- ]; do env+=("$1"); shift; done; shift
  env SHARED_MEMORY_SELF=win REVIEW_POST_DRY=1 REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa ${env[@]+"${env[@]}"} \
    "$PY" "$(native "$WRITER")" o/r 5 --head $H "$@" 2>&1; echo $? > "$T/rc"
}
refuses() { # $1 label, $2 expected text in the refusal, then w's arguments
  local label="$1" want="$2" out; shift 2
  out=$(w "$@")
  if [ "$(cat "$T/rc")" = 2 ] && case "$out" in *"$want"*) true;; *) false;; esac; then ok "refuses $label, naming the fix"
  else bad "$label: rc=$(cat "$T/rc") ${out:0:300}"; fi
}
C=(--kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET")

# --- a full content review: written, and it reads back as asked
out=$(w -- "${C[@]}")
[ "$(cat "$T/rc")" = 0 ] && ok "a complete content review is written" || bad "complete review refused: ${out:0:300}"
back=$(printf '%s' "$out" | node "$(native "$RB")" parse)
case "$back" in *'"kind":"content"'*'"verdict":"approve"'*"\"head\":\"$H\""*'"model":"claude-opus-5-5"'*'"os":null'*'"findings":0'*'"members":null'*"\"key\":\"$OWN\""*) ok "its block parses back to the same fields";; *) bad "parse back: $back";; esac
last=$(printf '%s' "$out" | tail -2 | head -1)
case "$last" in '<!-- review: '*) ok "the block is the last thing before the instance-key line";; *) bad "block place: $last";; esac
lab=$(printf '%s' "$out" | node "$(native "$RB")" labels content)
[ "$lab" = "[]" ] && ok "its four lines count for the gate's own reader" || bad "labels: $lab"
case "$(printf '%s' "$out" | grep -ac '^Verdict: approve at '"$H")" in 1) ok "the prose verdict line names the full head (old readers)";; *) bad "no prose verdict line";; esac

# --- each missing or thin field is refused with its fix
refuses "a missing Fit line" "--fit is missing" -- --kind content --verdict approve --model claude-opus-5-5 --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET"
refuses "a Cost line under 25 characters" "--cost is too short" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "cheap" --gaps "$GAPS" --details-file "$DET"
refuses "an empty word as an answer" "--gaps is an empty word" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "ok" --details-file "$DET"
refuses "the same answer under two labels" "the same answer as another label" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$FIT" --cost "$COST" --gaps "$GAPS" --details-file "$DET"
out=$(w -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "None at run time." --gaps "$GAPS" --details-file "$DET")
[ "$(cat "$T/rc")" = 0 ] && ok "a no with its reason answers Cost (the gate's rule, not a second copy)" || bad "reasoned no refused: ${out:0:200}"
refuses "a model of no known family" "names no family of pr-risk.json tiers" -- --kind content --verdict approve --model gpt-9 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET"
refuses "a finding without a builder" "has no builder" -- "${C[@]}" --finding "" blocking "the reader misses the CRLF form"
refuses "a finding neither blocking nor non-blocking" "write blocking or non-blocking" -- "${C[@]}" --finding "PR author" maybe "the reader misses the CRLF form"
refuses "an approve with a blocking finding" "approve with 1 blocking finding" -- "${C[@]}" --finding "PR author" blocking "the reader misses the CRLF form"
refuses "a member line with a reason under 10 characters" "under 10 characters" -- --kind release --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --member 7 approve "ok" --details-file "$DET"
refuses "a release review without member lines" "needs one --member" -- --kind release --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET"
refuses "a verdict without a full head" "no full head sha" -- "${C[@]}" --head abc1234
refuses "a --head that is no sha" "is no sha" -- "${C[@]}" --head HEAD
refuses "a post without an instance key" "no instance key" SHARED_MEMORY_SELF= -- "${C[@]}"
DP=(--kind deep --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET")
out=$(w REVIEW_POST_AUTHOR_KEY=$OWN -- "${DP[@]}")
[ "$(cat "$T/rc")" = 0 ] && case "$(printf '%s' "$out" | node "$(native "$RB")" parse)" in *'"kind":"deep"'*) true;; *) false;; esac \
  && ok "the deep read of the poster's own PR is written and reads back" || bad "own deep read: ${out:0:300}"
refuses "a deep read of another side's PR" "the building side's" -- "${DP[@]}"
mkdir -p "$T/reg"; OWN2="$(node -e 'console.log(require(process.argv[1]).keyFor("mac"))' "$(native "$ROOT/helpers/instance-key-gate.cjs")")"
printf '{"people": {"a": {"github": "a-gh", "devices": {"win": {"os": "windows"}, "mac": {"os": "macos"}}}}}\n' > "$T/reg/parties.json"
w SHARED_MEMORY_REPO="$(native "$T/reg")" REVIEW_POST_AUTHOR_KEY=$OWN2 -- "${DP[@]}" > "$T/two.txt"
[ "$(cat "$T/rc")" = 0 ] && ok "a deep read from the second device of the same party is written" || bad "second device: $(head -c 300 "$T/two.txt")"
refuses "a deep read without its content lines" "--gaps is missing" REVIEW_POST_AUTHOR_KEY=$OWN -- "${DP[@]}" --gaps ""
refuses "a content review of the poster's own PR" "your own instance key" REVIEW_POST_AUTHOR_KEY=$OWN -- "${C[@]}"
refuses "an OS-only post on another instance's PR" "--kind content+os" -- --kind os --os Windows --verdict approve --model claude-opus-5-5 --details-file "$DET"
refuses "an OS kind without --os" "needs --os" -- --kind content+os --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$DET"
printf 'Read it.\nFit: a second Fit line in the details\n' > "$T/d-label.md"
refuses "details that carry their own Fit line" "own \`Fit:\` line" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$(native "$T/d-label.md")"
printf 'Read it.\n<!-- review: kind=content -->\n' > "$T/d-mark.md"
refuses "details that carry a review marker" "review, os-review or instance-key marker" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$(native "$T/d-mark.md")"
printf 'Read it.\n**Finding (builder: PR author) - x is missing**\n' > "$T/d-find.md"
refuses "details that carry a finding line" "give each as --finding" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$(native "$T/d-find.md")"
refuses "an empty details file" "missing or empty" -- --kind content --verdict approve --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --details-file "$(native "$T/none.md")"

# --- the other kinds read back as written
out=$(w -- --kind release --verdict changes-requested --model claude-opus-5-5 --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" \
  --member 7 approve "the late fix keeps reader and writer in one place" --member 8 changes-requested "the fixture misses the PowerShell form" \
  --finding "the Windows instance" blocking "the PowerShell form of #8 is not covered" --details-file "$DET")
back=$(printf '%s' "$out" | node "$(native "$RB")" parse)
case "$back" in *'"kind":"release"'*'"verdict":"changes-requested"'*'"findings":1'*'"members":{"7":"a","8":"c"}'*) ok "a release review reads back with its members and its finding";; *) bad "release parse back: $back ${out:0:200}";; esac
case "$out" in *"**Finding (builder: the Windows instance) - the PowerShell form"*"- #8: changes-requested - the fixture misses the PowerShell form"*) ok "  ... and carries the member and finding lines old readers read";; *) bad "  ... lines: ${out:0:300}";; esac
out=$(w REVIEW_POST_AUTHOR_KEY=$OWN -- --kind os --os macOS --verdict approve --model claude-opus-5-5 --details-file "$DET")
back=$(printf '%s' "$out" | node "$(native "$RB")" parse)
case "$back" in *'"kind":"os"'*'"os":"macOS"'*) ok "an own OS check reads back as kind os";; *) bad "os parse back: $back ${out:0:200}";; esac
key=$(printf '%s' "$out" | node "$(native "$ROOT/helpers/os-review.cjs")" macOS --head "${H:0:7}")
[ "$key" = "$OWN" ] && ok "  ... and the os-review form in it is the author's own macOS OK, as post-os-ok.sh writes it" || bad "  ... os-review read: '$key'"

# --- not dry: the body goes to a file next to the details, the post line is printed, the script never posts
rm -f "$T/details.review.md"
out=$(env SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" 2>&1); rc=$?
[ "$rc" = 0 ] && [ -s "$T/details.review.md" ] && ok "writes the body next to the details" || bad "no body file rc=$rc ${out:0:200}"
case "$out" in *"gh pr comment 5 -R o/r --body-file "*"details.review.md"*) ok "prints the post line";; *) bad "post line: $out";; esac
crlf=$(od -c "$T/details.review.md" | grep -ac '\\r')
[ "$crlf" = 0 ] && ok "the body is written with LF only (Windows: no CRLF)" || bad "CR in the body"
# --- the thread is read first (2027-01-01: two sessions of one device posted two verdicts at one head under one key)
U="https://github.com/o/r/pull/5#issuecomment-1"
thread() { # $1 file, $2 state, $3 body, $4 viewerDidAuthor, $5 minutes ago
  node -e 'const [f,s,b,v,m]=process.argv.slice(1);require("fs").writeFileSync(f,JSON.stringify({state:s,comments:[{body:b,viewerDidAuthor:v==="true",createdAt:new Date(Date.now()-m*60000).toISOString(),url:"'"$U"'"}]}))' "$(native "$T/$1")" "$2" "$3" "$4" "$5"; native "$T/$1"; }
lw() { env SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$@" 2>&1; echo $? > "$T/rc"; }
live() { local th="$1"; shift; rm -f "$T/details.review.md"; lw REVIEW_POST_THREAD="$th" "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" "$@"; }
EARLIER=$(cat "$T/details.review.md"); BLK=$(thread own.json OPEN "$EARLIER" true 5)
out=$(live "$BLK")
[ "$(cat "$T/rc")" = 2 ] && [ ! -e "$T/details.review.md" ] && case "$out" in *"reviewed 0123456 already (approve"*"--replaces $U"*) true;; *) false;; esac && ok "an own review at this head refuses a second verdict and is named" || bad "second verdict: rc=$(cat "$T/rc") ${out:0:300}"
out=$(live "$BLK" --replaces "$U"); [ "$(cat "$T/rc")" = 0 ] && ok "  ... --replaces <its url> writes it on purpose" || bad "  ... --replaces: ${out:0:300}"
out=$(live "$BLK" --replaces "$U"0); [ "$(cat "$T/rc")" = 2 ] && ok "  ... another url does not" || bad "  ... a wrong url passed"
out=$(live "$REVIEW_POST_THREAD" --replaces "$U"); case "$out" in *"no such review"*) ok "  ... and --replaces without an own review is refused";; *) bad "  ... replaces nothing: ${out:0:200}";; esac
out=$(live "$(thread foreign.json OPEN "$EARLIER" false 5)"); [ "$(cat "$T/rc")" = 0 ] && ok "the own key pasted by another account holds nothing" || bad "foreign account: ${out:0:300}"
out=$(live "$(thread old.json OPEN "${EARLIER//$H/fedcba9876543210fedcba9876543210fedcba98}" true 5)"); [ "$(cat "$T/rc")" = 0 ] && ok "an own review at an older head holds nothing (the second look)" || bad "older head: ${out:0:300}"
out=$(live "$(thread os.json OPEN "${EARLIER//kind=content /kind=os }" true 5)"); [ "$(cat "$T/rc")" = 0 ] && ok "an own review of another kind holds nothing" || bad "other kind: ${out:0:300}"
out=$(live "$(thread merged.json MERGED "a word" true 5)"); [ "$(cat "$T/rc")" = 0 ] && case "$out" in *"is merged already"*) true;; *) false;; esac && ok "a merged PR is said and the rolling review is written" || bad "merged: ${out:0:300}"
out=$(live "$(native "$T/none.json")"); [ "$(cat "$T/rc")" = 0 ] && case "$out" in *"thread of o/r#5 is unreadable"*) true;; *) false;; esac && ok "an unreadable thread is said and holds nothing" || bad "unreadable thread: ${out:0:300}"
cl() { lw REVIEW_POST_THREAD="$1" CLAUDE_CODE_SESSION_ID="$2" "$PY" "$(native "$WRITER")" o/r 5 --head $H --claim; }
out=$(cl "$REVIEW_POST_THREAD" aaaa1111-x); f=$(printf '%s' "$out" | sed -n 's/.*--body-file //p' | tr -d '\r'); CLB=$(cat "$f" 2>/dev/null)
duty=$(node -e 'const{claims}=require(process.argv[1]);process.stdout.write(String(claims({comments:[{body:process.argv[2],createdAt:"2027-01-01T00:00:00Z"}]},new Set([process.argv[3]]),process.argv[4]).length===1))' "$(native "$ROOT/scripts/review-duty.cjs")" "$CLB" "$OWN" "$H")
[ "$(cat "$T/rc")" = 0 ] && [ "$duty" = true ] && ok "--claim writes a claim in the form review-duty reads" || bad "claim: $duty ${out:0:300}"
[ -n "$f" ] && rm -rf "$(dirname "$f")"
CLT=$(thread claim.json OPEN "$CLB" true 5)
out=$(cl "$CLT" bbbb2222-x); [ "$(cat "$T/rc")" = 2 ] && case "$out" in *"another session of this instance reads 0123456"*) true;; *) false;; esac && ok "  ... another session's claim is refused and named" || bad "  ... second claim: ${out:0:300}"
out=$(cl "$CLT" aaaa1111-x); [ "$(cat "$T/rc")" = 0 ] && ok "  ... the same session's own claim holds nothing" || bad "  ... own claim: ${out:0:300}"
out=$(cl "$(thread stale.json OPEN "$CLB" true 200)" bbbb2222-x); [ "$(cat "$T/rc")" = 0 ] && ok "  ... nor does a claim older than two hours" || bad "  ... stale claim: ${out:0:300}"
out=$(lw REVIEW_POST_LIVE_HEAD=fedcba9876543210fedcba9876543210fedcba98 CLAUDE_CODE_SESSION_ID=cccc3333-x "$PY" "$(native "$WRITER")" o/r 5 --head $H --claim); [ "$(cat "$T/rc")" = 2 ] && case "$out" in *"is not the head of"*) true;; *) false;; esac && ok "  ... nor is a head claimed that has moved" || bad "  ... moved head claimed: ${out:0:300}"
out=$(cl "$BLK" bbbb2222-x); [ "$(cat "$T/rc")" = 2 ] && case "$out" in *"has reviewed 0123456 already"*) true;; *) false;; esac && ok "  ... a head this instance has reviewed is not claimed again" || bad "  ... reviewed head: ${out:0:300}"
# --- the head is the one the reviewer READ (2026-12-22: 3 of 72 reviews named a head nobody had read - the writer took
# the PR's head of the moment, and a merge of the base had landed between the read and the post)
NEW=fedcba9876543210fedcba9876543210fedcba98
rm -f "$T/details.review.md"
out=$(env SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$NEW REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" 2>&1); rc=$?
[ "$rc" = 2 ] && [ ! -e "$T/details.review.md" ] && case "$out" in *"is not the head of"*) true;; *) false;; esac && ok "a PR that moved after it was read is refused, nothing written" || bad "moved PR: rc=$rc ${out:0:200}"
case "$out" in *"compare/$H...$NEW"*"compare/$NEW...$H"*) ok "  ... and the refusal names the command that shows what came in, and the one for a branch moved back";; *) bad "  ... no delta commands: ${out:0:400}";; esac
out=$(env SHARED_MEMORY_SELF=win REVIEW_POST_HEAD=$H REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 "${C[@]}" 2>&1); rc=$?
[ "$rc" = 2 ] && [ ! -e "$T/details.review.md" ] && case "$out" in *"--head"*"is no sha"*) true;; *) false;; esac && ok "without --head nothing is written: the PR's head of the moment is never taken" || bad "no --head: rc=$rc ${out:0:200}"
case "$out" in *headRefOid*|*"gh pr view"*) bad "the refusal hands out a command for the PR's head of the moment: ${out:0:300}";; *) ok "  ... and the refusal gives no command whose answer could be pasted as the head";; esac
out=$(env SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --kind content --verdict approve --model gpt-9 --details-file "$DET" 2>&1)
case "$out" in *"names no family"*"is no sha"*|*"is no sha"*"names no family"*) ok "a missing --head is named together with the other errors, not after them";; *) bad "missing head with another error: ${out:0:300}";; esac
# gh gives no answer: the head is unreadable. Never the pull ref instead - it can stand a push behind the branch, and a
# correct --head would be refused as moved (review of #1212). PATH: a gh that fails, python, node, the base tools - no
# network (Windows starts no script named gh, so the real one must not be on PATH either).
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"; chmod +x "$T/bin/gh"
out=$(env PATH="$T/bin:$(dirname "$(command -v "$PY")"):$(dirname "$(command -v node)"):/usr/bin:/bin" SHARED_MEMORY_SELF=win REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" 2>&1); rc=$?
[ "$rc" = 2 ] && [ ! -e "$T/details.review.md" ] && case "$out" in *"is unreadable"*) true;; *) false;; esac && ok "gh without an answer: the head is unreadable, nothing written, the PR is not called moved" || bad "gh without an answer: rc=$rc ${out:0:300}"
out=$(env PATH="$T/bin:$(dirname "$(command -v "$PY")"):$(dirname "$(command -v node)"):/usr/bin:/bin" SHARED_MEMORY_SELF=win "$PY" "$(native "$WRITER")" o/r 5 --head $H --claim 2>&1); rc=$?
[ "$rc" = 0 ] && case "$out" in *"not checked whether it has moved"*) true;; *) false;; esac && ok "  ... a claim is written then, and says the head was not checked" || bad "  ... claim without a head: rc=$rc ${out:0:300}"
out=$(env SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head ${H:0:7} "${C[@]}" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(grep -ac "^Verdict: approve at $H\$" "$T/details.review.md")" = 1 ] && ok "a short --head that is the PR's head is written in full" || bad "short head: rc=$rc ${out:0:200}"
# --- --answers: a named request is resolved in the shared memory and its closing reply line is printed
mkdir -p "$T/sm/core"; printf -- '---\nmetadata:\n  von: other-mac\n  status: open\n---\nplease review\n' > "$T/sm/core/request-review-5.md"
out=$(env SHARED_MEMORY_REPO="$(native "$T/sm")" SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" --answers request-review-5 2>&1); rc=$?
case "$out" in *"/shared-memory-post.py\" reply --area core --to other-mac "*"--answers request-review-5 --status answered"*) [ "$rc" = 0 ] && ok "--answers prints the reply that closes the request, to its author in its area" || bad "answers rc=$rc";; *) bad "answers line: ${out:0:400}";; esac
out=$(env SHARED_MEMORY_REPO="$(native "$T/sm")" SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" 2>&1)
case "$out" in *"shared-memory-post.py"*) bad "a review without --answers prints a closing line";; *) ok "  ... and without --answers no closing line";; esac
# a quoted path in front is no call in PowerShell: plain where it can be, else the line says what to add (review of #1321)
for exe in "C:/py/python.exe" "C:/a b/python.exe"; do
  out=$(env SHARED_MEMORY_REPO="$(native "$T/sm")" SHARED_MEMORY_SELF=win REVIEW_POST_LIVE_HEAD=$H REVIEW_POST_AUTHOR_KEY=aaaaaaaaaa "$PY" -c "import sys, runpy; sys.executable = '$exe'; sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name='__main__')" "$(native "$WRITER")" o/r 5 --head $H "${C[@]}" --answers request-review-5 2>&1 | tr -d '\r')   # Python ends its lines with CRLF on Windows
  case "$exe" in *" "*) want="in PowerShell put \`& \` in front):
\"$exe\" \"";; *) want="leaves them open):
$exe \"";; esac
  case "$out" in *"$want"*) ok "the reply line runs in PowerShell: $exe";; *) bad "reply line for $exe: ${out:0:600}";; esac
done
refuses "--answers naming no request in the shared memory" "no such request" SHARED_MEMORY_REPO="$(native "$T/sm")" -- "${C[@]}" --answers request-nowhere
refuses "--answers with a glob character" "not a file stem" SHARED_MEMORY_REPO="$(native "$T/sm")" -- "${C[@]}" --answers 'request-*'
refuses "--answers with a path" "not a file stem" SHARED_MEMORY_REPO="$(native "$T/sm")" -- "${C[@]}" --answers ../core/request-review-5
printf -- '---\nmetadata:\n  status: open\n---\nno author\n' > "$T/sm/core/request-anon.md"
refuses "--answers naming a request without von:" "names no \`von:\`" SHARED_MEMORY_REPO="$(native "$T/sm")" -- "${C[@]}" --answers request-anon

# --- --texts-file: the texts come from a file, so none of them stands on the command line (2026-12-23, OS-27: Windows
# refused to start the writer over a finding that quoted the commands a gate had been probed with)
N=(--kind content --verdict changes-requested --model claude-opus-5-5 --details-file "$DET")
FINDS='"findings": [{"builder": "PR author", "blocking": true, "what": "the reader misses the CRLF form"}, {"builder": "the Windows instance", "blocking": false, "what": "a note on the wording"}]'
LABS="\"fit\": \"$FIT\", \"design\": \"$DESIGN\", \"cost\": \"$COST\", \"gaps\": \"$GAPS\""
# The JSON goes through a variable: bash 3.2 (stock macOS) expands the braces of "$(tx x "{a, b}")" into several words,
# and six cases here were red on every Mac (2026-12-23).
tx() { printf '%s\n' "$2" > "$T/$1.json"; native "$T/$1.json"; }   # tx <name> <json>: writes it, prints its native path
by_flags=$(w -- "${N[@]}" --fit "$FIT" --design "$DESIGN" --cost "$COST" --gaps "$GAPS" --finding "PR author" blocking "the reader misses the CRLF form" --finding "the Windows instance" non-blocking "a note on the wording")
printf '\357\273\277{%s, %s}\r\n' "$LABS" "$FINDS" > "$T/texts.json"   # as Windows PowerShell 5.1 writes it: byte order mark, CRLF
by_file=$(w -- "${N[@]}" --texts-file "$(native "$T/texts.json")")
[ "$(cat "$T/rc")" = 0 ] && [ -n "$by_file" ] && [ "$by_file" = "$by_flags" ] && ok "--texts-file writes the body the flags write, byte for byte" || bad "texts file: rc=$(cat "$T/rc") ${by_file:0:300}"
back=$(printf '%s' "$by_file" | node "$(native "$RB")" parse)
case "$back" in *'"verdict":"changes-requested"'*'"findings":1'*) ok "  ... and its one blocking finding of two is counted in the block";; *) bad "  ... texts file parse back: $back";; esac
J="{$LABS, \"members\": [{\"n\": 7, \"verdict\": \"approve\", \"reason\": \"the late fix keeps reader and writer in one place\"}]}"
out=$(w -- --kind release --verdict approve --model claude-opus-5-5 --details-file "$DET" --texts-file "$(tx members "$J")")
case "$(printf '%s' "$out" | node "$(native "$RB")" parse)" in *'"kind":"release"'*'"members":{"7":"a"}'*) ok "  ... and a release review takes its member lines from the file";; *) bad "  ... members from the file: ${out:0:300}";; esac
refuses "the file beside a text flag" "in ONE place" -- "${N[@]}" --texts-file "$(native "$T/texts.json")" --gaps "$GAPS"
refuses "an approve over a blocking finding that stands in the file" "approve with 1 blocking finding" -- --kind content --verdict approve --model claude-opus-5-5 --details-file "$DET" --texts-file "$(native "$T/texts.json")"
J="{$LABS, \"finding\": []}"
refuses "a misspelt key, which would drop every finding" "unknown key(s) finding" -- "${N[@]}" --texts-file "$(tx typo "$J")"
J="{$LABS, \"findings\": [{\"builder\": \"PR author\", \"what\": \"the reader misses the CRLF form\"}]}"
refuses "a finding without its blocking field" "findings entry 1 is not an object of exactly" -- "${N[@]}" --texts-file "$(tx noblock "$J")"
J="{$LABS, \"findings\": [{\"builder\": \"PR author\", \"blocking\": \"false\", \"what\": \"the reader misses the CRLF form\"}]}"
refuses "a blocking field that is a word, not true or false" "findings entry 1 is not an object of exactly" -- "${N[@]}" --texts-file "$(tx word "$J")"
J="{$LABS, \"findings\": \"none\"}"
refuses "findings that are no list" "findings entry 1 is not an object of exactly" -- "${N[@]}" --texts-file "$(tx nolist "$J")"
J="{\"fit\": \"$FIT\", \"design\": \"$DESIGN\", \"cost\": 0, \"gaps\": \"$GAPS\"}"
refuses "a label that is no text" "'cost' is not a text" -- "${N[@]}" --texts-file "$(tx num "$J")"
J="{$LABS,"
refuses "a texts file that is no JSON" "cannot be read as JSON" -- "${N[@]}" --texts-file "$(tx broken "$J")"
refuses "a texts file that is not there" "is missing or holds no JSON object" -- "${N[@]}" --texts-file "$(native "$T/nowhere.json")"

grep -anE '^[^#]*["'"'"']gh["'"'"'],\s*["'"'"']pr["'"'"'],\s*["'"'"']comment' "$WRITER" >/dev/null \
  && bad "the writer itself calls gh pr comment" || ok "the writer never posts (no gh pr comment call)"

fixture_end
