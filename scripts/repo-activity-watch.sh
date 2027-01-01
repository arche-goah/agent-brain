#!/usr/bin/env bash
# repo-activity-watch.sh — one stdout line per collaboration EVENT in a set of GitHub repos:
# new pull requests, merges, comments (conversation AND inline review comments, also on
# pull requests that are already merged) and RED CI runs. Built for the Monitor tool (`timeout_ms`, re-armed on expiry);
# normally started by scripts/collab-watch.sh under scripts/watch-supervisor.sh.
#
#   GH_WATCH_REPOS="<owner>/<a> <owner>/<b>" repo-activity-watch.sh [interval_s|once|status|disarm]
#
# WHY COMMENTS AND MERGES, NOT ONLY THE PR LIST (measured on the proving instance): a watch
# that polled `gh pr list` saw only the EXISTENCE of open pull requests. A collaborator then
# posted a retest result as a comment on an already merged PR — the normal case once work is
# under way: artifacts appear once, the talk happens afterwards — and the watch stayed
# correctly silent and blind. Later the same shape again: the other party merged our PR
# without a comment, and a merged PR leaves the open list instead of entering it. A watch
# polls the channel the EVENT appears on, not the one the artifact does.
#
# Env:
#   GH_WATCH_REPOS          required — owner/name tokens
#   GH_SELF_LOGIN           login NOT to report; default "-" (matches nobody). Leave it: the
#                           operator's machines share one account, a self filter swallows
#                           the other own machine. See references/watch-lessons.md.
#   GH_ONLY_LOGINS          report only these logins ("-" or unset = everyone)
#   REPO_ACTIVITY_STATE_DIR cursor + lock directory (default $CLAUDE_PROJECT_DIR/.claude-state)
#   REPO_ACTIVITY_TAG       separates several watches of this script (own cursor, own lock)
#   COLLAB_WATCH_CLONE_ROOT where local clones live (default $HOME/Projects, CONVENTIONS §13)
#   WATCH_PAGE_SIZE         items per page / list (default 50; GitHub's REST maximum is 100)
#   WATCH_MAX_PAGES         comment pages read per round before the rest waits for the next (default 5)
#   WATCH_REVIEW_PAGE_SIZE  pull requests per review page (default 100, GraphQL's maximum)
#   WATCH_REVIEW_MAX_PAGES  review pages read per round down to the cursor (default 10)
#
# The cursor is a FILE: whatever happens while nothing runs is reported at the next start.
# One cursor per (repo, kind) since 2026-12-03 (design P3, derived from the code, not observed
# live): the group cursor was shared by every kind and every call ran `2>/dev/null` in a pipe,
# so a failed comments call next to a succeeded runs call moved the cursor past comments nobody
# had read, and a full comments page next to a newer run skipped the rest of the page. Now a
# kind's cursor moves only when ITS call succeeded, a failed call is said once per outage, and a
# full page moves the cursor only as far as it delivered. The group cursor stays as the seed of a
# (repo, kind) seen for the first time — an upgrade replays nothing and loses nothing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

SELF="${GH_SELF_LOGIN:--}"
ONLY="${GH_ONLY_LOGINS:--}"
[[ -n "$ONLY" ]] || ONLY="-"
. "$HERE/project-dir.sh"   # state path must not depend on the caller's cwd
STATE_DIR="${REPO_ACTIVITY_STATE_DIR:-$(resolve_project_dir "$HERE")/.claude-state}"
TAG="${REPO_ACTIVITY_TAG:+-$REPO_ACTIVITY_TAG}"
CURSOR="$STATE_DIR/repo-activity${TAG}-cursor.txt"
KDIR="$STATE_DIR/repo-activity${TAG}-cursors"   # <owner>__<name>.<kind>.txt, and .down while its call fails
ERRF="$STATE_DIR/repo-activity${TAG}-gh.err"
ETAGS="$STATE_DIR/repo-activity${TAG}-etags"
LOCK="$STATE_DIR/repo-activity${TAG}.pid"
PAGE="${WATCH_PAGE_SIZE:-50}"
MAX_PAGES="${WATCH_MAX_PAGES:-5}"
RPAGE="${WATCH_REVIEW_PAGE_SIZE:-100}"
RMAX="${WATCH_REVIEW_MAX_PAGES:-10}"
# Heads of the open PRs, so a new commit on an already open PR is reported (PUSH lines, 2026-11-01).
export REPO_ACTIVITY_HEADS="$STATE_DIR/repo-activity${TAG}-heads.json"
CLONE_ROOT="${COLLAB_WATCH_CLONE_ROOT:-$HOME/Projects}"
MODE="${1:-60}"
mkdir -p "$STATE_DIR" "$KDIR"

