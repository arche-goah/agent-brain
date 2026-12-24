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

# a file name with an @ is no address, as long as its ending is no top-level domain
printf '%s\n' 'Maker@Wash.gdtf long@wash.pxml logo@2x.png rig@stage.mvr' > "$R/names.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "file names with an @ are clean" || fail "file names flagged: $OUT"
printf '%s\n' "$PRIV.xml" "a@box.""py" "a@box.""zip" > "$R/names.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $(grep -ac '\[email\] names.md' <<<"$OUT") -eq 3 ]] && pass "an address inside a file name, and endings that are domains, stay findings" \
  || fail "address in a file name missed: $OUT"
rm "$R/names.md"

# an address under a domain with letters beyond ASCII (an umlaut, also written as a letter plus a combining mark, another
# script) is an address like any other, and the report ends whatever the pipe can show; a file name whose own letters go
# beyond ASCII stays a file name
"$PY" -c 'import sys; at = chr(64); p = sys.argv[2].split(at)[0] + at
open(sys.argv[1], "w", encoding="utf-8", newline="\n").write("\n".join([p + "b\u00fccher-privat.at", p + "bu\u0308cher-privat.at", p + "mail.b\u00fccher-privat.at", p + "firma.xml\u00e4nder.at", p + "\u043f\u043e\u0447\u0442\u0430.\u0440\u0444", p + "\u0909\u0926\u093e\u0939\u0930\u0923.\u092d\u093e\u0930\u0924"]) + "\n")' "$R/idn.md" "$PRIV"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $(grep -ac '\[email\] idn.md' <<<"$OUT") -eq 6 ]] && ! grep -aq 'Traceback' <<<"$OUT" \
  && pass "an address under a domain with an umlaut or in another script is a finding, and the report ends" \
  || fail "address under a non-ASCII domain missed: $OUT"
"$PY" -c 'import sys; at = chr(64); open(sys.argv[1], "w", encoding="utf-8", newline="\n").write("Maker" + at + "W\u00e4sh.gdtf Maker" + at + "Wa\u0308sh.gdtf Gr\u00f6\u00dfe" + at + "2x.png A" + at + "B_inv.dot\n")' "$R/idn.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a file name with an umlaut and a name with an underscore stay clean" || fail "file name with an umlaut flagged: $OUT"
rm "$R/idn.md"

# the part before the @ in every script, and what belongs to a letter: a name that ends in an accented letter (composed and
# decomposed) or is written in Cyrillic, a joiner inside a label and a soft hyphen inside a domain are findings; a mark
# that belongs to no letter is no part of a name, and the allow list reads what the pattern read
"$PY" -c 'import sys; at = chr(64); d = sys.argv[2].split(at)[1]; p = sys.argv[2].split(at)[0] + at
open(sys.argv[1], "w", encoding="utf-8", newline="\n").write("\n".join(["ren\u00e9" + at + d, "rene\u0301" + at + d, "\u0438\u0432\u0430\u043d" + at + d, p + "\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645.ir", p + d[:3] + "\u00ad" + d[3:], p + "host1\u00adb.at", p + d[:3] + "\u200b" + d[3:], p + "host1\u0301b.at", p + d[:3] + "\u00ad\u00ad" + d[3:], p + d.replace(".", "\u200d.")]) + "\n")' "$R/idn.md" "$PRIV"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $(grep -ac '\[email\] idn.md' <<<"$OUT") -eq 10 ]] && ! grep -aq 'Traceback' <<<"$OUT" \
  && pass "a name in another script or ending in an accented letter, a joiner and a soft hyphen in a domain are findings" \
  || fail "address with a name beyond ASCII missed: $OUT"
# a domain written like a reserved name, with a mark, a vowel sign, a soft hyphen or a joiner where its a stands, is no
# reserved name: the mark is read as a letter, but as none a reserved name is spelled with. Nor is a look-alike of an
# allowed name an allowed name: a dotless i, a dotted capital I and a long s are no i and no s for the allow list
"$PY" -c 'import sys; at = chr(64); p = sys.argv[2].split(at)[0] + at
open(sys.argv[1], "w", encoding="utf-8", newline="\n").write("\n".join([p + "ex\u0301mple.com", p + "ex\u093emple.org", p + "host.inv\u0301lid", p + "host.loc\u00adlhost", p + "ex\u200dmple.net", "12345+name" + at + "users.noreply.g\u0131thub.com", "git" + at + "g\u0130thub.com", "noreply" + at + "anthrop\u0131c.com", "12345+name" + at + "u\u017fers.noreply.github.com"]) + "\n")' "$R/idn.md" "$PRIV"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $(grep -ac '\[email\] idn.md' <<<"$OUT") -eq 9 ]] \
  && pass "a domain spelled like a reserved or an allowed name with another character in the place of a letter is a finding" \
  || fail "a look-alike read as a reserved or an allowed name: $OUT"
