#!/usr/bin/env bash
# covers: pr-ball session-bootup
# test-pr-ball.sh — the bootup line "PR waiting on you" must fire for a move that is really
# the viewer's and stay silent for everything else. Synthetic GraphQL JSON, fixed clock,
# no network.
#
# WHY (2026-09-15): a changes-requested review on a collaborator's core PR sat two days
# without a reply. Both sides' session starts named the open PRs and the new shared-memory
# commits — newness, not obligation — so each side believed it was waiting on the other.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BALL="$ROOT/scripts/pr-ball.py"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
[ -f "$BALL" ] || { bad "pr-ball.py not found"; exit 1; }
# Every case reads an empty throwaway shared memory, never this machine's real clone.
# OS-3: python is native, so the path it reads is handed over in native form.
SM="$(mktemp -d)"; trap 'rm -rf "$SM"' EXIT
export SHARED_MEMORY_REPO; SHARED_MEMORY_REPO="$(command -v cygpath >/dev/null 2>&1 && cygpath -m "$SM" || printf %s "$SM")"

NOW="2026-09-15T08:00:00Z"   # 40 h after 2026-09-13T16:00Z
run() { printf '%s' "$2" | "$PY" "$BALL" --now "$NOW"; }
expect_line() { # $1 label, $2 json, $3 substring that must appear
  out="$(run "$1" "$2")"
  case "$out" in *"$3"*) ok "$1" ;; *) bad "$1 — got: ${out:-<silence>}" ;; esac
}
expect_silent() { # $1 label, $2 json
  out="$(run "$1" "$2")"
  [ -z "$out" ] && ok "$1" || bad "$1 — expected silence, got: $out"
}
pr() { # $1 viewer, $2 one PR node
  printf '{"data":{"viewer":{"login":"%s"},"search":{"nodes":[%s]}}}' "$1" "$2"
}

# 1. the measured case, from the author's side: changes requested after the last commit
expect_line "author: changes requested after the last commit, 40 h" \
  "$(pr author '{"number":143,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"Author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "core#143 yours - changes requested, 40 h"

# 2. the author answered with a commit: the move went back, silence
expect_silent "author: a commit after the review hands the move back" \
  "$(pr author '{"number":143,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T17:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"

# 3. the reviewer's side: new commits after my last review
expect_line "reviewer: new commits after my review, 40 h" \
  "$(pr maint '{"number":143,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T16:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T10:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "core#143 review - new commits since your last look"

# 4. asked by @-mention in the body (the only channel before write access), case-insensitive
expect_line "reviewer: @-mentioned in the body, never looked" \
  "$(pr Reviewer '{"number":145,"isDraft":false,"body":"review/OK please @REVIEWER","repository":{"name":"core"},"author":{"login":"maint"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T16:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "core#145 review - asked, not looked at yet"

# 5. a comment by me after the last commit counts as a look
expect_silent "reviewer: my comment after the last commit is a look" \
  "$(pr reviewer '{"number":145,"isDraft":false,"body":"@reviewer","repository":{"name":"core"},"author":{"login":"maint"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T16:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"reviewer"},"createdAt":"2026-09-13T18:00:00Z"}]},"reviewRequests":{"nodes":[]}}')"

# 6. not involved at all: someone else's PR in a suite they lead — not my move
expect_silent "bystander: foreign PR without review, request or mention" \
  "$(pr maint '{"number":112,"isDraft":false,"body":"fix","repository":{"name":"suite"},"author":{"login":"lead"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-09T12:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"

# 7. a formal review request is an ask too, without any mention in the body
expect_line "reviewer: a formal review request fires without a mention" \
  "$(pr reviewer '{"number":7,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"maint"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T16:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[{"requestedReviewer":{"login":"reviewer"}}]}}')" \
  "core#7 review - asked"

# 8. under 24 h: a fresh move is NAMED (2026-09-22: a 4 h old "OK for merge" went unseen
#    behind the old 24 h floor), only without the stall marker
out="$(run fresh "$(pr author '{"number":9,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-15T05:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-15T06:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')")"
case "$out" in
  "PR waiting on you: core#9 yours - changes requested, 2 h") ok "fresh: a 2 h move is named, without !!" ;;
  *) bad "fresh: expected the move without !!, got: ${out:-<silence>}" ;;
esac

# 8b. the stall marker is there once a move is 24 h old
expect_line "stall: a 40 h move carries !!" \
  "$(pr author '{"number":143,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "!! PR waiting on you:"

