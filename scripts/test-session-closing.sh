#!/usr/bin/env bash
# Fixture for helpers/session-closing.sh — its first. Every property has one input that
# MUST fire it and one that must stay silent.
#
# The property worth proving is the shared-memory write gate (2026-09-13): an entry that
# was written but never left the machine must produce a FAIL line at close, and a clean
# shared repo must produce none. Measured 2026-08-17: three merged PRs corrected a claim
# the shared record still stated as open — the entry existed in someone's intention, not
# in the repo the others read. "Committed but not pushed" is that failure with better
# intentions, and until today nothing mechanical said so.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLOSING="$HERE/../helpers/session-closing.sh"
fails=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1 — $2"; fails=$((fails + 1)); }
has()   { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "missing [$2]" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "unexpected [$2]" ;; *) ok "$1" ;; esac; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
. "$HERE/git-sandbox.sh"   # the host's git hooks must not decide the fixture's pushes (2026-11-06)
git_q() { git -c user.email=t@t -c user.name=t "$@" >/dev/null 2>&1; }

# A brain repo the hook runs in, and a shared repo with a real remote — "unpushed" is
# only computable against a remote, and a repo with none reports every commit as unpushed.
BRAIN="$TMP/brain"; mkdir -p "$BRAIN/.claude" "$BRAIN/docs/maintenance"
git_q -C "$BRAIN" init -q; : > "$BRAIN/README.md"; git_q -C "$BRAIN" add -A; git_q -C "$BRAIN" commit -qm brain
SHARED="$TMP/shared"; REMOTE="$TMP/remote.git"
git_q init -q --bare "$REMOTE"
git_q -C "$TMP" clone -q "$REMOTE" shared
: > "$SHARED/seed.md"; git_q -C "$SHARED" add -A; git_q -C "$SHARED" commit -qm seed; git_q -C "$SHARED" push -q -u origin HEAD:main
git_q -C "$SHARED" branch -M main

run_close() { (cd "$BRAIN" && CLAUDE_PROJECT_DIR="$BRAIN" SHARED_MEMORY_REPO="$SHARED" bash "$CLOSING" 2>&1 </dev/null); }

echo "negative control: shared repo clean and pushed"
out="$(run_close)"
hasnt "no FAIL line on a clean shared repo" "FAIL shared-memory" "$out"
has   "the session-log line still records the shared state" "shared=dirty:0,unpushed:0" "$(tail -1 "$BRAIN/.claude-state/session-log-pending.md")"
hasnt "HANDOFF carries no delivery warning" "NOT delivered" "$(cat "$BRAIN/.claude/HANDOFF.md")"

echo "positive control 1: an entry edited but not committed"
echo "draft" > "$SHARED/draft.md"
out="$(run_close)"
has "FAIL line names the uncommitted file count" "1 uncommitted file(s)" "$out"
has "HANDOFF says it was not delivered" "NOT delivered" "$(cat "$BRAIN/.claude/HANDOFF.md")"

echo "positive control 2: an entry committed but not pushed"
git_q -C "$SHARED" add -A; git_q -C "$SHARED" commit -qm "local only"
out="$(run_close)"
has "FAIL line names the unpushed commit count" "1 unpushed commit(s)" "$out"
has "and the session-log line carries it" "unpushed:1" "$(tail -1 "$BRAIN/.claude-state/session-log-pending.md")"

echo "negative control 2: after the push, silence again"
git_q -C "$SHARED" push -q origin HEAD:main
out="$(run_close)"
hasnt "no FAIL line once pushed" "FAIL shared-memory" "$out"

echo "no shared repo at all: the hook must not invent one"
out="$(cd "$BRAIN" && CLAUDE_PROJECT_DIR="$BRAIN" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" 2>&1)"
hasnt "no FAIL line without a shared repo" "FAIL shared-memory" "$out"
hasnt "and no shared field in the log line" "shared=" "$(tail -1 "$BRAIN/.claude-state/session-log-pending.md")"

