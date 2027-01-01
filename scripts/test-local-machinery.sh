#!/usr/bin/env bash
# Fixture for scripts/local-machinery.py — both directions for every class, plus the
# carrier-coverage self-test: a brain with ONE planted item per carrier type, every one must be
# reported, and removing a carrier from the scanner must turn its case red (negative control).
# The real home and the real global git config never reach the script: --home and
# GIT_CONFIG_GLOBAL point into the temp dir.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3; "$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
# A path that a native process reads from DATA (json, plist, git config) goes through cygpath
# on Windows (os-traps OS-3); argv paths are converted by Git Bash itself.
nat() { cygpath -m "$1" 2>/dev/null || printf '%s' "$1"; }

mkdir -p "$T/fakehome/Library/LaunchAgents"
export GIT_CONFIG_GLOBAL="$(nat "$T/gitconfig")" GIT_CONFIG_NOSYSTEM=1
: > "$T/gitconfig"
LM() { "$PY" "$HERE/local-machinery.py" --home "$T/fakehome" "$@"; }
run() { LM --repo "$T/b" --today "${TODAY:-2026-10-08}" "$@"; }

mk() { # $1 = settings hooks json, $2 = stop-checks json, $3 = declarations json
  rm -rf "$T/b"; mkdir -p "$T/b/.claude/rules"
  printf '%s' "$1" > "$T/b/.claude/settings.json"
  [[ -n "$2" ]] && printf '%s' "$2" > "$T/b/.claude/rules/stop-checks.json"
  [[ -n "$3" ]] && printf '%s' "$3" > "$T/b/.claude/rules/local-machinery.json"
  mkdir -p "$T/b/core/helpers"; : > "$T/b/core/helpers/a.cjs"; : > "$T/b/core/helpers/b.cjs"
  run
}
H() { printf '{"hooks":{"Stop":[{"hooks":[%s]}]}}' "$1"; }
C() { printf '{"type":"command","command":"%s"}' "$1"; }
CORE_HOOK="$(H "$(C 'node \"$CLAUDE_PROJECT_DIR/core/helpers/a.cjs\"')")"
X_HOOK="$(H "$(C 'node \"$CLAUDE_PROJECT_DIR/scripts/hooks/x.cjs\"')")"
decl() { printf '%s' "$1" > "$T/b/.claude/rules/local-machinery.json"; }

# --- hooks and stop checks ---------------------------------------------------------------
out=$(mk "$CORE_HOOK" '[{"cmd":"core/helpers/b.cjs"}]' '')
[[ -z "$out" ]] && ok "core-only-silent" || bad "core-only-silent: $out"

out=$(mk "$X_HOOK" '' '')
grep -q 'item(s) without a declaration (hook 1)' <<< "$out" && grep -q 'x.cjs' <<< "$out" \
  && grep -q '^local machinery summary: items=1 .*undeclared=1' <<< "$out" \
  && ok "undeclared-instance-named-with-summary" || bad "undeclared-instance-named-with-summary: $out"

mk "$X_HOOK" '' '' >/dev/null
mkdir -p "$T/b/scripts/hooks"; printf '// opens the slicer of plotter-7\n' > "$T/b/scripts/hooks/x.cjs"
decl '{"instance":{"scripts/hooks/x.cjs":{"reviewed":"2026-10-01","why":"renders only for this printer","evidence":"plotter-7"}}}'
out=$(run); [[ -z "$out" ]] && ok "declared-with-evidence-silent" || bad "declared-with-evidence-silent: $out"
decl '{"instance":{"scripts/hooks/x.cjs":"renders only for this printer"}}'
out=$(run); grep -q '^!! local machinery: 1 instance declaration(s) give a reason without evidence: scripts/hooks/x.cjs' <<< "$out" \
  && ok "string-declaration-reported-without-evidence" || bad "string-declaration-reported-without-evidence: $out"
decl '{"instance":{"scripts/hooks/x.cjs":{"why":"renders only for this printer","evidence":"venue-hall-b"}}}'
out=$(run); grep -q '^!! local machinery: 1 item(s) whose evidence does not hold.*x.cjs (venue-hall-b)' <<< "$out" \
  && ok "evidence-not-in-content-loud" || bad "evidence-not-in-content-loud: $out"

# Outside hooks: a dev checkout that EXISTS (its path travels as data inside the hook command).
mkdir -p "$T/dev/helpers"; : > "$T/dev/helpers/d.cjs"; : > "$T/dev/helpers/g.cjs"
DEV="$(nat "$T/dev")"
D_HOOK="$(H "$(C "node $DEV/helpers/d.cjs")")"
out=$(mk "$D_HOOK" '' '')
grep -q '^!! local machinery: 1 item(s) run from outside' <<< "$out" && ok "undeclared-outside-loud" || bad "undeclared-outside-loud: $out"
out=$(mk "$D_HOOK" '' "{\"alpha\":{\"$DEV/\":{\"kind\":\"test\",\"record\":\"o/r#1\",\"until\":\"2026-10-20\",\"why\":\"alpha\"}}}")
[[ -z "$out" ]] && ok "alpha-in-date-silent" || bad "alpha-in-date-silent: $out"
out=$(mk "$D_HOOK" '' "{\"alpha\":{\"$DEV/\":{\"until\":\"2026-10-01\",\"why\":\"alpha\"}}}")
grep -q 'past their date' <<< "$out" && ok "alpha-expired-loud" || bad "alpha-expired-loud: $out"
out=$(mk "$D_HOOK" '' "{\"alpha\":{\"$DEV/\":{\"why\":\"no date\"}}}")
grep -q 'past their date' <<< "$out" && ok "alpha-without-date-loud" || bad "alpha-without-date-loud: $out"
# one reading of a date (reviews of #1266): a date ahead is never past, whatever stands around it; one nobody can read is, and says why
for d in "2026-10-20 " " 2026-10-20" "2026-10-20T10:00" "2026-10-20 10:00"; do
  out=$(mk "$D_HOOK" '' "{\"alpha\":{\"$DEV/\":{\"kind\":\"test\",\"record\":\"o/r#1\",\"until\":\"$d\",\"why\":\"alpha\"}}}")
  [[ -z "$out" ]] && ok "alpha-date-ahead-silent '$d'" || bad "alpha-date-ahead-silent '$d': $out"
done
for d in 20271001 2026-13-40 soon; do
  out=$(mk "$D_HOOK" '' "{\"alpha\":{\"$DEV/\":{\"kind\":\"test\",\"record\":\"o/r#1\",\"until\":\"$d\",\"why\":\"alpha\"}}}")
  grep -q "no readable date: '$d'" <<< "$out" && ok "alpha-date-unreadable-said $d" || bad "alpha-date-unreadable-said $d: $out"
done
out=$(mk "$CORE_HOOK" "[{\"cmd\":\"$DEV/helpers/g.cjs\"}]" '')
grep -q 'run from outside' <<< "$out" && grep -q 'g.cjs' <<< "$out" && ok "stop-check-outside-counted" || bad "stop-check-outside-counted: $out"

# Missing targets: a hook or stop check whose script is gone stops running without a sound.
out=$(mk "$CORE_HOOK" "[{\"cmd\":\"$DEV/helpers/gone.cjs\"}]" "{\"alpha\":{\"$DEV/\":{\"until\":\"2026-10-20\",\"why\":\"alpha\"}}}")
grep -q '^!! local machinery: 1 hook or stop-check target(s) do not exist: stop-check: .*dev/helpers/gone.cjs' <<< "$out" \
  && ok "missing-stop-check-target-loud-even-when-declared" || bad "missing-stop-check-target-loud-even-when-declared: $out"
out=$(mk "$(H "$(C 'node \"$CLAUDE_PROJECT_DIR/core/helpers/gone.cjs\"')")" '' '')
grep -q 'target(s) do not exist: hook: core/helpers/gone.cjs' <<< "$out" && ok "missing-core-hook-target-loud" || bad "missing-core-hook-target-loud: $out"
# A user-level hook spelled with %USERPROFILE% (cmd /c on Windows): present = silent, gone = loud.
mkdir -p "$T/fakehome/.claude/helpers"; : > "$T/fakehome/.claude/helpers/toast.cjs"
out=$(mk "$(H "$(C 'cmd /c node \"%USERPROFILE%\\.claude\\helpers\\toast.cjs\" stop')")" '' '')
grep -q 'do not exist' <<< "$out" && bad "userprofile-hook-present-silent: $out" || ok "userprofile-hook-present-silent"
out=$(mk "$(H "$(C 'cmd /c node \"%USERPROFILE%\\.claude\\helpers\\gone.cjs\" stop')")" '' '')
grep -q 'do not exist.*gone.cjs' <<< "$out" && ok "userprofile-hook-gone-loud" || bad "userprofile-hook-gone-loud: $out"
rm -f "$T/fakehome/.claude/helpers/toast.cjs"