# 13. the measured case 2026-09-22: my PR, a collaborator COMMENTS "OK for merge" after my
#     last commit (no formal review — the ruleset leaves them none) — the move is mine
expect_line "author: a comment by someone else after my last commit" \
  "$(pr author '{"number":150,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T20:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"peer"},"createdAt":"2026-09-15T04:00:00Z"}]},"reviewRequests":{"nodes":[]}}')" \
  "core#150 yours - reply since your last commit, 4 h"

# 14. I answered the comment: the move went back
expect_silent "author: my own comment after theirs hands the move back" \
  "$(pr author '{"number":150,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T20:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"peer"},"createdAt":"2026-09-15T04:00:00Z"},{"author":{"login":"author"},"createdAt":"2026-09-15T05:00:00Z"}]},"reviewRequests":{"nodes":[]}}')"

# 15. a comment older than my last commit is answered by that commit
expect_silent "author: a comment before my last commit is not a move" \
  "$(pr author '{"number":150,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-15T06:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"peer"},"createdAt":"2026-09-15T04:00:00Z"}]},"reviewRequests":{"nodes":[]}}')"

# 16. the measured case 2026-11-17: my core PR, 3 h open, nobody else said a word, no own
#     shared-memory text names it — the review was never asked for
noask() { # $1 number, $2 createdAt
  pr author '{"number":'"$1"',"isDraft":false,"createdAt":"'"$2"'","body":"","repository":{"name":"agent-brain"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"'"$2"'"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}'
}
expect_line "author: own core PR, no review asked anywhere" \
  "$(noask 564 2026-09-15T05:00:00Z)" "agent-brain#564 yours - no review asked, 3 h"
expect_silent "author: own core PR younger than an hour is still in its turn" \
  "$(noask 564 2026-09-15T07:30:00Z)"
expect_silent "author: own PR outside the review repos needs no request" \
  "$(pr author '{"number":5,"isDraft":false,"createdAt":"2026-09-15T05:00:00Z","body":"","repository":{"name":"own-suite"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-15T05:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"
# 17. an own request naming a range "561-568" asks for every PR inside it
mkdir -p "$SM/.git" "$SM/core"
printf -- '---\nname: r\nmetadata:\n  von: dev-a\n---\ncore 561-568: content review\n' > "$SM/core/request-r.md"
out="$(printf '%s' "$(noask 564 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-a "$PY" "$BALL" --now "$NOW")"
[ -z "$out" ] && ok "author: an own request naming 561-568 covers 564" || bad "range request: expected silence, got: $out"
out="$(printf '%s' "$(noask 570 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-a "$PY" "$BALL" --now "$NOW")"
case "$out" in *"agent-brain#570 yours - no review asked"*) ok "author: a number outside the range stays unasked" ;; *) bad "outside range: got: ${out:-<silence>}" ;; esac
out="$(printf '%s' "$(noask 564 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-b "$PY" "$BALL" --now "$NOW")"
case "$out" in *"agent-brain#564 yours - no review asked"*) ok "author: another device's request is not ours" ;; *) bad "foreign request: got: ${out:-<silence>}" ;; esac
# 17b. Windows review 2026-11-17: a bare number is no PR mention — a count, a digit group, an address range, and any
#      number in another topic's folder. Measured there: 4 of the next 30 core PRs silenced by such numbers.
mkdir -p "$SM/grandma3"
printf -- '---\nname: n\nmetadata:\n  von: dev-a\n---\n580 real prompts, 158 598 bytes, OSC 600-610\n' > "$SM/core/note-counts.md"
printf -- '---\nname: g\nmetadata:\n  von: dev-a\n---\nsee #575 and core 576\n' > "$SM/grandma3/note-g.md"
for n in 580 598 605 575 576; do
  out="$(printf '%s' "$(noask $n 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-a "$PY" "$BALL" --now "$NOW")"
  case "$out" in *"agent-brain#$n yours - no review asked"*) ok "a bare or foreign-topic $n is no request" ;; *) bad "number $n silenced the line: ${out:-<silence>}" ;; esac