lock_owner_alive() {
  [[ -f "$LOCK" ]] || return 1
  local pid; pid=$(cat "$LOCK" 2>/dev/null)
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

case "$MODE" in
  status) if lock_owner_alive; then echo "armed: pid $(cat "$LOCK")"; else echo "not armed"; fi; exit 0 ;;
  disarm) rm -f "$LOCK"; echo "disarmed"; exit 0 ;;
  once) INTERVAL=0 ;;
  *[!0-9]*|"") echo "usage: $0 [interval_s|once|status|disarm]" >&2; exit 64 ;;
  *) INTERVAL="$MODE" ;;
esac

read -r -a REPOS <<<"${GH_WATCH_REPOS:-}"
if [[ ${#REPOS[@]} -eq 0 ]]; then
  echo "ERROR: GH_WATCH_REPOS is empty — name the repos to watch (owner/name)"; exit 64
fi
if [[ "$ONLY" != "-" ]]; then
  echo "NOTE: include filter active — only $ONLY is reported; anything else is dropped and NOT replayed later"
fi

# Claim and check in ONE step: `noclobber` makes the redirect fail if the file exists
# (O_EXCL). Check-then-write leaves a window in which two sessions both pass the check.
claim() { ( set -o noclobber; echo $$ > "$LOCK" ) 2>/dev/null; }
# A re-arm right after a Monitor expired finds the OLD watcher still alive: it notices its
# parent is gone only at its next tick and then frees the lock. Skipping at once left the
# channel blind until the supervisor restarted it (measured 2026-10-09 on the Windows
# instance, twice: ~15 s blind, "WATCHER-DIED", then healed). So wait a short grace for a
# holder that is on its way out; a holder that stays (a real second session) is skipped.
claim_wait() {
  local i=0 grace="${WATCH_CLAIM_GRACE:-20}"
  while ! claim; do
    lock_owner_alive || { rm -f "$LOCK"; claim && return 0; return 1; }
    [ "$i" -ge "$grace" ] && return 1
    sleep 1; i=$((i + 1))
  done
}
if ! claim_wait; then
  if lock_owner_alive; then
    echo "already armed: lock $LOCK names live pid $(cat "$LOCK") — skipping duplicate watcher (a live pid is a process, not proof of a session)"
    exit 0
  fi
  rm -f "$LOCK"   # owner gone without its trap (kill -9, crash, reboot)
  claim || { echo "ERROR: cannot claim lock $LOCK"; exit 1; }
fi
# Release only a lock that STILL names this process — an unconditional rm deletes the lock
# a later session legitimately took over, and the next one arms a second, invisible watcher.
trap 'if [[ "$(cat "$LOCK" 2>/dev/null)" == "$$" ]]; then rm -f "$LOCK"; fi' EXIT
trap 'exit 0' TERM INT   # untrapped, TERM kills bash without running the EXIT trap above

# A missing cursor is LOUD, never a silent "everything is old".
if [[ ! -s "$CURSOR" ]]; then
  seed=$(date -u -d '-1 hour' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
      || date -u -v-1H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
      || date -u +%Y-%m-%dT%H:%M:%SZ)
  echo "$seed" > "$CURSOR"
  if ls "$KDIR"/*.txt >/dev/null 2>&1; then
    echo "NOTE: no group cursor — the per-kind cursors stand; a repo or kind seen for the first time starts from $seed"
  else
    echo "NOTE: no cursor — starting from $seed (earlier activity is NOT reported)"
  fi
fi

# Lines from the filter: "CURSOR <ts>" moves KN (the cursor of the kind in hand), "<branch>\t<text>"
# gets the local-branch mark, anything else is printed as is. Runs in THIS shell (fed by a
# here-string), so KN survives the loop.
emit() {
  local clone="$1" line br text
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      "") ;;
      "CURSOR "*) [[ "${line#CURSOR }" > "$KN" ]] && KN="${line#CURSOR }" ;;
      *$'\t'*)
        br="${line%%$'\t'*}"; text="${line#*$'\t'}"
        # The account login cannot tell this session, a parallel session on this machine
        # and the operator's other machine apart. The branch can: a PR whose head branch is
        # a LOCAL branch in this machine's clone was made here. WHICH session cannot be read
        # from the branch: the watching session's own PRs carry the mark too (measured
        # 2026-10-09 — four own PRs were announced as "a parallel session"). Say only what
        # the branch proves.
        if [[ -n "$br" ]] && git -C "$clone" rev-parse -q --verify "refs/heads/$br" >/dev/null 2>&1; then
          text="$text — branch is LOCAL in this machine's clone: made on this machine (this session, a parallel one, or by hand), not on another machine"
        fi
        printf '%s\n' "$text" ;;
      *) printf '%s\n' "$line" ;;
    esac
  done
}

# The cursor file of one (repo, kind); a pair seen for the first time is seeded from the group cursor.
kfile() { printf '%s/%s.%s.txt' "$KDIR" "${1/\//__}" "$2"; }
since_of() {
  local f; f=$(kfile "$1" "$2")
  [[ -s "$f" ]] || printf '%s\n' "$SINCE" > "$f"
  tr -d '\r\n' < "$f"
}

# call <repo> <kind> <since> <command...>: one gh call, its answer in GH_OUT. A failed call is said
# ONCE per outage of that (repo, kind) — the .down file carries it across rounds and re-arms — and a
# NOTE says when it reads again. The caller then leaves that kind's cursor where it was.
# A GitHub-side failure (5xx, "couldn't respond in time", a gateway or network timeout) is NOT said per channel:
# measured 2026-12-10 on the macOS instance, one GitHub degradation printed 20 WATCH-ERROR and 19 "readable again"
# lines within minutes, one per repo and channel. Such a channel's .down file says `github`; outage_round (end of
# each round) says ONE line for the outage and ONE when every such channel reads again (outage_round).
# A refused rate limit is such an outage (2026-12-22, macOS instance: over 40 lines in ten minutes, each waking the session).
# It also slows this watch (`limited`): GitHub refused with "rate limit already exceeded" while its own counter still
# showed over 3000 of 5000 calls free, so the budget guard below, which reads that counter, never slowed anything.
RATE_RE='rate limit|abuse detection|HTTP 429|too many requests'   # the words ci-watch.sh reads (RL_RE)
limited=0
# "error connecting to" is what gh itself says without a connection (2026-12-27, macOS instance: 31 such lines, one per channel).
OUTAGE_RE='HTTP 5[0-9][0-9]|couldn.t respond to your request in time|Service Unavailable|Gateway Time-?out|Bad Gateway|i/o timeout|TLS handshake timeout|connection reset|forcibly closed|unexpected EOF|error connecting to|dial tcp|operation timed out|'"$RATE_RE"
OUT_FIRST=""
call() {
  local full="$1" kind="$2" since="$3" down rc err msg; shift 3
  down="$KDIR/${full/\//__}.$kind.down"
  GH_OUT=$("$@" 2>"$ERRF"); rc=$?
  if [[ $rc -eq 0 ]]; then
    if [[ -f "$down" ]]; then
      [[ "$(cat "$down" 2>/dev/null)" == github ]] || echo "NOTE: $full $kind readable again — its events since $since follow"
      rm -f "$down"
    fi
    return 0
  fi
  # Judged by the whole text, shown short: a call's address alone is up to 150 characters, and cut at 160 the reason
  # behind it ("TLS handshake timeout") was gone, so the outage was said per channel (2026-12-27).
  err=$(head -c 4000 "$ERRF" | tr '\r\n\t' '   ')
  msg=$(sed 's/?[^ "]*//' <<<"$err" | cut -c1-160)
  grep -qiE "$RATE_RE" <<<"$err" && limited=1   # every round, not only the first: the refusal goes on
  if [[ ! -f "$down" ]]; then
    [[ -n "${msg// /}" ]] || msg="gh exited $rc"
    if grep -qiE "$OUTAGE_RE" <<<"$err"; then
      echo github > "$down"
      [[ -n "$OUT_FIRST" ]] || OUT_FIRST="$full $kind: $msg"
    else
      echo "WATCH-ERROR $full $kind: $msg — its cursor stays at $since (said once until it reads again)"
      : > "$down"
    fi
  fi
  return 1
}

# outage_round: after each round. The outage is one state for every watch group of this machine (the groups run as
# separate processes over one state dir): $OUT_DIR holds one file per group with a GitHub-side failure open. The
# group that opens it says the one WATCH-ERROR line; the group that closes the last file says the one NOTE line.
OUT_DIR="$STATE_DIR/github-outage.d"
OUT_ME="$OUT_DIR/${REPO_ACTIVITY_TAG:-default}"
outage_round() {
  local n
  n=$(grep -lx github "$KDIR"/*.down 2>/dev/null | grep -ac .)
  if (( n > 0 )); then
    if mkdir "$OUT_DIR" 2>/dev/null; then
      echo "WATCH-ERROR GitHub unreachable or degraded — $n channel(s) fail on GitHub's side (first: ${OUT_FIRST:-?}); their cursors stay and their events follow when it answers again (one line per outage, not per channel)"
    fi
    echo "$n" > "$OUT_ME" 2>/dev/null
  elif [[ -f "$OUT_ME" ]]; then
    rm -f "$OUT_ME"
    rmdir "$OUT_DIR" 2>/dev/null && echo "NOTE: GitHub readable again — every channel that failed on its side reads again; their events since the outage follow"
  fi
  OUT_FIRST=""
  return 0
}

# feed <clone> <repo> <kind> <mode> <since> [VAR=value...]: GH_OUT through the filter; moves only
# this kind's cursor, and the group cursor (the seed of new pairs) to the newest of all.
feed() {
  local clone="$1" full="$2" kind="$3" mode="$4" since="$5" res; shift 5
  res=$(printf '%s' "$GH_OUT" | env "$@" "$PY" "$HERE/repo-activity-filter.py" "$mode" "$full" "$since" "$SELF" "$ONLY")
  KN="$since"
  emit "$clone" <<<"$res"
  if [[ "$KN" != "$since" ]]; then
    printf '%s\n' "$KN" > "$(kfile "$full" "$kind")"
    [[ "$KN" > "$NEWEST" ]] && NEWEST="$KN"
  fi
  return 0
}

# Comments in ascending creation order (asked for explicitly; GitHub's `since` filters on the LAST
# UPDATE, so an edited old comment comes back too and the filter drops it). Paged within the round up
# to WATCH_MAX_PAGES; a last page still full hands the rest to the next round (REPO_ACTIVITY_MORE).
# A failure on any page leaves the cursor untouched: the whole range is read again next round.
poll_comments() {  # <clone> <repo> <kind> <endpoint>
  local clone="$1" full="$2" kind="$3" ep="$4" since p=1 all="" n more=0
  since=$(since_of "$full" "$kind")
  while :; do
    # conditional: a 304 costs no budget (scripts/gh-conditional.py, 2026-12-08); a quiet round asks the same URL again
    call "$full" "$kind" "$since" "$PY" "$HERE/gh-conditional.py" "$ETAGS" "repos/$full/$ep?since=$since&sort=created&direction=asc&per_page=$PAGE&page=$p" || return 0
    all="$all$GH_OUT"$'\n'
    n=$(printf '%s' "$GH_OUT" | "$PY" -c 'import json, sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)')
    [[ "${n:-0}" -ge "$PAGE" ]] || break
    if [[ "$p" -ge "$MAX_PAGES" ]]; then more=1; break; fi
    p=$((p + 1))
  done
  GH_OUT="$all"
  feed "$clone" "$full" "$kind" comments "$since" REPO_ACTIVITY_MORE="$more"
}

# Review OBJECTS (an approval or "changes requested" without an inline comment reaches no comment
# endpoint). GraphQL over the pull requests of any state (a review on a merged PR counts as much as
# a comment there), most recently updated first, each with its last 30 reviews, PAGED down to the
# cursor: a page whose oldest PR changed at or before `since` ends it, and so does the last page.
# Measured 2026-12-10 on the macOS instance: with ONE page of 50 more than 50 PRs of the core repo
# had changed since the reviews cursor (it moves only on a new review), so every round said the cut
# (9 times in one day) and never read reviews on the rest. Cost ~1 GraphQL point a page (1 + 100
# connections / 100), at most WATCH_REVIEW_MAX_PAGES pages a round; a cut at that cap (or an empty
# page with a next one) holds the cursor and is said once until a round reads down to the cursor
# again. A failure on any page leaves the cursor.
REVIEW_QUERY='query($owner: String!, $name: String!, $n: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(first: $n, after: $after, orderBy: {field: UPDATED_AT, direction: DESC}) {
      pageInfo { hasNextPage endCursor }
      nodes { number updatedAt
        reviews(last: 30) { totalCount nodes { url state submittedAt body author { login } } } } } } }'

# A round that did NOT reach the cursor (the page cap, or an empty page that still has a next one)
# HOLDS the cursor at `since`: a review behind the cut can be older than every review read, so moving
# the cursor to the newest one read would bury it for good (Windows review of #933, probe: reviews on
# #1 and #60, one page of 50 - rv-060 never arrived). What a held round said is kept by URL in
# <repo>.reviews.seen and not said again; the first round that reaches the cursor moves it and
# clears the file.
poll_reviews() {  # <clone> <repo>
  local clone="$1" full="$2" since p=1 all="" info state held=0 cut seen
  local -a after=()
  since=$(since_of "$full" reviews)
  cut="$KDIR/${full/\//__}.reviews.cut"
  seen="$KDIR/${full/\//__}.reviews.seen"
  while :; do
    call "$full" reviews "$since" gh api graphql -f query="$REVIEW_QUERY" \
        -f owner="${full%%/*}" -f name="${full#*/}" -F n="$RPAGE" ${after[@]+"${after[@]}"} || return 0
    all="$all$GH_OUT"$'\n'
    # "<state> <endCursor>": more = a next page exists and this page's oldest PR changed after since;
    # empty = a next page exists but this page holds no PR (nothing to judge the cursor by); done.
    info=$(printf '%s' "$GH_OUT" | "$PY" -c 'import json, sys
try:
    c = json.load(sys.stdin)["data"]["repository"]["pullRequests"]
    pi, nodes = c.get("pageInfo") or {}, c.get("nodes") or []
    nxt = bool(pi.get("hasNextPage") and pi.get("endCursor"))
    old = min((n.get("updatedAt") or "" for n in nodes), default="")
    st = "empty" if nxt and not nodes else "more" if nxt and old > sys.argv[1] else "done"
    print(st, pi.get("endCursor") or "-")
except Exception:
    print("done -")' "$since")
    state=${info%% *}
    [[ "$state" == done ]] && break
    if [[ "$state" == empty ]]; then
      [[ -f "$cut" ]] || echo "WATCH-ERROR $full reviews: page $p came back empty while GitHub names a next one - reviews behind it are NOT read; the cursor stays at $since (said once until a round reads down to the cursor)"
      : > "$cut"; held=1
      break
    fi
    if [[ "$p" -ge "$RMAX" ]]; then
      [[ -f "$cut" ]] || echo "WATCH-ERROR $full reviews: more than $((RPAGE * RMAX)) pull requests changed since $since ($RMAX pages of $RPAGE read) - reviews on older-changed ones are NOT read; the cursor stays at $since, raise WATCH_REVIEW_MAX_PAGES (said once until a round reads down to the cursor)"
      : > "$cut"; held=1
      break
    fi
    after=(-f "after=${info#* }")
    p=$((p + 1))
  done
  if [[ $held -eq 0 && -f "$cut" ]]; then
    rm -f "$cut"
    echo "NOTE: $full reviews read down to the cursor again"
  fi
  GH_OUT="$all"
  feed "$clone" "$full" reviews reviews "$since" REPO_ACTIVITY_SEEN="$seen" REPO_ACTIVITY_HOLD="$held"
  [[ $held -eq 1 ]] || rm -f "$seen"
}

# Budget guard. Every machine of the operator polls under ONE account, and the API allows
# 5000 calls an hour per account (REST and GraphQL each). One round costs about three REST
# calls and three GraphQL calls per repo (open, merged, reviews; more REST only when comments
# fill a page); 3 instances x 14 repos x 60 s would be ~7800 an hour.
# So a short interval is safe only with a guard: below WATCH_RATE_FLOOR_PCT of either budget
# this watch sleeps WATCH_RATE_STRETCH times its interval until the budget recovers — said
# once when it slows, once when it is back. An unreadable answer stretches nothing.
FLOOR="${WATCH_RATE_FLOOR_PCT:-25}"
STRETCH="${WATCH_RATE_STRETCH:-5}"
slow=0
budget_pct() {  # lowest remaining share of the REST and GraphQL budgets, or "" if unreadable
  printf '%s' "$1" | "$PY" -c '
import json, sys
try:
    r = json.load(sys.stdin)["resources"]
    print(min(r[k]["remaining"] * 100 // max(r[k]["limit"], 1) for k in ("core", "graphql")))
except Exception:
    pass'
}

PARENT=$PPID
gh_down=0
# A run that died mid-outage leaves its file; it stays only while this group still has a channel down on GitHub's
# side (the outage goes on), else it goes - it must not silence the next outage.
if [[ -f "$OUT_ME" ]] && ! grep -qlx github "$KDIR"/*.down 2>/dev/null; then rm -f "$OUT_ME"; rmdir "$OUT_DIR" 2>/dev/null; fi
while true; do
  SINCE=$(tr -d '\r\n' < "$CURSOR")
  NEWEST="$SINCE"; limited=0
  # Reachability first: a watcher whose every call fails (auth expired, network gone) prints
  # nothing and looks exactly like a quiet one. Said once per outage, not every round.
  if ! RL=$(gh api rate_limit 2>/dev/null); then
    [[ $gh_down -eq 0 ]] && echo "WATCH-ERROR: gh cannot reach GitHub — this watch is BLIND until it can (repos: ${REPOS[*]})"
    gh_down=1
  else
    [[ $gh_down -eq 1 ]] && echo "NOTE: gh reachable again — events since $SINCE follow"
    gh_down=0
    for full in "${REPOS[@]}"; do
      clone="$CLONE_ROOT/${full#*/}"
      poll_comments "$clone" "$full" issue-comments issues/comments
      poll_comments "$clone" "$full" review-comments pulls/comments
      s=$(since_of "$full" open)
      call "$full" open "$s" gh pr list --repo "$full" --state open --limit 1000 \
          --json number,title,author,createdAt,headRefName,headRefOid,isDraft \
        && feed "$clone" "$full" open open "$s"
      s=$(since_of "$full" merged)
      call "$full" merged "$s" gh pr list --repo "$full" --state merged --limit "$PAGE" \
          --json number,title,mergedBy,mergedAt,headRefName \
        && feed "$clone" "$full" merged merged "$s" REPO_ACTIVITY_LIMIT="$PAGE"
      # Red CI runs — the standing net under the per-PR ci-watch. Measured 2026-10-13: five
      # pushes to PR branches in one session, four with a ci-watch armed, one without; that
      # run went red (runner never acquired) and the operator found it, because nothing
      # here looked at CI at all. A merge is a push to main, and main had no watcher either.
      s=$(since_of "$full" runs)
      call "$full" runs "$s" gh run list --repo "$full" --limit "$PAGE" \
          --json workflowName,event,headBranch,status,conclusion,createdAt,updatedAt,url \
        && feed "$clone" "$full" runs runs "$s" REPO_ACTIVITY_LIMIT="$PAGE"
      poll_reviews "$clone" "$full"
    done
    [[ "$NEWEST" != "$SINCE" ]] && echo "$NEWEST" > "$CURSOR"
    outage_round
    pct=$(budget_pct "$RL")
    if [[ -n "$pct" && "$pct" -lt "$FLOOR" ]]; then
      [[ $slow -eq 0 ]] && echo "NOTE: GitHub budget of this account at ${pct}% (floor ${FLOOR}%) — polling every $((INTERVAL * STRETCH)) s instead of ${INTERVAL} s until it recovers (repos: ${REPOS[*]})"
      slow=1
    elif [[ -n "$pct" && $slow -eq 1 ]]; then
      echo "NOTE: GitHub budget back at ${pct}% — polling every ${INTERVAL} s again"
      slow=0
    fi
  fi
  [[ "$INTERVAL" -eq 0 ]] && exit 0
  wait_s=$INTERVAL
  [[ $slow -eq 1 || $limited -eq 1 ]] && wait_s=$((INTERVAL * STRETCH))
  # A watcher outlives its session unless it checks: when the process that started it is
  # gone, exit (the EXIT trap frees the lock for the next arm).
  for (( slept = 0; slept < wait_s; slept += 5 )); do
    sleep 5 & wait $!   # backgrounded: a TERM is handled at once, not after the sleep
    kill -0 "$PARENT" 2>/dev/null || exit 0
  done
done
