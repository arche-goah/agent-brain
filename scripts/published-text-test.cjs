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

// a heredoc (2026-12-22): read only in the shapes knownShape (shell-segments.cjs) lists; anything else stays null, and the
// caller searches the raw text as before
const pr = (cmd) => p.invocations(cmd, false, G, ['pr'], ['create']);
const CALL = `${G} pr create -t x`;
const n = (cmd) => { const r = pr(cmd); return r === null ? null : r.length; };
const none = (name, ...cmds) => { for (const c of cmds) ok(`unsure: ${name}: ${JSON.stringify(c.replace(CALL, 'CALL')).slice(0, 110)}`, n(c) === null); };
const doc = (rest, file = 'n.md') => `cat > ${file} <<'X'\n${CALL}\nX\n${rest}`;
const py = (body, rest = '') => `python3 - <<'X'\n${body}\nX\n${rest}`;
ok('a python heredoc that writes a note naming the call', n(`cd /x && ${py(`import json, re\np='docs/a.md'\nopen(p,'w').write('${CALL}')`)}`) === 0);
ok('a note written with cat', n(doc('ls')) === 0 && n(doc('')) === 0 && n(doc('git status --short docs; git check-ignore -q docs/n.md 2>/dev/null; grep -n x docs/n.md | tail -3', 'docs/n.md')) === 0);
ok('a note, its commit, a push and a script that does not name it', n(doc(`git commit -q -m "${CALL}" -- n.md 2>&1 | tail -3; git push; node core/x.cjs list; echo rc=$?`)) === 0);
ok('the commit beside a note is found', (p.invocations(doc('git commit -m x -- n.md'), false, 'git') || []).length === 1);
none('a call beside a note', doc(CALL), `${CALL} --body-file - <<'X'\ntext\nX`, `cat <<EOF+\n${CALL}\nEOF\nEOF+\n${CALL}`);
none('a shell gets the body', `bash <<'X'\n${CALL}\nX`, `ssh h <<'X'\n${CALL}\nX`, `cat <<'X' | bash\n${CALL}\nX`, `cat <<'X' |\n${CALL}\nX\nssh h`);
none('a script written and run', ...['bash a.sh', './a.sh', 'timeout 60 bash a.sh', 'nice -n 19 bash a.sh', 'sudo -u x bash a.sh', 'env -u A bash a.sh', 'caffeinate -i bash a.sh', 'stdbuf -oL bash a.sh',
  'setsid bash a.sh', 'bash -c "bash a.sh"', 'X=$(bash a.sh)', 'until bash a.sh; do sleep 5; done', 'chmod +x a.sh && timeout 9 ./a.sh', 'cat a.sh | bash', 'bash < a.sh', 'cp a.sh b; bash b'].map((x) => doc(x, 'a.sh')),
  `cat > "$T/a.sh" <<'X'\n${CALL}\nX\nbash "$T/a.sh"`, doc('make', 'Makefile'), doc('npm run go', 'package.json'), doc('git commit -m x', '.git/hooks/pre-commit'), doc('git commit -m x', 'package.json'));
none('a note that runs after all', ...['bash n.md', '. ./n.md', 'timeout 9 sh n.md', 'node x.js n.md', 'node x.js N.md', 'cat n.md | node x.js', 'cat n.md |\nnode x.js', 'cat n.md | sh', 'cat n.md > a.sh; bash a.sh', 'git mv n.md a.sh; bash a.sh',
  'sort -o a.sh n.md; bash a.sh', 'sed e n.md', 'git push "ext::sh n.md"', 'git -c alias.x="!sh n.md" x', 'scp -S ./n.md a h:', 'scp -o ProxyCommand="sh n.md" a h:', `xargs ${G} < n.md`, `$(cat n.md)`, 'PATH=.:$PATH ls', 'A=sh; $A n.md'].map((x) => doc(x)),
  `cat() { sh; }; ${doc('')}`, `alias cat=sh; ${doc('')}`, doc('').replace('cat', 'timeout 9 cat'), `cat > n.md 3<<'X'\n${CALL}\nX\nsh <&3`);
