#!/usr/bin/env bash
# covers: instance-key-gate instance_key pr-repo
# test-instance-key-gate.sh — a GitHub text an AI posts carries its instance key, or it is
# not sent; the reading side (instance_key.py) computes the SAME key. Both directions, no
# network: the gate only reads the command and the files it hands over.
#
# WHY (2026-10-11): one GitHub login carried two instances; the checks that decide whose move
# a PR is read the other machine's PR and its OK as their own and stayed silent.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/helpers/instance-key-gate.cjs"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/brain/.claude"

KEY="$(node -e 'console.log(require(process.argv[1]).keyFor("mac"))' "$(native "$GATE")")"
PYKEY="$(PYTHONPATH="$(native "$ROOT/scripts")" "$PY" -c 'import instance_key as k; print(k.key_for("mac"))')"
[ -n "$KEY" ] && [ "$KEY" = "$PYKEY" ] && ok "gate and reader compute the same key ($KEY)" || bad "key mismatch: js=$KEY py=$PYKEY"

# one settings file, one id: every form json_file.py reads, the gate reads too (review of #1274)
for form in utf-8 utf-8-sig utf-16 utf-16-be; do
  "$PY" -c 'import codecs,sys; f,p=sys.argv[1:]; b="{\"env\":{\"SHARED_MEMORY_SELF\":\"mac\"}}".encode(f); open(p,"wb").write((codecs.BOM_UTF16_BE if f=="utf-16-be" else b"")+b)' "$form" "$(native "$T/brain/.claude/settings.json")"
  js="$(env -u SHARED_MEMORY_SELF node -e 'process.stdout.write(require(process.argv[1]).selfId(process.argv[2]))' "$(native "$GATE")" "$(native "$T/brain")")"
  py="$(PYTHONPATH="$(native "$ROOT/scripts")" "$PY" -c 'import json_file,sys; print(json_file.load(sys.argv[1])["env"]["SHARED_MEMORY_SELF"])' "$(native "$T/brain/.claude/settings.json")" | tr -d '\r')"
  [ "$js" = mac ] && [ "$py" = mac ] && ok "settings in $form: gate and Python reader find the same id" || bad "settings in $form: js='$js' py='$py'"
done
rm -f "$T/brain/.claude/settings.json"

probe() { # $1 label, $2 command, $3 block|allow, [$4 SELF value, default mac]
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF="${4-mac}" node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:120}"
  else [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}

probe "comment without key" "gh pr comment 5 -R o/r --body \"OK to merge\"" block
# the hold points at the writer that fills the key (audit of the holds 2026-12-14, AA-16)
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr comment 5 -R o/r --body \"OK to merge\""}}' \
      | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1)
