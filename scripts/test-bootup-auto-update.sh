#!/usr/bin/env bash
# covers: session-bootup (automatic core update)
# The session start runs brain-update.sh by itself when a core channel is behind the pin
# (operator decision 2026-11-25), detached, and the next start reports how it ended. Held - and
# failing CLOSED - when the run would destroy something or the brain said no (review of #670 on
# Windows, 2026-11-25: nine hold-file forms, a clean core/ with local commits and two simultaneous
# starts each started it). Runs the real block of helpers/session-bootup.sh on a temp brain with a
# stub brain-update.sh and a stub machine-key.sh.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../helpers/session-bootup.sh"
BLOCK="$(sed -n '/^BU_LOG=/,/^# end automatic update/p' "$SRC")"
[ -n "$BLOCK" ] || { echo "bootup-auto-update: block not found in session-bootup.sh"; exit 1; }
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # OS-17
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
g() { git -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
mkdir -p "$T/stubcore/helpers" "$T/stubcore/scripts"
# Each stub run leaves one trace line (pid, start and end time, whether the hold file was there at start, how long it
# waited, whether the lock stood at its end) - the simultaneous-start case prints it when it fails.
printf '%s\n' '#!/usr/bin/env bash' 'touch .claude-state/stub-ran' 't0=${EPOCHREALTIME:-$(date +%s)}; h0=$([ -e "${STUB_HOLD:-/-}" ] && echo y || echo n)' 'sleep "${STUB_SLEEP:-0}"' 'i=0; while [ -n "${STUB_HOLD:-}" ] && [ ! -e "$STUB_HOLD" ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i + 1)); done' \
  'echo "stub pid $$ start $t0 end ${EPOCHREALTIME:-$(date +%s)} hold=${STUB_HOLD:-unset} there-at-start=$h0 waited=${i}x0.1s lock-at-end=$([ -d .claude-state/brain-update-auto.lock ] && echo yes || echo no)" >> .claude-state/stub-trace' \
  'if [ "${STUB_RC:-0}" = 0 ]; then echo "WARN stub warning"; echo "DONE — already up to date."; else echo "FAIL stub failure"; fi' \
  'exit "${STUB_RC:-0}"' > "$T/stubcore/scripts/brain-update.sh"
printf '%s\n' 'machine_key() { echo testbox; }' > "$T/stubcore/scripts/machine-key.sh"
# the real hold reader the block calls (scripts/core-update-hold.sh), beside the stub machine-key.sh it sources
cp "$HERE/core-update-hold.sh" "$T/stubcore/scripts/" || { echo "bootup-auto-update: scripts/core-update-hold.sh missing"; exit 1; }
fail=0
wait_rc() { local i=0; while [ ! -s "$1/.claude-state/brain-update-auto.rc" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
fresh() { # $1 name -> a brain whose core/ is a clean checkout detached on a release tag (the normal state)
  rm -rf "$T/$1"; mkdir -p "$T/$1/.claude/rules"; g init "$T/$1/core"; g -C "$T/$1/core" commit --allow-empty -m one
  g -C "$T/$1/core" tag v1.0.0; g -C "$T/$1/core" checkout --detach v1.0.0
}
run() { # $1 brain, [--xtrace <file>], then env assignments; prints the block's output
  local b="$1"; shift
  local xt=""; if [ "${1:-}" = --xtrace ]; then xt="$2"; shift 2; fi
  if [ -n "$xt" ]; then   # the block's own trace (bash -x, stamped) for the simultaneous-start case
    (cd "$T/$b" && env "$@" PY="$PY" HERE="$T/stubcore/helpers" PS4='+ ${EPOCHREALTIME:-} ' bash -x -c "core_alpha=\"\${core_alpha:-}\"; ahead_note=\"\${ahead_note:-}\"; upd=\"\${upd:-}\"; $BLOCK" 2>"$xt")
  else
    (cd "$T/$b" && env "$@" PY="$PY" HERE="$T/stubcore/helpers" bash -c "core_alpha=\"\${core_alpha:-}\"; ahead_note=\"\${ahead_note:-}\"; upd=\"\${upd:-}\"; $BLOCK")
  fi
}
check() { # name, output, pattern (case glob)
  case "$2" in $3) echo "ok   $1" ;; *) echo "FAIL $1: $2"; fail=1 ;; esac
}
held() { # name, brain, reason glob, env...
  local n="$1" b="$2" p="$3"; shift 3
  local out; out=$(run "$b" upd="x -> y" "$@")
  check "$n" "$out" "!! update available*held: $p*"
  [ -f "$T/$b/.claude-state/stub-ran" ] && { echo "FAIL $n: the update ran anyway"; fail=1; }
}
hold_file() { # brain, printf format of the file content (bytes)
  fresh "$1"; printf "$2" > "$T/$1/.claude/rules/core-update.json"
}

fresh a
out=$(run a upd="core rules v2.0.4 -> v2.1.7")
check "behind the pin: the start runs the update" "$out" "core update started automatically:*"
wait_rc "$T/a"
[ -f "$T/a/.claude-state/stub-ran" ] && echo "ok   the update really ran" || { echo "FAIL the stub never ran"; fail=1; }
[ -d "$T/a/.claude-state/brain-update-auto.lock" ] && { echo "FAIL the lock outlived the run"; fail=1; }
out=$(run a)
check "the next start reports a clean end, with the WARN lines" "$out" "core update ran automatically*DONE*warnings: WARN stub warning*"
out=$(run a)
check "the report comes once" "$out" ""

fresh b
run b upd="x -> y" STUB_RC=1 >/dev/null; wait_rc "$T/b"
rm -f "$T/b/.claude-state/stub-ran"
out=$(run b upd="x -> y")
check "a failed run is reported loud with its FAIL line" "$out" "!! automatic core update*rc 1*FAIL stub failure*"
check "... and the next try waits (no run per start)" "$out" "*held: the last automatic run failed*"
[ -f "$T/b/.claude-state/stub-ran" ] && { echo "FAIL a failed run was retried at the next start"; fail=1; }
out=$(run b upd="x -> y" BU_QUIET_H=0)
check "after the quiet period it runs again" "$out" "core update started automatically:*"
wait_rc "$T/b"

# Operator 2026-12-06: "always update, the alphas come on top" - an alpha, a checkout ahead of the pin and a
# clean core/ with local commits no longer hold it; brain-update.sh keeps that checkout on top of the new pin.
runs() { # name, brain, env...
  local n="$1" b="$2"; shift 2
  check "$n" "$(run "$b" upd="x -> y" "$@")" "core update started automatically:*"; wait_rc "$T/$b"
  [ -f "$T/$b/.claude-state/stub-ran" ] || { echo "FAIL $n: the update did not run"; fail=1; }
}
fresh c; runs "a declared core alpha does not hold it" c core_alpha=1
fresh d; runs "a checkout ahead of the pin does not hold it" d ahead_note="ahead"
fresh e; echo dirt > "$T/e/core/x.txt"; held "local changes in core/ hold it" e "core/ has local changes*"
fresh f2; g -C "$T/f2/core" commit --allow-empty -m local; runs "a clean core/ with a local commit does not hold it" f2
fresh f3; g -C "$T/f3/core" checkout -b feature; held "core/ on a branch holds it" f3 "core/ is on branch feature*"

hold_file h1 '{"hold_until": "2999-01-01", "reason": "show day"}\n'; held "a hold date holds it, with its reason" h1 "held until 2999-01-01*show day*"
hold_file h2 '\357\273\277{"hold_until": "2999-01-01"}\n'; held "a hold file with a UTF-8 BOM holds" h2 "held until 2999-01-01*"
hold_file h3 '\377\376{\000"\000h\000o\000l\000d\000_\000u\000n\000t\000i\000l\000"\000:\000"\0002\0009\0009\0009\000-\0000\0001\000-\0000\0001\000"\000}\000'; held "a UTF-16 hold file holds" h3 "held until 2999-01-01*"
hold_file h4 '{"hold_until": "2999-01-01",}\n'; held "an unparsable hold file holds" h4 "*not readable as a hold*"
hold_file h5 '{"auto": "false"}\n'; held "auto as a string holds" h5 '*sets auto "false"*'
hold_file h6 '{"auto": 0}\n'; held "auto 0 holds" h6 "*sets auto 0*"
hold_file h7 ''; held "an empty hold file holds" h7 "*not readable as a hold*"
hold_file h8 '{"hold_until": "01.01.2027"}\n'; held "a non-ISO date holds" h8 "*is no YYYY-MM-DD date*"
hold_file h9 '[{"hold_until": "2999-01-01"}]\n'; held "a list instead of an object holds" h9 "*is no JSON object*"
hold_file h10 '{"Hold_Until": "2999-01-01"}\n'; held "keys in any case count" h10 "held until 2999-01-01*"
hold_file h11 '{"auto": false, "reason": "test machine"}\n'; held "auto false holds it" h11 "*sets auto false (test machine)*"
hold_file h12 '{"hold_until": "2000-01-01"}\n'
out=$(run h12 upd="x -> y"); check "a past hold date holds nothing (control)" "$out" "core update started automatically:*"; wait_rc "$T/h12"
hold_file h13 '{"auto": true}\n'
out=$(run h13 upd="x -> y"); check "auto true holds nothing (control)" "$out" "core update started automatically:*"; wait_rc "$T/h13"

fresh m; mkdir -p "$T/m/config/machines"; printf '# testbox\n- Session pull: off\n' > "$T/m/config/machines/testbox.md"
held "the machine profile's session-pull switch holds it" m "switched off on this machine*"
fresh m2; mkdir -p "$T/m2/config/machines"; printf '# testbox\r\n- Core update: OFF (show day)\r\n' > "$T/m2/config/machines/testbox.md"
held "a Core update: off line (CRLF, any case) holds it" m2 "switched off on this machine*"

fresh l; mkdir -p "$T/l/.claude-state/brain-update-auto.lock"; held "a run still going (the lock) holds a second one" l "*still going*"
# 2026-12-03: `mkdir` of uutils coreutils (ubuntu-26.04) returns 0 for an existing directory, so the lock must not rest
# on the mkdir TOOL. A mkdir on the PATH that always succeeds stands in for it: the standing lock still holds.
mkdir -p "$T/fakebin"; printf "%s\n" "#!/bin/sh" "exit 0" > "$T/fakebin/mkdir"; chmod +x "$T/fakebin/mkdir"
fresh l3; mkdir -p "$T/l3/.claude-state/brain-update-auto.lock"; held "the lock holds even where the mkdir tool reports success for an existing directory" l3 "*still going*" PATH="$T/fakebin:$PATH"
fresh l2; mkdir -p "$T/l2/.claude-state/brain-update-auto.lock"; touch -t 200001010000 "$T/l2/.claude-state/brain-update-auto.lock"
out=$(run l2 upd="x -> y"); check "a lock older than an hour is taken over" "$out" "core update started automatically:*"; wait_rc "$T/l2"
# The stub holds its run until both starts have returned (STUB_HOLD), so the first run still holds the lock when the
# second start checks it, on any runner speed (a real update runs for minutes; a 3 s sleep was still too short on the
# Ubuntu runner of train 711, 2026-11-28: "two simultaneous starts gave 2 runs").
# Ubuntu CI of #670, 2026-11-29: both starts printed "started" again inside 0.3 s - the stub did not hold or the lock was
# not seen; cause unknown (230 runs of this case on macOS, 6 in parallel, never failed). The failure output names it:
# each start's begin and end time and pid, the lock as it stood before the release, and the stubs' own trace lines.
now() { if [ -n "${EPOCHREALTIME:-}" ]; then printf "%s" "$EPOCHREALTIME"; else "$PY" -c "import time; print(\"%.3f\" % time.time(), end=\"\")"; fi; }
fresh p; ( echo "begin $(now) pid ${BASHPID:-?}"; run p --xtrace "$T/p.x1" upd="x -> y" STUB_HOLD="$T/p.go"; echo "end $(now)" ) > "$T/p.1" &
( echo "begin $(now) pid ${BASHPID:-?}"; run p --xtrace "$T/p.x2" upd="x -> y" STUB_HOLD="$T/p.go"; echo "end $(now)" ) > "$T/p.2" & wait
p_lock=$(ls -ld "$T/p/.claude-state/brain-update-auto.lock" 2>&1); p_hold=$([ -e "$T/p.go" ] && echo "already there" || echo absent)
touch "$T/p.go"; wait_rc "$T/p"
[ -s "$T/p.x1" ] && grep -q "brain-update-auto.lock" "$T/p.x1" && echo "ok   the simultaneous-start case records its own trace" || { echo "FAIL the simultaneous-start trace is empty"; fail=1; }
n=$(cat "$T/p.1" "$T/p.2" | grep -ac "started automatically")
[ "$n" = 1 ] && echo "ok   two starts at the same instant: one run" || { echo "FAIL two simultaneous starts gave $n runs"; fail=1
  echo "  release at $(now); before it: hold file $p_hold, lock: $p_lock"
  echo "  mkdir in use: $(command -v mkdir) - $(mkdir --version 2>&1 | sed -n 1p)"   # 2026-12-03: both mkdir calls of the lock returned 0 on ubuntu-26.04
  sleep 1   # the second stub's trace line
  for f in "$T/p.1" "$T/p.2" "$T/p.x1" "$T/p.x2" "$T/p/.claude-state/brain-update-auto.log" "$T/p/.claude-state/stub-trace"; do echo "  --- $f"; sed 's/^/  | /' "$f" 2>/dev/null; done; }
wait_rc "$T/p"
fresh o; held "BRAIN_UPDATE_AUTO_OFF holds it" o "BRAIN_UPDATE_AUTO_OFF*" BRAIN_UPDATE_AUTO_OFF=1

# Round-two review (2026-11-27): the block ran on every SessionStart source, and a tagless core/
# held with no way out named.
fresh s1; held "a compaction holds it" s1 "this is a compact of a running session*" HOOK_INPUT='{"session_id":"x","source":"compact"}'
fresh s2; held "a resume holds it" s2 "this is a resume of a running session*" HOOK_INPUT='{"source": "resume"}'
fresh s3; held "a clear holds it" s3 "this is a clear of a running session*" HOOK_INPUT='{"source":"clear"}'
fresh s4
out=$(run s4 upd="x -> y" HOOK_INPUT='{"session_id":"x","source":"startup"}'); check "a real start (source startup) runs it (control)" "$out" "core update started automatically:*"; wait_rc "$T/s4"
fresh t1; g -C "$T/t1/core" tag -d v1.0.0; held "a tagless core/ holds it and names the way out" t1 "core/ carries no tags*brain-update.sh by hand once*"

fresh k
out=$(run k)
check "nothing behind: nothing started (control)" "$out" ""
[ -f "$T/k/.claude-state/stub-ran" ] && { echo "FAIL control: the update ran with nothing behind"; fail=1; }

# the standing holds have one reader (scripts/core-update-hold.sh, shared with release.sh tag); only its explicit `-`
# means "no hold" (delta review of #1009): a broken reader under a show-day hold must hold, never start the update
printf 'exit 2\n' > "$T/stubcore/scripts/core-update-hold.sh"
hold_file br1 '{"hold_until": "2999-01-01", "reason": "show day"}\n'; held "a hold reader that exits 2 silently holds" br1 "the hold reader*failed (rc 2*"
: > "$T/stubcore/scripts/core-update-hold.sh"
hold_file br2 '{"hold_until": "2999-01-01", "reason": "show day"}\n'; held "an empty hold reader (0 bytes) holds" br2 "the hold reader*failed (rc 0, no answer)*"
rm -f "$T/stubcore/scripts/core-update-hold.sh"
fresh nr; held "a missing hold reader holds (fail closed)" nr "core/scripts/core-update-hold.sh is missing*"

# What is behind is asked of the reader brain-update.sh uses: a plugin this brain has switched off is behind nothing - else the
# start launched an update for it every time (deep read of #1353). The real block, with a stub gh that serves the pins.
UPD="$(sed -n '/^upd=\$(BOOT_CORE_ALPHA/,/^PY$/p' "$SRC")"
[ -n "$UPD" ] || { echo "FAIL the block that names what is behind is not in session-bootup.sh"; fail=1; }
mkdir -p "$T/bin" "$T/cfg/plugins" "$T/pin/.claude"
printf '{"plugins":[{"name":"suite","source":{"ref":"v1.1.0"}}]}' | "$PY" -c 'import base64,sys; print(base64.b64encode(sys.stdin.buffer.read()).decode())' > "$T/bin/pins"
printf '%s\n' '#!/bin/sh' 'cat "$(dirname "$0")/pins"' > "$T/bin/gh"; chmod +x "$T/bin/gh"
printf '{"enabledPlugins":{"suite@mk":true},"extraKnownMarketplaces":{"mk":{"source":{"repo":"acme/mk"}}}}' > "$T/cfg/settings.json"
printf '{"plugins":{"suite@mk":[{"scope":"user","version":"1.0.0"}]}}' > "$T/cfg/plugins/installed_plugins.json"
behind() { # $1 the project's enabledPlugins, $2 those of settings.local.json -> what the block says is behind
  printf '{"enabledPlugins":%s}' "$1" > "$T/pin/.claude/settings.json"; printf '{"enabledPlugins":%s}' "$2" > "$T/pin/.claude/settings.local.json"
  printf '%s\n)\nprintf %%s "$upd"\n' "$UPD" > "$T/upd.sh"
  (cd "$T/pin" && env PATH="$T/bin:$PATH" CLAUDE_CONFIG_DIR="$T/cfg" PY="$PY" HERE="$HERE/../helpers" bash -c 'core_alpha=""; boot_mark() { :; }; . "$1"' _ "$T/upd.sh")
}
case "$OSTYPE" in
  msys*|cygwin*) echo "SKIP what is behind: Python starts no shell stub as gh on Windows" ;;
  *)
    check "a plugin on at user level and behind its pin is named" "$(behind '{}' '{}')" "*suite 1.0.0 -> v1.1.0*"
    check "... not when the project has it off" "$(behind '{"suite@mk":false}' '{}')" ""
    check "... nor when only settings.local.json has it off" "$(behind '{"suite@mk":true}' '{"suite@mk":false}')" "" ;;
esac

[ "$fail" = 0 ] && echo "bootup-auto-update: all cases pass" || { echo "bootup-auto-update: FAILURES"; exit 1; }
