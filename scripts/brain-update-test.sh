#!/usr/bin/env bash
# covers: brain-update (the cache provenance discriminator)
#
# The check compares the RECORDED commit against the pinned tag's commit. Those disagree
# in two completely different situations, and until 2026-08-31 both printed FAIL:
#
#   stale record   — the content IS the pinned release; `claude plugin update` simply
#                    does not rewrite gitCommitSha, so every UPDATED plugin failed and
#                    only a freshly installed one passed. Cosmetic.
#   foreign content— the plugin loading right now is NOT what the pin names. Serious.
#
# The discriminator is the version inside the cached plugin.json, against the version the
# tag encodes (this ecosystem guarantees tag == plugin.json version, because
# release-preflight refuses to cut a tag where they differ).
#
# Both directions are asserted, and the FOREIGN case carries the weight: a check that can
# only say "fine" is the thing this whole file exists to prevent.
#
# Run: bash scripts/brain-update-test.sh    Exit 0 = all green.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
ok()  { echo "  OK   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }

# The helper under test is a function inside brain-update.sh; source the file with a
# guard so the script body does not run. Extract instead: pull the function text, which
# keeps this fixture honest about WHAT it tests rather than re-implementing it.
sed -n '/^cached_version() {/,/^}/p' "$HERE/brain-update.sh" > "$TMP/fn.sh"
[ -s "$TMP/fn.sh" ] || { echo "  FAIL cached_version() not found in brain-update.sh"; exit 1; }

# Probe THROUGH the variable, never by naming python3 directly: the Microsoft Store
# ships a `python3` stub that resolves in PATH and does not run, so a bare call is a
# Windows mine and the lint refuses it — rightly, and it caught me here.
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
CFG="$TMP/cfg"
mkdir -p "$CFG/plugins"

make_case() {  # $1 = cache version written into plugin.json
  local cache="$CFG/plugins/cache/demo/$1"
  rm -rf "$CFG/plugins/cache"
  mkdir -p "$cache/.claude-plugin"
  printf '{ "name": "demo", "version": "%s" }\n' "$1" > "$cache/.claude-plugin/plugin.json"
  # Both values travel in the ENVIRONMENT rather than argv — OS-6: a stdin program given
  # a file argument can end up executing that file instead. A .json argument happens to
  # be safe today (no shebang), but relying on that is relying on the input never being
  # a script, and this fixture exists precisely because such assumptions do not hold.
  REC="$CFG/plugins/installed_plugins.json" CACHE="$cache" "$PY" - <<'PY'
import json, os
json.dump({"version": 2, "plugins": {"demo@mk": [
    {"scope": "user", "installPath": os.environ["CACHE"], "version": "x",
     "gitCommitSha": "0000000000000000000000000000000000000000"}]}},
    open(os.environ["REC"], "w", encoding="utf-8"))
PY
}

read_version() { ( . "$TMP/fn.sh"; cached_version demo@mk ) | awk '$1=="user"{print $2}'; }

# --- POSITIVE: the discriminator reads what is actually in the cache ---------------
make_case 1.3.32
got=$(read_version)
if [ "$got" = "1.3.32" ]; then ok "the cached version is read from the install path"
else bad "expected 1.3.32, got '$got'"; fi

# --- NEGATIVE, the load-bearing half: foreign content must NOT read as the pin -----
# A cache whose content says 1.1.2 under a pin of v1.3.32 is the repo-move case the
# provenance check was built for. If the discriminator returned the PIN here instead of
# the CONTENT, a stale-record NOTE would be printed over a real foreign-content defect —
# the check would have been softened into silence rather than sharpened.
make_case 1.1.2
got=$(read_version)
if [ "$got" = "1.1.2" ]; then ok "foreign content reports its own version, not the pin's"
else bad "foreign content masked: got '$got'"; fi

# --- NEGATIVE: an unreadable cache must look unreadable, not like agreement --------
rm -rf "$CFG/plugins/cache"
got=$(read_version)
if [ -z "$got" ]; then ok "a missing cache yields an empty answer, never a match"
else bad "missing cache produced '$got' — absence must look absent"; fi

# --- a project record of ANOTHER project is not this brain's install ---------------
# Measured 2026-10-18: a stale project-scope record of a second project turned this
# brain's run red. Planted: one record for this brain, one for another project.
sed -n '/^recorded_sha() {/,/^}/p' "$HERE/brain-update.sh" > "$TMP/rec.sh"
mkdir -p "$TMP/this" "$TMP/other"
REC="$CFG/plugins/installed_plugins.json" THIS="$TMP/this" OTHER="$TMP/other" "$PY" - <<'PY'
import json, os
json.dump({"version": 2, "plugins": {"demo@mk": [
    {"scope": "project", "projectPath": os.environ["OTHER"], "gitCommitSha": "aaaa"},
    {"scope": "project", "projectPath": os.environ["THIS"], "gitCommitSha": "bbbb"},
    {"scope": "user", "gitCommitSha": "cccc"}]}},
    open(os.environ["REC"], "w", encoding="utf-8"))
PY
got=$( ( . "$TMP/rec.sh"; BRAIN="$TMP/this"; recorded_sha demo@mk ) | tr '\n' ' ')
if [ "$got" = "project bbbb user cccc " ]; then ok "another project's record is left out, this brain's and user's stay"
else bad "expected 'project bbbb user cccc', got '$got'"; fi
got=$( ( . "$TMP/rec.sh"; BRAIN=""; recorded_sha demo@mk ) | wc -l | tr -d ' ')
if [ "$got" = "3" ]; then ok "without a brain root every record is checked (control)"
else bad "control: expected 3 records without a root, got $got"; fi

# --- the three ways a path is NOT a brain must not share one outcome --------------
# Measured 2026-09-02: started from the plugin cache without BRAIN_UPDATE_ROOT, the root
# resolved beside the cache. Everything downstream silently did nothing, git emitted one
# bare `fatal:` from the only call lacking a stderr redirect, and the run still printed
# DONE and exited 0. Each state now names itself and exits non-zero. The probes run the
# real script: the checks sit directly after the cd, so nothing else executes.
UPD="$(cd "$(dirname "$0")" && pwd)/brain-update.sh"
probe_root() { # $1 label, $2 dir, $3 expected substring
  local out rc d="$2"
  command -v cygpath >/dev/null 2>&1 && d="$(cygpath -w "$d")"
  out=$(BRAIN_UPDATE_ROOT="$d" bash "$UPD" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then bad "$1: exited 0 — a non-brain must never report success"; return; fi
  case "$out" in
    *DONE*) bad "$1: printed DONE over a FAIL"; return ;;
  esac
  case "$out" in
    *"$3"*) ok "$1" ;;
    *) bad "$1: wrong message: $(printf %s "$out" | head -1)" ;;
  esac
}

