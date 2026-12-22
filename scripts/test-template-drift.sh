#!/usr/bin/env bash
# Fixture for scripts/template-drift.py — both directions.
# The must-report case is the incident (2026-10-26, Windows instance): a brain whose settings
# lack template allow rules (gh pr ready among them) heard nothing at session start.
# Usage: bash scripts/test-template-drift.sh (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PY=python3
"$PY" -c 'import sys' >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
# The org comes from eco_owner.py, so gh is a stand-in for every case: it answers $GH_STUB (empty =
# offline), never the real login (the real one made the cases depend on who runs them). The stand-in
# replaces subprocess.run inside the same Python process, as test-eco-owner.sh does: a stub script
# named `gh` on PATH is never found by Windows' CreateProcess (OS-14) — measured on a Windows
# machine with gh logged in, 2026-11-02 (#297 review): the stub was skipped and the real login came back.
export DRIFT_SCRIPT="$(native "$HERE/template-drift.py")" GH_STUB=""
cat > "$T/drift.py" <<'PY'
import os, runpy, subprocess, sys
class R:
    def __init__(self, out): self.returncode, self.stdout, self.stderr = (0 if out else 1), out, ""
def run(a, **k):
    if not a or a[0] != "gh":
        raise AssertionError("unexpected command %r" % (a,))
    return R(os.environ.get("GH_STUB", ""))
subprocess.run = run
sys.argv = [os.environ["DRIFT_SCRIPT"]] + sys.argv[1:]
runpy.run_path(os.environ["DRIFT_SCRIPT"], run_name="__main__")
PY
S="$(native "$T/drift.py")"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }

TPL="$T/template.json"
printf '%s\n' '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}' > "$TPL"
brain() { mkdir -p "$T/$1/.claude"; printf '%s\n' "$2" > "$T/$1/.claude/settings.json"; }
# Every case reads a fake user config dir, never the real ~/.claude (its autoMode block would leak in).
mkdir -p "$T/user-none"
export CLAUDE_CONFIG_DIR="$(native "$T/user-none")"
run() { "$PY" "$S" --repo "$(native "$T/$1")" --template "$(native "$TPL")" --rules-template "$(native "$T/no-rules")" 2>&1; }

# 1 the incident: allow rules missing
brain b1 '{"permissions":{"allow":["Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
out="$(run b1)"
case "$out" in *'!! settings: 2 permission rule(s)'*'gh pr ready'*'gh pr create'*) ok "missing allow rules are named";; *) bad "missing allow rules not named: '$out'";; esac

# 2 complete brain: silent
brain b2 '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)","Bash(extra)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
out="$(run b2)"
[ -z "$out" ] && ok "complete brain (plus own extras) is silent" || bad "complete brain reported: '$out'"

# 3 a declared deviation counts time-limited or recertified (operator rule 2026-11-18); a bare text or an empty reason does not
brain b3 '{"permissions":{"allow":["Bash(git status*)","Bash(gh pr create*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"],"_template_deviations":{"Bash(gh pr ready*)":{"until":"2999-01-01","why":"this brain never drafts"}}}}'
out="$(run b3)"
[ -z "$out" ] && ok "a time-limited declared deviation is silent" || bad "declared deviation reported: '$out'"
brain b3t '{"permissions":{"allow":["Bash(git status*)","Bash(gh pr create*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"],"_template_deviations":{"Bash(gh pr ready*)":"this brain never drafts"}}}'
out="$(run b3t)"
case "$out" in *'do not count'*'gh pr ready'*'no date'*) ok "a bare-text declaration is named as not counting (superseded 2026-11-18: it was silent)";; *) bad "bare text not named: '$out'";; esac
brain b3b '{"permissions":{"allow":["Bash(git status*)","Bash(gh pr create*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"],"_template_deviations":{"Bash(gh pr ready*)":"  "}}}'
out="$(run b3b)"
case "$out" in *'gh pr ready'*) ok "a blank reason is no declaration";; *) bad "blank reason silenced the rule: '$out'";; esac

# Windows review of #599 (2026-11-18): a declaration that does not count AND an undeclared missing rule - one message, both parts
brain b3m '{"permissions":{"allow":["Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"],"_template_deviations":{"Bash(gh pr ready*)":"this brain never drafts"}}}'
out="$(run b3m)"
case "$out" in *'do not count'*'gh pr ready'*'gh pr create'*) ok "a non-counting declaration and an undeclared missing rule are named in one run";; *) bad "one part missing: '$out'";; esac

