#!/usr/bin/env bash
# release-preflight.sh — the release-race and broken-tag classes, caught BEFORE they ship.
# long-run: detached
# (check 8 asks GitHub for both OS proofs of every PR since the previous tag: measured 2026-11-01 on
# the macOS instance, 55 PRs, over 37 s in the foreground until the operator saw it - run it detached)
#
# A release is one atomic promise: tag name, manifest version and CHANGELOG section
# all say the same thing, exactly once, from exactly one session. Every part of that
# promise has failed at least once in the field: a tag was cut with the manifest
# still on the previous version (the plugin cache collides on the version STRING, so
# consumers keep stale content that looks current), and two sessions seeing the same
# merges are one fetch away from assigning the same version twice. Prose guards lose
# against the moment — this script is the mechanical carrier.
#
# Modes:
#   release-preflight.sh vX.Y.Z          # LOCAL, before tagging: full preflight
#   release-preflight.sh --ci-tag vX.Y.Z # CI, on the pushed tag: content checks only
#   release-preflight.sh --strand vX.Y.Z  # EARLY, once a train is fixed: strand checks 6-11 only, check 8 over
#                                         # RELEASE_STRAND_PRS="<n> <n> ..." (the planned members, not yet merged)
#     Why (operator 2026-11-18, "wenn du das beschleunigen kannst, gerne"; question tool: "Ja, alle drei"):
#     train 2.1.6 ran this script 47 times AFTER the merge, its findings waiting on others (OS proofs,
#     shared-memory entries, release scope) - none of them needs the merge, so they start with the train.
#
# Local checks (all must pass, the summary states its own coverage):
#   1. plugin.json version == tag version
#   2. CHANGELOG.md carries a "## X.Y.Z" section
#   2b. no fragment left in changelog.d/ and nothing under "## Unreleased"
#   3. the tag does not exist yet, locally or on origin (race guard)
#   4. HEAD is the pushed origin/main state (a release tags shared history,
#      never a local variant)
#   5. no competing open release PR (needs gh; skipped LOUDLY when unavailable)
# Readiness of the STRAND (operator order 2026-10-25, after eight core tags in fifteen days
# and a second beta on one day: "collect cleanly until a pin-worthy state has gathered";
# the carrier "must test more than twice a day — pin maturity of the PRs, expected incoming
# contributions"). A tag is a delivery, never the close of a merge; "the strand is closed"
# was true every evening, so these checks measure it instead of asking:
#   6. no important candidate still in work: no open pull request (drafts included) carries
#      the label `beta-candidate`. The rule this measures is CONVENTIONS.md §6 item 2 (operator
#      correction 2026-10-28: a beta waits while something important is about to follow; the
#      earlier "main quiet for 24 h" and "no open PR at all" could never pass at the measured
#      merge rate — no 24 h gap in 80 main commits, largest 16 h). gh unreadable = FAIL; the
#      label missing on the repo, said by gh, = no candidate can be marked = green with a note.
#   7. nothing announced in the shared memory for this repo's topic: no entry with
#      `status: open` under <shared repo>/<topic>/ (RELEASE_TOPIC, default from the repo
#      name: agent-brain -> core, <x>-suite -> <x>; SHARED_MEMORY_REPO, default
#      ~/Projects/brain-shared-memory; no clone = said, not green). Only an entry this release
#      waits for counts: it names an open PR of this repo or the version being cut; other open
#      entries are named, not counted (gh unreadable = all count)
#   8. every PR merged since the previous tag carries BOTH OS proofs in its thread: a body
#      or comment with an instance key that says macOS, and one that says Windows - from two
#      different instances, by hand (a CI note is no proof); a merge train is judged by its members,
#      and a hand review on the train thread that names the train head counts for each (helpers/os-review.cjs).
#      A release cut over train/next needs none of it: the full run on all three systems at the cut's head covers
#      every member merged there, and a release commit (text, version, pin) is not tested again (2027-01-02)
#   9. the consumer is named: RELEASE_CONSUMER="<who gets this tag and why now>"
#  10. the readers replayed on real data (scripts/real-data-replay.py): previous tag vs this state over
#      the brain RELEASE_REPLAY_BRAIN names, plus every `symptom:` line of this version's entries. No
#      brain = FAIL ("NOT run"); a difference = FAIL unless RELEASE_REPLAY_OK="<what was reviewed>";
#      could not run = FAIL. RELEASE_REPLAY_READERS overrides the reader list (tests).
#  11. the release scope (scripts/release-scope.py check, over the brain RELEASE_SCOPE_BRAIN names, this clone and
#      $VER): every own open PR, unshipped local branch and active shared ledger entry is in the scope or excluded.
#      No brain = FAIL ("NOT run"); never waived by RELEASE_EARLY_OK.
# Earlier than the strand allows ONLY on the operator's word: RELEASE_EARLY_OK="<quote> <YYYY-MM-DD>"
# (a quotation in quote marks plus the date it was said) lets an open candidate (6) and open
# shared-memory entries (7) pass and prints the quote; an unreadable gh, 8 and 9 are never waived.
# CI mode runs 1, 2 and 2b against the checked-out tag — a broken tag turns red on the
# repo page instead of failing silently on the next consumer update.
#
# Env: RELEASE_PREFLIGHT_ROOT overrides the repo root (tests); RELEASE_TOPIC,
# SHARED_MEMORY_REPO, RELEASE_CONSUMER, RELEASE_EARLY_OK as above.
set -uo pipefail

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, and the Microsoft Store ships a `python3` STUB that resolves in PATH but
# does not run — so probe by RUNNING it, never with `command -v` (measured 2026-08-14:
# a colleague brain had no working `python3`, every reader below returned empty and
# brain-update.sh printed DONE without having done anything).
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python

