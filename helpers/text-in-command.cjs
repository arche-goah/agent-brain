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
const { segments, words, commandWords } = require('./shell-segments.cjs');

const SILENT_MODES = ['auto', 'bypassPermissions'];   // the harness opens no dialog for a shell command by itself
const MAX = 50000;   // longer than this without its heredoc bodies is not read: some patterns below grow with the square
const TAG = /(?<!<)<<(?!<)-?\s*(['"]?)([A-Za-z_][\w-]*)\1/g;
const TEMP = /^(?:\/private)?\/(?:tmp|var\/folders)\/|^(?:\/|[A-Za-z]:[\\/]).*[\\/]scratchpad[\\/]|^[A-Za-z]:[\\/].*[\\/]AppData[\\/]Local[\\/]Temp[\\/]/i;
const READS_SCRIPT = /^(?:py|python[\d.]*|node)(?:\.exe)?$/;
const FILTERS = new Set(['head', 'tail', 'cut', 'grep', 'sort', 'uniq', 'wc', 'tr', 'cat', 'tee']);
const RUNNERS = /^(?:(?:ba|z|da|k|fi)?sh|pwsh|powershell|ssh|osascript|eval|source|\.|xargs|sudo)(?:\.exe)?$/;
const base = (w) => w.split(/[\\/]/).pop();

// what may stand before the program: control words, assignments, wrappers with their options
const LEAD = /^\s*(?:(?:then|do|else|elif|if|while|until|!|\{)\s+|[A-Za-z_]\w*=(?:"[^"\n]*"|'[^'\n]*'|[^\s"']*)\s+|(?:time|nohup|command|builtin|noglob|exec)\s+(?:-\S+\s+)*|nice\s+(?:-n\s*\S+\s+|-\S+\s+)*|timeout\s+(?:-\S+\s+)*[\d.]+\w?\s+|stdbuf\s+(?:-\S+\s+)+)/;
function peeled(s) {
  const out = [s.trim()];
  for (let m; (m = LEAD.exec(out[out.length - 1])) && m[0].length < out[out.length - 1].length;) out.push(out[out.length - 1].slice(m[0].length));
  return out;
}

function isTemp(target, before, depth = 0) {
  if (target === '/dev/null') return true;
  if (depth > 3 || /(?:^|[\\/])\.\.(?:[\\/]|$)/.test(target)) return false;
  const v = /^\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))((?:[\\/].*)?)$/.exec(target);
  if (/[$`*?]/.test(v ? v[3] : target)) return false;
  if (!v && /^(?:[\w.-]+\/)*[\w.-]+$/.test(target)) {   // relative: the one folder the command changed into before
    const cd = /(?:^|[;&\n])\s*cd\s+("[^"\n]*"|[^\s;&|]+)\s*(?:&&|;|\n)/.exec(before);
    return !!cd && before.match(/\b(?:cd|pushd|popd)\b/g).length === 1
      && isTemp(cd[1].replace(/"/g, '').replace(/\/?$/, '/') + target, before.slice(0, cd.index), depth + 1);
  }
  if (!v) return TEMP.test(target);
  const name = v[1] || v[2];
  // given a value in a way that is not read here
  if (new RegExp(`\\b${name}\\+=|\\b(?:for|select|read|local|declare|typeset|printf|unset)\\b[^\\n;]*\\b${name}\\b`).test(before)) return false;
  const set = [...before.matchAll(new RegExp(`(?:^|[\\s;&(])${name}=(\\$\\(\\s*mktemp(?:\\s+-d)?\\s*\\)(?=[\\s;&]|$)|(?!\\$\\()[^\\s;&]*|"[^"\\n]*"[^\\s;&]*)`, 'g'))].pop();
  if (!set) return name === 'TMPDIR' && !new RegExp(`\\b${name}=`).test(before);
  if (set[1].startsWith('$(')) return true;
  return isTemp(((words(set[1])[0] || {}).w || '') + (v[3] || '/'), before.slice(0, set.index), depth + 1);
}

/** The files one simple command writes by redirect, and its other words. */
function parts(seg) {
  const files = [], rest = [];
  const ws = words(seg.replace(TAG, ' '));
  for (let i = 0; i < ws.length; i++) {
    if (ws[i].redirect) { const t = (ws[++i] || { w: '' }).w; if (!/^&[\d-]$/.test(t)) files.push(t); }
    else rest.push(ws[i].w);
  }
  return { files, rest };
}

/** The files the heredoc line writes when it is `cat`/`tee` into files or an interpreter reading its script, else null. */
function heredocWrites(line) {
  if (/[|\\]\s*$/.test(line)) return null;
  const seps = [], segs = segments(line, seps), out = [];
  for (let i = 0, inPipe = false; i < segs.length; i++) {
    const has = segs[i].search(TAG) >= 0;
    if (!has && !(inPipe && seps[i - 1] === '|')) { inPipe = false; continue; }
    if (has && i && /\($/.test(seps[i - 1])) return null;   // its output goes where the bracket's end says
    const { files, rest } = parts(peeled(segs[i]).pop());
    const cmd = base(rest.shift() || '');
    if (cmd === 'tee') files.push(...rest.filter((w) => !/^-[ai]+$/.test(w)));
    else if (has && cmd === 'cat') { if (rest.some((w) => w !== '-')) return null; }
    else if (has ? !(READS_SCRIPT.test(cmd) && rest.includes('-')) : !FILTERS.has(cmd)) return null;
    out.push(...files);
    inPipe = true;
  }
  return out;
}

/** Does a shell run one of the written files further on? Statement by statement, a pipe is one statement. */
function runsOne(code, targets) {
  const vars = {};
  const plain = (w) => base(w.replace(/\$\{?([A-Za-z_]\w*)\}?/g, (m, n) => (vars[n] === undefined ? m : vars[n])));
  const seps = [], segs = segments(code, seps);
  for (const s of segs) for (const { w } of words(s)) { const a = /^([A-Za-z_]\w*)=(.*)$/.exec(w); if (a) vars[a[1]] = a[2]; }
  const names = new Set(targets.map(plain));
  let stmt = [];
  for (let i = 0; i < segs.length; i++) {
    for (const p of peeled(segs[i])) for (const w of commandWords(p)) if (names.has(plain(w))) return true;
    const ws = words(segs[i]).map((x) => x.w);
    stmt.push(...ws);
    if (seps[i] === '|') continue;
    if (stmt.some((w) => RUNNERS.test(base(w)) || /^\$\{?SHELL\}?$/.test(w)) && stmt.some((w) => names.has(plain(w)) || /[*?]/.test(w))) return true;
    stmt = [];
  }
  return false;
}

/** Every heredoc only feeds an interpreter or writes a temp file, and no shell runs what was written. */
function scratchHeredoc(cmd) {
  const lines = String(cmd || '').replace(/\r$/gm, '').split('\n');
  const written = [];
  let found = false, code = '';   // the command without the heredoc bodies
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
    // the end of a group or loop around the heredoc sends its output on
    if (lines.slice(i + 1).some((l) => /^\s*(?:[)}|>]|(?:done|fi|esac)\b.*[|>])/.test(l))) return false;
  }
  return found && !runsOne(code, written);
}

/** The `ask` patterns for shell commands of every settings layer of this project. */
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
const needless = (when, cmd, mode, project) => SILENT_MODES.includes(mode) && !!READERS[when] && READERS[when](cmd, project);

module.exports = { needless, READERS };
