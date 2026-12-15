#!/usr/bin/env node
/**
 * skill-gate.cjs — PreToolUse: a tool whose skill says "load me first" is not called before
 * that skill has been loaded IN THIS SESSION.
 *
 * WHY (operator order on a proving instance, 2026-10-10): 21 sessions built TouchDesigner
 * networks through the TD MCP server and not one of them loaded a TD skill — the node
 * placement grid the operator had asked for lived in a skill nobody read. Measured cause,
 * three layers deep:
 *  1. Claude Code keeps only ~1 % of the context window for the skill LISTING. On overflow it
 *     drops descriptions, least-invoked first (code.claude.com/docs/en/skills, "Skill
 *     descriptions are cut short"). A skill never invoked loses its description first, so
 *     the model never sees its triggers, so it is never invoked: a closed loop.
 *  2. A SKILL.md whose frontmatter is not valid YAML loads with NO description at all
 *     (same page, troubleshooting). Four suite skills had a plain scalar with ": " in it.
 *  3. Nothing outside the skill enforced it. The docs say it in one line: "a rule that must
 *     hold every time — move it into a hook".
 * Matching a description is judgement and stays with the model. Which TOOL needs which
 * skill is a fact, and a fact gets a gate.
 *
 * WHO DECLARES, two sources, read on every call (new skills need no registration):
 *  (a) the skill itself, in its frontmatter under `metadata` (the one block every skill host
 *      accepts; unknown top-level keys are ignored by Claude Code and rejected elsewhere):
 *        metadata:
 *          load-before-tools: "^mcp__touchdesigner(-\\d+)?__"   # regex on the tool name
 *          load-before-paths: "\\.(py|js)$"                      # optional: regex on the file path
 *          load-before-commands: "osc-router|artnet"             # optional: regex on a Bash/Monitor command
 *  (b) the instance, for skills it does not own (core or third-party plugins):
 *        <project>/.claude/rules/skill-gate.json
 *        { "rules": [ { "skills": ["brain-core:ponytail"], "tools": "^(Edit|Write|MultiEdit)$",
 *                       "paths": "\\.(py|cjs|js|ts|sh)$" } ] }
 *      Template: templates/rules-instance/skill-gate.json (ships with no rules).
 * Skills are found where Claude Code finds them: <project>/.claude/skills, ~/.claude/skills,
 * and every plugin in ~/.claude/plugins/installed_plugins.json that is installed for this
 * project (or user scope) and enabled in a settings layer. Plugin skills are named
 * `<plugin>:<skill>`, exactly as the Skill tool takes them.
 *
 * WHAT COUNTS AS LOADED: in this session's transcript, a Skill tool call with that name
 * (qualified or bare), a `/<name>` slash command, or a Read of that SKILL.md (a subagent
 * without the Skill tool can still satisfy the gate), or a text this gate handed over in its own
 * hold to the same caller (.claude-state/skill-gate-handed.jsonl). A skill-gate.json rule names no file,
 * so there any `.../skills/<bare name>/SKILL.md` counts.
 * A call from a subagent: Claude Code (measured on 2.1.301) sends the PARENT session's
 * `transcript_path` plus `agent_id`, while the subagent writes its own transcript to
 * `<dir>/<session>/subagents/agent-<agent_id>.jsonl`. Both are read: a skill the subagent
 * loaded counts, and so does one the parent loaded (as before). Measured on a
 * collaborator's Windows instance 2026-10-15: two subagents loaded the skill and stayed
 * blocked, because only the parent transcript was read.
 *
 * Fail-open on everything that is not a declared rule (no transcript, unreadable files,
 * broken config — logged to .claude-state/skill-gate.log): a gate must never take the
 * session hostage over its own plumbing. No bypass marker: loading a skill is one call.
 * The settings matcher must cover every declared tool; the template wires `.*`.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const os = require('os');
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const HOME = process.env.SKILL_GATE_HOME || os.homedir();
const LOG = path.join(ROOT, '.claude-state', 'skill-gate.log');
// Skills whose text a hold handed over, per caller (one JSON line each): they count as loaded for that caller.
// Trust: a plain local file keyed by transcript path - a line written by hand counts as loaded. The same trust as
// the transcript this gate otherwise reads (also a local file the session can write), so no new hole (review of #1075).
const HANDED = path.join(ROOT, '.claude-state', 'skill-gate-handed.jsonl');
// ponytail: a fixed budget for the handed text (a hook's reason is shown whole only up to some size - not measured);
// a longer skill keeps the old way (Skill call), its path named.
const HAND_MAX = 10000;
const callerKey = (hook) => `${hook.transcript_path}#${hook.agent_id || ''}`;
function handed(hook) {
  const key = callerKey(hook);
  const out = [];
  let raw = '';
  try { raw = fs.readFileSync(HANDED, 'utf8'); } catch (_) { return out; }  // CHECK-OK: no record = nothing handed, the gate holds as before (fails closed)
  for (const line of raw.split('\n')) {
    try { const r = JSON.parse(line); if (r.caller === key) out.push(String(r.skill)); } catch (_) { /* torn line */ }  // CHECK-OK: a torn line counts as not handed - closed
  }
  return out;
}

