#!/usr/bin/env bash
# covers: published-text
# Runs scripts/published-text-test.cjs (the fixture of helpers/published-text.cjs) under the
# shell-fixture discovery of CI and portability-smoke, which globs scripts/test-*.sh.
# The wrapped fixture's exit code alone is no verdict (measured 2026-11-29: a subject that exits while it is
# loaded ended the fixture with 0 and not one line) - fixture_adopt counts its cases and wants its closing line.
# Usage: bash scripts/test-published-text.sh   (exit 0 = all fixtures pass)
set -u
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, fixture_adopt, RESULT line (fixture-lib.sh)
need_subject F scripts/published-text-test.cjs
need_subject SUBJECT helpers/published-text.cjs
if command -v cygpath >/dev/null 2>&1; then F="$(cygpath -m "$F")"; fi
out=$(node "$F" 2>&1); rc=$?
fixture_adopt "$out" "$rc" "published-text: all checks passed"
fixture_end
