#!/usr/bin/env node
/**
 * session-kind.cjs - a session has two axes, fixed for its whole run: its KIND (built in: creative | technical) and
 * its TOPIC (instance data, no topic built in).
 *
 * Why (operator, 2026-12-05/07, translated): the kind of a session should be decided at its start, within a second or
 * two, and stay fixed: either the session is launched through a shortcut that names the kind (a shell wrapper sets
 * CLAUDE_SESSION_KIND, optionally CLAUDE_SESSION_TOPIC), or the FIRST question of the session is "technical or
 * creative?", then the topic, asked within that kind. No topic is the normal case: which topics exist, and whether
 * one is preselected, is each instance's data - "it must be general enough that nobody is pushed in a direction that
 * does not fit them". The kinds are defined once, generically: creative = the subject is the EFFECT (what a person
 * perceives), technical = the subject is the FUNCTION (build, measure, operate); both share one handover loop.
 *
 * Data: core defaults `templates/rules-instance/session-kinds.json`, merged with the brain's
 * `.claude/rules/session-kinds.json`. Without the brain's file, or with `"off": true` in it, this helper only leads through
 * the set-up (session-setup.cjs, once, at a first prompt). Merge per kind: `words`, `start_files` and `topics` are joined (instance after core), `context`
 * is APPENDED to the core text, `label`/`summary` are replaced; a kind only the instance names is added. Top level:
 * `shared_context` appended; `ask`, `kind_header`, `topic_header` replaced. Kind words of other languages are data
 * (CONVENTIONS §3): the engine knows only the English labels.
 *
 * Sources, first one wins, never changed later in the session:
 *   kind  - env CLAUDE_SESSION_KIND (matched against a kind's name, label, words) · the FIRST answer to the question
 *           headed `kind_header` in the session's own transcript (harness-written toolUseResult, never AI text)
 *   topic - env CLAUDE_SESSION_TOPIC · the FIRST answer to the question headed `topic_header` (a few words, no question)
 *   Both answers are read with `ask: false` too: a brain whose own start question carries the kind or the topic points
 *   the headers at it and turns asking off, so one start never asks the same thing twice (2026-12-12: the topic was
 *   asked by this helper and by a brain's mode question in one start).
 *
 *   prompt                       UserPromptSubmit hook (plugin hooks): at the session's first operator prompt asks for
 *                                what is unknown (kind first, then topic); once the kind is known gives its context
 *                                and its start files ONCE per session (state .claude-state/session-kind/<id>.json);
 *                                a session started without the launcher also gets its name then, once, unless it has one
 *   show --transcript <p>        {kind, kind_source, label, topic, topic_source} as JSON (a status line reads it)
 *   tag --transcript <p>         "<label>: <topic>", without one its general label / "<label>" / "" - for a status line. The core's own (statusline.cjs)
 *                                calls state() and tag(), in the kind's `color` ("r;g;b"); `"statusline": false` = off
 *   context --transcript <p>     what the prompt hook would give once (asked in the same turn as the questions)
 *   again                        SessionStart hook (`compact`, `clear`): a LAUNCHED session gets its context again; after
 *                                /clear the new id first takes over the record of the session before
 *
 * A LAUNCHED session (helpers/session-start.cjs, 2026-12-22) has a record before it starts: the same state file with
 * {launched, kind, topic, label, name, helps, isNew, areas, inbox}. The record wins over every other source, nothing is
 * asked, and the context also says what a helper is, which areas are not loaded, that an unknown project needs a yes and
 * whether a confirmed vision exists. After /clear the session has a new id: the `again` hook copies the record named by the
 * launcher's CLAUDE_SESSION_RECORD. Only that hook reads the variable: a `claude` started from the session's own shell
 * inherits it and is not that session. The launcher takes no CLAUDE_SESSION_KIND from outside (a start from another session's
 * shell would carry that one's kind); there the kind is a word: `start creative`. Without a record this helper does what it did before.
 * Fails silent: any error, no data, a peer message, a notification or a scheduled prompt = no output.
 * Fixture: scripts/test-session-kind.sh.
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = () => process.env.CLAUDE_PROJECT_DIR || process.cwd();
const TEMPLATE = path.join(__dirname, '..', 'templates', 'rules-instance', 'session-kinds.json');

function readJson(p) { try { return JSON.parse(fs.readFileSync(p, 'utf8').replace(/^\uFEFF/, '')); } catch (e) { return null; } }  // CHECK-OK: a missing or broken kinds file means the opt-in is off: the hook only adds context and decides nothing
const arr = (v) => (Array.isArray(v) ? v : []);
const uniq = (a) => [...new Set(a)];
const fill = (s, v) => String(s || '').replace(/\{(\w+)\}/g, (m, k) => (v[k] !== undefined ? v[k] : m));
/** core text + the brain's addition; a verbatim copy of the template, also of an older and shorter one, adds nothing */
const joined = (c, i) => [c, !(c && i && c.includes(i)) && i].filter(Boolean).join(' ');

