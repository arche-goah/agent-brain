#!/usr/bin/env bash
# Does this brain's own machinery still work — or does it only exist?
#
# WHY (operator, 2026-08-20, translated): problems like this one probably exist far
# more often on the other instance and nobody knows, so basic brain sanity has to be
# assured somehow — otherwise that instance keeps running into inexplicable,
# frustrating trouble. The trigger was self-inflicted: consolidating seven Stop hooks
# one dispatcher silently turned hook-coverage.py into a permanent false alarm, because
# it matches helper FILENAMES in settings.json and cannot know a dispatcher runs them.
# Nobody would have found that by reading; it showed up because one command was run.
#
# The class: a change to one mechanism degrades another, and the degradation is SILENT.
# Presence proves nothing — a wired hook, a shipped helper, a green syntax check all
# look identical whether the thing fires or not.
#
# What this does, in one pass, on any brain:
#   1. every hook wired in settings.json: does its file exist?
#   2. every fixture in scripts/test-*.sh: does it pass?  <- the only effect proof
#   3. core self-checks: hook-coverage (wiring gaps), invariant-check (open classes)
#   4. what has NO fixture at all — reported, never failed
#
# Deliberately: unproven mechanisms are a REPORT, not a failure. A runner that is red
# forever gets ignored, and takes the working checks down with it. Exit 1 means
# something that HAS a proof failed it.
#
# Usage: bash scripts/brain-selftest.sh [brain-root]
set -u
PY="${PYTHON:-python3}"
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
# Same off-by-one as brain-check.sh's ROOT (core/scripts vs bare scripts/) —
# only matters when this runs standalone, without $1; brain-check.sh now passes
# its own resolved ROOT explicitly.
SELFDIR="$(cd "$(dirname "$0")" && pwd)"
if [ "$(basename "$(dirname "$SELFDIR")")" = "core" ]; then
  DEFAULT_ROOT="$(cd "$SELFDIR/../.." && pwd)"
else
  DEFAULT_ROOT="$(cd "$SELFDIR/.." && pwd)"
