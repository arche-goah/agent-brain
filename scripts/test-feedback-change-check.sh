#!/usr/bin/env bash
# covers: feedback-change-check - the commit check that replaces the permission dialog on .claude/rules/feedback.md
# (operator decision 2026-12-06): both directions on a real staged index, plus the logic selftest.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
chk="$here/feedback-change-check.py"
py=python3; "$py" -c 'import sys' >/dev/null 2>&1 || py=python
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; n=0; p=0
case_() { n=$((n+1)); if [ "$2" = "$3" ]; then p=$((p+1)); echo "ok   $1"; else echo "FAIL $1 (expected rc $2, got $3)"; fail=1; fi; }
g() { git -C "$T" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
g init -q
mkdir -p "$T/.claude/rules" "$T/docs/maintenance"
printf '# Feedback\n> protocol: `docs/maintenance/feedback-protocol.md`\n- **A rule** (2026-12-01): x\n' > "$T/.claude/rules/feedback.md"
printf '# Protocol\n## 2026-12-01 — A rule\nQuote (2026-12-01): "the first rule as said"\n' > "$T/docs/maintenance/feedback-protocol.md"
g add -A; g commit -q -m base
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }   # OS-3
run() { (cd "$T" && env -u GIT_INDEX_FILE -u GIT_DIR "$py" "$(native "$chk")" >/dev/null 2>&1); echo $?; }

printf -- '- **New rule** (2026-12-06): y\n' >> "$T/.claude/rules/feedback.md"; g add .claude/rules/feedback.md
case_ "a staged rule change without a protocol entry is held" 1 "$(run)"
printf '## 2026-12-06 — New rule\nQuote (2026-12-06): "the operator said it this way"\n' >> "$T/docs/maintenance/feedback-protocol.md"; g add docs/maintenance/feedback-protocol.md
case_ "with a dated quotation in the protocol it passes" 0 "$(run)"
g commit -q -m two
sed -i.bak 's/^- \*\*A rule\*\*.*$//' "$T/.claude/rules/feedback.md"; rm -f "$T/.claude/rules/feedback.md.bak"; g add .claude/rules/feedback.md
printf 'maintenance for 2026-12-01: line cleared\n' >> "$T/docs/maintenance/feedback-protocol.md"; g add docs/maintenance/feedback-protocol.md
case_ "a rule removed under a maintenance line is held" 1 "$(run)"
g reset -q --hard
printf 'x\n' > "$T/other.md"; g add other.md
case_ "a commit that does not touch feedback.md passes (control)" 0 "$(run)"
out=$("$py" "$(native "$chk")" --selftest 2>&1); rc=$?
case_ "the logic selftest is green" 0 "$rc"
echo "RESULT $p/$n"
exit $fail
