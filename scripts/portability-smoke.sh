#!/usr/bin/env bash
# Carrier for "core scripts must work OS-agnostically" (operator 2026-08-08).
#
# WHY EXECUTE INSTEAD OF LINT: the v1.2.0 regression (PR #27) was a BSD/GNU fallback
# that was written on macOS and never RUN on a GNU system — the comment next to it
# claimed "tries both forms", and that was exactly not true. A text pattern matches the
# description of a thing, not the thing itself (D-3). This script runs in CI on ubuntu,
# macos and windows (Git Bash, shell: bash) and executes the real scripts against a
# fixture instance. Divergent constructs (stat -c/-f, date -r) are thereby actually
# exercised on every OS, because the fixture activates every branch.
#
# Local: bash scripts/portability-smoke.sh   (exit 0 = all checks passed)
set -u

# Resolve the Python interpreter: the python.org installer on Windows ships ONLY
# `python`, and the Microsoft Store ships a `python3` STUB that resolves in PATH but
# does not run — so probe by RUNNING it, never with `command -v` (measured 2026-08-14:
# a colleague brain had no working `python3`, every reader below returned empty and
# brain-update.sh printed DONE without having done anything).
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
CORE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T" "$CORE/.claude-state"' EXIT
# A home of its own (2026-11-02): the bootup runs below heal the statusline into ~/.claude
# (helpers/statusline.cjs, settings.json) - run on a real machine, this smoke rewrote the
# operator's. USERPROFILE too: Python's expanduser and node's homedir read it on Windows, not HOME.
H="$T/home"; mkdir -p "$H"; HN="$(cygpath -m "$H" 2>/dev/null || printf '%s' "$H")"
export HOME="$H" USERPROFILE="$HN" CLAUDE_CONFIG_DIR="$HN/.claude"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# Fixture instance: a scan report (activates the mtime branch) + a failed scheduled run
# (activates the awk/read branch of the failure channel).
mkdir -p "$T/docs/research/brain-scan" "$T/docs/maintenance"
printf -- '- [P1] fixture-finding\n' > "$T/docs/research/brain-scan/scan-fixture.md"
printf '%s\t%s\tsmoke-fixture\tfail\tnote\n' "$(date +%s)" "$(date '+%F %T')" \
  > "$T/docs/maintenance/scheduled-runs.tsv"
# A brain-scan fail OLDER than the fresh report: superseded, must stay silent.
printf '%s\t%s\tbrain-scan\tfail\tsuperseded\n' "$(( $(date +%s) - 3600 ))" "old" \
  >> "$T/docs/maintenance/scheduled-runs.tsv"

# 1) session-bootup: must run through to END on every OS AND compute the report age.
#    The v1.2.0 breakage ended exactly here: aborted mid-body, output silently cut off.
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"=== END BOOTUP ==="*) ok "bootup runs through to END";; *) bad "bootup aborts: $(printf '%s' "$out" | tail -3)";; esac
case "$out" in *"latest report 0d ago"*) ok "bootup computes report age (stat branch)";; *) bad "report age missing/wrong";; esac
case "$out" in *"scheduled run FAILED: smoke-fixture"*) ok "bootup failure channel";; *) bad "failure channel silent";; esac
case "$out" in *"aborted early"*) bad "bootup itself reports an abort";; *) ok "no abort marker";; esac
case "$out" in *"brain-scan DUE"*|*"brain-scan OVERDUE"*) bad "fresh report announced as due";; *) ok "fresh report: no due line";; esac
case "$out" in *"FAILED: brain-scan"*) bad "brain-scan fail older than the report still voiced";; *) ok "brain-scan fail superseded by newer report";; esac
case "$out" in *"deep check suggested"*) bad "a report without a deep-check line still produced one";; *) ok "no deep-check line when the report has none";; esac

# 1b) due/overdue line (operator 2026-09-23: session start says it, the scan runs in-session).
#     Old report -> OVERDUE; a brain-scan fail NEWER than it stays voiced (negative control
#     for the superseding rule above); no report at all -> DUE.
TD="$T/due-instance"
mkdir -p "$TD/docs/research/brain-scan" "$TD/docs/maintenance"
printf -- '- [P1] old\ndeep check suggested: coherence-scan — 6 new dated rule lines — measured price: ~2.6M\n' > "$TD/docs/research/brain-scan/scan-old.md"
touch -t 202001010000 "$TD/docs/research/brain-scan/scan-old.md"
printf '%s\t%s\tbrain-scan\tfail\tnewer\n' "$(date +%s)" "$(date '+%F %T')" > "$TD/docs/maintenance/scheduled-runs.tsv"
out="$(CLAUDE_PROJECT_DIR="$TD" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"!! brain-scan OVERDUE"*) ok "old report: overdue line";; *) bad "old report: no overdue line";; esac
case "$out" in *"FAILED: brain-scan"*) ok "brain-scan fail newer than the report stays voiced";; *) bad "newer brain-scan fail swallowed";; esac
case "$out" in *"!! deep check suggested: coherence-scan"*) ok "the report's deep-check line reaches the session start";; *) bad "deep-check line in the report not relayed at session start";; esac
# The DUE band (14-27 d) and the edge below it — pins the DUE/OVERDUE boundary (review of
# #153 on Windows). mtime via Python: `touch -d` parses differently on GNU and BSD.
_age() { "$PY" -c "import os,sys,time; t=time.time()-int(sys.argv[2])*86400; os.utime(sys.argv[1],(t,t))" "$TD/docs/research/brain-scan/scan-old.md" "$1"; }
_age 15
out="$(CLAUDE_PROJECT_DIR="$TD" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"!! brain-scan OVERDUE"*) bad "15 d report read as overdue";; *"!! brain-scan DUE: latest report 15d ago"*) ok "15 d report: due, not overdue";; *) bad "15 d report: no due line";; esac
_age 13
out="$(CLAUDE_PROJECT_DIR="$TD" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"brain-scan DUE"*|*"brain-scan OVERDUE"*) bad "13 d report announced as due";; *) ok "13 d report: no due line";; esac
rm -f "$TD/docs/research/brain-scan/scan-old.md" "$TD/docs/maintenance/scheduled-runs.tsv"
out="$(CLAUDE_PROJECT_DIR="$TD" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"!! brain-scan DUE: no report yet"*) ok "no report: due line";; *) bad "no report: no due line";; esac

# 1c) a deep-check suggestion is a snapshot from scan time: an artifact of the named check
#     dated on or after the report means it was followed -> silent (measured 2026-10-12:
#     the register written the same day, after the report, was voiced for three days).
#     Older artifact -> voiced (negative control); no artifact -> voiced. Dates come from
#     the file names, so the report here carries one. The legacy register folder counts.
#     The instance path carries a space (os-traps OS-10): measured 2026-10-12 on a Windows
#     profile path, the artifact glob split there and the followed check was still voiced.
TS="$T/stale instance"
mkdir -p "$TS/docs/research/brain-scan" "$TS/docs/research/coherence-scan" "$TS/docs/research/memory-dream"
printf -- '- [P1] x\ndeep check suggested: coherence-scan — 52 new dated rule lines since the last coherence register (2026-09-18) — measured price: ~2.6M\ndeep check suggested: memory-dream — index near its limit — measured price: ~0.6M\n' \
  > "$TS/docs/research/brain-scan/scan-2026-10-09.md"
