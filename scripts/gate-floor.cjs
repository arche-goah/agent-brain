#!/usr/bin/env node
'use strict';
/**
 * gate-floor.cjs - does a changed gate still hold everything its version on the base held?
 *
 * WHY (2026-12-23, #1287 and #1291): six reads found ten commands the old gate held and the new one let pass. Every suite was
 * green and the mutation probe too: a suite knows the cases its author thought of, the probe breaks the whole gate. What was
 * missing is the old gate as the measure: random commands go to both versions, and a hold the new one lost is a finding.
 *
 * It says nothing about holes both versions have, and nothing about holds that are too many. A version that gives no answer in
 * time is counted too: a gate that times out may pass the call. A hold of the whole command that became the exact number is
 * counted as lost: a wrong number looks the same from here (#1287 had both), so somebody reads it.
 *
 * Usage: node scripts/gate-floor.cjs [<world>...] [--base REF] [--seconds N | --commands N] [--seed N] [--changed] [--transcripts DIR]
 *   world          push | merge (scripts/gate-floor-worlds.cjs); default all
 *   --base         the version to measure against (default origin/train/next)
 *   --changed      only worlds whose module, or a module it loads, differs from the base
 *   --transcripts  after the random commands, every past command of the transcripts below DIR that belongs to the world
 * Exit 0 nothing lost · 1 a hold was lost, or the new version gave no answer · 2 could not measure (that is no green): also when a
 * gate the base's own list measures is gone or renamed here, when a gate answers with something that is no answer (an object, a
 * promise), and when the base gave no answer to more than one command in 100 that no new `free` entry names.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { Worker, isMainThread, parentPort, workerData } = require('worker_threads');
const WORLDS = require('./gate-floor-worlds.cjs');
// inside a git hook or `git rebase --exec` git hands over GIT_DIR: every `git -C <temp>` would write into the real repository
for (const k of Object.keys(process.env)) if (/^GIT_/.test(k)) delete process.env[k];

/** One version of the gate, in a thread of its own: a loop that never ends is stopped from outside. */
class Side {
  constructor(root, world, limit, list) { Object.assign(this, { root, world, limit, list, worker: null }); }
  ask(job) {
    if (!this.worker) this.worker = new Worker(__filename, { workerData: { root: this.root, world: this.world, list: this.list }, resourceLimits: { maxOldGenerationSizeMb: 512 } });
    const w = this.worker;
    return new Promise((done, fail) => {
      const end = (out, stop) => { clearTimeout(timer); w.off('message', said); w.off('error', broke); if (stop) { w.on('error', () => {}); w.terminate(); this.worker = null; } done(out); };
      const said = (out) => { if (out.wrong) fail(new Error(`${this.root === path.dirname(__dirname) ? 'the changed gate' : 'the gate of the base'} ${out.wrong}: ${JSON.stringify(job.cmd)}`)); end(out); }; const broke = (e) => end({ error: `${e.name}: ${e.message}` }, true);
      const timer = setTimeout(() => end({ error: `no answer in ${this.limit / 1000} s` }, true), this.limit);
      w.on('message', said); w.on('error', broke);
      w.postMessage(job);
    });
  }
  async close() { if (this.worker) await this.worker.terminate(); }
}

function random(seed) {
  let s = seed | 0;
  const rnd = (n) => { s = (s + 0x6D2B79F5) | 0; let t = Math.imul(s ^ (s >>> 15), 1 | s); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return Math.floor((((t ^ (t >>> 14)) >>> 0) / 4294967296) * n); };
  return { rnd, pick: (a) => a[rnd(a.length)] };
}

/** One small change no world has to think of: two words joined, one doubled, dropped or cut short, two swapped, a redirect glued on. */
function bend(r, cmd) {
  const w = cmd.split(/( +)/); if (w.length < 5) return cmd;
  const i = 2 * (1 + r.rnd((w.length - 1) / 2 - 1));
  const how = r.rnd(6);
  if (how === 0) w[i + 1] = '';
  else if (how === 1) w[i] = `${w[i]} ${w[i]}`;
  else if (how === 2) w[i] = '';
  else if (how === 3) w[i] = w[i].slice(0, Math.max(1, w[i].length - 1 - r.rnd(4)));
  else if (how === 4 && w[i + 2] !== undefined) [w[i], w[i + 2]] = [w[i + 2], w[i]];
  else w[i] += '>log';
  return w.join('');
}

