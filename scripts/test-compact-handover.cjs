#!/usr/bin/env node
/**
 * test-compact-handover.cjs - fixture of helpers/compact-handover.cjs, every case through the real process, and of its
 * wiring: the commands are taken from hooks/hooks.json and the Stop row from the template, never typed here again.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const CORE = path.resolve(__dirname, '..');
const HELPER = path.join(CORE, 'helpers', 'compact-handover.cjs');
if (!fs.existsSync(HELPER)) { console.log('  FAIL helpers/compact-handover.cjs is missing\nRESULT 0/1'); process.exit(1); }
const { SAME_CONTEXT } = require(HELPER);
let pass = 0, fail = 0;
const ok = (c, m) => { console.log(`  ${c ? 'OK  ' : 'FAIL'} ${m}`); if (c) pass++; else fail++; };

const T = fs.mkdtempSync(path.join(os.tmpdir(), 'compact-handover-'));
const CFG = { threshold_tokens: 480000, step_tokens: 100000, hard_tokens: 900000 };
const DATA = path.join(T, '.claude', 'rules', 'handover-context.json');
fs.mkdirSync(path.dirname(DATA), { recursive: true });
const setCfg = (c) => (c === null ? fs.rmSync(DATA, { force: true }) : fs.writeFileSync(DATA, typeof c === 'string' ? c : JSON.stringify(c)));
setCfg(CFG);
const HELD = path.join(T, '.claude-state', 'compact-handover', 'held');
const env = { ...process.env, CLAUDE_PROJECT_DIR: T };
const run = (args, input) => {
  const r = spawnSync(process.execPath, [HELPER, ...args], { input: input === undefined ? '' : typeof input === 'string' ? input : JSON.stringify(input), env, encoding: 'utf8' });
  return { code: r.status, out: r.stdout.trim(), err: r.stderr.trim() };
};
const req = (ctx, extra = {}) => ({ type: 'assistant', ...extra, message: { role: 'assistant', content: [{ type: 'text', text: 'x' }],
  usage: { input_tokens: 10, cache_read_input_tokens: ctx - 1010, cache_creation_input_tokens: 1000, output_tokens: 5 } } });
/** A session whose transcript holds these requests; returns the hook input. */
const at = (s, ...recs) => {
  const tp = path.join(T, `${s}.jsonl`);
  fs.writeFileSync(tp, recs.map((r) => JSON.stringify(typeof r === 'number' ? req(r) : r)).join('\n') + '\n');
  return { session_id: s, transcript_path: tp };
};
const stop = (i) => { const o = run(['stop'], i).out; return o ? JSON.parse(o) : null; };
const pre = (i, trigger = 'auto') => run(['pre'], { ...i, trigger });
const nudge = (i) => { const o = run(['nudge'], i).out; return o ? JSON.parse(o).hookSpecificOutput : null; };
const HO = path.join(T, 'handover_v1.md');
fs.writeFileSync(HO, '# handover\n');

console.log('[Stop check]');
ok(stop(at('a', 470000)) === null, 'below the threshold nothing is asked');
const first = stop(at('a', 490000));
ok(first && first.decision === 'block' && first.reason.startsWith('HANDOVER-CONTEXT: context 490k tokens'), 'above it the turn is held');
ok(first && first.reason.includes(`compact-handover.cjs" ready --session a `), 'the hold names the mark command with the session');
ok(stop(at('a', 570000)) === null, 'the same step is asked once');
ok(stop(at('a', 590000)) !== null, 'the next step asks again');
ok(stop(at('b', 490000)) !== null, 'another session is judged on its own');
ok(stop({ ...at('c', 490000), stop_hook_active: true }) === null, 'the re-issue passes');
ok(stop({ ...at('c', 490000), subagent: true }) === null && stop({ ...at('c', 490000), hook_event_name: 'SubagentStop' }) === null, 'a sub-agent is not held');
ok(stop(at('d', 100000, req(800000, { isSidechain: true }))) === null, 'a sidechain request does not count');
ok(stop(at('d', 800000, 100000)) === null, 'the last request counts');

