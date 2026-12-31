#!/usr/bin/env bash
# covers: open-items
# Fixture test for scripts/open-items.py — both directions, no network.
# A fake shared-memory-inbox.py next to a copy of the script stands in for the real inbox;
# --owner "" skips the PR search. Proves: the repeat counter (same session once, a new
# session louder), a LOG-only request is listed, a capped / unreadable / "not checked"
# inbox reads as NOT checked (never as "nothing open"), "nothing open" is said when both
# sources are clean, parked items stay on one line, a lost counter says so.
# Usage: bash scripts/test-open-items.sh (exit 0 = pass)
set -u
export OPEN_ITEMS_TODAY=2026-10-29  # a standing approval's review date is judged against this, not the calendar
export OPEN_ITEMS_COUNTS=1   # the per-class counts line, a fixture seam only (the head line carries no total since 2026-12-12)
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
SRC="$(cd "$(dirname "$0")" && pwd)/open-items.py"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
. "$(dirname "$SRC")/fixture-lib.sh"; rm -f "$FIXTURE_COUNT_FILE"   # only fixture_copy_py is used here; the suite keeps its own ok/bad
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$SRC" ] || { echo "  FAIL script missing: $SRC"; exit 1; }

mkdir -p "$T/core/scripts" "$T/repo/.git" "$T/root"
# open-items runs ledger-reconcile.py as a subprocess; their imports follow by themselves (fixture_copy.py)
fixture_copy_py "$T/core" open-items.py ledger-reconcile.py
# The work-ledger registry: empty here (registered nothing on purpose); the ledger cases below
# use their own root.
mkdir -p "$T/root/.claude/rules"; printf '%s\n' '{"ledgers": []}' > "$T/root/.claude/rules/ledgers.json"
# The fake inbox prints whatever $T/inbox.txt holds — in UTF-8, like the real one (OS-9): unpinned,
# Windows wrote the em dash of an "optional: … —" line in cp1252 and the item read differently than
# on Linux (measured on PR #355: Windows '?', CI 'wait').
printf '%s\n' 'import os, sys' 'sys.stdout.reconfigure(encoding="utf-8")' \
  'sys.stdout.write(open(os.path.join(os.path.dirname(__file__), "..", "..", "inbox.txt"), encoding="utf-8").read())' \
  > "$T/core/scripts/shared-memory-inbox.py"

# OS-3: python is a native process; a Git-Bash /tmp path handed to it as DATA (--repo,
# --root) does not resolve on Windows, and every case would read an empty tree.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
mkdir -p "$T/tx"
# PR source: a saved GraphQL answer with no open PRs, unless a case says otherwise.
printf '%s\n' '{"data":{"viewer":{"login":"me"},"search":{"issueCount":0,"nodes":[]}}}' > "$T/noprs.json"
export OPEN_ITEMS_PR_FIXTURE; OPEN_ITEMS_PR_FIXTURE="$(native "$T/noprs.json")"
run() { # $1 session id ("" = hand run), [$2 root]; the transcript path sits next to the others
  local hi="{}" own=(--owner "${OWNER-me}")
  [ -n "${NO_OWNER_ARG:-}" ] && own=()  # a hand run without --owner: open-items asks eco_owner.py
  [ -n "$1" ] && hi="{\"session_id\":\"$1\",\"transcript_path\":\"$(native "$T/tx/$1.jsonl")\"}"
  "$PY" "$(native "$T/core/scripts/open-items.py")" ${own[@]+"${own[@]}"} --repo "$(native "$T/repo")" \
    --root "$(native "${2:-$T/root}")" --hook-input "$hi" 2>&1
}
# A transcript in which the list reached a human: the bootup block, then a real prompt.
# $2 = "notif" writes only a background notification after the bootup (nobody read it).
tx() {
  local p='{"type":"user","message":{"role":"user","content":"stand?"}}'
  [ "${2:-}" = notif ] && p='{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"}}'
  # the head form the bootup prints since 2026-12-12; `old` as $2 writes the earlier `open for us: N` form (both count)
  local h='open for us — changes (PRs) by whose move: none; tasks for the operator: none'
  [ "${2:-}" = old ] && h='open for us: 2'
  printf '%s\n' "{\"attachment\":{\"type\":\"hook_success\",\"hookEvent\":\"SessionStart\",\"content\":\"$h\"}}" "$p" > "$T/tx/$1.jsonl"
}
has() { case "$2" in *"$1"*) return 0;; esac; return 1; }

printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-09-05 [widget-suite] peer-b: ANFRAGE an inst-a (widget-suite/anfrage-ui-2026-09-05.md)' \
  '  - 2026-10-05 [core] peer-b: AN inst-a: #196 Windows-Check OK (core/LOG@2026-10-05#1)' > "$T/inbox.txt"

out=$(run a); tx a
has "open for us: 2" "$out" && ok "count line" || bad "count line: $out"
# the head line names its objects and carries no total (operator 2026-12-12, "Wie das Dashboard")
head1=$(head -1 <<<"$out")
case "$head1" in "open for us — changes (PRs) by whose move: "*"; tasks for the operator: "*) ok "head line names changes and operator tasks";; *) bad "head line: $head1";; esac
grep -aq '^open for us: [0-9]' <<<"$out" && bad "a total head line is still printed: $out" || ok "no total head line"
out0=$(OPEN_ITEMS_COUNTS= run a); grep -aq 'open for us: [0-9]' <<<"$out0" && bad "the counts line leaks without the seam: $out0" || ok "without the seam no count line at all"
has "2026-10-05 core/LOG" "$out" && ok "LOG-only request listed" || bad "LOG request missing: $out"
has "first report" "$out" && ok "first session = first report" || bad "first report: $out"
out=$(run a)
has "!! reported in" "$out" && bad "same session counted twice: $out" || ok "same session counts once"
out=$(run b); tx b
has "!! reported in 2 sessions" "$out" && ok "new session is louder" || bad "no escalation: $out"
# Counter inflation (measured 2026-10-09): a session without a transcript, a hand run, and a
# session where only a background notification followed the bootup never reached a human.
run ghost >/dev/null; run "" >/dev/null; run nobody >/dev/null; tx nobody notif
out=$(run c); tx c
has "!! reported in 3 sessions" "$out" && ok "phantom, hand and unread runs do not count" || bad "counter inflated: $out"
out=$(run d)
has "!! reported in 4 sessions" "$out" && ok "real sessions keep counting" || bad "real session lost: $out"
# A hand run never writes the counter — not even with a source skipped (measured 2026-10-09:
# such a run rewrote the file and every item lost its history).
tx d old; S="$T/root/.claude-state/open-items-seen.json"; before=$(cat "$S")   # the earlier head form still counts
OWNER= run "" >/dev/null; run "" >/dev/null
[ "$(cat "$S")" = "$before" ] && ok "hand runs leave the counter file untouched" || bad "hand run rewrote the counter"
out=$(run e1)
has "!! reported in 5 sessions" "$out" && ok "history survives hand runs" || bad "history lost: $out"
# One read per transcript and run, however many items name the session (2026-12-20: a session that never reached a human
# was read again for every item - 50 of the 56 s of a real start). Two items name `nobody` here.
reads=$("$PY" -c 'import runpy, sys
n = [0]
sys.addaudithook(lambda e, a: n.__setitem__(0, n[0] + 1) if e == "open" and str(a[0]).endswith("nobody.jsonl") else None)
sys.argv = sys.argv[1:]
try:
    runpy.run_path(sys.argv[0], run_name="__main__")
except SystemExit:
    pass
print("reads of nobody:", n[0])' "$(native "$T/core/scripts/open-items.py")" --owner me --repo "$(native "$T/repo")" --root "$(native "$T/root")" \
  --hook-input "{\"session_id\":\"e1\",\"transcript_path\":\"$(native "$T/tx/e1.jsonl")\"}" 2>&1 | tail -1)
[ "$reads" = "reads of nobody: 1" ] && ok "an unconfirmed session's transcript is read once per run" || bad "transcript reads: $reads"
# A start report delivered by session-bootup-bg.sh is not in the SessionStart record; its marker counts (2026-12-20)
mkdir -p "$T/root/.claude-state/bootup-bg"; : > "$T/root/.claude-state/bootup-bg/nobody.delivered"
out=$(run e1)
has "!! reported in 6 sessions" "$out" && ok "a start delivered in the background counts as reported" || bad "background start not counted: $out"

# Capped list: the inbox says 3, prints 2 — must read as NOT checked.
sed -i.bak 's/instance: 2/instance: 3/' "$T/inbox.txt"
out=$(run c)
has "shared-memory requests NOT checked" "$out" && ok "count mismatch = NOT checked" || bad "count mismatch silent: $out"
has "- nothing open" "$out" && bad "count mismatch read as nothing open" || ok "count mismatch is not 'nothing open'"

# SHARED_MEMORY_SELF unset: the inbox says "not checked".
printf '%s\n' 'shared-memory open requests: not checked - SHARED_MEMORY_SELF unset' > "$T/inbox.txt"
out=$(run d)
has "NOT checked" "$out" && ok "inbox 'not checked' = NOT checked" || bad "unset SELF read as clean: $out"

# Clean: zero requests, no owner.
printf '%s\n' 'shared-memory open requests to this instance: 0 (last 36500 days)' > "$T/inbox.txt"
out=$(run e)
has "- nothing open" "$out" && ok "clean = 'nothing open' said" || bad "clean not said: $out"
has "open for us: 0" "$out" && ok "clean count 0" || bad "clean count: $out"
# No owner at all (--owner "": eco_owner.py found none — no gh, not logged in): the PRs were never
# asked, so never "nothing open" (measured 2026-10-09) — but no red NOT checked line either, which
# no re-run could clear (fresh-brain trial 2026-10-31): one neutral note naming how to set it.
out=$(OWNER= run e2)
has "NOT checked" "$out" && bad "no owner gave a red NOT checked line: $out" || ok "no owner = no red NOT checked line"
has 'note: open PRs not looked for' "$out" && has 'set "owner" there' "$out" && ok "no owner = one note naming config/ecosystem.json" \
  || bad "no owner note missing: $out"
has "- nothing open" "$out" && bad "no owner read as nothing open: $out" || ok "no owner is not 'nothing open'"
# A real failure keeps its loud line: an owner is known and the search fails (gh error, offline).
out=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/no-such-answer.json")" run e3)
has "PR search NOT checked" "$out" && ok "owner known, search failed = PR search NOT checked" || bad "failed search silent: $out"
has "note: open PRs not looked for" "$out" && bad "failed search read as no owner: $out" || ok "failed search is not 'no owner'"
# A hand run without --owner asks eco_owner.py, the resolver the session start uses (here the
# brain's own word, so no network): the search runs and the clean state reads as nothing open.
mkdir -p "$T/root/config"; printf '%s\n' '{"owner": "me", "repos": {}}' > "$T/root/config/ecosystem.json"
out=$(NO_OWNER_ARG=1 OPEN_ITEMS_SHOW_PR_SEARCH=1 run e4)
has "pr-search: user:me " "$out" && has "- nothing open" "$out" && ok "no --owner: the owner from config/ecosystem.json" \
  || bad "hand run without --owner: $out"
rm -f "$T/root/config/ecosystem.json"

