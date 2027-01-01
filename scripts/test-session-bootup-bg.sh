#!/usr/bin/env bash
# covers: session-bootup-bg
# Fixture for helpers/session-bootup-bg.sh, the switch in helpers/session-bootup.sh, the deliver hook in hooks/hooks.json
# and scripts/bootup-bg-report.py. Sandbox brain, a stand-in report script (BOOTUP_BG_SCRIPT) that takes two seconds; the
# default case runs the real report.
# Must: start returns before the report is done; the report arrives exactly once, whoever brings it (two prompt hooks at
# once, a prompt hook and a fetch); a child that was killed is noticed and its report built by fetch; every mix of an
# older and a newer plugin / core pin ends with the report delivered or the old way, never an error at a prompt.
set -u
unset SHARED_MEMORY_REPO SHARED_MEMORY_SELF   # the session's own shared memory is not this suite's (test-fixture-own-home.sh)
# this suite itself runs below a background start (brain-check in the child): nothing of that session may reach the cases
unset BOOTUP_BG_CHILD CLAUDE_PLUGIN_ROOT CLAUDE_CODE_ENTRYPOINT BOOTUP_BG_WAIT BOOTUP_BG_FETCH_WAIT BOOTUP_BG_LIMIT
_D="$(cd "$(dirname "$0")" && pwd)"
H="$_D/../helpers/session-bootup-bg.sh"
BOOT="$_D/../helpers/session-bootup.sh"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
fail=0; pass=0; total=0
ok()  { echo "  OK   $1"; pass=$((pass+1)); total=$((total+1)); }
bad() { echo "  FAIL $1"; fail=1; total=$((total+1)); }
has() { case "$2" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
mkdir -p "$T/brain" "$T/tr"
printf '#!/usr/bin/env bash\nsleep "${FAKE_S:-2}"\nprintf "%%s\\n" "=== BRAIN BOOTUP CHECK (x) ===" "git: branch=main uncommitted=3" "memory: 12/200 lines" "=== END BOOTUP ===" "</session-bootup>"\n' > "$T/fake-bootup.sh"
# a home of its own: the switch cases run session-bootup.sh (test-fixture-own-home.sh; its selfheal writes ~/.claude)
mkdir -p "$T/hm"; export HOME="$(native "$T/hm")" USERPROFILE="$(native "$T/hm")"
export CLAUDE_PROJECT_DIR="$(native "$T/brain")" BOOTUP_BG_SCRIPT="$T/fake-bootup.sh"
S="$T/brain/.claude-state/bootup-bg"; REC="$T/brain/.claude-state/bootup-bg.jsonl"
start()   { printf '{"session_id":"%s","source":"%s"}\n' "$1" "${2:-startup}" | bash "$H" start; }
deliver() { printf '{"session_id":"%s","prompt":"hi"}\n' "$1" | bash "$H" deliver; }
fetch()   { bash "$H" fetch "$1" </dev/null; }
await()   { local i; for i in $(seq 1 60); do [ -f "$S/$1.done" ] && return 0; sleep 1; done; return 1; }
reports() { printf '%s\n' "$1" | grep -ac 'BRAIN BOOTUP CHECK'; }
# the child and what runs below it (Git Bash has no pgrep: there the child alone, which is the one that writes .done)
kill_child() { local p k; p=$(cat "$S/$1.pid"); k=$(pgrep -P "$p" 2>/dev/null); kill -9 "$p" $k 2>/dev/null; sleep 1; }

# --- start, deliver, fetch
out=$(FAKE_S=8 start s-new)
[ ! -f "$S/s-new.done" ] && has "in the background" "$out" && ok "start returns before the report is done and says it is coming" || bad "start: '$out', $(ls "$S" 2>&1 | tr '\n' ' ')"
has "fetch s-new" "$out" && has "Answer the operator's own message now" "$out" && has "Never ask the operator" "$out" \
  && ! has "alpha" "$out" && ! has "mode question" "$out" \
  && ok "  ... orders answer first, own fetch, no message from the operator; nothing only one instance knows" || bad "start line: '$out'"
t0=$(date +%s); out=$(deliver s-new); t1=$(date +%s)
has "still being built" "$out" && [ "$(reports "$out")" = 0 ] && ok "deliver before the report is done says so and prints no report" || bad "early deliver: '$out'"
[ $((t1 - t0)) -lt 3 ] && ok "  ... and does not hold the prompt" || bad "early deliver took $((t1 - t0)) s"
has "fetch s-new" "$out" && has "Never ask the operator" "$out" && ok "  ... and names the AI's own fetch" || bad "early deliver hint: '$out'"
# without a first report every later case only waits out its limit (12 minutes, over the mutation probe's limit)
await s-new || { bad "the first report never came - the rest is not run"; echo "RESULT $pass/$total"; exit 1; }
out=$(deliver s-new)
has "memory: 12/200 lines" "$out" && has "END BOOTUP" "$out" && ok "deliver after it prints the whole report" || bad "deliver: '$out'"
out=$(deliver s-new); [ -z "$out" ] && ok "the report is delivered once" || bad "delivered twice: '$out'"
FAKE_S=8 start s-fx >/dev/null; fetch s-fx > "$T/fx.txt" 2>&1 & fpid=$!
for i in $(seq 1 6); do [ -s "$T/fx.txt" ] && break; sleep 1; done
has "not ready yet" "$(cat "$T/fx.txt")" && ok "a fetch that waits says at once that its output is not the report yet" || bad "early fetch output: '$(cat "$T/fx.txt")'"
out=$(deliver s-fx); [ -z "$out" ] && ok "a prompt while a fetch is running orders no second one" || bad "deliver during a fetch: '$out'"
wait "$fpid"; out=$(cat "$T/fx.txt")
has "memory: 12/200 lines" "$out" && has "END BOOTUP" "$out" && ok "fetch waits for the report and prints it" || bad "fetch: '$out'"
out=$(deliver s-fx); [ -z "$out" ] && ok "  ... and the next prompt does not deliver it again" || bad "fetch then deliver twice: '$out'"
FAKE_S=8 start s-fy >/dev/null; out=$(BOOTUP_BG_FETCH_WAIT=0 fetch s-fy 2>&1); rc=$?
[ "$rc" = 1 ] && has "still running" "$out" && ! grep -aq '"s-fy","event":"rebuild"' "$REC" && ok "fetch on a report whose child is alive exits 1 and builds none (control)" || bad "fetch unfinished rc=$rc: '$out'"
out=$(deliver s-other); [ -z "$out" ] && ok "a session without a background start gets nothing" || bad "foreign deliver: '$out'"
out=$(printf '%s\n' '{"session_id":"s-new","source":"compact"}' | bash "$H" start)
has "END BOOTUP" "$out" && ok "a compaction runs the old way at once" || bad "compact: '$out'"

# --- exactly once under a race: two prompt hooks at the same moment (the plugin's, and one the instance still wires)
twice=0; none=0
for i in $(seq 1 25); do
  printf '{}\n' > "$S/r$i.in"; cp "$S/s-new.out" "$S/r$i.out"; date +%s > "$S/r$i.done"
  printf '{"session":"r%s","event":"start","t":1}\n' "$i" >> "$REC"
  deliver "r$i" > "$T/a" & a=$!; deliver "r$i" > "$T/b" & b=$!; fetch "r$i" > "$T/c" & c=$!
  wait "$a" "$b" "$c"
  n=$(cat "$T/a" "$T/b" "$T/c" | grep -ac 'BRAIN BOOTUP CHECK'); [ "$n" -gt 1 ] && twice=$((twice+1)); [ "$n" = 0 ] && none=$((none+1))
done
[ "$twice$none" = 00 ] && ok "two prompt hooks and a fetch at once: one report, 25 of 25 times" || bad "race: $twice time(s) twice, $none time(s) never"

# --- the child was killed (what a harness does that ends its hook's whole process tree)
FAKE_S=30 start s-kill >/dev/null; kill_child s-kill
[ -f "$S/s-kill.done" ] && bad "the killed child still finished - the case measures nothing" || ok "the killed child left no report (control)"
out=$(deliver s-kill); has "fetch s-kill" "$out" && ok "  ... a prompt names the fetch" || bad "deliver after a kill: '$out'"
t0=$(date +%s); out=$(FAKE_S=0 BOOTUP_BG_FETCH_WAIT=20 fetch s-kill); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && has "gone without a report" "$out" && has "END BOOTUP" "$out" && [ $((t1 - t0)) -lt 10 ] \
  && ok "  ... fetch notices it, builds the report itself and says so" || bad "fetch after a kill rc=$rc, $((t1 - t0)) s: '$out'"
grep -aq '"session":"s-kill","event":"rebuild"' "$REC" && grep -aq '"session":"s-kill".*"complete":true,"by":"fetch"' "$REC" \
  && ok "  ... and the record holds the rebuild and the delivery" || bad "record after a kill: $(grep -a s-kill "$REC")"
out=$(deliver s-kill); [ -z "$out" ] && ok "  ... delivered once" || bad "delivered again after a rebuild: '$out'"

# --- three protections no case could turn red (deep read of #1314)
printf '#!/usr/bin/env bash\necho first line\nsleep "${FAKE_S:-0}"\nprintf "%%s\\n" "=== END BOOTUP ===" "</session-bootup>"\n' > "$T/talks.sh"
FAKE_S=6 BOOTUP_BG_SCRIPT="$T/talks.sh" start s-half >/dev/null
for i in 1 2 3 4; do grep -aqs 'first line' "$S"/s-half.out.* && break; sleep 1; done
grep -aqs 'first line' "$S"/s-half.out.* && [ ! -e "$S/s-half.out" ] && ok "a build under way writes beside the report, not into it" || bad "half report in place: $(ls "$S" | grep -a s-half | tr '\n' ' ')"
start s-late >/dev/null; await s-late; for i in 1 2 3 4 5; do kill -0 "$(cat "$S/s-late.pid")" 2>/dev/null || break; sleep 1; done
out=$(fetch s-late); has "END BOOTUP" "$out" && ! has "gone without a report" "$out" && ! grep -aq '"s-late","event":"rebuild"' "$REC" \
  && ok "a build that is gone because it is done is not built again" || bad "rebuilt although done: '$out'"
case "$(LC_ALL=C bash -c 'kill -0 1' 2>&1)" in
  *"not permitted"*) printf '{}\n' > "$S/s-perm1.in"; echo 1 > "$S/s-perm1.pid"; out=$(BOOTUP_BG_FETCH_WAIT=0 fetch s-perm1 2>&1); rc=$?
    [ "$rc" = 1 ] && has "still running" "$out" && ok "a process this user may not signal is alive" || bad "not permitted read as gone, rc=$rc: '$out'" ;;
  *) echo "  not measured here: this user may signal process 1, or there is none" ;;
