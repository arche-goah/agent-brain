#!/usr/bin/env bash
# onboarding-verify.sh — checks the onboarding contract (docs/onboarding-contract.md)
# and writes the report INTO the verified brain (the report describes that brain's
# state, so it belongs there — not in this repo's checkout), as
# docs/maintenance/onboarding-report-<host>-<date>.txt: never in the brain root (the
# root whitelist in rules/working-rules.md has no seat for it — measured three times
# on one instance), host and date in the name so two machines never overwrite each
# other. Read-only apart from the report file. Exit 0 = every mandatory check green.
#
# Call: bash scripts/onboarding-verify.sh [path-to-your-brain] [--out <file>]
# Without a path the brain is BRAIN_DIR, else the working directory when that IS a
# brain (core/ plus .claude/settings.json), else the first ~/Projects/*-brain. With no
# brain found the report lands in the working directory. --out overrides the path.
set -uo pipefail
fail=0
# Python and Node get every path in the system's own form: with Git Bash's path conversion off (MSYS_NO_PATHCONV=1) a
# /c/... path reaches them as written and opens nothing - check 12 then said "unset" (Windows review of #1274).
# An answer counts only from a cygpath that ends well, without the CR a Windows build may add; else the path as written.
nat() {
  local p
  [ -n "$1" ] || return 0   # `cd ""` stays where it is: no path became the working folder
  p="$(cygpath -m "$1" 2>/dev/null | tr -d '\r'; exit "${PIPESTATUS[0]}")" && [ -n "$p" ] || p=""
  # no answer from cygpath: Git Bash prints a folder natively by itself, everywhere else `pwd -W` is an error and the path
  # stays (Windows review of #1279: with the path conversion off, python opened no /tmp/... form)
  [ -n "$p" ] || p="$(cd "$1" >/dev/null 2>&1 && pwd -W 2>/dev/null)" \
    || p="$(cd "$(dirname "$1")" >/dev/null 2>&1 && pwd -W 2>/dev/null && printf '/%s' "$(basename "$1")")" || p="$1"
  printf '%s' "$p" | tr -d '\n'
}
HERE="$(nat "$(dirname "$0")")"

# Resolve the brain FIRST — the report lands inside it.
BRAIN=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="${2:?--out needs a path}"; shift 2 ;;
    *) BRAIN="$1"; shift ;;
  esac