case "$out" in *"scripts/pr-form.cjs"*body*) ok "the key hold names the writer" ;; *) bad "the key hold names no writer" ;; esac
# review of #1075: the path is quoted, so a checkout under a path with a space pastes as one argument
case "$out" in *'node \"'*'pr-form.cjs\" body'*|*'node "'*'pr-form.cjs" body'*) ok "the writer's path is quoted" ;; *) bad "the writer's path is not quoted" ;; esac
probe "comment with own key" "gh pr comment 5 -R o/r --body \"OK <!-- instance-key: $KEY -->\"" allow
probe "comment with ANOTHER instance's key" "gh pr comment 5 -R o/r --body \"OK <!-- instance-key: 0123456789 -->\"" block
# 2026-12-07 (grandma3-suite #260): a key copied from another instance's comment next to our own
probe "comment with own AND another instance's key" "gh pr comment 5 -R o/r --body \"OK <!-- instance-key: 0123456789 --> <!-- instance-key: $KEY -->\"" block
# a trailing shell comment is never posted (Windows review of #1136)
probe "own key only in a trailing shell comment" "gh pr comment 5 -R o/r --body hi # <!-- instance-key: $KEY -->" block
probe "control: own key in the body, a comment behind it" "gh pr comment 5 -R o/r --body \"see #5 <!-- instance-key: $KEY -->\" # note" allow
probe "control: own key in a variable the body names" "B=\"x <!-- instance-key: $KEY -->\"; gh pr comment 5 -R o/r --body \"\$B\"" allow
probe "control: own key twice" "gh pr comment 5 -R o/r --body \"OK <!-- instance-key: $KEY --> <!-- instance-key: $KEY -->\"" allow
# what the shell runs is published too (2026-11-18, review of #615: a post through bash -c or $( ) skipped every text gate)
probe "comment without key, run through bash -c" "bash -c 'gh pr comment 5 -R o/r --body \"OK to merge\"'" block
probe "comment with own key, run through bash -c" "bash -c 'gh pr comment 5 -R o/r --body \"OK <!-- instance-key: $KEY -->\"'" allow
printf 'body\n<!-- instance-key: %s -->\n' "$KEY" > "$T/body.md"
probe "create with key in --body-file" "gh pr create --head x --title t --body-file $(native "$T/body.md")" allow
printf 'body without key\n' > "$T/nokey.md"
probe "create, --body-file without key" "gh pr create --head x --title t --body-file $(native "$T/nokey.md")" block
# `~` in --body-file: the shell expands it, so the gate must too — else the file stays unread and
# the key in it is never seen (2026-10-18, Windows instance). HOME points at the fixture.
HOME="$T" USERPROFILE="$T" probe "create, key in --body-file ~/<file>" "gh pr create --head x --title t --body-file ~/body.md" allow
# A Git Bash path (`/c/...`, `/tmp/...`): the shell reads it, node on Windows did not (2026-10-14).
# Elsewhere the POSIX path is the native one, so the case runs on every OS.
probe "create, key in --body-file as a POSIX path" "gh pr create --head x --title t --body-file $T/body.md" allow
# 2026-12-06: a relative --body-file after `cd <dir> &&` is read in <dir>, not in the hook's cwd (held although keyed)
mkdir -p "$T/wt/sub"; cp "$T/body.md" "$T/wt/kbody.md"; printf 'body without a key\n' > "$T/wt/nkbody.md"
probe "cd <dir> && create, keyed --body-file ../<file> relative to <dir>" "cd $(native "$T/wt/sub") && gh pr create --head x --title t --body-file ../kbody.md" allow
probe "cd <dir> && create, unkeyed --body-file ../<file> (control)" "cd $(native "$T/wt/sub") && gh pr create --head x --title t --body-file ../nkbody.md" block
# A variable in the path (2026-10-28, Windows instance of another brain: `--body-file "$S/x.md"` was
# read literally and the post blocked). Set in the same command, or in the environment.
G="g""h"
probe "key in --body-file \"\$S/<file>\", S set in the command" "S=$(native "$T"); $G pr comment 5 -R o/r --body-file \"\$S/body.md\"" allow
S2="$(native "$T")" probe "key in --body-file \"\${S2}/<file>\", S2 from the environment" "$G pr comment 5 -R o/r --body-file \"\${S2}/body.md\"" allow
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr comment 5 --body-file \\\"\$NOSUCHVAR/body.md\\\"\"}}" \
      | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1); rc=$?
[ "$rc" -eq 2 ] && case "$out" in *"write the path out"*) true ;; *) false ;; esac \
  && ok "unknown variable in the path blocks and says so" || bad "unknown variable: rc=$rc ${out:0:160}"
