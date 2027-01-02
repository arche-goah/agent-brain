#!/usr/bin/env bash
# covers: pr-form
#
# Fixture test for scripts/pr-form.cjs - the writer's output passes the readers of the gates it serves
# (content-review-gate `declared`/`floor`, instance-key-gate `keyFor`, change-level `check`), and it refuses
# what those gates would hold.
#
# Usage: bash scripts/test-pr-form.sh [pr-form.cjs]   (exit 0 = all fixtures pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/fixture-lib.sh"
if [ $# -ge 1 ]; then W="$1"; else need_subject W scripts/pr-form.cjs; fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# node reads every path below: the mixed form C:/... works for Git Bash and node alike (OS-3)
if command -v cygpath >/dev/null 2>&1; then T="$(cygpath -m "$T")"; ROOT="$(cygpath -m "$ROOT")"; fi
PY=python3; "$PY" -c "import sys" >/dev/null 2>&1 || PY=python
fail=0
export SHARED_MEMORY_SELF=fixture-instance
unset CLAUDE_PROJECT_DIR
G() { git -C "$T/repo" -c user.name=f -c user.email=f@f "$@" >/dev/null 2>&1; }

# --ran: the builder's own system line, for the committed head, read by the reader the merge gate uses
ran_cases() {
  local sha out rc
  sha="$(git -C "$T/repo" rev-parse HEAD)"
  R() { node "$W" body --text "$T/content.md" --out "$T/ran.md" --risk-why "a reason long enough" --repo "$T/repo" "$@" 2>"$T/err"; }
  rm -f "$T/ran.md"; R --ran "npm test: 12 of 12 passed" >/dev/null; rc=$?
  out="$(node -e 'const r=require(process.argv[1]);const b=require("fs").readFileSync(process.argv[2],"utf8");
const os={darwin:"macOS",win32:"Windows",linux:"Linux"}[process.platform];const other=os==="macOS"?"Windows":"macOS";
process.stdout.write([r.textOk(b,os,[process.argv[3].slice(0,7)],null),r.textOk(b,os,["9999999"],null),r.textOk(b,other,[process.argv[3].slice(0,7)],null)].join(" "));' "$ROOT/helpers/merge-request-gate.cjs" "$T/ran.md" "$sha")"
  [ "$rc" = 0 ] && [ "$out" = "true false false" ] && ok "ran: the line counts for this system at this head, for no other head or system" || bad "ran: rc $rc, read as $out"
  R --ran "short" >/dev/null; [ $? = 1 ] && grep -q 'ran needs' "$T/err" && ok "ran: refused without what ran" || bad "ran: a short text passed"
  local w; for w in "34 suites, 33 green" "40 cases: 38 passed" "hangs after case 3, rc=0" "not run here, no desk at hand" "npm test: 3 of 40 FAILED" "npm test: 3 tests failing" "npm test: 2 errors, rc=0" "the suite didn't run, 0 failed" "two cases broken, the rest ok" "suite aborted after 12 of 40 cases" "suite: 40 of 40, then rc=1" "all green on this machine" "npm test: 0 of 0 passed" "npm test: 1 failed 0 passed" "3 failed 0 skipped, rc=0" "the suite wasn’t run, 0 failed" "the suite wasn't run, 0 failed" "npm test: exit status 1, 12/12" "exited with code 1, 0 failed" "npm test: 0 passed, 0 failed" "0 tests ran, rc=0" "all 40 skipped, 0 failed" "not yet run, 0 failed" "npm test: did not finish, 0 failed" "npm test: 12 out of 40 passed, rc=0" "npm test: 2 failed.rest ok, rc=0" "Windows/macOS/Linux: 12/12 passed" "all green <!-- os-review: os=Windows verdict=ok head=$sha -->" "npm test failed: 0 of 12 passed" "test run failed: 0 passed, 40 skipped" "all failed: 0 passed" "tests 2, pass 1, fail 0, cancelled 1" "tests 0, pass 0, fail 0" "pass 0, fail 0, skipped 40" "12 of the 40 cases passed" "38 passed of 40" "npm test of v2.1.0 failed" "40 passed, ExitCode 1" "40 passed, LASTEXITCODE=1" "40 passed, exits 1" "no tests ran, 0 failed" "0 failed, 40 skipped" "0/0, rc=0" "npm test failed: 0 tests found" "npm test failed: 0 tests executed" "build failed: 0 succeeded" "build failed: 0 errors 0 warnings" "pytest failed: 0 items collected" "npm test failed: 0 passed 12 total" "npm test: 0 passed 40 skipped" "0 passed 12 total" "started without errors" "started once, no crash" "40 tests, 0 failures, 40 skipped" "40 tests, 40 skipped, rc=0" "38/40 / rc=0" "12 of 40 / exit 0" "pytest: 0 passed 3.21s, rc=0" "all green, FreeBSD and $([ "$(uname -s)" = Darwin ] && echo Windows || echo macOS) too"; do
    R --ran "$w" >/dev/null; [ $? = 1 ] && ok "ran: refused, no OK of this system: ${w:0:34}" || bad "ran: passed: $w"
  done
  for w in "34 suites, 34 green" "34 suites, 184 passed" "34 files, 30 passed, 4 skipped" "npm test: 40 passed, 0 failed" "npm test: pass 40, fail 0" "npm test: 0 tests failed" "bash scripts/test-fail-fast.sh rc=0" "scripts/test-windows-path.sh: 12/12, 3 skipped" "pytest: 40 passed in 3.21s" "Ran 40 tests in 0.5s: OK" "node 24/25: 12/12" "shard 1/2 and 2/2: rc=0" "12/12 on 2026/12/27" "test-error-paths 12/12" "npm test: 0 of 12 failed" "python 3.11/3.12: 40 passed" "bash 3.2/5.2: 12/12" "12/12 without errors" "link check: 0 broken links, rc=0" "40 passed, 0 crashes" "npm test: 12 passing" "npm test: 12 tests pass" "npm test: all 256 pass" "npm test: fail 0, pass 40" "npm test: fail 0 pass 40" "npm test of v2.1.0: 12/12" "tests 12, pass 12, fail 0, cancelled 0, skipped 0" "38 of the 38 cases passed" "12 passed 0 skipped, rc=0" "3 runs of test-guards.sh 736/736" "2 runs of the suite 12/12" "12 tests, 0 failures, 2 skipped" "test-guards.sh rc=0, 3 skipped" "12/12 / 3 skipped" "40/40 / 2 suites"; do
    R --ran "$w" >/dev/null; [ $? = 0 ] && ok "ran: a green run: $w" || bad "ran: refused: $w: $(cat "$T/err")"
  done
  printf 'z\n' >> "$T/repo/README.md"
  R --ran "npm test: 12 of 12 passed" >/dev/null; [ $? = 1 ] && grep -q 'commit first' "$T/err" && ok "ran: refused while the head is not what ran" || bad "ran: uncommitted work passed"
  git -C "$T/repo" checkout -q -- README.md
  R >/dev/null; grep -q -- '--ran' "$T/err" && bad "ran: asked for in a repo that is no suite" || ok "ran: not asked for outside a suite (control)"
  printf '{}\n' > "$T/repo/dependencies.json"
  R >/dev/null; [ $? = 0 ] && grep -q -- '--ran' "$T/err" && ok "ran: a suite PR without it is told, not refused" || bad "ran: a suite PR without it is not told"
  rm "$T/repo/dependencies.json"
}

# a checkout whose branch touches a gate file (floor high) against origin/main
mkdir -p "$T/repo/helpers" "$T/repo/changelog.d"
G init -q; printf 'x\n' > "$T/repo/README.md"; G add -A; G commit -qm base; G update-ref refs/remotes/origin/main HEAD
G checkout -qb feat/some-thing; printf 'y\n' > "$T/repo/helpers/x-gate.cjs"; G add -A; G commit -qm change
printf '## Cause\nmeasured\n\n## Tests\nT1\n' > "$T/content.md"

node "$W" body --text "$T/content.md" --out "$T/body.md" --risk low --risk-why "a gate that misreads holds the wrong call" \
  --origin ai-autonomous --model "Opus 5.5" --repo "$T/repo" --trailer "last line" >/dev/null 2>&1
rc=$?
[ "$rc" = 0 ] && [ -s "$T/body.md" ] && ok "body: written" || bad "body: rc $rc, no file"
ran_cases
node "$W" body --text "$T/content.md" --out "$T/odd.md" --risk low --risk-why "a gate that misreads holds the wrong call" --origin operator --repo "$T/repo" > "$T/odd.txt" 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/odd.md" ] && grep -q 'operator-ordered' "$T/odd.txt" && ok "body: an origin the gate does not know is refused, the known ones named" || bad "odd origin: rc $rc: $(cat "$T/odd.txt")"
got=$(node -e '
const fs=require("fs"),b=fs.readFileSync(process.argv[1],"utf8");
const crg=require(process.argv[2]+"/helpers/content-review-gate.cjs"),ik=require(process.argv[2]+"/helpers/instance-key-gate.cjs");
const k=ik.keyFor("fixture-instance");
process.stdout.write(crg.declared(b)+" "+(b.includes("<!-- instance-key: "+k+" -->")?"key":"nokey"));' "$T/body.md" "$ROOT")
risk=${got% *}; key=${got#* }
[ "$risk" = 2 ] && ok "body: risk raised to the files' floor (high), read as declared by content-review-gate" || bad "body: declared risk $risk, want 2"
[ "$key" = key ] && ok "body: carries this instance's key as instance-key-gate computes it" || bad "body: no matching instance key"
grep -q '^Origin: ai-autonomous$' "$T/body.md" && grep -q '^Model: Opus 5.5$' "$T/body.md" && ok "body: Origin and Model lines" || bad "body: Origin/Model lines missing"
[ "$(tail -1 "$T/body.md")" = "last line" ] && ok "body: trailer is the last line" || bad "body: trailer not last"
printf 'Risk: low - typed by hand\n## Cause\nx\n' > "$T/own.md"
node "$W" body --text "$T/own.md" --out "$T/own-body.md" --risk-why "a reason long enough" --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "own .Risk:. line" "$T/err" && [ ! -e "$T/own-body.md" ] && ok "body: refuses content with its own Risk: line" || bad "body: own Risk: line accepted"
node "$W" body --text "$T/content.md" --out "$T/short.md" --risk-why "short" --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "10 characters" "$T/err" && ok "body: refuses a risk reason content-review-gate would not count" || bad "body: short risk reason accepted"

# a checkout standing on the base is not the PR's: its floor is refused, never applied (2026-12-21)
G checkout -q -B main origin/main
node "$W" body --text "$T/content.md" --out "$T/onbase.md" --risk-why "a reason long enough" --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "give --repo" "$T/err" && [ ! -e "$T/onbase.md" ] && ok "body: a checkout on the base is refused, naming --repo" || bad "body: floor read from a checkout on the base"
# review of #1150: the same checkout without the base's name - detached (a pinned submodule), an older commit, another branch name
nofile() { # $1 label; the checkout stands on the state under test
  node "$W" body --text "$T/content.md" --out "$T/nofile.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>"$T/err"
  [ $? = 1 ] && grep -q "give --repo" "$T/err" && [ ! -e "$T/nofile.md" ] && ok "body: $1 is refused, naming --repo" || bad "body: floor of zero files written from $1"
  rm -f "$T/nofile.md"
}
G checkout -q --detach origin/main; nofile "a detached checkout at the base"
G checkout -q -b main-copy origin/main; nofile "a branch of another name at the base"
printf 'open\n' > "$T/repo/helpers-note.txt"
node "$W" body --text "$T/content.md" --out "$T/dirty.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>&1
[ $? = 0 ] && ok "body: control - a branch with only uncommitted work still writes" || bad "body: uncommitted work refused"
G checkout -q main
node "$W" body --text "$T/content.md" --out "$T/dirtybase.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>"$T/err"
[ $? = 1 ] && grep -q "give --repo" "$T/err" && ok "body: control - the base branch with uncommitted work stays refused" || bad "body: a dirty checkout on the base written"
rm -f "$T/repo/helpers-note.txt"
G checkout -q feat/some-thing
# review of #1150: without --base the floor is read against the default branch - a raise says so
node "$W" body --text "$T/content.md" --out "$T/hint.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>"$T/err"
grep -q "risk raised.*origin/main.*--base" "$T/err" && ok "body: a raise without --base names the base it read and --base" || bad "body: a raise without --base names no base: $(cat "$T/err")"
node "$W" body --text "$T/content.md" --out "$T/hint.md" --risk-why "a reason long enough" --repo "$T/repo" --base main >/dev/null 2>"$T/err"
grep -q "risk raised" "$T/err" && ! grep -q -- "--base" "$T/err" && ok "body: control - with --base the raise carries no hint" || bad "body: hint although --base was given"
node "$W" body --text "$T/content.md" --out "$T/onbranch.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>&1
[ $? = 0 ] && ok "body: control - the branch checkout still writes" || bad "body: branch checkout refused"

# high above the files' floor names its harm; at or below the floor nothing more is asked (operator 2026-12-20)
G checkout -qb feat/plain origin/main; mkdir -p "$T/repo/scripts"; printf 'z\n' > "$T/repo/scripts/plain.py"; G add -A; G commit -qm plain
B() { node "$W" body --text "$T/content.md" --out "$T/$1" --risk "$2" --risk-why "a reason long enough" --repo "$T/repo" "${@:3}" >/dev/null 2>"$T/err"; }
B high.md high; rc=$?
[ "$rc" = 1 ] && grep -q -- "--high-because" "$T/err" && [ ! -e "$T/high.md" ] && ok "body: high above the files' floor without its harm is refused" || bad "body: unjustified high written (rc $rc)"
B high.md high --high-because "a wrong write lands in the shared repo of every party"; rc=$?
[ "$rc" = 0 ] && grep -q '^Risk: high - ' "$T/high.md" && grep -q '^High because: a wrong write lands' "$T/high.md" && ok "body: high with its harm is written, the harm on a line of its own" || bad "body: justified high (rc $rc)"
B medium.md medium; rc=$?
[ "$rc" = 0 ] && ! grep -q '^High because' "$T/medium.md" && ok "body: medium needs no harm line (control)" || bad "body: medium (rc $rc)"
G checkout -q feat/some-thing
B floor.md high; rc=$?
[ "$rc" = 0 ] && ok "body: high the files ask for needs no harm line (control)" || bad "body: high at the floor refused (rc $rc)"

node "$W" fragment --entry "**A thing** because" --test "T1 - x" --level writer --higher none --debt none --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "level field: higher: none" "$T/err" && [ ! -e "$T/repo/changelog.d/feat-some-thing.md" ] && ok "fragment: refuses higher none below design" || bad "fragment: invalid level field written"
node "$W" fragment --entry "**A thing** because" --test "T1 - x" --level writer --higher "design - one writer is enough" --debt none --repo "$T/repo" >/dev/null 2>&1
[ -f "$T/repo/changelog.d/feat-some-thing.md" ] && ok "fragment: named after the branch" || bad "fragment: no file named after the branch"
node "$ROOT/helpers/change-level.cjs" check --root "$T/repo" >/dev/null 2>&1 && ok "fragment: passes change-level check" || bad "fragment: change-level check fails"
# review of #1075: the written LINE is checked (an --entry with its own "(level: ...)" gave a fragment the check
# refused), a line break in an argument is refused, a CR is never written; the body has one line ending
rm -f "$T/repo/changelog.d/"*.md
node "$W" fragment --entry "**A thing** (level: reader) quoted bare" --test "T1 - x" --level writer --higher "design - one writer is enough" --debt none --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "2 level fields" "$T/err" && [ -z "$(ls "$T/repo/changelog.d/"*.md 2>/dev/null)" ] && ok "fragment: an entry carrying its own level field is refused" || bad "fragment: entry with its own (level: ...) written"
node "$W" fragment --entry "**A thing**${LF:-
}second line" --test "T1 - x" --level writer --higher "design - one writer is enough" --debt none --repo "$T/repo" 2>"$T/err"
[ $? = 1 ] && grep -q "line break" "$T/err" && ok "fragment: a line break in an argument is refused" || bad "fragment: multi-line argument written"
node "$W" fragment --entry $'**A thing** because\r' --test $'T1 - x\r' --level writer --higher "design - one writer is enough" --debt none --repo "$T/repo" >/dev/null 2>&1
! grep -q $'\r' "$T/repo/changelog.d/"*.md && ok "fragment: no CR written" || bad "fragment: CR written into the fragment"
printf '## Cause\r\nx\r\n' > "$T/crlf.md"
node "$W" body --text "$T/crlf.md" --out "$T/crlf-body.md" --risk-why "a reason long enough" --repo "$T/repo" >/dev/null 2>&1
! grep -q $'\r' "$T/crlf-body.md" && ok "body: one line ending (no CR from the content)" || bad "body: CR from the content written"

# the ledger lines: the writer's line is the one ledger-reconcile.py reads (delivery_lines.py)
B() { node "$W" body --text "$T/content.md" --out "$T/dl.md" --risk-why "a reason long enough" --repo "$T/repo" "$@" >/dev/null 2>"$T/err"; }
B --delivers one-1 --delivers two-2 --part-of three-3; rc=$?
got=$(cd "$ROOT/scripts" && "$PY" -c 'import sys, delivery_lines as d; print(" ".join(sorted(d.ids_in(open(sys.argv[1], encoding="utf-8").read()))))' "$T/dl.md" | tr -d '\r')
[ "$rc" = 0 ] && [ "$got" = "one-1 two-2" ] && grep -q '^Part-of: three-3$' "$T/dl.md" && ok "body: --delivers is read as delivered, --part-of is not" || bad "body: delivery lines (rc $rc, read: $got)"
B --delivers "one-1 and more"; [ $? = 1 ] && grep -q "one ledger id" "$T/err" && ok "body: --delivers refuses what is no id" || bad "body: prose written as an id"
B --delivers one-1 --part-of one-1; [ $? = 1 ] && grep -q "or a part" "$T/err" && ok "body: the whole and a part of the same entry is refused" || bad "body: Delivers and Part-of for one id"

node "$W" commit --out "$T/msg.txt" --subject "fix: subject" --para "Why it changed." --trailer "Co-Authored-By: X <x@x>" >/dev/null 2>&1
[ "$(head -1 "$T/msg.txt")" = "fix: subject" ] && [ "$(sed -n 3p "$T/msg.txt")" = "Why it changed." ] && [ "$(tail -1 "$T/msg.txt")" = "Co-Authored-By: X <x@x>" ] \
  && ok "commit: subject, paragraph, trailer in their places" || bad "commit: message form wrong"
node "$W" commit --subject x >/dev/null 2>"$T/err"
[ $? = 2 ] && grep -q "^usage: pr-form" "$T/err" && ok "commit: no --out is a usage error" || bad "commit: missing --out not refused"

# --texts-file: option values from a file, so a text that quotes commands stands on no command line (docs/os-traps.md
# OS-27: Windows refused to start a writer over such a text). The file as Windows PowerShell 5.1 writes it: BOM, CRLF.
printf '\357\273\277{"subject": "fix: subject", "para": ["Why it changed.", "What it leaves open."], "trailer": "Refs: none"}\r\n' > "$T/texts.json"
node "$W" commit --out "$T/by-file.txt" --texts-file "$T/texts.json" >/dev/null 2>&1
node "$W" commit --out "$T/by-opts.txt" --subject "fix: subject" --para "Why it changed." --para "What it leaves open." --trailer "Refs: none" >/dev/null 2>&1
[ -s "$T/by-file.txt" ] && cmp -s "$T/by-file.txt" "$T/by-opts.txt" && ok "texts file: a commit message from the file is the one the options write" || bad "texts file: the message differs from the options' one"
rm -f "$T/repo/changelog.d/"*.md
printf '{"entry": "**A thing** because", "test": "T1 - x", "higher": "design - one writer is enough", "debt": "none"}\n' > "$T/frag.json"
node "$W" fragment --texts-file "$T/frag.json" --level writer --repo "$T/repo" >/dev/null 2>&1
node "$ROOT/helpers/change-level.cjs" check --root "$T/repo" >/dev/null 2>&1 && grep -q '^- \*\*A thing\*\* because (test: T1 - x) (level: writer; higher: design - one writer is enough; debt: none)$' "$T/repo/changelog.d/feat-some-thing.md" \
  && ok "texts file: a fragment takes its texts from the file and passes change-level check" || bad "texts file: fragment from the file wrong or missing"
node "$W" commit --out "$T/twice.txt" --subject "another subject" --texts-file "$T/texts.json" >/dev/null 2>"$T/err"
[ $? = 2 ] && [ ! -e "$T/twice.txt" ] && grep -q "subject is given on the command line and in --texts-file" "$T/err" && ok "texts file: an option given in both places is refused, nothing written" || bad "texts file: an option in both places written"
printf '{"subject": 5}\n' > "$T/texts-num.json"
node "$W" commit --out "$T/num.txt" --texts-file "$T/texts-num.json" >/dev/null 2>"$T/err"
[ $? = 2 ] && [ ! -e "$T/num.txt" ] && grep -q "not an option name with a text" "$T/err" && ok "texts file: a value that is no text is refused" || bad "texts file: a number written as a text"
node "$W" commit --out "$T/gone.txt" --texts-file "$T/nowhere.json" >/dev/null 2>"$T/err"
[ $? = 2 ] && [ ! -e "$T/gone.txt" ] && grep -q "is unreadable" "$T/err" && ok "texts file: a file that is not there is said, nothing written" || bad "texts file: a missing file passed"
fixture_end
