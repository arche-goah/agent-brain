#!/usr/bin/env node
// covers: project-start
/**
 * Fixture for helpers/project-start.cjs (the start report cut to a session's project) and its place in session-bootup.sh.
 * Both directions: what a project session keeps, and that every other session and every error gets the whole report.
 * Usage: node scripts/test-project-start.cjs   (exit 0 = pass, last line RESULT <pass>/<total>)
 */
'use strict';
const fs = require('fs'); const os = require('os'); const path = require('path');
const { spawnSync } = require('child_process');
const CORE = path.resolve(__dirname, '..');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'project-start-'));
const B = path.join(T, 'brain'); const HOME = path.join(T, 'home');
let pass = 0; let total = 0;
const ok = (name, cond, got) => { total++; if (cond) pass++; console.log(`  ${cond ? 'OK ' : 'FAIL'} ${name}${cond ? '' : `: ${String(got).slice(0, 600)}`}`); };
const write = (f, v) => { const p = path.join(B, f); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, typeof v === 'string' ? v : JSON.stringify(v)); };
const read = (f) => JSON.parse(fs.readFileSync(path.join(B, f), 'utf8'));
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));
const ENV = { ...process.env, CLAUDE_PROJECT_DIR: B, HOME, USERPROFILE: HOME, CLAUDE_CONFIG_DIR: path.join(HOME, '.claude'), SHARED_MEMORY_REPO: path.join(T, 'none') };
for (const k of ['CLAUDE_SESSION_KIND', 'CLAUDE_SESSION_TOPIC', 'CLAUDE_SESSION_RECORD', 'CLAUDE_PLUGIN_ROOT', 'SHARED_MEMORY_SELF']) delete ENV[k];
fs.mkdirSync(HOME, { recursive: true });
const day = (n) => { const d = new Date(Date.now() - n * 864e5); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };

const KINDS = { projects: { website: { label: 'Website', words: ['web', 'homepage'], repos: ['acme-site'] }, tour: { label: 'Tour' } } };
const rec = (id, r) => write(`.claude-state/session-kind/${id}.json`, { launched: '2026-01-01', kind: 'technical', name: id, ...r });
const item = (scope, cls, text, first = day(0), kind = 'ledger') => ({ first, sessions: ['old', 'web', 'gen', 'tour'], wait: null,
  open: { kind, scope, cls, text, line: `- [${kind}|${cls}] ${first} ${text.replace(/\W+/g, '-')} — operator: ${text} — first report` } });
const ITEMS = {
  'ledger:a': item('docs/website/open.md', 'ai', 'Menu <b> on phones'), 'ledger:b': item('docs/projects/website/open.md', 'human', 'Pick the photo'),
  'acme-site#7': item('acme-site', 'ai', 'Footer', day(0), 'PR'), 'ledger:t': item('docs/tour/open.md', 'ai', 'Tour truck', day(30)),
  'ledger:u': item('docs/tour/open.md', 'ai', 'Tour crew', day(20)), 'ledger:v': item('docs/other/open.md', 'ai', 'Cable list', day(10)),
  'ledger:w': item('docs/other/open.md', 'ai', 'Spare lamp', day(9)), 'ledger:x': item('docs/other/open.md', 'ai', 'Fresh one', day(2)),
  'ledger:gone': { ...item('docs/website/open.md', 'ai', 'Closed long ago'), sessions: ['old'] },
  'ledger:wait': { first: day(40), sessions: [], wait: 'waiting on x' },
};
const seed = (items = ITEMS) => { fs.rmSync(path.join(B, '.claude-state'), { recursive: true, force: true }); write('.claude/rules/session-kinds.json', KINDS); write('.claude-state/open-items-seen.json', { items });
  rec('web', { topic: 'website', label: 'Website' }); rec('tour', { topic: 'tour', label: 'Tour' }); rec('gen', {}); rec('genhelp', { helps: 'gen' }); rec('help', { topic: 'website', label: 'Website', helps: 'web' });
  rec('new', { topic: 'garden', label: 'garden', isNew: true });
  write('.claude-state/open-questions.json', { aaaa1111: { session: 'web' }, bbbb2222: { session: 'tour' } }); };
