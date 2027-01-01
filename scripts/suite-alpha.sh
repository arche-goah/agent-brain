#!/usr/bin/env bash
# Trigger: by hand - to run a suite's merged main as a local alpha, and back
# suite-alpha.sh — run a tool suite's merged main as a LOCAL ALPHA on top of its marketplace plugin, and back.
#
# Operator order 2026-12-06 (question tool, in a grandMA3 session): "wir nehmen hier bitte auch gemergets main der
# suite als lokales alpha. der beta schnitt/tag kommt von uns auf meine entscheidung. stable entscheidest du nach
# sinnvollen kriterien selbst." The beta tag and the stable pin stay where they are; this switches only the brain.
#
# The way (measured from the Claude Code plugin docs, 2026-12-06): a marketplace added from a LOCAL DIRECTORY whose
# plugin entry has a relative `./<dir>` source loads that plugin IN PLACE - no copy into ~/.claude/plugins/cache -, and
# an edit takes effect at the next session start or after `/reload-plugins`. So the alpha marketplace is one directory
# (SUITE_ALPHA_HOME, default ~/.agent-brain-suite-alpha) holding a clone per suite at origin/main and a
# `.claude-plugin/marketplace.json` that lists `<plugin>-alpha` with source `./<suite>`. Every state change goes through
# the `claude plugin` CLI (marketplace add, install/uninstall --scope local, enable/disable --scope local): no hand edit of
# harness files. The marketplace plugin `<plugin>-next` is disabled for THIS brain only (--scope local beats the
# project's enabledPlugins) and enabled again by `off`; its pin is never touched.
#
#   suite-alpha.sh <suite> status          which commit runs, alpha on/off, clone vs origin/main, servers older than the clone
#   suite-alpha.sh <suite> on [--until YYYY-MM-DD]   clone/fast-forward to origin/main, install the alpha, declare it
#   suite-alpha.sh <suite> on --pr <n>     run the head of the OPEN suite PR <n> instead of main (operator 2026-12-10:
#                                          a PR is tried as a local alpha before it merges); the clone is detached at it
#   suite-alpha.sh <suite> update          fast-forward the clone to origin/main (then /reload-plugins or a new session);
#                                          in PR mode: follow the PR head, and back to main once it is merged or closed
#   suite-alpha.sh all update              every suite whose alpha is on; the session start runs it detached
#   suite-alpha.sh <suite> off             uninstall the alpha, enable the marketplace plugin again, drop the declaration
#
# <suite> is a key of config/ecosystem.json `repos` (kind suite: `remote`, `consumer_plugin` = <plugin>-next@<mkt>).
# Refuses: a dirty clone, a clone with commits origin/main does not have (ahead or diverged; the recorded PR head is
# the one exception), a PR that is not open, a PR state that cannot be read, a suite without remote or consumer plugin. The alpha is declared in .claude/rules/local-machinery.json as `plugin:<plugin>-alpha@suite-alpha`
# (kind test, `until` = --until or 14 days, record .claude-state/suite-alpha.jsonl - one line per run of this script).
# Seams for the fixture: CLAUDE_BIN (the claude binary), GH_BIN, PS_BIN, SUITE_ALPHA_HOME, BRAIN_ROOT. Needs git, python,
# claude, and gh for the PR mode.
set -uo pipefail

PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
CLAUDE="${CLAUDE_BIN:-claude}"
BRAIN="${BRAIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
[ -f "$BRAIN/config/ecosystem.json" ] || BRAIN="$(cd "$(dirname "$0")/.." && pwd)"
HOMEDIR="${SUITE_ALPHA_HOME:-$HOME/.agent-brain-suite-alpha}"
MKT=suite-alpha

