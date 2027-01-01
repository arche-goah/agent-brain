#!/usr/bin/env bash
# brain-update.sh — ONE command that brings a brain to the released state.
#
# Operator order 2026-08-13: the human never has to know which channel carries
# what (marketplace pin, plugin cache, core/ submodule, ecosystem record) — they
# say "update", this runs, at the end everything consumes the same released tag.
#
# What it does, in order, all idempotent:
#   1. refresh every marketplace named in the brain's settings
#   2. update every ENABLED plugin of those marketplaces (claude CLI channel),
#      then verify each plugin cache's PROVENANCE (commit SHA vs the pinned source)
#   3. put the core/ submodule on the tag the plugin channel resolved
#      (the marketplace pin — both channels ship the same repo, same tag)
#   4. refresh config/ecosystem.json if the brain carries one
#   5. commit the moved pin in the brain repo; push only if the repo is private
#      (push rule 2026-08-13: own private brain main is free, anything else is not)
#   6. say whether a Claude Code restart is needed (plugin changes only apply then)
#
# Safe to run twice: a current brain prints "already up to date" and changes nothing.
# Needs: git, python3, claude CLI, gh (push visibility check only — skipped without it).
set -uo pipefail

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, and the Microsoft Store ships a `python3` STUB that resolves in PATH but
# does not run — so probe by RUNNING it, never with `command -v` (measured 2026-08-14:
# a colleague brain had no working `python3`, every reader below returned empty and
# brain-update.sh printed DONE without having done anything).
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

# Brain root = two levels above this script (core/scripts/ -> brain).
# BRAIN_UPDATE_ROOT overrides it (tests, running a checkout copy against a brain).
SELF="$(cd "$(dirname "$0")" && pwd)"
BRAIN="${BRAIN_UPDATE_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$BRAIN" || { echo "FAIL cannot cd to brain root"; exit 1; }

# WHERE AM I? Three states that must not share one outcome (measured 2026-09-02): run
# from the plugin cache without BRAIN_UPDATE_ROOT, the root resolves two levels above the
# script — beside the cache, not into a brain. Every later step then silently did nothing,
# git printed one bare `fatal:` from the only call without a stderr redirect, and the run
# still ended in DONE with exit 0. A cd that succeeds proves the directory exists, nothing
# more; each of the three ways this is not a brain now names itself and exits.
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "FAIL no brain at $BRAIN — that path is not a git repository."
  echo "     If you started this script from the plugin cache or a bare checkout, point it"
  echo "     at the brain: BRAIN_UPDATE_ROOT=<brain-root> bash <this script>"
  exit 1
fi
if [ ! -d core ]; then
  echo "FAIL brain at $BRAIN has no core/ directory — there is no submodule to align."
  exit 1
fi
# `git -C core rev-parse --git-dir` is NOT the test here: git walks upwards, so inside a
# brain an EMPTY core/ answers with the superproject and the probe reports a healthy
# submodule. An initialised submodule has its own core/.git (file or directory); that is
# the thing being asked about.
if [ ! -e core/.git ]; then
  echo "FAIL core/ at $BRAIN exists but is not a git repository — submodule not initialised."
  echo "     git -C \"$BRAIN\" submodule update --init core"
  exit 1
fi
CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
changed=0; plugin_moved=0; failed=0; alpha_stack=""
mkt_failed=""; plug_failed=""   # marketplaces / plugins this run could not refresh (their cached state is not a pin)

# -- settings readers (user, project, local; the later one wins) ---------------------------------
# Every reader ends in `tr -d '\r'`: Windows Python writes CRLF to pipes, and MSYS
# `$(...)` only strips the TRAILING CR — in a multi-line list every item except the
# last keeps its `\r` through word splitting, so plugin-id lookups fail silently
# (measured 2026-08-13, Windows brain: `brain-core@arche-goah` reported "not
# installed" while installed at 1.9.0; on a stale brain the update would no-op and
# still print DONE). Same class effect-check guards with `pver=${pver%$'\r'}`.
# One reader of the layers (scripts/settings_layers.py): what the brain switches off stays off although the user layer has it
# on, and settings.local.json counts. A `<your-org>` of the template that nobody filled in names nothing: a new brain on a
# machine with brain-core-next at user level read as "both channels enabled" and its first update ended there (2026-12-31).
_layers() { # $1 = marketplaces | plugins | unfilled
  "$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import settings_layers as L
kind = sys.argv[2]
if kind != "marketplaces":
    names = [k for k, v in L.enabled_plugins(".").items() if v]
else:
    names = dict.fromkeys(n for p, _ in reversed(L.layers(".")) for n in ((L.read(p) or {}).get("extraKnownMarketplaces") or {}))
print("\n".join(n for n in names if ("<" in n) == (kind == "unfilled")))
' "$SELF" "$1" | tr -d '\r'
}
unfilled_plugins() { _layers unfilled; }   # the template's `brain-core@<your-org>`, still as shipped
marketplaces() { _layers marketplaces; }
enabled_plugins() { _layers plugins; }