# Two contradicting places: declared manual, yet wired; declared both instance and alpha.
mk "$X_HOOK" '' '' >/dev/null
mkdir -p "$T/b/scripts/hooks"; printf '// x\n' > "$T/b/scripts/hooks/x.cjs"
printf '{"manual":["x.cjs"]}' > "$T/b/.claude/rules/manual-tools.json"
out=$(run); grep -q 'declared in two contradicting places: scripts/hooks/x.cjs (manual-tools.json, yet wired as hook)' <<< "$out" \
  && ok "manual-but-wired-contradiction-loud" || bad "manual-but-wired-contradiction-loud: $out"
printf '{"manual":["other.sh"]}' > "$T/b/.claude/rules/manual-tools.json"
out=$(run); ! grep -q 'contradicting' <<< "$out" && ok "manual-list-without-it-silent" || bad "manual-list-without-it-silent: $out"
decl '{"instance":{"scripts/hooks/":{"why":"w","evidence":"// x"}},"alpha":{"scripts/hooks/x.cjs":{"until":"2026-10-20","why":"a"}}}'
out=$(run); grep -q "declared both instance 'scripts/hooks/' and alpha 'scripts/hooks/x.cjs'" <<< "$out" \
  && ok "instance-and-alpha-contradiction-loud" || bad "instance-and-alpha-contradiction-loud: $out"
# A wrapper in front of a declared script is no contradiction: the wrapper's key matches by command text,
# the script's key by its own path, and the script's own key decides (2026-11-17).
mk "$(H "$(C 'bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/wrap.sh\" x python3 \"$CLAUDE_PROJECT_DIR/scripts/y.py\"')")" '' '' >/dev/null
mkdir -p "$T/b/scripts/hooks"; printf '# y of plotter-7\n' > "$T/b/scripts/y.py"; printf '# wrap\n' > "$T/b/scripts/hooks/wrap.sh"
decl '{"instance":{"scripts/y.py":{"why":"w","evidence":"plotter-7"}},"alpha":{"scripts/hooks/wrap.sh":{"until":"2026-10-20","why":"a"}}}'
out=$(run); ! grep -q 'contradicting' <<< "$out" && ok "wrapper-in-command-no-contradiction" || bad "wrapper-in-command-no-contradiction: $out"
# A broken settings.json is NAMED, still exit 0 (never blocks a start). Before 2026-11-29 this case asserted silence:
# the file was read as absent and its hooks fell out of the inventory without a word (weak-checks audit).
out=$(mk '{' '' ''); rc=$?
[[ $rc -eq 0 ]] && grep -q '^!! local machinery: unreadable: .*settings.json: present but cannot be read as JSON' <<< "$out" \
  && ok "broken-settings-named-exit0" || bad "broken-settings-named-exit0 rc=$rc: $out"
# A UTF-8 BOM (PowerShell 5.1 Out-File -Encoding utf8) is no break: the stop check behind it is inventoried.
out=$(mk "$CORE_HOOK" "$(printf '\357\273\277')"'[{"cmd":"scripts/hooks/g.cjs"}]' '')
grep -q 'g.cjs' <<< "$out" && ! grep -q 'unreadable' <<< "$out" \
  && ok "bom-stop-checks-read" || bad "bom-stop-checks-read: $out"

# --- edited core -------------------------------------------------------------------------
mk "$CORE_HOOK" '' '' >/dev/null
mkdir -p "$T/b/core"; git -C "$T/b/core" init -q
printf 'x\n' > "$T/b/core/rule.md"; git -C "$T/b/core" add rule.md
git -C "$T/b/core" -c user.email=t@t -c user.name=t commit -q -m init
out=$(run); [[ -z "$out" ]] && ok "clean-core-silent" || bad "clean-core-silent: $out"
printf 'y\n' >> "$T/b/core/rule.md"
out=$(run); grep -q 'core file(s) edited inside core/: rule.md' <<< "$out" && ok "edited-core-loud" || bad "edited-core-loud: $out"

# --- scripts: shadow, listing, declarations, alpha ----------------------------------------
mk "$CORE_HOOK" '' '' >/dev/null
mkdir -p "$T/b/core/scripts" "$T/b/scripts"
printf 'x\n' > "$T/b/core/scripts/invariant-check.py"; printf 'x\n' > "$T/b/scripts/invariant-check.py"
out=$(run); grep -q '^!! local machinery: 1 instance item(s) shadow a core item of the same name: scripts/invariant-check.py' <<< "$out" \
  && ok "shadow-script-loud" || bad "shadow-script-loud: $out"
printf 'import runpy\nrunpy.run_path("core/scripts/invariant-check.py")\n' > "$T/b/scripts/invariant-check.py"
out=$(run); grep -q '^!! local machinery: 1 same-named instance wrapper(s) only call the core item: scripts/invariant-check.py' <<< "$out" \
  && ! grep -q 'shadow a core item' <<< "$out" && ok "thin-wrapper-named-as-wrapper-not-shadow" || bad "thin-wrapper-named-as-wrapper-not-shadow: $out"
# 2026-10-27: a declared alpha copy of a merged core change the pin does not carry yet is told
# "remove the copy" — wrong while it differs from the pinned file, right once the pin equals it.
printf 'newer\n' > "$T/b/scripts/invariant-check.py"
decl '{"alpha":{"scripts/invariant-check.py":{"until":"2099-01-01","why":"core main ahead of the pin"}}}'
out=$(run); ! grep -q 'shadow a core item' <<< "$out" && ok "alpha-copy-ahead-of-pin-not-shadow" || bad "alpha-copy-ahead-of-pin-not-shadow: $out"
printf 'x\n' > "$T/b/scripts/invariant-check.py"
out=$(run); grep -q 'shadow a core item of the same name: scripts/invariant-check.py' <<< "$out" \
  && ok "alpha-copy-equal-to-pin-is-shadow" || bad "alpha-copy-equal-to-pin-is-shadow: $out"
decl '{}'
# 2026-11-03: same file name, another tool (under half of the core file's lines) is no shadow;
# a drifted copy that kept most lines still is.
printf 'a\nb\nc\nd\n' > "$T/b/core/scripts/invariant-check.py"; printf 'other\ntool\nc\n' > "$T/b/scripts/invariant-check.py"
out=$(run); ! grep -q 'shadow a core item' <<< "$out" && ok "same-name-other-tool-not-shadow" || bad "same-name-other-tool-not-shadow: $out"
printf 'a\nb\nc\nlocal\n' > "$T/b/scripts/invariant-check.py"
out=$(run); grep -q 'shadow a core item of the same name: scripts/invariant-check.py' <<< "$out" \
  && ok "drifted-copy-is-shadow" || bad "drifted-copy-is-shadow: $out"
printf 'x\n' > "$T/b/core/scripts/invariant-check.py"
rm -f "$T/b/scripts/invariant-check.py"
printf 'ssh rig-switch-a\n' > "$T/b/scripts/rig-check.sh"; printf 'x\n' > "$T/b/scripts/test-rig-check.sh"
out=$(run); grep -q 'without a declaration (script 1).*: scripts/rig-check.sh' <<< "$out" && ! grep -q 'test-rig-check' <<< "$out" \
  && ok "undeclared-script-listed-fixture-skipped" || bad "undeclared-script-listed-fixture-skipped: $out"
decl '{"instance":{"scripts/rig-":{"reviewed":"2026-10-01","why":"probes this venue only","evidence":"rig-switch-a"}}}'
out=$(run); [[ -z "$out" ]] && ok "declared-prefix-with-evidence-silent" || bad "declared-prefix-with-evidence-silent: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","record":"o/r#1","until":"2026-10-20","why":"core port"}}}'
out=$(run); [[ -z "$out" ]] && ok "alpha-script-in-date-silent" || bad "alpha-script-in-date-silent: $out"
out=$(TODAY=2026-10-21 run); grep -q 'past their date.*scripts/rig-check.sh' <<< "$out" && ok "alpha-script-expired-loud" || bad "alpha-script-expired-loud: $out"
# A test alpha names its record, and the record lives (2026-11-23): the kind alone used to pass, and an alpha ran
# to its date without writing the measurement its declaration named.
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"measures holds"}}}'
out=$(run); grep -q '^!! local machinery: 1 test alpha(s) whose measurement has no living record: scripts/rig-check.sh (test without record)' <<< "$out" \
  && grep -q '^local machinery summary: .*alpharecord=1' <<< "$out" \
  && ok "test-alpha-without-record-loud" || bad "test-alpha-without-record-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"measures holds","record":".claude-state/rig.jsonl"}}}'
out=$(run); grep -q 'no living record: scripts/rig-check.sh (record .claude-state/rig.jsonl does not exist)' <<< "$out" \
  && ok "test-alpha-record-missing-loud" || bad "test-alpha-record-missing-loud: $out"