const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
const words = (v) => (typeof v === 'string' ? [v] : arr(v));  // "words": "web" is one word, not three letters
/** The entries of `projects` / `areas` in the shape every reader counts on; what is no entry is left out. */
function entries(v, lists) {
  const out = {};
  for (const [k, e] of Object.entries(obj(v) || {})) {
    if (!obj(e)) continue;
    out[k] = { ...e };
    for (const l of lists) if (e[l] !== undefined) out[k][l] = words(e[l]);
  }
  return out;
}
/** `loads`: a list, or one list per kind. */
function withLoads(ps) {
  for (const p of Object.values(ps)) if (p.loads !== undefined) p.loads = obj(p.loads) ? Object.fromEntries(Object.entries(p.loads).map(([k, v]) => [k, words(v)])) : words(p.loads);
  return ps;
}

/** Core defaults merged with the brain's data; null when the brain has no file (opt-in). */
function load(root = ROOT()) {
  const inst = readJson(path.join(root, '.claude', 'rules', 'session-kinds.json'));
  if (!inst || typeof inst !== 'object' || inst.off === true) return null;
  const core = readJson(TEMPLATE) || {};
  const kinds = {};
  const ck = core.kinds || {}; const ik = inst.kinds || {};
  for (const name of uniq([...Object.keys(ck), ...Object.keys(ik)])) {
    if (name.startsWith('_')) continue;
    const c = ck[name] || {}; const i = ik[name] || {};
    kinds[name] = {
      label: i.label || c.label || name,
      color: i.color || c.color || '',
      summary: i.summary || c.summary || '',
      words: uniq([...arr(c.words), ...arr(i.words)].map((w) => String(w).toLowerCase())),
      context: joined(c.context, i.context),
      intro: i.intro || c.intro || '',
      session_name: i.session_name || c.session_name || slug(i.label || c.label || name),
      general: { label: 'General', note: '', ...c.general, ...i.general },
      helpers: i.helpers !== undefined ? i.helpers : !!c.helpers,
      vision: i.vision !== undefined ? i.vision : !!c.vision,
      start_files: uniq([...arr(c.start_files), ...arr(i.start_files)]),
      topics: uniq([...arr(c.topics), ...arr(i.topics)]),
    };
  }
  const pick = (k, d) => (inst[k] !== undefined ? inst[k] : core[k] !== undefined ? core[k] : d);
  return {
    ask: pick('ask', true) !== false,
    statusline: pick('statusline', true) !== false,
    kind_header: pick('kind_header', 'Session kind'),
    topic_header: pick('topic_header', 'Topic'),
    shared_context: joined(core.shared_context, inst.shared_context),
    kinds,
    opening_prompt: String(pick('opening_prompt', '')).replace(/^[\s-]+/, '').trim(),  // a first message, never an option of claude
    default_kind: kinds[pick('default_kind')] ? pick('default_kind') : Object.keys(kinds)[0],
    areas: entries(pick('areas', {}), ['plugins', 'servers', 'skills', 'words']), projects: withLoads(entries(pick('projects', {}), ['words', 'repos'])), resume_command: pick('resume_command', ''),
    helper_label: String(pick('helper_label', 'helper')), helper_context: pick('helper_context', ''), helper_opening: pick('helper_opening', ''), main_context: pick('main_context', ''),
    new_project_context: pick('new_project_context', ''), not_loaded_context: pick('not_loaded_context', ''),
    vision: { ...core.vision, ...inst.vision },
    screens: { ...core.screens, ...inst.screens },
    words: Object.fromEntries(Object.keys({ ...core.words, ...inst.words }).map((k) => [k, uniq([...arr((core.words || {})[k]), ...arr((inst.words || {})[k])].map((w) => String(w).toLowerCase()))])),
  };
}

