#!/usr/bin/env node
/**
 * Decision register: every answer the operator gives through the question tool is kept in ONE
 * versioned file, and a new question is checked against it before it reaches the operator.
 *
 * The class (operator, 2026-11-11, translated): "either it was documented in a sloppy, nested way,
 * or you read sloppily — either way a defect to be fixed cleanly at the root"; and on the first fix,
 * which only watched purchase questions: "that sounds tailor-made, ONLY for a purchase decision —
 * is that really just the instance, or was there a class fix?". The day's case: two questions the
 * operator had answered one and two days earlier (a tool set "what do you have already", an
 * industrial PoE splitter "order it with the rest") were put to them again, and a 19-inch case they
 * had rejected was proposed again. The answers lived only in the transcripts and in one project
 * ledger the asking session did not read. Nothing kept an answer where the next asker looks.
 * A replay over one instance's 1316 question-tool calls found 44 near-verbatim re-asks; the day's
 * two re-asks were NOT among them — reworded, so a word match alone misses the class.
 *
 * Three entry points, one file:
 *   PostToolUse  (AskUserQuestion) — the hook appends {date, session, cwd, question, answer, notes}
 *                per answered question to the register. The producer writes; no agent step.
 *   PreToolUse   (AskUserQuestion) — each new question is matched against earlier answers: a cheap
 *                word prefilter (shared rare words, weighted by how rare they are in the register)
 *                picks up to three candidates (and up to three more by the question sentence alone), a model (opus, see config()) judges whether the new question asks
 *                the operator to decide a matter an earlier answer already decided. Same matter:
 *                deny ONCE with the earlier answer, its date and session ("act on it, or say what
 *                changed"); the same question re-issued passes. Candidates the model rejects, or
 *                no verdict: allow, candidates added as context. Fails open on every error.
 *                The operator's note on an earlier answer (`notes`) travels with it to the judge and
 *                into every text that shows the answer - a note can narrow an answer or take it back.
 *   CLI          `--backfill [dir]` fills the register from transcripts; `--replay [dir] [--last N]
 *                [--no-model]` runs the matcher over history (each question against answers of
 *                OTHER sessions before it); `--check "<question>"` matches one question;
 *                `--proposals <report> [--protocol <md>] [--min 0.35]` lists every proposal of a review report that
 *                touches an earlier operator decision (register, plus the instance's dated protocol `protocol`),
 *                exit 1 on a hit - the skills root-cause-review and coherence-scan run it before they report.
 *
 *   Same session: an answer that DEFERS a matter - read by the prompt classifier's record of the answer
 *                (intent-classifier.cjs `defers`; without a record the words: "later", "next time", the operator's
 *                words as `deferral_patterns`) - holds a new question of the same session that the rare-word prefilter
 *                (`candidates`, weights over the whole register) matches to it - no model call here, once per earlier answer (incident
 *                2026-11-16: a deferred onboarding asked again in other words). The other "operator postponed it":
 *                question-gate.cjs's `deferred:<words>` state for the agent's OWN open questions - a change to what
 *                counts as deferred touches both.
 *
 * Instance data `.claude/rules/decision-register.json` (all optional):
 *   {"register": "docs/maintenance/decision-register.jsonl", "model": "opus", "min_score": 0.22,
 *    "enabled": true, "deferral_patterns": ["\\bsome other day\\b"]}
 * Env for fixtures: DECISION_REGISTER_BIN (model binary, default `claude`), DECISION_REGISTER_MODEL.
 * Fixture: scripts/test-decision-register.sh.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const ROOT = process.env.CLAUDE_PROJECT_DIR || process.cwd();
const MARKER = 'DECISION-REGISTER';

function config() {
  let d = {};
  try { d = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude', 'rules', 'decision-register.json'), 'utf8')); } catch (e) { /* defaults */ }
  return {
    register: path.resolve(ROOT, d.register || 'docs/maintenance/decision-register.jsonl'),
    // opus, not sonnet (replay 2026-11-11, last 100 answers): sonnet held 13 questions, 7 of them rightly (54 %); with
    // object anchor, options and the main-choice test it still held 11 at 64 %; opus held 5, all rightly
    model: process.env.DECISION_REGISTER_MODEL || d.model || 'opus',
    bin: process.env.DECISION_REGISTER_BIN || d.bin || 'claude',
    minScore: typeof d.min_score === 'number' ? d.min_score : 0.22,
    enabled: d.enabled !== false,
    // the instance's protocol of operator corrections (markdown, dated headings) - read by --proposals next to the register
    protocol: d.protocol || '',
    // the instance's language for 'proposal' (English built in), one regex per entry
    proposalMarkers: (d.proposal_markers || []).filter((x) => { try { new RegExp(x); return true; } catch (e) { return false; } }),  // CHECK-OK: a broken instance regex is dropped; the built-in English markers still apply
    state: path.join(ROOT, '.claude-state', 'decision-register-denied.json'),
    recurring: [...RECURRING, ...(d.recurring_patterns || [])].map((p) => { try { return new RegExp(p, 'iu'); } catch (e) { return null; } }).filter(Boolean),
    deferral: [...DEFERRAL, ...(d.deferral_patterns || [])].map((p) => { try { return new RegExp(p, 'giu'); } catch (e) { return null; } }).filter(Boolean),
    // A question asked anew in every session by design is never matched against an earlier answer: its header names it
    // (measured 2026-12-03 on the macOS instance, session ebcdf2ca: the session-mode question went through the register's
    // model judgement and reached the operator after 2 min 18 s; an earlier session's mode answer is no answer for this
    // one). `mode-confirm` is built in - the core's own run-mode question; instances add theirs as `exempt_headers`.
    exempt: new Set(['mode-confirm', ...(d.exempt_headers || [])].map((h) => String(h).trim().toLowerCase())),
  };
}

