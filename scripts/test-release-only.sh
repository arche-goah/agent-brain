#!/usr/bin/env bash
# covers: release-only
# Fixture for helpers/release-only.cjs - a release commit (changelog text, the version line) and nothing else, both directions.
# Usage: bash scripts/test-release-only.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
S="$_D/../helpers/release-only.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
judge() { node -e 'const {judgeDiff}=require(process.argv[1]);process.stdout.write(String(judgeDiff(process.argv[2].replace(/\\n/g,"\n")).ok))' "$S" "$1"; }
eq() { local got; got="$(judge "$2")"; [ "$got" = "$3" ] && ok "$1" || bad "$1: got $got, wanted $3"; }
H='diff --git a/.claude-plugin/plugin.json b/.claude-plugin/plugin.json\n--- a/.claude-plugin/plugin.json\n+++ b/.claude-plugin/plugin.json\n@@ -1,3 +1,3 @@\n'
C='diff --git a/CHANGELOG.md b/CHANGELOG.md\n--- a/CHANGELOG.md\n+++ b/CHANGELOG.md\n@@ -1 +1,2 @@\n+## 2.1.8\n'
F='diff --git a/changelog.d/x.md b/changelog.d/x.md\ndeleted file mode 100644\n--- a/changelog.d/x.md\n+++ /dev/null\n@@ -1 +0,0 @@\n-- **x**\n'
eq "version line, changelog, a deleted fragment: release-only" "$H"'-  "version": "2.1.7",\n+  "version": "2.1.8",\n'"$C$F" true
eq "a second manifest line changes: not release-only" "$H"'-  "version": "2.1.7",\n+  "version": "2.1.8",\n-  "hooks": "a",\n+  "hooks": "b",\n' false
eq "a helper changes next to the release: not release-only" "$C"'diff --git a/helpers/x.cjs b/helpers/x.cjs\n--- a/helpers/x.cjs\n+++ b/helpers/x.cjs\n@@ -1 +1 @@\n-a\n+b\n' false
eq "a file renamed into changelog.d: not release-only" 'diff --git a/helpers/x.cjs b/changelog.d/x.md\n' false
eq "an empty diff: not release-only" '' false
eq "a file named like the changelog elsewhere: not release-only" 'diff --git a/docs/CHANGELOG.md b/docs/CHANGELOG.md\n+x\n' false
echo
[ "$fail" -eq 0 ] && echo "release-only: all cases pass" || { echo "release-only: FAILURE"; exit 1; }
