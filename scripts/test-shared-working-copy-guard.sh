#!/usr/bin/env bash
# covers: shared-working-copy-guard
#
# Effect proof for helpers/shared-working-copy-guard.cjs in BOTH directions: what it
# must refuse in a shared working copy, what it must wave through (by-path forms, a
# private worktree, a single session, the marker), and the owner check on an open
# rebase. The process list is replaced by the fixture seam SHARED_COPY_FIXTURE_SESSIONS
# (one entry per session), so the logic runs the same on every platform.
#
# Usage: bash scripts/test-shared-working-copy-guard.sh   (exit 0 = all fixtures pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
fail=0
. "$ROOT/scripts/fixture-lib.sh"   # ok/bad, need_subject, assert_block/allow, RESULT line (fixture-lib.sh)
need_subject HELPER helpers/shared-working-copy-guard.cjs

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# OS-3: every path that reaches node as DATA (the JSON command and cwd, CLAUDE_PROJECT_DIR)
# is stated natively — Git Bash `/tmp/...` does not resolve for a native process, and the
# guard would skip the call (fail-open) exactly where a must-block case has to block.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
REPO="$TMP/shared"
git init -q "$REPO"
git -C "$REPO" -c user.name=fixture -c user.email=f@x config commit.gpgsign false
printf 'a\n' > "$REPO/a.txt"
git -C "$REPO" add a.txt
git -C "$REPO" -c user.name=fixture -c user.email=f@x commit -q -m init
mkdir -p "$TMP/.claude-state"

# A private worktree: the scratchpad shape the harness uses (claude-<uid>/<project>/<session-uuid>/…)
PRIV="$TMP/claude-501/-proj/0f0e0d0c-0b0a-4908-8706-050403020100/scratchpad/wt"
mkdir -p "$(dirname "$PRIV")"
git -C "$REPO" worktree add -q "$PRIV" -b fixture-private
# The Windows shape: `%TEMP%\claude\<project>\<session-uuid>\…`, no uid (measured 2026-10-13).
PRIVW="$TMP/claude/-proj/0f0e0d0c-0b0a-4908-8706-050403020101/scratchpad/wt"
mkdir -p "$(dirname "$PRIVW")"
git -C "$REPO" worktree add -q "$PRIVW" -b fixture-private-win
# The newer shape: `claude-<uid>/s/<number>/scratchpad/…` (measured 2026-12-10).
PRIVS="$TMP/claude-501/s/369656252973/scratchpad/wt"
mkdir -p "$(dirname "$PRIVS")"
git -C "$REPO" worktree add -q "$PRIVS" -b fixture-private-s
# Negative control: a look-alike directory name is no scratchpad.
LOOK="$TMP/claudette/-proj/0f0e0d0c-0b0a-4908-8706-050403020102/scratchpad/wt"
mkdir -p "$(dirname "$LOOK")"
git -C "$REPO" worktree add -q "$LOOK" -b fixture-lookalike
TMP_N=$(native "$TMP"); REPO_N=$(native "$REPO"); PRIV_N=$(native "$PRIV")
PRIVW_N=$(native "$PRIVW"); LOOK_N=$(native "$LOOK"); PRIVS_N=$(native "$PRIVS")

# $1 name, $2 sessions fixture ("cwd1;cwd2" or ""), $3 command, $4 block|allow, [$5 session id]
probe() {
  local out rc sid="${5:-sess-A}" cwd="${6:-$REPO_N}"   # $6: the shell's cwd (default: the main checkout)
  # JSON built by node from argv (a printf-built input broke on a bare double quote, 2026-11-02); the probes keep
  # writing \" and \n as JSON escapes, unesc() turns them into the characters.
  out=$(node -e 'const a=process.argv;const unesc=(s)=>s.replace(/\\(["\\\/nt])/g,(m,c)=>c==="n"?"\n":c==="t"?"\t":c);process.stdout.write(JSON.stringify({tool_name:"Bash",session_id:a[1],cwd:a[2],tool_input:{command:unesc(a[3])}}))' "$sid" "$cwd" "$3" \
        | SHARED_COPY_FIXTURE_SESSIONS="$2" CLAUDE_PROJECT_DIR="$TMP_N" CLAUDE_CONFIG_DIR="$(native "${CFG:-$TMP/nocfg}")" \
          SESSION_AREAS_ALIVE="${ALIVE:-}" node "$HELPER" 2>&1)
  LAST_OUT=$out
  rc=$?
  if printf '%s' "$out" | grep -q '"permissionDecision": *"deny"'; then
    [ "$4" = "block" ] && ok "$1 blocks" || bad "$1 blocked what it should allow: $out"
  else
    [ "$4" = "allow" ] && ok "$1 allows (rc=$rc)" || bad "$1 did NOT block (rc=$rc): $out"
  fi
}

TWO="$REPO_N;$TMP_N/other"
ONE="$REPO_N"

# The process list is asked only where the answer decides (2027-01-01: asked per git call, it ran the guard into its 10 s
# limit on a loaded machine). Counted in a run without the fixture seam: every child but git is the process list.
echo "the process list:"
cat > "$TMP/count.cjs" <<'JS'
const cp = require('child_process'), real = cp.spawnSync;
cp.spawnSync = (c, a, o) => { if (!/(^|[\\/])git(\.exe)?$/.test(c)) { require('fs').appendFileSync(process.env.COUNT_FILE, c + '\n'); return { status: 1, stdout: '' }; } return real(c, a, o); };
JS
asked() { # <name> <command> <expected number of process lists>
  : > "$TMP/count.txt"
  node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:"Bash",session_id:"sess-A",cwd:a[1],tool_input:{command:a[2]}}))' "$REPO_N" "$2" \
    | env -u SHARED_COPY_FIXTURE_SESSIONS COUNT_FILE="$TMP_N/count.txt" CLAUDE_PROJECT_DIR="$TMP_N" CLAUDE_CONFIG_DIR="$TMP_N/nocfg" node -r "$TMP_N/count.cjs" "$HELPER" > /dev/null 2>&1
  local n; n=$(grep -c . "$TMP/count.txt")
  [ "$n" = "$3" ] && ok "$1: asked $n time(s)" || bad "$1: asked $n time(s), expected $3"
}
asked "git status in the shared checkout"            "git -C $REPO_N status"            0
asked "a commit by path there"                       "git -C $REPO_N commit a.txt -m x" 0
asked "a commit in the session's own scratchpad"     "git -C $PRIV_N commit -a -m x"    0
asked "a commit without a path there (control)"      "git -C $REPO_N commit -m x"       1