"$PY" -c 'import sys; at = chr(64); open(sys.argv[1], "w", encoding="utf-8", newline="\n").write("\u2709\ufe0fgit" + at + "github.com 1\ufe0f\u20e3" + at + "word.then Maker" + at + "\u0915\u093e\u092e.png someone" + at + "\u0915\u093e\u092e.test git" + at + "github.com\u00ad noreply" + at + "github.com\u200d 1\ufe0f\u20e3git" + at + "github.com GIT" + at + "GITHUB.COM 12345+Some-Name" + at + "Users.NoReply.GitHub.Com LOGO" + at + "2X.PNG git" + at + "github.com\u00ad. Next\n")' "$R/idn.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a mark that belongs to no letter is no part of a name, and the allow list reads marks as the pattern does" || fail "allowed forms with marks flagged: $OUT"
rm "$R/idn.md"

# a very long run of address characters with no @ (an embedded blob on one line) ends in seconds, and an address behind it
# is still found
"$PY" -c 'import sys; open(sys.argv[1], "w").write("A" * 1000000 + "\n" + "B" * 1000000 + " " + sys.argv[2] + "\n")' "$R/blob.html" "$PRIV"
OUT=$(run "$PY" -c 'import subprocess, sys
try:
    p = subprocess.run([sys.executable, *sys.argv[1:]], capture_output=True, text=True, timeout=60)
    print(p.stdout + p.stderr); sys.exit(p.returncode)
except subprocess.TimeoutExpired:
    print("TIMEOUT"); sys.exit(9)' "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q 'blob.html:2' <<<"$OUT" && pass "a long line without @ is scanned in time, the address behind one is found" \
  || fail "long line: rc=$rc ${OUT:0:300}"
rm "$R/blob.html"

# an address glued behind an allowed one (review of #1181): the allowed one ends the first match, not the reading
for glue in + _ %; do
  printf 'user@example.com%s%s\n' "$glue" "$PRIV" > "$R/glued.md"
  OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
  [[ $rc -eq 1 ]] && grep -q 'glued.md:1' <<<"$OUT" && pass "an address glued behind an allowed one by $glue is found" \
    || fail "glued by $glue missed (rc=$rc): $OUT"
done
printf 'user@example.com+other@example.org and a run_of+address.chars\n' > "$R/glued.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "control: two allowed addresses glued, and a run without @, are clean" || fail "allowed pair flagged: $OUT"
rm "$R/glued.md"

# the base address of each RFC1918 range names the range, any other address in it is somebody's network
printf 'drop %s.0.0/8 %s.0.0/12 %s.0.0/16\n' "10.0" "172.16" "192.168" > "$R/ranges.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "the three RFC1918 range addresses are allowed" || fail "range address flagged: $OUT"
printf 'drop %s.0.0/255.0.0.0 %s.0.0/255.240.0.0 %s.0.0/255.255.0.0\n' "10.0" "172.16" "192.168" > "$R/ranges.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "the range's own dotted mask is allowed" || fail "range with its mask flagged: $OUT"
printf 'net %s.0.0/255.255.255.0\n' "192.168" > "$R/ranges.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "a narrower dotted mask names a subnet and is found" || fail "narrow mask passed: $OUT"
printf 'host %s.0.5\n' "192.168" > "$R/ranges.md"
OUT=$(run "$PY" "$SCAN" --root "$R" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q 'ranges.md:1' <<<"$OUT" && pass "a host beside the range address is still found" || fail "host passed: $OUT"
rm "$R/ranges.md"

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

# An instance name inside an encoded blob is no leak; one that starts a German compound still is.
printf 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAQUELLHOFxyzAAAABJRU5ErkJggg==\n' > "$TMP/b64.txt"
OUT=$(run LEAK_NAMES_JSON='{"instances":["quellhof"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/b64.txt" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "an instance name inside base64 data is not a leak" || fail "base64 blob flagged (rc=$rc): $OUT"
printf 'Notes from the Quellhofparty last week.\n' > "$TMP/compound.txt"
OUT=$(run LEAK_NAMES_JSON='{"instances":["quellhof"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/compound.txt" 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "an instance name that starts a compound is found" || fail "compound missed (rc=$rc): $OUT"

# A login that contains the name is the public account, not the name (noreply address, author
# field); the bare name in the same text still counts.
printf 'Author: Zorbanek-lights <2+Zorbanek-lights@users.noreply.github.com>\n' > "$TMP/acct.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"],"accounts":["Zorbanek-lights"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/acct.txt" 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a name inside a listed login is not a finding" || fail "login flagged as a name: $OUT"
printf 'Thanks Zorbanek, as Zorbanek-lights wrote\n' > "$TMP/acct2.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"],"accounts":["Zorbanek-lights"]}' "$PY" "$SCAN" --root "$R" --no-tree --text "$TMP/acct2.txt" 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "control: the bare name next to the login is still found" || fail "bare name masked with the login: $OUT"

# Weak-checks S4: a file that is not UTF-8 was skipped in silence. Latin-1 and UTF-16 are read; a binary is named.
E="$TMP/enc"; git -c init.defaultBranch=main init -q "$E"
"$PY" -c 'import sys; open(sys.argv[1], "wb").write("Café notes from Zorbanek\n".encode("latin-1"))' "$E/latin1.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$E" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q 'latin1.txt:1' <<<"$OUT" && pass "a name in a Latin-1 file is found" || fail "Latin-1 file skipped (rc=$rc): $OUT"
rm -f "$E/latin1.txt"
"$PY" -c 'import sys; open(sys.argv[1], "wb").write("Thanks Zorbanek\n".encode("utf-16"))' "$E/utf16.txt"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$E" 2>&1); rc=$?
[[ $rc -eq 1 ]] && grep -q 'utf16.txt:1' <<<"$OUT" && pass "a name in a UTF-16 file is found" || fail "UTF-16 file skipped (rc=$rc): $OUT"
rm -f "$E/utf16.txt"
"$PY" -c 'import sys; open(sys.argv[1], "wb").write(b"\x00\x01\x02Zorbanek\x00\xff\x00\x00\x00\x10")' "$E/blob.dat"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$E" 2>&1); rc=$?
grep -q 'NOT scanned (binary): blob.dat' <<<"$OUT" && pass "a binary file is named as not scanned" || fail "binary skipped in silence (rc=$rc): $OUT"
printf 'plain\n' > "$E/plain.txt"; rm -f "$E/blob.dat"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$E" 2>&1); rc=$?
[[ $rc -eq 0 ]] && ! grep -q 'NOT scanned' <<<"$OUT" && pass "control: a clean UTF-8 tree names nothing as not scanned" || fail "clean tree (rc=$rc): $OUT"

# A range base with a narrower prefix names one subnet, and one host per range (built from parts, the text guard reads this)
ip_case() { # $1 want rc, $2 label, $3 address
  printf 'net %s end\n' "$3" > "$E/plain.txt"
  OUT=$(run "$PY" "$SCAN" --root "$E" 2>&1); rc=$?
  [[ $rc -eq $1 ]] && pass "$2" || fail "$2 (rc=$rc): $OUT"
}
for r in "10.0 8" "172.16 12" "192.168 16"; do
  b="${r% *}.0"; p="${r#* }"
  ip_case 0 "the $p-bit range base alone is allowed (control)" "$b.0"
  ip_case 0 "the $p-bit range base with its own prefix is allowed (control)" "$b.0/$p"
  ip_case 1 "the $p-bit range base with /24 is found" "$b.0/24"
  ip_case 1 "the $p-bit range base with /${p}0 is found" "$b.0/${p}0"
  ip_case 1 "a host that begins like the $p-bit range base is found" "$b.05"
  ip_case 1 "a host in the $p-bit range is found" "$b.5"
done
printf 'plain\n' > "$E/plain.txt"
DOC=$("$PY" -c 'import ast,sys; print(ast.get_docstring(ast.parse(open(sys.argv[1], encoding="utf-8").read())).split("Deliberately allowed")[1])' "$SCAN" | tr -d '\r')
for r in "10.0 8" "172.16 12" "192.168 16"; do
  case "$DOC" in *"${r% *}.0.0/${r#* }"*) pass "the docstring names the ${r#* }-bit range base as allowed" ;; *) fail "docstring lacks the ${r#* }-bit range base" ;; esac
