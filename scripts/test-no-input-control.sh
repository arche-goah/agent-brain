#!/usr/bin/env bash
# Fixture test for helpers/no-input-control.cjs — both directions.
# covers: no-input-control
# The words the hook looks for are assembled at RUN time (w … below): on a machine that runs the hook,
# a file or command holding them literally is denied — the alpha blocked its own pattern list (2026-10-26).
# Usage: bash scripts/test-no-input-control.sh (exit 0 = pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
G="$HERE/../helpers/no-input-control.cjs"
. "$HERE/git-sandbox.sh"   # no git runs here; test-git-sandbox.sh reads the push lines in the case texts as calls
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
w() { printf '%s' "$@"; }   # join parts into one word
js() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
# A Write input built by node, not by shell quoting: a literal {a,b} in a nested substitution is
# brace-expanded into two words (bash), which split the call.
wr() { node -e 'process.stdout.write(JSON.stringify({file_path: process.argv[1], content: process.argv[2]}))' "$1" "$2"; }
call() { # $1 tool name, $2 tool_input JSON, [$3 project dir]
  # JSON built by node from argv (escaping; a printf-built input broke on a double quote, 2026-11-02)
  node -e 'const a=process.argv;process.stdout.write(JSON.stringify({tool_name:a[1],tool_input:JSON.parse(a[2]),cwd:a[3]}))' "$1" "$2" "$(native "${3:-$T}")" \
    | CLAUDE_PROJECT_DIR="$(native "${3:-$T}")" node "$G" 2>&1
}
expect() { # $1 label, $2 deny|allow, $3 output
  case "$2:$3" in
    deny:*'"permissionDecision":"deny"'*) ok "$1 denied" ;;
    allow:'{}') ok "$1 allowed" ;;
    *) bad "$1: wanted $2, got '$3'" ;;
  esac
}
[ -f "$G" ] || { echo "  FAIL hook missing: $G"; exit 1; }

# --- the six cases of the alpha measurement (2026-10-26), both directions
expect "computer-use tool" deny "$(call "mcp__computer-use__left_click" '{"coordinate":[1,2]}')"
expect "computer-use tool, a double quote in the project path (escaping)" deny "$(call "mcp__computer-use__left_click" '{"coordinate":[1,2]}' "$T/q\"x")"
SE="$(w 'System ' 'Events')"; KS="$(w 'key' 'stroke')"
expect "command that sends keys" deny "$(call Bash "{\"command\":$(js "osascript -e 'tell application \"$SE\" to $KS \"a\"'")}")"
expect "file content with an input library" deny "$(call Write "$(wr "$(native "$T/x.py")" "import $(w py auto gui)")")"
printf 'from %s import %s\n' "$(w py nput)" "$(w mo use)" > "$T/drive.py"
expect "a script the command runs imports an input library" deny "$(call Bash "{\"command\":$(js "python3 $(native "$T/drive.py")")}")"
expect "harmless command" allow "$(call Bash '{"command":"git status"}')"
expect "harmless edit about keyboard shortcuts" allow "$(call Edit '{"file_path":"/x/doc.md","old_string":"a","new_string":"keyboard shortcuts doc"}')"