ROOT="${RELEASE_PREFLIGHT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
MODE=local
TAG="${1:-}"
if [ "$TAG" = "--ci-tag" ]; then MODE=ci; TAG="${2:-}"; fi
if [ "$TAG" = "--strand" ]; then MODE=strand; TAG="${2:-}"; fi
case "$TAG" in
  v[0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "usage: release-preflight.sh [--ci-tag] vX.Y.Z" >&2; exit 2 ;;
esac
VER="${TAG#v}"

checks=0; failed=0; unchecked=0
ok()  { checks=$((checks+1)); echo "OK   $1"; }
bad() { checks=$((checks+1)); failed=$((failed+1)); echo "FAIL $1"; }
note(){ echo "     $1"; }
# A check that could not run is counted and named in the summary; it keeps the run from being green (exit 3,
# weak-checks audit 2026-11-29: a missing shared-memory clone or gh printed a note, the summary said "all green", rc 0).
unrun(){ unchecked=$((unchecked+1)); echo "NOT RUN $1"; }
# stdin text is a hand review for system $1 (optionally at head $2): prints the instance key, rc 0.
# The ONE reader is helpers/os-review.cjs (merge-request-gate reads its line level): key comment marker,
# OS word + pass word, a first line that reads as a CI note only when it holds no "<OS> OK" statement,
# fail words as whole words, judged per sentence (measured 2026-11-06: #414 #332 #382 rejected, see there).
OSR_JS="$(cd "$(dirname "$0")/.." && pwd)/helpers/os-review.cjs"
command -v cygpath >/dev/null 2>&1 && OSR_JS="$(cygpath -m "$OSR_JS")"
os_review() { if [ -n "${2:-}" ]; then node "$OSR_JS" "$1" --head "$2"; else node "$OSR_JS" "$1"; fi; }

if [ "$MODE" != strand ]; then
# 1. manifest version == tag — the v1.2.0 class: same version string, different content
MANIFEST="$ROOT/.claude-plugin/plugin.json"
MV="$("$PY" -c "import json,sys;print(json.load(open(sys.argv[1]))['version'])" "$MANIFEST" 2>/dev/null || true)"
if [ "$MV" = "$VER" ]; then
  ok "plugin.json version $MV matches $TAG"
else
  bad "plugin.json says '${MV:-unreadable}', tag says '$VER' — a consumer's plugin cache keys on this string and would keep stale content that looks current"
fi

# 1b. the beta pin rides in the release commit (operator 2026-12-05, question tool, translated: "yes, pin and release into the train";
# measured the same day: 2.1.4 and 2.1.5 carried the pin in the release commit and took 1.9 h and 1.5 h from the train
# head's Windows + macOS review to the pin; from 2.1.6 the pin was its own PR with its own review round and CI, and
# 2.1.8 took more than 54 h). The beta channel names this tag before the tag exists; the merge and the tag follow
# each other in one step. RELEASE_CHANNEL names the beta plugin (default brain-core-next).
MP="$ROOT/.claude-plugin/marketplace.json"
CH="${RELEASE_CHANNEL:-brain-core-next}"
PREF="$("$PY" -c "import json,sys;d=json.load(open(sys.argv[1]));print(next((p.get('source') or {}).get('ref','') for p in d['plugins'] if p['name']==sys.argv[2]))" "$MP" "$CH" 2>/dev/null || true)"  # CHECK-OK: unreadable leaves PREF empty, which the branch below reports as bad (red)
if [ ! -f "$MP" ]; then
  ok "no marketplace in this repo - the pin is not part of this release commit"
elif [ "$PREF" = "$TAG" ]; then
  ok "the $CH pin in the release commit names $TAG (one train, one review round, then merge and tag)"
else
  bad "the $CH pin says '${PREF:-unreadable}', not $TAG - move it in the release commit, inside the train, before its one review round; a pin PR after the tag is a second round"
fi

# 2. CHANGELOG section — an untagged change reaches nobody, an unlogged one surprises everybody
if grep -qE "^## ${VER//./\\.}( |$)" "$ROOT/CHANGELOG.md" 2>/dev/null; then
  ok "CHANGELOG.md carries a '## $VER' section"
else
  bad "CHANGELOG.md has no '## $VER' section"
fi

# 2b. nothing left behind: a fragment in changelog.d/ or an entry still under ## Unreleased
# would ship in the tag without being in its section (changelog.d/README.md)
left="$(find "$ROOT/changelog.d" -maxdepth 1 -name '*.md' ! -iname 'readme.md' 2>/dev/null | wc -l | tr -d ' ')"
unrel="$(awk '/^## Unreleased/{u=1;next} /^## /{u=0} u && NF' "$ROOT/CHANGELOG.md" 2>/dev/null | wc -l | tr -d ' ')"
if [ "$left" = "0" ] && [ "$unrel" = "0" ]; then
  ok "no CHANGELOG fragment left behind (changelog.d/ empty, ## Unreleased empty)"
else
  bad "$left fragment(s) in changelog.d/ and $unrel line(s) under ## Unreleased not in a version section — run: python3 scripts/changelog-assemble.py $VER (or \`python\`)"
fi

fi # 1-2b: not in strand mode (the release commit does not exist yet)

if [ "$MODE" = "local" ] || [ "$MODE" = strand ]; then
 if [ "$MODE" = "local" ]; then
  # 3. race guard: the tag must not exist anywhere yet
  git -C "$ROOT" fetch --tags --quiet 2>/dev/null || note "fetch --tags failed — checking local tags only"
  if git -C "$ROOT" rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    bad "tag $TAG already exists — this release happened (other session?); a burned tag is never re-cut, the next number supersedes it"
  else
    ok "tag $TAG does not exist yet (local + fetched)"
  fi

  # 4. a release tags the SHARED state — HEAD must be the pushed origin/main
  git -C "$ROOT" fetch --quiet origin main 2>/dev/null || true
  HEAD_SHA="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
  MAIN_SHA="$(git -C "$ROOT" rev-parse origin/main 2>/dev/null || true)"
  if [ -n "$HEAD_SHA" ] && [ "$HEAD_SHA" = "$MAIN_SHA" ]; then
    ok "HEAD is origin/main ($(git -C "$ROOT" rev-parse --short HEAD))"
  else
    bad "HEAD (${HEAD_SHA:0:7}) is not origin/main (${MAIN_SHA:0:7}) — tag the pushed shared state, not a local variant"
  fi

  # 5. race guard, second half: someone else's release PR means comment THERE, not tag here
  # gh resolves the repo from its working directory, not from $ROOT — run it IN $ROOT,
  # or a preflight started from another checkout (brain -> suite) asks the wrong repo
  # and reports that repo's green as this one's (measured 2026-09-23: agent-brain
  # answered for touchdesigner-suite). Releases ride as `train/release-*` since 2.1.8 (#902 was one); the
  # `release/*` pattern alone never saw them (inventory 2026-12-09, contradiction 8).
  if command -v gh >/dev/null 2>&1; then
    OPEN="$(cd "$ROOT" && gh pr list --state open --limit 1000 --json headRefName,title \
      --jq '[.[] | select((.headRefName | startswith("release/")) or (.headRefName | startswith("train/release-")) or (.title | startswith("chore: release")))] | length' 2>/dev/null || echo "?")"
    if [ "$OPEN" = "0" ]; then
      ok "no competing open release PR"
    elif [ "$OPEN" = "?" ]; then
      unrun "gh query failed — competing-release-PR check NOT run"
    else
      bad "$OPEN open release PR(s) — the race guard says: comment there instead of cutting a second release"
    fi
  else
    unrun "gh not available — competing-release-PR check NOT run"
  fi

 fi # 3-5: not in strand mode

  # --- readiness of the strand (6-9) ----------------------------------------------------
  EARLY="${RELEASE_EARLY_OK:-}"
  early_ok=0
  if [ -n "$EARLY" ]; then
    # the operator's word in checkable form: quote marks around words, plus the date it was said
    if printf '%s' "$EARLY" | grep -qE '["“„].+["”“]' && printf '%s' "$EARLY" | grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}'; then
      early_ok=1; note "RELEASE_EARLY_OK carries the operator's word: $EARLY — checks 6 and 7 pass on it, 8 and 9 still run"
    else
      note "RELEASE_EARLY_OK set but it is no quotation with a date (\"…\" YYYY-MM-DD) — ignored, a paraphrase is not the operator's word"
    fi
  fi

  # 6. an important candidate still in work = an open PR labelled beta-candidate (drafts count:
  # a draft is work in progress). gh lists an unknown label as an empty result, so "none"
  # alone cannot tell "no candidate" from "label never created" — the label list says which.
  # The full list, not --search: with --search and no hit gh prints NOTHING at rc 0
  # (measured 2026-10-28), which would read as unreadable; an empty output stays "?".
  CAND="?"; LABEL="?"
  if command -v gh >/dev/null 2>&1; then
    CAND="$(cd "$ROOT" && gh pr list --label beta-candidate --state open --limit 1000 --json number --jq '[.[].number] | join(" ")' 2>/dev/null || echo "?")"
    [ -n "$CAND" ] || LABEL="$(cd "$ROOT" && gh label list --limit 1000 --json name --jq '[.[] | select(.name == "beta-candidate")] | length' 2>/dev/null || echo "?")"
  fi
  if [ "$CAND" = "?" ] || { [ -z "$CAND" ] && [ "$LABEL" != 0 ] && [ "$LABEL" != 1 ]; }; then
    bad "beta-candidate PRs could not be read (gh missing, not logged in or not this repo) — fails closed: an unread strand is not a collected one"
  elif [ -n "$CAND" ] && [ "$early_ok" = 1 ]; then
    ok "open beta-candidate PR(s) #${CAND// / #} — waived by the operator's word"
  elif [ -n "$CAND" ]; then
    bad "open beta-candidate PR(s) #${CAND// / #} — an important candidate of the strand is still in work; the beta waits for it (or the label comes off)"
  elif [ "$LABEL" = 0 ]; then
    ok "no beta-candidate PR — the label beta-candidate does not exist on this repo, so none can be marked (maintainer: gh label create beta-candidate)"
  else
    ok "no open beta-candidate PR — no important candidate of the strand is in work"
  fi

  # 7. nothing announced in the shared memory for this repo's topic
  SHARED="${SHARED_MEMORY_REPO:-$HOME/Projects/brain-shared-memory}"
  # the repo's name comes from its origin URL, the folder name only as a fallback: a worktree under
  # a scratchpad carries any name (measured 2026-11-02: a worktree named `train-212` looked for
  # `<shared>/train-212/`, found no folder and skipped the check with a note)
  url="$(git -C "$ROOT" config --get remote.origin.url 2>/dev/null || true)"
  base="${url%/}"; base="${base##*/}"; base="${base##*:}"; base="${base%.git}"
  [ -n "$base" ] || base="$(basename "$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || echo "$ROOT")")"
  case "$base" in agent-brain) dtopic=core ;; *-suite) dtopic="${base%-suite}" ;; *) dtopic="$base" ;; esac
  TOPIC="${RELEASE_TOPIC:-$dtopic}"
  # The clone must be as new as its origin (weak-checks run 2026-11-29, S9): an entry another instance pushed an hour
  # ago is missing in a stale clone, and the check said "nothing open". A clone that cannot be fetched or lags behind
  # origin/main is red - "not checked" counts as red here.
  if [ -e "$SHARED/.git" ]; then
    if ! git -C "$SHARED" fetch -q origin 2>/dev/null; then
      bad "7 shared memory: the clone $SHARED could not be fetched - its OPEN.md may miss new entries (fix the access, then run again)"
    elif git -C "$SHARED" rev-parse -q --verify origin/main >/dev/null \
         && ! git -C "$SHARED" merge-base --is-ancestor origin/main HEAD; then
      bad "7 shared memory: the clone $SHARED is behind origin/main - pull it (git -C <clone> pull --ff-only), then run again"
    fi
  fi
  if [ -d "$SHARED/$TOPIC" ]; then
    # the generated OPEN.md already settles entries answered elsewhere (answers:/closes:); without
    # it, the raw status fields of the files decide
    if [ -f "$SHARED/$TOPIC/OPEN.md" ]; then
      ANN_N="$(grep -aoE '^[0-9]+ open entr' "$SHARED/$TOPIC/OPEN.md" | grep -aoE '^[0-9]+' | head -1)"
      FILES="$(grep -aoE '\]\(\.\./[^)]+\.md\)' "$SHARED/$TOPIC/OPEN.md" | sed -E "s|^\]\(\.\./||; s|\)$||; s|^|$SHARED/|")"
    else
      FILES="$(grep -alE '^  status: open$' "$SHARED/$TOPIC"/*.md 2>/dev/null)"
      ANN_N="$(printf '%s' "$FILES" | grep -ac . | tr -d ' ')"
    fi
    ANN_N="${ANN_N:-0}"
    # Only an entry THIS release waits for blocks (agreed between the instances 2026-11-02, after two
    # 14- and 17-day-old requests to an instance that builds no release held a core tag): one that
    # names an OPEN PR of this repo (`#N`, `<repo>#N`) or the version being cut. The others are
    # named, never counted. gh unreadable = every entry counts, as before.
    OPEN_NRS="?"
    command -v gh >/dev/null 2>&1 && OPEN_NRS="$(cd "$ROOT" && gh pr list --state open --limit 200 --json number,isDraft --jq '[.[].number] | join(" ")' 2>/dev/null || echo "?")"
    # A PR the release scope EXCLUDES for this version (release-scope.py exclude, the operator's word) is not awaited:
    # measured 2026-11-25 at v2.1.7, an entry that named the excluded #653 and #662 and itself said "not for 2.1.7"
    # held the tag. The scope file is the brain's (RELEASE_SCOPE_BRAIN), its version must be this one.
    SCOPE_JSON="${RELEASE_SCOPE_BRAIN:-}/.claude-state/release-scope.json"
    if [ "$OPEN_NRS" != "?" ] && [ -n "${RELEASE_SCOPE_BRAIN:-}" ] && [ -f "$SCOPE_JSON" ]; then
      command -v cygpath >/dev/null 2>&1 && SCOPE_JSON="$(cygpath -m "$SCOPE_JSON")"   # OS-3: python reads it as data
      # prints "<open numbers left>|<excluded numbers>"
      SPLIT="$("$PY" -c 'import json,re,sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