: > "$TS/docs/research/coherence-scan/register-2026-10-09.md"
: > "$TS/docs/research/memory-dream/report-2026-09-18.md"
out="$(CLAUDE_PROJECT_DIR="$TS" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"deep check suggested: coherence-scan"*) bad "coherence-scan suggestion voiced although a register of the report's date exists";; *) ok "deep check followed (register dated like the report): silent";; esac
case "$out" in *"!! deep check suggested: memory-dream"*) ok "memory-dream suggestion with only an older report stays voiced";; *) bad "memory-dream suggestion swallowed although its last report is older";; esac
mv "$TS/docs/research/coherence-scan/register-2026-10-09.md" "$TS/docs/research/coherence-scan/register-2026-09-18.md"
out="$(CLAUDE_PROJECT_DIR="$TS" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"!! deep check suggested: coherence-scan"*) ok "older register: suggestion stays voiced (negative control)";; *) bad "older register swallowed the suggestion";; esac
rm -f "$TS/docs/research/coherence-scan/register-2026-09-18.md"
out="$(CLAUDE_PROJECT_DIR="$TS" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"!! deep check suggested: coherence-scan"*) ok "no register: suggestion stays voiced";; *) bad "no register at all swallowed the suggestion";; esac
mkdir -p "$TS/docs/research/kohaerenz-scan"
: > "$TS/docs/research/kohaerenz-scan/register-2026-10-10.md"
out="$(CLAUDE_PROJECT_DIR="$TS" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"deep check suggested: coherence-scan"*) bad "a newer register in the legacy folder is not counted";; *) ok "newer register in the legacy folder: silent";; esac
# dream-<date>.md is the memory-dream deliverable since 2026-10-15 (a subagent cannot write a
# "report" file); a newer one must silence the suggestion exactly like a register does.
: > "$TS/docs/research/memory-dream/dream-2026-10-09.md"
out="$(CLAUDE_PROJECT_DIR="$TS" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"deep check suggested: memory-dream"*) bad "a newer dream-<date>.md is not counted as the memory-dream artifact";; *) ok "newer dream-<date>.md: memory-dream suggestion silent";; esac

# 2) brain-scan freshness gate: a fresh report -> exit 0, WITHOUT starting a run
#    (CLAUDE_BIN points at true; if run.log appeared, the gate would be broken).
BRAIN_DIR="$T" CLAUDE_BIN="$(command -v true)" bash "$CORE/scripts/brain-scan.sh"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -f "$T/docs/research/brain-scan/run.log" ]; then
  ok "scan-gate: fresh => exit 0, no run"
else
  bad "scan-gate: rc=$rc run.log=$([ -f "$T/docs/research/brain-scan/run.log" ] && echo created || echo missing)"
fi

# 3) run-record: one ok line and one fail line land as TSV columns in the instance.
BRAIN_DIR="$T" sh "$CORE/helpers/run-record.sh" smoke2 ok "note a"
BRAIN_DIR="$T" sh "$CORE/helpers/run-record.sh" smoke2 fail "note b"
n=$(awk -F'\t' '$3=="smoke2" && ($4=="ok" || $4=="fail")' "$T/docs/maintenance/scheduled-runs.tsv" | wc -l | tr -d ' ')
[ "$n" = "2" ] && ok "run-record writes TSV" || bad "run-record: $n instead of 2 lines"

# 4) loop-watchdog with a deadline: arm/remaining/disarm format epochs as clock time.
#    On GNU, `date -r <epoch>` meant "read file <epoch>" — under set -e that already
#    killed arm.
wd="$(bash "$CORE/scripts/loop-watchdog.sh" arm smoke-loop 30 5 2>&1)"; rc=$?
case "$rc:$wd" in
  0:*"end "[0-2][0-9]:[0-5][0-9]*) ok "watchdog arm formats the deadline";;
  *) bad "watchdog arm: rc=$rc $wd";;
esac
wd="$(bash "$CORE/scripts/loop-watchdog.sh" remaining 2>&1)"; rc=$?
case "$rc:$wd" in
  0:*"REST "*) ok "watchdog remaining";;
  *) bad "watchdog remaining: rc=$rc $wd";;
esac
wd="$(bash "$CORE/scripts/loop-watchdog.sh" disarm 2>&1)"; rc=$?
case "$rc:$wd" in
  0:*"disarmed: 'smoke-loop' ran "[0-2][0-9]:[0-5][0-9]*) ok "watchdog disarm with time proof";;
  *) bad "watchdog disarm: rc=$rc $wd";;
esac

# 4b) stale armed watchdog at session start (2026-10-12): a crashed run leaves the state file
#     armed; the bootup names it ONCE (via `status --brief`) with the disarm command. State
#     lines: name, max-silence-min, last-beat, start, deadline (0 = open), core-done.
#     The beat is 5400 s old when written; the bootup computes its minute later, under a full lint more than 60 s
#     later on Windows (train review 2026-11-29: "91 min ago"), so 90-92 count.
_wds="$T/.claude-state/loop-watchdog.state"; mkdir -p "$T/.claude-state"; _now=$(date +%s)
printf '%s\n' smoke-stale 30 "$(( _now - 5400 ))" "$(( _now - 7200 ))" 0 0 > "$_wds"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! loop-watchdog still armed: 'smoke-stale', last beat "9[0-2]" min ago (limit 30 min), no deadline"*"loop-watchdog.sh disarm"*) ok "bootup names a stale armed watchdog with the disarm command";;
  *) bad "bootup stale-watchdog line missing: $(printf '%s' "$out" | grep -a 'loop-watchdog' | tail -1)";;
esac
# Deadline passed + core reported done + fresh beat: the script's second alarm class.
printf '%s\n' smoke-overrun 30 "$_now" "$(( _now - 7200 ))" "$(( _now - 600 ))" 1 > "$_wds"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! loop-watchdog still armed: 'smoke-overrun'"*"deadline "[0-2][0-9]:[0-5][0-9]" PASSED"*) ok "bootup names a run past its deadline with the core done";;
  *) bad "bootup overrun-watchdog line missing: $(printf '%s' "$out" | grep -a 'loop-watchdog' | tail -1)";;
esac
# Negative controls: a fresh beat with an open core is a live run (even past its deadline —
# the duration is a floor), and no state file is nothing. Both must stay silent.
printf '%s\n' smoke-live 30 "$_now" "$(( _now - 7200 ))" "$(( _now - 600 ))" 0 > "$_wds"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"loop-watchdog still armed"*) bad "live run (fresh beat, core open) reported as stale";; *) ok "fresh beat: silent";; esac
CLAUDE_PROJECT_DIR="$T" bash "$CORE/scripts/loop-watchdog.sh" arm smoke-fresh 30 5 >/dev/null 2>&1
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"loop-watchdog still armed"*) bad "just-armed run reported as stale";; *) ok "just armed (real writer): silent";; esac
rm -rf "$T/.claude-state"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in *"loop-watchdog still armed"*) bad "no state file but a stale line";; *) ok "no state file: silent";; esac

# 5) Generators write LF on EVERY OS. Python's text mode translates "\n" into the
#    platform separator — the same file ended up with CRLF on Windows and LF on macOS
#    (measured 2026-08-10: 12 CRLF in a freshly generated REGISTRY.md, 65 in an
#    ecosystem.json). Same class as the cp1252 finding from 2026-08-04: text mode
#    follows the platform, not the format. Executed instead of linted, because only the
#    real run shows what lands in the bytes.
mkdir -p "$T/skills/smoke-skill"
printf -- '---\nname: smoke-skill\ndescription: fixture for the line-ending check\n---\n\n# Smoke\n' \
  > "$T/skills/smoke-skill/SKILL.md"
if "$PY" "$CORE/scripts/regen-skill-registry.py" --skills "$T/skills" >/dev/null 2>&1 \
   && [ -f "$T/skills/REGISTRY.md" ]; then
  if od -c "$T/skills/REGISTRY.md" | grep -q '\\r'; then
    bad "registry generator writes CRLF (newline= missing)"
  else
    ok "registry generator writes LF"
  fi
else
  bad "registry generator did not run (python present? exit?)"
fi