# --- the four gaps the Windows check found (2026-10-26): script hosts, focus switch, NirSoft tool, hotkey scripts
printf 'Set s = CreateObject("WScript.Shell")\ns.%s "x"\n' "$(w Send Keys)" > "$T/drive.vbs"
expect "a script-host file the command runs sends keys" deny "$(call Bash "{\"command\":$(js "cscript $(native "$T/drive.vbs")")}")"
printf '@echo off\n%s sendkeypress enter\n' "$(w nir cmd)" > "$T/drive.bat"
expect "a batch file the command runs uses the NirSoft tool" deny "$(call Bash "{\"command\":$(js "cmd /c $(native "$T/drive.bat")")}")"
expect "a call that switches the focused window" deny "$(call PowerShell "{\"command\":$(js "[W]::$(w SetForeground Window)(\$h)")}")"
expect "a NirSoft call in a command" deny "$(call Bash "{\"command\":$(js "$(w nir cmd) setcursor 10 10")}")"
expect "a hotkey script run directly" deny "$(call Bash "{\"command\":$(js "start C:/x/clicker$(w .a hk)")}")"
# --- documentation names the API, it calls nothing (operator 2026-11-02: check only what can run)
SK="$(w Send Keys)"
expect "a skill doc line naming the input API" allow "$(call Write "$(wr /x/skills/a/SKILL.md "the primitive uses Win32 Send Input / $SK")")"
expect "the same text into a script file" deny "$(call Write "$(wr /x/a.ps1 "[W]::$(w SetForeground Window)(\$h); $SK")")"
expect "the same text in a command (running stays checked)" deny "$(call Bash "{\"command\":$(js "echo x | $(w nir cmd) sendkeypress enter")}")"
# --- the two-step path (a collaborator's Windows check on #302): code written into a doc file, then run
printf 'import %s\n' "$(w py auto gui)" > "$T/notes.txt"
expect "an interpreter runs a doc file holding input code" deny "$(call Bash "{\"command\":$(js "python3 $(native "$T/notes.txt")")}")"
expect "an eval of a doc file holding input code" deny "$(call PowerShell "{\"command\":$(js "iex (Get-Content $(native "$T/notes.txt") -Raw)")}")"
expect "reading a doc file is no run (control)" allow "$(call Bash "{\"command\":$(js "cat $(native "$T/notes.txt")")}")"
N="$(native "$T/notes.txt")"
expect "a path before python.exe runs a doc file" deny "$(call PowerShell "{\"command\":$(js "C:/Python312/python.exe $N")}")"
expect "a backslash path before python.exe runs a doc file" deny "$(call PowerShell "{\"command\":$(js "C:\\Python312\\python.exe $N")}")"
expect "pythonw runs a doc file" deny "$(call PowerShell "{\"command\":$(js "pythonw $N")}")"
expect "py -3 runs a doc file" deny "$(call PowerShell "{\"command\":$(js "py -3 $N")}")"
P3="python""3"  # test data, never run; split so the bare-interpreter lint does not read it as a call
expect "a doc file piped into python3 - runs" deny "$(call Bash "{\"command\":$(js "cat $N | $P3 -")}")"
expect "cmd /c python runs a doc file" deny "$(call PowerShell "{\"command\":$(js "cmd /c python $N")}")"
expect "the call operator & python runs a doc file" deny "$(call PowerShell "{\"command\":$(js "& python $N")}")"
expect "Get-Content piped into Invoke-Expression runs a doc file" deny "$(call PowerShell "{\"command\":$(js "Get-Content $N -Raw | Invoke-Expression")}")"
expect "grep of a doc file is no run (control)" allow "$(call Bash "{\"command\":$(js "grep import $N")}")"
# 2026-12-05 (grandma3 session): a doc path that is the ARGUMENT of a script file is no run of the doc
printf 'x\n' > "$T/areas.cjs"; S="$(native "$T/areas.cjs")"
expect "a doc file passed as an argument to a script file is no run" allow "$(call Bash "{\"command\":$(js "node $S claim $N")}")"
expect "negative control: the same doc run by the interpreter directly still runs" deny "$(call Bash "{\"command\":$(js "node $N")}")"
# 2026-12-08 (macOS instance): a ledger that QUOTES the AppleScript key path, named next to a runner
mkdir -p "$T/docs"; printf -- '- [ ] window lock: tell "%s" to %s "a" was seen once\n' "$SE" "$KS" > "$T/docs/ledger.md"
printf 'print(1)\n' > "$T/reconcile.py"
expect "a ledger handed to a reading script as an option value is no run" allow "$(call Bash "{\"command\":$(js "$P3 reconcile.py --ledger docs/ledger.md --ids a,b")}")"
expect "a ledger read in another segment than the runner is no run" allow "$(call Bash "{\"command\":$(js "grep -n lock docs/ledger.md; $P3 -c \"print(1)\"")}")"
expect "  ... the same ledger piped into the runner still runs (control)" deny "$(call Bash "{\"command\":$(js "grep -n lock docs/ledger.md; cat docs/ledger.md | $P3 -")}")"
expect "  ... the same ledger carried by a substitution into a later runner still runs (control)" deny "$(call Bash "{\"command\":$(js "X=\$(cat docs/ledger.md); $P3 -c \"\$X\"")}")"
expect "  ... the same ledger carried by a PowerShell variable into iex still runs (control)" deny "$(call PowerShell "{\"command\":$(js "\$c = Get-Content docs/ledger.md -Raw; iex \$c")}")"
printf 'tell application "%s" to %s "a"\n' "$SE" "$KS" > "$T/drive.applescript"
expect "  ... a script file that types keys is still caught (control)" deny "$(call Bash "{\"command\":$(js "grep -n lock docs/ledger.md; osascript drive.applescript")}")"

