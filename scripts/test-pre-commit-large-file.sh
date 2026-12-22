#!/usr/bin/env bash
# covers: pre-commit
# Fixture: a commit that stages a file over 90 MB is held, in any repo. Must hold: a new file, a path with a space and an
# accent, a small file that grew. Must pass: a file just under the limit, a large file that is not staged, the removal of a
# large file, a submodule entry. Must say: sizes that could not be read (2026-12-22).
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$_D/fixture-lib.sh"
g() { env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE git -C "$T/r" -c user.name=t -c user.email=t@t -c core.hooksPath="$T/nohooks" "$@"; }
mkdir -p "$T/nohooks" "$T/r" "$T/core/helpers/git-hooks"
cp "$_D/../helpers/git-hooks/pre-commit" "$T/core/helpers/git-hooks/"
hook() { (cd "$T/r" && env -u LEAK_NAMES_JSON -u GIT_DIR -u GIT_INDEX_FILE -u SHOW_NETWORK_CONFIG bash "$T/core/helpers/git-hooks/pre-commit" 2>&1); }
mb() { dd if=/dev/zero of="$T/r/$2" bs=1048576 count="$1" 2>/dev/null; }   # mb <MB> <file>
held() { case "$2" in *"over 90 MB"*"$3: $4 MB"*) [ "$1" = 1 ] ;; *) false ;; esac; }   # held <rc> <output> <file> <MB>

g init -q; echo a > "$T/r/a.txt"
mb 91 big.bin; g add a.txt
out=$(hook); rc=$?
[ "$rc" = 0 ] && ok "a large file that is not staged passes, before the first commit" || bad "unstaged held: rc=$rc $out"
g add big.bin
out=$(hook); rc=$?
held "$rc" "$out" big.bin 91 && ok "a new 91 MB file is held and named with its size" || bad "91 MB passed: rc=$rc $out"
g rm -q --cached big.bin; rm "$T/r/big.bin"

mb 90 edge.bin; g add edge.bin
out=$(hook); rc=$?
[ "$rc" = 0 ] && ok "a file of exactly 90 MB passes" || bad "90 MB held: rc=$rc $out"
g commit -qm base

mb 92 a.txt; g add a.txt
out=$(hook); rc=$?
held "$rc" "$out" a.txt 92 && ok "a known file that grew over the limit is held" || bad "grown file passed: rc=$rc $out"
g commit -qm large; g rm -q a.txt
out=$(hook); rc=$?
[ "$rc" = 0 ] && ok "removing a large file passes" || bad "removal held: rc=$rc $out"
g commit -qm removed

mb 91 "plan café.pdf"; g add -A
out=$(hook); rc=$?
held "$rc" "$out" "plan café.pdf" 91 && ok "a path with a space and an accent is named as it is" || bad "path: rc=$rc $out"
g rm -q --cached "plan café.pdf"; rm "$T/r/plan café.pdf"

g update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,sub
out=$(hook); rc=$?
[ "$rc" = 0 ] && case "$out" in *"not checked"*) false ;; *) true ;; esac && ok "a submodule entry passes" || bad "submodule: rc=$rc $out"

# a git whose cat-file fails: said, not silent
mkdir -p "$T/bin"; real=$(command -v git)
printf '#!/usr/bin/env bash\n[ "${1:-}" = cat-file ] && exit 1\nexec "%s" "$@"\n' "$real" > "$T/bin/git"; chmod +x "$T/bin/git"
out=$(PATH="$T/bin:$PATH" hook); rc=$?
[ "$rc" = 0 ] && case "$out" in *"file sizes not checked"*) true ;; *) false ;; esac && ok "sizes that cannot be read are said, the commit goes on" || bad "unreadable sizes silent: rc=$rc $out"

fixture_end