/** A word -> a kind name (its name, label or one of its words, at the start of the text), else null. */
function kindWord(s, data) {
  const w = String(s || '').trim().toLowerCase().replace(/\((recommended)\)/g, ' ').trim();
  if (!w || !data) return null;
  for (const [name, k] of Object.entries(data.kinds)) {
    for (const cand of [name, k.label, ...k.words]) {
      const c = String(cand || '').toLowerCase();
      if (c && (w === c || w.startsWith(c + ' ') || w.startsWith(c + ':') || w.startsWith(c + ','))) return name;
    }
  }
  return null;
}

function records(tp) {
  let raw = '';
  try { raw = fs.readFileSync(tp, 'utf8'); } catch (e) { return []; }  // CHECK-OK: an unreadable transcript gives no earlier answer; the kind is then asked again, nothing is allowed
  const out = [];
  for (const l of raw.split('\n')) { if (!l.trim()) continue; try { out.push(JSON.parse(l)); } catch (e) { /* skip */ } }  // CHECK-OK: a torn transcript line is skipped; the hook only reads earlier answers and decides nothing
  return out;
}
/** Answers to questions with this header, in transcript order (only harness-written toolUseResult, own session). */
function answers(recs, hdr) {
  const out = [];
  for (const r of recs) {
    const u = r && r.type === 'user' && !r.isSidechain && r.toolUseResult;
    if (!u || !Array.isArray(u.questions) || !u.answers) continue;
    for (const q of u.questions) if (q && q.header === hdr && typeof u.answers[q.question] === 'string') out.push(u.answers[q.question]);
  }
  return out;
}
function asked(recs, hdr) {
  return recs.some((r) => r && !r.isSidechain && r.message && r.message.role === 'assistant' && Array.isArray(r.message.content)
    && r.message.content.some((b) => b && b.type === 'tool_use' && b.name === 'AskUserQuestion'
      && arr(b.input && b.input.questions).some((q) => q && q.header === hdr)));
}
/** A topic is a few words, never a sentence or a question (a free sentence typed into the field is no choice). */
function topicWords(a) {
  const s = String(a || '').replace(/\((recommended)\)/gi, ' ').replace(/\s+/g, ' ').trim();
  if (!s || /\?/.test(s) || s.split(' ').length > 6) return null;
  return s;
}

/** The launcher's record of a session, else {}. */
function launched(sid, root = ROOT()) {
  const own = readJson(stateFile(root, sid));
  return own && own.launched ? own : {};
}
/** After /clear (a new id, the launcher's env stays): the newest record of this start, for the new id. The env names the
 *  first id for good, so a second /clear would lose what `switch`, `area` and `yes` wrote since the first one. */
function inherited(root = ROOT()) {
  const start = process.env.CLAUDE_SESSION_RECORD;
  if (!start) return {};
  const dir = path.dirname(stateFile(root, 'x'));
  let files = []; try { files = fs.readdirSync(dir); } catch (e) { files = []; }  // CHECK-OK: no folder = no record, the session then goes on without one
  const from = [launched(start, root), ...files.map((f) => readJson(path.join(dir, f))).filter((r) => r && r.launched && r.start_id === start)]
    .filter((r) => r.launched).sort((a, b) => (a.launched < b.launched ? 1 : -1))[0];
  if (!from) return {};
  const { context, files: given, ...rest } = from;
  return { ...rest, start_id: start, launched: new Date().toISOString() };  // the newer of the two is the one a resume by name means
}
const sidOf = (tp, id) => String(path.basename(tp || '', '.jsonl') || id || 'unknown');

