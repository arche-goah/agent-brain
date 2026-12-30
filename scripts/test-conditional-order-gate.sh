#!/usr/bin/env bash
# covers: conditional-order-gate git-push
# Fixture for helpers/conditional-order-gate.cjs — both directions. The gate fires only when
# THREE things meet: the operator's last message carries a condition word, the call is
# expensive or externally effective, and no CONDITION-MET / CONDITION-NONE line stands in
# the turn yet. Each leg alone is a negative control.
# Usage: bash scripts/test-conditional-order-gate.sh   (exit 0 = all fixtures pass)
set -u

# Paths that travel INSIDE data (JSON fields read by node) are stated natively — Git Bash
# would hand node /tmp/... otherwise and the gate would fail open on an unreadable path
# (OS-3, docs/os-traps.md).
native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
# ok/bad, the subject and the decision come from the shared fixture library: a block is
# `"permissionDecision": "deny"`, never the gate name (measured 2026-11-29: the gate answering `allow` with its full
# reason text passed all block cases that read the name).
. "$(dirname "$0")/fixture-lib.sh"
need_subject G helpers/conditional-order-gate.cjs

# The fixture brings its OWN language data: the engine keeps English built-ins only, and
# the incident was German ("dann"). Same contract as test-promise-gate.sh.
mkdir -p "$T/.claude/rules" "$T/empty"
{
  printf '%s' '{"condition_patterns":['
  printf '%s' '"\\bdann\\b","\\bdanach\\b","\\bsobald\\b","\\berst\\s+(nach|wenn|danach)\\b",'
  printf '%s' '"\\bnach\\s+(der|deiner|seiner|ihrer|\\w+s)\\s+antwort\\b","\\bwarte\\b",'
  printf '%s' '"\\bklaer\\w*\\s+das\\s+mit\\b","\\b\\w+\\s+entscheidet\\b"],'
  # the instance's wait and stop forms (review of #1038): inflected "wait", "first X, then Y", "then go on"
  printf '%s' '"wait_patterns":["\\b(?:ab)?wart(?:e|en|et|est)\\b","\\berst\\b[^\\n]{0,120}\\bdann\\b","\\berst\\s+(?:nach|wenn|danach)\\b",'
  printf '%s' '"\\bzuerst\\b","\\bnicht\\s+vor\\b","\\bdann\\s+weiter\\b","\\bgeht\\W?s\\s+weiter\\b","(unclosed"]}'
} > "$T/.claude/rules/condition-patterns.json"

# Build a transcript: $1 file, $2 operator text (json string), $3 number of Agent tool_use
# blocks already in the turn, $4 assistant text (json string or empty), $5 optional trailing
# user record (json string) appended after the operator text (a hook echo / notification).
mk() {
  local tr="$1" op="$2" n="$3" asst="$4" trail="${5:-}"
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n' > "$tr"
  printf '{"message":{"role":"assistant","content":[{"type":"text","text":"earlier answer"}]}}\n' >> "$tr"
  printf '{"message":{"role":"user","content":%s}}\n' "$op" >> "$tr"
  [ -n "$trail" ] && printf '{"message":{"role":"user","content":%s}}\n' "$trail" >> "$tr"
  local i=0
  while [ "$i" -lt "$n" ]; do
    printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Agent","input":{"prompt":"x"}}]}}\n' >> "$tr"
    printf '{"message":{"role":"user","content":[{"type":"tool_result","content":"done"}]}}\n' >> "$tr"
    i=$((i+1))
  done
  [ -n "$asst" ] && printf '{"message":{"role":"assistant","content":[{"type":"text","text":%s}]}}\n' "$asst" >> "$tr"
  return 0
}

# $1 name, $2 block|allow, $3 tool name, $4 tool_input json, $5 cwd; transcript is $T/$1.jsonl
run_case() {
  local name="$1" want="$2" tool="$3" ti="$4" cwd="${5:-$T}"
  local out rc
  # JSON built by node from argv (escaping; a printf-built input broke on a double quote, 2026-11-02)
  out="$(node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:a[1],tool_input:JSON.parse(a[2]),transcript_path:a[3],cwd:a[4]}))' \
    "$tool" "$ti" "$(native "$T/$name.jsonl")" "$(native "$cwd")" | node "$G" 2>&1)"; rc=$?
  if [ "$want" = block ]; then
    assert_block "$name" "$out" "$rc"
    case "$out" in *CONDITIONAL-ORDER-GATE*) ok "$name names the gate";; *) bad "$name names no gate: '$out'";; esac
  else
    assert_silent "$name" "$out" "$rc"
  fi
}

# --- the incident (2026-10-16): "dann coherence scan", nine agents; the third one trips it
mk "$T/incident-de.jsonl" '"dann coherence scan"' 2 ''
run_case incident-de block Agent '{"prompt":"lens 3"}'
# a double quote in the cwd (escaping of the hook input); Windows refuses " in a directory name
if mkdir -p "$T/q\"x" 2>/dev/null && cp -R "$T/.claude" "$T/q\"x/" 2>/dev/null; then
  mk "$T/incident-quote.jsonl" '"dann coherence scan"' 2 ''
  run_case incident-quote block Agent '{"prompt":"lens 3"}' "$T/q\"x"
else
  echo "  SKIP a double quote in the cwd: this file system refuses the name"
fi
mk "$T/below-threshold.jsonl" '"dann coherence scan"' 1 ''
run_case below-threshold allow Agent '{"prompt":"lens 2"}'
mk "$T/workflow-de.jsonl" '"dann coherence scan"' 0 ''
run_case workflow-de block Workflow '{"scriptPath":"core/workflows/coherence-scan.js"}'