function log(line) {
  try { fs.appendFileSync(LOG, `${new Date().toISOString()} ${line}\n`); } catch (_) {}
}
function readJson(p) { try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch (_) { return null; } }
function rx(s) { try { return s ? new RegExp(String(s), 'i') : null; } catch (_) { log(`BAD-REGEX ${s}`); return null; } }
function same(a, b) {
  const r = (p) => path.resolve(String(p));
  return process.platform === 'win32' ? r(a).toLowerCase() === r(b).toLowerCase() : r(a) === r(b);
}

/** The two metadata keys, read from the frontmatter without a YAML library. */
function declared(text) {
  if (!text.startsWith('---')) return null;
  const end = text.indexOf('\n---', 3);
  if (end === -1) return null;
  const out = {};
  let inMeta = false;
  for (const line of text.slice(3, end).split(/\r?\n/)) {
    if (/^\S/.test(line)) { inMeta = /^metadata:\s*$/.test(line); continue; }
    if (!inMeta) continue;
    const m = line.match(/^\s+(load-before-tools|load-before-paths|load-before-commands):\s*(.+?)\s*$/);
    if (!m) continue;
    let v = m[2];
    if (/^".*"$/.test(v)) { try { v = JSON.parse(v); } catch (_) { v = v.slice(1, -1); } }
    else if (/^'.*'$/.test(v)) v = v.slice(1, -1).replace(/''/g, "'");
    out[m[1]] = v;
  }
  return out['load-before-tools'] || out['load-before-commands'] ? out : null;
}

// A Bash or Monitor command can reach the same systems an MCP tool does (osc probes, nc, an Art-Net sender): the skill
// that governs those systems names the commands too (coherence register 2026-11-02 P1-15, measured: the multi-device
// skill held MCP calls only, the Bash probes of the same measurement never loaded it).
function matches(r, tool, target, command) {
  if (r.tools && r.tools.test(tool) && (!r.paths || (target && r.paths.test(target)))) return true;
  return !!(r.commands && command && (isShell(tool) || tool === 'Monitor') && r.commands.test(command));
}

function enabledPlugins() {
  // Lowest layer first, so a higher layer's false wins.
  const layers = [path.join(HOME, '.claude', 'settings.json'),
    path.join(ROOT, '.claude', 'settings.json'), path.join(ROOT, '.claude', 'settings.local.json')];
  const on = {};
  for (const p of layers) Object.assign(on, (readJson(p) || {}).enabledPlugins || {});
  return on;
}

