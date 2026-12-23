#!/usr/bin/env bash
# Fixture for scripts/code-scanning-alerts.sh with a fake `gh` on PATH. Both directions:
# open alerts are named with their folder, a clean owner stays silent, a repo without a
# scanner (404) is skipped, and a failed repo listing says NOT checked instead of silence.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
S="$HERE/code-scanning-alerts.sh"
fails=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1 — $2"; fails=$((fails + 1)); }
has()   { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "missing [$2] in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "unexpected [$2]" ;; *) ok "$1" ;; esac; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# fake gh: `repo list` prints $FAKE_REPOS (or fails when FAKE_LIST_FAIL=1); `api` answers
# from $T/alerts-<repo> (code scanning) or $T/<kind>-<repo> — a missing file is a 404, the way a repo without a scanner answers.
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = repo ]; then
  [ "${FAKE_LIST_FAIL:-0}" = 1 ] && exit 1
  printf '%s\n' $FAKE_REPOS; exit 0
fi
if [ "$1" = api ]; then
  repo=$(printf '%s' "$2" | cut -d/ -f3)
  case "$2" in */code-scanning/*) f="$FAKE_DIR/alerts-$repo" ;; *) f="$FAKE_DIR/$(printf '%s' "$2" | cut -d/ -f4)-$repo" ;; esac
  case "$2" in *ref=refs/heads/train/next*) f="$f-train" ;; esac
  [ -f "$f.fail" ] && { echo "HTTP 403" >&2; exit 1; }
  case "$f" in *-train) [ -f "$f" ] || exit 0 ;; esac   # no such branch: GitHub answers with an empty list
  [ -f "$f" ] || { echo "HTTP 404" >&2; exit 1; }
  cat "$f"; exit 0
fi
exit 2
EOF
chmod +x "$T/bin/gh"
run() { PATH="$T/bin:$PATH" FAKE_DIR="$T" bash "$S" owner 2>&1; }

echo "open alerts are named, with their folder"
printf '%s\n' "1 skills/vendored" "2 skills/vendored" "3 skills/vendored" > "$T/alerts-core"
: > "$T/alerts-clean"
out="$(FAKE_REPOS="core clean noscanner" run)"
has   "one line with the total" "!! security alerts: 3 open alert(s)" "$out"
has   "repo and folder named" "core 3 (skills/vendored)" "$out"
hasnt "a clean repo is not named" "clean" "$out"
hasnt "a repo without a scanner is skipped" "noscanner" "$out"

echo "negative control: nothing open -> silence"
out="$(FAKE_REPOS="clean noscanner" run)"
[ -z "$out" ] && ok "no output when all is clean" || bad "no output when all is clean" "$out"

echo "clean on main, open on the rolling branch"
printf '%s\n' "7 helpers" "8 helpers" > "$T/alerts-clean-train"
out="$(FAKE_REPOS="clean" run)"
has "an alert on train/next is named with its branch" "clean 2 (helpers, train/next)" "$out"
has "the printed command reaches that branch" "ref=refs/heads/train/next" "$out"
rm "$T/alerts-clean-train"

echo "open on both: an alert of the rolling branch is named beside main's, and none is counted twice"
printf '%s\n' "3 skills/vendored" "9 helpers" > "$T/alerts-core-train"
out="$(FAKE_REPOS="core" run)"
has "main's three and the one more" "4 open alert(s) — core 3 (skills/vendored) · core 1 (helpers, train/next)" "$out"
rm "$T/alerts-core-train"

echo "the second read fails -> says so, never silence"
: > "$T/alerts-clean-train.fail"
out="$(FAKE_REPOS="clean" run)"
has "NOT checked names branch and repo" "train/next NOT checked for clean" "$out"
rm "$T/alerts-clean-train.fail"

echo "a dependency and a secret alert count too, also where code scanning is off (2026-12-13)"
printf '%s\n' "1 dependency mcp/package-lock.json" "2 dependency mcp/package-lock.json" > "$T/dependabot-suite"
echo "5 secret GitHub Personal Access Token" > "$T/secret-scanning-suite"
out="$(FAKE_REPOS="suite core" run)"
has "all kinds in one line" "6 open alert(s) — suite 1 (secret GitHub Personal Access Token) · suite 2 (dependency mcp/package-lock.json) · core 3 (skills/vendored)" "$out"

echo "no repo answers -> says NOT checked"
has "NOT checked when nothing answered" "security alerts: NOT checked - no repo" "$(FAKE_REPOS="noscanner" run)"

echo "listing fails -> says NOT checked, never silence"
out="$(FAKE_LIST_FAIL=1 FAKE_REPOS="core" run)"
has "NOT checked line" "security alerts: NOT checked - listing" "$out"

echo
if [ "$fails" -eq 0 ]; then echo "test-code-scanning-alerts: all checks passed"; exit 0; fi
echo "test-code-scanning-alerts: $fails check(s) FAILED"; exit 1