esac

# --- a build that hangs is stopped with everything below it; what it had is the report, and says it is not whole
printf '#!/usr/bin/env bash\necho "git: branch=main"\nsleep 300 & echo $! > "%s"\nwait\n' "$T/below" > "$T/hangs.sh"
BOOTUP_BG_LIMIT=2 BOOTUP_BG_SCRIPT="$T/hangs.sh" start s-hang >/dev/null
out=$(BOOTUP_BG_FETCH_WAIT=30 fetch s-hang 2>&1); rc=$?
[ "$rc" = 0 ] && has "INCOMPLETE" "$out" && has "git: branch=main" "$out" && has "stopped after 2 s" "$out" && ok "a hanging build is stopped, and its half report says so" || bad "hanging build rc=$rc: '$out'"
kill -0 "$(cat "$T/below")" 2>/dev/null && { bad "what the hanging build had started still runs"; kill -9 "$(cat "$T/below")"; } || ok "  ... with what it had started"
# ... but not a job in a process group of its own, as session-bootup.sh starts its two updates
printf '#!/usr/bin/env bash\necho "git: branch=main"\nset -m\n( sleep 60 ) >/dev/null 2>&1 &\nset +m\necho $! > "%s"\nsleep 300\n' "$T/own" > "$T/hangs2.sh"
BOOTUP_BG_LIMIT=2 BOOTUP_BG_SCRIPT="$T/hangs2.sh" start s-own >/dev/null; await s-own
kill -0 "$(cat "$T/own")" 2>/dev/null && { ok "  ... a job in its own process group runs on"; kill -9 -- "-$(cat "$T/own")" 2>/dev/null; } || bad "the stop also ended a job in its own process group"
for j in brain-update suite-alpha; do   # the two jobs are started that way: `set -m` stands right before each
  grep -aB1 "^ *( bash \"\$HERE/../scripts/$j.sh\"" "$BOOT" | grep -aq '^ *set -m' && ok "  ... $j.sh is started so" || bad "$j.sh is not started in its own process group"
