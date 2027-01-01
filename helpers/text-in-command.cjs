/**
 * Text written into a command (a heredoc, a multi-line message): has the hold on its FORM anything to protect here?
 *
 * WHY (measured 2026-12-23 on the macOS instance, 14 days, 3138 refused calls): the two form rules of
 * mechanism-rules.json led the list, "a shell heredoc" with 461 and "multi-line text" with 136. Their ground is a dialog
 * that stops the operator's session. In auto mode Claude Code opens none for `cat > file <<X` (probed headless in
 * default, acceptEdits and auto), and a message opens one only when its words complete an `ask` rule of the settings.
 * So in a mode without dialogs the rule asks here for its ground first (`needless_when`); in every other mode it holds
 * as before.
 *
 * Both readers name what passes, never what is held: a shape they do not know keeps the hold (second read of #1253: a
 * list of bad shapes missed some forty). Not a security boundary: whoever writes the file with the Write tool and runs
 * it gets the same effect.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { segments, words } = require('./shell-segments.cjs');
const { inside } = require('./same-path.cjs');

const SILENT_MODES = ['auto', 'bypassPermissions'];   // the harness opens no dialog for a shell command by itself
const MAX = 50000;   // longer than this without its heredoc bodies is not read: some patterns below grow with the square
const TAG = /(?<!<)<<(?!<)-?\s*(['"]?)([A-Za-z_][\w-]*)\1/g;
// the system's temp folders by their place, never by a folder name inside a project (Windows review of #1253)
const TEMP_AT = /^(?:\/private)?\/(?:tmp|var\/folders)\/|^[A-Za-z]:[\\/]Users[\\/][^\\/]+[\\/]AppData[\\/]Local[\\/]Temp[\\/]/i;
const slashed = (p) => p.replace(/\\/g, '/').replace(/\/*$/, '/');
// The one the environment names counts too, unless it is the root or holds the project: then every file of the project
// would be a temp file (2026-12-23, both reads of #1263: TMPDIR=/, TEMP on the project). Set per call by scratchHeredoc.
// A file of the project is none, also when the project itself lies in a temp folder (a work tree in a scratchpad).
let envTemp = '', ownProject = '';
const TEMP = { test: (p) => (TEMP_AT.test(p) && !(ownProject && inside(p, ownProject))) || (!!envTemp && slashed(p).startsWith(envTemp)) };
const ownTemp = (project) => { const t = path.resolve(os.tmpdir()); return path.dirname(t) === t || inside(project, t) ? '' : slashed(t); };
const READS_SCRIPT = /^(?:py|python[\d.]*|node)(?:\.exe)?$/;
const FILTERS = new Set(['head', 'tail', 'cut', 'grep', 'sort', 'wc', 'tr', 'cat', 'tee']);
const RUNNERS = /^(?:(?:ba|z|da|k|mk|fi|tc|c|a)?sh|busybox|wsl|pwsh|powershell|cmd|start|open|winpty|ssh|osascript|eval|source|\.|xargs)(?:\.exe)?$/i;
const base = (w) => w.split(/[\\/]/).pop();

// what may stand before the program: control words, assignments, wrappers with their options
const LEAD = /^\s*(?:(?:then|do|else|elif|if|while|until|!|\{)\s+|[A-Za-z_]\w*=(?:"[^"\n]*"|'[^'\n]*'|[^\s"']*)\s+|(?:time|nohup|command|builtin|noglob|exec|env|sudo|setsid)\s+(?:-\S+\s+)*|nice\s+(?:-\S+\s+(?:\d+\s+)?)*|caffeinate\s+(?:-[tw]\s+\d+\s+|-\S+\s+)*|arch\s+(?:-(?:arch|[de])\s+[^\s-]\S*\s+|-\S+\s+)*|g?timeout\s+(?:(?:-[sk]|--signal|--kill-after)\s+[^\s-]\S*\s+|-\S+\s+)*[\d.]+\w?\s+|stdbuf\s+(?:-\S+\s+)+)/;
function peeled(s) {
  const out = [s.trim()];
  for (let m; (m = LEAD.exec(out[out.length - 1])) && m[0].length < out[out.length - 1].length;) {
    if (out.length > 20) throw new Error('too many words before the program');   // needless() keeps the hold
    out.push(out[out.length - 1].slice(m[0].length));
  }
  return out;
}

// a folder the command changes into: its first statement, or behind plain assignments only
const FIRST_CD = /^\s*(?:(?:export\s+)?[A-Za-z_]\w*=(?:"[^"\n]*"|\$\(\s*mktemp(?:\s+-d)?\s*\)|[^\s;&|"'()]*)[ \t]*(?:;|&&|\n)\s*)*cd\s+("[^"\n]*"|[^\s;&|]+)\s*(&&|;|\n)/;

/** The path a word names, with the variables and the `cd` of the command before it; null when it cannot be told. */
function located(word, before, depth = 0) {
  // `../x` counts from the folder of the `cd`: only a leading `..` of a relative word, resolved below. Measured 2026-12-29 on
  // the macOS instance: of 77 heredocs held in auto mode since 12-24, 8 only wrote `../x` from a work tree in the scratchpad.
  const up = /^(?:\.\.\/)+(?!\.\.?(?:\/|$))/.exec(word);
  if (depth > 3 || /(?:^|[\\/])\.\.(?:[\\/]|$)/.test(up ? word.slice(up[0].length) : word)) return null;
  const v = /^\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))((?:[\\/].*)?)$/.exec(word);
  if (/[$`*?]/.test(v ? v[3] : word)) return null;
  if (!v && /^(?:[\w.-]+\/)*[\w.-]+$/.test(word)) {   // relative
    const cd = FIRST_CD.exec(before);
    if (!cd || before.match(/\b(?:cd|pushd|popd)\b/g).length !== 1) return null;
    const dir = located(cd[1].replace(/"/g, ''), before.slice(0, cd[0].lastIndexOf('cd')), depth + 1);
    // behind `;` a `cd` that failed leaves the command where it was
    if (!dir || !(cd[2] === '&&' || fs.existsSync(dir))) return null;
    if (!up) return `${dir.replace(/\/$/, '')}/${word}`;
    // `..` is the parent of the REAL folder, also behind a link; a folder that is not there yet is not resolved
    try { return slashed(path.resolve(fs.realpathSync(dir), word)).replace(/\/$/, ''); } catch (_) { return null; }   // CHECK-OK: null keeps the hold
  }
  if (!v) return word;
  const name = v[1] || v[2];
  // given a value in a way that is not read here
  if (new RegExp(`\\b${name}\\+=|\\b(?:for|select|read|local|declare|typeset|printf|unset)\\b[^\\n;]*\\b${name}\\b`).test(before)) return null;
  const set = [...before.matchAll(new RegExp(`(?<![\\w$])${name}=(\\$\\(\\s*mktemp(?:\\s+-d)?\\s*\\)(?=[\\s;&]|$)|(?!\\$\\()[^\\s;&]*|"[^"\\n]*"[^\\s;&]*)`, 'g'))];
  if (!set.length) return name === 'TMPDIR' && !new RegExp(`\\b${name}=`).test(before) ? slashed(os.tmpdir()) + v[3].slice(1) : null;
  // more than one: which one counts depends on the run, so each has to be a temp folder
  const all = set.map((m) => (m[1].startsWith('$(') ? slashed(os.tmpdir()) + 'new' : located((words(m[1])[0] || { w: '' }).w, before.slice(0, m.index), depth + 1)));
  if (!new RegExp(`(?:^|[;&\\n]|\\b(?:export|then|do|else)\\b)\\s*(?:[A-Za-z_]\\w*=\\S*\\s+)*${name}=`).test(before)) return null;
  return all.every((d) => d && TEMP.test(d + '/')) ? all[all.length - 1] + v[3] : null;
}
const isTemp = (word, before) => word === '/dev/null' || TEMP.test(located(word, before) || '');

/** The files one simple command writes by redirect, and its other words. */
function parts(seg) {
  const files = [], rest = [];
  const ws = words(seg.replace(TAG, ' '));
  for (let i = 0; i < ws.length; i++) {
    if (ws[i].redirect) { const t = (ws[++i] || { w: '' }).w; if (!/^&[12-]$/.test(t)) files.push(t); }
    else rest.push(ws[i].w);
  }
  return { files, rest };
}

/** The files the heredoc line writes when it is `cat`/`tee` into files or an interpreter reading its script, else null. */
function heredocWrites(line) {
  if (/[|\\]\s*$/.test(line)) return null;
  const seps = [], segs = segments(line, seps), out = [];
  if (!segs.some((x) => x.search(TAG) >= 0)) return null;   // the marker stands in a comment
  for (let i = 0, inPipe = false; i < segs.length; i++) {
    const has = segs[i].search(TAG) >= 0;
    if (!has && !(inPipe && seps[i - 1] === '|')) { inPipe = false; continue; }
    if (has && i && /\($/.test(seps[i - 1])) return null;   // its output goes where the bracket's end says
    const { files, rest } = parts(peeled(segs[i]).pop());
    const cmd = base(rest.shift() || '');
    if (cmd === 'tee') files.push(...rest.filter((w) => !/^-[ai]+$/.test(w)));
    else if (has && cmd === 'cat') { if (rest.some((w) => w !== '-')) return null; }
    else if (cmd === 'sort' && rest.some((w) => /^(?:-[a-zA-Z]*o|--output)/.test(w))) return null;
    else if (has ? !(READS_SCRIPT.test(cmd) && rest.includes('-')) : !FILTERS.has(cmd)) return null;
    out.push(...files);
    inPipe = true;
  }
  return out;
}

/** The words a shell makes of `{a,b}`; null when they are too many to look at. */
function braces(word) {
  let all = [word];
  for (let pass = 0; pass < 100; pass++) {
    const next = [];
    let open = false;
    for (const w of all) {
      const m = /\{([^{}]*)\}/.exec(w);
      if (!m) { next.push(w); continue; }
      open = true;
      // `${x}` and `{a}` are no list: their brackets are marked as read
      for (const a of m[1].includes(',') && w[m.index - 1] !== '$' ? m[1].split(',') : [`\x01${m[1]}\x02`]) next.push(w.slice(0, m.index) + a + w.slice(m.index + m[0].length));
      if (next.length > 64) return null;
    }
    if (!open) return all;
    all = next;
  }
  return null;
}

/** Can this word, as the pattern a shell reads it as, be one of the names? Its last part counts; `[..]` is any one letter. */
function mayBe(word, names) {
  if (/[*?]/.test(word)) return true;
  if (!/[[{]/.test(word)) return false;
  const all = braces(word);
  return !all || all.some((w) => {
    const part = base(w).replace(/\[\[:[a-z]+:\]\]|\[[!^]?\]?[^[\]]+\]/g, '\x03');
    const rx = new RegExp('^' + part.replace(/[.+*?^${}()|[\]\\]/g, '\\$&').replace(/\x03/g, '.') + '$');
    return [...names].some((n) => rx.test(n));
  });
}

/** Does a shell run one of the written files further on? Statement by statement, a pipe is one statement. */
function runsOne(code, targets) {
  const vars = {};
  // letter case never tells two names apart here: Windows and macOS run `A.SH` for `a.sh` (2026-12-23)
  const filled = (w) => w.replace(/\$\{?([A-Za-z_]\w*)\}?/g, (m, n) => (vars[n] === undefined ? m : vars[n])).toLowerCase();
  const plain = (w) => base(filled(w));
  const seps = [], segs = segments(code, seps);
  for (const s of segs) for (const { w } of words(s)) { const a = /^([A-Za-z_]\w*)=(.*)$/.exec(w); if (a) vars[a[1]] = a[2]; }
  // cmd finds `a.bat` by the name `a`
  const names = new Set(targets.map(plain).flatMap((n) => [n, n.replace(/(?<=.)\.(?:bat|cmd|com|exe)$/, '')])), blanks = [...names].filter((n) => /\s/.test(n));   // split below, so looked for whole
  let named = false, runs = false, piped = false;
  for (let i = 0; i < segs.length; i++) {
    if (segs[i].trim()) {
      for (const form of peeled(segs[i])) {
        const first = ((words(form)[0] || {}).w || '').replace(/^[`(]+|[`)]+$/g, '');
        if (names.has(plain(first))) return true;
        if (RUNNERS.test(base(first)) || /^\$\{?SHELL\}?$/.test(first)) runs = true;
      }
      if (/\s-exec\w*\s|`/.test(segs[i])) runs = true;
      // a quoted word may be a command line of its own
      if (segs[i].split(/[\s"'`()=<>;|&]+/).some((w) => names.has(plain(w)) || mayBe(filled(w), names))) named = true;
      if (words(segs[i]).some(({ w }) => names.has(plain(w)))) named = true;   // a"b".sh is ab.sh
      if (blanks.some((n) => filled(segs[i]).replace(/\\(?=\s)/g, '').includes(n))) named = true;
      if (runs && named) return true;
      piped = false;
    }
    if (seps[i] === '|') piped = true;
    else if (!piped && !(seps[i] || '').endsWith('(')) { named = false; runs = false; }
  }
  return false;
}

/** Does a `}`, `done`, `fi` or `esac` send its output on? Read per simple command, never in the words of a quoted text: a
 *  `--title "... fps fields ..."` beside a `<name@host>` was read as `fi ... >` and held (measured 2026-12-29). */
function closesOnward(code) {
  const seps = [];
  return segments(code, seps).some((s, i) => /^\s*(?:\}|(?:done|fi|esac)(?![\w.\/-]))/.test(s)
    && (words(s).some((w) => w.redirect) || /^\|(?!\|)/.test((seps[i] || '').trim())));
}

