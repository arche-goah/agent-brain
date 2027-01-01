#!/usr/bin/env node
/**
 * PreToolUse hook: while the operator's autonomous order runs, no call may stop on the operator —
 * neither a question through the question tool nor a call that a permission `ask` rule turns into a
 * dialog. Both are refused here, before the harness can show anything, with the instruction to file
 * the step in the question ledger (.claude-state/open-questions.json, question-shape.cjs LEDGER_HOW) and go on.
 *
 * WHY (measured 2026-10-26 on the Windows instance, in an autonomous run the operator had ordered in
 * words): an edit of `.claude/settings.json` (ask rule of the core template) raised a dialog, and the
 * operator answered (translated) "got an interactive question again ... it should have been collected".
 * The rule existed as prose only (an instance rule of 2026-10-18 and skill collab-watch: "an action
 * that may raise a prompt is not issued"); the operator then asked whether that was a loose promise or
 * anchored, and ordered (translated): "mechanical and reliable - no feedback entry somewhere and hoping
 * it holds". The question-tool half was an instance alpha (autonomous-question-gate, 2026-10-19) that
 * no other brain had.
 *
 * Mode: `autonomous-mode.cjs` (a latch: an on-word sets it; an off-word clears it; asking what is open opens a
 * window for that prompt's own turn - this hook is silent in it - where all questions and dialogs come and only the
 * closing mode-confirm answer moves the latch (2026-11-25; before, the first answered question cleared it);
 * instance words in `.claude/rules/autonomous-patterns.json`). Outside that mode this hook is silent.
 * Ask rules: `permissions.ask` of the project's `.claude/settings.json`, `.claude/settings.local.json`
 * and the user's settings, matched the way the harness reads them: `Tool` alone matches the tool;
 * `Bash(…)` / `PowerShell(…)` a glob over the whole command (`*` any text, a trailing `:*` = ` *`);
 * `Edit(…)` / `Write(…)` / `Read(…)` a path glob (`**` any depth, `*` one segment) against the path
 * relative to the project, or absolute. The cheap rule match runs first; the transcript is read only
 * when a rule or the question tool is hit.
 * Output: {"hookSpecificOutput": {"permissionDecision": "deny", ...}}. Fails open on unreadable input.
 */
'use strict';
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const path = require('path');
const os = require('os');
const { autonomousMode, promptModes, askWindow, asksMode, words, isConfirm } = require('./autonomous-mode.cjs');

/** A question call that asks ONLY the mode question ("Continue autonomously?") ends the run's question round; it is
 *  no stop (2026-11-06, Windows instance: once every operator item was answered and done, the "what is open for me"
 *  latch read zero open items and counted the run as autonomous again, so the closing mode question that the
 *  question-gate demands alone and last was refused). Any other question next to it keeps the call held. */
function onlyModeQuestion(toolInput, root) {
  const qs = (toolInput && toolInput.questions) || [];
  if (!qs.length) return false;
  const on = words(root).on;
  // the mode-confirm question (header `mode-confirm`, autonomous-mode.cjs) passes in an autonomous run like the mode question
  return qs.every((q) => isConfirm(q) || asksMode(on, String((q && q.question) || '')));
}

/** The mode question beside other questions in one call. Its answer closes the window, and the dialogs the other answers set
 *  off come after it (2026-12-22, macOS instance: three decisions and "continue autonomously?" in one call, the edit the
 *  agent had announced was then held; the operator: every interactive thing has to be through before the final mode question). */
function bundledModeQuestion(toolInput, root) {
  const qs = (toolInput && toolInput.questions) || [];
  const on = words(root).on;
  const n = qs.filter((q) => isConfirm(q) || asksMode(on, String((q && q.question) || ''))).length;
  return n > 0 && n < qs.length;
}

const EDIT_TOOLS = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit']);
// Hook and permission data: the auto-mode classifier holds an edit of these for the operator even
// where no ask rule names it (macOS instance, 2026-10-26: two edits of stop-checks.json waited 2728 s
// and 4233 s on the operator under an `Edit(.claude/rules/**)` allow rule; local-machinery.json and a
// new file under scripts/hooks/ in the same turn went through).
const CLASSIFIER_HELD = ['Edit(.claude/settings.json)', 'Edit(.claude/settings.local.json)', 'Edit(.mcp.json)',
  'Edit(.claude/rules/stop-checks.json)', 'Edit(.claude/rules/mechanism-rules.json)', 'Edit(**/hooks/hooks.json)'];