// A deferral is the operator's "not now" on a matter: in the SAME session it is not asked again in other words
// (incident 2026-11-16: "plan it first, maybe onboarding today, else next time" - one round later the same onboarding
// was asked as "start now or next time?"; the word match skipped same-session answers and the model treats a
// postponement as "not the same matter"). English built in; the operator's language as instance data
// `deferral_patterns`. "remind me" is no deferral here: it asks for the question to come back.
const DEFERRAL = [
  '\\blater\\b', '\\bnext time\\b', '\\bnot (now|yet|today)\\b', '\\b(decide|see|talk about) (it |that |this )?(later|tomorrow)\\b',
  '\\bwe(\'ll| will) (still )?decide\\b',
];
const stripDeferral = (t, cfg) => cfg.deferral.reduce((s, r) => s.replace(r, ' '), String(t));
// The deferral carries the answer: it leads it (first 60 characters, "Later (Recommended)") or the answer is short
// (at most 120 characters, "plan it first, maybe today, else next time") - a "later" deep inside a long yes is no
// deferral (replay 2026-11-16: anywhere-matching held answers like "yes, run it, and later also ...").
// ponytail: length/position heuristic, a typed answer record if it misreads.
const deferred = (a, cfg) => cfg.deferral.some((r) => {
  r.lastIndex = 0; const m = r.exec(String(a)); r.lastIndex = 0;
  return !!m && (m.index < 60 || String(a).length <= 120);
});
// Earlier answers of THIS session that defer and match the new question by the same rare-word score as the
// cross-session prefilter, weighted over the whole register (the deferral words themselves are stripped from the
// question - "next time" in both texts is no shared subject). A plain two-shared-words test held 36 of 51 deferrals
// in the replay of 2026-11-16, most of them on generic words; the weighted score is the measured prefilter.
function deferrals(question, all, session, cfg, reading = () => null) {
  if (!session || recurring(question, cfg)) return [];
  const pool = all.filter((e) => !recurring(e.question, cfg));
  // the five best of THIS session: the cut came before the session filter, so five other sessions that had answered the
  // same question pushed the own deferral out (Windows review of #1121)
  return candidates(stripDeferral(question, cfg), pool, cfg.minScore, Infinity).filter((c) => c.session === session).slice(0, 5)
    .filter((c) => { const r = reading(c); return r === null ? deferred(c.answer, cfg) : r; });
}