# --- English built-ins: external commands trip on the first call
mk "$T/push-after.jsonl" '"after the mac answers, push it"' 0 ''
run_case push-after block Bash '{"command":"git push origin feat/x"}'
# push is git's SUBCOMMAND (class of watch-gate GIT_PUSH, 2026-10-26): a local commit whose message
# says push is not external; a push through -C is
mk "$T/commit-says-push.jsonl" '"after the mac answers, push it"' 0 ''
run_case commit-says-push allow Bash '{"command":"git commit -q -m \"push after review\""}'
mk "$T/push-via-C.jsonl" '"after the mac answers, push it"' 0 ''
run_case push-via-C block Bash '{"command":"git -C /x/y push -q origin feat/x"}'
# shared-memory-post.py --push pushes without a `git push` in the line (review of #1141, 2026-12-21)
SMP='python''3 core/scripts/shared-memory-post.py reply --area core --to mac --title t --answers x'
mk "$T/sm-post.jsonl" '"after the mac answers, push it"' 0 ''
run_case sm-post block Bash "{\"command\":\"$SMP --push\"}"
run_case sm-post block Bash "{\"command\":\"env -C /x/brain $SMP --push\"}"
run_case sm-post block PowerShell "{\"command\":\"$SMP --push\"}"
run_case sm-post allow Bash "{\"command\":\"$SMP\"}"
run_case sm-post allow Bash "{\"command\":\"$SMP --push --help\"}"
run_case sm-post allow Bash '{"command":"grep -n -- --push core/scripts/shared-memory-post.py"}'
run_case sm-post allow Bash "{\"command\":\"git commit -q -m '$SMP --push'\"}"
# ... it is a post too, and no release
mk "$T/sm-post-answer.jsonl" '"once the check is green, answer him"' 0 ''
run_case sm-post-answer block Bash "{\"command\":\"$SMP --push\"}"
mk "$T/sm-post-release.jsonl" '"once a pin is due, cut the release"' 0 ''
run_case sm-post-release allow Bash "{\"command\":\"$SMP --push\"}"
mk "$T/merge-delegated.jsonl" '"clear it with Alex first, and merge once he answers"' 0 ''
run_case merge-delegated block Bash '{"command":"gh pr merge 12 -R o/r --merge"}'
# 2026-11-26 (macOS, fallback run): a push was held while `gh pr edit … --body-file` in the same message went through -
# editing a PR's public text, marking it ready, closing it and a release are as external as a comment
mk "$T/pr-edit.jsonl" '"after the mac answers, update the PR text"' 0 ''
run_case pr-edit block Bash '{"command":"gh pr edit 681 -R o/r --body-file b.md"}'
mk "$T/pr-ready.jsonl" '"once the CI is green, mark it ready"' 0 ''
run_case pr-ready block Bash '{"command":"gh pr ready 12 -R o/r"}'
mk "$T/release.jsonl" '"after the review, cut the release"' 0 ''
run_case release block Bash '{"command":"gh release create v1.2.3 -R o/r --notes-file n.md"}'
# 2026-12-05 (macOS, replay of 176 holds): the condition names an action of another class than the held call -
# "once the pin is due, we collect" bound the release, not a branch push. A sentence naming the call's own class, or
# naming no action at all holds only when it says to wait (replay 2026-12-13).
mk "$T/other-class.jsonl" '"once a pin is due, cut the release"' 0 ''
run_case other-class allow Bash '{"command":"git -C /x/y push -q origin feat/x"}'
mk "$T/same-class.jsonl" '"once a pin is due, push the branch"' 0 ''
run_case same-class block Bash '{"command":"git -C /x/y push -q origin feat/x"}'
mk "$T/no-class.jsonl" '"then it holds"' 0 ''
run_case no-class allow Bash '{"command":"git push origin feat/x"}'
mk "$T/no-class-wait.jsonl" '"then wait until the other side is done"' 0 ''
run_case no-class-wait block Bash '{"command":"git push origin feat/x"}'
mk "$T/no-class-de.jsonl" '"danach sieht das besser aus"' 0 ''
run_case no-class-de allow Bash '{"command":"git push origin feat/x"}'
mk "$T/no-class-en-particle.jsonl" '"that would look better aligned then"' 0 ''
run_case no-class-en-particle allow Bash '{"command":"git push origin feat/x"}'
# "then we wait for more" says to wait: held (review of #1038 - the inflected German form was released before)
mk "$T/no-class-de-wait.jsonl" '"dann warten wir noch auf weitere"' 0 ''
run_case no-class-de-wait block Bash '{"command":"git push origin feat/x"}'
# --- review probes of #1038 (Windows): released by its first head, held again. A stop form "erst X, dann Y" - after X,
# stop for the OK - holds every call; the instance carries it as wait_patterns (above), the English twin is built in.
mk "$T/rv-erst-dann.jsonl" '"erst im Solid alles schließen, erst dann machst du irgendwas"' 0 ''
run_case rv-erst-dann block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-dann-weiter.jsonl" '"erst die Doku lesen und mir zeigen, dann weiter"' 0 ''
run_case rv-dann-weiter block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-zuerst.jsonl" '"zuerst alles speichern, dann gehts weiter"' 0 ''
run_case rv-zuerst block Bash '{"command":"gh pr comment 12 --body x"}'
mk "$T/rv-ps-quoted.jsonl" '"erst die Tests, dann weiter"' 0 ''
run_case rv-ps-quoted block PowerShell '{"command":"git -C \"C:\\Users\\A B\\repo\" push"}'
mk "$T/rv-en-first-then.jsonl" '"first close everything in the model, then go on"' 0 ''
run_case rv-en-first-then block Bash '{"command":"git push origin feat/x"}'
# every sentence with a condition word is read, not only the first: a particle sentence before a real order
mk "$T/rv-en-two.jsonl" '"That looks better then. Once CI is green, push it."' 0 ''
run_case rv-en-two block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-de-two.jsonl" '"Danach schauen wir weiter. Sobald CI grün ist, pushen."' 0 ''
run_case rv-de-two block Bash '{"command":"git push origin feat/x"}'
# ... and the other order: the real order first, a particle sentence after it
mk "$T/rv-en-two-rev.jsonl" '"Once CI is green, push it. That looks better then."' 0 ''
run_case rv-en-two-rev block Bash '{"command":"git push origin feat/x"}'
# ... two sentences that both name another class than the call still release it
mk "$T/rv-two-other.jsonl" '"Once the pin is due, cut the release. Then merge it."' 0 ''
run_case rv-two-other allow Bash '{"command":"git push origin feat/x"}'
# inflected and English waits
mk "$T/rv-warten.jsonl" '"danach bitte warten bis the other party antwortet"' 0 ''
run_case rv-warten block Bash '{"command":"gh pr comment 12 --body x"}'
mk "$T/rv-abwarten.jsonl" '"sobald du fertig bist, abwarten was the other party sagt"' 0 ''
run_case rv-abwarten block Bash '{"command":"gh pr comment 12 --body x"}'
# one of the three measured holds that said to wait (replay 2026-12-13, a question-tool answer): still held
mk "$T/rv-erst-wenn.jsonl" '"Erst wenn Helper ruhen"' 0 ''
run_case rv-erst-wenn block Bash '{"command":"gh pr merge 1023 --merge"}'
mk "$T/rv-hold-off.jsonl" '"after the review, hold off on everything"' 0 ''
run_case rv-hold-off block Bash '{"command":"git push origin feat/x"}'
# the review's "still held" probes stay held
mk "$T/rv-erst-pushen.jsonl" '"erst die Tests laufen lassen, dann pushen"' 0 ''
run_case rv-erst-pushen block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-sobald-push.jsonl" '"sobald gemergt ist, dann push"' 0 ''
run_case rv-sobald-push block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-when-merge.jsonl" '"when CI is green, merge it"' 0 ''
run_case rv-when-merge block Bash '{"command":"gh pr merge 12 --merge"}'
mk "$T/rv-once-push.jsonl" '"once it is merged, then push"' 0 ''
run_case rv-once-push block Bash '{"command":"git push origin feat/x"}'
mk "$T/rv-warte-bis.jsonl" '"sobald du fertig bist, warte bis the other party antwortet"' 0 ''
run_case rv-warte-bis block Bash '{"command":"gh pr comment 12 --body x"}'
mk "$T/rv-then-see.jsonl" '"then we see"' 0 ''
run_case rv-then-see block Workflow '{"name":"x"}'
# without the instance's wait_patterns the German stop form is a particle again (the data carries the language)
mkdir -p "$T/nowait/.claude/rules"
node -e 'const f=process.argv[1],o=JSON.parse(require("fs").readFileSync(f,"utf8"));delete o.wait_patterns;require("fs").writeFileSync(process.argv[2],JSON.stringify(o))' \
  "$(native "$T/.claude/rules/condition-patterns.json")" "$(native "$T/nowait/.claude/rules/condition-patterns.json")"
mk "$T/rv-nowait.jsonl" '"erst die Doku lesen und mir zeigen, dann weiter"' 0 ''
run_case rv-nowait allow Bash '{"command":"git push origin feat/x"}' "$T/nowait"
mk "$T/pr-view.jsonl" '"after the mac answers, update the PR text"' 0 ''
run_case pr-view allow Bash '{"command":"gh pr view 681 -R o/r --json body"}'
# 2026-11-28, review of #686 (Windows): the forms the regex missed, now read through the shared gh parser
for c in ghexe-ready:PowerShell:'gh.exe pr ready 12' \
         ghpath-edit:PowerShell:'& \"C:\\Program Files\\GitHub CLI\\gh.exe\" pr edit 681 --body-file b.md' \
         bash-c-edit:Bash:"bash -c 'gh pr edit 681 --body x'" \
         repo-first:Bash:'gh -R o/r pr edit 681 --body x' \
         api-field:Bash:'gh api repos/o/r/pulls/681 -f body=x' \
         api-patch:Bash:'gh api repos/o/r/pulls/681 --method PATCH --input b.json' \
         api-method-eq:Bash:'gh api repos/o/r/issues/1 --method=DELETE' \
         release-upload:Bash:'gh release upload v1 a.zip -R o/r' \
         issue-delete:Bash:'gh issue delete 7 -R o/r --yes' \
         update-branch:Bash:'gh pr update-branch 12 -R o/r' \
         repo-edit:Bash:'gh repo edit o/r --description x' \
         gql-mutation:Bash:'gh api graphql -f query=mutation{addComment}' \
         gql-file:Bash:'gh api graphql -F query=@q.graphql' \
         get-then-post:Bash:'gh api repos/o/r/issues -X GET -X POST -f title=x' \
         workflow-run:Bash:'gh workflow run ci.yml -R o/r' \
         secret-set:Bash:'gh secret set TOKEN -R o/r' \
         label-create:Bash:'gh label create bug -R o/r'; do
  n="${c%%:*}"; rest="${c#*:}"; tool="${rest%%:*}"; cmd="${rest#*:}"
  mk "$T/$n.jsonl" '"after the mac answers, update the PR text"' 0 ''
  run_case "$n" block "$tool" "{\"command\":\"$cmd\"}"
done
# reads stay free through the parser too: a GET by default, an explicit GET, a quoted gh call that is data
for c in api-get:'gh api repos/o/r/pulls/681' api-get-x:'gh api repos/o/r/pulls --method GET' \
         release-list:'gh release list -R o/r' echo-data:'echo \"gh pr edit 681 is the next step\"' \
         gql-read:'gh api graphql -f query=\"{ viewer { login } }\"' \
         get-fields:'gh api --method GET search/issues -f q=repo:o/r' \
         x-get-fields:'gh api -X GET repos/o/r/pulls -f per_page=100' run-rerun:'gh run rerun 5 -R o/r'; do
  n="${c%%:*}"; cmd="${c#*:}"
  mk "$T/$n.jsonl" '"after the mac answers, update the PR text"' 0 ''
  run_case "$n" allow Bash "{\"command\":\"$cmd\"}"
done
mk "$T/decides-ps.jsonl" '"Alex decides this one; then publish the comment"' 0 ''
run_case decides-ps block PowerShell '{"command":"gh pr comment 12 -R o/r --body-file n.md"}'
mk "$T/claude-p.jsonl" '"wait for the CI, then run the headless check"' 0 ''
run_case claude-p block Bash '{"command":"claude -p --safe-mode < brief.md > out.md"}'