/** Every heredoc only feeds an interpreter or writes a temp file, and no shell runs what was written. */
function scratchHeredoc(cmd, project) {
  envTemp = ownTemp(project);
  ownProject = project || '';
  const lines = String(cmd || '').replace(/\r$/gm, '').split('\n');
  const written = [];
  let found = false, after = -1, code = '';   // the command without the heredoc bodies
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (code.length + line.length > MAX) return false;
    const tags = [...line.matchAll(TAG)].map((m) => m[2]);
    if (/<<-?\s*\\/.test(line)) return false;   // `<<\X`: a marker TAG does not read
    if (!tags.length) { code += line + '\n'; continue; }
    const files = heredocWrites(line);
    if (!files) return false;
    for (const f of files) {
      if (!isTemp(f, code + line.slice(0, line.search(TAG)))) return false;
      if (f !== '/dev/null') written.push(f);
    }
    found = true;
    code += line.replace(TAG, ' ') + '\n';
    for (const t of tags) {
      do i++; while (i < lines.length && lines[i].trim() !== t);
      if (i >= lines.length) return false;
    }
    after = after < 0 ? code.length : after;
  }
  // the end of a group or loop around the heredoc sends its output on, and so does an `exec` before it
  const open = (code.slice(0, after).replace(/'[^']*'/g, '').match(/(?<!\\)"/g) || []).length % 2;   // the rest starts inside a quote: not read
  if (found && (open || /^\s*[)|>]/m.test(code.slice(after)) || closesOnward(code.slice(after)))) return false;
  if (/\bexec\b[^\n;]*>/.test(code)) return false;
  return found && !runsOne(code, written);
}

