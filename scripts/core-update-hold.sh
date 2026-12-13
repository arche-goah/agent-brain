#!/usr/bin/env bash
# core-update-hold.sh — the ONE reader of the standing holds on a core update of a brain. Run in the brain root (cwd);
# prints the first hold reason, or the sentinel `-` when no standing hold applies; exit 0. A caller reads ONLY `-` as
# "no hold": empty output or another exit code (a broken, truncated or failing reader) holds (delta review of #1009).
#
# Readers: helpers/session-bootup.sh (the automatic update at a start; it keeps its own start-only checks - the hook
# source, the quiet hours after a failed run, a missing brain-update.sh, the lock it takes) and scripts/release.sh tag
# (the releasing brain's update; it takes the start's lock for its run). Before 2026-12-13 the holds lived in the bootup
# block only, and release.sh ran brain-update.sh past every one of them (content review of #1009, blocking 1: a release
# on a held show machine moved core/ and pushed the pin anyway).
#
# The holds, in this order - every one fails CLOSED (review of #670, 2026-11-25):
#   core/ has local changes · core/ on a branch (work in progress there) · core/ carries no tags (a shallow or tagless
#   clone; the hold would never lift) · the machine profile config/machines/<key>.md says `- Session pull: off` or
#   `- Core update: off` (scripts/machine-key.sh) · .claude/rules/core-update.json: "auto" not true, or "hold_until" a
#   date not yet past; a file that exists and cannot be read as a hold holds · BRAIN_UPDATE_AUTO_OFF set.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # a run probe, not existence (docs/os-traps.md OS-17)
hold() { printf '%s\n' "$1"; exit 0; }

[ -n "$(git -C core status --porcelain 2>/dev/null | head -n 1)" ] && hold "core/ has local changes"
branch=$(git -C core symbolic-ref -q --short HEAD 2>/dev/null)
[ -n "$branch" ] && hold "core/ is on branch $branch (work in progress there)"
[ -z "$(git -C core tag -l 2>/dev/null | head -n 1)" ] && \
  hold "core/ carries no tags (a shallow or tagless clone) - run bash core/scripts/brain-update.sh by hand once, it fetches them"
if [ -f "$here/machine-key.sh" ]; then
  # shellcheck source=machine-key.sh
  key=$(. "$here/machine-key.sh" 2>/dev/null && machine_key 2>/dev/null)
  if [ -n "$key" ] && [ -f "config/machines/$key.md" ] && \
     tr -d '\r' < "config/machines/$key.md" | grep -aiqE '^- (Session pull|Core update):[[:space:]]*off'; then
    hold "switched off on this machine (config/machines/$key.md)"
  fi
fi
if [ -e ".claude/rules/core-update.json" ]; then
  h=$("$PY" -c '
import datetime, json, re
p = ".claude/rules/core-update.json"
try:
    raw = open(p, "rb").read()
    enc = "utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig"
    d = json.loads(raw.decode(enc))
except Exception as e:
    print("%s exists but is not readable as a hold (%s) - fix it; it holds until then" % (p, type(e).__name__)); raise SystemExit
if not isinstance(d, dict):
    print("%s is no JSON object - fix it; it holds until then" % p); raise SystemExit
d = {str(k).lower(): v for k, v in d.items()}
why = str(d.get("reason") or "no reason given")
if "auto" in d and d["auto"] is not True:
    print("%s sets auto %s (%s)" % (p, json.dumps(d["auto"]), why))
elif "hold_until" in d:
    u = str(d["hold_until"])
    try:
        ok = bool(re.fullmatch(r"\d{4}-\d{2}-\d{2}", u)) and datetime.date.fromisoformat(u)
    except ValueError:
        ok = False
    if not ok:
        print("%s hold_until %s is no YYYY-MM-DD date - fix it; it holds until then" % (p, json.dumps(u)))
    elif u >= datetime.date.today().isoformat():
        print("held until %s by %s (%s)" % (u, p, why))
    else:
        print("-")
else:
    print("-")
' 2>/dev/null | tr -d '\r')
  [ -z "$h" ] && hold ".claude/rules/core-update.json could not be read (no working Python) - it holds"
  [ "$h" != "-" ] && hold "$h"
fi
[ -n "${BRAIN_UPDATE_AUTO_OFF:-}" ] && hold "BRAIN_UPDATE_AUTO_OFF is set"
printf '%s\n' "-"   # the explicit no-hold answer - silence is never read as one
exit 0