echo "shared working copy, two sessions:"
probe "commit without pathspec"      "$TWO" "git -C $REPO_N commit -m \\\"x\\\""                    block
probe "commit without pathspec, bare quotes (escaping)" "$TWO" "git -C $REPO_N commit -m \"x\""     block
probe "commit -a"                    "$TWO" "git -C $REPO_N commit -a -m x"                         block
probe "commit --amend"               "$TWO" "git -C $REPO_N commit --amend --no-edit"              block
probe "commit by path"               "$TWO" "git -C $REPO_N commit a.txt -m x"                     allow
probe "commit by path after --"      "$TWO" "git -C $REPO_N commit -m x -- a.txt"                  allow
probe "commit -i takes the whole index along" "$TWO" "git -C $REPO_N commit -i a.txt -m x"             block
# short options written together (deep read of #1375): the two commonest forms passed
for o in "-am x" "-qm x" "-sm x" "-aqm x" "-amx" "-qF $TMP_N/msg" "-im x a.txt" "-qam x a.txt"; do probe "commit $o" "$TWO" "git -C $REPO_N commit $o" block; done
for o in "-qm x a.txt" "-sm x -- a.txt" "-om x a.txt" "-mx a.txt" "-mam a.txt" "-qm x -- -am"; do probe "commit $o (by path, control)" "$TWO" "git -C $REPO_N commit $o" allow; done
for o in "-imx a.txt" "-iuno -m x a.txt" "-p a.txt -m x" "--interactive -m x" "-m x ." "-m x ./" "-m x :/"; do probe "commit $o" "$TWO" "git -C $REPO_N commit $o" block; done
# a redirect is no path, and the word behind -m is a text (deep read of #1379)
for o in "commit -m x 2>&1" "commit -qm x > out.log" "commit -m x 2>&1 | tail -1" "add -A 2>&1" "checkout fixture-private 2>&1"; do probe "$o" "$TWO" "git -C $REPO_N $o" block; done
for o in "a.txt -m x 2>&1" "-m '-am is read' a.txt" "-m '-a' a.txt" "-m '--amend' a.txt" "--message '-am y' a.txt" "-m '.' a.txt"; do probe "commit $o (by path, control)" "$TWO" "git -C $REPO_N commit $o" allow; done
# a message handed over as a heredoc hides nothing
probe "commit -F - with a heredoc" "$TWO" "git -C $REPO_N commit -F - <<'EOF'\nit is a text\nEOF" block
probe "commit -am with a heredoc message" "$TWO" "git -C $REPO_N commit -am \\\"\$(cat <<'EOF'\nit is a text\nEOF\n)\\\"" block
# ... unless a shell runs the text (macOS review of #1381: these five passed where the base refused)
probe "bash runs the heredoc: commit -am" "$TWO" "cd $REPO_N && bash <<'E'\ngit commit -am x\nE" block
probe "bash runs the heredoc: add -A, commit" "$TWO" "cd $REPO_N && bash <<'E'\ngit add -A\ngit commit -m x\nE" block
probe "bash runs the heredoc: reset --hard" "$TWO" "cd $REPO_N && bash <<'E'\ngit reset --hard\nE" block
probe "a script written and run" "$TWO" "cd $REPO_N && cat > s.sh <<'E'\ngit commit -am x\nE\nbash s.sh" block
probe "a heredoc piped into bash" "$TWO" "cd $REPO_N && cat <<'E' | bash\ngit commit -am x\nE" block
probe "a note that only names the command (control)" "$TWO" "cd $REPO_N && cat > n.md <<'E'\ngit commit -am x\nE" allow
for o in "-m x ':!b.txt'" "-m x ':(exclude)b.txt'" "-m x :"; do probe "commit $o: the whole tree" "$TWO" "git -C $REPO_N commit $o" block; done
for o in "-m x ':(top)a.txt'" "-m x :/a.txt"; do probe "commit $o (by path, control)" "$TWO" "git -C $REPO_N commit $o" allow; done
probe "commit by path with a heredoc message (control)" "$TWO" "git -C $REPO_N commit a.txt -F - <<'EOF'\ngit add -A is only named here\nEOF" allow
probe "commit -F file by path"       "$TWO" "git -C $REPO_N commit -F $TMP_N/msg a.txt"              allow
# 2026-12-03: paths handed over as a file limit the commit like paths on the line.
probe "commit --pathspec-from-file=" "$TWO" "git -C $REPO_N commit -m x --pathspec-from-file=$TMP_N/paths" allow
probe "commit --pathspec-from-file value" "$TWO" "git -C $REPO_N commit -m x --pathspec-from-file $TMP_N/paths" allow
# 2026-10-28: a "(" or ";" inside the quoted message cut the line before the pathspec.
probe "by path, ( and ; in the message" "$TWO" "git -C $REPO_N commit -q -m \\\"gate (alpha; yes): x\\\" -- a.txt" allow
probe "no pathspec, ( in the message"   "$TWO" "git -C $REPO_N commit -m \\\"gate (alpha)\\\""         block
probe "a real ; after the message still splits" "$TWO" "git -C $REPO_N commit -m x -- a.txt; git -C $REPO_N commit -m y" block
probe "add -A"                       "$TWO" "git -C $REPO_N add -A"                                 block
probe "add ."                        "$TWO" "git -C $REPO_N add ."                                  block
probe "add by path"                  "$TWO" "git -C $REPO_N add a.txt b.txt"                        allow
# 2026-12-07 (macOS instance, 4 holds in a month): -A/-u with a pathspec stage only under those paths
probe "add -A -- named paths"        "$TWO" "git -C $REPO_N add -A -- INDEX.md core"                allow
probe "add -u with a path"           "$TWO" "git -C $REPO_N add -u docs/x.md"                       allow
probe "add -A -- ."                  "$TWO" "git -C $REPO_N add -A -- ."                            block
probe "add -A :/"                    "$TWO" "git -C $REPO_N add -A :/"                              block
probe "add -u '*'"                   "$TWO" "git -C $REPO_N add -u '*'"                             block
probe "add -A, a comment is no path" "$TWO" "git -C $REPO_N add -A # stage everything"              block
probe "add . alone"                  "$TWO" "git -C $REPO_N add -- ."                               block
probe "stash"                        "$TWO" "git -C $REPO_N stash"                                  block
probe "stash list only reads"        "$TWO" "git -C $REPO_N stash list"                             allow
probe "stash show only reads"        "$TWO" "git -C $REPO_N stash show -p stash@{0}"                allow
probe "stash push still moves work"  "$TWO" "git -C $REPO_N stash push -m x"                        block
probe "stash pop still moves work"   "$TWO" "git -C $REPO_N stash pop"                              block
probe "reset --hard"                 "$TWO" "git -C $REPO_N reset --hard HEAD~1"                    block
probe "reset --soft"                 "$TWO" "git -C $REPO_N reset --soft HEAD~1"                    allow
probe "checkout branch"              "$TWO" "git -C $REPO_N checkout fixture-private"              block
probe "checkout -b"                  "$TWO" "git -C $REPO_N checkout -b new"                        block
probe "checkout -- path"             "$TWO" "git -C $REPO_N checkout -- a.txt"                      allow
probe "switch"                       "$TWO" "git -C $REPO_N switch main"                            block
probe "rebase"                       "$TWO" "git -C $REPO_N rebase origin/main"                     block
probe "merge"                        "$TWO" "git -C $REPO_N merge topic"                            block
probe "merge --ff-only"              "$TWO" "git -C $REPO_N merge --ff-only origin/main"            allow
probe "pull"                         "$TWO" "git -C $REPO_N pull"                                   block
probe "pull --rebase"                "$TWO" "git -C $REPO_N pull --rebase"                          block
probe "pull --ff-only"               "$TWO" "git -C $REPO_N pull --ff-only origin main"             allow
probe "push --force"                 "$TWO" "git -C $REPO_N push --force origin main"               block
probe "push --force-with-lease"      "$TWO" "git -C $REPO_N push --force-with-lease"                block
probe "push plain"                   "$TWO" "git -C $REPO_N push origin main"                       allow
probe "status / log / diff"          "$TWO" "git -C $REPO_N status --short; git -C $REPO_N log -1"    allow
probe "marker opens"                 "$TWO" "git -C $REPO_N commit -m x  # MECHANISM-OK: fixture"   allow
# the other direction of the marker (weak-checks run 2026-11-29: with the marker loosened to "any #", every case above
# stayed green): a plain shell comment, or the word without its colon, opens nothing
probe "a plain comment is no marker"  "$TWO" "git -C $REPO_N commit -m x  # tidy up"                  block
probe "marker word without colon"     "$TWO" "git -C $REPO_N commit -m x  # MECHANISM-OK fixture"    block
probe "marker in lower case"          "$TWO" "git -C $REPO_N commit -m x  # mechanism-ok: fixture"   block
probe "mention in grep, not a call"  "$TWO" "grep -n 'git commit --amend' README.md"             allow
probe "private worktree, commit"     "$TWO" "git -C $PRIV_N commit -m x"                            allow
probe "private worktree, rebase"     "$TWO" "git -C $PRIV_N rebase origin/main"                     allow
probe "private worktree, windows shape" "$TWO" "git -C $PRIVW_N commit -m x"                        allow
probe "private worktree, claude-<uid>/s/<n> shape" "$TWO" "git -C $PRIVS_N cherry-pick abc"           allow
# the same shape on Windows has no uid: `%TEMP%\claude\s\<number>\scratchpad\…` (measured 2026-12-24)
PRIVSW="$TMP/claude/s/525704674118/scratchpad/wt"; mkdir -p "$(dirname "$PRIVSW")"; git -C "$REPO" worktree add -q "$PRIVSW" -b fixture-private-s-win; PRIVSW_N=$(native "$PRIVSW")
probe "private worktree, claude/s/<n>/scratchpad shape without uid" "$TWO" "git -C $PRIVSW_N commit -m x"  allow
NEARS="$TMP/claude/s/1/repo"; mkdir -p "$(dirname "$NEARS")"; git -C "$REPO" worktree add -q "$NEARS" -b fixture-near-s; NEARS_N=$(native "$NEARS")
probe "claude/s/<n> without the scratchpad segment is no scratchpad" "$TWO" "git -C $NEARS_N cherry-pick abc" block
probe "look-alike dir is no scratchpad" "$TWO" "git -C $LOOK_N commit -m x"                         block
# A merge is finished there by a whole-index `git commit --no-edit` (measured 2027-01-01 on a Windows instance), also with
# the path as Windows writes it.
probe "private worktree without uid: commit --no-edit finishing a merge" "$TWO" "git -C $PRIVSW_N commit --no-edit" allow
if command -v cygpath >/dev/null 2>&1; then   # backslashes as Windows writes them (`\\` is the JSON-style escape probe() reads)
  PRIVSW_B=$(cygpath -w "$PRIVSW" | sed 's/\\/\\\\/g')
  probe "  ... the same path with backslashes" "$TWO" "git -C \\\"$PRIVSW_B\\\" commit --no-edit" allow
