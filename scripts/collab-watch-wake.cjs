#!/usr/bin/env node
/**
 * collab-watch-wake.cjs - which events of the collaboration watch wake a session. scripts/collab-watch.sh puts its own
 * output through this filter when the instance's collab-watch.json carries a `wake_filter`; events.log keeps every line.
 *
 * WHY (measured on the macOS instance): 1778 watch notifications in 7 days over 50 sessions were the largest single
 * source of wake-ups. As a local alpha 2026-12-12 to 2026-12-23: of 3452 events 1996 did not wake - 793 the instance's
 * own comments, PRs and pushes, 801 session chatter and recovery notes, 402 told later together.
 *
 *   dropped  a line matching `drop`; this instance's own comment or PR (its instance key in the body); a push made from
 *            a clone on this machine (reflog "update by push" under `clone_roots` / `extra_clones`)
 *   held     a line matching `hold` waits up to `hold_s` seconds and leaves with the next line that wakes, in order
 *   passed   everything else, at once. A lookup that fails passes its line: unsure is told, never swallowed.
 *
 *   node collab-watch-wake.cjs <collab-watch.json> <instance root>                 filter stdin
 *   node collab-watch-wake.cjs <collab-watch.json> <instance root> --replay <log>  counts per decision
 */
'use strict';
const fs = require('fs');
const path = require('path');
const os = require('os');
const readline = require('readline');
const { execFileSync } = require('child_process');
const { keyFor, selfId } = require('../helpers/instance-key-gate.cjs');

const CONTINUATION = /^(\s|- |\+ |\()/;   // further lines of the event before

/** Settings of one instance; `errors` names what could not be read, the filter then lets more through, never less. */
function settings(config, root) {
  const errors = [];
  let data = {};
  try { data = JSON.parse(fs.readFileSync(config, 'utf8').replace(/^\uFEFF/, '')); } catch (e) { errors.push(`${config}: ${e.message}`); }
  const w = data.wake_filter || {};
  const id = selfId(root);
  if (!id) errors.push('no id of this instance (env SHARED_MEMORY_SELF in .claude/settings.json), own events cannot be told apart');
  const selves = (data.parties || []).filter((p) => p.kind === 'self');
  const login = (selves.find((p) => p.id === id) || selves[0] || {}).github || '';
  if (id && !login && !errors.length) errors.push(`no party of kind self with its github account in ${config}, own events cannot be told apart`);
  const rx = (list) => (list || []).flatMap((r) => {
    try { return [new RegExp(r)]; } catch (e) { errors.push(`pattern ${r}: ${e.message}`); return []; }
  });
  return { key: keyFor(id), login,
    holdMs: (Number(w.hold_s) || 0) * 1000, drop: rx(w.drop), hold: rx(w.hold), root,
    clones: (w.clone_roots || []).map((p) => p.replace(/^~(?=[\\/]|$)/, () => os.homedir())), extra: w.extra_clones || {}, errors };
}

const gh = (args) => execFileSync('gh', args, { encoding: 'utf8', timeout: 20000, stdio: ['ignore', 'pipe', 'ignore'] });

function gitDir(clone) {
  const g = path.join(clone, '.git');
  if (fs.statSync(g).isDirectory()) return g;
  return path.resolve(clone, fs.readFileSync(g, 'utf8').replace(/^gitdir:\s*/, '').trim());
}

/** Was `sha` pushed from a clone of `repo` on this machine? */
function pushedHere(repo, sha, cfg) {
  const name = repo.split('/')[1];
  const clones = cfg.clones.map((r) => path.join(r, name));
  if (cfg.extra[repo]) clones.push(path.resolve(cfg.root, cfg.extra[repo]));
  const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).some((e) => {
    const p = path.join(d, e.name);
    if (e.isDirectory()) return walk(p);
    return fs.readFileSync(p, 'utf8').split(/\r?\n/).some((l) => (l.split(' ')[1] || '').startsWith(sha) && l.endsWith('\tupdate by push'));
  });
  return clones.some((c) => { try { return walk(path.join(gitDir(c), 'logs', 'refs', 'remotes', 'origin')); } catch (e) { return false; } });
}

