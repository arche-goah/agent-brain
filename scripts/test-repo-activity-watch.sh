#!/usr/bin/env bash
# covers: repo-activity-watch.sh repo-activity-filter.py
# Fixture for the repo-activity watch with a fake `gh` on PATH — no network, no real repos.
#
# Must-report cases (each one a channel a real watch was once blind to): a comment on an
# already MERGED pull request, an inline review comment, a new PR, a merge of our PR by the
# other party, and a comment under the operator's OWN account (the other own machine).
# Negative controls prove the checks can fail: an author filter on the own login must make
# the own-account case disappear, a shared cursor between two watches must swallow the
# slower watch's event, and nothing may repeat in the second round.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$HERE/repo-activity-watch.sh"
fails=0; checks=0
ok()    { checks=$((checks + 1)); }
bad()   { checks=$((checks + 1)); fails=$((fails + 1)); echo "  FAIL $1 — $2"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1" "missing [$2] in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "unexpected [$2] in: $3" ;; *) ok ;; esac; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/data" "$T/clones"
# fake gh: answers from $FAKE_DIR/<repo>.<channel>.json, `[]` when the file is missing;
# FAKE_DOWN=1 makes every call fail (auth expired / network gone); FAKE_FAIL="<repo>.<channel> ..."
# fails only those calls, with gh's error on stderr. A REST call with a query string is answered
# like GitHub: `since` on the LAST UPDATE and inclusive, `sort`/`direction`, `per_page`/`page`
# (default order: ascending id = file order). The temp dir never reaches a native process as
# data: python reads the answer file on stdin, and the fake reaches gh-conditional.py only as a
# native path (GH_CONDITIONAL_GH below).
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_DOWN:-0}" = 1 ] && exit 1
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
query=""
if [ "$1" = api ] && [ "$2" = graphql ]; then
  repo=""; gn=100; gafter=""
  for a in "$@"; do case "$a" in name=*) repo="${a#name=}" ;; n=*) gn="${a#n=}" ;; after=*) gafter="${a#after=}" ;; esac; done
  [ -n "${FAKE_CALLS:-}" ] && echo "graphql $repo ${gafter:-first}" >> "$FAKE_CALLS"
  chan=reviews
  f="$FAKE_DIR/$repo.reviews.json"
  [ -f "$f" ] || f=""
elif [ "$1" = api ]; then
  [ "$2" = rate_limit ] && { echo "${FAKE_RATE:-{\}}"; exit 0; }
  # `gh api [-i] [-H "If-None-Match: <etag>"] <path>` (scripts/gh-conditional.py): with -i the answer carries its
  # status line and an ETag; a matching If-None-Match gets 304 and no body, as GitHub answers (wrapped at the end,
  # after the failure and paging cases, so a conditional request pages and fails like a plain one)
  inm=""; head=0; shift
  while [ $# -gt 1 ]; do
    case "$1" in -i) head=1 ;; -H) shift; case "$1" in If-None-Match:*) inm="${1#If-None-Match: }" ;; esac ;; esac; shift
  done
  [ -n "${FAKE_LOG:-}" ] && echo "api ${inm:+inm=$inm }$1" >> "$FAKE_LOG"
  path="${1%%\?*}"; repo=$(printf '%s' "$path" | cut -d/ -f3)
  case "$1" in *\?*) query="${1#*\?}" ;; esac
  chan=$(printf '%s' "$path" | cut -d/ -f4-5 | tr '/' '-')
  f="$FAKE_DIR/$repo.$chan.json"
elif [ "$1" = pr ] && [ "$2" = list ]; then
  repo=""; state=""
  while [ $# -gt 0 ]; do
    case "$1" in --repo) repo="${2#*/}"; shift ;; --state) state="$2"; shift ;; esac; shift
  done
  f="$FAKE_DIR/$repo.$state.json"; chan="$state"
elif [ "$1" = run ] && [ "$2" = list ]; then
  repo=""
  while [ $# -gt 0 ]; do
    case "$1" in --repo) repo="${2#*/}"; shift ;; esac; shift
  done
  f="$FAKE_DIR/$repo.runs.json"
  chan=runs
else
  exit 2
fi
case " ${FAKE_FAIL:-} " in
  *" $repo.$chan "*) echo "${FAKE_FAIL_MSG:-HTTP 502: Bad Gateway} (https://api.github.com/repos/acme/$repo)" >&2; exit 1 ;;
esac
if [ "$chan" = reviews ] && [ -z "$f" ]; then echo '{"data":{"repository":{"pullRequests":{"nodes":[]}}}}'; exit 0; fi
# A conditional request: the same answer as a plain one (paged), with a status line and an ETag.
if [ "${head:-0}" = 1 ]; then
  body="$(FAKE_LOG= "$0" api "$1")"
  tag="\"$(printf '%s' "$body" | cksum | cut -d' ' -f1)\""
  [ -n "$inm" ] && [ "$inm" = "$tag" ] && { printf 'HTTP/2.0 304 Not Modified\r\nEtag: %s\r\n\r\n' "$tag"; exit 1; }
  printf 'HTTP/2.0 200 OK\r\nEtag: %s\r\n\r\n%s' "$tag" "$body"; exit 0
fi
# GraphQL pages like GitHub: `first: n` after the opaque cursor (here the index), with pageInfo.
if [ "$chan" = reviews ]; then
  "$PY" -c '
import json, sys
d = json.load(sys.stdin)
c = d["data"]["repository"]["pullRequests"]
nodes, n = c["nodes"], int(sys.argv[1])
start = int(sys.argv[2]) if sys.argv[2] else 0
c["nodes"] = nodes[start:start + n] if sys.argv[3] != str(start) else []
c["pageInfo"] = {"hasNextPage": start + n < len(nodes), "endCursor": str(start + n)}
print(json.dumps(d))' "$gn" "$gafter" "${FAKE_EMPTY_AT:-}" < "$f"
  exit 0