# Parked: one line, not dropped, not counted as active.
mkdir -p "$T/root/.claude/rules"
printf '%s\n' '{"parked":["grandma"]}' > "$T/root/.claude/rules/open-items.json"
printf '%s\n' 'shared-memory open requests to this instance: 1' \
  '  - 2026-09-08 [grandma3] peer-c: Rueckfrage (grandma3/rueckfrage-2026-09-08.md)' > "$T/inbox.txt"
out=$(run f)
# A REQUEST from another side in a parked domain is not parked away: it gets an answer.
has "open for us: 1 — ai 1" "$out" && ok "parked-domain request is answerable" || bad "parked request hidden: $out"
has "answer anyway: receipt, state, when it resumes" "$out" && ok "parked request says how to answer" || bad "parked answer hint: $out"
has "[parked]" "$out" && bad "request still on the parked line: $out" || ok "request off the parked line"
# Parked for ONE machine (devices.<SHARED_MEMORY_SELF>): the request stays parked there too, since
# the brain's other machine answers it; another machine id and no id see it as before.
printf '%s\n' '{"devices":{"content-box":{"parked":["grandma"]}}}' > "$T/root/.claude/rules/open-items.json"
out=$(SHARED_MEMORY_SELF=content-box run fd1)
has "[parked]" "$out" && ! has "open for us: 1 — ai 1" "$out" && ok "device-parked request stays parked on that machine" || bad "device park: $out"
out=$(SHARED_MEMORY_SELF=desk-box run fd2)
has "open for us: 1 —" "$out" && ! has "[parked]" "$out" && ok "negative control: another machine still lists it" || bad "device park leaked to another machine: $out"
out=$(SHARED_MEMORY_SELF= run fd3)
has "open for us: 1 —" "$out" && ! has "[parked]" "$out" && ok "negative control: no machine id, nothing device-parked" || bad "device park without id: $out"
# Content review of #1000: a broken pattern for one machine keeps the brain-wide park and says so.
printf '%s\n' '{"parked":["grandma"],"devices":{"content-box":{"parked":["(broken"]}}}' > "$T/root/.claude/rules/open-items.json"
out=$(SHARED_MEMORY_SELF=content-box run fd4)
has "answer anyway: receipt, state, when it resumes" "$out" && ok "broken device pattern keeps the brain-wide park" || bad "broken device pattern emptied the brain-wide park: $out"
has "device park NOT applied" "$out" && ok "broken device pattern is named" || bad "broken device pattern silent: $out"
# The dict form of brain-wide parked, and a machine key with capitals, park too.
printf '%s\n' '{"devices":{"Content-Box":{"parked":[{"match":"grandma"}]}}}' > "$T/root/.claude/rules/open-items.json"
out=$(SHARED_MEMORY_SELF=content-box run fd5)
has "[parked]" "$out" && ! has "open for us: 1 — ai 1" "$out" && ok "dict entry and capitalised machine key park" || bad "dict/capital device park: $out"
# Delta review nit: a non-string match is skipped, the run does not crash.
printf '%s\n' '{"devices":{"content-box":{"parked":[{"match":5},"grandma"]}}}' > "$T/root/.claude/rules/open-items.json"
out=$(SHARED_MEMORY_SELF=content-box run fd6)
has "[parked]" "$out" && ! has "Traceback" "$out" && ok "non-string match skipped, the rest parks" || bad "non-string match: $out"

# Pull requests (a saved GraphQL answer stands in for gh): whose move it is, dated waits,
# the shown date, parked repos. Viewer = me.
NOW=2099-12-31; PAST=2020-01-01   # a fixed far day: "this year's 31 December" was due today once a year (red on 2026-12-31)
pr() { # repo num author created body lastcommit reviews-json requests-json [comments-json]
  printf '{"number":%s,"title":"t%s","isDraft":false,"createdAt":"%sT10:00:00Z","body":"%s","author":{"login":"%s"},"repository":{"name":"%s"},"reviewRequests":{"nodes":%s},"latestReviews":{"nodes":%s},"commits":{"nodes":[{"commit":{"committedDate":"%s"}}]},"comments":{"nodes":%s}}' \
    "$2" "$2" "$4" "$5" "$3" "$1" "$8" "$7" "$6" "${9:-[]}"
}
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":10,"nodes":[%s,%s,%s,%s,%s,%s,%s,%s,%s,%s]}}}\n' \
  "$(pr suite-x 1 peer 2026-09-28 '' 2026-09-28T11:00:00Z '[{"author":{"login":"me"},"submittedAt":"2026-10-08T19:45:00Z"}]' '[]')" \
  "$(pr suite-x 2 peer 2026-09-29 '' 2026-10-09T11:00:00Z '[{"author":{"login":"me"},"submittedAt":"2026-10-08T19:45:00Z"}]' '[]')" \
  "$(pr owned 3 peer 2026-09-30 '' 2026-09-30T11:00:00Z '[]' '[]')" \
  "$(pr owned 4 peer 2026-10-01 '' 2026-10-01T11:00:00Z '[]' '[{"requestedReviewer":{"login":"me"}}]')" \
  "$(pr core 5 me 2026-10-02 "waiting-until: $NOW: alpha measurement" 2026-10-02T11:00:00Z '[]' '[]')" \
  "$(pr core 6 me 2026-10-03 "waiting-until: $PAST: alpha" 2026-10-03T11:00:00Z '[]' '[]')" \
  "$(pr grandma-suite 7 peer 2026-10-04 '' 2026-10-04T11:00:00Z '[]' '[]')"   "$(pr owned 8 me 2026-10-05 '' 2026-10-05T11:00:00Z '[]' '[]')"   "$(pr owned 9 me 2026-10-06 '' 2026-10-06T11:00:00Z '[{"author":{"login":"peer"},"submittedAt":"2026-10-07T09:00:00Z"}]' '[]')"   "$(pr owned 10 me 2026-10-06 '' 2026-10-06T11:00:00Z '[{"author":{"login":"peer"},"submittedAt":"2026-10-07T09:00:00Z"}]' '[]' '[{"author":{"login":"me"},"createdAt":"2026-10-07T10:00:00Z"}]')" > "$T/prs.json"
printf '%s\n' 'shared-memory open requests to this instance: 0' > "$T/inbox.txt"
printf '%s\n' '{"parked":["grandma"],"owners":{"owned":"peer"}}' > "$T/root/.claude/rules/open-items.json"
export OPEN_ITEMS_PR_FIXTURE; OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs.json")"
out=$(OWNER=me run p1); tx p1; out2=$(OWNER=me run p2)
line() { grep -F -- "$1" <<<"$2"; }
has "waiting on peer: we reviewed" "$(line 'suite-x#1 ' "$out")" && ok "approved, no commit since = waiting on author" || bad "approved PR: $(line 'suite-x#1 ' "$out")"
has "[PR|ai]" "$(line 'suite-x#2 ' "$out")" && ok "commit after our review = our move" || bad "new commit: $(line 'suite-x#2 ' "$out")"
has "is peer's to merge" "$(line 'owned#3 ' "$out")" && ok "owner's repo, no review asked = waiting" || bad "owner: $(line 'owned#3 ' "$out")"
has "[PR|ai]" "$(line 'owned#4 ' "$out")" && ok "review asked of us = our move" || bad "requested: $(line 'owned#4 ' "$out")"
has "waiting on peer: owned is peer's to merge, our own PR waits on that" "$(line 'owned#8 ' "$out")" && ok "own PR in an owner's repo = waiting on the owner" || bad "own PR, owner: $(line 'owned#8 ' "$out")"
has "[PR|ai]" "$(line 'owned#9 ' "$out")" && ok "owner reviewed our PR after the last commit = our move" || bad "own PR, review: $(line 'owned#9 ' "$out")"
has "waiting on peer" "$(line 'owned#10 ' "$out")" && ok "we answered the owner's review = waiting again" || bad "own PR, answered: $(line 'owned#10 ' "$out")"
# One login, two instances (measured 2026-10-11): the sibling's PR in an owner's repo was read
# as our own and filed as "waiting on the owner". With the instance key it is ours to look at.
KWS="$("$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import instance_key as k; print(k.key_for("ws"))' "$(native "$T/core/scripts")")"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr owned 11 me 2026-10-06 "fix <!-- instance-key: $KWS -->" 2026-10-06T11:00:00Z '[]' '[]')" > "$T/prs-sib.json"
sib=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-sib.json")" SHARED_MEMORY_SELF=mac OWNER=me run s1)
has "[PR|ai]" "$(line 'owned#11 ' "$sib")" && ok "sibling instance's PR = our move, not the owner's" || bad "sibling: $(line 'owned#11 ' "$sib")"
sib0=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-sib.json")" SHARED_MEMORY_SELF= OWNER=me run s0)
has "waiting on peer" "$(line 'owned#11 ' "$sib0")" && ok "negative control: without an own key the old reading (waiting) holds" || bad "no key: $(line 'owned#11 ' "$sib0")"
# A look by a sibling of OUR OS at the head stands for ours, as in pr-ball.py (measured
# 2026-10-22: the second macOS instance listed all 13 PRs of the first one as its move).
# Another OS's look does not: the check a PR asks for is per OS.
printf '%s\n' '{"people":{"x":{"devices":{"mac":{"os":"macos"},"mac2":{"os":"macos"},"ws":{"os":"windows"}}}}}' > "$T/repo/parties.json"
KMAC="$("$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import instance_key as k; print(k.key_for("mac"))' "$(native "$T/core/scripts")")"
osrun() { # $1 session, $2 key of the commenter
  local c='[{"author":{"login":"me"},"createdAt":"2026-10-07T10:00:00Z","body":"checked <!-- instance-key: KEY -->"}]'
  printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
    "$(pr owned 13 me 2026-10-06 "fix <!-- instance-key: $KMAC -->" 2026-10-06T11:00:00Z '[]' '[]' "${c/KEY/$2}")" > "$T/prs-os.json"
  OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-os.json")" SHARED_MEMORY_SELF=mac2 OWNER=me run "$1"
}
has "after the sibling instance's last commit" "$(line 'owned#13 ' "$(osrun o1 "$KMAC")")" && ok "same-OS sibling looked at the head = waiting" || bad "same-OS look: $(line 'owned#13 ' "$(osrun o1 "$KMAC")")"
has "[PR|ai]" "$(line 'owned#13 ' "$(osrun o2 "$KWS")")" && ok "negative control: another OS's look leaves the move with us" || bad "other-OS look: $(line 'owned#13 ' "$(osrun o2 "$KWS")")"
# The same for a PR of ANOTHER login that asked us for a review (Windows finding on #122:
# pr-ball.py went quiet, open-items.py kept it as our move).
peerrun() { # $1 session, $2 key of the commenter
  local c='[{"author":{"login":"me"},"createdAt":"2026-10-07T10:00:00Z","body":"checked <!-- instance-key: KEY -->"}]'
  printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
    "$(pr core 14 peer 2026-10-06 "fix" 2026-10-06T11:00:00Z '[]' '[{"requestedReviewer":{"login":"me"}}]' "${c/KEY/$2}")" > "$T/prs-peer.json"
  OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-peer.json")" SHARED_MEMORY_SELF=mac2 OWNER=me run "$1"
}
has "we reviewed or commented after the last commit" "$(line 'core#14 ' "$(peerrun o3 "$KMAC")")" && ok "another login's PR: same-OS sibling looked at the head = waiting" || bad "peer same-OS look: $(line 'core#14 ' "$(peerrun o3 "$KMAC")")"
has "[PR|ai]" "$(line 'core#14 ' "$(peerrun o4 "$KWS")")" && ok "negative control: another login's PR, another OS's look = our move" || bad "peer other-OS look: $(line 'core#14 ' "$(peerrun o4 "$KWS")")"
# The merger is another INSTANCE behind our login (measured 2026-11-02: every own core PR with
# both OS checks and green CI stood as "still ours"; a login-only owner could not say so).
# `owners` names a device of parties.json: our own PR waits on it, the merger itself keeps it,
# and a peer's PR nobody asked us about stays ours to check (our login is the merger's too).
printf '%s\n' '{"people":{"x":{"github":"me","devices":{"mac":{"os":"macos"},"ws":{"os":"windows"}}}}}' > "$T/repo/parties.json"
cp "$T/root/.claude/rules/open-items.json" "$T/oi-saved.json"
printf '%s\n' '{"parked":["grandma"],"owners":{"owned":"peer","core":"mac"}}' > "$T/root/.claude/rules/open-items.json"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"nodes":[%s,%s]}}}\n' \
  "$(pr core 15 me 2026-10-06 "fix <!-- instance-key: $KWS -->" 2026-10-06T11:00:00Z '[]' '[]')" \
  "$(pr core 16 peer 2026-10-06 "fix" 2026-10-06T11:00:00Z '[]' '[]')" > "$T/prs-inst.json"
