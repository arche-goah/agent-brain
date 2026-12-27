#!/usr/bin/env bash
# ci-watch.sh — wait for CI on a PR or a ref (branch OR tag) and report the verdict.
#
# WHY this exists (measured 2026-08-14, two broken ad-hoc watchers in one session):
#   1. `gh run list --branch <tag>` NEVER matches a tag run — the filter is a branch
#      filter. The ad-hoc loop compared an empty field against "completed" and spun
#      forever; silence looked exactly like "still running" (invariant P-1: a checker
#      that misses its target reports success — here, its cousin: it reports nothing).
#   2. zsh does not word-split unquoted variables: `set -- $pair` kept repo and ref
#      glued together and every gh call 404'd — swallowed by 2>/dev/null, surfaced
#      as a wrong rc that was then misread. Errors here are NEVER silenced.
#   3. (2026-10-12) GitHub can leave a check-run at status=in_progress with a conclusion
#      already set; `gh pr checks` buckets it as pending forever. pr mode therefore
#      reads the head commit's check-runs and counts a check-run by its conclusion.
#   4. (2026-10-14) A branch ref MOVES while it is watched: eight merges to main in 35
#      minutes, one watch per merge; every CI run but the last was cancelled by its
#      successor, the watches followed the tip and ran out their 1800 s while the newest
#      run was still going — two ended UNKNOWN after 30 min, none said why. ref mode now
#      names a move, restarts its clock for the new commit (at most CI_WATCH_MOVES_MAX
#      moves, default 5, then UNKNOWN names the churn), reads a `cancelled` conclusion as
#      RED only while the ref still points at that commit (a cancelled run of a commit the
#      ref has left is superseded, not a verdict), and lists the runs of the commit itself
#      (`actions/runs?head_sha=`) instead of the newest 50 runs of the repo, which a busy
#      day pushed the watched commit out of.
#   5. (2026-10-19) Three sessions on one machine, one GitHub account: `gh pr checks`
#      answered "API rate limit already exceeded for user ID …" while `gh api rate_limit`
#      still showed thousands of requests free (GitHub's secondary limit). The watch
#      printed UNKNOWN and exited at once — blind from then on, with CI still running.
#      Every gh call now goes through `ghq`: a rate-limit answer (primary or secondary,
#      HTTP 403/429 with rate-limit wording) prints ONE `CI-WATCH BLOCKED` line per block,
#      waits (until the reset `gh api rate_limit` names for an exhausted resource, else
#      exponential backoff 60 s → 15 min with jitter) and resumes polling. The blocked
#      time EXTENDS the verdict deadline. A block longer than CI_WATCH_RL_CEILING
#      (default 7200 s: a primary window resets hourly, so two hours of block is not
#      weather) ends as UNKNOWN naming the duration.
#   7. (2026-10-28) A bound sha can be left behind: right after `gh pr update-branch` the PR's
#      headRefOid named the OLD head once; a watch bound to it with CI_WATCH_SHA would have
#      waited its full 3600 s for a head the PR had already moved past (stopped by hand). With
#      CI_WATCH_SHA set and the PR head elsewhere, the compare API (`compare/<bound>...<head>`)
#      is asked: status `ahead` = the bound sha is an ancestor of the head, the PR moved past
#      it — UNKNOWN at once, naming both shas and the head to re-arm with. Anything else (404:
#      the pushed sha is not visible yet; `diverged`/`behind`; unreadable) keeps today's wait.
#   8. (2026-10-28; point 7 is taken by core #197) The deadline is no verdict while a
#      check-run of the watched commit is still in_progress: it moves on poll by poll until
#      the run ends, up to CI_WATCH_RUN_CEILING (default 7200 s) after the oldest running
#      check-run started. Nothing running, nothing readable, or past the ceiling = UNKNOWN.
#  10. (2026-12-10, measured three times on the macOS instance in one release) `ref` judged the NEWEST run of
#      the ref - a push run - while the dispatched full run on the same head was the one that mattered, and
#      `gh run watch` returned at once on a run whose attempt 1 had failed and attempt 2 was queued. `run <id>`
#      waits on exactly that run, read from `actions/runs/<id>` (status and conclusion of its CURRENT attempt):
#      queued/in_progress/waiting = wait, completed = the verdict, a re-run = the new attempt is waited on.
#   9. (2026-11-28) An attached watch (point 6) replayed the owner's GREEN for the PREVIOUS head while the
#      pushed head's runs were queued. A GREEN/RED/UNKNOWN is taken over only when the sha it was measured for is the
#      PR's head (pr) or the ref's tip (ref) now; otherwise the attached call watches the current one itself.
# This script matches refs via the run's headBranch FIELD from JSON (works for tags
# and branches alike), enumerates every terminal state, and cannot end silently:
# exit 0 = all green · 1 = something failed/cancelled/timed out in CI · 2 = could
# not measure (no run appeared, bad repo, gh error, timeout) — 2 is loud on purpose,
# "unknown" must never be read as green · 3 = the repo has no Actions workflow at all,
# so there is nothing to wait for — also NOT green: whoever merges on it says so.
#
# Usage:
#   scripts/ci-watch.sh pr  <owner/repo> <pr-number> [timeout_s]
#   scripts/ci-watch.sh ref <owner/repo> <ref>       [timeout_s]   # branch or tag
#   scripts/ci-watch.sh run <owner/repo> <run-id>    [timeout_s]   # exactly that run, its current attempt
#   CI_WATCH_SHA=<pushed sha> scripts/ci-watch.sh pr …   # after a push: wait for THAT head
#   CI_WATCH_WAIT_ALL=1 scripts/ci-watch.sh pr …         # pr: no early red, wait for every check
#   A second call for the same target on this machine attaches to the first (point 6).
# Defaults: timeout 3600 s, poll every 15 s (override: CI_WATCH_POLL). Needs gh.
# The default must outlast the slowest job of the core's own CI: measured 2026-10-12,
# `portability (windows-latest)` ran 13m41s and 14m26s, plus queue time — the old 900 s
# ended a watch on a run that turned green minutes later (UNKNOWN, honest but useless).
# Raised 1800 -> 3600 s on 2026-10-26: since the CI runs every fixture suite on three systems a
# run takes about 36 min (Windows-bound); three watches after three merges that day all ended
# UNKNOWN at 1800 s on runs that were green. Start it with Bash run_in_background, NOT Monitor:
# the harness kills a Monitor after 30 min at most, so a Monitor watch cannot outlast such a run.
set -u

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, and the Microsoft Store ships a `python3` STUB that resolves in PATH but
# does not run — so probe by RUNNING it, never with `command -v` (measured 2026-08-14:
# a colleague brain had no working `python3`, every reader below returned empty and
# brain-update.sh printed DONE without having done anything).
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

# The gh form `-R|--repo <owner/repo>` (also `--repo=<owner/repo>`), anywhere after the mode, names the repo; the rest
# stays positional (2026-12-05, macOS instance: 25 refused calls in 23 sessions, 5 of the last 6 in this form - each a
# dead watch). A flag without a value is left in place, so the form check below still names it.
# `--pr <n>` and `--tag|--ref|--branch <ref>` name the mode and the target the same way (the replay found
# `--repo x --pr 24` and `--repo x --tag v0.2.0`).
ARGS=(); FLAG_REPO=""; FLAG_MODE=""; FLAG_TARGET=""
while (( $# )); do
  case "$1" in
    -R|--repo) if [[ -n "${2:-}" && "$2" != -* ]]; then FLAG_REPO="$2"; shift 2; continue; fi ;;
    --repo=*) FLAG_REPO="${1#--repo=}"; shift; continue ;;
    --pr) if [[ -n "${2:-}" && "$2" != -* ]]; then FLAG_MODE=pr; FLAG_TARGET="$2"; shift 2; continue; fi ;;
    --tag|--ref|--branch) if [[ -n "${2:-}" && "$2" != -* ]]; then FLAG_MODE=ref; FLAG_TARGET="$2"; shift 2; continue; fi ;;
  esac
  ARGS+=("$1"); shift