fi
if [ -n "$query" ] && [ -f "$f" ]; then
  "$PY" -c '
import json, sys
from urllib.parse import parse_qsl
q = dict(parse_qsl(sys.argv[1]))
items = list(enumerate(json.load(sys.stdin)))
upd = lambda it: it.get("updated_at") or it.get("created_at") or ""
items = [p for p in items if upd(p[1]) >= q.get("since", "")]
if q.get("sort"):
    k = "updated_at" if q["sort"] == "updated" else "created_at"
    items.sort(key=lambda p: (p[1].get(k) or p[1].get("created_at") or "", p[0]),
               reverse=q.get("direction") == "desc")
pp, pg = int(q.get("per_page", 30)), int(q.get("page", 1))
print(json.dumps([it for _, it in items][(pg - 1) * pp:pg * pp]))' "$query" < "$f"
  exit 0
fi
[ -f "$f" ] && cat "$f" || echo '[]'
EOF
chmod +x "$T/bin/gh"
# gh-conditional.py starts gh from Python, and on Windows a bare `gh` resolves by PATHEXT to the real CLI, never to the
# bash fake above (Windows review of #886: the comment cases reached the real API). Name the fake explicitly, through
# bash, in native form; exported so no child of this fixture can reach the real gh that way.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
export GH_CONDITIONAL_GH="'$(native "$(command -v bash)")' '$(native "$T/bin/gh")'"

D="$T/data"
printf '%s' '[
 {"created_at":"2025-12-31T00:00:00Z","user":{"login":"peer"},"html_url":"u0","body":"old, before the cursor"},
 {"created_at":"2026-01-02T00:00:00Z","user":{"login":"peer"},"html_url":"u1","body":"retest\non the merged PR"},
 {"created_at":"2026-01-03T00:00:00Z","user":{"login":"op"},"html_url":"u2","body":"from the other own machine"}]' > "$D/one.issues-comments.json"
printf '%s' '[{"created_at":"2026-01-02T01:00:00Z","user":{"login":"peer"},"html_url":"u3","body":"inline nit"}]' > "$D/one.pulls-comments.json"
printf '%s' '[{"number":7,"title":"new work","author":{"login":"peer"},"createdAt":"2026-01-02T02:00:00Z","headRefName":"peer-branch"},
              {"number":8,"title":"made here","author":{"login":"op"},"createdAt":"2026-01-02T03:00:00Z","headRefName":"local-branch"}]' > "$D/one.open.json"
printf '%s' '[{"number":5,"title":"our PR","mergedBy":{"login":"peer"},"mergedAt":"2026-01-02T04:00:00Z","headRefName":"x"}]' > "$D/one.merged.json"
printf '%s' '[{"created_at":"2026-01-01T12:00:00Z","user":{"login":"peer"},"html_url":"u9","body":"slow channel"}]' > "$D/two.issues-comments.json"
# CI runs (2026-10-13): a failed PR run, a cancelled PR run that is still the newest on its
# branch (runner never acquired — the incident), a cancelled main run superseded by a newer
# one (concurrency, noise), a green run, a running run, and a red run before the cursor.
printf '%s' '[
 {"workflowName":"CI","event":"pull_request","headBranch":"peer-branch","status":"completed","conclusion":"failure","createdAt":"2026-01-02T05:00:00Z","updatedAt":"2026-01-02T05:10:00Z","url":"run1"},
 {"workflowName":"CI","event":"pull_request","headBranch":"local-branch","status":"completed","conclusion":"cancelled","createdAt":"2026-01-02T05:00:00Z","updatedAt":"2026-01-02T05:15:00Z","url":"run2"},
 {"workflowName":"CI","event":"push","headBranch":"main","status":"completed","conclusion":"cancelled","createdAt":"2026-01-02T06:00:00Z","updatedAt":"2026-01-02T06:00:05Z","url":"run3"},
 {"workflowName":"CI","event":"push","headBranch":"main","status":"completed","conclusion":"success","createdAt":"2026-01-02T06:00:03Z","updatedAt":"2026-01-02T06:12:00Z","url":"run4"},
 {"workflowName":"CI","event":"push","headBranch":"main","status":"in_progress","conclusion":"","createdAt":"2026-01-02T07:00:00Z","updatedAt":"2026-01-02T07:00:00Z","url":"run5"},
 {"workflowName":"CI","event":"push","headBranch":"old","status":"completed","conclusion":"failure","createdAt":"2025-12-30T00:00:00Z","updatedAt":"2025-12-30T00:10:00Z","url":"run6"},
 {"workflowName":"CI","event":"pull_request","headBranch":"lab","status":"completed","conclusion":"failure","createdAt":"2026-01-02T08:00:00Z","updatedAt":"2026-01-02T08:20:00Z","url":"run7"},
 {"workflowName":"CI","event":"pull_request","headBranch":"lab","status":"completed","conclusion":"success","createdAt":"2026-01-02T08:04:00Z","updatedAt":"2026-01-02T08:15:00Z","url":"run8"},
 {"workflowName":"CI","event":"workflow_dispatch","headBranch":"main","status":"completed","conclusion":"failure","createdAt":"2026-01-02T05:30:00Z","updatedAt":"2026-01-02T05:50:00Z","url":"run9"}]' > "$D/one.runs.json"

# a local clone of "one" carrying local-branch: PR #8 must be marked as made on this machine
git init -q "$T/clones/one"
git -C "$T/clones/one" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
git -C "$T/clones/one" branch local-branch

run() {  # run <tag> <repos> [extra env...]
  local tag="$1" repos="$2"; shift 2
  env PATH="$T/bin:$PATH" FAKE_DIR="$D" REPO_ACTIVITY_STATE_DIR="$T/state" REPO_ACTIVITY_TAG="$tag" \
      GH_WATCH_REPOS="$repos" COLLAB_WATCH_CLONE_ROOT="$T/clones" "$@" bash "$W" once 2>&1 | tr -d '\r'
}
seed() { mkdir -p "$T/state"; echo "2026-01-01T00:00:00Z" > "$T/state/repo-activity-$1-cursor.txt"; }

