#!/usr/bin/env bash
# covers: foreign-entry-gate
# Fixture for helpers/foreign-entry-gate.cjs - both directions, plus inert without data.
# Usage: bash scripts/test-foreign-entry-gate.sh   (exit 0 = all pass)
set -u
G="$(cd "$(dirname "$0")/../helpers" && pwd)/foreign-entry-gate.cjs"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
# OS-3/OS-19: node opens these paths; a Git-Bash /tmp path would not resolve on Windows.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }

R="$T/repo"
mkdir -p "$R/docs/maintenance" "$R/.claude/rules"
printf '%s\n' '{"files": ["docs/maintenance/carrier-register.md", "docs/maintenance/session-log.md"], "id_pattern": "^id:\\s*(\\S+)", "file_patterns": {"docs/maintenance/session-log.md": "\\b(?:[Ss]ession|[Mm]ain session \\S+) \\(?([0-9a-f]{8})\\b"}}' > "$R/.claude/rules/foreign-entry.json"
git -C "$R" init -q
git -C "$R" config user.name t
git -C "$R" config user.email t@t
printf '# register\n\n## old\nid: old-entry\n' > "$R/docs/maintenance/carrier-register.md"
git -C "$R" add -A
git -C "$R" commit -q -m init
printf '\n## mine\nid: my-entry\n\n## theirs\nid: their-entry\n' >> "$R/docs/maintenance/carrier-register.md"

OWN="$T/own.jsonl"; ALL="$T/all.jsonl"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"printf id: my-entry >> docs/maintenance/carrier-register.md"}}]}}' > "$OWN"
cp "$OWN" "$ALL"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"their-entry seen"}]}}' >> "$ALL"

run() { # $1 transcript $2 command
  printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"transcript_path":"%s","cwd":"%s"}' "$2" "$(native "$1")" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$G"
}
C='git commit -F msg -- docs/maintenance/carrier-register.md'

out="$(run "$OWN" "$C")"
case "$out" in *"FOREIGN-ENTRY"*"their-entry"*) ok "a foreign id blocks and is named";; *) bad "foreign id not blocked: '$out'";; esac
case "$out" in *"my-entry"*) bad "own id named as foreign";; *) ok "the own id is not named";; esac

# PowerShell is a shell too (2026-11-24): the same commit through the PowerShell tool is held.
out="$(printf '{"tool_name":"PowerShell","tool_input":{"command":"%s"},"transcript_path":"%s","cwd":"%s"}' "$C" "$(native "$OWN")" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$G")"
case "$out" in *"FOREIGN-ENTRY"*"their-entry"*) ok "the same commit through PowerShell blocks";; *) bad "PowerShell commit passed: '$out'";; esac

out="$(run "$ALL" "$C")"
[ -z "$out" ] && ok "every added id seen in the transcript passes" || bad "seen ids blocked: '$out'"

out="$(run "$OWN" "$C # FOREIGN-ENTRY-OK: owner asked")"
[ -z "$out" ] && ok "the escape passes" || bad "escape blocked: '$out'"

out="$(run "$OWN" "git commit -F msg -- docs/other.md")"
[ -z "$out" ] && ok "a commit not naming the watched file passes" || bad "unrelated commit blocked: '$out'"

