#!/usr/bin/env bash
# covers: git_sandbox
# Fixture for scripts/git_sandbox.py — both directions.
# The planted case is the incident (2026-10-14): a host whose GLOBAL core.hooksPath carries a
# pre-commit that refuses the commit. Under it, every python fixture that commits in a temp
# repo must still pass — the host's hook never reaches the fixture repo. The negative control
# proves the hook is really reached without the helper: a plain commit under the same global
# config must fail. A third check: the helper is a no-op for LOCAL config, so a repo that sets
# its own hooksPath still runs that hook.
# Usage: bash scripts/test-git-sandbox.sh (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
# A path git reads from DATA (the config file) goes through cygpath on Windows (os-traps OS-3).
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }

mkdir -p "$T/hooks"
printf '#!/bin/sh\necho "host hook refuses" >&2\nexit 1\n' > "$T/hooks/pre-commit"
chmod +x "$T/hooks/pre-commit"
printf '[user]\n\tname = host\n\temail = host@example.invalid\n[core]\n\thooksPath = %s\n' \
  "$(nat "$T/hooks")" > "$T/gitconfig"
export GIT_CONFIG_GLOBAL="$(nat "$T/gitconfig")" GIT_CONFIG_NOSYSTEM=1
unset GIT_SANDBOX

# --- negative control: without the helper the host hook IS reached -------------------------
git init -q "$T/plain"
: > "$T/plain/f"
git -C "$T/plain" add f
if git -C "$T/plain" commit -qm c >/dev/null 2>&1; then
  bad "negative control: the refusing host hook must block a plain commit (it did not run)"
else
  ok "negative control: the refusing host hook blocks a plain commit"
fi

# --- the helper alone: a commit under the same global config goes through ------------------
git init -q "$T/boxed"
: > "$T/boxed/f"
git -C "$T/boxed" add f
if "$PY" -c "import sys; sys.path.insert(0, sys.argv[1]); import git_sandbox, subprocess
subprocess.run(['git', '-C', sys.argv[2], 'commit', '-qm', 'c'], check=True)" "$HERE" "$T/boxed" \
   >/dev/null 2>&1; then
  ok "helper: the same commit passes once the process is isolated"
else
  bad "helper: the commit still met the host hook"
fi

# --- local config stays: a repo's OWN hooksPath still runs ---------------------------------
git init -q "$T/own"
mkdir -p "$T/own/.githooks"
printf '#!/bin/sh\nexit 1\n' > "$T/own/.githooks/pre-commit"
chmod +x "$T/own/.githooks/pre-commit"
git -C "$T/own" config core.hooksPath .githooks
: > "$T/own/f"
git -C "$T/own" add f
if "$PY" -c "import sys; sys.path.insert(0, sys.argv[1]); import git_sandbox, subprocess
subprocess.run(['git', '-C', sys.argv[2], 'commit', '-qm', 'c'], check=True)" "$HERE" "$T/own" \
   >/dev/null 2>&1; then
  bad "local config: the repo's own hook must still run under the helper"
else
  ok "local config: the repo's own hook still runs under the helper"
fi

# --- the planted case: every committing python fixture passes under the hostile host -------
for t in shared-memory-audience-test shared-memory-index-test shared-memory-lint-test \
         shared-memory-post-test staged-names-test device-status-test; do
  if "$PY" "$HERE/$t.py" >/dev/null 2>&1; then
    ok "planted: $t passes under a global hooksPath that refuses every commit"
  else
    bad "planted: $t fails under a global hooksPath that refuses every commit"
  fi
done

# --- no sign-in window (2026-11-03): an editor's GIT_ASKPASS never reaches a fixture ---------
got="$(GIT_ASKPASS=/editor/askpass.sh "$PY" -c "import sys; sys.path.insert(0, sys.argv[1]); import git_sandbox, os
print(os.environ.get('GIT_ASKPASS'), os.environ.get('GIT_TERMINAL_PROMPT'))" "$HERE")"
[ "$got" = "true 0" ] && ok "helper: an inherited GIT_ASKPASS is replaced, no prompt" || bad "helper: askpass/prompt left as '$got'"
# Class guard: every non-interactive git call that turns the terminal prompt off also turns askpass
# off (GIT_TERMINAL_PROMPT=0 alone still runs an askpass program — Cursor opened a GitHub sign-in).
lone="$(grep -rnE 'GIT_TERMINAL_PROMPT=0' "$HERE/../helpers" "$HERE/../scripts" --include='*.sh' --include=pre-commit \
  | grep -av 'GIT_ASKPASS' | grep -avE '^[^:]+:[0-9]+:\s*#|test-git-sandbox\.sh' || true)"
[ -z "$lone" ] && ok "every GIT_TERMINAL_PROMPT=0 call also sets GIT_ASKPASS" || bad "prompt off but askpass on: $lone"

# Class guard (2026-11-03): a fetch that runs unattended (watchers, the bootup check, the pre-commit background fetch) leaves
# FETCH_HEAD alone — measured: FETCH_HEAD held the main line twice and the operator-side `git pull --ff-only` failed with
# "Cannot fast-forward to multiple branches" while the shared-memory watch fetched the same repo every 30 s.
bg="$(grep -anE 'git[^|;]* fetch' "$HERE/collab-watch.sh" "$HERE/shared-memory-watch.sh" "$HERE/../helpers/shared-memory-check.sh" \
  "$HERE/../helpers/git-hooks/pre-commit" | grep -av -- '--no-write-fetch-head' | grep -avE '^[^:]+:[0-9]+:\s*#' || true)"