fi
# The refusal of a whole-index call offers no claim: the claim does not lift the count rule for `commit` and `add`.
probe "whole-index commit, two sessions" "$TWO" "git -C $REPO_N commit -m x" block
case "$LAST_OUT" in *'session-areas.cjs claim'*) bad "the commit refusal still offers a claim: $LAST_OUT" ;; *) ok "the commit refusal offers no claim" ;; esac
probe "rebase, two sessions" "$TWO" "git -C $REPO_N rebase origin/main" block
case "$LAST_OUT" in *'session-areas.cjs claim'*) bad "no peer in the registry: the refusal offers a claim nobody reads: $LAST_OUT" ;; *) ok "no peer in the registry: the rebase refusal offers no claim" ;; esac
# An own merge that is open: git refuses a partial commit there, so "commit by path" is no form that passes.
NEARS_GD=$(git -C "$NEARS" rev-parse --absolute-git-dir)
git -C "$NEARS" rev-parse HEAD > "$NEARS_GD/MERGE_HEAD"; echo sess-A > "$NEARS_GD/claude-op-owner"
probe "own open merge, commit --no-edit in a shared checkout" "$TWO" "git -C $NEARS_N commit --no-edit" block
case "$LAST_OUT" in *'commit by path: '*) bad "the merge refusal names a by-path commit git refuses: $LAST_OUT" ;; *'git merge --continue'*) ok "the merge refusal names --continue" ;; *) bad "unexpected merge refusal: $LAST_OUT" ;; esac
probe "own open merge, commit --amend" "$TWO" "git -C $NEARS_N commit --amend --no-edit" block
case "$LAST_OUT" in *'git merge --continue'*) ok "the amend refusal names --continue too" ;; *) bad "the amend refusal names a commit by path: $LAST_OUT" ;; esac
probe "  ... and --continue of the own merge passes" "$TWO" "git -C $NEARS_N merge --continue" allow
rm -f "$NEARS_GD/MERGE_HEAD"
# a cherry-pick is the same class: git itself refuses the by-path commit, and `--continue` of the own one passes
git -C "$NEARS" rev-parse HEAD > "$NEARS_GD/CHERRY_PICK_HEAD"; echo sess-A > "$NEARS_GD/claude-op-owner"
printf 'b\n' > "$NEARS/a.txt"
gitsays=$(LC_ALL=C git -C "$NEARS" -c user.name=f -c user.email=f@x commit a.txt -m x 2>&1); git -C "$NEARS" checkout -q -- a.txt
case "$gitsays" in *'partial commit during a cherry-pick'*) ok "git refuses a by-path commit during a cherry-pick (the ground of the text)" ;; *) bad "git says: $gitsays" ;; esac
probe "own open cherry-pick, whole-index commit" "$TWO" "git -C $NEARS_N commit --no-edit" block
case "$LAST_OUT" in *'commit by path: '*) bad "the cherry-pick refusal names a by-path commit git refuses: $LAST_OUT" ;; *'git cherry-pick --continue'*) ok "the cherry-pick refusal names --continue" ;; *) bad "unexpected cherry-pick refusal: $LAST_OUT" ;; esac
probe "  ... and --continue of the own cherry-pick passes" "$TWO" "git -C $NEARS_N cherry-pick --continue" allow
rm -f "$NEARS_GD/CHERRY_PICK_HEAD" "$NEARS_GD/claude-op-owner"
probe "two sessions, not this repo"  "$TMP_N/x;$TMP_N/y" "git -C $REPO_N commit -m x"                   block
probe "count without cwd (windows)"  "-;-"  "git -C $REPO_N commit -m x"                            block