# 4 a missing deny is named too (a dropped limit)
brain b4 '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"]}}'
out="$(run b4)"
case "$out" in *'deny 1: Bash(git push --force*)'*) ok "missing deny is named";; *) bad "missing deny not named: '$out'";; esac

# 5 broken settings: said so, exit 0
brain b5 '{not json'
out="$(run b5)"; rc=$?
case "$out" in *'not valid JSON'*) [ "$rc" = 0 ] && ok "broken settings named, exit 0" || bad "broken settings exit $rc";; *) bad "broken settings not named: '$out'";; esac

# 6 the real template against an empty brain: reports (the shipped template is read)
brain b6 '{"permissions":{}}'
out="$("$PY" "$S" --repo "$(native "$T/b6")" 2>&1)"
case "$out" in *'permission rule(s) of the core template'*'allow '[1-9]*) ok "the shipped template is read by default";; *) bad "shipped template not read: '$out'";; esac

# 6b a plain top-level setting of the template (viewMode, operator 2026-11-26): named while unset, silent once the
# brain sets it - to the template's value or its own
TPLV="$T/template-view.json"
printf '%s\n' '{"_viewMode":"why","viewMode":"focus","permissions":{"allow":["Bash(git status*)"]}}' > "$TPLV"
runv() { "$PY" "$S" --repo "$(native "$T/$1")" --template "$(native "$TPLV")" --rules-template "$(native "$T/no-rules")" 2>&1; }
brain v1 '{"permissions":{"allow":["Bash(git status*)"]}}'
out="$(runv v1)"
case "$out" in *'note: settings: 1 setting(s)'*'"viewMode": "focus"'*) case "$out" in *_viewMode*|*'!!'*) bad "comment key named or line loud: '$out'";; *) ok "an unset template setting is named, as a note";; esac;; *) bad "unset viewMode not named: '$out'";; esac
# Windows review of #685, round two: the note named only settings.json, while a per-person value in settings.local.json
# also counts as the brain's choice - the note names that way out.
case "$out" in *'settings.local.json'*) ok "the note names settings.local.json for a per-person value";; *) bad "the note does not name settings.local.json: '$out'";; esac
brain v2 '{"viewMode":"default","permissions":{"allow":["Bash(git status*)"]}}'
out="$(runv v2)"
[ -z "$out" ] && ok "a brain that sets its own view is silent" || bad "own value reported: '$out'"
brain v3 '{"permissions":{"allow":["Bash(git status*)"]}}'; printf '%s\n' '{"viewMode":"default"}' > "$T/v3/.claude/settings.local.json"
out="$(runv v3)"
[ -z "$out" ] && ok "a person's own view in settings.local.json is silent" || bad "local value reported: '$out'"
# 2026-12-22: a value the person set in their own ~/.claude/settings.json counts too - the project file would override it
mkdir -p "$T/user-view"; TPLE="$T/template-env.json"
printf '%s\n' '{"viewMode":"focus","env":{"LIMIT_MS":"30000"},"permissions":{"allow":["Bash(git status*)"]}}' > "$TPLE"
rune() { env -u LIMIT_MS ${1+"$1"} CLAUDE_CONFIG_DIR="$(native "$T/user-view")" "$PY" "$S" --repo "$(native "$T/v1")" --template "$(native "$TPLE")" --rules-template "$(native "$T/no-rules")" --org none 2>&1 | grep 'note: settings'; }
printf '%s\n' '{"viewMode":"default","env":{"LIMIT_MS":"60000"}}' > "$T/user-view/settings.json"
out="$(rune)"; [ -z "$out" ] && ok "a setting and an env variable in the user settings are silent" || bad "user value reported: '$out'"
printf '%s\n' '{"env":{"OTHER":"1"}}' > "$T/user-view/settings.json"
out="$(rune)"; case "$out" in *'2 setting(s)'*'viewMode'*'LIMIT_MS'*) ok "control: neither set anywhere, both are still named";; *) bad "unset values not named: '$out'";; esac
# review of #1200: a variable the person exports in the shell reaches the program the same way
out="$(rune LIMIT_MS=60000)"; case "$out" in *LIMIT_MS*) bad "a variable of the environment is named: '$out'";; *viewMode*) ok "a variable set in the process environment is silent, the unset setting is still named";; *) bad "environment case: '$out'";; esac
out="$("$PY" "$S" --repo "$(native "$T/v1")" 2>&1)"
case "$out" in *'"viewMode": "focus"'*) ok "the shipped template carries viewMode focus";; *) bad "shipped template lacks viewMode: '$out'";; esac
case "$out" in *'"autoCompactWindow": 600000'*) ok "a brain on the harness default for the context window is named";; *) bad "unset autoCompactWindow not named: '$out'";; esac