probe "issue comment without key" "gh issue comment 9 -R o/r --body hi" block
probe "review --approve without a body" "gh pr review 5 -R o/r --approve" block
probe "merge with a marker comment is not a post" "gh pr merge 5 -R o/r --squash # MECHANISM-OK: x" allow
probe "read-only gh is not a post" "gh pr view 5 -R o/r --json body" allow
# A message that QUOTES the post command is no post (2026-10-19: a plain commit was held).
G="g""h"
probe "commit message quoting the PR command is no post" "git commit -m \"check before $G pr create\"" allow
probe "the post after a ; is still found" "echo ok; $G pr comment 5 -R o/r --body hi" block
probe "key inside \$(cat <file>) is found" "$G pr comment 5 -R o/r --body \"\$(cat $(native "$T/body.md"))\"" allow
probe "a heredoc falls back to the whole line" "$G pr comment 5 -R o/r --body \"\$(cat <<'X'
hi
X
)\"" block
probe "no instance id: nothing to check" "gh pr comment 5 -R o/r --body hi" allow ""
# A local script the command runs is read one level deep (2026-11-12, both instances: posts made inside
# `bash <file>` went out unread - the gate saw only the outer command).
SC="$T/scripts"; mkdir -p "$SC"
printf '%s\n' '#!/usr/bin/env bash' "# don't forget the note" "$G pr comment \"\$1\" -R o/r --body \"fixed\"" > "$SC/nokey.sh"
printf '%s\n' '#!/usr/bin/env bash' "$G pr comment \"\$1\" -R o/r --body \"fixed <!-- instance-key: $KEY -->\"" > "$SC/key.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo nothing posted' > "$SC/quiet.sh"
printf '%s\n' '#!/usr/bin/env bash' "$G pr comment \"\$1\" -R o/r --body-file \"\$2\"" > "$SC/runtime.sh"
probe "a script run as bash <file> posting without the key" "bash $(native "$SC/nokey.sh") 5" block
probe "the same script with the key" "bash $(native "$SC/key.sh") 5" allow
probe "a script that posts nothing" "bash $(native "$SC/quiet.sh")" allow
probe "a script whose body file comes at run time" "bash $(native "$SC/runtime.sh") 5 body.md" allow
probe "a script the gate cannot read (variable path)" 'bash "$NOSUCHDIR/nokey.sh" 5' allow
# The core's own guard fixtures, as public-text-guard reads them (#614, operator 2026-11-18 "Ja, eng begrenzt"): their gh
# commands are probes against throw-away repos and a fake gh. Measured 2026-11-25 on the macOS instance: a hand run of
# scripts/test-public-text-guard.sh was refused here ("carries no instance key") after public-text-guard let it pass.
FX="$T/fxcore"; mkdir -p "$FX/scripts" "$FX/helpers"; : > "$FX/helpers/public-text-guard.cjs"
cp "$SC/nokey.sh" "$FX/scripts/test-guards.sh"; cp "$SC/nokey.sh" "$FX/scripts/test-public-text-guard.sh"; cp "$SC/nokey.sh" "$FX/scripts/test-other.sh"
cp -R "$FX" "$T/fxfake"; git init -q "$T/fxfake"; git -C "$T/fxfake" remote add origin https://github.com/o/pub.git
git init -q "$FX"; git -C "$FX" remote add origin https://github.com/arche-goah/agent-brain.git
probe "the core's guard fixture test-guards.sh is not read as posts" "bash $(native "$FX")/scripts/test-guards.sh" allow
probe "the core's guard fixture test-public-text-guard.sh is not read as posts" "bash $(native "$FX")/scripts/test-public-text-guard.sh" allow
probe "another script beside the guard is read (control)" "bash $(native "$FX")/scripts/test-other.sh 5" block
probe "the same layout in another repo is read (control)" "bash $(native "$T")/fxfake/scripts/test-guards.sh 5" block
# A heredoc makes a script unreadable as a whole; it is then read line by line (2026-11-25: one heredoc turned the JSON
# data "Bash(gh pr create*)" of scripts/test-template-drift.sh into a post, six refused runs).
printf '%s\n' '#!/usr/bin/env bash' 'cat > x.txt <<EOF' 'y' 'EOF' "printf '%s' '{\"allow\":[\"Bash(gh pr create*)\"]}' > t.json" > "$SC/heredoc-data.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat > x.txt <<EOF' 'y' 'EOF' "$G pr comment 5 -R o/r --body \"fixed\"" > "$SC/heredoc-post.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat > x.txt <<EOF' 'y' 'EOF' "$G pr comment 5 -R o/r --body \"line one" 'line two"' > "$SC/heredoc-multi.sh"
probe "a script with a heredoc whose gh text is only data" "bash $(native "$SC/heredoc-data.sh")" allow
probe "a script with a heredoc and a real post without the key (control)" "bash $(native "$SC/heredoc-post.sh")" block
probe "a multi-line post in a script with a heredoc (control)" "bash $(native "$SC/heredoc-multi.sh")" block
# Review of #680 (2026-11-26, Windows): a backticked gh call in a script's COMMENT line is no post (scripts/
# test-content-review-gate.sh was refused by hand), and a `gh \` continued onto the next line is one (it passed).
printf '%s\n' '#!/usr/bin/env bash' '# the gate reads `env -C <clone> gh pr create` as the create' 'echo ok' > "$SC/comment-tick.sh"
printf '%s\n' '#!/usr/bin/env bash' "$G \\" '  pr comment 5 -R o/r --body "fixed"' > "$SC/cont-post.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat > x.txt <<EOF' 'y' 'EOF' "$G \\" '  pr comment 5 -R o/r --body "fixed"' > "$SC/cont-heredoc.sh"
probe "a backticked gh call in a script's comment line is no post" "bash $(native "$SC/comment-tick.sh")" allow
probe "a gh post continued onto the next line (control)" "bash $(native "$SC/cont-post.sh")" block
probe "a continued gh post in a script with a heredoc (control)" "bash $(native "$SC/cont-heredoc.sh")" block
probe "a continued gh post in the command itself (control)" "$G \\
  pr comment 5 -R o/r --body fixed" block
# A gate fixture posts nothing, its post strings are test data (2026-11-28: test-guards.sh refused on both instances).
# The fixture convention is name AND `covers:` header; either one alone is no fixture.
printf '%s\n' '#!/usr/bin/env bash' '# covers: some-gate' "$G pr comment \"\$1\" -R o/r --body \"fixed\"" > "$SC/test-some-gate.sh"
printf '%s\n' '#!/usr/bin/env bash' "$G pr comment \"\$1\" -R o/r --body \"fixed\"" > "$SC/test-no-header.sh"
printf '%s\n' '#!/usr/bin/env bash' '# covers: some-gate' "$G pr comment \"\$1\" -R o/r --body \"fixed\"" > "$SC/post-review.sh"
probe "a gate fixture (test-*.sh with covers:) is no post" "bash $(native "$SC/test-some-gate.sh") 5" allow
probe "a test-*.sh without a covers: header is read" "bash $(native "$SC/test-no-header.sh") 5" block
probe "a covers: header on a script not named as a fixture is read" "bash $(native "$SC/post-review.sh") 5" block

