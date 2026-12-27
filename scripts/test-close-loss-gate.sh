#!/usr/bin/env bash
# covers: close-loss-gate
# Fixtures for helpers/close-loss-gate.cjs - both directions. The must-block cases are the incident
# (2026-10-26, Windows instance): a release in the first sentence, a command only the operator could
# run further down, pointing into the session scratchpad; plus unpushed commits under a release.
# Usage: bash scripts/test-close-loss-gate.sh   (exit 0 = pass)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
gate="$here/../helpers/close-loss-gate.cjs"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
. "$here/git-sandbox.sh"   # the host's git hooks must not decide the fixture's pushes (2026-11-06)
fail=0
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }   # OS-3
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
turn() { # turn <file> <reply text>
  { printf '{"type":"user","message":{"role":"user","content":"close the session"}}\n'
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "$2")"; } > "$1"
}
run() { printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$1")" "$(native "$2")" | CLAUDE_PROJECT_DIR="${PD:+$(native "$PD")}" SHARED_MEMORY_REPO="${SM:-$T/none}" HOME="$T/home" USERPROFILE="$T/home" node "$(native "$gate")"; }
expect() { # expect <label> block|allow <output>
  case "$3" in
    *'"decision":"block"'*) [ "$2" = block ] && echo "  OK  $1" || { echo "  FAIL $1 (blocked: ${3:0:160})"; fail=1; } ;;
    *) [ "$2" = allow ] && echo "  OK  $1" || { echo "  FAIL $1 (did not block)"; fail=1; } ;;
  esac
}

# a repo with an upstream: clean, then one local commit not pushed
git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/repo" 2>/dev/null
git -C "$T/repo" -c user.email=t@example.org -c user.name=t commit -q --allow-empty -m base
git -C "$T/repo" push -q origin HEAD 2>/dev/null
git -C "$T/repo" branch -q --set-upstream-to=origin/"$(git -C "$T/repo" branch --show-current)" 2>/dev/null
C="$T/repo"

turn "$T/1.jsonl" "Everything persisted - you can shut down."
expect "clean release, nothing open" allow "$(run "$T/1.jsonl" "$C")"
turn "$T/1n.jsonl" "Everything persisted, no hand step is open - you can shut down."
expect "a negated hand step names none" allow "$(run "$T/1n.jsonl" "$C")"
turn "$T/1h.jsonl" "Persisted - you can shut down. One hand step: plug the router back in."
expect "an affirmative hand step still blocks (control)" block "$(run "$T/1h.jsonl" "$C")"
# 2026-11-24 (macOS instance, held twice): the negation stands earlier in the clause, not in the two words before
turn "$T/1c.jsonl" "Nothing waits for a hand step of yours - you can shut down."
expect "a negation earlier in the clause names no hand step" allow "$(run "$T/1c.jsonl" "$C")"
turn "$T/1d.jsonl" "No reboot was needed, one hand step remains: plug the router back in - you can shut down."
expect "a negation in an earlier clause does not cover the hand step (control)" block "$(run "$T/1d.jsonl" "$C")"
# 2026-12-06 (macOS instance, merge-train review): a negation in the clause that does not govern the hand word's
# noun phrase must not cancel it - both were caught on the two-word window and passed on the whole-clause window
turn "$T/1e.jsonl" "Not done yet and a hand step is open - you can shut down."
expect "a negation of another verb in the clause does not cancel the hand step" block "$(run "$T/1e.jsonl" "$C")"
turn "$T/1f.jsonl" "I could not finish it so a hand step of yours is needed - you can shut down."
expect "a negation before an unrelated phrase does not cancel the hand step" block "$(run "$T/1f.jsonl" "$C")"
turn "$T/1g.jsonl" "Everything persisted, without any open hand step - you can shut down."
expect "a negation governing the hand word's noun phrase names none" allow "$(run "$T/1g.jsonl" "$C")"

turn "$T/2.jsonl" "Persisted - you can shut down.
- notes written
- run this yourself:
! gh auth refresh -s workflow"
expect "the incident: release first, a ! command for the operator below" block "$(run "$T/2.jsonl" "$C")"