instrun() { OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-inst.json")" SHARED_MEMORY_SELF="$2" OWNER=me run "$1"; }
iw=$(instrun i1 ws)
has "waiting on mac: core is mac's to merge" "$(line 'core#15 ' "$iw")" && ok "own PR, merger is a sibling instance = waiting on it" || bad "instance owner: $(line 'core#15 ' "$iw")"
has "[PR|ai]" "$(line 'core#16 ' "$iw")" && ok "peer's PR in a sibling-merged repo, no review asked = still ours to check" || bad "instance owner, peer PR: $(line 'core#16 ' "$iw")"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr core 17 me 2026-10-06 "fix <!-- instance-key: $KMAC -->" 2026-10-06T11:00:00Z '[]' '[]')" > "$T/prs-inst.json"
has "[PR|ai]" "$(line 'core#17 ' "$(instrun i2 mac)")" && ok "negative control: the merger instance's own PR is its own move" || bad "merger's own PR: $(line 'core#17 ' "$(instrun i2 mac)")"
# The owner written once in the shared memory (repo-owners.json), not in the instance's map.
printf '%s\n' '{"parked":["grandma"],"owners":{"owned":"peer"}}' > "$T/root/.claude/rules/open-items.json"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr core 15 me 2026-10-06 "fix <!-- instance-key: $KWS -->" 2026-10-06T11:00:00Z '[]' '[]')" > "$T/prs-inst.json"
printf '%s\n' '{"repos":{"core":{"owner":"mac","source":"fixture 2026-11-03"}}}' > "$T/repo/repo-owners.json"
has "waiting on mac: core is mac's to merge" "$(line 'core#15 ' "$(instrun i3 ws)")" && ok "owner from the shared memory's repo-owners.json = waiting on it" || bad "shared owner: $(line 'core#15 ' "$(instrun i3 ws)")"
printf '%s\n' '{"repos":{"core":{"owner":"mac"}}}' > "$T/repo/repo-owners.json"
has "[PR|ai]" "$(line 'core#15 ' "$(instrun i4 ws)")" && ok "negative control: a shared owner entry without its source is not read" || bad "shared owner without source: $(line 'core#15 ' "$(instrun i4 ws)")"
rm -f "$T/repo/repo-owners.json"
# Ready to merge (measured 2026-11-13, grandma3-suite #204): another login's PR in a repo the
# owners map gives to that login, our look after its last commit, macOS AND Windows OK at the head,
# CLEAN - whoever comes first merges (collab-watch step 4), so it is our move, not a wait.
# Negative controls: only one OS at the head, a draft, an OK at an older head.
mkdir -p "$T/core/helpers"; cp "$(dirname "$SRC")/../helpers/os-review.cjs" "$T/core/helpers/os-review.cjs"
readyrun() { # $1 session, $2 isDraft, $3 Windows comment sha, $4 mergeable
  local cm="{\"author\":{\"login\":\"me\"},\"createdAt\":\"2026-10-07T10:00:00Z\",\"body\":\"<!-- instance-key: $KMAC -->\\n**macOS OK at head \`abc1234\`**\"}"
  local cw="{\"author\":{\"login\":\"me\"},\"createdAt\":\"2026-10-08T10:00:00Z\",\"body\":\"<!-- instance-key: $KWS -->\\nWindows OK at head $3.\"}"
  printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[{"number":18,"title":"t18","isDraft":%s,"mergeStateStatus":"%s","createdAt":"2026-10-06T10:00:00Z","body":"","author":{"login":"peer"},"repository":{"name":"owned"},"reviewRequests":{"nodes":[]},"latestReviews":{"nodes":[]},"commits":{"nodes":[{"commit":{"oid":"abc1234def","committedDate":"2026-10-06T11:00:00Z"}}]},"comments":{"nodes":[%s,%s]}}]}}}\n' \
    "$2" "$4" "$cm" "$cw" > "$T/prs-ready.json"
  OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-ready.json")" SHARED_MEMORY_SELF=mac OWNER=me run "$1"
}
if command -v node >/dev/null 2>&1; then
  r=$(line 'owned#18 ' "$(readyrun r1 false abc1234 CLEAN)")
  has "[PR|ai]" "$r" && has "merge it, whoever comes first" "$r" && ok "both OS OK at the head, CLEAN = our move to merge" || bad "merge-ready: $r"
  has "waiting on peer" "$(line 'owned#18 ' "$(readyrun r2 false 0000000 CLEAN)")" && ok "negative control: Windows OK at an older head = still waiting" || bad "older head: $(line 'owned#18 ' "$(readyrun r2 false 0000000 CLEAN)")"
  has "waiting on peer" "$(line 'owned#18 ' "$(readyrun r3 true abc1234 CLEAN)")" && ok "negative control: a draft = still waiting" || bad "draft: $(line 'owned#18 ' "$(readyrun r3 true abc1234 CLEAN)")"
  has "waiting on peer" "$(line 'owned#18 ' "$(readyrun r4 false abc1234 BLOCKED)")" && ok "negative control: BLOCKED = still waiting" || bad "conflict: $(line 'owned#18 ' "$(readyrun r4 false abc1234 BLOCKED)")"
else
  echo "  SKIP merge-ready cases: no node on this machine (the reader is os-review.cjs)"
fi
cp "$T/oi-saved.json" "$T/root/.claude/rules/open-items.json"
rm -f "$T/repo/parties.json"
# The check was answered in the shared memory, not on the PR (measured 2026-10-11: two
# sibling PRs checked at their heads stayed "our move"). Our text naming THIS head = waiting;
# an older head, or someone else's text naming it, leaves the move with us.
HEAD12=abcdef1234567890abcdef1234567890abcdef12
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr core 12 me 2026-10-06 "fix <!-- instance-key: $KWS -->" 2026-10-06T11:00:00Z '[]' '[]' | sed "s/\"commit\":{/\"commit\":{\"oid\":\"$HEAD12\",/")" > "$T/prs-sm.json"
smrun() { OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-sm.json")" SHARED_MEMORY_SELF=mac OWNER=me run "$1"; }
mkdir -p "$T/repo/core"
printf '%s\n' '---' 'name: a' 'metadata:' '  von: mac' '---' 'Checked at head `abcdef1`: OK.' > "$T/repo/core/antwort.md"
has "our check of this head is in the shared memory" "$(line 'core#12 ' "$(smrun m1)")" && ok "own shared-memory answer at this head = waiting" || bad "sm answer: $(line 'core#12 ' "$(smrun m1)")"
printf '%s\n' '---' 'name: a' 'metadata:' '  von: mac' '---' 'Checked at head `1111111`: OK.' > "$T/repo/core/antwort.md"
printf '%s\n' '# LOG' '' '## 2026-10-11 · mac — AN ws: checked 2222222' 'ok' '' '## 2026-10-11 · ws — AN mac: please check abcdef1' 'x' > "$T/repo/core/LOG.md"
has "[PR|ai]" "$(line 'core#12 ' "$(smrun m2)")" && ok "negative control: an older head or a foreign text naming the head stays our move" || bad "stale/foreign sha: $(line 'core#12 ' "$(smrun m2)")"
printf '%s\n' '# LOG' '' '## 2026-10-11 · mac — AN ws: checked abcdef1 OK' 'ok' > "$T/repo/core/LOG.md"
has "our check of this head is in the shared memory" "$(line 'core#12 ' "$(smrun m3)")" && ok "own LOG section naming this head = waiting" || bad "sm LOG: $(line 'core#12 ' "$(smrun m3)")"
# The real setting is a comma list "<device>,<alias>,…" (macOS check of #286): the device token counts.
sml=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-sm.json")" SHARED_MEMORY_SELF="mac,person:x,os:macos" OWNER=me run m4)
has "our check of this head is in the shared memory" "$(line 'core#12 ' "$sml")" && ok "self as a comma list: the device token counts" || bad "comma-list self: $(line 'core#12 ' "$sml")"
rm -rf "$T/repo/core"
# Our own open check request naming the PR (2026-11-03: own PRs waiting on a Windows check we had
# asked for printed as our move): its addressee moves for one day, then it is ours with a reminder.
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"nodes":[%s,%s]}}}\n' \
  "$(pr core 40 me 2026-10-06 "fix" 2026-10-06T11:00:00Z '[]' '[]')" "$(pr core 42 me 2026-10-06 "fix" 2026-10-06T11:00:00Z '[]' '[]')" > "$T/prs-req.json"
mkdir -p "$T/repo/core"
reqfile() { printf '%s\n' '---' 'name: r' "description: \"Windows check core #40 #41\"" 'metadata:' '  von: mac' "  date: $1" "  status: $2" '  next: ws' '---' 'please' > "$T/repo/core/request-x.md"; }
rqrun() { OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-req.json")" SHARED_MEMORY_SELF=mac OWNER=me run "$1"; }
reqfile "$("$PY" -c 'import datetime; print(datetime.date.today())')" open
rq=$(rqrun q1)
has "waiting on ws" "$(line 'core#40 ' "$rq")" && ok "own open check request names the PR = waiting on its addressee" || bad "request wait: $(line 'core#40 ' "$rq")"
has "[PR|ai]" "$(line 'core#42 ' "$rq")" && ok "negative control: a PR the request does not name stays ours" || bad "unnamed PR: $(line 'core#42 ' "$rq")"
reqfile 2026-01-01 open
has "has no answer - ask that machine by name" "$(line 'core#40 ' "$(rqrun q2)")" && ok "a request older than a day hands the PR back with the reminder" \
  || bad "old request: $(line 'core#40 ' "$(rqrun q2)")"
