#!/usr/bin/env node
// covers: session-start, session-kind, session-scope
/**
 * Fixture for helpers/session-start.cjs and the record it shares with session-kind.cjs and session-scope.cjs.
 * Every group has its counter-case: what must stay silent, unasked or unloaded next to what must appear.
 * The real start runs too, with a stub `claude` on PATH that prints its arguments and settings; no session, no network.
 * Usage: node scripts/test-session-start.cjs   (exit 0 = pass, last line RESULT <pass>/<total>)
 */
'use strict';
const fs = require('fs'); const os = require('os'); const path = require('path');
const { spawnSync } = require('child_process');
const CORE = path.resolve(__dirname, '..');
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'session-start-'));
const B = path.join(T, 'brain'); const CFG = path.join(T, 'cfg');
let pass = 0; let total = 0;
const ok = (name, cond, got) => { total++; if (cond) pass++; console.log(`  ${cond ? 'OK ' : 'FAIL'} ${name}${cond ? '' : `: ${typeof got === 'string' ? got : JSON.stringify(got)}`}`); };
const write = (f, v) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, typeof v === 'string' ? v : JSON.stringify(v)); };
process.on('exit', () => fs.rmSync(T, { recursive: true, force: true }));

for (const k of ['CLAUDE_SESSION_KIND', 'CLAUDE_SESSION_TOPIC', 'CLAUDE_SESSION_RECORD']) delete process.env[k];
Object.assign(process.env, { CLAUDE_PROJECT_DIR: B, CLAUDE_CONFIG_DIR: CFG, SESSION_AREAS_ALIVE: '11,12,13' });
const kindHook = path.join(CORE, 'helpers', 'session-kind.cjs'); const startFile = path.join(CORE, 'helpers', 'session-start.cjs');
const K = require(kindHook); const S = require(startFile); const scope = require(path.join(CORE, 'helpers', 'session-scope.cjs'));

const DATA = {
  projects: {
    website: { label: 'Website', words: ['web', 'homepage'], repos: ['acme-site'], loads: ['browser'] },
    'river-light': { label: 'River Light', loads: { creative: [], technical: ['stage'] } },
    'creative-coding': { label: 'Creative Coding' },
  },
  areas: {
    browser: { label: 'Browser', plugins: ['web@m'], servers: ['playwright'], skills: ['dataviz'] },
    stage: { label: 'Stage', plugins: ['stage@m', 'shared@m'], servers: ['desk'] },
    print: { label: '3D print', plugins: ['print@m', 'shared@m'], off: { disableClaudeAiConnectors: true } },
  },
};
const rules = path.join(B, '.claude', 'rules', 'session-kinds.json');
const recDir = path.join(B, '.claude-state', 'session-kind');
const recs = () => (fs.existsSync(recDir) ? fs.readdirSync(recDir) : []).map((f) => ({ id: f.slice(0, -5), ...JSON.parse(fs.readFileSync(path.join(recDir, f))) }));
const reset = () => { fs.rmSync(path.join(B, '.claude-state'), { recursive: true, force: true }); fs.rmSync(CFG, { recursive: true, force: true }); };
const live = (pid, id, name, rec) => { write(path.join(CFG, 'sessions', `${pid}.json`), { pid, sessionId: id, name, status: 'idle' }); write(path.join(recDir, `${id}.json`), { launched: '2026-01-02T00:00:00Z', name, ...rec }); };

/** plan() with typed lines; an unexpected extra question throws. -> {args, rec, env, text} */
async function go(argv, lines) {
  const said = []; const left = [...(lines || [])];
  const ask = lines && (async () => { if (!left.length) throw new Error('asked once more: ' + said.slice(-6).join(' | ')); return left.shift(); });
  try {
    const p = await S.plan(argv, B, K.load(B), ask, (t) => said.push(t));
    const i = p.args.indexOf('--settings');
    return { ...p, left: left.length, text: said.join('\n'), set: i >= 0 ? JSON.parse(fs.readFileSync(p.args[i + 1])) : null };
  } catch (e) { return { error: e.message, args: [], rec: {}, env: {}, text: said.join('\n'), set: null }; }
}
const context = (id) => spawnSync('node', [kindHook, 'context', '--transcript', path.join(T, `${id}.jsonl`)], { encoding: 'utf8', env: process.env }).stdout;