done
printf -- '---\nname: f\nmetadata:\n  von: dev-a\n---\nbody without numbers\n' > "$SM/core/request-core-590-thing-2026-09-14.md"
out="$(printf '%s' "$(noask 590 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-a "$PY" "$BALL" --now "$NOW")"
[ -z "$out" ] && ok "the file name core-590 names the PR" || bad "file-name request: got: $out"
# design review 2026-12-03: a mention in an own NOTE or reply is no review request
printf -- '---\nname: n\nmetadata:\n  von: dev-a\n---\nstate of the strand: #592 and #593 are open\n' > "$SM/core/note-strand-2026-09-14.md"
printf -- '---\nname: y\nmetadata:\n  von: dev-a\n---\nanswered, see #594\n' > "$SM/core/reply-x-2026-09-14.md"
for n in 592 594; do
  out="$(printf '%s' "$(noask $n 2026-09-15T05:00:00Z)" | SHARED_MEMORY_SELF=dev-a "$PY" "$BALL" --now "$NOW")"
  case "$out" in *"agent-brain#$n yours - no review asked"*) ok "an own note or reply naming #$n is no review request" ;; *) bad "note/reply silenced $n: ${out:-<silence>}" ;; esac
done
rm -rf "$SM/grandma3"
rm -rf "$SM/.git" "$SM/core"

# 16. a bot comment is nobody's move
expect_silent "author: a bot comment is not a reply" \
  "$(pr author '{"number":150,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T20:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"github-actions"},"createdAt":"2026-09-15T04:00:00Z"}]},"reviewRequests":{"nodes":[]}}')"

# 17. an APPROVED review after my last commit is a move too (merge is next)
expect_line "author: an approval after my last commit" \
  "$(pr author '{"number":151,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T20:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"peer"},"state":"APPROVED","submittedAt":"2026-09-15T02:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "core#151 yours - reply since your last commit, 6 h"

# 18-22. ONE login, several instances (measured 2026-10-11: the operator's other machine
#     opened a test fix under the same account and waited for a second OK that this line
#     never showed — it read the PR as our own). Each text carries the poster's instance key.
KMAC="$(PYTHONPATH="$ROOT/scripts" "$PY" -c 'import instance_key as k; print(k.key_for("mac"))')"
KWS="$(PYTHONPATH="$ROOT/scripts" "$PY" -c 'import instance_key as k; print(k.key_for("ws"))')"
krun() { printf '%s' "$2" | SHARED_MEMORY_SELF=mac "$PY" "$BALL" --now "$NOW"; }
kexpect_line() { out="$(krun "$1" "$2")"; case "$out" in *"$3"*) ok "$1" ;; *) bad "$1 — got: ${out:-<silence>}" ;; esac; }
kexpect_silent() { out="$(krun "$1" "$2")"; [ -z "$out" ] && ok "$1" || bad "$1 — expected silence, got: $out"; }

kexpect_line "sibling: a PR by the other instance under our login is our review" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "suite#117 review - asked, not looked at yet"

kexpect_silent "self: a PR carrying our own key stays ours (no reply yet)" \
  "$(pr acct '{"number":115,"isDraft":false,"body":"fix <!-- instance-key: '"$KMAC"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"

kexpect_line "sibling reply: an OK from the other instance under our login is a move on our PR" \
  "$(pr acct '{"number":115,"isDraft":false,"body":"<!-- instance-key: '"$KMAC"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-15T04:00:00Z","body":"Windows: OK <!-- instance-key: '"$KWS"' -->"}]},"reviewRequests":{"nodes":[]}}')" \
  "suite#115 yours - reply since your last commit"

kexpect_line "sibling review: our comment on the other instance's PR is a look, a newer commit asks again" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"<!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-15T06:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-15T04:00:00Z","body":"looked <!-- instance-key: '"$KMAC"' -->"}]},"reviewRequests":{"nodes":[]}}')" \
  "suite#117 review - new commits since your last look"

# Negative control: without SHARED_MEMORY_SELF the old login-only rule holds — the sibling
# PR reads as our own and stays silent. This is exactly the blindness the key removes.
out="$(printf '%s' "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" | env -u SHARED_MEMORY_SELF "$PY" "$BALL" --now "$NOW")"
[ -z "$out" ] && ok "no own key: login-only rule unchanged (sibling PR silent)" || bad "no own key: expected the old silence, got: $out"

