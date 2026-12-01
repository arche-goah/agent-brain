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
// A path in front (C:/Python312/python.exe, /usr/bin/python3) and an .exe ending are the same runner.
const RUNNER = /(?:^|[\s;&|(`"'\/\\])(?:python[\d.]*w?|pyw?|node|deno|bun|bash|sh|zsh|pwsh|powershell|cscript|wscript|osascript|ruby|perl|lua|hs|source|\.|iex|invoke-expression)(?:\.exe)?(?=[\s;&|)`"']|$)/i;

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
    // A documentation file a command hands to an interpreter or an eval is a script for that command
    // (a collaborator's Windows check on #302, 2026-11-02: write the code into notes.txt, then
    // `python3 notes.txt` or `iex (Get-Content notes.txt -Raw)` - both steps passed). `cat`/`grep` stay unread.
    // A documentation file counts as a script only where the shell itself hands it over: quoted text is an
    // argument (a path opened for READING inside `python3 -c "…open('x.md')…"`, a runner's name inside a
    // printf text) and a redirect target is written, not run. Measured 2026-11-06 on the macOS instance: a
    // read of a ledger inside `-c`, and twice an append of a ledger entry whose text named the interpreter,
    // were refused because the ledger's own content describes the OS input path. Script files keep the
    // full reading (quoted or not).
    const bare = ti.command.replace(/"(?:[^"\\]|\\.)*"|'[^']*'/g, ' ').replace(/>{1,2}\s*\S+/g, ' ');
    // A runner reads the files of ITS OWN shell segment: `python3 fix.py && git add ledger.md` runs fix.py, never
    // ledger.md (2026-12-01: a commit of a ledger whose text quotes an old input incident was held twice, because a
    // runner anywhere in the command made every token a script).
    const runToks = new Set();
    for (const seg of bare.split(/&&|\|\||[;\n]/)) {   // a pipe stays one segment: `cat x.md | python3 -` runs x.md
      if (RUNNER.test(seg)) for (const t of seg.split(/[\s()<>"'`]+/)) runToks.add(t);
    }
    const runs = runToks.size > 0;
    const docToks = new Set(bare.split(/[\s;&|()<>"'`]+/));
    // The file a runner is handed, or a path run directly, is read WHATEVER its name (weak-checks run 2026-11-29,
    // finding 24: `python3 tool` and `./tool` without an extension passed with the same content that held as
    // `python3 tool.py`; so did code written to notes.txt and copied to `tool`). Binary files are skipped (a NUL in
    // the first 8 KB): a compiled program's string table names APIs it may never call here.
    const seen = new Set();
    const readScript = (tok) => {
      if (!tok || seen.has(tok) || OWN_FILES.test(tok)) return;
      seen.add(tok);
      const fp = path.isAbsolute(tok) ? tok : path.join(cwd || process.cwd(), tok.replace(/^~(?=[\\/])/, require('os').homedir()));
      try {
        const st = fs.statSync(fp);
        if (!st.isFile() || st.size >= 2_000_000) return;
        const buf = fs.readFileSync(fp);
        if (buf.subarray(0, 8192).includes(0)) return;
        out.push(buf.toString('utf8'));
      } catch (e) { /* not a file */ }
    };
    for (const tok of ti.command.split(/[\s;&|()<>"'`]+/)) {
      if (SCRIPT_EXT.test(tok) || (runToks.has(tok) && DOC_EXT.test(tok))) readScript(tok);
    }
    for (const tok of docToks) {
      if (runToks.has(tok) || /^(?:\.{1,2}[\\/]|~[\\/])/.test(tok)) readScript(tok);
    }
  }
  return out;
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
