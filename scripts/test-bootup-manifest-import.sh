#!/usr/bin/env bash
# covers: session-bootup
# Fixture: the session start names a brain whose CLAUDE.md does not import @core/rules/manifest.md (existing brains do
# not get the template's import by themselves - Windows review of #918, C6), stays silent when the import stands or when
# the pinned core has no rules/manifest.md, and says "not checked" with no CLAUDE.md. Runs the REAL block cut out of
# helpers/session-bootup.sh in a throwaway brain folder.
# Usage: bash scripts/test-bootup-manifest-import.sh   (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
. "$HERE/fixture-lib.sh"
SRC="$ROOT/helpers/session-bootup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^# Manifest import (2026-12-10/,/^fi$/p' "$SRC" > "$T/block.sh"
[ -s "$T/block.sh" ] || { bad "manifest-import block not found in session-bootup.sh"; fixture_end; exit 1; }

brain() { # $1 name, $2 "core" to carry rules/manifest.md, $3 CLAUDE.md text or "-" for none
  mkdir -p "$T/$1/core/rules"
  [ "$2" = core ] && : > "$T/$1/core/rules/manifest.md"
  [ "$3" = "-" ] || printf '%s\n' "$3" > "$T/$1/CLAUDE.md"
}
run() { (cd "$T/$1" && bash "$T/block.sh"); }

brain missing core "@core/rules/thinking-protocol.md
@core/rules/working-rules.md"
out=$(run missing)
case "$out" in *"!! manifest import:"*"@core/rules/manifest.md"*) ok "CLAUDE.md without the import: named";; *) bad "CLAUDE.md without the import: '$out'";; esac

brain present core "@core/rules/manifest.md
@core/rules/thinking-protocol.md"
out=$(run present)
[ -z "$out" ] && ok "CLAUDE.md with the import: silent" || bad "CLAUDE.md with the import: printed '$out'"

# Control: a mention that is no import (the path without the @) does not satisfy the check.
brain mention core "Essenz in jedem Kontext: core/rules/manifest.md (kein Import)"
out=$(run mention)
case "$out" in *"!! manifest import:"*) ok "control: the path without @ is no import";; *) bad "control: the path without @ passed ('$out')";; esac

brain nofile core -
out=$(run nofile)
case "$out" in "note: manifest import not checked"*) ok "no CLAUDE.md: says not checked";; *) bad "no CLAUDE.md: '$out'";; esac

brain oldpin nocore "@core/rules/thinking-protocol.md"
out=$(run oldpin)
[ -z "$out" ] && ok "pinned core without rules/manifest.md: silent" || bad "pinned core without rules/manifest.md: printed '$out'"

fixture_end