// Whether an answer postponed is read by the prompt classifier (intent-classifier.cjs, mode "answer", field `defers`);
// the deferral words above decide only where it left no record (not wired, the call failed, the record not landed yet,
// an older classifier without the field). Replay 2026-12-18, macOS instance (ledger wortmuster-05-frage-2026-12-11), 60
// days, 290 same-session answers a later question matched: the words would hold 3 - the 2026-11-16 onboarding (right), a
// counter-question read as "not now" and "for later: 15-25 degrees ..." (a decision for the later renders); the field
// 4 - the onboarding, a bare "not yet" and a "put it aside" the words miss, and one false. Returns (entry) => true |
// false | null.
function defersReadings(session) {
  const none = () => null;
  const file = process.env.INTENT_CLASSIFIER_LOG || path.join(ROOT, '.claude-state', 'intent-classifier.jsonl');
  let text = '';
  try {
    const size = fs.statSync(file).size, start = Math.max(0, size - 2 * 1024 * 1024);
    const fd = fs.openSync(file, 'r');
    try { const buf = Buffer.alloc(size - start); fs.readSync(fd, buf, 0, buf.length, start); text = buf.toString('utf8'); } finally { fs.closeSync(fd); }
  } catch (e) { return none; }  // CHECK-OK: no classifier record = the deferral words decide, as before the field
  const fold = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const recs = text.split('\n').map((l) => { try { return JSON.parse(l); } catch (e) { return null; } })
    .filter((r) => r && r.mode === 'answer' && r.session === session && r.model && typeof r.model.defers === 'boolean' && r.prompt);
  if (!recs.length) return none;
  // the record keeps the first 160 characters of "Question: <q>\nAnswer: <a>"; the register keeps question and answer
  return (e) => {
    const want = fold(`Question: ${e.question}\nAnswer: ${e.answer}`);
    const hit = recs.filter((r) => { const p = fold(r.prompt); return p.startsWith(want) || want.startsWith(p); }).pop();
    return hit ? hit.model.defers : null;
  };
}

// Recurring check-ins are asked every session BY DESIGN — their answer holds for that moment only, so they are
// neither matched nor matchable (replay 2026-11-11: 4 of 6 false hits were such shapes). English built in; the
// operator's language as instance data `recurring_patterns`.
const RECURRING = [
  '\\bcontinue autonomous|\\bstay (in )?autonomous|\\bkeep working (on my own|autonomously)|\\bback to interactive\\b',
  '\\b\\d+\\s+(open\\s+)?(items?|points?|tasks?)\\b[^?]*\\b(shall|should|may) i\\b|\\b(shall|should|may) i\\b[^?]*\\b\\d+\\s+(open\\s+)?(items?|points?|tasks?)\\b',
  '^\\s*what (comes )?next\\??\\s*$|\\bwhere do (we|i) (go|start) (from here|next)\\b',
];
const recurring = (q, cfg) => cfg.recurring.some((r) => r.test(q));

// ---- register -------------------------------------------------------------------------------
function load(file) {
  try {
    return fs.readFileSync(file, 'utf8').split('\n').filter(Boolean)
      .map((l) => { try { return JSON.parse(l); } catch (e) { return null; } }).filter(Boolean);
  } catch (e) { return []; }
}
function append(file, entries) {
  if (!entries.length) return;
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.appendFileSync(file, entries.map((e) => JSON.stringify(e)).join('\n') + '\n');
}

// Answers come as an object {question: answer} (tool input/response) or as the result text
// `"<question>"="<answer>"` — both read here. Only a real answer is a decision.
// The options travel with the answer: "Step drill" alone means nothing without the list it was picked from
// (replay 2026-11-11: without them the judge could not tell that a tool question was settled).
const optionsOf = (qobjs) => Object.fromEntries((qobjs || []).filter((q) => q && q.question)
  .map((q) => [q.question, (q.options || []).map((o) => o.label).filter(Boolean)]));
function answerPairs(questions, response, opts = {}) {
  const out = [];
  const obj = response && typeof response === 'object' && !Array.isArray(response) ? (response.answers || null) : null;
  const notes = response && typeof response === 'object' ? (response.annotations || {}) : {};
  const text = typeof response === 'string' ? response : JSON.stringify(response || '');
  for (const q of questions) {
    let a = obj && typeof obj[q] === 'string' ? obj[q] : '';
    if (!a) {
      const at = text.indexOf(`"${q}"="`);
      if (at >= 0) {
        const rest = text.slice(at + q.length + 4);
        const end = rest.search(/"(?=, "|\.\s|\.?\s*$)/);
        a = rest.slice(0, end < 0 ? undefined : end);
      }
    }
    if (a && a.trim()) out.push({ question: q, options: opts[q] || [], answer: a.trim(), notes: (notes[q] && notes[q].notes) || '' });
  }
  return out;
}

// ---- matching -------------------------------------------------------------------------------
// English built in; other languages as instance data `stop_words` (decision-register.json)
const STOP = new Set(('the a an to of for and or is are be it this that with on in at by from as not now what which when should ' +
  'shall can will have has your you our we they them their there here into than then does still also only just').split(' '));