fi
# `--fixtures-only` runs section 2 and nothing else. It exists so the expensive half can
# be handed to cached-verdict.sh as a COMMAND — that script caches a process, not a shell
# function. Not a user-facing mode: the full run calls it through the cache.
FIXTURES_ONLY=0
if [ "${1:-}" = "--fixtures-only" ]; then FIXTURES_ONLY=1; shift; fi
# BRAIN_SELFTEST_SET=guards (the session start of a brain that does not work on the core, session-bootup.sh): of the core's
# suites only those of the guards that stand in front of a call or a turn end - whether THEY hold on this machine is a
# question of this machine. The brain's own fixtures run in full either way, and so does every run by hand.
FIXTURE_SET="${BRAIN_SELFTEST_SET:-}"; unset BRAIN_SELFTEST_SET
GUARD_SUITES=" test-guards.sh test-secret-guard.sh test-public-text-guard.sh test-shared-working-copy-guard.sh test-pretool-dispatcher.sh test-stop-dispatcher.sh "
in_set() { [ "$FIXTURE_SET" != guards ] && return 0
  case "$1" in core/scripts/*) case "$GUARD_SUITES" in *" $(basename "$1") "*) return 0;; *) return 1;; esac;; *) return 0;; esac; }

ROOT="${1:-${CLAUDE_PROJECT_DIR:-$DEFAULT_ROOT}}"
cd "$ROOT" || exit 1
# The start choice of the session that runs this (topic, kind, tool profile) is no property of the subject: a fixture that
# inherits it is red in a topic session and green by hand (audit-audit 2026-12-21, AA-13). Taken off once, for all of them.
# So is BOOTUP_FULL_FINDINGS: a start that wants every line sets it, and the run it starts in the background inherits it -
# test-open-items-gate was red at every such start and green by hand (measured 2026-12-30, macOS instance).
for v in $(compgen -e | grep -aE '^(CLAUDE_SESSION_|TOPIC_SESSION_|BOOTUP_FULL_FINDINGS$)'); do unset "$v"; done
fail=0
unproven=0

if [ "$FIXTURES_ONLY" -eq 0 ]; then
echo "brain self-test — $ROOT"
echo
fi

# --- 1. wired hooks point at files that exist --------------------------------
if [ "$FIXTURES_ONLY" -eq 0 ]; then
echo "hooks wired in settings.json:"
"$PY" - "$ROOT" <<'PY' 2>/dev/null || echo "  (settings unreadable)"
import json, os, re, sys
root = sys.argv[1]
missing = 0
for scope in (".claude/settings.json", ".claude/settings.local.json"):
    p = os.path.join(root, scope)
    if not os.path.exists(p):
        continue
    try:
        cfg = json.load(open(p, encoding="utf-8"))
    except Exception:
        print(f"  !! {scope} is not valid JSON")
        missing += 1
        continue
    for event, groups in (cfg.get("hooks") or {}).items():
        for g in groups:
            for h in g.get("hooks", []):
                cmd = h.get("command", "")
                m = re.search(r'\$CLAUDE_PROJECT_DIR/([^"\s]+)', cmd) or \
                    re.search(r'([\w./-]+\.(?:cjs|sh|py))', cmd)
                if not m:
                    continue
                rel = m.group(1)
                ok = os.path.exists(os.path.join(root, rel))
                print(f"  {'ok ' if ok else '!! '} {event:18} {os.path.basename(rel)}")
                if not ok:
                    missing += 1
sys.exit(1 if missing else 0)
PY
[ $? -ne 0 ] && fail=1
echo
fi

# --- 2. fixtures: the only proof that a mechanism actually fires -------------
# The parent prints this header before delegating, so the --fixtures-only child must not
# print it again — the cached output is replayed verbatim underneath it.
[ "$FIXTURES_ONLY" -eq 0 ] && echo "fixtures (effect proof):"
shopt -s nullglob

# The expensive half runs through cached-verdict.sh, keyed on CONTENT rather than on a
# clock. Measured 2026-09-13 on a full brain: this section was 93.6 s of a 102.5 s
# session-start hook that is killed at 30 s — so it was killed at EVERY start, 41 times
# across 33 transcripts since 2026-08-21, and the line it prints reached nobody.
#
# Why a content key and not "once a day": these fixtures build sandbox repos and stub gh.
# They read no brain state, so their answer can only change when the core commit, the
# fixture files or the tooling change. A 24 h stamp is wrong in both directions — it
# skips right after a core update, the one moment the answer CAN change, and re-runs all
# week when nothing did. Same inputs, same answer, no reason to pay for it twice.
#
# Backgrounding a MISS is for the session-start hook ONLY, and the caller says so with
# BRAIN_SELFTEST_BG=1. Someone running brain-check by hand is asking a question and wants
# the answer, not a note that it will arrive next time — defaulting to background would
# turn every deliberate run into a deferral. The hook has the opposite need: it is killed
# at 30 s, so on a miss it must hand the work off and report the previous verdict.
# This distinction is not cosmetic: the self-test's own fixture caught it immediately,
# because a cold cache made the hand-tool skip line disappear from a run that is supposed
# to report it.
BG_FLAG="--wait"
[ "${BRAIN_SELFTEST_BG:-0}" = "1" ] && BG_FLAG="--background-on-miss"
# The mode belongs to THIS call, never to the fixtures it runs. Exported, it reached
# brain-selftest-test.sh, whose nested self-test on a throwaway brain then deferred its
# cold-cache miss to the background and printed no hand-tool skip line — so the fixture
# failed at every session start and passed by hand, and the content-keyed cache kept the
# red verdict (measured 2026-09-13). BG_FLAG above already carries the decision.
unset BRAIN_SELFTEST_BG
if [ "$FIXTURES_ONLY" -eq 0 ] && [ -f "$SELFDIR/cached-verdict.sh" ]; then
  fixture_key=$(FK_SET="$FIXTURE_SET" FK_ROOT="$ROOT" "$PY" - <<'PY' 2>/dev/null
import hashlib, os, subprocess
from pathlib import Path
h = hashlib.sha256(os.environ.get("FK_SET", "").encode())   # the set that ran is part of the question
# pathlib throughout, not os.path.join: every path here goes straight to the filesystem,
# so separators would be fine either way — but the OS-1 ratchet in docs/os-traps.md
# counts the FORM, and two new os.path.join sites turned four CI jobs red. Path objects
# are the form the register recommends, and they read better anyway.
root = Path(os.environ["FK_ROOT"])
# The core commit: a submodule bump changes every fixture's meaning at once.
for d in ("core", "."):
    try:
        h.update(subprocess.run(["git", "-C", str(root / d), "rev-parse", "HEAD"],
                                capture_output=True, text=True, timeout=10).stdout.encode())
    except Exception:
        pass
# The fixtures themselves, by content — a renamed or edited test must re-run.
pats = ("scripts/test-*.sh", "core/scripts/test-*.sh", "scripts/*-test.sh",
        "core/scripts/*-test.sh", "scripts/*-test.py", "core/scripts/*-test.py")
for pat in pats:
    for f in sorted(root.glob(pat)):
        h.update(f.name.encode())
        try:
            h.update(hashlib.sha256(f.read_bytes()).digest())
        except OSError:
            pass
# The tooling: the same scripts genuinely behave differently across bash/git versions,
# which is the whole reason the OS-trap register exists.
for cmd in (["bash", "--version"], ["git", "--version"]):
    try:
        h.update(subprocess.run(cmd, capture_output=True, text=True,
                                timeout=10).stdout.split("\n")[0].encode())
    except Exception:
        pass
print(h.hexdigest())
PY
  )
  if [ -n "$fixture_key" ]; then
    bash "$SELFDIR/cached-verdict.sh" fixtures --key "$fixture_key" $BG_FLAG \
      -- env BRAIN_SELFTEST_SET="$FIXTURE_SET" bash "$0" --fixtures-only "$ROOT"
    [ $? -ne 0 ] && fail=1
    shopt -u nullglob
    echo
    exit_after_fixtures=1
  fi
fi

if [ "${exit_after_fixtures:-0}" -eq 0 ]; then
# Fixtures live in BOTH places: a brain carries its own under scripts/, and the
# consumed core ships its suites under core/scripts/. Measured 2026-08-20: run against
# a brain, this found only the brain's own and reported every core mechanism as
# unproven — the suites were right there and never ran.
# Three naming shapes are in use and all three must be discovered: `test-<thing>.sh`,
# `<thing>-test.sh`, and the python suites `<thing>-test.py`. Measured 2026-08-31: the
# python suites ran in CI (linux) only, and they are the ones carrying the path and
# file-writing classes — the classes that behave differently per OS. Registered as OS-4
# in the core's docs/os-traps.md.
# A NAME IS NOT A CONTRACT. The same `manual-tools.json` that keeps hand tools out of the
# trigger detector below must keep them out of the RUNNER — otherwise one consumer of that
# list forbids what the other executes, and the block looks intact from outside.
# Measured 2026-08-31 on a real instance: `kaltstart-test.sh` matched `*-test.sh` and is
# not a test at all — it queries a physical network rig device by device. It ran twice,
# left two partial reports, and sat in connection timeouts, so the self-test looked HUNG
# rather than failed; with the hardware powered on, a routine self-test would have been
# talking to production equipment. A second declared tool on the same instance writes to
# live devices and was stopped only by an argument guard — luck, not a contract.
is_manual() {
  [ -f .claude/rules/manual-tools.json ] || return 1
  # The candidate travels in the ENVIRONMENT, not in argv, and the reason is specific:
  # Python 3.14's install manager (the `python3` on PATH on a Windows workstation here)
  # honours a SHEBANG in a file passed as an argument even when the program was given on
  # stdin via `-`. Measured 2026-08-31: `python3 - scripts/danger-test.sh <<PY …` never
  # ran the stdin program at all — it read the .sh file's `#!/usr/bin/env bash` and
  # launched bash on it. So this guard returned "not a hand tool" AND attempted to
  # execute the very script it exists to keep from running. Only shebang-carrying file
  # arguments trigger it; directories, .json and shebang-less files pass through as argv,
  # which is why the other four stdin-program sites in this repo are unaffected — and
  # why the one site that IS affected is the safety guard. python.org's `python` (3.11)
  # behaves correctly, so the interpreter probe above cannot see this.
  CANDIDATE="$1" "$PY" - <<'PY'
import json, os, sys
try:
    manual = set(json.load(open(".claude/rules/manual-tools.json",
                                encoding="utf-8")).get("manual", []))
except Exception:
    sys.exit(1)
sys.exit(0 if os.path.basename(os.environ["CANDIDATE"]) in manual else 1)
PY
}
# Nor is the brain this runs in: CI runs the fixtures without CLAUDE_PROJECT_DIR, and one that asks a gate for its default
# took the real brain's switches (2026-12-23: test-content-review-gate red at session starts, green by hand, eight cases).
unset CLAUDE_PROJECT_DIR
[ "$FIXTURE_SET" = guards ] && echo "  --  of the core's suites only the guards' run here; all of them: bash core/scripts/brain-check.sh"
for t in scripts/test-*.sh core/scripts/test-*.sh \
         scripts/*-test.sh core/scripts/*-test.sh; do
  in_set "$t" || continue
  name=$(basename "$t" .sh)
  if is_manual "$t"; then
    echo "  --  $name — declared a hand tool, not executed (manual-tools.json)"
    continue
  fi
  if out=$(bash "$PWD/$t" 2>&1); then
    echo "  ok  $name"
  else
    echo "  !!  $name FAILED"
    # The FAIL lines first, the tail only when there are none (audit-audit 2026-11-02, macOS
    # instance: four FAIL lines of a red fixture stood above its last five lines and were never shown).
    { echo "$out" | grep -aE 'FAIL' | head -8; echo "$out" | grep -aqE 'FAIL' || echo "$out" | tail -5; } | sed 's/^/        /'
    fail=1
  fi
done
# Node fixtures: a `.cjs` fixture was found by no loop, so a gate proven only by one counted as proven while
# its proof never ran (audit-audit 2026-11-02: six instance `.cjs` fixtures). A live probe that calls a model
# is declared in manual-tools.json like any hand tool.
for t in scripts/test-*.cjs scripts/*-test.cjs scripts/hooks/test-*.cjs core/scripts/test-*.cjs core/scripts/*-test.cjs; do
  in_set "$t" || continue
  name=$(basename "$t")
  if is_manual "$t"; then
    echo "  --  $name — declared a hand tool, not executed (manual-tools.json)"
    continue
  fi
  if out=$(node "$t" 2>&1); then
    echo "  ok  $name"
  else
    echo "  !!  $name FAILED"
    { echo "$out" | grep -aE 'FAIL' | head -8; echo "$out" | grep -aqE 'FAIL' || echo "$out" | tail -5; } | sed 's/^/        /'
    fail=1
  fi
done
for t in scripts/*-test.py core/scripts/*-test.py scripts/test-*.py core/scripts/test-*.py; do
  in_set "$t" || continue
  name=$(basename "$t")
  # Same guard as the shell loop: the python naming shape can just as easily match a
  # hand tool, and a rule that covers one of two loops is the defect it is fixing.
  if is_manual "$t"; then
    echo "  --  $name — declared a hand tool, not executed (manual-tools.json)"
    continue
  fi
  if out=$("$PY" "$t" 2>&1); then
    echo "  ok  $name"
  else
    echo "  !!  $name FAILED"
    echo "$out" | grep -aE 'FAIL' | tail -5 | sed 's/^/        /'
    fail=1
  fi
done
shopt -u nullglob
echo
fi
# End of the cacheable half. Everything above depends only on the core commit, the
# fixture files and the tooling — nothing here reads brain state, so the same inputs
# cannot produce a different answer. Everything BELOW reads the brain as it is right now
# and must never be cached.
if [ "$FIXTURES_ONLY" -eq 1 ]; then exit "$fail"; fi

# --- 3. core self-checks -----------------------------------------------------
echo "core checks:"
if [ -f core/scripts/hook-coverage.py ]; then
  hc=$("$PY" core/scripts/hook-coverage.py . 2>&1)
  if [ -z "$hc" ]; then
    echo "  ok  hook-coverage (no wiring gap)"
  else
    # hook-coverage matches helper FILENAMES in settings.json, so a helper that runs
    # via a dispatcher looks missing to it. Resolving that here is not papering over
    # the gap: it is only accepted when the helper is actually REGISTERED in the
    # dispatcher config AND the dispatcher itself is wired. Anything else stays red.
    rest=$("$PY" - "$hc" <<'PY'
import json, os, re, sys
lines = [l for l in sys.argv[1].splitlines() if l.strip()]
try:
    checks = json.load(open(".claude/rules/stop-checks.json", encoding="utf-8"))["checks"]
    registered = {os.path.basename(c["cmd"]) for c in checks}
except Exception:
    registered = set()
try:
    settings = json.load(open(".claude/settings.json", encoding="utf-8"))
    wired = json.dumps(settings.get("hooks", {}))
except Exception:
    wired = ""
dispatcher_wired = "stop-dispatcher" in wired
covered, left = [], []
for line in lines:
    m = re.search(r'([\w.-]+\.(?:cjs|sh|py))', line)
    name = m.group(1) if m else ""
    (covered if (dispatcher_wired and name in registered) else left).append((name, line))
for name, _ in covered:
    print(f"COVERED {name}")
for _, line in left:
    print(f"OPEN {line}")
PY
)
    open_gaps=$(printf '%s' "$rest" | grep -ac '^OPEN' || true)
    printf '%s' "$rest" | grep -a '^COVERED' | sed 's/^COVERED /  ok  hook-coverage: /' \
      | sed 's/$/ runs via the dispatcher (registered in stop-checks.json)/'
    if [ "$open_gaps" -gt 0 ]; then
      echo "  !!  hook-coverage reports $open_gaps real gap(s):"
      printf '%s' "$rest" | grep -a '^OPEN' | sed 's/^OPEN /        /'
      fail=1
    fi
  fi
fi
if [ -f core/scripts/effect-check.sh ]; then
  # The core's own presence-vs-effect check (output style, statusline, hook targets,
  # memory transport, rule pointers). It is the closest thing to "does this brain do
  # what it claims" and belongs in a self-test rather than in someone's memory.
  # The session-start mode reaches effect-check as EFFECT_CHECK_BG (its transcript scan, E6, is
  # the slow part and is then served from a time-keyed cache); a hand run keeps measuring.
  ec_bg=0; [ -n "$BG_FLAG" ] && ec_bg=1
  if ec=$(EFFECT_CHECK_BG=$ec_bg bash core/scripts/effect-check.sh 2>&1); then
    echo "  ok  effect-check (presence vs effect)"
  else
    echo "  !!  effect-check reports:"
    printf '%s\n' "$ec" | grep -aEi '(fail|rot|red|!!|missing)' | head -5 | sed 's/^/        /'
    fail=1
  fi
fi
# Deterministic linters that existed WITHOUT a trigger until 2026-08-20 — written into
# rules and checklists, invoked by nothing. That is the same class this whole script is
# about: a promise nobody keeps looks exactly like a working mechanism. They run here
# because they are cheap, deterministic and their findings are actionable; the ones that
# are tools by design stay in .claude/rules/manual-tools.json instead.
for lint in "core/scripts/lint-placeholders.sh:placeholders in skills/rules" \
            "core/scripts/memory-lint.py:memory index, links, limits, snapshot" \
            "core/scripts/claim-lint.py:claim blocks against the schema" \
            "scripts/hardcode-lint.py:show-network parameters in code"; do
  f="${lint%%:*}"; what="${lint#*:}"
  [ -f "$f" ] || continue
  case "$f" in *.py) runner="$PY";; *) runner="bash";; esac
  if out=$("$runner" "$f" 2>&1); then
    echo "  ok  $(basename "$f") — $what"
  else
    echo "  !!  $(basename "$f") reports findings ($what):"
    printf '%s\n' "$out" | grep -aE '^\s*\{|^!!' | head -4 | sed 's/^/        /'
    fail=1
  fi
done
# The brain's OWN pattern data through the core reader that uses it (pattern-cases.py). The
# fixtures above test every reader with their own sample data, so a brain's real regexes ran
# through nothing — measured 2026-10-28 on the macOS instance: an on-pattern with a lookahead
# made the operator's question-tool "yes" set nothing, and an autonomous run stopped on him.
# Reads brain state, so it belongs here, never in the cached half. A failing case is red; a
# known pattern file without `_cases` is reported, never failed.
if [ -f "$SELFDIR/pattern-cases.py" ]; then
  pc=$("$PY" "$SELFDIR/pattern-cases.py" "$ROOT" 2>&1); pc_rc=$?
  pc_sum=$(printf '%s\n' "$pc" | tail -1)
  if [ "$pc_rc" -eq 0 ]; then
    echo "  ok  pattern-cases.py — ${pc_sum#pattern-cases: }"
    printf '%s\n' "$pc" | grep -a '^  --  ' | head -12 | sed 's/^  --  /      -- /'
  elif [ "$pc_rc" -eq 1 ]; then
    echo "  !!  pattern-cases.py: the brain's pattern data fails its own cases (${pc_sum#pattern-cases: }):"
    printf '%s\n' "$pc" | grep -a '^  !!  ' | head -6 | sed 's/^  !!  /        /'
    fail=1
  else
    echo "  --  pattern-cases.py not checked: ${pc_sum#pattern-cases: }"
  fi
fi
if [ -f core/scripts/invariant-check.py ] && [ -f docs/maintenance/invariants.md ]; then
  ic=$("$PY" core/scripts/invariant-check.py docs/maintenance/invariants.md 2>&1); ic_rc=$?
  drift=$(printf '%s' "$ic" | grep -ac 'NEW site' || true)
  moved=$(printf '%s' "$ic" | grep -acE '^ +(drift|vanished): ' || true)  # CHECK-OK: grep -c ends 1 on a count of 0; the count is what is read
  # Its exit code is read (weak-checks audit 2026-11-29: a register path that did not exist ended rc 1 "search failed"
  # and this line still printed "ok ... ran"). rc 1 with drift (new, changed or vanished sites) is the normal state of a register; a failed search,
  # a search over nothing, or any other rc is no run.
  if printf '%s' "$ic" | grep -aqiE 'search failed|search spans nothing|Traceback' || { [ "$ic_rc" -ne 0 ] && [ "$((drift + moved))" -eq 0 ]; }; then
    echo "  !!  invariant-check did not run cleanly (rc=$ic_rc): $(printf '%s\n' "$ic" | grep -aiE 'search failed|search spans nothing|error' | head -1)"
    fail=1
  else
    echo "  ok  invariant-check ran ($drift new sites — open classes are normal; $moved baseline line(s) to update)"
  fi
fi
echo

# --- 4. what has no proof at all --------------------------------------------
# Which suite covers which file is read where the mutation probe reads it (`mutation-probe.py --list`: the `covers:`
# header, else the suite's own name). This part had a reader of its own that knew only `test-*.sh`: of 47 mechanisms it
# named on 2026-12-23, 26 had a suite in another language or under another name.
echo "mechanisms without a fixture (presence only, not proven):"
dirs=""; for d in scripts scripts/hooks core/scripts core/helpers; do [ -d "$d" ] && dirs="${dirs:+$dirs,}$d"; done
if [ -z "$dirs" ]; then echo "  (no script folder here)"
elif pairs=$("$PY" "$SELFDIR/mutation-probe.py" --root . --dirs "$dirs" --list 2>&1); then
  pairs=${pairs//$'\r'/}   # Python on Windows ends its lines with CR LF
  for f in scripts/hooks/*.cjs scripts/hooks/*.sh core/helpers/*.cjs; do
    [ -e "$f" ] || continue
    case "
$pairs" in *"
$f <- "*) continue;; esac
    own=""; grep -q -- '--selftest' "$f" && own=" (has a --selftest of its own)"
    echo "  ??  $(basename "${f%.*}")$own"
    unproven=$((unproven + 1))
  done
else
  echo "  !!  not measured: $(printf '%s\n' "$pairs" | tail -1)"
  fail=1
fi
echo

# --- 5. mechanisms nothing calls --------------------------------------------
# The wider half of the same class (operator, 2026-08-20: "das betrifft womoeglich
# irgendwelche ganz anderen kern-funktionen schon immer"). A check that exists but has
# no trigger is a promise nobody keeps — and it is invisible, because the file is
# there, passes every syntax check and reads like a working mechanism. Which of these
# are tools BY DESIGN cannot be derived, so that split is operator data:
# .claude/rules/manual-tools.json.
echo "executables nothing calls (checks without a trigger):"
"$PY" - <<'PY'
import json, os
try:
    manual = set(json.load(open(".claude/rules/manual-tools.json",
                                encoding="utf-8")).get("manual", []))
except Exception:
    manual = set()
targets = []
for d in ("core/scripts", "core/helpers", "scripts", "scripts/hooks"):
    if os.path.isdir(d):
        # "/".join, not os.path.join: this string is REPORTED and matched against —
        # the other instance's fixture greps the report for `scripts/<name>.sh` and got
        # `scripts\\<name>.sh` on Windows, so both negative cases read as passes. Same
        # class as OS-1 in docs/os-traps.md, reached through a different constructor.
        targets += ["/".join((d, f)) for f in sorted(os.listdir(d))
                    if f.endswith((".sh", ".py", ".cjs", ".js"))]
# A fixture suite is triggered BY CONSTRUCTION: the runners discover it by glob, which
# is exactly why nothing names it any more. Matching on name references alone reported
# six of them as "nothing references it at all" the moment discovery replaced the hand-
# kept lists — the same indirection blind spot hook-coverage had with the dispatcher.
# Three naming shapes are in use; all three are the fixture layer, not a mechanism.
def is_fixture(name):
    return (name.startswith("test-")
            or name.endswith(("-test.sh", "-test.py", "-test.cjs")))


names = {os.path.basename(t): t for t in targets
         if os.path.basename(t) not in manual and not is_fixture(os.path.basename(t))}

# ONE pass over the setup instead of one grep per file: the per-file version took 18 s,
# and a check that slow gets skipped, which is the same as not having it.
refs = {n: set() for n in names}
# `.github` belongs in this list and was missing: the classifier below already has a
# "ci" branch for .yml/.yaml references, so the capability was written but unreachable —
# the one directory where CI wiring lives was never walked. Measured on this repo:
# Measured on this repo: the OS gate runner is invoked by a `run:` step in ci.yml and was
# nonetheless reported as "mentioned in documentation only, never invoked", and two more
# CI-only scripts with it. A run from a BRAIN hides this, because there such scripts are
# declared in manual-tools.json and drop out before the scan; the bare repo is where it
# shows. (No script names in this comment on purpose — see the note further down: naming
# one here would make this file its reference and clear it.)
for base in (".claude", ".github", "core", "scripts", "docs", "config"):
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = [d for d in dirnames if d not in (".git", "node_modules", "__pycache__")]
        for fn in filenames:
            p = os.path.join(dirpath, fn)
            if fn.endswith((".png", ".jpg", ".pdf", ".tosc", ".zip")):
                continue
            # A MENTION is not a call. Two traps, both hit while building this: the file
            # that documents a finding names the scripts (this very allowlist did), and
            # a JSON that merely lists a name is not wiring.
            if fn == "manual-tools.json":
                continue
            try:
                text = open(p, encoding="utf-8", errors="ignore").read()
            except Exception:
                continue
            # In a workflow file the same distinction applies one level down: a `run:`
            # line CALLS a script, a `#` line only talks about one. Measured while
            # adding .github to the walk above: ci.yml names two scripts in comments,
            # and counting those cleared one of them on the strength of prose. That is
            # the trap the comment above this loop warns about, imported into the new
            # branch. So workflow files are read WITHOUT their comment lines.
            # (Deliberately no script NAMES in this comment: naming one here would make
            #  this very file its "reference" and clear it — the same trap a third time,
            #  and the reason the allowlist comment above phrases it the way it does.)
            if fn.endswith((".yml", ".yaml")):
                text = "\n".join(l for l in text.splitlines()
                                 if not l.lstrip().startswith("#"))
            for n in names:
                if n in text and os.path.basename(p) != n:
                    refs[n].add(p)

# The client starts MCP servers from the ROOT `.mcp.json`, which the walk above never
# reaches (measured 2026-10-09: a server launcher was reported as "mentioned in
# documentation only"). Only `command` and `args` count — the launch line, not prose.
try:
    servers = (json.load(open(".mcp.json", encoding="utf-8")).get("mcpServers") or {}).values()
except Exception:
    servers = []
for srv in servers:
    line = " ".join([str(srv.get("command", ""))] + [str(a) for a in srv.get("args") or []])
    for n in names:
        if n in line:
            refs[n].add(".mcp.json")

found = 0
for n, t in sorted(names.items(), key=lambda kv: kv[1]):
    # `.mcp.json` launches MCP servers: a script named there IS wired. It counted as "doc"
    # and a server launcher was reported as never invoked (measured 2026-10-09).
    # A launchd `.plist` starts what it names (2026-12-23: a watcher that runs from one was "never invoked").
    kinds = {("wired" if r.endswith(("settings.json", ".mcp.json", ".plist")) or "stop-checks" in r else
              "ci" if r.endswith((".yml", ".yaml")) else
              "called" if r.endswith((".sh", ".py", ".cjs", ".js")) else "doc")
             for r in refs[n]}
    if not refs[n]:
        print(f"  ??  {t} — nothing references it at all")
        found += 1
    elif kinds == {"doc"}:
        print(f"  ??  {t} — mentioned in documentation only, never invoked")
        found += 1
print(f"  ({found} without a trigger; tools meant for hand use are listed in "
      f".claude/rules/manual-tools.json)")
PY
echo
echo "$unproven mechanism(s) without an effect proof — a report, not a failure."
echo "A fixture is two runs: one input that MUST trigger it, one that must stay silent."
[ "$fail" -eq 0 ] && echo "SELF-TEST: everything that has a proof passed it" \
  || echo "SELF-TEST: FAILURE — something with a proof failed it"
exit "$fail"