done
FAKE_S=3 BOOTUP_BG_LIMIT=20 start s-slow >/dev/null; await s-slow; out=$(deliver s-slow)
has "END BOOTUP" "$out" && ! has "stopped after" "$out" && ok "  ... and a slow one within the limit is whole (control)" || bad "slow build: '$out'"

# --- a report whose script died on the way says so; a whole one carries no such line (AA-15)
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "=== BRAIN BOOTUP CHECK (x) ===" "git: branch=main"\nexit 1\n' > "$T/dead-bootup.sh"
BOOTUP_BG_SCRIPT="$T/dead-bootup.sh" start s-dead >/dev/null; await s-dead; out=$(deliver s-dead)
case "$out" in "!! session start report INCOMPLETE"*"git: branch=main"*) ok "a report cut off on the way says so, first, and still shows what it has" ;; *) bad "dead report: '$out'" ;; esac
grep -aq '"session":"s-dead".*"complete":false' "$REC" && grep -aq '"session":"s-new".*"complete":true' "$REC" \
  && ok "the record says which report was whole" || bad "record complete: $(cat "$REC")"
grep -aq '^printf .*</session-bootup>' "$BOOT" && ok "session-bootup.sh writes the end mark the reader looks for" || bad "end mark not written by session-bootup.sh"