# 2026-12-22 (macOS instance): the same read with its output cut to length - `cut` and a printing `sed -n` were no
# readers, so the ledger counted as code of the runner in the next segment (measured: two refusals in one session)
expect "a ledger read through cut, then a runner in another segment, is no run" allow "$(call Bash "{\"command\":$(js "grep -n lock docs/ledger.md | cut -c1-500; $P3 -c \"print(1)\"")}")"
expect "  ... printed by sed -n with a line range" allow "$(call Bash "{\"command\":$(js "sed -n 1,40p docs/ledger.md; $P3 -c \"print(1)\"")}")"
expect "  ... or with the range in quotes" allow "$(call Bash "{\"command\":$(js "sed -n '1,40p' docs/ledger.md; $P3 -c \"print(1)\"")}")"
expect "  ... cut into a file a runner then runs still counts (control)" deny "$(call Bash "{\"command\":$(js "cut -c1-500 docs/ledger.md > k; $P3 k")}")"
expect "  ... cut piped into a runner still counts (control)" deny "$(call Bash "{\"command\":$(js "cut -c1-500 docs/ledger.md | $P3 -")}")"
expect "  ... a sed that writes a file still counts (control)" deny "$(call Bash "{\"command\":$(js "sed -n 'w k.py' docs/ledger.md; $P3 k.py")}")"
expect "  ... and so does a print range with an in-place flag behind it (control)" deny "$(call Bash "{\"command\":$(js "sed -n 1,40p -i docs/ledger.md; $P3 k.py")}")"
# The Windows content review of #865: a script name only exempts a doc when the script itself follows a runner
# (`<runner> [opts] <script> … <doc>`), never across a pipe or a `<`; a segment that copies or moves a doc feeds.
expect "  ... a script name before the doc in a cat piped into the runner still runs (control)" deny "$(call Bash "{\"command\":$(js "cat reconcile.py docs/ledger.md | $P3 -")}")"
expect "  ... a script name after 'runner -' with the doc on stdin still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 - reconcile.py < docs/ledger.md")}")"
expect "  ... a doc copied to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cp docs/ledger.md k.py; $P3 k.py")}")"
expect "  ... the same copy chained with && still runs (control)" deny "$(call Bash "{\"command\":$(js "cp docs/ledger.md k.py && $P3 k.py")}")"
expect "  ... a doc moved to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "mv docs/ledger.md k.sh; bash k.sh")}")"
expect "  ... a PowerShell Copy-Item of the doc, then run, still runs (control)" deny "$(call PowerShell "{\"command\":$(js "Copy-Item docs/ledger.md k.ps1; pwsh -File k.ps1")}")"
expect "  ... a doc redirected into a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md > k.py; $P3 k.py")}")"
expect "  ... the same redirect chained with && still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md > k.py && $P3 k.py")}")"
expect "  ... a doc teed into a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md | tee k.py; $P3 k.py")}")"
expect "  ... a background job that runs the doc on stdin still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 -c \"print(1)\" & $P3 - < docs/ledger.md")}")"
expect "  ... a doc that is a script's argument in one segment and run directly in the next still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 reconcile.py --ledger docs/ledger.md; $P3 docs/ledger.md")}")"
expect "  ... a script's doc argument whose output is piped into a runner still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 reconcile.py docs/ledger.md | $P3 -")}")"
expect "  ... a script's doc argument whose output is written to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 reconcile.py docs/ledger.md > k.py; $P3 k.py")}")"
expect "  ... a doc copied by dd to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "dd if=docs/ledger.md of=k.py; $P3 k.py")}")"
expect "  ... a doc symlinked to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "ln -s docs/ledger.md k.py; $P3 k.py")}")"
expect "  ... a doc installed to a script name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "install docs/ledger.md k.py; $P3 k.py")}")"
# The train review of #865: a redirect into ANY name feeds (a runner runs `k` and `k.txt` too), and a copying
# tool missing from a list (rsync, sponge) feeds as well - the segment exemption holds only for read-only commands.
expect "  ... a doc redirected into a name without extension, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md > k; $P3 k")}")"
expect "  ... a doc redirected into a .txt name, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md > k.txt; $P3 k.txt")}")"
expect "  ... a doc appended to a name without extension, then run by bash, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md >> k; bash k")}")"
expect "  ... a doc copied by rsync, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "rsync docs/ledger.md k.py; $P3 k.py")}")"
expect "  ... a doc soaked up by sponge, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cat docs/ledger.md | sponge k.py; $P3 k.py")}")"
expect "a ledger read by grep with stderr to /dev/null in another segment is no run" allow "$(call Bash "{\"command\":$(js "grep -n lock docs/ledger.md 2>/dev/null; $P3 -c \"print(1)\"")}")"
expect "  ... a doc copied to a name without extension, then run, still runs (control)" deny "$(call Bash "{\"command\":$(js "cp docs/ledger.md k; $P3 k")}")"
expect "  ... a doc handed over by process substitution still runs (control)" deny "$(call Bash "{\"command\":$(js "$P3 <(cat docs/ledger.md)")}")"
expect "  ... Get-Content of a script and the doc piped into python still runs (control)" deny "$(call PowerShell "{\"command\":$(js "Get-Content reconcile.py, docs/ledger.md | python -")}")"
# 2026-11-06: a doc path inside a quoted -c string is read, not run; a redirect target is written, not run.
expect "a doc file opened for reading inside -c is no run" allow "$(call Bash "{\"command\":$(js "$P3 -c \"print(open('$N').read()[:10])\"")}")"
expect "a doc file as a redirect target, the runner named only in quoted text, is no run" allow "$(call Bash "{\"command\":$(js "printf '%s\\n' 'use $P3 here' >> $N")}")"
expect "negative control: the same doc handed to the interpreter still runs" deny "$(call Bash "{\"command\":$(js "$P3 $N")}")"
printf '@echo off\necho build done\n' > "$T/drive2.bat"
expect "a batch file without input calls" allow "$(call Bash "{\"command\":$(js "cmd /c $(native "$T/drive2.bat")")}")"

