#!/usr/bin/env bash
# covers: public-text-guard
#
# Fixture test for helpers/public-text-guard.cjs — both directions. A fake `gh` answers the
# visibility question; the watch list holds a made-up name. Every must-block case is also run
# against an always-allow stub and must come back "allow" there (negative control).
#
# Usage: bash scripts/test-public-text-guard.sh [gate.cjs]   (exit 0 = all fixtures pass)
set -u

native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY=python3; "$PY" -c "import sys" >/dev/null 2>&1 || PY=python
. "$(dirname "$0")/fixture-lib.sh"   # ok/bad, need_subject, assert_block/allow, RESULT line (fixture-lib.sh)
if [ $# -ge 1 ]; then GATE="$1"; else
  need_subject GATE helpers/public-text-guard.cjs
fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
NT=$(native "$T")
fail=0

STUB="$T/always-allow.cjs"
printf '%s\n' "process.stdin.resume(); process.stdin.on('end', () => process.exit(0));" > "$STUB"

# --- layout: a brain with a watch list, a fake gh, a public and a private clone ---
B="$T/brain"; mkdir -p "$B/.claude/rules" "$T/bin"
printf '{"names": ["zorbalina", "jozb\\u00e9"], "instances": ["zorba-rig"], "accounts": ["Zorbalina-lights"]}\n' > "$B/.claude/rules/leak-names.json"
cat > "$T/bin/fake-gh.cjs" <<'EOF'
const a = process.argv.slice(2).join(' ');
if (a.includes('repos/o/pub')) console.log('public');
else if (a.includes('repos/o/priv')) console.log('private');
else process.exit(1);
EOF
export PUBLIC_TEXT_GUARD_FAKE_GH="$NT/bin/fake-gh.cjs"
git init -q "$T/pubclone" && git -C "$T/pubclone" remote add origin https://github.com/o/pub.git
git init -q "$T/privclone" && git -C "$T/privclone" remote add origin git@github.com:o/priv.git
for c in pubclone privclone; do
  git -C "$T/$c" config user.name "acct"; git -C "$T/$c" config user.email "1+acct@users.noreply.github.com"
done
git init -q "$T/namedclone" && git -C "$T/namedclone" remote add origin https://github.com/o/pub.git
git -C "$T/namedclone" config user.name "Zorbalina Example"; git -C "$T/namedclone" config user.email "z@example.org"
git init -q "$T/namedpriv" && git -C "$T/namedpriv" remote add origin https://github.com/o/priv.git
git -C "$T/namedpriv" config user.name "Zorbalina Example"; git -C "$T/namedpriv" config user.email "z@example.org"
printf 'Thanks to Zorbalina for the review.\n' > "$T/named.md"
printf 'Thanks for the review.\n' > "$T/clean.md"

# run <gate> <cwd> <command> -> prints the exit code
run() {
  local json
  json=$(CMD="$3" CWD="$(native "$2")" node -e \
    'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$1" >/dev/null 2>&1
  echo $?
}
expect() { # <label> <want: block|allow> <cwd> <command>
  local rc want="$2"
  rc=$(run "$GATE" "$3" "$4")
  if { [ "$want" = block ] && [ "$rc" = 2 ]; } || { [ "$want" = allow ] && [ "$rc" = 0 ]; }; then ok "$1"; else bad "$1 (rc=$rc, want $want)"; fi
  if [ "$want" = block ]; then
    rc=$(run "$STUB" "$3" "$4")
    [ "$rc" = 0 ] || bad "$1: negative control did not allow (rc=$rc)"
  fi
}

expect "comment with a name to a public repo blocks"        block "$T" 'gh pr comment 1 -R o/pub --body "thanks zorbalina"'
expect "same comment to a private repo passes"              allow "$T" 'gh pr comment 1 -R o/priv --body "thanks zorbalina"'
expect "clean comment to a public repo passes"              allow "$T" 'gh pr comment 1 -R o/pub --body "thanks"'
expect "name only inside --body-file blocks"                block "$T" "gh pr create -R o/pub --title fix --body-file $NT/named.md"
expect "clean --body-file passes"                           allow "$T" "gh pr create -R o/pub --title fix --body-file $NT/clean.md"
expect "name inside \$(cat file) blocks"                    block "$T" "gh issue comment 3 -R o/pub --body \"\$(cat $NT/named.md)\""
expect "gh api field to a public repo blocks"               block "$T" 'gh api repos/o/pub/issues/1/comments -f body="hi Zorbalina"'
expect "genitive form in a file slug blocks"                block "$T" 'gh pr comment 1 -R o/pub --body "see reply-zorbalinas-wort-2026.md"'
expect "instance name (with a dash) blocks"                 block "$T" 'gh pr edit 2 -R o/pub --body "measured on zorba-rig"'
expect "a read command naming someone passes"               allow "$T" 'gh pr view 1 -R o/pub --jq ".body | test(\"zorbalina\")"'
expect "part of a longer word is no hit"                    allow "$T" 'gh pr comment 1 -R o/pub --body "zorbalinax"'
expect "unknown visibility counts as public"                block "$T" 'gh pr comment 1 -R o/gone --body "zorbalina"'
expect "commit message in a public clone blocks"            block "$T/pubclone" 'git commit -m "fix for zorbalina"'
expect "git -C into a public clone blocks"                  block "$T" "git -C $NT/pubclone commit -am \"zorbalina asked\""
expect "commit message in a private clone passes"           allow "$T/privclone" 'git commit -m "fix for zorbalina"'
expect "commit message file in a public clone blocks"       block "$T/pubclone" "git commit -F $NT/named.md"
expect "named commit AUTHOR in a public clone blocks"       block "$T/namedclone" 'git commit -m "clean message"'
expect "named author via git -C, no message flag, blocks"   block "$T" "git -C $NT/namedclone commit --amend --no-edit"
expect "named author in a private clone passes"             allow "$T/namedpriv" 'git commit -m "clean message"'
expect "neutral author in a public clone passes"            allow "$T/pubclone" 'git commit -m "clean message"'
# A collaborator's GitHub login (`accounts` in the watch list, the list leak-scan.py masks) is public on every PR; a
# watch-list name inside it is no leak (2026-12-14, Windows MA3 instance: its login holds a watch-list name and every core
# commit of that side was refused as "the commit author").
git init -q "$T/acctclone" && git -C "$T/acctclone" remote add origin https://github.com/o/pub.git
git -C "$T/acctclone" config user.name "Zorbalina-lights"; git -C "$T/acctclone" config user.email "123+Zorbalina-lights@users.noreply.github.com"
expect "a listed account as author in a public clone passes"  allow "$T/acctclone" 'git commit -m "clean message"'
expect "  ... its message still blocks with the bare name"     block "$T/acctclone" 'git commit -m "for zorbalina"'
expect "a post naming the listed account passes"              allow "$T" 'gh pr comment 1 -R o/pub --body "thanks @Zorbalina-lights"'
git -C "$T/acctclone" config user.name "Zorbalina-other"; git -C "$T/acctclone" config user.email "124+Zorbalina-other@users.noreply.github.com"
expect "a login that is not listed still blocks (control)"    block "$T/acctclone" 'git commit -m "clean message"'
said() { CMD='git commit -m "clean message"' CWD="$(native "$1")" node -e 'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))' | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" 2>&1; }
case "$(said "$T/acctclone")" in *'"Zorbalina-other" is missing under `accounts`'*) ok "  ... and the message names the missing entry" ;; *) bad "the missing accounts entry is not named" ;; esac
case "$(said "$T/namedclone")" in *'missing under `accounts`'*) bad "a person's name is offered as an account" ;; *"set git config"*) ok "a named author without a login gets the old advice (control)" ;; *) bad "named author: no advice" ;; esac
# a person's name typed into both fields is no login, and a login that IS a watched word is not freed by the list
who() { git -C "$T/acctclone" config user.name "$1"; git -C "$T/acctclone" config user.email "$2@users.noreply.github.com"; said "$T/acctclone"; }
case "$(who "Zorbalina Example" "Zorbalina Example")" in *'`accounts`'*) bad "a full name in both fields is offered as an account" ;; *"set git config"*) ok "a full name in both fields gets the old advice" ;; *) bad "full name: no advice" ;; esac
for l in Zorbalina zorba-rig; do
  case "$(who "$l" "9+$l")" in *'missing under `accounts`'*) bad "the watched word $l is offered as an account" ;; *'`accounts` does not free it'*) ok "a login that is the watched word $l: the message says the list does not free it" ;; *) bad "$l: no advice" ;; esac
