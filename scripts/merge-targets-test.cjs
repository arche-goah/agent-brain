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
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'merge-targets-'));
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
check('bash -c behind a cd: said, not guessed', `cd ${clone} && bash -c "gh ${M} 5"`, '?', false, home);
check('the directory in a variable', `D=${clone}; env -C "$D" gh ${M} 5`, 'o/r#5', false, home);
check('two calls, a URL with a suffix first', `gh ${M} https://github.com/o/r/pull/5/files; gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a URL with a comment', `gh ${M} https://github.com/o/r/pull/5#issuecomment-1 && gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a heredoc names another PR', `cat > f <<'E'\nsee https://github.com/x/y/pull/7\nE\ngh ${M} 5 -R o/r; gh ${M} 6 -R o/r`, 'o/r#5 o/r#6');
check('a heredoc a shell runs', `bash <<'E'\ngh ${M} 5 -R o/r\nE`, 'o/r#5');
check('control: a document written by a heredoc', `cat > n.md <<'E'\nrun gh ${M} 5 -R o/r\nE`, '');
check('control: printed words', `echo next: gh ${M} 5 -R o/r`, '');
check('control: --help', `gh ${M} 5 --help`, '');
check('a function parameter: said, not guessed', `f() { gh ${M} "$1" -R o/r; }; f 5`, '!');
check('an array: said, not guessed', `for n in "\${P[@]}"; do gh ${M} $n -R o/r; done`, '!');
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
check('PowerShell: $env:GH_REPO', `$env:GH_REPO="o/x"; gh ${M} 5`, 'o/x#5', true, home);
{
  const t0 = Date.now(); targets(`echo "${'a $b '.repeat(35000)}"; gh ${M} 5 -R o/r`, false, T); const ms = Date.now() - t0;
  cases++; if (ms > 2000) bad++;
  console.log(`  ${ms > 2000 ? 'FAIL' : 'OK  '} 200 KB of text are read in ${ms} ms`);
}

const same = JSON.stringify(lint.targets(`env -C ${clone} gh ${M} 5 && gh ${M} 9 -R x/y`, 'o/r', false, T)) === '["5"]';
cases++; if (!same) bad++;
console.log(`  ${same ? 'OK  ' : 'FAIL'} core-merge-lint-gate takes the merges of its repo from the same reader`);

fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${cases - bad}/${cases}`);
console.log(bad ? `merge-targets-test: ${bad} FAILED` : 'merge-targets-test: all passed');
process.exit(bad ? 1 : 0);
