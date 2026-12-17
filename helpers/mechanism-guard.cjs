#!/usr/bin/env node
/**
 * mechanism-guard.cjs — PreToolUse(Bash): blocks local ad-hoc workarounds for which
 * the setup has a documented, persistent mechanism.
 *
 * WHY (incident 2026-07-31): instead of a static DHCP reservation on the router,
 * `networksetup -setmanual` on the end device was suggested. The local hack works
 * immediately but leaves NOTHING in the system: it doesn't survive a reset, isn't
 * recorded in any role, isn't visible to any operator. Operator directive: "we want
 * to build a clean, reliable show system ... there must be no ignoring that."
 *
 * The guard doesn't force a detour — it forces an EXPLICIT decision: either the
 * documented path, or a deliberate justification in the command (marker `MECHANISM-OK:`).
 * That way a deviation can no longer happen silently.
 *
 * CORE/INSTANCE SPLIT: this guard is the mechanism (core). The rules themselves are
 * instance knowledge (which rig, which doc paths) and are loaded at runtime from
 *   <project>/.claude/rules/mechanism-rules.json
 * Format: [{ "pattern": "<JS regex>", "was": "...", "stattdessen": "...",
 *           "needs_operator_word": true|false, "foreground_only": true|false }, ...]
 * `foreground_only: true` = the rule fires only for a command that would hold the session
 * (Bash without run_in_background); the same command detached is the defined path.
 * `monitor_only: true` = the rule fires only for a Monitor command — a stream whose buffering decides
 * whether its events arrive at all (a background Bash reports once at its end; buffering is moot there).
 * `background_only: true` = the rule fires only for a command started with run_in_background (Bash or
 * PowerShell): a job whose end is its only report and which has no bound of its own. Monitor is left out,
 * the harness bounds it (timeout_ms).
 * If the file is missing or broken, the guard blocks nothing (fail-open, read-only hook).
 * A newly discovered shortcut gets a rule there only when no existing part - a tool, a default, one reader - can keep
 * it from arising (rules/thinking-protocol.md, Fewest holds).
 *
 * OPERATOR'S WORD (added 2026-10-12): a rule whose documented path is "agree it with the
 * operator first" may set `needs_operator_word: true`. Then the marker alone does not open
 * it — its justification has to carry the operator's word in a CHECKABLE form: a quotation
 * ("…", „…", “…”) plus the date it was said (YYYY-MM-DD), or a pointer to a decision file
 * (path[:line]) that exists. Incident (2026-09-12): two merges in a shared repo carried the
 * marker with a verbatim operator quote that stands in no transcript of that day — a real
 * but unspecific order had been smoothed into a crisp permission while writing the marker.
 * The guard cannot read the transcript, but it can refuse the shape that lets a paraphrase
 * pass as a quote: no quote, no date, no file = nothing anyone can check afterwards. Rules
 * without the flag keep the old behaviour; a brain that never sets it changes nothing.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const { withoutPublished, answerHalves } = require('./published-text.cjs');

// A heredoc body is literal text ONLY when its consumer cannot execute it. Scanning the
// raw command without stripping produces a false positive on any heredoc that merely
// QUOTES the banned mechanism as prose (found live: a commit message documenting a
// "msg.exe via Task Scheduler" finding tripped the msg(\.exe)? rule, though no such
// command ever ran). Same root-cause class as scripts/hooks/cross-instance-push-watch.cjs's
// original bug (an instance-side hook, fixed independently the same day).
//
// BUT stripping EVERY heredoc turns the guard off through one syntax: `bash <<EOF`,
// `ssh host <<EOF`, `python3 - <<EOF`, `eval "$(cat <<EOF …)"` all EXECUTE their body.
// Measured against the fixture rule \bfixture-shortcut\b: 7 of 8 executed shapes went
// from "seen" to "blind" with a blanket strip. So the consumer decides, and the default
// is fail-closed — an unknown consumer keeps its body in the scanned text.
const HEREDOC_EXECUTES = /(^|[|;&]|\$\(|\()\s*(eval|source|\.)\s/;
const HEREDOC_PROSE_CONSUMER = /(?:^|[|;&]|\$\(|\()\s*(?:cat|tee)(?:\s+[^<|;&]*)?$/;

function stripHeredocs(cmd) {
  return cmd.replace(
    /(^|\n)([^\n]*?)(<<-?\s*(['"]?)(\w+)\4[^\n]*\n[\s\S]*?\n\5\b)/g,
    (match, lead, before) => {
      // `before` is everything on the line up to `<<`; its last command is the consumer.
      if (HEREDOC_EXECUTES.test(before)) return match;        // eval/source run the text
      if (!HEREDOC_PROSE_CONSUMER.test(before)) return match; // unknown: keep scanning it
      return `${lead}${before}<<HEREDOC-STRIPPED>>`;
    }
  );
}

// A MESSAGE argument (git commit -m "…", gh … --body/--title "…") MENTIONS a command, it does not
// run it. Measured 2026-10-16: an instance rule refused a commit whose message had a line starting
// with a guarded command; most instance rules anchor at line starts, so every multi-line message
// that names one of them tripped. Only the quoted message text is cut out, and only when it cannot
// execute: a double-quoted message holding $( … ) or backticks runs that code and stays scanned
// (its heredoc prose is already handled by stripHeredocs above). Same cut as the network-drive gate.
const MESSAGE_ARG = /(^|\s)(?:-m|--message|--body|--title|--subject)(?:\s+|=)("(?:[^"\\]|\\.)*"|'[^']*')/g;

function stripMessages(cmd) {
  return cmd.replace(MESSAGE_ARG, (match, lead, text) =>
    text[0] === '"' && /\$\(|`/.test(text) ? match : `${lead}MESSAGE-STRIPPED`);
}

// TOOL RULES (added 2026-10-11): a tool environment that is meant to be driven through its MCP
// server — not through its internals (IPC files, the server's source run by hand, GUI drivers) —
// declares those internals ITSELF, in a `mechanism-rules.json` at the tool's root. Incident: a
// session on a second machine could not take the defined path (its MCP came from the released
// plugin, the request assumed a clone) and built its own client, wrote probes straight into the
// server's IPC file and drove the GUI. Nothing stopped it: this guard only knew the instance's
// own rules, and the tool declared nothing. The instance cannot be expected to know every tool's
// internals; the tool can. So the guard finds tool rule files on both ways a tool arrives:
//   - a server script referenced in <project>/.mcp.json (a clone): walk up from the script;
//   - an enabled plugin (installed_plugins.json + enabledPlugins): its install root.
// Tool rule file: {"tool": "<name>", "rules": [{"pattern", "was", "instead", "target"}]}.
// target "command" (default) = the Bash/Monitor command; target "path" = the file a Write/Edit
// touches. Instance rules keep their format and may use "target" too.
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list
const os = require('os');

// A `|` the shell never runs as a pipe is no command separator for the rules: an escaped `\|`, and a `|`
// inside single quotes or inside double quotes outside `$( … )` (measured 2026-11-03 on the macOS instance:
// `grep -n "Monitor\|collab-watch.sh" SKILL.md` and `sed … ci-watch.sh | grep "usage\|ci-watch.sh"` were held as a
// waiting script started in the foreground — the rule saw `|collab-watch.sh` as a pipe into the script).
// Such a `|` becomes `¦` in the text the rules read; a real pipe stays.
function literalPipes(cmd) {
  if (!cmd) return cmd;
  let out = '', q = '', sub = 0;
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    if (c === '\\' && q !== "'" && i + 1 < cmd.length) {
      out += c + (cmd[i + 1] === '|' ? '¦' : cmd[i + 1]); i++; continue;
    }
    if (q === "'") { if (c === "'") q = ''; out += c === '|' ? '¦' : c; continue; }
    if (q === '"') {
      if (c === '$' && cmd[i + 1] === '(') sub++;
      else if (c === ')' && sub) sub--;
      else if (c === '"' && !sub) q = '';
      out += c === '|' && !sub ? '¦' : c; continue;
    }
    if (c === "'" || c === '"') q = c;
    out += c;
  }
  return out;
}

// A byte-order mark is read past (Windows editors write one); a rules file that exists but still does not parse is
// recorded in `unreadable` and named by `--check` - before, it dropped every rule in it without a word (audit-audit
// 2026-12-14 AA-6). Like a broken rule it holds nothing (Fewest holds).
const unreadable = [];
function readJson(p, rulesFile) {
  try {
    const text = fs.readFileSync(p, 'utf8');
    return JSON.parse(text.charCodeAt(0) === 0xfeff ? text.slice(1) : text);
  } catch (e) {
    if (rulesFile && e.code !== 'ENOENT') unreadable.push(`${p}: ${e.message}`);
    return null;
  }
}

// COMMAND WORDS (2026-12-12, macOS instance): a rule about RUNNING a script reads the programs the line runs, not its
// text. The foreground rule for the two lint wrappers matched a script name that stood only in a quoted register value
// after "(" ("... (core-push-lint.sh writes <sha>.red; ...)") - three holds that day, none ran a lint; the regex took the
// "(" inside the quotes for a subshell. A rule with `command_word` (a regex on the program's file name) is tested
// against the first word of every segment (shell-segments.cjs: split only outside quotes) after assignments and the
// wrappers env/command/exec/nohup/time/bash/sh/zsh and the loop keywords. A quoted word in that place is the program
// too (review of #1030: excluding it let `bash "core/scripts/x.sh"` pass); `$X` / `${X}` inside the word is expanded
// from an assignment of the same line (`L=<path>; bash "$L"`, `D=<dir>; bash "$D/x.sh"`), a variable left unresolved
// names no program; a subshell's `(` `)` and backticks around the word are dropped (`(x.sh)`, `$(x.sh)`).
const WRAPPER_WORDS = new Set(['env', 'command', 'exec', 'nohup', 'time', 'bash', 'sh', 'zsh', 'until', 'while', 'if',
  'then', 'do', 'else', '!']);
function commandWords(cmd) {
  const { segments, words } = require('./shell-segments.cjs');
  const vars = {}; const out = [];
  for (const seg of segments(cmd)) {
    const ws = words(seg);
    let i = 0, afterWrapper = false;
    for (; i < ws.length; i++) {
      const a = /^([A-Za-z_]\w*)=(.*)$/.exec(ws[i].w);
      if (a) { vars[a[1]] = a[2]; afterWrapper = false; continue; }
      if (!ws[i].q && WRAPPER_WORDS.has(ws[i].w)) { afterWrapper = true; continue; }
      if (afterWrapper && !ws[i].q && ws[i].w.startsWith('-')) continue;   // env -i, bash -x
      break;
    }
    if (i >= ws.length) continue;
    const w = ws[i].w.replace(/\$\{?([A-Za-z_]\w*)\}?/g, (m, n) => (vars[n] !== undefined ? vars[n] : m))
      .replace(/^[(`]+/, '').replace(/[)`;]+$/, '');
    if (w && !/^\$\{?[A-Za-z_]\w*\}?$/.test(w)) out.push(w);
  }
  return out;
}

function compile(list, source) {
  if (!Array.isArray(list)) return [];
  return list
    .filter((r) => r && (r.pattern || r.command_word || Array.isArray(r.writes_to)) && r.was && (r.stattdessen || r.instead))
    .map((r) => {
      try {
        // `command_word` alone: the line runs that program. With a `pattern` too: it runs it AND the pattern matches
        // (a rule about HOW it is run, e.g. without --fast, keeps its pattern for that part).
        const cw = r.command_word ? toRegExp(String(r.command_word)) : null;
        const pre = r.pattern ? toRegExp(String(r.pattern)) : null;
        return { re: pre || cw, was: r.was, instead: r.stattdessen || r.instead,
                 test: cw ? (c) => commandWords(c).some((w) => cw.test(w.split(/[\\/]/).pop())) && (!pre || pre.test(c))
                   : undefined,
                 // 'raw': the command with its message text left in — for a rule about the FORM of
                 // that text (multi-line text belongs in a file), which the cut below would hide.
                 target: r.target === 'path' ? 'path' : r.target === 'raw' ? 'raw' : 'command', source,
                 needsOperatorWord: r.needs_operator_word === true,
                 foregroundOnly: r.foreground_only === true, monitorOnly: r.monitor_only === true,
                 backgroundOnly: r.background_only === true,
                 // `pr_repos`: the rule holds only a `gh pr create` whose RESOLVED target repo is listed (helpers/pr-repo.cjs:
                 // --repo, else env -C / cd / cwd through the origin URL) - the repo's name in the text is not needed.
                 prRepos: Array.isArray(r.pr_repos) ? r.pr_repos.map((s) => String(s).toLowerCase()) : null,
                 ownPr: r.own_pr === true,
                 // `writes_to`: project-relative files; the rule holds a command that WRITES one of them (writeTargets,
                 // resolved against the call's cwd), not one that names it. Without the field the pattern decides.
                 writesTo: Array.isArray(r.writes_to) ? r.writes_to.map(String).filter(Boolean) : null };
      } catch (e) {
        broken.push({ id: r.id || String(r.pattern).slice(0, 40), source, error: String(e && e.message || e).slice(0, 160) });
        return null;
      }
    })
    .filter(Boolean);
}

// A pattern JavaScript cannot compile used to drop its rule without a word: measured 2026-12-09 on a Windows
// instance, a rule written with Python's leading inline flag `(?s)` had guarded nothing for two days, and nobody
// knew. Two answers: a LEADING inline flag group (`(?s)`, `(?i)`, `(?si)` - the form Python and PCRE writers use)
// becomes the JS flags it means, and the rule works; any other pattern that does not compile is recorded in
// `broken`, written to the log once per rule and day, and named at the session start (`--check`, run by
// helpers/session-bootup.sh). It holds nothing: the translation closes the measured case, the rest is an edge
// case whose visibility is enough (core PR #918, "Fewest holds"; macOS review of #895, 2026-12-10).
const broken = [];
function toRegExp(pattern) {
  try { return new RegExp(pattern); } catch (e) {
    const m = /^\(\?([imsu]+)\)/.exec(pattern);
    if (!m) throw e;
    return new RegExp(pattern.slice(m[0].length), [...new Set(m[1])].join(''));
  }
}

function walkUpFor(start, name, maxUp) {
  let dir = start;
  for (let i = 0; i <= maxUp; i++) {
    const cand = path.join(dir, name);
    if (fs.existsSync(cand)) return cand;
    const up = path.dirname(dir);
    if (up === dir) break;
    dir = up;
  }
  return null;
}

function toolRuleFiles(project) {
  const found = new Set();
  // 1. clones: every path-like argument of an MCP server in the project's .mcp.json
  const mcp = readJson(path.join(project, '.mcp.json'));
  for (const srv of Object.values((mcp && mcp.mcpServers) || {})) {
    for (const a of [srv && srv.command, ...((srv && srv.args) || [])]) {
      if (typeof a !== 'string' || !/[\\/]/.test(a)) continue;
      const abs = path.isAbsolute(a) ? a : path.join(project, a);
      if (!fs.existsSync(abs)) continue;
      const f = walkUpFor(path.dirname(abs), 'mechanism-rules.json', 6);
      if (f) found.add(f);
    }
  }
  // 2. enabled plugins: project settings decide over user settings
  const home = os.homedir();
  const enabled = Object.assign({},
    ((readJson(path.join(home, '.claude', 'settings.json')) || {}).enabledPlugins) || {},
    ((readJson(path.join(project, '.claude', 'settings.json')) || {}).enabledPlugins) || {},
    ((readJson(path.join(project, '.claude', 'settings.local.json')) || {}).enabledPlugins) || {});
  const installed = (readJson(path.join(home, '.claude', 'plugins', 'installed_plugins.json')) || {}).plugins || {};
  for (const [name, entries] of Object.entries(installed)) {
    if (enabled[name] !== true || !Array.isArray(entries)) continue;
    for (const e of entries) {
      const f = e && e.installPath && path.join(e.installPath, 'mechanism-rules.json');
      if (f && fs.existsSync(f)) found.add(f);
    }
  }
  // 3. the core submodule itself, when no enabled plugin ships the same tool's rules — a brain
  // without the plugin had the core's own rules inert (measured 2026-10-21, raw-API merge passed).
  // With both present the PLUGIN wins on purpose, even if older: it is the released state the brain consumes.
  const sub = path.join(project, 'core', 'mechanism-rules.json');
  const subTool = fs.existsSync(sub) && (readJson(sub) || {}).tool;
  if (subTool && ![...found].some((f) => (readJson(f) || {}).tool === subTool)) found.add(sub);
  return [...found];
}

// The purchase register (operator 2026-11-12, translated: "there must not be wildly scattered shopping lists"):
// measured that day on the macOS instance, one list, ten timestamped copies and five CSVs side by side. Once the
// instance names its register in .claude/rules/purchase-register.json, a NEW file whose name matches one of its
// `list_patterns` is refused - by Write/Edit, and by a shell redirect, tee, touch or the target of cp/mv. The
// register itself and an existing file pass; the words are instance data.
function registerRules(project) {
  const data = readJson(`${project}/.claude/rules/purchase-register.json`) || {};
  const reg = String(data.register || '').replace(/\\/g, '/').replace(/^\.\//, '');
  const pats = (Array.isArray(data.list_patterns) ? data.list_patterns : []).filter((s) => typeof s === 'string' && s);
  if (!reg || !pats.length) return [];
  let words;
  try { words = new RegExp(pats.join('|'), 'i'); } catch (_) { return []; }
  const isList = (p) => {
    const f = String(p).replace(/^["']|["']$/g, '').replace(/\\/g, '/');
    return f && !f.endsWith(reg) && words.test(f.split('/').pop());
  };
  const exists = (p) => {
    const f = String(p).replace(/^["']|["']$/g, '').replace(/\\/g, '/');
    try { return fs.existsSync(path.isAbsolute(f) ? f : path.join(project, f)); } catch (_) { return false; }
  };
  const TOK = `("[^"]+"|'[^']+'|[^\\s;&|()<>]+)`;
  // PowerShell writes files with cmdlets, not redirects (Windows review on #521): the target is the first
  // positional or the value of -FilePath/-Path/-LiteralPath, after any other flags; Copy-Item/Move-Item name it
  // with -Destination. Groups: 1 redirect/tee/touch, 2 cp/mv, 3 cmdlet, 4 Copy-/Move-Item.
  const PSFLAGS = `(?:\\s+-(?:ItemType|Encoding|Value|InputObject)\\s+\\S+|\\s+-(?:Force|Append|NoNewline|NoClobber))*`;
  const shell = new RegExp(`(?:>>?|\\btee\\b(?:\\s+-a)?|\\btouch\\b)\\s*${TOK}`
    + `|\\b(?:cp|mv)\\b[^\\n;&|]*\\s${TOK}\\s*(?=$|[\\n;&|)])`
    + `|\\b(?:Out-File|Set-Content|Add-Content|New-Item)\\b${PSFLAGS}(?:\\s+-(?:FilePath|Path|LiteralPath))?\\s+${TOK}`
    + `|\\b(?:Copy-Item|Move-Item)\\b[^\\n;&|]*\\s-Destination\\s+${TOK}`, 'gi');
  // Only a NEW list is refused, as the path rule does: a write into an existing list passes.
  const target = (m) => m[1] || m[2] || m[3] || m[4];
  const base = {
    was: 'a separate shopping list next to the purchase register (a new list file, a dated copy, a CSV per shop or project)',
    instead: `One row per purchase in the register \`${reg}\` (header and checks: \`python3 core/scripts/product-sources.py register check\` (or \`python\`); `
      + 'due rows: `register due`). A list for one order session is a filter of the register, not a file.',
    source: 'agent-brain (purchase register)', needsOperatorWord: false, foregroundOnly: false, monitorOnly: false, prRepos: null,
  };
  return [
    Object.assign({ target: 'path', test: (_c, fp) => !!fp && isList(fp) && !exists(fp) }, base),
    Object.assign({ target: 'command', test: (c) => [...String(c || '').matchAll(shell)].some((m) => isList(target(m)) && !exists(target(m))) }, base),
  ];
}

function loadRules() {
  const project = process.env.CLAUDE_PROJECT_DIR || '.';
  const rules = compile(readJson(`${project}/.claude/rules/mechanism-rules.json`, true), 'this instance');
  try { rules.push(...registerRules(project)); } catch (_) {}
  let files = [];
  try { files = toolRuleFiles(project); } catch (_) { files = []; }
  for (const f of files) {
    const data = readJson(f, true);
    if (data && Array.isArray(data.rules)) rules.push(...compile(data.rules, data.tool || path.dirname(f)));
  }
  return rules;
}

// The operator's word behind the marker, in the three shapes the guard can check without a
// transcript. Quote shapes are the ones question-gate.cjs accepts for a deferred question;
// three characters minimum so an empty pair ("") does not count as a quotation.
const QUOTE_RE = /"[^"\n]{3,}"|„[^“”"\n]{3,}[“”"]|“[^”\n]{3,}”/;
const DATE_RE = /\b20\d{2}-\d{2}-\d{2}\b/;

// A pointer is a path-like token (contains a slash) after the marker, optionally with
// `:line` or `#anchor`; it counts only if the file exists — relative paths resolve against
// the project. Only record files count (.md/.txt/.json/.jsonl/.yaml): a script or a binary
// records no decision. A `:line` beyond the file's end is a pointer into nothing.
const RECORD_FILE_RE = /\.(md|txt|json|jsonl|ya?ml)$/i;
function pointerExists(text, project) {
  const tokens = text.match(/(?:~|[A-Za-z]:)?[\w.~-]*[\\/][\w.\\/~-]*(?::\d+)?/g) || [];
  for (const raw of tokens) {
    const t = raw.replace(/[),.;:]+$/, '');
    const m = /^(.*?)(?::(\d+))?$/.exec(t);
    let p = m[1].replace(/#.*$/, '');
    if (!RECORD_FILE_RE.test(p)) continue;
    if (p.startsWith('~')) p = path.join(os.homedir(), p.slice(1));
    if (!path.isAbsolute(p)) p = path.join(project, p);
    let st = null;
    try { st = fs.statSync(p); } catch (_) { continue; }
    if (!st.isFile()) continue;
    if (m[2]) {
      let lines = 0;
      try { lines = fs.readFileSync(p, 'utf8').split('\n').length; } catch (_) { continue; }
      if (Number(m[2]) > lines) continue;
    }
    return true;
  }
  return false;
}

// What the marker's justification is missing for a rule that needs the operator's word;
// an empty list means it carries one.
// Everything the operator said in this transcript: typed prompts (also typed ahead mid-turn) and answers through the
// question tool, pasted blocks removed (turn-kind.cjs). null = no transcript to read - the form check alone decides.
function operatorSaid(transcript) {
  let raw = '';
  try { raw = transcript ? fs.readFileSync(transcript, 'utf8') : ''; } catch (_) { return null; }
  if (!raw) return null;
  const { operatorPrompt, operatorWords, questionAnswers } = require('./turn-kind.cjs');
  const answered = questionAnswers();
  const out = [];
  for (const line of raw.split('\n')) {
    let d = null;
    try { d = JSON.parse(line); } catch (_) { continue; }
    const p = operatorPrompt(d);
    if (p) out.push(operatorWords(p));
    if (answered(d)) {
      for (const b of d.message.content) {
        // Only the answer halves: the question half is the AI's own text (Windows review 2026-11-12).
        if (b && b.type === 'tool_result') {
          out.push(answerHalves(typeof b.content === 'string' ? b.content
            : (Array.isArray(b.content) ? b.content : []).map((x) => (x && x.text) || '').join('\n')));
        }
      }
    }
  }
  return out.join('\n');
}

const norm = (s) => s.toLowerCase().replace(/\s+/g, ' ').trim();
const QUOTES_G = /"([^"\n]{3,})"|„([^“”"\n]{3,})[“”"]|“([^”\n]{3,})”/g;

// The quotation has the right FORM - is it also the operator's WORD? Measured 2026-11-06 on the macOS instance: the
// guard checked quotes plus a date only, while root-cause-gate and autonomous-idle-gate already checked the quote
// against the operator's messages; the operator released the same check here on 2026-11-08 (question tool). One
// quoted passage found in what the operator said is enough; without a readable transcript the form check stands.
function quoteNotSaid(justification, transcript) {
  const said = operatorSaid(transcript);
  if (said === null) return false;
  const hay = norm(said);
  for (const m of justification.matchAll(QUOTES_G)) {
    if (hay.includes(norm(m[1] || m[2] || m[3] || ''))) return false;
  }
  return true;
}

function operatorWordMissing(justification, project, transcript) {
  const quote = QUOTE_RE.test(justification);
  const date = DATE_RE.test(justification);
  if (quote && date && !pointerExists(justification, project) && quoteNotSaid(justification, transcript)) {
    return ['a quotation that stands in the operator\'s own messages of this session (typed or answered) - the quoted '
      + 'words were not found there; for an older word point at the file that records it (path[:line])'];
  }
  if (quote && date) return [];
  if (pointerExists(justification, project)) return [];
  const missing = [];
  if (!quote) missing.push('a quotation of the operator in "…" or „…"');
  if (!date) missing.push('the date it was said (YYYY-MM-DD)');
  missing.push('or instead a pointer to a decision file that exists (path[:line])');
  return missing;
}

// `own_pr: true` (release probe 2.1.14, the operator's instance): a rule that holds `gh pr merge` because a PR belongs to
// its author lets a PR pass whose body carries THIS instance's key - the author is the one merging. Measured: the three
// merges of the release (#992 #993 #994, all opened by the merging instance) each needed a MECHANISM-OK; the rule could
// not tell its own PR from another's. CI, OS checks, open findings and the other instance's content review stay with
// merge-request-gate and content-review-gate, which run on the same call. Unreadable PR or no key = the rule holds.
// Review of #1023 (2026-12-15): the target came from a PR URL anywhere in the line (a comment included), only the first
// of two merges was read, and a foreign body that quoted our key passed. Now: exactly one `gh pr merge` call (shell
// comments dropped by the one parser), its target is that call's own argument (a number with --repo, or a PR URL), and
// "own" is scripts/instance_key.py is_self - the author is the viewer's login AND the body's FIRST key is ours (no key =
// not own, stricter than is_self, as before).
const MERGE_VALUE_FLAGS = new Set(['-R', '--repo', '-b', '--body', '-F', '--body-file', '-t', '--subject', '-A',
  '--author-email', '--match-head-commit']);
function mergeTarget(w) {   // w: the words of one `gh pr merge` call, from `gh` on
  let repo = '';
  let sel = '';
  for (let i = 3; i < w.length; i++) {
    const x = String(w[i]);
    if (/^--repo=/.test(x)) { repo = x.slice(7); continue; }
    if (x === '-R' || x === '--repo') { repo = w[++i] || ''; continue; }
    if (MERGE_VALUE_FLAGS.has(x)) { i++; continue; }
    if (!x.startsWith('-') && !sel) sel = x;
  }
  const url = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)\/?$/.exec(sel);
  if (url) return { repo: url[1], nr: url[2] };
  return /^\d+$/.test(sel) && /^[\w.-]+\/[\w.-]+$/.test(repo) ? { repo, nr: sel } : null;
}
function ownPr(cmd, project, ps) {
  try {
    const mrg = require('./merge-request-gate.cjs');
    const { invocations } = require('./published-text.cjs');
    const { keyFor, selfId } = require('./instance-key-gate.cjs');
    const key = keyFor(selfId(project));
    const calls = invocations(cmd, ps, 'gh', ['pr'], ['merge']);
    if (!key || !calls || calls.length !== 1) return false;
    const t = mergeTarget(calls[0]);
    if (!t) return false;
    const pr = mrg.readPr(t);
    const author = String((pr.author && pr.author.login) || '').toLowerCase();
    const first = /<!--\s*instance-key:\s*([0-9a-f]{6,40})\s*-->/i.exec(String(pr.body || ''));
    return !!author && author === mrg.viewerLogin().toLowerCase() && !!first && first[1].toLowerCase() === key;
  } catch (_) { return false; }   // CHECK-OK: unreadable = not own, the rule holds (strict side)
}

// EFFECT, NOT TEXT (audit 2026-12-14, row AA-18): rules read the command text, so a read of a protected file, a write
// into a scratch COPY of it, and `gh pr merge --help` were held like the act itself. Two readers of the effect:
// - writesToHit: the files the command writes (shell-segments writeTargets), resolved against the call's cwd and compared
//   with <project>/<file>; a target the reader cannot resolve ($VAR, ~) that ends in the file's name still holds.
// - helpOnly: every segment is a gh/git call with --help (or a pager/filter of its output) - it prints text, nothing else.
const realish = (p) => {
  try { return fs.realpathSync(p); } catch (_) {}   // CHECK-OK: a target that does not exist yet - its folder decides next
  try { return path.join(fs.realpathSync(path.dirname(p)), path.basename(p)); } catch (_) { return path.resolve(p); }   // CHECK-OK: no folder either - compared as written, the protected file exists
};
// macOS and Windows disks are case-insensitive by default: `.CLAUDE/Settings.json` is the protected file there
const fold = (p) => (process.platform === 'win32' || process.platform === 'darwin' ? p.toLowerCase() : p).replace(/\\/g, '/');
// Programs that only READ the files they name as plain arguments (no flag value, no redirect target); `source` runs them.
const READERS = new Set(['cat', 'head', 'tail', 'grep', 'egrep', 'fgrep', 'rg', 'less', 'more', 'wc', 'diff', 'cmp', 'jq',
  'stat', 'file', 'md5', 'md5sum', 'shasum', 'sha1sum', 'sha256sum', 'test', '[', 'du', 'nl', 'sort', 'source', '.']);
// Programs that print the NAME they are given: a reader only while nothing runs on their output.
const NAME_PRINTERS = new Set(['ls', 'echo', 'printf', 'realpath', 'readlink']);
const GIT_READS = new Set(['diff', 'log', 'show', 'blame', 'status', 'ls-files', 'grep', 'add', 'commit', 'cat-file', 'ls-tree', 'check-ignore']);
const PRE = /^(?:env|command|sudo|nice|time|nohup|exec|if|elif|while|until|then|else|do|!|\{)$/;
const CHANGES_FOLDER = /(?:^|[\s;&|("'`{])(?:cd|pushd|popd|chdir)(?=[\s"';)]|$)|\s(?:-C|--chdir)/;

// Inline code passes only when EVERY call in it is a known read (deep review of #1073: a list of write calls missed
// `open(f,'r+')`, `Path(f).open('w')`, cpSync, fileinput). Perl and ruby are never read.
const READ_CALLS = new Set(('if for while in and or not return with as assert elif except lambda switch catch function def import from '
  + 'print load loads dumps read read_text read_bytes readline readlines readFileSync parse stringify log len str int float bool list dict '
  + 'set tuple sorted reversed enumerate range zip map filter forEach sum min max any all next iter repr type isinstance items keys '
  + 'values entries get join split strip lstrip rstrip splitlines startswith endswith lower upper format count index find search match '
  + 'fullmatch findall finditer group groups compile sub test includes slice trim append push extend exists is_file basename dirname resolve '
  + 'Path expanduser require exit toString').split(' '));
function readsOnly(code) {
  if (/[\])]\s*\(|\w`|\*\*?\w+\s*\)/.test(code)) return false;   // a computed callee, a tagged template, unpacked arguments
  const own = new Set([...code.matchAll(/\b(?:def|function)\s+(\w+)/g)].map((m) => m[1]));
  for (const m of code.matchAll(/([\w.]*?)(\w+)\s*\(/g)) {
    const [, on, fn] = m;
    let depth = 1; let i = m.index + m[0].length; const from = i;
    while (i < code.length && depth) { if (code[i] === '(') depth++; else if (code[i] === ')') depth--; i++; }
    const args = code.slice(from, i - 1);
    if (fn === 'open') {
      let flat = args; while (/\([^()]*\)/.test(flat)) flat = flat.replace(/\([^()]*\)/g, '');
      const opts = flat.split(',').slice(/\.$/.test(on) && !/\b(?:io|codecs)\.$/.test(on) ? 0 : 1).map((x) => x.trim()).filter(Boolean);
      if (opts.every((o) => /^(?:["']r[bt]?["']|(?:encoding|errors|newline)\s*=\s*["'][\w-]*["'])$/.test(o))) continue;
      return false;
    }
    if (fn === 'dump' && /,\s*sys\.stdout\b/.test(args)) continue;
    if (fn === 'write' && /stdout\.$/.test(on)) continue;
    if (fn === 'replace' && !/\bos\.$/.test(on) && /^\s*(?:["'][^"'\n]*["']|\/[^\n]+\/\w*)\s*,/.test(args)) continue;   // str.replace(a, b)
    if (!READ_CALLS.has(fn) && !own.has(fn)) return false;
  }
  return true;
}

// FAIL CLOSED (review of #1073): writeTargets reads a fixed set of write forms; every other form (`dd of=`, `git checkout
// -- f`, `perl -pi`, PowerShell) would pass. So a call that NAMES a protected file holds unless each segment that names it
// is a known reader using it as a plain argument. PowerShell: only a single plain read call passes.
// The folder a name is relative to is never followed through the line (deep review of #1073: a `cd` in a subshell, `cd -`,
// a backgrounded `cd`, `env -C` each sent a write to the wrong folder): one leading `cd <existing folder>` sets it; with any
// other folder change a relative name counts as the file when the file's path ends in it.
// Debt: a name built by an expansion (`${F%.bak}`) or read from a file's content is not seen.
function namesOutsideReader(cmd, want, cwd, ps) {
  const ss = require('./shell-segments.cjs');
  const home = os.homedir();
  const names = [...want].map((w) => w.slice(w.lastIndexOf('/') + 1));
  let base = cwd;
  let rest = String(cmd).replace(/\\\r?\n/g, ' ');   // a continued line is one line
  const lead = /^\s*cd\s+(?:--\s+)?(?:"([^"$`\\]+)"|'([^']+)'|([^\s"'$`\\;&|()<>*?{~-][^\s"'$`\\;&|()<>*?{]*))\s*(?:&&|;|\n)/.exec(rest);
  if (lead && !ps) {
    const dir = path.resolve(cwd, ss.fromShellPath(lead[1] || lead[2] || lead[3]));
    if (fs.existsSync(dir)) { base = dir; rest = rest.slice(lead[0].length); }
  }
  const moved = CHANGES_FOLDER.test(rest);
  // the path-like tokens of a text that end in a protected file's name and resolve to it (or cannot be resolved)
  const naming = (text) => {
    const t = String(text).replace(/\\/g, '/');
    const low = fold(t);
    for (const b of names) {
      let i = low.indexOf(b);
      while (i >= 0) {
        const end = i + b.length;
        if (!/[^\s'"`()<>|;&=,{}]/.test(t[end] || ' ')) {
          let s = i;
          while (s > 0 && /[^\s'"`()<>|;&=,]/.test(t[s - 1])) s--;
          const tok = t.slice(s, end);
          if (/[$*?[{]/.test(tok)) return true;   // unresolvable ($VAR, glob): it may be the file
          // a bare name with no folder (`find .claude -name settings.json`, `Join-Path .claude settings.json`,
          // `path.join('.claude','settings.json')`) is joined to its folder elsewhere: it may be the file (review of #1073)
          if (fold(tok) === b) return true;
          const abs = tok.startsWith('~') ? path.join(home, tok.slice(1)) : ss.fromShellPath(tok);
          if (want.has(fold(realish(path.resolve(base, abs))))) return true;
          if (moved && !path.isAbsolute(abs)) {
            const tail = '/' + path.posix.normalize(fold(abs)).replace(/^(?:\.\.\/)+/, '');
            if ([...want].some((w) => w.endsWith(tail))) return true;
          }
        }
        i = low.indexOf(b, i + 1);
      }
    }
    return false;
  };
  // PowerShell copies into a folder under the source's own name
  if (ps && /\b(?:Copy-Item|Move-Item|cpi|mi|copy|move|cp|mv)\b/i.test(cmd) && names.some((b) => fold(cmd).includes(b))) return true;
  if (ps) return naming(cmd) && !/^\s*(?:Get-Content|gc|type|Select-String|Test-Path|Get-Item)\b[^;|&<>\n$(){}`]*$/i.test(cmd);
  // a text the splitter does not read ($'..\'..'), or one whose output another program runs on
  if (naming(rest) && (/\$'[^']*\\'/.test(rest) || /\b(?:xargs|parallel|eval)\b|\|\s*(?:\S+\s+)*?(?:\S*\/)?(?:ba|z|da|k)?sh(?=\s|$)/.test(rest))) return true;
  // an interpreter reading its script from a heredoc: the body is code, read as code
  for (const m of rest.matchAll(ss.INTERP_HEREDOC)) {
    if (naming(m[3]) && !readsOnly(m[3])) return true;
    rest = rest.replace(m[3], '');
  }
  for (const seg of ss.segments(rest)) {
    const ws = ss.words(seg);
    let k = 0;
    while (ws[k] && (/^[A-Za-z_]\w*=/.test(ws[k].w) || PRE.test(ws[k].w))) k++;
    const prog = ((ws[k] && ws[k].w) || '').split('/').pop().toLowerCase().replace(/\.exe$/, '');
    const args = ws.slice(k + 1);
    const pos = args.filter((a) => !a.redirect && !a.w.startsWith('-'));
    // copied INTO a folder the file keeps its own name: `cp /tmp/x/settings.json .claude/`, `cp -t .claude ..`
    if (/^(?:cp|mv|install|rsync|ln)$/.test(prog) && pos.length > 1) {
      const bare = (w) => w.replace(/\\/g, '/').replace(/\/+$/, '');
      if (pos.some((d) => pos.some((x) => x !== d && (d === pos[pos.length - 1] || args.some((a) => /^(?:-\w*t|--target-directory)/.test(a.w)))
        && names.includes(fold(bare(x.w).split('/').pop()))
        && naming(`${bare(d.w)}/${bare(x.w).split('/').pop()}`)))) return true;
    }
    if (!naming(seg)) continue;
    const hits = args.map((a, j) => ({ a, j })).filter(({ a }) => naming(a.w));
    // a protected file as a redirect target, as or inside a flag's value (`--output f`, `of=f`), or in a quoted text
    // that holds more than one line or a substitution: not a plain argument
    const plain = hits.every(({ a, j }) => !a.redirect && !(args[j - 1] && (args[j - 1].redirect || /^(?:-o|-O|--output)$/.test(args[j - 1].w)))
      && !a.w.startsWith('-') && !/\n|`|\$\(/.test(a.w));
    if (!plain) return true;
    if (!hits.length && ws[k] && naming(ws[k].w)) continue;   // the file is RUN, not written
    if (/^(?:ba|z|da)?sh$/.test(prog) && pos[0] && hits.length === 1 && hits[0].a === pos[0] && !args.some((a) => /^-\w*c/.test(a.w))) continue;
    if (READERS.has(prog)) { if (prog === 'grep' && /\$\(|`/.test(rest) && args.some((a) => /^-\w*l/.test(a.w))) return true; continue; }
    if (NAME_PRINTERS.has(prog) && !/\$\(|`/.test(rest)) continue;
    if (prog === 'sed' && args[0] && args[0].w === '-n' && args[1] && /^[\d,$p;\s]+$/.test(args[1].w)) continue;
    if (prog === 'awk' && pos[0] && !naming(pos[0].w) && !args.some((a) => a.w.startsWith('-i')) && !/[>|]|system|getline/.test(pos[0].w)) continue;
    if (prog === 'cp') {
      const last = pos[pos.length - 1];
      if (!hits.some(({ a }) => a === last) || /\{,\.\w+\}$/.test(last.w)) continue;   // the source, or `cp f{,.bak}`
      return true;
    }
    if (prog === 'git') {
      let j = 0;
      while (args[j] && args[j].w.startsWith('-')) j += /^-[Cc]$/.test(args[j].w) ? 2 : 1;
      if (args[j] && GIT_READS.has(args[j].w)) continue;
      return true;
    }
    if (ss.INTERP.test(prog) && !/^(?:perl|ruby)/.test(prog)) {
      if (args.length === 3 && args[0].w === '-m' && args[1].w === 'json.tool') continue;
      const ci = args.findIndex((a) => a.w === '-c' || a.w === '-e');
      if (ci >= 0 && hits.every(({ j }) => j === ci + 1) && readsOnly(args[ci + 1].w)) continue;
    }
    return true;
  }
  return false;
}
function writesToHit(cmd, files, project, cwd, ps, scanText) {
  const unresolved = [];
  let targets = [];
  const base = cwd || project;
  try { targets = require('./shell-segments.cjs').writeTargets(cmd, base, unresolved); } catch (_) { return true; }   // CHECK-OK: unreadable = held (strict side)
  const want = new Set(files.map((f) => fold(realish(path.resolve(project, f)))));
  const home = os.homedir();
  if (targets.some((t) => want.has(fold(realish(t.startsWith('~') ? path.join(home, t.slice(1)) : t))))) return true;
  const norm = (s) => fold(String(s)).replace(/["']/g, '');
  if (unresolved.some((u) => files.some((f) => norm(u) === norm(f) || norm(u).endsWith(`/${norm(f)}`)))) return true;
  try { return namesOutsideReader(scanText || cmd, want, base, ps); } catch (_) { return true; }   // CHECK-OK: unreadable = held (strict side)
}
const HELP_READERS = new Set(['head', 'tail', 'less', 'more', 'grep', 'cat']);
function helpOnly(cmd) {
  try {
    const ss = require('./shell-segments.cjs');
    // one line, nothing substituted: a second command can hide in either (deep review of #1073)
    if (/[\n`]|\$\(/.test(cmd.trim())) return false;
    // a help call that writes (`gh --help > f`, `cat x > f; gh --help`) is no help-only call (review of #1073)
    const unresolved = [];
    if (ss.writeTargets(cmd, '', unresolved).length || unresolved.length) return false;
    const segs = ss.segments(cmd).filter((s) => s.trim());
    let help = false;
    const ok = segs.length > 0 && segs.every((s) => {
      const ws = ss.words(s).map((x) => x.w).filter((w) => !/^[A-Za-z_]\w*=/.test(w));
      const prog = (ws[0] || '').split('/').pop();
      if (HELP_READERS.has(prog)) return true;
      if (prog !== 'gh' && prog !== 'git') return false;
      // `--help` after subcommand words only (and -C/-R/--repo with their value): `git commit -m --help` is a commit
      let j = 1;
      while (j < ws.length && ws[j] !== '--help') {
        if (/^(?:-C|-c|-R|--repo)$/.test(ws[j])) j += 2;
        else if (ws[j].startsWith('-')) return false;
        else j++;
      }
      if (ws[j] !== '--help') return false;
      help = true;
      return true;
    });
    return ok && help;
  } catch (_) { return false; }   // CHECK-OK: unreadable = no help call, every rule reads the command (strict side)
}

// One `BROKEN RULE` line per rule and day: the log is read only while a rule is broken, so a clean rules file costs
// nothing here.
function logBroken(project) {
  const file = `${project}/.claude-state/mechanism-guard.log`;
  const day = new Date().toISOString().slice(0, 10);
  let seen = '';
  // CHECK-OK: no log yet means nothing was logged today - the line is written, nothing is allowed here
  try { seen = fs.readFileSync(file, 'utf8'); } catch (_) {}
  const fresh = broken.filter((b) => !seen.split('\n').some((l) => l.startsWith(day)
    && l.includes(` BROKEN RULE (${b.source}) ${b.id}: `)));
  if (!fresh.length) return;
  try {
    fs.appendFileSync(file, fresh.map((b) => `${new Date().toISOString()} BROKEN RULE (${b.source}) ${b.id}: ${b.error}\n`).join(''));
  } catch (_) {}
}

// `--check`: the session start names every rule that does not compile (helpers/session-bootup.sh), one line each;
// silent when every rule compiles.
if (process.argv[2] === '--check') {
  loadRules();
  for (const b of broken) {
    console.log(`!! mechanism-guard: rule ${b.id} (${b.source}) does not compile in JavaScript and guards nothing: ${b.error}`
      + ' - fix its pattern in the rules file (a leading (?s)/(?i) is translated, other Python-only syntax is not)');
  }
  for (const u of unreadable) {
    console.log(`!! mechanism-guard: rules file ${u} - it cannot be read, so none of its rules guards anything; fix the JSON`);
  }
  hookExit(0);
}

let input = '';
process.stdin.on('data', (d) => (input += d));
process.stdin.on('end', () => {
  let cmd = '';
  let filePath = '';
  let background = false;
  let hinTool = '';
  let transcript = '';
  let hinCwd = '';
  let monitor = false;
  try {
    const hin = JSON.parse(input);
    hinTool = hin.tool_name || '';
    transcript = hin.transcript_path || '';
    hinCwd = hin.cwd || '';
    const ti = hin.tool_input || {};
    cmd = ti.command || '';
    // Monitor always runs detached; Bash only with run_in_background.
    monitor = hin.tool_name === 'Monitor';
    background = monitor || ti.run_in_background === true;
    filePath = (ti.file_path || ti.notebook_path || '').replace(/\\/g, '/');
  } catch (_) {
    hookExit(0);
  }
  // A marker is a deliberate, justified deviation. It opens every rule as before — except a
  // rule that needs the operator's word, which reads the justification before it opens.
  const marker = /MECHANISM-OK:([\s\S]*)$/.exec(cmd);
  const project = process.env.CLAUDE_PROJECT_DIR || '.';
  const rules = loadRules();
  // A broken rule guards nothing. It is named, never held on (Fewest holds, #918): one log line per rule and day -
  // not one per tool call - and one start line per session (`--check` below, run by the session start).
  if (broken.length) logBroken(project);

  // The published text of gh/git (messages, titles, bodies, fields) is data, not a command: the
  // shared extraction blanks exactly those values and leaves every other byte for the rules
  // (published-text.cjs). A line it cannot read to the end keeps the two older cuts.
  const stripped = literalPipes((cmd && withoutPublished(cmd, false)) || stripMessages(stripHeredocs(cmd)));
  let held = false;
  const onlyHelp = !!cmd && helpOnly(cmd);
  for (const r of rules) {
    if (onlyHelp && r.target !== 'path') continue;
    const hit = r.writesTo ? (!!cmd && writesToHit(cmd, r.writesTo, project, hinCwd, hinTool === 'PowerShell',
        withoutPublished(cmd, hinTool === 'PowerShell') || stripMessages(cmd)))
      : r.test ? r.test(stripped, filePath)
      : r.target === 'path' ? (filePath && r.re.test(filePath))
      : r.target === 'raw' ? (cmd && r.re.test(cmd)) : (cmd && r.re.test(stripped));
    if (!hit || (r.foregroundOnly && background) || (r.monitorOnly && !monitor)
        || (r.backgroundOnly && (!background || monitor))) continue;
    if (r.prRepos) {
      let targets = [];
      try { targets = require('./pr-repo.cjs').prTargets(cmd, hinCwd || project, hinTool === 'PowerShell'); } catch (_) {}
      if (!targets.some((t) => r.prRepos.includes(t))) continue;
    }
    if (r.ownPr && !marker && ownPr(cmd, project, hinTool === 'PowerShell')) continue;
    held = true;
    let missing = [];
    if (marker) {
      if (!r.needsOperatorWord) continue;
      missing = operatorWordMissing(marker[1], project, transcript);
      if (missing.length === 0) continue;
    }
    const how = marker
      ? `This rule needs the OPERATOR'S WORD behind the marker, and the justification does not carry\n` +
        `one that can be checked. Missing:\n  - ${missing.join('\n  - ')}\n` +
        `A paraphrase is not a quotation: write only what the operator actually said, with its date,\n` +
        `or point at the file where the decision is recorded. If there is no such word, that is the\n` +
        `finding — report it, do not run the command.`
      : r.target === 'path'
      ? `A file write cannot carry the marker. If the documented path really doesn't fit, do it as a\n` +
        `shell command that ends with "# MECHANISM-OK: <justification>" — visible and justified.`
      : `Only if that path does not fit: the same command with "# MECHANISM-OK: <why>" (goes in the change log).` +
        (r.needsOperatorWord
          ? `\nThis rule needs the operator's word: the justification must quote it ("…" plus the\n` +
            `date YYYY-MM-DD) or point at a decision file that exists (path[:line]).`
          : '');
    // Short (operator 2026-10-31: hook output "as short and informative as possible"): measured
    // 238 refusals in two weeks on the macOS instance, median 923 characters - mostly the rule's
    // incident story and a three-line marker boilerplate. The first clause of `was` says what is
    // refused; the incident stays in the rule file it came from.
    const what = String(r.was).split(/\s(?:—|-)\s|:\s\S+\s20\d\d-\d\d-\d\d|\.\s/)[0].slice(0, 200);
    const msg =
      `MECHANISM CHECK (${r.source}): ${what}\n` +
      // `{core}` in a rule's text is this core's folder, absolute: a relative `scripts/x` does not run from a brain's
      // root, where the core is `core/` (review of #1075)
      `Documented path: ${String(r.instead).replace(/\{core\}/g, path.join(__dirname, '..').replace(/\\/g, '/'))}\n` + how;
    cmd = cmd || `write ${filePath}`;
    try {
      fs.appendFileSync(
        `${process.env.CLAUDE_PROJECT_DIR || '.'}/.claude-state/mechanism-guard.log`,
        `${new Date().toISOString()} BLOCKED: ${cmd.slice(0, 200)}\n`
      );
    } catch (_) {}
    console.log(JSON.stringify({
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'deny',
        permissionDecisionReason: msg,
      },
    }));
    hookExit(0);
  }
  // A long run no rule names (2026-10-31, helpers/long-runs.cjs): a script that declares itself
  // `long-run: detached`, or one the operator once had to background by hand. A marker opens it.
  // PowerShell too (Windows review of #691): long-runs.cjs learns from a PowerShell run, so the hold reads it as well
  if (!background && !marker && isShell(hinTool)) {
    let lr = null;
    try { lr = require('./long-runs.cjs').longRunScript(stripped, project, transcript, hinCwd); } catch (_) {}
    if (lr) {
      console.log(JSON.stringify({
        hookSpecificOutput: {
          hookEventName: 'PreToolUse',
          permissionDecision: 'deny',
          permissionDecisionReason:
            `MECHANISM CHECK (agent-brain): ${lr.script} runs long in the foreground (${lr.why}).\n\n` +
            'The setup has a documented path for this:\n  Start the same command with Bash run_in_background ' +
            'and keep working; read its result line before claiming anything (Working Rule #13).',
        },
      }));
      hookExit(0);
    }
  }
  // A marker no rule of this guard needed (release probe 2.1.14: two pushes onto train/next carried MECHANISM-OK written
  // ahead, no rule held them, and each counted as an override). Said once as context, never held: the marker is dropped
  // next time. Not said when the command is a long run the marker opens, nor for a file write (it carries no marker).
  if (marker && !held && isShell(hinTool)) {
    let lr = null;
    if (!background) { try { lr = require('./long-runs.cjs').longRunScript(stripped, project, transcript, hinCwd); } catch (_) {} }   // CHECK-OK: unreadable long-run list = the note may be said, it holds nothing
    if (!lr) {
      console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', additionalContext:
        'mechanism-guard: none of its rules holds this command - the MECHANISM-OK marker was not needed here; leave it ' +
        'off next time (a marker passes a hold, it is no habit; shared-working-copy-guard reads the same marker for its own holds).' } }));
    }
  }
  hookExit(0);
});
