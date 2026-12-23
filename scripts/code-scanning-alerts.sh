#!/usr/bin/env bash
# code-scanning-alerts.sh — name the open security alerts (code scanning, secrets, dependencies) of every repo an owner
# carries.
#
# THE OCCASION, measured 2026-09-30: eight CodeQL alerts in a vendored skill of the public
# core had stood open since its first public cut (2026-08-13). The scanner ran; nothing
# ever showed its result, so nobody looked. Reading the code behind them found worse than
# the alerts said: browser session cookies read silently on every run, a full `gh` token
# posted to a third party. A scanner without a display path is an instrument nobody reads.
#
# THE SECOND OCCASION, 2026-12-13: a vulnerable dependency in a suite's lock file stood open. A Dependabot or a secret
# alert raises no event on a PR, and this script read code scanning alone; only one instance's local script named it.
#
# WHAT: for each non-archived repo of <owner>, the count of open alerts and where they sit (top-level folder, kind of
# secret, manifest). One line, only when there is something open; silent when all is clean. A kind of alert that is off
# in a repo (404) or not readable (403) is skipped silently — not every repo runs a scanner. Listing the repos failing,
# or no answer from any of them, is NOT silence: it says so.
#
# Cost: three calls per repo, four where code scanning is on (32 s for 26 repos, measured 2026-12-23), so the
# session start runs it through scripts/cached-verdict.sh with a time window — foreign state, no local key.
#
# usage: code-scanning-alerts.sh <owner>      exit 0 always
set -uo pipefail
owner="${1:?usage: code-scanning-alerts.sh <owner>}"

repos=$(gh repo list "$owner" --no-archived -L 200 --json name --jq '.[].name' 2>/dev/null) || {
  echo "security alerts: NOT checked - listing the repos of $owner failed (offline or not logged in)"
  exit 0
}

# one line per open alert, "<number> <folder>" - folder = first two path parts, so a vendored skill names itself
alerts() { # <repo> [<ref query>]
  gh api "repos/$owner/$1/code-scanning/alerts?state=open&per_page=100${2:-}" \
    --jq '.[] | "\(.number) \(.most_recent_instance.location.path | split("/")[:2] | join("/"))"' 2>/dev/null
}
other() { # <repo> <kind> <word for it> <where one alert sits>: the same lines for the kinds that know no branch
  gh api "repos/$owner/$1/$2/alerts?state=open&per_page=100" --jq ".[] | \"\(.number) $3 \($4)\"" 2>/dev/null
}
name() { # <repo> <alert lines> <suffix>: add them to the report
  [ -n "$2" ] || return 0
  local n; n=$(printf '%s\n' "$2" | wc -l | tr -d ' ')
  total=$((total + n))
  hits="${hits:+$hits · }$1 $n ($(printf '%s\n' "$2" | cut -d' ' -f2- | sort -u | paste -sd, -)$3)"
}
TRAIN='&ref=refs/heads/train/next'
hits="" total=0 unread="" hint="" answered=""
while IFS= read -r repo; do
  [ -n "$repo" ] || continue
  if more=$(other "$repo" secret-scanning secret .secret_type_display_name); then answered=1; name "$repo" "$more" ""; fi
  if more=$(other "$repo" dependabot dependency .dependency.manifest_path); then answered=1; name "$repo" "$more" ""; fi
  main=$(alerts "$repo") || continue
  answered=1
  name "$repo" "$main" ""
  # without a ref GitHub answers for the default branch only: the core scans its rolling branch too, and a finding there
  # shows nowhere else. A repo without that branch answers with an empty list, so a failure here is a failure.
  if ! train=$(alerts "$repo" "$TRAIN"); then unread="${unread:+$unread, }$repo"; continue; fi
  new=$(printf '%s\n' "$train" | while read -r nr dir; do
    [ -z "$nr" ] || printf '%s\n' "$main" | grep -aq "^$nr " || printf '%s %s\n' "$nr" "$dir"; done)
  [ -z "$new" ] || hint=" (train/next: add '$TRAIN')"
  name "$repo" "$new" ", train/next"
done <<< "$repos"

if [ "$total" -gt 0 ]; then
  echo "!! security alerts: $total open alert(s) — $hits — list: gh api 'repos/$owner/<repo>/<code-scanning|secret-scanning|dependabot>/alerts?state=open'$hint"
fi
[ -n "$answered" ] || [ -z "$repos" ] || echo "security alerts: NOT checked - no repo of $owner gave an answer (offline, or every kind of alert is off)"
[ -z "$unread" ] || echo "security alerts: train/next NOT checked for $unread - the default branch answered, this read failed"
exit 0
