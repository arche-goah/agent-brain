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

# Why is this run red? Every job that did not end well counts, whatever GitHub calls its end. A job missed its runner when
# that text is its ONLY failure annotation (a notice about waiting times stands beside it, run 51356529971). Prints one line per job; 0 = only runners were missing, 1 = a real failure or none found, 2 = not readable
infra_only() {
  local jobs j end msg name infra=0 code=0
  jobs=$(ask api "repos/$R/actions/runs/$1/jobs?per_page=100" -q '.jobs[] | "\(.id) \(.conclusion) \(.name)"') || return 2
  while read -r j end name; do
    case "$end" in ''|success|skipped|neutral) continue;; esac
    msg=$(ask api "repos/$R/check-runs/$j/annotations" -q '.[] | "\(.annotation_level) \(.message | gsub("\\s+"; " "))"') || return 2
    msg=$(printf '%s\n' "$msg" | grep '^failure ')
    case "$msg" in *$'\n'*) ;; *"not acquired by Runner"*) infra=$((infra+1)); echo "no runner: $name"; continue;; esac
    case "$name" in "portability ("*) ;;   # the summary jobs fail after a missing shard
      *) code=$((code+1)); echo "real failure: $name";; esac
  done <<EOF
$jobs
EOF
  echo "$infra job(s) without a runner, $code real failure(s)"
  [ "$infra" -gt 0 ] && [ "$code" -eq 0 ]
}

# Did a job of this cancelled run end at its own time limit? GitHub calls such a job, and a run with nothing else in it, "cancelled",
# as if a newer run had taken its place. 0 = yes (says which), 1 = no, 2 = not readable
hung() {
  local jobs j end name msg
  jobs=$(ask api "repos/$R/actions/runs/$1/jobs?per_page=100" -q '.jobs[] | "\(.id) \(.conclusion) \(.name)"') || return 2
  while read -r j end name; do
    [ "$end" = cancelled ] || continue
    msg=$(ask api "repos/$R/check-runs/$j/annotations" -q '.[] | "\(.annotation_level) \(.message | gsub("\\s+"; " "))"') || return 2
    case "$msg" in *"exceeded the maximum execution time"*) echo "time limit: $name"; return 0;; esac
  done <<EOF
$jobs
EOF
  return 1
}

head=$(ask api "repos/$R/commits/train/next" -q .sha) || exit 1
[ -n "$head" ] || { echo "::error::GitHub named no head of train/next" >&2; exit 1; }
# Full runs, newest first: "<id> <attempt> <status> <conclusion>"; `--commit <sha>` for those of one head.
# 100: gh lists 20 by itself, and an older run started again keeps its old place in the list
full_runs() {
  ask run list -R "$R" --workflow CI --branch train/next --event workflow_dispatch -L 100 "$@" --json databaseId,attempt,status,conclusion -q '.[] | "\(.databaseId) \(.attempt) \(.status) \(.conclusion)"'
}
# May this step start something? $1 = the run it is about ("" = none), which is not asked about itself. 0 = yes, 1 = no (says
# why), 2 = not readable. All full runs of the branch share one concurrency group: starting one cancels another, of any head.
# Every red run of the head is asked, not the newest alone: one real failure stops. A cancelled run says nothing, unless
# a job of it hung: started again it would hang again, every 3 h.
# `again`: the newest run of the head that only missed a runner, `tries` its attempt.
free() {
  local id attempt status conclusion any full
  again=""; tries=0
  any=$(full_runs) && full=$(full_runs --commit "$head") || return 2
  echo "head ${head:0:7}, full runs: ${full:-none}"
  while read -r id _ status _; do
    if [ -n "$id" ] && [ "$id" != "$1" ] && [ "$status" != completed ]; then echo "full run $id is under way"; return 1; fi
  done <<EOF
$any
EOF
  while read -r id attempt _ conclusion; do
    if [ "$id" = "$1" ]; then continue; fi
    case "$conclusion" in
      '') continue;;
      cancelled) hung "$id"
        case $? in 0) echo "run $id hung - nothing is started on ${head:0:7}"; return 1;; 1) continue;; *) return 2;; esac;;
      success) echo "full run $id is green"; return 1;;
    esac
    infra_only "$id"
    case $? in
      0) [ -n "$again" ] || { again="$id"; tries="$attempt"; };;
      1) echo "run $id is red for real - nothing is started on ${head:0:7}"; return 1;;
      *) return 2;;
    esac
  done <<EOF
$full
EOF
}
rerun() { # <run> <attempt>
  if [ "$2" -ge "$MAX" ]; then echo "run $1 is at attempt $2 - no further rerun"; return 0; fi
  gh run rerun "$1" -R "$R" --failed && echo "rerun of the failed jobs started: run $1"
}
case "${1:-}" in
  start)
    push=$(ask run list -R "$R" --workflow CI --branch train/next --event push --commit "$head" --json conclusion -q '.[0].conclusion') || exit 1
    if [ "$push" != "success" ]; then echo "push run of ${head:0:7} is '${push:-none}' - no full run on a red or unfinished head"; exit 0; fi
    free ""; case $? in 0) ;; 1) exit 0;; *) exit 1;; esac
    # A run this schedule started ends without a workflow_run event (GitHub starts nothing on what the workflow token
    # did), so nobody ran it again when a runner was missing (run 51219062331). It is asked for here.
    if [ -n "$again" ]; then rerun "$again" "$tries"; exit $?; fi
    gh workflow run CI -R "$R" --ref train/next && echo "full run started on ${head:0:7}";;
  retry)
    run="${2:?run id}"
    # An old run started again would cancel a newer one, of a newer head or of the same (reviews of #1206 and #1284)
    is=$(ask api "repos/$R/actions/runs/$run" -q '"\(.run_attempt) \(.head_sha)"') || exit 1
    [ -n "$is" ] || { echo "::error::GitHub named no head of run $run" >&2; exit 1; }
    if [ "${is#* }" != "$head" ]; then echo "run $run is of ${is#* }, train/next is at ${head:0:7} - no rerun"; exit 0; fi
    free "$run"; case $? in 0) ;; 1) echo "no rerun of run $run"; exit 0;; *) exit 1;; esac
    infra_only "$run"
    case $? in 0) rerun "$run" "${is% *}";; 1) echo "no rerun of run $run";; *) exit 1;; esac;;
  *) echo "usage: train-full-run.sh start | retry <run>" >&2; exit 2;;
esac
