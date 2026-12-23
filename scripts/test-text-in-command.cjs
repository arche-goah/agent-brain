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
const { READERS } = require('../helpers/text-in-command.cjs');
let ok = 0, bad = 0;
const is = (want, got, name) => { if (want === got) { ok++; console.log('  OK   ' + name); } else { bad++; console.log(`  FAIL ${name}: ${got}`); } };
const one = (s) => s.replace(/\n/g, '\\n').slice(0, 90);
const H = READERS['scratch-heredoc'];
const X = "<<'X'\nhi\nX";
const TMP = '/tmp/x';
const OPEN = '$' + '{';   // a shell variable in braces, not one of this file

for (const c of [
  `cat > ${TMP}/a.txt ${X}`, `cat >> "${TMP}/a.txt" ${X}`, `cat <<'X' > ${TMP}/a\nhi\nX`, `tee -a ${TMP}/a ${X}`,
  `cat >| ${TMP}/a ${X}`, `S=${TMP}; mkdir -p $S; cat > $S/a.py ${X}\npython3 $S/a.py`, `export S="${TMP}"\ncat > "${OPEN}S}/a" ${X}`,
  `D=$(mktemp -d); cat > $D/a ${X}`, `cat > $TMPDIR/a ${X}`, `python3 - ${X}`, `node - a b ${X}`, `cd /r && nice -n 19 python3 - "$F" ${X}`,
  `python3 - <<'X' 2>&1 | grep -v a | head -3\nhi\nX`, `python3 - <<'X' 2>/dev/null || true\nhi\nX`, `python3 - > ${TMP}/o ${X}`,
  `for f in a b; do python3 - "$f" ${X}\ndone`, `cat > ${TMP}/a ${X}\nbash scripts/scan.sh`, `git status && cat > ${TMP}/a ${X}`,
  `cat > ${TMP}/a ${X}\ncat > ${TMP}/b ${X}`, `cat > ${TMP}/a <<-X\n\thi\n\tX`, `cat > ${TMP}/a <<'X'\r\nhi\r\nX\r\n`,
  `cd ${TMP} && cat > a.txt ${X}`, `S=${TMP}; cd "$S/wt"; ls\ncat >> d/a.md ${X}`,
  `cat > ${TMP}/m.md ${X}\ngrep -c hi ${TMP}/m.md | head -1`,
]) is(true, H(c), 'passes: ' + one(c));

for (const c of [
  // into the project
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
  // run by a shell
  `cat > ${TMP}/a.sh ${X}\nbash ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\ncat ${TMP}/a.sh | bash`, `cat > ${TMP}/a.sh ${X}\necho ${TMP}/a.sh | xargs bash`,
  `cat > ${TMP}/a.sh ${X}\nenv ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nnice -n 19 ${TMP}/a.sh`, `cat > ${TMP}/a.sh ${X}\nsudo ${TMP}/a.sh`,
  `cat > ${TMP}/a.sh ${X}\nif ${TMP}/a.sh; then ls; fi`, `cat > ${TMP}/a.sh ${X}\n"bash" ${TMP}/*.sh`, `cat > ${TMP}/a.sh ${X}\n$SHELL ${TMP}/a.sh`,
  `F=${TMP}/a.sh; cat > $F ${X}\nbash ${OPEN}F}`, `F=${TMP}/a.sh; cat > $F ${X}\nssh h 'bash -s' < ${TMP}/a.sh`, `S=${TMP}; cat > $S/a.sh ${X}\nchmod +x $S/a.sh; $S/a.sh`,
  `bash ${X}`, `$SHELL ${X}`, `"bash" ${X}`, `sudo -s ${X}`, `ssh h bash -s ${X}`, `git commit -F - ${X}`, `cat <<'X' | bash\nls\nX`,
  `cat <<'X' | (bash)\nls\nX`, `C=$(cat ${X}\n); eval "$C"`, `while read l; do bash -c "$l"; done ${X}`, `cat > >(bash) ${X}`,
  // not read to its end, too long, no heredoc
  `cat > ${TMP}/a <<'X'\nhi`, `cat > ${TMP}/a ${X}\n: ${'a '.repeat(30000)}`, 'ls',
]) is(false, H(c), 'holds: ' + one(c));

const M = READERS['text-trips-no-ask'];
const proj = (t) => { const d = fs.mkdtempSync(path.join(T, 'p-')); fs.mkdirSync(path.join(d, '.claude')); fs.writeFileSync(path.join(d, '.claude', 'settings.json'), t); return d; };
const P = proj(JSON.stringify({ permissions: { ask: ['Bash(git -C * push * main*)', 'Edit(x)'] } }));
const msg = 'git -C /r commit -m "fix: a\n\nthen push to main"';
for (const pre of ['', 'nice -n 19 ', 'timeout 60 ', 'time ', 'GIT_EDITOR=true ', 'cd /r && ', 'if true; then ', '{ ']) is(false, M(pre + msg, P), 'message completes an ask rule: ' + (pre || '(bare)'));
is(true, M('git -C /r commit -m "fix: a\n\nCo-Authored-By: x"', P), 'a message that completes none passes');
is(true, M('git -C /r push origin main; git commit -m "a\nb"', P), 'the command itself is what the rule means: not a matter of the text');
is(false, M('git commit -m "a\nb"', proj('{broken')), 'settings that cannot be read keep the hold');
const t0 = Date.now(); M('git commit -m "' + ' push x'.repeat(7000) + '\n"', P); H(`cat > ${TMP}/a "${'\\"'.repeat(24000)} ${X}`);
is(true, Date.now() - t0 < 8000, `the longest text it reads stays below the guard's limit (${Date.now() - t0} ms)`);

console.log(`RESULT ${ok}/${ok + bad}`);
process.exit(bad ? 1 : 0);