# 6c a variable of the template's env block: named while unset, silent with the brain's own value in either file
printf '%s\n' '{"env":{"X_MS":"30000"},"permissions":{"allow":["Bash(git status*)"]}}' > "$TPLV"
out="$(runv v1)"
case "$out" in *'note: settings: 1 setting(s)'*'env "X_MS": "30000"'*) ok "an unset env variable of the template is named, as a note";; *) bad "unset env variable not named: '$out'";; esac
brain e2 '{"env":{"X_MS":"60000"},"permissions":{"allow":["Bash(git status*)"]}}'
out="$(runv e2)"
[ -z "$out" ] && ok "a brain with its own env value is silent" || bad "own env value reported: '$out'"
brain e3 '{"permissions":{"allow":["Bash(git status*)"]}}'; printf '%s\n' '{"env":{"X_MS":"0"}}' > "$T/e3/.claude/settings.local.json"
out="$(runv e3)"
[ -z "$out" ] && ok "an env value in settings.local.json is silent" || bad "local env value reported: '$out'"
# env -u: a shell of a brain that took the template over exports the variable, and a set one is silent
out="$(env -u CLAUDE_CODE_AUTO_BACKGROUND_TIMEOUT_MS "$PY" "$S" --repo "$(native "$T/v1")" 2>&1)"
case "$out" in *'CLAUDE_CODE_AUTO_BACKGROUND_TIMEOUT_MS'*) ok "the shipped template moves long commands to the background";; *) bad "shipped template lacks the background time: '$out'";; esac

# 7-11 the user half: autoMode lives only in ~/.claude/settings.json (classifier docs, 2026-10-26)
UT="$T/user-template.json"
printf '%s\n' '{"autoMode":{"environment":["$defaults","Source control: github.com/<org>"],"allow":["$defaults","Own PRs in github.com/<org> may be marked ready"]}}' > "$UT"
brain b7 '{"extraKnownMarketplaces":{"m":{"source":{"source":"github","repo":"acme/claude-marketplace"}}},"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
mkdir -p "$T/b7/config"; printf '%s\n' '{"owner":"acme"}' > "$T/b7/config/ecosystem.json"
U="$T/user7"; mkdir -p "$U"; printf '%s\n' '{"theme":"dark"}' > "$U/settings.json"
urun() { CLAUDE_CONFIG_DIR="$(native "$U")" "$PY" "$S" --repo "$(native "$T/b7")" --template "$(native "$TPL")" --rules-template "$(native "$T/no-rules")" --user-template "$(native "$UT")" "$@" 2>&1; }
out="$(urun)"
case "$out" in *'(4 missing)'*'--apply-user'*) ok "missing autoMode entries are named, with the command";; *) bad "missing autoMode not named: '$out'";; esac
# The printed command names the interpreter the caller resolved (PYTHON — the session start passes
# its own), else the running one; never a fixed python3 (fresh-brain trial 2026-10-31 on Windows,
# where python3 was the Store stub and the session start had resolved python).
out="$(PYTHON=pyfix urun)"
case "$out" in *'! pyfix core/scripts/template-drift.py --apply-user'*) ok "the command names the interpreter the caller resolved";; *) bad "PYTHON not used: '$out'";; esac
own=$("$PY" -c 'import os,sys; e=os.path.basename(sys.executable); print(e[:-4] if e.lower().endswith(".exe") else e)' | tr -d '\r')
out="$(unset PYTHON; urun)"
case "$out" in *"! $own core/scripts/template-drift.py --apply-user"*) ok "without PYTHON it names the running interpreter ($own)";; *) bad "running interpreter not named ($own): '$out'";; esac
out="$(urun --apply-user)"
case "$out" in *'4 autoMode entr(y/ies) written'*'(org acme)'*) ok "--apply-user writes, org from the marketplace repo";; *) bad "--apply-user did not write: '$out'";; esac
grep -q 'github.com/acme' "$U/settings.json" && grep -q '"theme": "dark"' "$U/settings.json" \
  && ok "the org is filled in and the person's own keys stay" || bad "user settings wrong: $(cat "$U/settings.json")"
ls "$U"/settings.2*.json >/dev/null 2>&1 && ok "a dated copy of the previous file is kept" || bad "no dated copy"
out="$(urun)"
[ -z "$out" ] && ok "after --apply-user the report is silent" || bad "still reported: '$out'"
out="$(urun --apply-user)"
case "$out" in *'nothing written'*) ok "a second --apply-user writes nothing";; *) bad "second apply: '$out'";; esac
out="$(CLAUDE_CONFIG_DIR="$(native "$U")" "$PY" "$S" --repo "$(native "$T/b2")" --template "$(native "$TPL")" --rules-template "$(native "$T/no-rules")" --user-template "$(native "$UT")" 2>&1)"
[ -z "$out" ] && ok "no marketplace repo, no org: the user half stays silent (control)" || bad "no-org case reported: '$out'"