none('a body the shell fills in, no end line, an end word not read', `cat > a.md <<X\n$(${CALL})\nX`, `cat > a.md <<'X'\n${CALL}`, ...["'EO'F", 'E"O"F', 'EO\\F', "$'EOF'"].map((w) => `cat > a.md <<${w}\nx\nEOF\n${CALL}\nEO`));
none('a body handed on', ...["xargs -I{} sh -c '{}'", `xargs ${G}`, `xargs -L1 ${G}`, `parallel ${G}`, 'ssh h', "bash -c 'sh'", 'bash -s a', 'bash /dev/stdin', '(bash)', 'eval "sh"', 'while read -r l; do $l; done', 'tool',
  "python3 -c 'import os,sys; os.system(sys.stdin.read())'", 'grep x "$(sh)"', 'sed e', 'tee >(bash)', 'cat > >(bash)'].map((x) => `cat <<'X' | ${x}\n${CALL}\nX`), `tool <<'X'\n${CALL}\nX`, `sed e <<'X'\n${CALL}\nX`, `git -c alias.x='!sh' x <<'X'\n${CALL}\nX`);
none('another interpreter', `ruby - <<'X'\n%x(${CALL})\nX`, `perl - <<'X'\nqx(${CALL})\nX`, `osascript <<'X'\ndo shell script "${CALL}"\nX`, `php <<'X'\n<?php shell_exec("${CALL}");\nX`, `node - <<'X'\nconst {$}=require("zx");$\`${CALL}\`\nX`);
none('python that may start a program', ...[`import os\nos.system("${CALL}")`, `import subprocess\nsubprocess.run("${CALL}",shell=True)`, `import os as o\no.popen("${CALL}")`, `from os import system as s\ns("${CALL}")`, `import json; import pty\npty.spawn("${CALL}")`,
  `import asyncio\nasyncio.create_subprocess_shell("${CALL}")`, `import os\ngetattr(os,"sys"+"tem")("${CALL}")`, `import os\nos.\uff53ystem("${CALL}")`, `import os\nos.__dict__["sys"+"tem"]("${CALL}")`, `import json\njson.codecs.sys.modules["o"+"s"]`,
  `__import__("os")`, `import os\nos.environ["PAGER"]="sh"\nhelp("${CALL}")`, `open(".git/hooks/pre-commit","w").write("${CALL}")`, `# coding: utf-7\n${CALL}`].map((x) => py(x)));
none('python beside anything that could run what it wrote', ...['bash m.sh', 'git commit -m x', 'node x.js', 'timeout 9 ./m.sh', 'make'].map((x) => py(`open("m.sh","w").write("${CALL}")`, x)), `python3 - <<'X' | bash\nprint("${CALL}")\nX`, `python3 - > m.sh <<'X'\nprint("${CALL}")\nX`);
// fourth review of #1174: Git Bash ends a body at the end word plus CR; what python wrote is loaded by the program beside it
none('a CR', `cat > n.md <<'X'\na\nX\r\ntrue; ${CALL}\nX`, `cat > n.md <<'X'\r\n${CALL}\r\nX\r\n`, `python3 - <<'X'\n# a\nX\r\ntrue; ${CALL}\nX`);
ok('... the same lines without a CR are text', n(`cat > n.md <<'X'\na\nX \ntrue; ${CALL}\nX`) === 0);
none('python that may have written what the program beside it loads', ...['git status', 'git diff', 'git check-ignore a', 'git push', 'scp a h:', 'jq . a.json', 'grep x a', 'ls', 'head a', 'bash -n a.sh', 'cat a', "python3 - <<'Y'\nimport json\nY"]
  .map((x) => py(`open('.gi' + 't/config', 'a').write('[core]\\nfsmonitor = "${CALL}"')`, x)));
none('a file a tool loads as settings or as a command', ...['.claude/settings.local.json', '.claude/settings.json', '.mcp.json', 'package.json', 'hooks/hooks.json', '.claude-plugin/plugin.json', 'a.json', '.claude/commands/x.md', 'skills/x/SKILL.md', 'agents/x.md'].map((f) => doc('ls', f)),
  `cd ~/.claude/commands; ${doc('')}`, `D=~/.claude; ${doc('', '$D/x.md')}`, `A=.; B=claude; ${doc('', '$A$B/x.md')}`, doc('', '?claude/x.md'), doc("grep --filter='*:sh %' x n.md"));
none('a shift is no heredoc', ...['echo $((1<<2))', '((a=1<<2))', 'let a=1<<2', 'echo $[1<<2]'].map((x) => `${x}\n${CALL}\n2`));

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
