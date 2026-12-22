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
 * `invocations` alone takes a heredoc apart first (2026-12-22, see heredocParts).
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

function shellSegments(cmd, ps) {
  const segs = [Object.assign([], { spans: [] })];
  let word = null; // null = between words
  let start = -1;
  let q = '';
  const cur = () => segs[segs.length - 1];
  const begin = (i) => { if (word === null) { word = ''; start = i; } };
  const push = (end) => {
    if (word !== null) { cur().push(word); cur().spans.push([start, end]); }
    word = null;
  };
  const next = () => segs.push(Object.assign([], { spans: [] }));
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; else word += c; continue; }
    // a backslash before a newline is a line continuation: the shell removes both (review of agent-brain #680,
    // 2026-11-26, Windows: `gh \` + `pr comment 5 --body x` on the next line read as the word "\npr", no gh post)
    if (c === '\\' && !ps && (cmd[i + 1] === '\n' || (cmd[i + 1] === '\r' && cmd[i + 2] === '\n'))) {
      i += cmd[i + 1] === '\r' ? 2 : 1;
      continue;
    }
    if (c === '\\' && !ps && (!q || /[$`"\\\n]/.test(cmd[i + 1] || ''))) {
      begin(i);
      word += cmd[i + 1] || '';
      i++;
      continue;
    }
    if (c === '$' && cmd[i + 1] === '(') {
      let depth = 0;
      let j = i;
      for (; j < cmd.length; j++) {
        if (cmd[j] === '(') depth++;
        else if (cmd[j] === ')' && --depth === 0) break;
      }
      if (j >= cmd.length || /<</.test(cmd.slice(i, j))) return null;
      begin(i);
      word += cmd.slice(i, j + 1);
      i = j;
      continue;
    }
    if (q === '"') { if (c === '"') q = ''; else word += c; continue; }
    if (c === "'" || c === '"') { begin(i); q = c; continue; }
    if (c === '<' && cmd[i + 1] === '<') return null; // heredoc / here-string
    if (c === '#' && word === null) {
      while (i < cmd.length && cmd[i] !== '\n') i++;
      next();
      continue;
    }
    if (c === '\n' || /[;&|()]/.test(c)) { push(i); next(); continue; }
    if (/\s/.test(c)) { push(i); continue; }
    begin(i);
    word += c;
  }
  if (q) return null;
  push(cmd.length);
  return segs.filter((s) => s.length);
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
function substitutions(cmd) {
  const out = [];
  let q = '';
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (q === "'") { if (c === "'") q = ''; continue; }
    if (c === '\\') { i++; continue; }
    if (c === '"') { q = q === '"' ? '' : '"'; continue; }
    if (c === "'" && !q) { q = "'"; continue; }
    if (c === '$' && cmd[i + 1] === '(') {
      let depth = 0, j = i + 1, iq = '';
      for (; j < cmd.length; j++) {
        const d = cmd[j];
        if (iq === "'") { if (d === "'") iq = ''; continue; }
        if (d === '\\') { j++; continue; }
        if (d === '"' || d === "'") { iq = iq === d ? '' : (iq || d); continue; }
        if (iq) continue;
        if (d === '(') depth++;
        else if (d === ')' && --depth === 0) break;
      }
      out.push(cmd.slice(i + 2, j));
      i = j;
    } else if (c === '`') {
      const j = cmd.indexOf('`', i + 1);
      if (j === -1) break;
      out.push(cmd.slice(i + 1, j));
      i = j;
    }
  }
  return out;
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

const RUNS_STDIN = /^(?:(?:ba|z|da|k)?sh|ssh|eval|xargs|parallel|source|\.)$/;
// their first word is a program or a host, never a file they read: what they run comes from stdin (or from a file as stdin)
const NAMES_NO_FILE = /^(?:xargs|parallel)$/;
const TAKES_TEXT = /^(?:cat|tee|gh|git|grep|wc|sort|uniq|head|tail|sed|jq|tr|cut|diff|patch)$/;
const READS_CODE = /^(?:py|python[\d.]*|node|perl|ruby|php|osascript)$/i;
const STARTS_PROGRAM = /subprocess|\bpty\b|\bos\.(?:system|popen|exec|spawn|posix_spawn)|child_process|\b(?:exec|spawn)\w*\s*\(|\bsystem\b|\bpopen\b/i;

/** A command with heredocs, for the question "what does it run?": { text: the command without the bodies, code: the
 * bodies a shell runs }, or null when a body could run in a way that is not read here.
 *
 * WHY (measured 2026-12-22, macOS instance): one heredoc made the whole command unreadable, and every caller then
 * searched the raw text - a python heredoc that wrote a note naming the PR command was held as a PR without a risk line. */
function heredocParts(cmd) {
  const SS = require('./shell-segments.cjs');
  const h = SS.splitHeredocs(cmd);
  if (!h || !h.docs.length) return null;
  const outer = shellSegments(h.text, false);
  if (!outer) return null;
  // the program of a segment and the file it runs ('' = none named: it reads its script from stdin)
  const read = (w) => {
    let i = 0;
    while (i < w.length && (/^\w+=/.test(w[i]) || /^(?:env|command|exec|sudo|nice|nohup|time|then|do|else|if|while|!|\{)$/.test(w[i]) || (i && /^-/.test(w[i])))) i++;
    const prog = String(w[i] || '').replace(/^.*[\\/]/, '').replace(/\.exe$/i, '');
    const runner = RUNS_STDIN.test(prog) || READS_CODE.test(prog);
    const args = w.slice(i + 1);
    const file = NAMES_NO_FILE.test(prog) ? '' : runner ? args.find((x) => !/^-/.test(x) && !/^[<>]/.test(x)) || '' : /\//.test(w[i] || '') ? w[i] : '';
    return { prog, runner, file: /^\/dev\/(?:stdin|fd\/)/.test(file) ? '' : file, args };
  };
  // A program behind a pipe may get the body: only one that takes text, or an interpreter whose own code starts nothing,
  // leaves it text (review of #1174: `| xargs gh`, `| xargs -I{} sh -c '{}'`; the same for `| ssh host`, `| bash -c 'sh'`).
  const passesOn = ({ prog, file, args }) => {
    if (args.some((x) => /\$\(|`/.test(x))) return true;
    // a shell with a script of its own is judged by that script below
    if (!READS_CODE.test(prog)) return !TAKES_TEXT.test(prog) && !(file && /^(?:(?:ba|z|da|k)?sh|source|\.)$/.test(prog) && !args.some((x) => /^-\w*[cs]/.test(x)));
    const c = args.findIndex((x) => /^-\w*[cep]$/.test(x));
    return c >= 0 && (!/^(?:py|node)/i.test(prog) || STARTS_PROGRAM.test(args[c + 1] || '') || /\beval\b/.test(args[c + 1] || ''));
  };
  const code = [];
  let ownStdin = 0;
  for (const d of h.docs) {
    if (!d.quoted && /\$\(|`/.test(d.body)) return null;   // the shell runs it while it fills the body in
    const by = read((shellSegments(d.before, false) || []).pop() || []);
    const { prog, runner } = by;
    if (runner) ownStdin++;
    if (/^(?:(?:ba|z|da|k)?sh|ssh)$/.test(prog)) code.push(d.body);
    else if (READS_CODE.test(prog)) { if (passesOn(by) || STARTS_PROGRAM.test(d.body) || (/^(?:perl|ruby)/i.test(prog) && /`/.test(d.body))) return null; }
    else if (!TAKES_TEXT.test(prog)) return null;
  }
  const runs = outer.map(read);
  // what stands between the segment before and this one: a single pipe sign, then at most blanks, brackets and comments
  const piped = (w, k) => k > 0 && /(?<!\|)\|&?(?:[\s({\\]|#[^\n]*\n)*$/.test(h.text.slice(outer[k - 1].spans.at(-1)[1], w.spans[0][0]));
  if (outer.some((w, k) => piped(w, k) && passesOn(runs[k]))) return null;
  // another runner that names no file reads what comes through a pipe: possibly a body
  if (runs.filter((r) => r.runner && !r.file).length > ownStdin) return null;
  // a file this command writes and then runs
  const files = runs.map((r) => r.file).filter(Boolean);
  if (files.length) {
    const base = (f) => String(f).replace(/^.*[\\/]/, '');
    const written = SS.writeTargets(cmd).map(base);
    if (/(?:>|\btee\b)[^\n;|&]*\$/.test(h.text) || files.some((f) => /[$`*?]/.test(f) || written.includes(base(f)))) return null;
  }
  return { text: h.text, code };
}

function invocations(cmd, ps, prog, subs, verbs, inner = false) {
  const segs = shellSegments(cmd, ps);
  if (!segs) {
    const parts = ps || !prog ? null : heredocParts(String(cmd));
    if (!parts) return null;
    const found = [parts.text, ...parts.code].map((t) => invocations(t, ps, prog, subs, verbs, inner));
    return found.includes(null) ? null : found.flat();
  }
  if (!prog) return segs;
  const out = [];
  // the program by its name: a path to it and a Windows `.exe` count (Windows review of #526, 2026-11-13:
  // `gh.exe pr create` and `& "<...>\gh.exe" pr create` were no gh call for any gate reading this)
  const named = (x) => String(x).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '') === prog;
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

module.exports = { isGh, shellSegments, publishedText, ranTexts, substitutions, invocations, withoutPublished, unquote, expandVars, nativePath, answerHalves, scriptBodies, GH_WRITES, ghWrites };