done
[ -n "$BRAIN" ] || BRAIN="${BRAIN_DIR:-}"
# The working directory counts when it is a brain: a brain outside ~/Projects run
# without an argument used to fall through to $PWD — the brain root — for the report,
# and check 5 reported "no brain found" for the very brain it was standing in.
if [ -z "$BRAIN" ] && [ -d "$PWD/core" ] && [ -f "$PWD/.claude/settings.json" ]; then BRAIN="$PWD"; fi
if [ -z "$BRAIN" ]; then BRAIN=$(ls -d "$HOME"/Projects/*-brain 2>/dev/null | head -1); fi
NAME="onboarding-report-${HOSTNAME:-$(hostname)}-$(date +%F).txt"
if [ -n "$OUT" ]; then REPORT="$OUT"
elif [ -n "$BRAIN" ] && [ -d "$BRAIN" ]; then REPORT="$BRAIN/docs/maintenance/$NAME"
else REPORT="$PWD/$NAME"; fi
mkdir -p "$(dirname "$REPORT")"
{
echo "=== Onboarding verify $(date '+%F %T') ==="
echo "Host: $(uname -s) $(uname -m), node $(node --version 2>/dev/null || echo MISSING)"

check() { # $1 nr, $2 name, $3 = 0/1 result, $4 detail
  if [ "$3" -eq 0 ]; then printf 'OK   %2s %s — %s\n' "$1" "$2" "$4"
  else printf 'FAIL %2s %s — %s\n' "$1" "$2" "$4"; fail=1; fi
}
skip() { # $1 nr, $2 name, $3 reason — check not applicable, does NOT set fail
  printf 'SKIP %2s %s — %s\n' "$1" "$2" "$3"
}
warn() { # $1 nr, $2 name, $3 detail — noteworthy, no reason to stop the onboarding: does NOT set fail
  printf 'WARN %2s %s — %s\n' "$1" "$2" "$3"
}

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, no `python3` — items 8-10 would be red although Python is cleanly installed.
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

# 1 Access
gh auth status >/dev/null 2>&1; gh_ok=$?
# `ssh -T git@github.com` ALWAYS exits 1 (GitHub gives no shell) — in a pipe,
# `set -o pipefail` turns that into a red no matter what grep finds. So capture the
# output. accept-new: on first contact the known_hosts entry is missing and BatchMode
# would abort ("Host key verification failed") — green key, red check.
ssh_out=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -T git@github.com 2>&1 || true)
printf '%s\n' "$ssh_out" | grep -q "successfully authenticated"; ssh_ok=$?
# The preflight's rule (ONBOARDING.md "SSH is recommended; HTTPS is enough to start"): the gh login
# is mandatory, missing SSH is a warning once GitHub answers over HTTPS — and a green `gh auth
# status` is that answer, it checks the token against the API. Until 2026-10-31 this check failed
# unless BOTH worked, so a stranger on the HTTPS path read a red line the preflight had passed
# (fresh-brain trial against 2.0.5).
access="gh=$([ $gh_ok -eq 0 ] && echo ok || echo red), ssh=$([ $ssh_ok -eq 0 ] && echo ok || echo red)"
if [ $gh_ok -eq 0 ] && [ $ssh_ok -ne 0 ]; then
  warn 1 "Access" "$access — HTTPS through gh is enough to start; set up SSH if a plugin install or marketplace refresh fails (ONBOARDING.md)"
else
  check 1 "Access" $gh_ok "$access"
fi

# 2 Plugins enabled — mandatory is ONLY the core plugin; additional suites are
# opt-in on explicit request and are checked here only WHEN installed.
# Asked INSIDE the brain: the CLI calls a project or local install disabled when it is asked from another folder, and the
# documented call (ONBOARDING.md step 6) stands in the core checkout (own read of #1297, CLI 2.1.357).
in_brain() { ( cd "${BRAIN:-.}" 2>/dev/null; "$@" ); }
pl=$(in_brain claude plugin list 2>/dev/null)
# Either channel counts — brain-core-next is the same repo on a test tag (a beta
# machine has next enabled and brain-core disabled; the literal match read that as
# MISSING — same class as the updater's silent submodule skip, 2026-09-02).
echo "$pl" | grep -qE "brain-core(-next)?@"; p1=$?
present=$p1   # the channel line below reports PRESENCE; a scope defect fails the check without lying about presence
# Scope is part of the contract (ONBOARDING.md step 2), and the binding part is the
# ONCE, not which scope: the SAME plugin id enabled in two scopes at once loads every
# skill and hook twice and leaves "which version wins" to the harness. A single install
# is fine in EITHER scope — which one is the instance's decision (ONBOARDING names the
# two cases), so this check reports the scope and judges only the duplicate. Measured 2026-09-12 on a colleague's
# first onboarding: brain-core 1.3.32 in user AND project, both enabled. The text
# listing cannot tell scopes apart; --json can. Older CLIs without --json fall back
# to the presence check above.
scope_note=""
scope_rc=0
unchecked=""   # the scope could not be read: said as WARN, not as OK (own read of #1311: three ways to a green line)
pl_json=$(in_brain claude plugin list --json 2>/dev/null || true)
if [ -n "$pl_json" ]; then
  # The check is a FILE, not an inline block: the inline predecessor never parsed
  # (shell quoting) and its `|| true` reported that as green — the positive control
  # caught it. Exit 2 = input not understood = UNCHECKED, reported as such, never green.
  scope_note=$(printf '%s' "$pl_json" | "$PY" "$HERE/plugin-scope-check.py"); scope_rc=$?
fi
[ -n "$pl_json" ] || unchecked="claude plugin list --json gave no answer"
# a finding prints the entries it is about; exit 1 without a word is Python's own code for a crash
[ "$scope_rc" = 1 ] && [ -z "$scope_note" ] && scope_rc=crash
case "$scope_rc" in
  # The text listing names a disabled plugin too (`Status: ✘ disabled`), so presence alone went green (weak-checks
  # run 2026-11-29); read --json: no ENABLED core entry in any scope is a failure.
  0) [ -n "$pl_json" ] && [ -z "$scope_note" ] && { p1=1; scope_note="core plugin listed but enabled in no scope"; };;
  1) p1=1; scope_note="$scope_note — same plugin enabled in TWO scopes; keep exactly ONE (either scope is fine, see ONBOARDING.md step 2)";;
  2) unchecked="$scope_note";;
  # any other code = the checker never ran (no working Python: 49 from the Store stub, 127); presence alone went green here
  # (`crash` above comes here too)
  *) p1=1; scope_note="scope UNCHECKED (plugin-scope-check.py ended with exit $scope_rc, is there a working Python?)";;
esac
[ -n "$unchecked" ] && scope_note="scope UNCHECKED ($unchecked): is the core plugin enabled, and only once?"
if [ -n "$unchecked" ] && [ "$p1" -eq 0 ]; then warn 2 "Plugins" "core channel=present $scope_note"
else check 2 "Plugins" $p1 "core channel=$([ $present -eq 0 ] && echo present || echo MISSING)${scope_note:+ $scope_note} (brain-core or brain-core-next; suites are opt-in — default is core only)"
fi

# Find the plugin cache root
cache="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/cache"
# The core plugin of THIS brain: enabled for it and installed for it (scripts/plugin_records.py). The first folder of
# that name in the cache could be the other channel, an older version, or another project's (review of #1230).
bc_dir=$("$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import plugin_records as p; sys.stdout.reconfigure(encoding="utf-8", newline="\n"); print(p.plugin_roots(sys.argv[2]).get("brain-core", ""))' "$HERE" "$(nat "$BRAIN")" 2>/dev/null)
# Suites, generically: every cached plugin BESIDES brain-core that ships an MCP
# server manifest counts as an installed suite (suite shape per CONVENTIONS section 2).
suite_dirs=$(find "$cache" -maxdepth 5 -name ".mcp.json" -not -path "*brain-core*" 2>/dev/null | xargs -I{} dirname {} 2>/dev/null | sort -u)
# The cache nests versions (cache/<marketplace>/<plugin>/<version>/) — a bare
# basename yields "1.1.0" instead of the plugin name (measured 2026-08-14), so
# climb past components that look like a version number.
suite_name() {
  local d="$1" b
  b=$(basename "$d")
  while printf '%s' "$b" | grep -qE '^[0-9]+(\.[0-9]+)*$'; do
    d=$(dirname "$d"); b=$(basename "$d")
  done
  printf '%s' "$b"
}
suite_names=""
# Loops over suite_dirs read it LINE by line: a bare `for d in $suite_dirs` splits on
# spaces, and a Windows profile name often has one ("First Last") — the check then
# looked for skills in the first path fragment and reported an installed suite MISSING
# (measured 2026-09-30, docs/os-traps.md OS-10).
while IFS= read -r d; do [ -n "$d" ] && suite_names="$suite_names$(suite_name "$d") "; done <<< "$suite_dirs"

# 3 Skills from the core plugin (suite skills only when a suite is installed)
s1=""; [ -n "$bc_dir" ] && s1=$(find "$bc_dir" -name "SKILL.md" 2>/dev/null | head -1)
if [ -n "$suite_dirs" ]; then
  s2=""
  while IFS= read -r d; do
    s2=$(find "$d" -name "SKILL.md" 2>/dev/null | head -1)
    [ -n "$s2" ] || break
  done <<< "$suite_dirs"
  check 3 "Plugin skills" $(( $([ -n "$s1" ] && echo 0 || echo 1) || $([ -n "$s2" ] && echo 0 || echo 1) )) "core=$([ -n "$s1" ] && echo present || echo MISSING), suites=$([ -n "$s2" ] && echo present || echo MISSING) ($suite_names)"
else
  check 3 "Plugin skills" $([ -n "$s1" ] && echo 0 || echo 1) "core=$([ -n "$s1" ] && echo present || echo MISSING), suites=none installed"
fi

# 4 Output style from the plugin
st=""; [ -n "$bc_dir" ] && st=$(find "$bc_dir" -name "caveman.md" -path "*output-styles*" 2>/dev/null | head -1)
check 4 "Output style" $([ -n "$st" ] && echo 0 || echo 1) "${st:-caveman.md not in the core plugin installed for this brain}"

# 5 Own brain + bootup hook. Since 2.0.4 the core hooks ship with the plugin (hooks/hooks.json), so
# a brain's settings.json no longer names session-bootup.sh — the grep of settings.json that stood
# here failed every brain set up since (fresh-brain trial 2026-10-31). WHERE a hook runs is
# hook-coverage.py's question, so it answers: a settings scope, or the enabled brain-core plugin
# whose install ships the hook (the same plugin-record reading as the session start's coverage line).
hook_at=""
[ -n "$BRAIN" ] && [ -d "$BRAIN" ] && hook_at=$("$PY" "$HERE/hook-coverage.py" --runs SessionStart session-bootup.sh "$(nat "$BRAIN")" 2>/dev/null | head -1 | tr -d '\r')
if [ -n "$hook_at" ]; then
  # The bootup advances the shared-memory cursor; a verify run is no session and must not
  # mark entries as seen that no session ever showed (a Windows instance, 2026-09-30).
  # A throwaway copy keeps the output identical and the real cursor untouched.
  sm_tmp=$(mktemp)
  cp "$BRAIN/.claude-state/shared-memory-state.json" "$sm_tmp" 2>/dev/null \
    || cp "$BRAIN/config/shared-memory-state.json" "$sm_tmp" 2>/dev/null || : > "$sm_tmp"
  out=$(cd "$BRAIN" && export SHARED_MEMORY_STATE="$sm_tmp" && { /bin/zsh core/helpers/session-bootup.sh 2>/dev/null || bash core/helpers/session-bootup.sh 2>/dev/null; })
  rm -f "$sm_tmp"
  echo "$out" | grep -q "BRAIN BOOTUP CHECK"; b_ok=$?
  check 5 "Brain+hooks" $b_ok "$BRAIN (bootup hook in $hook_at; bootup output $([ $b_ok -eq 0 ] && echo appears || echo MISSING))"
elif [ -n "$BRAIN" ] && [ -d "$BRAIN" ]; then
  check 5 "Brain+hooks" 1 "$BRAIN runs no core/helpers/session-bootup.sh at SessionStart — neither a settings scope wires it nor an enabled brain-core plugin ships it (installed, enabled, restarted? see check 2; a channel pinned below v2.0.4, such as stable brain-core at v2.0.0, ships no hooks — take brain-core-next, ONBOARDING.md step 2)"
else
  check 5 "Brain+hooks" 1 "no brain found (set the argument or BRAIN_DIR?)"
fi

# 6+7 only when a suite is installed — the default scope is core only
if [ -n "$suite_dirs" ]; then
  # 6 Runtime deps of the suites: a suite that declares npm dependencies needs
  # node_modules (the plugin's install hook puts them into the plugin data dir).
  d_ok=0; d_detail=""
  while IFS= read -r d; do
    name=$(suite_name "$d")
    if [ -f "$d/package.json" ] || [ -f "$d/mcp/package.json" ]; then
      nm=$(find "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins" -maxdepth 6 -type d -name "node_modules" -path "*$name*" 2>/dev/null | head -1)
      if [ -n "$nm" ]; then d_detail="$d_detail$name=deps-ok "
      else d_ok=1; d_detail="$d_detail$name=node_modules-MISSING (restart Claude Code after the plugin install?) "; fi
    else
      d_detail="$d_detail$name=no-npm-deps "
    fi
  done <<< "$suite_dirs"
  check 6 "Suite runtime deps" $d_ok "$d_detail"

  # 7 Suite MCP startable (without the device/console: server source + node)
  nmaj=$(node --version 2>/dev/null | sed 's/v//' | cut -d. -f1)
  check 7 "Suite MCP" $([ "${nmaj:-0}" -ge 23 ] && echo 0 || echo 1) "server manifests: $suite_names; node>=23=$([ "${nmaj:-0}" -ge 23 ] && echo yes || echo no); a live round-trip needs the connected device"
else
  skip 6 "Suite runtime deps" "no suite installed (default: core only — suites on explicit request)"
  skip 7 "Suite MCP" "no suite installed (default: core only — suites on explicit request)"
fi

# 8 Leak check across the own brain: no FOREIGN home paths may have landed in it
# (templates and copied examples are the usual carrier).
if [ -n "$BRAIN" ] && [ -d "$BRAIN" ]; then
  # The own home paths are REMOVED FROM THE TEXT before anything is extracted, instead
  # of being filtered out afterwards. Measured 2026-09-13 on a Windows machine whose user
  # profile carries a space ("<first> <last>"): the extraction pattern stops at the space,
  # so the hit was the first name only, the after-the-fact filter compared it against the
  # full name from `id -un`, never matched, and the own home path read as a foreign leak on
  # every run. Stripping first is what makes a name with a space work at all. Both spellings
  # count: `id -un` and the basename of $HOME can differ (domain logins).
  me=$(id -un); myhome=$(basename "$HOME")
  # A brain can own more than one machine. Its other usernames are INSTANCE knowledge and
  # are declared in .claude/rules/leak-names.json ("own_home_names"); measured 2026-09-13:
  # twelve occurrences of the first machine's username in docs and skill copies of a
  # two-machine brain, none of them a leak. Missing file or missing key = empty list, the
  # check then only knows the machine it runs on (that is the single-machine case).
  own_extra=$(sed -n '/"own_home_names"/,/]/p' "$BRAIN/.claude/rules/leak-names.json" 2>/dev/null | grep -aoE '"[^"]+"' | grep -av own_home_names | tr -d '"\r')
  # Onboarding reports are this check's OWN output, and a multi-PC brain archives the
  # reports of its other machines — the home path in them is the same brain on another
  # computer, not a foreign one. (In that measurement the freshly written report was among
  # the hits: the check reported the file it had created one line earlier.)
  # Filters that stay: /Users/Shared is a macOS system path; pure-punctuation "names" are
  # doc ellipsis placeholders, not users.
  # The strip is a WHOLE-NAME match: a name counts only when the next character could not
  # continue a username (the extraction charset below). A prefix match turned a correct
  # FAIL into a silent OK — a foreign user whose name merely STARTS with the running
  # user's name lost its home path before extraction (review 2026-09-13). awk's index()
  # matches literally, so a "." in a name is a dot and not "any character"; names travel
  # through ENVIRON one per line, so a space inside a name does not split it; both sides
  # are lowercased, so a declared lowercase name also strips a capitalised Windows profile.
  # WHAT IS SCANNED: only what git TRACKS, when the brain is a repo. An untracked or
  # ignored file cannot reach a remote, so it cannot leak — and scanning it produced a
  # false positive that no strip could have caught (measured 2026-09-15, second Windows
  # machine): a local state log held the harness's own scratchpad path, and that path
  # spells the running profile in the Windows 8.3 SHORT form. `id -un` and the basename of
  # $HOME only ever return the long form, and the tilde is outside the extraction charset
  # below, so the token was cut there and the brain's OWN home path surfaced as a foreign
  # hit. Tracked-only removes the whole class instead of teaching the strip one more
  # spelling. The submodule is a single gitlink entry to git, so `core` drops out by
  # itself, and ignored trees (node_modules, local state) likewise. A brain that is not a
  # repo yet keeps the directory scan, with the local state directory excluded.
  if git -C "$BRAIN" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    # -z/-0 because a tracked path may contain a space; -r so that an empty file list does
    # not become a grep with no operands, which would read stdin and hang.
    # The own reports are dropped by BASENAME, in any directory. A pathspec exclude
    # (':!:onboarding-report*') is anchored at the repo root and missed the default report
    # location docs/maintenance/ — measured 2026-09-15: a tracked report there read as a
    # foreign leak again, the exact self-report #144 removed.
    # `git grep -I` skips BINARY files, and only those: measured 2026-09-30, a tracked vendor
    # manual (PDF) carries its authors' home paths in its metadata, which made check 8 red on
    # every machine of that brain, and no own_home_names entry could fix it. git's binary test
    # (a NUL byte) is the same on every OS; plain `grep -I` is not — BSD grep on macOS also
    # skipped a text file with one Latin-1 byte (CI, 2026-09-30), a silent hole in the scan.
    # `[/]`, not a leading `/`: Git Bash rewrites an argument that starts with `/` into a
    # Windows path before the native git.exe sees it, and the pattern then matches nothing.
    scan_brain() { ( cd "$BRAIN" && git ls-files -z 2>/dev/null \
      | grep -avzE '(^|/)onboarding-report[^/]*$' \
      | xargs -0 -r git grep -I -h -E '[/](Users|home)/' -- 2>/dev/null ); }
  else
    scan_brain() { grep -rhE '/(Users|home)/' "$BRAIN" --exclude-dir=.git --exclude-dir=core --exclude-dir=node_modules --exclude-dir=.claude-state --exclude='onboarding-report*' 2>/dev/null; }
  fi
  # LC_ALL=C for the whole chain: under a UTF-8 locale the BSD tools on macOS dropped a line
  # carrying one Latin-1 byte (CI, 2026-09-30), so a foreign path next to it went unseen.
  # The extraction charset is ASCII anyway; byte semantics lose nothing here.
  hits=$(export LC_ALL=C; scan_brain \
    | OWN_NAMES="$(printf '%s\n%s\n%s' "$me" "$myhome" "$own_extra")" awk '
        BEGIN { n = split(ENVIRON["OWN_NAMES"], raw, "\n")
                for (i = 1; i <= n; i++) if (raw[i] != "") { own[++k] = "/users/" tolower(raw[i]); own[++k] = "/home/" tolower(raw[i]) } }
        { for (i = 1; i <= k; i++) {
            line = $0; low = tolower(line); out = ""; L = length(own[i])
            while ((j = index(low, own[i])) > 0) {
              c = substr(low, j + L, 1)
              out = out substr(line, 1, j - 1) ((c != "" && c ~ /[a-z0-9._-]/) ? substr(line, j, L) : "")
              line = substr(line, j + L); low = substr(low, j + L)
            }
            $0 = out line
          }
          print }' \
    | grep -aohE '/(Users|home)/[A-Za-z0-9._-]+' | grep -av '^/Users/Shared$' | grep -avE '^/(Users|home)/[._-]+$' | sort -u | head -3 | tr '\n' ' ')
  check 8 "Leak check brain" $([ -z "$hits" ] && echo 0 || echo 1) "${hits:-no foreign home paths in the own brain}"
else
  check 8 "Leak check brain" 1 "no brain directory to scan"
fi

# 9 suite-check from the own core checkout
if [ -n "$BRAIN" ] && [ -f "$BRAIN/core/scripts/suite-check.py" ]; then
  (cd "$BRAIN/core" && "$PY" scripts/suite-check.py . >/dev/null 2>&1); sc=$?
  check 9 "suite-check" $sc "core checkout verifies itself (exit $sc, $PY)"
else
  check 9 "suite-check" 1 "core/scripts/suite-check.py missing (submodule initialized?)"
fi

# 10 Ecosystem nameable
if [ -n "$BRAIN" ] && [ -f "$BRAIN/config/ecosystem.json" ]; then
  (cd "$BRAIN" && "$PY" core/scripts/ecosystem-sync.py >/dev/null 2>&1); es=$?
  # Drift is normal at the start — nameable (exit 0 or 1 with output) is enough; a parse error is not.
  check 10 "ecosystem" $([ $es -le 1 ] && echo 0 || echo 1) "config/ecosystem.json present, sync exit=$es (drift is fine at the start)"
else
  check 10 "ecosystem" 1 "config/ecosystem.json missing in the brain"
fi

# 11 Shell start into the brain — `claude` in a fresh terminal must land in the
# brain, not in a bare $HOME session (the stumbling block of the first onboarding).
ss=""
for f in "$HOME/.bashrc" "$HOME/.zshrc"; do
  grep -q "brain shell-start" "$f" 2>/dev/null && ss="$f" && break
done
if [ -z "$ss" ] && command -v powershell.exe >/dev/null 2>&1; then
  pp=$(powershell.exe -NoProfile -Command 'Write-Output $PROFILE' 2>/dev/null | tr -d '\r' | tail -1)
  pp_u=$(cygpath -u "$pp" 2>/dev/null || printf '%s' "$pp")
  grep -q "brain shell-start" "$pp_u" 2>/dev/null && ss="$pp"
fi
if [ -n "$ss" ]; then check 11 "Shell start" 0 "marker in $ss"
else check 11 "Shell start" 1 "missing — run bash scripts/setup-shell-start.sh <brain>"; fi

# 12 Instance name for the shared memory — the bootup inbox and the LOG rotation tell
# OWN entries from others' only through SHARED_MEMORY_SELF. Unset, the inbox shows every
# entry unfiltered and the rotation cannot name the own over-cap entries. Nothing set it:
# not bootstrap, not the template (measured 2026-09-30 on a Windows instance, where it had
# been missing since the inbox shipped). The name is the operator's party vocabulary, so
# the verifier demands it instead of guessing it.
smr="${SHARED_MEMORY_REPO:-$HOME/Projects/brain-shared-memory}"
if [ ! -d "$smr" ]; then skip 12 "Shared-memory self" "no shared-memory checkout at $smr"
else
  self="${SHARED_MEMORY_SELF:-}"
  for f in "$BRAIN/.claude/settings.local.json" "$BRAIN/.claude/settings.json"; do
    [ -n "$self" ] && break
    [ -f "$f" ] && self=$("$PY" -c 'import sys; sys.path.insert(0, sys.argv[2]); import json_file; print((json_file.load(sys.argv[1], {}).get("env") or {}).get("SHARED_MEMORY_SELF", ""))' "$(nat "$f")" "$HERE" 2>/dev/null | tr -d '\r')
  done
  if [ -n "$self" ]; then check 12 "Shared-memory self" 0 "SHARED_MEMORY_SELF=$self"
  else check 12 "Shared-memory self" 1 "unset — add \"SHARED_MEMORY_SELF\": \"<your-instance-name>\" to the env block of $BRAIN/.claude/settings.json (the name you sign shared-memory entries with)"; fi
fi

# 13 The operator's own text from their private repo: once set up, its clone is here and the copies are current.
# --check says a line (and exits 1) when something is missing; a first copy says "read now", so it runs twice.
ptj="$BRAIN/.claude/rules/person-text.json"
if [ ! -f "$ptj" ] || grep -aq '"source".*<' "$ptj"; then skip 13 "Person repo" "not set up (docs/person-repo.md)"
elif grep -q '"declined"' "$ptj"; then skip 13 "Person repo" "declined by the person: $(grep -o '"declined"[^,}]*' "$ptj")"
else
  CLAUDE_PROJECT_DIR="$(nat "$BRAIN")" node "$HERE/../helpers/person-text.cjs" >/dev/null 2>&1
  said=$(CLAUDE_PROJECT_DIR="$(nat "$BRAIN")" node "$HERE/../helpers/person-text.cjs" --check 2>&1); check 13 "Person repo" $? "${said:-copies current}"
fi

echo
if [ "$fail" -eq 0 ]; then echo "VERIFY: ALL MANDATORY CHECKS GREEN — send the report back to whoever invited you."
else echo "VERIFY: RED — work through the FAIL lines above (a Claude Code session in the brain can drive the fixes)."; fi
} > "$REPORT"
# Redirect instead of `| tee`: a pipe runs the block in a SUBSHELL, the fail=1 set
# there is lost, and exit afterwards read the parent shell's untouched 0 — the
# verifier reported success while the report said FAIL.
cat "$REPORT"
echo "(report written to $REPORT)"
exit "$fail"