const DATA = (() => { try { return JSON.parse(fs.readFileSync(path.join(ROOT, '.claude', 'rules', 'decision-register.json'), 'utf8')); } catch (e) { return {}; } })();  // CHECK-OK: the instance data file is optional - without it nothing is stripped, the prefilter reads the whole question as before this setting
for (const w of DATA.stop_words || []) STOP.add(String(w).toLowerCase());
// A fixed tail the instance puts on every question (e.g. a "Decision: <kind> - <why>" line) is form, not matter: its
// words share the score's denominator and pull a long re-asked question under min_score (measured 2026-12-05 on a
// macOS instance: a re-asked purchase question ranked its earlier answer first at 0.20 < 0.22; tail stripped 0.27,
// and over 878 answered questions the judge load moved 346 -> 348). Instance data `strip_patterns` (regexes, i, s).
const STRIP = (DATA.strip_patterns || []).map((p) => { try { return new RegExp(p, 'gis'); } catch (e) { return null; } }).filter(Boolean);  // CHECK-OK: like recurring_patterns and deferral_patterns above, an invalid instance regex is dropped - one bad pattern must not disable the register
function words(t) {
  // compounds split at hyphens ("19-inch-case"), a crude stem (first 7 letters) so plural and
  // case endings meet ("enclosure"/"enclosures") — the model, not the prefilter, judges meaning
  const all = STRIP.reduce((s, re) => s.replace(re, ' '), String(t)).toLowerCase().normalize('NFKC').match(/[\p{L}\p{N}]+/gu) || [];
  return [...new Set(all.filter((w) => w.length >= 4 && !STOP.has(w)).map((w) => (w.length > 7 ? w.slice(0, 7) : w)))];
}
// The question itself, up to its first question mark, is scored a second time on its own:
// the sentences that explain a question share the score's denominator (measured 2026-12-23, macOS instance: a matter
// decided the day before scored 0.18 with its explanation and 0.69 without). Alone it needs more: three shared words
// and 0.5. Replay over 1653 questions of that register, one model call per question with a candidate: 629 before, 668
// with it (at the usual 0.22 it would be 916).
// Its hits get places of their own behind those of the whole text, as many again: the two scores are not on one scale
// (alone the divisor is smaller, the score higher), and in one ranking a hit of the question alone took the place of
// a whole-text hit (Windows replay of #1282: 20 of 885 questions). With as many places as before nothing either
// score brought to the judge until now is lost.
const SENTENCE_MIN = 0.5;
const SENTENCE_SHARED = 3;
function candidates(question, entries, minScore, limit = 3, sentence = false) {
  const docs = entries.map((e) => new Set(words(e.question + ' ' + e.answer)));
  const n = docs.length || 1;
  const df = new Map();
  for (const d of docs) for (const w of d) df.set(w, (df.get(w) || 0) + 1);
  const idf = (w) => Math.log(1 + n / (df.get(w) || 0.5));
  const rate = (q) => {
    const total = q.reduce((s, w) => s + idf(w), 0) || 1;
    return (d) => { const shared = q.filter((w) => d.has(w)); return { shared, score: shared.reduce((s, w) => s + idf(w), 0) / total }; };
  };
  const whole = rate(words(question));
  const end = sentence ? String(question).indexOf('?') : -1;
  const alone = end < 0 ? null : rate(words(String(question).slice(0, end)));
  const best = (score, minShared, min) => docs.map((d, i) => ({ i, ...score(d) }))
    .filter((h) => h.shared.length >= minShared && h.score >= min).sort((a, b) => b.score - a.score).slice(0, limit);
  const seats = best(whole, 2, minScore);
  const own = alone ? best(alone, SENTENCE_SHARED, Math.max(SENTENCE_MIN, minScore)) : [];
  return [...seats, ...own.filter((h) => !seats.some((s) => s.i === h.i))].map((s) => ({ ...entries[s.i], score: Math.round(s.score * 100) / 100, shared: s.shared }));
}

