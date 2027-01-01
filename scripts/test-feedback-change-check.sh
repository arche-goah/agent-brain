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
# Release review 2.1.13 (Windows instance, finding on #827): a brain that keeps its dated operator quotes in feedback.md
# itself declares that file as its protocol (lesson-carriers.json); the check ignored the setting, looked for the default
# file and held EVERY feedback.md commit of such a brain. The declared file wins; its added lines are the protocol addition.
T2="$T/second"; mkdir -p "$T2"
g2() { git -C "$T2" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
run2() { (cd "$T2" && env -u GIT_INDEX_FILE -u GIT_DIR "$py" "$(native "$chk")" >/dev/null 2>&1); echo $?; }
g2 init -q
mkdir -p "$T2/.claude/rules"
printf '{"protocol": ".claude/rules/feedback.md"}\n' > "$T2/.claude/rules/lesson-carriers.json"
printf '# Feedback\n- **A rule** (2026-12-01): x\n' > "$T2/.claude/rules/feedback.md"
g2 add -A; g2 commit -q -m base
printf -- '- **New rule** (2026-12-06): y, as the operator said: "no pause without a reason"\n' >> "$T2/.claude/rules/feedback.md"; g2 add .claude/rules/feedback.md
case_ "a declared protocol that IS feedback.md: an added rule line with date and quotation passes" 0 "$(run2)"
g2 reset -q --hard
printf -- '- **New rule** (2026-12-06): y, paraphrased\n' >> "$T2/.claude/rules/feedback.md"; g2 add .claude/rules/feedback.md
case_ "the same brain, an added rule line without the operator's quotation is held (control)" 1 "$(run2)"
# 2026-12-31: bootstrap-brain.sh could not make the first commit of any new brain since v2.1.13 - feedback.md is staged for
# the first time there, and this check asked for the operator's word on it.
T2="$T/third"; mkdir -p "$T2/.claude/rules"; g2 init -q
printf '# Feedback\n- **A rule** (2026-12-01): x\n' > "$T2/.claude/rules/feedback.md"; g2 add -A
case_ "the first commit of a new brain passes" 0 "$(run2)"
g2 commit -q -m base; printf -- '- **Another** (2026-12-31): y\n' >> "$T2/.claude/rules/feedback.md"; g2 add -A
case_ "its next change is held as everywhere (control)" 1 "$(run2)"
out=$("$py" "$(native "$chk")" --selftest 2>&1); rc=$?
case_ "the logic selftest is green" 0 "$rc"
echo "RESULT $p/$n"
exit $fail
