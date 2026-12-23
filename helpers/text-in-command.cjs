/**
 * Text written into a command (a heredoc, a multi-line message): has the hold on its FORM anything to protect here?
 *
 * WHY (measured 2026-12-23 on the macOS instance, 14 days, 3138 refused calls): the two form rules of
 * mechanism-rules.json led the list, "a shell heredoc" with 461 and "multi-line text" with 136. Their ground is a dialog
 * that stops the operator's session. In auto mode Claude Code opens none for `cat > file <<X` (probed headless in
 * default, acceptEdits and auto), and a message opens one only when its words complete an `ask` rule of the settings.
 * So in a mode without dialogs the rule asks here for its ground first (`needless_when`); in every other mode it holds
 * as before. What cannot be read to its end is never needless.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { segments } = require('./shell-segments.cjs');

const SILENT_MODES = ['auto', 'bypassPermissions'];   // the harness opens no dialog for a shell command by itself
const TAG = /(?<!<)<<(?!<)-?\s*(['"]?)([A-Za-z_][\w-]*)\1/g;
const TEMP = /^(?:\/private)?\/(?:tmp|var\/folders)\/|^(?:\/|[A-Za-z]:[\\/]).*[\\/]scratchpad[\\/]|^[A-Za-z]:[\\/].*[\\/]AppData[\\/]Local[\\/]Temp[\\/]/i;
const START = '(?:^|[\\s(])(?:\\S*\\/)?';
const SHELL = new RegExp(`${START}(?:(?:ba|z|da|k)?sh|eval|source|\\.)(?:\\.exe)?(?=\\s|$)`);
const RUNS_TEXT = new RegExp(`${START}(?:(?:ba|z|da|k)?sh|ssh|osascript|eval|source|git|gh)(?:\\.exe)?(?=\\s|$)`);
const WORD = '("[^"\\n]*"|\'[^\'\\n]*\'|[^\\s;|&()<>]+)';
const TARGET = new RegExp(`(?<![<\\d&=-])&?>>?\\s*(?!&)${WORD}|\\btee\\s+(?:-a\\s+)?${WORD}`, 'g');
const blank = (s) => s.replace(/"(?:[^"\\]|\\.)*"|'[^']*'/g, '""');

function isTemp(target, before, depth = 0) {
  const t = target.replace(/["']/g, '');
  if (t === '/dev/null') return true;
  if (/(?:^|[\\/])\.\.(?:[\\/]|$)/.test(t) || depth > 3) return false;
  const v = /^\$\{?([A-Za-z_]\w*)\}?(.*)$/.exec(t);
  if (!v) return TEMP.test(t);
  // the last value given to it before this line
  const set = [...before.matchAll(new RegExp(`(?:^|[\\s;&(])${v[1]}=("[^"\\n]*"|'[^'\\n]*'|\\$\\([^)\\n]*\\)|[^\\s;&]*)`, 'g'))].pop();
  if (!set) return false;
  return /^"?\$\(\s*mktemp\b/.test(set[1]) || isTemp(set[1].replace(/["']/g, '') + (v[2] || '/'), before.slice(0, set.index), depth + 1);
}

/** Every heredoc only feeds a program or writes a temp file, and no shell runs what was written. */
function scratchHeredoc(cmd) {
  const lines = String(cmd || '').split('\n');
  const written = [];
  let found = false;
  let code = '';   // the command without the heredoc bodies
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const tags = [...line.matchAll(TAG)].map((m) => m[2]);
    if (!tags.length) { code += line + '\n'; continue; }
    found = true;
    if (segments(line).some((s) => RUNS_TEXT.test(blank(s)))) return false;
    for (const m of line.matchAll(TARGET)) {
      if (!isTemp(m[1] || m[2], code + line.slice(0, m.index))) return false;
      written.push((m[1] || m[2]).replace(/["']/g, '').split(/[\\/]/).pop());
    }
    code += line + '\n';
    for (const t of tags) {
      do i++; while (i < lines.length && lines[i].trim() !== t);
      if (i >= lines.length) return false;
    }
  }
  // a script written and run in one call: the other rules read its text only while this hold sends it to a file first
  const names = written.filter((n) => n && n !== 'null');
  for (const s of segments(code)) {
    if (SHELL.test(blank(s)) && names.some((n) => s.includes(n))) return false;
    if (names.includes((s.trim().split(/\s+/)[0] || '').replace(/["']/g, '').split(/[\\/]/).pop())) return false;
  }
  return found;
}

/** The `ask` patterns for shell commands of every settings layer of this project. */
function askPatterns(project) {
  const files = [path.join(project, '.claude', 'settings.json'), path.join(project, '.claude', 'settings.local.json'),
    path.join(os.homedir(), '.claude', 'settings.json')];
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
  let asks;
  try { asks = askPatterns(project); } catch (_) { return false; }   // CHECK-OK: settings that cannot be read, false = the hold stays
  return ![String(cmd), ...segments(cmd)].some((s) => asks.some((a) => a.test(s.trim()) && !a.test(blank(s.trim()))));
}

const READERS = { 'scratch-heredoc': scratchHeredoc, 'text-trips-no-ask': textTripsNoAsk };

/** True when the rule's `needless_when` holds for this call: nothing to protect, the rule lets it pass. */
const needless = (when, cmd, mode, project) => SILENT_MODES.includes(mode) && !!READERS[when] && READERS[when](cmd, project);

module.exports = { needless, READERS };