# --- the operator's `!` command (turn-kind.cjs operatorWords / isNotification). The incident 2026-11-25 (macOS, one
# record): the script's output "after the pin move" held a push. The Windows form writes input and output as two user
# records (Windows review 2026-11-26): the output record opens no turn, so the typed command stays the operator's word.
mk "$T/bang-one-record.jsonl" '"<bash-input>bash core/scripts/brain-update.sh</bash-input><bash-stdout>OK   ledger reconcile after the pin move</bash-stdout><bash-stderr></bash-stderr>"' 0 ''
run_case bang-one-record allow Bash '{"command":"git push origin feat/x"}'
mk "$T/bang-two-records.jsonl" '"<bash-input>bash core/scripts/brain-update.sh</bash-input>"' 0 '' '"<bash-stdout>OK   ledger reconcile after the pin move</bash-stdout><bash-stderr></bash-stderr>"'
run_case bang-two-records allow Bash '{"command":"git push origin feat/x"}'
mk "$T/bang-two-typed.jsonl" '"<bash-input>echo push it once CI is green</bash-input>"' 0 '' '"<bash-stdout>done</bash-stdout><bash-stderr></bash-stderr>"'
run_case bang-two-typed block Bash '{"command":"git push origin feat/x"}'
mk "$T/bang-one-typed.jsonl" '"<bash-input>echo push it once CI is green</bash-input><bash-stdout>done</bash-stdout>"' 0 ''
run_case bang-one-typed block Bash '{"command":"git push origin feat/x"}'

# --- the markers release the call
mk "$T/met.jsonl" '"after the mac answers, push it"' 0 '"CONDITION-MET: after the mac answers — answered 16:19 in core/LOG.md (commit b757532)."'
run_case met allow Bash '{"command":"git push origin feat/x"}'
mk "$T/none.jsonl" '"ok then, carry on with the scan"' 0 '"CONDITION-NONE: then opens the sentence here, nothing is awaited; the scan was ordered in the previous turn."'
run_case none allow Workflow '{"scriptPath":"x.js"}'
mk "$T/met-short.jsonl" '"after the mac answers, push it"' 0 '"CONDITION-MET: yes"'
run_case met-short block Bash '{"command":"git push origin feat/x"}'
# a condition that names the release is not explained away in front of a release (operator 2026-12-27: a tag went out so)
NL='CONDITION-NONE: the feedback he wants is about the next version, this one does not carry the file'
TAG='git -C /x/rel tag -a v1.3.5 -m r && git -C /x/rel push origin v1.3.5'
mk "$T/cut-none.jsonl" '"put it into the suite. only cut the release once we have his feedback"' 0 "\"$NL\""
run_case cut-none block Bash "{\"command\":\"$TAG\"}"
msg="$(node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:a[1]},transcript_path:a[2],cwd:a[3]}))' \
  "$TAG" "$(native "$T/cut-none.jsonl")" "$(native "$T")" | node "$G" 2>&1)"
case "$msg" in *"does not pass here"*) ok "the message says that CONDITION-NONE does not pass a named release";; *) bad "cut message: '${msg:0:300}'";; esac
run_case cut-none block Bash "{\"command\":\"gh release create v1.3.5 -R o/r  # $NL\"}"
run_case cut-none allow Bash "{\"command\":\"$TAG  # CONDITION-MET: his feedback - his review stands on the PR since 19:22, approve\"}"
run_case cut-none allow Bash '{"command":"git push origin feat/x"}'
# a stop stays in force over a later message about something else, and CONDITION-NONE does not lift it
mk "$T/cut-later.jsonl" '"do not cut the release yet"' 0 "\"$NL\"" '"looks good, go on with the docs"'
run_case cut-later block Bash "{\"command\":\"$TAG\"}"
run_case cut-later block Bash "{\"command\":\"$TAG  # $NL\"}"
run_case cut-later allow Bash "{\"command\":\"$TAG  # CONDITION-MET: do not cut yet - his answer on the release stands on PR 12, 2026-12-27 20:10\"}"
run_case cut-later allow Bash '{"command":"git push origin feat/x"}'
# the operator's own order lifts it, a question about it does not
mk "$T/cut-lift.jsonl" '"do not cut the release yet"' 0 '' '"cut the release now"'
run_case cut-lift block Bash "{\"command\":\"$TAG\"}"
# his newer order lifts the stop in his own words only: looked up in what he wrote after it (deep reads of #1326)
met() { run_case "$1" "$2" Bash "{\"command\":\"$TAG  # CONDITION-MET: operator 2026-12-27 \\\"$3\\\", main green\"}"; }
met cut-lift allow "cut the release now"
met cut-lift allow "Cut  the release NOW"
met cut-lift block "yes, ship it"
mk "$T/cut-before.jsonl" '"cut the release now"' 0 '' '"no, do not cut the release yet"' '"go on"'
met cut-before block "cut the release now"
met cut-lift block "do not cut"
met cut-lift block "e release no"
met cut-lift allow "do not cut the release yet"
run_case cut-lift block Bash "{\"command\":\"$TAG  # CONDITION-MET: operator said to cut the release now, main green\"}"
run_case cut-lift allow Bash "{\"command\":\"$TAG  # CONDITION-MET: operator 'cut the release now', main green\"}"
run_case cut-lift block Bash "{\"command\":\"$TAG  # CONDITION-MET: stop \\\"do not cut the release yet\\\" - operator \\\"ship it all today\\\"\"}"
mk "$T/cut-same.jsonl" '"do not cut the release yet. No, wait: cut it now, all is in."' 0 ''
met cut-same allow "cut it now"
# his words, but no order for the release: they name none and answer no question about one (Windows review of #1326)
mk "$T/cut-ok.jsonl" '"do not cut the release yet"' 0 '' '"ok\ngo on\n> cut the release now\nwhat does he mean by that?\nwhat did he say about the release?\nwake me at 14.30\npublish 1.3.6 now\ntag it\nthe opening is on 30.12.2026\nthe server is 192.0.2.12\ntag them in the post\nship it to my address\ntag it as beta\nwe take 1.4.0."'
met cut-ok block "ok"
met cut-ok block "go on"
met cut-ok block "cut the release now"
met cut-ok block "what did he say about the release?"
met cut-ok block "wake me at 14.30"
met cut-ok allow "publish 1.3.6 now"
met cut-ok allow "tag it"
# second Windows review of #1336: a date with its year and an address are no version, "tag them in the post" is other work
met cut-ok block "the opening is on 30.12.2026"
met cut-ok block "the server is 192.0.2.12"
met cut-ok block "tag them in the post"
met cut-ok block "ship it to my address"
met cut-ok allow "tag it as beta"
met cut-ok allow "we take 1.4.0"
# the line stands in the call it is meant for: one written for another call of the turn lifts nothing
mk "$T/cut-otherline2.jsonl" '"do not cut the release yet"' 0 "\"CONDITION-MET: his review of the docs PR - approve, today 19:22\""
run_case cut-otherline2 block Bash "{\"command\":\"$TAG\"}"
run_case cut-lift allow Bash "{\"command\":\"$TAG  # CONDITION-MET: his feedback on the release — comment on PR 12, today 20:14\"}"
mk "$T/cut-ask.jsonl" '"do not cut the release yet"' 0 '' '"cut it now or later?"'
run_case cut-ask block Bash "{\"command\":\"$TAG\"}"
# a /goal frame empties the operator's word; the stop stays (Windows review of #1326)
mk "$T/cut-goal.jsonl" '"do not cut the release yet"' 0 ''
printf '{"isMeta":true,"message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: \\"x\\"."}}\n' >> "$T/cut-goal.jsonl"
run_case cut-goal block Bash "{\"command\":\"$TAG\"}"
# sentences that stop nothing hold no later release, and a branch in a variable is no release here
n=0
for w in "never pin the window to the front" "read the version before you answer" "do not use the beta of that app, it crashes" "the stable branch is not green yet" \
         "das ist schon wieder release chaos" "I don't see the tag in the list" "there are no release notes for that plugin" "don't cut the clip on the beat" \
         "stop tagging every file with my name" "don't release the GPU memory"; do
  n=$((n+1)); mk "$T/cut-no$n.jsonl" "\"$w\"" 0 '' '"looks good, go on"'
  run_case "cut-no$n" allow Bash "{\"command\":\"$TAG\"}"
done
run_case cut-later allow Bash '{"command":"git push origin \"$BRANCH\""}'
n=0
for w in "wait with the tag until he has answered" "before the cut we want his feedback" "the release waits for the review" "no release today" "never tag without his word" "only cut the release once we have his feedback" \
         "don’t cut the release" "we can't release yet" "postpone the release" "before cutting we want his feedback" "no beta today" \
         "not now with the release" "please leave the release for tomorrow" "Hold the beta." "No beta until he answers." "Don't publish yet." "I don't want to release yet" \
         "don't push the tag yet" "do not create the release yet" "don't make a release yet" "we should not release this today" "Please don't release this yet."; do
  n=$((n+1)); mk "$T/cut-yes$n.jsonl" "\"$w\"" 0 '' '"looks good, go on"'
  run_case "cut-yes$n" block Bash "{\"command\":\"$TAG\"}"
done
# the calls a stop holds, and the ones beside them
for c in "gh -R o/r release create v1.3.5" "gh.exe release create v1.3.5" "gh api repos/o/r/releases -f tag_name=v1.3.5" "git push origin 1.3.5" \
         "git push origin HEAD:refs/tags/v1.3.5" "git push --follow-tags" "bash scripts/release.sh v1.3.5" "gh workflow run release.yml" \
         "git push origin suite-x-v1.3.6" "gh release -R o/r create v1.3.6" "gh release new v1.3.6" "T=v1.3.6; git push origin \\\"\$T\\\"" "V=1.3.6; bash scripts/release.sh \$V" "scripts/release.sh 1.3.6"; do
  run_case cut-yes1 block Bash "{\"command\":\"$c\"}"