const REPORT = `=== BRAIN BOOTUP CHECK (2026-01-01 10:00:00) ===
git: branch=main uncommitted=11 unpushed=0
security alerts: NOT checked - listing the repos of acme failed (offline or not logged in)
!! security alerts: 1 open alert(s) — some-repo 1
gate-health: some-gate is bypassed often
!! parallel-sessions: check not performable — collision state UNKNOWN, do not count as green
!! .claude/settings.json: INVALID JSON
!! mechanism-guard: rule old (x) does not compile in JavaScript and guards nothing
!! local machinery: 7 item(s) undeclared, FAILED
!! brain-check: needs a look
   !! self-test failed
open questions to the operator: 2
- [open] 2026-01-01 aaaa1111 Shall page three start?
    about: first
- [open] 2026-01-01 bbbb2222 Is the truck booked?
    about: second
note: the word web and a tour of the text stand here
memory: see docs/tour/plan.md
shared-memory inbox (for this instance): 2
  - 2026-01-01 [acme-site] peer: second measurement
  - 2026-01-01 [core] peer: about the release
open for us — changes (PRs) by whose move: ours 1; own work: the list below
- [ledger|ai] 2026-01-01 other — operator: a homepage of someone else — first report
- [more] 3 more own
- [PR-standing] 9 PRs: core#1, acme-site#77 — first report
- [wait] 3 waiting on others or a date: core#8
!! deadline 2026-01-05 in 4 d (Truck) — docs/business/deadlines.md
=== END BOOTUP ===`;
const run = (id, text = REPORT, source = 'startup', env = {}) => spawnSync('node', [path.join(CORE, 'helpers', 'project-start.cjs'), 'report', id === null ? '' : JSON.stringify({ session_id: id, source })], { input: text, encoding: 'utf8', env: { ...ENV, ...env } }).stdout;

// ---------- who gets the whole report
for (const [id, why] of [['gen', 'the general session'], ['genhelp', 'its helper'], ['nobody', 'a session without a record'], ['new', 'a project without a yes'], [null, 'a run without a payload']]) { seed(); ok(`whole report: ${why}`, run(id) === '', run(id)); }
seed(); write('.claude-state/start-shown.json', 'x'); write('.claude/rules/session-kinds.json', 'not json'); ok('whole report: unreadable project data', run('web') === '');
seed(); fs.writeFileSync(path.join(B, '.claude-state', 'bootup-bg'), 'a file, no folder'); ok('whole report: when the copy of it cannot be written', run('web') === '');

// ---------- what a project keeps
seed(); const web = run('web'); const has = (s, o = web) => o.includes(s);
ok('project: named, with its frame whole', has('works on the project "Website"') && /^<session-bootup /m.test(web) && web.endsWith('=== END BOOTUP ===\n</session-bootup>\n'), web);
ok('keeps the deadline, by name and not as one more counted finding', has('\ndeadline 2026-01-05 in 4 d (Truck)') && !has('!! deadline'), web);
ok('keeps an open security alert', has('!! security alerts: 1 open'), web);
ok('keeps a security check that did not run, a line without the leading marks', has('\nsecurity alerts: NOT checked'), web);
ok('keeps checks that broke', has('parallel-sessions: check not performable') && has('INVALID JSON') && has('guards nothing'), web);
ok('leaves out the core\'s own lines', !/git: branch|gate-health|local machinery|brain-check|memory:/.test(web), web);
ok('... and says so, with the red self-test and the way to the whole report', has('left out (among them a red self-test of the core)') && fs.readFileSync(path.join(B, '.claude-state/bootup-bg/web.full'), 'utf8') === `${REPORT}\n`, web);
ok('questions: the ones its own sessions asked', has('aaaa1111') && has('about: first') && !has('bbbb2222') && !has('about: second'), web);
ok('shared memory: the folder of its repo', has('second measurement') && !has('about the release'), web);
ok('a short word is no name', !has('stand here'), web);
ok('counts the warnings the first reply has to speak about', has('say "4 session-start findings"'), web);
{ const tour = run('tour'); ok('another project: its question and path, a lower-case short word not', has('bbbb2222', tour) && has('docs/tour/plan.md', tour) && !has('stand here', tour) && !has('aaaa1111', tour), tour); }
seed(); write('.claude-state/start-findings.json', { findings: { x: { text: '.claude/settings.json: INVALID JSON', handled_at: 'x' } } });
{ const o = run('web'); ok('a broken check already handled is not said again', !has('INVALID JSON', o) && has('guards nothing', o), o); }

