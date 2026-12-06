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
run() { printf '{"transcript_path":"%s","cwd":"%s"}' "$(native "$1")" "$(native "$2")" | SHARED_MEMORY_REPO="${SM:-$T/none}" HOME="$T/home" USERPROFILE="$T/home" node "$(native "$gate")"; }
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
# round-2 review of the 2026-12-06 train: two residual phrasings the word window let through
turn "$T/1i.jsonl" "Not one hand step but two are open. You can shut down."
expect "a contrast 'not one ... but two' names the hand steps" block "$(run "$T/1i.jsonl" "$C")"
turn "$T/1j.jsonl" "Without your hand step nothing moves. You can shut down."
expect "a need 'without your hand step nothing moves' names the hand step" block "$(run "$T/1j.jsonl" "$C")"
turn "$T/1k.jsonl" "No hand step for you, but the CI still runs. You can shut down."
expect "  ... a plain 'no hand step, but ...' still names none (control)" allow "$(run "$T/1k.jsonl" "$C")"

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