# --- a one-shot run (claude -p): no order to fetch, nothing at its prompt, the report still built
out=$(CLAUDE_CODE_ENTRYPOINT=sdk-cli start s-shot); has "one-shot" "$out" && ! has " fetch " "$out" && has "s-shot.out" "$out" \
  && ok "a one-shot run is told where the report will be, not to fetch it" || bad "one-shot start: '$out'"
out=$(CLAUDE_CODE_ENTRYPOINT=sdk-cli deliver s-shot); [ -z "$out" ] && ok "  ... and its prompt gets no order either" || bad "one-shot deliver: '$out'"
await s-shot && ok "  ... and the report is built" || bad "one-shot: no report"

# --- which way a start takes: the plugin's hooks.json and the core pin move apart (hooks/pin-guard.cjs)
mkdir -p "$T/new/hooks" "$T/old/hooks" "$T/brain/.claude/rules"
cp "$_D/../hooks/hooks.json" "$T/new/hooks/"
"$PY" -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
for g in d["hooks"]["UserPromptSubmit"]: g["hooks"] = [h for h in g["hooks"] if "session-bootup-bg" not in h["command"]]
json.dump(d, open(sys.argv[2], "w", encoding="utf-8"))' "$(native "$T/new/hooks/hooks.json")" "$(native "$T/old/hooks/hooks.json")"
CFG="$T/brain/.claude/rules/bootup-background.json"
way() { # <session> <plugin folder or ''> [source]: the REAL session-bootup.sh, the stand-in as its background child
  local p=""; [ -n "$2" ] && p="$(native "$T/$2")"
  printf '{"session_id":"%s","source":"%s"}\n' "$1" "${3:-startup}" | CLAUDE_PLUGIN_ROOT="$p" bash "$BOOT" 2>&1
}
bgway()  { has "report is being built in the background" "$1" && ! has "END BOOTUP" "$1"; }
oldway() { has "END BOOTUP" "$1" && ! has "report is being built in the background" "$1"; }
t0=$(date +%s); out=$(unset BOOTUP_BG_SCRIPT; way s-sw new); t1=$(date +%s)
# Thresholds hold under the parallel brain-check (2026-12-07: hand-off 3 s and a child not done after a fixed 3 s
# there, both green alone) - the hand-off stays far below a full start, the child is polled, not slept for.
[ $((t1 - t0)) -lt 10 ] && bgway "$out" && ok "default: no switch file, the plugin wires deliver - a start goes to the background" || bad "default: $((t1 - t0)) s, '${out:0:200}'"
await s-sw && grep -aq 'END BOOTUP' "$S/s-sw.out" \
  && ok "  ... and the real report runs to its end there" || bad "switch child: no done/out - files: $(ls "$S" 2>&1 | tr "\n" " "); out tail: $(tail -c 400 "$S/s-sw.out" 2>&1 | tr "\n" " ")"