console.log('[hold and mark]');
const g = at('g', 500000);
ok(pre(g).code === 2, 'an auto-compaction without a mark is held');
ok(fs.existsSync(path.join(HELD, 'g')), 'the hold leaves its marker for the running turn');
ok(pre(g, 'manual').code === 0, 'a manual /compact is not held');
ok(run(['ready', '--session', 'g', path.join(T, 'missing.md')]).code === 1, 'a missing handover file cannot be marked');
fs.writeFileSync(path.join(T, 'empty.md'), '');
ok(run(['ready', '--session', 'g', path.join(T, 'empty.md')]).code === 1, 'an empty handover file cannot be marked');
fs.writeFileSync(path.join(T, 'blank.md'), ' \n\t\n');
ok(run(['ready', '--session', 'g', path.join(T, 'blank.md')]).code === 1, 'a handover of white space only cannot be marked');
ok(run(['ready', '--session', 'g']).code === 2 && run(['ready', HO]).code === 2, 'ready without a file or a session is a usage error');
ok(pre(g).code === 2, 'after the refused marks the compaction is still held');
ok(run(['ready', '--session', 'g', HO]).code === 0 && !fs.existsSync(HELD), 'a mark clears the marker, and the empty folder goes');
ok(stop(at('g', 700000)) === null, 'a marked session is not asked again');
const go = pre(g);
ok(go.code === 0 && go.out.includes(HO) && go.out.includes('authoritative'), 'with the mark the compaction goes ahead and names the file');
ok(run(['post'], { ...g, source: 'startup' }).out === '', 'a normal start adds nothing');
const back = run(['post'], { ...g, source: 'compact' });
ok(back.out.includes(`Read the WHOLE handover first: ${HO}`), 'after the compaction the handover is named to read first');
ok(pre(g).code === 2, 'the mark is used up: the next compaction waits again');
ok(stop(at('g', 500000)) !== null, 'after a compaction the steps start over');
run(['ready', '--session', 'g', HO]);
fs.renameSync(HO, HO + '.gone');
ok(pre(g).code === 2, 'a mark whose file is gone does not count');
fs.writeFileSync(HO, '');
ok(pre(g).code === 2, 'a handover emptied after its mark does not count');
fs.writeFileSync(HO, '# handover\n');
fs.rmSync(HO + '.gone');

console.log('[running turn]');
const n = at('n', 490000);
ok(nudge(n) !== null || stop(n) !== null, 'control: the step is due');
const m = at('m', 490000);
pre(m);
ok(nudge({ ...m, agent_id: 'x' }) === null, 'a sub-agent is not told');
const said = nudge(m);
ok(said && said.hookEventName === 'PostToolUse' && said.additionalContext.includes('ready --session m '), 'after a hold the running turn is told, with the command');
ok(nudge(m) === null && stop(m) === null, 'neither the hook nor the Stop check repeats that step');
const low = at('low', 160000);
ok(stop(low) === null, 'below the threshold and not held: silent');
ok(pre(low).code === 2 && nudge(low) !== null, 'a hold below the threshold (a smaller window) asks at once');
ok(nudge(low) === null, 'and only once');

console.log('[sub-agent]');
const par = at('par', 120000);
ok(pre({ ...par, agent_id: 'x' }).code === 0 && !fs.existsSync(path.join(HELD, 'par')) && nudge(par) === null,
  'its compaction is not held, and the parent is asked for nothing');
run(['ready', '--session', 'par', HO]);
ok(run(['post'], { ...par, agent_id: 'x', source: 'compact' }).out === '' && run(['post'], { ...par, source: 'compact' }).out.includes(HO),
  'and it does not use up the mark of the parent');

console.log('[ended sessions and torn state]');
pre(at('ended', 500000)); pre(at('waits', 500000));
const old = (f, days) => { const t = Date.now() / 1000 - days * 86400; fs.utimesSync(f, t, t); };
old(path.join(HELD, 'ended'), 2);
nudge(at('other', 1000));
ok(!fs.existsSync(path.join(HELD, 'ended')) && fs.existsSync(path.join(HELD, 'waits')), 'the marker of a session that ended while held is cleared, a waiting one stays');
for (const f of fs.readdirSync(HELD)) old(path.join(HELD, f), 2);
nudge(at('other', 1000));
ok(!fs.existsSync(HELD), 'the last old marker takes the folder with it: no more node start per tool call');
const SF = path.join(T, '.claude-state', 'compact-handover', 'waits.json');
fs.linkSync(SF, SF + '.reader');   // a reader that opened the file before the next save
const before = fs.readFileSync(SF + '.reader', 'utf8');
pre(at('waits', 510000));
ok(fs.readFileSync(SF + '.reader', 'utf8') === before && fs.readFileSync(SF, 'utf8') !== before, 'a save replaces the state file, a reader never sees half of it');
ok(!fs.readdirSync(path.dirname(SF)).some((f) => f.endsWith('.tmp')), 'and leaves no temp file');