# 6) bootstrap-brain REJECTS a target path that is too long, instead of dying mid-run.
#    Measured 2026-08-10 (Windows 11, git 2.43): without core.longpaths git aborts at
#    target+content > 260 with "Filename too long", with longpaths at a ~243-character
#    target path with "'$GIT_DIR' too big" — both used to surface only AFTER the first
#    write, with a message that pointed at SSH. The check only runs where the limit
#    exists; on macOS/Linux it is reported as skipped, not as green.
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*)
    _long="$T/$(printf 'x%.0s' $(seq 1 210))"
    _out="$(bash "$CORE/scripts/bootstrap-brain.sh" "$_long" 2>&1)"; _rc=$?
    if [ "$_rc" -ne 0 ] && printf '%s' "$_out" | grep -qi "target path is"; then
      if [ -e "$_long" ]; then
        bad "bootstrap path check: rejected, but target already created (too late)"
      else
        ok "bootstrap rejects a too-long target path before writing"
      fi
    else
      bad "bootstrap path check: rc=$_rc, output: $(printf '%s' "$_out" | head -1)"
    fi
    ;;
  *) ok "bootstrap path check: skipped (path limit only exists on Windows)" ;;
esac

# 7) The repo linters must RUN on every OS, not just on the ubuntu lint job. The
#    english-only ratchet shipped with a posix-path bug that only Windows could see
#    (backslash comparison, 100 findings on a clean tree — PR #60); the ubuntu-only
#    lint job was structurally blind to it. Same class as every other check here:
#    execution on the OS is the only proof.
if "$PY" "$CORE/scripts/english-only.py" >/dev/null 2>&1; then
  ok "english-only ratchet runs clean on this OS"
else
  bad "english-only ratchet failed on this OS (path handling? baseline drift?)"
fi
if "$PY" "$CORE/scripts/suite-check.py" "$CORE" >/dev/null 2>&1; then
  ok "suite-check self-run clean on this OS"
else
  bad "suite-check self-run failed on this OS"
fi

# 8) MCP reconnect waiter: detects a changed boot stamp, and reports a stamp that never
#    changes as UNKNOWN rather than green. Its predecessor read `ps` output, which is
#    exactly what does not exist on Windows — so this one is executed here on all three.
printf '{"pid":1,"startedAt":"first"}' > "$T/mcp-boot.json"
( sleep 2; printf '{"pid":2,"startedAt":"second"}' > "$T/mcp-boot.json" ) &
_w="$(MCP_WAIT_POLL=1 bash "$CORE/scripts/wait-mcp-reconnect.sh" "$T/mcp-boot.json" 20 2>&1)"; _rc=$?
wait
case "$_rc:$_w" in
  0:*"RECONNECT DETECTED"*) ok "reconnect waiter detects a new boot stamp";;
  *) bad "reconnect waiter: rc=$_rc $(printf '%s' "$_w" | tr '\n' ' ')";;
esac
_w="$(MCP_WAIT_POLL=1 bash "$CORE/scripts/wait-mcp-reconnect.sh" "$T/mcp-boot.json" 2 2>&1)"; _rc=$?
case "$_rc:$_w" in
  2:*TIMEOUT*) ok "reconnect waiter reports an unchanged stamp as unknown (rc=2)";;
  *) bad "reconnect waiter timeout path: rc=$_rc (expected 2)";;
esac

# 9) Shared-memory pair: level 1 (bootup check) and level 2 (live watch). Both are git
#    plumbing plus text munging — the two things that diverge silently between GNU and
#    BSD userland — and level 2 is the only long-running loop the core ships. The watch
#    test builds its own sandbox repo, so this needs no network and no real data.
#    Level 1 against a repo that is NOT cloned must be silent, not an error: an instance
#    that does not take part in shared memory gets nagged at every single start otherwise.
#    Run as an instance OUTSIDE shared memory: since core #363 the check is loud when the
#    caller takes part (SHARED_MEMORY_SELF, a collab-watch.json, or the org repo existing), so
#    the caller's own env must not leak in — measured 2026-10-16 on a macOS instance, where
#    this case failed only because its shell had SHARED_MEMORY_SELF set (CI has none).
_sm="$(env -u SHARED_MEMORY_SELF -u SHARED_MEMORY_OWNER CLAUDE_PROJECT_DIR="$T" \
       SHARED_MEMORY_REPO="$T/not-cloned" SHARED_MEMORY_STATE="$T/sm-state.json" \
       bash "$CORE/helpers/shared-memory-check.sh" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ] && [ -z "$_sm" ]; then
  ok "shared-memory check stays silent without a cloned repo"
else
  bad "shared-memory check on missing repo: rc=$_rc out='$_sm'"
fi
#    A sub-test whose output is thrown away is the same defect it is meant to catch:
#    "it failed" without the line that says why sends the next person back to guessing.
_smw="$(bash "$CORE/scripts/shared-memory-watch-test.sh" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ]; then
  ok "shared-memory watch reports a foreign commit AND survives to report the next"
else
  bad "shared-memory watch negative control failed on this OS: $(printf '%s' "$_smw" | tr '\n' ' ' | tail -c 400)"
fi
_smc="$(bash "$CORE/scripts/shared-memory-watch-cursor-test.sh" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ]; then
  ok "shared-memory watch refuses a cursor of another repo and never overwrites it"
else
  bad "shared-memory watch cursor ownership failed on this OS: $(printf '%s' "$_smc" | tr '\n' ' ' | tail -c 400)"
fi
_smo="$(bash "$CORE/scripts/shared-memory-open-requests-test.sh" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ]; then
  ok "shared-memory open requests survive the cursor; a clean start prints a line"
else
  bad "shared-memory open-requests fixture failed on this OS: $(printf '%s' "$_smo" | grep FAIL | tr '\n' ' ' | tail -c 400)"
fi

# 10) invariant-check: pure-Python runner against a fixture register. Three cases in
#     one fixture: a matching baseline (ok), a NEW site (drift, exit 1), and an
#     explicitly named file target that --include does NOT match — the grep-era
#     defect: grep applied --include to command-line files too, so the register
#     carried a dead target and reported ok (P-1 in the runner itself).
mkdir -p "$T/inv/sub"
printf 'alpha MARKER1\n' > "$T/inv/sub/base.py"
printf 'no hit here\n' > "$T/inv/clean.py"
printf 'MARKER1 in explicit target\n' > "$T/inv/explicit.txt"
printf 'root: .\n\n## X-1 — fixture class\npattern: MARKER1\npaths: --include=*.py sub explicit.txt\nknown: sub/base.py=1 explicit.txt=1\nstatus: closed\n' > "$T/inv/reg.md"
_iv="$("$PY" "$CORE/scripts/invariant-check.py" "$T/inv/reg.md" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ]; then
  ok "invariant-check: baseline incl. explicit file target holds (grep-era dead target now searched)"
else
  bad "invariant-check baseline: rc=$_rc $(printf '%s' "$_iv" | tr '\n' ' ' | tail -c 300)"
fi
printf 'beta MARKER1\n' > "$T/inv/sub/new.py"
_iv="$("$PY" "$CORE/scripts/invariant-check.py" "$T/inv/reg.md" 2>&1)"; _rc=$?
case "$_rc:$_iv" in
  1:*"NEW site: sub/new.py"*) ok "invariant-check: new site fails loudly (drift ratchet)";;
  *) bad "invariant-check drift: rc=$_rc (expected 1 + NEW site)";;
esac

# 11) stop-verifier v2: reads the TURN from the transcript, not the working tree.
#     Case A: this turn Write()s code containing a marker -> block. Case B: the same
#     marker only in a doc file -> allow. The marker is assembled so this script never
#     contains it literally either.
_mk="$(printf 'TO%s' 'DO')"
_tr="$T/transcript.jsonl"
# node is a Windows binary under Git Bash and cannot open MSYS /tmp paths — hand it
# the mixed form (C:/...); everywhere else cygpath does not exist and the path stays.
_trn="$(cygpath -m "$_tr" 2>/dev/null || printf '%s' "$_tr")"
# The gate also reads the file (a marker counts only while it is still there): a real file.
mkdir -p "$T/sv"; printf '# %s later\n' "$_mk" > "$T/sv/a.py"
_svf="$(cygpath -m "$T/sv/a.py" 2>/dev/null || printf '%s' "$T/sv/a.py")"
printf '%s\n' '{"message":{"role":"user","content":"do the thing"}}' > "$_tr"
printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"%s","content":"# %s later\\n"}}]}}\n' "$_svf" "$_mk" >> "$_tr"
_sv="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$_trn" | node "$CORE/helpers/stop-verifier.cjs" 2>&1)"
case "$_sv" in
  *'"decision":"block"'*) ok "stop-verifier v2 blocks on a marker written this turn";;
  *) bad "stop-verifier v2 did not block: '$_sv'";;