done
# Review of #1051 (Windows instance, non-blocking, follow-up): an author named IN the command - --author, -c user.name /
# user.email, GIT_AUTHOR_*/GIT_COMMITTER_* as a prefix (bash) or $env: (PowerShell) - is the commit's author too; the
# guard read only the clone's configuration (git var).
expect "--author=<named> in a public clone blocks"           block "$T/pubclone" 'git commit --author="Zorbalina Example <z@example.org>" -m "clean"'
expect "--author <named> (space) in a public clone blocks"   block "$T/pubclone" "git commit --author 'Zorbalina Example <z@example.org>' -m clean"
expect "-c user.name=<named> in a public clone blocks"       block "$T/pubclone" 'git -c user.name="Zorbalina Example" commit -m "clean"'
expect "-c user.email=<named> in a public clone blocks"      block "$T/pubclone" 'git -c user.email=zorbalina@example.org commit -m "clean"'
expect "GIT_AUTHOR_NAME=<named> as a prefix blocks"          block "$T/pubclone" 'GIT_AUTHOR_NAME="Zorbalina Example" git commit -m "clean"'
expect "GIT_COMMITTER_EMAIL=<named> as a prefix blocks"      block "$T/pubclone" 'GIT_COMMITTER_EMAIL=zorbalina@example.org git commit -m "clean"'
expect "--author=<listed account> passes (control)"          allow "$T/pubclone" 'git commit --author="Zorbalina-lights <123+Zorbalina-lights@users.noreply.github.com>" -m "clean"'
expect "--author=<listed account> with a private address blocks" block "$T/pubclone" 'git commit --author="Zorbalina-lights <Zorbalina-lights@example.org>" -m "clean"'
expect "-c user.email=<private address> blocks"             block "$T/pubclone" 'git -c user.email=Zorbalina-lights@example.org commit -m "clean"'
expect "--author=<named> in a private clone passes (control)" allow "$T/privclone" 'git commit --author="Zorbalina Example <z@example.org>" -m "clean"'
pse=$(json=$(CMD='$env:GIT_AUTHOR_NAME = "Zorbalina Example"; git commit -m clean' CWD="$NT/pubclone" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))'); printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$pse" = 2 ] && ok "PowerShell \$env:GIT_AUTHOR_NAME = <named> blocks" || bad "PowerShell \$env:GIT_AUTHOR_NAME = <named> blocks (rc=$pse)"
# PowerShell's --% takes the text as it stands, but not past a && (own read of #1291: a comment behind one went out unread)
for c in 'git fetch --% origin && gh pr comment 1 -R o/pub --body "thanks zorbalina"' "git status '--%' & gh pr comment 1 -R o/pub --body \"thanks zorbalina\""; do
  json=$(CMD="$c" CWD="$NT" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && ok "PowerShell, a comment behind --%: ${c%% gh*}" || bad "PowerShell, a comment behind --% passed (rc=$rc): ${c%% gh*}"
done
# The mask rule lives in ONE place, scripts/leak-scan.py mask_accounts(); the guard's JS copy is held equal to it here.
for s in "thanks @Zorbalina-lights" "zorbalina-lights and zorbalina" "x-Zorbalina-lights" "Zorbalina-lightsx" "ZORBALINA-LIGHTS!"; do
  js=$(node -e 'process.stdout.write(require(process.argv[1]).maskAccounts(process.argv[2], ["Zorbalina-lights", "zorbalina"], ["zorbalina"]))' "$(native "$GATE")" "$s")
  py=$("$PY" -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("ls", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); sys.stdout.write(m.mask_accounts(sys.argv[2], ["Zorbalina-lights", "zorbalina"], ["zorbalina"]))' "$(native "$ROOT/scripts/leak-scan.py")" "$s")
  [ -n "$js" ] && [ "$js" = "$py" ] && ok "mask parity guard/leak-scan: '$s' -> '$js'" || bad "mask parity: '$s' js='$js' py='$py'"
done
# A write word INSIDE quotes is data (measured 2026-10-29 on the macOS instance: a grep pattern "a|git tag|b" in a
# clone with a named author was refused as a tag); a quoted command that a shell RUNS stays a write.
expect "write word inside a quoted grep pattern passes"     allow "$T/namedclone" 'git grep -n -E "heredoc|git tag|gh pr merge" -- x'
expect "a commit run through bash -c still blocks"          block "$T/namedclone" 'bash -c "git commit -m x"'
expect "named author via a quoted git -C path blocks"       block "$T" "git -C \"$NT/namedclone\" commit --amend --no-edit"
# home paths built at run time: a literal one would trip the core's own leak-scan. The file under
# the named home EXISTS here (2026-10-25: an unreadable file blocks on its own, see below), so
# what this case proves is that the name in the PATH is not scanned.
U="Users"; HOME_MAC="$T/$U/zorbalina"; HOME_WIN="C:\\$U\\zorbalina"
mkdir -p "$HOME_MAC" && printf 'clean\n' > "$HOME_MAC/clean.md"
expect "a name only in a home path passes"                  allow "$T" "gh pr create -R o/pub --title fix --body-file $(native "$HOME_MAC")/clean.md"
# the Windows home form cannot exist on every runner: it blocks as UNREADABLE, never as a name
reason() { # <cwd> <command> -> the gate's stderr
  local json
  json=$(CMD="$2" CWD="$(native "$1")" node -e \
    'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" 2>&1 >/dev/null
}
why=$(reason "$T" "gh pr comment 1 -R o/pub --body-file $HOME_WIN\\clean.md")
case "$why" in
  *"names someone"*) bad "a name only in a Windows home path: blocked as a NAME (the path was scanned)" ;;
  *"cannot be read"*) ok "a name only in a Windows home path: blocked only as unreadable, the path is not scanned" ;;
  *) bad "a name only in a Windows home path: unexpected verdict ($why)" ;;
esac
expect "a name in the text next to a home path still blocks" block "$T" "gh pr comment 1 -R o/pub --body \"hi zorbalina\" --repo o/pub"
mkdir -p "$T/scratch-Users-zorbalina-proj" && printf 'clean\n' > "$T/scratch-Users-zorbalina-proj/b.md"
expect "a name inside an existing path passes"              allow "$T" "gh pr create -R o/pub --title fix --body-file $NT/scratch-Users-zorbalina-proj/b.md"
expect "a slash word in the text is no path, still blocks"  block "$T" 'gh pr comment 1 -R o/pub --body "see zorbalina/notes"'
# `~` in the command: the shell expands it, so the guard must too (2026-10-18, Windows instance).
# Before: `git -C ~/<private clone>` found no remote and blocked as "unknown"; a `--body-file
# ~/<file>` stayed unread — and unscanned, so a name in it passed. HOME points at the fixture.
HOME="$NT" USERPROFILE="$NT" expect "git -C ~/<private clone> passes"  allow "$T" 'git -C ~/privclone commit -m "fix for zorbalina"'
HOME="$NT" USERPROFILE="$NT" expect "git -C ~/<public clone> blocks"   block "$T" 'git -C ~/pubclone commit -m "fix for zorbalina"'
HOME="$NT" USERPROFILE="$NT" expect "name inside --body-file ~/<file> blocks" block "$T" 'gh pr comment 1 -R o/pub --body-file ~/named.md'
HOME="$NT" USERPROFILE="$NT" expect "clean --body-file ~/<file> passes"       allow "$T" 'gh pr comment 1 -R o/pub --body-file ~/clean.md'

# Only the PUBLISHED text is scanned (2026-10-19): the values of the text flags and fields, the
# gh api endpoint, the commit message, the handed-over files. Paths, comments, the working
# directory are never published. Before, the guard scanned the whole command and masked path
# forms: a comment or a path with a missing parent blocked, and a path-shaped word INSIDE a body
# was masked and passed unchecked.
expect "a name only in a shell comment passes"              allow "$T" 'gh pr comment 1 -R o/pub --body "thanks" # zorbalina asked'
# 2026-10-25: a --body-file the guard cannot read is refused in public (the shell may read what node
# cannot - measured on a Windows brain with a Git Bash path), free in private; the name in the PATH
# is still not what blocks (the message names the unreadable file, not a watch-list word).
expect "an unreadable --body-file blocks in public (unsure)"   block "$T" "gh pr create -R o/pub --title fix --body-file $NT/no-such-zorbalina/x.md"
# An unquoted name ends where the shell ends the word (2027-01-01: the semicolon was read as part of it, two calls held)
for sep in '; git status' '&& git status' '| cat'; do
  expect "a clean -F file right in front of '$sep' passes"     allow "$T" "git -C $NT/pubclone commit -q -F $NT/clean.md$sep"
  expect "... a clean --body-file too"                         allow "$T" "gh pr comment 1 -R o/pub --body-file $NT/clean.md$sep"
  expect "... a clean body=@ file too"                         allow "$T" "gh api repos/o/pub/issues/1/comments -F body=@$NT/clean.md$sep"
  expect "... a name inside the -F file still blocks"          block "$T" "git -C $NT/pubclone commit -q -F $NT/named.md$sep"
  expect "... a name inside the --body-file still blocks"      block "$T" "gh pr comment 1 -R o/pub --body-file $NT/named.md$sep"
  expect "... an unreadable -F file still blocks"              block "$T" "git -C $NT/pubclone commit -q -F $NT/no-such-folder/x.md$sep"
