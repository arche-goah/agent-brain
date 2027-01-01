#!/usr/bin/env node
// covers: merge-targets
// Fixture for targets() in helpers/merge-targets.cjs, the one reader of "which PRs does this command merge?" that
// merge-request-gate, content-review-gate and core-merge-lint-gate share. No network; rc 0 = all pass.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { targets } = require('../helpers/merge-targets.cjs');
const lint = require('../helpers/core-merge-lint-gate.cjs');

delete process.env.GH_REPO;
// a `~` inside the name, as in the short name RUNNER~1 of a Windows temp folder: no shell expands it there
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'merge~1-'));
const clone = path.join(T, 'clone').replace(/\\/g, '/');
execFileSync('git', ['init', '-q', clone]);
execFileSync('git', ['-C', clone, 'remote', 'add', 'origin', 'https://github.com/o/r.git']);
const home = path.join(T, 'home').replace(/\\/g, '/');   // the clone the hook runs in, for the cases that name another
execFileSync('git', ['init', '-q', home]);
execFileSync('git', ['-C', home, 'remote', 'add', 'origin', 'https://github.com/o/home.git']);

let bad = 0, cases = 0;
const M = 'pr merge';   // kept apart from the program name: a gate that reads this file as text sees no call
const check = (name, cmd, want, ps = false, cwd = T) => {
  const list = targets(cmd, ps, cwd);
  // "?" = a call that was seen and could not be resolved, so the gate can say it; "!" = known only while it runs, held
  const got = [...list.map((t) => `${t.repo}#${t.nr}`), ...list.unread.map((u) => (list.blind.includes(u) ? '!' : '?'))].join(' ');
  cases++; if (got !== want) bad++;
  console.log(`  ${got === want ? 'OK  ' : 'FAIL'} ${name}${got === want ? '' : `: got "${got}", want "${want}"`}`);
};

// held, whatever numbers stand beside it: the first reading keeps its number, the second adds the hold
const held = (name, cmd, ps = false) => { const { blind } = targets(cmd, ps, T); cases++; if (!blind.length) bad++; console.log(`  ${blind.length ? 'OK  ' : 'FAIL'} ${name}${blind.length ? '' : ': not held'}`); };

check('the plain form', `gh ${M} 5 -R o/r --merge`, 'o/r#5');
check('upper case', `GH ${M} 5 -R o/r`, 'o/r#5');
check('gh.exe', `gh.exe ${M} 5 -R o/r`, 'o/r#5');
check('a full path', `/opt/homebrew/bin/gh ${M} 5 -R o/r`, 'o/r#5');
for (const w of ['command', 'env', 'env A=b', 'sudo', 'time', 'nohup']) check(`behind ${w}`, `${w} gh ${M} 5 -R o/r`, 'o/r#5');
check('in bash -c', `bash -c "gh ${M} 5 -R o/r"`, 'o/r#5');
check('in a substitution', `echo "$(gh ${M} 5 -R o/r)"`, 'o/r#5');
check('the repo in a variable', `R=o/r; gh ${M} 5 -R "$R"`, 'o/r#5');
check('the number in a variable', `N=5; gh ${M} $N -R o/r`, 'o/r#5');
check('GH_REPO in front of the call', `GH_REPO=o/r gh ${M} 5`, 'o/r#5');
check('no repo: the clone the call runs in (env -C)', `env -C ${clone} gh ${M} 5 --merge`, 'o/r#5');
check('no repo: the clone the call runs in (cd)', `cd ${clone} && gh ${M} 5 --merge`, 'o/r#5');
check('the repo as a URL', `gh ${M} 5 -R https://github.com/o/r`, 'o/r#5');
check('two merges in one command', `gh ${M} 5 -R o/r && gh ${M} 6 -R o/s`, 'o/r#5 o/s#6');
check('a loop over numbers', `for n in 5 6; do gh ${M} $n -R o/r --merge; done`, 'o/r#5 o/r#6');
check('PowerShell', `& gh ${M} 5 -R o/r`, 'o/r#5', true);
// controls: nothing to check, and nothing guessed
check('control: an unknown variable as the repo', `gh ${M} 5 -R $NO_SUCH_VARIABLE_HERE`, '!');
check('control: no number (the PR of the branch)', `gh ${M} --squash -R o/r`, '?');
check('control: the words as an argument', `grep -n "gh ${M} 7 -R o/r" notes.md`, '');
check('control: a comment names another PR', `gh ${M} 8 -R o/r # https://github.com/x/y/pull/7`, 'o/r#8');
check('control: outside of any clone', `gh ${M} 5 --merge`, '?');

