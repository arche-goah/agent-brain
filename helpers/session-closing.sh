#!/usr/bin/env bash
# Session-Closing — HANDOFF.md with REAL data (git) + session-log line.
# Two callers, one script:
#   session-close skill:  session-closing.sh --pre-commit [--session <id>]   BEFORE the close commit
#   SessionEnd hook:      session-closing.sh                                 at process end, JSON on stdin
# Portable bash (no zsh): Windows/Git-Bash has no zsh, the hook never ran there.
# The body was always POSIX — only the shebang and the hook wiring forced zsh.
# Replaces handoff-generator ({To be filled} templates) + dead metrics (audit 2026-07-29).
# Semantic memory is handled by memory-sync.cjs export (separate hook, stays).
#
# INVARIANT (2026-09-13, measured on two machines): after the close commit no hook touches
# a tracked file. The old line carried `last: <commit>` and `uncommitted=N`, so the hook's
# line after the commit was different BY CONSTRUCTION from the line the skill had written
# before it, the dedupe never matched, and every session started with a dirty tree — on
# the second machine `git pull --ff-only` then failed on exactly that file. Now:
#   - `--pre-commit` (skill step, before its commit) writes the line WITHOUT post-commit
#     state — the commit that carries the line IS the close commit, nothing is lost — and
#     leaves an UNTRACKED stamp `.claude-state/session-close.stamp` (the template
#     .gitignore excludes `.claude-state/`) holding the session id it was given (line 1) and
#     the log line it wrote (line 2 — the close-turn exception of the Stop gates reads it).
#   - the hook run consumes the stamp: same id (or a stamp without one) = this session's
#     line is already written, the log is not touched; the stamp is removed either way, so
#     a stamp from a session that died after its skill step cannot silence a later one.
#   - no stamp = the session ended without the skill (hard kill, topic change): the line is
#     written WITH `uncommitted=`/`last:` — into the UNTRACKED `.claude-state/session-log-
#     pending.md`, and the next `--pre-commit` moves it into the log, so a later close commit
#     carries it. Until 2026-10-22 it went straight into the tracked log ("a dirty tree is the
#     honest state"): measured on a Windows brain, two such lines blocked the next start's
#     `git pull --ff-only` (upstream had changed the same file) and the machine fell 398
#     commits behind. The trace is not lost — it waits in the pending file, and the session
#     audit names every session that ended without a close.
# Why a stamp and not only a marker in the line: the skill side has no guaranteed session
# id (`${CLAUDE_SESSION_ID}` is substituted into skill text by newer harnesses, older ones
# leave it empty), the hook side always has one on stdin. The stamp works without an id;
# the id, when present, closes the one remaining hole (two sessions in one repo ending
# together). Two limits kept on purpose: this script never commits (the commit policy is
# instance knowledge), and the hook fallback stays (a session that dies without the skill
# still leaves a trace).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"   # before the cd below: $0 may be relative
R="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$R" || exit 0
TS=$(date '+%F %T')

pre_commit=0; sid=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pre-commit) pre_commit=1 ;;
    --session) sid="${2:-}"; shift ;;
  esac
  shift