done
if [[ -n "$FLAG_MODE" ]]; then ARGS=("$FLAG_MODE" "$FLAG_TARGET" "${ARGS[@]+"${ARGS[@]}"}"); fi
# a bare PR number first (`<n> <owner/repo>`, `<n> --repo <owner/repo>`) is the pr mode (the replay's next form)
if [[ "${ARGS[0]:-}" =~ ^[0-9]+$ ]]; then ARGS=(pr "${ARGS[@]+"${ARGS[@]}"}"); fi
if [[ -n "$FLAG_REPO" && "${#ARGS[@]}" -ge 1 ]]; then REST=("${ARGS[@]+"${ARGS[@]}"}"); unset "REST[0]"; ARGS=("${ARGS[0]}" "$FLAG_REPO" "${REST[@]+"${REST[@]}"}"); fi
set -- "${ARGS[@]+"${ARGS[@]}"}"
MODE="${1:-}"; REPO="${2:-}"; TARGET="${3:-}"; TIMEOUT="${4:-3600}"
POLL="${CI_WATCH_POLL:-15}"

usage() { echo "usage: ci-watch.sh pr|ref|run <owner/repo> <pr-number|ref|run-id> [timeout_s]" >&2; exit 2; }
[[ "$MODE" == "pr" || "$MODE" == "ref" || "$MODE" == "run" ]] || usage
[[ -n "$REPO" && -n "$TARGET" ]] || usage
# The swapped pr form `pr <number> <owner/repo>` is unambiguous, so it is read, not refused (2026-11-11: the
# third wrong order in two weeks - 10-27, twice on 11-11 - each a dead watch and a restart). Said on stderr.
if [[ "$MODE" == "pr" && "$REPO" =~ ^[0-9]+$ && "$TARGET" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "ci-watch: read as: pr $TARGET $REPO (usage is pr <owner/repo> <number>)" >&2
  T_SWAP="$REPO"; REPO="$TARGET"; TARGET="$T_SWAP"
fi
# The form is checked here, not by the first gh call (2026-10-27: `pr 33 --repo x` took 33 as the
# repo and `--repo` as the PR and died later on an unbound variable instead of naming the usage).
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "ci-watch: '$REPO' is not <owner/repo>" >&2; usage; }
[[ "$MODE" != "pr" || "$TARGET" =~ ^[0-9]+$ ]] || { echo "ci-watch: '$TARGET' is not a PR number" >&2; usage; }
[[ "$MODE" != "run" || "$TARGET" =~ ^[0-9]+$ ]] || { echo "ci-watch: '$TARGET' is not a run id" >&2; usage; }
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] || { echo "ci-watch: timeout '$TIMEOUT' is not a number of seconds" >&2; usage; }

# --- one watch per target on this machine (point 6, 2026-10-26) ---------------------------
# Several sessions and agents on one machine and one GitHub account each armed their own watch
# on the same PR or ref (2026-10-19: three duplicate main watchers, up to ~15 ci-watch at once —
# the account's secondary rate limit). Point 5 waits a block out; this keeps the block from
# coming: a second call with the same mode, repo, target and CI_WATCH_SHA ATTACHES to the
# running watch — it reads the owner's result file, never GitHub, and ends with the owner's
# lines and exit code. A dead owner leaves its directory behind; the next call takes it over.
# The lock lives under $HOME (a session's TMPDIR can be private to it). CI_WATCH_SHARE=0 = off.
if [[ -z "${CI_WATCH_SHARED_CHILD:-}" && "${CI_WATCH_SHARE:-1}" != 0 ]]; then
  LOCKROOT="${CI_WATCH_LOCK_DIR:-$HOME/.cache/ci-watch}"
  L="$LOCKROOT/$(printf '%s|%s|%s|%s' "$MODE" "$REPO" "$TARGET" "${CI_WATCH_SHA:-}" | cksum | tr -c '0-9\n' '-')"
  mkdir -p "$LOCKROOT" 2>/dev/null
  alive() { [[ -n "$1" ]] && kill -0 "$1" 2>/dev/null; }
  replay() { cat "$L/out" 2>/dev/null; cat "$L/err" >&2 2>/dev/null; exit "$(cat "$L/rc")"; }
  # Point 9 (2026-11-28, measured on the macOS instance): a watch armed right after a push attached to a watch
  # another session had started on the same PR earlier and replayed its `GREEN — 14 checks` while the pushed
  # head's runs were still queued - the owner's verdict was for the PREVIOUS head. A GREEN, RED or UNKNOWN is taken over
  # only when the sha it was measured for ($L/sha, written by the owner) is the target's sha now - the PR's head
  # (pr mode) or the commit the ref points at (ref mode: the owner judged the tip it last read, and a ref moves);
  # otherwise (another sha, none recorded, unreadable) this call watches the current one itself.
  verdict_is_current() {   # returns 0 = replay; else it does not return (watches on its own)
    local rc judged head what
    # GREEN, RED and UNKNOWN are each about one head or tip; NO-CI (3) is about the repo and is replayed as is
    rc=$(cat "$L/rc"); [[ "$rc" == 0 || "$rc" == 1 || "$rc" == 2 ]] || return 0
    judged=$(cat "$L/sha" 2>/dev/null)
    if [[ "$MODE" == pr ]]; then
      head=$(gh pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid 2>/dev/null); what="PR #$TARGET head"
    elif [[ "$MODE" == run ]]; then
      head=$(gh api "repos/$REPO/actions/runs/$TARGET" --jq '"attempt-\(.run_attempt)"' 2>/dev/null); what="run $TARGET"
    else
      head=$(gh api "repos/$REPO/commits/$TARGET" --jq .sha 2>/dev/null); what="ref '$TARGET'"
    fi
    [[ -n "$judged" && "$head" == "$judged" ]] && return 0
    echo "CI-WATCH SHARED: that watch's verdict was measured for ${judged:-(no sha recorded)}, $what is now ${head:-(unreadable)} — not taken over, watching it here"
    # pr mode binds the own watch to that head; ref mode judges the commit the ref points at on each poll (point 4)
    [[ "$MODE" == pr && "$head" =~ ^[0-9a-f]{7,40}$ ]] && export CI_WATCH_SHA="$head"
    CI_WATCH_SHARED_CHILD=1 exec bash "$0" "$@"
  }
  if ! mkdir "$L" 2>/dev/null; then
    owner=$(cat "$L/pid" 2>/dev/null)
    # An owner between its `mkdir` and its pid write has no pid yet - not a dead one. Removing its directory then
    # made two owners, the second one's `mv rc.tmp` failed (measured 2026-12-05 on a Linux runner: "mv: cannot stat
    # .../rc.tmp", the ref-control fixture red, green on the re-run). Give a fresh directory up to 2 s to name its pid.
    for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -n "$owner" ]] && break; sleep 0.2; owner=$(cat "$L/pid" 2>/dev/null); done
    if alive "$owner"; then
      echo "CI-WATCH SHARED: a watch for $REPO $MODE $TARGET already runs on this machine (pid $owner) — waiting for its verdict instead of polling GitHub"
      while alive "$owner" && [[ ! -f "$L/rc" ]]; do sleep "$POLL"; done
      [[ -f "$L/rc" ]] && verdict_is_current "$@" && replay
    fi
    rm -rf "$L"
    mkdir "$L" 2>/dev/null || exec bash "$0" "$@"   # another call took it over first: attach to that one
  fi
  echo $$ > "$L/pid"
  { CI_WATCH_SHARED_CHILD=1 CI_WATCH_VERDICT_SHA_FILE="$L/sha" bash "$0" "$@" 2>"$L/err"; echo $? > "$L/rc.tmp"; } | tee "$L/out"
  cat "$L/err" >&2
  mv "$L/rc.tmp" "$L/rc"
  exit "$(cat "$L/rc")"
fi

start=$(date +%s)
deadline=$(( start + TIMEOUT ))
warned_no_run=0
ref_polls=0
ref_warned=""
REF_WARN_EVERY=${CI_WATCH_REF_WARN_EVERY:-10}
[[ "$REF_WARN_EVERY" =~ ^[1-9][0-9]*$ ]] || REF_WARN_EVERY=10   # 0 or a non-number: the default (a modulo by 0 printed an error each poll)
# An unparseable gh reply is a transient of the run being registered (measured 2026-10-10:
# 'no checks yet' on one poll, unparseable on the next, 11 green checks a round later).
# One or two such polls are a wait; three in a row are a verdict (UNKNOWN).
unparsed=0
UNPARSED_MAX=${CI_WATCH_UNPARSED_MAX:-3}
gh_fail=0
# ref mode: the commit the ref pointed at on the previous poll, and how often it moved.
last_sha=""
moves=0
MOVES_MAX=${CI_WATCH_MOVES_MAX:-5}