out=$(way s-old old); oldway "$out" && ok "new core pin, older plugin without deliver: the old way, whole report at once" || bad "old plugin: '${out:0:200}'"
printf '{"enabled": true}\n' > "$CFG"; out=$(way s-on old); bgway "$out" && ok '{"enabled": true}: the background in any case' || bad "enabled true: '${out:0:200}'"
printf '{"enabled": false}\n' > "$CFG"; out=$(way s-off new); oldway "$out" && ok '{"enabled": false}: the old way' || bad "enabled false: '${out:0:200}'"
rm -f "$CFG"
printf '%s\n' '{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"bash \"$CLAUDE_PROJECT_DIR/core/helpers/session-bootup-bg.sh\" deliver"}]}]}}' > "$T/brain/.claude/settings.json"
out=$(way s-own ''); bgway "$out" && ok "a brain that wires deliver in its own settings: the background" || bad "own wiring: '${out:0:200}'"
rm -f "$T/brain/.claude/settings.json"
# a resume brings the whole report itself; the one still pending from the start does not come on top
start s-res >/dev/null; await s-res; out=$(way s-res new resume); oldway "$out" && [ -z "$(deliver s-res)" ] \
  && ok "a resume takes the old way, and the pending report is not delivered on top" || bad "resume: '${out:0:200}'"
mv "$S" "$T/bg-aside"; : > "$S"; out=$(way s-ro new); rm -f "$S"; mv "$T/bg-aside" "$S"
oldway "$out" && ok "a state folder that cannot be made: the old way" || bad "no state folder: '${out:0:200}'"
# new plugin, older core pin: the hook's own command on a brain whose core has no such helper, then on one that has
CMD=$("$PY" -c '
import json, sys
print([h["command"] for g in json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]["UserPromptSubmit"] for h in g["hooks"]][0])' "$(native "$_D/../hooks/hooks.json")" | tr -d '\r')
has "session-bootup-bg.sh" "$CMD" && ok "the plugin wires deliver, first of its group" || bad "first UserPromptSubmit hook: '$CMD'"
out=$(printf '%s\n' '{"session_id":"s-x","prompt":"hi"}' | bash -c "$CMD" 2>&1); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && ok "new plugin, older core pin without the helper: no error at a prompt" || bad "older pin rc=$rc: '$out'"
mkdir -p "$T/brain/core/helpers"; cp "$H" "$T/brain/core/helpers/"; start s-cmd >/dev/null; await s-cmd
out=$(printf '%s\n' '{"session_id":"s-cmd","prompt":"hi"}' | bash -c "$CMD" 2>&1)
has "END BOOTUP" "$out" && ok "  ... and with the helper the same command delivers" || bad "hook command: '$out'"
# the fetch the line orders is one the settings template allows, and it works in the AI's shell (no CLAUDE_PROJECT_DIR)
line=$(printf '%s\n' '{"session_id":"s-perm","source":"startup"}' | bash "$T/brain/core/helpers/session-bootup-bg.sh" start)
order=$(printf '%s\n' "$line" | grep -aoE 'bash [^:]*session-bootup-bg\.sh"? fetch s-perm')
"$PY" -c '
import fnmatch, json, sys
allow = json.load(open(sys.argv[1], encoding="utf-8"))["permissions"]["allow"]
sys.exit(0 if any(fnmatch.fnmatchcase("Bash(" + sys.argv[2] + ")", a) for a in allow) else 1)' "$(native "$_D/../templates/settings.json")" "$order" \
  && ok "the ordered fetch needs no permission dialog under the settings template" || bad "not allowed by the template: '$order'"
