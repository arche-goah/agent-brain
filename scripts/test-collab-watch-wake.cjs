#!/usr/bin/env node
// Fixture of scripts/collab-watch-wake.cjs: what wakes, what waits, what is dropped, and that nothing unsure is swallowed.
// That collab-watch.sh runs its output through the filter is case 7b of test-collab-watch-follow.sh.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const SCRIPT = path.join(__dirname, 'collab-watch-wake.cjs');
if (!fs.existsSync(SCRIPT)) { console.log('  FAIL collab-watch-wake.cjs is missing\nRESULT 0/1'); process.exit(1); }
delete process.env.SHARED_MEMORY_SELF;
const W = require(SCRIPT);
const { keyFor } = require('../helpers/instance-key-gate.cjs');
let pass = 0, fail = 0;
const ok = (c, m) => { console.log(`  ${c ? 'OK  ' : 'FAIL'} ${m}`); if (c) pass++; else fail++; };

const T = fs.mkdtempSync(path.join(os.tmpdir(), 'wake-'));
const logs = path.join(T, 'clones', 'repo', '.git', 'logs', 'refs', 'remotes', 'origin', 'feat');
fs.mkdirSync(logs, { recursive: true });
fs.writeFileSync(path.join(logs, 'x'), '0000000 aaaaaaa1111111 a <a@b> 1 +0000\tupdate by push\n0000000 bbbbbbb2222222 a <a@b> 1 +0000\tfetch origin: fast-forward\n');
fs.mkdirSync(path.join(T, '.claude'), { recursive: true });
fs.writeFileSync(path.join(T, '.claude', 'settings.json'), JSON.stringify({ env: { SHARED_MEMORY_SELF: 'op-two' } }));
// the patterns a brain starts with are the template's, not a copy of them
const TEMPLATE = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'templates', 'rules-instance', 'collab-watch.json'), 'utf8')).wake_filter;
const CONFIG = path.join(T, 'collab-watch.json');
const write = (filter) => fs.writeFileSync(CONFIG, JSON.stringify({ wake_filter: filter, parties: [
  { id: 'peer-one', github: 'peer', kind: 'peer' }, { id: 'op-one', github: 'other', kind: 'self' }, { id: 'op-two', github: 'op', kind: 'self' }] }));
write({ ...TEMPLATE, clone_roots: [path.join(T, 'clones')], extra_clones: {} });

const cfg = W.settings(CONFIG, T);
ok(cfg.key === keyFor('op-two') && cfg.login === 'op' && !cfg.errors.length, 'key and login come from this instance\'s own id');
// Windows review of #1241: both shapes switched the own-event filter off without a word
fs.writeFileSync(path.join(T, '.claude', 'settings.json'), '\uFEFF' + JSON.stringify({ env: { SHARED_MEMORY_SELF: 'op-two' } }));
ok(W.settings(CONFIG, T).key === keyFor('op-two'), 'a byte order mark in settings.json hides no id');
fs.writeFileSync(path.join(T, '.claude', 'settings.json'), '{}');
ok(W.settings(CONFIG, T).errors.some((e) => /SHARED_MEMORY_SELF/.test(e)), 'no id of this instance is said');
fs.writeFileSync(path.join(T, '.claude', 'settings.json'), JSON.stringify({ env: { SHARED_MEMORY_SELF: 'op-two' } }));
fs.writeFileSync(CONFIG, JSON.stringify({ wake_filter: TEMPLATE, parties: [{ id: 'peer-one', github: 'peer', kind: 'peer' }] }));
ok(W.settings(CONFIG, T).errors.some((e) => /kind self/.test(e)), 'an id without a self party that names its github account is said');
write({ ...TEMPLATE, clone_roots: ['~\\Projects', '~/p', '~x'], extra_clones: {} });
ok(JSON.stringify(W.settings(CONFIG, T).clones) === JSON.stringify([os.homedir() + '\\Projects', os.homedir() + '/p', '~x']), 'a home folder written with a backslash is expanded');
write({ ...TEMPLATE, clone_roots: [path.join(T, 'clones')], extra_clones: {} });
const MINE = `<!-- instance-key: ${cfg.key} -->`;
const lookup = (args) => (/\/7$|comments\/11$/.test(args[1]) ? `text ${MINE}` : 'text <!-- instance-key: other -->');
let out = '';
const f = W.filter(cfg, (s) => { out += s; }, lookup);
const feed = (l) => { const n = out.length; f.push(l); return out.slice(n); };
const C = (login, id, body) => `COMMENT o/repo https://github.com/o/repo/pull/1#issuecomment-${id} [${login}] 2026-01-01T00:00:00Z :: ${body}`;