echo "single session:"
probe "commit without pathspec"      "$ONE" "git -C $REPO_N commit -m x"                            allow
probe "amend"                        "$ONE" "git -C $REPO_N commit --amend --no-edit"              allow
probe "rebase"                       "$ONE" "git -C $REPO_N rebase origin/main"                     allow
probe "no process list at all"       ""     "git -C $REPO_N commit -m x"                            allow

echo "open operation, owner check:"
GD="$(git -C "$REPO" rev-parse --git-dir)"
case "$GD" in /*) ;; *) GD="$REPO/$GD";; esac
# a rebase this session starts (single session lets it through) records the owner
probe "rebase start records owner"   "$ONE" "git -C $REPO_N rebase origin/main"                     allow sess-A
[ "$(cat "$GD/claude-op-owner" 2>/dev/null)" = "sess-A" ] && ok "owner file = sess-A" || bad "owner file not written: $(cat "$GD/claude-op-owner" 2>/dev/null)"
mkdir -p "$GD/rebase-merge"
probe "foreign rebase open: add"     "$TWO" "git -C $REPO_N add a.txt"                              block sess-B
probe "foreign rebase open: commit"  "$TWO" "git -C $REPO_N commit a.txt -m x"                      block sess-B
probe "foreign rebase open: continue" "$TWO" "git -C $REPO_N rebase --continue"                     block sess-B
probe "foreign rebase open: status"  "$TWO" "git -C $REPO_N status"                                 allow sess-B
probe "own rebase open: continue"    "$TWO" "git -C $REPO_N rebase --continue"                      allow sess-A
probe "own rebase open: add"         "$TWO" "git -C $REPO_N add a.txt"                              allow sess-A
probe "foreign rebase, marker"       "$TWO" "git -C $REPO_N rebase --abort  # MECHANISM-OK: fixture" allow sess-B
probe "foreign rebase, one session"  "$ONE" "git -C $REPO_N rebase --continue"                      allow sess-B
rmdir "$GD/rebase-merge"
probe "no operation: write passes"   "$TWO" "git -C $REPO_N add a.txt"                              allow sess-B
[ -e "$GD/claude-op-owner" ] && bad "owner file not cleared after the operation ended" || ok "owner file cleared"
# measured 2026-10-26 (Windows): the documented path "pull --rebase with the marker" followed by a status in the
# same command — the status call saw no operation yet (the hook runs before the command) and deleted the owner
# the pull had just recorded; the session's own `rebase --continue` was then refused as foreign
probe "marker pull --rebase; status"  "$TWO" "git -C $REPO_N pull --rebase; git -C $REPO_N status --short  # MECHANISM-OK: fixture" allow sess-A
[ "$(cat "$GD/claude-op-owner" 2>/dev/null)" = "sess-A" ] && ok "owner kept when a later call in the same command reads" || bad "owner dropped by a later call in the same command"
rm -f "$GD/claude-op-owner"
# 2026-12-07 (macOS instance, 6 of 7 such holds): a merge a session's own script started in its scratch clone records no
# owner; in a checkout private to THIS session it is this session's. A foreign owner, another session's scratchpad and
# the shared checkout still hold.
PSID="0f0e0d0c-0b0a-4908-8706-050403020100"   # the session id in $PRIV's scratchpad path
# --absolute-git-dir: on Windows `--git-dir` prints a DRIVE path (C:/...), the old `case /*` took it for a relative one and
# wrote MERGE_HEAD and the owner file under $PRIV/C:/... - the two "allow" cases passed vacuously, the two "block" cases failed
# (Windows review of 2.1.13, finding on #856, 100/102)
PGD="$(git -C "$PRIV" rev-parse --absolute-git-dir)"
rm -f "$PGD/claude-op-owner"   # the earlier "private worktree, rebase" probe recorded an owner here
git -C "$PRIV" rev-parse HEAD > "$PGD/MERGE_HEAD"
# the setup of the four cases below is real: a merge IS open there (a setup that silently did not happen makes "allow" pass for nothing)
git -C "$PRIV" rev-parse -q --verify MERGE_HEAD >/dev/null && ok "setup: a merge is open in the private worktree" || bad "setup: no merge is open in the private worktree ($PGD)"
probe "own scratch clone, merge open, no owner: commit" "$TWO" "git -C $PRIV_N commit -m x"         allow "$PSID"
probe "own scratch clone, merge open, no owner: add"    "$TWO" "git -C $PRIV_N add a.txt"           allow "$PSID"
probe "another session's scratchpad, merge open"        "$TWO" "git -C $PRIV_N commit -m x"         block sess-B
printf 'sess-B\n' > "$PGD/claude-op-owner"
probe "own scratch clone, foreign owner recorded"       "$TWO" "git -C $PRIV_N commit -m x"         block "$PSID"
rm -f "$PGD/claude-op-owner" "$PGD/MERGE_HEAD"
git -C "$REPO" rev-parse HEAD > "$GD/MERGE_HEAD"
probe "shared checkout, merge open, no owner"           "$TWO" "git -C $REPO_N add a.txt"           block sess-B
rm -f "$GD/MERGE_HEAD"
# 2026-12-22 (Windows instance, a review agent): `worktree add X && git -C X merge Y` in one command - X does not exist when
# the hook runs, no owner could be written, and the next call held the session's own merge as foreign.
NEW="$TMP/throwaway/wt"; NEW_N="$(native "$TMP")/throwaway/wt"; mkdir -p "$TMP/throwaway" "$TMP/.claude-state"
# two branches the worktree can really merge: MERGE_HEAD is written with their tips, as git does
for b in other foreign; do
  git -C "$REPO" branch "swcg-$b" "$(git -C "$REPO" -c user.name=fixture -c user.email=f@x commit-tree -m "$b" -p HEAD 'HEAD^{tree}')"
done
tip() { git -C "$REPO" rev-parse "$1"; }
probe "worktree add and merge in one command"            "$TWO" "git -C $REPO_N worktree add --detach $NEW_N && git -C $NEW_N merge --no-commit -m \"a note\" swcg-other" allow sess-A
git -C "$REPO" worktree add -q --detach "$NEW"; NGD="$(git -C "$NEW" rev-parse --absolute-git-dir)"
# review of #1200: the start was logged but refused by a later hook, or the folder was made again - somebody else's merge
tip swcg-foreign > "$NGD/MERGE_HEAD"
probe "  ... a merge of ANOTHER branch opened there holds" "$TWO" "git -C $NEW_N add a.txt"           block sess-A
{ tip swcg-other; tip swcg-foreign; } > "$NGD/MERGE_HEAD"
probe "  ... also when it takes in one more branch"        "$TWO" "git -C $NEW_N add a.txt"           block sess-A
rm -f "$NGD/MERGE_HEAD"; tip swcg-other > "$NGD/CHERRY_PICK_HEAD"
probe "  ... and a cherry-pick of the same commit"         "$TWO" "git -C $NEW_N add a.txt"           block sess-A
rm -f "$NGD/CHERRY_PICK_HEAD"; tip swcg-other > "$NGD/MERGE_HEAD"
probe "  ... another session's write there still holds"    "$TWO" "git -C $NEW_N add a.txt"           block sess-B
probe "  ... the session's own next call passes"           "$TWO" "git -C $NEW_N add a.txt"           allow sess-A
[ "$(cat "$NGD/claude-op-owner" 2>/dev/null)" = "sess-A" ] && ok "  ... and the owner is written down" || bad "owner not written after the first own call"
probe "  ... and the other session is still held"          "$TWO" "git -C $NEW_N add a.txt"           block sess-B
rm -f "$NGD/claude-op-owner"; touch -t 203001010000 "$NGD/MERGE_HEAD"
probe "a later merge there with no owner is held (control)" "$TWO" "git -C $NEW_N add a.txt"          block sess-A
rm -f "$NGD/MERGE_HEAD"; tip swcg-other > "$NGD/MERGE_HEAD"
printf '%s STARTS sess-B {"repo":"%s","sub":"merge","words":["swcg-other"]}\n' "$(node -p 'new Date().toISOString()')" "$NEW_N" >> "$TMP/.claude-state/shared-working-copy-guard.log"
probe "a peer's later start in the same place wins (control)" "$TWO" "git -C $NEW_N add a.txt"        block sess-A
# the value of an option names no commit (deep review of #1200): only swcg-other is taken in by these calls
rm -f "$NGD/claude-op-owner"
named() { # $1 what is really open there, $2 block|allow, $3... the git words
  local open="$1" want="$2"; shift 2; rm -f "$TMP/.claude-state/shared-working-copy-guard.log" "$NGD/claude-op-owner" "$NGD/MERGE_HEAD"
  git -C "$REPO" worktree remove --force "$NEW"
  probe "start: $*" "$TWO" "git -C $REPO_N worktree add --detach $NEW_N && git -C $NEW_N $*" allow sess-A
  git -C "$REPO" worktree add -q --detach "$NEW"; NGD="$(git -C "$NEW" rev-parse --absolute-git-dir)"
  if [ "${*#rebase}" != "$*" ]; then mkdir -p "$NGD/rebase-merge"; tip "$open" > "$NGD/rebase-merge/onto"; else tip "$open" > "$NGD/MERGE_HEAD"; fi
  probe "  ... with $open taken in" "$TWO" "git -C $NEW_N add a.txt" "$want" sess-A
}
for v in "-m swcg-foreign" "-qm swcg-foreign" "--into-name swcg-foreign" "-s ort -m swcg-foreign"; do
  named swcg-foreign block merge $v swcg-other
  named swcg-other allow merge $v swcg-other
done
named swcg-foreign block rebase swcg-other swcg-foreign
named swcg-other allow rebase swcg-other swcg-foreign
named swcg-other allow rebase --onto=swcg-other HEAD~1
named swcg-foreign block rebase --onto swcg-other swcg-foreign
git -C "$REPO" worktree remove --force "$NEW"
# the other operations, each really run by git into a conflict after the same one-command start
GF() { git -C "$NEW" -c user.name=fixture -c user.email=f@x "$@" >/dev/null 2>&1; }
git clone -q "$REPO" "$TMP/up"; git -C "$REPO" remote add swcgup "$(native "$TMP/up")"
git -C "$TMP/up" switch -q -c swcg-side; printf 'theirs\n' > "$TMP/up/a.txt"
git -C "$TMP/up" -c user.name=fixture -c user.email=f@x commit -qam side; git -C "$REPO" fetch -q swcgup
starts() { # $1 label, $2... the git words after -C <new checkout>
  local label="$1"; shift; rm -f "$TMP/.claude-state/shared-working-copy-guard.log"
  probe "$label in the command that creates the checkout" "$TWO" "git -C $REPO_N worktree add --detach $NEW_N && git -C $NEW_N $*" allow sess-A
  git -C "$REPO" worktree add -q --detach "$NEW"; printf 'ours\n' > "$NEW/a.txt"; GF commit -am ours
  GF "$@"; git -C "$NEW" status | grep -aqiE 'rebas|unmerged|cherry-pick|revert' || bad "$label: the fixture opened no operation"
  probe "  ... another session's write there holds"  "$TWO" "git -C $NEW_N add a.txt" block sess-B
  probe "  ... the session's own next call passes"   "$TWO" "git -C $NEW_N add a.txt" allow sess-A
  git -C "$REPO" worktree remove --force "$NEW"
}
starts "merge"       merge swcgup/swcg-side
starts "rebase"      rebase swcgup/swcg-side
starts "pull"        pull --no-rebase swcgup swcg-side
starts "pull rebase" pull --rebase swcgup swcg-side
starts "cherry-pick" cherry-pick swcgup/swcg-side
git -C "$REPO" remote remove swcgup
# PowerShell: an unquoted backslash is part of the path, not an escape. Elsewhere than on Windows a folder may carry one
# in its name, so the case runs on every platform.
psprobe() { # $1 name, $2 command, $3 block|allow, $4 session
  local out
  out=$(node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:"PowerShell",session_id:a[1],cwd:a[2],tool_input:{command:a[3]}}))' "$4" "$TMP_N" "$2" \
        | SHARED_COPY_FIXTURE_SESSIONS="$TWO" CLAUDE_PROJECT_DIR="$TMP_N" CLAUDE_CONFIG_DIR="$TMP_N/nocfg" node "$HELPER" 2>&1)
  case "$out" in *'"deny"'*) [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: $out" ;; *) [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block: $out" ;; esac
}
if command -v cygpath >/dev/null 2>&1; then BSL="$TMP/bsl/repo"; BSL_N="$(cygpath -w "$TMP")\\bsl\\repo"; else BSL="$TMP/bsl\\repo"; BSL_N="$BSL"; fi
mkdir -p "$TMP/bsl"; git clone -q "$REPO" "$BSL"
psprobe "PowerShell, backslash path: commit -a" "git -C $BSL_N commit -a -m x" block sess-A
psprobe "PowerShell, backslash path: commit by path (control)" "git -C $BSL_N commit a.txt -m x" allow sess-A
rm -f "$TMP/.claude-state/shared-working-copy-guard.log"
psprobe "PowerShell, backslash path: worktree add and merge" "git -C $BSL_N worktree add ${BSL_N}2; git -C ${BSL_N}2 merge other" allow sess-A
node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8");const c=JSON.parse(/STARTS \S+ (.+)/.exec(l)[1]);process.exit(c.repo===process.argv[2]?0:1)' "$TMP_N/.claude-state/shared-working-copy-guard.log" "${BSL_N}2" 2>/dev/null \
  && ok "  ... and the logged path is whole" || bad "logged path mangled: $(cat "$TMP/.claude-state/shared-working-copy-guard.log" 2>&1)"

echo "one session, uncommitted work in the checkout (2026-11-03):"
# measured: `git switch -c` ran in the operator's project checkout over their uncommitted settings — the guard held only
# with a second session. A HEAD move or a tree clear over changes this session did not commit is held either way.
probe "switch, clean checkout"         "$ONE" "git -C $REPO_N switch -c clean-branch"                  allow
printf 'theirs\n' > "$REPO/a.txt"; printf 'new\n' > "$REPO/untracked.txt"
probe "switch over uncommitted work"   "$ONE" "git -C $REPO_N switch -c over-work"                     block
probe "checkout -b over uncommitted"   "$ONE" "git -C $REPO_N checkout -b over-work"                   block
probe "stash over uncommitted"         "$ONE" "git -C $REPO_N stash"                                   block
probe "commit by path still passes"    "$ONE" "git -C $REPO_N commit a.txt -m x"                       allow
probe "marker opens it"                "$ONE" "git -C $REPO_N switch -c over-work  # MECHANISM-OK: fixture" allow
printf 'x\n' > "$PRIV/scratch.txt"
probe "own scratchpad worktree, dirty" "$ONE" "git -C $PRIV_N switch -c in-scratch"                    allow
git -C "$REPO" checkout -q -- a.txt; rm -f "$REPO/untracked.txt" "$PRIV/scratch.txt"

echo "busy tree (a run marked the checkout it reads, scripts/busy-tree.sh):"
# The incident (2026-11-23): a branch switch in a clone while a detached push lint read it. One session, own
# scratchpad worktree - no other rule of the guard holds there, so only the mark can.
BUSY_SH=$(fixture_find scripts/busy-tree.sh) || BUSY_SH=""
if [ -n "$BUSY_SH" ]; then
  (
    # the caller's own trap clears the mark, as in core-push-lint.sh (`trap '…; busy_tree_clear' EXIT`)
    . "$BUSY_SH"; trap 'touch "$TMP/caller-trap-ran"; busy_tree_clear' EXIT; busy_tree_mark "$PRIV" "core-push-lint fixture"
    probe "the incident: switch under a running lint"   "$ONE" "git -C $PRIV_N switch fixture-lookalike"       block
    probe "reset --hard under the run"                  "$ONE" "git -C $PRIV_N reset --hard"                   block
    probe "pull --ff-only under the run"                "$ONE" "git -C $PRIV_N pull --ff-only"                 block
    probe "file-level checkout under the run"           "$ONE" "git -C $PRIV_N checkout -- a.txt"              block
    probe "restore . under the run"                     "$ONE" "git -C $PRIV_N restore ."                      block
    probe "clean -fd under the run"                     "$ONE" "git -C $PRIV_N clean -fd"                      block
    probe "restore --staged changes no file"            "$ONE" "git -C $PRIV_N restore --staged a.txt"         allow
    probe "a new branch on the same commit (switch -c)" "$ONE" "git -C $PRIV_N switch -c side"                 allow
    # Windows review of #692, gaps 1, 2, 4: --worktree undoes the --staged exemption, a start point moves the files, -X before f
    probe "restore --staged --worktree rewrites files"  "$ONE" "git -C $PRIV_N restore --staged --worktree a.txt" block
    probe "a new branch on ANOTHER start point (switch -c n other)" "$ONE" "git -C $PRIV_N switch -c side fixture-lookalike" block
    probe "a new branch on another start point (checkout -b n other)" "$ONE" "git -C $PRIV_N checkout -b side fixture-lookalike" block
    probe "clean -Xdf under the run"                    "$ONE" "git -C $PRIV_N clean -Xdf"                     block
    # Windows review of #692, round two (2026-11-27): the branch name inside the option token, the start point the one positional
    probe "a new branch on another start point (switch --create=n other)" "$ONE" "git -C $PRIV_N switch --create=side fixture-lookalike" block
    probe "the same with --force-create=n other"        "$ONE" "git -C $PRIV_N switch --force-create=side fixture-lookalike" block
    probe "a new branch on the same commit (switch --create=n)" "$ONE" "git -C $PRIV_N switch --create=side"   allow
    # named follow-ups taken into the train: a forced checkout discards files without a positional; a marked
    # worktree removed from another checkout loses its files under the run
    probe "checkout -f under the run"                   "$ONE" "git -C $PRIV_N checkout -f"                    block
    probe "switch -c n --discard-changes under the run" "$ONE" "git -C $PRIV_N switch -c side --discard-changes" block
    probe "worktree remove of the marked worktree from the main checkout" "$ONE" "git -C $REPO_N worktree remove --force $PRIV_N" block
    # Windows review of #692, 2026-11-28: a relative target resolves against the folder git runs in, not the repo top
    mkdir -p "$REPO/sub"
    probe "worktree remove of the marked worktree by a path relative to a subfolder (-C)" "$ONE" "git -C $REPO_N/sub worktree remove --force ../../${PRIV#"$TMP"/}" block
    probe "the same from a subfolder the shell stands in" "$ONE" "git worktree remove --force ../../${PRIV#"$TMP"/}" block sess-A "$REPO_N/sub"
    # Windows review of #692, round one (reader gap, taken into the train 2026-11-28): the shell cd-ed into the marked
    # checkout in an earlier command, the call has no -C; the project dir is elsewhere
    probe "a bare switch where the shell stands in the marked checkout" "$ONE" "git switch fixture-lookalike" block sess-A "$PRIV_N"
    probe "a bare status there still passes"             "$ONE" "git status --short" allow sess-A "$PRIV_N"
    probe "worktree remove of an unmarked worktree"     "$ONE" "git -C $REPO_N worktree remove --force $(native "$PRIVW")-absent" allow
    probe "commit by path under the run"                "$ONE" "git -C $PRIV_N commit a.txt -m x"              allow
    probe "marker opens it"                             "$ONE" "git -C $PRIV_N switch fixture-lookalike  # MECHANISM-OK: fixture" allow
    probe "the sibling worktree is not busy"            "$ONE" "git -C $(native "$PRIVW") switch fixture-lookalike" allow
    touch -t 202601010000 "$BUSY_TREE_FILE"
    probe "a mark older than two hours counts no more"  "$ONE" "git -C $PRIV_N switch fixture-lookalike"       allow
    touch "$BUSY_TREE_FILE"
    # bad() sets fail in THIS subshell only - hand it out (Windows review of #692, 2026-11-28: six FAIL lines, exit 0)
    exit "$fail"
  ) || fail=1
  marks=$(ls "$(git -C "$PRIV" rev-parse --absolute-git-dir)/agent-busy" 2>/dev/null | wc -l | tr -d ' ')
  [ "$marks" = 0 ] && ok "the mark is gone when the run exits" || bad "a mark is left after the run: $marks"
  probe "after the run: the switch passes"              "$ONE" "git -C $PRIV_N switch fixture-lookalike"       allow
  [ -f "$TMP/caller-trap-ran" ] && ok "the caller's EXIT trap ran (busy-tree sets no trap of its own)" || bad "the caller's EXIT trap did not run"
  # both lint scripts put busy_tree_clear into their EXIT trap
  for s in core-push-lint.sh core-merge-lint.sh; do
    f=$(fixture_find "scripts/$s") && grep -q "trap .*busy_tree_clear.* EXIT" "$f" && ok "$s clears its mark on exit" || bad "$s: no busy_tree_clear in its EXIT trap"
  done
else
  echo "  --  scripts/busy-tree.sh not in this layout"
fi

echo "who works in the checkout (session registry + session-areas records), two sessions:"
# Incident 2026-12-08 (macOS instance): `git -C <brain>/core merge` refused while the only peer worked in docs/.
CFG="$TMP/cfg"; ALIVE="1001,1002"; mkdir -p "$CFG/sessions" "$TMP/.claude-state/session-areas"
AREAS="$TMP/.claude-state/session-areas"
NOW=$(node -e 'process.stdout.write(new Date().toISOString())')
reg() { # $1 pid, $2 session id, $3 cwd, $4 name
  printf '{"pid":%s,"sessionId":"%s","cwd":"%s","name":"%s"}\n' "$1" "$2" "$3" "$4" > "$CFG/sessions/$1.json"; }
rec() { printf '%s\n' "$2" > "$AREAS/$1.json"; }   # $1 session id, $2 record json
reg 1001 sess-A "$TMP_N" self; reg 1002 sess-B "$TMP_N/other" peer-b
probe "merge where no peer works"                     "$TWO" "git -C $REPO_N merge fixture-private"       allow
probe "switch where no peer works"                    "$TWO" "git -C $REPO_N switch fixture-private"      allow
probe "whole-index commit keeps the count rule"       "$TWO" "git -C $REPO_N commit -m x"                 block
probe "merge where no peer works, clean tree"         "$TWO" "git -C $REPO_N merge other"                 allow
probe "rebase where no peer works, clean tree"        "$TWO" "git -C $REPO_N rebase other"                allow
# Content review of #863 (Windows): a fast-forward merge over an unrelated dirty file exits 0 and moves HEAD, so the
# presence path that turned `shared` off must still hold every tree-moving call over uncommitted work.
printf 'theirs\n' > "$REPO/a.txt"
probe "merge where no peer works, uncommitted change"  "$TWO" "git -C $REPO_N merge other"                block
probe "rebase where no peer works, uncommitted change" "$TWO" "git -C $REPO_N rebase other"               block
git -C "$REPO" checkout -q -- a.txt
rec sess-B "{\"id\":\"sess-B\",\"areas\":{\"$REPO_N/docs\":{\"at\":\"$NOW\",\"root\":\"$REPO_N\",\"files\":[]}},\"claims\":[]}"
probe "merge where the peer wrote recently"           "$TWO" "git -C $REPO_N merge fixture-private"       block
[[ $LAST_OUT == *"peer-b (wrote in"* ]] && ok "the refusal names the peer and its write" || bad "peer not named: $LAST_OUT"
case "$LAST_OUT" in *'session-areas.cjs claim'*) ok "a peer that only wrote here: the refusal offers the claim that lifts it" ;; *) bad "the refusal lost the claim: $LAST_OUT" ;; esac
rec sess-B "{\"id\":\"sess-B\",\"areas\":{\"$REPO_N/docs\":{\"at\":\"2026-01-01T00:00:00Z\",\"root\":\"$REPO_N\",\"files\":[]}},\"claims\":[]}"
probe "a write older than the area TTL counts no more" "$TWO" "git -C $REPO_N merge fixture-private"      allow
rec sess-B "{\"id\":\"sess-B\",\"areas\":{\"$REPO_N/docs\":{\"at\":\"$NOW\",\"root\":\"$REPO_N\",\"files\":[]}},\"claims\":[]}"
rec sess-A "{\"id\":\"sess-A\",\"areas\":{},\"claims\":[{\"path\":\"$REPO_N\",\"file\":false,\"at\":\"$NOW\"}]}"
probe "own claim over a peer's mere write"            "$TWO" "git -C $REPO_N merge fixture-private"       allow
rec sess-B "{\"id\":\"sess-B\",\"areas\":{},\"claims\":[{\"path\":\"$REPO_N/docs\",\"file\":false,\"at\":\"$NOW\"}]}"
probe "own claim against a peer's claim inside"       "$TWO" "git -C $REPO_N merge fixture-private"       block
case "$LAST_OUT" in *'session-areas.cjs claim'*) bad "a claim is offered against a peer's own claim: $LAST_OUT" ;; *) ok "a peer's claim inside: no claim is offered, it would lift nothing" ;; esac
rm -f "$AREAS/sess-A.json" "$AREAS/sess-B.json"
reg 1002 sess-B "$REPO_N" peer-b
probe "merge where the peer's session folder is"      "$TWO" "git -C $REPO_N merge fixture-private"       block
reg 1002 sess-B "$TMP_N/other" peer-b; ALIVE="1001"
probe "a dead peer is no peer: registry names none, count rule" "$TWO" "git -C $REPO_N merge fixture-private" block
CFG=""; ALIVE=""

echo "fail-open:"
probe "not a git repo"               "$TWO" "git -C $TMP_N/nowhere commit -m x"                     allow
probe "broken json"                  "$TWO" ""                                                     allow

fixture_end
