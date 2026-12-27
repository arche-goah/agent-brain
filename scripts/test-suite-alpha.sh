#!/usr/bin/env bash
# covers: suite-alpha
# Fixture for scripts/suite-alpha.sh - both directions, no network: a sandbox brain (config/ecosystem.json, settings),
# a local "remote" repo for the suite, and a stand-in claude binary (CLAUDE_BIN) that logs each call and keeps
# enabledPlugins of --scope local in the sandbox's settings.local.json the way the harness does.
# Must: on clones origin/main, writes the local marketplace with a ./<suite> source, installs <plugin>-alpha and disables
# <plugin>-next for this brain only, declares the alpha; update fast-forwards; status names the running commit; off
# undoes all three. Must refuse: a dirty clone, a clone with a commit origin/main lacks, a suite without consumer plugin.
# Never: a call that installs, uninstalls or moves the -next plugin's pin.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
S="$HERE/suite-alpha.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; pass=0; total=0
ok()  { echo "  OK   $1"; pass=$((pass+1)); total=$((total+1)); }
bad() { echo "  FAIL $1"; fail=1; total=$((total+1)); }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
g() { git -c user.name=t -c user.email=t@t -c core.hooksPath="$T/nohooks" -c init.defaultBranch=main "$@"; }
mkdir -p "$T/nohooks" "$T/hm/.claude" "$T/brain/config" "$T/brain/.claude/rules"

# the suite's "remote": a repo with main and a plugin manifest
g init -q "$T/remote"; mkdir -p "$T/remote/.claude-plugin"
printf '{"name":"demo-suite"}\n' > "$T/remote/.claude-plugin/plugin.json"; g -C "$T/remote" add -A; g -C "$T/remote" commit -qm one
printf '{"repos":{"demo-suite":{"kind":"suite","remote":"%s","consumer_plugin":"demo-next@example-mkt"},"bare-suite":{"kind":"suite","remote":"x"}}}\n' \
  "$(native "$T/remote")" > "$T/brain/config/ecosystem.json"
printf '{"enabledPlugins":{"demo-next@example-mkt":true}}\n' > "$T/brain/.claude/settings.json"
printf '{"alpha":{}}\n' > "$T/brain/.claude/rules/local-machinery.json"

# stand-in claude: log, a marketplace list, and enable/disable/install/uninstall --scope local into settings.local.json
cat > "$T/claude" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
if [ "$1 $2 $3" = "plugin marketplace list" ]; then cat "$FAKE_MKTS" 2>/dev/null; exit 0; fi
if [ "$1 $2 $3" = "plugin marketplace add" ]; then echo suite-alpha >> "$FAKE_MKTS"; exit 0; fi
# like the harness: disabling what is disabled and enabling what is enabled is an error (measured 2026-12-21)
case "$2" in disable) grep -q "\"$3\": false" "$FAKE_LOCAL" 2>/dev/null && { echo "already disabled" >&2; exit 1; } ;; esac
[ -z "${FAKE_DISABLE_FAILS:-}" ] || [ "$2" != disable ] || exit 1
case "$2" in install|enable) v=true ;; disable) v=false ;; uninstall) v=drop ;; *) exit 0 ;; esac
P=python3; $P -c "import sys" >/dev/null 2>&1 || P=python   # a Windows python3 can be the Store alias (the script itself falls back the same way)
ID="$3" V="$v" L="$FAKE_LOCAL" $P -c '
import json, os
p = os.environ["L"]
try: d = json.load(open(p))
except Exception: d = {}
e = d.setdefault("enabledPlugins", {})
if os.environ["V"] == "drop": e.pop(os.environ["ID"], None)
else: e[os.environ["ID"]] = os.environ["V"] == "true"
open(p, "w").write(json.dumps(d))'
EOF
chmod +x "$T/claude"
export CLAUDE_BIN="$T/claude" SUITE_ALPHA_HOME="$(native "$T/alpha")" BRAIN_ROOT="$(native "$T/brain")" HOME="$(native "$T/hm")"
export FAKE_LOG="$T/calls.log" FAKE_MKTS="$T/mkts.txt" FAKE_LOCAL="$(native "$T/brain/.claude/settings.local.json")"   # OS-3: paths a native process (python) opens go through native
run() { bash "$S" "$@" 2>&1; }