ok(feed(C('op', 9, `${MINE} mine`)) === '', 'own comment, key up front: dropped');
ok(feed(C('op', 11, 'long text, key at the end')) === '', 'own comment, key found by lookup: dropped');
ok(feed(C('op', 12, 'from the other machine')).includes('other machine'), 'the other machine of the same login wakes');
ok(feed(C('peer', 9, `${MINE} quoted`)).includes('quoted'), 'another login quoting our key wakes');
ok(feed('SESSIONS: SESSION MAP: 2 live') === '' && feed('- session b pid 1') === '', 'session chatter and its further lines: dropped');
ok(feed('NOTE: o/repo runs readable again - x') === '', 'recovery note: dropped');
ok(feed('PUSH o/repo #3: t (new head aaaaaaa, was 1; PR by op)') === '', 'a push made from a clone here: dropped');
ok(feed('PR o/repo #7: t (op)') === '', 'own PR: dropped');
ok(feed('PUSH o/repo #3: t (new head bbbbbbb, was 1; PR by op)') === '' && feed('MERGED o/repo #4 by op: t') === '', 'a push only fetched here and a merge wait');
ok(/bbbbbbb[\s\S]*MERGED[\s\S]*CI-RED/.test(feed('CI-RED o/repo main')), 'held lines leave with the next one that wakes, in order');
ok(feed('FOUND: 1 new commit(s) from x').includes('FOUND') && feed('WATCHER-DIED: repos-core').includes('DIED'), 'shared memory and a dead watcher wake at once');
f.push('MERGED o/repo #5 by peer: t'); f.flush();
ok(out.includes('#5'), 'a held line is never lost');

const burst = (lines) => { let o = ''; const b = W.filter(cfg, (s) => { o += s; }, lookup); lines.forEach(b.push); return o; };
ok(burst(['SESSIONS: x', 'SESSIONS: y', 'BATCH: 8+ events']) === '', 'a burst that wakes nobody gets no batch line');
ok(burst(['CI-RED a', 'SESSIONS: x', 'BATCH: 8+ events']).includes('BATCH'), 'control: a burst with one waking line keeps it');
const g = W.filter(cfg, () => {}, () => { throw new Error('offline'); });
g.push(C('op', 11, 'x'));
ok(g.counts.pass === 1, 'a failed lookup passes the line');

const run = (...a) => spawnSync(process.execPath, [SCRIPT, CONFIG, T, ...a], { encoding: 'utf8', input: 'MERGED o/repo #6 by peer: t\nSESSIONS: x\n', timeout: 20000 });
ok(run().stdout === 'MERGED o/repo #6 by peer: t\n', 'the process: a held line leaves when the watch ends');
fs.writeFileSync(path.join(T, 'log'), 'MERGED o/repo #6 by peer: t\nSESSIONS: x\n');
ok(run('--replay', path.join(T, 'log')).stdout.trim() === '{"hold":1,"drop":1}', '--replay counts the decisions');
write({ drop: ['^SESSIONS:', '('], hold: [] });
const bad = run().stdout;
ok(/^ERROR: wake filter: pattern \(/.test(bad) && bad.includes('MERGED'), 'a broken pattern is named and the other lines go on');
fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