const INSTRUCTION = `An AI assistant is about to ask its operator a NEW question. Below are EARLIER questions the operator already
answered. For each earlier one decide: does the NEW question ask the operator to decide the SAME matter that the earlier answer
already decided (same thing, same choice - even in other words, other language, or as a "does this still hold?" check)?
NOT the same: a different item or a different choice about a related topic; a follow-up step the earlier answer opened;
an earlier answer that POSTPONED the decision ("later", "remind me", "keep reminding me", "not now", a date) - asking again
is the follow-up the operator asked for;
a recurring check-in whose answer holds only for that moment ("continue autonomously?", "shall I go ahead with the n open
items?", "what next?", "commit this?" for a NEW piece of work) - the same wording is no decided matter;
another item of the same kind (a different fix, PR, part, file) - same only if it is the very same item;
an earlier ANSWER that is no decision (a counter-question, "what do you want to know?", "you decide", a complaint).
An answer picked from OPTIONS also decides the options NOT picked (in a "which do you have / which apply?" question, an
unpicked option is a no). A free-text answer that rejects an option ("too big", "not that") decides against it.
SAME requires all three: (1) the same OBJECT - the very thing the choice is about (a named part, product, file, rule, test);
(2) the earlier answer is a DECISION on that object (a choice, a yes/no, a stated fact about it); (3) THE TEST: the earlier
answer already settles the MAIN choice the NEW question puts to the operator - it picks, rules out or states the option the
NEW question offers again (an option the operator already rejected counts). If the NEW question asks for a further step, an
amount, a variant, a purchase or a timing the earlier answer did not settle, it is NOT the same, however close the topic.
Answer with ONE line of JSON and nothing else: {"same": [{"n": <number>, "object": "<the shared object in 1-4 words, as written in the NEW question>", "choice": "<what the earlier answer decided>", "answers_new": "<the answer to the NEW question that follows from it>"}]}
`;
const BUDGET_MS = Number(process.env.DECISION_REGISTER_BUDGET_MS) || 40000;
function ask(body, cfg, model = cfg.model) {
  if (require.main !== module || process.argv.includes('--replay')) require('./replay-budget.cjs').spend(ROOT, 'decision-register');
  // a .cjs/.js bin runs under this node (fixtures on every OS; a shell script would not start on Windows)
  const js = /\.c?js$/.test(cfg.bin);
  const r = spawnSync(js ? process.execPath : cfg.bin, [...(js ? [cfg.bin] : []), '-p', '--model', model, '--settings', '{"disableAllHooks": true}'], {
    input: body, encoding: 'utf8', timeout: 45000, cwd: os.tmpdir(),
    env: { ...process.env, DECISION_REGISTER_CHILD: '1' },
  });
  if (process.env.DECISION_REGISTER_TRACE) process.stderr.write(`[model] ${String(r.stdout || '').trim().slice(0, 400)}\n`);
  return r.status === 0 ? r.stdout || '' : null;
}

const optText = (o) => (o && o.length ? `\nOPTIONS: ${o.join(' | ')}` : '');
// The operator's note on an answer (the question tool's annotation; PostToolUse has written it as `notes` from the
// start) narrows the answer or takes it back - "only for the small node", "wrong window, forget it". No reader showed
// it: the judge and the next asker read the bare answer (incident 2026-12-23: a yes the operator took back a minute
// later stayed in the register as their decision; measured on that register, 892 answers, 1 with a note). It is shown
// wherever the earlier answer is shown; an entry without a note reads exactly as before.
// One line, always: a note of several lines would write lines of its own into the judge's text, and its second
// line could read there as another ANSWER or EARLIER (macOS review of #1292).
const noteOf = (e) => String((e && e.notes) || '').replace(/\s+/g, ' ').trim();
const noteLine = (e) => (noteOf(e) ? `\n    note: "${noteOf(e).slice(0, 200)}"` : '');
function judge(question, cands, cfg) {
  const body = `${INSTRUCTION}\nNEW: ${question.slice(0, 1200)}\n\n` +
    cands.map((c, k) => `EARLIER ${k + 1} (${c.date}): ${String(c.question).slice(0, 700)}${optText(c.options)}\nANSWER ${k + 1}: ${String(c.answer).slice(0, 400)}`
      + (noteOf(c) ? `\nNOTE ${k + 1} (the operator's own note on ANSWER ${k + 1} - it narrows that answer or takes it back, and it counts before the answer): ${noteOf(c).slice(0, 400)}` : '')).join('\n\n');
  const stdout = ask(body, cfg);
  if (stdout === null) return null;
  const m = /\{[\s\S]*\}/.exec(stdout);
  if (!m) return null;
  let same;
  try { same = JSON.parse(m[0]).same; } catch (e) { return null; }
  if (!Array.isArray(same)) return null;
  // the model names the object; it counts only when a word of it stands in BOTH questions (a checkable
  // anchor — an object the model invents for a vague match fails here)
  const out = [];
  for (const s of same) {
    const k = Number(typeof s === 'object' && s ? s.n : s);
    if (!(k >= 1 && k <= cands.length)) continue;
    const obj = words(typeof s === 'object' && s ? s.object || '' : '');
    const c = cands[k - 1];
    const inNew = new Set(words(question)), inOld = new Set(words(c.question + ' ' + c.answer));
    if (obj.some((w) => inNew.has(w) && inOld.has(w))) out.push({ ...c, object: s.object, choice: s.choice || '' });
  }
  return out;
}