ex = []
if str(d.get("version", "")).lstrip("v") == sys.argv[2].lstrip("v"):
    # a bare number, "#n", or "<this repo>#n"; ledger ids and numbers of other repos are no PR of this repo (Windows
    # review of #696: the first regex let the prefix eat digits, "653" read as 3)
    for k in d.get("excluded") or {}:
        m = re.fullmatch(r"(?:(\S*?)#)?(\d+)", str(k).strip())
        if m and (not m.group(1) or m.group(1).rsplit("/", 1)[-1] == sys.argv[4]):
            ex.append(m.group(2))
print(" ".join(n for n in sys.argv[3].split() if n not in ex) + "|" + " ".join(ex))' "$SCOPE_JSON" "$VER" "$OPEN_NRS" "$base" 2>/dev/null)"
      if [ -n "$SPLIT" ]; then
        OPEN_NRS="${SPLIT%%|*}"; EXCL_NRS="${SPLIT#*|}"
        [ -n "$EXCL_NRS" ] && note "PRs excluded from the $VER scope do not count as awaited: #${EXCL_NRS// / #}"
      fi
    fi
    awaited=""; other=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      n="$(basename "$f" .md)"
      if [ "$OPEN_NRS" = "?" ] || [ ! -f "$f" ] || grep -aqE "(^|[^0-9.])v?${VER//./\\.}([^0-9]|$)" "$f" \
         || { [ -n "$OPEN_NRS" ] && grep -aqE "(^|[^A-Za-z0-9_-])(${base})?#($(printf '%s' "$OPEN_NRS" | tr ' ' '|'))([^0-9]|$)" "$f"; }; then
        awaited="$awaited $n"
      else
        other="$other $n"
      fi
    done <<EOF