# The outsider trial on Windows, 2026-11-02: a stranger whose only marketplace is the public core one
# (owner "maint", readable by anyone) got "maint" written into ~/.claude as the organisation's own repos.
brain s1 '{"extraKnownMarketplaces":{"agent-brain":{"source":{"source":"github","repo":"maint/agent-brain"}}}}'
US="$T/user-s1"; mkdir -p "$US"; printf '%s\n' '{}' > "$US/settings.json"
srun() { CLAUDE_CONFIG_DIR="$(native "$US")" "$PY" "$S" --repo "$(native "$T/s1")" --template "$(native "$TPL")" --rules-template "$(native "$T/no-rules")" --user-template "$(native "$UT")" "$@" 2>&1; }
out="$(GH_STUB='{"data":{"viewer":{"login":"stranger"},"repository":{"isPrivate":false,"viewerPermission":"READ"}}}' srun --apply-user)"
case "$out" in *'(org stranger)'*) ! grep -q 'github.com/maint' "$US/settings.json" && ok "a public marketplace someone else owns is not the org; the login is" || bad "maint written: $(cat "$US/settings.json")";; *) bad "stranger apply: '$out'";; esac
printf '%s\n' '{}' > "$US/settings.json"; rm -rf "$T/s1/.claude-state"
out="$(GH_STUB='' srun --apply-user)"
case "$out" in *'no owner known'*'nothing written'*) ! grep -q 'github.com/' "$US/settings.json" && ok "no owner known (gh offline): nothing is written, no org guessed" || bad "offline wrote an org: $(cat "$US/settings.json")";; *) bad "offline apply: '$out'";; esac

# 12-14 a narrowed entry: its wider old form is RETIRED and must go, not stay next to it (2026-10-26)
UR="$T/user-template-retired.json"
printf '%s\n' '{"autoMode":{"allow":["$defaults","Own PRs in github.com/<org> by members may be counter-checked"]},"_retired":{"allow":["Every PR in github.com/<org> may be counter-checked"]}}' > "$UR"
U2="$T/user12"; mkdir -p "$U2"
printf '%s\n' '{"autoMode":{"allow":["$defaults","Every PR in github.com/acme may be counter-checked","my own entry"]}}' > "$U2/settings.json"
rrun() { CLAUDE_CONFIG_DIR="$(native "$U2")" "$PY" "$S" --repo "$(native "$T/b7")" --template "$(native "$TPL")" --rules-template "$(native "$T/no-rules")" --user-template "$(native "$UR")" "$@" 2>&1; }
out="$(rrun)"
case "$out" in *'1 retired but still present'*) ok "a retired entry still present is named";; *) bad "retired entry not named: '$out'";; esac
out="$(rrun --apply-user)"
! grep -q 'Every PR in github.com/acme' "$U2/settings.json" && grep -q 'by members' "$U2/settings.json" && grep -q 'my own entry' "$U2/settings.json" \
  && ok "--apply-user removes the retired entry, adds the narrow one, keeps the person's own" || bad "retire wrong: $(cat "$U2/settings.json")"
out="$(rrun)"
[ -z "$out" ] && ok "after retiring the report is silent" || bad "still reported after retire: '$out'"

# Template DATA files a core helper reads (macOS finding on #142: autonomous-patterns.json never reached an older brain).
RT="$T/rules-tpl"; HL="$T/helpers"; mkdir -p "$RT" "$HL"
printf '%s\n' '{"on_patterns":[]}' > "$RT/autonomous-patterns.json"
printf '%s\n' '{}' > "$RT/nobody-reads.json"
printf '%s\n' "const p = path.join(cwd, '.claude', 'rules', 'autonomous-patterns.json');" > "$HL/autonomous-mode.cjs"
brain d1 '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
drun() { "$PY" "$S" --repo "$(native "$T/d1")" --template "$(native "$TPL")" --rules-template "$(native "$RT")" --helpers "$(native "$HL")" 2>&1; }
out="$(drun)"
case "$out" in *"autonomous-patterns.json"*) case "$out" in *nobody-reads*) bad "a file no helper reads is named";; *) ok "a helper-read data file the brain lacks is named";; esac;; *) bad "missing data file not named: '$out'";; esac
mkdir -p "$T/d1/.claude/rules"; cp "$RT/autonomous-patterns.json" "$T/d1/.claude/rules/"
out="$(drun)"
[ -z "$out" ] && ok "with the data file in place the report is silent" || bad "still reported: '$out'"