# An UNKNOWN is handed on under the same rule as a GREEN or RED (point 9): it names the sha it was reached on -
# the PR's head or the ref's tip. Read with plain gh, not ghq: an UNKNOWN can come out of ghq itself (a rate-limit
# ceiling), and a wait there would only delay the exit. Nothing readable = nothing recorded = an attached call
# watches on its own.
record_unknown_sha() {
  [[ -n "${CI_WATCH_VERDICT_SHA_FILE:-}" ]] || return 0
  local s=""
  if [[ "$MODE" == pr ]]; then s=$(gh pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid 2>/dev/null)
  elif [[ "$MODE" == run ]]; then s=${run_attempt:+attempt-$run_attempt}
  else s=${last_sha:-$(gh api "repos/$REPO/commits/$TARGET" --jq .sha 2>/dev/null)}; fi
  [[ "$s" =~ ^[0-9a-f]{7,40}$|^attempt-[0-9]+$ ]] && printf '%s\n' "$s" > "$CI_WATCH_VERDICT_SHA_FILE"
  return 0
}
fail_unknown() { record_unknown_sha; echo "CI-WATCH UNKNOWN: $*" >&2; exit 2; }
# Point 9: the sha a GREEN or RED was measured for, for a watch that attaches to this one. $1 = the sha (ref mode:
# the tip the verdict's runs belong to); none given = the PR's head read now (a pr-mode red is judged on the head
# the checks above were just read for).
record_verdict_sha() {
  [[ -n "${CI_WATCH_VERDICT_SHA_FILE:-}" ]] || return 0
  local s="${1:-}"
  if [[ -z "$s" ]] && ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid; then s=$gh_out; fi
  printf '%s\n' "$s" > "$CI_WATCH_VERDICT_SHA_FILE"
}

# --- rate limit (header, point 5) ----------------------------------------------------
# ghq <gh args…> runs gh in THIS shell (never inside $(…), so the deadline extension
# survives) and sets gh_out (stdout), gh_err (stderr), gh_rc. A rate-limit answer is
# never returned to the caller: ghq waits it out and asks again.
RL_BASE=${CI_WATCH_RL_BACKOFF:-60}       # first secondary backoff, seconds
RL_MAX=${CI_WATCH_RL_BACKOFF_MAX:-900}   # backoff cap
RL_CEILING=${CI_WATCH_RL_CEILING:-7200}  # a block longer than this is a verdict (UNKNOWN)
RL_MARGIN=${CI_WATCH_RL_MARGIN:-5}       # slack after a primary reset
RL_RE='rate limit|abuse detection|HTTP 429|too many requests'
rl_since=0; rl_step=0
GH_ERR=$(mktemp "${TMPDIR:-/tmp}/ci-watch-err.XXXXXX") || fail_unknown "mktemp failed"
# The verdict carries its own next move (root-cause review 2026-12-22: a session read the verdict, reported it and ended
# the turn with its next step still open). A line in the result, no hold; an attached watch replays it with the rest.
trap 'rc=$?; rm -f "$GH_ERR"; [[ $rc -gt 1 ]] || echo "next: this watch is over - go on with the next open step now, the verdict alone ends no turn"' EXIT
gh_out=""; gh_err=""; gh_rc=0

fmt_time() { date -d "@$1" '+%H:%M:%S %Z' 2>/dev/null || date -r "$1" '+%H:%M:%S %Z' 2>/dev/null || echo "epoch $1"; }

rl_wait() {
  local now wait reset how
  now=$(date +%s)
  if (( rl_since > 0 && now - rl_since >= RL_CEILING )); then
    fail_unknown "rate-limited for $(( now - rl_since ))s on $REPO $TARGET (ceiling ${RL_CEILING}s) — no CI verdict was read (do NOT read as green)"
  fi
  # An exhausted primary resource names its own reset; anything else is the secondary limit.
  reset=$(gh api rate_limit --jq '[.resources.core, .resources.graphql] | map(select(.remaining == 0) | .reset) | max // empty' 2>/dev/null)
  if [[ "$reset" =~ ^[0-9]+$ ]]; then
    wait=$(( reset > now ? reset - now : 0 )); wait=$(( wait + RL_MARGIN )); how="primary limit exhausted, reset"
  else
    wait=$(( RL_BASE << rl_step ))
    (( wait < RL_MAX )) && rl_step=$(( rl_step + 1 ))
    (( wait > 0 )) && wait=$(( wait + RANDOM % (wait / 4 + 1) ))
    (( wait > RL_MAX )) && wait=$RL_MAX
    how="secondary limit, backoff"
  fi
  local start_b=$rl_since left
  (( start_b == 0 )) && start_b=$now
  left=$(( start_b + RL_CEILING - now ))   # never sleep past the ceiling
  (( left < 0 )) && left=0
  (( wait > left )) && wait=$left
  if (( rl_since == 0 )); then
    rl_since=$now
    echo "CI-WATCH BLOCKED: GitHub API rate limit — waiting until $(fmt_time $(( now + wait ))) (${wait}s, $how; blocked time extends the deadline)"
  else
    echo "ci-watch: still rate-limited after $(( now - rl_since ))s — next try in ${wait}s ($how)" >&2
  fi
  sleep "$wait"
  deadline=$(( deadline + wait ))
}

# A transport failure is weather, not a verdict (2026-10-27: `pr 157` ended UNKNOWN on one
# "TLS handshake timeout" while its CI kept running). ghq retries it a poll later, up to
# CI_WATCH_NET_MAX in a row (default 5); the waited time extends the deadline like a block.
NET_RE='TLS handshake timeout|i/o timeout|connection reset|forcibly closed|connection refused|unexpected EOF|no such host|context deadline exceeded|error connecting to|dial tcp|operation timed out|HTTP 50[234]'
NET_MAX=${CI_WATCH_NET_MAX:-5}
net_fails=0
ghq() {
  while :; do
    gh_out=$(gh "$@" 2>"$GH_ERR"); gh_rc=$?
    gh_err=$(cat "$GH_ERR" 2>/dev/null)
    if (( gh_rc != 0 )) && grep -qiE "$RL_RE" <<<"$gh_out$gh_err"; then rl_wait; continue; fi
    if (( gh_rc != 0 )) && grep -qiE "$NET_RE" <<<"$gh_err" && (( net_fails < NET_MAX )); then
      net_fails=$(( net_fails + 1 ))
      echo "ci-watch: network error ($(grep -oiE "$NET_RE" <<<"$gh_err" | head -1)), try $net_fails of $NET_MAX — again in ${POLL}s" >&2
      sleep "$POLL"; deadline=$(( deadline + POLL )); continue
    fi
    (( gh_rc == 0 )) && net_fails=0
    if (( rl_since > 0 )); then
      echo "ci-watch: rate-limit block over after $(( $(date +%s) - rl_since ))s — polling resumed" >&2
      rl_since=0; rl_step=0
    fi
    return "$gh_rc"
  done
}

# A PR with a merge conflict gets NO pull_request run at all: GitHub cannot build the
# merge ref, so it creates nothing — no error, no message. "Zero checks" is therefore
# the same visible state as a dead CI, an exhausted quota or a workflow filter; one
# command separates them. Measured 2026-09-02: repo-outage and account-quota were both
# diagnosed AND published for a PR that simply read mergeable=CONFLICTING — while the
# mechanism sat documented in an instance memory since 08-13 and was not recalled.
# That is why this check lives in the TOOL: the verdict arrives with the diagnosis.
#
# ⚠ The field itself lies right after a push: GitHub recomputes mergeability lazily,
# and a read taken immediately after a rebase/force-push returns the OLD state
# (measured 2026-09-02, both directions: MERGEABLE right before a 405 conflict, and
# CONFLICTING right after the fixing force-push). One read is therefore not a
# measurement — the verdict requires TWO consecutive CONFLICTING reads a poll apart.
conflict_seen=0
warned_view_fail=0
pr_conflicting_check() {
  local m
  ghq pr view "$TARGET" -R "$REPO" --json mergeable --jq .mergeable; m=$gh_out
  if (( gh_rc != 0 )); then
    # Fail-open by design (the deadline still ends the watch honestly), but not
    # silently — otherwise "gh broke" reads exactly like "no conflict".
    if (( warned_view_fail == 0 )); then
      echo "ci-watch: could not read mergeable for PR #$TARGET (gh error) — conflict check is flying blind this round" >&2
      warned_view_fail=1
    fi
    return 0
  fi
  if [[ "$m" == "CONFLICTING" ]]; then
    if (( conflict_seen )); then
      echo "CI-WATCH UNKNOWN: $REPO PR #$TARGET is CONFLICTING (two consecutive reads) — either GitHub creates no pull_request run for it at all (zero checks), or the checks you see are GREEN BUT STALE, computed before the base changed. Both mean the same thing: not mergeable, and no re-trigger helps — rebase the branch, then re-arm." >&2
      record_unknown_sha
      exit 2
    fi
    conflict_seen=1
    echo "ci-watch: PR #$TARGET reads CONFLICTING — re-checking next round (the field is stale right after a push)" >&2
  else
    conflict_seen=0
  fi
}