/** The `ask` patterns for shell commands of the project, local and user settings. Managed settings and a `--settings`
 *  file are not read: a text that completes one of their rules passes. */
function askPatterns(project) {
  const files = [path.join(project, '.claude', 'settings.json'), path.join(project, '.claude', 'settings.local.json'),
    path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'settings.json')];
  const out = [];
  for (const f of files) {
    let text;
    try { text = fs.readFileSync(f, 'utf8'); } catch (_) { continue; }   // CHECK-OK: a layer that is not there asks nothing
    for (const r of ((JSON.parse(text).permissions || {}).ask) || []) {
      const m = /^(?:Bash|PowerShell)(?:\(([\s\S]*)\))?$/.exec(r);
      if (!m) continue;
      const glob = (m[1] === undefined ? '*' : m[1]).replace(/:\*$/, '*');
      out.push(new RegExp('^' + glob.split('*').map((p) => p.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[\\s\\S]*') + '$'));
    }
  }
  return out;
}

/** No ask rule matches a part of the command only because of the words in its quoted texts. */
function textTripsNoAsk(cmd, project) {
  if (String(cmd).length > MAX) return false;
  let asks;
  try { asks = askPatterns(project); } catch (_) { return false; }   // CHECK-OK: settings that cannot be read, false = the hold stays
  const blank = (s) => s.replace(/"(?:[^"\\]|\\[\s\S])*"|'[^']*'/g, '""');
  // the harness matches past control words, assignments and wrappers too
  return ![String(cmd), ...segments(cmd)].some((s) => peeled(s).some((p) => asks.some((a) => a.test(p) && !a.test(blank(p)))));
}

const READERS = { 'scratch-heredoc': scratchHeredoc, 'text-trips-no-ask': textTripsNoAsk };

/** True when the rule's `needless_when` holds for this call: nothing to protect, the rule lets it pass. */
function needless(when, cmd, mode, project) {
  if (!SILENT_MODES.includes(mode) || !READERS[when]) return false;
  try { return READERS[when](cmd, project); } catch (_) { return false; }   // CHECK-OK: a command that cannot be read, false = the hold stays
}

module.exports = { needless, READERS };
