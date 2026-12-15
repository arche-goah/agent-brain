# Trigger: sourced by shell fixtures that make throwaway git repos
# git-sandbox.sh — sourced by a shell fixture: its throwaway git repos obey no git config of the host machine.
# The shell twin of scripts/git_sandbox.py (same variables, same reason); usage: `. "$(dirname "$0")/git-sandbox.sh"`.
#
# WHY (measured 2026-11-06 on the macOS instance): the host's global `core.hooksPath` points at the core's own
# helpers/git-hooks; their pre-push guard refused a fixture's `git push origin HEAD:main` into its temp bare repo
# ("push to main of tmp…/suite not in main_ok"), the fixture's quiet git wrapper hid it, and every case after the push
# failed - green in CI (no hooks there), red on every machine that installed the core's hooks.
# Idempotent (GIT_SANDBOX marks an isolated shell); the temp config is removed when the shell exits.
# A fixture run from a git hook inherits the hook's GIT_DIR / GIT_INDEX_FILE: every `git -C <temp>` then wrote into the
# outer repo (measured 2026-12-12: eight fixture commits "init/two/clash/main2" on core's local main, 2026-12-10).
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX
if [ -z "${GIT_SANDBOX:-}" ]; then
  GIT_CONFIG_GLOBAL="$(mktemp "${TMPDIR:-/tmp}/git-sandbox-XXXXXX")"
  printf '[user]\n\tname = sandbox\n\temail = sandbox@example.invalid\n' > "$GIT_CONFIG_GLOBAL"
  export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM=1 GIT_SANDBOX=1 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true SSH_ASKPASS=true
  _git_sandbox_file="$GIT_CONFIG_GLOBAL"
  _git_sandbox_prev_trap="$(trap -p EXIT | sed -E "s/^trap -- '(.*)' EXIT$/\1/")"
  # shellcheck disable=SC2064
  trap "rm -f '$_git_sandbox_file'; ${_git_sandbox_prev_trap:-:}" EXIT
fi
