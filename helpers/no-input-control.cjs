#!/usr/bin/env node
/**
 * no-input-control — the AI never drives the human's mouse or keyboard.
 *
 * WHY (operator decision 2026-10-12, point 10 of a collaborator's coherence scan; alpha on a Windows
 * workstation since 2026-09-26, measured 6/6 on 2026-10-26; the operator's word for the core the same day):
 * a tool call that moves the pointer, clicks or types on the machine a person is sitting at acts on THEIR
 * session — the focused window may be a show desk, a chat or a password field. Reading the screen stays
 * allowed; operating it is the person's.
 *
 * PreToolUse. DENIES, with the pattern's reason:
 *   - a tool whose name says it controls the computer (computer-use, remote computer control);
 *   - a command, written file content, edit, workflow script — or the content of a script file a command
 *     runs — that names an input-injection API or library (OS input calls, GUI-automation libraries for
 *     Python and Node, key/mouse automation tools, window messages for keys and mouse buttons).
 * The default patterns are assembled from parts at load time, so that this file, its fixture and its data
 * file do not trip the hook on a machine that runs it (measured 2026-10-26: the alpha blocked edits to its
 * own pattern list and every search for the words).
 *
 * Instance data (optional): <project>/.claude/rules/no-input-control.json
 *   { "patterns": [{"id": "...", "regex": "...", "reason": "..."}],   // additions
 *     "allow":    {"<pattern id>": "<why this brain needs it — a non-empty reason, else ignored>"} }
 * The hook's own files (this helper, its fixture, the instance data file) are never checked as targets.
 */
const fs = require('fs');
const path = require('path');

