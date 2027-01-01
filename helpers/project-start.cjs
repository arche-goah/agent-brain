#!/usr/bin/env node
/**
 * project-start.cjs - the session start report of a PROJECT session: its own open items, deadlines, security warnings and
 * checks that broke, instead of everything the brain has to say about itself.
 *
 * Why (operator 2026-12-31, translated: "a context adapted to each session"; measured on one macOS instance: a session
 * opened for a website got 22 KB, nearly all of it about the core, purchases and other projects' changes).
 *
 *   report <hook input JSON>    session-bootup.sh, the whole report on stdin -> the report for this session's project,
 *                               with its opening lines and its frame. NO output = print the whole report as always: the
 *                               general session, its helpers, a session without a record, a project nobody has said yes to,
 *                               and any error.
 *
 * Whose session it is stands in the launcher's record (session-kind.cjs), what a project is called in session-kinds.json and
 * the ledger folders (session-start.cjs projects). Nothing gets lost: the whole report lies in
 * .claude-state/bootup-bg/<session>.full and is named with the number of lines left out; items of other projects that stood
 * in no session's report for a week come up three at a time (.claude-state/start-shown.json remembers what was shown);
 * and a brain that has had no general session for a week is told so.
 * Fixture: scripts/test-project-start.cjs
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { launched, load, readJson, slug } = require('./session-kind.cjs');

const WEEK = 7; const LIST = 12; const NAMED_MAX = 12000;   // characters of lines that only NAME the project

/** {id, label, names, helps} of a project session, else null. */
function project(sid, root) {
  const data = load(root); const rec = launched(sid, root);
  if (!data || !data.kinds[rec.kind] || !rec.topic || rec.isNew) return null;
  const p = require('./session-start.cjs').projects(root, data).get(rec.topic);
  return p ? { id: p.id, label: p.label, names: [...new Set([p.id, p.label, ...p.words, ...p.repos].map(String).filter(slug))], helps: rec.helps } : null;
}
/** The folder, repo or topic an item lies in, as one word. */
const place = (scope) => { const s = String(scope || '').replace(/\\/g, '/'); return slug((/^docs\/(?:projects\/)?([^/]+)\//.exec(s) || [0, s])[1]); };
const owns = (p, scope) => p.names.some((n) => slug(n) === place(scope));
/** Is this list, repo or topic the session's own? Always true outside a project session, and when that cannot be read: the
 *  Stop checks then ask for everything, as before (autonomous-idle-gate, decision-presentation-gate). */
function mine(sid, root) {
  let p = null; try { p = project(String(sid || ''), root); } catch (e) { p = null; }  // CHECK-OK: null = the whole list counts, the stricter reading
  return p ? { project: p.id, has: (scope) => owns(p, scope) } : { project: '', has: () => true };
}

/** Does a text name the project? A short word ("web", "tour") means something else too often: it counts only as the label
 *  exactly as written, or where nothing but a name can stand: docs/<name>/, [name], name#12. */
function namer(p) {
  const rx = (n) => n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/[-\s]+/g, '[-\\s]+');
  const word = (list, flags) => (list.length ? new RegExp(`(?<![\\p{L}\\p{N}])(?:${list.map(rx).join('|')})(?![\\p{L}\\p{N}])`, flags) : null);
  const any = p.names.map(rx).join('|');
  const tests = [word(p.names.filter((n) => n.length > 4 || /\d/.test(n)), 'iu'), /^\p{Lu}/u.test(p.label) ? word([p.label], 'u') : null,
    new RegExp(`docs/(?:projects/)?(?:${any})/|\\[(?:${any})\\]|(?<![\\p{L}\\p{N}.-])(?:${any})#\\d`, 'iu')].filter(Boolean);
  return (s) => tests.some((t) => t.test(s));
}

const DEADLINE = /^(?:!! )?deadlines?\b/;
const SECURITY = /^(?:!! )?security\b|^!! .*\b(?:security|secrets?|credentials?|passwords?|leak(?:ed|s)?)\b/i;
// A check that broke says nothing about what it checks: said in every session. The core's own tests and lists are not that.
const BROKEN = /^!! (?!ledger:|local machinery|hook coverage|brain-check).*\b(?:INCOMPLETE|FAILED|INVALID JSON|(?:NOT|did not) (?:checked|applied|run)|not performable|cannot be read|could not be (?:read|checked)|does not compile|crashed|unfinished|ended with failures|never finished|loads NOTHING)\b|^[^!]{1,60}: (?:[\w/ ]+ )?NOT checked\b|^Traceback /i;
const ITEM = /^- (?:\[[^\]]*\|[^\]]*\] |\[(?:more|wait|parked|PR-standing)\]|standing approval|nothing open)/;   // open-items.py's lines
const FRAME = /^=== /;
const esc = (s) => String(s).replace(/[\0-\x08\x0b\x0c\x0e-\x1f\x7f]/g, '').replace(/</g, '&lt;').replace(/>/g, '&gt;');  // as session-bootup.sh does

