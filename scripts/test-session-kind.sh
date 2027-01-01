#!/usr/bin/env bash
# covers: session-kind
# Fixture test for helpers/session-kind.cjs - every branch, both directions.
# Must: silent without the brain's data, on bad data, on a peer message or a notification; at the first prompt ask the
# kind FIRST (both kinds, none recommended) and then the topic within that kind (the brain's topics, none built in);
# ask only the topic when a launcher set the kind; ask nothing when both are set, after the first prompt, once asked,
# or with ask:false; take the kind from the launcher (name, label or a brain word) or the FIRST answer, never a later
# one; a topic answer that is a question counts not; give the kind's context and start files once per session; append
# the brain's text, never double a verbatim copy; add a kind only the brain names; show/tag/context for a status line.
# Usage: bash scripts/test-session-kind.sh (exit 0 = pass)
set -u
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, RESULT line (fixture-lib.sh)
need_subject H helpers/session-kind.cjs
need_subject TPL templates/rules-instance/session-kinds.json
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
has()  { case "$2" in *"$3"*) ok "$1";; *) bad "$1: $2";; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: $2";; *) ok "$1";; esac; }

P="$T/brain"; mkdir -p "$P/.claude/rules" "$P/docs/works"
echo x > "$P/docs/works/river-light.md"; echo x > "$P/docs/map.md"
export CLAUDE_PROJECT_DIR="$(native "$P")"
unset CLAUDE_SESSION_KIND CLAUDE_SESSION_TOPIC
TP="$T/s1.jsonl"; : > "$TP"
raw() { # raw <prompt> [transcript]: what the hook prints
  local tp="${2:-$TP}"
  node -e 'process.stdout.write(JSON.stringify({prompt:process.argv[1],transcript_path:process.argv[2],session_id:"x"}))' "$1" "$(native "$tp")" | node "$H" prompt
}
# say: the text the session gets of it, also when a name travels with it
say() { raw "$@" | node -e 'let b="";process.stdin.on("data",(c)=>b+=c).on("end",()=>{let t=b;try{t=JSON.parse(b).hookSpecificOutput.additionalContext||""}catch(e){}process.stdout.write(t)})'; }
fresh() { rm -rf "$P/.claude-state"; : > "$TP"; }
inst() { printf '%s' "$1" > "$P/.claude/rules/session-kinds.json"; }
answer() { # answer <transcript> <header> <answer>
  node -e 'const [h,a]=process.argv.slice(1);const q="Q "+h;console.log(JSON.stringify({type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"t1",name:"AskUserQuestion",input:{questions:[{header:h,question:q}]}}]}}));console.log(JSON.stringify({type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:"t1",content:"ok"}]},toolUseResult:{questions:[{header:h,question:q}],answers:{[q]:a}}}))' "$2" "$3" >> "$1"
}

# --- opt-in: no brain data = silent, even with a launcher value
out="$(CLAUDE_SESSION_KIND=technical say 'hello')"
[ -z "$out" ] && ok "no brain data, silent" || bad "no brain data touched: $out"
inst 'not json'
out="$(say 'hello')"
[ -z "$out" ] && ok "bad brain data, silent" || bad "bad data touched: $out"

# --- the template copied verbatim
cp "$TPL" "$P/.claude/rules/session-kinds.json"; fresh
out="$(say 'hello')"
has "first prompt asks the kind" "$out" 'headed "Session kind"'
has "kind question offers Creative" "$out" '"Creative"'
has "kind question offers Technical" "$out" '"Technical"'
has "kind first, then topic within it" "$out" 'After the answer, ask a question headed "Topic"'
has "no topic built in: free answer" "$out" 'a free answer (this kind lists no topics)'
has "names the context command" "$out" 'context --transcript'
hasnt "no kind marked as recommended" "$out" '(Recommended)'
hasnt "no context before the kind is known" "$out" 'The subject is the'

# kind from the first answer, later answer ignored; context once, not doubled from a verbatim copy
answer "$TP" "Session kind" "Creative"
answer "$TP" "Session kind" "Technical"
st="$(node "$H" show --transcript "$(native "$TP")")"
has "first answer sets the kind" "$st" '"kind":"creative"'
has "source is the answer" "$st" '"kind_source":"answer"'
out="$(node "$H" context --transcript "$(native "$TP")")"
has "context command gives the creative text" "$out" 'The subject is the EFFECT'
has "context carries the handover loop" "$out" 'HANDOVER LOOP'
rest="${out#*The subject is the EFFECT}"
case "$rest" in *'The subject is the EFFECT'*) bad "verbatim template copy doubled the text";; *) ok "verbatim template copy does not double the text";; esac
out="$(node "$H" context --transcript "$(native "$TP")")"
[ -z "$out" ] && ok "context given once per session" || bad "context repeated: $out"
out="$(say 'next prompt')"
hasnt "prompt hook does not repeat the context" "$out" 'EFFECT'
# topic answer that is a question does not count; a few words do
answer "$TP" "Topic" "is this the topic question?"
st="$(node "$H" show --transcript "$(native "$TP")")"
has "a question is no topic" "$st" '"topic":null'
answer "$TP" "Topic" "River light"
st="$(node "$H" tag --transcript "$(native "$TP")")"
[ "$st" = "Creative: River light" ] && ok "tag shows kind: topic" || bad "tag: $st"