installed_version() { # $1 = plugin id (name@marketplace)
  "$PY" -c '
import json, os, sys
try:
    with open(os.path.join(sys.argv[1], "plugins", "installed_plugins.json"), encoding="utf-8") as f:
        d = json.load(f)
    sys.path.insert(0, sys.argv[4])
    from plugin_records import own_record
    print((own_record((d.get("plugins") or {}).get(sys.argv[2]), sys.argv[3]) or {}).get("version", ""))
except Exception:
    print("")
' "$CFG" "$1" "$BRAIN" "$SELF" | tr -d '\r'
}

recorded_sha() { # $1 = plugin id -> one "scope sha" line PER install record.
  # A plugin can be installed at several scopes (user + project) and the records
  # are independent — reading only the first entry lets a stale record mask a
  # healed one and vice versa (measured 2026-08-13: a fresh user-scope reinstall
  # recorded the correct sha, but a stale project-scope duplicate sat at index 0
  # and kept the check red; the reverse masking is just as possible).
  # A project-scope record of ANOTHER project is not this brain's install: it neither
  # loads here nor can this run fix it (measured 2026-10-18: a 1.3.41 record of a second
  # project on the same machine turned this brain's run into "NOT fully on the released
  # state" while its own records matched the pin).
  "$PY" -c '
import json, os, sys
try:
    with open(os.path.join(sys.argv[1], "plugins", "installed_plugins.json"), encoding="utf-8") as f:
        d = json.load(f)
    for x in (d.get("plugins") or {}).get(sys.argv[2]) or []:
        pp = x.get("projectPath")
        if pp and sys.argv[3] and os.path.realpath(pp) != os.path.realpath(sys.argv[3]):
            continue
        print((x.get("scope") or "?") + " " + x.get("gitCommitSha", ""))
except Exception:
    pass
' "$CFG" "$1" "${BRAIN:-}" | tr -d '\r'
}

# The version string INSIDE the cached plugin, read from the cache directory the record
# names. This is the discriminator the provenance check lacked: the recorded sha and the
# cached content are two independent facts, and only one of them describes what actually
# loads. Empty when the path or the file is unreadable — an absent answer must look
# absent, never like agreement.
cached_version() {   # $1 = plugin@marketplace
  "$PY" -c '
import json, os, sys
try:
    with open(os.path.join(sys.argv[1], "plugins", "installed_plugins.json"), encoding="utf-8") as f:
        d = json.load(f)
    for x in (d.get("plugins") or {}).get(sys.argv[2]) or []:
        pp = x.get("projectPath")
        if pp and sys.argv[3] and os.path.realpath(pp) != os.path.realpath(sys.argv[3]):
            continue                                  # another project: see recorded_sha
        p = os.path.join(x.get("installPath", ""), ".claude-plugin", "plugin.json")
        try:
            with open(p, encoding="utf-8") as g:
                print((x.get("scope") or "?") + " " + (json.load(g).get("version") or ""))
        except Exception:
            print((x.get("scope") or "?") + " ")
except Exception:
    pass
' "$CFG" "$1" "${BRAIN:-}" | tr -d '\r'
}

echo "=== brain-update: $BRAIN ==="

# A list producer feeding a loop is a CHECKER'S INPUT: when it comes back empty every
# loop below runs zero times, the script reaches its summary having done nothing, and
# prints "DONE — already up to date." Measured once in this very script already
# (2026-08-14, the Windows python3 stub: DONE without doing anything) — the interpreter
# was fixed, the SHAPE was not. Emptiness is never normal here: a brain with neither a
# known marketplace nor an enabled plugin cannot be running this script.
mkts=$(marketplaces)
plugs=$(enabled_plugins)
unfilled=$(unfilled_plugins)
[ -z "$unfilled" ] || echo "NOTE not filled in, left out: ${unfilled//$'\n'/, } (.claude/settings.json) - put your marketplace's name in place of <...>"
if [ -z "$mkts" ] && [ -z "$plugs" ]; then
  echo "FAIL no marketplaces AND no enabled plugins read from the settings — nothing was updated."
  [ -n "$unfilled" ] || echo "     Either the settings are unreadable or $PY does not run; this is NOT an up-to-date brain."
  exit 1
fi

# 1) marketplaces
for m in $mkts; do
  if claude plugin marketplace update "$m" >/dev/null 2>&1; then
    echo "OK   marketplace $m refreshed"
  else
    echo "WARN marketplace $m not refreshed (offline? CLI missing?) — continuing with its cached state; no core/ pin is taken from it"
    mkt_failed="$mkt_failed $m"
  fi
done

# 2) plugins
for p in $plugs; do
  before=$(installed_version "$p")
  out=$(claude plugin update "$p" 2>&1); rc=$?
  after=$(installed_version "$p")
  if [ "$rc" -ne 0 ]; then
    # Its installed version is then the cache's memory too: for a marketplace entry without a
    # ref that version IS the core tag (reproduced on the PR review, 2026-10-22: a refreshed
    # marketplace, a failed plugin update, core v2.0.0 -> v1.0.0 with rc 0).
    echo "WARN plugin $p not updated (claude plugin update rc $rc) — its installed version ${after:-?} may be stale"
    plug_failed="$plug_failed $p"
  elif [ -n "$after" ] && [ "$after" != "$before" ]; then
    echo "OK   plugin $p ${before:-?} -> $after"
    plugin_moved=1; changed=1
  elif printf '%s' "$out" | grep -qi "updated"; then
    echo "OK   plugin $p updated (version unchanged in record)"
    plugin_moved=1; changed=1
  else
    echo "OK   plugin $p already current (${after:-not installed})"
  fi