mkdir -p "$T/b/.claude-state"; : > "$T/b/.claude-state/rig.jsonl"
touch -t 202610070000 "$T/b/.claude-state/rig.jsonl"
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-armed-and-fresh-silent" || bad "test-alpha-record-armed-and-fresh-silent: $out"
touch -t 202609010000 "$T/b/.claude-state/rig.jsonl"
out=$(run); grep -q 'no living record: scripts/rig-check.sh (record .claude-state/rig.jsonl not written for 37 d)' <<< "$out" \
  && ok "test-alpha-record-silent-loud" || bad "test-alpha-record-silent-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"monthly analysis","record":".claude-state/rig.jsonl","record_days":40}}}'
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-own-interval-silent" || bad "test-alpha-record-own-interval-silent: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"checks a PR head","record":["https://github.com/o/r/pull/9",".claude-state/rig.jsonl"],"record_days":40}}}'
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-list-with-url-silent" || bad "test-alpha-record-list-with-url-silent: $out"
rm -f "$T/b/.claude-state/rig.jsonl"
# round-2 review of the 2026-12-06 train: a blocking stop check traces to <marker>.runs.jsonl (core #730); a declaration
# naming <marker>.jsonl reads it as its record
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"measures holds","record":".claude-state/rig.jsonl"}}}'
: > "$T/b/.claude-state/rig.runs.jsonl"; touch -t 202610070000 "$T/b/.claude-state/rig.runs.jsonl"
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-read-from-runs-trace" || bad "test-alpha-record-read-from-runs-trace: $out"
touch -t 202609010000 "$T/b/.claude-state/rig.runs.jsonl"
out=$(run); grep -q 'no living record: scripts/rig-check.sh (record .claude-state/rig.jsonl not written for 37 d)' <<< "$out" \
  && ok "test-alpha-runs-trace-silent-loud" || bad "test-alpha-runs-trace-silent-loud: $out"
rm -f "$T/b/.claude-state/rig.runs.jsonl"
# Windows review of #650 (2026-11-24): a URL without its scheme and a folder of runs were "does not exist";
# a folder's freshness is its newest file, not the folder's own mtime
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"result on a page","record":"github.com/o/r/issues/3"}}}'
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-url-without-scheme-silent" || bad "test-alpha-record-url-without-scheme-silent: $out"
mkdir -p "$T/b/.claude-state/runs"; : > "$T/b/.claude-state/runs/a.md"; touch -t 202610070000 "$T/b/.claude-state/runs/a.md"
touch -t 202601010000 "$T/b/.claude-state/runs"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"one file per run","record":".claude-state/runs"}}}'
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-folder-fresh-file-silent" || bad "test-alpha-record-folder-fresh-file-silent: $out"
touch -t 202609010000 "$T/b/.claude-state/runs/a.md"
out=$(run); grep -q 'no living record: scripts/rig-check.sh (record .claude-state/runs not written for 37 d)' <<< "$out" \
  && ok "test-alpha-record-folder-stale-loud" || bad "test-alpha-record-folder-stale-loud: $out"
# Windows review of #688 (2026-11-26): a folder of per-run folders and an OS metadata file
mkdir -p "$T/b/.claude-state/runs/2026-09-01"; : > "$T/b/.claude-state/runs/2026-09-01/result.md"
touch -t 202609010000 "$T/b/.claude-state/runs/2026-09-01/result.md"; rm -f "$T/b/.claude-state/runs/a.md"
out=$(run); grep -q 'no living record: scripts/rig-check.sh (record .claude-state/runs not written for 37 d)' <<< "$out" \
  && ok "test-alpha-record-nested-folder-stale-loud" || bad "test-alpha-record-nested-folder-stale-loud: $out"
: > "$T/b/.claude-state/runs/desktop.ini"; touch -t 202610070000 "$T/b/.claude-state/runs/desktop.ini"
out=$(run); grep -q 'record .claude-state/runs not written for 37 d' <<< "$out" \
  && ok "test-alpha-record-metadata-file-is-no-write" || bad "test-alpha-record-metadata-file-is-no-write: $out"
rm -rf "$T/b/.claude-state/runs"
# weak-checks run 2026-11-29 (S16): an EMPTY folder counted as armed for good; now only for record_days after it was made
mkdir -p "$T/b/.claude-state/runs"; touch -t 202609010000 "$T/b/.claude-state/runs"
out=$(run); grep -q 'record .claude-state/runs is an empty folder, made 37 d ago' <<< "$out" \
  && ok "test-alpha-record-empty-folder-old-loud" || bad "test-alpha-record-empty-folder-old-loud: $out"
touch -t 202610070000 "$T/b/.claude-state/runs"
out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-empty-folder-new-silent" || bad "test-alpha-record-empty-folder-new-silent: $out"
rm -rf "$T/b/.claude-state/runs"
# Windows-only forms (`~\` and a Git Bash drive path): run where they mean something
if [ "${OS:-}" = Windows_NT ]; then
  mkdir -p "$T/fakehome/.claude-state"; : > "$T/fakehome/.claude-state/rig.jsonl"; touch -t 202610070000 "$T/fakehome/.claude-state/rig.jsonl"
  decl '{"alpha":{"scripts/rig-check.sh":{"kind":"test","until":"2026-10-20","why":"home record","record":"~\\.claude-state\\rig.jsonl"}}}'
  out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-tilde-backslash-silent (Windows)" || bad "tilde-backslash: $out"
  mkdir -p "$T/b/.claude-state"; : > "$T/b/.claude-state/rig.jsonl"; touch -t 202610070000 "$T/b/.claude-state/rig.jsonl"
  w="$(cygpath -m "$T/b/.claude-state")"   # C:/... - written back as the Git Bash form /c/...
  gb="/$(printf %s "${w:0:1}" | tr 'A-Z' 'a-z')/${w:3}/rig.jsonl"
  decl "{\"alpha\":{\"scripts/rig-check.sh\":{\"kind\":\"test\",\"until\":\"2026-10-20\",\"why\":\"drive path\",\"record\":\"$gb\"}}}"
  out=$(run); [[ -z "$out" ]] && ok "test-alpha-record-git-bash-drive-path-silent (Windows)" || bad "drive path ($gb): $out"
  rm -f "$T/b/.claude-state/rig.jsonl" "$T/fakehome/.claude-state/rig.jsonl"
else
  echo "  SKIP test-alpha-record ~\\ and /c/ forms (Windows only)"
fi
# Every alpha names its kind (operator 2026-11-17): test waits for its result, unreleased carries its core PR.
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"unreleased","until":"2026-10-20","why":"core feature","core_pr":"o/r#123"}}}'
out=$(run); [[ -z "$out" ]] && ok "alpha-unreleased-with-core-pr-silent" || bad "alpha-unreleased-with-core-pr-silent: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"unreleased","until":"2026-10-20","why":"core feature","core_pr":"https://github.com/o/r/pull/9"}}}'
out=$(run); [[ -z "$out" ]] && ok "alpha-unreleased-with-pr-url-silent" || bad "alpha-unreleased-with-pr-url-silent: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"unreleased","until":"2026-10-20","why":"core feature"}}}'
out=$(run); grep -q '^!! local machinery: 1 alpha declaration(s) without a valid kind: scripts/rig-check.sh (unreleased without core_pr)' <<< "$out" \
  && grep -q '^local machinery summary: .*alphakind=1' <<< "$out" \
  && ok "alpha-unreleased-without-core-pr-loud" || bad "alpha-unreleased-without-core-pr-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"unreleased","until":"2026-10-20","why":"core feature","core_pr":"soon"}}}'
out=$(run); grep -q 'without a valid kind: scripts/rig-check.sh (unreleased without core_pr)' <<< "$out" \
  && ok "alpha-unreleased-core-pr-not-a-pr-loud" || bad "alpha-unreleased-core-pr-not-a-pr-loud: $out"
# A bare "#n" names no repo (Windows review 2026-11-17).
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"unreleased","until":"2026-10-20","why":"core feature","core_pr":"#123"}}}'
out=$(run); grep -q 'without a valid kind: scripts/rig-check.sh (unreleased without core_pr)' <<< "$out" \
  && ok "alpha-unreleased-core-pr-without-repo-loud" || bad "alpha-unreleased-core-pr-without-repo-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"until":"2026-10-20","why":"core port"}}}'
out=$(run); grep -q "without a valid kind: scripts/rig-check.sh (no kind)" <<< "$out" \
  && ok "alpha-without-kind-loud" || bad "alpha-without-kind-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":"core port"}}'
out=$(run); grep -q "without a valid kind: scripts/rig-check.sh (no kind)" <<< "$out" \
  && ok "alpha-string-form-without-kind-loud" || bad "alpha-string-form-without-kind-loud: $out"
decl '{"alpha":{"scripts/rig-check.sh":{"kind":"later","until":"2026-10-20","why":"core port"}}}'
out=$(run); grep -q "without a valid kind: scripts/rig-check.sh (kind 'later')" <<< "$out" \
  && ok "alpha-unknown-kind-loud" || bad "alpha-unknown-kind-loud: $out"

# --- identity tokens: an undeclared item without any is presumably general ----------------
decl '{"identity_tokens":{"devices":["rig-switch-a"],"hosts":["203.0.113.7"]}}'
out=$(run); grep -q 'without a declaration (script 1)' <<< "$out" && ! grep -q 'presumably general' <<< "$out" \
  && ok "item-with-identity-token-undeclared-not-general" || bad "item-with-identity-token-undeclared-not-general: $out"
printf 'echo generic retry helper\n' > "$T/b/scripts/rig-check.sh"
out=$(run); grep -q '^!! local machinery: 1 undeclared item(s) contain none of this brain.s identity tokens, presumably general: scripts/rig-check.sh' <<< "$out" \
  && grep -q 'general=1' <<< "$out" && ok "item-without-identity-token-general-loud" || bad "item-without-identity-token-general-loud: $out"