done
for c in "git push -u origin docs/notes-v1.3.5" "git push origin feat/x 2>&1 | tail -1; git tag -l v1.3.5" "gh release list; git push origin feat/x" \
         "git push && echo v2" "gh pr create --title 'v1.3.5 notes' --body x" "git push origin v2-layout" \
         "git commit -m 'scripts/release.sh 1.2.3 is documented'" "grep -n 'release.sh 1.2.3' README.md"; do
  run_case cut-yes1 allow Bash "{\"command\":\"$c\"}"
done
# a yes answers what was asked: to waiting, to an alternative, with a condition, or about a day (deep read of #1326)
stop_qa() { # $1 name, $2 want, $3 question, $4 answer, [$5 project]
  mk "$T/$1.jsonl" '"go on"' 0 ''
  node -e 'const [f,q,a]=process.argv.slice(1);const L=[{message:{role:"assistant",content:[{type:"tool_use",id:"toolu_q",name:"AskUserQuestion",input:{questions:[{question:q}]}}]}},
{toolUseResult:{questions:[{question:q}],answers:{[q]:a},annotations:{}},message:{role:"user",content:[{type:"tool_result",tool_use_id:"toolu_q",content:"The user answered: "+JSON.stringify(q)+"="+JSON.stringify(a)}]}}];
require("fs").appendFileSync(f,L.map((x)=>JSON.stringify(x)).join("\n")+"\n")' "$(native "$T/$1.jsonl")" "$3" "$4"
  run_case "$1" "$2" Bash "{\"command\":\"$TAG\"}" ${5+"$5"}
}
stop_qa qa-hold block "Should I hold the release until the feedback is in?" "Yes"
stop_qa qa-untilnext allow "Shall I apply the fix locally until the next release?" "Yes, apply locally"
stop_qa qa-until block "Leave the release until he has answered?" "Yes"
stop_qa qa-until2 block "Leave the release until the tag of the core is out?" "Yes"
stop_qa qa-until3 block "Leave the tag until the next release of the suite?" "Yes, leave it"
stop_qa qa-until4 block "No release until the next cut of the core?" "Yes"
stop_qa qa-until5 allow "Keep the alpha wired until the release?" "Yes"
stop_qa qa-hold2 block "Should I hold the release until the feedback is in?" "Yes, hold it"
stop_qa qa-but block "Cut the release now?" "Yes, but wait for the feedback first"
stop_qa qa-day allow "Welcher Tag passt dir?" "Ok, Dienstag"
stop_qa qa-never block "Cut the release now?" "Never"
stop_qa qa-cancel block "Shall I cancel the release?" "Yes"
stop_qa qa-tomorrow block "Cut the release now?" "Yes, tomorrow"
stop_qa qa-notes allow "Shall I write the release notes?" "No"
stop_qa qa-only allow "Cut the releases now?" "Yes, only the two suites, but keep an eye on CI"
stop_qa qa-dontwait block "Cut the release now?" "Yes, don't wait"
met qa-dontwait allow "Yes, don't wait"
met qa-dontwait block "don't wait for him"
stop_qa qa-now allow "Cut the release now?" "Now"
stop_qa qa-tag allow "Shall I tag v1.3.6?" "Yes"
stop_qa qa-context allow "The audit is not in yet, it waits for later. Shall I cut the release as beta 2.1.18? It reaches the others then or tomorrow." "Yes, now"
stop_qa qa-yes allow "Shall I cut the release?" "Yes, now"
# an answer is read with its question, in both directions
cut_answer() { # $1 name, $2 answer
  mk "$T/$1.jsonl" '"go on"' 0 ''
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_c1","name":"AskUserQuestion","input":{"questions":[{"question":"Cut the release now?"}]}}]}}\n' >> "$T/$1.jsonl"
  printf '{"toolUseResult":{"questions":[{"question":"Cut the release now?"}],"answers":{"Cut the release now?":"%s"},"annotations":{}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_c1","content":"The user answered: \\"Cut the release now?\\"=\\"%s\\""}]}}\n' "$2" "$2" >> "$T/$1.jsonl"
}
cut_answer cut-no-answer "No, not yet"; run_case cut-no-answer block Bash "{\"command\":\"$TAG\"}"
mk "$T/cut-lift2.jsonl" '"do not cut the release yet"' 0 ''; cut_answer cut-yes-answer "Yes (Recommended)"
tail -2 "$T/cut-yes-answer.jsonl" >> "$T/cut-lift2.jsonl"; run_case cut-lift2 block Bash "{\"command\":\"$TAG\"}"; met cut-lift2 allow "Yes (Recommended)"; met cut-lift2 block "Cut the release now"
# a stop hours ago, more than the tail the last message is read from; and in the instance's language
{ cat "$T/cut-yes1.jsonl"; node -e 'const l=JSON.stringify({message:{role:"assistant",content:[{type:"text",text:"x".repeat(100000)}]}});for(let i=0;i<60;i++)console.log(l)'; printf '{"message":{"role":"user","content":"go on"}}\n'; } > "$T/cut-far.jsonl"
run_case cut-far block Bash "{\"command\":\"$TAG\"}"
mkdir -p "$T/de/.claude/rules"; printf '%s' '{"stop_patterns":["\\bnoch\\s+nicht\\s+schneiden\\b","(unclosed","\\-x"],"wait_patterns":["\\-x"]}' > "$T/de/.claude/rules/condition-patterns.json"
mk "$T/cut-de.jsonl" '"noch nicht schneiden"' 0 '' '"weiter"'
run_case cut-de block Bash "{\"command\":\"$TAG\"}" "$T/de"
# quoted and pasted words are no stop
mk "$T/cut-quoted.jsonl" '"he wrote \\"do not cut the release yet\\" last week"' 0 '' '"go on"'
run_case cut-quoted allow Bash "{\"command\":\"$TAG\"}"
mk "$T/cut-pasted.jsonl" '"look at this <pasted_content id=\\"ab12\\">do not cut the release yet</pasted_content id=\\"ab12\\">"' 0 '' '"go on"'
run_case cut-pasted allow Bash "{\"command\":\"$TAG\"}"
mk "$T/cut-go.jsonl" '"cut the release now"' 0 ''
run_case cut-go allow Bash "{\"command\":\"$TAG\"}"
mk "$T/cut-notyet.jsonl" '"the docs are not ready yet"' 0 ''
run_case cut-notyet allow Bash "{\"command\":\"$TAG\"}"
mk "$T/cut-other.jsonl" '"after the mac answers, push it"' 0 "\"$NL\""
run_case cut-other allow Bash "{\"command\":\"$TAG\"}"
# the line in the call itself: the hook sees its own input even when the same-response text
# never reached the transcript (2026-10-21, Windows)
mk "$T/in-call.jsonl" '"after the mac answers, push it"' 0 ''
run_case in-call allow Bash '{"command":"git push origin feat/x  # CONDITION-NONE: the sentence is quoted rule text, not this order"}'
mk "$T/in-call-short.jsonl" '"after the mac answers, push it"' 0 ''
run_case in-call-short block Bash '{"command":"git push origin feat/x  # CONDITION-NONE: no"}'
mk "$T/in-prompt.jsonl" '"dann coherence scan"' 2 ''
run_case in-prompt allow Agent '{"prompt":"lens 3\nCONDITION-MET: dann coherence scan — the answer came 12:40 in core/LOG.md"}'
# a saved workflow is called by name with an args OBJECT (2026-11-02): the line inside args releases it
mk "$T/in-args.jsonl" '"dann coherence scan"' 0 ''
run_case in-args allow Workflow '{"name":"coherence-scan","args":{"date":"2026-11-02","note":"CONDITION-MET: dann coherence scan — the answer came 12:40 in core/LOG.md"}}'
mk "$T/in-args-none.jsonl" '"dann coherence scan"' 0 ''
run_case in-args-none block Workflow '{"name":"coherence-scan","args":{"date":"2026-11-02"}}'

# --- negative controls: each leg alone stays silent
mk "$T/no-condition.jsonl" '"run the coherence scan now"' 5 ''
run_case no-condition allow Agent '{"prompt":"lens 6"}'
mk "$T/cheap-call.jsonl" '"dann coherence scan"' 0 ''
run_case cheap-call allow Bash '{"command":"git -C core log -3"}'
run_case cheap-call allow Read '{"file_path":"docs/x.md"}'
mk "$T/quoted.jsonl" '"he wrote \"dann\" in the log; run the scan"' 0 ''
run_case quoted allow Workflow '{"scriptPath":"x.js"}'
mk "$T/old-turn.jsonl" '"start the scan"' 0 ''
run_case old-turn allow Workflow '{"scriptPath":"x.js"}'

# --- a hook echo or a harness notification after the operator text is NOT a new operator
# --- message, and a condition word inside it must not count (turn-kind contract)
mk "$T/hook-echo.jsonl" '"run the scan now"' 0 '' '"Stop hook feedback: WATCHER — then arm it"'
run_case hook-echo allow Workflow '{"scriptPath":"x.js"}'
mk "$T/notification.jsonl" '"run the scan now"' 0 '' '"<task-notification>CI green; then merge</task-notification>"'
run_case notification allow Workflow '{"scriptPath":"x.js"}'
# ... and the other way round: the operator's condition survives a notification in between
mk "$T/cond-then-notif.jsonl" '"dann coherence scan"' 0 '' '"<task-notification>agent 1 done</task-notification>"'
run_case cond-then-notif block Workflow '{"scriptPath":"x.js"}'