/** Why this line is this instance's own event, or null. */
function own(line, cfg, lookup = gh) {
  if (!cfg.key || !cfg.login) return null;
  const mark = `<!-- instance-key: ${cfg.key} -->`;
  const has = (api) => { try { return lookup(['api', api, '--jq', '.body']).includes(mark); } catch (e) { return false; } };
  let m = /^COMMENT (\S+) (\S+) \[([^\]]+)\] \S+ :: (.*)$/.exec(line);
  if (m) {
    const [, repo, url, login, body] = m;
    if (login !== cfg.login) return null;
    if (body.startsWith(mark)) return 'own comment';
    let api = null, u;
    if ((u = /#issuecomment-(\d+)/.exec(url))) api = `repos/${repo}/issues/comments/${u[1]}`;
    else if ((u = /#discussion_r(\d+)/.exec(url))) api = `repos/${repo}/pulls/comments/${u[1]}`;
    else if ((u = /\/pull\/(\d+)#pullrequestreview-(\d+)/.exec(url))) api = `repos/${repo}/pulls/${u[1]}/reviews/${u[2]}`;
    return api && has(api) ? 'own comment' : null;
  }
  m = /^PUSH (\S+) #\d+: .*\(new head ([0-9a-f]{7,40}), /.exec(line);
  if (m) return pushedHere(m[1], m[2], cfg) ? 'own push' : null;
  m = /^PR (\S+) #(\d+): .*\(([^()]+)\)/.exec(line);
  return m && m[3] === cfg.login && has(`repos/${m[1]}/pulls/${m[2]}`) ? 'own PR' : null;
}

const RANK = { drop: 0, hold: 1, pass: 2 };

/** Line filter with a hold buffer. `write` gets what wakes; returns {push, flush, counts}. */
function filter(cfg, write, lookup) {
  let held = [], timer = null, last = 'pass', burst = 'drop', at = 0;
  const counts = {};
  const flush = () => {
    if (timer) { clearTimeout(timer); timer = null; }
    if (held.length) { write(held.join('\n') + '\n'); held = []; }
  };
  const push = (line) => {
    let how = last;
    if (line.startsWith('BATCH: ')) how = burst;   // speaks for the lines before it: a burst that wakes nobody stays silent
    else if (!CONTINUATION.test(line)) {
      const mine = own(line, cfg, lookup);
      how = mine || cfg.drop.some((r) => r.test(line)) ? 'drop' : cfg.hold.some((r) => r.test(line)) ? 'hold' : 'pass';
      counts[mine || how] = (counts[mine || how] || 0) + 1;
      if (Date.now() - at > 30000) burst = 'drop';   // longer than one lookup may take
      at = Date.now();
      if (RANK[how] > RANK[burst]) burst = how;
      last = how;
    }
    if (how === 'drop') return;
    held.push(line);
    if (how === 'hold' && cfg.holdMs > 0) { if (!timer) timer = setTimeout(flush, cfg.holdMs); } else flush();
  };
  return { push, flush, counts };
}

function main([config, root, mode, log]) {
  const cfg = settings(config, root);
  if (mode === '--replay') {
    const f = filter({ ...cfg, holdMs: 0 }, () => {});
    for (const l of fs.readFileSync(log, 'utf8').split(/\r?\n/)) if (l) f.push(l);
    console.log(JSON.stringify(f.counts));
    return;
  }
  process.stdout.on('error', () => process.exit(0));   // the reader is gone
  for (const e of cfg.errors) console.log(`ERROR: wake filter: ${e} - more lines pass than intended`);
  const f = filter(cfg, (s) => process.stdout.write(s));
  const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  rl.on('line', f.push);
  rl.on('close', f.flush);
  for (const s of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(s, () => { f.flush(); process.exit(0); });
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { settings, filter, own, pushedHere };