done
expect "-F from a process substitution blocks as unreadable"   block "$T" "git -C $NT/pubclone commit -q -F <(cat $NT/named.md)"
expect "an unreadable --body-file passes in private"           allow "$T" "gh pr create -R o/priv --title fix --body-file $NT/no-such-folder/x.md"
expect "an unreadable -F body=@file blocks in public"          block "$T" "gh api repos/o/pub/issues/1/comments -F body=@$NT/no-such-folder/x.md"
expect "a name in the git -C path, clean message, passes"   allow "$T" "git -C $NT/pubclone/../zorbalina-gone/../pubclone commit -m \"clean message\""
expect "a path-shaped word inside the body blocks"          block "$T" "gh pr comment 1 -R o/pub --body \"see $NT/scratch-Users-zorbalina-proj/b.md\""
expect "short title flag -t blocks"                         block "$T" 'gh issue create -R o/pub -t "for zorbalina" -b "x"'
expect "--title=<text> blocks"                              block "$T" 'gh pr create -R o/pub --title=zorbalina --body x'
expect "release notes -n block"                             block "$T" 'gh release create v1 -R o/pub -n "thanks zorbalina"'
expect "gh pr create -F <file> reads the file"              block "$T" "gh pr create -R o/pub --title fix -F $NT/named.md"
expect "gh api -F body=@<file> reads the file"              block "$T" "gh api repos/o/pub/issues/1/comments -F body=@$NT/named.md"
expect "gh api clean field passes"                          allow "$T" 'gh api repos/o/pub/issues/1/comments -f body="thanks"'
expect "gh api endpoint naming someone blocks"              block "$T" 'gh api repos/o/pub/contents/notes-zorbalina.md -X PUT -f message=x'
expect "git -am <text> blocks"                              block "$T/pubclone" 'git commit -am "zorbalina asked"'
expect "git -m<text> attached blocks"                       block "$T/pubclone" 'git commit -mzorbalina'
expect "git --message=<text> blocks"                        block "$T/pubclone" 'git commit --message="for zorbalina"'
expect "a second command after ; is read too"               block "$T" 'echo ok; gh pr comment 1 -R o/pub --body "zorbalina"'
expect "an unknown \$(...) in the body is checked"          block "$T" 'gh pr comment 1 -R o/pub --body "$(echo zorbalina)"'
expect "a heredoc is read whole and blocks"                 block "$T" "gh pr comment 1 -R o/pub --body \"\$(cat <<'X'
zorbalina
X
)\""
expect "an unbalanced quote is read whole and blocks"       block "$T" 'gh pr comment 1 -R o/pub --body "zorbalina'
# PowerShell: a backslash is a path separator, not an escape - the handed-over file keeps its
# path (checked on the parser, so it runs on every OS; the file read itself is the same code)
got=$(GATE_JS="$(native "$GATE")" node -e '
  const { publishedText } = require(process.env.GATE_JS);
  const ps = publishedText("gh pr comment 1 -R o/pub --body-file C:\\U\\x\\b.md", true).files[0];
  const sh = publishedText("gh pr comment 1 -R o/pub --body-file \"C:\\U\\x\\b.md\"", false).files[0];
  process.stdout.write(ps + "|" + sh);' 2>&1)
[ "$got" = 'C:\U\x\b.md|C:\U\x\b.md' ] && ok "backslash paths survive (PowerShell, bash double quotes)" \
  || bad "backslash paths survive (got: $got)"

# no watch list: nothing to check against
rc=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr comment 1 -R o/pub --body zorbalina"}}' \
     | CLAUDE_PROJECT_DIR="$NT/nobrain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$rc" = 0 ] && ok "no watch list allows" || bad "no watch list allows (rc=$rc)"
# 2026-10-25: text through a shell variable is invisible to the guard - refused in public, free in
# private; a literal '$5' is no variable. Measured the same day: a collaborator's brain posted a
# name into the public core through --body-file and nothing refused it (its own watch list).
expect "a shell variable in --body to a public repo blocks"  block "$T" 'gh pr comment 1 -R o/pub --body "see $BODY"'
expect "a \${VAR} form in --body to a public repo blocks"    block "$T" 'gh pr comment 1 -R o/pub --body "see ${BODY}"'
expect "the same variable to a private repo passes"         allow "$T" 'gh pr comment 1 -R o/priv --body "see $BODY"'
expect "a literal single-quoted \$VAR passes"               allow "$T" "gh pr comment 1 -R o/pub --body 'see \$BODY'"
expect "a dollar amount is no variable"                     allow "$T" 'gh pr comment 1 -R o/pub --body "costs $5"'
# parties.json of the shared memory is a second source of names: a brain whose own watch list
# is EMPTY still refuses the names of every party (the measured gap of 2026-10-25).
P="$T/shared"; mkdir -p "$P" "$T/brain-empty/.claude/rules"
printf '{"people": {"quxperson": {"github": "qux-gh", "devices": {"qux-win": {"os": "windows"}}, "legacy_ids": ["workstation"]}}}\n' > "$P/parties.json"
printf '{"names": [], "instances": []}\n' > "$T/brain-empty/.claude/rules/leak-names.json"
run_brain() { # <brain dir> <cwd> <command> -> exit code, with the shared-memory fixture
  local json
  json=$(CMD="$3" CWD="$(native "$2")" node -e \
    'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | SHARED_MEMORY_REPO="$(native "$P")" CLAUDE_PROJECT_DIR="$(native "$1")" node "$GATE" >/dev/null 2>&1
  echo $?
}
rc=$(run_brain "$T/brain-empty" "$T" 'gh pr comment 1 -R o/pub --body "thanks quxperson"')
[ "$rc" = 2 ] && ok "empty own list: a parties.json person still blocks" || bad "empty own list: a parties.json person still blocks (rc=$rc)"
rc=$(run_brain "$T/brain-empty" "$T" 'gh pr comment 1 -R o/pub --body "measured on qux-win"')
[ "$rc" = 2 ] && ok "empty own list: a parties.json device id blocks" || bad "empty own list: a parties.json device id blocks (rc=$rc)"
rc=$(run_brain "$T/brain-empty" "$T" 'gh pr comment 1 -R o/priv --body "thanks quxperson"')
[ "$rc" = 0 ] && ok "parties.json name to a private repo passes" || bad "parties.json name to a private repo passes (rc=$rc)"
rc=$(run_brain "$T/brain-empty" "$T" 'gh pr comment 1 -R o/pub --body "the workstation is on"')
[ "$rc" = 0 ] && ok "a legacy id (plain word) is not on the list" || bad "a legacy id (plain word) is not on the list (rc=$rc)"
rc=$(run_brain "$T/brain" "$T" 'gh pr comment 1 -R o/pub --body "thanks quxperson"')
[ "$rc" = 2 ] && ok "own list plus parties.json: both sources count" || bad "own list plus parties.json: both sources count (rc=$rc)"
rc=$(SHARED_MEMORY_REPO="$(native "$T/no-shared")" run "$GATE" "$T" 'gh pr comment 1 -R o/pub --body "thanks quxperson"')
[ "$rc" = 0 ] && ok "no parties.json: only the own list (control)" || bad "no parties.json: only the own list (control, rc=$rc)"

# Git Bash drive paths become native before node reads them (unit cases on the exported helper;
# the rewrite applies on win32 only, so the platform is forced through the test)
got=$(GATE_JS="$(native "$GATE")" node -e '
  const { nativePath } = require(process.env.GATE_JS);
  Object.defineProperty(process, "platform", { value: "win32" });
  console.log([nativePath("/c/dir/x/f.md"), nativePath("/d"), nativePath("C:/dir/x/f.md"), nativePath("rel/f.md")].join("|"));')
[ "$got" = "C:/dir/x/f.md|D:/|C:/dir/x/f.md|rel/f.md" ] && ok "nativePath: /c/... -> C:/..., drive root, native and relative untouched" \
  || bad "nativePath rewrite (got: $got)"
got=$(GATE_JS="$(native "$GATE")" node -e '
  const { nativePath } = require(process.env.GATE_JS);
  Object.defineProperty(process, "platform", { value: "darwin" });
  console.log(nativePath("/c/dir/x/f.md"));')
[ "$got" = "/c/dir/x/f.md" ] && ok "nativePath: no rewrite outside Windows" || bad "nativePath outside Windows (got: $got)"

# another tool: not this gate's business
rc=$(printf '%s' '{"tool_name":"Edit","tool_input":{"file_path":"x","new_string":"zorbalina"}}' \
     | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$rc" = 0 ] && ok "non-Bash tool allows" || bad "non-Bash tool allows (rc=$rc)"
# the PowerShell tool carries the same command and is the same channel (Windows, 2026-10-16)
rc=$(printf '%s' '{"tool_name":"PowerShell","tool_input":{"command":"gh pr comment 1 -R o/pub --body zorbalina"}}'      | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$rc" = 2 ] && ok "PowerShell write to a public repo blocks" || bad "PowerShell write to a public repo blocks (rc=$rc)"
# the visibility answer is cached for the next call
grep -q '"o/pub"' "$B/.claude-state/repo-visibility.json" 2>/dev/null && ok "visibility cached" || bad "visibility cached"

# Leak-scan patterns on the published text (2026-11-02; measured 2026-10-25: a home-path placeholder went into a
# public PR body and only the repo's CI saw it). Values built at run time - literal ones would trip the core's own
# leak-scan on this file.
HP="/$U/someperson/notes"; IP="192.168.""77.20"; ML="someone@""mailbox.de"
expect "home path in a public body blocks"                  block "$T" "gh pr comment 1 -R o/pub --body \"see $HP\""
expect "private IP in a public body blocks"                 block "$T" "gh pr comment 1 -R o/pub --body \"device at $IP\""
expect "mail address in a public body blocks"               block "$T" "gh pr comment 1 -R o/pub --body \"ask $ML\""
expect "the same home path to a private repo passes"        allow "$T" "gh pr comment 1 -R o/priv --body \"see $HP\""
printf 'see %s\n' "$HP" > "$T/leaky.md"
expect "home path only inside --body-file blocks"           block "$T" "gh pr create -R o/pub --title fix --body-file $NT/leaky.md"
expect "the <home> placeholder passes"                      allow "$T" 'gh pr comment 1 -R o/pub --body "see <home>/notes"'
expect "a home path only in the --body-file PATH passes"    allow "$T" "gh pr create -R o/pub --title fix --body-file $(native "$HOME_MAC")/clean.md"

# A local script the command runs is read one level deep (2026-11-12, both instances: posts made inside
# `bash <file>` went out unread - the guard saw only the outer command).
SC="$T/scripts"; mkdir -p "$SC"
printf '%s\n' '#!/usr/bin/env bash' '# posts the fix note' 'gh pr comment "$1" -R o/pub --body "fixed, thanks zorbalina"' > "$SC/named.sh"
printf '%s\n' '#!/usr/bin/env bash' '# the reviewer'"'"'s note, said to zorbalina only in this comment' 'gh pr comment "$1" -R o/pub --body "fixed in $2"' > "$SC/clean.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo "zorbalina"' > "$SC/quiet.sh"
printf '%s\n' '#!/usr/bin/env bash' 'gh pr comment "$1" -R "$2" --body "$(printf '"'"'fixed in %s, thanks zorbalina'"'"' "$3")"' > "$SC/printf.sh"
printf '%s\n' '#!/usr/bin/env bash' "gh pr comment 1 -R o/pub --body \"see $HP\"" > "$SC/leaky.sh"
printf '%s\n' '#!/usr/bin/env bash' "gh pr comment 1 -R o/pub --body-file $NT/named.md" > "$SC/file.sh"
cp "$SC/named.sh" "$SC/direct.sh"; chmod +x "$SC/direct.sh"
expect "a script run as bash <file> posting a name blocks"   block "$T" "bash $NT/scripts/named.sh 5"
expect "the same script without the name passes"            allow "$T" "bash $NT/scripts/clean.sh 5 abc123"
expect "a script that posts nothing passes"                 allow "$T" "bash $NT/scripts/quiet.sh"
expect "the name in a printf template, repo from \$2, blocks" block "$T" "bash $NT/scripts/printf.sh 5 o/pub abc123"
expect "a repo from \$2 is unknown, not the private cwd's"   block "$T/privclone" "bash $NT/scripts/printf.sh 5 o/pub abc123"
expect "a home path in a script's body blocks"             block "$T" "bash $NT/scripts/leaky.sh"
expect "a name in a file the script hands over blocks"      block "$T" "sh $NT/scripts/file.sh"
expect "a script run directly (./path) is read too"         block "$SC" "./direct.sh 5"
expect "a script after a ; and VAR= prefix is read too"     block "$T" "echo go; X=1 bash -e $NT/scripts/named.sh 5"
expect "a script path that does not exist passes"           allow "$T" "bash $NT/scripts/no-such.sh"
# The core's own guard fixture only (operator 2026-11-18, "Ja, eng begrenzt"): scripts/test-guards.sh with
# helpers/public-text-guard.cjs beside it. The same body under another name, or without the guard beside it, is read.
FX="$T/fxcore"; mkdir -p "$FX/scripts" "$FX/helpers" "$T/fxother/scripts"
cp "$SC/named.sh" "$FX/scripts/test-guards.sh"; : > "$FX/helpers/public-text-guard.cjs"
cp "$SC/named.sh" "$FX/scripts/test-other.sh"; cp "$SC/named.sh" "$T/fxother/scripts/test-guards.sh"
# ...and only in a checkout of the core repo (review 2026-11-18: any file of that name passed): a tree whose origin is
# another repo is read (control), the core's own origin passes.
cp -R "$FX" "$T/fxfake"; git init -q "$T/fxfake"; git -C "$T/fxfake" remote add origin https://github.com/o/pub.git
expect "the same layout in another repo is read (control)"   block "$T" "bash $(native "$T")/fxfake/scripts/test-guards.sh 5"
git init -q "$FX"; git -C "$FX" remote add origin https://github.com/arche-goah/agent-brain.git
expect "the core's own guard fixture is not read as posts"  allow "$T" "bash $(native "$FX")/scripts/test-guards.sh"
cp "$SC/named.sh" "$FX/scripts/test-public-text-guard.sh"
expect "the guard's second fixture is not read as posts"    allow "$T" "bash $(native "$FX")/scripts/test-public-text-guard.sh"
expect "another script beside the guard is read (control)"  block "$T" "bash $(native "$FX")/scripts/test-other.sh 5"
expect "test-guards.sh without the guard beside it is read (control)" block "$T" "bash $(native "$T")/fxother/scripts/test-guards.sh 5"
# 2026-11-18 (7 of 14 core fixtures refused on a hand run): one `$(` anywhere made every quoted probe argument a command.
# Now only what the shell runs is read: `$( )` and backtick bodies (not inside single quotes, not escaped), and the
# quoted text of a segment whose own command is `sh -c` / `eval`.
if [ -f "$ROOT/scripts/test-review-claim-gate.sh" ]; then
  expect "a core fixture whose gh commands are probe arguments is no post (red on the previous guard)" allow "$T" "bash $(native "$ROOT")/scripts/test-review-claim-gate.sh"
fi
cp "$SC/named.sh" "$SC/probes-post.sh"; printf '%s\n' 'n="$(date)"' 'probe "x" "gh api -X POST repos/o/r/issues -f body=y"' >> "$SC/probes-post.sh"
# 2026-12-22 (Windows instance): test-open-items.sh, without a `covers:` line, was read as a script that posts. Every shipped
# fixture is run through the guard; the name alone frees nothing.
held=""
for x in "$ROOT"/scripts/test-*.sh "$ROOT"/scripts/*-test.sh; do
  [ "$(basename "$x")" = "test-guards.sh" ] && continue; [ "$(basename "$x")" = "test-public-text-guard.sh" ] && continue   # judged by the origin, above
  json=$(CWD="$(native "$T")" CMD="bash $(native "$x")" node -e 'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; [ $? -eq 2 ] && held="$held $(basename "$x")"
done
[ -z "$held" ] && ok "no shipped fixture is held as a script that posts" || bad "held as posts (add a covers: line):$held"
cp "$SC/named.sh" "$SC/test-named.sh"
expect "a script named like a fixture that posts still blocks (control)" block "$T" "bash $NT/scripts/test-named.sh 5"
expect "a real post beside probe arguments still blocks (control)" block "$T" "bash $NT/scripts/probes-post.sh 5"
# 2026-12-23: a brain's own gate test without the line was held twice as a post, and the refusal did not say what was missing
for x in test-own-gate.sh own-gate.sh; do printf '%s\n' '#!/bin/bash' 'gh pr comment 1 -R o/pub --body-file nope.md' > "$SC/$x"; done
hint() { CWD="$(native "$T")" CMD="bash $NT/scripts/$1" node -e 'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))' | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" 2>&1 >/dev/null; }
case "$(hint test-own-gate.sh)" in *BLOCKED*"# covers:"*) ok "a held test is told of the covers: line" ;; *) bad "no hint: $(hint test-own-gate.sh)" ;; esac
case "$(hint own-gate.sh)" in *"# covers:"*) bad "the hint stands for a script that is no test" ;; *BLOCKED*) ok "control: another held script is not" ;; *) bad "own-gate.sh was not held" ;; esac
# ... in every refusal a test can meet, not only the unreadable text: a watched name, a leak pattern
printf '%s\n' '#!/bin/bash' 'gh pr comment 1 -R o/pub --body "thanks zorbalina"' > "$SC/test-own-name.sh"
printf '%s\n' '#!/bin/bash' "gh pr comment 1 -R o/pub --body \"see /Users/""someperson/x\"" > "$SC/test-own-leak.sh"
case "$(hint test-own-name.sh)" in *"watch list: "*"# covers:"*) ok "a test held for a name is told of it too" ;; *) bad "no hint: $(hint test-own-name.sh)" ;; esac
case "$(hint test-own-leak.sh)" in *"leak-scan refuses"*"# covers:"*) ok "a test held for a leak pattern is told of it too" ;; *) bad "no hint: $(hint test-own-leak.sh)" ;; esac
case "$(hint named.sh)" in *"# covers:"*) bad "the hint stands for a named script that is no test" ;; *BLOCKED*) ok "control: a named script that is no test is not" ;; *) bad "named.sh was not held" ;; esac
# A named post the shell RUNS is read with its text (review of #615, the Windows instance: all of these passed before)
expect "a named post through bash -c blocks"                 block "$T" "bash -c 'gh pr comment 1 -R o/pub --body \"thanks zorbalina\"'"
expect "a named post through bash -lc blocks"                block "$T" "bash -lc 'gh pr comment 1 -R o/pub --body \"thanks zorbalina\"'"
expect "a named post through sh -ec blocks"                  block "$T" "sh -ec 'gh pr comment 1 -R o/pub --body \"thanks zorbalina\"'"
expect "a named post inside \$( ) in double quotes blocks"    block "$T" 'echo "$(gh pr comment 1 -R o/pub --body "thanks zorbalina")"'
expect "a clean post through bash -c passes (control)"       allow "$T" "bash -c 'gh pr comment 1 -R o/pub --body \"thanks\"'"
expect "a script path the guard cannot expand blocks (unknown target)" block "$T" 'bash "$NOSUCHDIR/named.sh" 5'
expect "the same unreadable script from a private clone passes" allow "$T/privclone" 'bash "$NOSUCHDIR/named.sh" 5'
# PowerShell scripts the same way (debt named in #515): pwsh/powershell with a .ps1, `& x.ps1`, a .ps1 run by path
printf '%s\n' '# posts the fix note' 'gh pr comment 5 -R o/pub --body "fixed, thanks zorbalina"' > "$SC/named.ps1"
printf '%s\n' '# the reviewer'"'"'s note' 'gh pr comment 5 -R o/pub --body "fixed in abc123"' > "$SC/clean.ps1"
expect "pwsh -File <x.ps1> posting a name blocks"           block "$T" "pwsh -NoProfile -ExecutionPolicy Bypass -File $NT/scripts/named.ps1"
expect "powershell <x.ps1> posting a name blocks"           block "$T" "powershell.exe $NT/scripts/named.ps1"
expect "a .ps1 run by its path blocks"                      block "$T" "$NT/scripts/named.ps1"
expect "the same .ps1 without the name passes"              allow "$T" "pwsh -File $NT/scripts/clean.ps1"
expect "pwsh -Command with inline text names no file"       allow "$T" "pwsh -Command Get-Date $NT/scripts/named.ps1"
# A script's comment lines are no commands, for the target either (measured 2026-11-25, macOS instance: the update script
# of a private brain was held as a post to the public core - the first `git -C` in its text was a comment, and the
# commit author of the brain became "a name for a public repo"). The commit runs in the folder the script runs in.
mkdir -p "$T/namedpriv/scripts"
printf '%s\n' '#!/usr/bin/env bash' '# `git -C ../pubclone rev-parse --git-dir` is NOT the test here' 'git commit -q -m "chore: update"' > "$T/namedpriv/scripts/up.sh"
printf '%s\n' '#!/usr/bin/env bash' '# then git -C ../pubclone commit -m x would go public' 'git commit -q -m "chore: update"' > "$T/namedpriv/scripts/up2.sh"
printf '%s\n' '#!/usr/bin/env bash' '# the update' 'git -C ../namedclone commit -q -m "chore: update"' > "$T/namedpriv/scripts/up-pub.sh"
mkdir -p "$T/namedclone/scripts"
printf '%s\n' '#!/usr/bin/env bash' '# `git -C ../privclone rev-parse --git-dir` is NOT the test here' 'git commit -q -m "chore: update"' > "$T/namedclone/scripts/up.sh"
expect "a git -C in a script's comment is no target (private brain commit passes)" allow "$T/namedpriv" "bash scripts/up.sh"
expect "a git -C commit in a comment is no commit target either"                  allow "$T/namedpriv" "bash scripts/up2.sh"
expect "a private git -C in a comment does not hide a public commit (control)"    block "$T/namedclone" "bash scripts/up.sh"
expect "a real git -C commit to a public repo in a script blocks (control)"        block "$T/namedpriv" "bash scripts/up-pub.sh"
# Only a call that publishes is a target: a read in a public clone before a private commit is no post there (the same
# measurement - the update script fetches in the core submodule, then commits in the brain).
printf '%s\n' '#!/usr/bin/env bash' 'git -C ../namedclone fetch -q' 'if git commit -q -m "chore: update"; then git push -q; fi' > "$T/namedpriv/scripts/fetch.sh"
expect "a read in a public clone, then a private commit, passes"                  allow "$T/namedpriv" "bash scripts/fetch.sh"
expect "the same as one command passes"                                            allow "$T/namedpriv" 'git -C ../namedclone fetch -q; git commit -q -m "chore: update"'
# A public repo named inside another command's TEXT is no target (2026-12-01 and 2026-12-03, macOS instance: a sed
# payload wrote a ledger check line `gh pr list -R <public repo>`, and the private commit in the same command was judged
# as a post there - its author "a name for a public repo"). -R and repos/ are read from gh calls only.
expect "a -R <public repo> inside a sed payload, then a private commit, passes"   allow "$T/namedpriv" "sed -i '' 's/x/check: gh pr list -R o\/pub --state merged/' notes.md; git commit -q -m \"ledger\" -- notes.md"
expect "a repos/<public repo> inside an echo, then a private commit, passes"      allow "$T/namedpriv" 'echo "see repos/o/pub/pulls" >> notes.md; git commit -q -m ledger -- notes.md'
expect "a real gh call to the public repo in the same command still counts (control)" block "$T/namedpriv" 'git commit -q -m ledger -- notes.md; gh pr comment 5 -R o/pub --body "thanks zorbalina"'
# 2026-12-13 (macOS instance, 4 of 13 false refusals in 30 days): a gh READ in the same command named the target - `gh pr
# list -R <public repo>` made a private commit a post there, and the agent deleted dated quotes from private commits to
# pass. -R and repos/ come from WRITING gh calls only.
expect "a gh pr list -R <public>, then a named private commit, passes"  allow "$T" "gh pr list -R o/pub --state open; git -C $NT/namedpriv commit -m \"zorbalina asked\""
expect "a gh api read of repos/<public>, then a private commit, passes" allow "$T" "gh api repos/o/pub/pulls --jq '.[].number'; git -C $NT/privclone commit -m \"zorbalina\""
expect "a gh read of a private repo does not hide a public post (control)" block "$T" 'gh pr list -R o/priv; gh pr comment 1 -R o/pub --body "thanks zorbalina"'
expect "a gh api write to repos/<public> still names it (control)"    block "$T/privclone" 'gh api -X POST repos/o/pub/issues/1/comments -f body="hi zorbalina"'
# Each text against the call that carries it: two posts with their own repo are judged post by post
expect "a named private post next to a clean public post passes"      allow "$T" 'gh pr comment 1 -R o/priv --body "thanks zorbalina"; gh pr comment 2 -R o/pub --body "thanks"'
expect "a named public post next to a clean private post blocks (control)" block "$T" 'gh pr comment 1 -R o/priv --body "thanks"; gh pr comment 2 -R o/pub --body "thanks zorbalina"'
expect "a post without -R goes to its folder even beside a private -R" block "$T/pubclone" 'gh pr comment 1 -R o/priv --body "thanks"; gh pr comment 2 --body "thanks zorbalina"'
# The folder as a shell variable (Windows report 2026-12-14, `git -C $R commit` held as "visibility unknown"): the
# environment's value counts as the shell's; one nobody sets stays unknown, and the refusal says why.
R="$NT/privclone" expect "git -C \$R with R from the environment, private, passes" allow "$T" 'git -C $R commit -m "zorbalina asked"'
R="$NT/pubclone" expect "git -C \$R with R from the environment, public, blocks (control)" block "$T" 'git -C $R commit -m "zorbalina asked"'
printf 'R=%s\n' "$NT/pubclone" > "$NT/set-r.sh"
# deep review of #1043: R exported private, the command re-sets it to the public clone in a form the reader does not parse -
# the stale env value must not win (each passed on the first head, the base held them)
for form in "for R in $NT/pubclone; do git -C \$R commit -m 'zorbalina asked'; done" \
            "declare R=$NT/pubclone; git -C \$R commit -m 'zorbalina asked'" \
            "R+=/../pubclone; git -C \$R commit -m 'zorbalina asked'" \
            "{ R=$NT/pubclone; }; git -C \$R commit -m 'zorbalina asked'" \
            "readonly R=$NT/pubclone; git -C \$R commit -m 'zorbalina asked'" \
            "if true; then R=$NT/pubclone; fi; git -C \$R commit -m 'zorbalina asked'" \
            "read R <<< $NT/pubclone; git -C \$R commit -m 'zorbalina asked'" \
            "printf -v R '%s' $NT/pubclone; git -C \$R commit -m 'zorbalina asked'" \
            "select R in $NT/pubclone; do git -C \$R commit -m 'zorbalina asked'; break; done <<< 1" \
            "source $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'" \
            ". $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'" \
            "eval \"R=$NT/pubclone\"; git -C \$R commit -m 'zorbalina asked'" \
            "{ source $NT/set-r.sh; }; git -C \$R commit -m 'zorbalina asked'" \
            "if true; then . $NT/set-r.sh; fi; git -C \$R commit -m 'zorbalina asked'" \
            "builtin source $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'" \
            "x=1 source $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'" \
            "case 1 in 1) source $NT/set-r.sh;; esac; git -C \$R commit -m 'zorbalina asked'" \
            "\\source $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'" \
            "g() { . $NT/set-r.sh; }; g; git -C \$R commit -m 'zorbalina asked'" \
            "function g { source $NT/set-r.sh; }; g; git -C \$R commit -m 'zorbalina asked'"; do
  R="$NT/privclone" expect "env R private, re-set unparsed: ${form%%;*}" block "$T" "$form"
done
# delta review of #1043 at a679a0b3: a source/./eval clears every variable known at that point, positionally - an
# assignment in the command before it does not win, one after it and a call before it keep theirs
expect "R=<private>; source f; git -C \"\$R\" commit with a name blocks" block "$T" "R=$NT/privclone; source $NT/set-r.sh; git -C \"\$R\" commit -m 'zorbalina asked'"
expect "R=<private>; git -C \$R commit; then source f, passes (control)" allow "$T" "R=$NT/privclone; git -C \$R commit -m 'zorbalina asked'; source $NT/set-r.sh"
expect "source f; R=<private>; git -C \$R commit passes (control)" allow "$T" "source $NT/set-r.sh; R=$NT/privclone; git -C \$R commit -m 'zorbalina asked'"
printf '$R = %s\n' "'$NT/pubclone'" > "$NT/set-r.ps1"
psdot=$(json=$(CMD="\$R = '$NT/privclone'; . $NT/set-r.ps1; git -C \$R commit -m 'zorbalina'" CWD="$NT" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))'); printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$psdot" = 2 ] && ok "PowerShell \$R = '<private>'; . f.ps1; git -C \$R with a name blocks" || bad "PowerShell \$R = '<private>'; . f.ps1; git -C \$R with a name blocks (rc=$psdot)"
# review at 870f50da: a wrapper's options are skipped too, and a PowerShell value counts only when nothing else sets it
for f in 'command -p source' 'command -- source' 'command -p .' 'time -p source'; do
  R="$NT/privclone" expect "$f f; git -C \$R with a name blocks" block "$T" "$f $NT/set-r.sh; git -C \$R commit -m 'zorbalina asked'"
done
pwsh_rc() { json=$(CMD="$1" CWD="$NT" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))'); printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?; }
for f in "Set-Variable -Name R -Value '$NT/pubclone'" "sv R '$NT/pubclone'" "\$R='$NT/pubclone'" "\${R} = '$NT/pubclone'" "\$script:R = '$NT/pubclone'" \
         "\$r = '$NT/pubclone'" "\$R = Get-Content f.txt" "iex (Get-Content f.ps1 -Raw)" "Invoke-Expression (Get-Content f.ps1 -Raw)"; do
  rc=$(pwsh_rc "\$R = '$NT/privclone'; $f; git -C \$R commit -m 'zorbalina'")
  [ "$rc" = 2 ] && ok "PowerShell \$R = '<private>'; ${f%%\'*}.. with a name blocks" || bad "PowerShell re-set ${f%%\'*}.. (rc=$rc, want 2)"
done
rc=$(pwsh_rc "\$R = '$NT/privclone'; foreach (\$R in @('$NT/pubclone')) { git -C \$R commit -m 'zorbalina' }")
[ "$rc" = 2 ] && ok "PowerShell foreach (\$R in ..) with a name blocks" || bad "PowerShell foreach (rc=$rc, want 2)"
rc=$(pwsh_rc "\$R = '$NT/privclone'; git -C \$R add .; git -C \$R commit -m 'zorbalina'")
[ "$rc" = 0 ] && ok "PowerShell \$R = '<private>', only read after it, passes (control)" || bad "PowerShell control (rc=$rc, want 0)"
expect "cd <public clone>; a gh post without -R blocks"     block "$T/privclone" "cd $NT/pubclone; gh pr comment 1 --body 'zorbalina'"
# delta review of #1043 at 19e13e53: the class, not its members - a name that appears in the command as anything but
# $NAME/${NAME} keeps no env value (unset R in a public cwd: git -C "" stays in the cwd)
R="$NT/privclone" expect "env R private, unset R, then git -C \"\$R\" in a public cwd blocks" block "$T/pubclone" 'unset R; git -C "$R" commit -m "zorbalina asked"'
R="$NT/privclone" expect "env R private, only \${R} in the command, passes (control)" allow "$T" 'git -C "${R}" commit -m "zorbalina asked"'
# Windows review of #1043: the measured case `R=~/<private clone>; git -C $R commit` (the shell expands the tilde of an
# assignment), and `$PWD` is the tool's folder, never the hook's (the hook's PWD a private clone, the cwd public).
HOME="$NT" USERPROFILE="$NT" expect "R=~/<private clone>; git -C \$R commit with a name passes" allow "$T" 'R=~/privclone; git -C $R commit -m "zorbalina asked"'
HOME="$NT" USERPROFILE="$NT" expect "R=~/<public clone>; git -C \$R commit with a name blocks (control)" block "$T" 'R=~/pubclone; git -C $R commit -m "zorbalina asked"'
PWD="$NT/privclone" expect "git -C \"\$PWD\" in a public cwd, the hook's PWD private, blocks" block "$T/pubclone" 'git -C "$PWD" commit -m "zorbalina asked"'
PWD="$NT/pubclone" expect "git -C \"\$PWD\" in a private cwd passes (control)" allow "$T/privclone" 'git -C "$PWD" commit -m "zorbalina asked"'
pswhy=$(json=$(CMD="\$R = '$NT/privclone'; git -C \$R commit -m 'zorbalina'" CWD="$NT" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))'); printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; echo $?)
[ "$pswhy" = 0 ] && ok "PowerShell \$R = '<private>' then git -C \$R passes" || bad "PowerShell \$R = '<private>' then git -C \$R passes (rc=$pswhy)"
why=$(reason "$T" 'git -C "$NO_SUCH_VAR_HERE" commit -m "zorbalina"')
case "$why" in *"unknown because: the folder of the git commit is a shell variable"*) ok "an unset folder variable: the refusal names why the target is unknown" ;;
  *) bad "an unset folder variable: no reason named ($why)" ;; esac
why=$(reason "$T" 'gh pr comment 1 -R o/gone --body "zorbalina"')
case "$why" in *"GitHub gave no visibility for o/gone"*) ok "an unreadable visibility: the refusal names why" ;; *) bad "unreadable visibility: no reason ($why)" ;; esac
why=$(reason "$T" 'gh pr comment 1 -R "$X" --body "zorbalina"')
case "$why" in *"the -R repo is a shell variable"*) ok "-R from a variable: the refusal names why" ;; *) bad "-R from a variable: no reason ($why)" ;; esac
# A script the shell reader cannot read whole is read line by line, not judged by the cwd: a named commit into a public
# clone from a private folder passed before.
printf '%s\n' '#!/usr/bin/env bash' 'while read -r l; do echo "$l"; done <<< "$x"' 'git -C ../namedclone commit -q -m "chore: update"' > "$T/namedpriv/scripts/hs.sh"
printf '%s\n' '#!/usr/bin/env bash' 'while read -r l; do echo "$l"; done <<< "$x"' 'if git commit -q -m "chore: update"; then git push -q; fi' > "$T/namedpriv/scripts/hs-priv.sh"
expect "a public commit in a script with a here-string blocks"                     block "$T/namedpriv" "bash scripts/hs.sh"
expect "a private commit in a script with a here-string passes (control)"          allow "$T/namedpriv" "bash scripts/hs-priv.sh"
# An unreadable line is searched for a publishing word linearly (CodeQL on #679: the first pattern backtracked
# exponentially on '-! ' repeats - measured 8.3 s at 40 repeats). Same input, under a time bound.
# (a commit makes it a write; the here-string makes the whole text unreadable; the open quote makes the last line so)
LONG="$(printf 'git commit -q -m x\ncat <<< y\ngit %s commitx "' "$(printf -- '-! %.0s' $(seq 1 40))")"
t0=$SECONDS; rc=$(run "$GATE" "$T/namedpriv" "$LONG"); dt=$((SECONDS - t0))
[ "$dt" -le 3 ] && ok "an unreadable line with 40 '-! ' repeats is read in ${dt}s (rc=$rc)" || bad "the long line took ${dt}s"
# Review of #679 (2026-11-26, Windows): ONE list of publishing git calls for isWrite and the target. commit-tree had
# turned unsafe on this branch, notes was dead for the guard, merge, `-c x=y`, `--git-dir` and `-C a\ b` were no write.
expect "commit-tree into a public clone blocks"                  block "$T/namedpriv" 'git -C ../namedclone commit-tree HEAD^{tree} -m "zorbalina"'
expect "notes add into a public clone blocks"                    block "$T/namedpriv" 'git -C ../pubclone notes add -m "zorbalina asked"'
expect "merge -m into a public clone blocks"                     block "$T/namedpriv" 'git -C ../pubclone merge --no-ff -m "zorbalina" x'
expect "git -c x=y -C <public> commit blocks"                    block "$T/namedpriv" 'git -c user.name=x -C ../pubclone commit -m "zorbalina"'
expect "git --git-dir=<public>/.git commit blocks"               block "$T/namedpriv" 'git --git-dir=../pubclone/.git commit -m "zorbalina"'
mkdir -p "$T/pub space"; git init -q "$T/pub space"; git -C "$T/pub space" remote add origin https://github.com/o/pub.git
expect "git -C with a backslash-escaped space blocks"            block "$T/namedpriv" 'git -C ../pub\ space commit -m "zorbalina"'
expect "notes add into a private clone passes (control)"         allow "$T" "git -C $NT/privclone notes add -m \"zorbalina asked\""
# probe 17: a push sends commits made before; a private commit's text is judged against the private folder only
expect "a private commit, then a public push, passes"            allow "$T" "git -C $NT/privclone commit -m \"zorbalina\"; git -C $NT/pubclone push"
expect "a public commit, then a private push, blocks (control)"  block "$T" "git -C $NT/pubclone commit -m \"zorbalina\"; git -C $NT/privclone push"
# PowerShell: the target reader gets the shell (Set-Location '<dir>' was not read, the cwd was judged)
got=$(node -e 'const g=require(process.argv[1]); process.stdout.write(g.targetRepos(process.argv[2], process.argv[3], true).join(","))' \
  "$(native "$GATE")" "Set-Location '$(native "$T/pub space")'; git commit -m 'x'" "$(native "$T/privclone")")
[ "$got" = "o/pub" ] && ok "PowerShell Set-Location before a commit names its repo" || bad "PowerShell Set-Location: got '$got'"
# Windows re-review of #679 (2026-11-28): the author check only for calls that create an object - a merge without a
# commit, a notes read and a tag read/delete in a public clone with a named author wrote no author and were held
expect "merge --ff-only in a named-author public clone passes"   allow "$T" "git -C $NT/namedclone merge --ff-only origin/main"
expect "merge --abort in a named-author public clone passes"     allow "$T" "git -C $NT/namedclone merge --abort"
expect "notes list in a named-author public clone passes"        allow "$T" "git -C $NT/namedclone notes list"
expect "notes --ref=x show in a named-author public clone passes" allow "$T" "git -C $NT/namedclone notes --ref=x show HEAD"
expect "tag -l in a named-author public clone passes"            allow "$T/namedclone" 'git tag -l "v*"'
expect "tag -d / --verify in a named-author public clone pass"   allow "$T" "git -C $NT/namedclone tag -d v1; git -C $NT/namedclone tag --verify v2"
expect "a bare git tag (a list) in a named-author clone passes"  allow "$T/namedclone" 'git tag'
expect "merge --no-ff (a merge commit) still blocks the author"  block "$T" "git -C $NT/namedclone merge --no-ff x"
expect "merge --continue (a merge commit) still blocks"          block "$T" "git -C $NT/namedclone merge --continue"
expect "notes add still blocks the author"                       block "$T" "git -C $NT/namedclone notes add -m \"clean\""
expect "tag -a still blocks the author"                          block "$T/namedclone" 'git tag -a v1 -m "clean"'
# the unreadable-line search has a cap: 20000 publishing words in one unreadable line stay fast (8.5 s before)
WORDS="$(printf 'open push tag notes commit %.0s' $(seq 1 4000))"
LONG2="$(printf 'cat <<< y\ngit log --grep "%s' "$WORDS")"
t0=$SECONDS; rc=$(run "$GATE" "$T/namedpriv" "$LONG2"); dt=$((SECONDS - t0))
[ "$dt" -le 3 ] && ok "an unreadable line with 20000 publishing words is read in ${dt}s (rc=$rc)" || bad "the 20000-word line took ${dt}s"

# Every gh subcommand that publishes, from the one list in published-text.cjs (weak-checks run 2026-11-29, finding 15:
# each of these passed with a watch-listed name).
printf 'Notes from zorbalina.\n' > "$T/gist-named.md"
expect "gh gist create --public with a named file blocks"   block "$T/privclone" "gh gist create --public $NT/gist-named.md"
expect "gh gist create with a named description blocks"     block "$T/privclone" "gh gist create -d \"for zorbalina\" $NT/clean.md"
expect "gh repo edit --description with a name blocks"      block "$T" 'gh repo edit o/pub --description "kept by zorbalina"'
expect "gh label create named, to a public repo, blocks"    block "$T" 'gh label create -R o/pub zorbalina --color ff0000'
expect "gh repo create with a named description blocks"     block "$T" 'gh repo create o/new --public --description "zorbalina tools"'
expect "gh gist create with a clean file passes (control)"  allow "$T/privclone" "gh gist create --public $NT/clean.md"
expect "gh repo edit of a private repo passes (control)"    allow "$T" 'gh repo edit o/priv --description "kept by zorbalina"'
expect "gh label create, clean, passes (control)"           allow "$T" 'gh label create -R o/pub triage --color ff0000'
expect "gh pr create -d (draft) keeps reading the title"    block "$T" 'gh pr create -R o/pub -d --title "for zorbalina" --body x'
# Names with a non-ASCII last letter, composed (NFC) and decomposed (NFD) (finding 16).
NFC="$(printf 'thanks jozb\303\251.')"; NFD="$(printf 'thanks jozbe\314\201.')"
expect "a non-ASCII name (NFC) blocks"                      block "$T" "gh pr comment 1 -R o/pub --body \"$NFC\""
expect "a non-ASCII name (NFD) blocks"                      block "$T" "gh pr comment 1 -R o/pub --body \"$NFD\""
expect "a longer word around it is no hit (control)"        allow "$T" "gh pr comment 1 -R o/pub --body \"$(printf 'jozb\303\251x')\""

# Review of #1051 (non-blocking): an `accounts` entry equal to a watched name would mask that name in every text -
# ignored in all readers (the list says which login is public, never which name is free).
cp "$B/.claude/rules/leak-names.json" "$T/leak-names.saved"
printf '{"names": ["zorbalina"], "instances": ["zorba-rig"], "accounts": ["Zorbalina-lights", "ZORBALINA"]}\n' > "$B/.claude/rules/leak-names.json"
expect "an account equal to a watched name masks nothing"   block "$T" 'gh pr comment 1 -R o/pub --body "thanks zorbalina"'
expect "  ... the real login is still masked (control)"     allow "$T" 'gh pr comment 1 -R o/pub --body "thanks @Zorbalina-lights"'
cp "$T/leak-names.saved" "$B/.claude/rules/leak-names.json"
# Target forms the reader missed (macOS deep review of #1043, 2026-12-14; each passed at the base with a name):
# repo by env, quoted or attached -R, a PR URL, a variable in repos/, a slug inside the body in a public clone,
# text from stdin, gh by path, quoted or as gh.exe.
expect "GH_REPO=<public> prefix blocks"                     block "$T/privclone" 'GH_REPO=o/pub gh pr comment 1 --body "zorbalina"'
expect "export GH_REPO=<public> before gh blocks"           block "$T/privclone" 'export GH_REPO=o/pub; gh pr comment 1 --body "zorbalina"'
expect "-R single-quoted public blocks"                     block "$T/privclone" "gh pr comment 1 -R 'o/pub' --body \"zorbalina\""
expect "-R attached (-Ro/pub) blocks"                       block "$T/privclone" 'gh pr comment 1 -Ro/pub --body "zorbalina"'
expect "a public PR URL as the argument blocks"             block "$T/privclone" 'gh pr comment https://github.com/o/pub/pull/3 --body "zorbalina"'
expect "repos/\$R in gh api is unknown, blocks"             block "$T/privclone" 'gh api repos/$R/issues/1/comments -f body="zorbalina"'
expect "a private slug in the body, posted from a public clone, blocks" block "$T/pubclone" 'gh pr comment 1 --body "zorbalina, see repos/o/priv/pulls"'
expect "a private PR URL in the body, from a public clone, blocks" block "$T/pubclone" 'gh pr comment 1 --body "zorbalina, see https://github.com/o/priv/pull/1"'
expect "--body-file - (stdin) to a public repo blocks"      block "$T" 'printf x | gh pr comment 1 -R o/pub --body-file -'
expect "gh by full path blocks"                             block "$T" '/opt/homebrew/bin/gh pr comment 1 -R o/pub --body "zorbalina"'
expect "gh quoted as the command word blocks"               block "$T" '"gh" pr comment 1 -R o/pub --body "zorbalina"'
# Delta review of #1048 at 8cef1d5e (Windows instance): each passed with a name into a public repo, held at train/next.
expect "gh api -X POST before the endpoint blocks"          block "$T/privclone" 'gh api -X POST repos/o/pub/issues/1/comments -f body="zorbalina"'
expect "gh api --method POST before the endpoint blocks"    block "$T/privclone" 'gh api --method POST repos/o/pub/issues/1/comments -f body="zorbalina"'
expect "gh api -XPOST before the endpoint blocks"           block "$T/privclone" 'gh api -XPOST repos/o/pub/issues/1/comments -f body="zorbalina"'
expect "gh api --method=POST before the endpoint blocks"    block "$T/privclone" 'gh api --method=POST repos/o/pub/issues/1/comments -f body="zorbalina"'
expect "gh api -H <hdr> before the endpoint blocks"         block "$T/privclone" 'gh api -H "Accept: application/json" repos/o/pub/issues/1/comments -f body="zorbalina"'
expect "gh pr create -d before -R <public> blocks"          block "$T/privclone" 'gh pr create -d -R o/pub -t x -b "zorbalina"'
expect "gh pr create -f before -R <public> blocks"          block "$T/privclone" 'gh pr create -f -R o/pub -b "zorbalina"'
expect "gh pr merge -m before -R <public> blocks"           block "$T/privclone" 'gh pr merge 3 -m -R o/pub --subject "zorbalina"'
expect "gh pr merge -d before a public PR URL blocks"       block "$T/privclone" 'gh pr merge -d https://github.com/o/pub/pull/3 --subject "zorbalina"'
expect "-R=o/pub blocks"                                    block "$T/privclone" 'gh pr comment 1 -R=o/pub --body "zorbalina"'
expect "-R github.com/o/pub ([HOST/]OWNER/REPO) blocks"     block "$T/privclone" 'gh pr comment 1 -R github.com/o/pub --body "zorbalina"'
expect "-Rgithub.com/o/pub blocks"                          block "$T/privclone" 'gh pr comment 1 -Rgithub.com/o/pub --body "zorbalina"'
expect "GH_REPO=github.com/o/pub blocks"                    block "$T/privclone" 'GH_REPO=github.com/o/pub gh pr comment 1 --body "zorbalina"'
expect "-R with an unreadable value is unknown, blocks"     block "$T/privclone" 'gh pr comment 1 -R o/pub/x/y --body "zorbalina"'
expect "-R github.com/o/priv passes (control)"              allow "$T/pubclone" 'gh pr comment 1 -R github.com/o/priv --body "zorbalina"'
expect "gh api -X POST to a private endpoint passes (control)" allow "$T/pubclone" 'gh api -X POST repos/o/priv/issues/1/comments -f body="zorbalina"'
expect "GH.exe (any case) blocks"                           block "$T/privclone" 'GH.exe pr comment 1 -R o/pub --body "zorbalina"'
expect "the quoted default Windows install path blocks"     block "$T/privclone" '"C:/Program Files/GitHub CLI/gh.exe" pr comment 1 -R o/pub --body "zorbalina"'
expect "gh.exe blocks"                                      block "$T" 'gh.exe pr comment 1 -R o/pub --body "zorbalina"'
expect "GH_REPO=<private> prefix passes (control)"          allow "$T/pubclone" 'GH_REPO=o/priv gh pr comment 1 --body "zorbalina"'
expect "a private PR URL passes (control)"                  allow "$T/pubclone" 'gh pr comment https://github.com/o/priv/pull/3 --body "zorbalina"'
expect "--body-file - to a private repo passes (control)"   allow "$T" 'printf x | gh pr comment 1 -R o/priv --body-file -'

# Second review of #1048 (2026-12-17): the target was read from the outer words only, `gh api` from a relative endpoint
# only, and a gh call without a repo replaced the folder of a git commit beside it. Run from the PRIVATE clone: from a
# folder without a repo the target is unknown, every case blocks and the gap stays invisible.
BT='`'
for repo in pub priv; do
  if [ "$repo" = pub ]; then want=block; at="$T/privclone"; else want=allow; at="$T/pubclone"; fi
  expect "url=\$(gh pr create -R o/$repo): $want"           $want "$at" "url=\$(gh pr create -R o/$repo --title fix --body \"zorbalina\")"
  expect "url=\"\$(gh pr create -R o/$repo)\": $want"       $want "$at" "url=\"\$(gh pr create -R o/$repo --title fix --body \"zorbalina\")\"; echo \"\$url\""
  expect "bash -c 'gh -R o/$repo': $want"                   $want "$at" "bash -c 'gh pr comment 1 -R o/$repo --body \"zorbalina\"'"
  expect "eval \"gh -R o/$repo\": $want"                    $want "$at" "eval \"gh pr comment 1 -R o/$repo --body 'zorbalina'\""
  expect "backticks around gh -R o/$repo: $want"            $want "$at" "u=${BT}gh pr comment 1 -R o/$repo --body 'zorbalina'${BT}"
  expect "echo \"\$(gh api repos/o/$repo)\": $want"         $want "$at" "echo \"\$(gh api repos/o/$repo/issues/1/comments -f body='zorbalina')\""
  printf 'url=$(gh pr create -R o/%s --title fix --body "zorbalina")\necho "$url"\n' "$repo" > "$T/inner-$repo.sh"
  expect "a script with url=\$(gh -R o/$repo): $want"       $want "$at" "bash $NT/inner-$repo.sh"
  expect "gh api with the full URL of o/$repo: $want"       $want "$at" "gh api https://api.github.com/repos/o/$repo/issues/1/comments -f body=\"zorbalina\""
  expect "gh api -X POST, full URL of o/$repo: $want"       $want "$at" "gh api -X POST https://api.github.com/repos/o/$repo/issues/1/comments -f body=\"zorbalina\""
  expect "cd, named commit, push, gh pr create ($repo): $want" $want "$at" "cd $NT/${repo}clone && git commit -m \"zorbalina\" && git push && gh pr create --title fix --body clean"
  expect "cd, named commit, url=\$(gh pr create) ($repo): $want" $want "$at" "cd $NT/${repo}clone && git commit -m \"zorbalina\" && url=\$(gh pr create --title fix --body clean)"
  expect "named git -C commit, then gh pr list ($repo): $want" $want "$at" "git -C $NT/${repo}clone commit -m \"zorbalina\"; gh pr list"
  expect "gh auth status, then a named commit ($repo): $want" $want "$at" "gh auth status && git -C $NT/${repo}clone commit -m \"zorbalina\""
done
expect "cd, a commit with a named AUTHOR, gh pr create blocks" block "$T/privclone" "cd $NT/namedclone && git commit -m clean && git push && gh pr create --title fix --body clean"
expect "a private commit, then gh pr list, outside a repo passes" allow "$T" "git -C $NT/privclone commit -m \"zorbalina\"; gh pr list"
expect "gh api repos/{owner}/{repo} in a private clone passes"  allow "$T/privclone" 'gh api repos/{owner}/{repo}/issues/1/comments -f body="zorbalina"'
expect "gh api repos/{owner}/{repo} in a public clone blocks"   block "$T/pubclone" 'gh api repos/{owner}/{repo}/issues/1/comments -f body="zorbalina"'
expect "a named post in a public clone beside a private commit blocks" block "$T/pubclone" "git -C $NT/privclone commit -m clean; gh pr comment 1 --body \"zorbalina\""
expect "  ... also after a cd inside a subshell"                block "$T/pubclone" "(cd $NT/privclone && git commit -m clean); gh pr comment 1 --body \"zorbalina\""
expect "  ... also beside a private gh repo edit"               block "$T/pubclone" 'gh repo edit o/priv --description clean; gh pr comment 1 --body "zorbalina"'
json=$(CWD="$(native "$T/privclone")" node -e 'process.stdout.write(JSON.stringify({tool_name: "PowerShell", cwd: process.env.CWD, tool_input: {command: "$u = $(gh pr comment 1 -R o/pub --body \"zorbalina\")"}}))')
printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/brain" node "$GATE" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "PowerShell \$u = \$(gh -R o/pub) blocks" || bad "PowerShell \$u = \$(gh -R o/pub) (rc=$rc, want block)"
# a listed login is masked in the author with its noreply address only; a private address that starts with it is none
git -C "$T/acctclone" config user.name "Zorbalina-lights"; git -C "$T/acctclone" config user.email "zorbalina-lights@example.org"
expect "a listed account with a private address blocks"         block "$T/acctclone" 'git commit -m "clean message"'

# Builder's second review of this fix (2026-12-17): a repo named by a call inside the command took the place of the
# commit's folder, and a `cd` that did not run in this shell (subshell, function, block, background) moved the post.
expect "x=\$(gh pr view -R <private>); a named public commit blocks" block "$T/pubclone" 'x=$(gh pr view 3 -R o/priv --json title); git commit -m "zorbalina"'
expect "cd <public>, named commit, echo \$(gh -R <private>) blocks" block "$T/privclone" "cd $NT/pubclone && git commit -m \"zorbalina\" && echo \"\$(gh pr list -R o/priv)\""
expect "named public commit; bash -c 'gh post -R <private>' blocks" block "$T/privclone" "git -C $NT/pubclone commit -m \"zorbalina\"; bash -c \"gh pr comment 1 -R o/priv --body done\""
expect "x=\$(gh pr view -R <public>); a named private commit passes" allow "$T/privclone" 'x=$(gh pr view 3 -R o/pub --json title); git commit -m "zorbalina"'
expect "n=\$(gh api <public>); a named private post passes"      allow "$T/privclone" 'n=$(gh api repos/o/pub/pulls --jq length); gh pr comment 1 --body "zorbalina"'
expect "a cd later in a subshell does not move the post: blocks"  block "$T/pubclone" "(set -e; cd $NT/privclone; git status); gh pr comment 1 --body \"zorbalina\""
expect "a cd in an uncalled function: blocks"                     block "$T/pubclone" "f() {
cd $NT/privclone
}
gh pr comment 1 --body \"zorbalina\""
expect "a cd in a then block: blocks"                             block "$T/pubclone" "if [ -d x ]; then
cd $NT/privclone
fi
gh pr comment 1 --body \"zorbalina\""
expect "a cd in the background: blocks"                           block "$T/pubclone" "cd $NT/privclone & gh pr comment 1 --body \"zorbalina\""
expect "cd <private> && a named post passes (control)"            allow "$T/pubclone" "cd $NT/privclone && gh pr comment 1 --body \"zorbalina\""
expect "a cd into a folder made by the command passes in private" allow "$T/privclone" 'mkdir -p sub2 && cd sub2 && gh pr comment 1 --body "zorbalina"'

# Builder's deep review of #1043 (2026-12-17): a text behind a line continuation, a substitution or a quote idiom fell out
# of the post it belongs to; a variable only the hook has named the wrong folder.
expect "gh api, field on a continuation line: blocks"             block "$T/privclone" 'gh api repos/o/pub/issues/1/comments \
  -f body="hi zorbalina"'
expect "gh api, method and field on continuation lines: blocks"   block "$T/privclone" 'gh api \
  --method POST repos/o/pub/issues/1/comments \
  -f body="hi zorbalina"'
expect "gh api on continuation lines to a private repo passes"    allow "$T/pubclone" 'gh api repos/o/priv/issues/1/comments \
  -f body="hi zorbalina"'
expect "two posts, the first text on a continuation line: blocks" block "$T/privclone" 'gh pr comment 1 -R o/pub \
 --body "hi zorbalina"
gh pr comment 2 -R o/pub --body "ok"'
expect "two posts, the first text in a substitution: blocks"      block "$T/privclone" "gh pr comment 1 -R o/pub --body \$(cat $NT/named.md); gh pr comment 2 -R o/priv --body ok"
expect "two posts sharing a folder variable, clean files: passes" allow "$T/privclone" "D=$NT; gh issue comment 1 -R o/pub --body-file \$D/clean.md; gh issue comment 2 -R o/pub --body-file \$D/clean.md"
# The hook's own folder is a PRIVATE clone with the watch list: read as the shell's folder it would let the text pass
# (review of #1043: with a folder that is no git repo the old reader was green here too).
git clone -q "$T/privclone" "$T/privbrain" 2>/dev/null; git -C "$T/privbrain" remote set-url origin git@github.com:o/priv.git
mkdir -p "$T/privbrain/.claude/rules"; cp "$B/.claude/rules/leak-names.json" "$T/privbrain/.claude/rules/"
for v in 'git -C "$CLAUDE_PROJECT_DIR" commit -m "zorbalina"' 'cd "$CLAUDE_PROJECT_DIR" && git commit -m "zorbalina"' 'cd "${CLAUDE_PROJECT_DIR}" && gh pr comment 1 --body "zorbalina"'; do
  json=$(CWD="$(native "$T/pubclone")" CMD="$v" node -e 'process.stdout.write(JSON.stringify({tool_name: "Bash", cwd: process.env.CWD, tool_input: {command: process.env.CMD}}))')
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$NT/privbrain" node "$GATE" >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && ok "a folder only the hook knows, public cwd: blocks ($v)" || bad "$v (rc=$rc, want block)"
done

fixture_end