reqfile "$("$PY" -c 'import datetime; print(datetime.date.today())')" answered
has "[PR|ai]" "$(line 'core#40 ' "$(rqrun q3)")" && ok "negative control: an answered request no longer holds the PR" || bad "answered: $(line 'core#40 ' "$(rqrun q3)")"
reqfile "$("$PY" -c 'import datetime; print(datetime.date.today())')" open
printf '%s\n' '---' 'name: a' 'metadata:' '  von: ws' '---' 'Re request-x: Windows OK.' > "$T/repo/core/reply.md"
has "[PR|ai]" "$(line 'core#40 ' "$(rqrun q4)")" && ok "a reply naming the request answers it although its status stayed open" || bad "reply: $(line 'core#40 ' "$(rqrun q4)")"
printf '%s\n' '# LOG' '' '## 2026-10-11 · mac — asked ws: see request-x' 'x' > "$T/repo/core/LOG.md"
printf '%s\n' '---' 'name: a' 'metadata:' '  von: mac' '---' 'posted request-x' > "$T/repo/core/reply.md"
has "waiting on ws" "$(line 'core#40 ' "$(rqrun q5)")" && ok "negative control: our own mentions of the request answer nothing" || bad "own mention: $(line 'core#40 ' "$(rqrun q5)")"
rm -rf "$T/repo/core"
has "waiting until $NOW: alpha measurement" "$(line 'core#5 ' "$out")" && ok "dated wait is quiet" || bad "dated wait: $(line 'core#5 ' "$out")"
has "that date has passed" "$(line 'core#6 ' "$out")" && ok "past wait is louder" || bad "past wait: $(line 'core#6 ' "$out")"
has "2026-09-28 suite-x#1" "$out" && ok "shown date = opened date" || bad "date: $out"
has "[parked] grandma-suite#7" "$out" && ok "parked PR on the parked line" || bad "parked PR: $out"
has "(+5 waiting on others or a date)" "$out" && ok "header counts the waits apart" || bad "wait header: $(head -1 <<<"$out")"
outc=$(OWNER=me OPEN_ITEMS_WAIT_COLLAPSE=2 run p3)
has "- [wait] 5 waiting on others or a date: " "$outc" && [ -z "$(line '|wait] ' "$outc")" ] && ok "many waits collapse into one line" || bad "collapse: $outc"
# Standing PRs collapse the same way (measured 2026-10-28: 16 such lines, 4.2 of 20 KB of the
# session start); a standing request keeps its line — the gate names it by its topic words.
PS="$T/root-ps"; mkdir -p "$PS/.claude/rules"; cp "$T/root/.claude/rules/open-items.json" "$PS/.claude/rules/"
printf '%s\n' '{"classes":[{"name":"our PRs","kind":"PR","granted":"\"handle them\" 2026-10-11"}]}' > "$PS/.claude/rules/open-items-standing.json"
outs=$(OWNER=me OPEN_ITEMS_WAIT_COLLAPSE=2 run p4 "$PS")
has "- [PR-standing] 3 PRs: suite-x#2, owned#4, owned#9 — first report" "$outs" \
  && ok "many standing PRs collapse into one line" || bad "standing collapse: $outs"
[ "$(line '[PR|standing]' "$outs" | grep -ac .)" = 1 ] && has "core#6 " "$(line '[PR|standing]' "$outs")" \
  && ok "a standing PR past its date keeps its own line" || bad "dated standing: $outs"
has "standing 4" "$(line "counts (fixture seam)" "$outs")" && ok "the counts still count each standing PR" || bad "standing header: $(line "counts (fixture seam)" "$outs")"
outs=$(OWNER=me OPEN_ITEMS_WAIT_COLLAPSE=5 run p5 "$PS")
[ "$(grep -c -F '[PR|standing]' <<<"$outs")" = 4 ] && ! has "[PR-standing]" "$outs" \
  && ok "negative control: few standing PRs keep their lines" || bad "below threshold: $outs"
# A PR a release scope left out is ordinary agent work again once that scope is closed: its next move is the merge into
# train/next, which needs no word - only the cut of the next release does. Read as "the operator's" it was asked about
# at a session start although the merge rules had answered it (2026-12-17; the class dates from before train/next).
mkdir -p "$PS/.claude-state"
for st in closed open; do
  printf '{"version":"9.9.9","repo":"core","status":"%s","items":[],"excluded":{"owned#4":"next train"}}\n' "$st" > "$PS/.claude-state/release-scope.json"
  outs=$(OWNER=me OPEN_ITEMS_WAIT_COLLAPSE=5 run "p6$st" "$PS")
  has "[PR|standing]" "$(line 'owned#4 ' "$outs")" && ! has "operator's word" "$(line 'owned#4 ' "$outs")" \
    && ok "a PR left out of a release ($st scope) stays the agent's work" || bad "left out, $st scope: $(line 'owned#4 ' "$outs")"
done
rm -rf "$PS/.claude-state"
l1=$(line 'suite-x#1 ' "$out2")
has "waiting on peer" "$l1" && ! has "reported in" "$l1" && ok "a wait does not count up" || bad "a wait was counted: $l1"
has "!! reported in 2 sessions" "$(line 'core#6 ' "$out2")" && ok "past wait counts up" || bad "past wait count: $(line 'core#6 ' "$out2")"
has "nothing done yet" "$(line 'core#6 ' "$out2")" && ok "no own move since the first report = nothing done yet" || bad "idle claim: $(line 'core#6 ' "$out2")"
# "nothing done yet" is a claim (measured 2026-10-12: an own PR with a commit and a comment the
# same day was printed so in 17 sessions). An own commit after the first report names that move.
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr core 13 me 2026-10-03 '' "${NOW}T09:00:00Z" '[]' '[]')" > "$T/prs-mv.json"
OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-mv.json")" OWNER=me run v1 >/dev/null; tx v1
mv=$(line 'core#13 ' "$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-mv.json")" OWNER=me run v2)")
has "last own move $NOW — still ours" "$mv" && ! has "nothing done yet" "$mv" && ok "own move since the first report is named, not 'nothing done'" || bad "own move: $mv"
# A wait dated TODAY is due today, not quiet (measured 2026-10-15: quiet through its own date, a
# measurement done that day read as missing the next morning — the marker was never moved).
TODAY=$(date +%Y-%m-%d)
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":1,"nodes":[%s]}}}\n' \
  "$(pr core 14 me 2026-10-03 "waiting-until: $TODAY: third measurement" 2026-10-03T11:00:00Z '[]' '[]')" > "$T/prs-due.json"
due=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-due.json")" OWNER=me run d1)
has "!! due today (third measurement) — do it, then move or drop the waiting-until line" "$(line 'core#14 ' "$due")" && ok "wait on its own date is due" || bad "due today: $due"
has "open for us: 1 — ai 1" "$due" && ok "a due wait counts as ours" || bad "due count: $(head -1 <<<"$due")"
has "read the work's own record before calling it undone" "$(line 'core#6 ' "$out")" && ok "past wait names the stale-marker reading" || bad "past wording: $(line 'core#6 ' "$out")"
OPEN_ITEMS_PR_FIXTURE="$(native "$T/noprs.json")"