# The block message names the exact line to add (an agent must not have to guess the key).
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr comment 5 --body hi"}}' \
      | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1)
case "$out" in *"<!-- instance-key: $KEY -->"*) ok "block message carries the exact marker" ;; *) bad "marker missing in: $out" ;; esac

# The id may come from the brain's settings env when the process env has none.
printf '{"env":{"SHARED_MEMORY_SELF":"mac, mac-alias"}}\n' > "$T/brain/.claude/settings.json"
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr comment 5 --body hi"}}' \
      | CLAUDE_PROJECT_DIR="$(native "$T/brain")" env -u SHARED_MEMORY_SELF node "$(native "$GATE")" 2>&1); rc=$?
[ "$rc" -eq 2 ] && case "$out" in *"$KEY"*) true ;; *) false ;; esac && ok "id read from settings env (first token)" || bad "settings env: rc=$rc $out"

# The PowerShell tool is the same channel on Windows (2026-10-16): same command, same verdict.
out=$(printf '%s' '{"tool_name":"PowerShell","tool_input":{"command":"gh pr comment 5 --body hi"}}'       | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1); rc=$?
[ "$rc" -eq 2 ] && case "$out" in *"instance-key"*) true ;; *) false ;; esac && ok "PowerShell write without the key blocks" || bad "PowerShell: rc=$rc $out"

# Every change declares its level (2026-10-19): `gh pr create` from a checkout whose changelog
# fragment lacks the field is held BEFORE the PR exists; other posts and repos without
# changelog.d/ are untouched.
lvprobe() { # $1 label, $2 checkout dir, $3 command, $4 block|allow; leaves the gate's words in $out
  local rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$2")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$3")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}"
  else [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}
CO="$T/checkout"; mkdir -p "$CO/changelog.d" "$CO/scripts"; git init -q "$CO"
printf '%s\n' '- **x.** (test: T0)' > "$CO/changelog.d/x.md"
lvprobe "pr create, fragment without level" "$CO/scripts" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "pr comment from the same checkout is no PR creation" "$CO" "gh pr comment 5 --body \"b <!-- instance-key: $KEY -->\"" allow
printf '%s\n' '- **x.** (test: T0) (level: writer; higher: design — not needed yet; debt: none)' > "$CO/changelog.d/x.md"
lvprobe "pr create, fragment with level" "$CO" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "pr create, level fine but no key" "$CO" "gh pr create --title t --body b" block
NOCL="$T/nocl"; mkdir -p "$NOCL"; git init -q "$NOCL"
lvprobe "pr create in a repo without changelog.d" "$NOCL" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# --repo names another repo than the checkout the create runs in (measured 2026-11-03: a create
# from the brain folder for the core's branch saw no fragment and passed; CI went red after).
git -C "$CO" remote add origin https://github.com/o/core.git
printf '%s\n' '- **x.** (test: T0)' > "$CO/changelog.d/x.md"
lvprobe "pr create --repo for a repo this checkout is not" "$NOCL" "gh pr create -R o/core --head b --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "pr create via env -C in the PR's checkout sees its fragment" "$NOCL" "env -C $(native "$CO") gh pr create -R o/core --head b --title t --body \"b <!-- instance-key: $KEY -->\"" block
printf '%s\n' '- **x.** (test: T0) (level: writer; higher: design — not needed yet; debt: none)' > "$CO/changelog.d/x.md"
lvprobe "negative control: env -C in the PR's checkout, fragment fine" "$NOCL" "env -C $(native "$CO") gh pr create --repo o/core --head b --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# A shell variable in the -C path reaches the hook unexpanded (2026-11-06, Windows instance):
# the gate names that case instead of judging the session folder's checkout.
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$NOCL")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' 'env -C "$W/core-post" gh pr create --repo o/core --head b --title t --body "b <!-- instance-key: '"$KEY"' -->"')}}" \
      | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac node "$(native "$GATE")" 2>&1); rc=$?
