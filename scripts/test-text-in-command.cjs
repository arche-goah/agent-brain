#!/usr/bin/env node
// covers: text-in-command
// Fixture for helpers/text-in-command.cjs, both directions per shape. The wiring into mechanism-guard.cjs (mode, rule
// field) is tested in test-guards.sh; the shapes come from the second read of #1253 (2026-12-23).
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'tic-'));
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));
process.env.CLAUDE_CONFIG_DIR = path.join(T, 'none');
const { needless } = require('../helpers/text-in-command.cjs');
let ok = 0, bad = 0;
const is = (want, got, name) => { if (want === got) { ok++; console.log('  OK   ' + name); } else { bad++; console.log(`  FAIL ${name}: ${got}`); } };
const one = (s) => s.replace(/\n/g, '\\n').slice(0, 90);
const PROJ = path.resolve('/r/proj');
const H = (c, proj = PROJ) => needless('scratch-heredoc', c, 'auto', proj);
const X = "<<'X'\nhi\nX";
const TMP = '/tmp/x';
const HOMES = 'Us' + 'ers';   // the leak scan reads a written home path
const WT = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'tic-')).replace(/\\/g, '/') + '/s/wt';
fs.mkdirSync(WT, { recursive: true });
const UP = '../'.repeat(WT.split('/').length);
process.on('exit', () => fs.rmSync(path.dirname(path.dirname(WT)), { recursive: true, force: true }));
const OPEN = '$' + '{';   // a shell variable in braces, not one of this file

for (const c of [
  `cat > ${TMP}/a.txt ${X}`, `cat >> "${TMP}/a.txt" ${X}`, `cat <<'X' > ${TMP}/a\nhi\nX`, `tee -a ${TMP}/a ${X}`,
  `cat >| ${TMP}/a ${X}`, `S=${TMP}; mkdir -p $S; cat > $S/a.py ${X}\npython3 $S/a.py`, `export S="${TMP}"\ncat > "${OPEN}S}/a" ${X}`,
  `D=$(mktemp -d); cat > $D/a ${X}`, `cat > $TMPDIR/a ${X}`, `python3 - ${X}`, `node - a b ${X}`, `cd /r && nice -n 19 python3 - "$F" ${X}`,
  `python3 - <<'X' 2>&1 | grep -v a | head -3\nhi\nX`, `python3 - <<'X' 2>/dev/null || true\nhi\nX`, `python3 - > ${TMP}/o ${X}`,
  `for f in a b; do python3 - "$f" ${X}\ndone`, `cat > ${TMP}/a ${X}\nbash scripts/scan.sh`, `git status && cat > ${TMP}/a ${X}`,
  `cat > ${TMP}/a ${X}\ncat > ${TMP}/b ${X}`, `cat > ${TMP}/a <<-X\n\thi\n\tX`, `cat > ${TMP}/a <<'X'\r\nhi\r\nX\r\n`,
  `cd ${TMP} && cat > a.txt ${X}`, `S=${TMP}; cd "$S/wt" && ls\ncat >> d/a.md ${X}`, `cd ${T}; ls\ncat > a.txt ${X}`,
  `cat > ${TMP}/a.py ${X}\ngrep -rn foo . --include=*.md; find . -name "*.py"`, `{\ncat > ${TMP}/a ${X}\n}`, `cat > ${TMP}/a ${X}\ncat > ${TMP}/b.js <<'X'\nf(\n)\n} > x\nX`,
  `cat > ${TMP}/m.md ${X}\ngrep -c hi ${TMP}/m.md | head -1`,
  `cat > ${TMP}/s/scratchpad/a ${X}`, `cat > C:/${HOMES}/u/AppData/Local/Temp/a ${X}`, `cat > "c:\\users\\U~1\\AppData\\Local\\Temp\\a" ${X}`,
  // `../x` counts from the folder of the `cd`; the end words of a loop inside a quoted text close nothing (2026-12-29)
  `cd ${WT} && cat > ../a.md ${X}`, `cd ${WT}; python3 - ${X}\ncat > ../../a.cjs ${X}\nnode ../../a.cjs`,
  `cat > ${TMP}/a.md ${X}\npost --title "fps fields absent" --trailer "A <a@b.c>"; echo rc`, `cat > ${TMP}/a.md ${X}\ngit commit -m "all done" -m "B: C <a@b.c>"`,
  `cat > ${TMP}/a.md ${X}\nfor i in 1 2; do ls; done || true`,
  // a name with a blank that is only read, and a file nobody opens
  `cat > "${TMP}/a b.sh" ${X}\nwc -l "${TMP}/a b.sh"`, `cat > ${TMP}/a.txt ${X}\nopen notes.html`, `cat > "${TMP}/a b.sh" ${X}\nbash c.sh`,
]) is(true, H(c), 'passes: ' + one(c));

