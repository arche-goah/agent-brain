#!/usr/bin/env bash
# covers: inbox-hint shared-memory-watch
# Effect proof for the OS-scheduled collector half: `shared-memory-watch.sh once` reports a foreign entry once and
# exits (it does not keep polling), a second pass reports nothing new, and a pass while a live watcher holds the lock
# does nothing; then helpers/inbox-hint.cjs's own selftest (cursor per session, NOTE lines never shown, bounded).
# Sandbox: bare remote + two checkouts, no network, no real data (the same setup as shared-memory-watch-test.sh).
# The temp dir goes to bash and git only, never as data into node or python (os-traps OS-3); inbox-hint's selftest
# makes its own temp dir inside node.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
. "$HERE/fixture-lib.sh"
need_subject WATCH scripts/shared-memory-watch.sh
need_subject HINT helpers/inbox-hint.cjs
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
. "$HERE/git-sandbox.sh"

BARE="$TMP/remote.git"; WORK="$TMP/work"; OTHER="$TMP/other"
git -c init.defaultBranch=main init -q --bare "$BARE"
git -c init.defaultBranch=main init -q "$WORK"
git -C "$WORK" config core.autocrlf false
git -C "$WORK" config user.email me@local
git -C "$WORK" config user.name Me
git -C "$WORK" remote add origin "$BARE"
mkdir -p "$WORK/domain"
printf 'one\n' > "$WORK/domain/a.md"
git -C "$WORK" add -A && git -C "$WORK" commit -qm first && git -C "$WORK" push -q -u origin main
git clone -q "$BARE" "$OTHER"
git -C "$OTHER" config core.autocrlf false
git -C "$OTHER" config user.email them@local
git -C "$OTHER" config user.name Them

STATE="$TMP/cursor.json"; LOCK="$TMP/lock"; mkdir -p "$LOCK"
run_once() { SHARED_MEMORY_REPO="$WORK" SHARED_MEMORY_STATE="$STATE" SHARED_MEMORY_LOCK_DIR="$LOCK" SHARED_MEMORY_SELF=me-local \
  bash "$WATCH" once 2>&1; }

out=$(run_once); rc=$?
[ "$rc" -eq 0 ] && ok "first pass seeds the cursor and exits (rc $rc)" || bad "first pass rc=$rc: $out"

printf -- '---\nname: entry\ndescription: a request\nmetadata:\n  von: them-machine\n  topic: domain\n  date: 2026-12-09\n---\n\nPlease review.\n' > "$OTHER/domain/request.md"
git -C "$OTHER" add -A && git -C "$OTHER" commit -qm "request" && git -C "$OTHER" push -q

start=$(date +%s)
out=$(run_once); rc=$?
took=$(( $(date +%s) - start ))
if printf '%s' "$out" | grep -aq '^FOUND:'; then ok "a foreign entry is reported by one pass"; else bad "no FOUND line: $out"; fi
[ "$took" -lt 30 ] && ok "the pass exits on its own (${took}s, no poll loop)" || bad "the pass took ${took}s - it kept polling"

out=$(run_once)
if printf '%s' "$out" | grep -aq '^FOUND:'; then bad "a second pass reported the same entry again: $out"; else ok "a second pass reports nothing new"; fi

# A live watcher holds the lock: the one-shot pass leaves it alone (no wait, no second poll).
sleep 300 & holder=$!
echo "$holder" > "$LOCK/shared-memory-watch.pid"   # the lock file shared-memory-watch.sh claims
start=$(date +%s)
out=$(run_once); rc=$?
took=$(( $(date +%s) - start ))
kill "$holder" 2>/dev/null
if [ "$took" -lt 10 ] && ! printf '%s' "$out" | grep -aq '^FOUND:'; then ok "with a live watcher holding the lock the pass does nothing (${took}s)"; else bad "the pass waited or polled beside a live watcher (${took}s): $out"; fi

node_out=$(node "$HINT" --selftest 2>&1); node_rc=$?   # the verdict and its line, never the number of cases: it stood here a second time
if [ "$node_rc" = 0 ] && printf '%s' "$node_out" | grep -aqE 'selftest: [1-9][0-9]* ok$'; then ok "$node_out"; else bad "inbox-hint selftest: rc=$node_rc $node_out"; fi

fixture_end