out=$(cd "$T/brain" && unset CLAUDE_PROJECT_DIR && bash -c "$order" 2>&1 </dev/null)
has "END BOOTUP" "$out" && ok "  ... and brings the report from the AI's own shell" || bad "ordered fetch: '$out'"
start s-cwd >/dev/null; out=$(cd "$T" && unset CLAUDE_PROJECT_DIR && bash "$T/brain/core/helpers/session-bootup-bg.sh" fetch s-cwd 2>&1 </dev/null)
has "END BOOTUP" "$out" && ok "  ... also from another folder, by its full path" || bad "fetch from elsewhere: '$out'"
# a rebuild from another folder reports on the brain it was asked for (deep read of #1314: branch and state of the other folder)
printf '#!/usr/bin/env bash\nsleep "${FAKE_S:-0}"\nprintf "%%s\\n" "brain:${CLAUDE_PROJECT_DIR:-none}" "part of $$" "=== END BOOTUP ===" "</session-bootup>"\n' > "$T/where.sh"
export BOOTUP_BG_SCRIPT="$T/where.sh"
FAKE_S=30 start s-far >/dev/null; kill_child s-far; : > "$S/s-far.out.77"
out=$(cd "$T" && unset CLAUDE_PROJECT_DIR && bash "$T/brain/core/helpers/session-bootup-bg.sh" fetch s-far 2>&1 </dev/null)
case "$out" in *"brain:"*"/brain"*) ok "a rebuild from another folder reports on its own brain" ;; *) bad "rebuild from elsewhere: '$out'" ;; esac
ls "$S"/s-far.out.* >/dev/null 2>&1 && bad "the dead build's file stayed: $(ls "$S"/s-far.out.*)" || ok "  ... and takes away what the dead build left"
# two start hooks of one session at the same moment: each build has a file of its own
for i in 1 2 3; do FAKE_S=1 start "s-two$i" >/dev/null & FAKE_S=1 start "s-two$i" >/dev/null & done; wait
await s-two1; await s-two2; await s-two3; sleep 1
[ "$(grep -ac 'part of' "$S/s-two1.out")$(grep -ac 'part of' "$S/s-two2.out")$(grep -ac 'part of' "$S/s-two3.out")" = 111 ] \
  && ok "two starts at once never mix their lines" || bad "mixed report: $(cat "$S/s-two1.out")"
export BOOTUP_BG_SCRIPT="$T/fake-bootup.sh"
# what the child starts sees neither its flag nor this session's plugin (review of #1052: the unset had no case)
{ sed '/^unset BOOTUP_BG_CHILD/q' "$BOOT"; printf '%s\n' "bash -c 'echo \"seen:\${BOOTUP_BG_CHILD:-none}:\${CLAUDE_PLUGIN_ROOT:-none}\"'"; } > "$T/head.sh"
out=$(printf '%s\n' '{"session_id":"s-env","source":"startup"}' | BOOTUP_BG_CHILD=1 CLAUDE_PLUGIN_ROOT=/x bash "$T/head.sh")
[ "$out" = "seen:none:none" ] && ok "the child's flag and the plugin folder stop at the child" || bad "inherited: '$out'"

# --- the measurement: times and reasons from the transcripts, one summary line
mkdir -p "$T/meas/.claude-state/bootup-bg" "$T/tr2"
"$PY" -c '
import datetime, json, pathlib, sys
st, tr = pathlib.Path(sys.argv[1]) / ".claude-state", pathlib.Path(sys.argv[2])
T0 = 1796000000
iso = lambda s: datetime.datetime.fromtimestamp(T0 + s, datetime.timezone.utc).isoformat().replace("+00:00", "Z")
rec = []
def save(name):
    (st / name).write_text("\n".join(map(json.dumps, rec)) + "\n", encoding="utf-8"); rec.clear()
def start(sid, by=None):
    rec.append({"session": sid, "event": "start", "t": T0})
    (st / "bootup-bg" / (sid + ".out")).write_text("=== END BOOTUP ===\n", encoding="utf-8")
    (st / "bootup-bg" / (sid + ".done")).write_text(str(T0 + 40), encoding="utf-8")
    if by:
        rec.append({"session": sid, "event": "deliver", "t": T0 + 3, "ready": False})
        rec.append({"session": sid, "event": "deliver", "t": T0 + 40, "ready": True, "complete": True, "by": by})
def line(role, s, content, entry="cli"):
    return {"type": role, "timestamp": iso(s), "entrypoint": entry, "message": {"role": role, "content": content}}
say = [{"type": "text", "text": "x"}]
use = lambda i, cmd: [{"type": "tool_use", "id": i, "name": "Bash", "input": {"command": cmd}}]
res = lambda i, text: [{"type": "tool_result", "tool_use_id": i, "content": text}]
def write(sid, *lines):
    (tr / (sid + ".jsonl")).write_text("\n".join(map(json.dumps, lines)) + "\n", encoding="utf-8")
def fetched(sid, seen):
    start(sid, "fetch")
    write(sid, line("user", 2, "hi"), line("assistant", 10, use("f", "bash \"core/helpers/session-bootup-bg.sh\" fetch " + sid)),
          line("user", 11, res("f", "Command running in background with ID: b77. Output is being written to: /x/b77.output")),
          line("assistant", 50, use("r", "grep -n FAIL /x/b77.output")), line("user", 51, res("r", seen)), line("assistant", 400, say))