# 23-25. A sibling of OUR OS looked at the head: that look is ours (measured 2026-10-22 on the
#     operator's second macOS instance, which listed all 13 PRs of the first one as "asked, not
#     looked at yet" though that machine had reviewed them). parties.json names the OS per device;
#     a sibling of ANOTHER OS does not settle it — the check a PR asks for is per OS.
KMINI="$(PYTHONPATH="$ROOT/scripts" "$PY" -c 'import instance_key as k; print(k.key_for("mini"))')"
printf '%s\n' '{"people":{"op":{"github":"acct","devices":{"mac":{"os":"macos"},"mini":{"os":"macos"},"ws":{"os":"windows"}}}}}' > "$SM/parties.json"
kexpect_silent "sibling of our OS commented at the head: looked at for us" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-14T10:00:00Z","body":"macOS: OK at head <!-- instance-key: '"$KMINI"' -->"}]},"reviewRequests":{"nodes":[]}}')"
kexpect_line "sibling of ANOTHER OS commented: still our look to take" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-14T10:00:00Z","body":"Windows: OK <!-- instance-key: '"$KWS"' -->"}]},"reviewRequests":{"nodes":[]}}')" \
  "suite#117 review - asked, not looked at yet"
kexpect_line "sibling of our OS looked, then a newer commit: asked again" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T12:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-14T10:00:00Z","body":"macOS: OK <!-- instance-key: '"$KMINI"' -->"}]},"reviewRequests":{"nodes":[]}}')" \
  "suite#117 review - new commits since your last look"
rm -f "$SM/parties.json"
# Negative control: no parties.json — the same sibling comment settles nothing (old reading).
kexpect_line "no parties.json: a sibling comment is no look of ours" \
  "$(pr acct '{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[{"author":{"login":"acct"},"createdAt":"2026-09-14T10:00:00Z","body":"macOS: OK <!-- instance-key: '"$KMINI"' -->"}]},"reviewRequests":{"nodes":[]}}')" \
  "suite#117 review - asked, not looked at yet"

# The check was answered in the shared memory, not on the PR (measured 2026-10-11: the
# bootup said "agent-brain#279 review - asked, not looked at yet" after the Windows check of
# that head had been answered there). Our text naming THIS head is the look; an older head
# or someone else's text naming it is not.
mkdir -p "$SM/.git" "$SM/core"
SIB='{"number":117,"isDraft":false,"body":"fix <!-- instance-key: '"$KWS"' -->","repository":{"name":"suite"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"oid":"abcdef1234567890abcdef1234567890abcdef12","committedDate":"2026-09-14T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}'
printf '%s\n' '---' 'name: a' 'metadata:' '  von: mac' '---' 'Checked at head `abcdef1`: OK.' > "$SM/core/antwort.md"
kexpect_silent "shared-memory answer at this head: the sibling PR is looked at" "$(pr acct "$SIB")"
printf '%s\n' '---' 'name: a' 'metadata:' '  von: ws' '---' 'please check `abcdef1`' > "$SM/core/antwort.md"
kexpect_line "negative control: a foreign text naming the head is no look of ours" "$(pr acct "$SIB")" \
  "suite#117 review - asked, not looked at yet"
rm -rf "$SM/core" "$SM/.git"

# 26-27. The PR body's wait mark (measured 2026-11-08, marketplace #90: open-items listed it as
#     waiting, this line said "!! review - asked, not looked at yet, 133 h"). Before the date
#     silence; on the date it is a move again.
kexpect_silent "waiting-until in the future: the sibling PR waits on its condition" \
  "$(pr acct '{"number":90,"isDraft":false,"body":"drop\n\nwaiting-until: 2026-09-20: merge once every device runs v2 <!-- instance-key: '"$KWS"' -->","repository":{"name":"market"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"
kexpect_line "negative control: waiting-until reached, the move is named again" \
  "$(pr acct '{"number":90,"isDraft":false,"body":"drop\n\nwaiting-until: 2026-09-15: merge once every device runs v2 <!-- instance-key: '"$KWS"' -->","repository":{"name":"market"},"author":{"login":"acct"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T08:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')" \
  "market#90 review - asked, not looked at yet"

# 9. drafts never count
expect_silent "draft: never a move" \
  "$(pr author '{"number":10,"isDraft":true,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"

# 10. offline / gh error: no JSON on stdin is said, exit 0 (was silence until 2026-12-03 - silence read as "nothing waits")
out="$(printf '' | "$PY" "$BALL" --now "$NOW")"; rc=$?
case "$out" in *"NOT checked"*) [ "$rc" -eq 0 ] && ok "no input: a NOT-checked line and exit 0" || bad "no input: rc=$rc";; *) bad "no input: rc=$rc out=$out";; esac