# --- not the first prompt: no question
fresh
printf '%s\n' '{"type":"user","message":{"role":"user","content":"an earlier prompt"}}' >> "$TP"
out="$(say 'second')"
[ -z "$out" ] && ok "after the first prompt nothing is asked" || bad "asked late: $out"
# --- already asked: no question
fresh
node -e 'console.log(JSON.stringify({type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:"a",name:"AskUserQuestion",input:{questions:[{header:"Session kind",question:"q"}]}}]}}))' >> "$TP"
out="$(say 'hello')"
[ -z "$out" ] && ok "asked once, never twice" || bad "asked again: $out"

# --- peer message and notification: silent
fresh
out="$(say '<cross-session-message from="peer">which kind?</cross-session-message>')"
[ -z "$out" ] && ok "peer message, silent" || bad "peer touched: $out"
out="$(say '<task-notification><summary>done</summary></task-notification>')"
[ -z "$out" ] && ok "notification, silent" || bad "notification touched: $out"

# --- launcher: kind only -> topic asked within that kind, context given at once
fresh
out="$(CLAUDE_SESSION_KIND=tech say 'hello')"
has "launcher word sets the kind" "$out" 'SESSION KIND Technical'
has "launcher kind: only the topic is asked" "$out" 'SESSION TOPIC: the session'"'"'s kind is Technical'
hasnt "launcher kind: the kind is not asked" "$out" 'headed "Session kind"'
printf '%s\n' '{"type":"user","message":{"role":"user","content":"hello"}}' >> "$TP"   # the harness has written prompt 1
out="$(CLAUDE_SESSION_KIND=tech say 'again')"
[ -z "$out" ] && ok "launcher context once per session" || bad "repeated: $out"

# --- brain data: own words, topics, start files, appended text, own kind, ask:false
inst '{"kinds":{"creative":{"words":["kreativ"],"topics":["river light","core"],"start_files":["docs/map.md","docs/works/{topic}"],"context":"BRAIN-ADDITION."},"technical":{"topics":["network"]},"research":{"label":"Research","summary":"reads sources"}}}'
fresh
out="$(say 'hello')"
has "brain kind added to the question" "$out" '"Research" (reads sources)'
has "topics listed per kind" "$out" 'Creative: options "river light", "core", plus a free answer'
has "the other kind's topics" "$out" 'Technical: options "network", plus a free answer'
fresh
out="$(CLAUDE_SESSION_KIND=kreativ CLAUDE_SESSION_TOPIC='river light' say 'hello')"
hasnt "launcher kind and topic: nothing asked" "$out" 'SESSION TOPIC'
has "brain word sets the kind" "$out" 'SESSION KIND Creative'
has "brain text appended to the core text" "$out" 'BRAIN-ADDITION.'
has "start files: plain file" "$out" 'docs/map.md'
has "start files: topic file found" "$out" 'docs/works/river-light.md'
fresh
out="$(CLAUDE_SESSION_KIND=Creative CLAUDE_SESSION_TOPIC='ocean' say 'hello')"
has "label sets the kind" "$out" 'SESSION KIND Creative'
has "missing topic file is named" "$out" 'no file for topic "ocean"'
# start files wait for the topic, then come once
fresh
out="$(CLAUDE_SESSION_KIND=creative say 'hello')"
hasnt "start files wait while the topic is unknown" "$out" 'docs/map.md'
answer "$TP" "Topic" "river light"
out="$(CLAUDE_SESSION_KIND=creative node "$H" context --transcript "$(native "$TP")")"
has "start files once the topic is answered" "$out" 'docs/works/river-light.md'
hasnt "context not repeated with the files" "$out" 'SESSION KIND'
# unknown launcher word: falls back to asking the kind
fresh
out="$(CLAUDE_SESSION_KIND=banana say 'hello')"
has "unknown launcher word: kind is asked" "$out" 'headed "Session kind"'
# ask:false: launcher only
inst '{"ask":false}'
fresh
out="$(say 'hello')"
[ -z "$out" ] && ok "ask:false, nothing asked" || bad "asked with ask:false: $out"
out="$(CLAUDE_SESSION_KIND=technical say 'hello')"
has "ask:false still gives the launcher kind's context" "$out" 'SESSION KIND Technical'
# ask:false + headers of the brain's OWN start question: the core asks nothing and reads kind and topic from the brain's
# answers, so one start never asks the topic twice (two carriers asked it, 2026-12-12)
inst '{"ask":false,"kind_header":"Kind","topic_header":"Mode"}'
fresh
out="$(say 'hello')"
[ -z "$out" ] && ok "brain asks: the core asks nothing" || bad "core asked beside the brain: $out"
answer "$TP" "Mode" "river light"
answer "$TP" "Kind" "Technical"
st="$(node "$H" show --transcript "$(native "$TP")")"
has "brain asks: topic read from the brain's question" "$st" '"topic":"river light"'
has "brain asks: kind read from the brain's question" "$st" '"kind":"technical"'
fresh
answer "$TP" "Topic" "ocean"
st="$(node "$H" show --transcript "$(native "$TP")")"
has "negative control: the core header is not read once the brain names its own" "$st" '"topic":null'