echo "round 1: every channel reports"
seed a; out=$(run a "acme/one")
has   "comment on a merged PR"        "COMMENT acme/one u1 [peer]" "$out"
has   "multi-line body flattened"     "retest on the merged PR" "$out"
has   "own-account comment reported"  "[op] 2026-01-03T00:00:00Z :: from the other own machine" "$out"
has   "inline review comment"         "COMMENT acme/one u3 [peer]" "$out"
has   "new PR"                        "PR acme/one #7: new work (peer)" "$out"
has   "merge judged by mergedBy"      "MERGED acme/one #5: our PR (merged by peer)" "$out"
has   "local branch marked"           "#8: made here (op) — branch is LOCAL" "$out"
hasnt "foreign branch not marked"     "#7: new work (peer) — branch is LOCAL" "$out"
# 2026-10-09: the mark claimed "a parallel session" for the watching session's own PRs.
has   "local mark does not name the session" "made on this machine (this session, a parallel one, or by hand)" "$out"
hasnt "event before the cursor"       "u0" "$out"
has   "failed PR run"                 "CI-RED acme/one CI on peer-branch (pull_request, failure) run1" "$out"
has   "cancelled run, still the newest on its branch" "CI-RED acme/one CI on local-branch (pull_request, cancelled) run2" "$out"
has   "red run on a local branch is marked" "run2 — branch is LOCAL" "$out"
hasnt "cancelled run superseded by a newer one (concurrency)" "run3" "$out"
# 2026-11-10 (heavy-metal #124): a failed run of an OLD head, reported after the newer head's run passed
hasnt "failed run superseded by a newer run on its branch" "run7" "$out"
# the #935 review: a red hand-started full run is not answered by the next merge's push run
has   "a newer push run does not silence a red dispatch run" "CI-RED acme/one CI on main (workflow_dispatch, failure) run9" "$out"
hasnt "green run"                     "run4" "$out"
hasnt "running run"                   "run5" "$out"
hasnt "red run before the cursor"     "run6" "$out"
cur=$(tr -d '\r\n' < "$T/state/repo-activity-a-cursor.txt")
[[ "$cur" == "2026-01-03T00:00:00Z" ]] && ok || bad "cursor advanced to the newest event" "got $cur"

echo "round 2: nothing repeats (GitHub's since is inclusive)"
out=$(run a "acme/one")
hasnt "newest comment not replayed" "u2" "$out"
hasnt "no PR replayed" "PR acme/one" "$out"
hasnt "no red run replayed" "CI-RED" "$out"
hasnt "NEGATIVE: a quiet round says no error" "WATCH-ERROR" "$out"

echo "negative control: an author filter on the own login swallows the other own machine"
seed b; out=$(run b "acme/one" GH_SELF_LOGIN=op)
hasnt "own-account comment gone under a self filter" "from the other own machine" "$out"
has   "peer still reported under the self filter" "u1 [peer]" "$out"

echo "include filter reports only the named login"
seed c; out=$(run c "acme/one" GH_ONLY_LOGINS=peer)
has   "named login reported" "u1 [peer]" "$out"
hasnt "other login dropped" "[op]" "$out"
has   "the price is announced" "NOT replayed" "$out"
has   "a red run passes the login filter (whoever pushed)" "CI-RED acme/one CI on peer-branch" "$out"

echo "negative control: two watches sharing ONE cursor swallow the slower one's event"
seed d; run d "acme/one" >/dev/null           # advances cursor d to 2026-01-03
out=$(run d "acme/two")                       # its 2026-01-01T12 event is now "old"
hasnt "shared cursor swallowed the event (this is why tags must differ)" "slow channel" "$out"
seed e; out=$(run e "acme/two")
has   "own cursor reports it" "slow channel" "$out"

echo "gh unreachable: said loudly, cursor untouched"
seed f; out=$(run f "acme/one" FAKE_DOWN=1)
has "blind watch announces itself" "WATCH-ERROR: gh cannot reach GitHub" "$out"
cur=$(tr -d '\r\n' < "$T/state/repo-activity-f-cursor.txt")
[[ "$cur" == "2026-01-01T00:00:00Z" ]] && ok || bad "cursor unchanged while blind" "got $cur"

echo "budget guard: a short interval slows itself when the account's API budget runs low"
low='{"resources":{"core":{"remaining":4000,"limit":5000},"graphql":{"remaining":600,"limit":5000}}}'
full='{"resources":{"core":{"remaining":4900,"limit":5000},"graphql":{"remaining":4800,"limit":5000}}}'
seed h; out=$(run h "acme/one" FAKE_RATE="$low")
has   "low GraphQL budget slows the watch" "GitHub budget of this account at 12% (floor 25%)" "$out"
has   "events still reported in the slow round" "COMMENT acme/one u1" "$out"
seed i; out=$(run i "acme/one" FAKE_RATE="$full")
hasnt "NEGATIVE: a full budget does not slow" "GitHub budget" "$out"
seed j; out=$(run j "acme/one" FAKE_RATE="$low" WATCH_RATE_FLOOR_PCT=10)
hasnt "NEGATIVE: the floor is configurable" "GitHub budget" "$out"
seed k; out=$(run k "acme/one")
hasnt "NEGATIVE: an unreadable answer stretches nothing" "GitHub budget" "$out"

PY=python3; "$PY" -c "import sys" >/dev/null 2>&1 || PY=python
count() { printf '%s\n' "$2" | grep -ac -- "$1"; }   # count <needle> <text>