# 12. the line is pure ASCII, separator included. Measured 2026-09-15 on the Windows
#     runner: Python prints through the console code page there, and an em dash in the
#     line arrived as a replacement character — on a collaborator's Windows bootup too,
#     not only in this fixture. Two moves, so the separator is in the output.
out="$(run two "$(pr author '{"number":1,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}},{"number":2,"isDraft":false,"body":"@author","repository":{"name":"core"},"author":{"login":"maint"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T16:00:00Z"}}]},"reviews":{"nodes":[]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')")"
if [ -n "$out" ] && LC_ALL=C awk '/[^\t -~]/ { bad = 1 } END { exit bad }' <<EOF
$out
EOF
then ok "two moves in one line, all ASCII: $out"
else bad "line empty or not pure ASCII (breaks on a Windows code page): ${out:-<silence>}"
fi

# 11. the bootup actually calls it (a carrier without a trigger is no carrier)
# A cut search is said (2026-11-03: 59 open PRs, page of 40); a whole one stays silent.
expect_line "search cut: fewer nodes than issueCount is named" \
  '{"data":{"viewer":{"login":"me"},"search":{"issueCount":3,"nodes":[]}}}' "PR search cut: 0 of 3"
expect_silent "negative control: issueCount equal to the nodes read is silent" \
  '{"data":{"viewer":{"login":"me"},"search":{"issueCount":0,"nodes":[]}}}'
grep -q 'issueCount pageInfo' "$ROOT/helpers/session-bootup.sh" && ok "the bootup query asks the search's count" \
  || bad "the bootup query asks no issueCount - a cut would stay silent"
# Every page (2026-12-06: one page of 100 read 100 of 109): the bootup pages, the reader joins the pages it gets
grep -q 'gh api graphql --paginate' "$ROOT/helpers/session-bootup.sh" && grep -q 'after: \$endCursor' "$ROOT/helpers/session-bootup.sh" \
  && ok "the bootup query follows every page" || bad "the bootup query reads one page only"
expect_silent "two pages joined: 2 of 2 read, no cut and no NOT-checked line" \
  '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"nodes":[{"number":1}]}}}
{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"nodes":[{"number":2}]}}}'
expect_line "one page of two still names the cut (control)" \
  '{"data":{"viewer":{"login":"me"},"search":{"issueCount":2,"nodes":[{"number":1}]}}}' "PR search cut: 1 of 2"
# Class guard (2026-11-03, four sites): an open-PR list read without a limit stops at gh's default
# of 30. Every `gh pr list` in helpers/ and scripts/ names its --limit.
unlimited="$(grep -rnE 'gh pr list' "$ROOT/helpers" "$ROOT/scripts" --include='*.sh' --include='*.py' --include='*.cjs' \
  | grep -av -- '--limit' | grep -avE '^[^:]+:[0-9]+:\s*(#|//|/?\*)|test-|pr-list\b|\| \.\.\.' || true)"
# A comment line is no call in any of the three languages (2026-12-01, a macOS instance: a `//` line in
# helpers/content-review-gate.cjs naming "an earlier `gh pr list`" turned CI red; only `#` comments were skipped).
cmt="$(printf '%s\n' 'x.cjs:1:  // a body, an earlier `gh pr list`; review' 'x.cjs:2:   * gh pr list here is prose' \
  'x.sh:3:  gh pr list --json number' | grep -avE '^[^:]+:[0-9]+:\s*(#|//|/?\*)' || true)"  # CHECK-OK: grep -v exits 1 when it filters all; the verdict compares the exact text below
[ "$cmt" = 'x.sh:3:  gh pr list --json number' ] && ok "a // or /* */ comment naming gh pr list is no call; a real call still counts" \
  || bad "comment filter of the --limit guard: '$cmt'"