NB=$(mktemp -d)                       # not a git repository at all
probe_root "no brain at the path names itself" "$NB" "not a git repository"

NC=$(mktemp -d)                       # a git repo, but no core/
git -c init.defaultBranch=main init -q "$NC"
probe_root "a brain without core/ names itself" "$NC" "has no core/ directory"

NU=$(mktemp -d)                       # a git repo with an uninitialised core/
git -c init.defaultBranch=main init -q "$NU"; mkdir -p "$NU/core"
probe_root "an uninitialised core/ names itself" "$NU" "not a git repository — submodule not initialised"

rm -rf "$NB" "$NC" "$NU"

# --- core/ moves only on a fresh pin, and never backwards --------------------------
# The real script runs against a fake brain: core/ committed as a submodule with a
# .gitmodules entry, a `claude` stub (STUB_MKT_FAIL names the marketplaces whose refresh
# fails, STUB_PLUG_FAIL=1 fails `claude plugin update`), `gh` stubbed out (nothing is
# pushed). A GitHub URL a case names is redirected to the local origin through git's own
# environment config, so no case touches the network.
SB=$(mktemp -d); ORIG="$SB/origin.git"; STUB="$SB/bin"
git -c init.defaultBranch=main init -q "$SB/src"
for v in 1.0.0 2.0.0; do
  # v2.0.0 ships an instance-data template (step 4b2: reported when the brain lacks the file)
  if [ "$v" = 2.0.0 ]; then
    mkdir -p "$SB/src/templates/rules-instance"; echo '{}' > "$SB/src/templates/rules-instance/demo-data.json"
    git -C "$SB/src" add templates
    # ... and the ledger reconcile (step 4e: a fresh run after the pin move)
    # (its imports and JSON files follow by themselves, fixture_copy.py - the hand list here missed each new import)
    (. "$HERE/fixture-lib.sh"; rm -f "$FIXTURE_COUNT_FILE"; fixture_copy_py "$SB/src" ledger-reconcile.py) || exit 1
    git -C "$SB/src" add .
  fi
  git -C "$SB/src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$v"
  git -C "$SB/src" tag "v$v"
done
git clone -q --bare "$SB/src" "$ORIG"
mkdir -p "$STUB"
cat > "$STUB/claude" <<'SH'
#!/bin/sh
if [ "$1 $2 $3" = "plugin marketplace update" ]; then
  case " ${STUB_MKT_FAIL:-} " in *" $4 "*) exit 1 ;; esac
  exit 0
fi
if [ "$1 $2" = "plugin update" ] && [ -n "${STUB_PLUG_FAIL:-}" ]; then exit 1; fi
# provenance auto-heal: a reinstall rewrites record and content to STUB_HEAL_SHA / STUB_HEAL_VER; without them the
# reinstall "succeeds" and changes nothing (the mismatch survives, as real foreign content would)
if [ "$1 $2" = "plugin install" ] && [ -n "${STUB_HEAL_SHA:-}" ]; then
  PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python   # OS-17
  "$PY" -c 'import json,os,sys
p=os.environ["CLAUDE_CONFIG_DIR"]+"/plugins/installed_plugins.json"
d=json.load(open(p,encoding="utf-8"))
for x in d["plugins"][sys.argv[1]]:
    x["gitCommitSha"]=os.environ["STUB_HEAL_SHA"]
    q=x["installPath"]+"/.claude-plugin/plugin.json"
    json.dump({"name":"brain-core","version":os.environ["STUB_HEAL_VER"]},open(q,"w",encoding="utf-8"))
json.dump(d,open(p,"w",encoding="utf-8"))' "$3"
fi
exit 0
SH
printf '#!/bin/sh\nexit 1\n' > "$STUB/gh"; chmod +x "$STUB/claude" "$STUB/gh"
V1=$(git -C "$SB/src" rev-parse v1.0.0); V2=$(git -C "$SB/src" rev-parse v2.0.0)