function state(tp, data, recs = null, root = ROOT()) {
  const rec = launched(sidOf(tp), root);
  if (data.kinds[rec.kind]) return { kind: rec.kind, kind_source: 'record', label: data.kinds[rec.kind].label, topic: rec.topic ? rec.label || rec.topic : null, topic_source: rec.topic ? 'record' : 'none', ...(rec.topic ? {} : { general: data.kinds[rec.kind].general.label }), ...(rec.helps ? { helper: data.helper_label } : {}) };
  recs = recs || records(tp);
  let kind = null; let kindSource = 'none';
  const env = kindWord(process.env.CLAUDE_SESSION_KIND, data);
  if (env) { kind = env; kindSource = 'env'; } else {
    for (const a of answers(recs, data.kind_header)) { const k = kindWord(a, data); if (k) { kind = k; kindSource = 'answer'; break; } }
  }
  let topic = null; let topicSource = 'none';
  const envT = topicWords(process.env.CLAUDE_SESSION_TOPIC);
  if (envT) { topic = envT; topicSource = 'env'; } else {
    for (const a of answers(recs, data.topic_header)) { const t = topicWords(a); if (t) { topic = t; topicSource = 'answer'; break; } }
  }
  return { kind, kind_source: kindSource, label: kind ? data.kinds[kind].label : null, topic, topic_source: topicSource };
}

const slug = (s) => String(s || '').toLowerCase().replace(/[^\p{L}\p{N}-]+/gu, '-').replace(/^-|-$/g, '');

/** The kind's start files as ONE line - pointers, never the content. `{topic}` in a pattern = a file in that folder
 *  whose name holds the topic; a missing one is named, so the topic gets its file. Waits while the topic is unknown. */
function startFiles(kind, topic, data, root = ROOT(), general = false) {
  const pats = data.kinds[kind].start_files.filter((p) => !general || !p.includes('{topic}'));
  const [id, p] = Object.entries(data.projects).find(([k, v]) => k === topic || v.label === topic) || [];
  const names = uniq([topic, id, ...arr(p && p.words)].map(slug)).filter(Boolean);
  const found = []; const missing = [];
  for (const p of pats) {
    if (!p.includes('{topic}')) { if (fs.existsSync(path.join(root, p))) found.push(p); else missing.push(p); continue; }
    const t = slug(topic);
    if (!t) return null; // not yet: the topic decides this file
    const dir = path.dirname(p);
    let files = []; try { files = fs.readdirSync(path.join(root, dir)); } catch (e) { files = []; }
    const hit = files.filter((n) => !n.startsWith('.') && names.some((x) => slug(n).includes(x))).sort();
    if (hit.length) found.push(...hit.map((n) => `${dir}/${n}`)); else missing.push(`${dir}/ (no file for topic "${topic}")`);
  }
  if (!found.length && !missing.length) return '';
  return `Start files of this ${data.kinds[kind].label.toLowerCase()} session, read first: ${found.join(', ') || '-'}` +
    (missing.length ? `; missing: ${missing.join(', ')}` : '') + '.';
}

function question(st, data) {
  const kinds = Object.entries(data.kinds);
  const topicsOf = (name) => data.kinds[name].topics;
  const topicLine = (name) => (topicsOf(name).length ? `options ${topicsOf(name).map((t) => `"${t}"`).join(', ')}, plus a free answer`
    : 'a free answer (this kind lists no topics)');
  const topicQ = (forKind) => `a question headed "${data.topic_header}": "What is the topic?" - ` + (forKind
    ? `${topicLine(forKind)}.`
    : `options by the answered kind: ${kinds.map(([n, k]) => `${k.label}: ${topicLine(n)}`).join('; ')}.`);
  if (!st.kind) {
    return `SESSION KIND: this is the session's first prompt and its kind is not set. Before any other work, ask through ` +
      `AskUserQuestion, FIRST and alone, a question headed "${data.kind_header}": "Which kind of session is this?" with ` +
      `exactly these options, in this order, none marked as recommended: ${kinds.map(([, k]) => `"${k.label}" (${k.summary})`).join(' · ')}. ` +
      `The kind stays for the whole session. ` + (st.topic ? `The topic is already set: "${st.topic}".` : `After the answer, ask ${topicQ(null)}`) +
      ` Then go on with the prompt.`;
  }
  if (!st.topic) {
    return `SESSION TOPIC: the session's kind is ${st.label}, its topic is not set. Before any other work, ask through ` +
      `AskUserQuestion ${topicQ(st.kind)} Then go on with the prompt.`;
  }
  return '';
}

function stateFile(root, sid) { return path.join(root, '.claude-state', 'session-kind', `${sid.replace(/[^\w.-]/g, '_')}.json`); }

