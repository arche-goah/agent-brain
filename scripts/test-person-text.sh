#!/usr/bin/env bash
# covers: person-text
#
# Fixture for helpers/person-text.cjs: the operator's text is copied from the private repo at every start, a hand edit is
# never overwritten, a missing source is loud, and a brain without the data file or with a recorded no hears nothing.
# Usage: bash scripts/test-person-text.sh   (exit 0 = pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/fixture-lib.sh"
need_subject H helpers/person-text.cjs
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
B="$T/brain"; P="$T/private/person"; O="$B/.claude/rules/person"; C="$B/.claude/rules/person-text.json"
mkdir -p "$B/.claude/rules" "$P"
run() { CLAUDE_PROJECT_DIR="$(native "$B")" node "$(native "$H")" "$@" 2>&1; }
conf() { printf '%s\n' "$1" > "$C"; }
says() { case "$2" in *"$3"*) ok "$1";; *) bad "$1: '$2'";; esac; }
silent() { [ -z "$2" ] && ok "$1" || bad "$1: '$2'"; }

printf '# A\n\n%sb.md\n\nwho\n' @ > "$P/a.md"; printf 'what\n' > "$P/b.md"
out=$(run --check); rc=$?; { [ -z "$out" ] && [ "$rc" = 0 ] && [ ! -e "$O" ]; } && ok "no data file: nothing said, nothing copied" || bad "no data file: rc=$rc '$out'"
conf '{"declined": "2026-12-23"}'
out=$(run --check); { [ -z "$out" ] && [ ! -e "$O" ]; } && ok "a recorded no: silent, nothing copied" || bad "declined: '$out'"
rm -f "$C"; silent "a project without the core is no brain: no offer" "$(run)"
mkdir -p "$B/core"; : > "$B/core/CONVENTIONS.md"
silent "--check makes no offer" "$(run --check)"
says "a brain without the data file gets the offer" "$(run)" "person-repo.md"; [ ! -e "$O" ] && ok "... and copies nothing" || bad "the offer copied something"
silent "... one time" "$(run)"
rm -rf "$B/.claude-state"; conf '{"declined": "2026-12-23"}'; silent "a recorded no gets no offer" "$(run)"
conf '{"source": '; out=$(run --check); rc=$?; says "a broken data file is said" "$out" "no readable JSON"; [ "$rc" = 1 ] && ok "--check is red on it" || bad "--check rc=$rc"
conf '{"clone": "x"}'; says "a data file without a source is said" "$(run)" 'names no "source"'

conf "{\"source\": \"$(native "$T")/gone\", \"clone\": \"git clone URL DIR\"}"
out=$(run); rc=$?; says "a missing repo names the clone command" "$out" "git clone URL DIR"; says "... and that nothing is loaded" "$out" "NOTHING"
[ "$rc" = 0 ] && ok "the hook itself never fails a start" || bad "hook rc=$rc"

