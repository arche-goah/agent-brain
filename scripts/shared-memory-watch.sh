#!/usr/bin/env bash
# Level 2 of the shared-memory awareness pair: poll for new commits WHILE a session is
# open and print ONE LINE PER FIND, then keep watching. Meant to be driven by the
# Monitor tool (timeout_ms, re-armed on expiry) — the same shape as the PR org-watch, on purpose.
# Level 1 (helpers/shared-memory-check.sh, called from session-bootup) covers session
# boundaries; this one covers everything in between.
#
#   scripts/shared-memory-watch.sh watch [interval_s]   # default 60 (see below)
#   scripts/shared-memory-watch.sh status
#   scripts/shared-memory-watch.sh disarm
#
# WHY IT DOES NOT EXIT ON A FIND (operator correction 2026-08-17): the first version
# exited after the first find. That turns every find into a re-arm ritual, and the
# window between exit and next arm is unwatched — while looking armed. It was also a
# DIFFERENT shape than the org-watch running beside it in the same session; two
# watchers, two mechanics, one of them depending on a human remembering something.
#
# THE MISSED-WINDOW PROPERTY DOES NOT DEPEND ON THE WATCHER RUNNING: the cursor lives
# in a FILE (shared with level 1) and advances only when a find is reported or when
# the commit was ours. Anything pushed while nothing watched is a find at the next
# poll, whenever that happens.
#
# OWN COMMITS ARE NOT AN EVENT (burned live 2026-08-17): the watch fired on its own
# session's push, consumed itself and was blind afterwards — armed-looking and dead.
# Filtering by author is the WRONG fix: one operator's name is identical on their Mac
# and their Windows workstation, so a name filter would also swallow the other own
# instance, which is exactly the signal we want. The identity-free discriminator: is
# the commit already reachable from this working copy? Ours are, foreign ones are not.
# No name, no email, no allowlist.
#
# Class behind it: a watchdog filter must be proven with a NEGATIVE CONTROL — an empty
# result looks the same whether nothing happened or the filter ate everything. That
# proof is scripts/shared-memory-watch-test.sh, and it is part of the deliverable.
set -uo pipefail

# Overridable so the watcher can run against a sandbox repo in the test. A find path
# nobody has ever SEEN fire is indistinguishable from a broken one.
REPO="${SHARED_MEMORY_REPO:-$HOME/Projects/brain-shared-memory}"
# Runtime cursor in .claude-state/ (same move as helpers/shared-memory-check.sh, which
# shares it); an old config/ cursor is copied once so nothing is replayed or lost.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# The state path must not depend on the caller's cwd (scripts/project-dir.sh says why).
. "$HERE/project-dir.sh"
PROJECT_DIR="$(resolve_project_dir "$HERE")"
STATE_FILE="${SHARED_MEMORY_STATE:-}"
if [[ -z "$STATE_FILE" ]]; then
  STATE_FILE="$PROJECT_DIR/.claude-state/shared-memory-state.json"
  _legacy="$PROJECT_DIR/config/shared-memory-state.json"
  if [[ ! -f "$STATE_FILE" && -f "$_legacy" ]]; then
    mkdir -p "$(dirname "$STATE_FILE")" && cp "$_legacy" "$STATE_FILE"
  fi
fi
LOCK_DIR="${SHARED_MEMORY_LOCK_DIR:-$PROJECT_DIR/.claude-state}"
LOCK="$LOCK_DIR/shared-memory-watch.pid"
# A further shared-memory channel (scripts/shared_channels.py) names itself in every find; the
# default shared memory prints as before. Set by collab-watch.sh next to its own cursor and lock.
TAG="${SHARED_MEMORY_LABEL:+[$SHARED_MEMORY_LABEL] }"
mkdir -p "$LOCK_DIR"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