turn "$T/3.jsonl" "Done - you can shut down. The patch is at /private/tmp/claude-501/x/abc/scratchpad/fix.patch"
expect "release with a file inside the session scratchpad" block "$(run "$T/3.jsonl" "$C")"

git -C "$C" -c user.email=t@example.org -c user.name=t commit -q --allow-empty -m local
turn "$T/4.jsonl" "All done, you can shut down now."
expect "release with an unpushed commit" block "$(run "$T/4.jsonl" "$C")"

turn "$T/5.jsonl" "Working on it; the commit goes up after the CI run."
expect "no release, unpushed commit (control)" allow "$(run "$T/5.jsonl" "$C")"

mkdir -p "$C/.claude/rules"
printf '%s\n' '{"release_patterns":["\\bdu kannst runterfahren\\b"],"hand_patterns":["\\bhandgriff\\b"]}' > "$C/.claude/rules/close-loss.json"
git -C "$C" push -q origin HEAD 2>/dev/null
turn "$T/6.jsonl" "Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router."
expect "instance release and hand-step words (operator's language as data)" block "$(run "$T/6.jsonl" "$C")"
turn "$T/7.jsonl" "Gespeichert, du kannst runterfahren."
expect "instance release, nothing open (control)" allow "$(run "$T/7.jsonl" "$C")"
# A negated hand word names no hand step, in an instance pattern too (2026-11-06, Windows instance: a negated German
# hand word held a clean release twice). The guard is the gate's; the instance names its language's negation words
# (a stand-in word here, the fixture's language is data).
turn "$T/7n.jsonl" "Gespeichert, nope Handgriff, du kannst runterfahren."
expect "negated instance hand word without negation_words still blocks (the data is needed)" block "$(run "$T/7n.jsonl" "$C")"
printf '%s\n' '{"release_patterns":["\\bdu kannst runterfahren\\b"],"hand_patterns":["\\bhandgriff\\b"],"negation_words":["nope"]}' > "$C/.claude/rules/close-loss.json"
expect "negated instance hand word with negation_words passes" allow "$(run "$T/7n.jsonl" "$C")"
expect "an un-negated instance hand word still blocks (control)" block "$(run "$T/6.jsonl" "$C")"
# The words between a governing negation and the hand word are language data too (stand-in words here)
turn "$T/7b.jsonl" "Gespeichert. Nope zorp blif ein Handgriff von dir, du kannst runterfahren."
expect "instance negation far from the hand word without bridge words still blocks" block "$(run "$T/7b.jsonl" "$C")"
printf '%s\n' '{"release_patterns":["\\bdu kannst runterfahren\\b"],"hand_patterns":["\\bhandgriff\\b"],"negation_words":["nope"],"negation_bridge_words":["zorp","blif","ein"]}' > "$C/.claude/rules/close-loss.json"
expect "instance negation with negation_bridge_words passes" allow "$(run "$T/7b.jsonl" "$C")"
expect "an un-negated instance hand word still blocks with bridge words (control)" block "$(run "$T/6.jsonl" "$C")"

