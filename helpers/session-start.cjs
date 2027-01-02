#!/usr/bin/env node
/**
 * session-start.cjs - start a session as one KIND, for one PROJECT, with only the areas that project needs.
 *
 * Why (operator, 2026-12-19/22, translated): "if I only call claude, the question technical or creative has to come; if
 * I start one kind directly, the question of the area, and THEN the right tools and context are loaded by themselves."
 * Only the launch can narrow what is loaded: a running session has every plugin and server already, and changed settings
 * reach it only through a resume (measured 2026-12-22, macOS). So the questions are asked here, before claude starts.
 *
 *   start [<kind>|-] [project words] [claude arguments]   asks on a terminal for what is missing, then runs claude
 *   start - --resume <name|id>                            the session as it was, with the areas added since
 *   area <name> --session <id>                            a running session needs more: what it reads now, what a resume adds
 *   switch <kind> [project] --session <id>                a running session becomes the other kind or project
 *   yes --session <id>                                    the operator said yes to this session's new project
 *   setup [--label <kind>=<name>] | --check | --off       this machine's shell and the brain's file: session-setup.cjs
 *
 * The launcher picks the session id and writes the session's record (`.claude-state/session-kind/<id>.json`); reader and
 * description of it: session-kind.cjs. All names, words and texts are data: templates/rules-instance/session-kinds.json,
 * merged with the brain's `.claude/rules/session-kinds.json`. Without the brain's file, and with any claude argument this
 * launcher does not know, claude starts exactly as without it. How to set it up: docs/session-start.md.
 *
 * No new project without a yes (operator 2026-12-22: "before setting up a new one it must always be asked, and ruled out
 * first that it is an existing or related context"): an unknown name shows the related ones first, Enter never means new.
 * Fixture: scripts/test-session-start.cjs.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { launched, readJson, stateFile, slug, fill, load, kindWord } = require('./session-kind.cjs');
const { registry, alive } = require('./session-areas.cjs');

const ROOT = () => process.env.CLAUDE_PROJECT_DIR || path.resolve(__dirname, '..', '..');
const ls = (d) => { try { return fs.readdirSync(d).filter((n) => !n.startsWith('.')); } catch (e) { return []; } };  // CHECK-OK: a folder that is not there holds no names
const norm = (s) => slug(s).replace(/-+/g, ' ').trim();
const uniq = (a) => [...new Set(a)];

// ---------- records and projects
const recordIds = (root) => ls(path.dirname(stateFile(root, 'x'))).map((f) => f.replace(/\.json$/, ''));
/** Every launched session's record, newest first. */
function sessions(root) {
  return recordIds(root).map((id) => ({ ...readJson(stateFile(root, id)), id })).filter((r) => r.launched)
    .sort((a, b) => (a.launched < b.launched ? 1 : -1));
}
function save(root, id, rec) {
  fs.mkdirSync(path.dirname(stateFile(root, id)), { recursive: true });
  fs.writeFileSync(stateFile(root, id), JSON.stringify(rec));
}
function running(root) {
  const recs = new Map(sessions(root).map((r) => [r.id, r]));
  return registry().filter((r) => alive(r.pid) && recs.has(r.sessionId)).map((r) => { const rec = recs.get(r.sessionId); return { ...rec, name: r.name || rec.name, status: r.status || '' }; });
}
/** The name other sessions reach this one by: while it runs the registry's, a `switch` renames only the record until the resume. */
function nameOf(id, root = ROOT()) {
  const reg = registry().filter((r) => r.sessionId === id);
  return (reg.find((r) => alive(r.pid)) || {}).name || launched(id, root).name || (reg[0] || {}).name || id;
}
/** id -> {id, label, words, loads, repos}: the brain's data, its ledger folders (docs/<id>/), earlier confirmed sessions. */
function projects(root, data) {
  const out = new Map();
  const add = (id, p = {}) => { if (id && !out.has(id)) out.set(id, { id, label: p.label || id, words: p.words || [], loads: p.loads, repos: p.repos || [] }); };
  for (const [id, p] of Object.entries(data.projects)) add(id, p);
  for (const l of (readJson(path.join(root, '.claude', 'rules', 'ledgers.json')) || {}).ledgers || []) add((/^docs\/(?:projects\/)?(?!projects\/)([^/]+)\//.exec(String(l)) || [])[1]);
  for (const r of sessions(root)) if (!r.isNew) add(r.topic, { label: r.label });
  return out;
}
const namesOf = (p) => uniq([p.id, p.label, ...p.words].map(norm));
const resolve = (words, all) => [...all.values()].find((p) => namesOf(p).includes(norm(words))) || null;

/** Letters apart (a swap counts one). */
function apart(a, b) {
  const d = [...Array(a.length + 1)].map((_, i) => [i, ...Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++) for (let j = 1; j <= b.length; j++) {
    d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
  }
  return d[a.length][b.length];
}
/** Projects, and folders under docs/ no list knows yet, that an unknown name could mean; nearest first, at most four. */
function related(words, all, root) {
  const said = norm(words).split(' ').filter((w) => w.length > 2);
  const near = (name) => Math.min(9, ...said.flatMap((w) => name.split(' ').filter((n) => n.length > 2).map((n) => {
    if (n.startsWith(w) || w.startsWith(n)) return 0;
    const k = apart(w, n);
    return k <= (Math.min(w.length, n.length) < 5 ? 1 : 2) ? k : 9;
  })));
  const list = [...all.values()];
  for (const f of ls(path.join(root, 'docs'))) if (!f.includes('.') && !all.has(f)) list.push({ id: f, label: f, words: [], repos: [] });
  return list.map((p) => ({ p, d: Math.min(...[...namesOf(p), ...p.repos.map(norm)].map(near)) })).filter((x) => x.d < 9)
    .sort((a, b) => a.d - b.d).slice(0, 4).map((x) => x.p);
}

// ---------- what a session loads
/** {on, off} area ids of a project and kind; null = everything, as without a launcher (no project, or none names areas). */
function areasOf(kind, topic, added, root, data) {
  const p = topic ? projects(root, data).get(topic) : data.kinds[kind].general;
  const loads = p && p.loads && (Array.isArray(p.loads) ? p.loads : p.loads[kind]);
  if (!loads) return null;
  const on = Object.keys(data.areas).filter((a) => loads.includes(a) || (added || []).includes(a));
  return { on, off: Object.keys(data.areas).filter((a) => !on.includes(a)), unknown: loads.filter((a) => !data.areas[a]) };
}
/** All an area's `off` may set, with this value only. This data file must not loosen a gate or a permission: no hooks,
 *  permissions, env or plugin list here, and never the core's own plugin, which carries the gates (review of #1209). */
const OFF = { disableClaudeAiConnectors: true };
const isCore = (plugin) => /^\s*brain-core/i.test(plugin);

/** -> {set, refused}. set = the settings that leave the off areas out of this one session; refused = what they may
 *  not name. What an area that is on also names stays. Only the areas'
 *  own names: claude adds this file's lists to those of the brain's settings files (docs, "Lists merge instead of
 *  overriding"; measured for disabledMcpjsonServers 2026-12-22, claude 2.1.356, macOS). */
function settings(split, data) {
  const pick = (ids, key) => ids.flatMap((a) => data.areas[a][key] || []);
  const out = (key) => uniq(pick(split.off, key)).filter((x) => !pick(split.on, key).includes(x));
  const s = {};
  const all = (names, v) => Object.fromEntries(names.map((n) => [n, v]));
  const plugins = out('plugins').filter((p) => !isCore(p)); const refused = out('plugins').filter(isCore);
  if (plugins.length) s.enabledPlugins = all(plugins, false);
  if (out('skills').length) s.skillOverrides = all(out('skills'), 'user-invocable-only');
  if (out('servers').length) s.disabledMcpjsonServers = out('servers');
  for (const a of split.off) for (const [k, v] of Object.entries(data.areas[a].off || {})) { if (Object.hasOwn(OFF, k) && v === OFF[k]) s[k] = v; else refused.push(k); }
  return { set: s, refused: uniq(refused) };
}
const areaLabel = (a, data) => data.areas[a].label || a;
const command = (what, id) => `node "${__filename}" ${what} --session ${id}`;

/** What only a launched session is told, next to its kind's text (session-kind.cjs gives it once). `opening` = false after
 *  a compaction: the session is in the middle of its work, what belongs to its first turn is left out. */
function context(id, rec, data, root = ROOT(), opening = true) {
  const kind = data.kinds[rec.kind]; const out = [];
  if (!rec.topic && !rec.isNew && opening) out.push(kind.general.context);
  if (rec.helps) out.push(fill(data.helper_context, { main: nameOf(rec.helps, root) }), opening ? data.helper_opening : '');
  else if (kind.helpers) out.push(data.main_context);
  if (rec.isNew) {
    const near = related(rec.topic, projects(root, data), root).map((p) => p.label).join(', ') || '-';
    out.push(fill(data.new_project_context, { word: rec.label, near, switch: command(`switch ${rec.kind} <project>`, id), yes: command('yes', id) }));
  }
  const split = areasOf(rec.kind, rec.topic, rec.loaded, root, data);  // what runs, not what is only noted for the next resume
  if (split && split.off.length) out.push(fill(data.not_loaded_context, { areas: split.off.map((a) => `${areaLabel(a, data)} (${a})`).join(', '), command: command('area <name>', id) }));
  if (kind.vision) {
    const v = data.vision; let text = '';
    try { text = fs.readFileSync(path.join(root, v.file), 'utf8'); } catch (e) { text = ''; }  // CHECK-OK: no file = no confirmed vision, the session then asks
    const has = (mark) => text.split(/\r?\n/).some((l) => l.trim().startsWith(mark) && /\d{4}-\d\d-\d\d/.test(l));
    const known = has(v.confirmed) ? v.context : has(v.later) ? v.postponed : opening ? v.missing : '';
    out.push(fill(known, { file: v.file }));
  }
  return out;
}

// ---------- the record of a new session
function makeRecord(c, root, data, live = running(root)) {
  const kind = data.kinds[c.kind]; const p = c.topic ? projects(root, data).get(c.topic) : null;
  const label = c.topic ? (p ? p.label : c.label || c.topic) : null;
  const stem = c.helps ? `${nameOf(c.helps, root)}-helper` : `${kind.session_name}-${slug(c.topic ? label : kind.general.label)}`;
  const taken = live.map((r) => r.name);
  let name = c.helps ? `${stem}-1` : stem;
  for (let n = 2; taken.includes(name); n++) name = `${stem}-${n}`;
  return { launched: new Date().toISOString(), kind: c.kind, name, ...(c.topic ? { topic: c.topic, label } : {}), ...(c.helps ? { helps: c.helps } : {}),
    ...(c.isNew ? { isNew: true } : {}), ...(p && !c.isNew ? { inbox: uniq([p.id, p.label, ...p.words, ...p.repos]) } : {}) };
}
const mainOf = (topic, data, live) => live.find((r) => data.kinds[r.kind] && data.kinds[r.kind].helpers && !r.helps && (r.topic || null) === (topic || null));

// ---------- the screens
const order = (data) => uniq([data.default_kind, ...Object.keys(data.kinds)]);  // Enter is always row 1
const BACK = Symbol('back');
const strip = (w) => w.toLowerCase().replace(/^["'(]+|["'),.:;!]+$/g, '');

/** A typed line -> {kind?, helper?, words}: a kind word counts first or last; a project's own name wins over it. */
function read(line, data, all, digits) {
  const kinds = order(data);
  let toks = line.split(/\s+/).filter((w) => w && !data.words.filler.includes(strip(w)));
  if (resolve(toks.join(' '), all)) return { words: toks.join(' ') };
  const kindOf = (w) => (digits && kinds[Number(w) - 1]) || kindWord(strip(w), data);
  const out = {};
  if (toks.length && kindOf(toks[0])) out.kind = kindOf(toks.shift());
  else if (toks.length > 1 && kindWord(strip(toks[toks.length - 1]), data)) out.kind = kindWord(strip(toks.pop()), data);
  if (toks.length && data.words.helper.includes(strip(toks[0])) && kinds.some((k) => data.kinds[k].helpers)) {
    toks = toks.slice(1); out.helper = true;
    if (!out.kind || !data.kinds[out.kind].helpers) out.kind = kinds.find((k) => data.kinds[k].helpers);
  }
  return { ...out, words: toks.join(' ') };
}
/** Typed words -> the choice they add: a known project, or a word to settle. */
function chosen(r, all, data) {
  const p = r.words && resolve(r.words, all);
  if (r.words && !p) {
    if (data.words.general.includes(norm(r.words))) return { ...(r.kind ? { kind: r.kind } : {}), ...(r.helper ? { role: 'helper' } : {}), topic: null };
    const own = Object.keys(data.kinds).find((k) => norm(data.kinds[k].general.label) === norm(r.words));
    if (own) return { kind: own, topic: null };
    if (!slug(r.words)) return null;
  }
  return { ...(r.kind ? { kind: r.kind } : {}), ...(r.helper ? { role: 'helper' } : {}),
    ...(p ? { topic: p.id } : r.words ? { word: r.words } : r.helper ? { topic: null } : {}) };
}

/** Asks for what is missing in c = {kind, topic (null = general), word (unknown), role}. ask() -> a line. */
async function dialog(c, root, data, ask, say) {
  const s = data.screens; const W = data.words; const all = projects(root, data); const live = running(root); const kinds = order(data);
  const row = (n, label, note) => say(`  ${String(n).padStart(2)}  ${note ? label.padEnd(20) + '  ' + note : label}`.replace(/\n/g, '\n' + ' '.repeat(28)));
  const seen = []; let full = false;
  const screens = {
    kind() {
      const dflt = data.default_kind; const p = c.topic ? all.get(c.topic).label : c.word;
      if (p) say('\n' + fill(s.kind_only, { project: p, default: data.kinds[dflt].label }));
      else say('\n' + s.kind + '\n');
      kinds.forEach((k, i) => row(i + 1, data.kinds[k].label, p ? '' : data.kinds[k].intro));
      if (!p) {
        say('\n' + s.pair + '\n');
        if (live.length) say(fill(s.running, { list: live.map((r) => `${r.name} (${r.status})`).join(', ') }) + '\n');
        say(fill(s.kind_ask, { example: `${kinds.length} ${[...all.values()].map((x) => x.label)[0] || 'website'}`, default: `${data.kinds[dflt].label}, ${data.kinds[dflt].general.label}` }));
      }
      return (a) => {
        if (!a) return p ? { kind: dflt } : { kind: dflt, topic: null };
        const r = read(a, data, all, true);
        return p ? r.kind && { kind: r.kind } : (r.kind || r.words) && chosen(r, all, data);
      };
    },
    project() {
      const kind = data.kinds[c.kind];
      const recent = uniq(sessions(root).map((r) => (r.isNew ? null : r.topic)).filter((t) => t && all.has(t)));
      const list = uniq([...recent, ...all.keys()]).slice(0, full ? undefined : 8);  // the last used first
      say('\n' + fill(s.project, { kind: kind.label }) + '\n');
      row(1, kind.general.label, kind.general.note);
      list.forEach((t, i) => row(i + 2, all.get(t).label));
      say('\n' + fill(s.project_ask, { default: kind.general.label }));
      return (a) => {
        if (!a) return { topic: null };
        if (W.all.includes(a)) { full = true; return {}; }
        if (/^\d+$/.test(a)) return Number(a) === 1 ? { topic: null } : list[Number(a) - 2] && { topic: list[Number(a) - 2] };
        const r = read(a, data, all, false);
        return (r.kind || r.words) && chosen(r, all, data);
      };
    },
    unknown() {
      const near = related(c.word, all, root); const word = c.word;
      say('\n' + fill(near.length ? s.unknown : s.unknown_none, { word }) + '\n');
      near.forEach((p, i) => row(i + 1, p.label));
      if (near.length) row(W.new[0], fill(s.unknown_new, { word }));
      say('\n' + fill(near.length ? s.unknown_ask : s.unknown_none_ask, { word, default: near.length ? near[0].label : '' }));
      return (a) => {
        const low = strip(a);
        if (W.new.includes(low)) return { word: null, topic: slug(word), label: word };
        if (near.length && (!a || W.yes.includes(low))) return { word: null, topic: near[0].id };
        if (/^\d+$/.test(a)) return near[Number(a) - 1] && { word: null, topic: near[Number(a) - 1].id };
        const again = a && chosen({ words: read(a, data, all, false).words || a }, all, data);
        return again && { ...again, word: again.word || null, kind: c.kind };
      };
    },
    role() {
      const main = mainOf(c.topic, data, live).name;
      say('\n' + fill(s.role, { main }) + '\n'); row(1, fill(s.role_helper, { main })); row(2, s.role_own); say('\n' + s.role_ask);
      return (a) => (!a || a === '1' || W.helper.includes(strip(a)) ? { role: 'helper' } : a === '2' && { role: 'own' });
    },
  };
  while (true) {
    const stage = !c.kind ? 'kind' : c.word ? 'unknown' : c.topic === undefined ? 'project'
      : !c.role && data.kinds[c.kind].helpers && mainOf(c.topic, data, live) ? 'role' : null;
    if (!stage) return c;
    const take = screens[stage]();
    let next;
    while (!next) {
      const a = (await ask()).trim();
      next = W.back.includes(strip(a)) ? BACK : take(a);
      if (!next) say(s.invalid);
    }
    // back = the choice as it stood at the screen before; before the first one stands the first screen itself
    if (next === BACK) c = seen.pop() || {};
    else { if (Object.keys(next).length) seen.push(c); c = { ...c, ...next }; }
  }
}

// ---------- the start
/** argv -> {args for claude, env, rec?}; asks only when ask is given. */
async function plan(argv, root, data, ask, say) {
  const typed = argv[0] === '-' ? argv.slice(1) : null;  // the words behind `claude`, from the profile's function
  argv = typed ? ['', ...typed] : [...argv];
  let c = {};
  const first = argv[0] ? kindWord(argv[0], data) : null;
  if (first) c.kind = first;
  if (first || argv[0] === '') argv.shift();
  const at = argv.findIndex((a) => a.startsWith('-'));
  const words = (at < 0 ? argv : argv.slice(0, at)).join(' '); const rest = at < 0 ? [] : argv.slice(at);
  if (!data) return { args: typed || rest, env: {} };
  const withSettings = (kind, topic, areas, id) => {
    const split = areasOf(kind, topic, areas, root, data);
    if (!split) return { split, args: [] };
    const file = path.join(root, '.claude-state', 'session-start', `${id}.json`);  // a file: no shell has to quote JSON
    fs.mkdirSync(path.dirname(file), { recursive: true });
    const { set, refused } = settings(split, data);
    if (refused.length) console.error(`session-start: an area in session-kinds.json may not switch this off, left out: ${refused.join(', ')}`);
    fs.writeFileSync(file, JSON.stringify(set));
    return { split, args: ['--settings', file] };
  };
  if (['-r', '--resume'].includes(rest[0]) && rest[1] && !rest[1].startsWith('-')) {
    const was = sessions(root).find((r) => r.id === rest[1] || r.name === rest[1]);
    if (!was || !data.kinds[was.kind]) return { args: rest, env: {} };
    const { id: _, ...rec } = was; save(root, was.id, { ...rec, loaded: rec.areas || [] });
    return { args: [...withSettings(was.kind, was.topic, was.areas, was.id).args, '--name', was.name, '--resume', was.id, ...rest.slice(2)], env: { CLAUDE_SESSION_RECORD: was.id } };
  }
  if (rest.length) return { args: [...(words ? [words] : []), ...rest], env: first ? { CLAUDE_SESSION_KIND: first } : {} };
  const all = projects(root, data);
  if (words) c = { ...c, ...chosen({ ...read(words, data, all, !c.kind), ...(c.kind ? { kind: c.kind } : {}) }, all, data) };
  if (c.role === 'helper' && !data.kinds[c.kind].helpers) c.kind = Object.keys(data.kinds).find((k) => data.kinds[k].helpers);
  if (ask) c = await dialog(c, root, data, ask, say);
  if (!c.kind) { if (!words) return { args: [], env: {} }; c.kind = data.default_kind; }
  if (c.word) c = { ...c, topic: slug(c.word), label: c.word, isNew: true };  // nobody could be asked: the session has to
  const live = running(root); const s = data.screens;
  if (c.role === 'helper') {
    const main = mainOf(c.topic, data, live);
    if (main) c.helps = main.id;
    else say(fill(s.no_main, { kind: data.kinds[c.kind].label, project: c.topic ? c.label || (all.get(c.topic) || {}).label || c.topic : data.kinds[c.kind].general.label }));
  }
  const id = require('crypto').randomUUID();
  const rec = makeRecord(c, root, data, live);
  save(root, id, rec);
  const { split, args } = withSettings(rec.kind, rec.topic, [], id);
  const names = (list) => list.map((a) => areaLabel(a, data)).join(', ') || '-';
  say(`\n${rec.name}`);
  say('  ' + (split ? fill(s.loads, { on: names(split.on) }) : s.loads_all));
  if (split && split.off.length) say('  ' + fill(s.not_loaded, { off: names(split.off) }));
  if (split && split.unknown.length) say(`  ! no such area in session-kinds.json: ${split.unknown.join(', ')}`);
  const beside = live.filter((r) => (r.topic || null) === (rec.topic || null)).map((r) => `${r.name} (${r.status})`);
  if (beside.length) say('  ' + fill(s.partner, { list: beside.join(', ') }));
  // without a first message the session sits there silent, and the person has to ask "and now?" (trial in a new brain, 2026-12-31)
  return { args: [...args, '--session-id', id, '--name', rec.name, ...(data.opening_prompt ? [data.opening_prompt] : [])], env: { CLAUDE_SESSION_RECORD: id }, rec };
}

/** The claude that cmd would take from this PATH: the first folder that has one, in it the exe before a shim. */
function winClaude(searchPath) {
  for (const d of String(searchPath || '').split(';').map((x) => x.replace(/"/g, '')).filter(Boolean)) {
    for (const ext of ['.exe', '.bat', '.cmd']) if (fs.existsSync(path.join(d, `claude${ext}`))) return path.join(d, `claude${ext}`);
  }
  return 'claude';
}
/** What spawn gets on Windows. An exe needs no shell. A .cmd runs only through cmd, which reads the line twice (its own
 *  line, then the shim's %*): each argument is quoted for the program (backslashes before a quote doubled), then every
 *  sign cmd knows, the quotes too, gets a caret for each reading. The caret before the closing % (and before a colon)
 *  leaves no variable of that name, so nothing expands. A line break in an argument cannot be passed through cmd: the
 *  start is refused, half an argument would run as if it were the whole. */
function winStart(file, args) {
  if (!/\.(cmd|bat)$/i.test(file)) return { file, args, options: {} };
  if (args.some((a) => /[\r\n]/.test(a))) return { refused: `${path.basename(file)} cannot take an argument with a line break - put it on one line` };
  const caret = (s) => s.replace(/[()[\]%!^"`<>&|;, *?]/g, '^$&');
  const quoted = args.map((a) => `"${a.replace(/(\\*)"/g, '$1$1\\"').replace(/(\\*)$/, '$1$1')}"`);
  const line = [caret(file), ...quoted.map((q) => caret(caret(q)).replace(/:/g, '^^^:'))].join(' ');
  return { file: process.env.ComSpec || 'cmd.exe', args: ['/d', '/s', '/c', `"${line}"`], options: { windowsVerbatimArguments: true } };
}

function run(args, env, root) {
  const e = { ...process.env };
  for (const k of ['CLAUDE_SESSION_KIND', 'CLAUDE_SESSION_TOPIC', 'CLAUDE_SESSION_RECORD']) delete e[k];  // a start from another session's shell inherits nothing
  const c = process.platform === 'win32' ? winStart(winClaude(process.env.PATH), args) : { file: 'claude', args, options: {} };
  if (c.refused) { console.error(`claude was not started: ${c.refused}`); process.exitCode = 2; return; }
  const child = spawn(c.file, c.args, { ...c.options, stdio: 'inherit', cwd: env.CLAUDE_SESSION_RECORD ? root : process.cwd(), env: { ...e, ...env } });
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(sig, () => { if (sig !== 'SIGINT') child.kill(sig); });  // Ctrl-C is claude's own
  child.on('error', (x) => { console.error(`claude did not start: ${x.message}`); process.exitCode = 127; });
  child.on('exit', (code, sig) => { process.exitCode = code === null ? (sig ? 1 : 0) : code; });
}

/** The arguments meant for claude itself: everything from the first option on. */
const claudeArgs = (argv) => { const a = argv[0] === '-' ? argv.slice(1) : argv; const i = a.findIndex((x) => x.startsWith('-')); return i < 0 ? [] : a.slice(i); };

/** Is this folder in a repo of its own inside the brain (the core, a worktree)? There a bare `claude` means that repo. */
function nested(root, cwd) {
  for (let d = cwd; d.startsWith(root + path.sep); d = path.dirname(d)) if (fs.existsSync(path.join(d, '.git'))) return true;
  return false;
}

async function start(argv) {
  const root = ROOT(); const data = argv[0] === '-' && nested(root, process.cwd()) ? null : load(root);
  const file = path.join(root, '.claude', 'rules', 'session-kinds.json');
  if (!data && fs.existsSync(file) && !readJson(file)) console.error(`session-start: ${file} is no readable JSON - starting claude as without it`);
  let ask = null; let rl = null; let closed = null;
  if (data && process.stdin.isTTY && process.stdout.isTTY) {
    rl = require('readline').createInterface({ input: process.stdin, output: process.stdout, prompt: '> ' });
    const lines = []; let wake = null;
    rl.on('line', (l) => { lines.push(l); if (wake) wake(); });
    rl.on('close', () => { if (closed === null) { console.log('\n' + data.screens.cancelled); process.exit(1); } });
    ask = async () => { rl.prompt(); while (!lines.length) await new Promise((r) => { wake = r; }); return lines.shift(); };
  }
  let p;
  try { p = await plan(argv, root, data, ask, ask ? (t) => console.log(t) : () => {}); } catch (e) {
    console.error(`session-start: ${e.message} - starting claude as it is`);
    p = { args: claudeArgs(argv), env: {} };
  } finally { if (rl) { closed = true; rl.close(); } }  // an open reader keeps the keyboard from claude (review of #1209)
  run(p.args, p.env, root);
}

// ---------- in a running session
/** By id: two sessions can carry one name, the command must mean this one. */
function resumeText(id, data) { return `Give the operator this hand step: leave with /exit, then in the same tab\n\n${fill(data.resume_command, { name: id })}\n\nIt is the same session with its conversation; it then has the right tools.`; }

function area(word, id, root, data) {
  const a = Object.keys(data.areas).find((k) => [k, data.areas[k].label, ...(data.areas[k].words || [])].some((n) => n && norm(n) === norm(word)));
  if (!a) return `No area "${word}". There are: ${Object.keys(data.areas).join(', ') || 'none'}`;
  const rec = launched(id, root); const split = data.kinds[rec.kind] && areasOf(rec.kind, rec.topic, rec.areas, root, data);
  if (!split) return 'This session loaded everything at its start: nothing to add.';
  const out = [];
  const where = (readJson(path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), 'plugins', 'installed_plugins.json')) || {}).plugins || {};
  for (const x of data.areas[a].plugins || []) {
    const dir = [require('./plugin-records.cjs').ownRecord(where[x], root)].filter((e) => e && e.installPath).map((e) => path.join(e.installPath, 'skills')).find((d) => fs.existsSync(d));
    if (dir) out.push(`Readable at once, as files: ${dir}/<name>/SKILL.md with ${ls(dir).join(', ')}. Tools and hooks of the plugin are missing until the session is resumed.`);
  }
  if ((data.areas[a].skills || []).length) out.push(`Skills the operator can call by name at once: ${data.areas[a].skills.map((s) => '/' + s).join(', ')}.`);
  if (split.off.includes(a)) save(root, id, { ...rec, areas: uniq([...(rec.areas || []), a]) });
  out.push(split.off.includes(a) || ((rec.areas || []).includes(a) && !(rec.loaded || []).includes(a)) ? `${areaLabel(a, data)} is noted for this session. When its tools are needed: ${resumeText(id, data)}` : `${areaLabel(a, data)} is loaded already.`);
  return out.join('\n');
}
function change(kindArg, words, id, root, data) {
  const rec = launched(id, root); const kind = kindWord(kindArg, data); const all = projects(root, data);
  if (!rec.launched || !kind) return `usage: switch <${Object.keys(data.kinds).join('|')}> [project] --session <id of a session started here>`;
  const p = words ? resolve(words, all) : null;
  if (words && !p) return `"${words}" is no known project. Related: ${related(words, all, root).map((x) => x.label).join(', ') || '-'}. Ask the operator; a new one is started from the start screens.`;
  const topic = p ? p.id : rec.topic;
  const helps = rec.helps && data.kinds[kind].helpers && topic === rec.topic ? rec.helps : undefined;  // the same project: still its main's helper
  const next = makeRecord({ kind, topic, helps, label: rec.label, isNew: !p && rec.isNew }, root, data, running(root).filter((r) => r.id !== id));
  save(root, id, { ...next, ...(rec.areas ? { areas: rec.areas } : {}), ...(rec.loaded ? { loaded: rec.loaded } : {}), ...(rec.start_id ? { start_id: rec.start_id } : {}) });  // without `context`: the next prompt gives the new kind's text
  return `This session is now ${next.name}. Build and decide nothing more in the old kind. ${resumeText(id, data)}`;
}
function confirmNew(id, root) {
  const rec = launched(id, root);
  if (!rec.isNew) return 'This session has no unconfirmed project.';
  const { isNew, ...rest } = rec;
  save(root, id, rest);
  return `"${rec.label}" is a project of this brain now.`;
}

module.exports = { sessions, projects, resolve, related, areasOf, settings, winClaude, winStart, context, makeRecord, read, dialog, plan, nameOf, area, change, confirmNew };

if (require.main === module) {
  const argv = process.argv.slice(2); const verb = argv.shift();
  const i = argv.indexOf('--session'); const id = i >= 0 ? argv.splice(i, 2)[1] : null;
  const root = ROOT();
  if (verb === 'setup') { const r = require('./session-setup.cjs').setup(root, id ? ['--session'] : argv); console.log(r.text); process.exitCode = r.code; }
  else if (verb === 'start') start(argv).catch((e) => { console.error(`session-start: ${e.message} - starting claude as it is`); run(claudeArgs(argv), {}, root); });
  else {
    const data = load(root);
    const out = !data || !id ? null : verb === 'area' ? area(argv.join(' '), id, root, data) : verb === 'switch' ? change(argv[0], argv.slice(1).join(' '), id, root, data) : verb === 'yes' ? confirmNew(id, root) : null;
    if (out === null) { console.error('usage: session-start.cjs start [<kind>|-] [project] [claude arguments] | area <name> | switch <kind> [project] | yes   (the last three with --session <id>) | setup [--check | --off]'); process.exitCode = 2; }
    else console.log(out);
  }
}
