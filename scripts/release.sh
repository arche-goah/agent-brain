#!/usr/bin/env bash
# release.sh — the core's release path as ONE script: the release wagon rides in the train, the tag follows the merge.
#
#   release.sh wagon X.Y.Z [CHANNEL]   in a train worktree (branch train/*): assemble the changelog, set the version
#                                      line of .claude-plugin/plugin.json and the CHANNEL's ref (default
#                                      brain-core-next) in .claude-plugin/marketplace.json to vX.Y.Z, one commit.
#                                      Refused unless the commit is release-only (helpers/release-only.cjs).
#   release.sh tag X.Y.Z [CHANNEL]     after the train merged: fetch, tag origin/main as vX.Y.Z, push the tag, then the
#                                      pin check: the tag's plugin.json says X.Y.Z and the CHANNEL's ref on main is vX.Y.Z.
#   release.sh check X.Y.Z [CHANNEL]   the pin check alone (exit 0 = pinned).
#
# WHY (measured 2026-12-09, release 2.1.9; docs of the operator's instance: release path inventory, 74 checks): a
# version line and a changelog hit 16 holds - a release PR on its own branch got no macOS/Windows CI the ruleset
# demands, the pin rode a second PR with the same gap, and the steps lived as prose in skill pr-watchdog. The train
# carries the full OS matrix and the one review round; the wagon on top is release-only and inherits both. The
# self-pin (a ref equal to the version being cut) is already green in scripts/suite-check.py. Every security check
# stays where it is: leak scan, name guard, CI on both systems, the other instance's content review, the operator's
# word at the cut (guard train_start_operator_word), tag = version = changelog (CI release-tag), pin = tag (here).
#
# Run from the core clone or worktree (cwd). Exit 0 done, 1 refused or check red, 2 usage.
set -u
die() { echo "release.sh: $*" >&2; exit 1; }
[ $# -ge 2 ] || { sed -n 2,9p "$0" >&2; exit 2; }
CMD="$1"; VER="${2#v}"; CHAN="${3:-brain-core-next}"; TAG="v$VER"
D="$(cd "$(dirname "$0")/.." && pwd)"
# node and python on Windows cannot open a Git Bash path (docs/os-traps.md OS-3/OS-19): hand them the native form
if command -v cygpath >/dev/null 2>&1; then DN="$(cygpath -m "$D")"; else DN="$D"; fi
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "release.sh: version X.Y.Z, got $VER" >&2; exit 2; }
PY=python3
"$PY" -c "import sys" >/dev/null 2>&1 || PY=python  # a run probe, not existence: python3 on Windows can be the Store stub (docs/os-traps.md OS-17)

pin_check() { # $1 = git ref holding the marketplace (origin/main)
  local v ref
  v="$(git show "$TAG:.claude-plugin/plugin.json" 2>/dev/null | "$PY" -c 'import json,sys; print(json.load(sys.stdin).get("version",""))')"
  [ "$v" = "$VER" ] || { echo "PIN-CHECK RED: tag $TAG missing or its plugin.json says '$v'"; return 1; }
  ref="$(git show "$1:.claude-plugin/marketplace.json" 2>/dev/null | "$PY" -c 'import json,sys
c=sys.argv[1]
print(next((p["source"].get("ref","") for p in json.load(sys.stdin)["plugins"] if p.get("name")==c), ""))' "$CHAN")"
  [ "$ref" = "$TAG" ] || { echo "PIN-CHECK RED: $CHAN on $1 pins '$ref', not $TAG"; return 1; }
  echo "PIN-CHECK GREEN: $TAG = plugin.json $VER, $CHAN on $1 pins $TAG"
}

case "$CMD" in
  wagon)
    case "$(git rev-parse --abbrev-ref HEAD)" in train/*) ;; *) die "the wagon rides on a train/* branch (full OS matrix), not on $(git rev-parse --abbrev-ref HEAD)";; esac
    [ -z "$(git status --porcelain)" ] || die "worktree not clean"
    git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG exists already"
    base="$(git rev-parse HEAD)"
    "$PY" "$DN/scripts/changelog-assemble.py" "$VER" --root "$DN" || die "changelog-assemble refused"
    RS_ROOT="$DN" RS_VER="$VER" RS_CHAN="$CHAN" "$PY" - <<'PYEOF' || die "version or pin line not written"
import json, os, pathlib, re, sys
# values come in the environment, never as argv after `-` (docs/os-traps.md OS-6)
root, ver, chan = pathlib.Path(os.environ["RS_ROOT"]), os.environ["RS_VER"], os.environ["RS_CHAN"]
p = root / ".claude-plugin" / "plugin.json"
s = p.read_text(encoding="utf-8")
s2 = re.sub(r'("version"\s*:\s*")[^"]*(")', r'\g<1>' + ver + r'\g<2>', s, count=1)
m = root / ".claude-plugin" / "marketplace.json"
t = m.read_text(encoding="utf-8")
i = t.find('"name": "%s"' % chan)
if i < 0 or s2 == s and ('"version": "%s"' % ver) not in s:
    sys.exit(1)
j = t.find('"ref"', i)
t2 = t[:j] + re.sub(r'("ref"\s*:\s*")[^"]*(")', r'\g<1>v' + ver + r'\g<2>', t[j:], count=1)
p.write_text(s2, encoding="utf-8"); m.write_text(t2, encoding="utf-8")
PYEOF
    git add -A CHANGELOG.md changelog.d .claude-plugin/plugin.json .claude-plugin/marketplace.json
    git commit -q -m "chore: release $VER" || die "commit failed"
    node "$DN/helpers/release-only.cjs" "$DN" "$base" HEAD || die "the wagon is not release-only - reset it: git reset --hard $base"
    echo "WAGON: $(git rev-parse --short HEAD) chore: release $VER on $(git rev-parse --abbrev-ref HEAD) - push, one CI + review round at this head, merge, then: release.sh tag $VER"
    ;;
  tag)
    git fetch -q --tags origin main || die "fetch failed"
    [ "$(git show origin/main:.claude-plugin/plugin.json | "$PY" -c 'import json,sys; print(json.load(sys.stdin)["version"])')" = "$VER" ] \
      || die "origin/main does not carry version $VER - the train with the wagon is not merged"
    if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
      [ "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse origin/main)" ] || die "tag $TAG exists on another commit"
    else
      git tag -a "$TAG" -m "$TAG" origin/main || die "tag failed"
      git push -q origin "refs/tags/$TAG" || die "tag push failed"
    fi
    pin_check origin/main
    ;;
  check) git fetch -q --tags origin main; pin_check origin/main ;;
  *) sed -n 2,9p "$0" >&2; exit 2 ;;
esac