printf 'ping 203.0.113.70\n' > "$T/b/scripts/rig-check.sh"   # a longer IP is not the token
out=$(run); grep -q 'presumably general' <<< "$out" && ok "identity-token-word-boundary" || bad "identity-token-word-boundary: $out"
# evidence must be an identity token (2026-11-02): a word the item contains is not enough
printf 'ping rig-switch-a over DMX\n' > "$T/b/scripts/rig-check.sh"
decl '{"identity_tokens":["rig-switch-a"],"instance":{"scripts/rig-check.sh":{"reviewed":"2026-10-01","why":"x","evidence":"DMX"}}}'
out=$(run); grep -q 'DMX is no identity token of this brain' <<< "$out" && grep -q 'badevidence=1' <<< "$out" \
  && ok "evidence-not-an-identity-token-loud" || bad "evidence-not-an-identity-token-loud: $out"
decl '{"identity_tokens":["rig-switch-a"],"instance":{"scripts/rig-check.sh":{"reviewed":"2026-10-01","why":"x","evidence":"rig-switch-a"}}}'
out=$(run); [[ -z "$out" ]] && ok "evidence-an-identity-token-silent" || bad "evidence-an-identity-token-silent: $out"
# an identity token that is a published suite's name marks every user of that suite
mkdir -p "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin"
printf '{"plugins":[{"name":"widget-next","source":{"source":"github","repo":"o/widget-suite"}}]}' \
  > "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin/marketplace.json"
decl '{"identity_tokens":["rig-switch-a","widget"],"instance":{"scripts/rig-check.sh":{"reviewed":"2026-10-01","why":"x","evidence":"rig-switch-a"}}}'
out=$(run); grep -q 'identity_tokens: widget (the name of a published plugin or suite' <<< "$out" \
  && ok "identity-token-naming-a-suite-loud" || bad "identity-token-naming-a-suite-loud: $out"
rm -rf "$T/fakehome/.claude/plugins/marketplaces"
# --- external (third-party, used as is) and reach analysis as evidence --------------------
T_ID='"identity_tokens":["rig-switch-a"]'
decl "{$T_ID,\"external\":{\"scripts/rig-check.sh\":{\"reviewed\":\"2026-10-01\",\"source\":\"vendor pack 1.2\"}}}"
out=$(run); [[ -z "$out" ]] && ok "external-with-source-silent" || bad "external-with-source-silent: $out"
decl "{$T_ID,\"external\":{\"scripts/rig-check.sh\":{\"why\":\"someone's\"}}}"
out=$(run); grep -q 'noevidence=1' <<< "$out" && ok "external-without-source-loud" || bad "external-without-source-loud: $out"
mkdir -p "$T/b/docs"; printf '| scripts/rig-check.sh | instance |\n' > "$T/b/docs/reach.md"
decl "{$T_ID,\"instance\":{\"scripts/rig-check.sh\":{\"reviewed\":\"2026-10-01\",\"why\":\"judged\",\"reach\":\"docs/reach.md\"}}}"
out=$(run); [[ -z "$out" ]] && ok "reach-naming-the-item-silent" || bad "reach-naming-the-item-silent: $out"
printf 'nothing here\n' > "$T/b/docs/reach.md"
out=$(run); grep -q 'badevidence=1' <<< "$out" && ok "reach-not-naming-the-item-loud" || bad "reach-not-naming-the-item-loud: $out"
rm -f "$T/b/docs/reach.md"
out=$(run); grep -q 'badevidence=1' <<< "$out" && ok "reach-file-missing-loud" || bad "reach-file-missing-loud: $out"
# a folder declared by prefix: naming the prefix in the reach analysis covers every file in it
mkdir -p "$T/b/scripts/tool"; printf 'echo a\n' > "$T/b/scripts/tool/a.sh"; printf 'echo b\n' > "$T/b/scripts/tool/b.sh"
printf '| scripts/rig-check.sh | instance |\n| scripts/tool/ | instance, one tool |\n' > "$T/b/docs/reach.md"
decl "{$T_ID,\"instance\":{\"scripts/rig-check.sh\":{\"reviewed\":\"2026-10-01\",\"why\":\"judged\",\"reach\":\"docs/reach.md\"},\"scripts/tool/\":{\"reviewed\":\"2026-10-01\",\"why\":\"one tool\",\"reach\":\"docs/reach.md\"}}}"
out=$(run); [[ -z "$out" ]] && ok "reach-naming-the-prefix-silent" || bad "reach-naming-the-prefix-silent: $out"
printf '| scripts/rig-check.sh | instance |\n' > "$T/b/docs/reach.md"
out=$(run); grep -q 'badevidence=2' <<< "$out" && ok "reach-naming-neither-prefix-nor-file-loud" || bad "reach-naming-neither-prefix-nor-file-loud: $out"
rm -rf "$T/b/scripts/tool" "$T/b/docs/reach.md"

# --- near-duplicates of core tools --------------------------------------------------------
rm -f "$T/b/.claude/rules/local-machinery.json"
printf 'x\n' > "$T/b/core/scripts/wait-mcp-reconnect.sh"; printf 'x\n' > "$T/b/core/scripts/brain-check.sh"
printf 'restart helper\n' > "$T/b/scripts/wait-mcp-restart.sh"
out=$(run); grep -q 'near-duplicate of a core item: scripts/wait-mcp-restart.sh (core scripts/wait-mcp-reconnect.sh)' <<< "$out" \
  && ok "near-duplicate-named" || bad "near-duplicate-named: $out"
grep -q 'rig-check.sh (core' <<< "$out" && bad "one-shared-token-is-not-a-duplicate: $out" || ok "one-shared-token-is-not-a-duplicate"
decl '{"instance":{"scripts/wait-mcp-restart.sh":{"reviewed":"2026-10-01","why":"x","evidence":"restart","distinct_from":"wait-mcp-reconnect"}}}'
out=$(run); ! grep -q 'near-duplicate' <<< "$out" && ! grep -q 'wait-mcp-restart' <<< "$out" && ok "distinct-from-silences-duplicate" || bad "distinct-from-silences-duplicate: $out"

# --- skill and workflow shadows -----------------------------------------------------------
mk "$CORE_HOOK" '' '' >/dev/null
mkdir -p "$T/b/core/skills/caveman" "$T/b/core/workflows" "$T/b/.claude/skills/caveman" "$T/b/.claude/workflows"
printf 'x\n' > "$T/b/core/skills/caveman/SKILL.md"; printf 'x\n' > "$T/b/.claude/skills/caveman/SKILL.md"
printf 'x\n' > "$T/b/core/workflows/brain-scan.js"; printf 'x\n' > "$T/b/.claude/workflows/brain-scan.js"
out=$(run); grep -q 'shadow a core item.*\.claude/skills/caveman' <<< "$out" && grep -q 'shadow a core item.*\.claude/workflows/brain-scan.js' <<< "$out" \
  && ok "skill-and-workflow-shadow-loud" || bad "skill-and-workflow-shadow-loud: $out"
rm -rf "$T/b/.claude/skills/caveman" "$T/b/.claude/workflows/brain-scan.js"
ln -s "$T/b/core/skills/caveman" "$T/b/.claude/skills/caveman" 2>/dev/null
if [[ -L "$T/b/.claude/skills/caveman" ]]; then
  out=$(run); [[ -z "$out" ]] && ok "skill-symlink-to-core-silent" || bad "skill-symlink-to-core-silent: $out"
else
  echo "  SKIP skill-symlink-to-core-silent (no symlinks on this platform)"
fi

# --- plugins: core and suites are not items ------------------------------------------------
mk '{"enabledPlugins":{"brain-core@m":false,"brain-core-next@m":true,"td@m":true,"off@m":false}}' '' '' >/dev/null
mkdir -p "$T/b/config"; printf '{"repos":{"td-suite":{"kind":"suite","consumer_plugin":"td@m"}}}' > "$T/b/config/ecosystem.json"
out=$(run); [[ -z "$out" ]] && ok "core-suite-disabled-plugins-silent" || bad "core-suite-disabled-plugins-silent: $out"
printf '{"repos":{}}' > "$T/b/config/ecosystem.json"
out=$(run); grep -q 'plugin:td@m' <<< "$out" && ! grep -q 'brain-core' <<< "$out" && ! grep -q 'off@m' <<< "$out" \
  && ok "unlisted-plugin-reported" || bad "unlisted-plugin-reported: $out"
# The marketplace plugin of a listed suite is the defined way, even when ecosystem.json does not
# name it yet (measured 2026-10-11).
mkdir -p "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin"
printf '{"plugins":[{"name":"td","source":{"source":"github","repo":"o/td-suite"}}]}' \
  > "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin/marketplace.json"