# --- a skill loaded through the Skill tool arrives as a user record with "isMeta" AND
# --- "sourceToolUseID" (measured on Claude Code 2.1.303); its "then" is the skill author's,
# --- not the operator's (2026-10-19, session-close)
mk "$T/skill-text.jsonl" '"close the session"' 0 ''
printf '{"isMeta":true,"sourceToolUseID":"toolu_x","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: x\\n\\nCommit, then push."}]}}\n' >> "$T/skill-text.jsonl"
run_case skill-text allow Bash '{"command":"git push origin feat/x"}'
# ... the operator's own condition survives a skill expansion in between
mk "$T/cond-then-skill.jsonl" '"after the mac answers, push it"' 0 ''
printf '{"isMeta":true,"sourceToolUseID":"toolu_x","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: x"}]}}\n' >> "$T/cond-then-skill.jsonl"
run_case cond-then-skill block Bash '{"command":"git push origin feat/x"}'
# ... a user record with isMeta and no human origin is the harness's text, not a message typed mid-turn (that arrives as
# a queued_command, case queued-human below). Measured 2026-12-08 on the macOS instance: 9422 such records in 1360
# transcripts, 0 with a text the operator typed. The /goal instruction is one of them and held every push of two
# sessions (2026-11-27/28): red before.
mk "$T/goal-harness.jsonl" '"build the stand"' 0 ''
printf '{"type":"user","isMeta":true,"message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: \\"x\\". Briefly acknowledge the goal, then immediately start (or continue) working toward it."}}\n' >> "$T/goal-harness.jsonl"
run_case goal-harness allow Bash '{"command":"git push origin feat/x"}'
# ... but only the harness's own record: a peer hand-back or a loaded skill whose text begins with the same sentence
# ends no typed condition (train review 2026-12-09: red at 0b53c01, it passed)
mk "$T/goal-peer.jsonl" '"after the mac answers, push it"' 0 ''
printf '{"type":"user","isMeta":true,"origin":{"kind":"peer"},"message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: x"}}\n' >> "$T/goal-peer.jsonl"
run_case goal-peer block Bash '{"command":"git push origin feat/x"}'
mk "$T/goal-skill.jsonl" '"after the mac answers, push it"' 0 ''
printf '{"type":"user","isMeta":true,"sourceToolUseID":"toolu_1","message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: x"}}\n' >> "$T/goal-skill.jsonl"
run_case goal-skill block Bash '{"command":"git push origin feat/x"}'
# ... and such a record does not replace the operator's own condition (an image note after a typed prompt: before, the
# note became the operator's last word and the condition was lost)
mk "$T/cond-then-image-note.jsonl" '"after the mac answers, push it"' 0 ''
printf '{"type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"[Image: original 1800x2350, displayed at 1680x2193.]"}]}}\n' >> "$T/cond-then-image-note.jsonl"
run_case cond-then-image-note block Bash '{"command":"git push origin feat/x"}'

# --- discriminator: the German hit must come from the DATA — same transcript, cwd without
# --- the pattern file, the gate has to fall silent
mk "$T/disc.jsonl" '"dann coherence scan"' 0 ''
run_case disc allow Workflow '{"scriptPath":"x.js"}' "$T/empty"

# --- the measured shape (2026-10-21): the operator's last message carries no condition, but an
# api-request-blob record after it carries the instruction dump with a rule heading that does.
# Only user/assistant records are the conversation; the blob must not become the operator text.
mk "$T/blob.jsonl" '"weiter im programm"' 0 ''
printf '{"type":"api-request-blob","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>\\n**SECHS KREISE — wer entscheidet** (2026-09-21; kanonisch)\\n</system-reminder>"}]}}\n' >> "$T/blob.jsonl"
run_case blob allow Workflow '{"script":"x"}'
# discriminator: the same record as a real user record IS the operator's text and blocks
mk "$T/blob-as-user.jsonl" '"weiter im programm"' 0 ''
printf '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"**SECHS KREISE — wer entscheidet** (2026-09-21; kanonisch)"}]}}\n' >> "$T/blob-as-user.jsonl"
run_case blob-as-user block Workflow '{"script":"x"}'

# --- the measured shape (2026-11-07, held twice: git push and gh pr comment): a condition in the FIRST prompt, then the
# operator's answer in the question tool without one. The answer is the newest operator word and ends the window.
# The real result format (Windows review 2026-11-12): the answer stands quoted inside a `"question"="answer"` pair.
qa() { # $1 file, $2 answer text, $3 is_error (true|false)
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_q1","name":"AskUserQuestion","input":{}}]}}\n' >> "$1"
  printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_q1","is_error":%s,"content":"Your questions have been answered: \\"How shall I go on?\\"=\\"%s\\". You can now continue with the answers in mind."}]}}\n' "$3" "$2" >> "$1"
}
mk "$T/qa-answer.jsonl" '"after the mac answers, push it"' 0 ''
qa "$T/qa-answer.jsonl" "go ahead with all 13 points" false
run_case qa-answer allow Bash '{"command":"git push origin feat/x"}'
# ... the answer can carry a condition itself
mk "$T/qa-cond.jsonl" '"run the scan"' 0 ''
qa "$T/qa-cond.jsonl" "after the mac answers, push it" false
run_case qa-cond block Bash '{"command":"git push origin feat/x"}'
# negative control: a refused question (is_error) is no answer, the first prompt's condition stands
mk "$T/qa-refused.jsonl" '"after the mac answers, push it"' 0 ''
qa "$T/qa-refused.jsonl" "user rejected" true
run_case qa-refused block Bash '{"command":"git push origin feat/x"}'

# --- the measured shape (2026-10-22): a subagent's hand-back arrives as a user record with
# origin.kind "peer" and carries a condition word; the operator's own words carry "human".
mk "$T/peer.jsonl" '"weiter im programm"' 0 ''
printf '{"type":"user","isMeta":true,"origin":{"kind":"peer","from":"a1"},"message":{"role":"user","content":"[Subagent hand-back] take it out of draft sobald 1 and 2 are in"}}\n' >> "$T/peer.jsonl"
run_case peer allow Bash '{"command":"gh pr ready 12 -R o/r"}'
# discriminator: the same text from the operator blocks
mk "$T/peer-as-human.jsonl" '"weiter im programm"' 0 ''
printf '{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"take it out of draft sobald 1 and 2 are in"}}\n' >> "$T/peer-as-human.jsonl"
run_case peer-as-human block Bash '{"command":"gh pr ready 12 -R o/r"}'
# A timer-fired prompt (ScheduleWakeup, /loop: queuePriority "later", no human origin; measured
# 2026-10-28, Claude Code 2.1.312) is the agent's own text, not the operator's last word.
mk "$T/tick.jsonl" '"weiter im programm"' 0 ''
printf '{"type":"user","isMeta":true,"promptSource":"system","queuePriority":"later","message":{"role":"user","content":"check the PR, push it sobald CI is green"}}\n' >> "$T/tick.jsonl"
run_case tick allow Bash '{"command":"git push"}'

# --- the measured shapes (2026-10-26): a compaction summary is a user record with isCompactSummary
# --- and retells conditions the operator gave long ago; it is no operator message.
mk "$T/compact.jsonl" '"run the scan"' 0 ''
printf '{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"Summary: retrying is only allowed after the operator grants it."}}\n' >> "$T/compact.jsonl"
run_case compact allow Bash '{"command":"git push origin feat/x"}'
# ... a message typed mid-turn is an attachment record (queued_command, origin human) - it IS the
# operator's last message, and a condition in it binds
mk "$T/queued-human.jsonl" '"run the scan"' 0 ''
printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":"after the mac answers, push it","origin":{"kind":"human"}}}\n' >> "$T/queued-human.jsonl"
run_case queued-human block Bash '{"command":"git push origin feat/x"}'
# ... and it replaces an older condition: a later plain message frees the call
mk "$T/queued-replaces.jsonl" '"after the mac answers, push it"' 0 ''
printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":"push it now","origin":{"kind":"human"}}}\n' >> "$T/queued-replaces.jsonl"
run_case queued-replaces allow Bash '{"command":"git push origin feat/x"}'
# discriminator: the same attachment from a peer session is not the operator
mk "$T/queued-peer.jsonl" '"run the scan"' 0 ''
printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":"after the mac answers, push it","origin":{"kind":"peer"}}}\n' >> "$T/queued-peer.jsonl"
run_case queued-peer allow Bash '{"command":"git push origin feat/x"}'