# "No checks / no run" is also what a repo WITHOUT any workflow shows, forever — the watch
# then waited its whole timeout (measured 2026-10-11: 900 s on a private repo with no
# .github/workflows, while a merge guard demanded the watch). Asked once, on the first empty
# round: zero workflows ends the watch at once with its own verdict. Any other answer
# (a count, an error, an unreadable reply) keeps waiting — only an explicit 0 is proof.
noci_probed=0
no_ci_check() {
  (( noci_probed )) && return 0
  (( conflict_seen )) && return 0       # a pending conflict verdict goes first
  noci_probed=1
  local n
  ghq api "repos/$REPO/actions/workflows" --jq .total_count || return 0
  n=$gh_out
  if [[ "$n" == "0" ]]; then
    echo "CI-WATCH NO-CI: $REPO has no Actions workflow — nothing to wait for (not green)"
    exit 3
  fi
  # Workflows exist, zero checks: a PR from a FORK runs them only after a maintainer approves (2026-11-15,
  # measured on the macOS instance: a marketplace pin PR from a fork, `on: pull_request` workflow, 0 runs for
  # its head - the watch would have waited out its whole timeout for a run that does not start by itself).
  [[ "$MODE" == pr ]] || return 0
  ghq pr view "$TARGET" -R "$REPO" --json isCrossRepository --jq .isCrossRepository || return 0
  if [[ "$gh_out" == "true" ]]; then
    fail_unknown "PR #$TARGET on $REPO comes from a fork and has zero checks: its workflows wait for a maintainer's approval or never run — no CI verdict will arrive by waiting (not green). Push the branch into $REPO and open the PR from there, or approve the run"
  fi
}

# Point 11 (2026-12-12): ref mode on a ref NO workflow runs for. Measured on the macOS instance: a push to a
# feature branch without a PR (`on: push` lists only main, train/next and v* tags) started no run, and the watch
# waited 54 min with no verdict until it was stopped by hand; a second instance waited 15 min the same way. Once,
# at the first "no run yet", read the trigger of every active workflow at the watched commit: when none can start a
# run for the ref (no push filter that matches it, no workflow_run/schedule/dispatch counted - they are not started
# by this push) and no open PR has the ref as head, no run comes and the watch ends at once. Anything it cannot read
# or parse (an API error, a YAML form beyond the simple ones, a paths filter) counts as "a run may come": the old
# wait stays the default.
trigger_probed=0
ref_trigger_check() {
  (( trigger_probed )) && return 0
  trigger_probed=1
  [[ "$MODE" == ref && -n "${sha:-}" ]] || return 0
  ghq api "repos/$REPO/actions/workflows" --jq '[.workflows[] | select(.state == "active") | .path] | join("\n")' || return 0
  local paths=$gh_out p files="" n=0 tmpd   # no array: OS-22 (bash 3.2, set -u)
  [[ -n "$paths" ]] || return 0
  ghq pr list -R "$REPO" --head "$TARGET" --state open --json number --jq length || return 0
  [[ "$gh_out" == 0 ]] || return 0
  # A dynamic workflow (dynamic/github-code-scanning/codeql, dynamic/dependabot/...: GitHub's own, no file) has no
  # trigger to read; GitHub starts them on the default branch, on PRs and by schedule. On the default branch a run may
  # come; on any other branch without a PR it does not (measured 2026-12-12 on the core: 3 of 7 active workflows are
  # dynamic, their contents read 404).
  ghq api "repos/$REPO" --jq .default_branch || return 0
  local default=$gh_out
  tmpd=$(mktemp -d) || return 0
  while IFS= read -r p; do   # one workflow path per line (OS-10: no word splitting over a list)
    if [[ "$p" == dynamic/* ]]; then
      [[ "$TARGET" == "$default" ]] && { rm -rf "$tmpd"; return 0; }
      continue
    fi
    if ! ghq api "repos/$REPO/contents/$p?ref=$sha" --jq .content; then
      # a push runs the workflow files of the pushed commit: one that commit does not have starts nothing (measured
      # 2026-12-12: mutation-probe.yml, added on main after the feature branch was cut, reads 404 at the branch tip)
      [[ "$gh_err" == *"HTTP 404"* ]] && continue
      rm -rf "$tmpd"; return 0
    fi
    printf '%s' "$gh_out" > "$tmpd/$n.b64"; files="$files $p"; n=$(( n + 1 ))
  done <<< "$paths"
  local why
  why=$("$PY" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-watch-triggers.py" "$TARGET" "$tmpd" $files 2>/dev/null)  # workflow paths carry no spaces
  rm -rf "$tmpd"
  [[ -n "$why" ]] || return 0
  fail_unknown "no run can come for ref '$TARGET' on $REPO: no active workflow has a push trigger that matches it ($why) and no open PR has it as head - nothing to wait for (not green). Open a PR for the branch, or watch the PR instead"
}

# A check-run can be FINISHED while its status still says in_progress: measured 2026-10-12
# on a suite PR, check-run `release-preflight` read status=in_progress, conclusion=success,
# completed_at set — the workflow run was completed/success, GitHub never flipped the
# check-run's status. `gh pr checks` derives its bucket from the status and reported
# `pending` for good; the watch waited out its whole timeout and ended UNKNOWN on an
# all-green PR, and no timeout reaches a check that never flips. The conclusion is the
# fact: a check-run with a non-null conclusion is finished whatever its status says. So
# while `pr checks` reports pending entries, the head commit's check-runs are read and
# every pending entry that names a check-run WITH a conclusion is recounted by that
# conclusion; a pending entry without a check-run (a commit status) or whose check-run
# has no conclusion yet keeps its bucket. Any unreadable answer on the way leaves the
# counts as they were — the fallback is to keep waiting, never to turn green.
# Green checks are only the jobs GitHub has LISTED so far. A workflow run that has started
# but not yet created its jobs contributes no check at all — measured 2026-10-16 on a core
# PR: the fast CodeQL run finished with 4 green checks while the main workflow run (created
# 52 s before the verdict, status in_progress, ten jobs queued) had no check listed yet;
# the watch said GREEN. So before GREEN, the head commit's workflow RUNS are read: any run
# that is not completed means no verdict yet. An unreadable answer keeps the old behaviour
# (the listed checks decide) — the deadline still bounds every wait.
# A watch armed right after a push reads the PREVIOUS head: for some seconds GitHub still
# reports the old headRefOid and the old commit's checks. Measured 2026-10-16 on a core PR:
# a merge of main into the branch was pushed, the watch was armed in the same turn and said
# `GREEN — 14 checks` within a minute, all 14 of them the old head's; the new head's runs
# were all pending. CI_WATCH_SHA=<the pushed commit> (full or short) closes it: until the
# PR's head is that commit, nothing counts. Without it the behaviour is unchanged.
EXPECTED_SHA="${CI_WATCH_SHA:-}"
warned_expected=0
pr_head_not_yet_expected() {   # exit 0 = the PR does not show the expected head yet
  [[ -n "$EXPECTED_SHA" ]] || return 1
  local head
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || return 0
  head=$gh_out
  [[ "$head" == "$EXPECTED_SHA"* ]] && return 1
  # Header point 7: the PR moved PAST the bound sha (it is an ancestor of the head) = it will
  # never come back to it; say so now instead of waiting out the deadline.
  if [[ "$head" =~ ^[0-9a-f]{7,40}$ ]] \
     && ghq api "repos/$REPO/compare/$EXPECTED_SHA...$head" --jq .status && [[ "$gh_out" == ahead ]]; then
    fail_unknown "bound sha ${EXPECTED_SHA:0:7} is superseded — PR #$TARGET head is now ${head:0:7} (the bound sha is its ancestor); re-arm with that head: CI_WATCH_SHA=$head"
  fi
  if (( warned_expected == 0 )); then
    echo "ci-watch: PR #$TARGET still shows head ${head:0:7}, waiting for ${EXPECTED_SHA:0:7}" >&2
    warned_expected=1
  fi
  return 0
}

# The same race without CI_WATCH_SHA, second incident (2026-10-19, a core PR): armed right after
# a push, the watch said `RED — 4 failing/cancelled` — the PREVIOUS run's checks; a minute later
# the new head stood on pending. The pushed commit is visible at once on the branch ref (a push
# writes it), while the PR's headRefOid follows asynchronously — so before ANY verdict, green or
# red, the PR head is compared with its branch tip: different = the PR has not caught up, the
# checks it lists belong to an older commit, wait. One extra read per verdict, none per poll.
# An unreadable answer (gh error, a deleted head branch after a merge, an old stub) does not
# block: the behaviour is then the one before this check, and the deadline still bounds it.
warned_behind=0
pr_head_behind_branch() {   # exit 0 = the PR's head is not yet its branch tip
  local head branch repo tip
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid,headRefName,headRepository,headRepositoryOwner \
      --jq '[.headRefOid, .headRefName, .headRepositoryOwner.login + "/" + .headRepository.name] | @tsv' || return 1
  IFS=$'\t' read -r head branch repo <<<"$gh_out"
  [[ "$head" =~ ^[0-9a-f]{40}$ && -n "$branch" && "$repo" == */?* ]] || return 1
  ghq api "repos/$repo/git/ref/heads/$branch" --jq .object.sha || return 1
  tip=$gh_out
  [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ "$tip" == "$head" ]] && return 1
  if (( warned_behind == 0 )); then
    echo "ci-watch: PR #$TARGET still shows head ${head:0:7}, its branch is already at ${tip:0:7}" \
         "(a push the PR has not caught up with) — its listed checks are the old head's; waiting" >&2
    warned_behind=1
  fi
  return 0
}

