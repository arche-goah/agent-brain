#!/usr/bin/env node
// covers: published-text
// Fixture for helpers/published-text.cjs — the one extraction the three outgoing-text gates share.
// Both directions per function; the gates' own fixtures prove the wiring (test-public-text-guard.sh,
// test-instance-key-gate.sh, test-guards.sh). Usage: node scripts/published-text-test.cjs (exit 0 = pass)
const path = require('path');
const p = require(path.join(__dirname, '..', 'helpers', 'published-text.cjs'));

let fail = 0;
const ok = (name, cond, detail) => {
  console.log(`  ${cond ? 'OK  ' : 'FAIL'} ${name}${cond ? '' : ': ' + JSON.stringify(detail)}`);
  if (!cond) fail++;
};
const G = 'g' + 'h'; // the fixture text must not read as a post to the gates that guard this repo

// shellSegments: words, quotes, segments, comments, spans
let s = p.shellSegments(`git commit -m "a b" # tail ; ${G} pr create`, false);
ok('a comment ends the line', s.length === 1 && s[0].join('|') === 'git|commit|-m|a b', s);
s = p.shellSegments(`echo x; ${G} pr comment 1 --body 'y z'`, false);
ok('a ; starts a new segment', s.length === 2 && s[1][4] === '--body' && s[1][5] === 'y z', s);
const cmd = `git commit -m "hello there" -q`;
s = p.shellSegments(cmd, false);
ok('spans cover the quoted word', cmd.slice(...s[0].spans[3]) === '"hello there"', s[0].spans);
ok('a heredoc is not read', p.shellSegments(`${G} pr comment 1 --body "$(cat <<'X'\nhi\nX\n)"`, false) === null);
ok('an unbalanced quote is not read', p.shellSegments(`git commit -m "open`, false) === null);
ok('PowerShell keeps backslashes', p.shellSegments('x C:\\a\\b', true)[0][1] === 'C:\\a\\b');
ok('bash unquoted backslash escapes', p.shellSegments('x a\\ b', false)[0][1] === 'a b');
// review of #680 (2026-11-26): a backslash-newline is a line continuation, the two lines are one command
s = p.shellSegments(`${G} \\\n  pr comment 5 --body x`, false);
ok('a line continuation joins the command', s.length === 1 && s[0].slice(0, 3).join('|') === `${G}|pr|comment`, s);
s = p.shellSegments(`${G} \\\r\n  pr comment 5 --body "a \\\nb"`, false);
ok('a CRLF continuation and one inside double quotes', s.length === 1 && s[0][2] === 'comment' && s[0][5] === 'a b', s);

// publishedText
let t = p.publishedText(`${G} pr create --title T --body-file f.md -f k=v -F n=@g.md`, false);
ok('title, field value and both files', t.texts.join('|') === 'T|v' && t.files.join('|') === 'f.md|g.md', t);
t = p.publishedText(`git -C /x commit -am "msg" --file=m.txt`, false);
ok('git -am value and --file=', t.texts.join('|') === 'msg' && t.files.join('|') === 'm.txt', t);
t = p.publishedText(`${G} api repos/o/r/contents/a.md -X PUT -f message=x`, false);
ok('the gh api endpoint is published text', t.texts[0] === 'repos/o/r/contents/a.md', t);
t = p.publishedText(`${G} pr comment 1 --body "$(cat b.md)"`, false);
ok('$(cat file) is a handed-over file', t.files[0] === 'b.md', t);

// invocations
ok('a quoted PR command is no invocation',
  p.invocations(`git commit -m "${G} pr create"`, false, G, ['pr'], ['create']).length === 0);
ok('a real one after ; is found',
  p.invocations(`true; ${G} pr create -t x`, false, G, ['pr'], ['create']).length === 1);

// a call in a heredoc is never "no call": the answer is null, and the caller searches the raw text (reviews of #1174)
for (const c of [`cat > n.md <<'X'\n${G} pr create -t x\nX\nB='A[\`sh n.md\`]'\nA=1\necho $A[B]`, `python3 - <<'X'\nimport os\nos._execvpe("sh", ["sh", "-c", "${G} pr create -t x"], None)\nX`,
  `cat > n.md <<'X'\n${G} pr create -t x\nX\nA=--filter=md:sh\ngrep $A x n.md`, `cat > m.sh <<'X'\n${G} pr create -t x\nX\ntimeout 60 bash m.sh`]) {
  ok(`a heredoc gives no answer: ${JSON.stringify(c).slice(0, 60)}`, p.invocations(c, false, G, ['pr'], ['create']) === null);
}