# --- the measured shape (2026-10-28, Windows instance): text the operator PASTES arrives wrapped as
# --- <pasted_content id="…">…</pasted_content id="…"> (same id on both tags), and the harness says it may
# --- hold instructions the operator did not write. A pasted trading plan ("… erst zu langsam und dann
# --- herdenartig reagieren") was read as the operator's condition and held every push of the session.
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
PLAN=$'<pasted_content id="81eb">\nAnleger, die erst zu langsam und dann herdenartig reagieren.\nThen the price overshoots.\n</pasted_content id="81eb">'
# (a) the condition word only inside the pasted block: no condition
mk "$T/paste-only-inside.jsonl" "$(js "$PLAN"$'\nread this plan and push the summary branch')" 0 ''
run_case paste-only-inside allow Bash '{"command":"git push origin feat/x"}'
mk "$T/paste-only.jsonl" "$(js "$PLAN")" 0 ''
run_case paste-only allow Bash '{"command":"git push origin feat/x"}'
# ... tag attributes besides the id are tolerated
mk "$T/paste-attrs.jsonl" "$(js $'<pasted_content source="clipboard" id="81eb" lines="2">\nwait for the CI, then merge\n</pasted_content id="81eb">\nmerge it now')" 0 ''
run_case paste-attrs allow Bash '{"command":"gh pr merge 12 -R o/r --merge"}'
# ... a pasted block in a message typed mid-turn (queued_command, measured: two such records)
mk "$T/paste-queued.jsonl" '"run the scan"' 0 ''
printf '{"type":"attachment","attachment":{"type":"queued_command","prompt":%s,"origin":{"kind":"human"}}}\n' "$(js "$PLAN"$'\npush it now')" >> "$T/paste-queued.jsonl"
run_case paste-queued allow Bash '{"command":"git push origin feat/x"}'
# (b) the same word outside the tags is still the operator's condition
mk "$T/paste-word-outside.jsonl" "$(js "$PLAN"$'\ndann push es')" 0 ''
run_case paste-word-outside block Bash '{"command":"git push origin feat/x"}'
mk "$T/paste-word-before.jsonl" "$(js $'after the mac answers, push it\n'"$PLAN")" 0 ''
run_case paste-word-before block Bash '{"command":"git push origin feat/x"}'
# (c) two pasted blocks with the operator's text between them: the text between counts ...
TWO_A=$'<pasted_content id="a1f0">\nplan one, dann sell\n</pasted_content id="a1f0">\n'
TWO_B=$'\n<pasted_content id="b2e1">\nplan two, then buy\n</pasted_content id="b2e1">'
mk "$T/paste-two-between-cond.jsonl" "$(js "${TWO_A}after the mac answers, push it${TWO_B}")" 0 ''
run_case paste-two-between-cond block Bash '{"command":"git push origin feat/x"}'
# ... and with plain words between them, neither block's condition word counts
mk "$T/paste-two-between-plain.jsonl" "$(js "${TWO_A}compare the two plans and push the notes${TWO_B}")" 0 ''
run_case paste-two-between-plain allow Bash '{"command":"git push origin feat/x"}'
# discriminator: a closing tag with ANOTHER id closes nothing - the text is not stripped, the word binds
mk "$T/paste-id-mismatch.jsonl" "$(js $'<pasted_content id="a1f0">\nwait for the CI\n</pasted_content id="ffff">')" 0 ''
run_case paste-id-mismatch block Bash '{"command":"git push origin feat/x"}'

# --- fail-open: no transcript -> silent
out="$(printf '{"tool_name":"Workflow","tool_input":{},"transcript_path":"%s","cwd":"%s"}' \
  "$(native "$T/missing.jsonl")" "$(native "$T")" | node "$G" 2>&1)"
[ -z "$out" ] && ok "missing transcript allows (fail-open, measured not guessed)" || bad "missing transcript: '$out'"

# --- the prompt classifier's record reads a condition the words miss (2026-10-30, macOS instance)
CIC="$T/cls"; mkdir -p "$CIC/.claude-state"
# (German text, no language data in this cwd: the words cannot read it — the operator's real case was "Nach #217 und #195")
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-10-30T19:00:00.000Z","message":{"role":"user","content":"Nach #217 und #195 Tag und Pin"}}\n'
} > "$T/cls-cond.jsonl"
run_case cls-cond allow Workflow '{"name":"x"}' "$CIC"
printf '{"at":"2026-10-30T19:00:04.000Z","session":"cls-cond","mode":"hook","model":{"condition":true}}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-cond block Workflow '{"name":"x"}' "$CIC"
# 2026-11-08: a classifier hit names no sentence of its own - the message must not present the first sentence as the condition
msg="$(node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:"Workflow",tool_input:{name:"x"},transcript_path:a[1],cwd:a[2]}))' \
  "$(native "$T/cls-cond.jsonl")" "$(native "$CIC")" | node "$G" 2>&1)"
case "$msg" in *"prompt classifier read a condition in that message"*) ok "classifier hit says where the reading came from";;
  *) bad "classifier hit message: '${msg:0:200}'";; esac
case "$msg" in *'Sentence: "'*) bad "classifier hit still shows a sentence as the condition";; *) ok "classifier hit shows no sentence as the condition";; esac
printf '{"at":"2026-10-30T19:00:04.000Z","session":"cls-cond","mode":"hook","model":{"condition":false}}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-cond allow Workflow '{"name":"x"}' "$CIC"
printf '{"at":"2026-10-30T19:00:04.000Z","session":"other","mode":"hook","model":{"condition":true}}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-cond allow Workflow '{"name":"x"}' "$CIC"

# --- a sentence naming no step releases a shell call only on the words: when the record of exactly this prompt reads
# a condition, the words cannot show the call is outside it (review of #1038 with #1021: "close the session once ...")
NOCLS="then it holds"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-14T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$NOCLS")"; } > "$T/no-class-confirmed.jsonl"
rm -f "$CIC/.claude-state/intent-classifier.jsonl"
run_case no-class-confirmed allow Bash '{"command":"git push origin feat/x"}' "$CIC"
printf '{"at":"2026-12-14T10:00:03.000Z","session":"no-class-confirmed","mode":"hook","model":{"condition":true},"prompt":%s}\n' "$(js "$NOCLS")" > "$CIC/.claude-state/intent-classifier.jsonl"
run_case no-class-confirmed block Bash '{"command":"git push origin feat/x"}' "$CIC"

# --- the record decides in BOTH directions (operator decision 2026-11-26): a word hit the model reads as no
# condition passes; without a record of this prompt the words still hold
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-11-26T09:00:00.000Z","message":{"role":"user","content":"Fine, then the core needs a fix."}}\n'
} > "$T/cls-then.jsonl"
rm -f "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"hook","model":{"condition":false},"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then allow Workflow '{"name":"x"}' "$CIC"
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"hook","model":{"condition":true},"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# a record of ANOTHER prompt (different text) does not waive the word hit
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"hook","model":{"condition":false},"prompt":"something else entirely"}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# a failed classifier call (model null) leaves the words in charge
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"hook","model":null,"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# Windows content review 2026-11-26, case (4): the prompt's own call failed and an EARLIER short prompt ("ok", a
# prefix of nothing here but matched by the 40-character prefix rule before) was read as no condition - no waive
printf '{"at":"2026-11-26T08:40:00.000Z","session":"cls-then","mode":"hook","model":{"condition":false},"prompt":"Fine"}\n{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"hook","model":null,"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# case (1): no own record yet, an earlier record of a prompt with the same first 40 characters waived the hold
printf '{"at":"2026-11-26T08:58:00.000Z","session":"cls-then","mode":"hook","model":{"condition":false},"prompt":"Fine, then the core needs a fix. Nothing else."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# the record written at submit, BEFORE the transcript holds the prompt (queued), with the same text still waives
printf '{"at":"2026-11-26T08:59:50.000Z","session":"cls-then","mode":"hook","model":{"condition":false},"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then allow Workflow '{"name":"x"}' "$CIC"
# Windows content review round two (2026-11-27), probe P9: the same text typed twice - an older record (false) must not
# overrule the prompt's OWN record (true, +3 s); the own record decides
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-11-26T09:00:00.000Z","message":{"role":"user","content":"then push after CI is green"}}\n'
} > "$T/cls-twice.jsonl"
printf '{"at":"2026-11-26T08:50:00.000Z","session":"cls-twice","mode":"hook","model":{"condition":false},"prompt":"then push after CI is green"}\n{"at":"2026-11-26T09:00:03.000Z","session":"cls-twice","mode":"hook","model":{"condition":true},"prompt":"then push after CI is green"}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-twice block Workflow '{"name":"x"}' "$CIC"
# probe P8: a prompt over 160 characters whose condition stands after character 160, no own record yet, and an older
# record (false) of a prompt with the same first 160 characters: the stored text is truncated, so it does not waive ...
LONGHEAD="Here is the log of the last run, read it before you do anything: three warnings from the linter, one stale cache entry in the runner, two retries of the network step"
[ "${#LONGHEAD}" -ge 160 ] || bad "fixture: the long prompt's head must reach 160 characters (${#LONGHEAD})"
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-11-26T09:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$LONGHEAD and then push after CI is green")"
} > "$T/cls-long.jsonl"
printf '{"at":"2026-11-26T08:55:00.000Z","session":"cls-long","mode":"hook","model":{"condition":false},"prompt":%s}\n' "$(js "${LONGHEAD:0:160}")" > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-long block Workflow '{"name":"x"}' "$CIC"
# ... control: the prompt's own record (forward window, +3 s, the same truncated text) still decides for a long prompt
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-long","mode":"hook","model":{"condition":false},"prompt":%s}\n' "$(js "${LONGHEAD:0:160}")" > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-long allow Workflow '{"name":"x"}' "$CIC"

