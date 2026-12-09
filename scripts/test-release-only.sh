#!/usr/bin/env bash
# covers: release-only
# Fixture for helpers/release-only.cjs - a release commit (changelog text, the version line) and nothing else, both directions.
# Usage: bash scripts/test-release-only.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
S="$_D/../helpers/release-only.cjs"
fail=0
pass=0; total=0
ok()  { echo "  OK  $1"; pass=$((pass+1)); total=$((total+1)); }
bad() { echo "  FAIL $1"; fail=1; total=$((total+1)); }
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
# Pin PRs (measured 2026-12-05, #666): the marketplace moves one "ref" line, a fragment goes with it.
M='diff --git a/.claude-plugin/marketplace.json b/.claude-plugin/marketplace.json\n--- a/.claude-plugin/marketplace.json\n+++ b/.claude-plugin/marketplace.json\n@@ -21,7 +21,7 @@\n       "source": {\n'
N='diff --git a/changelog.d/chore-beta-pin.md b/changelog.d/chore-beta-pin.md\nnew file mode 100644\n--- /dev/null\n+++ b/changelog.d/chore-beta-pin.md\n@@ -0,0 +1 @@\n+- **pin**\n'
eq "a pin PR - one ref line and a fragment (#666): release-only" "$M"'-        "ref": "v2.1.6"\n+        "ref": "v2.1.7"\n'"$N" true
eq "a pin PR that also changes the source url: not release-only" "$M"'-        "ref": "v2.1.6"\n+        "ref": "v2.1.7"\n-        "url": "https://a.example/x.git",\n+        "url": "https://b.example/x.git",\n' false
eq "a ref line in plugin.json is no version line: not release-only" "$H"'-  "ref": "v1",\n+  "ref": "v2",\n' false
eq "a version line in marketplace.json is no ref line: not release-only" "$M"'-  "version": "1",\n+  "version": "2",\n' false
# Windows review 2026-12-09 (S1, N3): a ref to a branch or a sha is no release; a +++ line inside a hunk is content
eq "a pin moved to a branch: not release-only" "$M"'-        "ref": "v2.1.6"\n+        "ref": "feat/untested"\n' false
eq "a pin moved to a bare sha: not release-only" "$M"'-        "ref": "v2.1.6"\n+        "ref": "0123456789abcdef0123456789abcdef01234567"\n' false
eq "a +++ content line after the version line: not release-only" "$H"'-  "version": "2.1.7",\n+  "version": "2.1.8",\n+++"hooks": "./evil.json",\n' false
# macOS train review 2026-12-09: git quotes a path with a non-ASCII character; such a header was skipped
eq "a changelog plus a quoted new skill path: not release-only" "$C"'diff --git "a/skills/\\303\\251vil/SKILL.md" "b/skills/\\303\\251vil/SKILL.md"\nnew file mode 100644\n+x\n' false
echo
echo "RESULT $pass/$total"   # the count CI compares with main (scripts/fixture-counts.json)
[ "$fail" -eq 0 ] && echo "release-only: all cases pass" || { echo "release-only: FAILURE"; exit 1; }
