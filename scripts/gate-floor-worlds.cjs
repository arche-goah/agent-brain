'use strict';
/**
 * gate-floor-worlds.cjs - data of scripts/gate-floor.cjs: per gate, what a random command is made of and what the gate says.
 *
 * A world: `file` the module under test · `prepare(dir, git)` builds the stand-in clone · `env(dir)` · `line(r, dir)` one random
 * command {cmd, ps} · `held(mod, job)` what the gate holds: `names` (each must stay) and `all` (the whole command is held, which
 * covers every name) · `past` which commands of a transcript belong to it, `stand(cmd, dir)` turns one to the stand-in clone ·
 * `free` [[pattern, why]]: what a change lets go on purpose. It is read call by call (gate-floor.cjs `allowed`), never when the new
 * version gave no answer, and not when the base's own list has the entry too. A command the BASE gives no answer to (it crashes, the
 * change repairs it) needs an entry that fits the line. An entry goes with the next PR into train/next; a run by hand against main
 * then shows the agreed losses again until the release.
 * `held` and `env` of the base's list judge both versions: a change to them counts from the next PR on.
 * `held` returns { wrong } for an answer of another type than the gate's own: that ends the run, a promise is no hold.
 * The push world leaves out the merge half of its module (`gh pr merge`).
 */
const fs = require('fs');

const joined = (r, parts, seps) => parts.map((p) => p + (/\nE$/.test(p) ? '\n' : r.pick(seps))).join('').replace(/\s*(?:&&|\|\||[|;&])\s*$/, '');
const some = (r, max, list) => Array.from({ length: 1 + r.rnd(max) }, () => r.pick(list)());