// the core this session itself runs on is incomplete (Windows review of #1348)
for (const l of ['core alpha restack unfinished: an update stopped - core/ runs without it', 'automatic core update (2026-01-01) ended with failures (rc 1): x', '1 earlier session start(s) never finished (last began ?) - killed', 'legacy import: CLAUDE.md imports @core/rules/x.md - this import loads NOTHING'])
  ok(`keeps: ${l.slice(0, 40)}`, run('web', REPORT.replace('memory: see', `!! ${l}\nmemory: see`)).includes(`\n!! ${l}`));
{ // the indented lines of the item list go with their item, they never join the block before
  const o = run('web', REPORT.replace('- [wait] 3 waiting on others or a date: core#8', "- [wait] 3 waiting on others or a date: core#8\n   --classify 'website/x.md=ai|human:WHY'\n!! open for us: classify every '?' item once\n   --classify 'website/y.md=ai|human:WHY'\n   --classify 'core/z.md=ai|human:WHY'").replace('open for us \u2014 changes', 'note: docs/website/ has a plan\nopen for us \u2014 changes'));
  ok('the classify lines of the list go with it', !o.includes('.md=ai|human') && o.includes('docs/website/ has a plan'), o); }

// ---------- the start form
ok('its open items, from the ledgers and its repo, not only the oldest five', has('Menu &lt;b&gt; on phones') && has('Pick the photo') && has('Footer'), web);
ok('... none of another project, none closed, no waiting list', !has('someone else') && !has('Closed long ago') && !has('- [wait]') && !has('acme-site#77'), web);
{ // the block is what the Stop check of the first reply reads
  const tp = path.join(T, 't.jsonl');
  const reply = (text) => { fs.writeFileSync(tp, [{ type: 'attachment', attachment: { type: 'hook_success', hookEvent: 'SessionStart', hookName: 'SessionStart:startup', command: 'bash core/helpers/session-bootup.sh', content: web } }, { type: 'user', message: { role: 'user', content: 'hello' } }, { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text }] } }].map((x) => JSON.stringify(x)).join('\n'));
    return spawnSync('node', [path.join(CORE, 'helpers', 'open-items-gate.cjs')], { input: JSON.stringify({ transcript_path: tp, cwd: B, session_id: 'web' }), encoding: 'utf8', env: ENV }).stdout; };
  ok('the first reply it orders passes open-items-gate', reply('State is fine. Shall I do the menu and the footer? You pick the photo. 4 session-start findings, handled now.') === '', reply('State is fine. Shall I do the menu and the footer? You pick the photo. 4 session-start findings, handled now.'));
  ok('... and one that leaves the operator\'s item out is held (control)', /"decision":"block"/.test(reply('State is fine. Shall I do the menu? 4 session-start findings, handled now.')));
}
seed(Object.fromEntries([...Array(15)].map((_, i) => [`ledger:${i}`, item('docs/website/open.md', 'ai', `Task no ${i}`)])));
{ const o = run('web'); ok('twelve items, then a count', (o.match(/^- \[ledger/gm) || []).length === 12 && has('- [more] 3 more of this project', o), o); }
seed({}); ok('nothing open is said', has('- nothing open in this project', run('web')));
ok('... but never when a source was not read', !has('- nothing open', run('web', REPORT.replace('- [more]', '!! open for us: PR search NOT checked — this is not nothing\n- [more]'))) && has('PR search NOT checked', run('web', REPORT.replace('- [more]', '!! open for us: PR search NOT checked — this is not nothing\n- [more]'))));
ok('... nor when the list never came', !has('nothing open', run('web', REPORT.replace(/^open for us —.*$/m, '!! open for us: NOT checked — open-items.py failed'))));
seed(); ok('... and that nobody could look for changes is said', has('\nnote: open PRs not looked for', run('web', REPORT.replace('!! deadline', 'note: open PRs not looked for — no owner\n!! deadline'))));
ok('peers: register before the first write', has('before the first write, register with the running peer sessions'), web);
ok('... a helper is told by its own text whom to report to', (() => { seed(); return !has('register with the running', run('help')); })());
ok('no reading named without data', !has('mandatory reading'), web);
write('.claude/rules/live-read.json', { domains: [{ name: 'desk', required: [{ path: 'docs/desk.md' }] }, { name: 'server', topics: ['website'], required: [{ path: 'docs/server.md' }] }] });
{ const o = run('web'); ok('mandatory reading of the project\'s live system, not of another', has('docs/server.md', o) && !has('docs/desk.md', o), o); }
fs.rmSync(path.join(B, '.claude/rules/live-read.json'));
{ const o = run('web', REPORT, 'compact'); ok('after a compaction: the cut without the opening orders', !has('First reply', o) && has('left out', o) && has('Pick the photo', o), o); }

// ---------- nothing gets lost
seed(); { const o = run('web'); const l = (x) => (/^other projects.*$/m.exec(x) || [''])[0];
  ok('unseen for a week: the three oldest of other projects in one line', /Tour truck.*Tour crew.*Cable list.*and more/.test(l(o)) && !/Spare lamp|Fresh one/.test(l(o)), l(o));
  const again = l(run('web')); ok('... the next start names the next ones', /Spare lamp/.test(again) && !/Tour truck/.test(again), again);
  ok('... then there is none', l(run('web')) === ''); }
seed(); run('gen', `${REPORT}\n${ITEMS['ledger:t'].open.line}`); { const o = run('web'); ok('what the general session showed counts as seen, what it did not does not', !/other projects.*Tour truck/.test(o) && /other projects.*Tour crew/.test(o), o); ok('... and it is no week since', !has('no general session since', o)); }
write('.claude-state/start-shown.json', { whole: day(8) }); ok('no general session for a week: said', has(`no general session since ${day(8)}`, run('web')));

// ---------- the real session start
{
  spawnSync('git', ['init', '-q', B]); seed(); write('.claude/rules/bootup-background.json', { enabled: false });
  write('.claude/rules/ledgers.json', { ledgers: ['docs/website/open.md', 'docs/tour/open.md'] });
  write('docs/website/open.md', '- [ ] **Menu on phones**\n  id: menu\n  origin: operator\n'); write('docs/tour/open.md', '- [ ] **Book the truck**\n  id: truck\n  origin: operator\n');
  const boot = (id) => spawnSync('bash', [path.join(CORE, 'helpers', 'session-bootup.sh')], { input: `${JSON.stringify({ session_id: id, source: 'startup' })}\n`, encoding: 'utf8', env: { ...ENV, OPEN_ITEMS_PR_FIXTURE: path.join(T, 'none.json') } }).stdout;
  const w = boot('web'); const g = boot('gen');
  ok('session start: a project session gets its report, once and whole', (w.match(/<session-bootup /g) || []).length === 1 && /works on the project "Website"/.test(w) && /- \[ledger\|[^\]]+\] .*menu/.test(w) && !/start the first reply WITH/.test(w) && /<\/session-bootup>\s*$/.test(w), w);
  ok('... without the other project\'s entry and the core\'s lines', !/truck|^git: branch/m.test(w.replace(/^other projects.*$/m, '')), w);
  ok('... the general session the whole one', /start the first reply WITH/.test(g) && /menu/.test(g) && /truck/.test(g) && /^git: branch/m.test(g) && !/works on the project/.test(g), g);
}
console.log(`RESULT ${pass}/${total}`);
process.exitCode = pass === total ? 0 : 1;