// ghOrder: the repo flag in front of the subcommand, the verb or the number - gh runs all of these (measured 2026-12-23)
const want = `${G} pr merge 5 -R o/r --squash`;
for (const [f, w = want] of [['-R o/r pr merge 5 --squash'], ['pr -R o/r merge 5 --squash'], ['pr merge -R o/r 5 --squash'], ['-Ro/r pr merge 5 --squash'], ['-R=o/r pr merge 5 --squash'],
  ['--repo o/r pr merge 5', `${G} pr merge 5 --repo o/r`], ['--repo=o/r pr merge "5"', `${G} pr merge "5" --repo=o/r`], ['-R "o/r" pr merge "#5"', `${G} pr merge "#5" -R "o/r"`], ['-R o/r pr create #5 note', `${G} pr create -R o/r #5 note`],
  ['--hostname h -R o/r pr merge 5', `${G} pr merge 5 --hostname h -R o/r`], ['-R o/r \\\n  pr merge 5', `${G} \\\n  pr merge 5 -R o/r`], ['-R o/r pr create -t x', `${G} pr create -R o/r -t x`]]) {
  const got = p.ghOrder(`true && ${G} ${f}; ls`);
  ok(`${G} ${JSON.stringify(f)} is put in order`, got === `true && ${w}; ls`, got);
}
for (const [c, w] of [[`bash -c '${G} -R o/r pr merge 5'`, `bash -c '${G} pr merge 5 -R o/r'`], [`& "C:\\x\\${G}.exe" -R o/r pr merge 5`, `& "C:\\x\\${G}.exe" pr merge 5 -R o/r`],
  [`sh <<'X'\n${G} -R o/r pr merge 5\nX`, `sh <<'X'\n${G} pr merge 5 -R o/r\nX`]]) ok(`also in ${JSON.stringify(c).slice(0, 40)}`, p.ghOrder(c) === w, p.ghOrder(c));
// a line end is no blank: the next command is its own (second read of #1219, each passed every merge gate)
for (const [c, w = c] of [[`${G} browse -R o/r\n${want}`], [`${G} -R o/r browse\n${want}`, `${G} browse -R o/r\n${want}`], [`${G} pr -R o/r\n${want}`], [`${G} browse -R o/r\r\ngit push origin x`],
  [`${G} status\n${G} -R o/r pr merge 5`, `${G} status\n${G} pr merge 5 -R o/r`], [`# merge with ${G} now\n${G} -R o/r pr merge 5`, `# merge with ${G} now\n${G} pr merge 5 -R o/r`], [`cd ~/code/${G}\n${G} -R o/r pr merge 5`, `cd ~/code/${G}\n${G} pr merge 5 -R o/r`]])
  ok(`two lines: ${JSON.stringify(c).slice(0, 60)}`, p.ghOrder(c) === w, p.ghOrder(c));
{ const t = Date.now(); p.ghOrder(`${G} ${'-R \\\n'.repeat(200)}x`); ok('a long run of -R and continued lines is read in linear time', Date.now() - t < 500, `${Date.now() - t} ms`); }
for (const c of [want, `${G} api -X POST repos/o/r/issues -f a=b`, `${G} api --hostname h repos/o/r`, `${G} pr -R`, `${G} pr list -R o/r --json number`, `grep -R x . | ${G} pr list`, `high -R o/r pr merge 5`, 'ls -R /tmp', `${G} pr comment 5 -R o/r --body "a -R b"`])
  ok(`control: ${JSON.stringify(c).slice(0, 50)} stays byte for byte`, p.ghOrder(c) === c, p.ghOrder(c));

// withoutPublished
ok('a message value is blanked, the rest stays byte for byte',
  p.withoutPublished(`git commit -m "rm -rf x" && ls -la`, false) === 'git commit -m MESSAGE-STRIPPED && ls -la');
ok('a value that can execute stays',
  p.withoutPublished('git commit -m "$(danger)"', false) === 'git commit -m "$(danger)"');
ok('a single-quoted $( ) is literal and blanked',
  p.withoutPublished("git commit -m '$(not run)'", false) === 'git commit -m MESSAGE-STRIPPED');
// 2026-10-28: an escaped backquote or $( in double quotes is literal to the shell.
ok('an escaped backquote in double quotes is literal and blanked',
  p.withoutPublished('gh pr comment 1 --body "run \\`bash x.sh\\` there"', false) === 'gh pr comment 1 --body MESSAGE-STRIPPED');
ok('an unescaped backquote in double quotes still stays',
  p.withoutPublished('gh pr comment 1 --body "run `bash x.sh` there"', false) === 'gh pr comment 1 --body "run `bash x.sh` there"');