for (const c of [
  // into the project, whatever its folders are called (Windows review of #1253)
  `cat > /r/scratchpad/a ${X}`, `cat > D:/w/scratchpad/a ${X}`, `cd D:/w/scratchpad && cat > a ${X}`, `cat > D:/w/AppData/Local/Temp/a ${X}`,
  `cat > ${TMP}/a.bat ${X}\ncmd /c ${TMP}/a.bat`, `cat > ${TMP}/a.bat ${X}\ncmd.exe //c ${TMP}/a.bat`, `cat > ${TMP}/a.bat ${X}\nstart ${TMP}/a.bat`,
  `cat > notes.md ${X}`, `cat 1> notes.md ${X}`, `cat >| notes.md ${X}`, `cat >& notes.md ${X}`, `tee ${TMP}/a notes.md ${X}`,
  `cat > "/tmp/"../r/notes.md ${X}`, `S=${TMP}; cat > "$S"/../../r/n ${X}`, `(cat ${X}\n) > notes.md`, `{ cat ${X}\n} > notes.md`,
  `for i in 1; do cat ${X}\ndone > notes.md`, `cat <<'X' |\nhi\nX\ntee notes.md`, `cat <<'X' \\\n  > notes.md\nhi\nX`, `cat <<'X' | tee notes.md\nhi\nX`,
  `patch -p1 ${X}`, `cp /dev/stdin notes.md ${X}`, `dd of=notes.md ${X}`, `ed notes.md ${X}`, `crontab - ${X}`,
  `cat > ${TMP}/a ${X}\ncat > notes.md <<\\Y\nhi\nY`, `cat > ${TMP}/a ${X}\ncat > notes.md ${X}`,
  // a variable that is no temp folder any more, or cannot be read
  `S=${TMP}; for S in /r /q; do cat > $S/a ${X}\ndone`, `S=${TMP}; S+=/../../r; cat > $S/a ${X}`, `S=${TMP}; read S; cat > $S/a ${X}`,
  `S=${TMP}; cat > ${OPEN}S:+/r}/a ${X}`, `S=$(mktemp -d)/../../r; cat > $S/a ${X}`, `S="/tmp"/../r; cat > $S/a ${X}`,
  `S=$(mktemp ./n.XXXX); cat > $S ${X}`, `S=$(pwd); cat > $S/a ${X}`, `TMPDIR=/r; cat > $TMPDIR/a ${X}`, `cat > ${TMP}/$N ${X}`,
  `cd /r && cat > a.txt ${X}`, `cd ${TMP}; cd /r; cat > a.txt ${X}`, `(cd ${TMP}); cat > a.txt ${X}`, `cd ${TMP} && cat > ../../r/a ${X}`,
  `cd ${TMP} || cat > a.txt ${X}`, `cd ${TMP} && cat > a.sh ${X}\nbash a.sh`,
  `cd ${TMP}/none; cat > a ${X}`, `test -d q && cd ${T}; cat > a ${X}`, `(set -e; cd ${T}; ls); cat > a ${X}`, `V=$(ls; cd ${T}; pwd); cat > a ${X}`,
  `f() { ls; cd ${T}; }\ncat > a ${X}`, `# first; cd ${T}\ncat > a ${X}`, `echo "a; cd ${T}; b"\ncat > a ${X}`,
  `S=/r/docs; [ -d $S ] || S=${TMP}; cat > $S/a ${X}`, `if t; then S=/r; else S=${TMP}; fi; cat > $S/a ${X}`, `S=/r # was S=${TMP}\ncat > $S/a ${X}`, `echo S=${TMP}; cat > $S/a ${X}`,
  `cat <<'X' | sort -o notes.md\nhi\nX`, `cat <<'X' | uniq - notes.md\nhi\nX`, `exec > notes.md\ncat ${X}`, `exec 3> notes.md\ncat >&3 ${X}`,
  `{\ncat ${X}\necho b; } > notes.md`, `for i in 1; do\ncat ${X}\necho b; done > notes.md`, `# see <<A\ncat > notes.md ${X}\nA`,
  // `../x` out of the temp folder, from a folder that is not there, or with more `..` behind a name
  `cd ${WT} && cat > ${UP}r/a.md ${X}`, `cd ${TMP}/none/wt && cat > ../a.md ${X}`, `cd ${WT} && cat > ../b/../../../../../../../../../../r/a.md ${X}`, `cat > ../a.md ${X}`,
  `cd ${WT} && cat > ../a.sh ${X}\nbash ../a.sh`, `cd ${WT}; cd ..; cat > ../a.md ${X}`,
  `for i in 1; do\ncat ${X}\necho b; done | tee notes.md`, `if t; then\ncat ${X}\nfi > notes.md`, `{\ncat ${X}\necho "done <a>"; } >> notes.md`,
  // run by a shell
  `F=${TMP}/a.sh; cat > $F ${X}\n$F`, `F=${TMP}/a.sh; cat > $F ${X}\nchmod +x "$F" && "$F"`, `cat > ${TMP}/a.sh ${X}\nssh h "$(cat ${TMP}/a.sh)"`,
  `cat > ${TMP}/a.sh ${X}\neval "$(cat ${TMP}/a.sh)"`, `cat > ${TMP}/a.sh ${X}\nbash -c "${TMP}/a.sh --flag"`, `cat > ${TMP}/a.sh ${X}\ncat ${TMP}/a.sh |\n bash`,
  `cat > ${TMP}/a.sh ${X}\necho \`${TMP}/a.sh\``, `cat > ${TMP}/a.sh ${X}\ntimeout -k 5 60 ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nfind . -exec bash ${TMP}/a.sh {} +`,
  `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\ncat ${TMP}/a.sh | bash`, `cat > ${TMP}/a.sh ${X}\necho ${TMP}/a.sh | xargs bash`,
  `cat > ${TMP}/a.sh ${X}\nenv ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nnice -n 19 ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nsudo ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\n(${TMP}/a.sh)`,
  `cat > ${TMP}/a.sh ${X}\nif ${TMP}/a.sh; then ls; fi`, `cat > ${TMP}/a.sh ${X}\n"bash" ${TMP}/*.sh`, `cat > ${TMP}/a.sh ${X}\n$SHELL ${TMP}/a.sh`,
  `F=${TMP}/a.sh; cat > $F ${X}\nbash ${OPEN}F}`, `F=${TMP}/a.sh; cat > $F ${X}\nssh h 'bash -s' < ${TMP}/a.sh`, `S=${TMP}; cat > $S/a.sh ${X}\nchmod +x $S/a.sh; $S/a.sh`,
  `bash ${X}`, `$SHELL ${X}`, `"bash" ${X}`, `sudo -s ${X}`, `ssh h bash -s ${X}`, `git commit -F - ${X}`, `cat <<'X' | bash\nls\nX`,
  `cat <<'X' | (bash)\nls\nX`, `C=$(cat ${X}\n); eval "$C"`, `while read l; do bash -c "$l"; done ${X}`, `cat > >(bash) ${X}`,
  // the same in another letter case, with a blank in the name, and by the runners of macOS and Git Bash (2026-12-23)
  `cat > ${TMP}/a.bat ${X}\nCMD /c ${TMP}/a.bat`, `cat > ${TMP}/a.sh ${X}\nBASH ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/A.SH`, `cat > ${TMP}/A.sh ${X}\n${TMP}/a.sh`,
  `cat > "${TMP}/a b.bat" ${X}\ncmd /c "${TMP}/a b.bat"`, `cat > "${TMP}/a b.sh" ${X}\nbash "${TMP}/a b.sh"`, `cat > "${TMP}/a b.sh" ${X}\nbash ${TMP}/a\\ b.sh`,
  `cat > "${TMP}/a b.sh" ${X}\nbash -c "bash '${TMP}/A b.sh' --flag"`, `D=${TMP}; cat > "$D/a b.sh" ${X}\nbash "$D/a b.sh"`, `cat > "${TMP}/a b.sh" ${X}\ncat "${TMP}/a b.sh" | bash`,
  `cat > ${TMP}/a.command ${X}\nopen ${TMP}/a.command`, `cat > ${TMP}/a.sh ${X}\ntcsh ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\ncsh ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nbusybox sh ${TMP}/a.sh`, `cat > ${TMP}/a.bat ${X}\nwinpty ${TMP}/a.bat`,
  // cmd finds a.bat by `a`; wrappers of macOS and coreutils; a name quoted in its middle or written as a pattern (reviews of #1269)
  `cat > ${TMP}/a.bat ${X}\ncd ${TMP} && cmd /c a`, `cat > ${TMP}/a.sh ${X}\narch -arch arm64 ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\narch -x86_64 bash ${TMP}/a.sh`,
  `cat > ${TMP}/a.sh ${X}\ncaffeinate -t 60 -i bash ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\ngtimeout -k 5 60 bash ${TMP}/a.sh`,
  `cat > ${TMP}/ab.sh ${X}\nbash ${TMP}/a"b".sh`, `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/[a].sh`, `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/{a,b}.sh`,
  `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/[[:alpha:]].sh`, `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/{x/{a,c},b}.sh`, `cat > ${TMP}/ab.sh ${X}\nbash ${TMP}/{a[bc],x}.sh`, `cat > ${TMP}/a.bat ${X}\ncmd /c ${TMP}/{a,b}`,
  // not read to its end, too long, no heredoc
  `cat > ${TMP}/a <<'X'\nhi`, `cat > ${TMP}/a ${X}\n: ${'a '.repeat(30000)}`, 'ls',
  `echo "$(for i in 1; do\ncat ${X}\ndone)" > notes.md`, `echo "$(if true; then\ncat ${X}\nfi)" | bash`,
  // the second heredoc of a command stands in the quote, not the first; an apostrophe before it changes nothing (delta read of #1339)
  `cat > ${TMP}/a.md ${X}\necho "$(for i in 1; do\ncat ${X}\ndone)" > notes.md`, `cat > ${TMP}/a.md ${X}\necho "$(for i in 1; do\ncat ${X}\ndone)" | bash`,
]) is(false, H(c), 'holds: ' + one(c));

