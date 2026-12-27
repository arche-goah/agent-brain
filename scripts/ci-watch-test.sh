#!/usr/bin/env bash
# ci-watch-test.sh — both-direction fixtures for ci-watch.sh with a stubbed gh.
# A watcher that can only turn green is wallpaper: every exit class (0 green,
# 1 red, 2 unknown) is proven here, including the two field failures that
# motivated the tool (tag ref invisible to --branch, silent empty result).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- gh stub: behavior selected via CI_WATCH_STUB, state kept in $TMP ---------
cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
arm() {
case "${CI_WATCH_STUB:?}" in
  # point 10 (2026-12-10): `run <id>` reads actions/runs/<id> (the stub answers what the --jq gives, |-joined: status,
  # conclusion, attempt, name, event, head sha). Two runs on ONE head with different events: the push run is
  # green, the dispatched full run red - each id gets its own run's verdict, never the newest run of the head.
  run_two_events)
              case "$*" in
                *actions/runs/111*) printf 'completed|success|1|CI|push|abc1234\n' ;;
                *actions/runs/222*) printf 'completed|failure|1|CI|workflow_dispatch|abc1234\n' ;;
                *) echo "HTTP 404: Not Found" >&2; exit 1 ;;
              esac ;;
  # ...attempt 1 failed, attempt 2 re-queued: the run's current attempt is waited on (queued, running, done).
  run_requeued) f="${CI_WATCH_STATE:?}"; n=$(cat "$f" 2>/dev/null || echo 0); echo $((n + 1)) > "$f"
              case "$n" in
                0) printf 'queued||2|CI|workflow_dispatch|abc1234\n' ;;
                1) printf 'in_progress||2|CI|workflow_dispatch|abc1234\n' ;;
                *) printf 'completed|success|2|CI|workflow_dispatch|abc1234\n' ;;
              esac ;;
  # ...the read right before the re-run lands still shows attempt 1 failed: that IS the verdict of the run as read.
  run_attempt1_red) printf 'completed|failure|1|CI|workflow_dispatch|abc1234\n' ;;
  # ...the read sees attempt 1 done, then the re-run: a watch that already left would have missed it; one that
  # reads attempt 2 while it runs says the re-run and waits.
  run_rerun_seen) f="${CI_WATCH_STATE:?}"; n=$(cat "$f" 2>/dev/null || echo 0); echo $((n + 1)) > "$f"
              case "$n" in
                0) printf 'in_progress||1|CI|workflow_dispatch|abc1234\n' ;;
                1) printf 'queued||2|CI|workflow_dispatch|abc1234\n' ;;
                *) printf 'completed|success|2|CI|workflow_dispatch|abc1234\n' ;;
              esac ;;
  run_running) printf 'in_progress||1|CI|workflow_dispatch|abc1234\n' ;;
  pr_green)   echo '[{"bucket":"pass"},{"bucket":"skipping"}]' ;;
  pr_red)     echo '[{"bucket":"pass"},{"bucket":"fail"}]' ;;
  # 2026-11-03: a cancelled job that never got a runner (no steps) — infrastructure, not code.
  pr_never_started) [[ "$*" == *actions/jobs/77* ]] && { echo 0; exit 0; }
              [[ "$*" == *actions/jobs/88* ]] && { echo 5; exit 0; }
              echo '[{"bucket":"pass","name":"lint"},{"bucket":"cancel","name":"portability (macos-latest)","link":"https://github.com/o/r/actions/runs/1/job/77"},{"bucket":"fail","name":"portability (ubuntu-latest)","link":"https://github.com/o/r/actions/runs/1/job/88"}]' ;;
  # 2026-10-21: lint failed while one job kept running for 18 more minutes — the red must not wait.
  pr_fail_pending)   echo '[{"bucket":"fail","name":"lint"},{"bucket":"pending","name":"portability"}]' ;;
  # ...but a cancel can be a superseded run: it still waits for the running job.
  pr_cancel_pending) echo '[{"bucket":"cancel","name":"lint"},{"bucket":"pending","name":"portability"}]' ;;
  # 2026-10-29 wait-all: one known-red check, the rest first running, then done.
  pr_fail_then_done) f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"fail","name":"python-floor"},{"bucket":"pass","name":"portability"}]'
              else touch "$f"; echo '[{"bucket":"fail","name":"python-floor"},{"bucket":"pending","name":"portability"}]'; fi ;;
  pr_zero)    echo '[]' ;;
  # gh's wording when the run has not been created yet. rc=1, not rc=8.
  pr_nochecks) echo "no checks reported on the 'feature' branch" >&2; exit 1 ;;
  # the race that motivated the wait: not-yet on the first poll, checks on the second.
  pr_nochecks_flip)
              f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"pass"}]'
              else touch "$f"; echo "no checks reported on the 'feature' branch" >&2; exit 1; fi ;;
  pr_flip)    f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"pass"}]'
              else touch "$f"; echo '[{"bucket":"pending"},{"bucket":"pass"}]'; fi ;;
  gh_broken)  echo "HTTP 500 boom" >&2; exit 1 ;;
  # 2026-10-27: one TLS timeout ended a watch on a running CI. Once = wait; always = unknown.
  net_flip)   f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"pass"}]'
              else touch "$f"; echo 'Post "https://api.github.com/graphql": net/http: TLS handshake timeout' >&2; exit 1; fi ;;
  net_offline) f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"pass"}]'
              else touch "$f"; echo 'error connecting to api.github.com' >&2; exit 1; fi ;;
  net_dead)   echo 'Post "https://api.github.com/graphql": net/http: TLS handshake timeout' >&2; exit 1 ;;
  # point 6: every gh call is counted, each answer takes real time, so a second watch can attach.
  pr_slow)    echo x >> "${CI_WATCH_STATE:?}.calls"; "$REAL_SLEEP" 1; echo '[{"bucket":"pass"}]' ;;
  # point 9: the same, but the PR head is the caller's STUB_HEAD - an owner that read the old head, a second
  # call that sees the pushed one. Each caller counts its own calls.
  pr_slow_head) echo x >> "${CI_WATCH_STATE:?}.calls-${STUB_HEAD:?}"; "$REAL_SLEEP" 1
              if [[ "$*" == *headRefOid* ]]; then echo "$STUB_HEAD"; else echo '[{"bucket":"pass"}]'; fi ;;
  # ...an owner that ends UNKNOWN: on a head starting with 1 (or an unreadable one, STUB_HEAD=none) `pr checks`
  # never parses; on any other head it is green.
  pr_slow_unknown) echo x >> "${CI_WATCH_STATE:?}.calls-${STUB_HEAD:?}"; "$REAL_SLEEP" 1
              if [[ "$*" == *headRefOid* ]]; then [[ "$STUB_HEAD" == none ]] && { echo "HTTP 500 boom" >&2; exit 1; }; echo "$STUB_HEAD"
              elif [[ "$STUB_HEAD" == 1* || "$STUB_HEAD" == none ]]; then echo 'Checks are being registered'
              else echo '[{"bucket":"pass"}]'; fi ;;
  # ...and the ref form: the ref's tip is the caller's STUB_HEAD, its one push run is green.
  ref_slow_head) echo x >> "${CI_WATCH_STATE:?}.calls-${STUB_HEAD:?}"; "$REAL_SLEEP" 1
              if [[ "$*" == */commits/* ]]; then echo "$STUB_HEAD"
              else echo "[{\"id\":1,\"headBranch\":\"main\",\"headSha\":\"$STUB_HEAD\",\"status\":\"completed\",\"conclusion\":\"success\",\"name\":\"CI\",\"event\":\"push\"}]"; fi ;;
  # 2026-10-10: right after a merge, `pr checks` answered with exit 0 and a reply that was not
  # the JSON list (the run was being registered); the next poll had 11 green checks. One
  # unparseable poll is a wait; only a repeat is a verdict.
  pr_garbage_flip) f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"bucket":"pass"}]'
              else touch "$f"; echo 'Checks are being registered'; fi ;;
  pr_garbage) echo 'Checks are being registered' ;;
  ref_garbage_flip) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              f="${CI_WATCH_STATE:?}"
              if [[ -f "$f" ]]; then echo '[{"headBranch":"v9.9.9","headSha":"abc123","status":"completed","conclusion":"success"}]'
              else touch "$f"; echo 'not json'; fi ;;
  # Ref mode resolves the ref's commit via `gh api repos/<r>/commits/<ref>` first, then
  # reads that commit's runs via `gh api repos/<r>/actions/runs?head_sha=<sha>` (2026-10-14;
  # before: the newest 50 runs of the repo, which a busy day pushed the commit out of).
  ref_green)  [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"v9.9.9","headSha":"abc123","status":"completed","conclusion":"success"}]' ;;
  ref_red)    [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"v9.9.9","headSha":"abc123","status":"completed","conclusion":"failure"}]' ;;
  # point 11 (2026-12-12): a feature branch pushed without a PR, the only workflow runs on push to main and v* tags:
  # no run can come. The ..._pr form has an open PR for the ref (a run may come); the ..._main form watches main,
  # which the push trigger covers, and its run turns up on the second poll.
  ref_no_trigger|ref_no_trigger_pr|ref_no_trigger_main)
              [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              [[ "$*" == *actions/workflows* ]] && { printf "%s\n" .github/workflows/ci.yml .github/workflows/later.yml dynamic/github-code-scanning/codeql; exit 0; }
              [[ "$*" == *contents/.github/workflows/later.yml* ]] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
              [[ "$*" == *default_branch* ]] && { echo main; exit 0; }
              if [[ "$*" == *"pr list"* ]]; then [[ "$CI_WATCH_STUB" == ref_no_trigger_pr ]] && echo 1 || echo 0; exit 0; fi
              [[ "$*" == *contents/* ]] && { printf 'name: CI\non:\n  push:\n    branches: [main]\n    tags: ["v*"]\n  pull_request:\njobs: {}\n' | base64; exit 0; }
              f="${CI_WATCH_STATE:?}"; n=$(cat "$f" 2>/dev/null || echo 0); echo $(( n + 1 )) > "$f"
              if [[ "$CI_WATCH_STUB" != ref_no_trigger && $n -ge 1 ]]; then
                echo '[{"id":1,"headBranch":"'"$([[ "$CI_WATCH_STUB" == ref_no_trigger_main ]] && echo main || echo feat/x)"'","headSha":"abc123","status":"completed","conclusion":"success","name":"CI","event":"push"}]'
              else echo '[]'; fi ;;
  ref_absent) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success"}]' ;;
  # 2026-10-05: a fast second workflow finished green on the same push while CI went red.
  # The old code took runs[0] (newest of ANY workflow) and said green.
  ref_mixed)  [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"dynamic"},
                     {"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"failure","name":"CI"}]' ;;
  # ...and a green run of an OLDER commit must not count for the current tip.
  ref_oldsha) [[ "$*" == */commits/* ]] && { echo new999; exit 0; }
              echo '[{"headBranch":"main","headSha":"old111","status":"completed","conclusion":"success"}]' ;;
  # 2026-10-09: a bare commit sha as ref — runs carry a branch name, never the sha, so
  # matching on headBranch alone waited out every timeout.
  ref_sha)    [[ "$*" == */commits/* ]] && { echo abc1234def0; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc1234def0","status":"completed","conclusion":"success"}]' ;;
  ref_sha_red) [[ "$*" == */commits/* ]] && { echo abc1234def0; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc1234def0","status":"completed","conclusion":"failure"}]' ;;
  # 2026-10-26: two runs of one workflow on one commit, the concurrency group cancelled the
  # older; the newer is the verdict. pr mode read the cancel bucket as red, exit 1.
  pr_cancel_superseded) echo '[{"bucket":"cancel","name":"lint"},{"bucket":"pass","name":"lint"},{"bucket":"pass","name":"portability"}]' ;;
  ref_cancel_superseded) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"id":1,"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"cancelled","name":"CI","event":"push"},
                     {"id":2,"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"CI","event":"push"}]' ;;
  # 2026-10-26: a push run on main waited 25 min in the queue behind the previous run of the ref
  # (concurrency), then ran 36 min; the watch ended UNKNOWN at its deadline. Queue time extends it.
  ref_queued_flip) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              f="${CI_WATCH_STATE:?}"; n=$(cat "$f" 2>/dev/null || echo 0); echo $(( n + 1 )) > "$f"
              if (( n < 3 )); then echo '[{"id":5,"headBranch":"main","headSha":"abc123","status":"queued","conclusion":null,"name":"CI","event":"push"}]'
              else echo '[{"id":5,"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"CI","event":"push"}]'; fi ;;
  ref_queued_forever) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"id":5,"headBranch":"main","headSha":"abc123","status":"queued","conclusion":null,"name":"CI","event":"push"}]' ;;
  # one workflow of the tip still running: not a verdict yet.
  ref_partial) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"dynamic"},
                     {"headBranch":"main","headSha":"abc123","status":"in_progress","conclusion":"","name":"CI"}]' ;;
  # 2026-10-22: a comment on ANY PR starts a run whose head_sha is main's tip. Watched after a
  # merge, the tip never came to rest while people commented: in_progress on every poll, UNKNOWN
  # at 1800 s, the push run green since minute one. Comment-triggered runs are not the verdict.
  ref_comment_noise) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"CI","event":"push"},
                     {"headBranch":"main","headSha":"abc123","status":"in_progress","conclusion":"","name":"text leaks","event":"issue_comment"}]' ;;
  # ...control: a RED comment-triggered run does not turn the tip red either (same noise).
  ref_comment_noise_red) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"CI","event":"push"},
                     {"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"failure","name":"text leaks","event":"issue_comment"}]' ;;
  # ...and only comment-triggered runs on the tip = no run of its own yet, keep waiting.
  ref_comment_only) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"text leaks","event":"issue_comment"}]' ;;
  # 2026-10-14: the ref moves while watched. First poll resolves old111, whose run GitHub
  # cancelled for the newer push; from then on the ref is new222 and its run is green.
  # A cancelled run of a commit the ref has left is superseded, not red; the watch follows.
  ref_superseded) f="${CI_WATCH_STATE:?}"
              if [[ "$*" == */commits/* ]]; then
                if [[ -f "$f" ]]; then echo new222; else touch "$f"; echo old111; fi; exit 0; fi
              if [[ "$*" == *head_sha=old111* ]]; then echo '[{"headBranch":"main","headSha":"old111","status":"completed","conclusion":"cancelled","name":"CI"}]'
              else echo '[{"headBranch":"main","headSha":"new222","status":"completed","conclusion":"success","name":"CI"}]'; fi ;;
  # ...control: cancelled while the ref STILL points at the commit is a real red.
  ref_cancelled_stays) [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
              echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"cancelled","name":"CI"}]' ;;
  # ...and a ref that never stops moving must not restart its clock forever.
  ref_moves_forever) f="${CI_WATCH_STATE:?}"
              if [[ "$*" == */commits/* ]]; then
                n=$(cat "$f" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$f"; echo "sha00$n"; exit 0; fi
              echo '[{"headBranch":"main","headSha":"x","status":"in_progress","conclusion":"","name":"CI"}]' ;;
  # A conflicted PR: `pr checks` sees nothing (GitHub never creates the run),
  # `pr view --json mergeable` names the reason. Two flavors: gh error wording / empty list.
  pr_conflict)      if [[ "${1:-}" == "pr" && "${2:-}" == "view" ]]; then echo "CONFLICTING"
                    else echo "no checks reported on the 'feature' branch" >&2; exit 1; fi ;;
  pr_conflict_zero) if [[ "${1:-}" == "pr" && "${2:-}" == "view" ]]; then echo "CONFLICTING"
                    else echo '[]'; fi ;;
  # The stale-field race: mergeable reads CONFLICTING once right after a push, then
  # heals; the checks appear a round later. ONE stale read must not kill the watch.
  pr_conflict_stale)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "${1:-}" == "pr" && "${2:-}" == "view" ]]; then
                      if [[ -f "$f.view" ]]; then echo "MERGEABLE"
                      else touch "$f.view"; echo "CONFLICTING"; fi
                    else
                      if [[ -f "$f.view" ]]; then echo '[{"bucket":"pass"}]'
                      else echo "no checks reported on the 'feature' branch" >&2; exit 1; fi
                    fi ;;
  # The live case of 2026-09-02: ALL checks green, but they predate the base change —
  # the PR is genuinely conflicting and a merge would 405. Green must not exit 0 here.
  pr_green_conflict) if [[ "${1:-}" == "pr" && "${2:-}" == "view" ]]; then echo "CONFLICTING"
                    else echo '[{"bucket":"pass"},{"bucket":"pass"}]'; fi ;;
  # ...and the same shape where the CONFLICTING read was just stale: heals to green.
  pr_green_conflict_stale)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "${1:-}" == "pr" && "${2:-}" == "view" ]]; then
                      if [[ -f "$f.view" ]]; then echo "MERGEABLE"
                      else touch "$f.view"; echo "CONFLICTING"; fi
                    else echo '[{"bucket":"pass"}]'; fi ;;
  # 2026-10-11: a repo with no workflow at all looks like "not registered yet" forever.
  # `gh api repos/<r>/actions/workflows --jq .total_count` is the one question that tells them apart.
  pr_noci)          if [[ "${1:-}" == api ]]; then echo 0; else echo '[]'; fi ;;
  pr_noci_nochecks) if [[ "${1:-}" == api ]]; then echo 0
                    else echo "no checks reported on the 'feature' branch" >&2; exit 1; fi ;;
  # negative controls: workflows exist (2) / the count cannot be read — keep waiting.
  pr_zero_hasci)    if [[ "${1:-}" == api ]]; then echo 2; elif [[ "$*" == *isCrossRepository* ]]; then echo false; else echo '[]'; fi ;;
  # 2026-11-15: workflows exist, zero checks, the PR comes from a fork - nothing starts by waiting.
  pr_zero_fork)     if [[ "${1:-}" == api ]]; then echo 2; elif [[ "$*" == *isCrossRepository* ]]; then echo true; else echo '[]'; fi ;;
  pr_zero_apierr)   if [[ "${1:-}" == api ]]; then echo "HTTP 403" >&2; exit 1; else echo '[]'; fi ;;
  ref_noci)         if [[ "${1:-}" == api && "${2:-}" == */actions/workflows ]]; then echo 0
                    elif [[ "$*" == */commits/* ]]; then echo abc123
                    else echo '[]'; fi ;;
  # 2026-10-12: GitHub left a check-run at status=in_progress WITH conclusion=success
  # (measured on a suite PR; its workflow run was completed). `pr checks` buckets it as
  # pending forever; the head commit's check-runs carry the conclusion. The verdict must
  # come from the FIRST poll: a second `pr checks` call makes the stub fail hard.
  pr_stale_green|pr_stale_red|pr_stale_running)
                    f="${CI_WATCH_STATE:?}"
                    case "$CI_WATCH_STUB" in pr_stale_green) c='"success"' ;; pr_stale_red) c='"failure"' ;; *) c=null ;; esac
                    if [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo '[{"name":"test","conclusion":"success"},{"name":"release-preflight","conclusion":'"$c"'}]'
                    # since 2026-10-28 GREEN needs the same head on two polls: green may read twice
                    elif [[ "$CI_WATCH_STUB" == pr_stale_red && -f "$f" ]]; then echo "second poll reached" >&2; exit 1
                    else touch "$f"; echo '[{"bucket":"pass","name":"test"},{"bucket":"pending","name":"release-preflight"}]'; fi ;;
  # 2026-10-16: the listed checks are all green, but a second workflow run of the head commit
  # is in_progress and has not listed its jobs yet. pr_run_open: it stays open (no verdict);
  # pr_run_flip: it completes on the second read (then green).
  pr_run_open|pr_run_flip)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api && "$*" == *actions/runs* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_run_flip && -f "$f" ]]; then echo 0; else touch "$f"; echo 1; fi
                    else echo '[{"bucket":"pass","name":"CodeQL"},{"bucket":"pass","name":"Analyze"}]'; fi ;;
  # weak-checks S23: the listed checks are green, but the read of the head's open runs fails. pr_run_unread: on every
  # poll (must end UNKNOWN, never GREEN); pr_run_unread_flip: once, then it reads 0 (GREEN after the wait).
  pr_run_unread|pr_run_unread_flip)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api && "$*" == *actions/runs* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_run_unread_flip && -f "$f" ]]; then echo 0
                      else touch "$f"; echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
                    elif [[ "${1:-}" == api ]]; then echo 0
                    else echo '[{"bucket":"pass","name":"CodeQL"}]'; fi ;;
  # 2026-10-16: right after a push the PR still shows the OLD head and its green checks.
  # 2026-10-28 (point 8): the deadline passes while a check-run of the head still runs. flip: it
  # turns green 60 fake seconds in; stuck: it never ends (the ceiling ends it); old: it started
  # in 2000, so the ceiling is long past at the first deadline.
  pr_running_flip|pr_running_stuck|pr_running_old)
                    if [[ "$*" == *status=in_progress* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_running_old ]]; then echo "1 2000-01-01T00:00:00Z"
                      else echo "1 $("$REAL_DATE" -u +%Y-%m-%dT%H:%M:%SZ)"; fi
                    elif [[ "$*" == *headRefOid* ]]; then echo abcdef1234567890abcdef1234567890abcdef12
                    elif [[ "$*" == *check-runs* ]]; then echo '[]'
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo 0
                    elif [[ "$CI_WATCH_STUB" == pr_running_flip && "$(cat "$CI_WATCH_FAKE_CLOCK")" -ge 60 ]]; then
                      echo '[{"bucket":"pass","name":"portability"}]'
                    else echo '[{"bucket":"pending","name":"portability"}]'; fi ;;
  # pr_head_lag: the head flips to the pushed commit on the second read; pr_head_stuck: never.
  pr_head_lag|pr_head_stuck)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *headRefOid* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_head_lag && -f "$f" ]]; then echo bbbb222200000000000000000000000000000000
                      else touch "$f"; echo aaaa111100000000000000000000000000000000; fi
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo 0
                    else echo '[{"bucket":"pass","name":"lint"}]'; fi ;;
  # 2026-10-28: the bound sha (CI_WATCH_SHA=bbbb2222) is left behind. pr_sha_superseded: the head
  # is cccc4444 and compare says `ahead` (bound sha is its ancestor) = UNKNOWN at once, `pr checks`
  # is never reached. pr_sha_404 / pr_sha_diverged: the head is aaaa1111 and compare answers 404
  # (bound sha not visible yet) or `diverged` (unrelated) = keep waiting; the head reaches the
  # bound sha on the third read and the watch turns green.
  pr_sha_superseded|pr_sha_404|pr_sha_diverged)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *compare/* ]]; then
                      case "$CI_WATCH_STUB" in
                        pr_sha_superseded) if [[ "$*" == *compare/bbbb2222...cccc4444* ]]; then echo ahead; else echo "wrong compare: $*"; fi ;;
                        pr_sha_404)        echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
                        pr_sha_diverged)   echo diverged ;;
                      esac
                    elif [[ "$*" == *headRefOid* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_sha_superseded ]]; then echo cccc444400000000000000000000000000000000
                      else n=$(cat "$f" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$f"
                        if (( n < 3 )); then echo aaaa111100000000000000000000000000000000
                        else echo bbbb222200000000000000000000000000000000; fi
                      fi
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo 0
                    elif [[ "$CI_WATCH_STUB" == pr_sha_superseded ]]; then echo "pr checks reached" >&2; exit 1
                    else echo '[{"bucket":"pass","name":"lint"}]'; fi ;;
  # 2026-10-28: after `gh pr update-branch` the PR head AND its branch tip still named the old
  # commit on the first poll (old checks green); the new head appears on the next read with its
  # checks queued. GREEN must not come from the first poll — without CI_WATCH_SHA.
  pr_head_flip_green)
                    f="${CI_WATCH_STATE:?}"
                    if [[ -f "$f" ]]; then H=bbbb333300000000000000000000000000000000; else H=aaaa333300000000000000000000000000000000; fi
                    if [[ "$*" == *headRefName* ]]; then printf '%s\tfeat\to/r\n' "$H"
                    elif [[ "$*" == *headRefOid* ]]; then echo "$H"; touch "$f"
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api && "$*" == *actions/runs* ]]; then echo 0
                    elif [[ "${1:-}" == api && "$*" == *git/ref* ]]; then echo "$H"
                    elif [[ "${1:-}" == api ]]; then echo '[]'
                    elif [[ -f "$f" ]]; then echo '[{"bucket":"pending","name":"lint"}]'
                    else echo '[{"bucket":"pass","name":"lint"}]'; fi ;;
  # 2026-10-31: green CodeQL checks, but the repo's `CI` workflow never ran on the head (the PR
  # conflicted, GitHub created no pull_request run). pr_noci_run: never appears = named UNKNOWN;
  # pr_noci_late: the run appears on the second read = green; pr_noci_nowf: the repo has no
  # active `CI` workflow = the old verdict (green).
  # 2026-11-10 (agent-brain #478): a MERGEABLE PR whose CI run started four minutes late. pr_noci_mlate: the run
  # appears on the fifth read (beyond REQUIRE_MAX) = GREEN within the grace; pr_noci_mstuck: never = UNKNOWN after it.
  pr_noci_mlate|pr_noci_mstuck)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *actions/workflows* ]]; then echo 1
                    elif [[ "$*" == *actions/runs*select*CI* ]]; then
                      n=$(( $(cat "$f" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$f"
                      if [[ "$CI_WATCH_STUB" == pr_noci_mlate && "$n" -ge 5 ]]; then echo 1; else echo 0; fi
                    elif [[ "$*" == *actions/runs* ]]; then echo 0
                    elif [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo '[]'
                    else echo '[{"bucket":"pass","name":"Analyze (python)"}]'; fi ;;
  pr_noci_run|pr_noci_late|pr_noci_nowf)
                    f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *actions/workflows* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_noci_nowf ]]; then echo 0; else echo 1; fi
                    elif [[ "$*" == *actions/runs*select*CI* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_noci_late && -f "$f" ]]; then echo 1; else touch "$f"; echo 0; fi
                    elif [[ "$*" == *actions/runs* ]]; then echo 0
                    elif [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo UNKNOWN
                    elif [[ "${1:-}" == api ]]; then echo '[]'
                    else echo '[{"bucket":"pass","name":"Analyze (python)"},{"bucket":"pass","name":"Analyze (actions)"}]'; fi ;;
  # ...and a pending entry that is a commit STATUS (no check-run of that name) keeps waiting.
  pr_stale_status)  if [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo '[{"name":"test","conclusion":"success"}]'
                    else echo '[{"bucket":"pass","name":"test"},{"bucket":"pending","name":"ci/external"}]'; fi ;;
  # 2026-10-19: GitHub's rate limit (three sessions, one account). `pr checks` answers by the
  # comma list CI_WATCH_RL_SEQ, one element per call, the last one repeating:
  # rl = primary wording, rl2 = secondary wording (HTTP 403), pending, green.
  # `gh api rate_limit` names an exhausted resource's reset only when CI_WATCH_RL_PRIMARY is set.
  pr_rl)            f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *rate_limit* ]]; then [[ -n "${CI_WATCH_RL_PRIMARY:-}" ]] && date +%s; exit 0; fi
                    if [[ "${1:-}" == pr && "${2:-}" == checks ]]; then
                      n=$(cat "$f" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$f"
                      IFS=, read -r -a seq <<<"${CI_WATCH_RL_SEQ:?}"
                      s=${seq[n-1]:-${seq[${#seq[@]}-1]}}
                      case "$s" in
                        rl)      echo "GraphQL: API rate limit already exceeded for user ID 1234." >&2; exit 1 ;;
                        rl2)     echo "HTTP 403: You have exceeded a secondary rate limit. Please wait a few minutes before you try again." >&2; exit 1 ;;
                        pending) echo '[{"bucket":"pending","name":"lint"}]' ;;
                        green)   echo '[{"bucket":"pass","name":"lint"}]' ;;
                      esac
                    elif [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    else echo 0; fi ;;
  # ...the same on a call whose errors the watch swallows (mergeable): two blocked reads, then fine.
  pr_rl_view)       f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *rate_limit* ]]; then exit 0; fi
                    if [[ "$*" == *mergeable* ]]; then
                      n=$(cat "$f" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$f"
                      if (( n <= 2 )); then echo "HTTP 429: Too Many Requests" >&2; exit 1; fi
                      echo MERGEABLE
                    elif [[ "$*" == *headRefOid* ]]; then echo 3429ad2e44c66a393de8354938717ffafaf6d26b
                    elif [[ "${1:-}" == api ]]; then echo 0
                    else echo '[{"bucket":"pass","name":"lint"}]'; fi ;;
  # ...and in ref mode: six rate-limited reads of the runs (the old code gave up after five).
  ref_rl)           f="${CI_WATCH_STATE:?}"
                    if [[ "$*" == *rate_limit* ]]; then exit 0; fi
                    [[ "$*" == */commits/* ]] && { echo abc123; exit 0; }
                    n=$(cat "$f" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$f"
                    if (( n <= 6 )); then echo "gh: API rate limit exceeded for user ID 1234. (HTTP 403)" >&2; exit 1; fi
                    echo '[{"headBranch":"main","headSha":"abc123","status":"completed","conclusion":"success","name":"CI"}]' ;;
  # 2026-10-19: right after a push the PR still lists the OLD head (aaaa…) and its RED checks,
  # while the branch ref is already at the pushed commit (bbbb…). pr_tip_lag: the PR catches up
  # on the second read and its checks are green; pr_tip_stuck: it never catches up;
  # pr_tip_synced_red: control — PR head == branch tip, the red is real.
  pr_tip_lag|pr_tip_stuck|pr_tip_synced_red)
                    f="${CI_WATCH_STATE:?}"
                    old=aaaa111100000000000000000000000000000000; new=bbbb222200000000000000000000000000000000
                    if [[ "$CI_WATCH_STUB" == pr_tip_synced_red ]]; then old=$new; fi
                    if [[ "$*" == *headRefName* ]]; then
                      if [[ "$CI_WATCH_STUB" == pr_tip_lag && -f "$f" ]]; then printf '%s\tfeature\towner/repo\n' "$new"
                      else touch "$f"; printf '%s\tfeature\towner/repo\n' "$old"; fi
                    elif [[ "$*" == *git/ref/heads/feature* ]]; then echo "$new"
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo 0
                    elif [[ "$CI_WATCH_STUB" == pr_tip_lag && -f "$f" ]]; then echo '[{"bucket":"pass","name":"lint"}]'
                    else echo '[{"bucket":"pass","name":"lint"},{"bucket":"fail","name":"test"}]'; fi ;;
  # 2026-10-25: PR head AND branch tip already name the pushed commit, but `pr checks` still
  # lists the OLD commit's red job. The head commit's check-runs tell: pr_oldred_flip has none
  # yet, then the list turns green; pr_oldred_stuck: the job is still running on the head and
  # the list never updates; pr_oldred_real: control — the job failed on the head, red stands;
  # pr_oldred_status: control — the failing entry is a commit status (no check-run of that name).
  pr_oldred_flip|pr_oldred_stuck|pr_oldred_real|pr_oldred_status)
                    f="${CI_WATCH_STATE:?}"; sha=bbbb222200000000000000000000000000000000
                    if [[ "$*" == *headRefName* ]]; then printf '%s\tfeature\towner/repo\n' "$sha"
                    elif [[ "$*" == *headRefOid* ]]; then echo "$sha"
                    elif [[ "$*" == *git/ref/heads/feature* ]]; then echo "$sha"
                    elif [[ "$*" == *check-runs* ]]; then
                      case "$CI_WATCH_STUB" in
                        pr_oldred_flip)   echo '[]' ;;
                        pr_oldred_stuck)  echo '[{"name":"lint","conclusion":null}]' ;;
                        pr_oldred_real)   echo '[{"name":"lint","conclusion":"failure"}]' ;;
                        pr_oldred_status) echo '[{"name":"build","conclusion":"success"}]' ;;
                      esac
                    elif [[ "${1:-}" == pr && "${2:-}" == view ]]; then echo MERGEABLE
                    elif [[ "${1:-}" == api ]]; then echo 0
                    elif [[ "$CI_WATCH_STUB" == pr_oldred_flip && -f "$f" ]]; then echo '[{"bucket":"pass","name":"lint"}]'
                    else touch "$f"; echo '[{"bucket":"fail","name":"lint"}]'; fi ;;
esac
}
# Since weak-checks S23 an unreadable open-run read is a wait, not green. Most arms answer every call with one
# generic reply (checks JSON, MERGEABLE) and were never about that read: their generic reply to the head read and to
# the open-run count is mapped to a fixed sha and to 0 here, AFTER the arm ran (its call log and sleep stay). A
# deliberate head value ("none", a sha) and the arms that test the read itself (pr_run_*) are passed through.
out=$(arm "$@"); rc=$?
case "$CI_WATCH_STUB" in pr_run_*) ;; *)
  if (( rc == 0 )) && [[ "$*" == *"--json headRefOid --jq .headRefOid"* && "$out" =~ ^(\[|\{|MERGEABLE|UNKNOWN|CONFLICTING) && "$out" != *fail* ]]; then
    out=3429ad2e44c66a393de8354938717ffafaf6d26b
  elif (( rc == 0 )) && [[ "$*" == *'select(.status != "completed")] | length'* && ! "$out" =~ ^[0-9]+$ ]]; then
    out=0
  elif (( rc == 0 )) && [[ "$*" == *"/check-runs?per_page=100"* && "$out" == '[{"bucket"'* ]]; then
    # the head is a real sha now, so the old-red check reads the head's check-runs: a generic arm's red is the
    # head's own red (before, the unreadable head kept that check out and the red stood)
    out='[{"name":"stub","conclusion":"failure"}]'
  fi ;;
esac
[[ -n "$out" ]] && printf '%s\n' "$out"
exit "$rc"
STUB
chmod +x "$TMP/gh"
# Fake clock for cases that must not depend on real runtime: with CI_WATCH_FAKE_CLOCK set,
# `sleep N` returns at once and advances an offset that `date +%s` adds to the real time.
# Unset, both pass straight through to the real commands.
REAL_DATE=$(command -v date); REAL_SLEEP=$(command -v sleep)
export REAL_DATE REAL_SLEEP
cat > "$TMP/date" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${CI_WATCH_FAKE_CLOCK:-}" && "$*" == "+%s" ]]; then
  echo $(( $("$REAL_DATE" +%s) + $(cat "$CI_WATCH_FAKE_CLOCK" 2>/dev/null || echo 0) ))
else exec "$REAL_DATE" "$@"; fi
STUB
cat > "$TMP/sleep" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${CI_WATCH_FAKE_CLOCK:-}" ]]; then
  o=$(cat "$CI_WATCH_FAKE_CLOCK" 2>/dev/null || echo 0); echo $(( o + ${1%%.*} )) >"$CI_WATCH_FAKE_CLOCK"
else exec "$REAL_SLEEP" "$@"; fi
STUB
chmod +x "$TMP/date" "$TMP/sleep"
export PATH="$TMP:$PATH"
export CI_WATCH_POLL=0
# The one-watch-per-target lock (point 6) lives in the fixture's own folder, never in the real $HOME.
export CI_WATCH_LOCK_DIR="$TMP/locks"
# Rate-limit waits in the fixtures: no backoff, no reset slack (a case that needs real time sets its own).
export CI_WATCH_RL_BACKOFF=0 CI_WATCH_RL_MARGIN=0
# The script under test; point it at an older copy to run the fixtures as a negative control.
WATCH="${CI_WATCH_SCRIPT:-$HERE/ci-watch.sh}"

fails=0
check() { # label scenario expected_rc mode target timeout
  # A case that expects a verdict (GREEN 0, RED 1) gets 30 s by default: the deadline only cuts such a case short
  # (Windows train review 2026-11-29: "pr unparseable once, then green" ended rc=2 in the full lint under load and
  # passed alone - its two polls did not fit the old 5 s). A case that expects the deadline names its own timeout.
  local label="$1" scen="$2" want="$3" mode="$4" target="$5" to="${6:-}"
  [[ -z "$to" ]] && { [[ "$want" == 0 || "$want" == 1 ]] && to=30 || to=5; }
  rm -f "$TMP/state-$scen" "$TMP/state-$scen".*   # each case starts from a fresh stub state
  local t0=$SECONDS
  CI_WATCH_STUB="$scen" CI_WATCH_STATE="$TMP/state-$scen" \
    bash "$WATCH" "$mode" owner/repo "$target" "$to" >"$TMP/out" 2>&1
  local got=$?
  if [[ "$got" == "$want" ]]; then echo "  OK   $label (rc=$got)"
  else echo "  FAIL $label: rc=$got wanted $want (after $((SECONDS - t0)) s of a ${to} s deadline)"
    sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); fi
}

echo "=== ci-watch fixtures ==="
check "pr all green"                    pr_green   0 pr 12
check "pr one failing check"            pr_red     1 pr 12
check "pr: a cancelled job without steps is RED and named as never started" pr_never_started 1 pr 12
grep -q "never started.*portability (macos-latest)" "$TMP/out" && ! grep -q "never started.*ubuntu" "$TMP/out" \
  && echo "  OK   the red names the job that never got a runner, not the one that ran" \
  || { echo "  FAIL never-started job not named (or the real failure was): $(cat "$TMP/out")"; fails=$((fails+1)); }
check "pr failed check while another runs = RED at once" pr_fail_pending 1 pr 12 30
grep -q "still running" "$TMP/out" && echo "  OK   early red names the running checks" \
  || { echo "  FAIL early red does not name the running checks"; fails=$((fails+1)); }
export CI_WATCH_WAIT_ALL=1
check "wait-all: a failed check while another runs keeps waiting until the deadline" pr_fail_pending 2 pr 12 2
check "wait-all: once nothing runs, RED with the failing names" pr_fail_then_done 1 pr 12 30
grep -q "RED: owner/repo PR #12 — 1 failing/cancelled check(s): python-floor" "$TMP/out" \
  && echo "  OK   wait-all: the verdict names the failing check" \
  || { echo "  FAIL wait-all: names missing"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
unset CI_WATCH_WAIT_ALL
check "pr cancelled check while another runs = wait, timeout(2)" pr_cancel_pending 2 pr 12 2
check "pr cancel superseded by a green run of the same check = GREEN" pr_cancel_superseded 0 pr 12
check "ref cancelled run superseded by a newer run on the same commit = GREEN" ref_cancel_superseded 0 ref main
echo 0 > "$TMP/fakeclock-q1"
CI_WATCH_POLL=10 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-q1" \
  check "ref run queued 30 s past a 20 s deadline, then green = GREEN (queue extends)" ref_queued_flip 0 ref main 20
echo 0 > "$TMP/fakeclock-q2"
CI_WATCH_POLL=10 CI_WATCH_QUEUE_CEILING=40 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-q2" \
  check "ref run queued past the queue ceiling = unknown(2)" ref_queued_forever 2 ref main 20
check "pr zero checks = wait, then timeout(2)"  pr_zero          2 pr 12 2
check "pr 'no checks reported' waits, then timeout(2)" pr_nochecks 2 pr 12 2
check "pr 'no checks' then green"       pr_nochecks_flip 0 pr 12
check "pr pending then green"           pr_flip    0 pr 12
check "gh hard error = unknown"         gh_broken  2 pr 12
# rc 2 alone also passes on a deadline UNKNOWN under load (Windows review of #715): the output must name the reason
grep -q "gh pr checks failed (rc=1): .*HTTP 500 boom" "$TMP/out" && echo "  OK   the hard-error verdict names the failed gh call" \
  || { echo "  FAIL the hard-error verdict does not name the failed gh call"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
check "one network timeout, then green = GREEN" net_flip 0 pr 12 30
check "gh without a connection once, then green = GREEN" net_offline 0 pr 12 30
check "network down on every poll = unknown(2)" net_dead 2 pr 12 30
check "pr unparseable once, then green" pr_garbage_flip 0 pr 12
check "pr unparseable three polls = unknown(2)" pr_garbage 2 pr 12 30
grep -q "3 polls in a row" "$TMP/out" && echo "  OK   unknown names the repeated unparseable reply" \
  || { echo "  FAIL unknown verdict does not name the repeat"; fails=$((fails+1)); }
check "ref unparseable once, then green" ref_garbage_flip 0 ref v9.9.9
check "conflicted PR (no-checks wording) = named unknown(2), no wait" pr_conflict      2 pr 12 30
grep -q "CONFLICTING" "$TMP/out" && echo "  OK   conflict verdict names CONFLICTING" \
  || { echo "  FAIL conflict verdict does not name CONFLICTING"; fails=$((fails+1)); }
check "conflicted PR (zero checks) = named unknown(2), no wait"       pr_conflict_zero 2 pr 12 30
grep -q "rebase" "$TMP/out" && echo "  OK   conflict verdict says rebase" \
  || { echo "  FAIL conflict verdict does not say rebase"; fails=$((fails+1)); }
check "ONE stale CONFLICTING read heals, watch turns green"           pr_conflict_stale 0 pr 12
grep -q "two consecutive reads" "$TMP/out" && { echo "  FAIL stale single read produced the verdict"; fails=$((fails+1)); } \
  || echo "  OK   single stale read did not verdict"
check "green checks + real conflict = unknown(2), NOT green"          pr_green_conflict 2 pr 12 30
grep -q "STALE" "$TMP/out" && echo "  OK   green-but-conflicting verdict names stale checks" \
  || { echo "  FAIL verdict does not explain stale green checks"; fails=$((fails+1)); }
check "green checks + stale conflict read heals to green"             pr_green_conflict_stale 0 pr 12
check "green checks, CI workflow never ran on the head = named unknown(2)" pr_noci_run 2 pr 12 30
grep -q "has no run on head" "$TMP/out" && echo "  OK   missing-run verdict names the workflow and the head" \
  || { echo "  FAIL missing-run verdict unnamed"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
check "CI workflow run appears on the second read = GREEN"            pr_noci_late 0 pr 12 30
CI_WATCH_POLL=10 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-ml" \
  check "mergeable PR, CI run starts after the fourth read = GREEN (grace)" pr_noci_mlate 0 pr 12 120
CI_WATCH_POLL=10 CI_WATCH_REQUIRE_GRACE=20 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-ms" \
  check "mergeable PR, CI run never starts = named unknown(2) after the grace" pr_noci_mstuck 2 pr 12 120
grep -q "mergeable: MERGEABLE" "$TMP/out" && echo "  OK   the late-run verdict names the mergeable state, no conflict claim" \
  || { echo "  FAIL late-run verdict"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
check "repo without an active CI workflow = old verdict, GREEN"       pr_noci_nowf 0 pr 12 30
CI_WATCH_REQUIRE_WORKFLOW='' check "required workflow switched off = GREEN" pr_noci_run 0 pr 12 30
check "ref (tag) success"               ref_green  0 ref v9.9.9
check "ref (tag) failure"               ref_red    1 ref v9.9.9
check "ref never appears = timeout(2)"  ref_absent 2 ref v9.9.9 2
# point 11: a ref no workflow runs for ends at once with the reason - not after its timeout (8 s here; the old watch
# polled until the deadline and gave no reason, so both checks below are red against it).
t_nt=$SECONDS
check "ref with no push trigger and no PR = UNKNOWN(2)"  ref_no_trigger 2 ref feat/x 8
(( SECONDS - t_nt < 5 )) && echo "  OK   ... at once, not at its deadline ($((SECONDS - t_nt)) s)" || { echo "  FAIL waited $((SECONDS - t_nt)) s of 8 for a run that cannot come"; fails=$((fails + 1)); }
grep -q "no run can come for ref 'feat/x'" "$TMP/out" && echo "  OK   ... and names why no run can come" || { echo "  FAIL no reason given: $(head -c 300 "$TMP/out")"; fails=$((fails + 1)); }
check "ref without push trigger but with an open PR: waits, then GREEN"  ref_no_trigger_pr 0 ref feat/x
check "ref the push trigger covers: waits, then GREEN"  ref_no_trigger_main 0 ref main
check "ref: green side-workflow + red CI on the same commit = RED"  ref_mixed   1 ref main
check "ref: green run of an OLDER commit does not count = timeout(2)" ref_oldsha 2 ref main 2
check "ref: one workflow of the tip still running = no verdict, timeout(2)" ref_partial 2 ref main 2
check "ref: comment-triggered run in progress on the tip does not hold the verdict = GREEN" ref_comment_noise 0 ref main
check "ref: red comment-triggered run on the tip does not turn it red (control) = GREEN" ref_comment_noise_red 0 ref main
check "ref: only comment-triggered runs on the tip = no run of its own, timeout(2)" ref_comment_only 2 ref main 2
check "ref: bare commit sha, run green = GREEN"  ref_sha     0 ref abc1234
check "ref: bare commit sha, run red = RED"      ref_sha_red 1 ref abc1234
check "ref: cancelled run of a superseded commit, green tip = GREEN" ref_superseded 0 ref main
grep -q "superseded, not red" "$TMP/out" && echo "  OK   superseded run is named, not judged" \
  || { echo "  FAIL superseded run not named"; fails=$((fails+1)); }
grep -q "clock restarted (move 1 of" "$TMP/out" && echo "  OK   the move restarts the clock and is counted" \
  || { echo "  FAIL move not logged with a restarted clock"; fails=$((fails+1)); }
check "ref: cancelled while the ref still points at it = RED (control)" ref_cancelled_stays 1 ref main
check "ref: ref keeps moving = unknown(2) naming the moves" ref_moves_forever 2 ref main 30
grep -q "moved 6 times" "$TMP/out" && echo "  OK   endless moves end as UNKNOWN naming the count" \
  || { echo "  FAIL endless moves not named"; fails=$((fails+1)); }
check "gh hard error in ref mode"       gh_broken  2 ref v9.9.9
# Measured 2026-12-03: in ref mode the stub fails already at the commits call that resolves the ref, which reads as
# "not resolvable yet" and ends on the DEADLINE - the runs-call hard-error path is not reached. The case asserts that
# real path (a named debt in the changelog), so it no longer passes as if it proved a hard-error verdict.
grep -q "not resolvable on owner/repo yet" "$TMP/out" && grep -q "timeout after 5s" "$TMP/out" \
  && echo "  OK   ref mode: a gh hard error on the ref ends on the deadline, naming the unresolvable ref (named debt)" \
  || { echo "  FAIL ref mode: the gh hard error no longer ends as the named deadline UNKNOWN - read the output, update the case"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
grep -q "not resolvable on owner/repo yet (gh rc=[1-9]" "$TMP/out" \
  && echo "  OK   ref mode: the wait names the gh failure behind the empty answer" \
  || { echo "  FAIL ref mode: the wait does not name the gh failure behind it"; fails=$((fails+1)); }
check "pr: repo without workflows = NO-CI(3) at once" pr_noci          3 pr 12 30
grep -q "not green" "$TMP/out" && echo "  OK   no-CI verdict says not green" \
  || { echo "  FAIL no-CI verdict does not say not green"; fails=$((fails+1)); }
check "pr: 'no checks' wording + no workflows = NO-CI(3)" pr_noci_nochecks 3 pr 12 30
check "pr: zero checks, workflows exist = wait, timeout(2)" pr_zero_hasci 2 pr 12 2
check "pr: zero checks, count unreadable = wait, timeout(2)" pr_zero_apierr 2 pr 12 2
check "pr: zero checks from a fork = unknown(2), not a wait" pr_zero_fork 2 pr 12 2
grep -aq "comes from a fork" "$TMP/out" && echo "  OK   the fork verdict names the fork (a plain timeout would not)" \
  || { echo "  FAIL the fork verdict does not name the fork"; fails=$((fails+1)); }
check "ref: repo without workflows = NO-CI(3)"         ref_noci        3 ref main 30
check "pr: stale check-run (in_progress + conclusion success) = GREEN without waiting for the status" pr_stale_green 0 pr 12 30
grep -q "left the status stale" "$TMP/out" && echo "  OK   stale check-run is named in the output" \
  || { echo "  FAIL stale check-run not named"; fails=$((fails+1)); }
check "pr: stale check-run with conclusion failure = RED"           pr_stale_red     1 pr 12 30
check "pr: check-run genuinely running (conclusion null) = wait, timeout(2)" pr_stale_running 2 pr 12 2
grep -q "left the status stale" "$TMP/out" && { echo "  FAIL running check-run was called stale"; fails=$((fails+1)); } \
  || echo "  OK   running check-run was not called stale"
check "pr: pending commit status without a check-run = wait, timeout(2)" pr_stale_status 2 pr 12 2
check "pr: listed checks green, a workflow run still open = wait, timeout(2)" pr_run_open 2 pr 12 2
check "pr: listed checks green, the open run completes = GREEN"          pr_run_flip 0 pr 12 30
check "pr: listed checks green, open runs unreadable on every poll = unknown(2), not GREEN" pr_run_unread 2 pr 12 30
grep -q "unreadable 3 polls in a row" "$TMP/out" && echo "  OK   the unknown verdict names the unreadable open-run read" \
  || { echo "  FAIL unreadable open-run read not named"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
check "pr: open runs unreadable once, then 0 = GREEN after the wait" pr_run_unread_flip 0 pr 12 30
check "pr: head flips after the first green poll = no GREEN, waits, timeout(2)" pr_head_flip_green 2 pr 12 3
CI_WATCH_SHA=bbbb2222 check "pr: CI_WATCH_SHA, head still old, then flips = GREEN on the new head" pr_head_lag 0 pr 12 30
CI_WATCH_SHA=bbbb2222 check "pr: CI_WATCH_SHA, head never reaches it = wait, timeout(2)"   pr_head_stuck 2 pr 12 2
check "pr: without CI_WATCH_SHA the old head's green counts (unchanged behaviour)"        pr_head_stuck 0 pr 12 30
CI_WATCH_SHA=bbbb2222 check "pr: CI_WATCH_SHA superseded (ancestor of the head) = unknown(2) at once" pr_sha_superseded 2 pr 12 30
grep -q "bound sha bbbb222 is superseded .*head is now cccc444" "$TMP/out" && ! grep -q "pr checks reached" "$TMP/out" \
  && echo "  OK   the superseded verdict names both shas, before any checks are read" \
  || { echo "  FAIL superseded verdict does not name both shas or came late"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
CI_WATCH_SHA=bbbb2222 check "pr: CI_WATCH_SHA not visible yet (compare 404), then head reaches it = GREEN" pr_sha_404 0 pr 12 30
CI_WATCH_SHA=bbbb2222 check "pr: CI_WATCH_SHA not an ancestor (diverged), then head reaches it = GREEN"   pr_sha_diverged 0 pr 12 30
grep -q "superseded" "$TMP/out" && { echo "  FAIL a non-ancestor was called superseded"; fails=$((fails+1)); } \
  || echo "  OK   a non-ancestor keeps waiting, not superseded"
echo 0 > "$TMP/fakeclock-r1"
CI_WATCH_POLL=10 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-r1" \
  check "pr: deadline passes while a check-run runs, then green = GREEN (point 8)" pr_running_flip 0 pr 12 20
grep -q "still running (oldest started" "$TMP/out" && echo "  OK   the extension names the running check-runs" \
  || { echo "  FAIL extension not named"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
echo 0 > "$TMP/fakeclock-r2"
CI_WATCH_POLL=10 CI_WATCH_RUN_CEILING=50 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-r2" \
  check "pr: a check-run running past the ceiling = timeout(2)" pr_running_stuck 2 pr 12 20
echo 0 > "$TMP/fakeclock-r3"
CI_WATCH_POLL=10 CI_WATCH_FAKE_CLOCK="$TMP/fakeclock-r3" \
  check "pr: a check-run that started long before the ceiling = timeout(2) at the deadline" pr_running_old 2 pr 12 20
grep -q "still running" "$TMP/out" && { echo "  FAIL an old run extended the deadline"; fails=$((fails+1)); } \
  || echo "  OK   an old run does not extend the deadline"
check "pr: PR head behind its branch tip, old head red, then catches up green = GREEN"  pr_tip_lag 0 pr 12 30
grep -q "has not caught up with" "$TMP/out" && echo "  OK   the lagging head is named" \
  || { echo "  FAIL lagging head not named"; fails=$((fails+1)); }
check "pr: PR head never reaches its branch tip, old head red = no verdict, timeout(2)" pr_tip_stuck 2 pr 12 2
grep -q "CI-WATCH RED" "$TMP/out" && { echo "  FAIL the old head's red was reported"; fails=$((fails+1)); } \
  || echo "  OK   the old head's red was not reported"
check "pr: PR head == branch tip, red = RED (control)"                                    pr_tip_synced_red 1 pr 12 30
check "pr: head synced, listed red is the old run's, head has no runs yet, then green = GREEN" pr_oldred_flip 0 pr 12 30
grep -q "the old run's red" "$TMP/out" && echo "  OK   the old run's red is named" \
  || { echo "  FAIL old run's red not named"; fails=$((fails+1)); }
check "pr: head synced, old red listed, head job still running = no verdict, timeout(2)" pr_oldred_stuck 2 pr 12 2
grep -q "CI-WATCH RED" "$TMP/out" && { echo "  FAIL the old run's red was reported"; fails=$((fails+1)); } \
  || echo "  OK   the old run's red was not reported"
check "pr: head synced, the job failed on the head = RED (control)"                       pr_oldred_real 1 pr 12 30
check "pr: failing entry is a commit status, no check-run of that name = RED (control)"    pr_oldred_status 1 pr 12 30

# Rate limit (2026-10-19): a blocked answer is a wait, never a verdict and never an early exit.
blocked_is() { # label n — the last run printed exactly n BLOCKED lines
  local got; got=$(grep -c '^CI-WATCH BLOCKED: GitHub API rate limit — waiting until' "$TMP/out")
  if [[ "$got" == "$2" ]]; then echo "  OK   $1 ($got BLOCKED line(s))"
  else echo "  FAIL $1: $got BLOCKED line(s), wanted $2"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); fi
}
CI_WATCH_RL_SEQ=rl,rl,rl,green check "pr: three rate-limited answers (secondary), then green = GREEN" pr_rl 0 pr 12 30
blocked_is "one block, one BLOCKED line" 1
grep -q "polling resumed" "$TMP/out" && echo "  OK   the end of the block is named" \
  || { echo "  FAIL end of block not named"; fails=$((fails+1)); }
CI_WATCH_RL_PRIMARY=1 CI_WATCH_RL_SEQ=rl,green check "pr: primary limit exhausted, wait for its reset, then green = GREEN" pr_rl 0 pr 12 30
grep -q "primary limit exhausted, reset" "$TMP/out" && echo "  OK   the primary reset is what the wait follows" \
  || { echo "  FAIL primary reset not used"; fails=$((fails+1)); }
CI_WATCH_RL_SEQ=rl2,pending,rl2,rl2,green check "pr: two separate blocks (secondary wording, HTTP 403) = GREEN" pr_rl 0 pr 12 30
blocked_is "two blocks, two BLOCKED lines" 2
# The blocked time must not eat the verdict timeout: a block of 600-750 s (fake clock — no real
# waiting, so a slow runner cannot flip it) against a 60 s timeout, then one more poll after it.
# Counted against the timeout, this ends UNKNOWN; the real runtime only has to stay under 60 s.
rm -f "$TMP/fakeclock"
CI_WATCH_FAKE_CLOCK="$TMP/fakeclock" CI_WATCH_RL_BACKOFF=600 CI_WATCH_RL_SEQ=rl,pending,green \
  check "pr: a block longer than the timeout extends the deadline = GREEN" pr_rl 0 pr 12 60
grep -q "next try\|waiting until" "$TMP/out" && [[ $(cat "$TMP/fakeclock") -ge 600 ]] \
  && echo "  OK   the fake clock advanced past the timeout ($(cat "$TMP/fakeclock")s blocked)" \
  || { echo "  FAIL fake clock did not advance past the timeout"; fails=$((fails+1)); }
CI_WATCH_RL_CEILING=0 CI_WATCH_RL_SEQ=rl check "pr: rate-limited past the ceiling = UNKNOWN(2)" pr_rl 2 pr 12 30
grep -q "rate-limited for .*do NOT read as green" "$TMP/out" && echo "  OK   ceiling verdict names the block and says not green" \
  || { echo "  FAIL ceiling verdict not named"; fails=$((fails+1)); }
blocked_is "ceiling: BLOCKED announced before giving up" 1
check "pr: rate-limited mergeable read (errors swallowed there) = waits, GREEN" pr_rl_view 0 pr 12 30
blocked_is "a swallowed call's block is announced too" 1
check "ref: six rate-limited runs reads, then green = GREEN" ref_rl 0 ref main 30
blocked_is "ref: one block, one BLOCKED line" 1

# --- point 6: one watch per target on this machine ------------------------------------
# A second watch on the same PR attaches to the first: same verdict and rc, no gh call of its own.
rm -f "$TMP/state-pr_slow".*
CI_WATCH_STUB=pr_slow CI_WATCH_STATE="$TMP/state-pr_slow" bash "$WATCH" pr owner/repo 77 30 >"$TMP/solo" 2>&1
solo=$(wc -l < "$TMP/state-pr_slow.calls" | tr -d ' ')
rm -f "$TMP/state-pr_slow".*
CI_WATCH_STUB=pr_slow CI_WATCH_STATE="$TMP/state-pr_slow" bash "$WATCH" pr owner/repo 77 30 >"$TMP/first" 2>&1 &
first=$!
"$REAL_SLEEP" 0.3
CI_WATCH_STUB=pr_slow CI_WATCH_STATE="$TMP/state-pr_slow" bash "$WATCH" pr owner/repo 77 30 >"$TMP/second" 2>&1
rc2=$?; wait "$first"; rc1=$?
both=$(wc -l < "$TMP/state-pr_slow.calls" | tr -d ' ')
# point 9: the attached call reads the PR head ONCE at the verdict, to check it is the head the verdict was for
if [[ "$rc1" == 0 && "$rc2" == 0 && "$both" == "$(( solo + 1 ))" ]] && grep -q "CI-WATCH SHARED" "$TMP/second" \
   && grep -q "CI-WATCH GREEN" "$TMP/second"; then
  echo "  OK   second watch on the same PR attaches: rc $rc1/$rc2, gh calls $both = one watch alone ($solo) + one head read"
else
  echo "  FAIL second watch on the same PR: rc $rc1/$rc2, gh calls $both vs alone $solo"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
# ...a watch on ANOTHER PR does not attach (control).
rm -f "$TMP/state-pr_slow".*
CI_WATCH_STUB=pr_slow CI_WATCH_STATE="$TMP/state-pr_slow" bash "$WATCH" pr owner/repo 77 30 >"$TMP/first" 2>&1 &
first=$!
"$REAL_SLEEP" 0.3
CI_WATCH_STUB=pr_slow CI_WATCH_STATE="$TMP/state-pr_slow" bash "$WATCH" pr owner/repo 78 30 >"$TMP/second" 2>&1
wait "$first"
if [[ "$(grep -c '^next: this watch is over' "$TMP/second")" == 1 ]]; then
  echo "  OK   a verdict names the next move, once"
else echo "  FAIL the verdict does not name the next move exactly once"; fails=$((fails+1)); fi
if ! grep -q "CI-WATCH SHARED" "$TMP/second" && grep -q "CI-WATCH GREEN" "$TMP/second"; then
  echo "  OK   a watch on another PR polls on its own (control)"
else
  echo "  FAIL a watch on another PR attached or failed"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
# point 9 (2026-11-28): the owner's verdict was for the PREVIOUS head - an attached call armed after a push
# does not take it over, it watches the head the PR shows now.
OLD_HEAD=1111111111111111111111111111111111111111; NEW_HEAD=2222222222222222222222222222222222222222
shared_heads() { # $1 = the attached call's head
  rm -f "$TMP/state-pr_head".*
  CI_WATCH_STUB=pr_slow_head STUB_HEAD=$OLD_HEAD CI_WATCH_STATE="$TMP/state-pr_head" bash "$WATCH" pr owner/repo 80 30 >"$TMP/first" 2>&1 &
  first=$!
  "$REAL_SLEEP" 0.3
  CI_WATCH_STUB=pr_slow_head STUB_HEAD=$1 CI_WATCH_STATE="$TMP/state-pr_head" bash "$WATCH" pr owner/repo 80 30 >"$TMP/second" 2>&1
  rc2=$?; wait "$first"; rc1=$?
  own=$(cat "$TMP/state-pr_head.calls-$1" 2>/dev/null | wc -l | tr -d ' ')
}
shared_heads $NEW_HEAD
if [[ "$rc2" == 0 ]] && grep -q "CI-WATCH SHARED" "$TMP/second" && grep -q "not taken over" "$TMP/second" \
   && grep -q "CI-WATCH GREEN" "$TMP/second" && (( own > 1 )); then
  echo "  OK   an owner's verdict for an older head is not taken over: the attached call watched ${NEW_HEAD:0:7} itself ($own gh calls)"
else
  echo "  FAIL attached call took over a verdict for another head: rc $rc2, own gh calls $own"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
grep -q "measured for $OLD_HEAD, PR #80 head is now $NEW_HEAD" "$TMP/second" && echo "  OK   ... and names the head the verdict was for" \
  || { echo "  FAIL ... the note does not name the owner's head"; fails=$((fails+1)); }
# control: the same race with the SAME head - the verdict is taken over, one head read of its own.
shared_heads $OLD_HEAD
if [[ "$rc1" == 0 && "$rc2" == 0 ]] && grep -q "CI-WATCH GREEN" "$TMP/second" && ! grep -q "not taken over" "$TMP/second"; then
  echo "  OK   control: an owner's verdict for the current head is taken over (rc $rc1/$rc2)"
else
  echo "  FAIL control: same head not taken over: rc $rc1/$rc2"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
# ...and an UNKNOWN is handed on under the same rule: reached on another head, or on an unreadable one, it is not
# replayed - the attached call watches its head itself. $1 = owner's head, $2 = attached call's head.
shared_unknown() {
  rm -f "$TMP/state-pr_unk".*
  CI_WATCH_STUB=pr_slow_unknown STUB_HEAD=$1 CI_WATCH_STATE="$TMP/state-pr_unk" bash "$WATCH" pr owner/repo 81 60 >"$TMP/first" 2>&1 &
  first=$!
  "$REAL_SLEEP" 0.3
  CI_WATCH_STUB=pr_slow_unknown STUB_HEAD=$2 CI_WATCH_STATE="$TMP/state-pr_unk" bash "$WATCH" pr owner/repo 81 60 >"$TMP/second" 2>&1
  rc2=$?; wait "$first"; rc1=$?
}
shared_unknown $OLD_HEAD $NEW_HEAD
if [[ "$rc1" == 2 && "$rc2" == 0 ]] && grep -q "not taken over" "$TMP/second" && grep -q "measured for $OLD_HEAD" "$TMP/second" \
   && grep -q "CI-WATCH GREEN" "$TMP/second"; then
  echo "  OK   an owner's UNKNOWN on an older head is not replayed: the attached call watched ${NEW_HEAD:0:7} (rc $rc1/$rc2)"
else
  echo "  FAIL owner's UNKNOWN on an older head was replayed: rc $rc1/$rc2"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
shared_unknown none $NEW_HEAD
if [[ "$rc1" == 2 && "$rc2" == 0 ]] && grep -q "no sha recorded" "$TMP/second" && grep -q "CI-WATCH GREEN" "$TMP/second"; then
  echo "  OK   an owner's UNKNOWN on an unreadable head is not replayed (rc $rc1/$rc2)"
else
  echo "  FAIL owner's UNKNOWN on an unreadable head was replayed: rc $rc1/$rc2"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
shared_unknown $OLD_HEAD $OLD_HEAD
if [[ "$rc1" == 2 && "$rc2" == 2 ]] && grep -q "CI-WATCH UNKNOWN" "$TMP/second" && ! grep -q "not taken over" "$TMP/second"; then
  echo "  OK   control: an owner's UNKNOWN on the current head is replayed (rc $rc1/$rc2)"
else
  echo "  FAIL control: UNKNOWN on the current head not replayed: rc $rc1/$rc2"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
# ...and in ref mode: the owner judged the tip it last read; the ref has moved for the attached call.
shared_tips() { # $1 = the attached call's tip
  rm -f "$TMP/state-ref_head".*
  CI_WATCH_STUB=ref_slow_head STUB_HEAD=$OLD_HEAD CI_WATCH_STATE="$TMP/state-ref_head" bash "$WATCH" ref owner/repo main 30 >"$TMP/first" 2>&1 &
  first=$!
  "$REAL_SLEEP" 0.3
  CI_WATCH_STUB=ref_slow_head STUB_HEAD=$1 CI_WATCH_STATE="$TMP/state-ref_head" bash "$WATCH" ref owner/repo main 30 >"$TMP/second" 2>&1
  rc2=$?; wait "$first"; rc1=$?
  own=$(cat "$TMP/state-ref_head.calls-$1" 2>/dev/null | wc -l | tr -d ' ')
}
shared_tips $NEW_HEAD
if [[ "$rc2" == 0 ]] && grep -q "CI-WATCH SHARED" "$TMP/second" && grep -q "not taken over" "$TMP/second" \
   && grep -q "measured for $OLD_HEAD, ref 'main' is now $NEW_HEAD" "$TMP/second" \
   && grep -q "CI-WATCH GREEN" "$TMP/second" && (( own > 1 )); then
  echo "  OK   ref: an owner's verdict for an older tip is not taken over: the attached call watched ${NEW_HEAD:0:7} itself ($own gh calls)"
else
  echo "  FAIL ref: attached call took over a verdict for another tip: rc $rc2, own gh calls $own"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
shared_tips $OLD_HEAD
if [[ "$rc1" == 0 && "$rc2" == 0 ]] && grep -q "CI-WATCH SHARED" "$TMP/second" && grep -q "CI-WATCH GREEN" "$TMP/second" \
   && ! grep -q "not taken over" "$TMP/second"; then
  echo "  OK   ref control: an owner's verdict for the current tip is taken over (rc $rc1/$rc2)"
else
  echo "  FAIL ref control: same tip not taken over: rc $rc1/$rc2"; sed 's/^/       /' "$TMP/second"; fails=$((fails+1))
fi
# ...and an owner that has taken the lock but not yet written its pid gets a grace before its directory is called dead
# (2026-12-05: a Linux runner removed a fresh lock between its mkdir and its pid write; two owners raced on rc.tmp).
# A directory without pid: the call waits about 2 s for a pid, then takes it over; the old code took it at once.
L_FRESH=$(printf '%s|%s|%s|%s' pr owner/repo 93 "" | cksum | tr -c '0-9\n' '-')
mkdir -p "$TMP/locks/$L_FRESH"
t0=$("$REAL_DATE" +%s)
CI_WATCH_STUB=pr_green bash "$WATCH" pr owner/repo 93 30 >"$TMP/fresh" 2>&1; rcf=$?
waited=$(( $("$REAL_DATE" +%s) - t0 ))
if [[ "$rcf" == 0 && "$waited" -ge 1 ]]; then
  echo "  OK   a lock without its pid yet gets a grace before it is taken over (${waited} s, rc $rcf)"
else
  echo "  FAIL a lock without its pid yet was taken over at once: ${waited} s, rc $rcf"; sed 's/^/       /' "$TMP/fresh"; fails=$((fails+1))
fi
rm -rf "${TMP:?}/locks/$L_FRESH"
# ...and a dead owner's leftover directory is taken over, not waited on.
mkdir -p "$TMP/locks/stale"; echo 999999 > "$TMP/locks/stale/pid"
L_STALE=$(printf '%s|%s|%s|%s' pr owner/repo 79 "" | cksum | tr -c '0-9\n' '-')
mv "$TMP/locks/stale" "$TMP/locks/$L_STALE"
check "dead owner's leftover lock is taken over" pr_green 0 pr 79

# --- argument form (2026-10-27: `pr 33 --repo x` died on an unbound variable) ------------
form() { # label expected_rc expected_text args...
  local label="$1" want="$2" text="$3"; shift 3
  CI_WATCH_STUB=pr_green CI_WATCH_STATE="$TMP/state-form" bash "$WATCH" "$@" >"$TMP/out" 2>&1
  local got=$?
  if [[ "$got" == "$want" ]] && grep -q -- "$text" "$TMP/out"; then echo "  OK   $label (rc=$got)"
  else echo "  FAIL $label: rc=$got wanted $want with '$text'"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); fi
}
form "repo not owner/name names the form"  2 "is not <owner/repo>"   pr 33 nonsense
form "pr target not a number names it"     2 "is not a PR number"     pr owner/repo --repo
form "run target not a number names it"    2 "is not a run id"        run owner/repo latest
# 2026-12-05 (macOS instance, 25 refused calls in 23 sessions): the gh flag form names the repo
form "gh form pr <n> --repo <owner/repo> is read"   0 "CI-WATCH GREEN" pr 12 --repo owner/repo 5
form "gh form pr <n> -R <owner/repo> is read"       0 "CI-WATCH GREEN" pr 12 -R owner/repo 5
form "gh form --repo=<owner/repo> is read"          0 "CI-WATCH GREEN" pr 12 --repo=owner/repo 5
form "gh form ref -R <owner/repo> <ref> is read (the pr stub has no ref run)" 2 "ref owner/repo main" ref -R owner/repo main 1
form "a flag without a value still names the form"  2 "is not"         pr 12 --repo
form "--repo <owner/repo> --pr <n> is read"         0 "CI-WATCH GREEN" --repo owner/repo --pr 12 5
form "a bare number first with --repo is the pr mode" 0 "CI-WATCH GREEN" 12 --repo owner/repo 5
form "a bare number first with owner/repo is the pr mode" 0 "CI-WATCH GREEN" 12 owner/repo 5
form "a bare number without a repo still names the usage" 2 "usage:" 12
form "--repo <owner/repo> --tag <ref> is read (the pr stub has no ref run)" 2 "ref owner/repo v1.0.0" --repo owner/repo --tag v1.0.0 1
form "timeout not a number names it"       2 "is not a number of seconds" pr owner/repo 12 soon
form "valid form still watches (control)"  0 "CI-WATCH GREEN"          pr owner/repo 12 5
# 2026-11-11 (macOS instance, three times in two weeks: 10-27, twice on 11-11): `pr <number> <owner/repo>` is
# unambiguous - a number and an owner/name - so it is read in that order instead of dying on the usage
form "swapped pr form is read (number first)" 0 "CI-WATCH GREEN"          pr 12 owner/repo 5
form "swapped form names the order it read"   0 "read as: pr owner/repo 12" pr 12 owner/repo 5

# point 10 (2026-12-10, measured three times in one release): `run <id>` waits on exactly that run's current attempt
check "run: the dispatched run on a head is judged by itself (red), not by the head's green push run" run_two_events 1 run 222
check "run: the push run on the same head is judged by itself (green) - control" run_two_events 0 run 111
grep -q "workflow_dispatch" "$TMP/out" && { echo "  FAIL run: the green verdict named the other run's event"; fails=$((fails+1)); } \
  || echo "  OK   run: the verdict names its own run's event"
check "run: a re-queued attempt 2 is waited on until it completes (green)" run_requeued 0 run 333
check "run: attempt 1 failed and no re-run = RED (control)" run_attempt1_red 1 run 333
check "run: a re-run seen while waiting moves the watch to attempt 2 (green)" run_rerun_seen 0 run 333
grep -q "now waiting on attempt 2" "$TMP/out" && echo "  OK   run: the re-run is said" \
  || { echo "  FAIL run: the re-run was not said"; sed 's/^/       /' "$TMP/out"; fails=$((fails+1)); }
check "run: a run that never completes = UNKNOWN at the deadline" run_running 2 run 333 2
check "run: an unknown run id = UNKNOWN (not found)" run_two_events 2 run 999

echo
if (( fails )); then echo "ci-watch-test: $fails FAILURE(S)"; exit 1; fi
echo "ci-watch-test: all checks passed"
