#!/usr/bin/env bash
# covers: release
# Fixture for scripts/release.sh: the wagon on a train branch is one release-only commit; refused off a train;
# tag + pin check against a local bare "origin". No network. rc 0 = all pass.
set -u
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
G() { git -C "$T/w" -c user.name=t -c user.email=t@example.invalid "$@"; }
git init -q --bare "$T/origin.git"
git init -q -b main "$T/w"
mkdir -p "$T/w/.claude-plugin" "$T/w/changelog.d" "$T/w/scripts" "$T/w/helpers"
cp "$SRC/scripts/release.sh" "$SRC/scripts/changelog-assemble.py" "$T/w/scripts/"
cp "$SRC/helpers/release-only.cjs" "$T/w/helpers/"
printf '{\n  "name": "x",\n  "version": "1.0.0"\n}\n' > "$T/w/.claude-plugin/plugin.json"
printf '{\n  "plugins": [\n    {\n      "name": "brain-core",\n      "source": {\n        "source": "url",\n        "ref": "v1.0.0"\n      }\n    },\n    {\n      "name": "brain-core-next",\n      "source": {\n        "source": "url",\n        "ref": "v1.0.0"\n      }\n    }\n  ]\n}\n' > "$T/w/.claude-plugin/marketplace.json"
printf '# Changelog\n\n## 1.0.0 — 2026-01-01\n\n- first\n' > "$T/w/CHANGELOG.md"
printf 'readme\n' > "$T/w/changelog.d/README.md"
G add -A; G commit -q -m init; G remote add origin "$T/origin.git"; G push -q origin main
G tag -a v1.0.0 -m v1.0.0; G push -q origin v1.0.0
printf -- '- **a fix** (test: T0)\n' > "$T/w/changelog.d/fix-a.md"; G add -A; G commit -q -m "fix: a"
R() { (cd "$T/w" && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid bash scripts/release.sh "$@" 2>&1); }

out="$(R wagon 1.0.1)"; [ $? -ne 0 ] && ok "wagon off a train branch is refused" || bad "wagon off a train ran: $out"
G checkout -q -b train/release-1-0-1
out="$(R wagon 1.0.1)"; rc=$?
[ $rc -eq 0 ] && ok "wagon on a train branch" || bad "wagon rc=$rc: $out"
grep -q '"version": "1.0.1"' "$T/w/.claude-plugin/plugin.json" && ok "version line set" || bad "version not set"
[ "$(grep -c '"ref": "v1.0.1"' "$T/w/.claude-plugin/marketplace.json")" = 1 ] && ok "only the beta channel pinned" || bad "pin lines wrong"
grep -q '^## 1.0.1' "$T/w/CHANGELOG.md" && [ ! -f "$T/w/changelog.d/fix-a.md" ] && ok "changelog assembled" || bad "changelog not assembled"
out="$(R tag 1.0.1)"; [ $? -ne 0 ] && ok "tag before the merge is refused" || bad "tag before merge ran: $out"
G checkout -q main; G merge -q --no-ff -m "Merge train" train/release-1-0-1; G push -q origin main
out="$(R tag 1.0.1)"; rc=$?
[ $rc -eq 0 ] && [[ "$out" == *"PIN-CHECK GREEN"* ]] && ok "tag + pin check green after the merge" || bad "tag rc=$rc: $out"
git -C "$T/origin.git" rev-parse -q --verify refs/tags/v1.0.1 >/dev/null && ok "tag pushed" || bad "tag not on origin"
out="$(R check 1.0.2)"; [ $? -ne 0 ] && ok "check of an unreleased version is red" || bad "check green for 1.0.2: $out"
[ $fail -eq 0 ] && echo "test-release: PASS" || echo "test-release: FAILURES"
exit $fail
