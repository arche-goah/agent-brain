#!/usr/bin/env bash
# covers: session-bootup.sh, gate-health.py, session-audit.py, watch-readiness.py (the first starts of a new brain)
#
# A new brain's first report named what its person could neither do nor judge (trial 2026-12-31: 1035 level debts of the core,
# "NOT checked" about folders that cannot exist yet, a data file nobody had filled, and every suite of the core for 45 minutes
# in the background). Both directions: quiet where nothing can be there yet, loud again from the second start on.
# The whole report runs here, in a home of its own, without network: gh and claude are stand-ins.
# Usage: bash scripts/test-first-start.sh   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CORE="$(cd "$HERE/.." && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
. "$HERE/fixture-lib.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
has()  { case "$3" in *"$2"*) ok "$1";; *) bad "$1: '$2' is not in the report";; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: '$2' is in the report";; *) ok "$1";; esac; }

B="$T/brain"; H="$T/home"; SM="$T/sm"
mkdir -p "$B/.claude/rules" "$B/docs" "$H/.claude" "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/claude"; cp "$T/bin/claude" "$T/bin/gh"; chmod +x "$T/bin/claude" "$T/bin/gh"
cp "$CORE/templates/rules-instance/collab-watch.json" "$B/.claude/rules/collab-watch.json"
printf '{}\n' > "$B/.claude/settings.json"
git -C "$B" init -q
git -C "$B" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m start
echo "1 ok" > "$T/self.txt"

start() { # <session id> [VAR=value ...] -> the report
  local sid="$1"; shift
  printf '{"session_id":"%s","source":"startup","hook_event_name":"SessionStart"}' "$sid" \
    | env -u SHARED_MEMORY_SELF -u CLAUDE_SESSION_ID -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_ROOT HOME="$(native "$H")" USERPROFILE="$(native "$H")" \
        PATH="$T/bin:$PATH" CLAUDE_PROJECT_DIR="$(native "$B")" SHARED_MEMORY_REPO="$(native "$SM")" BOOTUP_FULL_FINDINGS=1 \
        BRAIN_CHECK_STUB_SELF="$(native "$T/self.txt")" BRAIN_CHECK_STUB_RC=0 "$@" bash "$CORE/helpers/session-bootup.sh" 2>/dev/null
}

out="$(start first-1)"
has   "first start: the report came to its end"                 "=== END BOOTUP ===" "$out"
hasnt "first start: no transcript yet is no finding"            "gate-health: no transcript" "$out"
hasnt "first start: no session to check is no finding"          "session audit NOT checked" "$out"
hasnt "first start: no memory index yet is no finding"          "MEMORY.md missing" "$out"
hasnt "first start: the untouched watch file is no finding"     "template placeholders" "$out"
hasnt "first start: the core's level debts stay with the core"  "open level debts" "$out"
has   "first start: what the person should know stays"          "NO REMOTE BACKUP" "$out"

out="$(start second-1)"
has   "second start, still no transcript: said (a wrong path never stays quiet)" "gate-health: no transcript" "$out"
has   "second start, still no session read: said"               "session audit NOT checked" "$out"
has   "second start, no folder at all: the index is missing"    "MEMORY.md missing" "$out"

# the folder is the right one (transcripts are in it), nothing was remembered yet
M="$(sed -n 's/.*MEMORY.md missing (looked at: \(.*\)).*/\1/p' <<< "$out" | head -1)"
P="${M%/memory/MEMORY.md}"
if [ -z "$M" ]; then bad "the looked-at path is readable: none in the report"; else
  mkdir -p "$P"; printf '{"type":"user","message":{"role":"user","content":"hi"}}\n' > "$P/11111111-2222-3333-4444-555555555555.jsonl"
  hasnt "transcripts there, nothing remembered: no finding"     "MEMORY.md missing" "$(start third-1)"
  mkdir -p "$P/memory"; echo fact > "$P/memory/a-fact.md"
  has "a fact without an index: the index is missing"           "MEMORY.md missing" "$(start fourth-1)"
  rm -rf "$P/memory"; mkdir -p "$B/docs/memory-snapshot"; echo fact > "$B/docs/memory-snapshot/a-fact.md"
  has "a snapshot, but the memory folder is gone: said"         "MEMORY.md missing" "$(start fifth-1)"
fi

# a memory that was here once and is gone is a loss, not "nothing remembered yet" (deep read of #1365)
if [ -n "$M" ]; then
  rm -rf "$B/docs/memory-snapshot"; mkdir -p "$P/memory"; echo "- [a](a.md)" > "$P/memory/MEMORY.md"; start seen-1 >/dev/null
  rm -rf "$P/memory"
  has "the memory was here and is gone: said"                   "MEMORY.md missing" "$(start lost-1)"
fi
# where no start can be written down, no start is the first one
mv "$B/.claude-state" "$T/state-kept"; echo "a file" > "$B/.claude-state"
has   "the log cannot be written: nothing is held back"         "gate-health: no transcript" "$(rm -rf "$P"; start nolog-1)"
rm -f "$B/.claude-state"; mv "$T/state-kept" "$B/.claude-state"
has   "the shared memory cannot be read: said, not taken for 'no'" "shared memory NOT read" "$(start noshared-1 SHARED_MEMORY_SELF=alpha-mac)"

# a brain that works on the core keeps the line; one outside the group does not get it
mkdir -p "$SM"
printf '{"people":{"alpha":{"devices":{"alpha-mac":{}}},"beta":{"devices":{"beta-win":{}}}},"groups":{"core-contributors":["person:alpha"]}}\n' > "$SM/parties.json"
mine="$(start sixth-1 SHARED_MEMORY_SELF=alpha-mac)"
has   "with a shared memory the untouched watch file is a finding" "template placeholders" "$mine"
debts="$(node "$(native "$CORE/helpers/change-level.cjs")" debts --root "$(native "$CORE")" --brief 2>/dev/null)"
if [ -z "$debts" ]; then ok "no old level debt in this checkout: nothing to show either way"; else
  has   "a core contributor still gets the level debts"         "open level debts" "$mine"
  hasnt "a party outside the group does not"                    "open level debts" "$(start seventh-1 SHARED_MEMORY_SELF=beta-win)"
fi

# the self-test the start hands out: guards only outside the core, everything for a contributor
BLOCK="$(sed -n '/^WORKS_ON_CORE=""/,/^fi$/p;/^if \[\[ -f "$HERE\/..\/scripts\/brain-check.sh" \]\]/,/^fi$/p' "$CORE/helpers/session-bootup.sh")"
mkdir -p "$T/stub/scripts" "$T/stub/helpers"; echo 'echo "set=[${BRAIN_SELFTEST_SET-unset}]"' > "$T/stub/scripts/brain-check.sh"
cp "$HERE/core-check.py" "$T/stub/scripts/core-check.py"
for f in "$HERE"/*.py; do [ -e "$T/stub/scripts/$(basename "$f")" ] || cp "$f" "$T/stub/scripts/"; done
given() { env PY="$PY" HERE="$(native "$T/stub/helpers")" R="$(native "$B")" HOOK_INPUT='' SHARED_MEMORY_REPO="$(native "$SM")" SHARED_MEMORY_SELF="$1" bash -c "$BLOCK" 2>/dev/null | tail -1; }
for row in "|set=[guards]" "beta-win|set=[guards]" "alpha-mac|set=[]"; do
  got="$(given "${row%%|*}")"
  [ "$got" = "${row#*|}" ] && ok "self-test for '${row%%|*}': $got" || bad "self-test for '${row%%|*}': got '$got', want '${row#*|}'"
done

fixture_end