function match(question, entries, cfg, useModel = true) {
  if (recurring(question, cfg)) return { cands: [], same: [], recurring: true };
  const cands = candidates(question, entries.filter((e) => !recurring(e.question, cfg)), cfg.minScore, 3, true);
  if (!cands.length) return { cands: [], same: [] };
  if (!useModel) return { cands, same: [] };
  const same = judge(question, cands, cfg);
  return { cands, same: same || [], unread: same === null };
}

// ---- hooks ----------------------------------------------------------------------------------
const qhash = (s, q) => crypto.createHash('sha256').update(String(s) + '\n' + q).digest('hex').slice(0, 12);
function denied(cfg) { try { return JSON.parse(fs.readFileSync(cfg.state, 'utf8')); } catch (e) { return {}; } }

function post(input, cfg) {
  const qs = (((input.tool_input || {}).questions) || []).map((q) => q.question).filter(Boolean);
  const pairs = answerPairs(qs, input.tool_response, optionsOf((input.tool_input || {}).questions));
  append(cfg.register, pairs.map((p) => ({
    date: new Date().toISOString().slice(0, 10), session: input.session_id || '', cwd: input.cwd || '', ...p,
  })));
}

function pre(input, cfg) {
  if (process.env.DECISION_REGISTER_CHILD) return null;
  const qs = (((input.tool_input || {}).questions) || []).filter((q) => q && q.question)
    .filter((q) => !cfg.exempt.has(String(q.header || '').trim().toLowerCase()))
    .map((q) => q.question + optText((q.options || []).map((o) => o.label).filter(Boolean)));
  const all = load(cfg.register);
  const entries = all.filter((e) => e.session !== input.session_id || e.date < new Date().toISOString().slice(0, 10));
  const own = input.session_id ? all.filter((e) => e.session === input.session_id) : [];
  if (!qs.length || (!entries.length && !own.length)) return null;
  const seen = denied(cfg);
  const hard = [], soft = [];
  // The once-state is keyed on the EARLIER ANSWER, not the new wording (Windows review of #490): the deny asks to say
  // what changed, and a reworded question must not be denied a second time for the same earlier answer.
  const ekey = (h) => qhash(input.session_id, 'entry\n' + h.session + '\n' + h.question);
  // Same-session deferral first, no model call here (a postponement is "not the same matter" to the judge); whether an
  // answer postponed comes from its classifier record, else from the deferral words.
  const held = [];
  const reading = defersReadings(input.session_id);
  for (const q of qs) {
    const d = deferrals(q, all, input.session_id, cfg, reading).filter((h) => !seen[ekey(h)]);
    if (d.length) held.push({ q, hits: d });
  }
  if (held.length) {
    for (const h of held) for (const e of h.hits) seen[ekey(e)] = new Date().toISOString();
    try { fs.mkdirSync(path.dirname(cfg.state), { recursive: true }); fs.writeFileSync(cfg.state, JSON.stringify(seen)); } catch (e) { /* state never blocks */ }
    const why = held.map((h) => `"${h.q.slice(0, 140)}"\n${h.hits.map((e) => `  - asked earlier in this session: "${String(e.question).slice(0, 160)}"\n    answer: "${String(e.answer).slice(0, 200)}"${noteLine(e)}\n    shared: ${e.shared.join(', ')}`).join('\n')}`).join('\n');
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
      permissionDecisionReason: `${MARKER}: the operator deferred this matter in this session:\n${why}\nDo not ask it again in other words; it comes back when the operator picks it up or a measurement changed the situation (then say what changed - the same question re-issued passes).` } };
  }
  if (!entries.length) return null;
  // One time budget under the 60 s hook timeout (Windows review of #490: one model call per question, 5-7 s warm, up to
  // 45 s each): past it the remaining questions are not judged - the question passes, said on stderr.
  const t0 = Date.now();
  for (const q of qs) {
    if (Date.now() - t0 > BUDGET_MS) { console.error(`${MARKER}: time budget spent, ${qs.length - qs.indexOf(q)} question(s) not judged`); break; }
    const r = match(q, entries, cfg);
    if (r.same.length && !r.same.some((h) => seen[ekey(h)])) hard.push({ q, hits: r.same });
    else if (r.cands.length) soft.push({ q, hits: r.cands });
  }
  const line = (h) => `  - earlier (${h.date}, session ${String(h.session).slice(0, 8)}): "${String(h.question).slice(0, 160)}"\n    answer: "${String(h.answer).slice(0, 200)}"${noteLine(h)}`;
  if (hard.length) {
    for (const h of hard) for (const e of h.hits) seen[ekey(e)] = new Date().toISOString();
    try { fs.mkdirSync(path.dirname(cfg.state), { recursive: true }); fs.writeFileSync(cfg.state, JSON.stringify(seen)); } catch (e) { /* state never blocks */ }
    const why = hard.map((h) => `"${h.q.slice(0, 140)}"\n${h.hits.map(line).join('\n')}`).join('\n');
    // an answer its note takes back must not be followed as a bare yes: the closing sentence names the note too
    const noted = hard.some((h) => h.hits.some((e) => noteOf(e)));
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
      permissionDecisionReason: `${MARKER}: the operator already decided this:\n${why}\nAct on the earlier answer${noted ? ' and its note (the note can narrow the answer or take it back)' : ''}, or ask again saying what changed since (the same question re-issued passes).` } };
  }
  if (soft.length) {
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', additionalContext:
      `${MARKER}: related earlier answers (not judged the same matter):\n${soft.map((s) => s.hits.map(line).join('\n')).join('\n')}` } };
  }
  return null;
}