done
stamp=.claude-state/session-close.stamp
pending=.claude-state/session-log-pending.md
if [ "$pre_commit" -eq 0 ] && [ ! -t 0 ]; then
  # SessionEnd hook input: {"session_id": "...", ...}. Bounded read — a caller that keeps
  # stdin open must not hang a 10 s hook.
  input=""; IFS= read -r -t 3 -d '' input || true
  sid=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
  # A CLI subcommand is not a session (measured 2026-09-30 on Windows and macOS):
  # `claude mcp list` fires SessionEnd with a transcript_path whose file was never
  # written. Logging it counted a session that never existed and dirtied the tree.
  # An escaped JSON backslash becomes `/`, which Git Bash resolves as well.
  tpath=$(printf '%s' "$input" | sed -n 's/.*"transcript_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1 | sed 's#\\\\#/#g')
  if [ -n "$tpath" ] && [ ! -f "$tpath" ]; then exit 0; fi
fi

# 1) HANDOFF.md — only evidenced facts, no placeholders
{
  echo "# Session Handoff (auto-generated, real data only)"
  echo "> $TS by core/helpers/session-closing.sh — interpretation/next steps: read memory + git log."
  echo
  echo '## Git'
  echo '```'
  git status --short --branch 2>/dev/null | head -30
  echo '```'
  echo '## Last commits'
  echo '```'
  git log --oneline -5 2>/dev/null
  echo '```'
  unpushed=$(git log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
  echo "## Unpushed: $unpushed commits"
} > .claude/HANDOFF.md

# 2) shared memory — the WRITE side of the cross-instance class (operator order
# 2026-09-13: read and write from bootup to closing, as one class). The close skill
# already asks, in prose, whether a finding of this session reaches past this machine.
# What was never mechanical: whether what WAS written actually left the machine. Measured
# 2026-08-17: three merged PRs corrected a claim the shared record still stated as open,
# and the shared entry was written only after the operator asked. An entry that is
# committed but not pushed — or edited and not committed — is exactly that failure with
# better intentions. Reported as a FAIL line, not swallowed: the skill reads this output.
SM_REPO="${SHARED_MEMORY_REPO:-$HOME/Projects/brain-shared-memory}"
sm_line=""
if [ -d "$SM_REPO/.git" ]; then
  sm_dirty=$(git -C "$SM_REPO" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  sm_unpushed=$(git -C "$SM_REPO" log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
  sm_line="shared=dirty:${sm_dirty},unpushed:${sm_unpushed}"
  if [ "${sm_dirty:-0}" -gt 0 ] || [ "${sm_unpushed:-0}" -gt 0 ]; then
    echo "FAIL shared-memory: ${sm_dirty} uncommitted file(s), ${sm_unpushed} unpushed commit(s) in $SM_REPO — nothing in there has reached the other instances; commit and push before the session ends, or say why not"
    printf '\n## Shared memory: NOT delivered\n%s uncommitted, %s unpushed — the other instances read none of it.\n' \
      "$sm_dirty" "$sm_unpushed" >> .claude/HANDOFF.md
  fi
fi
# 2a) every further shared-memory channel this instance is a member of (operator decision
# 2026-10-24, scripts/shared_channels.py): a message to another device that never left this
# machine is the same failure. One FAIL line per channel; no channel file = nothing here.
ch_cfg="${SHARED_MEMORY_CHANNELS_CONFIG:-$R/.claude/rules/shared-memory-channels.json}"
if [ -f "$ch_cfg" ]; then
  PY=python3
  "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
  SHARED_MEMORY_CHANNELS_CONFIG="$ch_cfg" "$PY" "$HERE/../scripts/shared_channels.py" further 2>/dev/null | tr -d '\r' \
    | while IFS="$(printf '\t')" read -r ch_label ch_repo; do
    [ -d "$ch_repo/.git" ] || continue
    ch_d=$(git -C "$ch_repo" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    ch_u=$(git -C "$ch_repo" log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
    if [ "${ch_d:-0}" -gt 0 ] || [ "${ch_u:-0}" -gt 0 ]; then
      echo "FAIL shared-memory [$ch_label]: ${ch_d} uncommitted file(s), ${ch_u} unpushed commit(s) in $ch_repo — nothing in there has reached the other members; commit and push before the session ends, or say why not"
      printf '\n## Shared memory [%s]: NOT delivered\n%s uncommitted, %s unpushed — the other members read none of it.\n' \
        "$ch_label" "$ch_d" "$ch_u" >> .claude/HANDOFF.md
    fi
  done
fi

# 2b) neighbour repos — the brain's commit gate saw ONE working tree, while the rules send
# every tool change to a suite repo next to it ("commits go THERE"). Coherence-scan
# 2026-09-18 §P1-12: a suite patched on a work branch stayed uncommitted on the machine,
# the close said "persisted — you can shut down", and the other machine never saw it.
# The repos are the ones the brain already records in its ecosystem lockfile
# (config/ecosystem.json, written by scripts/ecosystem-sync.py) — no second list. The
# brain root itself is step 4 of the skill; the shared-memory repo has its own line above.
# A repo another session left dirty is reported too: the line says what is on the disk,
# the skill decides whose it is.
eco=config/ecosystem.json
if [ -f "$eco" ] && command -v node >/dev/null 2>&1; then
  self=$(pwd -P)
  sm_real=$(cd "$SM_REPO" 2>/dev/null && pwd -P)
  node -e 'const r=(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).repos)||{};for(const [n,v] of Object.entries(r)){if(v&&v.path)console.log(n+"\t"+v.path)}' "$eco" 2>/dev/null |
  while IFS="$(printf '\t')" read -r name p; do
    p=$(printf '%s' "$p" | tr -d '\r')
    case "$p" in "~"|"~/"*) p="$HOME${p#\~}" ;; esac
    [ -e "$p/.git" ] || continue
    real=$(cd "$p" 2>/dev/null && pwd -P) || continue
    [ "$real" = "$self" ] && continue
    [ -n "$sm_real" ] && [ "$real" = "$sm_real" ] && continue
    n_dirty=$(git -C "$p" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    # HEAD, not --branches: suite clones keep stale local branches (squash-merged PRs,
    # history branches) that are on no remote and never will be — measured 2026-09-30 on
    # the proving brain, three suites each with a permanent "unpushed" count that no
    # session could clear. What a session leaves behind is on the branch it worked on.
    n_unpushed=$(git -C "$p" log HEAD --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
    if [ "${n_dirty:-0}" -gt 0 ] || [ "${n_unpushed:-0}" -gt 0 ]; then
      echo "FAIL neighbour repo $name: ${n_dirty} uncommitted file(s), ${n_unpushed} unpushed commit(s) in $p — if this session wrote there, commit and push before the session ends, or say why not"
      printf '\n## Neighbour repo %s: NOT delivered\n%s uncommitted, %s unpushed in %s.\n' \
        "$name" "$n_dirty" "$n_unpushed" "$p" >> .claude/HANDOFF.md
    fi
    # A local main ahead of its remote main, whichever branch is checked out (measured
    # 2026-11-12: six commits on a project repo's main that only leaves by PR went unnoticed,
    # then rode along on a new branch). Counted against the remote main, not --remotes: once
    # they rode out on a branch, they are on a remote and still not on main.
    for mb in main master; do
      git -C "$p" rev-parse -q --verify "refs/remotes/origin/$mb" >/dev/null || continue
      n_ahead=$(git -C "$p" rev-list --count "origin/$mb..refs/heads/$mb" 2>/dev/null || echo 0)
      if [ "${n_ahead:-0}" -gt 0 ]; then
        echo "FAIL neighbour repo $name: local $mb is ${n_ahead} commit(s) ahead of origin/$mb in $p — commits on a main that only leaves by PR: branch from origin/$mb, cherry-pick, open the PR, then move the local $mb back (git branch -f $mb origin/$mb, from another branch - it drops the local commits, the operator's call once they are safe on the branch); or push $mb where it may be pushed"
        printf '\n## Neighbour repo %s: main ahead\nlocal %s is %s commit(s) ahead of origin/%s in %s.\n' \
          "$name" "$mb" "$n_ahead" "$mb" "$p" >> .claude/HANDOFF.md
      fi
      break
    done
  done
fi

# 3) session-log: one line per session (lightweight change log) — see the header.
log=docs/maintenance/session-log.md
branch=$(git branch --show-current 2>/dev/null)
if [ "$pre_commit" -eq 1 ]; then
  # Fold cadence (brain-scan B-17, decided 2026-08-22 on the proving brain): the log is
  # written here anyway, so it is bounded here — continuously, instead of in rare bursts
  # after a weekly scan finds the threshold torn (measured: 26 KB -> 81 KB -> 153 KB
  # between scans, no fold ran without a person). The threshold is instance data
  # (`SESSION_LOG_FOLD_MAX_BYTES` in the brain's settings env); unset = no fold, as
  # before. Runs only in the skill step, BEFORE the close commit, so the commit carries
  # log and fold file together; the hook path never folds (it must not touch a tracked
  # file after that commit). A refusal is a WARN line, never a failed close.
  if [ -n "${SESSION_LOG_FOLD_MAX_BYTES:-}" ]; then
    PY=python3
    "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
    fold_out=$("$PY" "$HERE/../scripts/session-log-fold.py" --root "$R" \
      --max-bytes "$SESSION_LOG_FOLD_MAX_BYTES" --apply 2>&1) \
      && printf '%s\n' "$fold_out" \
      || printf 'WARN session-log fold: %s\n' "$fold_out"
  elif [ -f "$log" ]; then
    # Unset stays "no fold" — but not silently (coherence scan 2026-10-15, P1-2: the variable
    # was set on no level of a brain whose log kept growing, and nothing said so). The floor
    # is a nudge, not a threshold: the instance still picks its own number.
    log_bytes=$(wc -c < "$log" | tr -d ' ')
    if [ "${log_bytes:-0}" -gt 100000 ]; then
      echo "WARN session-log fold: SESSION_LOG_FOLD_MAX_BYTES unset, log is $log_bytes bytes — set it in settings env"
    fi
  fi
  # Invariant register: the drift is read here and absorbed into the baseline (operator decision 2026-11-16:
  # a register drifted for the third time, 294 lines; measured the same day, about two thirds were new fixture
  # files of the pinned core matching an instance class, and nobody pulled the baseline). The report lines go
  # into this close's output - that is the reading; the rewritten register goes into the close commit.
  # A search that cannot run is a WARN line, never a failed close.
  reg=docs/maintenance/invariants.md
  if [ -f "$reg" ] && [ -f "$HERE/../scripts/invariant-check.py" ]; then
    PY=python3
    "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
    inv_out=$("$PY" "$HERE/../scripts/invariant-check.py" --write "$reg" 2>&1); inv_rc=$?
    inv_drift=$(printf '%s\n' "$inv_out" | awk '/NEW site:|drift:|vanished:/ { n++ } END { print n + 0 }')
    if [ "$inv_drift" -gt 0 ]; then
      printf 'invariant register: %s drift line(s) read and absorbed into %s (commit it with the close):\n' "$inv_drift" "$reg"
      printf '%s\n' "$inv_out" | awk '/^  !!|NEW site:|drift:|vanished:/ { print "  " $0 }'
      sm_line="${sm_line:+$sm_line | }invariants: $inv_drift drift line(s) absorbed"
    fi
    [ "$inv_rc" -eq 0 ] || echo "WARN invariant register: a search could not run (invariant-check.py rc=$inv_rc) — see its output"
  fi
  mkdir -p .claude-state
  # Line 2 is the log line itself: the Stop gates find this close's entry by it and read its
  # `open end:` lines (helpers/close-stamp.cjs). The hook below reads line 1 only.
  close_line="- $TS | $branch | close${sm_line:+ | $sm_line}"
  printf '%s\n%s\n' "$sid" "$close_line" > "$stamp"
  # One stamp per session too (measured 2026-12-05, macOS instance: two sessions closed two minutes apart; the later one
  # overwrote the shared stamp, so the earlier session's close turn no longer read as a close and a gate demanded the
  # mode question in it). The readers take the session's own stamp first (helpers/close-stamp.cjs, autonomous-mode.cjs).
  [ -n "$sid" ] && printf '%s\n%s\n' "$sid" "$close_line" > ".claude-state/session-close.$sid.stamp"
  # A main session with running helpers hands over to one of them; prints one HAND OVER line, else nothing.
  if [ -n "$sid" ] && command -v node >/dev/null 2>&1; then
    node "$HERE/session-scope.cjs" hand-over --session "$sid" --root "$R" || echo "WARN hand-over: could not name the next main session - tell your helpers yourself"
  fi
  # Lines of sessions that ended without a close wait untracked (header); this commit takes them.
  # They are the only copy: deleted only once they are in the log (a missing folder or a full
  # disk keeps them, with a WARN - review of #77).
  if [ -s "$pending" ]; then
    if cat "$pending" >> "$log" 2>/dev/null; then
      rm -f "$pending"
    else
      echo "WARN session log: the waiting lines of earlier sessions could not be added to $log - kept in $pending"
    fi
  else
    rm -f "$pending"
  fi
  echo "$close_line" >> "$log"
  # Session audit (operator order 2026-10-11): what this session's start listed as ended
  # without a close or as a failed start was put in front of the operator (the open-items
  # gate forced it into the first reply) and this session ends properly — so it is
  # acknowledged here. Untracked state only; a failure is a WARN line, never a failed close.
  if [ -f "$HERE/../scripts/session-audit.py" ]; then
    PY=python3
    "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
    "$PY" "$HERE/../scripts/session-audit.py" --root "$R" --ack listed 2>&1 \
      || echo "WARN session audit: acknowledgement failed — the findings repeat at the next start"
  fi
  exit 0
fi
own=".claude-state/session-close.$sid.stamp"
if [ -n "$sid" ] && [ -f "$own" ]; then
  rm -f "$own"
  [ "$(head -1 "$stamp" 2>/dev/null)" = "$sid" ] && rm -f "$stamp"
  exit 0   # this session's line is already in the log (and in the close commit)
fi
if [ -f "$stamp" ]; then
  stamped=$(head -1 "$stamp" 2>/dev/null)
  # another session's shared stamp stays: its close turn may still be running (2026-12-05)
  if [ -z "$stamped" ] || [ "$stamped" = "$sid" ]; then
    rm -f "$stamp"
    exit 0   # this session's line is already in the log (and in the close commit)
  fi
fi
dirty=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
last=$(git log --oneline -1 2>/dev/null)
entry="$branch | hook-end | uncommitted=$dirty${sm_line:+ | $sm_line} | last: $last"
mkdir -p .claude-state
tail -5 "$pending" 2>/dev/null | grep -qF "$entry" || echo "- $TS | $entry" >> "$pending"