# WHO acts: circle field in the request file (read at origin/main), a request addressed to
# a person by name, an agent class from --classify, and the rest printed as '?'.
GIT() { git -C "$T/repo" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
rm -rf "$T/repo" && mkdir -p "$T/repo/core" "$T/repo/ops" && GIT init -q
printf '%s\n' '---' 'name: a' 'metadata:' '  von: peer-b' '  circle: C' '---' 'body' > "$T/repo/core/anfrage-c-2026-09-13.md"
printf '%s\n' '---' 'name: b' 'metadata:' '  von: peer-b' '  circle: E' '---' 'body' > "$T/repo/ops/anfrage-e-2026-09-26.md"
printf '%s\n' '---' 'name: c' 'metadata:' '  von: peer-c' '---' 'body' > "$T/repo/ops/anfrage-x-2026-09-06.md"
GIT add -A && GIT commit -q -m init && GIT update-ref refs/remotes/origin/main HEAD
printf '%s\n' '{"humans":["Opname"]}' > "$T/root/.claude/rules/open-items.json"
printf '%s\n' 'shared-memory open requests to this instance: 5' \
  '  - 2026-09-13 [core] peer-b: ANFRAGE an inst-a (core/anfrage-c-2026-09-13.md)' \
  '  - 2026-09-26 [ops] peer-b: ANFRAGE an inst-a (ops/anfrage-e-2026-09-26.md)' \
  '  - 2026-09-06 [ops] peer-c: ANFRAGE an Opname-mac, braucht Netz (ops/anfrage-x-2026-09-06.md)' \
  '  - 2026-09-08 [ops] peer-c: Rueckfrage an Opname (ops/rueckfrage-y-2026-09-08.md)' \
  '  - 2026-10-05 [core] peer-b: AN inst-a: Check OK (core/LOG@2026-10-05#1)' > "$T/inbox.txt"
out=$(run h)
has "[request|ai] 2026-09-13" "$out" && ok "circle C = ai" || bad "circle C: $out"
has "[request|human] 2026-09-26" "$out" && ok "circle E = human" || bad "circle E: $out"
has "[request|human] 2026-09-08" "$out" && ok "addressed to a person = human" || bad "person: $out"
has "[request|?] 2026-09-06" "$out" && ok "no data = '?'" || bad "unclassified: $out"
has "[request|?] 2026-09-06" "$out" && ok "machine id built from the name is not the person" || bad "machine id read as a person: $out"
has "unclassified 2" "$out" && ok "header counts the '?'" || bad "header: $(head -1 <<<"$out")"
has "classify every '?' item" "$out" && ok "'?' asks for --classify" || bad "no classify hint: $out"
"$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'anfrage-x-2026-09-06.md=human:needs the operator net definition' >/dev/null 2>&1
out=$(run i)
has "[request|human] 2026-09-06" "$out" && ok "--classify by file name sticks" || bad "classify lost: $out"
has "needs the operator net definition" "$out" && ok "the reason is printed" || bad "reason missing: $out"
out=$("$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" --classify 'x=maybe' 2>&1)
has "bad --classify" "$out" && ok "bad class refused" || bad "bad class accepted: $out"

# Two LOG entries of one sender on one day: the inbox prints each with its own id
# (`<area>/LOG@<date>#<n>`), and a class or a counter belongs to that id alone. The old key
# (date + sender + first 40 chars) collided, cut at blanks and passed classes on (15 fixes).
printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: first note (core/LOG@2026-10-07#1)' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: second, a real request (core/LOG@2026-10-07#2)' > "$T/inbox.txt"
out=$(run j0)
has "--classify 'core/LOG@2026-10-07#1=" "$out" \
  && ok "hint prints the exact LOG id" || bad "hint lacks the exact id: $out"
# The old short form is no id: refused, nothing saved, the exact ids offered.
cout=$("$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'LOG 2026-10-07 peer-b=ai:short form' 2>&1); rc=$?
[ "$rc" = 2 ] && has "matches no open request" "$cout" && ! has "classified:" "$cout" \
  && ok "unknown id refused, nothing saved" || bad "unknown id accepted (rc=$rc): $cout"
has "   core/LOG@2026-10-07#2" "$cout" && ok "refusal lists the exact ids" || bad "no exact ids offered: $cout"
out=$(run j)
[ "$(grep -c '\[request|?\] 2026-10-07' <<<"$out")" = 2 ] && ok "short LOG form classifies nothing" \
  || bad "short LOG form leaked a class: $out"
"$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'core/LOG@2026-10-07#1=ai:ack only' >/dev/null 2>&1
out=$(run k)
[ "$(grep -c '\[request|ai\] 2026-10-07' <<<"$out")" = 1 ] && [ "$(grep -c '\[request|?\] 2026-10-07' <<<"$out")" = 1 ] \
  && ok "a LOG id classifies exactly its own entry" || bad "LOG id class spread or missed: $out"
# Several --classify flags all count (measured 2026-10-11: only the last one did).
"$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'core/LOG@2026-10-07#1=ai:first' --classify 'core/LOG@2026-10-07#2=ai:second' >/dev/null 2>&1
out=$(run l)
[ "$(grep -c '\[request|ai\] 2026-10-07' <<<"$out")" = 2 ] && ok "two --classify flags both stick" || bad "classify lost: $out"
# An item the session start listed closes mid-session (answered) before it was classified: the
# Stop gate still judges the first reply against the start block, so --classify must take it
# (measured twice 2026-10-12; the way out was a hand edit). An id never listed stays refused.
printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: first note (core/LOG@2026-10-07#1)' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: second, a real request (core/LOG@2026-10-07#2)' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: third, answered soon (core/LOG@2026-10-07#3)' \
  | sed 's/instance: 2/instance: 3/' > "$T/inbox.txt"
run m0 >/dev/null
printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: first note (core/LOG@2026-10-07#1)' \
  '  - 2026-10-07 [core] peer-b: AN inst-a: second, a real request (core/LOG@2026-10-07#2)' > "$T/inbox.txt"
cout=$("$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'core/LOG@2026-10-07#3=ai:answered already' 2>&1); rc=$?
[ "$rc" = 0 ] && has "classified: core/LOG@2026-10-07#3 = ai" "$cout" \
  && ok "an item the start listed is classifiable after it closed" || bad "closed listed item refused (rc=$rc): $cout"
cout=$("$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'core/LOG@2026-10-07#9=ai:never listed' 2>&1); rc=$?
[ "$rc" = 2 ] && ok "an id never listed is still refused" || bad "never-listed id accepted (rc=$rc): $cout"

# The first entry is answered and leaves the inbox: the second keeps its own id, class and
# counter — nothing is taken over (the old key passed the first one's class to the second).
printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-10-09 [core] peer-b: AN inst-a, inst-b, inst-c, inst-d, inst-e: run one (core/LOG@2026-10-09#1)' \
  '  - 2026-10-09 [core] peer-b: AN inst-a, inst-b, inst-c, inst-d, inst-e: run two (core/LOG@2026-10-09#2)' > "$T/inbox.txt"
"$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$T/root")" --repo "$(native "$T/repo")" \
  --classify 'core/LOG@2026-10-09#1=ai:first only' >/dev/null 2>&1
run twin1 >/dev/null; tx twin1; run twin2 >/dev/null; tx twin2; out=$(run twin3); tx twin3
has "!! reported in 3 sessions" "$(line 'run two' "$out")" && ok "second entry counts while both are open" || bad "twin count: $(line 'run two' "$out")"
printf '%s\n' 'shared-memory open requests to this instance: 1' \
  '  - 2026-10-09 [core] peer-b: AN inst-a, inst-b, inst-c, inst-d, inst-e: run two (core/LOG@2026-10-09#2)' > "$T/inbox.txt"
out=$(run twin4); tx twin4
l=$(line 'run two' "$out")
has "[request|?] 2026-10-09" "$l" && ! has "first only" "$l" \
  && ok "the second entry does not take over the first one's class" || bad "class taken over: $l"
has "!! reported in 4 sessions" "$l" && ok "the second entry keeps its own counter" || bad "counter lost: $l"
# Same id, edited wording: class and counter stay (they belong to the id, not to the words).
printf '%s\n' 'shared-memory open requests to this instance: 1' \
  '  - 2026-10-09 [core] peer-b: AN inst-a, inst-b, inst-c, inst-d, inst-e: run one (core/LOG@2026-10-09#1)' > "$T/inbox.txt"
run twin5 >/dev/null; tx twin5
printf '%s\n' 'shared-memory open requests to this instance: 1' \
  '  - 2026-10-09 [core] peer-b: AN inst-a, inst-b, inst-c, inst-d, inst-e: run one, reworded (core/LOG@2026-10-09#1)' > "$T/inbox.txt"
out=$(run twin6)
l=$(line 'reworded' "$out")
has "[request|ai] 2026-10-09" "$l" && has "!! reported in" "$l" && ok "edited text keeps class and counter" || bad "edit reset the entry: $l"
# Standing approval (full-audit 2026-10-15, Windows instance): a class the operator approved once
# for good prints as `standing` in its own group. The same topic to another machine, an excluded
# text and an item the data gives to a person are not standing; an entry without the operator's
# quoted words and date is refused with a line, and its items are asked as before.
rm -rf "$T/repo" && mkdir -p "$T/repo/core" && GIT init -q
printf '%s\n' '---' 'name: s1' 'metadata:' '  von: peer-b' '  audience: inst-a' '---' 'body' > "$T/repo/core/request-mine-2026-10-14.md"
printf '%s\n' '---' 'name: s2' 'metadata:' '  von: peer-b' '  audience: inst-b, os:shared' '---' 'body' > "$T/repo/core/request-other-2026-10-14.md"
printf '%s\n' '---' 'name: s3' 'metadata:' '  von: peer-b' '  audience: inst-a' '  circle: E' '---' 'body' > "$T/repo/core/request-person-2026-10-14.md"
printf '%s\n' '---' 'name: s4' 'metadata:' '  von: peer-b' '  audience: inst-a' '---' 'body' > "$T/repo/core/request-pin-2026-10-14.md"
GIT add -A && GIT commit -q -m standing && GIT update-ref refs/remotes/origin/main HEAD
printf '%s\n' 'shared-memory open requests to this instance: 5' \
  '  - 2026-10-14 [core] peer-b: check the fixture run (core/request-mine-2026-10-14.md)' \
  '  - 2026-10-14 [core] peer-b: check the other run (core/request-other-2026-10-14.md)' \
  '  - 2026-10-14 [core] peer-b: decide the budget (core/request-person-2026-10-14.md)' \
  '  - 2026-10-14 [core] peer-b: move the stable pin (core/request-pin-2026-10-14.md)' \
  '  - 2026-10-14 [core] peer-b: AN inst-a: answer the log question (core/LOG@2026-10-14#1)' > "$T/inbox.txt"
SR="$T/root-st"; mkdir -p "$SR/.claude/rules"
printf '%s\n' '{"classes":[{"name":"requests to this machine","kind":"request","audience":["inst-a"],"excludes":["\\bpin\\b"],"granted":"\"handle them without asking\" 2026-10-11"}]}' \
  > "$SR/.claude/rules/open-items-standing.json"
st=$(run st1 "$SR")
has "[request|standing] 2026-10-14 core/request-mine-2026-10-14.md" "$st" && ok "item of a standing class = standing" || bad "standing class missed: $st"
has "standing approval 'requests to this machine', granted 2026-10-11" "$(line 'request-mine' "$st")" && ok "standing item names its class and date" || bad "standing why: $(line 'request-mine' "$st")"
has "[request|standing]" "$(line 'answer the log question' "$st")" && ok "LOG request addressed to this instance = standing" || bad "LOG standing: $(line 'answer the log question' "$st")"
has "[request|?]" "$(line 'request-other' "$st")" && ok "negative control: same topic to another machine is not standing" || bad "other machine: $(line 'request-other' "$st")"
has "[request|?]" "$(line 'request-pin' "$st")" && ok "negative control: an excluded text is not standing" || bad "excluded: $(line 'request-pin' "$st")"
has "[request|human]" "$(line 'request-person' "$st")" && ok "negative control: an item the data gives to a person stays human" || bad "person: $(line 'request-person' "$st")"
has "open for us: 5 — ai 0 · human 1 · unclassified 2 · standing 2" "$st" && ok "header counts the standing items" || bad "standing header: $(head -1 <<<"$st")"
gl=$(grep -n -F -- '- standing approval — no question needed: report these' <<<"$st" | cut -d: -f1)
pl=$(grep -n -F -- '[request|human] 2026-10-14' <<<"$st" | cut -d: -f1)
ml=$(grep -n -F -- 'request-mine' <<<"$st" | cut -d: -f1)
[ -n "$gl" ] && [ "$gl" -gt "$pl" ] && [ "$ml" -gt "$gl" ] && ok "standing items form their own group after the others" || bad "standing group order: $st"
# 2026-12-17: the heading ordered "handle these, then report", start-report-gate.cjs denies that merge in the first turn.
# Every text that says what the first reply does with them names the limit.
CORE_ROOT="$(dirname "$SRC")/.."
for t in "open-items.py heading|$(sed -n "${gl:-1}p" <<<"$st")" \
         "session-bootup.sh|$(grep -F 'items under a standing approval' "$CORE_ROOT/helpers/session-bootup.sh")" \
         "template open-items-standing.json|$(grep -F '"_comment"' "$CORE_ROOT/templates/rules-instance/open-items-standing.json")" \
         "rules/intelligence.md|$(grep -F -A2 'a class with a standing approval' "$CORE_ROOT/rules/intelligence.md")"; do
  has "from the second turn" "${t#*|}" && ok "first turn limit named: ${t%%|*}" || bad "no first turn limit in ${t%%|*}: ${t#*|}"
done
! grep -q "due for review" <<<"$st" && ok "a standing approval granted 18 days ago is not due" || bad "fresh approval named due: $st"
st_old=$(OPEN_ITEMS_TODAY=2027-02-01 run st1b "$SR")
grep -q "standing approval 'requests to this machine' due for review (granted 2026-10-11, reviewed never)" <<<"$st_old" \
  && has "[request|standing]" "$(line 'request-mine' "$st_old")" \
  && ok "a standing approval older than 90 days is named due and still applies" || bad "due approval: $st_old"
# --top covers the standing group too (audit-audit 2026-12-14 AA-22: --top 5 cut own and operator items, while 42
# standing lines = 13 KB filled the start report to its 32 KiB cut). The rest is one [more] line naming the side.
stt=$("$PY" "$(native "$T/core/scripts/open-items.py")" --owner me --repo "$(native "$T/repo")" --root "$(native "$SR")" --hook-input "{}" --top 1 2>&1)
[ "$(grep -c -F '|standing]' <<<"$stt")" = 1 ] && has "1 more under a standing approval" "$(line '[more]' "$stt")" \
  && ok "--top 1 prints one standing item and names the rest in the [more] line" || bad "top standing: $stt"
printf '%s\n' '{"classes":[{"name":"requests to this machine","kind":"request","audience":["inst-a"],"granted":"the operator said so 2026-10-11"}]}' \
  > "$SR/.claude/rules/open-items-standing.json"
st=$(run st2 "$SR")
has "!! open for us: standing approval 'requests to this machine' refused — \"granted\" must quote the operator's words" "$st" && ok "entry without the quoted words is refused with a line" || bad "unquoted grant accepted: $st"
has "[request|standing]" "$st" && bad "refused entry still applied: $st" || ok "refused entry applies to nothing"
printf '%s\n' '{"classes":[{"name":"requests to this machine","kind":"request","audience":["inst-a"],"granted":"\"handle them without asking\""}]}' \
  > "$SR/.claude/rules/open-items-standing.json"
st=$(run st3 "$SR")
has "standing approval 'requests to this machine' refused" "$st" && ! has "[request|standing]" "$st" && ok "entry without a date is refused" || bad "undated grant accepted: $st"
printf '%s\n' 'shared-memory open requests to this instance: 2' \
  '  - 2026-09-05 [widget-suite] peer-b: ANFRAGE an inst-a (widget-suite/anfrage-ui-2026-09-05.md)' \
  '  - 2026-10-05 [core] peer-b: AN inst-a: #196 Windows-Check OK (core/LOG@2026-10-05#1)' > "$T/inbox.txt"

# Work ledgers (measured 2026-10-25: "open for us: 3" while ordered points sat in the brain's
# own ledgers). Open entries are listed (todo = ai, decision = human), done ones and lessons not;
# no registry and an unreadable format each say NOT checked, never "nothing open".
L="$T/root-led"; mkdir -p "$L/.claude/rules" "$L/docs/x"
printf '%s\n' 'shared-memory open requests to this instance: 0 (last 36500 days)' > "$T/inbox.txt"
out=$(run "" "$L")
has "work ledgers (no readable .claude/rules/ledgers.json) NOT checked" "$out" && ok "no ledger registry = NOT checked" || bad "no registry silent: $out"
has "- nothing open" "$out" && bad "no registry read as nothing open: $out" || ok "no registry is not 'nothing open'"
printf '%s\n' '{"ledgers": ["docs/x/open.md", "docs/x/heads.md"]}' > "$L/.claude/rules/ledgers.json"
printf '%s\n' '# x' '' '- [ ] Remeasure the ipc folders 2026-10-11' '  - `id: ipc-remeasure`  `class: todo`  `origin: derived`' '' \
  '- [ ] Pick a name' '  id: pick-name' '  class: decision' '' \
  '- [x] Done thing' '  id: done-thing' '' \
  '- [ ] Never minimise the window' '  id: minimise-lesson' '  class: lesson' > "$L/docs/x/open.md"
printf '%s\n' '# y' '' '## Heading entry' '' '- id: `heading-entry`' '- class: todo' > "$L/docs/x/heads.md"
out=$(run "" "$L")
has "[ledger|ai] 2026-10-11 ipc-remeasure — derived: Remeasure the ipc folders" "$out" && ok "open ledger todo listed as ai" || bad "ledger todo missing: $out"
has "[ledger|ai]  pick-name" "$out" && has "a decision without an exit line" "$out" && ok "ledger decision without an exit asks to be sorted (2026-11-06)" || bad "ledger decision: $out"
has "done-thing" "$out" && bad "done entry listed: $out" || ok "done entry not listed"
has "minimise-lesson" "$out" && bad "lesson listed: $out" || ok "lesson not listed"
has "ledger docs/x/heads.md (id: fields but no '- [ ]' entries" "$out" && ok "unreadable ledger format = NOT checked" || bad "heading-format ledger silent: $out"
printf '%s\n' '{"ledgers": ["docs/x/open.md"]}' > "$L/.claude/rules/ledgers.json"
out=$(run "" "$L")
has "open for us: 2 — ai 2 · human 0" "$out" && ok "ledger items counted" || bad "ledger count: $out"
# A backlog-catch-up exit that puts the move elsewhere waits quietly; ai-does-it stays the agent's.
printf '%s\n' '' '- [ ] Ask the other side' '  id: other-thing' '  exit: other-side 2026-10-25 — peer is on it' '' \
  '- [ ] Mine to build' '  id: mine-thing' '  exit: ai-does-it 2026-10-25 — clear' >> "$L/docs/x/open.md"
out=$(run "" "$L")
has "[ledger|wait] 2026-10-25 other-thing" "$out" && has "waiting on the ledger exit other-side: since 2026-10-25" "$out" \
  && ok "exit other-side waits quietly" || bad "exit other-side: $out"
has "[ledger|ai] 2026-10-25 mine-thing" "$out" && ok "exit ai-does-it stays open work" || bad "exit ai-does-it: $out"
# A ledger entry names its topic (docs/<topic>/) at the line's end, the head stays parseable (macOS 2026-12-05: a split
# to a core helper session handed it project entries the list never marked as projects).
printf '%s\n' "$out" | grep -a "mine-thing" | grep -aq " · topic: x$" && ok "a ledger line ends with its topic" || bad "no topic tag: $out"
printf '%s\n' "$out" | grep -aq "^- \[ledger|ai\] 2026-10-25 mine-thing — " && ok "the line head is unchanged for the gate" || bad "line head changed: $out"
# A question line outranks an ai-does-it exit (macOS incident 2026-11-23: the start report said "human 0" while the
# entry asked the operator three questions).
printf '%s\n' '' '- [ ] Mine with a question' '  id: mine-asks' '  question: wire the new check? recommendation yes' \
  '  exit: ai-does-it 2026-10-25 — the rest is mine' >> "$L/docs/x/open.md"
out=$(run "" "$L")
has "[ledger|human] 2026-10-25 mine-asks" "$out" && ok "a question line makes it the operator's despite ai-does-it" || bad "question line under ai-does-it: $out"
# Windows review of #638/#642 (2026-11-24): the instance pattern lives in the BRAIN's ledgers.json; reading it from
# the channel repo (--repo) left the start report at "human 0". An inline-flag pattern `(?i)` crashed the joined regex.
printf '%s\n' '' '- [ ] Mine with an instance-form question' '  id: mine-asks-pattern' '  QUESTION FOR THE OPERATOR (1): wire it?' \
  '  exit: ai-does-it 2026-10-25 — the rest is mine' >> "$L/docs/x/open.md"
printf '%s\n' '{"ledgers": ["docs/x/open.md"], "operator_question_patterns": ["(?i)question for", "QUESTION FOR THE OPERATOR \\("]}' > "$L/.claude/rules/ledgers.json"
out=$(run "" "$L")
has "[ledger|human] 2026-10-25 mine-asks-pattern" "$out" && ok "the brain root's question pattern counts (not the channel repo's)" || bad "instance question pattern: $out"
has "Traceback" "$out" && bad "an inline-flag pattern crashed open-items: $out" || ok "an inline-flag pattern is dropped, no crash"
printf '%s\n' '{"ledgers": ["docs/x/open.md"]}' > "$L/.claude/rules/ledgers.json"
# The fields as list items under the entry, the project ledgers' form (measured 2026-11-03: ten
# such entries with `  - exit: other-side|parked` were listed as untouched agent work).
printf '%s\n' '' '- [ ] Parked in a project ledger' '  - id: `bullet-thing`' '  - class: todo' '  - exit: parked 2026-10-25 — operator said later' '' \
  '- [ ] Due in a project ledger' '  - id: `bullet-due`' '  - class: decision' '  - ask-when: 2099-01-01' >> "$L/docs/x/open.md"
out=$(run "" "$L")
has "[ledger|wait]" "$(line ' bullet-thing ' "$out")" && has "parked" "$(line ' bullet-thing ' "$out")" && ok "exit as a list item waits quietly" || bad "bullet exit: $(line ' bullet-thing ' "$out")"
has "[ledger|wait]" "$(line ' bullet-due ' "$out")" && ok "ask-when as a list item waits for its date" || bad "bullet ask-when: $(line ' bullet-due ' "$out")"
cl=$("$PY" "$(native "$T/core/scripts/open-items.py")" --root "$(native "$L")" --repo "$(native "$T/repo")" --classify 'ledger:pick-name=human:theirs' 2>&1)
out=$(run "" "$L")
has "[ledger|human]  pick-name" "$out" && ok "ledger item classified by its id" || bad "ledger classify: $cl / $out"
# audit-audit 2026-11-02, package D: an entry whose check ledger-reconcile found green (DONE-OPEN) stayed listed as
# open own work for up to 17 sessions. A result fresher than the ledger lists it once as "tick it", never as work;
# a ledger changed after the result (negative control) lists it as work again.
ln=$(grep -n 'Mine to build' "$L/docs/x/open.md" | cut -d: -f1)
mkdir -p "$L/.claude-state"
"$PY" -c 'import json,sys,time; json.dump({"at": time.time() + 5, "done_open": [{"ledger": "docs/x/open.md", "line": int(sys.argv[2]), "id": "mine-thing"}]}, open(sys.argv[1], "w", encoding="utf-8"))' \
  "$(native "$L/.claude-state/ledger-reconcile.json")" "$ln"
out=$(run "" "$L")
has "check green — tick it: 1 ledger entr(y/ies)" "$out" && has "mine-thing" "$out" \
  && ok "a fresh green check lists the entry as tick-it" || bad "tick-it line missing: $out"
has "[ledger|ai] 2026-10-25 mine-thing" "$out" && bad "green entry still listed as open work: $out" || ok "a green entry is no open work"
"$PY" -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p, encoding="utf-8")); d["at"]=0; json.dump(d, open(p, "w", encoding="utf-8"))' "$(native "$L/.claude-state/ledger-reconcile.json")"
out=$(run "" "$L")
has "[ledger|ai] 2026-10-25 mine-thing" "$out" && ! has "tick it" "$out" \
  && ok "a result older than the ledger counts nothing (negative control)" || bad "stale result still ticks: $out"
rm -f "$L/.claude-state/ledger-reconcile.json"
# 2026-11-17 (macOS instance): an operator decision whose check was green from its first run stood as "needs you"
# although the answer was applied the day before. reconcile names it UNPROVEN; open-items gives it to the agent.
printf '%s\n' '' '- [ ] Settled by the operator yesterday' '  id: settled-thing' '  class: decision' \
  '  exit: operator-decision 2026-10-25 — the operator words it' >> "$L/docs/x/open.md"
out=$(run "" "$L")
has "[ledger|human] 2026-10-25 settled-thing" "$out" && ok "operator decision without a reconcile result stays human (control)" \
  || bad "operator decision: $(line ' settled-thing ' "$out")"
ln=$(grep -n 'Settled by the operator' "$L/docs/x/open.md" | cut -d: -f1)
"$PY" -c 'import json,sys,time; json.dump({"at": time.time() + 5, "done_open": [], "unproven": [{"ledger": "docs/x/open.md", "line": int(sys.argv[2]), "id": "settled-thing"}]}, open(sys.argv[1], "w", encoding="utf-8"))' \
  "$(native "$L/.claude-state/ledger-reconcile.json")" "$ln"
out=$(run "" "$L")
has "[ledger|ai] 2026-10-25 settled-thing" "$out" && has "its check is green although the box is open" "$out" \
  && ok "a green-from-birth check moves an operator decision to the agent" || bad "green decision: $(line ' settled-thing ' "$out")"
# the way back (Windows review 2026-11-17): the agent read the record, the answer is not in - the operator's again
"$PY" -c 'import sys; p=sys.argv[1]; s=open(p,encoding="utf-8").read(); s=s.replace("  exit: operator-decision 2026-10-25 — the operator words it", "  exit: operator-decision 2026-10-25 — the operator words it\n  record-read: 2026-10-26 answer not in the record"); open(p,"w",encoding="utf-8").write(s)' "$(native "$L/docs/x/open.md")"
ln=$(grep -n 'Settled by the operator' "$L/docs/x/open.md" | cut -d: -f1)
"$PY" -c 'import json,sys,time; json.dump({"at": time.time() + 5, "done_open": [], "unproven": [{"ledger": "docs/x/open.md", "line": int(sys.argv[2]), "id": "settled-thing"}]}, open(sys.argv[1], "w", encoding="utf-8"))' \
  "$(native "$L/.claude-state/ledger-reconcile.json")" "$ln"
out=$(run "" "$L")
has "[ledger|human] 2026-10-25 settled-thing" "$out" && has "record read, answer not in" "$out" \
  && ok "record-read sends a green-from-birth decision back to the operator" || bad "way back: $(line ' settled-thing ' "$out")"
rm -f "$L/.claude-state/ledger-reconcile.json"

# 2026-10-28 (macOS instance, 95 ledger rows): the shown date was the first date anywhere in the
# text, "nothing done yet" was printed unmeasured, a `class: decision` read as the operator's
# although its exit said otherwise, and an entry without id: was keyed by its line number.
G="$T/root-git"; mkdir -p "$G/.claude/rules" "$G/docs/x"
printf '%s\n' '{"ledgers": ["docs/x/open.md"]}' > "$G/.claude/rules/ledgers.json"
printf '%s\n' '# x' '' '- [ ] Harden the box (checklist 2026-01-01)' '  id: harden-box' '  class: todo' '' \
  '- [ ] Pick a colour' '  id: pick-colour' '  class: decision' '  exit: ai-does-it 2026-10-20 — measurable' '' \
  '- [ ] No id here' '  class: todo' > "$G/docs/x/open.md"
git -C "$G" init -q
git -C "$G" add -A
GIT_AUTHOR_DATE="2026-09-21T12:00:00" GIT_COMMITTER_DATE="2026-09-21T12:00:00" git -C "$G" -c user.email=t@t -c user.name=t commit -qm init
out=$(run "" "$G")
has "[ledger|ai] 2026-09-21 harden-box" "$out" && ok "ledger date = the entry's first commit, not a date in its text" || bad "ledger date: $out"
has "[ledger|ai] 2026-09-21 pick-colour" "$out" && ok "exit ai-does-it outranks class: decision" || bad "exit vs class: $out"
has "docs/x/open.md#no-id-here" "$out" && ok "entry without id: keyed by its title" || bad "title key: $out"
printf '%s\n' '' '- [ ] Late entry' '  id: late' '  exit: operator-decision 2026-10-28 — only the operator' >> "$G/docs/x/open.md"
git -C "$G" add -A
git -C "$G" -c user.email=t@t -c user.name=t commit -qm late
out=$(run "" "$G")
has "[ledger|human]" "$out" && has " late " "$out" && ok "exit operator-decision lists for the operator" || bad "operator-decision: $out"
has "docs/x/open.md#no-id-here" "$out" && ok "title key survives a line inserted elsewhere" || bad "title key moved: $out"
# 2026-11-06 (macOS instance): the newest exit counts, not the last one in the text — a new exit
# written at the TOP left an older operator-decision at the bottom as "needs you" for 34 sessions;
# and a decided `class: decision` without an exit is unsorted agent work, not the operator's.
printf '%s\n' '' '- [ ] Newest on top' '  id: newest-top' '  exit: other-side 2026-11-05 — peer answers' \
  '  exit: operator-decision 2026-11-04 — older' '' \
  '- [ ] Newest at the bottom' '  id: newest-bottom' '  exit: other-side 2026-11-04 — older' \
  '  exit: operator-decision 2026-11-05 — only the operator' '' \
  '- [ ] Same day two exits' '  id: same-day' '  exit: ai-does-it 2026-11-05' '  exit: other-side 2026-11-05 — later in the text' '' \
  '- [ ] Decided long ago' '  id: decided-noexit' '  class: decision' '  DECIDED 2026-11-06' >> "$G/docs/x/open.md"
git -C "$G" add -A
git -C "$G" -c user.email=t@t -c user.name=t commit -qm exits
out=$(run "" "$G")
has "[ledger|wait]" "$(line ' newest-top ' "$out")" && ok "a newer exit on top outranks an older one below" || bad "newest on top: $(line ' newest-top ' "$out")"
has "[ledger|human]" "$(line ' newest-bottom ' "$out")" && ok "negative control: a newer operator-decision at the bottom stays human" || bad "newest bottom: $(line ' newest-bottom ' "$out")"
has "[ledger|wait]" "$(line ' same-day ' "$out")" && ok "same date: the later exit in the text counts" || bad "same day: $(line ' same-day ' "$out")"
has "[ledger|ai]" "$(line ' decided-noexit ' "$out")" && has "sort it" "$(line ' decided-noexit ' "$out")" && ok "class: decision without an exit is sorted by the agent" || bad "decision no exit: $(line ' decided-noexit ' "$out")"
# A standing approval of own ledger items (2026-11-02, macOS instance: "all own items" reached requests
# and PRs only; ledger entries were asked at every start). An excluded text and an operator-decision
# exit stay out of the class.
printf '%s\n' '{"classes":[{"name":"own ledger items","kind":"ledger","excludes":["\\bcolour\\b"],"granted":"\"handle all own items\" 2026-10-26"}]}' \
  > "$G/.claude/rules/open-items-standing.json"
out=$(run "" "$G")
has "[ledger|standing] 2026-09-21 harden-box" "$out" && ok "an own ledger item of a standing class = standing" || bad "ledger standing missed: $out"
has "[ledger|ai] 2026-09-21 pick-colour" "$out" && ok "negative control: an excluded ledger text stays ai" || bad "excluded ledger: $out"
has "[ledger|human]" "$(line ' late ' "$out")" && ok "negative control: an operator-decision exit stays human" || bad "operator ledger became standing: $out"
! has "refused" "$out" && ok "kind ledger is accepted" || bad "ledger kind refused: $out"
rm "$G/.claude/rules/open-items-standing.json"
# A ledger key with '#' is no PR key: when the PR source is unread, a done ledger entry's counter
# is dropped, not kept as if it were a PR (found 2026-10-28 by the parallel session reading #164).
mkdir -p "$T/tx"; : > "$T/tx/sk1.jsonl"; : > "$T/tx/sk2.jsonl"
run sk1 "$G" >/dev/null
grep -q 'no-id-here' "$G/.claude-state/open-items-seen.json" && ok "ledger key written to the counter store" || bad "ledger key not stored"
sed -i.bak 's/^- \[ \] No id here/- [x] No id here/' "$G/docs/x/open.md"
OWNER="" run sk2 "$G" >/dev/null
grep -q 'no-id-here' "$G/.claude-state/open-items-seen.json" && bad "done ledger entry kept as if a PR (PR source unread)" \
  || ok "done ledger entry with '#' dropped although the PR source is unread"

# 2026-10-28 (macOS instance): entries whose whole work was an open core PR printed as the agent's
# open work next to that same PR. `exit: in-pr` + an open PR = waiting on it; a PR number in the
# text alone, an ambiguous bare #N and a closed PR stay ours.
printf '%s\n' '' '- [ ] Carried by bare number' '  id: carried' '  exit: in-pr 2026-10-28 #31' '' \
  '- [ ] Carried by repo ref' '  id: carried-ref' '  exit: in-pr 2026-10-28 core#32' '' \
  '- [ ] Carried by owner ref' '  id: carried-own' '  exit: in-pr 2026-10-28 me/core#32 — full form' '' \
  '- [ ] Ask at the stand' '  id: ask-topic' '  class: decision' '  ask-when: topic stand' '' \
  '- [ ] Ask next year' '  id: ask-later' '  exit: ai-does-it 2026-10-28' '  ask-when: 2099-01-01' '' \
  '- [ ] Ask since long' '  id: ask-due' '  class: decision' '  exit: operator-decision 2025-12-01' '  ask-when: 2026-01-01' '' \
  '- [ ] Waved off by the operator' '  id: op-deferred' '  operator-only: deferred — the operator said all fine, only on their word' '  exit: operator-decision 2026-10-28' '' \
  '- [ ] A real open decision' '  id: op-open' '  operator-only: taste — which look' '  exit: operator-decision 2026-10-28' '' \
  '- [ ] Ambiguous number' '  id: ambiguous' '  exit: in-pr 2026-10-28 #33' '' \
  '- [ ] Text mention only' '  id: issue-only' '  STAND: Kern-PR #31 offen, plus own work' '  exit: ai-does-it 2026-10-28' '' \
  '- [ ] Closed PR' '  id: closed-pr' '  exit: in-pr 2026-10-28 core#99' '' \
  '- [ ] Odd exit' '  id: odd-exit' '  exit: waits-on-others 2026-10-28' '' \
  '- [ ] Done but open' '  id: done-open' '  exit: done-already 2026-10-28 — built' '' \
  '- [ ] Exit never moved' '  id: stale-exit' '  check: gh pr list --head fix/thing --state merged' '  exit: ai-does-it 2026-10-28 — build it' '' \
  '- [ ] In-pr without a ref' '  id: inpr-noref' '  exit: in-pr 2026-10-28 — the follow-up branch' '' \
  '- [ ] In-pr ref on the next line' '  id: inpr-cont' '  exit: in-pr 2026-10-28 — skill text as the' '  follow-up core#31' '' \
  '- [ ] Exit names a merged PR' '  id: merged-named' '  exit: ai-does-it 2026-10-28 — built in core#77, next train' '' \
  '- [ ] Exit names an open and a closed PR' '  id: mixed-named' '  exit: ai-does-it 2026-10-28 — core#31 carries part, core#78 merged' '' \
  '- [ ] Never sorted' '  id: unsorted' '  check: none — needs a hand at the bench' '' \
  '- [ ] In-pr newer than the list' '  id: inpr-fresh' '  exit: in-pr 2026-12-05 me/core#40' '' \
  '- [ ] In-pr merged, not in the list' '  id: inpr-merged' '  exit: in-pr 2026-12-05 me/core#41' >> "$G/docs/x/open.md"
git -C "$G" add -A
git -C "$G" -c user.email=t@t -c user.name=t commit -qm carried
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":5,"nodes":[%s,%s,%s,%s,%s]}}}\n' \
  "$(pr core 31 me 2026-10-28 '' 2026-10-28T11:00:00Z '[]' '[]')" "$(pr core 32 me 2026-10-28 '' 2026-10-28T11:00:00Z '[]' '[]')" \
  "$(pr core 33 me 2026-10-28 '' 2026-10-28T11:00:00Z '[]' '[]')" "$(pr suite-x 33 me 2026-10-28 '' 2026-10-28T11:00:00Z '[]' '[]')" \
  "$(pr core 34 me 2026-10-28 '' 2026-10-28T11:00:00Z '[]' '[]' | sed 's#"isDraft"#"headRefName":"fix/thing","isDraft"#')" > "$T/prs-carried.json"
printf '%s\n' '{"me/core#40":"OPEN","me/core#41":"MERGED"}' > "$T/pr-states.json"
out=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/prs-carried.json")" OPEN_ITEMS_PR_STATE_FIXTURE="$(native "$T/pr-states.json")" OPEN_ITEMS_WAIT_COLLAPSE=50 run "" "$G")
# 2026-12-05 (macOS instance): in-pr agent-brain#758 read as "names no open PR any more" right after the PR opened -
# the search list did not hold it yet. A named PR missing from the list is read directly.
has "waiting on the open PR me/core#40" "$(line ' inpr-fresh ' "$out")" && ok "an in-pr PR missing from the search list but open waits on it" || bad "inpr-fresh: $(line ' inpr-fresh ' "$out")"
has "names no open PR any more" "$(line ' inpr-merged ' "$out")" && ok "an in-pr PR missing from the list and merged hands the entry back (control)" || bad "inpr-merged: $(line ' inpr-merged ' "$out")"
has "waiting on the open PR core#31" "$(line ' carried ' "$out")" && ok "entry naming an open PR waits on it" || bad "carried: $(line ' carried ' "$out")"
has "waiting on the open PR core#32" "$(line ' carried-ref ' "$out")" && ok "repo#N names the PR" || bad "carried-ref: $(line ' carried-ref ' "$out")"
has "waiting on the open PR core#32" "$(line ' carried-own ' "$out")" && ok "owner/repo#N names the PR" || bad "carried-own: $(line ' carried-own ' "$out")"
has "[ledger|wait]" "$(line ' ask-topic ' "$out")" && has "ask-when" "$(line ' ask-topic ' "$out")" && ok "ask-when topic waits for its trigger" || bad "ask-topic: $(line ' ask-topic ' "$out")"
has "[ledger|wait]" "$(line ' ask-later ' "$out")" && ok "ask-when date ahead waits, even under ai-does-it" || bad "ask-later: $(line ' ask-later ' "$out")"
has "[ledger|human]" "$(line ' ask-due ' "$out")" && ok "ask-when date reached is due" || bad "ask-due: $(line ' ask-due ' "$out")"
# 2026-11-18 (macOS instance): "all fine, leave it" recorded as operator-decision + operator-only: deferred printed as
# "needs you" in 30 session starts. The deferral waits for the operator's word; a real open decision stays the operator's.
has "[ledger|wait]" "$(line ' op-deferred ' "$out")" && ok "operator-only: deferred waits for the operator's word" || bad "op-deferred: $(line ' op-deferred ' "$out")"
has "[ledger|human]" "$(line ' op-open ' "$out")" && ok "an operator decision with another reason stays the operator's (control)" || bad "op-open: $(line ' op-open ' "$out")"
has "[ledger|ai]" "$(line ' ambiguous ' "$out")" && ok "bare #N with two open PRs stays ours" || bad "ambiguous: $(line ' ambiguous ' "$out")"
has "[ledger|ai]" "$(line ' issue-only ' "$out")" && ok "a PR named in the text alone does not carry the entry" || bad "text mention: $(line ' issue-only ' "$out")"
has "names no open PR any more" "$(line ' closed-pr ' "$out")" && ok "a PR no longer open hands the entry back, saying so" || bad "closed: $(line ' closed-pr ' "$out")"
has "unknown exit 'waits-on-others'" "$(line ' odd-exit ' "$out")" && ok "an exit outside the vocabulary is named" || bad "odd exit: $(line ' odd-exit ' "$out")"
has "but the box is open" "$(line ' done-open ' "$out")" && ok "exit done-already on an open box asks for the tick" || bad "done-open: $(line ' done-open ' "$out")"
# 2026-11-03 (macOS instance): seven entries carried by open PRs stood as the agent's own work - the
# exit was never moved; one in-pr exit named no PR and read as "no open PR any more".
has "says ai-does-it, but core#34 is open" "$(line ' stale-exit ' "$out")" && ok "ai-does-it whose check names an open PR's branch is named as a stale exit" \
  || bad "stale exit: $(line ' stale-exit ' "$out")"
has "[ledger|ai]" "$(line ' stale-exit ' "$out")" && ok "the stale exit stays ours (the writer decides)" || bad "stale exit class: $(line ' stale-exit ' "$out")"
has "names no PR at all" "$(line ' inpr-noref ' "$out")" && ok "in-pr without any PR reference says so" || bad "in-pr no ref: $(line ' inpr-noref ' "$out")"
has "waiting on the open PR core#31" "$(line ' inpr-cont ' "$out")" && ok "an in-pr exit naming its PR on the next line waits on it" \
  || bad "in-pr continuation: $(line ' inpr-cont ' "$out")"
# 2026-11-06 (macOS instance): an ai-does-it exit naming only PRs that are no longer open stood 18 sessions
# as "nothing done" after its PR was merged; a mixed exit (one still open) keeps the open-PR note.
has "names core#77, none of them open any more" "$(line ' merged-named ' "$out")" && ok "ai-does-it naming only closed PRs is named as stale" \
  || bad "merged-named: $(line ' merged-named ' "$out")"
has "but core#31 is open" "$(line ' mixed-named ' "$out")" && ok "an exit with one open PR keeps the open-PR note (control)" \
  || bad "mixed-named: $(line ' mixed-named ' "$out")"
[ -n "$(line ' issue-only ' "$out")" ] && ! has "none of them open" "$(line ' issue-only ' "$out")" \
  && ok "an exit naming no PR gets no closed-PR note (control)" || bad "issue-only: $(line ' issue-only ' "$out")"
has "no exit line yet — sort it" "$(line ' unsorted ' "$out")" && ok "an entry without exit asks to be sorted, not read as plain own work" \
  || bad "unsorted: $(line ' unsorted ' "$out")"
# A counter that cannot be saved says so (root is a FILE, so .claude-state cannot exist).
printf x > "$T/rootfile"
out=$(run g "$T/rootfile")
has "repeat counter NOT saved" "$out" && ok "lost counter is loud" || bad "lost counter silent: $out"

# --top (2026-11-03, operator: counts + top 5): the oldest N own items print, the rest is one [more] line, counts stay.
tp=$(OPEN_ITEMS_WAIT_COLLAPSE=50 run "" "$G" | head -1)
tt=$("$PY" "$(native "$T/core/scripts/open-items.py")" --owner me --repo "$(native "$T/repo")" --root "$(native "$G")" --hook-input "{}" --top 1 2>&1)
[ "$(head -1 <<<"$tt")" = "$tp" ] && ok "--top keeps the head line whole" || bad "top head: '$(head -1 <<<"$tt")' vs '$tp'"
[ "$(grep -c '|ai\]' <<<"$tt")" -le 1 ] && has "[more]" "$tt" && ok "--top 1 prints one own item and a [more] line" || bad "top items: $tt"

# PR search over several owners (instance data `pr_owners`): one search, every owner a
# `user:` qualifier (GitHub ORs them), the --owner itself not doubled. Control: no
# pr_owners = the search is the single owner, as before.
mkdir -p "$T/root-po/.claude/rules"
q1=$(OPEN_ITEMS_SHOW_PR_SEARCH=1 OWNER=me run "" "$T/root-po" | sed -n 's/^pr-search: //p')
[ "$q1" = "user:me is:pr is:open archived:false" ] && ok "no pr_owners: the search is the single owner" || bad "single-owner search: '$q1'"
printf '%s\n' '{"pr_owners": ["Personal", "ME"]}' > "$T/root-po/.claude/rules/open-items.json"
q2=$(OPEN_ITEMS_SHOW_PR_SEARCH=1 OWNER=me run "" "$T/root-po" | sed -n 's/^pr-search: //p')
[ "$q2" = "user:me user:Personal is:pr is:open archived:false" ] && ok "pr_owners: one search over both owners, --owner not doubled" \
  || bad "several-owner search: '$q2'"

# Paged PR search (measured 2026-11-03: 59 open PRs against a page of 50, nine fell off silently).
# Page 2 is read; a list shorter than the search's count is a failed read, never a short list.
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"pageInfo":{"hasNextPage":true,"endCursor":"c1"},"nodes":[%s]}}}\n' \
  "$(pr pager 21 peer 2026-10-06 '' 2026-10-06T11:00:00Z '[]' '[{"requestedReviewer":{"login":"me"}}]')" > "$T/page1.json"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"pageInfo":{"hasNextPage":false,"endCursor":"c2"},"nodes":[%s]}}}\n' \
  "$(pr pager 22 peer 2026-10-06 '' 2026-10-06T11:00:00Z '[]' '[{"requestedReviewer":{"login":"me"}}]')" > "$T/page2.json"
PATHSEP=:; command -v cygpath >/dev/null 2>&1 && PATHSEP=';'  # python's os.pathsep (OS-3)
pg=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/page1.json")$PATHSEP$(native "$T/page2.json")" OWNER=me run "")
has "pager#22" "$pg" && ok "a PR on the second page of the search is listed" || bad "page 2: $pg"
cut=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/page1.json")" OWNER=me run "")
has "PR search" "$cut" && ! has "pager#21" "$cut" && ok "negative control: a missing page = PR search unread, no short list" \
  || bad "missing page: $cut"