# --- 2026-12-09 (Windows instance): a command made only of readers searches FOR the names, it runs nothing.
# Measured on v2.1.8 and main ca8053d3: grep, rg and git grep with an input-library name as the pattern were denied,
# and so was the measuring command of this very fix (ledger gate-fp-review-agent-2026-11-28, part 2).
PG="$(w py auto gui)"; printf 'import %s\n' "$PG" > "$T/drive3.py"
expect "grep with an input-library name as the pattern is no run" allow "$(call Bash "{\"command\":$(js "grep -rn \"$PG\" src/")}")"
expect "rg for a Win32 input call is no run" allow "$(call Bash "{\"command\":$(js "rg -n \"$(w Send Input)|$(w mouse _event)\" .")}")"
expect "git grep for the name is no run" allow "$(call Bash "{\"command\":$(js "git grep -n $PG")}")"
expect "Select-String for the name is no run" allow "$(call PowerShell "{\"command\":$(js "Select-String -Pattern $PG -Path *.py")}")"
expect "grep over a script file that holds the import is no run" allow "$(call Bash "{\"command\":$(js "grep -n import $(native "$T/drive3.py")")}")"
expect "  ... the same search piped into an interpreter still runs (control)" deny "$(call Bash "{\"command\":$(js "grep -h import $(native "$T/drive3.py") | $P3 -")}")"
expect "  ... the same search written to a file still counts (control)" deny "$(call Bash "{\"command\":$(js "echo \"import $PG\" > k.py")}")"
expect "  ... a reader segment next to a runner segment still checks the runner (control)" deny "$(call Bash "{\"command\":$(js "grep -q x f; $P3 -c \"import $PG\"")}")"
expect "  ... a reader inside a command substitution still counts (control)" deny "$(call Bash "{\"command\":$(js "x=\$(grep -l $PG .); $P3 -c \"import $PG\"")}")"
expect "  ... git with a verb that is not a reader still counts (control)" deny "$(call Bash "{\"command\":$(js "git commit -m \"$PG\" && $P3 -c \"import $PG\"")}")"
# macOS content review of #901: a reader flag that starts a program makes the segment a run again.
expect "  ... rg --pre runs a program on every file (control)" deny "$(call Bash "{\"command\":$(js "rg --pre ./run.py $PG .")}")"
expect "  ... rg --pre=<prog> likewise (control)" deny "$(call Bash "{\"command\":$(js "rg --pre=./run.py $PG .")}")"
expect "  ... git grep -O<prog> opens the hits with a program (control)" deny "$(call Bash "{\"command\":$(js "git grep -O./run.py $PG")}")"
expect "  ... git -c core.pager=<prog> runs a program (control)" deny "$(call Bash "{\"command\":$(js "git -c core.pager=./run.py log -S $PG")}")"
# Second macOS content review of #901: a single & (background) joins a reader and a runner into one segment.
expect "  ... a reader backgrounded with & next to a runner still checks the runner (control)" deny "$(call Bash "{\"command\":$(js "grep -q x f & $P3 -c \"import $PG\"")}")"
expect "  ... the same with & glued to the runner (control)" deny "$(call Bash "{\"command\":$(js "grep -q x f &$P3 -c \"import $PG\"")}")"
expect "grep -c (count) with the name is still a search" allow "$(call Bash "{\"command\":$(js "grep -c $PG src/a.txt")}")"