// quotes before the heredoc that are closed: an apostrophe inside double quotes, one in a comment (delta read of #1339)
for (const c of [`git commit -m "the operator's fix"; echo 'done'; cat > ${TMP}/a.md ${X}`, `# don't stop\ncat > ${TMP}/a.md ${X}`]) is(true, H(c), 'passes: ' + one(c));

// brackets and braces beside a runner that cannot name the written file (second read of #1277)
for (const c of ['bash run.sh "$' + '{arr[@]}"', "ssh host 'ls /srv/{a,b}'", "sh build.sh --set 'a={x,y}'", 'bash run.sh x[1] {b,c}.sh', 'if [ -d x ]; then bash run.sh; fi',
  `bash run.sh $${'{'}HOME} {a}`]) is(true, H(`cat > ${TMP}/a.sh ${X}\n${c}`), 'passes: ' + c);

// a temp folder from the environment that is the root or holds the project makes no file of the project a temp file
const inEnv = (dir, c) => {
  const keys = ['TMPDIR', 'TEMP', 'TMP'], was = keys.map((k) => process.env[k]);
  for (const k of keys) process.env[k] = dir;
  try { return needless('scratch-heredoc', c, 'auto', PROJ); } finally { keys.forEach((k, i) => { if (was[i] === undefined) delete process.env[k]; else process.env[k] = was[i]; }); }
};
const at = (p) => path.resolve(p).replace(/\\/g, '/');   // with a drive on Windows
for (const [dir, c] of [['/', `cat > ${at('/r/proj/a')} ${X}`], ['/', `cat > ${at('/q/a')} ${X}`], ['/r/proj', `cat > ${at('/r/proj/a')} ${X}`], ['/r', `cat > ${at('/r/proj/a')} ${X}`],
  ['/', `cat > $TMPDIR/r/proj/a ${X}`], ['/r/proj', `cat > $TMPDIR/a ${X}`], ['/r/proj', `D=$(mktemp -d); cat > $D/a ${X}`]]) is(false, inEnv(at(dir), c), `holds with the temp folder at ${dir}: ` + one(c));