mk_brain() { # $1 name, $2 committed core tag, $3 installed plugin version, $4 marketplaces,
             # $5 repo the cached marketplace entry names ("" = no marketplace.json)
  local B="$SB/$1" C="$SB/$1.cfg" mk="" sep="" m
  git -c init.defaultBranch=main init -q "$B"
  git clone -q "$ORIG" "$B/core"; git -C "$B/core" checkout -q "tags/$2"
  printf '[submodule "core"]\n\tpath = core\n\turl = https://github.com/arche-goah/agent-brain.git\n' > "$B/.gitmodules"
  git -C "$B" add .gitmodules core 2>/dev/null
  git -C "$B" -c user.name=t -c user.email=t@t commit -q -m base
  mkdir -p "$B/.claude" "$C/plugins"
  for m in $4; do mk="$mk$sep\"$m\":{}"; sep=","; done
  printf '{"extraKnownMarketplaces":{%s},"enabledPlugins":{"brain-core@mk":true}}\n' "$mk" > "$B/.claude/settings.json"
  printf '{"version":2,"plugins":{"brain-core@mk":[{"scope":"project","version":"%s"}]}}\n' "$3" > "$C/plugins/installed_plugins.json"
  if [ -n "$5" ]; then
    mkdir -p "$C/plugins/marketplaces/mk/.claude-plugin"
    printf '{"plugins":[{"name":"brain-core","source":{"source":"github","repo":"%s","ref":"v1.0.0"}}]}\n' "$5" \
      > "$C/plugins/marketplaces/mk/.claude-plugin/marketplace.json"
  fi
}
run_brain() { # $1 name, $2 the GitHub repo redirected to the local origin -> the run's output
  local d="$SB/$1"; command -v cygpath >/dev/null 2>&1 && d="$(cygpath -w "$d")"
  # an identity for the pin commit: a CI runner has none (measured 2026-12-06 on ubuntu-latest: "empty ident name",
  # the pin commit failed and the alpha cases went red while macOS, with a global identity, stayed green)
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  PATH="$STUB:$PATH" CLAUDE_CONFIG_DIR="$SB/$1.cfg" BRAIN_UPDATE_ROOT="$d" GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0="url.$ORIG.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/${2:-none/none}.git" bash "$UPD" 2>&1
}
commits() { git -C "$SB/$1" rev-list --count HEAD; }

# 1. every refresh fails (measured 2026-10-22: the cached plugin said 1.0.0 while the brain
#    sat on v2.0.0 - the run checked out the OLD tag and pushed it).
mk_brain stale v2.0.0 1.0.0 "mk" ""
out=$(STUB_MKT_FAIL="mk" STUB_PLUG_FAIL=1 run_brain stale)
if [ "$(git -C "$SB/stale/core" rev-parse HEAD)" != "$V2" ]; then
  bad "stale marketplace: core/ moved off v2.0.0 to the cached pin"
else case "$out" in
  *"core NOT moved"*"marketplace mk was not refreshed"*) ok "stale marketplace: core/ stays, the FAIL line names the marketplace" ;;
  *) bad "stale marketplace: core/ stayed, but no FAIL naming it: $(printf %s "$out" | grep -a -m1 'core NOT')" ;;
esac; fi

# 2. the cached entry names ANOTHER repo (review of #76, gap 1): nothing re-pointed, nothing committed.
mk_brain repoint v2.0.0 1.0.0 "mk" "old-owner/old-repo"
n0=$(commits repoint); o0=$(git -C "$SB/repoint/core" remote get-url origin)   # (git keeps a local path in its own form)
out=$(STUB_MKT_FAIL="mk" run_brain repoint old-owner/old-repo)
decl=$(git -C "$SB/repoint" config -f .gitmodules submodule.core.url)
if [ "$decl" != "https://github.com/arche-goah/agent-brain.git" ] || [ "$(git -C "$SB/repoint/core" remote get-url origin)" != "$o0" ]; then
  bad "stale pin re-pointed the core repo: .gitmodules '$decl'"
elif [ "$(commits repoint)" != "$n0" ]; then
  bad "stale pin: the run committed something ($(git -C "$SB/repoint" log -1 --format=%s))"
else case "$out" in
  *"NOT re-pointed to old-owner/old-repo"*) ok "stale pin naming another repo: origin and .gitmodules untouched, nothing committed" ;;
  *) bad "stale pin: untouched, but the run does not say so" ;;
esac; fi

# 2b. the other channel at user level (trial in a new brain, 2026-12-31): the template's unfilled placeholder is no channel,
#     and what the brain itself switches off is off; two that are really on are still refused.
both() { # $1 name, $2 the brain's enabledPlugins, $3 those of settings.local.json
  mk_brain "$1" v2.0.0 2.0.0 "mk" ""
  printf '{"extraKnownMarketplaces":{"mk":{},"<your-org>":{}},"enabledPlugins":%s}\n' "$2" > "$SB/$1/.claude/settings.json"
  printf '{"enabledPlugins":{"brain-core-next@mk":true}}\n' > "$SB/$1.cfg/settings.json"
  [ -z "$3" ] || printf '{"enabledPlugins":%s}\n' "$3" > "$SB/$1/.claude/settings.local.json"
  run_brain "$1"
}
for c in 'unfilled|{"brain-core@<your-org>":true}||no' 'offhere|{"brain-core-next@mk":false,"brain-core@mk":true}||no' \
  'offlocal|{"brain-core@mk":true}|{"brain-core-next@mk":false}|no' 'reallyboth|{"brain-core@mk":true}||yes'; do
  IFS='|' read -r n here local want <<< "$c"
  out=$(both "$n" "$here" "$local"); got=no; case "$out" in *"both brain-core AND"*) got=yes ;; esac
  note=no; case "$out" in *"NOTE not filled in, left out: brain-core@<your-org>"*) note=yes ;; esac
  [ "$note" = "$([ "$n" = unfilled ] && echo yes || echo no)" ] || got="placeholder note: $note"
  [ "$got" = "$want" ] && ok "two channels, $n: refused = $want" || bad "two channels, $n: refused = $got, wanted $want: $(printf %s "$out" | tail -3)"