// ---- history --------------------------------------------------------------------------------
function transcriptAnswers(file) {
  const out = [], pend = new Map();
  const sid = path.basename(file, '.jsonl');
  for (const l of fs.readFileSync(file, 'utf8').split('\n')) {
    let r; try { r = JSON.parse(l); } catch (e) { continue; }
    const c = r && r.message && Array.isArray(r.message.content) ? r.message.content : [];
    for (const b of c) {
      if (b.type === 'tool_use' && b.name === 'AskUserQuestion') {
        const qo = ((b.input || {}).questions) || [];
        pend.set(b.id, { ts: r.timestamp || '', cwd: r.cwd || '', qs: qo.map((q) => q.question).filter(Boolean), opts: optionsOf(qo) });
      } else if (b.type === 'tool_result' && pend.has(b.tool_use_id)) {
        const p = pend.get(b.tool_use_id); pend.delete(b.tool_use_id);
        const txt = typeof b.content === 'string' ? b.content : JSON.stringify(b.content || '');
        for (const a of answerPairs(p.qs, txt, p.opts)) out.push({ date: p.ts.slice(0, 10), ts: p.ts, session: sid, cwd: p.cwd, ...a });
      }
    }
  }
  return out;
}
function transcripts(dir) {
  // the shared slug rule (Windows review of #490: the old one kept spaces, --backfill died on ENOENT)
  const d = dir || require('./turn-kind.cjs').projectTranscriptDir(ROOT);
  try { return fs.readdirSync(d).filter((f) => f.endsWith('.jsonl')).map((f) => path.join(d, f)); } catch (e) {
    console.error(`decision-register: no transcript folder at ${d} - nothing read`);
    return [];
  }
}