done

# 2b) an alpha restack an earlier run left unfinished (stopped between the tag checkout of step 3 and step 5b: killed,
#     timed out, the machine slept). Step 3 writes the alpha's commit to RESTACK before it moves core/ to the bare tag and
#     5b removes it once the alpha is back; a RESTACK still there names an alpha left off - resumed here, never silent
#     (train review of 2026-12-06, note 6: the alpha was reachable only through the sha printed in the terminal).
RESTACK=".claude-state/core-alpha-restack"
if [ -s "$RESTACK" ]; then
  rs=$(head -n 1 "$RESTACK" | tr -d '\r\n ')
  if [ "$(git -C core rev-parse -q --verify HEAD 2>/dev/null)" = "$rs" ]; then
    rm -f "$RESTACK"
  elif [ -z "$(git -C core status --porcelain 2>/dev/null | head -n 1)" ] && git -C core checkout -q "$rs" 2>/dev/null; then
    echo "OK   core alpha restack RESUMED: an earlier run stopped before the alpha went back on top - checkout ${rs:0:12}"
    rm -f "$RESTACK"
  else
    echo "FAIL core alpha restack unfinished: an earlier run left core/ off its alpha ${rs:0:12} and it cannot be checked out now (local changes?) - git -C core checkout $rs"
    failed=1
  fi
fi

# 3) core/ submodule onto the same released tag the plugin channel resolved.
#    Convention: the core plugin and the core/ submodule are the SAME repo, same
#    tag — and the MARKETPLACE PIN is the single source of truth for both: its
#    entry names repo AND ref. The submodule is aligned to the pinned repo BEFORE
#    the tag resolves, on EVERY layer that names the repo: the submodule's own
#    origin remote, the superproject config, and the .gitmodules DECLARATION —
#    a fresh clone reads only the declaration, so a live-only fix leaves every
#    future clone resolving the old repo where the pinned commit does not exist
#    (measured 2026-08-13 right after the public fresh cut). Without a readable
#    pin entry: the installed version names the tag (plugin 1.9.0 <=> tag
#    v1.9.0), nothing is re-pointed.
norm_url() { printf '%s' "$1" | sed -e 's#^git@github\.com:#https://github.com/#' -e 's#\.git$##'; }
marketplace_pin() { # $1 = marketplace name, $2 = plugin name -> "repo ref" or ""
  "$PY" -c '
import json, os, re, sys
p = os.path.join(sys.argv[1], "plugins", "marketplaces", sys.argv[2],
                 ".claude-plugin", "marketplace.json")
try:
    with open(p, encoding="utf-8") as f:
        d = json.load(f)
    for e in d.get("plugins") or []:
        if e.get("name") == sys.argv[3]:
            s = e.get("source") or {}
            repo = s.get("repo") if s.get("source") == "github" else ""
            if s.get("source") == "url":  # HTTPS clone URL form (2026-11-02)
                m = re.search(r"github\.com[:/]+(.+?)(?:\.git)?/?$", s.get("url") or "")
                repo = m.group(1) if m else ""
            if repo:
                print(repo + " " + s.get("ref", ""))
            break
except Exception:
    pass
' "$CFG" "$1" "$2" | tr -d '\r'
}