out=$(run demo-suite on --until 2026-12-31); rc=$?
[ "$rc" = 0 ] && [ -f "$T/alpha/demo-suite/.claude-plugin/plugin.json" ] && ok "on clones origin/main into the alpha home" || bad "on failed: rc=$rc $out"
grep -q '"source": "./demo-suite"' "$T/alpha/.claude-plugin/marketplace.json" && grep -q '"name": "demo-alpha"' "$T/alpha/.claude-plugin/marketplace.json" \
  && ok "the local marketplace lists demo-alpha with a ./demo-suite source (loads in place)" || bad "marketplace.json wrong: $(cat "$T/alpha/.claude-plugin/marketplace.json" 2>/dev/null)"
grep -q '^plugin install demo-alpha@suite-alpha --scope local$' "$FAKE_LOG" && grep -q '^plugin disable demo-next@example-mkt --scope local$' "$FAKE_LOG" \
  && ok "on installs the alpha and disables the -next plugin, both --scope local" || bad "calls: $(cat "$FAKE_LOG")"
grep -q '"plugin:demo-alpha@suite-alpha"' "$T/brain/.claude/rules/local-machinery.json" && grep -q '"until": "2026-12-31"' "$T/brain/.claude/rules/local-machinery.json" \
  && ok "on declares the alpha in local-machinery.json with its until" || bad "no declaration: $(cat "$T/brain/.claude/rules/local-machinery.json")"
c1=$(git -C "$T/remote" rev-parse --short=8 HEAD)
st=$(run demo-suite status)
case "$st" in *"demo-alpha@suite-alpha enabled"*"demo-next@example-mkt disabled"*"at $c1, 0 behind"*) ok "status names the running commit, alpha on, -next off" ;; *) bad "status: $st" ;; esac

printf 'x\n' > "$T/remote/new.txt"; g -C "$T/remote" add -A; g -C "$T/remote" commit -qm two; c2=$(git -C "$T/remote" rev-parse --short=8 HEAD)
case "$(run demo-suite status)" in *"1 behind origin/main"*) ok "status says the clone is behind a new main commit" ;; *) bad "behind not said" ;; esac
out=$(run demo-suite update); rc=$?
[ "$rc" = 0 ] && [ "$(git -C "$T/alpha/demo-suite" rev-parse --short=8 HEAD)" = "$c2" ] && ok "update fast-forwards the clone to origin/main" || bad "update: rc=$rc $out"
# a server started before the clone moved runs the older code (2026-12-27); a stand-in ps, both directions
cat > "$T/ps" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$FAKE_PS"
EOF
chmod +x "$T/ps"
D="$(native "$T/alpha/demo-suite")/mcp/src/index.ts"
aged() { PS_BIN="$T/ps" FAKE_PS="$1" run demo-suite "$2" | grep -a '/mcp needed'; }
out=$(aged "4242 01:00 node $D" status); case "$out" in *"(pid 4242)"*) ok "status names a server older than the clone's last move" ;; *) bad "older server not named: $out" ;; esac
out=$(aged "4242 01:00 node $(printf '%s' "$D" | tr / '\\')" status); case "$out" in *"(pid 4242)"*) ok "  ... also when its command line carries backslashes" ;; *) bad "backslash form not named: $out" ;; esac
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/nops"; chmod +x "$T/nops"
out=$(PS_BIN="$T/nops" run demo-suite update); rc=$?
[ "$rc" = 0 ] && case "$out" in *"not checked here"*) true ;; *) false ;; esac && ok "no process list: update stays green and says it was not checked" || bad "no process list: rc=$rc $out"
out=$(PS_BIN="$T/ps" FAKE_PS="4242 ?? node $D" run demo-suite update); rc=$?
[ "$rc" = 0 ] && case "$out" in *"not checked: pid 4242"*) true ;; *) false ;; esac && ok "a row without a readable start time does not fail the update and is named" || bad "etime ??: rc=$rc $out"
sleep 1; out=$(aged "4242 00:00 node $D" status); [ -z "$out" ] && ok "a server started after it is none (control)" || bad "current server named: $out"
out=$(aged "4242 01:00 node /elsewhere/mcp/src/index.ts" status); [ -z "$out" ] && ok "a server from another folder is none (control)" || bad "foreign server named: $out"
out=$(aged "4242 01:00 node $D
77 2-03:00:00 node $D" update); case "$out" in *"(pid 77)"*) bad "update names a server of an old session: $out" ;; *"(pid 4242)"*) ok "update names the server of this start only" ;; *) bad "update names no server: $out" ;; esac

printf 'local edit\n' >> "$T/alpha/demo-suite/new.txt"
out=$(run demo-suite update); rc=$?
[ "$rc" = 2 ] && case "$out" in *"local changes"*) true ;; *) false ;; esac && ok "a dirty clone is refused" || bad "dirty clone not refused: rc=$rc $out"
git -C "$T/alpha/demo-suite" checkout -q -- new.txt
printf 'y\n' > "$T/alpha/demo-suite/own.txt"; g -C "$T/alpha/demo-suite" add own.txt; g -C "$T/alpha/demo-suite" commit -qm own
out=$(run demo-suite update); rc=$?
[ "$rc" = 2 ] && case "$out" in *"origin/main does not have"*) true ;; *) false ;; esac && ok "a clone with its own commit is refused" || bad "ahead clone not refused: rc=$rc $out"
g -C "$T/alpha/demo-suite" reset -q --hard origin/main