done

OUT=$(run LEAK_NAMES_REQUIRED=1 "$PY" "$SCAN" --root "$R" --no-tree 2>&1); rc=$?
[[ $rc -eq 2 ]] && pass "a required watch list that is missing fails (exit 2)" || fail "missing list passed silently (rc=$rc): $OUT"
OUT=$(run LEAK_NAMES_REQUIRED=1 LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree 2>&1); rc=$?
[[ $rc -eq 0 ]] && pass "a required watch list that is present runs" || fail "present list refused (rc=$rc): $OUT"
# 2026-12-06: a hand run without a list printed "0 findings" for a staged name - clean, but it had not looked
OUT=$(run "$PY" "$SCAN" --root "$R" --no-tree 2>&1); rc=$?
[[ $rc -eq 0 ]] && grep -q 'names not checked' <<<"$OUT" && pass "without a watch list a clean run says names were not checked" \
  || fail "no-list run silent about names (rc=$rc): $OUT"
OUT=$(run LEAK_NAMES_JSON='{"names":["zorbanek"]}' "$PY" "$SCAN" --root "$R" --no-tree 2>&1)
grep -q 'names not checked' <<<"$OUT" && fail "with a watch list the note still appears: $OUT" || pass "with a watch list there is no such note"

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
leak1 home_path "C:${BS}Users${BS}x$(printf '\303\266')${BS}y" "a home path whose name goes on behind an accented letter (one letter alone is a placeholder)"
leak1 home_path "{\"p\": \"C:${BS}${BS}Users${BS}${BS}zzperson${BS}${BS}$(printf 'x')\"}" "the JSON-escaped Windows home path"
leak1 clean "C:${BS}${BS}Users${BS}${BS}$(printf 'First') Last" "a JSON-escaped placeholder"
leak1 clean "see https://api.github.com/users/$(printf 'octocat')" "a URL path /users/<name> is no home folder"
# A neighbour hides no address (own read of #1297): only a whole byte behind the same sign makes a run longer.
M="3c:22:fb:$(printf '11:22:33')"; D="3C-22-FB-$(printf '11-22-33')"
for l in "mac:$M" "device:$M" "node-$M" "interface-$M" "$M-eth0" "$M:8080" "client-id 1:$M" "notes.md:12:$M" "bridge:$M" "wlan0-$M" "$M-ap" "$M-$M" "mac:$D" "$D-eth0"; do
  leak1 mac "$l" "an address with a neighbour: ${l/22/..}"
