#!/usr/bin/env bash
# Fixture for helpers/root-files-gate.cjs: an untracked, not ignored file or folder directly in the
# repo root that is not on the list holds the turn. Cases: clean root, a stray file (block, named),
# a listed root file, a file in a folder, an ignored file, a tracked file, the instance list,
# the re-issue, no git repo; folders: untracked, declared, ignored, partly tracked, staged, nested
# worktree, submodule, `.claude`, no commit yet.
# The repo path goes to node through the hook payload, built with native() (OS-3).
set -uo pipefail
# A fixture that runs `git init` must not inherit the hook variables of a commit in progress.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$HERE/../helpers/root-files-gate.cjs"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

R="$TMP/brain"
mkdir -p "$R/docs" "$R/.claude/rules"
git -C "$R" init -q
git -C "$R" config user.email fixture@example.invalid
git -C "$R" config user.name fixture
printf '*.log\n' > "$R/.gitignore"
printf 'x\n' > "$R/docs/note.md"
printf 'x\n' > "$R/legacy.txt"
git -C "$R" add .gitignore docs/note.md legacy.txt
git -C "$R" commit -q -m seed

run() { # name expect(block|allow) [extra payload] [dir]
  local out dir="${4:-$R}"
  out=$(printf '{"cwd":"%s"%s}' "$(native "$dir")" "${3:-}" | env -u CLAUDE_PROJECT_DIR node "$GATE")
  if [[ "$2" == block ]]; then
    grep -q 'ROOT-FILES' <<<"$out" && grep -q 'capture.png' <<<"$out" && pass "$1" || fail "$1 (expected block): $out"
  else
    [[ -z "$out" ]] && pass "$1" || fail "$1 (expected allow): $out"
  fi
}

run "a clean root passes (a tracked extra file is the scan's matter)" allow

printf 'x\n' > "$R/README.md"; printf 'x\n' > "$R/docs/new.md"; printf 'x\n' > "$R/run.log"
run "a listed root file, a new file in a tracked folder and an ignored file pass" allow

printf 'x\n' > "$R/capture.png"
run "a stray file in the root blocks and is named" block
out=$(printf '{"cwd":"%s"}' "$(native "$R")" | env -u CLAUDE_PROJECT_DIR node "$GATE")
grep -q 'README.md\|run.log\|docs\|legacy.txt' <<<"$out" && fail "the block names a file that is allowed: $out" || pass "the block names only the stray file"

run "the re-issue passes (one hold per turn)" allow ',"stop_hook_active":true'

out=$(printf '{"cwd":"%s","stop_check":{"label":"ROOT FILE","marker":"ROOT-FILES"}}' "$(native "$R")" | env -u CLAUDE_PROJECT_DIR node "$GATE")
grep -q '"echo":"label"' <<<"$out" && pass "behind the dispatcher the block declares the label echo" || fail "no label declaration: $out"

printf '{"allowed":["capture.png"]}\n' > "$R/.claude/rules/root-files.json"
run "a file the instance declares passes" allow
rm "$R/.claude/rules/root-files.json"

# Weak-checks G22: only `??` counted, so `git add` of the stray file hid it. A staged new file and a file moved into the
# root count; a staged change to a tracked root file does not.
git -C "$R" add capture.png
run "a stray file that is staged (git add) still blocks" block
git -C "$R" reset -q capture.png; rm "$R/capture.png"
git -C "$R" mv docs/note.md moved.md
out=$(printf '{"cwd":"%s"}' "$(native "$R")" | env -u CLAUDE_PROJECT_DIR node "$GATE")
grep -q 'ROOT-FILES' <<<"$out" && grep -q 'moved.md' <<<"$out" && ! grep -q 'docs/note.md' <<<"$out" \
  && pass "a file moved into the root (staged rename) blocks, named by its new path" || fail "staged rename into the root missed: $out"