start("s-prompt", "prompt"); write("s-prompt", line("user", 2, "hi"), line("assistant", 10, say))
fetched("s-read", "x" * 300)
start("s-shot"); write("s-shot", line("user", 2, "hi", "sdk-cli"), line("assistant", 900, say, "sdk-cli"))
start("s-short"); write("s-short", line("user", 2, "hi"), line("assistant", 10, say))
start("s-gone"); save("bootup-bg.jsonl")
fetched("s-unread", "(Bash completed with no output)"); save("unread.jsonl")
start("s-lost"); write("s-lost", line("user", 2, "hi"), line("assistant", 900, say)); save("lost.jsonl")
' "$(native "$T/meas")" "$(native "$T/tr2")" || bad "the measurement fixture could not be written"
MS="$T/meas/.claude-state"
measure() { "$PY" "$_D/bootup-bg-report.py" --root "$(native "$1")" --transcripts "$(native "$T/tr2")"; }
out=$(measure "$T/meas"); rc=$?; last=$(printf '%s\n' "$out" | tail -1)
[ "$rc" = 0 ] && has "SUMMARY 5 start(s): built median 40 s" "$last" && has "after the start median 2 s" "$last" && has "first answer median 8 s" "$last" \
  && has "delivered 2 (1 by fetch, 0 rebuilt), never read 0" "$last" && ok "report: the numbers in one last line, exit 0" || bad "summary rc=$rc: '$last'"
has "not delivered 3" "$last" && has "1 one-shot run" "$last" && has "1 session ended before it" "$last" && has "1 no transcript" "$last" \
  && ok "  ... each start without a report with its reason" || bad "reasons: '$last'"
cp "$MS/unread.jsonl" "$MS/bootup-bg.jsonl"; out=$(measure "$T/meas"); rc=$?
[ "$rc" = 1 ] && has "NEVER READ" "$out" && ok "report: a fetched report nobody read is a loss, exit 1" || bad "unread rc=$rc: '$out'"
cp "$MS/lost.jsonl" "$MS/bootup-bg.jsonl"; out=$(measure "$T/meas"); rc=$?
[ "$rc" = 1 ] && has "LOST" "$out" && ok "report: a session that went on without its report is a loss, exit 1" || bad "lost rc=$rc: '$out'"
out=$(measure "$T/nobrain"); rc=$?
[ "$rc" = 2 ] && has "NOT measured" "$out" && ok "report: no record is NOT measured (2)" || bad "no record rc=$rc: '$out'"

# --- writer and readers share one wording: every "being built in the background" line the helper prints must match the
# regex open-items-gate.cjs reads it with, so a reworded printf cannot silently disable the gate's start exemption (#880)
_H="$(native "$_D/../helpers")"
LINES=$(grep -ao '"-> Claude: .*in the background.*"$' "$H" | tr -d '\r')
out=$(printf '%s\n' "$LINES" \
  | node -e "const g=require('$_H/open-items-gate.cjs');let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const l=s.split('\n').filter(Boolean);const miss=l.filter(x=>!g.BOOT_PENDING.test(x));console.log(l.length+' '+miss.length)})")
[ "$out" = "3 0" ] && ok "writer lines match the gate's reader regex" || bad "writer/reader wording drift (lines, misses): '$out'"
node -e "const g=require('$_H/open-items-gate.cjs');process.exit(g.BOOTUP_BG.test(process.argv[1])?0:1)" "$CMD" \
  && ok "the gate recognises the deliver hook by the script name" || bad "BOOTUP_BG does not match the deliver hook command"
word=$(sed -n 's/^BG_HANDOFF = "\(.*\)"$/\1/p' "$_D/session-audit.py" | tr -d '\r')
[ -n "$word" ] && [ "$(printf '%s\n' "$LINES" | grep -acF "$word")" = 3 ] && ok "session-audit reads the same lines" || bad "session-audit BG_HANDOFF '$word' is not in every line"

echo "RESULT $pass/$total"
[ "$fail" = 0 ] && echo "session-bootup-bg: all cases pass" || { echo "session-bootup-bg: FAILURES"; exit 1; }