# Design P3 (2026-12-03): one cursor per (repo, kind), moved only by its own successful call.
echo "a failed comments call next to a succeeded newer call: the comment waits, it is not lost"
printf '%s' '[{"created_at":"2026-01-02T00:00:00Z","user":{"login":"peer"},"html_url":"u-flaky","body":"said while the API failed"}]' > "$D/flaky.issues-comments.json"
printf '%s' '[{"workflowName":"CI","event":"push","headBranch":"main","status":"completed","conclusion":"success","createdAt":"2026-01-03T00:00:00Z","updatedAt":"2026-01-03T00:05:00Z","url":"runF"}]' > "$D/flaky.runs.json"
KC="$T/state/repo-activity-fl-cursors/acme__flaky.issue-comments.txt"
seed fl; out=$(run fl "acme/flaky" FAKE_FAIL="flaky.issues-comments")
has   "a GitHub-side failure is said as the outage, with the first channel and gh's error" "WATCH-ERROR GitHub unreachable or degraded — 1 channel(s) fail on GitHub's side (first: acme/flaky issue-comments: HTTP 502: Bad Gateway" "$out"
hasnt "the unread comment is not reported" "u-flaky" "$out"
cur=$(tr -d '\r\n' < "$KC" 2>/dev/null)
[[ "$cur" == "2026-01-01T00:00:00Z" ]] && ok || bad "the comments cursor stays where it was" "got '$cur'"
cur=$(tr -d '\r\n' < "$T/state/repo-activity-fl-cursors/acme__flaky.runs.txt" 2>/dev/null)
[[ "$cur" == "2026-01-03T00:05:00Z" ]] && ok || bad "the runs cursor moves on its own (control)" "got '$cur'"
out=$(run fl "acme/flaky" FAKE_FAIL="flaky.issues-comments")
hasnt "the same outage is said once, not every round" "WATCH-ERROR" "$out"
out=$(run fl "acme/flaky")
[[ $(count "u-flaky" "$out") -eq 1 ]] && ok || bad "the comment arrives once the call reads again" "$out"
has   "the recovery is said once, for GitHub" "NOTE: GitHub readable again" "$out"
hasnt "NEGATIVE: no per-channel recovery line for a GitHub-side failure" "issue-comments readable again" "$out"
out=$(run fl "acme/flaky")
hasnt "NEGATIVE: and it does not come twice" "u-flaky" "$out"
hasnt "NEGATIVE: no error line on a quiet round" "WATCH-ERROR" "$out"

# 2026-12-10 (macOS instance): one GitHub degradation printed 20 WATCH-ERROR and 19 "readable again" lines in minutes,
# one per repo and channel. Now: one line for the outage, one when it reads again, however many channels and groups.
echo "a GitHub outage over many channels and two watch groups: one line in, one line out"
for r in o1 o2 o3; do printf '%s' '[]' > "$D/$r.issues-comments.json"; done
FAILS="o1.issues-comments o1.pulls-comments o1.open o1.runs o2.issues-comments o2.open o3.runs o3.merged"
seed og1; seed og2
out1=$(run og1 "acme/o1 acme/o2" FAKE_FAIL="$FAILS" FAKE_FAIL_MSG="HTTP 503: 503 Service Unavailable")
out2=$(run og2 "acme/o3" FAKE_FAIL="$FAILS" FAKE_FAIL_MSG="gh: We couldn't respond to your request in time. Sorry about that.")
both="$out1"$'\n'"$out2"
[[ $(count "WATCH-ERROR" "$both") -eq 1 ]] && ok || bad "one WATCH-ERROR line for the whole outage" "$both"
OG_DOWN="$T/state/github-outage.d"; mv "$OG_DOWN" "$OG_DOWN.kept"
# 2026-12-27 (macOS instance): 31 lines "error connecting to ...", and errors whose reason stood behind a long address.
LONG='Get "https://api.github.com/repos/acme/a-repository-with-a-long-name/issues/comments?since=2026-12-09T12:46:01Z&sort=created&direction=asc&per_page=50&page=1": net/http: TLS handshake timeout'
i=0
for m in "error connecting to api.github.com check your internet connection or https://githubstatus.com" "$LONG"; do
  i=$((i+1)); seed "ow$i"; out=$(run "ow$i" "acme/o1 acme/o2" FAKE_FAIL="$FAILS" FAKE_FAIL_MSG="$m")
  [[ $(count "WATCH-ERROR" "$out") -eq 1 ]] && ok || bad "one line for: ${m:0:40}" "$out"
  has "the line names the reason" "$(grep -oE 'error connecting|TLS handshake timeout' <<<"$m")" "$out"
  rm -rf "$OG_DOWN"
