#!/usr/bin/env bash
# covers: git-target
# Fixture for helpers/git-target.cjs - the one reader of where a command's git calls run.
# Every form the seven gates met: plain/quoted/no-space -C, chained -C, ~ and $HOME, cd <dir> &&, env -C, a VAR= prefix,
# git.exe, PowerShell Set-Location, the Git Bash drive form, and -C INSIDE a quoted message (measured 2026-11-23: the old
# regex reader blocked a commit on it). Control: the old regex reader gets the quoted-message case wrong.
# Usage: bash scripts/test-git-target.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
GT="$(native "$_D/../helpers/git-target.cjs")"
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
H=/fixture-home
# $1 name, $2 command, $3 expected "dir|sub" of the first git call ("" = no git call), $4 ps (true|false)
# Windows review of #635 (2026-11-23): the command and HOME travel through stdin and inside node, never argv or the shell's
# env - Git Bash rewrites an argv `/a b` or `/fixture-home` to `C:/Program Files/Git/...` before node sees it; and the
# top folders have two or more letters - a one-letter `/r` IS drive R: in Git Bash (the reader is right to read it so).
probe() {
  out=$(printf '%s' "$2" | node -e '
    process.env.HOME = process.env.USERPROFILE = "/" + process.argv[2];
    let cmd = ""; process.stdin.on("data", (c) => { cmd += c; }); process.stdin.on("end", () => {
      const {gitCalls}=require(process.argv[1]); const c=(gitCalls(cmd,"/cwd",process.argv[3]==="true")||[])[0];
      process.stdout.write(c ? c.dir.replace(/\\/g,"/").replace(/^[A-Za-z]:/,"")+"|"+c.sub : ""); })' "$GT" "fixture-home" "${4:-false}")
  # Windows re-check of #635 (2026-11-23/24): in Git Bash an absolute POSIX path IS a path under the MSYS root
  # (`cygpath -m /repo` = `C:/Program Files/Git/repo`), and the reader is right to return it - so the expected value is
  # built the way the shell sees it. The session cwd (`/cwd`, passed inside node) is not converted.
  local want="$3" d="${3%%|*}"
  case "${OSTYPE:-}" in msys*|cygwin*)
    [ -n "$d" ] && [ "$d" != /cwd ] && want="$(cygpath -m "$d" | sed 's/^[A-Za-z]://')|${3#*|}" ;; esac
  [ "$out" = "$want" ] && ok "$1" || bad "$1: got '$out', want '$want'"
}
probe "plain -C" "git -C /repo status" "/repo|status"
probe "quoted -C with a space" 'git -C "/top b" commit -m x' "/top b|commit"
probe "-C without a space" "git -C/repo log" "/repo|log"
probe "chained -C, each relative to the last" "git -C /work -C sub status" "/work/sub|status"
probe "-c before -C" "git -c a=b -C /repo push" "/repo|push"
probe "~ in -C is the home folder" "git -C ~/p commit -m x" "$H/p|commit"
probe "\$HOME in -C is the home folder" 'git -C $HOME/p push' "$H/p|push"
probe "cd <dir> && git" "cd /tree && git commit -m x" "/tree|commit"
probe "cd then a relative -C" "cd /tree && git -C sub status" "/tree/sub|status"
probe "env -C before git" "env -C /envdir git push" "/envdir|push"
probe "a VAR= prefix" "FOO=1 git -C /vardir push" "/vardir|push"
probe "git.exe by path" 'C:/Git/cmd/git.exe -C /wdir status' "/wdir|status"
probe "no -C: the cwd" "git status" "/cwd|status"
probe "PowerShell Set-Location" 'Set-Location /pdir; git commit -m x' "/pdir|commit" true
probe "the incident: -C inside a quoted commit message is no option" 'git commit -m "ledger: git -C reader in train" -- docs/x.md' "/cwd|commit"
probe "a commit -C <sha> after the verb is no directory" "git commit -C HEAD -- a" "/cwd|commit"
probe "git as an argument of another command is no call" "echo git -C /nodir status" ""
probe "a call after if is a call (2026-11-25: it was not read)" 'if git -C /kwdir commit -q -m x; then echo ok; fi' "/kwdir|commit"
probe "a call after do is a call" 'for f in a; do git -C /kwdir push; done' "/kwdir|push"
probe "a call after ! is a call" '! git -C /kwdir diff --quiet' "/kwdir|diff"
probe "--git-dir <dir> names the repository (review of #679)" "git --git-dir /gdir/.git commit -m x" "/gdir/.git|commit"
probe "--git-dir=<dir> names the repository" "git --git-dir=/gdir/.git commit -m x" "/gdir/.git|commit"
probe "a -C through a variable set in the same command is expanded (2026-12-06)" 'W=/work/wt; git -C $W commit -m x' "/work/wt|commit"
probe "an exported \${VAR} for cd is expanded" 'export R=/work/r && cd ${R} && git status' "/work/r|status"
node -e 'const {gitCalls}=require(process.argv[1]);const c=gitCalls("git -C $NOT_SET_HERE commit -m x","/cwd")[0];const d=gitCalls("W=/w; git -C $W commit","/cwd")[0];process.exit(c.unresolved===true&&!d.unresolved?0:1)' "$GT" && ok "a variable the command does not set marks the call unresolved, a set one does not" || bad "unresolved mark"
# 2026-12-14 (macOS instance, a Windows report on the same day): a variable only the ENVIRONMENT sets is the shell's too,
# and PowerShell's `$R = '<dir>'` is an assignment; before, both left the call in `<cwd>/$R` (a public-text-guard
# "visibility unknown" on a private commit). The command's own assignment beats the environment; PowerShell reads no env.
node -e 'process.env.GT_ENV_DIR="/env/r";const {gitCalls}=require(process.argv[1]);const c=gitCalls("git -C $GT_ENV_DIR commit -m x","/cwd")[0];const d=gitCalls("GT_ENV_DIR=/own; git -C $GT_ENV_DIR commit","/cwd")[0];const p=gitCalls("git -C $GT_ENV_DIR commit","/cwd",true)[0];process.exit(c.dir.replace(/\\/g,"/").endsWith("/env/r")&&!c.unresolved&&d.dir.replace(/\\/g,"/").endsWith("/own")&&p.unresolved===true?0:1)' "$GT" && ok "an environment variable is expanded; the command's own assignment wins; PowerShell reads no env" || bad "environment variable"
probe "PowerShell \$R = '<dir>' then git -C \$R is expanded" "\$R = '/work/ps'; git -C \$R commit -m x" "/work/ps|commit" true
# Windows review of #1043: a `~` that opens an assignment's value is the home folder; `$PWD` is the command's folder
# (after a cd too), never the hook's; an `$OLDPWD` the command never set is unknown
probe "R=~/<dir>; git -C \$R is under the home folder" 'R=~/repos/p; git -C $R commit -m x' "$H/repos/p|commit"
node -e 'process.env.PWD="/hook/elsewhere";process.env.OLDPWD="/hook/older";const {gitCalls}=require(process.argv[1]);const n=(d)=>d.replace(/\\/g,"/");const a=gitCalls("git -C \"$PWD\" commit -m x","/cwd")[0];const b=gitCalls("cd /work/b && git -C $PWD commit","/cwd")[0];const c=gitCalls("git -C $OLDPWD commit","/cwd")[0];const d=gitCalls("cd /work/b; git -C $OLDPWD commit","/cwd")[0];process.exit(n(a.dir).endsWith("/cwd")&&!a.unresolved&&n(b.dir).endsWith("/work/b")&&c.unresolved===true&&n(d.dir).endsWith("/cwd")&&!d.unresolved?0:1)' "$GT" && ok "\$PWD is the command's folder (after cd too), never the hook's; \$OLDPWD only after a cd" || bad "PWD/OLDPWD"
probe "a git -C in a comment line is no call" "$(printf '# see git -C /nodir status\ngit status')" "/cwd|status"
case "${OSTYPE:-}" in
  msys*|cygwin*)
    out=$(node -e 'const {gitCalls}=require(process.argv[1]);process.stdout.write((gitCalls("git -C /c/work/r status","C:/cwd")||[])[0].dir.replace(/\\/g,"/"))' "$GT")
    [ "$out" = "C:/work/r" ] && ok "the Git Bash drive form becomes native" || bad "drive form: got '$out'" ;;
  *) grep -q 'nativePath(s)' "$_D/../helpers/git-target.cjs" && ok "every path goes through nativePath (the drive form is checked on Windows)" || bad "path not translated" ;;