out=$(run bare-suite on); rc=$?
[ "$rc" = 2 ] && case "$out" in *"no consumer_plugin"*) true ;; *) false ;; esac && ok "a suite without a consumer plugin is refused" || bad "bare suite: rc=$rc $out"

# Release review 2.1.13 (Windows instance, finding on #831): native Python there ends a printed line with \r\n and `read`
# strips only \n, so the field after the last space kept a \r and the "no consumer_plugin" guard never fired. Emulated here
# with a python on the PATH that prints CRLF: the refusal must stand, and no call may carry a \r.
mkdir -p "$T/crbin"; PYP=python3; "$PYP" -c 'import sys' >/dev/null 2>&1 || PYP=python   # OS-17: the choice is probed, not only found
# The shim must call the REAL interpreter by its ABSOLUTE path, resolved here BEFORE the shim dir is on the PATH: a shim that
# calls its own name finds itself first (measured 2026-12-10: python3 -> shim -> python3 ..., 1942 bash and 1314 awk processes,
# the machine's process limit). Two guards: no absolute path = the case is not run; and the shim exits 98 when it is entered
# again from inside its own call (CRSHIM), so a mistake costs two processes, not a fork storm.
REALPY="$(command -v "$PYP")"
case "$REALPY" in
  /*|[A-Za-z]:*)
    for n in python3 python; do printf '#!/usr/bin/env bash\n[ -n "${CRSHIM:-}" ] && exit 98\nexport CRSHIM=1\n"%s" "$@" | awk '"'"'{printf "%%s\\r\\n", $0}'"'"'; exit "${PIPESTATUS[0]}"\n' "$REALPY" > "$T/crbin/$n"; chmod +x "$T/crbin/$n"; done
    out=$(PATH="$T/crbin:$PATH" run bare-suite on); rc=$?
    [ "$rc" = 2 ] && case "$out" in *"no consumer_plugin"*) true ;; *) false ;; esac && ok "with a CRLF-printing python the missing consumer_plugin is still refused" || bad "bare suite under CRLF python: rc=$rc $out" ;;
  *) bad "CRLF case not run: the interpreter has no absolute path ($REALPY)" ;;
esac

# PR mode (operator 2026-12-10): an open PR's head runs before the merge; update follows the head; a merged or closed PR
# brings the clone back to main - never a silent run on a closed one.
printf '%s\n' '#!/usr/bin/env bash' 'cat "$FAKE_PR_STATE"' > "$T/gh"
chmod +x "$T/gh"; export GH_BIN="$T/gh" FAKE_PR_STATE="$T/pr-state"; echo OPEN > "$FAKE_PR_STATE"
g -C "$T/remote" checkout -q -b feat; printf 'p\n' > "$T/remote/pr.txt"; g -C "$T/remote" add -A; g -C "$T/remote" commit -qm pr-one
g -C "$T/remote" update-ref refs/pull/7/head HEAD; h1=$(git -C "$T/remote" rev-parse HEAD); g -C "$T/remote" checkout -q main
at() { git -C "$T/alpha/demo-suite" rev-parse HEAD; }
out=$(run demo-suite on --pr 7); rc=$?
[ "$rc" = 0 ] && [ "$(at)" = "$h1" ] && ok "on --pr checks the PR head out" || bad "on --pr: rc=$rc $out"
out=$(run demo-suite on --pr 7); rc=$?
[ "$rc" = 0 ] && ok "on is repeatable: the marketplace plugin already disabled is no failure" || bad "second on --pr: rc=$rc $out"
case "$(run demo-suite status)" in *"PR #7 (OPEN)"*) ok "status names the PR and its state" ;; *) bad "status pr: $(run demo-suite status)" ;; esac
g -C "$T/remote" checkout -q feat; g -C "$T/remote" commit -q --amend -m pr-one-rebased; g -C "$T/remote" update-ref refs/pull/7/head HEAD
h2=$(git -C "$T/remote" rev-parse HEAD); g -C "$T/remote" checkout -q main
out=$(run demo-suite update); rc=$?
[ "$rc" = 0 ] && [ "$(at)" = "$h2" ] && ok "update follows the PR head, also a rewritten one" || bad "update pr: rc=$rc $out"
printf 'y\n' > "$T/alpha/demo-suite/own.txt"; g -C "$T/alpha/demo-suite" add own.txt; g -C "$T/alpha/demo-suite" commit -qm own
out=$(run demo-suite update); rc=$?
[ "$rc" = 2 ] && case "$out" in *"origin/main does not have"*) true ;; *) false ;; esac && ok "a commit on top of the PR head is refused" || bad "own commit on pr: rc=$rc $out"
g -C "$T/alpha/demo-suite" reset -q --hard "$h2"
: > "$FAKE_PR_STATE"; out=$(run demo-suite update); rc=$?
[ "$rc" = 2 ] && [ "$(at)" = "$h2" ] && ok "an unreadable PR state is said, nothing moves" || bad "unreadable state: rc=$rc $out"
echo MERGED > "$FAKE_PR_STATE"; out=$(run demo-suite update); rc=$?
[ "$rc" = 0 ] && [ "$(at)" = "$(git -C "$T/remote" rev-parse main)" ] && case "$out" in *"MERGED"*"origin/main"*) true ;; *) false ;; esac \
  && ok "a merged PR brings the clone back to main and says so" || bad "merged: rc=$rc $out"
out=$(run demo-suite on --pr 7); rc=$?
[ "$rc" = 2 ] && case "$out" in *"not open"*) true ;; *) false ;; esac && ok "on --pr refuses a PR that is not open" || bad "closed pr: rc=$rc $out"

# all update: what the session start runs - an alpha that is on follows, one that is off stays where it is
printf 'z\n' > "$T/remote/z.txt"; g -C "$T/remote" add -A; g -C "$T/remote" commit -qm z
out=$(run all update); rc=$?
[ "$rc" = 0 ] && [ "$(at)" = "$(git -C "$T/remote" rev-parse main)" ] && ok "all update moves a suite whose alpha is on" || bad "all update: rc=$rc $out"
out=$(run all on); rc=$?
[ "$rc" = 2 ] && ok "all takes no other command" || bad "all on: rc=$rc $out"
out=$(run demo-suite off); rc=$?
[ "$rc" = 0 ] && grep -q '^plugin uninstall demo-alpha@suite-alpha --scope local$' "$FAKE_LOG" && grep -q '^plugin enable demo-next@example-mkt --scope local$' "$FAKE_LOG" \
  && ok "off uninstalls the alpha and enables the -next plugin again" || bad "off: rc=$rc $out"
grep -q 'plugin:demo-alpha' "$T/brain/.claude/rules/local-machinery.json" && bad "off left the declaration" || ok "off drops the declaration"
grep -qE '^plugin (install|uninstall) demo-next|marketplace (update|remove)|example-mkt/\.claude-plugin' "$FAKE_LOG" \
  && bad "a call touched the -next plugin's install or a marketplace pin: $(cat "$FAKE_LOG")" || ok "no call installs, uninstalls or moves the -next plugin (its pin stays)"
grep -q '"result":"on"\|"cmd":"on"' "$T/brain/.claude-state/suite-alpha.jsonl" && ok "every run writes the alpha's record" || bad "no record"
h3="$(at)"; printf 'q\n' > "$T/remote/q.txt"; g -C "$T/remote" add -A; g -C "$T/remote" commit -qm q
out=$(run all update); rc=$?
[ "$rc" = 0 ] && [ "$(at)" = "$h3" ] && ok "all update leaves a suite whose alpha is off (control)" || bad "all update, alpha off: rc=$rc $out"
out=$(FAKE_DISABLE_FAILS=1 run demo-suite on); rc=$?
[ "$rc" = 2 ] && case "$out" in *"disable of demo-next@example-mkt failed"*) true ;; *) false ;; esac && ok "a disable that fails while the plugin is on is still an error (control)" || bad "failed disable: rc=$rc $out"

echo
echo "RESULT $pass/$total"
[ "$fail" -eq 0 ] && echo "suite-alpha: all cases pass" || { echo "suite-alpha: FAILURE"; exit 1; }