conf "{\"source\": \"$(native "$P")/\"}"
says "a first copy says to read it now" "$(run)" "read now"
grep -q who "$O/a.md" && ! grep -q '@b.md' "$O/a.md" && ok "copied, without the import of its neighbour" || bad "copy a.md: $(cat "$O/a.md")"
head -1 "$O/b.md" | grep -aq 'GENERATED from .*/person/b.md' && ok "the first line names the original" || bad "first line: $(head -1 "$O/b.md")"
git init -q "$B"; [ -z "$(git -C "$B" status --porcelain | grep -a person/)" ] && ok "git does not see the copies" || bad "copies visible: $(git -C "$B" status --porcelain)"
silent "an unchanged text is silent" "$(run)"
mkdir "$P/folder.md"; silent "a folder named like a text is no text" "$(run)"; rmdir "$P/folder.md"
printf '%s~/secret/x.md\n\nwho\n' @ > "$P/a.md"; run >/dev/null; grep -q secret "$O/a.md" && bad "an import from elsewhere stays" || ok "an import from elsewhere is dropped too"
printf 'z1\n' > "$P/z.md"; printf 'a2\n' > "$P/a.md"; rm "$O/a.md"; mkdir "$O/a.md"; out=$(run)
says "a copy that cannot be replaced is said" "$out" "could not be replaced"; grep -q z1 "$O/z.md" && ok "... the others go on" || bad "the loop stopped"
[ -z "$(ls "$O" | grep -a 'tmp$')" ] && ok "... and no temp file stays" || bad "temp file left"
rmdir "$O/a.md"; rm "$P/z.md"; run >/dev/null
printf 'x\n' > "$O/.gitignore"; printf 'who\n' > "$P/a.md"; says "a .gitignore that lets the text through is said" "$(run)" "nothing copied"
grep -q a2 "$O/a.md" && ok "... and nothing is copied" || bad "copied into an open folder"; printf '*\n' > "$O/.gitignore"; run >/dev/null
printf 'new\n' > "$P/b.md"; out=$(run); says "a changed text is named" "$out" "b.md"
case "$out" in *a.md*) bad "an unchanged one is named too: $out";; *) ok "... and only that one";; esac
grep -q '^new' "$O/b.md" && ok "... and copied" || bad "not copied"
printf 'by hand\n' >> "$O/b.md"; printf 'newer\n' > "$P/b.md"
says "a hand edit is said" "$(run)" "edited by hand"; grep -q 'by hand' "$O/b.md" && ok "... and kept" || bad "hand edit lost"
rm "$O/b.md"; run >/dev/null; rm "$P/b.md"; printf 'not ours\n' > "$O/own.md"; run >/dev/null
[ ! -e "$O/b.md" ] && ok "a copy whose original is gone goes" || bad "orphan copy stays"
[ "$(cat "$O/own.md")" = "not ours" ] && ok "a file of somebody else stays" || bad "foreign file touched"
awk '{printf "%s\r\n",$0}' "$O/a.md" > "$T/crlf" && cp "$T/crlf" "$O/a.md"
case "$(run)" in *"edited by hand"*) bad "a copy with Windows line ends reads as edited";; *) ok "a copy with Windows line ends is no hand edit";; esac
# second read of #1226 (2026-12-23)
ln -s 'user@host.1' "$P/.#a.md" 2>/dev/null; printf 'a3\n' > "$P/a.md"; run >/dev/null
grep -q a3 "$O/a.md" && ok "a link that leads nowhere in the source stops no text" || bad "dangling link stopped the copy"; rm -f "$P/.#a.md"
printf 'who\n%s~/secret/x.md' @ > "$P/a.md"; run >/dev/null; grep -q secret "$O/a.md" && bad "an import as the last line stays" || ok "an import as the last line without a line end is dropped"
printf 'see %s~/secret/x.md for more, mail a%sb.c\n- %s../y.md\n  %s~/z.md\n```css\n%smedia\n```\n' @ @ @ @ @ > "$P/a.md"; run >/dev/null
[ "$(tail -n +2 "$O/a.md")" = "$(printf 'see `%s~/secret/x.md` for more, mail a%sb.c\n- `%s../y.md`\n```css\n%smedia\n```' @ @ @ @)" ] && ok "a path inside a line becomes code, a code block and an address stay" || bad "inline imports: $(cat "$O/a.md")"
printf 'low\n' > "$P/case.md"; run >/dev/null; mv "$P/case.md" "$P/tmp.x"; mv "$P/tmp.x" "$P/Case.md"; run >/dev/null
grep -q low "$O/Case.md" 2>/dev/null && ok "a text renamed only in its case keeps its copy" || bad "case rename lost the copy: $(ls "$O")"
printf 'mine\n' >> "$O/Case.md"; rm "$P/Case.md"; says "a hand edit whose original is gone is said" "$(run)" "original is gone"
grep -q mine "$O/Case.md" && ok "... and kept" || bad "hand edit without original lost"; rm "$O/Case.md"
git -C "$B" add -f .claude/rules/person/a.md; printf 'PRIVATE\n' > "$P/a.md"; rm "$O/a.md"
says "a file git tracks in the folder is said" "$(run)" "git rm --cached"; [ ! -e "$O/a.md" ] && ok "... and nothing is copied over it" || bad "copied into a tracked path"
git -C "$B" rm -q --cached .claude/rules/person/a.md; run >/dev/null; git -C "$B" add -A
{ grep -q PRIVATE "$O/a.md" && [ -z "$(git -C "$B" ls-files .claude/rules/person | grep -av gitignore)" ]; } && ok "... out of the index it is copied and git add takes nothing" || bad "after rm --cached: $(git -C "$B" ls-files .claude/rules/person)"
# made and removed by node: a junction needs no rights on Windows, where `ln -s` of Git Bash copies and the case tested nothing
link() { node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$(native "$1")" "$(native "$2")"; }
unlink_() { node -e 'require("fs").unlinkSync(process.argv[1])' "$(native "$1")"; }
printf 'LATER\n' > "$P/a.md"
for D in "$O" "$B/.claude/rules"; do
  mv "$D" "$T/real"; link "$T/real" "$D"
  case "$D" in "$O") want="is a link";; *) want="leads to another folder";; esac
  says "a link instead of ${D#"$B"/} is said" "$(run)" "$want"
  ! grep -rq LATER "$T/real" && ok "... and nothing is copied through it" || bad "copied through the link ${D#"$B"/}"
  unlink_ "$D"; mv "$T/real" "$D"
done
silent "... a folder again: only the changed text is said" "$(run | grep -av 'new or changed')"; grep -q LATER "$O/a.md" && ok "... and copied" || bad "not copied after the link was gone"
cp "$C" "$T/conf"; rm "$C"; rm -rf "$B/.claude-state"; : > "$B/.claude-state"; says "a mark that cannot be written still gets the offer" "$(run)" "at every start until"; rm "$B/.claude-state"; cp "$T/conf" "$C"
mv "$T/private" "$T/away"; says "the repo gone later: the old copies are named" "$(run)" "may be old"; [ -f "$O/a.md" ] && ok "... and stay" || bad "copies gone"
fixture_end
