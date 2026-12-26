#!/usr/bin/env bash
# effect-check.sh — does the declared configuration actually DO anything?
#
# WHY: every check the brain had until 2026-08-03 asked "is the file there?". Measured on
# the Windows brain that day: the onboarding verifier reported the caveman output style
# green because SOME caveman.md existed in a plugin cache (the stale 1.0.2 one), and
# session-bootup.sh reported it green because the string stood in settings.json — while
# the style demonstrably never reached a single response. Same class, same day: the
# statusline helper shipped and was never wired, docs/memory-snapshot/ (the channel that
# carries memory between machines) had never been written once, and a core rule pointed
# at a skill file that does not exist in this brain.
#
# A presence check cannot see any of that, because in all four cases the file WAS there —
# just not where the thing that consumes it looks. These five checks compare declaration
# against the consuming side.
#
# Usage:  scripts/effect-check.sh [brain-dir]     # default: $BRAIN_DIR, else $PWD
# Exit 0 = all green, 1 = at least one ROT. INFO never fails the run.

set -u

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, and the Microsoft Store ships a `python3` STUB that resolves in PATH but
# does not run — so probe by RUNNING it, never with `command -v` (measured 2026-08-14:
# a colleague brain had no working `python3`, every reader below returned empty and
# brain-update.sh printed DONE without having done anything).
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

BRAIN="${1:-${BRAIN_DIR:-$PWD}}"
CORE="$(cd "$(dirname "$0")/.." && pwd)"
PROJ_SET="$BRAIN/.claude/settings.json"
USER_SET="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
fail=0

say() { # $1 = OK|ROT|WARN|INFO, $2 = id, $3 = name, $4 = detail — only ROT fails the run
  printf '%-4s %-3s %s — %s\n' "$1" "$2" "$3" "$4"
  [ "$1" = "ROT" ] && fail=1
  return 0
}

jget() { # $1 = file, $2 = top-level key -> value as string ("" if absent/unparsable)
  [ -f "$1" ] || return 0
  "$PY" -c 'import json,sys
try: d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception: sys.exit(0)
v = d.get(sys.argv[2])
print(v if isinstance(v, str) else ("" if v is None else json.dumps(v)))' "$1" "$2" 2>/dev/null
}

echo "=== EFFECT CHECK $(date '+%F %T') — $BRAIN ==="

# E1 Output-Style: the declared name must resolve somewhere Claude Code actually reads
#    styles from. Two legitimate homes: a local output-styles/ dir, or the cache of an
#    installed plugin — the plugin channel is the designed one (CONVENTIONS §13.2). What
#    stays caught is the stale copy: only the installPath recorded in
#    installed_plugins.json counts, and only when the plugin.json sitting there agrees on
#    the version. An older cache dir left behind from a previous release resolves nothing.
#    Resolvable is not applied. Measured on Windows AND macOS 2026-08-04: a plugin style
#    without `force-for-plugin: true` resolved at the recorded installPath with a matching
#    version — E1 green — and reached no session on either platform. The earlier v1.1.2
#    claim "plugin channel works on macOS without the flag" was itself presence-not-effect
#    (the macOS brain talks caveman because CLAUDE.md describes the rules in prose; the
#    running session's system prompt did not contain the style). Docs agree: the flag is
#    the only documented way a plugin style reaches a session; the outputStyle settings
#    field resolves user/project/managed dirs only. Hence ROT, not WARN — there is no
#    known-legal bare-plugin-style case left.
#    NOT visible to any static check: an untrusted workspace or a session started outside
#    the brain silences project settings wholesale, style present or not.
style=$(jget "$PROJ_SET" outputStyle); [ -n "$style" ] || style=$(jget "$USER_SET" outputStyle)
if [ -z "$style" ]; then
  say INFO E1 "Output-Style" "none declared"