esac
printf '%s\n' '{"message":{"role":"user","content":"next turn"}}' >> "$_tr"
printf '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"/x/notes.md","content":"# %s later\\n"}}]}}\n' "$_mk" >> "$_tr"
_sv="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$_trn" | node "$CORE/helpers/stop-verifier.cjs" 2>&1)"
if [ -z "$_sv" ]; then
  ok "stop-verifier v2 allows doc-only markers AND ignores the previous turn"
else
  bad "stop-verifier v2 blocked wrongly: '$_sv'"
fi

# 11b) class-gate: block on a code turn, silent on a doc-only turn, silent in
#      cooldown. Proven 14 days on one instance before moving here — these three
#      fixtures pin the mechanics that made it work (turn window, doc filter,
#      3-turn cooldown read from its own replayed feedback).
_tg="$T/gate-transcript.jsonl"
_tgn="$(cygpath -m "$_tg" 2>/dev/null || printf '%s' "$_tg")"
printf '%s\n' '{"message":{"role":"user","content":"build the thing"}}' > "$_tg"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/x/tool.py","new_string":"y = 2"}}]}}' >> "$_tg"
_cg="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$_tgn" | node "$CORE/helpers/class-gate.cjs" 2>&1)"
case "$_cg" in
  *CLASS-GATE*) ok "class-gate blocks after a code turn";;
  *) bad "class-gate did not block: '$_cg'";;
esac
printf '%s\n' '{"message":{"role":"user","content":"Stop hook feedback: CLASS-GATE (fires because work succeeded)"}}' >> "$_tg"
printf '%s\n' '{"message":{"role":"user","content":"next order"}}' >> "$_tg"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/x/tool2.py","new_string":"z = 3"}}]}}' >> "$_tg"
_cg="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$_tgn" | node "$CORE/helpers/class-gate.cjs" 2>&1)"
if [ -z "$_cg" ]; then
  ok "class-gate stays silent in the 3-turn cooldown"
else
  bad "class-gate fired inside cooldown: '$_cg'"
fi
printf '%s\n' '{"message":{"role":"user","content":"turn 2"}}' >> "$_tg"
printf '%s\n' '{"message":{"role":"user","content":"turn 3"}}' >> "$_tg"
printf '%s\n' '{"message":{"role":"user","content":"turn 4, docs please"}}' >> "$_tg"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"/x/notes.md","content":"docs"}}]}}' >> "$_tg"
_cg="$(printf '{"transcript_path":"%s","stop_hook_active":false}' "$_tgn" | node "$CORE/helpers/class-gate.cjs" 2>&1)"
if [ -z "$_cg" ]; then
  ok "class-gate ignores a doc-only turn (cooldown also elapsed)"
else
  bad "class-gate blocked a doc-only turn: '$_cg'"
fi

# 11b2) class-gate shows paths RELATIVE to cwd also when the transcript carries
#       Windows backslash paths — `cwd + '/'` never matched those, so the gate
#       printed absolute paths (cosmetic, measured 2026-08-19 on the Windows
#       instance). Pure string handling, so this runs on every OS.
printf '%s\n' '{"message":{"role":"user","content":"windows turn"}}' > "$_tg"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"C:\\x\\brain\\scripts\\tool3.py"}}]}}' >> "$_tg"
_cg="$(printf '{"transcript_path":"%s","cwd":"C:\\\\x\\\\brain","stop_hook_active":false}' "$_tgn" | node "$CORE/helpers/class-gate.cjs" 2>&1)"
case "$_cg" in
  *"Touched this turn: scripts/tool3.py"*) ok "class-gate strips the cwd prefix from backslash paths";;
  *) bad "class-gate backslash strip: '$(printf '%s' "$_cg" | grep -ao 'Touched this turn: [^\\n\"]*' | head -1)'";;
esac

# 11c) the register template must parse in the runner (a seed that the runner
#      rejects would ship a broken fixed step of the release catch-up).
mkdir -p "$T/regbrain/docs/maintenance"
cp "$CORE/templates/invariants.md" "$T/regbrain/docs/maintenance/invariants.md"
_rg="$("$PY" "$CORE/scripts/invariant-check.py" "$T/regbrain/docs/maintenance/invariants.md" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ]; then
  ok "invariant register template parses clean in the runner"
else
  bad "register template rejected: rc=$_rc $(printf '%s' "$_rg" | tr '\n' ' ' | tail -c 200)"
fi

# 12) bootup deadline math: a heading 3 days out must surface as '!! ... in 3 d'.
#     The old line said only 'present — check it' — presence, not effect.
mkdir -p "$T/docs/business"
_d3="$("$PY" -c 'import datetime;print(datetime.date.today()+datetime.timedelta(days=3))')"
printf '## %s — fixture deadline\n' "$_d3" > "$T/docs/business/deadlines.md"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! deadline $_d3 in 3 d"*) ok "bootup computes deadline distance (<7 d escalates)";;
  *) bad "bootup deadline math missing: $(printf '%s' "$out" | grep -ai deadline | tail -1)";;
esac
# The other side of the threshold: 10 d out must NOT escalate — without this a bootup that
# escalated every deadline would pass the check above (same boundary gap as the brain-scan
# DUE band, found in the review of #153).
_d10="$("$PY" -c 'import datetime;print(datetime.date.today()+datetime.timedelta(days=10))')"
printf '## %s — fixture deadline\n' "$_d10" > "$T/docs/business/deadlines.md"
out="$(CLAUDE_PROJECT_DIR="$T" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! deadline"*) bad "deadline 10 d out escalated (threshold is <7 d)";;
  *"deadlines: next $_d10 in 10 d"*) ok "deadline 10 d out stays a plain line";;
  *) bad "deadline 10 d out: $(printf '%s' "$out" | grep -ai deadline | tail -1)";;
esac