$FILES
EOF
    AW_N="$(printf '%s' "$awaited" | wc -w | tr -d ' ')"
    [ "$OPEN_NRS" = "?" ] && [ "$ANN_N" != 0 ] && note "open PRs of this repo could not be read (gh) — every open entry under $TOPIC/ counts as awaited"
    if [ "$ANN_N" = 0 ]; then
      ok "nothing open in the shared memory under $TOPIC/"
    elif [ "$early_ok" = 1 ]; then
      ok "$ANN_N open entr(y|ies) under $TOPIC/ — waived by the operator's word"
    elif [ "$AW_N" = 0 ]; then
      ok "$ANN_N open entr(y|ies) under $TOPIC/, none awaited by this release (no open PR of this repo, no $VER named):$other"
    else
      bad "$AW_N of $ANN_N open entr(y|ies) in the shared memory under $TOPIC/ awaited by this release (an open PR or $VER named):$awaited — answer or close them, then collect"
      [ -n "$other" ] && note "open under $TOPIC/ but not awaited by this release (named only):$other"
    fi
  else
    unrun "no shared-memory clone at $SHARED/$TOPIC — announced-contributions check NOT run"
  fi

  # 8. both OS proofs on every PR merged since the previous tag — pin maturity
  PREV="$(git -C "$ROOT" describe --tags --abbrev=0 origin/main 2>/dev/null || true)"
  if [ -n "$PREV" ]; then RANGE="$PREV..origin/main"; else RANGE="origin/main"; fi
  PRS="$(git -C "$ROOT" log --format=%s "$RANGE" 2>/dev/null | grep -oE 'Merge pull request #[0-9]+|\(#[0-9]+\)$' | grep -oE '[0-9]+' | sort -un | tr '\n' ' ')"
  if [ "$MODE" = strand ]; then
    PRS="$(printf '%s' "${RELEASE_STRAND_PRS:-}" | grep -aoE '[0-9]+' | sort -un | tr '\n' ' ')"
    [ -n "$PRS" ] || bad "strand mode needs RELEASE_STRAND_PRS=\"<n> <n> ...\" - the planned members of the train"
  fi
  # A release cut over train/next: the one full run on all three systems, on the head the release commit sits on, is the
  # OS check of every member merged there (operator 2026-12-10, "one review round"); who reviewed each member is the
  # merge gate's question (content-review-gate.cjs). Measured 2027-01-02, release 2.2.1: this check named 70 of 82 members
  # "no macOS" beside a green full run of the same code, and all 306 suites ran a second time for nothing. Only members
  # merged INTO that head are covered; anything else is judged by its thread below.
  CUT="$(git -C "$ROOT" rev-parse -q --verify HEAD 2>/dev/null)"; CUTRUN=""
  # the release merge is the newest merge of train/next on main's own line, also with a commit behind it (review of #1369)
  REL="$(git -C "$ROOT" log --first-parent --format='%H %s' "$RANGE" 2>/dev/null | grep -aE '^[0-9a-f]+ Merge pull request #[0-9]+ from [^ ]+/train/next$' | head -n 1 | cut -d' ' -f1)"
  REL="${REL:-origin/main}"
  [ "$MODE" = strand ] || CUT="$(git -C "$ROOT" rev-parse -q --verify "$REL^2" 2>/dev/null)"
  if [ -n "$PRS" ] && [ -n "$CUT" ] && command -v gh >/dev/null 2>&1; then
    FULL="$CUT"   # the release commit adds no code: its parent carries the run
    if (cd "$ROOT" && node "$(dirname "$OSR_JS")/release-only.cjs" . "$CUT^" "$CUT" >/dev/null 2>&1); then FULL="$(git -C "$ROOT" rev-parse "$CUT^")"; fi
    CUTRUN="$(cd "$ROOT" && gh run list --workflow CI --branch train/next --event workflow_dispatch --commit "$FULL" --status success \
      --json databaseId -q '.[0].databaseId' 2>/dev/null)"
    case "$CUTRUN" in ''|0|*[!0-9]*) CUTRUN="" ;; esac
    if [ -n "$CUTRUN" ]; then   # the three checks by name, as the wagon step and ci.yml job `proven` count them
      RAN="$(cd "$ROOT" && gh run view "$CUTRUN" --json jobs \
        -q '[.jobs[] | select((.name == "portability (ubuntu-latest)" or .name == "portability (macos-latest)" or .name == "portability (windows-latest)") and .conclusion == "success")] | length' 2>/dev/null)"
      [ "$RAN" = 3 ] || CUTRUN=""
    fi
    if [ -n "$CUTRUN" ]; then
      INCUT=" $(git -C "$ROOT" log --format=%s "${PREV:+$PREV..}$CUT" 2>/dev/null | grep -aoE '^Merge pull request #[0-9]+' | grep -aoE '[0-9]+' | tr '\n' ' ')"
      # the release PR itself: its merge commit brought exactly this cut to main
      [ "$MODE" = strand ] || INCUT="$INCUT$(git -C "$ROOT" log -1 --format=%s "$REL" 2>/dev/null | grep -aoE '^Merge pull request #[0-9]+' | grep -aoE '[0-9]+') "
      rest=""; covered=0; set -- $PRS
      for n; do case "$INCUT" in *" $n "*) covered=$((covered + 1)) ;; *) rest="$rest$n " ;; esac; done
      PRS="$rest"
      [ "$covered" -gt 0 ] && ok "$covered PR(s) checked on macOS, Windows and Linux by the full run $CUTRUN of the cut (${FULL:0:7})"
    fi
  fi
  # What main carries beside the cut and its PRs is in no thread and was in no run (deep read and second look of #1365): code in
  # the release's merge commit, and a commit pushed without a PR, also when a pin PR stands beside it. Release text is none of it,
  # a CHANGELOG conflict solved by hand included: that merge commit cannot be changed any more.
  # Asked of the trees first: a push taken back again is no finding. Then each commit the cut does not hold is named; its subject
  # counts as a PR only with a number judged by its thread below, never with one of the cut's members (deep read of #1369).
  textonly() { (cd "$ROOT" && node "$(dirname "$OSR_JS")/release-only.cjs" . "$1" "$2" >/dev/null 2>&1); }
  if [ "$MODE" != strand ] && [ -n "$CUTRUN" ] && ! git -C "$ROOT" diff --quiet "$CUT" origin/main 2>/dev/null && ! textonly "$CUT" origin/main; then
    named=0
    WANT="$(git -C "$ROOT" merge-tree --write-tree "$REL^1" "$CUT" 2>/dev/null | head -n 1)"
    GOT="$(git -C "$ROOT" rev-parse "$REL^{tree}")"
    if [ "$WANT" = "$GOT" ]; then :
    elif [ -n "$WANT" ] && textonly "$WANT" "$GOT"; then ok "the release's merge commit differs from the merge of its two sides by release text only"
    else named=1; bad "the merge commit of the release on origin/main is not what the merge of its two sides gives: it carries code of its own, or the two sides conflicted - read git show ${REL:0:12}"
    fi
    for c in $(git -C "$ROOT" rev-list --first-parent origin/main "^$CUT" ${PREV:+"^$PREV"} 2>/dev/null); do
      [ "$c" = "$(git -C "$ROOT" rev-parse "$REL")" ] && continue
      subj="$(git -C "$ROOT" log -1 --format=%s "$c")"
      nr="$(printf '%s\n' "$subj" | grep -aoE '^Merge pull request #[0-9]+|\(#[0-9]+\)$' | grep -aoE '[0-9]+' | head -n 1)"
      case " $PRS " in *" ${nr:-none} "*) continue ;; esac
      textonly "$c^" "$c" || { named=1; bad "origin/main carries ${c:0:7} \"${subj:0:60}\" without a PR: code that no full run and no thread has seen"; }
    done
    [ "$named" = 0 ] && [ -z "${PRS// /}" ] && bad "origin/main carries code that neither the cut (${CUT:0:7}) nor a PR brought: git diff ${CUT:0:7} origin/main - no full run has seen it"
  fi
  if [ -z "$PRS" ] && [ -n "$CUTRUN" ]; then :   # every PR of the release sits in the cut: said above
  elif [ -z "$PRS" ]; then
    ok "no PR merged since ${PREV:-the first commit} — nothing to prove"
  elif command -v gh >/dev/null 2>&1; then
    missing=""
    # A merge train's manifest names its MEMBER PRs ("- #n <branch> <sha>" under "Contains"); each member is
    # judged. Measured 2026-11-04 on the macOS instance: this check said OK for eleven train PRs while 62 of 83
    # member PRs since the tag carried no Windows hand review - and the one text it took as the Windows proof
    # was that instance's own macOS comment naming the Windows CI job. A CI job is no review (operator
    # 2026-11-02, 2026-11-04), and the macOS and Windows proofs must come from two different instance keys.
    # A hand review on the TRAIN thread that names the train head ("train head: <sha>" in the manifest)
    # covers every member: the train merges each member's head unchanged, so its head holds them byte for
    # byte plus their combination (merge-train.sh: the OS checks by hand are asked once, for the train head).
    # Measured 2026-11-06 on the macOS instance: without it every member needed its own Windows request.
    # Phase 1 reads every thread and records "<pr> <os> <key>"; phase 2 judges, so a member read before
    # its train still gets the train's reviews.
    queue="$PRS"; seen=" "; judged=(); rec=""
    while :; do
      set -- $queue; [ $# -gt 0 ] || break
      n="$1"; shift; queue="$*"
      case "$seen" in *" $n "*) continue;; esac; seen="$seen$n "
      # one base64 line per text (body, each comment): the key and the OS verdict are read per text,
      # so a comment that says "Windows" without a key never counts
      B64="$(cd "$ROOT" && gh pr view "$n" --json body,comments --jq '([.body] + [.comments[].body]) | .[] | @base64' 2>/dev/null || echo "?")"
      if [ "$B64" = "?" ]; then missing="$missing #$n(unreadable)"; continue; fi
      is_train=0; head=""; members=(); texts=()
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        txt="$(printf '%s' "$line" | base64 -d 2>/dev/null || true)"
        if [ "${txt#*## Merge train}" != "$txt" ]; then  # the manifest; its key comment may stand above the heading
          is_train=1
          head="$(printf '%s\n' "$txt" | sed -n 's/.*train head: *\([0-9a-f]\{7,\}\).*/\1/p' | sed -n 1p)"
          # members stand under "Contains"; a PR under "Left out" (conflicts) was not merged by this train
          # a member line is the manifest's own form `- #N <branch> <sha>` (7 to 40 hex): a note line further down the body that
          # opens with `- #N:` or `- #N <prose>` named its PR as a member "N:" that no gh call could read (merge
          # train 2.1.6, 2026-11-17: train #510's notes "- #466: …" and "- #469: …" held the tag as "unreadable")
          for m in $(printf '%s\n' "$txt" | awk '/^Left out:/{exit} /^- #[0-9]+ [^ ]+ [0-9a-f]{7,40}[[:space:]]*$/{print $2}' | tr -d '#'); do
            queue="$queue $m"; members+=("$m")
          done
          continue
        fi
        texts+=("$txt")
      done <<< "$B64"
      if [ "$is_train" = 1 ]; then
        [ -n "$head" ] || continue  # a manifest without its head line names no state a review could be at
        for txt in ${texts[@]+"${texts[@]}"}; do
          for os in macOS Windows; do
            k="$(printf '%s' "$txt" | os_review "$os" "$head")" || continue
            for m in ${members[@]+"${members[@]}"}; do rec="$rec$m $os $k"$'\n'; done
          done
        done
      else
        judged+=("$n")
        for txt in ${texts[@]+"${texts[@]}"}; do
          for os in macOS Windows; do
            k="$(printf '%s' "$txt" | os_review "$os")" && rec="$rec$n $os $k"$'\n'
          done
        done
      fi
    done
    for n in ${judged[@]+"${judged[@]}"}; do
      # a release commit (changelog text and the version line only) inherits the OS proofs of the head it sits on;
      # it adds no behaviour a hand check could see (helpers/release-only.cjs, 2026-12-03 release 2.1.8)
      if (cd "$ROOT" && node "$(dirname "$OSR_JS")/release-only.cjs" --pr "$n" >/dev/null 2>&1); then continue; fi
      mac_keys="$(printf '%s' "$rec" | awk -v n="$n" '$1==n && $2=="macOS" {print $3}' | sort -u | tr '\n' ' ')"
      win_keys="$(printf '%s' "$rec" | awk -v n="$n" '$1==n && $2=="Windows" {print $3}' | sort -u | tr '\n' ' ')"
      has_mac=0; has_win=0; [ "${mac_keys// /}" ] && has_mac=1; [ "${win_keys// /}" ] && has_win=1
      distinct="$(printf '%s\n' $mac_keys $win_keys | sort -u | wc -l | tr -d ' ')"
      if [ "$has_mac" = 1 ] && [ "$has_win" = 1 ] && [ "$distinct" -ge 2 ]; then :; else
        missing="$missing #$n($( [ "$has_mac" = 0 ] && [ "$has_win" = 0 ] && echo "neither" || { [ "$has_win" = 0 ] && echo "no Windows" || { [ "$has_mac" = 0 ] && echo "no macOS" || echo "one instance only"; }; } ))"
      fi
    done
    if [ -z "$missing" ]; then
      ok "every PR since ${PREV:-the start} carries a macOS and a Windows proof (${PRS% })"
    else
      bad "PR(s) without both OS proofs in the thread:$missing — a tag ships only what was checked on both"
    fi
  else
    unrun "gh not available — OS-proof check NOT run"
  fi

  # 9. the consumer is named
  if [ -n "${RELEASE_CONSUMER:-}" ]; then
    ok "consumer named: ${RELEASE_CONSUMER}"
  else
    bad "no consumer named — set RELEASE_CONSUMER=\"<who gets this tag and why now>\"; a tag nobody pulls is noise"
  fi

  # 10. the readers replayed on REAL data, previous tag against this state (operator decision 2026-11-06:
  # fixes kept not holding after a release because readers met synthetic fixtures only; open-items.py took
  # an entry's last exit line and 4 of 7 "needs you" items on a real brain were false - a replay showed it
  # in seconds). Plus every `symptom:` line of this version's changelog entries must now exit 0.
  REPLAY_PREV="$(git -C "$ROOT" describe --tags --abbrev=0 HEAD 2>/dev/null || true)"
  [ "$REPLAY_PREV" = "$TAG" ] && REPLAY_PREV="$(git -C "$ROOT" describe --tags --abbrev=0 "HEAD^" 2>/dev/null || true)"
  REPLAY_PY="$(cd "$(dirname "$0")" && pwd)/real-data-replay.py"
  if [ -z "${RELEASE_REPLAY_BRAIN:-}" ]; then
    bad "real-data replay NOT run: no real data (set RELEASE_REPLAY_BRAIN to a brain's root) — a check that did not run is red"
  else
    native_p() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }  # OS-3
    set -- --brain "$(native_p "$RELEASE_REPLAY_BRAIN")" --core "$(native_p "$ROOT")" --changelog-section "$VER"
    [ -n "$REPLAY_PREV" ] && set -- "$@" --base "$REPLAY_PREV"
    [ -n "${RELEASE_REPLAY_READERS:-}" ] && set -- "$@" --readers "$(native_p "$RELEASE_REPLAY_READERS")"
    REPLAY_OUT="$("$PY" "$(native_p "$REPLAY_PY")" "$@" 2>&1)"; rrc=$?
    printf '%s\n' "$REPLAY_OUT" | sed 's/^/     | /' | head -60
    if [ "$rrc" = 0 ]; then
      ok "real-data replay: ${REPLAY_PREV:-no previous tag} vs this state, no difference, every symptom holds"
    elif [ "$rrc" = 1 ] && [ -n "${RELEASE_REPLAY_OK:-}" ]; then
      ok "real-data replay differs from ${REPLAY_PREV:-the previous state} — reviewed: ${RELEASE_REPLAY_OK}"
      note "RELEASE_REPLAY_OK names what was reviewed; the differences above ship as intended"
    elif [ "$rrc" = 1 ]; then
      bad "real-data replay: the readers' output on real data differs from ${REPLAY_PREV:-the previous state}, or a symptom fails — read the diff; intended = RELEASE_REPLAY_OK=\"<what was reviewed>\""
    else
      bad "real-data replay could not run (rc=$rrc) — a check that did not run is red"
    fi
  fi

  # 11. the release scope holds everything of this instance (operator 2026-11-06: a train was closed and the Windows
  # check requested while the same instance still had two own branches in work and two released items unbuilt).
  # scripts/release-scope.py check: every own open PR, every local branch of this clone with commits not on
  # origin/main, every active shared ledger entry of the brain is in the scope or excluded with a reason.
  SCOPE_PY="$(cd "$(dirname "$0")" && pwd)/release-scope.py"
  native_s() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }  # OS-3
  if [ -z "${RELEASE_SCOPE_BRAIN:-}" ]; then
    bad "release scope NOT run: no brain (set RELEASE_SCOPE_BRAIN to the root of the brain that cuts this release) — a check that did not run is red"
  else
    SCOPE_OUT="$("$PY" "$(native_s "$SCOPE_PY")" check --root "$(native_s "$RELEASE_SCOPE_BRAIN")" --core-clone "$(native_s "$ROOT")" --version "$VER" 2>&1)"; src=$?
    printf '%s\n' "$SCOPE_OUT" | sed 's/^/     | /' | head -60
    if [ "$src" = 0 ]; then
      ok "release scope $VER: every open item of this instance is in the scope or excluded"
    elif [ "$src" = 1 ]; then
      bad "release scope $VER: items of this instance are open but neither in the scope nor excluded (above) — release-scope.py add, or ask the operator which stay out (exclude takes their quoted word), then collect"
    else
      bad "release scope check could not run (rc=$src) — a check that did not run is red"
    fi
  fi
fi

echo
if [ "$failed" -ne 0 ]; then
  echo "preflight $TAG: $failed of $checks checks FAILED, $unchecked NOT run — do not tag"
  exit 1
elif [ "$unchecked" -ne 0 ]; then
  echo "preflight $TAG: $checks of $((checks + unchecked)) checks run and green, $unchecked NOT run — not green, do not tag until they run"
  exit 3
fi
echo "preflight $TAG: $checks of $checks checks run, all green"
exit 0
