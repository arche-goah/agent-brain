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
// Dear ImGui names its layout cursor (where the next widget is drawn) like the Win32 pointer call; a UI source edit was
// held for it (reported 2026-12-31). Exactly the `ImGui` namespace is exempt: other namespaces (a Win32 binding under any
// name), members of objects and the bare name stay held.
const LAYOUT_CURSOR = `(?<!\\bImGui::)${j('SetCursor', 'Pos')}`;
const WIN_API = `(?:${[['Send', 'Input'], ['keybd', '_event'], ['mouse', '_event'], [LAYOUT_CURSOR], ['Send', 'Keys'],
  ['SetForeground', 'Window'], ['App', 'Activate']].map((p) => j(...p)).join('|')})`;
// How code uses such a name, form by form (review of #1189: called, reached, typed or quoted were not all - six calls that
// were held before passed). A name in a sentence, in a list of names or between backticks is text about it. A new form
// goes in here with its case AND its prose control in the fixture.
const GAP = '(?:\\s|[\\\\`]\\r?\\n|/\\*[^*]*\\*/)*';   // white space, a continued line, a comment
// The VBA statement with an argument that is no literal (`X title`, `X keys, True`, `X Chr(65)`): nothing in it tells it
// from a sentence, so it counts only as a whole statement - from the line's start, an `If … Then` or a `:` behind code, to
// the line's end, a comment, `Else` or the next statement.
const VBA_NAME = `(?:${j('Send', 'Keys')}|${j('App', 'Activate')})`;
const VBA_TERM = '(?:"[^"\\n]*"|[\\w.$]+(?:\\([^()\\n]*(?:\\([^()\\n]*\\)[^()\\n]*)*\\)[\\w.]*)?)';
const VBA_SP = '[ \\t]*(?:_\\r?\\n[ \\t]*)?';   // a statement goes on over a line that ends in _
const VBA_FROM = '(?:(?:^|[\\r\\n]|\\\\n)[ \\t]*(?:Else:?[ \\t]+)?|\\bIf\\b[^\\n]{1,200}[^\\s,][ \\t]+(?:Then|Else)[ \\t]+|[=("][^\\n]{0,200}:[ \\t]*)';
const VBA_END = '[ \\t]*(?:$|[\\r\\n]|\\\\[rn]|[ \\t]\'|[ \\t]Else\\b|:[ \\t]*(?:End|Exit|DoEvents|Application|Sleep)\\b)';
const WIN_CODE = [
  `${VBA_FROM}${VBA_NAME}[ \\t]${VBA_SP}(?:\\w+:=)?${VBA_TERM}(?:${VBA_SP}[&+]${VBA_SP}${VBA_TERM})*`
    + `(?:${VBA_SP},${VBA_SP}(?:\\w+:=)?(?:True|False|-?\\d+|\\w*wait\\w*))?${VBA_END}`,   // X title  X keys, True
  `[.:"'\\\\]${WIN_API}\\b`,                                               // u.X  N::X  'X'  "user32\X"
  `\\b${WIN_API}${GAP}\\(`,                                                // X(
  `\\b${WIN_API}\\s*\\)\\s*\\(`,                                           // (X)(
  // X "a"  X {Enter}  X 2, 0; a quote right behind the name that ends a string (`echo "uses X"`) is no argument
  `\\b${WIN_API},?(?:[ \\t]*(?:\\{|\\d+\\s*,)|[ \\t]+"|"(?!\\s*$|[ \\t]*[\\r\\n]|[ \\t]+[|&>]|[);,\\]](?!")))`,
  `\\b(?:Sub|Function)\\s+${WIN_API}\\s+Lib\\s*[\\\\"'\`]|#define\\s+\\w+\\s+${WIN_API}\\b`,   // Declare Sub X Lib "user32"
  `\\b(?:return|yield)\\s+${WIN_API}\\s*(?:[;,}\\n]|$)`,                   // return X
  `\\[\\s*${WIN_API}\\s*\\](?!\\()`,                                       // [X]::Send  $t = [X]
  `\\b${WIN_API}(?:(?:\\s*\\n\\s*)?\\.\\w|::|\\s*\\.\\s*(?:SendWait|Send|Flush)\\b)`,   // X.SendWait
  `\\bimport[\\s\\\\]+(?:\\([\\s\\\\]*)?(?:[\\w.*]+(?:\\s+as\\s+\\w+)?[\\s\\\\]*,(?:[\\s\\\\]|#[^\\n]*\\n)*)*${WIN_API}\\b(?![ \\t]+(?!(?:as|from|hiding|qualified)\\b)[a-z])`,   // import a, X as k (`import X is …` is a sentence)
  `[\\[{](?:[\\w:\\s]+,)*\\s*(?:["']?\\w+["']?\\s*:\\s*)?${WIN_API}\\s*(?:[,:}]|\\](?!\\((?:[a-z]+://|[./#<]|[\\w./-]+\\.(?:md|html?)\\b))|as\\b)`,   // { X as k }  [X, y]  {1: X}, no Markdown link [X](https://…)
  `,\\s*${WIN_API}(?:\\s+as\\s+\\w+)?\\s*\\}`,                             // {a::{b}, X as k}
  `(?:=>?\\s*(?:[&@]\\s*|\`)?|[&@])${WIN_API}\\b`,                                  // f = X  &X
  `\\w\\((?:[^()\\n]{0,200}[\\s,])?\`?${WIN_API}\`?\\s*[,)]`,              // partial(X, 65)
  `\\[\\s*\`${WIN_API}\``,                                                 // u[`X`]
  `user32(?:\\.dll)?["']?,${WIN_API}\\b`,                                  // user32.dll,X
  `(?:\\.exe|%|\\$\\w+)["']?[ \\t]+["']?[^\\s"',]*user32(?:\\.dll)?["']?[\\s,^\`]+${WIN_API}\\b`,   // r.exe user32.dll X (rundll32 renamed)
  `\\brundll32[^\\n]{0,200}?user32[^\\s,]*[\\s,\`]+${WIN_API}\\b`,           // rundll32 user32.dll X
  `(?:\\|\\s*(?:%|foreach(?:-object)?)\\s+(?:-\\w+\\s+)?|-membername\\s+)${WIN_API}\\b`,   // $w | % X 'a'
].join('|');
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
  // The name in quotes, as every script has to write it (`tell application "...`, `Application('...')`, a variable set to
  // it), at the end of a path to the application, or its bundle id. A sentence ABOUT the click form, inside a program that
  // writes documentation, was held (measured 2026-12-21, macOS instance: a translation script whose text said the form does
  // nothing; the same day twice on running it).
  ['applescript-keys', `(?:(?:["']\\s*|Application\\(\\s*\`)${j('System ', 'Events')}|[/:]${j('System ', 'Events')}\\.app|${j('com.apple.', 'systemevents')})[\\s\\S]{0,300}\\b(?:${j('key', 'stroke')}|key code|click)\\b`,
    'AppleScript that types or clicks through System Events'],
  ['x11-wayland-tools', `\\b(?:${j('xdo', 'tool')}|${j('ydo', 'tool')}|${j('wty', 'pe')})\\b`,
    'a Linux tool that injects key or mouse events'],
  // The foreground-window switch is the operator's own rule word next to mouse and keys; the NirSoft
  // command-line tool sends keys and moves the pointer (both carried by the Windows alpha, 2026-10-26).
  // The API names count where code uses them (WIN_CODE); in a sentence they are text (2026-12-21, same incident).
  ['windows-input', `(?:${WIN_CODE})|\\b(?:${j('Auto', 'Hotkey')}|${j('nir', 'cmd')})\\b|\\b${j('WM', '_')}(?:KEY(?:DOWN|UP)|[LRM]BUTTON(?:DOWN|UP))\\b`,
    'a Windows call or tool that injects key or mouse input or switches the focused window'],
];
// A hotkey-tool script run directly is input automation whatever its lines say: its own commands
// (send, click, move) are too common as words to match on.
const HOTKEY_SCRIPT = /(?:^|[\s;&|("'`])[^\s;&|()"'`]*\.ahk\b/i;
const BARE_API = new RegExp(`\\b${WIN_API}\\b`, 'i');   // in a hotkey script the bare name IS the call
const TOOL_NAME = /(?:^|__)computer[-_]?use(?:__|$)|(?:^|__)computer_(?:click|type|key|move|drag|scroll|mouse)|remote-devices__computer/i;
const OWN_FILES = /(?:^|[\\/])(?:no-input-control\.cjs|test-no-input-control\.sh|no-input-control\.json)$/;
const SCRIPT_EXT = /\.(?:py|js|cjs|mjs|sh|ps1|ahk|applescript|scpt|vbs|bat|cmd)$/i;
const DOC_EXT = /\.(?:md|mdx|markdown|txt|rst)$/i;
// A path in front (C:/Python312/python.exe, /usr/bin/python3) and an .exe ending are the same runner.
const RUNNERS = 'python[\\d.]*w?|pyw?|node|deno|bun|bash|sh|zsh|pwsh|powershell|cscript|wscript|osascript|ruby|perl|source|\\.|iex|invoke-expression';
const RUNNER = new RegExp(`(?:^|[\\s;&|(\`"'\\/\\\\])(?:${RUNNERS})(?:\\.exe)?(?=[\\s;&|)\`"']|$)`, 'i');
const RUNNER_TOK = new RegExp(`^(?:.*[\\/\\\\])?(?:${RUNNERS})(?:\\.exe)?$`, 'i');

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

const READ_ONLY = /^(?:grep|egrep|fgrep|rg|head|tail|wc|ls|cat|cut|tr|nl|echo|printf|true|false|test|pwd|cd|diff|stat|select-string|sls|get-content|gc|type|get-childitem|dir|write-output|write-host)(?:\.exe)?$/i;
// `sed -n <from>,<to>p` prints lines and nothing else; every other sed can write (`w`, `-i`), so only this form reads.
const asReader = (cmd) => cmd.replace(/\bsed\s+-n\s+(['"]?)\d+(?:,(?:\d+|\$))?p\1(?=\s|$)(?![^;&|\n]*\s-)/g, 'head ');
const GIT_READ = /^(?:grep|log|show|diff|status|blame|ls-files)$/i;
// A command made only of readers searches FOR the words, it runs nothing (Windows instance 2026-12-09, measured
// on v2.1.8 and main: `grep -rn "<input library>" src/`, `rg`, `git grep` were denied - and so was the command
// that measured it). Every segment must start with a reader (git only with a reading verb), and nothing may carry
// a value on: no redirect into a file, no `$(…)`, backtick or `<(…)`, no assignment. Quoted text is the pattern.
function readsOnly(cmd) {
  const bare = asReader(cmd).replace(/"(?:[^"\\]|\\.)*"|'[^']*'/g, ' ').replace(/\d?>{1,2}\s*(?:&\d+|\/dev\/null)/gi, ' ');
  if (/\$\(|`|<\(|[<>]/.test(bare) || /(?:^|[\s;&|])\$?[A-Za-z_]\w*\s*=/.test(bare)) return false;
  return bare.split(/&&|\|\||[;|&\n]/).every((seg) => {
    const t = seg.trim().split(/\s+/).filter(Boolean);
    if (!t.length) return true;
    // A reader with a flag that starts a program is no reader (macOS content review of #901: `rg --pre <prog>`
    // runs <prog> on every file, `git grep -O<prog>` opens the hits with <prog>; `git -c core.pager=<prog>` and the
    // external diff/textconv drivers likewise).
    if (/^git(?:\.exe)?$/i.test(t[0])) {
      if (t.some((a) => /^(?:-O|--open-files-in-pager|-c$|--config-env|--ext-diff|--textconv)/.test(a))) return false;
      let i = 1;
      while (i < t.length && /^-/.test(t[i])) i++;
      return GIT_READ.test(t[i] || '');
    }
    if (/^rg(?:\.exe)?$/i.test(t[0]) && t.some((a) => /^--pre(?:-glob)?(?:=|$)/.test(a))) return false;
    return READ_ONLY.test(t[0]);
  });
}

// The text a command hands to git or gh as a message, a title or a body runs nowhere, so no pattern reads it (review of
// #1199: a commit message that ended in a name was held as code). It is cut only when ALL of the command is known to be
// harmless, down to every word: a list of what could carry the message on to a runner misses one every time (second
// review: a PowerShell variable, `./gh`, a function named git). A substitution, a variable outside a quoted text, a
// redirect into a file, an assignment, a path in front of git, a program or an option not named here: the command is read
// as it stands. The lists are what stands beside real messages (18954 commands of one machine, 2026-12-22).
const SH_TEXT = '\'[^\']*\'|"(?:[^"\\\\`$]|\\\\[\\s\\S]|\\$(?![({[\'"]))*"';
// PowerShell takes a curly quote for a straight one, and a backslash for a letter
const PS_TEXT = '@\'\\n(?:(?!\\n[\'‘’‚‛]@)[\\s\\S])*\\n\'@|@"\\n(?:(?!\\n["“”„]@)[^`$]|\\$(?![({[\'"]))*\\n"@|\'[^\'‘’‚‛]*\'|"(?:[^"“”„`$]|\\$(?![({[\'"]))*"';
const tokens = (text, extra) => `[ \\t]+|(?:2>&1|\\d?>[ \\t]*/dev/null)(?=[\\s;|&]|$)|(&&|\\|\\|?|;|\\n)|((?:[\\w./:+^~=%${extra}-]|${text})+)`;
const PLAIN = /^(?:cd|echo|grep|head|tail)$/;
const GIT_VERB = /^(?:add|commit|diff|log|merge|push|status|tag)$/;
const GIT_OPTION = /^(?:-[aAbmqsu]+|-\d+|--(?:message|amend|quiet|short|oneline|stat|no-edit|no-ff|no-verify)?|--format=.*)$/s;
const GH_VERB = /^(?:pr|issue) (?:close|comment|create|edit|merge|review)$|^api \S*\/(?:comments|issues|pulls)\b\S*$/;
const GH_OPTION = /^(?:-[bfFqRtX]|--(?:approve|base|body|body-file|comment|draft|head|jq|repo|request-changes|squash|title))$/;
// Which word takes the next one as its text. In git only where -m does: in `git log`, `diff` and `status` -m and -b take no
// value, and an option stood uncut behind them (`git log -1 -b --output=.git/config`, deep review of #1199).
const GIT_TEXT = /^(?:commit|merge|tag)$/, GIT_FLAG = /^(?:-[aqs]*m|--message)$/, GH_FLAG = /^(?:-b|-t|--body|--title)$/;
const TEXT_INLINE = /^(?:--(?:message|body|title)|["']?(?:body|title))=/;
const ARGUMENT = /^["']?[\w./:](?!.*::)/s;   // no option in quotes, no variable, no `ext::<program>` remote
function withoutMessages(cmd, ps) {
  const token = new RegExp(ps ? tokens(PS_TEXT, '\\\\') : tokens(SH_TEXT, ''), 'y');
  const segs = [[]], cuts = [];
  while (token.lastIndex < cmd.length) {
    const m = token.exec(cmd);
    if (!m) return cmd;
    if (m[1]) segs.push([]); else if (m[2]) segs[segs.length - 1].push({ t: m[2], at: m.index });
  }
  for (const seg of segs) {
    const w = seg.map((x) => x.t), git = /^git(?:\.exe)?$/.test(w[0]);
    if (!w.length || PLAIN.test(w[0])) continue;
    if (!git && !/^gh(?:\.exe)?$/.test(w[0])) return cmd;
    const verb = git && w[1] === '-C' ? 3 : 1;
    if (!(git ? GIT_VERB.test(w[verb]) : GH_VERB.test(`${w[1]} ${w[2]}`))) return cmd;
    const takesText = (x) => (git ? GIT_TEXT.test(w[verb]) && GIT_FLAG.test(x) : GH_FLAG.test(x));
    for (let i = verb + 1, text = false; i < w.length; i++) {
      if (text || TEXT_INLINE.test(w[i])) { cuts.push(seg[i]); text = false; continue; }   // a text is no flag itself (`-m -m <word>`)
      text = takesText(w[i]);
      if (!(git ? GIT_OPTION : GH_OPTION).test(w[i]) && !ARGUMENT.test(w[i])) return cmd;
    }
  }
  let out = '', from = 0;
  for (const c of cuts) { out += cmd.slice(from, c.at) + 'MESSAGE'; from = c.at + c.t.length; }
  return out + cmd.slice(from);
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
  const reader = typeof ti.command === 'string' && readsOnly(ti.command);
  for (const k of ['command', 'content', 'new_string', 'new_source', 'script']) {
    if (typeof ti[k] === 'string' && !(k === 'command' && reader)) out.push(ti[k]);
  }
  for (const e of Array.isArray(ti.edits) ? ti.edits : []) if (e && typeof e.new_string === 'string') out.push(e.new_string);
  // A command that runs a script file: the file's content counts as if it were typed here.
  if (typeof ti.command === 'string' && !reader) {
    // A documentation file a command hands to an interpreter or an eval is a script for that command
    // (a collaborator's Windows check on #302, 2026-11-02: write the code into notes.txt, then
    // `python3 notes.txt` or `iex (Get-Content notes.txt -Raw)` - both steps passed). `cat`/`grep` stay unread.
    // A documentation file counts as a script only where the shell itself hands it over: quoted text is an
    // argument (a path opened for READING inside `python3 -c "…open('x.md')…"`, a runner's name inside a
    // printf text) and a redirect target is written, not run. Measured 2026-11-06 on the macOS instance: a
    // read of a ledger inside `-c`, and twice an append of a ledger entry whose text named the interpreter,
    // were refused because the ledger's own content describes the OS input path. Script files keep the
    // full reading (quoted or not).
    // A redirect into any file is a write a later segment may run (a runner runs any name, `k` and `k.txt` too):
    // it stays visible as a marker. Only `/dev/null` and a descriptor (`2>&1`) write nothing.
    const bare = asReader(ti.command).replace(/"(?:[^"\\]|\\.)*"|'[^']*'/g, ' ')
      .replace(/>{1,2}(?:&\d+|\s*([^\s;&|<>()]+))/g, (m, t) => (t && !/^\/dev\/null$/i.test(t) ? ' WRITES_FILE ' : ' '));
    const runs = RUNNER.test(bare);
    // A doc file counts only in a segment that runs or feeds something: a runner reads the files of ITS OWN
    // segment (macOS instance 2026-12-08: `grep … ledger.md; python3 -c "…"` was refused because the ledger quotes
    // the AppleScript window lock). A pipe stays one segment (`cat x.md | python3 -` runs x.md); a segment that
    // carries a value to a later one (`$(…)`, backticks, `X=…`, PowerShell `$x = …`) keeps the whole-command reading,
    // and so does a segment that may write a file a later segment can run: a redirect into a file, or any command
    // that is neither a runner nor on the short read-only list below (the Windows content review of #865:
    // `cp x.md k.py; python3 k.py` ran x.md; the train review: `cat x.md > k; python3 k`, rsync, `| sponge` - a list
    // of copying tools always misses one, so the list names the readers instead).
    const FEEDS = /\$\(|`|(?:^|\s)\$?[A-Za-z_]\w*\s*=|\bWRITES_FILE\b/;
    const writesFile = (seg) => FEEDS.test(seg) || seg.split(/[|&]/).some((part) => {
      const cmd = part.trim().split(/[\s()]+/)[0];
      return cmd && !RUNNER_TOK.test(cmd) && !READ_ONLY.test(cmd);
    });
    // A doc file that stands after `<runner> [options] <script>` is that script's argument, not code run by the
    // interpreter (grandma3 session 2026-12-05: `node core/helpers/session-areas.cjs claim
    // docs/grandma3/offene-punkte.md` was refused because the ledger's text names the AppleScript window lock).
    // Only there: never across a pipe or `&`, never after a `<` (stdin), never after a script name a non-runner
    // reads (the Windows content review of #865: `cat a.py x.md | python3 -` and `python3 - a.py < x.md` ran x.md).
    // Nor where the script's output goes on to a runner: piped into one (`python3 a.py x.md | python3 -`) or
    // written by a feeding segment (`python3 a.py x.md > k.py; python3 k.py`) - the coordinating session's
    // counter-check of #865. A `name=` prefix is no part of the path (`dd if=x.md of=k.py`).
    const unprefix = (t) => t.replace(/^[\w-]*=/, '');
    const docToks = new Set();
    for (const seg of bare.split(/&&|\|\||[;\n]/)) {
      const feeds = runs && writesFile(seg);
      if (!(RUNNER.test(seg) || feeds)) continue;
      const parts = seg.split(/([|&])/);
      for (let p = 0; p < parts.length; p += 2) {
        let pipedToRunner = false;
        for (let q = p + 2; q < parts.length && parts[q - 1] === '|'; q += 2) if (RUNNER.test(parts[q])) pipedToRunner = true;
        const [head, ...stdin] = parts[p].split('<');
        const toks = head.split(/[\s()>"'`]+/).filter(Boolean).map(unprefix);
        let argFrom = toks.length;
        for (let i = 0; i < toks.length && argFrom === toks.length && !feeds && !pipedToRunner; i++) {
          if (!RUNNER_TOK.test(toks[i])) continue;
          let k = i + 1;
          while (k < toks.length && /^--?\w/.test(toks[k])) k++;
          if (k < toks.length && SCRIPT_EXT.test(toks[k])) argFrom = k + 1;
        }
        toks.forEach((t, i) => { if (i < argFrom && DOC_EXT.test(t)) docToks.add(t); });
        for (const t of stdin.join(' ').split(/[\s()>"'`]+/).map(unprefix)) if (DOC_EXT.test(t)) docToks.add(t);
      }
    }
    for (const tok of ti.command.split(/[\s;&|()<>"'`]+/).map(unprefix)) {
      if (!(SCRIPT_EXT.test(tok) || (runs && DOC_EXT.test(tok) && docToks.has(tok))) || OWN_FILES.test(tok)) continue;
      const fp = path.isAbsolute(tok) ? tok : path.join(cwd || process.cwd(), tok);
      try { if (fs.statSync(fp).size < 2_000_000) out.push(fs.readFileSync(fp, 'utf8')); } catch (e) { /* not a file */ }
    }
  }
  return out;
}

function check(toolName, toolInput, cwd, instance) {
  const inst = instance || { patterns: [], allow: {} };
  if (TOOL_NAME.test(toolName || '') && !inst.allow['computer-control-tool']) {
    return { id: 'computer-control-tool', reason: 'a tool that controls the computer the person is sitting at' };
  }
  if (typeof (toolInput || {}).command === 'string') {
    toolInput = { ...toolInput, command: withoutMessages(toolInput.command, toolName === 'PowerShell') };
  }
  if (typeof (toolInput || {}).command === 'string' && HOTKEY_SCRIPT.test(toolInput.command) && !inst.allow['windows-input']) {
    return { id: 'windows-input', reason: 'a hotkey-tool script that sends keys or clicks' };
  }
  if (/\.ahk$/i.test((toolInput || {}).file_path || '') && !inst.allow['windows-input']
    && texts(toolName, toolInput, cwd).some((x) => BARE_API.test(x))) {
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