echo "a further shared-memory channel (shared_channels.py): its undelivered work is named with its label"
# OS-3: the channel file and the repo inside it are read by python, a native process.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
CHAN="$TMP/chan"
git_q init -q --bare "$TMP/chan.git"
git_q -C "$TMP" clone -q "$TMP/chan.git" chan
: > "$CHAN/seed.md"; git_q -C "$CHAN" add -A; git_q -C "$CHAN" commit -qm seed; git_q -C "$CHAN" push -q -u origin HEAD:main
printf '{"channels": [{"label": "devices", "repo": "%s"}]}\n' "$(native "$CHAN")" > "$TMP/channels.json"
run_chan() { (cd "$BRAIN" && CLAUDE_PROJECT_DIR="$BRAIN" SHARED_MEMORY_REPO="$SHARED" \
  SHARED_MEMORY_CHANNELS_CONFIG="$(native "$TMP/channels.json")" bash "$CLOSING" 2>&1 </dev/null); }
out="$(run_chan)"
hasnt "a clean channel is silent" "FAIL shared-memory [devices]" "$out"
echo "draft" > "$CHAN/draft.md"
out="$(run_chan)"
has   "an uncommitted entry in the channel is named with its label" "FAIL shared-memory [devices]: 1 uncommitted file(s)" "$out"
has   "  ... and HANDOFF says it was not delivered" "Shared memory [devices]: NOT delivered" "$(cat "$BRAIN/.claude/HANDOFF.md")"
hasnt "  ... while the clean default shared memory stays silent" "FAIL shared-memory:" "$out"

# --- invariant (2026-09-13): after the close commit no hook touches a tracked file -------
# Measured on two machines: the hook's line after the commit carried `last:`/`uncommitted=`
# and so never matched the skill's line, and the tree was dirty at every session start.
# A second throwaway brain with the template's ignores, so "clean" means what git means.
echo "post-commit invariant: the template ignores what the hook writes after the commit"
has "bootstrap .gitignore excludes .claude/HANDOFF.md" ".claude/HANDOFF.md" "$(sed -n '/cat > .gitignore/,/^EOF/p' "$HERE/bootstrap-brain.sh")"
has "bootstrap .gitignore excludes .claude-state/" ".claude-state/" "$(sed -n '/cat > .gitignore/,/^EOF/p' "$HERE/bootstrap-brain.sh")"