done

# 3. refreshed marketplace, failed plugin update, entry without a ref (gap 2a): the installed
#    version is stale as well - no move.
mk_brain plugfail v2.0.0 1.0.0 "mk" ""
out=$(STUB_PLUG_FAIL=1 run_brain plugfail)
if [ "$(git -C "$SB/plugfail/core" rev-parse HEAD)" != "$V2" ]; then
  bad "failed plugin update: core/ moved v2.0.0 -> v1.0.0"
else case "$out" in
  *"plugin brain-core@mk was not updated"*) ok "failed plugin update: core/ stays, the FAIL line names the plugin" ;;
  *) bad "failed plugin update: core/ stayed, but no FAIL naming it" ;;
esac; fi

# 4. every refresh fine, but the target is OLDER than the committed core (gap 2b, the direction
#    check): whatever named the old tag, no automatic downgrade.
mk_brain older v2.0.0 1.0.0 "mk" ""
out=$(run_brain older)
if [ "$(git -C "$SB/older/core" rev-parse HEAD)" != "$V2" ]; then
  bad "downgrade: core/ moved v2.0.0 -> v1.0.0 on a fresh run"
else case "$out" in
  *"older than the core this brain committed"*"roll back"*) ok "downgrade refused with the rollback command" ;;
  *) bad "downgrade: core/ stayed, but no FAIL line with the rollback" ;;
esac; fi

# 5. an UNRELATED marketplace fails, the core's own refreshed (gap 3): the core still moves forward.
mk_brain other v1.0.0 2.0.0 "mk other" ""
out=$(STUB_MKT_FAIL="other" run_brain other)
if [ "$(git -C "$SB/other/core" rev-parse HEAD)" != "$V2" ]; then
  bad "an unrelated failed marketplace blocked the core move: $(printf %s "$out" | grep -a -m1 'core')"
else case "$out" in
  *"core NOT moved"*) bad "core moved, but a FAIL line still blamed a marketplace" ;;
  *"WARN marketplace other not refreshed"*) ok "an unrelated failed marketplace does not block core/ (v1.0.0 -> v2.0.0)" ;;
  *) bad "core moved, but the failed marketplace was not reported" ;;
esac; fi
# 6. the new core ships a template the brain lacks: named with its copy command (2026-10-27,
#    class-gate.json reached no existing brain) ...
case "$out" in
  *"WARN instance data .claude/rules/demo-data.json missing"*"cp core/templates/rules-instance/demo-data.json"*)
    ok "a template without its instance file is named with the copy command" ;;
  *) bad "missing instance data not reported: $(printf %s "$out" | grep -a -m1 'demo-data')" ;;
esac
# ... and a brain that has the file hears nothing about it (control).
mk_brain hasdata v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/hasdata/.claude/rules"; echo '{}' > "$SB/hasdata/.claude/rules/demo-data.json"
out=$(run_brain hasdata)
case "$out" in
  *"demo-data.json missing"*) bad "instance data present, still reported missing" ;;
  *) ok "instance data present: no report (control)" ;;
esac
# 7. the pin moves and a registered ledger entry's check passes (audit-audit 2026-11-02, package D: such entries
#    stayed listed as open work for up to 17 sessions): a fresh reconcile runs and names the count ...
case "$out" in
  *"ledger reconcile after the pin move"*) bad "a brain without registered ledgers got a reconcile line (control)" ;;
  *) ok "no registered ledgers: no reconcile line (control)" ;;
esac
mk_brain ledger v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/ledger/.claude/rules" "$SB/ledger/docs"
printf '%s\n' '{"ledgers": ["docs/l.md"], "allowed": ["test"]}' > "$SB/ledger/.claude/rules/ledgers.json"
printf '%s\n' '- [ ] **shipped** — derived (2026-10-01)' '  id: shipped' '  check: test -f docs/l.md' > "$SB/ledger/docs/l.md"
out=$(run_brain ledger)
case "$out" in
  *"NOTE ledger reconcile after the pin move: 1 open entr"*) ok "pin move: a fresh reconcile names the green entry" ;;
  *) bad "pin move: no fresh reconcile count: $(printf %s "$out" | grep -a -m1 'ledger')" ;;
esac
[ -f "$SB/ledger/.claude-state/ledger-reconcile.json" ] && ok "pin move: the reconcile wrote its result for open-items" \
  || bad "pin move: no .claude-state/ledger-reconcile.json"