# a line added INSIDE an entry that stood at HEAD (2026-11-28: one session added a "repeat ..." line under an old id
# with the Edit tool; another session's close commit carried it, since only added id lines were checked)
R3="$T/repo3"
mkdir -p "$R3/docs/maintenance" "$R3/.claude/rules"
cp "$R/.claude/rules/foreign-entry.json" "$R3/.claude/rules/"
git -C "$R3" init -q; git -C "$R3" config user.name t; git -C "$R3" config user.email t@t
printf '# register\n\n## old\nid: old-entry\neffect: held once\n\n## later\nid: later-entry\n' > "$R3/docs/maintenance/carrier-register.md"
git -C "$R3" add -A; git -C "$R3" commit -q -m init
printf '# register\n\n## old\nid: old-entry\neffect: held once\nrepeat 2026-11-28: Windows review reopened the finding\n\n## later\nid: later-entry\n\n## fresh\nid: fresh-entry\nwhy: something entirely different\n' > "$R3/docs/maintenance/carrier-register.md"
C3='git commit -F msg -- docs/maintenance/carrier-register.md'
WROTE="$T/wrote.jsonl"; PEER="$T/peer.jsonl"; BUILT="$T/built.jsonl"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"old_string":"effect: held once","new_string":"effect: held once\nrepeat 2026-11-28: Windows review reopened the finding"}},{"type":"text","text":"fresh-entry"}]}}' > "$WROTE"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"read old-entry and later-entry, wrote fresh-entry"}]}}' > "$PEER"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"register repeat old-entry --date 2026-11-28 --note Windows review reopened the finding; fresh-entry"}}]}}' > "$BUILT"
r3() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"transcript_path":"%s","cwd":"%s"}' "$2" "$(native "$1")" "$(native "$R3")" | CLAUDE_PROJECT_DIR="$(native "$R3")" node "$G"; }
out="$(r3 "$PEER" "$C3")"
case "$out" in *"inside old-entry"*) ok "a line another session added inside an old entry blocks and is named";; *) bad "foreign line inside an old entry passed: '$out'";; esac
case "$out" in *"fresh-entry"*|*"something entirely"*) bad "the own new entry's lines named as foreign";; *) ok "the lines of an own new entry are not checked line by line";; esac
out="$(r3 "$WROTE" "$C3")"
[ -z "$out" ] && ok "the line this session wrote with the Edit tool passes" || bad "own Edit line blocked: '$out'"
out="$(r3 "$BUILT" "$C3")"
[ -z "$out" ] && ok "a line a script built from this session's arguments passes" || bad "script-built own line blocked: '$out'"

# session log: a line naming another session's id is foreign (2026-11-05: a close commit carried the main session's lines)
printf '# log\n' > "$R/docs/maintenance/session-log.md"
git -C "$R" add docs/maintenance/session-log.md; git -C "$R" commit -q -m log -- docs/maintenance/session-log.md
printf '  Session aaaa1111 (mine): done\n  Main session brain-ef (bbbb2222, other): done\n' >> "$R/docs/maintenance/session-log.md"
LOGOWN="$T/logown.jsonl"
printf '%s\n' '{"sessionId":"aaaa1111-x","message":{"role":"assistant","content":[{"type":"text","text":"x"}]}}' > "$LOGOWN"
out="$(run "$LOGOWN" 'git commit -m close -- docs/maintenance/session-log.md')"
case "$out" in *"bbbb2222"*) ok "a session-log line of another session blocks and is named";; *) bad "foreign session line not blocked: '$out'";; esac
case "$out" in *"aaaa1111"*) bad "own session id named as foreign";; *) ok "the own session's line is not named";; esac

# `git -C <repo> commit` from a cwd outside the repo (Windows review of #620, 2026-11-20: passed silently),
# unquoted and quoted, in a repo whose path has a space
SP="$T/brain with space"
mkdir -p "$SP/docs/maintenance" "$SP/.claude/rules"
cp "$R/.claude/rules/foreign-entry.json" "$SP/.claude/rules/"
git -C "$SP" init -q; git -C "$SP" config user.name t; git -C "$SP" config user.email t@t
printf '# register\n' > "$SP/docs/maintenance/carrier-register.md"
git -C "$SP" add -A; git -C "$SP" commit -q -m init
printf '\nid: my-entry\n\nid: their-entry\n' >> "$SP/docs/maintenance/carrier-register.md"
runc() { # $1 transcript $2 command $3 cwd $4 project
  node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]},transcript_path:process.argv[2],cwd:process.argv[3]}))' \
    "$2" "$(native "$1")" "$(native "$3")" | CLAUDE_PROJECT_DIR="$(native "$4")" node "$G"
}
out="$(runc "$OWN" "git -C $(native "$R") commit -m x -- docs/maintenance/carrier-register.md" "$T" "$R")"
case "$out" in *"their-entry"*) ok "git -C <repo> from a cwd outside the repo blocks";; *) bad "git -C from outside passed: '$out'";; esac
out="$(runc "$OWN" "git -C \"$(native "$SP")\" commit -m x -- docs/maintenance/carrier-register.md" "$T" "$SP")"
case "$out" in *"their-entry"*) ok "a quoted git -C path with a space blocks";; *) bad "quoted -C with space passed: '$out'";; esac
case "$out" in *"my-entry"*) bad "own id named as foreign via -C";; *) ok "the own id stays unnamed via -C";; esac