B2="$TMP/brain2"; mkdir -p "$B2/.claude" "$B2/docs/maintenance"
printf '.claude-state/\n.claude/HANDOFF.md\n' > "$B2/.gitignore"
: > "$B2/docs/maintenance/session-log.md"
git_q -C "$B2" init -q; git_q -C "$B2" add -A; git_q -C "$B2" commit -qm brain
LOG2="$B2/docs/maintenance/session-log.md"
# the skill step (before the commit), then the hook run with the harness' stdin JSON
pre()  { (cd "$B2" && CLAUDE_PROJECT_DIR="$B2" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit "$@" 2>&1 </dev/null); }
hook() { (cd "$B2" && printf '{"session_id":"%s","hook_event_name":"SessionEnd"}' "$1" | CLAUDE_PROJECT_DIR="$B2" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" 2>&1); }
lines() { wc -l < "$LOG2" | tr -d ' '; }
PEND2="$B2/.claude-state/session-log-pending.md"
plines() { cat "$PEND2" 2>/dev/null | wc -l | tr -d ' '; }

echo "skill step: the line has no post-commit state, then the close commit carries it"
pre --session S1
has   "pre-commit line is marked close" "| close" "$(tail -1 "$LOG2")"
hasnt "pre-commit line carries no last:" "last:" "$(tail -1 "$LOG2")"
hasnt "pre-commit line carries no uncommitted=" "uncommitted=" "$(tail -1 "$LOG2")"
[ -f "$B2/.claude-state/session-close.stamp" ] && ok "stamp written" || bad "stamp written" "missing"
# line 2 = the log line itself: the Stop gates find this close's entry by it (close-stamp.cjs)
[ "$(sed -n 2p "$B2/.claude-state/session-close.stamp")" = "$(tail -1 "$LOG2")" ] && ok "stamp line 2 is the close's log line" \
  || bad "stamp line 2 is the close's log line" "$(sed -n 2p "$B2/.claude-state/session-close.stamp")"
[ "$(git -C "$B2" status --porcelain | wc -l | tr -d ' ')" -eq 1 ] && ok "only the log is dirty before the commit" || bad "only the log is dirty before the commit" "$(git -C "$B2" status --porcelain)"
git_q -C "$B2" add -A; git_q -C "$B2" commit -qm "close"

echo "hook after the close commit: git status stays EMPTY"
n=$(lines); hook S1 >/dev/null
[ -z "$(git -C "$B2" status --porcelain)" ] && ok "git status --porcelain is empty after the hook" || bad "git status --porcelain is empty after the hook" "$(git -C "$B2" status --porcelain)"
[ "$(lines)" -eq "$n" ] && ok "log line count unchanged" || bad "log line count unchanged" "$n -> $(lines)"
[ -f "$B2/.claude-state/session-close.stamp" ] && bad "stamp consumed" "still there" || ok "stamp consumed"
[ -f "$B2/.claude/HANDOFF.md" ] && ok "HANDOFF still written (ignored, not tracked)" || bad "HANDOFF still written" "missing"

# Measured 2026-10-22: lines written straight into the tracked log blocked the next start's
# `git pull --ff-only` and a machine fell 398 commits behind. The trace now waits untracked.
echo "hard-kill fallback: no skill step, the hook writes the trace untracked, the tree stays clean"
n=$(lines); hook S2 >/dev/null
[ "$(lines)" -eq "$n" ] && ok "tracked log untouched by the hook" || bad "tracked log untouched by the hook" "$n -> $(lines)"
[ "$(plines)" -eq 1 ] && ok "hook appended one pending line" || bad "hook appended one pending line" "$(plines)"
has "fallback line is marked hook-end" "hook-end" "$(tail -1 "$PEND2")"
has "fallback line carries uncommitted=" "uncommitted=" "$(tail -1 "$PEND2")"
[ -z "$(git -C "$B2" status --porcelain)" ] && ok "tree stays clean — a pull can run" || bad "tree stays clean" "$(git -C "$B2" status --porcelain)"
hook S2 >/dev/null
[ "$(plines)" -eq 1 ] && ok "a repeated identical hook run adds no second pending line" || bad "no second pending line" "$(plines)"

echo "the next close takes the pending line into the log and its commit"
n=$(lines); pre --session S3
[ "$(lines)" -eq $((n + 2)) ] && ok "pending line + close line in the log" || bad "pending line + close line in the log" "$n -> $(lines)"
has "the moved line is the hook-end trace" "hook-end" "$(tail -2 "$LOG2" | head -1)"
[ -f "$PEND2" ] && bad "pending file consumed" "still there" || ok "pending file consumed"
git_q -C "$B2" add -A; git_q -C "$B2" commit -qm "close S3"

# Review of #77: the waiting lines are the only copy - an append that fails must not delete them.
echo "the log cannot be written (a folder in its place): the waiting line stays, with a WARN"
B5="$TMP/brain5"; mkdir -p "$B5/.claude" "$B5/.claude-state" "$B5/docs/maintenance/session-log.md"
printf '.claude-state/\n.claude/HANDOFF.md\n' > "$B5/.gitignore"
: > "$B5/docs/maintenance/session-log.md/keep"
git_q -C "$B5" init -q; git_q -C "$B5" add -A; git_q -C "$B5" commit -qm brain
printf -- '- 2026-10-24 | main | hook-end | waiting\n' > "$B5/.claude-state/session-log-pending.md"
out5=$( (cd "$B5" && CLAUDE_PROJECT_DIR="$B5" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit --session P1 2>&1 </dev/null) )
[ -s "$B5/.claude-state/session-log-pending.md" ] && ok "the waiting line is kept when the append fails" || bad "the waiting line is kept when the append fails" "deleted"
has "and the run says so" "could not be added" "$out5"

echo "two sessions in one repo: another session's stamp does not silence the hook"
n=$(plines); hook S4 >/dev/null
[ "$(plines)" -eq $((n + 1)) ] && ok "hook of S4 still writes its line" || bad "hook of S4 still writes its line" "$n -> $(plines)"
# 2026-12-05: another session's shared stamp stays - its close turn may still be running (measured: a parallel close
# overwrote and removed the stamp of a session in its close turn, and a gate asked it the mode question)
[ "$(head -1 "$B2/.claude-state/session-close.stamp" 2>/dev/null)" = "S3" ] && ok "another session's stamp stays" || bad "another session's stamp stays" "removed"
git_q -C "$B2" add -A; git_q -C "$B2" commit -qm "S4"

echo "two sessions closing at once: each keeps its own stamp"
pre --session P7; pre --session P8
[ -f "$B2/.claude-state/session-close.P7.stamp" ] && [ -f "$B2/.claude-state/session-close.P8.stamp" ] \
  && ok "each closing session has its own stamp" || bad "own stamps" "$(ls "$B2/.claude-state")"
[ "$(head -1 "$B2/.claude-state/session-close.P7.stamp")" = "P7" ] && ok "the earlier session's own stamp survives the later close" || bad "P7 stamp" "overwritten"
git_q -C "$B2" add -A; git_q -C "$B2" commit -qm "close P7 P8"
hook P7 >/dev/null
[ ! -f "$B2/.claude-state/session-close.P7.stamp" ] && [ -f "$B2/.claude-state/session-close.P8.stamp" ] \
  && ok "the hook consumes only its own stamp" || bad "own stamp consumed" "$(ls "$B2/.claude-state")"
hook P8 >/dev/null
[ ! -f "$B2/.claude-state/session-close.stamp" ] && ok "the last closing session also removes the shared stamp" || bad "shared stamp" "still there"
[ -z "$(git -C "$B2" status --porcelain)" ] && ok "tree clean after both hooks" || bad "tree clean" "$(git -C "$B2" status --porcelain)"

echo "older harness: a stamp without a session id still dedupes"
pre; git_q -C "$B2" add -A; git_q -C "$B2" commit -qm "close keyless"
n=$(lines); hook S5 >/dev/null
[ -z "$(git -C "$B2" status --porcelain)" ] && ok "git status empty after a keyless close" || bad "git status empty after a keyless close" "$(git -C "$B2" status --porcelain)"
[ "$(lines)" -eq "$n" ] && ok "no second line" || bad "no second line" "$n -> $(lines)"

# --- a CLI subcommand is not a session (2026-09-30, measured on Windows and macOS) -------
# `claude mcp list` fires SessionEnd with reason "other" and a transcript_path whose file
# was never written. The hook logged a session that never existed and dirtied the tree.
echo "CLI subcommand: transcript_path given, file missing -> nothing written"
tr_hook() { (cd "$B2" && printf '{"session_id":"%s","transcript_path":"%s","hook_event_name":"SessionEnd","reason":"other"}' "$1" "$2" | CLAUDE_PROJECT_DIR="$B2" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" 2>&1); }
rm -f "$B2/.claude/HANDOFF.md"
n=$(plines); tr_hook S6 "$TMP/never-written.jsonl" >/dev/null
[ "$(plines)" -eq "$n" ] && ok "no session-log line for a CLI subcommand" || bad "no session-log line for a CLI subcommand" "$n -> $(plines)"
[ -f "$B2/.claude/HANDOFF.md" ] && bad "no HANDOFF for a CLI subcommand" "written" || ok "no HANDOFF for a CLI subcommand"
[ -z "$(git -C "$B2" status --porcelain)" ] && ok "tree stays clean" || bad "tree stays clean" "$(git -C "$B2" status --porcelain)"
echo "negative control: the transcript exists -> a real session, the line is written"
: > "$TMP/real.jsonl"
n=$(plines); tr_hook S7 "$TMP/real.jsonl" >/dev/null
[ "$(plines)" -eq $((n + 1)) ] && ok "real session still logged" || bad "real session still logged" "$n -> $(plines)"
echo "Windows shape: an escaped backslash path resolves too"
winpath=$(printf '%s' "$TMP/real.jsonl" | sed 's#/#\\\\#g')   # JSON text: each separator as an escaped backslash
git_q -C "$B2" commit -q --allow-empty -m "S7"   # a new HEAD: an identical hook-end entry is deduped
n=$(plines); tr_hook S8 "$winpath" >/dev/null
[ "$(plines)" -eq $((n + 1)) ] && ok "backslash-escaped existing transcript counts as a session" || bad "backslash-escaped existing transcript counts as a session" "$n -> $(plines)"

# --- neighbour repos (coherence-scan 2026-09-18 §P1-12) --------------------------------
# The rules send tool changes to suite repos next to the brain; the close checked only the
# brain's own tree. A suite patch left uncommitted passed a close that said "persisted".
# The repos come from the brain's ecosystem lockfile, which already lists them.
echo "neighbour repos: a dirty suite from config/ecosystem.json is named at close"
B4="$TMP/brain4"; mkdir -p "$B4/.claude" "$B4/docs/maintenance" "$B4/config"
git_q -C "$B4" init -q; : > "$B4/README.md"; git_q -C "$B4" add -A; git_q -C "$B4" commit -qm brain
SUITE="$TMP/suite"; SREMOTE="$TMP/suite-remote.git"
git_q init -q --bare "$SREMOTE"; git_q -C "$TMP" clone -q "$SREMOTE" suite
: > "$SUITE/tool.py"; git_q -C "$SUITE" add -A; git_q -C "$SUITE" commit -qm seed; git_q -C "$SUITE" push -q -u origin HEAD:main
printf '{"repos":{"my-suite":{"path":"%s"},"the-brain":{"path":"%s"},"gone":{"path":"%s"}}}\n' \
  "$SUITE" "$B4" "$TMP/does-not-exist" > "$B4/config/ecosystem.json"
run4() { (cd "$B4" && CLAUDE_PROJECT_DIR="$B4" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit 2>&1 </dev/null); }

echo "negative control: suite clean and pushed"
out="$(run4)"
hasnt "no neighbour FAIL on a clean suite" "FAIL neighbour" "$out"

echo "positive control 1: a tool patched but not committed"
echo "patch" >> "$SUITE/tool.py"
out="$(run4)"
has   "FAIL line names the suite" "FAIL neighbour repo my-suite: 1 uncommitted file(s)" "$out"
has   "HANDOFF says it was not delivered" "Neighbour repo my-suite: NOT delivered" "$(cat "$B4/.claude/HANDOFF.md")"
hasnt "the brain itself is not reported as a neighbour (step 4 covers it)" "neighbour repo the-brain" "$out"
hasnt "a listed path that does not exist is skipped" "neighbour repo gone" "$out"

echo "positive control 2: committed on a work branch, not pushed"
git_q -C "$SUITE" checkout -q -b work; git_q -C "$SUITE" add -A; git_q -C "$SUITE" commit -qm "local only"
out="$(run4)"
has "FAIL line names the unpushed commit" "1 unpushed commit(s)" "$out"

echo "negative control 2: pushed -> silence again"
git_q -C "$SUITE" push -q origin work
out="$(run4)"
hasnt "no neighbour FAIL once pushed" "FAIL neighbour" "$out"

echo "negative control 3: a stale local branch that is not checked out stays silent"
git_q -C "$SUITE" checkout -q -b stale; : > "$SUITE/old.py"; git_q -C "$SUITE" add -A; git_q -C "$SUITE" commit -qm "squash-merged long ago"
git_q -C "$SUITE" checkout -q work
out="$(run4)"
hasnt "no neighbour FAIL for a branch nobody works on" "FAIL neighbour" "$out"

# Measured 2026-11-12: six commits on a project repo's main that only leaves by PR went unnoticed,
# then rode along on a new branch. The main is judged against origin/main, whatever is checked out.
echo "negative control 4: a local main equal to origin/main stays silent"
git_q -C "$SUITE" branch -f main origin/main
out="$(run4)"
hasnt "no main-ahead line for a main at origin/main" "ahead of origin/main" "$out"
echo "positive control 3: local main ahead of origin/main while another branch is checked out"
git_q -C "$SUITE" checkout -q main; : > "$SUITE/on-main.py"; git_q -C "$SUITE" add -A; git_q -C "$SUITE" commit -qm "on main"
git_q -C "$SUITE" checkout -q work
out="$(run4)"
has "FAIL line names the main that is ahead" "FAIL neighbour repo my-suite: local main is 1 commit(s) ahead of origin/main" "$out"
# Windows review of #520 (2026-11-13): the way out names its last step, and the close only NAMES it - it never runs it
has "the way out names moving main back" "git branch -f main origin/main" "$out"
has "the close did not move the local main" "1" "$(git -C "$SUITE" rev-list --count origin/main..main)"
has "HANDOFF carries it" "Neighbour repo my-suite: main ahead" "$(cat "$B4/.claude/HANDOFF.md")"
echo "positive control 4: still FAIL after those commits rode out on a new branch"
git_q -C "$SUITE" push -q origin main:refs/heads/feat/rode
out="$(run4)"
has "the main is still ahead of origin/main" "local main is 1 commit(s) ahead of origin/main" "$out"
git_q -C "$SUITE" branch -f main origin/main
out="$(run4)"
hasnt "back at origin/main: silence" "FAIL neighbour" "$out"

echo "~ in a recorded path resolves against HOME"
echo "again" >> "$SUITE/tool.py"
printf '{"repos":{"my-suite":{"path":"~/suite"}}}\n' > "$B4/config/ecosystem.json"
out="$(cd "$B4" && HOME="$TMP" CLAUDE_PROJECT_DIR="$B4" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit 2>&1 </dev/null)"
has "tilde path is followed" "FAIL neighbour repo my-suite" "$out"

echo "no lockfile: nothing to check, nothing printed"
rm -f "$B4/config/ecosystem.json"
out="$(run4)"
hasnt "no neighbour line without config/ecosystem.json" "neighbour repo" "$out"
# --- fold cadence (B-17): the skill step bounds the log it writes ------------------------
# Measured on the proving brain: the log grew 26 KB -> 81 KB -> 153 KB between weekly
# scans because the fold only ever ran by hand. With the instance threshold set, the
# pre-commit step folds; unset, it does not; the hook path never folds.
echo "fold cadence: pre-commit folds an over-threshold log when the instance set a threshold"
B3="$TMP/brain3"; mkdir -p "$B3/.claude" "$B3/docs/maintenance"
LOG3="$B3/docs/maintenance/session-log.md"
seed_log() {
  : > "$LOG3"
  for d in 01 02 03 04 05 06 07 08 09 10; do
    printf -- '- 2026-01-%s 10:00:00 | main | close\n  topic line for day %s, padded %s\n' "$d" "$d" \
      "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" >> "$LOG3"
  done
}
fold_pre() { (cd "$B3" && CLAUDE_PROJECT_DIR="$B3" SHARED_MEMORY_REPO="$TMP/nowhere" "$@" bash "$CLOSING" --pre-commit --session F 2>&1 </dev/null); }
seed_log; before_bytes=$(wc -c < "$LOG3" | tr -d ' ')
out="$(fold_pre env SESSION_LOG_FOLD_MAX_BYTES=600)"
has "the fold is reported" "session-log fold" "$out"
has "and verified" "byte-exact reassembly" "$out"
has "the log now starts with a FOLD marker" "- FOLD " "$(head -1 "$LOG3")"
ls "$B3/docs/maintenance/session-log-folds/"*.md >/dev/null 2>&1 && ok "a fold file was written" || bad "a fold file was written" "none"
after_bytes=$(wc -c < "$LOG3" | tr -d ' ')
[ "$after_bytes" -lt "$before_bytes" ] && ok "log shrank ($before_bytes -> $after_bytes)" || bad "log shrank" "$before_bytes -> $after_bytes"
has "the close line is still appended after the fold" "| close" "$(tail -1 "$LOG3")"

echo "negative control: no threshold set -> no fold"
rm -rf "$B3/docs/maintenance/session-log-folds"; seed_log
out="$(fold_pre env -u SESSION_LOG_FOLD_MAX_BYTES)"
hasnt "no fold without a threshold" "session-log fold" "$out"
hasnt "no FOLD marker without a threshold" "- FOLD " "$(cat "$LOG3")"

# --- unset is not silent (coherence scan 2026-10-15, P1-2): the variable was set on no level
# of a brain whose log kept growing, and the close said nothing. Still no fold without it.
echo "fold variable unset, log above the floor -> one WARN line, still no fold"
big_log() { seed_log; i=0; while [ $i -lt 1300 ]; do printf -- '  padding line %04d xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' $i >> "$LOG3"; i=$((i + 1)); done; }
big_log; big_bytes=$(wc -c < "$LOG3" | tr -d ' ')
out="$(fold_pre env -u SESSION_LOG_FOLD_MAX_BYTES)"
has   "WARN names the unset variable and the size" "WARN session-log fold: SESSION_LOG_FOLD_MAX_BYTES unset, log is $big_bytes bytes" "$out"
hasnt "and nothing is folded" "- FOLD " "$(cat "$LOG3")"
echo "negative control: variable set -> no unset-WARN"
big_log
out="$(fold_pre env SESSION_LOG_FOLD_MAX_BYTES=900000)"
hasnt "no unset-WARN when the instance set a threshold" "MAX_BYTES unset" "$out"
echo "negative control: unset, log under the floor -> silence"
seed_log
out="$(fold_pre env -u SESSION_LOG_FOLD_MAX_BYTES)"
hasnt "no unset-WARN for a small log" "MAX_BYTES unset" "$out"

echo "negative control: under the threshold -> no fold"
seed_log
out="$(fold_pre env SESSION_LOG_FOLD_MAX_BYTES=100000)"
hasnt "no FOLD marker under the threshold" "- FOLD " "$(cat "$LOG3")"

echo "the hook path never folds, threshold or not"
seed_log
(cd "$B3" && printf '{"session_id":"H","hook_event_name":"SessionEnd"}' | CLAUDE_PROJECT_DIR="$B3" SHARED_MEMORY_REPO="$TMP/nowhere" SESSION_LOG_FOLD_MAX_BYTES=600 bash "$CLOSING" >/dev/null 2>&1)
hasnt "no FOLD marker from the hook" "- FOLD " "$(cat "$LOG3")"

echo "invariant register: the close reads its drift and absorbs it into the baseline (2026-11-16)"
B6="$TMP/brain6"; mkdir -p "$B6/.claude" "$B6/docs/maintenance" "$B6/src"
git -C "$B6" init -q 2>/dev/null
printf 'X()\n' > "$B6/src/a.py"; printf 'X()\n' > "$B6/src/b.py"
printf 'root: ../..\n\n## K-1 — X must not spread\ninvariant: no X\npattern: X\\(\\)\npaths: --include=*.py src\nknown: src/a.py=1\nstatus: open\n' > "$B6/docs/maintenance/invariants.md"
out6=$( (cd "$B6" && CLAUDE_PROJECT_DIR="$B6" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit --session I 2>&1 </dev/null) )
has "close names the drift it read" "NEW site: src/b.py" "$out6"
has "close says it absorbed it" "1 drift line(s) read and absorbed" "$out6"
has "baseline now holds today's count" "known: src/a.py=1 src/b.py=1" "$(cat "$B6/docs/maintenance/invariants.md")"
has "the close line in the session log names it" "invariants: 1 drift line(s) absorbed" "$(tail -1 "$B6/docs/maintenance/session-log.md")"
out6=$( (cd "$B6" && CLAUDE_PROJECT_DIR="$B6" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit --session I2 2>&1 </dev/null) )
hasnt "negative control: no drift, no register line" "invariant register:" "$out6"

echo "a main session with running helpers hands over at its close (2026-12-31)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
B7="$TMP/brain7"; RECS="$B7/.claude-state/session-kind"; AREAS="$B7/.claude-state/session-areas"
mkdir -p "$B7/.claude" "$B7/docs/maintenance" "$RECS" "$AREAS" "$TMP/cfg7/sessions"
git_q -C "$B7" init -q
live() { printf '{"pid":%s,"sessionId":"%s","cwd":"%s","name":"%s"}' "$1" "$2" "$(native "$B7")" "$3" > "$TMP/cfg7/sessions/$2.json"; }
rec() { printf '{"launched":"2026-12-31T%s:00.000Z","kind":"technical"%s}' "$2" "${3:-}" > "$RECS/$1.json"; }
close7() { (cd "$B7" && CLAUDE_CONFIG_DIR="$(native "$TMP/cfg7")" SESSION_AREAS_ALIVE="${2:-1,2,3,4}" CLAUDE_PROJECT_DIR="$(native "$B7")" SHARED_MEMORY_REPO="$TMP/nowhere" bash "$CLOSING" --pre-commit --session "$1" 2>&1 </dev/null); }
team() { rm -f "$RECS"/* "$AREAS"/* "$B7"/.claude-state/*.stamp
  rec M 08:00; rec H1 09:00 ',"helps":"M"'; rec H2 10:00 ',"helps":"M"'; rec O 07:00; }
live 1 M tech-site; live 2 H1 tech-site-helper-1; live 3 H2 tech-site-helper-2; live 4 O tech-other
team; out="$(close7 M)"
has   "the helper started first leads, the other is named as its helper" "HAND OVER: tech-site-helper-1 is the main session from now on, tech-site-helper-2 help" "$out"
hasnt "its record helps nobody any more" '"helps"' "$(cat "$RECS/H1.json")"
has   "the other helper follows the new main session" '"helps":"H1"' "$(cat "$RECS/H2.json")"
hasnt "a session of its own is left alone" 'followed' "$(cat "$RECS/O.json")"
hasnt "a second run of the close step hands nothing over again" "HAND OVER" "$(close7 M)"
team; printf '{"id":"H1","pid":2,"areas":{},"claims":[{"path":"%s/docs"}]}' "$(native "$B7")" > "$AREAS/H1.json"
has   "a free helper goes before a busy one" "HAND OVER: tech-site-helper-2 is" "$(close7 M)"
team
has   "a helper whose process is gone is passed over" "HAND OVER: tech-site-helper-2 is the main session from now on. Before" "$(close7 M 1,3,4)"
team; close7 H1 >/dev/null
has   "a helper that closes itself is passed over" "HAND OVER: tech-site-helper-2 is" "$(close7 M)"
team
hasnt "negative control: a session without helpers prints nothing" "HAND OVER" "$(close7 O)"
hasnt "negative control: a helper that closes hands nothing over" "HAND OVER" "$(close7 H1)"
team; CLAUDE_CONFIG_DIR="$(native "$TMP/cfg7")" SESSION_AREAS_ALIVE=1,2,3,4 node "$(native "$HERE/../helpers/session-scope.cjs")" hand-over --session M --root "$(native "$B7")"
has   "without a close of the main session nothing is handed over" '"helps":"M"' "$(cat "$RECS/H1.json")"

echo
if [ "$fails" -eq 0 ]; then echo "test-session-closing: all checks passed"; exit 0; fi
echo "test-session-closing: $fails check(s) FAILED"; exit 1