git -C "$R" mv moved.md docs/note.md
printf 'y\n' >> "$R/legacy.txt"; git -C "$R" add legacy.txt
run "control: a staged change to a tracked root file passes" allow
git -C "$R" reset -q legacy.txt; git -C "$R" checkout -q -- legacy.txt

# Folders (2026-12-17): git prints an untracked folder as "name/", and the old filter dropped every path with a "/".
names() { printf '{"cwd":"%s"}' "$(native "$1")" | env -u CLAUDE_PROJECT_DIR node "$GATE"; }
mkdir -p "$R/renders/sub"; printf 'x\n' > "$R/renders/sub/a.bin"
out=$(names "$R"); grep -q 'repo root: renders/\.' <<<"$out" && pass "an untracked folder in the root blocks, named once" || fail "untracked folder missed: $out"
printf '{"allowed":["renders"]}\n' > "$R/.claude/rules/root-files.json"; run "a folder the instance declares passes" allow
printf '{"allowed":["renders/"]}\n' > "$R/.claude/rules/root-files.json"; run "the same declared with its slash passes" allow
rm "$R/.claude/rules/root-files.json"
git -C "$R" add renders; run "a staged folder passes (it is being tracked)" allow; git -C "$R" reset -q renders
printf '*.log\nrenders/\n' > "$R/.gitignore"; run "an ignored folder passes" allow; printf '*.log\n' > "$R/.gitignore"
rm -r "$R/renders"
mkdir "$R/logs"; printf 'x\n' > "$R/logs/a.log"; run "a folder that holds only ignored files passes" allow; rm -r "$R/logs"
mkdir "$R/docs/sub"; printf 'x\n' > "$R/docs/sub/a.txt"; run "a new folder inside a tracked folder passes" allow
printf '{}\n' > "$R/.claude/rules/own.json"; run "the untracked .claude folder passes" allow
git -C "$R" worktree add -q "$R/wt" -b side
out=$(names "$R"); grep -q 'repo root: wt/\.' <<<"$out" && pass "a nested git worktree blocks like any untracked folder" || fail "nested worktree missed: $out"
git -C "$R" worktree remove --force "$R/wt"
git init -q "$TMP/lib"; printf 'x\n' > "$TMP/lib/a.txt"; git -C "$TMP/lib" add a.txt
git -C "$TMP/lib" -c user.email=fixture@example.invalid -c user.name=fixture commit -q -m lib
git -C "$R" -c protocol.file.allow=always submodule --quiet add "$(native "$TMP/lib")" lib
run "a staged submodule passes" allow
git -C "$R" commit -q -m lib; printf 'y\n' > "$R/lib/b.txt"
run "a committed submodule with new content passes" allow
git init -q "$TMP/young"; mkdir "$TMP/young/docs"; printf 'x\n' > "$TMP/young/docs/a.md"
run "a repo without a commit: no folder is judged" allow '' "$TMP/young"
printf 'x\n' > "$TMP/young/capture.png"
run "a repo without a commit: a stray file still blocks" block '' "$TMP/young"

mkdir "$TMP/plain"; printf 'x\n' > "$TMP/plain/capture.png"
run "a folder that is no git repo passes (cannot measure)" allow '' "$TMP/plain"

# The list has two homes, the rule text and the gate; this case fails when they differ.
node -e '
const fs = require("fs"), path = require("path");
const { CORE } = require(process.argv[1]);
const text = fs.readFileSync(path.join(path.dirname(process.argv[1]), "..", "rules", "working-rules.md"), "utf8");
const m = text.match(/\*\*Root files:\*\* only([\s\S]+?)\(an instance/);
const rule = m ? m[1].split(",").map((s) => s.trim()).filter(Boolean).sort() : [];
process.exit(JSON.stringify(rule) === JSON.stringify([...CORE].sort()) ? 0 : 1);
' "$(native "$GATE")" && pass "the gate's list is the rule's list (working-rules.md, File Rules)" || fail "the gate's list and the rule's list differ"

exit $FAIL