# 7. provenance auto-heal (2026-11-02): the cache record names an old commit and its content an old version
#    while the pin names v2.0.0. With a reinstall that fixes it, the run heals and re-checks; with one that changes
#    nothing (foreign content stays), the FAIL line stays.
mk_prov() { # $1 name: brain on v2.0.0, plugin record at v1.0.0's commit and content 1.0.0, pin v2.0.0
  local C="$SB/$1.cfg" ip
  mk_brain "$1" v2.0.0 2.0.0 "mk" "arche-goah/agent-brain"
  printf '{"plugins":[{"name":"brain-core","source":{"source":"github","repo":"arche-goah/agent-brain","ref":"v2.0.0"}}]}\n' \
    > "$C/plugins/marketplaces/mk/.claude-plugin/marketplace.json"
  mkdir -p "$C/plugins/cache/brain-core/.claude-plugin"
  printf '{"name":"brain-core","version":"1.0.0"}\n' > "$C/plugins/cache/brain-core/.claude-plugin/plugin.json"
  ip="$C/plugins/cache/brain-core"; command -v cygpath >/dev/null 2>&1 && ip="$(cygpath -m "$ip")"
  printf '{"version":2,"plugins":{"brain-core@mk":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' \
    "$V1" "$ip" > "$C/plugins/installed_plugins.json"
}
mk_prov healme
out=$(STUB_HEAL_SHA="$V2" STUB_HEAL_VER="2.0.0" run_brain healme arche-goah/agent-brain)
case "$out" in
  *"provenance auto-heal: was 1.0.0"*) ok "provenance mismatch: the run reinstalls, re-checks and reports it healed" ;;
  *) bad "no auto-heal line: $(printf %s "$out" | grep -a -m2 'brain-core@mk')" ;;
esac
case "$out" in
  *"cache provenance mismatch"*) bad "a healed mismatch still printed FAIL" ;;
  *) ok "a healed mismatch leaves no FAIL line" ;;
esac
mk_prov foreign
out=$(run_brain foreign arche-goah/agent-brain)
case "$out" in
  *"cache provenance mismatch"*"auto-heal tried a reinstall"*) ok "a mismatch that survives the reinstall stays FAIL (negative control)" ;;
  *) bad "surviving mismatch not FAIL: $(printf %s "$out" | grep -a -m2 'brain-core@mk')" ;;
esac
# 8. commit by path (2026-11-25: the session start now runs this beside another session's work): a file
#    another session staged stays staged and out of the pin commit.
mk_brain bypath v1.0.0 2.0.0 "mk" ""
echo other > "$SB/bypath/foreign.txt"; git -C "$SB/bypath" add foreign.txt
out=$(run_brain bypath)
if [ "$(git -C "$SB/bypath/core" rev-parse HEAD)" != "$V2" ]; then
  bad "commit by path: core/ did not move: $(printf %s "$out" | grep -a -m1 'core')"
elif git -C "$SB/bypath" show --name-only --format= HEAD | grep -aqx foreign.txt; then
  bad "commit by path: the pin commit swept in another session's staged file"
elif ! git -C "$SB/bypath" diff --cached --name-only | grep -aqx foreign.txt; then
  bad "commit by path: the foreign file is no longer staged"
else
  ok "commit by path: the pin commit holds core only, a foreign staged file stays staged"
fi
# 9. the pin commit fails (index locked by another session's commit, #670 review 2026-11-25): FAIL and rc 1, never DONE.
mk_brain locked v1.0.0 2.0.0 "mk" ""
touch "$SB/locked/.git/index.lock"
out=$(run_brain locked); rc=$?
rm -f "$SB/locked/.git/index.lock"
case "$out" in
  *"FAIL core/ moved but the pin was NOT committed"*) [ "$rc" -ne 0 ] && ok "a failed pin commit is FAIL with rc $rc" || bad "a failed pin commit: FAIL line but rc 0" ;;
  *) bad "a failed pin commit was not reported: $(printf %s "$out" | grep -a -m2 -E 'pin|DONE')" ;;
esac
# 10. an alpha on core/ (operator 2026-12-06: "always update, the alphas come on top"): the PIN moves to the
#     tag, the CHECKOUT goes back on top - merged with the tag when it lacks it ...
mk_brain alpha v1.0.0 2.0.0 "mk" ""
git -C "$SB/alpha/core" -c user.name=t -c user.email=t@t commit -q --allow-empty -m alpha-change
A=$(git -C "$SB/alpha/core" rev-parse HEAD)
out=$(run_brain alpha)
at=$(git -C "$SB/alpha/core" rev-parse HEAD)
[ "$(git -C "$SB/alpha" rev-parse HEAD:core)" = "$V2" ] && ok "alpha: the pin commit names the tag, not the alpha" \
  || bad "alpha: pin is $(git -C "$SB/alpha" rev-parse HEAD:core), not v2.0.0 ($V2); last commit: $(git -C "$SB/alpha" log -1 --format=%s); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-1500)"
if git -C "$SB/alpha/core" merge-base --is-ancestor "$A" "$at" && git -C "$SB/alpha/core" merge-base --is-ancestor "$V2" "$at"; then
  ok "alpha lacking the tag: checkout carries the alpha AND v2.0.0 (stacked)"
else bad "alpha lacking the tag: checkout $at does not carry both: $(printf %s "$out" | grep -a -m3 core)"; fi
# ... and kept as it is when it already carries the tag.
mk_brain alpha2 v1.0.0 2.0.0 "mk" ""
git -C "$SB/alpha2/core" checkout -q tags/v2.0.0
git -C "$SB/alpha2/core" -c user.name=t -c user.email=t@t commit -q --allow-empty -m alpha-on-v2
A2=$(git -C "$SB/alpha2/core" rev-parse HEAD)
out=$(run_brain alpha2)
[ "$(git -C "$SB/alpha2/core" rev-parse HEAD)" = "$A2" ] && [ "$(git -C "$SB/alpha2" rev-parse HEAD:core)" = "$V2" ] \
  && ok "alpha carrying the tag: checkout unchanged, pin v2.0.0" \
  || bad "alpha carrying the tag: checkout or pin wrong (HEAD:core $(git -C "$SB/alpha2" rev-parse HEAD:core), want $V2; last commit: $(git -C "$SB/alpha2" log -1 --format=%s)); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-1500)"
