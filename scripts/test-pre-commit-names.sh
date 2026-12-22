#!/usr/bin/env bash
# covers: pre-commit
# Fixture: a commit in a worktree of a brain's core/ is checked for person names with that brain's watch list.
# The hook finds the brain as the folder above the core it runs from (core.hooksPath points into <brain>/core), so a core
# worktree anywhere on disk gets the brain's list. Must hold: a staged made-up name from the brain's list. Must pass: a
# clean commit. Must say: a hook without a brain list names that person names were not checked (2026-12-06).
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$_D/fixture-lib.sh"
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

# a list that names nobody or does not parse passes the scan: said, not silent
for bad_list in '{"names":[]}' '{"names":'; do
  mkdir -p "$T/lone/.claude/rules"; printf '%s\n' "$bad_list" > "$T/lone/.claude/rules/leak-names.json"
  out=$(hook lone)
  case "$out" in *"person names not checked"*) ok "a watch list like $bad_list is named as no check" ;; *) bad "a useless watch list is silent: $out" ;; esac
done
rm -r "$T/lone/.claude"

# a suite without a copy of the scan (contract 1.6.0): the core the hook runs from scans it
suite() { # suite <name> : a repo that is a suite by its two manifests, no scripts/leak-scan.py
  g init -q "$T/$1"; mkdir -p "$T/$1/.claude-plugin"; echo '{}' > "$T/$1/.claude-plugin/plugin.json"; echo '{}' > "$T/$1/dependencies.json"
  g -C "$T/$1" add -A; g -C "$T/$1" commit -qm base
}
hook_in() { (cd "$T/$2" && env -u LEAK_NAMES_JSON -u GIT_DIR -u GIT_INDEX_FILE bash "$T/$1/core/helpers/git-hooks/pre-commit" 2>&1); }
suite nocopy
printf 'otherwise Zorbanek feels addressed\n' > "$T/nocopy/b.md"; g -C "$T/nocopy" add b.md

out=$(hook_in brain nocopy); rc=$?
[ "$rc" = 1 ] && case "$out" in *"core's scan is missing"*) true ;; *) false ;; esac && ok "no copy and no core scan: the commit is held and says what is missing" || bad "no copy, no core scan: rc=$rc $out"

mkdir -p "$T/brain/core/scripts"; cp "$_D/leak-scan.py" "$T/brain/core/scripts/"
out=$(hook_in brain nocopy); rc=$?
[ "$rc" = 1 ] && case "$out" in *"b.md:1"*) true ;; *) false ;; esac && ok "no copy: the core's scan holds a staged name" || bad "no copy, name passed: rc=$rc $out"
case "$out" in *Zorbanek*|*zorbanek*) bad "the core's scan repeats the name" ;; *) ok "the core's scan does not repeat the name" ;; esac

g -C "$T/nocopy" rm -q --cached b.md
printf 'clean\n' > "$T/nocopy/c.md"; g -C "$T/nocopy" add c.md
out=$(hook_in brain nocopy); rc=$?
[ "$rc" = 0 ] && ok "no copy: a clean commit passes, the unstaged name beside it is no part of it" || bad "no copy, clean held: rc=$rc $out"

# no suite (one manifest only): nothing is scanned, as before
g init -q "$T/plain"; echo '{}' > "$T/plain/dependencies.json"; printf 'Zorbanek\n' > "$T/plain/a.md"; g -C "$T/plain" add -A
out=$(hook_in brain plain); rc=$?
[ "$rc" = 0 ] && ok "a repo that is no suite is not scanned" || bad "no suite, held: rc=$rc $out"

fixture_end
