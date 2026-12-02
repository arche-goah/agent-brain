#!/usr/bin/env bash
# covers: inbox
# Fixture for helpers/inbox.cjs: every watched event becomes an item that is read in full, triaged, then done; the
# Stop check holds the turn while an item is unread or untriaged (operator order 2026-12-02, 23 reviews unread).
# Usage: bash scripts/test-inbox.sh   (exit 0 = all fixtures pass)
set -u
IB="$(cd "$(dirname "$0")/.." && pwd)/helpers/inbox.cjs"
pass=0; total=0; fail=0
ok()  { echo "  OK   $1"; pass=$((pass + 1)); total=$((total + 1)); }
bad() { echo "  FAIL $1"; total=$((total + 1)); fail=1; }
[ -f "$IB" ] || { echo "FAIL helpers/inbox.cjs missing"; echo "RESULT 0/1"; exit 1; }
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/root/.claude-state/collab-watch" "$T/sm/core" "$T/bin"
LOG="$T/root/.claude-state/collab-watch/events.log"
printf '%s\n' '---' 'name: x' '---' 'A request from the other instance: please review #9.' > "$T/sm/core/request-x.md"
# fake gh: a comment of another instance, a comment carrying this instance's key, a PR view
cat > "$T/bin/gh-stub.js" <<'STUB'
const a = process.argv.slice(2).join(' ');
if (/issues\/comments\/111/.test(a)) console.log(JSON.stringify({ user: { login: 'peer' }, created_at: 'x', html_url: 'u', body: 'Review. **Finding (builder: the author) - x misses y**' }));
else if (/issues\/comments\/222/.test(a)) console.log(JSON.stringify({ user: { login: 'me' }, created_at: 'x', html_url: 'u', body: '<!-- instance-key: ' + process.env.KEYX + ' -->\nAnswer to the review.' }));
else if (/pr view 5/.test(a)) console.log(JSON.stringify({ number: 5, title: 'fix(x): y', body: 'the body' }));
else if (/issues\/comments\/666/.test(a)) console.log(JSON.stringify({ user: { login: 'peer' }, created_at: 'x', html_url: 'u', body: '**Finding (builder: the author, non-blocking) - a nit**' }));
else if (/pulls\/5\/reviews\/777/.test(a)) console.log(JSON.stringify({ user: { login: 'peer' }, submitted_at: 'x', state: 'CHANGES_REQUESTED', html_url: 'u', body: '' }));
else if (/pulls\/comments\/555/.test(a)) console.log(JSON.stringify({ user: { login: 'peer' }, created_at: 'x', html_url: 'u', path: 'helpers/x.cjs', line: 12, body: 'inline: this regex misses CRLF' }));
else { console.error('gh stub: no such object'); process.exit(1); }
STUB
printf '#!/bin/sh\nexec node "%s" "$@"\n' "$T/bin/gh-stub.js" > "$T/bin/gh"; chmod +x "$T/bin/gh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }   # OS-3
printf '@node "%s" %%*\n' "$(native "$T/bin/gh-stub.js")" > "$T/bin/gh.cmd"
GHBIN="$T/bin/gh"; command -v cygpath >/dev/null 2>&1 && GHBIN="$T/bin/gh.cmd"
export CLAUDE_PROJECT_DIR="$(native "$T/root")" INBOX_SM_REPO="$(native "$T/sm")" INBOX_GH="$(native "$GHBIN")" SHARED_MEMORY_SELF="test-mac"
export KEYX="$(node -e "process.stdout.write(require('crypto').createHash('sha256').update('instance-key:test-mac').digest('hex').slice(0,10))")"
ib() { node "$IB" "$@" 2>&1; }

out=$(ib --stop); [ -z "$out" ] && ok "no watch log: the Stop check is silent" || bad "no log: $out"
printf '%s\n' 'NOTE: collaboration watch armed' \
  'COMMENT o/core https://github.com/o/core/pull/5#issuecomment-111 [peer] 2026-12-02T17:34:00Z :: Review ...' \
  'COMMENT o/core https://github.com/o/core/pull/5#issuecomment-222 [me] 2026-12-02T17:35:00Z :: <!-- instance-key' \
  'PR o/core #5: fix(x): y (me)' \
  '  - 2026-12-02 [core] peer: AN me (status: open): review please ¶ core/request-x.md' \
  'OVERLAP: a and b both write x' > "$LOG"