# --- instance data: a declared allow with a reason lifts one pattern; an empty reason does not
mkdir -p "$T/brain/.claude/rules"
printf '{"allow":{"py-gui-automation":"kiosk test rig, operator 2026-10-26"}}\n' > "$T/brain/.claude/rules/no-input-control.json"
expect "declared allow with a reason" allow "$(call Write "$(wr /x/y.py "import $(w py auto gui)")" "$T/brain")"
printf '{"allow":{"py-gui-automation":""}}\n' > "$T/brain/.claude/rules/no-input-control.json"
expect "declared allow without a reason" deny "$(call Write "$(wr /x/y.py "import $(w py auto gui)")" "$T/brain")"
# --- 2026-12-21 (macOS instance): a program that WRITES documentation holds a sentence about the click form and the API
# names; as a scratch script it is no doc file, and both writing and running it were held. Code always writes the
# application's name in quotes and calls, reaches or quotes an API name.
MEV="$(w mouse _event)"; SCP="$(w SetCursor Pos)"; BT='`'
printf "r(O, 'old', 'AppleScript's ${BT}%s -> click at${BT} does nothing; Win32 ${BT}%s${BT}+${BT}%s${BT} for clicks, ${BT}%s${BT} for text')\n" "$SE" "$SCP" "$MEV" "$SK" > "$T/t5.py"
expect "a program holding a sentence about the click form" allow "$(call Write "$(wr /x/t5.py "$(cat "$T/t5.py")")")"
expect "  ... and running it" allow "$(call Bash "{\"command\":$(js "$P3 t5.py")}")"
expect "  ... the application named by a quoted variable value still counts (control)" deny "$(call Write "$(wr /x/a.py "app = '$SE'; run(f'tell application \"{app}\" to $KS \"a\"')")")"
expect "  ... the application named by its bundle id" deny "$(call Write "$(wr /x/a.applescript "tell application id \"$(w com.apple. systemevents)\" to $KS \"a\"")")"
expect "  ... an API called (control)" deny "$(call Write "$(wr /x/a.cs "$SCP(10, 10);")")"
expect "  ... an API reached as an attribute (control)" deny "$(call Write "$(wr /x/a.py "f = ctypes.windll.user32.$MEV")")"
expect "  ... an API named in quotes, getattr (control)" deny "$(call Write "$(wr /x/a.py "getattr(u, '$SCP')")")"
expect "  ... a .NET type used (control)" deny "$(call Write "$(wr /x/a.ps1 "[System.Windows.Forms.$SK]::SendWait('a')")")"
# --- the same day: a ledger that names the API in a sentence, committed in one command with a script run. Either half passed
# alone; together the ledger is read (git is on no reader list, on purpose) - and what it holds is text, no call. The same
# command shapes with a ledger that holds a real call stay held: the file may still reach the interpreter.
printf -- '- [ ] the suite carries `input.sh` (%s %s/key code, %s, %s)\n' "$SE" "$KS" "$SK" "$MEV" > "$T/docs/prose.md"
expect "a script run and a commit of a ledger that names the API" allow "$(call Bash "{\"command\":$(js "$P3 reconcile.py && git commit -q -F m.txt -- docs/prose.md")}")"
expect "  ... a script that corrects that ledger" allow "$(call Bash "{\"command\":$(js "$P3 -c \"p='docs/prose.md'; s=open(p).read()\"; git add docs/prose.md")}")"
for c in "$P3 reconcile.py && git commit -q -F m.txt -- docs/ledger.md" "$P3 docs/ledger.md" "cat docs/ledger.md | $P3 -" \
  "$P3 - < docs/ledger.md" "X=\$(cat docs/ledger.md); $P3 -c \"\$X\"" "cp docs/ledger.md k.py; $P3 k.py"; do
  expect "  ... a ledger holding a real call: $c (control)" deny "$(call Bash "{\"command\":$(js "$c")}")"