# 11. a run interrupted between the tag checkout and step 5b (train review 2026-12-06, note 6): core/ is left on the
# bare tag, the marker names the alpha, and the next run resumes it - never silent.
mk_brain alpha3 v1.0.0 2.0.0 "mk" ""
git -C "$SB/alpha3/core" -c user.name=t -c user.email=t@t commit -q --allow-empty -m alpha-change
out=$(BRAIN_UPDATE_STOP_BEFORE_5B=1 run_brain alpha3)
m3=$(head -n 1 "$SB/alpha3/.claude-state/core-alpha-restack" 2>/dev/null)
if [ -n "$m3" ] && [ "$(git -C "$SB/alpha3/core" rev-parse HEAD)" = "$V2" ]; then
  ok "interrupted before 5b: core/ on the bare tag, the marker names the alpha"
else bad "interrupted before 5b: marker '$m3', core/ at $(git -C "$SB/alpha3/core" rev-parse HEAD); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-600)"; fi
out=$(run_brain alpha3)
if [ -n "$m3" ] && [ "$(git -C "$SB/alpha3/core" rev-parse HEAD)" = "$m3" ] && [ ! -e "$SB/alpha3/.claude-state/core-alpha-restack" ] \
   && printf %s "$out" | grep -aq "restack RESUMED"; then
  ok "the next run resumes the restack: core/ back on the alpha, said, marker gone"
else bad "next run did not resume: core/ at $(git -C "$SB/alpha3/core" rev-parse HEAD), marker '$m3'; run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-600)"; fi

# 12. an alpha that does not merge onto the new tag (measured 2026-12-12: the conflict path restored core/ to the alpha
#     and step 5 committed and pushed the alpha commit, which no remote holds, as the pin): FAIL, the pin stays on a tag.
mk_brain alpha4 v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/alpha4/core/templates/rules-instance"; echo '{"alpha":1}' > "$SB/alpha4/core/templates/rules-instance/demo-data.json"
git -C "$SB/alpha4/core" add templates
git -C "$SB/alpha4/core" -c user.name=t -c user.email=t@t commit -q -m alpha-conflicting
A4=$(git -C "$SB/alpha4/core" rev-parse HEAD); n4=$(commits alpha4)
out=$(run_brain alpha4)
if [ "$(git -C "$SB/alpha4" rev-parse HEAD:core)" = "$V1" ] && [ "$(commits alpha4)" = "$n4" ] \
   && [ "$(git -C "$SB/alpha4/core" rev-parse HEAD)" = "$A4" ] && printf %s "$out" | grep -aq "does not merge cleanly"; then
  ok "alpha that does not merge: FAIL, alpha left on core/, the pin NOT moved to the alpha"
else bad "conflicting alpha: pin $(git -C "$SB/alpha4" rev-parse HEAD:core) (want $V1), last commit: $(git -C "$SB/alpha4" log -1 --format=%s); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-800)"; fi
# review of #1009, note 3: a local, unpushed v* tag on that alpha is no release - the pin still stays on a tag
mk_brain alpha5 v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/alpha5/core/templates/rules-instance"; echo '{"alpha":1}' > "$SB/alpha5/core/templates/rules-instance/demo-data.json"
git -C "$SB/alpha5/core" add templates
git -C "$SB/alpha5/core" -c user.name=t -c user.email=t@t commit -q -m alpha-conflicting
git -C "$SB/alpha5/core" tag v9.9.9-local
A5=$(git -C "$SB/alpha5/core" rev-parse HEAD); n5=$(commits alpha5)
out=$(run_brain alpha5)
if [ "$(git -C "$SB/alpha5" rev-parse HEAD:core)" = "$V1" ] && [ "$(commits alpha5)" = "$n5" ] \
   && [ "$(git -C "$SB/alpha5/core" rev-parse HEAD)" = "$A5" ]; then
  ok "alpha carrying a local v* tag that does not merge: the pin NOT moved to the alpha"
else bad "locally tagged alpha: pin $(git -C "$SB/alpha5" rev-parse HEAD:core) (want $V1), last commit: $(git -C "$SB/alpha5" log -1 --format=%s); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-800)"; fi
# negative control: a core/ that sits on a released tag the brain has not committed is still committed
mk_brain bytag v1.0.0 2.0.0 "mk" ""
git -C "$SB/bytag/core" checkout -q tags/v2.0.0
out=$(run_brain bytag)
[ "$(git -C "$SB/bytag" rev-parse HEAD:core)" = "$V2" ] && ok "negative control: core/ on a released tag is committed as the pin" \
  || bad "core/ on v2.0.0 not committed: pin $(git -C "$SB/bytag" rev-parse HEAD:core); run output: $(printf %s "$out" | tr "\n" "|" | cut -c1-800)"

