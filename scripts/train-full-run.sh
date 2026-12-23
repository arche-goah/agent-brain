#!/usr/bin/env bash
# The two steps of .github/workflows/train-full-run.yml, here so that a fixture can run them (scripts/test-train-full-run.sh).
#
#   train-full-run.sh start          every 3 h: the full 3-OS run of the train/next head, when it is due
#   train-full-run.sh retry <run>    a full run ended red: run its failed jobs again when all they missed was a runner
#
# Needs R (owner/repo) and GH_TOKEN. Nothing is hidden: a real failure is never run again, and a question GitHub does not
# answer three times ends the step red.
set -uo pipefail
R="${R:?owner/repo in R}"
MAX=40   # GitHub allows 50 re-runs per run

# GitHub is asked up to three times: one failed answer ended the asking for that run (review of #1206)
ask() {
  local i out
  for i in 1 2 3; do
    out=$(gh "$@" 2>/dev/null </dev/null) && { printf '%s' "$out"; return 0; }
    [ "$i" = 3 ] || sleep "${ASK_PAUSE:-20}"
  done
  echo "::error::GitHub did not answer three times: gh ${1:-} ${2:-}" >&2
  return 1
}

# Why is this run red? Prints one line per job; 0 = only runners were missing, 1 = a real failure or none found, 2 = not readable
infra_only() {
  local jobs j msg name infra=0 code=0
  jobs=$(ask api "repos/$R/actions/runs/$1/jobs?per_page=100" -q '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled") | .id') || return 2
  while IFS= read -r j; do
    [ -n "$j" ] || continue
    msg=$(ask api "repos/$R/check-runs/$j/annotations" -q '.[].message') || return 2
    name=$(ask api "repos/$R/actions/jobs/$j" -q .name) || return 2
    case "$msg" in *"not acquired by Runner"*) infra=$((infra+1)); echo "no runner: $name"; continue;; esac
    case "$name" in "portability ("*) ;;   # the summary jobs fail after a missing shard
      *) code=$((code+1)); echo "real failure: $name";; esac
  done <<EOF
$jobs
EOF
  echo "$infra job(s) without a runner, $code real failure(s)"
  [ "$infra" -gt 0 ] && [ "$code" -eq 0 ]
}

rerun() {   # $1 run
  infra_only "$1"
  case $? in
    0) gh run rerun "$1" -R "$R" --failed && echo "rerun of the failed jobs started: run $1";;
    1) echo "no rerun of run $1";;
    *) return 1;;
  esac
}

head=$(ask api "repos/$R/commits/train/next" -q .sha) || exit 1
case "${1:-}" in
  start)
    push=$(ask run list -R "$R" --workflow CI --branch train/next --event push --commit "$head" --json conclusion -q '.[0].conclusion') || exit 1
    # newest first: "<id> <attempt> <status> <conclusion>"
    full=$(ask run list -R "$R" --workflow CI --branch train/next --event workflow_dispatch --commit "$head" --json databaseId,attempt,status,conclusion -q '.[] | "\(.databaseId) \(.attempt) \(.status) \(.conclusion)"') || exit 1
    echo "head ${head:0:7}: push run '${push:-none}', full runs: ${full:-none}"
    if [ "$push" != "success" ]; then echo "push run not green - no full run on a red or unfinished head"; exit 0; fi
    while read -r _ _ status conclusion; do
      [ -n "${status:-}" ] || continue
      if [ "$status" != completed ] || [ "$conclusion" = success ]; then echo "full run already there"; exit 0; fi
    done <<EOF
$full
EOF
    # A run this schedule started ends without a workflow_run event (GitHub starts nothing on what the workflow token
    # did), so nobody ran it again when a runner was missing (run 51219062331). It is asked for here.
    read -r id attempt _ conclusion <<EOF
$full
EOF
    if [ "${conclusion:-}" = failure ]; then
      if [ "$attempt" -ge "$MAX" ]; then echo "run $id is at attempt $attempt - no further rerun"; exit 0; fi
      rerun "$id"; exit $?
    fi
    gh workflow run CI -R "$R" --ref train/next && echo "full run started on ${head:0:7}";;
  retry)
    run="${2:?run id}"
    # All full runs of the branch share one concurrency group: running an old one again cancels a newer one
    at=$(ask api "repos/$R/actions/runs/$run" -q .head_sha) || exit 1
    if [ "$at" != "$head" ]; then echo "run $run is of ${at:0:7}, train/next is at ${head:0:7} - no rerun"; exit 0; fi
    rerun "$run";;
  *) echo "usage: train-full-run.sh start | retry <run>" >&2; exit 2;;
esac