# 2b) cache provenance (sits here because it reuses marketplace_pin above).
#     The plugin cache is keyed by NAME+VERSION, not by source. After a repo move
#     (the pin now names a different repo that carries the same version string)
#     `claude plugin update/install` no-op on "already at X" and keep FOREIGN
#     content under the right version name — measured 2026-08-13: a brain-core
#     1.0.1 cache from the pre-move repo (content: its release 1.1.2) survived
#     the pin move; output style dead, stale skill channel, while submodule,
#     marketplace checkout and remote tags all verified clean. The version string
#     is a NAME; only the commit SHA ties the cache to the pinned source.
#     The record can also be wrong the OTHER way (measured 2026-08-13, Windows
#     brain, twice): cache content byte-identical to the pinned tag while
#     gitCommitSha still names an old commit (in-place update did not refresh the
#     record; one cache even recorded a commit whose plugin.json says 1.1.2 under
#     a 1.1.4 cache). A mismatch therefore proves ONLY that the record does not
#     describe the pin — foreign content and stale record are indistinguishable
#     from here. The remediation is identical (reinstall rewrites record AND
#     content), so the check stays; the message must not claim more than that.
for p in $(enabled_plugins); do
  recs=$(recorded_sha "$p")
  [ -n "$recs" ] || continue       # not installed: nothing to verify against
  pin=$(marketplace_pin "${p#*@}" "${p%@*}")
  pin_repo="${pin%% *}"
  pin_ref="${pin#* }"
  if [ -z "$pin_repo" ] || [ -z "$pin_ref" ] || [ "$pin_ref" = "$pin" ]; then
    continue                       # no github pin with a ref: no source of truth to compare
  fi
  # Annotated tags peel to the commit on the ^{} line; lightweight tags only have
  # the plain line. installed_plugins.json records the COMMIT sha, so prefer peeled.
  # A read never asks for credentials: a PRIVATE suite repo over anonymous HTTPS made the
  # credential helper open a login window on the operator's screen (measured 2026-10-18,
  # macOS, osxkeychain without a github.com entry). Anonymous first (public repos),
  # then the authenticated gh CLI (private repos), never an interactive prompt.
  want_sha=$(GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true SSH_ASKPASS=true git -c credential.helper= \
      ls-remote "https://github.com/$pin_repo.git" "refs/tags/$pin_ref" "refs/tags/$pin_ref^{}" 2>/dev/null \
    | awk '{ if ($2 ~ /\^\{\}$/) p=$1; else t=$1 } END { if (p) print p; else if (t) print t }')
  if [ -z "$want_sha" ] && command -v gh >/dev/null 2>&1; then
    obj=$(gh api "repos/$pin_repo/git/ref/tags/$pin_ref" --jq '.object.type + " " + .object.sha' 2>/dev/null)
    case "$obj" in
      "tag "*)    want_sha=$(gh api "repos/$pin_repo/git/tags/${obj#tag }" --jq '.object.sha' 2>/dev/null) ;;
      "commit "*) want_sha="${obj#commit }" ;;
    esac
  fi
  if [ -z "$want_sha" ]; then
    echo "WARN plugin $p provenance unverified (cannot resolve $pin_repo@$pin_ref — offline?)"
    continue
  fi
  # EVERY install record is checked — scopes are independent (see recorded_sha).
  while read -r scope have_sha; do
    [ -n "$have_sha" ] || continue # a pre-SHA record: nothing to verify against
    if [ "$have_sha" = "$want_sha" ]; then
      echo "OK   plugin $p ($scope) cache matches its pin ($pin_repo@$pin_ref)"
    else
      # The two states are NOT indistinguishable any more, and telling them apart is
      # the whole value: a stale record is cosmetic, foreign content means the plugin
      # loading right now is not the one the pin names. The discriminator is the
      # version inside the cache, against the version the pin's tag encodes — this
      # ecosystem guarantees tag == plugin.json version, because release-preflight
      # refuses to cut a tag where they differ. Measured 2026-08-31 on two consecutive
      # releases: content 1.3.31 then 1.3.32, both correct, while the record kept the
      # sha of the 1.3.25 install — `claude plugin update` does not rewrite that field,
      # so the check failed on every UPDATED plugin and only ever passed on a freshly
      # installed one.
      have_ver=$(cached_version "$p" | awk -v s="$scope" '$1 == s { print $2 }')
      want_ver="${pin_ref#v}"
      if [ -n "$have_ver" ] && [ "$have_ver" = "$want_ver" ]; then
        echo "NOTE plugin $p ($scope) install record is stale, content is the pinned release:"
        echo "     cached plugin.json says $have_ver = $pin_ref; recorded commit ${have_sha:0:12} is older"
        echo "     harmless — the record is refreshed by a reinstall, not by an update"
      else
        # provenance auto-heal (decided by the macOS and the Windows instance 2026-08-20, built 2026-11-02): the
        # hand fix was the same every time (uninstall + install, nine times on two machines in one day), so the
        # run takes it itself — and checks the provenance AGAIN afterwards. Only a mismatch that survives the
        # reinstall stays FAIL: real foreign content must never be overwritten silently, the re-check is the line
        # between healing and covering up.
        healed=0
        if command -v claude >/dev/null 2>&1 \
           && claude plugin uninstall "$p" --scope "$scope" >/dev/null 2>&1 \
           && claude plugin install "$p" --scope "$scope" >/dev/null 2>&1; then
          re_sha=$(recorded_sha "$p" | awk -v s="$scope" '$1 == s { print $2 }')
          re_ver=$(cached_version "$p" | awk -v s="$scope" '$1 == s { print $2 }')
          if [ "$re_sha" = "$want_sha" ] || { [ -n "$re_ver" ] && [ "$re_ver" = "$want_ver" ]; }; then
            healed=1
            plugin_moved=1; changed=1
            echo "OK   plugin $p ($scope) provenance auto-heal: was ${have_ver:-unreadable} at ${have_sha:0:12},"
            echo "     reinstalled and re-checked — now the pinned release $pin_ref ($pin_repo)"
          fi
        fi
        if [ "$healed" -eq 0 ]; then
          echo "FAIL plugin $p ($scope) cache provenance mismatch — content is NOT the pinned release:"
          echo "     installed commit ${have_sha:0:12} != pinned ${want_sha:0:12} ($pin_repo@$pin_ref)"
          echo "     cached version '${have_ver:-unreadable}' vs pinned '$want_ver'"
          echo "     provenance auto-heal tried a reinstall and the mismatch stayed (or the reinstall failed) —"
          echo "     check the cache by hand: claude plugin uninstall $p --scope $scope  &&  claude plugin install $p --scope $scope"
          failed=1
        fi
      fi
    fi
  done <<< "$recs"
done