done
leak1 clean "eui 3c:22:fb:ff:$(printf 'fe:11:22:33') end" "an eight-byte colon run is no MAC"
leak1 clean "log-24-12-26-$(printf '10-11-12').txt" "a date stamp with dashes is no MAC"
leak1 clean "12:00:00:5E:$(printf '00:53:01')" "a documentation MAC behind a line number"
U="/Users"
leak1 clean "put it in $U/Shared." "the shared folder at the end of a sentence"
leak1 home_path "put it in $U/x" "one letter behind a slash is a name, as before"
leak1 home_path "C:/users/$(printf 'zzperson')/x" "a drive with slashes in lower case"
leak1 clean "in c:/users/x of a test" "a placeholder behind a drive"
leak1 home_path "/mnt/c/Users/$(printf 'zzperson')/x" "the WSL spelling"
leak1 home_path "C:${BS}USERS${BS}$(printf 'zzperson')" "the upper-case spelling"
leak1 clean "C:${BS}Users${BS}Public and C:${BS}Users${BS}x." "a Windows folder of its own, a placeholder before a full stop"
leak1 ipv6_ula "net FD12:3456:$(printf '789A::1')" "a ULA in upper case"
leak1 ipv6_ula "net fd12:3456:$(printf '789a::aaaa:bbbb:cccc')" "a ULA with groups behind the ::"
leak1 ipv6_ula "fd12:3456:$(printf '789a::1'): up" "a ULA before a colon"
leak1 clean "fdab::add and fdef::method and fd12:30:$(printf '45:123')" "a C++ name and four short groups are no ULA"
rm "$R/win.md"

exit $FAIL