# Windows re-check of #620: `-c` before `-C`, the -C of the commit's own segment, `~`, and a -C that is no folder
out="$(runc "$OWN" "git -c user.email=a@b -C $(native "$R") commit -m x -- docs/maintenance/carrier-register.md" "$T" "$R")"
case "$out" in *"their-entry"*) ok "-c key=val before -C still finds the repo";; *) bad "-c before -C passed: '$out'";; esac
out="$(runc "$OWN" "git -C $(native "$T") status && git -C $(native "$R") commit -m x -- docs/maintenance/carrier-register.md" "$T" "$R")"
case "$out" in *"their-entry"*) ok "the -C of the commit's segment wins over an earlier one";; *) bad "first -C of a chain won: '$out'";; esac
H="$T/home"; mkdir -p "$H"; ln -s "$R" "$H/repo" 2>/dev/null || cp -R "$R" "$H/repo"
out="$(node -e 'process.stdout.write(JSON.stringify({tool_name:"Bash",tool_input:{command:process.argv[1]},transcript_path:process.argv[2],cwd:process.argv[3]}))' \
  "git -C ~/repo commit -m x -- docs/maintenance/carrier-register.md" "$(native "$OWN")" "$(native "$T")" \
  | HOME="$(native "$H")" USERPROFILE="$(native "$H")" CLAUDE_PROJECT_DIR="$(native "$R")" node "$G")"
case "$out" in *"their-entry"*) ok "a ~ path in -C is the home folder";; *) bad "~ path passed: '$out'";; esac
out="$(runc "$OWN" "git -C /no/such/dir commit -m x -- docs/maintenance/carrier-register.md" "$R" "$R")"
case "$out" in *"their-entry"*) ok "a -C that is no folder falls back to the cwd";; *) bad "unresolvable -C passed: '$out'";; esac

# no data file: inert (a brain that has not named its append files)
# a sub-agent's own write (2026-12-08): its calls land in <session>/subagents/agent-<id>.jsonl, not in the session
# transcript the hook gets; a line it wrote through a script (fall-register.py set) and commits in its next call is its own
SESS="$T/sess.jsonl"; printf '%s\n' '{"message":{"role":"user","content":"start an agent"}}' > "$SESS"
mkdir -p "$T/sess/subagents"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"python3 scripts/fall-register.py set --id their-entry --field carrier --value x"}}]}}' > "$T/sess/subagents/agent-abc123.jsonl"
asub() { # $1 agent id, $2 command
  printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"transcript_path":"%s","agent_id":"%s","cwd":"%s"}' "$2" "$(native "$SESS")" "$1" "$(native "$R")" | CLAUDE_PROJECT_DIR="$(native "$R")" node "$G"
}
out="$(asub abc123 "$C")"
case "$out" in *"their-entry"*) bad "a sub-agent's own entry held as foreign: '$out'";; *) ok "an entry the sub-agent wrote itself is its own";; esac
case "$out" in *"my-entry"*) ok "an entry neither the session nor the agent saw is still held";; *) bad "unseen entry passed for a sub-agent: '$out'";; esac
out="$(asub nosuch "$C")"
case "$out" in *"their-entry"*) ok "without the agent's transcript its entry is held (control)";; *) bad "missing agent transcript passed: '$out'";; esac

rm -f "$R/.claude/rules/foreign-entry.json"
out="$(run "$OWN" "$C")"
[ -z "$out" ] && ok "without foreign-entry.json the gate is inert" || bad "inert case blocked: '$out'"

[ "$fail" -eq 0 ] && echo "foreign-entry-gate: all fixtures pass" || { echo "foreign-entry-gate: FAILURES"; exit 1; }