out=$(ib --stop)
case "$out" in *'"decision":"block"'*"4 collaboration item(s)"*"4 unread"*) ok "four items from the log (NOTE and OVERLAP are no items), the Stop check holds";; *) bad "stop with unread: $out";; esac
out=$(ib triage c:111 P1 "fix the finding in a follow-up commit"); case "$out" in *"not read yet"*) ok "triage before the full read is refused";; *) bad "triage unread: $out";; esac
out=$(ib read --all)
case "$out" in *"x misses y"*"Answer to the review"*"fix(x): y"*"please review #9"*) ok "read --all prints every item in full (comment, own comment, PR, shared-memory file)";; *) bad "read all: $out";; esac
out=$(ib list)
case "$out" in *"c:222"*) bad "the own comment (instance key) is still listed: $out";; *"UNTRIAGED  c:111"*) ok "an own comment is done on read; the others wait for triage";; *) bad "list after read: $out";; esac
out=$(ib --stop); case "$out" in *"3 collaboration item(s)"*"0 unread, 3 read but not triaged"*) ok "read but untriaged still holds";; *) bad "stop untriaged: $out";; esac
out=$(ib triage c:111 P5 "fix the finding now"); case "$out" in *"P1, P2, P3 or none"*) ok "an unknown priority is refused";; *) bad "prio P5: $out";; esac
out=$(ib triage c:111 P1 "fix"); case "$out" in *"three words"*) ok "an action of one word is refused";; *) bad "short action: $out";; esac
out=$(ib list); case "$out" in *"c:111 (reads as P1)"*"pr:o/core#5 (reads as P3)"*) ok "the list shows the suggested priority from the full text (a blocking finding = P1, a PR = P3)";; *) bad "suggestion: $out";; esac
out=$(ib triage c:111 P3 "look at it some day"); case "$out" in *"reads as P1"*"--lower"*) ok "lowering a blocking finding below its suggestion is refused without a reason";; *) bad "silent lowering: $out";; esac
out=$(ib triage c:111 P3 "look at it some day" --lower "the finding is about a deleted file"); [ -z "$out" ] && ok "control: lowering with a stated reason passes" || bad "lower with reason: $out"
ib triage c:111 P1 "fix the finding in a follow-up commit" >/dev/null
ib triage pr:o/core#5 none "own PR, its review comes as a comment" >/dev/null
ib triage sm:core/request-x.md P2 "review PR 9 at its head" >/dev/null
out=$(ib --stop); [ -z "$out" ] && ok "every item triaged: the Stop check passes" || bad "stop after triage: $out"
out=$(ib list); case "$out" in "P1  c:111"*"P2  sm:core/request-x.md"*) ok "list is the worklist, by priority";; *) bad "list order: $out";; esac
out=$(ib done c:111 "fixed"); case "$out" in *"three words"*) ok "done without saying how is refused";; *) bad "done short: $out";; esac
ib done c:111 "fixed in abc1234 with a new case" >/dev/null
out=$(ib list); case "$out" in *"c:111"*) bad "a done item is still listed: $out";; *) ok "a done item leaves the list";; esac
echo 'COMMENT o/core https://github.com/o/core/pull/5#issuecomment-333 [peer] 2026-12-02T18:00:00Z :: re-review' >> "$LOG"
out=$(ib --stop); case "$out" in *"1 collaboration item(s)"*"c:333"*) ok "a new event after the cursor is taken in and holds";; *) bad "new event: $out";; esac
out=$(ib read c:333); case "$out" in *"NOT READ"*) ok "an item gh cannot read is said NOT READ and stays unread";; *) bad "unreadable: $out";; esac
out=$(ib --stop); case "$out" in *"1 unread"*) ok "... and still holds";; *) bad "unreadable still: $out";; esac
printf 'COMMENT o/core https://github.com/o/core/pull/6#issuecomment-444 [peer] 2026-12-02T18:01:00Z :: half' >> "$LOG"
out=$(ib status); case "$out" in *'"unread":1'*) ok "a half-written last line waits for its newline";; *) bad "half line: $out";; esac

printf '\nCOMMENT o/core https://github.com/o/core/pull/5#discussion_r555 [peer] 2026-12-02T18:02:00Z :: inline\n' >> "$LOG"
out=$(ib read rc:555); case "$out" in *"helpers/x.cjs:12"*"misses CRLF"*) ok "an inline review comment is an item, read in full with its file and line (design review 2026-12-03)";; *) bad "inline review comment: $out";; esac
printf 'COMMENT o/core https://github.com/o/core/pull/5#issuecomment-666 [peer] 2026-12-02T18:03:00Z :: nit\n' >> "$LOG"
ib read c:666 >/dev/null; out=$(ib list); case "$out" in *"c:666 (reads as P2)"*) ok "must NOT raise: a non-blocking finding reads as P2, not P1";; *) bad "non-blocking suggestion: $out";; esac
printf 'REVIEW o/core https://github.com/o/core/pull/5#pullrequestreview-777 [peer] 2026-12-02T18:04:00Z :: CHANGES_REQUESTED\n' >> "$LOG"
ib read rv:777 >/dev/null; out=$(ib list); case "$out" in *"rv:777 (reads as P1)"*) ok "a review object with changes requested and no comment is an item and reads as P1";; *) bad "review object: $out";; esac
mv "$T/root/.claude-state/inbox.json" "$T/inbox.saved"; mkdir "$T/root/.claude-state/inbox.json"
out=$(ib --stop); case "$out" in *'"decision":"block"'*"could not be read or saved"*) ok "an inbox that cannot be saved holds, never silent (W5)";; *) bad "unsavable inbox: $out";; esac
rmdir "$T/root/.claude-state/inbox.json"; mv "$T/inbox.saved" "$T/root/.claude-state/inbox.json"

echo "RESULT $pass/$total"
[ "$fail" -eq 0 ] && [ "$total" -gt 0 ]