# A corrected close report replaces the one before it (2026-10-28, macOS instance: the first report released and named a
# hand step, the corrected one did not, and the check read the first one on every stop - a loop until the operator wrote).
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
{ printf '{"type":"user","message":{"role":"user","content":"close the session"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router.")"
  printf '{"type":"user","message":{"role":"user","content":"Stop hook feedback:\\nCLOSE-LOSS"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "Gespeichert, du kannst runterfahren.")"; } > "$T/9.jsonl"
expect "corrected close report: only the last reply counts" allow "$(run "$T/9.jsonl" "$C")"
{ printf '{"type":"user","message":{"role":"user","content":"close the session"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "Gespeichert, du kannst runterfahren.")"
  printf '{"type":"user","message":{"role":"user","content":"Stop hook feedback:\\nX"}}\n'
  printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$(js "Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router.")"; } > "$T/10.jsonl"
expect "the hand step in the LAST reply still blocks (control)" block "$(run "$T/10.jsonl" "$C")"

# The reply classifier's record of THIS reply decides the hand step (wortmuster plan item 8, 2026-12-14); without one the
# words decide (every case above ran without a log). A record is matched by session (transcript name) and reply tail.
RC="$T/rc.jsonl"
sha() { node -e 'process.stdout.write(require("crypto").createHash("sha1").update(process.argv[1].replace(/\s+/g, " ").trim()).digest("hex"))' "$1"; }
rec() { # rec <session> <reply text> <hand_step true|false|null-model>
  if [ "$3" = null ]; then m=null; else m="{\"hand_step\":$3}"; fi
  printf '{"at":"%s","mode":"hook","session":"%s","model":%s,"text":%s,"sha1":"%s"}\n' "${AT:-$(node -p 'new Date(Date.now()+900).toISOString()')}" "$1" "$m" "$(js "$2")" "$(sha "$2")" >> "$RC"
}
runc() { REPLY_CLASSIFIER_LOG="$(native "$RC")" CLOSE_LOSS_WAIT_MS="${W:-300}" run "$@"; }
t="Gespeichert, du kannst runterfahren. Steck bitte den Router wieder ein."
turn "$T/c1.jsonl" "$t"; rec c1 "$t" true
expect "classifier hand_step true holds a reply the words miss" block "$(runc "$T/c1.jsonl" "$C")"
t="Gespeichert, kein Handgriff noetig, du kannst runterfahren."
turn "$T/c2.jsonl" "$t"
expect "the words hold the negated hand word without a record (control)" block "$(runc "$T/c2.jsonl" "$C")"
rec c2 "$t" false
expect "classifier hand_step false passes a negated hand word" allow "$(runc "$T/c2.jsonl" "$C")"
t="Gespeichert, die Handgriff-Themen stehen im Ledger, du kannst runterfahren."
turn "$T/c3.jsonl" "$t"; rec c3 "$t" false
expect "classifier hand_step false passes a hand-word compound" allow "$(runc "$T/c3.jsonl" "$C")"
t="Gespeichert, du kannst runterfahren.
! gh auth refresh -s workflow"
turn "$T/c4.jsonl" "$t"; rec c4 "$t" false
expect "a ! command line holds whatever the classifier says" block "$(runc "$T/c4.jsonl" "$C")"
t="Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router."
turn "$T/c5.jsonl" "$t"; rec c5 "Gespeichert, du kannst runterfahren." false
expect "a record of another (older) reply does not decide - the words hold" block "$(runc "$T/c5.jsonl" "$C")"
t="Gespeichert, kein Handgriff noetig, du kannst runterfahren."
turn "$T/c51.jsonl" "$t"; AT=2026-01-01T00:00:00Z rec c51 "$t" false
expect "an old record with the same tail does not decide - the words hold" block "$(runc "$T/c51.jsonl" "$C")"
t="Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router."
rec c6 "$t" null-model; turn "$T/c6.jsonl" "$t"
expect "a failed classifier call leaves the words in charge" block "$(runc "$T/c6.jsonl" "$C")"
rec c7 "$t" false; turn "$T/c7.jsonl" "$t"; touch -t 202001010000 "$RC"
expect "a log not written for a week (not wired) leaves the words in charge" block "$(runc "$T/c7.jsonl" "$C")"
touch "$RC"
expect "the same log written now decides (control)" allow "$(runc "$T/c7.jsonl" "$C")"
t="Gespeichert, die Handgriff-Themen bleiben offen, du kannst runterfahren."
turn "$T/c8.jsonl" "$t"
( sleep 1; rec c8 "$t" false ) &
expect "the gate waits for the record the async classifier writes later" allow "$(W=4000 runc "$T/c8.jsonl" "$C")"
wait
t="Gespeichert, du kannst runterfahren. Offen: ein Handgriff am Router, bitte merken."
turn "$T/c9.jsonl" "$t"; rec other "$t" false
expect "a record of another session does not decide" block "$(runc "$T/c9.jsonl" "$C")"

# This session released without a close (operator 2026-12-22): the stamp of skill session-close is the proof.
S="$T/sess"; mkdir -p "$S/.claude/rules" "$S/.claude-state"
printf '%s\n' '{"session_release_patterns":["\\bthis tab is all yours\\b"],"later_words":["\\bfollowing that\\b"]}' > "$S/.claude/rules/close-loss.json"
sr() { turn "$T/sr$1.jsonl" "$2"; printf '%s' "$(run "$T/sr$1.jsonl" "$S")"; }
expect "you can close this session, no close ran" block "$(sr 1 "All done. You can close this session.")"
expect "the instance's own words, no close ran" block "$(sr 2 "Done. This tab is all yours.")"
expect "a condition still to come releases nothing (control)" allow "$(sr 3 "Following that: this tab is all yours.")"
expect "the phrase in quotes is talked about (control)" allow "$(sr 4 "The other one wrote \"you can close this session\" too early.")"
expect "a device is no session (control)" allow "$(sr 5 "You can turn off the projector.")"
: > "$S/.claude-state/session-close.sr6.stamp"
expect "the same sentence after a close passes (control)" allow "$(sr 6 "All done. You can close this session.")"
expect "the stamp of another session does not count" block "$(sr 7 "All done. You can close this session.")"
# a close that ran without a session id leaves only the shared stamp (2026-12-22, Windows instance)
sh="$S/.claude-state/session-close.stamp"
began() { { printf '{"type":"mode","timestamp":"%s"}\n' "$1"; cat "$T/sr8.jsonl"; } > "$T/b8.jsonl"; run "$T/b8.jsonl" "$S"; }
turn "$T/sr8.jsonl" "You can close this session."
printf 'b8\n- line\n' > "$sh"
expect "the shared stamp naming this session is its close" allow "$(began 2020-01-01T00:00:00Z)"
printf 'other\n- line\n' > "$sh"
expect "the shared stamp naming another session does not count" block "$(began 2020-01-01T00:00:00Z)"
printf '\n- line\n' > "$sh"
expect "a shared stamp without an id, written in this session, is its close" allow "$(began 2020-01-01T00:00:00Z)"
expect "a shared stamp without an id from before this session does not count" block "$(began 2099-01-01T00:00:00Z)"
expect "without a begin time a stamp without an id proves nothing" block "$(sr 9 "You can close this session.")"
rm -f "$sh"; mkdir -p "$S/sub"; : > "$S/.claude-state/session-close.sr10.stamp"
turn "$T/sr10.jsonl" "You can close this session."; turn "$T/sr9.jsonl" "You can close this session."
expect "the shell in a subfolder: the stamp is read at the project root" allow "$(PD="$S" run "$T/sr10.jsonl" "$S/sub")"
expect "  ... and without a close it still holds there" block "$(PD="$S" run "$T/sr9.jsonl" "$S/sub")"
for t in "You can now safely close this session." "Feel free to close this session." "You can close Claude Code now." "Once more: you can close this session." \
  "I pushed it, then checked the CI, so you can close this session." "When you are ready, you can close this session." \
  "You can close your session now." "Go ahead and close this session." "This session is done and can be closed." \
  "The session can be closed now." "You can close this chat." "You can close this tab." \
  "You can close this session when you're ready." "You can close this session when you are done here." \
  "You can close this session whenever you like." "Before you go: you can close this session." \
  "You can close this session if there's nothing else." "You can close this session if you have no further questions." \
  "You can close this session unless you need something else." "You can close this session when it suits you." \
  "You can close this session once you've read this." "You can close this session after reading this." \
  "If there is nothing else, you can close this session." "If that's all, you can close this session." \
  "The session can safely be closed." "The session may be closed." "The session can be closed now, everything is pushed." \
  "The session can now be closed: everything is pushed." "The tests do not fail and you can close this session." \
  "All is pushed before the deadline and you can close this session." "You can go ahead and close this session." \
  "Everything I touched before is pushed; you can close this session."; do
  expect "held without a close: $t" block "$(sr 11 "$t")"
done
expect "once it is merged you can close: still to come (control)" allow "$(sr 12 "Once it is merged you can close this session.")"

# no release: another window, the server's session, a condition behind the phrase, a negation (second read of #1211)
for t in "The login worked, you can close the window." "You can close the tab any time." \
  "The session can be closed by the server after 30 minutes idle." "Not yet. You can close this session once CI is green." \
  "Not yet: before you can close this session, the push has to go through." "If the push went through, you can close this session." \
  "I would not say you can close this session yet." "First the merge, then you can close this session." \
  "You can close this session, unless you want the PR merged first." "You can close this session as long as nobody pushes." \
  "Before the push went through you can close this session." "This tab is all yours, following that merge." \
  "Once you have done so, you can close this session." "When you have done so you can close this session." \
  "When CI says so, you can close this session." "Once the push is through or so, you can close this session." \
  "Shall I go ahead and close this session?" "I will go ahead and close this session with the skill now." \
  "You can close the chat with the X button in the corner." "You can close the conversation panel with Esc." \
  "First I merge, then I push, and you can close this session." "As soon as CI is green, you can close this session." \
  "After the merge you can close this session." "Unless something fails, you can close this session." \
  "You can close this session, but only once CI is green." "You can close this session (once CI is green)." \
  "You can close this session now if CI is green." "You can close this session when you're ready, once CI is green."; do
  expect "releases nothing (control): $t" allow "$(sr 13 "$t")"
done
# a close made in a worktree writes its stamp under the shell's folder, not under the project root
mkdir -p "$T/tree/.claude-state"; : > "$T/tree/.claude-state/session-close.sr14.stamp"
turn "$T/sr14.jsonl" "You can close this session."; turn "$T/sr15.jsonl" "You can close this session."
expect "the stamp of a close in the worktree counts" allow "$(PD="$S" run "$T/sr14.jsonl" "$T/tree")"
mkdir -p "$T/tree/a/b"
expect "  ... also with the shell in a subfolder of the worktree" allow "$(PD="$S" run "$T/sr14.jsonl" "$T/tree/a/b")"
expect "  ... another session there still holds" block "$(PD="$S" run "$T/sr15.jsonl" "$T/tree")"

# a shared stamp without an id proves a close at the project root and at the worktree's root, not in a folder further up
mkdir -p "$T/up/.claude-state" "$T/up/tree/a"; : > "$T/up/tree/.git"; printf '\n- line\n' > "$T/up/.claude-state/session-close.stamp"
{ printf '{"type":"mode","timestamp":"2020-01-01T00:00:00Z"}\n'; cat "$T/sr15.jsonl"; } > "$T/sr16.jsonl"
expect "a shared stamp without an id above the worktree does not count" block "$(PD="$S" run "$T/sr16.jsonl" "$T/up/tree/a")"
mkdir -p "$T/up/tree/.claude-state"; cp "$T/up/.claude-state/session-close.stamp" "$T/up/tree/.claude-state/"
expect "  ... at the worktree's root it does" allow "$(PD="$S" run "$T/sr16.jsonl" "$T/up/tree/a")"

# Neighbor repos (class search after #149): the shared-memory repo and the instance's `repos` list.
git init -q --bare "$T/sm-origin.git"
git clone -q "$T/sm-origin.git" "$T/sm" 2>/dev/null
git -C "$T/sm" -c user.email=t@example.org -c user.name=t commit -q --allow-empty -m base
git -C "$T/sm" push -q origin HEAD 2>/dev/null
git -C "$T/sm" branch -q --set-upstream-to=origin/"$(git -C "$T/sm" branch --show-current)" 2>/dev/null
git -C "$T/sm" -c user.email=t@example.org -c user.name=t commit -q --allow-empty -m entry
turn "$T/8.jsonl" "Gespeichert, du kannst runterfahren."
SM="$T/sm" expect "release while the shared-memory repo has an unpushed entry" block "$(SM="$T/sm" run "$T/8.jsonl" "$C")"
printf '%s\n' '{"release_patterns":["\\bdu kannst runterfahren\\b"],"repos":["'"$(native "$T/sm")"'"]}' > "$C/.claude/rules/close-loss.json"
expect "release while a repo of the instance list has an unpushed commit" block "$(run "$T/8.jsonl" "$C")"
git -C "$T/sm" push -q origin HEAD 2>/dev/null
expect "the same after the push (control)" allow "$(SM="$T/sm" run "$T/8.jsonl" "$C")"
[ "$fail" = 0 ] && echo "close-loss-gate: all cases pass" || { echo "close-loss-gate: FAILURES"; exit 1; }