/** What the old version held and the new one does not. */
function lost(old, now) {
  if (old.error) return [];
  if (now.error) return old.all || old.names.length ? [now.error] : [];
  if (now.all) return [];
  const gone = old.names.filter((n) => !now.names.includes(n));
  return old.all ? [...gone, 'the hold of the whole command'] : gone;
}

/** The modules a gate loads from its own folder, itself included. */
function loads(root, file, seen = new Set()) {
  if (seen.has(file) || !fs.existsSync(path.join(root, file))) return seen;
  seen.add(file);
  for (const m of fs.readFileSync(path.join(root, file), 'utf8').matchAll(/require\(\s*['"](\.[^'"]+)['"]\s*\)/g)) {
    const f = path.posix.join(path.posix.dirname(file), m[1]); loads(root, /\.\w+$/.test(f) ? f : `${f}.cjs`, seen);
  }
  return seen;
}

function pastCommands(dir, world) {
  const found = new Map();
  const walk = (d) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) { walk(p); continue; }
      if (!p.endsWith('.jsonl')) continue;
      for (const l of fs.readFileSync(p, 'utf8').split('\n')) {
        if (!l.includes('"tool_use"') || !world.past.test(l)) continue;
        let j; try { j = JSON.parse(l); } catch (e2) { continue; }   // CHECK-OK: a line cut off by a crash
        for (const x of (j.message && Array.isArray(j.message.content) ? j.message.content : [])) {
          const cmd = x.type === 'tool_use' && x.input && x.input.command;
          if (typeof cmd === 'string' && world.past.test(cmd)) found.set(`${x.name}\0${cmd}`, { cmd, ps: x.name === 'PowerShell', dir: j.cwd });
        }
      }
    }
  };
  walk(dir);
  return [...found.values()];
}

async function main() {
  const args = process.argv.slice(2); const names = []; const opt = { base: 'origin/train/next', seconds: '30', seed: '1', limit: '8' };
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--changed') opt.changed = true;
    else if (/^--(?:base|seconds|commands|seed|transcripts|limit)$/.test(args[i]) && args[i + 1]) opt[args[i].slice(2)] = args[++i];
    else if (WORLDS[args[i]]) names.push(args[i]);
    else throw new Error(`unknown argument ${args[i]} (worlds: ${Object.keys(WORLDS).join(', ')})`);
  }
  const root = path.dirname(__dirname);
  const git = (dir, ...a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'gate-floor-')));
  const base = path.join(tmp, 'base'); let rc = 0;
  const clear = () => { try { git(root, 'worktree', 'remove', '--force', base); } catch (e) { /* never added */ } fs.rmSync(tmp, { recursive: true, force: true }); };   // CHECK-OK: only the clean-up
  for (const [sig, code] of [['SIGINT', 130], ['SIGTERM', 143]]) process.on(sig, () => { clear(); process.exit(code); });
  try {
    git(root, 'worktree', 'add', '-q', '--detach', base, opt.base);
    // the base's own list says what must be measured: this one may have lost an entry or point it at another file
    const listed = path.join(base, 'scripts/gate-floor-worlds.cjs'); const was = fs.existsSync(listed) ? require(listed) : {};
    const all = names.length ? names : [...new Set([...Object.keys(was), ...Object.keys(WORLDS)])];
    if (!all.length) throw new Error('scripts/gate-floor-worlds.cjs names no gate');
    for (const name of all) {
      const world = WORLDS[name];
      if (was[name] && (!world || world.file !== was[name].file)) { console.log(`${name}: not measured: the base measures ${was[name].file}, here ${world ? `the entry names ${world.file}` : 'the entry is gone'}`); rc = 2; continue; }
      if (!fs.existsSync(path.join(base, world.file))) { console.log(`${name}: ${world.file} is new, there is no floor yet`); continue; }
      if (opt.changed) {
        const files = new Set(['scripts/gate-floor-worlds.cjs', ...loads(root, world.file), ...loads(base, world.file)]);
        const read = (d, f) => { try { return fs.readFileSync(path.join(d, f), 'utf8'); } catch (e) { return null; } };   // CHECK-OK: missing on one side = changed
        if ([...files].every((f) => read(root, f) === read(base, f))) { console.log(`${name}: unchanged`); continue; }
      }
      rc = Math.max(rc, await measure(name, world, { root, base, tmp, opt, git, was: was[name], listed }));
    }
  } finally {
    clear();
  }
  return rc;
}