// The words this gate decides by. A run must not change them: measured 2026-10-28 on the macOS
// instance, after this gate refused a question the AI widened the instance's ask patterns until
// the refused question passed (taken back the same turn) - a refusal undone through the gate's own
// data. Ordered by the operator the same day: inside the run these files are locked; they change
// in the conversation with the operator. gate-modes.json is the same class: it switches a gate of the dispatcher to
// record, so a run that a gate holds could let its own next call pass (review of #1156). session-kinds.json names what a
// session starts without (review of #1209).
const OWN_WORDS = ['Edit(.claude/rules/autonomous-patterns.json)', 'Edit(.claude/rules/open-items.json)', 'Edit(.claude/rules/gate-modes.json)',
  'Edit(.claude/rules/session-kinds.json)'];

// The way out stays open (measured 2026-11-01 on the macOS instance): the operator wrote "continue
// interactively" (translated) twice, no off-pattern matched that word order, the run stayed autonomous,
// and the lock refused the edit that would have taught the list those words - the operator could not
// leave the mode in their own words. An edit passes the lock only when it ADDS off-patterns
// (autonomous-patterns.json) or ask-patterns (open-items.json), each new pattern matches the operator's
// LATEST prompt and none of the prompts that switched the run on, and nothing else changes but
// `_`-prefixed notes and cases. The 2026-10-28 incident (patterns widened until a refused question
// passed) matched no operator prompt and stays held.
const WAY_OUT_KEY = { 'autonomous-patterns.json': 'off_patterns', 'open-items.json': 'ask_patterns' };

function applyEdit(before, tool, input) {
  if (tool === 'Write') return typeof input.content === 'string' ? input.content : null;
  const edits = tool === 'MultiEdit' ? input.edits : [input];
  let s = before;
  for (const e of Array.isArray(edits) ? edits : []) {
    if (!e || typeof e.old_string !== 'string' || typeof e.new_string !== 'string' || !s.includes(e.old_string)) return null;
    s = e.replace_all ? s.split(e.old_string).join(e.new_string) : s.replace(e.old_string, () => e.new_string);
  }
  return s;
}

function stripNotes(o) {
  const out = {};
  for (const k of Object.keys(o || {})) if (!k.startsWith('_')) out[k] = o[k];
  return out;
}

/** true when this edit of the run's own words only teaches them what the operator said in this session. */
function wayOut(tool, input, root, transcriptPath) {
  const file = norm(input.file_path || '');
  const key = WAY_OUT_KEY[path.basename(file)];
  if (!key) return false;
  const abs = path.isAbsolute(file) || /^[A-Za-z]:\//.test(file) ? file : path.join(root, file);
  let raw; let before; let after;
  try { raw = fs.readFileSync(abs, 'utf8'); before = JSON.parse(raw); } catch (e) { return false; }
  try { after = JSON.parse(applyEdit(raw, tool, input)); } catch (e) { return false; }
  const old = Array.isArray(before[key]) ? before[key] : [];
  const neu = Array.isArray(after[key]) ? after[key] : [];
  if (!old.every((p) => neu.includes(p))) return false;
  const added = neu.filter((p) => !old.includes(p));
  if (!added.length) return false;
  const a = stripNotes(after); const b = stripNotes(before);
  delete a[key]; delete b[key];
  if (JSON.stringify(a) !== JSON.stringify(b)) return false;
  // The operator's LATEST prompt is what the list is taught; a pattern that also matches a prompt which
  // switched the run on would end the operator's own order (too broad - "\bthe\b"), so it stays held.
  const said = promptModes(transcriptPath, root).filter((m) => !m.answer);
  if (!said.length) return false;
  const last = said[said.length - 1].text;
  const orders = said.filter((m, i) => m.autonomous && !(i > 0 && said[i - 1].autonomous)).map((m) => m.text);
  return added.every((p) => {
    let rx; try { rx = new RegExp(p, 'iu'); } catch (e) { return false; }
    return rx.test(last) && !orders.some((t) => rx.test(t));
  });
}

function readJson(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch (e) { return null; }
}