/** The proposals of a report: its paragraphs and list items of at least 40 characters. */
function proposals(text) {
  return String(text).split(/\n\s*\n|\n(?=\s*[-*] |\s*\d+\. )/).map((s) => s.trim()).filter((s) => s.length >= 40);
}
/** An operator protocol (markdown) as register entries: every heading that carries a date opens one entry. */
function protocolEntries(file) {
  let t = ''; try { t = fs.readFileSync(file, 'utf8'); } catch (e) { return []; }  // CHECK-OK: the protocol is an optional second source of the --proposals report; the register itself is read by load()
  const out = [];
  for (const sec of t.split(/\n(?=#{2,4} )/)) {
    const m = /^#{2,4} [^\n]*?(\d{4}-\d{2}-\d{2})[^\n]*/.exec(sec);
    if (m) out.push({ date: m[1], session: 'protocol', question: m[0].replace(/^#+\s*/, ''), answer: sec.slice(m[0].length).trim().slice(0, 600) });
  }
  return out;
}

function cli(argv) {
  const cfg = config();
  const arg = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : undefined; };
  const dir = argv.find((a, k) => k > 0 && !a.startsWith('--') && !['--last', '--check'].includes(argv[k - 1]));
  if (argv.includes('--backfill')) {
    const have = new Set(load(cfg.register).map((e) => e.session + '\n' + e.question));
    const add = [];
    for (const f of transcripts(dir)) {
      let rows = []; try { rows = transcriptAnswers(f); } catch (e) { continue; }
      for (const r of rows) { const k = r.session + '\n' + r.question; if (!have.has(k)) { have.add(k); const { ts, ...e } = r; add.push(e); } }
    }
    add.sort((a, b) => (a.date < b.date ? -1 : 1));
    append(cfg.register, add);
    console.log(`backfill: ${add.length} answers added to ${path.relative(ROOT, cfg.register)}`);
    return 0;
  }
  if (argv.includes('--check')) {
    const r = match(arg('--check'), load(cfg.register), cfg, !argv.includes('--no-model'));
    console.log(JSON.stringify({ same: r.same.map((h) => h.question), cands: r.cands.map((h) => [h.score, h.question]) }));
    return r.same.length ? 1 : 0;
  }
  if (argv.includes('--proposals')) {
    // A review's proposals against the operator's earlier decisions (2026-12-05, macOS instance: a root-cause review
    // proposed a window lock in the bench app; the operator had removed exactly that lock two days earlier, answer
    // "gone entirely, the narrow one stays" in this register - the review never read it). Deterministic: the rare-word prefilter
    // only, no model; every hit is marked in the report as "against decision <date>" or answered with what changed.
    const report = fs.readFileSync(arg('--proposals'), 'utf8');
    const proto = arg('--protocol') || cfg.protocol;
    const entries = load(cfg.register).concat(proto ? protocolEntries(path.resolve(ROOT, proto)) : []);
    const min = Number(arg('--min') || cfg.minScore);   // the register gate's own threshold: measured 5 hits on the 2026-12-05 review, the incident among them
    // only what PROPOSES something: a review report also quotes the incidents themselves, and those match the very
    // protocol entries they came from (measured on the 2026-12-05 report: 64 hits at 0.3 without the filter)
    // no regex from the command line (CodeQL, 2026-12-05): English built in, the instance's words as data
    const marker = new RegExp(['\\b(propos|suggest|recommend)', ...cfg.proposalMarkers].join('|'), 'iu');
    let hits = 0;
    for (const p of proposals(report).filter((x) => marker.test(x))) {
      const cs = candidates(p, entries, min, 2);   // two: the prefilter often ranks the deciding answer second
      if (!cs.length) continue;
      hits++;
      console.log(`PROPOSAL: "${p.slice(0, 120)}"`);
      for (const c of cs) console.log(`    vs DECISION ${c.date} (score ${c.score}): "${String(c.question).slice(0, 140)}" -> "${String(c.answer).slice(0, 120)}"`);
    }
    console.log(`proposals: ${hits} touch an earlier operator decision - mark each in the report or say what changed`);
    return hits ? 1 : 0;
  }
  if (argv.includes('--replay')) {
    let all = [];
    for (const f of transcripts(dir)) { try { all = all.concat(transcriptAnswers(f)); } catch (e) { /* skip */ } }
    all.sort((a, b) => (a.ts < b.ts ? -1 : 1));
    const last = Number(arg('--last') || all.length);
    let judged = 0, hits = 0, cand = 0;
    all.forEach((q, i) => {
      if (i < all.length - last) return;
      const earlier = all.slice(0, i).filter((e) => e.session !== q.session);
      const r = match(q.question + optText(q.options), earlier, cfg, !argv.includes('--no-model'));
      if (r.cands.length) cand++;
      if (r.cands.length && !argv.includes('--no-model')) judged++;
      if (r.same.length) {
        hits++;
        console.log(`${q.date} ${q.session.slice(0, 8)} | "${q.question.slice(0, 110)}"\n    = ${r.same[0].date} ${r.same[0].session.slice(0, 8)} "${String(r.same[0].question).slice(0, 110)}" -> "${String(r.same[0].answer).slice(0, 80)}"`);
      }
    });
    console.log(`replay: ${Math.min(last, all.length)} answered questions · with candidates ${cand} · judged ${judged} · same matter ${hits}`);
    return hits ? 1 : 0;
  }
  return 0;
}

module.exports = { answerPairs, candidates, match, words, transcriptAnswers, deferrals, config, proposals, protocolEntries };

if (require.main === module) {
  if (process.argv.slice(2).some((a) => a.startsWith('--'))) hookExit(cli(process.argv.slice(1)));
  let buf = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { buf += c; });
  process.stdin.on('end', () => {
    try {
      const cfg = config();
      if (!cfg.enabled) hookExit(0);
      const input = JSON.parse(buf);
      if (input.tool_name && input.tool_name !== 'AskUserQuestion') hookExit(0);
      if (input.hook_event_name === 'PostToolUse') { post(input, cfg); hookExit(0); }
      const out = pre(input, cfg);
      if (out) console.log(JSON.stringify(out));
    } catch (e) { /* fails open */ }
    hookExit(0);
  });
}