/** [{ name, file }] for every skill Claude Code would load in this project. */
function skillFiles() {
  const out = [];
  const scan = (dir, prefix) => {
    let entries = [];
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (_) { return; }
    for (const e of entries) {
      const file = path.join(dir, e.name, 'SKILL.md');
      if (fs.existsSync(file)) out.push({ name: prefix + e.name, file });
    }
  };
  scan(path.join(ROOT, '.claude', 'skills'), '');
  scan(path.join(HOME, '.claude', 'skills'), '');
  const on = enabledPlugins();
  const installed = (readJson(path.join(HOME, '.claude', 'plugins', 'installed_plugins.json')) || {}).plugins || {};
  for (const [id, entries] of Object.entries(installed)) {
    if (on[id] !== true) continue;
    const hit = (entries || []).find((e) => e && e.installPath &&
      (e.scope === 'user' || (e.projectPath && same(e.projectPath, ROOT))));
    if (hit) scan(path.join(hit.installPath, 'skills'), id.split('@')[0] + ':');
  }
  return out;
}

/** [{ skills: [name], file?, tools: RegExp, paths: RegExp|null, source }] */
function rules() {
  const out = [];
  for (const s of skillFiles()) {
    let d;
    try { d = declared(fs.readFileSync(s.file, 'utf8')); } catch (_) { continue; }
    if (!d) continue;
    const tools = rx(d['load-before-tools']);
    const commands = rx(d['load-before-commands']);
    if (tools || commands) out.push({ skills: [s.name], files: [s.file], tools, paths: rx(d['load-before-paths']), commands, source: 'frontmatter' });
  }
  const cfgPath = path.join(ROOT, '.claude', 'rules', 'skill-gate.json');
  if (fs.existsSync(cfgPath)) {
    const cfg = readJson(cfgPath);
    if (!cfg) log(`BAD-CONFIG ${cfgPath}`);
    for (const r of (cfg && Array.isArray(cfg.rules) ? cfg.rules : [])) {
      const tools = rx(r && r.tools);
      const commands = rx(r && r.commands);
      if ((tools || commands) && Array.isArray(r.skills) && r.skills.length) {
        out.push({ skills: r.skills.map(String), files: [], tools, paths: rx(r.paths), commands, source: 'skill-gate.json' });
      }
    }
  }
  return out;
}

function targetPath(input) {
  const i = input || {};
  return String(i.file_path || i.notebook_path || i.path || '');
}

/** The session transcript, plus the subagent's own when the call comes from one and it exists. */
function transcripts(hook) {
  const tp = String(hook.transcript_path);
  const out = [tp];
  const id = String(hook.agent_id || '');
  if (!/^[\w-]+$/.test(id)) return out;
  const sub = path.join(path.dirname(tp), path.basename(tp, '.jsonl'), 'subagents', `agent-${id}.jsonl`);
  if (fs.existsSync(sub)) out.push(sub); else log(`NO-AGENT-TRANSCRIPT agent=${id}`);
  return out;
}