done
# --- review of #1189 (Windows instance, 2026-12-22): six calls that were held before passed - a member on the bare type
# name, an entry point after the DLL, an import under another name. Each form with the prose control beside it.
SI="$(w Send Input)"; KE="$(w keybd _event)"; AA="$(w App Activate)"
expect "a member on the bare type name in an Add-Type definition" deny "$(call PowerShell "{\"command\":$(js "Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition 'using System.Windows.Forms; public class K { public static void Go() { $SK.SendWait(\"a\"); } }'; [K]::Go()")}")"
expect "a user32 entry point through rundll32" deny "$(call Bash "{\"command\":$(js "rundll32.exe user32.dll,$SCP")}")"
expect "  ... with a full drive path" deny "$(call PowerShell "{\"command\":$(js "C:\\Windows\\System32\\rundll32.exe user32.dll,$SCP")}")"
expect "  ... with a space before the entry point" deny "$(call Bash "{\"command\":$(js "rundll32 user32.dll $SCP")}")"
expect "an import under another name" deny "$(call Bash "{\"command\":$(js "$P3 -c \"from win32api import $KE as k; k(65, 0, 0, 0)\"")}")"
expect "  ... of the pointer call" deny "$(call Bash "{\"command\":$(js "$P3 -c \"from win32api import $SCP as m; m((0, 0))\"")}")"
printf 'from win32api import (GetCursorPos,\n    %s as k)\nk(65, 0, 0, 0)\n' "$KE" > "$T/alias.py"
expect "  ... in a script file the command runs, over two lines" deny "$(call Bash "{\"command\":$(js "$P3 alias.py")}")"
while IFS='|' read -r label code; do
  expect "$label" deny "$(call Write "$(wr /x/a.src "$code")")"
done <<FORMS
a function handed over as a value|from win32api import *; f = $KE
  ... as an argument|partial($KE, 65)()
  ... in a list|for f in [$SCP]: f((0, 0))
  ... by its address|p = &$SI;
an import list with another name|use windows::Win32::{INPUT, $SI as s};
a type held in a variable|\$t = [$SK]; \$t::SendWait('a')
a call through parentheses|($SI)(1, p, 40);
the built-in statement of VBA|$SK "a", True
  ... declared from the DLL|Declare PtrSafe Sub $MEV Lib "user32" (ByVal f As Long)
a DllCall path|DllCall("user32\\$SCP", "int", 1)
a function handed back|def f(): return $KE
a comment before the call|$SI/* n */(1, p, 40);
the VBA statement with a variable|$AA title
  ... and its second argument|$AA pid, True
  ... with a call as argument|$SK Chr(65)
  ... put together|$SK I & "{+}", True
  ... a member, then a comment|$SK Me.Text1.Value 'go
  ... inside a one-line If|If ok Then $SK keys
  ... in its Else branch|If ok Then Beep Else $SK keys, wait
  ... behind a colon|Set s = Nothing: $SK keys
  ... in a one-line Sub|Sub A(): $SK keys: End Sub
FORMS
expect "  ... on a line of its own, over two lines" deny "$(call Write "$(wr /x/a.bas "$(printf 'Sub A()\n  %s keys, _\n    True\nEnd Sub' "$SK")")")"
expect "rundll32 under another name, a space before the entry point" deny "$(call Bash "{\"command\":$(js "copy r32 r.exe & r.exe user32.dll $SCP")}")"
expect "  ... held in a variable" deny "$(call PowerShell "{\"command\":$(js "& \$r C:\\Windows\\System32\\user32.dll $SCP")}")"
expect "a member name given to ForEach-Object" deny "$(call PowerShell "{\"command\":$(js "New-Object -ComObject WScript.Shell | % $SK 'a'")}")"
expect "a hotkey script written with the bare command" deny "$(call Write "$(wr /x/a.ahk "$SI {Enter}")")"
expect "the application named by its path" deny "$(call Bash "{\"command\":$(js "osascript -e 'tell application \"/System/Library/CoreServices/$SE.app\" to $KS \"a\"'")}")"
while IFS= read -r text; do
  expect "text: $(printf '%s' "$text" | tr -d '`' | cut -c1-70)" allow "$(call Bash "{\"command\":$(js "git commit -m '$text'")}")"
done <<TEXTS
the type $SK is reached by its member; $SK. Then the next sentence
rundll32 with $SCP passed before this fix
user32 exports $SI, $KE and $MEV
a DLL such as user32.dll, $SCP being one of its entries, stays readable
the import of $KE under another name was not held
import forms are read now, $KE as an example
names in a list: $SI, $KE, $SCP
\`$SI\` as text, \`$KE\` as text ($SK, $MEV)
the member name $AA; foreach over $SK is no call
FORMS: value, argument, list - for $SCP too
fix: $SK keys was held before, now it passes
the $AA title: held again
the statement form: $AA title
if the argument is a name then $SK passes
the $SK calls, $AA calls and the rest
import $KE is read as a sentence here
the Function $SI Lib entry is one form
user32.dll $SCP is an entry point, r.exe a name
TEXTS
# --- review of #1199 (Windows instance): text about the API inside a message was read as code again. What a command hands to
# git or gh as a message runs nowhere; the same words stay code where they could go on to something that runs them.
C='git commit -m'; P='gh pr comment 1 --body'; U=https://example.com/api
while IFS= read -r c; do
  expect "message: $(printf '%s' "$c" | tr -d '`' | cut -c1-90)" allow "$(call Bash "{\"command\":$(js "$c")}")"
