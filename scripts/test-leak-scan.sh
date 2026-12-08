#!/usr/bin/env bash
# Fixture for scripts/leak-scan.py: the three surfaces (tree, --commits, --text), the
# watch list from LEAK_NAMES_JSON, redaction in CI, and LEAK_NAMES_REQUIRED.
# Why: before the second history cut (2026-10-18) the repo held 84 commits with a private
# author address and 22 messages naming people while the scan stayed green — it read files
# only, knew no email class, and ran without a names list in CI.
# Sandbox only (bash, git, mktemp, python). Exit 0 = all pass.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCAN="$HERE/leak-scan.py"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

R="$TMP/repo"
git -c init.defaultBranch=main init -q "$R"
git -C "$R" config core.autocrlf false
# Addresses are built at run time so this file itself carries none.
PRIV="kim.sample@$(printf 'mail').$(printf 'net')"
NOREPLY="1+kim@users.noreply.github.com"
git -C "$R" config user.email "$NOREPLY"
git -C "$R" config user.name kim
printf 'contact: user@example.com\nsee git@github.com\n' > "$R/clean.md"
git -C "$R" add -A
git -C "$R" commit -qm "clean start"
BASE=$(git -C "$R" rev-parse HEAD)
git -C "$R" -c user.email="$PRIV" commit -q --allow-empty -m "fix: small thing"
git -C "$R" commit -q --allow-empty -m "docs: as Zorbanek said"

run() { env -u LEAK_NAMES_JSON -u LEAK_NAMES_REQUIRED -u GITHUB_ACTIONS "$@"; }

OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "tree with reserved and noreply addresses is clean" || fail "clean tree flagged: $OUT"

printf 'mail me: %s\n' "$PRIV" > "$R/leak.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q '\[email\] leak.md:1' <<<"$OUT" && pass "a private address in a file is found" \
  || fail "private address in file missed: $OUT"
rm "$R/leak.md"

OUT=$(run "$PY" "$SCAN" --root "$R" --no-tree --commits "$BASE..HEAD" 2>&1); rc=$?
grep -q 'author:1' <<<"$OUT" && grep -q 'committer:1' <<<"$OUT" && pass "a private commit identity is found (author and committer)" \
  || fail "commit identity missed: $OUT"
# NEGATIVE CONTROL: the clean range before it has no finding.
OUT=$(run "$PY" "$SCAN" --root "$R" --no-tree --commits "$BASE~0..$BASE" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "control: an empty range is clean" || fail "control range flagged: $OUT"

OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree --commits "$BASE..HEAD" 2>&1)
grep -q '\[person\] commit:.*:message' <<<"$OUT" && pass "a name from LEAK_NAMES_JSON is found in a commit message" \
  || fail "name in message missed: $OUT"
grep -qi 'zorbanek' <<<"$OUT" && fail "a name from the secret list is echoed into the log" || pass "names from the secret list are redacted"

OUT=$(run GITHUB_ACTIONS=true "$PY" "$SCAN" --root "$R" --no-tree --commits "$BASE..HEAD" 2>&1)
grep -q "${PRIV%%@*}" <<<"$OUT" && fail "CI log repeats the private address" || pass "CI redacts the address it found"

printf 'Title: tidy\n\nThanks Zorbanek for the review.\n' > "$TMP/pr.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/pr.txt" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q 'text:pr.txt' <<<"$OUT" && pass "a name in PR text is found" || fail "PR text missed: $OUT"
printf 'Agreed in reply-zorbaneks-wort-2026.md\n' > "$TMP/gen.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/gen.txt" 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "the German genitive of a name is found" || fail "genitive missed: $OUT"