/** No operator message in the transcript yet. A full read: callers ask it last. */
function firstPrompt(tp) {
  try { return require('./autonomous-idle-gate.cjs').operatorMessages(tp).filter((m) => !m.ans).length === 0; } catch (e) { return records(tp).length === 0; }  // CHECK-OK: without the reader an empty transcript is the first prompt; it only asks a question
}

/** The UserPromptSubmit output text ('' = nothing to say). */
function onPrompt(input, root = ROOT()) {
  let lead = ''; try { lead = require('./session-setup.cjs').offer(input, root); } catch (e) { lead = ''; }  // CHECK-OK: the set-up is an offer; the session goes on without it and the next one brings it again
  const { text = '', title = '' } = ofKind(input, root); const all = [text, lead].filter(Boolean).join('\n');
  return title ? JSON.stringify({ hookSpecificOutput: { hookEventName: 'UserPromptSubmit', sessionTitle: title, ...(all ? { additionalContext: all } : {}) } }) : all;
}
/** {text, title} of the session's kind; {} = nothing. */
function ofKind(input, root) {
  const data = load(root);
  if (!data) return {};
  const tp = input.transcript_path || '';
  // Nothing to ask and everything given: no look into the transcript. It was read in full at every prompt of a session
  // that had its context since the first one (2.7 s at 177 MB on a calm machine, 19 cancelled runs at the 5 s limit in
  // 14 days; measured 2026-12-21, macOS instance).
  const sid = sidOf(tp, input.session_id);
  const given = readJson(stateFile(root, sid)) || {};
  const own = !!data.kinds[launched(sid, root).kind];
  const named = own || given.title || !!input.session_title || hasName(sid);
  if (given.context && given.files && named) return {};
  const recs = own ? [] : records(tp);
  const st = state(tp, data, recs);
  const parts = [];
  // ask: only at the session's first operator prompt, only what is unknown, only once
  // (nobody could answer in a one-shot run)
  if (data.ask && !own && !require('./session-setup.cjs').oneShot() && !(st.kind && st.topic) && !asked(recs, data.kind_header) && !asked(recs, data.topic_header) && firstPrompt(tp)
      && !require('./session-scope.cjs').scopeOf(root, tp || 'none', [{ s: String(input.prompt || '') }])) {
    const q = question(st, data);
    if (q) parts.push(`${q} Not when this prompt orders an autonomous run: then go on without asking. After the answer${st.kind ? '' : 's'}, run \`node "${__filename}" context --transcript "${tp}"\` and follow what it prints.`);
  }
  const asks = parts.length > 0;
  const g = giveOnce(tp, input.session_id, st, data, root);
  if (g) parts.push(g);
  const title = !named && st.kind && !asks ? titleOnce(sid, st, data, root) : '';
  return { text: parts.join('\n'), title };
}

/** A name somebody gave: `--name`, /rename or another hook. The harness's registry says who named a session; its own name is
 *  `derived`. The prompt's `session_title` alone does not carry it (measured 2026-12-31: three running sessions of the macOS
 *  instance had a name, and the hook would have renamed them at their next prompt). */
function hasName(sid) {
  try { return require('./session-areas.cjs').registry().some((r) => r.sessionId === sid && r.name && r.nameSource && r.nameSource !== 'derived'); } catch (e) { return false; }  // CHECK-OK: without the registry the prompt's own field and our record decide
}

/** The name the launcher would have given (kind-project), for a session it did not start. Written down before it is set, so it
 *  is set once: a person's /rename later stays. */
function titleOnce(sid, st, data, root) {
  try {
    const S = require('./session-start.cjs'); const { registry, alive } = require('./session-areas.cjs');
    const p = st.topic && S.resolve(st.topic, S.projects(root, data));
    const topic = p ? p.id : slug(st.topic);
    const { name } = S.makeRecord({ kind: st.kind, topic, label: st.topic }, root, data, registry().filter((r) => r.sessionId !== sid && alive(r.pid)));
    const sf = stateFile(root, sid);
    fs.mkdirSync(path.dirname(sf), { recursive: true });
    fs.writeFileSync(sf, JSON.stringify({ ...readJson(sf), title: name }));
    return name;
  } catch (e) { return ''; }  // CHECK-OK: a name is a convenience; without one the session keeps the harness's own
}

