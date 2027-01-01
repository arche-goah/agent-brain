#!/usr/bin/env node
// covers: project-start autonomous-idle-gate decision-presentation-gate
/**
 * Fixture: a session of one project owes only its project's list (project-start.cjs mine) - at the turn end
 * (autonomous-idle-gate) and for the operator's decisions (decision-presentation-gate). Both directions: what the project
 * session is spared, what it still owes, and that every other session owes the whole list as before.
 * Usage: node scripts/test-project-own-list.cjs   (exit 0 = pass, last line RESULT <pass>/<total>)
 */
'use strict';
const fs = require('fs'); const os = require('os'); const path = require('path');
const { spawnSync } = require('child_process');
const H = path.resolve(__dirname, '..', 'helpers');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'own-list-')); const B = path.join(T, 'brain');
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));
let pass = 0; let total = 0;
const ok = (name, cond, got) => { total++; if (cond) pass++; console.log(`  ${cond ? 'OK ' : 'FAIL'} ${name}${cond ? '' : `: ${String(got).slice(0, 500)}`}`); };
const write = (f, v) => { const p = path.join(B, f); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, typeof v === 'string' ? v : JSON.stringify(v)); };
const ENV = { ...process.env, CLAUDE_PROJECT_DIR: B, HOME: T, USERPROFILE: T, CLAUDE_CONFIG_DIR: path.join(T, '.claude'), MODE_READING: 'words' };
for (const k of ['CLAUDE_SESSION_KIND', 'CLAUDE_SESSION_TOPIC', 'CLAUDE_SESSION_RECORD']) delete ENV[k];

write('.claude/rules/session-kinds.json', { projects: { website: { label: 'Website', words: ['homepage'] }, tour: { label: 'Tour' }, shop: { label: 'Shop' } } });
write('.claude/rules/ledgers.json', { ledgers: ['docs/website/open.md', 'docs/tour/open.md'] });
const task = (title, id, exit) => `- [ ] ${title}\n  id: ${id}\n  class: todo\n  exit: ${exit}\n`;
const choice = (title) => `- [ ] ${title}\n  class: decision\n  circle: B\n`;
write('docs/website/open.md', task('Menu on phones', 'web-menu', 'ai-does-it 2026-01-01'));
write('docs/tour/open.md', task('Load the truck', 'tour-truck', 'ai-does-it 2026-01-01') + choice('Which truck'));
write('.claude-state/start-findings.json', { findings: { abcd1234: { id: 'abcd1234', owner: 'ai', text: 'a finding about the brain itself' } } });
const rec = (id, r) => write(`.claude-state/session-kind/${id}.json`, { launched: '2026-01-01', kind: 'technical', name: id, ...r });
rec('web', { topic: 'website', label: 'Website' }); rec('tour', { topic: 'tour', label: 'Tour' }); rec('gen', {});
rec('shop', { topic: 'shop', label: 'Shop' }); rec('new', { topic: 'garden', label: 'garden', isNew: true });

const line = (role, content) => ({ type: role, message: { role, content } });
const user = (s) => line('user', s); const say = (s) => line('assistant', [{ type: 'text', text: s }]);
const measure = line('assistant', [{ type: 'tool_use', id: 'b1', name: 'Bash', input: { command: 'python3 core/scripts/open-items.py' } }]);
const gate = (name, id, turns) => { const tp = path.join(T, `${id}.jsonl`); fs.writeFileSync(tp, turns.map((t) => JSON.stringify(t)).join('\n') + '\n');
  return spawnSync('node', [path.join(H, `${name}.cjs`)], { input: JSON.stringify({ transcript_path: tp, session_id: id, cwd: B }), encoding: 'utf8', env: ENV }).stdout; };
const held = (o) => /"decision":"block"/.test(o);

// ---------- the turn end: the operator said yes to the own list
const go = (end) => [say('State is clean. 3 items I can handle - shall I start on them?'), user('do them all'), measure, say(end)];
const idle = (id, end) => gate('autonomous-idle-gate', id, go(end));
const MENU = 'BLOCKED: web-menu — the peer merges the shared carrier';
{ const o = idle('web', MENU); ok('a project session: its own entry named, the other project\'s and the brain\'s findings are not asked for', !held(o), o); }
{ const o = idle('web', 'BLOCKED: some-other — the peer'); ok('... its own entry not named is held', held(o) && o.includes('web-menu') && !o.includes('tour-truck'), o); }
{ const o = idle('gen', MENU); ok('the general session owes the whole list (control)', held(o) && o.includes('tour-truck'), o); }
{ const o = idle('none', MENU); ok('a session without a record too', held(o) && o.includes('tour-truck'), o); }
{ const o = idle('new', MENU); ok('a project nobody has said yes to: the whole list', held(o) && o.includes('tour-truck'), o); }
const RUN = [user('work through the open points autonomously'), measure, say('POOL EMPTY: open-items.py read, nothing left')];
{ const o = gate('autonomous-idle-gate', 'web', RUN); ok('autonomous: the brain\'s own findings do not hold a project session', !held(o), o); }
{ const o = gate('autonomous-idle-gate', 'gen', RUN); ok('... and hold the general one (control)', held(o) && o.includes('abcd1234'), o); }
{ const o = gate('autonomous-idle-gate', 'web', [user('work through the open points autonomously'), say('Report done.')]); ok('autonomous: a project session still ends only in an end form', held(o), o); }
write('docs/tour/open.md', task('Load the truck', 'tour-truck', 'ai-does-it 2026-01-01 - released: "load the truck list as well"') + choice('Which truck'));
{ const o = gate('autonomous-idle-gate', 'web', [user('please load the truck list as well'), measure, say(MENU)]); ok('another project\'s entry the operator released here in his words counts', held(o) && o.includes('tour-truck'), o); }

// ---------- the operator's decisions
const ask = [user('menu done'), say('done'), user('anything open for me?'), say('Nothing.')];
const due = (id) => gate('decision-presentation-gate', id, ask);
write('.claude-state/open-questions.json', {});
ok('decisions: another project\'s is not put here', !held(due('web')), due('web'));
ok('... in its own session it is', held(due('tour')), due('tour'));
ok('... and in the general one', held(due('gen')), due('gen'));
write('.claude-state/session-areas/tour.json', { id: 'tour', areas: {}, claims: [{ path: path.join(B, 'docs', 'website') }], told: [] });
ok('the project decides, not a path claimed for a moment', held(due('tour')), due('tour'));
write('docs/tour/open.md', '');
write('.claude-state/open-questions.json', { a: { q: 'Which photo?', status: 'deferred', session: 'web' } });
ok('questions: the ones its own sessions asked', held(due('web')) && !held(due('tour')) && held(due('gen')), due('web') + due('tour'));
write('.claude-state/open-questions.json', { a: { q: 'Which photo?', status: 'deferred' } });
ok('a question without a session stays with the general one', !held(due('web')) && held(due('gen')), due('web'));
ok('a project without a ledger owes none', !held(due('shop')), due('shop'));
write('.claude/rules/session-kinds.json', 'not json');
ok('unreadable project data: everything counts, as before', held(due('tour')), due('tour'));
console.log(`RESULT ${pass}/${total}`);
process.exitCode = pass === total ? 0 : 1;