# The core channel is whichever of brain-core / brain-core-next is ENABLED — both
# ship the same repo, and the marketplace forbids running both at once. Binding this
# to the literal name `brain-core` made the submodule step SKIP SILENTLY on a machine
# that switched to the test channel, while "DONE" still printed (measured 2026-09-02,
# first beta step of v1.3.33: plugin on 1.3.33, submodule left on v1.3.32). If both
# channels are enabled, that misconfiguration is reported instead of picking one.
core_plugin=""; core_channels=0
for _p in $(enabled_plugins); do
  case "$_p" in
    brain-core@*|brain-core-next@*) core_plugin="$_p"; core_channels=$((core_channels + 1)) ;;
  esac
done
if [ "$core_channels" -gt 1 ]; then
  echo "FAIL both brain-core AND brain-core-next are enabled — they ship the same skills and collide; disable one, then re-run"
  exit 1
fi
if [ -z "$core_plugin" ] && [ -d core ]; then
  echo "WARN no core channel plugin enabled (brain-core / brain-core-next) — core/ submodule NOT aligned this run"
fi
if [ -n "$core_plugin" ] && [ -d core ] && [ -e core/.git ]; then
  # Stale = the core's OWN channel could not be refreshed this run: its marketplace (a failed
  # unrelated marketplace says nothing about the core's pin) or the core plugin's update.
  stale_why=""
  case " $mkt_failed " in *" ${core_plugin#*@} "*) stale_why="marketplace ${core_plugin#*@} was not refreshed" ;; esac
  case " $plug_failed " in *" $core_plugin "*) stale_why="${stale_why:+$stale_why and }plugin $core_plugin was not updated" ;; esac
  ver=$(installed_version "$core_plugin")
  if [ -n "$ver" ]; then
    tag="v$ver"
    pin=$(marketplace_pin "${core_plugin#*@}" "${core_plugin%@*}")
    pin_repo="${pin%% *}"
    pin_ref="${pin#* }"
    [ -n "$pin_repo" ] && [ -n "$pin_ref" ] && [ "$pin_ref" != "$pin" ] && tag="$pin_ref"
    if [ -n "$pin_repo" ] && [ -n "$stale_why" ]; then
      # A stale pin re-points nothing either: the origin URL and .gitmodules are committed and
      # pushed below, so a cached entry naming an old repo would send every clone there.
      if [ "$(norm_url "$(git config -f .gitmodules submodule.core.url 2>/dev/null)")" != "$(norm_url "https://github.com/$pin_repo.git")" ]; then
        echo "WARN core origin / .gitmodules NOT re-pointed to $pin_repo: $stale_why"
      fi
    elif [ -n "$pin_repo" ]; then
      want_url="https://github.com/$pin_repo.git"
      cur_url=$(git -C core remote get-url origin 2>/dev/null || echo "")
      if [ -n "$cur_url" ] && [ "$(norm_url "$cur_url")" != "$(norm_url "$want_url")" ]; then
        git -C core remote set-url origin "$want_url"
        echo "OK   core origin -> $pin_repo (follows the marketplace pin)"
        changed=1
      fi
      decl=$(git config -f .gitmodules submodule.core.url 2>/dev/null || echo "")
      if [ -n "$decl" ] && [ "$(norm_url "$decl")" != "$(norm_url "$want_url")" ]; then
        git config -f .gitmodules submodule.core.url "$want_url"
        git submodule sync -- core >/dev/null 2>&1
        echo "OK   .gitmodules core url -> $pin_repo (fresh clones resolve the pinned repo)"
        changed=1
      fi
    fi
    cur=$(git -C core describe --tags 2>/dev/null || echo none)
    # --force on the tag fetch, and the local tag is verified against the remote:
    # a plain fetch refuses to move an existing tag, so after an upstream history
    # rewrite the brain would silently keep checking out the OLD commit under the
    # RIGHT name — describe matches the pin and nothing ever heals. Verify-then-
    # checkout closes that: the remote SHA is the truth, the local name is not.
    git -C core fetch -q --tags --force 2>/dev/null
    # ls-remote returns the TAG OBJECT sha for an annotated tag, while `have` below is a
    # COMMIT sha — comparing them can never be equal, so the verify-then-checkout guard
    # described above never held and every run took the repair path and reported a move
    # that had not happened (measured 2026-09-02: "core v1.3.34 -> v1.3.34" on a brain
    # already sitting on that tag). Ask for the dereferenced ref as well and prefer it;
    # a lightweight tag has no ^{} line and falls back to the plain one.
    want=$(git -C core ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}" 2>/dev/null | awk '$2 ~ /\^\{\}$/ {deref=$1} $2 !~ /\^\{\}$/ {plain=$1} END {print (deref ? deref : plain)}')
    have=$(git -C core rev-parse "tags/$tag^{commit}" 2>/dev/null || echo none)
    if [ -n "$want" ] && [ "$have" != "$want" ]; then
      git -C core fetch -q --force origin "+refs/tags/$tag:refs/tags/$tag" 2>/dev/null
      have=$(git -C core rev-parse "tags/$tag^{commit}" 2>/dev/null || echo none)
    fi
    at=$(git -C core rev-parse HEAD 2>/dev/null || echo none)
    pinned=$(git rev-parse -q --verify "HEAD:core" 2>/dev/null || echo "")   # the core this brain committed
    if [ "$at" = "$have" ] && [ "$cur" = "$tag" ] && { [ -z "$want" ] || [ "$have" = "$want" ]; }; then
      echo "OK   core already on $tag"
    elif [ -n "$stale_why" ]; then
      # A pin read from a channel this run could not refresh is the cache's memory, not the
      # released state. Measured 2026-10-22 on a Windows brain: the refresh failed, the
      # cached plugin still said 1.4.1, the brain sat on v2.0.3 — the run checked out v1.4.1,
      # committed and pushed it, and every other machine of that brain pulled the downgrade.
      # Moving core/ is only safe on a fresh pin; without one it stays where it is.
      echo "FAIL core NOT moved $cur -> $tag: $stale_why, so $tag may be a stale cached pin — fix that, then re-run"
      failed=1
    elif [ -n "$pinned" ] && [ "$have" != none ] && [ "$have" != "$pinned" ] \
         && git -C core merge-base --is-ancestor "$have" "$pinned" 2>/dev/null; then
      # The direction check: whatever named the old tag (a cache, an entry without a ref, a
      # mistyped pin), a target that is an ANCESTOR of the committed core is a downgrade, and a
      # downgrade is never automatic - it would be committed, pushed and pulled everywhere.
      echo "FAIL core NOT moved $cur -> $tag: $tag is older than the core this brain committed (${pinned:0:12})"
      echo "     an intended rollback, by hand: git -C core checkout -q tags/$tag && git add core && git commit -m \"chore(core): roll back to $tag\""
      failed=1
    elif [ "$have" != none ] && ! git -C core merge-base --is-ancestor "$at" "$have" 2>/dev/null; then
      # core/ carries commits the tag lacks: an alpha or a PR under test. Operator 2026-12-06:
      # "always update, the alphas come on top - alphas keep running, but the current core state
      # must be pulled; here and on every other instance". Before, this branch checked out the bare
      # tag and so ended the alpha. Now the PIN moves to the tag (committed in step 5) and the
      # CHECKOUT goes back on top afterwards: as it is when it carries the tag, else with the tag
      # merged in (detached). A conflict or local changes leave core/ untouched and fail loud.
      # Where the brain declares its alphas' core branches, the stack is built NEW on the tag from them (2026-12-17: the
      # tag merged under the old stack met earlier versions of its own commits, at 2.1.15 and again at 2.1.16).
      rebuilt=""
      if [ -n "$(git -C core status --porcelain 2>/dev/null | head -n 1)" ]; then
        echo "FAIL core NOT moved $cur -> $tag: core/ carries own commits AND local changes — commit or drop them, then re-run"
        failed=1
      elif git -C core merge-base --is-ancestor "$have" "$at" 2>/dev/null; then
        alpha_stack="$at"
      elif rebuilt=$("$PY" "$SELF/alpha_catch_up.py" --repo "$BRAIN" --rebuild "tags/$tag" 2>&1 | tr -d '\r'); \
           [ -z "$rebuilt" ] || printf '%s\n' "$rebuilt" | sed -e '/^STACK /d' -e 's/^/     alpha stack: /'; \
           alpha_stack=$(printf '%s\n' "$rebuilt" | sed -n 's/^STACK //p'); [ -n "$alpha_stack" ]; then
        :   # built, or the tag itself when the release carries every declared branch
      elif git -C core checkout -q --detach "$at" 2>/dev/null \
           && git -C core -c user.name=brain-update -c user.email=brain-update@localhost \
                merge -q --no-edit -m "merge $tag under the running alpha (brain-update)" "$have" >/dev/null 2>&1; then
        alpha_stack=$(git -C core rev-parse HEAD)
      else
        git -C core merge --abort >/dev/null 2>&1
        git -C core checkout -q "$at" 2>/dev/null
        echo "FAIL core alpha ${at:0:12} does not merge cleanly onto $tag — alpha left untouched; rebase it by hand, then re-run"
        failed=1
      fi
      if [ -n "$alpha_stack" ]; then
        # the alpha's place is written BEFORE core/ leaves it: an interruption from here to 5b is resumed by 2b
        mkdir -p .claude-state && printf '%s\n' "$alpha_stack" > "$RESTACK"
        if git -C core checkout -q "tags/$tag" 2>/dev/null; then
          echo "OK   core pin $cur -> $tag; alpha ${alpha_stack:0:12} goes back on top after the pin commit"
          changed=1
        else
          git -C core checkout -q "$alpha_stack" 2>/dev/null && rm -f "$RESTACK"
          echo "FAIL core could not move to $tag (network? tag missing?) — alpha left on ${alpha_stack:0:12}"
          alpha_stack=""; failed=1
        fi
      fi
    elif git -C core checkout -q "tags/$tag" 2>/dev/null; then
      echo "OK   core $cur -> $tag"
      changed=1
    else
      echo "FAIL core could not move to $tag (network? tag missing?) — still on $cur"
      failed=1
    fi
  else
    echo "WARN $core_plugin not installed — core/ left untouched"
  fi
fi

# 4) ecosystem record
if [ -f core/scripts/ecosystem-sync.py ] && [ -f config/ecosystem.json ]; then
  "$PY" core/scripts/ecosystem-sync.py --write >/dev/null 2>&1 \
    && echo "OK   ecosystem record refreshed" \
    || echo "WARN ecosystem-sync failed (non-fatal)"
fi

# 4b) invariant register — a fixed step of every release catch-up (operator order
# 2026-08-19): a class needs a place where it stays open, and a brain without the
# register gets the class-discipline rules as prose only — exactly the form that
# gets pattern-matched instead of understood. Created once from the template,
# never overwritten (the register is instance history).
if [ ! -f docs/maintenance/invariants.md ] && [ -f core/templates/invariants.md ]; then
  mkdir -p docs/maintenance
  cp core/templates/invariants.md docs/maintenance/invariants.md \
    && echo "OK   invariant register created (docs/maintenance/invariants.md, from core template — seed your first class)" \
    || echo "WARN could not create the invariant register"
fi

# 4b2) instance data a core template carries but this brain lacks — bootstrap-brain.sh copies the
# templates into a NEW brain only; a template added later reached existing brains as a CHANGELOG
# sentence (measured 2026-10-27: class-gate.json read by class-gate.cjs since its level words,
# created by hand in the macOS brain, offered to none). Reported with the copy command, never
# copied: an empty language file next to a filled one is harmless, but rules/ is instance territory.
if [ -d core/templates/rules-instance ]; then
  for t in core/templates/rules-instance/*.json; do
    [ -f "$t" ] || continue
    n=$(basename "$t")
    [ -f ".claude/rules/$n" ] && continue
    echo "WARN instance data .claude/rules/$n missing — the core ships a template: cp $t .claude/rules/$n"
  done
fi

# 4c) hook coverage — since 2.0.4 the plugin ships the core hooks (hooks/hooks.json), so a
# release reaches every brain on its next start; what is left to report: a core hook still
# copied into this brain's settings.json (fires twice), a brain without the plugin that
# wires nothing (before 2.0.4 that was the whole story: a template hook reached existing
# brains only as a CHANGELOG sentence — measured 2026-08-19, Windows instance: class-gate.cjs
# shipped in v1.3.12, ran never), a narrower matcher, a missing permission, inert gate data.
# Reported, never edited: settings.json is operator territory. The bootup repeats this as a
# !! line every session until it is fixed; each line carries its own instruction.
if [ -f core/scripts/hook-coverage.py ]; then
  hc=$("$PY" core/scripts/hook-coverage.py . 2>/dev/null)
  if [ -n "$hc" ]; then
    echo "WARN hook coverage (core/scripts/hook-coverage.py) reports:"
    printf '%s\n' "$hc" | sed 's/^/     /'
    echo "     settings.json is edited by hand (operator edit); a hook change takes effect on the next start of Claude Code"
  fi
fi

# 4d) pending clauses — rule text that waits for a core state ("once the pin carries it",
# "until core PR #n lands") turns false silently when the pin moves; nothing else re-reads
# a rule at that moment (measured 2026-10-09: five such clauses outlived v1.4.0). Reported,
# never edited: the wording of a rule is the instance's.
if [ -f core/scripts/pending-clauses.py ]; then
  pc=$("$PY" core/scripts/pending-clauses.py --repo . 2>/dev/null)
  if [ -n "$pc" ]; then
    echo "NOTE rule text still waits for a core state — check it against the new pin:"
    printf '%s\n' "$pc" | sed 's/^/     /'
  fi
fi

# 4e) ledger reconcile after the pin move — work that shipped in the new pin turns ledger checks green, and the
# session start shows only the PREVIOUS background result (measured, audit-audit 2026-11-02 package D: entries stayed
# listed as open own work for up to 17 sessions). A fresh registered run writes .claude-state/ledger-reconcile.json,
# which open-items.py reads as "check green - tick it". Bounded by the brain's own budget_s (ledgers.json).
if [ "$changed" -eq 1 ] && [ -f core/scripts/ledger-reconcile.py ] && [ -f .claude/rules/ledgers.json ]; then
  mkdir -p .claude-state
  if "$PY" core/scripts/ledger-reconcile.py --root . --brief --out .claude-state/ledger-reconcile.brief >/dev/null 2>&1; then
    n=$("$PY" -c 'import json,sys; print(len(json.load(open(sys.argv[1], encoding="utf-8")).get("done_open", [])))' \
      .claude-state/ledger-reconcile.json 2>/dev/null)
    case "$n" in
      ''|*[!0-9]*) echo "WARN ledger reconcile ran, but its result file is unreadable" ;;
      0) echo "OK   ledger reconcile after the pin move: no open entry whose check passes" ;;
      *) echo "NOTE ledger reconcile after the pin move: $n open entr(y/ies) whose check passes — tick them (core/scripts/open-items.py lists them)" ;;
    esac
  else
    echo "WARN ledger reconcile after the pin move did not run (core/scripts/ledger-reconcile.py)"
  fi
fi

# 5) commit + push (own brain repo only — that is where this script lives)
# `git diff --quiet` answers 0 = clean, 1 = differences, >1 = it could not tell (128 in a
# non-repo). Testing it with `if !` collapses the last two into "there are changes", and
# the failure then surfaced only as a bare `fatal:` from git commit — the one call here
# without a stderr redirect. The exit code is read explicitly so "cannot tell" reaches the
# FAIL path instead of the commit path.
# The pin names a RELEASED commit only (2026-12-12: an alpha that did not merge onto the new tag was restored to core/,
# and this step committed and pushed that alpha commit, which no remote holds, as the pin). core/ counts as the pin only
# when it sits on the release tag step 3 resolved and verified against the remote (`have`); any other checkout (an alpha,
# a PR under test, a local v* tag on an alpha - review of #1009, note 3) is left out of the commit.
pin_core=core
if [ -z "${have:-}" ] || [ "$have" = none ] || [ "$(git -C core rev-parse -q --verify HEAD 2>/dev/null)" != "$have" ]; then
  pin_core=""
  git diff --quiet -- core 2>/dev/null || echo "NOTE core/ is not on the release tag this run resolved${tag:+ ($tag)} (an alpha, a PR checkout or a local tag) — the pin is not committed from it"
fi
git diff --quiet -- $pin_core config/ecosystem.json .gitmodules 2>/dev/null; pin_dirty=$?
if [ "$pin_dirty" -gt 1 ]; then
  echo "FAIL cannot tell whether the pin moved (git diff exit $pin_dirty) — nothing committed"
  failed=1
elif [ "$pin_dirty" -eq 1 ]; then
  git add $pin_core config/ecosystem.json .gitmodules 2>/dev/null
  # Commit BY PATH (core working-rules #12): since 2026-11-25 the session start runs this script by
  # itself, so it now runs beside another session's work - a bare `git commit` took whatever that
  # session had staged. Only the paths this script moves, and only those the repo tracks (a pathspec
  # that matches nothing fails the whole commit).
  # .gitmodules is tracked in every brain that reaches this line (the checks at the top exit without a core/
  # submodule), so the array is never empty (OS-22, macOS bash 3.2).
  own_paths=(.gitmodules)
  [ -n "$pin_core" ] && own_paths+=(core)
  git ls-files --error-unmatch -- config/ecosystem.json >/dev/null 2>&1 && own_paths+=(config/ecosystem.json)
  if git commit -q -m "chore(core): brain-update to the released state" -- "${own_paths[@]}"; then
    echo "OK   pin committed"
    vis=$(gh repo view --json visibility --jq .visibility 2>/dev/null || echo unknown)
    if [ "$vis" = "PRIVATE" ]; then
      git push -q 2>/dev/null && echo "OK   pushed (own private brain — free per push rule 2026-08-13)" \
        || echo "WARN push failed (offline?) — commit is local, push later"
    else
      echo "NOTE not pushed (repo visibility: $vis — only a PRIVATE own brain pushes freely)"
    fi
  else
    # Measured on the #670 review (2026-11-25, Windows): with the brain's index locked by another
    # session's commit, core/ moved, nothing was committed, and the run still ended DONE with rc 0 -
    # an unattended start would have reported a clean update over an uncommitted pin.
    echo "FAIL core/ moved but the pin was NOT committed (git commit failed - index locked by another session?) — commit by hand: git commit -m \"chore(core): brain-update to the released state\" -- ${own_paths[*]}"
    failed=1
  fi
fi
# 5b) the alpha goes back on top of the committed pin (step 3, operator 2026-12-06).
# Fixture seam: BRAIN_UPDATE_STOP_BEFORE_5B=1 ends the run here, the way a kill would (scripts/brain-update-test.sh).
[ -n "$alpha_stack" ] && [ "${BRAIN_UPDATE_STOP_BEFORE_5B:-}" = 1 ] && { echo "STOP (fixture seam) before step 5b"; exit 3; }
if [ -n "$alpha_stack" ]; then
  if git -C core checkout -q "$alpha_stack" 2>/dev/null && rm -f "$RESTACK"; then
    echo "OK   core alpha back on top: checkout ${alpha_stack:0:12} over pin $(git rev-parse -q --verify HEAD:core 2>/dev/null | cut -c1-12)"
  else
    echo "FAIL core alpha ${alpha_stack:0:12} could not be checked out again — core/ sits on the bare pin: git -C core checkout $alpha_stack"
    failed=1
  fi
fi

# 6) tell the other devices which state this one now runs (shared-memory devices/<id>.json;
#    writes only on a change, a silent no-op without a shared-memory clone or device id).
#    An update is exactly the moment the recorded state goes stale — operator order 2026-10-11.
if [ -f "$BRAIN/core/scripts/device-status.py" ]; then
  CLAUDE_PROJECT_DIR="$BRAIN" "$PY" "$BRAIN/core/scripts/device-status.py" report 2>/dev/null | tr -d '\r' || true
fi

echo
# A FAIL line must reach the exit code — a scheduler or one-word update that
# prints DONE and exits 0 over a red line is the "false green" class again.
if [ "$failed" -eq 1 ]; then
  echo "DONE — WITH FAILURES: see FAIL lines above; the brain is NOT fully on the released state."
  [ "$plugin_moved" -eq 1 ] && echo "(a plugin still changed on disk — restart Claude Code regardless)"
  exit 1
fi
if [ "$plugin_moved" -eq 1 ]; then
  echo "DONE — RESTART REQUIRED: close Claude Code and start it again (new terminal on"
  echo "Windows); plugin skills, hooks and the output style only load on the next start."
elif [ "$changed" -eq 1 ]; then
  echo "DONE — no restart needed (no plugin content changed)."
else
  echo "DONE — already up to date."
fi