# --copy-data (bootstrap-brain.sh; fresh-brain trial 2026-10-31: bootstrap's own hand list carried
# 8 of the 16 files, the first start was red): copies exactly what the report names, never over a file.
printf '%s\n' '{"rules":[]}' > "$RT/skill-gate.json"
printf '%s\n' "const g = path.join(cwd, '.claude', 'rules', 'skill-gate.json');" > "$HL/skill-gate.cjs"
brain d2 '{"permissions":{}}'; mkdir -p "$T/d2/.claude/rules"
printf '%s\n' '{"on_patterns":["mine"]}' > "$T/d2/.claude/rules/autonomous-patterns.json"
crun() { "$PY" "$S" --repo "$(native "$T/d2")" --rules-template "$(native "$RT")" --helpers "$(native "$HL")" "$@" 2>&1; }
out="$(crun --copy-data)"
case "$out" in *"1 data file(s) copied"*"skill-gate.json"*) ok "--copy-data copies the helper-read file the brain lacks";; *) bad "--copy-data: '$out'";; esac
[ -f "$T/d2/.claude/rules/skill-gate.json" ] && [ ! -e "$T/d2/.claude/rules/nobody-reads.json" ] \
  && ok "--copy-data leaves out a file no helper reads" || bad "--copy-data copied the wrong set: $(ls "$T/d2/.claude/rules")"
grep -q '"mine"' "$T/d2/.claude/rules/autonomous-patterns.json" && ok "--copy-data never overwrites an existing file" \
  || bad "--copy-data overwrote: $(cat "$T/d2/.claude/rules/autonomous-patterns.json")"
out="$(crun)"
case "$out" in *"data file(s) of core/templates"*) bad "after --copy-data the report still names data files: '$out'";; *) ok "after --copy-data the data report is silent";; esac

# Stop checks of the template the brain's stop-checks.json lacks (Windows instance 2026-11-05: MODE-LOG
# was missing and nothing said so). Required ones run from the template anyway; "disabled" with a reason is
# a choice. Both directions.
SC="$T/sc-tpl"; mkdir -p "$SC"
printf '%s\n' '{"checks":[{"marker":"REQ-GATE","required":true},{"marker":"OPT-ONE"},{"marker":"OPT-TWO"}]}' > "$SC/stop-checks.json"
sbrain() { brain "$1" '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
           mkdir -p "$T/$1/.claude/rules"; printf '%s\n' "$2" > "$T/$1/.claude/rules/stop-checks.json"; }
scrun() { "$PY" "$S" --repo "$(native "$T/$1")" --template "$(native "$TPL")" --rules-template "$(native "$SC")" --helpers "$(native "$T/no-helpers")" 2>&1; }
sbrain c1 '{"checks":[{"marker":"OPT-ONE"}]}'
out="$(scrun c1)"
case "$out" in *'note: stop checks: 1 check(s)'*'OPT-TWO'*) case "$out" in *REQ-GATE*) bad "a required check was named: '$out'";; *) ok "a missing optional stop check is named, a required one is not";; esac;; *) bad "missing stop check not named: '$out'";; esac
case "$out" in *'!!'*) bad "the stop-check line is loud: '$out'";; *) ok "the stop-check line is a note, not a !!";; esac
sbrain c2 '{"checks":[{"marker":"OPT-ONE"}],"disabled":{"OPT-TWO":"switched off on purpose"}}'
out="$(scrun c2)"
[ -z "$out" ] && ok "a check switched off with a reason is silent" || bad "disabled check reported: '$out'"
sbrain c3 '{"checks":[{"marker":"OPT-ONE"}],"disabled":{"OPT-TWO":"  "}}'
out="$(scrun c3)"
case "$out" in *OPT-TWO*) ok "a blank reason does not switch a check off";; *) bad "blank reason silenced the check: '$out'";; esac
brain c4 '{"permissions":{"allow":["Bash(gh pr ready*)","Bash(gh pr create*)","Bash(git status*)"],"ask":["Edit(.claude/settings.json)"],"deny":["Bash(git push --force*)"]}}'
out="$(scrun c4)"
[ -z "$out" ] && ok "a brain without its own stop-checks.json is silent (the dispatcher runs the template)" || bad "no-file brain reported: '$out'"

[ "$fail" = 0 ] && echo "template-drift: all cases pass" || { echo "template-drift: FAILURES"; exit 1; }