# An unreadable answer here is NOT "no run open" (weak-checks run 2026-11-29, S23: a gh error read as green). It is
# a wait, named once; OPEN_UNREADABLE_MAX unreadable reads in a row end as a named UNKNOWN, never as GREEN.
warned_open_run=0
open_unreadable=0
OPEN_UNREADABLE_MAX="${CI_WATCH_OPEN_UNREADABLE_MAX:-3}"
open_run_unreadable() {
  open_unreadable=$(( open_unreadable + 1 ))
  if (( open_unreadable >= OPEN_UNREADABLE_MAX )); then
    fail_unknown "listed checks on PR #$TARGET are green, but whether a workflow run of the head is still open was unreadable $open_unreadable polls in a row (${1}) — not green"
  fi
  echo "ci-watch: open runs of the head of PR #$TARGET unreadable (${1}), read $open_unreadable of $OPEN_UNREADABLE_MAX — waiting, not green" >&2
  return 0
}
pr_run_still_open() {   # exit 0 = a run of the head commit is still open, or unreadable (wait)
  local sha open
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || { open_run_unreadable "head read failed"; return 0; }
  sha=$gh_out
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || { open_run_unreadable "head '${sha:0:20}' is no sha"; return 0; }
  ghq api "repos/$REPO/actions/runs?head_sha=$sha&per_page=100" \
      --jq '[.workflow_runs[] | select(.status != "completed")] | length' || { open_run_unreadable "runs read failed"; return 0; }
  open=$gh_out
  [[ "$open" =~ ^[0-9]+$ ]] || { open_run_unreadable "runs answer '${open:0:20}' is no count"; return 0; }
  open_unreadable=0
  (( open > 0 )) || return 1
  if (( warned_open_run == 0 )); then
    echo "ci-watch: listed checks on PR #$TARGET are green, but $open workflow run(s) of the" \
         "head commit are still open (jobs not listed yet) — waiting" >&2
    warned_open_run=1
  fi
  return 0
}

# Green also needs the repo's main workflow to have RUN on the head. Measured 2026-10-31 on a core
# PR: the branch conflicted with main, GitHub created no `pull_request` run of `CI` at all, the
# four fast CodeQL checks were green, and the watch said `GREEN — 4 checks` — mergeable still read
# UNKNOWN right after the PR was opened, so the two-read conflict check above never fired. The
# absence of the workflow was read as green. CI_WATCH_REQUIRE_WORKFLOW names that workflow
# (default `CI`; empty = off). It counts only where the repo HAS an active workflow of that name,
# so a repo without one is untouched; every unreadable answer leaves the old verdict. A missing
# run is a wait for REQUIRE_MAX polls (GitHub creates the run seconds after the push), then a
# named UNKNOWN.
REQUIRE_WF="${CI_WATCH_REQUIRE_WORKFLOW-CI}"
REQUIRE_MAX="${CI_WATCH_REQUIRE_MAX:-3}"
REQUIRE_GRACE="${CI_WATCH_REQUIRE_GRACE:-600}"   # seconds a MERGEABLE PR may wait for its run (late start)
require_missing=0
require_first=0
pr_required_run_missing() {   # exit 0 = the named workflow exists but has no run on the head
  local sha have runs
  [[ -n "$REQUIRE_WF" ]] || return 1
  ghq api "repos/$REPO/actions/workflows?per_page=100" \
      --jq "[.workflows[] | select(.state == \"active\" and .name == \"$REQUIRE_WF\")] | length" || return 1
  have=$gh_out
  [[ "$have" =~ ^[0-9]+$ ]] && (( have > 0 )) || return 1
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || return 1
  sha=$gh_out
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || return 1
  ghq api "repos/$REPO/actions/runs?head_sha=$sha&per_page=100" \
      --jq "[.workflow_runs[] | select(.name == \"$REQUIRE_WF\")] | length" || return 1
  runs=$gh_out
  [[ "$runs" =~ ^[0-9]+$ ]] || return 1
  if (( runs > 0 )); then require_missing=0; return 1; fi
  # A MERGEABLE PR whose run is merely late is a wait, not a verdict. Measured 2026-11-10 on agent-brain #478: the
  # PR was opened 15:24:37, `CI` and `text-leaks` started 15:28:48; three reads had already said UNKNOWN and blamed a
  # conflict while `mergeable` read MERGEABLE. A real conflict is read by the two-read check above, not here.
  local mergeable now
  if ghq pr view "$TARGET" -R "$REPO" --json mergeable --jq .mergeable; then mergeable=$gh_out; else mergeable=UNKNOWN; fi
  now=$(date +%s)
  (( require_first > 0 )) || require_first=$now
  if [[ "$mergeable" == MERGEABLE ]] && (( now - require_first < REQUIRE_GRACE )); then
    echo "ci-watch: PR #$TARGET is mergeable, workflow '$REQUIRE_WF' has no run on head ${sha:0:7} yet ($(( now - require_first )) s of ${REQUIRE_GRACE} s grace) — GitHub can start it minutes late, waiting" >&2
    return 0
  fi
  require_missing=$((require_missing + 1))
  if (( require_missing >= REQUIRE_MAX )); then
    fail_unknown "$REPO PR #$TARGET — the listed checks are green, but workflow '$REQUIRE_WF' has no run on head ${sha:0:7} ($require_missing reads, mergeable: $mergeable). GitHub may still start it late, or starts none for a branch that conflicts with its base or a workflow it skipped: look at the PR's checks, then re-arm. Not green."
  fi
  echo "ci-watch: PR #$TARGET has no run of workflow '$REQUIRE_WF' on head ${sha:0:7} yet (read $require_missing of $REQUIRE_MAX) — waiting" >&2
  return 0
}