function askRules(root) {
  const cfg = process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude');
  const files = [path.join(root, '.claude', 'settings.json'), path.join(root, '.claude', 'settings.local.json'),
    path.join(cfg, 'settings.json')];
  const out = [];
  for (const f of files) {
    const s = readJson(f);
    for (const r of ((s && s.permissions && s.permissions.ask) || [])) if (typeof r === 'string') out.push(r);
  }
  return out;
}

function globToRegex(glob, pathMode) {
  let g = glob;
  if (!pathMode && g.endsWith(':*')) g = `${g.slice(0, -2)} *`;
  let rx = '';
  for (let i = 0; i < g.length; i++) {
    const c = g[i];
    if (c === '*') {
      if (pathMode && g[i + 1] === '*') { rx += '.*'; i++; if (g[i + 1] === '/') i++; } else rx += pathMode ? '[^/]*' : '[\\s\\S]*';
    } else rx += c.replace(/[.+?^${}()|[\]\\]/g, '\\$&');
  }
  return new RegExp(`^${rx}$`, pathMode ? 'i' : '');
}

function norm(p) { return String(p || '').replace(/\\/g, '/'); }

/**
 * The parts of a compound shell command, the whole first. The harness applies an ask rule to each
 * sub-command; this gate tested the whole string only. Measured 2026-11-16 on an instance: a sub-agent ran
 * `D=…; rm -rf $D; … cd $D && git … ; git -C xa push -q -u origin HEAD:main; …`; the rule
 * `Bash(git -C * push *:main)` matched no whole string (the line starts with `D=`), so the gate let it pass
 * and the harness put the dialog in front of the operator mid-run. Split on `;`, `&&`, `||`, `|`, `&` and
 * newlines, with a leading `(` or `{` dropped; quoting is not parsed - a separator inside quotes only yields
 * an extra fragment to test, never a missed one.
 */
function subCommands(cmd) {
  const whole = String(cmd || '').trim();
  const parts = whole.split(/\s*(?:&&|\|\||;|\||&|\r?\n)\s*/)
    .map((p) => p.replace(/^[({]\s*/, '').replace(/\s*[)}]$/, '').trim())
    .filter(Boolean);
  return [whole, ...parts];
}