esac
node -e 'const {gitCalls}=require(process.argv[1]);process.exit(gitCalls("git commit -m \"open quote","/c")===null?0:1)' "$GT" && ok "an unreadable command gives null (the caller decides)" || bad "unreadable command not null"
# `plain`: the words git gets, a redirect and its file gone, a sign in quotes kept. The right column is what bash 3.2 handed to
# a stand-in git (2026-12-23, 2134 random lines of these pieces: the same words in every one)
plain() { # $1 the words behind `git push`, $2 what git gets, joined by |
  out=$(printf '%s' "git push $1" | node -e 'let c="";process.stdin.on("data",(d)=>{c+=d;}).on("end",()=>{const {gitCalls}=require(process.argv[1]);process.stdout.write(gitCalls(c,"/cwd",false)[0].plain.join("|"));})' "$GT")
  [ "$out" = "$2" ] && ok "plain: $1" || bad "plain: $1 - got '$out', want '$2'"
}
plain "2>&1 origin main>log" "origin|main"
plain "origin > log main" "origin|main"
plain "2> log2> log > a> b origin" "origin"
plain "-o'x>' '>core' \"2>x\" a\\> 'm>'in" "-ox>|>core|2>x|a>|m>in"
plain "'2'>log '>'log x'>'>log 12>log" "2|>log|x>"
# a folder from a substitution keeps the last one that can be read (`known`); a plain or variable folder has none (review of #1304)
known() { # $1 command, $2 want
  local want="$2"   # Git Bash: `/work/a` lies under the MSYS root, and the reader names it there (Windows review of #1333)
  case "${OSTYPE:-}" in msys*|cygwin*) case "$2" in /cwd|undefined) ;; *) want="$(cygpath -m "$2" | sed 's/^[A-Za-z]://; s:/$::')" ;; esac ;; esac
  out=$(node -e 'const {gitCalls}=require(process.argv[1]);const c=gitCalls(process.argv[2],"/cwd",false).pop();process.stdout.write(String(c.known).replace(/\\/g,"/").replace(/^[A-Za-z]:/,""))' "$GT" "$1")
  [ "$out" = "$want" ] && ok "known: $1" || bad "known: $1 - got '$out', want '$want'"
}
known 'cd "$(git rev-parse --show-toplevel)" && git status' "/cwd"
known 'cd /work/a && cd `pwd` && git status' "/work/a"
known 'git -C "$(pwd)" status' "/cwd"
known 'cd "$(pwd)" && cd /work/b && git status' "undefined"
known 'cd "$(git -C / rev-parse --show-toplevel)" && git status' "/"
known 'cd "$(echo /not-there-x*)" && cd sub && git status' "undefined"
known 'cd "$(mktemp -qd)" && git status' "undefined"
known 'T=$(mktemp -qd); git -C "$T" status' "undefined"
known 'git -C $NOT_SET_HERE status' "undefined"
known 'cd "$(cd /; pwd)" && git status' "/"
# PowerShell: a folder change inside a one-line block may not run or goes back; the folder in front still counts (own read of #1333)
# Git Bash: `/o` is the drive O:, `/other` a folder under the MSYS root (Windows second look at #1333)
psdir() { local want="$2"; case "${OSTYPE:-}:$2" in *:/cwd) ;; msys*|cygwin*) want="$(cygpath -m "$2" | sed 's/^[A-Za-z]://')" ;; esac
  out=$(node -e 'const {gitCalls}=require(process.argv[1]);const c=gitCalls(process.argv[2],"/cwd",true).pop();process.stdout.write(String(c.dir).replace(/\\/g,"/").replace(/^[A-Za-z]:/,""))' "$GT" "$1"); [ "$out" = "$want" ] && ok "PowerShell folder: $1" || bad "PowerShell folder: $1 - got '$out', want '$want'"; }