[ "$rc" -eq 2 ] && [[ "$out" == *"is a shell variable"* ]] && ok "env -C with a shell variable is named as such" || bad "env -C \$W: rc=$rc ${out:0:160}"
lvprobe "negative control: --repo matching the checkout's origin" "$CO" "gh pr create --repo=o/core --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# A fork clone: origin is the fork, upstream the target (2026-12-19, Windows instance: a pin PR held twice as "not that
# repo", in a repo without changelog.d). Every remote counts; the level is still asked where there are fragments.
FK="$T/fork"; git init -q -b main "$FK"; git -C "$FK" remote add origin https://github.com/me/market.git
git -C "$FK" remote add upstream git@github.com:o/market.git
lvprobe "fork clone, target is the upstream remote, no changelog.d" "$FK" "gh pr create -R o/market --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "fork clone, -R with the host in front" "$FK" "gh pr create -R github.com/o/market --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "fork clone, a target that is none of its remotes" "$FK" "gh pr create -R o/other --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "a remote whose owner only ends like the target's" "$FK" "gh pr create -R e/market --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" block
git -C "$FK" -c user.email=t@t -c user.name=t commit -q --allow-empty -m old; git -C "$FK" update-ref refs/remotes/origin/main HEAD
mkdir -p "$FK/changelog.d"; printf '%s\n' '- **theirs.** (test: T0)' > "$FK/changelog.d/theirs.md"
git -C "$FK" add -A; git -C "$FK" -c user.email=t@t -c user.name=t commit -qm upstream
git -C "$FK" update-ref refs/remotes/upstream/main HEAD; git -C "$FK" checkout -q -b b
printf '%s\n' '- **mine.** (test: T0) (level: writer; higher: design — not needed yet; debt: none)' > "$FK/changelog.d/mine.md"
lvprobe "fork behind upstream: a fragment already on the upstream base does not hold" "$FK" "gh pr create -R o/market --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "the same with --base main" "$FK" "gh pr create -R o/market --base main --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" allow
printf '%s\n' '- **mine.** (test: T0)' > "$FK/changelog.d/mine.md"
lvprobe "negative control: the fork PR's own fragment without a level blocks" "$FK" "gh pr create -R o/market --head me:b --title t --body \"b <!-- instance-key: $KEY -->\"" block
# The branch the PR carries (second review of #1133): `--head` names one this checkout has while it stands on another.
gc() { git -C "$FK" -c user.email=t@t -c user.name=t "$@"; }
rm "$FK/changelog.d/mine.md"
for k in bad good; do
  gc checkout -q -b "$k" upstream/main
  [ "$k" = bad ] && l='' || l=' (level: writer; higher: design — not needed yet; debt: none)'
  printf '%s\n' "- **$k.** (test: T0)$l" > "$FK/changelog.d/$k.md"; gc add -A; gc commit -qm "$k"