printf '{"repos":{"td-suite":{"kind":"suite"}}}' > "$T/b/config/ecosystem.json"
out=$(run); ! grep -q 'plugin:td@m' <<< "$out" && ok "marketplace-plugin-of-listed-suite-silent" || bad "marketplace-plugin-of-listed-suite-silent: $out"
printf '{"repos":{}}' > "$T/b/config/ecosystem.json"
out=$(run); grep -q 'plugin:td@m' <<< "$out" && ok "marketplace-plugin-of-unlisted-repo-reported" || bad "marketplace-plugin-of-unlisted-repo-reported: $out"
rm -rf "$T/fakehome/.claude/plugins/marketplaces"
# 2026-10-28 (operator word): the stable AND the beta channel of one suite enabled at once is loud;
# one channel, or the other plugin disabled, is silent.
mk '{"enabledPlugins":{"brain-core-next@m":true,"td@m":true,"td-next@m":true}}' '' '' >/dev/null
mkdir -p "$T/b/config"  # mk rebuilds $T/b without config/ (2026-11-05: the write below failed silently)
printf '{"repos":{"td-suite":{"kind":"suite","consumer_plugin":"td-next@m"}}}' > "$T/b/config/ecosystem.json"
out=$(run); grep -q '^!! local machinery: 1 suite(s) with the stable AND the beta plugin enabled at once: td + td-next (m)' <<< "$out" \
  && ok "both-channels-loud" || bad "both-channels-loud: $out"
mk '{"enabledPlugins":{"brain-core-next@m":true,"td@m":false,"td-next@m":true}}' '' '' >/dev/null
out=$(run); ! grep -q 'stable AND the beta' <<< "$out" && ok "one-channel-silent" || bad "one-channel-silent: $out"
mk '{"enabledPlugins":{"brain-core@m":true,"brain-core-next@m":true}}' '' '' >/dev/null
out=$(run); grep -q 'brain-core + brain-core-next (m)' <<< "$out" && ok "both-core-channels-loud" || bad "both-core-channels-loud: $out"

# --- git hooks: global hooksPath outside the brain ----------------------------------------
mk "$CORE_HOOK" '' '' >/dev/null; git -C "$T/b" init -q
mkdir -p "$T/ghooks"; printf '#!/bin/sh\n' > "$T/ghooks/pre-push"; printf 'x\n' > "$T/ghooks/helper.py"
out=$(run); [[ -z "$out" ]] && ok "no-hooks-path-silent" || bad "no-hooks-path-silent: $out"
git config --file "$T/gitconfig" core.hooksPath "$(nat "$T/ghooks")"
out=$(run); grep -q 'run from outside.*ghooks/pre-push' <<< "$out" && ! grep -q 'helper.py' <<< "$out" \
  && ok "global-git-hook-outside-loud" || bad "global-git-hook-outside-loud: $out"
: > "$T/gitconfig"

# --- scheduled jobs ------------------------------------------------------------------------
mk "$CORE_HOOK" '' '' >/dev/null
printf '<plist><string>/opt/other/run.sh</string></plist>\n' > "$T/fakehome/Library/LaunchAgents/other.plist"
out=$(run); [[ -z "$out" ]] && ok "foreign-scheduled-job-silent" || bad "foreign-scheduled-job-silent: $out"
rm -f "$T/fakehome/Library/LaunchAgents/other.plist"
mkdir -p "$T/fakehome2"
out=$(LM --home "$T/fakehome2" --repo "$T/b" --today 2026-10-08)
if command -v schtasks >/dev/null 2>&1; then
  ! grep -q 'unchecked=scheduled' <<< "$out" && ok "scheduled-checked-via-schtasks" || bad "scheduled-checked-via-schtasks: $out"
else
  grep -q '^local machinery summary: .* unchecked=scheduled$' <<< "$out" && ok "scheduled-unchecked-said-once" || bad "scheduled-unchecked-said-once: $out"
fi