# 13. declared core branches: the stack is built new on the tag from them (2026-12-17: the tag merged under the old stack
#     met earlier versions of its own commits, at 2.1.15 and 2.1.16). feat/one goes on top, feat/two conflicts with the tag
#     and is left out by name, feat/rel is in the tag already, an undeclared commit is named and stays reachable.
W13="$SB/w13"; git clone -q "$ORIG" "$W13"
g13() { git -C "$W13" -c user.name=t -c user.email=t@t "$@"; }
g13 checkout -q -b feat/one v1.0.0; echo one > "$W13/one.txt"; g13 add one.txt; g13 commit -q -m one; g13 push -q origin feat/one
g13 checkout -q -b feat/two v1.0.0; mkdir -p "$W13/templates/rules-instance"; echo '{"two":1}' > "$W13/templates/rules-instance/demo-data.json"
g13 add templates; g13 commit -q -m two; g13 push -q origin feat/two
g13 push -q origin v1.0.0:refs/heads/feat/rel
ONE=$(g13 rev-parse feat/one)
mk_brain alpha13 v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/alpha13/.claude/rules"
printf '%s\n' '{"alpha":{"a":{"kind":"unreleased","core_branch":"feat/one"},"b":{"kind":"unreleased","core_branch":"feat/two"},"c":{"kind":"unreleased","core_branch":"feat/rel"}}}' > "$SB/alpha13/.claude/rules/local-machinery.json"
c13() { git -C "$SB/alpha13/core" -c user.name=t -c user.email=t@t "$@"; }
# the running stack: an EARLIER version of what v2.0.0 ships (the old way stops here with a conflict) and a commit of its own
mkdir -p "$SB/alpha13/core/templates/rules-instance"; echo '{"early":1}' > "$SB/alpha13/core/templates/rules-instance/demo-data.json"
c13 add templates; c13 commit -q -m early-version; c13 commit -q --allow-empty -m undeclared-work
OLD13=$(c13 rev-parse HEAD)
out=$(run_brain alpha13); at=$(c13 rev-parse HEAD)
if [ "$(git -C "$SB/alpha13" rev-parse HEAD:core)" = "$V2" ] && c13 merge-base --is-ancestor "$ONE" "$at" && c13 merge-base --is-ancestor "$V2" "$at"; then
  ok "declared branches: pin v2.0.0, the stack built new on it carries feat/one"
else bad "declared branches: core/ at $at, pin $(git -C "$SB/alpha13" rev-parse HEAD:core); $(printf %s "$out" | grep -a core | tr "\n" "|" | cut -c1-800)"; fi
[ "$(cat "$SB/alpha13/core/templates/rules-instance/demo-data.json")" = '{}' ] && ok "declared branches: the early version is gone, the released one stands" \
  || bad "declared branches: demo-data.json is $(cat "$SB/alpha13/core/templates/rules-instance/demo-data.json")"
case "$out" in *"feat/two"*"conflicts with the stack"*"demo-data.json"*"left out"*) ok "declared branches: a conflicting branch is left out, named with its file" ;;
  *) bad "declared branches: feat/two not named: $(printf %s "$out" | grep -a 'alpha stack' | tr "\n" "|")" ;; esac
case "$out" in *"no declared branch carries it: "*" undeclared-work"*) ok "declared branches: a commit no branch carries is named" ;;
  *) bad "declared branches: undeclared work lost silently: $(printf %s "$out" | grep -a 'alpha stack' | tr "\n" "|")" ;; esac
[ "$(c13 for-each-ref --format='%(objectname)' 'refs/heads/alpha-stack-before-*')" = "$OLD13" ] \
  && ok "declared branches: the stack before stays reachable as a branch" || bad "declared branches: old stack $OLD13 has no branch"
"$PY" "$HERE/alpha_catch_up.py" --repo "$SB/alpha13" --rebuild tags/v2.0.0 >/dev/null 2>&1
kept=$(c13 for-each-ref --format='%(objectname)' 'refs/heads/alpha-stack-before-*')
case "$kept" in *"$OLD13"*) ok "declared branches: a second rebuild on the same tag keeps the first stack's branch" ;;
  *) bad "declared branches: a second rebuild moved the branch of the first stack: $kept" ;; esac
# review of #1110 (Windows): decided by content, not by subject, and nothing lost without a line
g13 checkout -q -b feat/same v1.0.0; echo p1 > "$W13/p1.txt"; g13 add p1.txt; g13 commit -q -m "gen part 1"
echo p2 > "$W13/p2.txt"; g13 add p2.txt; g13 commit -q -m "$(g13 log -1 --format=%s v2.0.0)"; g13 push -q origin feat/same
printf '%s\n' '{"alpha":{"a":{"kind":"unreleased","core_branch":"feat/one"},"d":{"kind":"unreleased","core_branch":"feat/same"}}}' > "$SB/alpha13/.claude/rules/local-machinery.json"
c13 checkout -q --detach v1.0.0; c13 fetch -q origin; c13 merge -q --no-ff --no-commit origin/feat/one; echo hand > "$SB/alpha13/core/hand.txt"; c13 add hand.txt; c13 commit -q -m "stack one"
out=$("$PY" "$HERE/alpha_catch_up.py" --repo "$SB/alpha13" --rebuild tags/v2.0.0 2>&1 | tr -d '\r'); st=$(printf '%s\n' "$out" | sed -n 's/^STACK //p')
[ -n "$st" ] && c13 cat-file -e "$st:p2.txt" 2>/dev/null && ok "declared branches: a branch whose last subject repeats a released one is stacked" \
  || bad "declared branches: feat/same not stacked: $(printf %s "$out" | tr "\n" "|")"