[ -z "$unlimited" ] && ok "every gh pr list names its --limit" || bad "gh pr list without --limit (default 30 cuts silently): $unlimited"
# Ready to merge (2026-11-13, a suite PR with macOS and Windows OK at one head stood unnamed for 19 days):
# another login's PR, our look after its last commit, both OS OKs at the head, CLEAN = a move.
# Negative controls: only one OS at the head; BLOCKED. The reader is helpers/os-review.cjs (node).
if command -v node >/dev/null 2>&1; then
  ready() { # $1 Windows sha, $2 mergeable
    pr maint "{\"number\":204,\"isDraft\":false,\"mergeStateStatus\":\"$2\",\"body\":\"\",\"repository\":{\"name\":\"suite\"},\"author\":{\"login\":\"lead\"},\"commits\":{\"nodes\":[{\"commit\":{\"oid\":\"abc1234def\",\"committedDate\":\"2026-09-13T16:00:00Z\"}}]},\"reviews\":{\"nodes\":[]},\"comments\":{\"nodes\":[{\"author\":{\"login\":\"maint\"},\"createdAt\":\"2026-09-13T18:00:00Z\",\"body\":\"<!-- instance-key: 1111aaaa22 -->\\n**macOS OK at head \`abc1234\`**\"},{\"author\":{\"login\":\"maint\"},\"createdAt\":\"2026-09-14T18:00:00Z\",\"body\":\"<!-- instance-key: 3333bbbb44 -->\\nWindows OK at head $1.\"}]},\"reviewRequests\":{\"nodes\":[]}}"
  }
  expect_line "merge-ready: both OS OK at the head, CLEAN = a merge move" "$(ready abc1234 CLEAN)" \
    "suite#204 merge - macOS and Windows OK at the head, merge state CLEAN"
  expect_silent "negative control: Windows OK at an older head stays silent" "$(ready 0000000 CLEAN)"
  expect_silent "negative control: BLOCKED stays silent" "$(ready abc1234 BLOCKED)"
else
  echo "  SKIP merge-ready cases: no node on this machine (the reader is os-review.cjs)"
fi
# design review 2026-12-03: a failed gh answer and a cut list are said, never silence
expect_line "an empty gh answer (offline, 5xx) is NOT checked, never silence" "" "PR moves NOT checked"
expect_line "a GraphQL error answer is NOT checked" '{"errors":[{"message":"HTTP 502"}]}' "NOT checked: HTTP 502"
expect_silent "negative control: a readable empty search stays silent" '{"data":{"viewer":{"login":"me"},"search":{"issueCount":0,"nodes":[]}}}'
node1() { printf '{"number":%s,"isDraft":false,"body":"","repository":{"name":"core"},"author":{"login":"Author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}' "$1"; }
many="$(node1 1),$(node1 2),$(node1 3),$(node1 4),$(node1 5),$(node1 6),$(node1 7),$(node1 8)"
expect_line "eight moves, six printed: the line says how many it cut" "$(pr author "$many")" "(6 of 8"
out="$(run x "$(pr author "$(node1 1)")")"; case "$out" in *" of "*) bad "one move got a cut count: $out";; *) ok "negative control: an uncut list carries no count";; esac
# Device-parked repo (open-items.json devices.<SHARED_MEMORY_SELF>.parked): that machine stays silent about it,
# another machine still names it (2026-12-11: a content machine's start named a lighting-desk suite PR).
DEV="$SM/device-brain"; mkdir -p "$DEV/.claude/rules"   # inside the suite's one temp dir (OS-3 counts mktemp sites)
printf '%s\n' '{"devices":{"content-box":{"parked":["^desk-suite#"]}}}' > "$DEV/.claude/rules/open-items.json"
DEVN="$(command -v cygpath >/dev/null 2>&1 && cygpath -m "$DEV" || printf %s "$DEV")"
DESKPR="$(pr author '{"number":7,"isDraft":false,"body":"","repository":{"name":"desk-suite"},"author":{"login":"Author"},"commits":{"nodes":[{"commit":{"committedDate":"2026-09-13T15:00:00Z"}}]},"reviews":{"nodes":[{"author":{"login":"maint"},"state":"CHANGES_REQUESTED","submittedAt":"2026-09-13T16:00:00Z"}]},"comments":{"nodes":[]},"reviewRequests":{"nodes":[]}}')"
out="$(printf '%s' "$DESKPR" | CLAUDE_PROJECT_DIR="$DEVN" SHARED_MEMORY_SELF=content-box "$PY" "$BALL" --now "$NOW")"
[ -z "$out" ] && ok "device-parked repo: silent on that machine" || bad "device park: got $out"
out="$(printf '%s' "$DESKPR" | CLAUDE_PROJECT_DIR="$DEVN" SHARED_MEMORY_SELF=desk-box "$PY" "$BALL" --now "$NOW")"
case "$out" in *"desk-suite#7"*) ok "negative control: another machine still names it" ;; *) bad "device park leaked: ${out:-<silence>}" ;; esac
rm -rf "$DEV"   # the shared-memory cases above read $SM; leave it as they expect it

if grep -q 'scripts/pr-ball.py' "$ROOT/helpers/session-bootup.sh"; then
  ok "session-bootup.sh calls pr-ball.py"
else
  bad "session-bootup.sh does not call pr-ball.py — the line would never appear"
fi

[ "$fail" -eq 0 ] && echo "test-pr-ball: all checks passed"
exit "$fail"