/** Names and SKILL.md paths these transcripts have loaded. */
function loaded(paths) {
  const names = new Set();
  const files = [];
  const text = paths.map((p) => fs.readFileSync(p, 'utf8')).join('\n');
  for (const line of text.split('\n')) {
    if (!line.includes('"Skill"') && !line.includes('SKILL.md') && !line.includes('<command-name>')) continue;
    for (const m of line.matchAll(/<command-name>\/?([^<\s]+)<\/command-name>/g)) names.add(m[1]);
    let d;
    try { d = JSON.parse(line); } catch (_) { continue; }
    const content = d.message && Array.isArray(d.message.content) ? d.message.content : [];
    for (const b of content) {
      if (b.type !== 'tool_use' || !b.input) continue;
      if (b.name === 'Skill' && b.input.skill) names.add(String(b.input.skill).replace(/^\//, ''));
      if (b.name === 'Read' && b.input.file_path) files.push(String(b.input.file_path));
    }
  }
  return { names, files };
}

function satisfied(skill, file, ev) {
  // Bare and qualified forms both count: `/td-mcp-core` and `touchdesigner:td-mcp-core` load the same skill.
  const bare = (n) => n.split(':').pop();
  for (const n of ev.names) if (n === skill || bare(n) === bare(skill)) return true;
  if (file) return ev.files.some((f) => same(f, file));
  // A skill-gate.json rule names no file: a Read of <any>/skills/<bare name>/SKILL.md counts,
  // as the block message offers.
  const tail = `/skills/${bare(skill)}/skill.md`.toLowerCase();
  return ev.files.some((f) => f.replace(/\\/g, '/').toLowerCase().endsWith(tail));
}

let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { input += c; });
process.stdin.on('end', () => {
  let hook;
  try { hook = JSON.parse(input); } catch (_) { hookExit(0); }
  const tool = String(hook.tool_name || '');
  if (tool === 'Skill' || tool === 'Read') hookExit(0);
  const target = targetPath(hook.tool_input);

  let hits;
  try {
    const command = String((hook.tool_input || {}).command || '');
    hits = rules().filter((r) => matches(r, tool, target, command));
  } catch (e) { log(`ERR rules ${e.message}`); hookExit(0); }
  if (!hits.length) hookExit(0);
  if (!hook.transcript_path || !fs.existsSync(hook.transcript_path)) {
    log(`NO-TRANSCRIPT tool=${tool}`); hookExit(0);
  }

  let ev;
  try { ev = loaded(transcripts(hook)); } catch (e) { log(`ERR transcript ${e.message}`); hookExit(0); }
  for (const s of handed(hook)) ev.names.add(s);
  const missing = [];
  for (const r of hits) {
    r.skills.forEach((s, i) => {
      if (!satisfied(s, r.files[i], ev) && !missing.some((m) => m.skill === s)) {
        missing.push({ skill: s, source: r.source });
      }
    });
  }
  if (!missing.length) hookExit(0);

  // The hold hands the skill's text over itself (audit of the holds 2026-12-14: 133 holds in 14 days, each costing a
  // Skill call and a repeat, no judgment in any): the text stands in the refusal, is recorded as handed for this caller,
  // and the repeated call passes. Only a SKILL.md found on disk and short enough to hand whole counts; else the old way.
  const all = skillFiles();
  const handedNow = [];
  let used = 0;
  const texts = missing.map((m) => {
    const bare = m.skill.split(':').pop();
    const s = all.find((x) => x.name === m.skill) || all.find((x) => x.name.split(':').pop() === bare);
    let text = '';
    try { text = s ? fs.readFileSync(s.file, 'utf8') : ''; } catch (_) { text = ''; }
    if (!text || text.length > HAND_MAX - used) return `  - ${m.skill}   (declared in ${m.source})${s ? ` - Read ${s.file}` : ''}`;
    used += text.length;
    handedNow.push(m.skill);
    return `  - ${m.skill}   (declared in ${m.source}) - its text, handed over here:\n\n${text}\n`;
  });
  if (handedNow.length) {
    try {
      fs.mkdirSync(path.dirname(HANDED), { recursive: true });
      fs.appendFileSync(HANDED, handedNow.map((s) => JSON.stringify({ at: new Date().toISOString(), caller: callerKey(hook), skill: s })).join('\n') + '\n');
    } catch (e) { log(`ERR handed ${e.message}`); }
  }
  log(`BLOCKED tool=${tool}${target ? ' path=' + target : ''} missing=${missing.map((m) => m.skill).join(',')} handed=${handedNow.join(',')}`);
  console.log(JSON.stringify({
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        `SKILL-GATE: "${tool}" needs these skills loaded in this session first:\n` + texts.join('\n') +
        (handedNow.length === missing.length
          ? '\nThe text above counts as loaded: follow it and repeat the call - no Skill call needed.'
          : '\n\nLoad each skill whose text is not above with the Skill tool (or Read its SKILL.md if this agent has no ' +
            'Skill tool), follow it, then repeat the call. No bypass marker: loading a skill is one call.'),
    },
  }));
  hookExit(0);
});
