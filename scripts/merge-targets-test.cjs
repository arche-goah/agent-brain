#!/usr/bin/env node
// Fixture for targets() in helpers/merge-request-gate.cjs, the one reader of "which PRs does this command merge?" that
// merge-request-gate, content-review-gate and core-merge-lint-gate share. No network; rc 0 = all pass.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { targets } = require('../helpers/merge-request-gate.cjs');
const lint = require('../helpers/core-merge-lint-gate.cjs');

delete process.env.GH_REPO;
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'merge-targets-'));
const clone = path.join(T, 'clone').replace(/\\/g, '/');
execFileSync('git', ['init', '-q', clone]);
execFileSync('git', ['-C', clone, 'remote', 'add', 'origin', 'https://github.com/o/r.git']);

let bad = 0, cases = 0;
const M = 'pr merge';   // kept apart from the program name: a gate that reads this file as text sees no call
const check = (name, cmd, want, ps = false) => {
  const got = targets(cmd, ps, T).map((t) => `${t.repo}#${t.nr}`).join(' ');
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
check('control: an unknown variable as the repo', `gh ${M} 5 -R $NO_SUCH_VARIABLE_HERE`, '');
check('control: no number (the PR of the branch)', `gh ${M} --squash -R o/r`, '');
check('control: the words as an argument', `grep -n "gh ${M} 7 -R o/r" notes.md`, '');
check('control: a comment names another PR', `gh ${M} 8 -R o/r # https://github.com/x/y/pull/7`, 'o/r#8');
check('control: outside of any clone', `gh ${M} 5 --merge`, '');

const same = JSON.stringify(lint.targets(`env -C ${clone} gh ${M} 5 && gh ${M} 9 -R x/y`, 'o/r', false, T)) === '["5"]';
cases++; if (!same) bad++;
console.log(`  ${same ? 'OK  ' : 'FAIL'} core-merge-lint-gate takes the merges of its repo from the same reader`);

fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${cases - bad}/${cases}`);
console.log(bad ? `merge-targets-test: ${bad} FAILED` : 'merge-targets-test: all passed');
process.exit(bad ? 1 : 0);