/** The first ask rule this call hits, or null. */
function hitRule(rules, tool, input, root) {
  for (const r of rules) {
    const m = /^([A-Za-z_][\w-]*)(?:\((.*)\))?$/s.exec(r.trim());
    if (!m) continue;
    const [, name, arg] = m;
    const edit = EDIT_TOOLS.has(tool) && name === 'Edit';
    if (name !== tool && !edit) continue;
    if (arg === undefined || arg === '*' || arg === '') return r;
    if (tool === 'Bash' || tool === 'PowerShell') {
      const rx = globToRegex(arg, false);
      if (subCommands(input.command).some((c) => rx.test(c))) return r;
    } else if (EDIT_TOOLS.has(tool) || tool === 'Read') {
      const file = norm(input.file_path || input.notebook_path);
      const rel = path.isAbsolute(file) || /^[A-Za-z]:\//.test(file) ? norm(path.relative(root, file)) : file;
      const pat = norm(arg).replace(/^\.\//, '');
      if (globToRegex(pat, true).test(rel) || globToRegex(pat, true).test(file)) return r;
    }
  }
  return null;
}

// No dialog in an autonomous run - an operator message in the turn does not mean the operator is there
// (the operator, 2026-11-03, translated: "I am not automatically always there. Today I get this on my phone
// [...] Asking interactively is not auto mode - then we could abolish the modes right away. Some time I write
// something and 20 min later you think 'the operator is there anyway'. That need not be true."). This replaces the
// exception of 2026-11-02 (a held call went to the harness dialog when the operator had spoken in the turn).
// Measured the same day on the macOS instance: two dialogs in one autonomous run, both through that exception
// - a settings edit 13 minutes after the operator's last answer, and a feedback.md edit after a mid-turn
// remark sent from a phone. An ask-rule call or a held edit is collected until the mode ends (the operator
// asks what is open, or says an off-word); then the harness asks as usual.

// A run in permission mode `default` still stops at the harness's own dialog for every call no
// allow rule covers - that dialog comes before any hook can collect it (Windows instance, read in the
// code 2026-11-02, confirmed by the macOS instance the same day; the operator: "auto mode collects
// everything, interactive asks directly"). Rebuilding the allow list here would be the error-prone
// half (globs, MCP names, three settings layers); instead the gate says it ONCE per session, on the
// first call of the run: switch to auto, or dialogs will come. Marker: .claude-state/, per session.
// WHERE a collected question goes: one text for every gate that refuses the question tool (question-shape.cjs).
const { LEDGER_HOW } = require('./question-shape.cjs');

function defaultModeNotice(input, root) {
  if (input.permission_mode !== 'default') return null;
  if (!autonomousMode(input.transcript_path || '', root)) return null;
  const sid = String(input.session_id || 'no-session').replace(/[^\w-]/g, '');
  const mark = path.join(root, '.claude-state', `autonomous-default-mode-${sid}`);
  if (fs.existsSync(mark)) return null;
  try { fs.mkdirSync(path.dirname(mark), { recursive: true }); fs.writeFileSync(mark, new Date().toISOString() + '\n'); }
  catch (e) { /* unwritable: say it every call rather than never */ }
  return 'AUTONOMOUS-GATE: the run is autonomous, but this session runs in permission mode `default` - every call that ' +
    'no allow rule covers opens a harness dialog that stops the run until someone clicks it, before any hook can collect it. ' +
    'Not issued, once per session: tell the operator NOW, as a hand step, to switch the session to auto mode (Shift+Tab) ' +
    `or to stay at the machine. ${LEDGER_HOW} Then repeat this call - it passes.`;
}

/** true once for a "dialog now" grant whose rule is this call's; the pass is recorded so the next call is held again. */
function dialogNowPass(transcriptPath, root, rule) {
  let g = null;
  // CHECK-OK: fail-closed - false means no grant, so the caller holds the call
  try { g = require('./autonomous-mode.cjs').dialogGrant(transcriptPath, root); } catch (e) { return false; }
  if (!g || g.rule !== rule) return false;
  const mark = path.join(root, '.claude-state', `autonomous-dialog-now-${String(g.id).replace(/[^\w-]/g, '')}`);
  try { fs.mkdirSync(path.dirname(mark), { recursive: true }); fs.writeFileSync(mark, `${rule}\n`, { flag: 'wx' }); return true; }
  // CHECK-OK: fail-closed - an unwritable or already used marker passes nothing, the call stays held
  catch (e) { return false; }
}

// HELD DIALOGS (operator 2026-12-05, translated: "not a few questions and then you ask the closing question again, and after
// that you still wanted to do something. All interactive things must come in one block, then the closing question"). Every
// dialog call this gate holds is recorded by its rule, per session; a call under the same rule that passes, inside the
// asking window or in an interactive stretch, marks it done (2026-12-22: two edits made while interactive stayed open here). While one is open, the closing mode question of that window is held: the dialogs first.
function heldFile(root) { return path.join(root, '.claude-state', 'held-dialogs.json'); }
function heldMark(root, sid, rule, done) {
  if (!rule) return;
  let st = {};
  try { st = JSON.parse(fs.readFileSync(heldFile(root), 'utf8')) || {}; } catch (e) { st = {}; }
  const s = st[sid] || (st[sid] = {});
  if (done && (!s[rule] || s[rule].done)) return;
  if (done) { if (s[rule]) s[rule].done = new Date().toISOString(); } else if (!s[rule] || s[rule].done || s[rule].named) s[rule] = { at: new Date().toISOString() };
  try { fs.mkdirSync(path.dirname(heldFile(root)), { recursive: true }); fs.writeFileSync(heldFile(root), JSON.stringify(st)); } catch (e) { /* record only */ }  // CHECK-OK: the held-dialogs record only decides whether the closing mode question waits; unwritable, it asks as before this record existed, no dialog is blocked or passed by it
}
function heldOpen(root, sid) {
  try { const s = (JSON.parse(fs.readFileSync(heldFile(root), 'utf8')) || {})[sid] || {}; return Object.keys(s).filter((k) => !s[k].done); } catch (e) { return []; }  // CHECK-OK: an unreadable record names no held dialog, so the closing mode question is asked as before; holding it needs a readable record
}

/** The open held dialogs, named ONCE before the closing mode question; asked again, they are dropped as no longer wanted: an
 *  answer can make a held call obsolete, and no form of the question passed then (review of #1195, 2026-12-22). Named counts
 *  only when this turn's transcript shows the hold: beside another gate's refusal the dispatcher drops this text, and a naming
 *  in an earlier window is not one in this (deep read of #1195). */
function heldToName(root, sid, transcriptPath) {
  const open = heldOpen(root, sid);
  if (!open.length) return [];
  try {
    const st = JSON.parse(fs.readFileSync(heldFile(root), 'utf8'));
    const shown = promptModes(transcriptPath, root).heldNamed;
    const fresh = open.filter((k) => !shown || !st[sid][k].named);
    const now = new Date().toISOString();
    for (const k of open) st[sid][k][fresh.length ? 'named' : 'done'] = now;
    fs.writeFileSync(heldFile(root), JSON.stringify(st));
    return fresh.length ? open : [];
  } catch (e) { return []; }  // CHECK-OK: a record that cannot be kept would hold the question for good; it is asked then, as without a record
}

function judge(input) {
  const tool = input.tool_name || '';
  const root = process.env.CLAUDE_PROJECT_DIR || input.cwd || process.cwd();
  // The mode question owed after an answered round in a dialog the operator opened (mode-owed.cjs, 2026-11-23): read
  // before the mode check - the work after the answers is what it holds, whatever the mode reads (since 2026-11-25 the run
  // stays autonomous through the dialog until the closing mode-confirm answer).
  const opensDialog = () => !!hitRule([...askRules(root), ...CLASSIFIER_HELD, ...OWN_WORDS], tool, input.tool_input || {}, root);
  try { const owed = require('./mode-owed.cjs').pre(input, root, opensDialog); if (owed) return owed; } catch (e) { /* fail open */ }
  // A mode word waiting for its mode-confirm answer holds the work until the question is asked (mode-confirm.cjs,
  // operator order 2026-11-25) - in both modes: the switch it would make is exactly what is not yet decided.
  try { const mc = require('./mode-confirm.cjs').pre(input, root); if (mc) return mc; } catch (e) { /* fail open */ }  // CHECK-OK: a broken mode-confirm module must not hold every tool call; same fail-open as mode-owed above
  const notice = defaultModeNotice(input, root);
  if (notice) return notice;
  const isQuestion = tool === 'AskUserQuestion';
  const sid = String(input.session_id || 'no-session').replace(/[^\w-]/g, '');
  if (isQuestion && onlyModeQuestion(input.tool_input, root)) {
    // the closing mode question waits while dialogs held earlier in this session are still open and the operator is here
    const open = heldOpen(root, sid).length && askWindow(input.transcript_path || '', root) === 'turn' ? heldToName(root, sid, input.transcript_path || '') : [];
    if (open.length) {
      return `AUTONOMOUS-GATE: the closing mode question comes after every dialog - ${open.length} held earlier in this session ` +
        `still open: ${open.slice(0, 6).join(', ')}. Make those calls now (the operator is here, they pass), then ask it. ` +
        'If the answers made one obsolete, ask the mode question again unchanged - it passes and the open ones are dropped.';
    }
    return null;
  }
  if (isQuestion && bundledModeQuestion(input.tool_input, root) && askWindow(input.transcript_path || '', root) === 'turn') {
    return 'AUTONOMOUS-GATE: the mode question stands beside other questions, and its answer closes the window for the dialogs those ' +
      'answers set off. Not issued. Ask the other questions now without it, open every dialog that is left (collected ones, and steps of ' +
      'the answers that raise one; the pending-edits file too), then at once the mode question in a call of its own; work without a dialog comes after it.';
  }
  const rule = isQuestion ? null : hitRule(askRules(root), tool, input.tool_input || {}, root);
  // The held data is the project's own live hook and permission data. A file outside the project root (a scratch worktree
  // of the core on a branch, measured 2026-12-05 on a macOS instance: `Edit(**/hooks/hooks.json)` held an edit of a PR
  // branch's hooks/hooks.json under the session scratchpad) is not what the classifier guards for the operator.
  const ti0 = input.tool_input || {};
  const target = ti0.file_path || ti0.notebook_path;
  // On Windows a target on another drive than the root gets an absolute path back from path.relative, never '../'
  // (CI 2026-12-06: root under the runner's temp folder, `/tmp/...` resolved on the workspace drive) - outside too.
  const rel = target && path.isAbsolute(String(target)) ? path.relative(root, String(target)) : '';
  const outside = !!rel && (norm(rel).startsWith('../') || path.isAbsolute(rel));
  const held = isQuestion || rule || outside ? null : hitRule(CLASSIFIER_HELD, tool, ti0, root);
  const own = isQuestion ? null : hitRule(OWN_WORDS, tool, input.tool_input || {}, root);
  if (!isQuestion && !rule && !held && !own) return null;
  if (!autonomousMode(input.transcript_path || '', root)) { if (!isQuestion) heldMark(root, sid, rule || held, true); return null; }
  // The operator's newest prompt asked what is open and its turn still runs: the operator is here for exactly this
  // turn, so the question tool and the dialogs pass - with no count of what is filed as open (until 2026-11-23 the run
  // ended on that prompt only when a derived count was above 0; replay on the macOS instance: 14 asking prompts had
  // the question tool refused, 15 a dialog edit, 3 a dialog command). The gate's own words stay locked (below), and a
  // later turn the operator did not open is outside the window (autonomous-mode.cjs).
  // The gate's own words open in the operator's OWN turn (operator 2026-12-05, translated: "within the question block the
  // interactive steps go through too, that is how we always had it - no extra question in between"): a run does not change
  // its gate's data on its own, but the operator who is here in this turn can have it done. Outside that turn they stay locked.
  const win = askWindow(input.transcript_path || '', root);
  if (own && win !== 'turn') { /* locked: handled below */ }
  else if (win === 'turn' || (win === 'deferred' && isQuestion)) { if (win === 'turn') heldMark(root, sid, rule || held, true); return null; }
  if (own && wayOut(tool, input.tool_input || {}, root, input.transcript_path || '')) return null;
  // The operator answered the mode-confirm question "autonomous, only this dialog now" after this very call was held
  // (autonomous-mode.cjs BUILTIN_DIALOG_NOW, 2026-11-29): the call under the same rule goes to the harness dialog ONCE,
  // in that turn. One pass per answer, kept in .claude-state/; an unwritable marker passes nothing (holding is the safe side).
  // The operator's newest prompt asks about one item ("what about the 0.2 GB?") and this question-tool call is about that
  // item (a shared number or long word, autonomous-mode.cjs answersOwnQuestion, 2026-11-29): it passes - the question
  // tool only, in that turn; dialogs stay held.
  if (isQuestion) {
    // CHECK-OK: fail-closed - a crash skips the pass and the hold below runs
    try { if (require('./autonomous-mode.cjs').answersOwnQuestion(input.transcript_path || '', root, input.tool_input)) return null; } catch (e) { /* hold */ }
  }
  if (!own && (rule || held) && dialogNowPass(input.transcript_path || '', root, rule || held)) return null;
  if (own) {
    return `AUTONOMOUS-GATE: \`${own}\` holds data the gates decide by, and the run is autonomous - a run does not change ` +
      'the data of the gate that holds it (a refusal undone through the gate\'s data is a refusal re-issued). Not issued. ' +
      `Write the change into a pending-edits file in the instance's maintenance docs (never under .claude-state/, which the settings template denies to Edit) and name that path in the question: ${LEDGER_HOW} It is made in the conversation.`;
  }
  heldMark(root, sid, rule || held, false);
  const what = isQuestion ? 'a question through the question tool'
    : rule ? `a call that the permission rule \`${rule}\` (ask) turns into a dialog`
      : `an edit of hook or permission data (\`${held}\`) that the auto-mode classifier holds for the operator`;
  // The measured reason the run is still autonomous (2026-11-23: a generic refusal after "questions now" left the agent
  // guessing at the word list; the real cause was an open-for-operator count of 0).
  let why = '';
  try { why = require('./autonomous-mode.cjs').modeReason(input.transcript_path || '', root); } catch (e) { why = ''; }
  return `AUTONOMOUS-GATE: the operator ordered this run autonomous, and this is ${what} - it would stop the run on the operator. ` +
    (why ? `Still autonomous because ${why}. ` : '') +
    `Not issued. ${LEDGER_HOW} An edit goes into a pending-edits file in the instance's maintenance docs (never under .claude-state/, denied to Edit), its path named in the question. Go on with ` +
    'everything safely doable. The mode ends when the operator asks what is open or says an off-word.';
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let reason = null;
    try { reason = judge(JSON.parse(raw)); } catch (e) { reason = null; }
    if (reason) {
      process.stdout.write(JSON.stringify({ hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
    }
    hookExit(0);
  });
}

module.exports = { judge, hitRule, globToRegex };