die() { echo "suite-alpha: $*" >&2; exit 2; }
[ $# -ge 2 ] || die "usage: suite-alpha.sh <suite> status|on|update|off [--until YYYY-MM-DD]"
SUITE="$1"; CMD="$2"; shift 2
UNTIL=""; PR=""
while [ $# -gt 0 ]; do case "$1" in --until) UNTIL="${2:-}"; shift 2 ;; --pr) PR="${2:-}"; shift 2 ;; *) die "unknown argument $1" ;; esac; done
# Every alpha that is on (2026-12-21: nothing ran `update`, an alpha switched on 2026-12-07 stood 14 days on that commit).
if [ "$SUITE" = all ]; then
  [ "$CMD" = update ] || die "all goes with update"
  rc=0
  for d in "$HOMEDIR"/*/.git; do
    [ -d "$d" ] || continue
    s="$(basename "$(dirname "$d")")"
    case "$(bash "$0" "$s" status 2>/dev/null)" in *"-alpha@$MKT enabled,"*) bash "$0" "$s" update || rc=1 ;; esac
  done
  exit "$rc"
fi
[[ -z "$PR" || "$PR" =~ ^[0-9]+$ ]] || die "--pr takes a PR number"
[ -z "$PR" ] || [ "$CMD" = on ] || die "--pr goes with on"

# remote and consumer plugin from the brain's ecosystem record
read -r REMOTE NEXT < <(SUITE="$SUITE" ECO="$(native "$BRAIN/config/ecosystem.json")" "$PY" -c '
import json, os
r = (json.load(open(os.environ["ECO"], encoding="utf-8")).get("repos") or {}).get(os.environ["SUITE"]) or {}
print(r.get("remote") or "-", r.get("consumer_plugin") or "-")' 2>/dev/null | tr -d '\r') || die "config/ecosystem.json not readable"   # native Python on Windows ends the line with \r\n; read strips only \n (OS trap: CR from a native process read by bash)
[ "${REMOTE:--}" != - ] || die "$SUITE has no remote in config/ecosystem.json"
[ "${NEXT:--}" != - ] || die "$SUITE has no consumer_plugin in config/ecosystem.json (the marketplace plugin it replaces)"
BASE="${NEXT%%@*}"; BASE="${BASE%-next}"
ALPHA="$BASE-alpha@$MKT"
CLONE="$HOMEDIR/$SUITE"
DECL="plugin:$ALPHA"
PRFILE="$HOMEDIR/$SUITE.pr"   # "<n> <sha>" while the clone runs a PR head; outside the clone, so the clone stays clean
PR_N=""; PR_SHA=""
[ -f "$PRFILE" ] && read -r PR_N PR_SHA < "$PRFILE"
# owner/repo of a GitHub remote, the form gh -R takes; any other remote is handed over as it is
REPO_ID="$(printf '%s' "$REMOTE" | sed -E 's#\.git$##; s#^.*github\.com[:/]##')"
pr_state() { "${GH_BIN:-gh}" pr view "$1" -R "$REPO_ID" --json state --jq .state 2>/dev/null | tr -d '\r'; }
checkout_pr() {   # $1 PR number
  git -C "$CLONE" fetch -q origin "refs/pull/$1/head" || die "fetch of PR #$1 failed"
  git -C "$CLONE" checkout -q --detach FETCH_HEAD || die "checkout of PR #$1 failed"
  printf '%s %s\n' "$1" "$(git -C "$CLONE" rev-parse HEAD)" > "$PRFILE"
}
back_to_main() {
  [ -f "$PRFILE" ] || return 0
  git -C "$CLONE" checkout -q main || die "checkout of main failed"
  rm -f "$PRFILE"; PR_N=""; PR_SHA=""
}

record() { mkdir -p "$BRAIN/.claude-state" && printf '{"ts":"%s","suite":"%s","cmd":"%s","commit":"%s","result":"%s"}\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SUITE" "$CMD" "${1:-}" "${2:-}" >> "$BRAIN/.claude-state/suite-alpha.jsonl"; }

# a clone that is dirty or has commits origin/main lacks is refused - this is a consumer checkout, never a workplace
clone_check() {
  [ -d "$CLONE/.git" ] || return 0
  [ -z "$(git -C "$CLONE" status --porcelain)" ] || die "$CLONE has local changes - refused (a consumer clone is never edited)"
  git -C "$CLONE" fetch -q origin main || die "fetch of $REMOTE failed"
  [ -n "$PR_SHA" ] && [ "$(git -C "$CLONE" rev-parse HEAD)" = "$PR_SHA" ] && return 0
  local ahead; ahead=$(git -C "$CLONE" rev-list --count origin/main..HEAD)
  [ "$ahead" = 0 ] || die "$CLONE has $ahead commit(s) origin/main does not have - refused"
}
fast_forward() {
  if [ -d "$CLONE/.git" ]; then git -C "$CLONE" merge -q --ff-only origin/main || die "fast-forward to origin/main failed"
  else mkdir -p "$HOMEDIR" && git clone -q --branch main "$REMOTE" "$CLONE" || die "clone of $REMOTE failed"; fi
}
write_marketplace() {
  mkdir -p "$HOMEDIR/.claude-plugin"
  MF="$(native "$HOMEDIR/.claude-plugin/marketplace.json")" NAME="$BASE-alpha" SRC="./$SUITE" OWNER="${MKT_OWNER:-local}" "$PY" -c '
import json, os
p = os.environ["MF"]
try:
    m = json.load(open(p, encoding="utf-8"))
except Exception:
    m = {"name": "suite-alpha", "owner": {"name": os.environ["OWNER"]}, "plugins": []}
m["plugins"] = [x for x in m.get("plugins", []) if x.get("name") != os.environ["NAME"]]
m["plugins"].append({"name": os.environ["NAME"], "source": os.environ["SRC"],
                     "description": "LOCAL ALPHA - the suite merged main, loaded in place (suite-alpha.sh)"})
open(p, "w", encoding="utf-8", newline="\n").write(json.dumps(m, indent=2) + "\n")'
}
declare_alpha() {   # $1 on|off
  LM="$(native "$BRAIN/.claude/rules/local-machinery.json")" KEY="$DECL" MODE="$1" UNTIL="$UNTIL" SUITE="$SUITE" PR="$PR" "$PY" -c '
import datetime, json, os
p = os.environ["LM"]
try:
    d = json.load(open(p, encoding="utf-8"))
except FileNotFoundError:
    d = {}
a = d.setdefault("alpha", {})
if os.environ["MODE"] == "off":
    a.pop(os.environ["KEY"], None)
else:
    until = os.environ["UNTIL"] or (datetime.date.today() + datetime.timedelta(days=14)).isoformat()
    a[os.environ["KEY"]] = {"until": until, "kind": "test", "record": ".claude-state/suite-alpha.jsonl",
        "why": ("The head of open PR #" + os.environ["PR"] + " of " if os.environ["PR"] else "The merged main of ") + os.environ["SUITE"] + " runs as a local alpha on top of its marketplace plugin "
               "(scripts/suite-alpha.sh; the beta tag and the stable pin are untouched). Off: suite-alpha.sh "
               + os.environ["SUITE"] + " off."}
open(p, "w", encoding="utf-8", newline="\n").write(json.dumps(d, ensure_ascii=False, indent=2) + "\n")'
}
known_marketplace() { "$CLAUDE" plugin marketplace list 2>/dev/null | grep -aq "$MKT"; }
enabled_state() {   # prints the enabledPlugins value of an id across user < project < local (the harness order)
  # one reader of the layers (scripts/settings_layers.py; settings-layers-test.py refuses a new own layer list)
  ID="$1" B="$(native "$BRAIN")" H="$(native "$HOME")" SL="$(native "$(cd "$(dirname "$0")" && pwd)")" "$PY" -c '
import os, sys
sys.path.insert(0, os.environ["SL"])
import settings_layers
v = settings_layers.enabled_plugins(os.environ["B"], os.environ["H"]).get(os.environ["ID"])
print({True: "enabled", False: "disabled", None: "not set"}[v])'
}

# The clone is loaded in place, but a server reads its code once, at its start. The session start moves the clone while the client
# is already starting the servers: 2026-12-27 one started at 18:09:58, the clone moved at 18:10:01, and `status` said "0 behind"
# while a fixed tool still counted wrong. $1 = only servers younger than that many minutes (the ones of a start), empty = all.
older_servers() {
  local at list
  # Git Bash's ps knows neither -x nor these columns: say so and go on, `update` must not end red for it (Windows review of #1322)
  list=$("${PS_BIN:-ps}" -axo pid=,etime=,command= 2>/dev/null) || {
    echo "suite-alpha $SUITE: not checked here whether a server is older than the clone (no process list with start times)"; return 0; }
  at=$(git -C "$CLONE" log -g -1 --date=unix --format=%gd 2>/dev/null | sed 's/.*{\([0-9]*\)}.*/\1/')
  printf '%s\n' "$list" | AT="${at:-0}" DIR="$(native "$CLONE")/" MAX="${1:-}" NAME="$SUITE" "$PY" -c '
import os, sys, time
at, now, old, dark = int(os.environ["AT"]), time.time(), [], []
for row in sys.stdin.buffer.read().decode("utf-8", "replace").splitlines():
    f = row.split(None, 2)
    if len(f) < 3 or os.environ["DIR"] not in f[2].replace(chr(92), "/") or not f[0].isdigit():
        continue
    if not f[1].replace("-", "").replace(":", "").isdigit():   # `??`: a start time nobody knows
        dark.append(f[0])
        continue
    days, _, clock = f[1].rpartition("-")
    sec = 0
    for x in clock.split(":"):
        sec = sec * 60 + int(x)
    sec += int(days or 0) * 86400
    if now - sec < at and (not os.environ["MAX"] or sec < int(os.environ["MAX"]) * 60):
        old.append(time.strftime("%d.%m. %H:%M:%S", time.localtime(now - sec)) + " (pid " + f[0] + ")")
if old:
    print("suite-alpha " + os.environ["NAME"] + ": /mcp needed - started before the clone moved at "
          + time.strftime("%H:%M:%S", time.localtime(at)) + ", so on the older code: " + ", ".join(old))
if dark:
    print("suite-alpha " + os.environ["NAME"] + ": start time not readable, not checked: pid " + ", ".join(dark))'
}

case "$CMD" in
  status)
    head=-; behind=-
    if [ -d "$CLONE/.git" ]; then
      head=$(git -C "$CLONE" rev-parse --short=8 HEAD)
      git -C "$CLONE" fetch -q origin main 2>/dev/null && behind=$(git -C "$CLONE" rev-list --count HEAD..origin/main)
    fi
    echo "suite-alpha $SUITE: alpha $ALPHA $(enabled_state "$ALPHA"), marketplace plugin $NEXT $(enabled_state "$NEXT")"
    echo "  clone $CLONE: $( [ "$head" = - ] && echo "absent" || echo "at $head, $behind behind origin/main")"
    [ "$head" = - ] || older_servers
    [ -z "$PR_N" ] || { s="$(pr_state "$PR_N")"; echo "  runs PR #$PR_N (${s:-state not readable}), not main"; }
    # the record measures a running alpha; a status with the alpha off writes nothing (status stays read-only)
    if [ "$(enabled_state "$ALPHA")" = enabled ]; then record "$head" status; fi ;;
  on)
    if [ -n "$PR" ]; then
      s="$(pr_state "$PR")"; [ "$s" = OPEN ] || die "PR #$PR is not open (${s:-state not readable}) - nothing changed"
    fi
    clone_check; back_to_main; fast_forward
    [ -z "$PR" ] || checkout_pr "$PR"
    write_marketplace
    known_marketplace || "$CLAUDE" plugin marketplace add "$(native "$HOMEDIR")" --scope user || die "marketplace add failed"
    "$CLAUDE" plugin install "$ALPHA" --scope local || die "install of $ALPHA failed"
    # the CLI refuses to disable what is already disabled (measured 2026-12-21: a second `on --pr` switched the clone, then
    # ended rc 2 undeclared): the state decides, not the exit code
    "$CLAUDE" plugin disable "$NEXT" --scope local || [ "$(enabled_state "$NEXT")" = disabled ] || die "disable of $NEXT failed - the alpha and the marketplace plugin ship the same tools; run off"
    declare_alpha on
    c=$(git -C "$CLONE" rev-parse --short=8 HEAD); record "$c" on
    echo "suite-alpha $SUITE: ON at $c (${PR:+PR #}${PR:-origin/main}) as $ALPHA; $NEXT disabled for this brain. Takes effect at the next session start or /reload-plugins." ;;
  update)
    [ -d "$CLONE/.git" ] || die "no alpha clone for $SUITE - run on first"
    clone_check
    src=origin/main
    if [ -n "$PR_N" ]; then
      s="$(pr_state "$PR_N")"
      case "$s" in
        OPEN) checkout_pr "$PR_N"; src="PR #$PR_N" ;;
        MERGED|CLOSED) echo "suite-alpha $SUITE: PR #$PR_N is $s - back to origin/main"; back_to_main; fast_forward ;;
        *) die "state of PR #$PR_N not readable - the clone stays at it, check gh" ;;
      esac
    else fast_forward; fi
    c=$(git -C "$CLONE" rev-parse --short=8 HEAD); record "$c" update
    echo "suite-alpha $SUITE: clone at $c ($src). Loaded in place: /reload-plugins or a new session picks it up."
    older_servers 15 ;;
  off)
    "$CLAUDE" plugin uninstall "$ALPHA" --scope local || echo "suite-alpha: uninstall of $ALPHA reported an error - check status" >&2
    "$CLAUDE" plugin enable "$NEXT" --scope local || [ "$(enabled_state "$NEXT")" = enabled ] || die "enable of $NEXT failed"
    [ -d "$CLONE/.git" ] && [ -z "$(git -C "$CLONE" status --porcelain)" ] && back_to_main
    declare_alpha off
    record "" off
    echo "suite-alpha $SUITE: OFF - $NEXT runs again (the clone stays in $CLONE for the next on)." ;;
  *) die "unknown command $CMD (status|on|update|off)" ;;
esac