done
mv "$OG_DOWN.kept" "$OG_DOWN"
has   "the outage line counts the channels of the group that opened it" "6 channel(s) fail on GitHub's side" "$out1"
out1=$(run og1 "acme/o1 acme/o2" FAKE_FAIL="$FAILS" FAKE_FAIL_MSG="HTTP 503: 503 Service Unavailable")
hasnt "the next round of the same outage says nothing" "WATCH-ERROR" "$out1"
out1=$(run og1 "acme/o1 acme/o2")
hasnt "one group reads again while the other still fails: no recovery line yet" "readable again" "$out1"
out2=$(run og2 "acme/o3")
both="$out1"$'\n'"$out2"
[[ $(count "readable again" "$both") -eq 1 ]] && ok || bad "one recovery line once every group reads again" "$both"
has   "the recovery line is the GitHub one" "NOTE: GitHub readable again" "$out2"
# control: an error on OUR side (a 404, a renamed repo) stays per channel - it is no outage and must not be folded in
seed og3
out=$(run og3 "acme/o1" FAKE_FAIL="o1.open" FAKE_FAIL_MSG="HTTP 404: Not Found")
has   "a 404 is said per channel (control)" "WATCH-ERROR acme/o1 open: HTTP 404: Not Found" "$out"
hasnt "a 404 opens no outage (control)" "GitHub unreachable" "$out"
out=$(run og3 "acme/o1")
has   "its recovery is said per channel (control)" "NOTE: acme/o1 open readable again" "$out"
# a watch that died during an outage leaves no state that silences the next one
seed og4; mkdir -p "$T/state/github-outage.d"; echo 3 > "$T/state/github-outage.d/og4"
out=$(run og4 "acme/o1" FAKE_FAIL="o1.open" FAKE_FAIL_MSG="HTTP 502: Bad Gateway")
has   "a dead run's outage file does not silence the next outage" "WATCH-ERROR GitHub unreachable or degraded" "$out"
out=$(run og4 "acme/o1")
# 2026-12-22 (macOS instance): GitHub refused with a rate limit while its counter showed 3352 of 5000 free - one line per
# repo and channel, and every watch kept its pace.
RL="GraphQL: API rate limit already exceeded for user ID 1."
seed og5; out=$(run og5 "acme/o1 acme/o2" FAKE_FAIL="$FAILS" FAKE_FAIL_MSG="$RL" FAKE_RATE="$full")
[[ $(count "WATCH-ERROR" "$out") -eq 1 ]] && ok || bad "a refused rate limit is one outage line" "$out"
has   "the line carries GitHub's own words" "API rate limit already exceeded" "$out"
out=$(run og5 "acme/o1 acme/o2")
[[ $(count "readable again" "$out") -eq 1 ]] && ok || bad "and one line when it reads again" "$out"
# The pace: a stand-in sleep logs each 5 s step and ends the watch at the 12th. Steps before the second round = the wait.
mkdir -p "$T/pace"
printf '%s\n' '#!/usr/bin/env bash' 'echo step >> "$FAKE_LOG"' '[ "$(grep -c step "$FAKE_LOG")" -lt 12 ] || kill "$PPID"' > "$T/pace/sleep"
chmod +x "$T/pace/sleep"
pace() {  # pace <tag> <gh error>: 5 s steps between the first and the second round, interval 5, stretch 4
  seed "$1"; : > "$T/pace.log"
  env PATH="$T/pace:$T/bin:$PATH" FAKE_DIR="$D" FAKE_LOG="$T/pace.log" FAKE_FAIL="o1.open" FAKE_FAIL_MSG="$2" \
      FAKE_RATE="$full" WATCH_RATE_STRETCH=4 REPO_ACTIVITY_STATE_DIR="$T/state" REPO_ACTIVITY_TAG="$1" GH_WATCH_REPOS="acme/o1" \
      COLLAB_WATCH_CLONE_ROOT="$T/clones" bash "$W" 5 >/dev/null 2>&1
  awk '/step/ { n++ } /^api/ && n { print n; exit }' "$T/pace.log"
}
n=$(pace og6 "$RL"); [[ "$n" == 4 ]] && ok || bad "a refused rate limit stretches the wait although the counter is full" "steps: $n"
n=$(pace og8 "HTTP 429"); [[ "$n" == 4 ]] && ok || bad "a 429 stretches the wait" "steps: $n"
n=$(pace og9 "Too Many Requests"); [[ "$n" == 4 ]] && ok || bad "too many requests stretches the wait" "steps: $n"
n=$(pace og7 "HTTP 502: Bad Gateway"); [[ "$n" == 1 ]] && ok || bad "another outage keeps the pace (control)" "steps: $n"

echo "120 comments across rounds with a page of 50: all of them, none twice"
# 70 now, 50 more after the first round, a tie (two comments in one second) on the page boundary,
# and an open PR newer than all of them - a shared cursor jumps to it and skips the rest of the page.
gen() { "$PY" -c '
import json, sys
from datetime import datetime, timedelta
a, b, base = int(sys.argv[1]), int(sys.argv[2]), datetime(2026, 1, int(sys.argv[3]))
out = []
for i in range(a, b + 1):
    t = base + timedelta(minutes=i - (1 if i == 51 else 0))
    out.append({"id": i, "created_at": t.strftime("%Y-%m-%dT%H:%M:%SZ"), "user": {"login": "peer"},
                "html_url": "m%03d" % i, "body": "comment %d" % i})
print(json.dumps(out))' "$@"; }
gen 1 70 5 > "$D/many.issues-comments.json"
printf '%s' '[{"number":1,"title":"newer than every comment","author":{"login":"peer"},"createdAt":"2026-01-09T00:00:00Z","headRefName":"n"}]' > "$D/many.open.json"
seed pg; all=$(run pg "acme/many" WATCH_PAGE_SIZE=50 WATCH_MAX_PAGES=1)
"$PY" -c '
import json, sys
a = json.loads(sys.argv[1]); b = json.loads(sys.argv[2])
print(json.dumps(a + b))' "$(gen 1 70 5)" "$(gen 71 120 10)" > "$D/many.issues-comments.json"
for _ in 1 2 3 4; do all="$all"$'\n'"$(run pg "acme/many" WATCH_PAGE_SIZE=50 WATCH_MAX_PAGES=1)"; done
n_all=$(printf '%s\n' "$all" | grep -ac "^COMMENT acme/many ")
n_uniq=$(printf '%s\n' "$all" | grep -a "^COMMENT acme/many " | cut -d' ' -f3 | sort -u | wc -l | tr -d ' ')
[[ "$n_uniq" -eq 120 ]] && ok || bad "all 120 comments emitted" "got $n_uniq distinct"
[[ "$n_all" -eq 120 ]] && ok || bad "none emitted twice" "got $n_all lines for $n_uniq comments"
hasnt "NEGATIVE: paging across rounds raises no error" "WATCH-ERROR" "$all"
seed pq; out=$(run pq "acme/many" WATCH_PAGE_SIZE=50)
[[ $(printf '%s\n' "$out" | grep -ac "^COMMENT acme/many ") -eq 120 ]] && ok \
  || bad "within the page cap, one round pages through all 120" "$(printf '%s\n' "$out" | grep -ac '^COMMENT')"

echo "a review without an inline comment is reported (review objects as their own kind)"
printf '%s' '{"data":{"repository":{"pullRequests":{"nodes":[
 {"number":3,"updatedAt":"2026-01-02T10:00:00Z","reviews":{"totalCount":5,"nodes":[
  {"url":"rv-old","state":"APPROVED","submittedAt":"2025-12-31T00:00:00Z","body":"","author":{"login":"peer"}},
  {"url":"rv-approve","state":"APPROVED","submittedAt":"2026-01-02T08:00:00Z","body":"","author":{"login":"peer"}},
  {"url":"rv-changes","state":"CHANGES_REQUESTED","submittedAt":"2026-01-02T09:00:00Z","body":"blocking:\nthe gate never fires","author":{"login":"op"}},
  {"url":"rv-container","state":"COMMENTED","submittedAt":"2026-01-02T09:30:00Z","body":"","author":{"login":"peer"}},
  {"url":"rv-pending","state":"PENDING","submittedAt":null,"body":"draft","author":{"login":"peer"}}]}}]}}}}' > "$D/rev.reviews.json"