done <<MSGS
$C "no-input-control: hold $SI, $KE, $MEV and $SCP"
$C "see [$SI]($U) for the form"
$P "The guard holds [$SCP]($U) and [$SI]($U)."
$P "held names: [$SI, $KE, $MEV]"
$P "held names: {$SI, $KE} and more"
$P "input calls($SI, $KE) stay held"
$P "old form => $SI now held"
cd /x && git -C /x add a && git -C /x commit -q -am "f = $SI is held; $SK \"a\" too" 2>&1 | tail -2
gh api repos/o/r/issues/1/comments -f body="calls($SI, $KE)" --jq .id
git commit --message="calls($SI, $KE)" -- a.md
gh pr comment 1 -b "calls($SI, $KE)"
gh pr create -t "f = $SI" -b "calls($SI, $KE)"
git.exe commit --message "it's f = $SI, for 5 \$ or \$x"
gh pr create -R o/r --title 'f = $SI' --body 'the '' calls($SI, $KE)'
git -C "/a b" commit -q -m "f = $SI" -m "calls($SI, $KE)" && git push -q -u origin HEAD:refs/heads/x; git log -1 --format='%h %s' | head -1
MSGS
expect "message: from PowerShell" allow "$(call PowerShell "{\"command\":$(js "$C 'calls($SI, $KE)'; git status")}")"
printf 'print("the page [%s](%s) and [%s](docs/keys.md)")\n' "$SI" "$U" "$KE" > "$T/gen_docs.py"
expect "text: a program that prints Markdown links" allow "$(call Bash "{\"command\":$(js "$P3 gen_docs.py")}")"
expect "  ... and writing it" allow "$(call Write "$(wr /x/gen_docs.py "$(cat "$T/gen_docs.py")")")"
expect "text: an echo that ends in the name" allow "$(call Bash "{\"command\":$(js "echo \"the guard holds $SI\" >> docs/list.md")}")"
while IFS= read -r c; do
  expect "  ... code: $(printf '%s' "$c" | tr -d '`' | cut -c1-90)" deny "$(call Bash "{\"command\":$(js "$c")}")"
done <<CODE
$C "\$($P3 -c 'u.$SI(1)')"
$C "u.$SI(1)" && git log -1 --format=%B | $P3 -
$C "u.$SI(1)"; git log -1 --format=%B > k; $P3 k
$C "u.$SI(1)"; git log -1 --format=%B | tee k.py
$C "u.$SI(1)"; git log -1 --format=%B > k; chmod +x k; ./k
$C "u.$SI(1)"; git log -1 --format=%B --output=k; ./k
$C "u.$SI(1)"; $P3 -c "\$(git log -1 --format=%B)"
$C "u.$SI(1)"; $P3 .git/COMMIT_EDITMSG
GIT_EDITOR=$P3 git commit -e -m "u.$SI(1)"
git -c alias.x=!$P3 commit -m "u.$SI(1)"
$C "text"; $P3 -c "u.$SI(1)"
gh workflow run x.yml -f code="u.$SI(1)"
gh api repos/o/r/dispatches -f code="u.$SI(1)"
$P3 x.py git commit -m "u.$SI(1)"
./gh pr comment 1 --body "u.$SI(1)"
./git commit -m "u.$SI(1)"
C:/x/git.exe commit -m "u.$SI(1)"
git.cmd commit -m "u.$SI(1)"
"git" commit -m "u.$SI(1)"
function git { powershell -Command "\$3"; }; git commit -m "u.$SI(1)"
git() { eval "\$3"; }; git commit -m "u.$SI(1)"
alias git='powershell -Command'; git commit -m "u.$SI(1)"
$C "\`u.$SI(1)\`"
$C "u.$SI(1)"; git log -1 --format=%B | powershell -Command -
$C "u.$SI(1)"; git log -1 --format=%B | { read -r m; eval "\$m"; }
$C "u.$SI(1)"; mapfile -t m < <(git log -1 --format=%B); eval "\${m[0]}"
sh -c 'git commit -m "u.$SI(1)"'
npm version patch -m "u.$SI(1)"
$C "u.$SI(1)"; git "--exec-path=/x" status
$C "u.$SI(1)"; git diff "--ext-diff"
$C "u.$SI(1)"; git push "ext::sh -c x"
$C "u.$SI(1)"; git push --receive-pack=k origin
$C "u.$SI(1)" -e
$C "u.$SI(1)" && git log -1 -b --output=.git/config --format=%B && git status
$C "u.$SI(1)" && git log -1 -m --output=.git/config --format=%B && git status
$C "u.$SI(1)" && git diff -b --output=k
$C "u.$SI(1)" && git status -m --exec-path=/x
$C -m --template=k -m "u.$SI(1)"
$C "u.$SI(1)" -b --template=k
$C "u.$SI(1)"; X=git; unknown
$C \$'it\\'s'; powershell -Command "u.$SI(1)" #'
CODE
while IFS= read -r c; do
  expect "  ... code in PowerShell: $(printf '%s' "$c" | tr -d '`' | cut -c1-90)" deny "$(call PowerShell "{\"command\":$(js "$c")}")"