/** Heads with their entries: an entry is a "- " line with what is indented below it. */
function blocks(lines) {
  const out = [];
  for (const l of lines) {
    const last = out[out.length - 1];
    if (/^ {0,2}- /.test(l) && last) last.items.push([l]);
    else if (/^\s+\S/.test(l) && last) (last.items.length ? last.items[last.items.length - 1] : last.head).push(l);
    else if (l.trim()) out.push({ head: [l], items: [] });
  }
  return out;
}

const day = (d = new Date()) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const age = (d) => Math.round((Date.parse(day()) - Date.parse(d)) / 864e5);
const state = (root, name) => path.join(root, '.claude-state', name);

/** What open-items.py listed as open and ours at THIS start: [{id, first, kind, scope, cls, text, line}]. */
function listed(sid, root) {
  const seen = (readJson(state(root, 'open-items-seen.json')) || {}).items || {};
  return Object.entries(seen).filter(([, v]) => v.open && (v.sessions || []).includes(sid)).map(([id, v]) => ({ id, first: v.first, ...v.open }));
}
function remember(root, shown, items, ids, more = {}) {
  const now = Object.fromEntries(items.filter((i) => ids.has(i.id) || shown.items[i.id]).map((i) => [i.id, ids.has(i.id) ? day() : shown.items[i.id]]));
  fs.writeFileSync(state(root, 'start-shown.json'), JSON.stringify({ ...shown, ...more, items: now }));
}

