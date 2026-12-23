#!/usr/bin/env node
// covers: live-peer-write-gate
// Fixture of helpers/live-peer-write-gate.cjs: the hold, each way out of it, and one run through the real process.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const GATE = path.join(__dirname, '..', 'helpers', 'live-peer-write-gate.cjs');
if (!fs.existsSync(GATE)) { console.log('  FAIL helpers/live-peer-write-gate.cjs is missing\nRESULT 0/1'); process.exit(1); }
const G = require(GATE);
let pass = 0, fail = 0;
const ok = (c, m) => { console.log(`  ${c ? 'OK  ' : 'FAIL'} ${m}`); if (c) pass++; else fail++; };

const T = fs.mkdtempSync(path.join(os.tmpdir(), 'peer-write-'));
const rules = path.join(T, 'brain', '.claude', 'rules');
fs.mkdirSync(rules, { recursive: true });
const DATA = path.join(rules, 'live-peer-write.json');
fs.writeFileSync(DATA, JSON.stringify({ window_min: 30, tools: [{ name: 'a node tool', write: '^mcp__(nodes-\\w+)__(create|run)$' }, { name: 'read only here', write: null }] }));
const cfg = G.config(path.join(T, 'brain'));

const NOW = Date.now();
const at = (min) => new Date(NOW - min * 60e3).toISOString();
const call = (min, name, input = {}) => ({ type: 'assistant', timestamp: at(min), message: { content: [{ type: 'tool_use', name, input }] } });
const say = (min, to) => call(min, 'SendMessage', { to, message: 'yours' });
const prompt = (min) => ({ type: 'user', timestamp: at(min), message: { role: 'user', content: 'go on' } });
const W = 'mcp__nodes-one__create', R = 'mcp__nodes-one__run';
// both peers live: this process and its parent
const REG = [{ sessionId: 'me', name: 'me-name', pid: process.pid, messagingSocketPath: '/tmp/x/77.sock' }, { sessionId: 'peer', name: 'peer-name', pid: process.ppid }];
const held = (recs, tool = W, reg = REG) => G.decide(tool, 'me', cfg, NOW, reg, () => recs);

const why = held([call(10, W)]);
ok(/LIVE-PEER-WRITE: session peer-name wrote to nodes-one 10 min ago/.test(why || ''), 'a fresh write of a peer holds and names it');
ok(!held([call(31, W)]), 'an old write does not');
ok(!held([call(10, 'mcp__nodes-one__read')]), 'a read of the peer does not');
ok(!held([call(10, 'mcp__nodes-two__create')]), 'a write to another server does not');
ok(!held([call(1, W)], 'mcp__nodes-one__read'), 'an own read is never held');
ok(!held([call(1, W)], W, [REG[0]]), 'no peer, no hold');
ok(!held([call(1, W)], W, [REG[0], { ...REG[1], pid: 2 ** 30 }]), 'a session that has ended is no peer');
ok(!held([call(1, W)], W, [REG[0], { ...REG[1], pid: process.pid }]), 'the own process under an older session id is no peer');
ok(!held([call(10, W), say(8, 'me-name')]), 'a message of the peer after its write releases');
ok(!held([call(10, W), say(8, 'uds:/tmp/x/77.sock')]), '... also one to the reply address');
ok(held([call(10, W), say(8, 'other')]), 'control: a message to somebody else does not');
ok(held([say(12, 'me-name'), call(5, W)]), 'control: a write long after the message holds again');
ok(!held([call(10, W), say(8, 'me-name'), call(7.5, R)]), "the giving turn's own check calls leave the hand-over standing");
ok(held([call(10, W), say(8, 'me-name'), prompt(7.8), call(7.5, R)]), 'control: a write after a new operator prompt does not');
ok(held([call(10, W), { message: { content: [{ type: 'tool_use', name: 'SendMessage', input: { to: 'me-name' } }] } }]), 'a record without a time is no event');

// through the real process: registry, transcript folder and data file on disk
const home = path.join(T, 'home');
for (const d of ['sessions', 'projects/other-folder']) fs.mkdirSync(path.join(home, d), { recursive: true });
for (const r of REG) fs.writeFileSync(path.join(home, 'sessions', `${r.pid}.json`), JSON.stringify({ ...r, cwd: T }));
fs.writeFileSync(path.join(home, 'projects', 'other-folder', 'peer.jsonl'), `cut line\n${JSON.stringify(call(3, W))}\n`);
const run = (tool) => spawnSync(process.execPath, [GATE], { encoding: 'utf8', timeout: 20000, input: JSON.stringify({ tool_name: tool, session_id: 'me', cwd: T }),
  env: { ...process.env, CLAUDE_CONFIG_DIR: home, CLAUDE_PROJECT_DIR: path.join(T, 'brain') } });
ok(JSON.parse(run(W).stdout || '{}').hookSpecificOutput?.permissionDecision === 'deny', 'the process: denied, the peer found in another project folder');
ok(run('mcp__nodes-one__read').stdout === '', 'the process: a read passes without a word');
fs.unlinkSync(DATA);
ok(run(W).stdout === '' && run(W).status === 0, 'the process: without the data file nothing is held');
fs.rmSync(T, { recursive: true, force: true });
console.log(`RESULT ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