const race = path.join(T, 'race.cjs');   // another session clears `held/` between the two steps of a hold
fs.writeFileSync(race, `const fs = require('fs'), m = fs.mkdirSync;\nfs.mkdirSync = (d, o) => { const r = m(d, o); if (/held$/.test(String(d))) fs.rmdirSync(d); return r; };\n`);
fs.rmSync(HELD, { recursive: true, force: true });
const raced = spawnSync(process.execPath, ['-r', race, HELPER, 'pre'], { input: JSON.stringify({ ...at('race', 500000), trigger: 'auto' }), env, encoding: 'utf8' });
ok(raced.status === 2 && !fs.existsSync(HELD), `a folder cleared in the middle of a hold does not let the compaction through (exit ${raced.status})`);

console.log('[valves]');
const hard = pre(at('h', 900000));
ok(hard.code === 0 && hard.out.includes('nothing may be dropped'), 'at hard_tokens the hold gives way and asks to keep everything');
const w = at('w', 190000);
let held = 0; while (held < 100 && pre(w).code === 2) held++;
ok(held === SAME_CONTEXT - 1, `a context that no longer moves gives way after ${SAME_CONTEXT} tries (held ${held})`);
const mv = at('mv', 190000); let all = true;
for (let i = 0; i < SAME_CONTEXT + 5; i++) all = pre(at('mv', 190000 + i * 1000)).code === 2 && all;
ok(all, 'a context that moves stays held');

console.log('[off switch]');
run(['ready', '--session', 'o', HO]); const o = at('o', 500000);
run(['off', '--session', 'o']);
ok(pre(o).code === 2 && !fs.existsSync(path.join(HELD, 'o')), 'off holds even with a mark, and leaves no marker');
ok(stop(o) === null, 'off: nothing is asked');
ok(pre(o, 'manual').code === 0, 'off: a manual /compact runs');
ok(pre(at('o', 950000)).code === 0, 'off: hard_tokens still gives way');
run(['on', '--session', 'o']);
ok(pre(at('o', 500000)).code === 0, 'on: the mark counts again');

console.log('[opt-in]');
for (const [name, c] of [['no data file', null], ['a broken file', '{'], ['a missing number', { threshold_tokens: 1, step_tokens: 1 }], ['a threshold above hard_tokens', { ...CFG, hard_tokens: 400000 }]]) {
  setCfg(c);
  const i = at('x', 600000);
  ok(pre(i).code === 0 && stop(i) === null && run(['post'], { ...i, source: 'compact' }).out === '', `${name}: nothing is held or asked`);
}
setCfg(CFG);
ok(pre({ session_id: '../../evil', trigger: 'auto' }).code === 0, 'a session id that is no plain name is ignored');
ok(run(['pre'], 'not json').code === 0, 'unreadable input holds nothing');

console.log('[wiring]');
const hooks = JSON.parse(fs.readFileSync(path.join(CORE, 'hooks', 'hooks.json'), 'utf8')).hooks;
const cmds = (ev) => (hooks[ev] || []).flatMap((x) => x.hooks.map((h) => ({ m: x.matcher, c: h.command }))).filter((x) => /helpers\/compact-handover[\w-]*\./.test(x.c));
ok(cmds('PreCompact').length === 1 && / pre$/.test(cmds('PreCompact')[0].c), 'PreCompact runs `pre`');
ok(cmds('SessionStart').length === 1 && cmds('SessionStart')[0].m === 'compact' && / post$/.test(cmds('SessionStart')[0].c), 'SessionStart(compact) runs `post`');
const post = cmds('PostToolUse');
ok(post.length === 1, 'PostToolUse runs `nudge`');
const row = JSON.parse(fs.readFileSync(path.join(CORE, 'templates', 'rules-instance', 'stop-checks.json'), 'utf8'))._optional_checks.find((c) => c.marker === 'HANDOVER-CONTEXT');
ok(row && row.cmd === 'core/helpers/compact-handover.cjs' && row.args[0] === 'stop' && new RegExp(row.extract).exec(first.reason)[1] === '490k', 'the template row runs `stop` and reads the size from its text');
// the registered shell line itself: a brain whose core/ is this checkout
fs.mkdirSync(path.join(T, 'core'));
for (const d of ['helpers', 'hooks']) fs.cpSync(path.join(CORE, d), path.join(T, 'core', d), { recursive: true });
const line = (i) => spawnSync('bash', ['-c', post[0].c], { input: JSON.stringify(i), env, encoding: 'utf8' });
fs.rmSync(HELD, { recursive: true, force: true });
const k = at('k', 490000);
let r = line(k);
ok(r.status === 0 && r.stdout === '' && r.stderr === '', 'the registered line ends silently while nothing is held');
pre(k); r = line(k);
ok(r.status === 0 && r.stdout.includes('HANDOVER-CONTEXT'), 'the registered line reaches the helper after a hold');

fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${pass}/${pass + fail}`);
process.exitCode = fail ? 1 : 0;