# 13) hook coverage: a core hook that no settings scope wires must be reported in a brain
#     WITHOUT the plugin (the v1.3.12 class-gate shipped consumed-but-wired-nowhere on a
#     live brain); a fully wired brain must stay silent. CLAUDE_CONFIG_DIR points into the
#     fixture so the runner's real user settings and plugins can never leak into the check.
#     Since 2.0.4 the demanded hooks come from core/hooks/hooks.json (the plugin ships it),
#     so "fully wired" here means: the template plus that file's hooks block in settings.json
#     — the state of a brain that wires the core hooks itself. The plugin cases (shipped hooks
#     count as wired, a copy is a duplicate) are scripts/test-hook-coverage.sh.
mkdir -p "$T/hookbrain/core/templates" "$T/hookbrain/core/helpers" "$T/hookbrain/core/hooks" "$T/hookbrain/.claude/rules" "$T/nocfg"
printf '{"names": ["placeholder"], "instances": []}\n' > "$T/hookbrain/.claude/rules/leak-names.json"
printf '{"domains": [], "inert_ok": "fixture brain, no live systems"}\n' > "$T/hookbrain/.claude/rules/live-read.json"
printf '{"suites": [], "inert_ok": "fixture brain, no live systems"}\n' > "$T/hookbrain/.claude/rules/live-watchdog.json"
cp "$CORE/templates/settings.json" "$T/hookbrain/core/templates/"
[ -f "$CORE/hooks/hooks.json" ] && cp "$CORE/hooks/hooks.json" "$T/hookbrain/core/hooks/"
[ -f "$CORE/hooks/pretool-gates.json" ] && cp "$CORE/hooks/pretool-gates.json" "$T/hookbrain/core/hooks/"   # the gates the dispatcher runs
cp "$CORE"/hooks/*.cjs "$T/hookbrain/core/hooks/" 2>/dev/null   # the preload the hook commands name (#683)
cp "$CORE"/helpers/*.cjs "$CORE"/helpers/*.sh "$T/hookbrain/core/helpers/" 2>/dev/null
# the brain's settings as a brain without the plugin wires them: template + core hooks
wire_hookbrain() {
  "$PY" -c 'import json,os,sys
t=json.load(open(sys.argv[1],encoding="utf-8")); h=sys.argv[2]
if os.path.isfile(h):
    hooks=json.load(open(h,encoding="utf-8")).get("hooks") or {}
    for ev,gs in hooks.items(): t.setdefault("hooks",{}).setdefault(ev,[]).extend(gs)
json.dump(t,open(sys.argv[3],"w",encoding="utf-8"),indent=2)' "$CORE/templates/settings.json" "$CORE/hooks/hooks.json" "$T/hookbrain/.claude/settings.json"
}
printf '{}\n' > "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"Stop: "*) ok "hook-coverage flags an unwired template hook (exit 1)";;
  *) bad "hook-coverage missing-hook case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
wire_hookbrain
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ] && [ -z "$_hc" ]; then
  ok "hook-coverage stays silent on a fully wired brain"
else
  bad "hook-coverage false alarm: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'"
fi
#     A template permission into the core that no scope grants is reported (measured
#     2026-10-11: a Windows brain without `Bash(node core/helpers/*)` could not run
#     `question-gate.cjs resolve` by itself); a BROADER glob counts as granted.
"$PY" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p,encoding="utf-8")); d["permissions"]["allow"]=[]
json.dump(d,open(p,"w",encoding="utf-8"),indent=2)' "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*'permissions: "Bash(node core/helpers/*)" from the core template is not granted'*) ok "hook-coverage names a core permission the brain does not grant";;
  *) bad "hook-coverage permission case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
#     The core update path names no core file but is reported the same way (measured
#     2026-10-18: a macOS brain without it could not switch its core channel by itself).
case "$_hc" in
  *'permissions: "Bash(claude plugin enable brain-core*)" from the core template is not granted'*) ok "hook-coverage names a missing core update permission";;
  *) bad "hook-coverage update-path case: out='$(printf '%s' "$_hc" | grep -a permissions: | head -1)'";;
esac
"$PY" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p,encoding="utf-8"))
d["permissions"]["allow"]=["Bash(node core/*)","Bash(python3 core/*)","Bash(python core/*)","Bash(bash core/*)","Bash(core/scripts/*)",
  "Bash(claude plugin *)","Bash(git -C core remote set-url --push origin DISABLED)"]
json.dump(d,open(p,"w",encoding="utf-8"),indent=2)' "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_hc" in
  *permissions:*) bad "hook-coverage permission false alarm with broader globs: '$(printf '%s' "$_hc" | grep -a permissions: | head -1)'";;
  *) ok "hook-coverage accepts a broader glob as granted";;
esac
wire_hookbrain
#     A gate wired WITHOUT the template's "onFailure": "block" fails open on a crash or a
#     timeout (Claude Code >= 2.1.295); hook-coverage names it. Strip the field from the
#     wired PreToolUse dispatcher only (it runs the gates since 2026-12-09) - the gates keep
#     theirs in core/hooks/pretool-gates.json and stay silent.
"$PY" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p,encoding="utf-8"))
for gs in d["hooks"].values():
    for g in gs:
        for h in g["hooks"]:
            if "pretool-dispatcher" in h.get("command",""): h.pop("onFailure",None)
json.dump(d,open(p,"w",encoding="utf-8"),indent=2)' "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"PreToolUse: pretool-dispatcher.cjs fails open"*)
    case "$_hc" in *file-guard*) bad "hook-coverage fail-open names a gate that carries the field";;
      *) ok "hook-coverage flags a gate wired without onFailure: block";; esac;;
  *) bad "hook-coverage fail-open case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
wire_hookbrain
#     A hook wired with a SHORTER timeout than the template is killed earlier than the core
#     plans for (the session start: 30 s kept, the template raised to 60). Named; the hooks
#     that keep the template's value stay silent.
"$PY" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p,encoding="utf-8"))
for gs in d["hooks"].values():
    for g in gs:
        for h in g["hooks"]:
            if "session-bootup" in h.get("command",""): h["timeout"]=1
json.dump(d,open(p,"w",encoding="utf-8"),indent=2)' "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"SessionStart: session-bootup.sh has timeout"*" s - the template gives it 120 s"*)
    case "$_hc" in *memory-sync*) bad "hook-coverage timeout names a hook that keeps the template value";;
      *) ok "hook-coverage flags a hook timeout shorter than the template's";; esac;;
  *) bad "hook-coverage timeout case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
wire_hookbrain
#     The name guard wired with an EMPTY watch list checks nothing - named, not silent.
printf '{"names": [], "instances": []}\n' > "$T/hookbrain/.claude/rules/leak-names.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"public-text-guard.cjs is wired but"*"checks nothing"*) ok "hook-coverage flags a name guard with an empty watch list";;
  *) bad "hook-coverage inert-guard case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
printf '{"names": ["placeholder"], "instances": []}\n' > "$T/hookbrain/.claude/rules/leak-names.json"
#     Any gate that declares INERT-WITHOUT in its header (measured 2026-10-12: live-read-gate
#     wired for weeks without live-read.json in a brain with three live systems). No file ->
#     named; empty domains without "inert_ok" -> named; filled domains -> silent (control).
rm -f "$T/hookbrain/.claude/rules/live-read.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"live-read-gate.cjs is wired but .claude/rules/live-read.json does not exist"*) ok "hook-coverage flags a data gate wired without its data file";;
  *) bad "hook-coverage missing-data case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
printf '{"domains": []}\n' > "$T/hookbrain/.claude/rules/live-read.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"live-read-gate.cjs is wired but .claude/rules/live-read.json has no domains"*) ok "hook-coverage flags empty gate data without an inert_ok reason";;
  *) bad "hook-coverage empty-data case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
printf '{"domains": [{"name": "x", "tools": ["^mcp__x__"], "required": [{"path": "docs/x.md"}]}]}\n' > "$T/hookbrain/.claude/rules/live-read.json"
#     A live system with no check registered for live-watchdog is named (writes run unmeasured).
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*'live system "x" (live-read.json) has no check in .claude/rules/live-watchdog.json'*) ok "hook-coverage names a live system without a registered check";;
  *) bad "hook-coverage unchecked-live-system case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
printf '{"suites": [{"name": "x", "writes": ["^mcp__x__set"], "check": ["node", "check.cjs"]}]}\n' > "$T/hookbrain/.claude/rules/live-watchdog.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ] && [ -z "$_hc" ]; then
  ok "hook-coverage stays silent once the gate has data (negative control)"
else
  bad "hook-coverage data-present false alarm: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'"
fi
printf '{"suites": [], "no_check": {"x": "fixture: the suite ships no check yet"}, "inert_ok": "fixture"}\n' > "$T/hookbrain/.claude/rules/live-watchdog.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_hc" in
  *'live system "x"'*) bad "hook-coverage ignores a no_check reason: '$(printf '%s' "$_hc" | head -1)'";;
  *) ok "hook-coverage accepts a declared no_check reason";;
esac
printf '{"domains": [], "inert_ok": "fixture brain, no live systems"}\n' > "$T/hookbrain/.claude/rules/live-read.json"
printf '{"suites": [], "inert_ok": "fixture brain, no live systems"}\n' > "$T/hookbrain/.claude/rules/live-watchdog.json"
#     Behind the dispatcher too: the template registers absence-gate; without its data it is named.
if [ -f "$CORE/templates/rules-instance/stop-checks.json" ] && grep -q "absence-gate" "$CORE/templates/rules-instance/stop-checks.json"; then
  cp "$CORE/templates/rules-instance/stop-checks.json" "$T/hookbrain/.claude/rules/stop-checks.json"
  _hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
  case "$_rc:$_hc" in
    1:*"Stop: absence-gate.cjs is wired but .claude/rules/absence-sources.json does not exist"*) ok "hook-coverage flags a dispatched data gate without its data";;
    *) bad "hook-coverage dispatched-data case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
  esac
  printf '{"roots": ["docs/"]}\n' > "$T/hookbrain/.claude/rules/absence-sources.json"
  _hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
  case "$_hc" in
    *absence-gate*) bad "hook-coverage names absence-gate although it has roots: '$(printf '%s' "$_hc" | head -1)'";;
    *) ok "hook-coverage silent on a dispatched gate with data (negative control)";;
  esac
  rm -f "$T/hookbrain/.claude/rules/stop-checks.json" "$T/hookbrain/.claude/rules/absence-sources.json"
fi
#     The reverse gap (measured 2026-10-11): a hook wired here whose helper the consumed core
#     does not ship refuses every call it matches (onFailure: block) - two sessions lost Bash.
#     Wire one extra gate pointing at a helper that is not in core/helpers: named, exit 1.
"$PY" -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p,encoding="utf-8"))
d["hooks"].setdefault("PreToolUse",[]).append({"matcher":"Bash","hooks":[{"type":"command","command":"node \"$CLAUDE_PROJECT_DIR/core/helpers/not-shipped-gate.cjs\"","timeout":10,"onFailure":"block"}]})
json.dump(d,open(p,"w",encoding="utf-8"),indent=2)' "$T/hookbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
case "$_rc:$_hc" in
  1:*"PreToolUse: not-shipped-gate.cjs is wired but the consumed core does not ship it"*) ok "hook-coverage flags a wired hook whose helper the core does not ship";;
  *) bad "hook-coverage wired-but-missing case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
esac
wire_hookbrain
#     Behind the dispatcher the same gap is silent: a registered stop check whose file is missing
#     is skipped. Register one that the core does not ship next to the template's checks.
if [ -f "$CORE/templates/rules-instance/stop-checks.json" ] && grep -q "stop-dispatcher" "$T/hookbrain/.claude/settings.json"; then
  "$PY" -c 'import json,sys
src,dst=sys.argv[1],sys.argv[2]; d=json.load(open(src,encoding="utf-8"))
d["checks"].append({"label":"X","marker":"X-GATE","cmd":"core/helpers/not-shipped-stop.cjs","mode":"block"})
json.dump(d,open(dst,"w",encoding="utf-8"),indent=2)' "$CORE/templates/rules-instance/stop-checks.json" "$T/hookbrain/.claude/rules/stop-checks.json"
  _hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/hookbrain" 2>&1)"; _rc=$?
  case "$_rc:$_hc" in
    1:*"Stop: not-shipped-stop.cjs is registered in .claude/rules/stop-checks.json but the consumed core does not ship it"*) ok "hook-coverage flags a registered stop check the core does not ship";;
    *) bad "hook-coverage stop-check-missing case: rc=$_rc out='$(printf '%s' "$_hc" | head -1)'";;
  esac
  rm -f "$T/hookbrain/.claude/rules/stop-checks.json"
fi
#     And the bootup voices it: the fixture brain gets the template but an empty
#     settings file — the !! line is the carrier that repeats until it is fixed.
printf '{}\n' > "$T/hookbrain/.claude/settings.json"
out="$(CLAUDE_PROJECT_DIR="$T/hookbrain" CLAUDE_CONFIG_DIR="$T/nocfg" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! hook coverage: "*"Stop: "*) ok "bootup voices unwired core hooks";;
  *) bad "bootup hook-coverage line missing";;
esac

# 13a) auto-fire coverage: an enabled plugin's skill missing from the instance's
#      auto-fire table is reported; a DEPRECATED pointer, an ignored id and a
#      DISABLED plugin are not; a covered table is silent (three brain-scans in a
#      row found the hand-kept table short on a live brain).
AF="$T/afbrain"; AC="$T/afcfg"; AP="$AC/plugins/cache/p"
mkdir -p "$AF/.claude/rules" "$AP/.claude-plugin" "$AP/skills/new-one" "$AP/skills/old-one" "$AP/skills/quiet-one" \
  "$AC/plugins/cache/off/.claude-plugin" "$AC/plugins/cache/off/skills/hidden"
printf '{"name":"px"}\n' > "$AP/.claude-plugin/plugin.json"
printf '{"name":"off"}\n' > "$AC/plugins/cache/off/.claude-plugin/plugin.json"
printf -- '---\nname: new-one\ndescription: does things\n---\n' > "$AP/skills/new-one/SKILL.md"
printf -- '---\nname: old-one\ndescription: DEPRECATED pointer\n---\n' > "$AP/skills/old-one/SKILL.md"
printf -- '---\nname: quiet-one\ndescription: manual only\n---\n' > "$AP/skills/quiet-one/SKILL.md"
printf -- '---\nname: hidden\ndescription: x\n---\n' > "$AC/plugins/cache/off/skills/hidden/SKILL.md"
"$PY" -c 'import json,sys; c=sys.argv[1]; json.dump({"plugins":{"px@m":[{"installPath":c+"/plugins/cache/p"}],"off@m":[{"installPath":c+"/plugins/cache/off"}]}},open(c+"/plugins/installed_plugins.json","w"))' "$AC"
printf '{"enabledPlugins":{"px@m":true,"off@m":false}}\n' > "$AC/settings.json"
printf '| x | `px:old-one` |\n<!-- auto-fire-ignore: px:quiet-one -->\n' > "$AF/.claude/rules/intelligence-instance.md"
_af="$(CLAUDE_CONFIG_DIR="$AC" "$PY" "$CORE/scripts/auto-fire-coverage.py" "$AF" 2>&1)"; _rc=$?
if [ "$_rc" -eq 1 ] && [ "$_af" = "px:new-one" ]; then
  ok "auto-fire-coverage names exactly the uncovered enabled skill (exit 1)"
else
  bad "auto-fire-coverage missing case: rc=$_rc out='$(printf '%s' "$_af" | tr '\n' ' ')'"
fi
out="$(CLAUDE_PROJECT_DIR="$AF" CLAUDE_CONFIG_DIR="$AC" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$out" in
  *"!! skills not in the auto-fire table"*px:new-one*) ok "bootup voices skills missing from the auto-fire table";;
  *) bad "bootup auto-fire-coverage line missing";;
esac
printf '| x | `px:new-one` |\n<!-- auto-fire-ignore: px:quiet-one -->\n' > "$AF/.claude/rules/intelligence-instance.md"
_af="$(CLAUDE_CONFIG_DIR="$AC" "$PY" "$CORE/scripts/auto-fire-coverage.py" "$AF" 2>&1)"; _rc=$?
if [ "$_rc" -eq 0 ] && [ -z "$_af" ]; then
  ok "auto-fire-coverage stays silent on a covered table"
else
  bad "auto-fire-coverage false alarm: rc=$_rc out='$_af'"
fi

# --- 12. the mechanisms prove themselves, on every OS ------------------------
# Fixtures instead of assertions about fixtures: each suite runs every helper it covers
# in BOTH directions. A helper that stops firing on one platform is otherwise invisible
# — it looks exactly like a helper that had nothing to say.
#
# DISCOVERED, never listed. The literal list this loop used to carry named five suites
# and had not grown with the repo: test-recall-gate.sh and four `*-test.py` suites ran
# in CI (linux) and nowhere else, so three Windows defects shipped unseen — a path
# comparison that missed every file, a generator writing CRLF, and that very fixture
# passing an unresolvable /tmp path into node. A hand-kept list of what to run is a
# second copy of the directory, and what it drops is exactly the OS coverage the suite
# was written for. Registered as OS-4 in docs/os-traps.md.
shopt -s nullglob
# Two naming shapes are in use (`test-<thing>.sh` and `<thing>-test.sh`); the glob
# covers both, or half the suites stay invisible for a reason nobody intended.
_suites=("$CORE"/scripts/test-*.sh "$CORE"/scripts/*-test.sh)
_pysuites=("$CORE"/scripts/*-test.py)
shopt -u nullglob
# In CI the next step ("fixture suites") runs every suite on its own, with a log group each. Measured
# 2026-11-02 (CI run of agent-brain #314, ubuntu): this loop and that step ran all ~170 suites twice in one
# job - 10.7 min smoke + 8 min suites. SMOKE_SUITES_RUN_BY_CI=1 (set by that job) skips the loop here; a
# local run of this script still runs everything.
if [ "${SMOKE_SUITES_RUN_BY_CI:-}" = 1 ]; then
  ok "fixture suites: run by the CI step after this one (SMOKE_SUITES_RUN_BY_CI=1)"
  _suites=(); _pysuites=()
elif [ ${#_suites[@]} -eq 0 ] && [ ${#_pysuites[@]} -eq 0 ]; then
  bad "fixture discovery found no suite at all — the glob, not the fixtures, is broken"
fi
# ${a[@]+"${a[@]}"}: under set -u, bash before 4.4 (stock macOS 3.2) takes an EMPTY array as unbound and
# dies here once the CI branch above empties both (measured 2026-11-05 on macOS, agent-brain #330).
for _s in ${_suites[@]+"${_suites[@]}"}; do
  suite="$(basename "$_s" .sh)"
  if _out="$(cd "$CORE" && bash "scripts/$suite.sh" 2>&1)"; then
    ok "$suite"
  else
    bad "$suite: $(printf '%s' "$_out" | grep -aE '^ *(FAIL|!!)' | head -2 | tr '\n' ' ')"
  fi
done
# The python fixtures carry the path- and file-writing classes — precisely the ones that
# behave differently here than on the OS they were written on.
# They run with the Windows ANSI codepage as stdout encoding on EVERY platform: a fixture
# that prints a character cp1252 cannot encode raised on windows-latest only (2026-10-28,
# a warning sign in a label), and the macOS and Linux runs plus the local mirror stayed
# green. Measured: all 42 suites pass under cp1252 once that fixture pins its stdout, and
# the unpinned version reproduces the Windows crash here.
for _s in ${_pysuites[@]+"${_pysuites[@]}"}; do
  suite="$(basename "$_s")"
  if _out="$(cd "$CORE" && PYTHONIOENCODING=cp1252 "$PY" "scripts/$suite" 2>&1)"; then
    ok "$suite"
  else
    # The exception line too: a traceback through a print() matched FAIL only on its source
    # line, so the log named the code and hid the error (2026-10-28).
    bad "$suite: $(printf '%s' "$_out" | grep -aE 'FAIL|Error:' | head -3 | tr '\n' ' ')"
  fi
done

# grep -aE throughout below: a FAILURE line is the one place the output must survive,
# and on Git Bash grep declared these streams binary and printed "Binary file (standard
# input) matches" INSTEAD of the failing line — the diagnostic replacing what it was
# asked to show, exactly when it mattered. Third site of that shape (session-bootup was
# the first two).
# --- 12b. the OS-trap register re-runs its own searches ----------------------
# Known Mac/Windows divergences slip past CI because the OS that can reproduce them is
# not the OS that runs it. docs/os-traps.md states each class as an invariant plus the
# search spanning its space; this runs those searches HERE, on whatever OS this is.
if _out="$(cd "$CORE" && "$PY" scripts/invariant-check.py docs/os-traps.md 2>&1)"; then
  ok "os-trap register: no new site"
else
  bad "os-trap register: $(printf '%s' "$_out" | grep -aE 'NEW site|drift|vanished|search failed' | head -2 | tr '\n' ' ')"
fi

# --- 13. hook-coverage understands indirection -------------------------------
# A dispatcher runs several checks itself, so settings name only the dispatcher.
# Matching on filenames alone reported those helpers as missing every session (measured
# 2026-08-20) — and a warning that is always there stops being a signal. Both halves are
# required: the dispatcher must be WIRED and the helper REGISTERED.
mkdir -p "$T/dispbrain/.claude/rules" "$T/dispbrain/core"
cp -R "$CORE/helpers" "$T/dispbrain/core/helpers"
cp -R "$CORE/templates" "$T/dispbrain/core/templates"
# Its OWN template that demands class-gate as a single Stop hook: the real template wires
# only the dispatcher since it ships stop-checks.json, and a capability asserted against
# whatever the real template contains would measure that content instead.
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"node \\"$CLAUDE_PROJECT_DIR/core/helpers/class-gate.cjs\\""}]}]}}\n' \
  > "$T/dispbrain/core/templates/settings.json"
printf '{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"node \\"$CLAUDE_PROJECT_DIR/core/helpers/stop-dispatcher.cjs\\""}]}]}}\n' \
  > "$T/dispbrain/.claude/settings.json"
printf '{"checks":[{"label":"C","marker":"CLASS-GATE","cmd":"core/helpers/class-gate.cjs","mode":"block"}]}\n' \
  > "$T/dispbrain/.claude/rules/stop-checks.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/dispbrain" 2>&1)"; _rc=$?
case "$_hc" in
  *class-gate*) bad "hook-coverage still reports a dispatcher-registered helper";;
  *) ok "hook-coverage accepts a helper registered behind a wired dispatcher";;
esac
# The bootup runs the machinery check itself, so no instance has to remember a settings
# line (third-instance proposal 2026-08-20, after two machines were measured without it).
# A template entry would have reached only newly bootstrapped brains; this reaches every
# brain that consumes the core. Asserted on the OUTPUT, because a call that silently
# does nothing is the failure this whole strand is about.
_bo="$(CLAUDE_PROJECT_DIR="$T/hookbrain" CLAUDE_CONFIG_DIR="$T/nocfg" bash "$CORE/helpers/session-bootup.sh" 2>&1)" || true
case "$_bo" in
  *brain-check:*) ok "bootup runs the machinery check itself";;
  *) bad "bootup does not run brain-check — an instance would have to remember it";;
esac

# A template hook in core/SCRIPTS must be demanded just like one in core/helpers.
# Measured 2026-08-20: brain-check.sh lives in scripts/, so a brain that never wired it
# was reported as fully covered — the check for "shipped but not wired" was blind to
# exactly that shape. The case builds its OWN template: asserting a capability against
# whatever the real template happens to contain measures that content instead.
mkdir -p "$T/scriptbrain/.claude" "$T/scriptbrain/core/templates" "$T/scriptbrain/core/scripts"
cp -R "$CORE/helpers" "$T/scriptbrain/core/helpers"
cp "$CORE/scripts/brain-check.sh" "$T/scriptbrain/core/scripts/brain-check.sh"
printf '%s' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/core/scripts/brain-check.sh\" --brief"}]}]}}' \
  > "$T/scriptbrain/core/templates/settings.json"
printf '{}\n' > "$T/scriptbrain/.claude/settings.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/scriptbrain" 2>&1)"
case "$_hc" in
  *brain-check.sh*) ok "hook-coverage demands a template hook from core/scripts";;
  *) bad "hook-coverage blind to core/scripts template hooks";;
esac

# ... and the same helper WITHOUT the registration must still be reported, otherwise the
# acceptance above would be a way to silence the check by writing an empty file.
printf '{"checks":[]}\n' > "$T/dispbrain/.claude/rules/stop-checks.json"
_hc="$(CLAUDE_CONFIG_DIR="$T/nocfg" "$PY" "$CORE/scripts/hook-coverage.py" "$T/dispbrain" 2>&1)"
case "$_hc" in
  *class-gate*) ok "hook-coverage still flags an unregistered helper";;
  *) bad "hook-coverage went blind: an unregistered helper was accepted";;
esac

# brain-friction.py is READ by brain-check.sh, so its stdout is an interface, not prose.
# Measured 2026-09-24 on a Windows brain (core v1.3.38): unpinned, Python wrote the
# headline's em dash as the single cp1252 byte 0x97 and ended every line CRLF. The `sed`
# that extracts the candidate count could consume neither, brain-check.sh compared
# `1<0x97> decide each, ...` against 0, printed `integer expression expected` and took its
# "needs a look" branch — a permanent false alarm at every session start, while a hand-run
# brain-check stayed green. Asserted on the BYTES, because that is what the consumer reads.
# Through a PIPE, deliberately: brain-check.sh reads this script in a command
# substitution, and the form differs. Measured the same day: unpinned, a plain `>` file
# redirect ended LF while the pipe ended CRLF, so a check written with `>` would have
# been green against the very defect it exists for.
_fr="$T/friction.out"
"$PY" "$CORE/scripts/brain-friction.py" "$CORE" 2>/dev/null | cat > "$_fr" || true
if [ ! -s "$_fr" ]; then
  bad "brain-friction wrote nothing — the byte assertions below would be vacuous"
else
  # The CR test reads BYTES in Python, not `grep "$(printf '\r')"`: measured the same day,
  # the command substitution handed grep an empty pattern, so that form matched every file
  # and reported LF for a file full of CRLF.
  if ! "$PY" -c "import sys; sys.exit(1 if b'\r' in open(sys.argv[1],'rb').read() else 0)" "$_fr"; then
    bad "brain-friction stdout carries CR — the count sed reads ends up non-numeric"
  else
    ok "brain-friction stdout is LF, the form its consumer parses"
  fi
  if "$PY" -c "import sys; open(sys.argv[1],encoding='utf-8').read()" "$_fr" 2>/dev/null; then
    ok "brain-friction stdout is UTF-8, not the platform codepage"
  else
    bad "brain-friction stdout is not UTF-8 — a regex .* stops at the invalid byte"
  fi
fi

# Same interface rule for shared-memory-lint.py: shared-memory-dream redirects `--inventory`
# into a JSON file its agents read. Measured 2026-10-19 on a Windows brain: unpinned, a
# description's middle dot left as the cp1252 byte 0xb7 and the file was no valid UTF-8.
_sm="$T/sm-os9"; mkdir -p "$_sm/core"
printf -- '---\nname: x\ndescription: "café · résumé"\nmetadata:\n  type: project\n---\nx\n' > "$_sm/core/x.md"
_inv="$T/sm-inventory.out"
"$PY" "$CORE/scripts/shared-memory-lint.py" --repo "$_sm" --inventory 2>/dev/null | cat > "$_inv" || true
if ! grep -q 'core/x.md' "$_inv" 2>/dev/null; then
  bad "shared-memory-lint --inventory did not list the planted entry — the byte assertion would be vacuous"
elif "$PY" -c "import sys,json; json.loads(open(sys.argv[1],encoding='utf-8').read())" "$_inv" 2>/dev/null; then
  ok "shared-memory-lint --inventory is UTF-8 JSON through a pipe"
else
  bad "shared-memory-lint --inventory is not UTF-8 JSON — the platform codepage leaked"
fi

# ... and when it says so, it must say WHAT. The brief branch extracts the candidate block
# with a `sed` range; its opening pattern had no room for the space brain-friction.py
# prints before the count, so the range never opened and the hook announced "needs a look"
# with nothing under it. A verdict with no detail is the shape this whole file exists for,
# and it had no fixture because the branch only runs when a candidate actually exists —
# so the fixture below MAKES one: a script declared hand-run that another script starts.
mkdir -p "$T/frictionbrain/.claude/rules" "$T/frictionbrain/scripts"
printf '{ "manual": ["tool-a.sh"] }\n' > "$T/frictionbrain/.claude/rules/manual-tools.json"
printf '#!/usr/bin/env bash\necho a\n' > "$T/frictionbrain/scripts/tool-a.sh"
printf '#!/usr/bin/env bash\nbash scripts/tool-a.sh\n' > "$T/frictionbrain/scripts/caller.sh"
_bc="$(CLAUDE_PROJECT_DIR="$T/frictionbrain" bash "$CORE/scripts/brain-check.sh" --brief "$T/frictionbrain" 2>&1)"
case "$_bc" in
  *"needs a look"*) ok "brief mode reports a friction candidate at all";;
  *) bad "brief mode stayed green on a brain with a declared-but-called hand tool";;
esac
case "$_bc" in
  *tool-a.sh*) ok "brief mode names WHAT to look at, not only that one should";;
  *) bad "brief mode said 'needs a look' and named nothing — the candidate block is swallowed";;
esac

# leak-scan --root: the scan measures the tree it is pointed at, with THAT tree's watch
# list. Before 2026-09-23 a brain calling core/scripts/leak-scan.py scanned the core
# submodule (ROOT = the script's own checkout) while reading names from the cwd — every
# brain re-measurement along that path was a pseudo-measurement. The home path is built
# at run time so this file does not trip the core's own leak-scan.
LR="$T/leakroot"
mkdir -p "$LR/.claude/rules" "$LR/docs"
printf '{"names": ["zzfixturename"]}\n' > "$LR/.claude/rules/leak-names.json"
printf 'owner zzfixturename at /%s/%s/x\n' Users zzfixtureuser > "$LR/docs/note.md"
_ls="$(cd "$T" && "$PY" "$CORE/scripts/leak-scan.py" --root "$LR" --only docs 2>&1)"; rc=$?
case "$_ls" in *"[person] docs/note.md"*) _p=1;; *) _p=0;; esac
case "$_ls" in *"[home_path] docs/note.md"*) _h=1;; *) _h=0;; esac
if [ "$rc" = 1 ] && [ "$_p" = 1 ] && [ "$_h" = 1 ]; then
  ok "leak-scan --root scans the caller's tree with its watch list"
else
  bad "leak-scan --root: rc=$rc person=$_p home=$_h $(printf '%s' "$_ls" | head -3)"
fi
# Negative control: the same call WITHOUT --root, from inside that tree, must not see it —
# the default stays the scanner's own checkout (suites and CI unchanged).
_ls="$(cd "$LR" && "$PY" "$CORE/scripts/leak-scan.py" --only docs 2>&1)"
case "$_ls" in
  *"docs/note.md"*) bad "leak-scan default root changed: it scanned the cwd";;
  *) ok "leak-scan default root stays the scanner's checkout";;
esac

# --- ecosystem-sync --write records the CURRENT plugin set --------------------
# A plugin pinned in the lockfile but no longer installed (a beta swaps one channel for
# another) was reported as drift and --write kept it, so the drift could never clear and
# handover-gate stayed red on every run. --write must drop it; a plain run still reports it.
EB="$T/ecobrain"; EC="$T/ecocfg"
mkdir -p "$EB/config" "$EC/plugins"
printf '{"core_contract":null,"repos":{},"plugins":{"_gemessen":"x","gone@m":{"version":"1"},"here@m":{"version":"2","commit":null}}}
' > "$EB/config/ecosystem.json"
printf '{"plugins":{"here@m":[{"version":"2"}]}}
' > "$EC/plugins/installed_plugins.json"
_es="$(cd "$EB" && CLAUDE_CONFIG_DIR="$EC" "$PY" "$CORE/scripts/ecosystem-sync.py" 2>&1)"
case "$_es" in
  *"plugin gone@m: pinned but not installed"*) ok "ecosystem-sync reports an uninstalled pinned plugin";;
  *) bad "ecosystem-sync missed the uninstalled plugin: $(printf '%s' "$_es" | tail -2)";;
esac
(cd "$EB" && CLAUDE_CONFIG_DIR="$EC" "$PY" "$CORE/scripts/ecosystem-sync.py" --write >/dev/null 2>&1)
_es="$(cd "$EB" && CLAUDE_CONFIG_DIR="$EC" "$PY" "$CORE/scripts/ecosystem-sync.py" 2>&1)"
case "$_es:$(cat "$EB/config/ecosystem.json")" in
  *"in sync"*'"_gemessen"'*) ok "ecosystem-sync --write drops it and keeps instance annotations";;
  *) bad "ecosystem-sync after --write: $(printf '%s' "$_es" | tail -2)";;
esac

echo
if [ "$fail" -eq 0 ]; then echo "portability-smoke: ALL checks passed"; else echo "portability-smoke: FAILURE (see FAIL lines)"; fi
exit "$fail"
