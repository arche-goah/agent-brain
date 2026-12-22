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

// a heredoc (2026-12-22): its text is no call, what a shell runs from it is one, anything unsure stays null
const pr = (cmd) => p.invocations(cmd, false, G, ['pr'], ['create']);
const CALL = `${G} pr create -t x`;
const n = (cmd) => { const r = pr(cmd); return r === null ? null : r.length; };
ok('a python heredoc that writes a note naming the call', n(`python3 - <<'X'\np='docs/a.md'\nopen(p,'w').write('${CALL}')\nX\ngit commit -m y -- docs/a.md; node scripts/z.cjs docs/a.md`) === 0);
ok('a note written with cat', n(`cat > n.md <<'X'\n${CALL}\nX\nls`) === 0);
ok('a real call beside a heredoc is found once', n(`cat > n.md <<'X'\n${CALL}\nX\n${CALL}`) === 1);
ok('a call that takes its body from a heredoc is found', n(`${CALL} --body-file - <<'X'\ntext\nX`) === 1);
ok('a heredoc a shell runs is read as commands', n(`bash <<'X'\n${CALL}\nX`) === 1 && n(`ssh h <<'X'\n${CALL}\nX`) === 1);
ok('a pipe into a shell: unsure', n(`cat <<'X' | bash\n${CALL}\nX`) === null);
ok('a script written and run in one command: unsure', n(`cat > /t/a.sh <<'X'\n${CALL}\nX\nbash /t/a.sh`) === null && n(`cat > a.sh <<'X'\n${CALL}\nX\n./a.sh`) === null);
ok('a script written to a variable path and run: unsure', n(`cat > "$T/a.sh" <<'X'\n${CALL}\nX\nbash "$T/a.sh"`) === null);
ok('a python heredoc that starts programs: unsure', n(`python3 - <<'X'\nimport os\nos.system("${CALL}")\nX`) === null);
ok('a body the shell fills in with a command: unsure', n(`cat > a.md <<X\n$(${CALL})\nX`) === null);
ok('an unknown program takes the body: unsure', n(`tool <<'X'\n${CALL}\nX`) === null);
ok('no end line: unsure', n(`cat <<'X'\n${CALL}`) === null);

// review of #1174 (2026-12-22): forms the raw search saw and the first form of this reader did not
ok('a body xargs turns into arguments: unsure', n(`cat <<'X' | xargs -I{} sh -c '{}'\n${CALL}\nX`) === null
  && n(`cat <<'X' | xargs ${G}\npr create -t x\nX`) === null && n(`cat <<'X' | xargs -L1 ${G}\npr create -t x\nX`) === null);
ok('... from a file, and parallel: unsure', n(`cat > l <<'X'\npr create -t x\nX\nxargs ${G} < l`) === null && n(`cat <<'X' | parallel ${G}\npr create\nX`) === null);
for (const x of ['ssh h', "bash -c 'sh'", 'bash -s a', 'bash /dev/stdin', '(bash)', 'eval "sh"', 'while read -r l; do $l; done', 'tool',
  "python3 -c 'import os,sys; os.system(sys.stdin.read())'", 'grep x "$(sh)"']) ok(`a body piped into ${x}: unsure`, n(`cat <<'X' | ${x}\n${CALL}\nX`) === null);
ok('... the pipe at the end of the line', n(`cat <<'X' |\n${CALL}\nX\nssh h`) === null);
ok('a body piped to a text program or a JSON reader stays text', n(`cat <<'X' | grep -v a | sort\n${CALL}\nX`) === 0
  && n(`cat <<'X' | python3 -c 'import json,sys; print(json.load(sys.stdin))'\n${CALL}\nX`) === 0);
ok('an interpreter whose own code runs its input: unsure', n(`python3 -c 'import os,sys; os.system(sys.stdin.read())' <<'X'\n${CALL}\nX`) === null);
ok('ssh and bash -c beside a note stay read', n(`cat > n.md <<'X'\n${CALL}\nX\nssh h uptime; bash -c 'ls' || tool`) === 0);
for (const [w, cut] of [["'EO'F", 'EO'], ['E"O"F', 'E'], ['EO\\F', 'EO']]) ok(`a call behind the end line of <<${w} is found`, n(`cat <<${w}\nx\nEOF\n${CALL}\n${cut}`) === 1);
ok('a call behind <<EOF+ is found, one in its body is not', n(`cat <<EOF+\n${CALL}\nEOF\nEOF+\n${CALL}`) === 1);
ok('an end word this does not read: unsure', n(`cat <<$'X'\n${CALL}\nX`) === null);
for (const x of ['echo $((1<<2))', '((a=1<<2))', 'let a=1<<2', 'echo $[1<<2]']) ok(`a shift is no heredoc, unsure: ${x}`, n(`${x}\n${CALL}\n2${/\[/.test(x) ? ']' : ''}`) === null);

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

console.log(fail ? `published-text: ${fail} FAILED` : 'published-text: all checks passed');
process.exit(fail ? 1 : 0);