# --- 2026-12-21: a session that has everything reads its transcript no more (it was read in full at every prompt)
printf '%s\n' 'const fs=require("fs"),r=fs.readFileSync;fs.readFileSync=function(p,...a){if(String(p).endsWith("s1.jsonl"))fs.appendFileSync(process.env.READS,"r");return r.call(fs,p,...a)}' > "$T/count.cjs"
READS="$(native "$T/reads")"; export READS
reads() { : > "$T/reads"; NODE_OPTIONS="${NODE_OPTIONS:+$NODE_OPTIONS }--require $(native "$T/count.cjs")" say "$1" >/dev/null; wc -c < "$T/reads" | tr -d ' '; }
inst '{"ask":false}'; fresh
answer "$TP" "Session kind" "Technical"; answer "$TP" "Topic" "ocean"
n="$(reads 'one')"; [ "$n" -ge 1 ] && ok "the prompt that gives the context reads the transcript ($n)" || bad "first prompt read it $n times"
n="$(reads 'two')"; [ "$n" = 0 ] && ok "the next prompt does not" || bad "second prompt read it $n times"
inst '{"ask":true}'
n="$(reads 'three')"; [ "$n" = 0 ] && ok "nor with asking on, which the set-up leaves on: a question comes at the first prompt only" || bad "ask on: read it $n times"

# --- 2026-12-31: a session started without the launcher gets the name the launcher would give, once
title() { raw "$@" | node -e 'let b="";process.stdin.on("data",(c)=>b+=c).on("end",()=>{let o={};try{o=JSON.parse(b).hookSpecificOutput}catch(e){}process.stdout.write(`${o.sessionTitle||""}|${/SESSION KIND/.test(o.additionalContext||"")}|${/SESSION KIND/.test(b)}`)})'; }
export CLAUDE_CONFIG_DIR="$(native "$T/cfg")" SESSION_AREAS_ALIVE='11'; mkdir -p "$T/cfg/sessions"
inst '{"ask":true,"projects":{"river-light":{"label":"River Light","words":["river"]}}}'; fresh
out="$(raw 'hello')"; hasnt "name: none while the kind is asked" "$out" 'sessionTitle'
answer "$TP" "Session kind" "Creative"; answer "$TP" "Topic" "river"
t="$(title 'next')"; [ "$t" = 'creative-river-light|true|true' ] && ok "name: kind and project, with the kind's text beside it" || bad "name: $t"
t="$(title 'more')"; [ "$t" = '|false|false' ] && ok "name: set once, a later /rename stays" || bad "named again: $t"
fresh; t="$(CLAUDE_SESSION_KIND=technical title 'hello')"; case "$t" in '|'*) ok "name: waits while the topic is asked";; *) bad "named early: $t";; esac
inst '{"ask":false}'; fresh
t="$(CLAUDE_SESSION_KIND=technical title 'hello')"; [ "$t" = 'technical-general|true|true' ] && ok "name: no project is the general area" || bad "general: $t"
fresh; printf '%s' '{"pid":11,"sessionId":"other","name":"technical-general"}' > "$T/cfg/sessions/11.json"
t="$(CLAUDE_SESSION_KIND=technical title 'hello')"; [ "$t" = 'technical-general-2|true|true' ] && ok "name: a running session's name is not taken twice" || bad "taken: $t"
fresh
out="$(node -e 'process.stdout.write(JSON.stringify({prompt:"hello",session_title:"mine",transcript_path:process.argv[1],session_id:"x"}))' "$(native "$TP")" | CLAUDE_SESSION_KIND=technical node "$H" prompt)"
hasnt "name: a session that has one keeps it" "$out" 'sessionTitle'; has "... and still gets its text" "$out" 'SESSION KIND Technical'
for s in user hook; do
  fresh; printf '%s' '{"pid":11,"sessionId":"s1","name":"stage-desk","nameSource":"'"$s"'"}' > "$T/cfg/sessions/11.json"
  t="$(CLAUDE_SESSION_KIND=technical title 'hello')"; [ "$t" = '|false|true' ] && ok "name: one given by $s stays, though the prompt does not carry it" || bad "renamed ($s): $t"
done
fresh; printf '%s' '{"pid":11,"sessionId":"s1","name":"brain-7a","nameSource":"derived"}' > "$T/cfg/sessions/11.json"
t="$(CLAUDE_SESSION_KIND=technical title 'hello')"; [ "$t" = 'technical-general|true|true' ] && ok "name: the harness's own is replaced (control)" || bad "derived: $t"
rm -f "$T/cfg/sessions/11.json"
fresh; mkdir -p "$P/.claude-state/session-kind"; printf '%s' '{"launched":"2026-01-01","kind":"technical","name":"technical-general"}' > "$P/.claude-state/session-kind/s1.json"
out="$(raw 'hello')"; hasnt "name: the launcher's session has one already" "$out" 'sessionTitle'

fixture_end