psdir 'if (Test-Path /other) { cd /other }; git push origin main' "/cwd"
psdir 'if (Test-Path /other) { Push-Location /other; git status; Pop-Location }; git push origin main' "/cwd"
psdir 'cd /other; git push origin main' "/other"
# PowerShell: each block of a line is read on its own (Windows review of #1333: a push in `finally` was not seen; the same held
# for `else`, `catch`, a pipeline block and a function). The program words of every call, in order.
pscalls() { out=$(node -e 'const {gitCalls}=require(process.argv[1]);process.stdout.write((gitCalls(process.argv[2],"/cwd",true)||[]).map((c)=>[c.sub,...c.args].join(" ")).join("; "))' "$GT" "$1"); [ "$out" = "$2" ] && ok "PowerShell blocks: $1" || bad "PowerShell blocks: $1 - got '$out', want '$2'"; }
pscalls 'try { cd a } finally { git push }' 'push'
pscalls 'try{git push}finally{git push origin b}' 'push; push origin b'
pscalls 'try { a } catch [System.Exception] { git push }' 'push'
pscalls 'if ($x) { a } else { git push origin main }' 'push origin main'
pscalls 'do { git push } while ($x)' 'push'
pscalls '1..3 | % { git push }' 'push'
pscalls 'git stash pop stash@{0}' 'stash pop stash@{0}'
pscalls 'git commit -m "a { b } c" -- f.txt' 'commit -m a { b } c -- f.txt'
pscalls 'git show HEAD@{1}:a.txt' 'show HEAD@{1}:a.txt'
pscalls 'Write-Output "try { git push }"' ''
# a block comment glued behind a token that has ended is a comment, in a bare argument it is letters (PowerShell 5.1, #1333)
for t in "'a'" '"a"' '$x' '5' '@{}' '$arr[0]' '{ 1 }' '1,2' '$true' "Write-Host 'x'" "\$o = 'a'"; do pscalls "$t<# x #>; git push origin b" 'push origin b'; done
pscalls '$o=<# x #>git push origin b' 'push origin b'
for t in 'echo a' 'Write-Host $x' '& $tool $x' '{ echo $x' '& $tool' '$o = echo' '$o = $p = echo' '[string]$o = echo'; do pscalls "$t<#b; git push origin b #>" 'push origin b'; done
pscalls 'echo a<# x #>; git push origin b' ''
pscalls '$o = $x<# x #>; git push origin b' 'push origin b'
pscalls '$o=git status<#b; git push origin b #>' 'status<#b; push origin b'
for t in '$a, $b = echo' '$o[0].x = echo' '[int[]]$o = echo' '@{ a = echo b' '7z a $x' 'if ($a) { $b } else { echo c'; do pscalls "$t<# a; git push origin b #>" 'push origin b'; done
pscalls '$f = { $y<# c #>; git push origin b }' 'push origin b'
pscalls 'git commit -m "}" -- a.txt' 'commit -m } -- a.txt'
pscalls 'git commit -m "end{document}" -- a.tex' 'commit -m end{document} -- a.tex'
pscalls 'git push -o "}" origin b' 'push -o } origin b'
pscalls "git -C 'end{1}' push origin b" 'push origin b'
pscalls 'try {git push} catch {b}' 'push'
pscalls 'if ($x) {git push origin main} else {b}' 'push origin main'
pscalls '1..3 | %{ git push }' 'push'
pscalls 'do { git push origin b }while($x)' 'push origin b'
for t in 'try { a } finally' 'if ($x) { a } else' '1..3 | %' 'function f' '$f ='; do pscalls "$t {git push}" 'push'; done
pscalls "'a'<# git push origin b #>; git status" 'status'
psdir 'cd /other; try { git push } finally { cd /work }' "/other"
# Control: the old regex reader (watch-gate, content-review-gate, public-text-guard before 2026-11-23)
old=$(node -e 'const m=/\bgit\s+-C\s+("[^"]+"|'"'"'[^'"'"']+'"'"'|\S+)/.exec(process.argv[1]);process.stdout.write(m?m[1]:"")' 'git commit -m "ledger: git -C reader in train" -- docs/x.md')
[ "$old" = "reader" ] && ok "control: the old regex reader took 'reader' inside the message for the repo" || bad "control: old reader gave '$old'"
[ "$fail" = 0 ] && echo "test-git-target: all checks passed" || { echo "test-git-target: FAILED"; exit 1; }