read_sha() {
  [[ -f "$STATE_FILE" ]] || return 1
  grep -o '"lastSeenSha" *: *"[^"]*"' "$STATE_FILE" 2>/dev/null | sed -E 's/.*"([^"]*)"$/\1/'
}

write_sha() {
  mkdir -p "$(dirname "$STATE_FILE")"
  printf '{\n  "lastSeenSha": "%s",\n  "lastCheckedAt": "%s"\n}\n' \
    "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE_FILE"
}

lock_owner_alive() {
  [[ -f "$LOCK" ]] || return 1
  local pid
  pid=$(cat "$LOCK" 2>/dev/null)
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

case "${1:-status}" in
  status)
    if lock_owner_alive; then
      echo "armed: pid $(cat "$LOCK")"
    else
      echo "not armed"
    fi ;;

  disarm)
    rm -f "$LOCK"
    echo "disarmed" ;;

  watch|arm|once)   # `arm` kept as an alias so older callers and docs keep working
    # `once`: one poll, then exit - for the OS-scheduled collector (collab-watch.sh --once), which must not depend on
    # a session arming anything (2026-12-09: a standing watch nobody armed left review requests unread for hours).
    ONCE=0; [[ "$1" == "once" ]] && ONCE=1
    # One machine can have several sessions open on the same brain. Only ONE should
    # poll — otherwise every session hammers the same fetch and all of them react to
    # the same commit. The lock is per machine, in gitignored state.
    # Claim and check in ONE step. `noclobber` makes the redirect fail if the file
    # already exists (O_EXCL), so there is no window between asking whether the lock is
    # free and taking it. The check-then-write version had one: two sessions arming
    # close together both passed the check and both wrote, and the file then named only
    # the last of them while both watchers polled.
    claim() { ( set -o noclobber; echo $$ > "$LOCK" ) 2>/dev/null; }
    # Re-arm right after a Monitor expired: the old watcher is still alive until its next
    # orphan tick (see below) and then frees the lock. Wait a short grace for it instead of
    # skipping at once — skipping left the channel blind until the supervisor restarted it
    # (measured 2026-10-09, Windows instance, twice: ~15 s). A real second session keeps
    # the lock past the grace and is skipped as before.
    claim_wait() {
      local i=0 grace="${WATCH_CLAIM_GRACE:-20}"
      while ! claim; do
        lock_owner_alive || { rm -f "$LOCK"; claim && return 0; return 1; }
        [ "$i" -ge "$grace" ] && return 1
        sleep 1; i=$((i + 1))
      done
    }
    # A one-shot pass never waits for a live watcher: that watcher is already collecting.
    [[ "$ONCE" -eq 1 ]] && WATCH_CLAIM_GRACE=0
    if ! claim_wait; then
      if lock_owner_alive; then
        echo "already armed by another session: pid $(cat "$LOCK") — skipping duplicate watcher"
        exit 0
      fi
      # The owner is gone without its trap having run (kill -9, crash, reboot). Clear
      # the corpse and claim once; a second failure is a real problem, not a stale lock.
      rm -f "$LOCK"
      claim || { echo "ERROR: cannot claim lock $LOCK"; exit 1; }
    fi
    # Only remove the lock if it STILL names this process. The unconditional `rm -f`
    # here deleted whatever lock happened to be there — including one a later session
    # had legitimately claimed after this one was presumed dead. The next session then
    # read "not armed" and started a second watcher on the same cursor, invisible to
    # `status`, which can only ever name one pid. Measured 2026-08-20: two watchers,
    # started six minutes apart, both polling.
    trap 'if [[ "$(cat "$LOCK" 2>/dev/null)" == "$$" ]]; then rm -f "$LOCK"; fi' EXIT
    [[ -d "$REPO/.git" ]] || { echo "ERROR: shared-memory repo not cloned: $REPO"; exit 1; }

    INTERVAL="${2:-60}"

    # A watcher OUTLIVES ITS SESSION unless it checks (measured 2026-09-30 on macOS): the
    # process that had started it was gone, and the orphan kept polling and holding the
    # lock. `kill -0` on its pid stayed true, so every new
    # session read "already armed by another session" and skipped — the machine was
    # covered by a watcher whose output reached nobody, while it looked armed. The
    # session is not visible from here, but its process tree is: the parent we were
    # started by. When it is gone we are an orphan, and an orphan exits (the EXIT trap
    # frees the lock, the next arm claims it). Checked before every poll, so an orphan
    # never advances the cursor for a reader that no longer exists, and every TICK
    # seconds while sleeping. `$PPID` is fixed at startup; `kill -0` works in Git Bash.
    PARENT=$PPID
    TICK="${SHARED_MEMORY_WATCH_TICK:-5}"
    orphaned() { ! kill -0 "$PARENT" 2>/dev/null; }

    # A MISSING cursor used to be silent: the find condition required a non-empty
    # cursor, so with no state file the loop polled forever and reported nothing —
    # armed, green-looking, blind. Initialize loudly instead, and say what the
    # baseline became, so "older commits are not reported" is a stated fact.
    if ! read_sha >/dev/null 2>&1 || [[ -z "$(read_sha)" ]]; then
      git -C "$REPO" fetch -q --no-write-fetch-head origin main 2>/dev/null
      INIT=$(git -C "$REPO" rev-parse origin/main 2>/dev/null)
      if [[ -z "$INIT" ]]; then
        echo "ERROR: no cursor in $STATE_FILE and origin/main unreadable — refusing to watch blind"
        exit 1
      fi
      write_sha "$INIT"
      echo "NOTE: ${TAG}no cursor found — baseline set to ${INIT:0:8}; older commits are NOT reported"
    fi

    # A cursor belongs to ONE repo. Measured 2026-10-14 (Windows instance): the watcher
    # pointed at a project repo through SHARED_MEMORY_REPO, without SHARED_MEMORY_STATE,
    # read and wrote the shared memory's default cursor. The session start then printed
    # "? new commits" (a foreign sha), and the shared-memory channel of collab-watch wrote
    # its sha back, so the project watcher missed a real commit. A cursor that is no
    # commit of the watched repo is refused, at arm time and on every poll (a second
    # writer can swap it later), and never overwritten.
    foreign_cursor() { # $1 = sha -> 0 if it is no commit of $REPO
      [[ -n "$1" ]] || return 1
      git -C "$REPO" cat-file -e "$1^{commit}" 2>/dev/null && return 1
      git -C "$REPO" fetch -q --no-write-fetch-head origin 2>/dev/null
      ! git -C "$REPO" cat-file -e "$1^{commit}" 2>/dev/null
    }
    refuse_foreign() { # $1 = sha
      echo "ERROR: cursor ${1:0:8} in $STATE_FILE is no commit of $REPO — it belongs to another repo. Give this watch its own cursor file (SHARED_MEMORY_STATE); refusing to read or overwrite this one"
      exit 1
    }
    START_SHA=$(read_sha)
    foreign_cursor "$START_SHA" && refuse_foreign "$START_SHA"

    while true; do
      orphaned && exit 0
      git -C "$REPO" fetch -q --no-write-fetch-head origin main 2>/dev/null
      REMOTE_HEAD=$(git -C "$REPO" rev-parse origin/main 2>/dev/null)
      LAST_SEEN=$(read_sha)
      foreign_cursor "$LAST_SEEN" && refuse_foreign "$LAST_SEEN"

      if [[ -n "$REMOTE_HEAD" && -n "$LAST_SEEN" && "$REMOTE_HEAD" != "$LAST_SEEN" ]]; then
        if git -C "$REPO" merge-base --is-ancestor "$REMOTE_HEAD" HEAD 2>/dev/null; then
          # Reachable from HEAD is not the same as "ours": the pull before an own push
          # brings every foreign commit pushed in between into HEAD, and a silent advance
          # then skipped them (measured 2026-09-30 — a request addressed to this instance
          # was never reported). The inbox reads the range and drops the own entries by
          # SHARED_MEMORY_SELF; whatever it still prints came from someone else.
          PULLED=$("$PY" "$HERE/shared-memory-inbox.py" --repo "$REPO" --from "$LAST_SEEN" \
                     --to "$REMOTE_HEAD" 2>/dev/null)
          if [[ -n "$PULLED" ]]; then
            echo "FOUND: ${TAG}entries from others arrived with an own pull — see below"
            printf '%s\n' "$PULLED"
          fi
          write_sha "$REMOTE_HEAD"     # cursor advances, keep watching
        elif [[ -z "$("$PY" "$HERE/shared-memory-inbox.py" --repo "$REPO" --from "$LAST_SEEN" \
                       --to "$REMOTE_HEAD" --self "" 2>/dev/null)" ]]; then
          # UPKEEP IS NOT AN ARRIVAL (measured 2026-10-10): a tidy-up moved 23 old entries into
          # topic areas and lint commits added frontmatter fields to others; each push was
          # reported as "new commits from <the parties named in the touched OLD entries>",
          # four times in one day. The inbox, read UNFILTERED here, is the judge: it skips
          # renames, frontmatter-only edits and pointer rewrites to moved files, and still
          # prints every new entry, every body edit and every LOG heading. Nothing printed =
          # nothing arrived — advance silently.
          write_sha "$REMOTE_HEAD"
        else
          COUNT=$(git -C "$REPO" rev-list --count "$LAST_SEEN..$REMOTE_HEAD" -- . 2>/dev/null)
          FILES=$(git -C "$REPO" diff --name-only "$LAST_SEEN" "$REMOTE_HEAD" -- . 2>/dev/null \
            | grep -v '^INDEX\.md$' | head -5 | tr '\n' '|' | sed 's/|/, /g; s/, $//')
          # The PARTY is the `von:` field of the changed entries, never the git account:
          # two of the three parties share one account, so `%an` cannot tell them apart
          # (measured 2026-08-22 — a session reported our own Windows machine as "the
          # colleague"). Falls back to a visibly unknown party rather than to a name.
          # A LOG entry has no `von:` line — its HEADING names the sender. Those come from
          # the inbox reader's heading parser (four live shapes), unfiltered, so a LOG entry
          # addressed to someone else still names who wrote it (measured 2026-09-30).
          # Only the inbox names parties now (2026-10-10): the `von:` of every TOUCHED file
          # also named the authors of old entries that were merely moved or maintained.
          PARTIES=$("$PY" "$HERE/shared-memory-inbox.py" --repo "$REPO" --from "$LAST_SEEN" \
                --to "$REMOTE_HEAD" --senders 2>/dev/null | tr -d '\r' \
            | sort -u | tr '\n' '|' | sed 's/|/, /g; s/, $//')
          echo "FOUND: ${TAG}${COUNT:-?} new commit(s) from ${PARTIES:-unknown party (no von: field)} — ${FILES:-see git log}"
          # What the commits SAY, not only that they exist (2026-09-25): a LOG-only
          # commit has no `von:` field, so the line above read "unknown party" for a
          # message whose heading names sender and title. Same reader as the session start.
          "$PY" "$HERE/shared-memory-inbox.py" --repo "$REPO" --from "$LAST_SEEN" --to "$REMOTE_HEAD" 2>/dev/null
          write_sha "$REMOTE_HEAD"     # cursor advances, watch CONTINUES
        fi
      fi

      [[ "$ONCE" -eq 1 ]] && exit 0
      for (( slept = 0; slept < INTERVAL; slept += TICK )); do
        sleep "$TICK"
        orphaned && exit 0
      done
    done ;;

  *)
    echo "usage: $0 {watch [interval_s] | once | status | disarm}" >&2
    exit 64 ;;
esac