/** The kind's context and start files, ONCE per session each, as soon as they can be given ('' = nothing new). */
function giveOnce(tp, sessionId, st, data, root = ROOT(), opening = true) {
  if (!st.kind) return '';
  const parts = [];
  const sid = sidOf(tp, sessionId);
  const sf = stateFile(root, sid);
  const rec = launched(sid, root);
  const given = { ...rec, ...readJson(sf) };
  let changed = false;
  if (!given.context) {
    parts.push([`SESSION KIND ${st.label} (fixed for this session${st.topic ? `, topic "${st.topic}"` : ''}).`, data.kinds[st.kind].context, data.shared_context,
      ...(rec.launched ? require('./session-start.cjs').context(sid, rec, data, root, opening) : [])].filter(Boolean).join(' '));
    given.context = st.kind; changed = true;
  }
  if (!given.files) {
    const f = startFiles(st.kind, st.topic, data, root, !!rec.launched && !st.topic);
    if (f !== null) { if (f) parts.push(f); given.files = true; changed = true; }
  }
  if (changed) { try { fs.mkdirSync(path.dirname(sf), { recursive: true }); fs.writeFileSync(sf, JSON.stringify(given)); } catch (e) { /* fail open */ } }  // CHECK-OK: the given-state write is a cache; on failure the context is given again next prompt, nothing is allowed
  return parts.join('\n');
}

// a helper of a session says so: main and helper of one project are the two most easily mixed up (Windows review of #1338)
function tag(st) {
  if (!st.kind) return '';
  const what = st.topic || st.general;
  // "General creative" names the kind itself; any other general label stands behind the kind
  const whole = !st.topic && what && what.toLowerCase().includes(st.label.toLowerCase());
  return (whole ? what : what ? `${st.label}: ${what}` : st.label) + (st.helper ? ` (${st.helper})` : '');
}

module.exports = { launched, readJson, stateFile, sidOf, firstPrompt, slug, fill, load, kindWord, state, startFiles, question, onPrompt, tag, topicWords };

if (require.main === module) {
  const argv = process.argv.slice(2);
  const opt = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : undefined; };
  const { exit: hookExit } = require('./hook-exit.cjs');
  if (['show', 'tag', 'context'].includes(argv[0])) {
    const tp = opt('--transcript') || '';
    const data = load();
    const st = data ? state(tp, data) : { kind: null, kind_source: 'none', label: null, topic: null, topic_source: 'none' };
    if (argv[0] === 'show') console.log(JSON.stringify(st));
    else if (argv[0] === 'tag') console.log(tag(st));
    else { const g = data ? giveOnce(tp, null, st, data) : ''; if (g) console.log(g); }
    hookExit(0);
  } else if (argv[0] === 'again') {
    try {
      const input = JSON.parse(fs.readFileSync(0, 'utf8'));
      const data = load(); const sid = sidOf(input.transcript_path, input.session_id); const rec = input.source === 'clear' ? inherited() : launched(sid);
      if (data && data.kinds[rec.kind]) {
        const { context, files, ...rest } = rec;
        fs.writeFileSync(stateFile(ROOT(), sid), JSON.stringify(rest));
        console.log(giveOnce(input.transcript_path, sid, state(input.transcript_path, data), data, ROOT(), input.source !== 'compact'));
      }
    } catch (e) { /* fail silent */ }  // CHECK-OK: a SessionStart context hook only adds text; a broken record gives none and allows nothing
    hookExit(0);
  } else if (argv[0] === 'prompt') {
    const { isNotification, isPeerMessage, isScheduledPrompt } = require('./turn-kind.cjs');
    let buf = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { buf += c; });
    process.stdin.on('end', () => {
      try {
        const input = JSON.parse(buf);
        const prompt = String(input.prompt || '');
        if (isNotification(prompt) || isPeerMessage(input) || isScheduledPrompt(input) || /^\s*<cross-session-message\b/.test(prompt)) hookExit(0);
        const out = onPrompt(input);
        if (out) console.log(out);
      } catch (e) { /* fail silent */ }  // CHECK-OK: a UserPromptSubmit context hook must never block the prompt; it adds text and decides nothing
      hookExit(0);
    });
  } else {
    console.error('usage: session-kind.cjs prompt | show --transcript <p> | tag --transcript <p>');
    process.exitCode = 2;
  }
}