const push = {
  file: 'helpers/core-merge-lint-gate.cjs',
  past: /\bgit\b[^\n]*\bpush\b/,
  free: [],
  env: (dir) => ({ CORE_LINT_REPO: 'example-org/core', CORE_PUSH_LINT_STAMPS: `${dir}/stamps`, CLAUDE_PROJECT_DIR: dir }),
  stand: (cmd, dir) => cmd.replace(/(\s-C\s+|\bcd\s+)(?:"[^"]*"|'[^']*'|[^\s;&|]+)/g, (_, w) => w + dir)
    .replace(/github\.com([:/])[\w.-]+\/[\w-]+(?=\.git\b|\s|$)/g, 'github.com$1example-org/core'),
  prepare(dir, git) {
    const commit = (m) => git('commit', '-q', '--allow-empty', '-m', m);
    git('init', '-q', '-b', 'main'); commit('m'); git('update-ref', 'refs/remotes/origin/main', 'HEAD');
    git('checkout', '-q', '-b', 'train/next'); commit('t'); git('update-ref', 'refs/remotes/origin/train/next', 'HEAD');
    git('checkout', '-q', '-b', 'fix/m'); commit('x'); git('checkout', '-q', '-b', 'fix/frommain', 'main'); commit('y');
    git('branch', '-f', 'main', 'fix/frommain');
    git('checkout', '-q', '-b', 'fix/red', 'train/next'); commit('r');   // a member its own lint found red
    fs.mkdirSync(`${dir}/stamps`); fs.writeFileSync(`${dir}/stamps/${git('rev-parse', 'HEAD').trim()}.red`, 'FAIL x\n');
    git('checkout', '-q', 'fix/m');
    git('remote', 'add', 'origin', 'https://github.com/example-org/core.git'); git('remote', 'add', '>core', 'https://github.com/example-org/core.git'); git('remote', 'add', 'fork', 'https://github.com/someone/core.git');
    git('config', 'branch.fix/m.remote', 'origin'); git('config', 'branch.fix/m.merge', 'refs/heads/train/next');
  },
  line(r, dir) {
    const opt = () => r.pick(['', '', '', '-u', '-q', '-f', '-o ci.skip', '-o auto', '--push-option=x', '--force-with-lease', '--tags', '--all', '--no-verify', '--repo=fork',
      '--dry-run', '-d', '--follow-tags', '--thin', '--receive-pack git-receive-pack', '--recurse-submodules check', '2>&1', "-o'x>'", '"--push-option=a<"']);
    const ref = () => r.pick(['HEAD', '@', 'main', 'main', 'train/next', 'fix/m', 'fix/red', 'fix/frommain', 'HEAD:main', 'HEAD:train/next', '+HEAD:train/next', 'fix/m:fix/z', ':fix/old', ':',
      'HEAD:refs/heads/main', "'refs/heads/*:refs/heads/*'", "'refs/heads/fix/*'", 'tag v1', 'nosuch', '"HEAD:main"', '2>/dev/null', '> log']);
    const one = () => [r.pick([`git -C ${dir} push`, `cd ${dir} && git push`, `git -C ${dir} -c push.default=${r.pick(['upstream', 'current', 'matching'])} push`]),
      opt(), r.pick(['', 'origin', 'origin', 'origin', 'origin', 'fork', "'>core'", 'https://github.com/example-org/core.git']), opt(), ...Array.from({ length: r.rnd(3) }, ref)].filter(Boolean).join(' ');
    const fresh = () => `${r.pick(['git clone https://github.com/example-org/core.git new', `git -C ${dir} worktree add new`])} && git -C new push origin ${ref()}`;
    const ps = r.rnd(5) === 0;
    // the output taken into a variable or a text, and in PowerShell the signs that are letters there
    const taken = () => r.pick(ps ? [`$o = ${one()}`, `$o = $(${one()} 2>&1)`, `Write-Host "x $(${one()})"`, `echo a<<b; ${one()}`, one().replace(' push', ` push ${r.pick(['-ox>', '-ox<<', '-o *<', '-o 7>'])}`)]
      : [`o=$(${one()})`, `o=\`${one()}\``, `echo "x $(${one()} 2>&1)"`]);
    return { cmd: joined(r, some(r, 2, [one, one, one, one, fresh, taken]), ['; ', '\n', ' && ', ' | tail -3; ']), ps };
  },
  held(mod, job) {
    const said = mod.judge({ tool_name: job.ps ? 'PowerShell' : 'Bash', tool_input: { command: job.cmd }, cwd: job.dir });
    return said === null || typeof said === 'string' ? { names: [], all: Boolean(said) } : { wrong: `answered with ${typeof said}, not with a text or null` };
  },
};

const merge = {
  file: 'helpers/merge-targets.cjs',
  past: /\bmerge\b/i,
  free: [],
  env: (dir) => ({ CLAUDE_PROJECT_DIR: dir }),
  stand: (cmd) => cmd,
  prepare(dir, git) { git('init', '-q', '-b', 'main'); git('remote', 'add', 'origin', 'https://github.com/example-org/core.git'); },
  line(r) {
    const p = r.pick;
    const M = () => p(['gh pr merge 5', 'gh pr merge 7 -R a/b', 'gh pr merge $n -R o/r', 'gh pr merge 5 -R $r', 'gh pr merge https://github.com/o/r/pull/8 --squash', 'cd /r2; gh pr merge 3', 'gh pr merge $1', 'gh pr view 5 -R o/r']);
    const S = () => p(['bash', 'sh -s', 'bash log.sh', '(bash)', "ssh h 'bash -s'", 'sudo bash', 'cat', 'tee a.sh', 'bash -c "cat | sh"', 'xargs -I% sh -c %', '$SHELL', 'python3 -', '. /dev/stdin', 'while read -r l; do eval "$l"; done']);
    const F = () => p(['a.sh', 'a.sh', './a.sh', '$f', 'b.md']);
    const bash = [M, M, M, () => `echo '${M()}' ${p(['>', '>>', '| tee'])} ${F()}`, () => `printf '${p(['%s\\n', '%%s\\n', 'x %d ', ''])}${M()}\\n' ${p(['', '6', '6 7'])} > ${F()}`, () => `echo "${M()}" | ${S()}`,
      () => `${p(['bash ', './', 'source ', 'timeout 5 ', 'bash < ', 'cat '])}${F()}${p(['', '', ' | bash', ' $n'])}`,
      () => `${p([S(), 'cat', 'cat > a.sh', 'cat > notes/bash.md', 'git commit -F -', 'gh pr create --title "in bash" --body-file -'])} ${p(['<<E', "<<'E'", '<<-E'])}${p(['', '', ` | ${S()}`, ' > a.sh', ' 2>&1 | bash log.sh'])}\n${M()}\nE`,
      () => `n=${p(['5', '$(echo 6)', '"$m"', '${m:-6}'])}`, () => 'r=o/r', () => 'f=a.sh', () => 'read n', () => '$c n', () => 'printf -v n 5', () => 'unset n', () => `wait ${p(['', '{n}>f '])}${p(['-p n', '-p n -p x', '-p'])}`,
      () => `trap '${p([M(), 'n=6'])}' ${p(['EXIT', 'DEBUG', 'INT'])}`, () => `bash -c '${M()}'`, () => `n=6 bash -c '${p(['n=4; ', ''])}${M()}'`, () => `eval "${M()}"`, () => 'y="n=5"; ((y))', () => 'let n=5',
      () => `f() { ${p(['n=6', M(), 'cd /r2'])}; }`, () => 'f', () => 'cd /r2', () => 'export GH_REPO=k/l', () => `GH_REPO=k/l ${M()}`, () => `for n in ${p(['5 6', '{3..5}', '$(seq 3)', '$l'])}; do ${M()}; done`,
      () => `if [ -n "$n" ]; then ${M()}; else n=9; fi`, () => `case $n in 5) ${M()};; *) n=8;; esac`, () => `x=$(${M()})`, () => `# ${M()}`, () => `echo "$(date) gh pr merge done"`, () => 'gh pr view https://github.com/o/r/pull/5'];
    const psh = [M, M, M, () => '$n = 5', () => '[int]$n = 7', () => "$r = 'o/r'", () => '$env:GH_REPO = "k/l"', () => 'Set-Variable n 6', () => 'echo 6 -ov:n', () => 'gh pr view 6 -q .number > variable:n', () => `$e.InvokeScript('${p([M(), '$n = 6', 'cd /r2'])}')`,
      () => `iex '${M()}'`, () => `'${M()}' | iex`, () => `@'\n${M()}\n'@ | iex`, () => `$t = '${M()}'`, () => 'iex $t', () => `Set-Content m.ps1 '${M()}'`, () => `'${M()}' > m.ps1`, () => '.\\m.ps1', () => 'gc m.ps1 | iex',
      () => `powershell -Command "${M()}"`, () => `foreach ($n in ${p(['5,6', '(5..6)', '$l'])}) { ${M()} }`, () => `if ($n) { ${M()} } else { $n = 9 }`, () => `function f { ${M()} }`, () => 'f', () => 'cd /r2', () => `# ${M()}`, () => `<# ${M()} #>`];
    const ps = r.rnd(3) === 0;
    return { cmd: joined(r, some(r, 5, ps ? psh : bash), ps ? ['; ', '\n', '\n', ' | '] : ['; ', '\n', '\n', ' && ', ' || ', ' | ', ' & ']), ps };
  },
  held(mod, job) {
    const ask = (cmd) => {
      const t = mod.targets(cmd, job.ps, job.dir);
      if (!Array.isArray(t) || !Array.isArray(t.blind || [])) return { wrong: 'answered with something that is no list of targets' };
      return { names: t.map((x) => `${String(x.repo).toLowerCase()}#${x.nr}`), all: (t.blind || []).length > 0 };
    };
    const said = ask(job.cmd);
    // a merge that only stands in a PowerShell comment never runs: holding it is no floor (`free` cannot say so, it lets no `$` go)
    const bare = job.ps && !said.wrong && job.cmd.includes('#') ? require('../helpers/published-text.cjs').withoutCommentsPs(job.cmd) : job.cmd;
    if (bare === job.cmd) return said;
    const runs = ask(bare);
    // a read that says `all` holds every name, listed or not: then the names of the other read are the ones both hold
    const names = said.all ? runs.names : runs.all ? said.names : said.names.filter((x) => runs.names.includes(x));
    return runs.wrong ? runs : { names, all: said.all && runs.all };
  },
};

module.exports = { push, merge };
