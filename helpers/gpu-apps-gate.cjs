#!/usr/bin/env node
'use strict';
/**
 * gpu-apps-gate.cjs - PreToolUse (mcp__.*): one GPU-heavy program per session; a call to a second one waits for the
 * operator's own yes to exactly that switch.
 *
 * WHY (operator order 2026-11-14 on the Windows instance, translated): "please do not work in both programs at the
 * same time, those are heavy GPU-bound tasks that send the PC away. Make it a rule and always ask whether I want you
 * to work in several GPU-heavy programs. But ALWAYS ASK." A session had a node tool's path tracer and a 3D program
 * cooking in one turn. The same day, a second time: a yes for one switch had stayed valid and let the next round
 * through unasked - so one yes covers ONE switch. Ran as instance machinery since 2026-11-14; ported because any brain
 * driving several GPU programs on one workstation has the same risk.
 *
 * How: the first call to a listed program makes it the session's active program. A call to another listed program is
 * denied until the operator said yes to exactly that switch - asked through the question tool; an order that merely
 * needs the second program is NOT the yes. The words are recorded with
 *     node core/helpers/gpu-apps-gate.cjs allow <program> "<the operator's words>"
 * and the next call checks them against what the operator said in THIS session's transcript (typed or answered through
 * the question tool) - words that stand nowhere there open nothing (a paraphrase is not a quotation). One yes covers
 * one switch: the program becomes the active one, the way back asks again. `allow-session <program> "<words>"` frees
 * the active program and <program> for the rest of the session (only when the operator said so in words).
 * State per session: .claude-state/gpu-apps.json (a new session starts empty).
 *
 * Data: the brain's .claude/rules/gpu-apps.json {"programs": {"<name>": "<regex on the tool name>"}} - which programs
 * are GPU-heavy is the instance's call (template: templates/rules-instance/gpu-apps.json). No file or no programs =
 * inert. Not covered: a program started from the shell, an MCP server for another machine unless listed.
 * Fails open on unreadable input or data. Fixture: scripts/test-gpu-apps-gate.sh.
 */
const fs = require('fs');
const path = require('path');

const root = () => process.env.CLAUDE_PROJECT_DIR || process.cwd();
const stateFile = () => path.join(root(), '.claude-state', 'gpu-apps.json');

function readJson(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8').replace(/^\uFEFF/, '')); } catch (_) { return null; }  // CHECK-OK: null = no data (inert gate) or no state (a fresh session); the header documents fail-open
}

/** [name, RegExp] pairs from the instance's data; a broken pattern is skipped, never thrown. */
function programs(data) {
  const out = [];
  for (const [name, rx] of Object.entries((data && data.programs) || {})) {
    try { out.push([name, new RegExp(String(rx))]); } catch (_) { /* skip */ }  // CHECK-OK: a broken instance pattern lists no program; the valid ones still judge
  }
  return out;
}

const family = (progs, tool) => (progs.find(([, rx]) => rx.test(tool || '')) || [])[0] || null;
const squash = (s) => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();

/**
 * Pure decision. said(words) -> true | false | null (null = transcript unreadable: the recorded form stands).
 * Returns {ok, state, reason}.
 */
function decide(state, session, tool, progs, said) {
  const fam = family(progs, tool);
  if (!fam) return { ok: true, state };
  if (!state || state.session !== session) state = { session, active: fam, allowed: {} };
  state.allowed = state.allowed || {};
  if (state.active === fam) return { ok: true, state };
  const pair = state.session_pair || [];
  const spoken = (w) => { const r = said ? said(w) : null; return r === null || r === true; };
  if (pair.includes(fam) && pair.includes(state.active) && spoken(state.session_words)) {
    state.active = fam; return { ok: true, state };
  }
  const words = state.allowed[fam];
  if (words && spoken(words)) { delete state.allowed[fam]; state.active = fam; return { ok: true, state }; }
  const unsaid = words ? ` The recorded words ("${String(words).slice(0, 80)}") stand nowhere in what the operator said in this session - a paraphrase opens nothing.` : '';
  return {
    ok: false, state,
    reason: `GPU-APPS-GATE: this session works in "${state.active}"; the call goes to "${fam}", a second GPU-heavy program.${unsaid} ` +
      'Running both can take the machine down; the operator decides each switch. Ask through the question tool; after ' +
      `their yes: node core/helpers/gpu-apps-gate.cjs allow ${fam} "<their words>" (one switch), or allow-session ${fam} ` +
      '"<their words>" when they freed both for the session. An order that needs the program is not the yes.',
  };
}

/** What the operator said in this transcript, as a predicate; null when it cannot be read. */
function saidIn(transcript) {
  if (!transcript || !fs.existsSync(transcript)) return null;
  let hay = null;
  return (w) => {
    if (hay === null) {
      try { hay = require('./autonomous-idle-gate.cjs').operatorMessages(transcript).map((m) => m.s).join('\n'); } catch (_) { hay = ''; }
    }
    const needle = squash(w);
    return needle.length >= 3 && squash(hay).includes(needle);
  };
}

const save = (s) => { fs.mkdirSync(path.dirname(stateFile()), { recursive: true }); fs.writeFileSync(stateFile(), JSON.stringify(s, null, 1) + '\n'); };

function cli(cmd, fam, words) {
  const s = readJson(stateFile());
  const text = words.join(' ').trim();
  if (!s || !fam || text.length < 3) {
    process.stderr.write(`usage: node gpu-apps-gate.cjs ${cmd} <program> "<the operator's words>" (after the session's first call)\n`);
    return 1;
  }
  if (cmd === 'allow') {
    s.allowed = s.allowed || {}; s.allowed[fam] = text; save(s);
    process.stdout.write(`recorded: one switch to ${fam} (active: ${s.active}); the words are checked against the transcript at the call\n`);
  } else {
    s.session_pair = [...new Set([s.active, fam])]; s.session_words = text; save(s);
    process.stdout.write(`recorded: ${s.session_pair.join(' + ')} free for this session\n`);
  }
  return 0;
}

if (require.main === module) {
  const [cmd, fam, ...words] = process.argv.slice(2);
  if (cmd === 'allow' || cmd === 'allow-session') process.exitCode = cli(cmd, fam, words);
  else {
    let raw = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { raw += c; });
    process.stdin.on('end', () => {
      let r = { ok: true };
      try {
        const input = JSON.parse(raw);
        const progs = programs(readJson(path.join(root(), '.claude', 'rules', 'gpu-apps.json')));
        if (progs.length && family(progs, input.tool_name)) {
          r = decide(readJson(stateFile()), input.session_id || 'unknown', input.tool_name, progs, saidIn(input.transcript_path));
          if (r.state) save(r.state);
        }
      } catch (_) { r = { ok: true }; }
      if (!r.ok) {
        process.stdout.write(JSON.stringify({ hookSpecificOutput: {
          hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: r.reason } }));
      }
    });
  }
}

module.exports = { decide, family, programs };