warned_stale=0
stale_checkrun_recount() {   # reads $json, may lower $pending and raise $bad
  local sha cr recount stale
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || return 0
  sha=$gh_out
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || return 0
  ghq api "repos/$REPO/commits/$sha/check-runs?per_page=100" \
      --jq '[.check_runs[] | {name: .name, conclusion: .conclusion}]' || return 0
  cr=$gh_out
  recount=$("$PY" -c '
import json, sys
checks = json.load(sys.stdin)
try:
    runs = {r.get("name"): r.get("conclusion") for r in json.loads(sys.argv[1])}
except Exception:
    runs = {}
pending = bad = stale = 0
for c in checks:
    b = c.get("bucket")
    if b in ("fail", "cancel"):
        bad += 1
    elif b == "pending":
        concl = runs.get(c.get("name"))
        if concl is None:
            pending += 1          # no check-run, or one that is genuinely still running
        else:
            stale += 1
            if concl not in ("success", "skipped", "neutral"):
                bad += 1
print(pending, bad, stale)
' "$cr" <<<"$json" 2>/dev/null) || return 0
  read -r pending bad stale <<<"$recount"
  if (( stale > 0 && warned_stale == 0 )); then
    echo "ci-watch: $stale check-run(s) on PR #$TARGET carry a conclusion while their status" \
         "still says in_progress (GitHub left the status stale) — counting them by conclusion" >&2
    warned_stale=1
  fi
}

# The head check above compares the PR's head with its branch tip. Both can already name the
# pushed commit while `pr checks` still lists the PREVIOUS commit's checks: measured 2026-10-25
# on a suite PR — a watch armed right after a fix push said `RED — 2 failing/cancelled`, the
# old head's two red jobs; the pushed head never had any run but one green one. So before a
# red verdict the head commit's own check-runs are read: the red stands when one of them
# failed, or when a listed failing check has no check-run there at all (a commit status).
# None yet, or the listed failing ones still running/green on the head = the old run's red,
# wait. Unreadable = the behaviour before this check; the deadline still bounds the wait.
# A cancelled job with no step never got a runner: infrastructure, not the code under test.
# Measured 2026-11-03 on a train PR: portability (macos-latest) was cancelled after 15 min with
# zero steps while every other job passed; the red read like a code failure until the job's
# steps were read by hand. The verdict stays RED (nothing was tested on that OS); the note
# names those jobs and the rerun. Unreadable job = no note.
never_started_note() {
  local cid run="" unstarted=() cname clink
  while IFS=$'\t' read -r cname clink; do
    [[ "$clink" =~ /runs/([0-9]+)/job/([0-9]+) ]] || continue
    run=${run:-${BASH_REMATCH[1]}}; cid=${BASH_REMATCH[2]}
    ghq api "repos/$REPO/actions/jobs/$cid" --jq '.steps | length' || continue
    [[ "$gh_out" == 0 ]] && unstarted+=("$cname")
  done < <("$PY" -c 'import json,sys
for c in json.load(sys.stdin):
    if c.get("bucket") == "cancel" and c.get("link"):
        print(c.get("name","?") + "\t" + c["link"])' <<<"$json" 2>/dev/null)
  (( ${#unstarted[@]} )) || return 0
  echo "ci-watch: never started (no runner, zero steps): $(IFS=,; echo "${unstarted[*]}") — infrastructure, not the code;" \
       "rerun when the run is done: gh run rerun ${run:-<run>} -R $REPO --failed"
}

warned_oldred=0
pr_red_not_of_head() {   # exit 0 = the listed red belongs to an older commit than the head
  local sha cr verdict
  ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || return 1
  sha=$gh_out
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
  ghq api "repos/$REPO/commits/$sha/check-runs?per_page=100" \
      --jq '[.check_runs[] | {name: .name, conclusion: .conclusion}]' || return 1
  cr=$gh_out
  verdict=$("$PY" -c '
import json, sys
listed = json.load(sys.stdin)
runs = {r.get("name"): r.get("conclusion") for r in json.loads(sys.argv[1])}
BAD = {"failure", "cancelled", "timed_out", "action_required", "startup_failure"}
failing = [c.get("name") for c in listed if c.get("bucket") in ("fail", "cancel")]
real = any(v in BAD for v in runs.values()) or (runs and any(n not in runs for n in failing))
print("real" if real else "old")
' "$cr" <<<"$json" 2>/dev/null) || return 1
  [[ "$verdict" == old ]] || return 1
  if (( warned_oldred == 0 )); then
    echo "ci-watch: PR #$TARGET lists failing checks, but none of them failed on the head" \
         "commit ${sha:0:7} (its runs are new or still going) — the old run's red; waiting" >&2
    warned_oldred=1
  fi
  return 0
}

# Header point 8: a deadline that passes while a job of the watched commit still RUNS is no
# verdict yet. Measured 2026-10-27: a main run's macOS/Windows jobs were 90 min in (steps 4/7,
# 3/7) when the watch gave up; 2026-10-28 five parallel PR runs kept a Windows job at step 4/7
# after 35 min. The deadline moves on poll by poll while a check-run of that commit is
# in_progress and the oldest of them started less than CI_WATCH_RUN_CEILING (default 7200 s)
# ago; past the ceiling, or with nothing running or nothing readable, the timeout stands.
RUN_CEILING=${CI_WATCH_RUN_CEILING:-7200}
warned_running=0
still_running() {   # exit 0 = a check-run of the watched commit is still in progress, under the ceiling
  local sha age
  if [[ "$MODE" == pr ]]; then
    ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || return 1
    sha=$gh_out
  else sha=$last_sha; fi
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || return 1
  ghq api "repos/$REPO/commits/$sha/check-runs?status=in_progress&per_page=100" \
      --jq '[.check_runs[].started_at] | "\(length) \(min // "")"' || return 1
  age=$("$PY" -c '
import sys, datetime as d
n, _, first = sys.argv[1].partition(" ")
t = d.datetime.strptime(first.strip(), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=d.timezone.utc)
print(f"{int(n)} {int(sys.argv[2]) - int(t.timestamp())}" if int(n) > 0 else "0 0")
' "$gh_out" "$now" 2>/dev/null) || return 1
  read -r n age <<<"$age"
  (( n > 0 && age < RUN_CEILING )) || return 1
  if (( warned_running == 0 )); then
    echo "ci-watch: ${TIMEOUT}s passed, but $n check-run(s) of ${sha:0:7} are still running" \
         "(oldest started $(( age / 60 )) min ago) — waiting for the run itself, ceiling ${RUN_CEILING}s per run" >&2
    warned_running=1
  fi
  return 0
}

# --- run mode (point 10): one run, its current attempt --------------------------------------
if [[ "$MODE" == run ]]; then
  run_attempt=""; seen_attempt=""
  while :; do
    (( $(date +%s) < deadline )) || fail_unknown "timeout after ${TIMEOUT}s — run $TARGET in $REPO (attempt ${run_attempt:-?}) never completed (do NOT read this as green)"
    if ! ghq api "repos/$REPO/actions/runs/$TARGET" --jq '[.status, (.conclusion // ""), (.run_attempt|tostring), .name, .event, .head_sha] | join("|")'; then
      gh_fail=$(( gh_fail + 1 ))
      grep -qiE 'HTTP 404|Not Found' <<<"$gh_err" && fail_unknown "run $TARGET not found in $REPO"
      (( gh_fail >= 3 )) && fail_unknown "run $TARGET in $REPO unreadable three times: $(head -c 200 <<<"$gh_err")"
      sleep "$POLL"; continue
    fi
    gh_fail=0
    # '|', not a tab: IFS whitespace folds the empty conclusion of a running attempt into the next field
    IFS='|' read -r status conclusion run_attempt rname revent rsha <<<"$gh_out"
    [[ "$run_attempt" =~ ^[0-9]+$ ]] || fail_unknown "run $TARGET in $REPO: unparseable answer: $(head -c 200 <<<"$gh_out")"
    if [[ "$run_attempt" != "$seen_attempt" ]]; then
      [[ -n "$seen_attempt" ]] && echo "ci-watch: run $TARGET was re-run — now waiting on attempt $run_attempt" >&2
      seen_attempt=$run_attempt
    fi
    if [[ "$status" != completed ]]; then sleep "$POLL"; continue; fi
    record_verdict_sha "attempt-$run_attempt"
    what="$REPO run $TARGET ($rname, $revent, ${rsha:0:7}, attempt $run_attempt)"
    case "$conclusion" in
      success)                    echo "CI-WATCH GREEN: $what — success"; exit 0 ;;
      skipped|neutral)            echo "CI-WATCH GREEN: $what — $conclusion (no failing verdict)"; exit 0 ;;
      failure|cancelled|timed_out|startup_failure|action_required|stale)
                                  echo "CI-WATCH RED: $what — $conclusion"; exit 1 ;;
      *)                          fail_unknown "$what completed with conclusion '${conclusion:-none}'" ;;
    esac
  done
fi

while :; do
  now=$(date +%s)
  if (( now >= deadline )); then
    if still_running; then deadline=$(( now + POLL ))
    else fail_unknown "timeout after ${TIMEOUT}s — $MODE $REPO $TARGET never reached a terminal verdict (do NOT read this as green)"; fi
  fi

  if [[ "$MODE" == "pr" ]]; then
    if pr_head_not_yet_expected; then sleep "$POLL"; continue; fi
    # Buckets are machine-readable: pass|fail|pending|skipping|cancel. The name is
    # carried along so a pending entry can be matched to its check-run (below).
    ghq pr checks "$TARGET" -R "$REPO" --json bucket,name,link
    rc=$gh_rc; json=$gh_out
    if (( rc != 0 )); then
      json="$gh_out$gh_err"
      # gh exits 8 while checks are pending — that is a wait, not an error.
      if (( rc == 8 )) || grep -qi "pending" <<<"$json"; then sleep "$POLL"; continue; fi
      # "no checks reported" right after a push is the SAME wait: the workflow run has
      # not been created yet. ref mode has always known this ("a just-pushed tag can take
      # a moment"); pr mode concluded UNKNOWN instead and exited, so a watch armed in the
      # same turn as the push reported no verdict at all — measured 2026-08-31, the run
      # existed seconds later. Waiting costs nothing: the deadline above still ends the
      # watch honestly if the checks genuinely never appear.
      if grep -qi "no checks reported" <<<"$json"; then
        pr_conflicting_check
        no_ci_check
        if (( warned_no_run == 0 )); then
          echo "ci-watch: no checks on PR #$TARGET yet (a just-pushed branch can take a" \
               "moment) — waiting" >&2
          warned_no_run=1
        fi
        sleep "$POLL"; continue
      fi
      fail_unknown "gh pr checks failed (rc=$rc): $(head -c 200 <<<"$json")"
    fi
    # A `cancel` entry whose check name ALSO appears with another bucket is a superseded run
    # (two runs on one commit, the concurrency group cancelled the older): measured 2026-10-26
    # on a core PR, the watch reported "4 failing/cancelled check(s)" with exit 1 while the
    # surviving run was still going and turned green. Only a cancel without a sibling counts.
    if ! counts=$("$PY" -c '
import json, sys
cs = json.load(sys.stdin)
live = {c.get("name") for c in cs if c.get("bucket") != "cancel"}
b = [c.get("bucket") for c in cs if not (c.get("bucket") == "cancel" and c.get("name") in live)]
print(len(b), sum(x == "pending" for x in b), sum(x in ("fail", "cancel") for x in b), sum(x == "fail" for x in b))
' <<<"$json" 2>/dev/null); then
      unparsed=$((unparsed + 1))
      if (( unparsed >= UNPARSED_MAX )); then
        fail_unknown "unparseable gh pr checks output on $unparsed polls in a row: $(head -c 200 <<<"$json")"
      fi
      echo "ci-watch: gh pr checks output not parseable yet (poll $unparsed of $UNPARSED_MAX) — waiting" >&2
      sleep "$POLL"; continue
    fi
    unparsed=0
    read -r total pending bad failed <<<"$counts"
    # Zero checks is the same ambiguity one level on: "this repo has no CI" and "the run
    # is not registered yet" arrive as the same empty list. Wait it out — if it is still
    # empty at the deadline, the timeout says so, and that IS the honest verdict.
    if (( total == 0 )); then
      pr_conflicting_check
      no_ci_check
      if (( warned_no_run == 0 )); then
        echo "ci-watch: PR #$TARGET reports zero checks yet — waiting" >&2
        warned_no_run=1
      fi
      sleep "$POLL"; continue
    fi
    if (( pending > 0 )); then stale_checkrun_recount; fi
    # A FAILED check does not turn green while the others finish: report it at once. Measured
    # 2026-10-21 on a core PR: lint red after 6 min, one Windows job still running 18 min later,
    # the watch silent the whole time and the red unseen. Only `fail` counts here — a `cancel`
    # can be a superseded run and still waits for the full picture; the head check guards the
    # old-run race as for every verdict.
    # CI_WATCH_WAIT_ALL=1 waits for every check before the verdict and names the failing ones (2026-10-29,
    # measured on the macOS instance: one check red on every PR for a runner image change - each watch ended
    # at once, and twice "only that check is red" was read while the other jobs still ran; one of them was
    # really red). Without the variable the early report above stays the default.
    if (( pending > 0 && ${failed:-0} > 0 )) && [[ "${CI_WATCH_WAIT_ALL:-}" != 1 ]] && ! pr_head_behind_branch && ! pr_red_not_of_head; then
      record_verdict_sha
      echo "CI-WATCH RED: $REPO PR #$TARGET — $failed failing check(s), $pending still running (a failed check does not turn green)"
      exit 1
    fi
    if (( pending > 0 )); then sleep "$POLL"; continue; fi
    if pr_head_behind_branch; then sleep "$POLL"; continue; fi
    if (( bad > 0 )) && pr_red_not_of_head; then sleep "$POLL"; continue; fi
    if (( bad > 0 )); then
      names=$("$PY" -c 'import json,sys; print(", ".join(sorted({c.get("name","?") for c in json.load(sys.stdin) if c.get("bucket") in ("fail","cancel")})))' <<<"$json" 2>/dev/null)
      record_verdict_sha
      echo "CI-WATCH RED: $REPO PR #$TARGET — $bad failing/cancelled check(s)${names:+: $names}"
      never_started_note
      exit 1
    fi
    # Green checks are NOT sufficient: a PR can carry all-green checks AND a conflict —
    # the checks then predate the base change and are never recomputed (measured
    # 2026-09-02 on a live PR: 7 SUCCESS checks, mergeable CONFLICTING, merge → 405).
    # GREEN here means "green AND mergeable"; a conflicting read loops for the
    # two-consecutive confirmation instead of exiting success.
    pr_conflicting_check
    if (( conflict_seen )); then sleep "$POLL"; continue; fi
    if pr_run_still_open; then sleep "$POLL"; continue; fi
    if pr_required_run_missing; then sleep "$POLL"; continue; fi
    # Green needs the SAME head on two polls. Measured 2026-10-28 on a core PR: a watch armed
    # right after `gh pr update-branch` said `GREEN — 14 checks` on its first poll — the PR head
    # AND its branch tip still named the old commit (the merge commit the API writes appears a
    # few seconds later), so the head check above saw nothing behind; the new head's ten jobs
    # were all queued. One more poll costs POLL seconds and catches every such lag.
    ghq pr view "$TARGET" -R "$REPO" --json headRefOid --jq .headRefOid || { sleep "$POLL"; continue; }
    if [[ "$gh_out" != "${green_head:-}" ]]; then
      green_head=$gh_out
      sleep "$POLL"; continue
    fi
    record_verdict_sha "$green_head"
    echo "CI-WATCH GREEN: $REPO PR #$TARGET — $total checks, none failing"
    exit 0
  fi

  # ref mode: the verdict belongs to the commit the ref points at NOW, across EVERY
  # workflow that ran on it. Until 2026-10-05 this took runs[0] — the newest run of ANY
  # workflow on the branch: measured, a one-minute "dynamic" run on main reported success
  # while the five-minute CI run of the same push was still going and then went red, and
  # a run of an OLDER commit counted for a newer tip. Both read as "main is green".
  # The commits endpoint resolves a branch AND a tag (peeled) to its commit.
  ghq api "repos/$REPO/commits/$TARGET" --jq .sha; sha=$gh_out
  if [[ -z "$sha" ]]; then
    # A wait names its reason, and says it again when the reason changes or every REF_WARN_EVERY polls - silence
    # cannot be told from a hang (2026-12-18: one line, then an hour of silence, then UNKNOWN on a ref whose run had
    # gone green; the gh error behind the empty answer was never written).
    ref_reason="gh rc=$gh_rc${gh_err:+: $(head -1 <<<"$gh_err")}"
    ref_polls=$(( ref_polls + 1 ))
    if [[ "$ref_reason" != "$ref_warned" ]] || (( ref_polls % REF_WARN_EVERY == 0 )); then
      echo "ci-watch: ref '$TARGET' not resolvable on $REPO yet ($ref_reason) — waiting, poll $ref_polls" >&2
      ref_warned=$ref_reason
    fi
    sleep "$POLL"; continue
  fi
  ref_polls=0; ref_warned=""
  # The ref moved: the run of the old commit is superseded (GitHub cancels it when the
  # workflow uses a concurrency group, or it finishes for a commit nobody asked about).
  # The watch is for "the CI of what the ref points at", so it follows the new commit and
  # restarts its clock — a new commit is a new run. Measured 2026-10-14 (header, point 4).
  if [[ -n "$last_sha" && "$sha" != "$last_sha" ]]; then
    moves=$(( moves + 1 ))
    if (( moves > MOVES_MAX )); then
      fail_unknown "ref '$TARGET' on $REPO moved $moves times during the watch (last ${sha:0:7}) — arm one watch per push, not one watch for a day of merges"
    fi
    echo "ci-watch: ref '$TARGET' moved ${last_sha:0:7} -> ${sha:0:7} — the run of ${last_sha:0:7} is superseded, not a verdict; watching ${sha:0:7}, clock restarted (move $moves of $MOVES_MAX)" >&2
    deadline=$(( $(date +%s) + TIMEOUT ))
    warned_no_run=0
  fi
  last_sha="$sha"
  # The runs of THIS commit, whatever their age. `gh run list --limit 50` read the newest
  # 50 runs of the whole repo: on a day with many PR runs the watched commit's runs fell
  # out of that window, the watch saw "none" and waited out its timeout (measured 2026-10-14).
  if ! ghq api "repos/$REPO/actions/runs?head_sha=$sha&per_page=100" \
        --jq '[.workflow_runs[] | {id: .id, headBranch: .head_branch, headSha: .head_sha, status: .status, conclusion: .conclusion, name: .name, event: .event}]'; then
    json="$gh_out$gh_err"
    # One failed call is weather, not a verdict (measured 2026-10-13: an HTTP 504 on the
    # first poll ended a watch on main as UNKNOWN while the run was green; pr mode already
    # tolerated the same error and this mode gave up at once). Keep polling; only a run of
    # failures is a measurement.
    gh_fail=$(( gh_fail + 1 ))
    if (( gh_fail >= 5 )); then fail_unknown "gh api actions/runs failed $gh_fail times in a row: $(head -c 200 <<<"$json")"; fi
    echo "ci-watch: gh api actions/runs failed ($gh_fail/5) — retrying in ${POLL}s: $(head -c 120 <<<"$json")" >&2
    sleep "$POLL"; continue
  fi
  gh_fail=0
  json=$gh_out
  if ! verdict=$("$PY" -c '
import json, sys
ref, sha = sys.argv[1], sys.argv[2]
# A bare commit sha is no branch name: matching headBranch == ref never hit, and the watch
# waited out its timeout (measured 2026-10-09). A ref that IS the resolved commit matches by sha.
bare = len(ref) >= 7 and all(c in "0123456789abcdef" for c in ref.lower()) and sha.startswith(ref.lower())
# A run triggered by a COMMENT (issue_comment, review events, discussions) carries the head sha
# of the default branch, not of what it reacts to: measured 2026-10-22/23 on the core, 15 such
# runs attached to one main commit over four hours, and the watch armed after that merge saw a
# fresh in_progress run of the tip whenever someone commented on any PR — no verdict in 1800 s
# while the push run had been green since minute one. The verdict belongs to the runs the
# commit itself started; comment-triggered runs are noise on it.
NOISE = {"issue_comment", "pull_request_review", "pull_request_review_comment",
         "discussion", "discussion_comment"}
runs = [r for r in json.load(sys.stdin)
        if r.get("headSha") == sha and (bare or r.get("headBranch") == ref)
        and r.get("event") not in NOISE]
# Two runs of one workflow on one commit: the newer one is the verdict, the older one was
# cancelled by the concurrency group (measured 2026-10-26, a core PR read red on such a pair).
newest = {}
for r in runs:
    k = (r.get("name"), r.get("event"))
    if k not in newest or (r.get("id") or 0) > (newest[k].get("id") or 0):
        newest[k] = r
runs = list(newest.values())
WAITING = {"queued", "pending", "waiting", "requested"}
if not runs:
    print("none - -")
elif all(r.get("status") in WAITING for r in runs if r.get("status") != "completed") \
        and any(r.get("status") != "completed" for r in runs):
    print("found queued -")
elif any(r.get("status") != "completed" for r in runs):
    print("found in_progress -")
else:
    bad = [r.get("conclusion") for r in runs
           if r.get("conclusion") not in ("success", "skipped", "neutral")]
    print("found completed", bad[0] if bad else "success")
' "$TARGET" "$sha" <<<"$json" 2>/dev/null); then
    unparsed=$((unparsed + 1))
    if (( unparsed >= UNPARSED_MAX )); then
      fail_unknown "unparseable gh api actions/runs output on $unparsed polls in a row: $(head -c 200 <<<"$json")"
    fi
    echo "ci-watch: gh api actions/runs output not parseable yet (poll $unparsed of $UNPARSED_MAX) — waiting" >&2
    sleep "$POLL"; continue
  fi
  unparsed=0
  read -r found status conclusion <<<"$verdict"

  if [[ "$found" == "none" ]]; then
    no_ci_check
    ref_trigger_check
    if (( warned_no_run == 0 )); then
      echo "ci-watch: no run for ref '$TARGET' yet (a just-pushed tag can take a moment) — waiting" >&2
      warned_no_run=1
    fi
    sleep "$POLL"; continue
  fi
  # A run that waits in the queue has not started: the workflow's concurrency group holds it
  # until the previous run of the ref ends. Measured 2026-10-26 on the core's main: a push run
  # created 21:09, its jobs started 21:34 when the previous run (36 min) finished — the watch
  # armed at 21:09 ended UNKNOWN at 1800 s. Waiting time extends the deadline, as a rate-limit
  # block does; CI_WATCH_QUEUE_CEILING (default 7200 s) ends an endless queue honestly.
  if [[ "$status" == "queued" ]]; then
    queued_total=$(( ${queued_total:-0} + POLL ))
    if (( queued_total > ${CI_WATCH_QUEUE_CEILING:-7200} )); then
      fail_unknown "the run of ${sha:0:7} waited ${queued_total}s in the queue without starting"
    fi
    deadline=$(( deadline + POLL ))
    if (( ${warned_queue:-0} == 0 )); then
      echo "ci-watch: the run of ${sha:0:7} waits in the queue (concurrency) — queue time extends the deadline" >&2
      warned_queue=1
    fi
    sleep "$POLL"; continue
  fi
  if [[ "$status" != "completed" ]]; then sleep "$POLL"; continue; fi
  if [[ "$conclusion" == "cancelled" ]]; then
    # Cancelled is a verdict only while the ref still points at this commit. A run that
    # GitHub cancelled because a newer push superseded it says nothing about the newer
    # commit; the next poll follows the move (above) and judges that one.
    ghq api "repos/$REPO/commits/$TARGET" --jq .sha; sha_now=$gh_out
    if [[ -n "$sha_now" && "$sha_now" != "$sha" ]]; then
      echo "ci-watch: run of ${sha:0:7} cancelled and ref '$TARGET' has moved on to ${sha_now:0:7} — superseded, not red" >&2
      continue
    fi
  fi
  # point 9: the tip these runs belong to - an attached call takes the verdict over only for that tip
  case "$conclusion" in success|failure|cancelled|timed_out|startup_failure|action_required|skipped|neutral)
    record_verdict_sha "$sha" ;; esac
  case "$conclusion" in
    success)                    echo "CI-WATCH GREEN: $REPO $TARGET — success"; exit 0 ;;
    failure|cancelled|timed_out|startup_failure|action_required)
                                echo "CI-WATCH RED: $REPO $TARGET — $conclusion"; exit 1 ;;
    skipped|neutral)            echo "CI-WATCH GREEN: $REPO $TARGET — $conclusion (no failing verdict)"; exit 0 ;;
    *)                          fail_unknown "unmapped conclusion '$conclusion' — refusing to guess" ;;
  esac
done