# A login that contains the name is the public account, not the name (noreply address, author
# field); the bare name in the same text still counts.
printf 'Author: Zorbanek-lights <2+Zorbanek-lights@users.noreply.github.com>\n' > "$TMP/acct.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"],"accounts":["Zorbanek-lights"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/acct.txt" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a name inside a listed login is not a finding" || fail "login flagged as a name: $OUT"
printf 'Thanks Zorbanek, as Zorbanek-lights wrote\n' > "$TMP/acct2.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"],"accounts":["Zorbanek-lights"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/acct2.txt" 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "control: the bare name next to the login is still found" || fail "bare name masked with the login: $OUT"

OUT=$(run LEAK_NAMES_REQUIRED=1 "$PY" "$SCAN" --root "$R" --no-tree 2>&1); rc=$?
[[ $rc -eq 2 ]] && pass "a required watch list that is missing fails (exit 2)" || fail "missing list passed silently (rc=$rc): $OUT"
OUT=$(run LEAK_NAMES_REQUIRED=1 LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a required watch list that is present runs" || fail "present list refused (rc=$rc): $OUT"

# Windows spellings (weak-checks run 2026-11-29: all three gave 0 findings). Built at run time, so this file carries none.
WINHOME="C:$(printf '\\')Users$(printf '\\')zzperson$(printf '\\')Documents"
DASHMAC="3C-22-FB-$(printf '11-22-33')"
ULA="fd12:3456:$(printf '789a::1')"
printf 'a %s\nb %s\nc %s\n' "$WINHOME" "$DASHMAC" "$ULA" > "$R/win.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1)
grep -q '\[home_path\] win.md:1' <<<"$OUT" && pass "a Windows home path is found" || fail "Windows home path missed: $OUT"
grep -q '\[mac\] win.md:2' <<<"$OUT" && pass "a MAC with dashes is found" || fail "dash MAC missed: $OUT"
grep -q '\[ipv6_ula\] win.md:3' <<<"$OUT" && pass "an IPv6 ULA is found" || fail "IPv6 ULA missed: $OUT"
# NEGATIVE CONTROL: a mixed-separator hex run, a version and a date stay clean
printf 'x 3C-22:FB-11:22-33\nv 10.2.0\nd 2026-12-08\n' > "$R/win.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "control: mixed separators, version and date are clean" || fail "control flagged: $OUT"
# Windows review of #869 (2026-12-08): two false positives of the new classes, two old gaps of the home path.
# Each line alone, so a hit names its own case. Built at run time, so this file carries none.
BS=$(printf '\\')
leak1() { # $1 expected check name or "clean", $2 the line, $3 case name
  printf '%s\n' "$2" > "$R/win.md"
  OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
  if [[ "$1" == clean ]]; then [[ $rc -eq 0 ]] && pass "clean: $3" || fail "flagged ($3): $OUT"
  else grep -q "\[$1\] win.md:1" <<<"$OUT" && pass "found as $1: $3" || fail "$1 missed ($3): $OUT"; fi
}
leak1 clean "at fc12:$(printf '30:45') the run ended" "a time-like fcNN:NN:NN token is no ULA"
leak1 clean "at fd12:$(printf '30:45') the run ended" "a time-like fdNN:NN:NN token is no ULA"
leak1 clean "dump de-ad-be-$(printf 'ef-00-11') end" "a lowercase six-byte dash hex dump is no MAC"
leak1 clean "dump DE-AD-BE-EF-$(printf '00-11-22-33') end" "an eight-byte dash run is no MAC"
leak1 clean "fp 3a:1b:$(printf '2c:4d')$(printf ':5e:6f:70')$(printf ':81:92:a3') end" "a ten-byte colon fingerprint is no MAC"
leak1 mac "addr 3C-22-FB-$(printf '11-22-33') end" "an uppercase dash MAC (the Windows form)"
leak1 mac "addr 3c:22:fb:$(printf '11:22:33') end" "a lowercase colon MAC"
leak1 ipv6_ula "net fd12:$(printf '3456::1')/64" "a ULA with :: before a prefix length"
leak1 ipv6_ula "net fd12:3456:$(printf '789a:1:0:0:0:1') end" "a full-form ULA"
leak1 clean "the range fd00::/8 itself" "the ULA range notation names no network"
leak1 home_path "c:${BS}users${BS}zzperson${BS}$(printf 'x.txt')" "the all-lowercase Windows home path"
leak1 home_path "{\"p\": \"C:${BS}${BS}Users${BS}${BS}zzperson${BS}${BS}$(printf 'x')\"}" "the JSON-escaped Windows home path"
leak1 clean "C:${BS}${BS}Users${BS}${BS}$(printf 'First') Last" "a JSON-escaped placeholder"
leak1 clean "see https://api.github.com/users/$(printf 'octocat')" "a URL path /users/<name> is no home folder"
rm "$R/win.md"

exit $FAIL