else
  hit=""; hit_file=""
  for d in "$BRAIN/.claude/output-styles" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/output-styles"; do
    [ -f "$d/$style.md" ] && { hit="$d/$style.md"; break; }
    [ -d "$d" ] && hit=$(grep -lE "^name: *$style *$" "$d"/*.md 2>/dev/null | head -1) && [ -n "$hit" ] && break
  done
  if [ -z "$hit" ]; then
    inst="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
    while IFS='	' read -r pid ppath pver; do
      [ -n "${pid:-}" ] || continue
      pver=${pver%$'\r'}     # python writes CRLF on Windows; the CR lands in the last field
      ppath=${ppath//\\//}   # installPath is stored in platform notation; test needs '/'
      # enabled somewhere — the VALUE must be true: a key set to false matched the old bare
      # grep, and E1 stayed green for a disabled channel (ledger KS-51, 2026-09-18)
      grep -qE "\"$pid\"[[:space:]]*:[[:space:]]*true" "$PROJ_SET" "$USER_SET" 2>/dev/null || continue
      [ -f "$ppath/output-styles/$style.md" ] || continue
      mver=$(jget "$ppath/.claude-plugin/plugin.json" version)
      [ -z "$mver" ] || [ "$mver" = "$pver" ] || continue                  # stale cache dir
      hit_file="$ppath/output-styles/$style.md"
      hit="$hit_file (plugin $pid ${pver:-?})"; break
    done <<EOF
$("$PY" -c 'import json,sys
sys.path.insert(0, sys.argv[3])
from plugin_records import own_record
try: d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception: sys.exit(0)
for pid, entries in (d.get("plugins") or {}).items():
    e = own_record(entries, sys.argv[2])   # not the install of another project on this machine
    if e: print("\t".join([pid, e.get("installPath",""), e.get("version","")]))' "$inst" "$BRAIN" "$CORE/scripts" 2>/dev/null)
EOF
  fi
  if [ -n "$hit" ] && [ -n "${hit_file:-}" ] && ! grep -qE '^force-for-plugin: *true[[:space:]]*$' "$hit_file" 2>/dev/null; then
    say ROT E1 "Output-Style" "'$style' resolvable, but only as a plugin style without 'force-for-plugin: true' — measured on Windows AND macOS 2026-08-04: reaches no response this way ($hit)"
  elif [ -n "$hit" ]; then say OK E1 "Output-Style" "'$style' resolvable: $hit"
  else say ROT E1 "Output-Style" "'$style' declared, but resolves neither in an output-styles/ dir nor in the cache of an installed plugin at the matching version"; fi
fi

# E2 Statusline: wired means a command whose script exists. Not wired at all is WARN,
#    not INFO, since 2026-08-04: the usage statusline is ordered for every brain and the
#    installer travels in core/scripts — a brain that never ran it looked legal for two
#    days (measured on the Windows brain 2026-08-03, one of effect-check's birth defects).
sl=$(jget "$PROJ_SET" statusLine); [ -n "$sl" ] || sl=$(jget "$USER_SET" statusLine)
if [ -z "$sl" ]; then
  if [ -f "$CORE/helpers/statusline.cjs" ]; then
    say WARN E2 "Statusline" "helper sits in core/helpers, but no statusLine in the settings — install: bash core/scripts/install-statusline.sh + restart"
  else
    say INFO E2 "Statusline" "not set up"
  fi
else
  # Quoted form first (the installer quotes the path since 2026-08-04, so a home dir
  # with a space survives) — in the JSON text a quote inside the value appears as \".
  p=$(printf '%s' "$sl" | grep -aoE '\\"[^"\\]*statusline[^"\\]*\.(cjs|js|sh)\\"' | head -1 | sed 's/^\\"//;s/\\"$//')
  [ -n "$p" ] || p=$(printf '%s' "$sl" | grep -aoE '[^ "]*statusline[^ "]*\.(cjs|js|sh)' | head -1)
  p=${p/\$CLAUDE_PROJECT_DIR/$BRAIN}
  if [ -n "$p" ] && [ ! -f "$p" ]; then say ROT E2 "Statusline" "statusLine points to $p — file missing"
  else say OK E2 "Statusline" "wired up${p:+: $p}"; fi
fi

# E3 Hook targets: a hook whose script is missing fails silently, per event, forever.
missing=""
count=0
# A `VAR="$CLAUDE_PROJECT_DIR/…"` prefix sets an environment value (often a directory), not a hook target:
# skipped (an instance read it as a missing script, 2026-11-16). Only an assignment in command-word position
# (identifier name right after the start, a quote or whitespace) is skipped; `--opt=$CLAUDE_PROJECT_DIR/…` stays a target.
assign_re='^[A-Za-z_][A-Za-z0-9_]*='
seen=" "
for p in $(grep -aoE '([^ "\\=;&|(]*=\\?"?)?\$CLAUDE_PROJECT_DIR/[^" \\]+' "$PROJ_SET" 2>/dev/null | sort -u); do
  [[ $p =~ $assign_re ]] && continue
  rel=${p#*\$CLAUDE_PROJECT_DIR/}
  # A state folder is made when it is first needed; a hook that looks into it is no missing script (2026-12-21).
  case "$rel" in .claude-state/*) continue ;; esac
  case "$seen" in *" $rel "*) continue ;; esac
  seen="$seen$rel "
  count=$((count + 1))
  [ -f "$BRAIN/$rel" ] || missing="$missing $rel"
done
if [ "$count" -eq 0 ]; then say INFO E3 "Hook Targets" "no \$CLAUDE_PROJECT_DIR hooks declared"
elif [ -n "$missing" ]; then say ROT E3 "Hook Targets" "$count declared, missing:$missing"
else say OK E3 "Hook Targets" "$count/$count present"; fi

# E4 Memory transport: the snapshot dir is written by `memory-sync.cjs export`.
#    Absent = export has never completed, so memory has never travelled.
snap="$BRAIN/docs/memory-snapshot"
if [ ! -d "$snap" ]; then
  say ROT E4 "Memory Transport" "$snap missing — memory-sync export has never run"
else
  newest=$(ls -t "$snap"/*.md 2>/dev/null | head -1)
  if [ -z "$newest" ]; then say ROT E4 "Memory Transport" "$snap is empty"
  else
    # `date -r <FILE>` is portable here — verified on both sides 2026-08-08 (PR #27 thread):
    # GNU reads -r as --reference=FILE, macOS accepts a file the same way (mtime == stat -f %m).
    # Do NOT confuse with `date -r <epoch>` (BSD-only, broke in loop-watchdog on GNU).
    age=$(( ( $(date +%s) - $(date -r "$newest" +%s) ) / 86400 ))
    say OK E4 "Memory Transport" "$(ls "$snap"/*.md | wc -l | tr -d ' ') file(s), newest $age day(s) old"
  fi
fi

# E5 Rule pointers: a rule that names a file the brain does not have is an instruction
#    the agent cannot follow. Deliberately narrow, because a noisy check trains people to
#    ignore it: only backticked paths that carry a '/' AND start on a known brain top-level
#    are candidates. A bare `AGENTS.md` or a suite-relative `grandma3/SKILL.md` says nothing
#    about where it lives, and paths a brain documents as "does not exist yet, create on
#    demand" are legitimate. WARN, not ROT — a pointer can be aspirational, a missing hook
#    script cannot.
dangling=""
bare=()
checked=0
for f in "$BRAIN/CLAUDE.md" "$BRAIN"/.claude/rules/*.md "$BRAIN"/.claude/rules/*/*.md "$CORE"/rules/*.md; do
  [ -f "$f" ] || continue
  for p in $(grep -oE '`[A-Za-z0-9_.@/-]+\.(md|json|sh|cjs|py)`' "$f" 2>/dev/null | tr -d '`' | sort -u); do
    case "$p" in
      docs/*|config/*|scripts/*|src/*|.claude/*|core/*) ;;
      *) continue ;;
    esac
    checked=$((checked + 1))
    [ -e "$BRAIN/$p" ] || [ -e "$CORE/$p" ] || dangling="$dangling $p"
  done
  # A bare script name (`memory-sync.cjs`) names a carrier without its place; it is a pointer
  # only while a script of that name exists in the brain's or the core's script folders
  # (2026-11-16: memories named carriers deleted weeks earlier, nothing reported them).
  for p in $(grep -oE '`[A-Za-z0-9_.@-]+\.(sh|cjs|py)`' "$f" 2>/dev/null | tr -d '`' | sort -u); do
    checked=$((checked + 1))
    found=""
    for d in "$BRAIN/scripts" "$BRAIN/scripts/hooks" "$CORE/scripts" "$CORE/helpers" "$CORE/helpers/git-hooks"; do
      [ -e "$d/$p" ] && { found=1; break; }
    done
    # a skill's own script (`mt.py` beside its SKILL.md) is a pointer too
    [ -n "$found" ] || [ -z "$(find -L "$BRAIN/.claude/skills" -name "$p" -print -quit 2>/dev/null)" ] || found=1
    [ -n "$found" ] || bare+=("$p")
  done
done
# ... and so is a script a suite ships: the suites come as plugins, their files lie in no folder of the brain
# (2026-12-23: a gate and a tool of two suites stood in the rules and were reported at every scan)
if [ "${#bare[@]}" -gt 0 ]; then
  lost=$("$PY" "$CORE/scripts/plugin_records.py" missing "$BRAIN" ${bare[@]+"${bare[@]}"} 2>/dev/null) || lost="${bare[*]}"
  dangling="$dangling $(printf '%s' "$lost" | tr -d '\r' | tr '\n' ' ')"
fi
dangling=$(printf '%s' "$dangling" | tr ' ' '\n' | sort -u | tr '\n' ' ')
if [ -n "${dangling// /}" ]; then say WARN E5 "Rule Pointers" "$checked checked, resolve nowhere:$dangling"
else say OK E5 "Rule Pointers" "$checked/$checked resolvable"; fi

# E6 Loose commitments: a promise about future behaviour made in chat binds nothing unless a
#    rule carries it (core rule "a commitment becomes rule text in the same turn", measured
#    2026-10-09: two commitments of the last two weeks lived only in chat). WARN, not ROT —
#    the answer is to write the rule or drop the commitment, in the session.
if [ -f "$CORE/scripts/commitments.py" ]; then
  # The transcript scan is the slow part of this file (4.1 s of ~4.5 s, measured 2026-10-11 on a
  # brain with two weeks of sessions) and runs at every session start. Its input is foreign state
  # — every new session adds transcript lines — so no content key exists, only time: at session
  # start (EFFECT_CHECK_BG=1) the verdict comes from a 6 h cache refreshed in the background, and
  # says so with its age. A hand run keeps measuring now.
  if [ "${EFFECT_CHECK_BG:-0}" = "1" ] && [ -f "$CORE/scripts/cached-verdict.sh" ]; then
    cm=$(cd "$BRAIN" && CACHED_VERDICT_STATE="${EFFECT_CHECK_STATE:-$BRAIN/.claude-state}" bash "$CORE/scripts/cached-verdict.sh" \
           commitments --max-age 21600 --background-on-miss \
           -- "$PY" "$CORE/scripts/commitments.py" --repo "$BRAIN" --days "${COMMITMENT_DAYS:-14}" 2>/dev/null)
  else
    cm=$(cd "$BRAIN" && "$PY" "$CORE/scripts/commitments.py" --repo "$BRAIN" --days "${COMMITMENT_DAYS:-14}" 2>/dev/null)
  fi
  reused=$(printf '%s\n' "$cm" | sed -n 's/^ *(\(reused: .*\))$/\1/p' | head -1)
  loose=$(printf '%s\n' "$cm" | sed -n 's/^commitments summary: .*loose=\([0-9]*\).*/\1/p')
  if [ -z "$loose" ] && [ "${EFFECT_CHECK_BG:-0}" = "1" ]; then say INFO E6 "Loose Commitments" "first scan running in the background — result at the next session start"
  elif [ -z "$loose" ]; then say INFO E6 "Loose Commitments" "not checked (no transcripts readable)"
  elif [ "$loose" -gt 0 ]; then say WARN E6 "Loose Commitments" "$loose in ${COMMITMENT_DAYS:-14} days without a rule carrying them: $(printf '%s\n' "$cm" | grep -a '^loose commitment' | head -3 | cut -c1-160 | tr '\n' ' ')${reused:+ ($reused)}"
  else say OK E6 "Loose Commitments" "$(printf '%s\n' "$cm" | sed -n 's/^commitments summary: //p')${reused:+ ($reused)}"; fi
fi

echo "=== EFFECT: $([ $fail -eq 0 ] && echo "ALL GREEN" || echo "AT LEAST ONE ROT") ==="
exit $fail