(async () => {
  write(path.join(B, '.claude', 'rules', 'ledgers.json'), { ledgers: ['docs/garden/open.md', 'other/x.md'] });
  write(path.join(B, 'docs', 'archive-tower', 'x.md'), 'x');
  let r;

  console.log('- no data: claude starts as without the launcher');
  r = await go(['-'], []); ok('no question, no argument, no record', !r.error && !r.args.length && !Object.keys(r.env).length && !recs().length, r);
  r = await go(['-', '--model', 'x'], []); ok('arguments pass through', r.args.join(' ') === '--model x', r);
  r = await go(['technical'], []); ok('a kind word is dropped, not sent as a prompt', !r.args.length, r);
  write(rules, DATA);

  console.log('- screens');
  r = await go(['-'], ['']); ok('Enter = default kind, general, everything loaded', r.rec.kind === 'technical' && !r.rec.topic && !r.set && r.rec.name === 'technical-general', r);
  ok('id, name and record belong together', r.args.join(' ') === `--session-id ${r.env.CLAUDE_SESSION_RECORD} --name technical-general Session start` && recs()[0].id === r.env.CLAUDE_SESSION_RECORD, r.args);
  r = await go(['-'], ['2', '']); ok('2, Enter = general creative', r.rec.kind === 'creative' && !r.rec.topic, r);
  const tag = (id) => spawnSync('node', [kindHook, 'tag', '--transcript', path.join(T, `${id}.jsonl`)], { encoding: 'utf8', env: process.env }).stdout.trim();
  ok('the status line says general where that was chosen, not the kind alone', tag(r.env.CLAUDE_SESSION_RECORD) === 'General creative', tag(r.env.CLAUDE_SESSION_RECORD));
  write(rules, { ...DATA, kinds: { creative: { label: 'Kreativ', general: { label: 'Allgemein' } } } }); ok('a general label without the kind in it stands behind the kind', tag(r.env.CLAUDE_SESSION_RECORD) === 'Kreativ: Allgemein', tag(r.env.CLAUDE_SESSION_RECORD)); write(rules, DATA);
  r = await go(['-'], ['2 website']); ok('the status line names the project', tag(r.env.CLAUDE_SESSION_RECORD) === 'Creative: Website', tag(r.env.CLAUDE_SESSION_RECORD));
  r = await go(['-', '2', 'website'], []); ok('the same line typed behind the command: nothing left to ask', r.rec && r.rec.kind === 'creative' && r.rec.topic === 'website', r);
  write(rules, { ...DATA, opening_prompt: '' }); r = await go(['-'], ['']); ok('without an opening prompt the session waits for the person', r.args.slice(-2).join(' ') === `--name ${r.rec.name}`, r.args); write(rules, DATA);
  r = await go(['-'], ['2 website']); ok('kind and project in one line', r.rec.kind === 'creative' && r.rec.topic === 'website' && r.left === 0, r);
  r = await go(['-'], ['please homepage technical']); ok('kind word last, filler, a project word', r.rec.kind === 'technical' && r.rec.topic === 'website', r);
  r = await go(['-'], ['creative coding', '1']); ok("a project's name wins over a kind word, only the kind is asked", r.rec.topic === 'creative-coding' && r.rec.kind === 'technical', r);
  r = await go(['-'], ['general creative']); ok('the general label is a choice', r.rec.kind === 'creative' && !r.rec.topic, r);
  r = await go(['creative'], ['river light']); ok('kind given: only the project is asked', r.rec.topic === 'river-light', r);
  r = await go(['creative', 'garden'], []); ok('both given, a ledger folder is a project: nothing asked', r.rec.topic === 'garden' && !r.error, r);
  r = await go(['technical'], ['creative', 'web']); ok('the other kind word switches on the project screen', r.rec.kind === 'creative' && r.rec.topic === 'website', r);
  r = await go(['technical'], ['99', '???', '1']); ok('a wrong number and mere signs are refused', r.rec.kind === 'technical' && !r.rec.topic && r.text.includes('not one of the choices'), r);
  r = await go(['technical'], ['?', '1']); ok('? lists every project', /Garden|garden/.test(r.text), r.text);

  console.log('- way back');
  r = await go(['-'], ['1', 'b', '2', 'web']); ok('back from the project screen to the kind', r.rec.kind === 'creative' && r.rec.topic === 'website', r);
  r = await go(['technical'], ['b', '2', '']); ok('back reaches the screen the command skipped', r.rec.kind === 'creative', r);
  r = await go(['-'], ['1 wibsite', 'b', '2', 'b', '1', 'web']); ok('back forgets the word typed there', r.rec.kind === 'technical' && r.rec.topic === 'website', r);

  console.log('- no new project without a yes');
  r = await go(['-'], ['1 wbesite', '']); ok('a swapped letter: Enter takes the related one', r.rec.topic === 'website' && !r.rec.isNew, r);
  ok('the question names it', r.text.includes('Do you mean') && r.text.includes('Website'), r.text);
  r = await go(['technical', 'tower'], ['']); ok('a folder no list knows is related too', r.rec.topic === 'archive-tower' && !r.rec.isNew, r);
  r = await go(['technical', 'zzqx'], ['', 'n']); ok('nothing related: Enter is refused, n makes it', r.rec.topic === 'zzqx' && r.text.includes('not one of the choices'), r);
  r = await go(['technical', 'zzqx'], []); ok('after the yes it is known', r.rec.topic === 'zzqx' && !r.error, r);
  r = await go(['technical', 'yykw'], ['web']); ok('another name instead', r.rec.topic === 'website' && r.rec.kind === 'technical', r);
  r = await go(['technical', 'webshop'], null); ok('nobody to ask: marked unconfirmed', r.rec.isNew === true && !r.rec.inbox, r);
  const nu = r.env.CLAUDE_SESSION_RECORD; let c = context(nu);
  ok('the session must ask first, with the related names', c.includes('UNKNOWN PROJECT "webshop"') && c.includes('Website') && c.includes(`yes --session ${nu}`), c);
  { const L = path.join(B, '.claude', 'rules', 'ledgers.json'), old = fs.existsSync(L) ? fs.readFileSync(L, 'utf8') : null;
    fs.writeFileSync(L, JSON.stringify({ ledgers: ['docs/projects/orchard/open.md', 'docs/projects/pond/open.md', 'docs/meadow/open.md', 'docs/projects/open.md'] }));
    const P = S.projects(B, K.load(B)); if (old === null) fs.rmSync(L); else fs.writeFileSync(L, old);
    ok('ledgers under docs/projects/<name>/ name their project', ['orchard', 'pond', 'meadow'].every((n) => P.has(n)), [...P.keys()]);
    ok('a ledger directly in docs/projects/ names none', !P.has('projects'), [...P.keys()]); }
  ok('an unconfirmed name is no known project', !S.projects(B, K.load(B)).has('webshop'));
  S.confirmNew(nu, B); ok('after the yes it is', S.projects(B, K.load(B)).has('webshop'));

  console.log('- what is loaded');
  r = await go(['technical', 'website'], []);
  ok('other areas are off, own ones stay', JSON.stringify(r.set) === JSON.stringify({ enabledPlugins: { 'stage@m': false, 'shared@m': false, 'print@m': false }, disabledMcpjsonServers: ['desk'], disableClaudeAiConnectors: true }), r.set);
  const web = r.env.CLAUDE_SESSION_RECORD; c = context(web);
  ok('the session knows what is missing and how to get it', c.includes('Stage (stage), 3D print (print)') && c.includes(`area <name> --session ${web}`), c);
  ok('inbox words of the project', JSON.stringify(r.rec.inbox) === JSON.stringify(['website', 'Website', 'web', 'homepage', 'acme-site']), r.rec.inbox);
  r = await go(['technical', 'river light'], []); ok('a plugin of an area that is on stays, although another area names it', !('shared@m' in r.set.enabledPlugins) && r.set.enabledPlugins['print@m'] === false && r.set.skillOverrides.dataviz === 'user-invocable-only', r.set);
  r = await go(['creative', 'river light'], []); ok('per kind: the creative one loads none', r.set.enabledPlugins['stage@m'] === false, r.set);
  r = await go(['technical', 'garden'], []); ok('a project without areas loads everything', !r.set && !context(r.env.CLAUDE_SESSION_RECORD).includes('NOT LOADED'), r);
  write(path.join(B, '.claude', 'settings.local.json'), { disabledMcpjsonServers: ['old'] });
  r = await go(['technical', 'website'], []); ok("the brain's own switched-off servers are not copied, claude merges the lists", r.set.disabledMcpjsonServers.join() === 'desk', r.set);

  console.log('- an area cannot switch the core or a gate off');
  const gate = { plugins: ['brain-core@m', 'brain-core-next@m', 'print@m'], off: { disableAllHooks: true, permissions: { allow: ['Bash'] }, enabledPlugins: { 'brain-core@m': false }, disableClaudeAiConnectors: true } };
  const warned = []; const err = console.error; console.error = (t) => warned.push(String(t));
  write(rules, { ...DATA, areas: { ...DATA.areas, print: gate } }); r = await go(['technical', 'website'], []);
  const again = await go(['-', '--resume', r.env.CLAUDE_SESSION_RECORD], []);
  write(rules, { ...DATA, areas: { ...DATA.areas, print: { off: { disableClaudeAiConnectors: false } } } }); const wrong = await go(['technical', 'website'], []);
  write(rules, DATA); const lines = warned.splice(0); await go(['technical', 'website'], []); console.error = err;
  ok('the core plugin and every key outside the list stay out, the session starts', JSON.stringify(r.set) === JSON.stringify({ enabledPlugins: { 'stage@m': false, 'shared@m': false, 'print@m': false }, disabledMcpjsonServers: ['desk'], disableClaudeAiConnectors: true }) && r.args.includes('--session-id'), r.set);
  ok('a resume leaves them out too', JSON.stringify(again.set) === JSON.stringify(r.set), again.set);
  ok('one line names what was left out', lines.length === 3 && ['brain-core@m', 'brain-core-next@m', 'disableAllHooks', 'permissions', 'enabledPlugins'].every((x) => lines[0].includes(x)) && !lines[0].includes('\n') && !lines[0].includes('Connectors'), lines);
  ok('a listed key with another value stays out', !('disableClaudeAiConnectors' in wrong.set) && (lines[2] || '').includes('disableClaudeAiConnectors'), wrong.set);
  ok('nothing left out: no line', warned.length === 0, warned);

  console.log('- more later, other kind');
  write(path.join(CFG, 'plugins', 'installed_plugins.json'), { plugins: { 'stage@m': [{ installPath: path.join(T, 'stage') }] } });
  write(path.join(T, 'stage', 'skills', 'dimmer', 'SKILL.md'), 'x');
  const rr = () => K.launched(web, B);
  let t = S.area('Stage', web, B, K.load(B)); ok('names the readable skill files and the resume', t.includes('dimmer') && t.includes(`--resume ${web}`), t);
  ok('noted is not loaded: still named as missing', !rr().loaded && S.context(web, rr(), K.load(B), B).join(' ').includes('Stage (stage)'), rr());
  ok('an unknown area names those there are', S.area('nope', web, B, K.load(B)).includes('browser, stage, print') && rr().areas.join() === 'stage');
  r = await go(['-', '--resume', web], []); ok('the resume has the area', !('stage@m' in r.set.enabledPlugins) && r.set.enabledPlugins['print@m'] === false && r.args.slice(-2).join(' ') === `--resume ${web}`, r);
  t = S.area('stage', web, B, K.load(B)); ok('after the resume it is loaded, no second hand step', t.includes('is loaded already') && !S.context(web, rr(), K.load(B), B).join(' ').includes('Stage (stage)'), t);
  ok('the text is not given again without a reason', context(web) === '', context(web));
  t = S.change('creative', '', web, B, K.load(B)); ok('switch keeps project and areas, renames', rr().kind === 'creative' && rr().topic === 'website' && rr().name === 'creative-website' && rr().areas.join() === 'stage', rr());
  c = context(web); ok('the new kind gives its text', c.includes('The subject is the EFFECT') && !c.includes('The subject is the FUNCTION'), c);
  t = S.change('technical', 'websitte', web, B, K.load(B)); ok('switch to an unknown project changes nothing', t.includes('no known project') && rr().kind === 'creative', t);
  r = await go(['-', '--resume', 'someone-else'], []); ok('a session not started here resumes as it is', r.args.join(' ') === '--resume someone-else' && !r.set, r);

  console.log('- helpers');
  reset(); const A = 'aaaaaaaa-0000-4000-8000-000000000001';
  live(12, A, 'technical-website', { kind: 'technical', topic: 'website', label: 'Website' });
  r = await go(['technical', 'website'], ['']); ok('its technical session runs: Enter = helper', r.rec.helps === A && r.rec.name === 'technical-website-helper-1', r);
  const h = r.env.CLAUDE_SESSION_RECORD; c = context(h);
  ok('a helper reports to its main, not to the operator', c.includes('you work for the session "technical-website"') && !c.includes('Helper sessions may report in'), c);
  ok('the main coordinates and is no helper', context(A).includes('Helper sessions may report in'));
  live(11, h, 'technical-website-helper-1', { kind: 'technical', topic: 'website', helps: A });
  r = await go(['technical', 'helper website'], []); ok('a second helper, for the main and not for the first helper', r.rec.helps === A && r.rec.name === 'technical-website-helper-2', r);
  r = await go(['technical', 'website'], ['2']); ok('2 = a second one of its own', !r.rec.helps && r.rec.name === 'technical-website-2', r);
  r = await go(['creative', 'website'], []); ok('a creative session is not asked for the role', !r.rec.helps && r.rec.name === 'creative-website' && r.text.includes('technical-website (idle)'), r);
  r = await go(['-'], ['2 helper web']); ok('a helper is never creative', r.rec.kind === 'technical' && r.rec.helps === A, r);
  r = await go(['technical', 'helper garden'], []); ok('nobody to help: it becomes the session itself, and says so', !r.rec.helps && r.rec.topic === 'garden' && r.text.includes('could be helped'), r);
  process.env.SESSION_AREAS_ALIVE = '11'; r = await go(['technical', 'website'], []); ok('a closed main is not running', !r.error && !r.rec.helps, r); process.env.SESSION_AREAS_ALIVE = '11,12,13';
  t = S.change('technical', 'website', h, B, K.load(B)); ok('a switch to the same project leaves a helper a helper', K.launched(h, B).helps === A, K.launched(h, B));
  write(path.join(recDir, `${A}.json`), { ...K.launched(A, B), name: 'technical-garden' });
  ok('a switched session is reached by the name it still runs under', S.nameOf(A, B) === 'technical-website', S.nameOf(A, B));
  write(path.join(recDir, `${A}.json`), { ...K.launched(A, B), name: 'technical-website' });
  const tp = path.join(T, `${h}.jsonl`); fs.writeFileSync(tp, '<system-reminder id="m1">from-name="technical-website"</system-reminder>');
  let sc = scope.scopeOf(B, tp, [{ s: 'hello' }]); ok('the scope reader sees the choice and counts its orders', sc && sc.of === 'technical-website' && sc.orders === 1, sc);
  ok('a typed clearing ends it', scope.scopeOf(B, tp, [{ s: 'you are no longer a helper' }]) === null);
  ok('the main has no scope', scope.scopeOf(B, path.join(T, `${A}.jsonl`), [{ s: 'hello' }]) === null);

  console.log('- vision');
  reset(); const cv = async () => { const x = await go(['creative', 'website'], []); return context(x.env.CLAUDE_SESSION_RECORD); };
  c = await cv(); ok('none: read first, then ask openly', c.includes('NO CONFIRMED VISION') && c.includes('docs/vision.md'), c);
  const V = path.join(B, 'docs', 'vision.md');
  write(V, '# Vision\nto be confirmed: some day\n'); c = await cv(); ok('a file that confirms nothing counts as none', c.includes('NO CONFIRMED VISION'), c);
  write(V, 'later: 2026-01-02\n'); c = await cv(); ok('put off: not opened with it', c.includes('has put off') && !c.includes('NO CONFIRMED'), c);
  write(V, 'x\r\nconfirmed: 2026-01-02 "yes"\r\n'); c = await cv(); ok('confirmed: read it', c.includes('read it first') && !c.includes('NO CONFIRMED'), c);
  fs.rmSync(V); r = await go(['technical', 'website'], []); const fresh = await go(['technical', 'website'], []); ok('a technical session is not asked', !context(r.env.CLAUDE_SESSION_RECORD).includes('VISION'));

  console.log('- the hook of a launched session');
  const hook = (verb, id, env, source = 'compact') => spawnSync('node', [kindHook, verb], { encoding: 'utf8', env: { ...process.env, ...env }, input: JSON.stringify({ source, prompt: 'hello', transcript_path: path.join(T, `${id}.jsonl`), session_id: id }) }).stdout;
  const id = fresh.env.CLAUDE_SESSION_RECORD; c = hook('prompt', id);
  ok('first prompt: context, no question', c.includes('SESSION KIND Technical') && !c.includes('AskUserQuestion'), c);
  const gen = await go(['creative'], ['']); c = hook('prompt', gen.env.CLAUDE_SESSION_RECORD);
  ok('the general area opens as a conversation and is not asked for a topic', c.includes('No project was chosen') && !c.includes('AskUserQuestion'), c);
  ok('second prompt: silent', hook('prompt', id) === '');
  ok('after a compaction it is given again', hook('again', id).includes('SESSION KIND Technical'));
  const compactHooks = JSON.parse(fs.readFileSync(path.join(CORE, 'hooks', 'hooks.json'))).hooks.SessionStart.filter((e) => (e.matcher || '').split('|').includes('compact')).flatMap((e) => e.hooks);
  ok('the plugin calls it after a compaction', compactHooks.some((x) => x.command.endsWith('session-kind.cjs" again')), compactHooks);
  ok('then silent again', hook('prompt', id) === '');
  c = hook('again', gen.env.CLAUDE_SESSION_RECORD); ok('after a compaction nothing is opened again', c.includes('SESSION KIND Creative') && !c.includes('No project was chosen') && !c.includes('NO CONFIRMED VISION'), c);
  const hc = (opening) => S.context('x', { kind: 'technical', topic: 'website', helps: 'y' }, K.load(B), B, opening).join(' ');
  ok('a helper reports in once, not after a compaction', hc(true).includes('Report in to it once') && !hc(false).includes('Report in to it once') && hc(false).includes('HELPER SESSION'), hc(false));
  const n = '99999999-0000-4000-8000-000000000009'; c = hook('prompt', n, { CLAUDE_SESSION_RECORD: id });
  ok('a claude started from the shell of a session is not that session', !c.includes('SESSION KIND Technical') && !K.launched(n, B).name, c);
  fs.rmSync(path.join(recDir, `${n}.json`), { force: true });
  ok('the plugin calls it after /clear', JSON.parse(fs.readFileSync(path.join(CORE, 'hooks', 'hooks.json'))).hooks.SessionStart.some((e) => (e.matcher || '').split('|').includes('clear') && e.hooks.some((x) => x.command.endsWith('session-kind.cjs" again'))));
  c = hook('again', n, { CLAUDE_SESSION_RECORD: id }, 'clear');
  ok('after /clear the new id takes the record', c.includes('SESSION KIND Technical') && K.launched(n, B).name === 'technical-website', c);
  S.change('creative', 'garden', n, B, K.load(B));
  const n2 = '99999999-0000-4000-8000-000000000010'; hook('again', n2, { CLAUDE_SESSION_RECORD: id }, 'clear');
  ok('a second /clear keeps what changed since the first', K.launched(n2, B).kind === 'creative' && K.launched(n2, B).topic === 'garden', K.launched(n2, B));
  for (const f of [n, n2]) fs.rmSync(path.join(recDir, `${f}.json`), { force: true });
  ok('a session not started here is asked as before', hook('prompt', 'plain').includes('"Session kind"'));
  ok('and gets nothing after a compaction', hook('again', 'plain') === '');
  write(rules, { projects: { website: null, tour: { words: 'web', loads: 'browser' } }, areas: { browser: { servers: 'playwright' }, stage: null } });
  const md = K.load(B); r = await go(['technical', 'tour'], []);
  ok('a malformed entry is left out, a single word is a list of one', !md.projects.website && !md.areas.stage && md.projects.tour.words.join() === 'web' && !r.error && r.rec.inbox.includes('web') && !r.rec.inbox.includes('w'), r);
  ok('and the hook of an ordinary session still speaks', hook('prompt', 'plain2').includes('"Session kind"'));
  write(rules, DATA);
  const old = JSON.parse(fs.readFileSync(path.join(CORE, 'templates', 'rules-instance', 'session-kinds.json'))).kinds.creative.context;
  write(rules, { ...DATA, kinds: { creative: { context: old.slice(0, old.indexOf(' The recorded vision')) } } });
  ok('a copy of the older, shorter core text is not doubled', K.load(B).kinds.creative.context === old);
  write(rules, { ...DATA, screens: { kind: 'Neue Session?' }, kinds: { technical: { label: 'Technisch', words: ['technisch'] } }, words: { filler: ['bitte'] } });
  r = await go(['-'], ['bitte web technisch']); ok("the brain's texts and words", r.text.includes('Neue Session?') && r.rec.name === 'technisch-website', r);
  write(rules, DATA);

  console.log('- the Windows start: what spawn gets (the real run on Windows is not measured here)');
  const exe = 'C:\\Program Files\\claude.exe'; const shim = 'C:\\npm dir (x)\\claude.cmd';
  r = S.winStart(exe, ['%PATH%', 'dir\\', 'x" & echo INJECTED']);
  ok('an exe gets the arguments as they are, without a shell', r.file === exe && r.args.join('|') === '%PATH%|dir\\|x" & echo INJECTED' && !r.options.shell, r);
  for (const [name, arg, want] of [
    ['a plain word', 'web', '^^^"web^^^"'],
    ['a blank', 'a b', '^^^"a^^^ b^^^"'],
    ['%VAR%', '%PATH%', '^^^"^^^%PATH^^^%^^^"'],
    ['%VAR:~0,5%', '%PATH:~0,5%', '^^^"^^^%PATH^^^:~0^^^,5^^^%^^^"'],
    ['a trailing backslash', 'dir\\', '^^^"dir\\\\^^^"'],
    ['an embedded quote', 'say "hi"', '^^^"say^^^ \\^^^"hi\\^^^"^^^"'],
    ['a backslash before a quote', 'a\\"b', '^^^"a\\\\\\^^^"b^^^"'],
    ['a quote that would end the argument', 'x" & echo INJECTED & rem "', '^^^"x\\^^^"^^^ ^^^&^^^ echo^^^ INJECTED^^^ ^^^&^^^ rem^^^ \\^^^"^^^"'],
    ['an empty argument', '', '^^^"^^^"'],
  ]) {
    r = S.winStart(shim, [arg]);
    ok(`a .cmd: ${name}`, r.args.join(' ') === `/d /s /c "C:\\npm^ dir^ ^(x^)\\claude.cmd ${want}"` && r.options.windowsVerbatimArguments === true && !r.options.shell, r.args);
  }
  for (const f of ['one/claude', 'one/claude.cmd', 'two/claude.cmd', 'two/claude.exe']) write(path.join(T, 'win', f), 'x');
  const dir = (n) => path.join(T, 'win', n);
  ok('the first folder on PATH wins, a file without extension does not count', S.winClaude([dir('none'), dir('one'), dir('two')].join(';')) === path.join(dir('one'), 'claude.cmd'));
  ok('in one folder the exe wins', S.winClaude([`"${dir('two')}"`, dir('one')].join(';')) === path.join(dir('two'), 'claude.exe'));
  ok('none on PATH: the bare name, so the start says what failed', S.winClaude(dir('none')) === 'claude');

  ok('a line break for a .cmd is refused, not cut', !!S.winStart('C:\\x\\claude.cmd', ['a\nb']).refused && !S.winStart('C:\\x\\claude.exe', ['a\nb']).refused && !S.winStart('C:\\x\\claude.cmd', ['a b']).refused);

  if (process.platform !== 'win32') {
    console.log('- the shell function of docs/session-start.md, cut out of the document');
    const doc = fs.readFileSync(path.join(CORE, 'docs', 'session-start.md'), 'utf8').split('```bash')[1].split('```')[0].replaceAll('/path/to/brain', path.join(fs.realpathSync(T), 'home', 'brain'));
    const H = path.join(fs.realpathSync(T), 'home'); fs.mkdirSync(path.join(H, 'brain', 'sub'), { recursive: true }); fs.mkdirSync(path.join(H, 'brainstorm'), { recursive: true }); write(path.join(H, 'brain', 'core', 'helpers', 'session-start.cjs'), 'x');
    for (const n of ['node', 'claude']) { write(path.join(T, 'fn', n), `#!/bin/sh\necho "${n} $*"\n`); fs.chmodSync(path.join(T, 'fn', n), 0o755); }
    const L = `node ${H}/brain/core/helpers/session-start.cjs start -`;
    for (const sh of ['bash', 'zsh']) {
      if (spawnSync(sh, ['-c', ':']).error) { console.log(`  SKIP no ${sh} here`); continue; }
      const run = path.join(T, 'fn', 'run.sh');
      const call = (d, line) => { write(run, `${doc}\n${line}\n`); return spawnSync(sh, [run], { cwd: path.join(H, d), encoding: 'utf8', env: { HOME: H, PATH: `${path.join(T, 'fn')}:${process.env.PATH}` } }).stdout.trim(); };
      const got = [call('brain', 'claude'), call('brain/sub', 'claude -r x'), call('brain', 'claude --resume'), call('brain', 'claude "reset it to 0"'), call('brain', 'claude "the option -r"'), call('brainstorm', 'claude')];
      ok(`${sh}: a bare start and a resume in the brain go to the launcher, prompts and other folders do not`,
        got.join('|') === [L, `${L} -r x`, `${L} --resume`, 'claude reset it to 0', 'claude the option -r', 'claude '].map((x) => x.trim()).join('|'), got);
    }
    console.log('- the real start, with a stub claude');
    const bin = path.join(T, 'bin'); write(path.join(bin, 'claude'), '#!/bin/sh\necho "ARGS $*"\necho "REC $CLAUDE_SESSION_RECORD KIND $CLAUDE_SESSION_KIND"\nexit 7\n'); fs.chmodSync(path.join(bin, 'claude'), 0o755);
    const real = (args) => spawnSync('node', [startFile, 'start', ...args], { encoding: 'utf8', input: '', env: { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}`, CLAUDE_SESSION_KIND: 'creative' } });
    let p = real(['technical', 'website']); ok('settings, id and name arrive, the inherited kind does not, the exit code comes back', /ARGS --settings \S+ --session-id [\w-]{36} --name technical-website/.test(p.stdout) && /REC [\w-]{36} KIND \n/.test(p.stdout) && p.status === 7, p);
    const cmd = K.load(B).resume_command.replace('{name}', 'technical-website').split(' ');  // the default hand step has to run as it is printed
    p = spawnSync(cmd[0], [cmd[1].replace(/^core/, CORE), ...cmd.slice(2)], { encoding: 'utf8', input: '', env: { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}` } });
    ok('the default resume command resumes the session with its settings', /ARGS --settings \S+ --name technical-website --resume [\w-]{36}/.test(p.stdout), p);
    p = real(['-']); ok('no terminal, nothing named: plain claude', p.stdout.startsWith('ARGS \nREC  KIND'), p);
    // a real terminal: the screens, the hand-over of the keyboard, and closing the input without an answer
    write(path.join(T, 'terminal.py'), 'import os,pty,sys\npid,fd=pty.fork()\nif pid==0: os.execvp("node",["node",sys.argv[1],"start","-"])\nout=b""\nkeys=[k.encode().decode("unicode_escape").encode() for k in sys.argv[2:]]\nwhile True:\n  try: d=os.read(fd,4096)\n  except OSError: break\n  if not d: break\n  out+=d\n  if keys and out.count(b"> ")>=sys.argv[2:].__len__()-len(keys)+1: os.write(fd,keys.pop(0))\nsys.stdout.write(out.decode())\nsys.exit(os.waitstatus_to_exitcode(os.waitpid(pid,0)[1]))\n');
    const tty = (keys) => spawnSync('python3', [path.join(T, 'terminal.py'), startFile, ...keys], { encoding: 'utf8', timeout: 20000, env: { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}` } });
    p = tty(['2\\n', 'web\\n']); ok('on a terminal: both screens, then claude', /Creative\. Which project\?[\s\S]*ARGS .*--name creative-website/.test(p.stdout) && p.status === 7, p);
    write(path.join(bin, 'claude'), '#!/bin/sh\necho "ARGS $*"\nprintf "> "\nread x\necho "GOT=[$x]"\nexit 7\n');
    const st = path.join(B, '.claude-state'); const aside = path.join(T, 'aside'); fs.renameSync(st, aside); write(st, 'a file where the folder should be');
    p = tty(['1 website\\n', 'abcdef\\n']); ok('the start fails after the questions: claude still gets the keyboard', p.stdout.includes('starting claude as it is') && p.stdout.includes('GOT=[abcdef]') && p.status === 7, p);
    p = real(['-', '--resume', 'x']); ok('  ... and its own arguments', p.stdout.includes('ARGS --resume x'), p);
    fs.rmSync(st); fs.renameSync(aside, st);
    const kindsFile = fs.readFileSync(rules); write(rules, '{"ask": false,}'); p = real(['-', '--model', 'x']); ok('a kinds file that is no JSON is named, claude starts', p.stderr.includes('no readable JSON') && p.stdout.includes('ARGS --model x'), p); fs.writeFileSync(rules, kindsFile);
    const before = recs().length; p = tty(['\\x04']); ok('input closed: no session, no record', p.stdout.includes('Cancelled') && !p.stdout.includes('ARGS') && p.status === 1 && recs().length === before, p);
  }
  console.log(`RESULT ${pass}/${total}`);
  process.exitCode = pass === total ? 0 : 1;
})();