[ -z "$bg" ] && ok "every unattended fetch leaves FETCH_HEAD alone" || bad "unattended fetch writes FETCH_HEAD: $bg"

# Class guard (2026-11-15): a shell fixture that really runs `git ... push` into a temp remote sources git-sandbox.sh (or sets
# GIT_CONFIG_GLOBAL itself). Measured on a Windows machine that wires the core hooks globally: the pre-push guard refused every
# push to main, the sandbox remote stayed empty and the fixtures failed far from the cause (or passed on nothing). Quoted text
# (a printf of a settings file, a transcript line) is stripped first, so only a command that runs counts.
unsb=""
for f in "$HERE"/*test*.sh; do
  [ "$f" = "$HERE/test-git-sandbox.sh" ] && continue
  sed -E "s/\"[^\"]*\"|'[^']*'//g" "$f" | grep -aE '^[[:space:]]*#' -v \
    | grep -aqE '(^|[;&]|then|do)[[:space:]]*(git|git_|git_q|g)[[:space:]][^#]*[[:space:]]push([[:space:]]|$)' || continue
  grep -aqE 'git-sandbox\.sh|GIT_CONFIG_GLOBAL' "$f" || unsb="$unsb $(basename "$f")"
done
[ -z "$unsb" ] && ok "every fixture that pushes isolates its git config" || bad "pushes without git-sandbox.sh or GIT_CONFIG_GLOBAL:$unsb"

# Same class, python half (2026-11-15, macOS review of the PR): a `*test*.py` fixture that runs a git call with "push" as an
# ARGUMENT (`git(wt, "push", ...)`, `["git", "-C", d, "push"]`) imports git_sandbox (or sets GIT_CONFIG_GLOBAL). Unlike the shell scan,
# string literals stay (the word IS a literal); instead only a git-call shape counts and comment lines are dropped, so "push" as
# prose or as a settings rule (`"Bash(git push origin main)"`) is no hit. Limits: a text scan — a push whose argument list is built
# in a variable, or a helper not named like git, is not seen; a docstring line shaped like a call would be a false hit.
unsbp=""
for f in "$HERE"/*test*.py; do
  grep -aE '^[[:space:]]*#' -v "$f" \
    | grep -aqE '([A-Za-z_]*git[A-Za-z_]*\(([^()]*,)?[[:space:]]*["'"'"']push["'"'"']|["'"'"']git["'"'"'][^]]*["'"'"']push["'"'"'])' || continue
  grep -aqE 'import git_sandbox|GIT_CONFIG_GLOBAL' "$f" || unsbp="$unsbp $(basename "$f")"
done
[ -z "$unsbp" ] && ok "every python fixture that pushes isolates its git config" || bad "python pushes without git_sandbox or GIT_CONFIG_GLOBAL:$unsbp"

# Inherited repo variables (2026-12-12): a fixture run from a git hook got the hook's GIT_DIR, and its `git -C <temp>` commits
# landed in the outer repo (eight on core's local main). Both helpers drop them; the control shows git really follows GIT_DIR.
git init -q "$T/outer"; git -C "$T/outer" -c core.hooksPath=/dev/null commit -q --allow-empty -m outer
git init -q "$T/inner"
GIT_DIR="$T/outer/.git" git -C "$T/inner" -c core.hooksPath=/dev/null commit -q --allow-empty -m leaked >/dev/null 2>&1
[ "$(git -C "$T/outer" log -1 --format=%s)" = leaked ] && ok "control: an inherited GIT_DIR steers git -C <temp> into the outer repo" \
  || bad "control: GIT_DIR did not reach the outer repo"
git -C "$T/outer" -c core.hooksPath=/dev/null commit -q --allow-empty -m outer
GIT_DIR="$T/outer/.git" bash -c '. "$1/git-sandbox.sh"; git -C "$2" -c core.hooksPath=/dev/null commit -q --allow-empty -m sh' _ "$HERE" "$T/inner" >/dev/null 2>&1
GIT_DIR="$T/outer/.git" "$PY" -c "import sys, subprocess; sys.path.insert(0, sys.argv[1]); import git_sandbox
subprocess.run(['git', '-C', sys.argv[2], '-c', 'core.hooksPath=/dev/null', 'commit', '-q', '--allow-empty', '-m', 'py'])" "$HERE" "$T/inner" >/dev/null 2>&1
[ "$(git -C "$T/outer" log -1 --format=%s)" = outer ] && [ "$(git -C "$T/inner" log --format=%s | tr '\n' ' ')" = "py sh " ] \
  && ok "both helpers drop an inherited GIT_DIR: the commits stay in the temp repo" || bad "GIT_DIR leaked past the helper: outer=$(git -C "$T/outer" log -1 --format=%s) inner=$(git -C "$T/inner" log --format=%s | tr '\n' ' ')"

if [ "$fail" -eq 0 ]; then echo "test-git-sandbox: all green"; else echo "test-git-sandbox: FAILED"; fi
exit "$fail"