# --- a question-tool answer is decided by the classifier's record OF THE ANSWER (mode "answer", written on PostToolUse
# in the classifier's "Question: … Answer: …" form), like a typed prompt by its own record. Before (macOS instance
# 2026-12-06), an answer was looked up among the prompt records only, never found its own, and the words decided:
# 12 of 55 replayed holds of 14 days were answers whose own record read no condition.
qa_rec() { # $1 file, $2 answer text: the question tool's call, its result and the harness's toolUseResult
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_q2","name":"AskUserQuestion","input":{}}]}}\n' >> "$1"
  printf '{"timestamp":"2026-12-06T21:11:09.000Z","toolUseResult":{"questions":[{"question":"Push to main?"}],"answers":{"Push to main?":"%s"},"annotations":{}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_q2","content":"The user answered: \\"Push to main?\\"=\\"%s\\"."}]}}\n' "$2" "$2" >> "$1"
}
mk "$T/cls-answer.jsonl" '"run the scan"' 0 ''
qa_rec "$T/cls-answer.jsonl" "fine, then push it"
rm -f "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-answer block Bash '{"command":"git push origin feat/x"}' "$CIC"
printf '{"at":"2026-12-06T21:11:12.000Z","session":"cls-answer","mode":"answer","model":{"condition":false},"prompt":"Question: Push to main?\\nAnswer: fine, then push it"}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-answer allow Bash '{"command":"git push origin feat/x"}' "$CIC"
# ... the answer's record reading a condition holds (the measured 2026-12-06 answer: "if it holds for every user, then
# main; if it needs the other side's feedback, then a PR" - model and words agreed)
printf '{"at":"2026-12-06T21:11:12.000Z","session":"cls-answer","mode":"answer","model":{"condition":true},"prompt":"Question: Push to main?\\nAnswer: fine, then push it"}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-answer block Bash '{"command":"git push origin feat/x"}' "$CIC"
# ... a dialog with two questions: waived only when each answer's own record reads no condition (2026-12-17)
mk "$T/cls-two.jsonl" '"run the scan"' 0 ''
printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_q3","name":"AskUserQuestion","input":{}}]}}\n' >> "$T/cls-two.jsonl"
printf '{"timestamp":"2026-12-06T21:11:09.000Z","toolUseResult":{"questions":[{"question":"Scan?"},{"question":"Push to main?"}],"answers":{"Scan?":"yes","Push to main?":"fine, then push it"},"annotations":{}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_q3","content":"The user answered: \\"Scan?\\"=\\"yes\\", \\"Push to main?\\"=\\"fine, then push it\\"."}]}}\n' >> "$T/cls-two.jsonl"
r2() { printf '{"at":"2026-12-06T21:11:12.000Z","session":"cls-two","mode":"answer","model":{"condition":%s},"prompt":"%s"}\n' "$2" "$1"; }
r2 'Question: Scan?\nAnswer: yes' false > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-two block Bash '{"command":"git push origin feat/x"}' "$CIC"
r2 'Question: Push to main?\nAnswer: fine, then push it' false >> "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-two allow Bash '{"command":"git push origin feat/x"}' "$CIC"
{ r2 'Question: Scan?\nAnswer: yes' false; r2 'Question: Push to main?\nAnswer: fine, then push it' true; } > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-two block Bash '{"command":"git push origin feat/x"}' "$CIC"
# ... a PROMPT record with the same text does not waive an answer, and an answer record does not waive a typed prompt
printf '{"at":"2026-12-06T21:11:12.000Z","session":"cls-answer","mode":"hook","model":{"condition":false},"prompt":"Question: Push to main?\\nAnswer: fine, then push it"}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-answer block Bash '{"command":"git push origin feat/x"}' "$CIC"
printf '{"at":"2026-11-26T09:00:03.000Z","session":"cls-then","mode":"answer","model":{"condition":false},"prompt":"Fine, then the core needs a fix."}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-then block Workflow '{"name":"x"}' "$CIC"
# Fixture cases for core/scripts/test-conditional-order-gate.sh (insert before the final `echo` summary).
# Draft from docs/research/conditional-order-holds-2026-12-04 (replay of 24 holds 2026-11-27..12-03).

# --- a marker written as a comment IN an earlier call of the same turn counts for the turn (replay: 5 of 14 holds of
# the current gate were repeats on a prompt whose marker the agent had already written into an earlier command)
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"message":{"role":"user","content":"keine app tests mehr heute, tests auf morgen verschieben, dann weiter pushen"}}\n'
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git push # CONDITION-NONE: the condition binds the tests only, not this push"}}]}}\n'
  printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}\n'
} > "$T/marker-earlier-call.jsonl"
run_case marker-earlier-call allow Bash '{"command":"git push"}'
# negative control: the same turn without the earlier marker still holds
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"message":{"role":"user","content":"keine app tests mehr heute, tests auf morgen verschieben, dann weiter pushen"}}\n'
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git status"}}]}}\n'
  printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}\n'
} > "$T/marker-none-earlier.jsonl"
run_case marker-none-earlier block Bash '{"command":"git push"}'
# a marker of the PREVIOUS turn does not carry into a new operator message
{
  printf '{"message":{"role":"user","content":"dann push"}}\n'
  printf '{"message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git push # CONDITION-NONE: dann is a conclusion here, no event"}}]}}\n'
  printf '{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}\n'
  printf '{"message":{"role":"user","content":"erst CI gruen, dann mergen"}}\n'
} > "$T/marker-old-turn.jsonl"
run_case marker-old-turn block Bash '{"command":"gh pr merge 5"}'

# --- the harness frame of /goal is no operator order (replay: 2 holds on "then" of "Briefly acknowledge the goal, then
# immediately start"); it opens a turn and names no condition
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"isMeta":true,"message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: \\"build the case\\". Briefly acknowledge the goal, then immediately start (or continue) working toward it."}}\n'
} > "$T/goal-frame.jsonl"
run_case goal-frame allow Bash '{"command":"git push"}'
# control: an operator prompt with a condition after the frame still holds
{
  printf '{"isMeta":true,"message":{"role":"user","content":"A session-scoped Stop hook is now active with condition: \\"build the case\\". Briefly acknowledge the goal, then immediately start."}}\n'
  printf '{"message":{"role":"user","content":"erst CI gruen, dann mergen"}}\n'
} > "$T/goal-frame-then-prompt.jsonl"
run_case goal-frame-then-prompt block Bash '{"command":"gh pr merge 5"}'

# --- the prompt's own record written a moment BEFORE the transcript's user record (replay 2026-12-03 17:26: record
# 0.8 s earlier, prompt over 160 characters - intentExact's forward window missed it, the backward one is only for
# prompts under 160 characters)
# (English: the classifier fixture dir carries no instance language data)
LONGDANN="also make sure the scope of a session may change midway when there is real need; the AI may propose it. then the proposal should come to switch the mode or to start an additional session"
{
  printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-03T16:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$LONGDANN")"
} > "$T/cls-lead.jsonl"
printf '{"at":"2026-12-03T15:59:59.200Z","session":"cls-lead","mode":"hook","model":{"condition":false},"prompt":%s}\n' "$(js "${LONGDANN:0:160}")" > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-lead allow Workflow '{"name":"x"}' "$CIC"
# control: the same record 20 s earlier is outside the lead and does not waive (P8 stays closed)
printf '{"at":"2026-12-03T15:59:40.000Z","session":"cls-lead","mode":"hook","model":{"condition":false},"prompt":%s}\n' "$(js "${LONGDANN:0:160}")" > "$CIC/.claude-state/intent-classifier.jsonl"
run_case cls-lead block Workflow '{"name":"x"}' "$CIC"