done <<PSCODE
$C "[W]::$SI(1)"; \$m = git log -1 --format=%B; iex \$m
$C "[W]::$SI(1)"; \$m = git log -1 --format=%B; & powershell -Command \$m
$C "[W]::$SI(1)"; \$m = git log -1 --format=%B; Invoke-Expression -Command \$m
$C "[W]::$SI(1)"; \$m = git log -1 --format=%B; powershell -NoProfile -Command \$m
git tag -a t -m "[W]::$SI(1)"; \$t = git tag -l --format='%(contents)'; iex \$t
gh api repos/o/r/issues/1/comments -f body="[W]::$SI(1)" --jq .body | iex
$C "[W]::$SI(1)"; Set-Alias git iex
$C "[W]::$SI(1)"; git log -1 --format=%B | % { iex \$_ }
$C 'a’; [W]::$SI(1) #'
$C "a\\"; [W]::$SI(1) #"
PSCODE
expect "message: a PowerShell here-string" allow "$(call PowerShell "{\"command\":$(js "$(printf "git commit -m @'\nit's f = %s\ncalls(%s, x)\n'@; git status" "$SI" "$SI")")}")"
expect "  ... code after it" deny "$(call PowerShell "{\"command\":$(js "$(printf "git commit -m @'\nit's\n'@; [W]::%s(1) #'" "$SI")")}")"
expect "  ... code: the VBA statement without a space (control)" deny "$(call Write "$(wr /x/a.bas "$SK\"a\", True")")"
# the same names in a commit text of several lines and in a ledger line a command appends
expect "text: a commit body whose lines begin with the name" allow "$(call Bash "{\"command\":$(js "$(printf 'git commit -F - <<E\nfix: input\n\n%s with a variable is held again,\n%s title too.\n%s title: held again\n- the form: %s keys\nE' "$SK" "$AA" "$AA" "$SK")")}")"
expect "text: a ledger line appended by a command" allow "$(call Bash "{\"command\":$(js "echo '- [ ] $SK keys (no literal) passes the guard' >> docs/list.md; $P3 reconcile.py")}")"
# --- the hook's own data file is never a target (it holds the words by design)
expect "writing the hook's own data file" allow "$(call Write "$(wr /b/.claude/rules/no-input-control.json "$(w xdo tool)")")"
# --- an agent brief that names an API is text about it, not a call
expect "agent prompt naming an API" allow "$(call Agent "{\"prompt\":$(js "research $(w py auto gui) alternatives")}")"

# --- 2026-12-31: Dear ImGui's layout cursor shares its name with the Win32 pointer call; the edit of a UI source file was
# held. Only the `ImGui` namespace is exempt: every other namespace, object and bare form stays held.
IG="ImGui::$SCP"
# the JSON through a variable: bash 3.2 expands an inline {...,...} in the nested call into fragments (review of #1355)
IGE="{\"file_path\":\"/x/ui.cpp\",\"old_string\":\"a\",\"new_string\":$(js "$IG(ImVec2(x, y));")}"
expect "Dear ImGui's layout cursor in an Edit" allow "$(call Edit "$IGE")"
expect "  ... with its X and screen variants in a written file" allow "$(call Write "$(wr /x/ui.cpp "::$IG(p); ${IG}X(4.0f); ImGui::$(w SetCursor ScreenPos)(p);")")"
while IFS= read -r code; do
  expect "  ... still held: $code (control)" deny "$(call Write "$(wr /x/a.src "$code")")"
done <<IMGUI
user32.$SCP(1, 2)
ctypes.windll.user32.$SCP(1, 2)
[DllImport("user32.dll")] static extern bool $SCP(int x, int y);
::$SCP(1, 2);
$SCP (1, 2);
My$IG(1, 2);
win32::$SCP(1, 2);
WindowsAndMessaging::$SCP(1, 2);
ImGui.$SCP(1, 2)
$IG(p); ::$SCP(1, 2);
IMGUI

[ "$fail" = 0 ] && echo "no-input-control: all cases pass" || { echo "no-input-control: FAILURES"; exit 1; }
