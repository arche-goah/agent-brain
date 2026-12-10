#!/usr/bin/env bash
# covers: pre-commit
# Fixture: a commit in a worktree of a brain's core/ is checked for person names with that brain's watch list.
# The hook finds the brain as the folder above the core it runs from (core.hooksPath points into <brain>/core), so a core
# worktree anywhere on disk gets the brain's list. Must hold: a staged made-up name from the brain's list. Must pass: a
# clean commit. Must say: a hook without a brain list names that person names were not checked (2026-12-06).
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
g() { env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE git -c user.name=t -c user.email=t@t -c core.hooksPath="$T/nohooks" -c init.defaultBranch=main "$@"; }
mkdir -p "$T/nohooks"

# a brain with a watch list, its core's hook; and a lone core without a brain list
for b in brain lone; do mkdir -p "$T/$b/core/helpers/git-hooks"; cp "$_D/../helpers/git-hooks/pre-commit" "$T/$b/core/helpers/git-hooks/"; done
mkdir -p "$T/brain/.claude/rules"; printf '{"names":["zorbanek"]}\n' > "$T/brain/.claude/rules/leak-names.json"

# the "core worktree": a repo elsewhere that ships the scanner, as a worktree of the core does
g init -q "$T/wt"; mkdir -p "$T/wt/scripts"; cp "$_D/leak-scan.py" "$T/wt/scripts/"
printf 'x\n' > "$T/wt/a.txt"; g -C "$T/wt" add -A; g -C "$T/wt" commit -qm base
hook() { (cd "$T/wt" && env -u LEAK_NAMES_JSON -u GIT_DIR -u GIT_INDEX_FILE bash "$T/$1/core/helpers/git-hooks/pre-commit" 2>&1); }

printf 'otherwise Zorbanek feels addressed\n' > "$T/wt/b.md"; g -C "$T/wt" add b.md
out=$(hook brain); rc=$?
[ "$rc" = 1 ] && case "$out" in *"leak-scan BLOCKS"*) true ;; *) false ;; esac && ok "a staged name in a core worktree commit is held with the brain's list" || bad "name not held: rc=$rc $out"
case "$out" in *Zorbanek*|*zorbanek*) bad "the hook output repeats the name" ;; *) ok "the finding does not repeat the name" ;; esac

g -C "$T/wt" rm -q --cached b.md; rm "$T/wt/b.md"; printf 'clean text\n' > "$T/wt/c.md"; g -C "$T/wt" add c.md
out=$(hook brain); rc=$?
[ "$rc" = 0 ] && ok "a clean commit passes" || bad "clean commit held: rc=$rc $out"
case "$out" in *"names not checked"*) bad "a hook with a brain list still says names were not checked" ;; *) ok "with a brain list no not-checked note" ;; esac

out=$(hook lone); rc=$?
[ "$rc" = 0 ] && case "$out" in *"person names not checked"*) true ;; *) false ;; esac && ok "without a brain list the hook says names were not checked" || bad "no-brain case silent: rc=$rc $out"

[ "$fail" = 0 ] && echo "test-pre-commit-names: all checks passed" || { echo "test-pre-commit-names: FAILED"; exit 1; }