done
gc checkout -q main
lvprobe "--head names a branch with a fragment without level, the checkout stands on main" "$FK" "gh pr create -R o/market --head me:bad --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "--head names a branch with a good fragment" "$FK" "gh pr create -R o/market --head=good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
printf '%s\n' '- **stray.** (test: T0)' > "$FK/changelog.d/stray.md"
lvprobe "--head names another branch: a stray file of the checkout is not the PR's" "$FK" "gh pr create -R o/market -H good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "--head names a branch this checkout does not know: the checkout is read" "$FK" "gh pr create -R o/market --head me:gone --title t --body \"b <!-- instance-key: $KEY -->\"" block
rm "$FK/changelog.d/stray.md"
# gh opens the PR from the remote branch, so its remote-tracking ref counts before the local branch (Windows review of
# #1136): a worktree that pushes HEAD:refs/heads/<b> leaves the shared local branch one commit behind the pushed tip.
gc branch -q feat good; gc checkout -q --detach good
printf '%s\n' '- **pushed.** (test: T0)' > "$FK/changelog.d/pushed.md"; gc add -A; gc commit -qm pushed; TIP="$(gc rev-parse HEAD)"
gc update-ref refs/remotes/upstream/feat "$TIP"
lvprobe "detached at the pushed tip (bad), the local branch one behind (clean)" "$FK" "gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
gc checkout -q feat
lvprobe "standing on the clean local branch, the pushed one is bad" "$FK" "gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
case "$out" in *"read at refs/remotes/upstream/feat"*) ok "the hold names the ref it read" ;; *) bad "the hold does not name the ref: ${out:0:300}" ;; esac
gc checkout -q main; gc branch -q -f feat "$TIP"; gc update-ref refs/remotes/upstream/feat good
lvprobe "mirror: the pushed branch is clean, the local one has an unpushed bad fragment" "$FK" "gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# deep read of #1136: the command pushes first, so the remote-tracking ref shows the state before its own push
lvprobe "the same with a push in front: the PR carries the bad fragment" "$FK" "git push upstream feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "control: the push comes after the create" "$FK" "gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\" && git push" allow
lvprobe "control: a commit message that says push" "$FK" "git commit -m push; gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "control: a push in another clone" "$FK" "git -C '$(native "$NOCL")' push && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "<src>:<branch> pushed in front: the commit it names is read, not the local branch" "$FK" "git push upstream good:refs/heads/feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
gc branch -q -f feat good; gc update-ref refs/remotes/upstream/feat "$TIP"
lvprobe "a push in front that repairs the bad fragment" "$FK" "git -c push.default=current push -u upstream feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "the pushed commit is bad, the local branch clean" "$FK" "git push upstream +$TIP:feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
gc update-ref refs/remotes/upstream/feat good
# Windows review of #1136: a push that does not put feat on upstream leaves the PR as it was - standing on main, the pushed
# feat bad, the local one clean
gc branch -q -f feat good; gc update-ref refs/remotes/upstream/feat "$TIP"
lvprobe "push of another branch" "$FK" "git push upstream main && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "push without a refspec from main" "$FK" "git push && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "dry run" "$FK" "git push --dry-run upstream feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "dry run, short and joined" "$FK" "git push -un upstream feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "feat under another name" "$FK" "git push upstream feat:other && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "push to another remote" "$FK" "git push origin feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "push of tags" "$FK" "git push --tags upstream && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "push of HEAD from main" "$FK" "git push upstream HEAD && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "control: --all takes feat along" "$FK" "git push --all upstream && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "control: --tags beside a refspec" "$FK" "git push --tags upstream feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "control: refs/heads/feat by its full name" "$FK" "git push -o ci.skip upstream refs/heads/feat && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
gc branch -q -f feat "$TIP"; gc update-ref refs/remotes/upstream/feat good
lvprobe "mirror: another branch pushed, the unpushed bad commit is not in the PR" "$FK" "git push upstream main && gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
gc branch -q -f feat good
# <user>:<branch> is the branch on that user's remote, not the one of the same name on the target
gc branch -q -f feat good; gc update-ref refs/remotes/origin/feat "$TIP"
lvprobe "me:feat is bad on my remote, clean on the target and locally" "$FK" "gh pr create -R o/market --head me:feat --title t --body \"b <!-- instance-key: $KEY -->\"" block
lvprobe "the same without the user: the target's branch is read" "$FK" "gh pr create -R o/market --head feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
gc update-ref refs/remotes/upstream/feat "$TIP"
lvprobe "a user no remote belongs to: the local branch is read" "$FK" "gh pr create -R o/market --head you:feat --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# Every address form gh and git take, through the one reader (pr-repo.cjs slug)
lvprobe "-R as a URL" "$FK" "gh pr create -R https://github.com/o/market.git --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "-R in the scp form" "$FK" "gh pr create -R git@github.com:o/market --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
git -C "$FK" remote set-url upstream https://github.com/o/market/
lvprobe "a remote address with a slash at its end" "$FK" "gh pr create -R o/market --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
git -C "$FK" remote set-url upstream "$T/a b/o/market"
lvprobe "a remote that is a local path with a space" "$FK" "gh pr create -R o/market --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
lvprobe "the same remote, another target" "$FK" "gh pr create -R o/other --head good --title t --body \"b <!-- instance-key: $KEY -->\"" block
# The target's default branch, where it is not main; and origin before another remote of the same repo
git -C "$FK" update-ref refs/remotes/upstream/master refs/remotes/upstream/main; git -C "$FK" update-ref -d refs/remotes/upstream/main
lvprobe "the target's default branch is master" "$FK" "gh pr create -R o/market --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
git -C "$FK" remote add aaa https://github.com/o/market.git; git -C "$FK" remote set-url origin https://github.com/o/market.git
git -C "$FK" update-ref refs/remotes/origin/main refs/remotes/upstream/master
lvprobe "two remotes are the target: the base is read on origin" "$FK" "gh pr create -R o/market --head good --title t --body \"b <!-- instance-key: $KEY -->\"" allow
# A core PR opened from the brain folder with its branch named (2026-12-29, 56 of 101 holds since 12-14): the submodule's
# clone holds the branch, its fragments are read there; a branch it does not know and another repo keep the hold.
BR="$T/subbrain"; git init -q -b main "$BR"; git -C "$BR" remote add origin https://github.com/o/brain.git
printf '[submodule "core"]\n\tpath = core\n\turl = https://github.com/o/core.git\n' > "$BR/.gitmodules"
SC="$BR/core"; git init -q -b main "$SC"; git -C "$SC" remote add origin https://github.com/o/core.git; mkdir "$SC/changelog.d"
sc() { git -C "$SC" -c user.email=t@t -c user.name=t "$@"; }
sc commit -q --allow-empty -m base; sc update-ref refs/remotes/origin/main HEAD
printf '%s\n' '- **f.** (test: T0) (level: writer; higher: design — not needed yet; debt: none)' > "$SC/changelog.d/f.md"
sc add -A; sc commit -qm good; sc update-ref refs/remotes/origin/good HEAD
printf '%s\n' '- **f.** (test: T0)' > "$SC/changelog.d/f.md"; sc commit -qam bad; sc update-ref refs/remotes/origin/bad HEAD
sc reset -q --hard refs/remotes/origin/main
subpr() { lvprobe "$1" "$BR" "gh pr create -R $2 --base main $3 --title t --body \"b <!-- instance-key: $KEY -->\"" "$4"; }
subpr "a core PR from the brain folder, fragment on the named branch fine," o/core "--head good" allow
subpr "a core PR from the brain folder, fragment on the named branch without level," o/core "--head bad" block
case "$out" in *"read at refs/remotes/origin/bad"*) ok "the hold names the submodule's ref" ;; *) bad "the hold does not name the ref: ${out:0:300}" ;; esac
subpr "a branch the submodule does not know" o/core "--head nowhere" block
subpr "no branch named" o/core "" block
subpr "a repo that is no submodule here" o/suite "--head good" block
# The PR's own fragments, not the base's (2026-11-06, macOS instance, pin v2.1.3: a one-file suite PR
# was held for eleven fragments already on the suite's main). Base = origin/HEAD, else origin/main.
SU="$T/suite"; git init -q -b main "$SU"; mkdir -p "$SU/changelog.d"
printf '%s\n' '- **old.** (test: T0) (level: reader — the text the reader gets)' > "$SU/changelog.d/old.md"
git -C "$SU" add -A; git -C "$SU" -c user.email=t@t -c user.name=t commit -qm base
# The base as a remote-tracking ref, no push (a machine's own pre-push hook must not decide a fixture).
git -C "$SU" remote add origin https://github.com/o/suite.git; git -C "$SU" update-ref refs/remotes/origin/main HEAD
git -C "$SU" checkout -q -b feat
printf '%s\n' '- **new.** (test: T0) (level: writer; higher: design — not needed yet; debt: none)' > "$SU/changelog.d/new.md"
git -C "$SU" add -A; git -C "$SU" -c user.email=t@t -c user.name=t commit -qm new
lvprobe "a malformed fragment already on the base does not hold the PR" "$SU" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" allow
printf '%s\n' '- **bad.** (test: T0)' > "$SU/changelog.d/bad.md"
lvprobe "negative control: an untracked malformed fragment of the PR blocks" "$SU" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" block
rm "$SU/changelog.d/bad.md"
printf '%s\n' '- **new.** (test: T0)' > "$SU/changelog.d/new.md"
git -C "$SU" -c user.email=t@t -c user.name=t commit -qam bad
lvprobe "negative control: a committed malformed fragment of the PR blocks" "$SU" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" block
# git quotes a non-ASCII path by default, and the quoted name does not end in .md (Windows review of #1136)
git -C "$SU" checkout -q -b accent origin/main
printf '%s\n' '- **accent.** (test: T0)' > "$SU/changelog.d/$(printf 'fix-\303\251').md"
lvprobe "an untracked malformed fragment with a non-ASCII name blocks" "$SU" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" block
git -C "$SU" add -A; git -C "$SU" -c user.email=t@t -c user.name=t commit -qm accent
lvprobe "the same committed" "$SU" "gh pr create --title t --body \"b <!-- instance-key: $KEY -->\"" block
git -C "$SU" checkout -q main
lvprobe "the same through --head" "$SU" "gh pr create --head accent --title t --body \"b <!-- instance-key: $KEY -->\"" block

