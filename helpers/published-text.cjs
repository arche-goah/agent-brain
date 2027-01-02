#!/usr/bin/env node
/**
 * ONE answer to "what does this shell command publish, and which commands does it run?" for
 * every gate that looks at outgoing text — public-text-guard.cjs (names), instance-key-gate.cjs
 * (instance key, change level) and mechanism-guard.cjs (banned shortcuts).
 *
 * WHY (measured 2026-10-19 on the macOS instance): each of the three gates parsed `gh`/`git`
 * commands with its own regexes over the WHOLE command line, and each read text the command
 * only carries as data. The same day: the name guard blocked on a path and on a shell comment;
 * the mechanism guard on a commit message (fixed there on its own); the instance-key gate held
 * a plain `git commit` because its message quoted the PR command. Three gates, one class:
 * command words and message text were not told apart. This module tells them apart once.
 *
 * - shellSegments(cmd, ps): the command as the shell reads it — one word array per segment,
 *   each array carrying `.spans` ([start, end) of every word in `cmd`, quotes included).
 * - publishedText(cmd, ps): { texts, files, spans } — what reaches GitHub (flag and field
 *   values, the gh api endpoint, the commit message), the files handed over as text, and
 *   where in `cmd` the text values stand.
 * - invocations(cmd, ps, prog, subs, verbs): the segments that RUN a program (and subcommand);
 *   a program name inside a quoted message is part of one word and never counts.
 * - withoutPublished(cmd, ps): `cmd` with every published TEXT value blanked, everything else
 *   left byte for byte — for gates whose rules are regexes over the raw command. A value that
 *   can execute (`$(…)`, backquotes) stays.
 * Each returns null when the command cannot be read to the end (a heredoc, an unbalanced
 * quote): the caller falls back to its old whole-line reading — unsure means stricter.
 * PowerShell (`ps`) has no backslash escape: there a `\` is a path separator, as it is inside
 * bash double quotes unless it precedes `$`, a backquote, `"`, `\` or a newline.
 */

