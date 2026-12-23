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
 * `needless_when: "<reader>"` = in a permission mode that opens no dialog the rule passes a command for which that
 * reader of helpers/text-in-command.cjs finds nothing to protect.
 * `quoted_data_unless: "<JS regex>"` = a quoted text that does not match it is data: a separator, blank or `/` in it
 * starts no command for the pattern (quotedData below). Bash only, and only where the whole command is read for certain.
 * A command rule reads its text with every run of more than eight equal blanks (space, tab, newline) cut to eight, so
 * a pattern that asks for nine or more in a row never matches; `"target": "raw"` reads the command as written, gaps kept.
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
const { withoutPublished, answerHalves, shellSegments } = require('./published-text.cjs');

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

// `quoted_data_unless`: a quoted text that does not match it is data to the rule. A pattern cannot know that a `;`, a
// bracket, a blank or a `/` stands inside quotes: it starts there, and from then on every quote pairs off by one, so a plain read
// behind `W="C:/x y"` or `echo "one; two"` was held (measured 2026-12-23 on a Windows instance). Those characters become
// `_`. Which quote opens and which closes says the shared reader of the command's words (shellSegments), over line ends too:
// pairs counted line by line let a write behind a text over two lines pass (Windows review of #1283). It releases a Bash
// command that is read for certain, nothing else: PowerShell quotes by rules of its own (a here-string with "it's", a
// backtick before a quote: six writes passed in the second review), and with an escaped quote, a backtick, a command
// substitution, a heredoc or an open quote anywhere in the command as typed the verdict of the pattern stands.
const plainlyQuoted = (raw) => !/\\["']|`|\$\(|<</.test(raw) && shellSegments(raw, false) !== null;
function quotedData(cmd, unless) {
  const segs = shellSegments(cmd, false);
  if (!segs) return cmd;
  let out = ''; let at = 0;
  const between = (to) => cmd.slice(at, to).replace(/["']/g, '_');   // a comment's apostrophe opens nothing
  for (const [from, to] of segs.flatMap((w) => w.spans)) {
    out += between(from) + cmd.slice(from, to).replace(/"[^"]*"|'[^']*'/g, (m) => (unless.test(m) ? m : m.replace(/[\s;&|(){}/]/g, '_')));
    at = to;
  }
  return out + between(cmd.length);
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

// COMMAND WORDS: the program word of every segment - one reader, helpers/shell-segments.cjs commandWords.
const { commandWords } = require('./shell-segments.cjs');

// A rule's pattern runs only on text that contains the words it needs (helpers/pattern-literals.cjs): the verdict is the
// same, a long command that names none of them costs nothing.
const { possible } = require('./pattern-literals.cjs');
const quick = (re) => { const may = possible(re.source, re.flags); return { test: (t) => may(t) && re.test(t) }; };

function compile(list, source) {
  if (!Array.isArray(list)) return [];
  return list
    .filter((r) => r && (r.pattern || r.command_word) && r.was && (r.stattdessen || r.instead))
    .map((r) => {
      try {
        // `command_word` alone: the line runs that program. With a `pattern` too: it runs it AND the pattern matches
        // (a rule about HOW it is run, e.g. without --fast, keeps its pattern for that part).
        const cw = r.command_word ? toRegExp(String(r.command_word)) : null;
        const re = r.pattern ? quick(toRegExp(String(r.pattern))) : null;
        return { re: re || cw, unless: r.quoted_data_unless ? toRegExp(String(r.quoted_data_unless)) : null, was: r.was, instead: r.stattdessen || r.instead,
                 test: cw ? (c) => commandWords(c).some((w) => cw.test(w.split(/[\\/]/).pop())) && (!re || re.test(c))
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
                 ownPr: r.own_pr === true, needlessWhen: r.needless_when || null };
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
    if (enabled[name] !== true) continue;
    const e = require('./plugin-records.cjs').ownRecord(entries, project);   // not another project's, maybe older, rules
    const f = e && e.installPath && path.join(e.installPath, 'mechanism-rules.json');
    if (f && fs.existsSync(f)) found.add(f);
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
// the target reader is merge-request-gate's mergeTarget(), the one reader of a `gh pr merge` target
function ownPr(cmd, project, ps) {
  try {
    const mrg = require('./merge-request-gate.cjs');
    const { invocations } = require('./published-text.cjs');
    const { keyFor, selfId } = require('./instance-key-gate.cjs');
    const key = keyFor(selfId(project));
    const calls = invocations(cmd, ps, 'gh', ['pr'], ['merge']);
    if (!key || !calls || calls.length !== 1) return false;
    const t = mrg.mergeTarget(calls[0]);
    if (!t) return false;
    const pr = mrg.readPr(t);
    const author = String((pr.author && pr.author.login) || '').toLowerCase();
    const first = /<!--\s*instance-key:\s*([0-9a-f]{6,40})\s*-->/i.exec(String(pr.body || ''));
    return !!author && author === mrg.viewerLogin().toLowerCase() && !!first && first[1].toLowerCase() === key;
  } catch (_) { return false; }   // CHECK-OK: unreadable = not own, the rule holds (strict side)
}

// HELP, NOT THE ACT (audit 2026-12-14, row AA-18): rules read the command text, so `gh pr merge --help` was held like the
// merge itself. helpOnly: every segment is a gh/git call with --help (or a pager/filter of its output) - it prints text,
// nothing else. A subcommand that runs another program (`git submodule foreach`, `git bisect run`, a gh extension) is no
// help call: its --help goes to that program, which may ignore it (review of #1073). Strict allowlist (fresh review of
// #1073 at 3ad9471b): the subcommand is one of gh's or git's own (an alias, an external `git-<x>`, a gh extension is
// not); no `-c`/`--config-env` (config can name a program: alias.*, man.<tool>.cmd, core.pager) and no leading
// NAME=value (MANPAGER, PAGER, GH_PAGER name one too). gh: built-ins of gh 2.97 without `copilot` (runs another CLI).
const GH_BUILTIN = new Set(('agent-task alias api attestation auth browse cache codespace completion config discussion '
  + 'extension gist gpg-key help issue label licenses org pr preview project release repo ruleset run search secret '
  + 'skill ssh-key status variable workflow').split(' '));
// git: its built-in porcelain and plumbing (git 2.54 --list-cmds=builtins, plus the scripted submodule and mergetool),
// without the internal daemons and helpers and without the ones that run a given program (for-each-repo, remote-ext)
const GIT_BUILTIN = new Set(('add am annotate apply archive backfill bisect blame branch bugreport bundle cat-file '
  + 'check-attr check-ignore check-mailmap check-ref-format checkout checkout-index cherry cherry-pick clean clone column '
  + 'commit commit-graph commit-tree config count-objects credential describe diagnose diff diff-files diff-index '
  + 'diff-pairs diff-tree difftool fast-export fast-import fetch fetch-pack fmt-merge-msg for-each-ref format-patch fsck '
  + 'gc get-tar-commit-id grep hash-object help history hook index-pack init interpret-trailers last-modified log '
  + 'ls-files ls-remote ls-tree mailinfo mailsplit maintenance merge merge-base merge-file merge-tree mergetool mktag '
  + 'mktree multi-pack-index mv name-rev notes pack-objects pack-refs patch-id prune prune-packed pull push range-diff '
  + 'read-tree rebase reflog refs remote repack replace replay repo rerere reset restore rev-list rev-parse revert rm '
  + 'shortlog show show-branch show-index show-ref sparse-checkout stage stash status stripspace submodule switch '
  + 'symbolic-ref tag unpack-file unpack-objects update-index update-ref var verify-commit verify-pack verify-tag version '
  + 'whatchanged worktree write-tree').split(' '));
// git takes a later `--help` as a value or hands it on (measured on git 2.54: `git config k v --help` writes k, `git
// mergetool f --help` and `git bisect run x --help` run the program), so for git it counts only right behind the subcommand.
const EXPANDS = /[$*?{}[\]]/;   // the shell rewrites the word before git or gh reads it: what stands here is not what runs
const HELP_READERS = new Set(['head', 'tail', 'grep', 'cat']);   // not less: its -o writes
// The whole line in the part of the syntax bash, zsh and PowerShell read alike: plain words, one-piece quoted strings
// with no escape before a quote, `;` `|` `||` `&&`, and output dropped or merged. Anything else (another redirect, $,
// `, #, &, a line end, --%, a glued or curly quote, non-ASCII) is no help line and meets the rules. Four reviews of
// #1073 each found a new form one shell splits another way than segments(); so the forms are listed, not the traps.
// Windows PowerShell 5.1 hands a `"` inside '...' to the program unescaped and drops an empty string, so `'a"' --help`
// arrives as one argument and `-R '' --help` as a repo named --help: neither is a listed form.
// One blank and one `|` per step, never a run: a repeat inside the outer one tries every split of a run of blanks, and
// this reads every shell command (40 blanks before a `#` never ended).
const HELP_LINE = new RegExp('^(?:(?:' + [
  String.raw`[\w./:+=~-]+`,
  String.raw`"(?:[^"\\$` + '`' + String.raw`]|\\(?!["'\\]))+"`,
  String.raw`'(?:[^'"\\]|\\(?!["'\\]))+'`,
  String.raw`[12]?>(?:&[12]|[ \t]?/dev/null)`,
].join('|') + String.raw`)(?=[ \t;|&]|$)|[ \t]|;|\||&&)+$`);
function helpOnly(cmd) {
  try {
    const ss = require('./shell-segments.cjs');
    const line = cmd.replace(/^[ \t\n]+|(?<![ \t\n])[ \t\n]+$/g, '');
    if (/[^\t\x20-\x7e]/.test(line) || !HELP_LINE.test(line)) return false;
    const seps = [];
    const segs = ss.segments(cmd, seps);
    let help = false;
    const ok = segs.every((s, n) => {
      if (!s.trim()) return true;
      const ws = ss.words(s).map((x) => x.w);
      if (/^[A-Za-z_]\w*=/.test(ws[0] || '')) return false;   // a leading assignment can name a pager or a viewer
      const prog = (ws[0] || '').includes('/') ? '' : (ws[0] || '');   // a path (scripts/git) runs that file: never a help call
      if (HELP_READERS.has(prog)) return n > 0 && seps[n - 1] === '|';   // reads the help text, not a file of its own
      if (prog !== 'gh' && prog !== 'git') return false;
      if (ws.some((x) => x.startsWith('--help='))) return false;   // gh takes the last one: `--help --help=false` acts
      // `--help` after subcommand words only (and git's leading -C, gh's -R/--repo, with their value): `git commit -m
      // --help` is a commit; any other option before it (-c, --config-env, --exec-path, --git-dir) is refused
      let j = 1;
      const sub = [];
      while (j < ws.length && ws[j] !== '--help') {
        if (EXPANDS.test(ws[j])) return false;
        if (prog === 'git' ? ws[j] === '-C' && !sub.length : /^(?:-R|--repo)$/.test(ws[j])) { if (EXPANDS.test(ws[j + 1] || '') || /[<>]/.test(ws[j + 1] || '')) return false; j += 2; }   // a redirect is no value: the shell takes it out
        else if (ws[j].startsWith('-') || ws[j].includes('\\')) return false;
        else sub.push(ws[j++]);
      }
      if (ws[j] !== '--help') return false;
      if (prog === 'gh' && sub.length && !GH_BUILTIN.has(sub[0])) return false;   // an extension: its own program
      if (prog === 'gh' && /^ext(?:ension)? exec\b/.test(sub.join(' '))) return false;   // runs the extension
      if (prog === 'git' && (sub.length > 1 || (sub.length && !GIT_BUILTIN.has(sub[0])))) return false;   // an alias, git-<x>, or a late --help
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
  let hin = null;
  try { hin = JSON.parse(input); } catch (_) { /* unparsable input: nothing to check */ }  // CHECK-OK: only the parse is caught, the harness sends JSON; a crash in the gate is not
  if (!hin) hookExit(0);
  // a crash below is not caught: it leaves with exit 1, and pretool-dispatcher.cjs holds the call and names it
  {
    hinTool = hin.tool_name || '';
    transcript = hin.transcript_path || '';
    hinCwd = hin.cwd || '';
    const ti = hin.tool_input || {};
    // a lone CR ends a command in PowerShell: every rule and reader below sees one kind of line end (in bash it is a word
    // character, there this only splits more) (review of #1073)
    cmd = (ti.command || '').replace(/\r\n?/g, '\n');
    // Monitor always runs detached; Bash only with run_in_background.
    monitor = hin.tool_name === 'Monitor';
    background = monitor || ti.run_in_background === true;
    filePath = (ti.file_path || ti.notebook_path || '').replace(/\\/g, '/');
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
  // A run of one blank character is cut to eight: `\s*` after a separator is tried from every place in the run.
  const stripped = literalPipes((cmd && withoutPublished(cmd, false)) || stripMessages(stripHeredocs(cmd)))
    .replace(/([ \t\n])\1{8,}/g, (m, c) => c.repeat(8));
  let held = false;
  const onlyHelp = !!cmd && helpOnly(cmd);
  for (const r of rules) {
    if (onlyHelp && r.target !== 'path') continue;
    const hit = r.test ? r.test(stripped, filePath)
      : r.target === 'path' ? (filePath && r.re.test(filePath))
      : r.target === 'raw' ? (cmd && r.re.test(cmd)) : (cmd && r.re.test(stripped));
    // it only releases: a command the pattern passes as written is never held for its blanked text
    if (hit && r.unless && hinTool === 'Bash' && plainlyQuoted(cmd) && !(r.test || ((t) => r.re.test(t)))(quotedData(stripped, r.unless))) continue;   // bash-only: the quote reader knows bash; a PowerShell text is never released
    if (!hit || (r.foregroundOnly && background) || (r.monitorOnly && !monitor)
        || (r.backgroundOnly && (!background || monitor))) continue;
    if (r.prRepos) {
      let targets = [];
      try { targets = require('./pr-repo.cjs').prTargets(cmd, hinCwd || project, hinTool === 'PowerShell'); } catch (_) {}
      if (!targets.some((t) => r.prRepos.includes(t))) continue;
    }
    if (r.needlessWhen && require('./text-in-command.cjs').needless(r.needlessWhen, cmd, hin.permission_mode, project)) continue;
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