# A commit the text points at must be on the remote (2026-11-12, macOS instance: nine comments named
# a train commit that was only local; the Windows instance got 422 "No commit found"). gh is a node
# stand-in (INSTANCE_KEY_GATE_GH): FAKE_GH=missing answers 422, pushed answers, offline cannot connect.
printf '%s\n' "const a = process.argv.find((x) => x.startsWith('repos/')) || ''; const sha = a.split('/').pop();" \
  "const m = process.env.FAKE_GH || 'missing';" \
  "if (m === 'offline') { process.stderr.write('error connecting to api.github.com\n'); process.exit(1); }" \
  "if (m === 'pushed') { console.log(sha); process.exit(0); }" \
  "if (m === 'slow') Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5000);" \
  "process.stderr.write('gh: No commit found for SHA: ' + sha + ' (HTTP 422)\n'); process.exit(1);" > "$T/gh.cjs"
shaprobe() { # $1 label, $2 cwd, $3 body file, $4 block|allow, [$5 SELF, default mac]; prints the gate's stderr into $SHAOUT
  local rc
  SHAOUT=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$2")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "gh pr comment 5 -R o/r --body-file $(native "$3")")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF="${5-mac}" INSTANCE_KEY_GATE_GH="$(native "$T/gh.cjs")" node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${SHAOUT:0:160}"
  else [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}
# Held is only a commit of a local checkout that no remote branch of it contains (review 2026-11-13,
# Windows instance: a 422 also comes for another repo's sha and for a 10-hex instance key). Full
# 40-character shas, so the pointer rule (a letter and a digit) holds in every run.
mkcommit() { GIT_AUTHOR_DATE=2026-11-12T00:00:00Z GIT_COMMITTER_DATE=2026-11-12T00:00:00Z git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "$2"; git -C "$1" rev-parse HEAD; }
RC="$T/rc"; git init -q -b main "$RC"; git -C "$RC" remote add origin https://github.com/o/r.git
PUSHED="$(mkcommit "$RC" pushed)"; git -C "$RC" update-ref refs/remotes/origin/main HEAD
LOCAL="$(mkcommit "$RC" local)"
LOCAL2="$(mkcommit "$RC" local2)"
OTHER="$T/other"; git init -q -b main "$OTHER"; FOREIGN="$(mkcommit "$OTHER" foreign)"
printf 'fixed in the train at `%s`\n<!-- instance-key: %s -->\n' "$LOCAL" "$KEY" > "$T/sha.md"
FAKE_GH=missing shaprobe "a local-only commit the remote does not have" "$RC" "$T/sha.md" block
case "$SHAOUT" in *"$LOCAL"*"Push first, then post"*) ok "block message names the sha and says push first" ;; *) bad "sha message: ${SHAOUT:0:200}" ;; esac
FAKE_GH=pushed shaprobe "a local commit the API answers" "$RC" "$T/sha.md" allow
FAKE_GH=offline shaprobe "no network" "$RC" "$T/sha.md" allow
case "$SHAOUT" in *"not readable for $LOCAL"*) ok "no network says so on stderr" ;; *) bad "offline line missing: ${SHAOUT:0:200}" ;; esac
FAKE_GH=missing shaprobe "without an instance id the pointer still holds" "$RC" "$T/sha.md" block ""
printf 'fixed at `%s`\n<!-- instance-key: %s -->\n' "$PUSHED" "$KEY" > "$T/rc-pushed.md"
FAKE_GH=missing shaprobe "a sha on a remote branch of the checkout (API says 422)" "$RC" "$T/rc-pushed.md" allow
printf 'the other instance is `181fb5d93f`\n<!-- instance-key: %s -->\n' "$KEY" > "$T/key.md"
FAKE_GH=missing shaprobe "a backticked 10-hex instance key (API says 422)" "$RC" "$T/key.md" allow
printf 'the suite head is `%s`\n<!-- instance-key: %s -->\n' "$FOREIGN" "$KEY" > "$T/foreign.md"
FAKE_GH=missing shaprobe "a commit of another repo (API says 422)" "$RC" "$T/foreign.md" allow
FAKE_GH=missing shaprobe "a sha outside any checkout (cwd no repo)" "$T" "$T/sha.md" allow
# #514 review (2026-11-17): posted from a brain's root, whose origin is the brain - the core commit lives in the
# submodule core/ (.gitmodules url = the target repo); a local-only core commit must still be held.
SB="$T/sbrain"; git init -q -b main "$SB"; git -C "$SB" remote add origin https://github.com/o/brain.git
cp -R "$RC" "$SB/core"
printf '[submodule "core"]\n\tpath = core\n\turl = https://github.com/o/r.git\n' > "$SB/.gitmodules"
FAKE_GH=missing shaprobe "a local-only commit of the brain's core submodule, posted from the brain root" "$SB" "$T/sha.md" block
printf '[submodule "core"]\n\tpath = core\n\turl = https://github.com/o/other.git\n' > "$SB/.gitmodules"
FAKE_GH=missing shaprobe "control: a submodule of another repo is no checkout of the target" "$SB" "$T/sha.md" allow
printf 'see https://github.com/o/r/commit/`%s` and [x](https://github.com/o/r/blob/%s/a.md)\n<!-- instance-key: %s -->\n' "$LOCAL" "$LOCAL" "$KEY" > "$T/url.md"
FAKE_GH=missing shaprobe "hex inside a URL" "$RC" "$T/url.md" allow
printf 'measured on `20261112`, word `defaced`, not hex `4a560fz`\n<!-- instance-key: %s -->\n' "$KEY" > "$T/num.md"
FAKE_GH=missing shaprobe "a plain number, a hex-letter word, a non-hex word" "$RC" "$T/num.md" allow
# One API budget for all shas; the first timeout ends the asking (the hook's own 10 s timeout blocks).
printf 'at `%s` and `%s`\n<!-- instance-key: %s -->\n' "$LOCAL" "$LOCAL2" "$KEY" > "$T/two.md"
t0=$(date +%s)
FAKE_GH=slow shaprobe "a hanging network, two local shas" "$RC" "$T/two.md" allow
dt=$(( $(date +%s) - t0 ))
# Whole-second clock, a 3 s budget plus node start and git reads: `-lt 4` left under a second and failed one run in
# three at the train head (2.1.6, measured on macOS). What must hold is the hook's own 10 s timeout, far off.
[ "$dt" -lt 6 ] && ok "a hanging network ends within the budget (${dt} s)" || bad "a hanging network took ${dt} s"
case "$SHAOUT" in *"did not answer within"*) ok "the timeout says so on stderr" ;; *) bad "timeout line missing: ${SHAOUT:0:200}" ;; esac

[ "$fail" -eq 0 ] && echo "test-instance-key-gate: all checks passed"
exit "$fail"