# schtasks is asked once per day, not at every session start (2026-12-10, Windows: 7 s warm, a start killed at 120 s).
# The function itself with a stubbed schtasks, so the case runs on every OS.
mkdir -p "$T/day"
out="$("$PY" -c 'import importlib.util, json, pathlib, sys, types
s = importlib.util.spec_from_file_location("lm", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
root = pathlib.Path(sys.argv[2]); calls = []
def fake(*a, **k):
    calls.append(1)
    return types.SimpleNamespace(returncode=0, stdout="\"Host\",\"TaskName\",\"Run\"\n\"h\",\"\\job\",\"%s/x.cmd\"\n" % root.as_posix())
m.shutil.which = lambda n: "schtasks"; m.subprocess.run = fake
C = types.SimpleNamespace(root=root, repo_abs=root.as_posix(), home=root / "nohome", unchecked=[])
def names(): return [i["name"] for i in m.scan_scheduled(C)]
a, b = names(), names(); print(len(calls), a == b == ["job"])
f = root / ".claude-state" / "local-machinery-schtasks.json"
d = json.loads(f.read_text(encoding="utf-8")); d["date"] = "2000-01-01"; f.write_text(json.dumps(d), encoding="utf-8")
names(); print(len(calls))' "$HERE/local-machinery.py" "$(nat "$T/day")" 2>&1)"
[[ "$(tr -d '\r' <<< "$out")" == $'1 True\n2' ]] && ok "scheduled-schtasks-asked-once-a-day" || bad "scheduled-schtasks-asked-once-a-day: $out"

# --- tool sources off main (MCP server path or skill symlink into a suite checkout) -------
mkdir -p "$T/suite/skills/s1"; printf 'x\n' > "$T/suite/server.js"
git -C "$T/suite" init -q -b main; git -C "$T/suite" add -A
git -C "$T/suite" -c user.email=t@t -c user.name=t commit -q -m init
mk "$CORE_HOOK" '' '' >/dev/null
printf '{"mcpServers":{"s":{"command":"node","args":["%s"]}}}' "$(nat "$T/suite/server.js")" > "$T/b/.mcp.json"
out=$(run); [[ -z "$out" ]] && ok "mcp-source-on-main-silent" || bad "mcp-source-on-main-silent: $out"
git -C "$T/suite" checkout -q -b feat/x
out=$(run); grep -q 'suite@feat/x' <<< "$out" && ok "mcp-source-off-main-loud" || bad "mcp-source-off-main-loud: $out"
decl "$(printf '{"alpha":{"%s":{"kind":"test","record":"o/r#1","until":"2026-10-20","why":"alpha"}}}' "$(nat "$T/suite")")"
out=$(run); [[ -z "$out" ]] && ok "off-main-declared-alpha-silent" || bad "off-main-declared-alpha-silent: $out"
rm -f "$T/b/.mcp.json" "$T/b/.claude/rules/local-machinery.json"; mkdir -p "$T/b/.claude/skills"
ln -s "$T/suite/skills/s1" "$T/b/.claude/skills/s1" 2>/dev/null
if [[ -L "$T/b/.claude/skills/s1" ]]; then
  out=$(run); grep -q 'suite@feat/x' <<< "$out" && ok "skill-symlink-off-main-loud" || bad "skill-symlink-off-main-loud: $out"
else
  echo "  SKIP skill-symlink-off-main-loud (no symlinks on this platform)"
fi

# --- a clone of a suite that ships as a plugin (operator order 2026-10-11) ----------------
git -C "$T/suite" checkout -q main
git -C "$T/suite" remote add origin https://github.com/o/suite.git
rm -rf "$T/b/.claude/skills/s1"
printf '{"mcpServers":{"s":{"command":"node","args":["%s"]}}}' "$(nat "$T/suite/server.js")" > "$T/b/.mcp.json"
out=$(run); [[ -z "$out" ]] && ok "clone-of-unpublished-suite-silent" || bad "clone-of-unpublished-suite-silent: $out"
mkdir -p "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin"
printf '{"plugins":[{"name":"suite","source":{"source":"github","repo":"o/suite"}}]}' \
  > "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin/marketplace.json"
out=$(run); grep -q 'suite clone.*plugin suite@m' <<< "$out" && grep -q 'clone=1' <<< "$out" \
  && ok "clone-of-published-suite-loud-even-on-main" || bad "clone-of-published-suite-loud-even-on-main: $out"
# The same entry in the "url" form (HTTPS clone URL, 2026-11-02) names the same repo.
printf '{"plugins":[{"name":"suite","source":{"source":"url","url":"https://github.com/o/suite.git","ref":"v1"}}]}' \
  > "$T/fakehome/.claude/plugins/marketplaces/m/.claude-plugin/marketplace.json"
out=$(run); grep -q 'suite clone.*plugin suite@m' <<< "$out" \
  && ok "url-source-names-the-same-repo" || bad "url-source-names-the-same-repo: $out"
decl "$(printf '{"alpha":{"%s":{"kind":"test","record":"o/r#1","until":"2026-10-20","why":"checking a PR head"}}}' "$(nat "$T/suite")")"
out=$(run); [[ -z "$out" ]] && ok "clone-declared-alpha-silent" || bad "clone-declared-alpha-silent: $out"
out=$(TODAY=2026-10-21 run); grep -q 'past their date' <<< "$out" \
  && ok "clone-on-main-alpha-expired-loud" || bad "clone-on-main-alpha-expired-loud: $out"
# The same clone wired outside .mcp.json: `claude mcp add -s local` writes ~/.claude.json
# projects[<brain>].mcpServers, `-s user` its top-level mcpServers. Both feed this brain.
rm -f "$T/b/.mcp.json" "$T/b/.claude/rules/local-machinery.json"
srv="$(printf '{"s":{"command":"node","args":["%s"]}}' "$(nat "$T/suite/server.js")")"
printf '{"projects":{"%s":{"mcpServers":%s}}}' "$(nat "$T/b")" "$srv" > "$T/fakehome/.claude.json"
out=$(run); grep -q 'clone=1' <<< "$out" && ok "clone-in-local-scope-loud" || bad "clone-in-local-scope-loud: $out"
printf '{"projects":{"%s":{"mcpServers":%s}}}' "$(nat "$T/suite")" "$srv" > "$T/fakehome/.claude.json"
out=$(run); [[ -z "$out" ]] && ok "local-scope-of-another-project-silent" || bad "local-scope-of-another-project-silent: $out"
printf '{"mcpServers":%s}' "$srv" > "$T/fakehome/.claude.json"
out=$(run); grep -q 'clone=1' <<< "$out" && ok "clone-in-user-scope-loud" || bad "clone-in-user-scope-loud: $out"
rm -f "$T/fakehome/.claude.json"
rm -rf "$T/fakehome/.claude/plugins/marketplaces" "$T/b/.mcp.json" "$T/b/.claude/rules/local-machinery.json"

# --- carrier coverage: one planted item per carrier, each reported, each control red -----
rm -rf "$T/b"; mkdir -p "$T/b/.claude/rules" "$T/b/.claude/hooks" "$T/b/.claude/skills/myskill" \
  "$T/b/.claude/workflows" "$T/b/.claude/output-styles" "$T/b/.claude/agents" "$T/b/.claude/commands" \
  "$T/b/githooks" "$T/b/tools" "$T/plug"
git -C "$T/b" init -q; git -C "$T/b" config core.hooksPath githooks
printf '%s' "$(H "$(C 'node \"$CLAUDE_PROJECT_DIR/.claude/hooks/h.cjs\"')" | sed 's/}$/,"enabledPlugins":{"extra@mkt":true}}/')" > "$T/b/.claude/settings.json"
printf '[{"cmd":".claude/hooks/sc.cjs"}]' > "$T/b/.claude/rules/stop-checks.json"
printf '{"mcpServers":{"srv":{"command":"node","args":["tools/srv.js"]}}}' > "$T/b/.mcp.json"
for f in .claude/hooks/h.cjs .claude/hooks/sc.cjs tools/srv.js tools/s.sh githooks/pre-commit \
         .claude/skills/myskill/SKILL.md .claude/workflows/w.js .claude/output-styles/o.md \
         .claude/agents/a.md .claude/commands/c.md; do printf 'planted\n' > "$T/b/$f"; done
printf '## Planted\nalways do x\n' > "$T/b/.claude/rules/r.md"
printf '[{"id":"planted","pattern":"\\\\bplanted-shortcut\\\\b","was":"x"}]' > "$T/b/.claude/rules/mechanism-rules.json"
printf '<plist><string>%s/tools/s.sh</string></plist>\n' "$(nat "$T/b")" > "$T/fakehome/Library/LaunchAgents/x.plist"
mkdir -p "$T/fakehome/.claude/plugins"
printf '{"plugins":{"extra@mkt":[{"installPath":"%s"}]}}' "$(nat "$T/plug")" > "$T/fakehome/.claude/plugins/installed_plugins.json"
PLANTED="hook=.claude/hooks/h.cjs
stop-check=.claude/hooks/sc.cjs
mcp=mcp:srv
git-hook=githooks/pre-commit
scheduled=launchd:x.plist
plugin=plugin:extra@mkt
skill=.claude/skills/myskill
workflow=.claude/workflows/w.js
output-style=.claude/output-styles/o.md
agent=.claude/agents/a.md
command=.claude/commands/c.md
rule=.claude/rules/r.md#Planted
guard-rule=.claude/rules/mechanism-rules.json#planted
script=tools/s.sh"
has() { awk -v c="$2" -v i="$3" '$2==c && $3==i {f=1} END {exit !f}' <<< "$1"; }
listing=$(run --list)
n=0
for c in $(LM --carriers); do
  id=$(printf '%s\n' "$PLANTED" | awk -F= -v c="$c" '$1==c {print substr($0, length(c)+2)}')
  if [[ -z "$id" ]]; then bad "coverage: carrier '$c' has no planted case in this fixture"; continue; fi
  n=$((n + 1))
  has "$listing" "$c" "$id" && ok "coverage-$c-reported" || bad "coverage-$c-reported: $(printf '%s\n' "$listing" | tail -20)"
  grep -v "^    \"$c\": " "$HERE/local-machinery.py" > "$T/neg.py"
  if [[ $(wc -l < "$T/neg.py") -ge $(wc -l < "$HERE/local-machinery.py") ]]; then
    bad "negative-control-$c: carrier line not found in the scanner"; continue
  fi
  neg=$(PYTHONPATH="$(nat "$HERE")" "$PY" "$T/neg.py" --home "$T/fakehome" --repo "$T/b" --today 2026-10-08 --list)
  # an empty listing is a copy that did not run, not a missing line (it ended in an import error for all 14, unseen)
  [[ -n "$neg" ]] || { bad "negative-control-$c: the copy printed nothing, so it did not run"; continue; }
  has "$neg" "$c" "$id" && bad "negative-control-$c: still reported without its carrier" || ok "negative-control-$c-red"
done
# 2026-11-02 (audit-audit): a measurement script beside its report under docs/research is evidence, not machinery.
mkdir -p "$T/b/docs/research/run-x/scripts"; printf 'planted\n' > "$T/b/docs/research/run-x/scripts/measure.py"
case "$(run --list)" in *"docs/research/run-x/scripts/measure.py"*) bad "a research measurement script was listed as machinery";;
  *) ok "research-scripts-are-no-machinery";; esac
rm -rf "$T/b/docs"
# 2026-12-26: a folder the brain's .gitignore names is working material; one that is only untracked is still read.
[ -d "$T/b/.git" ] || git -C "$T/b" init -q
cp "$T/b/.gitignore" "$T/gitignore.was" 2>/dev/null || : > "$T/gitignore.was"
printf '/renders/\n' >> "$T/b/.gitignore"; mkdir -p "$T/b/renders/day 1" "$T/b/newtools"
printf 'planted\n' > "$T/b/renders/day 1/shot.py"; printf 'planted\n' > "$T/b/newtools/tool.py"
got="$(run --list)"
case "$got" in *"renders/day 1/shot.py"*) bad "a script in an ignored folder was listed as machinery";; *) ok "ignored-folder-is-no-machinery";; esac
case "$got" in *"newtools/tool.py"*) ok "untracked-folder-is-still-read";; *) bad "an untracked script is no longer listed";; esac
rm -rf "$T/b/renders" "$T/b/newtools"; mv "$T/gitignore.was" "$T/b/.gitignore"
carriers=$(LM --carriers)
for c in $(printf '%s\n' "$PLANTED" | cut -d= -f1); do   # the other direction: no planted case orphaned
  grep -qx -- "$c" <<< "$carriers" || bad "coverage: planted carrier '$c' is not in the scanner"
done
summary=$(run | tail -1)
grep -q "^local machinery summary: items=$n .*undeclared=$n" <<< "$summary" && ok "coverage-summary-counts-all-$n" || bad "coverage-summary-counts-all-$n: $summary"
rm -f "$T/fakehome/Library/LaunchAgents/x.plist"

# --- directories Claude Code keeps under ~/.claude/skills ------------------------------------
# Measured 2026-10-10 (Windows instance): `.trash` and the account's synced vendor skills were
# the only items no declaration could carry. But a user's OWN upload also lands in `synced`
# (Mac, 2026-09-30: six with creatorType user) - that one is a local carrier and stays visible.
# Vendor is read from the bucket manifest: `creatorType: anthropic` or `source: anthropic*`.
S="$T/fakehome/.claude/skills"
mkdir -p "$S/.trash/1/t" "$S/mine" "$S/synced/b/vend-src" "$S/synced/b/vend-ct" "$S/synced/b/own" "$S/synced/b/bare" "$S/synced/c/x"
for f in .trash/1/t mine synced/b/vend-src synced/b/vend-ct synced/b/own synced/b/bare synced/c/x; do printf 'x\n' > "$S/$f/SKILL.md"; done
printf '{"skills":[{"skillId":"vend-src","source":"anthropic-example"},{"skillId":"vend-ct","creatorType":"anthropic"},{"skillId":"own","creatorType":"user","source":"anthropic"},{"skillId":"bare"}]}' > "$S/synced/b/manifest.json"
printf 'not json' > "$S/synced/c/manifest.json"
listing=$(run --list)
grep -q '~/.claude/skills/mine' <<< "$listing" && ok "user-skill-in-home-reported" || bad "user-skill-in-home-reported: $listing"
grep -q '\.trash' <<< "$listing" && bad "trash-skipped: $listing" || ok "trash-skipped"
grep -qE 'synced/b/vend-(src|ct)' <<< "$listing" && bad "synced-vendor-skipped: $listing" || ok "synced-vendor-skipped"
grep -q 'synced/b/own' <<< "$listing" && ok "synced-user-upload-reported" || bad "synced-user-upload-reported: $listing"
grep -q 'synced/b/bare' <<< "$listing" && ok "synced-entry-without-field-reported" || bad "synced-entry-without-field-reported: $listing"
grep -q 'synced/c/x' <<< "$listing" && ok "synced-unreadable-manifest-reported" || bad "synced-unreadable-manifest-reported: $listing"
rm -rf "$S"