ok('an escaped $( in double quotes is literal and blanked',
  p.withoutPublished('git commit -m "\\$(not run)"', false) === 'git commit -m MESSAGE-STRIPPED');
ok('PowerShell: a backslash before $( escapes nothing, the value stays',
  p.withoutPublished('git commit -m "\\$(run)"', true) === 'git commit -m "\\$(run)"');
ok('no gh/git: nothing blanked', p.withoutPublished('tool --body "x"', false) === 'tool --body "x"');
ok('an unreadable line returns null', p.withoutPublished('git commit -m "open', false) === null);

// PowerShell without its comments: what the merge world of the gate floor judges (deep read of #1333)
for (const [c, want] of [['a <# b #> c', 'a   c'], ['<# a\n#>b', ' b'], ["'<#' x '#>'", null], ['"<#" x "#>"', null], ['# <#\nx\n# #>', '\nx\n'], ['x # a { b }\ny a=#b c#d', 'x \ny a=#b c#d'], ['"#" \'#\' `# ${a#b}', null], ["@'\nx\n' | y <# a #>", "@'\nx\n' | y  "], ["@'\n<#\n'@ | x\n'#>'", null], ['@"\n<#\n"@; x; "#>"', null],
  ['"$(a <# " #> b)" <# c #>', '"$(a   b)"  '], ['"`"<#" x "#>"', null], ['a<#b#> x', null], ['v ${n}#a; x', null], ['${#a} = 1; x', null], ['"$$( # "; x', null], ['${a #b} = 1; x', null], ["ls `\n# it's\n' # '; x", "ls `\n\n' # '; x"], ["$x = 'a'# it's\n' # '; x", null], ["$x=# it's\n' # '; x", null], ["'a'<# it's #> ' # '; x", null], ['# a\rx', '\rx'], ['echo a`\n#b; x', null], ['$n = 5<# the PR #>; x', null], ["'a'<# b #>; x", null], ['$x=<# b #>5; x', null], ['?$(#~?); x', null], ['$x = $(# c\ny); x', '$x = $(\ny); x'], ['echo a`\r\n#b; x', null], ['${a`} #b} = 1; x', null], ["$x = 5# it's\n' # '; x", null], ["$a[0]# it's\n' # '; x", null], ['x <# never', null], ['<# a #>x <# never', ' x <# never'], ["<# a #>x 'open <# b #>", " x 'open <# b #>"], ["it's <# a #>", null], ['cmd --% <# a #>', null], ["'a''<#' x '#>'", null]])
  ok(`PowerShell without comments: ${JSON.stringify(c)}`, p.withoutCommentsPs(c) === (want === null ? c : want), JSON.stringify(p.withoutCommentsPs(c)));
// PowerShell's block comment, and Bash heredocs whose end word is quoted (review of #1304)
const words = (c, ps) => JSON.stringify((p.shellSegments(c, ps) || []).map((s) => [...s]));
for (const [c, want] of [['<# a "b #> ls x', '[["ls","x"]]'], ['ls <# a\n b #> x', '[["ls","x"]]'], ['a<#b#> x', '[["a<#b#>","x"]]'], ["'<#' x '#>'", '[["<#","x","#>"]]']])
  ok(`PowerShell block comment: ${JSON.stringify(c)}`, words(c, true) === want, words(c, true));
for (const [c, want] of [
  ["cat <<'E' > f\nbody's\nE\nls", 'cat   > f\nls'], ['x="$(cat <<\\E\n)"\nE\n)"; ls', 'x="$(cat  \n)"; ls'],
  ["cat <<'A' <<B\n1\nA\n2\nB\nls", 'cat   <<B\n2\nB\nls'], ["cat <<-'E'\n\tx\n\tE\r\nls", 'cat  \nls'],
]) ok(`quoted heredoc taken out: ${JSON.stringify(c)}`, p.withoutQuotedHeredocs(c) === want, JSON.stringify(p.withoutQuotedHeredocs(c)));
for (const c of ["echo \"<<'E'\"\nls\nE", "echo '<<\"E\"'\nls\nE", "# <<'E'\nls\nE", "cat <<<'E'\nls\nE", "cat <<E\n<<'F'\nE\nls\nF", "cat <<'E'\nno end", "cat <<'E'F\nx\nEF", "echo $'it\\'s <<\\'E\\''\nls\nE"])
  ok(`control, stays as it stands: ${JSON.stringify(c)}`, p.withoutQuotedHeredocs(c) === c, JSON.stringify(p.withoutQuotedHeredocs(c)));

console.log(fail ? `published-text: ${fail} FAILED` : 'published-text: all checks passed');
process.exit(fail ? 1 : 0);