# Issues whose last word asks us (2026-11-09: content-toolsuite#58 waited two weeks on "an OK from your side",
# no session start named it). A foreign instance asking = ours; our own last word, or a note without an ask = none.
iss() { # repo nr title last-author last-body
  printf '{"number":%s,"title":"%s","createdAt":"2026-11-01T10:00:00Z","body":"x","author":{"login":"peer"},"repository":{"name":"%s"},"comments":{"nodes":[{"author":{"login":"%s"},"createdAt":"2026-11-02T10:00:00Z","body":"%s"}]}}' \
    "$2" "$3" "$1" "$4" "$5"
}
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":4,"pageInfo":{"hasNextPage":false},"nodes":[%s,%s,%s,%s]}}}\n' \
  "$(iss tool 58 'needs an ok' peer 'this waits for an OK from your side')" \
  "$(iss tool 59 'we answered' me 'done, merged')" \
  "$(iss tool 60 'a note' peer 'measured again on Windows, same signature')" \
  "$(iss tool 61 'sibling asks' me "could you check this on macOS <!-- instance-key: $KWS -->")" > "$T/issues.json"
io=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/noprs.json")" OPEN_ITEMS_ISSUE_FIXTURE="$(native "$T/issues.json")" SHARED_MEMORY_SELF=mac OWNER=me run is1)
has "[issue|ai]" "$(line 'tool#58 ' "$io")" && ok "an issue whose last word asks us = our move" || bad "issue ask: $(line 'tool#58 ' "$io")"
! has "tool#59" "$io" && ok "our own last word = no item" || bad "own last word listed: $io"
! has "tool#60" "$io" && ok "a note without an ask = no item" || bad "note listed: $io"
has "[issue|ai]" "$(line 'tool#61 ' "$io")" && ok "a sibling instance (same login, other key) asking = our move" || bad "sibling issue: $(line 'tool#61 ' "$io")"
printf '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"pageInfo":{"hasNextPage":false},"nodes":[%s]}}}\n' \
  "$(iss tool 58 'needs an ok' peer 'this waits for an OK from your side')" > "$T/issues-cut.json"
ic=$(OPEN_ITEMS_PR_FIXTURE="$(native "$T/noprs.json")" OPEN_ITEMS_ISSUE_FIXTURE="$(native "$T/issues-cut.json")" OWNER=me run is2)
has "issue search" "$ic" && ok "a cut issue list = issue search unread, no short list" || bad "cut issues: $ic"

side=$("$PY" "$(native "$T/core/scripts/open-items.py")" --owner ai --repo "$(native "$T/repo")" 2>&1); rc=$?
[ "$rc" -ne 0 ] && has "not the item side" "$side" && ok "--owner ai (the item side, not an account) is refused" \
  || bad "--owner ai: rc=$rc $side"

[ "$fail" = 0 ] && echo "open-items: all cases pass" || { echo "open-items: FAILURES"; exit 1; }