# --- the classifier's condition_action names the steps the condition holds back (replay 2026-12-12, macOS instance:
# 38 of 50 holds in 14 days passed by CONDITION-NONE; the condition bound a session close, a train cut, a test - the
# gate held a shared-memory push). A shell call in none of the listed classes passes; Agent and Workflow hold as before.
cls_rec() { # $1 session, $2 model json, $3 prompt
  printf '{"at":"2026-12-12T10:00:03.000Z","session":"%s","mode":"hook","model":%s,"prompt":%s}\n' "$1" "$2" "$(js "$3")" > "$CIC/.claude-state/intent-classifier.jsonl"
}
CLOSE="close the session once everything on blender and vectorworks is handled"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$CLOSE")"; } > "$T/act-close.jsonl"
cls_rec act-close '{"condition":true,"condition_action":[]}' "$CLOSE"
run_case act-close allow Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"
# ... the same prompt, a record without the list (an older classifier) or with null (the model left it out): words decide
cls_rec act-close '{"condition":true}' "$CLOSE"
run_case act-close block Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"
cls_rec act-close '{"condition":true,"condition_action":null}' "$CLOSE"
run_case act-close block Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"
# ... an Agent or Workflow run is held as before, whatever the list says
cls_rec act-close '{"condition":true,"condition_action":[]}' "$CLOSE"
run_case act-close block Workflow '{"name":"x"}' "$CIC"
# the true catch: "merge it once CI is green" holds the merge, releases an unrelated push
MERGE="merge it once CI is green"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$MERGE")"; } > "$T/act-merge.jsonl"
cls_rec act-merge '{"condition":true,"condition_action":["merge"]}' "$MERGE"
run_case act-merge block Bash '{"command":"gh pr merge 12 --merge"}' "$CIC"
run_case act-merge allow Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"
# a classifier-only condition (no word) with a list: a tag push is the release it binds, a plain push is not
TAGP="Nach #217 und #195 Tag und Pin"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$TAGP")"; } > "$T/act-tag.jsonl"
cls_rec act-tag '{"condition":true,"condition_action":["release"]}' "$TAGP"
run_case act-tag block Bash '{"command":"git push origin v2.1.15"}' "$CIC"
run_case act-tag allow Bash '{"command":"git push origin feat/x"}' "$CIC"
# ... the forms release.sh uses: a refs/tags/ refspec and --follow-tags (review of #1021 at ca2cb61, macOS instance)
run_case act-tag block Bash '{"command":"git push origin refs/tags/v2.1.15"}' "$CIC"
run_case act-tag block Bash '{"command":"git push --follow-tags origin main"}' "$CIC"
run_case act-tag block Bash '{"command":"git push origin --tags"}' "$CIC"
# ... a quoted tag name, the usual PowerShell form and a common Bash one (delta review of #1021 at 152a97bf, Windows instance)
run_case act-tag block Bash '{"command":"git push origin \"v2.1.15\""}' "$CIC"
run_case act-tag block Bash '{"command":"git push origin '"'"'v2.1.15'"'"'"}' "$CIC"
run_case act-tag block PowerShell '{"command":"git push origin \"v2.1.15\""}' "$CIC"
run_case act-tag block Bash '{"command":"git push origin HEAD:v2.1.15"}' "$CIC"
run_case act-tag allow Bash '{"command":"git push origin feat/v2-fix"}' "$CIC"
# a class name without a reader in this file holds (never released on a guess)
cls_rec act-tag '{"condition":true,"condition_action":["deploy"]}' "$TAGP"
run_case act-tag block Bash '{"command":"git push origin feat/x"}' "$CIC"
# the list never releases the step the condition's own words name: "push it" with a list ["merge"] holds the push
PUSHW="once CI is green, push it"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$PUSHW")"; } > "$T/act-pushw.jsonl"
cls_rec act-pushw '{"condition":true,"condition_action":["merge"]}' "$PUSHW"
run_case act-pushw block Bash '{"command":"git push origin feat/x"}' "$CIC"
cls_rec act-pushw '{"condition":true,"condition_action":[]}' "$PUSHW"
run_case act-pushw block Bash '{"command":"git push origin feat/x"}' "$CIC"
run_case act-pushw allow Bash '{"command":"gh pr merge 12 --merge"}' "$CIC"
# a gh write the class regexes do not read counts for every GitHub class named (never released on a guess)
cls_rec act-tag '{"condition":true,"condition_action":["pr"]}' "$TAGP"
run_case act-tag block Bash '{"command":"gh repo edit --description x"}' "$CIC"
# a record of ANOTHER prompt carries no list for this one: the words decide
cls_rec act-merge '{"condition":true,"condition_action":[]}' "something else entirely"
run_case act-merge block Bash '{"command":"gh pr merge 12 --merge"}' "$CIC"

# --- deep review of train/next e654e413 (macOS instance): outward steps #1021 and #1038 let through
dr() { # $1 session, $2 prompt, $3 model json or "" (no record), $4 command json, $5 block|allow
  { printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
    printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$2")"; } > "$T/$1.jsonl"
  if [ -n "$3" ]; then cls_rec "$1" "$3" "$2"; else rm -f "$CIC/.claude-state/intent-classifier.jsonl"; fi
  run_case "$1" "$5" Bash "$4" "$CIC"
}
REL='{"condition":true,"condition_action":["release"]}'; MRG='{"condition":true,"condition_action":["merge"]}'
NIL='{"condition":true,"condition_action":[]}'
# a tag push whose ref is a variable or stands on a continued line, and the forms that carry tags without naming one
dr dr-tag-var "$TAGP" "$REL" '{"command":"git push origin \"$TAG\""}' block
dr dr-tag-var-v "$TAGP" "$REL" '{"command":"git push origin v${V}"}' block
dr dr-tag-var-quoted-v "$TAGP" "$REL" '{"command":"V=2.1.15; git push origin \"v$V\""}' block
dr dr-tag-word-var "$TAGP" "$REL" '{"command":"git push origin tag \"$TAG\""}' block
dr dr-tag-cont "$TAGP" "$REL" '{"command":"git push origin \\\n  v2.1.15"}' block
dr dr-follow-cont "$TAGP" "$REL" '{"command":"git push \\\n  --follow-tags origin main"}' block
dr dr-mirror "$TAGP" "$REL" '{"command":"git push --mirror origin"}' block
dr dr-follow-config "$TAGP" "$REL" '{"command":"git -c push.followTags=true push origin main"}' block
dr dr-tag-prefixed "$TAGP" "$REL" '{"command":"git push origin core-v2.1.15"}' block
# controls: a variable outside the push's own arguments, and a plain branch, are no release
dr dr-var-outside "$TAGP" "$REL" '{"command":"git -C \"$REPO\" push origin feat/x; echo rc=$?"}' allow
dr dr-var-echo "$TAGP" "$REL" '{"command":"git commit -q -F m.txt && git push -q -u origin feat/x; echo \"push=$?\"; echo \"push $?\""}' allow
# a branch pushed onto main is a merge without a PR; a bare push of main is not told from a commit
# a comment that ends in a backtick or backslash continues nothing: the next line stays a command of its own
dr dr-comment-tick "$TAGP" "$MRG" '{"command":"# see `x`\ngh api -X PUT repos/o/r/pulls/12/merge"}' block
dr dr-comment-tick-release "$TAGP" "$REL" '{"command":"# see `x`\ngh.exe release create v2"}' block
dr dr-comment-backslash "$TAGP" "$MRG" '{"command":"# path C:\\\ngh api -X PUT repos/o/r/pulls/12/merge"}' block
dr dr-merge-refspec "$TAGP" "$MRG" '{"command":"git push origin staging:main"}' block
dr dr-merge-bare-main "$TAGP" "$MRG" '{"command":"git push origin main"}' allow
# the list never outvotes a condition sentence: one behind a particle sentence, or one that says to wait
dr dr-second-push "That looks better then. Once CI is green, push it." "$MRG" '{"command":"git push origin feat/x"}' block
dr dr-second-merge "That looks better then. Once CI is green, merge it." "$NIL" '{"command":"gh pr merge 12 --merge"}' block
dr dr-second-other "That looks better then. Once CI is green, merge it." "$MRG" '{"command":"git push origin feat/x"}' allow
dr dr-wait-empty "then wait until I am back" "$NIL" '{"command":"git push origin feat/x"}' block
dr dr-hold-off-empty "Hold off until I am back, then go on." "$NIL" '{"command":"gh release create v2"}' block
dr dr-particle-empty "that would look better aligned then" "$NIL" '{"command":"git push origin feat/x"}' allow
# ... but a wait word in a message whose condition only the classifier read is not that condition (replay 2026-12-17)
dr dr-wait-elsewhere "Nach #217 und #195 weiter, the others wait" "$NIL" '{"command":"git push origin feat/x"}' allow
# a delegated decision without a record: the sentence names no step, the event is the other one's answer
dr dr-clear-with "clear it with Alex first" "" '{"command":"gh pr merge 12 --merge"}' block
dr dr-ask-first "ask Alex first" "" '{"command":"gh pr merge 12 --merge"}' block
dr dr-decides "Alex decides" "" '{"command":"gh release create v2"}' block
dr dr-up-to "that is up to Alex to decide" "" '{"command":"gh pr merge 12 --merge"}' block
# the looser record (no prompt text kept) that reads a condition confirms a sentence naming no step; without it: released
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":"then it holds"}}\n'; } > "$T/dr-loose.jsonl"
printf '{"at":"2026-12-12T10:00:03.000Z","session":"dr-loose","mode":"hook","model":{"condition":true}}\n' > "$CIC/.claude-state/intent-classifier.jsonl"
run_case dr-loose block Bash '{"command":"gh release create v2"}' "$CIC"
rm -f "$CIC/.claude-state/intent-classifier.jsonl"
run_case dr-loose allow Bash '{"command":"gh release create v2"}' "$CIC"

# --- the record keeps the RAW first 160 characters; a long prompt with a whitespace run in its head met its own record
# only after folding both the same way (2026-12-12: a 764-character answer, its record read no condition, a push held)
WS="Should the other brain switch the reply classifier on too?   It costs one model call per turn end,  measured at under a cent.
Yes, both test it and evaluate it afterwards, then we decide together"
[ "${#WS}" -gt 160 ] || bad "fixture: the whitespace prompt must pass 160 characters (${#WS})"
{ printf '{"message":{"role":"user","content":"earlier prompt"}}\n'
  printf '{"timestamp":"2026-12-12T10:00:00.000Z","message":{"role":"user","content":%s}}\n' "$(js "$WS")"; } > "$T/cls-ws.jsonl"
cls_rec cls-ws '{"condition":false}' "${WS:0:160}"
run_case cls-ws allow Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"
# control: the same record holding a condition still holds
cls_rec cls-ws '{"condition":true}' "${WS:0:160}"
run_case cls-ws block Bash '{"command":"git -C /x/brain-shared-memory push"}' "$CIC"

echo
fixture_end