# --- rule sections still identical to the core template ---------------------------------------
# Measured 2026-10-16 (macOS instance): a freshly bootstrapped brain reported 18 template
# sections as "presumably general", and the template's commented example entry as a section.
rm -rf "$T/b"; mkdir -p "$T/b/.claude/rules"
cp "$HERE/../templates/rules-instance/working-rules-instance.md" "$T/b/.claude/rules/working-rules-instance.md"
printf '## Mine\nalways do y\n<!--\n### Example — <title>\n- ...\n-->\n' > "$T/b/.claude/rules/r.md"
listing=$(run --list)
grep -qE '^core +rule +\.claude/rules/working-rules-instance\.md#Language \(template\)' <<< "$listing" \
  && ok "template-section-is-core" || bad "template-section-is-core: $listing"
grep -qE '^[a-z]+ +rule +\.claude/rules/working-rules-instance\.md#Language$' <<< "$listing" \
  && bad "template-section-not-an-item: $listing" || ok "template-section-not-an-item"
grep -q 'r.md#Example' <<< "$listing" && bad "commented-heading-no-section: $listing" || ok "commented-heading-no-section"
grep -qE ' rule +\.claude/rules/r\.md#Mine$' <<< "$listing" && ok "own-section-still-reported" || bad "own-section-still-reported: $listing"
# NEGATIVE: the same template section with one line of the instance's own is reported again.
printf 'answer in German\n' >> "$T/b/.claude/rules/working-rules-instance.md"
listing=$(run --list)
grep -qE ' rule +\.claude/rules/working-rules-instance\.md#Tool Paths$' <<< "$listing" \
  && ok "changed-template-section-reported" || bad "changed-template-section-reported: $listing"
# NEGATIVE: the same text in a file that is no template copy stays an item.
cp "$HERE/../templates/rules-instance/working-rules-instance.md" "$T/b/.claude/rules/other.md"
listing=$(run --list)
grep -qE ' rule +\.claude/rules/other\.md#Language$' <<< "$listing" \
  && ok "template-text-elsewhere-reported" || bad "template-text-elsewhere-reported: $listing"
rm -rf "$T/b"

# --- guard rules: a rule the template (or the core) carries is core, an own rule is an item ----
# Measured 2026-10-28: a general guard rule lived in one brain only; the inventory never read
# guard data. The template's example rule stands in for "the core carries it".
mkdir -p "$T/b/.claude/rules"
"$PY" -c 'import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8"))
json.dump([t[0], {"id": "mine", "pattern": "my-shortcut", "was": "x"}], open(sys.argv[2], "w", encoding="utf-8"))' \
  "$HERE/../templates/rules-instance/mechanism-rules.json" "$T/b/.claude/rules/mechanism-rules.json"
listing=$(run --list)
grep -qE '^core +guard-rule +\.claude/rules/mechanism-rules\.json#0 \(core\)' <<< "$listing" \
  && ok "template-guard-rule-is-core" || bad "template-guard-rule-is-core: $listing"
grep -qE '^[a-z]+ +guard-rule +\.claude/rules/mechanism-rules\.json#mine$' <<< "$listing" \
  && ok "own-guard-rule-reported" || bad "own-guard-rule-reported: $listing"
rm -rf "$T/b"

# --- review: a declared deviation is judged again, routinely (operator 2026-10-29) -----------------
mkdir -p "$T/b/.claude/rules"
decl '{"instance":{"a/":{"why":"w","evidence":"x"},"b/":{"reviewed":"2026-01-01","why":"w","evidence":"x"},"c/":{"reviewed":"2026-10-01","why":"w","evidence":"x"},"d/":{"why":"w","evidence":"x"},"e/":{"why":"w","evidence":"x"}},"external":{"f/":{"source":"s"}}}'
out=$(run)
grep -q 'local machinery: 5 declared deviation(s) due for review (oldest 3 shown)' <<< "$out" && ! grep -q 'c/ (instance' <<< "$out" \
  && grep -q 'review=5' <<< "$out" && ok "review-batch-of-the-oldest" || bad "review-batch-of-the-oldest: $out"
TODAY=2026-10-08 out=$(run --review-all)
grep -q 'local machinery review: 5 declared deviation(s) due, all listed' <<< "$out" && [ "$(grep -c '^  review: ' <<< "$out")" = 5 ] \
  && ! grep -q 'c/ (instance' <<< "$out" && ok "review-all-lists-every-due-one-and-no-other" || bad "review-all-lists-every-due-one-and-no-other: $out"
decl '{"instance":{"c/":{"reviewed":"2026-10-01","why":"w","evidence":"x"}}}'
out=$(run); ! grep -q 'due for review' <<< "$out" && ok "review-fresh-silent" || bad "review-fresh-silent: $out"
# --- per-deviation cadence (2026-11-18, drift scan agreed between the instances) --------------------
# a hook path is capped at 30 days, its own shorter cadence counts, a docs path may go to 180; an alpha `until` far ahead is named
decl '{"instance":{"scripts/hooks/g.cjs":{"reviewed":"2026-09-01","why":"w","evidence":"x"},"scripts/x.py":{"reviewed":"2026-09-20","review_every_days":14,"why":"w","evidence":"x"},"docs/n.md":{"reviewed":"2026-06-01","review_every_days":180,"why":"w","evidence":"x"}}}'
out=$(run); grep -q 'scripts/hooks/g.cjs (instance, reviewed 2026-09-01, cadence 30 days)' <<< "$out" && grep -q 'scripts/x.py (instance, reviewed 2026-09-20, cadence 14 days)' <<< "$out" \
  && ! grep -q 'docs/n.md (instance' <<< "$out" && ok "review-cadence-per-deviation" || bad "review-cadence-per-deviation: $out"
decl '{"alpha":{"scripts/hooks/y.cjs":{"until":"2027-06-01","why":"alpha","kind":"test"}}}'
out=$(run); grep -q 'scripts/hooks/y.cjs (alpha, until more than 90 days ahead)' <<< "$out" && ok "review-alpha-until-far-ahead" || bad "review-alpha-until-far-ahead: $out"
rm -rf "$T/b"

# --- an alpha the running core caught up with (operator 2026-10-31: unwired with the update) -------
# `replaces`: the core file equals the copy with its core-relative requires read back.
mk "$X_HOOK" '' '' >/dev/null
mkdir -p "$T/b/scripts/hooks"
printf "const t = require('../../core/helpers/a.cjs');\n// gate v2\n" > "$T/b/scripts/hooks/x.cjs"
printf "const t = require('./a.cjs');\n// gate v1\n" > "$T/b/core/helpers/x.cjs"
decl '{"alpha":{"scripts/hooks/x.cjs":{"until":"2026-12-01","why":"alpha copy of core x","replaces":"helpers/x.cjs"}}}'
out=$(run); ! grep -q 'caught up' <<< "$out" && ok "alpha-ahead-of-core-silent" || bad "alpha-ahead-of-core-silent: $out"
printf "const t = require('./a.cjs');\n// gate v2\n" > "$T/b/core/helpers/x.cjs"
out=$(run); grep -q '^!! local machinery: 1 alpha(s) the running core has caught up with' <<< "$out" && grep -q 'core/helpers/x.cjs is the same' <<< "$out" \
  && ok "alpha-caught-up-by-file-loud" || bad "alpha-caught-up-by-file-loud: $out"
# `core_commit`: caught up once the commit is an ancestor of the core checkout's HEAD.
printf "const t = require('./a.cjs');\n// gate v1\n" > "$T/b/core/helpers/x.cjs"
git -C "$T/b/core" init -q 2>/dev/null; git -C "$T/b/core" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
SHA=$(git -C "$T/b/core" rev-parse HEAD)
decl "{\"alpha\":{\"scripts/hooks/x.cjs\":{\"until\":\"2026-12-01\",\"why\":\"alpha\",\"core_commit\":\"$SHA\"}}}"
out=$(run); grep -q "core carries ${SHA:0:7}" <<< "$out" && ok "alpha-caught-up-by-commit-loud" || bad "alpha-caught-up-by-commit-loud: $out"
decl '{"alpha":{"scripts/hooks/x.cjs":{"until":"2026-12-01","why":"alpha","core_commit":"0123456789abcdef0123456789abcdef01234567"}}}'
out=$(run); ! grep -q 'caught up' <<< "$out" && ok "alpha-commit-not-in-core-silent" || bad "alpha-commit-not-in-core-silent: $out"
rm -rf "$T/b"