const j = (...p) => p.join('');
// [id, regex source, reason]; regexes are case-insensitive.
const DEFAULTS = [
  ['py-gui-automation', `\\b(?:${j('py', 'auto', 'gui')}|${j('py', 'nput')}|${j('auto', 'py')})\\b`,
    'a Python library that moves the pointer or types keys'],
  ['py-input-module', `(?:^|[\\s;])(?:import|from)\\s+(?:${j('key', 'board')}|${j('mo', 'use')})\\b`,
    'a Python module that injects key or mouse events'],
  ['node-gui-automation', `\\b(?:${j('robot', 'js')}|${j('nut', '-js')}|@${j('nut', '-tree')})\\b`,
    'a Node library that moves the pointer or types keys'],
  ['macos-events', `\\b(?:${j('CGEvent', 'Post')}|${j('CGEvent', 'Create')}(?:Mouse|Keyboard)Event|${j('cli', 'click')})\\b`,
    'a macOS call or tool that posts mouse or keyboard events'],
  ['applescript-keys', `${j('System ', 'Events')}[\\s\\S]{0,300}\\b(?:${j('key', 'stroke')}|key code|click)\\b`,
    'AppleScript that types or clicks through System Events'],
  // Hammerspoon (`hs -c '…'`, a .lua config): its event-tap and mouse modules post keys and move the pointer
  // (weak-checks run 2026-11-29, finding 24: no pattern named them).
  ['hammerspoon-events', `\\bhs\\.(?:${j('event', 'tap')}|${j('mo', 'use')})\\b`,
    'a Hammerspoon module that posts key or mouse events'],
  ['x11-wayland-tools',`\\b(?:${j('xdo', 'tool')}|${j('ydo', 'tool')}|${j('wty', 'pe')})\\b`,
    'a Linux tool that injects key or mouse events'],
  // The foreground-window switch is the operator's own rule word next to mouse and keys; the NirSoft
  // command-line tool sends keys and moves the pointer (both carried by the Windows alpha, 2026-10-26).
  ['windows-input', `\\b(?:${j('Send', 'Input')}|${j('keybd', '_event')}|${j('mouse', '_event')}|${j('SetCursor', 'Pos')}|${j('Send', 'Keys')}|${j('Auto', 'Hotkey')}|${j('SetForeground', 'Window')}|${j('App', 'Activate')}|${j('nir', 'cmd')})\\b|\\b${j('WM', '_')}(?:KEY(?:DOWN|UP)|[LRM]BUTTON(?:DOWN|UP))\\b`,
    'a Windows call or tool that injects key or mouse input or switches the focused window'],
];
// A hotkey-tool script run directly is input automation whatever its lines say: its own commands
// (send, click, move) are too common as words to match on.
const HOTKEY_SCRIPT = /(?:^|[\s;&|("'`])[^\s;&|()"'`]*\.ahk\b/i;
const TOOL_NAME = /(?:^|__)computer[-_]?use(?:__|$)|(?:^|__)computer_(?:click|type|key|move|drag|scroll|mouse)|remote-devices__computer/i;
const OWN_FILES = /(?:^|[\\/])(?:no-input-control\.cjs|test-no-input-control\.sh|no-input-control\.json)$/;
const SCRIPT_EXT = /\.(?:py|js|cjs|mjs|sh|ps1|ahk|applescript|scpt|vbs|bat|cmd)$/i;
const DOC_EXT = /\.(?:md|mdx|markdown|txt|rst)$/i;

function loadInstance(projectDir) {
  const fp = projectDir && path.join(projectDir, '.claude', 'rules', 'no-input-control.json');
  if (!fp || !fs.existsSync(fp)) return { patterns: [], allow: {} };
  try {
    const d = JSON.parse(fs.readFileSync(fp, 'utf8'));
    const allow = {};
    for (const [id, why] of Object.entries(d.allow || {})) if (String(why || '').trim()) allow[id] = String(why);
    const patterns = [];
    for (const p of d.patterns || []) {
      try { patterns.push([String(p.id), new RegExp(p.regex, 'i'), String(p.reason || 'instance pattern')]); } catch (e) {
        process.stderr.write(`no-input-control: unreadable instance pattern ${p.id}: ${e.message}\n`);
      }
    }
    return { patterns, allow };
  } catch (e) {
    process.stderr.write('no-input-control: unreadable no-input-control.json: ' + e.message + '\n');
    return { patterns: [], allow: {} };
  }
}

function texts(toolName, ti, cwd) {
  const out = [];
  if (!ti || typeof ti !== 'object') return out;
  const target = ti.file_path || ti.notebook_path || '';
  if (target && OWN_FILES.test(target)) return out;
  // Text written into a documentation file names an API, it calls nothing; running anything stays
  // checked (the command path below). Measured 2026-11-02 on the macOS instance: translating two skill
  // files of a suite was refused because one doc line names the input API (the operator chose this cut:
  // check only what can run). A file without one of these endings is still checked.
  if (target && DOC_EXT.test(target)) return out;
  // Not an agent's prompt: a brief that NAMES an API is text about it, not a call (the alpha checked
  // command, content, new_string and script).
  for (const k of ['command', 'content', 'new_string', 'new_source', 'script']) {
    if (typeof ti[k] === 'string') out.push(ti[k]);
  }
  for (const e of Array.isArray(ti.edits) ? ti.edits : []) if (e && typeof e.new_string === 'string') out.push(e.new_string);
  // A command that runs a script file: the file's content counts as if it were typed here.
  if (typeof ti.command === 'string') {
    // Binary files are skipped (a NUL in the first 8 KB): a compiled program's string table names APIs it may never
    // call here.
    const seen = new Set();
    const readScript = (tok) => {
      if (!tok || seen.has(tok) || OWN_FILES.test(tok)) return;
      seen.add(tok);
      try {
        const fp = resolveIn(cwd, tok);
        const st = fs.statSync(fp);
        if (!st.isFile() || st.size >= 2_000_000) return;
        const buf = fs.readFileSync(fp);
        if (buf.subarray(0, 8192).includes(0)) return;
        out.push(buf.toString('utf8'));
      } catch (e) { /* not a file */ }
    };
    // A script file (by its ending) is read wherever it is named, quoted or not.
    for (const tok of ti.command.split(/[\s;&|()<>"'`]+/)) if (SCRIPT_EXT.test(tok)) readScript(tok);
    // Any other file only where the shell RUNS it (runFiles below).
    for (const tok of runFiles(ti.command, cwd, 0)) readScript(tok);
  }
  return out;
}

const resolveIn = (cwd, tok) => (path.isAbsolute(tok) ? tok
  : path.join(cwd || process.cwd(), tok.replace(/^~(?=[\\/])/, require('os').homedir())));
const isFile = (cwd, tok) => { try { return fs.statSync(resolveIn(cwd, tok)).isFile(); } catch (e) { return false; } };

/**
 * Shell words of a command: quotes removed and their content kept as ONE word (a path with a space), an escaped space
 * kept, a backslash otherwise literal (a Windows path); operators as {op}. Not a full shell parser: it only has to find
 * where a runner, its script and its input stand.
 */
function shellWords(cmd) {
  const out = [];
  let w = null, q = false;
  const end = () => { if (w !== null) out.push({ t: w, q }); w = null; q = false; };
  const add = (s) => { w = (w || '') + s; };
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i], n = cmd[i + 1];
    if (c === ' ' || c === '\t' || c === '\r') { end(); continue; }
    if (c === '\n' || c === ';') { end(); out.push({ op: ';' }); continue; }
    if (c === "'") {
      const k = cmd.indexOf("'", i + 1) < 0 ? cmd.length : cmd.indexOf("'", i + 1);
      add(cmd.slice(i + 1, k)); q = true; i = k; continue;
    }
    if (c === '"') {
      let s = '', k = i + 1;
      for (; k < cmd.length && cmd[k] !== '"'; k++) {
        if (cmd[k] === '\\' && /["\\$`]/.test(cmd[k + 1] || '')) k++;
        s += cmd[k] || '';
      }
      add(s); q = true; i = k; continue;
    }
    if (c === '\\' && /[ "']/.test(n || '')) { add(n); i++; continue; }
    if (c === '&' || c === '|') { end(); if (n === c) { out.push({ op: c + c }); i++; } else out.push({ op: c }); continue; }
    if (c === '<' || c === '>') {
      end();
      let op = c;
      if (n === c) { op += c; i++; }
      if (c === '>' && cmd[i + 1] === '&') { i++; while (/\d/.test(cmd[i + 1] || '')) i++; continue; }   // 2>&1
      if (c === '>' && cmd[i + 1] === '|') i++;
      out.push({ op }); continue;
    }
    if (c === '(') { end(); out.push({ op: '(' }); continue; }
    if (c === ')' || c === '`' || c === '{' || c === '}') { end(); continue; }
    add(c);
  }
  end();
  return out;
}

// A path in front (C:/Python312/python.exe, /usr/bin/python3) and an .exe ending are the same runner.
const WORD_RUNNER = /^(?:.*[\\/])?(?:python[\d.]*w?|pyw?|node|deno|bun|bash|sh|zsh|pwsh|powershell|cscript|wscript|osascript|ruby|perl|lua|hs|iex|invoke-expression)(?:\.exe)?$/i;
const SHELL_RUNNER = /^(?:.*[\\/])?(?:bash|sh|zsh|pwsh|powershell)(?:\.exe)?$/i;
const SOURCE_RUNNER = /^(?:source|\.)$/;                 // only in command position: `git add .` runs nothing
const PREFIX = /^(?:sudo|exec|nohup|time|env|start|call|cmd(?:\.exe)?|command|xargs|nice|timeout|\/[ck]|\d+)$|^\w+=/i;
const READER = /^(?:cat|type|gc|get-content|more)$/i;   // its file is the code when it feeds a runner
const CODE_FLAG = /^(?:-c|-e|-p|-m|--eval|--print|-command|-encodedcommand|-ec)$/i;  // inline code, no script file
const SUBST_READ = /\$\(\s*(?:(?:cat|type|gc|get-content)\s+|<\s*)(?:"([^"]+)"|'([^']+)'|([^)\s]+))/gi;
const PATHISH = /^(?:\.{1,2}[\\/]|~[\\/])/;

/**
 * The files a command RUNS (not the ones it only names):
 * - a runner's SCRIPT: its first argument that is a file, quoted or not, flags skipped - never the data the script is
 *   handed after it (Windows review of #723, 2026-12-09: `python3 analyze.py session.jsonl` was held because a
 *   transcript QUOTES an input API - the class of the 2026-12-01 ledger case; and `python3 "my dir/tool"` passed,
 *   because quoted words were stripped before a runner's files were read);
 * - the INPUT of a runner without a script (`python3 -`, `python3 < x`, `cat x | python3 -`, `Get-Content x | iex`,
 *   `iex (Get-Content x)`): what it reads is its code (a collaborator's Windows check on #302, 2026-11-02);
 * - a file read into a runner's inline code (`python3 -c "$(cat x)"`), and the runs inside a shell's -c code;
 * - a `./`, `.\`, `../` or `~/` path in command position (`./tool`, PowerShell `& ".\my dir\tool"`): it runs whatever
 *   its name (weak-checks run 2026-11-29, finding 24).
 * A runner reads only its own segment (`python3 fix.py && git add ledger.md` runs fix.py, never ledger.md; 2026-12-01),
 * a runner's name inside quoted text runs nothing, and a redirect target is written, not run (2026-11-06). Known limit:
 * a file that does not exist yet when the command is checked (`cp tool x && python3 x`) cannot be read.
 */
function runFiles(cmd, cwd, depth) {
  const files = [];
  const segs = [];
  let parts = [], part = { w: [], stdin: [] }, atCmd = true, redir = null;
  const flush = () => { parts.push(part); part = { w: [], stdin: [] }; atCmd = true; };
  for (const x of shellWords(cmd)) {
    if (x.op) {
      if (['&&', '||', ';', '&'].includes(x.op)) { flush(); segs.push(parts); parts = []; }
      else if (x.op === '|') flush();
      else if (x.op === '(') atCmd = true;
      else redir = x.op;
      continue;
    }
    if (redir) { if (redir === '<') part.stdin.push(x.t); redir = null; continue; }
    const cmdPos = atCmd;
    if (atCmd && (x.q || !PREFIX.test(x.t))) atCmd = false;
    part.w.push({ t: x.t, q: x.q, cmdPos });
  }
  flush(); segs.push(parts);
  for (const ps of segs) {
    ps.forEach((p, i) => {
      p.w.forEach((x, k) => {
        if (x.cmdPos && PATHISH.test(x.t)) files.push(x.t);
        const runner = ((!x.q || x.cmdPos) && WORD_RUNNER.test(x.t)) || (x.cmdPos && !x.q && SOURCE_RUNNER.test(x.t));
        if (!runner) return;
        let ran = false, reader = false;
        for (let j = k + 1; j < p.w.length; j++) {
          const a = p.w[j];
          if (!a.q && READER.test(a.t)) { reader = true; continue; }
          if (reader) { if (!a.t.startsWith('-')) { files.push(a.t); ran = true; } continue; }
          if (a.t === '-') break;
          if (CODE_FLAG.test(a.t)) {
            const code = (p.w[j + 1] || {}).t || '';
            for (const m of code.matchAll(SUBST_READ)) files.push(m[1] || m[2] || m[3]);
            if (depth < 2 && SHELL_RUNNER.test(x.t)) files.push(...runFiles(code, cwd, depth + 1));
            ran = true; break;
          }
          if (a.t.startsWith('-')) continue;
          if (isFile(cwd, a.t)) { files.push(a.t); ran = true; break; }
        }
        if (ran) return;
        files.push(...p.stdin);
        const prev = ps[i - 1];
        if (prev) {
          const h = prev.w.findIndex((y) => y.q || !PREFIX.test(y.t));
          if (h >= 0 && !prev.w[h].q && READER.test(prev.w[h].t)) {
            for (const y of prev.w.slice(h + 1)) if (!y.t.startsWith('-')) files.push(y.t);
          }
          files.push(...prev.stdin);
        }
      });
    });
  }
  return files;
}

function check(toolName, toolInput, cwd, instance) {
  const inst = instance || { patterns: [], allow: {} };
  if (TOOL_NAME.test(toolName || '') && !inst.allow['computer-control-tool']) {
    return { id: 'computer-control-tool', reason: 'a tool that controls the computer the person is sitting at' };
  }
  if (typeof (toolInput || {}).command === 'string' && HOTKEY_SCRIPT.test(toolInput.command) && !inst.allow['windows-input']) {
    return { id: 'windows-input', reason: 'a hotkey-tool script that sends keys or clicks' };
  }
  const pats = DEFAULTS.map(([id, src, reason]) => [id, new RegExp(src, 'i'), reason]).concat(inst.patterns);
  for (const text of texts(toolName, toolInput, cwd)) {
    for (const [id, re, reason] of pats) {
      if (!inst.allow[id] && re.test(text)) return { id, reason };
    }
  }
  return null;
}

async function main() {
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  let data;
  try { data = JSON.parse(input); } catch (e) { return console.log('{}'); }
  const cwd = data.cwd || process.env.CLAUDE_PROJECT_DIR;
  const hit = check(data.tool_name, data.tool_input, cwd, loadInstance(process.env.CLAUDE_PROJECT_DIR || cwd));
  if (!hit) return console.log('{}');
  console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
    permissionDecisionReason: `no-input-control [${hit.id}]: ${hit.reason} — the AI never operates the person's mouse `
      + 'or keyboard; reading the screen is fine. A brain that needs this declares it in .claude/rules/no-input-control.json '
      + '("allow": {"<id>": "<why>"}).' } }));
}

if (require.main === module) main();
else module.exports = { check, loadInstance, DEFAULTS };