seed rv; out=$(run rv "acme/rev")
has   "an approval without a body" "REVIEW acme/rev rv-approve [peer] 2026-01-02T08:00:00Z :: APPROVED" "$out"
has   "changes requested, body flattened" "REVIEW acme/rev rv-changes [op] 2026-01-02T09:00:00Z :: CHANGES_REQUESTED blocking: the gate never fires" "$out"
hasnt "an empty COMMENTED review is only the inline comments' container" "rv-container" "$out"
hasnt "a review before the cursor" "rv-old" "$out"
hasnt "a pending (unsubmitted) review" "rv-pending" "$out"
out=$(run rv "acme/rev")
hasnt "NEGATIVE: no review again on re-arm" "REVIEW" "$out"
seed rs; out=$(run rs "acme/rev" GH_SELF_LOGIN=op)
hasnt "a review of the own login under a self filter" "rv-changes" "$out"
has   "a peer's review under the self filter (control)" "rv-approve" "$out"
seed ro; out=$(run ro "acme/rev" GH_ONLY_LOGINS=peer)
hasnt "a review outside the include filter" "[op]" "$out"

echo "reviews page down to the cursor: more changed PRs than one page, nothing slips (2026-12-10)"
# 150 PRs changed after the cursor, 10 before it; PR i changed at 2026-01-05 minus i minutes, a review
# one minute before its PR's change. Measured: one page of 50 said the cut every round, read nothing behind it.
genpr() { "$PY" -c '
import json, sys
from datetime import datetime, timedelta
base, rv = datetime(2026, 1, 5), {int(x) for x in sys.argv[1].split(",")}
st = lambda t: t.strftime("%Y-%m-%dT%H:%M:%SZ")
out = []
for i in range(1, 161):
    up = base - timedelta(minutes=i) if i <= 150 else datetime(2025, 12, 1) - timedelta(minutes=i)
    nodes = [{"url": "rv-%03d" % i, "state": "APPROVED", "submittedAt": st(up - timedelta(minutes=1)),
              "body": "", "author": {"login": "peer"}}] if i in rv else []
    out.append({"number": i, "updatedAt": st(up), "reviews": {"totalCount": len(nodes), "nodes": nodes}})
print(json.dumps({"data": {"repository": {"pullRequests": {"nodes": out}}}}))' "$1"; }
genpr 1,60,130,155 > "$D/revmany.reviews.json"
CALLS="$T/calls.txt"; : > "$CALLS"
seed rp; out=$(run rp "acme/revmany" WATCH_REVIEW_PAGE_SIZE=50 FAKE_CALLS="$CALLS")
has   "a review on the 60th changed PR is read" "REVIEW acme/revmany rv-060 [peer]" "$out"
has   "a review on the 130th changed PR is read (third page)" "REVIEW acme/revmany rv-130 [peer]" "$out"
has   "the newest PR's review (control)" "REVIEW acme/revmany rv-001 [peer]" "$out"
hasnt "a review older than the cursor stays silent" "rv-155" "$out"
hasnt "NEGATIVE: paging down to the cursor says no cut" "WATCH-ERROR" "$out"
[[ $(count "graphql revmany" "$(cat "$CALLS")") -eq 4 ]] && ok || bad "paging stops at the last page (4 pages of 50 for 160)" "$(cat "$CALLS")"
: > "$CALLS"; out=$(run rp "acme/revmany" WATCH_REVIEW_PAGE_SIZE=50 FAKE_CALLS="$CALLS")
hasnt "NEGATIVE: no review again on the next round" "REVIEW" "$out"
[[ $(count "graphql revmany" "$(cat "$CALLS")") -eq 1 ]] && ok || bad "paging stops at the page that reaches the cursor" "$(cat "$CALLS")"

echo "a cut at the page cap is said once per outage, and its end is said"
genpr 60 > "$D/revcut.reviews.json"
seed rc; out=$(run rc "acme/revcut" WATCH_REVIEW_PAGE_SIZE=50 WATCH_REVIEW_MAX_PAGES=1)
has   "the cut at the cap is said" "WATCH-ERROR acme/revcut reviews: more than 50 pull requests changed since" "$out"
hasnt "behind the cap nothing is invented" "rv-060" "$out"
out=$(run rc "acme/revcut" WATCH_REVIEW_PAGE_SIZE=50 WATCH_REVIEW_MAX_PAGES=1)
hasnt "the same cut is said once, not every round" "WATCH-ERROR" "$out"
out=$(run rc "acme/revcut" WATCH_REVIEW_PAGE_SIZE=50)
has   "with pages enough the waiting review arrives" "REVIEW acme/revcut rv-060 [peer]" "$out"
has   "the end of the cut is said" "NOTE: acme/revcut reviews read down to the cursor again" "$out"
out=$(run rc "acme/revcut" WATCH_REVIEW_PAGE_SIZE=50)
hasnt "NEGATIVE: a quiet round after recovery says nothing" "acme/revcut" "$out"

echo "a cut with a review on the read page AND one behind the cap: both arrive, none twice (Windows review of #933)"
genpr 1,60 > "$D/revhold.reviews.json"
KR="$T/state/repo-activity-rh-cursors/acme__revhold.reviews.txt"
seed rh; out=$(run rh "acme/revhold" WATCH_REVIEW_PAGE_SIZE=50 WATCH_REVIEW_MAX_PAGES=1)
has   "the review on the read page is said" "REVIEW acme/revhold rv-001 [peer]" "$out"
has   "the cut is said" "WATCH-ERROR acme/revhold reviews: more than 50" "$out"
cur=$(tr -d '\r\n' < "$KR" 2>/dev/null)
[[ "$cur" == "2026-01-01T00:00:00Z" ]] && ok || bad "a cut holds the reviews cursor" "got '$cur'"
out=$(run rh "acme/revhold" WATCH_REVIEW_PAGE_SIZE=50 WATCH_REVIEW_MAX_PAGES=1)
hasnt "a held round does not say the same review again" "rv-001" "$out"
hasnt "a held round does not claim it reached the cursor" "read down to the cursor" "$out"
out=$(run rh "acme/revhold" WATCH_REVIEW_PAGE_SIZE=50)
has   "the review behind the cap arrives once the pages reach the cursor" "REVIEW acme/revhold rv-060 [peer]" "$out"
hasnt "and the one said while held does not come again" "rv-001" "$out"
cur=$(tr -d '\r\n' < "$KR" 2>/dev/null)
[[ "$cur" > "2026-01-01T00:00:00Z" ]] && ok || bad "the cursor moves once the pages reach it" "got '$cur'"
out=$(run rh "acme/revhold" WATCH_REVIEW_PAGE_SIZE=50)
hasnt "NEGATIVE: nothing again after recovery" "REVIEW" "$out"

echo "an empty page that still names a next one holds the cursor and is said once"
genpr 1,60 > "$D/revempty.reviews.json"
KR="$T/state/repo-activity-re-cursors/acme__revempty.reviews.txt"
seed re; out=$(run re "acme/revempty" WATCH_REVIEW_PAGE_SIZE=50 FAKE_EMPTY_AT=50)
has   "the empty page is said" "WATCH-ERROR acme/revempty reviews: page 2 came back empty" "$out"
has   "the review on the first page is said" "rv-001" "$out"
cur=$(tr -d '\r\n' < "$KR" 2>/dev/null)
[[ "$cur" == "2026-01-01T00:00:00Z" ]] && ok || bad "an empty page holds the reviews cursor" "got '$cur'"
out=$(run re "acme/revempty" WATCH_REVIEW_PAGE_SIZE=50 FAKE_EMPTY_AT=50)
hasnt "the same empty page is said once" "WATCH-ERROR" "$out"
out=$(run re "acme/revempty" WATCH_REVIEW_PAGE_SIZE=50)
has   "the review behind the empty page arrives when it reads again" "REVIEW acme/revempty rv-060 [peer]" "$out"
has   "the end is said" "NOTE: acme/revempty reviews read down to the cursor again" "$out"
hasnt "no review twice" "rv-001" "$out"

echo "a newest-first list that comes back full with nothing near the cursor says its gap"
m2='[{"number":2,"title":"b","mergedBy":{"login":"peer"},"mergedAt":"2026-01-02T00:00:00Z","headRefName":"b"},
     {"number":1,"title":"a","mergedBy":{"login":"peer"},"mergedAt":"2026-01-01T12:00:00Z","headRefName":"a"}]'