# A `#` key names ONE rule, never a prefix (measured 2026-10-30 on the macOS instance: the declaration of
# mechanism-rules.json#merge covered #mergelint, a rule nobody had declared).
mk '{}' '' '' >/dev/null
printf '[{"id":"merge","pattern":"\\\\bmerge-x\\\\b","was":"x"},{"id":"mergelint","pattern":"\\\\bmergelint-x\\\\b","was":"y"}]' > "$T/b/.claude/rules/mechanism-rules.json"
decl '{"instance":{".claude/rules/mechanism-rules.json#merge":{"reviewed":"2026-10-01","why":"our merge matrix","evidence":"merge-x"}}}'
out=$(run); grep -q '^local machinery summary: items=2 .*badevidence=0 .*undeclared=1' <<< "$out" && grep -q 'without a declaration.*#mergelint' <<< "$out" \
  && ok "hash-key-declares-one-rule-not-a-prefix" || bad "hash-key-declares-one-rule-not-a-prefix: $out"
# A prefix cut at a word boundary still covers on purpose (Windows instance 2026-11-02: `#2026-` for every dated
# section): `#merge-` covers `#merge-x` and `#merge-y`.
printf '[{"id":"merge-x","pattern":"\\\\bmx\\\\b","was":"x"},{"id":"merge-y","pattern":"\\\\bmy\\\\b","was":"y"}]' > "$T/b/.claude/rules/mechanism-rules.json"
decl '{"instance":{".claude/rules/mechanism-rules.json#merge-":{"reviewed":"2026-10-01","why":"our merge rules","evidence":"was"}}}'
out=$(run); [[ -z "$out" ]] \
  && ok "hash-key-prefix-at-word-boundary-covers" || bad "hash-key-prefix-at-word-boundary-covers: $out"
rm -rf "$T/b"

# --- review at every core update (operator rule 2026-11-18): a review older than the last core update is due ------------
HERE="$(cd "$(dirname "$0")" && pwd)"
out="$("$PY" -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("lm", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
d={"instance":{"a":{"why":"x","reviewed":"2026-11-15"},"b":{"why":"x","reviewed":"2026-11-18"}}}
print(m.review_due(d,"2026-11-18")[0], m.review_due(d,"2026-11-18",since_core="2026-11-17")[0])' "$HERE/local-machinery.py" 2>&1)"
[[ "$out" == "0 1" ]] && ok "review-due-after-core-update" || bad "review-due-after-core-update: $out"

# --- a declaration naming a rule id its rule file no longer carries (2026-12-08: #core_tag_pin_review dead since 11-29) ---
mkdir -p "$T/dr/.claude/rules"
printf '[{"id":"tag","pattern":"x"},{"id":"merge","pattern":"y"},{"id":"mergelint","pattern":"z"}]\n' > "$T/dr/.claude/rules/mechanism-rules.json"
out="$("$PY" -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("lm", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
F=".claude/rules/mechanism-rules.json"
d={"instance":{F+"#tag":{"why":"x"},F+"#core_tag_pin_review":{"why":"x"},F+"#merge":{"why":"x"},".claude/rules/gone.json#a":{"why":"x"},"docs/f.md#2026-":{"why":"x"}}}
print(" | ".join(m.dead_rule_ids(d, sys.argv[2])))' "$HERE/local-machinery.py" "$(nat "$T/dr")" 2>&1)"
[[ "$out" == *"#core_tag_pin_review (instance: no rule with id"* ]] && ok "dead-rule-id-named" || bad "dead-rule-id-named: $out"
[[ "$out" != *"#tag ("* && "$out" != *"#merge ("* ]] && ok "live-rule-ids-silent" || bad "live-rule-ids-silent: $out"
[[ "$out" == *"gone.json#a (instance:"*"unreadable or gone"* ]] && ok "rule-file-gone-named" || bad "rule-file-gone-named: $out"
[[ "$out" != *"f.md"* ]] && ok "non-json-anchor-not-read" || bad "non-json-anchor-not-read: $out"
# a mixed rule file (some rules with an id, some without): a rule without an id is named by its list position, the
# form scan_guard_rules() gives it (Windows review of PR 883: six positional declarations #4..#9 of existing rules
# were reported as dead at every session start); a position past the end and a vanished id stay dead
mkdir -p "$T/dm/.claude/rules"
printf '{"rules":[{"id":"tag","pattern":"a"},{"pattern":"b"},{"pattern":"c"},{"id":"merge","pattern":"d"},{"pattern":"e"}]}\n' > "$T/dm/.claude/rules/mechanism-rules.json"
out="$("$PY" -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("lm", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
F=".claude/rules/mechanism-rules.json"
d={"instance":{F+"#1":{"why":"x"},F+"#2":{"why":"x"},F+"#4":{"why":"x"},F+"#tag":{"why":"x"},F+"#9":{"why":"x"},F+"#gone_rule":{"why":"x"}}}
print(" | ".join(m.dead_rule_ids(d, sys.argv[2])))' "$HERE/local-machinery.py" "$(nat "$T/dm")" 2>&1)"
[[ "$out" != *"#1 ("* && "$out" != *"#2 ("* && "$out" != *"#4 ("* && "$out" != *"#tag ("* ]] && ok "positional-ids-of-live-rules-silent" || bad "positional-ids-of-live-rules-silent: $out"
[[ "$out" == *"#9 (instance: no rule with id"* && "$out" == *"#gone_rule (instance: no rule with id"* ]] && ok "dead-ids-in-mixed-file-named" || bad "dead-ids-in-mixed-file-named: $out"
# the inventory and the dead-id reader name a rule the same way (one source: rule_key)
out="$("$PY" -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("lm", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(",".join(m.rule_key(r,i) for i,r in enumerate([{"id":"a"},{"pattern":"x"},{"id":""}])))' "$HERE/local-machinery.py" 2>&1)"
[[ "$out" == "a,1,2" ]] && ok "rule-key-one-source" || bad "rule-key-one-source: $out"

# an alpha on a DATA file (no wired item behind the key) has its date read too
# a date in the instance or external section counts too (2026-12-22: one a week past its date was named by nobody)
for sec in instance external; do
  out=$(mk "$CORE_HOOK" '' "{\"$sec\":{\".claude/rules/some-rules.json#row\":{\"why\":\"w\",\"source\":\"s\",\"until\":\"2026-10-01\"}}}")
  grep -q "past their date.*some-rules.json#row ($sec, until 2026-10-01)" <<< "$out" && ok "$sec-date-expired-loud" || bad "$sec-date-expired-loud: $out"
  out=$(mk "$CORE_HOOK" '' "{\"$sec\":{\".claude/rules/some-rules.json#row\":{\"why\":\"w\",\"source\":\"s\",\"until\":\"2026-12-20\"},\".claude/rules/some-rules.json#undated\":{\"why\":\"w\",\"source\":\"s\"}}}")
  grep -q 'past their date' <<< "$out" && bad "$sec-date-ahead-or-none-silent: $out" || ok "$sec-date-ahead-or-none-silent"
  # a JSON number sorts above every date as text, and was never past (Windows review of #1221)
  out=$(mk "$CORE_HOOK" '' "{\"$sec\":{\".claude/rules/some-rules.json#row\":{\"why\":\"w\",\"source\":\"s\",\"until\":20261001}}}")
  grep -q "past their date.*some-rules.json#row ($sec, no readable date: '20261001'" <<< "$out" && ! grep -q 'still wired' <<< "$out" && ok "$sec-date-no-iso-loud" || bad "$sec-date-no-iso-loud: $out"
done
out=$(mk "$CORE_HOOK" '' '{"alpha":{".claude/rules/some-rules.json":{"kind":"test","record":"o/r#1","until":"2026-10-01","why":"trial"}}}')
grep -q 'past their date.*some-rules.json' <<< "$out" && ok "data-file-alpha-expired-loud" || bad "data-file-alpha-expired-loud: $out"
out=$(mk "$CORE_HOOK" '' '{"alpha":{".claude/rules/some-rules.json":{"kind":"test","record":"o/r#1","until":"2026-10-20","why":"trial"}}}')
grep -q 'past their date' <<< "$out" && bad "data-file-alpha-in-date-silent: $out" || ok "data-file-alpha-in-date-silent"

# the tokenized-once near_duplicate (AA-28) answers as the plain scan over the core names did - same hit, same order, fixtures skipped
out="$("$PY" -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("lm", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
core={"wait-mcp-reconnect":"a","wait-mcp-reconnect.sh":"a","test-wait-mcp":"b","wait-mcp-test":"c","rig-check":"e","brain-check":"f"}
def ref(name):
    mine=m.stem_tokens(name)
    if len(mine)<2: return None
    for cn,cp in sorted(core.items()):
        if cn.startswith(("test-","test_")) or "-test" in cn or "." in cn: continue
        if m.shared_run(mine,m.stem_tokens(cn))>=2: return cp
for n in ["wait-mcp-restart.sh","rig-check.sh","check.sh","wait-mcp-test.sh","brain-check-all.sh","zzz-yyy.sh"]:
    a,b=m.near_duplicate(n,core),ref(n)
    if a!=b: print("DIFF",n,a,b); break
else: print("same")' "$HERE/local-machinery.py" 2>&1)"
[[ "$out" == "same" ]] && ok "near-duplicate-same-as-plain-scan" || bad "near-duplicate-same-as-plain-scan: $out"

(( fail )) && { echo "test-local-machinery: FAILED"; exit 1; }
echo "test-local-machinery: all checks passed"