case "$out" in *"edits made in the merge itself are not carried over (hand.txt)"*) ok "declared branches: an edit inside a merge commit is named with its file" ;;
  *"git too old for --remerge-diff"*) ok "declared branches: an edit inside a merge commit cannot be read by this git, and that is said" ;;
  *) bad "declared branches: the edit inside the merge is lost silently: $(printf %s "$out" | tr "\n" "|")" ;; esac
# every declared branch is in the tag - the normal end of an alpha: core/ ends on the tag, the early version is no conflict
mk_brain done13 v1.0.0 2.0.0 "mk" ""
mkdir -p "$SB/done13/.claude/rules" "$SB/done13/core/templates/rules-instance"
printf '%s\n' '{"alpha":{"c":{"kind":"unreleased","core_branch":"feat/rel"}}}' > "$SB/done13/.claude/rules/local-machinery.json"
echo '{"early":1}' > "$SB/done13/core/templates/rules-instance/demo-data.json"; git -C "$SB/done13/core" add templates
git -C "$SB/done13/core" -c user.name=t -c user.email=t@t commit -q -m early-version
out=$(run_brain done13)
[ "$(git -C "$SB/done13/core" rev-parse HEAD)" = "$V2" ] && [ "$(git -C "$SB/done13" rev-parse HEAD:core)" = "$V2" ] \
  && ok "declared branches: all of them released - core/ ends on the tag" || bad "all released: core/ at $(git -C "$SB/done13/core" rev-parse HEAD); $(printf %s "$out" | grep -a core | tr "\n" "|" | cut -c1-600)"
case "$out" in *"nothing left to stack"*) ok "  ... and says so" ;; *) bad "all released: not said: $(printf %s "$out" | grep -a 'alpha stack' | tr "\n" "|")" ;; esac
# every declared branch conflicts: named on the update's own output
printf '%s\n' '{"alpha":{"b":{"kind":"unreleased","core_branch":"feat/two"}}}' > "$SB/done13/.claude/rules/local-machinery.json"
git -C "$SB/done13/core" checkout -q --detach v1.0.0; git -C "$SB/done13/core" -c user.name=t -c user.email=t@t commit -q --allow-empty -m running
out=$(run_brain done13)
case "$out" in *"alpha stack: !! feat/two"*"left out"*) ok "declared branches: all conflicting - the update names them" ;;
  *) bad "all conflicting: not named: $(printf %s "$out" | grep -a 'core\|alpha' | tr "\n" "|" | cut -c1-600)" ;; esac
case "$out" in *"nothing left to stack"*) bad "all conflicting: the closing line says nothing is left" ;;
  *"nothing stacked: "*"1 branch(es) left out"*) ok "  ... and the closing line says a branch still waits" ;;
  *) bad "all conflicting: no closing line: $(printf %s "$out" | grep -a 'alpha stack' | tr "\n" "|")" ;; esac
# a branch the release holds as ONE squash commit: its two commits in the old stack are not "lost" (no patch-id matches);
# an octopus merge of the old stack is said as unchecked, git's warning is never read as file names
g13 checkout -q -b feat/squash v1.0.0; echo s1 > "$W13/s1.txt"; g13 add s1.txt; g13 commit -q -m "squash part 1"
echo s2 > "$W13/s2.txt"; g13 add s2.txt; g13 commit -q -m "squash part 2"; g13 push -q origin feat/squash
for x in oa ob; do g13 checkout -q -b "$x" v1.0.0; echo "$x" > "$W13/$x.txt"; g13 add "$x.txt"; g13 commit -q -m "$x"; g13 push -q origin "$x"; done
g13 checkout -q --detach v2.0.0; g13 merge -q --squash feat/squash >/dev/null; g13 commit -q -m "squashed (#1)"; g13 push -q origin HEAD:refs/heads/rel-squash
printf '%s\n' '{"alpha":{"s":{"kind":"unreleased","core_branch":"feat/squash"}}}' > "$SB/alpha13/.claude/rules/local-machinery.json"
c13 fetch -q origin; c13 checkout -q --detach origin/feat/squash; c13 commit -q --allow-empty -m "carried by nobody"
c13 merge -q --no-ff -m octopus origin/oa origin/ob >/dev/null
out=$("$PY" "$HERE/alpha_catch_up.py" --repo "$SB/alpha13" --rebuild origin/rel-squash 2>&1 | tr -d '\r')
case "$out" in *"carries it: "*"squash part"*) bad "squashed branch: its commits are called lost: $(printf %s "$out" | tr "\n" "|")" ;;
  *"carries it: "*" oa"*"nothing left to stack"*) ok "declared branches: commits the release holds as one squash are not called lost, others still are" ;;
  *) bad "squashed branch: $(printf %s "$out" | tr "\n" "|")" ;; esac
case "$out" in *"(diff:"*|*"warning:"*) bad "octopus merge: git's warning read as file names: $(printf %s "$out" | tr "\n" "|")" ;;
  *"were not checked (a merge of 3 parents"*) ok "declared branches: an octopus merge is said as unchecked" ;;
  *) bad "octopus merge: not named: $(printf %s "$out" | tr "\n" "|")" ;; esac
[ "$(c13 worktree list | wc -l | tr -d " ")" = 1 ] && ok "declared branches: the build worktree is gone" || bad "worktree left: $(c13 worktree list)"

rm -rf "$SB"

echo
if (( fails )); then echo "brain-update-test: $fails FAILURE(S)"; exit 1; fi
echo "brain-update-test: all checks passed"