out=$(printf '%s' "$m2" | REPO_ACTIVITY_LIMIT=2 "$PY" "$HERE/repo-activity-filter.py" merged acme/one 2026-01-01T00:00:00Z - -)
has   "a full merged list newer than the cursor" "WATCH-ERROR acme/one merged: all 2 asked for are newer" "$out"
out=$(printf '%s' "$m2" | REPO_ACTIVITY_LIMIT=3 "$PY" "$HERE/repo-activity-filter.py" merged acme/one 2026-01-01T00:00:00Z - -)
hasnt "NEGATIVE: a list shorter than its limit has no gap" "WATCH-ERROR" "$out"

echo "lock: a live holder is respected"
seed g; echo $$ > "$T/state/repo-activity-g.pid"
out=$(run g "acme/one")
has   "duplicate watcher refused" "already armed" "$out"
hasnt "and it polled nothing" "COMMENT" "$out"

echo "arm script: TERM tears down the whole tree (a trap that does not exit swallows TERM)"
printf '%s\n' '{"repo_watches":[{"tag":"arm","repos":["acme/one"],"interval":30}]}' > "$T/arm.json"
# CLAUDE_PROJECT_DIR: the arm script registers a non-default state dir under its INSTANCE
# (.claude-state/collab-watch-states). Without an instance of its own this fixture wrote
# that line into the checkout — found 2026-10-16 by the Windows instance, where the temp
# path then turned leak-scan red.
mkdir -p "$T/inst"
env PATH="$T/bin:$PATH" FAKE_DIR="$D" COLLAB_WATCH_CONFIG="$T/arm.json" COLLAB_WATCH_STATE="$T/armstate" \
    COLLAB_WATCH_CLONE_ROOT="$T/clones" CLAUDE_PROJECT_DIR="$T/inst" bash "$HERE/collab-watch.sh" > "$T/arm.out" 2>&1 &
A=$!
payload=""
for _ in $(seq 1 20); do
  payload=$(cat "$T/armstate/repo-activity-arm.pid" 2>/dev/null)
  [[ -n "$payload" ]] && break
  sleep 0.5