for (const c of [`cat > ${at('/r/scratch/a')} ${X}`, `cat > $TMPDIR/a ${X}`, `cat > ${TMP}/a ${X}`]) is(true, inEnv(at('/r/scratch'), c), 'passes with a temp folder beside the project: ' + one(c));

// a project that itself lies in a temp folder: its files are the project's, the ones beside it are not
const inTemp = `${TMP}/wt`;
is(false, H(`cat > ${inTemp}/docs/a.md ${X}`, inTemp), 'holds: a file of a project that lies in a temp folder');
is(true, H(`cat > ${TMP}/a.md ${X}`, inTemp), 'passes: a temp file beside that project');
for (const c of [`cat > ${TMP}/a.bat ${X}\ncmd /c dir`, `cat > ${TMP}/a.sh ${X}\ngtimeout 5 wc ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\ncaffeinate -i ls`]) is(true, H(c), 'passes: ' + one(c));

const M = (c, p) => needless('text-trips-no-ask', c, 'auto', p);
const proj = (t) => { const d = fs.mkdtempSync(path.join(T, 'p-')); fs.mkdirSync(path.join(d, '.claude')); fs.writeFileSync(path.join(d, '.claude', 'settings.json'), t); return d; };
const P = proj(JSON.stringify({ permissions: { ask: ['Bash(git -C * push * main*)', 'Edit(x)'] } }));
const msg = 'git -C /r commit -m "fix: a\n\nthen push to main"';
for (const pre of ['', 'nice -n 19 ', 'timeout 60 ', 'timeout -s KILL 5 ', 'time ', 'GIT_EDITOR=true ', 'cd /r && ', 'if true; then ', '{ ']) is(false, M(pre + msg, P), 'message completes an ask rule: ' + (pre || '(bare)'));
is(true, M('git -C /r commit -m "fix: a\n\nCo-Authored-By: x"', P), 'a message that completes none passes');
is(true, M('git -C /r push origin main; git commit -m "a\nb"', P), 'the command itself is what the rule means: not a matter of the text');
is(false, M('git commit -m "a\nb"', proj('{broken')), 'settings that cannot be read keep the hold');
const t0 = Date.now(); M('git commit -m "' + ' push x'.repeat(7000) + '\n"', P); H(`cat > ${TMP}/a ${X}\n${'A=1 '.repeat(12000)}ls`); H(`cat > ${TMP}/a "${'\\"'.repeat(24000)} ${X}`);
// option words and empty lines in a row are read one way only (2026-12-23: two ways each, the time doubled with every repeat)
for (const [word, again] of [['timeout ', '-k -! '], ['nice ', '-n -5 '], ['arch ', '-e -d '], ['caffeinate ', '-t -w '], ['A=', '\n\nA=']]) H(`${word}${again.repeat(4000)} x\ncat > a ${X}`);
for (const long of [','.repeat(45000), '['.repeat(45000), '{'.repeat(45000), '{' + ','.repeat(45000), '{a}'.repeat(15000), '{a,b}'.repeat(9000), '{'.repeat(20000) + 'a' + '}'.repeat(20000)]) {
  const t1 = Date.now(); H(`cat > ${TMP}/a ${X}\nbash x ${long}`);
  is(true, Date.now() - t1 < 1000, `45,000 letters of ${long.slice(0, 5)} are read at once (${Date.now() - t1} ms)`);
}
is(true, Date.now() - t0 < 8000, `the longest text it reads stays below the guard's limit (${Date.now() - t0} ms)`);

console.log(`RESULT ${ok}/${ok + bad}`);
process.exit(bad ? 1 : 0);