async function measure(name, world, { root, base, tmp, opt, git, was, listed }) {
  for (const [rx, why] of world.free) {
    if (!(rx instanceof RegExp) || rx.test('')) throw new Error(`free entry ${rx} of ${name} fits every command: name the form`);
    if (!/\S\s+\S/.test(why || '')) throw new Error(`free entry ${rx} of ${name} has no reason`);
  }
  // an entry the base's list has too would let go a new loss that no diff of the list shows. It is no error, only due to go.
  const known = (rx) => Boolean(was) && was.free.some(([x]) => String(x) === String(rx));
  for (const [rx] of world.free) if (known(rx)) console.log(`${name}: free entry ${rx} is on the base already, lets nothing go here`);
  world = { ...world, free: world.free.filter(([rx]) => !known(rx)) };
  const dir = path.join(tmp, name).split(path.sep).join('/'); fs.mkdirSync(dir);
  world.prepare(dir, (...a) => git(dir, '-c', 'user.name=t', '-c', 'user.email=t@example.org', '-c', 'core.hooksPath=/dev/null', ...a));
  Object.assign(process.env, (was || world).env(dir));
  const limit = Number(opt.limit) * 1000;
  // both are asked the way the base's list says: a list that calls everything held would hide every loss
  const [old, now] = [base, root].map((r) => new Side(r, name, limit, was && listed));
  const n = { commands: 0, held: 0, free: 0, noOld: 0, read: 0, kept: 0 }; const found = new Map(); const used = new Map();
  // Let go on purpose? Each call of the line is asked alone: the ones lost alone must all have a free form, and the base must hold
  // none of the others - else the line had a hold of its own that is gone. A line whose calls hang together is never let go: a
  // clone and the push in it, a variable, a line continuation, a sign in quotes. Cut apart, the piece that was lost is held by
  // neither version (deep read of #1291).
  const allowed = async (job) => {
    let form = null;
    const line = job.cmd.replace(/^cd \S+ && /, '');
    if (/\bclone\b|\bworktree\s+add\b|[$`\\]/.test(line) || (line.match(/'[^']*'|"[^"]*"/g) || []).some((x) => /[;|&\n]/.test(x))) return null;
    for (const cmd of world.free.length ? job.cmd.split(/\n|;|\|+|(?<![<>])&+/).filter((x) => x.trim()) : []) {
      const [a, b] = await Promise.all([old.ask({ ...job, cmd }), now.ask({ ...job, cmd })]);
      if (a.error || b.error) return null;
      if (!a.all && !a.names.length) continue;
      form = lost(a, b).length && world.free.find(([rx]) => rx.test(cmd));
      if (!form) return null;
    }
    return form;
  };
  const note = (form, job) => { if (!used.has(form)) used.set(form, []); used.get(form).push(job.cmd.split(dir).join('<clone>')); };
  const both = async (job) => {
    const [a, b] = await Promise.all([old.ask(job), now.ask(job)]);
    // a base that crashes says nothing about the line: somebody has read it when a new entry names it and the new version answers
    const form = a.error && !b.error && world.free.find(([rx]) => rx.test(job.cmd));
    if (form) { n.commands++; n.read++; if (b.all || b.names.length) n.kept++; note(form, job); return; }
    n.commands++; if (a.error) n.noOld++; else if (a.all || a.names.length) n.held++;
    const gone = lost(a, b); if (!gone.length) return;
    const free = !b.error && await allowed(job);
    if (free) { n.free++; note(free, job); return; }
    const kind = gone.join(', '); if (!found.has(kind)) found.set(kind, []);
    found.get(kind).push(job.cmd.split(dir).join('<clone>'));
  };
  const r = random(Number(opt.seed)); const until = Date.now() + Number(opt.seconds) * 1000;
  while (opt.commands ? n.commands < Number(opt.commands) : Date.now() < until) { const job = world.line(r, dir); if (r.rnd(3) === 0) job.cmd = bend(r, job.cmd); await both({ ...job, dir }); }
  const random_ = { ...n };
  if (opt.transcripts) for (const job of pastCommands(opt.transcripts, world)) await both({ ...job, cmd: world.stand(job.cmd, dir), dir });
  await old.close(); await now.close();
  const count = [...found.values()].reduce((a, x) => a + x.length, 0);
  console.log(`${name}: ${random_.commands} random commands${opt.transcripts ? ` and ${n.commands - random_.commands} past ones` : ''}, ${random_.held}${opt.transcripts ? ` and ${n.held - random_.held}` : ''} held by the base, ${count} lost`
    + `${n.free ? `, ${n.free} let go on purpose` : ''}${n.read ? `, ${n.read} without an answer of the base but named by an entry (${n.kept} of them held now)` : ''}${n.noOld ? `, ${n.noOld} without an answer of the base` : ''} (seed ${opt.seed})`);
  for (const [kind, cmds] of [...found].slice(0, 6)) {
    console.log(`  LOST ${kind} - ${cmds.length}x, the shortest:`);
    for (const c of cmds.sort((a, b) => a.length - b.length).slice(0, 2)) console.log(`    ${JSON.stringify(c)}`);
  }
  for (const f of world.free) {
    if (!used.has(f)) { console.log(`  free entry ${f[0]} let nothing go: when the base has the change, take it out`); continue; }
    const cmds = used.get(f).sort((a, b) => a.length - b.length);
    console.log(`  FREE ${f[0]} (${f[1]}) - ${cmds.length}x, the shortest and the longest:`);
    for (const c of new Set([cmds[0], cmds[cmds.length - 1]])) console.log(`    ${JSON.stringify(c)}`);
  }
  if (count) return 1;
  // asked for past commands and found none: a wrong folder is no pass (review of #1310)
  if (opt.transcripts && n.commands === random_.commands) { console.log(`${name}: NOT compared with past commands - ${opt.transcripts} holds none of this world`); return 2; }
  // a line the base crashed on counts only where the new version holds it: a repair that holds nothing is no floor
  if (random_.held + random_.kept < 20) { console.log(`  not measured: the base held ${random_.held} of the random commands${random_.read ? ` and the new version ${random_.kept} of those the base crashed on` : ''}, that is no floor`); return 2; }
  // the random and the past commands each for themselves, or many of the one hide the other
  for (const [part, noOld, of] of [['random', random_.noOld, random_.commands], ['past', n.noOld - random_.noOld, n.commands - random_.commands]]) {
    if (noOld * 100 > of) { console.log(`  not measured: the base gave no answer to ${noOld} of ${of} ${part} commands, more than one in 100`); return 2; }
  }
  return 0;
}

if (!isMainThread) {
  console.error = () => {}; console.log = () => {};
  // the clone does not change while it is measured, so each git call is asked once: 30 commands a second without this, hundreds with it
  const cp = require('child_process'); const seen = new Map();
  for (const fn of ['execFileSync', 'spawnSync']) {
    const real = cp[fn];
    cp[fn] = (...a) => {
      const key = JSON.stringify([fn, a, process.cwd()]);
      if (!seen.has(key)) { try { seen.set(key, { out: real(...a) }); } catch (e) { if (e.code === 'ETIMEDOUT') throw e; seen.set(key, { e }); } }   // a slow git is asked again
      const r = seen.get(key); if (r.e) throw r.e; return r.out;
    };
  }
  const world = (workerData.list ? require(workerData.list) : WORLDS)[workerData.world];
  const mod = require(path.join(workerData.root, world.file));
  parentPort.on('message', (job) => {
    let out; try { out = world.held(mod, job); } catch (e) { out = { error: `${e.name}: ${e.message}` }; }
    parentPort.postMessage(out);
  });
} else main().then((rc) => process.exit(rc), (e) => { console.error(`gate-floor: not measured: ${e.message}`); process.exit(2); });