function unquote(s) {
  return s.replace(/^(['"])(.*)\1$/, '$2');
}

// A path as the shell wrote it, in the form node can open (docs/os-traps.md OS-19): on Windows
// `/c/...` becomes `C:/...`, any other `/...` goes through `cygpath -m`; elsewhere unchanged.
function nativePath(p) {
  const s = String(p);
  if (process.platform !== 'win32' || !s.startsWith('/')) return s;
  const m = /^\/([a-zA-Z])(\/|$)(.*)$/.exec(s);
  if (m) return m[1].toUpperCase() + ':/' + m[3];
  try {
    return require('child_process').execFileSync('cygpath', ['-m', s], { stdio: ['ignore', 'pipe', 'ignore'], timeout: 3000 }).toString().trim() || s;
  } catch (e) { return s; }
}

// `gh -R o/r pr merge 5`, `gh pr -R o/r merge 5` and `gh pr merge -R o/r 5` run like `gh pr merge 5 -R o/r` (measured
// 2026-12-23), but every gate looks for the subcommand right behind `gh`, and one for the number right behind the verb: a
// merge, a post or a new PR in one of these forms was no call for them (review of #1136). The text is put into the one
// order they know - quotes, a heredoc and `bash -c '...'` need no reading for that. pretool-dispatcher.cjs hands every gate
// this text; what runs is the command as it was written.
// A blank or a continued line, never a bare line end: with it the first word of the NEXT command was read as gh's verb, and
// "gh browse -R o/r" on the line before hid a merge from every gate (second read of #1219).
const GAP = '(?:[^\\S\\r\\n]|\\\\\\r?\\n|`\\r?\\n)+';
const GH_GLOBAL = `(?:-R(?:=|${GAP})?|--(?:repo|hostname)(?:=|${GAP}))(?!\\\\\\r?\\n)(?:"[^"\\n]*"|'[^'\\n]*'|[^\\s;&|()<>"']+)`;
const GH_CALL = new RegExp(`((?<![\\w.-])gh(?:\\.exe)?["']?)((?:${GAP}${GH_GLOBAL})*)(${GAP}[a-z][a-z-]*)(?=[\\s;&|)"'\`\\\\]|$)((?:${GAP}${GH_GLOBAL})*)` +
  `(?:(${GAP}[a-z][a-z-]*)(?=[\\s;&|)"'\`\\\\]|$)((?:${GAP}${GH_GLOBAL})*)(${GAP}(?:"#?\\d+"|'#?\\d+'|\\d+)(?=[\\s;&|)"'\`]|$))?)?`, 'gi');
function ghOrder(cmd) {
  if (!/\bgh\b/i.test(cmd) || !/\s(?:-R|--repo|--hostname)/.test(cmd)) return cmd;
  return cmd.replace(GH_CALL, (all, gh, f1, sub, f2, verb = '', f3 = '', nr = '') => {
    if (!f1 && !(f2 && verb) && !(f3 && nr)) return all;
    const flags = (f1 + f2 + f3).replace(new RegExp(`(${GAP}-R)(?:=|${GAP})?`, 'g'), '$1 ');
    return gh + sub + verb + nr + flags;
  });
}

/** The `)` that closes the `(` at `from`; a parenthesis in quotes closes nothing (`"$(grep -c '(' f)"`, second read of
 *  #1231). Where the quotes do not add up (an apostrophe in a comment) every parenthesis counts, as before. */
function closing(cmd, from, ps) {
  let depth = 0; let q = '';
  for (let j = from; j < cmd.length; j++) {
    const c = cmd[j];
    if (q === "'") { if (c === "'") q = ''; continue; }
    if (c === '\\' && !ps) { j++; continue; }
    if (c === '"' || c === "'") { q = q === c ? '' : (q || c); continue; }
    if (!q && c === '(') depth++;
    else if (!q && c === ')' && --depth === 0) return j;
  }
  depth = 0;
  for (let j = from; j < cmd.length; j++) if (cmd[j] === '(') depth++; else if (cmd[j] === ')' && --depth === 0) return j;
  return cmd.length;
}

/** PowerShell: the index behind the block comment `<# … #>` that opens at `i`, 0 when none does. One that never closes is a
 *  parse error, nothing runs, and it is read as before. */
function blockComment(cmd, i) {
  const end = cmd.startsWith('<#', i) ? cmd.indexOf('#>', i + 2) : -1;
  return end < 0 ? 0 : end + 2;
}

/** `here`: only the first command is read, and a heredoc or here-string operator is the redirect it is. The reader finds the
 *  end of that command itself, so nothing behind it - a heredoc's body, the next command - has a say. Without it a command
 *  with a heredoc is not readable (null), because its body is no command. `glued`: PowerShell's `<<` inside a word is the letters
 *  it is there. Asked for by the push gate alone, beside its other reading: for every other guard null means the whole command. */
function shellSegments(cmd, ps, here, glued) {
  const segs = [Object.assign([], { spans: [], redirects: [] })];
  let word = null; // null = between words
  let start = -1;
  let q = '';
  let i = 0;
  const cur = () => segs[segs.length - 1];
  // a redirect in the word, seen while the quotes are still known: `keep` is the word in front of it (null = none, `2>`),
  // `fd` a word only some shells take for a file number (`{a}>`: not bash 3 nor PowerShell; `12>`: not zsh; `*>`: PowerShell alone), `opEnd` the length
  // of the word behind its last operator (nothing after it = the next word is the file)
  let redirect = null;
  const begin = (i) => { if (word === null) { word = ''; start = i; } };
  const push = (end) => {
    if (word !== null) {
      cur().push(word); cur().spans.push([start, end]);
      cur().redirects.push(redirect && { keep: redirect.keep, fd: redirect.fd, open: redirect.opEnd === word.length, lit: redirect.lit, whole: redirect.whole });
    }
    word = null; redirect = null;
  };
  // PowerShell: behind a `--%` that stands without quotes a sign is a letter, up to the line's end, a `|` or a `&&`
  const verbatim = () => ps && cur().some((w, k) => w === '--%' && cmd.slice(...cur().spans[k]) === '--%');
  // PowerShell: a sign opens a redirect at the start of a word, behind a stream number, `*` or `2>&1`, and behind a quoted
  // text; inside a bare word it is a letter (`-ox>`, `x<<`), and the next word stays a word (measured on Windows PowerShell
  // 5.1, review of #1291). 1 = a letter as measured, 2 = a quote or a bracket closes in front of it (`-o'x'>`, not measured), 3 = no word in front and still a letter (`*<`, `7>`).
  // The reading as a redirect counts beside it, so no push goes free on this.
  const letter = () => ps && (cmd[i - 1] === '`' || verbatim());
  const lit = () => {
    if (!ps || word === null || (redirect && redirect.last === i - 1) || /[<>]&\d$/.test(word)) return 0;
    if (word === cmd.slice(start, i) && /^(?:\d*|[&*]|\{\w+\})$/.test(word)) return /^(?:\d+|\*)$/.test(word) && (cmd[i] === '<' || !/^[1-6*]$/.test(word)) ? 3 : 0;   // streams are 1 to 6 and `*`, in front of `>`
    return !/['")}]/.test(cmd[i - 1]) ? 1 : /['"]/.test(cmd[start]) ? 0 : 2;
  };
  // PowerShell: a `<#` glued behind a word opens a comment where a token has just ended: behind a whole quoted text or a script
  // block, and behind anything in an expression (`$x<# c #>; git push`, `$o=<# c #> git push`); in a bare argument (`echo a<#b`,
  // `Write-Host $x<#b`) it is letters. Read as letters everywhere, the `#` of the closing sign then hid the rest of the line:
  // 13 pushes that run (measured on Windows PowerShell 5.1, review of #1333).
  const tokenEnded = () => {
    const raw = cmd.slice(start, i);
    if (/^(?:'(?:[^']|'')*'|"(?:[^"`]|`[^]|"")*"|\{[^]*\}|\})$/.test(raw)) return true;
    // a comment that holds a git or gh call of its own is never dropped on a guess about the statement (deep read of #1366)
    if (/[;&|\n({][^]*\b(?:git|gh)\b/.test((/^<#[^]*?#>/.exec(cmd.slice(i)) || [''])[0])) return false;
    const k = cur().findIndex((w) => /[^{(]/.test(w));
    const at = k < 0 ? start : cur().spans[k][0];
    if (cmd[at] !== '{' && /(?:^|[^&])&\s*$/.test(cmd.slice(Math.max(0, at - 20), at))) return false;   // `& $tool<#b`: a call, and letters behind it
    // behind `$o =` the statement is what follows the sign: a value or a call (Windows review of #1366: 784 of 19,376 pushes)
    const said = cmd.slice(at, i).replace(/<#[^]*?#>/g, ' ')
      .replace(/^[{(]*(?:(?:\[[^\]=]+\])*\$(?:[\w:.]+|\{[^}]+\})(?:\[[^\]]*\])*\s*[-+*\/%?]{0,2}=(?!=)\s*)+/, '');
    return said === '' || /^[{(\s]*[$\d@['"]/.test(said);
  };
  const done = () => here && cur().length > 0;
  const next = () => segs.push(Object.assign([], { spans: [], redirects: [] }));
  for (; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; else word += c; continue; }
    // a backslash before a newline is a line continuation: the shell removes both (review of agent-brain #680,
    // 2026-11-26, Windows: `gh \` + `pr comment 5 --body x` on the next line read as the word "\npr", no gh post)
    if (c === '\\' && !ps && (cmd[i + 1] === '\n' || (cmd[i + 1] === '\r' && cmd[i + 2] === '\n'))) {
      const end = i + (cmd[i + 1] === '\r' ? 2 : 1);
      if (redirect && redirect.last === i - 1) redirect.last = end;   // an operator goes on over the line's end
      i = end;
      continue;
    }
    // PowerShell's continuation is a backtick before the newline (second read of #1231: the `-R` on the next line was lost)
    if (c === '`' && ps && !q && /^\r?\n/.test(cmd.slice(i + 1, i + 3))) { i += cmd[i + 1] === '\r' ? 2 : 1; continue; }
    if (c === '\\' && !ps && (!q || /[$`"\\\n]/.test(cmd[i + 1] || ''))) {
      begin(i);
      word += cmd[i + 1] || '';
      i++;
      continue;
    }
    if (c === '$' && cmd[i + 1] === '(') {
      const j = closing(cmd, i + 1, ps);
      if (j >= cmd.length || /<</.test(cmd.slice(i, j + 1).replace(/\(\([^()]*\)\)/g, ''))) return null;   // `$((1<<2))` is a shift
      begin(i);
      word += cmd.slice(i, j + 1);
      i = j;
      continue;
    }
    if (q === '"') { if (c === '"') q = ''; else word += c; continue; }
    if (c === "'" || c === '"') { begin(i); q = c; if (redirect) redirect.opEnd = -1; continue; }   // `<<<""`: an empty file word is one
    if (ps && blockComment(cmd, i) && (word === null || tokenEnded()) && !verbatim()) { push(i); i = blockComment(cmd, i) - 1; continue; }
    if (c === '<' && cmd[i + 1] === '<' && !here && !(glued && (letter() || lit()))) return null; // heredoc / here-string
    if (c === '#' && word === null) {
      if (done()) return [cur()];
      while (i < cmd.length && cmd[i] !== '\n') i++;
      next();
      continue;
    }
    // `2>&1`, `>&2` and `&>file` are redirects: the command goes on behind them
    if (c === '&' && (/[<>]/.test(cmd[i - 1] || '') || cmd[i + 1] === '>')) { if (cmd[i + 1] === '>' && !verbatim()) push(i); begin(i); word += c; if (redirect) redirect.opEnd = word.length; continue; }
    // `<(cmd)` and `>(cmd)` are one word, the file they stand for
    if (here && c === '(' && /^[<>]$/.test(word || '') && /[<>]/.test(cmd[i - 1])) {
      const j = closing(cmd, i, ps);
      if (j >= cmd.length) return null;
      word += cmd.slice(i, j + 1); redirect = null; i = j;
      continue;
    }
    if (c === '\n' || /[;&|()]/.test(c)) { push(i); if (done()) return [cur()]; next(); continue; }
    if (/\s/.test(c)) { push(i); continue; }
    begin(i);
    if (redirect && c === '-' && /<<$/.test(word) && word.length === redirect.opAt + 2 && redirect.opEnd === word.length) redirect.opEnd++;   // `<<- E`
    if (/[<>]/.test(c) && !letter()) {
      const sure = lit();
      const bare = word === cmd.slice(start, i).replace(ps ? /`\r?\n/g : /\\\r?\n/g, '') && /^(?:\d*|[&*]|\{\w+\})$/.test(word);
      redirect = redirect || { keep: bare ? null : word, fd: bare && (/^(?:\d\d+|\{\w+\})$/.test(word) || (word === '*' && !ps)) ? word : null };
      if (redirect.last !== i - 1) redirect.opAt = word.length;   // where this operator begins
      if (sure) { redirect.lit = sure; if (bare && redirect.last === undefined) redirect.whole = true; }   // no word in front, and still a word itself: `*<`, `7>`
      redirect.last = i;
      redirect.opEnd = word.length + 1;
    }
    word += c;
  }
  if (q) return null;
  push(cmd.length);
  return segs.filter((s) => s.length);
}

/** The words of a segment from `from` on as the program gets them: without redirects and their files. `'x>'` is a word, `x >` is
 *  not, and only the segment still knows which (Windows review of #1291: cut from the unquoted words, a push option that
 *  ends in `>` took the remote with it). `keepFd`: which of the words in front of a sign this shell does not take for a file number.
 *  `lit`: PowerShell signs up to this grade are letters (see `lit` in the reader). */
function withoutRedirects(seg, from = 0, keepFd = null, lit = 0) {
  const out = [];
  for (let i = from; i < seg.length; i++) {
    const r = seg.redirects[i];
    if (!r) { out.push(seg[i]); continue; }
    if (r.lit && r.lit <= lit) { if (r.keep !== null || r.whole) out.push(seg[i]); continue; }
    if (r.keep !== null) out.push(r.keep); else if (keepFd && r.fd && keepFd.test(r.fd)) out.push(r.fd);
    while (seg.redirects[i] && seg.redirects[i].open) i++;   // `> a> b`: the file's word may open the next redirect
  }
  return out;
}

/** Every way a shell reads those words: bash 4 first, then those to whom `{a}>`, `12>` or `*>` is a word and a redirect, where
 *  the segment has such a form. */
function redirectReadings(seg, from = 0) {
  const odd = ['{', '\\d', '*'].filter((c) => seg.redirects.some((r) => r && r.fd && (c === '\\d' ? /^\d/.test(r.fd) : r.fd[0] === c)));
  const sets = odd.reduce((all, c) => all.concat(all.map((x) => x + c)), ['']).slice(1);   // alone and together
  const fds = [null, ...sets.map((x) => new RegExp(`^[${x}]`))];
  return (seg.redirects.some((r) => r && r.lit) ? [0, 1, 2, 3] : [0]).flatMap((lit) => fds.map((fd) => withoutRedirects(seg, from, fd, lit)));
}

const GH_TEXT = new Set(['--title', '-t', '--body', '-b', '--notes', '-n', '--subject', '--message', '-m', '--description', '--desc']);
const GH_FIELD = new Set(['-f', '--raw-field', '--field']);
const GH_FILE = new Set(['--body-file', '--notes-file', '--input', '--file']);

// The ONE list of gh subcommands that put text on GitHub (weak-checks run 2026-11-29, finding 15: public-text-guard
// and conditional-order-gate each kept their own list, neither knew `gist`, the first not `repo edit` or `label`, and a
// name went public through `gh gist create --public`, `gh repo edit --description`, `gh label create`). Read by every
// gate that asks "does this command publish?"; `gh api` with a field or a writing method is judged by the caller.
const GH_WRITES = {
  pr: ['create', 'comment', 'edit', 'review', 'close', 'reopen', 'merge'],
  issue: ['create', 'comment', 'edit', 'close', 'reopen', 'transfer'],
  release: ['create', 'edit', 'upload'],
  gist: ['create', 'new', 'edit'],
  repo: ['create', 'new', 'edit', 'fork', 'rename'],
  label: ['create', 'edit', 'clone'],
  workflow: ['run'],
};
// `-d` is the description only here (in `gh pr create` it is --draft, a flag without a value).
const GH_DESC_D = new Set(['gist', 'label', 'repo']);
// The positional words a subcommand publishes: a gist's files, a label's or a new repo's name.
const GH_POS_FILES = { gist: ['create', 'new', 'edit'] };
const GH_POS_TEXT = { label: ['create', 'edit'], repo: ['create', 'new', 'rename'] };
// Flags of those subcommands that take a value, so the value is not read as a positional word.
const GH_VALUE_FLAGS = new Set(['-R', '--repo', '-c', '--color', '--visibility', '--template', '-h', '--homepage',
  '-s', '--source', '-r', '--remote', '--team', '-l', '--license', '-g', '--gitignore', '--add-topic', '--remove-topic', '--default-branch']);
function ghWrites(words) {
  const w = words || [];
  const g = w.findIndex((x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '') === 'gh');
  if (g < 0) return null;
  const sub = w[g + 1];
  const verb = w[g + 2];
  return GH_WRITES[sub] && GH_WRITES[sub].includes(verb) ? { sub, verb, at: g } : null;
}

// The quote and runner patterns ranTexts needs (the same as public-text-guard.cjs, which reads them from here).
const QUOTED_RX = /"(?:[^"\\]|\\.)*"|'[^']*'/g;
const RUNS_RX = /\b(?:ba|z|da)?sh\s+(?:-\w+\s+)*-[a-z]*c[a-z]*\b|\beval\b|\$\(|`/;
// What the shell RUNS of a quoted text is read where it runs, not everywhere (2026-11-18, macOS instance, measured
// with the pinned guard: 7 of 14 core fixtures refused on a hand run - one `$(` anywhere in a script turned EVERY
// quoted probe argument (`pr_probe "…" "gh pr create -R o/lab --fill"`) into a command). Read as commands: the body
// of each `$( … )` and each backtick pair, anywhere (also inside double quotes), and the quoted parts of a segment
// whose OWN command is `sh -c` / `eval`. A quoted argument of any other command stays data.
const RUNNER = /\b(?:ba|z|da)?sh\s+(?:-\w+\s+)*-[a-z]*c[a-z]*\b|\beval\b/; // `-c`, also combined (`-lc`, `-ec`)
// The shell's own reading, char by char: nothing runs inside single quotes, a backslash makes the next char text
// (outside single quotes), `$(` and a backtick run their body outside quotes and inside double quotes.
function substitutions(cmd, ps) { return substitutionSpans(cmd, ps).map(([a, b]) => cmd.slice(a, b)); }
/** Where those bodies stand: [[from, to]]. PowerShell (`ps`): the backtick is the escape and runs nothing, a backslash is a
 *  letter, `@'…'@` is text and `@"…"@` runs its `$(…)` whatever quotes stand in it. `comments`: a `#` at the start of a word
 *  takes its line out - not asked for where a heredoc runs its body, there a `#` is a letter. */
function substitutionSpans(cmd, ps, comments) {
  const out = [];
  const escape = ps ? '`' : '\\';
  let q = '';
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; continue; }
    if (c === escape) { i++; continue; }
    const doc = ps && !q && c === '@' && /^@(['"])\r?\n/.exec(cmd.slice(i, i + 4));
    if (doc) {
      const end = cmd.indexOf(`\n${doc[1]}@`, i + 2); const to = end < 0 ? cmd.length : end;
      if (doc[1] === '"') out.push(...substitutionSpans(cmd.slice(i + 2, to).replace(/['"]/g, ' '), ps).map(([a, b]) => [a + i + 2, b + i + 2]));
      i = to + 2;
      continue;
    }
    if (c === '"') { q = q === '"' ? '' : '"'; continue; }
    if (c === "'" && !q) { q = "'"; continue; }
    if (comments && ps && !q && (i === 0 || /(?:[\s;&|(){}]|#>)$/.test(cmd.slice(Math.max(0, i - 2), i))) && blockComment(cmd, i)) { i = blockComment(cmd, i) - 1; continue; }
    if (comments && c === '#' && !q && (i === 0 || /[\s;&|()]/.test(cmd[i - 1]))) { i = cmd.indexOf('\n', i); if (i < 0) break; continue; }
    if (c === '$' && cmd[i + 1] === '(') {
      let depth = 0, j = i + 1, iq = '';
      for (; j < cmd.length; j++) {
        const d = cmd[j];
        if (iq === "'") { if (d === "'") iq = ''; continue; }
        if (d === escape) { j++; continue; }
        if (d === '"' || d === "'") { iq = iq === d ? '' : (iq || d); continue; }
        if (iq) continue;
        if (d === '(') depth++;
        else if (d === ')' && --depth === 0) break;
      }
      out.push([i + 2, j]);
      i = j;
    } else if (c === '`') {
      const j = cmd.indexOf('`', i + 1);
      if (j === -1) break;
      out.push([i + 1, j]);
      i = j;
    }
  }
  return out;
}
/** The PowerShell command without its comments, a blank for a block comment: what stands in one never runs, sets nothing and
 *  names nothing. A `#` or `<#` in a quoted text, a here-string or a word is none. With `--%` or a typographic quote this reader is not
 *  sure, nor with a `<#` or `$(` inside a word, or a `#` there that has a quote behind it in its line, and the command comes back as it stands. Behind a quote or a comment that never closes nothing is taken out (a parse
 *  error, nothing runs). */
function withoutCommentsPs(cmd) {
  if (!cmd.includes('#') || /--%|[\u2018-\u201f]/.test(cmd)) return cmd;
  let out = '';
  const outer = [];      // the round brackets open in the text around each `$(` that stands in double quotes
  let q = ''; let depth = 0;
  let start = true;      // a comment opens where a word may start
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; out += c; continue; }
    if (c === '`') {   // a line end behind it joins the lines: a word goes on, between words the next may start
      const end = /^`(?:\r\n|[^])?/.exec(cmd.slice(i, i + 3))[0];
      out += end; i += end.length - 1; start = start && /[\r\n]$/.test(end);
      continue;
    }
    const whole = c === '$' && /^\$(?:\$|\{(?:`[^]|[^}`])*\})/.exec(cmd.slice(i, i + 300));   // `$$` and `${n}`: one piece, no word starts in or behind it
    if (whole) { out += whole[0]; i += whole[0].length - 1; start = false; continue; }
    if (q) {
      if (c === '$' && cmd[i + 1] === '(') { outer.push(depth); q = ''; depth = 0; out += '$('; i++; start = true; continue; }
      if (c === '"') q = '';
      out += c;
      continue;
    }
    const here = c === '@' && /^@(['"])[ \t]*\r?\n/.exec(cmd.slice(i, i + 200));
    const end = here ? cmd.indexOf(`\n${here[1]}@`, i + here[0].length - 1) : -1;
    if (end >= 0) {   // one that never closes is read as a plain quote
      out += cmd.slice(i, end + 3); i = end + 2; start = false;
      continue;
    }
    if (start && blockComment(cmd, i)) { out += ' '; i = blockComment(cmd, i) - 1; continue; }
    if (start && cmd.startsWith('<#', i)) return out + cmd.slice(i);
    if (start && c === '#') {
      while (i + 1 < cmd.length && !/[\r\n]/.test(cmd[i + 1])) i++;
      continue;
    }
    // inside a word: `5<# x #>` holds a comment, `5#x` is one in an expression and a letter in an argument, and in `?$(#x)` PowerShell
    // 5.1 sees none (measured by the Windows instance, review of #1334). `#` is let stand; where it could mislead, the whole command
    if (!start && (cmd.startsWith('<#', i) || cmd.startsWith('$(', i) || /^#[^\r\n"']*["']/.test(cmd.slice(i, i + 2000)))) return cmd;
    if (c === "'" || c === '"') q = c;
    else if (c === '(') depth++;
    else if (c === ')' && depth) depth--;
    else if (c === ')' && outer.length) { q = '"'; depth = outer.pop(); }
    start = /[\s;&|(){},]/.test(c);
    out += c;
  }
  return out;
}
/** The Bash command without its heredocs that have a quoted end word: body, end line and opener are gone, for nothing runs in
 *  them - unless a program reads them as a script, that is the caller's question. An opener counts only where the shell takes
 *  it for one, not in a quoted text, a comment or the body of another heredoc (review of #1304: `echo "<<'EOF'"` hid the push
 *  behind it). Where this reader is not sure - an end word half quoted, no end line - the command comes back as it stands. */
function withoutQuotedHeredocs(cmd) {
  let out = '';
  const outer = [];      // the quotes around each open `$(`
  let q = ''; let depth = 0;
  let waiting = [];      // the heredocs opened in this line
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; out += c; continue; }
    if (c === '\\') { out += cmd.slice(i, i + 2); i++; continue; }
    if (q === "$'") { if (c === "'") q = ''; out += c; continue; }
    if (c === '$' && cmd[i + 1] === '(') { outer.push([q, depth]); q = ''; depth = 0; out += '$('; i++; continue; }
    if (c === '"') { q = q ? '' : '"'; out += c; continue; }
    if (q) { out += c; continue; }
    if (c === "'") q = cmd[i - 1] === '$' ? "$'" : "'";
    else if (c === '(') depth++;
    else if (c === ')' && depth) depth--;
    else if (c === ')' && outer.length) [q, depth] = outer.pop();
    else if (c === '#' && (i === 0 || /[\s;&|()]/.test(cmd[i - 1]))) {
      const end = (cmd.indexOf('\n', i) + 1 || cmd.length + 1) - 1;
      out += cmd.slice(i, end); i = end - 1;
      continue;
    } else if (cmd.startsWith('<<<', i)) { out += '<<<'; i += 2; continue; }
    else if (cmd.startsWith('<<', i)) {
      const m = /^<<(-?)[ \t]*(?:'([^'\n]+)'|"([^"\\$`\n]+)"|\\([\w-]+)|([\w.-]+))(?=[\s;&|()<>]|$)/.exec(cmd.slice(i));
      if (!m) return cmd;
      const quoted = m[2] || m[3] || m[4];
      waiting.push({ tabs: m[1], word: quoted || m[5], quoted });
      out += quoted ? ' ' : m[0];
      i += m[0].length - 1;
      continue;
    } else if (c === '\n' && waiting.length) {
      let at = i + 1;
      out += c;
      for (const h of waiting) {
        const from = at; let line = null;
        while (line !== h.word) {
          if (at >= cmd.length) return cmd;
          const end = (cmd.indexOf('\n', at) + 1 || cmd.length + 1) - 1;
          line = cmd.slice(at, end).replace(/\r$/, '');
          if (h.tabs) line = line.replace(/^\t+/, '');
          at = end + 1;
        }
        if (!h.quoted) out += cmd.slice(from, at);
      }
      waiting = []; i = at - 1;
      continue;
    }
    out += c;
  }
  return waiting.length ? cmd : out;
}
/** Does no program of this Bash command, nor of a substitution in it, run a text it is handed? Then a heredoc with a quoted end
 *  word is only written or sent. Any other program (`bash`, `ssh`, a script just written) may run it, and its body stays judged. */
const RUNS_NO_TEXT = /^(?:cat|tee|cd|echo|printf|git|gh|ls|mkdir|rm|head|tail|wc|grep|sleep|true)$/;
// git and gh start a program too, and a text written to a shell start file runs later (Windows review of #1333, 11 forms)
const RUNS_IT_AFTER_ALL = new RegExp(['\\balias\\.', 'hooks[\\\\/]', '\\.husky[\\\\/]', '\\bgh(?:\\.exe)?\\s+(?:codespace|cs|alias)\\b', '\\bforeach\\b', '\\bbisect\\s+run\\b',
  '(?:^|\\s)(?:-x|--exec|--extcmd)', '\\b(?:core|sequence|credential|diff|filter)\\.\\S*(?:editor|pager|sshcommand|hookspath|helper|external|command|clean|smudge)\\b',
  '\\b(?:GIT_\\w*)?(?:EDITOR|PAGER|SSH|SSH_COMMAND|ASKPASS|EXTERNAL_DIFF|VISUAL)=',
  '\\.(?:bash_profile|bash_login|bash_logout|bashrc|profile|zshrc|zprofile|zshenv|zlogin)\\b'].join('|'), 'i');
function runsNoText(cmd) {
  const segs = RUNS_IT_AFTER_ALL.test(cmd) ? null : shellSegments(cmd);
  return Boolean(segs) && segs.every((s) => RUNS_NO_TEXT.test(s.find((w) => !/^\w+=/.test(w)) || 'cd'))
    && substitutionSpans(cmd).every(([a, b]) => runsNoText(cmd.slice(a, b)));
}

// The texts the shell runs inside the command: `$( )` / backtick bodies and the quoted text of an `sh -c` / `eval`
// segment. Their published text is read too (review of this PR, the Windows instance 2026-11-18: a named post run
// through `bash -c '…'` or `echo "$(…)"` was judged a write, but its body was read from the outer command only).
function ranTexts(cmd) {
  if (!RUNS_RX.test(cmd)) return [];
  const ran = substitutions(cmd);
  for (const s of require('./shell-segments.cjs').segments(cmd)) if (RUNNER.test(s.replace(QUOTED_RX, '""'))) ran.push(...[...s.matchAll(QUOTED_RX)].map((m) => m[0].slice(1, -1)));
  return ran;
}
// any case: GH.exe and Gh run gh on Windows and on a case-insensitive macOS volume (delta review of #1048)
const isGh = (x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '').toLowerCase() === 'gh';
function publishedText(cmd, ps, inner = false) {
  const segs = shellSegments(cmd, ps);
  if (!segs) return null;
  const texts = [];
  const files = [];
  const spans = [];
  let stdin = 0; // text handed over on stdin (`--body-file -`, `-F -`, `key=@-`): the guard cannot read it
  // `$(cat <file>)` hands a file over; any other `$(...)` is unknown and stays text to check
  const value = (v, span) => {
    texts.push(v.replace(/\$\(\s*cat\s+("[^"]+"|'[^']+'|[^)\s]+)\s*\)/g,
      (m, f) => { files.push(unquote(f)); return ' '; }));
    if (span) spans.push(span);
  };
  const field = (kv, span) => {
    const at = kv.indexOf('=');
    const v = at < 0 ? kv : kv.slice(at + 1);
    if (v.startsWith('@')) { if (v !== '@-') files.push(v.slice(1)); else stdin++; } else value(v, span);
  };
  for (const w of segs) {
    const sp = w.spans;
    const gh = w.findIndex(isGh); // `gh`, `/opt/homebrew/bin/gh`, `gh.exe` (macOS deep review of #1043, 2026-12-14)
    const git = w.indexOf('git');
    if (gh >= 0 && (git < 0 || gh < git)) {
      const api = w[gh + 1] === 'api';
      const sub = w[gh + 1];
      const verb = w[gh + 2];
      const posFiles = (GH_POS_FILES[sub] || []).includes(verb);
      const posText = (GH_POS_TEXT[sub] || []).includes(verb);
      let positional = 0;
      for (let i = gh + 1; i < w.length; i++) {
        const a = w[i];
        const eq = a.startsWith('--') ? a.indexOf('=') : -1;
        const flag = eq > 0 ? a.slice(0, eq) : a;
        const inline = eq > 0 ? a.slice(eq + 1) : null;
        let at = i;
        const next = () => (inline !== null ? inline : w[at = ++i]);
        let v;
        if (api && i === gh + 2 && !a.startsWith('-')) texts.push(a); // the endpoint names public paths
        else if ((posFiles || posText) && GH_VALUE_FLAGS.has(flag) && inline === null) i++; // its value is no positional
        else if (i > gh + 2 && !a.startsWith('-') && (posFiles || posText)) {
          positional++;
          // a gist's files are published as they are (`gh gist edit <id> <file>`: the id is no file); a label's or a new
          // repo's name is public text
          if (posFiles && !(verb === 'edit' && positional === 1)) { if (a !== '-') files.push(a); else stdin++; }
          else if (posText && positional === 1) value(a, sp[i]);
        } else if (GH_TEXT.has(flag) || (flag === '-d' && GH_DESC_D.has(sub))) { if ((v = next()) !== undefined) value(v, sp[at]); }
        else if (GH_FIELD.has(flag)) { if ((v = next()) !== undefined) field(v, sp[at]); }
        else if (flag === '-F') {
          if ((v = next()) === undefined) continue;
          if (api || v.includes('=')) field(v, sp[at]); else if (v !== '-') files.push(v); else stdin++; // gh pr -F = --body-file
        } else if (GH_FILE.has(flag)) { if ((v = next()) !== undefined) { if (v !== '-') files.push(v); else stdin++; } }
      }
    } else if (git >= 0) {
      for (let i = git + 1; i < w.length; i++) {
        const a = w[i];
        let v;
        if (a === '-C' || a === '-c') { i++; continue; }
        if (a === '--message' || /^-[a-zA-Z]*m$/.test(a)) { if ((v = w[++i]) !== undefined) value(v, sp[i]); }
        else if (a.startsWith('--message=')) value(a.slice(10), sp[i]);
        else if (/^-m./.test(a)) value(a.slice(2), sp[i]);
        else if (a === '-F' || a === '--file') { if ((v = w[++i]) !== undefined) { if (v !== '-') files.push(v); else stdin++; } }
        else if (a.startsWith('--file=')) files.push(a.slice(7));
      }
    }
  }
  // what the shell RUNS inside the command is published too (2026-11-18, review of agent-brain #615: a post through
  // `bash -c '…'` or `$( )` passed every gate that reads published text - their body was read from the outer command)
  if (!inner) {
    for (const t of ranTexts(cmd)) {
      const r = publishedText(t, ps, true);
      if (r) { texts.push(...r.texts); files.push(...r.files); stdin += r.stdin; }
    }
  }
  return { texts, files: files.map((f) => expandVars(f, cmd) ?? f), spans, stdin };
}

// `$VAR` / `${VAR}` in a handed file path, resolved as the shell would: an assignment in the same
// command first, then the environment. null while a variable stays unknown (the caller says so).
// Measured 2026-10-28 (Windows instance of another brain): `--body-file "$S/pr156-comment.md"`
// was read literally, the instance key in the file went unseen and the post was blocked.
function expandVars(f, cmd) {
  let unknown = false;
  const out = String(f).replace(/\$(?:\{(\w+)\}|(\w+))/g, (all, a, b) => {
    const name = a || b;
    const set = [...String(cmd).matchAll(new RegExp(`(?:^|[;&|\\s])${name}=("[^"]*"|'[^']*'|[^\\s;&|]+)`, 'g'))].pop();
    if (set) return unquote(set[1]);
    if (process.env[name] !== undefined) return process.env[name];
    unknown = true;
    return all;
  });
  return unknown ? null : out;
}

function invocations(cmd, ps, prog, subs, verbs, inner = false) {
  const segs = shellSegments(cmd, ps);
  if (!segs) return null;
  if (!prog) return segs;
  const out = [];
  // the program by its name: a path to it and a Windows `.exe` count (Windows review of #526, 2026-11-13:
  // `gh.exe pr create` and `& "<...>\gh.exe" pr create` were no gh call for any gate reading this)
  // any case, as isGh: GH and Gh run gh on Windows and on a case-insensitive macOS volume (review of #1219)
  const named = (x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '').toLowerCase() === prog;
  for (const w of segs) {
    const i = w.findIndex(named);
    if (i < 0) continue;
    if (subs && !subs.includes(w[i + 1])) continue;
    if (verbs && !verbs.includes(w[i + 2])) continue;
    out.push(w.slice(i));
  }
  // what the shell RUNS inside the command is a call too, one level deep (2026-11-18, review of agent-brain #615: a post
  // through `bash -c '…'` was no gh call for instance-key-gate, so its key went unchecked)
  if (!inner) for (const t of ranTexts(cmd)) out.push(...(invocations(t, ps, prog, subs, verbs, true) || []));
  return out;
}

function withoutPublished(cmd, ps) {
  const pub = publishedText(cmd, ps);
  if (!pub) return null;
  let out = cmd;
  for (const [a, b] of [...pub.spans].sort((x, y) => y[0] - x[0])) {
    const raw = cmd.slice(a, b);
    // A value in single quotes is literal; anything else holding $( … ) or backquotes runs code —
    // unless the shell's own escape makes them literal (`\`` and `\$(` in double quotes). Measured
    // 2026-10-28: a PR comment quoting "\`bash scripts/<lint>.sh\`" in double quotes kept its body,
    // and a foreground rule fired on the quoted script name.
    const literal = /^'[\s\S]*'$/.test(raw.replace(/^--?[\w-]+=/, ''));
    // PowerShell has no backslash escape (its escape is the backquote itself): there it stays.
    if (/\$\(|`/.test(ps ? raw : raw.replace(/\\[\s\S]/g, '')) && !literal) continue;
    out = out.slice(0, a) + 'MESSAGE-STRIPPED' + out.slice(b);
  }
  return out;
}

// The local shell scripts a command RUNS, read one level deep: `bash|sh|zsh <file> …` and a path
// run directly (`./x.sh`, `dir/x`) whose first line is a shell shebang. Measured 2026-11-12, on both
// instances: a `gh pr comment` inside a script started as `bash <file>` reached GitHub past the text
// gates - they read only the outer command. Windows: two comments with a home-path placeholder, the
// repo's text-leaks workflow went red; macOS: `bash <scratch>/fixed-note.sh <sha>` posted nine.
// Returns [{ file, text, why }]: `text` null when the script cannot be read (`why` says so); a path
// that does not exist is left out - the shell cannot run it either. Over SCRIPT_MAX: a `bash <file>`
// counts as unreadable, a directly run path is skipped (it may well be a binary).
// PowerShell scripts the same way (debt named in #515, follow-up item 6): `pwsh|powershell [opts] [-File] x.ps1`
// (an inline `-Command` is no file), `& x.ps1` and `.\x.ps1`; the entry carries `ps: true`, and a reader gates its text
// as PowerShell.
const SCRIPT_MAX = 200 * 1024;
const SHELL_RX = /^(?:.*[\\/])?(?:ba|z|da|k)?sh(?:\.exe)?$/;
const PWSH_RX = /^(?:.*[\\/])?(?:pwsh|powershell)(?:\.exe)?$/i;
const PS1_RX = /\.ps1$/i;
function scriptBodies(cmd, ps, cwd) {
  const segs = shellSegments(cmd, ps);
  if (!segs) return [];
  const fs = require('fs');
  const path = require('path');
  const native = nativePath;
  const out = [];
  for (const w of segs) {
    let i = 0;
    while (i < w.length && /^[A-Za-z_]\w*=/.test(w[i])) i++; // VAR=value prefixes
    let file = null;
    let direct = false;
    let psFile = false;
    if (w[i] === '&' && PS1_RX.test(w[i + 1] || '')) i++;   // PowerShell call operator
    if (SHELL_RX.test(w[i] || '')) {
      let j = i + 1;
      for (; j < w.length && /^[-+]/.test(w[j]); j++) if (/^-[a-zA-Z]*c[a-zA-Z]*$/.test(w[j])) { j = w.length; break; } // -c: inline text
      file = w[j] || null;
    } else if (PWSH_RX.test(w[i] || '')) {
      const rest = w.slice(i + 1);
      if (rest.some((t) => /^-c(?:ommand)?$/i.test(t))) continue;   // inline text, no file
      file = rest.find((t) => PS1_RX.test(t)) || null;
      psFile = true;
    } else if (PS1_RX.test(w[i] || '')) {
      file = w[i];
      psFile = true;
    } else if (/[\\/]/.test(w[i] || '')) {
      file = w[i];
      direct = true;
    }
    if (!file) continue;
    const v = expandVars(file, cmd);
    if (v === null) { out.push({ file, text: null, why: 'its path holds a shell variable the hook cannot expand' }); continue; }
    const p = path.resolve(cwd || '.', native(v.replace(/^~(?=$|[\\/])/, require('os').homedir())));
    let st;
    try { st = fs.statSync(p); } catch (e) {
      if (e.code !== 'ENOENT' && e.code !== 'ENOTDIR') out.push({ file, text: null, why: e.code || 'cannot be read' });
      continue;
    }
    if (!st.isFile()) continue;
    if (st.size > SCRIPT_MAX) { if (!direct) out.push({ file, text: null, why: `larger than ${SCRIPT_MAX} bytes` }); continue; }
    let text;
    try { text = fs.readFileSync(p, 'utf8'); } catch (e) { out.push({ file, text: null, why: e.code || 'cannot be read' }); continue; }
    if (direct && !/^#!\s*\S*?(?:\/env\s+)?(?:ba|z|da|k)?sh\b/.test(text)) continue;
    // A gate fixture feeds post commands to a gate as test strings and posts nothing (2026-11-28: test-guards.sh and
    // test-public-text-guard.sh refused by instance-key-gate on both instances, three times in one day). A fixture by
    // the core's convention: named test-*.sh / test_*.py / *-test.py AND declaring `covers:` in its first lines.
    if (/^(?:test-.+\.sh|test_.+\.py|.+-test\.py)$/.test(path.basename(p)) && /^\W*covers:/m.test(text.split('\n').slice(0, 6).join('\n'))) continue;
    out.push(psFile ? { file, text, why: '', ps: true } : { file, text, why: '' });
  }
  return out;
}

// The operator's half of a question-tool answer. The harness writes `"<the AI's question>"="<the chosen label>"`
// pairs; the left half is the AI's own text. Windows review 2026-11-12: conditional-order-gate lost the answer to its
// quote stripper, mechanism-guard took the question text as the operator's word. Answer halves joined by newlines,
// '' when the text has no pair.
const ANSWER_PAIR = /"(?:[^"\\]|\\.)*"="((?:[^"\\]|\\.)*)"/g;
function answerHalves(text) {
  return [...String(text || '').matchAll(ANSWER_PAIR)].map((m) => m[1]).join('\n');
}

module.exports = { ghOrder, isGh, shellSegments, redirectReadings, publishedText, ranTexts, substitutions, substitutionSpans, withoutQuotedHeredocs, runsNoText, withoutCommentsPs, invocations, withoutPublished, unquote, expandVars, nativePath, answerHalves, scriptBodies, GH_WRITES, ghWrites };