// the command is read in its order (second read of #1231: each of these was checked on the wrong PR, or on none)
check('a loop that looks, then a loop that merges', `for n in 1 2; do gh pr view $n -R o/r; done; for n in 5 6; do gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6');
check('two merge loops over one name', `for n in 5 6; do gh ${M} $n -R o/r; done; for n in 7 8; do gh ${M} $n -R o/s; done`, 'o/r#5 o/r#6 o/s#7 o/s#8');
check('a variable set again', `N=5; gh ${M} $N -R o/r; N=6; gh ${M} $N -R o/r`, 'o/r#5 o/r#6');
check('GH_REPO of each call', `GH_REPO=o/x gh ${M} 5; GH_REPO=o/y gh ${M} 6`, 'o/x#5 o/y#6');
check('GH_REPO of another call does not count', `GH_REPO=o/x gh pr view 3; gh ${M} 5`, 'o/home#5', false, home);
check('nested loops', `for r in o/a o/b; do for n in 5 6; do gh ${M} $n -R $r; done; done`, 'o/a#5 o/a#6 o/b#5 o/b#6');
check('a part of the repo from a loop', `for r in a b; do gh ${M} 5 -R o/$r; done`, 'o/a#5 o/b#5');
check('a list in a variable', `L="5 6"; for n in $L; do gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6');
check('a range', `for n in {5..6}; do gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6');
check('a list continued on the next line', `for n in 5 \\\n 6; do gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6');
check('a cd in ( ) ends there', `(cd ${clone} && git pull); gh ${M} 5`, 'o/home#5', false, home);
check('a cd inside bash -c', `bash -c "cd ${clone} && gh ${M} 5"`, 'o/r#5', false, home);
check('bash -c behind a cd', `cd ${clone} && bash -c "gh ${M} 5"`, 'o/r#5', false, home);
check('the directory in a variable', `D=${clone}; env -C "$D" gh ${M} 5`, 'o/r#5', false, home);
check('two calls, a URL with a suffix first', `gh ${M} https://github.com/o/r/pull/5/files; gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a URL with a comment', `gh ${M} https://github.com/o/r/pull/5#issuecomment-1 && gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a heredoc names another PR', `cat > f <<'E'\nsee https://github.com/x/y/pull/7\nE\ngh ${M} 5 -R o/r; gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a heredoc a shell runs', `bash <<'E'\ngh ${M} 5 -R o/r\nE`, 'o/r#5');
check('control: a document written by a heredoc', `cat > n.md <<'E'\nrun gh ${M} 5 -R o/r\nE`, '');
check('control: printed words', `echo next: gh ${M} 5 -R o/r`, '');
check('control: --help', `gh ${M} 5 --help`, '');
check('a function parameter: said, not guessed', `f() { gh ${M} "$1" -R o/r; }; f 5`, '!');
check('an array: said, not guessed', 'for n in "${P[@]}"; do gh ' + M + ' $n -R o/r; done', '!');
check('a list only the running command knows', `for n in $(seq 5 6); do gh ${M} $n -R o/r; done`, '!');
check('values in quotes', `for n in "5" "6"; do gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6');
check('one call named, one known only while it runs', `gh ${M} 4 -R o/r && gh ${M} $NO_SUCH_VARIABLE_HERE -R o/r`, 'o/r#4 !');
check('a body in a variable is no reason to hold', `gh ${M} 5 -R o/r --body "$NO_SUCH_VARIABLE_HERE"`, 'o/r#5');
execFileSync('git', ['-C', home, 'remote', 'add', 'upstream', 'https://github.com/o/up.git']);
check('a fork clone: upstream before origin, as gh does', `gh ${M} 5`, 'o/up#5', false, home);
execFileSync('git', ['-C', home, 'config', 'remote.origin.gh-resolved', 'base']);
check('... and the marked default before both', `gh ${M} 5`, 'o/home#5', false, home);
check('PowerShell: a pipe', `5,6 | % { gh ${M} $_ -R o/r }`, '!', true);
check('PowerShell: a variable', `$n=5; gh ${M} $n -R o/r`, 'o/r#5', true);
check('PowerShell: foreach', `foreach ($n in 5,6) { gh ${M} $n -R o/r }`, 'o/r#5 o/r#6', true);
check("PowerShell: a merge behind a block comment", `<# c #> gh ${M} 5 -R o/r`, "o/r#5", true);
check("control: PowerShell, a merge in a block comment runs nothing", `<# gh ${M} 5 -R o/r #> ls`, "", true);
check("PowerShell: ... nor names the repo of the merge beside it", "gh pr " + "merge 5 -R $r; <# gh pr " + "merge 7 -R a/b #>", "!", true);
for (const c of [`<# -R x/y #>\n$r = "o/r"; gh ${M} 5 -R $r`, `$r = 'o/r'; gh ${M} 5 -R $r; <# gh pr view 5 -R x/y #>`, `<# gh pr ` + `merge 7 -R a/b #>\n$r = 'o/r'\ngh ${M} 5 -R $r`]) check(`PowerShell: a block comment changes nothing: ${JSON.stringify(c)}`, c, 'o/r#5', true);
check('PowerShell: a brace in a line comment does not end it', `# gh ${M} 7 -R a/b { gh ${M} 8 -R a/b }\ngh ${M} 5 -R o/r`, 'o/r#5', true);
for (const c of ['gh pr view ${n}#note', 'echo ${env:X}#1', '${#a} = 1', 'Write-Host "$$( # "', "ls `\n# it's\n' # '"]) check(`PowerShell: a # that is no comment hides no merge: ${JSON.stringify(c)}`, `${c}; gh ${M} 5 -R o/r`, 'o/r#5', true);
check("PowerShell: a merge between two quoted comment signs runs", `Write-Host '<#'; gh ${M} 5 -R o/r; Write-Host '#>'`, 'o/r#5', true);
check('PowerShell: $env:GH_REPO', `$env:GH_REPO="o/x"; gh ${M} 5`, 'o/x#5', true, home);

// third read of #1231: most cases run inside another clone (o/home), where a repo that is not read becomes the wrong one
const H = [false, home]; const P = [true, home];
check('PowerShell: the line continued by a backtick', `gh ${M} 5 \`\n  -R o/r \`\n  --merge`, 'o/r#5', ...P);
check('PowerShell: ... with CRLF', `gh ${M} 5 --merge \`\r\n  --repo o/r`, 'o/r#5', ...P);
check('a redirect in front of the repo', `gh ${M} 5 --merge 2>&1 -R o/r`, 'o/r#5', ...H);
check('... and of the number', `gh ${M} > out.txt 5 &>all.txt -R o/r`, 'o/r#5', ...H);
check('a script written and run in the same command', `cat > m.sh <<'E'\ngh ${M} 5 -R o/r --merge\nE\nbash m.sh`, 'o/r#5', ...H);
check('... by its path', `cat <<'E' > /tmp/x/m.sh\ngh ${M} 5 -R o/r\nE\nchmod +x /tmp/x/m.sh && /tmp/x/m.sh`, 'o/r#5', ...H);
check('... behind sudo and a flag', `cat > m.sh <<'E'\ngh ${M} 5 -R o/r\nE\nsudo bash -x ./m.sh`, 'o/r#5', ...H);
check('control: a script written, another one run', `cat > m.sh <<'E'\ngh ${M} 5 -R o/r\nE\nbash other.sh`, '', ...H);
check('a run heredoc with a heredoc inside', `bash <<'E'\ngh ${M} 5 -R o/r --body "$(cat <<'X'\nhi\nX\n)"\nE`, 'o/r#5', ...H);
check('a heredoc piped into a shell', `cat <<'E' | bash\ngh ${M} 5 -R o/r\nE`, 'o/r#5', ...H);
check('a heredoc for a shell on another host', `ssh h "bash -s" <<'E'\ngh ${M} 5 -R o/r\nE`, 'o/r#5', ...H);
check('a run heredoc the parser cannot read', `bash <<'E'\ngh ${M} 5 -R o/r --body "open\nE`, 'o/r#5', ...H);
check('a wait loop inside the merge loop', `for n in 5 6; do until gh pr checks $n -R o/r; do sleep 9; done; gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6', ...H);
check('... with an older value of the name', `n=3; gh pr view $n -R o/r; for n in 5 6; do while true; do break; done; gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6', ...H);
check('a counting loop inside the merge loop', `for n in 5 6; do for ((i=0; i<3; i++)); do sleep 1; done; gh ${M} $n -R o/r; done`, 'o/r#5 o/r#6', ...H);
check('a merge in a substitution of the loop', `for n in 5 6; do out=$(gh ${M} $n -R o/r 2>&1); echo "$out"; done`, 'o/r#5 o/r#6', ...H);
check('a merge in bash -c of the loop', `for n in 5 6; do bash -c "gh ${M} $n -R o/r"; done`, 'o/r#5 o/r#6', ...H);
check('a loop value under another name', `for n in 5 6; do N=$n; gh ${M} $N -R o/r; done`, 'o/r#5 o/r#6', ...H);
check('the loop variable after the loop', `for n in 5 6; do gh pr view $n; done; gh ${M} $n -R o/r`, 'o/r#6', ...H);
check('a clone per value', `for d in ${clone}; do cd $d && gh ${M} 5; done`, 'o/r#5', ...H);
check('a `~` in a URL or a repo of the list stays unknown', `for u in https://github.com/o/r/pull/5~1; do gh ${M} $u; done; for r in o/r~1; do gh ${M} 6 -R $r; done`, '! !', ...H);
check('a counted loop: only while it runs', `for ((n=5; n<8; n++)); do gh ${M} $n -R o/r; done`, '!', ...H);
check('a while loop that counts', `n=5; while [ $n -lt 8 ]; do gh ${M} $n -R o/r; n=$((n+1)); done`, '!', ...H);
check('... with ((n++))', `n=5; while [ $n -lt 8 ]; do gh ${M} $n -R o/r; ((n++)); done`, '!', ...H);
check('a list that is read', `n=3; while read -r n; do gh ${M} $n -R o/r; done < list`, '!', ...H);
check('a value by branch', `if [ -f x ]; then N=5; else N=6; fi; gh ${M} $N -R o/r`, '!', ...H);
check('a value one branch changes', `N=5; if [ -f x ]; then N=6; fi; gh ${M} $N -R o/r`, '!', ...H);
check('a value behind a test', `N=5; [ -f x ] && N=6; gh ${M} $N -R o/r`, '!', ...H);
check('control: the same value on both ways', `N=5; if [ -f x ]; then N=5; fi; gh ${M} $N -R o/r`, 'o/r#5', ...H);
check('control: a merge inside the branch', `N=5; if gh pr checks $N -R o/r; then gh ${M} $N -R o/r; else echo no; fi`, 'o/r#5', ...H);
check('control: a value set behind a cd', `cd ${clone} && N=5 && gh ${M} $N`, 'o/r#5', ...H);
check('popd: back in the clone it came from', `pushd ${clone} && git pull; popd; gh ${M} 5`, 'o/home#5', ...H);
check('a popd without its pushd: said, not guessed', `popd; gh ${M} 5`, '?', ...H);
check('PowerShell: @( )', `foreach ($n in @(5,6)) { gh ${M} $n -R o/r }`, 'o/r#5 o/r#6', ...P);
check('PowerShell: a list in a variable', `$prs = @(5, 6); foreach ($n in $prs) { gh ${M} $n -R o/r }`, 'o/r#5 o/r#6', ...P);
check('PowerShell: a range', `foreach ($n in 5..6) { gh ${M} $n -R o/r }`, 'o/r#5 o/r#6', ...P);
check('PowerShell: a list from a program', `foreach ($n in (gh pr list --limit 9)) { gh ${M} $n -R o/r }`, '!', ...P);
check('PowerShell: the loop ends at its brace', `foreach ($n in 1,2) { gh pr view $n -R o/r }; $n = 7; gh ${M} $n -R o/r`, 'o/r#7', ...P);
check('PowerShell: a value by branch', `if ($a) { $n = 5 } else { $n = 6 }; gh ${M} $n -R o/r`, '!', ...P);
check('PowerShell: names have no case', `$PR = 5; gh ${M} $pr -R o/r`, 'o/r#5', ...P);
// second Windows review of #1231: the walk took the last value it read, the shell merges another PR, nothing was said
for (const [name, line] of Object.entries({
  'behind && that may not run': `n=5; false && n=1; gh ${M} $n`,
  'behind a program and &&': `n=5; grep -q x f && n=1; gh ${M} $n`, 'behind ||': `n=5; true || n=1; gh ${M} $n`,
  'in a pipe stage': `n=5; echo x | n=1; gh ${M} $n`, 'in the first pipe stage': `n=5; n=1 | cat; gh ${M} $n`, 'in the background': `n=5; n=1 & gh ${M} $n`,
  'let': `n=4; let n=n+1; gh ${M} $n`, 'let in quotes': `n=4; let "n = n + 1"; gh ${M} $n`, '(( ))': `n=4; (( n = n + 1 )); gh ${M} $n`, '((n++))': `n=4; ((n++)); gh ${M} $n`,
  '$(( ))': `n=4; echo $((n+=1)); gh ${M} $n`, 'printf -v': `n=1; printf -v n %s 5; gh ${M} $n`, 'eval': `n=1; eval n=5; gh ${M} $n`, 'eval in quotes': `n=1; eval "n=5"; gh ${M} $n`,
  'a function': `f() { n=5; }; n=1; f; gh ${M} $n`, 'a function by its word': `function f { n=5; }; n=1; f; gh ${M} $n`,
  'a loop value a function changes': `f() { n=9; }; for n in 5 6; do f; gh ${M} $n; done`,
  'source': `n=1; source <(echo n=5); gh ${M} $n`, 'the dot': `n=1; . ./v.sh; gh ${M} $n`, 'a here-string': `n=1; read n <<< 5; gh ${M} $n`,
  'mapfile': `n=1; mapfile -t n < f; gh ${M} $n`, 'an array': `n=1; n[0]=5; gh ${M} $n`, 'a default that is set': `n=; echo \${n:=5}; gh ${M} $n`,
  'declare -n': `n=1; declare -n x=n; x=5; gh ${M} $n`, 'declare -i': `n=4; declare -i n+=1; gh ${M} $n`, 'n+=': `n=1; n+=2; gh ${M} $n`,
  'a group behind &&': `n=5; false && { echo a; n=1; }; gh ${M} $n`, 'a group in a pipe': `n=5; { n=1; } | cat; gh ${M} $n`,
  'a loop in a pipe': `n=1; for n in 5 6; do echo $n; done | cat; gh ${M} $n`, 'an if in a pipe': `n=5; if t; then n=1; else n=1; fi | cat; gh ${M} $n`,
  'let in a loop body': `n=5; for i in 1 2; do gh ${M} $n; let n=n+1; done`, 'eval in a loop body': `n=5; for i in 1 2; do gh ${M} $n; eval "n=$i"; done`,
})) check(`only while it runs: ${name}`, `${line} -R o/r`.replace(/(; done|)( -R o\/r)$/, (all, d, r) => (d ? all.replace(/^; done/, '; done #') : r)), '!', ...H);
for (const [name, line] of Object.entries({
  '$n += 1': '$n = 4; $n += 1', '$n ++': '$n = 4; $n ++', '$n++': '$n = 4; $n++', 'Set-Variable': '$n = 1; Set-Variable -Name n -Value 5', 'sv': '$n = 1; sv n 5',
  'two at once': '$n = 1; $a, $n = 3, 5', '-OutVariable': '$n = 1; echo 5 -OutVariable n', 'iex': "$n = 1; iex '$n = 5'",
  'dot-sourced': '$n = 1; . ./v.ps1', '&&': '$n = 5; x && $n = 1', '$script:': '$n = 1; if ($a) { $script:n = 5 }',
})) check(`PowerShell, only while it runs: ${name}`, `${line}; gh ${M} $n -R o/r`, '!', ...P);
check('PowerShell: a counter in a block', `$n = 5; while ($n -lt 7) { gh ${M} $n -R o/r; $n += 1 }`, '!', ...P);
// controls: what stays known
check('a value in front of the call is not yet its own', `n=5; n=1 gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('... and unknown without one before', `NO_SUCH_VARIABLE_HERE=1 gh ${M} $NO_SUCH_VARIABLE_HERE -R o/r`, '!', ...H);
check('control: a chain that sets and merges', `cd ${clone} && n=5 && gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('control: set again behind an eval', `eval "$(x)"; n=5; gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('control: a number behind a file read in', `source ~/.zshrc; gh ${M} 5`, 'o/home#5', ...H);
check('control: a function beside a value set once', `f() { echo "$1"; }; n=5; f a; gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('control: another name changes', `n=5; i=1; let i=i+1; ((i++)); printf -v s %s x; gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('control: a pipe behind the call', `n=5; gh ${M} $n -R o/r 2>&1 | tail -1`, 'o/r#5', ...H);
check('control: a loop in a pipe that merges', `for n in 5 6; do gh ${M} $n -R o/r; done | tee log`, 'o/r#5 o/r#6', ...H);
check('control: a group', `{ n=5; gh ${M} $n -R o/r; }`, 'o/r#5', ...H);
check('control: unset GH_REPO', `GH_REPO=o/x; unset GH_REPO; gh ${M} 5`, 'o/home#5', ...H);
check('control: a here-string a shell runs', `bash <<< "gh ${M} 5 -R o/r"`, 'o/r#5', ...H);
check('control: PowerShell, another name changes', `$n = 5; $i = 1; $i += 1; gh ${M} $n -R o/r`, 'o/r#5', ...P);
for (const f of ['-sR o/r', '-dR o/r', '-sdR o/r', '-dRo/r']) check(`the repo flag in a bundle: ${f}`, `gh ${M} 5 ${f}`, 'o/r#5', ...H);
check('a loop name that is no name', `for [ in 5; do gh ${M} $n -R o/r; done`, '!', ...H);
// Windows review of feeeb33b: PowerShell runs these blocks elsewhere, or reaches the name by another way (the gate read 1)
for (const [name, line] of Object.entries({
  'a function': `$n = 1; function f { gh ${M} $n -R o/r }; $n = 5; f`, 'a function with a parameter': `$n = 1; function f($n) { gh ${M} $n -R o/r }; f 5`,
  'a block with a parameter': `$n = 1; & { param($n) gh ${M} $n -R o/r } 5`, 'a block in a variable': `$n = 1; $s = { gh ${M} $n -R o/r }; $n = 5; & $s`,
  'two writes in one': `$n = 1; $x = $n = 5; gh ${M} $n -R o/r`, 'the variable drive': `$n = 1; Set-Item variable:n 5; gh ${M} $n -R o/r`,
  'a reference': `$n = 1; $r = [ref]$n; $r.Value = 5; gh ${M} $n -R o/r`,
  'a value by branch': `$n = if ($x) {1} else {5}; gh ${M} $n -R o/r`, 'an entry of a list': `$a = 5,6; gh ${M} $a[1] -R o/r`, 'an entry by name': `$p = @{n=5}; gh ${M} $p.n -R o/r`,
})) check(`PowerShell, only while it runs: ${name}`, line, '!', ...P);
check('PowerShell: a cast is an assignment', `$n = 1; [int]$n = 5; gh ${M} $n -R o/r`, 'o/r#5', ...P);
check('PowerShell: a write in the words of a call', `$n = 1; Write-Host ($n = 5); gh ${M} $n -R o/r`, 'o/r#5', ...P);
check('PowerShell: $env:n is another variable than $n', `$n = 5; $env:n = 1; gh ${M} $n -R o/r`, 'o/r#5', ...P);
check('PowerShell: ... and read as such', `$n = 1; $env:n = 5; gh ${M} $env:n -R o/r`, 'o/r#5', ...P);
check('PowerShell: GH_REPO', `$env:GH_REPO = 'o/x'; gh ${M} 5`, 'o/x#5', ...P);
check('PowerShell: a number behind a block', `$s = { x }; foreach ($n in 5,6) { y }; gh ${M} 7 -R o/r`, 'o/r#7', ...P);
// a text that is run: what the double quotes fill in is filled in first, a child shell knows exported names only
check('eval behind a value of its own', `n=1; n=5 eval 'gh ${M} $n -R o/r'`, 'o/r#5', ...H);
check('... in double quotes', `n=1; n=5 eval "gh ${M} $n -R o/r"`, 'o/r#1', ...H);
check('bash -c in double quotes behind a value of its own', `n=7; n=5 bash -c "gh ${M} $n -R o/r"`, 'o/r#7', ...H);
check('bash -c in single quotes: the name is not exported', `n=5; bash -c 'gh ${M} $n -R o/r'`, '!', ...H);
check('... exported', `export n=5; bash -c 'gh ${M} $n -R o/r'`, 'o/r#5', ...H);
check('... with the value between the quotes', `n=5; bash -c 'gh ${M} '"$n"' -R o/r'`, 'o/r#5', ...H);
check('a trap runs later', `n=1; trap 'gh ${M} $n -R o/r' EXIT; n=5`, '!', ...H);
check('a value set only behind a test', `grep -q x f && n=1; gh ${M} $n -R o/r`, '!', ...H);
check('... used inside the chain', `n=1; cd ${clone} && n=5 && gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('... or behind ||', `true || n=1; gh ${M} $n -R o/r`, '!', ...H);
check('a text that cannot be taken apart is said', `echo "open; gh ${M} $n`, '!', ...H);

// fourth review (cd189023): a write that stands where the walk reads no assignment takes the name out of the whole command
for (const [name, line] of Object.entries({
  'a trap between the commands': `n=1; trap 'n=5' DEBUG; gh ${M} $n`, 'a trap on an error': `n=1; trap 'n=5' ERR; false; gh ${M} $n`,
  '$[ ]': `n=1; : $[n=5]; gh ${M} $n`, '$[ ] with blanks': `n=1; : $[ n = 5 ]; gh ${M} $n`, 'a subscript': `n=1; a[n=5]=x; gh ${M} $n`,
  'a subscript that is read': `n=1; : \${a[n=5]}; gh ${M} $n`, 'an offset': `n=1; x=abc; : \${x:n=5:1}; gh ${M} $n`,
  '[[ ]] with a number test': `n=1; [[ n=5 -eq 5 ]]; gh ${M} $n`, 'a text that is counted later': `n=1; x='n=5'; ((x)); gh ${M} $n`,
  'declare -i of another name': `n=1; declare -i x='n=5'; gh ${M} $n`, 'a name put together': `n=1; x=n; read "$x" <<< 5; gh ${M} $n`,
  '... by printf -v': `n=1; x=n; printf -v "$x" %s 5; gh ${M} $n`, 'a file number': `n=1; exec {n}>&1; gh ${M} $n`,
  'a counting loop of another name': `n=1; for ((i=0; n=5, i<1; i++)); do :; done; gh ${M} $n`, 'a heredoc that counts': `n=1; cat <<E\n$((n=5))\nE\ngh ${M} $n`,
  'a heredoc that sets': `n=; cat <<E\n\${n:=5}\nE\ngh ${M} $n`,
  'a set again behind it': `n=1; trap 'n=5' DEBUG; n=7; gh ${M} $n`,
})) check(`only while it runs: ${name}`, `${line} -R o/r`, '!', ...H);
check('a case branch inside $( )', `n=8; n=$(case $n in 5) n=7;; *) n=7 gh ${M} $n -R o/r;; esac; echo 8); gh ${M} $n -R o/r`, '!', ...H);
for (const [name, line] of Object.entries({
  'the variable object': '$n = 1; (Get-Variable n).Value = 5', '... kept': '$n = 1; $v = Get-Variable n; $v.Value = 5', '... its name in quotes': "$n = 1; (Get-Variable 'n').Value = 5",
  '... its name in a variable': "$n = 1; $k = 'n'; (Get-Variable $k).Value = 5", 'gv': '$n = 1; (gv n).Value = 5', '-PipelineVariable': '$n = 1; 5 | % { $_ } -PipelineVariable n | Out-Null',
  'the provider path': "$n = 1; Set-Content 'variable:n' 5", 'a parameter with a default': '$n = 1; & { param($n = 5) x }', 'set in a block too': '$n = 1; 5 | % { $n = $_ }',
})) check(`PowerShell, only while it runs: ${name}`, `${line}; gh ${M} $n -R o/r`, '!', ...P);
// controls: a block, a word or a flag that cannot touch the name costs nothing
for (const [name, line] of Object.entries({
  'Where-Object': '$n = 5; ls | Where-Object { $_.Name }', '%': '$n = 5; 1,2 | % { echo $_ }', 'Sort-Object': '$n = 5; ls | Sort-Object { $_.Length }',
  'catch': '$n = 5; try { x } catch { y }', 'a function': '$n = 5; function log($t) { echo $t }; log a', 'the name in a text': '$n = 5; Write-Host "merge n $n"', 'the flag -n': '$n = 5; git log -n 1',
})) check(`control: PowerShell, ${name}`, `${line}; gh ${M} $n -R o/r`, 'o/r#5', ...P);
check('control: the name pr', `for pr in 5 6; do echo "pr $pr"; gh ${M} $pr -R o/r --body "pr=$pr"; done`, 'o/r#5 o/r#6', ...H);
check('control: the name pr, no write of it in a text', `for pr in 5 6; do echo "pr $pr"; gh ${M} $pr -R o/r; done`, 'o/r#5 o/r#6', ...H);
check('control: PowerShell, the name pr', `foreach ($pr in 5,6) { gh ${M} $pr -R o/r }`, 'o/r#5 o/r#6', ...P);
check('control: a comparison is no write', `n=5; [[ "$n" == 5 ]]; [ "$n" = 5 ]; gh ${M} $n -R o/r`, 'o/r#5', ...H);
check('control: a trap that cleans up', `n=5; trap 'rm -f x' EXIT; gh ${M} $n -R o/r`, 'o/r#5', ...H);
// a text handed to another shell
check('PowerShell: iex', `iex 'gh ${M} 5 -R o/r'`, 'o/r#5', ...P);
check('PowerShell: iex with a value', `$n = 5; Invoke-Expression "gh ${M} $n -R o/r"`, 'o/r#5', ...P);
check('PowerShell: cmd /c', `cmd /c "gh ${M} 5 -R o/r"`, 'o/r#5', ...P);
check('powershell -Command', `powershell -NoProfile -Command "gh ${M} 5 -R o/r"`, 'o/r#5', ...H);
check('... in PowerShell', `pwsh -c 'gh ${M} 5 -R o/r'`, 'o/r#5', ...P);
check('a trap that merges', `trap 'gh ${M} 5 -R o/r' EXIT`, 'o/r#5', ...H);

// second read of #1231 at 76fe21c7: the directory was the last `cd` of the text, whatever way the command took
{
  const A = clone; const B = home;
  for (const [name, cmd] of [['cd || cd', `cd ${A} 2>/dev/null || cd ${B}; gh ${M} 5`], ['&& || cd', `cd ${A} && true || cd ${B}; gh ${M} 5`],
    ['if else', `if [ -d ${A} ]; then cd ${A}; else cd ${B}; fi; gh ${M} 5`], ['a test in front', `cd ${A}; [ -d nope ] && cd ${B}; gh ${M} 5`],
    ['case', `case x in x) cd ${A};; *) cd ${B};; esac; gh ${M} 5`], ['a function', `cd ${A}; go() { cd ${B}; }; gh ${M} 5`],
    ['a function called later', `go() { cd ${B}; }; cd ${A}; go; gh ${M} 5`], ['a pipe', `cd ${A}; cd ${B} | cat; gh ${M} 5`], ['the background', `cd ${A}; cd ${B} && sleep 0 & gh ${M} 5`],
    ['cd || cd && the call', `cd ${A} || cd ${B} && gh ${M} 5`], ['an eval', `cd ${A}; eval "cd ${B}"; gh ${M} 5`], ['a loop that moves on', `cd ${A}; for i in 1 2; do gh ${M} 5; cd ${B}; done`]]) check(`the directory differs by the way: ${name}`, cmd, '?');
  check('a function that merges, called after the cd', `cd ${A} && f() { gh ${M} 5; }; cd ${B}; f`, '?');
  check('... with its one cd behind it', `f() { gh ${M} 5; }; cd ${B}; f`, '?', false, A);
  check('control: the one cd in front of the function', `cd ${B}; f() { gh ${M} 5; }; f`, 'o/home#5', false, A);
  check('a `case` in a subshell does not end it', `cd ${B}; (cd ${A}; case x in x) :;; esac; gh ${M} 5)`, 'o/r#5');
  check('... nor does `(x)`', `cd ${B}; (cd ${A}; case x in (x) :;; (*) :;; esac; gh ${M} 5); gh ${M} 6`, 'o/r#5 o/home#6');
  check('control: cd && more, then the call', `cd ${A} && true; gh ${M} 5`, 'o/r#5');
  check('control: cd || exit', `cd ${A} || exit 1; gh ${M} 5`, 'o/r#5');
  check('control: a loop over clones', `for d in ${A} ${B}; do cd $d; gh ${M} 5; done`, 'o/r#5 o/home#5');
  check('control: a loop of subshells', `cd ${clone}/..; for d in clone home; do (cd $d && gh ${M} 5); done`, 'o/r#5 o/home#5');
  check('control: pushd and popd', `cd ${A}; pushd ${B}; gh ${M} 5; popd; gh ${M} 6`, 'o/home#5 o/r#6');
}
// ... and a text the reader could not take apart gave its first merge and said nothing of the second
check("two merges beside $'it\\'s'", `gh ${M} 1 -R o/r --body $'it\\'s'; gh ${M} 5 -R o/r`, 'o/r#1 o/r#5');
check('two merges beside a <<\\E heredoc', `cat > b.md <<\\E\ndon't\nE\ngh ${M} 1 -R o/r -F b.md\ngh ${M} 5 -R o/r -F b.md`, 'o/r#1 o/r#5');
check('two merges behind a parenthesis in quotes', `x="$(grep -c '(' f)"; gh ${M} 1 -R o/r; gh ${M} 5 -R o/r`, 'o/r#1 o/r#5');
check('two merges behind a shift', `echo $((1<<2)); gh ${M} 1 -R o/r; gh ${M} 5 -R o/r`, 'o/r#1 o/r#5');
check("a variable, and a URL in $'..'", `n=5; gh ${M} $n -R o/r --body $'it\\'s after https://github.com/o/r/pull/1'`, 'o/r#5');
check('an open quote: one call from its line', `gh ${M} 5 -R o/r --body "open`, 'o/r#5');
check('... said when the number is not in its words', `gh ${M} --squash -R o/r --body "after https://github.com/o/r/pull/1`, 'o/r#1 ?');
check('an open quote and two calls: held', `gh ${M} 1 -R o/r; gh ${M} 5 -R o/r --body "open`, '!');
check('an open quote and a variable: held, no URL taken for it', `n=5; gh ${M} $n -R o/r --body "after https://github.com/o/r/pull/1`, '!');
// ... and plain commands were held because a text names the variable
for (const [name, cmd] of [['echo', 'n=5; echo "n=$n";'], ['a trap on the line', `T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; n=5;`], ['awk', `n=5; awk '{n=$1}' f;`],
  ['node', 'n=5; node -e "const n=7";'], ['a URL', 'n=5; curl "https://x.y/?n=5";'], ['jq', `n=5; gh pr list --limit 5 --jq '.[] | "n=" + .n';`]]) check(`a text that names the variable: ${name}`, `${cmd} gh ${M} $n -R o/r`, 'o/r#5');
check('control: a text that is evaluated', `n=5; y='n=6'; eval "$y"; gh ${M} $n -R o/r`, '!');
check('control: a text that is counted', `n=5; y='n=6'; echo "$((y))"; gh ${M} $n -R o/r`, '!');
{
  const t0 = Date.now(); targets(`cd ${clone}; for n in {1..300}; do gh ${M} $n; done`, false, T); const ms = Date.now() - t0;
  cases++; if (ms > 1500) bad++;
  console.log(`  ${ms > 1500 ? 'FAIL' : 'OK  '} 300 merges in one clone ask git once: ${ms} ms`);
}

// delta read of #1231 at 35a0fd76: a script written and run in one command was seen on a line of its own only
{
  const doc = `cat > m.sh <<'E'\ngh ${M} 5 -R o/r --merge\nE\n`;
  for (const run of ['bash m.sh', 'chmod +x m.sh && ./m.sh', 'chmod +x m.sh && bash m.sh', 'chmod +x m.sh; bash m.sh', 'cd . && bash m.sh 2>&1 | tail -5', '[ -f m.sh ] && sh m.sh', 'true && source ./m.sh',
    '( bash m.sh )', '/bin/bash m.sh', 'S=m.sh; bash $S', 'bash -x -o pipefail m.sh', 'timeout 60 ./m.sh', 'A=1 ./m.sh', 'if true; then ./m.sh; fi', 'x=$(bash m.sh)', 'bash -c "./m.sh"', 'nice -n 19 bash ./m.sh > log', 'bash < m.sh', 'bash -s < m.sh', 'cat m.sh | bash', 'for s in m.sh; do bash $s; done', 'env -C . ./m.sh', 'sudo -u x ./m.sh', 'timeout 30s env A=1 ./m.sh']) check(`a script written and run: ${run}`, doc + run, 'o/r#5');
  check('... on the line that writes it', `cat > m.sh <<'E' && bash m.sh\ngh ${M} 5 -R o/r\nE`, 'o/r#5');
  for (const no of ['cat m.sh', 'git add m.sh && git commit -m x', 'bash other.sh', 'bash gen.sh > m.sh', 'bash run.sh m.sh', 'chmod +x m.sh', 'S=m.sh; cat $S', 'env -C .. git commit -F ../m.sh', 'timeout 30 cat m.sh', 'command cat m.sh', 'sudo cp m.sh /x', 'env GH_DEBUG= gh pr comment 5 --body-file m.sh', 'gh pr comment 5 --body-file=m.sh; bash "$X"']) check(`control: written, not run: ${no}`, doc + no, '');
  check('builtin cd', `cd ${clone}; builtin cd ${home}; gh ${M} 5`, 'o/home#5');
  check('command cd: bash moves, zsh does not', `cd ${clone} && command cd ${home} && gh ${M} 5`, '?');
  check('a script written to a name in a variable', `F=$(mktemp); cat > "$F" <<'E'\ngh ${M} 5 -R o/r\nE\nbash \${F}`, 'o/r#5');
  check('a test over two lines evaluates', `n=5; y='n=6'; [[ a == a &&\n y -eq 6 ]]; gh ${M} $n -R o/r`, '!');
  for (const go of [`go() { case "$1" in a) cd ${clone};; b) cd ${home};; esac; }`, `# don't stop\ngo() { cd ${home}; }; echo 'x'`, `go() {\n# a } here\ncd ${home}\n}`, `go() { x="$(echo '}')"; cd ${home}; }`, `go() { x=\${1%\\}}; cd ${home}; }`,
    'go() { echo "+ $*"; "$@"; }', 'go() { eval "$1"; }', 'function go { :; }']) check(`a function in front of the cd leaves the directory unknown: ${go.slice(0, 34).replace(/\n/g, ' ')}`, `${go}; cd ${clone}; go b cd ${home}; gh ${M} 5`, '?');
  check('a function in quoted `$( )` that merges after its cd', `echo "$(f() { gh ${M} 5; }; cd ${home}; f)"`, '?', false, clone);
  check('control: a test beside an echo of the name', `n=5; [ $n -eq 5 ] && echo "n=$n"; gh ${M} $n -R o/r`, 'o/r#5');
  check('control: ... and [[ ]]', `n=5; [[ $n == 5 ]] && echo "n=$n"; gh ${M} $n -R o/r`, 'o/r#5');
}

// leftovers of the reviews of #1231: what the last three reads named and did not block on
{
  const G = `gh ${M} 5 -R o/r --merge`;
  // a script written by something else than a heredoc, and run in the same command
  for (const [c, want] of [[`printf '%s\\n' '${G}' > m.sh; bash m.sh`, 'o/r#5'], [`echo '${G}' > m.sh && bash m.sh`, 'o/r#5'], [`echo "${G}" >m.sh; . ./m.sh`, 'o/r#5'], [`echo '${G}' | tee m.sh; bash m.sh`, 'o/r#5'],
    [`echo '${G}' | sudo tee -a m.sh >/dev/null; chmod +x m.sh; ./m.sh`, 'o/r#5'], [`echo -e '#!/bin/bash\\n${G}' > m.sh; bash m.sh`, 'o/r#5'], [`printf '#!/bin/sh\\ngh ${M} %s -R %s\\n' 5 o/r > m.sh && sh m.sh`, 'o/r#5'],
    [`n=5; echo "gh ${M} $n -R o/r" > m.sh; bash m.sh`, 'o/r#5'], [`n=5; echo 'gh ${M} $n -R o/r' > m.sh; bash m.sh`, '!'], [`T='${G}'; echo "$T" > m.sh; bash m.sh`, 'o/r#5'], [`{ echo '#!/bin/sh'; echo '${G}'; } > m.sh; sh m.sh`, 'o/r#5'],
    [`python3 -c "open('m.sh','w').write('${G}')"; bash m.sh`, '?'], [`node -e "require('fs').writeFileSync('m.sh','${G}')" && bash m.sh`, '?']]) check(`written and run: ${c}`, c, want, ...H);
  for (const c of [`echo '${G}' > m.sh; cat m.sh`, `echo '${G}' >> notes.md; bash other.sh`, `echo '${G}'; bash m.sh`, `printf '%s' '${G}' | tee log.txt; cat log.txt`, `echo '${G}' | grep merge > out.txt; bash other.sh`]) check(`control: written, not run: ${c}`, c, '', ...H);
  for (const [c, want] of [[`Set-Content m.ps1 '${G}'; & .\\m.ps1`, 'o/r#5'], [`'${G}' | Out-File m.ps1; . .\\m.ps1`, 'o/r#5'], [`Add-Content -Path m.ps1 -Value '${G}'; powershell -File m.ps1`, 'o/r#5'], [`@'\n${G}\n'@ | Set-Content m.ps1\npwsh -File m.ps1`, 'o/r#5'],
    [`Set-Content m.bat '${G}'; & .\\m.bat`, 'o/r#5'], [`Set-Content m.cmd '${G}'; cmd /c m.cmd`, 'o/r#5'], [`'${G}' > m.ps1; .\\m.ps1`, 'o/r#5'], [`$f='m.ps1'; Set-Content $f '${G}'; & $f`, 'o/r#5'], [`Set-Content m.ps1 '${G}'; Get-Content m.ps1 -Raw | iex`, 'o/r#5'],
    [`[IO.File]::WriteAllText('m.ps1','${G}'); & .\\m.ps1`, 'o/r#5']]) check(`PowerShell, written and run: ${c.replace(/\n/g, ' ')}`, c, want, ...P);
  for (const c of [`Set-Content m.ps1 '${G}'; Get-Content m.ps1`, `Set-Content m.md '${G}'; & .\\other.ps1`]) check(`PowerShell control: written, not run: ${c}`, c, '', ...P);
  // rare starts of a written script; a shell with a script of its own, a file named after one
  const doc = `cat > m.sh <<'E'\n${G}\nE\n`;
  for (const run of ['timeout $T ./m.sh', 'timeout 1.5m ./m.sh', 'timeout --signal KILL 60 ./m.sh', 'timeout -k 5 60 ./m.sh', 'bash <m.sh', 'cat m.sh 2>/dev/null | bash', 'cat m.sh | sed s/a/b/ | bash -s', 'exec -a x ./m.sh', 'time -p ./m.sh', 'caffeinate -s ./m.sh']) check(`a script written and run: ${run}`, doc + run, 'o/r#5');
  for (const no of ['timeout $T cat m.sh', 'timeout --signal KILL 60 cat m.sh']) check(`control: written, not run: ${no}`, doc + no, '');
  check('held as at the base: a document named after a shell', `cat > notes/bash.md <<'E'\n${G}\nE`, 'o/r#5');
  // a script of its own may run what it is handed; only the file says so. A heredoc or a file is read as at the base; what the base
  // did not see (`echo ... | bash run.sh`) is named (reviews of #1287)
  for (const c of [`cat <<'E' | bash lint.sh\n${G}\nE`, `bash lint.sh <<'E'\n${G}\nE`, `sh -x ./run.sh a <<'E'\n${G}\nE`, `${doc}cat m.sh | bash run.sh`, `${doc}bash run.sh < m.sh`,
    `echo '${G}' | bash run.sh`, `printf '%s\\n' '${G}' | cat | bash run.sh`, `echo '${G}' > m.sh; bash run.sh < m.sh`]) check(`handed to a script of its own: ${c.replace(/\n/g, ' ')}`, c, /^(?:echo|printf).*\| bash/.test(c) ? '?' : 'o/r#5', ...H);
  for (const c of [`bash lint.sh <<'E'\nwe merge later\nE`, `gh ${M} 5 -R o/r | bash lint.sh`, `echo done | bash run.sh`, `bash lint.sh; cat > a.md <<'E'\n${G}\nE`]) check(`control: nothing handed over: ${c.replace(/\n/g, ' ')}`, c, c.startsWith('gh') ? 'o/r#5' : '', ...H);
  for (const [c, want] of [[`(Get-Content m.ps1) -replace ' 5 ', ' 6 ' | Set-Content m.ps1`, '?'], [`(gc b.ps1) -replace 'a', 'b' | Set-Content b.ps1`, 'o/r#5'], [`Add-Content m.ps1 'echo done'`, 'o/r#5']])
    check(`PowerShell, written, then: ${c}`, `Set-Content m.ps1 '${G}'; ${c}; & .\\m.ps1`, want, ...P);
  for (const c of [`bash <<'E'\n${G}\nE`, `sudo bash -s x <<'E'\n${G}\nE`, `ssh h "bash -s" <<'E'\n${G}\nE`, `cat <<'E' | sudo /bin/sh\n${G}\nE`, `bash -o pipefail - <<'E'\n${G}\nE`, `bash <<'E' | tail -3\n${G}\nE`]) check(`a heredoc fed to a shell: ${c.split('\n')[0]}`, c, 'o/r#5');
  // unknown = read (review at ea9e2eff): a text falls out only when the call surely does not run it. Each of these merges in bash.
  for (const c of ['(bash) <<E', '(cd . && bash) <<E', '(cd .; bash -s) <<E', 'cat <<E | while read -r l; do echo "$l"; done | bash', 'cat <<E | { cat; } | bash', 'cat <<E | (cat) | bash', 'cat <<E | if true; then cat; fi | bash',
    'cat <<E | for i in 1; do cat; done | bash', 'bash --rcfile x <<E', 'bash --init-file x -s <<E', 'zsh --emulate sh <<E', 'bash --norc <<E', 'bash /dev/fd/0 <<E', 'bash /dev/stdin <<E', 'bash -c bash <<E', 'sh -c sh <<E', "bash -c 'source /dev/stdin' <<E", "bash -c '. /dev/stdin' <<E",
    `bash -c '$(cat)' <<E`, `bash -c 'eval "$(cat)"' <<E`, 'bash -c -x bash <<E', "bash -c 'cd . && exec bash' <<E", 'bash with.sh bash <<E']) check(`a heredoc some shell runs: ${c}`, `${c.replace('<<E', "<<'E'")}\n${G}\nE`, 'o/r#5');
  for (const c of ['bash -c bash < m.sh', 'bash --rcfile x < m.sh', 'cat m.sh | bash /dev/fd/0', 'cat m.sh | bash -c bash', "bash -c 'cat > y; bash y' < m.sh", 'xargs -0 bash -c < m.sh']) check(`a script written and run: ${c}`, doc + c, 'o/r#5');
  // held at the base and lost by a list of what runs its input, by a split into lines, by counting printed words (review at 8841b6a7)
  for (const c of ["xargs -I% sh -c '%' <<E", 'xargs -I% bash -c % <<E', 'xargs -I CMD sh -c CMD <<E', "bash -c 'wc -l' <<E", "cat <<E | bash -c 'grep merge'"]) check(`a -c text is not judged: ${c}`, `${c.replace('<<E', "<<'E'")}\n${G}\nE`, 'o/r#5');
  // the fourth read, at 45ce32fd: `bash log.sh` elsewhere on the line took the hold away; a `$( )` with a blank had no end
  for (const c of ["ssh host <<'E' | bash log.sh", ". /dev/stdin <<'E' | bash log.sh", "$SHELL <<'E' | bash log.sh", "while read -r l; do eval \"$l\"; done <<'E' | bash log.sh", "BASH_ENV=/dev/stdin bash run.sh <<'E'"]) check(`another call on the line runs it: ${c}`, `${c}\n${G}\nE`, 'o/r#5');
  for (const c of ['stdbuf -oL ./m.sh | bash log.sh', 'setsid ./m.sh | bash log.sh', '$BASH m.sh | bash log.sh', 'bash log.sh < m.sh; stdbuf -oL ./m.sh']) check(`another call runs the file: ${c}`, doc + c, 'o/r#5');
  check('the text goes into a second file on the line', `date 2>/dev/null | bash log.sh; cat > m.sh <<'E'\n${G}\nE\nbash m.sh`, 'o/r#5');
  for (const c of ['cat > notes-$(date +%s).md', 'cat >> $(git rev-parse --show-toplevel)/n.md', 'git commit -F - --author "$(git config user.name)"', 'gh pr comment 5 --body-file - -R $(echo o/r)']) check(`a $( ) with a blank beside a heredoc: ${c}`, `${c} <<'E'\nready to merge\nE\n${G}`, 'o/r#5');
  check('a $( ) with a blank behind a written file', `echo '${G}' > m.sh; cat m.sh | grep $(echo a b); true`, '');
  // the fifth read, at 274a48d9: a rule that knows more took the number, the directory or the hold of the line away
  check('a written script, its repo in a URL behind it', `cat > m.sh <<'E'\ngh ${M} 5 --merge\nE\nbash m.sh; gh pr view https://github.com/o/r/pull/5`, 'o/r#5', false, T);
  held('a written script beside a call whose repo is known only while it runs', `cat > m.sh <<'E'\ngh ${M} 7 -R a/b\nE\nbash m.sh\nr=$(echo x/y); gh pr view 5 -R o/r; gh ${M} 5 -R $r --merge`);
  for (const c of ["echo 'calls judge() if set' >> notes.md", "git commit -m 'fix: read() for each line'", 'f() if true; then echo hi; fi']) check(`a cd behind a text with () in it: ${c}`, `${c}\ncd ../home && gh ${M} 5 --merge`, 'o/home#5', false, T + '/home');
  for (const c of ['$PY tool.py GH_REPO', '$RUN GH_REPO=o/r x', 'printf "$fmt" GH_REPO']) check(`GH_REPO behind a program in a variable: ${c}`, `export GH_REPO=o/r; ${c}; gh ${M} 5 --merge`, 'o/r#5');
  for (const c of ['Get-Variable *', 'Set-Variable -Name $k -Value 1', "$ExecutionContext.InvokeCommand.InvokeScript('echo $env:GH_REPO')"]) check(`PowerShell, GH_REPO beside a name nobody knows: ${c}`, `$env:GH_REPO='o/r'; ${c}; gh ${M} 5 --merge`, 'o/r#5', true);
  // the sixth read, at 1627cb70: a printf that has no place for its value never ended
  for (const [c, want] of [["printf '%%s\\n' x", 'o/r#7'], [`printf '%%s\\ngh ${M} 5 -R o/r\\n' x`, 'o/r#7 o/r#5'], [`printf 'gh ${M} %d -R o/r # %%s\\n' 5 6`, 'o/r#7 o/r#5 o/r#6']]) check(`a written printf with %% in it: ${c}`, `${c} > m.sh; bash m.sh; gh ${M} 7 -R o/r`, want);
  {   // a second reading that would run for minutes stops by itself: the first answer stays, the command is held
    const many = (n) => Array(n).fill('a').join(' ');
    for (const [name, c] of [['a printf with 2000 values', `printf 'gh ${M} 5 # %s' ${many(2000)} > m.sh; bash m.sh; gh ${M} 7 -R o/r`],
      ['a printf that writes a printf', `printf 'printf "%s gh ${M} 5" ${many(100)} > n.sh; bash n.sh\\n' ${many(100)} > m.sh; bash m.sh; gh ${M} 7 -R o/r`]]) {
      const t0 = Date.now(); const got = targets(c, false, T); const ms = Date.now() - t0; const good = ms < 5000 && got.some((t) => t.nr === '7');
      cases++; if (!good) bad++; console.log(`  ${good ? 'OK  ' : 'FAIL'} ${name}: the line's own merge is read, in ${ms} ms`);
    }
    held('... and more values than are worked out hold', `printf 'gh ${M} 5 # %s' ${many(2000)} > m.sh; bash m.sh`);
  }
  // the third read, at 15e1a55d: a shell in a word without a blank, an option's value taken for a script
  for (const c of ['ssh h "cat|bash" <<E', 'ssh h "cd&&bash" <<E', "ssh h '(bash)' <<E", 'eval "cat|bash" <<E', "eval 'true;bash' <<E", 'bash -oe pipefail <<E', 'su -s /bin/bash deploy <<E', 'ssh h "bash run.sh" <<E', 'docker run -i --entrypoint bash ubuntu <<E', 'ln -s /dev/stdin in; bash in <<E'])
    check(`held as before: ${c}`, `${c.replace('<<E', "<<'E'")}\n${G}\nE`, 'o/r#5');
  check('a shell with its own script in front of one that runs the file', `${doc}cat m.sh | bash lint.sh\ncat m.sh |\nbash`, 'o/r#5');
  for (const c of [`cd "$GONE"; gh ${M} 7 --merge; echo "gh ${M} done $(date)"; gh pr view 7 -R o/r`, `gh help ${M}; cd "$GONE"; gh ${M} 7 --merge; gh pr view 7 -R o/r`, `cd "$GONE"; gh ${M} 7 --merge -t "x $(whoami)"; command echo gh ${M} ok; gh pr view 7 -R o/r`]) check(`a printed word is no second call: ${c}`, c, 'o/r#7');
  for (const c of ['cat m.sh |\nbash', "trap 'cat m.sh | bash' EXIT", 'su me -c "cat m.sh | bash"', 'flock l sh -c "cat m.sh | bash"', "bash -c 'cat > r; chmod +x r; ./r' < m.sh", "xargs -I% sh -c '%' < m.sh"]) check(`written and run: ${c.replace(/\n/g, ' ')}`, doc + c, 'o/r#5');
  for (const c of [`cd "$GONE"; gh ${M} 7 --merge || echo pr merge failed; gh pr view 7 -R o/r`, `cd "$GONE" && gh ${M} 7 --merge && echo gh ${M} ok; gh pr view 7 -R o/r`, `gh ${M} --help; cd "$GONE"; gh ${M} 7 --merge; gh pr view 7 -R o/r`, `cd "$GONE"; bash -c 'gh ${M} 7 --merge'; gh pr view 7 -R o/r`]) check(`a printed word is no second call: ${c}`, c, 'o/r#7');
  for (const c of [`printf 'gh ${M} \\065 -R o/r' > m.sh; bash m.sh`, `printf 'gh ${M} %.1s -R o/r' 57 > m.sh; bash m.sh`]) check(`a printf this reader does not work out: ${c}`, c, '?', ...H);
  check('PowerShell, a printed value kept under a name', `$n=6; echo 5 -OutV n; gh ${M} $n -R o/r`, '!', true);
  for (const c of ['cat <<E > out/sh/a.md']) check(`control: surely not run: ${c}`, `${c.replace('<<E', "<<'E'")}\n${G}\nE`, '');
  for (const c of ['bash "$S/lint.sh" <<E', '(bash lint.sh) <<E', 'bash --norc ./lint.sh --x <<E']) check(`a script of its own, read as at the base: ${c}`, `${c.replace('<<E', "<<'E'")}\n${G}\nE`, 'o/r#5');
  // PowerShell: a name that leaves the scope of InvokeScript, a block comment that ends in front of code
  for (const c of [`'$global:n=5'`, `'$script:n = 5'`, `'Set-Variable n 5 -Scope Global'`, `'sv n 5 -Scope 1'`, `"\`$global:n=5"`, `'$n=5', $false, 'None', $null, $null`]) held(`PowerShell, InvokeScript leaves its scope: ${c}`, `$n=6; $ExecutionContext.InvokeCommand.InvokeScript(${c}); gh ${M} $n -R o/r`, true);
  check('PowerShell, code behind a closed block comment', `$n=6\n<# a\n #> sv n 5\ngh ${M} $n -R o/r`, '!', true);
  check('PowerShell: a name inside a block comment sets nothing', `$n=5\n<# n is\n the n #>\ngh ${M} $n -R o/r`, 'o/r#5', true);
  // what sed or another filter makes of the text is not read: named, never the number written first
  for (const c of [`echo '${G}' | sed 's/5/6/' > m.sh; bash m.sh`, `echo '${G}' | sed 's/5/6/' | tee m.sh; bash m.sh`, `echo '${G}' > m.sh; sed -i 's/5/6/' m.sh; bash m.sh`, `printf '%s' '${G}' | tr 5 6 > m.sh && sh m.sh`]) check(`written and changed: ${c}`, c, '?', ...H);
  check('control: another file is edited', `echo '${G}' > m.sh; sed -i 's/5/6/' b.txt; bash m.sh`, 'o/r#5', ...H);
  // the writer of a name behind a variable or \`command -p\`
  for (const c of ['o=-v; printf $o n 5', 'c=read; $c n <<< 5', 'command -p read n <<< 5', 'e=eval; $e n=5', 'd=declare; $d n=5', 'e=eval; $e "x=1; n=5"']) held(`a hidden writer of the number: ${c}`, `n=1; ${c}; gh ${M} $n -R o/r`);
  // the (( )) stands inside the quotes of `-c`, and the word may be put together from several quotes (random program, seed 22)
  for (const c of [`bash -c 'y="n=5"; ((y)); X'`, `bash -c 'y='n=5'; ((y)); X'`, `eval 'y='n=5'; ((y)); X'`]) held(`arithmetic inside a quoted command: ${c}`, `n=6 ${c.replace('X', `gh ${M} $n -R o/r`)}`);
  // the repo of a call inside a cut `$( )` is not the repo of the one behind it (random program, seed 201)
  check('a second call in a case inside $( )', `n=8; echo "$(case $n in 5) gh ${M} \${n} -R o/r;; *) :;; esac)"; for n in 6 7; do cd ../cb; done; gh ${M} 5`, 'o/r#5');
  // ... but a word that is printed or stands in a comment is no second call (delta read at 2d7ddd47: both forms are written every day)
  for (const c of [`gh ${M} 7 --merge; echo "gh ${M} rc=$?"; gh pr view 7 -R o/r --json state`, `gh ${M} 7 --merge && echo "${M} done"; gh pr view 7 -R o/r --json state`, `# gh ${M} it\ngh ${M} 7 --merge; gh pr view 7 -R o/r`, `gh ${M} 7 --merge --subject "${M} of x"; gh pr view 7 -R o/r`, `gh ${M} 7 --merge; echo '${M} $(x)'; gh pr view 7 -R o/r`]) check(`the repo beside the number counts: ${c.replace(/\n/g, ' ').slice(0, 70)}`, `cd "$WT_GONE" && ${c}`.replace(/^(cd "\$WT_GONE" && )(# [^\n]*\n)/, '$2$1'), 'o/r#7');
  check('control: quotes put together, nothing evaluated', `n=5 bash -c 'echo 'n=7'; gh ${M} $n -R o/r'`, 'o/r#5');
  for (const c of ['$PY x.py --merge', '"$G" status', 'echo n', 'gh pr view 5 --json number', 'command -v node']) check(`control: names nothing: ${c}`, `n=5; ${c}; gh ${M} $n -R o/r`, 'o/r#5');
  for (const c of ['Set-Variable -Name ([char]110) -Value 5', '$v = Get-Variable -Name ([char]110); $v.Value = 5', "Get-Variable * | % { if ($_.Name -eq [char]110) { $_.Value = 5 } }"]) held(`PowerShell, a name built at run time: ${c}`, `$n = 1; ${c}; gh ${M} $n -R o/r`, true);
  held('PowerShell, InvokeScript: a name it writes is not known outside', `$n = 5; $ExecutionContext.InvokeCommand.InvokeScript('$n = 1'); gh ${M} $n -R o/r`, true);
  for (const c of [`@'\n${G}\n'@ | iex`, `@"\ncd x\n${G}\n"@ | Invoke-Expression`, `$x=@'\n${G}\n'@\niex $x`, `$x=@'\n${G}\n'@\n$x | iex`, `'${G}' | iex`, `Write-Output '${G}' | iex`]) check(`PowerShell, a text through the pipe into iex: ${c.replace(/\n/g, ' ')}`, c, 'o/r#5', true);
  for (const c of [`@'\n${G}\n'@ | Set-Content n.md`, `$b=@'\nrun ${G}\n'@\ngh pr comment 3 --body $b`, `'${G}'; Get-Date | iex`]) check(`PowerShell control: a text nobody runs: ${c.replace(/\n/g, ' ')}`, c, '', true);
  for (const c of [`'${G}' -replace '5','6' | iex`, `'cd x','${G}' | iex`]) check(`PowerShell, a text changed in front of iex is named only: ${c}`, c, '?', true);
  check('PowerShell, InvokeScript runs a merge', `$ExecutionContext.InvokeCommand.InvokeScript('${G}')`, 'o/r#5', true);
  for (const c of ['Write-Output n', 'gh pr view 5 --json n -q .n', 'echo 6 -ov:n', 'Write-Host 6 -iv:n', 'gh pr view 6 -q .number > variable:n']) check(`PowerShell, a bare name gives the number up, as at the base: ${c}`, `$n = 5; ${c}\ngh ${M} $n -R o/r`, '!', true);
  for (const c of ['Set-Variable -Name k -Value (Get-Date)', '# n is the PR']) check(`PowerShell control: only names it: ${c}`, `$n = 5; ${c}\ngh ${M} $n -R o/r`, 'o/r#5', true);
  check('a function without braces leaves the directory unknown', `cd ${clone}; go() if true; then cd ${home}; fi; go; gh ${M} 5`, '?');
  for (const [what, c] of [['trap x', 'trap x '], ['wait', 'wait '], ['echo > m.sh', "echo 'pr merge' > m.sh; "]]) {
    const t0 = Date.now(); targets(c.repeat(what === 'echo > m.sh' ? 300 : 20000), false, T); const ms = Date.now() - t0;
    cases++; if (ms > 1500) bad++;
    console.log(`  ${ms > 1500 ? 'FAIL' : 'OK  '} many times \`${what}\`: ${ms} ms`);
  }
}

// Random programs, run by the real shell with a stand-in gh and read by targets(): an answer without a note names what the
// shell merges. Three reviews found wrong numbers by hand, form by form; this finds the next one. MERGE_FUZZ=<n>:<seed>.
{
  const [N, first] = (process.env.MERGE_FUZZ || '400:7').split(':').map(Number);
  let seed = first || 7;
  const rnd = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >> 8) % n; };
  const pick = (a) => a[rnd(a.length)]; const num = () => pick(['5', '6', '7', '8']); const v = () => pick(['n', 'n', 'n', 'm']);
  const at = (c) => path.join(T, 'fuzz', c).replace(/\\/g, '/');
  const call = () => pick([`gh ${M} $n -R o/r`, `gh ${M} "$n" -R o/r`, `gh ${M} \${n} -R o/r`, `gh ${M} $m -R o/r`, `gh ${M} $n`, `gh ${M} 5`]);
  const move = () => pick([`cd ${at('ca')}`, `cd ${at('cb')}`, 'cd ../cb', 'cd ../ca', 'cd nope', `pushd ${at('cb')}`, 'popd', `cd ${at('ca')} && true`]);
  const cond = () => pick(['true', 'false', '[ "$n" = 5 ]', '[ -n "$m" ]']);
  const set = () => pick([() => `${v()}=${num()}`, () => `${v()}=${num()}`, () => `${v()}=${num()}`, () => `${v()}=$${v()}`, () => `export ${v()}=${num()}`,
    () => `unset ${v()}`, () => `${v()}=${num()} true`, () => `: \${${v()}:=${num()}}`, () => `read ${v()} <<< ${num()}`, () => `((${v()}=${num()}))`,
    () => `printf -v ${v()} %s ${num()}`, () => `let ${v()}=${num()}`, () => `${v()}+=1`, () => `declare ${v()}=${num()}`,
    () => pick([`: $[${v()}=${num()}]`, `a[${v()}=${num()}]=x`, `: \${a[${v()}=${num()}]}`, `[[ ${v()}=${num()} -eq 1 ]]`, `y='${v()}=${num()}'; ((y))`, `trap '${v()}=${num()}' DEBUG`, `trap '${v()}=${num()}' ERR`,
      `y=${v()}; read "$y" <<< ${num()}`, `declare -i y='${v()}=${num()}'`, `echo "${v()}=${num()}"`, `y='${v()}=${num()}'`]), move, move, move])();
  const text = () => pick([() => `${set()}; gh ${M} $n -R o/r`, () => `gh ${M} $n -R o/r`, () => `gh ${M} $m -R o/r`])();
  const stmt = (d) => {
    const s = () => stmt(d - 1); const one = () => s().split('\n')[0];
    const leaf = [set, set, set, call, call, () => `${v()}=${num()} ${call()}`];
    return pick(d <= 0 ? leaf : [...leaf, () => `${s()}; ${s()}`, () => `${cond()} && ${one()}`, () => `${cond()} || ${one()}`, () => `${set()} && ${set()} && ${call()}`,
      () => `${cond()} && ${set()} || ${set()}`, () => `if ${cond()}; then ${s()}; fi`, () => `if ${cond()}; then ${s()}; else ${s()}; fi`,
      () => `for ${v()} in ${num()} ${num()}; do ${s()}; done`, () => `for x in 1 2; do ${s()}; done`, () => `while ${cond()}; do ${s()}; break; done`,
      () => `( ${s()} )`, () => `( ${s()} ) && ${s()}`, () => `{ ${s()}; }`, () => `${s()} | cat`, () => `echo "$(${s()})"`, () => `${v()}=$(${s()}; echo ${num()})`,
      () => `f() { ${s()}; }; ${s()}; f`, () => `f() { local ${v()}=${num()}; ${s()}; }; f; ${s()}`, () => `case $n in 5) ${s()};; *) ${s()};; esac`,
      () => `eval '${text()}'`, () => `eval "${text()}"`, () => `${v()}=${num()} eval '${text()}'`, () => `${v()}=${num()} eval "${text()}"`,
      () => `bash -c '${text()}'`, () => `bash -c "${text()}"`, () => `${v()}=${num()} bash -c '${text()}'`, () => `${v()}=${num()} bash -c "${text()}"`,
      () => `trap '${text()}' EXIT`])();
  };
  const dir = path.join(T, 'fuzz'); fs.mkdirSync(dir);
  for (const c of ['ca', 'cb', 'ch']) { execFileSync('git', ['init', '-q', at(c)]); execFileSync('git', ['-C', at(c), 'remote', 'add', 'origin', `https://github.com/o/${c}.git`]); }
  const programs = Array.from({ length: N }, () => `n=${num()}; m=${num()}; ${stmt(2)}; ${stmt(1)}; ${call()}`);
  programs.forEach((p, i) => fs.writeFileSync(path.join(dir, `p${i}`), `${p}\n`));
  fs.writeFileSync(path.join(dir, 'run.sh'), `unset n m x\ngh() { if [ "$4" = -R ]; then echo "$5#$3"; else echo "o/$(basename "$PWD")#$3"; fi >> "$OUT_FILE"; }\nexport -f gh\n`
    + `for ((I_=0; I_<${N}; I_++)); do export OUT_FILE="$PWD/o$I_"; : > "$OUT_FILE"; ( P_="$PWD/p$I_"; cd ch; . "$P_" ) > /dev/null 2>&1 < /dev/null; done\n`);
  for (const k of ['n', 'm', 'x']) delete process.env[k];
  execFileSync('bash', ['run.sh'], { cwd: dir, stdio: 'ignore', timeout: 240000 });
  let plain = 0; const wrong = [];
  programs.forEach((p, i) => {
    const real = [...new Set(fs.readFileSync(path.join(dir, `o${i}`), 'utf8').split('\n').filter(Boolean))];
    const got = targets(p, false, at('ch'));
    if (got.unread.length) return;
    plain++;
    if (real.some((x) => /^o\/(?:r|c[abh])#\d/.test(x) && !got.some((t) => `${t.repo}#${t.nr}` === x))) wrong.push(`${p}   (merged ${real}, read ${got.map((t) => `${t.repo}#${t.nr}`)})`);
  });
  cases++; const good = !wrong.length && plain > N / 10; if (!good) bad++;   // a reader that notes everything proves nothing
  console.log(`  ${good ? 'OK  ' : 'FAIL'} ${N} random programs against the real shell: ${plain} read without a note, ${wrong.length} of them wrong`);
  for (const w of wrong.sort((a, b) => a.length - b.length).slice(0, 5)) console.log(`       ${w}`);
}
{
  const t0 = Date.now(); targets(`echo "${'a $b '.repeat(35000)}"; gh ${M} 5 -R o/r`, false, T); const ms = Date.now() - t0;
  cases++; if (ms > 2000) bad++;
  console.log(`  ${ms > 2000 ? 'FAIL' : 'OK  '} 200 KB of text are read in ${ms} ms`);
}

{   // the time of the second reading, with a stand-in git and a stand-in clock: nothing waits for real
  const cp = require('child_process'); const file = require.resolve('../helpers/merge-targets.cjs');
  const [real, now, kept] = [cp.execFileSync, Date.now, require.cache[file]];
  let clock = 0; let step = 0; let asked = 0; let git = () => '';
  cp.execFileSync = () => { asked++; return git(asked); }; delete require.cache[file];
  const timed = require(file).targets; cp.execFileSync = real; require.cache[file] = kept;
  const slow = (name, cmd, want, answer, tick = 0) => {
    clock = 0; asked = 0; step = tick; git = answer; Date.now = () => (clock += step);
    let o; try { o = timed(cmd, false, T); } finally { Date.now = now; }
    const got = `${o.map((t) => `${t.repo}#${t.nr}`).join(' ')} asked ${asked}, open ${o.unread.length}, held ${o.blind.length}`;
    cases++; if (got !== want) bad++; console.log(`  ${got === want ? 'OK  ' : 'FAIL'} ${name}${got === want ? '' : `: got "${got}", want "${want}"`}`);
  };
  const url = 'remote.origin.url https://github.com/o/r.git\n'; const after = (ms, x) => () => { clock += ms; if (x === null) throw new Error('hung'); return x; };
  slow('a slow git is asked once per folder and holds no ordinary merge', `gh ${M} 5 --merge; echo "$(date)"`, 'o/r#5 asked 1, open 0, held 0', after(3500, url));
  slow('... nor two merges in two folders', `cd ${clone}; gh ${M} 5; cd ${home}; gh ${M} 6; echo "$(date)"`, 'o/r#5 o/r#6 asked 2, open 0, held 0', after(1800, url));
  slow('a git that hung for the first reading is asked again', `gh ${M} 5 --merge; echo x`, 'o/r#5 asked 2, open 1, held 0', (n) => after(n === 1 ? 5000 : 10, n === 1 ? null : url)());
  slow('... and hung twice it is named, not held', `gh ${M} 5 --merge; echo x`, ' asked 2, open 1, held 0', after(5000, null));
  const two = `cd ${clone}; gh ${M} 5; cd ${home}; gh ${M} 6; echo "$(date)"`;
  slow('git hangs in two folders: held with its reason', two, ' asked 2, open 2, held 1', after(5000, null));
  { const ok = clock <= 11000; cases++; if (!ok) bad++; console.log(`  ${ok ? 'OK  ' : 'FAIL'} ... before the gate's 15 s are over: ${clock} ms`); }
  slow('control: two folders that are no clone are named, not held', two, ' asked 4, open 2, held 0', after(20, null));
  slow('one long line stops the second reading too: the number stays, the command is held', `gh ${M} 5 -R o/r; ${'echo x; '.repeat(200)}`, 'o/r#5 asked 0, open 0, held 1', () => '', 100);
}

const same = JSON.stringify(lint.targets(`env -C ${clone} gh ${M} 5 && gh ${M} 9 -R x/y`, 'o/r', false, T)) === '["5"]';
cases++; if (!same) bad++;
console.log(`  ${same ? 'OK  ' : 'FAIL'} core-merge-lint-gate takes the merges of its repo from the same reader`);

fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${cases - bad}/${cases}`);
console.log(bad ? `merge-targets-test: ${bad} FAILED` : 'merge-targets-test: all passed');
process.exit(bad ? 1 : 0);