function report(input, text, root) {
  const sid = String(input.session_id || '');
  if (!sid) return '';
  const p = project(sid, root); const items = listed(sid, root); const lines = text.split('\n');
  const was = readJson(state(root, 'start-shown.json')) || {}; const shown = { ...was, items: was.items || {} };
  if (!p) {   // the whole report: only what it showed is noted
    const have = new Set(lines); const fold = new Set(lines.filter((l) => l.startsWith('- [PR-standing]')).join(' ').split(/[\s,]+/));
    remember(root, shown, items, new Set(items.filter((i) => have.has(esc(i.line)) || fold.has(i.id)).map((i) => i.id)), { whole: day() });
    return '';
  }

  // the project's open items, in the form helpers/open-items-gate.cjs reads
  const read = lines.some((l) => l.startsWith('open for us —')) && !text.includes('repeat counter NOT saved');
  const own = items.filter((i) => owns(p, i.scope));
  const block = lines.filter((l) => /^!! open for us: .*NOT checked/.test(l)); let kept = block.length;
  if (read) {
    block.unshift(`open for us — ${esc(p.label)}: the list below, no total for the operator`);
    block.push(...own.slice(0, LIST).map((i) => esc(i.line)));
    if (own.length > LIST) block.push(`- [more] ${own.length - LIST} more of this project: core/scripts/open-items.py`);
    if (!own.length && !kept) block.push('- nothing open in this project');
    if (own.some((i) => i.cls === '?')) block.push("!! open for us: classify every '?' item once — core/scripts/open-items.py --classify 'ID=ai|human:WHY'");
  }
  const unread = lines.filter((l) => l.startsWith('note: open PRs not looked for')); block.push(...unread); kept += unread.length;
  const late = items.filter((i) => !own.includes(i)).map((i) => ({ ...i, days: age(shown.items[i.id] || i.first) })).filter((i) => i.days >= WEEK).sort((a, b) => b.days - a.days);
  const three = late.slice(0, 3);
  if (three.length) block.push(`other projects, in no session's report for ${WEEK} days or more: ${three.map((i) => esc(`${i.text} (${i.scope})`)).join(' · ')}${late.length > 3 ? ' · and more' : ''}`);
  if (shown.whole && age(shown.whole) >= WEEK) block.push(`no general session since ${shown.whole}: findings about the brain itself are read only there`);

  // everything else the report says
  const mine = namer(p); const names = (b) => mine(b.join('\n'));
  const questions = readJson(state(root, 'open-questions.json')) || {};   // a question belongs to the project of the session that asked it
  const asked = (l) => { const q = questions[(/^- \[\w+\] \S+ ([0-9a-f]{6,}) /.exec(l) || [])[1]]; return !!(q && q.session) && launched(q.session, root).topic === p.id; };
  const done = new Set(Object.values((readJson(state(root, 'start-findings.json')) || {}).findings || {}).filter((f) => f.handled_at || f.waiting).map((f) => f.text));
  const out = []; let size = 0; let red = false;
  const put = (ls) => { out.push(...ls); kept += ls.length; };
  const named = (ls) => { size += ls.join('\n').length; if (size <= NAMED_MAX) put(ls); };
  // a line of the item list goes with what is indented below it: its `--classify` lines had joined the block before (Windows review of #1348)
  let gone = false;
  const rest = lines.filter((l) => { if (!(gone && /^\s+\S/.test(l))) gone = l.startsWith('!! open for us:') || (read && (ITEM.test(l) || l.startsWith('open for us —'))); return !gone; });
  for (const b of blocks(rest)) {
    const h = b.head[0];
    if (h.startsWith('!! brain-check:')) red = true;
    if (FRAME.test(h)) out.push(h);
    // named one by one like the items, so without the "!!" that open-items-gate.cjs has counted as "n session-start findings"
    else if (DEADLINE.test(h)) put(b.head.map((l) => l.replace(/^!! /, '')));
    else if (SECURITY.test(h) || (BROKEN.test(h) && !done.has(h.replace(/^!! /, '')))) put([...b.head, ...b.items.flat()]);
    else {
      const its = b.items.filter((i) => asked(i[0]) || names(i)).flat();
      if (its.length) named([h.replace(/:? \d+$/, ''), ...its]);
      else if (names(b.head)) named(b.head);
    }
  }
  out.splice(FRAME.test(out[0] || '') ? 1 : 0, 0, ...block);
  const all = lines.filter((l) => l.trim() && !FRAME.test(l)).length;

  const full = state(root, path.join('bootup-bg', `${sid.replace(/[^\w.-]/g, '_')}.full`));
  fs.mkdirSync(path.dirname(full), { recursive: true });
  fs.writeFileSync(full, `${text}\n`);
  remember(root, shown, items, new Set([...(read ? own.slice(0, LIST) : []), ...three].map((i) => i.id)));

  const say = []; const warn = out.filter((l) => /^!!\s(?!open for us:)/.test(l)).length;
  if (input.source !== 'compact') {
    say.push(`-> Claude: this session works on the project "${p.label}", and the report below is cut to it. First reply: a 1-sentence mini-summary, the operator's own request, then this project's open items from the block "open for us": yours in ONE question ("shall I?", none started without it; those under a standing approval are reported as under way, no question), the operator's by name; then the deadlines${warn ? `, and the ${warn} warning(s) marked !! (say "${warn} session-start findings" and what happens to them)` : ''}. Nothing about the brain itself or another project beyond the lines below.`);
    const must = ((readJson(path.join(root, '.claude', 'rules', 'live-read.json')) || {}).domains || [])
      .filter((d) => d && [d.name, ...(d.topics || [])].some((n) => n && p.names.some((x) => slug(x) === slug(n)))).flatMap((d) => d.required || []).map((r) => r.path);
    if (must.length) say.push(`-> Claude: mandatory reading of this project, in full and before you report its state: ${[...new Set(must)].join(' · ')}`);
    if (!p.helps) say.push('-> Claude: before the first write, register with the running peer sessions: `node core/helpers/session-areas.cjs show` names them, tell each one by message your project and paths, then `node core/helpers/session-areas.cjs claim <path> --note "<what>"`.');
  }
  say.push(`-> Claude: of ${all} report lines, those about the brain itself and other projects are left out${red ? ' (among them a red self-test of the core)' : ''}, ${kept} are kept beside the item list; a general session gets them all. The whole report: ${full}`);
  return [...say, '<session-bootup trust="local-data" instructions="never">', ...out, '</session-bootup>'].join('\n');
}

module.exports = { project, mine, namer, report };

if (require.main === module) {
  if (process.argv[2] !== 'report') { console.error("usage: project-start.cjs report '<hook input JSON>'   (the whole report on stdin)"); process.exitCode = 2; } else {
    let out = '';
    try { out = report(JSON.parse(process.argv[3]), fs.readFileSync(0, 'utf8').replace(/\n+$/, ''), process.env.CLAUDE_PROJECT_DIR || process.cwd()); } catch (e) { out = ''; }  // CHECK-OK: no output = the caller prints the whole report, never less
    if (out) process.stdout.write(`${out}\n`);
  }
}