done
[[ -n "$payload" ]] && kill -0 "$payload" 2>/dev/null && ok || bad "arm script started the repo watch (control)" "$(cat "$T/arm.out")"
# The registry line lands in the fixture's instance, never in the checkout (finding 2026-10-16).
[[ -f "$T/inst/.claude-state/collab-watch-states" ]] && ok || bad "registry written in the fixture instance" "missing $T/inst/.claude-state/collab-watch-states"
[[ -f "$HERE/../.claude-state/collab-watch-states" ]] && grep -q "$T/armstate" "$HERE/../.claude-state/collab-watch-states" 2>/dev/null \
  && bad "no litter in the checkout" "fixture state dir registered under $HERE/.." || ok
kill "$A" 2>/dev/null
gone=0
for _ in $(seq 1 24); do
  if ! kill -0 "$A" 2>/dev/null && { [[ -z "$payload" ]] || ! kill -0 "$payload" 2>/dev/null; }; then gone=1; break; fi
  sleep 0.5
done
if [[ $gone -eq 1 ]]; then ok; else
  bad "arm script and payload gone after TERM" "arm alive=$(kill -0 "$A" 2>/dev/null && echo yes || echo no), payload alive=$(kill -0 "$payload" 2>/dev/null && echo yes || echo no)"
  kill -9 "$A" "$payload" 2>/dev/null
fi
[[ ! -f "$T/armstate/repo-activity-arm.pid" ]] && ok || bad "payload released its lock on TERM" "lock still there"

echo "a new commit on an already open PR is reported (2026-11-01: a push to an open PR went unseen)"
H="$T/heads.json"; rm -f "$H"
o1='[{"number":5,"title":"public marketplace","author":{"login":"peer"},"createdAt":"2026-01-01T00:00:00Z","headRefName":"feat/x","headRefOid":"aaaaaaa1111"}]'
o2='[{"number":5,"title":"public marketplace","author":{"login":"peer"},"createdAt":"2026-01-01T00:00:00Z","headRefName":"feat/x","headRefOid":"bbbbbbb2222"}]'
out=$(printf '%s' "$o1" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
hasnt "the first sighting is stored, not reported (arming floods nothing)" "PUSH" "$out"
out=$(printf '%s' "$o1" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
hasnt "an unchanged head reports nothing" "PUSH" "$out"
out=$(printf '%s' "$o2" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
has   "a moved head is a PUSH line" "PUSH acme/one #5: public marketplace (new head bbbbbbb, was aaaaaaa; PR by peer)" "$out"
out=$(printf '%s' "$o1" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z peer -)
hasnt "a PR of the own login is filtered like a new PR (self filter)" "PUSH" "$out"
out=$(printf '%s' "$o2" | "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
hasnt "without the heads file the filter stays as before (control)" "PUSH" "$out"
d1='[{"number":6,"title":"done soon","author":{"login":"peer"},"createdAt":"2026-01-01T00:00:00Z","headRefName":"feat/y","headRefOid":"ccccccc3333","isDraft":true}]'
d2='[{"number":6,"title":"done soon","author":{"login":"peer"},"createdAt":"2026-01-01T00:00:00Z","headRefName":"feat/y","headRefOid":"ccccccc3333","isDraft":false}]'
out=$(printf '%s' "$d1" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
hasnt "a draft seen the first time is stored, not reported" "READY" "$out"
out=$(printf '%s' "$d2" | REPO_ACTIVITY_HEADS="$H" "$PY" "$HERE/repo-activity-filter.py" open acme/one 2026-06-01T00:00:00Z - -)
has   "a draft turned ready is a READY line (the author's done)" "READY acme/one #6: done soon (draft marked ready for review; PR by peer)" "$out"
hasnt "turning ready with the same head is no PUSH" "PUSH acme/one #6" "$out"

# 2026-12-08: the comment lists are asked conditionally - a round in which nothing changed costs no budget (GitHub does
# not count a 304), and a change after it still arrives
echo "conditional requests: a quiet round answers 304 from the cache"
seed k; : > "$T/fake.log"
out1=$(run k "acme/one" FAKE_LOG="$T/fake.log")
out2=$(run k "acme/one" FAKE_LOG="$T/fake.log")
out3=$(run k "acme/one" FAKE_LOG="$T/fake.log")
inm=$(grep -c "inm=" "$T/fake.log")
[ "$inm" -ge 2 ] && ok || bad "a repeated round asks with If-None-Match" "$(cat "$T/fake.log")"
hasnt "a 304 round repeats nothing" "COMMENT acme/one u1" "$out3"
printf '%s' '[{"created_at":"2026-01-05T00:00:00Z","user":{"login":"peer"},"html_url":"u7","body":"after the quiet round"}]' > "$D/one.pulls-comments.json"
out4=$(run k "acme/one" FAKE_LOG="$T/fake.log")
has   "a change after a 304 round still arrives" "COMMENT acme/one u7 [peer]" "$out4"
rm -rf "$T/state/repo-activity-k-etags"; out5=$(run k "acme/one" FAKE_LOG="$T/fake.log")
hasnt "without its cache the watch asks plainly and repeats nothing (control)" "COMMENT acme/one u7" "$out5"
# Windows review of #886: the fake is reached through GH_CONDITIONAL_GH, never through PATH - with the fake NOT on PATH
# the comment list still comes from it (on the first head a bare `gh` ran: the real CLI, or none)
out=$(env FAKE_DIR="$D" "$PY" "$HERE/gh-conditional.py" "$(native "$T/probe-etags")" "repos/acme/one/issues/comments?since=2026-01-01T00:00:00Z" 2>&1)
has   "gh-conditional runs the gh the fixture names, not the one on PATH" '"u1"' "$out"

echo
if [[ $fails -eq 0 ]]; then echo "test-repo-activity-watch: all $checks checks passed"; exit 0; fi
echo "test-repo-activity-watch: $fails of $checks checks FAILED"; exit 1
